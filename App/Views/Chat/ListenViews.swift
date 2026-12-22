import HermesKit
import HermesMarkdown
import SwiftUI
#if os(macOS)
import AppKit
import WebKit
#endif

/// A reply to a voice message opens with the Bot's voice reading it (`listenStrip`, replies in
/// kind, `docs/voice.md` §2). The newest one plays by itself when only its listener can hear it
/// (headphones), or when the phone comes to the ear (Raise to Listen).
struct ReplyListenStrip: View {
    let reading: ListenPlayer.Reading
    /// The chat's newest reply: the one that may play by itself.
    var isLatest = false
    /// It just arrived (not a reply from before the chat was opened).
    var isFresh = false

    private var player: ListenPlayer { .shared }
    private var isReading: Bool { player.isReading(reading.id) }
    private var isPlaying: Bool { isReading && !player.isPaused }

    private var duration: TimeInterval {
        ListenPlayer.estimate(MarkdownDocumentText.spoken(reading.text))
    }

    private var progress: Double? {
        guard isReading else { return nil }
        return min(1, player.elapsed / max(1, player.estimatedDuration))
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                if isReading { player.togglePause() } else { player.play(reading) }
            } label: {
                ZStack {
                    Circle().fill(isPlaying ? Theme.ink : Theme.controlFill)
                    if isReading, player.isStarting {
                        Spinner(size: .mini)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isPlaying ? Theme.inkForeground : Theme.primaryText)
                    }
                }
                .frame(width: 30, height: 30)
            }
            .buttonStyle(PressableStyle())
            .accessibilityHidden(true)
            WaveformBars(levels: SpeechShape.levels(for: reading.text), progress: progress, barWidth: 2.5)
                .frame(height: 20)
                .frame(maxWidth: .infinity)
            Text(Waveform.time(isReading ? player.elapsed : duration))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
            // At its own width, so every speed shows whole; the waveform gives way.
            ClipSpeedButton()
                .fixedSize()
        }
        .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 12))
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Listen to the reply, \(Waveform.time(duration))"))
        .accessibilityValue(isReading ? Text(player.isPaused ? "Paused" : "Playing") : Text(verbatim: ""))
        .accessibilityAction {
            if isReading { player.togglePause() } else { player.play(reading) }
        }
        .task(id: reading.id) {
            if isLatest, isFresh { player.autoplay(reading) }
        }
        #if os(iOS)
        .modifier(RaiseToListen(reading: reading, isOn: isLatest && TalkPreferences.raiseToListen))
        #endif
    }
}

/// The spoken text of a reply, for its length: parsed once per reply.
@MainActor
enum MarkdownDocumentText {
    private static var cache: [String: String] = [:]

    static func spoken(_ text: String) -> String {
        if let known = cache[text] { return known }
        let spoken = MarkdownDocument(parsing: text).spokenScript(detail: TalkPreferences.codeAndTables, descriptions: .app).text
        if cache.count > 64 { cache.removeAll() }
        cache[text] = spoken
        return spoken
    }
}

/// A waveform for words that haven't been synthesised yet: one bar a quarter second, shaped by
/// the words (a dip between sentences), the same every time for the same reply.
@MainActor
enum SpeechShape {
    private static var cache: [String: [Float]] = [:]

    static func levels(for text: String) -> [Float] {
        if let known = cache[text] { return known }
        let levels = shape(text)
        if cache.count > 64 { cache.removeAll() }
        cache[text] = levels
        return levels
    }

    private static func shape(_ text: String) -> [Float] {
        let spoken = MarkdownDocumentText.spoken(text)
        let count = max(8, min(400, Int(ListenPlayer.estimate(spoken) * 4)))
        let characters = Array(spoken.unicodeScalars)
        guard !characters.isEmpty else { return Array(repeating: 0.1, count: count) }
        return (0..<count).map { bar in
            let index = bar * characters.count / count
            let scalar = characters[index]
            if ".!?".unicodeScalars.contains(scalar) { return 0.05 }
            let seed = Float((scalar.value &* 2_654_435_761) % 1000) / 1000
            return 0.25 + 0.6 * seed
        }
    }
}

#if os(iOS)
/// Ref-counted proximity sensor ownership so `isProximityMonitoringEnabled` is always cleared when
/// `isOn` flips off, the view disappears, the app backgrounds, or the holder deinits.
@MainActor
private enum ProximitySensor {
    private static var leases: Set<UUID> = []

    static func acquire(_ id: UUID) {
        let wasEmpty = leases.isEmpty
        leases.insert(id)
        if wasEmpty { UIDevice.current.isProximityMonitoringEnabled = true }
    }

