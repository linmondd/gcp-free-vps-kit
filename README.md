# gcp-free-vps-kit

**一键在 Google Cloud Always Free 永久免费层部署个人专属 VPS（`VLESS + TCP + REALITY`），自带网卡级 190G 预警 / 200G 自动断代理防反撸守护、小火箭 / v2rayNG 二维码生成，以及 macOS 原生菜单栏监控小组件。**

> 计费透明说明：`e2-micro` 算力、30GB `pd-standard` 磁盘和每月 200 GiB `STANDARD` 出站流量属于 Always Free；**在用公网 IPv4 不免费**，公开价约 `$3.65–$3.72/月`（可用符合条件的开发者赠金抵扣）。其余可能计费项与红线见下文及计费文档。
>
> 定位说明：这不是一篇只讲命令片段的博客笔记，而是一套经过完整落地、排查踩坑并可直接 `git clone` 复用的工程化脚本与安全底座。所有个人账号、IP、密钥与运行数据均在 `local/` 和 `config.env` 中隔离，已被 `.gitignore` 严格忽略，仓库本身零敏感信息。

---

## 核心特性

- **严格锁死 Always Free 红线**：一键校验美西/美中/美东免费区、`e2-micro` 非抢占标准机型、`30GB pd-standard` 硬盘、`STANDARD` 网络层（每月前 **200 GiB** 免费出站包含中国大陆）。
- **两层网卡级防反撸守护（不靠面板软统计）**：每 15 秒直接读取 Linux 单机主网卡出站 `tx_bytes`（跨重启、跨 UTC 月累计）；这是包含系统与 IAP 开销的保守估算，并非 GCP 账单同口径，且 200 GiB 免费池由整个结算账号共享：
  - **第一层（190 GiB）**：仅记日志；安装可选 `mac-widget` 后还会触发 macOS 桌面弹窗预警，**不断网**；
  - **第二层（200 GiB）**：自动停止 `x-ui` 并用 `nftables` 封锁 443 端口（**保留整机与 IAP SSH 可连，次月 UTC 1 号自动恢复**），彻底避免超额产生高价流量账单。
- **开箱即用客户端适配**：自动按标准格式生成兼容 **Shadowrocket（Mac / iOS，显式包含 `encryption=none`）** 与 **v2rayNG（Android）** 的链接，同时输出终端二维码与 PNG 图片；macOS 且 `swift` 可用时转换为 `8-bit RGB PNG` 并用系统原生 CoreImage 解码校验一致性，Linux 保存 `qrencode` 原始 PNG。
- **默认零公网管理面攻击面**：新建项目（`PROJECT_CREATED=1`）部署时自动删除 `default-allow-ssh` 与 `default-allow-rdp`，仅保留 `allow-ssh-from-iap`（`35.235.240.0/20`）、`allow-proxy-443` 及 GCP 默认的 `default-allow-icmp` / `default-allow-internal`；已有项目（`PROJECT_CREATED=0`）为避免影响其他主机，会跳过前两条默认规则的删除，需用户自行审计。`3X-UI` 面板严格绑定在 `127.0.0.1`，默认订阅服务端口 `2096` 强制关闭。
- **可选 macOS 原生监控小组件**：SwiftUI + AppKit 菜单栏小程序（可 **📌 钉在桌面**悬浮），15 分钟自动刷新，一键查看流量油表、计费红线体检、预估账单、开后台隧道与紧急关机。

---

## 仓库结构

