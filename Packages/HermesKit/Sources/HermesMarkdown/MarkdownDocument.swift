import Foundation
import Markdown

/// A render-ready, value-typed Markdown tree.
///
/// Built with swift-markdown (cmark-gfm), then flattened into plain enums so
/// SwiftUI can diff it cheaply while a reply is still streaming in.
public struct MarkdownDocument: Hashable, Sendable {
    public var blocks: [MarkdownBlock]
    /// The original Markdown text this document was parsed from, when available.
    /// Kept so block-scoped copy can extract exact raw Markdown slices on demand (`docs/chat.md` §3).
    public var source: String?
    /// Pre-indexed `swift-markdown` source spans for quote blocks and list items, built once during
    /// `init(parsing:)` so resolving slices for N list items never reparses the document per item.
    private let copyIndex: BlockCopyIndex?

    public init(blocks: [MarkdownBlock], source: String? = nil) {
        self.blocks = blocks
        self.source = source
        self.copyIndex = nil
    }

    public init(parsing source: String) {
        let preprocessed = Self.preprocess(source)
        let document = Document(parsing: preprocessed.text)
        let built = Self.buildBlocksAndCopyIndex(
            document: document, preprocessed: preprocessed.text, transformedLines: preprocessed.transformedLines
        )
        self.blocks = built.blocks
        self.source = source
        self.copyIndex = built.copyIndex
    }

    private static func preprocess(_ source: String) -> (text: String, transformedLines: IndexSet) {
        let bounded = Self.boundedNestingTrackingLines(source)
        return DisplayMath.fencingTrackingLines(bounded.text, transformed: bounded.transformedLines)
    }

    public static func == (lhs: MarkdownDocument, rhs: MarkdownDocument) -> Bool {
        lhs.blocks == rhs.blocks && lhs.source == rhs.source
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(blocks)
        hasher.combine(source)
    }

    /// Deepest block-quote nesting and longest run of emphasis or link marks kept as Markdown.
    static let maxQuoteDepth = 32
    static let maxMarkRun = 128

    /// One line of Markdown source split on cmark-gfm's line boundaries (`\r\n`, `\n`, `\r`),
    /// preserving the original line ending for multiline block copy slices.
    struct SourceLine: Sendable {
        let content: Substring
        let separator: Substring
    }

