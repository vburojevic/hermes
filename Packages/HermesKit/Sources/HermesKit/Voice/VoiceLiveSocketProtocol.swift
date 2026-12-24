import Foundation
import os

// Pure wire protocol, framing, host policy, pre-warm grant caching, reconnection and quota
// fallback for the WebSocket PCM live voice engines (Grok Voice, ElevenLabs, Gemini Live;
// `docs/voice.md` §4.1a, §10). Lives in HermesKit so every rule is unit-tested without audio
// hardware or live vendor calls.

// MARK: - Local mock host policy

/// Decides when a Debug build may accept loopback (`127.0.0.1` / `localhost`) vendor WebSocket
/// URLs from `POST /api/audio/voice-live/session`. Release builds NEVER allow loopback vendor
/// sockets; Debug builds allow them ONLY when the backend itself is loopback AND matches the
/// explicit `-HERMES_BOOTSTRAP_BACKEND` launch origin.
public enum VoiceLiveLocalHostPolicy {
    public static func allows(
        isDebug: Bool,
        backendURL: URL,
        bootstrapBackendURL: URL?
    ) -> Bool {
        guard isDebug,
              LocalMockGuard.isLoopback(backendURL),
              let bootstrapBackendURL,
              LocalMockGuard.isLoopback(bootstrapBackendURL),
              LocalMockGuard.sameOrigin(backendURL, bootstrapBackendURL) else {
            return false
        }
        return true
    }
}

// MARK: - In-memory pre-warm token grant cache

/// Memory-only pre-warm cache for short-lived vendor WebSocket grants (`VoiceLiveSocketAnswer`,
/// whose `VoiceLiveToken` prints and reflects as `<redacted>`). Never persisted to disk,
/// UserDefaults, or Keychain.
///
/// TTLs match Hermes Desktop (`lib/voice-live-grant.ts`): 90 s for Gemini Live, 240 s for Grok
/// Voice and ElevenLabs, clamped to `expiresAt - expirySafetyMargin` when the server gives an
/// earlier expiry. Grants are single-use and cleared immediately on any config, mode, voice,
/// auth, history, or connection change.
public struct VoiceLiveGrantCache: Sendable {
    public struct Key: Hashable, Sendable {
        public var workspaceID: UUID
        public var profile: String
        public var engine: VoiceLiveEngine

        public init(workspaceID: UUID, profile: String?, engine: VoiceLiveEngine) {
            self.workspaceID = workspaceID
            self.profile = profile ?? ""
            self.engine = engine
        }
    }

    /// Snapshot of every setting and conversation state baked into a minted grant. Any change
    /// invalidates the cached grant automatically even before an explicit clear runs.
    public struct Fingerprint: Equatable, Sendable {
        public var backendURL: String
        public var mode: String?
        public var auth: String?
        public var source: String?
        public var runsOnNous: Bool
        public var model: String?
        public var voice: String?
        public var turnDetection: String?
        public var googleSearch: Bool
        public var credentialRevision: UInt64
        public var historyHash: Int

        public init(
            backendURL: String,
            mode: String? = nil,
            auth: String? = nil,
            source: String? = nil,
            runsOnNous: Bool = false,
            model: String? = nil,
            voice: String? = nil,
            turnDetection: String? = nil,
            googleSearch: Bool = false,
            credentialRevision: UInt64 = 0,
            history: [JSONValue] = []
        ) {
            self.backendURL = backendURL
            self.mode = mode
            self.auth = auth
            self.source = source
            self.runsOnNous = runsOnNous
            self.model = model
            self.voice = voice
            self.turnDetection = turnDetection
            self.googleSearch = googleSearch
            self.credentialRevision = credentialRevision
            self.historyHash = Self.hashHistory(history)
        }

        public static func hashHistory(_ history: [JSONValue]) -> Int {
            var hasher = Hasher()
            hasher.combine(history.count)
            for item in history {
                hasher.combine(item)
            }
            return hasher.finalize()
        }
    }

    private struct Entry: Sendable {
        var answer: VoiceLiveSocketAnswer
        var fingerprint: Fingerprint
        var validUntil: Date
    }

    /// Safety margin subtracted from server `expires_at` so a nearly-expired token is never used.
    public static let expirySafetyMargin: TimeInterval = 5

    private var entries: [Key: Entry] = [:]

    public init() {}

    /// Desktop TTL for pre-warmed socket grants: 90 s Gemini, 240 s Grok/ElevenLabs, nil for WebRTC.
    public static func ttl(for engine: VoiceLiveEngine) -> TimeInterval? {
        switch engine {
        case .gptLive: nil
        case .geminiLive: 90
        case .grokLive, .elevenLabsLive: 240
        }
    }

    public var count: Int { entries.count }

    /// Stores a minted socket grant in memory. Does nothing for non-socket engines or already
    /// expired answers.
    public mutating func store(
        _ answer: VoiceLiveSocketAnswer,
        for key: Key,
        fingerprint: Fingerprint,
        now: Date = .now
    ) {
        guard answer.engine == key.engine, let ttl = Self.ttl(for: key.engine) else { return }
        var deadline = now.addingTimeInterval(ttl)
        if let serverExpiry = answer.expiresAt {
            deadline = min(deadline, serverExpiry.addingTimeInterval(-Self.expirySafetyMargin))
        }
        guard deadline > now else {
            entries.removeValue(forKey: key)
            return
        }
        entries[key] = Entry(answer: answer, fingerprint: fingerprint, validUntil: deadline)
    }

    /// Consumes and returns a valid cached grant if present, unexpired, and matching `fingerprint`.
    /// Stale or mismatched entries are removed immediately.
    public mutating func take(
        for key: Key,
        fingerprint: Fingerprint,
        now: Date = .now
    ) -> VoiceLiveSocketAnswer? {
        guard let entry = entries.removeValue(forKey: key) else { return nil }
        guard entry.validUntil > now, entry.fingerprint == fingerprint else { return nil }
        return entry.answer
    }

    /// Returns true if an unexpired grant matching `fingerprint` is currently cached (without consuming).
    public func hasValidGrant(for key: Key, fingerprint: Fingerprint, now: Date = .now) -> Bool {
        guard let entry = entries[key] else { return false }
        return entry.validUntil > now && entry.fingerprint == fingerprint
    }

    /// Drops every cached grant for `workspaceID` (and optionally one `profile` or `engine`).
    public mutating func clear(workspaceID: UUID, profile: String? = nil, engine: VoiceLiveEngine? = nil) {
        entries = entries.filter { key, _ in
            guard key.workspaceID == workspaceID else { return true }
            if let profile, key.profile != profile { return true }
            if let engine, key.engine != engine { return true }
            return false
        }
    }

    public mutating func clearAll() {
        entries.removeAll()
    }
}

// MARK: - Grok Voice & ElevenLabs wire protocol (OpenAI Realtime style)

/// Pure frame builder and decoder for Grok Voice and ElevenLabs Realtime WebSockets.
public enum RealtimeSocketWire {
    public struct SampleRates: Sendable, Equatable {
        public var input: Int
        public var output: Int

        public init(input: Int, output: Int) {
            self.input = input
            self.output = output
        }
    }

    public enum InboundEvent: Sendable, Equatable {
        case sessionCreated
        case sessionUpdated
        case speechStarted(itemID: String?, audioStartMS: Int?)
        case speechStopped
        case inputAudioCommitted
        case inputTranscriptDelta(itemID: String?, delta: String)
        /// Grok's guess at the whole utterance so far. Each one replaces the last.
        case inputTranscriptUpdated(itemID: String?, transcript: String)
        case inputTranscriptCompleted(itemID: String?, transcript: String)
        case outputItemAdded(itemID: String?, itemType: String?)
        case outputAudioDelta(itemID: String?, pcm16: Data)
        case outputAudioDone(itemID: String?)
        case outputTranscriptDelta(itemID: String?, delta: String)
        case outputTranscriptDone(itemID: String?, transcript: String)
        case functionCallDone(name: String, callID: String, arguments: JSONValue?)
        case responseDone(status: String?)
        case truncated(itemID: String?, audioEndMS: Int?)
        /// `message` is the provider's own text, for the person only: it never goes in a log
        /// (`RealtimeSocketStartupGate.safeErrorCategory`).
        case error(code: String?, message: String?, isSessionLimit: Bool)
        case ignored
    }

    /// ElevenLabs closes an idle socket after 60 s; liveness checks trigger at this interval.
    public static let elevenLabsIdleTimeout: TimeInterval = 60

    /// Resolves input and output PCM16 mono sample rates from `session_update`, falling back to the
    /// engine's canonical rates (Grok 16 kHz / 16 kHz, ElevenLabs 24 kHz / 24 kHz).
    public static func sampleRates(for engine: VoiceLiveEngine, sessionUpdate: JSONValue?) -> SampleRates {
        let fallback = engine.inputSampleRate ?? 24_000
        let audio = sessionUpdate?["session"]?["audio"]
        let input = audio?["input"]?["format"]?["rate"]?.truncatedIntValue ?? fallback
        let output = audio?["output"]?["format"]?["rate"]?.truncatedIntValue ?? fallback
        return SampleRates(
            input: (8_000...48_000).contains(input) ? input : fallback,
            output: (8_000...48_000).contains(output) ? output : fallback
        )
    }

    public static func audioAppendFrame(pcm16: Data) -> JSONValue {
        .object([
            "type": .string("input_audio_buffer.append"),
            "audio": .string(pcm16.base64EncodedString()),
        ])
    }

    /// Empty audio append keepalive for ElevenLabs (sent after 45 s without outbound traffic).
    public static func emptyKeepAliveFrame() -> JSONValue {
        .object([
            "type": .string("input_audio_buffer.append"),
            "audio": .string(""),
        ])
    }

