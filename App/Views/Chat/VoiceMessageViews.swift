import HermesKit
import SwiftUI
import UniformTypeIdentifiers

/// The gateway that serves a chat's audio files (`/api/files/stream`), for voice messages and the
/// Bot's audio further down the view tree.
extension EnvironmentValues {
    @Entry var clipBackend: BackendClient?
}

/// The waveform drawn for sound everywhere (`blocks/audio.elyx`): rounded bars, ink for what has
/// played (or everything, live), tertiary for the rest.
///
/// Scrubbing (`voiceMessageScrubbing`, `docs/voice.md` §2) adds the playhead under the finger, a
/// 2 pt ink line 34 pt tall, and lifts the three bars nearest it (24, 22 and 18 pt on a 24 pt
/// waveform, in proportion on a shorter one). Reduce Motion keeps the bars at their height.
struct WaveformBars: View {
    let levels: [Float]
    /// 0…1 played; `nil` draws none played.
    var progress: Double?
    var barWidth: CGFloat = 3
    var gap: CGFloat = 2
    /// The quietest bar's height: 3 pt in a message, 4 pt while recording (§2).
    var minimumBar: CGFloat = 3
    /// Recording: the newest levels, one per bar, all ink.
    var isLive = false
    /// Where a drag along it is, 0…1: draws the playhead there.
    var scrub: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var width: CGFloat = 0

    var body: some View {
        let unplayed = contrast == .increased ? Theme.secondaryText : Theme.tertiaryText
        let lifts = scrub != nil && !reduceMotion && !isLive
        Canvas { context, size in
            let step = barWidth + gap
            let count = max(1, Int((size.width + gap) / step))
            let bars = isLive ? Self.recent(levels, count: count) : Waveform.bars(levels, count: count)
            let playedBars = isLive ? count : Int((progress ?? 0) * Double(count) + 0.5)
            // The lift is given for a 24 pt waveform.
            let scale = Double(size.height) / 24
            for (index, level) in bars.enumerated() {
                var height = max(minimumBar, size.height * CGFloat(min(1, max(0, level))))
                if lifts, let scrub {
                    let lifted = WaveformScrub.height(bar: index, of: count, own: Double(height) / scale, playhead: scrub) * scale
                    height = min(size.height, CGFloat(lifted))
                }
                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: barWidth, height: height)
                let color = index < playedBars ? Theme.ink : unplayed
                context.fill(Capsule().path(in: rect), with: .color(color))
            }
        }
        .overlay(alignment: .leading) {
            if let scrub {
                Capsule()
                    .fill(Theme.ink)
                    .frame(width: 2, height: 34)
                    .offset(x: max(0, min(width - 2, width * scrub - 1)))
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .accessibilityHidden(true)
    }

    /// The newest `count` levels, quiet bars before them while the recording is young.
    private static func recent(_ levels: [Float], count: Int) -> [Float] {
        let tail = Array(levels.suffix(count))
        return Array(repeating: 0, count: count - tail.count) + tail
    }
}

/// The speed (`speed`): 1× to 2× in quarters, pitch kept. One speed for Listen and every clip,
/// kept as Settings → Voice & Audio → Speed, so a tap changes what's playing and the default.
struct ClipSpeedButton: View {
    private let speed = ListenSpeedSetting.shared

    var body: some View {
        Button {
            speed.step()
        } label: {
            Self.chip(ListenSpeed.label(speed.rate))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Speed")
        .accessibilityValue(ListenSpeed.label(speed.rate))
    }

    /// The capsule around a speed. At least 24 pt tall, so it grows with Dynamic Type instead of
    /// cutting the label off.
    static func chip(_ label: String) -> some View {
        Text(label)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(Theme.primaryText)
            .padding(.horizontal, 8)
            .frame(minHeight: 24)
            .background(Theme.controlFill, in: Capsule())
    }
}

/// Plays, scrubs and shows a clip's bars: what the bubble and the strip share.
@MainActor
@Observable
final class ClipModel {
    let id: String
    let path: String
    private(set) var levels: [Float] = []
    private(set) var duration: TimeInterval?
    private(set) var isLoading = false
    /// Why the clip didn't load or play (`docs/errors.md` §9.3).
    private(set) var failure: Problem?
    /// The file on this device, once it's here.
    private(set) var localURL: URL?
    /// Dragging along the waveform: where the finger is, 0…1.
    var scrubbing: Double?

    init(path: String) {
        self.id = path
        self.path = path
        if let shape = ClipShapes.cached(path) {
            levels = shape.levels
            duration = shape.duration
        }
    }

    var player: ClipPlayer { .shared }
    var isPlaying: Bool { player.isPlaying(id) }

    /// 0…1 played.
    var progress: Double? {
        scrubbing ?? player.progress(of: id)
    }

