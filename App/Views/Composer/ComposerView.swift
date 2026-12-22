import AVFoundation
import HermesKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The composer (`blocks/composer.elyx`, `docs/composer.md`): one floating Liquid Glass panel.
/// Top to bottom, each row only when it has content: the queue, images, the text, then + · Think
/// (the send mode while a turn runs and there's something to send) · Dictate and one tinted
/// button (Talk when empty, Send with content, Stop while a turn runs).
struct ComposerView: View {
    @Bindable var conversation: ConversationModel
    let workspace: BotWorkspace
    var focused: Binding<Bool>
    /// Starts Talk (`docs/voice.md` §4); `nil` where it isn't available.
    var onVoiceMode: (() -> Void)?
    /// Shared binding with `ChatScreen` so tapping or scrolling the transcript dismisses the
    /// scoped Model & Effort popover (`docs/polish-wave1.md` §1A).
    var showsModelPopover: Binding<Bool>? = nil
    /// Reports the composer panel's own height (excluding popovers/menus above it) so centering on
    /// wide empty chats keeps the bottom anchor pinned when the popover opens or resizes.
    var onPanelHeightChange: ((CGFloat) -> Void)? = nil
    #if DEBUG
    /// `-HERMES_ATTACH` attaches once per launch: removing a launch argument from UserDefaults
    /// doesn't clear it, so a later draft's composer would attach the files again.
    private static var attachedFromLaunch = false
    #endif

