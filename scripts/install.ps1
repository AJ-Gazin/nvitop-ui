# install.ps1 - one-time setup: install Prometheus + Grafana via Scoop and
# verify uvx is available for nvitop-exporter. Idempotent; safe to re-run.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\config.ps1"

Write-Host '==> Checking Scoop...'
if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
    throw "Scoop not found. Install it first: https://scoop.sh"
}

Write-Host "==> Ensuring 'extras' bucket (grafana lives there)..."
if (-not (scoop bucket list | Select-String -SimpleMatch 'extras')) {
    scoop bucket add extras
}

Write-Host '==> Installing prometheus + grafana...'
scoop install prometheus grafana

Write-Host '==> Verifying uvx...'
if (-not (Get-Command uvx -ErrorAction SilentlyContinue)) {
    throw "uvx not found. Install uv so 'uvx nvitop-exporter' works: https://docs.astral.sh/uv/"
}

Write-Host '==> Warming nvitop-exporter (uvx downloads + caches it)...'
uvx nvitop-exporter --help | Out-Null

Write-Host ''
Write-Host 'Done. Launch the stack with:  scripts\start.ps1' -ForegroundColor Green
