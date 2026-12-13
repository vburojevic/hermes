import Foundation

/// The last Talk turn the gateway couldn't turn into words (`voice.transcribeLost`,
/// `docs/voice.md` §9.3): its audio, kept so Try Again can send it again, and why it was lost.
/// It lives here, apart from the transcriber, so when it's kept and when it's let go are tested.
public struct LostTalkTurn: Sendable {
    private var kept: (audio: Data, reason: String)?

    public init() {}

    public var audio: Data? { kept?.audio }
    public var reason: String? { kept?.reason }

    /// The turn's whole recording was refused, so its words are lost: keep its audio.
    /// `stream` is Hermes's message for the live stream that failed first, if one did.
    public mutating func lost(_ audio: Data, refusal: any Error, stream: String? = nil) {
        kept = (audio, Self.reason(refusal: refusal, stream: stream))
    }

    /// Words came for a turn, live or whole. An older lost turn is behind the conversation
    /// now: sending it later would answer out of order.
    public mutating func heard(_ words: String) {
        if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { kept = nil }
    }

    /// The person moved on, or the kept audio was sent again and heard.
    public mutating func forget() {
        kept = nil
    }

    /// Why the words were lost. The whole recording's refusal is what lost them, and Hermes's
    /// words for it name what the person can fix; the live stream's message stands in only when
    /// the refusal has no words of its own.
    static func reason(refusal: any Error, stream: String?) -> String {
        let problem = Problem.of(refusal)
        if let stream, !stream.isEmpty, problem.id == "bot.httpBare" { return stream }
        return Problem.shortCause(of: problem)
    }
}
