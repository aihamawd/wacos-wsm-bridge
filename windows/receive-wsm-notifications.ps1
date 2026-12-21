param(
    [string]$SnapshotFile,
    [string]$ReceiptFile = (Join-Path $PSScriptRoot 'wsm-notification-receipts.json'),
    [string]$KnownHostsFile = (Join-Path $PSScriptRoot 'wsm-known-hosts'),
    [string]$VerifyBundle,
    [switch]$VerifyOnly,
    [switch]$Watch,
    [switch]$Trace
)

$ErrorActionPreference = 'Stop'
Add-Type @"
using System;using System.Runtime.InteropServices;
public static class WsmNotificationWake {
 [DllImport("user32.dll",CharSet=CharSet.Unicode)]public static extern IntPtr FindWindow(string c,string t);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)]public static extern uint RegisterWindowMessage(string name);
 [DllImport("user32.dll")]public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
}
"@
function Get-WacOSNotificationWindow {
    $policy=(Get-ItemProperty 'HKCU:\Software\WSM\Integration' -Name PolicyV1 -ErrorAction SilentlyContinue).PolicyV1
    if($null -ne $policy -and ($policy -band 3) -eq 1){return [IntPtr]::Zero}
    return [WsmNotificationWake]::FindWindow('ShellNotificacoes',$null)
}
function Wake-WacOS {
    $h=Get-WacOSNotificationWindow
    if($h -ne [IntPtr]::Zero){[void][WsmNotificationWake]::PostMessage($h,[WsmNotificationWake]::RegisterWindowMessage('WacOS.WSM.NotificationReady.v1'),[IntPtr]::Zero,[IntPtr]::Zero)}
}

$bridgeId = 'WSM.Notifications'
$keyPath = "HKCU:\Software\Classes\AppUserModelId\$bridgeId"
if (-not (Test-Path -LiteralPath $keyPath)) {
    New-Item -Path $keyPath -Force | Out-Null
    New-ItemProperty -LiteralPath $keyPath -Name 'DisplayName' -Value 'macOS via WSM' -PropertyType String | Out-Null
}

[Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime] | Out-Null
[Windows.UI.Notifications.ToastNotification,Windows.UI.Notifications,ContentType=WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument,Windows.Data.Xml.Dom,ContentType=WindowsRuntime] | Out-Null
$history = [Windows.UI.Notifications.ToastNotificationManager]::History
$receipts = @{}
if (Test-Path -LiteralPath $ReceiptFile) {
    $storedReceipts = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $ReceiptFile -Raw)
    foreach ($receipt in $storedReceipts) {
        if ($receipt.id -and ([long]$receipt.time) -gt [DateTimeOffset]::UtcNow.AddDays(-2).ToUnixTimeMilliseconds()) {
            $receipts[$receipt.id] = [long]$receipt.time
        }
    }
}

$guestRoot = Join-Path $env:LOCALAPPDATA 'Programs\WSM\runtime\config\guest'
$sshArgs = @('-T', '-i', (Join-Path $guestRoot 'id_ed25519'), '-o', 'IdentitiesOnly=yes',
    '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', "UserKnownHostsFile=$KnownHostsFile",
    '-o', 'ConnectTimeout=3', '-o', 'ServerAliveInterval=3', '-o', 'ServerAliveCountMax=2', '-p', '52222', 'wsm@127.0.0.1')

function New-GuestCommand([string]$ShellScript) {
    $data = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ShellScript.Replace([string][char]13,'')))
    return "printf %s '$data' | /usr/bin/base64 -D | /bin/zsh -s"
}

function Read-Snapshot {
    if ($SnapshotFile) { return Get-Content -LiteralPath $SnapshotFile -Raw }
    $raw = & ssh.exe @sshArgs 'file="$HOME/Library/Caches/WSM/notifications/snapshot.json"; if [ -f "$file" ]; then /usr/bin/head -c 200000 "$file" | /usr/bin/base64; fi' 2>$null
    if ($LASTEXITCODE -eq 0 -and $raw) {
        $bytes = [Convert]::FromBase64String(($raw -join ''))
        return [Text.Encoding]::UTF8.GetString($bytes)
    }
}

