import Testing
@testable import HermesMarkdown

/// The stream's cut moves past every kind of block a reply leads with, and what it parses
/// stays the same as a parse of the whole text at every step, whatever the block.
@Suite("Streaming block parity")
struct StreamingBlockParityTests {
    /// Every prefix of `text`, fed one character at a time, parses as the whole prefix does.
    private func expectEveryPrefixParsesTheSame(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        var stream = MarkdownDocument.Stream()
        var prefix = ""
        var parsed = 0
        for character in text {
            prefix.append(character)
            let blocks = stream.blocks(for: prefix)
            guard blocks == MarkdownDocument(parsing: prefix).blocks else {
                Issue.record("differs at \(prefix.utf8.count) bytes of \(text.debugDescription)", sourceLocation: sourceLocation)
                return
            }
            // A reference definition sends the stream back to parsing the whole reply.
            #expect(stream.parsedLength >= parsed || stream.parsedLength == 0 && Self.mayDefine(prefix), sourceLocation: sourceLocation)
            parsed = stream.parsedLength
        }
    }

    /// Whether `text` may define a link reference: it has `]:`, or a whole line opens a label
    /// it doesn't close, which can wrap onto the next line.
    private static func mayDefine(_ text: String) -> Bool {
        text.contains("]:") || text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().contains { line in
            let start = line.drop { $0 == " " || $0 == ">" || $0 == "-" }
            return start.hasPrefix("[") && !start.replacing("\\]", with: "").contains("]")
        }
    }

    static let documents: [String] = [
        "Intro.\n\n- one\n- two\n\n- three, loose now\n\nAfter the list.\n\n1. first\n2. second\n\nDone.",
        "**Bold lead** and more.\n\n*Italic lead* here.\n\n`code` lead.\n\n_under_ lead\n\n~~struck~~ lead",
        "> A quote\n> goes on\n\n> Another quote\n\nProse.\n\n> - a list\n> - in a quote\n\nEnd.",
        "| a | b |\n|---|---|\n| 1 | 2 |\n\n| c | d |\n|---|---|\n| 3 | 4 |\n\nAfter.",
        "Math:\n\n$$\nx^2 + y^2\n$$\n\nAnd \\[\na = b\n\\]\n\nAfter the math.",
        "Above.\n\n---\n\n***\n\n___\n\nBelow the rules.",
        "Title\n=====\n\nSubtitle\n--------\n\nText under it.\n\nNot a heading\n\n---\n\nAfter.",
        "See [the docs][docs] and [more][m].\n\nSome text.\n\n[docs]: https://example.com\n[m]: https://example.org \"T\"\n\nAfter.",
        "Text with a note[^1].\n\nMore.\n\n[^1]: The note.\n\nAfter.",
        // Reference definitions whose label wraps onto the next line, or two.
        "See [foo bar] here.\n\nSome text.\n\n[foo\nbar]: https://example.com\n\nAfter.",
        "See [one two three].\n\nSome text.\n\n[one\ntwo\nthree]: https://example.com \"T\"\n\nAfter.",
        "> Quoted [foo bar].\n\nMore.\n\n> [foo\n> bar]: https://example.com\n\nAfter.",
        "- An item with [foo bar].\n\nText.\n\n- [foo\n  bar]: https://example.com\n\nAfter.",
        "Escaped [a\\]b c] link.\n\nMore.\n\n[a\\]b\nc]: https://example.com\n\nAfter.",
        // A `[` left open in code defines nothing; a wrapped label after the code still does.
        "Data for [foo bar].\n\n```json\n[\n  {\"id\": 1}\n]\n```\n\nMore.\n\n[foo\nbar]: https://example.com\n\nAfter.",
        // Links and tasks that close their brackets on the line define nothing.
        "[The guide](https://swift.org) first.\n\n- [ ] to do\n- [x] done\n\n[Another](https://swift.org)\n\nEnd.",
        "Before.\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter.\n\n~~~\ntilde\n\nfence\n~~~\n\nEnd.",
        "Ünïcödé первый абзац.\n\n😀 emoji lead 👩‍👩‍👧\n\n日本語の段落。\n\n🇭🇷 flag.",
        "Before.\n\n<div>\n\n</div>\n\n<!-- a\n\ncomment -->\n\n<pre>\n\nraw\n</pre>\n\nAfter.",
        "Para.\n\n    indented code\n\n    more code\n\nBack.\n\n- item\n\n      code in item\n\nOut.",
        "- a\nlazy line\n- b\n  - nested\n\n    still nested\n\n- c\n\nEnd.",
        "Line one.\r\n\r\n- item\r\n\r\nLine two.\r\n\r\n> quote\r\n",
        "-\n\n- \n\n1.\n\n2) x\n\n+ y\n\n* z\n\n1234567890. not a list\n\nEnd.",
        "Deep\n\n> > > nested quote\n\n- - - \n\n* * *\n\nEnd.",
    ]

