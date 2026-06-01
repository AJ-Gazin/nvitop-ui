# tray.ps1 - system-tray front-end for the nvitop-ui stack.
#
# Click-to-run: starts all four processes (via start.ps1), parks a NotifyIcon in
# the system tray, and gives one obvious place to Open / Status / Restart / Quit.
# The hard requirement is GRACEFUL TEARDOWN: stop.ps1 runs on Quit *and* on any
# normal exit of the message loop (try/finally), and on Windows logoff/shutdown.
#
# Pure PowerShell + WinForms - no new dependencies (matches the stack's language).
# Launched with no console window via ..\nvitop-ui.vbs.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\config.ps1"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$script:DashboardUrl = "http://localhost:$GrafanaPort/d/nvitop-5090/nvitop-rtx-5090"

# --- Single-instance guard ---------------------------------------------------
# A second launch must not spawn a second icon or a second stack. If the mutex
# is already held, just surface the dashboard and bow out.
$createdNew = $false
$script:Mutex = [System.Threading.Mutex]::new($true, 'Global\nvitop-ui-tray', [ref]$createdNew)
if (-not $createdNew) {
    Start-Process $script:DashboardUrl
    return
}

# --- Helpers -----------------------------------------------------------------
function Show-Balloon {
    param(
        [string]$Title = 'nvitop-ui',
        [Parameter(Mandatory)][string]$Text,
        [System.Windows.Forms.ToolTipIcon]$Level = [System.Windows.Forms.ToolTipIcon]::Info
    )
    $script:Icon.ShowBalloonTip(4000, $Title, $Text, $Level)
}

function Wait-Grafana {
    # Poll Grafana's health endpoint so we open the browser only once it can
    # actually serve the dashboard (start.ps1 -NoBrowser skips its own wait).
    param([int]$TimeoutSec = 20)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $h = Invoke-RestMethod "http://localhost:$GrafanaPort/api/health" -TimeoutSec 2
            if ($h.database -eq 'ok') { return $true }
        } catch { }
        Start-Sleep -Milliseconds 800
    }
    return $false
}

function Invoke-Stack {
    # Runs start.ps1/stop.ps1 by path so they resolve config.ps1 via their own
    # $PSScriptRoot. start.ps1 uses `exit 1` on a port conflict; called with &,
    # that returns control here and sets $LASTEXITCODE (verified) - it does not
    # kill this process. Returns the script's exit code (0 = success).
    param([Parameter(Mandatory)][ValidateSet('start', 'stop', 'status')][string]$Name)
    $global:LASTEXITCODE = 0
    if ($Name -eq 'start') {
        & "$PSScriptRoot\start.ps1" -NoBrowser   # the tray opens the dashboard itself
    } else {
        & "$PSScriptRoot\$Name.ps1"
    }
    return [int]$global:LASTEXITCODE
}

# --- Tray icon + menu --------------------------------------------------------
$script:Icon = [System.Windows.Forms.NotifyIcon]::new()
$icoPath = Join-Path $PSScriptRoot 'assets\nvitop-ui.ico'
$script:Icon.Icon = if (Test-Path $icoPath) {
    [System.Drawing.Icon]::new($icoPath)
} else {
    [System.Drawing.SystemIcons]::Application   # fallback if the .ico is missing
}
$script:Icon.Text    = 'nvitop-ui - GPU dashboard'
$script:Icon.Visible = $true

$script:Ctx = [System.Windows.Forms.ApplicationContext]::new()

$openItem    = [System.Windows.Forms.ToolStripMenuItem]::new('Open Dashboard')
$statusItem  = [System.Windows.Forms.ToolStripMenuItem]::new('Status')
$restartItem = [System.Windows.Forms.ToolStripMenuItem]::new('Restart')
$quitItem    = [System.Windows.Forms.ToolStripMenuItem]::new('Quit')

$openDashboard = { Start-Process $script:DashboardUrl }

$openItem.Add_Click($openDashboard)
$script:Icon.Add_DoubleClick($openDashboard)   # double-click the icon = Open Dashboard

$statusItem.Add_Click({
    $out = (Invoke-Stack status 2>&1 | Out-String).Trim()
    if (-not $out) { $out = '(no output)' }
    [System.Windows.Forms.MessageBox]::Show(
        $out, 'nvitop-ui status',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
})

$restartItem.Add_Click({
    # Synchronous on the UI thread; the menu freezes for a few seconds (start.ps1
    # sleeps 4s before opening the browser). Acceptable for a quick restart.
    Invoke-Stack stop   | Out-Null
    $code = Invoke-Stack start
    if ($code -eq 0) {
        Show-Balloon -Text "Restarted -> $script:DashboardUrl"
    } else {
        Show-Balloon -Text 'Restart hit a port conflict - see scripts\config.ps1.' -Level Warning
    }
})

$quitItem.Add_Click({ $script:Ctx.ExitThread() })   # stop.ps1 runs in the finally below

$menu = [System.Windows.Forms.ContextMenuStrip]::new()
$menu.Items.AddRange(@(
    $openItem,
    $statusItem,
    $restartItem,
    [System.Windows.Forms.ToolStripSeparator]::new(),
    $quitItem
))
$script:Icon.ContextMenuStrip = $menu

# Run stop.ps1 on logoff/shutdown too (polish). SystemEvents needs the message
# pump that Application::Run provides. Guard it so an unavailable API can't break
# the tray; remember the handler so we can unsubscribe in finally.
$script:SessionEndingHandler = $null
try {
    $script:SessionEndingHandler = [Microsoft.Win32.SessionEndingEventHandler]{
        param($s, $e)
        try { Invoke-Stack stop | Out-Null } catch { }
    }
    [Microsoft.Win32.SystemEvents]::add_SessionEnding($script:SessionEndingHandler)
} catch {
    $script:SessionEndingHandler = $null
}

# --- Start the stack, then run the message loop ------------------------------
try {
    $code = Invoke-Stack start
    if ($code -eq 0) {
        Wait-Grafana | Out-Null               # let Grafana come up before opening
        Start-Process $script:DashboardUrl     # open the dashboard once, on launch
        Show-Balloon -Text "GPU dashboard ready -> http://localhost:$GrafanaPort"
    } else {
        # Most likely a port is in use (the stack may already be up another way).
        # Keep the tray alive so Open/Status/Restart/Quit still work.
        Show-Balloon -Text 'Stack did not start (port in use?). Try Restart, or edit scripts\config.ps1.' -Level Warning
    }

    [System.Windows.Forms.Application]::Run($script:Ctx)
}
finally {
    # Graceful teardown on every normal exit path (Quit, loop end, thrown error).
    # A forced kill skips finally - that's the only ungraceful case, and is
    # acceptable per the design.
    if ($script:SessionEndingHandler) {
        try { [Microsoft.Win32.SystemEvents]::remove_SessionEnding($script:SessionEndingHandler) } catch { }
    }
    try { Invoke-Stack stop | Out-Null } catch { }
    if ($script:Icon) {
        $script:Icon.Visible = $false
        $script:Icon.Dispose()
    }
    try { $script:Mutex.ReleaseMutex() } catch { }
    $script:Mutex.Dispose()
}
