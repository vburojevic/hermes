import Foundation
import HermesKit
import HermesMarkdown
import HermesPush
import LocalAuthentication
import Observation
import SwiftUI

/// Connection state of a live voice engine transport (`RealtimeTalk`, socket engines).
enum LiveVoiceTransportState: Equatable {
    case idle
    case connecting
    case live
    case reconnecting
    case ended(VoiceLiveCall.EndReason)
}

/// Engine transport seam for `TalkSession` (`docs/voice.md` §4.1a): GPT-Live (`RealtimeTalk`) runs
/// over WebRTC; Grok Voice, ElevenLabs and Gemini Live plug in here without touching `RealtimeTalk`
/// or Voice Settings.
@MainActor
protocol LiveVoiceTransport: AnyObject, Observable, Sendable {
    var engine: VoiceLiveEngine { get }
    var state: LiveVoiceTransportState { get }
    var heard: String { get }
    var saying: String { get }
    var isSpeaking: Bool { get }
    var outputLevel: Float { get }
    var inputLevel: Float { get }
    var isLoudRoom: Bool { get }
    var heardOverBot: Bool { get }
    var lastResponseSpoke: Bool { get }
    var authFallback: VoiceLiveAuthFallback? { get }
    /// Whether this transport emits verifiable speech-onset events so spoken yes/no approvals and
    /// voice clarifications can be authorized through `LiveApprovalGate`.
    var supportsVerifiedSpokenAnswers: Bool { get }
    /// Bounded recent spoken exchange (excluding consumed approval/clarify turns) for delegation.
    var recentSpokenContext: String { get }

    /// GPT-Live client delegation (`session.delegation.created`): delegation id, prompt, voice context.
    var onDelegation: ((String, String, String) -> Void)? { get set }
    /// Tool call (`ask_hermes`, `steer_hermes`, `cancel_hermes`): name, call id, arguments.
    var onToolCall: ((String, String, JSONValue?) -> Void)? { get set }
    /// Fresh user speech began with a monotonic `utteranceID`.
    var onUserSpeechStarted: ((UInt64) -> Void)? { get set }
    /// Settled user speech: verified utterance id (nil if no speech_started preceded it), words,
    /// heard over bot. Returns true if consumed.
    var onPersonTurn: ((UInt64?, String, Bool) -> Bool)? { get set }
    /// Incremental user transcript words.
    var onPersonWords: ((String) -> Void)? { get set }
    /// Every spoken word of the call as the wire carries it, and whether it was said over the
    /// voice. It feeds the captions and the call's transcript only: spoken approvals and
    /// questions are answered through `onPersonTurn` alone (`docs/voice.md` §4.1b).
    var onTranscript: ((LiveVoiceCallTranscript.Event, Bool) -> Void)? { get set }
    /// Observed whether the gateway supports `POST /api/audio/voice-live/release`.
    var onReleaseSupportObserved: ((Bool) -> Void)? { get set }
    /// Service ended the call (not user hang-up), classified as `EndReason`.
    var onEnded: ((VoiceLiveCall.EndReason) -> Void)? { get set }

    func start(graph: AudioGraph, backend: BackendClient, profile: String?, history: [JSONValue]) async throws
    func close()
    func setMuted(_ muted: Bool)
    func engineRestarted()
    func sendSystemNote(_ text: String, delegationID: String?)
    @discardableResult
    func speakVerbatim(_ text: String, delegationID: String?) -> Bool
    func sendToolOutput(callID: String, output: JSONValue, respond: Bool)
}

extension LiveVoiceTransport {
    var supportsVerifiedSpokenAnswers: Bool { true }
    var recentSpokenContext: String { "" }
}

/// A dismissible live-call notice shown under the header (`liveNotice`, `liveNoticeNous`,
/// `liveNoticeMovedOn`, `liveNoticeUnavailable`, `liveNoticeKeyRejected`; `docs/voice.md` §4.1a).
struct LiveNotice: Equatable, Identifiable {
    enum Action: Equatable {
        case openKeys(VoiceLiveEngine?)
        case setUpLiveVoice
        case replaceKey(engine: VoiceLiveEngine, key: String?)
    }

    let id = UUID()
    let message: String
    var actionTitle: String?
    var action: Action?
}

/// Spoken-answer guidance shown under an approval question in a live call (`liveAnswerHint`,
/// `liveAnswerHintFlagged`).
enum LiveApprovalHint: Equatable {
    case sayYesOrNo
    case flagged
}

/// A call with Hermes or a Bot (`docs/voice.md` §4, `screens/iphone/talk.elyx`). It lives in
/// `TalkCenter`, not in a screen: leaving the chat, minimising or locking the phone keeps it going.
/// Every turn is a normal message in the chat (marked Spoken), and every reply in the call is read
/// in the Bot's voice.
@MainActor
@Observable
final class TalkSession: Identifiable, TalkDisplay {
    enum Engine: Equatable {
        /// Official live voice engine (GPT-Live, Grok Voice, Gemini Live, ElevenLabs; `docs/voice.md` §4.1a).
        case live(VoiceLiveEngine)
        /// On-device transcription and endpointing, the Bot's gateway voice.
        case hermesVoice

        var isLive: Bool {
            if case .live = self { true } else { false }
        }
    }

    enum Phase: Equatable {
        case connecting
        /// Live engine resuming a dropped session (`talkReconnecting`).
        case reconnecting(VoiceLiveEngine)
        case listening
        /// A turn is running; speaking now steers it.
        case working
        case speaking
        /// Hermes needs an OK: say it, or tap the card.
        case approval
        /// A clarify question, answered by voice.
        case question
        /// A secret, sudo or sign-in: typed on the card, never spoken.
        case needsTyping
        /// A phone call or Siri took the audio.
        case onHold
        case offline
        case noMicrophone
        case failed(String)
    }

