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


class UXOverlayTests(unittest.TestCase):
    def test_apps_and_tools_cancel_fix_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            target = root / "App/Model/AppsAndToolsModel.swift"
            target.parent.mkdir(parents=True)
            target.write_text((ROOT / "App/Model/AppsAndToolsModel.swift").read_text())

            self.assertTrue(MOD.apply_apps_and_tools_cancel_fix(root))
            patched = target.read_text()
            self.assertEqual(patched.count("catch is CancellationError"), 8)

            # Atomic rollback on anchor mismatch
            target.write_text("final class AppsAndToolsModel {}\n")
            self.assertFalse(MOD.apply_apps_and_tools_cancel_fix(root))
            self.assertEqual(target.read_text(), "final class AppsAndToolsModel {}\n")

    def test_relative_time_localization_and_atomic_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            target = root / "App/Support/Formatting.swift"
            target.parent.mkdir(parents=True)
            target.write_text((ROOT / "App/Support/Formatting.swift").read_text())

            self.assertTrue(MOD.apply_relative_time_localization(root))
            patched = target.read_text()
            self.assertIn('String(localized: "\\(Int(interval / 60))m")', patched)
            self.assertIn('String(localized: "\\(Int(interval / 3600))h")', patched)

            # Atomic rollback on anchor mismatch
            target.write_text("enum Formatting {}\n")
            self.assertFalse(MOD.apply_relative_time_localization(root))
            self.assertEqual(target.read_text(), "enum Formatting {}\n")


if __name__ == "__main__":
    unittest.main()