    /// The length, or how far it's played while it plays.
    var timeLabel: String {
        if let scrubbing, let duration { return Waveform.time(scrubbing * duration) }
        if player.clipID == id, player.position > 0 { return Waveform.time(player.position) }
        return duration.map(Waveform.time) ?? "–:––"
    }

    /// Fetches the clip (small; voice messages are fetched as they come into view) and reads its bars.
    func load(backend: BackendClient?) async {
        guard localURL == nil else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let url = try await ClipFetcher.url(for: path, backend: backend)
            localURL = url
            if let shape = await ClipShapes.shape(of: url, id: id) {
                levels = shape.levels
                duration = shape.duration
            }
            failure = nil
        } catch {
            failure = Problem.clipLoad(error)
        }
    }

    func toggle(backend: BackendClient?) async {
        if localURL == nil { await load(backend: backend) }
        guard let localURL else { return }
        await player.toggle(id, url: localURL)
        if let played = player.failure, played.id == id { failure = played.problem }
    }

    func seek(to fraction: Double, backend: BackendClient?) async {
        guard let duration else { return }
        let time = fraction * duration
        if player.clipID == id {
            player.seek(id, to: time)
        } else if let localURL {
            await player.play(id, url: localURL, from: time)
        } else {
            await load(backend: backend)
            if let localURL { await player.play(id, url: localURL, from: time) }
        }
    }

    /// Five seconds either way (VoiceOver's adjust).
    func skip(by seconds: TimeInterval, backend: BackendClient?) async {
        guard let duration, duration > 0 else { return }
        let now = player.clipID == id ? player.position : 0
        await seek(to: min(1, max(0, (now + seconds) / duration)), backend: backend)
    }
}

/// Tap the waveform to jump; while the clip is loaded, drag along it to scrub. A drag on a clip
/// that isn't playing is left to the chat's scrolling.
///
/// On iPhone and iPad the scrub is UIKit's pan, begun only by a sideways drag: a SwiftUI drag
/// on the waveform took the chat's vertical drags too, so the chat didn't scroll under a finger
/// that started on a loaded clip.
///
/// Nothing plays while the finger is down; letting go plays from there when it was playing. A
/// light haptic marks each whole second and a firmer one either end (`docs/voice.md` §2).
private struct Scrubbing: ViewModifier {
    let clip: ClipModel?
    let ensureClip: () -> ClipModel
    let backend: BackendClient?
    @State private var width: CGFloat = 1
    @State private var wasPlaying = false
    @State private var ticks = ScrubTicks()

    func body(content: Content) -> some View {
        let isActive = clip.map { $0.player.clipID == $0.id } ?? false
        content
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in
                let target = ensureClip()
                Task { await target.seek(to: fraction(point.x), backend: backend) }
            }
            #if os(iOS)
            .gesture(SidewaysSwipePan(tracksLocation: true, isEnabled: isActive,
                                      changed: { x in scrub(to: fraction(x)) },
                                      ended: { x, _ in finish(at: fraction(x)) },
                                      cancelled: { cancel() }))
            #else
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in scrub(to: fraction(value.location.x)) }
                    .onEnded { _ in finish(at: clip?.scrubbing ?? 0) },
                isEnabled: isActive
            )
            // The arrow keys move it 5 s while the waveform has focus.
            .focusable(isActive)
            .onKeyPress(.leftArrow) { skip(by: -5) }
            .onKeyPress(.rightArrow) { skip(by: 5) }
            #endif
            .scrubHaptics(ticks)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    private func scrub(to target: Double) {
        guard let clip else { return }
        if clip.scrubbing == nil {
            wasPlaying = clip.isPlaying
            if wasPlaying { clip.player.pause() }
        }
        let duration = clip.duration ?? 0
        ticks.note(from: (clip.scrubbing ?? clip.progress ?? 0) * duration, to: target * duration, duration: duration)
        clip.scrubbing = target
    }

    private func finish(at target: Double) {
        let model = ensureClip()
        model.scrubbing = nil
        let resumes = wasPlaying
        wasPlaying = false
        Task {
            await model.seek(to: target, backend: backend)
            if resumes { await model.player.resume() }
        }
    }

    private func cancel() {
        clip?.scrubbing = nil
        if wasPlaying, let clip { Task { await clip.player.resume() } }
        wasPlaying = false
    }

    #if os(macOS)
    private func skip(by seconds: TimeInterval) -> KeyPress.Result {
        guard let clip else { return .ignored }
        Task { await clip.skip(by: seconds, backend: backend) }
        return .handled
    }
    #endif

    private func fraction(_ x: CGFloat) -> Double {
        WaveformScrub.fraction(at: Double(x), width: Double(width))
    }
}