    let id = UUID()
    let conversation: ConversationModel
    let workspace: BotWorkspace
    private(set) var engine: Engine = .hermesVoice
    private(set) var phase: Phase = .connecting
    private(set) var startedAt: Date?
    /// Audio & Voice changed the engine or the voice and the call is coming back on it
    /// (`docs/voice.md` §4.3c): the state line says "Reconnecting…" until it hears again.
    private var isSwitchingVoice = false
    /// The switch's start hasn't finished: the old engine still reads as running while it stops,
    /// and the call holds at "Reconnecting…" rather than flash its old state.
    @ObservationIgnored private var switchAwaitsStart = false
    /// The first live engine the call ran on, so a call that later fell back to Hermes Voice can
    /// name both on its card ("GPT-Live → Hermes Voice", `docs/voice.md` §4.3d).
    private var firstLiveEngineTitle: String?
    /// The latest switch, so an earlier one that wakes late gives up (a quick second change).
    @ObservationIgnored private var switchGeneration = 0
    /// Why the gateway lost the last turn's words (`voice.transcribeLost`); its audio is kept for
    /// Try Again, and nothing empty is sent.
    private(set) var lostWords: String?
    /// Dismissible live-voice notice (auth fallback, Auto moved on, key rejected, live unavailable).
    private(set) var liveNotice: LiveNotice?
    /// A short note above the caption ("Ending the call", or first-use privacy disclosure).
    /// Non-privacy notices clear after 6 s; a first-use privacy notice waits until it has
    /// actually rendered on screen before marking seen and starting its 6 s clear timer.
    private(set) var notice: String? {
        didSet {
            noticeClear?.cancel()
            noticeClear = nil
            guard let notice else { return }
            if pendingPrivacyDisclosure?.message == notice {
                return
            }
            scheduleNoticeClear(for: notice)
        }
    }
    @ObservationIgnored private var noticeClear: Task<Void, Never>?
    @ObservationIgnored private var pendingPrivacyDisclosure: (key: String, message: String)?
    var showsCaptions = UserDefaults.standard.object(forKey: "voiceCaptions") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsCaptions, forKey: "voiceCaptions") }
    }
    /// iPhone: the loudspeaker rather than the earpiece. Mac: replies are read aloud.
    var prefersSpeaker = true {
        didSet {
            guard prefersSpeaker != oldValue else { return }
            #if os(iOS)
            Task { await voice.setSpeaker(prefersSpeaker) }
            #else
            if !prefersSpeaker { Task { await voice.stopSpeaking() } }
            #endif
        }
    }
    /// A line under the caption after a spoken answer that needs a tap ("Always Allow").
    private(set) var approvalHint: String?
    /// From the end of speech to the first audio of the reply, for the debug overlay
    /// (`docs/voice.md` §12).
    private(set) var lastLatency: TimeInterval?
    /// From the call starting to Listening, for the same overlay.
    private(set) var readyAfter: TimeInterval?
    @ObservationIgnored private var beganAt: TimeInterval?
    private(set) var spokenTurns = 0
    private(set) var approvalsAnswered = 0
    private(set) var stepsRun = 0

    let voice = HermesVoiceEngine()
    /// Everything said in the call, whichever engine carried it (`docs/voice.md` §4.1b). It only
    /// writes down: approvals and answers are decided by `LiveApprovalGate`, never from here.
    @ObservationIgnored private var spoken = LiveVoiceCallTranscript()
    /// The call's words that the chat doesn't have.
    private(set) var spokenLines: [CallLine] = []
    private(set) var spokenCaption = LiveVoiceCallTranscript.Caption()
    /// Moves the caption while the voice gets through words that are already here.
    @ObservationIgnored private var captionLoop: Task<Void, Never>?
    /// Live voice transport while an official live engine carries the call.
    private(set) var liveTransport: (any LiveVoiceTransport)?

    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    /// Which reply is read, by turn id, and which are still to come (`docs/voice.md` §11).
    @ObservationIgnored private var follower = SpokenReplyFollower()
    @ObservationIgnored private var interruptedReply = false
    /// The reply being followed has started to be read (barging in then stops it).
    @ObservationIgnored private var replyStarted = false
    @ObservationIgnored private var shownApproval: (id: String, since: Date)?
    @ObservationIgnored private var announced: Set<String> = []
    @ObservationIgnored private var clarifying: (request: HermesRequest, answers: [String: JSONValue], step: Int)?
    /// Tools already given a spoken note ("Checking the NAS.").
    @ObservationIgnored private var notedSteps: Set<String> = []
    @ObservationIgnored private var stepNote: Task<Void, Never>?
    @ObservationIgnored private var announcement: Task<Void, Never>?
    @ObservationIgnored private var speechEndedAt: TimeInterval?
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var startGuard = CallStartGuard()
    /// Safety gate for spoken approvals and single-use clarify utterances in live mode.
    private var approvalGate = LiveApprovalGate()
    /// Coordinates measured vs pending approval layout so each approval emits at most one
    /// consistent spoken prompt once foreground eligibility settles.
    @ObservationIgnored private var approvalPromptCoordinator = LiveApprovalPromptCoordinator()
    private static let cardOnlyApprovalHint = String(localized: "Answer on the card.")
    /// Bridge between `VoiceLiveDelegation` and `ConversationModel` turn ownership.
    @ObservationIgnored private var delegationBridge = LiveDelegationBridge()
    @ObservationIgnored private var lastVoiceContext = ""
    /// The quiet working sound's timing, and the loop that drives it while Hermes works.
    @ObservationIgnored private var workingCue = WorkingCue()
    @ObservationIgnored private var workingLoop: Task<Void, Never>?
    /// The person said goodbye: the call is waiting to end, unless more words call it off.
    @ObservationIgnored private var closing = EndCallTracker()
    /// Pinned workspace/profile/backend captured when this call was created so Open Keys / Replace
    /// Key actions cannot retarget if `BotWorkspace.update` changes the gateway in place.
    @ObservationIgnored private let callDestination: VoiceKeyDestination

    /// Creates the transport for `engine` (WebRTC for GPT-Live; WebSocket PCM with AEC for Grok
    /// Voice, Gemini Live, and ElevenLabs).
    static func makeLiveTransport(for engine: VoiceLiveEngine) -> (any LiveVoiceTransport)? {
        switch engine {
        case .gptLive: RealtimeTalk()
        case .grokLive: RealtimeSocketTalk(engine: .grokLive)
        case .elevenLabsLive: RealtimeSocketTalk(engine: .elevenLabsLive)
        case .geminiLive: GeminiLiveTalk()
        }
    }

    init(conversation: ConversationModel, workspace: BotWorkspace) {
        self.conversation = conversation
        self.workspace = workspace
        self.callDestination = VoiceKeyDestination(
            workspaceID: workspace.bot.id,
            profile: conversation.botName ?? workspace.bot.profileName,
            backendIdentity: workspace.bot.backend?.url.absoluteString ?? ""
        )
    }

    // MARK: What the screen shows

    /// Who's talking: "Hermes", or the Bot in a Bot Chat.
    var speakerName: String {
        if let name = conversation.botName { return workspace.roster?.bot(named: name)?.title ?? name }
        return "Hermes"
    }

    /// When the gateway can't speak, the call answers in this device's voice and says why; when
    /// it can't transcribe (Transcribe on: The gateway), the device hears the words and it says why.
    var setupNote: SetupStatus? {
        let setup = VoiceSetup.of(workspace)
        if transcribesOnDevice, let status = setup.status("transcription", profile: conversation.botName), status.state == .limited {
            return status
        }
        guard setup.gatewaySpeaks(profile: conversation.botName) == false else { return nil }
        return setup.status("talk", profile: conversation.botName)
    }

    /// The person chose the gateway's transcription, but this call hears on the device.
    private(set) var transcribesOnDevice = false

    var botAppearance: BotAppearance? {
        if let name = conversation.botName, let roster = workspace.roster, let bot = roster.bot(named: name) {
            return roster.appearance(for: bot)
        }
        return nil
    }

    /// "GPT-Live", "Grok Voice", "Gemini Live", "ElevenLabs" or "Hermes Voice", for the header.
    var engineName: String {
        switch engine {
        case .live(let liveEngine): liveEngine.title
        case .hermesVoice: String(localized: "Hermes Voice")
        }
    }

    var isLiveMode: Bool { engine.isLive }

    /// Where Audio & Voice reads and saves the call's voice (`docs/voice.md` §4.3c).
    var voiceSettings: CallVoiceSettings? {
        let liveEngine: VoiceLiveEngine? = if case .live(let running) = engine { running } else { nil }
        return CallVoiceSettings(
            setup: VoiceSetup.of(workspace), profile: conversation.botName,
            backend: conversation.audioBackend?.client, runningEngine: liveEngine
        )
    }

    private var liveSupportsSpokenAnswers: Bool {
        liveTransport?.supportsVerifiedSpokenAnswers ?? true
    }

    var liveApprovalHint: LiveApprovalHint? {
        guard phase == .approval, let approval = conversation.pendingApproval else { return nil }
        if approval.smartDenied { return .flagged }
        let disallowed = approval.isPaymentFill || SpokenAnswers.isIrreversible(approval)
        let canSpeak = approval.transportRequestID.map { approvalGate.canSpeakApproval(id: $0) } ?? false
        guard LiveSpokenPromptPolicy.approvalMode(
            isLive: engine.isLive,
            supportsVerifiedSpokenAnswers: liveSupportsSpokenAnswers,
            isFlagged: approval.smartDenied,
            isDisallowed: disallowed,
            canSpeakApproval: canSpeak
        ) == .spokenYesOrNo, engine.isLive else { return nil }
        return .sayYesOrNo
    }

    func reportApprovalPresentation(
        id: String,
        presentationToken: UUID,
        visibleCommand: String,
        commandOverflows: Bool,
        isForegroundVisible: Bool,
        isCovered: Bool,
        isClippedByAncestor: Bool,
        isMeasurementPending: Bool
    ) {
        guard let approval = conversation.pendingApproval,
              approval.id == id,
              let transportID = approval.transportRequestID else {
            approvalGate.updatePresentation(nil)
            return
        }
        let disallowed = approval.smartDenied || approval.isPaymentFill || SpokenAnswers.isIrreversible(approval)
        approvalGate.updatePresentation(
            LiveApprovalGate.Presentation(
                requestID: transportID,
                presentationToken: presentationToken,
                isFlagged: disallowed,
                visibleCommand: visibleCommand,
                commandOverflows: commandOverflows || isMeasurementPending,
                isForegroundVisible: isForegroundVisible,
                isCovered: isCovered,
                isClippedByAncestor: isClippedByAncestor || isMeasurementPending
            )
        )
        guard engine.isLive else { return }
        let canSpeak = approvalGate.canSpeakApproval(id: transportID)
        let decision = approvalPromptCoordinator.evaluate(
            approvalID: approval.id,
            transportID: transportID,
            presentationToken: presentationToken,
            isMeasurementPending: isMeasurementPending,
            supportsVerifiedSpokenAnswers: liveSupportsSpokenAnswers,
            isFlagged: approval.smartDenied,
            isDisallowed: disallowed,
            canSpeakApproval: canSpeak,
            target: canSpeak ? spokenApprovalTarget(approval) : ""
        )
        applyApprovalPromptDecision(decision, approvalID: approval.id)
    }

    func clearApprovalPresentation(id: String, presentationToken: UUID) {
        approvalPromptCoordinator.clearPresentation(token: presentationToken)
        if approvalGate.presentation?.presentationToken == presentationToken {
            approvalGate.updatePresentation(nil)
        }
    }

    private func applyApprovalPromptDecision(_ decision: LiveApprovalPromptCoordinator.Decision, approvalID: String) {
        switch decision {
        case .wait:
            return
        case .none(let clearCardOnlyHint):
            if clearCardOnlyHint, approvalHint == Self.cardOnlyApprovalHint {
                approvalHint = nil
            }
        case .speak(let prompt, let clearCardOnlyHint):
            if clearCardOnlyHint, approvalHint == Self.cardOnlyApprovalHint {
                approvalHint = nil
            }
            announced.insert(approvalID)
            switch prompt {
            case .speakWithYesOrNo(let target):
                speakPrompt(String(localized: "Hermes wants to \(target). Should it go ahead? Say yes or no."))
            case .speakCardOnly(let target):
                approvalHint = Self.cardOnlyApprovalHint
                speakPrompt(String(localized: "Hermes wants to \(target). Answer on the card."))
            case .genericCardOnly:
                approvalHint = Self.cardOnlyApprovalHint
                speakPrompt(String(localized: "Hermes needs your OK on the card."))
            case .flaggedCardOnly:
                break
            }
        }
    }

    func dismissLiveNotice() {
        if let pending = pendingPrivacyDisclosure, liveNotice?.message == pending.message {
            UserDefaults.standard.set(true, forKey: pending.key)
            pendingPrivacyDisclosure = nil
        }
        liveNotice = nil
    }

    /// Marks the active first-use privacy disclosure seen only after a Talk surface has actually
    /// rendered it on screen, then starts the pill auto-clear timer when applicable.
    func notePrivacyDisclosureShown() {
        guard let pending = pendingPrivacyDisclosure else { return }
        let shownInPill = (notice == pending.message)
        let shownInBanner = (liveNotice?.message == pending.message)
        guard shownInPill || shownInBanner else { return }
        UserDefaults.standard.set(true, forKey: pending.key)
        pendingPrivacyDisclosure = nil
        if shownInPill {
            scheduleNoticeClear(for: pending.message, seconds: 8)
        }
    }

    private func scheduleNoticeClear(for message: String, seconds: Int = 6) {
        noticeClear?.cancel()
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.notice == message else { return }
            self?.notice = nil
        }
    }

    func performLiveNoticeAction() {
        guard let action = liveNotice?.action else { return }
        TalkCenter.shared.isExpanded = false
        let profile = callDestination.profile.isEmpty ? nil : callDestination.profile
        let target: TalkCenter.VoiceSettingsTarget = switch action {
        case .openKeys(let engine):
            TalkCenter.VoiceSettingsTarget(
                workspaceID: callDestination.workspaceID,
                profile: profile,
                backendIdentity: callDestination.backendIdentity,
                engine: engine,
                replaceKey: nil
            )
        case .setUpLiveVoice:
            TalkCenter.VoiceSettingsTarget(
                workspaceID: callDestination.workspaceID,
                profile: profile,
                backendIdentity: callDestination.backendIdentity,
                engine: nil,
                replaceKey: nil
            )
        case .replaceKey(let engine, let key):
            TalkCenter.VoiceSettingsTarget(
                workspaceID: callDestination.workspaceID,
                profile: profile,
                backendIdentity: callDestination.backendIdentity,
                engine: engine,
                replaceKey: key
            )
        }
        TalkCenter.shared.pendingVoiceTarget = target
        TalkCenter.shared.setupRequest = .voiceSettings(target)
    }

    var route: AudioRoute { voice.route }
    var heard: String { liveTransport?.heard ?? voice.heard }
    var chat: ConversationModel? { conversation }

    /// The call's lines so far, with when each was said and the work before the Bot's words
    /// (`docs/voice.md` §4.3a, §4.3b): the captions, the live Transcript and the call's card.
    var transcriptLines: [CallLine] {
        let since = (startedAt ?? .now).addingTimeInterval(-2)
        let chat = CallTranscript.lines(of: conversation.rows, since: since, callStart: startedAt) { spokenText(of: $0) }
        return CallTranscript.merged(chat: chat, spoken: spokenLines)
    }

    /// Writes down what was said in the call (`docs/voice.md` §4.1b).
    private func noteSpoken(_ event: LiveVoiceCallTranscript.Event, overVoice: Bool = false) {
        spoken.apply(event, overVoice: overVoice)
        // Audio arrives many times a second and only moves the caption, which its loop does.
        if !event.isAudio { publishSpoken() }
        guard captionLoop == nil, !ended, spoken.captionIsMoving(at: .now) else { return }
        captionLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled else { return }
                // Asked before publishing, so the last pass shows the caption at rest.
                let isMoving = self.spoken.captionIsMoving(at: .now)
                self.publishSpoken()
                guard isMoving else { break }
            }
            self?.captionLoop = nil
        }
    }

    private func publishSpoken() {
        let lines = spoken.callLines(from: startedAt)
        if lines != spokenLines { spokenLines = lines }
        let caption = spoken.caption(at: .now, voiceIsTalking: isSpeaking)
        if caption != spokenCaption { spokenCaption = caption }
    }

    /// A reply's words as said aloud, parsed once per length of the reply: captions read the
    /// call's lines on every word, and parsing every turn's Markdown each time would add up.
    private func spokenText(of turn: AssistantTurn) -> String {
        guard !turn.answer.isEmpty else { return "" }
        // A streaming reply's last sentence may be half a sentence: it stays open until the end.
        let isWhole = turn.state != .streaming && turn.state != .waitingForApproval
        if let cached = spokenCache[turn.id], cached.length == turn.answer.utf8.count, cached.isWhole == isWhole {
            return cached.text
        }
        let sentences = MarkdownDocument(parsing: turn.answer).spokenScript(descriptions: .app).sentences.map(\.text)
        let text = CallCaptions.joined(sentences, closesLast: isWhole)
        spokenCache[turn.id] = (turn.answer.utf8.count, isWhole, text)
        return text
    }

    @ObservationIgnored private var spokenCache: [String: (length: Int, isWhole: Bool, text: String)] = [:]

    /// The line being said now, as captions show it (`docs/voice.md` §4.3a): whole words only,
    /// what's settled, then what may still change. Nil outside listening, working and speaking,
    /// where the call's single caption says what it needs.
    var liveCaption: CaptionLine? {
        // Naming the reply being said by its turn keeps it from showing twice: it is already one
        // of the call's lines.
        let turnID = (conversation.liveTurn ?? conversation.latestAssistantTurn)?.id
        if liveTransport != nil {
            switch phase {
            case .listening, .connecting, .working, .speaking:
                return spokenCaption.liveLine(voiceIsTalking: phase == .speaking, replyID: turnID, locale: TalkPreferences.language)
            default:
                return nil
            }
        }
        switch phase {
        case .listening, .connecting:
            let settled = voice.heardFinal.trimmingCharacters(in: .whitespaces)
            let changing = voice.heardVolatile.trimmingCharacters(in: .whitespaces)
            guard SpokenAnswers.hasWords(settled + changing) else { return nil }
            return CaptionLine(id: "live", isUser: true, settled: settled,
                               unsettled: settled.isEmpty ? changing : " " + changing, isLive: true)
        case .working:
            guard SpokenAnswers.hasWords(voice.heard) else { return nil }
            return CaptionLine(id: "live", isUser: true, settled: voice.heard, isLive: true)
        case .speaking:
            guard let reply = voice.player?.heardReply else { return nil }
            return CallCaptions.hermesVoiceLine(said: Array(reply.said), next: reply.next, turnID: turnID, spoken: spokenLines)
        default:
            return nil
        }
    }

    var isMuted: Bool { voice.isMuted }
    var inputLevel: Float { liveTransport?.inputLevel ?? voice.inputLevel }
    var outputLevel: Float { liveTransport?.outputLevel ?? voice.outputLevel }
    var isHearingSpeech: Bool { voice.isHearingSpeech }
    /// A room as loud as the person (`docs/voice.md` §4.2): the call says to tap, and offers Voice
    /// Isolation.
    var isLoudRoom: Bool { liveTransport?.isLoudRoom ?? voice.isLoudRoom }
    private var isSpeaking: Bool { liveTransport?.isSpeaking ?? voice.isSpeaking }

    /// The state's name under the face.
    var status: String {
        switch phase {
        case .connecting:
            if isSwitchingVoice { return String(localized: "Reconnecting…") }
            if let progress = voice.downloadProgress {
                return String(localized: "Downloading speech model · \(Int(progress * 100))%")
            }
            return String(localized: "Connecting")
        case .reconnecting(let liveEngine): return String(localized: "Reconnecting to \(liveEngine.title)")
        case .listening: return isMuted ? String(localized: "Muted") : String(localized: "Listening")
        case .working: return String(localized: "Working")
        case .speaking: return String(localized: "Speaking")
        case .approval: return String(localized: "Needs your OK")
        case .question: return String(localized: "Question")
        case .needsTyping:
            if let kind = pendingRequest?.kind {
                switch kind {
                case .clarify, .choose: return String(localized: "Needs your answer")
                default: break
                }
            }
            return String(localized: "Needs you to type")
        case .onHold: return String(localized: "On hold")
        // The card under the face says what failed; the state's name stays a word.
        case .offline: return problem?.status ?? String(localized: "Offline")
        case .noMicrophone: return String(localized: "Microphone off")
        case .failed: return String(localized: "Stopped")
        }
    }

    /// What stopped the call, shown on its card (`docs/errors.md` §9.1). "Can't reach" only when
    /// the cause is the connection; a refused key or sign-in says so instead.
    var problem: Problem? {
        switch phase {
        case .offline: Problem.talkOffline(cause: offlineCause, bot: workspace.bot.name)
        case .noMicrophone: Problem.talkNoMicrophone(speaker: speakerName, path: DeviceSetup.settingsPath(for: .microphone))
        case .failed(let cause): Problem.talkStopped(cause: cause)
        default: lostWords.map { Problem.transcribeLost(reason: $0) }
        }
    }

    /// Why the gateway or Bot Mode isn't there, when the app knows; nil when it only knows it
    /// isn't connected.
    private var offlineCause: Problem? {
        let device = VoiceSetup.deviceKind
        if conversation.isBotChat {
            guard let roster = workspace.roster, let backend = workspace.bot.backend else { return nil }
            let context = Problem.Context(backend.url, place: .backend, name: workspace.bot.name, device: device)
            switch roster.stop {
            case .refused?: return Problem.of(BackendClient.Failure.signInRequired, in: context)
            case .tokenWithheld?: return Problem.of(BackendClient.Failure.tokenNotFound, in: context)
            case .wrongServer?: return Problem.of(BackendClient.Failure.notHermes, in: context)
            case nil: break
            }
            if case .signInRequired = roster.state { return Problem.of(BackendClient.Failure.signInRequired, in: context) }
            return nil
        }
        guard case .failed(let error) = workspace.connection else { return nil }
        return Problem.of(error, in: Problem.Context(workspace.bot.baseURL, name: workspace.bot.name, device: device))
    }

    /// The big words: settled, then still changing (lighter). While speaking, the sentence being
    /// said, then the next one (lighter). On a live voice, its last words, then what the person
    /// says over them (lighter, in quotes).
    var caption: (settled: String, lighter: String)? {
        switch phase {
        case .listening, .connecting:
            if isMuted, let at = voice.mutedSpeechAt, Date.now.timeIntervalSince(at) < 3 {
                return (String(localized: "You’re muted"), "")
            }
            if liveTransport != nil {
                let heard = spokenCaption.short.user
                return heard.isEmpty ? nil : (heard, "")
            }
            let settled = voice.heardFinal.trimmingCharacters(in: .whitespaces)
            let changing = voice.heardVolatile.trimmingCharacters(in: .whitespaces)
            guard SpokenAnswers.hasWords(settled + changing) else { return nil }
            return (settled, settled.isEmpty ? changing : " " + changing)
        case .reconnecting:
            return ("", String(localized: "The call picks up where it left off."))
        case .working:
            let heard = liveTransport == nil ? voice.heard : spokenCaption.short.user
            if SpokenAnswers.hasWords(heard) { return (heard, "") }
            return workingLine.map { ("", $0) }
        case .speaking:
            if liveTransport != nil {
                let words = spokenCaption.short
                if words.user.isEmpty { return words.voice.isEmpty ? nil : (words.voice, "") }
                return words.voice.isEmpty ? (words.user, "") : (words.voice, String(localized: " “\(words.user)”"))
            }
            guard let player = voice.player, let index = player.current, index < player.queued.count else { return nil }
            let next = index + 1 < player.queued.count ? " " + CallCaptions.joined([player.queued[index + 1].text]) : ""
            return (CallCaptions.joined([player.queued[index].text]), next)
        case .approval:
            return (String(localized: "I need your OK to \(VisibleText.of(approvalSubject))."), "")
        case .question:
            return clarifyingQuestion.map { (VisibleText.of($0), "") }
        case .needsTyping:
            if let kind = pendingRequest?.kind {
                switch kind {
                case .clarify(let questions):
                    if let first = questions.first {
                        return (VisibleText.of(first.question), String(localized: " Answer on the card below."))
                    }
                case .choose(let choice):
                    return (VisibleText.of(choice.question), String(localized: " Answer on the card below."))
                default: break
                }
            }
            return (String(localized: "I need you to type that. It’s on the card below."), "")
        case .onHold:
            return ("", String(localized: "The call carries on when the other audio ends."))
        case .offline, .noMicrophone, .failed:
            // Their card says what happened and how to fix it.
            return nil
        }
    }

    var hint: String? {
        if let approvalHint, phase == .approval { return approvalHint }
        return switch phase {
        case .listening: isMuted ? String(localized: "Tap Mute to talk again") : String(localized: "Pause when you’re done")
        case .working: String(localized: "Keep talking to steer")
        case .speaking:
            // Live engines take turns themselves: only talking stops them.
            liveTransport != nil ? String(localized: "Talk to interrupt")
                : isLoudRoom ? String(localized: "It’s loud here. Tap to interrupt.") : String(localized: "Talk or tap to interrupt")
        case .approval:
            // Live mode shows its own `liveAnswerHint` capsule when spoken answering is eligible
            // (or flagged); never show generic spoken instructions when live answering is unavailable.
            (liveApprovalHint != nil || engine.isLive) ? nil : String(localized: "Say “allow once” or “deny”")
        case .question: String(localized: "Say your answer, or tap it")
        default: nil
        }
    }

    /// The step running now and since when ("df -h /volume1 · 3 s"), while working.
    var runningStep: (title: String, since: Date)? {
        guard phase == .working, let turn = conversation.liveTurn else { return nil }
        for step in turn.steps.reversed() {
            if case .tool(let tool) = step, tool.status == .running {
                let preview = tool.preview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return (preview.isEmpty ? ToolDescriptor.describe(tool.name).activeTitle : String(preview.prefix(48)), tool.startedAt ?? .now)
            }
        }
        return nil
    }

    /// A table or code the reply put in the chat, shown above the controls ("Hermes showed you a
    /// card") while the call goes on, as Markdown.
    var card: String? {
        guard let turn = conversation.liveTurn ?? conversation.latestAssistantTurn, !knownAtStart.contains(turn.id) else { return nil }
        return Self.lastCard(in: turn.answer)
    }

    /// The last fenced code block or table in a reply.
    static func lastCard(in answer: String) -> String? {
        let lines = answer.components(separatedBy: "\n")
        var cards: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                var end = index + 1
                while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("```") { end += 1 }
                guard end < lines.count else { break }
                cards.append(lines[index...end].joined(separator: "\n"))
                index = end + 1
            } else if line.hasPrefix("|") {
                var end = index
                while end + 1 < lines.count, lines[end + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|") { end += 1 }
                if end > index { cards.append(lines[index...end].joined(separator: "\n")) }
                index = end + 1
            } else {
                index += 1
            }
        }
        return cards.last
    }

    /// The face: the Bot's, or Hermes's (the main profile's violet squircle).
    var figureAppearance: BotAppearance {
        if let botAppearance { return botAppearance }
        if let roster = workspace.roster, let main = roster.visibleBots.first(where: \.isDefault) { return roster.appearance(for: main) }
        return BotAppearance(profile: "hermes")
    }

    var pendingApproval: ApprovalRequest? { conversation.pendingApproval }
    /// The request on the card while one waits (a secret, a sign-in, or a card-only question), docked in the call.
    var pendingRequest: HermesRequest? {
        conversation.requests.first(where: { !canAnswerRequestByVoice($0) }) ?? conversation.requests.first
    }

    @ObservationIgnored private var knownAtStart: Set<String> = []

    private var approvalSubject: String {
        guard let approval = conversation.pendingApproval else { return String(localized: "go on") }
        if let description = approval.description, !description.isEmpty {
            let visible = VisibleText.of(description)
            return visible.prefix(1).lowercased() + visible.dropFirst()
        }
        if let command = approval.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "run \(VisibleText.of(command))")
        }
        return String(localized: "run a command")
    }

    /// What a plain live approval speaks aloud: its decoded description and command (`VisibleText`).
    private func spokenApprovalTarget(_ approval: ApprovalRequest) -> String {
        let description = approval.description.map { VisibleText.of($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let command = approval.command.map { VisibleText.of($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        if !description.isEmpty, !command.isEmpty, !description.localizedCaseInsensitiveContains(command) {
            return "\(description.prefix(1).lowercased() + description.dropFirst()) (\(command))"
        }
        if !description.isEmpty { return description.prefix(1).lowercased() + description.dropFirst() }
        if !command.isEmpty { return String(localized: "run \(command)") }
        return String(localized: "run a command")
    }

    private var clarifyingQuestion: String? {
        guard let clarifying else { return nil }
        switch clarifying.request.kind {
        case .clarify(let questions): return questions[min(clarifying.step, questions.count - 1)].question
        case .choose(let choice): return choice.question
        default: return nil
        }
    }

    /// "Checking the NAS, then the snapshots.": the plan step in progress, else the turn's status.
    private var workingLine: String? {
        let turn = conversation.liveTurn
        if let item = turn?.plan.first(where: { $0.status == .inProgress }) { return item.content }
        return conversation.liveStatus
    }

    // MARK: Lifecycle

    func begin() {
        guard watchers.isEmpty, !ended else { return }
        startedAt = .now
        beganAt = ProcessInfo.processInfo.systemUptime
        // What voice the gateway has, so the call can say why if it falls back.
        Task { [workspace, conversation] in await VoiceSetup.of(workspace).checkIfStale(profile: conversation.botName) }
        follower = SpokenReplyFollower(
            knownTurns: Set(conversation.rows.compactMap { item -> String? in
                if case .assistant(let turn) = item { return turn.id }
                return nil
            }),
            live: conversation.liveTurn, isWorking: conversation.isWorking,
            sentTurns: conversation.sentTurns, redirects: conversation.redirects
        )
        knownAtStart = follower.knownTurns
        voice.onTurn = { [weak self] words, endedAt in self?.deliver(words, endedAt: endedAt) }
        voice.onBargeIn = { [weak self] in self?.bargedIn() }
        voice.onFirstAudio = { [weak self] at in self?.firstAudio(at: at) }
        voice.onInterruption = { [weak self] began in self?.interruption(began) }
        voice.onMuteChanged = { [weak self] muted in self?.liveTransport?.setMuted(muted) }
        voice.onEngineRestarted = { [weak self] in self?.liveTransport?.engineRestarted() }
        voice.onVoiceFellBack = { [weak self] why in
            guard let self else { return }
            VoiceSetup.of(self.workspace).noteSpeechFailure(why, profile: self.conversation.botName)
        }
        voice.onTranscriptionLost = { [weak self] why in self?.lostWords = why }
        voice.onTranscriptionFellBack = { [weak self] why in
            guard let self else { return }
            self.transcribesOnDevice = true
            VoiceSetup.of(self.workspace).noteTranscriptionFailure(why, profile: self.conversation.botName)
        }
        voice.pause = TalkPreferences.pause
        watchers = [
            Task { [weak self] in await self?.startEngine() },
            Task { [weak self] in
                guard let conversation = self?.conversation else { return }
                // The reply, approvals, queue, redirect resolutions and requests: followed as they change.
                let changes = Observations { [conversation] in
                    ConversationSnapshot(
                        live: conversation.liveTurn, latest: conversation.latestAssistantTurn,
                        approval: conversation.pendingApproval?.id, requests: conversation.requests.map(\.id),
                        isWorking: conversation.isWorking, sentTurns: conversation.sentTurns,
                        redirects: conversation.redirects, latestBeforeSent: conversation.latestBeforeSent,
                        status: conversation.liveStatus,
                        queuedIDs: conversation.queuedTurnIDs,
                        promotedFromQueuedID: conversation.lastPromotedQueuedID,
                        promotedQueuedTurns: conversation.promotedQueuedTurns,
                        withdrawnQueuedIDs: conversation.withdrawnQueuedIDs,
                        redirectResolutions: conversation.redirectResolutions,
                        promotedHeldTurns: conversation.promotedHeldTurns,
                        withdrawnHeldTokens: conversation.withdrawnHeldTokens,
                        repurposedProvisionalTurns: conversation.repurposedProvisionalTurns,
                        unconfirmedCancelledTurnIDs: conversation.unconfirmedCancelledTurnIDs
                    )
                }
                for await snapshot in changes {
                    guard let self, !self.ended else { return }
                    self.follow(snapshot)
                }
            },
            Task { [weak self] in
                // The Live Activity: the state, Mute and the last words, as they change (it keeps
                // to its own budget).
                let changes = Observations { [weak self] in
                    self.map { ActivitySnapshot(phase: $0.phase, muted: $0.isMuted, caption: $0.caption.map { $0.settled + $0.lighter }) }
                }
                for await _ in changes {
                    guard let self, !self.ended else { return }
                    TalkCenter.shared.sessionChanged(self)
                }
            },
            Task { [weak self] in
                guard let voice = self?.voice else { return }
                let changes = Observations { [weak self, voice] in
                    EngineSnapshot(state: voice.state, speaking: self?.liveTransport?.isSpeaking ?? voice.isSpeaking, muted: voice.isMuted,
                                   interrupted: voice.isInterrupted, liveState: self?.liveTransport?.state)
                }
                for await _ in changes {
                    guard let self, !self.ended else { return }
                    self.updatePhase()
                }
            },
        ]
    }

    /// Ends the call: what's said stops, the audio goes back, and the call is summed up.
    @discardableResult
    func end(reason: VoiceLiveCall.EndReason? = nil) -> CallRecord? {
        guard !ended else { return nil }
        ended = true
        startGuard.endCall()
        approvalGate.setCallActive(false)
        approvalPromptCoordinator.reset()
        noticeClear?.cancel()
        noticeClear = nil
        pendingPrivacyDisclosure = nil
        watchers.forEach { $0.cancel() }
        watchers = []
        workingLoop?.cancel()
        workingLoop = nil
        voice.stopWorking()
        stepNote?.cancel()
        announcement?.cancel()
        follower.end()
        let hadTransport = liveTransport != nil
        captionLoop?.cancel()
        captionLoop = nil
        // Words the person was in the middle of when the call ended were heard too.
        if !hadTransport, phase == .listening || phase == .working { keepUnsent(voice.heard) }
        spoken.finish()
        publishSpoken()
        let endedEngineTitle: String? = if case .live(let liveEngine) = engine { liveEngine.title } else { nil }
        liveTransport?.close()
        liveTransport = nil
        delegationBridge.reset()
        conversation.clearUnconfirmedCancels()
        let backend = conversation.audioBackend
        if !hadTransport {
            LiveVoiceGrantStore.shared.invalidate(workspaceID: workspace.id, profile: backend?.profile)
        }
        Task {
            await voice.stopSpeaking()
            voice.cue(.end)
            try? await Task.sleep(for: .milliseconds(250))
            await voice.stop()
            if let backend { await backend.client.ttsLease("app:talk", active: false, profile: backend.profile) }
        }
        guard let startedAt else { return nil }
        let endedAt = Date.now
        // A step still running when the call ends is kept as done, so the card stops counting.
        let lines = CallTranscript.settled(transcriptLines.filter { !$0.text.isEmpty || $0.work != nil }, at: endedAt)
        return CallRecord(
            id: id, session: conversation.sessionID, botName: conversation.botName, title: speakerName,
            startedAt: startedAt, endedAt: endedAt, turns: spokenTurns, approvals: approvalsAnswered, steps: stepsRun,
            engineTitle: endedEngineTitle, endReasonRaw: reason?.rawValue, lines: lines,
            startedEngineTitle: firstLiveEngineTitle
        )
    }

    /// Audio & Voice saved a new engine or voice (`docs/voice.md` §4.3c): the call reconnects on it
    /// at once, and the turns so far go along as history, as when it started.
    func reconnectVoice() {
        guard !ended, startedAt != nil else { return }
        switchGeneration += 1
        let generation = switchGeneration
        isSwitchingVoice = true
        switchAwaitsStart = true
        approvalGate.setCallActive(false)
        approvalPromptCoordinator.reset()
        let transport = liveTransport
        liveTransport = nil
        transport?.close()
        // Nothing said so far goes on in the next connection.
        spoken.finish()
        publishSpoken()
        delegationBridge.reset()
        engine = .hermesVoice
        if transport == nil {
            LiveVoiceGrantStore.shared.invalidate(workspaceID: workspace.id, profile: conversation.audioBackend?.profile)
        }
        let wasMuted = voice.isMuted
        Task { [weak self] in
            guard let self else { return }
            await self.voice.stopSpeaking()
            await self.voice.stop()
            guard !self.ended, generation == self.switchGeneration else { return }
            // Stopping the audio unmutes it; a muted call comes back muted.
            if wasMuted { self.voice.setMuted(true) }
            self.updatePhase()
            await self.startEngine()
            if generation == self.switchGeneration { self.switchAwaitsStart = false }
            self.updatePhase()
        }
    }

    /// Mute is the microphone only: the Bot carries on, and unmuting carries on from there.
    func toggleMute() {
        voice.setMuted(!voice.isMuted)
        updatePhase()
    }

    /// A tap while the Bot speaks: stop it, and stop the turn if it's still writing.
    func interrupt() {
        guard voice.isSpeaking, liveTransport == nil else { return }
        Task { await voice.stopSpeaking(fade: true) }
        bargedIn()
    }

    /// Offline or failed → Try Again; no microphone after the person fixed Settings.
    func retry() {
        if problem?.id == "voice.transcribeLost" {
            // The card comes back with the new reason if the gateway fails again.
            lostWords = nil
            voice.retryLostTurn()
            return
        }
        Task {
            if let roster = workspace.roster, conversation.isBotChat || !workspace.connection.isOnline {
                await roster.reconnectNow()
            }
            if !workspace.connection.isOnline { await workspace.connect() }
            phase = .connecting
            if voice.state != .running { await startEngine() }
            updatePhase()
        }
    }

    /// An answer tapped on the approval card, for the request that card showed. Always Allow, a
    /// flagged command and anything that can't be undone ask for Face ID first (`docs/voice.md` §4.3).
    func respond(_ choice: ApprovalChoice, to approval: ApprovalRequest) {
        guard conversation.pendingApproval?.id == approval.id else { return }
        // A card fill's own card asked for Face ID already (`PaymentApprovalCard`).
        let risky = choice != .deny && !approval.isPaymentFill && (choice == .always || approval.smartDenied || SpokenAnswers.isIrreversible(approval))
        Task {
            if risky, !(await Self.confirmWithOwner(String(localized: "Allow \(speakerName) to go ahead"))) { return }
            // Face ID takes a moment: the request may have been answered elsewhere, or another
            // taken its place. The answer goes to the one the card showed, or nowhere.
            guard conversation.pendingApproval?.id == approval.id else { return }
            approvalHint = nil
            approvalsAnswered += 1
            conversation.respond(to: approval, with: choice)
        }
    }

    // MARK: Engine

    private func startEngine() async {
        let token = startGuard.beginStart()
        // Bot Mode still connecting (a cold launch): the Bot's voice and live voice come from it,
        // so give it a moment.
        if conversation.audioBackend == nil, let roster = workspace.roster, !roster.isConnected {
            for _ in 0..<20 where !roster.isConnected && startGuard.isCurrent(token) && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        let backend = conversation.audioBackend
        // Keeps the Bot's voice warm for the call; nothing waits for it.
        if let backend { Task { await backend.client.ttsLease("app:talk", active: true, profile: backend.profile) } }
        // Whether live voice runs is asked while the microphone and the audio session get ready.
        let useDeviceHermesVoice = TalkPreferences.useHermesVoiceOnThisDevice
        async let liveStatusRead = Self.readLiveStatus(backend, overrideOff: useDeviceHermesVoice)
        // If setup already knows a socket engine is ready for this profile — and debug loopback is
        // not blocking external vendor sessions — pre-warm its token grant in memory while the
        // microphone and AEC audio session spin up.
        if let backend, !useDeviceHermesVoice {
            let setup = VoiceSetup.of(workspace)
            if let knownStatus = setup.liveStatus(for: conversation.botName),
               let knownEngine = knownStatus.engine,
               knownStatus.available,
               knownEngine.usesSocket,
               Self.socketDispatchPlan(backend: backend.client, candidates: [knownEngine]).canPrewarmSocket {
                let config = setup.liveConfig(for: conversation.botName)
                LiveVoiceGrantStore.shared.prewarm(
                    workspace: workspace,
                    profile: backend.profile,
                    backend: backend.client,
                    engine: knownEngine,
                    status: knownStatus,
                    config: config,
                    history: realtimeHistory,
                    allowLocalHosts: Self.allowLocalVendorHosts(for: backend.client)
                )
            }
        }
        guard await voice.takeAudio(speaker: prefersSpeaker) else {
            LiveVoiceGrantStore.shared.invalidate(workspaceID: workspace.id, profile: backend?.profile)
            _ = await liveStatusRead
            updatePhase()
            return
        }
        guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        if let backend, !useDeviceHermesVoice, let status = await liveStatusRead {
            if await startConfiguredLiveVoice(status: status, backend: backend, token: token) { return }
        }
        guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        await startHermesVoice(token: token)
    }

    private static func readLiveStatus(_ backend: (client: BackendClient, profile: String?)?, overrideOff: Bool) async -> VoiceLiveStatus? {
        guard let backend, !overrideOff else { return nil }
        return try? await backend.client.voiceLiveStatus(profile: backend.profile)
    }

    /// Starts the server-configured live engine (`voice.voice_chat_mode`), walking Auto's order on
    /// failure and surfacing real structured errors or fallback notices. Returns false to fall back
    /// to Hermes Voice.
    private func startConfiguredLiveVoice(status: VoiceLiveStatus, backend: (client: BackendClient, profile: String?), token: UInt64) async -> Bool {
        // Explicitly set to Hermes Voice (`chained`) on the server: no notice, just run Hermes Voice.
        if status.selected == "chained" || (status.engine == nil && status.available) { return false }
        let isAuto = status.selected == "auto"
        let rawCandidates = Self.liveCandidates(for: status)
        guard !rawCandidates.isEmpty else {
            let reason = status.reason ?? status.engine.flatMap { status.engines[$0]?.reason }
                ?? String(localized: "no realtime voice credential (OpenAI, xAI or Gemini)")
            liveNotice = LiveNotice(
                message: String(localized: "Live voice isn’t available: \(reason). Using Hermes Voice instead."),
                actionTitle: String(localized: "Set Up Live Voice"),
                action: .setUpLiveVoice
            )
            return false
        }
        let dispatchPlan = Self.socketDispatchPlan(backend: backend.client, candidates: rawCandidates)
        let candidates = dispatchPlan.candidates
        guard !candidates.isEmpty else {
            if let refusal = dispatchPlan.refusalMessage {
                liveNotice = LiveNotice(
                    message: String(localized: "\(refusal) Using Hermes Voice instead."),
                    actionTitle: String(localized: "Set Up Live Voice"),
                    action: .setUpLiveVoice
                )
            }
            return false
        }

        var firstFailed: VoiceLiveEngine?
        var lastError: (engine: VoiceLiveEngine, error: any Error)?
        for candidate in candidates {
            guard startGuard.isCurrent(token), !Task.isCancelled else { return true }
            guard let transport = Self.makeLiveTransport(for: candidate) else {
                if firstFailed == nil { firstFailed = candidate }
                continue
            }
            if let realtime = transport as? RealtimeTalk {
                realtime.expectsNousRelease = status.engines[.gptLive]?.runsOnNous == true
            } else if candidate.usesSocket {
                let allowLocal = Self.allowLocalVendorHosts(for: backend.client)
                let config = VoiceSetup.of(workspace).liveConfig(for: conversation.botName)
                let prewarmed = await LiveVoiceGrantStore.shared.take(
                    workspace: workspace,
                    profile: backend.profile,
                    backend: backend.client,
                    engine: candidate,
                    status: status,
                    config: config,
                    history: realtimeHistory
                )
                guard startGuard.isCurrent(token), !Task.isCancelled else { return true }
                if let socketTalk = transport as? RealtimeSocketTalk {
                    socketTalk.allowLocalHosts = allowLocal
                    socketTalk.prewarmedAnswer = prewarmed
                } else if let geminiTalk = transport as? GeminiLiveTalk {
                    geminiTalk.allowLocalHosts = allowLocal
                    geminiTalk.prewarmedAnswer = prewarmed
                    geminiTalk.configuredModel = status.engines[.geminiLive]?.model ?? config.geminiModel
                    geminiTalk.configuredVoice = status.engines[.geminiLive]?.voice ?? config.geminiVoice
                    geminiTalk.turnDetection = config.geminiTurnDetection
                    geminiTalk.googleSearch = config.geminiGoogleSearch
                }
            }
            do {
                try await startLive(candidate, transport: transport, backend: backend, token: token)
                guard startGuard.isCurrent(token), !Task.isCancelled else { return true }
                let row = status.engines[candidate]
                let startNotice = LiveVoiceStartNotice.resolve(
                    engine: candidate,
                    baseExplainedKey: TalkPreferences.liveExplainedKey(for: candidate),
                    row: row,
                    authFallback: transport.authFallback,
                    autoFallbackFrom: isAuto ? firstFailed : nil,
                    alreadyExplained: { UserDefaults.standard.bool(forKey: $0) }
                )
                switch startNotice {
                case .banner(let message, let openKeysEngine, let privacyKey):
                    if let privacyKey {
                        pendingPrivacyDisclosure = (key: privacyKey, message: message)
                    }
                    liveNotice = LiveNotice(
                        message: message,
                        actionTitle: openKeysEngine == nil ? nil : String(localized: "Open Keys"),
                        action: openKeysEngine.map { .openKeys($0) }
                    )
                case .pill(let message, let privacyKey):
                    pendingPrivacyDisclosure = (key: privacyKey, message: message)
                    notice = message
                case .none:
                    break
                }
                return true
            } catch {
                LiveVoiceGrantStore.shared.invalidate(workspaceID: workspace.id, profile: backend.profile, engine: candidate)
                TalkCenter.logger.error("live voice \(candidate.rawValue, privacy: .public) didn't start: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
                if firstFailed == nil { firstFailed = candidate }
                lastError = (candidate, error)
                if case .apiKeyRejected(let message, let key)? = VoiceLiveError.classify(error) {
                    VoiceSetup.of(workspace).noteLiveKeyRejected(
                        APIKeyRejected(status: 502, message: message, key: key),
                        engine: candidate,
                        profile: conversation.botName
                    )
                }
                if !isAuto { break }
            }
        }
        guard startGuard.isCurrent(token), !Task.isCancelled else { return true }
        if let lastError {
            liveNotice = Self.failureNotice(for: lastError.error, engine: lastError.engine)
        } else if let firstFailed {
            liveNotice = LiveNotice(
                message: String(localized: "\(firstFailed.title) isn’t available in this build yet. Using Hermes Voice instead."),
                actionTitle: String(localized: "Set Up Live Voice"),
                action: .setUpLiveVoice
            )
        }
        return false
    }

    private static func liveCandidates(for status: VoiceLiveStatus) -> [VoiceLiveEngine] {
        if status.selected == "auto" {
            var order: [VoiceLiveEngine] = []
            if let primary = status.engine, status.available { order.append(primary) }
            for engine in VoiceLiveEngine.autoOrder where !order.contains(engine) && status.engines[engine]?.available == true {
                order.append(engine)
            }
            return order
        }
        guard let engine = status.engine, status.available else { return [] }
        return [engine]
    }

    private static func failureNotice(for error: any Error, engine: VoiceLiveEngine) -> LiveNotice {
        switch VoiceLiveError.classify(error) {
        case .apiKeyRejected(let message, let key)?:
            return LiveNotice(
                message: String(localized: "\(message) Using Hermes Voice for this call."),
                actionTitle: String(localized: "Replace Key"),
                action: .replaceKey(engine: engine, key: key ?? VoiceProviders.live(engine).keys.first)
            )
        case .missingCredential(let message)?:
            return LiveNotice(
                message: String(localized: "Live voice isn’t available: \(message). Using Hermes Voice instead."),
                actionTitle: String(localized: "Set Up Live Voice"),
                action: .setUpLiveVoice
            )
        case .refused(let message)?, .badRequest(let message)?:
            return LiveNotice(
                message: String(localized: "\(message) Using Hermes Voice instead."),
                actionTitle: String(localized: "Set Up Live Voice"),
                action: .setUpLiveVoice
            )
        case .noAnswer?, .hostNotAllowed?, nil:
            let cause = Problem.liveCall(error, engine: engine)?.cause ?? String(localized: "\(engine.title) couldn’t connect.")
            return LiveNotice(
                message: String(localized: "\(cause) Using Hermes Voice instead."),
                actionTitle: String(localized: "Set Up Live Voice"),
                action: .setUpLiveVoice
            )
        }
    }

    private static func socketDispatchPlan(
        backend: BackendClient,
        candidates: [VoiceLiveEngine]
    ) -> VoiceLiveSocketDispatchPolicy.Plan {
        #if DEBUG
        return VoiceLiveSocketDispatchPolicy.plan(
            isDebug: true,
            loopbackEnabled: RealtimeLoopback.isOn,
            mockHandshakeEnabled: RealtimeLoopback.allowsMockHandshake,
            backendURL: backend.baseURL,
            candidates: candidates
        )
        #else
        return VoiceLiveSocketDispatchPolicy.plan(
            isDebug: false,
            loopbackEnabled: false,
            mockHandshakeEnabled: false,
            backendURL: backend.baseURL,
            candidates: candidates
        )
        #endif
    }

    private static func allowLocalVendorHosts(for backend: BackendClient) -> Bool {
        #if DEBUG
        let raw = ProcessInfo.processInfo.environment["HERMES_BOOTSTRAP_BACKEND"]
            ?? UserDefaults.standard.string(forKey: "HERMES_BOOTSTRAP_BACKEND")
        let bootstrap = raw.flatMap(BackendLink.normalizedURL(from:))
        return VoiceLiveLocalHostPolicy.allows(
            isDebug: true,
            backendURL: backend.baseURL,
            bootstrapBackendURL: bootstrap
        )
        #else
        return false
        #endif
    }

    private func startHermesVoice(token: UInt64) async {
        guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        engine = .hermesVoice
        approvalGate.setCallActive(false)
        approvalPromptCoordinator.reset()
        noticeClear?.cancel()
        noticeClear = nil
        pendingPrivacyDisclosure = nil
        let backend = conversation.audioBackend
        let device = DeviceVoice(language: DeviceVoice.language(of: conversation.latestAssistantTurn?.answer ?? ""))
        let gateway = backend.map { GatewayVoice(backend: $0.client, profile: $0.profile) }
        let transcription = await gatewayTranscription(backend, token: token)
        guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        if voice.state == .running {
            // Taking over from live voice: the audio is already ours.
            await voice.listen(voice: gateway ?? device, fallback: gateway == nil ? nil : device, contextualStrings: contextualStrings,
                               transcription: transcription)
        } else {
            await voice.start(voice: gateway ?? device, fallback: gateway == nil ? nil : device,
                              contextualStrings: contextualStrings, speaker: prefersSpeaker, transcription: transcription)
        }
        guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        if voice.state == .running { voice.cue(.start) }
        updatePhase()
    }

    /// Transcribe on: The gateway, when the gateway says it can transcribe as you speak
    /// (voice-config `stt.streaming`). Otherwise the device hears the words and the call says why.
    private func gatewayTranscription(_ backend: (client: BackendClient, profile: String?)?, token: UInt64) async -> HermesVoiceEngine.GatewayTranscription? {
        guard TalkPreferences.transcribeOn == .gateway else { return nil }
        guard let backend, (try? await backend.client.voiceConfig(profile: backend.profile))?.stt.streaming == true else {
            guard startGuard.isCurrent(token), !Task.isCancelled else { return nil }
            transcribesOnDevice = true
            await VoiceSetup.of(workspace).check(profile: conversation.botName)
            return nil
        }
        guard startGuard.isCurrent(token), !Task.isCancelled else { return nil }
        return HermesVoiceEngine.GatewayTranscription(backend: backend.client, profile: backend.profile)
    }

    /// Connects a `LiveVoiceTransport` and wires its delegation, turn and end callbacks.
    private func startLive(
        _ liveEngine: VoiceLiveEngine,
        transport: any LiveVoiceTransport,
        backend: (client: BackendClient, profile: String?),
        token: UInt64
    ) async throws {
        let graph: AudioGraph?
        if liveEngine.usesSocket {
            graph = await voice.runLiveSocket()
            guard startGuard.isCurrent(token), !Task.isCancelled else { return }
        } else {
            graph = voice.runRealtime()
        }
        guard let graph else {
            if voice.state == .denied { return }
            throw VoiceLiveError.noAnswer(liveEngine)
        }
        let voiceSetup = VoiceSetup.of(workspace)
        let botProfile = conversation.botName
        transport.onReleaseSupportObserved = { [weak voiceSetup] supported in
            voiceSetup?.noteLiveReleaseSupport(supported, profile: botProfile)
        }
        transport.onDelegation = { [weak self, weak transport] id, prompt, context in
            guard let self, let transport, self.liveTransport === transport else { return }
            self.delegated(id, prompt: prompt, context: context)
        }
        transport.onTranscript = { [weak self, weak transport] event, overVoice in
            guard let self, let transport, self.liveTransport === transport else { return }
            self.noteSpoken(event, overVoice: overVoice)
        }
        transport.onToolCall = { [weak self, weak transport] name, callID, arguments in
            guard let self, let transport, self.liveTransport === transport else { return }
            self.handleLiveToolCall(name: name, callID: callID, arguments: arguments)
        }
        transport.onUserSpeechStarted = { [weak self, weak transport] utteranceID in
            guard let self, let transport, self.liveTransport === transport else { return }
            self.approvalGate.noteSpeechStarted(utteranceID: utteranceID)
        }
        transport.onEnded = { [weak self, weak transport] reason in
            guard let self, let transport, self.liveTransport === transport else { return }
            self.liveEnded(reason)
        }
        transport.onPersonTurn = { [weak self, weak transport] utteranceID, words, overBot in
            guard let self, let transport, self.liveTransport === transport else { return false }
            return self.livePersonTurn(utteranceID: utteranceID, words: words, overBot: overBot)
        }
        transport.onPersonWords = { [weak self, weak transport] words in
            guard let self, let transport, self.liveTransport === transport else { return }
            self.closing.transcribed(words)
        }
        self.liveTransport = transport
        self.engine = .live(liveEngine)
        if firstLiveEngineTitle == nil { firstLiveEngineTitle = liveEngine.title }
        // Propagate any mute state toggled before installation or between Auto attempts before
        // capture and audio send loops start.
        transport.setMuted(voice.isMuted)
        do {
            try await transport.start(graph: graph, backend: backend.client, profile: backend.profile, history: realtimeHistory)
            guard startGuard.isCurrent(token), !Task.isCancelled else {
                if self.liveTransport === transport { self.liveTransport = nil }
                transport.close()
                return
            }
        } catch {
            if self.liveTransport === transport { self.liveTransport = nil }
            transport.close()
            throw error
        }
        approvalGate.setCallActive(transport.state == .live)
        voice.cue(.start)
        updatePhase()
    }

    /// The live service ended the call (lost connection, closed, or session limit): end the call
    /// cleanly so `CallSummaryCard` (`callSummaryEnded`) lands in the chat with the reason and
    /// Call Again (`docs/voice.md` §4.1a).
    private func liveEnded(_ reason: VoiceLiveCall.EndReason) {
        guard !ended, liveTransport != nil else { return }
        approvalGate.setCallActive(false)
        approvalPromptCoordinator.reset()
        noticeClear?.cancel()
        noticeClear = nil
        pendingPrivacyDisclosure = nil
        TalkCenter.shared.end(reason: reason)
    }

    /// Settled fresh user words heard by a live engine: validates spoken approvals and clarify
    /// answers strictly through `LiveApprovalGate`, then checks closing phrases. Fails closed
    /// whenever `utteranceID == nil` (no verifiable `speech_started` onset). Returns `true` when
    /// consumed so the same words do not also trigger delegation.
    private func livePersonTurn(utteranceID: UInt64?, words: String, overBot: Bool) -> Bool {
        guard !ended, SpokenAnswers.hasWords(words) else { return false }
        if !overBot, let approval = conversation.pendingApproval {
            guard let utteranceID else { return false }
            return handleLiveSpokenApproval(approval, words: words, utteranceID: utteranceID)
        }
        if !overBot, clarifying != nil {
            guard let utteranceID else { return false }
            if approvalGate.consumeClarifyUtterance(source: .userSpeech, utteranceID: utteranceID) != nil {
                answerClarify(with: words)
                return true
            }
            return false
        }
        return endsByVoice(words, overBot: overBot)
    }

    /// Applies `LiveApprovalGate` to a fresh spoken utterance for `approval`: never accepts model
    /// tool arguments, missing/empty transport request IDs, hidden/overflowing/flagged cards,
    /// A→B swaps, overlap, or replays.
    private func handleLiveSpokenApproval(_ approval: ApprovalRequest, words: String, utteranceID: UInt64) -> Bool {
        if approval.smartDenied {
            approvalHint = String(localized: "Flagged: answer on the card")
            return true
        }
        guard let transportID = approval.transportRequestID,
              approvalGate.canSpeakApproval(id: transportID) else {
            approvalHint = String(localized: "Answer on the card.")
            return false
        }
        switch SpokenAnswers.approval(words, for: approval, shownFor: LiveApprovalGate.minimumReadingDelay) {
        case .allow(let choice):
            if let verifiedID = approvalGate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: utteranceID),
               let liveApproval = conversation.pendingApproval,
               liveApproval.transportRequestID == verifiedID,
               liveApproval.id == approval.id {
                approvalHint = nil
                approvalsAnswered += 1
                conversation.respond(to: liveApproval, with: choice)
                return true
            }
            if approvalGate.lastAllowRejectedForReadingDelay || !approvalGate.canAcceptAllow(id: transportID) {
                approvalHint = String(localized: "Take a moment to read it, then say yes or no.")
                return true
            }
            return false
        case .deny:
            if let verifiedID = approvalGate.consumeApprovalDecision(.deny, source: .userSpeech, utteranceID: utteranceID),
               let liveApproval = conversation.pendingApproval,
               liveApproval.transportRequestID == verifiedID,
               liveApproval.id == approval.id {
                approvalHint = nil
                approvalsAnswered += 1
                conversation.respond(to: liveApproval, with: .deny)
                return true
            }
            return false
        case .needsTap(.always):
            approvalHint = String(localized: "Always Allow needs a tap and Face ID.")
            return true
        case .needsTap(.flagged):
            approvalHint = String(localized: "Flagged: answer on the card")
            return true
        case .needsTap(.irreversible):
            approvalHint = String(localized: "This can’t be undone, so it needs a tap and Face ID. Or say “deny”.")
            return true
        case .needsTap(.cardFill):
            approvalHint = String(localized: "Filling your card needs Fill Card on the card and Face ID. Or say “don’t fill”.")
            return true
        case .tooSoon:
            approvalHint = String(localized: "Take a moment to read it, then say yes or no.")
            return true
        case .notUnderstood:
            approvalHint = String(localized: "Didn’t catch that. Say yes or no, or tap the card.")
            return false
        }
    }

    /// The recent chat as GPT-Live items: the newest 24 messages, 6000 characters in all, each cut
    /// to 1200 (as Hermes Desktop sends it).
    private var realtimeHistory: [JSONValue] {
        var items: [JSONValue] = []
        var size = 0
        for item in conversation.rows.suffix(24).reversed() {
            let (role, text): (String, String)
            switch item {
            case .user(let entry): (role, text) = ("user", entry.text)
            case .assistant(let turn): (role, text) = ("assistant", MarkdownDocument(parsing: turn.answer).spokenScript(descriptions: .app).text)
            default: continue
            }
            let cut = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1200))
            guard !cut.isEmpty, size + cut.count <= 6000 else { continue }
            size += cut.count
            items.append(.object([
                "type": .string("message"), "role": .string(role),
                "content": .array([.object(["type": .string(role == "user" ? "input_text" : "output_text"), "text": .string(cut)])]),
            ]))
        }
        return items.reversed()
    }

    /// Bridges `LiveDelegationBridge` onto `ConversationModel` and the active `LiveVoiceTransport`.
    private nonisolated struct DelegationActions: LiveDelegationBridge.Actions, Sendable {
        let session: TalkSession
        let transport: any LiveVoiceTransport

        var snapshot: LiveDelegationBridge.ConversationSnapshot {
            MainActor.assumeIsolated { session.delegationSnapshot() }
        }
        var isVoiceAlive: Bool {
            MainActor.assumeIsolated { transport.state == .live || transport.state == .reconnecting }
        }
        var lastResponseSpoke: Bool {
            MainActor.assumeIsolated { transport.lastResponseSpoke }
        }
        var supportsGatewayRedirect: Bool {
            MainActor.assumeIsolated { session.conversation.usesGateway }
        }

        func submitNewDelegation(_ text: String, aside: VoiceAside) -> LiveDelegationBridge.SubmitOutcome {
            MainActor.assumeIsolated {
                let context = session.lastVoiceContext.isEmpty ? session.voiceContext : session.lastVoiceContext
                let outcome = session.conversation.submitDelegatedTurn(
                    text, voice: VoiceTurn(isVoiceTurn: false, context: context, aside: aside)
                )
                if outcome != .rejected {
                    session.spokenTurns += 1
                    session.noteSpoken(.delegated(prompt: text))
                }
                return outcome
            }
        }

        func updateOwnedQueued(id queuedID: UUID, text: String, aside: VoiceAside) -> Bool {
            MainActor.assumeIsolated {
                guard session.conversation.updateQueued(id: queuedID, text: text, aside: aside) else { return false }
                session.noteSpoken(.delegated(prompt: text))
                return true
            }
        }

        func redirectOwnedTurn(id turnID: String, delegationID: String?, text: String, aside: VoiceAside) -> LiveDelegationBridge.RedirectOutcome {
            MainActor.assumeIsolated {
                let outcome = session.conversation.redirectOwnedTurn(id: turnID, delegationID: delegationID, text: text, aside: aside)
                if outcome != .rejected { session.noteSpoken(.delegated(prompt: text)) }
                return outcome
            }
        }

        func cancelOwnedRedirects(forTurnID turnID: String?, delegationID: String?) {
            MainActor.assumeIsolated {
                session.conversation.cancelOwnedRedirects(forTurnID: turnID, delegationID: delegationID)
            }
        }

        func stopOwnedTurn(id turnID: String) {
            MainActor.assumeIsolated {
                session.conversation.stopOwnedTurn(id: turnID)
            }
        }

        func withdrawOwnedQueued(id queuedID: UUID) {
            MainActor.assumeIsolated {
                session.conversation.withdrawQueued(id: queuedID)
            }
        }

        func markHeldTokenCancelled(_ token: UUID) {
            MainActor.assumeIsolated {
                session.conversation.markVoiceHeldTokenCancelled(token)
            }
        }

        func consumeUnconfirmedCancel(turnID: String) {
            MainActor.assumeIsolated {
                session.conversation.consumeUnconfirmedCancel(turnID: turnID)
            }
        }

        func sendToolOutput(callID: String, output: JSONValue, respond: Bool) {
            MainActor.assumeIsolated {
                transport.sendToolOutput(callID: callID, output: output, respond: respond)
            }
        }

        func systemNote(_ text: String, delegationID: String?) {
            MainActor.assumeIsolated {
                transport.sendSystemNote(text, delegationID: delegationID)
            }
        }

        func speakVerbatim(_ text: String, delegationID: String?) -> Bool {
            MainActor.assumeIsolated {
                guard transport.speakVerbatim(text, delegationID: delegationID) else { return false }
                // The chat has this reply: the voice reading it out isn't another line.
                session.noteSpoken(.relayed(text))
                return true
            }
        }
    }

    private func delegationSnapshot() -> LiveDelegationBridge.ConversationSnapshot {
        var settled: [LiveDelegationBridge.SettledTurn] = []
        var lastUserText = ""
        for item in conversation.rows {
            switch item {
            case .user(let entry):
                lastUserText = entry.text
            case .assistant(let turn):
                // `conversation.rows` includes the currently streaming `liveTurn`; only settled
                // turns belong in `settledTurns` so an active provisional row never prematurely
                // cleans up pending cancellation tracking before its receipt arrives.
                let interrupted: Bool
                switch turn.state {
                case .complete, .failed:
                    interrupted = false
                case .stopped:
                    interrupted = true
                case .streaming, .waitingForApproval:
                    continue
                }
                let spoken = MarkdownDocument(parsing: turn.answer)
                    .spokenScript(detail: TalkPreferences.codeAndTables, descriptions: .app).text
                settled.append(.init(id: turn.id, userText: lastUserText, spokenReply: spoken, wasInterrupted: interrupted))
            default:
                break
            }
        }
        let liveTurn = conversation.liveTurn
        let liveUserText: String? = liveTurn != nil ? lastUserText : nil
        let promotedQueuedID: UUID? = (liveTurn?.id != nil && conversation.lastPromotedTurnID == liveTurn?.id)
            ? conversation.lastPromotedQueuedID : nil
        return LiveDelegationBridge.ConversationSnapshot(
            liveTurnID: liveTurn?.id,
            liveUserText: liveUserText,
            settledTurns: settled,
            queuedIDs: conversation.queuedTurnIDs,
            promotedFromQueuedID: promotedQueuedID,
            promotedQueuedTurns: conversation.promotedQueuedTurns,
            withdrawnQueuedIDs: conversation.withdrawnQueuedIDs,
            redirectResolutions: conversation.redirectResolutions,
            persistedTurnAliases: conversation.turnRowAliases,
            promotedHeldTurns: conversation.promotedHeldTurns,
            withdrawnHeldTokens: conversation.withdrawnHeldTokens,
            repurposedProvisionalTurns: conversation.repurposedProvisionalTurns,
            unconfirmedCancelledTurnIDs: conversation.unconfirmedCancelledTurnIDs
        )
    }

    /// Tool call from a live voice engine (`ask_hermes`, `steer_hermes`, `cancel_hermes`).
    /// Never routes model tool arguments to approvals (approvals require fresh user speech).
    private func handleLiveToolCall(name: String, callID: String, arguments: JSONValue?) {
        guard !ended, let transport = liveTransport else { return }
        if name == VoiceLiveDelegation.Tool.ask.rawValue {
            let request = Self.extractToolText("request", from: arguments)
            if !request.isEmpty {
                if closing.isEnding {
                    if closing.another(request) { return }
                    endingCalledOff()
                } else if endsByVoice(request, overBot: transport.heardOverBot) {
                    return
                }
            }
            lastVoiceContext = transport.recentSpokenContext
        }
        let actions = DelegationActions(session: self, transport: transport)
        delegationBridge.handleToolCall(name: name, callID: callID, arguments: arguments, actions: actions)
        updatePhase()
    }

    private static func extractToolText(_ key: String, from arguments: JSONValue?) -> String {
        var object = arguments
        if case .string(let raw)? = arguments { object = JSONValue.parse(raw) }
        return object?[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// GPT-Live asked Hermes to act (`session.delegation.created`): routes through
    /// `LiveDelegationBridge` (`ask_hermes` / `steer_hermes` / `cancel_hermes`). Never authorizes
    /// approvals or clarify questions from model delegation prompts.
    private func delegated(_ id: String, prompt: String, context: String) {
        guard !ended, let transport = liveTransport else { return }
        // The request carries the person's whole turn: a goodbye followed by a request goes ahead.
        if closing.isEnding {
            if closing.another(prompt) { return }
            endingCalledOff()
        } else if endsByVoice(prompt, overBot: transport.heardOverBot) {
            return
        }
        // Do not start a new delegated turn while an approval or clarify card is waiting.
        if conversation.pendingApproval != nil || clarifying != nil {
            return
        }
        if TalkEars.isStopPhrase(prompt), prompt.split(separator: " ").count <= 2 {
            if delegationBridge.isConsultActive {
                let actions = DelegationActions(session: self, transport: transport)
                delegationBridge.handleToolCall(name: VoiceLiveDelegation.Tool.cancel.rawValue, callID: id, arguments: nil, actions: actions)
                updatePhase()
            } else {
                TalkCenter.shared.end()
            }
            return
        }
        lastVoiceContext = context
        let actions = DelegationActions(session: self, transport: transport)
        if delegationBridge.isConsultActive {
            delegationBridge.handleToolCall(
                name: VoiceLiveDelegation.Tool.steer.rawValue,
                callID: id,
                arguments: .object(["message": .string(prompt)]),
                actions: actions
            )
        } else {
            delegationBridge.handleToolCall(
                name: VoiceLiveDelegation.Tool.ask.rawValue,
                callID: id,
                arguments: .object(["request": .string(prompt)]),
                actions: actions
            )
            if !delegationBridge.isConsultActive {
                _ = transport.speakVerbatim(String(localized: "Sorry, I could not reach Hermes for that request."), delegationID: id)
            }
        }
        updatePhase()
    }

    /// The delegated turn's tools and reply, back to the live voice through `LiveDelegationBridge`.
    private func followDelegation(_ snapshot: ConversationSnapshot) {
        guard let transport = liveTransport else { return }
        let actions = DelegationActions(session: self, transport: transport)
        if delegationBridge.isConsultActive,
           let turn = snapshot.live,
           delegationBridge.ownedTurnID == turn.id {
            for step in turn.steps.reversed() {
                if case .tool(let tool) = step, tool.status == .running {
                    delegationBridge.narrateTool(tool.name, actions: actions)
                    break
                }
            }
        }
        if delegationBridge.sync(snapshot: actions.snapshot, actions: actions) {
            if let latestID = snapshot.latest?.id { follower.markKnown(latestID) }
        }
    }

    /// Bot names, projects and skills, so the transcriber spells them right.
    private var contextualStrings: [String] {
        SpeechVocabulary.words(workspace: workspace, conversation: conversation)
    }

    private var isReachable: Bool {
        if conversation.isBotChat { return workspace.roster?.isConnected == true }
        if case .failed = workspace.connection { return conversation.usesGateway }
        return true
    }

    // MARK: Turns

    private func deliver(_ words: String, endedAt: TimeInterval) {
        // Noise the transcriber wrote down as "." is nobody's turn.
        guard SpokenAnswers.hasWords(words) else { return }
        // An answer, "stop" or a goodbye never reaches the chat, so the call keeps it, written
        // down before anything the call says back.
        func keep() { noteSpoken(.userFinal(words, itemID: nil)) }
        // Said while the call is ending: another goodbye is dropped, anything else carries on.
        if closing.isEnding {
            if closing.another(words) { return }
            endingCalledOff()
        }
        // Words arrived (said again, or the lost turn tried again): the lost turn is settled.
        if lostWords != nil {
            lostWords = nil
            voice.forgetLostTurn()
        }
        // A closing ends the call, and isn't sent. Never while the Bot speaks: what's heard
        // then may be its own words.
        if endsByVoice(words, overBot: isSpeaking) {
            keep()
            return
        }
        noteShownApproval()
        if let approval = conversation.pendingApproval {
            keep()
            answer(approval, with: words)
            return
        }
        if clarifying != nil {
            keep()
            answerClarify(with: words)
            return
        }
        if conversation.requests.contains(where: { !canAnswerRequestByVoice($0) }) {
            keep()
            // Secrets, sudo and sign-ins are typed, never spoken.
            ask(String(localized: "I need you to type that. It's on the card."))
            return
        }
        if TalkEars.isStopPhrase(words), words.split(separator: " ").count <= 3 {
            // "Stop" is said to the call, not to Hermes: it stopped the voice already, and it
            // stops a turn still working. It isn't sent as a message.
            keep()
            if conversation.isWorking, conversation.pendingApproval == nil { conversation.stop() }
            return
        }
        let voiceTurn = VoiceTurn(context: voiceContext, interrupted: interruptedReply)
        if conversation.sendSpoken(words, voice: voiceTurn) {
            interruptedReply = false
            spokenTurns += 1
            speechEndedAt = endedAt
            voice.cue(.sent)
        } else {
            keep()
            phase = .offline
        }
    }

    /// The recent spoken exchange, for `voice_context`.
    private var voiceContext: String {
        let lines: [(isUser: Bool, text: String)] = conversation.rows.suffix(24).compactMap { item in
            switch item {
            case .user(let entry): (true, entry.text)
            case .assistant(let turn): (false, MarkdownDocument(parsing: turn.answer).spokenScript().text)
            default: nil
            }
        }
        return VoiceTurn.context(lines)
    }

    /// The person talked over the reply: stop reading it, and stop the turn if it's still writing
    /// (`session.interrupt`). The next turn says it was cut off.
    private func bargedIn() {
        // Talking over an ask (an approval, a question, a step note) only stops the ask: the
        // reply still comes, and is read.
        guard replyStarted else {
            updatePhase()
            return
        }
        follower.bargedIn()
        replyStarted = false
        interruptedReply = true
        if conversation.isWorking, conversation.pendingApproval == nil { conversation.stop() }
        updatePhase()
    }

    private func firstAudio(at uptime: TimeInterval) {
        guard let ended = speechEndedAt else { return }
        let latency = uptime - ended
        lastLatency = latency
        speechEndedAt = nil
        TalkCenter.logger.info("first audio \(Int(latency * 1000)) ms after the end of speech (\(self.engineName, privacy: .public))")
    }

    private func interruption(_ began: Bool) {
        // After a real phone call the call carries on with a tone.
        if !began { voice.cue(.start) }
        updatePhase()
    }

    /// “Hang up”, “bye for now”: the call ends after a moment to show why, with the end tone,
    /// and the words aren't sent (`docs/voice.md` §4.7). `EndCallTracker` decides which words
    /// count and what calls the ending off.
    private func endsByVoice(_ words: String, overBot: Bool) -> Bool {
        guard !ended else { return false }
        closing.names = [speakerName]
        guard closing.settled(words, overBot: overBot, enabled: TalkPreferences.endByVoice) else { return false }
        let generation = closing.generation
        TalkCenter.logger.info("the person ended the call by voice")
        notice = String(localized: "Ending the call")
        followWorking()
        // Live voice's transcript of the turn may still be arriving: give it longer to finish.
        let settle = liveTransport == nil ? 600 : 1200
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(settle))
            // Realtime may be saying goodbye back: let it finish, briefly.
            var waited = 0
            while self?.isSpeaking == true, waited < 25 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            guard let self, !self.ended, TalkCenter.shared.session === self else { return }
            let stillWaiting = self.closing.isEnding && self.closing.generation == generation
            guard self.closing.confirm(generation) else {
                // The rest of the turn wasn't a goodbye.
                if stillWaiting { self.endingCalledOff() }
                return
            }
            TalkCenter.shared.end()
        }
        return true
    }

    /// More words called the ending off: the call carries on.
    private func endingCalledOff() {
        TalkCenter.logger.info("the call carries on: more was said after the goodbye")
        if notice == String(localized: "Ending the call") { notice = nil }
        followWorking()
    }

    // MARK: The working sound

    /// The tool step running now, by its call id.
    private var runningStepID: String? {
        guard let turn = conversation.liveTurn else { return nil }
        for step in turn.steps.reversed() {
            if case .tool(let tool) = step, tool.status == .running { return tool.id }
        }
        return nil
    }

    /// On the Mac, GPT-Live runs on WebRTC's own audio, whose echo canceller never hears the
    /// working sound, so GPT-Live would: it stays quiet there (`docs/voice.md` §4.2).
    private var workingSoundStaysOffMic: Bool {
        #if os(macOS)
        liveTransport?.engine != .gptLive
        #else
        true
        #endif
    }

    private var workingMoment: WorkingCue.Moment {
        WorkingCue.Moment(
            isEnabled: TalkPreferences.workingSound && workingSoundStaysOffMic,
            isWorking: phase == .working && !closing.isEnding && !ended,
            isBotSpeaking: isSpeaking,
            isPersonSpeaking: isHearingSpeech || !(liveTransport?.heard.isEmpty ?? true),
            isMuted: isMuted,
            step: runningStepID
        )
    }

    /// Plays the quiet working sound while Hermes works (`docs/voice.md` §4.2), checked on every
    /// change of state and five times a second while it can sound; it stops at once when anyone
    /// speaks, the call is muted, the work ends or the setting is off.
    private func followWorking() {
        let moment = workingMoment
        guard WorkingCue.isActive(moment) else {
            workingCue.reset()
            voice.stopWorking()
            workingLoop?.cancel()
            workingLoop = nil
            return
        }
        if moment.isBotSpeaking || moment.isPersonSpeaking || moment.isMuted { voice.stopWorking() }
        if let sound = workingCue.update(moment, at: ProcessInfo.processInfo.systemUptime) {
            TalkCenter.logger.debug("working sound: \(String(describing: sound), privacy: .public)")
            voice.playWorking(sound)
        }
        guard workingLoop == nil else { return }
        workingLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                self.followWorking()
            }
        }
    }

    // MARK: Following the chat

    private func follow(_ snapshot: ConversationSnapshot) {
        // A turn sent during the call (spoken, or typed into the call): its reply is read.
        follower.countSends(snapshot.look)
        if liveTransport != nil {
            followDelegation(snapshot)
            follower.forgetExpected()
        } else {
            followReply(snapshot)
            followSteps(snapshot)
        }
        followRequests()
        updatePhase()
    }

    private func followReply(_ snapshot: ConversationSnapshot) {
        let step = follower.follow(snapshot.look, detail: TalkPreferences.codeAndTables, descriptions: .app)
        if step.adopted { replyStarted = false }
        #if os(macOS)
        guard prefersSpeaker else { return }
        #endif
        if !step.sentences.isEmpty { replyStarted = true }
        voice.speak(step.sentences)
        if step.finished {
            voice.finishSpeaking()
            replyStarted = false
        }
    }

    /// Steps longer than 4 s get a short spoken note, once ("Running a command.").
    private func followSteps(_ snapshot: ConversationSnapshot) {
        guard let turn = snapshot.live else { return }
        for step in turn.steps {
            guard case .tool(let tool) = step else { continue }
            if tool.status != .running, !notedSteps.contains(tool.id) {
                notedSteps.insert(tool.id)
                stepsRun += 1
            }
            guard tool.status == .running, !notedSteps.contains("note:" + tool.id) else { continue }
            notedSteps.insert("note:" + tool.id)
            let title = ToolDescriptor.describe(tool.name).activeTitle
            let id = tool.id
            stepNote?.cancel()
            stepNote = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self, !Task.isCancelled, !self.voice.isSpeaking else { return }
                let stillRunning = self.conversation.liveTurn?.steps.contains { step in
                    if case .tool(let tool) = step { tool.id == id && tool.status == .running } else { false }
                } ?? false
                if stillRunning { self.say(title + ".") }
            }
        }
    }

    private func say(_ line: String) {
        #if os(macOS)
        guard prefersSpeaker else { return }
        #endif
        // A note between a reply's sentences belongs to it; one before them stands alone.
        voice.speak([SpokenSentence(text: line, block: 0, range: 0..<0, startsReply: !replyStarted)])
        voice.finishSpeaking()
    }

    /// What the call itself asks out loud, in its transcript as on a live voice.
    private func ask(_ line: String) {
        #if os(macOS)
        guard prefersSpeaker else { return }
        #endif
        noteSpoken(.voiceFinal(line, itemID: nil))
        say(line)
    }

    /// Hermes Voice's words that were still being heard as the call ended.
    private func keepUnsent(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SpokenAnswers.hasWords(words),
              transcriptLines.last(where: \.isUser)?.text.trimmingCharacters(in: .whitespacesAndNewlines) != words else { return }
        noteSpoken(.userFinal(words, itemID: nil))
    }

    // MARK: Approvals and questions

    private func answer(_ approval: ApprovalRequest, with words: String) {
        // Answer ONLY the exact request the person saw on screen (`AGENTS.md`).
        guard conversation.pendingApproval?.id == approval.id, shownApproval?.id == approval.id else { return }
        // In live mode, `smart_denied` approvals stay strictly tap-only on their card.
        if engine.isLive, approval.smartDenied {
            approvalHint = String(localized: "Flagged: answer on the card")
            return
        }
        let shownFor = shownApproval.map { Date.now.timeIntervalSince($0.since) } ?? 0
        switch SpokenAnswers.approval(words, for: approval, shownFor: shownFor) {
        case .allow(let choice):
            approvalHint = nil
            approvalsAnswered += 1
            conversation.respond(to: approval, with: choice)
        case .deny:
            approvalHint = nil
            approvalsAnswered += 1
            conversation.respond(to: approval, with: .deny)
        case .needsTap(.always):
            approvalHint = String(localized: "Always Allow needs a tap and Face ID.")
        case .needsTap(.flagged):
            approvalHint = String(localized: "Hermes flagged this command. Tap Run Once Anyway on the card if you trust it, or say “deny”.")
        case .needsTap(.irreversible):
            approvalHint = String(localized: "This can’t be undone, so it needs a tap and Face ID. Or say “deny”.")
        case .needsTap(.cardFill):
            approvalHint = String(localized: "Filling your card needs Fill Card on the card and Face ID. Or say “don’t fill”.")
        case .tooSoon:
            approvalHint = engine.isLive
                ? String(localized: "Take a moment to read it, then say yes or no.")
                : String(localized: "Take a moment to read it, then say “allow once” or “deny”.")
        case .notUnderstood:
            approvalHint = engine.isLive
                ? String(localized: "Didn’t catch that. Say yes or no, or tap the card.")
                : String(localized: "Didn’t catch that. Say “allow once”, “allow in this chat” or “deny”.")
        }
    }

    private func noteShownApproval() {
        guard let id = conversation.pendingApproval?.id else { shownApproval = nil; return }
        if shownApproval?.id != id { shownApproval = (id, .now) }
    }

    static func canAnswerByVoice(
        _ request: HermesRequest,
        isLive: Bool = false,
        supportsVerifiedSpokenAnswers: Bool = true
    ) -> Bool {
        let isVoiceKind: Bool = switch request.kind {
        case .clarify, .choose: true
        default: false
        }
        return LiveSpokenPromptPolicy.canAnswerRequestByVoice(
            isVoiceAnswerableKind: isVoiceKind,
            isLive: isLive,
            supportsVerifiedSpokenAnswers: supportsVerifiedSpokenAnswers
        )
    }

    private func canAnswerRequestByVoice(_ request: HermesRequest) -> Bool {
        Self.canAnswerByVoice(
            request,
            isLive: engine.isLive,
            supportsVerifiedSpokenAnswers: liveSupportsSpokenAnswers
        )
    }

    /// Speaks a short prompt on whichever engine carries the call.
    private func speakPrompt(_ line: String) {
        if let transport = liveTransport {
            _ = transport.speakVerbatim(line, delegationID: delegationBridge.activeDelegationID)
        } else {
            ask(line)
        }
    }

    /// New approvals and requests are said once: the ask, a question with its choices, or "type
    /// that" for secrets (never their content). Approval text is decoded through `VisibleText`.
    private func followRequests() {
        if let approval = conversation.pendingApproval {
            if !announced.contains(approval.id) {
                if engine.isLive {
                    let disallowed = approval.isPaymentFill || SpokenAnswers.isIrreversible(approval)
                    let commandEmpty = approval.command
                        .map { VisibleText.of($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
                    if approval.smartDenied {
                        approvalPromptCoordinator.markPrompted(approvalID: approval.id)
                        announced.insert(approval.id)
                        speakPrompt(String(localized: "Hermes flagged a command. Answer on the card."))
                    } else if approval.transportRequestID == nil || commandEmpty {
                        // Missing wire request id or absent command: never read command details; ask on the card.
                        approvalPromptCoordinator.markPrompted(approvalID: approval.id)
                        announced.insert(approval.id)
                        approvalHint = Self.cardOnlyApprovalHint
                        speakPrompt(String(localized: "Hermes needs your OK on the card."))
                    } else if let transportID = approval.transportRequestID,
                              let presentation = approvalGate.presentation,
                              presentation.requestID == transportID,
                              !approvalPromptCoordinator.isMeasurementPending(token: presentation.presentationToken) {
                        let canSpeak = approvalGate.canSpeakApproval(id: transportID)
                        let decision = approvalPromptCoordinator.evaluate(
                            approvalID: approval.id,
                            transportID: transportID,
                            presentationToken: presentation.presentationToken,
                            isMeasurementPending: false,
                            supportsVerifiedSpokenAnswers: liveSupportsSpokenAnswers,
                            isFlagged: false,
                            isDisallowed: disallowed,
                            canSpeakApproval: canSpeak,
                            target: canSpeak ? spokenApprovalTarget(approval) : ""
                        )
                        applyApprovalPromptDecision(decision, approvalID: approval.id)
                    }
                    // Otherwise wait for `reportApprovalPresentation` to confirm whether the full
                    // command is visible in the foreground without overflow before speaking command text.
                } else {
                    announced.insert(approval.id)
                    noteShownApproval()
                    ask(String(localized: "I need your OK to \(VisibleText.of(approvalSubject))."))
                }
            }
        } else {
            approvalGate.updatePresentation(nil)
        }
        let clarifyMode = LiveSpokenPromptPolicy.clarifyMode(
            isLive: engine.isLive,
            supportsVerifiedSpokenAnswers: liveSupportsSpokenAnswers
        )
        for request in conversation.requests where !announced.contains(request.id) {
            announced.insert(request.id)
            switch request.kind {
            case .clarify(let questions):
                guard let first = questions.first else { continue }
                if clarifyMode == .cardOnly {
                    speakPrompt(String(localized: "\(VisibleText.of(first.question)) Answer on the card."))
                } else {
                    guard clarifying == nil else { continue }
                    clarifying = (request, [:], 0)
                    approvalGate.updateClarify(id: "\(request.id):0")
                    speakPrompt(VisibleText.of(Self.spoken(first)))
                }
            case .choose(let choice):
                if clarifyMode == .cardOnly {
                    speakPrompt(String(localized: "\(VisibleText.of(choice.question)) Answer on the card."))
                } else {
                    guard clarifying == nil else { continue }
                    clarifying = (request, [:], 0)
                    approvalGate.updateClarify(id: "\(request.id):0")
                    let options = Self.listing(choice.options.map { VisibleText.of($0.label) })
                    if engine.isLive {
                        speakPrompt(String(localized: "\(VisibleText.of(choice.question)) Your options: \(options)"))
                    } else {
                        speakPrompt(VisibleText.of(choice.question) + " " + options)
                    }
                }
            default:
                speakPrompt(String(localized: "I need you to type something. It’s on the card."))
            }
        }
        if let current = clarifying, !conversation.requests.contains(where: { $0.id == current.request.id }) {
            clarifying = nil  // answered on the card
            approvalGate.updateClarify(id: nil)
        }
    }

    private func answerClarify(with words: String) {
        guard var current = clarifying else { return }
        switch current.request.kind {
        case .clarify(let questions):
            let question = questions[current.step]
            if let index = SpokenAnswers.choice(words, among: question.choices.map(Self.label)) {
                current.answers[question.id] = question.multiSelect ? .array([.string(question.choices[index])]) : .string(question.choices[index])
            } else {
                current.answers[question.id] = .string(words)
            }
            if current.step + 1 < questions.count {
                current.step += 1
                clarifying = current
                approvalGate.updateClarify(id: "\(current.request.id):\(current.step)")
                speakPrompt(VisibleText.of(Self.spoken(questions[current.step])))
            } else {
                clarifying = nil
                approvalGate.updateClarify(id: nil)
                let given = questions.compactMap { current.answers[$0.id]?.stringValue.map(Self.label) }
                conversation.answer(current.request, with: .object(["answers": .object(current.answers)]),
                                    receipt: String(localized: "Answered · \(given.joined(separator: " · "))"))
            }
        case .choose(let choice):
            guard let index = SpokenAnswers.choice(words, among: choice.options.map(\.label)) else {
                let options = Self.listing(choice.options.map { VisibleText.of($0.label) })
                speakPrompt(String(localized: "Which one? \(options)"))
                return
            }
            clarifying = nil
            approvalGate.updateClarify(id: nil)
            let option = choice.options[index]
            conversation.answer(current.request, with: .object(["picked": choice.multiSelect ? .array([.string(option.id)]) : .string(option.id)]),
                                receipt: String(localized: "Answered · \(option.label)"))
        default:
            clarifying = nil
            approvalGate.updateClarify(id: nil)
        }
        updatePhase()
    }

    /// "Which database? Staging, Production, or A local copy?"
    static func spoken(_ question: HermesRequest.Question) -> String {
        question.choices.isEmpty ? question.question : question.question + " " + listing(question.choices.map(label))
    }

    /// "Staging — Safe to reset" → "Staging": the part of a choice worth saying.
    static func label(_ choice: String) -> String {
        for separator in [" — ", " – ", ": ", "\n"] {
            if let range = choice.range(of: separator) { return String(choice[..<range.lowerBound]) }
        }
        return choice
    }

    static func listing(_ options: [String]) -> String {
        guard options.count > 1 else { return options.first.map { $0 + "?" } ?? "" }
        return options.dropLast().joined(separator: ", ") + String(localized: ", or ") + options[options.count - 1] + "?"
    }

    /// Face ID (or the passcode, or Touch ID on a Mac) before a risky allow. A device without a
    /// passcode has nothing to ask, so the tap is enough.
    static func confirmWithOwner(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return (error as? LAError)?.code == .passcodeNotSet
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    // MARK: Phase

    /// VoiceOver announces each state ("Listening", "Hermes is speaking") once it has held for a
    /// moment: a reply with pauses in it flips between speaking and listening, and would say so
    /// over and over.
    private func announce(_ phase: Phase) {
        announcement?.cancel()
        announcement = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, !self.ended, self.phase == phase else { return }
            let spoken = phase == .speaking ? String(localized: "\(self.speakerName) is speaking") : self.status
            AccessibilityNotification.Announcement(spoken).post()
            TalkCenter.logger.debug("announced \(String(describing: phase), privacy: .public)")
        }
    }

    private func updatePhase() {
        defer { followWorking() }
        // The voice falls silent with no event of its own, and its last words leave the caption then.
        if liveTransport != nil, !ended { publishSpoken() }
        if !engine.isLive { noteShownApproval() }
        approvalGate.setCallActive(!ended && liveTransport?.state == .live)
        var next: Phase
        switch voice.state {
        case .denied: next = .noMicrophone
        case .failed(let message): next = .failed(message)
        case .idle, .starting: next = .connecting
        case .running:
            if liveTransport?.state == .connecting {
                // Nothing hears the person until the live engine is connected (or Hermes Voice takes over).
                next = .connecting
            } else if liveTransport?.state == .reconnecting, let liveEngine = liveTransport?.engine {
                next = .reconnecting(liveEngine)
            } else if voice.isInterrupted {
                next = .onHold
            } else if !isReachable, !conversation.isWorking {
                next = .offline
            } else if conversation.pendingApproval != nil {
                next = .approval
            } else if conversation.requests.contains(where: { !canAnswerRequestByVoice($0) }) {
                next = .needsTyping
            } else if isSpeaking {
                next = .speaking
            } else if clarifying != nil {
                next = .question
            } else if conversation.isWorking || follower.isAwaiting || delegationBridge.isConsultActive {
                next = .working
            } else {
                next = .listening
            }
        }
        if isSwitchingVoice {
            switch next {
            case .noMicrophone, .failed: break
            default: if switchAwaitsStart { next = .connecting }
            }
            if next != .connecting { isSwitchingVoice = false }
        }
        guard next != phase else { return }
        phase = next
        if next == .listening, let beganAt {
            self.beganAt = nil
            readyAfter = ProcessInfo.processInfo.systemUptime - beganAt
            TalkCenter.logger.info("listening \(Int((self.readyAfter ?? 0) * 1000)) ms after the call started (\(self.engineName, privacy: .public))")
            #if DEBUG
            voice.simulatedListeningStarted()
            #endif
        }
        if next != .approval { approvalHint = nil }
        announce(next)
        TalkCenter.shared.sessionChanged(self)
    }
}

/// What the reply follower reacts to.
private struct ConversationSnapshot: Equatable {
    var live: AssistantTurn?
    var latest: AssistantTurn?
    var approval: String?
    var requests: [String]
    var isWorking: Bool
    var sentTurns: Int
    var redirects: Int
    var latestBeforeSent: String?
    var status: String?
    var look: SpokenReplyFollower.Look {
        SpokenReplyFollower.Look(live: live, latest: latest, isWorking: isWorking, sentTurns: sentTurns,
                                 redirects: redirects, latestBeforeSent: latestBeforeSent)
    }
    var queuedIDs: Set<UUID>
    var promotedFromQueuedID: UUID?
    var promotedQueuedTurns: [UUID: String]
    var withdrawnQueuedIDs: Set<UUID>
    var redirectResolutions: [UUID: LiveDelegationBridge.RedirectResolution]
    var promotedHeldTurns: [UUID: String]
    var withdrawnHeldTokens: Set<UUID>
    var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn]
    var unconfirmedCancelledTurnIDs: Set<String>
}

