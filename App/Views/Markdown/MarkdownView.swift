import HermesKit
import HermesMarkdown
import SwiftUI

/// Renders a Markdown string with Hermes' reading typography.
///
/// Equatable so SwiftUI only re-parses when the text actually changes, which
/// matters while a reply streams in a few characters at a time.
struct MarkdownView: View, Equatable {
    @Environment(\.selectsText) private var selectsText
    let text: String
    var tone: Tone = .primary
    /// Text that is still streaming changes with every token: parsed, not kept.
    var caches = true
    /// Listen (`docs/voice.md` §3): the sentence being read is ink, the rest of the reply lighter.
    var highlight: SpokenSentence?
    /// A finished reply selects as one text, across its blocks (`docs/chat.md` §3).
    var selectsWhole = false
    @Environment(\.references) private var references
    @Environment(\.markdownBodyFont) private var bodyFont
    /// A link the app won't open, said at the tap (`docs/errors.md` §10.2 link.blocked).
    @State private var blockedLink: Problem?
    @Environment(\.displayScale) private var displayScale
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.replyQuote) private var replyQuote
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    #endif

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.tone == rhs.tone && lhs.caches == rhs.caches && lhs.highlight == rhs.highlight
            && lhs.selectsWhole == rhs.selectsWhole
    }

    enum Tone { case primary, secondary }

    var body: some View {
        content
            .foregroundStyle(tone == .primary ? Theme.primaryText : Theme.secondaryText)
            .modifier(SelectableText(isOn: selectsText))
            .environment(\.markdownCaches, caches)
            // A second lock behind the renderer's: whatever a reply links to, only the web and
            // mail open from it, and the gateway files the renderer found open in the Inspector.
            .environment(\.openURL, OpenURLAction { [references] url in
                if let path = GatewayFileLink.path(from: url) {
                    references.openInInspector(path)
                    return .handled
                }
                if WebLink.opensFromChat(url) { return .systemAction }
                blockedLink = Problem.linkBlocked(url)
                return .discarded
            })
            .alert(blockedLink?.headline ?? "", isPresented: Binding(get: { blockedLink != nil }, set: { if !$0 { blockedLink = nil } }),
                   presenting: blockedLink) { _ in
                Button("OK", role: .cancel) {}
            } message: { problem in
                Text(problem.explanation ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        if let compact = wholeReplySize, let reply = Self.wholeReply(
            text, compact: compact, vocabulary: references.vocabulary, build: { named in
                MarkdownCache.reply(for: text, compact: compact, scale: displayScale, named: named)
            }) {
            ReplyTextView(reply: reply, highlight: highlight)
        } else {
            blocks
        }
        #else
        if let compact = wholeReplySize {
            // Drawn a block at a time, as every reply is; the one text comes in only for a long
            // press on its words, built then (`ReplySelection`).
            let text = text, vocabulary = references.vocabulary, scale = displayScale
            let typeSize = typeSize, legibility = legibility
            blocks.modifier(ReplySelection(highlight: highlight) {
                Self.wholeReply(text, compact: compact, vocabulary: vocabulary) { named in
                    MarkdownCache.reply(
                        for: text, compact: compact, scale: scale, named: named, typeSize: typeSize, legibility: legibility)
                }
            })
        } else {
            blocks
        }
        #endif
    }

    @ViewBuilder
    private var blocks: some View {
        if caches {
            let document = MarkdownCache.document(for: text)
            MarkdownBlocksView(blocks: document.blocks, highlight: highlight, copySource: document)
        } else {
            MarkdownBlocksView(blocks: MarkdownCache.streamingBlocks(for: text), highlight: highlight)
        }
    }

    /// Whether the reply selects as one text once it has finished, and at which size (compact or
    /// not): while it streams, and where its words aren't selectable or aren't the reply's own
    /// type, it stays a block at a time. On iPhone and iPad that is a reply that can be quoted;
    /// with VoiceOver on it is read a block at a time, as before (`docs/chat.md` §3).
    private var wholeReplySize: Bool? {
        guard selectsWhole, caches, tone == .primary else { return nil }
        #if os(macOS)
        guard selectsText else { return nil }
        #else
        guard replyQuote != nil, !voiceOver else { return nil }
        #endif
        switch bodyFont {
        case Theme.Typography.message: return false
        case Theme.Typography.compactMessage: return true
        default: return nil
        }
    }

    /// The reply as one text, with the paragraphs that name a Bot or a file the chat knows drawn
    /// as a pill, in their own view.
    private static func wholeReply(
        _ text: String, compact: Bool, vocabulary: ReferenceVocabulary, build: (Set<Int>) -> ReplyText?
    ) -> ReplyText? {
        guard let reply = build([]) else { return nil }
        let named = Set(reply.units.indices.filter { index in
            guard case .paragraph(let inlines) = reply.units[index].content, InlineRenderer.mayName(inlines) else { return false }
            return InlineRenderer.attributed(inlines, vocabulary: vocabulary).runs
                .contains { $0[MessageReferenceAttribute.self] != nil }
        })
        return named.isEmpty ? reply : build(named)
    }
}

/// The spaces a reply's blocks keep. The Mac's one-text reply (`ReplyText`) lays its paragraphs out
/// with the same numbers, so both draw a reply alike (`docs/chat.md` §3).
nonisolated enum MarkdownSpacing {
    /// Between blocks, and between a list's items.
    static let block: CGFloat = 14
    static let item: CGFloat = 8
    /// A quote's bar, and the space after it.
    static let quoteBar: CGFloat = 3
    static let quoteGap: CGFloat = 12
    /// A list's leading padding, and the space between a marker and its words.
    static let listLeading: CGFloat = 2
    static let marker: CGFloat = 10
    /// A bullet's column, and a number's narrowest.
    static let bulletWidth: CGFloat = 12
    static let numberWidth: CGFloat = 18
    /// The space above and below a rule's line.
    static let rulePadding: CGFloat = 6

    static func headingTop(_ level: Int) -> CGFloat { level <= 2 ? 6 : 2 }
}

struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    /// The sentence being read aloud, by its top-level block.
    var highlight: SpokenSentence?
    /// Settled document used to resolve block-scoped copy slices (`docs/chat.md` §3).
    var copySource: MarkdownDocument?
    /// Structural path to this block list within `copySource`.
    var path = MarkdownBlockPath()
    @Environment(\.voiceOverLandingEnds) private var ends

    var body: some View {
        VStack(alignment: .leading, spacing: MarkdownSpacing.block) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                // Equatable: while a reply streams only the block still arriving redraws.
                MarkdownBlockView(
                    block: block,
                    sentence: highlight?.block == index ? highlight : nil,
                    copySource: copySource,
                    path: path.appending(.block(index))
                )
                    .equatable()
                    .modifier(SpokenTone(isDimmed: highlight.map { $0.block != index } ?? false))
                    // Only the last block can hold the row's last element (`docs/chat.md` §1).
                    .environment(\.voiceOverLandingEnds, ends && index == blocks.count - 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EnvironmentValues {
    /// Body font for Markdown paragraphs, lists and tables; headings scale independently.
    @Entry var markdownBodyFont: Font = Theme.Typography.message
    /// Off while the text streams: its code changes with every token, and each version kept
    /// would push finished replies out of `MarkdownCache`.
    @Entry var markdownCaches = true
}

/// While a reply is read aloud, the blocks not being read are lighter.
private struct SpokenTone: ViewModifier {
    let isDimmed: Bool

    func body(content: Content) -> some View {
        if isDimmed {
            content.foregroundStyle(Theme.secondaryText)
        } else {
            content
        }
    }
}

struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    /// The sentence of this block being read aloud: in a paragraph, it's ink and the rest lighter.
    var sentence: SpokenSentence?
    var copySource: MarkdownDocument?
    var path = MarkdownBlockPath()
    @Environment(\.markdownBodyFont) private var bodyFont

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.sentence == rhs.sentence
            && lhs.path == rhs.path && lhs.copySource?.source == rhs.copySource?.source
    }

    /// `text` with only `sentence` in ink (the gateway gives no word timings: a sentence at a time).
    static func lit(_ text: AttributedString, sentence: SpokenSentence?) -> AttributedString {
        guard let sentence, case .words = sentence.kind else { return text }
        // Inline code is drawn padded with thin spaces the spoken text doesn't have: find the
        // sentence without them, then map back.
        var plain = ""
        var places: [AttributedString.Index] = []
        var index = text.characters.startIndex
        while index < text.characters.endIndex {
            let character = text.characters[index]
            if character != "\u{202F}" {
                plain.append(character)
                places.append(index)
            }
            index = text.characters.index(after: index)
        }
        guard let found = plain.range(of: sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return text }
        let first = plain.distance(from: plain.startIndex, to: found.lowerBound)
        let last = plain.distance(from: plain.startIndex, to: found.upperBound) - 1
        guard first <= last, last < places.count else { return text }
        var lit = text
        lit.foregroundColor = Theme.secondaryText
        lit[places[first]..<text.characters.index(after: places[last])].foregroundColor = Theme.primaryText
        return lit
    }

    var body: some View {
        switch block {
        case .paragraph(let inlines):
            if let source = Self.standaloneImage(inlines) {
                MarkdownImage(source: source)
            } else if let card = ReplyCard(paragraph: inlines), Self.drawsAsCard(card) {
                // A file Hermes sends or a known service's link (`docs/chat.md` §3a).
                ReplyCardView(card: card)
            } else if InlineRenderer.mayName(inlines) {
                // Only a paragraph that can name a Bot or a file reads what the chat can name:
                // the others don't redraw when that changes, as the roster and the commands
                // arrive while a chat opens (every reply's every block did).
                NamingParagraph(inlines: inlines, sentence: sentence)
                    // One element either way: its text, or its pills read as one line.
                    .modifier(VoiceOverLandingTarget())
            } else {
                Self.paragraph(InlineRenderer.attributed(inlines), font: bodyFont, sentence: sentence)
                    // Where VoiceOver lands when reading back brings in a reply that ends here
                    // (`docs/chat.md` §1).
                    .modifier(VoiceOverLandingTarget())
            }

        case .heading(let level, let inlines):
            let text = InlineRenderer.attributed(inlines)
            Text(text)
                .font(Theme.Typography.heading(level))
                .padding(.top, MarkdownSpacing.headingTop(level))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .modifier(StreamingReveal(length: text.characters.count))
                .modifier(VoiceOverLandingTarget())

        case .codeBlock(let language, let code):
            FencedCode(language: language, code: code)
                .modifier(StreamingAppear())

        case .blockQuote(let blocks):
            HStack(alignment: .top, spacing: MarkdownSpacing.quoteGap) {
                Capsule()
                    .fill(Theme.hairline)
                    .frame(width: MarkdownSpacing.quoteBar)
                    .modifier(StreamingAppear())
                // Nested blocks by their own type, never type-erased: SwiftUI diffs them
                // like the top level instead of rebuilding the quote on every redraw.
                MarkdownBlocksView(blocks: blocks, copySource: copySource, path: path)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .modifier(BlockCopyAccessibility(document: copySource, path: path))

        case .list(let list):
            MarkdownListView(list: list, copySource: copySource, path: path)

        case .table(let table):
            MarkdownTableView(table: table)
                .modifier(StreamingAppear())

        case .thematicBreak:
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
                .padding(.vertical, MarkdownSpacing.rulePadding)
                .modifier(StreamingAppear())

        case .html(let raw):
            Text(raw)
                .font(Theme.Typography.code)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder
    static func paragraph(_ text: AttributedString, font: Font, sentence: SpokenSentence?, names: Bool = false) -> some View {
        if names, text.runs.contains(where: { $0[MessageReferenceAttribute.self] != nil }) {
            // Bots and files named in the reply are pills (`memberMessageMentions`).
            InlineFlow(attributed: text, font: font, size: font == Theme.Typography.message ? .message : .compact)
        } else {
            Text(lit(text, sentence: sentence))
                .font(font)
                .lineSpacing(Theme.Typography.messageLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(StreamingReveal(length: text.characters.count))
        }
    }

    /// A paragraph with an `@` in its words, drawn with the chat's Bots and files as pills.
    private struct NamingParagraph: View {
        let inlines: [MarkdownInline]
        let sentence: SpokenSentence?
        @Environment(\.markdownBodyFont) private var bodyFont
        @Environment(\.references) private var references

        var body: some View {
            MarkdownBlockView.paragraph(InlineRenderer.attributed(inlines, vocabulary: references.vocabulary), font: bodyFont, sentence: sentence, names: true)
        }
    }

    /// Files and service links become cards; a picture is `standaloneImage`'s.
    static func drawsAsCard(_ card: ReplyCard) -> Bool {
        if case .picture = card { return false }
        return true
    }

    /// A paragraph that is nothing but one image renders the image itself.
    static func standaloneImage(_ inlines: [MarkdownInline]) -> String? {
        let meaningful = inlines.filter {
            switch $0 {
            case .softBreak, .lineBreak: false
            case .text(let text): !text.trimmingCharacters(in: .whitespaces).isEmpty
            default: true
            }
        }
        guard meaningful.count == 1, case .image(let source?, _) = meaningful[0] else { return nil }
        return source
    }
}

/// While a reply streams, its newest words fade in along the line, a little behind the stream,
/// instead of appearing a chunk at a time. Only the drawing changes: the text takes its full
/// room at once, so following the reply and the scroll position never wait on the fade.
///
/// The fade moves with the redraws, never frame by frame (`StreamingFade`): a renderer that
/// animated changed every frame, and each change laid the whole chat out again.
private struct StreamingReveal: ViewModifier {
    let length: Int
    @Environment(\.markdownCaches) private var isSettled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the words last stopped coming. A new length ends the pause, so the words that arrive
    /// start the fade again in the same redraw, and what the pause drew stays drawn.
    @State private var pause = StreamingFade.Pause.none

    func body(content: Content) -> some View {
        // The swap from streaming to settled is instant: a reply settles inside an animated
        // hand-over, and with a fade its text faded out and back in as it finished.
        if isSettled || reduceMotion {
            content
                .transition(.identity)
        } else {
            content
                .textRenderer(RevealRenderer(edge: StreamingFade.Edge(count: length, pause: pause)))
                .task(id: length) { await finishFade() }
                .transition(.identity)
        }
    }

    /// The words stopped coming: the end of the fade goes in a few steps, at the stream's pace.
    private func finishFade() async {
        let length = length
        for step in 1...StreamingFade.restSteps {
            try? await Task.sleep(for: step == 1 ? StreamingFade.restDelay : StreamingFade.stepGap)
            guard !Task.isCancelled else { return }
            pause = pause.rested(count: length, step: step)
        }
    }
}

/// What isn't text in a streaming reply (a list's bullet, a code block, a table) fades in as it
/// arrives, with the words beside it, instead of popping in. Opacity only: nothing moves.
///
/// The fade goes in steps at the stream's pace (`StreamingFade.appearOpacity`), like the words'
/// fade: eased frame by frame, each block's fade redrew the whole chat on every frame.
private struct StreamingAppear: ViewModifier {
    @Environment(\.markdownCaches) private var isSettled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0

    func body(content: Content) -> some View {
        content
            .opacity(isSettled || reduceMotion ? 1 : StreamingFade.appearOpacity(step: step))
            .task {
                // A block the chat covered and showed again carries on from where it was, so
                // what already faded in never dims back. Under Reduce Motion it is whole at once,
                // in one write, so turning Reduce Motion off mid-reply leaves it drawn.
                guard !isSettled else { return }
                let start = StreamingFade.appearStart(from: step, reduceMotion: reduceMotion)
                if start != step { step = start }
                guard start < StreamingFade.appearSteps else { return }
                for next in (start + 1)...StreamingFade.appearSteps {
                    try? await Task.sleep(for: StreamingFade.stepGap)
                    guard !Task.isCancelled else { return }
                    step = next
                }
            }
    }
}

/// Draws the glyphs up to the fade's edge, fading in the `StreamingFade.length` glyphs behind it.
/// Not animatable: an animation would change it, and lay the chat out, every frame.
private nonisolated struct RevealRenderer: TextRenderer {
    var edge: StreamingFade.Edge

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var index = 0.0
        for line in layout {
            for run in line {
                let count = Double(run.count)
                defer { index += count }
                if edge.isWhole(before: index + count) {
                    context.draw(run)
                } else if index < edge.shown {
                    for (offset, slice) in run.enumerated() {
                        let opacity = edge.opacity(at: index + Double(offset))
                        guard opacity > 0 else { break }
                        var glyph = context
                        glyph.opacity = opacity
                        glyph.draw(slice)
                    }
                }
            }
        }
    }
}

private struct MarkdownListView: View {
    let list: MarkdownList
    var copySource: MarkdownDocument?
    var path = MarkdownBlockPath()
    @Environment(\.markdownBodyFont) private var bodyFont

    var body: some View {
        VStack(alignment: .leading, spacing: MarkdownSpacing.item) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                let itemPath = path.appending(.listItem(index))
                HStack(alignment: .firstTextBaseline, spacing: MarkdownSpacing.marker) {
                    marker(index: index, item: item)
                        .modifier(StreamingAppear())
                    MarkdownBlocksView(blocks: item.blocks, copySource: copySource, path: itemPath)
                        // Its marker reads first, so the last item's text ends the list
                        // (`docs/chat.md` §1).
                        .modifier(VoiceOverLandingEnds(isLast: index == list.items.count - 1))
                }
                .modifier(BlockCopyAccessibility(document: copySource, path: itemPath))
            }
        }
        .padding(.leading, MarkdownSpacing.listLeading)
    }

    @ViewBuilder
    private func marker(index: Int, item: MarkdownListItem) -> some View {
        if let checked = item.isChecked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(bodyFont)
                .foregroundStyle(checked ? Theme.primaryText : Theme.tertiaryText)
                .accessibilityLabel(checked ? Text("Done") : Text("Not done"))
        } else if list.isOrdered {
            Text("\(list.startIndex + index).")
                .font(bodyFont.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .frame(minWidth: MarkdownSpacing.numberWidth, alignment: .trailing)
        } else {
            Text("•")
                .font(bodyFont.weight(.bold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: MarkdownSpacing.bulletWidth)
        }
    }
}

private struct MarkdownTableView: View {
    let table: MarkdownTable
    @Environment(\.markdownBodyFont) private var bodyFont

    var body: some View {
        let grid = TableGrid(columns: table.columnCount, items: items)
        // Only a table wider than the reply scrolls: every scroll view in a long chat is work on
        // each frame of scrolling back past it (docs/chat.md §3).
        ViewThatFits(in: .horizontal) {
            grid
            ScrollView(.horizontal, showsIndicators: false) { grid }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The header row's cells, then each row's rule and cells, in `TableLayout`'s order.
    private var items: [TableItem] {
        var items = (0..<table.columnCount).map { cell(table.header[safe: $0] ?? [], column: $0, font: bodyFont.weight(.semibold)) }
        for row in table.rows {
            items.append(.rule)
            items += (0..<table.columnCount).map { cell(row[safe: $0] ?? [], column: $0, font: bodyFont) }
        }
        return items
    }

    private func cell(_ inlines: [MarkdownInline], column: Int, font: Font) -> TableItem {
        let alignment: Alignment = switch table.alignments[safe: column] ?? .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        return .cell(InlineRenderer.attributed(inlines), alignment, font)
    }
}

/// The table itself, built from its finished cells. Its rows come from a nonisolated builder: the
/// `ViewThatFits` around it may build them on SwiftUI's render thread, where a main-actor closure
/// traps.
private nonisolated struct TableGrid: View {
    let columns: Int
    let items: [TableItem]

    var body: some View {
        TableLayout(columns: columns) {
            ForEach(items.indices, id: \.self, content: item)
        }
        .surface(radius: 12)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private nonisolated func item(_ index: Int) -> TableItem { items[index] }
}

/// One of a table's cells, or the rule above a row.
private nonisolated enum TableItem: View {
    case cell(AttributedString, Alignment, Font)
    case rule

    var body: some View {
        switch self {
        case .cell(let text, let alignment, let font):
            Text(text)
                .font(font)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minWidth: 60, maxWidth: TableLayout.widest, alignment: alignment)
        case .rule:
            Divider()
        }
    }
}

/// A Markdown table's cells: the header row, then each row's rule and cells. Every cell is
/// measured once for its width (a column is as wide as its widest cell, 60 to 320 points) and
/// once at its column's width for its row's height. `Grid` measured every cell again and again to
/// share out its flexible columns: a reply's tables were a third of laying out a chat as it opened.
private nonisolated struct TableLayout: Layout {
    /// The widest a cell gets; wider text wraps.
    static let widest: CGFloat = 320
    let columns: Int

    struct Cache {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
        var rule: CGFloat = 0
    }

    /// Each row's rule (none for the header) and its cells, as subview indices.
    private func rows(in subviews: Subviews) -> [(rule: Int?, cells: Range<Int>)] {
        guard columns > 0, subviews.count >= columns else { return [] }
        var rows: [(Int?, Range<Int>)] = [(nil, 0..<columns)]
        var index = columns
        while index + 1 + columns <= subviews.count {
            rows.append((index, (index + 1)..<(index + 1 + columns)))
            index += 1 + columns
        }
        return rows
    }

    func makeCache(subviews: Subviews) -> Cache {
        let rows = rows(in: subviews)
        var widths = [CGFloat](repeating: 0, count: columns)
        var ideal = [CGSize](repeating: .zero, count: subviews.count)
        for row in rows {
            for (column, index) in row.cells.enumerated() {
                ideal[index] = subviews[index].sizeThatFits(.unspecified)
                widths[column] = max(widths[column], ideal[index].width)
            }
        }
        // A cell narrower than the widest a cell gets didn't wrap: its height is known. Only one at
        // the limit is measured again, wrapped.
        let heights = rows.map { row in
            row.cells.enumerated().map { column, index in
                ideal[index].width < Self.widest ? ideal[index].height
                    : subviews[index].sizeThatFits(ProposedViewSize(width: widths[column], height: nil)).height
            }.max() ?? 0
        }
        let total = widths.reduce(0, +)
        let rule = rows.dropFirst().first?.rule.map { subviews[$0].sizeThatFits(ProposedViewSize(width: total, height: nil)).height } ?? 0
        return Cache(widths: widths, heights: heights, rule: rule)
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let rules = cache.rule * CGFloat(max(0, cache.heights.count - 1))
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +) + rules)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let total = cache.widths.reduce(0, +)
        var y = bounds.minY
        for (row, layout) in rows(in: subviews).enumerated() where row < cache.heights.count {
            if let rule = layout.rule {
                subviews[rule].place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: total, height: cache.rule))
                y += cache.rule
            }
            var x = bounds.minX
            for (column, index) in layout.cells.enumerated() {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: cache.widths[column], height: cache.heights[row]))
                x += cache.widths[column]
            }
            y += cache.heights[row]
        }
    }

    // A table's edges are its own: the default answer measured every cell again.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? {
        nil
    }
}

