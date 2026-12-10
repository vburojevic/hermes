import Foundation
import Testing
@testable import HermesKit

struct LostTalkTurnTests {
    static let audio = Data([1, 2, 3])
    static let refusal = BackendClient.Failure.http(400, "The speech provider is out of credit.")

    @Test func theRefusalSaysWhyNotTheStream() {
        var turn = LostTalkTurn()
        turn.lost(Self.audio, refusal: Self.refusal, stream: "live transcription failed: connection reset")
        #expect(turn.reason == "The speech provider is out of credit.")
        #expect(turn.audio == Self.audio)
    }

    @Test func theStreamSaysWhyWhenTheRefusalHasNoWords() {
        var turn = LostTalkTurn()
        turn.lost(Self.audio, refusal: BackendClient.Failure.http(400, nil), stream: "live transcription failed: connection reset")
        #expect(turn.reason == "live transcription failed: connection reset")
    }

    @Test func wordsForALaterTurnLetTheLostOneGo() {
        var turn = LostTalkTurn()
        turn.lost(Self.audio, refusal: Self.refusal)
        turn.heard("What's on the Board today?")
        // The next turn is a cough: nothing to show, and nothing old to send again.
        turn.heard("")
        #expect(turn.reason == nil)
        #expect(turn.audio == nil)
    }

    @Test func anEmptyTurnKeepsTheLostOne() {
        var turn = LostTalkTurn()
        turn.lost(Self.audio, refusal: Self.refusal)
        turn.heard("  ")
        #expect(turn.reason == "The speech provider is out of credit.")
    }
}
