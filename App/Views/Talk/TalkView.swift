import AVFoundation
import HermesKit
import HermesMarkdown
import HermesPush
import SwiftUI
#if os(iOS)
import AVKit
#endif

/// Talk (`screens/iphone/talk.elyx`, `docs/voice.md` §4.3): the face in its rings, the state and
/// what's being said, and the call controls. Full screen wherever the window isn't regular-width
/// and wider than tall; there, and on the Mac, `TalkPanel` floats instead (§4.5). A window too
/// short to stack (the iPhone Duo's outer display, or an iPhone, on its side) puts the face in a
/// column beside the words and the controls (design `duoOuterLandscapeTalk`), and the
/// accessibility text sizes condense the call (`duoOuterTalkAx5`).
struct TalkScreen: View {
    let session: any TalkDisplay

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsTranscript = false
    @State private var size = CGSize.zero
    @GestureState private var dragDown: CGFloat = 0

    private var center: TalkCenter { .shared }
    private var showsCard: Bool { session.card != nil && (session.phase == .speaking || session.phase == .listening) }
    /// A card or an ask needs the room, so the words aren't cut to one line.
    private var needsRoom: Bool {
        session.phase == .approval || session.pendingRequest != nil && session.phase == .needsTyping || showsCard
            || session.problem != nil
    }
    private var arrangement: WindowLayout.TalkArrangement {
        WindowLayout.talkArrangement(
            width: size.width, height: size.height,
            isRegularWidth: widthClass == .regular, isCompactHeight: heightClass == .compact
        )
    }
    private var style: WindowLayout.TalkScreenStyle {
        .init(arrangement: arrangement, needsRoom: needsRoom, isAccessibilitySize: typeSize.isAccessibilitySize)
    }

    var body: some View {
        VStack(spacing: 0) {
            TalkTopBar(session: session, showsTranscript: $showsTranscript)
                .padding(.horizontal, 16)
                .padding(.top, 6)
            if let liveNotice = session.liveNotice {
                LiveNoticeBanner(notice: liveNotice, onAction: session.performLiveNoticeAction, onDismiss: session.dismissLiveNotice)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .transition(.opacity)
                    .onAppear { session.notePrivacyDisclosureShown() }
                    .onChange(of: liveNotice.id) { _, _ in session.notePrivacyDisclosureShown() }
            }
            #if DEBUG
            // `-HERMES_TALK_LATENCY YES`: from the end of speech to the first audio (`docs/voice.md` §12).
            if UserDefaults.standard.bool(forKey: "HERMES_TALK_LATENCY"), let talk = session as? TalkSession {
                HStack(spacing: 12) {
                    if let ready = talk.readyAfter {
                        Text("Listening after \(ready, format: .number.precision(.fractionLength(2))) s")
                            .foregroundStyle(ready < 1 ? Theme.success : Theme.danger)
                    }
                    if let latency = talk.lastLatency {
                        Text("First audio \(latency, format: .number.precision(.fractionLength(2))) s")
                            .foregroundStyle(latency < 2 ? Theme.success : Theme.danger)
                    }
                }
                .font(.caption.monospacedDigit())
            }
            #endif
            if arrangement == .sideBySide {
                HStack(spacing: 0) {
                    TalkFigure(session: session, size: 84)
                        .frame(width: 200)
                        .frame(maxHeight: .infinity)
                    VStack(spacing: 0) {
                        call
                    }
                    .frame(maxWidth: 384)
                }
                .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: 8)
                TalkFigure(session: session, size: style.compactFace ? 84 : 160)
                call
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: "talkScreen")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .background(Theme.canvas.ignoresSafeArea())
        .contentShape(Rectangle())
        // A tap anywhere stops the Bot, like talking over it.
        .onTapGesture { if session.phase == .speaking { session.interrupt() } }
        .offset(y: max(0, dragDown))
        .gesture(
            DragGesture(minimumDistance: 20)
                .updating($dragDown) { value, state, _ in
                    if value.translation.height > 0 { state = value.translation.height * 0.6 }
                }
                .onEnded { value in
                    if value.translation.height > 120 || value.predictedEndTranslation.height > 260 { center.isExpanded = false }
                }
        )
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : Theme.spring, value: session.phase)
        .animation(Theme.snappy, value: dragDown == 0)
        .accessibilityAction(.escape) { center.isExpanded = false }
        .sheet(isPresented: $showsTranscript) {
            TalkTranscript(session: session)
        }
        .sensoryFeedback(.start, trigger: session.startedAt)
    }

    /// The words, what's running, a card and the controls: under the face, or beside it.
    @ViewBuilder private var call: some View {
        let beside = arrangement == .sideBySide
        if beside { Spacer(minLength: 8) }
        TalkTexts(
            session: session, large: !style.compactFace, centered: !beside,
            captionLines: style.captionLines, showsHint: style.showsHint
        )
        .padding(.horizontal, beside ? 10 : 32)
        .padding(.top, beside ? 0 : style.compactFace ? 14 : 26)
        if session.isLoudRoom {
            VoiceIsolationButton()
                .padding(.top, 12)
                .transition(.opacity)
        }
        if let step = session.runningStep {
            StepChip(title: step.title, since: step.since)
                .padding(.top, beside ? 16 : 36)
                .transition(.opacity)
        }
        Spacer(minLength: 12)
        if showsCard, let card = session.card {
            CallCard(markdown: card, speaker: session.speakerName)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                // Its height before the spacers': otherwise they share the room out with it.
                .layoutPriority(1)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
        TalkBottom(session: session, showsLabels: style.showsButtonLabels, isCovered: showsTranscript, containerSize: size)
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
    }
}

