import Combine
import Foundation

/// Public reports from AIHOT. An event contains no information on a local account.
/// AIHOT's current usage terms permit personal and internal integrations.
enum AIHotProviderResetNews {
    enum Provider: String, CaseIterable, Identifiable {
        case antigravity, claude
        case grokBot = "grok-bot"

        var id: String { rawValue }
        var recentURL: URL { URL(string: "https://aihot.news/api/v1/\(rawValue)-resets/recent")! }
        var historyURL: URL { URL(string: "https://aihot.news/\(rawValue)-reset")! }
    }

    struct Headline: Equatable, Sendable {
        enum State: String, Equatable, Sendable { case pending, rollout, confirmed }
        let provider: Provider
        let publishedAt: Date
        let url: URL
        let state: State
        let isResetCredit: Bool

        var postID: String { url.lastPathComponent }

        func isNewer(than existing: PublicResetAnnouncement?) -> Bool {
            guard let existing else { return true }
            let existingPost = existing.source.url?.lastPathComponent
            return postID != existingPost && publishedAt > existing.announcedAt
        }

        func title(_ language: WidgetLanguage) -> String {
            let name: String
            switch provider {
            case .antigravity: name = language.text("反重力", "Antigravity")
            case .claude: name = "Claude Code"
            case .grokBot: name = "Grok Bot"
            }
            return name + " · "
                + (isResetCredit
                    ? language.text("重置卡公告", "Reset-card update")
                    : language.text("额度重置公告", "Quota reset update"))
        }

        func status(_ language: WidgetLanguage) -> String {
            switch state {
            case .pending: return language.text("待确认", "Unconfirmed")
            case .rollout: return language.text("正在下发", "Rollout reported")
            case .confirmed: return language.text("公开确认", "Publicly confirmed")
            }
        }
    }

    struct Page: Decodable {
        let schemaVersion: Int
        let timezone: String
        let checkedAt: Date?
        let count: Int
        let events: [Event]
        let monitor: Monitor?

        struct Monitor: Decodable {
            enum Status: String, Decodable { case healthy, delayed, attention, unknown }
            let status: Status
        }

        var latestConfirmed: Event? {
            events.filter { $0.status == .confirmed && $0.confirmationBasis != nil }
                .max { ($0.confirmedAt ?? $0.updateTime) < ($1.confirmedAt ?? $1.updateTime) }
        }

        var latestPending: Event? {
            events.filter { $0.status == .announced || $0.confirmationBasis == nil }
                .max { ($0.createdAt ?? $0.updateTime) < ($1.createdAt ?? $1.updateTime) }
        }

        static func decode(_ data: Data, now: Date = Date()) throws -> Self {
            guard data.count <= Client.maximumBytes else { throw Client.Failure.invalidResponse }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { input in
                let raw = try input.singleValueContainer().decode(String.self)
                guard raw.utf8.count <= 48 else { throw Client.Failure.invalidResponse }
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let fractional = formatter.date(from: raw)
                formatter.formatOptions = [.withInternetDateTime]
                guard let date = fractional ?? formatter.date(from: raw),
                    (0...4_102_444_800).contains(date.timeIntervalSince1970)
                else { throw Client.Failure.invalidResponse }
                return date
            }
            let page = try decoder.decode(Self.self, from: data)
            let latestReport = now.addingTimeInterval(300)
            guard page.schemaVersion == 1, page.timezone == "Asia/Shanghai",
                page.count == page.events.count, page.count <= 64,
                Set(page.events.map(\.id)).count == page.count,
                page.checkedAt.map({ $0 <= latestReport }) ?? true,
                page.events.allSatisfy({ $0.isValid(latestReport: latestReport) })
            else { throw Client.Failure.invalidResponse }
            return page
        }
    }