    @AppStorage(PreferenceKey.sendWithReturn) private var sendWithReturn = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.bottomBarLevel) private var barLevel
    @Environment(WindowRouter.self) private var router: WindowRouter?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showsPhotoPicker = false
    @State private var showsFileImporter = false
    @State private var showsCamera = false
    /// Camera access was turned off: the system camera would open black.
    @State private var showsCameraDenied = false
    /// Screen Time or a profile blocks the camera, so Settings can't turn it on.
    @State private var cameraRestricted = false
    @State private var dictation = DictationController()
    @State private var showsMicrophoneDenied = false
    /// Voice messages (`docs/voice.md` §2): the recorder, and the finger holding the microphone.
    @State private var recorder = VoiceRecorder()
    @State private var hold = HoldGesture()
    @State private var panelWidth: CGFloat = 360
    /// A press too short to be a message: "Hold to record" shows in the field for a moment.
    @State private var showsHoldHint = false
    @State private var recordingFailure: Problem?
    /// A finished recording that couldn't be kept: Try Again keeps and sends it.
    @State private var unkeptRecording: VoiceRecorder.Recording?
    @State private var sentVoiceMessages = 0
    @State private var slashSelection: SlashChoice.ID?
    /// Escape turned the query starting here back into plain text.
    @State private var dismissedQueryStart: Int?
    private enum AttachedMenuMode: Equatable {
        case skills
        case commands
    }

    @State private var showsAllSkills = false
    /// Opened from `+ → Skills…` / `+ → Commands…` without overwriting the draft, references, or IME text.
    @State private var attachedMenuMode: AttachedMenuMode?
    /// The panel's top, for the room the menu above it has (`ComposerMenuRoom`).
    @State private var composerTop = ComposerTop()
    @State private var pathItems: [PathCompletion] = []
    @State private var field = PillTextController()
    @State private var peek: PillPeek?
    @State private var skillPeek: String?
    /// Wave 1A: scoped Model & Effort popover/sheet state and local default/override tracking.
    @State private var localShowsModelPopover = false
    @State private var showsAllModelsPicker = false
    @State private var addingKeyForProvider: ModelProvider?
    @State private var hasExplicitEffortOverride = false
    @State private var showsReduceMotionAnchorOutline = false
    @State private var botDefaultsRevision = 0
    @State private var modelAnchorPicks = 0
    /// Wave 1B: caret-to-chip arrival cue, newly landed chip highlight, AX5 banner, and edge notices.
    @State private var arrivedSkillName: String?
    @State private var skillArrivalBadge: SkillArrivalBadgeState?
    @State private var skillArrivalLifted = false
    @State private var ax5SkillBanner: String?
    @State private var skillNotice: SkillTrayNotice?
    @State private var skillArrivalTask: Task<Void, Never>?
    @State private var skillNoticeTask: Task<Void, Never>?
    #if DEBUG
    /// Bumped by the `-HERMES_IME` drive to redraw the composer while a word is composed.
    @State private var imeRedraws = 0
    #endif

    private var roster: BotRoster? {
        conversation.isBotChat ? workspace.roster : nil
    }

    private var isOffline: Bool {
        if let roster { return !roster.isConnected }
        if case .failed = workspace.connection { return true }
        return false
    }

    /// The Mac answers but is too loaded to take the Bots yet (`BotRoster.isBusy`): not offline,
    /// as the sidebar says too. A sign-in that's needed is the reason instead, busy or not.
    private var isWaitingOnBusyMac: Bool {
        Problem.waitsOnBusyMac(
            isOffline: isOffline, isBusy: roster?.isBusy == true || workspace.isBusy,
            botModeNeedsSignIn: botModeNeedsSignIn, accessNeedsSignIn: workspace.accessRefusal?.isSignIn == true)
    }

    private var botModeNeedsSignIn: Bool {
        if case .signInRequired = roster?.state { return true }
        return false
    }

    private var placeholder: String {
        if showsHoldHint { return String(localized: "Hold to record") }
        // Talk minimised in this chat: what's typed is a turn of the call (`talkMinimised`).
        if let call = TalkCenter.shared.session, call.conversation === conversation, !TalkCenter.shared.isExpanded {
            return String(localized: "Type into the call")
        }
        if isWaitingOnBusyMac { return String(localized: "\(workspace.bot.name) is busy") }
        if let target = conversation.helperSteerTarget { return String(localized: "Note for helper \(target.number)") }
        // Sending answers the question on show (`docs/quick-actions.md` §1).
        switch conversation.composerRoute {
        case .answer: return String(localized: "Answer \(conversation.askerName)")
        // A card of several questions: the step on show (`composerAnswerStep`).
        case .answerStep(let number, let count, _): return String(localized: "Answer question \(number) of \(count)")
        default: break
        }
        if let roster, let name = conversation.botName {
            let title = roster.bot(named: name)?.title ?? name
            return String(localized: "Message \(title)")
        }
        if conversation.isEmpty, conversation.sessionID == nil, !conversation.isBotChat,
           let id = (conversation.placement ?? workspace.projects.defaultPlacement).projectID,
           let name = workspace.projects.project(id)?.name {
            return String(localized: "Ask about \(name)")
        }
        // A chat being opened is a reply from the start, while its messages load.
        let isNew = conversation.isEmpty && conversation.sessionID == nil
        return isNew ? String(localized: "Ask Hermes anything") : String(localized: "Reply to Hermes")
    }

    private var hint: String? {
        // The gateway's Mac is overloaded: everything works, slowly. Not "Offline".
        let busy = workspace.isBusy ? String(localized: "Mac is busy…") : nil
        // The access gateway wants a sign-in again: the banner above offers it (`chatAccessExpired`).
        if workspace.accessRefusal?.isSignIn == true {
            return String(localized: "Sign-in needed")
        }
        if let roster {
            switch roster.state {
            case .online: return busy
            // A busy Mac is in the placeholder already.
            case .connecting, .idle:
                if roster.isStartingHermes { return String(localized: "Starting Hermes…") }
                return isWaitingOnBusyMac ? String(localized: "Connecting…") : busy ?? String(localized: "Connecting…")
            case .signInRequired: return String(localized: "Sign-in needed")
            // Offline is no reason not to write: what's sent waits for the Mac (`docs/chat.md` §4).
            case .failed: return String(localized: "Offline · messages wait for \(workspace.bot.name)")
            }
        }
        switch workspace.connection {
        case .connecting: return busy ?? String(localized: "Connecting…")
        case .failed: return String(localized: "Offline · messages wait for \(workspace.bot.name)")
        default: return busy
        }
    }

    var body: some View {
        #if DEBUG
        let _ = LaunchTrace.body("ComposerView") { Self._printChanges() }
        #endif
        // Matched once per update: it walks every skill and command.
        let sections = slashSections
        let resolvedAnchor = resolveModelAnchor()
        composerWithObservers(sections: sections, resolvedAnchor: resolvedAnchor)
    }

    private func composerWithTasks(
        sections: [SlashMenu.Section],
        resolvedAnchor: ComposerModelAnchorResolver.Resolved
    ) -> some View {
        composerWithMedia(sections: sections, resolvedAnchor: resolvedAnchor)
            // The composer changes height in one step and what comes into it fades in (an eased
            // height would slide the field under a row still fading in); the chat above eases to
            // its new end.
            // Until the catalog is in: asked again when the chat's connection comes up, and when the
            // menu opens (a first ask before the socket was there would otherwise be the only one).
            .task(id: CatalogTrigger(gateway: workspace.id, usesGateway: conversation.usesGateway, connected: (roster ?? workspace.roster)?.isConnected == true)) {
                conversation.loadSlashCatalog()
            }
            .onChange(of: sections.isEmpty) { _, closed in
                if !closed { conversation.loadSlashCatalog() }
            }
            // The voice-message transcriber, ready before the first hold if its model is here.
            .task { await VoiceRecorder.prewarm() }
            .task(id: pathToken) {
                guard let token = pathToken else {
                    pathItems = []
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                pathItems = await conversation.completePath(token)
            }
            #if DEBUG
            // `-HERMES_TYPE <text>`, `-HERMES_OPEN_MODEL_POPOVER`, `-HERMES_IME`, `-HERMES_ATTACH`:
            // launch-flag drivers for screenshot and IME verification (`docs/development.md`).
            .task(id: conversation.id) { await runLaunchType() }
            .task(id: conversation.id) { await runLaunchModelPopover() }
            .task { await runLaunchIME() }
            .task(id: conversation.id) { await runLaunchAttach() }
            #endif
    }

    private func composerWithObservers(
        sections: [SlashMenu.Section],
        resolvedAnchor: ComposerModelAnchorResolver.Resolved
    ) -> some View {
        composerWithTasks(sections: sections, resolvedAnchor: resolvedAnchor)
            .onChange(of: conversation.editing?.id) { _, id in
                if id != nil { focused.wrappedValue = true }
            }
            .onChange(of: conversation.editingQueued?.original.id) { _, id in
                if id != nil { focused.wrappedValue = true }
            }
            .onChange(of: conversation.replyingTo.passages.last?.id) { _, id in
                if id != nil { focused.wrappedValue = true }
            }
            #if os(macOS)
            // Reply to Selection puts the cursor here every time, the same words quoted again too.
            .onChange(of: conversation.selectedWords.replies) { focused.wrappedValue = true }
            #endif
            .onChange(of: conversation.draft) {
                peek = nil
                attachedMenuMode = nil
            }
            .onChange(of: conversation.id) { resetForChatSwitch() }
            .onChange(of: field.query) { _, query in
                slashSelection = nil
                if query?.range.location != dismissedQueryStart { dismissedQueryStart = nil }
                if query?.trigger != "/" { showsAllSkills = false }
                if query != nil { attachedMenuMode = nil }
            }
            .onChange(of: conversation.skillsForceSendNext) { _, forced in
                if forced { conversation.showsFollowUpMenu = false }
            }
            .onChange(of: showsModeChip) { _, isBusy in
                if isBusy, isModelPopoverOpen { setModelPopoverOpen(false) }
            }
            .onChange(of: dictation.isActive) { _, active in
                if active, isModelPopoverOpen { setModelPopoverOpen(false) }
            }
            .onChange(of: sections.isEmpty, initial: true) { _, isEmpty in
                field.showsCapsule = !isEmpty && activeQuery != nil
                if !isEmpty, isModelPopoverOpen { setModelPopoverOpen(false) }
            }
            .onChange(of: activeQuery) { _, query in
                field.showsCapsule = !sections.isEmpty && query != nil
            }
            .onDisappear {
                skillArrivalTask?.cancel()
                skillNoticeTask?.cancel()
            }
    }

    private func resetForChatSwitch() {
        // Another chat in the same composer: the last one's menus, previews and dictation go.
        if dictation.isActive { dictation.cancel() }
        if recorder.isActive { recorder.cancel() }
        slashSelection = nil
        dismissedQueryStart = nil
        showsAllSkills = false
        attachedMenuMode = nil
        pathItems = []
        peek = nil
        skillPeek = nil
        photoSelection = []
        setModelPopoverOpen(false)
        hasExplicitEffortOverride = false
        showsReduceMotionAnchorOutline = false
        clearSkillFeedback()
    }

    #if DEBUG
    private func runLaunchIME() async {
        guard UserDefaults.standard.string(forKey: "HERMES_IME")?.isEmpty == false else { return }
        let delay = UserDefaults.standard.string(forKey: "HERMES_IME_AFTER").flatMap(Double.init) ?? 8
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled, let script = LaunchFlags.take("HERMES_IME") else { return }
        focused.wrappedValue = true
        try? await Task.sleep(for: .milliseconds(300))
        let log = await field.composeForTesting(script) {
            imeRedraws += 1
            try? await Task.sleep(for: .milliseconds(250))
        }
        log.forEach { print($0) }
        if let path = UserDefaults.standard.string(forKey: "HERMES_IME_LOG") {
            try? (log.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func runLaunchAttach() async {
        guard !Self.attachedFromLaunch, conversation === workspace.draft,
              let paths = UserDefaults.standard.string(forKey: "HERMES_ATTACH"), !paths.isEmpty else { return }
        // Connected first, as a person would be: until then a chat can only take text files.
        for _ in 0..<40 where workspace.roster?.isConnected == false {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard !Task.isCancelled, !Self.attachedFromLaunch else { return }
        Self.attachedFromLaunch = true
        await conversation.attachFiles(paths.split(separator: "|").map { URL(filePath: String($0)) })
    }
    #endif

    private func composerStack(
        sections: [SlashMenu.Section],
        resolvedAnchor: ComposerModelAnchorResolver.Resolved
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !sections.isEmpty {
                SlashMenu(
                    sections: sections,
                    selection: slashSelection ?? sections.first?.choices.first?.id,
                    showsKeyHints: showsKeyHints,
                    hiddenSkillCount: hiddenSkillCount,
                    returnAddsSkill: slashReturnAddsSkill(in: sections),
                    composerTop: composerTop,
                    onChoose: choose,
                    onShowAllSkills: { showsAllSkills = true },
                    onDismiss: attachedMenuMode != nil ? {
                        attachedMenuMode = nil
                        showsAllSkills = false
                    } : nil
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)).animation(Theme.snappy))
            } else if isModelPopoverOpen, !usesAX5ModelSheet, let popover = resolvedAnchor.state.popover {
                ModelEffortPopoverView(
                    popover: popover,
                    botAppearance: resolvedAnchor.botAppearance,
                    width: modelPopoverWidth,
                    composerTop: composerTop,
                    onSelectModel: { selectModelInPopover($0, resolved: resolvedAnchor) },
                    onSelectEffort: { selectEffortInPopover($0, resolved: resolvedAnchor) },
                    onSetAsDefault: { setAsDefaultInPopover(resolved: resolvedAnchor) },
                    onResetToDefault: { resetToDefaultInPopover(resolved: resolvedAnchor) },
                    onAllModels: openAllModelsPicker,
                    onProviderSetup: openProviderSetup
                )
                .padding(.leading, modelPopoverLeadingOffset)
                .frame(maxWidth: .infinity, alignment: modelPopoverAlignment)
                .transition(modelPopoverTransition)
                .animation(reduceMotion ? nil : Theme.cardMotion, value: popover.scope.showsActions)
            }
            panel(resolvedAnchor: resolvedAnchor)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { composerTop.update($0) }
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { onPanelHeightChange?($0) }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Theme.cardMotion, value: isModelPopoverOpen)
        .sheet(isPresented: ax5ModelSheetBinding) {
            if let popover = resolvedAnchor.state.popover {
                ModelEffortAX5SheetView(
                    popover: popover,
                    botAppearance: resolvedAnchor.botAppearance,
                    onSelectModel: { selectModelInPopover($0, resolved: resolvedAnchor) },
                    onSelectEffort: { selectEffortInPopover($0, resolved: resolvedAnchor) },
                    onSetAsDefault: { setAsDefaultInPopover(resolved: resolvedAnchor) },
                    onResetToDefault: { resetToDefaultInPopover(resolved: resolvedAnchor) },
                    onAllModels: openAllModelsPicker,
                    onProviderSetup: openProviderSetup,
                    onDismiss: { setModelPopoverOpen(false) }
                )
            }
        }
        .sheet(isPresented: $showsAllModelsPicker) {
            ModelPickerView(conversation: conversation, workspace: workspace) {
                showsAllModelsPicker = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $addingKeyForProvider) { provider in
            ProviderKeySheet(
                problem: ProviderProblem(kind: .key(envVar: nil), provider: provider.slug, providerLabel: provider.name),
                gatewayName: workspace.bot.name
            ) { key in
                try await workspace.saveProviderKey(key, slug: provider.slug)
            }
        }
        .sensoryFeedback(.selection, trigger: modelAnchorPicks)
        .task {
            if workspace.modelOptions == nil {
                await workspace.loadModelOptions()
            }
        }
    }

    private func composerWithMedia(
        sections: [SlashMenu.Section],
        resolvedAnchor: ComposerModelAnchorResolver.Resolved
    ) -> some View {
        composerStack(sections: sections, resolvedAnchor: resolvedAnchor)
            .photosPicker(isPresented: $showsPhotoPicker, selection: $photoSelection, maxSelectionCount: 4, matching: .images)
            .onChange(of: photoSelection) { _, items in
                guard !items.isEmpty else { return }
                photoSelection = []
                Task {
                    for item in items {
                        // A photo that didn't load is said, never dropped (`docs/errors.md` §10.1).
                        await conversation.attachPicture(try? await item.loadTransferable(type: Data.self))
                    }
                }
            }
            .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    Task { await conversation.attachFiles(urls) }
                case .failure(let error):
                    // The picker couldn't hand the file over: said, never dropped (`docs/composer.md` §2).
                    if (error as? CocoaError)?.code != .userCancelled {
                        conversation.attachProblems.append(.attachPickFailed(error))
                    }
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { data in
                    Task { await conversation.attachPicture(data) }
                }
                .ignoresSafeArea()
            }
            #endif
            // The words land at the caret as they're heard, the newest lighter (`docs/voice.md` §5).
            .onChange(of: dictation.transcript) {
                guard dictation.isActive else { return }
                field.updateDictation(settled: dictation.finalized, volatile: dictation.volatile)
            }
            .onChange(of: dictation.state) { _, state in
                if state == .denied { showsMicrophoneDenied = true }
            }
            // The Bot's face listens while the person dictates (`docs/bot-faces.md` §5.1).
            .onChange(of: dictation.isActive) { _, active in conversation.isDictating = active }
            // `docs/errors.md` §10.1: one line per file that couldn't be attached, and Set Up Bot Mode
            // when Bot Mode is what would take it.
            .alert(
                Problem.attachTitle,
                isPresented: Binding(get: { !conversation.attachProblems.isEmpty }, set: { if !$0 { conversation.attachProblems = [] } })
            ) {
                if conversation.attachProblems.contains(where: { $0.actions.contains(.setUpBotMode) }) {
                    Button(Problem.Action.setUpBotMode.title) { _ = conversation.perform(.setUpBotMode, router: router) }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(Problem.attachMessage(conversation.attachProblems))
            }
            // `docs/errors.md` §9.3: what went wrong with the voice message, why, and Try Again.
            .modifier(VoiceMessageAlert(failure: $recordingFailure, onRetry: retryRecording, onDismiss: { unkeptRecording = nil }))
            .sensoryFeedback(.success, trigger: sentVoiceMessages)
            .onChange(of: recorder.phase) { _, phase in
                // Locked, in Review or gone: the finger no longer drives the recording.
                if phase != .preparing, phase != .holding { hold.reset() }
            }
            .onChange(of: recorder.failure) { _, failure in
                if let failure { recordingFailure = failure }
            }
            // `docs/setup.md` §4.15: the way to the setting on every platform.
            .modifier(PermissionOffAlert(
                pane: .microphone, isPresented: $showsMicrophoneDenied,
                fallback: String(localized: "Until then you can't dictate or send voice messages; you can keep typing.")))
            #if os(iOS)
            // Blocked by Screen Time or a profile says who can allow it, with no Open Settings
            // (`docs/errors.md` §12 `perm.camera`).
            .modifier(PermissionOffAlert(
                pane: .camera, restricted: cameraRestricted, isPresented: $showsCameraDenied,
                fallback: String(localized: "You can still pick photos from your library.")))
            #endif
    }

    /// The pills' Bots, skills and files.
    private var referenceContext: ReferenceContext {
        ReferenceContext(workspace: workspace, catalog: conversation.slashCatalog)
    }


    private func panel(resolvedAnchor: ComposerModelAnchorResolver.Resolved) -> some View {
        #if DEBUG
        let _ = imeRedraws
        #endif
        let activeNotice = currentSkillNotice
        return VStack(alignment: .leading, spacing: 0) {
            if hasQueue, !rowsAreChips {
                QueueTray(conversation: conversation)
                    .padding(.horizontal, 10)
                    .transition(Self.rowAppears)
            }
            if !rowsAreChips, let editing = conversation.editingQueued {
                // `composerEditingQueued`: its own spoken sentence, never the line split at "·".
                let number = conversation.queuedNumber(of: editing.original.id) ?? 1
                ComposerStrip(
                    symbol: "pencil",
                    text: String(localized: "Editing message \(number) in Up Next · Send saves it"),
                    spoken: String(localized: "Editing message \(number) in Up Next. Send saves it"),
                    closeLabel: "Cancel editing",
                    onClose: { conversation.cancelEditingQueued() }
                )
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .transition(Self.rowAppears)
            }
            if !rowsAreChips, let target = conversation.helperSteerTarget {
                // Steering one helper (`helperSteer`): Send goes to it, not to Hermes.
                ComposerStrip(
                    symbol: "arrow.turn.up.right",
                    text: String(localized: "To helper \(target.number) · it reads this after its current step"),
                    closeLabel: "Stop steering",
                    onClose: { conversation.helperSteerTarget = nil }
                )
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .transition(Self.rowAppears)
            }
            if !rowsAreChips, !conversation.replyingTo.isEmpty {
                // Reply with quotes (`replyBar`, `replyQuotes`, `docs/inbox.md` §4).
                ReplyBar(
                    draft: conversation.replyingTo,
                    capped: quotesCapped,
                    collapsed: quotesCollapsed,
                    onExpand: { focused.wrappedValue = false },
                    onRemove: { conversation.removeQuote($0) }
                )
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .transition(Self.rowAppears)
            }
            if !rowsAreChips, conversation.editing != nil {
                ComposerStrip(symbol: "pencil", text: String(localized: "Editing · goes in a new chat; this one stays"), closeLabel: "Stop editing") {
                    conversation.cancelEditing()
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .transition(Self.rowAppears)
            }
            if !rowsAreChips, conversation.hasUndoneMessage {
                // After Undo (`composerEditing`): the undone turn's message, back to edit.
                ComposerStrip(symbol: "arrow.uturn.backward", text: String(localized: "Undone · your message is back to edit"), closeLabel: "Discard the message") {
                    conversation.dismissUndoneMessage()
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .transition(Self.rowAppears)
            }
            if !rowsAreChips, let strip = conversation.composerNotAnswerStrip {
                // Send won't answer the question on show: where the words go, read before the field.
                ComposerStrip(symbol: strip.symbol, text: strip.text)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(strip.spoken)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .transition(Self.rowAppears)
            }
            if !rowsAreChips, !conversation.attachments.isEmpty {
                AttachmentStrip(attachments: $conversation.attachments)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .transition(Self.rowAppears)
            }
            if !rowsAreChips, !conversation.skills.isEmpty {
                // Whole-message skill tray (`composerSkills`, `docs/polish-wave1.md` §1B):
                // horizontal scroll at AX5 so 3 lines of text stay visible; FlowLayout at Large.
                Group {
                    if usesAX5SkillTray {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(conversation.skills, id: \.self) { skill in
                                    skillChip(skill)
                                }
                            }
                            .padding(.horizontal, 14)
                        }
                        .scrollClipDisabled()
                    } else {
                        FlowLayout(spacing: 6) {
                            ForEach(conversation.skills, id: \.self) { skill in
                                skillChip(skill)
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
                .padding(.top, usesAX5SkillTray ? 12 : 4)
                .transition(Self.rowAppears)
            }
            if !rowsAreChips, let ax5Banner = ax5SkillBanner, usesAX5SkillTray {
                Text(ax5Banner)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .accessibilityIdentifier("composer.skillArrivalBannerAx5")
                    .transition(.opacity)
            }
            if !rowsAreChips, let activeNotice {
                SkillTrayNoticeRow(notice: activeNotice)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.2)))
            }
            if !rowsAreChips, !conversation.files.isEmpty {
                FileChips(files: $conversation.files)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .transition(Self.rowAppears)
            }
            if recorder.phase == .locked {
                RecorderLockedPanel(recorder: recorder, onDelete: deleteRecording, onPause: pauseRecording, onSend: sendRecording)
                    .padding(EdgeInsets(top: 12, leading: 10, bottom: 10, trailing: 10))
                    .transition(.opacity.animation(reduceMotion ? nil : Theme.snappy))
            } else if recorder.phase == .review {
                RecorderReviewPanel(recorder: recorder, onDelete: deleteRecording, onResume: resumeRecording, onSend: sendRecording)
                    .padding(EdgeInsets(top: 12, leading: 10, bottom: 10, trailing: 10))
                    .transition(.opacity.animation(reduceMotion ? nil : Theme.snappy))
            } else {
                if isHoldingToRecord {
                    // Holding (`recorder`): the words as they're heard, where the text was.
                    RecorderWords(settled: recorder.settled, volatile: recorder.volatile, placeholder: String(localized: "Listening…"))
                        .lineLimit(2)
                        .padding(EdgeInsets(top: 14, leading: 26, bottom: 6, trailing: 26))
                        .transition(.opacity)
                } else {
                    PillTextView(
                        text: $conversation.draft,
                        references: $conversation.draftReferences,
                        command: $conversation.draftCommand,
                        isFocused: focused,
                        placeholder: placeholder,
                        controller: field,
                        context: referenceContext,
                        maxHeight: 260,
                        menuOpen: !slashSections.isEmpty,
                        sendWithReturn: sendWithReturn,
                        onKey: handleKey,
                        onPeek: { peek = $0 },
                        onPasteImages: pasteImages,
                        onPasteFiles: { urls in await conversation.attachFiles(urls) }
                    )
                    .padding(.horizontal, 18)
                    .padding(.top, 15)
                    .padding(.bottom, conversation.draftCommand == nil ? 8 : 4)
                    .overlay(alignment: .topLeading) {
                        if let badge = skillArrivalBadge {
                            SkillArrivalCueBadge(label: badge.cue.caretCueLabel)
                                .offset(x: arrivalCueX(for: badge.rect), y: arrivalCueY(for: badge.rect))
                                .opacity(skillArrivalLifted ? 0.96 : 1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                                .transition(.opacity)
                        }
                    }
                    .popover(item: $peek, attachmentAnchor: .rect(.rect(peek?.rect ?? .zero))) { peek in
                        ReferencePreviewCard(item: peek.item, onRemove: {
                            if case .reference(let reference) = peek.item { field.remove(reference) }
                        }, onDismiss: { self.peek = nil })
                        .environment(\.references, referenceContext)
                        .presentationCompactAdaptation(.popover)
                    }

                    if !rowsAreChips, let command = conversation.draftCommand {
                        // One line under the field while a command waits for its argument.
                        Text(CommandMode.hint(SlashCommands.info(command)))
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                }
                if showsChipRow {
                    // From AX1 in a compact width (`chipRow` in `composerTypeAX1`, `iphoneAnchorComposerAx5`):
                    // the chips on their own row, scrolling sideways, so they never truncate (docs/composer.md §1).
                    ScrollView(.horizontal) {
                        HStack(spacing: ComposerSizing.chipRowSpacing) {
                            chips(inRow: true, resolvedAnchor: resolvedAnchor)
                        }
                        .padding(.horizontal, 10)
                    }
                    .scrollIndicators(.hidden)
                    // The capsules' strokes and shadows may reach above and below the row, but a
                    // chip scrolled sideways stops at the panel's edges: the glass doesn't clip.
                    .scrollClipDisabled()
                    .mask { Rectangle().padding(.vertical, -12) }
                    .padding(.bottom, 6)
                    .transition(.opacity.animation(reduceMotion ? nil : Theme.snappy))
                }
                // The controls stay put while the finger holds the microphone: it keeps its press.
                Group {
                    if dictation.isActive {
                        DictationRow(dictation: dictation, onCancel: cancelDictation, onDone: finishDictation, onLanguage: restartDictation)
                            .transition(.opacity.animation(reduceMotion ? nil : Theme.snappy))
                    } else if let failure = dictation.failure {
                        DictationFailureRow(problem: failure, onRetry: startDictation, onDismiss: dictation.dismissFailure)
                            .transition(.opacity.animation(reduceMotion ? nil : Theme.snappy))
                    } else {
                        controls(resolvedAnchor: resolvedAnchor)
                            .transition(.opacity.animation(reduceMotion ? nil : Theme.snappy))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .environment(\.composerSizing, sizing)
        .glassEffect(.regular, in: .rect(cornerRadius: sizing.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: sizing.cornerRadius, style: .continuous))
        .onTapGesture { if !recorder.isActive { focused.wrappedValue = true } }
        // Only the microphone's slide-to-cancel distance reads it, so 48 pt steps do: the exact
        // width redrew the composer on every frame of a resize (`docs/chat.md` §3c).
        .onGeometryChange(for: CGFloat.self) { LayoutBucket.rounded($0.size.width, step: 48) } action: { panelWidth = $0 }
    }

    /// Short on room for the reply bar's quotes (`replyQuotesCapped`): an iPhone with the keyboard
    /// up or the largest text sizes. The list stops at 120 pt and scrolls, so the field stays on
    /// screen. The iPad's and the Mac's composers have room for all three.
    private var quotesCapped: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact && (focused.wrappedValue || dynamicTypeSize.isAccessibilitySize)
        #else
        false
        #endif
    }

    /// iPhone landscape with the keyboard up (`replyQuotesCollapsed`): only the bar's head shows.
    private var quotesCollapsed: Bool {
        #if os(iOS)
        verticalSizeClass == .compact && focused.wrappedValue
        #else
        false
        #endif
    }

    private var hasQueue: Bool {
        !conversation.queue.isEmpty || !conversation.gatewayQueued.isEmpty || conversation.removedQueued != nil
    }

    /// A turned phone with the keyboard up has the height for the field and its buttons only, so
    /// every row above or below the field is a chip among the buttons (`docs/composer.md` §1).
    private var rowsAreChips: Bool { barLevel == .cramped && focused.wrappedValue }

    private var cargo: ComposerCargo {
        ComposerCargo(
            pictures: conversation.attachments.count, files: conversation.files.count,
            skills: conversation.skills.count, quotes: conversation.replyingTo.count
        )
    }

    /// The one line the strip chip says. Where Send goes comes first, and a notice, which leaves on
    /// its own, comes last.
    private var stripChip: ComposerStripChip? {
        func chip(_ symbol: String, _ text: String, spoken: String? = nil) -> ComposerStripChip {
            ComposerStripChip(symbol: symbol, text: text, spoken: spoken ?? text, focused: focused)
        }
        if let strip = conversation.composerNotAnswerStrip {
            return chip(strip.symbol, strip.text, spoken: strip.spoken)
        }
        if let editing = conversation.editingQueued {
            let number = conversation.queuedNumber(of: editing.original.id) ?? 1
            return chip(
                "pencil", String(localized: "Editing message \(number) in Up Next · Send saves it"),
                spoken: String(localized: "Editing message \(number) in Up Next. Send saves it")
            )
        }
        if let target = conversation.helperSteerTarget {
            return chip("arrow.turn.up.right", String(localized: "To helper \(target.number) · it reads this after its current step"))
        }
        if conversation.editing != nil {
            return chip("pencil", String(localized: "Editing · goes in a new chat; this one stays"))
        }
        if conversation.hasUndoneMessage {
            return chip("arrow.uturn.backward", String(localized: "Undone · your message is back to edit"))
        }
        if let command = conversation.draftCommand {
            return chip("terminal", CommandMode.hint(SlashCommands.info(command)))
        }
        return currentSkillNotice.map { chip($0.symbol, $0.message) }
    }

    /// The buttons, chips and corners at this text size; the Mac keeps Large's.
    private var sizing: ComposerSizing {
        #if os(iOS)
        ComposerSizing(dynamicTypeSize)
        #else
        .large
        #endif
    }

    /// From AX1 a compact width puts the chips on their own row, when one shows and the controls
    /// row is there to go with it (not while dictating or holding to record).
    private var showsChipRow: Bool {
        // A turned phone is wide enough for them beside the buttons, and too short for a second row.
        guard !rowsAreChips else { return false }
        #if os(iOS)
        guard sizing.usesChipRow(isCompactWidth: horizontalSizeClass == .compact) else { return false }
        #else
        guard sizing.usesChipRow(isCompactWidth: false) else { return false }
        #endif
        guard !isHoldingToRecord, !dictation.isActive, dictation.failure == nil else { return false }
        return !collapsesChipSlot || conversation.processChip != .hidden
            || ProjectChip.isShown(conversation: conversation, workspace: workspace)
    }

    /// The finger is on the microphone and a voice message is recording.
    private var isHoldingToRecord: Bool {
        hold.isHolding && (recorder.phase == .preparing || recorder.phase == .holding)
    }

    /// The answer composer (`composerAnswer`) has no model/effort or send-mode anchor: Send
    /// answers the question on show directly.
    private var collapsesChipSlot: Bool { answersQuestion && !showsModeChip }

    /// Send answers the question on show, not a new message.
    private var answersQuestion: Bool {
        conversation.composerRoute.answers
    }

    /// While a turn runs (or while editing a queued item), the exact same bottom anchor slot
    /// switches cleanly to explicit busy send intent (`Steer` / `Redirect` / `Send Next` / `Ask
    /// Aside`), pairing with Stop (empty field) or Send (typed field).
    private var showsModeChip: Bool {
        (conversation.isWorking || conversation.canSendFollowUp || conversation.canQueue || conversation.editingQueued != nil)
            && !dictation.isActive
            && !answersQuestion
            && conversation.composerRoute != .command
    }

    /// A row coming into the composer or the bar (the queue, a strip, attachments, a card): it
    /// fades in as its room opens.
    static let rowAppears = AnyTransition.opacity.animation(.easeOut(duration: 0.22))

    /// Unified bottom anchor (idle Model & Effort pill or busy send-intent pill), the process chip
    /// and the project chip: in the controls row, or from AX1 in a compact width on their own row
    /// (`inRow`), where none truncates (`composerTypeAX5Busy`, `iphoneAnchorComposerAx5`).
    @ViewBuilder private func chips(inRow: Bool, resolvedAnchor: ComposerModelAnchorResolver.Resolved) -> some View {
        let spacing = inRow ? ComposerSizing.chipRowSpacing : ComposerSizing.controlSpacing
        // Idle Model & Effort anchor and busy Send Mode share one stable slot and cross-fade in place.
        ZStack(alignment: .leading) {
            if case .idle(let idleAnchor) = resolvedAnchor.state.mode {
                ModelEffortAnchorPill(
                    anchor: idleAnchor,
                    botAppearance: resolvedAnchor.botAppearance,
                    isOpen: isModelPopoverOpen,
                    showsReduceMotionOutline: showsReduceMotionAnchorOutline
                ) {
                    toggleModelPopover()
                }
                .modifier(ChipSlot(isShown: !showsModeChip && !answersQuestion))
            }
            FollowUpModeChip(conversation: conversation, focused: focused)
                .modifier(ChipSlot(isShown: showsModeChip))
                // The first time the person types while Hermes works (`SteerTip.typedWhileWorking`).
                .hermesTip(SteerTip(), arrowEdge: .bottom)
        }
        .frame(width: collapsesChipSlot ? 0 : nil, alignment: .leading)
        .padding(.trailing, collapsesChipSlot ? -spacing : 0)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: collapsesChipSlot)
        .composerChip()
        .fixedSize(horizontal: inRow, vertical: false)
        .layoutPriority(1)
        if hasQueue, rowsAreChips {
            QueueChip(conversation: conversation, focused: focused)
                .composerChip()
                .fixedSize()
                .transition(Self.rowAppears)
        }
        if rowsAreChips {
            if !cargo.isEmpty {
                ComposerCargoChip(cargo: cargo, focused: focused)
                    .composerChip()
                    .fixedSize()
                    .transition(Self.rowAppears)
            }
            // Words, so it gives way (truncates) where the row runs out of width.
            if let stripChip {
                stripChip
                    .composerChip()
                    .transition(Self.rowAppears)
            }
        }
        // What runs in the background (`processChip`): omitted when hidden so it takes no HStack
        // spacing, and the first to shrink when shown so it never pushes the buttons at the end.
        if conversation.processChip != .hidden {
            ProcessChipView(conversation: conversation)
                .composerChip()
                .accessibilityShowsLargeContentViewer()
                .fixedSize(horizontal: inRow, vertical: false)
                .layoutPriority(-1)
        }
        // Where the chat runs (projects). In the controls row it stays in place under the send
        // mode, faded, and gives way (truncates) after the process chip, before the anchor.
        if ProjectChip.isShown(conversation: conversation, workspace: workspace) {
            ProjectChip(conversation: conversation, workspace: workspace)
                .composerChip()
                .opacity(showsModeChip && !inRow ? 0 : 1)
                .allowsHitTesting(!showsModeChip || inRow)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showsModeChip)
                .fixedSize(horizontal: inRow, vertical: false)
                .layoutPriority(-0.5)
        }
    }

    private func controls(resolvedAnchor: ComposerModelAnchorResolver.Resolved) -> some View {
        HStack(spacing: ComposerSizing.controlSpacing) {
            if isHoldingToRecord {
                RecorderHoldBar(recorder: recorder, hold: hold)
                    .transition(.opacity)
            } else {
                attachMenu
                if !showsChipRow {
                    chips(inRow: false, resolvedAnchor: resolvedAnchor)
                }
                Spacer(minLength: 0)
                if let status = hint {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(Theme.tertiaryText)
                        .lineLimit(1)
                        .chipTypeSize()
                }
            }
            // Tap to dictate (on the device: it works offline, `docs/voice.md` §5); hold to
            // record a voice message (§2).
            MicButton(
                recorder: recorder,
                hold: hold,
                cancelDistance: panelWidth / 2,
                onDictate: startDictation,
                onRecord: { startRecording() },
                onSend: sendRecording,
                onCancel: deleteRecording,
                onLock: { recorder.lock() }
            )
            TrailingButton(conversation: conversation, isOffline: isOffline, onVoiceMode: onVoiceMode)
                .opacity(isHoldingToRecord ? 0 : 1)
                .allowsHitTesting(!isHoldingToRecord)
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.3), value: conversation.processChip == .hidden)
    }

    // MARK: Slash menu

    /// The menus' key hints: on the Mac always; on iPhone and iPad only while a hardware keyboard
    /// is connected, never by the device (`docs/composer.md` §5).
    private var showsKeyHints: Bool {
        #if os(macOS)
        true
        #else
        HardwareKeyboard.shared.isConnected
        #endif
    }

    /// The token being typed after `/` or `@`, unless Escape turned it back into text.
    private var activeQuery: ComposerQuery? {
        guard !dictation.isActive, let query = field.query, query.range.location != dismissedQueryStart else { return nil }
        return query
    }

    private var slashQuery: SlashQuery? {
        guard !dictation.isActive else { return nil }
        if let command = conversation.draftCommand {
            // `/model`'s values while it waits for its argument (`slashMenuArgs`).
            let info = SlashCommands.info(command)
            return info.takesOptions ? .values(command: info.name, query: conversation.draft.trimmingCharacters(in: .whitespaces)) : nil
        }
        guard let query = activeQuery, query.trigger == "/" else { return nil }
        return .names(query.text)
    }

    /// Commands only start an otherwise empty message: none with skills, pills or other text.
    private var offersCommands: Bool {
        guard let query = field.query else { return false }
        return query.range.location == 0
            && conversation.skills.isEmpty
            && conversation.draftReferences.isEmpty
            && conversation.attachments.isEmpty
            && conversation.files.isEmpty
            && conversation.draft.utf16.count == query.range.length
    }

    private var isSkillGatewayConnected: Bool {
        conversation.usesGateway && ((roster ?? workspace.roster)?.isConnected == true)
    }

    private var liveProfileSkills: [Skill] {
        conversation.isBotChat ? [] : workspace.skillCatalog.skills
    }

    private var hiddenSkillCount: Int {
        guard attachedMenuMode == nil,
              case .names("")? = slashQuery,
              !showsAllSkills,
              let catalog = conversation.slashCatalog else { return 0 }
        return max(0, catalog.skills.count - 3)
    }

    /// The `@word` being typed, for gateway path completion (`complete.path`).
    private var pathToken: String? {
        guard conversation.usesGateway, let query = activeQuery, query.trigger == "@" else { return nil }
        return "@" + query.text
    }

    /// Bots matching the `@word` (`composerMention`).
    private var mentionedBots: [BotProfile] {
        guard let roster = workspace.roster, let query = activeQuery, query.trigger == "@" else { return [] }
        return MentionSuggestions.matches(query.text.lowercased(), roster: roster, excluding: conversation.botName)
    }

    private var slashSections: [SlashMenu.Section] {
        if slashQuery == nil, let query = activeQuery, query.trigger == "@" {
            var sections: [SlashMenu.Section] = []
            if let roster = workspace.roster {
                let bots = mentionedBots
                if !bots.isEmpty {
                    sections.append(.init(title: String(localized: "Bots"), choices: bots.map { .bot($0, roster.appearance(for: $0)) }))
                }
            }
            let handles = Set(mentionedBots.flatMap { ReferenceContext.handles(of: $0) })
            // Profiles come back from `complete.path` too; the Bots section already has them.
            let paths = pathItems.filter { !($0.text.hasPrefix("@") && !$0.text.contains(":") && handles.contains(String($0.text.dropFirst()).lowercased())) }
            if !paths.isEmpty {
                sections.append(.init(title: String(localized: "Files on \(workspace.bot.name)"), choices: paths.map { .path($0) }))
            }
            return sections
        }
        guard let catalog = conversation.slashCatalog else { return [] }
        if let attachedMode = attachedMenuMode, slashQuery == nil {
            switch attachedMode {
            case .skills:
                let resolved = catalog.resolvedSkills(
                    catalog.skills,
                    isGatewayConnected: isSkillGatewayConnected,
                    profileSkills: liveProfileSkills
                )
                guard !resolved.isEmpty else { return [] }
                let header = conversation.skills.isEmpty
                    ? String(localized: "Skills · applies to whole message")
                    : String(localized: "Skills · whole-message tray (\(conversation.skills.count) of \(MessageParts.maxSkills))")
                return [.init(title: header, choices: resolved.map { .entry($0) })]
            case .commands:
                var sections: [SlashMenu.Section] = []
                for group in SlashCommandInfo.Group.allCases {
                    let commands = catalog.commands.filter { $0.group == group }
                    if !commands.isEmpty {
                        sections.append(.init(title: String(localized: String.LocalizationValue(group.title)), choices: commands.map { .entry($0) }))
                    }
                }
                return sections
            }
        }
        guard let query = slashQuery else { return [] }
        switch query {
        case .values(let command, let text):
            let values = catalog.values(for: command, workspace: workspace, conversation: conversation, query: text)
            guard !values.isEmpty else { return [] }
            let title = command == "model" ? String(localized: "/model · choose a model") : String(localized: "/\(command) · choose a level")
            return [SlashMenu.Section(title: title, choices: values.map { .value(command: command, $0) })]
        case .names(let text):
            var found = catalog.matches(text, includeSkills: conversation.usesGateway || !catalog.skills.isEmpty)
            found.skills = catalog.resolvedSkills(
                found.skills,
                isGatewayConnected: isSkillGatewayConnected,
                profileSkills: liveProfileSkills
            )
            if !offersCommands { found.commands = [] }
            let isMidSentenceSkill = !offersCommands
            if text.isEmpty {
                var sections: [SlashMenu.Section] = []
                if !found.skills.isEmpty {
                    let shown = showsAllSkills ? found.skills : Array(found.skills.prefix(3))
                    let skillHeader = isMidSentenceSkill
                        ? (conversation.skills.isEmpty
                            ? String(localized: "Skills · applies to whole message")
                            : String(localized: "Skills · whole-message tray (\(conversation.skills.count) of \(MessageParts.maxSkills))"))
                        : String(localized: "Skills · \(found.skills.count)")
                    sections.append(.init(title: skillHeader, choices: shown.map { .entry($0) }))
                }
                for group in SlashCommandInfo.Group.allCases {
                    let commands = found.commands.filter { $0.group == group }
                    if !commands.isEmpty {
                        sections.append(.init(title: String(localized: String.LocalizationValue(group.title)), choices: commands.map { .entry($0) }))
                    }
                }
                return sections
            }
            let all = (found.skills + found.commands).prefix(12).map { SlashChoice.entry($0) }
            guard !all.isEmpty else { return [] }
            let matchTitle: String
            if isMidSentenceSkill {
                if conversation.skills.isEmpty {
                    matchTitle = String(localized: "Skills matching /\(text) · applies to whole message")
                } else {
                    matchTitle = String(localized: "Skills matching /\(text) · whole-message tray (\(conversation.skills.count) of \(MessageParts.maxSkills))")
                }
            } else {
                matchTitle = String(localized: "Matches for “/\(text)”")
            }
            return [.init(title: matchTitle, choices: Array(all))]
        }
    }

    private var slashChoices: [SlashChoice] {
        slashSections.flatMap(\.choices)
    }

    private var selectedSlashChoice: SlashChoice? {
        let choices = slashChoices
        guard !choices.isEmpty else { return nil }
        return choices.first { $0.id == slashSelection } ?? choices.first
    }

    private func moveSlashSelection(_ step: Int) -> KeyPress.Result {
        let choices = slashChoices
        guard !choices.isEmpty else { return .ignored }
        let current = choices.firstIndex { $0.id == slashSelection } ?? 0
        let next = min(max(0, current + step), choices.count - 1)
        slashSelection = choices[next].id
        return .handled
    }

    /// Tab: a command waits for its argument; a command without one is completed, not run;
    /// anything else is chosen.
    private func completeSlashSelection() -> KeyPress.Result {
        guard let choice = selectedSlashChoice else { return .ignored }
        switch choice {
        case .entry(let entry) where entry.kind == .command:
            let info = entry.info ?? SlashCommands.info(entry.name)
            if CommandMode.takesArgument(info) {
                choose(choice)
            } else {
                field.replaceQuery(with: "/\(entry.name)")
            }
        default:
            choose(choice)
        }
        return .handled
    }

    private func choose(_ choice: SlashChoice) {
        switch choice {
        case .entry(let entry) where entry.kind == .skill:
            chooseSkill(entry)
        case .entry(let entry) where entry.unavailable != nil:
            // It says why on its row; nothing to run.
            return
        case .entry(let entry):
            let info = entry.info ?? SlashCommands.info(entry.name)
            if CommandMode.takesArgument(info) {
                // Command mode (`composerCommand`): the pill starts the field.
                conversation.draftReferences = []
                conversation.draft = ""
                conversation.draftCommand = info.name
                focused.wrappedValue = true
            } else {
                conversation.runCommand(entry.name, argument: nil)
            }
        case .value(let command, let value):
            conversation.runCommand(command, argument: value.value)
        case .path(let item):
            if !item.isFolder, let reference = MessageReference(plainText: item.text) {
                field.insert(reference)
            } else {
                // A folder stays open for the next part of the path; `@diff` and the like are text.
                field.replaceQuery(with: item.text + (item.isFolder || item.text.hasSuffix(":") ? "" : " "))
            }
            focused.wrappedValue = true
        case .bot(let bot, _):
            field.insert(MessageReference(kind: .bot, value: bot.mentionTag))
            focused.wrappedValue = true
        }
        attachedMenuMode = nil
        slashSelection = nil
    }

    /// Whole-message skill insertion with caret-to-chip arrival cue and duplicate/limit/unavailable
    /// handling (`docs/polish-wave1.md` §1B, `SkillTrayInsertion`).
    private func chooseSkill(_ entry: SlashCatalog.Entry) {
        let parts = MessageParts(
            body: conversation.draft,
            references: conversation.draftReferences,
            skills: conversation.skills,
            command: conversation.draftCommand.map { MessageParts.Command(name: $0) }
        )
        let liveUnavailable = conversation.slashCatalog?.availabilityReason(
            for: entry.name,
            entryUnavailable: entry.unavailable,
            isGatewayConnected: isSkillGatewayConnected,
            profileSkills: liveProfileSkills
        ) ?? (isSkillGatewayConnected ? entry.unavailable : String(localized: "Unavailable · gateway is offline."))
        let candidate = SkillTrayCandidate(name: entry.name, unavailableReason: liveUnavailable)
        let outcome = SkillTrayInsertion.insert(
            candidate,
            into: parts,
            acceptedQuery: activeQuery?.skillQuery,
            caretUTF16: field.caretUTF16,
            markedRangeUTF16: field.markedRangeUTF16,
            offsetSpace: .editorStorageUTF16,
            markedOffsetSpace: .editorStorageUTF16,
            isTurnRunning: conversation.isWorking || conversation.canQueue,
            activeBusyIntent: conversation.followUpMode.busySendIntent
        )
        switch outcome {
        case .added(let added):
            let cueRect = added.arrivalCue.caretUTF16Location.flatMap { field.caretRectInField(at: $0) }
            conversation.skills = added.skills
            if let removal = added.editorRemovalRangeUTF16 {
                field.removeEditorRange(removal, caretAfter: added.editorCaretUTF16Location)
            }
            skillNotice = nil
            presentSkillArrival(added.arrivalCue, rect: cueRect)
            focused.wrappedValue = true
        case .duplicate(_, _, let notice),
             .limitReached(_, _, _, let notice),
             .unavailable(_, _, _, let notice):
            if let query = activeQuery {
                dismissedQueryStart = query.range.location
                field.showsCapsule = false
            }
            presentSkillNotice(notice)
            focused.wrappedValue = true
        }
    }

    private func removeSkill(_ skill: String) {
        let parts = MessageParts(
            body: conversation.draft,
            references: conversation.draftReferences,
            skills: conversation.skills,
            command: conversation.draftCommand.map { MessageParts.Command(name: $0) }
        )
        let removal = SkillTrayInsertion.remove(
            skill: skill,
            from: parts,
            isTurnRunning: conversation.isWorking || conversation.canQueue,
            activeBusyIntent: conversation.followUpMode.busySendIntent
        )
        conversation.skills = removal.skills
        if skillNotice?.kind == .limitReached || skillNotice?.kind == .duplicate {
            skillNotice = nil
        }
        if arrivedSkillName == skill { arrivedSkillName = nil }
    }

    /// A skill in the tray: 44 pt hit target on remove, 1.5 pt ink arrival highlight for 400 ms,
    /// long-press (hover on the Mac) previews it with Remove and Show Skill.
    private func skillChip(_ skill: String) -> some View {
        ComposerSkillChip(
            name: skill,
            isArrived: arrivedSkillName == skill,
            isAccessibilitySize: usesAX5SkillTray
        ) {
            removeSkill(skill)
        }
        .onLongPressGesture(minimumDuration: 0.35) { skillPeek = skill }
        #if os(macOS)
        .onHover { inside in if inside { skillPeek = skill } }
        #endif
        .popover(isPresented: Binding(get: { skillPeek == skill }, set: { if !$0 { skillPeek = nil } })) {
            ReferencePreviewCard(item: .skill(skill), onRemove: { removeSkill(skill) }, onDismiss: { skillPeek = nil })
                .environment(\.references, referenceContext)
                .presentationCompactAdaptation(.popover)
        }
    }

    #if DEBUG
    /// True once `-HERMES_OPEN chat:<id>` has actually opened that chat, so launch automation
    /// doesn't fire on the transient initial draft composer and get wiped by `onChange(of: id)`.
    private var matchesLaunchOpenTarget: Bool {
        guard let open = UserDefaults.standard.string(forKey: "HERMES_OPEN"),
              open.hasPrefix("chat:") else { return true }
        let wanted = String(open.dropFirst("chat:".count))
        return conversation.sessionID == wanted || conversation.stableKey == wanted
    }

    private func runLaunchType() async {
        guard matchesLaunchOpenTarget,
              UserDefaults.standard.string(forKey: "HERMES_TYPE")?.isEmpty == false else { return }
        let delay = UserDefaults.standard.string(forKey: "HERMES_TYPE_AFTER").flatMap(Double.init) ?? 1.2
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled, matchesLaunchOpenTarget, let text = LaunchFlags.take("HERMES_TYPE") else { return }
        if conversation.slashCatalog?.isLoaded != true {
            conversation.loadSlashCatalog()
            for _ in 0..<25 where conversation.slashCatalog?.isLoaded != true {
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        guard !Task.isCancelled else { return }
        focused.wrappedValue = true
        try? await Task.sleep(for: .milliseconds(300))
        field.typeForTesting(text)
        if let skillName = LaunchFlags.take("HERMES_PICK_SKILL"), !skillName.isEmpty {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            if let choice = slashChoices.first(where: { choice in
                if case .entry(let entry) = choice, entry.kind == .skill {
                    return entry.name == skillName
                }
                return false
            }) {
                choose(choice)
            }
        }
    }

    private func runLaunchModelPopover() async {
        guard matchesLaunchOpenTarget,
              UserDefaults.standard.bool(forKey: "HERMES_OPEN_MODEL_POPOVER") else { return }
        let delay = UserDefaults.standard.string(forKey: "HERMES_TYPE_AFTER").flatMap(Double.init) ?? 1.2
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled, matchesLaunchOpenTarget, LaunchFlags.takeSwitch("HERMES_OPEN_MODEL_POPOVER") else { return }
        if workspace.modelOptions == nil { await workspace.loadModelOptions() }
        guard !Task.isCancelled else { return }
        setModelPopoverOpen(true)
        if let pickModel = LaunchFlags.take("HERMES_SWITCH_MODEL"), !pickModel.isEmpty {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let provider = workspace.modelOptions?.providers.first(where: { $0.models.contains(pickModel) })?.slug
                ?? workspace.modelOptions?.provider ?? "openrouter"
            let resolved = resolveModelAnchor()
            selectModelInPopover(ModelSelection(provider: provider, model: pickModel), resolved: resolved)
            if let effortRaw = LaunchFlags.take("HERMES_SWITCH_EFFORT") {
                let effort: ReasoningEffort? = effortRaw == "auto" ? nil : ReasoningEffort(rawValue: effortRaw)
                if effortRaw == "auto" || effort != nil {
                    selectEffortInPopover(effort, resolved: resolveModelAnchor())
                }
            }
        }
    }
    #endif

    // MARK: Wave 1A Model & Effort Anchor helpers

    private var isModelPopoverOpen: Bool {
        showsModelPopover?.wrappedValue ?? localShowsModelPopover
    }

    private func setModelPopoverOpen(_ open: Bool) {
        if let binding = showsModelPopover {
            binding.wrappedValue = open
        } else {
            localShowsModelPopover = open
        }
    }

    private var usesAX5ModelSheet: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var usesAX5SkillTray: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var ax5ModelSheetBinding: Binding<Bool> {
        Binding(
            get: { isModelPopoverOpen && usesAX5ModelSheet },
            set: { if !$0 { setModelPopoverOpen(false) } }
        )
    }

    private var modelPopoverWidth: CGFloat {
        #if os(macOS)
        356
        #else
        horizontalSizeClass == .regular ? 372 : min(370, max(280, panelWidth - 12))
        #endif
    }

    private var modelPopoverLeadingOffset: CGFloat {
        #if os(macOS)
        44
        #else
        horizontalSizeClass == .regular ? 44 : 0
        #endif
    }

    private var modelPopoverAlignment: Alignment {
        #if os(macOS)
        .leading
        #else
        horizontalSizeClass == .regular ? .leading : .center
        #endif
    }

    private var modelPopoverTransition: AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.15))
        }
        return .opacity
            .combined(with: .scale(scale: 0.96, anchor: .bottomLeading))
            .animation(Theme.cardMotion)
    }

    private func toggleModelPopover() {
        let next = !isModelPopoverOpen
        if next, usesAX5ModelSheet { focused.wrappedValue = false }
        setModelPopoverOpen(next)
    }

    private func resolveModelAnchor() -> ComposerModelAnchorResolver.Resolved {
        let _ = botDefaultsRevision
        var debugUnavailableReason: String?
        var debugUnavailableProvider: String?
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HERMES_MODEL_UNAVAILABLE") {
            debugUnavailableReason = String(localized: "OpenRouter key is missing or expired. Pick another provider below or check Setup.")
            debugUnavailableProvider = conversation.model?.provider ?? workspace.modelOptions?.provider ?? "openrouter"
        }
        #endif
        return ComposerModelAnchorResolver.resolve(
            conversation: conversation,
            workspace: workspace,
            hasExplicitEffortOverride: hasExplicitEffortOverride,
            isTurnRunning: showsModeChip,
            providerUnavailableReason: debugUnavailableReason,
            providerUnavailableProvider: debugUnavailableProvider
        )
    }

    private func selectModelInPopover(_ selection: ModelSelection, resolved: ComposerModelAnchorResolver.Resolved) {
        let updated = resolved.input.selectingModel(selection)
        if let override = updated.chatModelOverride {
            conversation.pickModel(override)
        } else if conversation.isBotChat {
            conversation.pickModel(nil)
        } else {
            conversation.pickModel(workspace.preferredModel)
        }
        if reduceMotion { showsReduceMotionAnchorOutline = true }
        modelAnchorPicks += 1
    }

    private func selectEffortInPopover(_ effort: ReasoningEffort?, resolved: ComposerModelAnchorResolver.Resolved) {
        let updated = resolved.input.selectingEffort(effort)
        conversation.reasoningEffort = updated.requestedEffort
        hasExplicitEffortOverride = updated.hasExplicitEffortOverride
        if reduceMotion { showsReduceMotionAnchorOutline = true }
        modelAnchorPicks += 1
    }

    private func setAsDefaultInPopover(resolved: ComposerModelAnchorResolver.Resolved) {
        let promoted = resolved.input.settingAsDefault()
        if conversation.isBotChat {
            conversation.saveBotDefault(model: promoted.savedModel, effort: promoted.savedEffort) {
                botDefaultsRevision += 1
                hasExplicitEffortOverride = false
                modelAnchorPicks += 1
            }
        } else {
            workspace.rememberModelChoice(promoted.savedModel, effort: promoted.savedEffort)
            conversation.pickModel(promoted.savedModel)
            conversation.reasoningEffort = promoted.savedEffort
            hasExplicitEffortOverride = false
            modelAnchorPicks += 1
        }
    }

    private func resetToDefaultInPopover(resolved: ComposerModelAnchorResolver.Resolved) {
        if conversation.isBotChat {
            conversation.pickModel(nil)
            conversation.reasoningEffort = resolved.input.scope.defaultEffort
        } else {
            conversation.pickModel(workspace.preferredModel)
            conversation.reasoningEffort = workspace.preferredEffort
        }
        hasExplicitEffortOverride = false
        modelAnchorPicks += 1
    }

    private func openAllModelsPicker() {
        setModelPopoverOpen(false)
        showsAllModelsPicker = true
    }

    private func openProviderSetup(slug: String) {
        setModelPopoverOpen(false)
        if workspace.roster?.isConnected == true,
           let provider = workspace.modelOptions?.providers.first(where: { $0.matches(provider: slug) }) {
            addingKeyForProvider = provider
            return
        }
        #if os(macOS)
        UserDefaults.standard.set("setup", forKey: MacSettingsView.paneKey)
        openSettings()
        #else
        router?.sheet = .settings
        #endif
    }

    // MARK: Wave 1B Skill Arrival & Notice helpers

    private var currentSkillNotice: SkillTrayNotice? {
        if let skillNotice { return skillNotice }
        return SkillTrayInsertion.followUpAcknowledgment(
            skills: conversation.skills,
            isTurnRunning: conversation.isWorking || conversation.canQueue,
            activeBusyIntent: conversation.followUpMode.busySendIntent
        )?.notice
    }

    private func slashReturnAddsSkill(in sections: [SlashMenu.Section]) -> Bool {
        if let selected = selectedSlashChoice, case .entry(let entry) = selected {
            return entry.kind == .skill
        }
        let choices = sections.flatMap(\.choices)
        guard !choices.isEmpty else { return false }
        return choices.allSatisfy {
            if case .entry(let entry) = $0 { return entry.kind == .skill }
            return false
        }
    }

    private func presentSkillArrival(_ cue: SkillArrivalCue, rect: CGRect?) {
        skillArrivalTask?.cancel()
        if reduceMotion {
            skillArrivalBadge = nil
            arrivedSkillName = nil
            if usesAX5SkillTray {
                ax5SkillBanner = cue.ax5BannerText
            }
            AccessibilityNotification.Announcement(cue.voiceOverAnnouncement).post()
            skillArrivalTask = Task {
                try? await Task.sleep(for: .seconds(2.4))
                guard !Task.isCancelled else { return }
                ax5SkillBanner = nil
            }
            return
        }

        arrivedSkillName = cue.skillName
        if usesAX5SkillTray {
            // Accessibility text sizes use the static AX banner alone, never the moving 24 pt badge.
            skillArrivalBadge = nil
            ax5SkillBanner = cue.ax5BannerText
        } else if cue.showsCaretFlight(reduceMotion: false) {
            skillArrivalLifted = false
            skillArrivalBadge = SkillArrivalBadgeState(cue: cue, rect: rect)
            withAnimation(.easeOut(duration: 0.14)) {
                skillArrivalLifted = true
            }
        } else {
            skillArrivalBadge = nil
        }

        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HERMES_HOLD_SKILL_CUE") {
            return
        }
        #endif

        skillArrivalTask = Task {
            // Caret badge: 140 ms lift + 100 ms fade finishes within the 240 ms interval.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.10)) {
                skillArrivalBadge = nil
            }
            // Chip 1.5 pt ink arrival highlight: 280 ms solid + 120 ms fade finishes at 400 ms.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                arrivedSkillName = nil
            }
            if ax5SkillBanner != nil {
                try? await Task.sleep(for: .seconds(2.0))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    ax5SkillBanner = nil
                }
            }
        }
    }

    private func presentSkillNotice(_ notice: SkillTrayNotice) {
        skillNoticeTask?.cancel()
        skillNotice = notice
        AccessibilityNotification.Announcement(notice.message).post()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HERMES_HOLD_SKILL_CUE") {
            return
        }
        #endif
        skillNoticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                if skillNotice == notice { skillNotice = nil }
            }
        }
    }

    private func clearSkillFeedback() {
        skillArrivalTask?.cancel()
        skillNoticeTask?.cancel()
        arrivedSkillName = nil
        skillArrivalBadge = nil
        skillArrivalLifted = false
        ax5SkillBanner = nil
        skillNotice = nil
    }

    private func arrivalCueX(for rect: CGRect?) -> CGFloat {
        let baseX = (rect?.minX ?? 24) + 18
        let maxX = max(16, panelWidth - 168)
        return min(max(16, baseX - 24), maxX)
    }

    private func arrivalCueY(for rect: CGRect?) -> CGFloat {
        let baseY = (rect?.minY ?? 15) - 18
        return baseY - (skillArrivalLifted ? 6 : 0)
    }

    private func pasteImages(_ images: [PlatformImage]) {
        guard conversation.supportsImages else {
            conversation.attachProblems.append(.attachNoPictures())
            return
        }
        Task {
            for image in images {
                // Encoded off the main thread: a full-size photo took a noticeable moment.
                #if os(iOS)
                let data = await Task.detached(priority: .userInitiated, operation: { image.pngData() }).value
                #else
                let data = image.tiffRepresentation
                #endif
                await conversation.attachPicture(data)
            }
        }
    }

    // MARK: Dictation

    private func startDictation() {
        // Typing carries on while the words come in.
        field.beginDictation()
        dictation.contextualStrings = SpeechVocabulary.words(workspace: workspace, conversation: conversation)
        dictation.locale = TalkPreferences.language
        Task { await dictation.start() }
    }

    private func finishDictation() {
        Task {
            let words = await dictation.finish()
            field.endDictation(words)
            focused.wrappedValue = true
        }
    }

    /// Another language: what was heard stays, and listening starts again in the new one.
    private func restartDictation() {
        Task {
            let words = await dictation.finish()
            field.endDictation(words)
            startDictation()
        }
    }

    private func cancelDictation() {
        dictation.cancel()
        field.cancelDictation()
    }

    // MARK: Voice messages

    private func startRecording(locked: Bool = false) {
        if dictation.isActive { finishDictation() }
        focused.wrappedValue = false
        recorder.contextualStrings = SpeechVocabulary.words(workspace: workspace, conversation: conversation)
        Task {
            if await !recorder.start(locked: locked) { showsMicrophoneDenied = true }
        }
    }

    private func pauseRecording() {
        Task { await recorder.pause() }
    }

    private func resumeRecording() {
        Task { await recorder.resume() }
    }

    private func deleteRecording() {
        recorder.cancel()
    }

    /// Let go, or Send: the transcript goes as the message, the recording with it. When the
    /// device heard no words, it shows as audio at once and the gateway transcribes it on the way
    /// (`ConversationModel.gatewayWords`, `docs/voice.md` §2).
    private func sendRecording() {
        #if DEBUG
        let sendGen = SendFrameTiming.beginVoiceInputIfStartingTurn(for: conversation)
        #endif
        Task {
            guard let recording = await recorder.finish() else {
                #if DEBUG
                SendFrameTiming.discard(generation: sendGen)
                #endif
                // Too short to be a message.
                showsHoldHint = true
                try? await Task.sleep(for: .seconds(2))
                showsHoldHint = false
                return
            }
            let transcript = recording.transcript
            if transcript.isEmpty, !conversation.usesGateway {
                #if DEBUG
                SendFrameTiming.discard(generation: sendGen)
                #endif
                try? FileManager.default.removeItem(at: recording.file)
                recordingFailure = .messageNoWords
                return
            }
            #if DEBUG
            SendFrameTiming.dispatching(generation: sendGen) { keepAndSend(recording) }
            if unkeptRecording != nil {
                SendFrameTiming.discard(generation: sendGen)
            } else {
                SendFrameTiming.confirmOrDiscard(generation: sendGen, conversation: conversation)
            }
            #else
            keepAndSend(recording)
            #endif
        }
    }

    /// Keeps the recording in the chat's store and sends it. When it can't be kept, the recording
    /// stays for Try Again (`docs/errors.md` §9.3, `voice.messageKeep`).
    private func keepAndSend(_ recording: VoiceRecorder.Recording) {
        do {
            let kept = try VoiceMessageStore.keep(recording.file, as: VoiceMessageFile.name())
            unkeptRecording = nil
            conversation.sendVoiceMessage(transcript: recording.transcript, recording: kept)
            sentVoiceMessages += 1
        } catch {
            unkeptRecording = recording
            recordingFailure = .messageKeep(error)
        }
    }

    /// Try Again on the voice message alert: keep the recording again, or start a new one
    /// hands-free, since no finger is holding the button.
    private func retryRecording(_ problem: Problem) {
        if problem.id == "voice.messageKeep", let recording = unkeptRecording {
            #if DEBUG
            let sendGen = SendFrameTiming.beginVoiceInputIfStartingTurn(for: conversation)
            SendFrameTiming.dispatching(generation: sendGen) { keepAndSend(recording) }
            if unkeptRecording != nil {
                SendFrameTiming.discard(generation: sendGen)
            } else {
                SendFrameTiming.confirmOrDiscard(generation: sendGen, conversation: conversation)
            }
            #else
            keepAndSend(recording)
            #endif
        } else {
            startRecording(locked: true)
        }
    }

    /// Keys the field passes up: Return chooses from an open menu or sends (hardware keyboards
    /// only; the on-screen return inserts a newline), arrows and Tab work the menu, Escape
    /// closes it or leaves command mode.
    private func handleKey(_ key: ComposerKey) -> Bool {
        switch key {
        case .send:
            if let choice = selectedSlashChoice {
                choose(choice)
                return true
            }
            guard sendWithReturn else { return false }
            if conversation.canSteerHelper || conversation.canSend || conversation.canAnswer || conversation.canSendFollowUp || conversation.canQueue || conversation.editingQueued != nil {
                #if DEBUG
                SendFrameTiming.performTextSend(in: conversation) { conversation.send() }
                #else
                conversation.send()
                #endif
            }
            return true
        case .commandSend:
            if let choice = selectedSlashChoice {
                choose(choice)
            } else if conversation.canSteerHelper || conversation.canSend || conversation.canAnswer || conversation.canSendFollowUp || conversation.canQueue || conversation.editingQueued != nil {
                #if DEBUG
                SendFrameTiming.performTextSend(in: conversation) { conversation.send() }
                #else
                conversation.send()
                #endif
            }
            return true
        case .newline:
            return false
        case .sendNext:
            // ⌥Return: Send Next while a turn runs; otherwise a new line.
            guard conversation.canSendFollowUp, conversation.availableFollowUpModes.contains(.sendNext) else { return false }
            conversation.sendFollowUp(.sendNext)
            return true
        case .modeMenu:
            // iPad ⌥Return: the send-mode menu while a turn runs; otherwise a new line.
            guard conversation.canSendFollowUp, conversation.availableFollowUpModes.count > 1 else { return false }
            conversation.showsFollowUpMenu = true
            return true
        case .redirect:
            // ⌘Return: Redirect while a turn runs (where the gateway can); otherwise Send.
            if conversation.canSendFollowUp, sendWithReturn, conversation.availableFollowUpModes.contains(.redirect) {
                conversation.sendFollowUp(.redirect)
            } else if conversation.canSteerHelper || conversation.canSend || conversation.canAnswer || conversation.canSendFollowUp || conversation.canQueue || conversation.editingQueued != nil {
                #if DEBUG
                SendFrameTiming.performTextSend(in: conversation) { conversation.send() }
                #else
                conversation.send()
                #endif
            }
            return true
        case .up:
            return moveSlashSelection(-1) == .handled
        case .down:
            return moveSlashSelection(1) == .handled
        case .tab:
            return completeSlashSelection() == .handled
        case .escape:
            if isModelPopoverOpen {
                setModelPopoverOpen(false)
                return true
            }
            if attachedMenuMode != nil {
                attachedMenuMode = nil
                showsAllSkills = false
                return true
            }
            if !slashSections.isEmpty, let query = field.query {
                dismissedQueryStart = query.range.location
                field.showsCapsule = false
                return true
            }
            if conversation.draftCommand != nil, conversation.draft.isEmpty {
                conversation.draftCommand = nil
                return true
            }
            // Escape cancels editing a queued message: it stays as it was (docs/follow-ups.md §4b).
            if conversation.editingQueued != nil {
                conversation.cancelEditingQueued()
                return true
            }
            return false
        }
    }

    private var attachMenu: some View {
        Menu {
            Section {
                Button("Photos", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
                    .disabled(!conversation.supportsImages)
                #if os(iOS)
                if DeviceCamera.isAvailable {
                    Button("Camera", systemImage: "camera") {
                        let access = AVCaptureDevice.authorizationStatus(for: .video)
                        if access == .denied || access == .restricted {
                            cameraRestricted = access == .restricted
                            showsCameraDenied = true
                        } else {
                            showsCamera = true
                        }
                    }
                    .disabled(!conversation.supportsImages)
                }
                #endif
            } header: {
                // Why they're greyed out (`docs/setup.md` §3).
                if !conversation.supportsImages { Text("This chat can't send pictures.") }
            }
            Button("Files", systemImage: "folder") { showsFileImporter = true }
            if !conversation.isBotChat, conversation.usesGateway {
                Button("File on Gateway…", systemImage: "externaldrive.connected.to.line.below") {
                    let draft = conversation.draft
                    conversation.draft = draft.isEmpty || draft.hasSuffix(" ") ? draft + "@" : draft + " @"
                    focused.wrappedValue = true
                }
            }
            if conversation.usesGateway || conversation.slashCatalog?.skills.isEmpty == false {
                Divider()
                if conversation.slashCatalog?.skills.isEmpty == false {
                    Button("Skills…", systemImage: "book.closed") {
                        showsAllSkills = true
                        attachedMenuMode = .skills
                        conversation.loadSlashCatalog()
                        focused.wrappedValue = true
                    }
                }
                Button("Commands…", systemImage: "slash.circle") {
                    attachedMenuMode = .commands
                    conversation.loadSlashCatalog()
                    focused.wrappedValue = true
                }
                Divider()
            }
            Button("Paste", systemImage: "doc.on.clipboard") {
                let data = Pasteboard.imageData()
                Task { await conversation.attachPicture(data) }
            }
            .disabled(!Pasteboard.hasImage || !conversation.supportsImages)
        } label: {
            Image(systemName: "plus")
                .composerGlyph(16)
                .foregroundStyle(Theme.primaryText)
                .composerButtonFrame()
                .overlay { Circle().strokeBorder(Theme.hairline) }
                .composerHitArea()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .composerHitAreaOutset()
        .help("Attach")
        .accessibilityLabel("Attach")
    }
}

extension ComposerSizing {
    /// The sizes for a text size: Large is step 0, each size above it one more (AX5 is 8).
    init(_ size: DynamicTypeSize) {
        let sizes = DynamicTypeSize.allCases
        let index = sizes.firstIndex(of: size) ?? 0
        self.init(step: index - (sizes.firstIndex(of: .large) ?? 0))
    }
}

extension EnvironmentValues {
    /// The composer's sizes at the current text size, set on its panel (docs/composer.md §1).
    @Entry var composerSizing = ComposerSizing.large
    /// Set only on the composer's chips, which then grow with its sizes up to AX1; chips anywhere
    /// else keep their own.
    @Entry var composerChipSizing: ComposerSizing?
}

extension View {
    /// The composer's chips stop growing at the first accessibility text size, so +, Dictate and
    /// the trailing button keep their room at every size; a long press shows a chip large
    /// (docs/composer.md §1).
    fileprivate func chipTypeSize() -> some View {
        dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// One of the composer's chips: its text stops at AX1 and its glyphs, tile and height follow
    /// the composer's sizes.
    fileprivate func composerChip() -> some View {
        modifier(ComposerChip())
    }

    /// A composer button's glyph at `size`, its size at Large, growing with its circle
    /// (docs/composer.md §1).
    func composerGlyph(_ size: CGFloat, weight: Font.Weight = .medium) -> some View {
        modifier(ComposerGlyph(size: size, weight: weight))
    }

    /// A composer button's circle: 36 pt at Large to 52 pt at AX5 (docs/composer.md §1).
    func composerButtonFrame() -> some View {
        modifier(ComposerButtonFrame())
    }

    /// The last thing in a composer button's label: the tap area reaches 44 pt around a smaller
    /// circle. The button itself then takes `composerHitAreaOutset()`, so the row keeps the
    /// circle's size. A content shape alone can't reach past a view's frame.
    func composerHitArea(around diameter: CGFloat? = nil) -> some View {
        modifier(ComposerHitArea(diameter: diameter, outset: false))
    }

    /// On a button whose label ends in `composerHitArea()`: gives the row back the circle's size.
    func composerHitAreaOutset(around diameter: CGFloat? = nil) -> some View {
        modifier(ComposerHitArea(diameter: diameter, outset: true))
    }
}

private struct ComposerChip: ViewModifier {
    @Environment(\.composerSizing) private var sizing

    func body(content: Content) -> some View {
        content
            .chipTypeSize()
            .environment(\.composerChipSizing, sizing)
    }
}

struct ComposerGlyph: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    @Environment(\.composerSizing) private var sizing

    func body(content: Content) -> some View {
        content.font(.system(size: sizing.glyph(size), weight: weight))
    }
}

struct ComposerButtonFrame: ViewModifier {
    @Environment(\.composerSizing) private var sizing

    func body(content: Content) -> some View {
        content
            .frame(width: sizing.buttonDiameter, height: sizing.buttonDiameter)
    }
}

private struct ComposerHitArea: ViewModifier {
    /// The circle's diameter, when it isn't a composer button's.
    let diameter: CGFloat?
    let outset: Bool
    @Environment(\.composerSizing) private var sizing

    func body(content: Content) -> some View {
        let margin = sizing.hitMargin(around: diameter ?? sizing.buttonDiameter)
        if outset {
            content.padding(-margin)
        } else {
            content.padding(margin).contentShape(Circle())
        }
    }
}

/// One of the chips that share a place: shown, or faded out and out of reach.
private struct ChipSlot: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .animation(.smooth(duration: 0.2)) {
                $0.opacity(isShown ? 1 : 0).scaleEffect(isShown ? 1 : 0.94, anchor: .leading)
            }
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

// MARK: - Trailing button

/// The one tinted control: Talk when there's nothing to send, Send with content (or a
/// follow-up while a turn runs), Stop while a turn runs and the field is empty.
private struct TrailingButton: View {
    let conversation: ConversationModel
    let isOffline: Bool
    var onVoiceMode: (() -> Void)?

    private enum Mode { case voice, send, stop }

    private var mode: Mode {
        // A note for a helper; with nothing typed, the button is what it'd be without one.
        if conversation.canSteerHelper { return .send }
        if conversation.isWorking {
            let hasContent = conversation.hasDraftText || !conversation.attachments.isEmpty || !conversation.files.isEmpty
            return hasContent || conversation.draftCommand != nil || conversation.editingQueued != nil ? .send : .stop
        }
        // A file alone is something to send too.
        if conversation.hasDraftText || !conversation.attachments.isEmpty || !conversation.files.isEmpty || !conversation.skills.isEmpty
            || conversation.draftCommand != nil || onVoiceMode == nil { return .send }
        // Stopped with messages waiting: Send sends the first.
        if conversation.canSendQueued || conversation.editingQueued != nil { return .send }
        return .voice
    }

    private var symbol: String {
        switch mode {
        case .stop: "stop.fill"
        case .send: "arrow.up"
        case .voice: "waveform"
        }
    }

    private var symbolSize: CGFloat {
        switch mode {
        case .stop: 12
        case .send: 16
        case .voice: 15
        }
    }

    private var isEnabled: Bool {
        switch mode {
        case .stop: return !conversation.isStopping
        case .send:
            if conversation.canSteerHelper { return true }
            // A command waits for its argument before Send turns on (`composerCommand`).
            if conversation.draftCommand != nil { return conversation.canSendCommand }
            if conversation.editingQueued != nil { return true }
            // Never dead: a turn that can't take it queues it (`ComposerSend`, docs/chat.md §4b).
            return conversation.canAnswer || conversation.canSendFollowUp || conversation.canQueue || conversation.canSend || conversation.canSendQueued
        // Talk needs the gateway there; a message waits for it.
        case .voice: return !isOffline
        }
    }

    /// What Send does while a turn runs or a question waits: "Send answer", "Send, Steer", or
    /// "Send, Send Next" behind a turn that can't take it.
    private var sendLabel: LocalizedStringKey {
        // A question on show takes what's typed as its answer (`docs/quick-actions.md` §1).
        if conversation.composerRoute.answers { return "Send answer" }
        return "Send, \(conversation.followUpMode.title)"
    }

    var body: some View {
        Button {
            switch mode {
            case .stop: conversation.stop()
            case .send:
                #if DEBUG
                SendFrameTiming.performTextSend(in: conversation) { conversation.send() }
                #else
                conversation.send()
                #endif
            case .voice: onVoiceMode?()
            }
        } label: {
            // Only the glyph and its tone animate: the button itself never eases from where it
            // was, which inside a composer that just grew would float it out of place. On macOS
            // the button shares the window's ViewGraph with the transcript, so running a 300ms
            // symbol/spring animation on send walked every row's DisplayList during the glide.
            #if os(macOS)
            Image(systemName: symbol)
                .composerGlyph(symbolSize, weight: .bold)
                .foregroundStyle(Theme.inkForeground)
                .composerButtonFrame()
                .background(Circle().fill(Theme.ink))
                .opacity(isEnabled ? 1 : 0.35)
                .composerHitArea()
            #else
            Image(systemName: symbol)
                .composerGlyph(symbolSize, weight: .bold)
                .contentTransition(.symbolEffect(.replace))
                .animation(Theme.snappy, value: mode)
                .foregroundStyle(Theme.inkForeground)
                .composerButtonFrame()
                .background(Circle().fill(Theme.ink))
                .animation(Theme.snappy) { $0.opacity(isEnabled ? 1 : 0.35) }
                .composerHitArea()
            #endif
        }
        .buttonStyle(PressableStyle())
        .composerHitAreaOutset()
        .disabled(!isEnabled)
        // While a turn runs ⌘Return redirects; the field handles it.
        .keyboardShortcut(mode == .send && !conversation.isWorking ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .accessibilityLabel(mode == .stop ? "Stop" : mode == .send ? (conversation.canSteerHelper ? "Send to helper" : conversation.composerRoute.answers || conversation.isWorking || conversation.canQueue ? sendLabel : "Send") : "Talk")
        .help(mode == .stop ? "Stop (⌘.)" : mode == .send ? "Send (⌘↩)" : "Talk (⌥⌘V)")
    }
}

// MARK: - Dictation row

/// While dictating, the controls row becomes Cancel, a live level meter, the elapsed time and Done.
private struct DictationRow: View {
    let dictation: DictationController
    let onCancel: () -> Void
    let onDone: () -> Void
    /// Another language was picked: dictation starts again in it.
    var onLanguage: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .composerGlyph(13, weight: .semibold)
                    .foregroundStyle(Theme.primaryText)
                    .composerButtonFrame()
                    .background(Theme.surfaceRaised, in: Circle())
                    .composerHitArea()
            }
            .buttonStyle(PressableStyle())
            .composerHitAreaOutset()
            .accessibilityLabel("Cancel dictation")
            if let progress = dictation.downloadProgress {
                // The speech model downloads once per language (`docs/voice.md` §5).
                VStack(alignment: .leading, spacing: 4) {
                    let language = dictation.locale ?? .current
                    Text("Downloading \(Locale.current.localizedString(forIdentifier: language.identifier) ?? "") for dictation · \(Int(progress * 100))%")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                    ProgressView(value: progress)
                        .tint(Theme.primaryText)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            } else if dictation.state == .preparing {
                Spinner()
                    .frame(maxWidth: .infinity)
            } else {
                LevelMeter(levels: dictation.levels)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .accessibilityLabel("Listening")
            }
            DictationLanguageMenu(onChange: onLanguage)
            if let started = dictation.startedAt {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(Duration.seconds(context.date.timeIntervalSince(started)).formatted(.time(pattern: .minuteSecond)))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Button(action: onDone) {
                Image(systemName: "checkmark")
                    .composerGlyph(15, weight: .bold)
                    .foregroundStyle(Theme.inkForeground)
                    .composerButtonFrame()
                    .background(Theme.ink, in: Circle())
                    .composerHitArea()
            }
            .buttonStyle(PressableStyle())
            .composerHitAreaOutset()
            .disabled(dictation.state != .listening)
            .accessibilityLabel("Done")
        }
    }
}

/// The voice message alert (`docs/errors.md` §9.3): its own modifier, so the composer's long
/// modifier chain stays within what the type checker can solve in time.
private struct VoiceMessageAlert: ViewModifier {
    @Binding var failure: Problem?
    let onRetry: (Problem) -> Void
    let onDismiss: () -> Void

    private var isPresented: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    func body(content: Content) -> some View {
        content.alert(failure?.headline ?? "", isPresented: isPresented, presenting: failure) { problem in
            if problem.actions.contains(.tryAgain) {
                Button("Try Again") { onRetry(problem) }
            }
            Button("OK", role: .cancel, action: onDismiss)
        } message: { problem in
            Text(Self.message(for: problem))
        }
    }

    /// The cause, the fix and the fallback, one after another.
    private static func message(for problem: Problem) -> String {
        var parts: [String] = []
        if let cause = problem.cause { parts.append(cause) }
        parts += problem.fix
        if let fallback = problem.fallback { parts.append(fallback) }
        return parts.joined(separator: " ")
    }
}

/// Dictation couldn't start or stopped with an error: what happened and why (`docs/errors.md`
/// §9.3), Try Again when trying again can help, and close.
private struct DictationFailureRow: View {
    let problem: Problem
    let onRetry: () -> Void
    let onDismiss: () -> Void

    @Environment(\.composerSizing) private var sizing

    /// The cause, or the fix when the row has no cause ("Talking is the input.").
    private var reason: String? {
        problem.cause ?? problem.fix.first
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .composerGlyph(13, weight: .semibold)
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(problem.headline)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                if let reason {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // A call holding the microphone won't let go on a retry; Talk is the input then.
            if problem.actions.contains(.tryAgain) {
                Button("Try Again", action: onRetry)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primaryText)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .composerGlyph(12, weight: .semibold)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: sizing.buttonDiameter - 4, height: sizing.buttonDiameter - 4)
                    .composerHitArea(around: sizing.buttonDiameter - 4)
            }
            .buttonStyle(PressableStyle())
            .composerHitAreaOutset(around: sizing.buttonDiameter - 4)
            .accessibilityLabel("Close")
        }
        .frame(minHeight: sizing.buttonDiameter)
    }
}

