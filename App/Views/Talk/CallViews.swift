import HermesKit
import SwiftUI

/// Talk minimised (`callPill`): a glass pill at the top of the chat while you read or type. The
/// ring is the Bot's colour; tap to open the call again; Mute; End.
struct CallPill: View {
    let session: any TalkDisplay

    var body: some View {
        HStack(spacing: 10) {
            Button {
                TalkCenter.shared.show()
            } label: {
                HStack(spacing: 10) {
                    BotFace(appearance: session.figureAppearance, size: 24, mood: session.phase == .working ? .working : .listening, dots: true)
                        .frame(width: 36, height: 36)
                        .overlay(Circle().strokeBorder(session.figureAppearance.color.opacity(0.5), lineWidth: 2))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Talking with \(session.speakerName)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(1)
                        HStack(spacing: 0) {
                            if let started = session.startedAt {
                                Text(timerInterval: started...Date.distantFuture, countsDown: false)
                                    .monospacedDigit()
                            }
                            if session.isMuted { Text(" · Muted") }
                        }
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    PillWave(session: session)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Talking with \(session.speakerName), \(session.status)")
            .accessibilityHint("Opens the call")
            Button(action: session.toggleMute) {
                Image(systemName: session.isMuted ? "mic.slash.fill" : "mic")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(session.isMuted ? Theme.inkForeground : Theme.primaryText)
                    .frame(width: 34, height: 34)
                    .background(session.isMuted ? Theme.ink : Theme.controlFill, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(session.isMuted ? "Unmute" : "Mute")
            Button(action: TalkCenter.shared.end) {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Theme.danger, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("End call")
        }
        .padding(.leading, 10)
        .padding(.trailing, 11)
        .frame(height: 56)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Seven bars that follow the call's sound, newest level in the middle.
/// Isolates audio-level observation from `CallPill` and scales fixed-size capsules on the GPU
/// (`scaleEffect(y:)`) instead of re-laying out and re-rasterizing paths at 60 Hz.
private struct PillWave: View {
    let session: any TalkDisplay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let shape: [CGFloat] = [0.35, 0.85, 0.75, 0.3, 0.5, 0.85, 0.35]

    private var level: Float {
        session.phase == .speaking ? session.outputLevel : session.inputLevel
    }

    var body: some View {
        let level = level
        let factor: CGFloat = reduceMotion ? 0.7 : CGFloat(0.4 + 0.6 * level)
        HStack(spacing: 2) {
            ForEach(Array(Self.shape.enumerated()), id: \.offset) { _, height in
                let base = 18 * height
                let scale = max(4 / base, factor)
                Capsule()
                    .fill(Theme.primaryText)
                    .frame(width: 3, height: base)
                    .scaleEffect(y: scale, anchor: .center)
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }
}

/// After a call (`callSummary`, `callSummaryEnded`, `docs/voice.md` §4.3d): the spoken turns fold
/// into one card. Its head names the call, its length and the engine it ran on; the body has what
/// was done and the facts; Transcript opens the call's lines in place (`callTranscriptCard`), with
/// the work Hermes did between them; Talk Again (or Call Again when the live service ended it).
struct CallSummaryCard: View {
    let record: CallRecord
    @Binding var showsTurns: Bool
    let onTalkAgain: () -> Void
    /// A step row in the open transcript was tapped: show that turn in the chat.
    var onOpenTurn: ((String) -> Void)? = nil

    @State private var showsAllLines = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The lines this device kept; empty on another device or for older calls.
    private var lines: [CallLine] { record.lines ?? [] }
    private var canOpen: Bool { record.turns > 0 || !lines.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            head
            if let endReason = record.endReason {
                Text(endReason.message)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let summary = record.summary {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if record.summaryByDevice {
                        Text("Summary by Apple Intelligence")
                            .font(.caption2)
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
            }
            if record.turns > 0 {
                FlowLayout(spacing: 6) {
                    Chip(text: record.turns == 1 ? String(localized: "1 turn") : String(localized: "\(record.turns) turns"))
                    if record.approvals > 0 {
                        Chip(text: record.approvals == 1 ? String(localized: "1 approval") : String(localized: "\(record.approvals) approvals"))
                    }
                    if record.steps > 0 {
                        Chip(text: record.steps == 1 ? String(localized: "1 step") : String(localized: "\(record.steps) steps"))
                    }
                }
            }
            if showsTurns && canOpen {
                transcript
            }
            actions
        }
        .padding(14)
        .frame(maxWidth: 460, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        #if os(macOS)
        .contextMenu {
            if !lines.isEmpty {
                Button("Copy Transcript", systemImage: "doc.on.doc") {
                    Pasteboard.copy(CallTranscript.text(lines, speaker: record.title))
                }
            }
            if let summary = record.summary {
                Button("Copy Summary", systemImage: "doc.on.doc") { Pasteboard.copy(summary) }
            }
            Button(record.endReason == nil ? "Talk Again" : "Call Again", systemImage: "waveform", action: onTalkAgain)
        }
        #endif
    }

    // MARK: Head

    private var head: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.inkForeground)
                .frame(width: 36, height: 36)
                .background(Theme.ink, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Talk with \(record.title)")
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                if typeSize.isAccessibilitySize {
                    metaText
                    EngineTag(text: engine)
                } else {
                    // Side by side while both fit; a long tag ("GPT-Live → Hermes Voice") goes
                    // under the time rather than cutting it.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            metaText
                            EngineTag(text: engine)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            metaText
                            EngineTag(text: engine)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenHead)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if canOpen {
                Button(action: toggle) {
                    Image(systemName: showsTurns ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsTurns ? "Hide Transcript" : "Transcript")
            }
        }
    }

    private var metaText: some View {
        Text(meta)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(Theme.secondaryText)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
    }

    private var engine: String {
        CallTranscript.engineTag(started: record.startedEngineTitle, ended: record.engineTitle)
    }

    /// "6 min 12 s · 09:41–09:47"; a call its service ended reads its length alone, since the
    /// engine tag beside it already names the engine (§4.3d).
    private var meta: String {
        let length = CallTranscript.length(record.duration)
        guard record.endReason == nil else { return length }
        let start = record.startedAt.formatted(date: .omitted, time: .shortened)
        let end = record.endedAt.formatted(date: .omitted, time: .shortened)
        // A call inside one minute reads its start alone, never "09:41–09:41".
        return start == end ? "\(length) · \(start)" : "\(length) · \(start)–\(end)"
    }

    /// "Call with Hermes, 6 minutes 12 seconds, GPT-Live".
    private var spokenHead: String {
        let length = Duration.seconds(record.duration.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
        return String(localized: "Call with \(record.title), \(length), \(engine)")
    }

    // MARK: Transcript

    @ViewBuilder
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
                .accessibilityHidden(true)
            if lines.isEmpty {
                // The turns themselves show in the chat around the card; the words stay on the
                // device that made the call.
                Text("The full transcript is on the device that made the call.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let preview = CallTranscript.preview(lines, showsAll: showsAllLines)
                ForEach(preview.lines) { line in
                    if let work = line.work {
                        TranscriptStepRow(work: work, background: Theme.canvas, font: .subheadline.weight(.semibold)) {
                            onOpenTurn?(line.id)
                        }
                        .disabled(onOpenTurn == nil)
                    }
                    if !line.text.isEmpty {
                        CallTranscriptLine(isUser: line.isUser, who: line.isUser ? String(localized: "You") : record.title,
                                           when: line.offset.map(CallTranscript.time), settled: line.text, unsettled: "",
                                           font: .subheadline)
                    }
                }
                if preview.hidden > 0 {
                    Button {
                        withAnimation(reduceMotion ? nil : Theme.snappy) { showsAllLines = true }
                    } label: {
                        Label("Show all \(lines.count) lines", systemImage: "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .labelStyle(TrailingIconLabel())
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .textSelection(.enabled)
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 8) {
            if canOpen {
                Button(action: toggle) {
                    Text(showsTurns ? "Hide Transcript" : "Transcript")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Theme.controlFill, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
            Button(action: onTalkAgain) {
                Label(record.endReason == nil ? "Talk Again" : "Call Again", systemImage: "waveform")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .inkFilledButton()
        }
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : Theme.snappy) {
            showsTurns.toggle()
            if !showsTurns { showsAllLines = false }
        }
    }

    private struct Chip: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.controlFill, in: Capsule())
        }
    }

    /// The engine the call ran on (`callEngineTag`): a live call and a Hermes Voice one read apart.
    private struct EngineTag: View {
        let text: String
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                Text(text)
                    .lineLimit(1)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Theme.canvas, in: shape)
            .overlay {
                if contrast == .increased { shape.strokeBorder(Theme.separator, lineWidth: 1) }
            }
            .fixedSize()
        }
    }

    /// "Show all 18 lines ⌄": the words first, the chevron after them.
    private struct TrailingIconLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.title
                configuration.icon.font(.caption.weight(.semibold))
            }
        }
    }
}

/// Where the call shows (`docs/voice.md` §4.5): a floating panel where the window is regular-width
/// and wider than tall (iPad landscape, the iPhone Duo's inner display on its side), full screen
/// everywhere else. Decided by the window's size (`WindowLayout.talkArrangement`), never the
/// device. On the Mac the call has its own window (`TalkWindow`).
struct TalkPresentation: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var size = CGSize.zero
    private var center: TalkCenter { .shared }
    /// A call, or one waiting to start.
    private var hasCall: Bool { center.session != nil || center.pendingCall != nil }

    func body(content: Content) -> some View {
        #if os(iOS)
        let usesPanel = WindowLayout.talkArrangement(
            width: size.width, height: size.height,
            isRegularWidth: sizeClass == .regular, isCompactHeight: heightClass == .compact
        ) == .panel
        content
            // Read only for whether the window is wider than tall, so it moves in 32 pt steps but
            // at once when it turns: every point of a resize redrew the screen under the call.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                if LayoutBucket.moves(size, to: new, step: 32) { size = new }
            }
            .onAppear {
                center.usesPanelPresentation = usesPanel
                if !(usesPanel && hasCall && center.isExpanded) { center.panelFrameInGlobal = nil }
            }
            .onChange(of: usesPanel) { _, value in
                center.usesPanelPresentation = value
                if !(value && hasCall && center.isExpanded) { center.panelFrameInGlobal = nil }
            }
            .onChange(of: hasCall && center.isExpanded) { _, shown in
                if !(usesPanel && shown) { center.panelFrameInGlobal = nil }
            }
            .overlay(alignment: .topTrailing) {
                if usesPanel, hasCall, center.isExpanded {
                    ZStack {
                        if let session = center.session {
                            TalkPanel(session: session)
                        } else if let call = center.pendingCall {
                            // A call from outside the app that waits to start (`talkWaiting`).
                            PendingCallPanel(call: call)
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        center.panelFrameInGlobal = frame.isEmpty ? nil : frame
                    }
                    .onDisappear { center.panelFrameInGlobal = nil }
                    .padding(.top, 88)
                    .padding(.trailing, 24)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { !usesPanel && hasCall && center.isExpanded },
                set: { if !$0 { center.isExpanded = false } }
            )) {
                Group {
                    if let session = center.session {
                        TalkScreen(session: session)
                    } else if let call = center.pendingCall {
                        PendingCallScreen(call: call)
                    }
                }
                .coverContainer()
            }
            .animation(.snappy(duration: 0.22), value: !hasCall || !center.isExpanded)
            .modifier(PendingCallAnnouncer())
        #else
        content
            .modifier(PendingCallAnnouncer())
            .modifier(TalkWindowRegistration())
        #endif
    }
}

#if os(macOS)
/// The Mac's call window (`macTalk`): small, floating over every app and on every Space, up
/// while the call is and not minimised (`TalkWindowDriver`). Space mutes while it's focused.
struct TalkWindowContent: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    private var center: TalkCenter { .shared }

    var body: some View {
        Group {
            if let session = center.session {
                TalkPanel(session: session)
                    .padding(8)
            } else if let call = center.pendingCall {
                PendingCallPanel(call: call)
                    .padding(8)
            } else {
                Text("No call")
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 240, height: 120)
            }
        }
        .fixedSize()
        .background(CallWindowProbe())
        .onAppear { TalkWindowDriver.shared.register(openWindow, dismissWindow) }
    }
}

/// Lets the driver open and close the call's window from any window of the app, the welcome
/// window included, so a call started from outside the app (Shortcuts, Hey Hermes) always shows.
struct TalkWindowRegistration: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content.onAppear { TalkWindowDriver.shared.register(openWindow, dismissWindow) }
    }
}

/// Keeps the call on screen on the Mac (`docs/voice.md` §4.5): it runs `CallWindowPlan` against
/// the call's window, the chats windows that show the pill and `TalkCenter`, so a live call always
/// shows in its window, the pill or the Dock, wherever it was started from.
@MainActor
@Observable
final class TalkWindowDriver {
    static let shared = TalkWindowDriver()

    private(set) var plan = CallWindowPlan()

    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private var dismissWindow: DismissWindowAction?
    @ObservationIgnored private(set) weak var callWindow: NSWindow?
    /// The app is closing the call's window, so its close isn't the person's.
    @ObservationIgnored private var closingByApp = false
    /// The chats windows showing the pill, by the probe that saw each one.
    @ObservationIgnored private var hosts: [UUID: WeakWindow] = [:]
    @ObservationIgnored private var hostLoss: Task<Void, Never>?
    @ObservationIgnored private var mainWait: Task<Void, Never>?
    @ObservationIgnored private var showRequests = 0
    /// The call's window was asked for: it comes to the front once it's up.
    @ObservationIgnored private var bringsWindowForward = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var isWatching = false

    private struct WeakWindow {
        weak var window: NSWindow?
    }

    private init() {}

    /// Starts watching on first use; every window that can open the call's window registers how.
    func register(_ openWindow: OpenWindowAction, _ dismissWindow: DismissWindowAction) {
        self.openWindow = openWindow
        self.dismissWindow = dismissWindow
        guard !isWatching else { return }
        isWatching = true
        let center = NotificationCenter.default
        for (name, hidden) in [(NSApplication.didHideNotification, true), (NSApplication.didUnhideNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.appHiddenChanged(hidden)) }
            })
        }
        // Any window that comes and goes can be a chats window showing the pill.
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A closing window is still visible while it says so.
                Task { @MainActor in self?.hostsChanged() }
            })
        }
        watch()
        run(plan.settle())
    }

    /// The call's window is up: it follows the person across Spaces and over full-screen apps.
    func callWindowOpened(_ window: NSWindow) {
        callWindow = window
        closingByApp = false
        window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
        if bringsWindowForward {
            bringsWindowForward = false
            window.orderFrontRegardless()
        }
        send(.windowOpened)
    }

    /// The call's window was ordered in or became key. SwiftUI reopens a closed window without its
    /// views moving again, so this is how its coming back (the Window menu, say) shows.
    func callWindowMayHaveAppeared(_ window: NSWindow) {
        guard window.isVisible, !window.isMiniaturized else { return }
        // Show Call already counts the window as up, so a reopen it asked for comes forward here.
        if bringsWindowForward {
            bringsWindowForward = false
            window.orderFrontRegardless()
        }
        guard plan.window != .onScreen else { return }
        callWindowOpened(window)
    }

    func callWindowClosing(_ window: NSWindow) {
        guard window === callWindow else { return }
        let byPerson = !closingByApp
        closingByApp = false
        send(.windowClosed(byPerson: byPerson))
    }

    func callWindowMiniaturized(_ miniaturized: Bool) {
        send(miniaturized ? .windowMiniaturized : .windowDeminiaturized)
    }

    /// A chats window that shows the pill came or went. Each probe changes only its own entry, so
    /// a remounted window's old and new probes can report in any order.
    func hostMoved(_ probe: UUID, to window: NSWindow?) {
        hosts[probe] = window.map { WeakWindow(window: $0) }
        hostsChanged()
    }

    private func hostsChanged() {
        hosts = hosts.filter { $0.value.window != nil }
        let onScreen = hosts.values.contains { $0.window.map { $0.isVisible && !$0.isMiniaturized } ?? false }
        hostLoss?.cancel()
        if onScreen || !plan.pillHostOnScreen {
            send(.pillHostChanged(onScreen))
            return
        }
        // Switching chats or gateways remounts the chats window's views for a moment: only a loss
        // that lasts brings the call back to its window.
        hostLoss = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.send(.pillHostChanged(false))
        }
    }

    /// Follows `TalkCenter`: the call, whether it's minimised, and requests to show it.
    private func watch() {
        let center = TalkCenter.shared
        let state = withObservationTracking {
            (center.session != nil || center.pendingCall != nil, center.isExpanded, center.showRequests)
        } onChange: { [weak self] in
            // Called before the change lands, once for everything changed in one go.
            Task { @MainActor in self?.watch() }
        }
        // Both at once: `end()` drops the call and expands it for next time in one turn.
        var effects = plan.handle(.centerChanged(hasCall: state.0, isExpanded: state.1))
        if state.2 != showRequests {
            showRequests = state.2
            effects += plan.handle(.showRequested)
        }
        run(effects)
    }

    private func send(_ event: CallWindowPlan.Event) {
        run(plan.handle(event))
    }

    private func run(_ effects: [CallWindowPlan.Effect]) {
        var shown = false
        for effect in effects {
            switch effect {
            case .showWindow:
                // Once per change: a new call both starts and asks to be shown.
                guard !shown else { continue }
                shown = true
                showCallWindow()
            case .closeWindow:
                bringsWindowForward = false
                if let callWindow, callWindow.isVisible || callWindow.isMiniaturized {
                    // Its will-close notice arrives inside `close()`.
                    closingByApp = true
                    callWindow.close()
                    closingByApp = false
                } else {
                    // Not known here yet, or SwiftUI is still putting it up.
                    dismissWindow?(id: TalkCenter.windowID)
                }
            case .expand:
                TalkCenter.shared.isExpanded = true
            case .collapse:
                TalkCenter.shared.isExpanded = false
            case .showMainWindow:
                showMainWindow()
            }
        }
    }

    private func showCallWindow() {
        // Hidden with ⌘H: the call is asked for, so the app comes back with it.
        if NSApp.isHidden { NSApp.unhide(nil) }
        // SwiftUI keeps the closed window for the next time, without its views moving again.
        guard let window = callWindow, window.isVisible || window.isMiniaturized else {
            bringsWindowForward = true
            openWindow?(id: TalkCenter.windowID)
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Floating, so in front of every app's windows without taking the keyboard from them.
        window.orderFrontRegardless()
    }

    /// The call was minimised with no chats window up: one comes forward to show its pill.
    private func showMainWindow() {
        let windows = NSApp.windows.filter {
            $0.identifier?.rawValue.hasPrefix("\(HermesApp.mainWindow)-") == true && $0.windowNumber > 0
        }
        if let window = windows.first(where: \.isMiniaturized) ?? windows.first {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: HermesApp.mainWindow)
        }
        mainWait?.cancel()
        mainWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.send(.mainWindowWaitEnded)
        }
    }
}

