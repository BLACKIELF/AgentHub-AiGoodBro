import AppKit
import Darwin
import Foundation

/// Owns the bundled upstream desktop runtime. Its renderer, layouts and tools
/// remain upstream code; the native workspace only controls its lifecycle.
@MainActor
final class TokenMonitorDesktopController: ObservableObject {
    static let shared = TokenMonitorDesktopController()

    enum Route: String, CaseIterable {
        case home, tool, status, device, model, project, session, limits, trends
        case dashboard, settings, menuBarSettings, floatingBubbleSettings

        var command: String {
            switch self {
            case .home: return "showHome"
            case .dashboard: return "showDashboard"
            case .settings, .menuBarSettings, .floatingBubbleSettings: return "showSettings"
            default: return "showView"
            }
        }

        var settingsSection: String? {
            switch self {
            case .menuBarSettings: return "menuBar"
            case .floatingBubbleSettings: return "floatingBubble"
            default: return nil
            }
        }
    }

    @Published private(set) var isReady = false
    @Published private(set) var hasVisibleTray = false
    struct AllTimeUsage: Equatable, Sendable {
        let totalTokens: Int64?
        let totalCostUSD: Double?
        var costIsPartial = false
    }

    /// One cached upstream reading, shared by the renderer and native rail.
    /// Status polling never starts collection or reads account credentials.
    struct TokenRate: Decodable, Equatable, Sendable {
        let mode: String
        let scope: String
        let burnPerMinute: Double
        let speedPerSecond: Double
        let sampledAt: Double
        let expiresAt: Double
        let idle: Bool
        let revision: Int64
        let contextKey: String
        var formattedValue: String? = nil

        var sampledDate: Date { Date(timeIntervalSince1970: sampledAt / 1_000) }
        func isIdle(at now: Date) -> Bool { idle || now.timeIntervalSince1970 * 1_000 >= sampledAt + 8_000 }
        func nextExpiry(at now: Date) -> Date {
            // A fleet's earliest device may expire before its newest sample.
            // The next status projects the remaining devices; do not infer a
            // fleet reset or repeatedly wake on that already passed boundary.
            let next =
                isIdle(at: now)
                ? sampledAt + 180_000
                : (now.timeIntervalSince1970 * 1_000 >= expiresAt ? sampledAt + 8_000 : expiresAt)
            return Date(timeIntervalSince1970: next / 1_000)
        }
    }

    @Published private(set) var allTimeUsage = AllTimeUsage(totalTokens: nil, totalCostUSD: nil)
    struct HomeUsage: Equatable, Sendable {
        enum Phase: Sendable { case pending, delayed, ready, unavailable }
        var phase: Phase = .pending
        var revision: String?
        var dashboardJSON: String?
    }
    @Published private(set) var homeUsage = HomeUsage()
    private var homeUsageRequestID: UUID?
    private var homeUsageScope: String?
    private var homeUsagePendingSince: TimeInterval?
    @Published private(set) var tokenRate: TokenRate?
    var totalCostUSD: Double? { allTimeUsage.totalCostUSD }
    @Published private(set) var lastError: String?
    var hostAction: (@MainActor (TokenMonitorHostRequest) async -> TokenMonitorHostReply)?
    private var process: Process?
    private var hostServer: TokenMonitorHostServer?
    private var starting: Task<Void, Error>?
    private var startingID: UUID?
    private var statusPolling: Task<Void, Never>?
    private var socketDirectory: URL?
    private var socketPath: String?
    private var isShuttingDown = false
    private let executableOverride: URL?
    private let supportDirectoryOverride: URL?
    private let startupAttempts: Int
    private let childExitGraceSeconds: Double
    private let homePendingLimitSeconds: Double

