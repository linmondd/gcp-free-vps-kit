# 安全架构与防超额设计说明

本文说明本仓库在云服务器、防火墙、代理面板以及流量守护上的关键安全边界，方便安全审计或二次改造。

---

## 一、最小公网暴露面设计

新建项目按默认部署后，本项目开放的公网入站只有 **1 个用途（端口 443）**；已有项目需完成下述默认规则审计后才能得出同样结论：

1. **禁止公网直接 SSH（TCP 22）与 RDP（TCP 3389）**
   - 新建项目（`PROJECT_CREATED=1`）：`deploy.sh` 自动删除 `default-allow-ssh` 和 `default-allow-rdp`，仅保留 `allow-ssh-from-iap`（`35.235.240.0/20`）、`allow-proxy-443`，以及 GCP 默认的 `default-allow-icmp` 和 `default-allow-internal`。
   - 已有项目（`PROJECT_CREATED=0`）：为避免影响项目内现有主机，`deploy.sh` 跳过删除 `default-allow-ssh` / `default-allow-rdp`；用户必须自行审计并按需清理这两条规则。
   - 本项目的 SSH 入站规则为 `allow-ssh-from-iap`，源 IP 段严格限制为 Google Cloud IAP 官方转发网段 **`35.235.240.0/20`**，并配合实例级 `--service-account`（零 IAM 权限账号）与 `--no-scopes`。
   - 系统内部配置 `/etc/ssh/sshd_config.d/00-hardening.conf` 强制禁用 `root` 登录与任何密码/交互式认证，仅允许专用 `Ed25519` 公钥登录。
2. **管理面板不暴露公网**
   - `3X-UI` 面板通过 `./x-ui setting -listenIP "127.0.0.1"` 严格监听在回环地址 `127.0.0.1:<PANEL_PORT>`，配随机用户名、20 位随机强密码以及 16 位随机路径 `webBasePath`。
   - 本地管理通过 `./scripts/open_panel.sh` 走 IAP 加密隧道做临时端口转发，用完 `Ctrl+C` 即断。
3. **默认关闭订阅服务端口 `2096`**
   - `3X-UI` 默认会在 `[::]:2096` 启动 Sub server；`vps/install_3xui.sh` 会通过本地 API 将 `subEnable` 设为 `false`、`subListen` 设为 `127.0.0.1` 并重启验证，确保 `:2096` 不监听任何对外接口。
4. **REALITY 私钥不出服务器**
   - `deploy.sh` 保存到本地 `./local/credentials.txt` 的仅包含客户端连接所需的公钥（`REALITY_PUBLIC_KEY`）与 `Short ID`，`privateKey` 仅保存在服务器本机受 `root` 保护的 `3X-UI` 数据库与运行时配置中。

---

## 二、为什么要用内核级网卡计数，而不是只用 3X-UI 自带流量限制？

- **原因 1（真实且保守的口径）**：3X-UI 只统计它自己转发的应用层代理流量，但系统更新、DNS 查询、TLS 握手开销、ICMP/重传以及操作系统自身发出的出站包同样会算进 Google Cloud 网卡账单。直接对单机主网卡 `/sys/class/net/<iface>/statistics/tx_bytes` 计数虽会连系统包和 IAP 隧道一起计入（偏保守、略有高估），但能有效防止应用外漏流量超标。同时请注意：GCP `Standard Tier` 的 `200 GiB/月` 免费额度是**整个结算账号跨区域共享**，若同账号下还有其他虚拟机也在产生出站流量，也会占用这 200 GiB 池。
- **原因 2（Fail-Closed 开机保护）**：如果只靠面板定时停服，服务器意外重启或脚本异常时仍有流量泄露风险。本项目包含：
  - `gcp-egress-guard-boot.service`：在 `network-online.target` 与 `x-ui.service` 启动之前运行 `--boot` 检查，并排在 `nftables.service` 之后，避免开机 `flush ruleset` 冲掉封锁规则；如当月已触发熔断且没有人工解锁标志 `/etc/gcp-egress-guard.unlock`，则拒绝启动代理并维持 `nftables` 规则。
  - `gcp-egress-guard.timer`：每 15 秒轮询一次 `/sys/class/net/<iface>/statistics/tx_bytes`，采用 `BOOT_ID`、`LAST_RAW` 与 `IFACE` 增量累加，确保断电重启、默认路由切换或跨计费月结算不会清零漏算。时钟回拨只记告警并保留累计与熔断状态，不会误当新月。**计费月按 Google 账单口径使用美国太平洋时间**（`BILLING_TZ`，默认 `PST8PDT,M3.2.0,M11.1.0`），而不是 UTC，避免每月提前 7–8 小时合闸产生超额费用。
  - 状态文件损坏或丢失时触发 **Fail-Closed（故障封闭）**：自动停止 `x-ui` 并封锁 443 端口，防止失控。配置 `/etc/gcp-egress-guard.conf` 拒绝符号链接与非 `root:root` 或组/其他用户可写的文件。
  - 跨月恢复先持久化 `RESTORE_PENDING=1`、释放守护锁后再启动 `x-ui`，避免与 `Requires=gcp-egress-guard-boot.service` 自重入死锁；只有真实启动并确认 `x-ui` 为 active 后才记成功日志并清除待恢复标记，失败会在下轮重试。
- **原因 3（不断管理面）**：到达 `LIMIT_GIB`（默认 `200 GiB`）时，守护脚本只执行 `systemctl stop x-ui` + `nftables` 仅丢弃 `tcp/udp 443` 端口流量，**不关闭虚拟机、不阻断 IAP SSH（22 端口）**，因此监控组件和人工排查依然可以随时连上，次月（太平洋时间 1 号，与 GCP 账单月一致）自动解除封锁并重新拉起 `x-ui`（若启动失败会保留重试状态）。
- **凭据与分享链接的进程参数边界**：`3X-UI` 官方 CLI 只接受 `-password` 参数，安装脚本无法消除这段短暂 argv 暴露，因此仅在本机 root 安装时使用且不回显；二维码生成通过 stdin/环境变量把 URI 交给 `qrencode`/Swift，不放进常规子进程 argv。终端默认只打印一份分享链接，只有显式 `--open-shadowrocket` 才会调用系统的 `open` 命令传递 URL scheme。

---

## 三、REALITY 伪装目标与客户端安全注意事项

- **伪装域名选择**：Xray 26.x 会对被大量节点滥用的域名提示风险告警；仓库默认采用支持 TLS 1.3 + X25519 + H2 的 `aws.amazon.com`（可根据实际网络质量改为其他合规大型网站域名，需先确认目标站在对应服务器侧可达且支持 TLS 1.3 + H2）。
- **切勿开启 `Allow Insecure`**：无论在 Shadowrocket 还是 v2rayNG 中，保持证书校验安全开关默认关闭，REALITY 本身依靠服务端私钥与客户端内置公钥完成双向抗探测验证，无需跳过安全校验。
