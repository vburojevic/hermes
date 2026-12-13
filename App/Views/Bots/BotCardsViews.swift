import HermesKit
import SwiftUI

/// Where a Bot Chat shows its Bot's cards (`docs/bots-groups-skills.md` §1.4, design `board.md` §9.1).
enum BotCardsPlacement: Equatable {
    /// A toolbar item left of Routines with this many groups, opening a popover.
    case toolbar(groups: Int)
    /// A pill (a bar as wide as the column at the accessibility sizes) under the toolbar.
    /// `opensPanel`: it grows in place into the list (iPhone, iPad in portrait); otherwise it
    /// opens the popover (a narrow Mac window).
    case bar(groups: Int, opensPanel: Bool, isLarge: Bool)

    /// iPad in landscape and the Mac at 824 pt and wider use the toolbar; the rest the pill.
    static func resolve(chatWidth: CGFloat, usesInspectorPanel: Bool, isAccessibilitySize: Bool) -> BotCardsPlacement {
        #if os(macOS)
        if chatWidth >= 948 { return .toolbar(groups: 3) }
        if chatWidth >= 824 { return .toolbar(groups: 2) }
        return .bar(groups: 3, opensPanel: false, isLarge: false)
        #else
        if isAccessibilitySize { return .bar(groups: 1, opensPanel: true, isLarge: true) }
        if usesInspectorPanel { return .toolbar(groups: 2) }
        return .bar(groups: 3, opensPanel: true, isLarge: false)
        #endif
    }

    var isToolbar: Bool {
        if case .toolbar = self { true } else { false }
    }

    /// The popover's size: 340 by at most 520 pt on the Mac, 380 by 560 on iPad.
    static var popoverWidth: CGFloat {
        #if os(macOS)
        340
        #else
        380
        #endif
    }

    static var popoverMaxHeight: CGFloat {
        #if os(macOS)
        520
        #else
        560
        #endif
    }
}

/// Keeps a Bot's cards read while its Bot Chat is on screen, and closes the list when it goes.
struct BotCardsLifetime: View {
    let model: BotCardsModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { model.appear() }
            .onDisappear {
                model.setOpen(false)
                model.disappear()
            }
            .onChange(of: model.isOnline) { model.connectionChanged() }
            .onChange(of: model.isShown) { _, shown in
                if !shown { model.setOpen(false) }
            }
    }
}

// MARK: The line of counts

/// "2 need you · 1 running · +3", the needs-you count in orange, the rest secondary.
struct BotCardsLine: View {
    let strip: BotTaskStrip
    let groups: Int
    var showsChevron = true
    var isOpen = false

    private var words: AttributedString {
        let line = strip.line(groups: groups)
        var text = AttributedString()
        for (index, section) in line.shown.enumerated() {
            if index > 0 {
                // The dot keeps to the group after it, so a wrapped line never ends on one.
                var dot = AttributedString(" ·\u{00A0}")
                dot.foregroundColor = Theme.tertiaryText
                text += dot
            }
            var part = AttributedString(BoardCopy.line(section.group, count: section.count))
            part.foregroundColor = section.group == .needsYou ? Theme.warning : Theme.secondaryText
            text += part
        }
        if line.folded > 0 {
            var more = AttributedString(" ·\u{00A0}+\(line.folded)")
            more.foregroundColor = Theme.secondaryText
            text += more
        }
        return text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
            Text(words)
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if showsChevron {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
    }
}

/// The skeleton in the line's shape while no board has answered: never a spinner, not a button.
private struct BotCardsLoadingLine: View {
    var isLarge = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // A line's height of hidden words, so nothing moves when the counts arrive.
        Text(BoardCopy.loadFailed)
            .font(.footnote.weight(.semibold))
            .hidden()
            .frame(maxWidth: isLarge ? .infinity : nil)
            .overlay {
                Capsule().fill(Theme.primaryText.opacity(contrast == .increased ? 0.16 : 0.08))
                    .frame(height: 11)
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Loading cards"))
    }
}

/// "Couldn't load cards · Try Again", in ink, never red. The whole pill is the button.
private struct BotCardsFailedLine: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 12, weight: .medium))
            Text("\(BoardCopy.loadFailed) · \(String(localized: "Try Again"))")
                .font(.footnote.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.ink)
    }
}

/// The short line stays short; why it failed (`docs/errors.md` §14.5 `board.load`) is its help
/// and VoiceOver hint, and Copy Details copies the error's domain and code.
private struct BoardLoadCause: ViewModifier {
    let problem: Problem?

