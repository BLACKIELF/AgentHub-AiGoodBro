import SwiftUI

struct ProviderResetNewsView: View {
    let language: WidgetLanguage
    let isPreview: Bool
    @ObservedObject private var store = AIHotProviderResetNewsStore.shared

    private typealias Provider = AIHotProviderResetNews.Provider
    private typealias Event = AIHotProviderResetNews.Event

    var body: some View {
        if !isPreview {
            VStack(alignment: .leading, spacing: 8) {
                Text(language.text("公开重置 · AIHOT", "Public reset news · AIHOT"))
                    .font(.caption.weight(.semibold))
                    .help(language.text("时间为北京时间；个人额度以账号页面为准。", "Times are in Beijing time. Check your account for your own allowance."))
                ForEach(Provider.allCases) { provider in
                    feedRow(provider)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task {
                while !Task.isCancelled {
                    await store.refresh()
                    do { try await Task.sleep(nanoseconds: 600_000_000_000) } catch { return }
                }
            }
        }
    }

    private func feedRow(_ provider: Provider) -> some View {
        let feed = store.feeds[provider]
        let confirmed = feed?.page?.latestConfirmed
        let pending = feed?.page?.latestPending
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(providerName(provider)).font(.caption.weight(.medium))
                Spacer(minLength: 8)
                Link(language.text("历史", "History"), destination: provider.historyURL)
                    .font(.caption2)
                    .accessibilityLabel(language.text("查看 \(providerName(provider)) 重置历史", "View \(providerName(provider)) reset history"))
            }
            if let confirmed { eventRow(confirmed) }
            if let pending { eventRow(pending) }
            if let status = feedStatus(feed, hasEvents: confirmed != nil || pending != nil) {
                Text(status).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func feedStatus(_ feed: AIHotProviderResetNewsStore.Feed?, hasEvents: Bool) -> String? {
        if (feed?.failures ?? 0) > 0 {
            return hasEvents
                ? language.text("更新失败 · 显示上次记录", "Update failed · Previous records")
                : language.text("暂时无法读取来源", "Source unavailable")
        }
        if feed?.page == nil { return language.text("等待读取", "Awaiting update") }
        if let status = feed?.page?.monitor?.status, status != .healthy {
            return language.text("来源监控有延迟或待核对", "Source monitoring is delayed or awaiting verification")
        }
        return hasEvents ? nil : language.text("暂无近期公开消息", "No recent public updates")
    }

    private func providerName(_ provider: Provider) -> String {
        switch provider {
        case .antigravity: return language.text("反重力", "Antigravity")
        case .claude: return "Claude Code"
        case .grokBot: return "Grok Bot"
        }
    }

    private func eventRow(_ event: Event) -> some View {
        let source = event.sourcePost
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(eventHeader(event)).font(.caption2)
                if let source {
                    Link(language.text("X 原帖", "X source"), destination: source)
                        .font(.caption2)
                        .fixedSize()
                }
            }
            let scope = event.statedScope ?? language.text("适用范围未说明", "Scope unspecified")
            Text(verbatim: [scope, event.statedProducts].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(2)
            if let estimate = event.estimatedWindow {
                let forecast = time(estimate.lowerBound) + "–" + time(estimate.upperBound)
                Text(language.text("AIHOT 预计 ", "AIHOT estimate ") + forecast)
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func eventHeader(_ event: Event) -> String {
        let kind = event.type == .resetCredit ? language.text("重置卡", "Reset credits") : language.text("额度重置", "Quota reset")
        if event.status == .confirmed {
            switch event.confirmationBasis {
            case .sourcePost:
                let stamp = event.confirmedAt.map { " · " + language.text("确认帖 ", "Confirmation post ") + time($0) } ?? ""
                return kind + " · " + language.text("公开确认", "Public confirmation") + stamp
            case .receiptReview:
                return kind + " · " + language.text("AIHOT 核对", "Verified by AIHOT")
            case nil:
                return kind + " · " + language.text("待核对", "Awaiting verification")
            }
        }
        let announcementDate = event.createdAt.map { " · " + language.text("预告帖 ", "Announcement post ") + time($0) } ?? ""
        switch event.presentation?.status {
        case .inProgress:
            return kind + " · " + language.text("正在下发", "Rollout reported") + announcementDate
        case .expiredUnconfirmed, .likelyCompleted:
            return kind + " · " + language.text("预计时段已过 · 未确认", "Estimate passed · Unconfirmed") + announcementDate
        default:
            return kind + " · " + language.text("已预告", "Announced") + announcementDate
        }
    }

    private func time(_ value: Date) -> String {
        PublicResetAnnouncementPresentation.compactEventTime(value, language: language)
    }
}
