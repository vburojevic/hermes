#!/usr/bin/env python3
"""Apply HermesNext build-time chat tools overlays (1.0.39: #70, #71, #72).

All edits happen strictly at build time in the disposable workspace; upstream
source files stay pristine in Git. Each feature is atomically degradable and
compile-time decoupled so partial rollback never breaks the remaining features.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import shutil
import sys

COMPONENT_FILES = [
    "HermesNextChatTools.swift",
    "HermesNextContextUsage.swift",
    "HermesNextQuestionsOutline.swift",
    "HermesNextMessageExport.swift",
]


def _warn(feature: str, detail: str) -> None:
    print(f"::warning title=HermesNext {feature} skipped::{detail}", file=sys.stderr)


def _replace_once(text: str, old: str, new: str) -> tuple[str, bool]:
    if old not in text:
        return text, False
    if text.count(old) != 1:
        return text, False
    return text.replace(old, new, 1), True


def apply_chat_context_usage(root: pathlib.Path) -> tuple[bool, dict[pathlib.Path, str]]:
    """#70: Add safe, draft-preserving compact helper on ConversationModel."""
    cm_path = root / "App/Model/ConversationModel.swift"
    if not cm_path.is_file():
        _warn("chat_context_usage", "ConversationModel.swift not found")
        return False, {}

    original = cm_path.read_text(encoding="utf-8")
    marker = "func hermesNextCompactSafely()"
    if marker in original:
        return True, {}

    anchor = "    private func executeOnGateway(_ entry: CommandEntry, roster: BotRoster) async {"
    injection = """    var hermesNextCanCompactSafely: Bool {
        !isWorking
            && !isBotTurnOpen
            && !queuePaused
            && followUps.isEmpty
            && recoveryTask == nil
            && pendingUser == nil
            && (runtimeSessionID ?? sessionID) != nil
            && (gatewayRoster?.state.isOnline == true)
    }

    var hermesNextCompactUnavailableReason: String? {
        if isWorking || isBotTurnOpen || pendingUser != nil {
            return String(localized: "Wait for the current turn to finish before compacting.")
        }
        if queuePaused || !followUps.isEmpty {
            return String(localized: "Clear or finish queued messages before compacting.")
        }
        if recoveryTask != nil {
            return String(localized: "Wait for session recovery to finish before compacting.")
        }
        if (runtimeSessionID ?? sessionID) == nil {
            return String(localized: "No active session to compact yet.")
        }
        if gatewayRoster?.state.isOnline != true {
            return String(localized: "Gateway connection is not ready.")
        }
        return nil
    }

    func hermesNextCompactSafely() {
        guard hermesNextCanCompactSafely, let roster = gatewayRoster else { return }
        if isBotChat {
            guard let runtime = runtimeSessionID ?? sessionID else { return }
            Task { [weak self] in
                guard let self else { return }
                try? await self.compactBotChat(runtime: runtime, wasReset: false)
            }
        } else {
            let entry = CommandEntry(name: "compress", argument: nil, outcome: .running(nil))
            appendLocal(.command(entry))
            Task { [weak self] in
                await self?.executeOnGateway(entry, roster: roster)
            }
        }
    }

    private func executeOnGateway(_ entry: CommandEntry, roster: BotRoster) async {"""

    updated, ok = _replace_once(original, anchor, injection)
    if not ok:
        _warn("chat_context_usage", "ConversationModel executeOnGateway anchor mismatch")
        return False, {}

    cm_path.write_text(updated, encoding="utf-8")
    return True, {cm_path: original}


