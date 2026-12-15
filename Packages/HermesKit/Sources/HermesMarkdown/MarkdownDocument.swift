import Foundation
import Markdown

/// A render-ready, value-typed Markdown tree.
///
/// Built with swift-markdown (cmark-gfm), then flattened into plain enums so
/// SwiftUI can diff it cheaply while a reply is still streaming in.
public struct MarkdownDocument: Hashable, Sendable {
    public var blocks: [MarkdownBlock]

    public init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }

    public init(parsing source: String) {
        let document = Document(parsing: DisplayMath.fencing(Self.boundedNesting(source)))
        self.blocks = Array(document.children).compactMap(MarkdownBlock.init(markup:))
    }

    /// Deepest block-quote nesting and longest run of emphasis or link marks kept as Markdown.
    static let maxQuoteDepth = 32
    static let maxMarkRun = 128

    /// The source with nesting no reply needs taken out, outside code fences: quote markers past
    /// `maxQuoteDepth` dropped, emphasis and bracket marks past `maxMarkRun` in a row escaped.
    /// Parsing and converting recurse once per level, so thousands of `>` or `*_` from an
    /// injected reply would otherwise run out of stack and stop the app (security scan F31).
    static func boundedNesting(_ source: String) -> String {
        guard source.utf8.count > maxQuoteDepth, mayNeedBounding(source) else { return source }
        return boundedNestingByLine(source)
    }

    /// `boundedNesting` without its quick look, line by line.
    static func boundedNestingByLine(_ source: String) -> String {
        var lines: [Substring] = []
        var changed = false
        var fence: Character?
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            if let marker = trimmed.first, marker == "`" || marker == "~", trimmed.prefix(3).allSatisfy({ $0 == marker }), trimmed.count >= 3 {
                fence = fence == nil ? marker : (fence == marker ? nil : fence)
                lines.append(line)
                continue
            }
            guard fence == nil else {
                lines.append(line)
                continue
            }
            var bounded = line
            let prefix = line.prefix { $0 == ">" || $0 == " " || $0 == "\t" }
            if prefix.count(where: { $0 == ">" }) > maxQuoteDepth {
                var markers = ""
                var depth = 0
                for character in prefix {
                    if character == ">" { depth += 1 }
                    if character != ">" || depth <= maxQuoteDepth { markers.append(character) }
                }
                bounded = Substring(markers) + line[prefix.endIndex...]
                changed = true
            }
            if let escaped = escapingLongMarkRuns(bounded) {
                bounded = escaped
                changed = true
            }
            lines.append(bounded)
        }
        return changed ? lines.joined(separator: "\n") : source
    }

    /// Whether any line has more than `maxQuoteDepth` `>` before its text or more than
    /// `maxMarkRun` of `*_~[` in a row, counted in bytes and code included. That finds every
    /// line `boundedNesting` changes, without the copy and the walk by character it takes, so a
    /// reply that needs nothing (nearly every one) is read once and returned as it is.
    static func mayNeedBounding(_ source: String) -> Bool {
        let found = source.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            var depth = 0
            var inPrefix = true
            var run = 0
            for byte in bytes {
                switch byte {
                case Byte.newline:
                    depth = 0
                    inPrefix = true
                    run = 0
                    continue
                case Byte.greaterThan where inPrefix:
                    depth += 1
                    if depth > maxQuoteDepth { return true }
                case Byte.space, Byte.tab:
                    break
                default:
                    inPrefix = false
                }
                switch byte {
                case Byte.asterisk, Byte.underscore, Byte.tilde, Byte.openBracket:
                    run += 1
                    if run > maxMarkRun { return true }
                default:
                    run = 0
                }
            }
            return false
        }
        return found ?? true
    }

    private static func escapingLongMarkRuns(_ line: Substring) -> Substring? {
        guard line.count > maxMarkRun else { return nil }
        var result = ""
        var run = 0
        var changed = false
        for character in line {
            if "*_~[".contains(character) {
                run += 1
                if run > maxMarkRun {
                    result.append("\\")
                    changed = true
                }
            } else {
                run = 0
            }
            result.append(character)
        }
        return changed ? Substring(result) : nil
    }

    public var isEmpty: Bool { blocks.isEmpty }

    /// Where text still arriving can be cut so that its two halves parse to the same blocks as
    /// the whole: after a blank line outside a code fence, before a line that can't belong to
    /// what came before. Most can't, since a blank line ends a paragraph, a quote, a table and an
    /// HTML block. What can: an indented line (a list item's next paragraph, indented code), a
    /// list item after a list (it joins that list and loosens it), `[` (a reference definition
    /// applies to the whole reply) and `<` (some HTML runs past blank lines). A setext underline
    /// never follows a blank line, so it can't reach back over a cut. The latest such place;
    /// `nil` when there is none.
    public static func streamingCut(in text: String) -> String.Index? {
        var stream = Stream()
        _ = stream.blocks(for: text, parsingTail: false)
        guard stream.cut > 0 else { return nil }
        return text.utf8.index(text.utf8.startIndex, offsetBy: stream.cut)
    }

    /// A reply still arriving, parsed as it grows. While it streams only what follows its last
    /// safe cut (`streamingCut`) changes, so what precedes it is parsed once and kept, and the
    /// search for the next cut picks up where the last one stopped: each redraw costs about
    /// the paragraph still arriving, not the whole reply. The blocks are the same as a parse of
    /// the whole text.
    public struct Stream: Sendable {
        /// The text last read. Everything this stream knows is about its first `known` bytes.
        private var text = ""
        private var known = 0
        /// The blocks of `text`'s first `cut` bytes, which end at a safe cut.
        private var head: [MarkdownBlock] = []
        fileprivate private(set) var cut = 0
        /// The end of the bytes after the cut that decided it is safe: a text that has others
        /// there (a list item where a paragraph began) can't keep the cut.
        private var decided = 0
        /// Where the search for blank lines resumes.
        private var scanned = 0
        /// The ``` marks found (without overlaps) before `fenceSearch`, where that search resumes.
        private var fences = 0
        private var fenceSearch = 0
        /// Whether a "~~~" came before `scanned`: no cut after it is safe.
        private var sawTilde = false
        /// The whole lines before `lineSearch` have been read for what they open: a list
        /// (`inList`, until a line after a blank line starts at the margin with something else)
        /// or an HTML block that blank lines don't end (`sawRawHTML`: no cut after it is safe).
        private var lineSearch = 0
        private var inList = false
        private var afterBlank = true
        private var sawRawHTML = false
        /// Whether a line before `definitionSearch`, or the line being written, defines a link
        /// reference. A definition applies to links before it too, so a reply with one is
        /// parsed whole.
        private var definitionSearch = 0
        private var sawDefinition = false
        /// The code fence open before `definitionSearch`, its mark and length. A label left open
        /// in code (a JSON array's `[`) defines nothing.
        private var definitionFence: (mark: UInt8, length: Int)?

        public init() {}

        /// Whether `text` keeps the part of the last text this stream has already parsed.
        public func continues(_ text: String) -> Bool {
            Self.sharePrefix(text, self.text, bytes: decided)
        }

        /// How much of the text this stream has parsed for good, in UTF-8 bytes.
        public var parsedLength: Int { cut }

        /// The blocks of `text`. A text that doesn't keep the part already parsed starts over.
        public mutating func blocks(for text: String) -> [MarkdownBlock] {
            blocks(for: text, parsingTail: true)
        }

        fileprivate mutating func blocks(for text: String, parsingTail: Bool) -> [MarkdownBlock] {
            var text = text
            text.makeContiguousUTF8()
            if !Self.sharePrefix(text, self.text, bytes: decided) {
                self = Stream()
            } else if !Self.sharePrefix(text, self.text, bytes: known) {
                // The end changed (a marker held back): the search starts again at the cut, where
                // every fence, list and HTML block is closed and nothing was defined.
                scanned = cut
                fenceSearch = cut
                fences = 0
                sawTilde = false
                lineSearch = cut
                inList = false
                afterBlank = true
                sawRawHTML = false
                definitionSearch = cut
                sawDefinition = false
                definitionFence = nil
            }
            self.text = text
            let next = text.utf8.withContiguousStorageIfAvailable { advance(over: $0) } ?? nil
            if sawDefinition {
                head = []
                cut = 0
                decided = 0
            } else if let next, next.cut > cut {
                head += MarkdownDocument(parsing: Self.slice(text, cut, next.cut)).blocks
                cut = next.cut
                decided = next.decided
            }
            guard parsingTail else { return head }
            let tail = Self.slice(text, cut, text.utf8.count)
            return tail.isEmpty ? head : head + MarkdownDocument(parsing: tail).blocks
        }

        private var stopped: Bool { sawTilde || sawRawHTML || sawDefinition }

        /// Looks for blank lines past `scanned` and answers the latest safe cut among them, with the
        /// end of the bytes that made it safe.
        private mutating func advance(over bytes: UnsafeBufferPointer<UInt8>) -> (cut: Int, decided: Int)? {
            findDefinitions(in: bytes)
            known = bytes.count
            var latest: (cut: Int, decided: Int)?
            var index = scanned
            while !stopped, index + 1 < bytes.count {
                guard bytes[index] == Byte.newline, bytes[index + 1] == Byte.newline else {
                    index += 1
                    continue
                }
                var start = index + 2
                while start < bytes.count, bytes[start] == Byte.newline { start += 1 }
                // Not decided until the line after the gap has begun.
                guard start < bytes.count else { break }
                countMarks(in: bytes, upTo: index)
                readLines(in: bytes, upTo: start)
                guard !stopped else { break }
                if fences % 2 == 0 {
                    guard let decision = lead(in: bytes, at: start) else { break }
                    if let decided = decision { latest = (start, decided) }
                }
                index = start
            }
            scanned = min(index, bytes.count)
            return latest
        }

        /// Whether the line at `start`, after a blank line, can begin a part parsed on its own:
        /// the end of the bytes that decided it when it can, `.some(nil)` when it can't, and `nil`
        /// while the text ends before that's decided.
        private func lead(in bytes: UnsafeBufferPointer<UInt8>, at start: Int) -> Int?? {
            switch bytes[start] {
            case Byte.space, Byte.tab, Byte.carriageReturn, Byte.openBracket, Byte.lessThan:
                return .some(nil)
            default:
                guard inList else { return start + 1 }
                switch Self.listMarker(in: bytes, at: start) {
                case .item: return .some(nil)
                case .other(let end): return end
                case .undecided: return nil
                }
            }
        }

        /// Counts ``` (greedily, as `countBytes` does) and looks for "~~~" in what precedes `end`.
        private mutating func countMarks(in bytes: UnsafeBufferPointer<UInt8>, upTo end: Int) {
            guard let base = bytes.baseAddress, fenceSearch < end else { return }
            let tick = Array("```".utf8)
            let tilde = Array("~~~".utf8)
            if memmem(base + fenceSearch, end - fenceSearch, tilde, 3) != nil { sawTilde = true }
            var start = fenceSearch
            while start + 3 <= end, let hit = memmem(base + start, end - start, tick, 3) {
                fences += 1
                start = UnsafeRawPointer(base).distance(to: hit) + 3
            }
            // A mark can't straddle `end`, which is a newline: the search resumes there.
            fenceSearch = max(start, end)
        }

        /// Reads the whole lines from `lineSearch` to `end`, a line's start, for the lists and
        /// HTML blocks they open. Lines in code count too, which only costs a cut.
        private mutating func readLines(in bytes: UnsafeBufferPointer<UInt8>, upTo end: Int) {
            var lineStart = lineSearch
            while lineStart < end {
                let lineEnd = Self.lineEnd(in: bytes, from: lineStart)
                var first = lineStart
                var indent = 0
                while first < lineEnd, Byte.isSpace(bytes[first]) {
                    indent += bytes[first] == Byte.tab ? 4 : 1
                    first += 1
                }
                if first == lineEnd || (bytes[first] == Byte.carriageReturn && first + 1 == lineEnd) {
                    afterBlank = true
                } else {
                    if case .other = Self.listMarker(in: bytes, at: first) {
                        // Only a line at the margin after a blank line ends a list.
                        if afterBlank, indent == 0 { inList = false }
                    } else {
                        inList = true
                    }
                    if indent <= 3, Self.opensRawHTML(in: bytes, at: first, before: lineEnd) { sawRawHTML = true }
                    afterBlank = false
                }
                lineStart = lineEnd + 1
            }
            lineSearch = max(lineSearch, end)
        }

        /// Looks for link reference definitions (`[id]: …`, footnotes too) in the lines from
        /// `definitionSearch` on. The last line is read again next time, until it's whole.
        private mutating func findDefinitions(in bytes: UnsafeBufferPointer<UInt8>) {
            var lineStart = definitionSearch
            while !sawDefinition, lineStart < bytes.count {
                let lineEnd = Self.lineEnd(in: bytes, from: lineStart)
                let whole = lineEnd < bytes.count
                let inCode = definitionFence != nil
                if whole { readFence(in: bytes, from: lineStart, to: lineEnd) }
                if Self.definesReference(in: bytes, from: lineStart, to: lineEnd, whole: whole && !inCode) {
                    sawDefinition = true
                }
                guard lineEnd < bytes.count else { break }
                lineStart = lineEnd + 1
            }
            definitionSearch = lineStart
        }

        /// Follows the code fences (``` or ~~~, past quote marks, indentation and a list item's
        /// marker) a whole line opens or closes. It doesn't see a quote or a list item end a
        /// fence, which at worst leaves a wrapped label in prose unflagged; `]:` is looked for
        /// in code too.
        private mutating func readFence(in bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) {
            let first = Self.contentStart(in: bytes, from: start, to: end)
            guard first < end, bytes[first] == Byte.backtick || bytes[first] == Byte.tilde else { return }
            let mark = bytes[first]
            var index = first
            while index < end, bytes[index] == mark { index += 1 }
            let length = index - first
            guard length >= 3 else { return }
            let rest = UnsafeBufferPointer(rebasing: bytes[index..<end])
            if let open = definitionFence {
                if mark == open.mark, length >= open.length,
                   rest.allSatisfy({ Byte.isSpace($0) || $0 == Byte.carriageReturn }) {
                    definitionFence = nil
                }
            } else if mark == Byte.tilde || !rest.contains(Byte.backtick) {
                // A backtick fence's info string has no backtick: "```a``` b" is inline code.
                definitionFence = (mark, length)
            }
        }

        private enum Marker {
            /// A list item's marker, followed by a space, a tab or the line's end.
            case item
            /// Something else, decided by the bytes before `end`.
            case other(end: Int)
            /// The text ends before it's decided.
            case undecided
        }

        /// Whether a list item's marker (`-`, `*`, `+`, or up to nine digits and `.` or `)`)
        /// starts at `start`.
        private static func listMarker(in bytes: UnsafeBufferPointer<UInt8>, at start: Int) -> Marker {
            var end = start
            switch bytes[start] {
            case Byte.dash, Byte.asterisk, Byte.plus:
                end += 1
            case Byte.zero...Byte.nine:
                while end < bytes.count, end - start < 10, (Byte.zero...Byte.nine).contains(bytes[end]) { end += 1 }
                guard end < bytes.count else { return .undecided }
                guard end - start <= 9, bytes[end] == Byte.period || bytes[end] == Byte.closeParen else {
                    return .other(end: end + 1)
                }
                end += 1
            default:
                return .other(end: start + 1)
            }
            guard end < bytes.count else { return .undecided }
            switch bytes[end] {
            case Byte.space, Byte.tab, Byte.newline, Byte.carriageReturn: return .item
            default: return .other(end: end + 1)
            }
        }

        /// Whether the line opens an HTML block that only its closing mark ends, blank lines
        /// or not: `<!--`, `<?`, `<!X`, `<![CDATA[`, or `<script`, `<pre`, `<style`, `<textarea`.
        private static func opensRawHTML(in bytes: UnsafeBufferPointer<UInt8>, at start: Int, before end: Int) -> Bool {
            guard start + 1 < end, bytes[start] == Byte.lessThan else { return false }
            if bytes[start + 1] == Byte.exclamation || bytes[start + 1] == Byte.question { return true }
            for tag in rawTags where start + 1 + tag.count <= end {
                if tag.indices.allSatisfy({ bytes[start + 1 + $0] | 0x20 == tag[$0] }) { return true }
            }
            return false
        }

        private static let rawTags: [[UInt8]] = ["script", "pre", "style", "textarea"].map { Array($0.utf8) }

        /// Whether the line, past quote marks, indentation and a list item's marker, starts with
        /// `[` and has `]:` after it, or, once the line is `whole`, leaves that `[` open: a label
        /// can wrap onto the next line (`[foo` then `bar]: …`). A line still being written isn't
        /// judged on an open `[` yet, so a link on its way to `](…)` doesn't stop the cuts.
        private static func definesReference(
            in bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int, whole: Bool
        ) -> Bool {
            let index = contentStart(in: bytes, from: start, to: end)
            guard index < end, bytes[index] == Byte.openBracket else { return false }
            // A label ends at its first `]` that isn't escaped.
            var open = true
            var escaped = false
            var close = index + 1
            while close < end {
                if bytes[close] == Byte.closeBracket {
                    if close + 1 < end, bytes[close + 1] == Byte.colon { return true }
                    if !escaped { open = false }
                }
                escaped = !escaped && bytes[close] == Byte.backslash
                close += 1
            }
            return whole && open
        }

        /// Where the line's content starts, past quote marks, indentation and a list item's marker.
        private static func contentStart(in bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Int {
            var index = start
            while index < end, Byte.isSpace(bytes[index]) || bytes[index] == Byte.greaterThan { index += 1 }
            if index < end, case .item = listMarker(in: bytes, at: index) {
                while index < end, !Byte.isSpace(bytes[index]), bytes[index] != Byte.carriageReturn { index += 1 }
                while index < end, Byte.isSpace(bytes[index]) { index += 1 }
            }
            return index
        }

        /// The offset of the next newline from `start`, or the text's end.
        private static func lineEnd(in bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
            guard let base = bytes.baseAddress, start < bytes.count,
                  let hit = memchr(base + start, Int32(Byte.newline), bytes.count - start) else { return bytes.count }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
        }

        private static func slice(_ text: String, _ from: Int, _ to: Int) -> String {
            text.utf8Slice(from, to)
        }

        private static func sharePrefix(_ a: String, _ b: String, bytes count: Int) -> Bool {
            a.sharesPrefix(with: b, bytes: count)
        }
    }
}