    @Test(arguments: Array(documents.indices))
    func everyPrefixParsesTheSame(index: Int) {
        expectEveryPrefixParsesTheSame(Self.documents[index])
    }

    @Test(arguments: Array(documents.indices), [3, 11, 64])
    func chunksParseTheSame(index: Int, seed: UInt64) {
        let text = Self.documents[index]
        var generator = SeededGenerator(seed: seed)
        var stream = MarkdownDocument.Stream()
        var prefix = ""
        var rest = Substring(text)
        while !rest.isEmpty {
            let size = Int.random(in: 1...12, using: &generator)
            prefix += rest.prefix(size)
            rest = rest.dropFirst(size)
            #expect(stream.blocks(for: prefix) == MarkdownDocument(parsing: prefix).blocks, "at \(prefix.utf8.count) bytes")
        }
    }

    /// After "Intro.\n\n" each of these starts a block the cut can move past.
    @Test(arguments: ["- item", "**Bold** text", "> quote", "| a | b |", "$$\nx\n$$", "---", "😀 emoji", "1. one", "_x_ y", "# Heading", "`code`"])
    func theCutMovesPastALead(lead: String) {
        var stream = MarkdownDocument.Stream()
        let text = "Intro.\n\n" + lead + "\n\nNext"
        #expect(stream.blocks(for: text) == MarkdownDocument(parsing: text).blocks)
        #expect(stream.parsedLength == text.utf8.count - "Next".utf8.count, "\(lead)")
    }

    @Test func notBeforeAnotherItemOfTheList() {
        var stream = MarkdownDocument.Stream()
        let text = "Intro.\n\n- a\n\n- b\n\n- c"
        #expect(stream.blocks(for: text) == MarkdownDocument(parsing: text).blocks)
        #expect(stream.parsedLength == "Intro.\n\n".utf8.count)
    }

    @Test func aReferenceDefinitionParsesTheWholeReply() {
        var stream = MarkdownDocument.Stream()
        var text = "Intro [x].\n\nMore.\n\n"
        #expect(stream.blocks(for: text + "Next") == MarkdownDocument(parsing: text + "Next").blocks)
        #expect(stream.parsedLength > 0)
        text += "[x]: https://example.com\n\nAfter."
        #expect(stream.blocks(for: text) == MarkdownDocument(parsing: text).blocks)
        #expect(stream.parsedLength == 0)
    }

    /// A label that wraps onto the next line stops the cuts as soon as its first line ends, so
    /// the link before it is a link while the reply streams, not only once it has arrived.
    @Test func aDefinitionWhoseLabelWrapsParsesTheWholeReply() {
        var stream = MarkdownDocument.Stream()
        var text = "Intro [foo bar].\n\nMore.\n\n"
        #expect(stream.blocks(for: text + "[foo") == MarkdownDocument(parsing: text + "[foo").blocks)
        #expect(stream.parsedLength > 0)
        text += "[foo\nbar]: https://example.com\n\nAfter."
        let blocks = stream.blocks(for: text)
        #expect(blocks == MarkdownDocument(parsing: text).blocks)
        #expect(stream.parsedLength == 0)
        let link = MarkdownInline.link(destination: "https://example.com", content: [.text("foo bar")])
        #expect(blocks.first == .paragraph([.text("Intro "), link, .text(".")]))
    }

