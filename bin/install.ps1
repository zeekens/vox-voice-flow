param(
    [string]$SourceDir = "dist\vox",
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA "Programs\Vox"),
    [switch]$DesktopShortcut,
    [switch]$LaunchAtStartup
)

$ErrorActionPreference = "Stop"

$srcExe = Join-Path $SourceDir "vox.exe"
if (-not (Test-Path $srcExe)) {
    throw "$srcExe not found. Run bin\package.ps1 first."
}

$running = Get-CimInstance Win32_Process -Filter "Name='vox.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($InstallDir, [System.StringComparison]::OrdinalIgnoreCase) }
foreach ($p in $running) {
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 250

if (Test-Path $InstallDir) {
    Remove-Item -Recurse -Force $InstallDir
}
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item (Join-Path $SourceDir "*") $InstallDir -Recurse -Force

$uninstallScript = Join-Path $PSScriptRoot "uninstall.ps1"
if (Test-Path $uninstallScript) {
    Copy-Item $uninstallScript (Join-Path $InstallDir "uninstall.ps1") -Force
}

$installExe = Join-Path $InstallDir "vox.exe"
$wsh = New-Object -ComObject WScript.Shell

$startMenuDir = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
New-Item -ItemType Directory -Force -Path $startMenuDir | Out-Null
$startLink = $wsh.CreateShortcut((Join-Path $startMenuDir "Vox.lnk"))
$startLink.TargetPath = $installExe
$startLink.WorkingDirectory = $InstallDir
$startLink.IconLocation = "$installExe,0"
$startLink.Description = "Vox Voice Dictation"
$startLink.Save()

if ($DesktopShortcut) {
    $desktopDir = [Environment]::GetFolderPath("Desktop")
    $deskLink = $wsh.CreateShortcut((Join-Path $desktopDir "Vox.lnk"))
    $deskLink.TargetPath = $installExe
    $deskLink.WorkingDirectory = $InstallDir
    $deskLink.IconLocation = "$installExe,0"
    $deskLink.Description = "Vox Voice Dictation"
    $deskLink.Save()
}

if ($LaunchAtStartup) {
    $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
    if (-not (Test-Path $runKey)) { New-Item -Path $runKey -Force | Out-Null }
    Set-ItemProperty -Path $runKey -Name "Vox" -Value "`"$installExe`" --tray"
}

$arpKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vox"
New-Item -Path $arpKey -Force | Out-Null
Set-ItemProperty -Path $arpKey -Name "DisplayName" -Value "Vox"
Set-ItemProperty -Path $arpKey -Name "DisplayVersion" -Value "0.1.0"
Set-ItemProperty -Path $arpKey -Name "Publisher" -Value "Vox"
Set-ItemProperty -Path $arpKey -Name "DisplayIcon" -Value "$installExe,0"
Set-ItemProperty -Path $arpKey -Name "InstallLocation" -Value $InstallDir
$uninstallTarget = Join-Path $InstallDir "uninstall.ps1"
Set-ItemProperty -Path $arpKey -Name "UninstallString" -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$uninstallTarget`" -InstallDir `"$InstallDir`""
Set-ItemProperty -Path $arpKey -Name "NoModify" -Type DWord -Value 1
Set-ItemProperty -Path $arpKey -Name "NoRepair" -Type DWord -Value 1

Write-Output "Installed Vox to $InstallDir"
