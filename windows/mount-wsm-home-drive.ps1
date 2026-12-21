param(
    [string]$DriveLetter = 'W:',
    [int]$SshPort = 52222,
    [string]$GuestUser = 'wsm'
)

$ErrorActionPreference = 'Stop'
$driver = Join-Path $env:ProgramFiles 'SSHFS-Win\bin\sshfs-win.exe'
$config = Join-Path $PSScriptRoot 'ssh_config'
$log    = Join-Path $PSScriptRoot 'mount.log'
if (!(Test-Path -LiteralPath $driver) -or !(Test-Path -LiteralPath $config)) { exit 1 }
if (Test-Path -LiteralPath "$DriveLetter\") { exit 0 }

$deadline = [DateTime]::UtcNow.AddSeconds(150)
do {
    $socket = New-Object System.Net.Sockets.TcpClient
    try {
        $pending = $socket.ConnectAsync('127.0.0.1', $SshPort)
        $ready = $pending.Wait(500) -and $socket.Connected
    } catch {
        $ready = $false
    } finally {
        $socket.Dispose()
    }
    if (!$ready) { Start-Sleep -Seconds 2 }
} while (!$ready -and [DateTime]::UtcNow -lt $deadline)
if (!$ready) { exit 2 }

if (Test-Path -LiteralPath "$DriveLetter\") { exit 0 }
& $driver cmd "wsm-home:/Users/$GuestUser" $DriveLetter '-F' $config '-f' '-o' 'reconnect,idmap=user' *> $log
exit $LASTEXITCODE
