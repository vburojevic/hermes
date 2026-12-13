import HermesKit
import SwiftUI

/// The error card (`errorCard`, `errorScreen`, `docs/errors.md` §2.1): what happened, why, what
/// Hermes checked, how to fix it and the buttons that do. `.inline` sits in a list or a sheet;
/// `.screen` fills a page that has nothing else to show. It draws what its presenter holds and
/// stops a running check when it goes away.
struct ProblemCard: View {
    enum Size { case inline, screen }

    let presenter: ProblemPresenter
    var size: Size = .inline

    var body: some View {
        Group {
            if let problem = presenter.problem {
                switch size {
                case .inline: inline(problem)
                case .screen: screen(problem)
                }
            }
        }
        .onDisappear { presenter.stop() }
    }

    private func inline(_ problem: Problem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                ProblemTile(problem: problem)
                VStack(alignment: .leading, spacing: 3) {
                    Text(problem.headline)
                        .font(.headline)
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    if let cause = problem.cause {
                        Text(problemCopy: cause)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            ProblemBody(presenter: presenter, problem: problem)
        }
        .padding(16)
        .frame(maxWidth: 520, alignment: .leading)
        .surface(radius: Theme.Radius.card)
    }

    private func screen(_ problem: Problem) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    ProblemTile(problem: problem, diameter: 64, glyph: 30)
                        .padding(.bottom, 4)
                    Text(problem.headline)
                        .font(.title2.bold())
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    if let cause = problem.cause {
                        Text(problemCopy: cause)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                ProblemBody(presenter: presenter, problem: problem)
                    .padding(16)
                    .surface(radius: Theme.Radius.card)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 20)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Everything under the headline: the checks, the fix, the fallback, the buttons and Details.
private struct ProblemBody: View {
    let presenter: ProblemPresenter
    let problem: Problem

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !presenter.rows.isEmpty {
                ProblemChecks(rows: presenter.rows)
            }
            if !problem.fix.isEmpty {
                ProblemFix(steps: problem.fix)
            }
            if let fallback = problem.fallback {
                Text(problemCopy: fallback)
                    .font(.footnote)
                    .foregroundStyle(Theme.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            }
            if problem.buttons.primary != nil {
                ProblemActions(presenter: presenter, problem: problem)
            }
            if let detail = problem.detail {
                ProblemDetails(presenter: presenter, detail: detail)
            }
        }
    }
}

/// "To fix it": the steps in order, numbered when there's more than one.
private struct ProblemFix: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("To fix it")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if steps.count > 1 {
                        Text("\(index + 1).")
                            .monospacedDigit()
                    }
                    Text(problemCopy: step)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(steps.count > 1 ? Text("Step \(index + 1) of \(steps.count): \(ProblemCopy.plain(step))") : Text(ProblemCopy.plain(step)))
            }
        }
    }
}
