import Foundation
import Testing
@testable import HermesKit

@Suite("Text for GPT-Live in appends")
struct RealtimeChunksTests {
    @Test func shortTextIsOnePiece() {
        #expect(RealtimeChunks.split("All done. Three files changed.", limit: 1400) == ["All done. Three files changed."])
        #expect(RealtimeChunks.split("", limit: 1400).isEmpty)
    }

    @Test func aLongSentenceKeepsEveryWordAndEachPieceFits() {
        let words = (0..<700).map { "word\($0)" }
        let text = words.joined(separator: " ")
        #expect(text.count > 3 * 1400)
        let pieces = RealtimeChunks.split(text, limit: 1400)
        #expect(pieces.count > 3)
        #expect(pieces.allSatisfy { $0.count <= 1400 })
        #expect(pieces.joined() == text)
        // Cut at spaces: no word is split between two pieces.
        #expect(pieces.flatMap { $0.split(separator: " ").map(String.init) } == words)
    }

    @Test func piecesEndAfterASentenceWhereTheyCan() {
        let text = "First sentence here. Second one is longer than the first. Third."
        let pieces = RealtimeChunks.split(text, limit: 30)
        #expect(pieces.first == "First sentence here. ")
        #expect(pieces.joined() == text)
        #expect(pieces.allSatisfy { $0.count <= 30 })
    }

    @Test func aRunWithNoSpaceIsCutAtTheLimit() {
        let text = String(repeating: "x", count: 25)
        #expect(RealtimeChunks.split(text, limit: 10) == ["xxxxxxxxxx", "xxxxxxxxxx", "xxxxx"])
    }
}