    /// Frames that instruct the vendor voice to speak `text` verbatim:
    /// - Grok Voice: a `force_message` assistant item (spoken immediately).
    /// - ElevenLabs: a user `<system>Say this to the user now, word for word, then stop: …</system>`
    ///   item (escaped via `VoiceLiveCall.systemTagged`) followed by `response.create`.
    public static func speakVerbatimFrames(engine: VoiceLiveEngine, text: String) -> [JSONValue] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        switch engine {
        case .grokLive:
            return [
                .object([
                    "type": .string("conversation.item.create"),
                    "item": .object([
                        "type": .string("force_message"),
                        "role": .string("assistant"),
                        "content": .array([
                            .object(["type": .string("output_text"), "text": .string(trimmed)]),
                        ]),
                    ]),
                ]),
            ]
        case .elevenLabsLive:
            let wrapped = VoiceLiveCall.systemTagged("Say this to the user now, word for word, then stop: \(trimmed)")
            return [
                .object([
                    "type": .string("conversation.item.create"),
                    "item": .object([
                        "type": .string("message"),
                        "role": .string("user"),
                        "content": .array([
                            .object(["type": .string("input_text"), "text": .string(wrapped)]),
                        ]),
                    ]),
                ]),
                .object(["type": .string("response.create")]),
            ]
        case .gptLive, .geminiLive:
            return []
        }
    }

    /// Silent status note (`Status (do not read out): …`) wrapped in `<system>` with no `response.create`.
    public static func systemNoteFrame(_ text: String) -> JSONValue? {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return .object([
            "type": .string("conversation.item.create"),
            "item": .object([
                "type": .string("message"),
                "role": .string("user"),
                "content": .array([
                    .object(["type": .string("input_text"), "text": .string(VoiceLiveCall.systemTagged(collapsed))]),
                ]),
            ]),
        ])
    }

    /// `function_call_output` item, plus `response.create` when `respond` is true.
    public static func toolOutputFrames(callID: String, output: JSONValue, respond: Bool) -> [JSONValue] {
        let encoded: String
        if let data = try? JSONEncoder().encode(output), let text = String(data: data, encoding: .utf8) {
            encoded = text
        } else {
            encoded = "{}"
        }
        var frames: [JSONValue] = [
            .object([
                "type": .string("conversation.item.create"),
                "item": .object([
                    "type": .string("function_call_output"),
                    "call_id": .string(callID),
                    "output": .string(encoded),
                ]),
            ]),
        ]
        if respond {
            frames.append(.object(["type": .string("response.create")]))
        }
        return frames
    }

    /// Truncates the active assistant audio item at the heard millisecond offset on barge-in.
    public static func truncateFrame(itemID: String, audioEndMS: Int) -> JSONValue {
        .object([
            "type": .string("conversation.item.truncate"),
            "item_id": .string(itemID),
            "content_index": .number(0),
            "audio_end_ms": .number(Double(max(0, audioEndMS))),
        ])
    }

    /// Normalizes `steer_hermes` arguments so both `message` (upstream `live_delegation.py`) and
    /// `instruction` (mock / alternate tool schemas) populate `message`.
    public static func normalizeToolArguments(name: String, arguments: JSONValue?) -> JSONValue? {
        var parsed = arguments
        if case .string(let raw)? = arguments {
            parsed = JSONValue.parse(raw)
        }
        guard name == VoiceLiveDelegation.Tool.steer.rawValue,
              case .object(var fields)? = parsed else {
            return parsed
        }
        let existing = fields["message"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existing.isEmpty, let instruction = fields["instruction"] {
            fields["message"] = instruction
            return .object(fields)
        }
        return parsed
    }

    public static func decode(_ json: JSONValue) -> InboundEvent {
        guard let type = json["type"]?.stringValue else { return .ignored }
        switch type {
        case "session.created":
            return .sessionCreated
        case "session.updated":
            return .sessionUpdated
        case "input_audio_buffer.speech_started":
            return .speechStarted(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                audioStartMS: json["audio_start_ms"]?.truncatedIntValue
            )
        case "input_audio_buffer.speech_stopped":
            return .speechStopped
        case "input_audio_buffer.committed":
            return .inputAudioCommitted
        case "conversation.item.input_audio_transcription.delta":
            return .inputTranscriptDelta(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                delta: json["delta"]?.stringValue ?? ""
            )
        case "conversation.item.input_audio_transcription.updated":
            return .inputTranscriptUpdated(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                transcript: json["transcript"]?.stringValue ?? json["delta"]?.stringValue ?? ""
            )
        case "conversation.item.input_audio_transcription.completed":
            return .inputTranscriptCompleted(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                transcript: json["transcript"]?.stringValue ?? ""
            )
        case "response.output_item.added":
            return .outputItemAdded(
                itemID: nonEmpty(json["item"]?["id"]?.stringValue ?? json["item_id"]?.stringValue),
                itemType: json["item"]?["type"]?.stringValue
            )
        case "response.output_audio.delta", "response.audio.delta":
            guard let b64 = json["delta"]?.stringValue, !b64.isEmpty,
                  let data = Data(base64Encoded: b64) else { return .ignored }
            return .outputAudioDelta(itemID: nonEmpty(json["item_id"]?.stringValue), pcm16: data)
        case "response.output_audio.done", "response.audio.done":
            return .outputAudioDone(itemID: nonEmpty(json["item_id"]?.stringValue))
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            return .outputTranscriptDelta(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                delta: json["delta"]?.stringValue ?? ""
            )
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            return .outputTranscriptDone(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                transcript: json["transcript"]?.stringValue ?? ""
            )
        case "response.function_call_arguments.done":
            guard let name = nonEmpty(json["name"]?.stringValue),
                  let callID = nonEmpty(json["call_id"]?.stringValue) else { return .ignored }
            return .functionCallDone(
                name: name,
                callID: callID,
                arguments: normalizeToolArguments(name: name, arguments: json["arguments"])
            )
        case "response.done":
            return .responseDone(status: json["response"]?["status"]?.stringValue)
        case "conversation.item.truncated":
            return .truncated(
                itemID: nonEmpty(json["item_id"]?.stringValue),
                audioEndMS: json["audio_end_ms"]?.truncatedIntValue
            )
        case "error":
            let code = json["error"]?["code"]?.stringValue
            let lowered = code?.lowercased() ?? ""
            let isLimit = lowered == "session_expired" || lowered == "session_limit"
            return .error(code: code, message: VoicePreview.providerMessage(in: json), isSessionLimit: isLimit)
        default:
            return .ignored
        }
    }

    public static func classifyEndReason(
        closeCode: Int,
        sawSessionLimitError: Bool,
        elapsed: TimeInterval,
        limit: TimeInterval?
    ) -> VoiceLiveCall.EndReason {
        if sawSessionLimitError { return .sessionLimit }
        return VoiceLiveCall.EndReason(closeCode: closeCode, elapsed: elapsed, limit: limit)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - Gemini Live wire protocol (`BidiGenerateContentConstrained`)

/// Pure frame builder and decoder for Google's Gemini Live bidirectional WebSocket API.
public enum GeminiLiveWire {
    /// Fallback model when the configured Gemini model fails with quota or unavailability.
    public static let fallbackModel = "gemini-2.5-flash-native-audio-latest"
    public static let inputSampleRate = 16_000
    public static let defaultOutputSampleRate = 24_000

    public enum InboundEvent: Sendable, Equatable {
        case setupComplete
        case sessionResumptionUpdate(handle: String?, resumable: Bool)
        case goAway(timeLeft: String?)
        case interrupted
        case inputTranscription(text: String)
        case outputTranscription(text: String)
        case outputAudio(pcm16: Data, sampleRate: Int)
        case generationComplete
        case turnComplete
        case toolCall(id: String, name: String, arguments: JSONValue?)
        case toolCallCancellation(ids: [String])
    }

    /// Builds the required first `{setup: {model, ...}}` message for Gemini Live.
    public static func setupFrame(
        model: String,
        voice: String?,
        turnDetection: String = "balanced",
        googleSearch: Bool = false,
        noSearch: Bool = false,
        resumeHandle: String? = nil
    ) -> JSONValue {
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        var generationConfig: [String: JSONValue] = [
            "responseModalities": .array([.string("AUDIO")]),
        ]
        if let voice, !voice.isEmpty {
            generationConfig["speechConfig"] = .object([
                "voiceConfig": .object([
                    "prebuiltVoiceConfig": .object(["voiceName": .string(voice)]),
                ]),
            ])
        }

        let (endSensitivity, silenceMS): (String, Int) = switch turnDetection.lowercased() {
        case "patient": ("END_SENSITIVITY_LOW", 1200)
        case "snappy": ("END_SENSITIVITY_HIGH", 400)
        default: ("END_SENSITIVITY_UNSPECIFIED", 700)
        }

        var sessionResumption: [String: JSONValue] = [:]
        if let resumeHandle, !resumeHandle.isEmpty {
            sessionResumption["handle"] = .string(resumeHandle)
        }

        var tools: [JSONValue] = [
            .object([
                "functionDeclarations": .array([
                    .object([
                        "name": .string(VoiceLiveDelegation.Tool.ask.rawValue),
                        "description": .string("Hand a task or question to Hermes."),
                        "behavior": .string("NON_BLOCKING"),
                        "parameters": .object([
                            "type": .string("OBJECT"),
                            "properties": .object([
                                "request": .object(["type": .string("STRING")]),
                            ]),
                            "required": .array([.string("request")]),
                        ]),
                    ]),
                    .object([
                        "name": .string(VoiceLiveDelegation.Tool.steer.rawValue),
                        "description": .string("Change the task Hermes is working on."),
                        "behavior": .string("NON_BLOCKING"),
                        "parameters": .object([
                            "type": .string("OBJECT"),
                            "properties": .object([
                                "message": .object(["type": .string("STRING")]),
                            ]),
                            "required": .array([.string("message")]),
                        ]),
                    ]),
                    .object([
                        "name": .string(VoiceLiveDelegation.Tool.cancel.rawValue),
                        "description": .string("Stop the task Hermes is working on."),
                        "behavior": .string("NON_BLOCKING"),
                        "parameters": .object([
                            "type": .string("OBJECT"),
                            "properties": .object([:]),
                        ]),
                    ]),
                ]),
            ]),
        ]
        if googleSearch && !noSearch {
            tools.append(.object(["googleSearch": .object([:])]))
        }

        return .object([
            "setup": .object([
                "model": .string(modelPath),
                "generationConfig": .object(generationConfig),
                "inputAudioTranscription": .object([:]),
                "outputAudioTranscription": .object([:]),
                "sessionResumption": .object(sessionResumption),
                "realtimeInputConfig": .object([
                    "automaticActivityDetection": .object([
                        "endOfSpeechSensitivity": .string(endSensitivity),
                        "silenceDurationMs": .number(Double(silenceMS)),
                    ]),
                ]),
                "tools": .array(tools),
            ]),
        ])
    }

    public static func audioInputFrame(pcm16: Data, sampleRate: Int = inputSampleRate) -> JSONValue {
        .object([
            "realtimeInput": .object([
                "audio": .object([
                    "mimeType": .string("audio/pcm;rate=\(sampleRate)"),
                    "data": .string(pcm16.base64EncodedString()),
                ]),
            ]),
        ])
    }

    /// `toolResponse` frame. Routine delegation status acknowledgements (`working`, `steered`,
    /// `cancelled`) and non-responding outputs carry `scheduling: "SILENT"`.
    public static func toolResponseFrame(
        callID: String,
        name: String,
        output: JSONValue,
        respond: Bool
    ) -> JSONValue {
        let responseObject: JSONValue = if case .object = output {
            output
        } else {
            .object(["result": output])
        }
        let silent = !respond || output["status"] != nil
        var entry: [String: JSONValue] = [
            "id": .string(callID),
            "name": .string(name),
            "response": responseObject,
            "scheduling": .string(silent ? "SILENT" : "WHEN_IDLE"),
        ]
        if !silent && output["error"] != nil {
            entry["scheduling"] = .string("WHEN_IDLE")
        }
        return .object([
            "toolResponse": .object([
                "functionResponses": .array([.object(entry)]),
            ]),
        ])
    }

    /// Spoken task result turn (`[Task result] …`) with `turnComplete: true`.
    public static func taskResultFrame(_ text: String) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return .object([
            "clientContent": .object([
                "turns": .array([
                    .object([
                        "role": .string("user"),
                        "parts": .array([.object(["text": .string("[Task result] \(trimmed)")])]),
                    ]),
                ]),
                "turnComplete": .bool(true),
            ]),
        ])
    }

    /// Quiet task progress turn (`[Task status] …`) with `turnComplete: false` so Gemini notes
    /// progress without speaking it unprompted.
    public static func taskStatusFrame(_ text: String) -> JSONValue? {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return .object([
            "clientContent": .object([
                "turns": .array([
                    .object([
                        "role": .string("user"),
                        "parts": .array([.object(["text": .string("[Task status] \(collapsed)")])]),
                    ]),
                ]),
                "turnComplete": .bool(false),
            ]),
        ])
    }

    /// Parses `rate=24000` from a Gemini `audio/pcm;rate=24000` mimeType, falling back to 24 kHz.
    public static func parsePCMOutputRate(mimeType: String?) -> Int {
        guard let mimeType else { return defaultOutputSampleRate }
        for part in mimeType.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed.hasPrefix("rate="), let value = Int(trimmed.dropFirst(5)), (8_000...48_000).contains(value) {
                return value
            }
        }
        return defaultOutputSampleRate
    }

    public static func decode(_ json: JSONValue) -> [InboundEvent] {
        var events: [InboundEvent] = []
        if json["setupComplete"] != nil {
            events.append(.setupComplete)
        }
        if let resumption = json["sessionResumptionUpdate"] {
            let handle = resumption["newHandle"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let resumable = resumption["resumable"]?.boolValue ?? (handle != nil)
            events.append(.sessionResumptionUpdate(handle: handle, resumable: resumable))
        }
        if let goAway = json["goAway"] {
            events.append(.goAway(timeLeft: goAway["timeLeft"]?.stringValue))
        }
        if let content = json["serverContent"] {
            if content["interrupted"]?.boolValue == true {
                events.append(.interrupted)
            }
            if let text = content["inputTranscription"]?["text"]?.stringValue, !text.isEmpty {
                events.append(.inputTranscription(text: text))
            }
            if let text = content["outputTranscription"]?["text"]?.stringValue, !text.isEmpty {
                events.append(.outputTranscription(text: text))
            }
            if case .array(let parts)? = content["modelTurn"]?["parts"] {
                for part in parts {
                    guard let inline = part["inlineData"],
                          let mime = inline["mimeType"]?.stringValue,
                          mime.lowercased().hasPrefix("audio/pcm"),
                          let b64 = inline["data"]?.stringValue, !b64.isEmpty,
                          let data = Data(base64Encoded: b64) else { continue }
                    events.append(.outputAudio(pcm16: data, sampleRate: parsePCMOutputRate(mimeType: mime)))
                }
            }
            if content["generationComplete"]?.boolValue == true {
                events.append(.generationComplete)
            }
            if content["turnComplete"]?.boolValue == true {
                events.append(.turnComplete)
            }
        }
        if case .array(let calls)? = json["toolCall"]?["functionCalls"] {
            for call in calls {
                guard let id = call["id"]?.stringValue, !id.isEmpty,
                      let name = call["name"]?.stringValue, !name.isEmpty else { continue }
                let args = RealtimeSocketWire.normalizeToolArguments(name: name, arguments: call["args"])
                events.append(.toolCall(id: id, name: name, arguments: args))
            }
        }
        if case .array(let ids)? = json["toolCallCancellation"]?["ids"] {
            let cancelled = ids.compactMap(\.stringValue).filter { !$0.isEmpty }
            if !cancelled.isEmpty {
                events.append(.toolCallCancellation(ids: cancelled))
            }
        }
        return events
    }
}

// MARK: - Gemini quota fallback & resumption reconnection policies

/// Quota / model fallback progression for Gemini Live startup:
/// 1. Initial attempt: configured `model` and `googleSearch`.
/// 2. First fallback: drop Google Search (`noSearch = true`, same model) if search was enabled.
/// 3. Second fallback: fall back to `gemini-2.5-flash-native-audio-latest` with `noSearch = true`.
public struct GeminiQuotaFallback: Sendable, Equatable {
    public private(set) var model: String
    public let googleSearchEnabled: Bool
    public private(set) var noSearch: Bool

    public init(model: String, googleSearch: Bool) {
        self.model = model.isEmpty ? VoiceLiveEngine.geminiLive.defaultModel : model
        self.googleSearchEnabled = googleSearch
        self.noSearch = false
    }

    /// True for errors that warrant trying `noSearch` or `fallbackModel`. Never retries missing
    /// credentials, rejected API keys, disallowed hosts, or cancellation.
    public static func isRetryableError(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let classified = VoiceLiveError.classify(error) {
            switch classified {
            case .missingCredential, .apiKeyRejected, .hostNotAllowed:
                return false
            case .refused(let message), .badRequest(let message):
                return indicatesQuotaOrModelIssue(message)
            case .noAnswer:
                return false
            }
        }
        if case BackendClient.Failure.rateLimited = error { return true }
        if case BackendClient.Failure.http(let status, let message) = error {
            if status == 429 { return true }
            if let message, indicatesQuotaOrModelIssue(message) { return true }
        }
        return false
    }

    public static func isRetryableClose(code: Int, reason: String?) -> Bool {
        if code == 1008 || code == 1011 { return true }
        if let reason, indicatesQuotaOrModelIssue(reason) { return true }
        return false
    }

    public static func indicatesQuotaOrModelIssue(_ text: String) -> Bool {
        let lower = text.lowercased()
        let signals = [
            "quota", "resource_exhausted", "resource exhausted", "429", "rate limit",
            "google_search", "google search", "search grounding",
            "model not found", "not found for api version", "not supported for bidi",
            "unsupported model", "overloaded",
        ]
        return signals.contains { lower.contains($0) }
    }

    /// Advances to the next fallback configuration, returning `true` if another attempt should run.
    public mutating func advance() -> Bool {
        if googleSearchEnabled && !noSearch {
            noSearch = true
            return true
        }
        if model != GeminiLiveWire.fallbackModel {
            noSearch = true
            model = GeminiLiveWire.fallbackModel
            return true
        }
        return false
    }
}

/// Auto-reconnection policy for Gemini Live (`goAway` + `resume_handle`, up to 4 attempts per call).
///
/// The 4-reconnect budget is preserved across resumed `setupComplete` transitions within a call so
/// repeated short-lived `goAway` sessions cannot bypass the limit or mint grants indefinitely.
public struct GeminiReconnectPolicy: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case reconnect(attempt: Int, delaySeconds: TimeInterval)
        case end(VoiceLiveCall.EndReason)
    }

    public static let maxAttempts = 4

    public private(set) var attempts = 0
    public private(set) var completedResumes = 0

    public init() {}

    /// Records that a socket completed setup. Preserves `attempts` across resumptions within the
    /// same call so the 4-reconnect cap always holds.
    public mutating func noteConnected(isResume: Bool = false) {
        if isResume {
            completedResumes += 1
        }
    }

    public mutating func nextAction(
        closeCode: Int,
        closeReason: String?,
        sawGoAway: Bool,
        goAwayTimeLeft: String?,
        hasResumeHandle: Bool,
        userInitiated: Bool
    ) -> Action {
        if userInitiated { return .end(.closed) }
        let reasonLower = closeReason?.lowercased() ?? ""
        if reasonLower.contains("session limit") || reasonLower.contains("session_limit") {
            return .end(.sessionLimit)
        }
        if sawGoAway, Self.isZeroTimeLeft(goAwayTimeLeft), !hasResumeHandle {
            return .end(.sessionLimit)
        }
        if closeCode == 1000 && !sawGoAway {
            return .end(.closed)
        }
        guard attempts < Self.maxAttempts else {
            return .end(.connectionLost)
        }
        attempts += 1
        // On explicit goAway with a resume handle, reconnect immediately; otherwise back off gently.
        let delay: TimeInterval = (sawGoAway && hasResumeHandle) ? 0 : min(4.0, pow(2.0, Double(attempts - 1)) * 0.5)
        return .reconnect(attempt: attempts, delaySeconds: delay)
    }

    private static func isZeroTimeLeft(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "0s" || trimmed == "0" || trimmed == "0ms"
    }
}