    struct Event: Decodable, Identifiable {
        enum Kind: String, Decodable {
            case directReset = "direct_reset"
            case resetCredit = "reset_credit"
        }
        enum Status: String, Decodable { case announced, confirmed }
        enum Basis: String, Decodable {
            case sourcePost = "source_post"
            case receiptReview = "receipt_review"
        }
        struct Presentation: Decodable {
            enum Status: String, Decodable {
                case announced
                case inProgress = "in_progress"
                case confirmed
                case expiredUnconfirmed = "expired_unconfirmed"
                case likelyCompleted = "likely_completed"
            }
            let status: Status
            let scopeKnown: Bool
            let scopeLabel: String?
            let productsZh: String?
        }
        struct Estimate: Decodable {
            enum Basis: String, Decodable {
                case model, source
                case sourceDay = "source_day"
                case history, assumed
            }
            let from: Date?
            let through: Date?
            let basis: Basis
        }
        struct Post: Decodable {
            let publishedAt: Date?
            let url: String
        }

        let id: String
        let type: Kind
        let status: Status
        let createdAt: Date?
        let updatedAt: Date?
        let confirmedAt: Date?
        let confirmationBasis: Basis?
        let presentation: Presentation?
        let estimate: Estimate?
        let posts: [Post]

        var updateTime: Date { updatedAt ?? createdAt ?? confirmedAt ?? .distantPast }

        var statedScope: String? {
            guard let presentation, presentation.scopeKnown else { return nil }
            return Self.cleanText(presentation.scopeLabel)
        }

        var statedProducts: String? { Self.cleanText(presentation?.productsZh) }

        var sourcePost: URL? {
            let anchor = status == .confirmed ? confirmedAt : createdAt
            let post = anchor.flatMap { time in
                posts.first { $0.publishedAt == time && Self.validatedPostURL($0.url) != nil }
            }
            return post.flatMap { Self.validatedPostURL($0.url) }
                ?? posts.lazy.compactMap { Self.validatedPostURL($0.url) }.first
        }

        func headline(provider: Provider) -> Headline? {
            // Use an actual post's timestamp; window estimates, receipt reviews and poll
            // timestamps are not public posts and cannot reorder the combined headline.
            let post = posts.compactMap { post -> (Date, URL)? in
                guard let publishedAt = post.publishedAt, let url = Self.validatedPostURL(post.url) else { return nil }
                return (publishedAt, url)
            }.max { ($0.0, $0.1.absoluteString) < ($1.0, $1.1.absoluteString) }
            guard let (date, url) = post else { return nil }
            let state: Headline.State
            if status == .confirmed, confirmationBasis == .sourcePost, confirmedAt == date {
                state = .confirmed
            } else if presentation?.status == .inProgress {
                state = .rollout
            } else {
                state = .pending
            }
            return Headline(provider: provider, publishedAt: date, url: url, state: state, isResetCredit: type == .resetCredit)
        }

        var estimatedWindow: ClosedRange<Date>? {
            guard status == .announced, let from = estimate?.from, let through = estimate?.through, from <= through else {
                return nil
            }
            return from...through
        }

        fileprivate func isValid(latestReport: Date) -> Bool {
            Self.cleanText(id) != nil && posts.count <= 48
                && [createdAt, updatedAt, confirmedAt].compactMap { $0 }.allSatisfy { $0 <= latestReport }
                && posts.allSatisfy { $0.url.utf8.count <= 512 && ($0.publishedAt.map { $0 <= latestReport } ?? true) }
        }

        private static func cleanText(_ raw: String?) -> String? {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                !value.isEmpty, value.utf8.count <= 240,
                value.unicodeScalars.allSatisfy({
                    !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
                })
            else { return nil }
            return value
        }

