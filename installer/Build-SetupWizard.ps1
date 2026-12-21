<#
.SYNOPSIS
    Builds the self-contained Windows Setup Wizard (WacOS-WSM-Bridge-Setup-v3.0.0.exe).
#>
param(
    [string]$Version = '3.0.0',
    [string]$WsmBinSource = 'F:\wacos-wsm-bridge\dist\win64',
    [string]$IconPath = 'F:\WSM-v3.0-029\assets\brand\wsm.ico'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$distDir  = Join-Path $repoRoot 'dist'
$stageDir = Join-Path $distDir 'wizard-payload-stage'
$payloadZip = Join-Path $distDir 'wizard-payload.zip'
$outExe   = Join-Path $distDir "WacOS-WSM-Bridge-Setup-v$Version.exe"

if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force }
if (Test-Path $payloadZip) { Remove-Item $payloadZip -Force }
New-Item -ItemType Directory -Force -Path $stageDir | Out-Null

# Stage bin, ui, windows, macos, README, LICENSE
foreach ($sub in 'bin','ui') {
    $src = Join-Path $WsmBinSource $sub
    if (-not (Test-Path $src)) { throw "Missing $src" }
    Copy-Item $src (Join-Path $stageDir $sub) -Recurse -Force
}
Copy-Item (Join-Path $repoRoot 'windows') (Join-Path $stageDir 'windows') -Recurse -Force
Copy-Item (Join-Path $repoRoot 'macos')   (Join-Path $stageDir 'macos')   -Recurse -Force
$prebuiltMac = Join-Path $distDir "wacos-wsm-bridge-macos-v$Version.tar.gz"
if (Test-Path -LiteralPath $prebuiltMac) {
    Copy-Item $prebuiltMac (Join-Path $stageDir "macos\wacos-wsm-bridge-macos-v$Version.tar.gz") -Force
}
Copy-Item (Join-Path $repoRoot 'README.md') (Join-Path $stageDir 'README.md') -Force
Copy-Item (Join-Path $repoRoot 'LICENSE')   (Join-Path $stageDir 'LICENSE')   -Force

Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stageDir, $payloadZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)

$fw = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319'
$csc = Join-Path $fw 'csc.exe'
$args = @(
    '/nologo'
    '/target:winexe'
    '/optimize+'
    '/platform:x64'
    "/out:$outExe"
    "/win32manifest:$(Join-Path $PSScriptRoot 'app.manifest')"
    "/resource:$payloadZip,WacOSWsmBridge.payload.zip"
    '/r:System.dll'
    '/r:System.Drawing.dll'
    '/r:System.Windows.Forms.dll'
    "/r:$fw\System.IO.Compression.dll"
    "/r:$fw\System.IO.Compression.FileSystem.dll"
    (Join-Path $PSScriptRoot 'SetupWizard.cs')
)
if (Test-Path $IconPath) {
    $args = @("/win32icon:$IconPath") + $args
}

& $csc @args
if ($LASTEXITCODE -ne 0) { throw "csc.exe failed with exit code $LASTEXITCODE" }

Remove-Item $stageDir -Recurse -Force
Remove-Item $payloadZip -Force

$hash = (Get-FileHash $outExe -Algorithm SHA256).Hash
$size = (Get-Item $outExe).Length
Write-Host "[OK] Built $outExe ($size bytes, SHA-256: $hash)" -ForegroundColor Green
