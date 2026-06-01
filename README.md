# nvitop-ui

A **native, on-demand Grafana dashboard for a local NVIDIA GPU**, built on top of
nvitop's official Prometheus exporter. Tuned for a single RTX 5090, but the
`$gpu` template variable keeps it correct for any single-GPU host.

No Docker. The whole point is to *free up* resources, so everything runs as
plain Windows processes you start and stop on demand:

```
uvx nvitop-exporter   127.0.0.1:5050   (GPU/host/process metrics via NVML)
uv run gpu_mem_exporter 127.0.0.1:5052  (per-process dedicated VRAM via WDDM)
        | scrape @2s
prometheus.exe        127.0.0.1:9464   (TSDB, 6h retention)
        | query
grafana-server.exe    127.0.0.1:3300   (auto-provisioned datasource + dashboard)
```

Nothing from nvitop is vendored — the exporter is always pulled fresh from PyPI
via `uvx`, so upstream updates just work.

### Why two exporters?

NVML (what nvitop reads) **cannot report per-process GPU memory or utilization
on Windows** — in WDDM mode it returns `NaN` for graphics processes. Task
Manager doesn't use NVML for those columns; it reads the Windows **GPU
performance counters**. So a small companion exporter
(`scripts/gpu_mem_exporter.py`) reads the same counters, filtered to the
physical GPU's LUID, and exposes (both labelled `{pid,process,username,command}`):

| Metric | Counter | Per-PID aggregation |
|---|---|---|
| `gpu_process_dedicated_memory_bytes` | `\GPU Process Memory(pid_*)\Local Usage` | sum of the process's segments |
| `gpu_process_utilization_percent` | `\GPU Engine(pid_*)\Utilization Percentage` | max across engines (3d/compute/copy/video…) |

The process table is built from these. Counters are added via PDH
`AddEnglishCounter` (so it works on non-English Windows too), and a single
persistent PDH query keeps the utilization rate counter smoothed over the poll
interval like Task Manager. (Verified: per-process dedicated memory sums under
the adapter total, which matches NVML and `nvidia-smi`.)

## Prerequisites

- **NVIDIA driver** + `nvidia-smi` on PATH (NVML is what the exporter reads).
- **[Scoop](https://scoop.sh)** — used to install Prometheus and Grafana.
- **[uv](https://docs.astral.sh/uv/)** — provides `uvx`, used to run `nvitop-exporter`.

## Quickstart

```powershell
# one time: installs prometheus + grafana via Scoop, warms the exporter
scripts\install.ps1

# start everything, then open Grafana (auto-loads the dashboard)
scripts\start.ps1

# check what's running
scripts\status.ps1

# stop everything
scripts\stop.ps1
```

`start.ps1` opens <http://localhost:3300> straight to the **nvitop - RTX 5090**
dashboard (anonymous admin, no login). Pass `-NoBrowser` to start the stack
without opening the browser.

## Run as an app (system tray)

No terminal needed. **Double-click `nvitop-ui.vbs`** (repo root) and the whole
stack starts behind a system-tray icon, then opens the dashboard once Grafana is
up; a balloon confirms when it's ready. The `.vbs` launches with no console
window and resolves the repo from its own location, so it works wherever the
repo lives. (Restart from the tray reuses your existing tab instead of spawning
a new one.)

Right-click the tray icon for:

| Menu | Action |
|---|---|
| **Open Dashboard** | open the Grafana dashboard (also: double-click the icon) |
| **Status** | show which components are listening |
| **Restart** | stop, then start the stack |
| **Quit** | **stop everything** and remove the icon |

**Quit (or logging off / shutting down) runs the same graceful teardown as
`stop.ps1`** — it kills the detached `uvx`/`uv` exporter workers and frees all
four ports, leaving nothing running. Launching a second time just opens the
dashboard (a named mutex keeps it to one instance).

Want a pinnable launcher? Run `scripts\install-shortcut.ps1` to drop Desktop +
Start-Menu shortcuts (with the custom icon) that you can pin to the taskbar.
Regenerate the icon any time with `uv run --script scripts\make-icon.py`.

## Endpoints

| Component | URL |
|---|---|
| nvitop-exporter metrics | http://localhost:5050/metrics |
| gpu-mem-exporter metrics | http://localhost:5052/metrics |
| Prometheus | http://localhost:9464 |
| Grafana | http://localhost:3300 |

## Ports & the Hyper-V reservation gotcha

Windows reserves TCP ranges for Hyper-V/WinNAT. On this machine the obvious
defaults are **reserved**: `3000` (Grafana) sits in `2960-3059` and `9090`
(Prometheus) in `9031-9130`. The ports above were chosen to dodge those ranges.

Ports live in **one place — `scripts/config.ps1`**. `start.ps1` pre-flights each
one (reserved-range check + in-use check) before launching and aborts with
guidance if there's a collision. Reserved ranges can shift on reboot; list them
with:

```powershell
netsh interface ipv4 show excludedportrange protocol=tcp
```

If a port collides, edit it in `scripts/config.ps1` and re-run `start.ps1` —
every component (Prometheus scrape target, Grafana datasource URL) is
re-rendered from that file, so they never drift.

## How it fits together

- `prometheus/prometheus.yml`, `grafana/provisioning/*`, and
  `grafana/grafana.ini` are **templates**. `start.ps1` renders runtime copies
  into `.run/` with the correct ports and absolute paths, leaving the tracked
  files machine-agnostic.
- Grafana is launched with `--homepath` pointed at its Scoop install dir
  (resolved via `scoop prefix grafana`) so it can find its `public/` web assets;
  data/provisioning paths are injected with `cfg:` overrides.
- TSDB retention is 6h and everything binds to `127.0.0.1` — minimal disk, no
  inbound exposure.

## Troubleshooting

- **Empty panels** — check both exporters are up (`:5050/metrics` should contain
  `gpu_utilization_Percentage`, `:5052/metrics` should contain
  `gpu_process_dedicated_memory_bytes`) and that Prometheus shows both targets
  UP at `http://localhost:9464/targets`.
- **Grafana won't start / blank page** — almost always a homepath issue;
  confirm `scoop prefix grafana` resolves and that `grafana-server.exe` (or
  `grafana.exe` on newer builds) exists under its `bin\`.
- **Process table empty** — the gpu-mem-exporter may not have detected the GPU
  LUID. Check `:5052/metrics`; if empty, confirm the GPU performance counters
  exist (`Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage'`).

## Metric naming note

nvitop's exporter sets a `unit=` on every Prometheus gauge, so `prometheus_client`
**appends the unit to the exposed metric name** (capitalization preserved) —
e.g. `gpu_utilization_Percentage`, `gpu_memory_used_MiB`, `gpu_power_usage_W`,
`gpu_temperature_C`.

Per-process dedicated GPU memory and utilization come from the companion
`gpu_mem_exporter` (see [Why two exporters?](#why-two-exporters)), not NVML, as
`gpu_process_dedicated_memory_bytes` and `gpu_process_utilization_percent`
(both labelled `{pid,process,username,command}`).

## Attribution

Built on top of [**nvitop**](https://github.com/XuehaiPan/nvitop) and its
`nvitop-exporter`, Apache-2.0 © Xuehai Pan. No nvitop code is copied or vendored
here. The dashboard is authored from scratch; nvitop's published reference
dashboard (grafana.com ID **22589**) was used only as a visual reference.

This repo is MIT licensed (see `LICENSE`).