        static func validatedPostURL(_ raw: String) -> URL? {
            guard raw.utf8.count <= 512,
                let components = URLComponents(string: raw), components.scheme == "https",
                components.host == "x.com", components.user == nil, components.password == nil,
                components.port == nil, components.query == nil, components.fragment == nil,
                components.percentEncodedPath.range(of: #"^/[A-Za-z0-9_]{1,15}/status/[0-9]{8,25}$"#, options: .regularExpression) != nil
            else { return nil }
            return components.url
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    struct Client {
        static let minimumInterval: TimeInterval = 600
        static let maximumBytes = 512 * 1_024

        enum Failure: Error {
            case invalidResponse, unavailable
            case retryLater(TimeInterval)
        }
        struct Result {
            let page: Page?
            let etag: String?
            let delay: TimeInterval
        }

        private static func checkedETag(_ raw: String?) -> String? {
            guard let raw, !raw.isEmpty, raw.utf8.count <= 512,
                raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            return raw
        }

        func fetch(_ provider: Provider, etag: String?) async throws -> Result {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 20
            let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            let url = provider.recentURL
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("AiGoodBro/1", forHTTPHeaderField: "User-Agent")
            let etag = Self.checkedETag(etag)
            if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.invalidResponse }
            if http.statusCode == 429 || http.statusCode == 503 {
                throw Failure.retryLater(max(Self.minimumInterval, AIHotTopicsClient.retryDelay(http.value(forHTTPHeaderField: "Retry-After"))))
            }
            let delay = max(Self.minimumInterval, AIHotTopicsClient.refreshDelay(http.value(forHTTPHeaderField: "Cache-Control")))
            let receivedETag = Self.checkedETag(http.value(forHTTPHeaderField: "ETag"))
            if http.statusCode == 304, let etag {
                return Result(page: nil, etag: receivedETag ?? etag, delay: delay)
            }
            guard http.statusCode == 200, http.mimeType == "application/json", http.expectedContentLength <= Self.maximumBytes else {
                throw Failure.unavailable
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Self.maximumBytes else { throw Failure.invalidResponse }
                data.append(byte)
            }
            return Result(page: try Page.decode(data), etag: receivedETag, delay: delay)
        }
    }
}

@MainActor
final class AIHotProviderResetNewsStore: ObservableObject {
    static let shared = AIHotProviderResetNewsStore()
    typealias Provider = AIHotProviderResetNews.Provider
    typealias Client = AIHotProviderResetNews.Client

    struct Feed {
        var page: AIHotProviderResetNews.Page?
        var loading = false
        var failures = 0
    }

    @Published private(set) var feeds: [Provider: Feed] = [:]
    private var etags: [Provider: String] = [:]
    private var nextRefresh: [Provider: Date] = [:]

    var latestPublicHeadline: AIHotProviderResetNews.Headline? {
        Provider.allCases.flatMap { provider in
            (feeds[provider]?.page?.events ?? []).compactMap { $0.headline(provider: provider) }
        }.max { ($0.publishedAt, $0.postID) < ($1.publishedAt, $1.postID) }
    }

    func refresh() async {
        for provider in Provider.allCases {
            guard !Task.isCancelled else { return }
            var feed = feeds[provider] ?? Feed()
            guard !feed.loading, Date() >= nextRefresh[provider, default: .distantPast] else { continue }
            nextRefresh[provider] = Date().addingTimeInterval(Client.minimumInterval)
            feed.loading = true
            feeds[provider] = feed
            do {
                let result = try await Client().fetch(provider, etag: etags[provider])
                try Task.checkCancellation()
                if let page = result.page { feed.page = page }
                feed.failures = 0
                etags[provider] = result.etag
                nextRefresh[provider] = Date().addingTimeInterval(result.delay)
            } catch {
                if !Task.isCancelled {
                    feed.failures = min(feed.failures + 1, 5)
                    let backoff = Client.minimumInterval * pow(2, Double(feed.failures - 1))
                    var delay = backoff
                    if case Client.Failure.retryLater(let retry) = error { delay = max(backoff, retry) }
                    nextRefresh[provider] = Date().addingTimeInterval(delay)
                }
            }
            feed.loading = false
            feeds[provider] = feed
        }
    }
}
