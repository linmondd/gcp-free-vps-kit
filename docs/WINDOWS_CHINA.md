# 🪟 Windows 部署实战指南（WINDOWS_CHINA）

> 本指南是 [README](../README.md) Windows 章节的**网络受限环境加强版**。
> 如果你在 Windows 上遇到下表中的任何情况，请按本文操作；一切正常则回到 README 主线即可。

**什么时候需要这篇文档**

- 安装 WSL2 后报错"请启用虚拟机平台 / 请在 BIOS 中启用虚拟化"，但你的 CPU 明明支持虚拟化
- Microsoft Store / `wsl --install` 下载 Ubuntu 慢到不可用
- `apt` 安装 `google-cloud-cli` 时提示连接 `packages.cloud.google.com` 超时
- 浏览器打不开 `accounts.google.com`、`console.cloud.google.com`，或 gcloud 命令报 API 超时
- 想把节点一键导入 Windows 版 v2rayN 并自动开启系统代理

---

## 1. 网络现实速查（中国大陆）

| 资源 | 连通性 | 说明 |
| :--- | :--- | :--- |
| `dl.google.com` | ✅ 通常直连很快 | 谷歌 CDN 节点，gcloud 离线包走这里 |
| `cloud-images.ubuntu.com` | ✅ 通常直连很快（约 10MB/s） | Ubuntu WSL rootfs 官方源 |
| `github.com` | ✅ 基本可用 | 速度因运营商而异 |
| `packages.cloud.google.com`（gcloud apt 源） | ❌ 被阻断 | **不要走 apt 装 gcloud** |
| `accounts.google.com`（登录页） | ❌ 被阻断 | 登录必须借代理 |
| `compute.googleapis.com` 等 API | ❌ 被阻断 | gcloud 命令必须带代理 |
| **IAP 隧道**（VM 入站防火墙 `35.235.240.0/20:443`；本机连 `tunnel.cloudproxy.app:443` 与 OAuth/Compute API） | ⚠️ 需本机代理完成鉴权 | 实测部分网络可直连隧道数据面，但 `gcloud` 鉴权与 API 仍需代理 |

**结论**：gcloud 的一切 HTTPS API 和登录页都需要代理；`35.235.240.0/20` 是谷歌侧到 **VM 入站防火墙** 的来源网段，本机 IAP 客户端实际连接 `tunnel.cloudproxy.app:443` 与 OAuth/Compute API，因此启动 IAP 隧道前仍需保证代理可用。

---

## 2. 极速安装 WSL + Ubuntu（推荐 `wsl --import` 路线）

Microsoft Store 的 Ubuntu 安装包超过 1GB 且走 Azure 慢速通道；改用 Ubuntu 官方 rootfs 通常快 30 倍以上。

**前提**：已启用 Windows 功能（管理员 PowerShell 执行，装完需重启一次）：

```powershell
dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart
dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
# 重启电脑
```

**WSL2 能用的机器**（重启后）：

```powershell
wsl --set-default-version 2
```

> 若提示"WSL 2 需要更新内核组件"：下载安装微软内核更新包（**此包走 Azure，直连可能较慢，可挂在别的网络下下载一次永久使用**）：
> `https://wslstorestorage.blob.core.windows.net/wslblob/wsl_update_x64.msi`

```powershell
# 下载 Ubuntu 22.04 rootfs（约 340MB，实测可达 10MB/s）
curl.exe -L -o "$env:TEMP\ubuntu.tar.gz" "https://cloud-images.ubuntu.com/wsl/jammy/current/ubuntu-jammy-wsl-amd64-ubuntu22.04lts.rootfs.tar.gz"
# 校验 SHA256（可选但推荐）：对比 https://cloud-images.ubuntu.com/wsl/jammy/current/SHA256SUMS
wsl --import Ubuntu-22.04 "$env:LOCALAPPDATA\WSL\Ubuntu2204" "$env:TEMP\ubuntu.tar.gz" --version 2
```

**WSL2 被安全软件拦截的机器**（见第 3 节判断）：把上面最后一行换成 `--version 1` 即可，本工具包全部功能在 WSL1 下工作正常：

```powershell
wsl --set-default-version 1
wsl --import Ubuntu-22.04 "$env:LOCALAPPDATA\WSL\Ubuntu2204" "$env:TEMP\ubuntu.tar.gz" --version 1
```

