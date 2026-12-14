import HermesKit
import SwiftUI

/// A problem in a chat's transcript (`runFailedRow`, `refusalRow`, `docs/errors.md` §2.1): a
/// reply Hermes couldn't finish, red, or a message Hermes didn't take, quiet grey with Hermes's
/// own words quoted.
struct ProblemRow: View {
    let presenter: ProblemPresenter
    /// Opens the full card; nil leaves Details out.
    var onDetails: (() -> Void)?
    /// A Bot Chat that keeps failing the same way names its Bot and offers to start over
    /// (`startFreshFailedRow`, `docs/bots-groups-skills.md` §1.5).
    var startFresh: StartFreshOffer?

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
                    Text(startFresh.map { String(localized: "\($0.botTitle) couldn't reply") } ?? String(localized: "Hermes couldn't finish this reply"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
                .accessibilityAddTraits(.isHeader)
                Text(problemCopy: startFresh == nil ? Self.text(problem) : Self.text(problem) + " " + StartFreshOffer.advice)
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
                if let startFresh {
                    Button("Archive and Start Fresh…", action: startFresh.action)
                        .cardButton()
                        .disabled(startFresh.isBusy)
                        .accessibilityHint(startFresh.isBusy ? "Available when the reply stops" : "Keeps this chat archived on Hermes and opens a new one")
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

/// What a failed Bot Chat reply offers when sending again gets the same answer: archive the chat
/// and open a new one with the same Bot (`docs/bots-groups-skills.md` §1.5).
struct StartFreshOffer {
    static var advice: String { String(localized: "Sending again gets the same answer, so start a fresh chat to carry on.") }

    let botTitle: String
    /// A reply is running or the archive is under way: the button waits.
    let isBusy: Bool
    let action: () -> Void
}
