import HermesKit
import HermesMarkdown
import SwiftUI

/// A reply's text with its widgets where its directives are (`docs/widgets.md` §2): Markdown as
/// before between them, a card for each `::widget{…}` line, a board's text for each `::blocks{…}`
/// line (`docs/chat.md` §3) and a page for each `::preview{…}` line (`docs/chat.md` §3b). A reply
/// without any of them is one `MarkdownView`, untouched.
struct ReplyBody: View, Equatable {
    let text: String
    var streaming = false
    var caches = true
    /// Inline ` ```widget ` blocks draw (a delivery the plugin processed, or the developer setting).
    var inlineWidgets = WidgetSettings.rendersInlineBlocks
    /// A payload typed into a fence reads as its words, never code: a routine's delivery, where
    /// the model wrote the widget instead of making it.
    var typedAsText = false
    /// The sentence Listen is reading (`docs/voice.md` §3), in a reply that's all Markdown.
    var highlight: SpokenSentence?
    @Environment(\.widgetHost) private var host

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.streaming == rhs.streaming && lhs.caches == rhs.caches
            && lhs.inlineWidgets == rhs.inlineWidgets && lhs.typedAsText == rhs.typedAsText
            && lhs.highlight == rhs.highlight
    }

    var body: some View {
        let segments = ReplySplitter.split(text, inlineWidgets: inlineWidgets, streaming: streaming, typedAsText: typedAsText)
        if segments.count == 1, case .markdown(let markdown) = segments[0] {
            MarkdownView(text: markdown, caches: caches, highlight: highlight, selectsWhole: true)
        } else {
            let roles = ChartAgendaPairing.roles(for: segments.map { visibleWidgetType(of: $0) })
            let lastVisible = segments.indices.last { !isHidden($0, in: segments) } ?? (segments.count - 1)
            ChartAgendaStack(spacing: 14) { showsSideBySide in
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    // Only the last visible segment can end the row (`docs/chat.md` §1): text before
                    // a widget never does, and in a chart+agenda pair only the final card lands
                    // VoiceOver (`VoiceOverLandingTarget`), in both wide and stacked layouts.
                    segmentView(segment)
                        .environment(\.widgetFillsContainer, showsSideBySide && roles[index] != .none)
                        .layoutValue(key: ChartAgendaPairRoleKey.self, value: roles[index])
                        .modifier(VoiceOverLandingEnds(isLast: index == lastVisible))
                }
            }
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: ReplySegment) -> some View {
        switch segment {
        case .markdown(let markdown): MarkdownView(text: markdown, caches: caches, selectsWhole: true)
        case .widget(let directive): WidgetSlot(directive: directive)
        case .inline(let json): InlineWidgetSlot(json: json)
        case .typed(let json): WidgetFallbackView(fallback: Self.typedFallback(json))
        case .unreadable: WidgetFallbackView(fallback: Self.unreadableFallback)
        case .blocks(let id): BoardSlot(id: id, caches: caches)
        case .preview(let page): ReplyPageCard(page: page)
        }
    }

    private func isHidden(_ index: Int, in segments: [ReplySegment]) -> Bool {
        switch segments[index] {
        case .widget(let directive):
            return host?.store.hidden.contains(directive.id) == true
        case .inline(let json):
            guard let id = json["id"]?.stringValue else { return false }
            return host?.store.hidden.contains(id) == true
        default:
            return false
        }
    }

    private func visibleWidgetType(of segment: ReplySegment) -> WidgetType? {
        switch segment {
        case .widget(let directive):
            guard host?.store.hidden.contains(directive.id) != true else { return nil }
            return host?.store.payload(directive.id)?.type
        case .inline(let json):
            if let id = json["id"]?.stringValue, host?.store.hidden.contains(id) == true { return nil }
            return json["type"]?.stringValue.flatMap(WidgetType.init(rawValue:))
        default:
            return nil
        }
    }

    /// Whether `text` has anything but Markdown in it: a widget, a board (`docs/chat.md` §3) or a page
    /// (`docs/chat.md` §3b).
    static func hasWidgets(_ text: String, inlineWidgets: Bool, typedAsText: Bool = false) -> Bool {
        ReplySplitter.split(text, inlineWidgets: inlineWidgets, typedAsText: typedAsText).contains { segment in
            if case .markdown = segment { false } else { true }
        }
    }

    /// A typed payload shown as its words, the way a widget the app can't draw is: never as a
    /// card, since nothing stored or checked it (`docs/widgets.md` §2).
    static func typedFallback(_ json: JSONValue) -> WidgetFallback {
        WidgetFallback(
            id: nil, rev: 1, type: json["type"]?.stringValue, title: json["title"]?.stringValue,
            text: ReplySplitter.typedWords(json),
            reason: .invalid(String(localized: "the routine wrote this widget out instead of making it")),
            isPrivate: json["sensitivity"]?.stringValue != "normal", json: json)
    }

    /// A payload that couldn't be read (cut off, not JSON, no words): a plain line in its place,
    /// never its raw text (`docs/widgets.md` §2).
    static var unreadableFallback: WidgetFallback {
        WidgetFallback(
            id: nil, rev: 1, type: nil, title: nil, text: String(localized: "Couldn't show this card."),
            reason: .invalid(String(localized: "its payload couldn't be read")),
            isPrivate: false, json: .object([:]))
    }
}

