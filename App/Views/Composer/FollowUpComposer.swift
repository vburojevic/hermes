import HermesKit
import SwiftUI
import UniformTypeIdentifiers

// The composer while Hermes works (docs/follow-ups.md, `blocks/follow-ups.elyx`): the mode chip
// and its menu, the queue tray, and the strip shown while a queued message is edited.

// MARK: - Mode chip and menu

/// Which kind of message Send makes while a turn runs (`modeChip`). It replaces Think, and opens
/// `modeMenu`; the keyboard steps aside while the menu is open.
struct FollowUpModeChip: View {
    @Bindable var conversation: ConversationModel
    var focused: Binding<Bool>

    @Environment(\.composerChipSizing) private var composerSizing
    @State private var refocus = false
    /// Picks from the menu, for the tick (not the reset after each send).
    @State private var picks = 0

    private var mode: FollowUpMode { conversation.followUpMode }
    /// With nothing running, a queued message being edited can only go back in the queue, and
    /// behind a turn that can't take a note what's typed can only wait in it.
    private var modes: [FollowUpMode] {
        conversation.isWorking && !conversation.canQueue ? conversation.availableFollowUpModes : [.sendNext]
    }
    private var isLocked: Bool { modes.count < 2 }

    private var pillHeight: CGFloat {
        max(36, composerSizing?.chipMinHeight ?? 36)
    }

    private var verticalHitMargin: CGFloat {
        max(ComposerSizing.minimumHitTarget - pillHeight, 0) / 2
    }

    var body: some View {
        Button {
            refocus = focused.wrappedValue
            focused.wrappedValue = false
            conversation.showsFollowUpMenu = true
        } label: {
            HStack(spacing: composerSizing?.isAccessibilitySize == true ? 6 : 5) {
                Image(systemName: mode.symbol)
                    .font(.system(size: composerSizing?.chipGlyph(13) ?? 13, weight: .semibold))
                    .foregroundStyle(Theme.inkForeground)
                Text(mode.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkForeground)
                    .lineLimit(1)
                if !isLocked {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: composerSizing?.chipChevronSize ?? 10, weight: .semibold))
                        .foregroundStyle(Theme.inkForegroundSecondary)
                }
            }
            .padding(.leading, composerSizing?.isAccessibilitySize == true ? 14 : 11)
            .padding(.trailing, composerSizing?.isAccessibilitySize == true ? 14 : 10)
            .frame(height: pillHeight)
            .background(Capsule().fill(Theme.ink))
            .padding(.vertical, verticalHitMargin)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .padding(.vertical, -verticalHitMargin)
        .allowsHitTesting(!isLocked)
        .accessibilityIdentifier("composer.busyIntentAnchor")
        .accessibilityLabel("Send mode")
        .accessibilityValue(mode.title)
        .accessibilityShowsLargeContentViewer {
            Label(mode.title, systemImage: mode.symbol)
        }
        .help("Send mode")
        .popover(isPresented: $conversation.showsFollowUpMenu, arrowEdge: .bottom) {
            FollowUpModeMenu(modes: modes, selected: mode) { picked in
                if conversation.editingQueued != nil {
                    conversation.followUpPick = picked == .sendNext ? nil : picked
                } else {
                    conversation.followUpPick = picked == FollowUpMode.preferredDefault ? nil : picked
                }
                conversation.showsFollowUpMenu = false
                picks += 1
            }
            .presentationCompactAdaptation(.popover)
        }
        .onChange(of: conversation.showsFollowUpMenu) { _, open in
            if !open, refocus { focused.wrappedValue = true }
        }
        .sensoryFeedback(.selection, trigger: picks)
    }
}

/// The modes, what each does, and where the default is set (`modeMenu`).
struct FollowUpModeMenu: View {
    let modes: [FollowUpMode]
    let selected: FollowUpMode
    let onPick: (FollowUpMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(modes) { mode in
                option(mode)
                if mode == .sendNext, modes.contains(.askAside) || modes.contains(.background) {
                    Rectangle()
                        .fill(Theme.separator)
                        .frame(height: 1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                }
            }
            Text("Default for every chat: \(FollowUpMode.preferredDefault.title). Change it in Settings → Chat.")
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(EdgeInsets(top: 6, leading: 46, bottom: 6, trailing: 16))
        }
        .padding(.vertical, 6)
        .frame(width: 330)
    }

