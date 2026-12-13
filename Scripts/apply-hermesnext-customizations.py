#!/usr/bin/env python3
"""Apply optional UI-only customizations to a disposable build checkout."""
import argparse
import json
import os
import pathlib
import plistlib
import re
import shutil

ROOT = pathlib.Path(__file__).resolve().parents[1]

def warning(message):
    print("::warning::HermesNext UI overlay: " + message)

def patch(root, path, expected, replacement, name):
    target = root / path
    if not target.is_file():
        warning(f"{name}: source missing; keeping upstream")
        return False
    text = target.read_text()
    if text.count(expected) != 1:
        warning(f"{name}: anchor changed; keeping upstream")
        return False
    target.write_text(text.replace(expected, replacement, 1))
    return True

def patch_atomic(root, path, patches, name):
    target = root / path
    if not target.is_file():
        warning(f"{name}: source missing; keeping upstream")
        return False
    text = target.read_text()
    if any(text.count(expected) != 1 for expected, _ in patches):
        warning(f"{name}: anchor changed; keeping upstream")
        return False
    for expected, replacement in patches:
        text = text.replace(expected, replacement, 1)
    target.write_text(text)
    return True

def apply_theme(root):
    tokens = json.loads((root / "Customizations/Theme/tokens.json").read_text())
    target = root / "App/Design/Theme.swift"
    if not target.is_file():
        warning("theme source missing; keeping upstream theme")
        return False
    text = target.read_text()
    lines = text.splitlines(keepends=True)
    expected = {item["expected"]: item["replacement"] for item in tokens}
    counts = {key: sum(line.rstrip("\r\n") == key for line in lines) for key in expected}
    if any(count != 1 for count in counts.values()):
        warning("theme token changed; keeping complete upstream theme")
        return False
    result = []
    for line in lines:
        body = line.rstrip("\r\n")
        result.append(expected.get(body, body) + line[len(body):])
    target.write_text("".join(result))
    return True

def _load_reviewed_catalog(source):
    local = json.loads(source.read_text())
    overlay = source.parent / "Localizable.overlay.xcstrings"
    if source.name == "Localizable.xcstrings":
        if overlay.is_file():
            extra = json.loads(overlay.read_text())
            for key, entry in extra.get("strings", {}).items():
                local["strings"][key] = entry
        for extra_json in sorted(source.parent.glob("zh-Hans-*.json")):
            mapping = json.loads(extra_json.read_text())
            for key, value in mapping.items():
                if isinstance(value, str) and value:
                    local["strings"][key] = {
                        "localizations": {
                            "zh-Hans": {
                                "stringUnit": {
                                    "state": "translated",
                                    "value": value,
                                }
                            }
                        }
                    }
    # Draft/unreviewed translations never enter the compiled fork resource.
    for entry in local["strings"].values():
        zh = entry.get("localizations", {}).get("zh-Hans")
        if zh and zh.get("stringUnit", {}).get("state") != "translated":
            del entry["localizations"]["zh-Hans"]
    return local

def _merge_or_write_catalog(local, search_dir, default_target, table_name, root):
    catalogs = sorted(search_dir.rglob(f"{table_name}.xcstrings"))
    legacy = list(search_dir.rglob(f"{table_name}.strings")) + list(search_dir.rglob(f"{table_name}.stringsdict"))
    if legacy or len(catalogs) > 1:
        warning(f"upstream {table_name} layout in {search_dir.relative_to(root)} changed; leaving upstream resources untouched")
        return None
    if catalogs:
        target = catalogs[0]
        original = json.loads(target.read_text())
        if original.get("sourceLanguage") != local.get("sourceLanguage"):
            warning(f"upstream development language in {target.relative_to(root)} changed; keeping upstream catalog")
            return None
        for key, entry in local["strings"].items():
            existing = original["strings"].get(key)
            if existing is None:
                original["strings"][key] = entry
            elif existing.get("shouldTranslate", True):
                incoming = entry.get("localizations", {}).get("zh-Hans")
                if incoming:
                    existing.setdefault("localizations", {}).setdefault("zh-Hans", incoming)
        target.write_text(json.dumps(original, ensure_ascii=False, indent=2) + "\n")
    else:
        target = default_target
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(local, ensure_ascii=False, indent=2) + "\n")
    return str(target.relative_to(root))

def apply_catalog(root):
    app = root / "App"
    source = root / "Customizations/Localization/Localizable.xcstrings"
    local = _load_reviewed_catalog(source)
    return _merge_or_write_catalog(local, app, app / "Resources/Localizable.xcstrings", "Localizable", root)

def _extract_module_patterns(module_dir):
    """Collect regex patterns for String(localized:) literals used in a Swift package target."""
    patterns = []
    literal_re = re.compile(r'String\(localized:\s*"((?:[^"\\]|\\.)*)"')
    interp_re = re.compile(r'\\\([^)]*\)')
    for swift_file in sorted(module_dir.rglob("*.swift")):
        text = swift_file.read_text(errors="replace")
        for m in literal_re.finditer(text):
            raw = m.group(1)
            parts = interp_re.split(raw)
            unescaped = [p.replace('\\"', '"').replace('\\n', '\n').replace('\\\\', '\\') for p in parts]
            regex = "^" + r"%(?:\d+\$)?(?:ll|l)?[@dfs]".join(re.escape(p) for p in unescaped) + "$"
            patterns.append(re.compile(regex))
    return patterns

def apply_hermespush_catalog(root):
    """Inject only HermesPush-scoped reviewed strings into HermesPush's Bundle.module resources.

    Scoping to keys actually referenced by HermesPush avoids Xcode 27 GenerateStringSymbols
    case-collision errors from unrelated main-app strings.
    """
    push_dir = root / "Packages/HermesKit/Sources/HermesPush"
    push_res = push_dir / "Resources"
    if not push_res.is_dir():
        warning("HermesPush Resources dir missing; skipping module catalog")
        return None
    source = root / "Customizations/Localization/Localizable.xcstrings"
    local = _load_reviewed_catalog(source)
    patterns = _extract_module_patterns(push_dir)
    scoped_strings = {}
    for key, entry in local["strings"].items():
        if any(pat.match(key) for pat in patterns):
            scoped_strings[key] = entry
    scoped = {
        "sourceLanguage": local["sourceLanguage"],
        "strings": scoped_strings,
        "version": local.get("version", "1.0"),
    }
    return _merge_or_write_catalog(scoped, push_res, push_res / "Localizable.xcstrings", "Localizable", root)

def apply_widgets_catalog(root):
    """Inject Chinese string catalog into Push/Widgets so Dynamic Island and Lock Screen cards localize cleanly."""
    widgets_dir = root / "Push/Widgets"
    if not widgets_dir.is_dir():
        warning("Push/Widgets dir missing; skipping widgets catalog")
        return None
    translations = {
        "Waiting": "等待确认",
        "Needs you": "需要你确认",
        "Done": "已完成",
        "Done · %@": "已完成 · %@",
        "Didn't finish": "未完成",
        "Deny": "拒绝",
        "Allow Once": "允许一次",
        "Step %lld of %lld": "第 %1$lld 步 / 共 %2$lld 步",
        "Working": "处理中",
        "Continuing": "继续执行",
        "Connecting": "连接中",
        "Listening": "聆听中",
        "Speaking": "说话中",
        "Muted": "已静音",
        "On hold": "保持中",
        "Mute": "静音",
        "Unmute": "取消静音",
        "End": "结束",
        "Hermes needs you": "Hermes 需要你处理",
        "Answer Hermes": "回应 Hermes",
        "Allows or denies the command Hermes is waiting on.": "允许或拒绝 Hermes 正在等待确认的命令。",
        "End the Call": "结束通话",
        "Mute or Unmute the Call": "静音或取消静音通话",
        "Starts a call with Hermes or one of your Bots.": "与 Hermes 或你的任意 Bot 发起通话。",
        "Starts a call with Hermes.": "与 Hermes 发起通话。",
        "Talk to Hermes": "与 Hermes 通话",
        "Talk to ${bot}": "与 ${bot} 通话",
    }
    local = {
        "sourceLanguage": "en",
        "version": "1.0",
        "strings": {
            key: {
                "localizations": {
                    "zh-Hans": {
                        "stringUnit": {
                            "state": "translated",
                            "value": value,
                        }
                    }
                }
            }
            for key, value in translations.items()
        },
    }
    return _merge_or_write_catalog(local, widgets_dir, widgets_dir / "Localizable.xcstrings", "Localizable", root)

def apply_notification_content_catalog(root):
    """Inject Chinese string catalog into Push/NotificationContent so rich notification cards localize cleanly."""
    notif_dir = root / "Push/NotificationContent"
    if not notif_dir.is_dir():
        warning("Push/NotificationContent dir missing; skipping notification content catalog")
        return None
    translations = {
        "%@ needs your permission": "%@ 需要你的授权",
        "Run this command?": "要运行这条命令吗？",
        "%@ needs you": "%@ 需要你处理",
        "%lld questions. Answer the first here, or open Hermes for all of them.": "共 %lld 个问题。可在此先回答第一个，或打开 Hermes 查看全部。",
        "Reply answers it on the card, and the card goes back to Ready.": "回复后会更新到卡片上，卡片将回到「就绪」状态。",
        "This question has expired.": "该问题已过期。",
        "Hermes is waiting for your answer.": "Hermes 正在等待你的回复。",
        "Hermes is paused until you answer.": "Hermes 已暂停，等待你回复后继续。",
    }
    local = {
        "sourceLanguage": "en",
        "version": "1.0",
        "strings": {
            key: {
                "localizations": {
                    "zh-Hans": {
                        "stringUnit": {
                            "state": "translated",
                            "value": value,
                        }
                    }
                }
            }
            for key, value in translations.items()
        },
    }
    return _merge_or_write_catalog(local, notif_dir, notif_dir / "Localizable.xcstrings", "Localizable", root)

def apply_infoplist_catalog(root):
    """Inject reviewed InfoPlist.xcstrings for iOS system permission prompts."""
    source = root / "Customizations/Localization/InfoPlist.xcstrings"
    if not source.is_file():
        return None
    app = root / "App"
    local = _load_reviewed_catalog(source)
    return _merge_or_write_catalog(local, app, app / "Resources/InfoPlist.xcstrings", "InfoPlist", root)

