# 客户端导入与踩坑排查指南（Shadowrocket / v2rayNG）

本文整理了在 Mac、iPhone/iPad 和 Android 上导入本项目生成的 `VLESS + TCP + REALITY` 节点的标准方法，以及最常见报错的根因排查。

---

## 一、为什么 Mac / iOS 小火箭会提示“无效的配置”？

常见原因主要有两类：

1. **分享链接缺少 `encryption=none` 或附带了非标准参数**
   - 安卓 `v2rayNG` 对部分缺省参数比较宽容，但 **Shadowrocket**（尤其是 macOS 版与新版 iOS）解析 `vless://` 链接时较严格：如果缺少 `encryption=none`，或者链接里夹带了多余的 `spx=%2F` 等参数，就容易直接报错 **“无效的配置 URL”**。
   - 本仓库 `deploy.sh` 与 `./scripts/generate_qr.sh` 生成的标准链接格式如下（已去除了冗余参数并显式带上 `encryption=none`）：
     ```text
     vless://<UUID>@<IP>:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=aws.amazon.com&fp=chrome&pbk=<PUBLIC_KEY>&sid=<SHORT_ID>&type=tcp#<REMARK>
     ```

2. **点错了 Mac 小火箭左侧的导入页签（最容易踩坑）**
   - Mac 版 Shadowrocket 左侧有两个名字很像的页签：
     - **「首页（服务器节点）」**：用来导入 `vless://`、`ss://` 等**单个节点**；
     - **「配置（Config）」**：**只接受 `.conf` 分流规则配置文件**。如果在「配置」页签扫码或粘贴 `vless://` 链接，小火箭会直接报错“无效的配置 URL”。
   - 另外，菜单里的 **「导入节点...」** 期待的是文本订阅或 JSON 节点文件，直接选 `.png` 二维码图片会提示“错误的节点文件”。

---

## 二、Mac 版 Shadowrocket 推荐导入方式（适用 Apple Silicon M 系列 Mac）

> 注：Shadowrocket 的 macOS 版本本质上依托 Apple Silicon 运行 iOS/iPadOS App，**Intel 芯片 Mac** 请改用 Clash Verge Rev / Sing-box / v2rayN 等桌面客户端，但本仓库的 Mac 监控小组件同时支持 M 系列与 Intel Mac。

任选以下最顺手的一种即可：

### 方式 A：终端一行命令直接唤醒小火箭导入（推荐，无需扫码）

```bash
./scripts/generate_qr.sh --open-shadowrocket
```

脚本会打印一行 `vless://...` 分享链接；需要手动唤起时，把该链接放入 `open -a Shadowrocket '<粘贴URI>'` 即可。

### 方式 B：剪贴板自动识别导入

1. 运行 `./scripts/generate_qr.sh` 并复制输出的那一整行 `vless://...` 链接；
2. 打开 Mac 版 Shadowrocket，切换到 **「首页（服务器节点）」**；
3. 软件会自动识别剪贴板并弹窗询问是否添加节点（也可点击 `+` 后粘贴）。

### 方式 C：扫描二维码图片

1. 打开 `./local/shadowrocket-vless-qr.png`（本脚本在 macOS 上会自动导出 8-bit RGB 标准 PNG 并用系统自带 CoreImage 解码校验一致性）；
2. 在 Mac 版 Shadowrocket **「首页」** 使用 **「扫描二维码...」**。

---

## 三、iPhone / iPad 与 Android 导入

- **iPhone / iPad（Shadowrocket）**：打开小火箭首页右上角 `+` → 左上角扫一扫，直接对准终端里的二维码或电脑屏幕上的 `./local/shadowrocket-vless-qr.png`。
- **Android（v2rayNG）**：打开 `v2rayNG` 右上角 `+` → **「导入配置 -> 扫描二维码」** 或 **「从相册导入二维码」**。

---

## 四、手动填写兜底对照表

如果极少数旧客户端无法自动解析链接，可在客户端手动新建 `VLESS` 节点，按 `./local/credentials.txt` 中对应值填入以下字段：

| 客户端字段 | 对应 `credentials.txt` 变量或固定值 | 说明 |
| :--- | :--- | :--- |
| 类型（Protocol） | `VLESS` | 固定 |
| 服务器地址（Address） | `CURRENT_IP` | 服务器公网 IP |
| 端口（Port） | `443` | 固定 |
| 用户 ID（UUID） | `UUID` | 客户端 UUID |
| 加密（Encryption） | `none` | 必须为 `none` |
| 流控（Flow） | `xtls-rprx-vision` | 与服务端一致 |
| 传输协议（Network） | `tcp` | 固定 |
| 传输安全（TLS / Security） | `reality`（部分客户端显示打开 TLS 并选 Reality） | 开启 REALITY |
| 伪装域名（SNI / Peer） | `REALITY_SNI`（默认 `aws.amazon.com`） | 不可留空 |
| 公钥（Public Key / `pbk`） | `REALITY_PUBLIC_KEY` | 服务器公钥（勿填私钥） |
| Short ID（`sid`） | `REALITY_SHORT_ID` | 8 位十六进制短 ID |
| 指纹（Fingerprint / `fp`） | `chrome` | 建议与服务端统一 |
| 允许不安全（Allow Insecure） | **关闭（OFF）** | 必须保持关闭 |

---

## 五、节点已导入但连不上 / 无流量排查清单

1. **检查客户端“允许不安全”是否误开**，必须关闭。
2. **检查是否有多个代理软件冲突**：在开启小火箭前，先退出原本在运行的 Clash / Mihomo / 其他 VPN 工具。
3. **检查 200 GiB 熔断线是否触发，或临时 IP 是否在重启后变化**：在终端执行 `./scripts/check_status.sh` 核对；若使用的是临时 IP（`ephemeral`）且停机重启后 IP 变了，执行 `./scripts/generate_qr.sh --refresh-ip` 重新扫码即可。
4. **检查云防火墙与 3X-UI 运行状态**：`./scripts/check_status.sh` 会核对实例、磁盘、网络、流量守护与 3X-UI 运行状态，但不检查防火墙规则；如怀疑 `allow-proxy-443` 丢失，可运行 `gcloud compute firewall-rules describe allow-proxy-443 --project=<项目ID>` 单独核对。
