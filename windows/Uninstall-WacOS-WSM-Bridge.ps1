<#
.SYNOPSIS
    Cleanly removes the WacOS <-> WSM Compatibility Layer Windows tasks and bridge files
    without touching your WSM macOS VM or WacOS installation.
#>
param(
    [string]$WsmRoot = (Join-Path $env:LOCALAPPDATA 'Programs\WSM')
)

$ErrorActionPreference = 'Continue'
foreach ($task in 'WacOS-WSM-NotificationBridge','WacOS-WSM-HomeDrive') {
    Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "[OK] Removed scheduled task $task (if present)" -ForegroundColor Green
}

foreach ($dir in (Join-Path $WsmRoot 'runtime\notification-bridge'),(Join-Path $WsmRoot 'runtime\wacos-file-access')) {
    if (Test-Path -LiteralPath $dir) {
        Remove-Item -LiteralPath $dir -Recurse -Force
        Write-Host "[OK] Removed $dir" -ForegroundColor Green
    }
}
Write-Host '[OK] WacOS <-> WSM Windows bridge uninstalled.' -ForegroundColor Cyan
