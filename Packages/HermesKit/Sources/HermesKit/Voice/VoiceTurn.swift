import Foundation

/// A spoken turn's extras on `prompt.submit` (`docs/voice.md` §4.1, §10;
/// `tui_gateway/contracts/prompt_voice.py`):
/// - `surface: "voice-live"`, so Hermes knows it's a conversation;
/// - `voice_context`, the recent spoken exchange, which Hermes adds to the model's input only;
/// - `voice_turn`, Hermes Voice's turns, which run on the gateway's voice model (a Realtime
///   delegation doesn't set it);
/// - `interrupted`, when the person cut the last reply off;
/// - `voice_aside`, when the words were said aloud as an aside (`VoiceAside`).
public struct VoiceTurn: Sendable, Equatable {
    public var isVoiceTurn: Bool
    public var context: String
    public var interrupted: Bool
    public var aside: VoiceAside?

    public init(isVoiceTurn: Bool = true, context: String = "", interrupted: Bool = false, aside: VoiceAside? = nil) {
        self.isVoiceTurn = isVoiceTurn
        self.context = context
        self.interrupted = interrupted
        self.aside = aside
    }

    /// Hermes keeps at most this much of `voice_context`.
    public static let contextLimit = 6000

    public var submitParams: [String: JSONValue] {
        var params: [String: JSONValue] = ["surface": .string("voice-live")]
        if isVoiceTurn { params["voice_turn"] = .bool(true) }
        if !context.isEmpty { params["voice_context"] = .string(context) }
        if interrupted { params["interrupted"] = .bool(true) }
        if let aside { params["voice_aside"] = aside.wire }
        return params
    }

    /// `session.steer` or `session.redirect` params for words said aloud during a running turn:
    /// `correction` (`SessionWire.correction`) plus `voice_aside`. Hermes never guesses an aside
    /// from the turn it lands in. `interrupted` belongs to `prompt.submit` only: these params
    /// forbid unknown keys and answer 4000 (`tui_gateway/contracts/sessions.py`).
    public static func correctionParams(_ correction: [String: JSONValue], aside: VoiceAside) -> [String: JSONValue] {
        var params = correction
        params["voice_aside"] = aside.wire
        return params
    }

    /// "User: …" / "Voice assistant: …" lines, oldest first, as Hermes Desktop builds them: the
    /// newest that fit in the limit, each cut to 1200 characters.
    public static func context(_ lines: [(isUser: Bool, text: String)]) -> String {
        var kept: [String] = []
        var size = 0
        for line in lines.reversed() {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let entry = (line.isUser ? "User: " : "Voice assistant: ") + String(text.prefix(1200))
            guard size + entry.count + 1 <= contextLimit else { break }
            kept.append(entry)
            size += entry.count + 1
        }
        return kept.reversed().joined(separator: "\n")
    }
}

/// Words said aloud to a voice chat, marked by the surface that heard them (hermes-agent
/// `agent/voice_turn_route.py`): `live` when a live voice (GPT-Live, Grok Voice, Gemini Live,
/// ElevenLabs) already answered aloud, `chained` for standard Voice Chat, where Hermes still owes
/// the spoken answer. The row the words become shows them plainly.
public struct VoiceAside: Sendable, Equatable {
    public enum Mode: String, Sendable {
        case live, chained
    }

    public var mode: Mode

    public init(_ mode: Mode) { self.mode = mode }

    public static let live = VoiceAside(.live)
    public static let chained = VoiceAside(.chained)

    /// `{"spoken": true, "mode": …}`, the only shape Hermes accepts.
    public var wire: JSONValue { .object(["spoken": .bool(true), "mode": .string(mode.rawValue)]) }
}