def apply_chat_questions_outline(root: pathlib.Path) -> tuple[bool, dict[pathlib.Path, str]]:
    """#71: Add jump target on ConversationModel and bounded land(on:) hook in TranscriptView."""
    cm_path = root / "App/Model/ConversationModel.swift"
    tv_path = root / "App/Views/Chat/TranscriptView.swift"
    if not cm_path.is_file() or not tv_path.is_file():
        _warn("chat_questions_outline", "ConversationModel.swift or TranscriptView.swift not found")
        return False, {}

    cm_orig = cm_path.read_text(encoding="utf-8")
    tv_orig = tv_path.read_text(encoding="utf-8")

    if "var hermesNextJumpTarget:" in cm_orig and "hermesNextLandOnJumpTarget()" in tv_orig:
        return True, {}

    cm_anchor = "    var searchFocus: SearchFocus?"
    cm_inject = """    var searchFocus: SearchFocus?

    struct HermesNextJumpTarget: Equatable {
        let nonce: UUID
        let rowID: String
        let displayID: String
    }
    var hermesNextJumpTarget: HermesNextJumpTarget?
    var hermesNextJumpNotice: String?"""

    cm_new, ok1 = _replace_once(cm_orig, cm_anchor, cm_inject)
    if not ok1:
        _warn("chat_questions_outline", "ConversationModel searchFocus anchor mismatch")
        return False, {}

    tv_anchor1 = "        .task(id: conversation.searchFocus?.id) { await landOnSearchMatch() }"
    tv_inject1 = (
        "        .task(id: conversation.searchFocus?.id) { await landOnSearchMatch() }\n"
        "        .task(id: conversation.hermesNextJumpTarget?.nonce) { await hermesNextLandOnJumpTarget() }"
    )
    tv_step1, ok2 = _replace_once(tv_orig, tv_anchor1, tv_inject1)
    if not ok2:
        _warn("chat_questions_outline", "TranscriptView searchFocus task anchor mismatch")
        return False, {}

    tv_anchor2 = "        if conversation.searchFocus?.id == focus.id { conversation.searchFocus = nil }\n    }"
    tv_inject2 = """        if conversation.searchFocus?.id == focus.id { conversation.searchFocus = nil }
    }

    private func hermesNextLandOnJumpTarget() async {
        guard let target = conversation.hermesNextJumpTarget else { return }
        let expectedSession = conversation.stableKey
        for _ in 0..<60 where isPrepending || isFillDue {
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, conversation.hermesNextJumpTarget?.nonce == target.nonce, conversation.stableKey == expectedSession else { return }
        }
        guard !Task.isCancelled, conversation.hermesNextJumpTarget?.nonce == target.nonce, conversation.stableKey == expectedSession else { return }
        let matched = conversation.rows.first(where: { $0.id == target.rowID })
            ?? conversation.rows.first(where: { conversation.displayID(for: $0) == target.displayID })
        if let matched {
            await land(on: matched)
        } else {
            conversation.hermesNextJumpNotice = String(localized: "That question is outside the currently loaded range.")
        }
        if conversation.hermesNextJumpTarget?.nonce == target.nonce {
            conversation.hermesNextJumpTarget = nil
        }
    }"""

    tv_new, ok3 = _replace_once(tv_step1, tv_anchor2, tv_inject2)
    if not ok3:
        _warn("chat_questions_outline", "TranscriptView landOnSearchMatch anchor mismatch")
        return False, {}

    cm_path.write_text(cm_new, encoding="utf-8")
    tv_path.write_text(tv_new, encoding="utf-8")
    return True, {cm_path: cm_orig, tv_path: tv_orig}