// MARK: - Vendor WebSocket transport actor

/// Secure, ephemeral WebSocket client for Grok Voice, ElevenLabs and Gemini Live.
///
/// Re-validates the vendor host against `VoiceLiveHosts`, opens the socket via
/// `VoiceLiveSocketAnswer.connection` (never storing or logging tokens, subprotocols or
/// token-bearing URLs), enforces `SameOriginRedirects`, and reports clean close codes and reasons.
public actor VendorWebSocket {
    public enum Event: Sendable, Equatable {
        case message(JSONValue)
        case closed(code: Int, reason: String?)
    }

    public enum Failure: Error, Sendable {
        case notConnected
        case hostNotAllowed(VoiceLiveEngine)
    }

    private final class Delegate: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: State())

        private struct State {
            var closeCode: Int?
            var closeReason: String?
            var opened = false
            var openContinuation: CheckedContinuation<Void, any Error>?
        }

        func waitForOpen() async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let already: Result<Void, any Error>? = state.withLock { state in
                        if state.opened { return .success(()) }
                        if let code = state.closeCode {
                            return .failure(NSError(domain: "VendorWebSocket", code: code))
                        }
                        state.openContinuation = continuation
                        return nil
                    }
                    if let already { continuation.resume(with: already) }
                }
            } onCancel: {
                self.cancelOpen(with: CancellationError())
            }
        }

        func cancelOpen(with error: any Error) {
            let continuation: CheckedContinuation<Void, any Error>? = state.withLock { state in
                if state.closeCode == nil { state.closeCode = 1000 }
                defer { state.openContinuation = nil }
                return state.openContinuation
            }
            continuation?.resume(throwing: error)
        }

        var closeInfo: (code: Int, reason: String?) {
            state.withLock { ($0.closeCode ?? 1006, $0.closeReason) }
        }

        func urlSession(
            _ session: URLSession,
            webSocketTask: URLSessionWebSocketTask,
            didOpenWithProtocol protocol: String?
        ) {
            let continuation: CheckedContinuation<Void, any Error>? = state.withLock { state in
                state.opened = true
                defer { state.openContinuation = nil }
                return state.openContinuation
            }
            continuation?.resume()
        }

        func urlSession(
            _ session: URLSession,
            webSocketTask: URLSessionWebSocketTask,
            didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
            reason: Data?
        ) {
            let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
            let continuation: CheckedContinuation<Void, any Error>? = state.withLock { state in
                state.closeCode = closeCode.rawValue
                state.closeReason = reasonText
                defer { state.openContinuation = nil }
                return state.openContinuation
            }
            continuation?.resume(throwing: NSError(domain: "VendorWebSocket", code: closeCode.rawValue))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let code: Int
            if let wsTask = task as? URLSessionWebSocketTask, wsTask.closeCode != .invalid {
                code = wsTask.closeCode.rawValue
            } else {
                code = 1006
            }
            let continuation: CheckedContinuation<Void, any Error>? = state.withLock { state in
                if state.closeCode == nil { state.closeCode = code }
                defer { state.openContinuation = nil }
                return state.openContinuation
            }
            if let error {
                // Strip any URL-bearing userInfo by wrapping only domain and code.
                let ns = error as NSError
                continuation?.resume(throwing: NSError(domain: ns.domain, code: ns.code))
            } else {
                continuation?.resume(throwing: NSError(domain: "VendorWebSocket", code: code))
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let from = task.originalRequest?.url, let to = request.url,
                  SameOriginRedirects.allows(from: from, to: to) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    private let session: URLSession
    private let delegate: Delegate
    private let task: URLSessionWebSocketTask
    private var closed = false
    private let encoder = JSONEncoder()

    /// Opens a vendor WebSocket for `answer`, re-checking `VoiceLiveHosts` before creating the task.
    /// When `requireLocalHostOnly` is true, public vendor hosts are refused even if `allowLocalHosts`
    /// is true (used by loopback/mock isolation boundaries).
    public init(
        answer: VoiceLiveSocketAnswer,
        allowLocalHosts: Bool = false,
        requireLocalHostOnly: Bool = false
    ) throws {
        if requireLocalHostOnly {
            let scheme = answer.url.scheme?.lowercased()
            guard allowLocalHosts,
                  (scheme == "ws" || scheme == "wss"),
                  VoiceLiveLoopbackPolicy.isLoopbackHost(answer.url) else {
                throw Failure.hostNotAllowed(answer.engine)
            }
        }
        guard VoiceLiveHosts.allows(answer.url, engine: answer.engine, allowLocal: allowLocalHosts) else {
            throw Failure.hostNotAllowed(answer.engine)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        let delegate = Delegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task: URLSessionWebSocketTask = answer.connection { url, protocols in
            if protocols.isEmpty {
                session.webSocketTask(with: url)
            } else {
                session.webSocketTask(with: url, protocols: protocols)
            }
        }
        task.maximumMessageSize = 16 * 1024 * 1024
        self.session = session
        self.delegate = delegate
        self.task = task
    }

    /// Starts the WebSocket handshake and waits until the connection opens.
    public func connect() async throws {
        task.resume()
        try await delegate.waitForOpen()
    }

    public func send(_ frame: JSONValue) async throws {
        guard !closed else { throw Failure.notConnected }
        let data = try encoder.encode(frame)
        let text = String(decoding: data, as: UTF8.self)
        try await task.send(.string(text))
    }

    /// Sends a WebSocket ping and returns true if the peer answered.
    public func ping() async -> Bool {
        guard !closed else { return false }
        return await withCheckedContinuation { continuation in
            task.sendPing { error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    /// Streams incoming JSON frames until the socket closes, ending with `.closed(code:reason:)`.
    public nonisolated func events() -> AsyncStream<Event> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let work = Task {
                await self.receiveLoop(continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private func receiveLoop(_ continuation: AsyncStream<Event>.Continuation) async {
        while !Task.isCancelled && !closed {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let raw): data = raw
                @unknown default: continue
                }
                if let json = JSONValue.parse(data) {
                    continuation.yield(.message(json))
                }
            } catch {
                break
            }
        }
        let info = delegate.closeInfo
        let code = task.closeCode != .invalid ? task.closeCode.rawValue : info.code
        let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 } ?? info.reason
        continuation.yield(.closed(code: code, reason: reason))
    }

    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure) {
        guard !closed else { return }
        closed = true
        delegate.cancelOpen(with: CancellationError())
        task.cancel(with: code, reason: nil)
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Loopback Isolation & Dispatch Policy

/// Enforces `VoiceLiveLoopbackPolicy` before both socket pre-warming and live engine dispatch so
/// `-HERMES_REALTIME_LOOPBACK YES` can NEVER POST a session or open an external vendor WebSocket
/// for explicit socket engines or Auto fallback.
public enum VoiceLiveSocketDispatchPolicy {
    public struct Plan: Sendable, Equatable {
        /// Whether background socket grant pre-warming is permitted.
        public var canPrewarmSocket: Bool
        /// Ordered candidates permitted to start (`[]` refuses live voice and falls back cleanly).
        public var candidates: [VoiceLiveEngine]
        /// Optional refusal message when loopback explicitly blocks live dispatch.
        public var refusalMessage: String?

        public init(canPrewarmSocket: Bool, candidates: [VoiceLiveEngine], refusalMessage: String? = nil) {
            self.canPrewarmSocket = canPrewarmSocket
            self.candidates = candidates
            self.refusalMessage = refusalMessage
        }
    }

    public static func plan(
        isDebug: Bool,
        loopbackEnabled: Bool,
        mockHandshakeEnabled: Bool,
        backendURL: URL,
        candidates: [VoiceLiveEngine]
    ) -> Plan {
        guard isDebug, loopbackEnabled else {
            return Plan(canPrewarmSocket: true, candidates: candidates, refusalMessage: nil)
        }
        // Debug loopback NEVER pre-warms socket grants (zero speculative session POSTs).
        switch VoiceLiveLoopbackPolicy.resolve(
            loopbackEnabled: true,
            mockHandshakeEnabled: mockHandshakeEnabled,
            backendURL: backendURL
        ) {
        case .refusedNonMockHost:
            return Plan(
                canPrewarmSocket: false,
                candidates: [],
                refusalMessage: "Realtime loopback mock handshake requires a local mock backend."
            )
        case .isolatedLocalOnly, .mockHandshakeThenLocal, nil:
            // Loopback runs only the local in-app GPT-Live WebRTC loopback — never socket vendor
            // POSTs or external vendor WebSockets, whether explicit socket mode or Auto fallback.
            let localOnly = candidates.filter { !$0.usesSocket }
            if localOnly.isEmpty, !candidates.isEmpty {
                return Plan(
                    canPrewarmSocket: false,
                    candidates: [],
                    refusalMessage: "Debug loopback blocks external live voice sockets."
                )
            }
            return Plan(canPrewarmSocket: false, candidates: localOnly, refusalMessage: nil)
        }
    }
}

// MARK: - Mock Test Network Boundary

/// Strict network boundary for live mock vendor socket tests so a misconfigured `HERMES_MOCK_BACKEND`
/// or a missing mock route can NEVER contact a real backend or open a public vendor socket.
public enum VoiceLiveMockBoundary {
    public enum Violation: Error, Equatable, Sendable {
        case missingBackendURL
        case nonLoopbackBackend
        case unexpectedHTTPStatus(Int)
        case vendorSocketOffMockOrigin
    }

    private final class RefuseRedirectsDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    /// Validates that `raw` is a loopback `http`/`https` URL before any network I/O runs.
    public static func validateBackendURL(_ raw: String?) throws -> URL {
        guard let raw, !raw.isEmpty, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw Violation.missingBackendURL
        }
        guard VoiceLiveLoopbackPolicy.isLoopbackHost(url), LocalMockGuard.isLoopback(url) else {
            throw Violation.nonLoopbackBackend
        }
        return url
    }

    /// Validates that a vendor WebSocket URL returned by the mock points at the exact same loopback
    /// host and port as `backendURL` (refusing public vendor hosts even when `allowLocalHosts` is true).
    public static func validateVendorSocketURL(_ vendorURL: URL, backendURL: URL) throws {
        let vScheme = vendorURL.scheme?.lowercased()
        guard (vScheme == "ws" || vScheme == "wss"),
              VoiceLiveLoopbackPolicy.isLoopbackHost(vendorURL),
              LocalMockGuard.isLoopback(backendURL),
              let vHost = vendorURL.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              let bHost = backendURL.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              vHost == bHost,
              vendorURL.port == backendURL.port else {
            throw Violation.vendorSocketOffMockOrigin
        }
    }

    /// Sends a mock control POST on an ephemeral session that refuses all HTTP redirects and throws
    /// fatally on any non-200 HTTP status.
    public static func postControl(
        backendURL: URL,
        path: String,
        token: String?,
        body: [String: Any]
    ) async throws {
        _ = try validateBackendURL(backendURL.absoluteString)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        let delegate = RefuseRedirectsDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: backendURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            throw Violation.unexpectedHTTPStatus(status)
        }
    }
}

// MARK: - Realtime Socket Turn & Approval Coordinator

/// Coordinates speech onset, live caption preview, final-transcript settlement, overlap capture,
/// and bounded recent spoken context for OpenAI-Realtime-style socket engines (Grok, ElevenLabs).
///
/// Safety invariants:
/// - `speechStarted` captures `isOverBot` BEFORE local playback is flushed so a "yes" spoken over
///   a long bot prompt cannot authorize an approval.
/// - `inputTranscriptDelta` updates only the preview caption and NEVER authorizes or settles a turn.
/// - Assistant output deltas and tool calls NEVER settle unfinished user speech.
/// - `inputTranscriptCompleted` ignores stale or mismatched `item_id`s and settles strictly the
///   matching final transcript (so corrections like `"yes"` -> `"Yes?"` / `"yes, no"` are evaluated
///   on the final text with the original onset identity intact).
public struct RealtimeSocketTurnCoordinator: Sendable {
    public enum Output: Sendable, Equatable {
        case speechStarted(utteranceID: UInt64)
        case caption(heard: String, delta: String, heardOverBot: Bool)
        case settledUserTurn(heardOverBot: Bool)
        case outputDelta(String)
        case outputDone(String)
    }

    private struct SpokenFragment: Sendable, Equatable {
        var isUser: Bool
        var turnID: UInt64?
        var text: String
        var at: Date
    }

    private var tracker = LiveSpeechTurnTracker()
    private var activeOnsetItemID: String?
    private var activeOnsetOverBot = false
    private var activeOnsetOpen = false
    private var retiredItemIDs: Set<String> = []
    private var draftHeard = ""
    private var currentSaying = ""
    private var spokenTurnSequence: UInt64 = 0
    private var fragments: [SpokenFragment] = []
    private var consumedTurnIDs: Set<UInt64> = []

    public init() {}

    public var heard: String { draftHeard }
    public var saying: String { currentSaying }

    public mutating func reset() {
        tracker.reset()
        activeOnsetItemID = nil
        activeOnsetOverBot = false
        activeOnsetOpen = false
        retiredItemIDs.removeAll()
        draftHeard = ""
        currentSaying = ""
        spokenTurnSequence = 0
        fragments.removeAll()
        consumedTurnIDs.removeAll()
    }

    /// Handles `input_audio_buffer.speech_started`. `isOverBot` MUST be sampled BEFORE stopping
    /// local playout so barge-in overlap is preserved through settlement.
    public mutating func handleSpeechStarted(
        itemID: String?,
        audioStartMS: Int?,
        isOverBot: Bool,
        now: Date = .now
    ) -> [Output] {
        let normalizedID = Self.nonEmpty(itemID)
        if let previous = activeOnsetItemID, previous != normalizedID {
            retiredItemIDs.insert(previous)
        }
        var raw: [String: JSONValue] = ["type": .string("input_audio_buffer.speech_started")]
        if let normalizedID { raw["item_id"] = .string(normalizedID) }
        if let audioStartMS { raw["audio_start_ms"] = .number(Double(audioStartMS)) }

        let actions = tracker.ingest(rawEvent: .object(raw), isOverBot: isOverBot, now: now) { _, _, _ in false }
        var outputs: [Output] = []
        for action in actions {
            if case .speechStarted(let uid) = action {
                activeOnsetItemID = normalizedID
                activeOnsetOverBot = isOverBot
                activeOnsetOpen = true
                draftHeard = ""
                outputs.append(.speechStarted(utteranceID: uid))
            }
        }
        // Duplicate onset for the same item still preserves OR'd overlap.
        if outputs.isEmpty, activeOnsetOpen, activeOnsetItemID == normalizedID {
            activeOnsetOverBot = activeOnsetOverBot || isOverBot
        }
        return outputs
    }

    /// Updates preview captions from incremental deltas WITHOUT feeding `LiveSpeechTurnTracker` or
    /// settling any turn for approval authorization.
    public mutating func handleInputTranscriptDelta(
        itemID: String?,
        delta: String,
        isOverBot: Bool
    ) -> [Output] {
        guard !delta.isEmpty else { return [] }
        let normalizedID = Self.nonEmpty(itemID)
        if let normalizedID {
            if retiredItemIDs.contains(normalizedID) { return [] }
            if let openID = activeOnsetItemID, openID != normalizedID { return [] }
        }
        let overBot = activeOnsetOpen ? (activeOnsetOverBot || isOverBot) : isOverBot
        if activeOnsetOpen { activeOnsetOverBot = overBot }
        draftHeard += delta
        currentSaying = ""
        return [.caption(heard: draftHeard, delta: delta, heardOverBot: overBot)]
    }

    /// Authorizes and settles strictly from the matching final `input_audio_transcription.completed`
    /// transcript, preserving the original onset and overlap state.
    ///
    /// Socket approval authorization requires positive onset-to-final correlation: both
    /// `speech_started` and `input_audio_transcription.completed` MUST carry the same non-empty
    /// `item_id`. A bare onset without `item_id` (even the very first turn) or a bare completion
    /// always fails closed (`verifiedUtteranceID == nil`) while keeping captions and context working.
    public mutating func handleInputTranscriptCompleted(
        itemID: String?,
        transcript: String,
        isOverBot: Bool,
        now: Date = .now,
        onPersonTurn: (_ verifiedUtteranceID: UInt64?, _ spoken: String, _ heardOverBot: Bool) -> Bool
    ) -> [Output] {
        let normalizedID = Self.nonEmpty(itemID)
        if let normalizedID {
            if retiredItemIDs.contains(normalizedID) { return [] }
            if activeOnsetOpen, let openID = activeOnsetItemID, openID != normalizedID {
                // Late completion for an earlier/unrelated item: ignore without disturbing active onset.
                retiredItemIDs.insert(normalizedID)
                return []
            }
        }
        let finalText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let overBot = activeOnsetOpen ? (activeOnsetOverBot || isOverBot) : isOverBot
        let positivelyCorrelated: Bool = {
            guard activeOnsetOpen, let openID = activeOnsetItemID, let normalizedID else {
                return false
            }
            return openID == normalizedID
        }()

        if let normalizedID { retiredItemIDs.insert(normalizedID) }
        if let openID = activeOnsetItemID { retiredItemIDs.insert(openID) }
        activeOnsetItemID = nil
        activeOnsetOverBot = false
        activeOnsetOpen = false
        draftHeard = ""

        guard !finalText.isEmpty else {
            // Retire empty onset so a later bare event cannot inherit it.
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("")]),
                isOverBot: overBot,
                now: now
            ) { _, _, _ in false }
            return []
        }

        // Feed the complete final transcript with the correlated item_id and captured overlap.
        var inputEvent: [String: JSONValue] = [
            "type": .string("session.input_transcript.delta"),
            "delta": .string(finalText),
        ]
        if let normalizedID { inputEvent["item_id"] = .string(normalizedID) }
        _ = tracker.ingest(rawEvent: .object(inputEvent), isOverBot: overBot, now: now) { _, _, _ in false }

        var wasConsumed = false
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("")]),
            isOverBot: overBot,
            now: now
        ) { verifiedUID, spoken, settledOverBot in
            // Fail closed unless onset and final completion positively matched on a non-empty item_id.
            let verifiedForCaller: UInt64? = positivelyCorrelated ? verifiedUID : nil
            wasConsumed = onPersonTurn(verifiedForCaller, spoken, settledOverBot)
            return wasConsumed
        }

        spokenTurnSequence &+= 1
        let tid = spokenTurnSequence
        if wasConsumed {
            consumedTurnIDs.insert(tid)
        } else {
            appendFragment(SpokenFragment(isUser: true, turnID: tid, text: finalText, at: now))
        }
        return [.settledUserTurn(heardOverBot: overBot)]
    }

    /// Records assistant spoken output WITHOUT settling or retiring an unfinished user onset.
    public mutating func handleOutputTranscriptDelta(_ delta: String, now: Date = .now) -> [Output] {
        guard !delta.isEmpty else { return [] }
        currentSaying += delta
        appendFragment(SpokenFragment(isUser: false, turnID: nil, text: delta, at: now))
        return [.outputDelta(delta)]
    }

    /// Records final assistant output when deltas were absent, without settling unfinished user input.
    public mutating func handleOutputTranscriptDone(_ transcript: String, now: Date = .now) -> [Output] {
        guard currentSaying.isEmpty, !transcript.isEmpty else { return [] }
        currentSaying = transcript
        appendFragment(SpokenFragment(isUser: false, turnID: nil, text: transcript, at: now))
        return [.outputDone(transcript)]
    }

    public mutating func clearSaying() {
        currentSaying = ""
    }

    /// Bounded recent spoken exchange (last 5 minutes, at most 80 fragments), strictly excluding
    /// consumed approval/clarification turns, formatted for `VoiceTurn.context`.
    public func recentSpokenContext(now: Date = .now) -> String {
        let recent = fragments
            .filter { fragment in
                guard now.timeIntervalSince(fragment.at) < 300 else { return false }
                if let tid = fragment.turnID, consumedTurnIDs.contains(tid) { return false }
                return true
            }
            .suffix(80)
        var grouped: [(isUser: Bool, turnID: UInt64?, text: String)] = []
        for fragment in recent {
            if let last = grouped.last, last.isUser == fragment.isUser, last.turnID == fragment.turnID {
                grouped[grouped.count - 1].text += fragment.text
            } else {
                grouped.append((fragment.isUser, fragment.turnID, fragment.text))
            }
        }
        return VoiceTurn.context(grouped.map { ($0.isUser, $0.text) })
    }

    private mutating func appendFragment(_ fragment: SpokenFragment) {
        fragments.append(fragment)
        if fragments.count > 2000 { fragments.removeFirst(500) }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// Bounded spoken-context and unverified user-turn tracker for Gemini Live (which emits
/// `inputTranscription` without server-side `speech_started` onset correlation, so spoken approvals
/// always fail closed with `utteranceID == nil`).
public struct GeminiTurnCoordinator: Sendable {
    private struct SpokenFragment: Sendable, Equatable {
        var isUser: Bool
        var turnID: UInt64?
        var text: String
        var at: Date
    }

    private var activeUserText = ""
    private var activeUserOverBot = false
    private var activeUserTurnID: UInt64?
    private var currentSaying = ""
    private var turnSequence: UInt64 = 0
    private var fragments: [SpokenFragment] = []
    private var consumedTurnIDs: Set<UInt64> = []

    public init() {}

    public var heard: String { activeUserText }
    public var saying: String { currentSaying }
    public var heardOverBot: Bool { activeUserOverBot }

    public mutating func reset() {
        activeUserText = ""
        activeUserOverBot = false
        activeUserTurnID = nil
        currentSaying = ""
        turnSequence = 0
        fragments.removeAll()
        consumedTurnIDs.removeAll()
    }

    public mutating func appendUserWords(_ delta: String, isOverBot: Bool, now: Date = .now) -> (fullHeard: String, overBot: Bool)? {
        guard !delta.isEmpty else { return nil }
        if activeUserTurnID == nil {
            turnSequence &+= 1
            activeUserTurnID = turnSequence
            activeUserOverBot = isOverBot
        } else {
            activeUserOverBot = activeUserOverBot || isOverBot
        }
        activeUserText += delta
        currentSaying = ""
        appendFragment(SpokenFragment(isUser: true, turnID: activeUserTurnID, text: delta, at: now))
        return (activeUserText, activeUserOverBot)
    }

    public mutating func settleUserTurnIfNeeded(
        onPersonTurn: (_ verifiedUtteranceID: UInt64?, _ spoken: String, _ heardOverBot: Bool) -> Bool
    ) {
        guard !activeUserText.isEmpty else { return }
        let spoken = activeUserText
        let overBot = activeUserOverBot
        let tid = activeUserTurnID
        activeUserText = ""
        activeUserOverBot = false
        activeUserTurnID = nil
        // Gemini has no verified onset: always pass nil so spoken approvals/clarifications fail closed.
        let consumed = onPersonTurn(nil, spoken, overBot)
        if consumed, let tid {
            consumedTurnIDs.insert(tid)
            fragments.removeAll { $0.turnID == tid }
        }
    }

    public mutating func appendOutputWords(_ delta: String, now: Date = .now) {
        guard !delta.isEmpty else { return }
        currentSaying += delta
        appendFragment(SpokenFragment(isUser: false, turnID: nil, text: delta, at: now))
    }

    public func recentSpokenContext(now: Date = .now) -> String {
        let recent = fragments
            .filter { fragment in
                guard now.timeIntervalSince(fragment.at) < 300 else { return false }
                if let tid = fragment.turnID, consumedTurnIDs.contains(tid) { return false }
                return true
            }
            .suffix(80)
        var grouped: [(isUser: Bool, turnID: UInt64?, text: String)] = []
        for fragment in recent {
            if let last = grouped.last, last.isUser == fragment.isUser, last.turnID == fragment.turnID {
                grouped[grouped.count - 1].text += fragment.text
            } else {
                grouped.append((fragment.isUser, fragment.turnID, fragment.text))
            }
        }
        return VoiceTurn.context(grouped.map { ($0.isUser, $0.text) })
    }

    private mutating func appendFragment(_ fragment: SpokenFragment) {
        fragments.append(fragment)
        if fragments.count > 2000 { fragments.removeFirst(500) }
    }
}

// MARK: - Mute-Generation PCM Chunk Gate

/// Generation-tagged outbound PCM gate so muting immediately discards both in-flight capture
/// buffers AND chunks already buffered behind a stalled WebSocket send — neither draining while
/// muted nor leaking stale pre-mute audio after unmuting.
public struct LivePCMChunkGate: Sendable, Equatable {
    public struct Chunk: Sendable, Equatable {
        public let data: Data
        public let generation: UInt64

        public init(data: Data, generation: UInt64) {
            self.data = data
            self.generation = generation
        }
    }

    public private(set) var isMuted: Bool
    public private(set) var generation: UInt64 = 0

    public init(isMuted: Bool = false) {
        self.isMuted = isMuted
    }

    public mutating func setMuted(_ muted: Bool) {
        guard muted != isMuted else { return }
        isMuted = muted
        generation &+= 1
    }

    /// Tags captured PCM for enqueueing, or returns nil while muted.
    public func tagCaptured(_ data: Data) -> Chunk? {
        guard !isMuted, !data.isEmpty else { return nil }
        return Chunk(data: data, generation: generation)
    }

    /// Returns true only if `chunk` may be sent on the WebSocket right now (unmuted AND minted in
    /// the current mute generation).
    public func shouldSend(_ chunk: Chunk) -> Bool {
        !isMuted && chunk.generation == generation && !chunk.data.isEmpty
    }
}

/// Atomic capture-side PCM16 chunker paired with `LivePCMChunkGate` so mute state, generation,
/// and partial-chunk staging live under one lock: a tap callback that races with `setMuted(true)`
/// or `setMuted(false)` can NEVER leave stale pre-mute partial bytes in `pending` to leak into the
/// next unmuted generation.
public struct LivePCMChunkBuffer: Sendable, Equatable {
    public private(set) var gate: LivePCMChunkGate
    public private(set) var chunkBytes: Int
    public private(set) var pending = Data()

    public init(isMuted: Bool = false, chunkBytes: Int = 3200) {
        self.gate = LivePCMChunkGate(isMuted: isMuted)
        self.chunkBytes = max(320, chunkBytes)
    }

    public var isMuted: Bool { gate.isMuted }
    public var generation: UInt64 { gate.generation }

    public mutating func configure(sampleRate: Int) {
        chunkBytes = max(320, (sampleRate / 10) * 2)
        pending.removeAll(keepingCapacity: true)
    }

    public mutating func setMuted(_ muted: Bool) {
        let changed = muted != gate.isMuted
        gate.setMuted(muted)
        if changed || muted {
            pending.removeAll(keepingCapacity: true)
        }
    }

    /// Appends converted PCM16 bytes and slices out full `chunkBytes` chunks tagged with the
    /// current mute generation. If muted, or if `expectedGeneration` does not match the current
    /// generation (a tap captured before a mute transition), discards `pcm16` and clears `pending`.
    public mutating func append(
        _ pcm16: Data,
        expectedGeneration: UInt64? = nil
    ) -> [LivePCMChunkGate.Chunk] {
        guard !gate.isMuted else {
            pending.removeAll(keepingCapacity: true)
            return []
        }
        if let expectedGeneration, expectedGeneration != gate.generation {
            pending.removeAll(keepingCapacity: true)
            return []
        }
        guard !pcm16.isEmpty else { return [] }
        pending.append(pcm16)
        var ready: [LivePCMChunkGate.Chunk] = []
        while pending.count >= chunkBytes {
            let slice = Data(pending.prefix(chunkBytes))
            pending.removeFirst(chunkBytes)
            if let chunk = gate.tagCaptured(slice) {
                ready.append(chunk)
            }
        }
        return ready
    }

    public func shouldSend(_ chunk: LivePCMChunkGate.Chunk) -> Bool {
        gate.shouldSend(chunk)
    }

    public mutating func reset() {
        pending.removeAll()
    }
}

// MARK: - Realtime Socket Startup Gate

/// Startup handshake gate for Grok Voice and ElevenLabs: requires `session_update`, fails
/// immediately on any vendor error or socket close before readiness, and prevents the 3 s grace
/// timer from firing after an explicit error or readiness.
public struct RealtimeSocketStartupGate: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case waiting
        case ready
        case failed
    }

    public private(set) var state: State = .waiting

    public init() {}

    /// Validates that the minted grant includes a `session_update` payload.
    public mutating func begin(hasSessionUpdate: Bool) -> Bool {
        if !hasSessionUpdate {
            state = .failed
            return false
        }
        state = .waiting
        return true
    }

    public mutating func noteSessionUpdated() -> Bool {
        guard state == .waiting else { return false }
        state = .ready
        return true
    }

    public mutating func noteVendorError() -> Bool {
        guard state == .waiting else { return false }
        state = .failed
        return true
    }

    public mutating func noteClosed() -> Bool {
        guard state == .waiting else { return false }
        state = .failed
        return true
    }

    /// Grace timeout fires ONLY when still waiting (never after an explicit vendor error or close).
    public mutating func noteGraceTimeout() -> Bool {
        guard state == .waiting else { return false }
        state = .ready
        return true
    }

    /// Fixed non-sensitive log classification for vendor errors (keeps arbitrary vendor strings out
    /// of public logs).
    public static func safeErrorCategory(isSessionLimit: Bool, duringStartup: Bool) -> String {
        if isSessionLimit { return "session_limit" }
        return duringStartup ? "startup_rejected" : "vendor_error"
    }
}

