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

// MARK: - Billing Display Grouping

private struct BillingCategoryRow: Identifiable {
    let id: String
    let order: Int
    let title: String
    let subtitle: String
    let afterFree: Double
    let currency: String
}

// MARK: - SwiftUI Views

struct MonitorDashboardView: View {
    @ObservedObject var store: MonitorStore
    @State private var showErrorDetails: Bool = false
    @State private var showBillingBreakdown: Bool = false
    @State private var showRawSKUs: Bool = false
    @State private var showGuardrailDetails: Bool = false
    @State private var copiedIP: Bool = false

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
                            billingCard(s)
                            guardrailGrid(s)
                            actionsCard(s)
                        } else {
                            VStack(spacing: 10) {
                                ProgressView()
                                Text("正在拉取云端与节点实时数据...")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 240)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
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
                Divider()
                footerView(s)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 388)
        .frame(maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor).opacity(store.isPinned ? 0.96 : 1.0))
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

    private var headerView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("免费云节点监控")
                    .font(.system(size: 14, weight: .semibold))
                if let s = store.status {
                    HStack(spacing: 6) {
                        if s.vm_status == "UNKNOWN" {
                            Text("状态未知")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(friendlyRegionName(s.region))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if ["TERMINATED", "STOPPED", "STOPPING", "SUSPENDED"].contains(s.vm_status) {
                                Text("· 已关机")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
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
                                        (copiedIP ? Color.green : Color.secondary).opacity(0.13),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(copiedIP ? Color.green : Color.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("点击复制节点公网 IP（不在主界面明文显示，截图更安心）")
                            } else {
                                Text("· 无公网 IP")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Text("等待初始化")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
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
                    .foregroundStyle(store.isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(store.isRefreshing)
            .help("立即刷新状态并同步官方账单")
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
        let warnRatio = s.limit_gib > 0 ? min(1.0, max(0.0, s.warn_gib / s.limit_gib)) : 0.95
        let isWarn = s.warned == 1 || (displayUsed.map { s.warn_gib > 0 && $0 >= s.warn_gib } ?? false)
        let tripConfirmed = s.tripped == 1 && s.xui_active != nil
        let barColor: Color = displayUsed == nil ? .gray : (tripConfirmed || ratio >= 1.0 ? .red : (s.tripped == 1 || isWarn ? .orange : .green))
        let daysStr = String(format: "%.1f", s.days_until_utc_reset)

        return cardBox {
            HStack(spacing: 6) {
                Text("本月免费流量")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                if calActive {
                    Text("官方已校准")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.green)
                }
                Spacer()
                Text("\(s.month_utc) · 剩 \(daysStr) 天重置")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .help("按 Google Cloud 太平洋时间每月 1 号自动清零")
            }

            HStack(alignment: .lastTextBaseline, spacing: 5) {
                Text(displayUsed.map { String(format: "%.1f", $0) } ?? "--")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(String(format: "GB / %.0f GB", s.limit_gib))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(displayUsed.map { String(format: "剩余 %.1f GB", max(0.0, s.limit_gib - $0)) } ?? "剩余 --")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(displayUsed == nil ? "--" : String(format: "已用 %.1f%%", ratio * 100))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(barColor)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.16))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(barColor)
                        .frame(width: displayUsed == nil ? 0 : max(6, geo.size.width * ratio))
                    Rectangle()
                        .fill(Color.primary.opacity(0.28))
                        .frame(width: 1.5, height: 10)
                        .offset(x: max(0, geo.size.width * warnRatio - 0.75))
                }
            }
            .frame(height: 10)
            .help(String(format: "竖线位置为预警线（%.0f GB），满 %.0f GB 自动断流", s.warn_gib, s.limit_gib))

            if calActive {
                let exemptVal = s.exempt_hit_gib ?? 0.0
                let rawVal = rawUsed ?? 0.0
                let cutoff = s.calibration_cutoff_date ?? ""
                if let shared = s.shared_extra_gib, shared > 0 {
                    Text(String(format: "同账号他机共用 %.1f GB，已自动收紧安全额度（核准至 %@）", shared, cutoff))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                } else if exemptVal > 0 {
                    let capNote = s.calibration_capped == true ? " · 已达安全上限" : ""
                    Text(String(format: "已剔除 %.1f GB 免计费流量（总出站 %.1f GB · 核准至 %@）%@", exemptVal, rawVal, cutoff, capNote))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("已与官方账单核对一致（截至 \(cutoff)）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                if let otherPaid = s.other_paid_egress_gib, otherPaid > 0 {
                    Text(String(format: "另含 %.2f GB 非免费池流量（已单独剔除）", otherPaid))
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            } else if let status = s.calibration_status, status == "waiting_24h_settlement" {
                Text("按服务器实时统计，官方账单满 24 小时后自动核准")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else if let status = s.calibration_status, status == "waiting_billing_table" {
                Text("按服务器实时统计，待官方账单表就绪后自动核准")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else {
                Text(String(format: "达 %.0f GB 提醒 · 满 %.0f GB 自动断流防扣费", s.warn_gib, s.limit_gib))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 7) {
                let xui = xuiMeta(s)
                miniPill(xui.title, active: s.xui_active, critical: xui.critical)
                    .help("3X-UI 代理服务")
                miniPill(s.guard_active == true ? "防超额守护中" : (s.guard_active == false ? "守护未运行" : "守护未知"), active: s.guard_active)
                    .help("gcp-egress-guard 网卡守护")
                miniPill(s.state_ok == true ? "统计正常" : (s.state_ok == false ? "统计异常" : "统计未知"), active: s.state_ok)
                    .help("服务器流量计数状态")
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
                Text(useBQ ? "本月账单" : "本月费用估算")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(useBQ ? "官方实账" : "按公开价粗估")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background((useBQ ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
                    .foregroundStyle(useBQ ? Color.green : Color.secondary)
                Spacer()
                Text(useBQ ? "校准于 \(syncHHMM(s.billing_synced_at))" : "仅供参考")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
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

                HStack(alignment: .center, spacing: 8) {
                    Text("本月需自付")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isZeroNet {
                        Text("零现金支出")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.green)
                    }
                    Text(formatCurrency(net, currency: cur))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isZeroNet ? Color.green : Color.orange)
                }

                HStack(spacing: 0) {
                    summaryMetric("账面原价", formatCurrency(gross, currency: cur), tint: .primary)
                    Divider().frame(height: 26)
                    summaryMetric("免费已省", formatCurrency(freeCredit, currency: cur), tint: freeCredit < -threshold ? .green : .secondary)
                    Divider().frame(height: 26)
                    summaryMetric("赠金已抵", formatCurrency(promoAndOther, currency: cur), tint: promoAndOther < -threshold ? .green : .secondary)
                }
                .padding(.vertical, 7)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                if !categories.isEmpty {
                    Button {
                        showBillingBreakdown.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Text(showBillingBreakdown ? "收起费用构成" : "查看费用构成（\(categories.count) 项）")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.primary)
                            Image(systemName: showBillingBreakdown ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("算力 / 硬盘 / 流量")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)

                    if showBillingBreakdown {
                        VStack(spacing: 6) {
                            ForEach(categories) { cat in
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(cat.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.primary)
                                        Text(cat.subtitle)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if cat.afterFree <= threshold {
                                        Text("已全免 · \(formatCurrency(0, currency: cat.currency))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    } else if isZeroNet {
                                        Text("赠金抵扣 · \(formatCurrency(cat.afterFree, currency: cat.currency))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(formatCurrency(cat.afterFree, currency: cat.currency))
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            if let items = s.billing_sku_items, !items.isEmpty {
                                Divider().padding(.vertical, 2)
                                Button {
                                    showRawSKUs.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(showRawSKUs ? "隐藏原始英文 SKU 明细" : "查看原始英文 SKU 明细")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                        Image(systemName: showRawSKUs ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 8))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)

                                if showRawSKUs {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(items) { item in
                                            let desc = item.description ?? item.sku_id ?? "SKU"
                                            HStack(alignment: .top, spacing: 6) {
                                                Text(desc)
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .textSelection(.enabled)
                                                Spacer()
                                                Text(formatCurrency(item.net_cost ?? 0, currency: item.currency ?? cur))
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .padding(7)
                                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                if !s.credit_note.isEmpty {
                    Text("赠金备注：\(s.credit_note)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                let instanceKnown = s.vm_status != "UNKNOWN"
                let computeFree = instanceKnown && s.free_region_ok && s.machine_type == "e2-micro" && s.provisioning_model == "STANDARD"
                let diskTypes = s.disk_type.split(separator: ",")
                let diskKnown = s.disks_ok == true && s.disk_size_gb != nil && !diskTypes.isEmpty
                let diskFree = diskKnown &&
                    diskTypes.allSatisfy { $0 == "pd-standard" } && (s.disk_size_gb ?? 999) <= 30
                let addrKnown = s.addr_ok ?? s.addr_snap_ok ?? false

                HStack(alignment: .center, spacing: 8) {
                    Text("当月预计费用")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(s.est_total_gross_usd.map { String(format: "约 $%.2f", $0) } ?? "暂无法估算")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(s.est_total_gross_usd == 0 ? Color.green : Color.orange)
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
                Text(s.credit_note.isEmpty ? bqHint : "\(bqHint)赠金备注：\(s.credit_note)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func summaryMetric(_ title: String, _ value: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
    }

    private func billRow(_ title: String, _ value: String, good: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(good ? Color.secondary : Color.orange)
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
                        .foregroundStyle(allGuardrailsOK ? Color.green : Color.orange)
                    Text("免费防扣费体检")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(allGuardrailsOK ? "4 项全部正常" : "需留意")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((allGuardrailsOK ? Color.green : Color.orange).opacity(0.13), in: Capsule())
                        .foregroundStyle(allGuardrailsOK ? Color.green : Color.orange)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("核查区域/机型、网络层级、闲置 IP 与硬盘快照四项收费红线")

            if !expanded {
                Text("\(friendlyRegionName(s.region)) · 免费微型机 · 标准流量层 · 无额外收费项")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
                } else {
                    Text("服务器内存 --")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func tile(_ title: String, _ value: String, ok: Bool?) -> some View {
        let icon = ok == nil ? "questionmark.circle.fill" : (ok == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        let color: Color = ok == nil ? .orange : (ok == true ? .green : .red)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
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
                            .font(.system(size: 11))
                        Text(store.isOpeningPanel ? "正在连接..." : "打开管理后台")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(store.isOpeningPanel)

                Button {
                    store.confirmAndToggleVM()
                } label: {
                    let title = !canToggle ? "状态未知" : (canStop ? "应急关机" : "启动服务器")
                    let fg: Color = canStop ? .red : (canStart ? .green : .gray)
                    HStack(spacing: 5) {
                        Image(systemName: "power")
                            .font(.system(size: 11, weight: .medium))
                        Text(store.isMutatingVM ? "执行中..." : title)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(fg.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(fg)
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
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func footerView(_ s: VPSStatus) -> some View {
        let shortTime = s.updated_at.count >= 16 ? String(s.updated_at.dropFirst(11).prefix(5)) : s.updated_at
        return HStack {
            Text("更新于 \(shortTime) · 每 15 分钟自动刷新")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .help("完整更新时间：\(s.updated_at)")
            Spacer()
            Button("退出") {
                store.cleanupTunnel()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }

    private func cardBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.78), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.06), lineWidth: 1))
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
        return min(660, max(480, floor(screenH - 90)))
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
        pop.contentSize = NSSize(width: 388, height: preferredContentHeight())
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
            store.openTrigger += 1
            popover.contentSize = NSSize(width: 388, height: preferredContentHeight())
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
