import HermesKit
import SwiftUI

/// The shared error card (`docs/errors.md` §2.1) for a place that keeps its failure as a
/// `Problem`: the Inspector's tabs and the picture and video viewers (§10.2, §10.3). The
/// presenter lives in state; a different problem starts a new one.
struct HeldProblemCard: View {
    let problem: Problem
    let context: Problem.Context
    var size: ProblemCard.Size = .inline
    /// Try Again and the other actions the presenter doesn't do itself.
    var onAction: (Problem.Action) -> Void = { _ in }

    var body: some View {
        Held(problem: problem, context: context, size: size, onAction: onAction)
            .id([problem.id, problem.headline, problem.cause ?? ""])
    }

    private struct Held: View {
        let size: ProblemCard.Size
        @State private var presenter: ProblemPresenter

        init(problem: Problem, context: Problem.Context, size: ProblemCard.Size, onAction: @escaping (Problem.Action) -> Void) {
            self.size = size
            _presenter = State(initialValue: ProblemPresenter(problem: problem, context: context, onAction: onAction))
        }

        var body: some View {
            ProblemCard(presenter: presenter, size: size)
        }
    }
}
