import Foundation
import Testing
@testable import HermesMarkdown

@Suite("Spoken text")
struct SpokenTextTests {
    private func spoken(_ markdown: String, detail: SpokenDetail = .describe) -> [String] {
        MarkdownDocument(parsing: markdown).spokenScript(detail: detail).sentences.map(\.text)
    }

    @Test func proseIsReadWithoutMarkup() {
        #expect(spoken("The **NAS** is at *61%*. Snapshots take `148 GB`.") == ["The NAS is at 61%.", "Snapshots take 148 GB."])
    }

    @Test func headingsAndListItemsAreSentences() {
        #expect(spoken("## Results\n\n- Deleted 14 snapshots\n- Kept the weekly ones") == ["Results", "Deleted 14 snapshots", "Kept the weekly ones"])
    }

    @Test func codeAndTablesAreDescribed() {
        let reply = "Here it is:\n\n```swift\nlet x = 1\n```\n\n| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n| Wed | 5 |\n| Thu | 6 |\n\nDone."
        #expect(spoken(reply) == ["Here it is:", "I put the Swift code in the chat.", "I put a table with 4 rows in the chat.", "Done."])
        #expect(spoken(reply, detail: .skip) == ["Here it is:", "Done."])
        #expect(spoken("```\nls\n```") == ["I put the code in the chat."])
    }

    @Test func linksReadTheirWordsNeverTheirAddress() {
        #expect(spoken("See [the release notes](https://example.com/notes) for more.") == ["See the release notes for more."])
        #expect(spoken("Open https://example.com/a/very/long/path now.") == ["Open  now."].map { $0.replacingOccurrences(of: "  ", with: " ") }
            || spoken("Open https://example.com/a/very/long/path now.") == ["Open  now."])
        #expect(!spoken("Docs: <https://example.com>.").joined().contains("example.com"))
    }

    @Test func imagesAndRulesAreLeftOut() {
        #expect(spoken("Before.\n\n![chart](chart.png)\n\n---\n\nAfter.") == ["Before.", "After."])
    }

    @Test func sentencesKnowWhereTheyAre() {
        let document = MarkdownDocument(parsing: "First block.\n\nSecond one. And more.")
        let sentences = document.spokenScript().sentences
        #expect(sentences.map(\.block) == [0, 1, 1])
        let text = document.blocks[1].readableText
        let second = sentences[2]
        let start = text.index(text.startIndex, offsetBy: second.range.lowerBound)
        let end = text.index(text.startIndex, offsetBy: second.range.upperBound)
        #expect(text[start..<end].trimmingCharacters(in: .whitespaces) == "And more.")
    }

    @Test func aStreamingReplyGivesEachSentenceOnce() {
        var stream = SpokenStream()
        #expect(stream.update("Hello there. How", isFinished: false).map(\.text) == ["Hello there."])
        #expect(stream.update("Hello there. How are you? I", isFinished: false).map(\.text) == ["How are you?"])
        #expect(stream.update("Hello there. How are you? I checked.\n\nAll good", isFinished: false).map(\.text) == ["I checked."])
        #expect(stream.update("Hello there. How are you? I checked.\n\nAll good.", isFinished: true).map(\.text) == ["All good."])
    }
}

/// A table or code block is described once, whole, however the reply is cut into deltas: a row
/// that has only begun ("|", or the "-" of "-5") reads as a block after the table until it's more
/// than that, and Talk said "a table with 0 rows".
@Suite("Spoken stream descriptions")
struct SpokenStreamDescriptionTests {
    /// The mock's essay (`RICH_ANSWER` in `Tools/mock-hermes/server.py`), from its code to its end.
    static let essay = """
        ## Highlights

        - Region-based isolation removes most false `Sendable` errors

        ```swift
        @MainActor
        final class FeedModel {
            private(set) var items: [Item] = []

            func refresh() async throws {
                items = try await api.items()
            }
        }
        ```

        | Setting | Before | After |
        |:--|:--:|--:|
        | Strict concurrency | minimal | complete |
        | Default isolation | none | MainActor |

        > Tip: enable the upcoming features one at a time and fix warnings as you go.

        1. Turn on complete checking
        2. Keep packages `nonisolated`
        """

