import Foundation

/// Who answers the next call on this device, and what Voice & Audio shows for it (`docs/voice.md`
/// §6): the call voice card, its engine chips and the rows that only matter to Hermes Voice.
public struct VoiceCallPlan: Sendable, Equatable {
    public enum Answers: Sendable, Equatable {
        /// The gateway's live voice engine.
        case live(VoiceLiveEngine)
        /// Speech recognition, the model, then the replies voice.
        case hermesVoice(Reason)
        /// The gateway hasn't said yet.
        case checking
        /// The status read failed, so the app can't tell.
        case unknown
    }

    public enum Reason: Sendable, Equatable {
        /// Picked as the mode, on the gateway.
        case chosen
        /// Use Hermes Voice on this device.
        case thisDevice
        /// Auto found no live engine that can run.
        case noneReady
        /// The chosen engine can't run.
        case engineNotReady(VoiceLiveEngine)
        /// No Bot Mode, or a Hermes without live voice.
        case noLiveVoice
    }

    /// One choice in the card's row: Auto, an engine or Hermes Voice.
    public struct Choice: Identifiable, Sendable, Equatable {
        /// The value `voice.voice_chat_mode` takes: `auto`, an engine or `chained`.
        public let mode: String
        /// The engine it names; nil for Auto and Hermes Voice.
        public let engine: VoiceLiveEngine?
        public let title: String
        public let isSelected: Bool
        /// The engine can't run yet, so a tap opens its page instead of switching to it.
        public let needsSetup: Bool
        public var id: String { mode }
    }

    public static let autoMode = "auto"
    public static let hermesVoiceMode = "chained"

    public let answers: Answers
    /// The mode saved on the gateway, as the choices name it.
    public let mode: String
    /// Empty while the gateway hasn't given its live voice status.
    public let choices: [Choice]
    public let readyEngines: Int
    public let listedEngines: Int

    /// - Parameters:
    ///   - state: whether the gateway's live voice status could be read.
    ///   - savedMode: `voice.voice_chat_mode` from the profile's config, which follows a tap sooner
    ///     than the status does.
    ///   - usesHermesVoiceHere: Use Hermes Voice on this device; false on a Bot's page.
    ///   - cantStart: engines the gateway calls available, but whose calls are known to fail: their
    ///     key was refused, or it reaches no live model.
    public init(state: VoiceLiveEnginesState, live: VoiceLiveStatus?, savedMode: String, usesHermesVoiceHere: Bool,
                cantStart: Set<VoiceLiveEngine> = []) {
        let engines = state.listedEngines
        let ready = Self.readyEngines(engines, live: live, cantStart: cantStart)
        let listsEngines = live?.listsEngines ?? false
        // Hermes before 1.0.3 has only GPT-Live and Hermes Voice, and no Auto.
        let mode = listsEngines || savedMode == Self.hermesVoiceMode ? savedMode : VoiceLiveEngine.gptLive.rawValue

        self.mode = mode
        readyEngines = ready.count
        listedEngines = engines.count

        if engines.isEmpty {
            choices = []
        } else {
            var choices: [Choice] = []
            if listsEngines {
                choices.append(Choice(mode: Self.autoMode, engine: nil, title: Self.autoTitle(live, ready: ready),
                                      isSelected: mode == Self.autoMode, needsSetup: false))
            }
            choices += engines.map {
                Choice(mode: $0.rawValue, engine: $0, title: $0.title, isSelected: mode == $0.rawValue,
                       needsSetup: !ready.contains($0))
            }
            choices.append(Choice(mode: Self.hermesVoiceMode, engine: nil, title: String(localized: "Hermes Voice"),
                                  isSelected: mode == Self.hermesVoiceMode, needsSetup: false))
            self.choices = choices
        }

        answers = Self.answers(state: state, live: live, mode: mode, ready: ready, here: usesHermesVoiceHere)
    }

    /// The engines a call can start on: the gateway calls them available and nothing known stops them.
    static func readyEngines(_ engines: [VoiceLiveEngine] = VoiceLiveEngine.allCases, live: VoiceLiveStatus?,
                             cantStart: Set<VoiceLiveEngine>) -> [VoiceLiveEngine] {
        engines.filter { live?.engines[$0]?.available == true && !cantStart.contains($0) }
    }

    private static func answers(state: VoiceLiveEnginesState, live: VoiceLiveStatus?, mode: String,
                                ready: [VoiceLiveEngine], here: Bool) -> Answers {
        if here { return .hermesVoice(.thisDevice) }
        switch state {
        case .loading: return .checking
        case .failed: return .unknown
        case .botModeDisconnected, .routeMissing: return .hermesVoice(.noLiveVoice)
        case .ready: break
        }
        if mode == hermesVoiceMode { return .hermesVoice(.chosen) }
        if let engine = VoiceLiveEngine(rawValue: mode) {
            return ready.contains(engine) ? .live(engine) : .hermesVoice(.engineNotReady(engine))
        }
        guard let engine = autoEngine(live, ready: ready) else { return .hermesVoice(.noneReady) }
        return .live(engine)
    }