// MARK: - Scheduled Audio Playout Timeline

/// Tracks exact item boundaries on the `AudioPlayerChain` timeline so barge-in truncates the
/// actually audible item at its exact heard millisecond offset (even when item B is already
/// buffered behind item A) and suppresses late audio deltas for interrupted items.
public struct LivePlayoutTimeline: Sendable, Equatable {
    public struct TruncationTarget: Sendable, Equatable {
        public let itemID: String
        public let heardMS: Int

        public init(itemID: String, heardMS: Int) {
            self.itemID = itemID
            self.heardMS = heardMS
        }
    }

    private struct Segment: Sendable, Equatable {
        var itemID: String
        var startSeconds: TimeInterval
        var endSeconds: TimeInterval
        /// Cumulative audio duration already scheduled for `itemID` in earlier segments before any
        /// underrun gap, so interrupting after an underrun includes prior played audio while
        /// excluding the silence gap itself.
        var priorPlayedSeconds: TimeInterval
    }

    private var scheduledEndSeconds: TimeInterval = 0
    private var segments: [Segment] = []
    private var itemTotalScheduled: [String: TimeInterval] = [:]
    private var suppressedOrder: [String] = []
    private var suppressedSet: Set<String> = []
    private static let maxSuppressed = 64

    public init() {}

