#!/usr/bin/env python3
"""Focused ASAR format and integrity checks for the desktop helper packager."""

import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("prepare-token-monitor-desktop.py")
SPEC = importlib.util.spec_from_file_location("desktop_package", SCRIPT)
PACKAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACKAGE)
OFFICIAL_RUNTIME_APP = Path(os.environ.get("TOKEN_MONITOR_DESKTOP_RUNTIME") or "/Applications/Token Monitor.app")


class AsarPackageTests(unittest.TestCase):
    def test_official_runtime_architecture_pins_are_distinct(self):
        manifest = json.loads(PACKAGE.MANIFEST.read_text())
        arm = PACKAGE.select_manifest(manifest, "arm64")
        intel = PACKAGE.select_manifest(manifest, "x86_64")
        self.assertEqual(arm["runtime"]["architecture"], "arm64")
        self.assertEqual(intel["runtime"]["architecture"], "x86_64")
        self.assertEqual(arm["runtime"]["officialNodeModulesMembers"], 1613)
        self.assertEqual(intel["runtime"]["officialNodeModulesMembers"], 1612)
        for selected, asset in ((arm, "arm64"), (intel, "x64")):
            runtime = selected["runtime"]
            self.assertEqual(runtime["officialDMGURL"], f"https://github.com/Javis603/token-monitor/releases/download/v0.68.0/Token-Monitor-0.68.0-{asset}.dmg")
            self.assertEqual(len(runtime["officialDMGSHA256"]), 64)
        for key in ("officialDMGSHA256", "officialAsarHeaderSHA256", "officialUnpackedTreeSHA256"):
            self.assertNotEqual(arm["runtime"][key], intel["runtime"][key])
        for key in ("originalTreeSHA256", "originalConfigSHA256"):
            self.assertNotEqual(arm["widget"][key], intel["widget"][key])
        with self.assertRaisesRegex(ValueError, "Unsupported desktop runtime architecture"):
            PACKAGE.select_manifest(manifest, "i386")

    def test_local_scanner_effective_pin_keeps_upstream_release_truth(self):
        manifest = {'platforms': {'darwin-arm64': {'package': '@tokscale/cli-darwin-arm64', 'sha256': 'upstream'}, 'darwin-x64': {'sha256': 'intel-upstream'}}, 'localBackport': {'platforms': {'darwin-arm64': {'sha256': 'patched'}}}}
        self.assertEqual(PACKAGE.effective_scanner_pin(manifest, 'arm64')['sha256'], 'patched')
        self.assertEqual(PACKAGE.effective_scanner_pin(manifest, 'x64')['sha256'], 'intel-upstream')
        self.assertEqual(manifest['platforms']['darwin-arm64']['sha256'], 'upstream')

    def test_round_trip_and_integrity_detection(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "app.asar"
            unpacked = path.with_name("app.asar.unpacked") / "node_modules/native/addon.node"
            unpacked.parent.mkdir(parents=True)
            unpacked.write_bytes(b"native-binary")
            unpacked.with_name("empty.js").write_bytes(b"")
            members = {
                "package.json": (b'{"main":"aigoodbro/bootstrap.cjs"}', False, False),
                "aigoodbro/bootstrap.cjs": (b"require('../src/electron/main.js')", False, False),
                "node_modules/native/addon.node": (b"native-binary", True, True),
                "node_modules/native/empty.js": (b"", True, False),
            }
            header, count = PACKAGE.build_asar(path, members)
            result = PACKAGE.verify_asar(path, header)
            self.assertEqual((count, result["members"], result["unpacked"]), (4, 4, 2))
            tree, start, _ = PACKAGE.asar_header(path)
            self.assertEqual(PACKAGE.asar_content(path, tree, start, "package.json"), members["package.json"][0])
            self.assertEqual(PACKAGE.header_entry(tree, "node_modules/native/empty.js")["integrity"]["blocks"], [PACKAGE.sha256(b"")])
            data = bytearray(path.read_bytes())
            data[-1] ^= 1
            path.write_bytes(data)
            with self.assertRaisesRegex(ValueError, "hash mismatch"):
                PACKAGE.verify_asar(path, header)

    def test_scanner_replacement_and_manifest_fail_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            stage = root / "stage"
            (stage / "scripts/vendor").mkdir(parents=True)
            manifest = {"mode": "override", "fork": "Javis603/tokscale", "commit": "fixed", "baseVersion": "4.18.0", "releaseTag": "fixed", "platforms": {"darwin-arm64": {"package": "@tokscale/cli-darwin-arm64", "sha256": PACKAGE.sha256(b"new")}}}
            (stage / "scripts/vendor/tokscale.json").write_text(json.dumps(manifest))
            relative = "node_modules/@tokscale/cli-darwin-arm64/bin/tokscale"
            members = {relative: (b"old", True, True), "node_modules/@tokscale/cli-darwin-arm64/package.json": (b'{"version":"4.18.0"}', False, False)}
            self.assertEqual(PACKAGE.replace_scanner_member(members, stage, "arm64", b"new"), relative)
            self.assertEqual(members[relative], (b"new", True, True))
            with self.assertRaisesRegex(ValueError, "fixed pin"):
                PACKAGE.replace_scanner_member(members, stage, "arm64", b"stale")
            members["node_modules/@tokscale/cli-darwin-arm64/package.json"] = (b'{"version":"4.17.0"}', False, False)
            with self.assertRaisesRegex(ValueError, "base version"):
                PACKAGE.replace_scanner_member(members, stage, "arm64", b"new")

    def test_signed_scanner_receipt_and_native_closure_are_external_and_complete(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = root / "helper"
            app.mkdir()
            asar = app / "app.asar"
            source = root / "source"
            (source / "upstream/scripts/vendor").mkdir(parents=True)
            relative = "node_modules/@tokscale/cli-darwin-arm64/bin/tokscale"
            other = "node_modules/native/koffi.node"
            before = bytes.fromhex("cffaedfe") + b"pre"
            after = bytes.fromhex("cffaedfe") + b"signed"
            native = bytes.fromhex("cffaedfe") + b"native"
            manifest = {"mode": "override", "commit": "fixed", "baseVersion": "4.18.0", "releaseTag": "fixed", "platforms": {"darwin-arm64": {"package": "@tokscale/cli-darwin-arm64", "sha256": PACKAGE.sha256(before)}}}
            (source / "upstream/scripts/vendor/tokscale.json").write_text(json.dumps(manifest))
            members = {"scripts/vendor/tokscale.json": (json.dumps(manifest).encode(), False, False), relative: (after, True, True), other: (native, True, True)}
            for name, (content, unpacked, _) in members.items():
                if unpacked:
                    file = asar.with_name("app.asar.unpacked").joinpath(*name.split("/"))
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_bytes(content)
            header, _ = PACKAGE.build_asar(asar, members)
            PACKAGE.verify_asar(asar, header)
            receipt = root / "receipt.json"
            record = {"architecture": "arm64", "tokscaleCommit": "fixed", "runtimeUnpackedTreeSHA256": "r" * 64,
                      "nativeFiles": {relative: {"pre": {"sha256": PACKAGE.sha256(before)}, "post": {"sha256": PACKAGE.sha256(after)}}, other: {"pre": {"sha256": PACKAGE.sha256(native)}, "post": {"sha256": PACKAGE.sha256(native)}}}}
            receipt.write_text(json.dumps(record))
            with patch.object(PACKAGE, "VENDOR", source), patch.object(PACKAGE, "run", return_value="") as verify_signature:
                self.assertEqual(PACKAGE.verify_scanner(asar, "arm64", app, receipt)["tokscaleCommit"], "fixed")
                PACKAGE.verify_native_receipt(asar, "arm64", app, "r" * 64, receipt)
                self.assertEqual(verify_signature.call_count, 3)
                with self.assertRaisesRegex(ValueError, "external trusted"):
                    PACKAGE.verify_scanner(asar, "arm64", app)
                inside = app / "receipt.json"
                inside.write_text(json.dumps(record))
                with self.assertRaisesRegex(ValueError, "external trusted"):
                    PACKAGE.verify_scanner(asar, "arm64", app, inside)
                wrong = json.loads(json.dumps(record))
                wrong["nativeFiles"][relative]["post"]["sha256"] = "0" * 64
                receipt.write_text(json.dumps(wrong))
                with self.assertRaisesRegex(ValueError, "pre/post receipt"):
                    PACKAGE.verify_scanner(asar, "arm64", app, receipt)
                receipt.write_text(json.dumps(record))
                wrong_pin = json.loads(json.dumps(manifest))
                wrong_pin["platforms"]["darwin-arm64"]["package"] = "@tokscale/wrong"
                members["scripts/vendor/tokscale.json"] = (json.dumps(wrong_pin).encode(), False, False)
                PACKAGE.build_asar(asar, members)
                with self.assertRaisesRegex(ValueError, "manifest differs"):
                    PACKAGE.verify_scanner(asar, "arm64", app, receipt)
                members["scripts/vendor/tokscale.json"] = (json.dumps(manifest).encode(), False, False)
                PACKAGE.build_asar(asar, members)
                wrong = json.loads(json.dumps(record))
                del wrong["nativeFiles"][other]
                receipt.write_text(json.dumps(wrong))
                with self.assertRaisesRegex(ValueError, "member set"):
                    PACKAGE.verify_native_receipt(asar, "arm64", app, "r" * 64, receipt)
                wrong = json.loads(json.dumps(record))
                wrong["nativeFiles"][other]["post"]["sha256"] = "0" * 64
                receipt.write_text(json.dumps(wrong))
                with self.assertRaisesRegex(ValueError, "pre/post receipt"):
                    PACKAGE.verify_native_receipt(asar, "arm64", app, "r" * 64, receipt)

    def test_official_runtime_pin_and_package_entry(self):
        runtime = OFFICIAL_RUNTIME_APP / "Contents/Resources/app.asar"
        if not runtime.is_file():
            if "TOKEN_MONITOR_DESKTOP_RUNTIME" in os.environ:
                self.fail("Configured official runtime ASAR is missing")
            self.skipTest("Official local runtime is not installed")
        manifest = json.loads(PACKAGE.MANIFEST.read_text())
        tree, start, header = PACKAGE.asar_header(runtime)
        self.assertEqual(header, manifest["runtime"]["officialAsarHeaderSHA256"])
        self.assertEqual(PACKAGE.official_unpacked_tree_digest(runtime, tree), manifest["runtime"]["officialUnpackedTreeSHA256"])
        self.assertEqual(sum(path.startswith("node_modules/") for path, _ in PACKAGE.entries(tree)), manifest["runtime"]["officialNodeModulesMembers"])
        self.assertEqual(json.loads(PACKAGE.asar_content(runtime, tree, start, "package.json"))["version"], "0.68.0")

    def test_official_intel_runtime_pin_when_supplied(self):
        app = Path(os.environ.get("TOKEN_MONITOR_DESKTOP_RUNTIME_X86_64", "/nonexistent"))
        if not app.is_dir():
            self.skipTest("Official x64 runtime was not supplied")
        manifest = PACKAGE.select_manifest(json.loads(PACKAGE.MANIFEST.read_text()), "x86_64")
        asar = app / "Contents/Resources/app.asar"
        tree, _, header = PACKAGE.asar_header(asar)
        self.assertEqual(header, manifest["runtime"]["officialAsarHeaderSHA256"])
        self.assertEqual(PACKAGE.official_unpacked_tree_digest(asar, tree), manifest["runtime"]["officialUnpackedTreeSHA256"])
        self.assertEqual(sum(path.startswith("node_modules/") for path, _ in PACKAGE.entries(tree)), manifest["runtime"]["officialNodeModulesMembers"])
        self.assertEqual(PACKAGE.widget_tree_digest(app / "Contents/PlugIns/TokenMonitorWidget.appex"), manifest["widget"]["originalTreeSHA256"])
        self.assertEqual(PACKAGE.digest_file(app / "Contents/Resources/token-monitor-widget.json"), manifest["widget"]["originalConfigSHA256"])
        self.assertGreaterEqual(PACKAGE.verify_architecture(app, "x86_64"), 15)
        with self.assertRaisesRegex(ValueError, "architecture mismatch"):
            PACKAGE.verify_architecture(app, "arm64")

    def test_staging_keeps_original_assets_and_sets_companion_entry(self):
        manifest = json.loads(PACKAGE.MANIFEST.read_text())
        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary) / "stage"
            result = PACKAGE.prepare_stage(stage, manifest)
            self.assertIn("src/electron/main.js", result["transformChanged"])
            for backport in ("exporter", "usage", "sessionDetailResolver", "watcherHost", "watcherWorker"):
                relative = f"src/shared/{backport}.js"
                self.assertNotIn(relative, result["transformChanged"])
                self.assertEqual((stage / relative).read_bytes(), (PACKAGE.VENDOR / "upstream" / relative).read_bytes())
            relative = "src/shared/sessionDetail.js"
            original = (PACKAGE.VENDOR / "upstream" / relative).read_text()
            expected = original.replace("    try { obj = JSON.parse(trimmed); } catch (_) { continue; }",
                                        "    try { obj = JSON.parse(trimmed); } catch (_) { continue; }\n    if (!obj || typeof obj !== 'object') continue;")
            self.assertIn(relative, result["transformChanged"])
            self.assertEqual((stage / relative).read_text(), expected)
            relative = "scripts/vendor/tokscale.json"
            self.assertEqual((stage / relative).read_bytes(), (PACKAGE.VENDOR / "upstream" / relative).read_bytes())
            self.assertEqual(json.loads((stage / "package.json").read_text())["main"], "aigoodbro/bootstrap.cjs")
            self.assertEqual((stage / "assets/icon.png").read_bytes(), (PACKAGE.ROOT / "Resources/AiGoodBro-icon.png").read_bytes())
            self.assertEqual((stage / "assets/tray-curve.png").read_bytes(), (PACKAGE.ROOT / manifest["helper"]["trayIcon"]).read_bytes())
            icon = "assets/icons/codex.svg"
            self.assertEqual((stage / icon).read_bytes(), (PACKAGE.VENDOR / "upstream" / icon).read_bytes())
            app_js = (stage / "src/electron/renderer/app.js").read_text()
            self.assertNotIn("../../../assets/icons/tray-token-monitor.png", app_js)
            self.assertIn("if (id === 'app') return '../../../assets/tray-curve.png';", app_js)
            self.assertIn("sources.app = '../../../assets/tray-curve.png';", app_js)
            self.assertIn("https://github.com/BLACKIELF/AgentHub-AiGoodBro", app_js)
            self.assertIn("https://aigoodbro.com/", app_js)
            self.assertIn("/blob/main/docs/usage-guide.md", app_js)
            self.assertNotIn("Javis603/token-monitor", app_js)
            self.assertNotIn("javis-ai.com/token-monitor", app_js)
            self.assertIn("https://status.openai.com", app_js)
            self.assertIn("https://github.com/junhoyeo/tokscale", app_js)
            index_html = (stage / "src/electron/renderer/index.html").read_text()
            self.assertIn('data-aigoodbro-host-action="checkForUpdates"', index_html)
            main_js = (stage / "src/electron/main.js").read_text()
            self.assertIn("['openWorkbench', 'openAccounts', 'openSettings', 'openEdgeDockSettings', 'checkForUpdates'].includes(action)", main_js)
            self.assertNotIn("Javis603/token-monitor", main_js)
            self.assertNotIn("javis-ai.com", main_js)
            self.assertIn("limitProviderUrlAllowed(parsed.hostname, parsed.pathname)", main_js)
            discord_rpc = (stage / "src/electron/discordRpc.js").read_text()
            self.assertIn("https://github.com/BLACKIELF/AgentHub-AiGoodBro", discord_rpc)
            self.assertNotIn("Javis603/token-monitor", discord_rpc)

    def test_packaged_visual_and_business_source_parity(self):
        helper = Path(os.environ.get("AIGOODBRO_TOKEN_CORE_APP", PACKAGE.DEFAULT_OUTPUT))
        if not helper.is_dir():
            self.skipTest("Packaged helper candidate is not present")
        packaged = helper / "Contents/Resources/app.asar"
        official = OFFICIAL_RUNTIME_APP / "Contents/Resources/app.asar"
        if not official.is_file():
            if "TOKEN_MONITOR_DESKTOP_RUNTIME" in os.environ:
                self.fail("Configured official runtime ASAR is missing")
            self.skipTest("Official local runtime is not installed")
        tree, start, _ = PACKAGE.asar_header(packaged)
        original, original_start, _ = PACKAGE.asar_header(official)
        vendor = PACKAGE.VENDOR / "upstream"
        source_paths = [file.relative_to(vendor).as_posix() for folder in ("src", "assets") for file in (vendor / folder).rglob("*") if file.is_file()]
        source_paths += ["package.json", "LICENSE"]
        self.assertEqual(PACKAGE.asar_content(packaged, tree, start, "scripts/vendor/tokscale.json"),
                         (vendor / "scripts/vendor/tokscale.json").read_bytes())
        changed_from_vendor = {
            relative for relative in source_paths
            if PACKAGE.asar_content(packaged, tree, start, relative) != (vendor / relative).read_bytes()
        }
        transformed = {
            "src/electron/main.js", "src/electron/discordRpc.js", "src/electron/preload.js", "src/shared/appUpdater.js", "src/electron/renderer/index.html",
            "src/electron/renderer/i18n.js", "src/electron/renderer/edgeDock/index.html",
            "src/electron/renderer/styles.css", "src/electron/renderer/app.js",
            "src/electron/renderer/trayComposer.js", "src/electron/tray.js",
            "src/electron/edgeDock/controller.js",
            "src/shared/usage/deviceRuntime.js", "src/shared/collector.js",
            "src/shared/sessionDetail.js",
            "src/shared/providers/cursor/selfSync.js", "src/shared/providers/antigravity/selfSync.js",
        }
        # Approved #1019 adds src/shared/providers/codex/transcript.js.
        self.assertEqual(len(source_paths), 458)
        self.assertEqual(changed_from_vendor, transformed | {"assets/icon.png", "package.json"})
        official_paths = [relative for relative, _ in PACKAGE.entries(original) if relative.startswith(("src/", "assets/"))]
        changed_from_official = {
            relative for relative in official_paths
            if PACKAGE.asar_content(packaged, tree, start, relative) != PACKAGE.asar_content(official, original, original_start, relative)
        }
        self.assertEqual(len(official_paths), 450)
        self.assertEqual(changed_from_official, transformed | {
            "assets/icon.png",
            "src/electron/providers/antigravity/oauthLogin.js",
            "src/shared/providers/antigravity/oauth.js",
            # Reviewed Gemini pool selection and bounded RPC response handling.
            "src/shared/providers/antigravity/probe.js",
            "src/shared/providers/grok/sessionMetadata.js",
            # Reviewed local Codex machine plan-type propagation.
            "src/shared/limits/core.js", "src/shared/providers/codex/limits.js",
            # Approved Cursor PR1145 canonical-account quota/cache adaptations.
            "src/shared/limits/runtime.js",
            "src/shared/providers/cursor/probe.js", "src/shared/providers/cursor/limits.js",
            # Approved selective v0.70 statistics/archive backports.
            "src/shared/history.js", "src/shared/hubBuildRegistry.json",
            "src/shared/providers/codex/sessionContext.js",
            "src/shared/providers/codex/sessionMetadata.js",
            "src/shared/providers/cursor/auth.js",
            "src/shared/providers/dsh/sessionFiles.js",
            "src/shared/sessionFiles.js", "src/shared/sessionMetadata.js",
            "src/shared/t3SessionMetadata.js",
            "src/shared/usage/sessionUsageArchiveStore.js",
            # Approved v0.71 #1052 archive handoff/failure guard and #1037 popover fix.
            "src/shared/usage/usageTransform.js", "src/electron/trayModeSettings.js",
            # Reviewed 1107v1 refresh, archive, quota, transport and status backports.
            "src/electron/deviceRuntimeCoordinator.js",
            "src/electron/serviceStatus.js",
            "src/shared/archiveHelpers.js",
            "src/shared/outboundFetch.js",
            "src/shared/providers/claude/limits.js",
            "src/shared/providers/kiro/limits.js",
            "src/shared/usage.js",
            "src/shared/usage/clientUsageArchive.js",
            "src/shared/usage/sessionUsageArchive.js",
        })
        # Approved Grok fix: writer prompts must not become session titles.
        grok_metadata = PACKAGE.asar_content(packaged, tree, start, "src/shared/providers/grok/sessionMetadata.js").decode()
        self.assertNotIn("summary.generated_title", grok_metadata)
        self.assertNotIn("meta.title", grok_metadata)
        edge_files = [relative for relative in official_paths if relative.startswith("src/electron/renderer/edgeDock/")]
        self.assertEqual(len(edge_files), 8)
        self.assertEqual(changed_from_official.intersection(edge_files), {"src/electron/renderer/edgeDock/index.html"})
        self.assertEqual(
            (helper / "Contents/Resources/icon.icns").read_bytes(),
            (PACKAGE.ROOT / "Resources/AiGoodBro.icns").read_bytes(),
        )
        self.assertEqual(
            PACKAGE.asar_content(packaged, tree, start, "assets/icon.png"),
            (PACKAGE.ROOT / "Resources/AiGoodBro-icon.png").read_bytes(),
        )
        app_js = PACKAGE.asar_content(packaged, tree, start, "src/electron/renderer/app.js").decode()
        self.assertNotIn("../../../assets/icons/tray-token-monitor.png", app_js)
        self.assertIn("sources.app = '../../../assets/tray-curve.png';", app_js)
        self.assertEqual(
            PACKAGE.asar_content(packaged, tree, start, "assets/tray-curve.png"),
            (PACKAGE.ROOT / "Resources/AiGoodBro-tray-curve.png").read_bytes(),
        )
        self.assertIn("https://github.com/BLACKIELF/AgentHub-AiGoodBro", app_js)
        self.assertIn("https://aigoodbro.com/", app_js)
        self.assertNotIn("Javis603/token-monitor", app_js)
        self.assertNotIn("javis-ai.com/token-monitor", app_js)
        self.assertIn("https://status.openai.com", app_js)
        main_js = PACKAGE.asar_content(packaged, tree, start, "src/electron/main.js").decode()
        preload_js = PACKAGE.asar_content(packaged, tree, start, "src/electron/preload.js").decode()
        index_html = PACKAGE.asar_content(packaged, tree, start, "src/electron/renderer/index.html").decode()
        discord_rpc = PACKAGE.asar_content(packaged, tree, start, "src/electron/discordRpc.js").decode()
        self.assertIn("openAiGoodBroHost: (action) => ipcRenderer.invoke('aigoodbro:openHost', action)", preload_js)
        self.assertIn("event.sender !== mainWindow?.webContents", main_js)
        self.assertIn("['openWorkbench', 'openAccounts', 'openSettings', 'openEdgeDockSettings', 'checkForUpdates'].includes(action)", main_js)
        self.assertIn("parsed.hostname === 'aigoodbro.com'", main_js)
        self.assertNotIn("Javis603/token-monitor", main_js)
        self.assertNotIn("javis-ai.com", main_js)
        self.assertIn("limitProviderUrlAllowed(parsed.hostname, parsed.pathname)", main_js)
        self.assertIn("https://github.com/BLACKIELF/AgentHub-AiGoodBro", discord_rpc)
        self.assertNotIn("Javis603/token-monitor", discord_rpc)
        self.assertIn("window.tokenMonitor.openAiGoodBroHost(button.dataset.aigoodbroHostAction)", app_js)
        for action in ("openWorkbench", "openAccounts", "openSettings", "openEdgeDockSettings", "checkForUpdates"):
            self.assertIn(f'data-aigoodbro-host-action="{action}"', index_html)
        for view in ("home", "tool", "status", "device", "model", "project", "session", "limits", "trends"):
            self.assertIn(f"{{ id: '{view}', labelKey: 'views.{view}' }}", app_js)
            self.assertIn(f"'{view}'", main_js.split("const TRAY_OPEN_VIEW_IDS =", 1)[1].split(";", 1)[0])
        self.assertIn("return !IS_AIGOODBRO_EMBEDDED && macWidgetRuntimeSupport({ platform, osRelease }).supported;", main_js)
        self.assertIn("const widgetRuntimeSupported = !IS_AIGOODBRO_EMBEDDED && widgetRuntime.supported;", main_js)
        self.assertEqual(PACKAGE.archived_widget_digest(helper / "Contents/Resources/DisabledOriginalWidget.zip"), json.loads(PACKAGE.MANIFEST.read_text())["widget"]["originalTreeSHA256"])
        self.assertFalse((helper / "Contents/PlugIns/TokenMonitorWidget.appex").exists())
        self.assertFalse((helper / "Contents/Resources/token-monitor-widget.json").exists())
        self.assertEqual(PACKAGE.digest_file(helper / "Contents/Resources/DisabledOriginalWidget-config.json"), json.loads(PACKAGE.MANIFEST.read_text())["widget"]["originalConfigSHA256"])


if __name__ == "__main__":
    unittest.main()
