# GCP 计费规则、红线与停续会员说明

本文把这套方案背后涉及的 Google Cloud Always Free 免费层、Standard 网络层级出站规则、公网 IP 计费细节、停续会员影响以及美西 vs 台湾机房选型说透，方便随时查阅核对。

---

## 一、核心计费结构（分 4 项拆开看）

Google Cloud 是**按 SKU 分项计费**的，这台机器一共只涉及以下 4 个计费项：

### 1. 虚拟机算力（Compute Engine `e2-micro`）
- **规则**：每个月每账号提供 **1 台非抢占型（`STANDARD`）`e2-micro` 实例永久免费**，限制必须部署在以下 **3 个美国区域**之一：
  - `us-west1`（俄勒冈 — 亚洲/中国大陆直连推荐）
  - `us-central1`（爱荷华）
  - `us-east1`（南卡罗来纳）
- **注意**：官方是按“每月免费总小时数”计算的，单台全月运行完全覆盖。

### 2. 磁盘存储（Persistent Disk）
- **规则**：每月前 **30 GB 标准持久化磁盘（`pd-standard`）** 免费。
- **红线**：不要改成 `pd-balanced` 或 `pd-ssd`，也**不要开启自动快照**，否则会产生额外存储费。

### 3. 出站网络流量（Internet Egress — 最关键！）
- **Always Free 文档里常写的“1 GB/月免费”是 `PREMIUM` 层，而 `STANDARD` 网络层官方另有独立的免费池**：
  - 按 Google Cloud VPC 官方定价文档：**Standard Tier 每月每账号跨全区域合计前 200 GiB 出站免费**（注意：是以“出站源地域”为基础计费，**包含发往中国大陆方向的流量**）。
  - **超过 `200 GiB` 后**：按 Google Cloud VPC 官方当前公开定价，`Standard Tier` 跨所有支持的地域（含美西 `us-west1` 与台湾 `asia-east1`）前 `10 TiB` 超额单价统一为 **`$0.085 / GiB`**。
- **高危红线**：默认新建项目时 GCP 常常默认选 **`PREMIUM` 层**。`PREMIUM` 层发往中国大陆从第 1 字节起就按 **`$0.20 – $0.23 / GiB`**（随源地域浮动）收费，没有任何免费池。因此 `deploy.sh` 会在项目级（尽力）与实例级**明确锁定 `STANDARD`**，并在系统里安装网卡级 190G / 200G 熔断守护。
- **3X-UI 与守护口径**：安装脚本为 3X-UI 入站显式设置 `trafficReset: "monthly"` 的 `up+down` 软限额，仅供面板展示与二级保护；权威 200 GiB 硬兜底仍是 `gcp-egress-guard` 的网卡出站 `tx_bytes`（含协议头、系统与 IAP 流量），统计口径不同。
- **存量默认规则与付费区**：GCP 项目自带的 `default-allow-icmp` / `default-allow-internal` 等存量规则不等于本机专属规则，脚本不会承诺清理所有项目规则。默认只允许 `us-west1` / `us-central1` / `us-east1`；只有显式传入 `--allow-paid-region` 才允许免费区外机房，届时算力、磁盘和流量均可能产生真实费用。

### 4. 公网 IPv4 地址
- **公开定价**：官方 Free Tier 仅包含每月 **`1 小时`** 公网 IPv4 免费额度；如账户内有月度开发者 `$10` 赠金或其他促销赠金可抵扣，上线 2 天后以 Billing 报表里的 SKU 实际折后净应付为准。
  - **临时公网 IPv4（ephemeral）**：仅在 VM 运行并持有该 IP 时按 **`$0.005 / 小时`** 计费；VM 停止即释放临时 IP，停止期间不产生该 IP 地址费用。
  - **在用静态公网 IPv4（in-use）**：只要仍绑定在实例上，无论 VM 运行或停止都按 **`$0.005 / 小时`** 计费，按 730–744 小时满月估算约为 **`$3.65 – $3.72 / 月`**。
  - **闲置静态公网 IPv4（unused）**：静态 IP 被解绑，或删除 VM 时未一并释放 IP，均按 **`$0.01 / 小时`**（约 `$7.30 / 月`，**双倍收费**）计费。
- **两个模式怎么选**：
  - `STATIC_IP_MODE="ephemeral"`（默认）：临时 IP。开机分配、关机释放，**不存在忘删静态 IP 被双倍收费的风险**；缺点是机器关机重启后 IP 会变，需要执行 `./scripts/generate_qr.sh --refresh-ip` 重新生成并扫码一次。
  - `STATIC_IP_MODE="static"`：固定静态 IP。IP 永久不变，对重度使用 ChatGPT / Claude 等需要出口 IP 稳定防风控的人体验最好；**停用或删机时务必运行 `./scripts/teardown.sh` 顺带删掉静态 IP**。`teardown.sh` 默认**不删除**项目级防火墙规则，只有显式传 `--delete-firewall` 并确认才会清理 `allow-proxy-443` / `allow-ssh-from-iap`。