    private func option(_ mode: FollowUpMode) -> some View {
        Button {
            onPick(mode)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.menuTitle)
                        .font(.body)
                        .foregroundStyle(Theme.primaryText)
                    Text(mode.detail)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 15)
                    .opacity(mode == selected ? 1 : 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.menuTitle), \(mode.detail)")
        .accessibilityAddTraits(mode == selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A menu row that highlights while pressed (and on hover on the Mac).
private struct MenuRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || hovering ? Theme.rowHover : .clear)
            .onHover { hovering = $0 }
    }
}

// MARK: - Queue chip

/// The queue on a turned phone with its keyboard up, where a row above the field would push the
/// buttons under it behind the keyboard: how many wait, beside the send mode (§4d). It ends typing,
/// which brings the tray back; Undo works from here, because it only lasts a few seconds.
struct QueueChip: View {
    let conversation: ConversationModel
    var focused: Binding<Bool>

    private var count: Int { conversation.gatewayQueued.count + conversation.queue.count }
    private var title: String { String(localized: "Up next · \(count)") }

    /// Why a message waits for the person: Hermes never got it, or may have.
    static func tag(for item: QueuedFollowUp) -> String {
        item.note == .mayHaveArrived ? String(localized: "Maybe sent") : String(localized: "Not sent")
    }

    private var tag: String? {
        if let kept = conversation.queue.first(where: \.isHeld) { return Self.tag(for: kept) }
        return conversation.upNextWait == .paused ? String(localized: "Paused") : nil
    }

    var body: some View {
        if let removal = conversation.removedQueued {
            chip(symbol: "arrow.uturn.backward", title: String(localized: "Undo"), tag: nil) {
                conversation.undoRemoveQueued()
            }
            .accessibilityHint("Puts message \(conversation.removedNumber(removal)) back")
        } else if count > 0 {
            chip(symbol: "clock", title: title, tag: tag) { focused.wrappedValue = false }
                .accessibilityLabel(spoken)
                .accessibilityHint("Shows the messages")
        }
    }

    private var spoken: String {
        let messages = String(AttributedString(localized: "^[\(count) message](inflect: true)").characters)
        return "\(String(localized: "Up next")), \(messages)" + (tag.map { ", " + $0.lowercased() } ?? "")
    }

    private func chip(symbol: String, title: String, tag: String?, action: @escaping () -> Void) -> some View {
        ComposerRowChip(action: action) {
            ComposerRowChipGlyph(symbol: symbol)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
            if let tag {
                Text(tag)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityIdentifier("composer.queueChip")
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: symbol)
        }
    }
}

/// A row above the field as a chip among the buttons, where a turned phone with its keyboard up has
/// no height for the row (`docs/composer.md` §1).
struct ComposerRowChip<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content

    @Environment(\.composerChipSizing) private var composerSizing

    private var sizing: ComposerSizing { composerSizing ?? .large }

    var body: some View {
        let hitMargin = max(ComposerSizing.minimumHitTarget - sizing.chipMinHeight, 0) / 2
        Button(action: action) {
            HStack(spacing: 6) { content }
                .lineLimit(1)
                .padding(.leading, 9)
                .padding(.trailing, 11)
                .frame(minHeight: sizing.chipMinHeight)
                .overlay(Capsule().strokeBorder(Theme.hairline))
                .padding(.vertical, hitMargin)
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .padding(.vertical, -hitMargin)
    }
}

struct ComposerRowChipGlyph: View {
    let symbol: String

    @Environment(\.composerChipSizing) private var composerSizing

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: (composerSizing ?? .large).chipGlyph(12), weight: .semibold))
            .foregroundStyle(Theme.secondaryText)
            .accessibilityHidden(true)
    }
}

/// The pictures, files, skills and quotes that go with the message, counted in one chip. Tapping it
/// ends typing, which brings their rows back.
struct ComposerCargoChip: View {
    let cargo: ComposerCargo
    var focused: Binding<Bool>

