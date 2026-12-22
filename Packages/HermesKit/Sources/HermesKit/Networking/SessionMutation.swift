import Foundation

/// A change to a stored chat on a gateway with the session authority: branch, rewind, move and
/// compact (`docs/chat.md` §4, `docs/checkpoints.md` §2, `docs/projects.md` §3,
/// `docs/sessions-and-models.md` §3).
///
/// The authority dropped the old one-call methods (`session.branch`, `session.undo`,
/// `session.close`, `session.workspace.move`, `session.compress`) for one `session.mutate` that
/// names the operation and carries the chat's fences: the revision and execution generation it
/// last saw (`gateway/session_mutations.py`). The app reads both with a `session.resume` that
/// leaves the transcript out, then sends the change. A change that lost a race with another one is refused
/// `revision_conflict` or `stale_generation` with the fresh fences on the refusal, and is sent once
/// more with them and the same request id, so Hermes applies it at most once.
public struct SessionMutation: Sendable {
    public typealias Send = @Sendable (_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue

    /// What a change is checked against, from `session.resume`.
    public struct Fences: Sendable, Hashable {
        /// The id the authority knows the chat by now.
        public var sessionID: String
        public var revision: Int
        public var generation: Int
        /// This connection's subscription to the chat, which `session.detach` names.
        public var subscriptionID: String?

        public init(sessionID: String, revision: Int, generation: Int, subscriptionID: String? = nil) {
            self.sessionID = sessionID
            self.revision = revision
            self.generation = generation
            self.subscriptionID = subscriptionID
        }

        /// The fences a `session.resume` snapshot carries, or nil when it names neither.
        public init?(snapshot: JSONValue, sessionID: String) {
            guard let revision = snapshot["revision"]?.truncatedIntValue,
                  let generation = snapshot["execution_generation"]?.truncatedIntValue else { return nil }
            self.init(sessionID: snapshot["session_id"]?.stringValue ?? sessionID, revision: revision,
                      generation: generation, subscriptionID: snapshot["subscription_id"]?.stringValue)
        }
    }

    /// Why Hermes refused a change, in words for the person.
    public struct Refusal: Error, LocalizedError, Equatable {
        public var operation: String
        public var reason: String
        public var message: String

        public var errorDescription: String? {
            switch reason {
            case "session_busy":
                switch operation {
                case "workspace": "Hermes is still writing a reply in this chat. Move it when the reply is done."
                case "rewind": "Hermes is still writing a reply in this chat. Try again when it's done."
                case "compress": "Hermes is still writing a reply in this chat. Compact it when the reply is done."
                default: "Hermes is still writing a reply in this chat. Branch it when the reply is done."
                }
            case "revision_conflict", "stale_generation": "This chat changed on another device. Try again."
            case "not_found": "This chat is no longer on the gateway."
            // Compaction's own refusals (gateway/session_mutation_compress.py): the gateway's
            // compression settings ask for a checkpoint first, or the Bot's model runs as a Codex
            // app server, which Hermes compacts only from its own turn.
            case "compression_checkpoint_required":
                "Hermes's compression settings need a checkpoint first, so this chat wasn't compacted."
            case "runtime_coordination_required" where operation == "compress":
                "Hermes can't compact this chat from the app while its model runs this way."
            default: MachineToken.words(for: message) ?? message
            }
        }
    }

    /// What compacting a chat came to, from `session.mutate`'s `compress` result or the older
    /// `session.compress`. Both carry Hermes's own report under `summary`
    /// (`agent/manual_compression_feedback.py`): its headline ("Compressed: 12 → 4 messages") and
    /// an optional note, which says why nothing was removed when the summary failed.
    public struct Compaction: Sendable, Equatable {
        /// Hermes's report, headline then note; nil when the result carries neither.
        public var text: String?
        /// False when Hermes removed nothing: `status: "noop"`, or a summary that says so.
        public var changed: Bool

        public init(result: JSONValue) {
            let summary = result["summary"]
            let parts = [summary?["headline"]?.stringValue, summary?["note"]?.stringValue]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            text = parts.isEmpty ? nil : parts.joined(separator: " ")
            changed = result["status"]?.stringValue != "noop" && summary?["noop"]?.boolValue != true
                && summary?["aborted"]?.boolValue != true
        }
    }

    private let profile: String?
    private let send: Send

    /// `profile` names the Bot whose chat this is; nil for the gateway's own chats.
    public init(profile: String?, send: @escaping Send) {
        self.profile = profile
        self.send = send
    }

    /// Reads the chat's fences without its transcript.
    public func fences(sessionID: String) async throws -> Fences {
        let call = SessionWire.readLiveTurn(sessionID: sessionID, profile: profile, sessionAuthority: true)
        let snapshot = try await send(call.method, call.params)
        guard let fences = Fences(snapshot: snapshot, sessionID: sessionID) else {
            throw GatewayRPCError(code: 4001, message: "invalid_params", data: .object(["reason": .string("missing_fences")]))
        }
        return fences
    }

    /// Applies one change and answers Hermes's result. `requestID` stays the same on the retry.
    public func apply(sessionID: String, operation: String, payload: [String: JSONValue],
                      requestID: String = UUID().uuidString.lowercased()) async throws -> JSONValue {
        var fences = try await fences(sessionID: sessionID)
        var retried = false
        while true {
            let params = Self.params(fences: fences, operation: operation, payload: payload, requestID: requestID,
                                     profile: profile)
            do {
                return try await send("session.mutate", params)
            } catch let error as GatewayRPCError {
                if !retried, let fresh = Self.freshFences(error, sessionID: fences.sessionID) {
                    fences = Fences(sessionID: fresh.sessionID, revision: fresh.revision, generation: fresh.generation,
                                    subscriptionID: fences.subscriptionID)
                    retried = true
                    continue
                }
                throw Self.refusal(error, operation: operation)
            }
        }
    }

    /// `session.mutate`'s params: exactly the fields its contract takes, plus the Bot's profile,
    /// which the socket strips before the check.
    public static func params(fences: Fences, operation: String, payload: [String: JSONValue], requestID: String,
                              profile: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "session_id": .string(fences.sessionID),
            "request_id": .string(requestID),
            "expected_revision": .number(Double(fences.revision)),
            "expected_generation": .number(Double(fences.generation)),
            "operation": .string(operation),
            "payload": .object(payload),
        ]
        if let profile { params["profile"] = .string(profile) }
        return params
    }