    init(
        executableOverride: URL? = nil,
        supportDirectoryOverride: URL? = nil,
        startupAttempts: Int = 100,
        childExitGraceSeconds: Double = 1,
        homePendingLimitSeconds: Double = 60
    ) {
        self.executableOverride = executableOverride
        self.supportDirectoryOverride = supportDirectoryOverride
        self.startupAttempts = startupAttempts
        self.childExitGraceSeconds = childExitGraceSeconds
        self.homePendingLimitSeconds = homePendingLimitSeconds.isFinite ? max(0, homePendingLimitSeconds) : 60
    }

    var isBundled: Bool { executableURL != nil }

    private var executableURL: URL? {
        if let executableOverride { return executableOverride }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AiGoodBro Token Core.app", isDirectory: true)
        guard let bundle = Bundle(url: helper), let executable = bundle.executableURL,
            executable.standardizedFileURL.path.hasPrefix(helper.standardizedFileURL.path + "/Contents/MacOS/"),
            FileManager.default.isExecutableFile(atPath: executable.path)
        else { return nil }
        return executable
    }

    func open(_ route: Route) {
        Task { await openAndWait(route) }
    }

    func startIfBundled() {
        guard isBundled else { return }
        Task {
            do { try await ensureStarted() } catch { recordFailure() }
        }
    }

    /// Read the same cached presentation/history as Token Monitor. The home
    /// view requests this only while visible; unchanged revisions transfer no
    /// history, and this route never triggers another local log scan.
    func refreshHomeUsage() async {
        guard homeUsageRequestID == nil, !isShuttingDown,
            isReady, let child = process, child.isRunning, let socketPath
        else { return }
        guard let scope = homeUsageScope else {
            if homeUsage.phase != .unavailable { homeUsage.phase = .unavailable }
            return
        }
        let requestID = UUID()
        homeUsageRequestID = requestID
        let revision = homeUsage.revision
        defer { if homeUsageRequestID == requestID { homeUsageRequestID = nil } }
        let result = try? await Task.detached(priority: .utility) {
            let reply = try DesktopSocket.request(
                DesktopRequest(cmd: "homeUsage", ifRevision: revision), path: socketPath, timeout: 18)
            guard reply.ok, let snapshot = reply.homeUsage else { throw DesktopError.invalidReply }
            if let json = snapshot.dashboardJSON { try Self.validateHomeDashboard(json) }
            return snapshot
        }.value
        guard !Task.isCancelled, homeUsageRequestID == requestID, process === child,
            child.isRunning, !isShuttingDown, scope == homeUsageScope
        else { return }
        guard let result else {
            if homeUsage.phase != .unavailable { homeUsage.phase = .unavailable }
            return
        }
        guard result.scopeKey == scope else {
            homeUsagePendingSince = nil
            let unavailable = HomeUsage(phase: .unavailable)
            if homeUsage != unavailable { homeUsage = unavailable }
            return
        }
        if result.pending == true {
            let now = ProcessInfo.processInfo.systemUptime
            if homeUsagePendingSince == nil { homeUsagePendingSince = now }
            let nextPhase: HomeUsage.Phase = now - (homeUsagePendingSince ?? now) >= homePendingLimitSeconds ? .delayed : .pending
            if homeUsage.phase != nextPhase { homeUsage.phase = nextPhase }
        } else if result.unchanged == true, result.revision == homeUsage.revision, homeUsage.dashboardJSON != nil {
            homeUsagePendingSince = nil
            if homeUsage.phase != .ready { homeUsage.phase = .ready }
        } else if let nextRevision = result.revision, nextRevision.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
            let json = result.dashboardJSON
        {
            homeUsagePendingSince = nil
            let next = HomeUsage(phase: .ready, revision: nextRevision, dashboardJSON: json)
            if next != homeUsage { homeUsage = next }
        } else {
            if homeUsage.phase != .unavailable { homeUsage.phase = .unavailable }
        }
    }

