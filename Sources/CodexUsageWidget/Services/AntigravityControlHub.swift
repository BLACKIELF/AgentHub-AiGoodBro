import Foundation

actor AntigravityControlHub {
    static let shared = AntigravityControlHub()
    static let model = "gemini-pro-orchestrator"
    static let maximumRequestBytes = 8_000

    struct Answer: Equatable, Sendable {
        let text: String
        let conversationID: UUID
    }

    enum Failure: Error, Equatable {
        case unavailableBeforeStart
        case busy
        case invalidResponse
        case dispatchUnavailable
    }

    enum Executor: String, CaseIterable, Identifiable, Sendable {
        case codex, kimi

        var id: String { rawValue }
        var displayName: String { self == .codex ? "Codex" : "Kimi" }
    }

    struct ExecutionOptions: Sendable {
        let projects: [String]
        let agents: [Executor]
    }

    private struct PromptEvent: Encodable {
        struct Message: Encodable { let content: String }
        let event = "user"
        let message: Message
    }

    private struct StreamEvent: Decodable {
        struct Result: Decodable {
            let conversationId: UUID
            let status: String
            let response: String

            enum CodingKeys: String, CodingKey {
                case conversationId = "conversation_id"
                case status, response
            }
        }
        let event: String
        let result: Result?
    }

    private struct AvailableRoutes: Decodable {
        let projects: [String]
        let agents: [String]
    }

    private struct DispatchRequest: Encodable {
        let requestId: UUID
        let agent: String
        let project: String
        let prompt: String
    }

    private struct DispatchReceipt: Decodable {
        let id: UUID
        let agent: String
        let project: String
        let state: String
    }

    private final class LoopbackOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    private static let dispatchURL = URL(string: "http://127.0.0.1:8787")!
    private static let permissionSettings = """
        {"agentMode":"","toolPermission":"strict","allowNonWorkspaceAccess":false,"permissions":{"allow":[],"ask":[],"deny":["read_file(*)","write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)","download_url(*)"]}}
        """
    private var planning = false

    func plan(_ userText: String, conversationID: UUID? = nil) async throws -> Answer {
        let text = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= Self.maximumRequestBytes,
            !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" })
        else { throw Failure.unavailableBeforeStart }
        try Task.checkCancellation()
        guard !planning else { throw Failure.busy }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
        ]
        guard
            let executable = candidates.map({ $0.resolvingSymlinksInPath() }).first(where: {
                FileManager.default.isExecutableFile(atPath: $0.path)
            })
        else { throw Failure.unavailableBeforeStart }

        let prompt = """
            你是 AiGoodBro 的反重力思考中枢。只回复文字，负责澄清目标、给出最小方案、建议执行者和验收方法。
            使用与用户相同的语言。执行端可建议 Codex 或 Kimi，Grok 由用户核验。方案提交和执行由用户在派单台确认。
            不使用工具、文件、网络、其他 Agent、定时任务或系统操作。不承诺已经执行。信息不足时说明需要确认什么。

            用户消息：
            \(text)
            """
        var input = try JSONEncoder().encode(PromptEvent(message: .init(content: prompt)))
        input.append(0x0a)
        guard input.count <= 16_384 else { throw Failure.unavailableBeforeStart }
        let payload = input

        planning = true
        defer { planning = false }
        let worker = Task.detached(priority: .userInitiated) {
            var arguments = [
                "--model", Self.model, "--sandbox", "--disable-slash-commands", "--settings", Self.permissionSettings,
                "--print-timeout", "165s", "--input-format", "stream-json", "--output-format", "stream-json",
            ]
            if let conversationID { arguments += ["--conversation", conversationID.uuidString.lowercased()] }

            var environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
            let inherited = ProcessInfo.processInfo.environment
            for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "TMPDIR"] {
                environment[key] = inherited[key]
            }
            try Task.checkCancellation()
            var output = Data()
            _ = try BoundedLocalProcess.run(
                executable: executable, arguments: arguments, environment: environment,
                maximumOutputBytes: 512 * 1024, timeout: 175,
                stream: { output.append($0) }, isCancelled: { Task.isCancelled },
                standardInput: payload, workingDirectory: URL(fileURLWithPath: "/var/empty", isDirectory: true))
            return try Self.decodeAnswer(output, expectedConversation: conversationID)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func decodeAnswer(_ data: Data, expectedConversation: UUID?) throws -> Answer {
        let decoder = JSONDecoder()
        let events = try data.split(separator: 0x0a).map { try decoder.decode(StreamEvent.self, from: Data($0)) }
        let terminal = events.filter { $0.event == "result" }
        guard terminal.count == 1, events.last?.event == "result",
            let result = terminal.first?.result, result.status == "SUCCESS",
            expectedConversation == nil || result.conversationId == expectedConversation
        else { throw Failure.invalidResponse }
        let text = result.response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 48 * 1024 else { throw Failure.invalidResponse }
        return Answer(text: text, conversationID: result.conversationId)
    }

    static func executionOptions() async throws -> ExecutionOptions {
        let url = dispatchURL.appendingPathComponent("api/overview")
        let data = try await loopback(URLRequest(url: url, timeoutInterval: 6))
        let routes = try JSONDecoder().decode(AvailableRoutes.self, from: data)
        let projects = Set(routes.projects.filter { validProject($0) }).sorted()
        let agents = Executor.allCases.filter { routes.agents.contains($0.rawValue) }
        return ExecutionOptions(projects: projects, agents: agents)
    }

    static func submit(text: String, project: String, executor: Executor, requestID: UUID) async throws -> String {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validProject(project), !prompt.isEmpty, prompt.utf8.count <= 48 * 1024 else {
            throw Failure.dispatchUnavailable
        }
        let options = try await executionOptions()
        guard options.projects.contains(project), options.agents.contains(executor) else {
            throw Failure.dispatchUnavailable
        }
        var request = URLRequest(url: dispatchURL.appendingPathComponent("api/tasks"), timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            DispatchRequest(requestId: requestID, agent: executor.rawValue, project: project, prompt: prompt))
        let receipt = try JSONDecoder().decode(DispatchReceipt.self, from: await loopback(request))
        guard receipt.agent == executor.rawValue, receipt.project == project, receipt.state == "awaiting_approval" else {
            throw Failure.invalidResponse
        }
        return receipt.id.uuidString
    }

    private static func validProject(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 120
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func loopback(_ request: URLRequest) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: LoopbackOnly(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == request.url,
            (200..<300).contains(response.statusCode), data.count <= 4 * 1024 * 1024
        else { throw Failure.dispatchUnavailable }
        return data
    }
}
