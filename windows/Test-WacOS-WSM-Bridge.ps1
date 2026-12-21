<#
.SYNOPSIS
    Diagnostic health check for the WacOS <-> WSM Compatibility Layer.
#>
param(
    [string]$WsmRoot = (Join-Path $env:LOCALAPPDATA 'Programs\WSM'),
    [string]$DriveLetter = 'W:'
)

$pass = 0; $fail = 0
function Check($name, [bool]$ok, $detail = '') {
    if ($ok) { $script:pass++; Write-Host "[PASS] $name $detail" -ForegroundColor Green }
    else     { $script:fail++; Write-Host "[FAIL] $name $detail" -ForegroundColor Red }
}

Check 'WacOSShell running' ([bool](Get-Process WacOSShell -ErrorAction SilentlyContinue))
Check 'WSM daemon (wsmd) running' ([bool](Get-Process wsmd -ErrorAction SilentlyContinue))

try {
    $integ = Invoke-RestMethod 'http://127.0.0.1:17421/api/settings/integration' -TimeoutSec 3
    Check 'WSM Integration API' ($integ.ok -and $integ.active) "(mode=$($integ.mode), guest=$($integ.guest_connected))"
} catch {
    Check 'WSM Integration API' $false '(endpoint not responding on 127.0.0.1:17421)'
}

$sshCfg = Join-Path $WsmRoot 'runtime\wacos-file-access\ssh_config'
Check 'SSH config present' (Test-Path -LiteralPath $sshCfg)
if (Test-Path -LiteralPath $sshCfg) {
    $agents = & ssh.exe -F $sshCfg -o ConnectTimeout=4 wsm-home 'launchctl list | grep -E "local\.wsm\.(wacos-bridge|wacos-dock-bridge|notification-bridge)"' 2>$null
    Check 'macOS guest SSH & LaunchAgent' ($LASTEXITCODE -eq 0 -and ($agents -join "`n") -match 'wacos-(dock-)?bridge') "($(($agents | Measure-Object).Count) agent(s) loaded)"
}

Check 'Notification bridge script' (Test-Path -LiteralPath (Join-Path $WsmRoot 'runtime\notification-bridge\receive-wsm-notifications.ps1'))
Check "macOS Home Drive ($DriveLetter)" (Test-Path -LiteralPath "$DriveLetter\")

Write-Host ''
Write-Host "Summary: $pass passed, $fail failed" -ForegroundColor Cyan
exit $(if ($fail -eq 0) { 0 } else { 1 })
