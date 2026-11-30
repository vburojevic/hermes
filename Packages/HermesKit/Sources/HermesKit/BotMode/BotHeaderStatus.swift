import Foundation

/// What the line under a Bot's name in its chat's title says (`docs/bots-groups-skills.md` §1.1,
/// `docs/chat.md` §4a). Its handle while the Bot works: the chat's live line says what it's doing,
/// and the title stays still. When the turn waits for the person, the title says so, in the
/// activity line's words and tone. The app words each state.
public enum BotHeaderStatus: Hashable, Sendable {
    /// `@handle`: idle, or working in this chat.
    case handle
    /// Wrote in the last 90 s, or a worker beat in the last 150 s.
    case activeNow
    /// Working where this chat doesn't show it: answering another Bot, or a background worker.
    case background
    /// The chat's turn waits for an approval, an answer or a key.
    case needsYou(ActivityLine.NeedsYou)

    /// The colour of the words: quiet (the design's tertiary text) unless the Bot is active or
    /// needs the person.
    public enum Tone: Hashable, Sendable {
        case quiet, success, needsYou
    }

    /// - Parameters:
    ///   - line: the chat's activity line (`LiveActivity.line(for:)` in the app). Only a wait for
    ///     the person counts here: the other cases are the chat's live line, never the title's.
    ///   - chatWorks: the chat's turn runs, here or in Hermes's one-shot process.
    ///   - isActive: `BotRoster.isActive`.
    ///   - isBusy: `BotRoster.isBusy`.
    public init(line: ActivityLine?, chatWorks: Bool, isActive: Bool, isBusy: Bool) {
        if case .waiting(let need)? = line {
            self = .needsYou(need)
        } else if chatWorks {
            self = .handle
        } else if isActive {
            self = .activeNow
        } else if isBusy {
            self = .background
        } else {
            self = .handle
        }
    }

    public var tone: Tone {
        switch self {
        case .needsYou: .needsYou
        case .activeNow: .success
        case .handle, .background: .quiet
        }
    }
}
