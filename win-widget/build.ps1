# Build & install the GCP VPS tray widget. Run from the REPO ROOT:
#   powershell -ExecutionPolicy Bypass -File win-widget\build.ps1
# Uninstall (removes app + autostart, keeps settings):
#   powershell -ExecutionPolicy Bypass -File win-widget\build.ps1 -Uninstall
#
# No admin rights and no .NET SDK required: compiles with the csc.exe that
# ships with Windows, installs into %LOCALAPPDATA%, autostart under HKCU.
param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$dest = Join-Path $env:LOCALAPPDATA 'GcpVpsWidget'
$runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$exe = Join-Path $dest 'GcpVpsWidget.exe'

if ($Uninstall) {
    Stop-Process -Name 'GcpVpsWidget' -Force -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $runKeyPath -Name 'GcpVpsWidget' -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue
    Write-Host "已卸载 GcpVpsWidget。" -ForegroundColor Green
    return
}

# Locate the .NET Framework compiler that ships with Windows (no SDK needed).
$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '未找到 .NET Framework csc.exe' }

New-Item -ItemType Directory -Force -Path $dest | Out-Null

$src = Join-Path $PSScriptRoot 'GcpVpsWidget.cs'
& $csc /nologo /target:winexe /platform:anycpu /optimize+ `
    "/out:$exe" `
    /r:System.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Web.Extensions.dll `
    $src
if ($LASTEXITCODE -ne 0) { throw "编译失败 (exit $LASTEXITCODE)" }

# Default settings pointing at the WSL repo.
$settingsDir = $dest
$settingsFile = Join-Path $settingsDir 'settings.json'
if (-not (Test-Path $settingsFile)) {
    $defaultSettings = @{
        distro     = 'Ubuntu-22.04'
        repo       = '/root/gcp-free-vps-kit'
        pollSeconds = 120
    } | ConvertTo-Json
    [System.IO.File]::WriteAllText($settingsFile, $defaultSettings, (New-Object System.Text.UTF8Encoding($false)))
}

# Self-heal the WSL-side data feeder: CRLF line endings (e.g. the file was
# edited with Windows Notepad or extracted from a zip) would break bash.
$repoSetting = (Get-Content $settingsFile -Raw | ConvertFrom-Json).repo
if (-not [string]::IsNullOrWhiteSpace($repoSetting)) {
    try {
        wsl.exe -e bash -lc "sed -i 's/\r$//' '$repoSetting/win-widget/scripts/collect.sh' 2>/dev/null; true"
    } catch { }
}

Write-Host "编译完成: $exe" -ForegroundColor Green
Write-Host "设置文件: $settingsFile (distro/repo/pollSeconds)" -ForegroundColor DarkGray

$start = Read-Host "是否立即启动并设置开机自启? (Y/n)"
if ($start -ne 'n') {
    Set-ItemProperty -Path $runKeyPath -Name 'GcpVpsWidget' -Value $exe
    Start-Process $exe
    Write-Host "已启动。托盘右下角会出现绿色小油表图标，悬停看详情。" -ForegroundColor Green
} else {
    Write-Host "稍后手动运行: $exe" -ForegroundColor Yellow
}
