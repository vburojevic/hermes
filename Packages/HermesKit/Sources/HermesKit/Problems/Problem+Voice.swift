import Foundation

/// The voice rows of the catalog (`docs/errors.md` §9): Talk, dictation, voice messages,
/// transcription, voice settings and "Hey Hermes". Kept apart from `Problem.swift` so each area
/// owns its rows.
extension Problem {
    // MARK: Causes (§9.1)

    /// The cause of a voice failure as one sentence: the app's own words for its own errors, and a
    /// plain sentence for the system's, whose wording ("The operation couldn't be completed") never
    /// reaches the person. The domain and code go in the details instead.
    public static func voiceCause(_ error: any Error, device: ClientApp.Device = Context.thisDevice) -> String {
        let deviceWord = Context(device: device).deviceWord
        if let error = error as? AudioCoordinatorError {
            if case .busy = error, let words = error.errorDescription { return words }
            return String(localized: "The microphone didn't start. Try again; if it keeps failing, restart this \(deviceWord).")
        }
        if let words = (error as? AudioGraphError)?.errorDescription { return words }
        let failure = error as NSError
        if isOwnError(failure), let words = (error as? any LocalizedError)?.errorDescription, !words.isEmpty {
            return words
        }
        if failure.domain.contains("Speech") || failure.domain == "kAFAssistantErrorDomain" {
            return String(localized: "Speech recognition on this \(deviceWord) stopped.")
        }
        return String(localized: "The audio on this \(deviceWord) stopped.")
    }

    /// `voice.audioBusy` and `voice.audioGraph`: the microphone is held, didn't start or isn't
    /// there. Nil for any other error.
    public static func audio(_ error: any Error, device: ClientApp.Device = Context.thisDevice) -> Problem? {
        switch error {
        case let error as AudioCoordinatorError:
            switch error {
            case .busy(let holder):
                return Problem(
                    "voice.audioBusy", .voice, "§9.1", headline: String(localized: "\(holder.holderName) is using the microphone"),
                    fix: [String(localized: "End it, then try again.")], actions: [.tryAgain],
                    detail: Detail(domain: "AudioCoordinatorError", code: 0))
            case .sessionFailed:
                return Problem(
                    "voice.audioBusy", .voice, "§9.1", headline: String(localized: "The microphone didn't start"),
                    fix: [String(localized: "Try again; if it keeps failing, restart this \(Context(device: device).deviceWord).")],
                    actions: [.tryAgain], detail: Detail(domain: "AudioCoordinatorError", code: 1))
            }
        case let error as AudioGraphError:
            let cause: String? = switch error {
            case .inputChanging: String(localized: "It's switching to another device.")
            case .inputUnavailable(let diagnostics): diagnostics.sentence
            case .noInput, .playerGone: nil
            }
            return Problem(
                "voice.audioGraph", .voice, "§9.1", headline: String(localized: "The microphone isn't available"),
                cause: cause, fix: [String(localized: "Try again in a moment.")], actions: [.tryAgain],
                detail: self.detail(of: error))
        default:
            return nil
        }
    }

    // MARK: Talk (§9.1)

    /// `voice.offline`: a turn Talk couldn't send. "Can't reach" only when the cause is a
    /// connection one (§5) or unknown; otherwise the cause's own row, so a rejected key or a
    /// Bot Mode sign-in reads as itself. What the person said stays as a draft either way.
    public static func talkOffline(cause: Problem?, bot: String) -> Problem {
        let draft = String(localized: "What you said is kept as a draft.")
        guard let cause, cause.family != .connection else {
            return Problem(
                "voice.offline", .voice, "§9.1", headline: String(localized: "Can't reach \(bot)"),
                cause: cause?.cause ?? String(localized: "Talk needs a connection to your gateway."), fix: cause?.fix ?? [],
                actions: [.tryAgain], detail: cause?.detail, fallback: draft)
        }
        return Problem(
            "voice.offline", .voice, cause.section, tone: cause.tone, headline: cause.headline, cause: cause.cause,
            fix: cause.fix, actions: cause.actions.contains(.tryAgain) ? cause.actions : [.tryAgain] + cause.actions,
            detail: cause.detail, fallback: draft, status: cause.status)
    }

