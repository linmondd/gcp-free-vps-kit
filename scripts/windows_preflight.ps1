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

function Section($title) { Write-Host "`n== $title ==" -ForegroundColor Cyan }
function Ok($msg)   { Write-Host "  [OK]   $msg" -ForegroundColor Green }
function Warn($msg) { Write-Host "  [WARN] $msg" -ForegroundColor Yellow }
function Bad($msg)  { Write-Host "  [FAIL] $msg" -ForegroundColor Red }

$script:hypervisorBlockers = @()
$script:virtDisabled = $false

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
# Do NOT force [Console]::OutputEncoding = UTF8 before systeminfo: Chinese Windows
# emits GBK/CP936 and forcing UTF-8 causes mojibake and missed detections.
Section "虚拟化固件状态"
$si = systeminfo
$virtLines = $si | Select-String -Pattern 'Hyper-V|固件|虚拟化|Firmware|虚拟' | ForEach-Object { $_.Line.Trim() }
if ($virtLines) {
    $virtLines | ForEach-Object {
        # Do NOT paint everything green: "固件中已启用虚拟化: 否" is a failure.
        if ($_ -match '(:\s*|：\s*)(否|No|Disabled|未启用|未开启)\b' -or $_ -match '(否|Disabled|未启用|未开启)\s*$') {
            $script:virtDisabled = $true
            Warn $_
        } elseif ($_ -match '(是|Yes|Enabled|已启用)\s*$') {
            Ok $_
        } else {
            Write-Host "  [INFO] $_"
        }
    }
} else { Warn "无法读取 systeminfo 虚拟化信息，请自行确认 BIOS 中 VT-x/SVM 已开启" }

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
$wslFeatureEnabled = $false
$vmPlatformEnabled = $false
try {
    $wslFeatObj = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Windows-Subsystem-Linux -ErrorAction Stop
    if ($wslFeatObj.State -eq 'Enabled') {
        $wslFeatureEnabled = $true
        Ok "Microsoft-Windows-Subsystem-Linux: Enabled"
    } else {
        Warn "Microsoft-Windows-Subsystem-Linux: $($wslFeatObj.State)"
    }
} catch {
    Warn "读取 Microsoft-Windows-Subsystem-Linux 状态失败: $($_.Exception.Message)"
}
try {
    $vmpObj = Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -ErrorAction Stop
    if ($vmpObj.State -eq 'Enabled') {
        $vmPlatformEnabled = $true
        Ok "VirtualMachinePlatform: Enabled"
    } else {
        Warn "VirtualMachinePlatform: $($vmpObj.State)"
    }
} catch {
    Warn "读取 VirtualMachinePlatform 状态失败: $($_.Exception.Message)"
}

if ($wslFeatureEnabled -and $vmPlatformEnabled) {
    Ok "WSL2 所需功能已启用"
    $prevWslUtf8 = $env:WSL_UTF8
    try {
        $env:WSL_UTF8 = '1'
        $wslLines = @(wsl.exe -l -v 2>&1 | ForEach-Object { ("$_" -replace "`0", '').Trim() } | Where-Object { $_ -and $_ -notmatch '适用于|Linux 的 Windows' })
        if ($LASTEXITCODE -eq 0 -and $wslLines.Count -gt 0) {
            $wslLines | ForEach-Object { Ok $_ }
        } elseif ($wslLines.Count -gt 0) {
            $wslLines | ForEach-Object { Write-Host "  [INFO] $_" }
        }
    } catch { } finally {
        if ($null -eq $prevWslUtf8) { Remove-Item Env:WSL_UTF8 -ErrorAction SilentlyContinue } else { $env:WSL_UTF8 = $prevWslUtf8 }
    }
} else {
    Warn "WSL2 所需功能尚未全部启用。启用命令（需重启一次）:"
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

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
} catch { }
Add-Type -AssemblyName System.Net.Http

