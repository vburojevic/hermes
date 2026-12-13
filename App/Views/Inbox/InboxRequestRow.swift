import HermesKit
import HermesPush
import SwiftUI

/// A row under Needs You that unfolds what its chat waits on (`needsYouRow`, `docs/inbox.md`
/// §5a): a one-time approval shown whole or one simple question is answered right here; anything
/// else says why it's answered in the chat. On iPhone a tap unfolds the row; on iPad and the Mac
/// a tap opens the chat and the chevron unfolds it, so the panel there has no Open Chat of its own.
struct InboxRequestRow<Summary: View>: View {
    /// The row's unread key, which also keys its inline answer.
    let key: String
    /// The chat, when it's open in this launch. Rows never load one just to answer it.
    let conversation: ConversationModel?
    let workspace: BotWorkspace
    /// Who waits, for the copy when the chat isn't loaded ("Ops").
    let asker: String
    let isSelected: Bool
    var height: CGFloat = InboxMetrics.botRowHeight
    let openChat: () -> Void
    @ViewBuilder let summary: Summary

    @State private var expanded = false
    @Environment(\.sidebarIsCompact) private var isCompact
    @Environment(\.sidebarShowsSelection) private var showsSelection
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(macOS)
    @FocusState private var panelFocused: Bool
    #endif

    private var answer: InlineAnswer? { workspace.inlineAnswers[key] }

    /// What the panel shows: the answer in flight first, then what the chat waits on now.
    private var panel: InboxRequestActions.Panel? {
        if let answer, answer.phase != .changed { return answer.panel }
        return InboxRequestActions.panel(for: conversation?.waitingItems.first, loaded: conversation != nil)
    }