    static func splitSourceLines(_ source: String) -> [SourceLine] {
        var result: [SourceLine] = []
        let utf8 = source.utf8
        var lineStart = utf8.startIndex
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte == Byte.carriageReturn {
                let next = utf8.index(after: index)
                if next < utf8.endIndex, utf8[next] == Byte.newline {
                    let after = utf8.index(after: next)
                    result.append(SourceLine(content: source[lineStart..<index], separator: source[index..<after]))
                    lineStart = after
                    index = after
                } else {
                    result.append(SourceLine(content: source[lineStart..<index], separator: source[index..<next]))
                    lineStart = next
                    index = next
                }
            } else if byte == Byte.newline {
                let next = utf8.index(after: index)
                result.append(SourceLine(content: source[lineStart..<index], separator: source[index..<next]))
                lineStart = next
                index = next
            } else {
                index = utf8.index(after: index)
            }
        }
        result.append(SourceLine(content: source[lineStart..<utf8.endIndex], separator: source[utf8.endIndex..<utf8.endIndex]))
        return result
    }

    /// The source with nesting no reply needs taken out, outside code fences: quote markers past
    /// `maxQuoteDepth` dropped, emphasis and bracket marks past `maxMarkRun` in a row escaped.
    /// Parsing and converting recurse once per level, so thousands of `>` or `*_` from an
    /// injected reply would otherwise run out of stack and stop the app (security scan F31).
    static func boundedNesting(_ source: String) -> String {
        boundedNestingTrackingLines(source).text
    }

    static func boundedNestingTrackingLines(_ source: String) -> (text: String, transformedLines: IndexSet) {
        guard source.utf8.count > maxQuoteDepth, mayNeedBounding(source) else { return (source, IndexSet()) }
        return boundedNestingByLineTrackingLines(source)
    }

    /// `boundedNesting` without its quick look, line by line.
    static func boundedNestingByLine(_ source: String) -> String {
        boundedNestingByLineTrackingLines(source).text
    }

    static func boundedNestingByLineTrackingLines(_ source: String) -> (text: String, transformedLines: IndexSet) {
        let sourceLines = splitSourceLines(source)
        var output: [(content: Substring, separator: Substring)] = []
        output.reserveCapacity(sourceLines.count)
        var transformed = IndexSet()
        var fence: Character?
        for (lineIndex, entry) in sourceLines.enumerated() {
            let line = entry.content
            let trimmed = line.drop { $0 == " " }
            if let marker = trimmed.first, marker == "`" || marker == "~", trimmed.prefix(3).allSatisfy({ $0 == marker }), trimmed.count >= 3 {
                fence = fence == nil ? marker : (fence == marker ? nil : fence)
                output.append((line, entry.separator))
                continue
            }
            guard fence == nil else {
                output.append((line, entry.separator))
                continue
            }
            var bounded = line
            var lineChanged = false
            let prefix = line.prefix { $0 == ">" || $0 == " " || $0 == "\t" }
            if prefix.count(where: { $0 == ">" }) > maxQuoteDepth {
                var markers = ""
                var depth = 0
                for character in prefix {
                    if character == ">" { depth += 1 }
                    if character != ">" || depth <= maxQuoteDepth { markers.append(character) }
                }
                bounded = Substring(markers) + line[prefix.endIndex...]
                lineChanged = true
            }
            if let escaped = escapingLongMarkRuns(bounded) {
                bounded = escaped
                lineChanged = true
            }
            if lineChanged {
                transformed.insert(lineIndex)
            }
            output.append((bounded, entry.separator))
        }
        guard !transformed.isEmpty else { return (source, IndexSet()) }
        var joined = ""
        joined.reserveCapacity(source.utf8.count)
        for part in output {
            joined += part.content
            joined += part.separator
        }
        return (joined, transformed)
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
                case Byte.newline, Byte.carriageReturn:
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

// MARK: - Block-scoped quote and list copy

/// Locates a block or list item inside a `MarkdownDocument` (`docs/chat.md` §3).
public struct MarkdownBlockPath: Hashable, Sendable {
    public enum Step: Hashable, Sendable {
        /// A block at `index` inside the document, a block quote or a list item.
        case block(Int)
        /// A list item at `index` inside a `MarkdownList`.
        case listItem(Int)
    }

    public var steps: [Step]

    public init(_ steps: [Step] = []) {
        self.steps = steps
    }

    public func appending(_ step: Step) -> MarkdownBlockPath {
        MarkdownBlockPath(steps + [step])
    }
}

/// A single quote block or list item resolved for block-scoped copy (`docs/chat.md` §3).
public struct BlockCopySlice: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case blockQuote
        case listItem(marker: ReplyPlainText.Unit.Marker)
    }

    /// Why an exact authorized Markdown source slice is unavailable and Copy Markdown is withheld.
    public enum FallbackReason: Hashable, Sendable {
        /// The selection covers only part of a block or spans multiple blocks.
        case partialSelection
        /// The document has no raw Markdown source (for example, built directly from blocks).
        case missingSource
        /// The reply is still streaming, so the block's Markdown may be incomplete.
        case streaming
        /// The block's raw Markdown could not be isolated faithfully (for example, it depends on an
        /// external link reference definition or preprocessed math/nesting transform).
        case sourceUnavailable
        /// The targeted block is not a copyable quote block or list item.
        case unsupportedBlock
    }

    /// Explicit fallback metadata shown when `markdown` is `nil` (`blockCopyMenuPartialFallback`).
    public struct Fallback: Hashable, Sendable {
        public static let defaultNote = "Markdown unavailable for partial block."

        public var reason: FallbackReason
        public var note: String

        public init(reason: FallbackReason, note: String = Self.defaultNote) {
            self.reason = reason
            self.note = note
        }
    }

    public var path: MarkdownBlockPath
    public var kind: Kind
    /// The isolated block drawn in the lifted preview card (`.blockQuote` or single-item `.list`).
    public var block: MarkdownBlock
    /// Clean, readable plain text for Copy Text.
    public var plainText: String
    /// Exact authorized raw Markdown slice for Copy Markdown, or `nil` when unavailable.
    public var markdown: String?
    /// Present whenever `markdown == nil`, explaining why Copy Markdown is omitted.
    public var fallback: Fallback?

    public init(
        path: MarkdownBlockPath,
        kind: Kind,
        block: MarkdownBlock,
        plainText: String,
        markdown: String?,
        fallback: Fallback? = nil
    ) {
        self.path = path
        self.kind = kind
        self.block = block
        self.plainText = plainText
        self.markdown = markdown
        self.fallback = markdown == nil ? (fallback ?? Fallback(reason: .sourceUnavailable)) : nil
    }

    public var hasMarkdown: Bool { markdown != nil }

    /// Named assistive actions offered for this validated block slice (`docs/chat.md` §3).
    public enum AssistiveAction: Hashable, Sendable {
        case copyText
        case copyMarkdown

        public var title: String {
            switch self {
            case .copyText: "Copy Text"
            case .copyMarkdown: "Copy Markdown"
            }
        }
    }

    /// Assistive actions backed by this slice's validated availability: `"Copy Markdown"` is
    /// included strictly when `hasMarkdown` is true.
    public var assistiveActions: [AssistiveAction] {
        hasMarkdown ? [.copyText, .copyMarkdown] : [.copyText]
    }

    /// Copy payload and receipt label for an assistive action, or `nil` when the action cannot
    /// write to the pasteboard (preventing false success receipts on unsupported Markdown slices).
    public func copyPayload(for action: AssistiveAction) -> (text: String, receipt: String)? {
        switch action {
        case .copyText:
            (plainText, "Copied text")
        case .copyMarkdown:
            markdown.map { ($0, "Copied Markdown") }
        }
    }

    /// A partial-block fallback slice that offers clean plain text and withholds Copy Markdown.
    public static func partialFallback(
        path: MarkdownBlockPath,
        kind: Kind,
        block: MarkdownBlock,
        plainText: String,
        reason: FallbackReason = .partialSelection,
        note: String = Fallback.defaultNote
    ) -> BlockCopySlice {
        BlockCopySlice(
            path: path,
            kind: kind,
            block: block,
            plainText: plainText,
            markdown: nil,
            fallback: Fallback(reason: reason, note: note)
        )
    }
}

