import Foundation
import Testing
@testable import HermesKit

@Suite("What a sentence does after its voice")
struct SpokenFetchTests {
    @Test func audioThatCamePlays() {
        #expect(SpokenFetch.after(buffers: 3, heardAny: false, failed: false, text: "Done.", canFallBack: true) == .play)
        #expect(SpokenFetch.after(buffers: 3, heardAny: true, failed: false, text: "Done.", canFallBack: false) == .play)
    }

    @Test func aFailureFallsBackAndReadsAgainOnlyWhenNothingWasHeard() {
        #expect(SpokenFetch.after(buffers: 0, heardAny: false, failed: true, text: "Done.", canFallBack: true) == .fallBack(readAgain: true))
        #expect(SpokenFetch.after(buffers: 4, heardAny: true, failed: true, text: "Done.", canFallBack: true) == .fallBack(readAgain: false))
        // Audio fetched ahead but not yet played is read again whole by the fallback voice.
        #expect(SpokenFetch.after(buffers: 4, heardAny: false, failed: true, text: "Done.", canFallBack: true) == .fallBack(readAgain: true))
    }

    @Test func noAudioForWordsIsAFailure() {
        // A speak-stream that said start and end and nothing between.
        #expect(SpokenFetch.after(buffers: 0, heardAny: false, failed: false, text: "The backups finished.", canFallBack: true) == .fallBack(readAgain: true))
        #expect(SpokenFetch.after(buffers: 0, heardAny: false, failed: false, text: "The backups finished.", canFallBack: false) == .skip)
    }

    @Test func noAudioForNothingToSayIsFine() {
        #expect(SpokenFetch.after(buffers: 0, heardAny: false, failed: false, text: " … ", canFallBack: true) == .play)
    }

    @Test func withNoOtherVoiceTheSentenceIsSkipped() {
        #expect(SpokenFetch.after(buffers: 0, heardAny: false, failed: true, text: "Done.", canFallBack: false) == .skip)
    }

    @Test func speakableTextHasALetterOrADigit() {
        #expect(SpokenFetch.isSpeakable("Hi"))
        #expect(SpokenFetch.isSpeakable("42"))
        #expect(SpokenFetch.isSpeakable("Привет"))
        #expect(!SpokenFetch.isSpeakable(""))
        #expect(!SpokenFetch.isSpeakable(" — … !"))
    }

    @Test func theFirstAudioDeadlineGrowsWithTheSentenceWithinBounds() {
        #expect(SpokenDeadline.firstAudio(characters: 0) == .seconds(8))
        #expect(SpokenDeadline.firstAudio(characters: 100) == .seconds(12))
        #expect(SpokenDeadline.firstAudio(characters: 10_000) == .seconds(30))
        #expect(SpokenDeadline.betweenBuffers == .seconds(8))
    }
}