/// Bars that follow the microphone level, newest on the right.
private struct LevelMeter: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                Capsule()
                    .fill(index >= levels.count - 7 ? Theme.tertiaryText : Theme.primaryText)
                    .frame(width: 3, height: max(4, CGFloat(level) * 24))
            }
        }
        .animation(.linear(duration: 0.05), value: levels)
    }
}

// MARK: - Files

/// File and PDF chips (`composerFiles`): the name with a remove button.
private struct FileChips: View {
    @Binding var files: [FileAttachment]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(files) { file in
                HStack(spacing: 5) {
                    Image(systemName: file.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text(file.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        files.removeAll { $0.id == file.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(file.name)")
                }
                .padding(.leading, 9)
                .padding(.trailing, 6)
                .frame(height: 26)
                .frame(maxWidth: 220)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline))
            }
        }
    }
}

// MARK: - Wave 1B · Skill tray chips, caret arrival cue, and inline notices

private struct SkillArrivalBadgeState: Equatable {
    var cue: SkillArrivalCue
    var rect: CGRect?
}

/// Brief 240 ms caret confirmation badge (`blocks/polish-composer.elyx` `skillArrivalCue`):
/// shows the picked `/skill` moved cleanly to the whole-message tray above.
private struct SkillArrivalCueBadge: View {
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "book.closed")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.inkForeground)
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.inkForeground)
                .lineLimit(1)
            Image(systemName: "arrow.up")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.inkForegroundSecondary)
        }
        .padding(.leading, 7)
        .padding(.trailing, 8)
        .frame(height: 24)
        .background(Theme.ink, in: Capsule())
        .accessibilityIdentifier("composer.skillArrivalCue")
    }
}

