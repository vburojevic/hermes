import Foundation
import Testing
@testable import HermesKit

/// Directives the way Hermes Desktop reads them, and boards from Desktop in a reply
/// (`docs/chat.md` §3): a `::blocks{id="…"}` line becomes a board, read as Markdown text.
@Suite("Transcript directives")
struct TranscriptDirectiveTests {
    private static let board = #"::blocks{id="670759fe"}"#

    // MARK: - The grammar

    @Test func readsNameAndAttributesInBothQuotes() {
        let found = TranscriptDirective.all(in: #"Before ::preview{path="a b.html" title='Plan'} after ::blocks{id="670759fe"}"#)
        #expect(found.map(\.name) == ["preview", "blocks"])
        #expect(found[0].attributes == ["path": "a b.html", "title": "Plan"])
        #expect(found[1].attributes == ["id": "670759fe"])
    }

    @Test func needsWhitespaceOrTheStartBeforeIt() {
        #expect(TranscriptDirective.all(in: #"word::blocks{id="670759fe"}"#).isEmpty)
        #expect(TranscriptDirective.all(in: #"::blocks{id="670759fe"}"#).count == 1)
        #expect(TranscriptDirective.all(in: "line\n::preview").map(\.name) == ["preview"])
    }

    @Test func aNameIsLowercaseAndBracesAreOptional() {
        #expect(TranscriptDirective.all(in: "::Blocks{id=\"670759fe\"}").isEmpty)
        let bare = TranscriptDirective.all(in: "::preview")
        #expect(bare.map(\.name) == ["preview"])
        #expect(bare.first?.attributes == [:])
    }

    @Test func aKeyGivenTwiceKeepsItsFirstValue() {
        #expect(TranscriptDirective.attributes(#"id="aaaaaaaa" id="bbbbbbbb""#) == ["id": "aaaaaaaa"])
    }

    @Test func aBoardLineIsOneBlocksDirectiveWithAStoreID() {
        #expect(TranscriptDirective.boardID(inLine: Substring(Self.board)) == "670759fe")
        #expect(TranscriptDirective.boardID(inLine: "  ::blocks{id='670759fe'}\t") == "670759fe")
        #expect(TranscriptDirective.boardID(inLine: #"::blocks{id="../etc"}"#) == nil)
        #expect(TranscriptDirective.boardID(inLine: #"::blocks{id="670759FE"}"#) == nil)
        #expect(TranscriptDirective.boardID(inLine: #"::blocks{name="670759fe"}"#) == nil)
        #expect(TranscriptDirective.boardID(inLine: #"See ::blocks{id="670759fe"}"#) == nil)
        #expect(TranscriptDirective.boardID(inLine: #"::blocks{id="670759fe"} ::blocks{id="0badc0de"}"#) == nil)
        #expect(TranscriptDirective.boardID(inLine: #"::preview{id="670759fe"}"#) == nil)
    }

    // MARK: - In a reply

    @Test func aBoardLineSplitsTheReply() {
        let text = "I put it on a board.\n\n\(Self.board)\n\nWant a cheaper train?"
        #expect(ReplySplitter.split(text) == [
            .markdown("I put it on a board."), .blocks(id: "670759fe"), .markdown("Want a cheaper train?"),
        ])
    }

    @Test func theSameBoardTwiceShowsOnce() {
        let text = "\(Self.board)\nand again\n\(Self.board)"
        #expect(ReplySplitter.split(text) == [.blocks(id: "670759fe"), .markdown("and again")])
    }

    @Test func aBoardInACodeFenceStaysCode() {
        let text = "```\n\(Self.board)\n```"
        #expect(ReplySplitter.split(text) == [.markdown(text)])
    }

    @Test func aBoardInsideASentenceOrWithABadIDStaysText() {
        let sentence = "The tag looks like \(Self.board) in Desktop."
        #expect(ReplySplitter.split(sentence) == [.markdown(sentence)])
        let bad = #"::blocks{id="not-a-board"}"#
        #expect(ReplySplitter.split(bad) == [.markdown(bad)])
    }

    @Test func aBoardStillArrivingIsHeldBack() {
        for partial in ["::", "::blo", "::blocks{", #"::blocks{id="67"#] {
            #expect(ReplySplitter.split("Here it is:\n\(partial)", streaming: true) == [.markdown("Here it is:")])
        }
        // Once the line ends, or the reply does, it stops waiting.
        #expect(ReplySplitter.split("Here it is:\n\(Self.board)\n", streaming: true) == [.markdown("Here it is:"), .blocks(id: "670759fe")])
        #expect(ReplySplitter.split("Here it is:\n::blo") == [.markdown("Here it is:\n::blo")])
    }

    @Test func widgetsBesideABoardAreUnchanged() throws {
        let widget = #"::widget{id="w_3kq9x2" alt="Lunch order"}"#
        let segments = ReplySplitter.split("\(widget)\n\(Self.board)")
        #expect(segments.count == 2)
        guard case .widget(let directive) = segments[0] else { Issue.record("not a widget"); return }
        #expect(directive.id == "w_3kq9x2")
        #expect(segments[1] == .blocks(id: "670759fe"))
    }

    @Test func readableTextLeavesTheTagOut() {
        let text = "I put it on a board.\n\n\(Self.board)\n\nWant a cheaper train?"
        #expect(ReplySplitter.readableText(text) == "I put it on a board.\n\nWant a cheaper train?")
    }

    // MARK: - The plugin's route

    private static func json(_ status: Int, _ text: String) -> LoopbackServer.Answer {
        .page(status, "application/json", Data(text.utf8))
    }

    @Test func readsABoardsMarkdownForTheBotsProfile() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /api/plugins/hermes-genui/blocks/670759fe/markdown")
                ? Self.json(200, #"{"markdown":"**Lisbon trip budget**\n\nTotal: 1,840 €"}"#)
                : Self.json(404, #"{"detail":"Not Found"}"#)
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        #expect(try await client.genuiBoardMarkdown(id: "670759fe", profile: "travel") == "**Lisbon trip budget**\n\nTotal: 1,840 €")
        #expect(try await client.genuiBoardMarkdown(id: "670759fe", profile: nil).hasPrefix("**Lisbon"))
        #expect(server.requests == [
            "GET /api/plugins/hermes-genui/blocks/670759fe/markdown?profile=travel HTTP/1.1",
            "GET /api/plugins/hermes-genui/blocks/670759fe/markdown HTTP/1.1",
        ])
    }

    @Test(arguments: [
        (404, #"{"detail":"Plugin not found"}"#, GenuiBoard.Unavailable.pluginOff),
        (404, #"{"detail":"Not Found"}"#, .notInstalled),
        (404, #"{"detail":"No such API endpoint"}"#, .notInstalled),
        (404, #"{"error":"not found"}"#, .gone),
        (400, #"{"error":"version must be a number 1 or up"}"#, .invalid),
        (500, #"{"error":"text writer unavailable"}"#, .writerUnavailable),
        (200, #"{"blocks":[]}"#, .writerUnavailable),
        (500, #"{"detail":"Internal Server Error"}"#, .failed),
        (401, #"{"detail":"Unauthorized"}"#, .failed),
    ] as [(Int, String, GenuiBoard.Unavailable)])
    func eachRefusalHasItsReason(status: Int, body: String, reason: GenuiBoard.Unavailable) async throws {
        let server = try await LoopbackServer.start { _, _ in Self.json(status, body) }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        do {
            _ = try await client.genuiBoardMarkdown(id: "670759fe", profile: nil)
            Issue.record("expected a refusal")
        } catch {
            #expect(GenuiBoard.unavailable(error) == reason)
        }
    }

    @Test func aNetworkErrorIsAFailure() {
        #expect(GenuiBoard.unavailable(URLError(.notConnectedToInternet)) == .failed)
    }
}
