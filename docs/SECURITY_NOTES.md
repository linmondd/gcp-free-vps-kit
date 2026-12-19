# 安全架构与防超额设计说明

本文说明本仓库在云服务器、防火墙、代理面板以及流量守护上的关键安全边界，方便安全审计或二次改造。

---

## 一、最小公网暴露面设计

默认部署后，云服务器公网暴露端口只有 **1 个用途（端口 443）**：

1. **禁止公网直接 SSH（TCP 22）与 RDP（TCP 3389）**
   - `deploy.sh` 会自动清理新建项目自带的 `default-allow-ssh` 和 `default-allow-rdp` 默认规则。
   - SSH 登录仅保留 `allow-ssh-from-iap`，源 IP 段严格限制为 Google Cloud IAP 官方转发网段 **`35.235.240.0/20`**，并配合实例级 `--service-account`（零 IAM 权限账号）与 `--no-scopes`。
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
  - `gcp-egress-guard-boot.service`：在 `network-online.target` 与 `x-ui.service` 启动之前运行 `--boot` 检查；如当月已触发熔断且没有人工解锁标志 `/etc/gcp-egress-guard.unlock`，则拒绝启动代理并维持 `nftables` 规则。
  - `gcp-egress-guard.timer`：每 15 秒轮询一次 `/sys/class/net/<iface>/statistics/tx_bytes`，采用 `BOOT_ID` 与 `LAST_RAW` 增量累加，确保断电重启或跨 UTC 月结算不会清零漏算。
  - 状态文件损坏或丢失时触发 **Fail-Closed（故障封闭）**：自动停止 `x-ui` 并封锁 443 端口，防止失控。
- **原因 3（不断管理面）**：到达 `LIMIT_GIB`（默认 `200 GiB`）时，守护脚本只执行 `systemctl stop x-ui` + `nftables` 仅丢弃 `tcp/udp 443` 端口流量，**不关闭虚拟机、不阻断 IAP SSH（22 端口）**，因此监控组件和人工排查依然可以随时连上，次月 UTC 1 号自动解除封锁并重新拉起 `x-ui`。

---

## 三、REALITY 伪装目标与客户端安全注意事项

- **伪装域名选择**：Xray 26.x 会对被大量节点滥用的域名提示风险告警；仓库默认采用支持 TLS 1.3 + X25519 + H2 的 `aws.amazon.com`（可根据实际网络质量改为其他合规大型网站域名，需先确认目标站在对应服务器侧可达且支持 TLS 1.3 + H2）。
- **切勿开启 `Allow Insecure`**：无论在 Shadowrocket 还是 v2rayNG 中，保持证书校验安全开关默认关闭，REALITY 本身依靠服务端私钥与客户端内置公钥完成双向抗探测验证，无需跳过安全校验。
