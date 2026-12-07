param(
    [string]$QtRoot = "$HOME\Qt\6.8.3\msvc2022_64",
    [string]$BuildDir = "build"
)

$ErrorActionPreference = "Stop"

$vswhere = "C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswhere) {
    $vsPath = & $vswhere -latest -products * -property installationPath
    if ($vsPath) {
        $vcvars = Join-Path $vsPath "VC\Auxiliary\Build\vcvars64.bat"
        if (Test-Path $vcvars) {
            $envDump = cmd /c "`"$vcvars`" >nul && set"
            foreach ($line in $envDump) {
                if ($line -match '^([^=]+)=(.*)$') {
                    [System.Environment]::SetEnvironmentVariable($matches[1], $matches[2], "Process")
                }
            }
        }
    }
}

$qtBin = Join-Path $QtRoot "bin"
$env:PATH = "$qtBin;$env:PATH"

ctest --test-dir $BuildDir --output-on-failure -V
exit $LASTEXITCODE
