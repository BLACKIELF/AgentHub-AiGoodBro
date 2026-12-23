import Cocoa
import Combine
import SwiftUI

enum WidgetLanguage: String, CaseIterable, Equatable {
    case zh
    case en

    static let storageKey = "CodexManagerNext.interfaceLanguage"

    static var automatic: WidgetLanguage {
        let identifier = TimeZone.current.identifier
        let chineseTimeZones: Set<String> = [
            "Asia/Shanghai",
            "Asia/Chongqing",
            "Asia/Harbin",
            "Asia/Urumqi",
            "Asia/Hong_Kong",
            "Asia/Macau",
            "Asia/Taipei",
        ]
        return chineseTimeZones.contains(identifier) ? .zh : .en
    }

    var isChinese: Bool { self == .zh }

    var locale: Locale { Locale(identifier: isChinese ? "zh_CN" : "en_US") }

    func dateTime(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(locale))
    }

    func tokens(_ value: Int64?) -> String {
        isChinese ? TokenFormatter.formatChineseTotal(value) : TokenFormatter.format(value)
    }

    static func storedOrAutomatic(defaults: UserDefaults = .standard) -> WidgetLanguage {
        guard let rawValue = defaults.string(forKey: storageKey),
            let language = WidgetLanguage(rawValue: rawValue)
        else { return .zh }
        return language
    }

    func persist(defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }

    func text(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }
}

private struct WidgetLanguageEnvironmentKey: EnvironmentKey {
    static var defaultValue: WidgetLanguage { .storedOrAutomatic() }
}

extension EnvironmentValues {
    var widgetLanguage: WidgetLanguage {
        get { self[WidgetLanguageEnvironmentKey.self] }
        set { self[WidgetLanguageEnvironmentKey.self] = newValue }
    }
}

enum WidgetThemeMode: String, CaseIterable, Equatable {
    case system
    case light
    case dark

    static let storageKey = "CodexManagerNext.interfaceThemeMode"