/// Tells the driver about the call's window: up, closing, in the Dock or back.
private struct CallWindowProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window { TalkWindowDriver.shared.callWindowClosing(window) }
                }
            })
            for (name, miniaturized) in [(NSWindow.didMiniaturizeNotification, true), (NSWindow.didDeminiaturizeNotification, false)] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { TalkWindowDriver.shared.callWindowMiniaturized(miniaturized) }
                })
            }
            // The window coming back after a close: this view stays in it, so only these say so.
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    Task { @MainActor in
                        if let window { TalkWindowDriver.shared.callWindowMayHaveAppeared(window) }
                    }
                })
            }
            // After SwiftUI's update that put the view here, which this may change.
            Task { [weak window] in
                if let window { TalkWindowDriver.shared.callWindowOpened(window) }
            }
        }

        private func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        isolated deinit { stopObserving() }
    }
}

/// Tells the driver which chats window shows the pill.
private struct PillHostProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        private let key = UUID()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { [key, weak window] in TalkWindowDriver.shared.hostMoved(key, to: window) }
        }

        isolated deinit {
            let key = key
            Task { TalkWindowDriver.shared.hostMoved(key, to: nil) }
        }
    }
}

/// The chats window's side of the call on the Mac: the pill at the top of the detail column on
/// every page, and the driver that keeps the call on screen.
struct CallPillHost: ViewModifier {
    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) { CallPillSlot() }
            .animation(.snappy(duration: 0.25), value: TalkCenter.shared.isExpanded)
            .background(PillHostProbe())
            .modifier(TalkWindowRegistration())
    }
}

