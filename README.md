<div align="center">

# ☁️ gcp-free-vps-kit

**零基础也能一键搭建的 Google Cloud 永久免费层专属 VPS 工具包**

自带 **190G 预警 / 200G 自动断代理** 网卡级防超额守护 · **小火箭 / v2rayN / v2rayNG** 开箱导入 · **macOS 菜单栏 / Windows 托盘实时流量油表**

<p>
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-blue.svg?style=flat-square" />
  <img alt="Platform: macOS, Linux & Windows" src="https://img.shields.io/badge/Platform-macOS%20%7C%20Linux%20%7C%20Windows-lightgrey.svg?style=flat-square" />
  <img alt="Google Cloud Always Free" src="https://img.shields.io/badge/GCP-Always%20Free-4285F4?style=flat-square&logo=googlecloud&logoColor=white" />
  <img alt="Egress Guard: 190G / 200G" src="https://img.shields.io/badge/Guard-190G%20%E9%A2%84%E8%AD%A6%20%2F%20200G%20%E6%96%AD%E4%BB%A3%E7%90%86-2ea44f?style=flat-square" />
  <img alt="Zero Secrets in Repo" src="https://img.shields.io/badge/%E9%9A%90%E7%A7%81-%E9%9B%B6%E6%95%8F%E6%84%9F%E4%BF%A1%E6%81%AF%E5%85%A5%E5%BA%93-success?style=flat-square" />
</p>

