import HermesKit
import SwiftUI

/// The banner over a screen that still works around a problem (`degradedBanner`,
/// `needsYouBanner`, `docs/errors.md` §2.1): one line of what happened, one of what still works
/// or what to do, and one button. A problem that waits for you offers its fix; any other opens
/// the card.
struct ProblemBanner: View {
    let presenter: ProblemPresenter
    /// Opens the full card, for Details.
    var onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let problem = presenter.problem {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: problem.symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(problem.emphasis.tint)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                        if let line = Self.line(problem) {
                            Text(problemCopy: line)
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                button(problem)
            }
            .padding(.vertical, 12)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .frame(maxWidth: 520)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onDisappear { presenter.stop() }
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

    /// What still works, else the first step of the fix, else why.
    static func line(_ problem: Problem) -> String? {
        problem.fallback ?? problem.fix.first ?? problem.cause
    }
}