/// The haptics a scrub has earned so far, as counters `sensoryFeedback` watches.
struct ScrubTicks: Equatable {
    private(set) var seconds = 0
    private(set) var ends = 0

    mutating func note(from old: TimeInterval, to new: TimeInterval, duration: TimeInterval) {
        guard duration > 0 else { return }
        switch WaveformScrub.tick(from: old, to: new, duration: duration) {
        case .second: seconds += 1
        case .end: ends += 1
        case .none: break
        }
    }
}

extension View {
    /// A light tap at each whole second the playhead crosses, a firmer one at either end.
    func scrubHaptics(_ ticks: ScrubTicks) -> some View {
        sensoryFeedback(.impact(weight: .light), trigger: ticks.seconds)
            .sensoryFeedback(.impact(weight: .medium), trigger: ticks.ends)
    }
}

/// The person's voice message (`voiceMessage`): play, the waveform, the length and the speed, and
/// under it the transcript, which is what Hermes read, or why there's none (`VoiceTranscription`).
struct VoiceMessageBubble: View {
    let entry: UserEntry
    let path: String
    var fill = Theme.surface

    @Environment(\.clipBackend) private var backend
    @State private var clip: ClipModel?
    @State private var isExpanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @State private var exporting = false

    private var activeClip: ClipModel? {
        clip?.path == path ? clip : nil
    }

    private func ensureClip() -> ClipModel {
        if let activeClip { return activeClip }
        let model = ClipModel(path: path)
        clip = model
        return model
    }

    var body: some View {
        let model = activeClip
        let cached = model == nil ? ClipShapes.cached(path) : nil
        let levels = model?.levels ?? cached?.levels ?? []
        let duration = model?.duration ?? cached?.duration
        let timeLabel = model?.timeLabel ?? duration.map(Waveform.time) ?? "–:––"
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    let target = ensureClip()
                    Task { await target.toggle(backend: backend) }
                } label: {
                    ZStack {
                        Circle().fill(Theme.ink)
                        if model?.isLoading == true, model?.isPlaying != true {
                            Spinner(size: .mini).tint(Theme.inkForeground)
                        } else {
                            Image(systemName: model?.isPlaying == true ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.inkForeground)
                        }
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(PressableStyle())
                .accessibilityHidden(true)
                WaveformBars(levels: levels, progress: model?.progress, scrub: model?.scrubbing)
                    .frame(height: 24)
                    .frame(maxWidth: .infinity)
                    .modifier(Scrubbing(clip: model, ensureClip: ensureClip, backend: backend))
                VStack(alignment: .leading, spacing: 4) {
                    Text(timeLabel)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(model?.scrubbing != nil ? Theme.primaryText : Theme.secondaryText)
                    // The column is as wide as the longest speed at every text size, so the
                    // waveform and the bubble stay put when the speed changes.
                    ZStack(alignment: .leading) {
                        ClipSpeedButton.chip(ListenSpeed.longestLabel())
                            .hidden()
                            .accessibilityHidden(true)
                        ClipSpeedButton()
                    }
                    .fixedSize()
                }
            }
            if let failure = model?.failure {
                ClipFailureLine(problem: failure, tint: Theme.danger) {
                    let target = ensureClip()
                    Task { await target.toggle(backend: backend) }
                }
            }
            if !entry.text.isEmpty {
                transcript
            } else if let note = VoiceTranscription.note(text: entry.text, state: transcription) {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 2)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 10, bottom: 12, trailing: 12))
        .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
        .task(id: path) {
            let target = ensureClip()
            await target.load(backend: backend)
        }
        .contextMenu {
            Button("Copy Transcript", systemImage: "doc.on.doc") { Pasteboard.copy(entry.text) }
                .disabled(entry.text.isEmpty)
            if let url = model?.localURL {
                Button("Save Audio…", systemImage: "square.and.arrow.down") { exporting = true }
                ShareLink(item: url)
            }
        }
        .fileExporter(isPresented: $exporting, item: model?.localURL.map(AudioFileItem.init), contentTypes: [.mpeg4Audio], defaultFilename: (path as NSString).lastPathComponent) { _ in }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: VoiceTranscription.spokenLabel(duration: duration.map(Waveform.time), text: entry.text, state: transcription)))
        .accessibilityValue(model.map(ClipFailureLine.accessibilityValue) ?? Text(verbatim: ""))
        .accessibilityAction {
            let target = ensureClip()
            Task { await target.toggle(backend: backend) }
        }
        .accessibilityAdjustableAction { direction in
            let target = ensureClip()
            Task { await target.skip(by: direction == .increment ? 5 : -5, backend: backend) }
        }
        .accessibilityAction(named: "Speed \(ListenSpeed.label(ListenSpeedSetting.shared.rate))") {
            ListenSpeedSetting.shared.step()
        }
    }

    /// The gateway's transcription of a message the device heard no words in, this run of the app.
    private var transcription: VoiceTranscription? {
        VoiceTranscripts.shared.state(for: path)
    }

    /// Three lines, then More.
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.text)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(isExpanded ? nil : 3)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
                .background(alignment: .top) {
                    Text(entry.text)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
                }
            if !isExpanded, fullHeight > shownHeight + 1 {
                Button("More") { withAnimation(Theme.gentle) { isExpanded = true } }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 2)
    }
}

