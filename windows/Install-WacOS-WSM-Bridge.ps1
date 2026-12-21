<#
.SYNOPSIS
    One-click Windows host installer for the WacOS <-> WSM Compatibility Layer.
.DESCRIPTION
    Installs and configures:
      - macOS -> WacOS Notification & Appearance Sync bridge
      - macOS $HOME -> Windows drive mount (W:\ by default, requires SSHFS-Win)
      - SSH config & pinned known_hosts for the local WSM macOS guest
      - User logon Scheduled Tasks so bridges start automatically and silently
      - Optional: pushes and runs macos/install-guest.sh inside the running WSM macOS guest (-InstallGuest)
#>
param(
    [string]$WsmRoot = (Join-Path $env:LOCALAPPDATA 'Programs\WSM'),
    [int]$SshPort = 52222,
    [string]$GuestUser = 'wsm',
    [string]$DriveLetter = 'W:',
    [switch]$InstallGuest,
    [switch]$SkipHomeDrive
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$keyPath  = Join-Path $WsmRoot 'runtime\config\guest\id_ed25519'

Write-Host '=== WacOS <-> WSM Compatibility Layer Installer ===' -ForegroundColor Cyan

if (-not (Test-Path -LiteralPath $WsmRoot)) {
    throw "WSM installation not found at '$WsmRoot'. Install WSM first or pass -WsmRoot."
}
if (-not (Test-Path -LiteralPath $keyPath)) {
    throw "WSM guest SSH key not found at '$keyPath'. Complete WSM macOS setup first."
}

$notifDir = Join-Path $WsmRoot 'runtime\notification-bridge'
$fileDir  = Join-Path $WsmRoot 'runtime\wacos-file-access'
New-Item -ItemType Directory -Force -Path $notifDir, $fileDir | Out-Null

# 1. Copy Windows bridge scripts
Copy-Item (Join-Path $PSScriptRoot 'receive-wsm-notifications.ps1') (Join-Path $notifDir 'receive-wsm-notifications.ps1') -Force
Copy-Item (Join-Path $PSScriptRoot 'wsm-guest-appearance.rb')       (Join-Path $notifDir 'wsm-guest-appearance.rb')       -Force
Copy-Item (Join-Path $PSScriptRoot 'mount-wsm-home-drive.ps1')      (Join-Path $fileDir  'mount-wsm-home-drive.ps1')      -Force
Write-Host "[OK] Copied bridge scripts to $WsmRoot\runtime\" -ForegroundColor Green

# 2. Pin local WSM SSH host key (if VM is reachable) and write ssh_config
$knownHosts = Join-Path $notifDir 'wsm-known-hosts'
if (-not (Test-Path -LiteralPath $knownHosts)) {
    $scanned = & ssh-keyscan.exe -p $SshPort -T 3 127.0.0.1 2>$null
    if ($scanned) {
        $scanned | Set-Content -LiteralPath $knownHosts -Encoding ascii
        Write-Host "[OK] Pinned WSM guest SSH host key in $knownHosts" -ForegroundColor Green
    } else {
        New-Item -ItemType File -Force -Path $knownHosts | Out-Null
        Write-Warning "WSM guest not reachable on 127.0.0.1:$SshPort yet. Start macOS in WSM and re-run to pin host key."
    }
}

$sshConfigPath = Join-Path $fileDir 'ssh_config'
$keyForward = $keyPath.Replace('\', '/')
$khForward  = $knownHosts.Replace('\', '/')
@"
Host wsm-home
    HostName 127.0.0.1
    Port $SshPort
    User $GuestUser
    IdentityFile "$keyForward"
    UserKnownHostsFile "$khForward"
    StrictHostKeyChecking accept-new
    BatchMode yes
    IdentitiesOnly yes
    ServerAliveInterval 15
    ServerAliveCountMax 6
"@ | Set-Content -LiteralPath $sshConfigPath -Encoding ascii
Write-Host "[OK] Wrote $sshConfigPath" -ForegroundColor Green

# 3. Register user-level Logon Scheduled Tasks (no Admin required)
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

$notifScript = Join-Path $notifDir 'receive-wsm-notifications.ps1'
$notifAction = New-ScheduledTaskAction -Execute $psExe -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$notifScript`" -Watch"
Register-ScheduledTask -TaskName 'WacOS-WSM-NotificationBridge' -Action $notifAction -Trigger $trigger -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName 'WacOS-WSM-NotificationBridge' -ErrorAction SilentlyContinue
Write-Host '[OK] Registered & started task: WacOS-WSM-NotificationBridge' -ForegroundColor Green

if (-not $SkipHomeDrive) {
    $sshfsBin = Join-Path $env:ProgramFiles 'SSHFS-Win\bin\sshfs-win.exe'
    if (Test-Path -LiteralPath $sshfsBin) {
        $mountScript = Join-Path $fileDir 'mount-wsm-home-drive.ps1'
        $mountAction = New-ScheduledTaskAction -Execute $psExe -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$mountScript`" -DriveLetter $DriveLetter -SshPort $SshPort -GuestUser $GuestUser"
        Register-ScheduledTask -TaskName 'WacOS-WSM-HomeDrive' -Action $mountAction -Trigger $trigger -Settings $settings -Force | Out-Null
        Start-ScheduledTask -TaskName 'WacOS-WSM-HomeDrive' -ErrorAction SilentlyContinue
        Write-Host "[OK] Registered & started task: WacOS-WSM-HomeDrive ($DriveLetter)" -ForegroundColor Green
    } else {
        Write-Warning "SSHFS-Win not detected ($sshfsBin). Install WinFsp + SSHFS-Win to mount macOS home to $DriveLetter, then re-run."
    }
}

# 4. Optional: Push & run macOS guest installer automatically over SSH
if ($InstallGuest) {
    Write-Host '[*] Deploying unified macOS guest bridge over SSH...' -ForegroundColor Cyan
    $prebuiltTar = Join-Path $repoRoot 'macos\wacos-wsm-bridge-macos-v3.0.0.tar.gz'
    & ssh.exe -F $sshConfigPath wsm-home 'rm -rf /tmp/wacos-wsm-bridge && mkdir -p /tmp/wacos-wsm-bridge'
    if ($LASTEXITCODE -ne 0) { throw 'Could not connect to WSM macOS guest over SSH. Ensure WSM macOS is running.' }

    if (Test-Path -LiteralPath $prebuiltTar) {
        Write-Host '[*] Uploading pre-compiled WacOS WSM Bridge.app (no Xcode CLI tools required)...' -ForegroundColor Cyan
        & scp.exe -F $sshConfigPath $prebuiltTar 'wsm-home:/tmp/wacos-wsm-bridge/bundle.tar.gz'
        if ($LASTEXITCODE -ne 0) { throw 'Failed to upload pre-compiled macOS bridge bundle.' }
        & ssh.exe -F $sshConfigPath wsm-home 'tar -xzf /tmp/wacos-wsm-bridge/bundle.tar.gz -C /tmp/wacos-wsm-bridge && chmod +x /tmp/wacos-wsm-bridge/*.sh && /tmp/wacos-wsm-bridge/install-guest.sh && rm -rf /tmp/wacos-wsm-bridge'
    } else {
        $guestFiles = @('install-guest.sh', 'uninstall-guest.sh', 'wacos_wsm_bridge.m')
        foreach ($f in $guestFiles) {
            $local = Join-Path $repoRoot "macos\$f"
            & scp.exe -F $sshConfigPath $local "wsm-home:/tmp/wacos-wsm-bridge/$f"
            if ($LASTEXITCODE -ne 0) { throw "Failed to upload $f to macOS guest." }
        }
        & ssh.exe -F $sshConfigPath wsm-home 'chmod +x /tmp/wacos-wsm-bridge/*.sh && /tmp/wacos-wsm-bridge/install-guest.sh && rm -rf /tmp/wacos-wsm-bridge'
    }
    if ($LASTEXITCODE -ne 0) { throw 'macOS guest installation failed.' }
    Write-Host '[OK] Unified macOS guest bridge installed and running.' -ForegroundColor Green
}

Write-Host ''
Write-Host 'Installation complete! Run .\windows\Test-WacOS-WSM-Bridge.ps1 to verify.' -ForegroundColor Cyan
