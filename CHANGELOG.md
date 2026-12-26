# 更新记录（CHANGELOG）

本文档按版本汇总 `gcp-free-vps-kit` 的主要功能演进、稳定性修复与安全改进。所有条目均已脱敏，不含任何个人账号、项目、实例、公网 IP 或凭据信息。

---

## v1.5.0（2026-12-26）

### 新增
- **macOS 监控组件 `24小时 / 7天 / 30天` 交互式流量柱状图**：
  - 支持在面板「用量趋势」卡片内一键切换近 `24小时`、`7天`、`30天` 三个时间视角，以及折叠收起；
  - 采用与进度条一致的多段浅蓝→钴蓝渐变柱体（顶部玻璃微光、峰值微阴影），悬停或点击任意柱子即可查看该时段/日期的精确用量与实时标记；
  - 无 BigQuery 的开源用户也能直接使用服务器本地统计生成的趋势图，开启 BigQuery 实账导出的用户则自动回填近 30 天历史日出站与早期小时分布。
- **VPS 跨月小时/日级流量账本（`usage_history`）**：[vps/gcp-egress-guard.sh](vps/gcp-egress-guard.sh) 新增独立 `0600` 原子账本（保留最近 `72` 小时与 `35` 天，跨 `MONTH_PT` 自动延续不清零）；坏档或写入异常一律忽略，绝不触发 `fail-closed` 误断流，`DRY_RUN=1` 仍保持零副作用。

### 优化
- **账单缓存升级至 `schema_version = 4`**：`billing_cache.json` 内置 `traffic_history_cache`，日常 15 分钟轮询复用缓存零额外 BigQuery 查询；点击刷新按钮（`↻`）时强制重同步。

---

## v1.4.0（2026-12-26）

### 新增
- **macOS 监控组件账户赠金余额跟踪**：支持通过 `config.env` 或面板内「填入余额 / 校准」弹窗设定基线与时间点，在开启 BigQuery 实账导出后自动倒扣期间 `PROMOTION` 赠金消耗并显示预计剩余余额（附直达官方赠金页核对入口）。*(注：Google Cloud 暂未开放剩余赠金余额的公开查询 API，基线需手动校对一次。)*
- **新增脱敏更新记录文档**：建立根目录 `CHANGELOG.md`，并在 [README.md](README.md)、[mac-widget/README.md](mac-widget/README.md) 与 [docs/BILLING_AND_REDLINES.md](docs/BILLING_AND_REDLINES.md) 同步补齐说明。

### 优化
- **macOS 监控面板浅蓝/冷蓝视觉重构（自适应浅色与深色模式）**：
  - 流量进度条升级为多段天青→天蓝→蔚蓝→钴蓝渐变（搭配柔和顶部玻璃高光、尾端微光与浅橙色预警刻度，预警/熔断状态自动切换琥珀/绯红渐变）。
  - 去除满屏绿色胶囊干扰，正常状态改为安静小圆点与灰字；「本月需自付」成为单一视觉焦点。
  - 面板高度按内容实时自适应，消除默认折叠后的底部留白；展开明细时保持顶部置顶与顺滑滚动。
  - 统一「查看费用构成」与「免费防扣费体检」右侧折叠箭头方向，调整为自然时间表达（例如 `12 月账期 · 剩 6 天重置`）与清晰按钮层级。
- **零英文堆砌中文账单视图**：将 BigQuery SKU 按 `服务器算力`、`标准硬盘存储`、`公网标准流量`、`运营商对等流量` 等中文大类汇总展示，默认折叠明细，保留二级展开查看原始英文 SKU。
- **主界面隐私防误露**：顶栏不再明文显示公网 IP，改为区域中文名 + 一键「复制 IP」按钮，截屏分享无需手动打码。
- **VPS 网络稳连默认调优**：[vps/setup_vps.sh](vps/setup_vps.sh) 新增 TCP 保活（`60s`/`15s`/`5`）、`tcp_mtu_probing=1`、`tcp_slow_start_after_idle=0`、`8 MB` 安全收发缓冲上限，并将 `apt-daily` / `apt-daily-upgrade` / `man-db` 定时任务移至北京时间凌晨低峰（`04:00–04:45`）；[vps/install_3xui.sh](vps/install_3xui.sh) 为入站启用 Xray `sockopt` 保活（`tcpKeepAliveIdle: 60`、`tcpKeepAliveInterval: 15`）。

### 修复
- **BigQuery 实账解析与按天校准准确性**：修复 `TIMESTAMP` 字符串格式解析、`Oregon` 标准出站流量 SKU 识别以及单独成行的免费层负数抵扣 SKU 归类，使账面原价、免费已省、赠金已抵与 `¥0` 净实付准确对齐，并完整打通按天沉淀流量校准。
- **账单缓存版本校验与点开即刷新**：引入 `BILLING_CACHE_SCHEMA_VERSION` 递增淘汰旧格式缓存，并在弹窗/悬浮面板打开时自动检测并加载磁盘更新的数据。

---

## v1.3.0（2026-12-21）

### 优化与修复
- **macOS 监控组件弹窗稳健性**：将顶栏与底栏固定在滚动区外，限制弹窗最大高度防止顶部被裁切；对重复的 `gcloud` 报错做摘要合并与默认折叠；新增电脑从休眠唤醒后延迟自动刷新。

---

## v1.2.0（2026-12-20）

### 新增
- **BigQuery 真实账单导出与净支出预算告警**：新增 `scripts/setup_billing_export.sh`、`scripts/check_billing.sh` 与 `scripts/billing_bq.py`，幂等创建 `US` 多区域数据集及扣除全部折扣/赠金后的净支出预算告警，支持毛费 / `FREE_TIER` / `PROMOTION` / 现金净实付拆分与无配置无缝回退。
- **方案 B-Daily 按天沉淀流量校准**：VPS 守护新增太平洋零点 `daily_checkpoints` 与带 `15%` 安全帽、跨月归零和坏档 `fail-closed` 校验的 `calibration` 读取；采集器仅结算已沉淀满 24 小时的闭合日界线，剔除非免费池付费出站，并支持跨机共享免费池反向收紧。
- **脱敏回归测试套件收编**：统一收口至 `tests/`（入口 `tests/run_all.py`），覆盖守护、采集器、脚本与部署校验。
- **Windows 部署专线与托盘油表**：新增 `scripts/windows_preflight.ps1`、`scripts/setup_windows_client.sh`、`win-widget/` 与 `docs/WINDOWS_CHINA.md`。

### 安全
- 新增提交前防泄密钩子与 CI 扫描（`scripts/check_secrets.sh`、`.githooks/pre-commit`、`.github/workflows/secret-scan.yml`）及隐私边界说明 [SECURITY.md](SECURITY.md)。
- 加固代理环境变量校验、`WSL2` 兼容与计费红线防护。

---

## v1.1.0（2026-12-19）

### 加固与优化
- 加固网卡级流量熔断守护（`gcp-egress-guard`）、`3X-UI` 安全重置流程（`--force-reset-3xui` 备份与关联表清理）、`deploy.sh` 输入校验、子进程并发超时回收与全套中文新手文档。

---

## v1.0.0（2026-12-19）

### 初始发布
- 发布 `gcp-free-vps-kit` 首个可用版本：一键部署 GCP Always Free 免费层 VPS、锁定 `STANDARD` 网络层、双层 `190G` / `200G` 流量熔断守护、`3X-UI`（VLESS-Reality）本地化安装、二维码生成以及 macOS 菜单栏监控小组件。