/// A board from Hermes Desktop (`docs/chat.md` §3), read through the chat's Bot Mode backend and
/// drawn natively. Where it can't be drawn (an older plugin, a board with nothing the app can
/// draw, a failed read) the hermes-genui plugin's text for it shows as the reply's own Markdown;
/// where even that can't be read (no Bot Mode, a group chat, the plugin off or missing, the board
/// gone), a quiet line says where to see it. Never the raw tag, never a spinner.
struct BoardSlot: View {
    let id: String
    var caches = true

    @Environment(\.widgetHost) private var host
    @State private var outcome: BoardOutcome?

    var body: some View {
        let backend = host?.conversation?.audioBackend
        Group {
            if let shown = outcome ?? backend.flatMap({ Self.kept(id, client: $0.client, profile: $0.profile) }) {
                switch shown {
                case .board(let session):
                    GenuiBoardView(session: session)
                case .text(let markdown):
                    MarkdownView(text: markdown, caches: caches, selectsWhole: true)
                case .none:
                    quietLine
                }
            } else if backend == nil {
                quietLine
            } else {
                SkeletonRows(count: 3, twoLines: true)
                    .accessibilityLabel("Loading the board")
            }
        }
        .task(id: backend.map { BoardTexts.Key(id: id, client: ObjectIdentifier($0.client), profile: $0.profile) }) {
            guard let backend else { return }
            BoardSessions.session(id, client: backend.client, profile: backend.profile)?.conversation = host?.conversation
            let next = await BoardSessions.load(id, client: backend.client, profile: backend.profile)
            if case .board(let session) = next { session.conversation = host?.conversation }
            outcome = next
        }
    }

