import Cocoa
import CryptoKit
import SwiftUI

// MARK: - Data Model

struct CacheScope: Codable, Equatable {
    let project_id: String
    let zone: String
    let instance_name: String

    var isEmpty: Bool {
        project_id.isEmpty && zone.isEmpty && instance_name.isEmpty
    }
}

struct BillingSKUItem: Codable, Identifiable {
    var id: String { "\(sku_id ?? "")-\(description ?? "")-\(service ?? "")" }
    let project_id: String?
    let service: String?
    let sku_id: String?
    let description: String?
    let tag: String?
    let usage_amount: Double?
    let usage_unit: String?
    let usage_pricing_amount: Double?
    let pricing_unit: String?
    let gross_cost: Double?
    let free_tier_credit: Double?
    let promotion_credit: Double?
    let other_credit: Double?
    let net_cost: Double?
    let currency: String?
}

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
    let disk_size_gb: Int?
    let snapshot_count: Int
    let addr_snap_ok: Bool?
    let addr_ok: Bool?
    let snap_ok: Bool?
    let disks_ok: Bool?
    let ssh_ok: Bool
    let state_ok: Bool?
    let xui_active: Bool?
    let guard_active: Bool?
    let month_utc: String
    let used_bytes: Int64?
    let used_gib: Double?
    let warn_bytes: Int64
    let warn_gib: Double
    let limit_bytes: Int64
    let limit_gib: Double
    let free_pool_gib: Double?
    let days_until_utc_reset: Double
    let mem_used_mb: Int?
    let mem_total_mb: Int?
    let swap_used_mb: Int?
    let swap_total_mb: Int?
    let warned: Int?
    let tripped: Int?
    let restore_pending: Int?
    let overage_gib: Double?
    let overage_usd: Double?
    let est_ip_usd_so_far: Double?
    let est_ip_usd_full_month: Double?
    let est_unused_ip_usd_so_far: Double?
    let est_unused_ip_usd_full_month: Double?
    let est_total_gross_usd: Double?
    let billing_source: String?
    let billing_status: String?
    let billing_error: String?
    let billing_table: String?
    let billing_synced_at: String?
    let billing_currency: String?
    let billing_gross_cost: Double?
    let billing_free_tier_credit: Double?
    let billing_promotion_credit: Double?
    let billing_other_credit: Double?
    let billing_net_cost: Double?
    let billing_ipv4_billed: Bool?
    let billing_max_usage_end_time: String?
    let billing_max_export_time: String?
    let billing_sku_items: [BillingSKUItem]?
    let calibration_mode: String?
    let calibration_max_exempt_ratio: Double?
    let calibration_active: Bool?
    let calibration_status: String?
    let calibration_cutoff_date: String?
    let calibration_capped: Bool?
    let calibration_writeback_ok: Bool?
    let raw_nic_used_gib: Double?
    let calibrated_pool_used_bytes: Int64?
    let calibrated_pool_used_gib: Double?
    let exempt_hit_bytes: Int64?
    let exempt_hit_gib: Double?
    let shared_extra_bytes: Int64?
    let shared_extra_gib: Double?
    let bq_standard_egress_gib: Double?
    let other_paid_egress_gib: Double?
    let credit_note: String
    let cache_scope: CacheScope?
    let status: String?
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
    static let configFile: String = {
        let raw = ProcessInfo.processInfo.environment["GCP_VPS_CONFIG"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selected = raw.isEmpty ? "\(repoRoot)/config.env" : raw
        return (selected as NSString).expandingTildeInPath
    }()
    private static func canonicalPath(_ raw: String) -> String {
        let expanded = (raw as NSString).expandingTildeInPath
        var ancestor = URL(fileURLWithPath: expanded).standardizedFileURL
        var remaining: [String] = []
        while ancestor.path != "/" && !FileManager.default.fileExists(atPath: ancestor.path) {
            remaining.insert(ancestor.lastPathComponent, at: 0)
            ancestor.deleteLastPathComponent()
        }
        var resolved = ancestor.resolvingSymlinksInPath()
        for component in remaining {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }
    private static let canonicalConfigPath = canonicalPath(configFile)
    private static let canonicalDefaultConfigPath = canonicalPath("\(repoRoot)/config.env")
    private static let profileName: String = {
        if canonicalConfigPath == canonicalDefaultConfigPath { return "" }
        var name = URL(fileURLWithPath: canonicalConfigPath).lastPathComponent
        if name.hasSuffix(".env") { name.removeLast(4) }
        let mapped = name.unicodeScalars.map { scalar -> String in
            let v = scalar.value
            let allowed = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 46 || v == 95 || v == 45
            return allowed ? String(scalar) : "_"
        }.joined()
        let stem = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let digest = SHA256.hash(data: Data(canonicalConfigPath.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(10)
        return "\((stem.isEmpty ? "config" : stem))-\(digest)"
    }()
    static let localDir: String = {
        profileName.isEmpty ? "\(repoRoot)/local" : "\(repoRoot)/local/\(profileName)"
    }()
    static let cacheDir: String = {
        profileName.isEmpty ? "\(repoRoot)/mac-widget/cache" : "\(localDir)/cache"
    }()
    static let cacheFile = "\(cacheDir)/latest_status.json"
    static let sshConfig = "\(localDir)/ssh_config"
    static let credentialsFile = "\(localDir)/credentials.txt"
    private static func cleanConfigValue(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = value.first, first == "\"" || first == "'" {
            let rest = value.dropFirst()
            if let end = rest.firstIndex(of: first) {
                return String(rest[..<end])
            }
            return String(rest)
        }
        // Unquoted values drop an inline comment introduced by whitespace + '#'.
        if let range = value.range(of: #"\s+#.*$"#, options: .regularExpression) {
            value = String(value[..<range.lowerBound])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func readKVFile(_ path: String) -> [String: String] {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = cleanConfigValue(String(line[line.index(after: separator)...]))
            if !key.isEmpty { result[key] = value }
        }
        return result
    }
    private static func setting(_ key: String, default defaultValue: String = "") -> String {
        if let value = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        let config = readKVFile(configFile)
        if let value = config[key], !value.isEmpty {
            return value
        }
        return readKVFile(credentialsFile)[key] ?? defaultValue
    }
    static let cacheScope = CacheScope(
        project_id: setting("GCP_PROJECT_ID"),
        zone: setting("GCP_ZONE", default: "us-west1-b"),
        instance_name: setting("VM_NAME")
    )
    static let sshHostAlias = "gcp-free-vps"
    static let pythonBin = "/usr/bin/python3"
    static let sshBin = "/usr/bin/ssh"

    // The widget is launched by launchd, so it never sees the user's shell
    // proxy exports. Read PROXY_URL from config.env (same precedence as
    // scripts/common.sh) and inject it into every gcloud/ssh child process.
    struct InvalidProxyURLError: LocalizedError {
        let errorDescription: String? = "PROXY_URL 配置无效（需为 http(s):// 或 socks5(h):// 且不含空格或引号），请检查 config.env"
    }

    static func validatedProxyEnvironment() throws -> [String: String] {
        let fileValue = readKVFile(configFile)["PROXY_URL"] ?? ""
        let environment = ProcessInfo.processInfo.environment
        let primaryEnv = environment["PROXY_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackEnv = environment["GCP_VPS_PROXY_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let envValue = primaryEnv.isEmpty ? fallbackEnv : primaryEnv
        let selected = (fileValue.isEmpty ? envValue : fileValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else { return [:] }
        guard selected.range(of: #"^(https?|socks5h?)://[^\s\"'\\]+$"#, options: .regularExpression) != nil
        else { throw InvalidProxyURLError() }
        var env: [String: String] = [:]
        for key in ["HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"] {
            env[key] = selected
        }
        return env
    }

    static var proxyEnvironment: [String: String] {
        (try? validatedProxyEnvironment()) ?? [:]
    }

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

private final class BoundedDataTail: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        if data.count > limit {
            data = data.suffix(limit)
        }
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private final class ManagedChildProcess: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var exitStatus: Int32?
    private var reaped = false

    private init(pid: pid_t) {
        self.pid = pid
    }

    static func launch(
        executable: String,
        arguments: [String],
        environment: [String: String],
        stdout: Pipe?,
        stderr: Pipe?
    ) throws -> ManagedChildProcess {
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attr)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attr)
        }

        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)

        if let stdout {
            let fd = stdout.fileHandleForWriting.fileDescriptor
            posix_spawn_file_actions_adddup2(&actions, fd, STDOUT_FILENO)
            if fd != STDOUT_FILENO { posix_spawn_file_actions_addclose(&actions, fd) }
        } else {
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        }
        if let stderr {
            let fd = stderr.fileHandleForWriting.fileDescriptor
            posix_spawn_file_actions_adddup2(&actions, fd, STDERR_FILENO)
            if fd != STDERR_FILENO { posix_spawn_file_actions_addclose(&actions, fd) }
        } else {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }

        let argvStrings = [executable] + arguments
        var argv = argvStrings.map { strdup($0) }
        argv.append(nil)
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var envp = envStrings.map { strdup($0) }
        envp.append(nil)
        defer {
            for pointer in argv where pointer != nil { free(pointer) }
            for pointer in envp where pointer != nil { free(pointer) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
        if rc != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(rc))])
        }
        try? stdout?.fileHandleForWriting.close()
        try? stderr?.fileHandleForWriting.close()
        return ManagedChildProcess(pid: pid)
    }

    private func decodeStatus(_ raw: Int32) -> Int32 {
        let signal = raw & 0x7f
        if signal == 0 { return (raw >> 8) & 0xff }
        return 128 + signal
    }

    private func pollExitLocked() {
        guard !reaped else { return }
        var raw: Int32 = 0
        let result = waitpid(pid, &raw, WNOHANG)
        if result == pid {
            reaped = true
            exitStatus = decodeStatus(raw)
        } else if result < 0 && errno == ECHILD {
            reaped = true
            exitStatus = exitStatus ?? -1
        }
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        pollExitLocked()
        return !reaped
    }

    var terminationStatus: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus ?? -1
    }

    func waitUntilExit() {
        lock.lock()
        if reaped {
            lock.unlock()
            return
        }
        lock.unlock()

        var raw: Int32 = 0
        var result: pid_t
        repeat {
            result = waitpid(pid, &raw, 0)
        } while result < 0 && errno == EINTR
        let waitError = errno

        lock.lock()
        if result == pid {
            reaped = true
            exitStatus = decodeStatus(raw)
        } else if result < 0 && waitError == ECHILD {
            reaped = true
            exitStatus = exitStatus ?? -1
        }
        lock.unlock()
    }

    @discardableResult
    func terminateGroupIfRunning(graceSeconds: TimeInterval = 0) -> Bool {
        lock.lock()
        guard !reaped else {
            lock.unlock()
            return false
        }
        let targetPid = pid
        var signaled = false

        if graceSeconds > 0 {
            if kill(-targetPid, SIGTERM) == 0 {
                signaled = true
            }
            lock.unlock()
            let deadline = Date().addingTimeInterval(graceSeconds)
            while true {
                lock.lock()
                pollExitLocked()
                let stopped = reaped
                lock.unlock()
                if stopped || Date() >= deadline { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            lock.lock()
        }

        pollExitLocked()
        if !reaped && kill(-targetPid, SIGKILL) == 0 {
            signaled = true
        }
        lock.unlock()
        return signaled
    }

    func terminateGroup(graceSeconds: TimeInterval = 0) {
        terminateGroupIfRunning(graceSeconds: graceSeconds)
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
    private var wakeObserver: NSObjectProtocol?
    private var tunnelProcess: ManagedChildProcess?
    private var tunnelStderrPipe: Pipe?
    private var tunnelStderrTail: BoundedDataTail?
    private var feedbackSeq: Int = 0
    private var pendingRefresh = false
    private var pendingRefreshManual = false
    private var inFlightNotifications: Set<String> = []
    var onStatusChange: (() -> Void)?
    var onPinToggle: ((Bool) -> Void)?

    init() {
        loadCache()
        startAutoRefresh()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
                    self?.refresh(manual: false)
                }
            }
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func loadCache() {
        let url = URL(fileURLWithPath: AppPaths.cacheFile)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(VPSStatus.self, from: data) else {
            return
        }
        if let scope = decoded.cache_scope, !scope.isEmpty, scope != AppPaths.cacheScope {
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

    func refresh(manual: Bool = false, preserveNotice: Bool = false) {
        if isRefreshing {
            pendingRefresh = true
            pendingRefreshManual = pendingRefreshManual || manual
            return
        }
        isRefreshing = true
        feedbackSeq += 1
        if !preserveNotice {
            actionNotice = nil
        }
        if manual {
            refreshFeedback = "正在拉取最新流量与服务器状态..."
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = AppPaths.childPATH
            AppPaths.proxyEnvironment.forEach { env[$0.key] = $0.value }
            env["GCP_VPS_KIT_ROOT"] = AppPaths.repoRoot
            env["GCP_VPS_CONFIG"] = AppPaths.configFile

            let outPipe = Pipe()
            let errPipe = Pipe()
            let errBox = LockedBox(Data())
            let timedOutBox = LockedBox(false)

            var decoded: VPSStatus?
            var errMsg: String?

            do {
                var collectorArgs = [
                    AppPaths.collectorScript,
                    "--config", AppPaths.configFile,
                    "--local-dir", AppPaths.localDir
                ]
                if manual {
                    collectorArgs.append("--sync-billing")
                }
                let child = try ManagedChildProcess.launch(
                    executable: AppPaths.pythonBin,
                    arguments: collectorArgs,
                    environment: env,
                    stdout: outPipe,
                    stderr: errPipe
                )
                let watchdog = DispatchWorkItem {
                    if child.terminateGroupIfRunning(graceSeconds: 1.5) {
                        timedOutBox.set(true)
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 95, execute: watchdog)

                let readGroup = DispatchGroup()
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
                    readGroup.leave()
                }

                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                readGroup.wait()
                child.waitUntilExit()
                watchdog.cancel()

                if timedOutBox.get() {
                    errMsg = "采集脚本超时（95秒），请检查网络后重试"
                } else if child.terminationStatus == 0, let obj = try? JSONDecoder().decode(VPSStatus.self, from: data) {
                    decoded = obj
                } else {
                    let errStr = String(data: errBox.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    errMsg = errStr.isEmpty ? "采集脚本返回错误 (\(child.terminationStatus))" : errStr
                }
            } catch {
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
                        self.refreshFeedback = decoded.state_ok == true
                            ? "已刷新最新数据（\(hhmmss)）"
                            : "已刷新，但真实流量未知（请查看告警）"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
                            guard let self, self.feedbackSeq == seq else { return }
                            self.refreshFeedback = nil
                        }
                    } else {
                        self.refreshFeedback = decoded.state_ok == true
                            ? nil
                            : "已刷新，但真实流量未知（请查看告警）"
                    }
                } else if let errMsg {
                    self.refreshFeedback = errMsg
                }

                if self.pendingRefresh {
                    let nextManual = self.pendingRefreshManual
                    self.pendingRefresh = false
                    self.pendingRefreshManual = false
                    self.refresh(manual: nextManual, preserveNotice: true)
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
        guard FileManager.default.fileExists(atPath: AppPaths.sshConfig) else {
            actionNotice = "IAP 配置缺失：\(AppPaths.sshConfig)，请先运行 deploy.sh"
            return
        }
        let creds = readCredentials()
        guard let panelURL = creds["PANEL_LOCAL_TUNNEL_URL"],
              let portStr = creds["PANEL_PORT"],
              let port = UInt16(portStr) else {
            actionNotice = "未能从 \(AppPaths.credentialsFile) 读取面板地址，请先运行 deploy.sh"
            return
        }

        let proxyEnv: [String: String]
        do {
            proxyEnv = try AppPaths.validatedProxyEnvironment()
        } catch {
            actionNotice = error.localizedDescription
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

            var env = ProcessInfo.processInfo.environment
            env["PATH"] = AppPaths.childPATH
            proxyEnv.forEach { env[$0.key] = $0.value }
            let errPipe = Pipe()
            let errTail = BoundedDataTail(limit: 8192)
            let child: ManagedChildProcess
            do {
                child = try ManagedChildProcess.launch(
                    executable: AppPaths.sshBin,
                    arguments: [
                        "-F", AppPaths.sshConfig,
                        "-o", "BatchMode=yes",
                        "-o", "ExitOnForwardFailure=yes",
                        "-o", "ConnectTimeout=15",
                        "-o", "ServerAliveInterval=15",
                        "-o", "ServerAliveCountMax=3",
                        "-N",
                        "-L", "127.0.0.1:\(port):127.0.0.1:\(port)",
                        AppPaths.sshHostAlias
                    ],
                    environment: env,
                    stdout: nil,
                    stderr: errPipe
                )
            } catch {
                DispatchQueue.main.async {
                    self?.isOpeningPanel = false
                    self?.actionNotice = "启动 SSH 隧道失败：\(error.localizedDescription)"
                }
                return
            }

            DispatchQueue.main.async {
                self?.cleanupTunnel()
                self?.tunnelProcess = child
                self?.tunnelStderrPipe = errPipe
                self?.tunnelStderrTail = errTail
            }

            var ready = false
            var exitedEarly = false
            for _ in 0..<40 {
                if !child.isRunning {
                    exitedEarly = true
                    break
                }
                if Self.isLocalPortOpen(port: port) {
                    ready = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.5)
            }

            if ready {
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        errTail.append(chunk)
                    }
                }
            } else {
                child.terminateGroup()
            }
            var diagnostic = "IAP 隧道超时（20秒），请检查网络或 SSH 配置"
            if !ready {
                child.waitUntilExit()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                errTail.append(errData)
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if exitedEarly {
                    diagnostic = errText.isEmpty
                        ? "SSH 隧道提前退出（状态码 \(child.terminationStatus)）"
                        : "SSH 隧道提前退出（状态码 \(child.terminationStatus)）：\(errText)"
                } else if !errText.isEmpty {
                    diagnostic += "：\(errText)"
                }
                NSLog("openPanelViaTunnel: %@", diagnostic)
            }

            DispatchQueue.main.async {
                self?.isOpeningPanel = false
                if ready {
                    self?.actionNotice = nil
                    self?.openURL(panelURL)
                } else {
                    self?.cleanupTunnel()
                    self?.actionNotice = diagnostic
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
        guard ["RUNNING", "TERMINATED", "STOPPED"].contains(s.vm_status) else {
            actionNotice = "虚拟机状态未知（\(s.vm_status)），为避免误操作已禁用开关机"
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

        let proxyEnv: [String: String]
        do {
            proxyEnv = try AppPaths.validatedProxyEnvironment()
        } catch {
            actionNotice = error.localizedDescription
            return
        }

        isMutatingVM = true
        actionNotice = currentlyRunning ? "正在关机止损中..." : "正在启动服务器中..."
        let subcmd = currentlyRunning ? "stop" : "start"
        let instanceName = s.instance_name
        let zone = s.zone
        let projectId = s.project_id

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = AppPaths.childPATH
            proxyEnv.forEach { env[$0.key] = $0.value }
            let errPipe = Pipe()
            let timedOutBox = LockedBox(false)

            var ok = false
            var errMsg = ""
            do {
                let child = try ManagedChildProcess.launch(
                    executable: AppPaths.gcloudBin,
                    arguments: [
                        "compute", "instances", subcmd,
                        instanceName,
                        "--zone=\(zone)",
                        "--project=\(projectId)",
                        "--quiet"
                    ],
                    environment: env,
                    stdout: nil,
                    stderr: errPipe
                )
                let watchdog = DispatchWorkItem {
                    if child.terminateGroupIfRunning(graceSeconds: 1.5) {
                        timedOutBox.set(true)
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90, execute: watchdog)
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                watchdog.cancel()
                if timedOutBox.get() {
                    errMsg = "开关机操作超时（90秒），请在 GCP 控制台确认状态"
                } else {
                    ok = (child.terminationStatus == 0)
                    if !ok {
                        errMsg = String(data: errData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "操作失败"
                    }
                }
            } catch {
                errMsg = error.localizedDescription
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.isMutatingVM = false
                self.actionNotice = ok ? (currentlyRunning ? "已关机，正在刷新状态" : "已开机，正在刷新状态") : "操作失败：\(errMsg)"
                self.refresh(manual: true, preserveNotice: true)
            }
        }
    }

    func cleanupTunnel() {
        tunnelStderrPipe?.fileHandleForReading.readabilityHandler = nil
        if let proc = tunnelProcess {
            proc.terminateGroup()
            proc.waitUntilExit()
            if let pipe = tunnelStderrPipe {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                tunnelStderrTail?.append(data)
                let diagnosticData = tunnelStderrTail?.get() ?? data
                let diagnostic = String(data: diagnosticData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !diagnostic.isEmpty {
                    NSLog("SSH tunnel diagnostics: %@", diagnostic)
                }
            }
        }
        tunnelProcess = nil
        tunnelStderrPipe = nil
        tunnelStderrTail = nil
    }

    private func notifyThresholdsIfNeeded(_ s: VPSStatus) {
        if s.tripped == 1 && s.xui_active == true {
            notifyOnce("trip-mismatch", status: s, title: "GCP VPS 熔断失配",
                       body: "已达熔断线但 X-UI 仍在运行，请确认是否已人工解锁或立即排查。", sound: "Basso")
        } else if s.tripped == 1 && s.xui_active == false {
            notifyOnce("trip", status: s, title: "GCP VPS 已切断代理",
                       body: String(format: "本月已达 %.0f GiB，代理已停用，下个计费月（太平洋时间 1 号）自动恢复。", s.limit_gib), sound: "Basso")
        } else if s.tripped == 1 {
            notifyOnce("trip-unknown", status: s, title: "GCP VPS 熔断状态待确认",
                       body: String(format: "本月已达 %.0f GiB，但无法确认 X-UI 是否已停止。", s.limit_gib), sound: "Basso")
        }
        if s.restore_pending == 1 {
            notifyOnce("restore-pending", status: s, title: "GCP VPS 恢复待重试",
                       body: "跨月自动恢复待重试，请检查服务器熔断守护状态。", sound: "Basso")
        }
        if let used = s.used_gib, s.warned == 1 || (s.warn_gib > 0 && used >= s.warn_gib) {
            let remaining = max(0.0, s.limit_gib - used)
            notifyOnce("warn", status: s, title: "GCP VPS 流量预警",
                       body: String(format: "本月已用 %.1f GiB，剩余约 %.1f GiB 后将自动断代理。", used, remaining), sound: "Glass")
        }
        if s.network_tier == "PREMIUM" {
            notifyOnce("premium", status: s, title: "GCP VPS 高价流量警告",
                       body: "PREMIUM 层从第 1 字节计费，无 200 GiB 免费池（按约 $0.23/GiB 估算）。", sound: "Basso")
        }
        let diskTypes = s.disk_type.split(separator: ",")
        if s.disks_ok == true,
           let diskGB = s.disk_size_gb,
           diskGB > 30 || diskTypes.contains(where: { $0 != "pd-standard" }) {
            notifyOnce("disk", status: s, title: "GCP VPS 磁盘红线",
                       body: "全部磁盘须为 pd-standard 且总容量不超过 30 GB。", sound: "Basso")
        }
        if s.vm_status != "UNKNOWN" && !s.free_region_ok {
            notifyOnce("region", status: s, title: "GCP VPS 非免费区域",
                       body: "当前区域 \(s.region) 不在 Always Free 美国免费区。", sound: "Basso")
        }
        if s.vm_status == "RUNNING" && s.state_ok == true && s.tripped == 0 && s.xui_active == false {
            notifyOnce("xui-down", status: s, title: "GCP VPS 3X-UI 未运行",
                       body: "虚拟机运行中，但 3X-UI 未处于 active。", sound: "Basso")
        }
        if s.vm_status == "RUNNING" && s.state_ok == true && s.guard_active == false {
            notifyOnce("guard-down", status: s, title: "GCP VPS 熔断守护未运行",
                       body: "虚拟机运行中，但熔断守护服务未处于 active。", sound: "Basso")
        }
    }

    private func notifyOnce(_ type: String, status: VPSStatus, title: String, body: String, sound: String) {
        let key = "GCPVPSMonitor.notified.\(status.project_id).\(status.instance_name).\(status.month_utc).\(type)"
        guard !UserDefaults.standard.bool(forKey: key), !inFlightNotifications.contains(key) else { return }
        inFlightNotifications.insert(key)
        Self.sendSystemNotification(title: title, body: body, sound: sound) { [weak self] succeeded, diagnostic in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlightNotifications.remove(key)
                if succeeded {
                    UserDefaults.standard.set(true, forKey: key)
                } else {
                    NSLog("notification was not deduplicated because delivery failed: %@", diagnostic)
                }
            }
        }
    }

    nonisolated private static func escapeAppleScriptString(_ value: String) -> String {
        var cleaned = ""
        for scalar in value.unicodeScalars where scalar.value >= 32 && scalar.value != 127 {
            cleaned.unicodeScalars.append(scalar)
        }
        return cleaned
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    nonisolated private static func sendSystemNotification(
        title: String,
        body: String,
        sound: String,
        completion: @escaping (Bool, String) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            let escTitle = escapeAppleScriptString(title)
            let escBody = escapeAppleScriptString(body)
            let escSound = escapeAppleScriptString(sound)
            let script = "display notification \"\(escBody)\" with title \"\(escTitle)\" sound name \"\(escSound)\""
            let errPipe = Pipe()
            do {
                let child = try ManagedChildProcess.launch(
                    executable: "/usr/bin/osascript",
                    arguments: ["-e", script],
                    environment: ProcessInfo.processInfo.environment,
                    stdout: nil,
                    stderr: errPipe
                )
                let watchdog = DispatchWorkItem {
                    child.terminateGroupIfRunning(graceSeconds: 1.0)
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: watchdog)
                let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                watchdog.cancel()
                let diagnostic = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let succeeded = child.terminationStatus == 0
                if !succeeded {
                    NSLog("osascript 退出码 %d：%@", child.terminationStatus, diagnostic)
                }
                completion(succeeded, diagnostic)
            } catch {
                let diagnostic = "osascript 启动失败：\(error.localizedDescription)"
                NSLog("%@", diagnostic)
                completion(false, diagnostic)
            }
        }
    }

    private func readCredentials() -> [String: String] {
        AppPaths.readKVFile(AppPaths.credentialsFile)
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
    @State private var showErrorDetails: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Pinned header stays visible regardless of error/alert height.
            VStack(spacing: 8) {
                headerView
                if let feedback = store.refreshFeedback {
                    refreshFeedbackBar(text: feedback, isRefreshing: store.isRefreshing)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 11) {
                    if let s = store.status {
                        if !s.alerts.isEmpty {
                            alertBanner(alerts: s.alerts)
                        }
                        if !s.errors.isEmpty {
                            errorBanner(errors: s.errors)
                        }
                        trafficCard(s)
                        billingCard(s)
                        guardrailGrid(s)
                        actionsCard(s)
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
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let s = store.status {
                Divider()
                footerView(s)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 380)
        .frame(maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor).opacity(store.isPinned ? 0.96 : 1.0))
    }

    private var headerView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("GCP 免费 VPS 监控")
                    .font(.system(size: 14, weight: .semibold))
                Text(store.status.map {
                    if $0.vm_status == "UNKNOWN" { return "状态未知" }
                    return $0.external_ip.isEmpty ? "无公网 IP" : $0.external_ip
                } ?? "等待初始化")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let s = store.status {
                statusCapsule(s)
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

    private func statusCapsule(_ s: VPSStatus) -> some View {
        let mismatch = s.tripped == 1 && s.xui_active == true
        let tripUnknown = s.tripped == 1 && s.xui_active == nil
        let stopped = ["TERMINATED", "STOPPED", "STOPPING", "SUSPENDED"].contains(s.vm_status)
        let critical = s.tripped == 1 || stopped
        let unknown = s.status == "unknown" || s.vm_status == "UNKNOWN" || s.used_gib == nil
        let label: String
        if mismatch {
            label = "熔断失配"
        } else if tripUnknown {
            label = "熔断待确认"
        } else if s.tripped == 1 {
            label = "已熔断"
        } else if stopped {
            label = "已停机"
        } else if unknown {
            label = "状态未知"
        } else if s.health_ok {
            label = "运行中 · 红线正常"
        } else {
            label = "需要留意"
        }
        let color: Color = s.health_ok ? .green : (critical ? .red : .orange)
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

    private func summarizeError(_ raw: String) -> String {
        if raw.contains("NameResolutionError") || raw.contains("Failed to resolve") || raw.contains("Temporary failure in name resolution") {
            return "网络或 DNS 暂不可达，联网恢复后点击右上角 ↻ 刷新"
        }
        if raw.contains("There was a problem refreshing your current auth tokens") || raw.contains("Reauthentication") || raw.contains("gcloud auth login") {
            return "Google Cloud 凭据刷新失败（可能是断网或登录过期），恢复网络后点 ↻ 重试"
        }
        if raw.localizedCaseInsensitiveContains("timed out") {
            return "采集超时，请检查网络或代理后点击 ↻ 重试"
        }
        let firstLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? raw
        return firstLine.count > 90 ? String(firstLine.prefix(90)) + "…" : firstLine
    }

    private func errorBanner(errors: [String]) -> some View {
        var uniqueSummaries: [String] = []
        for raw in errors {
            let summary = summarizeError(raw)
            if !uniqueSummaries.contains(summary) {
                uniqueSummaries.append(summary)
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(uniqueSummaries, id: \.self) { item in
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "xmark.octagon.fill").font(.system(size: 11))
                    Text(item)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                }
            }

            Button {
                showErrorDetails.toggle()
            } label: {
                Text(showErrorDetails ? "收起详情" : "展开原始报错（\(errors.count) 条）")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.orange)
            }
            .buttonStyle(.plain)

            if showErrorDetails {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(errors.enumerated()), id: \.offset) { _, raw in
                        Text(raw)
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .padding(.leading, 8)
                .padding(.top, 2)
            }
        }
        .foregroundStyle(Color.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private func trafficCard(_ s: VPSStatus) -> some View {
        let calActive = s.calibration_active == true
        let displayUsed = calActive ? (s.calibrated_pool_used_gib ?? s.used_gib) : s.used_gib
        let rawUsed = s.raw_nic_used_gib ?? s.used_gib
        let ratio = displayUsed.map { s.limit_gib > 0 ? min(1.0, max(0.0, $0 / s.limit_gib)) : 0.0 } ?? 0.0
        let isWarn = s.warned == 1 || (displayUsed.map { s.warn_gib > 0 && $0 >= s.warn_gib } ?? false)
        let tripConfirmed = s.tripped == 1 && s.xui_active != nil
        let barColor: Color = displayUsed == nil ? .gray : (tripConfirmed || ratio >= 1.0 ? .red : (s.tripped == 1 || isWarn ? .orange : .green))

        return cardBox {
            HStack(alignment: .firstTextBaseline) {
                Text(calActive ? "本月占 200G 免费池（已校准）" : "本月出站流量油表")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(s.month_utc)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(displayUsed.map { String(format: "%.1f", $0) } ?? "--")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(String(format: "/ %.0f GiB 断代理线", s.limit_gib))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(displayUsed == nil ? "--" : String(format: "%.1f%%", ratio * 100))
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
                        .frame(width: displayUsed == nil ? 0 : max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 8)

            if calActive {
                let exemptVal = s.exempt_hit_gib ?? 0.0
                let rawVal = rawUsed ?? 0.0
                let cutoff = s.calibration_cutoff_date ?? ""
                let capNote = s.calibration_capped == true ? "（已达放宽安全帽）" : ""
                Text(String(format: "免占池命中 %.1f GiB（不占上限）%@ · 网卡总出站 %.1f GiB · 校准基线 %@", exemptVal, capNote, rawVal, cutoff))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                if let shared = s.shared_extra_gib, shared > 0 {
                    Text(String(format: "跨机共享池额外消耗 %.2f GiB（已反向收紧额度）", shared))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                }
                if let otherPaid = s.other_paid_egress_gib, otherPaid > 0 {
                    Text(String(format: "其他付费出站 %.2f GiB（未计入免占池）", otherPaid))
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            } else if let status = s.calibration_status, status == "waiting_24h_settlement" {
                Text("已记录太平洋零点锚点，等待 BigQuery 沉淀满 24 小时后自动校准")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else if let status = s.calibration_status, status == "waiting_billing_table" {
                Text("已启用 BigQuery 导出配置，等待首轮账单表生成后自动校准")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text(String(format: "%.0fG 预警 · %.0fG 断代理 · 距计费月清零（太平洋时间 1 号）还剩 %.1f 天", s.warn_gib, s.limit_gib, s.days_until_utc_reset))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack(spacing: 8) {
                let xui = xuiMeta(s)
                miniPill(xui.title, active: s.xui_active, critical: xui.critical)
                miniPill("双层守护", active: s.guard_active)
                miniPill("流量状态", active: s.state_ok)
            }
        }
    }

    private func xuiMeta(_ s: VPSStatus) -> (title: String, critical: Bool) {
        if s.tripped == 1 && s.xui_active == true {
            return ("熔断失配", true)
        }
        if s.tripped == 1 && s.xui_active == false {
            return ("代理已熔断", true)
        }
        if s.tripped == 1 {
            return ("熔断待确认", false)
        }
        return ("3X-UI", false)
    }

    private func trafficMeta(_ s: VPSStatus) -> (title: String, good: Bool) {
        switch s.network_tier {
        case "PREMIUM":
            return ("Premium 流量（估算 $0.23/GiB，无免费池）", false)
        case "STANDARD":
            return ("Standard 流量（200G 免费池，超额估算 $0.085/GiB）", s.overage_usd == 0)
        case "NONE":
            return ("无外网访问配置", true)
        default:
            return ("流量层级未知", false)
        }
    }

    private func miniPill(_ title: String, active: Bool?, critical: Bool = false) -> some View {
        let color: Color
        if critical {
            color = .red
        } else if active == true {
            color = .green
        } else if active == false {
            color = .orange
        } else {
            color = .gray
        }
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.system(size: 10, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.1), in: Capsule())
    }

    private func formatCurrency(_ value: Double, currency: String) -> String {
        let cur = currency.isEmpty ? "USD" : currency.uppercased()
        if cur == "JPY" {
            return String(format: "¥%.0f", value)
        }
        if cur == "USD" {
            return String(format: "$%.2f", value)
        }
        return String(format: "%.2f %@", value, cur)
    }

    private func syncHHMM(_ iso: String?) -> String {
        guard let iso, !iso.isEmpty else { return "--:--" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        guard let date else { return "--:--" }
        let out = DateFormatter()
        out.dateFormat = "HH:mm"
        return out.string(from: date)
    }

    private func billingCard(_ s: VPSStatus) -> some View {
        let useBQ = s.billing_source == "bigquery" && s.billing_gross_cost != nil
        return cardBox {
            HStack {
                Text(useBQ ? "官方真实账单" : "本月账单精算 & 免费红线")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(useBQ ? "校准于 \(syncHHMM(s.billing_synced_at))" : "SKU 粗估")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            if useBQ {
                let cur = s.billing_currency ?? "USD"
                let gross = s.billing_gross_cost ?? 0.0
                let freeCredit = s.billing_free_tier_credit ?? 0.0
                let promoCredit = s.billing_promotion_credit ?? 0.0
                let otherCredit = s.billing_other_credit ?? 0.0
                let net = s.billing_net_cost ?? 0.0

                VStack(spacing: 5) {
                    billRow("毛费用（未抵扣）", formatCurrency(gross, currency: cur), good: gross == 0)
                    billRow("免费层命中（FREE_TIER）", formatCurrency(freeCredit, currency: cur), good: true)
                    billRow("赠金命中（PROMOTION）", formatCurrency(promoCredit, currency: cur), good: true)
                    if abs(otherCredit) > 1e-6 {
                        billRow("其他折扣 / 抵扣", formatCurrency(otherCredit, currency: cur), good: true)
                    }
                    if let items = s.billing_sku_items, !items.isEmpty {
                        Divider().padding(.vertical, 1)
                        ForEach(items.prefix(5)) { item in
                            let desc = item.description ?? item.sku_id ?? "SKU"
                            let label = item.tag == "ipv4" ? "IPv4 · \(desc)" : desc
                            billRow(label, formatCurrency(item.net_cost ?? 0, currency: item.currency ?? cur), good: (item.net_cost ?? 0) <= 0.0001)
                        }
                    }
                }

                Divider().padding(.vertical, 2)

                HStack {
                    Text("现金净实付")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(formatCurrency(net, currency: cur))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(net <= 0.0001 ? Color.green : Color.orange)
                }

                Text("数据来源：BigQuery Billing Export。账期备注：\(s.credit_note.isEmpty ? "若账户有月度赠金可抵扣" : s.credit_note)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else {
                let instanceKnown = s.vm_status != "UNKNOWN"
                let computeFree = instanceKnown && s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD"
                let diskTypes = s.disk_type.split(separator: ",")
                let diskKnown = s.disks_ok == true && s.disk_size_gb != nil && !diskTypes.isEmpty
                let diskFree = diskKnown &&
                    diskTypes.allSatisfy { $0 == "pd-standard" } && (s.disk_size_gb ?? 999) <= 30
                let addrKnown = s.addr_ok ?? s.addr_snap_ok ?? false

                VStack(spacing: 5) {
                    billRow(
                        "算力 (\(s.machine_type) · \(s.region))",
                        !instanceKnown ? "查询失败 --" : (computeFree ? "$0.00（永久免费）" : "按小时计费（\(s.provisioning_model)）"),
                        good: computeFree
                    )
                    billRow(
                        "硬盘 (\(s.disk_size_gb.map(String.init) ?? "--")GB \(s.disk_type))",
                        !diskKnown ? "查询失败 --" : (diskFree ? "$0.00（永久免费）" : "注意超额或类型不符"),
                        good: diskFree
                    )
                    let traffic = trafficMeta(s)
                    billRow(
                        traffic.title,
                        s.overage_usd.map { String(format: "$%.2f", $0) } ?? "--",
                        good: traffic.good
                    )
                    billRow(
                        "公网 IP（in-use $0.005/时）",
                        s.est_ip_usd_so_far != nil && s.est_ip_usd_full_month != nil
                            ? String(format: "已计 $%.2f · 满月 $%.2f", s.est_ip_usd_so_far ?? 0, s.est_ip_usd_full_month ?? 0)
                            : "查询失败 --",
                        good: s.est_ip_usd_so_far != nil && s.est_ip_usd_full_month != nil
                    )
                    billRow(
                        "闲置静态 IP（$0.01/时）",
                        addrKnown && s.est_unused_ip_usd_so_far != nil && s.est_unused_ip_usd_full_month != nil
                            ? String(format: "已计 $%.2f · 满月 $%.2f", s.est_unused_ip_usd_so_far ?? 0, s.est_unused_ip_usd_full_month ?? 0)
                            : "查询失败 --",
                        good: addrKnown && (s.est_unused_ip_usd_full_month ?? 1) == 0
                    )
                }

                Divider().padding(.vertical, 2)

                HStack {
                    Text("当月已计粗估（各已计分项相加）")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(s.est_total_gross_usd.map { String(format: "约 $%.2f", $0) } ?? "估算不完整 --")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(s.est_total_gross_usd == 0 ? Color.green : Color.orange)
                }

                let bqHint: String = {
                    if s.billing_status == "table_not_ready" { return " · BigQuery 账单表待首次生成，当前自动回退粗估" }
                    if s.billing_status == "permission_denied" { return " · BigQuery 权限不足，当前回退粗估" }
                    if s.billing_status == "error", let err = s.billing_error, !err.isEmpty { return " · BigQuery 查询失败，已回退粗估" }
                    return ""
                }()
                Text("估算不含免费算力/磁盘，流量与 IPv4 单价为公开估算，实际以 Billing 为准\(bqHint)。账期：\(s.credit_note.isEmpty ? "若账户有月度赠金可抵扣" : s.credit_note)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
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
            Text("计费红线体检")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .help("不含防火墙/面板端口核查")

            let diskTypes = s.disk_type.split(separator: ",")
            let diskFree = s.disks_ok == true && s.disk_size_gb != nil && !diskTypes.isEmpty &&
                diskTypes.allSatisfy { $0 == "pd-standard" } && (s.disk_size_gb ?? 999) <= 30
            let addrKnown = s.addr_ok ?? s.addr_snap_ok ?? false
            let snapKnown = s.snap_ok ?? s.addr_snap_ok ?? false
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 7) {
                tile(
                    "机房规格",
                    "\(s.zone) · \(s.machine_type) (\(s.provisioning_model))",
                    ok: s.vm_status == "UNKNOWN" ? nil : (s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD")
                )
                tile("网络层级", s.network_tier,
                     ok: s.vm_status == "UNKNOWN" ? nil : (s.network_tier == "STANDARD" || (s.vm_status != "RUNNING" && s.network_tier == "NONE")))
                tile("静态 IP", addrKnown ? "\(s.static_ip_count) 在用 / \(s.unused_static_ip_count) 闲置" : "查询失败",
                     ok: addrKnown ? s.unused_static_ip_count == 0 : nil)
                tile("磁盘快照", "\(s.disk_size_gb.map(String.init) ?? "--")G \(s.disk_type) / \(snapKnown ? String(s.snapshot_count) : "--") 快照",
                     ok: (!snapKnown || s.disks_ok != true) ? nil : (diskFree && s.snapshot_count == 0))
            }

            Text("内存 \(s.mem_used_mb.map(String.init) ?? "--")/\(s.mem_total_mb.map(String.init) ?? "--") MB · Swap \(s.swap_used_mb.map(String.init) ?? "--")/\(s.swap_total_mb.map(String.init) ?? "--") MB")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private func tile(_ title: String, _ value: String, ok: Bool?) -> some View {
        let symbol = ok == nil ? "?" : (ok == true ? "✓" : "!")
        let color: Color = ok == nil ? .orange : (ok == true ? .green : .red)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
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

        let canStart = ["TERMINATED", "STOPPED"].contains(s.vm_status)
        let canStop = s.vm_status == "RUNNING"
        let canToggle = canStart || canStop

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
                actionButton("☁️ 免费政策") {
                    store.openURL("https://cloud.google.com/free/docs/free-cloud-features#compute")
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
                    let title = !canToggle ? "状态未知" : (canStop ? "🛑 应急关机" : "▶️ 启动服务器")
                    Text(store.isMutatingVM ? "执行中..." : title)
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background((canStop ? Color.red : (canStart ? Color.green : Color.gray)).opacity(0.14))
                        .foregroundStyle(canStop ? Color.red : (canStart ? Color.green : Color.gray))
                }
                .buttonStyle(.plain)
                .disabled(store.isMutatingVM || !canToggle)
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

    private func preferredContentHeight() -> CGFloat {
        let screenH = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.height ?? 800
        return min(620, max(440, floor(screenH - 90)))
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
        popHC.sizingOptions = []
        pop.contentViewController = popHC
        pop.contentSize = NSSize(width: 380, height: preferredContentHeight())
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
        if s.tripped == 1 && s.xui_active == true {
            btn.title = "⚠️ 熔断失配"
            return
        }
        if s.tripped == 1 && s.xui_active == false {
            btn.title = "🛑 已断代理"
            return
        }
        if s.tripped == 1 {
            btn.title = "⚠️ 熔断待确认"
            return
        }
        if ["TERMINATED", "STOPPED", "STOPPING", "SUSPENDED"].contains(s.vm_status) {
            btn.title = "⏸ 已停机"
            return
        }
        let displayUsed = s.calibration_active == true ? (s.calibrated_pool_used_gib ?? s.used_gib) : s.used_gib
        guard let used = displayUsed else {
            btn.title = String(format: "⚠️ --/%.0fG", s.limit_gib)
            return
        }
        let isWarn = !s.health_ok || s.warned == 1 || (s.warn_gib > 0 && used >= s.warn_gib)
        let icon = isWarn ? "⚠️" : "☁️"
        btn.title = String(format: "%@ %.1f/%.0fG", icon, used, s.limit_gib)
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
            popover.contentSize = NSSize(width: 380, height: preferredContentHeight())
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
            let panelHeight = preferredContentHeight()
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: panelHeight),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.minSize = NSSize(width: 380, height: 420)
            panel.maxSize = NSSize(width: 380, height: 860)
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.delegate = self
            let panelHC = NSHostingController(rootView: MonitorDashboardView(store: store))
            panelHC.sizingOptions = []
            panel.contentViewController = panelHC

            let savedOrigin = UserDefaults.standard.string(forKey: "GCPVPSMonitor.panelOrigin").map(NSPointFromString)
            let fullFrame = savedOrigin.map { NSRect(origin: $0, size: panel.frame.size) }
            if let fullFrame, NSScreen.screens.contains(where: { $0.visibleFrame.contains(fullFrame) }) {
                panel.setFrameOrigin(fullFrame.origin)
            } else if let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                let size = NSSize(
                    width: min(panel.frame.width, screen.width),
                    height: min(panel.frame.height, screen.height)
                )
                let origin = NSPoint(
                    x: max(screen.minX, screen.maxX - size.width - 20),
                    y: max(screen.minY, screen.maxY - size.height - 20)
                )
                panel.setFrame(NSRect(origin: origin, size: size), display: false)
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