def apply_language_entry(root):
    destination = root / "App/HermesNext/HermesNextLanguageSettings.swift"
    if destination.exists():
        warning("language component path occupied; keeping upstream Settings")
        return {}
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(root / "Customizations/Components/HermesNextLanguageSettings.swift", destination)
    settings = "App/Views/Settings/SettingsView.swift"
    results = {}
    a = "            Form {\n                GatewaysSection(editing: $editing, isAddingBot: $isAddingBot)"
    results["phone_settings"] = patch(root, settings, a, a.replace("                GatewaysSection", "                HermesNextLanguageSection()\n                GatewaysSection"), "iPhone Settings")
    a = "        default:\n            Form {\n                AppearanceSection()\n                AboutSection()"
    results["split_settings"] = patch(root, settings, a, a.replace("                AppearanceSection()", "                HermesNextLanguageSection()\n                AppearanceSection()"), "split Settings")
    a = '        Form {\n            Section {\n                Picker("Appearance", selection: $appearance) {'
    results["mac_settings"] = patch(root, "App/Views/Settings/MacSettingsView.swift", a, a.replace("            Section {", "            HermesNextLanguageSection()\n            Section {", 1), "Mac Settings")
    welcome = "App/Views/Welcome/WelcomeTour.swift"
    a = "                WelcomeBrand()\n                    .frame(maxWidth: .infinity, alignment: .leading)\n                    .padding(.horizontal, 20)\n                    .padding(.top, 8)"
    b = "                HStack {\n                    WelcomeBrand()\n                    Spacer(minLength: 8)\n                    HermesNextLanguageButton(iconOnly: true)\n                }\n                .padding(.horizontal, 20)\n                .padding(.top, 8)"
    results["phone_welcome"] = patch(root, welcome, a, b, "iPhone welcome")
    a = "                WelcomeBrand(size: 26)\n                    .padding(.bottom, 26)"
    b = "                HStack {\n                    WelcomeBrand(size: 26)\n                    Spacer(minLength: 8)\n                    HermesNextLanguageButton(iconOnly: true)\n                }\n                .padding(.bottom, 26)"
    results["pad_welcome"] = patch(root, welcome, a, b, "iPad welcome")
    return results

def apply_keyboard_send(root):
    """Wire iOS soft-keyboard Return key to sendWithReturn atomically."""
    patches = [
        (
            '        view.accessibilityLabel = String(localized: "Message")',
            '        view.accessibilityLabel = String(localized: "Message")\n'
            '        view.sendWithReturn = sendWithReturn\n'
            '        view.returnKeyType = sendWithReturn ? .send : .default',
        ),
        (
            "        view.onKey = onKey\n"
            "        view.menuOpen = menuOpen\n"
            "        view.isEditable = isEnabled",
            "        view.onKey = onKey\n"
            "        view.menuOpen = menuOpen\n"
            "        view.sendWithReturn = sendWithReturn\n"
            "        let desiredReturnKey: UIReturnKeyType = sendWithReturn ? .send : .default\n"
            "        if view.returnKeyType != desiredReturnKey {\n"
            "            view.returnKeyType = desiredReturnKey\n"
            "            if view.isFirstResponder {\n"
            "                view.reloadInputViews()\n"
            "            }\n"
            "        }\n"
            "        view.isEditable = isEnabled",
        ),
        (
            "    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {\n"
            '        // "@writer " typed out in full becomes the pill it names.',
            "    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {\n"
            '        if text == "\\n", range.length == 0, parent.sendWithReturn, textView.markedTextRange == nil {\n'
            "            return !parent.onKey(.send)\n"
            "        }\n"
            '        // "@writer " typed out in full becomes the pill it names.',
        ),
    ]
    return patch_atomic(root, "App/Views/Composer/PillTextView.swift", patches, "keyboard send")

def apply_chat_list_style(root):
    """Apply Fusion C style (3-pill bar + Today/Yesterday/Earlier + independent light cards) to compact iPhone Chats list only."""
    source = root / "Customizations/Components/HermesNextChatListStyle.swift"
    destination = root / "App/HermesNext/HermesNextChatListStyle.swift"
    if not source.is_file() or destination.exists():
        warning("chat list style component unavailable; keeping upstream")
        return False
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    patches = [
        (
            "            .listStyle(.plain)\n"
            "            .scrollContentBackground(isCompact ? .automatic : .hidden)\n"
            "            .environment(\\.defaultMinListRowHeight, 10)\n"
            "            .environment(\\.sidebarShowsSelection, !isCompact)",
            "            .listStyle(.plain)\n"
            "            .modifier(HermesNextChatListChrome(isCompact: isCompact, isChatList: botRoster == nil && !isSearching))\n"
            "            .environment(\\.defaultMinListRowHeight, 10)\n"
            "            .environment(\\.sidebarShowsSelection, !isCompact)",
        ),
        (
            "        if !isSearching {\n"
            "            navigationRows(roster: botRoster)\n"
            "            if botRoster == nil, workspace.showsProjects {\n"
            "                ProjectSidebarSection(workspace: workspace)\n"
            "            }\n",
            "        if !isSearching {\n"
            "            if isCompact, botRoster == nil, HermesNextPreferences.shared.chatCardStyleEnabled {\n"
            "                HermesNextQuickPillsRow(workspace: workspace)\n"
            "            } else {\n"
            "                navigationRows(roster: botRoster)\n"
            "                if botRoster == nil, workspace.showsProjects {\n"
            "                    ProjectSidebarSection(workspace: workspace)\n"
            "                }\n"
            "            }\n",
        ),
        (
            "        let shown = workspace.inboxSessions\n"
            "        let listed = ChatListSnapshot.listed(shown, firstFrame: isFirstFrame)\n"
            "        // Each row learns the key of the row under it, so it can drop its hairline above the\n"
            "        // selection while the selection is still read only by the rows (`docs/inbox.md` §2).\n"
            "        ForEach(InboxRowChrome.rowsBelow(listed) { $0.stableID }, id: \\.row.stableID) { pair in\n"
            "            sessionRow(pair.row, below: pair.below)\n"
            "        }",
            "        let shown = workspace.inboxSessions\n"
            "        let listed = ChatListSnapshot.listed(shown, firstFrame: isFirstFrame)\n"
            "        if isCompact, HermesNextPreferences.shared.chatCardStyleEnabled {\n"
            "            ForEach(HermesNextChatBucket.group(listed, workspace: workspace)) { bucket in\n"
            "                SidebarSectionTitle(title: bucket.title)\n"
            "                ForEach(bucket.sessions, id: \\.stableID) { session in\n"
            "                    sessionRow(session, below: nil)\n"
            "                }\n"
            "            }\n"
            "        } else {\n"
            "            ForEach(InboxRowChrome.rowsBelow(listed) { $0.stableID }, id: \\.row.stableID) { pair in\n"
            "                sessionRow(pair.row, below: pair.below)\n"
            "            }\n"
            "        }",
        ),
        (
            "private struct SessionRow: View {\n"
            "    let session: HermesSession\n"
            "    /// The key of the chat under this one; nil for the last row.\n"
            "    let below: String?\n"
            "    let workspace: BotWorkspace\n"
            "\n"
            "    @Environment(\\.sidebarShowsSelection) private var showsSelection\n"
            "\n"
            "    var body: some View {\n"
            "        let item = SidebarItem.session(session.stableID)\n"
            "        let isSelected = workspace.selection == item\n"
            "        let separates = InboxRowChrome.showsSeparator(\n"
            "            isLit: isSelected && showsSelection,\n"
            "            rowBelowIsLit: showsSelection && below.map { workspace.selection == .session($0) } == true,\n"
            "            isLast: below == nil\n"
            "        )\n"
            "        SidebarRow(isSelected: isSelected, height: InboxMetrics.rowHeight) {\n"
            "            workspace.pick(item)\n"
            "        } label: {\n"
            "            ChatInboxRow(session: session, workspace: workspace)\n"
            "        }\n"
            "        // On the row's content, which the list insets to the text on both sides (`chatRow.rule`).\n"
            "        .overlay(alignment: .bottom) {\n"
            "            if separates { RowSeparator() }\n"
            "        }",
            "private struct SessionRow: View {\n"
            "    let session: HermesSession\n"
            "    /// The key of the chat under this one; nil for the last row.\n"
            "    let below: String?\n"
            "    let workspace: BotWorkspace\n"
            "\n"
            "    @Environment(\\.sidebarShowsSelection) private var showsSelection\n"
            "    @Environment(\\.hermesNextChatCardStyle) private var isCardStyle\n"
            "\n"
            "    var body: some View {\n"
            "        let item = SidebarItem.session(session.stableID)\n"
            "        let isSelected = workspace.selection == item\n"
            "        let separates = InboxRowChrome.showsSeparator(\n"
            "            isLit: isSelected && showsSelection,\n"
            "            rowBelowIsLit: showsSelection && below.map { workspace.selection == .session($0) } == true,\n"
            "            isLast: below == nil\n"
            "        )\n"
            "        Group {\n"
            "            if isCardStyle {\n"
            "                let isLive = workspace.activity.line(for: session.stableID)?.isLive == true\n"
            "                Button {\n"
            "                    workspace.pick(item)\n"
            "                } label: {\n"
            "                    ChatInboxRow(session: session, workspace: workspace)\n"
            "                        .padding(.horizontal, 14)\n"
            "                        .padding(.vertical, 10)\n"
            "                        .frame(maxWidth: .infinity, minHeight: InboxMetrics.rowHeight, alignment: .leading)\n"
            "                        .background(\n"
            "                            RoundedRectangle(cornerRadius: 14, style: .continuous)\n"
            "                                .fill(isLive ? Theme.link.opacity(0.06) : Theme.groupedCell)\n"
            "                        )\n"
            "                        .overlay(\n"
            "                            RoundedRectangle(cornerRadius: 14, style: .continuous)\n"
            "                                .strokeBorder(isLive ? Theme.link.opacity(0.28) : Theme.hairline, lineWidth: isLive ? 1 : 0.5)\n"
            "                        )\n"
            "                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))\n"
            "                }\n"
            "                .buttonStyle(.plain)\n"
            "                .foregroundStyle(Theme.primaryText)\n"
            "                .listRowInsets(EdgeInsets(top: 3.5, leading: 14, bottom: 3.5, trailing: 14))\n"
            "                .listRowSeparator(.hidden)\n"
            "                .listRowBackground(Color.clear)\n"
            "            } else {\n"
            "                SidebarRow(isSelected: isSelected, height: InboxMetrics.rowHeight) {\n"
            "                    workspace.pick(item)\n"
            "                } label: {\n"
            "                    ChatInboxRow(session: session, workspace: workspace)\n"
            "                }\n"
            "                .overlay(alignment: .bottom) {\n"
            "                    if separates { RowSeparator() }\n"
            "                }\n"
            "            }\n"
            "        }",
        ),
    ]
    ok = patch_atomic(root, "App/Views/Sidebar/SidebarView.swift", patches, "chat list style")
    if not ok and destination.exists():
        destination.unlink()
    return ok