/// The call in the menu bar while it lasts: who, the state, Mute, Show and End. (ActivityKit
/// doesn't run in Mac apps, so this is the Mac's Live Activity.)
struct TalkMenuBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    private var center: TalkCenter { .shared }

    var body: some View {
        if let session = center.session {
            Text("\(session.speakerName) · \(session.status)")
            Button(session.isMuted ? "Unmute" : "Mute", action: session.toggleMute)
            Button("Show Call", action: show)
            Button("Audio & Voice…", action: showAudio)
            Divider()
            Button("End Call", action: center.end)
        } else if let call = center.pendingCall {
            let copy = PendingCallCopy(call, workspace: app.currentWorkspace)
            Text("\(copy.name) · \(copy.title)")
            Button("Show Call", action: show)
            Divider()
            Button("Cancel Call", action: center.cancelPending)
        }
    }

    /// Works with no other window of the app open.
    private func show() {
        TalkWindowDriver.shared.register(openWindow, dismissWindow)
        center.show()
    }

    /// Brings the call's window back as Show Call does, then its Audio control opens Audio & Voice.
    private func showAudio() {
        show()
        center.wantsAudioSheet = true
    }
}
#endif

/// The minimised call's pill (`talkMinimised`), or the pill of a call from outside the app that
/// waits to start (`talkWaitingMinimised`): at the top of the chat on iPhone and iPad, and of the
/// chats window's detail column on the Mac.
struct CallPillSlot: View {
    private var center: TalkCenter { .shared }