    private var who: String { conversation?.askerName ?? asker }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if expanded {
                panelBody
                    .transition(.opacity)
            }
        }
        .padding(.vertical, expanded ? SidebarMetrics.rowPadding : 0)
        .padding(.horizontal, expanded ? SidebarMetrics.rowPadding : 0)
        .background {
            if expanded {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.surfaceRaised)
            }
        }
        .padding(.horizontal, expanded ? -SidebarMetrics.rowPadding : 0)
        .padding(.vertical, expanded ? 4 : 0)
        .listRowBackground(
            RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous)
                .fill(isSelected && showsSelection && !expanded ? Theme.rowSelected : .clear)
                .padding(.horizontal, SidebarMetrics.listInset)
        )
        .listRowSeparator(.hidden)
        .listRowInsets(SidebarMetrics.rowInsets)
        .animation(reduceMotion ? nil : Theme.snappy, value: expanded)
        .onChange(of: conversation?.banner) { check() }
        .onChange(of: conversation?.waitingItems.map(\.id)) { check() }
        .onChange(of: answer?.phase) { _, phase in announce(phase) }
        .onDisappear { if answer?.phase != .sending { workspace.forgetInline(key) } }
    }

    // MARK: Header

    /// On iPhone the whole row unfolds it, and the chevron after the time only marks that it
    /// does (`needsYouRow`). On iPad and the Mac the row opens the chat and the chevron beside
    /// the badge unfolds it (`sidebarRequest`).
    private var header: some View {
        HStack(alignment: isCompact ? .firstTextBaseline : .center, spacing: isCompact ? 4 : 8) {
            Button {
                if isCompact { toggle() } else { open() }
            } label: {
                summary
                    .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primaryText)
            .accessibilityAddTraits(isSelected && showsSelection ? .isSelected : [])
            .accessibilityHint(isCompact ? toggleHint : Text(""))
            .accessibilityAction(named: isCompact ? Text("Open Chat") : toggleName) {
                if isCompact { open() } else { toggle() }
            }
            // On iPhone the row itself is what unfolds the request.
            .accessibilityIdentifier(isCompact ? "needsYou.expand" : "needsYou.row")
            if isCompact {
                chevron
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
            } else {
                Button(action: toggle) {
                    chevron
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(toggleName)
                .accessibilityHint(toggleHint)
                .accessibilityIdentifier("needsYou.expand")
            }
        }
    }

    private var chevron: some View {
        Image(systemName: expanded ? "chevron.up" : "chevron.down")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.tertiaryText)
    }

    private var toggleName: Text { expanded ? Text("Hide Request") : Text("Show Request") }
    private var toggleHint: Text { expanded ? Text("Hides the request") : Text("Shows the request") }

    private func toggle() {
        expanded.toggle()
        if !expanded, answer?.phase != .sending { workspace.forgetInline(key) }
        #if os(macOS)
        panelFocused = expanded
        #endif
    }

    private func open() {
        if answer?.phase != .sending { workspace.forgetInline(key) }
        openChat()
    }

    private func check() {
        guard let conversation else { return }
        workspace.checkInline(key, in: conversation)
    }

    /// VoiceOver hears what became of the answer, since the buttons it was on are gone.
    private func announce(_ phase: InlineAnswerPhase?) {
        let words: String? = switch phase {
        case .answered?: answeredText
        case .failed?: String(localized: "Couldn’t send your answer. \(who) is still waiting.")
        case .answeredElsewhere?: String(localized: "Answered on another device")
        case .stoppedWaiting?: String(localized: "\(who) stopped waiting")
        default: nil
        }
        if let words { AccessibilityNotification.Announcement(words).post() }
    }

    // MARK: Panel

    private var panelBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            panelContent
        }
        .padding(12)
        .frame(maxWidth: panelWidth, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
                .strokeBorder(contrast == .increased ? Theme.secondaryText : Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
        }
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .focused($panelFocused)
        .onKeyPress(.return) { allowOnceFromKeyboard() ? .handled : .ignored }
        .onKeyPress(.escape) {
            toggle()
            return .handled
        }
        .onKeyPress(characters: ["o"], phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            open()
            return .handled
        }
        #endif
    }

    #if os(macOS)
    private let panelWidth: CGFloat? = 260
    private let panelRadius: CGFloat = 10
    #else
    private let panelWidth: CGFloat? = nil
    private let panelRadius: CGFloat = 14
    #endif

    @ViewBuilder private var panelContent: some View {
        if let answer, answer.phase == .changed {
            note(String(localized: "This request changed. Check it again before you answer."), symbol: "arrow.clockwise")
            footer { openChatButton(prominent: true) }
        } else {
            switch panel {
            case .approval(let approval, let choices)?:
                caption(String(localized: "Wants to run this command"), symbol: "apple.terminal")
                commandBox(approval.command ?? "")
                resultOrActions {
                    if choices.contains(.deny) { approvalButton(.deny) }
                    if choices.contains(.once) { approvalButton(.once) }
                }
            case .question(let request, let chips)?:
                caption(String(localized: "Has a question"), symbol: "questionmark.bubble")
                if let question = InboxRequestActions.question(request) {
                    Text(VisibleText.of(question.question))
                        .font(SidebarMetrics.titleFont)
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if answer == nil {
                    ChipFlow(chips: chips) { chip in pick(.chip(chip)) }
                    Text("Or open the chat to answer in your own words.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                    if isCompact { footer { openChatButton(prominent: false) } }
                } else {
                    resultOrActions { EmptyView() }
                }
            case .chatOnly(let reason)?:
                chatOnly(reason)
                footer { openChatButton(prominent: true) }
            case nil:
                // Answered or withdrawn elsewhere: nothing waits any more.
                note(String(localized: "Nothing waits here any more."), symbol: "checkmark.circle")
                footer { openChatButton(prominent: false) }
            }
        }
    }

    /// The buttons, or what became of the tap: sending, sent, or not sent.
    @ViewBuilder private func resultOrActions<Buttons: View>(@ViewBuilder _ buttons: () -> Buttons) -> some View {
        switch answer?.phase {
        case .sending?:
            footer {
                if isCompact { openChatButton(prominent: false) }
                HStack(spacing: 6) {
                    Spinner()
                    Text(sendingText)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
                .accessibilityElement(children: .combine)
            }
        case .answered?:
            Label(answeredText, systemImage: "checkmark")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.success)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("needsYou.answered")
        case .failed?:
            Label {
                Text("Couldn’t send your answer. \(who) is still waiting.")
            } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            .font(.footnote)
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
            footer {
                openChatButton(prominent: false)
                capsule(String(localized: "Try Again"), style: .ink) {
                    if let conversation { workspace.retryInline(key, in: conversation) }
                }
                .accessibilityIdentifier("needsYou.retry")
            }
        case .answeredElsewhere?:
            // Someone answered first: the buttons go, and a late tap can't land.
            note(String(localized: "Answered on another device"), symbol: "checkmark.circle")
                .accessibilityIdentifier("needsYou.answeredElsewhere")
        case .stoppedWaiting?:
            note(String(localized: "\(who) stopped waiting"), symbol: "clock")
                .accessibilityIdentifier("needsYou.stoppedWaiting")
        case .changed?, nil:
            footer {
                if isCompact { openChatButton(prominent: false) }
                buttons()
            }
        }
    }

    private func approvalButton(_ choice: ApprovalChoice) -> some View {
        let deny = choice == .deny
        return capsule(deny ? String(localized: "Deny") : String(localized: "Allow Once"), style: deny ? .danger : .ink) {
            pick(.approval(choice))
        }
        .accessibilityHint(deny ? Text("Doesn’t run this command") : Text("Runs only this command, this once"))
        .accessibilityIdentifier(deny ? "needsYou.deny" : "needsYou.allow")
    }

    private func pick(_ pick: InlineAnswer.Pick) {
        guard let conversation, let panel else { return }
        workspace.answerInline(key, in: conversation, seen: panel, pick: pick)
    }

    #if os(macOS)
    /// Return answers Allow Once, only while that's what the panel offers and nothing is sending.
    private func allowOnceFromKeyboard() -> Bool {
        guard answer == nil, case .approval(_, let choices)? = panel, choices.contains(.once) else { return false }
        pick(.approval(.once))
        return true
    }
    #endif

    private var sendingText: String {
        switch answer?.pick {
        case .approval(.deny)?: String(localized: "Denying…")
        case .approval?: String(localized: "Allowing once…")
        default: String(localized: "Sending…")
        }
    }

    private var answeredText: String {
        switch answer?.pick {
        case .approval(.deny)?: String(localized: "Denied")
        case .approval?: String(localized: "Allowed once")
        case .chip(let chip)?: String(localized: "Answered · \(VisibleText.of(chip.label))")
        case nil: ""
        }
    }

    // MARK: Chat only

    @ViewBuilder private func chatOnly(_ reason: InboxRequestActions.ChatOnly) -> some View {
        switch reason {
        case .flagged:
            caption(String(localized: "Wants to run a flagged command"), symbol: "apple.terminal")
            note(String(localized: "Hermes’s safety check flagged it. Answer it on its card in the chat."), symbol: "info.circle")
        case .long:
            caption(String(localized: "Wants to run a long command"), symbol: "apple.terminal")
            note(String(localized: "It’s too long to show here whole. Read it in the chat before you answer."), symbol: "info.circle")
        case .memory:
            caption(String(localized: "Wants to save a memory"), symbol: "brain")
            note(String(localized: "Review what it saves in the chat."), symbol: "info.circle")
        case .payment:
            caption(String(localized: "Wants to fill in a payment card"), symbol: "creditcard.fill")
            note(String(localized: "Payments are answered in the chat."), symbol: "info.circle")
        case .questions(let count):
            caption(count == 1 ? String(localized: "Has a question") : String(localized: "Has \(count) questions"), symbol: "questionmark.bubble")
            note(count == 1 ? String(localized: "Answer it in the chat.") : String(localized: "Answer them in the chat."), symbol: "info.circle")
        case .multiPick:
            caption(String(localized: "Has a question with several picks"), symbol: "checklist")
            note(String(localized: "Pick them in the chat."), symbol: "info.circle")
        case .secret:
            caption(String(localized: "Needs a key"), symbol: "key.fill")
            note(String(localized: "Enter it in the chat."), symbol: "info.circle")
        case .expired(let minutes):
            caption(String(localized: "Wants to run this command"), symbol: "apple.terminal")
            note(minutes.map { String(localized: "\(who) stopped waiting · no answer after \($0) min") }
                    ?? String(localized: "\(who) stopped waiting"),
                 symbol: "clock")
        case .unloaded:
            caption(String(localized: "Couldn’t load this request"), symbol: "exclamationmark.circle")
            note(String(localized: "Open the chat to see what \(who) is asking."), symbol: "info.circle")
        }
    }

    // MARK: Parts

    private func caption(_ text: String, symbol: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption)
        .foregroundStyle(Theme.secondaryText)
        .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption)
        .foregroundStyle(Theme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The whole command, never cut: Allow only shows beside a command shown whole.
    private func commandBox(_ command: String) -> some View {
        Text(VisibleText.of(command))
            .font(.caption.monospaced())
            .foregroundStyle(Theme.primaryText)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.secondaryText, lineWidth: 1)
                }
            }
            .accessibilityLabel(Text("Command: \(VisibleText.of(command))"))
    }

    /// One row of buttons against the trailing edge. At the accessibility sizes they stack,
    /// each on its own line across the panel's width.
    @ViewBuilder private func footer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .trailing, spacing: 8) { content() }
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            HStack(spacing: 8) { content() }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func openChatButton(prominent: Bool) -> some View {
        capsule(String(localized: "Open Chat"), style: prominent ? .ink : .bordered, action: open)
            .accessibilityIdentifier("needsYou.openChat")
    }

    private func capsule(_ title: String, style: CapsuleStyle.Kind, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(CapsuleStyle(
                kind: style,
                increasedContrast: contrast == .increased,
                fillsWidth: dynamicTypeSize.isAccessibilitySize
            ))
    }
}