---

## 二、假如以后停续 Google AI Pro 会员，VPN 还能用吗？

**答案：可以继续正常使用，不会断网或停机。**

> 补充前置条件：Google AI Pro 的开发者每月 `$10` 赠金需你在会员有效期内主动加入 **Google Developer Program（创建开发者资料页）** 并关联结算账号才会按月发放（不追溯历史月份）。

1. **免费层与会员无关**：`e2-micro` 算力、30GB 标准盘和每月 200 GiB Standard 出站流量来自 Google Cloud 自身的 **Always Free**，只看你的 GCP 结算账号与绑定卡是否有效。
2. **已发放的开发者赠金不会收回**：取消 Google AI Pro 会员后，只是**下个月起不再新发每月 `$10` 开发者赠金**；此前已经到账的每笔赠金仍按各自发放日起 **1 年有效期**继续保留抵扣（具体到期日以 GCP Billing → Credits 页面为准）。
3. **存量赠金也全过期以后**：唯一可能产生现金支出的只有上述公网 IPv4 费（约 `$3.65–$3.72 / 月`，折合人民币约二十多块）；如果你只看重固定 IP 的稳定性，即便全自费也明显低于同规格独享商业专线。

---

## 三、24h / 48h 账单核对清单（上线 2 天后必看）

打开 Google Cloud 控制台的 **Billing → Reports（结算报告）**：
1. 右侧“分组依据（Group by）”选 **「SKU」**；
2. 勾选查看 **「未折扣费用（Cost before credits）」** 与 **「应付金额 / 折后费用（Cost after credits）」**；
3. 逐项对照：
   - `E2 Micro Instance Core / Ram` → 应被免费层全额抵扣，净应付 **`0`**；
   - `Storage PD Capacity` → 应被免费层全额抵扣，净应付 **`0`**；
   - `External IP`（SKU `C054-7F72-A02E` 等）→ 核对实际费用与是否已有月度/促销赠金抵扣；
   - `Network Internet Egress` → SKU 必须标明 **`Standard Tier`** 且 200 GiB 内净应付 **`0`**（**绝不能出现 Premium Tier 或 China Egress 高价项**）。

---

## 三之二、BigQuery 真实账单导出与方案 B-Daily 按天沉淀流量校准

开源模板默认关闭 BigQuery（保持零额外配置、按公开单价粗估）；如果你希望小组件和命令行自动拉取 GCP 官方真实账单，并区分「占 200 GiB 免费池」与「免占池命中流量」，按下面 3 步开启即可（BigQuery 永久免费层提供每月 `10 GiB` 存储与 `1 TiB` 查询额度，本工具单月账单查询仅扫描数 KB～数 MB）：

### 1. 一键初始化 Dataset 与净支出预算告警

```bash
./scripts/setup_billing_export.sh
```

脚本会幂等完成：
- 启用 `bigquery.googleapis.com` 与 `billingbudgets.googleapis.com`；
- 在当前项目创建 `US` 多区域 BigQuery Dataset（默认 `billing_export`）；
- 创建一条**扣除所有折扣与赠金后的净支出预算告警**（`include-all-credits`，默认 USD 为 `1`，JPY 为 `150`，可通过 `--net-budget` 调整）；
- 将 `BILLING_BQ_DATASET`、`BILLING_BQ_TABLE`（默认推导为 Standard 表 `gcp_billing_export_v1_<BILLING_ID>`，如需 Detailed 表可自行覆盖）、`BILLING_SYNC_INTERVAL_MINUTES="60"`、`GUARD_CALIBRATION_MODE="display"`、`GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.15"` 写入本地 `config.env`。

### 2. 在网页端手动点一次开启导出（约 30 秒）