/// The ASCII bytes the stream reads.
private enum Byte {
    static let tab = UInt8(ascii: "\t")
    static let newline = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")
    static let space = UInt8(ascii: " ")
    static let exclamation = UInt8(ascii: "!")
    static let closeParen = UInt8(ascii: ")")
    static let asterisk = UInt8(ascii: "*")
    static let plus = UInt8(ascii: "+")
    static let dash = UInt8(ascii: "-")
    static let period = UInt8(ascii: ".")
    static let zero = UInt8(ascii: "0")
    static let nine = UInt8(ascii: "9")
    static let colon = UInt8(ascii: ":")
    static let lessThan = UInt8(ascii: "<")
    static let greaterThan = UInt8(ascii: ">")
    static let question = UInt8(ascii: "?")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let backslash = UInt8(ascii: "\\")
    static let underscore = UInt8(ascii: "_")
    static let tilde = UInt8(ascii: "~")
    static let backtick = UInt8(ascii: "`")

    static func isSpace(_ byte: UInt8) -> Bool { byte == space || byte == tab }
}

public enum MarkdownBlock: Hashable, Sendable {
    case paragraph([MarkdownInline])
    case heading(level: Int, content: [MarkdownInline])
    case codeBlock(language: String?, code: String)
    case blockQuote([MarkdownBlock])
    case list(MarkdownList)
    case table(MarkdownTable)
    case thematicBreak
    case html(String)
}

