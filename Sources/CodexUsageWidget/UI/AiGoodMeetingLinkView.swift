import AppKit
import SwiftUI

struct MeetingHandoffRequest: Equatable, Identifiable {
    let id = UUID()
    let location: String
}

struct AiGoodMeetingLinkView: View {
    private typealias Bridge = AiGoodMeetingBridgeService
    let language: WidgetLanguage
    @Binding var request: MeetingHandoffRequest?
    @Environment(\.controlActiveState) private var activity
    @State private var application: URL?
    @State private var status: Bridge.Status?
    @State private var inbox: [Bridge.InboxEntry] = []
    @State private var preview: Bridge.Preview?
    @State private var expanded = false
    @State private var loading = false
    @State private var feedback: String?
    @State private var refresh = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heading.fixedSize()
                    Spacer(minLength: 0)
                    actions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    actions
                }
            }
            if let latest = status?.recentMeetings.max(by: { $0.updatedAt < $1.updatedAt }) {
                HStack(spacing: 6) {
                    Text(language.text("最近会议", "Latest meeting")).foregroundStyle(.secondary)
                    Text(verbatim: latest.title).lineLimit(1).truncationMode(.middle)
                    Text(latest.updatedAt, format: .dateTime.month().day().hour().minute())
                        .foregroundStyle(.secondary).fixedSize()
                }.font(.caption)
            }
            if expanded { details }
            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { WorkspaceGlassSurface(cornerRadius: 12) }
        .task(id: refresh) {
            repeat {
                application = Bridge.applicationURL()
                let includeInbox = expanded
                let (snapshot, items) = await Self.readSnapshot(includeInbox: includeInbox)
                guard !Task.isCancelled else { return }
                status = snapshot
                if includeInbox { inbox = items }
                do { try await Task.sleep(nanoseconds: activity == .inactive ? 30_000_000_000 : 5_000_000_000) } catch { return }
            } while !Task.isCancelled
        }
        .task(id: request) {
            guard let requested = request else { return }
            expanded = true
            loading = true
            preview = nil
            feedback = nil
            refresh = UUID()
            let loaded = await Self.readPreview(requested.location)
            guard !Task.isCancelled, request == requested else { return }
            loading = false
            preview = loaded
            if loaded == nil {
                feedback = language.text("无法读取交接包，请在 AiGoodMeeting 中重新交接。", "Cannot read this handoff. Share it again from AiGoodMeeting.")
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            Label("AiGoodMeeting 4.0", systemImage: "waveform").font(.system(size: 13, weight: .semibold))
            Text(statusLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .help(status?.updatedAt.formatted() ?? statusLabel)
            Button {
                refresh = UUID()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless).help(language.text("刷新会议状态", "Refresh meeting status"))
        }
    }

    private var statusLabel: String {
        guard application != nil else { return language.text("未安装", "Not installed") }
        guard let status else { return language.text("已安装 · 录音状态未知", "Installed · Recording status unknown") }
        let recording = status.isRecording ? language.text("录音中", "Recording") : language.text("未录音", "Not recording")
        return recording + " · " + status.updatedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private var actions: some View {
        HStack(spacing: 7) {
            Button(language.text("打开 AiGoodMeeting", "Open AiGoodMeeting")) { launch(.open) }
                .disabled(application == nil)
            Button {
                launch(.record)
            } label: {
                Label(language.text("开始会议录音", "Start recording"), systemImage: "record.circle")
            }
            .disabled(application == nil)
            Button {
                expanded.toggle()
                request = nil
                preview = nil
                loading = false
                feedback = nil
                refresh = UUID()
            } label: {
                Label(
                    language.text(expanded ? "收起交接包" : "会议交接包", expanded ? "Hide handoffs" : "Handoffs"),
                    systemImage: expanded ? "chevron.up" : "tray")
            }
        }.buttonStyle(.bordered).controlSize(.small)
    }

    @ViewBuilder private var details: some View {
        Divider()
        if !inbox.isEmpty {
            Menu {
                ForEach(inbox) { item in
                    Button {
                        request = MeetingHandoffRequest(location: item.location)
                    } label: {
                        Text(verbatim: item.manifest.meetingTitle + " · " + item.manifest.createdAt.formatted())
                    }
                }
            } label: {
                Text(language.text("选择会议交接包", "Choose a handoff"))
            }.fixedSize()
        } else if preview == nil && !loading {
            Text(language.text("暂无可用交接包", "No handoffs available")).font(.caption).foregroundStyle(.secondary)
        }
        if loading { ProgressView().controlSize(.small) }
        if let preview {
            HStack {
                Text(verbatim: preview.manifest.meetingTitle).font(.headline).lineLimit(1)
                Spacer()
                Text(preview.manifest.meetingDate, style: .date).font(.caption).foregroundStyle(.secondary)
            }
            // Render inert, selectable text. Only the reviewed snapshot is eligible for copying.
            MeetingPlainText(text: preview.clipboardText).frame(height: 185)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(language.text("仅复制预览内容，请在本地 CLI 粘贴并确认发送。", "Paste the reviewed text in your local CLI and confirm there."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(language.text("复制给本地 CLI", "Copy for local CLI")) {
                    let board = NSPasteboard.general
                    board.clearContents()
                    feedback =
                        board.setString(preview.clipboardText, forType: .string)
                        ? language.text("已复制，尚未发送。", "Copied. Nothing was sent.")
                        : language.text("复制失败", "Copy failed")
                }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    private func launch(_ action: Bridge.Action) {
        feedback = nil
        Bridge.launch(action, application: application) { ok in
            if !ok { feedback = language.text("无法打开 AiGoodMeeting，请检查安装。", "Could not open AiGoodMeeting. Check its installation.") }
            refresh = UUID()
        }
    }

    private nonisolated static func readSnapshot(includeInbox: Bool) async -> (Bridge.Status?, [Bridge.InboxEntry]) {
        let service = Bridge()
        return (service.status(), includeInbox ? service.inbox() : [])
    }

    private nonisolated static func readPreview(_ location: String) async -> Bridge.Preview? {
        Bridge().preview(at: location)
    }
}

private struct MeetingPlainText: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            view.font = .systemFont(ofSize: 12)
            view.textContainerInset = NSSize(width: 8, height: 6)
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        view.scrollToBeginningOfDocument(nil)
    }
}
