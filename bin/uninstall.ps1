param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA "Programs\Vox")
)

$ErrorActionPreference = "Stop"

$running = Get-CimInstance Win32_Process -Filter "Name='vox.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($InstallDir, [System.StringComparison]::OrdinalIgnoreCase) }
foreach ($p in $running) {
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 250

$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
if (Test-Path $runKey) {
    Remove-ItemProperty -Path $runKey -Name "Vox" -ErrorAction SilentlyContinue
}

$startLink = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Vox.lnk"
if (Test-Path $startLink) { Remove-Item $startLink -Force -ErrorAction SilentlyContinue }

$desktopLink = Join-Path ([Environment]::GetFolderPath("Desktop")) "Vox.lnk"
if (Test-Path $desktopLink) { Remove-Item $desktopLink -Force -ErrorAction SilentlyContinue }

$arpKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vox"
if (Test-Path $arpKey) { Remove-Item $arpKey -Recurse -Force -ErrorAction SilentlyContinue }

if (Test-Path $InstallDir) {
    $runningFromSelf = $PSCommandPath -and $PSCommandPath.StartsWith($InstallDir, [System.StringComparison]::OrdinalIgnoreCase)
    if ($runningFromSelf) {
        Start-Process cmd.exe -WindowStyle Hidden -ArgumentList "/c", "ping 127.0.0.1 -n 2 >nul & rmdir /s /q `"$InstallDir`""
    } else {
        Remove-Item -Recurse -Force $InstallDir -ErrorAction SilentlyContinue
    }
}

Write-Output "Uninstalled Vox from $InstallDir"