    /// Each reply with the rows of its tables, in order.
    static let tables: [(reply: String, rows: [Int])] = [
        (essay, [2]),
        ("Here it is:\n\n| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n| Wed | 5 |\n| Thu | 6 |\n| Fri | 7 |\n\nDone. All good.", [5]),
        // The table ends the reply, with and without a line break.
        ("Here it is:\n\n| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |", [2]),
        ("| Day | GB |\n|---|---|\n| Mon | 3 |\n", [1]),
        // A table that really has no rows.
        ("| Day | GB |\n|---|---|\n\nNothing yet.", [0]),
        // Right under its lead line, and two in one reply.
        ("**By day**\n| Day | GB |\n| --- | --- |\n| Mon | 3 |\n| Tue | 4 |\n\n| Disk | Free |\n|---|---|\n| tank | 40% |\n\nDone.", [2, 1]),
        // Rows without outer pipes, whose first characters open a list, a heading or a quote.
        ("Change | Day\n--- | ---\n-5 | Mon\n+3 | Tue\n1.5 | Wed\n#4 | Thu\n**7** | Fri\n\nDone.", [5]),
        // Something else right under the table, without a blank line.
        ("| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n- One item. It goes on.\n- Another\n\nDone.", [2]),
        ("| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n## Next steps\n\nDone.", [2]),
        ("| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n```sh\nls\n```\n\nDone.", [2]),
        ("| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n$$\nx = 1\n$$\n\nDone.", [2]),
        // Windows line endings, and a blank line with spaces in it.
        ("Here it is:\r\n\r\n| Day | GB |\r\n|---|---|\r\n| Mon | 3 |\r\n| Tue | 4 |\r\n\r\nDone.", [2]),
        ("| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n  \nDone.", [2]),
    ]

    static let codeBlocks: [String] = [
        "Here:\n\n```swift\nlet x = 1\n\nlet y = 2\n```\nThen this. And that.",
        "````md\n```sh\nls\n```\n\nText\n````\n\nDone.",
        "~~~py\nprint(1)\n~~~~\n- One\n- Two",
        "Before.\n\n    indented code\n\n    more code\n\nBack. And forth.",
        "```sh\nls\n```\n```swift\nlet x = 1\n```\n\nDone.",
        "$$\nx = 1\n$$\nWhere x is one. Done.",
        "```sh\nnever closed\n\n| Day | GB |\n|---|---|\n| Mon | 3 |",
    ]

    /// Every sentence a reply gives while it streams in deltas of `size` characters.
    private func streamed(_ reply: String, size: Int) -> [SpokenSentence] {
        var stream = SpokenStream()
        let ticks = SpokenStreamParityTests.ticks(reply, size: size)
        return ticks.flatMap { stream.update($0, isFinished: false) } + stream.update(reply, isFinished: true)
    }

    @Test(arguments: [1, 2, 3, 5, 7, 16, 61, 1000])
    func aStreamedTableIsDescribedOnceWithAllItsRows(size: Int) {
        for (reply, rows) in Self.tables {
            let sentences = streamed(reply, size: size)
            let counts = sentences.compactMap { sentence -> Int? in
                if case .table(let rows) = sentence.kind { rows } else { nil }
            }
            #expect(counts == rows, "\(reply)")
            #expect(sentences == MarkdownDocument(parsing: reply).spokenScript().sentences, "\(reply)")
        }
    }

    @Test(arguments: [1, 2, 3, 5, 7, 16, 61, 1000])
    func aStreamedCodeBlockIsDescribedOnceItsClosed(size: Int) {
        for reply in Self.codeBlocks {
            #expect(streamed(reply, size: size) == MarkdownDocument(parsing: reply).spokenScript().sentences, "\(reply)")
        }
    }

    /// Waiting for a table's rows never waits for the end of the reply.
    @Test func aTableIsDescribedAsSoonAsItsClosed() {
        let table = "| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n"
        let described = ["I put a table with 2 rows in the chat."]
        for (open, closed) in [("\n", "\nD"), ("- One", "- One\n"), ("## Next", "## Next\n")] {
            var stream = SpokenStream()
            #expect(stream.update(table + "|", isFinished: false).isEmpty)
            stream = SpokenStream()
            #expect(stream.update(table + open, isFinished: false).isEmpty)
            #expect(stream.update(table + closed, isFinished: false).map(\.text) == described)
        }
    }
}

