# config.ps1 - single source of truth for nvitop-ui.
# Dot-sourced by install/start/stop/status. Edit ports HERE only.
#
# The defaults dodge Hyper-V/WinNAT reserved TCP ranges on this machine
# (3000 and 9090 are reserved). If start.ps1's pre-flight reports a collision,
# change the offending port below. List reserved ranges with:
#   netsh interface ipv4 show excludedportrange protocol=tcp

$ExporterPort   = 5050    # nvitop-exporter /metrics (NVML)
$GpuMemPort     = 5052    # gpu_mem_exporter /metrics (WDDM per-process VRAM)
$PrometheusPort = 9464    # Prometheus web/API
$GrafanaPort    = 3300    # Grafana UI

# --- Derived paths (do not edit) ---------------------------------------------
$RepoRoot = Split-Path -Parent $PSScriptRoot
$DataDir  = Join-Path $RepoRoot 'data'
$RunDir   = Join-Path $RepoRoot '.run'
$PidFile  = Join-Path $RunDir 'pids.json'

function Test-Port {
    <#
    .SYNOPSIS
        Reports whether a TCP port is usable on this host.
    .DESCRIPTION
        Checks two failure modes: (1) the port falls inside a Hyper-V/WinNAT
        reserved/excluded range, and (2) something is already listening on it.
        Returns a result object; .Free is $true only if neither applies.
    #>
    param([Parameter(Mandatory)][int]$Port)

    # 1) Hyper-V / WinNAT excluded ranges (netsh prints "Start Port  End Port").
    $reservedRange = $null
    try {
        foreach ($line in (netsh interface ipv4 show excludedportrange protocol=tcp 2>$null)) {
            if ($line -match '^\s*(\d+)\s+(\d+)\s*$') {
                $start = [int]$Matches[1]; $end = [int]$Matches[2]
                if ($Port -ge $start -and $Port -le $end) { $reservedRange = "$start-$end"; break }
            }
        }
    } catch { }

    # 2) Active listener.
    $listener = $null
    try { $listener = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue } catch { }

    [pscustomobject]@{
        Port     = $Port
        Reserved = [bool]$reservedRange
        Range    = $reservedRange
        InUse    = [bool]$listener
        Free     = (-not $reservedRange) -and (-not $listener)
    }
}
