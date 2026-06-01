# stop.ps1 - tear down the stack.
#
# Robust against uvx: `uvx nvitop-exporter` spawns a detached process tree
# (uvx -> nvitop-exporter.exe -> python -> python) whose worker is NOT a child
# of the PID start.ps1 recorded, so killing that one PID leaks the exporter.
# Instead we (1) kill every process in the nvitop-exporter command-line cohort,
# then (2) sweep anything still listening on our three ports.
. "$PSScriptRoot\config.ps1"

function Stop-Tree {
    param([int]$ProcId)
    if (-not $ProcId) { return $false }
    if (-not (Get-Process -Id $ProcId -ErrorAction SilentlyContinue)) { return $false }
    taskkill /PID $ProcId /T /F *> $null   # /T kills the whole child tree
    return $true
}

# Ports: start from config defaults, overlay any recorded at launch.
$ports = @{ exporter = $ExporterPort; gpumem = $GpuMemPort; prometheus = $PrometheusPort; grafana = $GrafanaPort }
if (Test-Path $PidFile) {
    $saved = Get-Content $PidFile -Raw | ConvertFrom-Json
    if ($saved.ports) {
        foreach ($name in @($ports.Keys)) {
            if ($saved.ports.$name) { $ports[$name] = $saved.ports.$name }
        }
    }
}

$killed = 0

# 1) Python exporter cohorts (matched by command line, since uvx/uv orphan them):
#    nvitop-exporter (uvx) and gpu_mem_exporter (uv run).
Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='nvitop-exporter.exe' OR Name='uvx.exe' OR Name='uv.exe'" |
    Where-Object { $_.CommandLine -match 'nvitop-exporter|gpu_mem_exporter' } |
    ForEach-Object { if (Stop-Tree $_.ProcessId) { $killed++; Write-Host "Stopped exporter   PID $($_.ProcessId) ($($_.Name))" } }

# 2) Anything still bound to our ports (covers Prometheus + Grafana, and any straggler).
foreach ($name in 'exporter', 'gpumem', 'prometheus', 'grafana') {
    if (-not $ports[$name]) { continue }
    $owners = (Get-NetTCPConnection -State Listen -LocalPort $ports[$name] -ErrorAction SilentlyContinue).OwningProcess |
        Select-Object -Unique
    foreach ($o in $owners) {
        if (Stop-Tree $o) { $killed++; Write-Host ("Stopped {0,-10} PID {1} (port {2})" -f $name, $o, $ports[$name]) }
    }
}

Remove-Item $PidFile -ErrorAction SilentlyContinue
if ($killed -eq 0) { Write-Host 'Nothing was running.' } else { Write-Host 'Done.' }