    /// Records a scheduled audio chunk for `itemID` on the player timeline. Returns `false` if
    /// `itemID` was previously interrupted (so the caller suppresses late audio).
    public mutating func enqueue(
        itemID: String?,
        durationSeconds: TimeInterval,
        playerCurrentTime: TimeInterval
    ) -> Bool {
        guard durationSeconds > 0 else { return true }
        let key = itemID ?? ""
        if !key.isEmpty, suppressedSet.contains(key) {
            return false
        }
        let nowTime = max(0, playerCurrentTime)
        let start = max(scheduledEndSeconds, nowTime)
        let end = start + durationSeconds
        scheduledEndSeconds = end
        if !key.isEmpty {
            let prior = itemTotalScheduled[key] ?? 0
            if let last = segments.last, last.itemID == key, abs(last.endSeconds - start) < 0.001 {
                segments[segments.count - 1].endSeconds = end
            } else {
                segments.append(Segment(
                    itemID: key,
                    startSeconds: start,
                    endSeconds: end,
                    priorPlayedSeconds: prior
                ))
            }
            itemTotalScheduled[key] = prior + durationSeconds
        }
        return true
    }

    /// Returns whether `itemID` is currently suppressed due to a prior interruption.
    public func isSuppressed(_ itemID: String?) -> Bool {
        guard let itemID, !itemID.isEmpty else { return false }
        return suppressedSet.contains(itemID)
    }

