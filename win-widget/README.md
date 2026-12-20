# 🪟 win-widget — Windows 托盘流量油表

macOS 有菜单栏小组件，Windows 有**系统托盘油表**：常驻右下角，实时显示
`已用流量/200G 额度`、`出口均速`、`费用预估`、`红线体检`，靠近 190G 预警、
200G 熔断时自动弹窗提醒。

## 功能一览

- 托盘图标 = 流量进度条（绿色 `<95%` 且体检正常，橙色 `≥95%` / 已达预警 / 红线体检有告警，红色 `≥100%` / 已熔断，灰色 `!` = 数据异常 / 拉取失败 / 服务器未处于 `RUNNING`）
- 悬停图标：`20.0/200G(10%) 均速1.2MB/s $0.14 OK 12:00`（启用 BigQuery 后自动显示校准占池用量与官方净实付金额）
- 右键「立即刷新」/ 双击图标会自动传 `--sync-billing` 强制同步一次 BigQuery 账单，定时轮询仍走 60 分钟缓存。
- 双击图标：弹出完整状态 balloon（天数、告警明细、更新时间）
- 右键菜单：立即刷新 / 开机自启 / 打开设置目录 / 关于 / 退出
- 到达 190G 预警线、200G 熔断线时自动气球通知（与服务器守护脚本口径一致）

## 原理

```
GcpVpsWidget.exe (托盘, 每 120s)
   └─ wsl.exe → bash win-widget/scripts/collect.sh
        └─ python3 mac-widget/scripts/collect_status.py  (与 mac 组件同源)
             ├─ gcloud API: 实例/磁盘/静态IP/快照 红线体检 + 费用估算
             └─ IAP SSH: 服务器网卡计数 → 已用 GiB / 190G / 200G
```

数据与 mac 菜单栏组件、`./scripts/check_status.sh` **完全同源同口径**。

## 安装（一条命令，无需管理员权限、无需 .NET SDK）

在仓库根目录的 PowerShell 里执行：

```powershell
powershell -ExecutionPolicy Bypass -File win-widget\build.ps1
```

自动完成：用系统自带 .NET 编译器（无需装任何 SDK）→ 安装到
`%LOCALAPPDATA%\GcpVpsWidget\` → 写入默认设置 → 询问是否立即启动 + 开机自启。

## 配置

设置文件：`%LOCALAPPDATA%\GcpVpsWidget\settings.json`

```json
{
  "distro": "Ubuntu-22.04",
  "repo": "/root/gcp-free-vps-kit",
  "pollSeconds": 120
}
```

- `distro`：WSL 发行版名称（`wsl -l -v` 查看）
- `repo`：仓库在 WSL 内的路径
- `pollSeconds`：轮询间隔（建议 ≥120，太小会频繁建立 IAP 连接）

代理沿用仓库 `config.env` 的 `PROXY_URL`，无需重复配置。
调试：同目录下 `last.json`（最近一次数据）、`last_error.txt`（最近一次错误）、
`poll_trace.txt`（最近一次轮询走到哪一步）。

## 卸载

```powershell
# 默认卸载：移除程序与开机自启项，保留 settings.json 与缓存
powershell -ExecutionPolicy Bypass -File win-widget\build.ps1 -Uninstall

# 彻底卸载：同时删除 settings.json 与所有缓存
powershell -ExecutionPolicy Bypass -File win-widget\build.ps1 -Uninstall -Purge
```

默认仅移除 `GcpVpsWidget.exe` 与开机自启项，`settings.json`、`alert_state.json` 与 `last*.json` 缓存会保留（如需全部清空请加 `-Purge`）。注意这些缓存含 GCP 项目 ID、公网 IP 与费用估算，属本机隐私，不要打包分享（见 [SECURITY.md](../SECURITY.md)）。

## 前提条件

1. 已完成仓库部署，WSL 里 `gcloud auth login` 有效，`config.env` 与
   `local/ssh_config` 存在（非部署机可先按 README「日常操作」补齐）。
2. `config.env` 配好 `PROXY_URL`（网络受限时必需）。
3. 服务器处于 RUNNING（关机时图标显示灰色 ! 属正常）。