    /// `session.detach` for one subscription, without an end reason, so the chat stays open on the
    /// gateway and the next `session.resume` rebuilds its settings.
    public static func detachParams(sessionID: String, subscriptionID: String, profile: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["session_id": .string(sessionID), "subscription_id": .string(subscriptionID)]
        if let profile { params["profile"] = .string(profile) }
        return params
    }

    /// A stored row's id from the app's row id ("m123"), which `session.mutate` takes as a number.
    public static func storedMessageID(rowID: String) -> Int? {
        guard rowID.hasPrefix("m"), let id = Int(rowID.dropFirst()), id > 0 else { return nil }
        return id
    }

    /// The fences a lost race comes back with, for the one retry.
    static func freshFences(_ error: GatewayRPCError, sessionID: String) -> Fences? {
        guard error.code == 4001, let reason = error.refusalReason,
              reason == "revision_conflict" || reason == "stale_generation",
              let revision = error.data?["revision"]?.truncatedIntValue,
              let generation = error.data?["execution_generation"]?.truncatedIntValue else { return nil }
        return Fences(sessionID: sessionID, revision: revision, generation: generation)
    }

    /// A 4001 refusal as plain words; anything else (a gateway without the method, a closed
    /// socket) stays as it was.
    static func refusal(_ error: GatewayRPCError, operation: String) -> any Error {
        guard error.code == 4001 else { return error }
        return Refusal(operation: operation, reason: error.refusalReason ?? error.message, message: error.message)
    }
}
