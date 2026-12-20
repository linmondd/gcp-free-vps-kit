# Build & install the GCP VPS tray widget. Run from the REPO ROOT:
#   powershell -ExecutionPolicy Bypass -File win-widget\build.ps1
# Uninstall (removes app + autostart, keeps settings.json and caches):
#   powershell -ExecutionPolicy Bypass -File win-widget\build.ps1 -Uninstall
# Purge uninstall (also removes settings.json and all caches):
#   powershell -ExecutionPolicy Bypass -File win-widget\build.ps1 -Uninstall -Purge
#
# No admin rights and no .NET SDK required: compiles with the csc.exe that
# ships with Windows, installs into %LOCALAPPDATA%, autostart under HKCU.
param(
    [switch]$Uninstall,
    [switch]$Purge
)

$ErrorActionPreference = 'Stop'

$dest = Join-Path $env:LOCALAPPDATA 'GcpVpsWidget'
$runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$exe = Join-Path $dest 'GcpVpsWidget.exe'

function Stop-RunningWidget {
    $procs = @(Get-Process -Name 'GcpVpsWidget' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 10; $i++) {
        if (-not (Get-Process -Name 'GcpVpsWidget' -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 200
    }
}

if ($Uninstall) {
    Stop-RunningWidget
    Remove-ItemProperty -Path $runKeyPath -Name 'GcpVpsWidget' -ErrorAction SilentlyContinue
    if ($Purge) {
        Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue
        Write-Host "已彻底卸载 GcpVpsWidget，并删除 settings.json 与缓存。" -ForegroundColor Green
    } else {
        Remove-Item -Force $exe -ErrorAction SilentlyContinue
        Write-Host "已卸载 GcpVpsWidget（已保留 settings.json 与缓存；如需全部删除请加 -Purge）。" -ForegroundColor Green
    }
    return
}

# Locate the .NET Framework compiler that ships with Windows (no SDK needed).
$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '未找到 .NET Framework csc.exe' }

New-Item -ItemType Directory -Force -Path $dest | Out-Null

# Stop any running instance so csc.exe does not hit CS0016 file-lock errors.
Stop-RunningWidget

$src = Join-Path $PSScriptRoot 'GcpVpsWidget.cs'
& $csc /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 /utf8output `
    "/out:$exe" `
    /r:System.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Web.Extensions.dll `
    $src
if ($LASTEXITCODE -ne 0) { throw "编译失败 (exit $LASTEXITCODE)" }

# Default settings pointing at the WSL repo (auto-detect the first installed distro).
$settingsDir = $dest
$settingsFile = Join-Path $settingsDir 'settings.json'
if (-not (Test-Path $settingsFile)) {
    $defaultDistro = 'Ubuntu-22.04'
    $prevWslUtf8 = $env:WSL_UTF8
    try {
        $env:WSL_UTF8 = '1'
        $detected = wsl.exe -l -q 2>$null | ForEach-Object { ("$_" -replace "`0", '').Trim() } | Where-Object { $_ } | Select-Object -First 1
        if ($detected) { $defaultDistro = $detected }
    } catch { } finally {
        if ($null -eq $prevWslUtf8) { Remove-Item Env:WSL_UTF8 -ErrorAction SilentlyContinue } else { $env:WSL_UTF8 = $prevWslUtf8 }
    }
    $defaultSettings = @{
        distro      = $defaultDistro
        repo        = '/root/gcp-free-vps-kit'
        pollSeconds = 120
    } | ConvertTo-Json
    [System.IO.File]::WriteAllText($settingsFile, $defaultSettings, (New-Object System.Text.UTF8Encoding($false)))
}

# Self-heal the WSL-side data feeder: CRLF line endings (e.g. the file was
# edited with Windows Notepad or extracted from a zip) would break bash.
$settingsObj = Get-Content $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
$repoSetting = $settingsObj.repo
$distroSetting = $settingsObj.distro
if (-not [string]::IsNullOrWhiteSpace($repoSetting) -and $repoSetting.StartsWith('/')) {
    try {
        $wslArgs = @()
        if (-not [string]::IsNullOrWhiteSpace($distroSetting)) {
            $wslArgs += @('-d', $distroSetting)
        }
        $wslArgs += @('-e', 'sed', '-i', 's/\r$//', '--', "$repoSetting/win-widget/scripts/collect.sh")
        & wsl.exe @wslArgs 2>$null | Out-Null
    } catch { }
}

Write-Host "编译完成: $exe" -ForegroundColor Green
Write-Host "设置文件: $settingsFile (distro/repo/pollSeconds)" -ForegroundColor DarkGray

$start = Read-Host "是否立即启动并设置开机自启? (Y/n)"
if ($start -ne 'n') {
    Set-ItemProperty -Path $runKeyPath -Name 'GcpVpsWidget' -Value ('"' + $exe + '"')
    Start-Process $exe
    Write-Host "已启动。托盘右下角会出现小油表图标，悬停看详情。" -ForegroundColor Green
} else {
    Write-Host "稍后手动运行: $exe" -ForegroundColor Yellow
}