/// One chip in the composer's whole-message skill tray (`blocks/polish-composer.elyx`
/// `skillChipArrived`, `screens/iphone/polish-skills-caret-ax5.elyx`): reserves a non-overlapping
/// 44 × 44 pt remove target on all platforms, caps at 44 pt at AX5, and flashes a 1.5 pt ink
/// arrival border for 400 ms on landing.
private struct ComposerSkillChip: View {
    let name: String
    var isArrived: Bool
    var isAccessibilitySize: Bool
    let onRemove: () -> Void

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var effectiveScale: CGFloat {
        isAccessibilitySize ? 1 : min(scale, 1.3)
    }

    private var chipHeight: CGFloat {
        isAccessibilitySize ? 44 : 28 * effectiveScale
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: isAccessibilitySize ? 6 : 4) {
                Image(systemName: "book.closed")
                    .font(.system(size: isAccessibilitySize ? 18 : 11 * effectiveScale, weight: .medium))
                    .frame(width: isAccessibilitySize ? 18 : 12 * effectiveScale, height: isAccessibilitySize ? 18 : 12 * effectiveScale)
                Text(verbatim: name)
                    .font(isAccessibilitySize ? .system(size: 20, weight: .semibold) : .caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, isAccessibilitySize ? 12 : 10 * effectiveScale)
            .padding(.trailing, 2)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: isAccessibilitySize ? 22 : 14 * effectiveScale))
                    .foregroundStyle(isAccessibilitySize ? Theme.secondaryText : Theme.placeholderText)
                    .frame(width: ComposerSizing.minimumHitTarget, height: ComposerSizing.minimumHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name)")
            .accessibilityIdentifier("composer.skillChip.remove.\(name)")
        }
        .foregroundStyle(Theme.primaryText)
        .background {
            Capsule()
                .fill(Theme.surfaceRaised)
                .frame(height: chipHeight)
        }
        .overlay {
            if isArrived {
                Capsule()
                    .strokeBorder(Theme.ink, lineWidth: 1.5)
                    .frame(height: chipHeight)
            }
        }
        .frame(minHeight: ComposerSizing.minimumHitTarget)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.skillChip.\(name)")
    }
}