    var body: some View {
        if let call = center.session, !center.isExpanded {
            CallPill(session: call)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        } else if let waiting = center.pendingCall, !center.isExpanded {
            PendingCallPill(call: waiting)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// Calls started from outside the chat (Shortcuts, the control, the Action button, Hey Hermes):
/// the Bot's chat opens (Hermes gets a new chat) and the call starts there. Until it can,
/// `TalkCenter` holds it as a pending call with what the app knows here (`docs/voice.md` §4.4).
/// Also keeps the Bots Shortcuts can name up to date.
struct TalkEntry: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear {
                // The model, not this view: the center calls these after the view has gone by.
                let app = app
                TalkCenter.shared.startCall = { callee in Self.start(callee, app: app) }
                TalkCenter.shared.readFacts = { callee in Self.facts(for: callee, app: app) }
                // Quietly: offline Bots stay offline rather than reading "Connecting…" every try.
                TalkCenter.shared.connectBotMode = { app.currentWorkspace?.roster?.connectIfNeeded(quietly: true) }
                TalkCenter.shared.factsChanged()
            }
            // From a cold launch the gateway and its Bots arrive a moment later: the call waits.
            .onChange(of: Self.facts(for: TalkCenter.shared.pendingCall?.callee ?? .hermes, app: app)) {
                TalkCenter.shared.factsChanged()
            }
            // A wait stands still behind other apps: back in front, it starts or times out now.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { TalkCenter.shared.factsChanged() }
            }
            #if DEBUG
            // `-HERMES_TALK_TO <profile>|hermes` calls as a Shortcut would (screenshots, UI tests),
            // once per launch (`LaunchFlags`): a new window doesn't call again.
            .task {
                guard let name = LaunchFlags.take("HERMES_TALK_TO") else { return }
                TalkCenter.logger.info("debug: calling \(name, privacy: .public) as a Shortcut would")
                TalkCenter.shared.request(botName: name == "hermes" ? nil : name)
            }
            #endif
            .onChange(of: app.currentWorkspace?.roster?.visibleBots.map(\.name), initial: true) {
                guard let roster = app.currentWorkspace?.roster else { return }
                TalkDirectory.save(roster.visibleBots.map { ($0.name, $0.displayName) })
                HermesShortcuts.updateAppShortcutParameters()
            }
    }

