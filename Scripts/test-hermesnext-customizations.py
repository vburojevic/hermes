#!/usr/bin/env python3
"""Small deterministic tests for the isolated overlay and native catalog."""
import importlib.util
import json
import pathlib
import plistlib
import shutil
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / "Scripts" / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

overlay = load("overlay", "apply-hermesnext-customizations.py")
validation = load("validation", "check-hermesnext-localization.py")
reporting = load("reporting", "report-hermesnext-localization.py")

class CustomizationsTests(unittest.TestCase):
    def test_unique_anchor_and_fallback(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            p = root / "view.swift"
            p.write_text("before\nupstream\n")
            self.assertTrue(overlay.patch(root, "view.swift", "before", "after", "test"))
            self.assertEqual(p.read_text(), "after\nupstream\n")
            self.assertFalse(overlay.patch(root, "view.swift", "before", "broken", "test"))
            self.assertEqual(p.read_text(), "after\nupstream\n")

    def test_theme_is_atomic_when_anchor_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            config = root / "Customizations/Theme/tokens.json"
            config.parent.mkdir(parents=True)
            config.write_text(json.dumps([{"expected": "old1", "replacement": "new1"}, {"expected": "old2", "replacement": "new2"}]))
            theme = root / "App/Design/Theme.swift"
            theme.parent.mkdir(parents=True)
            theme.write_text("old1\nchanged upstream\n")
            self.assertFalse(overlay.apply_theme(root))
            self.assertEqual(theme.read_text(), "old1\nchanged upstream\n")

    def test_keyboard_send_overlay_and_atomic_fallback(self):
        sample = (
            '        view.accessibilityLabel = String(localized: "Message")\n'
            "        view.onKey = onKey\n"
            "        view.menuOpen = menuOpen\n"
            "        view.isEditable = isEnabled\n"
            "    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {\n"
            '        // "@writer " typed out in full becomes the pill it names.\n'
        )
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            target = root / "App/Views/Composer/PillTextView.swift"
            target.parent.mkdir(parents=True)
            target.write_text(sample)
            self.assertTrue(overlay.apply_keyboard_send(root))
            patched = target.read_text()
            self.assertIn("view.returnKeyType = sendWithReturn ? .send : .default", patched)
            self.assertIn("view.reloadInputViews()", patched)
            self.assertIn('textView.markedTextRange == nil', patched)
            self.assertIn("return !parent.onKey(.send)", patched)

            drifted = sample.replace("view.menuOpen = menuOpen", "view.menuOpen = changed")
            target.write_text(drifted)
            self.assertFalse(overlay.apply_keyboard_send(root))
            self.assertEqual(target.read_text(), drifted)

    def test_chat_list_style_and_gateway_order_overlays(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for rel in (
                "Customizations/Components/HermesNextChatListStyle.swift",
                "Customizations/Components/HermesNextGatewayOrder.swift",
                "App/Views/Sidebar/SidebarView.swift",
                "App/Views/Settings/SettingsView.swift",
            ):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / rel, dst)

            self.assertTrue(overlay.apply_chat_list_style(root))
            self.assertTrue(overlay.apply_gateway_order(root))

            sidebar = (root / "App/Views/Sidebar/SidebarView.swift").read_text()
            settings = (root / "App/Views/Settings/SettingsView.swift").read_text()
            self.assertIn("HermesNextChatListChrome(isCompact: isCompact, isChatList: botRoster == nil && !isSearching)", sidebar)
            self.assertIn("HermesNextQuickPillsRow(workspace: workspace)", sidebar)
            self.assertIn("HermesNextPreferences.shared.chatCardStyleEnabled", sidebar)
            self.assertIn("HermesNextChatBucket.group(listed, workspace: workspace)", sidebar)
            self.assertIn("HermesNextGatewayOrder.shared.ordered(app.bots)", sidebar)
            self.assertIn("HermesNextGatewayOrder.shared.isEnabled", settings)
            self.assertIn("HermesNextGatewayOrder.shared.move(in: app.bots", settings)
            self.assertIn(".environment(\\.editMode, $gatewayEditMode)", settings)

    def test_usage_millions_and_bot_reconnect_refresh_overlays(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for rel in (
                "Customizations/Components/HermesNextBotPasswordStore.swift",
                "App/Views/Chat/TurnExtras.swift",
                "App/Model/AppModel.swift",
                "App/Model/BotRoster.swift",
                "App/Views/Onboarding/BotEditorView.swift",
            ):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / rel, dst)

            self.assertTrue(overlay.apply_usage_millions(root))
            self.assertTrue(overlay.apply_bot_reconnect_refresh(root))
            self.assertTrue((root / "App/HermesNext/HermesNextBotPasswordStore.swift").is_file())

            extras = (root / "App/Views/Chat/TurnExtras.swift").read_text()
            app_model = (root / "App/Model/AppModel.swift").read_text()
            roster = (root / "App/Model/BotRoster.swift").read_text()
            editor = (root / "App/Views/Onboarding/BotEditorView.swift").read_text()
            self.assertIn('if value >= 1_000_000', extras)
            self.assertIn('+ "M"', extras)
            self.assertIn("bot.backend?.signIn != bots[index].backend?.signIn", app_model)
            self.assertIn("func clearBackendCredential(for botID: UUID)", app_model)
            self.assertIn("HermesNextBotPasswordStore.load(for: botID, url: link.url, username: username)", roster)
            self.assertIn("client = Self.makeClient(botID: botID, link: link, credential: savedCredential(), store: store)", roster)
            self.assertIn("credential = probe.credential", editor)
            self.assertIn("keepsBackendCredential && signIn != .automatic", editor)
            self.assertIn("app.clearBackendCredential(for: bot.id)", editor)
            self.assertIn("HermesNextBotPasswordStore.save(passwordToStore", editor)

    def test_url_scheme_overlay(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for rel in (
                "App/Resources/Info.plist",
                "Packages/HermesKit/Sources/HermesKit/Storage/PairingLink.swift",
                "App/Model/BoardModel.swift",
            ):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / rel, dst)

            self.assertTrue(overlay.apply_url_scheme(root))
            pairing = (root / "Packages/HermesKit/Sources/HermesKit/Storage/PairingLink.swift").read_text()
            board = (root / "App/Model/BoardModel.swift").read_text()
            self.assertIn('"hermesnext"', pairing)
            self.assertIn('components.scheme = "hermesnext"', board)
            with (root / "App/Resources/Info.plist").open("rb") as f:
                plist = plistlib.load(f)
            schemes = plist["CFBundleURLTypes"][0]["CFBundleURLSchemes"]
            self.assertIn("$(HERMES_URL_SCHEME)", schemes)
            self.assertIn("hermesnext", schemes)

    def test_local_live_activity_and_widgets_catalog_overlays(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for rel in (
                "Customizations/Components/HermesNextLocalLiveActivity.swift",
                "App/Resources/Info.plist",
                "Push/App/PushCenter.swift",
                "Push/App/TurnActivityController.swift",
                "Push/Widgets/HermesWidgets.swift",
                "Packages/HermesKit/Sources/HermesPush/TurnActivity.swift",
            ):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / rel, dst)

            self.assertTrue(overlay.apply_local_live_activity(root))
            (root / "Push/NotificationContent").mkdir(parents=True, exist_ok=True)
            widgets_cat = overlay.apply_widgets_catalog(root)
            notif_cat = overlay.apply_notification_content_catalog(root)
            self.assertEqual(widgets_cat, "Push/Widgets/Localizable.xcstrings")
            self.assertEqual(notif_cat, "Push/NotificationContent/Localizable.xcstrings")
            self.assertTrue((root / "App/HermesNext/HermesNextLocalLiveActivity.swift").is_file())
            controller = (root / "Push/App/TurnActivityController.swift").read_text()
            widget = (root / "Push/Widgets/HermesWidgets.swift").read_text()
            activity_model = (root / "Packages/HermesKit/Sources/HermesPush/TurnActivity.swift").read_text()
            self.assertIn("usesLocalFallback", controller)
            self.assertIn("pushType: localMode ? nil : .token", controller)
            self.assertIn("token: localMode ? nil : Self.token", controller)
            self.assertIn("HermesNextLocalNotification.postTurnFinished", controller)
            self.assertIn('let scheme = "hermesnext"', widget)
            self.assertIn('Text("\\(progress.done)/\\(progress.total)")', widget)
            self.assertIn("Text(state.gateway ?? attributes.gatewayName)", widget)
            self.assertIn(".lineLimit(2)", widget)
            self.assertIn("(sealed == nil && token == nil)", activity_model)
            with (root / "App/Resources/Info.plist").open("rb") as f:
                plist = plistlib.load(f)
            self.assertIn("location", plist["UIBackgroundModes"])
            self.assertIn("NSLocationAlwaysAndWhenInUseUsageDescription", plist)
            self.assertIn("Local Live Activity", plist["NSLocationAlwaysAndWhenInUseUsageDescription"])
            push_center = (root / "Push/App/PushCenter.swift").read_text()
            self.assertIn("notice.gateway.flatMap({ UUID(uuidString: $0.id) })", push_center)
            self.assertIn("HermesNextLocalNotification.postNeedsYou", controller)
            self.assertIn("Task { await Self.update(id, to: next, localMode: localMode) }", controller)
            self.assertIn("pruneAndCheckActiveTurns()", controller)
            self.assertIn("startLocalNeedsYouMonitor()", controller)

    def test_about_customizations_overlay_and_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for rel in (
                "Customizations/Components/HermesNextAboutView.swift",
                "App/Views/Settings/SettingsView.swift",
                "Scripts/hermesnext-release.json",
            ):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / rel, dst)

            self.assertTrue(overlay.apply_about_customizations(root))
            settings = (root / "App/Views/Settings/SettingsView.swift").read_text()
            self.assertIn("HermesNextAboutEntryRow()", settings)
            self.assertTrue((root / "App/HermesNext/HermesNextAboutView.swift").is_file())

            (root / ".hermesnext-stability-report.json").write_text(json.dumps({
                "helper_team_dedup": True,
                "resting_and_local_items_fix": True,
                "inspector_team_tab_fix": True,
                "helper_team_completeness_fix": True,
                "model_settings_fix": True,
            }))
            (root / ".hermesnext-voice-report.json").write_text(json.dumps({
                "chinese_voice_barge_in": True,
            }))
            (root / ".hermesnext-ux-report.json").write_text(json.dumps({
                "apps_and_tools_cancel_fix": True,
                "relative_time_localization": True,
                "composer_attachment_send_race": True,
                "edit_queued_draft_restore": True,
                "gateway_scoped_queue_key": True,
                "persist_queue_paused": True,
                "queue_store_safe_write": True,
            }))
            manifest_rel = overlay.write_build_manifest(root, {"catalog": "App/Resources/Localizable.xcstrings", "widgets_catalog": "Push/Widgets/Localizable.xcstrings", "url_scheme": True, "local_live_activity": True, "about_customizations": True})
            manifest_text = (root / manifest_rel).read_text()
            self.assertIn("enum HermesNextBuildManifest", manifest_text)
            self.assertIn('id: "widgets_catalog"', manifest_text)
            self.assertIn('id: "url_scheme"', manifest_text)
            self.assertIn('id: "local_live_activity"', manifest_text)
            self.assertIn('id: "about_customizations"', manifest_text)
            self.assertIn('id: "model_settings_fix", title: "Model Settings & Effort Persistence Fix", target: "ConversationModel · ComposerViews", applied: true', manifest_text)
            self.assertIn('id: "helper_team_dedup"', manifest_text)
            self.assertIn('id: "chinese_voice_barge_in", title: "Chinese Voice Barge-In & Stop Phrases", target: "HermesKit/Voice/TalkEars.swift", applied: true', manifest_text)
            self.assertIn('id: "apps_and_tools_cancel_fix", title: "Apps & Tools Refresh Cancellation Fix", target: "App/Model/AppsAndToolsModel.swift", applied: true', manifest_text)
            self.assertIn('id: "relative_time_localization", title: "Relative Time Units Localization", target: "App/Support/Formatting.swift", applied: true', manifest_text)
            self.assertIn('id: "composer_attachment_send_race", title: "Composer Attachment Load & Send Sync", target: "ConversationModel · ComposerView", applied: true', manifest_text)
            self.assertIn('id: "edit_queued_draft_restore", title: "Edit Queued Draft Attachment & Skill Restore", target: "App/Model/ConversationModel.swift", applied: true', manifest_text)
            self.assertIn('id: "gateway_scoped_queue_key", title: "Gateway-Scoped Queue & Outbox Isolation", target: "ConversationModel · BotWorkspace", applied: true', manifest_text)
            self.assertIn('id: "persist_queue_paused", title: "Persist Queue Paused State Across Relaunch", target: "ConversationModel · BotWorkspace", applied: true', manifest_text)
            self.assertIn('id: "queue_store_safe_write", title: "Safe Transactional Queue Store Write", target: "App/Model/FollowUps.swift", applied: true', manifest_text)
            self.assertIn("applied: true", manifest_text)

    def test_upstream_catalog_precedence_and_missing_translations(self):
        def entry(value, state="translated"):
            return {"localizations": {"zh-Hans": {"stringUnit": {"state": state, "value": value}}}}
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "Customizations/Localization/Localizable.xcstrings"
            source.parent.mkdir(parents=True)
            source.write_text(json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {
                "Open": entry("打开"), "Close": entry("关闭"), "Draft": entry("草稿", "needs_review")}}))
            app = root / "App/Resources/Localizable.xcstrings"
            app.parent.mkdir(parents=True)
            app.write_text(json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {
                "Open": entry("开启"), "Close": {}, "New feature": {}}}))
            self.assertEqual(overlay.apply_catalog(root), "App/Resources/Localizable.xcstrings")
            result = json.loads(app.read_text())["strings"]
            self.assertEqual(result["Open"], entry("开启"))
            self.assertEqual(result["Close"], entry("关闭"))
            self.assertEqual(result["New feature"], {})
            self.assertNotIn("zh-Hans", result["Draft"].get("localizations", {}))

    def test_hermespush_and_infoplist_catalog_injection(self):
        def entry(value, state="translated"):
            return {"localizations": {"zh-Hans": {"stringUnit": {"state": state, "value": value}}}}
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "Customizations/Localization").mkdir(parents=True)
            (root / "Packages/HermesKit/Sources/HermesPush/Resources").mkdir(parents=True)
            (root / "App/Resources").mkdir(parents=True)
            (root / "Packages/HermesKit/Sources/HermesPush/Sample.swift").write_text(
                'let a = String(localized: "Progress on the Lock Screen.", bundle: .module)\n'
                'let b = String(localized: "Needs your OK on \\(name)", bundle: .module)\n'
            )
            (root / "Customizations/Localization/Localizable.xcstrings").write_text(
                json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {
                    "Progress on the Lock Screen.": entry("在锁屏上实时显示进度。"),
                    "Needs your OK on %@": entry("%@ 需要你确认"),
                    "Stopped": entry("已停止"),
                    "stopped": entry("已停止"),
                }})
            )
            (root / "Customizations/Localization/InfoPlist.xcstrings").write_text(
                json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {"NSCameraUsageDescription": entry("相机权限")}})
            )
            push_out = overlay.apply_hermespush_catalog(root)
            info_out = overlay.apply_infoplist_catalog(root)
            self.assertEqual(push_out, "Packages/HermesKit/Sources/HermesPush/Resources/Localizable.xcstrings")
            self.assertEqual(info_out, "App/Resources/InfoPlist.xcstrings")
            push_keys = set(json.loads((root / push_out).read_text())["strings"].keys())
            self.assertEqual(push_keys, {"Progress on the Lock Screen.", "Needs your OK on %@"})
            self.assertTrue((root / info_out).is_file())

    def test_format_and_missing(self):
        self.assertEqual(validation.signature("%@ and %lld"), validation.signature("%2$lld 与 %1$@"))
        self.assertNotEqual(validation.signature("%@ and %lld"), validation.signature("%lld 与 %@"))
        self.assertEqual(validation.validate({"sourceLanguage": "en", "strings": {"New feature": {}}}), (0, 1))

    def test_module_localization_inventory(self):
        with tempfile.TemporaryDirectory() as directory:
            dd = pathlib.Path(directory)
            main_file = dd / "Build/Intermediates.noindex/Hermes.build/Release-iphoneos/Hermes.build/App.stringsdata"
            kit_file = dd / "Build/Intermediates.noindex/HermesKit.build/Release-iphoneos/HermesKit.build/Kit.stringsdata"
            main_file.parent.mkdir(parents=True)
            kit_file.parent.mkdir(parents=True)
            main_file.write_text(json.dumps({"source": "App/Main.swift", "tables": {"Localizable": [{"key": "MainKey"}]}}))
            kit_file.write_text(json.dumps({"source": "Packages/HermesKit/Kit.swift", "tables": {"Localizable": [{"key": "KitTranslated"}, {"key": "KitMissing"}]}}))
            catalog = {"KitTranslated": {"localizations": {"zh-Hans": {"stringUnit": {"state": "translated", "value": "已译"}}}}}
            modules = reporting.collect_module_inventories(dd, catalog, dd)
            self.assertIn("HermesKit", modules)
            self.assertEqual(modules["HermesKit"]["extracted_keys"], 2)
            self.assertEqual(modules["HermesKit"]["matched_in_main_catalog"], 1)
            self.assertEqual(modules["HermesKit"]["missing_in_main_catalog_count"], 1)

    def test_customizations_readme_stays_in_sync_with_release_and_manifest(self):
        repo_root = pathlib.Path(__file__).resolve().parents[1]
        release = json.loads((repo_root / "Scripts/hermesnext-release.json").read_text())
        readme = (repo_root / "Customizations/README.md").read_text()
        self.assertIn(f"`{release['version']} (Build {release['build']})`", readme)
        self.assertIn(f"vburojevic/hermes@{release['upstream_sha']}", readme)

        apply_src = (repo_root / "Scripts/apply-hermesnext-customizations.py").read_text()
        manifest_start = apply_src.index("    specs = [", apply_src.index("def write_build_manifest"))
        manifest_body = apply_src[manifest_start:apply_src.index("    rows = []", manifest_start)]
        import re
        patch_ids = re.findall(r'\("([a-z0-9_]+)",\s*"', manifest_body)
        readme_ids = re.findall(r"^\|\s*`([a-z0-9_]+)`\s*\|", readme, re.MULTILINE)
        self.assertEqual(len(patch_ids), 35)
        self.assertEqual(set(patch_ids), set(readme_ids), "Build manifest and Customizations/README.md must match bidirectionally")

    def test_local_alerts_decoupled_and_needs_you_preseeded(self):
        repo_root = pathlib.Path(__file__).resolve().parents[1]
        apply_src = (repo_root / "Scripts/apply-hermesnext-customizations.py").read_text()
        lla_src = (repo_root / "Customizations/Components/HermesNextLocalLiveActivity.swift").read_text()
        about_src = (repo_root / "Customizations/Components/HermesNextAboutView.swift").read_text()
        self.assertIn("usesLocalBackgroundAlerts", apply_src)
        self.assertIn("usesLocalKeepAlive", apply_src)
        self.assertIn("initiallyPending", apply_src)
        self.assertIn("localSyncTasks.removeValue(forKey: activityID)", apply_src)
        self.assertIn("needsBackgroundKeepAlive", lla_src)
        self.assertIn("func requestNotificationPermission()", lla_src)
        self.assertIn('Button("Request Notification Permission")', about_src)
        self.assertIn("hasOtherOnlineLocalWork(excluding:", apply_src)
        self.assertIn("localSyncTasks[active.id] == nil", apply_src)
        self.assertIn("pendingNeedsYouID(in:", apply_src)
        self.assertIn("requestID: String? = nil", lla_src)
        self.assertIn("requestID: requestID,", lla_src)
        self.assertIn("includeBarkURLInPrompt = false", about_src)


    def test_chinese_voice_end_call_overlay(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            target = root / "Packages/HermesKit/Sources/HermesKit/Voice/EndCallIntent.swift"
            target.parent.mkdir(parents=True)
            real = (ROOT / "Packages/HermesKit/Sources/HermesKit/Voice/EndCallIntent.swift").read_text()
            target.write_text(real)
            self.assertTrue(overlay.apply_chinese_voice_end_call(root))
            patched = target.read_text()
            self.assertIn("isChineseEndingCall", patched)
            self.assertIn('!words.contains("？")', patched)
            self.assertIn('"挂断通话"', patched)
            # Graceful fallback when upstream anchor changes
            target.write_text("public enum EndCallIntent {}\n")
            self.assertFalse(overlay.apply_chinese_voice_end_call(root))
            self.assertEqual(target.read_text(), "public enum EndCallIntent {}\n")

if __name__ == "__main__":
    unittest.main()