/// The chevron (minimise), who and how long ("2:14 · Realtime"), and the transcript.
private struct TalkTopBar: View {
    let session: any TalkDisplay
    @Binding var showsTranscript: Bool

    var body: some View {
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
            .accessibilityHint("Keeps the call going while you read the chat")
            Spacer()
            VStack(spacing: 1) {
                Text(session.speakerName)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                TalkMeta(session: session)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Button {
                showsTranscript = true
            } label: {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .tint(nil)
            .accessibilityLabel("Transcript")
        }
        .foregroundStyle(Theme.primaryText)
    }
}

/// "2:14 · GPT-Live": the call's length counts by itself, without redrawing the screen.
struct TalkMeta: View {
    let session: any TalkDisplay

    var body: some View {
        HStack(spacing: 4) {
            if let started = session.startedAt {
                Text(timerInterval: started...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
                Text("·")
            }
            if session.isLiveMode {
                Image(systemName: "waveform")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(session.engineName)
        }
        .lineLimit(1)
    }
}

/// The face in its rings (`docs/bot-faces.md` §5.3): rings follow the microphone while listening,
/// the body squashes with the real output level while speaking, the face works while working.
struct TalkFigure: View {
    let session: any TalkDisplay
    var size: CGFloat = 160

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                .opacity(session.phase == .listening ? 0.6 : 1)
            if session.phase == .listening || session.phase == .connecting {
                TalkRings(session: session, size: size, color: session.figureAppearance.color, moves: !reduceMotion)
                    .transition(.opacity)
            }
            TalkFace(session: session, size: size, moves: !reduceMotion)
        }
        .frame(width: size * 1.9, height: size * 1.9)
        .accessibilityHidden(true)
    }
}

/// Only the face reads the output level (30 a second while speaking), so nothing else redraws.
private struct TalkFace: View {
    let session: any TalkDisplay
    let size: CGFloat
    let moves: Bool

    var body: some View {
        BotFace(
            appearance: session.figureAppearance, size: size, mood: mood,
            needsYou: session.phase == .approval || session.phase == .needsTyping,
            look: session.phase == .working ? nil : CGVector(dx: 0, dy: 0.3),
            voiceLevel: session.phase == .speaking && moves ? Double(session.outputLevel) : nil,
            dots: true
        )
    }

