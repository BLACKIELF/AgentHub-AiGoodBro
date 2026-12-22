import Foundation
import UserNotifications

final class NextLocalNotificationService: NSObject, UNUserNotificationCenterDelegate {
    enum AuthorizationStatus: Equatable {
        case notDetermined
        case denied
        case authorized
        case provisional
        case ephemeral
        case unknown
    }

    struct AuthorizationState: Equatable {
        let status: AuthorizationStatus
        let alertsEnabled: Bool
    }

    enum ServiceError: Error, Equatable {
        case userInitiationRequired
        case authorizationNotDetermined
        case authorizationDenied
        case alertsDisabled
        case unsupportedAuthorizationStatus
        case authorizationRequestFailed
        case invalidQuotaData
        case notificationSubmissionFailed
    }

    struct SubmissionReceipt: Equatable {
        let identifier: String
    }

    static let shared = NextLocalNotificationService()

    private static let notificationIdentifierPrefix = "com.blackielf.codex-account-manager-next.low-quota."
    private static let resetIdentifierPrefix = "com.blackielf.codex-account-manager-next.reset."
    private static let quotaWindowThread = "AiGoodBro.quota-window"
    static let integrationPingPrefix = "com.blackielf.codex-account-manager-next.integration-ping."

    private let center: UNUserNotificationCenter

    private override init() {
        center = .current()
        super.init()
        center.delegate = self
    }

    /// Reads system state without requesting authorization.
    func authorizationStatus(completion: @escaping (AuthorizationState) -> Void) {
        center.getNotificationSettings { settings in
            Self.completeOnMain(Self.authorizationState(from: settings), completion: completion)
        }
    }

    /// Requests alert authorization only for an explicit user enablement action.
    func requestAlertAuthorization(
        userInitiated: Bool,
        completion: @escaping (Result<AuthorizationState, ServiceError>) -> Void
    ) {
        guard userInitiated else {
            Self.completeOnMain(.failure(.userInitiationRequired), completion: completion)
            return
        }

        center.getNotificationSettings { [center] settings in
            let state = Self.authorizationState(from: settings)
            switch Self.authorizationRequestAction(for: state, userInitiated: userInitiated) {
            case .succeed:
                Self.completeOnMain(.success(state), completion: completion)
            case .fail(let error):
                Self.completeOnMain(.failure(error), completion: completion)
            case .request:
                center.requestAuthorization(options: [.alert]) { granted, error in
                    guard error == nil else {
                        Self.completeOnMain(.failure(.authorizationRequestFailed), completion: completion)
                        return
                    }
                    guard granted else {
                        Self.completeOnMain(.failure(.authorizationDenied), completion: completion)
                        return
                    }
                    center.getNotificationSettings { updatedSettings in
                        let updatedState = Self.authorizationState(from: updatedSettings)
                        if let error = Self.submissionAuthorizationError(for: updatedState) {
                            Self.completeOnMain(.failure(error), completion: completion)
                        } else {
                            Self.completeOnMain(.success(updatedState), completion: completion)
                        }
                    }
                }
            }
        }
    }

    /// Submits a system request; success means accepted by the notification center, not delivered.
    func submitLowQuotaNotification(
        fiveHourRemainingPercent: Double?,
        sevenDayRemainingPercent: Double?,
        language: WidgetLanguage = .storedOrAutomatic(),
        completion: @escaping (Result<SubmissionReceipt, ServiceError>) -> Void
    ) {
        guard
            let payload = Self.payload(
                fiveHourRemainingPercent: fiveHourRemainingPercent,
                sevenDayRemainingPercent: sevenDayRemainingPercent,
                language: language
            )
        else {
            Self.completeOnMain(.failure(.invalidQuotaData), completion: completion)
            return
        }

        center.getNotificationSettings { [center] settings in
            let state = Self.authorizationState(from: settings)
            if let error = Self.submissionAuthorizationError(for: state) {
                Self.completeOnMain(.failure(error), completion: completion)
                return
            }

            let content = UNMutableNotificationContent()
            content.title = payload.title
            content.body = MessageNoticeFormat.withFooter(payload.body)
            content.sound = nil

            let identifier = Self.notificationIdentifier(for: UUID())
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            center.add(request) { error in
                if error == nil {
                    Self.completeOnMain(.success(SubmissionReceipt(identifier: identifier)), completion: completion)
                } else {
                    Self.completeOnMain(.failure(.notificationSubmissionFailed), completion: completion)
                }
            }
        }
    }