    @Test func rawHTMLStopsTheCuts() {
        #expect(MarkdownDocument.streamingCut(in: "<!-- a\n\nb -->\n\nc") == nil)
        #expect(MarkdownDocument.streamingCut(in: "<script>\n\nx\n</script>\n\nc") == nil)
    }

    /// A text whose end changed past the cut (a marker held back, then dropped) still parses
    /// as the whole does, and keeps what it parsed before the change.
    @Test func anEndThatChangesKeepsTheCut() {
        var stream = MarkdownDocument.Stream()
        let first = "One.\n\nTwo.\n\n- a\n\n```\nco~~~\n\n- b"
        #expect(stream.blocks(for: first) == MarkdownDocument(parsing: first).blocks)
        let kept = stream.parsedLength
        #expect(kept == "One.\n\nTwo.\n\n- a\n\n".utf8.count)
        let second = "One.\n\nTwo.\n\n- a\n\n```\ncode\n```\n\nThree.\n\nFour"
        #expect(stream.blocks(for: second) == MarkdownDocument(parsing: second).blocks)
        #expect(stream.parsedLength >= kept)
        #expect(stream.parsedLength == second.utf8.count - "Four".utf8.count)
    }

    // MARK: Quick looks

    /// `boundedNesting` returns the text as it is whenever its quick look says nothing needs
    /// bounding, and bounds the same lines as the slow path otherwise.
    @Test(arguments: [1, 2, 3, 5, 8, 13] as [UInt64])
    func theQuickLookNeverMissesALine(seed: UInt64) {
        var generator = SeededGenerator(seed: seed)
        let pieces = [">", "> ", " ", "\t", "*", "_", "~", "[", "\n", "a", "`", "```\n", "é", "😀",
                      String(repeating: ">", count: 33), String(repeating: "*", count: 129), String(repeating: "[", count: 130)]
        for _ in 0..<200 {
            var text = ""
            for _ in 0..<Int.random(in: 0...60, using: &generator) {
                text += pieces.randomElement(using: &generator)!
            }
            let slow = MarkdownDocument.boundedNestingByLine(text)
            if !MarkdownDocument.mayNeedBounding(text) {
                #expect(slow == text, "\(text.debugDescription)")
            }
            #expect(MarkdownDocument.boundedNesting(text) == slow)
        }
    }

    @Test func theQuickLook() {
        #expect(!MarkdownDocument.mayNeedBounding("Plain text with **bold** and > quotes.\n> > two"))
        #expect(MarkdownDocument.mayNeedBounding(String(repeating: "> ", count: 33) + "deep"))
        #expect(MarkdownDocument.mayNeedBounding(String(repeating: "*", count: 129)))
        #expect(!MarkdownDocument.mayNeedBounding(String(repeating: "*", count: 128) + "\n" + String(repeating: "_", count: 128)))
    }

    @Test func addressesAreFoundInAnyCase() {
        for text in ["see https://example.com", "WWW.example.com", "Www.x", "ftp://a", "ünï www.x 😀"] {
            #expect(AutoLink.mayHoldAddress(text), "\(text)")
        }
        #expect(!AutoLink.matches(in: "see https://example.com now").isEmpty)
        #expect(!AutoLink.matches(in: "or WWW.example.com now").isEmpty)
        for text in ["", "no link here", "w ww.", "ww.x", "a:/b", "😀:/ /", "www"] {
            #expect(!AutoLink.mayHoldAddress(text), "\(text)")
            #expect(AutoLink.matches(in: text).isEmpty, "\(text)")
        }
    }

    @Test func mathIsFoundByItsMarks() {
        #expect(DisplayMath.fencing("No math, only $5 and \\ here.") == "No math, only $5 and \\ here.")
        #expect(DisplayMath.fencing("$$\nx\n$$") != "$$\nx\n$$")
        #expect(DisplayMath.fencing("\\[\nx\n\\]") != "\\[\nx\n\\]")
    }
}