    /// Computes the item actually audible at `playerCurrentTime`, marks all currently scheduled
    /// items as suppressed so late deltas cannot leak after barge-in, and clears the timeline.
    public mutating func interrupt(at playerCurrentTime: TimeInterval) -> TruncationTarget? {
        let nowTime = max(0, playerCurrentTime)
        let target = audibleItem(at: nowTime)
        for segment in segments {
            suppress(segment.itemID)
        }
        segments.removeAll()
        itemTotalScheduled.removeAll()
        scheduledEndSeconds = 0
        return target
    }

    /// Looks up the item audible at `playerCurrentTime` without mutating state.
    public func audibleItem(at playerCurrentTime: TimeInterval) -> TruncationTarget? {
        let nowTime = max(0, playerCurrentTime)
        for segment in segments {
            if nowTime < segment.startSeconds {
                // Either queued to start next (priorPlayedSeconds == 0) or paused inside an
                // underrun gap after earlier audio of the same item (exclude the silence gap).
                let priorMS = Int((segment.priorPlayedSeconds * 1000.0).rounded())
                return TruncationTarget(itemID: segment.itemID, heardMS: max(0, priorMS))
            }
            if nowTime < segment.endSeconds {
                let segDuration = max(0, segment.endSeconds - segment.startSeconds)
                let inSegment = max(0, min(segDuration, nowTime - segment.startSeconds))
                let totalHeardMS = Int(((segment.priorPlayedSeconds + inSegment) * 1000.0).rounded())
                return TruncationTarget(itemID: segment.itemID, heardMS: max(0, totalHeardMS))
            }
        }
        return nil
    }