```text
gcp-free-vps-kit/
├── deploy.sh                     # 交互式 / config.env 一键全自动部署脚本
├── config.env.example            # 参数模板（复制为 config.env 后不会入库）
├── vps/
│   ├── setup_vps.sh              # 2GB Swap、BBR+fq、journald 限额、SSH 仅公钥加固
│   ├── gcp-egress-guard.sh       # 190G 预警 / 200G 断代理网卡级守护脚本
│   ├── gcp-egress-guard.conf     # 守护阈值配置
│   ├── install_3xui.sh           # 官方 3X-UI SHA256 校验安装 + 443 VLESS-Reality 配置
│   └── systemd/                  # 开机前置校验、15 秒巡检定时器与 x-ui 启动依赖
├── scripts/
│   ├── common.sh                 # 脚本共用的 --config 隔离与安全 KV 解析
│   ├── generate_qr.sh            # 重生成终端 + PNG 二维码，支持直接拉起 Mac 小火箭
│   ├── open_panel.sh             # 通过 IAP SSH 加密隧道打开本地 3X-UI 后台
│   ├── check_status.sh           # 终端版一键体检红线与本月已用流量
│   └── teardown.sh               # 销毁实例与静态 IP（默认保留项目级防火墙）
├── mac-widget/                   # macOS 原生菜单栏/桌面悬浮监控小组件
└── docs/
    ├── CLIENT_IMPORT.md          # Mac / iOS 小火箭防踩坑指南 & 安卓 v2rayNG 导入
    ├── BILLING_AND_REDLINES.md   # 计费规则、会员停续影响、账单核对与台湾机房对比
    └── SECURITY_NOTES.md         # 端口收敛、IAP 隧道与流量守护安全设计说明
```

---

## 5 分钟快速上手

### 第一步：本地前置准备

1. 已开通 **Google Cloud 结算账号**（需绑定支持外币扣款的银行卡完成实名激活；正常按本指南运行在免费层与可选赠金内）。
2. 在本机安装必需工具并登录 `gcloud`：

```bash
# macOS (Homebrew)
brew install --cask gcloud-cli
brew install jq qrencode

# 登录你的 Google Cloud 账号
gcloud auth login
```

*(Linux / Debian / Ubuntu 用户安装 `google-cloud-cli`、`jq`、`qrencode`、`openssh-client`、`curl`、`python3`、`openssl` 即可。)*

### 第二步：克隆仓库并一键部署

```bash
git clone https://github.com/linmondd/gcp-free-vps-kit.git
cd gcp-free-vps-kit
./deploy.sh
```

脚本会引导你选择结算账号、新建项目 ID、免费区域（默认 `us-west1-b` 俄勒冈，对中国大陆/亚洲相对最友好）、是否锁定固定 IP，以及流量阈值（默认 `190 GiB` 预警 / `200 GiB` 断代理）。

也可以提前复制模板再静默运行：

```bash
cp config.env.example config.env
# 编辑 config.env 填入 GCP_BILLING_ACCOUNT_ID 和 GCP_PROJECT_ID
./deploy.sh --yes
```

多环境时，部署与日常脚本均可用 `--config <path>` 或环境变量 `GCP_VPS_CONFIG` 选择配置，并用 `--local-dir <dir>` 显式指定状态目录。未指定 `--local-dir` 时，默认 `config.env` 沿用 `./local/`；其他配置自动隔离到 `./local/<stem>-<sha256[:10]>/`。`mac-widget/build.sh` 不会把 `GCP_VPS_CONFIG` 注入 LaunchAgent，小组件需从环境接收该变量或使用默认 `config.env`。

使用默认配置和状态目录时，部署完成后的敏感凭据和二维码只会保存在本地已忽略的 `./local/` 目录：
- `./local/credentials.txt`（`chmod 600`，含节点信息与 3X-UI 后台凭据）
- `./local/shadowrocket-vless-qr.png`（`chmod 600`，客户端二维码）
- `./local/ssh_config` 与 `./local/id_ed25519`（`chmod 600`，IAP 免密私钥）

### 第三步：导入小火箭 / v2rayNG

- **手机端**：用 iPhone/iPad **Shadowrocket** 首页右上角 `+` 扫码，或 Android **v2rayNG** 直接扫描终端或图片 `./local/shadowrocket-vless-qr.png`。
- **Mac 版小火箭**（支持 Apple Silicon M 系列 Mac）：切到小火箭左侧 **「首页（服务器节点）」** 页签，粘贴终端输出的 `vless://...` 链接，或直接运行：

```bash
./scripts/generate_qr.sh --open-shadowrocket
```

