import SwiftUI

struct MagpieAccountsView: View {
    let language: WidgetLanguage
    let isPreview: Bool

    @State private var expanded = false
    @State private var accounts: [MagpieAccountReader.Account]?
    @State private var refreshID = UUID()
    @State private var activeRefresh: UUID?
    @State private var unavailable = false
    private var loading: Bool { activeRefresh != nil }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(language.text("只读账号清单", "Read-only account list"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            refreshID = UUID()
                        } label: {
                            Label(language.text("刷新", "Refresh"), systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(isPreview || loading)
                    }
                    if loading {
                        ProgressView().controlSize(.small)
                    } else if unavailable {
                        Text(language.text("暂时无法读取本机 Magpie。", "Local Magpie is unavailable."))
                            .foregroundStyle(.secondary)
                    } else if let accounts, accounts.isEmpty {
                        Text(language.text("Magpie 未返回订阅账号。", "Magpie returned no subscription accounts."))
                            .foregroundStyle(.secondary)
                    }
                    if let accounts {
                        ForEach(accounts) { account in
                            HStack(spacing: 8) {
                                Text(verbatim: account.providerDisplayName)
                                Text(verbatim: account.alias).foregroundStyle(.secondary)
                                Spacer()
                                Text(
                                    account.isEnabled
                                        ? language.text("路由已启用", "Routing on")
                                        : language.text("路由已停用", "Routing off")
                                )
                                .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.top, 6)
                .font(.caption)
                .task(id: refreshID) { await refresh() }
            }
        } label: {
            Label(language.text("Magpie 账号", "Magpie accounts"), systemImage: "person.2")
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .sectionBackground()
        .accessibilityIdentifier("workspace.magpie-accounts")
    }

    @MainActor private func refresh() async {
        guard !isPreview else { return }
        let attempt = UUID()
        activeRefresh = attempt
        unavailable = false
        accounts = nil
        defer { if activeRefresh == attempt { activeRefresh = nil } }
        do {
            let result = try await MagpieAccountReader.fetch()
            try Task.checkCancellation()
            guard activeRefresh == attempt else { return }
            accounts = result
        } catch {
            if !Task.isCancelled, activeRefresh == attempt { unavailable = true }
        }
    }
}
