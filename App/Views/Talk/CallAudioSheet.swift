import AVFoundation
import AVKit
import HermesKit
import SwiftUI

/// Audio & Voice in a call (`callAudioSheet`, `docs/voice.md` §4.3c): the live voice and its
/// voice, captions and output, and the Mic Mode, changed without leaving the call. The call keeps
/// running underneath.
struct CallAudioSheet: View {
    let session: any TalkDisplay

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TalkPreferences.Key.useHermesVoiceOnThisDevice) private var useHermesVoice = false
    @State private var voiceModel: BotVoiceModel?
    @State private var enginePage: VoiceLiveEngine?
    @State private var micMode = AVCaptureDevice.activeMicrophoneMode
    @State private var saveFailure: SaveFailure?

    private var settings: CallVoiceSettings? { session.voiceSettings }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        voiceSection
                        soundSection
                        microphoneSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 20)
                }
            }
            .background(Theme.sheetBackground)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(item: $enginePage) { engine in
                if let settings {
                    enginePageView(engine, settings: settings)
                }
            }
        }
        .transaction { if reduceMotion { $0.animation = nil } }
        .task { await load() }
        .task { await followMicMode() }
        .onChange(of: useHermesVoice) { session.reconnectVoice() }
        .alert(saveFailure?.headline ?? "", isPresented: Binding(get: { saveFailure != nil }, set: { if !$0 { saveFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveFailure?.message ?? "")
        }
    }

    /// The sheet's own header, as a popover on the Mac has no bar to put a title in.
    private var header: some View {
        HStack {
            Text("Audio & Voice")
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            Button("Done") { dismiss() }
                .font(.body.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func enginePageView(_ engine: VoiceLiveEngine, settings: CallVoiceSettings) -> some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            Button { enginePage = nil } label: {
                Label("Audio & Voice", systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            LiveVoiceEngineView(setup: settings.setup, profile: settings.profile, engine: engine, voiceModel: voiceModel)
        }
        .toolbar(.hidden)
        #else
        LiveVoiceEngineView(setup: settings.setup, profile: settings.profile, engine: engine, voiceModel: voiceModel)
            .toolbar(.visible, for: .navigationBar)
        #endif
    }

    // MARK: Voice

    private var voiceSection: some View {
        AudioSection(title: "Voice", footer: "Changing either reconnects the call. What was said stays in the chat.") {
            liveVoiceRow
            AudioRowDivider()
            AudioRow(title: "Use Hermes Voice on this device") {
                Toggle("Use Hermes Voice on this device", isOn: $useHermesVoice)
                    .labelsHidden()
            }
            if let voiceChoice {
                AudioRowDivider()
                voiceRow(voiceChoice)
            }
        }
    }

    @ViewBuilder
    private var liveVoiceRow: some View {
        if let settings, settings.setup.liveStatus(for: settings.profile) != nil {
            Menu {
                modeMenu(settings)
            } label: {
                AudioRow(symbol: "waveform", title: "Live voice", value: session.engineName) {
                    MenuChevron()
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityHint("Changes the voice the call runs on")
        } else {
            AudioRow(symbol: "waveform", title: "Live voice", value: session.engineName)
        }
    }

    /// Auto, the engines and Hermes Voice, each with its status word. An engine that isn't ready
    /// opens its page instead of being chosen (§6.2).
    @ViewBuilder
    private func modeMenu(_ settings: CallVoiceSettings) -> some View {
        let setup = settings.setup
        let live = setup.liveStatus(for: settings.profile)
        let mode = setup.liveConfig(for: settings.profile).voiceChatMode
        let isLegacy = live?.listsEngines == false
        let infos = setup.liveEngineInfos(for: settings.profile)
        if !isLegacy {
            ModeMenuItem(title: autoTitle(live), detail: nil, isCurrent: mode == "auto") { choose("auto") }
        }
        ForEach(infos.filter { !isLegacy || $0.engine == .gptLive }) { info in
            ModeMenuItem(title: info.engine.title, detail: info.state.word, isCurrent: mode == info.engine.rawValue) {
                if info.state == .ready {
                    choose(info.engine.rawValue)
                } else {
                    enginePage = info.engine
                }
            }
        }
        ModeMenuItem(title: String(localized: "Hermes Voice"), detail: nil, isCurrent: mode == "chained") { choose("chained") }
    }

    private func autoTitle(_ live: VoiceLiveStatus?) -> String {
        guard let live else { return String(localized: "Auto") }
        if let engine = live.engine, live.available {
            return String(localized: "Auto · \(engine.title)")
        }
        return String(localized: "Auto · none ready")
    }

    private func choose(_ mode: String) {
        guard let settings, mode != settings.setup.liveConfig(for: settings.profile).voiceChatMode else { return }
        Task {
            if await settings.setup.setVoiceChatMode(mode, profile: settings.profile) {
                session.reconnectVoice()
            } else {
                saveFailure = .taken(from: settings.setup)
            }
        }
    }

    /// What a change in the sheet came to. Only a saved change reconnects the call; a failed one
    /// says why and leaves the call on the voice it has.
    private enum SaveResult {
        case saved, unchanged
        case failed(SaveFailure)
    }

    /// What the Voice row offers: the running engine's voices, or Hermes Voice's provider's.
    private struct VoiceChoice {
        let value: String
        let voices: [BotVoiceModel.Voice]
        let selected: String?
        let save: (String) async -> SaveResult
    }

    private var voiceChoice: VoiceChoice? {
        guard let settings else { return nil }
        if let engine = settings.runningEngine {
            let info = settings.setup.liveEngineInfos(for: settings.profile).first { $0.engine == engine }
            let usesChatGPT = info?.usesChatGPTVoices ?? false
            let voices = voiceModel?.liveVoices(for: engine, usesChatGPT: usesChatGPT)
                ?? (engine == .gptLive
                    ? (usesChatGPT ? BotVoiceModel.chatGPTVoices : BotVoiceModel.realtimeVoices)
                    : engine.voices.map { BotVoiceModel.Voice(id: $0, name: engine == .geminiLive ? $0 : $0.capitalized) })
            let stored = settings.setup.liveConfig(for: settings.profile).voice(for: engine)
            let selected = LiveVoiceEngineView.resolvedVoiceID(stored: stored, in: voices, engine: engine, usesChatGPT: usesChatGPT)
            let name = voices.first { $0.id.caseInsensitiveCompare(selected) == .orderedSame }?.name
                ?? (engine == .geminiLive ? selected : selected.capitalized)
            return VoiceChoice(value: name, voices: voices, selected: selected) { id in
                await settings.setup.setEngineVoice(engine, voice: id, profile: settings.profile)
                    ? .saved : .failed(.taken(from: settings.setup))
            }
        }
        guard let voiceModel else { return nil }
        let provider = voiceModel.providerID
        return VoiceChoice(value: voiceModel.voiceTitle, voices: voiceModel.voices, selected: voiceModel.voice) { id in
            if await voiceModel.setVoice(id, for: provider) { return .saved }
            guard let failure = voiceModel.failure else { return .unchanged }
            return .failed(SaveFailure(headline: String(localized: "Couldn't Change the Voice"), message: failure))
        }
    }

    @ViewBuilder
    private func voiceRow(_ choice: VoiceChoice) -> some View {
        if choice.voices.isEmpty {
            AudioRow(symbol: "person.wave.2", title: "Voice", value: choice.value)
        } else {
            Menu {
                ForEach(choice.voices) { voice in
                    let isCurrent = choice.selected?.caseInsensitiveCompare(voice.id) == .orderedSame
                    ModeMenuItem(title: voice.name, detail: voice.detail, isCurrent: isCurrent) {
                        guard !isCurrent else { return }
                        Task {
                            switch await choice.save(voice.id) {
                            case .saved: session.reconnectVoice()
                            case .unchanged: break
                            case .failed(let failure): saveFailure = failure
                            }
                        }
                    }
                }
            } label: {
                AudioRow(symbol: "person.wave.2", title: "Voice", value: choice.value) {
                    MenuChevron()
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityHint("Changes the Bot's voice")
        }
    }

    // MARK: Sound

    private var soundSection: some View {
        AudioSection(title: "Sound", footer: nil) {
            AudioRow(symbol: "captions.bubble", title: "Captions") {
                Toggle("Captions", isOn: Binding(get: { session.showsCaptions }, set: { session.showsCaptions = $0 }))
                    .labelsHidden()
            }
            AudioRowDivider()
            AudioRow(symbol: session.route.callSymbol, title: "Output", value: session.route.callName, tileIsInk: true) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
            // Apps can't pick a Bluetooth route themselves: the system's own picker, over the whole
            // row, does the choosing, and the row follows the route change.
            .overlay { RoutePicker().opacity(0.02) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Output, \(session.route.callName)")
            .accessibilityHint("Chooses where the call plays")
        }
    }

    // MARK: Microphone

    private var microphoneSection: some View {
        AudioSection(title: "Microphone", footer: "Voice Isolation keeps the room out of what Hermes hears. Opens the system's Mic Mode.") {
            Button(action: TalkActions.showMicrophoneModes) {
                AudioRow(symbol: "mic.fill", title: "Mic Mode", value: micMode.title) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Mic Mode, \(micMode.title)")
            .accessibilityHint("Opens the system's Mic Mode")
        }
    }

    // MARK: Loading

    private func load() async {
        guard let settings else { return }
        if voiceModel == nil, let backend = settings.backend {
            let model = BotVoiceModel(backend: backend, profile: settings.profile, title: session.speakerName, setup: settings.setup)
            voiceModel = model
            await model.load()
        }
        await settings.setup.checkIfStale(profile: settings.profile)
    }

    /// The system's Mic Mode panel changes the mode outside the app, so the row reads it again
    /// while the sheet is open; the task ends with the sheet.
    private func followMicMode() async {
        while !Task.isCancelled {
            let mode = AVCaptureDevice.activeMicrophoneMode
            if mode != micMode { micMode = mode }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

// MARK: Parts

/// Why a change in the sheet didn't save, shown over the sheet until it's dismissed.
private struct SaveFailure {
    let headline: String
    let message: String

    /// Takes the setup's own problem, so Voice settings doesn't show it again later.
    static func taken(from setup: VoiceSetup) -> SaveFailure {
        let problem = setup.fixError
        setup.fixError = nil
        return SaveFailure(
            headline: problem?.headline ?? String(localized: "Couldn't Change It"),
            message: problem?.explanation ?? String(localized: "Check the gateway and try again.")
        )
    }
}

/// A titled card of rows, with its footer under it.
private struct AudioSection<Rows: View>: View {
    let title: LocalizedStringKey
    let footer: LocalizedStringKey?
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, 14)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows }
                .background(Theme.sheetCell, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
            }
        }
    }
}

/// A row: its 28 pt tile, the title, the value and what it opens. At the accessibility sizes the
/// value goes under the title.
private struct AudioRow<Accessory: View>: View {
    var symbol: String?
    let title: LocalizedStringKey
    var value: String?
    var tileIsInk = false
    @ViewBuilder var accessory: Accessory

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tileIsInk ? Theme.inkForeground : Theme.primaryText)
                    .frame(width: 28, height: 28)
                    .background(tileIsInk ? Theme.ink : Theme.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    valueText
                }
                Spacer(minLength: 8)
            } else {
                titleText
                Spacer(minLength: 8)
                valueText
            }
            accessory
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var titleText: some View {
        Text(title)
            .font(.body)
            .foregroundStyle(Theme.primaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var valueText: some View {
        if let value {
            Text(value)
                .font(.body)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
    }
}

extension AudioRow where Accessory == EmptyView {
    init(symbol: String? = nil, title: LocalizedStringKey, value: String? = nil, tileIsInk: Bool = false) {
        self.init(symbol: symbol, title: title, value: value, tileIsInk: tileIsInk) { EmptyView() }
    }
}

/// Between rows only under Increase Contrast; otherwise the card's rows sit on spacing alone.
private struct AudioRowDivider: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if contrast == .increased {
            Rectangle()
                .fill(Theme.separator)
                .frame(height: 1)
                .padding(.leading, 54)
        }
    }
}

private struct MenuChevron: View {
    var body: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.tertiaryText)
            .accessibilityHidden(true)
    }
}

/// A menu choice with its status word under it and a check on the current one.
private struct ModeMenuItem: View {
    let title: String
    let detail: String?
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isCurrent {
                Label {
                    Text(title)
                    if let detail { Text(detail) }
                } icon: {
                    Image(systemName: "checkmark")
                }
            } else {
                Text(title)
                if let detail { Text(detail) }
            }
        }
    }
}

// MARK: Route

extension AudioRoute {
    /// The route as the call names it: AirPods, iPhone, Speaker, or the device's own name.
    var callName: String {
        switch output {
        case .bluetooth, .headphones: name.contains("AirPods") ? "AirPods" : name
        #if os(iOS)
        case .receiver: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
        case .speaker:
            #if os(macOS)
            name.isEmpty ? String(localized: "Speaker") : name
            #else
            String(localized: "Speaker")
            #endif
        case .car: String(localized: "Car")
        case .airPlay: name
        default: name.isEmpty ? String(localized: "Audio") : name
        }
    }

    var callSymbol: String {
        switch output {
        case .bluetooth: name.contains("AirPods") ? "airpods.pro" : "headphones"
        case .headphones: "headphones"
        case .receiver: "iphone"
        case .car: "car.fill"
        case .airPlay: "airplayaudio"
        default: "speaker.wave.2.fill"
        }
    }
}

/// The system's route picker, its glyph cleared, over a control so a tap there opens its list.
#if os(iOS)
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
struct RoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        for state in [AVRoutePickerView.ButtonState.normal, .normalHighlighted, .active, .activeHighlighted] {
            picker.setRoutePickerButtonColor(.clear, for: state)
        }
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
#endif

extension AVCaptureDevice.MicrophoneMode {
    var title: String {
        switch self {
        case .standard: String(localized: "Standard")
        case .voiceIsolation: String(localized: "Voice Isolation")
        case .wideSpectrum: String(localized: "Wide Spectrum")
        @unknown default: String(localized: "Standard")
        }
    }
}

// MARK: The call's Audio control

/// Audio on the call's controls: the route on iPhone and iPad, "Audio" on the Mac. It opens Audio
/// & Voice, as a sheet on the full-screen call and a popover from the panel and the Mac's window.
struct AudioControl: View {
    let session: any TalkDisplay
    let compact: Bool
    var showsLabel = true

    @State private var isPresented = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var center: TalkCenter { .shared }

    var body: some View {
        CallButton(symbol: symbol, label: label, compact: compact, showsLabel: showsLabel) { isPresented = true }
            .accessibilityLabel(accessibilityName)
            .accessibilityHint("Opens Audio & Voice")
            .modifier(AudioPresentation(isPresented: $isPresented, asPopover: usesPopover, session: session))
            .onChange(of: center.wantsAudioSheet, initial: true) { _, wants in
                guard wants else { return }
                center.wantsAudioSheet = false
                isPresented = true
            }
    }

    private var usesPopover: Bool {
        #if os(macOS)
        true
        #else
        compact
        #endif
    }

    private var symbol: String {
        #if os(macOS)
        "speaker.wave.2"
        #else
        session.route.callSymbol
        #endif
    }

    private var label: LocalizedStringKey {
        #if os(macOS)
        "Audio"
        #else
        "\(session.route.callName)"
        #endif
    }

    private var accessibilityName: Text {
        Text("Audio: \(session.route.callName)")
    }
}

private struct AudioPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let asPopover: Bool
    let session: any TalkDisplay
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if asPopover {
            content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
                CallAudioSheet(session: session)
                    #if os(macOS)
                    .frame(width: 380, height: 560)
                    #else
                    // Ideal, not fixed: the iPad has less room above the panel's controls, and a
                    // fixed height would run past the popover's top.
                    .frame(idealWidth: 380, idealHeight: 560)
                    #endif
                    .presentationCompactAdaptation(.sheet)
                    .presentationDetents(detents)
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                CallAudioSheet(session: session)
                    .presentationDetents(detents)
                    .presentationBackground(Theme.sheetBackground)
            }
        }
    }

    private var detents: Set<PresentationDetent> {
        typeSize.isAccessibilitySize ? [.large] : [.medium, .large]
    }
}