    func body(content: Content) -> some View {
        let cause = problem.map { [$0.cause, $0.fix.first].compactMap(\.self).joined(separator: " ") } ?? ""
        content
            .help(Text(cause))
            .accessibilityHint(Text(cause))
            .contextMenu {
                if let detail = problem?.detail {
                    Button(String(localized: "Copy Details"), systemImage: "doc.on.doc") { Pasteboard.copy(detail.text) }
                }
            }
    }
}

// MARK: The pill and its panel

/// The pill under the toolbar (iPhone, iPad in portrait, a narrow Mac window): it grows in place
/// into the list, or opens the popover on the Mac.
struct BotCardsPill: View {
    let model: BotCardsModel
    let groups: Int
    let opensPanel: Bool
    let isLarge: Bool
    /// The pill's frame in the window, for the chat to lay the open panel over it.
    let onFrame: (CGRect) -> Void

    var body: some View {
        Group {
            if model.isLoadingLine {
                BotCardsLoadingLine(isLarge: isLarge)
                    .modifier(PillChrome(isLarge: isLarge, isInteractive: false))
            } else if model.phase == .failed, model.strip.isEmpty {
                Button { model.retry() } label: {
                    BotCardsFailedLine().modifier(PillChrome(isLarge: isLarge, isInteractive: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(BoardCopy.loadFailed). \(String(localized: "Try Again"))"))
                .modifier(BoardLoadCause(problem: model.loadProblem))
            } else if opensPanel && model.isOpen {
                // The open panel lies over this spot: the pill keeps its place, unseen, untouchable
                // and unread, so VoiceOver finds the list once.
                BotCardsLine(strip: model.strip, groups: groups, isOpen: true)
                    .modifier(PillChrome(isLarge: isLarge, isInteractive: false))
                    .hidden()
            } else {
                Button { toggle() } label: {
                    BotCardsLine(strip: model.strip, groups: groups, isOpen: model.isOpen)
                        .modifier(PillChrome(isLarge: isLarge, isInteractive: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(BoardCopy.spokenLine(model.strip)))
                .accessibilityHint(Text("Shows this Bot's cards"))
                #if os(macOS)
                .help(Text("Show this Bot's cards"))
                .popover(isPresented: Binding(get: { model.isOpen }, set: { model.setOpen($0) }), arrowEdge: .bottom) {
                    BotCardsPopover(model: model)
                }
                #endif
            }
        }
        .frame(maxWidth: isLarge ? .infinity : nil)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrame($0) }
        .animation(.easeOut(duration: 0.2), value: model.isLoadingLine)
    }

    private func toggle() {
        model.setOpen(!model.isOpen)
    }
}

/// The pill's glass: a capsule 36 pt tall, or a bar as wide as the column at the largest sizes.
private struct PillChrome: ViewModifier {
    let isLarge: Bool
    let isInteractive: Bool

    func body(content: Content) -> some View {
        if isLarge {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .glassEffect(isInteractive ? .regular.interactive() : .regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            content
                .padding(.horizontal, 14)
                .frame(minWidth: 120, minHeight: 36)
                .contentShape(Capsule())
                .glassEffect(isInteractive ? .regular.interactive() : .regular, in: Capsule())
        }
    }
}

/// The open list over the pill (iPhone, iPad in portrait). The chat lays it in its own layer,
/// above the layer that closes it, because a view hanging out of the top bar gets no taps.
struct BotCardsPanel: View {
    let model: BotCardsModel
    let isLarge: Bool
    let maxHeight: CGFloat

    @State private var headHeight: CGFloat = 44
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Button { model.setOpen(false) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                    Text(BoardCopy.cards(model.strip.count))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryText)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headHeight = $0 }
            .accessibilityLabel(Text("Cards, \(model.strip.count)"))
            .accessibilityValue(Text("Expanded"))
            .accessibilityHint(Text("Hides this Bot's cards"))
            Divider().overlay(Theme.hairline)
            ScrollView {
                BotCardsList(model: model)
                    .padding(.vertical, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: max(0, min(listHeight, maxHeight - headHeight - 1)))
        }
        // As tall as the list, never past the room: the layer offers the whole screen.
        .frame(maxHeight: maxHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: isLarge ? .infinity : 382)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        // VoiceOver stays in the open list, as it would in a menu, and the escape gesture closes it.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.setOpen(false) }
    }
}

// MARK: The toolbar item and its popover

/// The toolbar's cards item (iPad in landscape, the Mac): the line with two or three groups, opening
/// the list in a popover. On the Mac it stays in the toolbar for every chat, hidden where it
/// doesn't belong, so `model` is nil outside a Bot Chat.
struct BotCardsToolbarButton: View {
    let model: BotCardsModel?
    let groups: Int

    var body: some View {
        if let model {
            content(model)
        } else {
            Color.clear.frame(width: 1, height: 1)
        }
    }

    @ViewBuilder
    private func content(_ model: BotCardsModel) -> some View {
        if model.isLoadingLine {
            BotCardsLoadingLine()
                .frame(minWidth: 140)
                .padding(.horizontal, 10)
        } else if model.phase == .failed, model.strip.isEmpty {
            Button { model.retry() } label: {
                BotCardsFailedLine().padding(.horizontal, 10)
            }
            .accessibilityLabel(Text("\(BoardCopy.loadFailed). \(String(localized: "Try Again"))"))
            .modifier(BoardLoadCause(problem: model.loadProblem))
        } else {
            Button { model.setOpen(!model.isOpen) } label: {
                BotCardsLine(strip: model.strip, groups: groups, isOpen: model.isOpen)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
            }
            .accessibilityLabel(Text(BoardCopy.spokenLine(model.strip)))
            .accessibilityHint(Text("Shows this Bot's cards"))
            .help(Text("Show this Bot's cards"))
            .popover(isPresented: Binding(get: { model.isOpen }, set: { model.setOpen($0) }), arrowEdge: .bottom) {
                BotCardsPopover(model: model)
            }
        }
    }
}

/// The list in a popover: no head, because the item keeps its counts.
private struct BotCardsPopover: View {
    let model: BotCardsModel
    @State private var listHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            BotCardsList(model: model)
                .padding(.vertical, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: BotCardsPlacement.popoverWidth)
        .frame(height: min(max(listHeight, 44), BotCardsPlacement.popoverMaxHeight))
        #if os(iOS)
        .presentationCompactAdaptation(.popover)
        #endif
    }
}

// MARK: The list

/// The cards by group, the ones that need you first: five at first and every card that needs
/// you, then Show All; skeleton rows while boards are still answering, and a quiet line for a
/// board that couldn't be read.
struct BotCardsList: View {
    let model: BotCardsModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: String?

    private var sections: [BotTaskStrip.Section] {
        model.showsAll ? model.strip.sections : model.strip.sections(limit: model.strip.firstCount)
    }

    private var rows: [String] { sections.flatMap(\.cards).map(\.id) }

    var body: some View {
        let strip = model.strip
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections) { section in
                if strip.sections.count > 1 {
                    header(section, total: strip.sections.first { $0.group == section.group }?.count ?? section.count)
                }
                ForEach(section.cards) { item in
                    BotCardRow(model: model, item: item, namesBoard: strip.namesBoards, focus: $focus)
                        .transition(.opacity)
                }
            }
            if strip.isCapped, !model.showsAll {
                Button {
                    model.showsAll = true
                } label: {
                    Text(BoardCopy.showAll(strip.count))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.link)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Show all \(strip.count) cards"))
            }
            if model.isLoadingMore {
                SkeletonRows(count: 2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .accessibilityElement()
                    .accessibilityLabel(Text("More cards loading"))
            }
            ForEach(model.failedBoards, id: \.self) { board in
                failedLine(board)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.25), value: rows)
        #if os(macOS)
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        #endif
    }

    private func header(_ section: BotTaskStrip.Section, total: Int) -> some View {
        HStack(spacing: 6) {
            Text(BoardCopy.name(section.group))
            Text("\(total)")
                .foregroundStyle(Theme.tertiaryText)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(BoardCopy.name(section.group)), \(BoardCopy.cards(total))"))
        .accessibilityAddTraits(.isHeader)
    }

    private func failedLine(_ board: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(BoardCopy.loadFailed(board: board))
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Try Again")) { model.retry() }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Theme.link)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(BoardCopy.loadFailed(board: board)). \(String(localized: "Try Again"))"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.retry() }
        .modifier(BoardLoadCause(problem: model.loadProblems[board]))
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        guard let current = focus, let index = rows.firstIndex(of: current) else {
            focus = step > 0 ? rows.first : rows.last
            return .handled
        }
        focus = rows[min(rows.count - 1, max(0, index + step))]
        return .handled
    }
}

// MARK: A card

/// A card's row: its title, its state and (with several boards) its board. A tap opens it on
/// its Board; Open Chat and Mark Done sit in its menu (the ellipsis or a long press), and on the
/// Mac in buttons that show under the pointer or with focus, and its context menu.
private struct BotCardRow: View {
    let model: BotCardsModel
    let item: BotTaskStrip.Card
    let namesBoard: Bool
    var focus: FocusState<String?>.Binding

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var hovering = false