def apply_chat_message_export(root: pathlib.Path) -> tuple[bool, dict[pathlib.Path, str]]:
    """#72: Add 'Multi-Select Messages' contextMenu entry across UserBubble, VoiceMessageBubble, and AssistantTurnView."""
    ub_path = root / "App/Views/Chat/UserBubble.swift"
    vm_path = root / "App/Views/Chat/VoiceMessageViews.swift"
    at_path = root / "App/Views/Chat/AssistantTurnView.swift"
    if not (ub_path.is_file() and vm_path.is_file() and at_path.is_file()):
        _warn("chat_message_export", "Bubble view files not found")
        return False, {}

    ub_orig = ub_path.read_text(encoding="utf-8")
    vm_orig = vm_path.read_text(encoding="utf-8")
    at_orig = at_path.read_text(encoding="utf-8")

    if (
        "hermesNextStartMultiSelect" in ub_orig
        and "hermesNextStartMultiSelect" in vm_orig
        and "hermesNextStartMultiSelect" in at_orig
    ):
        return True, {}

    # 1. UserBubble.swift: env + text bubble menu + imageGrid menu
    ub_step1, ok1 = _replace_once(
        ub_orig,
        "    @Environment(\\.quoteActions) private var quoteActions",
        "    @Environment(\\.quoteActions) private var quoteActions\n"
        "    @Environment(\\.hermesNextStartMultiSelect) private var hermesNextStartMultiSelect",
    )
    if not ok1:
        _warn("chat_message_export", "UserBubble env anchor mismatch")
        return False, {}

    ub_step2, ok2 = _replace_once(
        ub_step1,
        "            if !images.isEmpty {\n                imageGrid\n            }",
        "            if !images.isEmpty {\n"
        "                imageGrid\n"
        "                    .contextMenu {\n"
        "                        if let hermesNextStartMultiSelect, !entry.id.hasPrefix(\"local-\") {\n"
        "                            Button(String(localized: \"Multi-Select Messages\"), systemImage: \"checklist\") {\n"
        "                                hermesNextStartMultiSelect(entry.id)\n"
        "                            }\n"
        "                        }\n"
        "                    }\n"
        "            }",
    )
    if not ok2:
        _warn("chat_message_export", "UserBubble imageGrid anchor mismatch")
        return False, {}

    ub_new, ok3 = _replace_once(
        ub_step2,
        "                    ShareLink(item: parts.plainText)\n                }",
        "                    ShareLink(item: parts.plainText)\n"
        "                    if let hermesNextStartMultiSelect, !entry.id.hasPrefix(\"local-\") {\n"
        "                        Divider()\n"
        "                        Button(String(localized: \"Multi-Select Messages\"), systemImage: \"checklist\") {\n"
        "                            hermesNextStartMultiSelect(entry.id)\n"
        "                        }\n"
        "                    }\n"
        "                }",
    )
    if not ok3:
        _warn("chat_message_export", "UserBubble contextMenu anchor mismatch")
        return False, {}

    # 2. VoiceMessageViews.swift: env + VoiceMessageBubble contextMenu
    vm_step1, ok4 = _replace_once(
        vm_orig,
        "    var fill = Theme.surface\n\n    @Environment(\\.clipBackend) private var backend",
        "    var fill = Theme.surface\n\n    @Environment(\\.clipBackend) private var backend\n"
        "    @Environment(\\.hermesNextStartMultiSelect) private var hermesNextStartMultiSelect",
    )
    if not ok4:
        _warn("chat_message_export", "VoiceMessageBubble env anchor mismatch")
        return False, {}

    vm_new, ok5 = _replace_once(
        vm_step1,
        "            if let url = clip.localURL {\n"
        "                Button(\"Save Audio…\", systemImage: \"square.and.arrow.down\") { exporting = true }\n"
        "                ShareLink(item: url)\n"
        "            }\n"
        "        }",
        "            if let url = clip.localURL {\n"
        "                Button(\"Save Audio…\", systemImage: \"square.and.arrow.down\") { exporting = true }\n"
        "                ShareLink(item: url)\n"
        "            }\n"
        "            if let hermesNextStartMultiSelect, !entry.id.hasPrefix(\"local-\") {\n"
        "                Divider()\n"
        "                Button(String(localized: \"Multi-Select Messages\"), systemImage: \"checklist\") {\n"
        "                    hermesNextStartMultiSelect(entry.id)\n"
        "                }\n"
        "            }\n"
        "        }",
    )
    if not ok5:
        _warn("chat_message_export", "VoiceMessageBubble contextMenu anchor mismatch")
        return False, {}

    # 3. AssistantTurnView.swift: env + replyMenu
    at_step1, ok6 = _replace_once(
        at_orig,
        "    @Environment(\\.quoteActions) private var quoteActions",
        "    @Environment(\\.quoteActions) private var quoteActions\n"
        "    @Environment(\\.hermesNextStartMultiSelect) private var hermesNextStartMultiSelect",
    )
    if not ok6:
        _warn("chat_message_export", "AssistantTurnView env anchor mismatch")
        return False, {}

    at_new, ok7 = _replace_once(
        at_step1,
        "        ShareLink(item: turn.copyableText) { Label(\"Share…\", systemImage: \"square.and.arrow.up\") }",
        "        ShareLink(item: turn.copyableText) { Label(\"Share…\", systemImage: \"square.and.arrow.up\") }\n"
        "        if let hermesNextStartMultiSelect, !turn.isWorking {\n"
        "            Button(String(localized: \"Multi-Select Messages\"), systemImage: \"checklist\") {\n"
        "                hermesNextStartMultiSelect(turn.id)\n"
        "            }\n"
        "        }",
    )
    if not ok7:
        _warn("chat_message_export", "AssistantTurnView replyMenu anchor mismatch")
        return False, {}

    ub_path.write_text(ub_new, encoding="utf-8")
    vm_path.write_text(vm_new, encoding="utf-8")
    at_path.write_text(at_new, encoding="utf-8")
    return True, {ub_path: ub_orig, vm_path: vm_orig, at_path: at_orig}