    /// Where a call would go: the gateway, its Bot Mode connection (where a Bot's voice comes
    /// from), and for a Bot, whether its roster has it.
    private static func facts(for callee: PendingCall.Callee, app: AppModel) -> PendingCall.Facts {
        if let gateway = TalkCenter.shared.widgetGateway, app.currentWorkspace?.id != gateway {
            return PendingCall.Facts(hasGateway: false, botMode: .notSetUp)
        }
        guard let workspace = app.currentWorkspace else { return PendingCall.Facts(hasGateway: false, botMode: .notSetUp) }
        guard let roster = workspace.roster else { return PendingCall.Facts(hasGateway: true, botMode: .notSetUp) }
        guard roster.isConnected else { return PendingCall.Facts(hasGateway: true, botMode: .connecting) }
        var hasBot: Bool?
        if let name = callee.botName {
            hasBot = roster.load.hasBot(listed: roster.bot(named: name) != nil)
        }
        return PendingCall.Facts(hasGateway: true, botMode: .connected, hasBot: hasBot)
    }

    private static func start(_ callee: PendingCall.Callee, app: AppModel) {
        guard let workspace = app.currentWorkspace else { return }
        guard TalkCenter.shared.widgetGateway == nil || TalkCenter.shared.widgetGateway == workspace.id else { return }
        let conversation: ConversationModel
        if let name = callee.botName {
            guard let roster = workspace.roster else { return }
            workspace.selection = .bot(name)
            conversation = roster.conversation(for: name)
        } else {
            workspace.startNewChat()
            conversation = workspace.currentConversation
        }
        TalkCenter.shared.start(conversation: conversation, workspace: workspace)
    }
}