/// The outcome of resolving a path for block-scoped copy.
public enum BlockCopyLookup: Hashable, Sendable {
    case supported(BlockCopySlice)
    case unsupported(BlockCopySlice.Fallback)

    public var slice: BlockCopySlice? {
        if case .supported(let slice) = self { slice } else { nil }
    }

    public var fallback: BlockCopySlice.Fallback? {
        switch self {
        case .supported(let slice): slice.fallback
        case .unsupported(let fallback): fallback
        }
    }
}

public extension MarkdownDocument {
    /// Returns the block-scoped copy slice for the quote block or list item at `path`, or `nil`
    /// when `path` does not address a non-empty quote block or list item.
    func blockCopySlice(at path: MarkdownBlockPath, isStreaming: Bool = false) -> BlockCopySlice? {
        blockCopyLookup(at: path, isStreaming: isStreaming).slice
    }

    /// Resolves `path` to either a copyable quote/list-item slice or an explicit unsupported
    /// fallback descriptor (`docs/chat.md` §3).
    func blockCopyLookup(at path: MarkdownBlockPath, isStreaming: Bool = false) -> BlockCopyLookup {
        guard let target = resolveCopyTarget(at: path) else {
            return .unsupported(BlockCopySlice.Fallback(reason: .unsupportedBlock))
        }
        let plain = target.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else {
            return .unsupported(BlockCopySlice.Fallback(reason: .unsupportedBlock))
        }
        if isStreaming {
            return .supported(BlockCopySlice(
                path: path, kind: target.kind, block: target.block, plainText: target.plainText,
                markdown: nil, fallback: BlockCopySlice.Fallback(reason: .streaming)
            ))
        }
        guard let source else {
            return .supported(BlockCopySlice(
                path: path, kind: target.kind, block: target.block, plainText: target.plainText,
                markdown: nil, fallback: BlockCopySlice.Fallback(reason: .missingSource)
            ))
        }
        if let raw = extractAuthorizedMarkdown(at: path, expectedBlock: target.block, source: source) {
            return .supported(BlockCopySlice(
                path: path, kind: target.kind, block: target.block, plainText: target.plainText,
                markdown: raw, fallback: nil
            ))
        }
        return .supported(BlockCopySlice(
            path: path, kind: target.kind, block: target.block, plainText: target.plainText,
            markdown: nil, fallback: BlockCopySlice.Fallback(reason: .sourceUnavailable)
        ))
    }

