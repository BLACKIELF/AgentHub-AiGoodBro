import CryptoKit
import Foundation

enum MagpieAccountReader {
    static let scopeCredentialKey = "magpie-carbon-scope-key"

    struct AgyAccount: Identifiable, Sendable {
        /// Used only with the authenticated loopback gateway, never shown in UI.
        let id: String
        let alias: String
    }

    struct Account: Identifiable, Equatable, Sendable {
        let id: String
        let providerDisplayName: String
        let alias: String
        let isEnabled: Bool
    }

    private struct Inventory: Decodable {
        let object: String
        let data: [Item]

        struct Item: Decodable {
            let kind: String
            let provider: String?
            let id: String?
            let on: Bool?
            let user: String?
        }
    }

    enum Failure: Error {
        case unavailable
        case invalidInventory
    }

    private static let endpoint = URL(string: "http://127.0.0.1:3425/v1/magpie/accounts")!
    private static let maximumBytes = 256 * 1024
    private static let homeLoginNamespaces = [
        "agy-cli": "next-local-cli:v1:antigravity:",
        "codex": "aigoodbro-home-login:v1:codex:",
    ]
    private static let providerNames = [
        "agy-cli": "Antigravity CLI", "antigravity": "Antigravity", "claude": "Claude Code",
        "codex": "Codex", "copilot": "GitHub Copilot", "gemini": "Gemini CLI", "grok": "Grok",
        "kimi": "Kimi", "kimi-code": "Kimi Code", "zcode": "ZCode", "workbuddy": "WorkBuddy",
    ]

    static func fetch() async throws -> [Account] {
        try parse(try await loadJSON(from: endpoint))
    }

    static func homeLoginFingerprint(provider: String, user: String?) -> String? {
        guard let namespace = homeLoginNamespaces[provider], let user, user.utf8.count <= 254 else { return nil }
        let email = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let localPart = email.prefix { $0 != "@" }
        let pattern = #"^[A-Za-z0-9_+%-]+(?:\.[A-Za-z0-9_+%-]+)*@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$"#
        guard !email.isEmpty, localPart.utf8.count <= 64,
            email.range(of: pattern, options: .regularExpression) == email.startIndex..<email.endIndex
        else { return nil }
        return SHA256.hash(data: Data((namespace + email.lowercased()).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func homeInventoryLoginFingerprints() async throws -> Set<String> {
        try homeInventoryLoginFingerprints(from: await loadJSON(from: endpoint))
    }

    static func homeInventoryLoginFingerprints(from data: Data) throws -> Set<String> {
        guard data.count <= maximumBytes, let inventory = try? JSONDecoder().decode(Inventory.self, from: data),
            inventory.object == "list"
        else { throw Failure.invalidInventory }

        var accountIDs: Set<String> = []
        var seen: Set<String> = []
        var ambiguous: Set<String> = []
        for row in inventory.data where row.kind == "account" {
            guard let provider = row.provider, homeLoginNamespaces[provider] != nil else { continue }
            // Both known gateway states are valid for display pairing.
            guard let id = row.id, isValidOpaqueID(id), row.on != nil,
                accountIDs.insert(provider + "/" + id.lowercased()).inserted
            else { throw Failure.invalidInventory }
            guard let fingerprint = homeLoginFingerprint(provider: provider, user: row.user) else { continue }
            if !seen.insert(fingerprint).inserted { ambiguous.insert(fingerprint) }
        }
        return seen.subtracting(ambiguous)
    }

    static func agyAccounts() async throws -> [AgyAccount] {
        let url = URL(string: "http://127.0.0.1:3425/v1/magpie/accounts?provider=agy-cli")!
        let inventory = try JSONDecoder().decode(Inventory.self, from: await loadJSON(from: url))
        guard inventory.object == "list" else { throw Failure.invalidInventory }
        var accounts: [String: AgyAccount] = [:]
        for row in inventory.data where row.kind == "account" && row.provider == "agy-cli" && row.on == true {
            guard let id = row.id, isValidOpaqueID(id) else { throw Failure.invalidInventory }
            let digest = SHA256.hash(data: Data(("magpie-account/agy-cli/" + id).utf8))
            let alias = digest.prefix(3).map { String(format: "%02X", $0) }.joined()
            accounts[id] = AgyAccount(id: id, alias: alias)
        }
        return accounts.values.sorted { $0.alias < $1.alias }
    }

    static func isValidOpaqueID(_ value: String) -> Bool {
        value.range(of: #"^[0-9A-Fa-f]{16,64}$"#, options: .regularExpression) == value.startIndex..<value.endIndex
    }

    static func isValidScopeKey(_ value: String) -> Bool {
        value.range(of: #"^sk-magpie-key-[0-9a-f]{48}$"#, options: .regularExpression) == value.startIndex..<value.endIndex
    }

    static func agyClientKey(scopeKey: String, accountID: String) -> String? {
        guard isValidScopeKey(scopeKey), isValidOpaqueID(accountID) else { return nil }
        let key = SymmetricKey(data: Data(scopeKey.utf8))
        let message = Data(("aigoodbro-magpie-agy-v1/" + accountID).utf8)
        return HMAC<SHA256>.authenticationCode(for: message, using: key).map { String(format: "%02x", $0) }.joined()
    }

    static func loadJSON(from endpoint: URL) async throws -> Data {
        guard let address = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
            address.scheme == "http", address.host == "127.0.0.1", address.port == 3425,
            address.user == nil, address.password == nil, address.fragment == nil
        else { throw Failure.unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
        ]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        let session = URLSession(configuration: configuration, delegate: NoRedirectOrAuthentication(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200, response.url == endpoint else {
            throw Failure.unavailable
        }
        guard response.mimeType == "application/json", response.expectedContentLength <= maximumBytes else {
            throw Failure.invalidInventory
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw Failure.invalidInventory }
            data.append(byte)
        }
        return data
    }

    static func parse(_ data: Data) throws -> [Account] {
        guard data.count <= maximumBytes, let inventory = try? JSONDecoder().decode(Inventory.self, from: data),
            inventory.object == "list"
        else { throw Failure.invalidInventory }

        var accounts: [String: Account] = [:]
        for row in inventory.data where row.kind == "account" {
            guard let provider = row.provider, let accountID = row.id, let isEnabled = row.on,
                provider.range(of: #"^[a-z0-9][a-z0-9_.-]{0,63}$"#, options: .regularExpression) == provider.startIndex..<provider.endIndex,
                accountID.range(of: #"^[0-9a-fA-F]{16,64}$"#, options: .regularExpression) == accountID.startIndex..<accountID.endIndex
            else { throw Failure.invalidInventory }

            // Magpie's stable login IDs are opaque. The display tuple never includes its account labels or identifiers.
            let id = SHA256.hash(data: Data(("magpie-account/" + provider + "/" + accountID.lowercased()).utf8))
                .map { String(format: "%02x", $0) }.joined()
            let account = Account(
                id: id, providerDisplayName: providerNames[provider] ?? "Magpie",
                alias: String(id.prefix(8)).uppercased(), isEnabled: isEnabled)
            if let existing = accounts[id], existing != account { throw Failure.invalidInventory }
            accounts[id] = account
        }
        return accounts.values.sorted {
            ($0.providerDisplayName, $0.id) < ($1.providerDisplayName, $1.id)
        }
    }

    private final class NoRedirectOrAuthentication: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
}
