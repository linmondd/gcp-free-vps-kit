# macOS 菜单栏与桌面悬浮监控小组件（GCPVPSMonitor）

原生 SwiftUI + AppKit 轻量监控组件（macOS 14+，支持 Apple Silicon 与 Intel Mac），不占 Dock 栏，可随时一键 **📌 钉在桌面**。

## 功能

- **本月出站流量油表**：读取单机主网卡出站 `tx_bytes`，显示 `已用量 / 200 GiB` 与百分比进度条。启用 BigQuery Billing Export 后，自动切换为「方案 B-Daily」校准视角，拆分「占 200 GiB Standard 免费池（校准基线 + 实时网卡增量）」与「免占池命中流量（不占上限）」，并保留跨机共享池反向收紧提醒。
- **真实账单自动校准与粗估回退**：后台轮询默认每 60 分钟自动拉取一次 BigQuery 真实账单缓存（手动点击 `↻` 则立即传 `--sync-billing` 强制同步），拆分展示「毛费用 / `FREE_TIER` / `PROMOTION` / 现金净实付」；未启用导出或表尚未生成时自动平滑回退到公开单价粗估模式。
- **双层阈值桌面通知**：到达 `190 GiB` 预警线或 `200 GiB` 断代理线时弹窗提醒（按项目、实例、自然月与告警类型自动去重）。通知由 `osascript` 发出，macOS 可能将其归属为“脚本编辑器（Script Editor）”，请到“系统设置 → 通知”中允许其通知。
- **计费红线体检**：覆盖免费区、机型、是否抢占、磁盘类型、磁盘容量、快照、网络层级与静态 IP 状态等免费层/计费项；不检查防火墙规则、面板 `127.0.0.1` 绑定或 `2096` 端口暴露，这些安全控制由 `deploy.sh` / `install_3xui.sh` 负责。
- **一键日常操作**：
  - 顶部 `↻` 手动实时刷新（带状态反馈条）
  - 一键打开 GCP 官方 SKU 账单报表 / 赠金明细
  - 一键开启 IAP SSH 加密隧道并在浏览器打开 3X-UI 后台
  - 一键确认后紧急关机或开机止损

## 安装与启动

> 前置要求：已安装 Apple Xcode Command Line Tools（用于编译原生 Swift 代码，缺失时先运行 `xcode-select --install`）。

在仓库根目录执行完 `./deploy.sh` 后，运行：

```bash
bash mac-widget/build.sh
```

编译后的 App 安装在 `~/Applications/GCPVPSMonitor.app`，并注册登录自启 LaunchAgent（`~/Library/LaunchAgents/com.gcpfreevps.monitor.plist`）。

仅验证编译而不安装：

```bash
bash mac-widget/build.sh --check-only
```

## 退出与卸载

- **仅本次退出**：点击组件右下角「退出监控」。
- **彻底关闭开机自启并卸载**（也可运行 `bash mac-widget/build.sh --uninstall`）：

```bash
launchctl bootout "gui/$(id -u)/com.gcpfreevps.monitor" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/com.gcpfreevps.monitor.plist
rm -rf ~/Applications/GCPVPSMonitor.app
defaults delete com.gcpfreevps.monitor 2>/dev/null || true
```

脚本不会自动删除历史采集缓存 `mac-widget/cache/`；确认不再需要后可由你手动清理。缓存里的 `latest_status.json` 含 GCP 项目 ID、公网 IP 与费用估算，属本机隐私，不要打包分享（见 [SECURITY.md](../SECURITY.md)）。
