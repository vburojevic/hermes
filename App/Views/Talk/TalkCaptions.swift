import HermesKit
import SwiftUI

/// Both sides of the call as words (`talkCaptions`, `talkCaptionsPanel`, `docs/voice.md` §4.3a):
/// bottom-aligned, newest at the bottom, older lines sliding up under a fade. A tap opens the
/// live Transcript.
struct TalkCaptions: View {
    enum Mode {
        /// Full-screen Talk on iPhone and iPad: the last lines, up to 236 pt tall and never under
        /// 96 pt when they need it, so a card, an ask and the controls keep their room.
        case full
        /// Beside the face in compact height: the latest two lines.
        case compact
        /// The iPad panel and the Mac window: the latest line of each side, up to 176 pt.
        case panel
    }

    let session: any TalkDisplay
    var mode = Mode.full
    let openTranscript: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var contentHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    private var isAX: Bool { typeSize.isAccessibilitySize }
    private var maxHeight: CGFloat { mode == .panel ? 176 : 236 }
    /// What the words keep when the screen is short: about three lines and their label, or two
    /// lines beside the face. The accessibility sizes' two lines always stay whole.
    private var minHeight: CGFloat { isAX ? maxHeight : mode == .compact ? 50 : 96 }
    /// Never more than a third of what shows, so the latest lines stay clear of it.
    private var fade: CGFloat {
        min(contrast == .increased ? 32 : mode == .panel ? 40 : 64, shownHeight / 3)
    }

    private var lines: [CaptionLine] {
        let all = CallCaptions.lines(history: session.transcriptLines, live: session.liveCaption, limit: 6)
        switch mode {
        case .full where isAX, .compact where isAX:
            // The latest speaker alone, two whole lines of it (§4.5).
            return Array(all.suffix(1))
        case .full: return all
        case .compact: return Array(all.suffix(2))
        case .panel:
            let latest = CallCaptions.latestOfEachSide(all)
            return typeSize >= .accessibility5 ? Array(latest.suffix(1)) : latest
        }
    }

    var body: some View {
        let lines = lines
        CaptionsHeight(shortest: minHeight, tallest: maxHeight, fills: mode == .panel) {
            VStack(alignment: .leading, spacing: mode == .panel ? 12 : 16) {
                ForEach(lines) { line in
                    CaptionRow(line: line, session: session, mode: mode, isAX: isAX)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
        .clipped()
        .mask {
            // Lines leaving the top pass under the fade; nothing fades while they all fit.
            VStack(spacing: 0) {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.45), location: 0.5),
                                       .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: contentHeight > shownHeight + 1 ? fade : 0)
                Color.black
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: lines)
        .contentShape(Rectangle())
        // Beats the screen's tap that interrupts the Bot: here a tap reads, it doesn't stop.
        .onTapGesture(perform: openTranscript)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Captions")
        .accessibilityValue(latest(lines))
        .accessibilityAction(named: "Open Transcript", openTranscript)
    }

    /// "Hermes: It's at 61%." New lines aren't announced, so VoiceOver never talks over the Bot.
    private func latest(_ lines: [CaptionLine]) -> String {
        guard let line = lines.last else { return "" }
        return "\(line.isUser ? String(localized: "You") : session.speakerName): \(line.text)"
    }
}

/// The captions' height: as tall as their lines up to `tallest`, and shorter when that's all the
/// room there is, down to `shortest`. The lines keep their own height and sit at the bottom, so
/// what doesn't fit leaves at the top. The panel sizes itself, so there it `fills` what it's given.
private nonisolated struct CaptionsHeight: Layout {
    let shortest: CGFloat
    let tallest: CGFloat
    let fills: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let lines = subviews.first else { return .zero }
        let ideal = lines.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let least = min(ideal.height, fills ? tallest : shortest)
        let most = fills ? tallest : min(ideal.height, tallest)
        return CGSize(width: ideal.width, height: min(most, max(least, proposal.height ?? ideal.height)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// One caption line: who, then the words. Yours on the right with 48 pt on the left, the Bot's on
/// the left; the line being said now is the large one.
private struct CaptionRow: View {
    let line: CaptionLine
    let session: any TalkDisplay
    let mode: TalkCaptions.Mode
    let isAX: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    private var alignment: HorizontalAlignment { line.isUser && !isAX ? .trailing : .leading }

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(line.isLive ? Theme.secondaryText : Theme.tertiaryText)
                if showsLevel {
                    CaptionsLevel(session: session)
                }
            }
            words
                .font(font)
                .multilineTextAlignment(line.isUser && !isAX ? .trailing : .leading)
                // Words arrive in place: a crossfade on every word would draw the line twice
                // while it rewraps (§4.3a), so only the lines moving up animate.
                .contentTransition(.identity)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        .padding(.leading, line.isUser && !isAX && mode != .panel ? 48 : 0)
        .transition(.opacity)
    }

    private var label: String {
        guard line.isUser else { return session.speakerName }
        return session.isMuted && line.isLive ? String(localized: "You · Muted") : String(localized: "You")
    }

    /// The level shows beside "You" only while a near voice is heard.
    private var showsLevel: Bool {
        line.isUser && line.isLive && !isAX && !session.isMuted && session.phase == .listening
    }

    private var font: Font {
        switch mode {
        case .panel: line.isUser ? .subheadline : .headline
        case .full, .compact: line.isLive ? .title3 : .callout
        }
    }

    private var lighter: Color { contrast == .increased ? Theme.secondaryText : Theme.tertiaryText }

    /// The whole line, or its latest two lines at the accessibility sizes (§4.5).
    @ViewBuilder private var words: some View {
        if isAX && mode != .panel {
            // A line limit keeps the first line and cuts into the last, so the limited text only
            // takes the room, and the whole text sits in it at the bottom.
            text.lineLimit(2)
                .hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottomLeading) {
                    text.fixedSize(horizontal: false, vertical: true)
                }
                .clipped()
        } else {
            text
        }
    }

    private var text: Text {
        let ink = line.isLive || mode == .panel && !line.isUser ? Theme.primaryText : Theme.secondaryText
        return Text("\(Text(line.settled).foregroundStyle(ink))\(Text(line.unsettled).foregroundStyle(lighter))")
    }
}

/// Five bars beside "You" that follow the microphone (`talkCaptionsLevel`). Isolated, so only it
/// reads the level 30 times a second; Reduce Motion shows a still `waveform` instead.
private struct CaptionsLevel: View {
    let session: any TalkDisplay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let rest: [CGFloat] = [5, 9, 14, 8, 11]

