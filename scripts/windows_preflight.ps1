#Requires -RunAsAdministrator
# ==============================================================================
# gcp-free-vps-kit Windows pre-flight health check (read-only, changes nothing)
#
# Run in an ELEVATED PowerShell before installing WSL:
#   powershell -ExecutionPolicy Bypass -File scripts\windows_preflight.ps1
#
# It decides for you:
#   * WSL2 or WSL1 (detects security software known to block the hypervisor)
#   * whether you must prepare a proxy first (Google reachability test)
#   * which install route your Windows build supports
# ==============================================================================

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Section($title) { Write-Host "`n== $title ==" -ForegroundColor Cyan }
function Ok($msg)   { Write-Host "  [OK]   $msg" -ForegroundColor Green }
function Warn($msg) { Write-Host "  [WARN] $msg" -ForegroundColor Yellow }
function Bad($msg)  { Write-Host "  [FAIL] $msg" -ForegroundColor Red }

$script:hypervisorBlockers = @()

# ------------------------------------------------------------ 1. admin & OS
Section "系统环境"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Ok "已以管理员身份运行" } else { Bad "请用管理员身份运行 PowerShell 后重跑本脚本" }

$os = Get-CimInstance Win32_OperatingSystem
$build = [int]$os.BuildNumber
Ok "Windows $($os.Caption) (Build $build)"
if ($build -ge 19041) {
    Ok "支持 wsl.exe 内置命令 (Build >= 19041)"
} else {
    Warn "Build < 19041：没有内置 wsl.exe，需按 docs/WINDOWS_CHINA.md 第 2 节走 DISM + wsl --import 路线"
}

# ------------------------------------------------------------ 2. firmware virtualization
Section "虚拟化固件状态"
$si = systeminfo
$virtLines = $si | Select-String -Pattern 'Hyper-V|固件|虚拟化|Firmware|虚拟' | ForEach-Object { $_.Line.Trim() }
if ($virtLines) { $virtLines | ForEach-Object { Ok $_ } } else { Warn "无法读取 systeminfo 虚拟化信息，请自行确认 BIOS 中 VT-x/SVM 已开启" }

# ------------------------------------------------------------ 3. security software
Section "安全软件（hypervisor 拦截风险）"
$knownBlockers = '腾讯电脑管家|Tencent|QQPCMgr|360|火绒|Huorong|Kingsoft|联想电脑管家|2345安全'
$avList = @()
try {
    $avList = Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop | Select-Object -ExpandProperty displayName
} catch {}
if (-not $avList) {
    Ok "未检测到注册的安全软件"
} else {
    $avList | ForEach-Object { Ok "已安装: $_" }
    $hit = $avList | Where-Object { $_ -match $knownBlockers }
    if ($hit) {
        $script:hypervisorBlockers = $hit
        Warn "检测到已知会拦截 WSL2 hypervisor 的安全软件: $($hit -join ', ')"
        Warn "→ 建议直接使用 WSL1（本工具包全功能兼容），或卸载后重启再装 WSL2"
    }
}

# ------------------------------------------------------------ 4. WSL state
Section "WSL 状态"
$wslFeat = dism.exe /online /get-features /format:table | Select-String 'Microsoft-Windows-Subsystem-Linux|VirtualMachinePlatform'
if ($wslFeat) {
    $wslFeat | ForEach-Object { $_.Line.Trim() } | ForEach-Object { Ok $_ }
} else {
    Warn "读取功能状态失败"
}
$featEnabled = $wslFeat -match 'Enabled|已启用'
if ($featEnabled) {
    Ok "WSL 功能已启用"
    try {
        wsl.exe -l -v 2>$null | Out-Null
        wsl.exe -l -v 2>&1 | Where-Object { $_ -and $_ -notmatch '适用于|Linux 的 Windows' } | ForEach-Object { Ok $_ }
    } catch { }
} else {
    Warn "WSL 功能尚未启用。启用命令（需重启一次）:"
    Write-Host '    dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart' -ForegroundColor DarkGray
    Write-Host '    dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart' -ForegroundColor DarkGray
}

# ------------------------------------------------------------ 5. network reality
Section "网络连通性（决定要不要先备代理）"
$proxyReg = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
if ($proxyReg.ProxyEnable -eq 1) {
    Ok "系统代理已开启: $($proxyReg.ProxyServer)"
} else {
    Warn "系统代理未开启"
}
function Test-Google($name, $url) {
    try {
        $r = Invoke-WebRequest -Uri $url -Method Head -TimeoutSec 6 -UseBasicParsing -ErrorAction Stop
        Ok "$name 直连可达 (HTTP $($r.StatusCode))"
        return $true
    } catch {
        Bad "$name 不可达（被阻断）→ $($_.Exception.Message.Split([Environment]::NewLine)[0])"
        return $false
    }
}
$accountsOk = Test-Google 'accounts.google.com (登录页)' 'https://accounts.google.com/'
$apiOk      = Test-Google 'compute.googleapis.com (API)'  'https://compute.googleapis.com/'
try {
    $dl = Invoke-WebRequest -Uri 'https://dl.google.com/dl/cloudsdk/channels/rapid/' -Method Head -TimeoutSec 6 -UseBasicParsing -ErrorAction Stop
    Ok "dl.google.com (gcloud 离线包源) 可达 (HTTP $($dl.StatusCode))"
} catch {
    Warn "dl.google.com 不可达，gcloud 离线包下载会失败"
}

# ------------------------------------------------------------ 6. verdict
Section "结论与下一步"
if ($script:hypervisorBlockers) {
    Write-Host "  推荐路线：WSL1（避开安全软件拦截，零额外操作）" -ForegroundColor Yellow
    Write-Host "    见 docs/WINDOWS_CHINA.md 第 2/3 节：wsl --set-default-version 1 + wsl --import" -ForegroundColor DarkGray
} else {
    Write-Host "  推荐路线：WSL2" -ForegroundColor Green
}
if (-not $accountsOk -or -not $apiOk) {
    Write-Host "  Google 域名不可达：首次 gcloud 登录前请先准备可用代理" -ForegroundColor Yellow
    Write-Host "    然后在 config.env 写: PROXY_URL=`"http://127.0.0.1:<端口>`"（脚本自动生效）" -ForegroundColor DarkGray
    Write-Host "    没有代理时可用手机热点完成浏览器登录那 2 分钟（见 docs/WINDOWS_CHINA.md 第 5.3 节）" -ForegroundColor DarkGray
} else {
    Write-Host "  Google 域名直连可用：无需代理，按 README 主线走即可" -ForegroundColor Green
}
Write-Host "`n  体检完成，全程未改动任何设置。" -ForegroundColor Cyan
