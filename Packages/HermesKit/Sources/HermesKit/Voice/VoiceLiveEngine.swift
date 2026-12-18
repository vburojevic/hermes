import Foundation

/// The live voice engines Hermes runs (`speech/voice/live_engines.py` `LIVE_ENGINES`): one
/// speech-to-speech model holds the call and hands work to Hermes (`docs/voice.md` §10).
public enum VoiceLiveEngine: String, Sendable, CaseIterable, Hashable {
    /// OpenAI's GPT-Live over WebRTC: the gateway trades the app's SDP offer for the answer.
    case gptLive = "gpt-live"
    /// xAI's Grok Voice over a WebSocket, on a short-lived client secret.
    case grokLive = "grok-live"
    /// Google's Gemini Live over a WebSocket, on a single-use token.
    case geminiLive = "gemini-live"
    /// ElevenLabs Realtime over a WebSocket, on a short-lived client secret.
    case elevenLabsLive = "elevenlabs-live"

    /// The order `auto` tries engines in (`live_engines.py` `AUTO_ORDER`). ElevenLabs runs only
    /// when it's chosen.
    public static let autoOrder: [VoiceLiveEngine] = [.gptLive, .grokLive, .geminiLive]

    /// Reads a configured name the way Hermes does (`normalize_voice_chat_mode`): any case, `_`
    /// for `-`, and the aliases (`openai`, `grok`, `xai`, `gemini`, `11labs`…).
    public init?(normalizing name: String) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
        if let engine = VoiceLiveEngine(rawValue: key) {
            self = engine
            return
        }
        switch key {
        case "gptlive", "live", "openai": self = .gptLive
        case "grok", "groklive", "grok-voice", "xai": self = .grokLive
        case "geminilive", "gemini": self = .geminiLive
        case "elevenlabs", "elevenlabslive", "eleven-live", "11labs": self = .elevenLabsLive
        default: return nil
        }
    }

    /// Key under `voice.*` in Hermes's config.
    public var configSection: String {
        switch self {
        case .gptLive: "gpt_live"
        case .grokLive: "grok_live"
        case .geminiLive: "gemini_live"
        case .elevenLabsLive: "elevenlabs_live"
        }
    }

    /// The engine's name in copy ("GPT-Live").
    public var title: String {
        switch self {
        case .gptLive: "GPT-Live"
        case .grokLive: "Grok Voice"
        case .geminiLive: "Gemini Live"
        case .elevenLabsLive: "ElevenLabs"
        }
    }

    /// The company whose API key runs it.
    public var vendor: String {
        switch self {
        case .gptLive: "OpenAI"
        case .grokLive: "xAI"
        case .geminiLive: "Google"
        case .elevenLabsLive: "ElevenLabs"
        }
    }

    /// The plan a sign-in runs it on, for engines that take one.
    public var plan: String? {
        switch self {
        case .gptLive: "ChatGPT"
        case .grokLive: "SuperGrok / X Premium+"
        case .geminiLive, .elevenLabsLive: nil
        }
    }

    /// The call runs over a vendor WebSocket (`AudioRole.liveSocket`), not WebRTC.
    public var usesSocket: Bool { self != .gptLive }

    public var defaultModel: String {
        switch self {
        case .gptLive: "gpt-live-1.1"
        case .grokLive: "grok-voice-latest"
        case .geminiLive: "gemini-3.8-live"
        case .elevenLabsLive: "eleven_realtime_v1_mini"
        }
    }

    public var defaultVoice: String {
        switch self {
        case .gptLive: "cedar"
        case .grokLive: "ara"
        case .geminiLive: "Kore"
        case .elevenLabsLive: "brian"
        }
    }

    /// The voices Hermes offers for the engine on an API key. ElevenLabs voices come from the
    /// account (`GET /api/audio/elevenlabs/voices`), so its list holds only the default.
    public var voices: [String] {
        switch self {
        case .gptLive:
            ["marin", "cedar", "quartz", "ripple", "vesper", "willow", "stone", "gleam", "meridian", "bossa",
             "tempo", "beacon", "delta", "cinder"]
        case .grokLive:
            ["eve", "ara", "rex", "sal", "leo"]
        case .geminiLive:
            ["Puck", "Kore", "Charon", "Fenrir", "Aoede", "Leda", "Orus", "Zephyr", "Callirrhoe", "Autonoe",
             "Enceladus", "Iapetus", "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi",
             "Laomedeia", "Achernar", "Alnilam", "Schedar", "Gacrux", "Pulcherrima", "Achird",
             "Zubenelgenubi", "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat"]
        case .elevenLabsLive:
            ["brian"]
        }
    }

    /// GPT-Live on a ChatGPT sign-in runs its own model and voices (`live.py` `CHATGPT_LIVE_MODEL`).
    public static let chatGPTModel = "gpt-live-1.1-codex"
    public static let chatGPTVoices = ["sol", "arbor", "breeze", "cove", "ember", "juniper", "maple", "spruce", "vale"]

    /// The microphone's sample rate the engine takes. GPT-Live's is negotiated by WebRTC.
    public var inputSampleRate: Int? {
        switch self {
        case .gptLive: nil
        case .grokLive: 16_000
        case .geminiLive: 16_000
        case .elevenLabsLive: 24_000
        }
    }

    /// The service's hard cap on one call, after which it closes the socket as a normal end.
    public var sessionLimit: TimeInterval? { self == .elevenLabsLive ? 600 : nil }

    /// Send an empty audio append after this long without sending anything, or the service
    /// closes an idle socket (ElevenLabs closes after 60 s).
    public var keepAlive: TimeInterval? { self == .elevenLabsLive ? 45 : nil }
}