/// "Spoken" under a message said in a call (`talkMinimised`).
struct SpokenMark: ViewModifier {
    let isSpoken: Bool

    func body(content: Content) -> some View {
        if isSpoken {
            VStack(alignment: .trailing, spacing: 6) {
                content
                Label("Spoken", systemImage: "waveform")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.tertiaryText)
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel("Spoken")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            content
        }
    }
}

// MARK: A call waiting to start

/// What a call from outside the app says while it can't start yet (`talkWaiting`,
/// `talkWaitTimedOut`, `talkNoBot`, `talkNotSetUp`, `talkNoGateway`; `docs/voice.md` §4.3).
struct PendingCallCopy {
    enum Fix {
        case tryAgain
        case addGateway
        case setUpBotMode
    }

    let name: String
    let appearance: BotAppearance
    let isWaiting: Bool
    /// Asleep when there's no gateway to call through.
    let mood: BotMood
    let meta: String
    let title: String
    let caption: String
    let hint: String?
    let fix: (title: String, action: Fix)?

    init(_ call: PendingCall, workspace: BotWorkspace?) {
        let roster = workspace?.roster
        let bot = call.callee.botName.flatMap { roster?.bot(named: $0) }
        if case .cantStart(.noGateway) = call.state {
            name = String(localized: "Hermes")
        } else if let botName = call.callee.botName {
            name = bot?.title ?? TalkDirectory.bots().first { $0.id == botName }?.title ?? botName
        } else {
            name = String(localized: "Hermes")
        }
        if let bot, let roster {
            appearance = roster.appearance(for: bot)
        } else if call.callee == .hermes, let roster, let main = roster.visibleBots.first(where: \.isDefault) {
            appearance = roster.appearance(for: main)
        } else {
            appearance = BotAppearance(profile: call.callee.botName ?? "hermes")
        }
        isWaiting = call.state == .waitingForBotMode
        mood = call.state == .cantStart(.noGateway) ? .sleeping : .idle
        meta = isWaiting ? String(localized: "Not started yet") : String(localized: "Didn’t start")
        switch call.state {
        case .waitingForBotMode, .ready:
            title = String(localized: "Waiting for Bot Mode")
            caption = String(localized: "The call starts as soon as Bot Mode connects.")
            hint = String(localized: "Hermes stops waiting after a minute.")
            fix = nil
        case .timedOut:
            title = String(localized: "Bot Mode isn’t connected")
            caption = String(localized: "\(name) can’t take the call until Bot Mode connects.")
            hint = nil
            fix = (String(localized: "Try Again"), .tryAgain)
        case .cantStart(.noSuchBot):
            title = String(localized: "No Bot called \(call.callee.botName ?? name)")
            caption = String(localized: "There’s no Bot with that name on this gateway.")
            hint = nil
            fix = nil
        case .cantStart(.botModeNotSetUp):
            title = String(localized: "Bot Mode isn’t set up")
            caption = String(localized: "Talking with a Bot needs Bot Mode on this gateway.")
            hint = String(localized: "Talk with Hermes works without it.")
            fix = (String(localized: "Set Up Bot Mode"), .setUpBotMode)
        case .cantStart(.noGateway):
            title = String(localized: "No gateway yet")
            caption = String(localized: "Add your Hermes gateway to start a call.")
            hint = nil
            fix = (String(localized: "Add Gateway"), .addGateway)
        }
    }