    var body: some View {
        let level = CGFloat(min(1, max(0, session.inputLevel)))
        if level > 0.08 {
            if reduceMotion {
                Image(systemName: "waveform")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.ink)
            } else {
                HStack(alignment: .center, spacing: 2) {
                    ForEach(Self.rest.indices, id: \.self) { index in
                        Capsule()
                            .fill(Theme.ink)
                            .frame(width: 3, height: Self.rest[index] * (0.4 + 0.6 * level))
                    }
                }
                .frame(height: 14)
                .animation(.easeOut(duration: 0.12), value: level)
            }
        }
    }
}

/// The Transcript pill under the captions (`captionsJump`): opens the live Transcript at the
/// latest line. At AX5 in the panel it's the 44 pt button, its word in the Large Content Viewer.
struct CaptionsJumpPill: View {
    var compact = false
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            if compact {
                Image(systemName: "text.bubble")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 44, height: 44)
                    .background(Theme.controlFill, in: Circle())
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 14, weight: .medium))
                    Text("Transcript")
                        .font(.footnote.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.tertiaryText)
                }
                .foregroundStyle(Theme.primaryText)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(Theme.controlFill, in: Capsule())
                .overlay {
                    if contrast == .increased {
                        Capsule().strokeBorder(Theme.separator, lineWidth: 1)
                    }
                }
                .contentShape(Capsule())
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Transcript")
        .accessibilityHint("Shows the whole call so far")
        .accessibilityShowsLargeContentViewer { Label("Transcript", systemImage: "text.bubble") }
    }
}

/// The whole call so far (`liveTranscript`, `docs/voice.md` §4.3b), as a sheet over the call. The
/// call keeps running under it, and it follows the latest line unless the person scrolls up.
struct TalkTranscript: View {
    let session: any TalkDisplay

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copied = false
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var follower = LatestFollower()

    private var earlier: [CallLine] { CallCaptions.earlier(session.transcriptLines, live: session.liveCaption) }
    private var live: CaptionLine? { session.liveCaption.flatMap { $0.text.isEmpty ? nil : $0 } }