    /// Lightweight O(1) check used by view helpers to know whether `path` addresses a copyable
    /// quote or list item without parsing or slicing every block on initial render.
    func hasCopyableBlock(at path: MarkdownBlockPath) -> Bool {
        resolveCopyTarget(at: path).map { !$0.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    }

    /// Exposed internally for tests that assert N block extractions use the prebuilt index.
    internal var hasPrebuiltBlockCopyIndex: Bool { copyIndex != nil }

    private struct ResolvedCopyTarget {
        let kind: BlockCopySlice.Kind
        let block: MarkdownBlock
        let plainText: String
    }

    private func resolveCopyTarget(at path: MarkdownBlockPath) -> ResolvedCopyTarget? {
        let steps = path.steps
        guard !steps.isEmpty else { return nil }
        var currentBlocks = blocks
        var stepIndex = 0
        while stepIndex < steps.count {
            guard case .block(let blockIndex) = steps[stepIndex],
                  currentBlocks.indices.contains(blockIndex) else { return nil }
            let block = currentBlocks[blockIndex]
            let isLast = stepIndex == steps.count - 1
            switch block {
            case .blockQuote(let children):
                if isLast {
                    return ResolvedCopyTarget(
                        kind: .blockQuote,
                        block: .blockQuote(children),
                        plainText: ReplyPlainText.text(children)
                    )
                }
                currentBlocks = children
                stepIndex += 1
            case .list(let list):
                guard !isLast,
                      case .listItem(let itemIndex) = steps[stepIndex + 1],
                      list.items.indices.contains(itemIndex) else { return nil }
                let item = list.items[itemIndex]
                let itemIsLast = stepIndex + 1 == steps.count - 1
                if itemIsLast {
                    let marker: ReplyPlainText.Unit.Marker = if let checked = item.isChecked {
                        .checkbox(checked)
                    } else if list.isOrdered {
                        .number(list.startIndex + itemIndex)
                    } else {
                        .bullet
                    }
                    let singleList = MarkdownList(
                        isOrdered: list.isOrdered,
                        startIndex: list.isOrdered ? list.startIndex + itemIndex : 1,
                        items: [item]
                    )
                    return ResolvedCopyTarget(
                        kind: .listItem(marker: marker),
                        block: .list(singleList),
                        plainText: ReplyPlainText.text(item.blocks)
                    )
                }
                currentBlocks = item.blocks
                stepIndex += 2
            default:
                return nil
            }
        }
        return nil
    }

    /// Extracts the raw Markdown slice for `path` from `source` using the pre-indexed spans built
    /// during `init(parsing:)` and authorizes it only if none of its indexed lines were modified
    /// by preprocessing and it round-trips to the matching `MarkdownBlock` AST (keeping original
    /// source markers on ordered lists even when display ordinals differ, such as repeated `1.` or
    /// skipped `5.` markers).
    private func extractAuthorizedMarkdown(
        at path: MarkdownBlockPath, expectedBlock: MarkdownBlock, source: String
    ) -> String? {
        let index: BlockCopyIndex
        if let prebuilt = copyIndex {
            index = prebuilt
        } else {
            let preprocessed = Self.preprocess(source)
            let parsed = Document(parsing: preprocessed.text)
            guard let built = Self.buildBlocksAndCopyIndex(
                document: parsed, preprocessed: preprocessed.text, transformedLines: preprocessed.transformedLines
            ).copyIndex else { return nil }
            index = built
        }
        guard let span = index.spans[path] else { return nil }
        guard let extracted = Self.sliceLines(in: index.lines, span: span), !extracted.dedented.isEmpty else {
            return nil
        }
        // Reject any slice whose own indexed lines were altered or synthesized by preprocessing
        // (for example, quote depth clamping at 32, long mark escaping, or display math fencing).
        if !index.transformedLines.isEmpty,
           extracted.lineNumbers.contains(where: { index.transformedLines.contains($0 - 1) }) {
            return nil
        }
        // Round-trip AST verification prevents emitting broken Markdown when a slice depends on
        // external reference link definitions or ambiguous nested container syntax.
        let reparsed = MarkdownDocument(parsing: extracted.dedented)
        guard Self.matchesIsolatedBlock(reparsed.blocks, expected: expectedBlock) else { return nil }
        return extracted.dedented
    }

    /// Validates that the isolated raw Markdown reparses to the expected block. Ordered list items
    /// keep their original source marker (for example `1.` or `5.`) even when the document's
    /// display ordinal differs, so equality checks orderedness and item content rather than display
    /// `startIndex`.
    private static func matchesIsolatedBlock(_ reparsed: [MarkdownBlock], expected: MarkdownBlock) -> Bool {
        guard reparsed.count == 1 else { return false }
        switch (reparsed[0], expected) {
        case (.list(let actualList), .list(let expectedList)) where actualList.isOrdered && expectedList.isOrdered:
            return actualList.items == expectedList.items
        default:
            return reparsed[0] == expected
        }
    }

    private struct SourceSpan: Hashable, Sendable {
        let startLine: Int
        let startColumn: Int
        let endLine: Int
        let endColumn: Int

        init(_ range: SourceRange) {
            self.startLine = range.lowerBound.line
            self.startColumn = range.lowerBound.column
            self.endLine = range.upperBound.line
            self.endColumn = range.upperBound.column
        }
    }

    private struct IndexedLine: Sendable {
        let content: String
        let separator: String
    }

    private struct BlockCopyIndex: Sendable {
        let lines: [IndexedLine]
        let spans: [MarkdownBlockPath: SourceSpan]
        /// 0-based line indices in `lines` altered or synthesized by preprocessing.
        let transformedLines: IndexSet
    }

    /// Converts a parsed `swift-markdown` `Document` into `MarkdownBlock`s and indexes every
    /// quote block and list item `SourceRange` in a single pass. Documents without any quotes or
    /// lists skip splitting lines and keep `copyIndex == nil`.
    private static func buildBlocksAndCopyIndex(
        document: Document, preprocessed: String, transformedLines: IndexSet
    ) -> (blocks: [MarkdownBlock], copyIndex: BlockCopyIndex?) {
        var spans: [MarkdownBlockPath: SourceSpan] = [:]
        func convertChildren(of markup: any Markup, parentPath: MarkdownBlockPath) -> [MarkdownBlock] {
            var blocks: [MarkdownBlock] = []
            for child in markup.children {
                guard let block = MarkdownBlock(markup: child) else { continue }
                let blockPath = parentPath.appending(.block(blocks.count))
                blocks.append(block)
                if let quote = child as? BlockQuote {
                    if let range = quote.range { spans[blockPath] = SourceSpan(range) }
                    _ = convertChildren(of: quote, parentPath: blockPath)
                } else if let list = child as? OrderedList {
                    for (itemIndex, item) in list.listItems.enumerated() {
                        let itemPath = blockPath.appending(.listItem(itemIndex))
                        if let range = item.range { spans[itemPath] = SourceSpan(range) }
                        _ = convertChildren(of: item, parentPath: itemPath)
                    }
                } else if let list = child as? UnorderedList {
                    for (itemIndex, item) in list.listItems.enumerated() {
                        let itemPath = blockPath.appending(.listItem(itemIndex))
                        if let range = item.range { spans[itemPath] = SourceSpan(range) }
                        _ = convertChildren(of: item, parentPath: itemPath)
                    }
                }
            }
            return blocks
        }
        let blocks = convertChildren(of: document, parentPath: MarkdownBlockPath([]))
        guard !spans.isEmpty else { return (blocks, nil) }
        let indexedLines = splitSourceLines(preprocessed).map {
            IndexedLine(content: String($0.content), separator: String($0.separator))
        }
        let index = BlockCopyIndex(
            lines: indexedLines,
            spans: spans,
            transformedLines: transformedLines
        )
        return (blocks, index)
    }

    /// Slices pre-split `lines` by `span` (1-based line and UTF-8 byte column), strips any
    /// enclosing container prefix (`> `, indentation) from continuation lines so nested blocks
    /// stand alone, and preserves each line's original separator (`\r\n`, `\n`, `\r`).
    private static func sliceLines(
        in lines: [IndexedLine], span: SourceSpan
    ) -> (dedented: String, lineNumbers: [Int])? {
        let startLine = span.startLine
        let endLine = span.endLine
        guard startLine >= 1, startLine <= lines.count, endLine >= startLine, endLine <= lines.count else {
            return nil
        }

        let startColumn = max(1, span.startColumn)
        let firstEntry = lines[startLine - 1]
        let firstLine = firstEntry.content
        guard let prefix = utf8Prefix(of: firstLine, byteCount: startColumn - 1),
              let firstTail = utf8Suffix(of: firstLine, droppingBytes: startColumn - 1) else {
            return nil
        }

        var slicedLines: [(lineNumber: Int, text: String, separator: String)] = []
        for lineNumber in startLine...endLine {
            let entry = lines[lineNumber - 1]
            let line = entry.content
            if lineNumber == startLine {
                if startLine == endLine {
                    guard let piece = utf8Slice(of: firstLine, startColumn: startColumn, endColumn: span.endColumn) else {
                        return nil
                    }
                    slicedLines.append((lineNumber, piece, entry.separator))
                } else {
                    slicedLines.append((lineNumber, firstTail, entry.separator))
                }
            } else if lineNumber == endLine {
                // cmark may place a block's upperBound at column 0 or 1 of a following blank line.
                if span.endColumn <= 1, line.allSatisfy(\.isWhitespace) {
                    continue
                }
                let capped = utf8Prefix(of: line, byteCount: span.endColumn) ?? line
                slicedLines.append((lineNumber, stripContainerPrefix(prefix, from: capped), entry.separator))
            } else {
                slicedLines.append((lineNumber, stripContainerPrefix(prefix, from: line), entry.separator))
            }
        }

        // Trim trailing empty lines that cmark includes at the end of loose list items.
        while slicedLines.count > 1, let last = slicedLines.last, last.text.trimmingCharacters(in: .whitespaces).isEmpty {
            slicedLines.removeLast()
        }
        guard !slicedLines.isEmpty else { return nil }
        var dedented = ""
        for (idx, part) in slicedLines.enumerated() {
            dedented += part.text
            if idx + 1 < slicedLines.count {
                dedented += part.separator.isEmpty ? "\n" : part.separator
            }
        }
        return (dedented, slicedLines.map(\.lineNumber))
    }

    private static func utf8Prefix(of line: String, byteCount: Int) -> String? {
        guard byteCount >= 0 else { return nil }
        let utf8 = line.utf8
        let clamped = min(byteCount, utf8.count)
        let end = utf8.index(utf8.startIndex, offsetBy: clamped)
        return String(utf8[utf8.startIndex..<end])
    }

    private static func utf8Suffix(of line: String, droppingBytes: Int) -> String? {
        guard droppingBytes >= 0 else { return nil }
        let utf8 = line.utf8
        guard droppingBytes <= utf8.count else { return "" }
        let start = utf8.index(utf8.startIndex, offsetBy: droppingBytes)
        return String(utf8[start..<utf8.endIndex])
    }

    private static func utf8Slice(of line: String, startColumn: Int, endColumn: Int) -> String? {
        let utf8 = line.utf8
        let startOffset = max(0, min(startColumn - 1, utf8.count))
        // cmark's end_column is 1-based inclusive on the ending line; include up to `endColumn` bytes.
        let endOffset = max(startOffset, min(endColumn, utf8.count))
        let start = utf8.index(utf8.startIndex, offsetBy: startOffset)
        let end = utf8.index(utf8.startIndex, offsetBy: endOffset)
        return String(utf8[start..<end])
    }

    /// Removes the outer quote/list prefix (`prefix`, from before the nested block's start on its
    /// first line) from a continuation line.
    private static func stripContainerPrefix(_ prefix: String, from line: String) -> String {
        guard !prefix.isEmpty else { return line }
        if line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        // Walk quote markers and indentation spaces in `prefix` against `line`, allowing a blank
        // quote line (`>`) without trailing space after `>`.
        var pIndex = prefix.startIndex
        var lIndex = line.startIndex
        while pIndex < prefix.endIndex, lIndex < line.endIndex {
            let pChar = prefix[pIndex]
            let lChar = line[lIndex]
            if pChar == lChar {
                pIndex = prefix.index(after: pIndex)
                lIndex = line.index(after: lIndex)
            } else if pChar == " " || pChar == "\t" {
                pIndex = prefix.index(after: pIndex)
            } else if lChar == " " || lChar == "\t" {
                lIndex = line.index(after: lIndex)
            } else {
                break
            }
        }
        return String(line[lIndex...])
    }
}