def apply_chat_screen_shell(
    root: pathlib.Path,
    *,
    ctx_ok: bool,
    outline_ok: bool,
    export_ok: bool,
) -> bool:
    """Wire the unified HermesNextChatTools shell into ChatScreen.swift using ONLY succeeded features."""
    if not (ctx_ok or outline_ok or export_ok):
        return True

    cs_path = root / "App/Views/Chat/ChatScreen.swift"
    if not cs_path.is_file():
        _warn("chat_tools_shell", "ChatScreen.swift not found")
        return False

    original = cs_path.read_text(encoding="utf-8")
    if "hermesNextChatSheet" in original:
        return True

    # 1. State property
    step1, ok1 = _replace_once(
        original,
        "    @State private var showsPermissions = false",
        "    @State private var showsPermissions = false\n"
        "    @State private var hermesNextChatSheet: HermesNextChatSheet?",
    )
    if not ok1:
        _warn("chat_tools_shell", "ChatScreen state anchor mismatch")
        return False

    # 2. Presenter modifier + optional jump notice alert
    can_compact_expr = "conversation.hermesNextCanCompactSafely" if ctx_ok else "false"
    compact_reason_expr = "conversation.hermesNextCompactUnavailableReason" if ctx_ok else "nil"
    on_compact_expr = "{ conversation.hermesNextCompactSafely() }" if ctx_ok else "nil"
    on_jump_expr = (
        "{ rowID, displayID in conversation.hermesNextJumpTarget = .init(nonce: UUID(), rowID: rowID, displayID: displayID) }"
        if outline_ok
        else "nil"
    )
    alert_block = (
        '\n        .alert(\n'
        '            String(localized: "My Questions"),\n'
        '            isPresented: Binding(get: { conversation.hermesNextJumpNotice != nil }, set: { if !$0 { conversation.hermesNextJumpNotice = nil } })\n'
        '        ) {\n'
        '            Button(String(localized: "OK"), role: .cancel) {}\n'
        '        } message: {\n'
        '            Text(conversation.hermesNextJumpNotice ?? "")\n'
        '        }'
        if outline_ok
        else ""
    )

    presenter_inject = (
        "        .modifier(CheckpointSheets(model: conversation.checkpoints))\n"
        "        .modifier(\n"
        "            HermesNextChatToolsPresenter(\n"
        "                conversation: conversation,\n"
        "                activeSheet: $hermesNextChatSheet,\n"
        f"                availability: HermesNextChatToolsAvailability(contextUsage: {'true' if ctx_ok else 'false'}, questionsOutline: {'true' if outline_ok else 'false'}, messageExport: {'true' if export_ok else 'false'}),\n"
        f"                canCompact: {can_compact_expr},\n"
        f"                compactUnavailableReason: {compact_reason_expr},\n"
        f"                onCompact: {on_compact_expr},\n"
        f"                onJumpToRow: {on_jump_expr}\n"
        "            )\n"
        "        )"
        + alert_block
    )
    step2, ok2 = _replace_once(
        step1,
        "        .modifier(CheckpointSheets(model: conversation.checkpoints))",
        presenter_inject,
    )
    if not ok2:
        _warn("chat_tools_shell", "ChatScreen CheckpointSheets anchor mismatch")
        return False

    # 3. Toolbar: macOS branch
    mac_anchor = (
        "        ToolbarItem(placement: .primaryAction) {\n"
        "            newChatButton\n"
        "        }\n"
        "        .hidden(isBotChat)"
    )
    mac_ring = (
        "        ToolbarItem(placement: .primaryAction) {\n"
        "            HermesNextContextUsageRingButton(conversation: conversation) { hermesNextChatSheet = .contextUsage }\n"
        "        }\n"
        "        .hidden(windowIsNarrow || dynamicTypeSize.isAccessibilitySize)\n"
        if ctx_ok
        else ""
    )
    mac_inject = (
        mac_ring
        + "        ToolbarItem(placement: .primaryAction) {\n"
        "            hermesNextNormalChatToolsMenu\n"
        "        }\n"
        "        .hidden(isBotChat)\n"
        + mac_anchor
    )
    step3, ok3 = _replace_once(step2, mac_anchor, mac_inject)
    if not ok3:
        _warn("chat_tools_shell", "ChatScreen macOS toolbar anchor mismatch")
        return False

    # 4. Toolbar: iOS horizontal branch
    ios_anchor = (
        "            ToolbarItem(placement: .primaryAction) {\n"
        "                if isBotChat {\n"
        "                    botMenu\n"
        "                } else {\n"
        "                    newChatButton\n"
        "                }\n"
        "            }"
    )
    ios_ring = (
        "            if !windowIsNarrow, !dynamicTypeSize.isAccessibilitySize {\n"
        "                ToolbarItem(placement: .primaryAction) {\n"
        "                    HermesNextContextUsageRingButton(conversation: conversation) { hermesNextChatSheet = .contextUsage }\n"
        "                }\n"
        "            }\n"
        if ctx_ok
        else ""
    )
    ios_inject = (
        ios_ring
        + "            if !isBotChat {\n"
        "                ToolbarItem(placement: .primaryAction) {\n"
        "                    hermesNextNormalChatToolsMenu\n"
        "                }\n"
        "            }\n"
        + ios_anchor
    )
    step4, ok4 = _replace_once(step3, ios_anchor, ios_inject)
    if not ok4:
        _warn("chat_tools_shell", "ChatScreen iOS horizontal toolbar anchor mismatch")
        return False

    # 5. Toolbar: iPhone Duo verticalToolbar branch
    duo_anchor = (
        "        if isBotChat {\n"
        "            ToolbarItem(placement: .primaryAction) {\n"
        "                botMenu\n"
        "            }\n"
        "        }"
    )
    duo_ring = (
        "        if !windowIsNarrow, !dynamicTypeSize.isAccessibilitySize {\n"
        "            ToolbarItem(placement: .primaryAction) {\n"
        "                HermesNextContextUsageRingButton(conversation: conversation) { hermesNextChatSheet = .contextUsage }\n"
        "            }\n"
        "        }\n"
        if ctx_ok
        else ""
    )
    duo_inject = (
        duo_ring
        + "        if !isBotChat {\n"
        "            ToolbarItem(placement: .primaryAction) {\n"
        "                hermesNextNormalChatToolsMenu\n"
        "            }\n"
        "        }\n"
        + duo_anchor
    )
    step5, ok5 = _replace_once(step4, duo_anchor, duo_inject)
    if not ok5:
        _warn("chat_tools_shell", "ChatScreen verticalToolbar anchor mismatch")
        return False

    # 6. Bot chat ··· menu + helper property for normal chat menu
    bot_menu_anchor = (
        "                Button(\"Compact Chat\", systemImage: \"arrow.down.right.and.arrow.up.left\") {\n"
        "                    conversation.draft = \"/compact\"\n"
        "                    conversation.send()\n"
        "                }\n"
        "                .disabled(conversation.isWorking || conversation.sessionID == nil)\n"
        "            }"
    )
    bot_menu_inject = (
        "                Button(\"Compact Chat\", systemImage: \"arrow.down.right.and.arrow.up.left\") {\n"
        "                    conversation.draft = \"/compact\"\n"
        "                    conversation.send()\n"
        "                }\n"
        "                .disabled(conversation.isWorking || conversation.sessionID == nil)\n"
        "                Divider()\n"
        "                HermesNextChatToolsMenuItems(\n"
        f"                    availability: HermesNextChatToolsAvailability(contextUsage: {'true' if ctx_ok else 'false'}, questionsOutline: {'true' if outline_ok else 'false'}, messageExport: {'true' if export_ok else 'false'}),\n"
        "                    onOpenContextUsage: { hermesNextChatSheet = .contextUsage },\n"
        "                    onOpenQuestionsOutline: { hermesNextChatSheet = .questionsOutline },\n"
        "                    onOpenMessageExport: { hermesNextChatSheet = .messageExport(preselectID: nil) }\n"
        "                )\n"
        "            }"
    )
    step6, ok6 = _replace_once(step5, bot_menu_anchor, bot_menu_inject)
    if not ok6:
        _warn("chat_tools_shell", "ChatScreen botMenu anchor mismatch")
        return False

    helper_anchor = "    private var newChatButton: some View {"
    helper_inject = (
        "    private var hermesNextNormalChatToolsMenu: some View {\n"
        "        HermesNextNormalChatToolsMenu(\n"
        f"            availability: HermesNextChatToolsAvailability(contextUsage: {'true' if ctx_ok else 'false'}, questionsOutline: {'true' if outline_ok else 'false'}, messageExport: {'true' if export_ok else 'false'}),\n"
        "            onOpenContextUsage: { hermesNextChatSheet = .contextUsage },\n"
        "            onOpenQuestionsOutline: { hermesNextChatSheet = .questionsOutline },\n"
        "            onOpenMessageExport: { hermesNextChatSheet = .messageExport(preselectID: nil) }\n"
        "        )\n"
        "    }\n\n"
        + helper_anchor
    )
    step7, ok7 = _replace_once(step6, helper_anchor, helper_inject)
    if not ok7:
        _warn("chat_tools_shell", "ChatScreen newChatButton anchor mismatch")
        return False

    cs_path.write_text(step7, encoding="utf-8")
    return True


