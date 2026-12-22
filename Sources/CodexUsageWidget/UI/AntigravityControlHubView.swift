import AppKit
import SwiftUI

struct AntigravityControlHubCard: View {
    let language: WidgetLanguage
    let openPlanner: () -> Void
    let openGrok: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            LocalCLIIcon(kind: .antigravity)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(language.text("反重力控制中枢", "Antigravity Control Hub"))
                    .font(.headline)
                Text(language.text("Orchestrator Carbon 出方案 · Codex / Kimi 执行", "Orchestrator Carbon plans · Codex / Kimi execute"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button(language.text("Grok · 待你核验", "Grok · Verify manually"), action: openGrok)
                .controlSize(.small)
                .help(language.text("打开 Grok 工作区", "Open the Grok workspace"))
                .accessibilityIdentifier("workspace.antigravity-control-hub.grok")
            Button(language.text("出方案", "Plan a task"), action: openPlanner)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("workspace.antigravity-control-hub.plan")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .sectionBackground()
    }
}

@MainActor
struct AntigravityControlHubSheet: View {
    private typealias Hub = AntigravityControlHub

    private struct Target: Hashable {
        let project: String
        let executor: Hub.Executor
    }

    private struct Submission {
        let requestID: UUID
        var taskID: String?
    }

    let language: WidgetLanguage
    let isPreview: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var draft = ""
    @State private var plan = ""
    @State private var conversationID: UUID?
    @State private var planningTask: Task<Void, Never>?
    @State private var submittingTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var copied = false
    @State private var options: Hub.ExecutionOptions?
    @State private var optionsUnavailable = false
    @State private var optionsRequestID: UUID?
    @State private var project: String?
    @State private var executor: Hub.Executor?
    @State private var submissions: [Target: Submission] = [:]
    @State private var failedSubmission: Target?

