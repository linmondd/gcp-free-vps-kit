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

struct TrafficHistoryPoint: Codable, Identifiable {
    var id: String { key }
    let key: String
    let label: String
    let full_label: String
    let gib: Double
    let is_current: Bool
}

struct TrafficHistoryData: Codable {
    let source_24h: String?
    let source_daily: String?
    let hourly_24h: [TrafficHistoryPoint]?
    let daily_7d: [TrafficHistoryPoint]?
    let daily_30d: [TrafficHistoryPoint]?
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
    let credit_balance_configured: Bool?
    let credit_balance_mode: String?
    let credit_balance_baseline: Double?
    let credit_balance_as_of: String?
    let credit_balance_currency: String?
    let credit_balance_consumed_since: Double?
    let credit_balance_remaining: Double?
    let traffic_history: TrafficHistoryData?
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
    @Published var openTrigger: Int = 0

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
    var onDesiredHeightChange: ((CGFloat) -> Void)?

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

    private static func parseISO(_ raw: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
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

    func loadCacheIfNewer() {
        let url = URL(fileURLWithPath: AppPaths.cacheFile)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(VPSStatus.self, from: data) else {
            return
        }
        if let scope = decoded.cache_scope, !scope.isEmpty, scope != AppPaths.cacheScope {
            return
        }
        guard let current = self.status else {
            self.status = decoded
            self.onStatusChange?()
            return
        }
        let diskDate = Self.parseISO(decoded.updated_iso)
        let currentDate = Self.parseISO(current.updated_iso)
        if let diskDate, currentDate.map({ diskDate > $0 }) ?? true {
            self.status = decoded
            self.onStatusChange?()
        } else if diskDate == nil && decoded.updated_iso != current.updated_iso {
            self.status = decoded
            self.onStatusChange?()
        }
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

    func promptCreditBalanceBaseline(billingAccount: String, defaultCurrency: String, currentRemaining: Double?) {
        let cur = defaultCurrency.isEmpty ? "USD" : defaultCurrency.uppercased()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "设置账户赠金余额基线"
        alert.informativeText = "Google Cloud 暂未开放“剩余赠金余额”公开查询接口。\n\n填入你在官方赠金页面看到的当前余额（\(cur)）后，小组件会基于 BigQuery 实账里的赠金抵扣自动实时倒扣；仅保存在本机 config.env（权限 600）。留空保存可清除基线。"

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        input.placeholderString = cur == "JPY" ? "例如 1000.00" : "例如 10.00"
        if let currentRemaining {
            input.stringValue = String(format: "%.2f", currentRemaining)
        }
        alert.accessoryView = input
        alert.addButton(withTitle: "保存并倒扣")
        alert.addButton(withTitle: "打开官方赠金页")
        alert.addButton(withTitle: "取消")

        NSApp.activate(ignoringOtherApps: true)
        let resp = alert.runModal()
        if resp == .alertSecondButtonReturn {
            let url = billingAccount.isEmpty
                ? "https://console.cloud.google.com/billing"
                : "https://console.cloud.google.com/billing/\(billingAccount)/credits/all"
            openURL(url)
            return
        }
        guard resp == .alertFirstButtonReturn else { return }

        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            do {
                try Self.updateConfigKeys([
                    "CREDIT_BALANCE_BASELINE": "",
                    "CREDIT_BALANCE_CURRENCY": "",
                    "CREDIT_BALANCE_AS_OF": "",
                ])
                actionNotice = "已清除赠金余额基线，正在刷新..."
                refresh(manual: false, preserveNotice: true)
            } catch {
                actionNotice = "写入配置失败：\(error.localizedDescription)"
            }
            return
        }

        let cleaned = raw.replacingOccurrences(of: ",", with: "")
        guard let value = Double(cleaned), value.isFinite, value >= 0, value <= 100_000_000 else {
            actionNotice = "请输入有效的非负数字（例如 10.00 或 1000.00）"
            return
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let asOf = iso.string(from: Date())
        let formatted = String(format: "%.2f", value)

        do {
            try Self.updateConfigKeys([
                "CREDIT_BALANCE_BASELINE": formatted,
                "CREDIT_BALANCE_CURRENCY": cur,
                "CREDIT_BALANCE_AS_OF": asOf,
            ])
            actionNotice = "已保存赠金基线，正在同步实账..."
            refresh(manual: true, preserveNotice: true)
        } catch {
            actionNotice = "写入配置失败：\(error.localizedDescription)"
        }
    }

    private static func updateConfigKeys(_ updates: [String: String]) throws {
        let cfgURL = URL(fileURLWithPath: AppPaths.configFile)
        let fm = FileManager.default
        let dirURL = cfgURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dirURL.path) {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
        let existing = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        var lines = existing.isEmpty ? [] : existing.components(separatedBy: .newlines)
        // Drop a single trailing empty element produced by final newline so appends stay neat.
        if lines.last == "" {
            lines.removeLast()
        }
        var seen: Set<String> = []
        for idx in lines.indices {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let newVal = updates[key] {
                lines[idx] = "\(key)=\"\(newVal)\""
                seen.insert(key)
            }
        }
        for key in updates.keys.sorted() where !seen.contains(key) {
            lines.append("\(key)=\"\(updates[key] ?? "")\"")
        }
        let output = lines.joined(separator: "\n") + "\n"
        let tmpURL = dirURL.appendingPathComponent(".config.env.tmp.\(UUID().uuidString)")
        try output.write(to: tmpURL, atomically: false, encoding: .utf8)
        chmod(tmpURL.path, 0o600)
        if Darwin.rename(tmpURL.path, cfgURL.path) != 0 {
            let errCode = errno
            try? fm.removeItem(at: tmpURL)
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errCode),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errCode))]
            )
        }
        chmod(cfgURL.path, 0o600)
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

// MARK: - Billing Display Grouping

private struct BillingCategoryRow: Identifiable {
    let id: String
    let order: Int
    let title: String
    let subtitle: String
    let afterFree: Double
    let currency: String
}

// MARK: - Antigravity Cool Blue Palette (Adaptive Light & Dark)

private enum WidgetPalette {
    private static func dynamic(light: UInt32, lightAlpha: CGFloat = 1.0, dark: UInt32, darkAlpha: CGFloat = 1.0) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xff) / 255.0,
                green: CGFloat((hex >> 8) & 0xff) / 255.0,
                blue: CGFloat(hex & 0xff) / 255.0,
                alpha: alpha
            )
        })
    }

    static let canvasBg = dynamic(light: 0xF5F8FD, dark: 0x0F1520)
    static let cardBg = dynamic(light: 0xFFFFFF, dark: 0x161F2E)
    static let cardBorder = dynamic(light: 0xDCE7F6, dark: 0x25344D)
    static let tintSurface = dynamic(light: 0xEEF4FC, dark: 0x1C293D)
    static let brandBlue = dynamic(light: 0x2563EB, dark: 0x60A5FA)
    static let brandBlueLight = dynamic(light: 0x60A5FA, dark: 0x93C5FD)
    static let brandSoftBg = dynamic(light: 0xE0ECFF, dark: 0x2563EB, darkAlpha: 0.24)
    static let brandSoftBorder = dynamic(light: 0xC7DCFC, dark: 0x60A5FA, darkAlpha: 0.35)
    static let inkPrimary = dynamic(light: 0x0F172A, dark: 0xF1F5F9)
    static let inkSecondary = dynamic(light: 0x52627A, dark: 0x94A3B8)
    static let inkTertiary = dynamic(light: 0x7E8FA6, dark: 0x64748B)
    static let hairline = dynamic(light: 0xD7E3F4, dark: 0x273750)
    static let safeTint = dynamic(light: 0x0F9D76, dark: 0x34D399)
    static let warnTint = dynamic(light: 0xD97706, dark: 0xFBBF24)
    static let dangerTint = dynamic(light: 0xDC2626, dark: 0xF87171)

    // Luminous multi-stop progress bar gradients
    static let trackBgTop = dynamic(light: 0xE2ECF8, dark: 0x152030)
    static let trackBgBottom = dynamic(light: 0xEFF5FD, dark: 0x1D2B40)
    static let barSkyStart = dynamic(light: 0x7DD3FC, dark: 0x38BDF8)
    static let barSkyMid1 = dynamic(light: 0x38BDF8, dark: 0x60A5FA)
    static let barSkyMid2 = dynamic(light: 0x3B82F6, dark: 0x3B82F6)
    static let barSkyEnd = dynamic(light: 0x1D4ED8, dark: 0x818CF8)
    static let barWarnStart = dynamic(light: 0xFDE68A, dark: 0xFDE68A)
    static let barWarnMid = dynamic(light: 0xF59E0B, dark: 0xF59E0B)
    static let barWarnEnd = dynamic(light: 0xD97706, dark: 0xD97706)
    static let barDangerStart = dynamic(light: 0xFCA5A5, dark: 0xFCA5A5)
    static let barDangerMid = dynamic(light: 0xEF4444, dark: 0xEF4444)
    static let barDangerEnd = dynamic(light: 0xB91C1C, dark: 0xDC2626)
}

private struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct BodyContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct FooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - SwiftUI Views

private enum TrafficRange: String, CaseIterable {
    case h24 = "24小时"
    case d7 = "7天"
    case d30 = "30天"
}

struct MonitorDashboardView: View {
    @ObservedObject var store: MonitorStore
    @State private var showErrorDetails: Bool = false
    @State private var showTrafficChart: Bool = true
    @State private var selectedTrafficRange: TrafficRange = .d7
    @State private var hoveredBarKey: String? = nil
    @State private var showBillingBreakdown: Bool = false
    @State private var showRawSKUs: Bool = false
    @State private var showGuardrailDetails: Bool = false
    @State private var copiedIP: Bool = false
    @State private var headerHeight: CGFloat = 0
    @State private var bodyContentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private func emitDesiredHeight() {
        guard headerHeight > 0, bodyContentHeight > 0 else { return }
        let total = ceil(headerHeight + bodyContentHeight + footerHeight + 2)
        store.onDesiredHeightChange?(total)
    }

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
            .background(GeometryReader { g in
                Color.clear.preference(key: HeaderHeightKey.self, value: g.size.height)
            })

            Rectangle().fill(WidgetPalette.hairline).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 10) {
                        Color.clear
                            .frame(height: 0)
                            .id("dashboard-top")
                        if let s = store.status {
                            if !s.alerts.isEmpty {
                                alertBanner(alerts: s.alerts)
                            }
                            if !s.errors.isEmpty {
                                errorBanner(errors: s.errors)
                            }
                            trafficCard(s)
                            if let hist = s.traffic_history {
                                trafficTrendCard(hist)
                            }
                            billingCard(s)
                            guardrailGrid(s)
                            actionsCard(s)
                        } else {
                            VStack(spacing: 10) {
                                ProgressView()
                                    .tint(WidgetPalette.brandBlue)
                                Text("正在拉取云端与节点实时数据...")
                                    .font(.system(size: 12))
                                    .foregroundStyle(WidgetPalette.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 240)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: BodyContentHeightKey.self, value: g.size.height)
                    })
                }
                .clipped()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear {
                    proxy.scrollTo("dashboard-top", anchor: .top)
                }
                .onChange(of: store.openTrigger) { _, _ in
                    proxy.scrollTo("dashboard-top", anchor: .top)
                }
            }

            if let s = store.status {
                Rectangle().fill(WidgetPalette.hairline).frame(height: 1)
                footerView(s)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: FooterHeightKey.self, value: g.size.height)
                    })
            }
        }
        .frame(width: 388)
        .frame(maxHeight: .infinity)
        .background(WidgetPalette.canvasBg.opacity(store.isPinned ? 0.96 : 1.0))
        .onPreferenceChange(HeaderHeightKey.self) { val in
            if abs(headerHeight - val) > 0.5 {
                headerHeight = val
                emitDesiredHeight()
            }
        }
        .onPreferenceChange(BodyContentHeightKey.self) { val in
            if abs(bodyContentHeight - val) > 0.5 {
                bodyContentHeight = val
                emitDesiredHeight()
            }
        }
        .onPreferenceChange(FooterHeightKey.self) { val in
            if abs(footerHeight - val) > 0.5 {
                footerHeight = val
                emitDesiredHeight()
            }
        }
    }

    private func friendlyRegionName(_ region: String) -> String {
        switch region {
        case "us-west1": return "美西俄勒冈"
        case "us-central1": return "美中爱荷华"
        case "us-east1": return "美东南卡"
        case "asia-east1": return "中国台湾"
        case "asia-northeast1": return "日本东京"
        case "asia-northeast2": return "日本大阪"
        case "asia-northeast3": return "韩国首尔"
        default: return region.isEmpty ? "未知区域" : region
        }
    }

    private func copyIPAddress(_ ip: String) {
        guard !ip.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(ip, forType: .string)
        copiedIP = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            copiedIP = false
        }
    }

    private func friendlyBillingWindow(month: String, daysLeft: Double) -> String {
        let monthPart: String
        if let dash = month.lastIndex(of: "-") {
            let raw = String(month[month.index(after: dash)...])
            if let m = Int(raw), m >= 1 && m <= 12 {
                monthPart = "\(m) 月账期"
            } else {
                monthPart = month
            }
        } else {
            monthPart = month
        }
        let remPart: String
        if daysLeft < 1.0 {
            let hours = max(1, Int(round(daysLeft * 24.0)))
            remPart = "剩 \(hours) 小时重置"
        } else {
            let days = max(1, Int(round(daysLeft)))
            remPart = "剩 \(days) 天重置"
        }
        return "\(monthPart) · \(remPart)"
    }

    private var headerView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("免费云节点监控")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(WidgetPalette.inkPrimary)
                if let s = store.status {
                    HStack(spacing: 6) {
                        if s.vm_status == "UNKNOWN" {
                            Text("状态未知")
                                .font(.system(size: 11))
                                .foregroundStyle(WidgetPalette.inkSecondary)
                        } else {
                            Text(friendlyRegionName(s.region))
                                .font(.system(size: 11))
                                .foregroundStyle(WidgetPalette.inkSecondary)
                            if ["TERMINATED", "STOPPED", "STOPPING", "SUSPENDED"].contains(s.vm_status) {
                                Text("· 已关机")
                                    .font(.system(size: 11))
                                    .foregroundStyle(WidgetPalette.inkSecondary)
                            } else if !s.external_ip.isEmpty {
                                Button {
                                    copyIPAddress(s.external_ip)
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: copiedIP ? "checkmark" : "doc.on.doc")
                                            .font(.system(size: 9, weight: .medium))
                                        Text(copiedIP ? "已复制" : "复制 IP")
                                            .font(.system(size: 10, weight: .medium))
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        copiedIP ? WidgetPalette.safeTint.opacity(0.14) : WidgetPalette.tintSurface,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            copiedIP ? WidgetPalette.safeTint.opacity(0.28) : WidgetPalette.cardBorder,
                                            lineWidth: 1
                                        )
                                    )
                                    .foregroundStyle(copiedIP ? WidgetPalette.safeTint : WidgetPalette.brandBlue)
                                }
                                .buttonStyle(.plain)
                                .help("点击复制节点公网 IP（不在主界面明文显示，截图更安心）")
                            } else {
                                Text("· 无公网 IP")
                                    .font(.system(size: 11))
                                    .foregroundStyle(WidgetPalette.inkSecondary)
                            }
                        }
                    }
                } else {
                    Text("等待初始化")
                        .font(.system(size: 11))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                }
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
                    .foregroundStyle(store.isPinned ? WidgetPalette.brandBlue : WidgetPalette.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(
                        store.isPinned ? WidgetPalette.brandSoftBg : WidgetPalette.tintSurface,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8).stroke(
                            store.isPinned ? WidgetPalette.brandSoftBorder : WidgetPalette.cardBorder,
                            lineWidth: 1
                        )
                    )
            }
            .buttonStyle(.plain)
            .help(store.isPinned ? "取消桌面悬浮固定" : "钉在桌面做悬浮小组件")

            Button {
                store.refresh(manual: true)
            } label: {
                Group {
                    if store.isRefreshing {
                        ProgressView().controlSize(.small).tint(WidgetPalette.brandBlue)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WidgetPalette.inkSecondary)
                    }
                }
                .frame(width: 28, height: 28)
                .background(WidgetPalette.tintSurface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(WidgetPalette.cardBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(store.isRefreshing)
            .help("立即刷新状态并同步官方账单")
        }
    }

    private func refreshFeedbackBar(text: String, isRefreshing: Bool) -> some View {
        let isWarn = text.contains("超时") || text.contains("失败") || text.contains("错误") || text.contains("无法")
        let tint: Color = isRefreshing ? WidgetPalette.brandBlue : (isWarn ? WidgetPalette.warnTint : WidgetPalette.safeTint)
        return HStack(spacing: 6) {
            if isRefreshing {
                ProgressView().controlSize(.mini).tint(tint)
            } else {
                Image(systemName: isWarn ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isRefreshing ? WidgetPalette.inkSecondary : tint)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(isRefreshing ? WidgetPalette.brandSoftBg.opacity(0.65) : tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func statusCapsule(_ s: VPSStatus) -> some View {
        let mismatch = s.tripped == 1 && s.xui_active == true
        let tripUnknown = s.tripped == 1 && s.xui_active == nil
        let stopped = ["TERMINATED", "STOPPED", "STOPPING", "SUSPENDED"].contains(s.vm_status)
        let critical = s.tripped == 1 || stopped
        let unknown = s.status == "unknown" || s.vm_status == "UNKNOWN" || s.used_gib == nil
        let displayUsed = s.calibration_active == true ? (s.calibrated_pool_used_gib ?? s.used_gib) : s.used_gib
        let nearLimit = s.warned == 1 || (displayUsed.map { s.warn_gib > 0 && $0 >= s.warn_gib } ?? false)
        let label: String
        if mismatch {
            label = "熔断失配"
        } else if tripUnknown {
            label = "断流待确认"
        } else if s.tripped == 1 {
            label = "已自动断流"
        } else if stopped {
            label = "已关机"
        } else if unknown {
            label = "状态未知"
        } else if nearLimit {
            label = "接近上限"
        } else if s.health_ok {
            label = "正常运行"
        } else {
            label = "需要留意"
        }
        let dotColor: Color = s.health_ok ? WidgetPalette.safeTint : (critical ? WidgetPalette.dangerTint : WidgetPalette.warnTint)
        let bgColor: Color = s.health_ok ? WidgetPalette.tintSurface : dotColor.opacity(0.12)
        let fgColor: Color = s.health_ok ? WidgetPalette.inkSecondary : dotColor
        return HStack(spacing: 5) {
            Circle().fill(dotColor).frame(width: 6.5, height: 6.5)
            Text(label).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(bgColor, in: Capsule())
        .overlay(
            Capsule().stroke(s.health_ok ? WidgetPalette.cardBorder : dotColor.opacity(0.24), lineWidth: 1)
        )
        .foregroundStyle(fgColor)
    }

    private func alertBanner(alerts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(alerts, id: \.self) { item in
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WidgetPalette.dangerTint)
                    Text(item)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WidgetPalette.dangerTint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(WidgetPalette.dangerTint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(WidgetPalette.dangerTint.opacity(0.28), lineWidth: 1))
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
        .foregroundStyle(WidgetPalette.warnTint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(WidgetPalette.warnTint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(WidgetPalette.warnTint.opacity(0.24), lineWidth: 1))
    }

    private func trafficCard(_ s: VPSStatus) -> some View {
        let calActive = s.calibration_active == true
        let displayUsed = calActive ? (s.calibrated_pool_used_gib ?? s.used_gib) : s.used_gib
        let rawUsed = s.raw_nic_used_gib ?? s.used_gib
        let ratio = displayUsed.map { s.limit_gib > 0 ? min(1.0, max(0.0, $0 / s.limit_gib)) : 0.0 } ?? 0.0
        let warnRatio = s.limit_gib > 0 ? min(1.0, max(0.0, s.warn_gib / s.limit_gib)) : 0.95
        let isWarn = s.warned == 1 || (displayUsed.map { s.warn_gib > 0 && $0 >= s.warn_gib } ?? false)
        let tripConfirmed = s.tripped == 1 && s.xui_active != nil
        let isDanger = tripConfirmed || ratio >= 1.0
        let pctColor: Color = displayUsed == nil ? WidgetPalette.inkTertiary : (isDanger ? WidgetPalette.dangerTint : (s.tripped == 1 || isWarn ? WidgetPalette.warnTint : WidgetPalette.brandBlue))
        let glowColor: Color = displayUsed == nil ? .clear : (isDanger ? WidgetPalette.dangerTint : (s.tripped == 1 || isWarn ? WidgetPalette.warnTint : WidgetPalette.brandBlue))
        let barGradient: LinearGradient = {
            if displayUsed == nil {
                return LinearGradient(colors: [WidgetPalette.inkTertiary.opacity(0.45)], startPoint: .leading, endPoint: .trailing)
            }
            if isDanger {
                return LinearGradient(
                    stops: [
                        .init(color: WidgetPalette.barDangerStart, location: 0.0),
                        .init(color: WidgetPalette.barDangerMid, location: 0.52),
                        .init(color: WidgetPalette.barDangerEnd, location: 1.0),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            if s.tripped == 1 || isWarn {
                return LinearGradient(
                    stops: [
                        .init(color: WidgetPalette.barWarnStart, location: 0.0),
                        .init(color: WidgetPalette.barWarnMid, location: 0.52),
                        .init(color: WidgetPalette.barWarnEnd, location: 1.0),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            return LinearGradient(
                stops: [
                    .init(color: WidgetPalette.barSkyStart, location: 0.0),
                    .init(color: WidgetPalette.barSkyMid1, location: 0.34),
                    .init(color: WidgetPalette.barSkyMid2, location: 0.68),
                    .init(color: WidgetPalette.barSkyEnd, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }()

        return cardBox {
            HStack(spacing: 6) {
                Text("本月免费流量")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WidgetPalette.inkPrimary)
                if calActive {
                    Text("官方已校准")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(WidgetPalette.brandSoftBg, in: Capsule())
                        .foregroundStyle(WidgetPalette.brandBlue)
                }
                Spacer()
                Text(friendlyBillingWindow(month: s.month_utc, daysLeft: s.days_until_utc_reset))
                    .font(.system(size: 10))
                    .foregroundStyle(WidgetPalette.inkSecondary)
                    .help("按 Google Cloud 太平洋时间每月 1 号自动清零")
            }

            HStack(alignment: .lastTextBaseline, spacing: 5) {
                Text(displayUsed.map { String(format: "%.1f", $0) } ?? "--")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(WidgetPalette.inkPrimary)
                Text(String(format: "GB / %.0f GB", s.limit_gib))
                    .font(.system(size: 12))
                    .foregroundStyle(WidgetPalette.inkSecondary)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(displayUsed.map { String(format: "剩余 %.1f GB", max(0.0, s.limit_gib - $0)) } ?? "剩余 --")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(WidgetPalette.inkPrimary)
                    Text(displayUsed == nil ? "--" : String(format: "已用 %.1f%%", ratio * 100))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(pctColor)
                }
            }

            GeometryReader { geo in
                let fillWidth: CGFloat = displayUsed == nil ? 0 : max(10, geo.size.width * ratio)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [WidgetPalette.trackBgTop, WidgetPalette.trackBgBottom],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(Capsule().stroke(WidgetPalette.cardBorder.opacity(0.85), lineWidth: 0.6))

                    if fillWidth > 0 {
                        ZStack(alignment: .trailing) {
                            Capsule()
                                .fill(barGradient)
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(0.38), location: 0.0),
                                    .init(color: Color.white.opacity(0.06), location: 0.55),
                                    .init(color: Color.clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            RadialGradient(
                                colors: [Color.white.opacity(0.38), Color.clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: 16
                            )
                            .frame(width: 24, height: 18)
                            .offset(x: 4)
                        }
                        .frame(width: fillWidth)
                        .clipShape(Capsule())
                        .shadow(color: glowColor.opacity(0.28), radius: 4, x: 0, y: 1.5)
                    }

                    Capsule()
                        .fill(WidgetPalette.warnTint.opacity(isWarn ? 0.9 : 0.48))
                        .frame(width: 2, height: 11)
                        .offset(x: max(0, geo.size.width * warnRatio - 1))
                }
            }
            .frame(height: 11)
            .help(String(format: "浅橙色刻度为预警线（%.0f GB），满 %.0f GB 自动断流", s.warn_gib, s.limit_gib))

            if calActive {
                let exemptVal = s.exempt_hit_gib ?? 0.0
                let rawVal = rawUsed ?? 0.0
                let cutoff = s.calibration_cutoff_date ?? ""
                if let shared = s.shared_extra_gib, shared > 0 {
                    Text(String(format: "同账号他机共用 %.1f GB，已自动收紧安全额度（核准至 %@）", shared, cutoff))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WidgetPalette.warnTint)
                } else if exemptVal > 0 {
                    let capNote = s.calibration_capped == true ? " · 已达安全上限" : ""
                    Text(String(format: "已剔除 %.1f GB 免计费流量（总出站 %.1f GB · 核准至 %@）%@", exemptVal, rawVal, cutoff, capNote))
                        .font(.system(size: 10.5))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                } else {
                    Text("已与官方账单核对一致（截至 \(cutoff)）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                }
                if let otherPaid = s.other_paid_egress_gib, otherPaid > 0 {
                    Text(String(format: "另含 %.2f GB 非免费池流量（已单独剔除）", otherPaid))
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetPalette.warnTint)
                }
            } else if let status = s.calibration_status, status == "waiting_24h_settlement" {
                Text("按服务器实时统计，官方账单满 24 小时后自动核准")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WidgetPalette.inkSecondary)
            } else if let status = s.calibration_status, status == "waiting_billing_table" {
                Text("按服务器实时统计，待官方账单表就绪后自动核准")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WidgetPalette.inkSecondary)
            } else {
                Text(String(format: "达 %.0f GB 提醒 · 满 %.0f GB 自动断流防扣费", s.warn_gib, s.limit_gib))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WidgetPalette.inkSecondary)
            }

            HStack(spacing: 12) {
                let xui = xuiMeta(s)
                miniPill(xui.title, active: s.xui_active, critical: xui.critical)
                    .help("3X-UI 代理服务")
                miniPill(s.guard_active == true ? "防超额守护中" : (s.guard_active == false ? "守护未运行" : "守护未知"), active: s.guard_active)
                    .help("gcp-egress-guard 网卡守护")
                miniPill(s.state_ok == true ? "统计正常" : (s.state_ok == false ? "统计异常" : "统计未知"), active: s.state_ok)
                    .help("服务器流量计数状态")
                Spacer()
            }
            .padding(.top, 1)
        }
    }

    private func formatVolume(_ gib: Double) -> String {
        if gib >= 10.0 {
            return String(format: "%.1f GB", gib)
        }
        if gib >= 0.1 {
            return String(format: "%.2f GB", gib)
        }
        if gib > 0.0005 {
            return "\(max(1, Int(round(gib * 1024.0)))) MB"
        }
        return "0 MB"
    }

    private func formatScaleTick(_ gib: Double) -> String {
        if gib >= 10.0 {
            return String(format: "%.0fG", gib)
        }
        if gib >= 1.0 {
            return abs(gib.rounded() - gib) < 0.05
                ? String(format: "%.0fG", gib)
                : String(format: "%.1fG", gib)
        }
        if gib >= 0.05 {
            return String(format: "%.0fM", gib * 1024.0)
        }
        return "0"
    }

    private func niceChartMax(_ raw: Double) -> Double {
        if raw <= 0.01 { return 0.1 }
        let exp = floor(log10(raw))
        let base = pow(10.0, exp)
        let frac = raw / base
        let nice: Double
        if frac <= 1.0 { nice = 1.0 }
        else if frac <= 2.0 { nice = 2.0 }
        else if frac <= 2.5 { nice = 2.5 }
        else if frac <= 5.0 { nice = 5.0 }
        else { nice = 10.0 }
        return max(0.05, nice * base)
    }

    private func trafficSourceNote(range: TrafficRange, hist: TrafficHistoryData) -> String {
        switch range {
        case .h24:
            switch hist.source_24h ?? "" {
            case "vps_live": return "来源：服务器网卡每小时实时累计"
            case "vps_and_bq": return "来源：服务器网卡实时 + 早期官方账单补齐"
            case "bq_only": return "来源：官方账单分时段统计（网卡累计中）"
            default: return "暂未采集到近 24 小时数据"
            }
        case .d7, .d30:
            switch hist.source_daily ?? "" {
            case "bq_and_live": return "来源：官方账单每日出站 + 今日实时增量"
            case "vps_live": return "来源：服务器网卡每日累计"
            case "checkpoints": return "来源：服务器每日节点估算（新周期自动切换实时累计）"
            default: return "暂未采集到历史数据"
            }
        }
    }

    private func trafficTrendCard(_ hist: TrafficHistoryData) -> some View {
        let points: [TrafficHistoryPoint] = {
            switch selectedTrafficRange {
            case .h24: return hist.hourly_24h ?? []
            case .d7: return hist.daily_7d ?? []
            case .d30: return hist.daily_30d ?? []
            }
        }()
        let totalGiB = points.reduce(0.0) { $0 + $1.gib }
        let peakPoint = points.max(by: { $0.gib < $1.gib })
        let peakVal = peakPoint?.gib ?? 0.0
        let niceMax = niceChartMax(peakVal)
        let selectedPoint = hoveredBarKey.flatMap { key in points.first(where: { $0.key == key }) }
        let barSpacing: CGFloat = selectedTrafficRange == .d7 ? 8 : (selectedTrafficRange == .h24 ? 2.5 : 2)
        let barRadius: CGFloat = selectedTrafficRange == .d7 ? 4.5 : (selectedTrafficRange == .h24 ? 2.5 : 2)
        let plotHeight: CGFloat = 72

        return cardBox {
            HStack(spacing: 6) {
                Button {
                    showTrafficChart.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text("用量趋势")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(WidgetPalette.inkPrimary)
                        Image(systemName: showTrafficChart ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WidgetPalette.inkTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if showTrafficChart {
                    HStack(spacing: 2) {
                        ForEach(TrafficRange.allCases, id: \.self) { range in
                            let active = selectedTrafficRange == range
                            Button {
                                selectedTrafficRange = range
                                hoveredBarKey = nil
                            } label: {
                                Text(range.rawValue)
                                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? WidgetPalette.brandBlue : WidgetPalette.inkSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(active ? WidgetPalette.cardBg : Color.clear, in: Capsule())
                                    .shadow(color: active ? Color.black.opacity(0.06) : Color.clear, radius: 2, x: 0, y: 0.5)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(WidgetPalette.tintSurface, in: Capsule())
                } else {
                    Text("\(selectedTrafficRange.rawValue) · \(formatVolume(totalGiB))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                }
            }

            if showTrafficChart {
                if points.isEmpty {
                    Text("暂无可用流量历史，等待下一轮采样")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 14)
                } else {
                    // Hover inspector / summary KPI row
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let pt = selectedPoint {
                            Text("\(pt.full_label)\(pt.is_current ? " · 实时" : "")")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(WidgetPalette.brandBlue)
                            Spacer()
                            Text(formatVolume(pt.gib))
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(WidgetPalette.brandBlue)
                        } else {
                            Text("合计 \(formatVolume(totalGiB))")
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(WidgetPalette.inkPrimary)
                            Spacer()
                            if let pk = peakPoint, pk.gib > 0 {
                                Text("峰值 \(pk.label) · \(formatVolume(pk.gib))")
                                    .font(.system(size: 10))
                                    .monospacedDigit()
                                    .foregroundStyle(WidgetPalette.inkSecondary)
                            } else {
                                Text("暂无明显出站流量")
                                    .font(.system(size: 10))
                                    .foregroundStyle(WidgetPalette.inkTertiary)
                            }
                        }
                    }

                    // Plot area + right Y-axis labels
                    HStack(alignment: .bottom, spacing: 5) {
                        ZStack(alignment: .bottom) {
                            VStack(spacing: 0) {
                                Rectangle()
                                    .fill(WidgetPalette.hairline.opacity(0.75))
                                    .frame(height: 0.6)
                                Spacer()
                                Rectangle()
                                    .fill(WidgetPalette.hairline.opacity(0.55))
                                    .frame(height: 0.6)
                                Spacer()
                                Rectangle()
                                    .fill(WidgetPalette.hairline.opacity(0.9))
                                    .frame(height: 0.8)
                            }
                            .frame(height: plotHeight)

                            HStack(alignment: .bottom, spacing: barSpacing) {
                                ForEach(points) { pt in
                                    let isHovered = hoveredBarKey == pt.key
                                    let isPeak = peakVal > 0 && pt.key == peakPoint?.key
                                    let dimmed = hoveredBarKey != nil && !isHovered
                                    let barH: CGFloat = pt.gib > 0
                                        ? max(3.5, plotHeight * CGFloat(min(1.0, pt.gib / niceMax)))
                                        : 2.5

                                    ZStack(alignment: .bottom) {
                                        Color.clear
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        if pt.gib > 0 {
                                            ZStack(alignment: .top) {
                                                RoundedRectangle(cornerRadius: barRadius)
                                                    .fill(
                                                        LinearGradient(
                                                            stops: [
                                                                .init(color: isHovered ? WidgetPalette.barSkyStart : WidgetPalette.barSkyMid1, location: 0.0),
                                                                .init(color: WidgetPalette.barSkyMid2, location: 0.55),
                                                                .init(color: WidgetPalette.barSkyEnd, location: 1.0),
                                                            ],
                                                            startPoint: .top,
                                                            endPoint: .bottom
                                                        )
                                                    )
                                                RoundedRectangle(cornerRadius: barRadius)
                                                    .fill(
                                                        LinearGradient(
                                                            colors: [Color.white.opacity(isHovered ? 0.42 : 0.24), Color.clear],
                                                            startPoint: .top,
                                                            endPoint: .center
                                                        )
                                                    )
                                            }
                                            .frame(height: barH)
                                            .opacity(dimmed ? 0.42 : 1.0)
                                            .shadow(
                                                color: (isHovered || (hoveredBarKey == nil && isPeak))
                                                    ? WidgetPalette.brandBlue.opacity(isHovered ? 0.36 : 0.20)
                                                    : Color.clear,
                                                radius: isHovered ? 4 : 2.5,
                                                x: 0,
                                                y: 1
                                            )
                                        } else {
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(isHovered ? WidgetPalette.brandSoftBorder : WidgetPalette.tintSurface)
                                                .frame(height: barH)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: plotHeight)
                                    .contentShape(Rectangle())
                                    .onHover { hovering in
                                        if hovering {
                                            hoveredBarKey = pt.key
                                        } else if hoveredBarKey == pt.key {
                                            hoveredBarKey = nil
                                        }
                                    }
                                    .onTapGesture {
                                        hoveredBarKey = (hoveredBarKey == pt.key ? nil : pt.key)
                                    }
                                }
                            }
                            .frame(height: plotHeight)
                        }

                        VStack(alignment: .leading, spacing: 0) {
                            Text(formatScaleTick(niceMax))
                            Spacer()
                            Text(formatScaleTick(niceMax / 2.0))
                            Spacer()
                            Text("0")
                        }
                        .font(.system(size: 8.5, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(WidgetPalette.inkTertiary)
                        .frame(width: 26, height: plotHeight)
                    }

                    // X-axis labels
                    HStack(spacing: barSpacing) {
                        if selectedTrafficRange == .d7 {
                            ForEach(points) { pt in
                                Text(pt.is_current ? "今日" : pt.label)
                                    .font(.system(size: 9, weight: hoveredBarKey == pt.key || pt.is_current ? .semibold : .regular))
                                    .foregroundStyle(hoveredBarKey == pt.key ? WidgetPalette.brandBlue : WidgetPalette.inkTertiary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity)
                            }
                        } else {
                            let idxs = selectedTrafficRange == .h24 ? [0, 6, 12, 18, points.count - 1] : [0, 10, 20, points.count - 1]
                            let validIdxs = idxs.filter { $0 >= 0 && $0 < points.count }
                            ForEach(Array(validIdxs.enumerated()), id: \.offset) { pos, idx in
                                let pt = points[idx]
                                let txt = pt.is_current ? (selectedTrafficRange == .h24 ? "现在" : "今日") : pt.label
                                Text(txt)
                                    .font(.system(size: 9, weight: pt.is_current ? .medium : .regular))
                                    .foregroundStyle(WidgetPalette.inkTertiary)
                                if pos < validIdxs.count - 1 {
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    .padding(.trailing, 31)

                    Text(trafficSourceNote(range: selectedTrafficRange, hist: hist))
                        .font(.system(size: 9.5))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                }
            }
        }
    }

    private func xuiMeta(_ s: VPSStatus) -> (title: String, critical: Bool) {
        if s.tripped == 1 && s.xui_active == true {
            return ("熔断失配", true)
        }
        if s.tripped == 1 && s.xui_active == false {
            return ("已断流保护", true)
        }
        if s.tripped == 1 {
            return ("断流待确认", false)
        }
        if s.xui_active == true {
            return ("代理正常", false)
        }
        if s.xui_active == false {
            return ("代理未运行", true)
        }
        return ("代理未知", false)
    }

    private func trafficMeta(_ s: VPSStatus) -> (title: String, good: Bool) {
        switch s.network_tier {
        case "PREMIUM":
            return ("高速付费流量（无免费额度）", false)
        case "STANDARD":
            return ("公网流量（标准免费层）", s.overage_usd == 0)
        case "NONE":
            return ("无外网流量", true)
        default:
            return ("流量层级未知", false)
        }
    }

    private func miniPill(_ title: String, active: Bool?, critical: Bool = false) -> some View {
        let abnormal = critical || active == false
        let dotColor: Color = critical ? WidgetPalette.dangerTint : (active == true ? WidgetPalette.safeTint : (active == false ? WidgetPalette.warnTint : WidgetPalette.inkTertiary))
        return HStack(spacing: 4) {
            Circle().fill(dotColor).frame(width: 5.5, height: 5.5)
            Text(title)
                .font(.system(size: 10.5, weight: abnormal ? .medium : .regular))
                .foregroundStyle(abnormal ? dotColor : WidgetPalette.inkSecondary)
        }
        .padding(.horizontal, abnormal ? 7 : 0)
        .padding(.vertical, abnormal ? 2.5 : 0)
        .background(abnormal ? dotColor.opacity(0.11) : Color.clear, in: Capsule())
    }

    private func formatCurrency(_ value: Double, currency: String) -> String {
        let cur = currency.isEmpty ? "USD" : currency.uppercased()
        let threshold = cur == "JPY" ? 0.5 : 0.005
        let normalized = abs(value) < threshold ? 0.0 : value
        let neg = normalized < 0
        let absVal = abs(normalized)
        if cur == "JPY" {
            return String(format: "%@¥%.0f", neg ? "-" : "", absVal)
        }
        if cur == "USD" {
            return String(format: "%@$%.2f", neg ? "-" : "", absVal)
        }
        return String(format: "%@%.2f %@", neg ? "-" : "", absVal, cur)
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

    private func formatGB(_ gib: Double) -> String {
        if gib >= 0.1 {
            return String(format: "%.1f GB", gib)
        }
        if gib >= 0.001 {
            return String(format: "%.2f GB", gib)
        }
        return "< 0.01 GB"
    }

    private func groupedBillingCategories(items: [BillingSKUItem], currency: String) -> [BillingCategoryRow] {
        struct Acc {
            var order: Int
            var title: String
            var gross: Double = 0
            var free: Double = 0
            var bytesGiB: Double = 0
            var diskGBMonth: Double = 0
            var itemCurrency: String
        }
        var buckets: [String: Acc] = [:]
        for item in items {
            let tag = item.tag ?? "other"
            let meta: (order: Int, key: String, title: String)
            switch tag {
            case "compute": meta = (1, "compute", "服务器算力（CPU/内存）")
            case "disk": meta = (2, "disk", "标准硬盘存储")
            case "standard_egress": meta = (3, "standard_egress", "公网标准流量（出站）")
            case "carrier_peering": meta = (4, "carrier_peering", "运营商对等流量")
            case "ipv4": meta = (5, "ipv4", "公网 IPv4 地址")
            case "premium_egress": meta = (6, "premium_egress", "高速付费流量（高价）")
            default: meta = (7, "other", "其他基础网络")
            }
            var acc = buckets[meta.key] ?? Acc(order: meta.order, title: meta.title, itemCurrency: item.currency ?? currency)
            acc.gross += item.gross_cost ?? 0
            acc.free += item.free_tier_credit ?? 0
            let pUnit = (item.pricing_unit ?? "").lowercased()
            let uUnit = (item.usage_unit ?? "").lowercased()
            if pUnit == "gibibyte" {
                acc.bytesGiB += item.usage_pricing_amount ?? 0
            } else if uUnit == "bytes" || uUnit == "byte" {
                acc.bytesGiB += (item.usage_amount ?? 0) / 1073741824.0
            } else if pUnit == "gibibyte month" {
                acc.diskGBMonth += item.usage_pricing_amount ?? 0
            }
            buckets[meta.key] = acc
        }
        let threshold = currency.uppercased() == "JPY" ? 0.5 : 0.005
        return buckets.map { key, acc in
            let afterFree = max(0.0, acc.gross + acc.free)
            let subtitle: String
            switch key {
            case "compute":
                subtitle = afterFree <= threshold ? "永久免费额度内" : "按小时计费"
            case "disk":
                subtitle = acc.diskGBMonth > 0 ? String(format: "%.1f GB·月", acc.diskGBMonth) : "30 GB 免费额度内"
            case "standard_egress":
                subtitle = acc.bytesGiB > 0.005 ? "已出站 \(formatGB(acc.bytesGiB)) · 200 GB 免费" : "200 GB 免费额度内"
            case "carrier_peering":
                subtitle = acc.bytesGiB > 0.005 ? "约 \(formatGB(acc.bytesGiB)) · 运营商直连" : "少量直连流量"
            case "ipv4":
                subtitle = afterFree <= threshold ? "免费额度内" : "固定公网地址费"
            case "premium_egress":
                subtitle = acc.bytesGiB > 0.005 ? "约 \(formatGB(acc.bytesGiB)) · 高价层级" : "高速付费层级"
            default:
                subtitle = acc.bytesGiB > 0.005 ? "含入站/内网约 \(formatGB(acc.bytesGiB))" : "入站流量与内网同步"
            }
            return BillingCategoryRow(
                id: key,
                order: acc.order,
                title: acc.title,
                subtitle: subtitle,
                afterFree: afterFree,
                currency: acc.itemCurrency
            )
        }.sorted { $0.order < $1.order }
    }

    private func billingCard(_ s: VPSStatus) -> some View {
        let useBQ = s.billing_source == "bigquery" && s.billing_gross_cost != nil
        return cardBox {
            HStack(spacing: 6) {
                Text(useBQ ? "本月账单 · 官方实账" : "本月费用估算 · 公开价粗估")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WidgetPalette.inkPrimary)
                Spacer()
                Text(useBQ ? "校准于 \(syncHHMM(s.billing_synced_at))" : "仅供参考")
                    .font(.system(size: 10))
                    .foregroundStyle(WidgetPalette.inkSecondary)
            }

            if useBQ {
                let cur = s.billing_currency ?? "USD"
                let threshold = cur.uppercased() == "JPY" ? 0.5 : 0.005
                let gross = s.billing_gross_cost ?? 0.0
                let freeCredit = s.billing_free_tier_credit ?? 0.0
                let promoAndOther = (s.billing_promotion_credit ?? 0.0) + (s.billing_other_credit ?? 0.0)
                let net = s.billing_net_cost ?? 0.0
                let isZeroNet = net <= threshold
                let categories = groupedBillingCategories(items: s.billing_sku_items ?? [], currency: cur)

                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text("本月需自付")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                    Spacer()
                    if isZeroNet {
                        Text("无需自掏腰包")
                            .font(.system(size: 10.5))
                            .foregroundStyle(WidgetPalette.inkTertiary)
                    }
                    Text(formatCurrency(net, currency: cur))
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isZeroNet ? WidgetPalette.safeTint : WidgetPalette.warnTint)
                }

                HStack(spacing: 0) {
                    summaryMetric("账面原价", formatCurrency(gross, currency: cur), tint: WidgetPalette.inkPrimary)
                    Rectangle().fill(WidgetPalette.hairline).frame(width: 1, height: 24)
                    summaryMetric("免费已省", formatCurrency(freeCredit, currency: cur), tint: freeCredit < -threshold ? WidgetPalette.brandBlue : WidgetPalette.inkSecondary)
                    Rectangle().fill(WidgetPalette.hairline).frame(width: 1, height: 24)
                    summaryMetric("赠金已抵", formatCurrency(promoAndOther, currency: cur), tint: promoAndOther < -threshold ? WidgetPalette.brandBlue : WidgetPalette.inkSecondary)
                }
                .padding(.vertical, 8)
                .background(WidgetPalette.tintSurface, in: RoundedRectangle(cornerRadius: 9))

                if !categories.isEmpty {
                    Button {
                        showBillingBreakdown.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Text(showBillingBreakdown ? "收起费用构成" : "查看费用构成")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(WidgetPalette.inkPrimary)
                            Spacer()
                            Text("\(categories.count) 项")
                                .font(.system(size: 10.5))
                                .foregroundStyle(WidgetPalette.inkSecondary)
                            Image(systemName: showBillingBreakdown ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(WidgetPalette.inkTertiary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showBillingBreakdown {
                        VStack(spacing: 6) {
                            ForEach(categories) { cat in
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(cat.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(WidgetPalette.inkPrimary)
                                        Text(cat.subtitle)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(WidgetPalette.inkTertiary)
                                    }
                                    Spacer()
                                    if cat.afterFree <= threshold {
                                        Text("已全免 · \(formatCurrency(0, currency: cat.currency))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(WidgetPalette.inkSecondary)
                                    } else if isZeroNet {
                                        Text("赠金抵扣 · \(formatCurrency(cat.afterFree, currency: cat.currency))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(WidgetPalette.inkSecondary)
                                    } else {
                                        Text(formatCurrency(cat.afterFree, currency: cat.currency))
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundStyle(WidgetPalette.warnTint)
                                    }
                                }
                            }

                            if let items = s.billing_sku_items, !items.isEmpty {
                                Rectangle().fill(WidgetPalette.hairline).frame(height: 1).padding(.vertical, 2)
                                Button {
                                    showRawSKUs.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(showRawSKUs ? "隐藏原始英文 SKU 明细" : "查看原始英文 SKU 明细")
                                            .font(.system(size: 10))
                                            .foregroundStyle(WidgetPalette.inkTertiary)
                                        Spacer()
                                        Image(systemName: showRawSKUs ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(WidgetPalette.inkTertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if showRawSKUs {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(items) { item in
                                            let desc = item.description ?? item.sku_id ?? "SKU"
                                            HStack(alignment: .top, spacing: 6) {
                                                Text(desc)
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundStyle(WidgetPalette.inkSecondary)
                                                    .textSelection(.enabled)
                                                Spacer()
                                                Text(formatCurrency(item.net_cost ?? 0, currency: item.currency ?? cur))
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundStyle(WidgetPalette.inkSecondary)
                                            }
                                        }
                                    }
                                    .padding(7)
                                    .background(WidgetPalette.tintSurface, in: RoundedRectangle(cornerRadius: 7))
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                Rectangle().fill(WidgetPalette.hairline).frame(height: 1)
                creditBalanceSection(s, defaultCurrency: cur, fallbackNote: "")
            } else {
                let instanceKnown = s.vm_status != "UNKNOWN"
                let computeFree = instanceKnown && s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD"
                let diskTypes = s.disk_type.split(separator: ",")
                let diskKnown = s.disks_ok == true && s.disk_size_gb != nil && !diskTypes.isEmpty
                let diskFree = diskKnown &&
                    diskTypes.allSatisfy { $0 == "pd-standard" } && (s.disk_size_gb ?? 999) <= 30
                let addrKnown = s.addr_ok ?? s.addr_snap_ok ?? false

                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text("当月预计费用")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                    Spacer()
                    Text(s.est_total_gross_usd.map { String(format: "约 $%.2f", $0) } ?? "暂无法估算")
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(s.est_total_gross_usd == 0 ? WidgetPalette.safeTint : WidgetPalette.warnTint)
                }

                VStack(spacing: 5) {
                    billRow(
                        "服务器算力（微型机）",
                        !instanceKnown ? "暂不可用" : (computeFree ? "$0.00（免费）" : "按小时计费"),
                        good: computeFree
                    )
                    billRow(
                        "标准硬盘存储",
                        !diskKnown ? "暂不可用" : (diskFree ? "$0.00（免费）" : "注意超额"),
                        good: diskFree
                    )
                    let traffic = trafficMeta(s)
                    billRow(
                        traffic.title,
                        s.overage_usd.map { $0 <= 0.005 ? "$0.00" : String(format: "约 $%.2f", $0) } ?? "--",
                        good: traffic.good
                    )
                    billRow(
                        "公网 IP 地址",
                        s.est_ip_usd_so_far != nil && s.est_ip_usd_full_month != nil
                            ? String(format: "已计 $%.2f · 满月 $%.2f", s.est_ip_usd_so_far ?? 0, s.est_ip_usd_full_month ?? 0)
                            : "暂不可用",
                        good: s.est_ip_usd_so_far != nil && s.est_ip_usd_full_month != nil
                    )
                    billRow(
                        "闲置静态 IP",
                        addrKnown && s.est_unused_ip_usd_so_far != nil && s.est_unused_ip_usd_full_month != nil
                            ? ((s.est_unused_ip_usd_full_month ?? 0) <= 0 ? "无" : String(format: "已计 $%.2f", s.est_unused_ip_usd_so_far ?? 0))
                            : "暂不可用",
                        good: addrKnown && (s.est_unused_ip_usd_full_month ?? 1) == 0
                    )
                }

                let bqHint: String = {
                    if s.billing_status == "table_not_ready" { return "官方账单表待首次生成，当前先按公开价粗估。" }
                    if s.billing_status == "permission_denied" { return "暂缺账单读取权限，当前先按公开价粗估。" }
                    if s.billing_status == "error", let err = s.billing_error, !err.isEmpty { return "账单同步失败，已回退公开价粗估。" }
                    return "尚未开启官方实账同步，当前按公开价粗估。"
                }()
                Rectangle().fill(WidgetPalette.hairline).frame(height: 1)
                creditBalanceSection(s, defaultCurrency: s.billing_currency ?? "USD", fallbackNote: bqHint)
            }
        }
    }

    private func shortBaselineDate(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        if raw.count >= 10 {
            let mmdd = raw.dropFirst(5).prefix(5)
            return String(mmdd)
        }
        return raw
    }

    private func creditBalanceSection(_ s: VPSStatus, defaultCurrency: String, fallbackNote: String) -> some View {
        let creditsURL = s.billing_account.isEmpty
            ? "https://console.cloud.google.com/billing"
            : "https://console.cloud.google.com/billing/\(s.billing_account)/credits/all"
        let configured = s.credit_balance_configured == true && s.credit_balance_remaining != nil
        let balCur = (s.credit_balance_currency?.isEmpty == false ? s.credit_balance_currency! : defaultCurrency).uppercased()
        let isLive = s.credit_balance_mode == "bq_live"

        return VStack(alignment: .leading, spacing: 4) {
            if configured, let rem = s.credit_balance_remaining {
                let base = s.credit_balance_baseline ?? rem
                let consumed = s.credit_balance_consumed_since ?? 0
                let dateTag = shortBaselineDate(s.credit_balance_as_of)

                HStack(spacing: 6) {
                    Text("账户赠金余额")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                    Text(isLive ? "实时倒扣" : "静态基线")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(WidgetPalette.brandSoftBg, in: Capsule())
                        .foregroundStyle(WidgetPalette.brandBlue)
                    Spacer()
                    Text("约 \(formatCurrency(rem, currency: balCur))")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(rem > 0 ? WidgetPalette.brandBlue : WidgetPalette.warnTint)
                    Button("校准") {
                        store.promptCreditBalanceBaseline(
                            billingAccount: s.billing_account,
                            defaultCurrency: balCur,
                            currentRemaining: rem
                        )
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(WidgetPalette.inkSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(WidgetPalette.tintSurface, in: RoundedRectangle(cornerRadius: 5))

                    Button("核对 ↗") {
                        store.openURL(creditsURL)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(WidgetPalette.inkTertiary)
                }

                Text("基线 \(formatCurrency(base, currency: balCur))\(dateTag.isEmpty ? "" : "（\(dateTag)）") · 期间已扣 \(formatCurrency(consumed, currency: balCur))")
                    .font(.system(size: 10))
                    .foregroundStyle(WidgetPalette.inkTertiary)
                    .lineLimit(1)
            } else {
                HStack(spacing: 6) {
                    Text("账户赠金余额")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WidgetPalette.inkSecondary)
                    Spacer()
                    Button("填入余额") {
                        store.promptCreditBalanceBaseline(
                            billingAccount: s.billing_account,
                            defaultCurrency: balCur,
                            currentRemaining: nil
                        )
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WidgetPalette.brandBlue)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(WidgetPalette.brandSoftBg, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(WidgetPalette.brandSoftBorder, lineWidth: 0.8))

                    Button("官方查看 ↗") {
                        store.openURL(creditsURL)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(WidgetPalette.inkTertiary)
                }

                if !fallbackNote.isEmpty {
                    Text(fallbackNote)
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                        .lineLimit(2)
                } else if !s.credit_note.isEmpty {
                    Text("赠金备注：\(s.credit_note)")
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                        .lineLimit(2)
                } else {
                    Text("Google 暂未开放余额接口，填入后按官方账单自动倒扣")
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                        .lineLimit(2)
                }
            }
            if configured && !s.credit_note.isEmpty {
                Text("备注：\(s.credit_note)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(WidgetPalette.inkTertiary)
                    .lineLimit(1)
            }
        }
    }

    private func summaryMetric(_ title: String, _ value: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(WidgetPalette.inkSecondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
    }

    private func billRow(_ title: String, _ value: String, good: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(WidgetPalette.inkPrimary)
            Spacer()
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(good ? WidgetPalette.inkSecondary : WidgetPalette.warnTint)
        }
    }

    private func guardrailGrid(_ s: VPSStatus) -> some View {
        let diskTypes = s.disk_type.split(separator: ",")
        let allStandardDisk = !diskTypes.isEmpty && diskTypes.allSatisfy { $0 == "pd-standard" }
        let diskFree = s.disks_ok == true && s.disk_size_gb != nil && allStandardDisk && (s.disk_size_gb ?? 999) <= 30
        let addrKnown = s.addr_ok ?? s.addr_snap_ok ?? false
        let snapKnown = s.snap_ok ?? s.addr_snap_ok ?? false

        let vmOK: Bool? = s.vm_status == "UNKNOWN" ? nil : (s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD")
        let tierOK: Bool? = s.vm_status == "UNKNOWN" ? nil : (s.network_tier == "STANDARD" || (s.vm_status != "RUNNING" && s.network_tier == "NONE"))
        let addrOK: Bool? = addrKnown ? (s.unused_static_ip_count == 0) : nil
        let snapDiskOK: Bool? = (!snapKnown || s.disks_ok != true) ? nil : (diskFree && s.snapshot_count == 0)

        let allGuardrailsOK = (vmOK == true) && (tierOK == true) && (addrOK == true) && (snapDiskOK == true)
        let expanded = showGuardrailDetails || !allGuardrailsOK

        return cardBox {
            Button {
                showGuardrailDetails.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: allGuardrailsOK ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(allGuardrailsOK ? WidgetPalette.safeTint : WidgetPalette.warnTint)
                    Text("免费防扣费体检")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WidgetPalette.inkPrimary)
                    Spacer()
                    Text(allGuardrailsOK ? "4 项正常" : "需留意")
                        .font(.system(size: 10.5, weight: allGuardrailsOK ? .regular : .semibold))
                        .foregroundStyle(allGuardrailsOK ? WidgetPalette.inkSecondary : WidgetPalette.warnTint)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("核查区域/机型、网络层级、闲置 IP 与硬盘快照四项收费红线")

            if !expanded {
                Text("\(friendlyRegionName(s.region)) · 免费微型机 · 标准流量层 · 无额外收费项")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WidgetPalette.inkSecondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 7) {
                    tile(
                        "机房与机型",
                        "\(friendlyRegionName(s.region)) · 微型机\n\(s.zone) · \(s.machine_type)",
                        ok: vmOK
                    )
                    tile(
                        "网络层级",
                        s.network_tier == "STANDARD" ? "标准免费层\n前 200 GB 出站免费" : s.network_tier,
                        ok: tierOK
                    )
                    tile(
                        "静态 IP",
                        addrKnown ? "\(s.static_ip_count) 个在用 · \(s.unused_static_ip_count) 个闲置" : "查询失败",
                        ok: addrOK
                    )
                    tile(
                        "硬盘与快照",
                        "\(s.disk_size_gb.map(String.init) ?? "--") GB \(allStandardDisk ? "标准盘" : s.disk_type) · \(snapKnown ? String(s.snapshot_count) : "--") 个快照",
                        ok: snapDiskOK
                    )
                }

                if let mu = s.mem_used_mb, let mt = s.mem_total_mb, mt > 0 {
                    let pct = Int(round(Double(mu) / Double(mt) * 100))
                    let swapText = s.swap_used_mb.map { "虚拟内存 \($0) MB" } ?? "虚拟内存 --"
                    Text("服务器内存 \(pct)%（\(mu)/\(mt) MB）· \(swapText)")
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                } else {
                    Text("服务器内存 --")
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetPalette.inkTertiary)
                }
            }
        }
    }

    private func tile(_ title: String, _ value: String, ok: Bool?) -> some View {
        let icon = ok == nil ? "questionmark.circle.fill" : (ok == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        let color: Color = ok == nil ? WidgetPalette.warnTint : (ok == true ? WidgetPalette.safeTint : WidgetPalette.dangerTint)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(WidgetPalette.inkSecondary)
            }
            Text(value)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(WidgetPalette.inkPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .background(WidgetPalette.tintSurface, in: RoundedRectangle(cornerRadius: 8))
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
                    .foregroundStyle(WidgetPalette.warnTint)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 7) {
                actionButton("官方账单", systemImage: "doc.text.magnifyingglass") {
                    store.openURL(billingReportsURL)
                }
                actionButton("赠金明细", systemImage: "gift") {
                    store.openURL(billingCreditsURL)
                }
                actionButton("免费规则", systemImage: "icloud") {
                    store.openURL("https://cloud.google.com/free/docs/free-cloud-features#compute")
                }
            }

            HStack(spacing: 7) {
                Button {
                    store.openPanelViaTunnel()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                        Text(store.isOpeningPanel ? "正在连接..." : "打开管理后台")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .foregroundStyle(WidgetPalette.brandBlue)
                    .background(WidgetPalette.brandSoftBg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(WidgetPalette.brandSoftBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.isOpeningPanel)

                Button {
                    store.confirmAndToggleVM()
                } label: {
                    let title = !canToggle ? "状态未知" : (canStop ? "应急关机" : "启动服务器")
                    let fg: Color = canStop ? WidgetPalette.dangerTint : (canStart ? WidgetPalette.safeTint : WidgetPalette.inkTertiary)
                    let bg: Color = canStop ? WidgetPalette.dangerTint.opacity(0.06) : (canStart ? WidgetPalette.safeTint.opacity(0.10) : WidgetPalette.tintSurface)
                    let border: Color = canStop ? WidgetPalette.dangerTint.opacity(0.24) : (canStart ? WidgetPalette.safeTint.opacity(0.28) : WidgetPalette.cardBorder)
                    HStack(spacing: 5) {
                        Image(systemName: "power")
                            .font(.system(size: 11, weight: .medium))
                        Text(store.isMutatingVM ? "执行中..." : title)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .foregroundStyle(fg)
                    .background(bg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.isMutatingVM || !canToggle)
            }
        }
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.5)
            .foregroundStyle(WidgetPalette.inkSecondary)
            .background(WidgetPalette.cardBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(WidgetPalette.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func footerView(_ s: VPSStatus) -> some View {
        let shortTime = s.updated_at.count >= 16 ? String(s.updated_at.dropFirst(11).prefix(5)) : s.updated_at
        return HStack {
            Text("更新于 \(shortTime) · 每 15 分钟自动刷新")
                .font(.system(size: 10))
                .foregroundStyle(WidgetPalette.inkTertiary)
                .help("完整更新时间：\(s.updated_at)")
            Spacer()
            Button("退出") {
                store.cleanupTunnel()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10))
            .foregroundStyle(WidgetPalette.inkTertiary)
        }
    }

    private func cardBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(WidgetPalette.cardBg, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(WidgetPalette.cardBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.03), radius: 4, x: 0, y: 1)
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
    private var desiredHeight: CGFloat = 565

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private func preferredMaxHeight() -> CGFloat {
        let screenH = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.height ?? 800
        return min(760, max(500, floor(screenH - 72)))
    }

    private func clampedPopoverHeight() -> CGFloat {
        min(preferredMaxHeight(), max(420, desiredHeight))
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
        pop.contentSize = NSSize(width: 388, height: min(565, preferredMaxHeight()))
        self.popover = pop

        store.onStatusChange = { [weak self] in
            self?.updateStatusItemTitle()
        }
        store.onPinToggle = { [weak self] pinned in
            self?.handlePinChange(pinned: pinned)
        }
        store.onDesiredHeightChange = { [weak self] total in
            guard let self else { return }
            let clamped = min(self.preferredMaxHeight(), max(420, total))
            self.desiredHeight = clamped
            DispatchQueue.main.async { [weak self] in
                guard let self, let pop = self.popover else { return }
                if abs(pop.contentSize.height - clamped) > 2 {
                    pop.contentSize = NSSize(width: 388, height: clamped)
                }
            }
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
            store.loadCacheIfNewer()
            store.openTrigger += 1
            popover.contentSize = NSSize(width: 388, height: clampedPopoverHeight())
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
        store.loadCacheIfNewer()
        if floatingPanel == nil {
            let panelHeight = clampedPopoverHeight()
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 388, height: panelHeight),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.minSize = NSSize(width: 388, height: 420)
            panel.maxSize = NSSize(width: 388, height: 860)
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
        store.openTrigger += 1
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