> ⚠️ **经典踩坑提醒**：Mac / iOS 小火箭左侧 **「配置（Config）」** 页签只认 `.conf` 分流规则文件，把 `vless://` 节点往那里导入一定会报 **“无效的配置 URL”**。节点必须从 **「首页」** 导入！详细排查见 [docs/CLIENT_IMPORT.md](docs/CLIENT_IMPORT.md)。

### 第四步（可选）：安装 Mac 实时监控小组件

> 前置要求：已安装 Xcode Command Line Tools（缺失时先运行 `xcode-select --install`）。

```bash
bash mac-widget/build.sh
```

编译安装到 `~/Applications/GCPVPSMonitor.app` 并开启登录自启，顶部菜单栏会出现 `☁️ 0.0/200G` 实时油表，支持钉在桌面悬浮查看。详细见 [mac-widget/README.md](mac-widget/README.md)。

---

## 计费红线与安全规则说明

| 红线项目 | 本项目强制/默认做法 | 踩坑后果（不遵守会怎样） |
| :--- | :--- | :--- |
| **机房区域** | 仅允许 `us-west1` / `us-central1` / `us-east1`（脚本强校验，防误建） | 建在台湾、东京、香港或美东其他免费区外机房，算力按小时全额收费（约 `$6–$10+/月`） |
| **实例规格** | 非抢占标准型 `e2-micro`（`STANDARD`） | 选成 `e2-small` 或抢占/Spot 机型不享免费层抵扣 |
| **磁盘配额** | `30GB` 标准持久化盘 `pd-standard`，**0 快照** | 选 Balanced / SSD 磁盘或开启自动快照会额外扣存储费 |
| **网络层级** | 项目与实例双锁定 **`STANDARD`** | 误用默认 **`PREMIUM`** 对中国大陆出站高达 `$0.20–$0.23/GiB` 且**没有** 200G 免费池 |
| **流量上限** | 单机网卡级 **`190G` 预警 → `200G` 断代理** | `STANDARD` 每月每结算账号跨全区域共享前 `200 GiB` 免费（含系统/IAP 包在内的保守计量，如果同账号还有其他主机也会共享这 `200 GiB`）；超额后各 `Standard` 区域统一 `$0.085/GiB` |
| **公网 IPv4** | 默认临时 IP（可选 `static` 固定 IP） | 公网 IPv4 官方免费额度仅 `1 小时/月`。临时 IP 仅在 VM 运行时按 `$0.005/小时` 计费，停机即释放；静态 IP 绑定运行中或已关机实例均按 **in-use `$0.005/小时`** 计费（满月约 `$3.65–$3.72/月`，可用赠金抵扣），解绑或删机后未释放则按 **unused `$0.01/小时`**（约 `$7.3/月`）双倍收费 |
| **安全规则（非小组件体检项）** | 新建项目删除 `default-allow-ssh` / `default-allow-rdp`，已有项目跳过删除并需自行审计；后台锁 `127.0.0.1`，关闭 `2096` 订阅端口 | 面板暴露公网易遭爆破，客户端务必关闭 **Allow Insecure（允许不安全）** |

小组件的 **计费红线体检** 只覆盖免费区、机型、是否抢占、磁盘类型、磁盘容量、快照、网络层级与静态 IP 状态；**不检查**防火墙规则、面板 `127.0.0.1` 绑定或 `2096` 端口暴露。后三项属于 `deploy.sh` / `install_3xui.sh` 实施的安全规则，与计费体检分开。

更完整的计费规则、**停续 Google AI Pro 会员后还能不能用**、**24h/48h 账单核对清单**，以及 **美国免费节点 vs 台湾低延迟节点对比**，请务必阅读 [docs/BILLING_AND_REDLINES.md](docs/BILLING_AND_REDLINES.md)。

补充说明：

