#!/usr/bin/env python3
"""Offline production client launcher checks; no real Keychain, network or GUI."""
import os
from pathlib import Path
import subprocess
import tempfile
ROOT = Path(__file__).resolve().parent.parent
STUBS = r'''import AppKit
import Foundation

enum AntigravityProxyProvider: String, CaseIterable { case antigravity, claude, kimi, xai }
enum AntigravityProxyFailure: Error { case unavailable, connection, storage }
enum TerminalLauncherError: Error { case launchFailed }
struct TerminalAppLauncher { static func shellQuote(_ x: String) -> String { "'" + x.replacingOccurrences(of: "'", with: "'\\''") + "'" } }
struct TerminalLaunchSession { let scriptURL: URL; static func create(command: String) throws -> Self { fatalError("GUI must not open") } }
enum CodexExecutable { static func bundledPath() -> String? { ProcessInfo.processInfo.environment["FIXTURE_CLI"] }; static func path() -> String? { nil } }
struct AntigravityProxyKeychain { func read(_ name: String) throws -> Data? { guard name == "client-key" else { fatalError("provider credentials must not be read") }; return Data(String(repeating: "fixture_", count: 5).utf8) } }
enum DispatchParticipationPaths { static func supportDirectory() -> URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["FIXTURE_ROOT"]!) } }
enum DispatchParticipationSync {
    static func readBoundedRegularFile(_ url: URL, maximumBytes: Int, allowMissing: Bool) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let d = try Data(contentsOf: url); guard d.count <= maximumBytes else { throw AntigravityProxyFailure.storage }; return d
    }
    static func writePrivateProxyPreferences(_ data: Data, at url: URL) throws { try data.write(to: url, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
}
struct TokenMonitorURLSessionTransport {
    struct Response { let statusCode: Int; let body: Data }
    init(configuration: URLSessionConfiguration) {}
    func send(_ request: URLRequest, maximumResponseBytes: Int) async throws -> Response {
        precondition(request.url?.host == "127.0.0.1")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + String(repeating: "fixture_", count: 5))
        return Response(statusCode: 200, body: Data(#"{"object":"list","data":[{"id":"fixture-model"}]}"#.utf8))
    }
}
@main struct Fixture {
    static func main() async throws {
        let root = DispatchParticipationPaths.supportDirectory()
        let profile = root.appendingPathComponent("profiles/agy")
        try ProviderProxyClientLauncher.prepareAgyProfile(profile)
        let file = profile.appendingPathComponent("antigravity-cli/settings.json")
        let bytes = try Data(contentsOf: file)
        let object = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        precondition(object["modelProvider"] as? String == "gemini")
        precondition(!String(decoding: bytes, as: UTF8.self).contains("fixture_"))
        let link = root.appendingPathComponent("profiles/linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: profile)
        do { try ProviderProxyClientLauncher.prepareAgyProfile(link); fatalError("symlink accepted") } catch {}
        let isolated = root.appendingPathComponent("proxy-clients/codex-claude", isDirectory: true)
        try ProviderProxyClientLauncher.preparePrivateDirectory(isolated)
        let privateLink = root.appendingPathComponent("proxy-clients/linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: privateLink, withDestinationURL: isolated)
        do { try ProviderProxyClientLauncher.preparePrivateDirectory(privateLink); fatalError("private symlink accepted") } catch {}
        print("PASS: directory-hinted private profile creation and symlink rejection")
        let result = await ProviderProxyClientLauncher.runCodex(provider: .claude, model: "fixture-model", workingDirectory: root)
        precondition(result == 0, "isolated child environment or arguments incorrect: exit \(result)")
        let invalid = await ProviderProxyClientLauncher.runCodex(provider: .claude, model: "missing-model", workingDirectory: root)
        precondition(invalid == 1, "unlisted model must not launch")
        do { _ = try await ProviderProxyClientLauncher.catalog(endpoint: "https://example.invalid", key: "fixture"); fatalError("remote endpoint accepted") } catch {}
        print("PASS: production client launcher isolates credentials/profile, rejects symlink/remote endpoint/unknown model; mock catalog and Keychain only")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="agb-client-") as folder:
    folder = Path(folder).resolve()
    (folder / "stubs.swift").write_text(STUBS)
    fake = folder / "fake-codex"
    # Foundation and shells may spell the same directory with a trailing slash
    # or a /tmp alias; compare identity while still rejecting another profile.
    fake.write_text("#!/bin/sh\n[ \"$CODEX_HOME\" -ef \"$PWD/proxy-clients/codex-claude\" ] || exit 31\n[ -n \"$AIGOODBRO_PROXY_KEY\" ] || exit 32\n[ -z \"${OPENAI_API_KEY-}\" ] || exit 33\n[ \"$1\" = -m ] && [ \"$2\" = fixture-model ] || exit 34\ncase \"$*\" in *fixture_fixture*) exit 35;; esac\nexit 0\n")
    fake.chmod(0o700)
    env = dict(os.environ, FIXTURE_ROOT=str(folder), FIXTURE_CLI=str(fake), OPENAI_API_KEY="must-not-inherit")
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    services = ROOT / "Sources/CodexUsageWidget/Services"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-sdk", sdk, "-module-cache-path", str(folder / "cache"),
                    str(services / "ProviderProxyClientLauncher.swift"), str(services / "MagpieAccountReader.swift"),
                    str(folder / "stubs.swift"), "-o", str(folder / "fixture")], check=True)
    subprocess.run([str(folder / "fixture")], env=env, check=True)
    child_env = {"CODEX_HOME": str(folder / "proxy-clients/codex-claude") + "/", "AIGOODBRO_PROXY_KEY": "fixture-key"}
    subprocess.run([str(fake), "-m", "fixture-model"], cwd=folder, env=child_env, check=True)
    child_env["CODEX_HOME"] = str(folder / "profiles/agy")
    wrong_profile = subprocess.run([str(fake), "-m", "fixture-model"], cwd=folder, env=child_env, check=False)
    assert wrong_profile.returncode == 31, "different profile must still fail isolation check"
    print("PASS: profile identity check accepts a trailing slash and rejects a different directory")