def _copy_components(root: pathlib.Path) -> bool:
    src_dir = root / "Customizations/Components"
    dst_dir = root / "App/HermesNext"
    for name in COMPONENT_FILES:
        if not (src_dir / name).is_file():
            _warn("chat_tools_components", f"Missing component file: {name}")
            return False
    dst_dir.mkdir(parents=True, exist_ok=True)
    for name in COMPONENT_FILES:
        shutil.copyfile(src_dir / name, dst_dir / name)
    return True


def _remove_components(root: pathlib.Path) -> None:
    dst_dir = root / "App/HermesNext"
    for name in COMPONENT_FILES:
        p = dst_dir / name
        if p.is_file():
            p.unlink()


def apply_all(root: pathlib.Path) -> dict[str, bool]:
    ctx_ok, ctx_backup = apply_chat_context_usage(root)
    outline_ok, outline_backup = apply_chat_questions_outline(root)
    export_ok, export_backup = apply_chat_message_export(root)

    if ctx_ok or outline_ok or export_ok:
        if not _copy_components(root):
            for backup in (export_backup, outline_backup, ctx_backup):
                for path, content in backup.items():
                    path.write_text(content, encoding="utf-8")
            _remove_components(root)
            return {
                "chat_context_usage": False,
                "chat_questions_outline": False,
                "chat_message_export": False,
            }

        shell_ok = apply_chat_screen_shell(
            root,
            ctx_ok=ctx_ok,
            outline_ok=outline_ok,
            export_ok=export_ok,
        )
        if not shell_ok:
            for backup in (export_backup, outline_backup, ctx_backup):
                for path, content in backup.items():
                    path.write_text(content, encoding="utf-8")
            _remove_components(root)
            return {
                "chat_context_usage": False,
                "chat_questions_outline": False,
                "chat_message_export": False,
            }
    else:
        _remove_components(root)

    return {
        "chat_context_usage": ctx_ok,
        "chat_questions_outline": outline_ok,
        "chat_message_export": export_ok,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Apply HermesNext chat tools overlays.")
    parser.add_argument("--root", default=str(pathlib.Path(__file__).resolve().parents[1]))
    parser.add_argument("--report", default="")
    args = parser.parse_args()

    root = pathlib.Path(args.root).resolve()
    report = apply_all(root)
    if args.report:
        pathlib.Path(args.report).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