    private var isPlanning: Bool { planningTask != nil }
    private var isSubmitting: Bool { submittingTask != nil }
    private var isBusy: Bool { isPlanning || isSubmitting }
    private var target: Target? {
        guard let project, let executor else { return nil }
        return Target(project: project, executor: executor)
    }
    private var submittedTaskID: String? { target.flatMap { submissions[$0]?.taskID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(language.text("反重力控制中枢", "Antigravity Control Hub"))
                    .font(.headline)
                Spacer()
                Button(language.text("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isBusy)
            }

            Text(language.text("你想完成什么？", "What do you want to accomplish?"))
                .font(.subheadline.weight(.medium))
            TextEditor(text: $draft)
                .font(.body)
                .padding(5)
                .frame(height: 88)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(.quaternary) }
                .accessibilityLabel(language.text("任务描述", "Task description"))
                .disabled(isBusy)

            HStack {
                Button(language.text("生成方案", "Generate plan"), action: startPlanning)
                    .buttonStyle(.borderedProminent)
                    .disabled(isPreview || isBusy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isPlanning {
                    ProgressView().controlSize(.small)
                    Text(language.text("Carbon 正在出方案…", "Carbon is planning…"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !plan.isEmpty {
                    Button(copied ? language.text("已复制", "Copied") : language.text("复制方案", "Copy plan")) {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(plan, forType: .string)
                    }
                    .disabled(isPreview)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(WorkspaceStatusForeground.warning)
            }

            if plan.isEmpty {
                Spacer(minLength: 12)
            } else {
                ScrollView {
                    Text(plan)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("workspace.antigravity-control-hub.result")
            }

            Divider()
            if !plan.isEmpty { dispatchControls }
            HStack(spacing: 10) {
                Text(
                    language.text(
                        "在派单台批准后执行。Grok · 待你核验。",
                        "Approve the task in the dispatch board to run it. Grok is pending your verification."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(language.text("打开派单台", "Open dispatch board"), action: openDispatchBoard)
                    .disabled(isPreview)
            }
        }
        .padding(16)
        .frame(width: 620, height: 510)
        .interactiveDismissDisabled(isBusy)
        .task(id: optionsRequestID) {
            if optionsRequestID != nil { await loadOptions() }
        }
        .onDisappear {
            planningTask?.cancel()
            submittingTask?.cancel()
        }
    }

    @ViewBuilder private var dispatchControls: some View {
        if let options, !options.projects.isEmpty, !options.agents.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Picker(language.text("项目", "Project"), selection: $project) {
                    Text(language.text("请选择", "Select")).tag(String?.none)
                    ForEach(options.projects, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
                }
                Picker(language.text("执行者", "Executor"), selection: $executor) {
                    Text(language.text("请选择", "Select")).tag(Hub.Executor?.none)
                    ForEach(options.agents) { Text($0.displayName).tag(Optional($0)) }
                }
                if isSubmitting { ProgressView().controlSize(.small) }
                Button(language.text("提交待审批", "Submit for approval"), action: submitPlan)
                    .disabled(target == nil || submittedTaskID != nil)
                    .accessibilityIdentifier("workspace.antigravity-control-hub.submit")
            }
            .disabled(isPreview || isBusy)
            if let submittedTaskID {
                Text(language.text("待审批 · \(submittedTaskID)", "Awaiting approval · \(submittedTaskID)"))
                    .font(.caption)
                    .textSelection(.enabled)
            } else if let target, failedSubmission == target {
                Text(language.text("提交结果未确认。重试会沿用同一请求。", "Submission could not be confirmed. Retrying reuses the same request."))
                    .font(.caption)
                    .foregroundStyle(WorkspaceStatusForeground.warning)
            }
        } else if optionsUnavailable || options != nil {
            HStack(spacing: 8) {
                Text(language.text("暂未取得派单项目和执行者。", "No dispatch projects and executors are available."))
                    .foregroundStyle(.secondary)
                Button(language.text("刷新派单选项", "Refresh dispatch options")) { requestOptions() }
                    .disabled(isPreview)
            }
            .font(.caption)
        } else {
            ProgressView(language.text("正在读取派单选项…", "Loading dispatch options…"))
                .controlSize(.small)
        }
    }

    private func startPlanning() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isPreview, !isBusy, !text.isEmpty else { return }
        plan = ""
        copied = false
        errorMessage = nil
        optionsRequestID = nil
        options = nil
        project = nil
        executor = nil
        submissions = [:]
        failedSubmission = nil
        planningTask = Task { @MainActor in
            defer { planningTask = nil }
            do {
                let answer = try await AntigravityControlHub.shared.plan(text, conversationID: conversationID)
                try Task.checkCancellation()
                conversationID = answer.conversationID
                plan = answer.text
                requestOptions()
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = language.text(
                    "暂时无法取得反重力方案。请检查 agy 连接，再重试。",
                    "Antigravity could not return a plan. Check the agy connection and try again."
                )
            }
        }
    }

    private func requestOptions() {
        guard !isPreview, !plan.isEmpty else { return }
        optionsUnavailable = false
        options = nil
        optionsRequestID = UUID()
    }

    private func loadOptions() async {
        do {
            let available = try await Hub.executionOptions()
            try Task.checkCancellation()
            options = available
            project = available.projects.count == 1 ? available.projects.first : nil
            executor = available.agents.contains(.codex) ? .codex : available.agents.first
        } catch {
            guard !Task.isCancelled else { return }
            optionsUnavailable = true
        }
    }

    private func submitPlan() {
        guard !isPreview, !isBusy, let target, submittedTaskID == nil, !plan.isEmpty else { return }
        let text = plan
        let submission = submissions[target] ?? Submission(requestID: UUID())
        submissions[target] = submission
        failedSubmission = nil
        submittingTask = Task { @MainActor in
            defer { submittingTask = nil }
            do {
                let taskID = try await Hub.submit(
                    text: text, project: target.project, executor: target.executor, requestID: submission.requestID)
                try Task.checkCancellation()
                submissions[target]?.taskID = taskID
            } catch {
                guard !Task.isCancelled else { return }
                failedSubmission = target
            }
        }
    }

    private func openDispatchBoard() {
        guard !isPreview, let url = URL(string: "http://127.0.0.1:8787/") else { return }
        openURL(url)
    }
}