private struct ActivitySnapshot: Equatable {
    var phase: TalkSession.Phase
    var muted: Bool
    var caption: String?
}

private struct EngineSnapshot: Equatable {
    var state: HermesVoiceEngine.State
    var speaking: Bool
    var muted: Bool
    var interrupted: Bool
    var liveState: LiveVoiceTransportState?
}

/// A call that ended, folded into one card in its chat (`callSummary`, `callSummaryEnded`;
/// `docs/voice.md` §4.1a, §4.3).
struct CallRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var session: String?
    var botName: String?
    var title: String
    var startedAt: Date
    var endedAt: Date
    var turns: Int
    var approvals: Int
    var steps: Int
    /// What was done: Hermes's last reply when it summed up, or Apple Intelligence's summary.
    var summary: String?
    var summaryByDevice = false
    /// Live engine name ("GPT-Live", "Grok Voice", …), shown on the summary meta line.
    var engineTitle: String? = nil
    /// Why the service ended the call (`connection_lost`, `closed`, `session_limit`), nil when
    /// the person ended it.
    var endReasonRaw: String? = nil
    /// What each side said and when, kept on the device that made the call (`docs/voice.md`
    /// §4.3d); nil for calls from before lines were kept, and on other devices.
    var lines: [CallLine]? = nil
    /// The first live engine the call ran on, when it differs from where it ended (a fallback or
    /// a switch in Audio & Voice); nil otherwise and for older calls.
    var startedEngineTitle: String? = nil

    /// The call was a conversation, even when none of it was passed on to Hermes.
    var hasWords: Bool { lines?.contains { !$0.text.isEmpty } ?? false }
    var endReason: VoiceLiveCall.EndReason? { endReasonRaw.flatMap(VoiceLiveCall.EndReason.init(rawValue:)) }
    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
}

