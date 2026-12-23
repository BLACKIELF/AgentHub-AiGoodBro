import Combine
import CryptoKit
import Foundation

struct MagpieQuotaWindow: Equatable, Sendable {
    let title: String
    let remainingPercent: Double?
    let resetAt: Date?
    let detail: String?
    let unlimited: Bool
    let pool: String?
}

struct MagpieQuotaCard: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let providerID: String
    let windows: [MagpieQuotaWindow]
    let balance: String?
    let readAt: Date?
    let isPrevious: Bool
    let homeLoginFingerprint: String?

    func isStale(at now: Date) -> Bool {
        isPrevious || (readAt.map { now.timeIntervalSince($0) > 1_800 } ?? false)
    }
}

enum MagpieQuotaSnapshot {
    private struct Report: Decodable {
        let object: String
        let data: [Card]
    }

    private struct Card: Decodable {
        struct Window: Decodable, Hashable {
            let name: String?
            let remaining: Double?
            let resetsAt: String?
            let display: String?
            let text: Bool?
            let unlimited: Bool?
            let balance: Double?
            let unit: String?
            let pool: String?
        }
        let provider: String
        let kind: String
        let user: String?
        let balance: String?
        let windows: [Window]?
        let readAt: String?
        let asOf: String?
        let readDeferred: Bool?
        let readError: String?
        let from: String?
    }

    private static let endpoint = URL(string: "http://127.0.0.1:3425/v1/magpie/quotas?kept=1")!
    private static let displayNames = [
        "agy-cli": "Antigravity", "antigravity": "Antigravity", "antigravity-plugin": "Antigravity", "claude": "Claude Code",
        "codex": "Codex", "gemini": "Gemini CLI", "grok": "Grok", "kimi": "Kimi",
        "kimi-code-cn": "Kimi Code", "moonshot-cn": "Moonshot", "zcode": "ZCode",
        "deepseek": "DeepSeek", "openrouter": "OpenRouter", "copilot": "GitHub Copilot",
    ]

    static func fetch() async throws -> [MagpieQuotaCard] {
        async let data = MagpieAccountReader.loadJSON(from: endpoint)
        async let confirmedHomeLoginFingerprints: Set<String> = (try? await MagpieAccountReader.homeInventoryLoginFingerprints()) ?? []
        return try await parse(data, confirmedHomeLoginFingerprints: confirmedHomeLoginFingerprints)
    }

    static func parse(_ data: Data, now: Date = Date(), confirmedHomeLoginFingerprints: Set<String> = []) throws -> [MagpieQuotaCard] {
        guard data.count <= 256 * 1_024,
            let report = try? JSONDecoder().decode(Report.self, from: data),
            report.object == "list", report.data.count <= 200
        else { throw MagpieAccountReader.Failure.invalidInventory }

        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: String?) -> Date? {
            guard let value, value.utf8.count <= 48,
                let result = fractional.date(from: value) ?? iso.date(from: value),
                (1_700_000_000...4_102_444_800).contains(result.timeIntervalSince1970)
            else { return nil }
            return result
        }