    static func perform(_ fix: Fix) {
        switch fix {
        case .tryAgain: TalkCenter.shared.retryPending()
        case .addGateway: TalkCenter.shared.fixPending(.addGateway)
        case .setUpBotMode: TalkCenter.shared.fixPending(.setUpBotMode)
        }
    }
}

/// The call screen while the call waits to start, or says why it can't (`talkWaiting`): who,
/// "Not started yet", the state, and Cancel. The spinner is the one moving thing.
struct PendingCallScreen: View {
    let call: PendingCall
    @Environment(AppModel.self) private var app
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let copy = PendingCallCopy(call, workspace: app.currentWorkspace)
        let compact = verticalSizeClass == .compact
        VStack(spacing: 0) {
            HStack {
                Button {
                    TalkCenter.shared.isExpanded = false
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .tint(nil)
                .accessibilityLabel("Minimise")
                .accessibilityHint("Keeps waiting while you read the chat")
                Spacer()
                VStack(spacing: 1) {
                    Text(copy.name)
                        .font(.headline)
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Text(copy.meta)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .foregroundStyle(Theme.primaryText)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            Spacer(minLength: 8)
            PendingCallFigure(appearance: copy.appearance, mood: copy.mood, size: compact ? 84 : 160)
            PendingCallTexts(copy: copy, large: !compact)
                .padding(.horizontal, 32)
                .padding(.top, compact ? 14 : 26)
            Spacer(minLength: 12)
            PendingCallButtons(copy: copy, height: 50)
                .padding(.horizontal, 22)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
        .accessibilityAction(.escape) { TalkCenter.shared.isExpanded = false }
    }
}

/// The waiting call as the iPad panel and in the Mac's call window.
struct PendingCallPanel: View {
    let call: PendingCall
    @Environment(AppModel.self) private var app

    var body: some View {
        let copy = PendingCallCopy(call, workspace: app.currentWorkspace)
        VStack(spacing: 12) {
            PendingCallFigure(appearance: copy.appearance, mood: copy.mood, size: 84)
                .frame(height: 150)
            VStack(spacing: 2) {
                Text(copy.name)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                Text(copy.meta)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
            }
            PendingCallTexts(copy: copy, large: false)
            PendingCallButtons(copy: copy, height: 40)
        }
        .padding(18)
        .frame(width: 340)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(copy.name)
    }
}

/// The face on its aura, still: what moves while the call waits is the spinner.
private struct PendingCallFigure: View {
    let appearance: BotAppearance
    let mood: BotMood
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(
                    stops: [
                        .init(color: Palette.aura, location: 0),
                        .init(color: Palette.auraSoft, location: 0.55),
                        .init(color: Palette.auraSoft.opacity(0), location: 1),
                    ],
                    center: .center, startRadius: 0, endRadius: size
                ))
                .frame(width: size * 2, height: size * 2)
                .opacity(mood == .sleeping ? 0.5 : 0.8)
            BotFace(appearance: appearance, size: size, mood: mood)
        }
        .frame(width: size * 1.9, height: size * 1.9)
        .accessibilityHidden(true)
    }
}