/// The call's voice settings for Audio & Voice (`docs/voice.md` §4.3c): the gateway's voice setup,
/// the Bot's profile, the backend its voice is read from, and the live engine the call runs on.
struct CallVoiceSettings {
    let setup: VoiceSetup
    let profile: String?
    let backend: BackendClient?
    let runningEngine: VoiceLiveEngine?
}

/// What the Talk views read (`TalkScreen`, `TalkPanel`, `CallPill`): a call, or a staged one in the
/// design gallery.
@MainActor
protocol TalkDisplay: AnyObject, Observable {
    var phase: TalkSession.Phase { get }
    var speakerName: String { get }
    var figureAppearance: BotAppearance { get }
    var engineName: String { get }
    var isLiveMode: Bool { get }
    /// Where Audio & Voice reads and saves the call's voice; `nil` where there's no gateway.
    var voiceSettings: CallVoiceSettings? { get }
    var startedAt: Date? { get }
    var status: String { get }
    var caption: (settled: String, lighter: String)? { get }
    var hint: String? { get }
    var notice: String? { get }
    /// Dismissible live-voice notice (`liveNotice`, `liveNoticeMovedOn`, `liveNoticeKeyRejected`, …).
    var liveNotice: LiveNotice? { get }
    /// Spoken-answer badge under an approval question in a live call (`liveAnswerHint`, `liveAnswerHintFlagged`).
    var liveApprovalHint: LiveApprovalHint? { get }
    /// What stopped the call, with its fix, on a card in place of the caption.
    var problem: Problem? { get }
    /// The room is as loud as the person: offer Voice Isolation.
    var isLoudRoom: Bool { get }
    /// Why the call can't use the gateway's voice, with how to set it up (`docs/voice.md` §6.1).
    var setupNote: SetupStatus? { get }
    var showsCaptions: Bool { get set }
    var isMuted: Bool { get }
    var inputLevel: Float { get }
    var outputLevel: Float { get }
    var runningStep: (title: String, since: Date)? { get }
    var card: String? { get }
    var pendingApproval: ApprovalRequest? { get }
    var pendingRequest: HermesRequest? { get }
    var chat: ConversationModel? { get }
    var route: AudioRoute { get }
    var heard: String { get }
    var transcriptLines: [CallLine] { get }
    /// The line being said now, for the captions (`docs/voice.md` §4.3a).
    var liveCaption: CaptionLine? { get }
    func toggleMute()
    func interrupt()
    func retry()
    /// Reconnects on the engine and voice just saved (`docs/voice.md` §4.3c).
    func reconnectVoice()
    func respond(_ choice: ApprovalChoice, to approval: ApprovalRequest)
    func dismissLiveNotice()
    func performLiveNoticeAction()
    func notePrivacyDisclosureShown()
    func reportApprovalPresentation(
        id: String,
        presentationToken: UUID,
        visibleCommand: String,
        commandOverflows: Bool,
        isForegroundVisible: Bool,
        isCovered: Bool,
        isClippedByAncestor: Bool,
        isMeasurementPending: Bool
    )
    func clearApprovalPresentation(id: String, presentationToken: UUID)
}

