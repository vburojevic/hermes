#!/usr/bin/env python3
"""Unit tests for HermesNext build-time voice overlays."""
import importlib.util
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("voice_overlays", ROOT / "Scripts/apply-hermesnext-voice-overlays.py")
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


class VoiceOverlayTests(unittest.TestCase):
    def test_chinese_voice_barge_in_overlay_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            target = root / "Packages/HermesKit/Sources/HermesKit/Voice/TalkEars.swift"
            target.parent.mkdir(parents=True)
            target.write_text((ROOT / "Packages/HermesKit/Sources/HermesKit/Voice/TalkEars.swift").read_text())

            self.assertTrue(MOD.apply_chinese_voice_barge_in(root))
            patched = target.read_text()
            self.assertIn("Self.contentUnits(content) >= 2", patched)
            self.assertIn("isChineseStopPhrase", patched)
            self.assertIn("if containsCJK(word) { return false }", patched)
            self.assertIn('"停一下"', patched)
            self.assertIn('"好的"', patched)

            # Atomic rollback on anchor mismatch
            target.write_text("public struct TalkEars {}\n")
            self.assertFalse(MOD.apply_chinese_voice_barge_in(root))
            self.assertEqual(target.read_text(), "public struct TalkEars {}\n")


if __name__ == "__main__":
    unittest.main()
