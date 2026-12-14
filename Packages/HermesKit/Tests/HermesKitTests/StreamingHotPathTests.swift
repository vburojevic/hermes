import Foundation
import Testing
@testable import HermesKit

/// The fast paths a streaming reply takes on every redraw give the same text as the slow ones
/// they skip (`docs/chat.md` §4).
@Suite("Streaming hot path")
struct StreamingHotPathTests {
    /// Blanks Foundation trims, ASCII and not, and characters it keeps, around words of every kind.
    private static let edges = [
        "", " ", "\t", "\n", "\r\n", "\u{0B}", "\u{0C}", "\r", "\u{85}", "\u{A0}", "\u{2028}",
        "\u{2029}", "\u{3000}", "\u{200B}", "\u{FEFF}", "\u{301}", "e\u{301}", "😀", "👩‍💻", "x",
        "日本", "\u{1680}", "\u{2009}", "\u{202F}", "\u{205F}", "\u{180E}",
    ]

    @Test func trimsLikeFoundation() {
        var cases = Self.edges
        for lead in Self.edges {
            for tail in Self.edges {
                cases.append(lead + tail)
                cases.append(lead + "word" + tail)
                cases.append(lead + " \t" + tail + "\n")
                cases.append("\n " + lead + "a b" + tail + " \n")
            }
        }
        for text in cases {
            #expect(text.trimmedWhitespaceAndNewlines() == text.trimmingCharacters(in: .whitespacesAndNewlines), "\(text.unicodeScalars.map(\.value))")
            #expect(text.trimmedWhitespace() == text.trimmingCharacters(in: .whitespaces), "\(text.unicodeScalars.map(\.value))")
        }
    }

    @Test func trimsRandomTextLikeFoundation() {
        var random = SeededRandom(seed: 7)
        for _ in 0..<2_000 {
            let text = (0..<random.next(upTo: 12)).map { _ in Self.edges[random.next(upTo: Self.edges.count)] }.joined()
            #expect(text.trimmedWhitespaceAndNewlines() == text.trimmingCharacters(in: .whitespacesAndNewlines))
            #expect(text.trimmedWhitespace() == text.trimmingCharacters(in: .whitespaces))
        }
    }

    @Test func searchesFromAnOffset() {
        let text = "MEDIA: then ü and [[audio_as_voice]]"
        #expect(text.containsBytes("MEDIA:", from: 0))
        #expect(!text.containsBytes("MEDIA:", from: 1))
        #expect(text.containsBytes("[[audio_as_voice]]", from: 10))
        #expect(!text.containsBytes("[[audio_as_voice]]", from: text.utf8.count - 17))
        #expect(text.containsBytes("[[audio_as_voice]]", from: text.utf8.count - 18))
        #expect(!text.containsBytes("MEDIA:", from: text.utf8.count))
        #expect(!text.containsBytes("MEDIA:", from: text.utf8.count + 5))
    }