    nonisolated static func validateHomeDashboard(_ json: String) throws {
        guard json.utf8.count <= 8 * 1024 * 1024, let data = json.data(using: .utf8) else { throw DesktopError.invalidReply }
        let value = try JSONDecoder().decode(TokenMonitorJSON.self, from: data)
        try value.validate()
        guard value["schemaVersion"]?.double == 1,
            value["authority"]?.string == "token-monitor-desktop",
            value["payload"]?["aggregate"]?["history"]?.object != nil
        else { throw DesktopError.invalidReply }
    }

    private func openAndWait(_ route: Route) async {
        do {
            try await ensureStarted()
            guard !isShuttingDown, !Task.isCancelled, let child = process, let socketPath else { return }
            let request = DesktopRequest(cmd: route.command, view: route.command == "showView" ? route.rawValue : nil, section: route.settingsSection)
            let reply = try? await Task.detached(priority: .userInitiated) {
                try DesktopSocket.request(request, path: socketPath)
            }.value
            guard !Task.isCancelled, !isShuttingDown, process === child, self.socketPath == socketPath else { return }
            guard reply?.ok == true else { throw DesktopError.unavailable }
            if lastError != nil { lastError = nil }
        } catch {
            guard !isShuttingDown, !Task.isCancelled else { return }
            if isReady { isReady = false }
            if hasVisibleTray { hasVisibleTray = false }
            recordFailure()
        }
    }

    private func ensureStarted() async throws {
        guard !isShuttingDown else { throw DesktopError.unavailable }
        if let starting { return try await starting.value }
        if isReady, process?.isRunning == true { return }
        let id = UUID()
        let task = Task { @MainActor in try await startOrRecover() }
        starting = task
        startingID = id
        defer {
            if startingID == id {
                starting = nil
                startingID = nil
            }
        }
        try await task.value
    }

    private func startOrRecover() async throws {
        try Task.checkCancellation()
        guard !isShuttingDown else { throw DesktopError.unavailable }
        if let child = process, child.isRunning {
            if let socketPath {
                let reply = try? await Task.detached {
                    try DesktopSocket.request(DesktopRequest(cmd: "status"), path: socketPath, timeout: 0.4)
                }.value
                try Task.checkCancellation()
                guard !isShuttingDown else { throw DesktopError.unavailable }
                if process === child, child.isRunning, reply?.ok == true, reply?.ready == true {
                    isReady = true
                    hasVisibleTray = reply?.trayVisible == true
                    updateAllTimeUsage(reply)
                    lastError = nil
                    startStatusPolling(path: socketPath, child: child)
                    return
                }
            }
            guard await stopOwnedChild(child) else { throw DesktopError.unavailable }
        }
        try Task.checkCancellation()
        guard !isShuttingDown else { throw DesktopError.unavailable }
        try await launchAndWait()
    }

    private func stopOwnedChild(_ child: Process) async -> Bool {
        statusPolling?.cancel()
        statusPolling = nil
        isReady = false
        hasVisibleTray = false
        updateAllTimeUsage(nil)
        if child.isRunning, process === child, let socketPath {
            _ = try? await Task.detached {
                try DesktopSocket.request(DesktopRequest(cmd: "quit"), path: socketPath, timeout: 0.4)
            }.value
        }
        if !(await waitForExit(child, seconds: childExitGraceSeconds)), child.isRunning {
            child.terminate()
        }
        guard await waitForExit(child, seconds: childExitGraceSeconds) else { return false }
        if process === child {
            process = nil
            cleanupSocketDirectory()
        }
        return true
    }