public struct MarkdownList: Hashable, Sendable {
    public var isOrdered: Bool
    public var startIndex: Int
    public var items: [MarkdownListItem]

    public init(isOrdered: Bool, startIndex: Int, items: [MarkdownListItem]) {
        self.isOrdered = isOrdered
        self.startIndex = startIndex
        self.items = items
    }
}

public struct MarkdownListItem: Hashable, Sendable {
    /// `nil` for a plain item, `true`/`false` for a GFM task item.
    public var isChecked: Bool?
    public var blocks: [MarkdownBlock]

    public init(isChecked: Bool?, blocks: [MarkdownBlock]) {
        self.isChecked = isChecked
        self.blocks = blocks
    }
}

public struct MarkdownTable: Hashable, Sendable {
    public enum Alignment: Hashable, Sendable { case leading, center, trailing }

    public var alignments: [Alignment]
    public var header: [[MarkdownInline]]
    public var rows: [[[MarkdownInline]]]

    public init(alignments: [Alignment], header: [[MarkdownInline]], rows: [[[MarkdownInline]]]) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }

    public var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }
}

public enum MarkdownInline: Hashable, Sendable {
    case text(String)
    case emphasis([MarkdownInline])
    case strong([MarkdownInline])
    case strikethrough([MarkdownInline])
    case code(String)
    case link(destination: String?, content: [MarkdownInline])
    case image(source: String?, alt: String)
    case softBreak
    case lineBreak