    static func storedOrDefault(defaults: UserDefaults = .standard) -> WidgetThemeMode {
        guard let rawValue = defaults.string(forKey: storageKey),
            let mode = WidgetThemeMode(rawValue: rawValue)
        else { return .dark }
        return mode
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    func persist(defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }

    func applyAppearance() {
        switch self {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum ParticleAnimationMode: String, CaseIterable, Equatable {
    case standard = "default"
    case powerSaving = "powerSaving"

    static let storageKey = "CodexManagerNext.particleAnimationMode"

    static func storedOrDefault(defaults: UserDefaults = .standard) -> ParticleAnimationMode {
        guard let rawValue = defaults.string(forKey: storageKey),
            let mode = ParticleAnimationMode(rawValue: rawValue)
        else { return .standard }
        return mode
    }

    func persist(defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

enum AccountMenuTransparency: String, CaseIterable, Equatable {
    case clear
    case standard
    case frosted

    static let storageKey = "CodexManagerNext.accountMenuTransparency"

    static func storedOrDefault(defaults: UserDefaults = .standard) -> AccountMenuTransparency {
        guard let rawValue = defaults.string(forKey: storageKey),
            let value = AccountMenuTransparency(rawValue: rawValue)
        else { return .standard }
        return value
    }

    func persist(defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

enum PaletteSelectionResult: Equatable {
    case selected
    case unavailable
}

enum AccountWorkspaceLayout: String, CaseIterable {
    case rows
    case cards

    static let storageKey = "CodexManagerNext.accountWorkspaceLayout"

    static func storedOrDefault(defaults: UserDefaults) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .rows
    }
}

enum WorkspaceDisplayMode: String, CaseIterable, Equatable {
    case professional
    case simple

    static let storageKey = "CodexManagerNext.workspaceDisplayMode"

    static func storedOrDefault(defaults: UserDefaults) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .professional
    }

    func title(_ language: WidgetLanguage) -> String {
        switch self {
        case .professional: language.text("专业", "Professional")
        case .simple: language.text("极简", "Simple")
        }
    }
}

enum SimpleWorkspacePreset: String, CaseIterable, Equatable {
    case overview
    case accountCards
    case custom

    static let storageKey = "CodexManagerNext.simpleWorkspacePreset"

    static func storedOrDefault(defaults: UserDefaults) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .overview
    }

    func title(_ language: WidgetLanguage) -> String {
        switch self {
        case .overview: language.text("总览", "Overview")
        case .accountCards: language.text("账号卡片", "Account cards")
        case .custom: language.text("自定义", "Custom")
        }
    }
}

struct PaletteFallbackNotice: Equatable {
    let unavailableID: String
}

final class AppSettings: ObservableObject {
    func migrateEmbeddedEdgeDockIfNeeded(from file: URL? = nil) {
        guard defaults.object(forKey: TokenMonitorEdgeDockPreferences.storageKey) == nil else { return }
        let source =
            file
            ?? DispatchParticipationPaths.supportDirectory()
            .appendingPathComponent("TokenMonitorDesktop/settings.json")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
            attributes[.type] as? FileAttributeType == .typeRegular,
            ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 2 * 1024 * 1024,
            let data = try? Data(contentsOf: source),
            let migrated = TokenMonitorEdgeDockPreferences.migratedEmbeddedSettings(data)
        else { return }
        edgeDock = migrated
    }

    @Published var statisticsEngine: StatisticsEngineChoice = .upstream {
        didSet { defaults.set(statisticsEngine.rawValue, forKey: StatisticsEngineChoice.storageKey) }
    }

    private static let keepMainWindowOnTopKey = "CodexManagerNext.keepMainWindowOnTop"
    private static let keepRunningWhenMainWindowClosedKey = "CodexManagerNext.keepRunningWhenMainWindowClosed"
    private static let visibleRuntimeScopesKey = "CodexManagerNext.visibleRuntimeScopes"
    private static let automaticUpdateChecksEnabledKey = "CodexManagerNext.update.autoCheckEnabled"
    private static let skippedUpdateVersionKey = "CodexManagerNext.update.skippedVersion"
    private static let paletteIDKey = "CodexManagerNext.paletteID"
    private static let simpleCustomShowPlatformOverviewKey = "CodexManagerNext.simpleCustomShowPlatformOverview"
    private static let simpleCustomShowMonitoredQuotaKey = "CodexManagerNext.simpleCustomShowMonitoredQuota"
    private static let simpleCustomShowCodexAccountsKey = "CodexManagerNext.simpleCustomShowCodexAccounts"
    private static let simpleCustomShowUsageAutomationKey = "CodexManagerNext.simpleCustomShowUsageAutomation"
    private static let localCLIHomeOrderKey = "CodexManagerNext.localCLIHomeOrder"

    private let defaults: UserDefaults
    let paletteCatalog: PaletteCatalog

    @Published var language: WidgetLanguage {
        didSet {
            language.persist(defaults: defaults)
        }
    }

    @Published var themeMode: WidgetThemeMode {
        didSet {
            themeMode.persist(defaults: defaults)
            themeMode.applyAppearance()
        }
    }

    @Published var particleAnimationMode: ParticleAnimationMode {
        didSet {
            particleAnimationMode.persist(defaults: defaults)
        }
    }

    @Published var usageTrendWindow: UsageTrendWindow {
        didSet {
            usageTrendWindow.persist(defaults: defaults)
        }
    }

    @Published var tokenUsageHomeRange: TokenUsageHomeRange {
        didSet { defaults.set(tokenUsageHomeRange.rawValue, forKey: TokenUsageHomeRange.storageKey) }
    }

    @Published var tokenUsageHomeCustomStart: Date {
        didSet { defaults.set(tokenUsageHomeCustomStart, forKey: TokenUsageHomeRange.customStartKey) }
    }

    @Published var homeDashboardPreferences: HomeDashboardPreferences {
        didSet { defaults.set(try? JSONEncoder().encode(homeDashboardPreferences), forKey: HomeDashboardPreferences.storageKey) }
    }

    @Published var accountMenuTransparency: AccountMenuTransparency {
        didSet {
            accountMenuTransparency.persist(defaults: defaults)
        }
    }

    @Published var workspaceGlass: WorkspaceGlassPreferences {
        didSet { defaults.set(try? JSONEncoder().encode(workspaceGlass), forKey: WorkspaceGlassPreferences.storageKey) }
    }

    @Published var homeModuleArrangement: WorkspaceModuleArrangement {
        didSet { defaults.set(try? JSONEncoder().encode(homeModuleArrangement), forKey: WorkspaceModuleArrangement.storageKey) }
    }

    @Published var agentNavigation: AgentNavigationState {
        didSet { defaults.set(agentNavigation.encoded(), forKey: AgentNavigationState.storageKey) }
    }

    @Published var accountAvatars: AccountAvatarTable {
        didSet { defaults.set(try? JSONEncoder().encode(accountAvatars), forKey: AccountAvatarTable.storageKey) }
    }

    @Published var floatingBubble: TokenMonitorFloatingBubblePreferences {
        didSet { defaults.set(try? JSONEncoder().encode(floatingBubble), forKey: TokenMonitorFloatingBubblePreferences.storageKey) }
    }

    @Published var edgeDock: TokenMonitorEdgeDockPreferences {
        didSet { defaults.set(try? JSONEncoder().encode(edgeDock.normalized()), forKey: TokenMonitorEdgeDockPreferences.storageKey) }
    }

    @Published var onboarding: WorkspaceOnboardingState {
        didSet { defaults.set(onboarding.encoded(), forKey: WorkspaceOnboardingState.storageKey) }
    }

    @Published var installationOnboarding: InstallationOnboardingState {
        didSet { installationOnboarding.save(to: defaults) }
    }

    @Published var appIconStyle: AppIconStyle {
        didSet {
            appIconStyle.persist(defaults: defaults)
            _ = appIconStyle.applyToRunningApp()
        }
    }

    let avatarAssetStore: AccountAvatarAssetStore

    @Published var accountWorkspaceLayout: AccountWorkspaceLayout {
        didSet { defaults.set(accountWorkspaceLayout.rawValue, forKey: AccountWorkspaceLayout.storageKey) }
    }

    @Published var pinnedAccountKey: String? {
        didSet { defaults.set(pinnedAccountKey, forKey: "CodexManagerNext.pinnedAccountKey") }
    }

    /// Cross-provider order for the draggable local CLI cards on Home. Unknown
    /// keys are retained until the next projection so a temporarily missing
    /// profile does not erase the user's chosen order.
    @Published var localCLIHomeOrder: [String] {
        didSet { defaults.set(localCLIHomeOrder, forKey: Self.localCLIHomeOrderKey) }
    }

    @Published var workspaceDisplayMode: WorkspaceDisplayMode {
        didSet { defaults.set(workspaceDisplayMode.rawValue, forKey: WorkspaceDisplayMode.storageKey) }
    }

    @Published var simpleWorkspacePreset: SimpleWorkspacePreset {
        didSet { defaults.set(simpleWorkspacePreset.rawValue, forKey: SimpleWorkspacePreset.storageKey) }
    }

    @Published var simpleCustomShowPlatformOverview: Bool {
        didSet { defaults.set(simpleCustomShowPlatformOverview, forKey: Self.simpleCustomShowPlatformOverviewKey) }
    }

    @Published var simpleCustomShowMonitoredQuota: Bool {
        didSet { defaults.set(simpleCustomShowMonitoredQuota, forKey: Self.simpleCustomShowMonitoredQuotaKey) }
    }

    @Published var simpleCustomShowCodexAccounts: Bool {
        didSet { defaults.set(simpleCustomShowCodexAccounts, forKey: Self.simpleCustomShowCodexAccountsKey) }
    }

    @Published var simpleCustomShowUsageAutomation: Bool {
        didSet { defaults.set(simpleCustomShowUsageAutomation, forKey: Self.simpleCustomShowUsageAutomationKey) }
    }

    var hasSimpleCustomModules: Bool {
        simpleCustomShowPlatformOverview
            || simpleCustomShowMonitoredQuota
            || simpleCustomShowCodexAccounts
            || simpleCustomShowUsageAutomation
    }

    func restoreSimpleCustomModules() {
        if !simpleCustomShowPlatformOverview { simpleCustomShowPlatformOverview = true }
        if !simpleCustomShowMonitoredQuota { simpleCustomShowMonitoredQuota = true }
        if !simpleCustomShowCodexAccounts { simpleCustomShowCodexAccounts = true }
        if !simpleCustomShowUsageAutomation { simpleCustomShowUsageAutomation = true }
    }

    @Published private(set) var paletteID: String
    @Published private(set) var paletteFallbackNotice: PaletteFallbackNotice?

    @Published var setupProgress: NextSetupProgress {
        didSet { setupProgress.save(to: defaults) }
    }

    @Published var keepMainWindowOnTop: Bool {
        didSet {
            defaults.set(keepMainWindowOnTop, forKey: Self.keepMainWindowOnTopKey)
        }
    }

    @Published var keepRunningWhenMainWindowClosed: Bool {
        didSet {
            defaults.set(keepRunningWhenMainWindowClosed, forKey: Self.keepRunningWhenMainWindowClosedKey)
        }
    }

    @Published var automaticUpdateChecksEnabled: Bool {
        didSet {
            defaults.set(automaticUpdateChecksEnabled, forKey: Self.automaticUpdateChecksEnabledKey)
        }
    }

    @Published private(set) var skippedUpdateVersion: String? {
        didSet {
            if let skippedUpdateVersion {
                defaults.set(skippedUpdateVersion, forKey: Self.skippedUpdateVersionKey)
            } else {
                defaults.removeObject(forKey: Self.skippedUpdateVersionKey)
            }
        }
    }

    @Published private(set) var visibleRuntimeScopes: [RuntimeScope] {
        didSet {
            defaults.set(visibleRuntimeScopes.map(\.runtimeId), forKey: Self.visibleRuntimeScopesKey)
        }
    }

    @Published private(set) var statusItemPreferences: StatusItemPreferences
    @Published private(set) var globalShortcut: GlobalShortcut?
    @Published private(set) var globalShortcutError: GlobalShortcutError?
    @Published private(set) var providerLaunchHistory: ProviderLaunchHistory {
        didSet {
            if let data = try? JSONEncoder().encode(providerLaunchHistory) {
                defaults.set(data, forKey: ProviderLaunchHistory.storageKey)
            }
        }
    }

    func applyProviderLaunchLibrary(_ library: ProviderLaunchLibrary) {
        var history = providerLaunchHistory
        if history.apply(library) { providerLaunchHistory = history }
    }

    func undoProviderLaunchLibrary() {
        guard providerLaunchHistory.previous != nil else { return }
        var history = providerLaunchHistory
        history.undo()
        providerLaunchHistory = history
    }

    @Published var resetCreditAutoPreferences: CodexResetCreditAutoPreferences {
        didSet {
            if let data = try? JSONEncoder().encode(resetCreditAutoPreferences) {
                defaults.set(data, forKey: CodexResetCreditAutoPreferences.storageKey)
            }
        }
    }

    /// Automatic grants reach the runtime only after their persisted bytes read back.
    @discardableResult
    func saveResetCreditAutoPreferences(_ preferences: CodexResetCreditAutoPreferences) -> Bool {
        guard preferences.isValid, let data = try? JSONEncoder().encode(preferences) else { return false }
        defaults.set(data, forKey: CodexResetCreditAutoPreferences.storageKey)
        guard defaults.synchronize(), defaults.data(forKey: CodexResetCreditAutoPreferences.storageKey) == data else { return false }
        if resetCreditAutoPreferences != preferences { resetCreditAutoPreferences = preferences }
        return true
    }

    @Published var edgeDockShortcutError: String?
    var edgeDockShortcutRetry: (() -> Void)?
    var globalShortcutRegistration: ((GlobalShortcut) -> Result<Void, GlobalShortcutRegistrationFailure>)?
    var globalShortcutUnregistration: (() -> Result<Void, GlobalShortcutRegistrationFailure>)?

    init(
        defaults: UserDefaults = .standard,
        paletteCatalog: PaletteCatalog = .loadFromMainBundle(),
        previewAvatarRoot: URL? = nil,
        installationContext: AppInstallationContext? = nil,
        hasExistingUser: Bool? = nil
    ) {
        let existingUser =
            hasExistingUser
            ?? PortableFirstRunPreferences.hasExistingUser(
                defaults: defaults,
                supportDirectory: defaults === UserDefaults.standard ? DispatchParticipationPaths.supportDirectory() : nil)
        PortableFirstRunPreferences.seedIfNeeded(defaults: defaults, existingUser: existingUser)
        self.defaults = defaults
        statisticsEngine = .stored(defaults: defaults)
        self.paletteCatalog = paletteCatalog
        setupProgress = .load(from: defaults)
        installationOnboarding = .load(from: defaults)
        let storedPaletteID = defaults.string(forKey: Self.paletteIDKey)
        let initialPaletteID =
            paletteCatalog.contains(PaletteCatalog.initialPaletteID)
            ? PaletteCatalog.initialPaletteID : PaletteCatalog.defaultPaletteID
        if let storedPaletteID, paletteCatalog.contains(storedPaletteID) {
            paletteID = storedPaletteID
            paletteFallbackNotice = nil
        } else if let storedPaletteID {
            paletteID = PaletteCatalog.defaultPaletteID
            paletteFallbackNotice = PaletteFallbackNotice(unavailableID: storedPaletteID)
            defaults.set(PaletteCatalog.defaultPaletteID, forKey: Self.paletteIDKey)
        } else {
            paletteID = initialPaletteID
            paletteFallbackNotice = nil
            defaults.set(initialPaletteID, forKey: Self.paletteIDKey)
        }
        language = WidgetLanguage.storedOrAutomatic(defaults: defaults)
        themeMode = WidgetThemeMode.storedOrDefault(defaults: defaults)
        particleAnimationMode = ParticleAnimationMode.storedOrDefault(defaults: defaults)
        usageTrendWindow = UsageTrendWindow.storedOrDefault(defaults: defaults)
        tokenUsageHomeRange = TokenUsageHomeRange.storedOrDefault(defaults: defaults)
        homeDashboardPreferences = HomeDashboardPreferences.load(defaults.data(forKey: HomeDashboardPreferences.storageKey))
        tokenUsageHomeCustomStart =
            (defaults.object(forKey: TokenUsageHomeRange.customStartKey) as? Date)
            ?? Calendar.current.date(byAdding: .day, value: -29, to: Date())
            ?? Date()
        accountMenuTransparency = AccountMenuTransparency.storedOrDefault(defaults: defaults)
        workspaceGlass = WorkspaceGlassPreferences.load(defaults.data(forKey: WorkspaceGlassPreferences.storageKey))
        homeModuleArrangement = WorkspaceModuleArrangement.load(defaults.data(forKey: WorkspaceModuleArrangement.storageKey))
        var navigationBackup: Data?
        agentNavigation = AgentNavigationState.load(defaults.data(forKey: AgentNavigationState.storageKey), backupRaw: &navigationBackup)
        if let navigationBackup {
            defaults.set(navigationBackup, forKey: AgentNavigationState.backupKey)
        }
        accountAvatars = AccountAvatarTable.load(defaults.data(forKey: AccountAvatarTable.storageKey))
        floatingBubble = TokenMonitorFloatingBubblePreferences.load(defaults.data(forKey: TokenMonitorFloatingBubblePreferences.storageKey))
        edgeDock = TokenMonitorEdgeDockPreferences.load(defaults.data(forKey: TokenMonitorEdgeDockPreferences.storageKey))
        var onboardingBackup: Data?
        let loadedOnboarding = WorkspaceOnboardingState.load(defaults.data(forKey: WorkspaceOnboardingState.storageKey), backupRaw: &onboardingBackup)
        onboarding = loadedOnboarding
        if let onboardingBackup {
            defaults.set(onboardingBackup, forKey: WorkspaceOnboardingState.backupKey)
        }
        appIconStyle = AppIconStyle.storedOrDefault(defaults: defaults)
        let avatarRoot =
            previewAvatarRoot
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AiGoodBro/avatars", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("AiGoodBro-avatars")
        avatarAssetStore = AccountAvatarAssetStore(root: avatarRoot)
        accountWorkspaceLayout = AccountWorkspaceLayout.storedOrDefault(defaults: defaults)
        let storedPinnedAccountKey = defaults.string(forKey: "CodexManagerNext.pinnedAccountKey")
        pinnedAccountKey = storedPinnedAccountKey
        localCLIHomeOrder = defaults.stringArray(forKey: Self.localCLIHomeOrderKey) ?? []
        workspaceDisplayMode =
            defaults.string(forKey: WorkspaceDisplayMode.storageKey).flatMap(WorkspaceDisplayMode.init(rawValue:))
            ?? (existingUser ? .professional : .simple)
        simpleWorkspacePreset = SimpleWorkspacePreset.storedOrDefault(defaults: defaults)
        simpleCustomShowPlatformOverview = Self.storedFlag(
            defaults: defaults, key: Self.simpleCustomShowPlatformOverviewKey, defaultValue: true)
        simpleCustomShowMonitoredQuota = Self.storedFlag(
            defaults: defaults, key: Self.simpleCustomShowMonitoredQuotaKey, defaultValue: true)
        simpleCustomShowCodexAccounts = Self.storedFlag(
            defaults: defaults, key: Self.simpleCustomShowCodexAccountsKey, defaultValue: true)
        simpleCustomShowUsageAutomation = Self.storedFlag(
            defaults: defaults, key: Self.simpleCustomShowUsageAutomationKey, defaultValue: true)
        keepMainWindowOnTop = defaults.bool(forKey: Self.keepMainWindowOnTopKey)
        if defaults.object(forKey: Self.keepRunningWhenMainWindowClosedKey) == nil {
            keepRunningWhenMainWindowClosed = true
        } else {
            keepRunningWhenMainWindowClosed = defaults.bool(forKey: Self.keepRunningWhenMainWindowClosedKey)
        }
        if defaults.object(forKey: Self.automaticUpdateChecksEnabledKey) == nil {
            automaticUpdateChecksEnabled = true
        } else {
            automaticUpdateChecksEnabled = defaults.bool(forKey: Self.automaticUpdateChecksEnabledKey)
        }
        skippedUpdateVersion = defaults.string(forKey: Self.skippedUpdateVersionKey)
        visibleRuntimeScopes = Self.storedVisibleRuntimeScopes(defaults: defaults)
        statusItemPreferences = StatusItemPreferencesStore.load(defaults: defaults)
        providerLaunchHistory = .load(defaults.data(forKey: ProviderLaunchHistory.storageKey))
        resetCreditAutoPreferences = CodexResetCreditAutoPreferences.load(defaults.object(forKey: CodexResetCreditAutoPreferences.storageKey))
        let storedShortcut = GlobalShortcut.load(defaults: defaults)
        if let storedShortcut, storedShortcut.validationError != nil {
            globalShortcut = .default
            GlobalShortcut.default.save(defaults: defaults)
        } else {
            globalShortcut = storedShortcut
        }
        globalShortcutError = nil
        let continuingFirstRun =
            defaults.bool(forKey: PortableFirstRunPreferences.appliedKey)
            && !loadedOnboarding.existingUserMigrated && loadedOnboarding.shouldPresent
        let existingOnboardingUser = existingUser && !continuingFirstRun
        onboarding.bootstrapIfNeeded(existingUser: existingOnboardingUser)
        defaults.set(onboarding.encoded(), forKey: WorkspaceOnboardingState.storageKey)
        if let installationContext {
            installationOnboarding.observe(installationContext, existingUser: existingOnboardingUser)
            installationOnboarding.save(to: defaults)
        }
        _ = appIconStyle.applyToRunningApp()
    }

    func avatarImage(for profileID: String) -> NSImage? {
        guard let assetID = accountAvatars.record(for: profileID).assetID else { return nil }
        return avatarAssetStore.load(assetID: assetID)
    }

    func setAvatar(_ record: AccountAvatarRecord, for profileID: String) {
        var table = accountAvatars
        table.set(record, for: profileID)
        if accountAvatars != table { accountAvatars = table }
    }

    @discardableResult
    func selectPalette(_ id: String) -> PaletteSelectionResult {
        guard paletteCatalog.contains(id) else {
            let notice = PaletteFallbackNotice(unavailableID: id)
            if paletteFallbackNotice != notice { paletteFallbackNotice = notice }
            return .unavailable
        }
        if paletteID != id { paletteID = id }
        if paletteFallbackNotice != nil { paletteFallbackNotice = nil }
        defaults.set(id, forKey: Self.paletteIDKey)
        return .selected
    }

    func resetPalette() {
        _ = selectPalette(
            paletteCatalog.contains(PaletteCatalog.initialPaletteID)
                ? PaletteCatalog.initialPaletteID : PaletteCatalog.defaultPaletteID)
    }

    func isRuntimeVisible(_ scope: RuntimeScope) -> Bool {
        visibleRuntimeScopes.contains(scope)
    }

    @discardableResult
    func setRuntime(_ scope: RuntimeScope, visible: Bool) -> Bool {
        if visible {
            guard !visibleRuntimeScopes.contains(scope) else { return true }
            visibleRuntimeScopes = Self.orderedRuntimeScopes(Set(visibleRuntimeScopes + [scope]))
            return true
        }
        guard visibleRuntimeScopes.count > 1 else {
            return false
        }
        guard visibleRuntimeScopes.contains(scope) else { return true }
        visibleRuntimeScopes = visibleRuntimeScopes.filter { $0 != scope }
        return true
    }

    private static func storedFlag(defaults: UserDefaults, key: String, defaultValue: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }

    private static func storedVisibleRuntimeScopes(defaults: UserDefaults) -> [RuntimeScope] {
        guard let identifiers = defaults.array(forKey: visibleRuntimeScopesKey) as? [String] else {
            return RuntimeScope.allCases
        }
        let scopes = identifiers.compactMap(RuntimeScope.storedIdentifier)
        let ordered = orderedRuntimeScopes(Set(scopes))
        return ordered.isEmpty ? RuntimeScope.allCases : ordered
    }

    private static func orderedRuntimeScopes(_ scopes: Set<RuntimeScope>) -> [RuntimeScope] {
        RuntimeScope.allCases.filter { scopes.contains($0) }
    }

    @discardableResult
    func updateStatusItemPreferences(
        _ mutation: (inout StatusItemPreferences) -> Void
    ) -> Result<Void, StatusItemPreferenceError> {
        var candidate = statusItemPreferences
        mutation(&candidate)
        if let error = candidate.validationError() {
            return .failure(error)
        }
        candidate = candidate.normalized()
        guard candidate != statusItemPreferences else {
            return .success(())
        }
        statusItemPreferences = candidate
        StatusItemPreferencesStore.save(candidate, defaults: defaults)
        return .success(())
    }

    func resetStatusItemPreferences() {
        StatusItemPreferencesStore.reset(defaults: defaults)
        if statusItemPreferences != .accountRing { statusItemPreferences = .accountRing }
    }

    @discardableResult
    func requestGlobalShortcut(_ shortcut: GlobalShortcut) -> Bool {
        if let current = globalShortcut, shortcut.matchesRegistration(of: current) {
            if current != shortcut { globalShortcut = shortcut }
            shortcut.save(defaults: defaults)
            if globalShortcutError != nil { globalShortcutError = nil }
            return true
        }
        if let error = shortcut.validationError {
            globalShortcutError = .invalid(error)
            return false
        }
        guard let result = globalShortcutRegistration?(shortcut) else {
            globalShortcutError = .registrationFailed
            return false
        }
        switch result {
        case .success:
            break
        case .failure(.occupied):
            globalShortcutError = .occupied
            return false
        case .failure(.failed):
            globalShortcutError = .registrationFailed
            return false
        }
        globalShortcut = shortcut
        shortcut.save(defaults: defaults)
        globalShortcutError = nil
        return true
    }

    func resetGlobalShortcut() {
        requestGlobalShortcut(.default)
    }

    func clearGlobalShortcut() {
        guard let globalShortcutUnregistration else {
            globalShortcutError = .unregistrationFailed
            return
        }
        guard case .success = globalShortcutUnregistration() else {
            globalShortcutError = .unregistrationFailed
            return
        }
        globalShortcut = nil
        GlobalShortcut.clear(defaults: defaults)
        globalShortcutError = nil
    }

    func handleInitialGlobalShortcutFailure(defaultRegistered: Bool) {
        if defaultRegistered {
            globalShortcut = .default
            globalShortcutError = .savedShortcutUnavailableUsingDefault
        } else {
            globalShortcut = nil
            globalShortcutError = .noShortcutAvailable
        }
    }

    func skipUpdateVersion(_ version: String) {
        if skippedUpdateVersion != version { skippedUpdateVersion = version }
    }

    func clearSkippedUpdateVersion() {
        if skippedUpdateVersion != nil { skippedUpdateVersion = nil }
    }
}
