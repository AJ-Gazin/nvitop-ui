# start.ps1 - pre-flight ports, render configs from config.ps1, launch the
# three processes (exporter / Prometheus / Grafana), record PIDs, open the UI.
#
# -NoBrowser : start the stack but don't auto-open Grafana (the tray app passes
#              this, since it surfaces the dashboard via its own Open Dashboard).
param([switch]$NoBrowser)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\config.ps1"

# --- Pre-flight ports --------------------------------------------------------
Write-Host '==> Pre-flight: checking ports...'
$bad = $false
foreach ($entry in @(
    @{ Name = 'exporter';   Port = $ExporterPort },
    @{ Name = 'gpu-mem';    Port = $GpuMemPort },
    @{ Name = 'prometheus'; Port = $PrometheusPort },
    @{ Name = 'grafana';    Port = $GrafanaPort }
)) {
    $r = Test-Port $entry.Port
    if ($r.Free) {
        Write-Host ("  [OK] {0,-10} {1}" -f $entry.Name, $r.Port) -ForegroundColor Green
    } else {
        $bad = $true
        $why = if ($r.Reserved) { "in Hyper-V/WinNAT reserved range $($r.Range)" } else { 'already in use' }
        Write-Host ("  [X]  {0,-10} {1}  ({2})" -f $entry.Name, $r.Port, $why) -ForegroundColor Red
    }
}
if ($bad) {
    Write-Host ''
    Write-Host 'Edit the offending port(s) in scripts\config.ps1 and re-run.' -ForegroundColor Yellow
    Write-Host 'Reserved ranges: netsh interface ipv4 show excludedportrange protocol=tcp'
    exit 1
}

# --- Directories -------------------------------------------------------------
$promData    = Join-Path $DataDir 'prometheus'
$grafData    = Join-Path $DataDir 'grafana'
$runProvDs   = Join-Path $RunDir 'provisioning\datasources'
$runProvDash = Join-Path $RunDir 'provisioning\dashboards'
New-Item -ItemType Directory -Force -Path $RunDir, $promData, $grafData, $runProvDs, $runProvDash | Out-Null

# --- Render configs (so every component agrees on ports/paths) ---------------
Write-Host '==> Rendering configs into .run\ ...'
$promCfg = Join-Path $RunDir 'prometheus.yml'
((Get-Content (Join-Path $RepoRoot 'prometheus\prometheus.yml') -Raw) `
    -replace '__EXPORTER_PORT__', $ExporterPort `
    -replace '__GPUMEM_PORT__', $GpuMemPort) |
    Set-Content -Path $promCfg -Encoding utf8

((Get-Content (Join-Path $RepoRoot 'grafana\provisioning\datasources\prometheus.yml') -Raw) `
    -replace 'http://localhost:\d+', "http://localhost:$PrometheusPort") |
    Set-Content -Path (Join-Path $runProvDs 'prometheus.yml') -Encoding utf8

$dashSrcDir = (Join-Path $RepoRoot 'grafana\dashboards') -replace '\\', '/'
((Get-Content (Join-Path $RepoRoot 'grafana\provisioning\dashboards\provider.yml') -Raw) `
    -replace '__DASHBOARDS_PATH__', $dashSrcDir) |
    Set-Content -Path (Join-Path $runProvDash 'provider.yml') -Encoding utf8

# --- Launch exporter ---------------------------------------------------------
Write-Host "==> Starting nvitop-exporter  127.0.0.1:$ExporterPort"
$exporter = Start-Process uvx `
    -ArgumentList 'nvitop-exporter', '--bind-address', '127.0.0.1', '--port', "$ExporterPort", '--interval', '1.0' `
    -WindowStyle Hidden -PassThru

