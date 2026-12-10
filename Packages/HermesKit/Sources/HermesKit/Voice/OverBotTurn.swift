import Foundation

/// Talk with the gateway's words (`docs/voice.md` §4.2): a turn heard over the Bot. The gateway
/// hears only an open turn, so a near voice that lowers the Bot opens one, and its words ("stop")
/// can stop it. It lives here, apart from the engine, so when that turn opens and when it's
/// dropped are tested.
///
/// - A dip the Bot comes back from (`restore`: no words, a cough) drops the turn, so the room
///   never streams on to the gateway.
/// - A turn the person stopped the Bot with is theirs: it ends as any other.
/// - When the Bot goes quiet on its own, a turn with no words and nobody talking is dropped.
public struct OverBotTurn: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        /// Open a turn on the gateway (`personStarted`).
        case open
        /// Drop it unheard (`dropTurn`).
        case drop
    }

    /// A turn opened over the Bot is still open.
    public private(set) var isOpen = false

    public init() {}

    /// The ears decided `action`; `botSpeaking` is whether the Bot still speaks after it.
    public mutating func decided(_ action: TalkEars.Decision.Action?, botSpeaking: Bool) -> Step? {
        switch action {
        case .duck? where botSpeaking:
            guard !isOpen else { return nil }
            isOpen = true
            return .open
        case .restore? where botSpeaking:
            guard isOpen else { return nil }
            isOpen = false
            return .drop
        case .discardHeard?:
            // The engine drops the turn for this itself.
            isOpen = false
            return nil
        default:
            return nil
        }
    }

    /// The Bot went quiet. `keptWords`: the ears took what was heard over it as the person's
    /// turn. `personTalking`: they're still talking, so the turn is theirs as it goes on.
    public mutating func botStopped(keptWords: Bool, personTalking: Bool) -> Step? {
        guard isOpen else { return nil }
        isOpen = false
        return keptWords || personTalking ? nil : .drop
    }
}
