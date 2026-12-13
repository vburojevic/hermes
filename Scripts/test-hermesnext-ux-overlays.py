#!/usr/bin/env python3
"""Unit tests for HermesNext build-time UX overlays."""
import importlib.util
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("ux_overlays", ROOT / "Scripts/apply-hermesnext-ux-overlays.py")
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


def _copy_files(dst_root, rel_paths):
    for rel in rel_paths:
        dst = dst_root / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text((ROOT / rel).read_text())


class UXOverlayTests(unittest.TestCase):
    def test_apps_and_tools_cancel_fix_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _copy_files(root, ["App/Model/AppsAndToolsModel.swift"])

            self.assertTrue(MOD.apply_apps_and_tools_cancel_fix(root))
            patched = (root / "App/Model/AppsAndToolsModel.swift").read_text()
            self.assertEqual(patched.count("catch is CancellationError"), 8)

            target = root / "App/Model/AppsAndToolsModel.swift"
            target.write_text("final class AppsAndToolsModel {}\n")
            self.assertFalse(MOD.apply_apps_and_tools_cancel_fix(root))
            self.assertEqual(target.read_text(), "final class AppsAndToolsModel {}\n")

    def test_relative_time_localization_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _copy_files(root, ["App/Support/Formatting.swift"])

            self.assertTrue(MOD.apply_relative_time_localization(root))
            patched = (root / "App/Support/Formatting.swift").read_text()
            self.assertIn('String(localized: "\\(Int(interval / 60))m")', patched)
            self.assertIn('String(localized: "\\(Int(interval / 3600))h")', patched)

            target = root / "App/Support/Formatting.swift"
            target.write_text("enum Formatting {}\n")
            self.assertFalse(MOD.apply_relative_time_localization(root))
            self.assertEqual(target.read_text(), "enum Formatting {}\n")

    def test_composer_attachment_send_race_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            files = ["App/Model/ConversationModel.swift", "App/Views/Composer/ComposerView.swift"]
            _copy_files(root, files)

            self.assertTrue(MOD.apply_composer_attachment_send_race(root))
            conv = (root / "App/Model/ConversationModel.swift").read_text()
            comp = (root / "App/Views/Composer/ComposerView.swift").read_text()
            self.assertIn("private(set) var pendingAttachmentLoads = 0", conv)
            self.assertEqual(conv.count("if pendingAttachmentLoads > 0 {"), 2)
            self.assertIn("pendingCount: conversation.pendingAttachmentLoads", comp)
            self.assertGreaterEqual(comp.count("beginAttachmentLoad("), 7)
            self.assertGreaterEqual(comp.count("endAttachmentLoad("), 7)

            # Atomic rollback if second file fails
            _copy_files(root, files)
            orig_conv = (root / "App/Model/ConversationModel.swift").read_text()
            (root / "App/Views/Composer/ComposerView.swift").write_text("struct ComposerView {}\n")
            self.assertFalse(MOD.apply_composer_attachment_send_race(root))
            self.assertEqual((root / "App/Model/ConversationModel.swift").read_text(), orig_conv)

    def test_edit_queued_draft_restore_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _copy_files(root, ["App/Model/ConversationModel.swift"])

            self.assertTrue(MOD.apply_edit_queued_draft_restore(root))
            conv = (root / "App/Model/ConversationModel.swift").read_text()
            self.assertIn("attachments: [ImageAttachment], files: [FileAttachment], skills: [String]", conv)
            self.assertIn("attachments = stashed.attachments", conv)
            self.assertIn("files = stashed.files", conv)
            self.assertIn("skills = stashed.skills", conv)

            target = root / "App/Model/ConversationModel.swift"
            target.write_text("final class ConversationModel {}\n")
            self.assertFalse(MOD.apply_edit_queued_draft_restore(root))
            self.assertEqual(target.read_text(), "final class ConversationModel {}\n")

    def test_gateway_scoped_queue_key_and_persist_queue_paused_compose_cleanly(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            files = ["App/Model/ConversationModel.swift", "App/Model/BotWorkspace.swift"]
            _copy_files(root, files)

            self.assertTrue(MOD.apply_gateway_scoped_queue_key(root))
            self.assertTrue(MOD.apply_persist_queue_paused(root))

            conv = (root / "App/Model/ConversationModel.swift").read_text()
            ws = (root / "App/Model/BotWorkspace.swift").read_text()
            self.assertIn("static func scopedQueueKey(gatewayID: UUID?, stableKey: String) -> String", conv)
            self.assertIn("Self.scopedQueueKey(gatewayID: workspace?.id, stableKey: stableKey)", conv)
            self.assertIn("ConversationModel.scopedQueueKey(gatewayID: bot.id, stableKey: session.stableID)", ws)
            self.assertIn("hermesnext.queuePaused.", conv)
            self.assertIn("hermesnext.queuePaused.gw-", ws)

    def test_queue_store_safe_write_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _copy_files(root, ["App/Model/FollowUps.swift"])

            self.assertTrue(MOD.apply_queue_store_safe_write(root))
            patched = (root / "App/Model/FollowUps.swift").read_text()
            self.assertIn("try image.jpegData.write(to: url, options: .atomic)", patched)
            self.assertIn("try file.data.write(to: url, options: .atomic)", patched)
            self.assertIn("only pruned after blobs and queue.json commit cleanly", patched)

            target = root / "App/Model/FollowUps.swift"
            target.write_text("enum FollowUpQueueStore {}\n")
            self.assertFalse(MOD.apply_queue_store_safe_write(root))
            self.assertEqual(target.read_text(), "enum FollowUpQueueStore {}\n")

    def test_all_ux_overlays_apply_together(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _copy_files(root, [
                "App/Model/AppsAndToolsModel.swift",
                "App/Support/Formatting.swift",
                "App/Model/ConversationModel.swift",
                "App/Views/Composer/ComposerView.swift",
                "App/Model/BotWorkspace.swift",
                "App/Model/FollowUps.swift",
            ])
            result = MOD.apply(root)
            self.assertEqual(len(result), 7)
            self.assertTrue(all(result.values()), f"Expected all UX overlays to pass: {result}")
            conv = (root / "App/Model/ConversationModel.swift").read_text()
            self.assertIn("cancelDeferredSend()", conv)
            self.assertIn("let draftSnapshot = draft", conv)
            self.assertIn("let legacyQueue = FollowUpQueueStore.load(key: key)", conv)


if __name__ == "__main__":
    unittest.main()