/// Memory-only pre-warm token grant store for socket live voice engines (`docs/voice.md` §4.1a).
///
/// Wraps `VoiceLiveGrantCache` (TTL 90 s Gemini, 240 s Grok/ElevenLabs) and automatically clears
/// a workspace's grants the moment its live config, mode, voice, auth, backend URL, or Bot Mode
/// connection changes, or when the device-level Hermes Voice override toggles.
@MainActor
final class LiveVoiceGrantStore {
    static let shared = LiveVoiceGrantStore()

    private struct InFlight {
        var id = UUID()
        var fingerprint: VoiceLiveGrantCache.Fingerprint
        var task: Task<VoiceLiveSocketAnswer?, Never>
    }

    private struct WatchSnapshot: Equatable {
        var connected: Bool
        var backendURL: String?
        var configs: [String: LiveVoiceConfig]
        var mainLive: VoiceLiveStatus?
        var botLives: [String: VoiceLiveStatus?]
    }

    private var cache = VoiceLiveGrantCache()
    private var inFlight: [VoiceLiveGrantCache.Key: InFlight] = [:]
    private var watchers: [UUID: Task<Void, Never>] = [:]
    private var credentialRevisions: [UUID: UInt64] = [:]
    private var defaultsObserver: (any NSObjectProtocol)?
    private var lastUseHermesVoice = TalkPreferences.useHermesVoiceOnThisDevice

