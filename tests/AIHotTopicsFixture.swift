import Foundation

@main enum Main {
    static func main() throws {
        let json = """
            {"schemaVersion":1,"count":1,"items":[{"rank":1,"id":"fixture","title":"Synthetic topic",
            "source":{"name":"Fixture"},"links":{"aihot":"https://aihot.news/items/fixture","original":"https://example.com/article"},
            "sourceCount":3,"latestAt":"2026-09-14T12:20:22.000Z"}]}
            """
        let data = Data(json.utf8)
        let page = try AIHotTopicsPage.decode(data)
        precondition(page.count == 1 && page.items[0].sourceCount == 3)
        for invalid in [
            json.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2"),
            json.replacingOccurrences(of: "\"count\":1", with: "\"count\":2"),
            json.replacingOccurrences(of: "\"rank\":1", with: "\"rank\":11"),
            json.replacingOccurrences(of: "https://aihot.news/items/fixture", with: "https://example.com/items/fixture"),
            json.replacingOccurrences(of: "https://example.com/article", with: "file:///tmp/example"),
        ] {
            precondition((try? AIHotTopicsPage.decode(Data(invalid.utf8))) == nil)
        }
        precondition((try? AIHotTopicsPage.decode(Data(repeating: 32, count: 524_289))) == nil)
        let empty = try AIHotTopicsPage.decode(Data(#"{"schemaVersion":1,"count":0,"items":[]}"#.utf8))
        precondition(empty.items.isEmpty)
        precondition(AIHotTopicsClient.endpoint.query == nil, "hot-topics does not accept limit or invented filters")
        precondition(AIHotTopicsClient.refreshDelay("public, max-age=60, s-maxage=600") == 600)
        precondition(AIHotTopicsClient.refreshDelay("s-maxage=1") == 300)
        precondition(AIHotTopicsClient.refreshDelay("s-maxage=nan") == 300)
        precondition(AIHotTopicsClient.retryDelay("900") == 900)
        precondition(AIHotTopicsClient.retryDelay("bad") == 300)
        let now = ISO8601DateFormatter().date(from: "2026-09-14T12:00:00Z")!
        precondition(AIHotTopicsClient.retryDelay("Mon, 14 Sep 2026 12:10:00 GMT", now: now) == 600)
        try resetNewsContract()
        print("aihot-topics-fixture: ok")
    }

    private static func resetNewsContract() throws {
        let json = #"""
            {"schemaVersion":1,"timezone":"Asia/Shanghai","count":2,"checkedAt":"2026-11-24T08:50:22.312+08:00",
            "monitor":{"status":"healthy"},"events":[
              {"id":"confirmed","type":"direct_reset","status":"confirmed","confirmationBasis":"source_post",
               "createdAt":"2026-11-24T03:00:00+08:00","updatedAt":"2026-11-24T04:18:00+08:00","confirmedAt":"2026-11-24T04:16:00+08:00",
               "presentation":{"status":"confirmed","scopeKnown":true,"scopeLabel":"Antigravity users","productsZh":"Gemini"},
               "posts":[{"publishedAt":"2026-11-24T04:16:00+08:00","url":"https://x.com/provider/status/1234567890"}]},
              {"id":"pending","type":"reset_credit","status":"announced","confirmationBasis":null,
               "createdAt":"2026-11-24T04:49:00+08:00","confirmedAt":null,
               "presentation":{"status":"likely_completed","scopeKnown":false,"scopeLabel":"not a known audience"},
               "estimate":{"from":"2026-11-24T05:00:00+08:00","through":"2026-11-24T16:49:00+08:00","basis":"assumed"},
               "posts":[{"publishedAt":"2026-11-24T04:49:00+08:00","url":"https://x.com.evil.test/provider/status/1234567891",
                         "originalText":"Untrusted text ignored by the consumer"}]}
            ]}
            """#
        let now = ISO8601DateFormatter().date(from: "2026-11-24T09:00:00+08:00")!
        let page = try AIHotProviderResetNews.Page.decode(Data(json.utf8), now: now)
        precondition(page.count == 2 && page.monitor?.status == .healthy)
        precondition(page.latestConfirmed?.id == "confirmed" && page.latestConfirmed?.statedScope == "Antigravity users")
        precondition(page.latestConfirmed?.sourcePost?.absoluteString == "https://x.com/provider/status/1234567890")
        precondition(page.latestPending?.id == "pending" && page.latestPending?.type == .resetCredit)
        precondition(page.latestPending?.statedScope == nil && page.latestPending?.sourcePost == nil)
        precondition(page.latestPending?.estimatedWindow != nil, "a passed estimate must remain pending without source confirmation")
        for invalid in [
            json.replacingOccurrences(of: "\"count\":2", with: "\"count\":3"),
            json.replacingOccurrences(of: "\"Asia/Shanghai\"", with: "\"UTC\""),
            json.replacingOccurrences(of: "\"id\":\"pending\"", with: "\"id\":\"confirmed\""),
            json.replacingOccurrences(of: "T04:16:00+08:00", with: "T16:16:00+08:00"),
            json.replacingOccurrences(of: "\"direct_reset\"", with: "\"unknown_event\""),
        ] {
            precondition((try? AIHotProviderResetNews.Page.decode(Data(invalid.utf8), now: now)) == nil)
        }
        let empty = try AIHotProviderResetNews.Page.decode(Data(#"{"schemaVersion":1,"timezone":"Asia/Shanghai","checkedAt":null,"count":0,"events":[]}"#.utf8))
        precondition(empty.latestConfirmed == nil && empty.latestPending == nil)
        precondition(AIHotProviderResetNews.Provider.grokBot.recentURL.path == "/api/v1/grok-bot-resets/recent")
        precondition(AIHotProviderResetNews.Provider.claude.historyURL.path == "/claude-reset")
        precondition(AIHotProviderResetNews.Client.minimumInterval == 600)
    }
}