/// Quiet one-line feedback notice between the whole-message skill tray and the input
/// (`blocks/polish-composer.elyx` `skillTrayNotice`, `skillTrayNoticeLimit`, `skillTrayNoticeFollowUp`).
private struct SkillTrayNoticeRow: View {
    let notice: SkillTrayNotice

    private var fillColor: Color {
        notice.tone == .caution ? Theme.cautionTint : Theme.surface
    }

    private var symbolColor: Color {
        switch notice.kind {
        case .limitReached, .unavailable: Theme.caution
        case .followUpSendNext: Theme.ink
        case .duplicate: Theme.secondaryText
        }
    }

    private var textColor: Color {
        switch notice.kind {
        case .limitReached, .unavailable, .followUpSendNext: Theme.primaryText
        case .duplicate: Theme.secondaryText
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: notice.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(symbolColor)
            Text(notice.message)
                .font(.caption.weight(.medium))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(fillColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if notice.tone == .caution {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.caution, lineWidth: 0.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("composer.skillTrayNotice")
    }
}

// MARK: - Attachments

struct AttachmentStrip: View {
    @Binding var attachments: [ImageAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
                    Image(platformImage: attachment.preview)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel("Attached image \(index + 1) of \(attachments.count)")
                        .overlay(alignment: .topTrailing) {
                            Button {
                                withAnimation(Theme.spring) {
                                    attachments.removeAll { $0.id == attachment.id }
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 20, height: 20)
                                    .background(.black.opacity(0.7), in: Circle())
                                    .padding(4)
                                    // A 40pt target in the corner; the badge stays small.
                                    .frame(width: 40, height: 40, alignment: .topTrailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove image \(index + 1)")
                        }
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
    }
}

/// Loads dropped items from item providers into a chat: pictures as pictures, files through the
/// same rules as picking them. What can't be attached is said in the "Can't Attach" alert
/// (`docs/errors.md` §10.1 `file.dropRefused`).
nonisolated enum AttachmentLoader {
    static func load(_ providers: [NSItemProvider], into conversation: ConversationModel) {
        for provider in providers {
            let name = provider.suggestedName
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, error in
                    Task { @MainActor in
                        if let url {
                            await conversation.attachFiles([url])
                        } else {
                            conversation.attachProblems.append(.attachPickFailed(error))
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    Task { @MainActor in await conversation.attachPicture(data, name: name) }
                }
            }
        }
    }
}

#if os(iOS)
/// The system camera, for snapping a photo to send.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                let onCapture = parent.onCapture
                Task { @MainActor in
                    // Encoded off the main thread, so the camera's dismissal doesn't hitch.
                    let data = await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.9) }.value
                    if let data { onCapture(data) }
                }
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif

/// When the "/" menu's catalog is asked for again: the chat starting to use the gateway protocol,
/// or its connection coming up.
private struct CatalogTrigger: Hashable {
    var gateway: UUID
    var usesGateway: Bool
    var connected: Bool
}

// MARK: - The fold

extension EnvironmentValues {
    /// How far a screen's bottom bar stands in from each side to clear the iPhone Duo's fold
    /// (`docs/composer.md` §1), for what floats over the bar's content and moves with it (a chat's
    /// jump pill). Zero everywhere else.
    @Entry var foldBarInsets = FoldLayout.BarInsets.zero
}

extension View {
    /// A screen's bottom bar (the composer, or a page's actions) in a `safeAreaBar`, clear of the
    /// iPhone Duo's fold (`docs/composer.md` §1, `FoldLayout`): in book it moves into one half,
    /// and in tabletop it stays below the fold and the composer's menus stop at it. `ceiling` is
    /// where the top bar ends, passed on as `composerCeiling`. Before iOS 27.1, on a Duo held
    /// flat, and everywhere else, the bar spans the screen as it always has. The fold moves the
    /// bar without animation: the hinge drives no layout.
    func bottomBarClearOfFold<Bar: View>(ceiling: CGFloat? = nil, @ViewBuilder _ bar: () -> Bar) -> some View {
        modifier(FoldClearBottomBar(ceiling: ceiling, bar: bar()))
    }

    /// Moves what floats over a screen's content (a chat's jump pill) into the same half as the
    /// bottom bar beside the iPhone Duo's fold. It reads `foldBarInsets` where it is applied,
    /// inside the screen's content, because the screen's own `@Environment` sits above
    /// `bottomBarClearOfFold` and never sees the value it sets.
    func clearOfFold() -> some View {
        modifier(FoldClearFloat())
    }
}

private struct FoldClearFloat: ViewModifier {
    @Environment(\.foldBarInsets) private var insets

    func body(content: Content) -> some View {
        content
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
    }
}

private struct FoldClearBottomBar<Bar: View>: ViewModifier {
    let ceiling: CGFloat?
    let bar: Bar

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            content.modifier(FoldReadingBottomBar(ceiling: ceiling, bar: bar))
        } else {
            content.safeAreaBar(edge: .bottom) { bar.modifier(MeasuredBar(ceiling: ceiling)) }
        }
        #else
        content.safeAreaBar(edge: .bottom) { bar.modifier(MeasuredBar(ceiling: ceiling)) }
        #endif
    }
}

/// Tells the bar's content where the top bar ends (`composerCeiling`) and how much height is left
/// over the keyboard (`bottomBarLevel`, `bottomBarCap`). The bar's bottom edge is kept out of any
/// view's state and only those two are, so a keyboard moving under a finger redraws nothing until
/// one of them changes.
private struct MeasuredBar: ViewModifier {
    let ceiling: CGFloat?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edge = Edge()
    @State private var level = ChatBarRoom.Level.full
    @State private var cap: CGFloat?