    public mutating func reset(clearSuppressed: Bool = false) {
        segments.removeAll()
        itemTotalScheduled.removeAll()
        scheduledEndSeconds = 0
        if clearSuppressed {
            suppressedOrder.removeAll()
            suppressedSet.removeAll()
        }
    }

    private mutating func suppress(_ itemID: String) {
        guard !itemID.isEmpty, suppressedSet.insert(itemID).inserted else { return }
        suppressedOrder.append(itemID)
        if suppressedOrder.count > Self.maxSuppressed {
            let evicted = suppressedOrder.removeFirst()
            suppressedSet.remove(evicted)
        }
    }
}

// MARK: - Gemini Setup Attempt Gate & Reconnect Delivery Queue

/// Binds each Gemini socket setup attempt and its timeout timer to a unique monotonic `attemptID`
/// so an earlier attempt's timer can NEVER cancel a subsequent retry or `goAway` reconnect.
public struct GeminiSetupAttemptGate: Sendable, Equatable {
    public private(set) var currentAttemptID: UInt64 = 0
    public private(set) var isReady = false

    public init() {}

    public mutating func beginAttempt() -> UInt64 {
        currentAttemptID &+= 1
        isReady = false
        return currentAttemptID
    }

    public mutating func complete(attemptID: UInt64) -> Bool {
        guard attemptID == currentAttemptID, !isReady else { return false }
        isReady = true
        return true
    }

    public func shouldTimeout(attemptID: UInt64) -> Bool {
        attemptID == currentAttemptID && !isReady
    }

    public mutating func invalidateAll() {
        currentAttemptID &+= 1
        isReady = false
    }
}

/// Buffers Hermes results (`[Task result]`) and status/finished notes (`[Task status]`) while
/// Gemini Live is reconnecting (`goAway` -> next `setupComplete`), delivering each deferred result
/// once followed by its notes on reconnect and discarding everything on cancel or hang-up.
public struct GeminiReconnectQueue: Sendable, Equatable {
    public private(set) var pendingResults: [String] = []
    public private(set) var pendingNotes: [String] = []

    public init() {}

    public mutating func enqueueResult(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if pendingResults.count >= 4 { pendingResults.removeFirst() }
        pendingResults.append(trimmed)
    }

    public mutating func enqueueNote(_ text: String) {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return }
        if pendingNotes.count >= 8 { pendingNotes.removeFirst() }
        pendingNotes.append(collapsed)
    }

    /// Drains deferred results first, then status notes, clearing the queue so each item is sent once.
    public mutating func drainForFlush() -> (results: [String], notes: [String]) {
        let out = (pendingResults, pendingNotes)
        pendingResults.removeAll()
        pendingNotes.removeAll()
        return out
    }

    public mutating func discardAll() {
        pendingResults.removeAll()
        pendingNotes.removeAll()
    }
}

// MARK: - Spoken Answer Capability Prompt Policy

/// Determines whether a live call may invite spoken yes/no approvals or voice clarifications based
/// on whether the active transport provides trustworthy onset correlation (`supportsVerifiedSpokenAnswers`).
/// Gemini Live has no server-side speech-onset event and always fails closed (`utteranceID == nil`),
/// so it uses card-only prompts and omits the spoken yes/no hint.
public enum LiveSpokenPromptPolicy {
    public enum ApprovalMode: Sendable, Equatable {
        case spokenYesOrNo
        case cardOnly
    }

    public enum ApprovalPrompt: Sendable, Equatable {
        case flaggedCardOnly
        case speakWithYesOrNo(target: String)
        case speakCardOnly(target: String)
        case genericCardOnly
    }

    public enum ClarifyMode: Sendable, Equatable {
        case spoken
        case cardOnly
    }

    public static func approvalMode(
        isLive: Bool,
        supportsVerifiedSpokenAnswers: Bool,
        isFlagged: Bool,
        isDisallowed: Bool,
        canSpeakApproval: Bool
    ) -> ApprovalMode {
        guard isLive else { return .spokenYesOrNo }
        guard supportsVerifiedSpokenAnswers, !isFlagged, !isDisallowed, canSpeakApproval else {
            return .cardOnly
        }
        return .spokenYesOrNo
    }

