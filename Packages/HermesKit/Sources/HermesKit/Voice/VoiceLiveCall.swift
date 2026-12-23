import Foundation

/// The words around a live voice call (`docs/voice.md` §10): why it ended, the notice when Auto
/// moved it to another credential, and the system text the voice reads. Copy and rules mirror
/// Hermes Desktop's `voice-live-copy.ts`, `voice-live-socket.ts` and its English strings.
public enum VoiceLiveCall {
    /// Why a vendor socket closed.
    public enum EndReason: String, Sendable, Equatable {
        /// The vendor's own call limit (ElevenLabs: 10 minutes).
        case sessionLimit = "session_limit"
        /// The service closed the call normally (close code 1000).
        case closed
        case connectionLost = "connection_lost"
        /// The microphone went away during the call and didn't come back.
        case microphoneLost = "microphone_lost"

        /// Desktop's `closeReason`: a close within 5 seconds of the engine's limit is the limit;
        /// a normal close (1000) is the service's; anything else lost the connection.
        public init(closeCode: Int, elapsed: TimeInterval, limit: TimeInterval?) {
            if let limit, elapsed >= limit - 5 {
                self = .sessionLimit
            } else if closeCode == 1000 {
                self = .closed
            } else {
                self = .connectionLost
            }
        }

        public var message: String {
            switch self {
            case .sessionLimit: String(localized: "The live voice call reached the service's 10-minute limit.")
            case .closed: String(localized: "The live voice session was closed by the service.")
            case .connectionLost: String(localized: "The live voice session lost its connection.")
            case .microphoneLost: String(localized: "The microphone isn't available anymore.")
            }
        }
    }

    /// Text for the voice that the person never hears, wrapped in `<system>`. A `<system>` or
    /// `</system>` inside the text gets a zero-width space, so it can't close the wrapper early.
    public static func systemTagged(_ text: String) -> String {
        let pattern = #/<(\/?)system>/#.ignoresCase()
        let safe = text.replacing(pattern) { "<\($0.output.1)system\u{200B}>" }
        return "<system>" + safe + "</system>"
    }

    /// The one-time notice for a call Auto moved off a credential that couldn't take it: onto the
    /// person's Nous credits, or from the plan onto the API key. Nil for an engine without a
    /// sign-in (Gemini Live, ElevenLabs).
    public static func authFallbackNotice(_ fallback: VoiceLiveAuthFallback, engine: VoiceLiveEngine) -> String? {
        guard let plan = engine.plan else { return nil }
        let name = engine.title, vendor = engine.vendor
        if fallback.to == .nous {
            return fallback.from == .apiKey
                ? String(localized: "Your \(vendor) API key couldn't take this \(name) call, so it runs on your Nous credits (billed per second).")
                : String(localized: "Your \(plan) plan couldn't take this \(name) call, so it runs on your Nous credits (billed per second).")
        }
        return fallback.isQuota
            ? String(localized: "Your \(plan) voice allowance is used up, so this \(name) call runs on your \(vendor) API key (billed per minute).")
            : String(localized: "Your \(plan) plan refused \(name), so this call runs on your \(vendor) API key (billed per minute).")
    }

    /// The plan refused the call and the engine is set to the plan alone.
    public static func subscriptionRefused(engine: VoiceLiveEngine, hasAPIKey: Bool) -> String {
        let name = engine.title, vendor = engine.vendor, plan = engine.plan ?? vendor
        return hasAPIKey
            ? String(localized: "\(name) couldn't start on your \(plan) plan: its voice allowance is used up or voice isn't included. Switch \(name) to your \(vendor) API key to keep talking.")
            : String(localized: "\(name) couldn't start on your \(plan) plan: its voice allowance is used up or voice isn't included. Add an \(vendor) API key to keep talking.")
    }

    /// Auto skipped an engine that didn't start and calls with the next one.
    public static func autoFallback(from engine: VoiceLiveEngine, to next: VoiceLiveEngine) -> String {
        String(localized: "\(engine.title) didn't start with your \(engine.vendor) account, so Auto is using \(next.title) for this call.")
    }

    /// No live engine can start: the call falls back to speech-to-text.
    public static func unavailable(reason: String) -> String {
        String(localized: "Live voice chat is not available: \(reason). Using speech-to-text instead.")
    }

    /// What the next call runs on, after a fallback.
    public static func nextCall(on kind: VoiceLiveAuthFallback.Kind, engine: VoiceLiveEngine) -> String? {
        switch kind {
        case .apiKey: String(localized: "Next call: your \(engine.vendor) API key (billed per minute)")
        case .nous: String(localized: "Next call: your Nous credits (billed per second)")
        case .subscription: nil
        }
    }
}