    /// The text a reader would copy, without any formatting.
    public var plainText: String {
        switch self {
        case .text(let text), .code(let text): text
        case .emphasis(let content), .strong(let content), .strikethrough(let content), .link(_, let content):
            content.map(\.plainText).joined()
        case .image(_, let alt): alt
        case .softBreak: " "
        case .lineBreak: "\n"
        }
    }
}

// MARK: - Conversion from swift-markdown

extension MarkdownBlock {
    init?(markup: any Markup) {
        switch markup {
        case let paragraph as Paragraph:
            let inlines = MarkdownInline.convert(paragraph.children)
            // An SVG written on one line inside other text arrives as inline HTML in a paragraph
            // of its own; it's drawn like one written as a block (docs/chat.md §3a).
            if paragraph.children.contains(where: { $0 is InlineHTML }),
               case let text = inlines.map(\.plainText).joined(), RichBlock.isInlineSVG(text) {
                self = .codeBlock(language: "svg", code: text.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                self = .paragraph(inlines)
            }
        case let heading as Heading:
            self = .heading(level: heading.level, content: MarkdownInline.convert(heading.children))
        case let code as CodeBlock:
            let language = code.language?.trimmingCharacters(in: .whitespaces)
            var source = code.code
            if source.hasSuffix("\n") { source.removeLast() }
            self = .codeBlock(language: (language?.isEmpty ?? true) ? nil : language, code: source)
        case let quote as BlockQuote:
            self = .blockQuote(Array(quote.children).compactMap(MarkdownBlock.init(markup:)))
        case let list as OrderedList:
            self = .list(MarkdownList(
                isOrdered: true,
                startIndex: Int(list.startIndex),
                items: Array(list.listItems).map(MarkdownListItem.init(item:))
            ))
        case let list as UnorderedList:
            self = .list(MarkdownList(
                isOrdered: false,
                startIndex: 1,
                items: Array(list.listItems).map(MarkdownListItem.init(item:))
            ))
        case let table as Markdown.Table:
            self = .table(MarkdownTable(table: table))
        case is ThematicBreak:
            self = .thematicBreak
        case let html as HTMLBlock:
            let raw = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            // A small picture written straight into the reply is drawn like an ```svg block.
            self = RichBlock.isInlineSVG(raw) ? .codeBlock(language: "svg", code: raw) : .html(raw)
        default:
            return nil
        }
    }
}

extension MarkdownListItem {
    init(item: ListItem) {
        let checked: Bool? = switch item.checkbox {
        case .checked: true
        case .unchecked: false
        case nil: nil
        }
        self.init(isChecked: checked, blocks: Array(item.children).compactMap(MarkdownBlock.init(markup:)))
    }
}

extension MarkdownTable {
    init(table: Markdown.Table) {
        let alignments: [Alignment] = table.columnAlignments.map {
            switch $0 {
            case .center: .center
            case .right: .trailing
            case .left, nil: .leading
            }
        }
        let header: [[MarkdownInline]] = Array(table.head.cells).map { MarkdownInline.convert($0.children) }
        let rows: [[[MarkdownInline]]] = Array(table.body.rows).map { row in
            Array(row.cells).map { MarkdownInline.convert($0.children) }
        }
        let width = max(header.count, rows.map(\.count).max() ?? 0)
        self.init(
            alignments: alignments + Array(repeating: .leading, count: max(0, width - alignments.count)),
            header: header,
            rows: rows
        )
    }
}

extension MarkdownInline {
    /// - Parameter linking: web addresses in the plain text become links (`AutoLink`); off for
    ///   a link's own words.
    static func convert(_ children: some Sequence<any Markup>, linking: Bool = true) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        for child in children {
            guard let inline = MarkdownInline(markup: child, linking: linking) else { continue }
            // Merge adjacent text runs so the renderer builds fewer attributed runs.
            if case .text(let next) = inline, case .text(let previous)? = result.last {
                result[result.count - 1] = .text(previous + next)
            } else {
                result.append(inline)
            }
        }
        return linking ? autolinked(result) : result
    }

    init?(markup: any Markup, linking: Bool = true) {
        switch markup {
        case let text as Markdown.Text:
            self = .text(text.string)
        case let emphasis as Emphasis:
            self = .emphasis(Self.convert(emphasis.children, linking: linking))
        case let strong as Strong:
            self = .strong(Self.convert(strong.children, linking: linking))
        case let strike as Strikethrough:
            self = .strikethrough(Self.convert(strike.children, linking: linking))
        case let code as InlineCode:
            self = .code(code.code)
        case let link as Markdown.Link:
            self = .link(destination: link.destination, content: Self.convert(link.children, linking: false))
        case let image as Markdown.Image:
            self = .image(source: image.source, alt: image.plainText)
        case is SoftBreak:
            self = .softBreak
        case is LineBreak:
            self = .lineBreak
        case let html as InlineHTML:
            // Hermes replies are text; show stray tags literally rather than dropping words.
            self = .text(html.rawHTML)
        case let symbol as SymbolLink:
            self = .code(symbol.destination ?? "")
        default:
            let text = markup.format()
            guard !text.isEmpty else { return nil }
            self = .text(text)
        }
    }
}