    func submitResetAnnouncement(
        _ announcement: PublicResetAnnouncement,
        language: WidgetLanguage = .storedOrAutomatic(),
        completion: @escaping (Result<SubmissionReceipt, ServiceError>) -> Void
    ) {
        guard let context = try? PublicResetContext(announcement: announcement) else {
            Self.completeOnMain(.failure(.invalidQuotaData), completion: completion)
            return
        }
        submitReset(
            identifier: Self.resetIdentifierPrefix + announcement.id,
            title: announcement.title(language),
            body: [
                context.publicText, language.text("公告 ", "Announced ") + MessageNoticeFormat.shortTime(context.announcedAt),
                language.text("公共消息 · 账号额度待核实", "Public notice · account quota unverified"),
            ].filter { !$0.isEmpty }.joined(separator: "\n"),
            completion: completion)
    }

    func submitOfficialReset(
        _ event: CodexQuotaEvent,
        eventID: UUID = UUID(),
        language: WidgetLanguage = .storedOrAutomatic(),
        shouldSend: @escaping @MainActor () -> Bool = { true },
        completion: @escaping (Result<SubmissionReceipt, ServiceError>) -> Void
    ) {
        guard let payload = Self.officialPayload(event, language: language) else {
            Self.completeOnMain(.failure(.invalidQuotaData), completion: completion)
            return
        }
        let thread: String
        if case .quotaReset = event { thread = Self.quotaWindowThread } else { thread = "" }
        submitReset(
            identifier: Self.resetIdentifierPrefix + eventID.uuidString,
            title: payload.title, body: payload.body, thread: thread, shouldSend: shouldSend, completion: completion)
    }

    private static func officialPayload(_ event: CodexQuotaEvent, language: WidgetLanguage, now: Date = Date()) -> Payload? {
        let title: String
        let body: String
        switch event {
        case .quotaReset(let fiveHour, let sevenDay):
            guard fiveHour || sevenDay else { return nil }
            title = language.text("额度窗口变化", "Quota window changed")
            let windows = [fiveHour ? "5h" : nil, sevenDay ? "7d" : nil].compactMap { $0 }.joined(separator: "、")
            body = language.text("已核实 \(windows) 窗口变化\n打开 AiGoodBro 查看最新额度", "Verified \(windows) window change\nOpen AiGoodBro for current quota")
        case .resetCreditsAdded(let added, let available):
            guard added > 0, available >= added else { return nil }
            title = language.text("重置卡 +\(added)", "Reset credits +\(added)")
            body = language.text("可用 \(available - added)→\(available) 次\n打开 AiGoodBro 按需使用", "Available \(available - added)→\(available)\nOpen AiGoodBro to use when needed")
        case .resetCreditsChanged(let previous, let available, let previousObservedAt, let observedAt):
            guard MessageNoticeFormat.validChange(previous: previous, available: available, previousObservedAt: previousObservedAt, observedAt: observedAt) else { return nil }
            title = MessageNoticeFormat.changeTitle(previous: previous, available: available, language: language)
            body = MessageNoticeFormat.changeLines(previous: previous, available: available, previousObservedAt: previousObservedAt, observedAt: observedAt, language: language)
                .joined(separator: "\n")
        case .resetCreditsExpiring(let batches, let observedAt):
            guard MessageNoticeFormat.validExpiry(batches, observedAt: observedAt, enforcingThreshold: false),
                MessageNoticeFormat.validExpiry(batches, observedAt: now)
            else { return nil }
            title = language.text("重置卡将到期", "Reset credits expire soon")
            body =
                (MessageNoticeFormat.expiryLines(batches, language: language, now: now)
                + [
                    language.text("核实 ", "Checked ") + MessageNoticeFormat.shortTime(observedAt, now: now),
                    language.text("打开 AiGoodBro 按需使用", "Open AiGoodBro to use when needed"),
                ]).joined(separator: "\n")
        }
        return Payload(title: title, body: MessageNoticeFormat.withFooter(body))
    }

