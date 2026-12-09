param(
    [string]$QtRoot = "$HOME\Qt\6.8.3\msvc2022_64",
    [string]$BuildDir = "build",
    [string]$OutDir = "dist\vox"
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
exit $LASTEXITCODE