def apply_gateway_order(root):
    """Enable drag-to-reorder gateways in Settings and sync order to top-left Gateway menu."""
    source = root / "Customizations/Components/HermesNextGatewayOrder.swift"
    destination = root / "App/HermesNext/HermesNextGatewayOrder.swift"
    if not source.is_file() or destination.exists():
        warning("gateway order component unavailable; keeping upstream")
        return False
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)

    settings_patches = [
        (
            "    @Environment(\\.dismiss) private var dismiss\n"
            "    @State private var editing: BotConfiguration?\n"
            "    @State private var isAddingBot = false",
            "    @Environment(\\.dismiss) private var dismiss\n"
            "    @State private var editing: BotConfiguration?\n"
            "    @State private var isAddingBot = false\n"
            "    #if os(iOS)\n"
            "    @State private var gatewayEditMode: EditMode = .inactive\n"
            "    #endif",
        ),
        (
            "            .formStyle(.grouped)\n"
            "            .onAppear {",
            "            .formStyle(.grouped)\n"
            "            #if os(iOS)\n"
            "            .environment(\\.editMode, $gatewayEditMode)\n"
            "            #endif\n"
            "            .onAppear {",
        ),
        (
            "private struct GatewaysSection: View {\n"
            "    @Environment(AppModel.self) private var app\n"
            "    @Binding var editing: BotConfiguration?\n"
            "    @Binding var isAddingBot: Bool\n"
            "    var inSidebar = false\n"
            "\n"
            "    var body: some View {\n"
            "        Section {\n"
            "            ForEach(app.bots) { bot in\n"
            "                Button {\n"
            "                    editing = bot\n"
            "                } label: {\n"
            "                    GatewayRow(bot: bot, workspace: app.workspaces[bot.id], inSidebar: inSidebar)\n"
            "                }\n"
            "                .buttonStyle(.plain)\n"
            "            }\n"
            '            Button("Add Gateway…", systemImage: "plus") {\n'
            "                isAddingBot = true\n"
            "            }\n"
            "        } header: {\n"
            '            Text("Hermes Gateways")\n'
            "        }",
            "private struct GatewaysSection: View {\n"
            "    @Environment(AppModel.self) private var app\n"
            "    @Binding var editing: BotConfiguration?\n"
            "    @Binding var isAddingBot: Bool\n"
            "    var inSidebar = false\n"
            "    #if os(iOS)\n"
            "    @Environment(\\.editMode) private var editMode\n"
            "    #endif\n"
            "\n"
            "    var body: some View {\n"
            "        let orderedBots = HermesNextGatewayOrder.shared.ordered(app.bots)\n"
            "        Section {\n"
            "            ForEach(orderedBots) { bot in\n"
            "                Button {\n"
            "                    editing = bot\n"
            "                } label: {\n"
            "                    GatewayRow(bot: bot, workspace: app.workspaces[bot.id], inSidebar: inSidebar)\n"
            "                }\n"
            "                .buttonStyle(.plain)\n"
            "                .deleteDisabled(true)\n"
            "            }\n"
            "            .onMove { source, destination in\n"
            "                HermesNextGatewayOrder.shared.move(in: app.bots, from: source, to: destination)\n"
            "            }\n"
            '            Button("Add Gateway…", systemImage: "plus") {\n'
            "                isAddingBot = true\n"
            "            }\n"
            "            .deleteDisabled(true)\n"
            "        } header: {\n"
            "            HStack {\n"
            '                Text("Hermes Gateways")\n'
            "                #if os(iOS)\n"
            "                if !inSidebar, app.bots.count > 1, HermesNextGatewayOrder.shared.isEnabled {\n"
            "                    Spacer()\n"
            '                    Button(editMode?.wrappedValue.isEditing == true ? String(localized: "Done") : String(localized: "Reorder")) {\n'
            "                        withAnimation {\n"
            "                            editMode?.wrappedValue = editMode?.wrappedValue.isEditing == true ? .inactive : .active\n"
            "                        }\n"
            "                    }\n"
            "                    .font(.footnote.weight(.medium))\n"
            "                    .textCase(nil)\n"
            "                }\n"
            "                #endif\n"
            "            }\n"
            "        }",
        ),
    ]

    sidebar_patches = [
        (
            '        Section("Hermes Gateways") {\n'
            "            ForEach(app.bots) { bot in",
            '        Section("Hermes Gateways") {\n'
            "            ForEach(HermesNextGatewayOrder.shared.ordered(app.bots)) { bot in",
        ),
    ]

    # Check both files atomically before modifying either.
    settings_target = root / "App/Views/Settings/SettingsView.swift"
    sidebar_target = root / "App/Views/Sidebar/SidebarView.swift"
    if not settings_target.is_file() or not sidebar_target.is_file():
        warning("gateway order: source missing; keeping upstream")
        destination.unlink()
        return False
    s_text = settings_target.read_text()
    sb_text = sidebar_target.read_text()
    if any(s_text.count(e) != 1 for e, _ in settings_patches) or any(sb_text.count(e) != 1 for e, _ in sidebar_patches):
        warning("gateway order: anchor changed; keeping upstream")
        destination.unlink()
        return False
    for e, r in settings_patches:
        s_text = s_text.replace(e, r, 1)
    for e, r in sidebar_patches:
        sb_text = sb_text.replace(e, r, 1)
    settings_target.write_text(s_text)
    sidebar_target.write_text(sb_text)
    return True

def apply_usage_millions(root):
    """Format token counts >= 1,000,000 with M suffix in UsageFooter."""
    expected = (
        "    static func compact(_ value: Int) -> String {\n"
        '        value >= 1000 ? (Double(value) / 1000).formatted(.number.precision(.fractionLength(1))) + "K" : "\\(value)"\n'
        "    }"
    )
    replacement = (
        "    static func compact(_ value: Int) -> String {\n"
        "        if value >= 1_000_000 {\n"
        '            return (Double(value) / 1_000_000).formatted(.number.precision(.fractionLength(1))) + "M"\n'
        "        }\n"
        '        return value >= 1000 ? (Double(value) / 1000).formatted(.number.precision(.fractionLength(1))) + "K" : "\\(value)"\n'
        "    }"
    )
    return patch(root, "App/Views/Chat/TurnExtras.swift", expected, replacement, "usage millions")

