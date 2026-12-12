param(
    [string]$QtRoot = "$HOME\Qt\6.8.3\msvc2022_64",
    [string]$BuildDir = "build",
    [string]$OutDir = "dist\vox",
    [switch]$Zip,
    [switch]$Installer
)

$ErrorActionPreference = "Stop"

$exeSrc = Join-Path $BuildDir "vox.exe"
if (-not (Test-Path $exeSrc)) {
    throw "$exeSrc not found. Run bin\build.ps1 first."
}

$windeployqt = Join-Path $QtRoot "bin\windeployqt.exe"
if (-not (Test-Path $windeployqt)) {
    throw "windeployqt.exe not found at $windeployqt"
}

$qtBin = Join-Path $QtRoot "bin"
$env:PATH = "$qtBin;$env:PATH"

if (Test-Path $OutDir) {
    Remove-Item -Recurse -Force $OutDir
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exeDst = Join-Path $OutDir "vox.exe"
Copy-Item $exeSrc $exeDst -Force

& $windeployqt --qmldir src --release $exeDst
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$ffmpegCmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
if ($ffmpegCmd) {
    Copy-Item $ffmpegCmd.Source (Join-Path $OutDir "ffmpeg.exe") -Force
} else {
    Write-Warning "ffmpeg.exe not found in PATH; skipping ffmpeg bundling."
}

Write-Output "=== Smoke Check: --version ==="
(& $exeDst --version | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Output "=== Smoke Check: status --json ==="
(& $exeDst status --json | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Output "=== Smoke Check: modes ==="
(& $exeDst modes | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($Zip) {
    $zipPath = Join-Path (Split-Path -Parent $OutDir) "vox-0.2.0-windows-x64.zip"
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
    Compress-Archive -Path (Join-Path $OutDir "*") -DestinationPath $zipPath -Force
    Write-Output "Created portable archive: $zipPath"
}

if ($Installer) {
    $iscc = Get-Command iscc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
    if (-not $iscc) {
        $candidate = "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
        if (Test-Path $candidate) { $iscc = $candidate }
    }
    if (-not $iscc) {
        throw "Inno Setup 6 (ISCC.exe) not found. Install Inno Setup 6 or run without -Installer."
    }
    & $iscc (Join-Path $PSScriptRoot "installer.iss")
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

exit 0