    private var isSaving: Bool { model.saving.contains(item.id) }
    private var refusal: BotCardsModel.Refusal? { model.refusals[item.id] }
    private var hasChat: Bool { model.chats[item.id] != nil }
    private var offersDone: Bool { item.canMarkDone && !isSaving }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.card.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(item.group == .done ? Theme.secondaryText : Theme.primaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                stateLine
                if let refusal {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.danger)
                        Text(refusal.words)
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background {
            #if os(macOS)
            if hovering || focus.wrappedValue == item.id {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.rowHover)
                    .padding(.horizontal, 6)
            }
            #endif
        }
        .contentShape(Rectangle())
        .onTapGesture { model.inspect(item) }
        #if os(macOS)
        .onHover { hovering = $0 }
        .focusable()
        .focusEffectDisabled()
        .focused(focus, equals: item.id)
        .onKeyPress(.return) {
            model.inspect(item)
            return .handled
        }
        #endif
        .contextMenu { actions }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spokenLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Opens the card on its Board"))
        .accessibilityAction { model.inspect(item) }
        .accessibilityActions {
            if hasChat {
                Button(String(localized: "Open Chat")) { model.openChat(item) }
            }
            if offersDone {
                Button(String(localized: "Mark Done")) { markDone() }
            }
        }
    }