> **红线不变**：仓库克隆到 WSL 自己的 Linux 目录（如 `/root/gcp-free-vps-kit`），不要放 `/mnt/c/...`，否则 SSH 私钥权限不受保护。

---

## 3. WSL2 起不来的头号元凶：安全软件拦截 hypervisor

**症状**：功能已启用、重启过、BIOS 虚拟化确认开启（`systeminfo` 中四项全是"是"），`wsl --import --version 2` 或启动发行版仍报：

> Please enable the Virtual Machine Platform Windows feature and ensure virtualization is enabled in the BIOS.

**根因**：腾讯电脑管家、360 安全卫士、火绒等安全软件的主动防御驱动会拦截 Windows hypervisor 启动。注意两个干扰项：

- AMD CPU 上 WMI 的 `VirtualizationFirmwareEnabled` 经常误报 `False`，以 `systeminfo` 输出为准；
- 该报错与"虚拟机平台"功能是否真的启用无关，纯粹是 hypervisor 起不来。

**检测**（管理员 PowerShell）：

```powershell
# 装了哪些安全软件
Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct | Select-Object displayName
```

**对策（二选一）**：

1. **换 WSL1（推荐，零成本）**：`wsl --set-default-version 1`，后续全部命令不变。本项目的 bash / python3 fcntl / chmod 600 / gcloud / IAP SSH 在 WSL1 下全部正常。
2. **坚持 WSL2**：卸载或彻底退出安全软件（仅退托盘不够，需卸载或关闭其内核防护后重启）。

如果拿不准，先跑一遍体检脚本（见第 6 节），它会直接告诉你该走哪条路。

---

## 4. 安装 gcloud（apt 源被墙时的官方离线包路线）

在 WSL 的 Ubuntu 内执行：

```bash
curl -fsSL -o /tmp/gcloud.tar.gz https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-linux-x86_64.tar.gz
# 可选但推荐：前往 Google Cloud CLI 官方文档核对对应版本的 SHA256（sha256sum /tmp/gcloud.tar.gz）
sudo tar -xzf /tmp/gcloud.tar.gz -C /usr/local
# 注意：解压出来的目录叫 google-cloud-sdk（不是 google-cloud-cli）
sudo ln -sf /usr/local/google-cloud-sdk/bin/gcloud  /usr/local/bin/gcloud
sudo ln -sf /usr/local/google-cloud-sdk/bin/gsutil /usr/local/bin/gsutil
gcloud --version
```

再装其余小工具：

```bash
sudo apt-get update && sudo apt-get install -y jq qrencode openssh-client curl python3 openssl sqlite3
```

> 验证安装时请直接运行 `gcloud --version` 看输出，**不要用** `gcloud --version | head -1` 的退出码判断成败（管道返回的是 `head` 的状态，会掩盖失败）。

---

## 5. 登录 gcloud 与代理配置

### 5.1 先配代理（重要）

本机有可用代理时，在 `config.env` 中加上一行（所有脚本自动生效）：

```bash
# 改成你本机代理的实际地址（注释建议单独一行）
PROXY_URL="http://127.0.0.1:7890"
```

> [!WARNING]
> **WSL2 用户注意**：WSL2 默认 NAT 模式下，Linux 里的 `127.0.0.1` 指向 **WSL 自己**，不是 Windows 主机。代理跑在 Windows 上时，二选一：
> - 把上面的地址改成 WSL 看到的宿主 IP（`ip route show default` 的网关地址，或 `/etc/resolv.conf` 里的 nameserver），并在代理软件里开启「允许来自局域网的连接」；
> - 或改用 WSL1（与 Windows 共享 localhost），又或在 `.wslconfig` 里开启 `networkingMode=mirrored`，这时才可以用 `127.0.0.1`。

或临时手动导出（仅当前终端会话）：

```bash
export HTTPS_PROXY=http://127.0.0.1:7890 HTTP_PROXY=http://127.0.0.1:7890
```

`deploy.sh`、`check_status.sh`、`generate_qr.sh`、`open_panel.sh`、`teardown.sh` 以及 macOS / Windows 监控组件都会读取 `PROXY_URL`（配置文件优先，其次是已导出的环境变量 `PROXY_URL` / `GCP_VPS_PROXY_URL`），`deploy.sh` 重写 `config.env` 时会保留这一项。