    private var mood: BotMood {
        switch session.phase {
        case .listening, .connecting, .question: .listening
        case .working: .working
        case .offline, .onHold, .reconnecting: .sleeping
        default: .idle
        }
    }
}

/// Three rings (`ring0`…`ring2`) that grow with the microphone's level.
/// Isolated so only the rings observe `inputLevel` (30 Hz while listening), never `TalkFigure`.
private struct TalkRings: View {
    let session: any TalkDisplay
    let size: CGFloat
    let color: Color
    let moves: Bool

    private var level: Float { session.isMuted ? 0 : session.inputLevel }

    var body: some View {
        let level = level
        ZStack {
            ForEach(Array([(1.875, 2.0, 0.35), (1.475, 2.0, 0.5), (1.1, 3.0, 0.8)].enumerated()), id: \.offset) { index, ring in
                Circle()
                    .strokeBorder(color.opacity(ring.2 * 0.35), lineWidth: ring.1)
                    .frame(width: size * ring.0, height: size * ring.0)
                    .scaleEffect(moves ? 1 + CGFloat(level) * (0.08 + 0.05 * CGFloat(index)) : 1)
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
    }
}

/// The state, the words (settled ink, the rest lighter) and a hint.
struct TalkTexts: View {
    let session: any TalkDisplay
    var large = true
    var centered = true
    /// The lines the words keep, the latest ones; `nil` for as many as their size allows.
    var captionLines: Int?
    var showsHint = true

    var body: some View {
        VStack(spacing: 10) {
            if let notice = session.notice {
                Text(notice)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onAppear { session.notePrivacyDisclosureShown() }
                    .onChange(of: notice) { _, _ in session.notePrivacyDisclosureShown() }
            }
            HStack(spacing: 6) {
                if case .reconnecting = session.phase {
                    Spinner()
                }
                Text(session.status)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .contentTransition(.opacity)
            }
            if session.showsCaptions || session.phase != .listening && session.phase != .speaking, let caption = session.caption {
                Text.caption(caption)
                    .font(large ? .title3 : .body)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(captionLines ?? (large ? 6 : 4))
                    // The latest words stay; Transcript has the rest.
                    .truncationMode(captionLines == nil ? .tail : .head)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if let answerHint = session.liveApprovalHint {
                LiveAnswerHintBadge(hint: answerHint)
            }
            if let note = session.setupNote {
                // Talk answers in this device's voice: why, and Set Up… (`docs/voice.md` §6.1).
                VoiceSetupNote(status: note, beforeOpening: { TalkCenter.shared.isExpanded = false })
                    .multilineTextAlignment(centered ? .center : .leading)
                    .padding(.horizontal, 24)
            }
            if showsHint, let hint = session.hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .multilineTextAlignment(centered ? .center : .leading)
            }
        }
        .frame(maxWidth: 520, alignment: centered ? .center : .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Solid `Theme.surface` notice card under the Talk header (`liveNotice`, `liveNoticeNous`,
/// `liveNoticeMovedOn`, `liveNoticeUnavailable`, `liveNoticeKeyRejected`; `docs/voice.md` §4.1a).
struct LiveNoticeBanner: View {
    let notice: LiveNotice
    let onAction: () -> Void
    let onDismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                Text(notice.message)
                    .font(.footnote)
                    .foregroundStyle(Theme.primaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notice")
            }
            if let title = notice.actionTitle {
                Button(action: onAction) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.inkForeground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil)
                        .background(Theme.ink, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }
}

/// Spoken-answer badge under an approval question in a live call (`liveAnswerHint`,
/// `liveAnswerHintFlagged`; `blocks/audio.elyx`).
struct LiveAnswerHintBadge: View {
    let hint: LiveApprovalHint
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let flagged = hint == .flagged
        let text = flagged
            ? String(localized: "Flagged: answer on the card")
            : String(localized: "Say yes or no")
        let symbol = flagged ? "exclamationmark.shield.fill" : "mic.fill"
        let tint: Color = flagged ? Theme.warning : Theme.secondaryText
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(text)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(text)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.controlFill, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A room as loud as the person (`docs/voice.md` §4.2): Voice Isolation hears only them. Apps can't
/// turn it on, so this opens the system's Mic Mode.
struct VoiceIsolationButton: View {
    var body: some View {
        Button(action: TalkActions.showMicrophoneModes) {
            Label("Use Voice Isolation", systemImage: "person.wave.2.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Theme.controlFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityHint("Opens Mic Mode, where Voice Isolation hears only your voice")
    }
}

/// The step running ("df -h /volume1 · 3 s"), a quiet chip.
private struct StepChip: View {
    let title: String
    let since: Date

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "hourglass")
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text("·")
                .foregroundStyle(Theme.tertiaryText)
            Text(timerInterval: since...Date.distantFuture, countsDown: false, showsHours: false)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: 48, alignment: .leading)
        }
        .foregroundStyle(Theme.primaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.controlFill, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// "Hermes showed you a card": the table or code the reply put in the chat (`talkCard`). It's as
/// tall as what it shows, up to 204 pt; anything taller scrolls inside it.
private struct CallCard: View {
    let markdown: String
    let speaker: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Text("\(speaker) showed you a card")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
            HuggingHeight(limit: 204) {
                ScrollView {
                    MarkdownView(text: markdown)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Theme.surface, in: shape)
            .clipShape(shape)
        }
        .accessibilityElement(children: .contain)
    }
}

/// As tall as its content, up to `limit`, and shorter still when that's all the room there is.
/// (A `maxHeight` frame takes all the height it's offered up to its limit, however short the
/// content.)
private nonisolated struct HuggingHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, limit, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The controls, or what replaces them: the approval card, a request card, Open Settings, Try Again.
private struct TalkBottom: View {
    let session: any TalkDisplay
    var showsLabels = true
    var isCovered = false
    var containerSize: CGSize = .zero

    var body: some View {
        switch session.phase {
        case .noMicrophone, .offline, .failed:
            if let problem = session.problem {
                VStack(spacing: 14) {
                    TalkProblem(session: session, problem: problem)
                        .id(TalkProblem.key(problem))
                        .padding(.horizontal, 12)
                    if session.phase == .noMicrophone {
                        ChoiceButtons(
                            primary: String(localized: "Open Settings"), primaryAction: TalkActions.openSettings,
                            secondary: String(localized: "Type Instead"), secondaryAction: { TalkActions.type(session) }
                        )
                    } else {
                        // The card has Try Again and the fix; leaving is Talk's own.
                        ChoiceButtons(secondary: String(localized: "End"), secondaryAction: TalkCenter.shared.end)
                    }
                }
            }
        case .approval:
            if let approval = session.pendingApproval {
                TalkApprovalSlot(
                    approval: approval,
                    session: session,
                    isCovered: isCovered,
                    containerSize: containerSize
                )
                    .id(approval.id)
                    .padding(14)
                    .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
            }
        case .needsTyping:
            if let request = session.pendingRequest {
                if let chat = session.chat {
                    RequestCard(request: request, conversation: chat)
                        .id(request.id)
                        .padding(14)
                        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
                }
            }
        default:
            if let problem = session.problem {
                // Lost words (`voice.transcribeLost`): the call goes on, with Try Again above it.
                VStack(spacing: 14) {
                    TalkProblem(session: session, problem: problem)
                        .id(TalkProblem.key(problem))
                        .padding(.horizontal, 12)
                    CallControls(session: session, showsLabels: showsLabels)
                }
            } else {
                CallControls(session: session, showsLabels: showsLabels)
            }
        }
    }
}

private struct ChoiceButtons: View {
    var primary: String?
    var primaryAction: () -> Void = {}
    let secondary: String
    let secondaryAction: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if let primary {
                Button(action: primaryAction) {
                    Text(primary)
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .inkFilledButton()
            }
            Button(action: secondaryAction) {
                Text(secondary)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Theme.controlFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle())
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
    }
}

/// `callControls`: Mute, the audio route, Type, Captions, End, on a glass bar.
struct CallControls: View {
    let session: any TalkDisplay
    var compact = false
    /// At the accessibility text sizes the labels give way; a long press shows each in the Large
    /// Content Viewer and VoiceOver reads them as before (`docs/voice.md` §4.5).
    var showsLabels = true

    var body: some View {
        HStack(spacing: compact ? 4 : 6) {
            CallButton(
                symbol: session.isMuted ? "mic.slash.fill" : "mic.fill",
                label: session.isMuted ? "Muted" : "Mute",
                isOn: session.isMuted, compact: compact, showsLabel: showsLabels,
                action: session.toggleMute
            )
            .accessibilityLabel(session.isMuted ? "Unmute" : "Mute")
            .keyboardShortcut(.space, modifiers: [])
            #if os(iOS)
            RouteControl(session: session, compact: compact, showsLabel: showsLabels)
            #endif
            if !compact {
                CallButton(symbol: "keyboard", label: "Type", compact: compact, showsLabel: showsLabels) { TalkActions.type(session) }
                    .accessibilityHint("Minimises the call and puts the cursor in the field")
            }
            CallButton(symbol: session.showsCaptions ? "captions.bubble.fill" : "captions.bubble", label: "Captions",
                       isOn: false, compact: compact, showsLabel: showsLabels) { session.showsCaptions.toggle() }
                .accessibilityValue(session.showsCaptions ? Text("On") : Text("Off"))
            CallButton(symbol: "phone.down.fill", label: "End", tint: Theme.danger, compact: compact,
                       showsLabel: showsLabels, action: TalkCenter.shared.end)
                .accessibilityLabel("End call")
        }
        .padding(.top, compact ? 0 : 12)
        .padding(.horizontal, compact ? 0 : 10)
        .padding(.bottom, compact ? 0 : 10)
        .modifier(GlassBar(isOn: !compact))
    }
}

private struct GlassBar: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.glassEffect(.regular, in: .rect(cornerRadius: 36))
        } else {
            content
        }
    }
}

/// A round control with its label under it (44 pt or more, `docs/voice.md` §9).
struct CallButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var isOn = false
    var tint: Color?
    var compact = false
    var showsLabel = true
    let action: () -> Void

    private var diameter: CGFloat { compact ? 44 : 56 }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 17 : 20, weight: .medium))
                    .foregroundStyle(tint != nil || isOn ? Theme.inkForeground : Theme.primaryText)
                    .frame(width: diameter, height: diameter)
                    .background(tint ?? (isOn ? Theme.ink : Theme.controlFill), in: Circle())
                    .contentTransition(.symbolEffect(.replace))
                if showsLabel {
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(width: compact ? 54 : 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

#if os(iOS)
/// The audio route: shows where the call is (AirPods, Speaker, iPhone) and opens the system's
/// picker. An iPad has no earpiece, and the picker never offers one there.
private struct RouteControl: View {
    let session: any TalkDisplay
    let compact: Bool
    var showsLabel = true

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(Theme.controlFill)
                Image(systemName: symbol)
                    .font(.system(size: compact ? 17 : 20, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                RoutePicker()
                    .opacity(0.02)
            }
            .frame(width: compact ? 44 : 56, height: compact ? 44 : 56)
            if showsLabel {
                Text(name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(width: compact ? 54 : 64)
        .accessibilityShowsLargeContentViewer { Label(name, systemImage: symbol) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Audio: \(name)")
        .accessibilityHint("Chooses where the call plays")
    }

    private var route: AudioRoute { session.route }

    private var name: String {
        switch route.output {
        case .bluetooth, .headphones: route.name.contains("AirPods") ? "AirPods" : route.name
        case .receiver: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        case .speaker: String(localized: "Speaker")
        case .car: String(localized: "Car")
        case .airPlay: route.name
        default: String(localized: "Audio")
        }
    }

    private var symbol: String {
        switch route.output {
        case .bluetooth: route.name.contains("AirPods") ? "airpods.pro" : "headphones"
        case .headphones: "headphones"
        case .receiver: "iphone"
        case .car: "car.fill"
        case .airPlay: "airplayaudio"
        default: "speaker.wave.2.fill"
        }
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif

/// What the controls do beyond the session.
enum TalkActions {
    /// Type: minimise and put the cursor in the call's composer ("Type into the call").
    static func type(_ session: any TalkDisplay) {
        TalkCenter.shared.isExpanded = false
        TalkCenter.shared.typeRequests += 1
    }

    /// The system's Mic Mode (Voice Isolation, Wide Spectrum), for this call's microphone.
    static func showMicrophoneModes() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    static func openSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
        #endif
    }
}

/// The iPad landscape panel (`ipadTalk`) and the Mac window (`macTalk`): the face in its rings,
/// the name and state, what's said, and Mute, Audio, Captions, End. Every state has its buttons.
struct TalkPanel: View {
    let session: any TalkDisplay

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isAX: Bool {
        #if os(iOS)
        typeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if isAX {
                ScrollView {
                    panelBody
                        .padding(18)
                }
                .frame(width: 420)
                .frame(maxHeight: 520)
            } else {
                panelBody
                    .padding(18)
                    .frame(width: 340)
            }
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { if session.phase == .speaking { session.interrupt() } }
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : Theme.spring, value: session.phase)
        .accessibilityElement(children: .contain)
        // "Talking with Hermes, Listening" (design `duoInnerLandscapeTalk`).
        .accessibilityLabel("Talking with \(session.speakerName)")
        .accessibilityValue(session.status)
    }

    @ViewBuilder private var panelBody: some View {
        VStack(spacing: 12) {
            TalkFigure(session: session, size: isAX ? 72 : 84)
                .frame(height: isAX ? 128 : 150)
            VStack(spacing: 2) {
                Text(session.speakerName)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                HStack(spacing: 4) {
                    if case .reconnecting = session.phase {
                        Spinner()
                    }
                    Text(session.status + " ·")
                    TalkMeta(session: session)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(isAX ? 2 : 1)
                .multilineTextAlignment(.center)
            }
            if let liveNotice = session.liveNotice {
                LiveNoticeBanner(notice: liveNotice, onAction: session.performLiveNoticeAction, onDismiss: session.dismissLiveNotice)
                    .onAppear { session.notePrivacyDisclosureShown() }
                    .onChange(of: liveNotice.id) { _, _ in session.notePrivacyDisclosureShown() }
            }
            // The same notice and setup note as the full screen's (`docs/voice.md` §6.1).
            if let notice = session.notice {
                Text(notice)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onAppear { session.notePrivacyDisclosureShown() }
                    .onChange(of: notice) { _, _ in session.notePrivacyDisclosureShown() }
            }
            if let note = session.setupNote {
                VoiceSetupNote(status: note, beforeOpening: { TalkCenter.shared.isExpanded = false })
                    .multilineTextAlignment(.center)
            }
            if let caption = session.caption, session.showsCaptions || session.phase != .listening {
                Text.caption(caption)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .lineLimit(isAX ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if let answerHint = session.liveApprovalHint {
                LiveAnswerHintBadge(hint: answerHint)
            }
            if session.isLoudRoom, session.phase == .speaking || session.phase == .listening {
                Text("It’s loud here. Tap to interrupt.")
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                VoiceIsolationButton()
            }
            panelBottom
        }
    }

    @ViewBuilder private var panelBottom: some View {
        switch session.phase {
        case .approval:
            // On iPad and Mac the approval card docks above the composer beside `TalkPanel`, while
            // the panel shows the question, hint (`LiveAnswerHintBadge`) and call controls
            // (`docs/voice.md` §4.1a: `ipadTalkLiveApproval`, `macTalkLiveApproval`).
            CallControls(session: session, compact: true, showsLabels: !isAX)
        case .needsTyping:
            if let request = session.pendingRequest, let chat = session.chat {
                RequestCard(request: request, conversation: chat)
                    .id(request.id)
            }
        case .noMicrophone, .offline, .failed:
            if let problem = session.problem {
                TalkProblem(session: session, problem: problem)
                    .id(TalkProblem.key(problem))
                if session.phase == .noMicrophone {
                    PanelButtons(
                        primary: String(localized: "Open Settings"), action: TalkActions.openSettings,
                        secondary: String(localized: "Type Instead"), secondaryAction: { TalkActions.type(session) })
                } else {
                    PanelButtons()
                }
            }
        default:
            if let problem = session.problem {
                TalkProblem(session: session, problem: problem)
                    .id(TalkProblem.key(problem))
            }
            CallControls(session: session, compact: true, showsLabels: !isAX)
        }
    }
}

/// Renders `ApprovalCard` inside `TalkScreen` and reports actual foreground visibility,
/// sheet-cover state, ancestor bounds clipping and `CodeBox` overflow back to `TalkSession` so
/// spoken yes/no is enabled only when the full `VisibleText` command is on screen and unobstructed.
private struct TalkApprovalSlot: View {
    let approval: ApprovalRequest
    let session: any TalkDisplay
    let isCovered: Bool
    let containerSize: CGSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var presentationToken = UUID()
    @State private var measuredOverflow: Bool?
    @State private var cardCovered = false
    @State private var cardFrame: CGRect = .zero

    private var visibleCommand: String {
        approval.command.map { VisibleText.of($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }

    private var isForegroundVisible: Bool {
        scenePhase == .active && TalkCenter.shared.isExpanded && !TalkCenter.shared.usesPanelPresentation
    }

    private var isClippedByAncestor: Bool {
        guard containerSize.width > 0, containerSize.height > 0, !cardFrame.isEmpty else { return true }
        let bounds = CGRect(origin: .zero, size: containerSize).insetBy(dx: -1, dy: -1)
        return !bounds.contains(cardFrame)
    }

    private func report() {
        let covered = isCovered || cardCovered
        let hasLayout = containerSize.width > 0 && containerSize.height > 0 && !cardFrame.isEmpty
        // Distinguish pending initial measurement from a settled ineligible card so spoken
        // authorization stays off while measuring without emitting a premature card-only prompt.
        let measurementPending = !visibleCommand.isEmpty && isForegroundVisible && !covered
            && (measuredOverflow == nil || !hasLayout)
        // Until `CodeBox` measures the command height, treat it as overflowing so spoken allow is
        // never enabled before layout confirms the full command fits.
        let overflows = visibleCommand.isEmpty ? true : (measuredOverflow ?? true)
        session.reportApprovalPresentation(
            id: approval.id,
            presentationToken: presentationToken,
            visibleCommand: visibleCommand,
            commandOverflows: overflows,
            isForegroundVisible: isForegroundVisible,
            isCovered: covered,
            isClippedByAncestor: isClippedByAncestor,
            isMeasurementPending: measurementPending
        )
    }

    var body: some View {
        ApprovalCard(
            approval: approval,
            asker: session.speakerName,
            onChoice: { choice in session.respond(choice, to: approval) },
            onCommandOverflowChange: { overflows in
                measuredOverflow = overflows
                report()
            },
            onCoverChange: { covered in
                cardCovered = covered
                report()
            }
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("talkScreen")) } action: { frame in
            cardFrame = frame
            report()
        }
        .onAppear { report() }
        .onChange(of: approval) { _, _ in
            presentationToken = UUID()
            measuredOverflow = nil
            report()
        }
        .onChange(of: scenePhase) { _, _ in report() }
        .onChange(of: TalkCenter.shared.isExpanded) { _, _ in report() }
        .onChange(of: TalkCenter.shared.usesPanelPresentation) { _, _ in report() }
        .onChange(of: isCovered) { _, _ in report() }
        .onChange(of: containerSize) { _, _ in report() }
        .onDisappear { session.clearApprovalPresentation(id: approval.id, presentationToken: presentationToken) }
    }
}

/// The panel's own buttons under a problem card: the fix Talk does itself, End, and Type Instead.
private struct PanelButtons: View {
    var primary: String?
    var action: () -> Void = {}
    var secondary: String?
    var secondaryAction: () -> Void = {}

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if let primary {
                    Button(action: action) {
                        Text(primary)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .inkFilledButton()
                }
                Button(action: TalkCenter.shared.end) {
                    Text("End")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Theme.danger, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("End call")
            }
            if let secondary {
                Button(action: secondaryAction) {
                    Text(secondary)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Theme.controlFill, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
    }
}

/// What stopped Talk, why and how to fix it, on the shared error card (`docs/voice.md` §4.3,
/// `docs/errors.md` §9.1). The card does Try Again and the gateway's fixes; a missing microphone
/// keeps Talk's own Open Settings, which opens the Mac's Microphone pane, so its card has none.
private struct TalkProblem: View {
    @State private var presenter: ProblemPresenter

    init(session: any TalkDisplay, problem: Problem) {
        let shown = session.phase == .noMicrophone
            ? problem.withoutButtons
            : problem.keepingActions(where: Self.handles)
        _presenter = State(initialValue: ProblemPresenter(
            problem: shown, context: Problem.Context(device: VoiceSetup.deviceKind),
            onAction: { [weak session] action in
                guard let session else { return }
                Self.perform(action, session: session)
            }))
    }

    var body: some View {
        ProblemCard(presenter: presenter)
    }

    /// A new problem gets a new card, so its presenter holds the problem shown.
    static func key(_ problem: Problem) -> String {
        [problem.id, problem.headline, problem.cause ?? ""].joined(separator: "|")
    }

    /// The actions Talk can do: try the turn again, or put the call away and edit the gateway.
    private static func handles(_ action: Problem.Action) -> Bool {
        switch action {
        case .tryAgain, .retry, .checkAgain, .editGateway, .editBackend, .editSignIn, .signIn, .access: true
        // The card does these itself.
        case .copyDetails, .copySteps, .learnMore: true
        default: false
        }
    }

    private static func perform(_ action: Problem.Action, session: any TalkDisplay) {
        switch action {
        case .tryAgain, .retry, .checkAgain:
            session.retry()
        case .editGateway, .editBackend, .editSignIn, .signIn, .access:
            TalkCenter.shared.isExpanded = false
            TalkCenter.shared.setupRequest = .setUpBotMode
        default:
            break
        }
    }
}

/// The call's words so far (`docs/voice.md` §9: captions one tap away): the chat's messages
/// since the call started.
private struct TalkTranscript: View {
    let session: any TalkDisplay
    @Environment(\.dismiss) private var dismiss

    private var lines: [TalkLine] { session.transcriptLines }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(lines, id: \.id) { line in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(line.isUser ? String(localized: "You") : session.speakerName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.secondaryText)
                            Text(line.text)
                                .font(.body)
                                .foregroundStyle(Theme.primaryText)
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if !session.heard.isEmpty {
                        Text(session.heard)
                            .font(.body)
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Transcript")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension Text {
    /// The call's words: what's settled in ink, the rest lighter.
    static func caption(_ caption: (settled: String, lighter: String)) -> Text {
        Text("\(Text(caption.settled).foregroundStyle(Theme.primaryText))\(Text(caption.lighter).foregroundStyle(Theme.tertiaryText))")
    }
}
