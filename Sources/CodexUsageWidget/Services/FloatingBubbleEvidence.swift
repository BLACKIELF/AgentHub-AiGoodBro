import Foundation

@MainActor
enum FloatingBubbleEvidence {
    static func make(store: UsageStore, localAccounts: LocalCLIAccountStore, language: WidgetLanguage) -> [TokenMonitorFloatingBubbleAccount] {
        let now = Date()
        let managedKeys = Set(store.profiles.filter { !$0.isSystemProfile }.map(\.recordedAccountKey))
        var sources = store.profiles.filter { !$0.isSystemProfile || !managedKeys.contains($0.recordedAccountKey) }.map { profile in
            let snapshot = profile.lastSnapshot
            let failedSinceRead = profile.lastQuotaReadFailureAt.map { $0 >= (snapshot?.fetchedAt ?? .distantPast) } ?? false
            let invalidated = failedSinceRead && profile.lastQuotaReadFailureReason == "oauth-invalidated"
            let loggedIn = snapshot?.quotaReadSucceeded == true && !invalidated
            let stale = failedSinceRead || snapshot.map { now.timeIntervalSince($0.fetchedAt) > 300 } == true
            var metrics: [TokenMonitorFloatingBubbleMetric] = []
            let windows: [(String, String, CodexQuotaWindowSnapshot?)] =
                profile.isProPlan
                ? [("seven-day", language.text("每周额度", "Weekly quota"), snapshot?.sevenDay)]
                : [
                    ("five-hour", language.text("五小时额度", "5-hour quota"), snapshot?.fiveHour),
                    ("seven-day", language.text("每周额度", "Weekly quota"), snapshot?.sevenDay),
                    ("monthly", language.text("每月额度", "Monthly quota"), snapshot?.monthly),
                ]
            for (id, name, window) in windows {
                if window == nil && !profile.isProPlan { continue }
                let valid = window.map { $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) } ?? false
                metrics.append(
                    TokenMonitorFloatingBubbleMetric(
                        id: id, name: name, sourceID: "codex:\(profile.id):\(id)",
                        fetchedAt: snapshot?.fetchedAt,
                        isStale: stale || window?.resetsAt.map { $0 <= now } == true, isAvailable: loggedIn,
                        value: valid ? .percentRemaining(100 - (window?.usedPercent ?? 0)) : .unknown,
                        resetLabel: window?.resetsAt.map { language.dateTime($0) } ?? "—"))
            }
            return TokenMonitorFloatingBubbleAccount(
                providerID: AgentNavCatalog.codexID, providerName: "Codex",
                accountID: profile.id, accountName: AccountDisplay.numberedName(profile, allProfiles: store.profiles),
                isLoggedIn: loggedIn, metrics: metrics, proSevenDayOnly: profile.isProPlan,
                edgeDockPrimaryMetricID: TokenMonitorEdgeDockProjection.codexPrimaryMetricID(
                    plan: snapshot?.planType, readSucceeded: snapshot?.quotaReadSucceeded == true))
        }
        for profile in localAccounts.profiles {
            guard let provider = AgentNavCatalog.workspaceProviders.first(where: { $0.localKind == profile.kind }) else { continue }
            let quota = localAccounts.quotas[profile.id]
            let stale = localAccounts.stale.contains(profile.id) || quota.map { now.timeIntervalSince($0.fetchedAt) > 300 } == true
            let groups =
                profile.kind == .antigravity
                ? TokenMonitorAntigravityQuota.make(quota, accountID: profile.id, stale: stale, language: language, now: now) : nil
            let loggedIn = profile.kind == .antigravity ? groups != nil : quota?.state == .available && quota?.identityFingerprint != nil
            var metrics =
                groups.map { $0.models + $0.windows }
                ?? (quota?.windows ?? []).map { window in
                    let valid = window.usedPercent.isFinite && (0...100).contains(window.usedPercent)
                    let expired = provider.id == "grok" && window.resetsAt.map { $0 <= now } == true
                    return TokenMonitorFloatingBubbleMetric(
                        id: window.id, name: LocalCLIAccountPresentation.quotaTitle(kind: profile.kind, window: window, language: language),
                        sourceID: "\(provider.id):\(profile.id):\(window.id)", fetchedAt: quota?.fetchedAt,
                        isStale: stale || expired, isAvailable: loggedIn && !expired,
                        value: valid ? .percentRemaining(100 - window.usedPercent) : .unknown,
                        resetLabel: window.resetsAt.map { language.dateTime($0) } ?? "—")
                }
            if let balance = quota?.balance, balance.isFinite, balance >= 0 {
                let currency = LocalCLIQuotaPresentation.boundedLabel(quota?.balanceCurrency, maximumUTF8Bytes: 16) ?? ""
                metrics.append(
                    TokenMonitorFloatingBubbleMetric(
                        id: "balance", name: language.text("余额", "Balance"),
                        sourceID: "\(provider.id):\(profile.id):balance", fetchedAt: quota?.fetchedAt,
                        isStale: stale, isAvailable: loggedIn,
                        value: .text(String(format: "%.2f", balance) + (currency.isEmpty ? "" : " " + currency))))
            }
            sources.append(
                TokenMonitorFloatingBubbleAccount(
                    providerID: provider.id, providerName: provider.displayName,
                    accountID: profile.id, accountName: AccountDisplay.masked(profile.displayName),
                    isLoggedIn: loggedIn, metrics: metrics, antigravity: groups))
        }
        return sources
    }
}