$lastAppearance = ''
$nextAppearanceAttempt = [DateTime]::MinValue
$appearancePreference = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$appearanceSource = Join-Path $PSScriptRoot 'wsm-guest-appearance.rb'
$appearanceData = if (Test-Path -LiteralPath $appearanceSource -PathType Leaf) {
    [Convert]::ToBase64String([IO.File]::ReadAllBytes($appearanceSource))
}

function Sync-GuestAppearance {
    if (-not $appearanceData -or [DateTime]::UtcNow -lt $nextAppearanceAttempt) { return }
    $preference = Get-ItemProperty -LiteralPath $appearancePreference -ErrorAction SilentlyContinue
    $light = $preference.AppsUseLightTheme
    if ($null -eq $light) { $light = $preference.SystemUsesLightTheme }
    $mode = if ($light -eq 0) { 'dark' } else { 'light' }
    if ($mode -eq $lastAppearance) { return }

    $script:nextAppearanceAttempt = [DateTime]::UtcNow.AddSeconds(20)
    $command = "printf %s '$appearanceData' | /usr/bin/base64 -D | /usr/bin/ruby - $mode"
    $result = & ssh.exe @sshArgs $command 2>$null
    if ($LASTEXITCODE -eq 0 -and ($result -join '') -eq $mode) {
        $script:lastAppearance = $mode
        $script:nextAppearanceAttempt = [DateTime]::MinValue
        if ($Trace) { Write-Host "WSM guest appearance set to $mode" }
    }
}

function Get-NotificationBundle([object]$Item) {
    # Apple's notification sender belongs to the Tips Spotlight handler. The
    # actual Tips application owns the icon and uses com.apple.helpviewer.
    if ($Item.bundle -eq 'com.apple.tips') { return 'com.apple.helpviewer' }
    return [string]$Item.bundle
}

function Get-ToastAddress([object]$Item, [hashtable]$AppIds) {
    $candidate = 'WSM.App.' + (Get-NotificationBundle $Item)
    $identity = if ($AppIds.ContainsKey($candidate)) { $AppIds[$candidate] } else { $bridgeId }
    $title = [string]$Item.title
    $sender = [string]$Item.app
    if ($identity -eq $bridgeId -or -not $title) {
        $title = if ($title) { "$sender - $title" } else { $sender }
    }
    $digest = [Security.Cryptography.SHA256]::Create()
    try {
        $tag = [BitConverter]::ToString($digest.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$Item.id))).Replace('-', '').Substring(0, 16)
    } finally {
        $digest.Dispose()
    }
    [pscustomobject]@{AppId=$identity;Title=$title;Tag=$tag}
}

function Send-Notification([object]$Item, [hashtable]$AppIds) {
    $address = Get-ToastAddress $Item $AppIds
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml('<toast><visual><binding template="ToastGeneric"><text/><text/></binding></visual></toast>')
    $textNodes = $xml.GetElementsByTagName('text')
    [void]$textNodes.Item(0).AppendChild($xml.CreateTextNode($address.Title))
    [void]$textNodes.Item(1).AppendChild($xml.CreateTextNode([string]$Item.body))
    $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
    $toast.Tag = $address.Tag
    $toast.Group = 'WSM'
    $toast.SuppressPopup = ((Get-WacOSNotificationWindow) -ne [IntPtr]::Zero)
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($address.AppId).Show($toast)
    Wake-WacOS
    if ($SnapshotFile) {
        for ($attempt = 0; $attempt -lt 10; $attempt++) {
            if ($history.GetHistory($address.AppId) | Where-Object { $_.Tag -eq $address.Tag -and $_.Group -eq 'WSM' }) {
                return [pscustomobject]@{Stored=$true;AppId=$address.AppId;Tag=$address.Tag}
            }
            Start-Sleep -Milliseconds 200
        }
        throw "The test toast was not retained by Windows for $($address.AppId)."
    }
}

$appIds = @{}
$refreshApps = [DateTime]::MinValue
$iconAttempts = @{}
$api = 'http://127.0.0.1:17421'