def apply_bot_reconnect_refresh(root):
    """Harden Bot Mode sign-in: clear stale credentials on mode/URL change or refusal, store password in Keychain for 1-shot auto-relogin, and show explicit inline errors in Edit Gateway."""
    store_source = root / "Customizations/Components/HermesNextBotPasswordStore.swift"
    store_dest = root / "App/HermesNext/HermesNextBotPasswordStore.swift"
    app_model_target = root / "App/Model/AppModel.swift"
    roster_target = root / "App/Model/BotRoster.swift"
    editor_target = root / "App/Views/Onboarding/BotEditorView.swift"
    if not store_source.is_file() or store_dest.exists():
        warning("bot reconnect refresh: password store component unavailable; keeping upstream")
        return False
    if not app_model_target.is_file() or not roster_target.is_file() or not editor_target.is_file():
        warning("bot reconnect refresh: source missing; keeping upstream")
        return False

    app_model_patches = [
        (
            "        let backendMoved = bot.backend == nil || bot.backend?.url != bots[index].backend?.url",
            "        let backendMoved = bot.backend == nil || bot.backend?.url != bots[index].backend?.url || bot.backend?.signIn != bots[index].backend?.signIn || bot.backend?.username != bots[index].backend?.username",
        ),
        (
            "            if let backendCredential {\n"
            "                try store.setBackendCredential(backendCredential, for: bot.id)\n"
            "            } else if backendMoved {\n"
            "                try? store.setBackendCredential(nil, for: bot.id)\n"
            "            }",
            "            if let backendCredential {\n"
            "                try store.setBackendCredential(backendCredential, for: bot.id)\n"
            "            } else if backendMoved {\n"
            "                try? store.setBackendCredential(nil, for: bot.id)\n"
            "            }\n"
            "            if bot.backend?.signIn != .password || backendMoved {\n"
            "                HermesNextBotPasswordStore.remove(for: bot.id)\n"
            "            }",
        ),
        (
            "    func removeBot(_ botID: UUID) throws {\n"
            "        var updated = bots\n"
            "        let certificate = bots.first { $0.id == botID }?.access?.clientCertificate?.fingerprint\n"
            "        updated.removeAll { $0.id == botID }\n"
            "        try store.save(updated)\n"
            "        try? store.removeAPIKey(for: botID)\n"
            "        try? store.setBackendCredential(nil, for: botID)",
            "    func clearBackendCredential(for botID: UUID) {\n"
            "        try? store.setBackendCredential(nil, for: botID)\n"
            "        HermesNextBotPasswordStore.remove(for: botID)\n"
            "    }\n\n"
            "    func removeBot(_ botID: UUID) throws {\n"
            "        var updated = bots\n"
            "        let certificate = bots.first { $0.id == botID }?.access?.clientCertificate?.fingerprint\n"
            "        updated.removeAll { $0.id == botID }\n"
            "        try store.save(updated)\n"
            "        try? store.removeAPIKey(for: botID)\n"
            "        try? store.setBackendCredential(nil, for: botID)\n"
            "        HermesNextBotPasswordStore.remove(for: botID)",
        ),
    ]

    roster_patches = [
        (
            "                guard link.signIn == .automatic else {\n"
            "                    state = .signInRequired(Problem.botSignInMissing(in: problemContext))\n"
            "                    return\n"
            "                }\n"
            "                _ = try await client.discoverSessionToken()",
            "                if link.signIn == .automatic {\n"
            "                    _ = try await client.discoverSessionToken()\n"
            "                } else if link.signIn == .password, let username = link.username,\n"
            "                          let password = HermesNextBotPasswordStore.load(for: botID, url: link.url, username: username) {\n"
            "                    try await client.signIn(username: username, password: password)\n"
            "                    await client.allowRequests()\n"
            "                } else {\n"
            "                    state = .signInRequired(Problem.botSignInMissing(in: problemContext))\n"
            "                    return\n"
            "                }",
        ),
        (
            "            let socket: GatewaySocket\n"
            "            do {\n"
            "                socket = try await client.connectGatewaySocket()\n"
            "                endStartingWatch()\n"
            "            } catch {\n"
            "                endStartingWatch()\n"
            "                throw error\n"
            "            }",
            "            let socket: GatewaySocket\n"
            "            do {\n"
            "                socket = try await client.connectGatewaySocket()\n"
            "                endStartingWatch()\n"
            "            } catch {\n"
            "                if link.signIn == .password, Self.mayNeedPassword(error),\n"
            "                   let username = link.username,\n"
            "                   let password = HermesNextBotPasswordStore.load(for: botID, url: link.url, username: username) {\n"
            "                    do {\n"
            "                        try await client.signIn(username: username, password: password)\n"
            "                        await client.allowRequests()\n"
            "                        socket = try await client.connectGatewaySocket()\n"
            "                        endStartingWatch()\n"
            "                    } catch {\n"
            "                        endStartingWatch()\n"
            "                        throw error\n"
            "                    }\n"
            "                } else {\n"
            "                    endStartingWatch()\n"
            "                    throw error\n"
            "                }\n"
            "            }",
        ),
        (
            "    func reconnectNow() async {\n"
            "        if stop != nil {\n"
            "            stop = nil\n"
            "            await client.allowRequests()\n"
            "        }\n"
            "        disconnect()\n"
            "        reconnectAttempts = 0\n"
            "        startConnect()\n"
            "        await connectTask?.value\n"
            "    }",
            "    func reconnectNow() async {\n"
            "        if stop != nil {\n"
            "            stop = nil\n"
            "            await client.allowRequests()\n"
            "        }\n"
            "        client = Self.makeClient(botID: botID, link: link, credential: savedCredential(), store: store)\n"
            "        disconnect()\n"
            "        reconnectAttempts = 0\n"
            "        startConnect()\n"
            "        await connectTask?.value\n"
            "    }",
        ),
    ]

    editor_patches = [
        (
            "                var link: BackendLink?\n"
            "                var credential: BackendCredential?\n"
            "                var botModeStop: BotModeStop?\n"
            "                if botMode, let backendURL {",
            "                var link: BackendLink?\n"
            "                var credential: BackendCredential?\n"
            "                var botModeStop: BotModeStop?\n"
            "                var savedPassword: String?\n"
            "                if botMode, let backendURL {",
        ),
        (
            "                    var save = BotModeSave(link: typed, typedToken: backendToken, check: check, signInRefused: false)\n"
            "                    if save.stop == nil, check?.acceptsBotMode != false {\n"
            "                        let existing = keepsBackendCredential ? editingBot.flatMap { app.backendCredential(for: $0) } : nil\n"
            "                        do {\n"
            "                            let probe = try await registry.trying(trial.credentials, at: trial.addresses) {\n"
            "                                try await AppModel.probeBackend(\n"
            "                                    url: backendURL, signIn: signIn, token: backendToken.trimmingCharacters(in: .whitespacesAndNewlines),\n"
            "                                    username: backendUsername, password: backendPassword, existing: existing\n"
            "                                )\n"
            "                            }\n"
            "                            link = typed\n"
            "                            credential = keepsBackendCredential ? nil : probe.credential\n"
            '                            detail += probe.botCount == 1 ? " · 1 Bot" : " · \\(probe.botCount) Bots"\n'
            "                        } catch where Self.refusesSignIn(error) {\n"
            "                            save = BotModeSave(link: typed, typedToken: backendToken, check: check, signInRefused: true)\n"
            "                        } catch {\n"
            "                            // Bot Mode's own row, naming the backend's host (`editor.botMode`): a\n"
            "                            // withheld token gets its token steps, a backend that's down the\n"
            "                            // `hermes serve` line.\n"
            "                            let problem = Problem.of(error, in: context(backendURL, place: .backend))\n"
            "                            phase = .failed(problem.inForm(botMode: true), botMode: true)\n"
            "                            return\n"
            "                        }\n"
            "                    }",
            "                    let save = BotModeSave(link: typed, typedToken: backendToken, check: check, signInRefused: false)\n"
            "                    if save.stop == nil, check?.acceptsBotMode != false {\n"
            "                        let existing = (keepsBackendCredential && signIn != .automatic) ? editingBot.flatMap { app.backendCredential(for: $0) } : nil\n"
            "                        if signIn == .password, backendPassword.isEmpty {\n"
            "                            savedPassword = editingBot.flatMap { HermesNextBotPasswordStore.load(for: $0.id, url: backendURL, username: backendUsername) }\n"
            "                        }\n"
            '                        let initialPassword = (backendPassword.isEmpty && existing == nil) ? (savedPassword ?? "") : backendPassword\n'
            "                        do {\n"
            "                            let probe = try await registry.trying(trial.credentials, at: trial.addresses) {\n"
            "                                try await AppModel.probeBackend(\n"
            "                                    url: backendURL, signIn: signIn, token: backendToken.trimmingCharacters(in: .whitespacesAndNewlines),\n"
            "                                    username: backendUsername, password: initialPassword, existing: existing\n"
            "                                )\n"
            "                            }\n"
            "                            link = typed\n"
            "                            credential = probe.credential\n"
            '                            detail += probe.botCount == 1 ? " · 1 Bot" : " · \\(probe.botCount) Bots"\n'
            "                        } catch where Self.refusesSignIn(error) {\n"
            "                            if signIn == .password, existing != nil, backendPassword.isEmpty, let stored = savedPassword, !stored.isEmpty {\n"
            "                                do {\n"
            "                                    let retryProbe = try await registry.trying(trial.credentials, at: trial.addresses) {\n"
            "                                        try await AppModel.probeBackend(\n"
            '                                            url: backendURL, signIn: signIn, token: "",\n'
            "                                            username: backendUsername, password: stored, existing: nil\n"
            "                                        )\n"
            "                                    }\n"
            "                                    link = typed\n"
            "                                    credential = retryProbe.credential\n"
            '                                    detail += retryProbe.botCount == 1 ? " · 1 Bot" : " · \\(retryProbe.botCount) Bots"\n'
            "                                } catch {\n"
            "                                    if let bot = editingBot { app.clearBackendCredential(for: bot.id) }\n"
            "                                    let problem = Problem.of(error, in: context(backendURL, place: .backend))\n"
            "                                    phase = .failed(problem.inForm(botMode: true), botMode: true)\n"
            "                                    return\n"
            "                                }\n"
            "                            } else {\n"
            "                                if let bot = editingBot { app.clearBackendCredential(for: bot.id) }\n"
            "                                let problem = Problem.of(error, in: context(backendURL, place: .backend))\n"
            "                                phase = .failed(problem.inForm(botMode: true), botMode: true)\n"
            "                                return\n"
            "                            }\n"
            "                        } catch {\n"
            "                            let problem = Problem.of(error, in: context(backendURL, place: .backend))\n"
            "                            phase = .failed(problem.inForm(botMode: true), botMode: true)\n"
            "                            return\n"
            "                        }\n"
            "                    } else if save.stop == .refused {\n"
            "                        if let bot = editingBot { app.clearBackendCredential(for: bot.id) }\n"
            "                        let problem = Problem.of(BackendClient.Failure.signInRequired, in: context(backendURL, place: .backend))\n"
            "                        phase = .failed(problem.inForm(botMode: true), botMode: true)\n"
            "                        return\n"
            "                    }",
        ),
        (
            "                    if let botModeStop, let added { app.workspaces[added.id]?.roster?.stayStopped(botModeStop) }\n"
            "                }\n"
            "                try? await Task.sleep(for: .milliseconds(450))",
            "                    if let botModeStop, let added { app.workspaces[added.id]?.roster?.stayStopped(botModeStop) }\n"
            "                }\n"
            "                if let targetBotID = editingBot?.id ?? added?.id {\n"
            "                    if botMode, let backendURL, signIn == .password {\n"
            '                        let passwordToStore = !backendPassword.isEmpty ? backendPassword : (savedPassword ?? "")\n'
            "                        if !passwordToStore.isEmpty {\n"
            "                            HermesNextBotPasswordStore.save(passwordToStore, for: targetBotID, url: backendURL, username: backendUsername)\n"
            "                        }\n"
            "                    } else {\n"
            "                        HermesNextBotPasswordStore.remove(for: targetBotID)\n"
            "                    }\n"
            "                }\n"
            "                try? await Task.sleep(for: .milliseconds(450))",
        ),
    ]

    a_text = app_model_target.read_text()
    r_text = roster_target.read_text()
    e_text = editor_target.read_text()
    if (
        any(a_text.count(exp) != 1 for exp, _ in app_model_patches)
        or any(r_text.count(exp) != 1 for exp, _ in roster_patches)
        or any(e_text.count(exp) != 1 for exp, _ in editor_patches)
    ):
        warning("bot reconnect refresh: anchor changed; keeping upstream")
        return False

    store_dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(store_source, store_dest)
    for exp, rep in app_model_patches:
        a_text = a_text.replace(exp, rep, 1)
    for exp, rep in roster_patches:
        r_text = r_text.replace(exp, rep, 1)
    for exp, rep in editor_patches:
        e_text = e_text.replace(exp, rep, 1)
    app_model_target.write_text(a_text)
    roster_target.write_text(r_text)
    editor_target.write_text(e_text)
    return True

def apply_url_scheme(root):
    """Append hermesnext:// URL scheme alongside upstream hermesapp:// for exclusive deep-link routing (including Board Copy Link)."""
    plist_path = root / "App/Resources/Info.plist"
    pairing_path = root / "Packages/HermesKit/Sources/HermesKit/Storage/PairingLink.swift"
    board_path = root / "App/Model/BoardModel.swift"
    if not plist_path.is_file() or not pairing_path.is_file() or not board_path.is_file():
        warning("url scheme: source missing; keeping upstream")
        return False
    expected = '    public static let acceptedSchemes: Set<String> = [scheme, "hermesapp-dev"]'
    replacement = '    public static let acceptedSchemes: Set<String> = [scheme, "hermesapp-dev", "hermesnext"]'
    board_expected = (
        "        #if DEBUG\n"
        '        components.scheme = "hermesapp-dev"\n'
        "        #else\n"
        '        components.scheme = "hermesapp"\n'
        "        #endif"
    )
    board_replacement = (
        "        #if DEBUG\n"
        '        components.scheme = "hermesapp-dev"\n'
        "        #else\n"
        '        components.scheme = "hermesnext"\n'
        "        #endif"
    )
    p_text = pairing_path.read_text()
    b_text = board_path.read_text()
    if p_text.count(expected) != 1 or b_text.count(board_expected) != 1:
        warning("url scheme: anchor changed; keeping upstream")
        return False
    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    url_types = plist.get("CFBundleURLTypes")
    if not isinstance(url_types, list) or not url_types or not isinstance(url_types[0].get("CFBundleURLSchemes"), list):
        warning("url scheme: CFBundleURLTypes layout changed; keeping upstream Info.plist")
        return False
    pairing_path.write_text(p_text.replace(expected, replacement, 1))
    board_path.write_text(b_text.replace(board_expected, board_replacement, 1))
    schemes = url_types[0]["CFBundleURLSchemes"]
    if "hermesnext" not in schemes:
        schemes.append("hermesnext")
    with plist_path.open("wb") as f:
        plistlib.dump(plist, f, sort_keys=False)
    return True