    @Test func aReplyWithoutMediaIsOnlyTrimmed() {
        for text in ["", "  Hello.\n\n", "Plain **reply** with `code`.\n", "\u{A0}Ünïcode ✓\u{3000}"] {
            #expect(AgentAudio.split(text).text == text)
            #expect(AgentAudio.split(text).audio.isEmpty)
            #expect(TranscriptBuilder.cleanAssistantText(text) == text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test func mediaLinesStillBecomeAudioAndLinks() {
        let text = "[[audio_as_voice]]\nHere it is.\n  MEDIA:/tmp/summary.mp3 \nAnd a chart:\nMEDIA:/tmp/chart.png\n"
        let media = AgentAudio.split(text)
        #expect(media.audio == [AgentAudio(path: "/tmp/summary.mp3", isVoice: true)])
        #expect(TranscriptBuilder.cleanAssistantText(media.text) == "Here it is.\nAnd a chart:\n\n![chart.png](/tmp/chart.png)")
    }

    /// Every piece of a reply arrives on its own, with the markers split at every byte: the
    /// snapshot matches reading the whole text line by line.
    @Test func theSnapshotMatchesReadingTheWholeReply() {
        let replies = [
            "Intro.\nMEDIA:/tmp/a.mp3\nAfter.",
            "[[audio_as_voice]]Spoken.\nMEDIA:/tmp/voice.ogg",
            "Look:\n\nMEDIA:/tmp/chart.png\n\nDone.",
            "No files here, just words and ünïcode ✓ and a colon: MEDIA",
            "```\nMEDIA:/tmp/example.mp3\n```\nIn code.",
            "  \u{A0}Spaces around.\u{3000}\n",
        ]
        for reply in replies {
            let bytes = Array(reply.utf8)
            for size in 1...max(1, min(bytes.count, 24)) {
                var live = LiveTurn(id: "t", sessionID: "s")
                var start = 0
                while start < bytes.count {
                    var end = min(bytes.count, start + size)
                    // A piece ends on a character, as the server sends whole characters.
                    while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end += 1 }
                    live.apply(SequencedTurnEvent(seq: nil, event: .textDelta(String(decoding: bytes[start..<end], as: UTF8.self))))
                    start = end
                    expectSnapshotMatches(live)
                }
                #expect(live.pendingText == reply)
            }
        }
    }

    @Test func aReplacedReplyIsReadAgain() {
        var live = LiveTurn(id: "t", sessionID: "s")
        live.apply(SequencedTurnEvent(seq: nil, event: .textDelta("Hello")))
        live.apply(SequencedTurnEvent(seq: nil, event: .finalText("Hello\nMEDIA:/tmp/a.mp3")))
        expectSnapshotMatches(live)
        #expect(live.snapshot.audio.count == 1)
        live.apply(SequencedTurnEvent(seq: nil, event: .completed(output: "Just words.", usage: nil, runtime: nil)))
        #expect(live.snapshot.answer == "Just words.")
        #expect(live.snapshot.audio.isEmpty)

        let stored = AssistantTurn(id: "t", answer: "Earlier\nMEDIA:/tmp/b.mp3")
        let continued = LiveTurn(continuing: stored, sessionID: "s")
        expectSnapshotMatches(continued)
        #expect(continued.snapshot.audio.map(\.path) == ["/tmp/b.mp3"])
    }

    @Test func reasoningGrowsAndIsReplaced() {
        var live = LiveTurn(id: "t", sessionID: "s")
        var expected = ""
        for index in 0..<500 {
            let piece = "step \(index) ü "
            live.apply(SequencedTurnEvent(seq: nil, event: .reasoning(piece, replacing: false)))
            expected += piece
        }
        #expect(reasoning(live) == [expected])
        live.apply(SequencedTurnEvent(seq: nil, event: .reasoning("Rewritten.", replacing: true)))
        #expect(reasoning(live) == ["Rewritten."])
        live.apply(SequencedTurnEvent(seq: nil, event: .reasoning(" More.", replacing: false)))
        #expect(reasoning(live) == ["Rewritten. More."])
        #expect(live.turn.steps.count == 1)
    }

    private func expectSnapshotMatches(_ live: LiveTurn, sourceLocation: SourceLocation = #_sourceLocation) {
        let media = AgentAudio.split(live.pendingText)
        let snapshot = live.snapshot
        #expect(snapshot.answer == TranscriptBuilder.cleanAssistantText(media.text), sourceLocation: sourceLocation)
        #expect(snapshot.audio == media.audio, sourceLocation: sourceLocation)
    }

    private func reasoning(_ live: LiveTurn) -> [String] {
        live.turn.steps.compactMap { step in
            if case .reasoning(_, let text) = step { text } else { nil }
        }
    }
}

/// A small fixed-seed generator, so a failing case can be found again.
private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next(upTo bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(max(1, bound)))
    }
}
