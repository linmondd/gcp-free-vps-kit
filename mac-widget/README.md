# macOS 菜单栏与桌面悬浮监控小组件（GCPVPSMonitor）

原生 SwiftUI + AppKit 轻量监控组件（macOS 14+，支持 Apple Silicon 与 Intel Mac），不占 Dock 栏，可随时一键 **📌 钉在桌面**。

## 功能

- **本月出站流量油表**：实时读取服务器网卡 `tx_bytes`（与 GCP 账单同口径），显示 `已用量 / 200 GiB` 与百分比进度条。
- **双层阈值桌面通知**：到达 `190 GiB` 预警线或 `200 GiB` 断代理线时，通过 macOS 原生系统通知弹窗提醒（按自然月自动去重）。
- **防反撸 4 项红线体检**：自动校验机房是否在美西/美中/美东免费区、机型是否为非抢占 `e2-micro`、网络层级是否为 `STANDARD`、磁盘与快照是否超标、是否存在闲置静态 IP。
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
- **彻底关闭开机自启并卸载**：

```bash
launchctl bootout "gui/$(id -u)/com.gcpfreevps.monitor" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/com.gcpfreevps.monitor.plist
rm -rf ~/Applications/GCPVPSMonitor.app
```