function Test-Google($name, $url, [switch]$UseSystemProxy) {
    $handler = New-Object System.Net.Http.HttpClientHandler
    # Direct test must NOT go through the Windows system proxy, otherwise an
    # already-proxied machine is misreported as "direct connection works".
    $handler.UseProxy = $UseSystemProxy.IsPresent
    $client = New-Object System.Net.Http.HttpClient -ArgumentList $handler
    $client.Timeout = [TimeSpan]::FromSeconds(6)
    $resp = $null
    try {
        # ANY HTTP response (200/302/403/404...) proves the host is reachable.
        # Invoke-WebRequest threw on 4xx, which made compute.googleapis.com and
        # dl.google.com (both answer 404 on these paths) always look "blocked".
        $resp = $client.GetAsync($url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        $code = [int]$resp.StatusCode
        $via = if ($UseSystemProxy) { '经系统代理' } else { '直连' }
        Ok "$name $via 可达 (HTTP $code)"
        return $true
    } catch {
        $msg = $_.Exception.Message
        if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
        $msg = $msg.Split([Environment]::NewLine)[0]
        if ($UseSystemProxy) { Warn "$name 经系统代理也不可达 → $msg" } else { Bad "$name 直连不可达（无 HTTP 响应）→ $msg" }
        return $false
    } finally {
        if ($null -ne $resp) { $resp.Dispose() }
        $client.Dispose()
        $handler.Dispose()
    }
}
$accountsOk = Test-Google 'accounts.google.com (登录页)' 'https://accounts.google.com/'
$apiOk      = Test-Google 'compute.googleapis.com (API)'  'https://compute.googleapis.com/'
$dlOk       = Test-Google 'dl.google.com (gcloud 离线包源)' 'https://dl.google.com/dl/cloudsdk/channels/rapid/'
if (-not $dlOk) {
    Warn "dl.google.com 直连不可达，gcloud 离线包下载需要代理或换网络"
}
if ((-not $accountsOk -or -not $apiOk) -and $proxyReg.ProxyEnable -eq 1) {
    Write-Host "  -- 兜底：经 Windows 系统代理再测一次 --"
    $accountsProxyOk = Test-Google 'accounts.google.com' 'https://accounts.google.com/' -UseSystemProxy
    $apiProxyOk      = Test-Google 'compute.googleapis.com' 'https://compute.googleapis.com/' -UseSystemProxy
    if ($accountsProxyOk -and $apiProxyOk) {
        Warn "Google 经 Windows 系统代理可达，但系统代理不会自动带进 WSL：WSL 里仍要配置 PROXY_URL"
    }
}

# ------------------------------------------------------------ 6. verdict
Section "结论与下一步"
if ($script:hypervisorBlockers) {
    Write-Host "  推荐路线：WSL1（避开安全软件拦截，零额外操作）" -ForegroundColor Yellow
    Write-Host "    见 docs/WINDOWS_CHINA.md 第 2/3 节：wsl --set-default-version 1 + wsl --import" -ForegroundColor DarkGray
} elseif ($script:virtDisabled) {
    Write-Host "  注意：systeminfo 报告 BIOS 虚拟化可能未启用" -ForegroundColor Yellow
    Write-Host "    请先在 BIOS 中开启 VT-x / SVM 后再装 WSL2，或直接改用 WSL1（零额外操作）" -ForegroundColor DarkGray
} elseif ($build -lt 19041) {
    Write-Host "  注意：当前 Windows 版本 (Build $build < 19041) 较旧" -ForegroundColor Yellow
    Write-Host "    请按 docs/WINDOWS_CHINA.md 第 2 节使用 DISM + wsl --import 安装路线" -ForegroundColor DarkGray
} else {
    Write-Host "  推荐路线：WSL2" -ForegroundColor Green
}

if (-not $accountsOk -or -not $apiOk) {
    Write-Host "  Google 域名直连不可达：首次 gcloud 登录前请先准备可用代理" -ForegroundColor Yellow
    Write-Host "    在 config.env 配置 PROXY_URL（脚本自动生效）" -ForegroundColor DarkGray
    Write-Host "    注意：WSL2 默认 NAT 下，Linux 里的 127.0.0.1 不是 Windows 主机！" -ForegroundColor Yellow
    Write-Host "    代理跑在 Windows 上时，请填 WSL 看到的宿主 IP（ip route show default 的网关），" -ForegroundColor DarkGray
    Write-Host "    或改用 WSL1 / mirrored 网络模式后才用 127.0.0.1。详见 docs/WINDOWS_CHINA.md 第 5.1 节" -ForegroundColor DarkGray
} else {
    Write-Host "  Google 域名直连可用：无需代理，按 README 主线走即可" -ForegroundColor Green
    Write-Host "  提示：如果你当前开启了 TUN 模式 VPN，直连检测也会显示可达；若关闭 VPN，WSL 内仍需配置 PROXY_URL。" -ForegroundColor DarkGray
}
Write-Host "`n  体检完成，全程未改动任何设置。" -ForegroundColor Cyan