    var body: some View {
        ComposerRowChip(action: { focused.wrappedValue = false }) {
            ForEach(cargo.parts) { part in
                HStack(spacing: 4) {
                    ComposerRowChipGlyph(symbol: part.kind.symbol)
                    Text(part.count, format: .number)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { focused.wrappedValue = false }
        .accessibilityLabel(spoken)
        .accessibilityHint("Shows them above the message")
        .accessibilityIdentifier("composer.cargoChip")
        .accessibilityShowsLargeContentViewer {
            Label(spoken, systemImage: cargo.parts.first?.kind.symbol ?? "paperclip")
        }
    }

    private var spoken: String {
        cargo.parts.map(Self.spoken).formatted(.list(type: .and, width: .narrow))
    }

    private static func spoken(_ part: ComposerCargo.Part) -> String {
        let count = part.count
        let words = switch part.kind {
        case .pictures: AttributedString(localized: "^[\(count) picture](inflect: true)")
        case .files: AttributedString(localized: "^[\(count) file](inflect: true)")
        case .skills: AttributedString(localized: "^[\(count) skill](inflect: true)")
        case .quotes: AttributedString(localized: "^[\(count) quote](inflect: true)")
        }
        return String(words.characters)
    }
}

/// What Send does with the text, or what the composer just said, in as many words as fit. VoiceOver
/// reads all of it, and tapping it ends typing, which brings the row and its ✕ back.
struct ComposerStripChip: View {
    let symbol: String
    let text: String
    let spoken: String
    var focused: Binding<Bool>

    var body: some View {
        ComposerRowChip(action: { focused.wrappedValue = false }) {
            ComposerRowChipGlyph(symbol: symbol)
            Text(ComposerStripText.short(text))
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
        }
        .accessibilityLabel(spoken)
        .accessibilityHint("Shows it above the message")
        .accessibilityIdentifier("composer.stripChip")
        .accessibilityShowsLargeContentViewer {
            Label(text, systemImage: symbol)
        }
    }
}

// MARK: - Queue tray

/// Messages waiting for the reply to finish (`queueTray`), in send order. Each row the app can
/// change has Edit and Remove on it (§4b); drag to reorder, tap to edit, long-press (right-click)
/// for more. What the gateway holds itself is listed first, read-only. Stop pauses it (§4c).
/// Where the bar is short of height (a phone with the keyboard up) it is one row, which opens the
/// rest (§4d).
struct QueueTray: View {
    let conversation: ConversationModel

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.bottomBarLevel) private var level
    @State private var showsAll = false
    /// Opened from its one row, until there's room for all of it or a message is being edited.
    @State private var isOpen = false
    /// The row the keyboard is on (Mac): Tab and the arrow keys move it.
    @FocusState private var focusedRow: QueuedFollowUp.ID?

    private static let visibleCount = 3
    /// The most the rows take at the accessibility sizes before they scroll: one whole row,
    /// so the field and the chat above stay on screen.
    private static let accessibilityRowsHeight: CGFloat = 200

    /// At the accessibility sizes on iPhone and iPad the rows scroll inside a capped height and
    /// the header's buttons move to a line of their own, as a row's do.
    private var usesAccessibilityLayout: Bool {
        #if os(macOS)
        false
        #else
        dynamicTypeSize.isAccessibilitySize
        #endif
    }

    private var held: [String] { conversation.gatewayQueued }
    private var items: [QueuedFollowUp] { conversation.queue }
    private var removal: UpNextRemoval<QueuedFollowUp>? { conversation.removedQueued }
    private var isEditing: Bool { conversation.editingQueued != nil }
    private var isPaused: Bool { conversation.upNextWait == .paused }

    /// The app's rows in order, with the place of a message just removed while it offers Undo.
    private var entries: [Entry] {
        var entries = items.enumerated().map { Entry.item($1, index: $0) }
        if let removal { entries.insert(.removed(removal), at: min(removal.index, entries.count)) }
        return entries
    }

    /// Rows shown: the gateway's first, then the app's, up to three unless opened.
    private var shownEntries: [Entry] {
        let room = showsAll ? Int.max : max(0, Self.visibleCount - held.count)
        return Array(entries.prefix(room))
    }

    private var hiddenCount: Int {
        showsAll ? 0 : max(0, held.count + entries.count - Self.visibleCount)
    }

    /// What the queue waits for (`UpNextWait`): never "when this reply is done" with no reply
    /// running, or above messages that only go with a Send.
    private var subtitle: String? {
        switch conversation.upNextWait {
        case .editing:
            return nil
        case .paused:
            return String(localized: "paused after Stop")
        case .chat:
            // Another Hermes process holds the chat (a Bot answering another Bot, a routine).
            switch conversation.chatHolder {
            case .gatewayTurn?: return String(localized: "sends when that turn ends")
            case .chatLimit?: return String(localized: "sends when a chat finishes")
            default: break
            }
            return conversation.isBotChat ? String(localized: "sends when \(conversation.askerName) is free") : String(localized: "sends when this chat is free")
        case .gatewayTurn:
            return String(localized: "sends when the gateway's turn ends")
        case .reply:
            return String(localized: "sends when this reply is done")
        case .gatewayAway:
            return String(localized: "sends when \(conversation.gatewayName) is back")
        case .yourSend:
            return String(localized: "waits for you to send")
        case .sendSendsFirst:
            return String(localized: "Send sends the first")
        }
    }

    /// What holds the chat while the first message waits for it, in words: Hermes's own work
    /// lets it go by itself; a terminal or another window gets Hermes's sentence.
    private var holdNote: String? {
        guard conversation.waitsForChat, !isEditing, let holder = conversation.chatHolder else { return nil }
        let name = conversation.askerName
        switch holder {
        case .answeringBot(let sender):
            return String(localized: "\(name) is answering \(sender).")
        case .routine(let routine):
            return String(localized: "\(name) is following up on its routine \(routine).")
        case .working:
            return conversation.isBotChat ? String(localized: "\(name) is busy in another Hermes process.")
                : String(localized: "Hermes is busy with this chat in another process.")
        case .elsewhere(let sentence):
            return sentence
        case .gatewayTurn:
            return String(localized: "The gateway is running a turn in this chat.")
        case .chatLimit(let active?, let limit?):
            return String(localized: "Hermes is running as many chats at once as it's set to allow (\(active) of \(limit)).")
        case .chatLimit:
            return String(localized: "Hermes is running as many chats at once as it's set to allow.")
        }
    }

    private var isShort: Bool { level != .full }

    var body: some View {
        Group {
            if isShort, !isOpen {
                summary
                    .padding(.top, 2)
            } else {
                tray
                    .padding(.top, 10)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Up next")
        .onChange(of: isShort) { _, short in if !short { isOpen = false } }
        .onChange(of: isEditing) { _, editing in if editing { isOpen = false } }
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let holdNote {
                Text(holdNote)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }
            if isShort {
                OpenQueueRoom {
                    ScrollView {
                        rows
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else if usesAccessibilityLayout {
                ScrollView {
                    rows
                }
                .frame(maxHeight: Self.accessibilityRowsHeight)
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                rows
            }
        }
    }

    // MARK: One row

    #if os(macOS)
    private static let summaryHeight: CGFloat = 32
    #else
    private static let summaryHeight: CGFloat = 44
    #endif

    /// The message the row shows: one that needs the person (not sent, or maybe sent), else the
    /// first to go.
    private var summarized: (text: String, tag: String?)? {
        if let kept = items.first(where: \.isHeld) {
            return (LastLine.flatten(kept.line), QueueChip.tag(for: kept))
        }
        return (held.first ?? items.first?.line).map { (LastLine.flatten($0), nil) }
    }

    /// The tray in one row: how many wait, the first of them, and Undo or Resume while there is
    /// one to offer. The rest of the row opens the tray.
    private var summary: some View {
        HStack(spacing: 4) {
            if let summarized {
                Button {
                    isOpen = true
                } label: {
                    summaryLabel(summarized.text, tag: summarized.tag)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(spokenSummary(summarized.text, tag: summarized.tag))
                .accessibilityHint("Shows the messages")
            } else if let removal {
                Text("Message \(conversation.removedNumber(removal)) removed")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let removal {
                summaryButton("Undo") { conversation.undoRemoveQueued() }
                    .accessibilityHint("Puts message \(conversation.removedNumber(removal)) back")
            } else if showsResume {
                summaryButton("Resume") { conversation.resumeQueue() }
                    .accessibilityHint("Sends the first message")
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: Self.summaryHeight)
    }

    private func summaryLabel(_ text: String, tag: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Text("Up next · \(held.count + items.count)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize()
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let tag {
                Text(tag)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize()
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
        }
        .lineLimit(1)
        .frame(minHeight: Self.summaryHeight)
        .contentShape(Rectangle())
    }

    private func summaryButton(_ word: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(word)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minHeight: Self.summaryHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "Up next, 2 messages. Then check the NAS too, not sent". What the queue waits for is left
    /// out beside a message that waits for the person instead.
    private func spokenSummary(_ text: String, tag: String?) -> String {
        let count = String(AttributedString(localized: "^[\(held.count + items.count) message](inflect: true)").characters)
        let start = tag == nil ? spokenHeader : String(localized: "Up next")
        return "\(start), \(count). \(text)" + (tag.map { ", " + $0.lowercased() } ?? "")
    }

    /// The gateway's rows, the app's and "+n more".
    private var rows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(held.prefix(showsAll ? held.count : Self.visibleCount).enumerated()), id: \.offset) { index, text in
                HeldRow(order: index + 1, text: text, gateway: conversation.gatewayName)
            }
            ForEach(shownEntries) { entry in
                switch entry {
                case .item(let item, let index):
                    QueueRow(
                        order: UpNext.number(at: index, gatewayHeld: held.count, removedAt: removal?.index),
                        item: item,
                        isFirst: index == 0,
                        isLast: index == items.count - 1,
                        conversation: conversation,
                        focusedRow: $focusedRow,
                        moveFocus: { moveFocus(from: item.id, by: $0) }
                    )
                    .transition(ComposerView.rowAppears)
                case .removed(let removal):
                    RemovedRow(order: conversation.removedNumber(removal)) {
                        conversation.undoRemoveQueued()
                    }
                    .transition(ComposerView.rowAppears)
                }
            }
            if hiddenCount > 0 {
                Button {
                    showsAll = true
                } label: {
                    Text("+\(hiddenCount) more")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The title and its buttons on one line; at the accessibility sizes the title takes the
    /// width, whole, and Resume and Clear sit on a line below it, so neither is cut or broken.
    private var header: some View {
        Group {
            if usesAccessibilityLayout {
                VStack(alignment: .leading, spacing: 2) {
                    title
                    if hasHeaderButtons {
                        HStack(spacing: 20) {
                            Spacer(minLength: 0)
                            headerButtons
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    title
                    headerButtons
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private var title: some View {
        HStack(alignment: usesAccessibilityLayout ? .firstTextBaseline : .center, spacing: 6) {
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Group {
                if let subtitle {
                    Text("Up next · \(subtitle)")
                } else {
                    Text("Up next")
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.secondaryText)
            .lineLimit(usesAccessibilityLayout ? nil : 1)
            .fixedSize(horizontal: false, vertical: usesAccessibilityLayout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenHeader)
        .accessibilityAddTraits(.isHeader)
    }

    private var showsResume: Bool { isPaused && !items.isEmpty }
    private var showsClear: Bool { !items.isEmpty && !isEditing }
    private var hasHeaderButtons: Bool { showsResume || showsClear || isShort }

    /// Each keeps its word whole on one line.
    @ViewBuilder private var headerButtons: some View {
        if showsResume {
            Button {
                conversation.resumeQueue()
            } label: {
                headerButtonLabel("Resume")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .buttonStyle(.plain)
            .accessibilityHint("Sends the first message")
        }
        if showsClear {
            Button {
                conversation.clearQueue()
            } label: {
                headerButtonLabel("Clear")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Theme.secondaryText)
            .buttonStyle(.plain)
            .accessibilityLabel("Clear the queue")
        }
        if isShort {
            Button {
                isOpen = false
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 44, height: Self.summaryHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -10)
            .padding(.trailing, -14)
            .accessibilityLabel("Show less")
        }
    }

    private func headerButtonLabel(_ word: LocalizedStringKey) -> some View {
        Text(word)
            .lineLimit(1)
            .fixedSize()
            .frame(minHeight: usesAccessibilityLayout ? 44 : nil)
            .contentShape(Rectangle())
    }

    /// The header as VoiceOver reads it: its own sentence, never the shown line split at "·".
    private var spokenHeader: String {
        switch conversation.upNextWait {
        case .paused: String(localized: "Up next, paused after Stop")
        default: subtitle.map { String(localized: "Up next, \($0)") } ?? String(localized: "Up next")
        }
    }

    /// Up and Down move the keyboard between the rows (Mac).
    private func moveFocus(from id: QueuedFollowUp.ID, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }), items.indices.contains(index + offset) else { return }
        focusedRow = items[index + offset].id
    }

    private enum Entry: Identifiable {
        case item(QueuedFollowUp, index: Int)
        case removed(UpNextRemoval<QueuedFollowUp>)

        var id: String {
            switch self {
            case .item(let item, _): item.id.uuidString
            case .removed(let removal): "removed-" + removal.item.id.uuidString
            }
        }
    }
}

/// The opened tray's rows in a short bar: as tall as they are up to `ChatBarRoom.openQueueHeight`,
/// and scrolling past it.
private nonisolated struct OpenQueueRoom: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let rows = subviews.first else { return .zero }
        let ideal = rows.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: ChatBarRoom.openQueueHeight(ideal: ideal.height, offered: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// One queued message (`queueItem`, `queueItemTouch`, `queueItemMac`): its place, up to four
/// lines, a paperclip with attachments, Edit and Remove, a handle. Edit and Remove are always
/// shown on iPhone and iPad, and on hover or keyboard focus on Mac, where their space is kept so
/// the text never moves. The row being edited says Editing instead (`queueItemEditing`); a row
/// paused after Stop offers Remove only (§4c).
private struct QueueRow: View {
    let order: Int
    let item: QueuedFollowUp
    let isFirst: Bool
    let isLast: Bool
    let conversation: ConversationModel
    var focusedRow: FocusState<QueuedFollowUp.ID?>.Binding
    let moveFocus: (Int) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTargeted = false
    @State private var isHovering = false

    private var actions: UpNextRowActions { conversation.rowActions(for: item) }
    private var isEditing: Bool { conversation.isBeingEdited(item) }
    private var isPaused: Bool { conversation.queuePaused && !isEditing }
    private var isFocused: Bool { focusedRow.wrappedValue == item.id }

    #if os(macOS)
    private static let isMac = true
    private static let buttonSide: CGFloat = 24
    private static let glyphSize: CGFloat = 13
    #else
    private static let isMac = false
    private static let buttonSide: CGFloat = 44
    private static let glyphSize: CGFloat = 17
    #endif

    /// Mac shows Edit and Remove on hover or keyboard focus; touch always does.
    private var showsButtons: Bool { !Self.isMac || isHovering || isFocused }
    /// At the accessibility sizes the message takes the row's width and the controls move to a
    /// line of their own below it, still 44 pt targets. Mac keeps one line.
    private var stacksControls: Bool { !Self.isMac && dynamicTypeSize.isAccessibilitySize }

    private var note: String? { item.note?.line(gateway: conversation.gatewayName) }
    private var heldLabel: String {
        QueueChip.tag(for: item)
    }

    /// The quotes it goes with, in the order they were picked.
    private var quotes: [QuotedReply.Passage] { conversation.openQuoted(item.text).draft.passages }

    /// "Quote from Hermes: Two options…, and 1 more. " A passage that already ends a
    /// sentence gets no second period.
    private var spokenQuotes: String {
        let quotes = quotes
        guard let first = quotes.first else { return "" }
        let more = quotes.count > 1 ? String(localized: ", and \(quotes.count - 1) more") : ""
        let spoken = String(localized: "Quote from \(first.author): \(LastLine.flatten(first.quote))\(more)")
        return spoken.last.map { ".!?…".contains($0) } == true ? spoken + " " : spoken + ". "
    }

    /// "1. Then check the NAS too", what it carries and its state, then why it's here (§5).
    private var spokenRow: String {
        var parts = ["\(order). \(spokenQuotes)\(item.line)"]
        let attached = item.images.count + item.files.count
        if attached > 0 { parts.append(String(AttributedString(localized: "^[\(attached) file](inflect: true)").characters)) }
        if item.isHeld { parts.append(heldLabel.lowercased()) }
        if isEditing { parts.append(String(localized: "editing")) } else if isPaused { parts.append(String(localized: "paused")) }
        return parts.joined(separator: ", ") + (note.map { ". " + $0 } ?? "")
    }

    var body: some View {
        Group {
            if stacksControls {
                VStack(alignment: .leading, spacing: 4) {
                    message
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        controls
                    }
                }
            } else {
                HStack(spacing: 10) {
                    message
                    controls
                }
            }
        }
        .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: Self.isMac ? 10 : 4))
        .frame(minHeight: 44)
        .background(isHovering && Self.isMac && !isEditing ? Theme.surfaceRaised : Theme.surface,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if isEditing {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.ink, lineWidth: 1.5)
            }
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Palette.focusRing, lineWidth: 3)
                    .padding(-3)
            }
        }
        .overlay(alignment: .top) {
            // Where a dragged message lands.
            if isTargeted {
                Capsule().fill(Theme.primaryText.opacity(0.5)).frame(height: 2).offset(y: -4)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { isHovering = $0 }
        .onTapGesture { conversation.editQueued(item) }
        .contextMenu { menu }
        .modifier(Reorder(item: item, enabled: actions.reorder, conversation: conversation, isTargeted: $isTargeted))
        #if os(macOS)
        .focusable(actions.edit || actions.remove)
        .focused(focusedRow, equals: item.id)
        .focusEffectDisabled()
        .onKeyPress(.return) {
            guard actions.edit else { return .ignored }
            conversation.editQueued(item)
            return .handled
        }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            guard actions.remove else { return .ignored }
            conversation.removeQueued(item)
            return .handled
        }
        .onKeyPress(.upArrow) { moveFocus(-1); return .handled }
        .onKeyPress(.downArrow) { moveFocus(1); return .handled }
        #endif
    }

    /// The number, the quotes, the message and why it's here: one element for VoiceOver, with
    /// the row's actions.
    private var message: some View {
        let quotes = quotes
        return HStack(spacing: 10) {
            OrderBadge(order: order, style: isEditing ? .editing : isHovering && Self.isMac ? .hovered : .resting)
            VStack(alignment: .leading, spacing: 2) {
                if let first = quotes.first {
                    // Its quotes, the first one's author and words and how many more
                    // (`queueItemQuoted`).
                    HStack(spacing: 5) {
                        Capsule()
                            .fill(Theme.ink)
                            .frame(width: 2, height: 12)
                        Text(verbatim: "\(first.author): \(LastLine.flatten(first.quote))")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                        if quotes.count > 1 {
                            Text(verbatim: "+\(quotes.count - 1)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.tertiaryText)
                                .fixedSize()
                        }
                    }
                }
                Text(item.line)
                    .font(.subheadline)
                    // Dimmed while it's in the field, or paused after Stop.
                    .foregroundStyle(isEditing || isPaused ? Theme.secondaryText : Theme.primaryText)
                    // Two lines at the accessibility sizes; Edit shows the whole message.
                    .lineLimit(stacksControls ? 2 : 4)
                    .fixedSize(horizontal: false, vertical: true)
                // Why it's here when it wasn't sent here (`queueItemSendsNext`, `queueItemCleared`,
                // `queueItemMaybeSent`).
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.isHeld {
                // Not sent (Stop cleared it, Hermes refused it) or maybe sent (kept from before a
                // relaunch): it goes only with a Send.
                stateLabel(heldLabel, symbol: "clock")
            } else if isPaused, Self.isMac {
                // iPhone and iPad leave it to the header; Mac rows keep it (§4c).
                stateLabel(String(localized: "Paused"), symbol: "pause")
            }
            if item.hasAttachments {
                Image(systemName: "paperclip")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenRow)
        .accessibilityHint(actions.edit ? String(localized: "Edits the message.") : "")
        .accessibilityAddTraits(actions.edit ? .isButton : [])
        .accessibilityAction(.default) { conversation.editQueued(item) }
        .accessibilityActions {
            if actions.edit {
                Button("Edit") { conversation.editQueued(item) }
            }
            if actions.remove {
                Button("Remove") { conversation.removeQueued(item) }
            }
            if actions.reorder, !isFirst {
                Button("Move up") { conversation.moveQueued(item, by: -1) }
            }
            if actions.reorder, !isLast {
                Button("Move down") { conversation.moveQueued(item, by: 1) }
            }
            if actions.sendNow, conversation.isWorking {
                Button("Steer Now") { conversation.steerNow(item) }
            }
        }
    }

    private func stateLabel(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.caption)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize()
    }

    /// Edit, Remove and the handle; "Editing" in their place while the message is in the field.
    @ViewBuilder
    private var controls: some View {
        if isEditing {
            Label("Editing", systemImage: "pencil")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize()
                .padding(.horizontal, 6)
                .frame(minHeight: Self.buttonSide)
                .accessibilityHidden(true)
        } else {
            HStack(spacing: 0) {
                if actions.edit {
                    rowButton("Edit", symbol: "pencil", spoken: String(localized: "Edit message \(order)")) {
                        conversation.editQueued(item)
                    }
                }
                if actions.remove {
                    rowButton("Remove", symbol: "trash", spoken: String(localized: "Remove message \(order)")) {
                        conversation.removeQueued(item)
                    }
                }
            }
            // Mac keeps their space while they're hidden, so the text never moves.
            .opacity(showsButtons ? 1 : 0)
            .allowsHitTesting(showsButtons)
            if actions.reorder {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.placeholderText)
                    .frame(width: Self.isMac ? 16 : 28, height: Self.buttonSide)
                    .accessibilityHidden(true)
            }
        }
    }

    private func rowButton(_ title: LocalizedStringKey, symbol: String, spoken: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Self.glyphSize, weight: .regular))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: Self.buttonSide, height: Self.buttonSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(title))
        .accessibilityLabel(spoken)
    }

    /// `queueItemMenu`: Remove only while paused, nothing while the message is in the field.
    @ViewBuilder
    private var menu: some View {
        if actions.edit {
            Button("Edit", systemImage: "pencil") { conversation.editQueued(item) }
        }
        if actions.sendNow {
            if conversation.isWorking {
                Button("Steer Now", systemImage: "arrow.turn.up.right") { conversation.steerNow(item) }
            } else {
                Button("Send Now", systemImage: "arrow.up") { conversation.sendQueued(item) }
            }
        }
        if actions.reorder, !isFirst {
            Button("Move to Top", systemImage: "arrow.up.to.line") { withAnimation(reduceMotion ? nil : Theme.spring) { conversation.moveQueuedToTop(item) } }
        }
        if actions.remove {
            if actions.edit { Divider() }
            Button("Remove", systemImage: "trash", role: .destructive) { conversation.removeQueued(item) }
        }
    }
}

/// Drag to reorder, where the row can move.
private struct Reorder: ViewModifier {
    let item: QueuedFollowUp
    let enabled: Bool
    let conversation: ConversationModel
    @Binding var isTargeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if enabled {
            content
                .draggable(item.id.uuidString) {
                    Text(item.line)
                        .font(.subheadline)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .dropDestination(for: String.self) { ids, _ in
                    guard let id = ids.first.flatMap(UUID.init(uuidString:)),
                          let from = conversation.queue.firstIndex(where: { $0.id == id }),
                          let to = conversation.queue.firstIndex(where: { $0.id == item.id }), from != to
                    else { return false }
                    withAnimation(reduceMotion ? nil : Theme.spring) {
                        conversation.moveQueued(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
                    }
                    return true
                } isTargeted: { isTargeted = $0 }
        } else {
            content
        }
    }
}

/// The place of a message just removed (`queueItemRemoved`, `queueItemMacRemoved`): "Message 2
/// removed" and Undo, until the window ends or the queue changes; then it folds away.
private struct RemovedRow: View {
    let order: Int
    let onUndo: () -> Void

    @AccessibilityFocusState private var undoFocused: Bool

    #if os(macOS)
    private static let undoHeight: CGFloat = 24
    #else
    private static let undoHeight: CGFloat = 44
    #endif

    var body: some View {
        HStack(spacing: 10) {
            Text("Message \(order) removed")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onUndo) {
                Text("Undo")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .frame(minHeight: Self.undoHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .keyboardShortcut("z", modifiers: .command)
            #endif
            .accessibilityHint("Puts message \(order) back")
            .accessibilityFocused($undoFocused)
        }
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 6))
        .frame(minHeight: 44)
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.separator, lineWidth: 1)
        }
        .onAppear {
            AccessibilityNotification.Announcement(String(localized: "Message \(order) removed")).post()
            undoFocused = true
        }
    }
}

/// A message the gateway holds for the next turn itself: read-only, marked with where it is.
private struct HeldRow: View {
    let order: Int
    let text: String
    let gateway: String

    var body: some View {
        HStack(spacing: 10) {
            OrderBadge(order: order)
            Text(text.split(whereSeparator: \.isNewline).joined(separator: " "))
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("on \(gateway)")
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
                .lineLimit(1)
        }
        .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 10))
        .frame(minHeight: 40)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Waiting on \(gateway); it can't be changed here")
    }
}

private struct OrderBadge: View {
    /// Resting on the row, on a hovered row (Mac), whose fill is raised, or on the row being
    /// edited, in ink.
    enum Style { case resting, hovered, editing }

    let order: Int
    var style: Style = .resting

    var body: some View {
        Text("\(order)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(style == .editing ? Theme.inkForeground : Theme.secondaryText)
            .monospacedDigit()
            .frame(width: 20, height: 20)
            .background(fill, in: Circle())
            .accessibilityHidden(true)
    }

    private var fill: Color {
        switch style {
        case .resting: Theme.surfaceRaised
        case .hovered: Theme.surface
        case .editing: Theme.ink
        }
    }
}

// MARK: - Strips

/// What Send does with the text in the field when it isn't a new message (`composerEditing`,
/// `composerQueueEditing`), and ✕ to stop.
struct ComposerStrip: View {
    let symbol: String
    let text: String
    /// What VoiceOver reads when the shown line joins its parts with " · ".
    var spoken: String?
    var closeLabel: LocalizedStringKey = ""
    /// No ✕ where the strip only says where Send goes (`composerNotAnswer`): it leaves when the
    /// draft or the request changes.
    var onClose: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                // Where Send goes is read whole, so it wraps at large text sizes; a quote or an
                // edit stays one line.
                .lineLimit(onClose == nil ? nil : 1)
                // The field below takes the height it wants first; without this the strip is
                // squeezed back to one truncated line.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(spoken ?? text)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.tertiaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closeLabel)
            }
        }
        .padding(.horizontal, 6)
    }
}