    // MARK: Parts

    /// The state badge and the board's name, which goes under it at the accessibility sizes.
    private var stateLine: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return layout {
            badge
            if namesBoard {
                Text(item.boardName)
                    .font(.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        if isSaving {
            BotCardBadge(title: String(localized: "Done · now"), symbol: "checkmark", style: .neutral)
        } else if item.group == .running {
            // Running counts up: once a minute, and only while the row is on screen.
            TimelineView(.everyMinute) { context in
                tag(now: max(context.date, model.now))
            }
        } else {
            tag(now: model.now)
        }
    }

    private func tag(now: Date) -> some View {
        let badge = BoardCopy.badge(for: item, now: now)
        return BotCardBadge(title: badge.title, symbol: badge.symbol, style: badge.style)
    }

    @ViewBuilder
    private var trailing: some View {
        #if os(macOS)
        // The buttons keep their place at rest, so the title never moves.
        ZStack(alignment: .trailing) {
            HStack(spacing: 2) {
                hoverButton("Inspect", symbol: "arrow.right.circle") { model.inspect(item) }
                if hasChat {
                    hoverButton("Open Chat", symbol: "bubble.left") { model.openChat(item) }
                }
                if item.canMarkDone {
                    hoverButton("Mark Done", symbol: "checkmark.circle") { markDone() }
                        .disabled(isSaving)
                }
            }
            .opacity(!isSaving && (hovering || focus.wrappedValue == item.id) ? 1 : 0)
            if isSaving {
                Spinner()
            }
        }
        #else
        if isSaving {
            Spinner()
                .frame(width: 28, height: 28)
        } else if model.showsMenu(item) {
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityHidden(true)
        }
        #endif
    }

    #if os(macOS)
    private func hoverButton(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }
    #endif

    @ViewBuilder
    private var actions: some View {
        Button(String(localized: "Inspect"), systemImage: "arrow.right.circle") { model.inspect(item) }
        if hasChat {
            Button(String(localized: "Open Chat"), systemImage: "bubble.left") { model.openChat(item) }
        }
        if offersDone {
            Button(String(localized: "Mark Done"), systemImage: "checkmark.circle") { markDone() }
        }
    }

    private func markDone() {
        Task { await model.markDone(item) }
    }

    private var spokenLabel: String {
        if isSaving { return String(localized: "\(item.card.title), Done, saving") }
        var parts = [item.card.title, BoardCopy.spoken(item, now: model.now)]
        if namesBoard { parts.append(String(localized: "\(item.boardName) board")) }
        if let refusal { parts.append(refusal.words) }
        return parts.joined(separator: ", ")
    }
}

/// A row's state badge. It is the Board's `TagLabel`, except at the accessibility sizes, where
/// the badge grows with its text and wraps (design/board.md §8.8) instead of cutting
/// "Stopped after 3 tries" short.
private struct BotCardBadge: View {
    let title: String
    var symbol: String?
    var style: TagLabel.Style

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .frame(minHeight: 20)
            .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            TagLabel(title: title, symbol: symbol, style: style)
        }
    }

    // The same colors as `TagLabel`, which keeps its own private.
    private var foreground: Color {
        switch style {
        case .neutral: Theme.secondaryText
        case .success: Theme.success
        case .warning: Theme.warning
        case .danger: Theme.danger
        case .ink: Theme.inkForeground
        }
    }

    private var fill: Color {
        switch style {
        case .neutral: Theme.surface
        case .success: Theme.successTint
        case .warning: Theme.warningTint
        case .danger: Theme.dangerTint
        case .ink: Theme.ink
        }
    }
}
