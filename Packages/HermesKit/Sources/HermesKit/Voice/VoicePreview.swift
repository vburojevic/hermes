import Foundation

/// Where a Bot's voice lives in its gateway profile (`docs/voice.md` §6, §10), as Hermes reads it
/// (`tools/tts_tool*.py`, `tools/voice_live.py`): the key under `tts.<provider>` that names the
/// voice, the speed each provider listens to, and the partial configs that change them
/// (`PUT /api/config`, deep-merged by the gateway).
public enum VoiceProfile {
    /// Realtime's voice when the profile names none (`DEFAULT_LIVE_VOICE`).
    public static let defaultRealtimeVoice = "marin"
    /// Hermes's speech provider when the profile names none.
    public static let defaultProvider = "edge"

    /// The key under `tts.<provider>` that names the voice; nil for a provider with none to pick
    /// (NeuTTS speaks from a reference recording).
    public static func voiceKey(for provider: String) -> String? {
        switch provider {
        case "elevenlabs", "xai", "minimax", "mistral": "voice_id"
        case "neutts": nil
        default: "voice"
        }
    }

    /// How a provider reads its speed: its own `tts.<provider>.speed` first, then `tts.speed`
    /// (OpenAI, DeepInfra, Edge, xAI); its own only, at 1 without it (MiniMax, KittenTTS); or
    /// not at all.
    public enum SpeedSource: Sendable, Equatable {
        case ownThenShared, ownOnly, none
    }

    public static func speedSource(for provider: String) -> SpeedSource {
        switch provider {
        case "openai", "deepinfra", "edge", "xai": .ownThenShared
        case "minimax", "kittentts": .ownOnly
        default: .none
        }
    }

    /// The speed the provider speaks at, from the profile's `tts` section.
    public static func speed(in tts: JSONValue?, provider: String) -> Double {
        let own = tts?[provider]?["speed"]?.doubleValue
        let shared = tts?["speed"]?.doubleValue
        switch speedSource(for: provider) {
        case .ownThenShared: return own ?? shared ?? 1
        case .ownOnly: return own ?? 1
        case .none: return shared ?? 1
        }
    }

    /// The provider's voice, from the profile's `tts` section; nil when the provider's default.
    public static func voice(in tts: JSONValue?, provider: String) -> String? {
        guard let key = voiceKey(for: provider), let voice = tts?[provider]?[key]?.stringValue,
              !voice.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return voice
    }