    private init() {
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let current = TalkPreferences.useHermesVoiceOnThisDevice
                if current != self.lastUseHermesVoice {
                    self.lastUseHermesVoice = current
                    self.clearAll()
                }
            }
        }
    }

    private func credentialRevision(for workspaceID: UUID) -> UInt64 {
        credentialRevisions[workspaceID] ?? 0
    }

    /// Bumps the credential revision and clears all pending and cached grants for `workspaceID`
    /// (called directly on key rotation, OAuth sign-in, voice config edits, or disconnect even
    /// when the observed status/config snapshots stay equal).
    func noteCredentialOrConfigChanged(workspaceID: UUID) {
        credentialRevisions[workspaceID, default: 0] &+= 1
        invalidate(workspaceID: workspaceID)
    }

    func prewarm(
        workspace: BotWorkspace,
        profile: String?,
        backend: BackendClient,
        engine: VoiceLiveEngine,
        status: VoiceLiveStatus,
        config: LiveVoiceConfig,
        history: [JSONValue],
        allowLocalHosts: Bool
    ) {
        guard engine.usesSocket, workspace.roster?.isConnected == true else { return }
        let key = VoiceLiveGrantCache.Key(workspaceID: workspace.id, profile: profile, engine: engine)
        let revision = credentialRevision(for: workspace.id)
        let fingerprint = Self.fingerprint(
            backend: backend,
            engine: engine,
            status: status,
            config: config,
            credentialRevision: revision,
            history: history
        )
        if cache.hasValidGrant(for: key, fingerprint: fingerprint) { return }
        if let existing = inFlight[key], existing.fingerprint == fingerprint { return }
        inFlight[key]?.task.cancel()
        watch(workspace: workspace)

        let request = VoiceLiveRequest(
            engine: engine,
            history: history,
            model: engine == .geminiLive ? (status.engines[.geminiLive]?.model ?? config.geminiModel) : nil,
            voice: engine == .geminiLive ? (status.engines[.geminiLive]?.voice ?? config.geminiVoice) : nil
        )
        let workspaceID = workspace.id
        let runID = UUID()
        let task = Task<VoiceLiveSocketAnswer?, Never> { [weak self, weak workspace] in
            let fetched = await Result.awaiting {
                try await backend.voiceLiveSession(request, profile: profile, allowLocalHosts: allowLocalHosts)
            }
            guard !Task.isCancelled,
                  let self,
                  let workspace,
                  workspace.roster?.isConnected == true,
                  self.credentialRevision(for: workspaceID) == revision,
                  case .success(.socket(let answer)) = fetched,
                  // Only store if this exact in-flight run wasn't invalidated or replaced while awaiting.
                  self.inFlight[key]?.id == runID else { return nil }
            self.cache.store(answer, for: key, fingerprint: fingerprint)
            return answer
        }
        inFlight[key] = InFlight(id: runID, fingerprint: fingerprint, task: task)
        Task { [weak self] in
            _ = await task.value
            guard let self else { return }
            if self.inFlight[key]?.id == runID {
                self.inFlight.removeValue(forKey: key)
                self.pruneWatcherIfIdle(for: workspaceID)
            }
        }
    }

    /// Consumes a pre-warmed grant if one is cached (or finishes warming right now) and still
    /// matches every config/mode/voice/auth/source/revision/history field.
    func take(
        workspace: BotWorkspace,
        profile: String?,
        backend: BackendClient,
        engine: VoiceLiveEngine,
        status: VoiceLiveStatus,
        config: LiveVoiceConfig,
        history: [JSONValue]
    ) async -> VoiceLiveSocketAnswer? {
        guard engine.usesSocket, workspace.roster?.isConnected == true else { return nil }
        let workspaceID = workspace.id
        let key = VoiceLiveGrantCache.Key(workspaceID: workspaceID, profile: profile, engine: engine)
        let revisionBefore = credentialRevision(for: workspaceID)
        let fingerprint = Self.fingerprint(
            backend: backend,
            engine: engine,
            status: status,
            config: config,
            credentialRevision: revisionBefore,
            history: history
        )
        if let cached = cache.take(for: key, fingerprint: fingerprint) {
            pruneWatcherIfIdle(for: workspaceID)
            return cached
        }
        if let pending = inFlight[key], pending.fingerprint == fingerprint {
            _ = await pending.task.value
            guard workspace.roster?.isConnected == true,
                  credentialRevision(for: workspaceID) == revisionBefore else {
                pruneWatcherIfIdle(for: workspaceID)
                return nil
            }
            let currentFingerprint = Self.fingerprint(
                backend: backend,
                engine: engine,
                status: status,
                config: config,
                credentialRevision: credentialRevision(for: workspaceID),
                history: history
            )
            let cached = cache.take(for: key, fingerprint: currentFingerprint)
            pruneWatcherIfIdle(for: workspaceID)
            return cached
        }
        return nil
    }

    func invalidate(workspaceID: UUID, profile: String? = nil, engine: VoiceLiveEngine? = nil) {
        if profile == nil && engine == nil {
            credentialRevisions[workspaceID, default: 0] &+= 1
        }
        let normalizedProfile = profile ?? ""
        for (key, pending) in inFlight {
            guard key.workspaceID == workspaceID else { continue }
            if profile != nil, key.profile != normalizedProfile { continue }
            if let engine, key.engine != engine { continue }
            pending.task.cancel()
            inFlight.removeValue(forKey: key)
        }
        cache.clear(workspaceID: workspaceID, profile: profile.map { $0 }, engine: engine)
        pruneWatcherIfIdle(for: workspaceID)
    }

    func clearAll() {
        for workspaceID in Set(credentialRevisions.keys).union(watchers.keys).union(inFlight.keys.map(\.workspaceID)) {
            credentialRevisions[workspaceID, default: 0] &+= 1
        }
        for pending in inFlight.values { pending.task.cancel() }
        inFlight.removeAll()
        cache.clearAll()
        for watcher in watchers.values { watcher.cancel() }
        watchers.removeAll()
    }

    private func watch(workspace: BotWorkspace) {
        let workspaceID = workspace.id
        guard watchers[workspaceID] == nil else { return }
        let setup = VoiceSetup.of(workspace)
        watchers[workspaceID] = Task { [weak self, weak workspace, weak setup] in
            var previous: WatchSnapshot?
            let stream = Observations { [weak workspace, weak setup] () -> WatchSnapshot? in
                guard let workspace, let setup else { return nil }
                return WatchSnapshot(
                    connected: workspace.roster?.isConnected == true,
                    backendURL: workspace.bot.backend?.url.absoluteString,
                    configs: setup.liveConfigs,
                    mainLive: setup.facts?.live,
                    botLives: setup.botFacts.mapValues(\.live)
                )
            }
            for await snapshot in stream {
                guard let self, !Task.isCancelled else { return }
                guard let snapshot else {
                    self.noteCredentialOrConfigChanged(workspaceID: workspaceID)
                    return
                }
                if let previous, previous != snapshot {
                    self.noteCredentialOrConfigChanged(workspaceID: workspaceID)
                    return
                }
                if !snapshot.connected {
                    self.noteCredentialOrConfigChanged(workspaceID: workspaceID)
                    return
                }
                previous = snapshot
            }
        }
    }

    private func pruneWatcherIfIdle(for workspaceID: UUID) {
        let hasPending = inFlight.keys.contains { $0.workspaceID == workspaceID }
        if !hasPending && cache.count == 0 {
            watchers.removeValue(forKey: workspaceID)?.cancel()
        }
    }

    private static func fingerprint(
        backend: BackendClient,
        engine: VoiceLiveEngine,
        status: VoiceLiveStatus,
        config: LiveVoiceConfig,
        credentialRevision: UInt64,
        history: [JSONValue]
    ) -> VoiceLiveGrantCache.Fingerprint {
        let row = status.engines[engine]
        return VoiceLiveGrantCache.Fingerprint(
            backendURL: backend.baseURL.absoluteString,
            mode: status.selected ?? config.voiceChatMode,
            auth: row?.auth ?? config.auth(for: engine),
            source: row?.source,
            runsOnNous: row?.runsOnNous == true,
            model: row?.model ?? config.model(for: engine),
            voice: row?.voice ?? config.voice(for: engine),
            turnDetection: engine == .geminiLive ? config.geminiTurnDetection : nil,
            googleSearch: engine == .geminiLive ? config.geminiGoogleSearch : false,
            credentialRevision: credentialRevision,
            history: history
        )
    }
}