function Resolve-NotificationApp([object]$Item) {
    $bundle = Get-NotificationBundle $Item
    $desired = 'WSM.App.' + $bundle
    if ($appIds.ContainsKey($desired) -or $iconAttempts.ContainsKey($bundle) -or
        $bundle -notmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,199}\z') { return }
    $iconAttempts[$bundle] = $true
    $query = @'
/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); var app=$.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier("BUNDLE_ID"); if (app && !app.isNil()) ObjC.unwrap(app.path);'
'@
    try {
        $command = New-GuestCommand ($query.Replace('BUNDLE_ID', $bundle))
        $path = (& ssh.exe @sshArgs $command 2>$null | Select-Object -First 1)
        if (-not $path -or $path -notmatch '\A/(?:System/)?Applications/.+\.app\z') { return }
        $job = Invoke-RestMethod "$api/api/apps/add-for-notifications" -Method Post -TimeoutSec 5 -ContentType 'text/plain; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($path))
        if (-not $job.ok) { return }
        $until = [DateTime]::UtcNow.AddSeconds(15)
        do {
            $details = Invoke-RestMethod "$api/api/apps/install/status" -TimeoutSec 3
            if ($details.job -eq $job.job -and $details.done -and -not $details.ok) { return }
            $entry = Get-StartApps | Where-Object AppID -eq $desired | Select-Object -First 1
            if ($entry) {
                $appIds[$desired] = $entry.AppID
                return
            }
            Start-Sleep -Milliseconds 500
        } while ([DateTime]::UtcNow -lt $until)
    } catch {
        # Some service-only publishers have no launchable Mac application.
    }
}

function Receive-Snapshot([string]$Raw) {
    if (-not $Raw -or $Raw.Length -gt 200000) { return }
    $script:snapshot = ConvertFrom-Json -InputObject $Raw
    if ($snapshot.state -ne 'ready' -or ([long]$snapshot.updated) -lt [DateTimeOffset]::UtcNow.AddSeconds(-30).ToUnixTimeMilliseconds()) {
        return
    }
    if ([DateTime]::UtcNow -ge $refreshApps) {
        $appIds.Clear()
        foreach ($app in (Get-StartApps | Where-Object AppID -like 'WSM.App.*')) {
            $appIds[$app.AppID] = $app.AppID
        }
        $script:refreshApps = [DateTime]::UtcNow.AddMinutes(1)
    }
    if ($VerifyOnly) { return }
    $changed = $false
    foreach ($item in @($snapshot.items) | Sort-Object delivered) {
        if (-not $item.id -or $receipts.ContainsKey([string]$item.id) -or ([long]$item.delivered) -lt [DateTimeOffset]::UtcNow.AddDays(-2).ToUnixTimeMilliseconds()) { continue }
        if (-not $SnapshotFile) { Resolve-NotificationApp $item }
        Send-Notification $item $appIds
        $receipts[[string]$item.id] = [long]$item.delivered
        $changed = $true
    }
    if ($changed) {
        $cutoff = [DateTimeOffset]::UtcNow.AddDays(-2).ToUnixTimeMilliseconds()
        foreach ($id in @($receipts.Keys)) {
            if ($receipts[$id] -lt $cutoff) { $receipts.Remove($id) }
        }
        $entries = @($receipts.GetEnumerator() | ForEach-Object { @{id=$_.Key;time=$_.Value} })
        ConvertTo-Json -InputObject $entries -Compress | Set-Content -LiteralPath "$ReceiptFile.tmp" -Encoding UTF8
        if (Test-Path -LiteralPath $ReceiptFile) {
            [IO.File]::Replace("$ReceiptFile.tmp", $ReceiptFile, [NullString]::Value)
        } else {
            Move-Item -LiteralPath "$ReceiptFile.tmp" -Destination $ReceiptFile
        }
    }
}