    private final class Edge { var bottom: CGFloat? }

    func body(content: Content) -> some View {
        content
            .environment(\.composerCeiling, ceiling)
            .environment(\.bottomBarLevel, level)
            .environment(\.bottomBarCap, cap)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY.rounded() } action: { bottom in
                edge.bottom = bottom
                update()
            }
            .onChange(of: ceiling) { update() }
            .onChange(of: typeSize) { update() }
    }

    private func update() {
        let level = ChatBarRoom.level(ceiling: ceiling, bottom: edge.bottom, accessibilitySize: typeSize.isAccessibilitySize)
        let cap = ChatBarRoom.cap(ceiling: ceiling, bottom: edge.bottom, level: level)
        guard level != self.level || cap != self.cap else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
            self.level = level
            self.cap = cap
        }
    }
}

#if os(iOS)
/// What the fold asks of the screen's bottom bar, as last measured. Only these are kept, so a
/// screen without a fold (or a keyboard resizing it) never redraws the bar.
private nonisolated struct FoldReading: Equatable, Sendable {
    var insets = FoldLayout.BarInsets.zero
    /// The fold's lower edge in the window's coordinates, where it runs across the screen.
    var ceiling: CGFloat?
}

@available(iOS 27.1, *)
private struct FoldReadingBottomBar<Bar: View>: ViewModifier {
    let ceiling: CGFloat?
    let bar: Bar
    @State private var reading = FoldReading()