### 5.2 登录（WSL1 下通常可免复制授权码）

WSL1 与 Windows 共享 localhost。**注意：`gcloud` 本身不会读 `config.env`**——登录前先在当前终端按 5.1 的 `export HTTPS_PROXY=...` 导出代理，再运行：

```bash
gcloud auth login
```

gcloud 会打印链接并尝试拉起 Windows 浏览器；你在浏览器里完成 Google 登录并点"允许"后，页面回跳 `localhost:8085`，授权通常自动完成。

- 浏览器没自动打开：手动复制终端链接打开即可，不影响回跳完成。
- 个别 gcloud 版本在无浏览器检测时仍会要求把授权码贴回终端：照做即可，属正常流程。

### 5.3 完全没有代理的冷启动

首次登录 Google 必须有一次能访问 Google 的网络（境外漫游、境外网络或其他已可访问 Google 的线路均可，仅需登录那 2 分钟）。**普通手机热点和公司网络同样访问不了 Google**，不要把它们当成绕开封锁的办法。登录完成后服务器 SSH 管理走 IAP 隧道；但 `gcloud` 的 API 调用（含 `start-iap-tunnel` 前的鉴权）仍需 `PROXY_URL`。

---

## 6. 装机前体检（PowerShell，管理员）

克隆仓库后、动手装 WSL 之前，先跑一次：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\windows_preflight.ps1
```

它会自动检查并给出结论：

- 管理员权限、Windows 版本、虚拟化固件状态
- 是否装了会拦截 hypervisor 的安全软件 → **提前决定 WSL2 还是 WSL1，省一次重启**
- Google API 连通性 → 不通则提示先准备代理，并给出 `PROXY_URL` 写法

---

## 7. Windows 客户端一键接管（v2rayN）

前置步骤：先从官方仓库 [github.com/2dust/v2rayN/releases](https://github.com/2dust/v2rayN/releases) 下载带内核的压缩包（Windows 推荐带 `With-Core` / `SelfContained` 的发布包），解压到如 `C:\Users\<你的用户名>\Tools\v2rayN`，并**先双击启动一次 `v2rayN.exe`** 让它初始化生成 `guiConfigs\guiNDB.db`（之后脚本会自动关闭进程树再写入）。

部署完成后，在 WSL 内运行一条命令即可自动完成「导入节点 + 开启系统代理」，无需手动复制链接、按 Ctrl+V：

```bash
# 自动从 local/credentials.txt 读取节点链接
./scripts/setup_windows_client.sh --v2rayn-dir "/mnt/c/Users/<你的用户名>/Tools/v2rayN"

# 或手动指定 vless 链接
./scripts/setup_windows_client.sh --v2rayn-dir <路径> --uri 'vless://<UUID>@<IP>:443?...'
```

脚本做的事：校验 `ProfileItem` 全部字段 → 用 SQLite 备份 API 备份 `guiConfigs\guiNDB.db` → 幂等写入节点（重复跑不会产生重复节点）→ 补丁式修改 `guiNConfig.json`（只改当前节点和系统代理开关，保留你的其他设置）→ 按进程树停止并重启 v2rayN → 自动读取 `guiNConfig.json` 的 `Inbound[0].LocalPort`（缺省 `10808`）验证连通性。

> 说明：本脚本默认读取 `./local/credentials.txt`，可用 `--local-dir` 切换目录，但**不支持 `--config`**。手动导入备选：复制 `local/credentials.txt` 里的 `vless://...` 链接，在 v2rayN 主界面按 `Ctrl + V`。

---

## 8. 常见报错对照表

| 报错关键字 | 原因 | 解法 |
| :--- | :--- | :--- |
| `enable the Virtual Machine Platform ... BIOS` | 安全软件拦截 hypervisor | 第 3 节：换 WSL1 或卸安全软件 |
| `Failed to connect to packages.cloud.google.com` | gcloud apt 源被墙 | 第 4 节离线包 |
| `accounts.google.com` 浏览器打不开 | 登录页被墙 | 第 5.3 节换网络/代理 |
| gcloud 命令 `Connection timed out` | API 被墙 | config.env 配 `PROXY_URL` |
| 客户端连上但没网 / 系统代理不生效 | 配置文件放错目录或代理被关 | 用第 7 节脚本一键修复 |