    private func waitForExit(_ child: Process, seconds: Double) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while child.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            await Task.detached { try? await Task.sleep(nanoseconds: 50_000_000) }.value
        }
        return !child.isRunning
    }

    func processDidTerminate(_ child: Process) {
        guard process === child else { return }
        isReady = false
        hasVisibleTray = false
        updateAllTimeUsage(nil)
        statusPolling?.cancel()
        statusPolling = nil
        process = nil
        cleanupSocketDirectory()
        recordFailure()
    }

    private func launchAndWait() async throws {
        try Task.checkCancellation()
        guard !isShuttingDown else { throw DesktopError.unavailable }
        guard let executableURL else { throw DesktopError.unavailable }
        let manager = FileManager.default
        cleanupSocketDirectory()
        let support = (supportDirectoryOverride ?? DispatchParticipationPaths.supportDirectory())
            .appendingPathComponent("TokenMonitorDesktop", isDirectory: true)
        let shared = support.appendingPathComponent("shared", isDirectory: true)
        for directory in [support, shared] {
            var before = stat()
            if lstat(directory.path, &before) == 0 {
                guard before.st_mode & S_IFMT == S_IFDIR, before.st_uid == getuid() else { throw DesktopError.unavailable }
            } else if errno != ENOENT {
                throw DesktopError.unavailable
            }
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var after = stat()
            guard lstat(directory.path, &after) == 0, after.st_mode & S_IFMT == S_IFDIR,
                after.st_uid == getuid()
            else { throw DesktopError.unavailable }
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }

        let idURL = support.appendingPathComponent("device-id")
        let existingID = try? String(contentsOf: idURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceID = existingID.flatMap { UUID(uuidString: $0)?.uuidString } ?? UUID().uuidString
        if existingID != deviceID {
            try deviceID.write(to: idURL, atomically: true, encoding: .utf8)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: idURL.path)
        }

        let ipc = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("agb-tm-\(getuid())-\(UUID().uuidString.prefix(12))", isDirectory: true)
        let path = ipc.appendingPathComponent("control.sock").path
        guard path.utf8.count < 104 else { throw DesktopError.unavailable }
        try manager.createDirectory(at: ipc, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        socketDirectory = ipc
        socketPath = path
        let hostPath = ipc.appendingPathComponent("host.sock").path
        do {
            hostServer = try TokenMonitorHostServer(path: hostPath) { [weak self] request in
                guard let self, self.process?.isRunning == true, let action = self.hostAction else {
                    return .failure(request.id, "host-unavailable")
                }
                return await action(request)
            }
        } catch {
            cleanupSocketDirectory()
            throw DesktopError.unavailable
        }

        let child = Process()
        child.executableURL = executableURL
        var environment = ProcessInfo.processInfo.environment
        // Electron must not inherit a developer terminal's Node startup hooks.
        for key in ["NODE_OPTIONS", "NODE_PATH", "ELECTRON_RUN_AS_NODE"] { environment.removeValue(forKey: key) }
        environment["AIGOODBRO_TOKEN_MONITOR_EMBEDDED"] = "1"
        environment["AIGOODBRO_TOKEN_MONITOR_USER_DATA"] = support.path
        environment["AIGOODBRO_TOKEN_MONITOR_SOCKET"] = path
        environment["AIGOODBRO_TOKEN_MONITOR_HOST_SOCKET"] = hostPath
        environment["TOKEN_MONITOR_SHARED_DIR"] = shared.path
        environment["TOKEN_MONITOR_DEVICE_ID"] = "aigoodbro-" + deviceID.lowercased()
        environment["AIGOODBRO_TOKEN_MONITOR_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        environment["AIGOODBRO_TOKEN_MONITOR_LANGUAGE"] = WidgetLanguage.storedOrAutomatic().isChinese ? "zh-CN" : "en"
        child.environment = environment
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] child in
            Task { @MainActor [weak self] in
                self?.processDidTerminate(child)
            }
        }
        process = child
        do { try child.run() } catch {
            process = nil
            cleanupSocketDirectory()
            throw DesktopError.unavailable
        }

        do {
            for _ in 0..<startupAttempts {
                try Task.checkCancellation()
                guard !isShuttingDown, child.isRunning else { throw DesktopError.unavailable }
                if manager.fileExists(atPath: path) {
                    let response = try? await Task.detached {
                        try DesktopSocket.request(DesktopRequest(cmd: "status"), path: path, timeout: 0.3)
                    }.value
                    try Task.checkCancellation()
                    guard !isShuttingDown, process === child, child.isRunning else { throw DesktopError.unavailable }
                    if response?.ok == true, response?.ready == true {
                        isReady = true
                        hasVisibleTray = response?.trayVisible == true
                        updateAllTimeUsage(response)
                        lastError = nil
                        startStatusPolling(path: path, child: child)
                        return
                    }
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            throw DesktopError.unavailable
        } catch {
            // Cleanup waits asynchronously so a failed launch cannot block the app's main actor.
            _ = await stopOwnedChild(child)
            throw error
        }
    }

    /// The user has confirmed a forced app exit. Do not wait for a possibly
    /// blocked socket before stopping this controller's own helper.
    func forceStopForConfirmedTermination() {
        isShuttingDown = true
        starting?.cancel()
        starting = nil
        startingID = nil
        statusPolling?.cancel()
        statusPolling = nil
        hostAction = nil
        if let child = process, child.isRunning, child.processIdentifier > 1 {
            _ = Darwin.kill(child.processIdentifier, SIGKILL)
        }
    }

    func shutdown() {
        isShuttingDown = true
        starting?.cancel()
        starting = nil
        startingID = nil
        statusPolling?.cancel()
        statusPolling = nil
        if let socketPath {
            _ = try? DesktopSocket.request(DesktopRequest(cmd: "quit"), path: socketPath, timeout: 0.4)
        }
        // Let upstream persist settings and stop collectors before terminating
        // an unresponsive child. Only the process owned by this host is touched.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while process?.isRunning == true, ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        if let process, process.isRunning { process.terminate() }
        process = nil
        isReady = false
        hasVisibleTray = false
        updateAllTimeUsage(nil)
        cleanupSocketDirectory()
    }

    private func startStatusPolling(path: String, child: Process) {
        statusPolling?.cancel()
        statusPolling = Task { @MainActor [weak self] in
            var missed = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.process === child, child.isRunning else { return }
                let reply = try? await Task.detached {
                    try DesktopSocket.request(DesktopRequest(cmd: "status"), path: path, timeout: 1)
                }.value
                guard !Task.isCancelled, self.process === child, child.isRunning, !self.isShuttingDown else { return }
                if reply?.ok == true, reply?.ready == true {
                    missed = 0
                    if !self.isReady { self.isReady = true }
                    let trayVisible = reply?.trayVisible == true
                    if self.hasVisibleTray != trayVisible { self.hasVisibleTray = trayVisible }
                    self.updateAllTimeUsage(reply)
                } else {
                    self.updateTokenRate(nil)
                    missed += 1
                    if missed >= 3 {
                        if self.isReady { self.isReady = false }
                        if self.hasVisibleTray { self.hasVisibleTray = false }
                        self.updateAllTimeUsage(nil)
                    }
                }
            }
        }
    }

    private func cleanupSocketDirectory() {
        hostServer?.stop()
        hostServer = nil
        guard let directory = socketDirectory else { return }
        // Only this launch's randomly named, private IPC directory is owned here.
        try? FileManager.default.removeItem(at: directory)
        socketDirectory = nil
        socketPath = nil
    }

    private func recordFailure() {
        guard !isShuttingDown, !Task.isCancelled else { return }
        updateAllTimeUsage(nil)
        lastError = WidgetLanguage.storedOrAutomatic().text("无法打开用量界面，请重试。", "Unable to open usage. Please try again.")
    }

    nonisolated static func validatedTotalCostUSD(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    nonisolated static func validatedAllTimeUsage(tokens: Int64?, costUSD: Double?) -> AllTimeUsage {
        // The desktop JSON producer uses JavaScript numbers. Refuse rounded
        // integers before serializing whole-token counts to WebKit as strings.
        let safeTokens = tokens.flatMap { $0 >= 0 && $0 <= 9_007_199_254_740_991 ? $0 : nil }
        return AllTimeUsage(totalTokens: safeTokens, totalCostUSD: validatedTotalCostUSD(costUSD))
    }

    private func updateAllTimeUsage(_ reply: DesktopReply?) {
        var next = Self.validatedAllTimeUsage(tokens: reply?.allTimeTokens, costUSD: reply?.allTimeCostUsd)
        next.costIsPartial = reply?.allTimeCostPartial == true
        if allTimeUsage != next { allTimeUsage = next }
        let scope = reply?.homeUsageScope.flatMap {
            $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil ? $0 : nil
        }
        if homeUsageScope != scope {
            homeUsageScope = scope
            homeUsageRequestID = nil
            homeUsagePendingSince = nil
            homeUsage = HomeUsage()
        }
        if reply == nil || scope == nil {
            homeUsageRequestID = nil
            homeUsagePendingSince = nil
            let unavailable = HomeUsage(phase: .unavailable)
            if homeUsage != unavailable { homeUsage = unavailable }
        }
        updateTokenRate(reply?.tokenRate)
    }

    nonisolated static func validatedTokenRate(_ value: TokenRate?, previous: TokenRate? = nil, now: Date = Date()) -> TokenRate? {
        guard let value, ["burn", "speed"].contains(value.mode), ["all", "local"].contains(value.scope),
            value.burnPerMinute.isFinite, value.burnPerMinute >= 0,
            value.speedPerSecond.isFinite, value.speedPerSecond >= 0,
            value.sampledAt.isFinite, value.sampledAt > 0, value.sampledAt <= 9_007_199_254_740_991,
            value.expiresAt.isFinite, value.expiresAt > value.sampledAt,
            value.expiresAt <= value.sampledAt + (value.idle ? 180_000 : 8_000),
            !value.idle || value.expiresAt == value.sampledAt + 180_000,
            value.revision >= 0, value.revision <= 9_007_199_254_740_991,
            isSafeTokenRateDisplayValue(value.formattedValue),
            !value.contextKey.isEmpty, value.contextKey.utf8.count <= 128,
            value.contextKey.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })
        else { return nil }
        if let previous, previous.contextKey == value.contextKey,
            value.revision < previous.revision || value.sampledAt < previous.sampledAt
        {
            return validatedTokenRate(previous, now: now)
        }
        let age = now.timeIntervalSince(value.sampledDate)
        guard age.isFinite, age >= 0, age < 180, !value.idle || age >= 8 else { return nil }
        return value
    }

    nonisolated static func isSafeTokenRateDisplayValue(_ value: String?) -> Bool {
        guard let value, !value.isEmpty, value.count <= 32 else { return false }
        return value.range(
            of: #"^(?:<0\.1|[0-9]+(?:[.,][0-9]+)?(?:K|M|B|万|萬|亿|億|만|억)?)$"#,
            options: .regularExpression) == value.startIndex..<value.endIndex
    }

    private func updateTokenRate(_ value: TokenRate?) {
        let next = Self.validatedTokenRate(value, previous: tokenRate)
        if tokenRate != next { tokenRate = next }
    }
}