def apply_local_live_activity(root):
    """Add opt-in local Live Activity fallback (pushType: nil) with SideStore Keychain bypass, compact step counter (e.g. 3/5), local completion notification, plan progress, questions, multi-task badge, 2-line steps, and configurable 3km keep-alive."""
    source = root / "Customizations/Components/HermesNextLocalLiveActivity.swift"
    destination = root / "App/HermesNext/HermesNextLocalLiveActivity.swift"
    plist_path = root / "App/Resources/Info.plist"
    controller_path = root / "Push/App/TurnActivityController.swift"
    widget_path = root / "Push/Widgets/HermesWidgets.swift"
    activity_model_path = root / "Packages/HermesKit/Sources/HermesPush/TurnActivity.swift"
    push_center_path = root / "Push/App/PushCenter.swift"
    if not source.is_file() or destination.exists():
        warning("local live activity component unavailable; keeping upstream")
        return False
    if not plist_path.is_file() or not controller_path.is_file() or not widget_path.is_file() or not activity_model_path.is_file() or not push_center_path.is_file():
        warning("local live activity: source missing; keeping upstream")
        return False

    controller_patches = [
        (
            "    private var pendingStart: Task<Void, Never>?\n"
            "    private var isBackground = false",
            "    private var pendingStart: Task<Void, Never>?\n"
            "    private var localSyncTasks: [String: Task<Void, Never>] = [:]\n"
            "    private var localNeedsYouTask: Task<Void, Never>?\n"
            "    private var localNeedsYouGeneration: UInt64 = 0\n"
            "    private var isBackground = false",
        ),
        (
            "    private var enabled: Bool {\n"
            "        center.preferences.liveActivity && ActivityAuthorizationInfo().areActivitiesEnabled && center.deviceToken != nil\n"
            "    }",
            "    private var usesLocalFallback: Bool {\n"
            "        center.deviceToken == nil && HermesNextLocalLiveActivitySettings.shared.isEnabled\n"
            "    }\n\n"
            "    private var usesLocalBackgroundAlerts: Bool {\n"
            "        center.deviceToken == nil && HermesNextLocalLiveActivitySettings.shared.localCompletionNotificationEnabled\n"
            "    }\n\n"
            "    private var usesLocalKeepAlive: Bool {\n"
            "        usesLocalFallback || usesLocalBackgroundAlerts\n"
            "    }\n\n"
            "    private var enabled: Bool {\n"
            "        ActivityAuthorizationInfo().areActivitiesEnabled\n"
            "            && ((center.preferences.liveActivity && center.deviceToken != nil) || usesLocalFallback)\n"
            "    }",
        ),
        (
            "    func turnFinished(in conversation: ConversationModel, ok: Bool, result: String?) {\n"
            "        guard running.removeValue(forKey: ObjectIdentifier(conversation)) != nil, let session = conversation.sessionID else { return }\n"
            "        for activity in Activity<TurnActivityAttributes>.activities where activity.attributes.sessionID == session {\n"
            "            let current = activity.content.state.state(keys: center.shared.keys(for: activity.attributes.gatewayID), token: center.shared.activityToken(creating: false))\n"
            "            var state = TurnActivityState(phase: .done, startedAt: current.startedAt, title: current.title, result: result, ok: ok)\n"
            "            state.endedAt = .now\n"
            "            let id = activity.id\n"
            "            Task { await Self.end(id, with: state, dismissal: .after(.now.addingTimeInterval(240))) }\n"
            "            forget(activity)\n"
            "        }\n"
            "    }",
            "    func turnFinished(in conversation: ConversationModel, ok: Bool, result: String?) {\n"
            "        guard let finished = running.removeValue(forKey: ObjectIdentifier(conversation)) else { return }\n"
            "        if !pruneAndCheckActiveTurns() {\n"
            "            HermesNextLocationKeepAlive.shared.endKeepAlive()\n"
            "            stopLocalNeedsYouMonitor()\n"
            "        }\n"
            "        guard let session = conversation.sessionID else { return }\n"
            "        let localMode = usesLocalFallback\n"
            "        if usesLocalBackgroundAlerts, isBackground {\n"
            '            let ws = center.model?.workspaces[finished.gatewayID]\n'
            '            let chatTitle = ws.map { center.chatTitle(of: conversation, in: $0) } ?? "HermesNext"\n'
            '            let gatewayName = ws?.bot.name ?? "HermesNext"\n'
            "            let isMuted = ws?.unread.isMuted(conversation.stableKey ?? session) ?? false\n"
            "            HermesNextLocalNotification.postTurnFinished(title: chatTitle, body: result, ok: ok, sessionID: session, gatewayID: finished.gatewayID, gatewayName: gatewayName, isMuted: isMuted)\n"
            "        }\n"
            "        let dismissSeconds: TimeInterval = localMode ? TimeInterval(HermesNextLocalLiveActivitySettings.shared.doneDismissDuration.rawValue) : 240\n"
            "        for activity in Activity<TurnActivityAttributes>.activities where activity.attributes.sessionID == session && activity.attributes.gatewayID == finished.gatewayID {\n"
            "            let current = activity.content.state.state(keys: center.shared.keys(for: activity.attributes.gatewayID), token: center.shared.activityToken(creating: false))\n"
            "            var state = TurnActivityState(phase: .done, startedAt: current.startedAt, title: current.title, result: result, ok: ok)\n"
            "            state.endedAt = .now\n"
            "            let id = activity.id\n"
            "            Task { await Self.end(id, with: state, dismissal: .after(.now.addingTimeInterval(dismissSeconds)), localMode: localMode) }\n"
            "            forget(activity)\n"
            "        }\n"
            "    }",
        ),
        (
            "    /// An approval on the activity was answered: back to working until the gateway says more.\n"
            "    func requestsResolved(_ ids: [String]) {\n"
            "        for activity in Activity<TurnActivityAttributes>.activities {\n"
            "            let state = activity.content.state.state(keys: center.shared.keys(for: activity.attributes.gatewayID), token: center.shared.activityToken(creating: false))\n"
            "            guard state.phase == .needsYou, let request = state.requestID, ids.contains(request) else { continue }\n"
            "            var next = state\n"
            "            next.phase = .working\n"
            "            next.command = nil\n"
            "            next.question = nil\n"
            "            next.requestID = nil\n"
            '            next.step = String(localized: "Continuing")\n'
            "            let id = activity.id\n"
            "            Task { await Self.update(id, to: next) }\n"
            "        }\n"
            "    }",
            "    /// An approval on the activity was answered: back to working until the gateway says more.\n"
            "    func requestsResolved(_ ids: [String]) {\n"
            "        let localMode = usesLocalFallback\n"
            "        for activity in Activity<TurnActivityAttributes>.activities {\n"
            "            let state = activity.content.state.state(keys: center.shared.keys(for: activity.attributes.gatewayID), token: center.shared.activityToken(creating: false))\n"
            "            guard state.phase == .needsYou, let request = state.requestID, ids.contains(request) else { continue }\n"
            "            var next = state\n"
            "            next.phase = .working\n"
            "            next.command = nil\n"
            "            next.question = nil\n"
            "            next.requestID = nil\n"
            '            next.step = String(localized: "Continuing")\n'
            "            let id = activity.id\n"
            "            Task { await Self.update(id, to: next, localMode: localMode) }\n"
            "        }\n"
            "    }",
        ),
        (
            "    /// Leaving: still in front for a moment, the last chance to start an activity.\n"
            "    func appWillResignActive() {\n"
            "        if enabled { _ = startDue() }\n"
            "    }\n\n"
            "    func appDidEnterBackground() {\n"
            "        isBackground = true\n"
            "        pendingStart?.cancel()\n"
            "        pendingStart = nil\n"
            "    }\n\n"
            "    func appDidBecomeActive() {\n"
            "        isBackground = false\n"
            "        scheduleStart()\n"
            "    }",
            "    /// Leaving: still in front for a moment, the last chance to start an activity.\n"
            "    func appWillResignActive() {\n"
            "        if enabled { _ = startDue(immediateOnLeave: true) }\n"
            "        if usesLocalKeepAlive, pruneAndCheckActiveTurns() {\n"
            "            HermesNextLocationKeepAlive.shared.beginKeepAlive()\n"
            "        }\n"
            "    }\n\n"
            "    func appDidEnterBackground() {\n"
            "        isBackground = true\n"
            "        pendingStart?.cancel()\n"
            "        pendingStart = nil\n"
            "        if pruneAndCheckActiveTurns() {\n"
            "            if usesLocalKeepAlive {\n"
            "                HermesNextLocationKeepAlive.shared.beginKeepAlive()\n"
            "            }\n"
            "            if usesLocalBackgroundAlerts {\n"
            "                startLocalNeedsYouMonitor()\n"
            "            }\n"
            "        }\n"
            "    }\n\n"
            "    func appDidBecomeActive() {\n"
            "        isBackground = false\n"
            "        HermesNextLocationKeepAlive.shared.endKeepAlive()\n"
            "        stopLocalNeedsYouMonitor()\n"
            "        scheduleStart()\n"
            "    }",
        ),
        (
            "    private func startDue() -> Double? {\n"
            "        var nextWait: Double?\n"
            "        let newest = Dictionary(grouping: running.values.filter { $0.conversation?.isWorking == true }, by: \\.gatewayID)\n"
            "            .compactMapValues { $0.max { $0.startedAt < $1.startedAt } }\n"
            "        for (gatewayID, turn) in newest {\n"
            "            let elapsed = Date.now.timeIntervalSince(turn.startedAt)\n"
            "            guard elapsed >= 15 else {\n"
            "                nextWait = min(nextWait ?? .infinity, 15 - elapsed)\n"
            "                continue\n"
            "            }",
            "    private func startDue(immediateOnLeave: Bool = false) -> Double? {\n"
            "        var nextWait: Double?\n"
            "        let threshold: Double = (immediateOnLeave && usesLocalFallback) ? 0.0 : 15.0\n"
            "        let newest = Dictionary(grouping: running.values.filter { $0.conversation?.isWorking == true }, by: \\.gatewayID)\n"
            "            .compactMapValues { $0.max { $0.startedAt < $1.startedAt } }\n"
            "        for (gatewayID, turn) in newest {\n"
            "            let elapsed = Date.now.timeIntervalSince(turn.startedAt)\n"
            "            guard elapsed >= threshold else {\n"
            "                nextWait = min(nextWait ?? .infinity, threshold - elapsed)\n"
            "                continue\n"
            "            }",
        ),
        (
            "            if existing.contains(where: { $0.attributes.sessionID == session && $0.activityState == .active }) { continue }",
            "            if let active = existing.first(where: { $0.attributes.sessionID == session && $0.activityState == .active }) {\n"
            "                if usesLocalFallback, localSyncTasks[active.id] == nil, let workspace = center.model?.workspaces[gatewayID] {\n"
            "                    let title = center.chatTitle(of: conversation, in: workspace)\n"
            "                    observeLocalUpdates(of: active, conversation: conversation, workspace: workspace, gatewayID: gatewayID, startedAt: turn.startedAt, title: title)\n"
            "                }\n"
            "                continue\n"
            "            }",
        ),
        (
            "        do {\n"
            "            let activity = try Activity.request(\n"
            "                attributes: attributes, content: .init(state: .init(state, token: Self.token), staleDate: .now.addingTimeInterval(900), relevanceScore: 50),\n"
            "                pushType: .token\n"
            "            )\n"
            "            observeToken(of: activity, workspace: workspace, session: session)\n"
            "        } catch {\n"
            "            center.recordActivityError(Self.refusal(error), error)\n"
            "        }",
            "        do {\n"
            "            let localMode = usesLocalFallback\n"
            "            let initialState = localMode ? buildLocalState(for: conversation, workspace: workspace, gatewayID: gatewayID, startedAt: startedAt, title: title) : state\n"
            "            let activity = try Activity.request(\n"
            "                attributes: attributes, content: .init(state: .init(initialState, token: localMode ? nil : Self.token), staleDate: localMode ? nil : .now.addingTimeInterval(900), relevanceScore: 50),\n"
            "                pushType: localMode ? nil : .token\n"
            "            )\n"
            "            if localMode {\n"
            "                observeLocalUpdates(of: activity, conversation: conversation, workspace: workspace, gatewayID: gatewayID, startedAt: startedAt, title: title)\n"
            "            } else {\n"
            "                observeToken(of: activity, workspace: workspace, session: session)\n"
            "            }\n"
            "        } catch {\n"
            "            center.recordActivityError(Self.refusal(error), error)\n"
            "        }",
        ),
        (
            "    private func forget(_ activity: Activity<TurnActivityAttributes>) {\n"
            "        tokenTasks.removeValue(forKey: activity.id)?.cancel()\n"
            "        guard let workspace = center.model?.workspaces[activity.attributes.gatewayID] else { return }",
            "    private func buildLocalState(for conversation: ConversationModel, workspace: BotWorkspace, gatewayID: UUID, startedAt: Date, title: String, stepOverride: String? = nil) -> TurnActivityState {\n"
            "        let otherRunning = running.values.filter { $0.gatewayID == gatewayID && $0.conversation !== conversation && $0.conversation?.isWorking == true }.count\n"
            '        let gatewaySubtitle = otherRunning > 0 ? String(localized: "\\(workspace.bot.name) · \\(otherRunning) more running") : workspace.bot.name\n'
            "        let progress: TurnActivityState.Progress? = conversation.live.flatMap { live in\n"
            "            live.turn.plan.isEmpty ? nil : TurnActivityState.Progress(\n"
            "                done: live.turn.plan.filter { $0.status == .completed }.count,\n"
            "                total: live.turn.plan.count\n"
            "            )\n"
            "        }\n"
            "        let question = Self.pendingQuestion(in: conversation)\n"
            "        let command = conversation.pendingApproval?.command\n"
            "        let requestID = conversation.pendingApproval.flatMap { $0.smartDenied || $0.isPaymentFill ? nil : $0.requestID }\n"
            "        let needsYou = (conversation.pendingApproval != nil || question != nil) && stepOverride == nil\n"
            '        let step = stepOverride ?? LiveActivity.line(for: conversation)?.text ?? conversation.liveStatus ?? String(localized: "Working")\n'
            "        return TurnActivityState(\n"
            "            phase: needsYou ? .needsYou : .working,\n"
            "            step: step,\n"
            "            startedAt: startedAt,\n"
            "            title: title,\n"
            "            progress: progress,\n"
            "            command: command,\n"
            "            question: command == nil ? question : nil,\n"
            "            requestID: requestID,\n"
            "            gateway: gatewaySubtitle\n"
            "        )\n"
            "    }\n\n"
            "    private func pruneAndCheckActiveTurns() -> Bool {\n"
            "        running = running.filter { $0.value.conversation?.isWorking == true }\n"
            "        return !running.isEmpty\n"
            "    }\n\n"
            "    private static func pendingQuestion(in conversation: ConversationModel) -> String? {\n"
            "        conversation.requests.first.map { request in\n"
            "            switch request.kind {\n"
            "            case .clarify(let questions):\n"
            "                return questions.first?.question ?? ConversationModel.title(of: request)\n"
            "            case .choose(let choice):\n"
            "                return choice.question\n"
            "            case .secret, .sudo, .vaultUnlock, .vaultSaveLogin, .vaultCode, .connection:\n"
            "                return ConversationModel.title(of: request)\n"
            "            }\n"
            "        }\n"
            "    }\n\n"
            "    private static func pendingNeedsYouID(in conversation: ConversationModel) -> String? {\n"
            "        if let approval = conversation.pendingApproval { return approval.requestID }\n"
            "        if let request = conversation.requests.first { return request.id }\n"
            "        return nil\n"
            "    }\n\n"
            "    private func hasOtherOnlineLocalWork(excluding activityID: String) -> Bool {\n"
            "        if localSyncTasks.keys.contains(where: { $0 != activityID }) { return true }\n"
            "        return running.values.contains { turn in\n"
            "            guard let conv = turn.conversation, conv.isWorking,\n"
            "                  let ws = center.model?.workspaces[turn.gatewayID], ws.connection.isOnline else { return false }\n"
            "            return true\n"
            "        }\n"
            "    }\n\n"
            "    private func startLocalNeedsYouMonitor() {\n"
            "        guard usesLocalBackgroundAlerts else { return }\n"
            "        localNeedsYouGeneration &+= 1\n"
            "        let generation = localNeedsYouGeneration\n"
            "        localNeedsYouTask?.cancel()\n"
            "        let initiallyPending = Set(running.values.compactMap { turn -> String? in\n"
            "            guard let conversation = turn.conversation, conversation.isWorking, let session = conversation.sessionID, let reqID = Self.pendingNeedsYouID(in: conversation) else { return nil }\n"
            "            return \"\\(turn.gatewayID.uuidString)::\\(session)::\\(reqID)\"\n"
            "        })\n"
            "        localNeedsYouTask = Task { [weak self] in\n"
            "            var notified = initiallyPending\n"
            "            while let self, !Task.isCancelled, self.isBackground, self.localNeedsYouGeneration == generation {\n"
            "                try? await Task.sleep(for: .seconds(2))\n"
            "                guard !Task.isCancelled, self.isBackground, self.localNeedsYouGeneration == generation else { break }\n"
            "                var activeRequestIDs = Set<String>()\n"
            "                var hasWorkingTurn = false\n"
            "                for (_, turn) in self.running {\n"
            "                    guard let conversation = turn.conversation, conversation.isWorking else { continue }\n"
            "                    hasWorkingTurn = true\n"
            "                    let question = Self.pendingQuestion(in: conversation)\n"
            "                    let command = conversation.pendingApproval?.command\n"
            "                    if let reqID = Self.pendingNeedsYouID(in: conversation), let session = conversation.sessionID, (conversation.pendingApproval != nil || question != nil) {\n"
            "                        let scopedKey = \"\\(turn.gatewayID.uuidString)::\\(session)::\\(reqID)\"\n"
            "                        activeRequestIDs.insert(scopedKey)\n"
            "                        if !notified.contains(scopedKey),\n"
            "                           let ws = self.center.model?.workspaces[turn.gatewayID] {\n"
            "                            notified.insert(scopedKey)\n"
            "                            let chatTitle = self.center.chatTitle(of: conversation, in: ws)\n"
            "                            HermesNextLocalNotification.postNeedsYou(title: chatTitle, body: command ?? question, isApproval: command != nil, sessionID: session, gatewayID: turn.gatewayID, gatewayName: ws.bot.name, requestID: reqID)\n"
            "                        }\n"
            "                    }\n"
            "                }\n"
            "                notified.formIntersection(activeRequestIDs)\n"
            "                if !hasWorkingTurn {\n"
            "                    HermesNextLocationKeepAlive.shared.endKeepAlive()\n"
            "                    break\n"
            "                }\n"
            "            }\n"
            "            if self?.localNeedsYouGeneration == generation { self?.localNeedsYouTask = nil }\n"
            "        }\n"
            "    }\n\n"
            "    private func stopLocalNeedsYouMonitor() {\n"
            "        localNeedsYouGeneration &+= 1\n"
            "        localNeedsYouTask?.cancel()\n"
            "        localNeedsYouTask = nil\n"
            "    }\n\n"
            "    private func observeLocalUpdates(of activity: Activity<TurnActivityAttributes>, conversation: ConversationModel, workspace: BotWorkspace, gatewayID: UUID, startedAt: Date, title: String) {\n"
            "        let activityID = activity.id\n"
            "        localSyncTasks[activityID]?.cancel()\n"
            "        localSyncTasks[activityID] = Task { [weak self, weak conversation, weak workspace] in\n"
            "            var lastState: TurnActivityState?\n"
            "            var offlineSince: Date?\n"
            "            while let self, !Task.isCancelled {\n"
            "                try? await Task.sleep(for: .seconds(2))\n"
            "                guard !Task.isCancelled, let conversation, let workspace else { break }\n"
            "                guard Self.activity(activityID)?.activityState == .active else { break }\n"
            "                guard conversation.isWorking else { break }\n"
            "                var stepOverride: String?\n"
            "                if workspace.connection.isOnline {\n"
            "                    offlineSince = nil\n"
            "                } else {\n"
            "                    let since = offlineSince ?? .now\n"
            "                    offlineSince = since\n"
            "                    let offlineSeconds = Date.now.timeIntervalSince(since)\n"
            "                    if offlineSeconds >= 180 {\n"
            '                        let stopped = self.buildLocalState(for: conversation, workspace: workspace, gatewayID: gatewayID, startedAt: startedAt, title: title, stepOverride: String(localized: "Disconnected · Keep-alive stopped"))\n'
            "                        await Self.update(activityID, to: stopped, localMode: true)\n"
            "                        self.localSyncTasks.removeValue(forKey: activityID)\n"
            "                        if !self.hasOtherOnlineLocalWork(excluding: activityID) {\n"
            "                            HermesNextLocationKeepAlive.shared.endKeepAlive()\n"
            "                        }\n"
            "                        break\n"
            "                    } else if offlineSeconds >= 10 {\n"
            '                        stepOverride = String(localized: "Connection interrupted · Reconnecting…")\n'
            "                    }\n"
            "                }\n"
            "                let next = self.buildLocalState(for: conversation, workspace: workspace, gatewayID: gatewayID, startedAt: startedAt, title: title, stepOverride: stepOverride)\n"
            "                guard next != lastState else { continue }\n"
            "                lastState = next\n"
            "                await Self.update(activityID, to: next, localMode: true)\n"
            "            }\n"
            "            if !Task.isCancelled {\n"
            "                self?.localSyncTasks.removeValue(forKey: activityID)\n"
            "            }\n"
            "        }\n"
            "    }\n\n"
            "    private func forget(_ activity: Activity<TurnActivityAttributes>) {\n"
            "        tokenTasks.removeValue(forKey: activity.id)?.cancel()\n"
            "        localSyncTasks.removeValue(forKey: activity.id)?.cancel()\n"
            "        if usesLocalFallback { return }\n"
            "        guard let workspace = center.model?.workspaces[activity.attributes.gatewayID] else { return }",
        ),
        (
            "    nonisolated private static func end(_ id: String, with state: TurnActivityState?, dismissal: ActivityUIDismissalPolicy) async {\n"
            "        await activity(id)?.end(state.map { .init(state: .init($0, token: token), staleDate: nil) }, dismissalPolicy: dismissal)\n"
            "    }\n\n"
            "    nonisolated private static func update(_ id: String, to state: TurnActivityState) async {\n"
            "        await activity(id)?.update(.init(state: .init(state, token: token), staleDate: nil))\n"
            "    }",
            "    nonisolated private static func end(_ id: String, with state: TurnActivityState?, dismissal: ActivityUIDismissalPolicy, localMode: Bool = false) async {\n"
            "        await activity(id)?.end(state.map { .init(state: .init($0, token: localMode ? nil : token), staleDate: nil) }, dismissalPolicy: dismissal)\n"
            "    }\n\n"
            "    nonisolated private static func update(_ id: String, to state: TurnActivityState, localMode: Bool = false) async {\n"
            "        await activity(id)?.update(.init(state: .init(state, token: localMode ? nil : token), staleDate: nil))\n"
            "    }",
        ),
    ]

    widget_patches = [
        (
            "        #if DEBUG\n"
            '        let scheme = "hermesapp-dev"\n'
            "        #else\n"
            '        let scheme = "hermesapp"\n'
            "        #endif",
            "        #if DEBUG\n"
            '        let scheme = "hermesapp-dev"\n'
            "        #else\n"
            '        let scheme = "hermesnext"\n'
            "        #endif",
        ),
        (
            "                    Text(state.gateway.map { _ in attributes.gatewayName } ?? attributes.gatewayName)",
            "                    Text(state.gateway ?? attributes.gatewayName)",
        ),
        (
            "            case .working:\n"
            "                if let step = state.step {\n"
            '                    Label(step, systemImage: "apple.terminal")\n'
            "                        .font(.subheadline)\n"
            "                        .lineLimit(1)\n"
            "                }",
            "            case .working:\n"
            "                if let step = state.step {\n"
            '                    Label(step, systemImage: "apple.terminal")\n'
            "                        .font(.subheadline)\n"
            "                        .lineLimit(2)\n"
            "                }",
        ),
        (
            "        case .working:\n"
            "            if let started = state.startedAt {\n"
            "                Text(timerInterval: started...Date.distantFuture, countsDown: false)\n"
            "                    .font(.subheadline.monospacedDigit().weight(.semibold))\n"
            "                    .foregroundStyle(.white)\n"
            "                    .frame(maxWidth: 52, alignment: .trailing)\n"
            "            }",
            "        case .working:\n"
            "            if let progress = state.progress, progress.total > 1 {\n"
            '                Text("\\(progress.done)/\\(progress.total)")\n'
            "                    .font(.subheadline.monospacedDigit().weight(.semibold))\n"
            "                    .foregroundStyle(.white)\n"
            "                    .frame(maxWidth: 52, alignment: .trailing)\n"
            "            } else if let started = state.startedAt {\n"
            "                Text(timerInterval: started...Date.distantFuture, countsDown: false)\n"
            "                    .font(.subheadline.monospacedDigit().weight(.semibold))\n"
            "                    .foregroundStyle(.white)\n"
            "                    .frame(maxWidth: 52, alignment: .trailing)\n"
            "            }",
        ),
    ]

    activity_model_expected = "            if let local, let token, let expected, token == expected { return local }"
    activity_model_replacement = "            if let local, (sealed == nil && token == nil) || (token != nil && token == expected) { return local }"
    push_center_expected = "        let appID = shared.gateway(notice.gateway?.id)?.appID ?? model.selectedBotID"
    push_center_replacement = "        let appID = shared.gateway(notice.gateway?.id)?.appID ?? notice.gateway.flatMap({ UUID(uuidString: $0.id) }) ?? model.selectedBotID"

    c_text = controller_path.read_text()
    w_text = widget_path.read_text()
    m_text = activity_model_path.read_text()
    p_text = push_center_path.read_text()
    if (
        any(c_text.count(e) != 1 for e, _ in controller_patches)
        or any(w_text.count(e) != 1 for e, _ in widget_patches)
        or m_text.count(activity_model_expected) != 1
        or p_text.count(push_center_expected) != 1
    ):
        warning("local live activity: anchor changed; keeping upstream")
        return False

    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    for e, r in controller_patches:
        c_text = c_text.replace(e, r, 1)
    controller_path.write_text(c_text)
    for e, r in widget_patches:
        w_text = w_text.replace(e, r, 1)
    widget_path.write_text(w_text)
    activity_model_path.write_text(m_text.replace(activity_model_expected, activity_model_replacement, 1))
    push_center_path.write_text(p_text.replace(push_center_expected, push_center_replacement, 1))

    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    bg_modes = plist.get("UIBackgroundModes")
    if not isinstance(bg_modes, list):
        bg_modes = []
        plist["UIBackgroundModes"] = bg_modes
    if "location" not in bg_modes:
        bg_modes.append("location")
    usage = "Used only on demand (3 km coarse accuracy) when Local Live Activity runs in the background to keep long-running task updates alive; stops automatically once the task finishes."
    plist["NSLocationWhenInUseUsageDescription"] = usage
    plist["NSLocationAlwaysAndWhenInUseUsageDescription"] = usage
    with plist_path.open("wb") as f:
        plistlib.dump(plist, f, sort_keys=False)
    return True

