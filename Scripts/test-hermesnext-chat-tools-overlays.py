#!/usr/bin/env python3
"""Regression and rollback tests for apply-hermesnext-chat-tools-overlays.py."""
from __future__ import annotations

import importlib.util
import pathlib
import shutil
import tempfile

REPO = pathlib.Path(__file__).resolve().parents[1]

spec = importlib.util.spec_from_file_location(
    "chat_tools_overlays",
    REPO / "Scripts/apply-hermesnext-chat-tools-overlays.py",
)
mod = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(mod)

FILES_TO_COPY = [
    "App/Model/ConversationModel.swift",
    "App/Views/Chat/ChatScreen.swift",
    "App/Views/Chat/TranscriptView.swift",
    "App/Views/Chat/UserBubble.swift",
    "App/Views/Chat/VoiceMessageViews.swift",
    "App/Views/Chat/AssistantTurnView.swift",
    "Customizations/Components/HermesNextChatTools.swift",
    "Customizations/Components/HermesNextContextUsage.swift",
    "Customizations/Components/HermesNextQuestionsOutline.swift",
    "Customizations/Components/HermesNextMessageExport.swift",
]


def _make_sandbox() -> pathlib.Path:
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="hn-chat-tools-test-"))
    for rel in FILES_TO_COPY:
        src = REPO / rel
        dst = tmp / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
    return tmp