function Start-SnapshotStream {
    $cfg=Join-Path $env:LOCALAPPDATA 'Programs\WSM\runtime\wacos-file-access\ssh_config'
    $remote=@'
file="$HOME/Library/Caches/WSM/notifications/snapshot.json"
while :; do
  if [ -f "$file" ]; then /usr/bin/head -c 200000 "$file" | /usr/bin/base64 | /usr/bin/tr -d '\n'; fi
  printf '\n'
  /bin/sleep 0.5
done
'@
    $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($remote.Replace([string][char]13,'')))
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $info.Arguments='-T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=3 -o ServerAliveInterval=3 -o ServerAliveCountMax=2 -F "'+$cfg+'" wsm-home "printf %s '+$encoded+' | /usr/bin/base64 -D | /bin/sh"'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    $proc=[Diagnostics.Process]::Start($info)
    $proc.BeginErrorReadLine()
    return $proc
}
function Stop-SnapshotStream($proc){
    if($proc){try{if(!$proc.HasExited){$proc.Kill();[void]$proc.WaitForExit(2000)}}catch{}finally{try{$proc.Dispose()}catch{}}}
}
if ($Watch) {
    $mutex = [Threading.Mutex]::new($false, 'Local\WSM.NotificationReceiver')
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { return }
        $proc=$null;$pending=$null;$nextStatus=[DateTime]::MinValue;$lastLine=[DateTime]::UtcNow;$lastHealth=[DateTime]::MinValue
        try{
            while ($true) {
                try {
                    if([DateTime]::UtcNow -ge $nextStatus){
                        $nextStatus=[DateTime]::UtcNow.AddSeconds(2)
                        $status=Invoke-RestMethod "$api/api/stream/status" -TimeoutSec 2
                        if(!$status.watching){
                            Stop-SnapshotStream $proc;$proc=$null;$pending=$null
                            Start-Sleep -Milliseconds 500;continue
                        }
                        if(!$proc){
                            $proc=Start-SnapshotStream;$pending=$proc.StandardOutput.ReadLineAsync();$lastLine=[DateTime]::UtcNow
                        }
                    }
                    if(!$proc){Start-Sleep -Milliseconds 200;continue}
                    if($pending.Wait(250)){
                        $line=$pending.Result
                        if($null -eq $line){throw 'Snapshot stream ended'}
                        $lastLine=[DateTime]::UtcNow
                        $pending=$proc.StandardOutput.ReadLineAsync()
                        if($line.Length -gt 0 -and $line.Length -le 270000){
                            $raw=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($line))
                            Receive-Snapshot $raw
                            if(([DateTime]::UtcNow-$lastHealth).TotalSeconds -ge 5){
                                @{state="connected";pid=$PID;ssh_pid=$proc.Id;updated=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds();receipts=$receipts.Count}|ConvertTo-Json -Compress|Set-Content (Join-Path $PSScriptRoot "receiver-health.json") -Encoding UTF8
                                $lastHealth=[DateTime]::UtcNow
                            }
                        }
                    }
                    if(([DateTime]::UtcNow-$lastLine).TotalSeconds -gt 8){throw 'Snapshot stream stalled'}
                } catch {
                    Stop-SnapshotStream $proc;$proc=$null;$pending=$null
                    $nextStatus=[DateTime]::MinValue
                    @{state="reconnecting";pid=$PID;updated=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds();error_type=$_.Exception.GetType().Name}|ConvertTo-Json -Compress|Set-Content (Join-Path $PSScriptRoot "receiver-health.json") -Encoding UTF8 -ErrorAction SilentlyContinue
                    if($Trace){Write-Host "WSM notification stream reconnecting"}
                    Start-Sleep -Seconds 1
                }
            }
        }finally{Stop-SnapshotStream $proc}
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
} else {
    Receive-Snapshot (Read-Snapshot)
}

if ($VerifyBundle) {
    $item = $snapshot.items | Where-Object bundle -eq $VerifyBundle | Sort-Object delivered -Descending | Select-Object -First 1
    if (-not $item) { throw 'The macOS snapshot did not contain the requested sender.' }
    $address = Get-ToastAddress $item $appIds
    if ($address.AppId -eq $bridgeId) { throw 'The requested app does not have its own Windows identity and icon.' }
    for ($attempt = 0; $attempt -lt 12; $attempt++) {
        if ($history.GetHistory($address.AppId) | Where-Object { $_.Tag -eq $address.Tag -and $_.Group -eq 'WSM' }) { break }
        Start-Sleep -Milliseconds 250
    }
    if ($attempt -eq 12) { throw 'Windows did not retain the guest notification.' }
    $check = & (Join-Path $PSScriptRoot 'check-wsm-notification-history.ps1') -ExpectedAppId $address.AppId -ExpectedTitle $address.Title -ExpectedBody $item.body
    if (-not $check.CardSeen) { throw 'The notification is missing from the API used by WacOS.' }
    [pscustomobject]@{GuestSender=$VerifyBundle;WindowsIdentity=$address.AppId;Stored=$true;VisibleToWacOS=$true;AppLogoAvailable=$check.AppLogoAvailable}
}