    /// The engine Auto mounts: the one the gateway resolved, or the first that can run, while its
    /// status still answers for another mode and when a call would walk past the one it resolved.
    /// Auto never picks ElevenLabs. The Talk status names the same one (`VoiceSetupRules`).
    static func autoEngine(_ live: VoiceLiveStatus?, ready: [VoiceLiveEngine]) -> VoiceLiveEngine? {
        if live?.selected == autoMode {
            guard live?.available == true, let engine = live?.engine else { return nil }
            if ready.contains(engine) { return engine }
        }
        return ready.first { $0 != .elevenLabsLive }
    }

    private static func autoTitle(_ live: VoiceLiveStatus?, ready: [VoiceLiveEngine]) -> String {
        guard let engine = autoEngine(live, ready: ready) else { return String(localized: "Auto · none ready") }
        return String(localized: "Auto · \(engine.title)")
    }

    public var usesHermesVoice: Bool {
        if case .hermesVoice = answers { return true }
        return false
    }

    /// Answer after a pause: only Hermes Voice waits for one; the live engines hear it themselves.
    public var showsPause: Bool { usesHermesVoice }

    /// "2 of 4 ready", for the Engines row; nil while there's nothing to count.
    public var enginesSummary: String? {
        guard listedEngines > 0 else { return nil }
        if listedEngines == 1 {
            return readyEngines == 1 ? SetupStatus.State.ready.word : SetupStatus.State.notSetUp.word
        }
        return String(localized: "\(readyEngines) of \(listedEngines) ready")
    }
}

/// Talk, Listen and voice messages folded into one line, or opened on what needs the person
/// (`docs/voice.md` §6, `voiceHealthStrip`). Settings → Setup shows the same statuses one by one.
public struct VoiceSetupHealth: Sendable, Equatable {
    /// What falls back or isn't set up, worst first; each keeps its fix, steps and fallback.
    public let attention: [SetupStatus]
    /// What's still being read, or can't be.
    public let pending: [SetupStatus]
    public let ready: [SetupStatus]

    public init(_ statuses: [SetupStatus]) {
        let needy = statuses.filter(\.state.needsAttention)
        // Nothing stands in for a feature that isn't set up, so it goes first.
        attention = needy.filter { $0.state != .limited } + needy.filter { $0.state == .limited }
        ready = statuses.filter { $0.state == .ready }
        pending = statuses.filter { !$0.state.needsAttention && $0.state != .ready }
    }

    /// Everything works, so the strip stays one quiet line.
    public var isAllReady: Bool { attention.isEmpty && pending.isEmpty && !ready.isEmpty }

    /// The word and symbol the closed strip shows.
    public var state: SetupStatus.State {
        attention.first?.state ?? pending.first?.state ?? (ready.isEmpty ? .checking : .ready)
    }

    /// "Talk, Listen and voice messages are ready", or nil when nothing is.
    public var readyLine: String? { Self.line(ready) }

    /// The closed strip's line.
    public var headline: String {
        if let first = attention.first {
            guard attention.count == 1 else { return String(localized: "\(attention.count) voice features need setup") }
            return Self.isMessages(first)
                ? String(localized: "\(first.title) need setup")
                : String(localized: "\(first.title) needs setup")
        }
        if let first = pending.first {
            return first.state == .checking
                ? String(localized: "Checking voice setup…")
                : String(localized: "Can’t check every voice feature")
        }
        return readyLine ?? String(localized: "Checking voice setup…")
    }

    /// "Voice messages", the one plural name.
    private static func isMessages(_ status: SetupStatus) -> Bool {
        status.id.hasPrefix(VoiceSetupRules.prefix + "messages")
    }

    private static func line(_ statuses: [SetupStatus]) -> String? {
        // "Voice messages" is a plain noun after the first name; Talk, Listen and Hey Hermes are names.
        let names = statuses.enumerated().map { index, status in
            index > 0 && isMessages(status) ? status.title.lowercased() : status.title
        }
        guard let first = names.first else { return nil }
        guard names.count > 1 else {
            return isMessages(statuses[0])
                ? String(localized: "\(first) are ready")
                : String(localized: "\(first) is ready")
        }
        let list = names.dropLast().joined(separator: ", ")
        return String(localized: "\(list) and \(names[names.count - 1]) are ready")
    }
}

/// The few voices Voice Calls shows before All Voices (`docs/voice.md` §6).
public enum VoiceShortlist {
    /// The first voices in the list's own order, so a pick never moves the rows. A chosen voice
    /// from further down takes the last place.
    public static func ids(_ all: [String], selected: String, count: Int = 3) -> [String] {
        let first = Array(all.prefix(count))
        guard count > 0, all.count > count,
              !first.contains(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }),
              let chosen = all.first(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }) else { return first }
        return first.dropLast() + [chosen]
    }
}
