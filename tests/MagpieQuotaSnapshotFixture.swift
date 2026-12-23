import Foundation

@main
enum MagpieQuotaSnapshotFixture {
    private static let user = "fixture@example.test"
    private static let older = "2026-11-24T00:00:00Z"
    private static let newer = "2026-11-24T00:10:00Z"

    static func main() throws {
        let known = subscription(source: "fixture-source", user: user, percent: 38)
        let update = subscription(source: "fixture-source", user: user, percent: 18, readAt: newer)
        let deduplicated = try parse([known, update, known])
        precondition(deduplicated.count == 1 && deduplicated[0].windows.first?.remainingPercent == 18)

        let card = deduplicated[0]
        let readAt = ISO8601DateFormatter().date(from: newer)!
        precondition(!card.isStale(at: readAt.addingTimeInterval(1_799)))
        precondition(!card.isStale(at: readAt.addingTimeInterval(1_800)))
        precondition(card.isStale(at: readAt.addingTimeInterval(1_800.01)))
        precondition(card.isStale(at: readAt.addingTimeInterval(3_600)))
        var deferred = update
        deferred["readDeferred"] = true
        let previous = try parse([deferred])[0]
        precondition(previous.isStale(at: readAt))
        var undated = update
        undated.removeValue(forKey: "readAt")
        let missing = try parse([undated])[0]
        precondition(missing.readAt == nil && !missing.isStale(at: readAt.addingTimeInterval(3_600)))

        let unknown = subscription(source: "fixture-source", user: nil, percent: 71)
        let unknownUpdate = subscription(source: "fixture-source", user: nil, percent: 81, readAt: newer)
        let unnamed = subscription(source: "fixture-source", user: " ", percent: 61)
            .filter { $0.key != "name" }
        let unknownRows = [unknown, unknownUpdate, unnamed]
        let independent = try parse(unknownRows)
        precondition(independent.count == 3 && Set(independent.map(\.id)).count == 3)
        precondition(Set(independent.compactMap { $0.windows.first?.remainingPercent }) == [61, 71, 81])
        let repeated = try parse(unknownRows)
        precondition(independent.map(\.id) == repeated.map(\.id))
        let unrelated = subscription(provider: "codex", source: "other-source", user: nil, percent: 2)
        let withUnrelated = try parse([unrelated] + unknownRows)
        precondition(independent.map(\.id) == withUnrelated.filter { $0.providerID == "antigravity" }.map(\.id))

        let otherUser = subscription(source: "fixture-source", user: "other@example.test", percent: 11)
        let otherSource = subscription(source: "second-source", user: user, percent: 12)
        let otherAdapter = subscription(provider: "antigravity-plugin", source: "fixture-source", user: user, percent: 13)
        var plan = known
        plan["kind"] = "plan"
        let distinct = try parse([known, otherUser, otherSource, otherAdapter, plan, plan])
        precondition(distinct.count == 6 && Set(distinct.map(\.id)).count == 6)
        precondition(distinct.allSatisfy { $0.providerID == "antigravity" })
        precondition(!String(reflecting: distinct).contains("example.test"))
        precondition(!String(reflecting: distinct).contains("SYNTHETIC_DISPLAY_LABEL"))

        let bound = subscription(source: nil, user: user, percent: 47)
        let boundUpdate = subscription(source: "", user: user, percent: 57, readAt: newer)
        let unconfirmed = try parse([bound, boundUpdate])
        precondition(unconfirmed.count == 2 && unconfirmed.allSatisfy { $0.homeLoginFingerprint == nil })
        guard let fingerprint = MagpieAccountReader.homeLoginFingerprint(provider: "agy-cli", user: user) else {
            preconditionFailure("synthetic built-in account could not be fingerprinted")
        }
        let confirmed = try parse([bound, known, boundUpdate], confirmed: [fingerprint])
        precondition(confirmed.count == 2 && confirmed.filter { $0.homeLoginFingerprint == fingerprint }.count == 1)
        precondition(confirmed.first { $0.homeLoginFingerprint == fingerprint }?.windows.first?.remainingPercent == 57)
        precondition(confirmed.first { $0.windows.first?.remainingPercent == 38 }?.homeLoginFingerprint == nil)

        var withWindows = known
        let first: [String: Any] = ["name": "5h", "remaining": 38, "pool": "Gemini", "resetsAt": "2026-11-24T03:00:00Z"]
        var otherPool = first
        otherPool["pool"] = "Claude & GPT"
        var otherReset = first
        otherReset["resetsAt"] = "2026-11-24T04:00:00Z"
        let balance: [String: Any] = ["name": "Token balance", "balance": 31, "unit": "Tokens"]
        withWindows["windows"] = Array(repeating: first, count: 25) + [otherPool, otherReset, balance, balance]
        let verifiedWindows = try parse([withWindows])[0].windows
        precondition(verifiedWindows.count == 4)
        precondition(verifiedWindows.prefix(3).map(\.pool) == ["Gemini", "Claude & GPT", "Gemini"])
        precondition(verifiedWindows[0].resetAt != verifiedWindows[2].resetAt)
        precondition(verifiedWindows[3].remainingPercent == nil && verifiedWindows[3].detail?.hasSuffix(" Tokens") == true)
        print("Magpie quota fixture passed: exact source identity, unknown rows, inventory-gated pairing, privacy, and exact window deduplication.")
    }

    private static func subscription(provider: String = "agy-cli", source: String?, user: String?, percent: Double, readAt: String = older)
        -> [String: Any]
    {
        var result: [String: Any] = [
            "provider": provider, "kind": "subscription", "name": "SYNTHETIC_DISPLAY_LABEL",
            "readAt": readAt, "windows": [["name": "5h", "remaining": percent]],
        ]
        if let source { result["from"] = source }
        if let user { result["user"] = user }
        return result
    }

    private static func parse(_ rows: [[String: Any]], confirmed: Set<String> = []) throws -> [MagpieQuotaCard] {
        let json = try JSONSerialization.data(withJSONObject: ["object": "list", "data": rows])
        let now = ISO8601DateFormatter().date(from: "2026-11-24T00:20:00Z")!
        return try MagpieQuotaSnapshot.parse(json, now: now, confirmedHomeLoginFingerprints: confirmed)
    }
}
