import HermesKit
import SwiftUI

/// The banner over a screen that still works around a problem (`degradedBanner`,
/// `needsYouBanner`, `docs/errors.md` §2.1): one line of what happened, one of what still works
/// or what to do, and one button. A problem that waits for you offers its fix; any other opens
/// the card. Where the bar has little height (`bottomBarLevel`) it keeps to two lines, and Details
/// and VoiceOver have the rest.
struct ProblemBanner: View {
    let presenter: ProblemPresenter
    /// Puts the banner away, with ✕ inside it. `nil` for one that leaves by itself.
    var onDismiss: (() -> Void)?
    /// Opens the full card, for Details.
    var onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.bottomBarLevel) private var level

    private var isLarge: Bool { typeSize.isAccessibilitySize }
    private var isShort: Bool { level != .full }

    var body: some View {
        if let problem = presenter.problem {
            let layout = isLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: problem.symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(problem.emphasis.tint)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    words(problem)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.spoken(problem))
                HStack(spacing: 0) {
                    button(problem)
                    if let onDismiss, !isLarge {
                        DismissProblem(action: onDismiss)
                            .padding(.vertical, -12)
                    }
                }
            }
            .padding(.vertical, isShort ? 8 : 12)
            .padding(.leading, 14)
            .padding(.trailing, onDismiss == nil || isLarge ? 12 : 0)
            .overlay(alignment: .topTrailing) {
                if let onDismiss, isLarge { DismissProblem(action: onDismiss) }
            }
            .frame(maxWidth: 520)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onDisappear { presenter.stop() }
        }
    }

    /// In a short bar two lines in all: the headline and its line where the headline fits on one,
    /// else the headline alone on both, since a cut headline says less than a missing cause.
    @ViewBuilder private func words(_ problem: Problem) -> some View {
        if isShort {
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 2) {
                    headline(problem).lineLimit(1)
                    // Only the headline decides whether this fits.
                    line(problem).lineLimit(1).frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                headline(problem).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                headline(problem)
                line(problem)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func headline(_ problem: Problem) -> some View {
        Text(problem.headline)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.primaryText)
            // Room for ✕ in the corner at the accessibility sizes.
            .padding(.trailing, onDismiss != nil && isLarge ? 36 : 0)
    }

    @ViewBuilder private func line(_ problem: Problem) -> some View {
        if let line = Self.line(problem) {
            Text(problemCopy: line)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder private func button(_ problem: Problem) -> some View {
        if problem.emphasis == .needsYou, let fix = problem.buttons.primary {
            if fix == .checkAgain, presenter.isChecking {
                ProblemChecking()
            } else {
                Button(fix.title) { presenter.perform(fix) }
                    .font(.subheadline.weight(.semibold))
                    .inkFilledButton()
                    .controlSize(.small)
            }
        } else {
            Button("Details", action: onOpen)
                .font(.subheadline.weight(.semibold))
                .cardButton()
                .controlSize(.small)
                .accessibilityHint(Text("Shows what Hermes checked and how to fix it"))
        }
    }

    /// Both lines whole, also where only the headline shows.
    private static func spoken(_ problem: Problem) -> Text {
        guard let line = line(problem) else { return Text(problem.headline) }
        return Text("\(Text(problem.headline)), \(Text(problemCopy: line))")
    }

    /// What still works, else the first step of the fix, else why.
    static func line(_ problem: Problem) -> String? {
        problem.fallback ?? problem.fix.first ?? problem.cause
    }
}