- **双层流量口径不同**：3X-UI 面板的 `trafficReset: "monthly"` 软限额统计代理载荷 `up+down`，用于面板展示与二级保护；`gcp-egress-guard` 统计单机网卡出站 `tx_bytes`（含协议头、操作系统与 IAP 流量），是 190G/200G 的保守硬兜底，并非 GCP 账单同口径；`200 GiB` 免费池由整个结算账号跨区域共享。面板与网卡数据可能有时差，不要只看面板数字。
- **新建与存量项目防火墙**：新建项目（`PROJECT_CREATED=1`）自动删除 `default-allow-ssh` / `default-allow-rdp`，仅保留 `allow-ssh-from-iap`（`35.235.240.0/20`）、`allow-proxy-443` 及 GCP 默认的 `default-allow-icmp` / `default-allow-internal`；已有项目（`PROJECT_CREATED=0`）为避免影响其他主机，跳过前两条默认规则的删除，用户必须自行审计，其他项目级规则也不会被自动清理。
- **付费区域**：`--allow-paid-region` 仅用于明确接受付费时选择免费区外机房，脚本会拒绝免费区外区域，除非显式传入该开关；台湾等区域算力与磁盘不享 Always Free。

---

## 日常运维常用命令

```bash
# 1. 在终端查看红线体检 + 本月真实已用出站流量 + 预估账单
./scripts/check_status.sh

# 2. 重新打印终端二维码、PNG 图片或直接唤起 Mac 小火箭导入
#    若使用临时 IP 并重启过虚机导致 IP 变化，请加 --refresh-ip 自动刷新 IP 后重生成
./scripts/generate_qr.sh --refresh-ip

# 3. 安全打开 3X-UI 中文面板（需增加 Hysteria2 等备用入站时使用）
./scripts/open_panel.sh

# 4. 不再使用时清理本台虚机与该区域关联静态 IP（默认保留项目级防火墙规则）
#    如确认项目内没有其他主机或愿意承担影响，才显式加 --delete-firewall
./scripts/teardown.sh
```

---

## 常见问题与注意事项

1. **同时使用其他代理软件时**：在 Mac/手机启用小火箭连接前，先暂停原有代理客户端，避免多套 TUN 虚拟网卡冲突；启用期间运行 `gcloud` 或本监控组件如需代理，直接走小火箭即可，Google API 与 IAP 隧道完全正常。
2. **关于 IP 被误判或换 IP**：`deploy.sh` 默认用 `ephemeral`（临时外网 IP），好处是“关机即释放 IP、绝不会因为忘删静态 IP 被双倍收费”，想换 IP 只需在 GCP 停机再开机，再执行 `./scripts/generate_qr.sh --refresh-ip` 更新二维码即可；若追求长期固定不变 IP 以保护 ChatGPT / Claude 等账号风控稳定，可在 `config.env` 设为 `STATIC_IP_MODE="static"`，并在销机时用 `./scripts/teardown.sh` 清理。
3. **关于晚高峰速度**：`STANDARD` 层适合日常 AI 工具、查资料、2K 视频等常规单人使用；如当地晚上跨境 UDP 丢包较明显，可在确认 `open_panel.sh` 打开后台后按需追加端口 `443/udp` 的 Hysteria2 入站（本仓库防火墙与 200G 熔断脚本均已一并兼容 UDP 443）。
4. **关于重复运行部署或安装器**：复用已有 VM 时会先校验免费区、非抢占 `e2-micro`、单块 30GB `pd-standard` 启动盘、`STANDARD` 网络层和专用零权限服务账号，不合规会拒绝继续；已有 VM 会同步 SSH metadata 与 `proxy-vps` 标签。对已有项目不会自动删除项目级默认防火墙，已有同名规则也会校验权限范围而不只按名字放行。`install_3xui.sh` 默认不会覆盖已有 443 / `shadowrocket-client` 入站，也不会先改掉面板账号密码；确需替换时运行 `./deploy.sh --force-reset-3xui`（或上传 `vps/install_3xui.sh` 后执行 `sudo bash install_3xui.sh --force-reset`），它会先备份数据库再只移除匹配的入站。

---

## 免责声明与许可

- 本项目仅供合法网络工程学习、个人跨境开发调试与云成本风控实践参考，请严格遵守所在国家/地区法律法规及 Google Cloud 服务条款。
- 云服务商价格与免费额度政策可能随时间调整，上线后请在 24–48 小时内前往 Google Cloud Billing Reports 核对 SKU 明细，本人不对因未按红线操作或云厂商政策变更产生的费用承担责任。
- 基于 [MIT License](LICENSE) 开源。