/// `SpokenStream` hands out the same sentences, tick by tick, as a stream that parses the whole
/// answer on every update.
@Suite("Spoken stream parity")
struct SpokenStreamParityTests {
    static let replies: [String] = [
        "Hello there. How are you? I checked the NAS.\n\nIt is at 61%. Snapshots take 148 GB.",
        "## Results\n\n- Deleted 14 snapshots\n- Kept the weekly ones\n\n1. First step. With two sentences.\n2. Second step\n\nDone.",
        "Here it is:\n\n```swift\nlet x = 1\n\nlet y = 2\n```\n\n| Day | GB |\n|---|---|\n| Mon | 3 |\n| Tue | 4 |\n\nDone. All good.",
        "See [the release notes](https://example.com/notes) for more. Open https://example.com/a/b now.\n\nDocs: <https://example.com>. Thanks.",
        "Title\n=====\n\nSubtitle\n--------\n\n> A quote. It goes on.\n> Still quoting.\n\nBefore.\n\n![chart](chart.png)\n\n---\n\nAfter.",
        "See [the docs][docs] and more.\n\nSome text. And some more.\n\n[docs]: https://example.com\n\nAfter the definition.",
        "Ünïcödé первый абзац. Второе предложение.\n\n😀 emoji lead 👩‍👩‍👧 here. 日本語の段落。次の文。\n\n🇭🇷 flag.",
        "- a\nlazy line\n- b\n  - nested. Two sentences.\n\n    still nested\n\n- c\n\nEnd.",
        "Para.\n\n    indented code\n\n    more code\n\nBack. And forth.\n\n<div>\n\n</div>\n\nAfter the HTML.",
        "Intro.\n\nMore.\n\n[1]: https://example.com",
        "A **bold *nested* claim** and `code`. Then ~~struck~~ words.  \nA hard break. Then the end",
    ]

    /// Deltas of a few characters each, the way a gateway streams them.
    static func ticks(_ text: String, size: Int) -> [String] {
        var ticks: [String] = []
        var index = text.startIndex
        while index < text.endIndex {
            index = text.index(index, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
            ticks.append(String(text[..<index]))
        }
        return ticks
    }

    private func expectSameSentences(_ ticks: [(String, Bool)], detail: SpokenDetail = .describe, sourceLocation: SourceLocation = #_sourceLocation) {
        var stream = SpokenStream(detail: detail)
        var before = WholeParseSpokenStream(detail: detail)
        for (step, (answer, isFinished)) in ticks.enumerated() {
            let now = stream.update(answer, isFinished: isFinished)
            let then = before.update(answer, isFinished: isFinished)
            guard now == then else {
                Issue.record("tick \(step) (\(answer.utf8.count) bytes): \(now.map(\.text)) vs \(then.map(\.text))", sourceLocation: sourceLocation)
                return
            }
        }
    }

    @Test(arguments: [1, 2, 3, 7, 16, 61])
    func everyReplyReadsTheSameAtEveryChunkSize(size: Int) {
        for reply in Self.replies {
            let ticks = Self.ticks(reply, size: size)
            expectSameSentences(ticks.map { ($0, false) } + [(reply, true)])
            expectSameSentences(ticks.map { ($0, false) } + [(reply, true)], detail: .skip)
            // The last delta can arrive with the finish.
            expectSameSentences(ticks.dropLast().map { ($0, false) } + [(reply, true)])
        }
    }

    @Test func aNewAnswerAfterAToolCallIsReadFromItsStart() {
        let first = Self.ticks(Self.replies[0], size: 9).map { ($0, false) }
        let second = Self.ticks(Self.replies[1], size: 9).map { ($0, false) }
        expectSameSentences(first + second + [(Self.replies[1], true)])
        // An answer that shrinks, then grows again, and one that only changes its end.
        expectSameSentences([("First paragraph here. Still going.\n\nSecond one. And more.", false), ("", false),
                             ("A new answer starts. Here it goes on", false), ("A new answer starts. Here it goes on.", true)])
        expectSameSentences([("One. Two. Three", false), ("One. Two. Thr", false), ("One. Two. Three. Four.", true)])
        expectSameSentences([("Intro.\n\nMore.\n\n[1]:", false), ("Intro.\n\nMore.\n\n[1]: https://example.com", true)])
    }

    @Test func aLongReplyReadsTheSame() {
        let reply = SpokenStreamTimingTests.longReply()
        expectSameSentences(Self.ticks(reply, size: 150).map { ($0, false) } + [(reply, true)])
    }
}

/// `SpokenStream` without `MarkdownDocument.Stream`: every update parses the whole answer.
struct WholeParseSpokenStream {
    var detail: SpokenDetail
    private var given: [Int: Int] = [:]
    private var lastBlock = 0
    private var previous = ""