    /// The top bar's edge, or the fold's lower edge where it runs across the screen below it.
    private var menuCeiling: CGFloat? {
        guard let fold = reading.ceiling else { return ceiling }
        return max(ceiling ?? fold, fold)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.foldBarInsets, reading.insets)
            .safeAreaBar(edge: .bottom) {
                bar
                    .modifier(MeasuredBar(ceiling: menuCeiling))
                    .padding(.leading, reading.insets.leading)
                    .padding(.trailing, reading.insets.trailing)
            }
            // The whole screen is measured, not the bar: only regions that overlap the measured
            // view come back, and the bar itself moves out of the fold's way.
            .onGeometryChange(for: FoldReading.self) { proxy in
                let divisions = proxy.reservedRegions(kind: .division).map(\.frame)
                let layout = FoldLayout(size: proxy.size, divisions: divisions)
                return FoldReading(
                    insets: layout.barInsets,
                    ceiling: layout.barCeiling.map { (proxy.frame(in: .global).minY + $0).rounded() }
                )
            } action: { newReading in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { reading = newReading }
            }
    }
}
#endif

#if DEBUG
/// Coordinates anonymous `FrameMonitor.shared` send-latency milestones across `ComposerView` and
/// `TranscriptView` under `-HERMES_FRAME_LOG YES`.
///
/// - Zero overhead when `-HERMES_FRAME_LOG` is off (cached static flag checked before any work).
/// - Every composer send owns a globally monotonic generation so late callbacks from an earlier
///   chat or window can never record milestones against a newer active send.
/// - Transcript acceptance consumes a pending composer input at most once for its exact
///   `(conversation, turnID)` pair and never fabricates synthetic `send.input` samples.
@MainActor
enum SendFrameTiming {
    static let enabled = UserDefaults.standard.bool(forKey: "HERMES_FRAME_LOG")

