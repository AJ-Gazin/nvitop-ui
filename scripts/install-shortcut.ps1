# install-shortcut.ps1 - create Desktop + Start-Menu shortcuts for the tray app.
#
# A .lnk (unlike the raw .vbs) can be PINNED to the taskbar/Start and carries the
# custom icon. The shortcut launches wscript.exe on nvitop-ui.vbs, which starts
# the tray with no console window. Re-run any time to refresh the shortcuts.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\config.ps1"

$vbs = Join-Path $RepoRoot 'nvitop-ui.vbs'
$ico = Join-Path $PSScriptRoot 'assets\nvitop-ui.ico'
$wscript = Join-Path $env:WINDIR 'System32\wscript.exe'

if (-not (Test-Path $vbs)) { throw "Launcher not found: $vbs" }

$targets = @(
    (Join-Path ([Environment]::GetFolderPath('Desktop')) 'nvitop-ui.lnk'),
    (Join-Path ([Environment]::GetFolderPath('Programs')) 'nvitop-ui.lnk')   # Start Menu
)

$shell = New-Object -ComObject WScript.Shell
foreach ($lnk in $targets) {
    $s = $shell.CreateShortcut($lnk)
    $s.TargetPath       = $wscript
    $s.Arguments        = """$vbs"""
    $s.WorkingDirectory = $RepoRoot
    $s.Description       = 'nvitop-ui - native GPU dashboard (tray app)'
    if (Test-Path $ico) { $s.IconLocation = "$ico,0" }
    $s.Save()
    Write-Host "Created shortcut: $lnk" -ForegroundColor Green
}
[System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) | Out-Null
Write-Host ''
Write-Host 'Pin either shortcut to the taskbar/Start for one-click launch.' -ForegroundColor Cyan
