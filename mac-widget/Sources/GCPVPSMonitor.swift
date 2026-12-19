import Cocoa
import SwiftUI
import Network

// MARK: - Data Model

struct VPSStatus: Codable {
    let updated_at: String
    let updated_iso: String
    let project_id: String
    let zone: String
    let region: String
    let free_region_ok: Bool
    let instance_name: String
    let billing_account: String
    let vm_status: String
    let machine_type: String
    let provisioning_model: String
    let network_tier: String
    let external_ip: String
    let static_ip: String
    let static_ip_count: Int
    let unused_static_ip_count: Int
    let disk_type: String
    let disk_size_gb: Int
    let snapshot_count: Int
    let ssh_ok: Bool
    let xui_active: Bool
    let guard_active: Bool
    let month_utc: String
    let used_bytes: Int64
    let used_gib: Double
    let warn_bytes: Int64
    let warn_gib: Double
    let limit_bytes: Int64
    let limit_gib: Double
    let free_pool_gib: Double
    let days_until_utc_reset: Double
    let mem_used_mb: Int
    let mem_total_mb: Int
    let swap_used_mb: Int
    let swap_total_mb: Int
    let warned: Int
    let tripped: Int
    let overage_gib: Double
    let overage_usd: Double
    let est_ip_usd_so_far: Double
    let est_ip_usd_full_month: Double
    let est_total_gross_usd: Double
    let credit_note: String
    let health_ok: Bool
    let alerts: [String]
    let errors: [String]
}

// MARK: - Portable Paths

enum AppPaths {
    static let repoRoot: String = {
        if let fromPlist = Bundle.main.object(forInfoDictionaryKey: "GCPVPSRepoRoot") as? String,
           !fromPlist.isEmpty,
           FileManager.default.fileExists(atPath: fromPlist) {
            return fromPlist
        }
        if let fromEnv = ProcessInfo.processInfo.environment["GCP_VPS_KIT_ROOT"],
           !fromEnv.isEmpty {
            return fromEnv
        }
        return FileManager.default.currentDirectoryPath
    }()

    static let collectorScript = "\(repoRoot)/mac-widget/scripts/collect_status.py"
    static let cacheFile = "\(repoRoot)/mac-widget/cache/latest_status.json"
    static let sshConfig = "\(repoRoot)/local/ssh_config"
    static let credentialsFile = "\(repoRoot)/local/credentials.txt"
    static let sshHostAlias = "gcp-free-vps"
    static let pythonBin = "/usr/bin/python3"
    static let sshBin = "/usr/bin/ssh"

    static var gcloudBin: String {
        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/gcloud",
            "/opt/homebrew/share/google-cloud-sdk/bin/gcloud",
            "/usr/local/bin/gcloud",
            "/usr/local/share/google-cloud-sdk/bin/gcloud",
            "\(home)/google-cloud-sdk/bin/gcloud",
            "/usr/bin/gcloud"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return candidates[0]
    }

    static var childPATH: String {
        let home = NSHomeDirectory()
        return "/opt/homebrew/share/google-cloud-sdk/bin:/usr/local/share/google-cloud-sdk/bin:\(home)/google-cloud-sdk/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin"
    }
}

// MARK: - Thread-Safe Helpers

private final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: - Store

@MainActor
final class MonitorStore: ObservableObject {
    @Published var status: VPSStatus?
    @Published var isRefreshing: Bool = false
    @Published var refreshFeedback: String?
    @Published var actionNotice: String?
    @Published var isPinned: Bool = UserDefaults.standard.bool(forKey: "GCPVPSMonitor.isPinned")
    @Published var isMutatingVM: Bool = false
    @Published var isOpeningPanel: Bool = false

    private var refreshTimer: Timer?
    private var tunnelProcess: Process?
    private var feedbackSeq: Int = 0
    var onStatusChange: (() -> Void)?
    var onPinToggle: ((Bool) -> Void)?

    init() {
        loadCache()
        startAutoRefresh()
    }

    func loadCache() {
        let url = URL(fileURLWithPath: AppPaths.cacheFile)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(VPSStatus.self, from: data) else {
            return
        }
        self.status = decoded
        self.onStatusChange?()
    }