private enum DesktopError: Error { case unavailable, invalidReply }

private struct DesktopRequest: Encodable, Sendable {
    let id = UUID().uuidString
    let cmd: String
    var view: String? = nil
    var section: String? = nil
    var ifRevision: String? = nil
}

private struct DesktopHomeUsageReply: Decodable, Sendable {
    let scopeKey: String?
    let pending: Bool?
    let unchanged: Bool?
    let revision: String?
    let dashboardJSON: String?
}

private struct DesktopReply: Decodable, Sendable {
    let id: String
    let ok: Bool
    let ready: Bool?
    let trayVisible: Bool?
    let allTimeTokens: Int64?
    let allTimeCostUsd: Double?
    let allTimeCostPartial: Bool?
    let tokenRate: TokenMonitorDesktopController.TokenRate?
    let homeUsage: DesktopHomeUsageReply?
    let homeUsageScope: String?

    enum CodingKeys: String, CodingKey { case id, ok, ready, trayVisible, allTimeTokens, allTimeCostUsd, allTimeCostPartial, tokenRate, homeUsage, homeUsageScope }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        ok = try values.decode(Bool.self, forKey: .ok)
        ready = try values.decodeIfPresent(Bool.self, forKey: .ready)
        trayVisible = try values.decodeIfPresent(Bool.self, forKey: .trayVisible)
        allTimeTokens = try values.decodeIfPresent(Int64.self, forKey: .allTimeTokens)
        allTimeCostUsd = try values.decodeIfPresent(Double.self, forKey: .allTimeCostUsd)
        allTimeCostPartial = try? values.decodeIfPresent(Bool.self, forKey: .allTimeCostPartial)
        // A malformed additive rate must not discard the atomic totals or
        // interfere with existing helper readiness and lifecycle behavior.
        tokenRate = try? values.decode(TokenMonitorDesktopController.TokenRate.self, forKey: .tokenRate)
        homeUsage = try? values.decode(DesktopHomeUsageReply.self, forKey: .homeUsage)
        homeUsageScope = try? values.decode(String.self, forKey: .homeUsageScope)
    }
}

