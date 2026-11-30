import HermesKit
import HermesPush
import SwiftUI

/// A question Hermes or a Bot asked, once it is settled (`docs/quick-actions.md` §1, the design's
/// `settledQuestion`): who asked, each question as asked, then the person's answer in their own
/// bubble under "You answered", or one line saying why there is none. It stays where the question
/// was asked, after the turn, a reload and on other devices. VoiceOver reads it as one element
/// with Copy as an action; Copy is also its menu, and on the Mac a hover button and ⌘C.
struct SettledQuestionView: View {
    let question: SettledQuestion
    /// "Hermes", or the Bot that asked.
    let asker: String

    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ForEach(question.parts.indices, id: \.self) { index in
                part(question.parts[index], isLast: index == question.parts.count - 1)
                    .padding(.top, index == 0 ? 0 : 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        #if os(iOS)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        #endif
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { copy() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(VisibleText.of(question.accessibilityLabel(asker: asker)))
        .accessibilityAction(named: Text("Copy")) { copy() }
        #if os(macOS)
        .onHover { hovering = $0 }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onCopyCommand { [NSItemProvider(object: copyText as NSString)] }
        .overlay {
            // The design's focus ring: 3 pt, 6 pt out from the item.
            if focused {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .strokeBorder(Palette.focusRing, lineWidth: 3)
                    .padding(-9)
                    .allowsHitTesting(false)
            }
        }
        #endif
    }

    // MARK: - Parts

    /// The first line keeps the Copy button's height, so nothing shifts when it shows.
    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "questionmark.circle")
                .font(.subheadline)
                .foregroundStyle(Theme.tertiaryText)
            Text(question.heading(asker: VisibleText.of(asker)))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            Button { copy() } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.tertiaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Copy")
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            #endif
        }
        .frame(minHeight: 24)
    }

    @ViewBuilder
    private func part(_ part: SettledQuestion.Part, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(VisibleText.of(part.question))
                .font(Theme.Typography.message)
                .lineSpacing(Theme.Typography.messageLineSpacing)
                .foregroundStyle(Theme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            switch part.answer {
            case .given(let picks, let words):
                answer(picks: picks, words: words)
                // An answer Hermes never read says why under it, once, after the last question.
                if isLast, case .notSent = question.outcome, let summary = question.outcomeSummary(asker: asker) {
                    outcomeLine(summary, symbol: "clock")
                }
            case .skipped:
                outcomeLine(String(localized: "You skipped this"), symbol: "arrow.forward.to.line")
            case .none:
                outcomeLine(question.outcomeSummary(asker: asker) ?? String(localized: "Not answered"), symbol: outcomeSymbol)
            }
        }
    }

    private var notSent: Bool {
        if case .notSent = question.outcome { true } else { false }
    }

    /// The person's answer, at the trailing edge like their messages: picks with a check mark,
    /// words as they typed them. A dashed bubble under "Not sent" is one Hermes never read.
    private func answer(picks: [String], words: String?) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 5) {
                if !notSent {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.caption)
                }
                Text(notSent ? String(localized: "Not sent") : String(localized: "You answered"))
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(Theme.tertiaryText)
            .padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(picks.indices, id: \.self) { index in
                    pick(picks[index])
                }
                if let words {
                    Text(VisibleText.of(words))
                        .font(Theme.Typography.message)
                        .lineSpacing(Theme.Typography.messageLineSpacing)
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
            .overlay {
                if notSent {
                    RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous)
                        .strokeBorder(Theme.placeholderText, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 56)
    }

    /// One pick: the check mark in the leading inset, centred on a label that wraps.
    private func pick(_ label: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 14)
            Text(VisibleText.of(label))
                .font(Theme.Typography.message)
                .lineSpacing(Theme.Typography.messageLineSpacing)
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func outcomeLine(_ text: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(Theme.tertiaryText)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    /// One glyph per way the wait ended (the design's outcome layers).
    private var outcomeSymbol: String {
        switch question.outcome {
        case .timedOut, .notSent: "clock"
        case .elsewhere: "checkmark.circle.fill"
        case .interrupted: "stop.circle"
        case .answered, .unanswered: "slash.circle"
        }
    }

    // MARK: - Copy

    private var copyText: String {
        question.copyText(asker: asker)
    }

    private func copy() {
        Pasteboard.copy(copyText)
    }
}