private struct PendingCallTexts: View {
    let copy: PendingCallCopy
    let large: Bool

    var body: some View {
        VStack(spacing: large ? 10 : 6) {
            HStack(spacing: 8) {
                if copy.isWaiting { Spinner() }
                Text(copy.title)
                    .font(large ? .title3.weight(.semibold) : .headline)
                    .foregroundStyle(Theme.primaryText)
            }
            Text(copy.caption)
                .font(large ? .body : .subheadline)
                .foregroundStyle(Theme.secondaryText)
            if let hint = copy.hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// The fix when there is one (Try Again, Set Up Bot Mode, Add Gateway), then Cancel.
private struct PendingCallButtons: View {
    let copy: PendingCallCopy
    let height: CGFloat

    var body: some View {
        VStack(spacing: 10) {
            if let fix = copy.fix {
                Button {
                    PendingCallCopy.perform(fix.action)
                } label: {
                    // Drawn like Cancel rather than `.borderedProminent`, which the Mac greys out
                    // in a window that isn't key while its label stays ink-coloured.
                    Text(fix.title)
                        .font(.headline)
                        .foregroundStyle(Theme.inkForeground)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .background(Theme.ink, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
            Button(action: TalkCenter.shared.cancelPending) {
                Text("Cancel")
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .frame(maxWidth: .infinity, minHeight: height)
                    .background(Theme.controlFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle())
            .keyboardShortcut(.cancelAction)
        }
    }
}

/// The waiting call minimised (`talkWaitingMinimised`): who, the state, and Cancel.
struct PendingCallPill: View {
    let call: PendingCall
    @Environment(AppModel.self) private var app

    var body: some View {
        let copy = PendingCallCopy(call, workspace: app.currentWorkspace)
        HStack(spacing: 10) {
            Button {
                TalkCenter.shared.show()
            } label: {
                HStack(spacing: 10) {
                    BotFace(appearance: copy.appearance, size: 24, mood: copy.mood)
                        .frame(width: 36, height: 36)
                        .overlay(Circle().strokeBorder(copy.appearance.color.opacity(0.5), lineWidth: 2))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Calling \(copy.name)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(1)
                        Text(copy.title)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Calling \(copy.name), \(copy.title)")
            .accessibilityHint("Opens the call")
            Button(action: TalkCenter.shared.cancelPending) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.inkForeground)
                    .frame(width: 34, height: 34)
                    .background(Theme.ink, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Cancel call")
        }
        .padding(.leading, 10)
        .padding(.trailing, 11)
        .frame(height: 56)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Says the waiting call's state to VoiceOver once each time it changes, and opens the fix its
/// screen asked for in this window (`docs/voice.md` §4.4).
struct PendingCallAnnouncer: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    private var center: TalkCenter { .shared }

    private struct Key: Equatable {
        let id: UUID
        let state: PendingCall.State
    }

    /// Every window has this; the first to see a state says it.
    private static var announced: Key?

    func body(content: Content) -> some View {
        content
            .onChange(of: center.pendingCall.map { Key(id: $0.id, state: $0.state) }, initial: true) { _, key in
                guard let key, key != Self.announced, let call = center.pendingCall else { return }
                Self.announced = key
                let copy = PendingCallCopy(call, workspace: app.currentWorkspace)
                AccessibilityNotification.Announcement(copy.title).post()
            }
            .onChange(of: center.setupRequest) { _, request in
                guard let request, let router else { return }
                center.setupRequest = nil
                switch request {
                case .addGateway:
                    router.sheet = .addGateway
                case .setUpBotMode:
                    guard let workspace = app.currentWorkspace else { return }
                    router.sheet = .editGateway(workspace.bot)
                case .voiceSettings(let target):
                    center.pendingVoiceTarget = target
                    #if os(macOS)
                    UserDefaults.standard.set("voice", forKey: MacSettingsView.paneKey)
                    openSettings()
                    #else
                    router.showVoiceSettings()
                    #endif
                }
            }
    }
}
