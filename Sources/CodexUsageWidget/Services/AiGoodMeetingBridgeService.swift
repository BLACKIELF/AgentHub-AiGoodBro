import AppKit
import Darwin

/// Read-only aigood-link-v1 client. Never passes a URL or file supplied by a meeting to a shell.
struct AiGoodMeetingBridgeService: Sendable {
    static let bundleID = "com.meetily.ai"

    enum Action: String {
        case open = "aigoodmeeting://open"
        case record = "aigoodmeeting://record/start"
    }

    enum Route: Equatable {
        case open
        case handoff(String)  // relative to handoff, always revalidated before use
    }

    struct Status: Decodable, Equatable {
        struct Meeting: Decodable, Equatable, Identifiable {
            let id, title: String
            let updatedAt: Date
            let hasTranscript, hasSummary: Bool
        }
        let schemaVersion: Int
        let app, version, bundleId: String
        let updatedAt: Date
        let isRecording: Bool
        let activeMeetingId: String?
        let recentMeetings: [Meeting]
    }

    struct Manifest: Decodable, Equatable, Identifiable {
        let schemaVersion: Int
        let handoffId, sourceApp, sourceVersion: String
        let createdAt: Date
        let meetingId, meetingTitle: String
        let meetingDate: Date
        let transcriptChars: Int
        let hasSummary: Bool
        let contextMarkdownPath, suggestedPrompt, deepLinkBack: String
        var id: String { handoffId }
        var location: String { "inbox/\(id)/manifest.json" }
    }

    struct Preview: Equatable {
        let manifest: Manifest
        let markdown: String
        var clipboardText: String {
            manifest.suggestedPrompt.isEmpty ? markdown : manifest.suggestedPrompt + "\n\n" + markdown
        }
    }

    private let root: String
    private static let jsonLimit = 256 * 1024
    private static let markdownLimit = 8 * 1024 * 1024

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let value = environment["AIGOOD_SUITE_DIR"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AiGoodSuite").path
        root = value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    @MainActor
    static func applicationURL(workspace: NSWorkspace = .shared) -> URL? {
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID),
            Bundle(url: url)?.bundleIdentifier == bundleID
        else { return nil }
        return url
    }

    @MainActor
    static func launch(_ action: Action, application: URL?, completion: @escaping (Bool) -> Void) {
        guard let application, Bundle(url: application)?.bundleIdentifier == bundleID,
            let url = URL(string: action.rawValue)
        else {
            completion(false)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) { running, error in
            DispatchQueue.main.async { completion(running?.bundleIdentifier == bundleID && error == nil) }
        }
    }

    func route(_ url: URL) -> Route? {
        if url.absoluteString == "aigoodbro-next://open" { return .open }
        guard url.absoluteString.utf8.count <= 16_384,
            url.absoluteString.hasPrefix("aigoodbro-next://meeting-handoff?manifest="),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.fragment == nil,
            let items = parts.queryItems, items.count == 1, items[0].name == "manifest",
            let path = items[0].value, path.hasPrefix(root + "/handoff/")
        else { return nil }
        let relative = String(path.dropFirst(root.count + "/handoff/".count))
        guard validLocation(relative), let fd = descriptor("handoff/" + relative, directory: false) else { return nil }
        defer { close(fd) }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG, attributes.st_nlink == 1 else { return nil }
        return .handoff(relative)
    }

    private func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 255
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }

    private func validLocation(_ value: String) -> Bool {
        if value == "latest.json" { return true }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "inbox" && validID(String(parts[1])) && parts[2] == "manifest.json"
    }

    /// Walk from the filesystem root, pinning each parent. A preflight realpath check alone
    /// would allow a directory to be swapped for a symlink between validation and reading.
    private func descriptor(_ relative: String, directory: Bool) -> Int32? {
        guard root.first == "/", !root.utf8.contains(0) else { return nil }
        // Foundation shortens the macOS temporary directories even after resolving links.
        // Start at their physical system paths, never follow a link supplied by the packet.
        let physicalRoot = root.hasPrefix("/var/") || root.hasPrefix("/tmp/") ? "/private" + root : root
        let segments = (physicalRoot + "/" + relative).dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var fd = Darwin.open("/", flags | O_DIRECTORY)
        guard fd >= 0 else { return nil }
        for (index, part) in segments.enumerated() {
            guard !part.isEmpty, part != ".", part != "..", !part.utf8.contains(0) else {
                close(fd)
                return nil
            }
            let needsDirectory = directory || index < segments.count - 1
            let next = Darwin.openat(fd, String(part), flags | (needsDirectory ? O_DIRECTORY : 0))
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        return fd
    }

    private func read(_ relative: String, limit: Int) -> Data? {
        guard let fd = descriptor(relative, directory: false) else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
            info.st_size > 0, info.st_size <= limit
        else { return nil }
        var data = Data(count: Int(info.st_size))
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(fd, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard complete, fstat(fd, &info) == 0, info.st_size == data.count else { return nil }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        guard let data = read(path, limit: Self.jsonLimit) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(value, strategy: .iso8601) { return date }
            return try Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        return try? decoder.decode(type, from: data)
    }

    func status() -> Status? {
        guard let value = decode(Status.self, "status/aigoodmeeting-status.json"),
            value.schemaVersion == 1, value.app == "AiGoodMeeting", value.bundleId == Self.bundleID,
            !value.version.isEmpty
        else { return nil }
        return value
    }

    func manifest(at location: String) -> Manifest? {
        guard validLocation(location), let item = decode(Manifest.self, "handoff/" + location),
            item.schemaVersion == 1, item.sourceApp == "AiGoodMeeting", !item.sourceVersion.isEmpty,
            validID(item.id), location == "latest.json" || location == item.location,
            !item.meetingId.isEmpty, item.transcriptChars >= 0,
            item.contextMarkdownPath == root + "/handoff/inbox/" + item.id + "/meeting-context.md"
        else { return nil }
        return item
    }

    func preview(at location: String) -> Preview? {
        guard let item = manifest(at: location),
            let data = read("handoff/inbox/\(item.id)/meeting-context.md", limit: Self.markdownLimit),
            let text = String(data: data, encoding: .utf8), !text.utf8.contains(0)
        else { return nil }
        return Preview(manifest: item, markdown: text)
    }

    struct InboxEntry: Identifiable {
        let manifest: Manifest
        let location: String
        var id: String { manifest.id }
    }

    func inbox() -> [InboxEntry] {
        let latest = manifest(at: "latest.json")
        var packets = [InboxEntry]()
        if let latest { packets.append(InboxEntry(manifest: latest, location: "latest.json")) }
        guard let fd = descriptor("handoff/inbox", directory: true) else { return packets }
        guard let stream = fdopendir(fd) else {
            close(fd)
            return packets
        }
        defer { closedir(stream) }
        var entries = [(String, time_t)]()
        while let entry = readdir(stream), entries.count < 4096 {
            var raw = entry.pointee.d_name
            let name = withUnsafeBytes(of: &raw) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            var info = stat()
            guard validID(name), name != latest?.id, fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                info.st_mode & S_IFMT == S_IFDIR
            else { continue }
            entries.append((name, info.st_mtimespec.tv_sec))
        }
        for (id, _) in entries.sorted(by: { $0.1 > $1.1 }).prefix(32) {
            if let item = manifest(at: "inbox/\(id)/manifest.json") { packets.append(InboxEntry(manifest: item, location: item.location)) }
        }
        return packets.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }
}