    /// `voice.failed`: speech input or the voice engine stopped, with the cause in its own words
    /// and what Copy Details adds (`detail(of:)`).
    public static func talkStopped(cause: String, detail: Detail? = nil) -> Problem {
        Problem(
            "voice.failed", .voice, "§9.1", headline: String(localized: "Talk stopped"), cause: cause, actions: [.tryAgain],
            detail: detail)
    }

    /// A live voice call Hermes wouldn't open, in Hermes's own words: a refused key names the key
    /// to replace, a missing one asks for it, and neither reads as a busy gateway. Nil for errors
    /// that aren't Hermes's answer (a busy proxy, a lost connection), which keep their own rows.
    public static func liveCall(_ error: any Error, engine: VoiceLiveEngine) -> Problem? {
        guard let error = VoiceLiveError.classify(error) else { return nil }
        let code = Detail(domain: "VoiceLiveError", code: 0)
        switch error {
        case .apiKeyRejected(let message, let key):
            return Problem(
                "voice.liveKeyRejected", .voice, "§9.1", headline: String(localized: "\(engine.vendor) rejected the key"),
                cause: message,
                fix: [key.map { String(localized: "Replace \($0) on the gateway, then call again.") }
                      ?? String(localized: "Replace the key on the gateway, then call again.")],
                actions: [.addKey, .tryAgain], detail: Detail(domain: "VoiceLiveError", code: 1, status: 502),
                status: String(localized: "Key rejected"))
        case .missingCredential(let message):
            return Problem(
                "voice.liveNoKey", .voice, "§9.1", headline: String(localized: "\(engine.title) isn't set up"),
                cause: message, fix: [String(localized: "Give the gateway a key or sign-in for it, or choose another engine.")],
                actions: [.addKey, .checkAgain], detail: Detail(domain: "VoiceLiveError", code: 2, status: 503),
                status: String(localized: "Not set up"))
        case .refused(let message):
            return Problem(
                "voice.liveRefused", .voice, "§9.1", headline: String(localized: "\(engine.title) didn't start the call"),
                cause: message, actions: [.tryAgain], detail: Detail(domain: "VoiceLiveError", code: 3, status: 502))
        case .badRequest(let message):
            return Problem(
                "voice.liveBadRequest", .voice, "§9.1", headline: String(localized: "Hermes couldn't start the call"),
                cause: message, fix: [String(localized: "Choose another engine, or update Hermes Agent on the gateway.")],
                actions: [.tryAgain], detail: Detail(domain: "VoiceLiveError", code: 4, status: 400))
        case .noAnswer, .hostNotAllowed:
            return Problem(
                "voice.liveNoAnswer", .voice, "§9.1", headline: String(localized: "\(engine.title) didn't answer"),
                cause: error.errorDescription, actions: [.tryAgain], detail: code)
        }
    }