        func numericDisplay(_ value: String?, pattern: String) -> String? {
            guard let value, value.utf8.count <= 48,
                value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
            else { return nil }
            return value
        }
        var normalized: [String: MagpieQuotaCard] = [:]
        var unknownOccurrences: [String: Int] = [:]
        for card in report.data {
            guard ["subscription", "plan", "balance"].contains(card.kind),
                card.provider.range(of: #"^[a-z0-9][a-z0-9_.-]{0,63}$"#, options: .regularExpression) == card.provider.startIndex..<card.provider.endIndex,
                (card.from?.utf8.count ?? 0) <= 256
            else { continue }
            let source = card.from ?? ""
            let fields = [source, card.provider, card.kind]
            let identity = card.kind == "subscription" ? verifiedIdentityPart(card.user) : nil
            let homeLoginFingerprint =
                source.isEmpty
                ? identity.flatMap { MagpieAccountReader.homeLoginFingerprint(provider: card.provider, user: $0) }
                    .flatMap { confirmedHomeLoginFingerprints.contains($0) ? $0 : nil }
                : nil
            let itemKey: String
            if let identity, verifiedIdentityPart(source) != nil || homeLoginFingerprint != nil {
                itemKey = "magpie-quota/" + encodeKey(fields + [identity])
            } else {
                // A display name never establishes an account match. Unknown
                // rows have deterministic view IDs within this snapshot only.
                let group = encodeKey(fields)
                let occurrence = unknownOccurrences[group, default: 0]
                unknownOccurrences[group] = occurrence + 1
                itemKey = "magpie-quota-view/" + group + String(occurrence)
            }
            let id = SHA256.hash(data: Data(itemKey.utf8)).map { String(format: "%02x", $0) }.joined()
            let readAt = (date(card.asOf) ?? date(card.readAt)).flatMap { $0 <= now.addingTimeInterval(300) ? $0 : nil }
            let isPrevious =
                card.asOf != nil || card.readDeferred == true || card.readError != nil
                || (readAt.map { now.timeIntervalSince($0) > 1_800 } ?? false)
            var seenWindows: Set<Card.Window> = []
            let windows = (card.windows ?? []).filter { seenWindows.insert($0).inserted }.prefix(24).compactMap { window -> MagpieQuotaWindow? in
                guard let label = window.name, !label.isEmpty, label.utf8.count <= 80,
                    !label.contains("@"), !label.contains("://"),
                    label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format })
                else { return nil }
                let isProportional = window.text != true && window.unlimited != true && window.balance == nil
                let remaining = isProportional ? window.remaining.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil } : nil
                let detail: String?
                if let balance = window.balance, balance.isFinite,
                    let unit = numericDisplay(window.unit, pattern: #"^[A-Za-z]{1,24}$"#)
                {
                    detail = balance.formatted(.number.precision(.fractionLength(0...4))) + " " + unit
                } else if window.text == true {
                    detail = numericDisplay(window.display, pattern: #"^[0-9][0-9.kKmM, /%]{0,46}$"#)
                } else {
                    detail = nil
                }
                let pool = window.pool.flatMap { ["Claude & GPT", "Gemini"].contains($0) ? $0 : nil }
                return MagpieQuotaWindow(
                    title: label, remainingPercent: remaining, resetAt: date(window.resetsAt),
                    detail: detail, unlimited: window.unlimited == true, pool: pool)
            }
            let balance = numericDisplay(card.balance, pattern: #"^(?:[$¥€£]-?[0-9][0-9,.]*|-?[0-9][0-9,.]* (?:USD|CNY|credits))$"#)
            let iconID = ["agy-cli", "antigravity-plugin"].contains(card.provider) ? "antigravity" : card.provider
            let title = displayNames[card.provider] ?? card.provider
            let quota = MagpieQuotaCard(
                id: id, title: title, providerID: iconID, windows: windows, balance: balance, readAt: readAt,
                isPrevious: isPrevious, homeLoginFingerprint: homeLoginFingerprint)
            if let prior = normalized[id], (prior.readAt ?? .distantPast) >= (readAt ?? .distantPast) { continue }
            normalized[id] = quota
        }

        let groups = Dictionary(grouping: normalized.values, by: \.title)
        return groups.keys.sorted().flatMap { title -> [MagpieQuotaCard] in
            let cards = groups[title, default: []].sorted { $0.id < $1.id }
            return cards.enumerated().map { offset, card in
                let label = cards.count == 1 ? title : "\(title) · \(offset + 1)"
                return MagpieQuotaCard(
                    id: card.id, title: label, providerID: card.providerID,
                    windows: card.windows, balance: card.balance, readAt: card.readAt, isPrevious: card.isPrevious,
                    homeLoginFingerprint: card.homeLoginFingerprint)
            }
        }
    }

    private static func encodeKey(_ fields: [String]) -> String {
        fields.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private static func verifiedIdentityPart(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 256, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format })
        else { return nil }
        return value
    }
}

@MainActor
final class MagpieQuotaSnapshotStore: ObservableObject {
    @Published private(set) var cards: [MagpieQuotaCard] = []
    @Published private(set) var unavailable = false
    private var reading = false

    func refresh() async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        do {
            let next = try await MagpieQuotaSnapshot.fetch()
            try Task.checkCancellation()
            if cards != next { cards = next }
            if unavailable { unavailable = false }
        } catch {
            if !Task.isCancelled && !unavailable { unavailable = true }
        }
    }
}
