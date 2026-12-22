import Foundation

@main
enum MagpieAccountReaderFixture {
    static func main() async throws {
        let account: [String: Any] = [
            "kind": "account", "provider": "codex", "id": "1234567890abcdef", "on": true,
            "label": "PRIVATE_DISPLAY_FIXTURE", "user": "PRIVATE_USER_FIXTURE", "pin": "PRIVATE_PIN_FIXTURE",
        ]
        let other: [String: Any] = [
            "kind": "account", "provider": "custom-private-provider", "id": "1234567890abcdef", "on": false,
        ]
        let key: [String: Any] = ["kind": "key", "provider": "codex", "id": "1122334455667788", "on": true]
        let baseline = try parse([account, other, key])
        precondition(baseline.count == 2)

        let codex = baseline[0]
        let custom = baseline[1]
        precondition(codex.providerDisplayName == "Codex" && codex.isEnabled)
        precondition(custom.providerDisplayName == "Magpie" && !custom.isEnabled)
        precondition(codex.id != custom.id && codex.alias != custom.alias)
        precondition(baseline.allSatisfy { $0.alias.count == 8 && $0.id.count == 64 })
        precondition(!String(describing: baseline).contains("PRIVATE_"))
        precondition(!String(describing: baseline).contains("1234567890abcdef"))
        precondition(!String(describing: baseline).contains("custom-private-provider"))

        var additional = account
        additional["id"] = "f1f2f3f4f5f6f7f8"
        let updated = try parse([key, other, additional, account, account])
        precondition(updated.count == 3 && updated.contains(codex) && updated.contains(custom))
        let empty = try parse([key])
        precondition(empty.isEmpty)
        let absent = try parse([])
        precondition(absent.isEmpty)

        var invalidID = account
        invalidID["id"] = "identity-as-id"
        try expectInvalid([invalidID])
        var invalidStatus = account
        invalidStatus.removeValue(forKey: "on")
        try expectInvalid([invalidStatus])
        var conflicted = account
        conflicted["on"] = false
        try expectInvalid([account, conflicted])
        do {
            _ = try MagpieAccountReader.parse(Data(repeating: 0, count: 256 * 1024 + 1))
            preconditionFailure("oversize inventory accepted")
        } catch MagpieAccountReader.Failure.invalidInventory {}

        print("Magpie fixture passed: masked projection, stable per-provider IDs, key exclusion, empty and invalid inventories.")
        if CommandLine.arguments.contains("--live") {
            let rows = try await MagpieAccountReader.fetch()
            print("Live Magpie GET passed: \(rows.count) accounts, \(rows.filter(\.isEnabled).count) enabled.")
        }
    }

    static func parse(_ rows: [[String: Any]]) throws -> [MagpieAccountReader.Account] {
        let fixture = try JSONSerialization.data(withJSONObject: ["object": "list", "data": rows])
        return try MagpieAccountReader.parse(fixture)
    }

    static func expectInvalid(_ rows: [[String: Any]]) throws {
        do {
            _ = try parse(rows)
            preconditionFailure("invalid inventory accepted")
        } catch MagpieAccountReader.Failure.invalidInventory {}
    }
}