# --- Launch gpu-mem-exporter (WDDM per-process VRAM; see scripts\gpu_mem_exporter.py)
Write-Host "==> Starting gpu-mem-exporter 127.0.0.1:$GpuMemPort"
$gpuMemScript = Join-Path $RepoRoot 'scripts\gpu_mem_exporter.py'
$gpumem = Start-Process uv `
    -ArgumentList 'run', '--script', $gpuMemScript, '--bind-address', '127.0.0.1', '--port', "$GpuMemPort", '--interval', '2' `
    -WindowStyle Hidden -PassThru

# --- Launch Prometheus -------------------------------------------------------
# Call the real prometheus.exe by path, NOT the Scoop shim: the shim injects its
# own --config.file (pointing at scoop\persist), and Prometheus rejects the flag
# being repeated once we add ours.
Write-Host "==> Starting Prometheus      127.0.0.1:$PrometheusPort"
$promExe = Join-Path (scoop prefix prometheus).Trim() 'prometheus.exe'
$prometheus = Start-Process $promExe `
    -ArgumentList "--config.file=$promCfg",
                  "--storage.tsdb.path=$promData",
                  '--storage.tsdb.retention.time=6h',
                  "--web.listen-address=127.0.0.1:$PrometheusPort" `
    -WindowStyle Hidden -PassThru

# --- Launch Grafana ----------------------------------------------------------
$gHome = (scoop prefix grafana).Trim()
$grafanaIni  = Join-Path $RepoRoot 'grafana\grafana.ini'
# Land on our dashboard, not Grafana's generic "Welcome to Grafana" home page.
# Injected here (not in grafana.ini) to keep the .ini path-portable.
$homeDash = Join-Path $RepoRoot 'grafana\dashboards\nvitop-5090.json'
$grafanaArgs = @(
    "--homepath=$gHome",
    "--config=$grafanaIni",
    "cfg:default.server.http_port=$GrafanaPort",
    "cfg:default.paths.data=$grafData",
    "cfg:default.paths.provisioning=$(Join-Path $RunDir 'provisioning')",
    "cfg:default.dashboards.default_home_dashboard_path=$homeDash"
)
$serverExe = Join-Path $gHome 'bin\grafana-server.exe'
Write-Host "==> Starting Grafana         127.0.0.1:$GrafanaPort  (homepath $gHome)"
if (Test-Path $serverExe) {
    $grafana = Start-Process $serverExe -ArgumentList $grafanaArgs `
        -WorkingDirectory $gHome -WindowStyle Hidden -PassThru
} else {
    # Newer Grafana ships a single grafana.exe with a `server` subcommand.
    $serverExe = Join-Path $gHome 'bin\grafana.exe'
    $grafana = Start-Process $serverExe -ArgumentList (@('server') + $grafanaArgs) `
        -WorkingDirectory $gHome -WindowStyle Hidden -PassThru
}

# --- Persist PIDs ------------------------------------------------------------
@{
    exporter   = $exporter.Id
    gpumem     = $gpumem.Id
    prometheus = $prometheus.Id
    grafana    = $grafana.Id
    ports      = @{ exporter = $ExporterPort; gpumem = $GpuMemPort; prometheus = $PrometheusPort; grafana = $GrafanaPort }
} | ConvertTo-Json | Set-Content -Path $PidFile -Encoding utf8

Write-Host ''
Write-Host "PIDs  exporter=$($exporter.Id)  gpumem=$($gpumem.Id)  prometheus=$($prometheus.Id)  grafana=$($grafana.Id)"
Write-Host 'Endpoints:'
Write-Host "  exporter    http://localhost:$ExporterPort/metrics"
Write-Host "  gpu-mem     http://localhost:$GpuMemPort/metrics"
Write-Host "  prometheus  http://localhost:$PrometheusPort"
Write-Host "  grafana     http://localhost:$GrafanaPort"
Write-Host ''
if ($NoBrowser) {
    Write-Host "Started. Open http://localhost:$GrafanaPort when Grafana has provisioned." -ForegroundColor Green
} else {
    Write-Host 'Opening Grafana (give it a few seconds to provision the dashboard)...' -ForegroundColor Green
    Start-Sleep -Seconds 4
    Start-Process "http://localhost:$GrafanaPort"
}