def apply_about_customizations(root):
    """Add Settings -> About -> HermesNext 定制 entry and standalone detail views."""
    source = root / "Customizations/Components/HermesNextAboutView.swift"
    destination = root / "App/HermesNext/HermesNextAboutView.swift"
    if not source.is_file() or destination.exists():
        warning("about customizations component unavailable; keeping upstream")
        return False
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    expected = (
        "            AboutVersionRow(version: SettingsView.versionString)\n"
        '            AboutLinkRow(title: "Source code on GitHub",'
    )
    replacement = (
        "            AboutVersionRow(version: SettingsView.versionString)\n"
        "            HermesNextAboutEntryRow()\n"
        '            AboutLinkRow(title: "Source code on GitHub",'
    )
    ok = patch(root, "App/Views/Settings/SettingsView.swift", expected, replacement, "about customizations")
    if not ok and destination.exists():
        destination.unlink()
    return ok

def _status_bool(value):
    if isinstance(value, dict):
        return bool(value) and all(bool(v) for v in value.values())
    return bool(value)

def write_build_manifest(root, result):
    """Generate App/HermesNext/HermesNextBuildManifest.swift from actual build-time patch outcomes."""
    release_file = root / "Scripts/hermesnext-release.json"
    release = json.loads(release_file.read_text()) if release_file.is_file() else {}
    version = os.environ.get("MARKETING_VERSION", "").strip() or str(release.get("version", "1.0.0"))
    build = os.environ.get("BUILD_NUMBER", "").strip() or str(release.get("build", "1"))
    upstream = (
        os.environ.get("HERMES_UPSTREAM_SHA", "").strip()[:7]
        or str(release.get("upstream_sha", "")).strip()[:7]
        or "0a1ccde"
    )

    specs = [
        ("prepare", "Build Identity & Standalone Config", "project.yml", True),
        ("catalog", "Main App & HermesKit Chinese Catalog", "App/Resources/Localizable.xcstrings", _status_bool(result.get("catalog"))),
        ("hermespush_catalog", "HermesPush Chinese Catalog", "HermesPush/Resources", _status_bool(result.get("hermespush_catalog"))),
        ("widgets_catalog", "Dynamic Island & Lock Screen Catalog", "Push/Widgets/Localizable.xcstrings", _status_bool(result.get("widgets_catalog"))),
        ("notification_content_catalog", "Notification Content Chinese Catalog", "Push/NotificationContent/Localizable.xcstrings", _status_bool(result.get("notification_content_catalog"))),
        ("infoplist_catalog", "System Permission Prompts Localization", "App/Resources/InfoPlist.xcstrings", _status_bool(result.get("infoplist_catalog"))),
        ("native_language_settings", "iOS Settings Language Entry", "App/Resources/Info.plist", _status_bool(result.get("native_language_settings"))),
        ("theme", "Theme Color Palette Overlay", "App/Design/Theme.swift", _status_bool(result.get("theme"))),
        ("language_entry", "In-App Language Switcher", "SettingsView · WelcomeTour", _status_bool(result.get("language_entry"))),
        ("keyboard_send", "iOS Keyboard Return-to-Send", "App/Views/Composer/PillTextView.swift", _status_bool(result.get("keyboard_send"))),
        ("chat_list_style", "iPhone Compact Card Chat List", "App/Views/Sidebar/SidebarView.swift", _status_bool(result.get("chat_list_style"))),
        ("gateway_order", "Gateway Drag-and-Drop Reorder", "SettingsView · SidebarView", _status_bool(result.get("gateway_order"))),
        ("usage_millions", "Million-Scale Token M Format", "App/Views/Chat/TurnExtras.swift", _status_bool(result.get("usage_millions"))),
        ("bot_reconnect_refresh", "Bot Re-Login & Credentials Manager", "AppModel · BotRoster · BotEditorView", _status_bool(result.get("bot_reconnect_refresh"))),
        ("url_scheme", "Dedicated hermesnext:// Scheme", "Info.plist · PairingLink · BoardModel", _status_bool(result.get("url_scheme"))),
        ("local_live_activity", "Local Live Activity & Location Keep-Alive", "TurnActivityController · HermesWidgets · PushCenter", _status_bool(result.get("local_live_activity"))),
        ("tool_descriptor_localization", "Tool Step Title Localization", "HermesKit/Transcript/ToolDescriptor.swift", _status_bool(result.get("tool_descriptor_localization"))),
        ("chinese_voice_end_call", "Chinese Voice End-Call Phrases", "HermesKit/Voice/EndCallIntent.swift", _status_bool(result.get("chinese_voice_end_call"))),
        ("about_customizations", "About Customizations Center & Bark Helper", "App/Views/Settings/SettingsView.swift", _status_bool(result.get("about_customizations"))),
    ]

    stability_report = root / ".hermesnext-stability-report.json"
    stability = json.loads(stability_report.read_text()) if stability_report.is_file() else {}
    voice_report = root / ".hermesnext-voice-report.json"
    voice = json.loads(voice_report.read_text()) if voice_report.is_file() else {}
    ux_report = root / ".hermesnext-ux-report.json"
    ux = json.loads(ux_report.read_text()) if ux_report.is_file() else {}
    chat_tools_report = root / ".hermesnext-chat-tools-report.json"
    chat_tools = json.loads(chat_tools_report.read_text()) if chat_tools_report.is_file() else {}
    specs.extend([
        ("chinese_voice_barge_in", "Chinese Voice Barge-In & Stop Phrases", "HermesKit/Voice/TalkEars.swift", bool(voice.get("chinese_voice_barge_in"))),
        ("apps_and_tools_cancel_fix", "Apps & Tools Refresh Cancellation Fix", "App/Model/AppsAndToolsModel.swift", bool(ux.get("apps_and_tools_cancel_fix"))),
        ("relative_time_localization", "Relative Time Units Localization", "App/Support/Formatting.swift", bool(ux.get("relative_time_localization"))),
        ("composer_attachment_send_race", "Composer Attachment Load & Send Sync", "ConversationModel · ComposerView", bool(ux.get("composer_attachment_send_race"))),
        ("edit_queued_draft_restore", "Edit Queued Draft Attachment & Skill Restore", "App/Model/ConversationModel.swift", bool(ux.get("edit_queued_draft_restore"))),
        ("gateway_scoped_queue_key", "Gateway-Scoped Queue & Outbox Isolation", "ConversationModel · BotWorkspace", bool(ux.get("gateway_scoped_queue_key"))),
        ("persist_queue_paused", "Persist Queue Paused State Across Relaunch", "ConversationModel · BotWorkspace", bool(ux.get("persist_queue_paused"))),
        ("queue_store_safe_write", "Safe Transactional Queue Store Write", "App/Model/FollowUps.swift", bool(ux.get("queue_store_safe_write"))),
        ("helper_team_dedup", "Helper Team Deduplication", "ConversationModel · SessionState", bool(stability.get("helper_team_dedup"))),
        ("resting_and_local_items_fix", "Resting & Local Items Stability Fix", "ConversationModel · TurnExtras", bool(stability.get("resting_and_local_items_fix"))),
        ("inspector_team_tab_fix", "Inspector Team Tab Resilience", "InspectorView · TeamViews", bool(stability.get("inspector_team_tab_fix"))),
        ("helper_team_completeness_fix", "Helper Team Completeness Fix", "ConversationModel · BotWorkspace", bool(stability.get("helper_team_completeness_fix"))),
        ("model_settings_fix", "Model Settings & Effort Persistence Fix", "ConversationModel · ComposerViews", bool(stability.get("model_settings_fix"))),
        ("chat_context_usage", "Context Usage Breakdown & Safe Compact", "ChatScreen · ConversationModel", bool(chat_tools.get("chat_context_usage"))),
        ("chat_questions_outline", "My Questions Outline & Row Jump", "ChatScreen · TranscriptView", bool(chat_tools.get("chat_questions_outline"))),
        ("chat_message_export", "Multi-Select Message Markdown/TXT Export", "ChatScreen · User/Voice/Assistant Bubbles", bool(chat_tools.get("chat_message_export"))),
    ])

    rows = []
    for item_id, title, target, applied in specs:
        rows.append(
            f'        HermesNextPatchItem(id: {json.dumps(item_id)}, '
            f'title: {json.dumps(title, ensure_ascii=False)}, '
            f'target: {json.dumps(target, ensure_ascii=False)}, '
            f'applied: {"true" if applied else "false"}),'
        )

    swift = (
        "import Foundation\n\n"
        "struct HermesNextPatchItem: Identifiable, Sendable {\n"
        "    let id: String\n"
        "    let title: String\n"
        "    let target: String\n"
        "    let applied: Bool\n"
        "}\n\n"
        "enum HermesNextBuildManifest {\n"
        f"    static let version = {json.dumps(version)}\n"
        f"    static let build = {json.dumps(build)}\n"
        f"    static let upstreamCommit = {json.dumps(upstream)}\n"
        "    static let items: [HermesNextPatchItem] = [\n"
        + "\n".join(rows) + "\n"
        "    ]\n"
        "    static var appliedCount: Int { items.filter(\\.applied).count }\n"
        "    static var totalCount: Int { items.count }\n"
        "    static var allApplied: Bool { appliedCount == totalCount }\n"
        "    static func isApplied(_ id: String) -> Bool {\n"
        "        items.first(where: { $0.id == id })?.applied ?? false\n"
        "    }\n"
        "}\n"
    )
    dest = root / "App/HermesNext/HermesNextBuildManifest.swift"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(swift)
    return str(dest.relative_to(root))