[一句话了解](#-它到底是什么) · [🤖 让 AI 帮你装](#-让-ai-帮你装最省心方式) · [新手名词速查](#-新手名词速查) · [保姆级 4 步上手](#-保姆级-4-步上手) · [计费红线](#-计费与安全红线速查) · [日常操作](#-日常最常用的-4-条命令) · [常见问题](#-小白最常问的-6-个问题) · [文档导航](#-延伸文档导航)

</div>

---

## 💡 它到底是什么

如果你觉得每年买商业 VPN 贵、线路不稳定、还担心隐私，只要你有一个 **Google Cloud 账号**，就可以用谷歌官方的 **Always Free（永久免费层）**，在 **5～10 分钟** 内拥有一台只属于你自己的美国服务器，配合小火箭（Shadowrocket）或 v2rayNG 上网。

但这不是一篇需要你手工复制几十段命令的教程，而是一套 **把所有坑都提前堵好的一键脚本**：

- ✅ **不怕点错产生天价账单**：自动锁定免费机房、免费机型、免费硬盘和带 200G 免费流量的网络层，还内置 **两层网卡级保险丝**（190G 提醒、200G 自动掐断代理、下月自动恢复）。
- ✅ **不用懂 Linux 服务器运维**：建机器、开加速、关危险端口、装代理面板、生成扫码图片，全部自动完成。
- ✅ **不用担心泄露个人隐私**：仓库里 **没有任何个人账号、IP 或密码**；所有属于你自己的密钥、二维码和配置都会隔离放在本地已被 `.gitignore` 忽略的 `local/` 和 `config.env` 里。**仓库本身可以放心分享给朋友；但 `local/` 和 `config.env` 只能你自己备份**——里面有 SSH 私钥、面板密码、API Token、节点链接和二维码，不要分享或上传（敏感数据边界与泄露后的处理见 [SECURITY.md](SECURITY.md)）。

> [!IMPORTANT]
> **先说清楚费用，绝不画“绝对零元”的饼：**
>
> - **长期免费部分（Always Free）**：1 台指定美国区域的 `e2-micro` 小型服务器 + `30GB` 标准硬盘（`pd-standard`）+ 每月前 `200 GiB` `STANDARD` 网络层出站流量（**包含发往中国大陆方向的流量**）。
> - **唯一通常计费的部分（公网 IPv4）**：官方免费额度仅含每月 `1 小时`，超出后按公开价 **`$0.005/小时`** 计费，满月约 **`$3.65–$3.72/月`**。如果你符合条件并领取了 Google 开发者每月的 **`$10/月`** 赠金（或其他促销赠金），即可全额抵扣。

---

## 🤖 让 AI 帮你装（最省心方式）

不想一步步复制命令？把下面**整段话**复制给你的 AI（如 WorkBuddy、Kimi、豆包等任意 AI 助手），它会替你完成剩下的全部操作——**你只需要配合两件事：重启一次电脑、在浏览器里登录一次 Google 账号**。

````text
请帮我完成 gcp-free-vps-kit（https://github.com/linmondd/gcp-free-vps-kit）的部署，我的环境是 Windows 电脑。请严格按仓库 docs/WINDOWS_CHINA.md 的指引执行，遇到问题先自行排查并把结论告诉我。全程只有两件事需要我动手：① 重启电脑；② 在浏览器里登录我的 Google 账号并点"允许"。请按以下步骤进行：
1. 用管理员 PowerShell 运行 scripts\windows_preflight.ps1 体检，按结果选择 WSL2 或 WSL1（检测到腾讯电脑管家/360/火绒就果断用 WSL1）
2. 在 WSL 里安装 jq、qrencode、python3 和 gcloud（apt 源不通就改用 dl.google.com 离线包）
3. 检测 Google 域名连通性；不通就提醒我先启动本机可用代理，在 config.env 里配置 PROXY_URL（运行 gcloud auth login 前也在当前终端临时执行 export HTTPS_PROXY=... HTTP_PROXY=...）
4. 运行 gcloud auth login 让我完成浏览器授权（WSL 下授权后自动回跳，不用复制授权码）
5. 运行 ./deploy.sh 部署服务器（所有选项用默认推荐值即可）
6. 部署完成后运行 ./scripts/setup_windows_client.sh 自动把节点导入 v2rayN 并开启系统代理
7. 最后验证 Google/YouTube 连通性，把节点链接和二维码保存到 local/。注意：节点链接、密码、二维码、私钥、公网 IP 都是我的私人凭据，只写入本地文件，不要贴进对话或上传到任何服务；向我汇报时只给结论和文件路径
````

> [!TIP]
> 如果你的 AI 助手会自动上传终端输出或截图，请先确认里面没有节点链接、二维码、公网 IP 或密码。完整打码清单见 [SECURITY.md](SECURITY.md)。

---

## 🗺️ 整体流程一览

```mermaid
flowchart LR
    A["本地电脑 (macOS / Linux / Windows WSL<br/>或网页 Cloud Shell)<br/>运行 ./deploy.sh"] --> B["Google Cloud 云端<br/>锁死免费区 + STANDARD 层<br/>自动建好 e2-micro 机器"]
    B --> C["服务器内置两层保险丝<br/>190G 提醒 / 200G 自动停代理<br/>保留管理通道不断联"]
    B --> D["自动安装 3X-UI (VLESS-Reality)<br/>隐藏管理后台与订阅端口"]
    C --> E["本地 ./local/ 目录<br/>生成二维码与连接私钥"]
    D --> E
    E --> F["手机 / Mac 小火箭 / 安卓 v2rayNG<br/>Windows v2rayN<br/>扫码或粘贴链接即可连接"]
    E --> G["可选：Mac 菜单栏 / Windows 托盘油表<br/>常驻流量监控与一键体检"]
```

---

## 📖 新手名词速查

没接触过云服务器的同学，可以先花 30 秒看懂这 6 个词，后面操作就会非常顺畅：

| 名词 | 说大白话是什么意思 | 你需要记住的重点 |
| :--- | :--- | :--- |
| **GCP 结算账号** | 绑定在 Google Cloud 上的付款账户（类似水电费缴费卡） | 开通必须绑支持外币的卡完成实名；按本指南走不会乱扣费 |
| **Always Free** | 谷歌给每个账号的“永久免费配额” | 仅限指定 3 个美国机房、`e2-micro`、`30GB pd-standard` 盘 |
| **`STANDARD` 网络层** | 决定流量怎么走、怎么收费的“普通邮递”档位 | 每月整个结算账号共享前 `200 GiB` 免费；切勿误选 `PREMIUM`（发往中国大陆高达 `$0.20–$0.23/GiB` 且几乎无免费池） |
| **临时 IP vs 固定静态 IP** | 机器对外门牌号：临时 IP 每次关机再开会变，固定 IP 永久不变 | 临时 IP 关机即释放不收费；固定 IP 绑定在开机或关机机器上均按 `$0.005/小时` 计费，**只有解绑/删机后忘记释放**才按 `$0.01/小时` 双倍收费 |
| **190G / 200G 熔断守护** | 装在服务器网卡上的“电表总闸” | `190 GiB` 记日志提醒；`200 GiB` 自动停代理并封住 `443` 端口，下个计费月（太平洋时间 1 号）自动合闸恢复 |
| **IAP 加密通道** | 谷歌提供的安全“专属地下通道”，让你不用把 SSH 22 端口暴露到公网 | 就算代理到了 200G 被断开，你依然可以靠它连上服务器查状态、开后台 |

---

## 🚀 保姆级 4 步上手

### 第 1 步：准备电脑和登录 Google Cloud

先打开电脑上的 **终端（Terminal）** 应用（Mac 按 `Command + 空格`，输入 `终端` 或 `Terminal` 回车即可）。

<details open>
<summary><b>🍎 macOS 用户（推荐直接复制粘贴）</b></summary>

1. 如果电脑还没装 Homebrew（Mac 的软件管家），先看 `brew --version` 是否有输出；没有的话先按 [Homebrew 官网](https://brew.sh/zh-cn/) 指引安装。
2. 依次运行下面三条命令，安装必需小工具并登录谷歌账号：

```bash
# 安装 Google Cloud 命令行工具
brew install --cask gcloud-cli

# 安装 JSON 处理工具和二维码生成工具
brew install jq qrencode

# 登录你的 Google Cloud 账号（会自动打开浏览器让你点“允许”）
gcloud auth login
```

</details>

<details>
<summary><b>🐧 Linux 用户（Debian / Ubuntu）</b></summary>

安装 `google-cloud-cli`、`jq`、`qrencode`、`openssh-client`、`curl`、`python3`、`openssl` 后，执行 `gcloud auth login` 登录即可。

</details>

<details>
<summary><b>🪟 Windows 用户（推荐 WSL2 或网页 Cloud Shell）</b></summary>

本工具包的脚本依赖 Bash、`chmod 600` 私钥权限与 Python `fcntl` 文件锁，**请勿直接在 CMD / PowerShell 中运行，也不推荐用 Git Bash**。推荐二选一：

1. **方式一：WSL（推荐，长期运维方便）**
   - 先把仓库克隆下来，用**管理员 PowerShell** 跑一次体检，它会自动告诉你该走哪条路：

   ```powershell
   git clone https://github.com/linmondd/gcp-free-vps-kit.git
   powershell -ExecutionPolicy Bypass -File gcp-free-vps-kit\scripts\windows_preflight.ps1
   ```

   体检会检查：安全软件是否拦截 WSL2（腾讯电脑管家/360/火绒是已知元凶，提前知道可**省一次重启**）、Google 域名是否可达（不可达需先备代理，之后在 `config.env` 配 `PROXY_URL`）。详细排障对照见 **[docs/WINDOWS_CHINA.md](docs/WINDOWS_CHINA.md)**（含 WSL1 兜底、离线包装 gcloud、极速装 Ubuntu 等网络受限环境的专项方案）。
   - 按体检结果装 WSL2；若被安全软件拦截就用 **WSL1**（本工具包全功能兼容），安装命令见 [docs/WINDOWS_CHINA.md](docs/WINDOWS_CHINA.md) 第 2 节。
   - 用 `apt` 安装 `jq`、`qrencode`、`openssh-client`、`curl`、`python3`、`openssl`，再装 `google-cloud-cli`（apt 源被墙时改用 dl.google.com 离线包，见第 4 节）。
   - 登录账号时若无法自动弹出浏览器，请改用：`gcloud auth login --no-launch-browser`（复制终端链接到 Windows 浏览器点确认，再把授权码贴回终端）。
   - **关键红线**：下一步请把仓库克隆到 WSL 自己的 Linux 目录（例如 `~/gcp-free-vps-kit`），**不要放到 `/mnt/c/...` 等 Windows 盘符目录**，否则 `chmod 600` 不生效，SSH 私钥会因权限过宽被拒连。
   - 小技巧：生成二维码后在 WSL2 中运行 `explorer.exe ./local` 可直接打开文件夹查看 PNG；运行 `./scripts/open_panel.sh` 后，直接用 Windows 浏览器（Chrome / Edge）访问终端打印的 `http://127.0.0.1:<端口>/...` 即可打开 3X-UI 后台。
   - **Windows 客户端零操作**：部署完成后在 WSL 里运行 `./scripts/setup_windows_client.sh --v2rayn-dir <v2rayN安装目录>`（仅读取默认 `./local/credentials.txt` 或 `--local-dir` 指定的目录，不支持 `--config`），自动完成导入节点 + 开启系统代理（幂等，可反复跑）。
2. **方式二：Google Cloud Shell（免安装最快建机）**
   - 直接登录 [Google Cloud Console](https://console.cloud.google.com/)，点击右上角 **Cloud Shell** 图标打开网页终端执行 `./deploy.sh`。
   - 完成后复制终端打印的 `vless://...` 链接即可导入客户端，并记得自行妥善备份 `./local/` 中的凭据与密钥。

</details>

> [!TIP]
> 开始前请确认你已经在 [Google Cloud Console](https://console.cloud.google.com/) 开通了**结算账号**（Billing Account），且账户状态正常。

---

### 第 2 步：下载工具包并一键部署

把下面三行命令复制到终端里回车：

```bash
git clone https://github.com/linmondd/gcp-free-vps-kit.git
cd gcp-free-vps-kit
./deploy.sh
```

运行后脚本会用问答方式带你做完设置，小白不知道怎么选直接按下面的建议回答就行：

| 脚本提问 | 小白推荐怎么选 | 原因 |
| :--- | :--- | :--- |
| 选择结算账号 | 选你已绑卡的正常结算账号 | 用于激活免费层和可选赠金抵扣 |
| 项目 ID | 按提示新建一个专属新项目 | 更干净；新建项目还会自动清理公网 `22` / `3389` 默认规则 |
| 机房区域 | **直接回车默认 `us-west1-b`（俄勒冈）** | 三个美国免费区里，它离中国大陆/亚洲相对最近 |
| IP 模式 | **默认选 `ephemeral`（临时 IP）**；重度用 ChatGPT/Claude 想固定 IP 则选 `static` | 临时 IP 关机即释放，绝不会因忘删静态 IP 被双倍收费 |
| 流量阈值 | **直接回车默认 `190 GiB` 预警 / `200 GiB` 断代理** | 正好卡在 `STANDARD` 每月免费池内 |

整个过程大约需要 **3～5 分钟**，看到成功提示后，你自己的所有敏感文件和二维码都只保存在本机的 `./local/` 文件夹里（**不会上传到 GitHub**）：

- `./local/credentials.txt`（权限 `600`）：节点链接与 3X-UI 后台登录信息
- `./local/shadowrocket-vless-qr.png`（权限 `600`）：客户端扫码二维码图片
- `./local/ssh_config` 与 `./local/id_ed25519`（权限 `600`）：安全登录服务器用的专属钥匙

---

### 第 3 步：导入小火箭 / v2rayNG 开始上网

- **iPhone / iPad（Shadowrocket 小火箭）**：打开小火箭 → 在 **「首页」** 点右上角 **`+`** 或扫码按钮 → 扫描终端里打印的二维码，或者直接识别图片 `./local/shadowrocket-vless-qr.png`。
- **Android（v2rayNG）**：打开 v2rayNG → 右上角 **`+`** → **「扫描二维码」**，扫终端或 PNG 图片即可。
- **Windows 电脑端（v2rayN / Clash Verge Rev / Hiddify）**：Windows 没有小火箭，`--open-shadowrocket` 也仅限 macOS；使用 **v2rayN**（先启动一次生成数据库）可在 WSL 里运行 `./scripts/setup_windows_client.sh --v2rayn-dir <v2rayN目录>` 一键导入并开启系统代理，也可以直接复制终端输出的 `vless://...` 链接在 v2rayN 主界面按 **`Ctrl + V`** 手动粘贴导入。
- **Mac 版小火箭（Apple Silicon M 系列 Mac）**：运行下面一行命令会自动拉起导入，或者把终端里输出的 `vless://...` 链接粘贴到小火箭 **「首页」**：

```bash
./scripts/generate_qr.sh --open-shadowrocket
```

> [!WARNING]
> **新手头号踩坑提醒（90% 的报错都是因为这个）：**
>
> Mac / iOS 小火箭左侧 **「配置（Config）」** 页签只认 `.conf` 分流规则文件！把 `vless://` 节点链接往「配置」里导入**一定会报“无效的配置 URL”**。节点**必须**从 **「首页（服务器节点）」** 页签导入！并且请保持客户端里 **“允许不安全（Allow Insecure）” 处于关闭状态**。
>
> 完整图文排查见 [docs/CLIENT_IMPORT.md](docs/CLIENT_IMPORT.md)。

*(说明：脚本在 macOS 且系统有 `swift` 时，会把二维码转成 `8-bit RGB PNG` 并用系统原生 CoreImage 解码校验一次是否与链接逐字一致；Linux 环境则直接保存 `qrencode` 生成的原始 PNG。)*

---

### 第 4 步（可选）：安装桌面流量监控小组件（Mac 菜单栏 / Windows 托盘）

如果你用的是 **macOS 14 或更高版本** 的 Mac，可以再花 1 分钟装一个超省心的原生轻量小组件（不占 Dock 栏，还能点 **📌** 钉在桌面上悬浮）：

```bash
# 如果电脑没装过 Xcode 命令行工具，先运行这一行（装过可跳过）
xcode-select --install

# 编译并安装到 ~/Applications/GCPVPSMonitor.app（自动开启登录自启）
bash mac-widget/build.sh
```

装好后屏幕右上角菜单栏会出现 **`☁️ 0.0/200G`** 实时流量油表，点开就能看进度条、计费红线体检、预估账单、一键开后台和紧急关机。详细说明与卸载方式见 [mac-widget/README.md](mac-widget/README.md)。

> [!NOTE]
> 到达 `190 GiB` 时，服务器本身**只记日志**；桌面弹窗提醒需要安装这个可选的 `mac-widget` 才会触发。弹窗由系统 `osascript` 发出，macOS 可能将其归属为 **「脚本编辑器（Script Editor）」**，首次使用请到 **「系统设置 → 通知」** 中允许它发送通知。
>
> *(Linux 用户无法安装 `mac-widget`，日常直接运行 `./scripts/check_status.sh` 即可查看同样的红线体检、流量与预估账单；**Windows 用户**可安装常驻托盘油表 `win-widget/`，见 [win-widget/README.md](win-widget/README.md)。)*

---

## 🛡️ 计费与安全红线速查

只要守住下面这 **7 条线**（前 6 条是计费红线，第 7 条是安全规则），就不会莫名其妙被扣大钱：

| # | 红线项目 | 本项目默认 / 强制做法 | 不遵守会怎样 |
| :-: | :--- | :--- | :--- |
| 1 | **机房区域** | 仅允许 `us-west1` / `us-central1` / `us-east1` | 建在台湾、东京、香港或非免费美国区，算力按小时全额收费（约 `$6–$10+/月`） |
| 2 | **实例规格** | 非抢占标准型 `e2-micro`（`STANDARD`） | 选成 `e2-small` 或抢占/Spot 机型不享 Always Free 抵扣 |
| 3 | **磁盘配额** | 单块 `30GB` `pd-standard` 标准盘，**0 快照** | 换成 Balanced / SSD 或开自动快照会产生额外存储费 |
| 4 | **网络层级** | 项目与实例双锁定 **`STANDARD`** | 误用默认 **`PREMIUM`** 发往中国大陆高达 `$0.20–$0.23/GiB` 且没有 200G 免费池 |
| 5 | **流量上限** | 单机网卡级 **`190G` 预警 → `200G` 断代理** | `STANDARD` 每月每结算账号跨全区域共享前 `200 GiB` 免费；超额后统一 `$0.085/GiB` |
| 6 | **公网 IPv4** | 默认临时 IP（可选 `static` 固定 IP） | 官方免费仅 `1 小时/月`。临时 IP 仅运行时按 `$0.005/小时` 计费（停机即释放）；静态 IP 绑定运行中或关机实例均按 **in-use `$0.005/小时`**（满月约 `$3.65–$3.72/月`）；**解绑或删机未释放**则按 **unused `$0.01/小时`**（约 `$7.30/月`）双倍收费 |
| 7 | **安全规则** | 面板锁 `127.0.0.1`、关 `2096` 订阅端口；新建项目自动删 `default-allow-ssh` / `default-allow-rdp` | 面板暴露公网易被爆破；已有项目会跳过删除默认规则，请务必自行检查防火墙 |

### 💳 费用与赠金抵扣原理（为什么可以接近 0 元）

这套方案的钱是这样算的，别看漏了第 3 步：

1. **Google Cloud 免费额度负责"大头"**：`e2-micro` 算力、`30GB` 标准盘、每月前 `200 GiB` `STANDARD` 出站流量。只要守住上面第 1～5 条，这三项就不会产生费用。
2. **公网 IPv4 是唯一通常要付钱的部分**：按 `$0.005/小时` 计，满月约 `$3.65–$3.72/月`（对应上面第 6 条）。
3. **用 Google AI Pro 会员每月的 `$10` 开发者赠金来覆盖这笔 IPv4 费用**：在会员有效期内加入 **Google Developer Program** 并把权益关联到你的 GCP 结算账号后，Google 每月发放 `$10` Google Cloud 赠金；出账时先扣赠金再扣现金，IPv4 这部分抵扣后实付可降到 **`$0`**。每笔赠金自发放起 **1 年内有效**（以 Billing → Credits 页面为准），用不完可以留到后面月份继续抵。
4. **没有赠金、或以后停续会员**：只是不再新发赠金，存量赠金仍按各自有效期抵扣；全部用完后，唯一现金支出依然是那笔 IPv4（约 `$3.65–$3.72/月`），**机器不会因此停机**。

> [!TIP]
> 小组件里的 **「计费红线体检」** 检查的是上面第 **1～6** 项（免费区、机型、是否抢占、磁盘类型/容量、快照、网络层级与静态 IP）；**不检查**防火墙规则、`127.0.0.1` 绑定或 `2096` 端口暴露，第 7 项安全控制由 `deploy.sh` / `install_3xui.sh` 负责实施。

---

## 🧰 日常最常用的 4 条命令

以后平时几乎不需要敲命令，真要查东西或处理状况时，在仓库目录里复制对应这一行就行：

```bash
# 1️⃣ 我想看“用了多少流量、有没有踩红线、这个月大概多少钱”（加 --sync-billing 立即拉 BigQuery 账单）
./scripts/check_status.sh

# 1️⃣-b 我已开启 BigQuery Billing Export，想看官方真实账单与 SKU 分项（毛费 / 免费层 / 赠金 / 净实付）
./scripts/setup_billing_export.sh   # 首次初始化 Dataset 与净支出预算告警（随后在控制台点一次启用导出）
./scripts/check_billing.sh          # 查询当月官方真实账单

# 2️⃣ 我重启过服务器导致临时 IP 变了，或者想重新拿一份二维码
./scripts/generate_qr.sh --refresh-ip

# 3️⃣ 我想打开 3X-UI 中文管理后台（比如添加备用 Hysteria2 节点）
./scripts/open_panel.sh

# 4️⃣ 我不想用了，想删掉这台机器和该区域关联的静态 IP（默认保留项目级防火墙规则）
./scripts/teardown.sh
```

> 若你确认该项目下**没有其他任何虚拟机**、也想一并删掉项目级防火墙规则 `allow-proxy-443` / `allow-ssh-from-iap`，才显式运行 `./scripts/teardown.sh --delete-firewall`（需要二次输入确认）。

---

## ❓ 小白最常问的 6 个问题

**1. 以后我不续费 Google AI Pro 会员了，这个 VPN 还能继续用吗？**
> **可以，不会断网也不会停机。** `e2-micro` + `30GB` 磁盘 + `200 GiB` 出站流量来自 Google Cloud 自身的 **Always Free**，只看你的 GCP 结算账号和绑定银行卡是否有效，与会员无关。取消会员只会停止下个月新发 `$10/月` 开发者赠金（已到账赠金仍按各自有效期保留）；等存量赠金全部过期后，唯一可能自付的只有公网 IPv4（约 `$3.65–$3.72/月`）。

**2. 临时 IP（`ephemeral`）和固定静态 IP（`static`）我该选哪个？**
> 怕麻烦、怕忘删静态 IP 被双倍扣费，选默认 **`ephemeral`**（想换 IP 停机再开机，跑一下 `./scripts/generate_qr.sh --refresh-ip` 就行）。经常用 ChatGPT / Claude、希望出口 IP 长期稳定防风控，选 **`static`**，但以后不用时务必跑 `./scripts/teardown.sh` 顺带释放静态 IP。

**3. 我电脑/手机里原来装了别的代理软件，会打架吗？**
> 开启小火箭前，请先把原来的代理软件**关掉/断开**，避免两套虚拟网卡（TUN）互相抢流量。正常使用小火箭期间，再运行 `gcloud` 或本监控小组件都能直接连通。

**4. 真不小心跑到 200G 被断代理了怎么办？**
> 不用慌，你的虚拟机**不会关机**、账单也不会失控飙升，只是 `x-ui` 停止且 `443` 端口被临时封住。到下个计费月（**太平洋时间每月 1 号**，与 Google 账单月一致）守护脚本会自动解封并拉起代理（如果当时启动失败，会保留待恢复标记并在下一轮自动重试）。期间你依然可以通过 `./scripts/check_status.sh` 查看状态。

**5. 晚高峰看视频卡顿怎么办？**
> `STANDARD` 层更适合日常 AI 工具、查资料、2K 视频等单人轻量场景。如果当地晚上跨境 UDP 丢包较明显，可以通过 `./scripts/open_panel.sh` 打开后台后按需追加端口 `443/udp` 的 Hysteria2 入站（防火墙和 200G 熔断脚本都已兼容 UDP 443）。

**6. 监控小组件不想要了怎么彻底卸干净？**
> - **macOS**：运行 `bash mac-widget/build.sh --uninstall` 即可移除菜单栏 App、登录自启项和偏好设置（不会自动删历史缓存 `mac-widget/cache/`，需要的话可手动删除）。
> - **Windows**：在仓库根目录 PowerShell 运行 `powershell -ExecutionPolicy Bypass -File win-widget\build.ps1 -Uninstall` 移除程序与开机自启项（保留 `settings.json` 与缓存）；如需连设置和缓存一并删除，加上 `-Purge`。

---

## ⚙️ 进阶参考（老手按需展开）

<details>
<summary><b>📁 查看完整仓库目录结构</b></summary>

```text
gcp-free-vps-kit/
├── deploy.sh                     # 交互式 / config.env 一键全自动部署脚本
├── config.env.example            # 参数模板（复制为 config.env 后自动忽略，不入库）
├── vps/
│   ├── setup_vps.sh              # 2GB Swap、BBR+fq、journald 限额、SSH 仅公钥加固
│   ├── gcp-egress-guard.sh       # 190G 预警 / 200G 断代理网卡级守护脚本
│   ├── gcp-egress-guard.conf     # 守护阈值配置
│   ├── install_3xui.sh           # 官方 3X-UI SHA256 校验安装 + 443 VLESS-Reality 配置
│   └── systemd/                  # 开机前置校验、15 秒巡检定时器与 x-ui 启动依赖
├── scripts/
│   ├── common.sh                 # 共用的 --config 状态目录隔离与安全 KV 解析
│   ├── billing_bq.py             # BigQuery 真实账单查询与方案 B-Daily 按天沉淀计算模块
│   ├── setup_billing_export.sh   # 一键初始化 BigQuery billing_export 数据集与净支出预算告警
│   ├── check_billing.sh          # 命令行查看官方真实账单（毛费/免费层/赠金/净实付）
│   ├── generate_qr.sh            # 重生成终端 + PNG 二维码，支持拉起 Mac 小火箭
│   ├── open_panel.sh             # 通过 IAP SSH 加密隧道打开本地 3X-UI 后台
│   ├── check_status.sh           # 终端版一键体检红线、校准流量与账单摘要
│   ├── teardown.sh               # 销毁实例与关联静态 IP（默认保留项目级防火墙）
│   ├── setup_windows_client.sh   # 一键接管 Windows v2rayN：写库导入节点+开系统代理
│   └── windows_preflight.ps1     # Windows 装机前体检（安全软件/Google 连通性）
├── tests/                        # 脱敏回归测试套件（python3 tests/run_all.py）
├── mac-widget/                   # macOS 原生菜单栏/桌面悬浮监控小组件
├── win-widget/                   # Windows 托盘流量油表（免 SDK 编译，见 win-widget/README.md）
├── CHANGELOG.md                  # 版本更新记录（已脱敏）
└── docs/
    ├── CLIENT_IMPORT.md          # Mac / iOS 小火箭防踩坑指南 & 安卓 v2rayNG 导入
    ├── WINDOWS_CHINA.md          # Windows 专项排障：WSL1 兜底/离线包/代理/v2rayN
    ├── BILLING_AND_REDLINES.md   # 计费规则、会员停续影响、账单核对与台湾机房对比
    └── SECURITY_NOTES.md         # 端口收敛、IAP 隧道与流量守护安全设计说明
```

</details>

<details>
<summary><b>🧩 静默部署（config.env）与多环境隔离（--config / --local-dir）</b></summary>

提前填好配置后可无交互部署：

```bash
cp config.env.example config.env
# 编辑 config.env，填入 GCP_BILLING_ACCOUNT_ID 和 GCP_PROJECT_ID
./deploy.sh --yes
```

如果你需要同时管理多台机器或多套 GCP 项目，部署与除 `setup_windows_client.sh` 外的 `scripts/*.sh` 均支持（`setup_windows_client.sh` 仅支持 `--local-dir`，不支持 `--config`）：

- `--config <path>`（或环境变量 `GCP_VPS_CONFIG`）：指定配置文件；
- `--local-dir <dir>`：显式指定本地状态目录。

未传 `--local-dir` 时，默认 `config.env` 沿用 `./local/`；其他配置会自动隔离到 `./local/<stem>-<sha256[:10]>/`，避免私钥与凭据互相覆盖。注意 `mac-widget/build.sh` **不会**把 `GCP_VPS_CONFIG` 写入 LaunchAgent，小组件如需使用非默认配置，请从运行环境传入该变量或使用默认 `config.env`。

</details>

<details>
<summary><b>🔍 流量口径、防火墙边界、复用旧 VM 与重装参数</b></summary>

- **双层流量口径说明**：`3X-UI` 入站配置 `trafficReset: "monthly"`（客户端 `reset: 0`），按代理载荷 `up+down` 做面板展示与二级软限制；`gcp-egress-guard` 每 15 秒读取单机主网卡 `/sys/class/net/<iface>/statistics/tx_bytes`（包含协议头、操作系统与 IAP 流量），是 190G/200G 的保守硬兜底，**并非 GCP 账单同口径**。此外，`200 GiB` Standard 免费池由**整个结算账号跨全区域共享**，同账号如有其他主机也会共同消耗该额度。
- **新建项目 vs 存量项目防火墙**：新建项目（`PROJECT_CREATED=1`）部署时会自动删除 `default-allow-ssh` 和 `default-allow-rdp`，保留 `allow-ssh-from-iap`（`35.235.240.0/20`）、`allow-proxy-443` 以及 GCP 默认的 `default-allow-icmp` / `default-allow-internal`；已有项目（`PROJECT_CREATED=0`）为避免误伤同项目既有主机，**跳过删除**前两条默认规则，请用户自行审计。
- **付费区域保护**：脚本默认拒绝免费区外机房；仅当你明确愿意承担算力与磁盘费用时，才显式传入 `--allow-paid-region`。
- **复用旧 VM 与重装 `3X-UI`**：复用已有 VM 时会强制校验免费区、非抢占 `e2-micro`、单块 `<=30GB pd-standard` 盘、`STANDARD` 网络层及无权限 scope 的专用服务账号，并同步 SSH metadata 与 `proxy-vps` 标签；`install_3xui.sh` 默认拒绝覆盖已有 `443` / `shadowrocket-client` 入站，确需重置时使用 `./deploy.sh --force-reset-3xui`（会先备份数据库再按匹配项清理关联表）。

</details>

---

## 📚 延伸文档导航

| 文档 | 里面讲什么 | 什么时候看 |
| :--- | :--- | :--- |
| [docs/CLIENT_IMPORT.md](docs/CLIENT_IMPORT.md) | Mac / iOS 小火箭防踩坑指南 & 安卓 v2rayNG 导入 | 扫码报错、导入失败时 |
| [docs/WINDOWS_CHINA.md](docs/WINDOWS_CHINA.md) | Windows 专项排障：WSL1 兜底、极速装 WSL/gcloud、代理配置、v2rayN 一键接管 | 在 Windows（尤其网络受限环境）上部署或排障时 |
| [docs/BILLING_AND_REDLINES.md](docs/BILLING_AND_REDLINES.md) | 详细计费规则、停续会员影响、24h/48h 账单核对与美西 vs 台湾对比 | 想彻底算清账或考虑换台湾机房时 |
| [docs/SECURITY_NOTES.md](docs/SECURITY_NOTES.md) | 最小公网暴露面、IAP 加密隧道与网卡级 Fail-Closed 守护原理 | 想审计安全边界或二次改造时 |
| [SECURITY.md](SECURITY.md) | 敏感数据边界、截图打码清单、提交前/CI 防泄密、泄露后轮换步骤 | 分享仓库、求助或疑似泄露时 |
| [mac-widget/README.md](mac-widget/README.md) | macOS 菜单栏小组件功能、编译、通知授权与卸载方法 | 打算安装或卸载 Mac 油表小组件时 |
| [win-widget/README.md](win-widget/README.md) | Windows 托盘油表：流量进度图标、出口均速、费用预估、预警/熔断弹窗 | Windows 用户想要常驻流量监控时 |
| [CHANGELOG.md](CHANGELOG.md) | 按版本整理的更新历史（已脱敏，不含任何个人数据） | 查看历次功能演进与修复记录时 |

---

## ⚖️ 免责声明与开源协议

- 本项目仅供合法网络工程学习、个人跨境开发调试与云成本风控实践参考，请严格遵守所在国家/地区法律法规及 Google Cloud 服务条款。
- 云服务商价格与免费额度政策可能随时间调整，上线后请在 **24–48 小时内** 前往 Google Cloud Billing Reports 核对 SKU 明细；作者不对因未按红线操作或云厂商政策变更产生的费用承担责任。
- 本仓库基于 [MIT License](LICENSE) 开源，欢迎 Star、Fork 与反馈。
