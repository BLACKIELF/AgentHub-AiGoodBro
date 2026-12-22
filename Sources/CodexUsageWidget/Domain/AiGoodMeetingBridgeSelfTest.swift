import Foundation

@MainActor
enum AiGoodMeetingBridgeSelfTest {
    private typealias Bridge = AiGoodMeetingBridgeService
    private struct Failed: Error { let line: Int }

    static func run() -> Bool {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("meeting-\(UUID().uuidString)")
        let suite = sandbox.appendingPathComponent("Suite 会议")
        let inbox = suite.appendingPathComponent("handoff/inbox")
        let folder = inbox.appendingPathComponent("a-b_1")
        let manifest = folder.appendingPathComponent("manifest.json")
        let latest = suite.appendingPathComponent("handoff/latest.json")
        let context = folder.appendingPathComponent("meeting-context.md")
        let status = suite.appendingPathComponent("status/aigoodmeeting-status.json")
        let service = Bridge(environment: ["AIGOOD_SUITE_DIR": suite.path])
        let relative = "inbox/a-b_1/manifest.json"
        var checks = 0
        func expect(_ condition: Bool, _ line: Int = #line) throws {
            guard condition else { throw Failed(line: line) }
            checks += 1
        }
        func write(_ object: [String: Any], to url: URL) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: url, options: .atomic)
        }
        func route(_ path: String) -> Bridge.Route? {
            var parts = URLComponents(string: "aigoodbro-next://meeting-handoff")!
            parts.queryItems = [URLQueryItem(name: "manifest", value: path)]
            return parts.url.flatMap(service.route)
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: sandbox) }
            try fm.createDirectory(at: status.deletingLastPathComponent(), withIntermediateDirectories: true)
            try expect(service.status() == nil && service.inbox().isEmpty && service.preview(at: relative) == nil)
            try expect(service.route(URL(string: "aigoodbro-next://open")!) == .open)
            for invalid in ["open?extra=1", "open#x", "open:4000", "user@open", "meeting-handoff", "meeting-handoff?manifest=x&manifest=y"] {
                try expect(service.route(URL(string: "aigoodbro-next://" + invalid)!) == nil)
            }
            try expect(service.route(URL(string: Bridge.Action.record.rawValue)!) == nil)
            for action in [Bridge.Action.open, .record] {
                var outcome: Bool?
                Bridge.launch(action, application: nil) { outcome = $0 }
                try expect(outcome == false)
            }
            let timestamp = "2026-12-22T12:00:00Z"
            var snapshot: [String: Any] = [
                "schemaVersion": 1, "app": "AiGoodMeeting", "version": "4.0.0", "bundleId": Bridge.bundleID,
                "updatedAt": "2026-12-22T12:00:00.200Z", "isRecording": true, "activeMeetingId": "m",
                "recentMeetings": [["id": "m", "title": "A", "updatedAt": timestamp, "hasTranscript": true, "hasSummary": false]],
            ]
            try write(snapshot, to: status)
            try expect(service.status()?.isRecording == true && service.status()?.recentMeetings.first?.id == "m")
            snapshot["bundleId"] = "invalid"
            try write(snapshot, to: status)
            try expect(service.status() == nil)
            try Data("{".utf8).write(to: status, options: .atomic)
            try expect(service.status() == nil)
            var record: [String: Any] = [
                "schemaVersion": 1, "handoffId": "a-b_1", "sourceApp": "AiGoodMeeting", "sourceVersion": "4.0.0",
                "createdAt": timestamp, "meetingId": "m", "meetingTitle": "A", "meetingDate": timestamp,
                "transcriptChars": 1, "hasSummary": false, "contextMarkdownPath": context.path,
                "suggestedPrompt": "", "deepLinkBack": "aigoodmeeting://meeting?id=m",
            ]
            try write(record, to: manifest)
            try Data("A".utf8).write(to: context, options: .atomic)
            try expect(route(manifest.path) == .handoff(relative))
            try expect(service.inbox().map(\.id) == ["a-b_1"])
            try write(record, to: latest)
            try expect(route(latest.path) == .handoff("latest.json"))
            try expect(service.inbox().count == 1 && service.preview(at: "latest.json")?.clipboardText == "A")
            try expect(service.preview(at: relative)?.markdown == "A")
            for invalid in [
                relative, manifest.path + "\0", manifest.path + "/x", folder.path + "/../a-b_1/manifest.json",
                inbox.path + "//a-b_1/manifest.json", inbox.path + "/%2E%2E/manifest.json",
                suite.path + "/handoff-other/latest.json", suite.path + "/handoff/../handoff/latest.json", context.path,
            ] { try expect(route(invalid) == nil) }
            for (key, value) in [("sourceApp", "other"), ("handoffId", "../bad"), ("handoffId", "other"), ("contextMarkdownPath", status.path)] {
                var invalid = record
                invalid[key] = value
                try write(invalid, to: manifest)
                try expect(service.preview(at: relative) == nil)
            }
            record["schemaVersion"] = 2
            try write(record, to: manifest)
            try expect(service.manifest(at: relative) == nil)
            try fm.removeItem(at: manifest)
            try fm.createSymbolicLink(at: manifest, withDestinationURL: latest)
            try expect(route(manifest.path) == nil && service.preview(at: relative) == nil)
            try fm.removeItem(at: context)
            try fm.createSymbolicLink(at: context, withDestinationURL: status)
            try expect(service.preview(at: "latest.json") == nil)
            try fm.removeItem(at: context)
            try Data(repeating: 65, count: 8 * 1024 * 1024 + 1).write(to: context, options: .atomic)
            try expect(service.preview(at: "latest.json") == nil)
            let moved = sandbox.appendingPathComponent("moved")
            try fm.moveItem(at: folder, to: moved)
            try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
            try expect(route(manifest.path) == nil && service.preview(at: "latest.json") == nil)
            try fm.removeItem(at: status)
            try fm.createSymbolicLink(at: status, withDestinationURL: latest)
            try expect(service.status() == nil)
            let alias = sandbox.appendingPathComponent("alias")
            try fm.createSymbolicLink(at: alias, withDestinationURL: suite)
            try expect(Bridge(environment: ["AIGOOD_SUITE_DIR": alias.path]).inbox().isEmpty)
            print("meeting-bridge: \(checks) offline checks passed")
            return true
        } catch {
            print("meeting-bridge: isolated check failed at line \((error as? Failed)?.line ?? 0)")
            return false
        }
    }
}