/// Audio the Bot sent (`listenStrip`, `docs/voice.md` §2): a voice message from
/// `[[audio_as_voice]]`, or a file a tool wrote, titled with its name. Played from the gateway.
struct ListenStrip: View {
    let audio: AgentAudio

    @Environment(\.clipBackend) private var backend
    @State private var clip: ClipModel?

    private var activeClip: ClipModel? {
        clip?.path == audio.path ? clip : nil
    }

    private func ensureClip() -> ClipModel {
        if let activeClip { return activeClip }
        let model = ClipModel(path: audio.path)
        clip = model
        return model
    }

    var body: some View {
        let model = activeClip
        let cached = model == nil ? ClipShapes.cached(audio.path) : nil
        let levels = model?.levels ?? cached?.levels ?? []
        let duration = model?.duration ?? cached?.duration
        let timeLabel = model?.timeLabel ?? duration.map(Waveform.time) ?? "–:––"
        VStack(alignment: .leading, spacing: 6) {
            if !audio.isVoice {
                Label(audio.fileName, systemImage: "waveform")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 10) {
                Button {
                    let target = ensureClip()
                    Task { await target.toggle(backend: backend) }
                } label: {
                    ZStack {
                        Circle().fill(model?.isPlaying == true ? Theme.ink : Theme.controlFill)
                        if model?.isLoading == true, model?.isPlaying != true {
                            Spinner(size: .mini)
                        } else {
                            Image(systemName: model?.isPlaying == true ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(model?.isPlaying == true ? Theme.inkForeground : Theme.primaryText)
                        }
                    }
                    .frame(width: 30, height: 30)
                }
                .buttonStyle(PressableStyle())
                .accessibilityHidden(true)
                WaveformBars(levels: levels, progress: model?.progress, barWidth: 2.5, scrub: model?.scrubbing)
                    .frame(height: 20)
                    .frame(maxWidth: .infinity)
                    .modifier(Scrubbing(clip: model, ensureClip: ensureClip, backend: backend))
                Text(timeLabel)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(model?.scrubbing != nil ? Theme.primaryText : Theme.secondaryText)
                // At its own width, so every speed shows whole; the waveform gives way.
                ClipSpeedButton()
                    .fixedSize()
            }
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 12))
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let failure = model?.failure {
                ClipFailureLine(problem: failure, tint: Theme.secondaryText) {
                    let target = ensureClip()
                    Task { await target.toggle(backend: backend) }
                }
            }
        }
        // Fetched when played: a tool's file can be long.
        .task(id: audio.path) {
            let target = ensureClip()
            if audio.isVoice { await target.load(backend: backend) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(audio.isVoice ? Text("Voice message, \(duration.map(Waveform.time) ?? "")") : Text("Audio, \(audio.fileName)"))
        .accessibilityValue(model.map(ClipFailureLine.accessibilityValue) ?? Text(verbatim: ""))
        .accessibilityAction {
            let target = ensureClip()
            Task { await target.toggle(backend: backend) }
        }
        .accessibilityAdjustableAction { direction in
            let target = ensureClip()
            Task { await target.skip(by: direction == .increment ? 5 : -5, backend: backend) }
        }
    }
}

/// The line under a clip that didn't load or play: what failed, why, and Try Again
/// (`docs/errors.md` §9.3, `voice.clipLoad` and `voice.clipPlay`).
private struct ClipFailureLine: View {
    let problem: Problem
    let tint: Color
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.words(problem))
                .font(.footnote)
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity, alignment: .leading)
            if problem.actions.contains(.tryAgain) {
                Button("Try Again", action: retry)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primaryText)
            }
        }
    }

    static func words(_ problem: Problem) -> String {
        [problem.headline, problem.cause].compactMap { $0 }.joined(separator: ". ")
    }

    /// The clips are one VoiceOver element each: the failure is read as its value, and the
    /// default action (play) tries again.
    static func accessibilityValue(_ clip: ClipModel) -> Text {
        if let failure = clip.failure { return Text(verbatim: words(failure)) }
        return clip.isPlaying ? Text("Playing, \(clip.timeLabel)") : Text(verbatim: "")
    }
}

/// A recording to save with Save Audio….
nonisolated struct AudioFileItem: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Audio) { item in SentTransferredFile(item.url) }
    }
}