    func startAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        refresh()
    }

    func refresh(manual: Bool = false) {
        guard !isRefreshing else { return }
        isRefreshing = true
        feedbackSeq += 1
        actionNotice = nil
        if manual {
            refreshFeedback = "正在拉取最新流量与服务器状态..."
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: AppPaths.pythonBin)
            proc.arguments = [AppPaths.collectorScript]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = AppPaths.childPATH
            env["GCP_VPS_KIT_ROOT"] = AppPaths.repoRoot
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let errBox = LockedBox(Data())
            let timedOutBox = LockedBox(false)
            let watchdog = DispatchWorkItem {
                if proc.isRunning {
                    timedOutBox.set(true)
                    proc.terminate()
                }
            }

            var decoded: VPSStatus?
            var errMsg: String?

            do {
                try proc.run()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 95, execute: watchdog)

                let readGroup = DispatchGroup()
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
                    readGroup.leave()
                }

                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                readGroup.wait()
                proc.waitUntilExit()
                watchdog.cancel()

                if timedOutBox.get() {
                    errMsg = "采集脚本超时（95秒），请检查网络后重试"
                } else if proc.terminationStatus == 0, let obj = try? JSONDecoder().decode(VPSStatus.self, from: data) {
                    decoded = obj
                } else {
                    let errStr = String(data: errBox.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    errMsg = errStr.isEmpty ? "采集脚本返回错误 (\(proc.terminationStatus))" : errStr
                }
            } catch {
                watchdog.cancel()
                errMsg = "无法执行采集脚本：\(error.localizedDescription)"
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isRefreshing = false
                self.feedbackSeq += 1
                let seq = self.feedbackSeq

                if let decoded {
                    self.status = decoded
                    self.onStatusChange?()
                    self.notifyThresholdsIfNeeded(decoded)
                    if manual {
                        let hhmmss = String(decoded.updated_at.suffix(8))
                        self.refreshFeedback = decoded.ssh_ok
                            ? "已刷新最新数据（\(hhmmss)）"
                            : "已刷新，但 IAP 通道暂时超时（展示缓存流量）"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
                            guard let self, self.feedbackSeq == seq else { return }
                            self.refreshFeedback = nil
                        }
                    } else if decoded.ssh_ok {
                        self.refreshFeedback = nil
                    }
                } else if let errMsg {
                    self.refreshFeedback = errMsg
                    self.actionNotice = errMsg
                }
            }
        }
    }

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: "GCPVPSMonitor.isPinned")
        onPinToggle?(isPinned)
    }

    func openURL(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    func openPanelViaTunnel() {
        guard !isOpeningPanel else { return }
        let creds = readCredentials()
        guard let panelURL = creds["PANEL_LOCAL_TUNNEL_URL"],
              let portStr = creds["PANEL_PORT"],
              let port = UInt16(portStr) else {
            actionNotice = "未能从 local/credentials.txt 读取面板地址，请先运行 deploy.sh"
            return
        }

        isOpeningPanel = true
        actionNotice = "正在准备 IAP 加密隧道打开 3X-UI 后台..."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if Self.isLocalPortOpen(port: port) {
                DispatchQueue.main.async {
                    self?.isOpeningPanel = false
                    self?.actionNotice = nil
                    self?.openURL(panelURL)
                }
                return
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: AppPaths.sshBin)
            proc.arguments = [
                "-F", AppPaths.sshConfig,
                "-o", "ExitOnForwardFailure=yes",
                "-o", "ServerAliveInterval=15",
                "-o", "ServerAliveCountMax=3",
                "-N",
                "-L", "127.0.0.1:\(port):127.0.0.1:\(port)",
                AppPaths.sshHostAlias
            ]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = AppPaths.childPATH
            proc.environment = env
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice

            do {
                try proc.run()
            } catch {
                DispatchQueue.main.async {
                    self?.isOpeningPanel = false
                    self?.actionNotice = "启动 SSH 隧道失败：\(error.localizedDescription)"
                }
                return
            }

            DispatchQueue.main.async {
                self?.cleanupTunnel()
                self?.tunnelProcess = proc
            }

            var ready = false
            for _ in 0..<40 {
                if !proc.isRunning { break }
                if Self.isLocalPortOpen(port: port) {
                    ready = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.5)
            }

            if !ready && proc.isRunning {
                proc.terminate()
            }

            DispatchQueue.main.async {
                self?.isOpeningPanel = false
                if ready {
                    self?.actionNotice = nil
                    self?.openURL(panelURL)
                } else {
                    self?.cleanupTunnel()
                    self?.actionNotice = "IAP 隧道超时，请稍后重试或检查网络"
                }
            }
        }
    }

    func confirmAndToggleVM() {
        guard !isMutatingVM else { return }
        guard let s = status, s.instance_name != "unconfigured", s.project_id != "unconfigured" else {
            actionNotice = "尚未配置服务器，请先运行 deploy.sh"
            return
        }
        let currentlyRunning = s.vm_status == "RUNNING"
        let alert = NSAlert()
        alert.alertStyle = currentlyRunning ? .warning : .informational
        if currentlyRunning {
            alert.messageText = "确认立即关闭服务器 \(s.instance_name) 吗？"
            if s.static_ip_count > 0 {
                alert.informativeText = "关机后会立即切断所有代理连接并停止出站流量；但已保留的静态 IP（\(s.static_ip)）仍按 $0.005/小时继续计费。"
            } else {
                alert.informativeText = "关机后会立即切断所有代理连接；当前使用临时 IP，关机期间 IP 将自动释放不计费，下次开机 IP 会变化。"
            }
            alert.addButton(withTitle: "确认关机")
            alert.addButton(withTitle: "取消")
        } else {
            alert.messageText = "确认启动服务器 \(s.instance_name) 吗？"
            alert.informativeText = "将恢复开机并自动拉起 3X-UI 与网卡流量熔断守护。"
            alert.addButton(withTitle: "确认开机")
            alert.addButton(withTitle: "取消")
        }

        NSApp.activate(ignoringOtherApps: true)
        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return }

        isMutatingVM = true
        actionNotice = currentlyRunning ? "正在关机止损中..." : "正在启动服务器中..."
        let subcmd = currentlyRunning ? "stop" : "start"
        let instanceName = s.instance_name
        let zone = s.zone
        let projectId = s.project_id

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: AppPaths.gcloudBin)
            proc.arguments = [
                "compute", "instances", subcmd,
                instanceName,
                "--zone=\(zone)",
                "--project=\(projectId)",
                "--quiet"
            ]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = AppPaths.childPATH
            proc.environment = env
            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe

            let timedOutBox = LockedBox(false)
            let watchdog = DispatchWorkItem {
                if proc.isRunning {
                    timedOutBox.set(true)
                    proc.terminate()
                }
            }

            var ok = false
            var errMsg = ""
            do {
                try proc.run()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90, execute: watchdog)
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                watchdog.cancel()
                if timedOutBox.get() {
                    errMsg = "开关机操作超时（90秒），请在 GCP 控制台确认状态"
                } else {
                    ok = (proc.terminationStatus == 0)
                    if !ok {
                        errMsg = String(data: errData, encoding: .utf8) ?? "操作失败"
                    }
                }
            } catch {
                watchdog.cancel()
                errMsg = error.localizedDescription
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.isMutatingVM = false
                self.actionNotice = ok ? (currentlyRunning ? "已关机，正在刷新状态" : "已开机，正在刷新状态") : "操作失败：\(errMsg)"
                self.refresh(manual: true)
            }
        }
    }

    func cleanupTunnel() {
        if let proc = tunnelProcess, proc.isRunning {
            proc.terminate()
        }
        tunnelProcess = nil
    }

    private func notifyThresholdsIfNeeded(_ s: VPSStatus) {
        if s.tripped == 1 {
            let key = "GCPVPSMonitor.notifiedTrip.\(s.month_utc)"
            if !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
                Self.sendSystemNotification(
                    title: "GCP VPS 已切断代理",
                    body: String(format: "本月已达 %.0f GiB，已自动停用代理防止超额，下月 UTC 1 号自动恢复。", s.limit_gib),
                    sound: "Basso"
                )
            }
        } else if s.warned == 1 || (s.warn_gib > 0 && s.used_gib >= s.warn_gib) {
            let key = "GCPVPSMonitor.notifiedWarn.\(s.month_utc)"
            if !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
                let rem = max(0.0, s.limit_gib - s.used_gib)
                Self.sendSystemNotification(
                    title: "GCP VPS 流量预警",
                    body: String(format: "本月已用 %.2f GiB（%.0f GiB 预警线），剩余约 %.2f GiB 后将自动断代理。", s.used_gib, s.warn_gib, rem),
                    sound: "Glass"
                )
            }
        }
    }

    nonisolated private static func sendSystemNotification(title: String, body: String, sound: String) {
        DispatchQueue.global(qos: .utility).async {
            let escTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
            let escBody = body.replacingOccurrences(of: "\"", with: "\\\"")
            let script = "display notification \"\(escBody)\" with title \"\(escTitle)\" sound name \"\(sound)\""
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
        }
    }

    private func readCredentials() -> [String: String] {
        guard let content = try? String(contentsOfFile: AppPaths.credentialsFile, encoding: .utf8) else {
            return [:]
        }
        var dict: [String: String] = [:]
        for line in content.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if let idx = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<idx])
                let v = String(trimmed[trimmed.index(after: idx)...])
                dict[k] = v
            }
        }
        return dict
    }

    nonisolated private static func isLocalPortOpen(port: UInt16) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }
}