    /// What Talk says when a live voice didn't start and the call goes on with Hermes Voice, and
    /// what its button does.
    public struct LiveFallback: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case setUpLiveVoice
            /// `key` names the refused key, when it's known.
            case replaceKey(String?)
        }

        public let message: String
        /// Nil when nothing in the live voice's setup would help.
        public let action: Action?
    }

    /// `voice.realtimeFallback`: why `engine` didn't start. A missing microphone comes first, as it
    /// says nothing about the service, which did connect, so there's nothing to set up.
    public static func liveFallback(
        _ error: any Error, engine: VoiceLiveEngine, device: ClientApp.Device = Context.thisDevice
    ) -> LiveFallback {
        if error is AudioGraphError {
            let cause = voiceCause(error, device: device)
            return LiveFallback(message: String(localized: "\(cause) Using Hermes Voice instead."), action: nil)
        }
        switch VoiceLiveError.classify(error) {
        case .apiKeyRejected(let message, let key)?:
            return LiveFallback(
                message: String(localized: "\(message) Using Hermes Voice for this call."),
                action: .replaceKey(key ?? VoiceProviders.live(engine).keys.first))
        case .missingCredential(let message)?:
            return LiveFallback(
                message: String(localized: "Live voice isn’t available: \(message). Using Hermes Voice instead."),
                action: .setUpLiveVoice)
        case .refused(let message)?, .badRequest(let message)?:
            return LiveFallback(message: String(localized: "\(message) Using Hermes Voice instead."), action: .setUpLiveVoice)
        case .noAnswer?, .hostNotAllowed?, nil:
            let cause = liveCall(error, engine: engine)?.cause ?? String(localized: "\(engine.title) couldn’t connect.")
            return LiveFallback(message: String(localized: "\(cause) Using Hermes Voice instead."), action: .setUpLiveVoice)
        }
    }

    /// `voice.liveEnded`: the vendor ended a live call the person didn't hang up.
    public static func liveCallEnded(_ reason: VoiceLiveCall.EndReason) -> Problem {
        Problem(
            "voice.liveEnded", .voice, "§9.1", tone: [.connectionLost, .microphoneLost].contains(reason) ? .error : .warning,
            headline: String(localized: "The call ended"), cause: reason.message, actions: [.tryAgain])
    }

    /// `voice.noMicrophone`: the microphone permission is off, with the common headline and the
    /// way to turn it on on this device (`docs/errors.md` §12 `perm.microphone`).
    public static func talkNoMicrophone(speaker: String, path: String? = nil) -> Problem {
        Problem(
            "voice.noMicrophone", .voice, "§9.1", headline: String(localized: "Microphone is off for Hermes"),
            cause: String(localized: "\(speaker) needs the microphone to hear you. Speech is turned into text on this device."),
            fix: path.map { [$0] } ?? [], actions: [.openSettings(.app)], status: String(localized: "Microphone off"))
    }

    // MARK: Dictation, voice messages and transcription (§9.3)

    /// `voice.dictationBusy`: something else holds the microphone, by name.
    public static func dictationBusy(_ holder: AudioRole) -> Problem {
        Problem(
            "voice.dictationBusy", .voice, "§9.3", tone: .warning,
            headline: holder.isCall
                ? String(localized: "Dictation is off during a call")
                : String(localized: "Dictation is off while \(holder.holderPhrase) uses the microphone"),
            fix: [holder.isCall ? String(localized: "Talking is the input.") : String(localized: "End it, then try again.")],
            actions: holder.isCall ? [] : [.tryAgain], detail: Detail(domain: "AudioCoordinatorError", code: 0))
    }

    /// `voice.dictationFailed`: dictation stopped, with the §9.1 cause.
    public static func dictationFailed(_ error: any Error, device: ClientApp.Device = Context.thisDevice) -> Problem {
        if case .busy(let holder)? = error as? AudioCoordinatorError { return dictationBusy(holder) }
        return dictationFailed(cause: voiceCause(error, device: device), detail: detail(of: error))
    }

    /// `voice.dictationFailed` from a cause already in words (speech input's own event).
    public static func dictationFailed(cause: String, detail: Detail? = nil) -> Problem {
        Problem(
            "voice.dictationFailed", .voice, "§9.3", headline: String(localized: "Dictation stopped"), cause: cause,
            actions: [.tryAgain], detail: detail)
    }

    /// `voice.messageBusy`: a recording can't start while something else holds the microphone.
    public static func messageBusy(_ holder: AudioRole) -> Problem {
        Problem(
            "voice.messageBusy", .voice, "§9.3", headline: String(localized: "Can't record a voice message"),
            cause: String(localized: "\(holder.holderName) is using the microphone."),
            fix: [String(localized: "End it, then try again.")], actions: [.tryAgain],
            detail: Detail(domain: "AudioCoordinatorError", code: 0))
    }

    /// `voice.messageStart`: the recording didn't start, with the §9.1 cause.
    public static func messageStart(_ error: any Error, device: ClientApp.Device = Context.thisDevice) -> Problem {
        if case .busy(let holder)? = error as? AudioCoordinatorError { return messageBusy(holder) }
        return Problem(
            "voice.messageStart", .voice, "§9.3", headline: String(localized: "Couldn't start recording"),
            cause: voiceCause(error, device: device), actions: [.tryAgain], detail: detail(of: error))
    }

    /// `voice.messageKeep`: the finished recording couldn't be kept; it stays to try again.
    public static func messageKeep(_ error: any Error) -> Problem {
        Problem(
            "voice.messageKeep", .voice, "§9.3", headline: String(localized: "Couldn't keep the voice message"),
            cause: keepCause(error), fix: [String(localized: "The recording is still here. Try again.")],
            actions: [.tryAgain], detail: detail(of: error))
    }

    /// `voice.messageEncode`: the audio couldn't be written while recording.
    public static var messageEncode: Problem {
        Problem(
            "voice.messageEncode", .voice, "§9.3", headline: String(localized: "Couldn't save the recording"),
            cause: String(localized: "This device couldn't write the audio."),
            fix: [String(localized: "What was recorded so far is kept. Keep recording to try again.")], actions: [.tryAgain])
    }

    /// `voice.messageLimit`: a recording reached its length limit and stopped.
    public static var messageLimit: Problem {
        Problem(
            "voice.messageLimit", .voice, "§9.3", tone: .warning,
            headline: String(localized: "Voice messages stop at 10 minutes"),
            fallback: String(localized: "This one is ready to send."))
    }

    /// `voice.messageNoWords`: a chat that only takes words heard none in the recording.
    public static var messageNoWords: Problem {
        Problem(
            "voice.messageNoWords", .voice, "§9.3", tone: .warning,
            headline: String(localized: "Can't send the voice message"),
            cause: String(localized: "No words were heard in it, and this chat can only send words."),
            fix: [String(localized: "Try again, or type.")])
    }

    /// `voice.clipLoad`: a voice message's audio couldn't be fetched; the gateway's own row says why.
    public static func clipLoad(_ error: any Error, in context: Context = Context()) -> Problem {
        let cause: String
        if let words = (error as? any LocalizedError)?.errorDescription, isOwnError(error as NSError),
           !(error is HermesError), !(error is BackendClient.Failure) {
            cause = words
        } else {
            cause = shortCause(of: Problem.of(error, in: context))
        }
        return Problem(
            "voice.clipLoad", .voice, "§9.3", headline: String(localized: "Couldn't load this voice message"),
            cause: cause, actions: [.tryAgain], detail: detail(of: error))
    }

    /// `voice.clipPlay`: the clip didn't play, and why.
    public static func clipPlay(_ error: any Error) -> Problem {
        let cause: String
        if case .busy(let holder)? = error as? AudioCoordinatorError {
            cause = String(localized: "\(holder.holderName) is using the audio.")
        } else if error is AudioCoordinatorError || error is AudioGraphError {
            cause = voiceCause(error)
        } else {
            cause = String(localized: "The file is damaged, or in a format this device can't play.")
        }
        return Problem(
            "voice.clipPlay", .voice, "§9.3", headline: String(localized: "Can't play this voice message"), cause: cause,
            actions: [.tryAgain], detail: detail(of: error))
    }

    /// `voice.transcribeLost`: what was said in Talk couldn't be turned into words. The audio is
    /// kept, so Try Again transcribes it again; nothing empty is sent.
    public static func transcribeLost(reason: String) -> Problem {
        Problem(
            "voice.transcribeLost", .voice, "§9.3", headline: String(localized: "Couldn't transcribe it"), cause: reason,
            fix: [String(localized: "What you said is kept. Try again to send it.")], actions: [.tryAgain])
    }

    // MARK: Voice settings and "Hey Hermes" (§9.4)

    /// `voice.settingNoBotMode`: a voice setting needs Bot Mode. With Bot Mode set up but not
    /// connected, its own §7.2 cause says why.
    public static func settingNoBotMode(cause: Problem? = nil) -> Problem {
        Problem(
            "voice.settingNoBotMode", .voice, "§9.4", tone: .warning,
            headline: String(localized: "Bot Mode isn't connected, so the app can't change this setting"),
            cause: cause.map(shortCause(of:)),
            fix: cause == nil ? [String(localized: "Set up Bot Mode for this gateway in Settings.")] : cause?.fix ?? [],
            actions: cause?.actions.filter { $0 != .copyDetails } ?? [], detail: cause?.detail)
    }

    /// `voice.settingRefused`: the gateway didn't take a change, in Hermes's words when it gave any.
    public static func settingRefused(_ error: (any Error)?, in context: Context = Context()) -> Problem {
        let cause = error.map { shortCause(of: Problem.of($0, in: context)) }
        return Problem(
            "voice.settingRefused", .voice, "§9.4", tone: .refusal, headline: String(localized: "The gateway didn't take the change"),
            cause: cause, fix: cause == nil ? [String(localized: "Check that Bot Mode is connected and try again.")] : [],
            actions: [.tryAgain], detail: error.map(detail(of:)))
    }

    /// `voice.settingOffline`: a change while the gateway is down. Nothing was sent.
    public static func settingOffline(gateway: String) -> Problem {
        Problem(
            "voice.settingOffline", .voice, "§9.4", headline: String(localized: "Can't reach \(gateway). Nothing changed"),
            actions: [.tryAgain])
    }

    /// `voice.wakeFailed`: "Hey Hermes" didn't start listening, with the cause.
    public static func wakeFailed(cause: String) -> Problem {
        Problem(
            "voice.wakeFailed", .voice, "§9.4", headline: String(localized: "“Hey Hermes” isn't listening"), cause: cause,
            actions: [.tryAgain])
    }

    /// `voice.wakeBusy`: "Hey Hermes" waits while something else uses the microphone.
    public static func wakeBusy(_ holder: AudioRole) -> String {
        String(localized: "Paused while \(holder.holderPhrase) uses the microphone")
    }

    /// Whether a read error means the gateway's Hermes is missing the method (`voice.voiceUnknown`,
    /// `voice.wakeUnknown`): only then does the row blame the version.
    public static func isMissingMethod(_ error: any Error) -> Bool {
        (error as? GatewayRPCError)?.code == -32601
    }

    // MARK: Helpers

    /// The same problem with only the actions a place can do, so it never shows a button that
    /// does nothing there.
    public func keepingActions(where keep: (Action) -> Bool) -> Problem {
        Problem(
            id, family, section, tone: tone, headline: headline, cause: cause, fix: fix,
            actions: actions.filter(keep), detail: detail, fallback: fallback, status: status)
    }

    /// The same problem with only Copy Details, for a place that draws its own buttons: Talk's
    /// Open Settings opens the Mac's Microphone pane, which `.openSettings(.app)` doesn't.
    public var withoutButtons: Problem {
        keepingActions { $0 == .copyDetails }
    }

    /// A problem's cause in one sentence: its cause, or its headline as a sentence.
    public static func shortCause(of problem: Problem) -> String {
        problem.cause ?? problem.message
    }

    /// The domain and code of any error, for the details row. A microphone that didn't come adds
    /// the formats it reported, never its name.
    public static func detail(of error: any Error) -> Detail {
        if let error = error as? AudioGraphError {
            var reported: String?
            if case .inputUnavailable(let diagnostics) = error { reported = diagnostics.technical }
            return Detail(domain: "AudioGraphError", code: error.errorCode, token: reported)
        }
        let failure = error as NSError
        return Detail(domain: failure.domain, code: failure.code)
    }

    /// Whether an error is one of the app's own Swift errors ("Module.Type" domain), whose
    /// description the app wrote, rather than the system's.
    static func isOwnError(_ error: NSError) -> Bool {
        let domain = error.domain
        return domain.contains(".") && !domain.hasPrefix("com.apple") && !domain.hasPrefix("NS")
    }

    /// Why keeping a recording failed: the app's own reason, or a plain sentence for the
    /// file system's.
    private static func keepCause(_ error: any Error) -> String {
        let failure = error as NSError
        if isOwnError(failure), let words = (error as? any LocalizedError)?.errorDescription, !words.isEmpty { return words }
        if failure.domain == NSCocoaErrorDomain, failure.code == CocoaError.fileWriteOutOfSpace.rawValue {
            return String(localized: "This device is out of space.")
        }
        return String(localized: "This device couldn't write the file.")
    }
}
