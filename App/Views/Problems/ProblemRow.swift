import HermesKit
import SwiftUI

/// A problem in a chat's transcript (`runFailedRow`, `refusalRow`, `docs/errors.md` §2.1): a
/// reply Hermes couldn't finish, red, or a message Hermes didn't take, quiet grey with Hermes's
/// own words quoted.
struct ProblemRow: View {
    let presenter: ProblemPresenter
    /// Opens the full card; nil leaves Details out.
    var onDetails: (() -> Void)?

    var body: some View {
        Group {
            if let problem = presenter.problem {
                if problem.emphasis == .refusal {
                    refusal(problem)
                } else {
                    failure(problem)
                }
            }
        }
        .onDisappear { presenter.stop() }
    }

    private func failure(_ problem: Problem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text("Hermes couldn't finish this reply")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
                .accessibilityAddTraits(.isHeader)
                Text(problemCopy: Self.text(problem))
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                if let primary = problem.buttons.primary {
                    if primary == .checkAgain, presenter.isChecking {
                        ProblemChecking(font: .footnote.weight(.semibold))
                    } else {
                        Button(primary.title) { presenter.perform(primary) }
                            .fontWeight(.semibold)
                            .inkFilledButton()
                    }
                }
                if let onDetails {
                    Button("Details", action: onDetails)
                        .cardButton()
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.dangerWash, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.dangerBorder, lineWidth: 0.5)
        }
    }

    private func refusal(_ problem: Problem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Hermes didn't take this message")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
            } icon: {
                Image(systemName: "hand.raised")
                    .foregroundStyle(Theme.secondaryText)
            }
            .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(Theme.hairline)
                    .frame(width: 3)
                Text(problemCopy: Self.text(problem))
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let primary = problem.buttons.primary {
                if primary == .checkAgain, presenter.isChecking {
                    ProblemChecking(font: .footnote.weight(.semibold))
                } else {
                    Button(primary.title) { presenter.perform(primary) }
                        .cardButton()
                        .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }

    /// The headline as a sentence, then why and what to do.
    static func text(_ problem: Problem) -> String {
        ([problem.message] + [problem.explanation].compactMap { $0 }).joined(separator: " ")
    }
}
