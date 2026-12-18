import Foundation

/// GPT-Live's two data-channel dialects, translated at the wire as Hermes Desktop does
/// (`apps/desktop/src/lib/voice-live-wire.ts`). An API key's call speaks the Live API's
/// `session.*` events; a ChatGPT sign-in's call speaks Codex's frameless bidi protocol, which
/// refuses every `session.*.append`. The app speaks the Live API shape: outbound events follow the
/// protocol the session answer named, inbound events of either dialect decode to the Live API.
public enum VoiceLiveWire {
    /// Codex's cap on one append (`CONTEXT_APPEND_MAX_BYTES`).
    public static let framelessAppendMaxBytes = 500

    /// Live API append → frameless channel: quiet status goes on `commentary`, words to say on
    /// `speakable`.
    static let framelessAppendChannel: [String: String] = [
        "session.commentary.append": "speakable",
        "session.instructions.append": "commentary",
        "session.thinking.append": "commentary",
    ]

    static let framelessRenamed: [String: String] = [
        "session.input_audio.mute": "input_audio.pause",
        "session.input_audio.unmute": "input_audio.resume",
    ]

    /// Pieces of at most `limit` UTF-8 bytes, never splitting a code point (Desktop's `chunkUtf8`,
    /// which walks code points too).
    public static func chunkUTF8(_ text: String, limit: Int = framelessAppendMaxBytes) -> [String] {
        var chunks: [String] = []
        var current = String.UnicodeScalarView()
        var bytes = 0
        for scalar in text.unicodeScalars {
            let size = UTF8.width(scalar)
            if bytes + size > limit, !current.isEmpty {
                chunks.append(String(current))
                current = String.UnicodeScalarView()
                bytes = 0
            }
            current.append(scalar)
            bytes += size
        }
        if !current.isEmpty { chunks.append(String(current)) }
        return chunks
    }

    /// The wire frames for one client event; a long append splits into several.
    public static func encode(_ event: JSONValue, protocol wire: VoiceLiveProtocol) -> [JSONValue] {
        guard wire == .framelessBidi, case .object(var fields) = event else { return [event] }
        let type = event["type"]?.stringValue ?? ""
        if let channel = framelessAppendChannel[type] {
            return framelessAppend(event, channel: channel)
        }
        if let renamed = framelessRenamed[type] {
            fields["type"] = .string(renamed)
            return [.object(fields)]
        }
        return [event]
    }

    private static func framelessAppend(_ event: JSONValue, channel: String) -> [JSONValue] {
        let delegation = event["delegation_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let eventID = event["event_id"]?.stringValue
        let text = event["content"]?.stringValue ?? ""
        return chunkUTF8(text).enumerated().map { index, piece in
            var frame: [String: JSONValue] = [
                "channel": .string(channel),
                "content": .array([.object(["text": .string(piece), "type": .string("input_text")])]),
            ]
            if let eventID { frame["event_id"] = .string(index == 0 ? eventID : "\(eventID)_\(index)") }
            if let delegation {
                frame["delegation_item_id"] = .string(delegation)
                frame["type"] = .string("delegation.context.append")
            } else {
                frame["type"] = .string("session.context.append")
            }
            return .object(frame)
        }
    }

    /// A server event in the Live API shape the app handles.
    public static func decode(_ event: JSONValue) -> JSONValue {
        switch event["type"]?.stringValue {
        case "delegation.created": delegationCreated(event)
        case "input_transcript.added": transcriptDelta("session.input_transcript.delta", event)
        case "output_transcript.added": transcriptDelta("session.output_transcript.delta", event)
        default: event
        }
    }

    private static func transcriptDelta(_ type: String, _ event: JSONValue) -> JSONValue {
        var fields: [String: JSONValue] = ["delta": .string(event["item"]?["text"]?.stringValue ?? ""), "type": .string(type)]
        // Preserve item identity when present so late transcripts never cross speech onsets.
        if let itemID = event["item"]?["id"] ?? event["item_id"] { fields["item_id"] = itemID }
        // Desktop copies `undefined`, which drops out of the JSON: copy only what's there.
        if let end = event["end_ms"] { fields["end_ms"] = end }
        if let start = event["start_ms"] { fields["start_ms"] = start }
        return .object(fields)
    }

    /// Codex hands off only a delegation item aimed at the client.
    private static func delegationCreated(_ event: JSONValue) -> JSONValue {
        let item = event["item"]
        guard item?["type"]?.stringValue == "delegation", item?["target"]?.stringValue == "client",
              let id = item?["id"]?.stringValue else {
            return .object(["type": .string("delegation.ignored")])
        }
        return .object([
            "delegation": .object(["id": .string(id), "target": .string("client"), "type": .string("delegation")]),
            "type": .string("session.delegation.created"),
        ])
    }

    /// Outgoing wire frames for a GPT-Live client delegation tool acknowledgement.
    ///
    /// GPT-Live delegates via `session.delegation.created` (`delegation.created` on
    /// `frameless_bidi`) without an OpenAI function-call item, so emitting
    /// `conversation.item.create` (`function_call_output`) or `response.create` is invalid.
    /// Routine acknowledgements (`working`, `steered`, `cancelled`) emit nothing; busy refusals
    /// and errors become quiet instruction notes encoded for the active wire dialect.
    public static func gptClientDelegationEvents(
        toolOutput: JSONValue, delegationID: String?, protocol wire: VoiceLiveProtocol
    ) -> [JSONValue] {
        let note = toolOutput["note"]?.stringValue ?? toolOutput["error"]?.stringValue
        guard let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        var fields: [String: JSONValue] = [
            "type": .string("session.instructions.append"),
            "content": .string("Status (do not read out): \(note)"),
        ]
        if let delegationID, !delegationID.isEmpty {
            fields["delegation_id"] = .string(delegationID)
        }
        return encode(.object(fields), protocol: wire)
    }
}