// MARK: - SwiftUI Views

struct MonitorDashboardView: View {
    @ObservedObject var store: MonitorStore

    var body: some View {
        VStack(spacing: 11) {
            headerView

            if let feedback = store.refreshFeedback {
                refreshFeedbackBar(text: feedback, isRefreshing: store.isRefreshing)
            }

            if let s = store.status {
                if !s.alerts.isEmpty {
                    alertBanner(alerts: s.alerts)
                }
                trafficCard(s)
                billingCard(s)
                guardrailGrid(s)
                actionsCard(s)
                footerView(s)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取谷歌云与服务器实时数据...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .padding(14)
        .frame(width: 376)
        .background(Color(NSColor.windowBackgroundColor).opacity(store.isPinned ? 0.96 : 1.0))
    }

    private var headerView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("GCP 免费 VPS 监控")
                    .font(.system(size: 14, weight: .semibold))
                Text(store.status?.external_ip ?? "等待初始化")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let s = store.status {
                statusCapsule(ok: s.health_ok, vmRunning: s.vm_status == "RUNNING")
            }

            Button {
                store.togglePin()
            } label: {
                Image(systemName: store.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .foregroundStyle(store.isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help(store.isPinned ? "取消桌面悬浮固定" : "钉在桌面做悬浮小组件")

            Button {
                store.refresh(manual: true)
            } label: {
                Group {
                    if store.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .frame(width: 26, height: 26)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(store.isRefreshing)
            .help("立即刷新实时状态")
        }
    }

    private func refreshFeedbackBar(text: String, isRefreshing: Bool) -> some View {
        let isWarn = text.contains("超时") || text.contains("失败") || text.contains("错误") || text.contains("无法")
        let tint: Color = isRefreshing ? Color.accentColor : (isWarn ? Color.orange : Color.green)
        return HStack(spacing: 6) {
            if isRefreshing {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: isWarn ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isRefreshing ? Color.secondary : tint)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func statusCapsule(ok: Bool, vmRunning: Bool) -> some View {
        let label = ok ? "运行中 · 红线正常" : (vmRunning ? "需要留意" : "未运行")
        let color: Color = ok ? .green : .red
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.13), in: Capsule())
        .foregroundStyle(color)
    }

    private func alertBanner(alerts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(alerts, id: \.self) { item in
                HStack(alignment: .top, spacing: 5) {
                    Text("⚠️").font(.system(size: 11))
                    Text(item).font(.system(size: 11, weight: .medium))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.red.opacity(0.35), lineWidth: 1))
    }

    private func trafficCard(_ s: VPSStatus) -> some View {
        let ratio = s.limit_gib > 0 ? min(1.0, max(0.0, s.used_gib / s.limit_gib)) : 0.0
        let isWarn = (s.warned == 1 || (s.warn_gib > 0 && s.used_gib >= s.warn_gib))
        let barColor: Color = (s.tripped == 1 || ratio >= 1.0) ? .red : (isWarn ? .orange : .green)

        return cardBox {
            HStack(alignment: .firstTextBaseline) {
                Text("本月出站流量油表")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(s.month_utc)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(String(format: "%.2f", s.used_gib))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(String(format: "/ %.0f GiB 断代理线", s.limit_gib))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.1f%%", ratio * 100))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(barColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.16))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 8)

            HStack {
                Text(String(format: "%.0fG 预警 · %.0fG 断代理 · 距 UTC 1 号清零还剩 %.0f 天", s.warn_gib, s.limit_gib, s.days_until_utc_reset))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack(spacing: 8) {
                miniPill(s.tripped == 1 ? "代理已熔断" : "3X-UI", active: s.xui_active)
                miniPill("双层守护", active: s.guard_active)
                miniPill("IAP 通道", active: s.ssh_ok)
            }
        }
    }

    private func miniPill(_ title: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(active ? Color.green : Color.orange).frame(width: 6, height: 6)
            Text(title).font(.system(size: 10, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.secondary.opacity(0.1), in: Capsule())
    }

    private func billingCard(_ s: VPSStatus) -> some View {
        cardBox {
            HStack {
                Text("本月账单精算 & 免费红线")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("SKU 分项")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            let computeFree = s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD"
            let diskFree = s.free_region_ok && s.disk_type == "pd-standard" && s.disk_size_gb <= 30

            VStack(spacing: 5) {
                billRow(
                    "算力 (\(s.machine_type) · \(s.region))",
                    computeFree ? "$0.00（永久免费）" : "按小时计费（\(s.provisioning_model)）",
                    good: computeFree
                )
                billRow(
                    "硬盘 (\(s.disk_size_gb)GB \(s.disk_type))",
                    diskFree ? "$0.00（永久免费）" : "注意超额或非免费区",
                    good: diskFree
                )
                billRow("Standard 流量 (200G 内)", String(format: "$%.2f", s.overage_usd), good: s.overage_usd == 0)
                billRow(
                    "公网 IP ($0.005/时)",
                    String(format: "已计 $%.2f · 满月 $%.2f", s.est_ip_usd_so_far, s.est_ip_usd_full_month),
                    good: true
                )
            }

            Divider().padding(.vertical, 2)

            HStack {
                Text(computeFree && diskFree ? "抵扣前 IP+流量估算" : "仅 IP+流量估算（不含付费算力/盘）")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(String(format: "约 $%.2f/月", s.est_total_gross_usd))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle((computeFree && diskFree && s.est_total_gross_usd <= 10.0) ? Color.green : Color.orange)
            }

            Text("账期模式：\(s.credit_note)")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func billRow(_ title: String, _ value: String, good: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(good ? Color.secondary : Color.orange)
        }
    }

    private func guardrailGrid(_ s: VPSStatus) -> some View {
        cardBox {
            Text("防反撸 4 项红线体检")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 7) {
                tile(
                    "机房规格",
                    "\(s.zone) · \(s.machine_type) (\(s.provisioning_model))",
                    ok: s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD"
                )
                tile("网络层级", s.network_tier, ok: s.network_tier == "STANDARD" || (s.vm_status != "RUNNING" && s.network_tier == "NONE"))
                tile("静态 IP", "\(s.static_ip_count) 在用 / \(s.unused_static_ip_count) 闲置", ok: s.unused_static_ip_count == 0)
                tile("磁盘快照", "\(s.disk_size_gb)G \(s.disk_type) / \(s.snapshot_count) 快照", ok: s.disk_type == "pd-standard" && s.disk_size_gb <= 30 && s.snapshot_count == 0)
            }

            Text("内存 \(s.mem_used_mb)/\(s.mem_total_mb) MB · Swap \(s.swap_used_mb)/\(s.swap_total_mb) MB")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private func tile(_ title: String, _ value: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(ok ? "✓" : "!")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ok ? Color.green : Color.red)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func actionsCard(_ s: VPSStatus) -> some View {
        let billingReportsURL = s.billing_account.isEmpty
            ? "https://console.cloud.google.com/billing"
            : "https://console.cloud.google.com/billing/\(s.billing_account)/reports"
        let billingCreditsURL = s.billing_account.isEmpty
            ? "https://console.cloud.google.com/billing"
            : "https://console.cloud.google.com/billing/\(s.billing_account)/credits/all"

        return VStack(spacing: 7) {
            if let notice = store.actionNotice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 7) {
                actionButton("📊 官方账单") {
                    store.openURL(billingReportsURL)
                }
                actionButton("🎁 赠金明细") {
                    store.openURL(billingCreditsURL)
                }
                actionButton("🎟 权益页") {
                    store.openURL("https://developers.google.com/program/my-benefits")
                }
            }

            HStack(spacing: 7) {
                Button {
                    store.openPanelViaTunnel()
                } label: {
                    Text(store.isOpeningPanel ? "正在建立隧道..." : "🛠 打开 3X-UI 后台")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .disabled(store.isOpeningPanel)

                Button {
                    store.confirmAndToggleVM()
                } label: {
                    let isRunning = s.vm_status == "RUNNING"
                    Text(store.isMutatingVM ? "执行中..." : (isRunning ? "🛑 应急关机" : "▶️ 启动服务器"))
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background((isRunning ? Color.red : Color.green).opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(isRunning ? Color.red : Color.green)
                }
                .buttonStyle(.plain)
                .disabled(store.isMutatingVM)
            }
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func footerView(_ s: VPSStatus) -> some View {
        HStack {
            Text("更新：\(s.updated_at)（15分自动刷新）")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Button("退出监控") {
                store.cleanupTunnel()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }

    private func cardBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
    }
}

// MARK: - AppKit Shell (Menu Bar Popover + Pinnable Floating Desktop Panel)

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var floatingPanel: NSPanel?
    private let store = MonitorStore()

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.title = "☁️ ..."
            btn.target = self
            btn.action = #selector(toggleUI)
        }

        let pop = NSPopover()
        pop.behavior = .transient
        let popHC = NSHostingController(rootView: MonitorDashboardView(store: store))
        popHC.sizingOptions = .preferredContentSize
        pop.contentViewController = popHC
        self.popover = pop

        store.onStatusChange = { [weak self] in
            self?.updateStatusItemTitle()
        }
        store.onPinToggle = { [weak self] pinned in
            self?.handlePinChange(pinned: pinned)
        }

        updateStatusItemTitle()
        if store.isPinned {
            showFloatingPanel()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.cleanupTunnel()
    }

    private func updateStatusItemTitle() {
        guard let btn = statusItem?.button else { return }
        guard let s = store.status else {
            btn.title = "☁️ --/200G"
            return
        }
        if s.tripped == 1 {
            btn.title = "🛑 已断代理"
            return
        }
        let isWarn = !s.health_ok || s.warned == 1 || (s.warn_gib > 0 && s.used_gib >= s.warn_gib)
        let icon = isWarn ? "⚠️" : "☁️"
        btn.title = String(format: "%@ %.2f/%.0fG", icon, s.used_gib, s.limit_gib)
    }

    @objc private func toggleUI() {
        if store.isPinned {
            if let panel = floatingPanel, panel.isVisible {
                panel.orderOut(nil)
            } else {
                showFloatingPanel()
            }
            return
        }
        guard let btn = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func handlePinChange(pinned: Bool) {
        if pinned {
            if popover.isShown { popover.performClose(nil) }
            showFloatingPanel()
        } else {
            floatingPanel?.orderOut(nil)
        }
    }

    private func showFloatingPanel() {
        if floatingPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 376, height: 610),
                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.delegate = self
            let panelHC = NSHostingController(rootView: MonitorDashboardView(store: store))
            panelHC.sizingOptions = .preferredContentSize
            panel.contentViewController = panelHC

            if let saved = UserDefaults.standard.string(forKey: "GCPVPSMonitor.panelOrigin") {
                let pt = NSPointFromString(saved)
                let probe = NSRect(origin: pt, size: NSSize(width: 120, height: 120))
                if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(probe) }) {
                    panel.setFrameOrigin(pt)
                } else if let screen = NSScreen.main?.visibleFrame {
                    panel.setFrameOrigin(NSPoint(x: screen.maxX - 396, y: screen.maxY - 630))
                }
            } else if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: screen.maxX - 396, y: screen.maxY - 630))
            }
            self.floatingPanel = panel
        }
        floatingPanel?.makeKeyAndOrderFront(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel = floatingPanel else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "GCPVPSMonitor.panelOrigin")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        store.isPinned = false
        UserDefaults.standard.set(false, forKey: "GCPVPSMonitor.isPinned")
        sender.orderOut(nil)
        return false
    }
}