/// The row's buttons (`needsYouPanel`): ink for the answer, red for Deny, a quiet capsule else.
private struct CapsuleStyle: ButtonStyle {
    enum Kind { case ink, danger, bordered }
    let kind: Kind
    let increasedContrast: Bool
    /// At the accessibility sizes the buttons stack, each across the panel's width.
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            // A stacked button in a narrow sidebar wraps its label rather than cutting it short.
            .lineLimit(fillsWidth ? 3 : 1)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, fillsWidth ? 6 : 0)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            #if os(macOS)
            .frame(minHeight: 22)
            #else
            .frame(minHeight: 32)
            #endif
            .foregroundStyle(foreground)
            .background(fill, in: Capsule())
            .overlay {
                if kind != .ink || increasedContrast {
                    Capsule().strokeBorder(stroke, lineWidth: increasedContrast ? 1 : 0.5)
                }
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch kind {
        case .ink: Theme.inkForeground
        case .danger: Theme.danger
        case .bordered: Theme.primaryText
        }
    }

    private var fill: Color {
        switch kind {
        case .ink: Theme.ink
        case .danger: Theme.dangerWash
        case .bordered: Theme.controlFill
        }
    }

    private var stroke: Color {
        switch kind {
        case .ink: Theme.secondaryText
        case .danger: Theme.dangerBorder
        case .bordered: increasedContrast ? Theme.secondaryText : Theme.hairline
        }
    }
}

/// One question's picks, wrapping onto new lines.
private struct ChipFlow: View {
    let chips: [RequestDock.Chip]
    let pick: (RequestDock.Chip) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(chips) { chip in
                Button(VisibleText.of(chip.label)) { pick(chip) }
                    .buttonStyle(CapsuleStyle(kind: .bordered, increasedContrast: contrast == .increased))
                    .accessibilityIdentifier("needsYou.choice")
            }
        }
    }
}

/// Lays its children out in rows, wrapping when a row is full.
private nonisolated struct WrapLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
