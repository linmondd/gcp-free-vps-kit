# 安全与隐私说明（SECURITY）

本仓库的代码、模板和文档可以公开分享。**你的部署产物不可以。** 本文定义哪些文件是敏感数据、能分享什么、泄露后怎么处理。

## 一、敏感数据清单

| 文件 / 内容 | 里面有什么 | 为什么敏感 |
| --- | --- | --- |
| `config.env` | GCP 项目 ID、结算账号 ID、代理地址（可能含账号密码） | 关联你的云账号与支付身份 |
| `local/credentials.txt` | 节点 UUID、`vless://` 链接、3X-UI 面板账号密码、admin API Token、公网 IP | 拿到即可使用你的代理、登录你的面板 |
| `local/id_ed25519`（及 `.pub`） | SSH 私钥/公钥 | 私钥泄露等于把服务器管理权交出去 |
| `local/shadowrocket-vless-qr.png` | 节点二维码 | 二维码就是节点凭据的另一种形态 |
| `local/ssh_config`、`local/known_hosts` | 项目/实例标识与连接方式 | 辅助定位你的云资源 |
| `mac-widget/cache/latest_status.json`、`%LOCALAPPDATA%\GcpVpsWidget\last*.json` | GCP 项目 ID、公网 IP、用量与费用估算 | 本机隐私，不要打包分享 |
| 终端输出、截图、AI 对话粘贴 | 可能含以上任意一项 | 最常见的意外泄露通道 |

**可以公开分享**：仓库本身、`config.env.example`、文档、以及不含真实凭据的占位示例（`<UUID>`、`<IP>`、`XXXXXX`）。

**不要分享或上传**：上表中的任何文件及其内容；不要把它们贴进 issue、聊天、网盘或任何 AI 对话。README 的「让 AI 帮你装」提示词已明确要求 AI 只把凭据写入本地文件、不在对话里复述。

## 二、求助与截图打码清单

发截图、日志或终端输出前，遮住：**公网 IP、UUID、完整 `vless://` 链接、二维码、面板密码、API Token、SSH 私钥、面板路径（webBasePath）、GCP 项目 ID、结算账号 ID**。
REALITY 的公钥（`pbk`）和 Short ID 不是秘密，但完整分享链接里含有 UUID，整条都要当作凭据处理。

## 三、仓库自带的防线

- **`.gitignore`**：`local/`、`config.env*`、`*.png`、私钥等默认不入库；真实凭据文件一律放 `local/`。
- **提交前扫描**：`git config core.hooksPath .githooks` 启用后，每次 `git commit` 会用 `scripts/check_secrets.sh` 扫描暂存内容，命中私钥、节点链接、token、结算账号格式即拒绝提交（占位符示例不误报）。
- **CI 兜底**：`.github/workflows/secret-scan.yml` 在 push / PR 时运行仓库扫描 + gitleaks，未装钩子的机器也有云端防线。
- **GitHub 端（需手动开启）**：仓库 Settings → Code security and analysis → 启用 **Secret scanning** 与 **Push protection**；账号 Settings → Emails → 勾选 **Keep my email addresses private** 与 **Block command line pushes that expose my email**。

## 四、泄露后的轮换步骤

1. **节点链接 / UUID / 二维码泄露**：重跑 `./deploy.sh --force-reset-3xui`（先备份再替换 443 入站），生成全新 UUID、面板凭据与二维码；随后 `./scripts/generate_qr.sh` 重新分发给自己的设备，旧节点立即失效。
2. **面板密码或 API Token 泄露**：同上，`--force-reset-3xui` 会一并轮换。
3. **SSH 私钥泄露**：删除本地 `local/id_ed25519*` 后重跑 `./deploy.sh` 生成新密钥并更新实例 metadata；确认旧公钥不再存在于实例/项目 metadata。
4. **公网 IP 泄露或被骚扰**：临时 IP 可停机再开机更换，然后 `./scripts/generate_qr.sh --refresh-ip` 更新本地凭据。
5. **GCP 项目 / 结算账号信息泄露**：立即到 GCP 控制台检查异常资源与账单，必要时 `./scripts/teardown.sh` 清理；如有异常扣费，联系 Google Cloud 支持。

## 五、报告安全问题

请通过 GitHub Security Advisory（或私下联系作者）报告，**不要在公开 issue 里贴任何真实凭据、IP 或账号信息**。
