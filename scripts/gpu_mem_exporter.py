# /// script
# requires-python = ">=3.9"
# dependencies = ["prometheus-client>=0.19", "psutil>=5.9", "pywin32>=306"]
# ///
"""Companion Prometheus exporter for *per-process* GPU stats on Windows that
NVML (and therefore nvitop-exporter) cannot provide in WDDM mode:

  * dedicated VRAM  -> \\GPU Process Memory(pid_*)\\Local Usage   (resident bytes)
  * GPU utilization -> \\GPU Engine(pid_*)\\Utilization Percentage (max engine)

These are the same Windows GPU performance counters Task Manager reads. Both are
filtered to the physical GPU's LUID (the GPU Adapter Memory instance with the
highest dedicated usage) and aggregated per PID:
  - memory: summed across the process's segments
  - utilization: the MAX across the process's engines (3d/compute/copy/video/...),
    which is what Task Manager's per-process "GPU" column shows (summing would
    exceed 100% across parallel engines)

Exposes, both labelled {pid, process, username, command}:
  gpu_process_dedicated_memory_bytes
  gpu_process_utilization_percent

Counters are added with AddEnglishCounter, so the English counter names work
even on a non-English Windows. A single persistent PDH query is kept open across
the poll loop, so the utilization rate counter is computed over the real poll
interval (~2 s), matching Task Manager's smoothing rather than a noisy spot read.

Verified: per-process dedicated memory sums under the adapter total, which itself
matches NVML and nvidia-smi.
"""
from __future__ import annotations

import argparse
import re
import sys
import time

import psutil
import win32pdh
from prometheus_client import Gauge, start_http_server

MEM_PATH = r"\GPU Process Memory(*)\Local Usage"
ENGINE_PATH = r"\GPU Engine(*)\Utilization Percentage"
ADAPTER_PATH = r"\GPU Adapter Memory(*)\Dedicated Usage"

# Both 'GPU Process Memory' and 'GPU Engine' instances start with
# pid_<pid>_luid_<high>_<low>_phys..., so one regex serves both.
INSTANCE_RE = re.compile(r"pid_(\d+)_(luid_[0-9a-fx]+_[0-9a-fx]+)_phys", re.IGNORECASE)
LUID_RE = re.compile(r"(luid_[0-9a-fx]+_[0-9a-fx]+)_phys", re.IGNORECASE)

DEDICATED = Gauge(
    "gpu_process_dedicated_memory_bytes",
    "Per-process resident dedicated GPU memory (WDDM Local Usage) -- the value "
    "Task Manager shows. NVML cannot provide this on Windows.",
    ["pid", "process", "username", "command"],
)
UTILIZATION = Gauge(
    "gpu_process_utilization_percent",
    "Per-process GPU utilization: max engine Utilization Percentage (WDDM), as "
    "Task Manager's per-process GPU column. NVML cannot provide this on Windows.",
    ["pid", "process", "username", "command"],
)


class GpuCounters:
    """Holds one persistent PDH query so the rate counter samples correctly."""

    def __init__(self) -> None:
        self.query = win32pdh.OpenQuery()
        self.c_mem = win32pdh.AddEnglishCounter(self.query, MEM_PATH)
        self.c_engine = win32pdh.AddEnglishCounter(self.query, ENGINE_PATH)
        self.c_adapter = win32pdh.AddEnglishCounter(self.query, ADAPTER_PATH)
        self.luid: str | None = None
        # Prime: rate counters need a baseline sample before the first read.
        win32pdh.CollectQueryData(self.query)

    def _array(self, counter: int, fmt: int) -> dict[str, float]:
        try:
            return win32pdh.GetFormattedCounterArray(counter, fmt)
        except win32pdh.error:
            return {}

    def _detect_luid(self) -> str | None:
        adapters = self._array(self.c_adapter, win32pdh.PDH_FMT_LARGE)
        best, best_val = None, -1.0
        for inst, val in adapters.items():
            m = LUID_RE.search(inst)
            if m and val > best_val:
                best, best_val = m.group(1), val
        return best

    def sample(self) -> tuple[dict[int, int], dict[int, float]]:
        win32pdh.CollectQueryData(self.query)
        if not self.luid:
            self.luid = self._detect_luid()
            if self.luid:
                print(f"using GPU LUID {self.luid}", file=sys.stderr)
        if not self.luid:
            return {}, {}
        luid = self.luid.lower()

        mem_by_pid: dict[int, int] = {}
        for inst, val in self._array(self.c_mem, win32pdh.PDH_FMT_LARGE).items():
            m = INSTANCE_RE.search(inst)
            if not m or m.group(2).lower() != luid:
                continue
            pid = int(m.group(1))
            if pid > 0 and val > 0:
                mem_by_pid[pid] = mem_by_pid.get(pid, 0) + int(val)

        util_by_pid: dict[int, float] = {}
        for inst, val in self._array(self.c_engine, win32pdh.PDH_FMT_DOUBLE).items():
            m = INSTANCE_RE.search(inst)
            if not m or m.group(2).lower() != luid:
                continue
            pid = int(m.group(1))
            if pid > 0:
                util_by_pid[pid] = max(util_by_pid.get(pid, 0.0), float(val))

        return mem_by_pid, util_by_pid


# Small cache so we don't re-resolve metadata for the same PID every cycle.
_meta_cache: dict[int, tuple[str, str, str]] = {}


def process_meta(pid: int) -> tuple[str, str, str]:
    cached = _meta_cache.get(pid)
    if cached:
        return cached
    name, user, cmd = f"pid-{pid}", "", ""
    try:
        p = psutil.Process(pid)
        name = p.name() or name
        try:
            user = p.username() or ""
        except (psutil.AccessDenied, psutil.Error):
            pass
        try:
            cmd = " ".join(p.cmdline()) or p.exe()
        except (psutil.AccessDenied, psutil.Error):
            try:
                cmd = p.exe()
            except (psutil.AccessDenied, psutil.Error):
                cmd = name
    except (psutil.NoSuchProcess, psutil.Error):
        pass
    _meta_cache[pid] = (name, user, cmd)
    return name, user, cmd


def publish(mem_by_pid: dict[int, int], util_by_pid: dict[int, float]) -> None:
    pids = set(mem_by_pid) | set(util_by_pid)

    for dead in set(_meta_cache) - pids:
        _meta_cache.pop(dead, None)

    # Replace the whole metric families each cycle so exited processes disappear.
    DEDICATED.clear()
    UTILIZATION.clear()
    for pid in pids:
        name, user, cmd = process_meta(pid)
        labels = dict(pid=str(pid), process=name, username=user, command=cmd)
        if pid in mem_by_pid:
            DEDICATED.labels(**labels).set(mem_by_pid[pid])
        UTILIZATION.labels(**labels).set(min(util_by_pid.get(pid, 0.0), 100.0))


def main() -> int:
    ap = argparse.ArgumentParser(description="WDDM per-process GPU exporter")
    ap.add_argument("--bind-address", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=5052)
    ap.add_argument("--interval", type=float, default=2.0)
    args = ap.parse_args()

    start_http_server(args.port, addr=args.bind_address)
    print(f"gpu-mem-exporter listening on {args.bind_address}:{args.port}", file=sys.stderr)

    counters = GpuCounters()
    while True:
        try:
            publish(*counters.sample())
        except Exception as exc:  # keep the exporter alive across transient PDH hiccups
            print(f"update error: {exc!r}", file=sys.stderr)
        time.sleep(args.interval)


if __name__ == "__main__":
    raise SystemExit(main())
