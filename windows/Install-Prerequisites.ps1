<#
.SYNOPSIS
    Detects and automatically installs missing Windows prerequisites for WacOS <-> WSM Bridge:
      - Windows OpenSSH Client (ssh.exe / scp.exe)
      - WinFsp (required for W:\ macOS Home Drive)
      - SSHFS-Win (required for W:\ macOS Home Drive)
      - Optional: Windhawk (for theme-aware Windows corner radius sync)
.DESCRIPTION
    Uses winget when available and falls back to downloading official GitHub release MSIs
    for WinFsp / SSHFS-Win. Only installs components that are actually missing.
#>
param(
    [switch]$IncludeHomeDriveDeps = $true,
    [switch]$IncludeWindhawk
)

$ErrorActionPreference = 'Stop'

function Test-OpenSsh {
    return (Test-Path 'C:\Windows\System32\OpenSSH\ssh.exe') -or [bool](Get-Command ssh.exe -ErrorAction SilentlyContinue)
}
function Test-WinFsp {
    return (Test-Path 'C:\Program Files (x86)\WinFsp\bin\winfsp-x64.dll') -or
           (Test-Path 'C:\Program Files\WinFsp\bin\winfsp-x64.dll')
}
function Test-SshfsWin {
    return (Test-Path 'C:\Program Files\SSHFS-Win\bin\sshfs-win.exe') -or
           (Test-Path 'C:\Program Files (x86)\SSHFS-Win\bin\sshfs-win.exe')
}
function Test-Windhawk {
    return (Test-Path 'C:\Program Files\Windhawk\windhawk.exe') -or
           (Test-Path (Join-Path $env:LOCALAPPDATA 'Programs\Windhawk\windhawk.exe'))
}

function Install-ViaWinget([string]$Id, [string]$Label) {
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) { return $false }
    Write-Host "[*] Installing $Label via winget ($Id)..." -ForegroundColor Cyan
    & $winget.Source install --exact --id $Id --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
    return ($LASTEXITCODE -eq 0)
}

function Install-GitHubMsi([string]$Repo, [string]$AssetRegex, [string]$Label) {
    Write-Host "[*] Downloading latest $Label MSI from GitHub ($Repo)..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $rel = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ 'User-Agent' = 'WacOS-WSM-Bridge-Setup' } -TimeoutSec 30
    $asset = $rel.assets | Where-Object { $_.name -match $AssetRegex } | Select-Object -First 1
    if (-not $asset) { throw "No matching MSI asset found in $Repo latest release." }
    $tmp = Join-Path $env:TEMP $asset.name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tmp -UseBasicParsing
    try {
        Write-Host "[*] Running msiexec for $($asset.name)..." -ForegroundColor Cyan
        $p = Start-Process msiexec.exe -ArgumentList "/i `"$tmp`" /qn /norestart" -Wait -PassThru
        if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) {
            throw "msiexec failed for $Label with exit code $($p.ExitCode)."
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '=== Checking WacOS <-> WSM Bridge Prerequisites ===' -ForegroundColor Cyan

# 1. OpenSSH Client
if (-not (Test-OpenSsh)) {
    Write-Host '[*] Installing Windows OpenSSH Client...' -ForegroundColor Cyan
    Add-WindowsCapability -Online -Name 'OpenSSH.Client~~~~0.0.1.0' | Out-Null
    Write-Host '[OK] Windows OpenSSH Client installed.' -ForegroundColor Green
} else {
    Write-Host '[OK] OpenSSH Client already installed.' -ForegroundColor Green
}

# 2. WinFsp + SSHFS-Win (for W:\ Home Drive)
if ($IncludeHomeDriveDeps) {
    if (-not (Test-WinFsp)) {
        if (-not (Install-ViaWinget 'WinFsp.WinFsp' 'WinFsp') -or -not (Test-WinFsp)) {
            Install-GitHubMsi 'winfsp/winfsp' '^winfsp-.*\.msi$' 'WinFsp'
        }
        Write-Host '[OK] WinFsp installed.' -ForegroundColor Green
    } else {
        Write-Host '[OK] WinFsp already installed.' -ForegroundColor Green
    }

    if (-not (Test-SshfsWin)) {
        if (-not (Install-ViaWinget 'SSHFS-Win.SSHFS-Win' 'SSHFS-Win') -or -not (Test-SshfsWin)) {
            Install-GitHubMsi 'winfsp/sshfs-win' '^sshfs-win-.*-x64\.msi$' 'SSHFS-Win'
        }
        Write-Host '[OK] SSHFS-Win installed.' -ForegroundColor Green
    } else {
        Write-Host '[OK] SSHFS-Win already installed.' -ForegroundColor Green
    }
}

# 3. Optional: Windhawk
if ($IncludeWindhawk) {
    if (-not (Test-Windhawk)) {
        if (-not (Install-ViaWinget 'RamenSoftware.Windhawk' 'Windhawk')) {
            Write-Warning 'Could not auto-install Windhawk via winget. Install from https://windhawk.net/ if desired.'
        } else {
            Write-Host '[OK] Windhawk installed.' -ForegroundColor Green
        }
    } else {
        Write-Host '[OK] Windhawk already installed.' -ForegroundColor Green
    }
}

Write-Host '[OK] Prerequisite check complete.' -ForegroundColor Cyan