    static func release(_ id: UUID) {
        guard leases.remove(id) != nil, leases.isEmpty else { return }
        UIDevice.current.isProximityMonitoringEnabled = false
    }
}

private final class ProximityLease: Sendable {
    let id = UUID()

    deinit {
        let id = id
        Task { @MainActor in ProximitySensor.release(id) }
    }
}

/// Raise to Listen (`docs/voice.md` §2): with the phone at the ear, the reply plays to the
/// receiver; taken away, it pauses. The sensor is on only while the newest such reply shows and
/// the scene is active.
private struct RaiseToListen: ViewModifier {
    let reading: ListenPlayer.Reading
    let isOn: Bool

    @Environment(\.scenePhase) private var scenePhase
    @State private var lease: ProximityLease?

    private var active: Bool { isOn && scenePhase == .active }

    func body(content: Content) -> some View {
        content
            .task(id: active) {
                guard active else { return }
                let activeLease = lease ?? {
                    let created = ProximityLease()
                    lease = created
                    return created
                }()
                let id = activeLease.id
                ProximitySensor.acquire(id)
                defer { ProximitySensor.release(id) }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3600))
                }
            }
            .onDisappear {
                if let id = lease?.id { ProximitySensor.release(id) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.proximityStateDidChangeNotification)) { _ in
                guard active else { return }
                let player = ListenPlayer.shared
                if UIDevice.current.proximityState {
                    if player.isReading(reading.id) {
                        player.useReceiver(true)
                        player.resume()
                    } else {
                        player.play(reading, receiver: true)
                    }
                } else if player.isReading(reading.id), player.usesReceiver {
                    player.pause()
                    player.useReceiver(false)
                }
            }
    }
}
#endif

/// Listen's bar (`listenBar`, `listenBarWide`, `docs/voice.md` §3): glass, above the composer, in
/// every chat while a reply is read. The Bot's face, who and the sentence over a progress line
/// counted in sentences, then Back 15 s, Play/Pause, Ahead 15 s, the speed and Close, in one order
/// everywhere (an iPhone's one row leaves Ahead out). Wide (iPad and Mac) adds "4 of 12" and goes
/// to a sentence clicked on the line; at accessibility sizes the controls take a row of their own.
struct ListenMiniPlayer: View {
    private var player: ListenPlayer { .shared }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isWide: Bool { sizeClass == .regular }
    #else
    private let isWide = true
    #endif