def apply_tool_descriptor_localization(root):
    """Localize ToolDescriptor activeTitle/doneTitle via Bundle.main so single tool steps appear in Simplified Chinese."""
    expected = (
        "    public init(activeTitle: String, doneTitle: String, symbol: String) {\n"
        "        self.activeTitle = activeTitle\n"
        "        self.doneTitle = doneTitle\n"
        "        self.symbol = symbol\n"
        "    }"
    )
    replacement = (
        "    public init(activeTitle: String, doneTitle: String, symbol: String) {\n"
        "        self.activeTitle = Bundle.main.localizedString(forKey: activeTitle, value: activeTitle, table: nil)\n"
        "        self.doneTitle = Bundle.main.localizedString(forKey: doneTitle, value: doneTitle, table: nil)\n"
        "        self.symbol = symbol\n"
        "    }"
    )
    return patch(root, "Packages/HermesKit/Sources/HermesKit/Transcript/ToolDescriptor.swift", expected, replacement, "tool descriptor localization")

def apply_chinese_voice_end_call(root):
    """Extend EndCallIntent.isEndingCall to recognize conservative Simplified Chinese hang-up and farewell phrases."""
    expected = (
        "        // A question is never a closing, however it ends.\n"
        "        guard !words.contains(\"?\"), !words.contains(\"¿\") else { return false }\n"
        "        let said = SpokenAnswers.normalized(words).split(separator: \" \").map(String.init)\n"
        "        guard !said.isEmpty, said.count <= longest else { return false }\n"
        "        let named = Set(names.flatMap { SpokenAnswers.normalized($0).split(separator: \" \").map(String.init) })\n"
        "        var kinds: Set<Kind> = []\n"
        "        var index = 0\n"
        "        while index < said.count {\n"
        "            if let (kind, length) = phrase(in: said, at: index) {\n"
        "                kinds.insert(kind)\n"
        "                index += length\n"
        "            } else if fillers.contains(said[index]) || named.contains(said[index]) {\n"
        "                index += 1\n"
        "            } else {\n"
        "                return false\n"
        "            }\n"
        "        }\n"
        "        if kinds.contains(.hangUp) || kinds.contains(.farewell) { return true }\n"
        "        return kinds.contains(.done) && (kinds.contains(.thanks) || kinds.contains(.forNow))\n"
        "    }"
    )
    replacement = (
        "        // A question is never a closing, however it ends.\n"
        "        guard !words.contains(\"?\"), !words.contains(\"¿\"), !words.contains(\"？\") else { return false }\n"
        "        let said = SpokenAnswers.normalized(words).split(separator: \" \").map(String.init)\n"
        "        guard !said.isEmpty, said.count <= longest else { return false }\n"
        "        let named = Set(names.flatMap { SpokenAnswers.normalized($0).split(separator: \" \").map(String.init) })\n"
        "        var kinds: Set<Kind> = []\n"
        "        var index = 0\n"
        "        var englishMatched = true\n"
        "        while index < said.count {\n"
        "            if let (kind, length) = phrase(in: said, at: index) {\n"
        "                kinds.insert(kind)\n"
        "                index += length\n"
        "            } else if fillers.contains(said[index]) || named.contains(said[index]) {\n"
        "                index += 1\n"
        "            } else {\n"
        "                englishMatched = false\n"
        "                break\n"
        "            }\n"
        "        }\n"
        "        if englishMatched {\n"
        "            if kinds.contains(.hangUp) || kinds.contains(.farewell) { return true }\n"
        "            if kinds.contains(.done) && (kinds.contains(.thanks) || kinds.contains(.forNow)) { return true }\n"
        "        }\n"
        "        return isChineseEndingCall(words, names: names)\n"
        "    }\n\n"
        "    private static func isChineseEndingCall(_ words: String, names: [String]) -> Bool {\n"
        "        let hasCJK = words.unicodeScalars.contains { scalar in\n"
        "            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)\n"
        "        }\n"
        "        guard hasCJK else { return false }\n"
        "        let compact = SpokenAnswers.normalized(words).replacingOccurrences(of: \" \", with: \"\")\n"
        "        guard !compact.isEmpty, compact.count <= 16 else { return false }\n"
        "        let compactNames = names\n"
        "            .map { SpokenAnswers.normalized($0).replacingOccurrences(of: \" \", with: \"\") }\n"
        "            .filter { !$0.isEmpty }\n"
        "            .sorted { $0.count > $1.count }\n"
        "        var kinds: Set<Kind> = []\n"
        "        var cursor = compact.startIndex\n"
        "        while cursor < compact.endIndex {\n"
        "            let rest = compact[cursor...]\n"
        "            if let (token, kind) = zhPhrases.first(where: { rest.hasPrefix($0.0) }) {\n"
        "                kinds.insert(kind)\n"
        "                cursor = compact.index(cursor, offsetBy: token.count)\n"
        "            } else if let filler = zhFillers.first(where: { rest.hasPrefix($0) }) {\n"
        "                cursor = compact.index(cursor, offsetBy: filler.count)\n"
        "            } else if let name = compactNames.first(where: { rest.hasPrefix($0) }) {\n"
        "                cursor = compact.index(cursor, offsetBy: name.count)\n"
        "            } else {\n"
        "                return false\n"
        "            }\n"
        "        }\n"
        "        if kinds.contains(.hangUp) || kinds.contains(.farewell) { return true }\n"
        "        return kinds.contains(.done) && (kinds.contains(.thanks) || kinds.contains(.forNow))\n"
        "    }\n\n"
        "    private static let zhPhrases: [(String, Kind)] = {\n"
        "        let hangUp = [\n"
        "            \"挂断通话\", \"挂断电话\", \"结束通话\", \"结束语音\", \"挂掉电话\", \"挂掉通话\", \"挂电话\", \"挂断\", \"挂掉\",\n"
        "        ]\n"
        "        let farewell = [\n"
        "            \"先这样拜拜\", \"先这样再见\", \"一会儿见\", \"明天见\", \"回头见\", \"下次见\", \"再见\", \"拜拜\", \"晚安\",\n"
        "        ]\n"
        "        let done = [\n"
        "            \"今天就到这里\", \"今天就到这\", \"没有其他事\", \"没有别的事\", \"先到这里\", \"先到这\", \"先这样\", \"没别的了\", \"就这么多\", \"就这些\", \"没事了\",\n"
        "        ]\n"
        "        let thanks = [\"非常感谢\", \"谢谢你\", \"多谢\", \"谢谢\", \"感谢\"]\n"
        "        let forNow = [\"今天就\", \"今天\"]\n"
        "        let all = hangUp.map { ($0, Kind.hangUp) } + farewell.map { ($0, Kind.farewell) } + done.map { ($0, Kind.done) }\n"
        "            + thanks.map { ($0, Kind.thanks) } + forNow.map { ($0, Kind.forNow) }\n"
        "        return all.sorted { $0.0.count > $1.0.count }\n"
        "    }()\n\n"
        "    private static let zhFillers: [String] = [\n"
        "        \"hermes\", \"那就这样\", \"麻烦\", \"帮我\", \"一下\", \"现在\", \"咱们\", \"我们\", \"好的\", \"好吧\", \"好了\", \"行吧\", \"可以\", \"那就\",\n"
        "        \"好\", \"嗯\", \"行\", \"那\", \"吧\", \"啦\", \"呀\", \"啊\", \"哦\", \"哈\", \"了\", \"的\", \"请\", \"你\",\n"
        "    ]"
    )
    return patch(root, "Packages/HermesKit/Sources/HermesKit/Voice/EndCallIntent.swift", expected, replacement, "chinese voice end-call")