    /// Selects the spoken prompt for an approval in live mode, enforcing the `LiveApprovalGate`
    /// visibility contract: never read out a command or description unless `hasTransportID` is
    /// true and the card is genuinely foreground-visible, unobstructed, and non-overflowing
    /// (`canSpeakApproval == true`).
    public static func approvalPrompt(
        supportsVerifiedSpokenAnswers: Bool,
        hasTransportID: Bool,
        isFlagged: Bool,
        isDisallowed: Bool,
        canSpeakApproval: Bool,
        target: String
    ) -> ApprovalPrompt {
        if isFlagged { return .flaggedCardOnly }
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasTransportID, canSpeakApproval, !trimmedTarget.isEmpty else {
            return .genericCardOnly
        }
        if isDisallowed || !supportsVerifiedSpokenAnswers {
            return .speakCardOnly(target: trimmedTarget)
        }
        return .speakWithYesOrNo(target: trimmedTarget)
    }

    public static func clarifyMode(
        isLive: Bool,
        supportsVerifiedSpokenAnswers: Bool
    ) -> ClarifyMode {
        guard isLive else { return .spoken }
        return supportsVerifiedSpokenAnswers ? .spoken : .cardOnly
    }

    /// Whether a request (`.clarify` / `.choose`) can be answered by voice on the active transport.
    /// Transports without verifiable speech onset (Gemini Live) treat every request as card-only
    /// so `TalkSession` enters `.needsTyping` and renders `RequestCard` with no spoken hint.
    public static func canAnswerRequestByVoice(
        isVoiceAnswerableKind: Bool,
        isLive: Bool,
        supportsVerifiedSpokenAnswers: Bool
    ) -> Bool {
        guard isVoiceAnswerableKind else { return false }
        return !isLive || supportsVerifiedSpokenAnswers
    }
}

// MARK: - Live Approval Prompt Coordinator (Measurement vs Settled Eligibility)

/// Coordinates spoken approval prompts across layout measurement passes so an unmeasured card
/// (empty frame or unknown `CodeBox` overflow on `.onAppear`) NEVER emits a premature card-only
/// prompt before layout settles, while keeping `LiveApprovalGate` authorization strictly disabled
/// until measurement confirms eligibility.
///
/// Guarantees at most one consistent spoken prompt per approval / presentation token.
public struct LiveApprovalPromptCoordinator: Sendable, Equatable {
    public enum Decision: Sendable, Equatable {
        /// Card layout/overflow is still measuring; keep spoken authorization disabled and wait.
        case wait
        /// Already prompted for this approval/presentation; do not emit another prompt.
        case none(clearCardOnlyHint: Bool)
        /// Emit this single consistent spoken prompt and update the card-only hint accordingly.
        case speak(LiveSpokenPromptPolicy.ApprovalPrompt, clearCardOnlyHint: Bool)
    }

    private var pendingTokens: Set<UUID> = []
    private var promptedPresentationKeys: Set<String> = []
    private var promptedApprovalIDs: Set<String> = []

    public init() {}

    public func isMeasurementPending(token: UUID) -> Bool {
        pendingTokens.contains(token)
    }

    public mutating func clearPresentation(token: UUID) {
        pendingTokens.remove(token)
    }

    public mutating func markPrompted(approvalID: String, presentationKey: String? = nil) {
        promptedApprovalIDs.insert(approvalID)
        if let presentationKey {
            promptedPresentationKeys.insert(presentationKey)
        }
    }

    public mutating func evaluate(
        approvalID: String,
        transportID: String?,
        presentationToken: UUID,
        isMeasurementPending: Bool,
        supportsVerifiedSpokenAnswers: Bool,
        isFlagged: Bool,
        isDisallowed: Bool,
        canSpeakApproval: Bool,
        target: String
    ) -> Decision {
        if isMeasurementPending {
            pendingTokens.insert(presentationToken)
            return .wait
        }
        pendingTokens.remove(presentationToken)
        let prompt = LiveSpokenPromptPolicy.approvalPrompt(
            supportsVerifiedSpokenAnswers: supportsVerifiedSpokenAnswers,
            hasTransportID: transportID != nil,
            isFlagged: isFlagged,
            isDisallowed: isDisallowed,
            canSpeakApproval: canSpeakApproval,
            target: canSpeakApproval ? target : ""
        )
        let clearCardOnlyHint: Bool = {
            if case .speakWithYesOrNo = prompt { return true }
            return false
        }()
        let presentationKey = "\(transportID ?? approvalID):\(presentationToken.uuidString)"
        if promptedPresentationKeys.contains(presentationKey) || promptedApprovalIDs.contains(approvalID) {
            return .none(clearCardOnlyHint: clearCardOnlyHint)
        }
        promptedPresentationKeys.insert(presentationKey)
        promptedApprovalIDs.insert(approvalID)
        return .speak(prompt, clearCardOnlyHint: clearCardOnlyHint)
    }

    public mutating func reset() {
        pendingTokens.removeAll()
        promptedPresentationKeys.removeAll()
        promptedApprovalIDs.removeAll()
    }
}

// MARK: - First-Use Privacy & Start Notice Composition

/// Resolves the live call start notice so the actual vendor and credential are ALWAYS disclosed on
/// first use — including when Auto moved on from another engine or a billing fallback occurred —
/// and returns the preference key to mark seen only once the notice actually renders on screen.
public enum LiveVoiceStartNotice {
    public enum Resolution: Sendable, Equatable {
        case none
        /// Dismissible top banner (`LiveNoticeBanner`) for Auto fallback and/or billing fallback,
        /// carrying the first-use provider + credential disclosure when not yet seen.
        case banner(message: String, openKeysFor: VoiceLiveEngine?, privacyKeyToMarkOnDisplay: String?)
        /// Plain first-use provider + credential notice (no fallback/warning).
        case pill(message: String, privacyKeyToMarkOnDisplay: String)
    }

    /// Stable per-engine + per-actual-credential preference key. Reflects `authFallback` when the
    /// session actually runs on a fallback credential (API key or Nous credits).
    public static func explainedKey(
        baseKey: String,
        row: VoiceLiveStatus.Engine?,
        authFallback: VoiceLiveAuthFallback?
    ) -> String {
        let credential: String
        if let fallback = authFallback {
            switch fallback.to {
            case .nous: credential = "nous"
            case .apiKey: credential = "api_key"
            case .subscription: credential = "subscription"
            }
        } else if let source = row?.source, !source.isEmpty {
            credential = source.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        } else if row?.runsOnNous == true {
            credential = "nous"
        } else if row?.auth != "api_key", row?.hasSubscription == true {
            credential = "subscription"
        } else {
            credential = "api_key"
        }
        return credential.isEmpty ? baseKey : "\(baseKey).\(credential)"
    }

    /// Human-readable provider + actual credential disclosure sentence.
    public static func privacySentence(
        for engine: VoiceLiveEngine,
        row: VoiceLiveStatus.Engine?,
        authFallback: VoiceLiveAuthFallback?,
        includeEnginePrefix: Bool = true,
        omitBillingRate: Bool = false
    ) -> String {
        let lead = includeEnginePrefix
            ? String(localized: "\(engine.title): your voice goes to \(engine.vendor)")
            : String(localized: "Your voice goes to \(engine.vendor)")
        if let fallback = authFallback {
            switch fallback.to {
            case .nous:
                return omitBillingRate
                    ? String(localized: "\(lead) on your Nous credits.")
                    : String(localized: "\(lead) on your Nous credits (billed per second).")
            case .apiKey:
                return String(localized: "\(lead) with your \(engine.vendor) API key.")
            case .subscription:
                if let plan = engine.plan {
                    return String(localized: "\(lead) with your \(plan) sign-in.")
                }
                return String(localized: "\(lead) with your \(engine.vendor) sign-in.")
            }
        }
        if let source = row?.source, !source.isEmpty {
            return String(localized: "\(lead) with your \(source).")
        }
        if row?.runsOnNous == true {
            return omitBillingRate
                ? String(localized: "\(lead) on your Nous credits.")
                : String(localized: "\(lead) on your Nous credits (billed per second).")
        }
        if row?.auth != "api_key", row?.hasSubscription == true, let plan = engine.plan {
            return String(localized: "\(lead) with your \(plan) sign-in.")
        }
        return String(localized: "\(lead) through your gateway’s key.")
    }

    public static func resolve(
        engine: VoiceLiveEngine,
        baseExplainedKey: String,
        row: VoiceLiveStatus.Engine?,
        authFallback: VoiceLiveAuthFallback?,
        autoFallbackFrom: VoiceLiveEngine?,
        alreadyExplained: (String) -> Bool
    ) -> Resolution {
        let key = explainedKey(baseKey: baseExplainedKey, row: row, authFallback: authFallback)
        let needsPrivacy = !alreadyExplained(key)
        let billingText = authFallback.flatMap { VoiceLiveCall.authFallbackNotice($0, engine: engine) }

        if let failed = autoFallbackFrom {
            var parts: [String] = [VoiceLiveCall.autoFallback(from: failed, to: engine)]
            if let billingText {
                parts.append(billingText)
            }
            if needsPrivacy {
                parts.append(
                    privacySentence(
                        for: engine,
                        row: row,
                        authFallback: authFallback,
                        includeEnginePrefix: false,
                        omitBillingRate: billingText != nil
                    )
                )
            }
            return .banner(
                message: parts.joined(separator: " "),
                openKeysFor: failed,
                privacyKeyToMarkOnDisplay: needsPrivacy ? key : nil
            )
        }

        if let billingText {
            var parts: [String] = [billingText]
            if needsPrivacy {
                parts.append(
                    privacySentence(
                        for: engine,
                        row: row,
                        authFallback: authFallback,
                        includeEnginePrefix: false,
                        omitBillingRate: true
                    )
                )
            }
            return .banner(
                message: parts.joined(separator: " "),
                openKeysFor: nil,
                privacyKeyToMarkOnDisplay: needsPrivacy ? key : nil
            )
        }

        if needsPrivacy {
            return .pill(
                message: privacySentence(
                    for: engine,
                    row: row,
                    authFallback: authFallback,
                    includeEnginePrefix: true,
                    omitBillingRate: false
                ),
                privacyKeyToMarkOnDisplay: key
            )
        }

        return .none
    }
}
