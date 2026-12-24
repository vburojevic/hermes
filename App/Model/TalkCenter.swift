import Foundation
import FoundationModels
import HermesKit
import HermesPush
import HermesMarkdown
import Observation
import os
#if os(iOS)
import UIKit
#endif

/// The one call at a time (`docs/voice.md` §4): started from the composer's waveform, ⌥⌘V,
/// Shortcuts, Control Center or the Action button; shown full screen, minimised to a pill, as
/// an iPad panel or a Mac window; kept when the chat changes or the app goes to the background.
@MainActor
@Observable
final class TalkCenter {
    static let shared = TalkCenter()

    private(set) var session: TalkSession?
    /// Shown (full screen, the iPad panel, the Mac window), or minimised to the call pill.
    var isExpanded = true
    /// True when Talk is shown in a side panel / floating window (`TalkPanel`, iPad landscape and
    /// Mac) rather than a full-screen cover (`TalkScreen`), so approval visibility tracks the
    /// composer-docked card in `ChatScreen`.
    var usesPanelPresentation: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }()
    /// Global-space bounds of the floating iPad `TalkPanel` overlay while expanded (`nil` when
    /// hidden, collapsed, full-screen, or in its own Mac window). `ChatScreen` checks whether the
    /// docked approval command box intersects these bounds so spoken Allow fails closed if covered.
    var panelFrameInGlobal: CGRect? = nil
    /// Calls that ended, by chat: each folds its turns into a `callSummary` card. Their lines are
    /// read when a chat asks for them (`records(for:)`).
    private var kept: CallRecordStore<CallRecord>

    /// Type: the call's composer takes the cursor (`ChatScreen` follows this).
    var typeRequests = 0
    /// "Audio & Voice…" in the Mac's menu bar item asked for the call's Audio & Voice: the call's
    /// Audio control opens it once its window is back, then clears this (`docs/voice.md` §4.3c).
    var wantsAudioSheet = false
    /// The pill, Show Call, the waveform on the call's chat or ⌥⌘V asked for the call: the Mac
    /// brings its window to the front, even from the Dock or behind other windows (§4.5).
    private(set) var showRequests = 0

    /// A call asked for from outside the app (a Shortcut, the control, Hey Hermes) that can't start
    /// yet (`docs/voice.md` §4.4): it shows as waiting, ends by itself after a minute, and says why
    /// when it can't start. Kept in memory only, so it never outlives the app.
    private(set) var pending = PendingCallSlot()
    /// A Talk tap on the Bot widget, taken by the window that can switch to its gateway.
    var widgetRequest: BotWidget.Target?
    /// The gateway a widget call is pinned to, so it never starts on another gateway's Bot of the
    /// same name. Cleared once the call starts or is cancelled.
    var widgetGateway: UUID?
    /// A fix the pending call's screen asked for; the window's root view opens its sheet.
    var setupRequest: SetupRequest?
    /// What the app knows about where a call to this callee would go; `TalkEntry` sets it and
    /// calls `factsChanged()` when the answer changes.
    @ObservationIgnored var readFacts: ((PendingCall.Callee) -> PendingCall.Facts)?
    /// Opens the callee's chat and calls it; `TalkEntry` sets it.
    @ObservationIgnored var startCall: ((PendingCall.Callee) -> Void)?
    /// Asks Bot Mode to connect now, quietly; `TalkEntry` sets it.
    @ObservationIgnored var connectBotMode: (() -> Void)?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var retries: Task<Void, Never>?
    @ObservationIgnored private var retriesFor: UUID?

    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "talk")
    /// The Mac's call window.
    static let windowID = "talk"

    struct VoiceSettingsTarget: Equatable {
        let workspaceID: UUID
        /// Resolved effective profile name (`nil` -> primary profile), pinned at call time.
        let profile: String?
        /// Backend URL/identity pinned at call time so `BotWorkspace.update` cannot retarget Save.
        let backendIdentity: String
        let engine: VoiceLiveEngine?
        let replaceKey: String?

        var destination: VoiceKeyDestination {
            VoiceKeyDestination(workspaceID: workspaceID, profile: profile, backendIdentity: backendIdentity)
        }
    }

    enum SetupRequest: Equatable {
        case addGateway
        case setUpBotMode
        case voiceSettings(VoiceSettingsTarget)
    }

    /// Pinned workspace/profile/engine/key target opened from a live-call notice action.
    var pendingVoiceTarget: VoiceSettingsTarget?
    /// Calls from chats that had no `sessionID` yet when they ended. They become that chat's when
    /// its first message creates it.
    private struct UnfiledCall {
        weak var conversation: ConversationModel?
        let record: UUID
    }
    private var unfiledCalls: [UnfiledCall] = []
    /// The chat was deleted while its call still runs: the call leaves nothing when it ends.
    @ObservationIgnored private var callChatIsDeleted = false

    private init() {
        kept = CallRecordStore(key: "talk.calls", defaults: .standard, files: CallLinesStore(
            folder: HermesStorage.supportRoot.appending(path: "CallTranscripts", directoryHint: .isDirectory)))
        // No call has started in this process yet: any call's Live Activity is a leftover.
        TalkActivity.shared.endLeftovers()
    }

    var isActive: Bool { session != nil }

    var pendingCall: PendingCall? { pending.call }

    /// A call from outside the app is waiting for Bot Mode (Hey Hermes stays paused meanwhile).
    var isWaitingToStart: Bool { pending.call?.state == .waitingForBotMode }

    // MARK: A call from outside the app

    /// Calls `botName` (`nil` is Hermes) as soon as it can, within `PendingCall.timeLimit`.
    func request(botName: String?) {
        widgetGateway = nil
        requestPinned(botName: botName)
    }

    func requestWidget(_ target: BotWidget.Target) {
        widgetGateway = target.gatewayID
        requestPinned(botName: target.profile)
    }

    private func requestPinned(botName: String?) {
        isExpanded = true
        let callee = PendingCall.Callee(botName: botName)
        let ready = pending.request(callee, now: .now, facts: facts(for: callee))
        Self.logger.info("call requested from outside the chat")
        settle(ready)
    }

    /// Try Again after a time-out: the same call, another minute.
    func retryPending() {
        guard let call = pending.call else { return }
        settle(pending.retry(now: .now, facts: facts(for: call.callee)))
    }

    func cancelPending() {
        guard pending.call != nil else { return }
        pending.cancel()
        widgetGateway = nil
        stopWaiting()
        isExpanded = true
        Self.logger.info("waiting call cancelled")
    }

    /// Cancels the waiting call and opens the fix its screen offered.
    func fixPending(_ request: SetupRequest) {
        cancelPending()
        setupRequest = request
    }

    /// The gateway, Bot Mode or the Bots changed: a waiting call may start or settle.
    func factsChanged() {
        evaluatePending()
    }

    private func facts(for callee: PendingCall.Callee) -> PendingCall.Facts {
        readFacts?(callee) ?? .unknown
    }

    private func evaluatePending() {
        guard let call = pending.call, !isBehindOtherApps else { return }
        settle(pending.update(facts(for: call.callee), now: .now))
    }

    /// On iPhone and iPad a call that started behind another app would open the microphone out
    /// of sight: the wait stands still there and is judged again when the app is back.
    private var isBehindOtherApps: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }

    /// Starts the call that's ready, or keeps a timer for the waiting one's limit.
    private func settle(_ callee: PendingCall.Callee?) {
        if let callee {
            stopWaiting()
            startCall?(callee)
            widgetGateway = nil
            return
        }
        guard let call = pending.call else { return }
        switch call.state {
        case .waitingForBotMode:
            scheduleDeadline(for: call)
            keepConnecting(for: call)
        case .timedOut:
            Self.logger.info("waiting call timed out")
            stopWaiting()
        case .cantStart, .ready:
            stopWaiting()
        }
    }

    private func isWaiting(for id: UUID) -> Bool {
        pending.call?.id == id && isWaitingToStart
    }

    private func stopWaiting() {
        deadline?.cancel()
        deadline = nil
        retries?.cancel()
        retries = nil
        retriesFor = nil
    }

    /// Someone is holding on for this call: Bot Mode tries now and every few seconds, where its
    /// backoff (up to a minute behind other apps on the Mac) would outlast the wait.
    private func keepConnecting(for call: PendingCall) {
        guard retriesFor != call.id else { return }
        retries?.cancel()
        retriesFor = call.id
        let id = call.id
        retries = Task { [weak self] in
            while !Task.isCancelled, self?.isWaiting(for: id) == true {
                // Behind other apps nothing reconnects, as with Bot Mode's own retries.
                if self?.isBehindOtherApps == false { self?.connectBotMode?() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func scheduleDeadline(for call: PendingCall) {
        deadline?.cancel()
        let id = call.id
        let wait = max(0, call.deadline.timeIntervalSinceNow)
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            // A newer request, a cancel or a start replaced this one: its timer has nothing to do.
            guard !Task.isCancelled, let self, self.pending.call?.id == id else { return }
            self.evaluatePending()
        }
    }

    /// Opens the call, or the one waiting to start, wherever it was minimised.
    func show() {
        guard session != nil || pending.call != nil else { return }
        isExpanded = true
        showRequests += 1
    }

    /// Calls the chat, or brings the call back if it's already this chat's.
    func start(conversation: ConversationModel, workspace: BotWorkspace) {
        if let session, session.conversation === conversation {
            show()
            return
        }
        end()
        // A call started here replaces one still waiting to start.
        if pending.call != nil {
            pending.cancel()
            stopWaiting()
        }
        let session = TalkSession(conversation: conversation, workspace: workspace)
        self.session = session
        callChatIsDeleted = false
        isExpanded = true
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        session.begin()
        TalkActivity.shared.start(for: session)
        // In front, even when an earlier call's window was behind other windows.
        showRequests += 1
        Self.logger.info("call started")
    }

    func end() {
        end(reason: nil)
    }

    /// Ends the call. Its card lands in the chat when anything was said, passed on to Hermes or
    /// not. With a `reason` (the service dropped it or hit its limit) it always does, with the
    /// reason and Call Again.
    func end(reason: VoiceLiveCall.EndReason?) {
        guard let session else { return }
        self.session = nil
        isExpanded = true
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
        TalkActivity.shared.end()
        guard let record = session.end(reason: reason) else { return }
        Self.logger.info("call ended after \(Int(record.duration)) s, \(record.turns) turns")
        guard !callChatIsDeleted, record.turns > 0 || record.endReason != nil || record.hasWords else { return }
        if record.session == nil {
            unfiledCalls.removeAll { $0.conversation == nil }
            unfiledCalls.append(UnfiledCall(conversation: session.conversation, record: record.id))
        }
        kept.save(record)
        if record.turns > 0 || record.hasWords {
            Task { await summarise(record, conversation: session.conversation) }
        }
    }

    /// The last call from a chat that has no messages, until another one starts there.
    func emptyChatRecord(for conversation: ConversationModel) -> CallRecord? {
        guard session?.conversation !== conversation else { return nil }
        if let chat = conversation.sessionID, let filed = kept.calls.last(where: { $0.session == chat }) {
            return kept.withLines(filed)
        }
        guard let id = unfiledCalls.last(where: { $0.conversation === conversation })?.record else { return nil }
        return kept.calls.first { $0.id == id }.map(kept.withLines)
    }

    /// The chat exists now: the calls made before its first message are kept with it.
    func fileCalls(of conversation: ConversationModel, in chat: String) {
        kept.file(calls: unfiled(in: conversation), under: conversation.waitingChat?.key, in: chat)
        unfiledCalls.removeAll { $0.conversation === conversation }
    }

    /// The chat's first message waits for the gateway: its calls are known by the chat's key on the
    /// device, so they still belong to it after a relaunch.
    func keepCalls(of conversation: ConversationModel, under key: String) {
        kept.keep(calls: unfiled(in: conversation), under: key)
    }

    private func unfiled(in conversation: ConversationModel) -> Set<UUID> {
        Set(unfiledCalls.filter { $0.conversation === conversation }.map(\.record))
    }

    // MARK: A deleted chat

    /// The chat was deleted: its calls go with it, and so does what was said in them. `ids` are the
    /// ids and keys it was known by; compression changes a chat's session id.
    func removeRecords(forSessionIDs ids: Set<String>) {
        if let chat = session?.conversation, [chat.sessionID, chat.stableKey].contains(where: { $0.map(ids.contains) ?? false }) {
            callChatIsDeleted = true
        }
        kept.remove(chats: ids)
        let left = Set(kept.calls.map(\.id))
        unfiledCalls.removeAll { !left.contains($0.record) }
    }

    func removeRecords(for sessionID: String) {
        removeRecords(forSessionIDs: [sessionID])
    }

    /// The same for a chat deleted before Hermes made it, which has no id to go by.
    func removeUnfiledCalls(for conversation: ConversationModel) {
        if session?.conversation === conversation { callChatIsDeleted = true }
        kept.remove(calls: unfiled(in: conversation))
        unfiledCalls.removeAll { $0.conversation === conversation }
    }

    func toggleMute() {
        session?.toggleMute()
    }

    /// The session's state changed: the Live Activity follows.
    func sessionChanged(_ session: TalkSession) {
        guard session === self.session else { return }
        TalkActivity.shared.update(for: session)
    }

    func records(for chat: String?) -> [CallRecord] {
        guard let chat else { return [] }
        return kept.calls.filter { $0.session == chat }.map(kept.withLines)
    }

    // MARK: Summary

    /// What the call did: Hermes's last reply when it summed up (short), otherwise the device's
    /// own summary from the transcript with the Foundation Models framework, labelled as such
    /// (`docs/voice.md` §4.3). No audio is kept, only the text.
    private func summarise(_ record: CallRecord, conversation: ConversationModel) async {
        // A routine's reply during the call isn't what the call did.
        let outsiders = CallTranscript.outsiders(in: conversation.rows)
        let replies = conversation.rows.compactMap { item -> (isUser: Bool, text: String)? in
            guard !outsiders.contains(item.id) else { return nil }
            switch item {
            case .user(let entry):
                guard let at = entry.timestamp, at >= record.startedAt.addingTimeInterval(-2) else { return nil }
                return (true, entry.text)
            case .assistant(let turn):
                guard let at = turn.startedAt, at >= record.startedAt.addingTimeInterval(-2) else { return nil }
                return (false, MarkdownDocument(parsing: turn.answer).spokenScript(detail: .skip).text)
            default:
                return nil
            }
        }
        // What was only spoken counts too, and a call that was all talk has nothing else.
        let spoken = (record.lines ?? []).filter { !$0.text.isEmpty }.map { (isUser: $0.isUser, text: $0.text) }
        let lines = spoken.isEmpty ? replies : spoken
        guard lines.contains(where: \.isUser), lines.contains(where: { !$0.isUser }) else { return }
        var summary: (text: String, isByDevice: Bool)?
        if let last = replies.last(where: { !$0.isUser })?.text, Self.isSummary(last) {
            summary = (last, false)
        } else if case .available = SystemLanguageModel.default.availability {
            let transcript = VoiceTurn.context(lines)
            // The model's context is 4K tokens: the last 3,000 or so (about 12,000 characters).
            let session = LanguageModelSession(instructions: """
                Summarise a spoken conversation between a person and their assistant in two or three \
                plain sentences: what was asked and what was done. No preamble, no lists.
                """)
            if let response = try? await session.respond(to: String(transcript.suffix(12_000))) {
                summary = (response.content.trimmingCharacters(in: .whitespacesAndNewlines), true)
            }
        }
        // The call may have been filed with its chat meanwhile, or deleted with it.
        guard let summary, var updated = kept.calls.first(where: { $0.id == record.id }) else { return }
        updated.summary = summary.text
        updated.summaryByDevice = summary.isByDevice
        kept.save(updated)
    }

    /// A short last reply sums the call up well enough.
    static func isSummary(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 360
    }
}