def apply(root):
    catalog = apply_catalog(root)
    hermespush_catalog = apply_hermespush_catalog(root)
    widgets_catalog = apply_widgets_catalog(root)
    notification_content_catalog = apply_notification_content_catalog(root)
    infoplist_catalog = apply_infoplist_catalog(root)
    plist_path = root / "App/Resources/Info.plist"
    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    plist["UIPrefersShowingLanguageSettings"] = True
    with plist_path.open("wb") as f:
        plistlib.dump(plist, f, sort_keys=False)
    result = {
        "catalog": catalog,
        "hermespush_catalog": hermespush_catalog,
        "widgets_catalog": widgets_catalog,
        "notification_content_catalog": notification_content_catalog,
        "infoplist_catalog": infoplist_catalog,
        "native_language_settings": True,
        "theme": apply_theme(root),
        "language_entry": apply_language_entry(root),
        "keyboard_send": apply_keyboard_send(root),
        "chat_list_style": apply_chat_list_style(root),
        "gateway_order": apply_gateway_order(root),
        "usage_millions": apply_usage_millions(root),
        "bot_reconnect_refresh": apply_bot_reconnect_refresh(root),
        "url_scheme": apply_url_scheme(root),
        "local_live_activity": apply_local_live_activity(root),
        "tool_descriptor_localization": apply_tool_descriptor_localization(root),
        "chinese_voice_end_call": apply_chinese_voice_end_call(root),
        "about_customizations": apply_about_customizations(root),
    }
    if result["about_customizations"]:
        result["build_manifest"] = write_build_manifest(root, result)
    return result

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()
    result = apply(ROOT)
    print(json.dumps(result, indent=2))
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + "\n")

if __name__ == "__main__":
    main()
