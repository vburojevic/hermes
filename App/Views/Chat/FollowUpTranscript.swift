import HermesKit
import SwiftUI

// What became of messages sent while Hermes worked (docs/follow-ups.md, `blocks/follow-ups.elyx`):
// captioned bubbles, the redirect mark, a missed steer, a background run.

/// The person's message with a line above it saying how it was sent and what happened to it
/// (`followUpBubble*`). Dashed while a steer is still unread, with no spinner (`docs/chat.md` §4a,
/// `docs/follow-ups.md` §1–2). A message sent with quotes draws each one as its own block above its
/// words, linking back to its passage (`followUpBubbleQuoted`).
struct FollowUpBubble: View {
    let text: String
    let caption: FollowUpBubbleCaption
    var isPending = false
    /// Pure indicator state from HermesKit; unread steers always draw a dashed border with no spinner.
    var indicator: SteerIndicatorState?
    /// The bubble's colour: the surface, or the canvas where it sits on a surface (the Inspector's
    /// desk pane, where a helper's thread draws its notes).
    var fill = Theme.surface

    @Environment(\.quoteActions) private var quoteActions

    private var resolvedIndicator: SteerIndicatorState {
        indicator ?? SteerIndicatorState(phase: isPending ? .unreadWaiting : .read)
    }

    private var dashedStroke: (dash: CGFloat, gap: CGFloat, lineWidth: CGFloat)? {
        guard case .dashed(let dash, let gap, let lineWidth) = resolvedIndicator.borderStyle else { return nil }
        return (CGFloat(dash), CGFloat(gap), CGFloat(lineWidth))
    }

    var body: some View {
        let quoted = QuotedReply.parse(text)
        let message = quoted?.message ?? text
        let dashStyle = dashedStroke
        VStack(alignment: .trailing, spacing: 4) {
            FollowUpCaptionLine(caption: caption)
            VStack(alignment: .leading, spacing: 6) {
                if let quoted {
                    ForEach(Array(quoted.quotes.enumerated()), id: \.offset) { _, quote in
                        QuotedBlock(quote: quote, chat: quoteActions.chat) { quoteActions.jump($0) }
                    }
                }
                Text(message)
                    .font(Theme.Typography.message)
                    .lineSpacing(Theme.Typography.messageLineSpacing)
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityLabel(Text(verbatim: "\(caption.spoken): \(message)"))
            }
            .padding(quoted == nil ? EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16) : EdgeInsets(top: 8, leading: 8, bottom: 10, trailing: 14))
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous)
                    .strokeBorder(
                        Theme.placeholderText,
                        style: StrokeStyle(
                            lineWidth: dashStyle?.lineWidth ?? 1,
                            dash: [dashStyle?.dash ?? 4, dashStyle?.gap ?? 3]
                        )
                    )
                    .opacity(dashStyle != nil ? 1 : 0)
            }
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 56)
        .motionContract(.replace, value: dashStyle != nil)
        .motionContract(.replace, value: caption)
        // One element read as "Steer, read: …"; with quotes, each quote is its own element that
        // goes back to its passage, then the message.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(dashStyle != nil ? "followUpBubbleUnread" : "followUpBubble")
    }
}

/// "↪ Steer · read after “Listed snapshots”". While it waits, the bubble's dashed border says so
/// with no spinner (`docs/chat.md` §4a, `docs/follow-ups.md` §1).
struct FollowUpCaptionLine: View {
    let caption: FollowUpBubbleCaption

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: caption.symbol)
                .font(.system(size: 10.5, weight: .medium))
            Text(caption.text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .contentTransition(reduceMotion ? .identity : .opacity)
        }
        .foregroundStyle(Theme.tertiaryText)
        .padding(.horizontal, 6)
        .accessibilityHidden(true)
    }
}

extension FollowUpBubbleCaption {
    /// Read before the message: "Steer, read after Listed snapshots".
    var spoken: String {
        text.replacingOccurrences(of: " · ", with: ", ")
            .replacingOccurrences(of: "“", with: "")
            .replacingOccurrences(of: "”", with: "")
    }

    /// A steer Hermes read, and the step it read it after.
    static func steerRead(after step: String?) -> FollowUpBubbleCaption {
        let text = step.map { String(localized: "Steer · read after “\($0)”") } ?? String(localized: "Steer · read")
        return FollowUpBubbleCaption(symbol: FollowUpMode.steer.symbol, text: text)
    }

    /// A note in a helper's thread: waiting to be read, or read (`docs/helpers.md` §4).
    static func helperNote(_ number: String, waiting: Bool) -> FollowUpBubbleCaption {
        FollowUpBubbleCaption(symbol: FollowUpMode.steer.symbol,
                              text: waiting ? String(localized: "To helper \(number) · waiting to be read")
                                  : String(localized: "To helper \(number) · read"))
    }
}

/// A stored message that was sent mid-turn: its caption over the usual bubble, and before a
/// redirect the mark where the turn changed course.
struct CaptionedUserRow<Bubble: View>: View {
    let caption: FollowUpCaption
    @ViewBuilder let bubble: () -> Bubble

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if case .redirect(let stoppedWhile) = caption {
                RedirectMark(stoppedWhile: stoppedWhile)
            }
            VStack(alignment: .trailing, spacing: 4) {
                FollowUpCaptionLine(caption: caption.bubble)
                bubble()
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: caption.bubble.spoken))
        }
    }
}