/// A fenced block: its code, or, when the whole block is a copy of a widget this device holds (a
/// Bot repeating a routine's brief, whose widget fence the plugin turned into json), that widget.
/// The block's own JSON is never read into the store (`ReplySplitter.echoedWidget`).
private struct FencedCode: View {
    let language: String?
    let code: String

    @Environment(\.widgetHost) private var host

    var body: some View {
        if code.allSatisfy(\.isWhitespace) {
            // A fence with nothing in it draws nothing, never an empty frame.
            EmptyView()
        } else if let echo = ReplySplitter.echoedWidget(language: language, code: code),
                  let result = host?.store.result(echo.id), result.rev >= echo.rev {
            WidgetSlot(directive: WidgetDirective(id: echo.id))
        } else if let rich = RichBlock(language: language, code: code) {
            RichBlockView(block: rich)
        } else {
            CodeBlockView(language: language, code: code)
        }
    }
}

/// Images embedded in replies: inline `data:` URLs (generated images), remote URLs, or a picture
/// file on the gateway (`GatewayFileLink`, read through it). Inline and gateway images are decoded
/// and downsampled off the main thread, once, then fade in (docs/chat.md §3).
private struct MarkdownImage: View {
    let source: String

    @Environment(\.gatewayHosts) private var gatewayHosts
    @Environment(\.references) private var references
    @Environment(\.mediaViewer) private var viewer
    @Environment(\.mediaViewerNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var decoded: PlatformImage?
    @State private var failed = false
    /// The person asked for a picture from somewhere other than the gateway (`WebLink.isOnGateway`).
    @State private var fetches = false

    var body: some View {
        Group {
            if source.hasPrefix("data:image") {
                if let image = decoded {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFit()
                        .transition(.opacity)
                } else if failed {
                    Self.placeholder(Problem.inlinePicture(MediaUndecodable(), in: Problem.Context(place: .backend)).pictureNote)
                } else {
                    Theme.surface.frame(height: 160)
                }
            } else if let url = URL(string: source), WebLink.isWeb(url), !fetches, !WebLink.isOnGateway(url, gatewayHosts: gatewayHosts) {
                Button {
                    fetches = true
                } label: {
                    Label(String(localized: "Show Image from \(url.host() ?? "")"), systemImage: "photo")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .cardButton()
            } else if let url = URL(string: source), WebLink.loadsByItself(url) || (fetches && WebLink.isWeb(url)) {
                RemoteImage(url: url, transaction: Transaction(animation: .smooth(duration: 0.3))) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFit().transition(.opacity)
                    case .failure(let error): Self.placeholder(Problem.inlinePicture(error, host: url.host(), in: Problem.Context(place: .gateway)).pictureNote)
                    case .empty: Theme.surface.frame(height: 160)
                    }
                }
            } else if let path = gatewayPicture {
                GatewayFileImage(source: .path(path), fits: CGSize(width: 480, height: 480), transaction: Transaction(animation: .smooth(duration: 0.3))) { phase in
                    switch phase {
                    case .success(let image): opens(path, image.resizable().scaledToFit()).transition(.opacity)
                    case .failure(let note): Self.placeholder(note)
                    case .empty: Theme.surface.frame(height: 160)
                    }
                }
            } else {
                Self.placeholder(Problem.inlineBlocked().pictureNote)
            }
        }
        .frame(maxWidth: 480, maxHeight: 480, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .task(id: source) {
            guard source.hasPrefix("data:image"), decoded == nil else { return }
            let image = await FaceImageCache.prepare(dataURL: source, key: "markdown:\(source.hashValue)", maxPixelSize: 1440)
            withAnimation(.smooth(duration: 0.3)) {
                decoded = image
                failed = image == nil
            }
        }
    }

    /// A gateway picture opens in the full-screen viewer, where it can be zoomed, saved and
    /// shared (`docs/chat.md` §2). Without a window to open it over, it's only shown.
    @ViewBuilder
    private func opens(_ path: String, _ picture: some View) -> some View {
        if let viewer {
            Button {
                viewer.open(MediaViewerRequest(replyPicture: path, references: references, gatewayHosts: gatewayHosts),
                            reducesMotion: reduceMotion)
            } label: {
                picture.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(MediaTransitionSource(id: MediaViewerRequest.replyTransitionID(path), namespace: namespace))
            .accessibilityLabel((path as NSString).lastPathComponent)
            .accessibilityHint(Text("Opens the picture, to zoom, save or share it"))
            .accessibilityAddTraits(.isImage)
            .help(Text("Open \((path as NSString).lastPathComponent)"))
        } else {
            picture
        }
    }

    /// A picture that isn't shown says why in one line (`docs/errors.md` §10.2).
    private static func placeholder(_ note: String) -> some View {
        Label(note, systemImage: "photo")
            .font(.subheadline)
            .foregroundStyle(Theme.secondaryText)
            .accessibilityIdentifier("markdown.imageProblem")
    }

    /// A picture file on the gateway the image names: only a picture's extension, so a reply
    /// that names a log or an archive doesn't download it.
    private var gatewayPicture: String? {
        guard let path = GatewayFileLink.path(fromLink: source),
              TranscriptBuilder.pictureExtensions.contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return path
    }
}

// MARK: - Inline rendering

enum InlineRenderer {
    /// Builds an attributed string using presentation intents, so bold, italic and code
    /// adapt to whatever font the surrounding `Text` uses (body, heading, table cell). With a
    /// vocabulary, known `@handles` and `@file:` paths in plain runs carry
    /// ``MessageReferenceAttribute`` so the paragraph can draw them as pills.
    static func attributed(_ inlines: [MarkdownInline], vocabulary: ReferenceVocabulary? = nil) -> AttributedString {
        var result = AttributedString()
        for inline in inlines {
            result += render(inline, intent: [], vocabulary: vocabulary)
        }
        return result
    }

    /// Whether the words can name a Bot or a file (`@handle`, `@file:`): an `@` in a plain run,
    /// where `attributed(_:vocabulary:)` looks for them.
    static func mayName(_ inlines: [MarkdownInline]) -> Bool {
        inlines.contains { inline in
            switch inline {
            case .text(let text): text.containsBytes("@")
            case .emphasis(let children), .strong(let children), .strikethrough(let children): mayName(children)
            default: false
            }
        }
    }

    private static func render(_ inline: MarkdownInline, intent: InlinePresentationIntent, vocabulary: ReferenceVocabulary?) -> AttributedString {
        switch inline {
        case .text(let text):
            var run = AttributedString(text)
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            // References in plain runs only: never inside code or links.
            if let vocabulary {
                for reference in vocabulary.references(in: text) {
                    let lower = text.utf16.index(text.utf16.startIndex, offsetBy: reference.location)
                    let upper = text.utf16.index(lower, offsetBy: reference.length)
                    let start = run.index(run.startIndex, offsetByCharacters: text.distance(from: text.startIndex, to: lower))
                    let end = run.index(start, offsetByCharacters: text.distance(from: lower, to: upper))
                    run[start..<end][MessageReferenceAttribute.self] = reference
                }
            }
            return run
        case .emphasis(let children):
            return children.reduce(into: AttributedString()) { $0 += render($1, intent: intent.union(.emphasized), vocabulary: vocabulary) }
        case .strong(let children):
            return children.reduce(into: AttributedString()) { $0 += render($1, intent: intent.union(.stronglyEmphasized), vocabulary: vocabulary) }
        case .strikethrough(let children):
            return children.reduce(into: AttributedString()) { $0 += render($1, intent: intent.union(.strikethrough), vocabulary: vocabulary) }
        case .code(let code):
            // Narrow no-break spaces pad the tinted run without ever wrapping away from it.
            var run = AttributedString("\u{202F}\(code)\u{202F}")
            // Code is no language ("zxx"): a long path or name breaks where the line ends, without
            // a hyphen added to it that reads as part of the code.
            run.languageIdentifier = "zxx"
            run.font = Theme.Typography.inlineCode
            run.backgroundColor = Theme.surfaceRaised
            if intent.contains(.stronglyEmphasized) { run.font = Theme.Typography.inlineCode.bold() }
            // A whole path to a file on the gateway opens in the Inspector (`GatewayFileLink`),
            // underlined under the path only, not its padding.
            if let path = GatewayFileLink.path(fromCode: code), let url = GatewayFileLink.url(for: path) {
                run.link = url
                if let first = run.characters.indices.first, let last = run.characters.indices.last, first < last {
                    run[run.characters.index(after: first)..<last].underlineStyle = .single
                }
            }
            return run
        case .link(let destination, let children):
            var run = children.reduce(into: AttributedString()) { $0 += render($1, intent: intent, vocabulary: nil) }
            // The web and mail, and files on the gateway, read-only in the Inspector: a link
            // Hermes wrote may come from a page or email it read, so it never pairs a gateway,
            // installs a plugin, or opens a local file or another app.
            if let destination, let path = GatewayFileLink.path(fromLink: destination), let url = GatewayFileLink.url(for: path) {
                run.link = url
                run.underlineStyle = .single
            } else if let destination, let url = URL(string: destination), WebLink.opensFromChat(url) {
                run.link = url
                run.underlineStyle = .single
            }
            return run
        case .image(let source, let alt):
            var run = AttributedString(alt.isEmpty ? "Image" : alt)
            if let source, let url = URL(string: source), WebLink.isWeb(url) {
                run.link = url
                run.underlineStyle = .single
            }
            return run
        case .softBreak:
            return AttributedString(" ")
        case .lineBreak:
            return AttributedString("\n")
        }
    }
}

extension InlineRenderer {
    /// Plain text (not Markdown) with its web addresses as links (`AutoLink`), the ones
    /// `allowing` lets open (`WebLink`'s, unless the place is stricter).
    static func linked(_ text: String, allowing: (URL) -> Bool = WebLink.isWeb) -> AttributedString {
        var result = AttributedString(text)
        for match in AutoLink.matches(in: text) {
            guard let url = URL(string: match.destination), WebLink.isWeb(url), allowing(url) else { continue }
            let start = result.index(result.startIndex, offsetByCharacters: text.distance(from: text.startIndex, to: match.range.lowerBound))
            let end = result.index(start, offsetByCharacters: text.distance(from: match.range.lowerBound, to: match.range.upperBound))
            result[start..<end].link = url
            result[start..<end].underlineStyle = .single
        }
        return result
    }
}

extension Text {
    /// Plain text whose web addresses can be tapped (`InlineRenderer.linked`): a Bot's message
    /// in another chat, a widget's words. Where they open is up to the `openURL` around it.
    init(linking text: String) {
        self.init(linking: text, allowing: WebLink.isWeb)
    }

    /// A widget's words: only `https:` addresses, like a widget's own links
    /// (`docs/widgets.md` §3). A tap asks first (`WidgetCard`).
    init(widgetLinking text: String) {
        self.init(linking: text) { $0.scheme?.lowercased() == "https" }
    }

    /// Code, a path or what a command printed: no language ("zxx"), so a long line breaks where it
    /// ends without a hyphen added to it that reads as part of the code.
    init(code text: String) {
        var code = AttributedString(text)
        code.languageIdentifier = "zxx"
        self.init(code)
    }

    private init(linking text: String, allowing: (URL) -> Bool) {
        if AutoLink.matches(in: text).isEmpty {
            self.init(verbatim: text)
        } else {
            self.init(InlineRenderer.linked(text, allowing: allowing))
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Exposes named VoiceOver / assistive actions `"Copy Text"` and `"Copy Markdown"` on settled
/// quote blocks and list items (`docs/chat.md` §3).
private struct BlockCopyAccessibility: ViewModifier {
    let document: MarkdownDocument?
    let path: MarkdownBlockPath
    @Environment(\.blockCopy) private var blockCopy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled

    func body(content: Content) -> some View {
        // Keep validated slicing off the normal visual render path. When assistive technology is
        // active, validate through the cached slice so VoiceOver offers "Copy Markdown" strictly
        // when isolated Markdown is actually authorized.
        if accessibilityEnabled, let document, let slice = MarkdownCache.blockCopySlice(for: document, at: path) {
            let actions = slice.assistiveActions
            if actions.contains(.copyMarkdown) {
                content
                    .accessibilityAction(named: Text("Copy Text")) { performCopyText(slice) }
                    .accessibilityAction(named: Text("Copy Markdown")) { performCopyMarkdown(slice) }
            } else if actions.contains(.copyText) {
                content
                    .accessibilityAction(named: Text("Copy Text")) { performCopyText(slice) }
            } else {
                content
            }
        } else {
            content
        }
    }

    private func performCopyText(_ slice: BlockCopySlice) {
        guard let payload = slice.copyPayload(for: .copyText) else { return }
        if let blockCopy {
            blockCopy.copyText(slice, reduceMotion: reduceMotion)
        } else {
            Pasteboard.copy(payload.text)
            AccessibilityNotification.Announcement(String(localized: "Copied text")).post()
        }
    }

    private func performCopyMarkdown(_ slice: BlockCopySlice) {
        // Never post a success receipt or trigger .success feedback when Markdown is unavailable.
        guard let payload = slice.copyPayload(for: .copyMarkdown) else {
            let note = slice.fallback?.note ?? BlockCopySlice.Fallback.defaultNote
            AccessibilityNotification.Announcement(note).post()
            return
        }
        if let blockCopy {
            blockCopy.copyMarkdown(slice, reduceMotion: reduceMotion)
        } else {
            Pasteboard.copy(payload.text)
            AccessibilityNotification.Announcement(String(localized: "Copied Markdown")).post()
        }
    }
}

/// Text that can be selected in place, where `selectsText` allows.
private struct SelectableText: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// Markdown's words can be selected in place (off in the iPhone and iPad transcript, where a
    /// reply's menu has Select Text).
    @Entry var selectsText = true
    /// The gateway's own hosts (`BotConfiguration.hosts`): pictures from there show by themselves,
    /// any other waits for a tap (`WebLink.isOnGateway`). Empty where no gateway is known, so
    /// every picture waits.
    @Entry var gatewayHosts: Set<String> = []
}