private enum DesktopSocket {
    static func request(_ request: DesktopRequest, path: String, timeout: Double = 2) throws -> DesktopReply {
        guard path.utf8.count < 104, timeout.isFinite, timeout > 0 else { throw DesktopError.unavailable }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        guard deadline.isFinite else { throw DesktopError.unavailable }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw DesktopError.unavailable }
        defer { Darwin.close(descriptor) }
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { throw DesktopError.unavailable }
        var one: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw DesktopError.unavailable }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            target.initializeMemory(as: UInt8.self, repeating: 0)
            target.copyBytes(from: Array(path.utf8) + [0])
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected != 0 {
            guard [EINPROGRESS, EALREADY, EWOULDBLOCK, EINTR].contains(errno) else { throw DesktopError.unavailable }
            try waitUntilReady(descriptor, events: Int16(POLLOUT), deadline: deadline)
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { throw DesktopError.unavailable }
        }
        var payload = try JSONEncoder().encode(request)
        payload.append(10)
        try payload.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try waitUntilReady(descriptor, events: Int16(POLLOUT), deadline: deadline)
                let sent = Darwin.send(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if sent < 0, errno == EINTR || errno == EWOULDBLOCK { continue }
                guard sent > 0 else { throw DesktopError.unavailable }
                offset += sent
            }
        }
        var received = Data()
        let maximumBytes = request.cmd == "homeUsage" ? 18 * 1024 * 1024 : 16_384
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while received.count < maximumBytes {
            try waitUntilReady(descriptor, events: Int16(POLLIN), deadline: deadline)
            let count = Darwin.recv(descriptor, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR || errno == EWOULDBLOCK { continue }
            guard count > 0 else { throw DesktopError.unavailable }
            let offset = received.endIndex
            received.append(contentsOf: buffer.prefix(count))
            if let newline = received[offset...].firstIndex(of: 10) {
                guard newline < maximumBytes else { throw DesktopError.invalidReply }
                let reply = try JSONDecoder().decode(DesktopReply.self, from: received.prefix(upTo: newline))
                guard reply.id == request.id else { throw DesktopError.invalidReply }
                return reply
            }
        }
        throw DesktopError.invalidReply
    }

    /// One monotonic budget covers connect, every partial write and every
    /// partial reply. Per-operation timeouts alone let a slow peer extend it.
    private static func waitUntilReady(_ descriptor: Int32, events: Int16, deadline: TimeInterval) throws {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw DesktopError.unavailable }
            var item = pollfd(fd: descriptor, events: events, revents: 0)
            let milliseconds = Int32(min(Double(Int32.max), ceil(remaining * 1_000)))
            let result = Darwin.poll(&item, 1, milliseconds)
            if result < 0, errno == EINTR { continue }
            guard result >= 0, item.revents & Int16(POLLNVAL) == 0 else { throw DesktopError.unavailable }
            if result > 0 { return }
        }
    }
}
