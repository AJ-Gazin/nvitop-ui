# status.ps1 - report liveness + endpoints.
#
# Liveness is judged by whether something is actually LISTENING on each port,
# not by a recorded PID: `uvx` detaches the exporter, so its recorded PID is
# unreliable. The port is the honest signal that the endpoint is up.
. "$PSScriptRoot\config.ps1"

$ports = @{ exporter = $ExporterPort; gpumem = $GpuMemPort; prometheus = $PrometheusPort; grafana = $GrafanaPort }
if (Test-Path $PidFile) {
    $saved = Get-Content $PidFile -Raw | ConvertFrom-Json
    if ($saved.ports) {
        foreach ($name in @($ports.Keys)) {
            if ($saved.ports.$name) { $ports[$name] = $saved.ports.$name }
        }
    }
}

$rows = foreach ($name in 'exporter', 'gpumem', 'prometheus', 'grafana') {
    $port  = $ports[$name]
    $owner = (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue).OwningProcess |
        Select-Object -First 1
    [pscustomobject]@{
        Component = $name
        Port      = $port
        Listening = [bool]$owner
        PID       = $owner
        Endpoint  = if ($name -in 'exporter', 'gpumem') { "http://localhost:$port/metrics" } else { "http://localhost:$port" }
    }
}
$rows | Format-Table -AutoSize