    /// The provider the profile speaks with.
    public static func provider(in tts: JSONValue?) -> String {
        let id = tts?["provider"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return id.isEmpty ? defaultProvider : id
    }

    /// Realtime's voice, from the whole config.
    public static func realtimeVoice(in config: JSONValue?) -> String {
        let voice = config?["voice"]?["gpt_live"]?["voice"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
        return voice.isEmpty ? defaultRealtimeVoice : voice
    }

    public static func realtimeVoicePartial(_ voice: String) -> JSONValue {
        .object(["voice": .object(["gpt_live": .object(["voice": .string(voice)])])])
    }

    public static func providerPartial(_ provider: String) -> JSONValue {
        .object(["tts": .object(["provider": .string(provider)])])
    }

    /// The voice a provider speaks with when its section names none (`DEFAULT_CONFIG` in
    /// `hermes_cli/config_defaults.py`); nil for a provider without one.
    public static func defaultVoice(for provider: String) -> String? {
        switch provider {
        case "edge": "en-US-AriaNeural"
        case "elevenlabs": "pNInz6obpgDQGcFmaJgB"
        case "openai": "alloy"
        case "gemini": "Kore"
        case "xai": "eve"
        case "mistral": "c69964a6-ab8b-4f8a-9465-ec0925096ec8"
        case "minimax": "English_expressive_narrator"
        case "kittentts": "Jasper"
        case "piper": "en_US-lessac-medium"
        case "deepinfra": "default"
        default: nil
        }
    }

    /// The voice `typed` saves: the name as typed, or the provider's default for an empty one.
    /// Hermes reads most providers' voice with `.get(key, DEFAULT)`, so a saved "" would reach
    /// the provider as a voice and every reply would fail to speak. Nil when there's nothing to
    /// save (a provider without a voice to pick, or none to fall back to).
    public static func savedVoice(_ typed: String, provider: String) -> String? {
        guard voiceKey(for: provider) != nil else { return nil }
        let voice = typed.trimmingCharacters(in: .whitespaces)
        return voice.isEmpty ? defaultVoice(for: provider) : voice
    }

    /// Nil when there's nothing to save (`savedVoice`).
    public static func voicePartial(_ voice: String, provider: String) -> JSONValue? {
        guard let key = voiceKey(for: provider), let voice = savedVoice(voice, provider: provider) else { return nil }
        return .object(["tts": .object([provider: .object([key: .string(voice)])])])
    }

    /// `tts.speed`, and the provider's own speed when it reads one, so a speed `hermes setup`
    /// left under `tts.<provider>` doesn't win over the one just picked.
    public static func speedPartial(_ speed: Double, provider: String) -> JSONValue {
        var tts: [String: JSONValue] = ["speed": .number(speed)]
        if speedSource(for: provider) != .none { tts[provider] = .object(["speed": .number(speed)]) }
        return .object(["tts": .object(tts)])
    }
}

/// How a voice preview is made (`docs/voice.md` §6): straight from the provider with the
/// gateway's client-direct settings (`GET /api/audio/voice-config`), through the gateway for the
/// voice the profile has saved (`POST /api/audio/speak`, which takes no voice of its own), or not
/// at all, with the reason.
public enum VoicePreview {
    /// A Realtime (GPT-Live) voice, or a voice for replies and voice messages.
    public enum Kind: Sendable, Equatable {
        case realtime, replies
    }

    public enum Route: Sendable, Equatable {
        case direct(Request)
        case gateway
        case unavailable(Unavailable)
    }

    /// Why a voice has no preview. Its row shows no preview button, and the section's footer
    /// says which voices preview and with what.
    public enum Unavailable: Sendable, Equatable {
        /// GPT-Live's own voices have no twin in OpenAI's speech model, and a Realtime session
        /// costs a call: they're heard in Talk.
        case realtimeOnlyInTalk
        /// Realtime voices preview with OpenAI's speech model, which needs OpenAI as the speech
        /// provider with a key the gateway hands out.
        case realtimeNeedsOpenAI
        /// The gateway speaks only the saved voice, so another voice is picked first.
        case pickFirst
    }

    /// The Realtime voices OpenAI's speech model has too (`gpt-4o-mini-tts`).
    public static let realtimeVoicesWithSpeechTwin: Set<String> = ["marin", "cedar"]
    /// The speech model a Realtime voice previews with.
    public static let realtimePreviewModel = "gpt-4o-mini-tts"

    /// What the preview of `voice` is made with. `savedProvider` and `savedVoice` are the
    /// profile's (`savedVoice` nil for the provider's default); `direct` is voice-config's speech
    /// side, used only when it is for the saved provider, so a preview never sends one provider's
    /// voice to another.
    public static func route(
        voice: String, kind: Kind, savedProvider: String, savedVoice: String?, direct: VoiceConfig.Side?, text: String
    ) -> Route {
        let side = direct.flatMap { $0.isDirect && $0.provider == savedProvider ? $0 : nil }
        switch kind {
        case .realtime:
            guard realtimeVoicesWithSpeechTwin.contains(voice) else { return .unavailable(.realtimeOnlyInTalk) }
            guard let side, side.provider == "openai", side.wire == "openai-speech",
                  let request = Request.openAISpeech(side, voice: voice, text: text, model: realtimePreviewModel) else {
                return .unavailable(.realtimeNeedsOpenAI)
            }
            return .direct(request)
        case .replies:
            // An empty name is the provider's default, which voice-config resolves for the saved voice.
            let named = voice.trimmingCharacters(in: .whitespaces).isEmpty ? (side?.voice ?? "") : voice
            if let side, !named.isEmpty, let request = Request.make(side, voice: named, text: text) { return .direct(request) }
            return isSaved(voice, savedVoice) ? .gateway : .unavailable(.pickFirst)
        }
    }

    /// Whether `voice` is the one the profile has saved; "" stands for the provider's default.
    public static func isSaved(_ voice: String, _ savedVoice: String?) -> Bool {
        voice.trimmingCharacters(in: .whitespaces) == (savedVoice ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// One request to a provider's speech endpoint. The key isn't in it: `urlRequest(key:)`
    /// adds it for the one call.
    public struct Request: Sendable, Equatable {
        public var url: URL
        public var body: JSONValue
        /// The header the key goes in, and how it's written there.
        public var keyHeader: String
        public var keyPrefix: String

        static func make(_ side: VoiceConfig.Side, voice: String, text: String) -> Request? {
            switch side.wire {
            case "openai-speech": openAISpeech(side, voice: voice, text: text, model: side.model ?? realtimePreviewModel)
            case "elevenlabs-tts": elevenLabs(side, voice: voice, text: text)
            default: nil
            }
        }

        static func openAISpeech(_ side: VoiceConfig.Side, voice: String, text: String, model: String) -> Request? {
            guard let base = side.baseURL else { return nil }
            var body: [String: JSONValue] = [
                "model": .string(model), "voice": .string(voice), "input": .string(text), "response_format": .string("wav"),
            ]
            // The speed replies are spoken at, as voice-config resolves it (`tts.openai.speed`, then `tts.speed`).
            if let speed = side.speed, speed != 1 { body["speed"] = .number(min(4, max(0.25, speed))) }
            return Request(url: base.appending(path: "audio/speech"), body: .object(body), keyHeader: "Authorization", keyPrefix: "Bearer ")
        }

        static func elevenLabs(_ side: VoiceConfig.Side, voice: String, text: String) -> Request? {
            guard let base = side.baseURL, !voice.isEmpty else { return nil }
            return Request(
                url: base.appending(path: "text-to-speech").appending(path: voice),
                body: .object(["text": .string(text), "model_id": .string(side.model ?? "eleven_multilingual_v2")]),
                keyHeader: "xi-api-key", keyPrefix: "")
        }

        public func urlRequest(key: String, timeout: TimeInterval = 20) throws -> URLRequest {
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(keyPrefix + key, forHTTPHeaderField: keyHeader)
            request.httpBody = try JSONEncoder.sortedCompact.encode(body)
            return request
        }
    }

    /// Why a preview didn't play.
    public enum Failure: Error, Sendable, Equatable {
        /// The provider answered with an error status, and its message when it sent one.
        case provider(status: Int, message: String?)
        /// The provider answered with no audio.
        case noAudio
        /// The gateway's settings changed and hand out no key now.
        case noKey
    }

    /// The provider's own message in an error body: OpenAI's `{"error": {"message"}}`,
    /// ElevenLabs' `{"detail": {"message"}}` or `{"detail": "…"}`.
    public static func providerMessage(in data: Data) -> String? {
        guard let json = try? JSONValue.decode(data) else { return nil }
        let message = json["error"]?["message"]?.stringValue ?? json["detail"]?["message"]?.stringValue
            ?? json["detail"]?.stringValue ?? json["message"]?.stringValue
        let line = message?.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces)
        return line?.isEmpty == false ? line : nil
    }

    /// Checks a provider's answer and says what kind of audio it is.
    public static func audio(from data: Data, status: Int, contentType: String?) throws(Failure) -> (data: Data, fileExtension: String) {
        guard (200..<300).contains(status) else { throw .provider(status: status, message: providerMessage(in: data)) }
        guard !data.isEmpty else { throw .noAudio }
        return (data, fileExtension(contentType: contentType, data: data))
    }

    /// The file extension for audio, from its type or its first bytes (WAV's `RIFF`, Ogg's
    /// `OggS`), MP3 otherwise.
    public static func fileExtension(contentType: String?, data: Data) -> String {
        let type = (contentType ?? "").lowercased()
        if type.contains("wav") || data.starts(with: Array("RIFF".utf8)) { return "wav" }
        if type.contains("ogg") || data.starts(with: Array("OggS".utf8)) { return "ogg" }
        if type.contains("aac") || type.contains("mp4") || type.contains("m4a") { return "m4a" }
        return "mp3"
    }

    /// The line a failed preview shows: "Couldn't play the preview." and the cause
    /// (`docs/errors.md` §9.4 `voice.botVoice`). `cause` is the short cause of any other error.
    public static func failureText(_ error: any Error, provider: String, cause: (any Error) -> String) -> String {
        let headline = String(localized: "Couldn't play the preview.")
        let reason: String
        switch error as? Failure {
        case .provider(let status, let message)?:
            if let message {
                reason = String(localized: "\(provider) said: \(message)")
            } else if status == 401 || status == 403 {
                reason = String(localized: "\(provider) didn't accept the gateway's key.")
            } else {
                reason = String(localized: "\(provider) answered \(HTTPURLResponse.localizedString(forStatusCode: status)) (\(String(status))).")
            }
        case .noAudio?:
            reason = String(localized: "\(provider) sent no audio.")
        case .noKey?:
            reason = String(localized: "The gateway no longer hands out \(provider)'s key. Check Again.")
        case nil:
            reason = cause(error)
        }
        return headline + " " + reason
    }
}