def test_full_apply_and_idempotency() -> None:
    tmp = _make_sandbox()
    try:
        r1 = mod.apply_all(tmp)
        assert r1 == {
            "chat_context_usage": True,
            "chat_questions_outline": True,
            "chat_message_export": True,
        }, f"Expected all True, got {r1}"

        # All 4 components copied
        for name in mod.COMPONENT_FILES:
            assert (tmp / "App/HermesNext" / name).is_file(), f"Missing copied {name}"

        # Verify injected symbols
        cm = (tmp / "App/Model/ConversationModel.swift").read_text(encoding="utf-8")
        assert "func hermesNextCompactSafely()" in cm
        assert "var hermesNextJumpTarget:" in cm
        assert "!queuePaused" in cm and "followUps.isEmpty" in cm

        cs = (tmp / "App/Views/Chat/ChatScreen.swift").read_text(encoding="utf-8")
        assert "HermesNextChatToolsPresenter(" in cs
        assert "hermesNextNormalChatToolsMenu" in cs
        assert "HermesNextContextUsageRingButton(" in cs

        tv = (tmp / "App/Views/Chat/TranscriptView.swift").read_text(encoding="utf-8")
        assert "hermesNextLandOnJumpTarget()" in tv

        for bubble in ("UserBubble.swift", "VoiceMessageViews.swift", "AssistantTurnView.swift"):
            txt = (tmp / "App/Views/Chat" / bubble).read_text(encoding="utf-8")
            assert "hermesNextStartMultiSelect" in txt, f"Missing multi-select hook in {bubble}"

        # Idempotent re-run
        r2 = mod.apply_all(tmp)
        assert r2 == r1, f"Re-run not idempotent: {r2}"
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_partial_rollback_context_usage_compile_decoupling() -> None:
    """When #70 anchor fails, #71 and #72 still apply and ChatScreen does NOT reference #70 injected methods."""
    tmp = _make_sandbox()
    try:
        cm = tmp / "App/Model/ConversationModel.swift"
        cm.write_text(
            cm.read_text(encoding="utf-8").replace(
                "private func executeOnGateway(",
                "private func executeOnGatewayRenamed(",
            ),
            encoding="utf-8",
        )
        r = mod.apply_all(tmp)
        assert r == {
            "chat_context_usage": False,
            "chat_questions_outline": True,
            "chat_message_export": True,
        }, f"Unexpected partial report: {r}"

        cs = (tmp / "App/Views/Chat/ChatScreen.swift").read_text(encoding="utf-8")
        assert "hermesNextCompactSafely" not in cs, "ChatScreen must not reference missing #70 method"
        assert "hermesNextCanCompactSafely" not in cs
        assert "contextUsage: false" in cs
        assert "questionsOutline: true" in cs
        assert "messageExport: true" in cs
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_partial_rollback_questions_outline_compile_decoupling() -> None:
    """When #71 anchor fails, #70 and #72 still apply and ChatScreen does NOT reference #71 injected properties."""
    tmp = _make_sandbox()
    try:
        tv = tmp / "App/Views/Chat/TranscriptView.swift"
        tv.write_text(
            tv.read_text(encoding="utf-8").replace(
                "await landOnSearchMatch()",
                "await landOnSearchMatchRenamed()",
            ),
            encoding="utf-8",
        )
        r = mod.apply_all(tmp)
        assert r == {
            "chat_context_usage": True,
            "chat_questions_outline": False,
            "chat_message_export": True,
        }, f"Unexpected partial report: {r}"

        # ConversationModel must also not have #71 jump target
        cm = (tmp / "App/Model/ConversationModel.swift").read_text(encoding="utf-8")
        assert "hermesNextJumpTarget" not in cm
        cs = (tmp / "App/Views/Chat/ChatScreen.swift").read_text(encoding="utf-8")
        assert "hermesNextJumpTarget" not in cs
        assert "hermesNextJumpNotice" not in cs
        assert "questionsOutline: false" in cs
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_partial_rollback_message_export() -> None:
    """When #72 VoiceMessageBubble anchor fails, UserBubble & AssistantTurnView roll back cleanly."""
    tmp = _make_sandbox()
    try:
        vm = tmp / "App/Views/Chat/VoiceMessageViews.swift"
        vm.write_text(
            vm.read_text(encoding="utf-8").replace(
                "var fill = Theme.surface\n\n    @Environment(\\.clipBackend) private var backend",
                "var fill = Theme.surface\n\n    @Environment(\\.clipBackendRenamed) private var backend",
            ),
            encoding="utf-8",
        )
        r = mod.apply_all(tmp)
        assert r == {
            "chat_context_usage": True,
            "chat_questions_outline": True,
            "chat_message_export": False,
        }, f"Unexpected partial report: {r}"

        ub = (tmp / "App/Views/Chat/UserBubble.swift").read_text(encoding="utf-8")
        at = (tmp / "App/Views/Chat/AssistantTurnView.swift").read_text(encoding="utf-8")
        assert "hermesNextStartMultiSelect" not in ub
        assert "hermesNextStartMultiSelect" not in at
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_shell_failure_rolls_back_all() -> None:
    """When ChatScreen shell anchor fails, all 3 features roll back completely with zero leftovers."""
    tmp = _make_sandbox()
    try:
        cs = tmp / "App/Views/Chat/ChatScreen.swift"
        cs.write_text(
            cs.read_text(encoding="utf-8").replace(
                "@State private var showsPermissions = false",
                "@State private var showsPermissionsRenamed = false",
            ),
            encoding="utf-8",
        )
        r = mod.apply_all(tmp)
        assert r == {
            "chat_context_usage": False,
            "chat_questions_outline": False,
            "chat_message_export": False,
        }, f"Expected all False on shell failure, got {r}"

        assert not (tmp / "App/HermesNext/HermesNextChatTools.swift").exists()
        cm = (tmp / "App/Model/ConversationModel.swift").read_text(encoding="utf-8")
        assert "hermesNextCompactSafely" not in cm
        assert "hermesNextJumpTarget" not in cm
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_component_invariants() -> None:
    """Static checks on Swift component invariants from #75."""
    ctx = (REPO / "Customizations/Components/HermesNextContextUsage.swift").read_text(encoding="utf-8")
    assert 'roster.request("session.context_breakdown"' in ctx
    assert "withThrowingTaskGroup" in ctx
    assert "ensureRuntime" not in ctx
    assert "nonisolated struct HermesNextContextBreakdown" in ctx

    exp = (REPO / "Customizations/Components/HermesNextMessageExport.swift").read_text(encoding="utf-8")
    assert "nonisolated struct HermesNextExportDocument: Transferable" in exp
    assert "stripMediaLinesOutsideCodeFences" in exp
    assert "ReplySplitter.readableText(turn.answer)" in exp
    assert "HermesNextExportFormat.allCases" in exp


if __name__ == "__main__":
    test_full_apply_and_idempotency()
    test_partial_rollback_context_usage_compile_decoupling()
    test_partial_rollback_questions_outline_compile_decoupling()
    test_partial_rollback_message_export()
    test_shell_failure_rolls_back_all()
    test_component_invariants()
    print("All chat tools overlay tests passed.")