1. 打开 Google Cloud Console → [Billing Export](https://console.cloud.google.com/billing/export)；
2. 切到 **BIGQUERY EXPORT** 标签；
3. 开启 **Standard usage cost**（推荐）或 **Detailed usage cost**，项目选当前部署项目，数据集选 `billing_export`，保存即可。

> [!NOTE]
> Billing Export **不会回溯历史账单**，首次落表通常需要数小时。在表尚未生成期间，小组件与 `./scripts/check_status.sh` 会自动无缝回退到公开单价粗估模式，不会报错或影响代理。

### 3. 查账与方案 B-Daily 原理

随时运行 `./scripts/check_billing.sh`（可加 `--month YYYY-MM`、`--all-projects` 或 `--json`）查看拆清的 **毛费用 / `FREE_TIER` 免费层命中 / `PROMOTION` 赠金命中 / 其他抵扣 / 现金净实付** 与 SKU 明细；小组件后台默认每 60 分钟自动刷新一次账单缓存，手动点击 `↻` 则立即传 `--sync-billing` 强制同步。

方案 B-Daily（按天沉淀流量校准）的 4 道安全阀：
- **零点锚点与 24 小时沉淀门禁**：VPS 守护每天太平洋时间零点后首次运行将累计网卡字节写入 `daily_checkpoints`；采集器仅选取**已沉淀满 24 小时**且被 BigQuery `max_export_time` 完整覆盖的闭合日界线，规避 2～24 小时入库延迟误差。
- **严禁把付费流量算成免占池**：`Carrier Peering`、`Premium Tier` 等所有其他付费出站 SKU（即使被赠金抵扣为实付 `0`）都会被单独剔除，绝不计入免占池差值。
- **15% 安全帽与 `display` / `daily_writeback` 双开关**：开源模板默认 `GUARD_CALIBRATION_MODE="display"`（仅校准小组件展示，VPS 保持纯网卡保守熔断）；设为 `daily_writeback` 时，采集器将合法校准结果经 IAP SSH 原子写回 VPS `calibration` 文件，守护内仍二次强制夹紧在 `GUARD_CALIBRATION_MAX_EXEMPT_RATIO`（默认 `0.15`，硬上限 `0.25`）。
- **跨机共享池反向收紧与 Fail-Closed**：当 BigQuery 账号级 Standard 出站大于本机网卡读数时（说明同账号他机也在消耗 200 GiB 免费池），自动将 `EXEMPT_BYTES` 置 `0` 并写入 `SHARED_EXTRA_BYTES` 提前预警与熔断；跨 `MONTH_PT` 自动清空作废旧校准，校准文件若为 symlink、非 `root:root`、组/其他可写或字段损坏，守护直接忽略并退回纯网卡计数。

### 4. 账户赠金余额（基线锚点 + BigQuery 实时倒扣）

Google Cloud 官方 API 与 `gcloud` 均**不提供“剩余赠金余额”直接查询接口**。本工具包采用透明、可控的“锚点 + 实时倒扣”机制：
1. 在 macOS 小组件点击 **「填入余额 / 校准」**（或在本地 `config.env` 填写 `CREDIT_BALANCE_BASELINE`、`CREDIT_BALANCE_CURRENCY`、`CREDIT_BALANCE_AS_OF`），记录你在 GCP Console **Billing → Credits** 页面看到的当前余额；
2. 启用 BigQuery 导出后，采集器会自动汇总该时间点之后全账号已入账的 `PROMOTION` 抵扣额并实时扣减，展示预计剩余余额；
3. 由于入账存在小时级延迟，且可能出现新发月度赠金或赠金过期，面板同时保留 **「核对 ↗」** 按钮，建议每月或新发赠金后点击 **「校准」** 复核一次。

---

## 四、选型对比：美国俄勒冈免费机 vs 台湾低延迟机

很多朋友会好奇：为什么不直接把免费机开在离大陆更近的台湾（`asia-east1`）？原因如下：

| 对比维度 | 美国俄勒冈（`us-west1`，本仓库默认） | 台湾彰化（`asia-east1`） |
| :--- | :--- | :--- |
| **物理延迟（华南参考）** | 约 `190–220 ms` | 约 `40–70 ms`（体感更跟手） |
| **是否属于免费层** | **是**（算力+30G盘+200G Standard 全免费） | **否**（台湾不在 Always Free 名单内） |
| **算力成本（24h 运行）** | **永久 `$0`** | `e2-micro` 公开目录参考约 `$6.8–$7.1/月`，`e2-medium` 约 `$27+/月`（以官方价格计算器/Billing 为准） |
| **公网 IPv4（全月）** | 约 `$3.65–$3.72/月`（可用赠金抵扣） | 约 `$3.65–$3.72/月` |
| **Standard 流量（200G 后超额）** | `$0.085 / GiB`（前 200G 全账号共享免费） | `$0.085 / GiB`（前 200G 全账号共享免费） |
| **是否推荐** | **主力首选**：稳定省心，适合 AI / 办公 / 视频 | 仅建议预算充足（如月度 `$10` 赠金配合定时关机或愿意自费）且极度在意 50ms 延迟时尝试 |