    var body: some View {
        let earlier = earlier, live = live
        VStack(spacing: 0) {
            header
            if earlier.allSatisfy({ $0.text.isEmpty && $0.work == nil }) && live == nil {
                Text("Words show here as you talk.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(earlier) { line in
                            if let work = line.work {
                                TranscriptStepRow(work: work) { show(line.id) }
                            }
                            if !line.text.isEmpty {
                                CallTranscriptLine(isUser: line.isUser, who: who(line.isUser), when: line.offset.map(CallTranscript.time),
                                               settled: line.text, unsettled: "")
                            }
                        }
                        if let live {
                            CallTranscriptLine(isUser: live.isUser, who: who(live.isUser), when: String(localized: "Now"),
                                           settled: live.settled, unsettled: live.unsettled)
                                .id("live")
                        }
                    }
                    .padding(20)
                    .textSelection(.enabled)
                }
                .scrollPosition($position)
                .defaultScrollAnchor(.bottom)
                .onScrollGeometryChange(for: LatestFollower.Place.self) { geometry in
                    LatestFollower.Place(offset: geometry.contentOffset.y, content: geometry.contentSize.height,
                                         container: geometry.containerSize.height)
                } action: { _, place in
                    follower.moved(to: place)
                    // New words, or the sheet's own size, moved the end away: go after it.
                    if follower.follows && !place.isAtEnd { position.scrollTo(edge: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !follower.follows {
                        Button {
                            withAnimation(Theme.snappy) { position.scrollTo(edge: .bottom) }
                        } label: {
                            Label("Latest", systemImage: "arrow.down")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 6)
                                .frame(minHeight: 30)
                        }
                        .foregroundStyle(Theme.primaryText)
                        .glassButton()
                        .buttonBorderShape(.capsule)
                        .padding(.bottom, 12)
                        .transition(.opacity)
                    }
                }
            }
        }
        .background(Theme.sheetBackground)
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 480, minHeight: 360, idealHeight: 560)
        .onCopyCommand { [NSItemProvider(object: wholeCall as NSString)] }
        #else
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
        #endif
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Transcript")
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 4) {
                    Text("Live")
                    Text("·")
                    TalkMeta(session: session)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            Button {
                Pasteboard.copy(wholeCall)
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Group {
                    if copied {
                        Text("Copied").font(.footnote.weight(.semibold)).padding(.horizontal, 8)
                    } else {
                        Image(systemName: "doc.on.doc").font(.system(size: 15, weight: .medium)).frame(width: 28)
                    }
                }
                .frame(height: 28)
            }
            .foregroundStyle(Theme.primaryText)
            .glassButton()
            .buttonBorderShape(copied ? .capsule : .circle)
            .accessibilityLabel(copied ? "Copied" : "Copy Transcript")
            Button { dismiss() } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .prominentGlassButton()
            .buttonBorderShape(.circle)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel("Done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func who(_ isUser: Bool) -> String { isUser ? String(localized: "You") : session.speakerName }

    /// The whole call as text, the live line included.
    private var wholeCall: String {
        var lines = earlier
        if let live {
            lines.append(CallLine(id: live.id, isUser: live.isUser, text: live.text,
                                  offset: CallTranscript.offset(of: .now, in: session.startedAt)))
        }
        return CallTranscript.text(lines, speaker: session.speakerName)
    }

    /// A step row: closes the sheet, minimises the call and shows that turn in the chat.
    private func show(_ turnID: String) {
        let chat = session.chat
        dismiss()
        TalkCenter.shared.isExpanded = false
        chat?.flash(turnID)
    }
}

/// One line of the Transcript (`transcriptLine`, `transcriptLineYou`): who and when, then the words.
struct CallTranscriptLine: View {
    let isUser: Bool
    let who: String
    let when: String?
    let settled: String
    let unsettled: String
    /// Body in the live Transcript, subheadline on the call's card in the chat (§4.3d).
    var font: Font = .body

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    /// At accessibility sizes every line starts on the left, with its label, so long words never break.
    private var trailing: Bool { isUser && !typeSize.isAccessibilitySize }

    var body: some View {
        let ink = isUser && contrast != .increased ? Theme.secondaryText : Theme.primaryText
        let lighter = contrast == .increased ? Theme.secondaryText : Theme.tertiaryText
        VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(who)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                if let when {
                    Text(when)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            Text("\(Text(settled).foregroundStyle(ink))\(Text(unsettled).foregroundStyle(lighter))")
                .font(font)
                .multilineTextAlignment(trailing ? .trailing : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        .padding(.leading, trailing ? 48 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([who, when, settled + unsettled].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Hermes's work for a turn, in place between the lines (`transcriptStepRow`): its tool glyph,
/// title and "2 steps · 14 s". A running step's title shimmers and its time counts up.
struct TranscriptStepRow: View {
    let work: CallWork
    var background: Color = Theme.surface
    var font: Font = .subheadline.weight(.semibold)
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: work.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 28, height: 28)
                    .background(Theme.controlFill, in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    if work.isRunning {
                        ShimmerText(text: work.title, font: font, tone: .row)
                    } else {
                        Text(work.title)
                            .font(font)
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(2)
                    }
                    HStack(spacing: 4) {
                        Text(work.detail)
                        if work.isRunning, let since = work.runningSince {
                            Text("·")
                            Text(timerInterval: since...Date.distantFuture, countsDown: false, showsHours: false)
                        }
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(background, in: shape)
            .overlay {
                if contrast == .increased { shape.strokeBorder(Theme.separator, lineWidth: 1) }
            }
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(work.title), \(work.detail)")
        .accessibilityHint("Shows it in the chat")
        .accessibilityAddTraits(.isButton)
    }
}