    func submitPublisherMessage(
        _ message: PublisherMessage,
        shouldSend: @escaping @MainActor () -> Bool,
        completion: @escaping (Result<SubmissionReceipt, ServiceError>) -> Void
    ) {
        submitReset(
            identifier: Self.resetIdentifierPrefix + "publisher." + message.id,
            title: message.title,
            body: MessageNoticeFormat.boundedSummary(message.body, characterLimit: 500),
            shouldSend: shouldSend,
            completion: completion)
    }

    /// Authorized integration ping. Copy is fixed and contains no account, path or quota numbers.
    func submitAuthorizedIntegrationPing(
        language: WidgetLanguage = .storedOrAutomatic(),
        completion: @escaping (Result<SubmissionReceipt, ServiceError>) -> Void
    ) {
        submitReset(
            identifier: Self.integrationPingPrefix + UUID().uuidString,
            title: language.text("AiGoodBro 集成回执", "AiGoodBro integration receipt"),
            body: language.text("已授权的系统通知已提交到通知中心。", "The authorized system notification was submitted to Notification Center."),
            completion: completion
        )
    }

    private func submitReset(
        identifier: String, title: String, body: String,
        thread: String = "",
        shouldSend: @escaping @MainActor () -> Bool = { true },
        completion: @escaping (Result<SubmissionReceipt, ServiceError>) -> Void
    ) {
        center.getNotificationSettings { [center] settings in
            if let error = Self.submissionAuthorizationError(for: Self.authorizationState(from: settings)) {
                Self.completeOnMain(.failure(error), completion: completion)
                return
            }
            // The stable public ID also reconciles a process exit after submit
            // but before the delivery ledger was saved.
            center.getDeliveredNotifications { delivered in
                if delivered.contains(where: { $0.request.identifier == identifier }) {
                    Self.completeOnMain(.success(.init(identifier: identifier)), completion: completion)
                    return
                }
                center.getPendingNotificationRequests { pending in
                    if pending.contains(where: { $0.identifier == identifier }) {
                        Self.completeOnMain(.success(.init(identifier: identifier)), completion: completion)
                        return
                    }
                    DispatchQueue.main.async {
                        guard shouldSend() else {
                            completion(.failure(.notificationSubmissionFailed))
                            return
                        }
                        let content = UNMutableNotificationContent()
                        content.title = title
                        content.body = MessageNoticeFormat.withFooter(body)
                        content.sound = nil
                        content.threadIdentifier = thread
                        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
                            Self.completeOnMain(error == nil ? .success(.init(identifier: identifier)) : .failure(.notificationSubmissionFailed), completion: completion)
                        }
                    }
                }
            }
        }
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let options = Self.foregroundPresentation(identifier: notification.request.identifier, thread: notification.request.content.threadIdentifier)
        Self.completeOnMain(options, completion: completionHandler)
    }

    private static func foregroundPresentation(identifier: String, thread: String) -> UNNotificationPresentationOptions {
        if identifier.hasPrefix(resetIdentifierPrefix), thread == quotaWindowThread { return [.list] }
        if identifier.hasPrefix(notificationIdentifierPrefix) || identifier.hasPrefix(resetIdentifierPrefix)
            || identifier.hasPrefix(integrationPingPrefix)
        {
            return [.banner, .list]
        }
        return []
    }

    static func selfTest() -> Bool {
        var failures: [String] = []
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() { failures.append(message) }
        }

        expect(
            foregroundPresentation(identifier: resetIdentifierPrefix + "example", thread: quotaWindowThread) == [.list],
            "quota notifications cover the active workspace")
        expect(
            foregroundPresentation(identifier: resetIdentifierPrefix + "example", thread: "") == [.banner, .list],
            "unrelated reset notifications should keep their banners")
        expect(
            foregroundPresentation(identifier: "other.example", thread: quotaWindowThread).isEmpty,
            "unknown notifications should not present in the workspace")

        let chinese = payload(fiveHourRemainingPercent: 4.6, sevenDayRemainingPercent: 12.4, language: .zh)
        expect(chinese?.title == "额度较低", "Chinese title is not fixed")
        expect(chinese?.body == "剩余 5h 5% · 7d 12%\n\naigoodbro.com", "percentages or footer are not formatted correctly")

        let english = payload(fiveHourRemainingPercent: nil, sevenDayRemainingPercent: 0, language: .en)
        expect(english?.title == "Quota is low", "English title is not fixed")
        expect(english?.body == "Remaining 7d 0%\n\naigoodbro.com", "single-window payload is incorrect")

        expect(payload(fiveHourRemainingPercent: nil, sevenDayRemainingPercent: nil, language: .en) == nil, "missing quota accepted")
        expect(payload(fiveHourRemainingPercent: .nan, sevenDayRemainingPercent: 10, language: .en) == nil, "NaN quota accepted")
        expect(payload(fiveHourRemainingPercent: .infinity, sevenDayRemainingPercent: 10, language: .en) == nil, "infinite quota accepted")
        expect(payload(fiveHourRemainingPercent: -0.1, sevenDayRemainingPercent: 10, language: .en) == nil, "negative quota accepted")
        expect(payload(fiveHourRemainingPercent: 10, sevenDayRemainingPercent: 100.1, language: .en) == nil, "quota above 100 accepted")

        let safeText = [chinese?.title, chinese?.body, english?.title, english?.body].compactMap { $0 }.joined(separator: " ")
        let allowedCharacters = CharacterSet.letters.union(.decimalDigits).union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: "%％，。：:,.·"))
        expect(safeText.unicodeScalars.allSatisfy { allowedCharacters.contains($0) }, "payload contains material outside the fixed copy and percentages")
        expect(!safeText.contains("@") && !safeText.contains("/"), "payload contains an unexpected extra field")
        for body in [chinese?.body, english?.body].compactMap({ $0 }) {
            expect(body.components(separatedBy: "\n").filter { $0 == MessageNoticeFormat.footer }.count == 1, "footer missing or repeated")
            expect(MessageNoticeFormat.withFooter(body) == body, "submission duplicates footer")
        }

        let authorized = AuthorizationState(status: .authorized, alertsEnabled: true)
        let disabled = AuthorizationState(status: .authorized, alertsEnabled: false)
        let undetermined = AuthorizationState(status: .notDetermined, alertsEnabled: false)
        let denied = AuthorizationState(status: .denied, alertsEnabled: false)
        expect(authorizationRequestAction(for: authorized, userInitiated: true) == .succeed, "authorized request gate failed")
        expect(authorizationRequestAction(for: undetermined, userInitiated: true) == .request, "undetermined request gate failed")
        expect(authorizationRequestAction(for: denied, userInitiated: true) == .fail(.authorizationDenied), "denied request gate failed")
        expect(authorizationRequestAction(for: disabled, userInitiated: true) == .fail(.alertsDisabled), "disabled-alert request gate failed")
        expect(authorizationRequestAction(for: undetermined, userInitiated: false) == .fail(.userInitiationRequired), "background request gate failed")
        expect(submissionAuthorizationError(for: authorized) == nil, "authorized submission rejected")
        expect(submissionAuthorizationError(for: undetermined) == .authorizationNotDetermined, "undetermined submission allowed")
        expect(submissionAuthorizationError(for: denied) == .authorizationDenied, "denied submission allowed")

        let fixedIdentifier = UUID(uuidString: "00000000-0000-0000-0000-000000000001").map(notificationIdentifier(for:))
        expect(
            fixedIdentifier == "com.blackielf.codex-account-manager-next.low-quota.00000000-0000-0000-0000-000000000001",
            "notification identifier is outside the Next product namespace"
        )

        if failures.isEmpty {
            print("Next local notification self-test passed")
            return true
        }
        for failure in failures { print("Next local notification self-test failed: \(failure)") }
        return false
    }

    private enum AuthorizationRequestAction: Equatable {
        case succeed
        case request
        case fail(ServiceError)
    }

    private struct Payload: Equatable {
        let title: String
        let body: String
    }

    private static func authorizationState(from settings: UNNotificationSettings) -> AuthorizationState {
        let status: AuthorizationStatus
        switch settings.authorizationStatus {
        case .notDetermined:
            status = .notDetermined
        case .denied:
            status = .denied
        case .authorized:
            status = .authorized
        case .provisional:
            status = .provisional
        case .ephemeral:
            status = .ephemeral
        @unknown default:
            status = .unknown
        }
        return AuthorizationState(status: status, alertsEnabled: settings.alertSetting == .enabled)
    }

    private static func authorizationRequestAction(for state: AuthorizationState, userInitiated: Bool) -> AuthorizationRequestAction {
        guard userInitiated else { return .fail(.userInitiationRequired) }
        switch state.status {
        case .notDetermined:
            return .request
        case .authorized, .provisional:
            return state.alertsEnabled ? .succeed : .fail(.alertsDisabled)
        case .denied:
            return .fail(.authorizationDenied)
        case .ephemeral, .unknown:
            return .fail(.unsupportedAuthorizationStatus)
        }
    }

    private static func submissionAuthorizationError(for state: AuthorizationState) -> ServiceError? {
        switch state.status {
        case .notDetermined:
            return .authorizationNotDetermined
        case .denied:
            return .authorizationDenied
        case .authorized, .provisional:
            return state.alertsEnabled ? nil : .alertsDisabled
        case .ephemeral, .unknown:
            return .unsupportedAuthorizationStatus
        }
    }

    private static func payload(
        fiveHourRemainingPercent: Double?,
        sevenDayRemainingPercent: Double?,
        language: WidgetLanguage
    ) -> Payload? {
        guard fiveHourRemainingPercent != nil || sevenDayRemainingPercent != nil,
            isValidPercentage(fiveHourRemainingPercent),
            isValidPercentage(sevenDayRemainingPercent)
        else { return nil }

        let fiveHour = fiveHourRemainingPercent.map { Int($0.rounded()) }
        let sevenDay = sevenDayRemainingPercent.map { Int($0.rounded()) }
        let body: String
        switch (fiveHour, sevenDay) {
        case (.some(let fiveHour), .some(let sevenDay)):
            body = language.text(
                "剩余 5h \(fiveHour)% · 7d \(sevenDay)%",
                "Remaining 5h \(fiveHour)% · 7d \(sevenDay)%"
            )
        case (.some(let fiveHour), .none):
            body = language.text("剩余 5h \(fiveHour)%", "Remaining 5h \(fiveHour)%")
        case (.none, .some(let sevenDay)):
            body = language.text("剩余 7d \(sevenDay)%", "Remaining 7d \(sevenDay)%")
        case (.none, .none):
            return nil
        }
        return Payload(
            title: language.text("额度较低", "Quota is low"),
            body: MessageNoticeFormat.withFooter(body)
        )
    }

    private static func isValidPercentage(_ value: Double?) -> Bool {
        guard let value else { return true }
        return value.isFinite && (0...100).contains(value)
    }

    private static func notificationIdentifier(for uuid: UUID) -> String {
        notificationIdentifierPrefix + uuid.uuidString
    }

    private static func completeOnMain<Value>(_ value: Value, completion: @escaping (Value) -> Void) {
        if Thread.isMainThread {
            completion(value)
        } else {
            DispatchQueue.main.async { completion(value) }
        }
    }
}