    var body: some View {
        if let reading = player.reading {
            let count = player.script?.sentences.count ?? 0
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            face(reading)
                            texts(reading, lines: 2)
                        }
                        progress(count: count)
                        HStack {
                            back
                            Spacer(minLength: 4)
                            playPause
                            Spacer(minLength: 4)
                            ahead
                            Spacer(minLength: 4)
                            speed
                            Spacer(minLength: 4)
                            close
                        }
                    }
                    .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay {
                        if contrast == .increased {
                            RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.separator, lineWidth: 1)
                        }
                    }
                } else {
                    HStack(spacing: 4) {
                        face(reading)
                            .padding(.trailing, 6)
                        VStack(alignment: .leading, spacing: 5) {
                            texts(reading, lines: 1)
                            progress(count: count)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // The controls' 44 pt frames already hold their own space around each
                        // glyph, so they touch: the sentence keeps the room.
                        HStack(spacing: 0) {
                            back
                            playPause
                            // Five controls leave an iPhone's sentence about ten letters; Ahead
                            // stays in Now Playing and the two-row bar (`docs/voice.md` §3).
                            if isWide { ahead }
                            speed
                            close
                        }
                    }
                    .padding(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 4))
                    .frame(height: 62)
                    .glassEffect(.regular, in: Capsule())
                    .overlay {
                        if contrast == .increased { Capsule().strokeBorder(Theme.separator, lineWidth: 1) }
                    }
                }
            }
            .frame(maxWidth: isWide ? 560 : 382)
            .buttonStyle(PressableStyle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Listening to \(reading.context.speaker)")
            #if os(macOS)
            // Space plays and pauses, ⌘← and ⌘→ go back and ahead, while the chat (not a field)
            // has focus.
            .background(ListenKeys())
            #endif
            // Read in this device's voice: why, and Set Up… (`docs/voice.md` §6.1).
            .overlay(alignment: .top) {
                if let note = reading.context.setupNote {
                    VoiceSetupNote(status: note)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .offset(y: -40)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func face(_ reading: ListenPlayer.Reading) -> some View {
        BotFace(appearance: reading.context.appearance, size: 30)
            .accessibilityHidden(true)
    }

    /// "Hermes · Listening" and the sentence being read.
    private func texts(_ reading: ListenPlayer.Reading, lines: Int) -> some View {
        let sentence = reading.isPrivate ? reading.context.title : player.currentText ?? ""
        return VStack(alignment: .leading, spacing: 1) {
            Text(player.isPaused ? "\(reading.context.speaker) · Paused" : "\(reading.context.speaker) · Listening")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
            Text(sentence)
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(lines)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(player.isPaused ? "Paused" : "Listening")
        .accessibilityValue(sentence)
    }

    /// The 3 pt line, in sentences of the reply; wide, with "4 of 12" beside it and a click or
    /// drag on it going to that sentence. It steps, never eases, between sentences.
    @ViewBuilder
    private func progress(count: Int) -> some View {
        let fraction = ListenProgress.fraction(sentence: player.sentence, count: count)
        HStack(spacing: 8) {
            ListenProgressLine(fraction: fraction, count: count, isInteractive: isWide && count > 1) { index in
                player.go(toSentence: index)
            }
            if isWide, let label = ListenProgress.label(sentence: player.sentence, count: count) {
                Text(label)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
    }

    private var back: some View {
        Button { player.back() } label: {
            Image(systemName: "gobackward.15")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Back 15 seconds")
        .help("Back 15 seconds")
    }

    private var playPause: some View {
        Button { player.togglePause() } label: {
            Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.inkForeground)
                .frame(width: 34, height: 34)
                .background(Theme.ink, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(player.isPaused ? "Play" : "Pause")
        .help(player.isPaused ? "Play" : "Pause")
    }

    private var ahead: some View {
        Button { player.forward() } label: {
            Image(systemName: "goforward.15")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .frame(width: 34, height: 34)
                .background(Theme.controlFill, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled((player.sentence ?? 0) + 1 >= (player.script?.sentences.count ?? 0))
        .accessibilityLabel("Ahead 15 seconds")
        .help("Ahead 15 seconds")
    }

    /// At its own width, so every speed shows whole; the sentence gives way.
    private var speed: some View {
        ClipSpeedButton()
            .fixedSize()
            .frame(minWidth: 44, minHeight: 44)
            .help("Speed")
    }

    private var close: some View {
        Button { player.stop() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Stop Listening")
        .help("Stop Listening")
    }
}

/// The Listen bar's progress line: a 3 pt `controlFill` track, `ink` for what was read.
private struct ListenProgressLine: View {
    let fraction: Double
    let count: Int
    let isInteractive: Bool
    let go: (Int) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var width: CGFloat = 1

    var body: some View {
        Capsule()
            .fill(contrast == .increased ? Theme.tertiaryText : Theme.controlFill)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Theme.ink)
                    .frame(width: max(fraction > 0 ? 3 : 0, width * fraction))
            }
            .frame(height: 3)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = max(1, $0) }
            // A taller target than the line itself.
            .frame(height: isInteractive ? 16 : 3)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        go(ListenProgress.sentence(at: value.location.x, width: width, count: count))
                    },
                isEnabled: isInteractive
            )
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
    }
}

#if os(macOS)
/// A view that reads keys itself, such as the shared screen's keyboard, so the Listen bar's keys
/// leave Space and the arrows to it.
protocol TakesTypedKeys: AnyObject {}

/// The Listen bar's keys on the Mac (`docs/voice.md` §3): Space, ⌘← and ⌘→ in the bar's own
/// window, unless a field, a web page or another view that reads keys has focus, where they keep
/// their usual meaning (a space, the start and end of the line). A window without the bar, Talk's
/// included, keeps them.
private struct ListenKeys: NSViewRepresentable {
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) {}

    final class KeyView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                      !Self.isTyping(in: window), Self.handle(event) else { return event }
                return nil
            }
        }

        private static func isTyping(in window: NSWindow) -> Bool {
            guard let responder = window.firstResponder else { return false }
            if let text = responder as? NSTextView { return text.isEditable }
            if responder is NSTextField || responder is any TakesTypedKeys { return true }
            // A web page (an artifact, a preview, the Inspector's browser) reads its own keys, and
            // its fields are inside it where AppKit can't see them.
            var view = responder as? NSView
            while let current = view {
                if current is WKWebView { return true }
                view = current.superview
            }
            return false
        }

        /// Plays, pauses or skips for the keys it knows; anything else goes on to the window.
        private static func handle(_ event: NSEvent) -> Bool {
            let player = ListenPlayer.shared
            guard player.isActive else { return false }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
            switch (event.keyCode, modifiers) {
            case (49, []):
                player.togglePause()
            case (123, [.command]):
                player.back()
            case (124, [.command]):
                player.forward()
            default:
                return false
            }
            return true
        }
    }
}
#endif
