import HermesKit
import SwiftUI

/// The colours a problem wears in the error views (`docs/errors.md` §2.3): red when broken,
/// yellow when something still works, orange when it waits for you, grey when Hermes declined.
extension Problem.Emphasis {
    var tint: Color {
        switch self {
        case .error: Theme.danger
        case .caution: Theme.caution
        case .needsYou: Theme.warning
        case .refusal: Theme.secondaryText
        }
    }

    /// The tile behind the glyph.
    var wash: Color {
        switch self {
        case .error: Theme.dangerTint
        case .caution: Theme.cautionTint
        case .needsYou: Theme.warningTint
        case .refusal: Theme.controlFill
        }
    }
}

/// The problem's glyph on its round tile (`errorCard`, `errorScreen`).
struct ProblemTile: View {
    let problem: Problem
    var diameter: CGFloat = 34
    var glyph: CGFloat = 17

    var body: some View {
        Image(systemName: problem.symbol)
            .font(.system(size: glyph, weight: .medium))
            .foregroundStyle(problem.emphasis.tint)
            .frame(width: diameter, height: diameter)
            .background(problem.emphasis.wash, in: Circle())
            .accessibilityHidden(true)
    }
}
