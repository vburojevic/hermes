"""Unit tests for .github/scripts/check-pr-screenshots.py."""
import importlib.util
from pathlib import Path
import unittest

SCRIPT_PATH = Path(__file__).resolve().parents[2] / ".github" / "scripts" / "check-pr-screenshots.py"
SPEC = importlib.util.spec_from_file_location("check_pr_screenshots", SCRIPT_PATH)
MOD = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MOD)


IMG_A = '<img alt="before" src="https://github.com/user-attachments/assets/11111111-1111-1111-1111-111111111111" />'
IMG_B = '<img alt="after" src="https://github.com/user-attachments/assets/22222222-2222-2222-2222-222222222222" />'


class CheckPRScreenshotsTests(unittest.TestCase):
    def test_valid_before_and_after_table_passes(self):
        body = f"""## Summary
- Improve routine failure card.

## Screenshots: before and after

| Surface | Before | After |
|---|---|---|
| iPhone, light | {IMG_A} | {IMG_B} |
"""
        ok, msg = MOD.check(body, ["App/Views/Tasks/TasksView.swift"])
        self.assertTrue(ok, msg)

    def test_valid_new_screen_table_passes(self):
        body = f"""## Summary
- Add new refusal states.

## Screenshots: before and after

| Surface | Screenshot |
|---|---|
| iPhone, light | {IMG_A} |
| iPad, light | {IMG_B} |
"""
        ok, msg = MOD.check(body, ["App/Views/Chat/ChatScreen.swift"])
        self.assertTrue(ok, msg)

    def test_rejects_awaiting_upload_even_for_non_view_files(self):
        # Reproduces the PR #343 loophole where user-facing copy changed in HermesKit only.
        body = """## Summary
- Improve refusal copy.

## Screenshots: before and after

| Surface | Before | After |
|---|---|---|
| iPhone, light | _Awaiting upload_ | _Awaiting upload_ |
"""
        ok, msg = MOD.check(body, ["Packages/HermesKit/Sources/HermesKit/Networking/Refusal.swift"])
        self.assertFalse(ok)
        self.assertIn("unuploaded screenshot placeholder", msg)

    def test_rejects_missing_before_or_after_cell_even_when_two_images_exist(self):
        body = f"""## Summary
- Update composer.

## Screenshots: before and after

| Surface | Before | After |
|---|---|---|
| iPhone, light | {IMG_A} {IMG_B} | |
"""
        ok, msg = MOD.check(body, ["App/Views/Composer/ComposerView.swift"])
        self.assertFalse(ok)
        self.assertIn("missing an After image", msg)

    def test_rejects_unjustified_non_visual_tick_on_ui_files(self):
        # Reproduces the PR #320 loophole where Share/ UI files changed with no explanation.
        body = """## Summary
- Show recent Bots in the Share sheet.

## Screenshots: before and after

- [x] Non-visual change (no UI or layout changes)
"""
        ok, msg = MOD.check(body, ["Share/ShareViewController.swift"])
        self.assertFalse(ok)
        self.assertIn("explain why nothing visible changed", msg)

    def test_accepts_justified_non_visual_tick_with_review_notes(self):
        body = """## Summary
- Close DEBUG SendLifecycle signpost on discarded sends.

## Screenshots: before and after

- [x] Non-visual change (no UI or layout changes)

## Review notes
- Touches ComposerView.swift strictly inside `#if DEBUG` telemetry.
"""
        ok, msg = MOD.check(body, ["App/Views/Composer/ComposerView.swift"])
        self.assertTrue(ok, msg)

    def test_rejects_non_visual_tick_when_table_left_behind(self):
        body = """## Summary
- Telemetry only.

## Screenshots: before and after

| Surface | Before | After |
|---|---|---|
| iPhone, light | | |

- [x] Non-visual change (no UI or layout changes)

## Review notes
- Strictly `#if DEBUG`.
"""
        ok, msg = MOD.check(body, ["App/Views/Composer/ComposerView.swift"])
        self.assertFalse(ok)
        self.assertIn("Delete the Screenshots table", msg)

    def test_accepts_single_video_recording(self):
        body = """## Summary
- Animate card arrival.

## Screenshots: before and after

https://github.com/user-attachments/assets/33333333-3333-3333-3333-333333333333
"""
        ok, msg = MOD.check(body, ["App/Design/Effects.swift"])
        self.assertTrue(ok, msg)

    def test_rejects_local_home_path(self):
        body = f"""## Summary
- Update tasks.

## Screenshots: before and after

| Surface | Before | After |
|---|---|---|
| iPhone, light | /Users/alice/before.png {IMG_A} | {IMG_B} |
"""
        ok, msg = MOD.check(body, ["App/Views/Tasks/TasksView.swift"])
        self.assertFalse(ok)
        self.assertIn("/Users/", msg)

    def test_detects_app_resources_and_hermes_app_as_ui(self):
        body = """## Summary
- Add keyboard shortcuts.

## Screenshots: before and after
"""
        ok, msg = MOD.check(body, ["App/HermesApp.swift"])
        self.assertFalse(ok)
        self.assertIn("App/HermesApp.swift", msg)

    def test_non_ui_pr_without_screenshots_section_passes(self):
        body = """## Summary
- Fix flaky loopback test.
"""
        ok, msg = MOD.check(body, ["Packages/HermesKit/Tests/HermesKitTests/BackendRefreshRetryTests.swift"])
        self.assertTrue(ok, msg)

    def test_non_ui_pr_mentioning_placeholder_words_in_summary_passes(self):
        body = """## Summary
- Reject `_Awaiting upload_` placeholders in the PR screenshot check.

## Screenshots: before and after

- [x] Non-visual change (no UI or layout changes)
"""
        ok, msg = MOD.check(body, [".github/scripts/check-pr-screenshots.py"])
        self.assertTrue(ok, msg)


if __name__ == "__main__":
    unittest.main()