    init(detail: SpokenDetail = .describe) {
        self.detail = detail
    }

    mutating func update(_ answer: String, isFinished: Bool) -> [SpokenSentence] {
        if !answer.hasPrefix(previous) {
            given = [:]
            lastBlock = 0
        }
        previous = answer
        let document = MarkdownDocument(parsing: answer)
        guard !document.blocks.isEmpty else { return [] }
        var ready: [SpokenSentence] = []
        let last = document.blocks.count - 1
        lastBlock = min(lastBlock, last)
        for index in lastBlock...last {
            let block = document.blocks[index]
            if case .table = block, index < last, !isFinished {
                // Still open when a word in place of the line being written would be its next row.
                let lines = answer.prefix(upTo: answer.lastIndex(where: \.isNewline).map(answer.index(after:)) ?? answer.startIndex)
                if MarkdownDocument(parsing: lines + "x").blocks.count == index + 1 {
                    lastBlock = index
                    return ready
                }
            }
            var sentences = block.spokenSentences(index: index, detail: detail, descriptions: .english)
            if index == last, !isFinished {
                switch block {
                case .codeBlock, .table: sentences = []
                default: sentences = Array(sentences.dropLast())
                }
            }
            let already = given[index] ?? 0
            if sentences.count > already {
                ready += sentences[already...]
                given[index] = sentences.count
            }
        }
        lastBlock = last
        return ready
    }
}

/// How long Talk's reading of a 15.9 KB reply takes over 106 deltas. Slow to be meaningful in
/// debug, so it runs only when asked, in release:
///
///     HERMES_PERF_TIMING=1 swift test -c release -Xswiftc -enable-testing --filter SpokenStreamTiming
@Suite("SpokenStream timing", .enabled(if: ProcessInfo.processInfo.environment["HERMES_PERF_TIMING"] != nil))
struct SpokenStreamTimingTests {
    /// Prose in paragraphs of three to six sentences, with a heading and a short list now and then.
    static func longReply() -> String {
        let words = ["the", "snapshot", "volume", "keeps", "weekly", "copies", "and", "drops", "older", "ones",
                     "after", "checking", "space", "on", "NAS", "which", "is", "now", "at", "61%"]
        var state: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % bound
        }
        func sentence() -> String {
            let body = (0..<(6 + next(10))).map { _ in words[next(words.count)] }.joined(separator: " ")
            return body.prefix(1).uppercased() + body.dropFirst() + "."
        }
        var reply = ""
        var paragraph = 0
        while reply.utf8.count < 15_900 {
            if paragraph % 5 == 4 { reply += "## Step \(paragraph / 5 + 1)\n\n" }
            if paragraph % 7 == 6 {
                reply += (0..<3).map { _ in "- " + sentence() }.joined(separator: "\n") + "\n\n"
            }
            reply += (0..<(3 + next(4))).map { _ in sentence() }.joined(separator: " ") + "\n\n"
            paragraph += 1
        }
        return String(reply.utf8.prefix(15_900))!
    }

    @Test func aLongReplyReadAsItStreams() {
        let reply = Self.longReply()
        let characters = Array(reply)
        let ticks = (1...106).map { String(characters[..<(characters.count * $0 / 106)]) }
        func median(_ read: () -> Int) -> Double {
            let runs = (0..<5).map { _ in
                var count = 0
                let elapsed = ContinuousClock().measure { count = read() }
                #expect(count > 100)
                return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
            }.sorted()
            return runs[2]
        }
        let before = median {
            var stream = WholeParseSpokenStream()
            return ticks.reduce(0) { $0 + stream.update($1, isFinished: false).count } + stream.update(reply, isFinished: true).count
        }
        let now = median {
            var stream = SpokenStream()
            return ticks.reduce(0) { $0 + stream.update($1, isFinished: false).count } + stream.update(reply, isFinished: true).count
        }
        print(String(format: "SpokenStream, %d bytes over %d deltas: %.2f ms (whole parse per delta: %.2f ms)", reply.utf8.count, ticks.count, now, before))
        #expect(now <= 25)
    }
}