    private struct Pending {
        let generation: UInt64
        weak var conversation: ConversationModel?
        let sentTurnsBefore: Int
        var turnID: String?
        /// True while the composer's own synchronous send dispatch (`conversation.send()` /
        /// `keepAndSend`) is on the call stack, so a synchronous AppKit/SwiftUI `.onChange` flush
        /// during `action()` can claim acceptance before `confirmOrDiscard` runs.
        var dispatching = false
        var accepted = false
    }

    private static var activeGeneration: UInt64 = 0
    private static var pending: Pending?

    static func performTextSend(in conversation: ConversationModel, action: () -> Void) {
        guard enabled, canStartTextTurnNow(conversation) else {
            action()
            return
        }
        let gen = beginInput(for: conversation, dispatching: true)
        action()
        confirmOrDiscard(generation: gen, conversation: conversation)
    }

    static func beginVoiceInputIfStartingTurn(for conversation: ConversationModel) -> UInt64? {
        guard enabled else { return nil }
        guard !conversation.isWorking,
              !conversation.isFinishing,
              !conversation.isBotTurnOpen,
              !conversation.waitsForChat
        else { return nil }
        return beginInput(for: conversation, dispatching: false)
    }

    static func dispatching(generation gen: UInt64?, action: () -> Void) {
        guard enabled, let gen, var current = pending, current.generation == gen else {
            action()
            return
        }
        current.dispatching = true
        pending = current
        defer {
            if var after = pending, after.generation == gen {
                after.dispatching = false
                pending = after
            }
        }
        action()
    }

    static func confirmOrDiscard(generation gen: UInt64?, conversation: ConversationModel) {
        guard enabled, let gen, var current = pending, current.generation == gen else { return }
        current.dispatching = false
        if current.accepted {
            pending = current
            return
        }
        if current.conversation === conversation,
           conversation.sentTurns > current.sentTurnsBefore,
           let turnID = conversation.liveTurnID {
            current.turnID = turnID
            pending = current
        } else {
            pending = nil
            _ = nextGeneration()
            FrameMonitor.shared.cancelSend(generation: gen)
        }
    }

    static func discard(generation gen: UInt64?) {
        guard enabled, let gen, let current = pending, current.generation == gen, !current.accepted else { return }
        pending = nil
        _ = nextGeneration()
        FrameMonitor.shared.cancelSend(generation: gen)
    }

    static func claimAcceptance(for conversation: ConversationModel) -> (generation: UInt64, turnID: String)? {
        guard enabled,
              var current = pending,
              !current.accepted,
              current.generation == activeGeneration,
              current.conversation === conversation,
              conversation.sentTurns > current.sentTurnsBefore,
              let liveTurnID = conversation.liveTurnID
        else { return nil }
        if let turnID = current.turnID {
            guard turnID == liveTurnID else { return nil }
        } else if current.dispatching {
            current.turnID = liveTurnID
        } else {
            return nil
        }
        current.accepted = true
        pending = current
        FrameMonitor.shared.recordSendPhase(.accepted, generation: current.generation)
        return (current.generation, liveTurnID)
    }

    static func isCurrent(_ generation: UInt64) -> Bool {
        enabled && generation != 0 && generation == activeGeneration
    }

    static func recordPhase(_ phase: FramePacingStats.SendPhase, generation: UInt64) {
        guard isCurrent(generation) else { return }
        FrameMonitor.shared.recordSendPhase(phase, generation: generation)
    }

    private static func nextGeneration() -> UInt64 {
        activeGeneration &+= 1
        if activeGeneration == 0 { activeGeneration = 1 }
        return activeGeneration
    }

    private static func beginInput(for conversation: ConversationModel, dispatching: Bool) -> UInt64 {
        let gen = nextGeneration()
        pending = Pending(
            generation: gen,
            conversation: conversation,
            sentTurnsBefore: conversation.sentTurns,
            turnID: nil,
            dispatching: dispatching
        )
        FrameMonitor.shared.beginSendTiming(generation: gen)
        return gen
    }

    private static func canStartTextTurnNow(_ conversation: ConversationModel) -> Bool {
        guard !conversation.canSteerHelper,
              conversation.draftCommand == nil,
              conversation.editingQueued == nil,
              !conversation.canAnswer,
              !conversation.canSendFollowUp,
              !(conversation.editing != nil && !conversation.isWorking)
        else { return false }
        if conversation.canSendQueued {
            return !conversation.isWorking && !conversation.isFinishing && !conversation.isBotTurnOpen
        }
        guard !conversation.canQueue, !conversation.waitsForChat, conversation.canSend else {
            return false
        }
        let parts = conversation.draftParts
        if parts.skills.isEmpty, parts.references.isEmpty,
           conversation.attachments.isEmpty, conversation.files.isEmpty,
           SlashCommands.parse(parts.body) != nil {
            let isSkillShortcut = conversation.slashCatalog.map { catalog in
                catalog.isLoaded && conversation.usesGateway
                    && !SlashCommands.leadingSkills(in: parts.body, skills: catalog.skillNames).skills.isEmpty
            } ?? false
            if !isSkillShortcut { return false }
        }
        return true
    }
}
#endif
