import Testing
@testable import HermesMarkdown

@Suite("Streaming cut")
struct StreamingCutTests {
    /// The halves either side of the cut parse to the same blocks as the whole.
    private func expectSplitParsesTheSame(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let cut = MarkdownDocument.streamingCut(in: text) else { return }
        let split = MarkdownDocument(parsing: String(text[..<cut])).blocks + MarkdownDocument(parsing: String(text[cut...])).blocks
        #expect(split == MarkdownDocument(parsing: text).blocks, "cut at \(text.distance(from: text.startIndex, to: cut)) of \(text.count)", sourceLocation: sourceLocation)
    }

    @Test func cutsBeforeTheParagraphStillArriving() {
        let text = "One **bold** line.\n\nTwo lines\nof prose.\n\nThree, still arriv"
        let cut = MarkdownDocument.streamingCut(in: text)
        #expect(cut.map { String(text[$0...]) } == "Three, still arriv")
        expectSplitParsesTheSame(text)
    }

    @Test func neverInsideAnOpenCodeFence() {
        let text = "Intro\n\n```swift\nlet a = 1\n\nlet b"
        let cut = MarkdownDocument.streamingCut(in: text)
        #expect(cut.map { String(text[$0...]) } == "```swift\nlet a = 1\n\nlet b")
        expectSplitParsesTheSame(text)
    }

    @Test func notBeforeWhatCouldContinueABlock() {
        for text in ["1. a\n\n2. b", "- item\n\n  more of it", "<div>\n\n</div>", "Intro\n\n    code", "- a\n\n* b"] {
            #expect(MarkdownDocument.streamingCut(in: text) == nil, "\(text)")
        }
    }

    /// A blank line ends a quote and a table, so what follows one starts a new block.
    @Test func afterAQuoteOrATable() {
        for text in ["> a\n\n> b", "| a | b |\n\n| c | d |", "- a\n\nAfter the list", "> - a\n\n> - b"] {
            #expect(MarkdownDocument.streamingCut(in: text) != nil, "\(text)")
            expectSplitParsesTheSame(text)
        }
    }

    @Test func listsTablesAndHeadingsBeforeTheCut() {
        expectSplitParsesTheSame("# Title\n\nIntro\n\n- a\n\n- b\n\nAfter the list")
        expectSplitParsesTheSame("| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter the table")
        expectSplitParsesTheSame("> quoted\n> more\n\nAfter the quote")
    }

    /// A link or a task closes its bracket on its line, so it defines nothing and the cut moves on.
    @Test func linksAndTasksDontStopTheCuts() {
        let text = "[The guide](https://swift.org) says so.\n\n- [ ] to do\n- [x] done\n\nAfter the tasks.\n\nStill arriv"
        let cut = MarkdownDocument.streamingCut(in: text)
        #expect(cut.map { String(text[$0...]) } == "Still arriv")
        expectSplitParsesTheSame(text)
    }

    /// A link still being written leaves its bracket open until its line ends; the cuts go on
    /// once it closes.
    @Test func aLinkStillArrivingDoesntStopTheCuts() {
        var stream = MarkdownDocument.Stream()
        _ = stream.blocks(for: "Intro.\n\n[The gui")
        let text = "Intro.\n\n[The guide](https://swift.org) says so.\n\nNext"
        #expect(stream.blocks(for: text) == MarkdownDocument(parsing: text).blocks)
        #expect(stream.parsedLength == text.utf8.count - "Next".utf8.count)
    }

    /// A label left open at a line's end can wrap onto the next line and define a reference,
    /// which applies to the whole reply: no cut is safe.
    @Test func aLabelOpenAtTheLineEndStopsTheCuts() {
        for text in ["[foo bar]\n\nMore.\n\n[foo\nbar]: /url\n\nNext", "[a\\]b c]\n\nMore.\n\n> [a\\]b\n> c]: /url\n\nNext"] {
            #expect(MarkdownDocument.streamingCut(in: text) == nil, "\(text)")
        }
    }

    /// A `[` left open in code (a JSON array, a nested list literal) defines nothing, so the cut
    /// moves past the code block. A wrapped label after the fence closes still stops the cuts.
    @Test func anOpenBracketInCodeDoesntStopTheCuts() {
        for text in [
            "Here is the data:\n\n```json\n[\n  {\"id\": 1}\n]\n```\n\nMore text.\n\nTail",
            "Rows:\n\n- ```python\n  rows = [\n      [1, 2,\n       3],\n  ]\n  ```\n\nMore text.\n\nTail",
            "> ```\n> [\n>   1\n> ]\n> ```\n\nMore text.\n\nTail",
        ] {
            let cut = MarkdownDocument.streamingCut(in: text)
            #expect(cut.map { String(text[$0...]) } == "Tail", "\(text)")
            expectSplitParsesTheSame(text)
        }
        let text = "```\n[\n```\n\nText [foo bar].\n\n[foo\nbar]: /url\n\nNext"
        #expect(MarkdownDocument.streamingCut(in: text) == nil)
    }

    /// A reply as it streams in, one character at a time: every prefix splits the same way it
    /// parses whole.
    @Test func everyPrefixOfAReplyParsesTheSameSplit() {
        let reply = """
        Here's what I found about **Swift 6.4 concurrency** and how it applies to your project.

        ## Highlights

        - `@concurrent` functions now run on the global executor by default
        - Default actor isolation can be set per module with `SWIFT_DEFAULT_ACTOR_ISOLATION`

        1. Turn on complete checking
        2. Adopt `MainActor` default isolation for the app target

        > Tip: enable the upcoming features one at a time.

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
        |---|---|---|
        | Strict concurrency | minimal | complete |

        Then *run the tests* and ship it. See [the guide](https://swift.org) for more.

        ---

        That's all.
        """
        var prefix = ""
        for character in reply {
            prefix.append(character)
            expectSplitParsesTheSame(prefix)
        }
    }
}
