import HermesKit
import SwiftUI

/// Shows a problem a model reports (a gateway's connection, Bot Mode's state) through one of the
/// shared views, with one presenter per problem: Check Again's rows survive redraws, and a new
/// problem from the model starts a fresh presenter (`docs/errors.md` §3.1).
struct ProblemHost<Content: View>: View {
    let problem: Problem
    /// Builds the presenter for a problem; called once per problem, not per redraw.
    let make: (Problem) -> ProblemPresenter
    @ViewBuilder let content: (ProblemPresenter) -> Content

    @State private var memo = Memo()

    var body: some View {
        content(memo.presenter(for: problem, make: make))
    }

    /// The presenter for the problem last shown. A plain class, so remembering it is no change
    /// SwiftUI redraws for.
    final class Memo {
        private var source: Problem?
        private var current: ProblemPresenter?

        func presenter(for problem: Problem, make: (Problem) -> ProblemPresenter) -> ProblemPresenter {
            if let current, source == problem { return current }
            let made = make(problem)
            source = problem
            current = made
            return made
        }
    }
}

extension View {
    /// The whole card over the one line that names its problem. Done (and Escape on the Mac, where
    /// a sheet has no other way out) closes it, and so does a check that finds nothing wrong.
    /// `onDismiss` runs once it's gone, for a fix that opens a sheet of its own.
    func problemSheet(
        isPresented: Binding<Bool>, presenter: ProblemPresenter, onDismiss: (() -> Void)? = nil
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            NavigationStack {
                ScrollView {
                    ProblemCard(presenter: presenter).padding(20)
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isPresented.wrappedValue = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 480, minHeight: 420)
            #endif
            .presentationDetents([.large])
            .onChange(of: presenter.problem == nil) { _, fixed in
                if fixed { isPresented.wrappedValue = false }
            }
        }
    }
}

extension WindowRouter {
    /// Where a gateway's or Bot Mode's problem buttons go: every edit is Edit Gateway (Bot Mode's
    /// address and sign-in live there), and a retry connects again now. Check Again runs in the
    /// presenter; Copy and Open Settings never get here.
    func perform(_ action: Problem.Action, for workspace: BotWorkspace, botMode: Bool) {
        switch action {
        case .editGateway, .editBackend, .editSignIn, .signIn, .access, .importCertificate, .replaceCertificate:
            sheet = .editGateway(workspace.bot)
        case .scanCode:
            #if os(iOS)
            sheet = .scanner
            #else
            sheet = .editGateway(workspace.bot)
            #endif
        case .retry, .tryAgain, .checkAgain:
            if botMode, let roster = workspace.roster {
                Task { await roster.reconnectNow() }
            } else {
                Task { await workspace.connect() }
            }
        default:
            break
        }
    }
}