    private var quietLine: some View {
        Text("A board from Hermes Desktop. Open it there.")
            .font(.subheadline)
            .foregroundStyle(Theme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What this run of the app already read, shown at once while it's read again.
    private static func kept(_ id: String, client: BackendClient, profile: String?) -> BoardOutcome? {
        if let session = BoardSessions.session(id, client: client, profile: profile) { return .board(session) }
        return BoardTexts.text(id, client: client, profile: profile).map { .text($0) }
    }
}

/// Boards' text for this run of the app, so scrolling back to one shows it at once. A board
/// changes in Desktop, so one read more than a minute ago is read again, its old text shown
/// meanwhile; only a board that's gone loses it, and the least recently shown past the last 64.
enum BoardTexts {
    struct Key: Hashable {
        var id: String
        var client: ObjectIdentifier
        var profile: String?
    }

    private static var texts = RecentCache<Key, (markdown: String, at: Date)>(capacity: 64)
    private static let freshFor: TimeInterval = 60

    static func text(_ id: String, client: BackendClient, profile: String?) -> String? {
        texts.value(for: Key(id: id, client: ObjectIdentifier(client), profile: profile))?.markdown
    }

    static func load(_ id: String, client: BackendClient, profile: String?) async -> String? {
        let key = Key(id: id, client: ObjectIdentifier(client), profile: profile)
        if let kept = texts.value(for: key), Date().timeIntervalSince(kept.at) < freshFor { return kept.markdown }
        do {
            let markdown = try await client.genuiBoardMarkdown(id: id, profile: profile)
            texts.insert((markdown, Date()), for: key)
            return markdown
        } catch {
            if GenuiBoard.unavailable(error) == .gone { texts.removeValue(for: key) }
            return texts.value(for: key)?.markdown
        }
    }
}

/// Your side of a widget's round trip (`Parts.actionBubble`): a small pill where the message
/// would be ("Approved · Lunch order"), never the raw `[widget …]` text.
struct ActionBubble: View {
    let answer: WidgetAnswer

    @Environment(\.widgetHost) private var host

    var body: some View {
        let payload = host?.store.payload(answer.widgetID)
        let detail = [payload?.title, answer.words].compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 10) {
            Image(systemName: Self.symbol(answer.action))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.inkForeground)
                .frame(width: 30, height: 30)
                .background(Theme.ink, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.label(answer, payload: payload)).font(WidgetFont.body.weight(.semibold)).foregroundStyle(Theme.primaryText)
                if !detail.isEmpty {
                    Text(detail).font(WidgetFont.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([Self.label(answer, payload: payload), detail].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// The answer as a past action, in whole phrases ("Approved"), or the payload's own button label.
    static func label(_ answer: WidgetAnswer, payload: WidgetPayload?) -> String {
        WidgetAnswer.pastTense(answer.action)
            ?? payload.flatMap { label(of: answer.action, in: $0) }
            ?? answer.action.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// A payload's own action's label, wherever it is (the action row, a row, a do-first).
    private static func label(of id: String, in payload: WidgetPayload) -> String? {
        func search(_ value: JSONValue) -> String? {
            switch value {
            case .object(let object):
                if object["id"]?.stringValue == id, let label = object["label"]?.stringValue, object["kind"]?.stringValue ?? "reply" == "reply" { return label }
                for child in object.values { if let found = search(child) { return found } }
            case .array(let array):
                for child in array { if let found = search(child) { return found } }
            default:
                break
            }
            return nil
        }
        return search(payload.json["actions"] ?? .null) ?? search(payload.json)
    }

    static func symbol(_ action: String) -> String {
        switch action {
        case "reject", "cancel": "xmark"
        case "edit": "pencil"
        case "undo": "arrow.uturn.backward"
        case "refresh", "retry": "arrow.clockwise"
        case "rate": "star.fill"
        case "set": "slider.horizontal.3"
        default: "checkmark"
        }
    }
}

/// Role of a child inside `ChartAgendaStackLayout`, preserving flat `ForEach` identity while
/// placing immediately adjacent chart + agenda pairs side by side on wide iPad layouts.
nonisolated enum ChartAgendaPairRole: Hashable, Sendable {
    case none
    case chart(Int)
    case agenda(Int)
}

nonisolated struct ChartAgendaPairRoleKey: LayoutValueKey {
    static let defaultValue: ChartAgendaPairRole = .none
}

nonisolated enum ChartAgendaPairing {
    static func roles(for types: [WidgetType?]) -> [ChartAgendaPairRole] {
        var result = Array(repeating: ChartAgendaPairRole.none, count: types.count)
        var index = 0
        while index + 1 < types.count {
            if types[index] == .chart, types[index + 1] == .agenda {
                result[index] = .chart(index)
                result[index + 1] = .agenda(index)
                index += 2
            } else {
                index += 1
            }
        }
        return result
    }
}

/// Container that keeps children in a flat identity-stable stack while pairing immediately adjacent
/// `(chart, agenda)` cards into a `760 pt` side-by-side row (flexible chart + `14 pt` gap +
/// `310 pt` agenda) on wide iPad layouts (`screens/ipad/polish-chart-scrub.elyx`). Keeps narrow
/// screens, AX5, and Mac's `720 pt` column stacked vertically.
struct ChartAgendaStack<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder let content: (_ showsSideBySide: Bool) -> Content

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var availableWidth: CGFloat = 0

    private var showsSideBySide: Bool {
        #if os(iOS)
        return sizeClass == .regular
            && !typeSize.isAccessibilitySize
            && availableWidth >= WidgetDensity.chartAgendaPairMinWidth
        #else
        return false
        #endif
    }

    var body: some View {
        ChartAgendaStackLayout(spacing: spacing, allowsSideBySide: showsSideBySide) {
            content(showsSideBySide)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }
}

nonisolated struct ChartAgendaStackLayout: Layout {
    var spacing: CGFloat = 14
    var pairGap: CGFloat = WidgetDensity.chartAgendaPairGap
    var pairMaxWidth: CGFloat = WidgetDensity.chartAgendaPairWidth
    var pairMinWidth: CGFloat = WidgetDensity.chartAgendaPairMinWidth
    var agendaWidth: CGFloat = WidgetDensity.chartAgendaSidebarWidth
    var allowsSideBySide: Bool

    private struct Placement {
        var frames: [CGRect]
        var width: CGFloat
        var height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = compute(proposal: proposal, subviews: subviews)
        return CGSize(width: layout.width, height: layout.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? bounds.width
        let layout = compute(proposal: ProposedViewSize(width: width, height: proposal.height), subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func compute(proposal: ProposedViewSize, subviews: Subviews) -> Placement {
        guard !subviews.isEmpty else {
            return Placement(frames: [], width: proposal.width ?? 0, height: 0)
        }
        let proposedWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let canPair = allowsSideBySide && (proposedWidth ?? 0) >= pairMinWidth

        var frames: [CGRect] = []
        frames.reserveCapacity(subviews.count)
        var y: CGFloat = 0
        var maxRowWidth: CGFloat = 0
        var index = 0

        while index < subviews.count {
            if !frames.isEmpty { y += spacing }

            if canPair,
               let width = proposedWidth,
               index + 1 < subviews.count,
               case .chart(let chartID) = subviews[index][ChartAgendaPairRoleKey.self],
               case .agenda(let agendaID) = subviews[index + 1][ChartAgendaPairRoleKey.self],
               chartID == agendaID {
                let rowWidth = min(width, pairMaxWidth)
                let chartWidth = max(0, rowWidth - pairGap - agendaWidth)
                let chartSize = subviews[index].sizeThatFits(ProposedViewSize(width: chartWidth, height: nil))
                let agendaSize = subviews[index + 1].sizeThatFits(ProposedViewSize(width: agendaWidth, height: nil))
                frames.append(CGRect(x: 0, y: y, width: chartWidth, height: chartSize.height))
                frames.append(CGRect(x: chartWidth + pairGap, y: y, width: agendaWidth, height: agendaSize.height))
                y += max(chartSize.height, agendaSize.height)
                maxRowWidth = max(maxRowWidth, rowWidth)
                index += 2
            } else {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: proposedWidth, height: nil))
                frames.append(CGRect(x: 0, y: y, width: size.width, height: size.height))
                y += size.height
                maxRowWidth = max(maxRowWidth, size.width)
                index += 1
            }
        }

        let resolvedWidth = proposedWidth ?? maxRowWidth
        return Placement(frames: frames, width: resolvedWidth, height: y)
    }
}