extension TokenMonitorAntigravityQuota {
    static func make(
        _ quota: LocalCLIQuotaResult?, accountID: String, stale: Bool, language: WidgetLanguage, now: Date
    ) -> Self? {
        guard let quota, quota.identityFingerprint?.isEmpty == false,
            quota.state == .available || (quota.state == .unavailable && quota.messageCode == "local_cli_antigravity_no_quota")
        else { return nil }
        let historical =
            stale || !ResetCardPresentation.isFresh(quota.fetchedAt, now: now)
            || quota.messageCode == "local_cli_antigravity_cached_quota"
        var result = Self(fetchedAt: quota.fetchedAt, isStale: historical)
        // Numeric windows alone omit provider-reported unknown models.
        let observations =
            quota.quotaObservations.isEmpty
            ? quota.windows.map {
                LocalCLIQuotaObservation(
                    id: $0.id, label: $0.label, scope: $0.scope, modelID: $0.modelID,
                    sharedPool: $0.sharedPool, remainingPercent: 100 - $0.usedPercent, resetsAt: $0.resetsAt)
            } : quota.quotaObservations
        var shared: [(HomeAntigravityQuotaWindow, TokenMonitorFloatingBubbleMetric)] = []
        for reading in observations {
            let expired = reading.resetsAt.map { $0 <= now } == true
            let value = reading.remainingPercent.flatMap {
                quota.state == .available && $0.isFinite && (0...100).contains($0) && !expired ? $0 : nil
            }
            var title = reading.label
            if let pool = reading.sharedPool, !title.hasPrefix(pool + " · ") { title = pool + " · " + title }
            let metric = TokenMonitorFloatingBubbleMetric(
                id: reading.id, name: title, sourceID: "antigravity:\(accountID):\(reading.id)", fetchedAt: quota.fetchedAt,
                isStale: historical || expired, value: value.map { .percentRemaining($0) } ?? .unknown,
                resetLabel: reading.resetsAt.map { language.dateTime($0) } ?? "—")
            if reading.scope == .model {
                result.models.append(metric)
            } else {
                result.windows.append(metric)
                if reading.scope == .shared, !historical,
                    let window = HomeAntigravityQuotaWindow(
                        pool: reading.sharedPool, title: reading.label, windowSeconds: reading.windowSeconds,
                        remaining: value, resetsAt: reading.resetsAt)
                {
                    shared.append((window, metric))
                }
            }
        }
        func limiting(_ pool: HomeAntigravityQuotaWindow.Pool) -> TokenMonitorFloatingBubbleMetric? {
            let windows = shared.compactMap { $0.0.pool == pool ? $0.0 : nil }
            guard let active = HomeAntigravityQuotaWindow.limitingWindow(in: windows, now: now) else { return nil }
            return shared.first { $0.0 == active }?.1
        }
        result.gemini = limiting(.gemini)
        result.claudeAndGPT = limiting(.claudeAndGPT)
        return result
    }
}