/// Where a redirect cut the turn (`redirectMark`): "Changed course · Stopped while …".
struct RedirectMark: View {
    let stoppedWhile: String?

    var body: some View {
        HStack(spacing: 8) {
            TagLabel(title: String(localized: "Changed course"), symbol: FollowUpMode.redirect.symbol)
            if let stoppedWhile {
                Text("Stopped while \(stoppedWhile).")
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The turn ended before Hermes read a steer, or Hermes refused it (`steerMissed`). Nothing is
/// sent without asking.
struct SteerMissedCard: View {
    let text: String
    var title = String(localized: "Hermes finished before reading your note")
    /// Why it didn't go, when that isn't "it finished" (`docs/errors.md` §8.5 helper.steerMissed).
    var cause: String?
    var sendTitle = String(localized: "Send as Message")
    /// Where it sits: at the person's side in the chat; full width in a helper's card.
    var alignment: Alignment = .trailing
    let onDiscard: () -> Void
    let onSend: () -> Void

    @Environment(\.quoteActions) private var quoteActions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var buttonMinHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 44 : 36
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: FollowUpMode.steer.symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Theme.secondaryText)
            if let cause {
                Text(cause)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let quoted = QuotedReply.parse(text) {
                ForEach(Array(quoted.quotes.enumerated()), id: \.offset) { _, quote in
                    QuotedBlock(quote: quote, chat: quoteActions.chat) { quoteActions.jump($0) }
                }
            }
            Text("“\(QuotedReply.parse(text)?.message ?? text)”")
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    missedActions
                }
            } else {
                HStack(spacing: 8) {
                    missedActions
                }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 14, trailing: 14))
        .frame(maxWidth: 460, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: .infinity, alignment: alignment)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var missedActions: some View {
        Button(action: onDiscard) {
            Text("Discard")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: buttonMinHeight)
        }
        .buttonStyle(MissedButtonStyle(isInk: false))
        Button(action: onSend) {
            Text(sendTitle)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: buttonMinHeight)
        }
        .buttonStyle(MissedButtonStyle(isInk: true))
    }
}

private struct MissedButtonStyle: ButtonStyle {
    let isInk: Bool

    func makeBody(configuration: Configuration) -> some View {
        MissedButtonBody(isInk: isInk, isPressed: configuration.isPressed, label: configuration.label)
    }
}

private struct MissedButtonBody<Label: View>: View {
    let isInk: Bool
    let isPressed: Bool
    let label: Label

    var body: some View {
        label
            .foregroundStyle(isInk ? Theme.inkForeground : Theme.primaryText)
            .background(isInk ? Theme.ink : Theme.surfaceRaised, in: Capsule())
            .overlay { if !isInk { Capsule().strokeBorder(Theme.hairline) } }
            .opacity(isPressed ? Theme.Motion.pressedOpacity : 1)
            .contentShape(Capsule())
            .pressContractAnimation(isPressed: isPressed)
    }
}

/// Run in Background, working (`backgroundStarted`): a quiet line that shimmers until the answer's
/// card. No spinner (`docs/chat.md` §4a).
struct BackgroundStartedLine: View {
    let prompt: String

    var body: some View {
        // The person's own words, without the quotes they went with.
        ShimmerText(text: String(localized: "Working in the background: \(Self.lowercasedFirst(QuotedReply.parse(prompt)?.message ?? prompt))"), font: .footnote, tone: .row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
    }

    private static func lowercasedFirst(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        guard let first = line.first, first.isUppercase, line.dropFirst().first?.isLowercase ?? true else { return line }
        return first.lowercased() + line.dropFirst()
    }
}

/// A mid-turn message not settled into the transcript yet: a steer carried to the next turn, a
/// missed one, a background run.
struct FollowUpRecordRow: View {
    let record: FollowUpRecord
    let conversation: ConversationModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch record.state {
        case .steerMissed:
            SteerMissedCard(
                text: record.text,
                onDiscard: { withAnimation(Theme.Motion.release(reduceMotion: reduceMotion)) { conversation.discardMissed(record) } },
                onSend: { withAnimation(Theme.Motion.release(reduceMotion: reduceMotion)) { conversation.sendMissed(record) } }
            )
            .transition(.cardArrival(reduceMotion: reduceMotion))
        case .background(let answer):
            VStack(alignment: .leading, spacing: 12) {
                if let caption = record.caption {
                    FollowUpBubble(text: record.text, caption: caption)
                }
                Group {
                    if let answer {
                        BackgroundCard(prompt: record.text, answer: answer)
                    } else {
                        BackgroundStartedLine(prompt: record.text)
                    }
                }
                .transition(.cardArrival(reduceMotion: reduceMotion))
            }
            .motionContract(.cardArrival, value: answer)
        case .steerWaiting:
            if let caption = record.caption {
                FollowUpBubble(
                    text: record.text,
                    caption: caption,
                    isPending: true,
                    indicator: SteerIndicatorState(phase: .unreadWaiting)
                )
            }
        case .steerCarriedOver:
            if let caption = record.caption {
                FollowUpBubble(
                    text: record.text,
                    caption: caption,
                    isPending: true,
                    indicator: SteerIndicatorState(phase: .unreadCarriedOver)
                )
            }
        }
    }
}
