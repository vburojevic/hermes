import HermesKit
import SwiftUI

/// A problem's buttons (`docs/errors.md` §2.2): the fixing action last and filled, the others
/// beside it. While Check Again runs, its button says so and waits.
struct ProblemActions: View {
    let presenter: ProblemPresenter
    let problem: Problem

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.problemIsNarrow) private var isNarrow

    var body: some View {
        let buttons = problem.buttons
        Group {
            #if os(macOS)
            if isNarrow {
                VStack(spacing: 8) { content(buttons) }
            } else {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    content(buttons)
                }
            }
            #else
            // Three across leave each about 100 pt on an iPhone, too few for "Check Again".
            if typeSize.isAccessibilitySize || isNarrow || buttons.secondary.count > 1 {
                VStack(spacing: 10) { content(buttons) }
            } else {
                HStack(spacing: 10) { content(buttons) }
            }
            #endif
        }
    }

    @ViewBuilder private func content(_ buttons: (secondary: [Problem.Action], primary: Problem.Action?)) -> some View {
        ForEach(buttons.secondary, id: \.self) { action in
            if action == .checkAgain, presenter.isChecking {
                checking
            } else {
                Button { run(action) } label: { label(action.title) }
                    .cardButton()
                    .controlSize(Self.controlSize)
            }
        }
        if let primary = buttons.primary {
            primaryButton(primary)
        }
    }

    @ViewBuilder private func primaryButton(_ action: Problem.Action) -> some View {
        if action == .checkAgain, presenter.isChecking {
            checking
        } else {
            Button { run(action) } label: {
                if action == .checkAgain {
                    label(action.title, symbol: "arrow.clockwise")
                } else {
                    label(action.title)
                }
            }
            .primaryProblemButton()
            .controlSize(Self.controlSize)
            .keyboardShortcut(.defaultAction)
        }
    }

    /// Check Again while it runs, in whichever place the button had.
    private var checking: some View {
        ProblemChecking(font: Self.font)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: 36)
            .padding(.horizontal, 12)
    }

    private func label(_ title: String, symbol: String? = nil) -> some View {
        Group {
            if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .font(Self.font)
        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
        .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.85)
        .multilineTextAlignment(.center)
        .frame(maxWidth: fills ? .infinity : nil)
    }

    /// Stacked buttons share the column's width.
    private var fills: Bool { Self.fills || isNarrow }

    private func run(_ action: Problem.Action) {
        if case .learnMore(let page) = action {
            if WebLink.isWeb(page.url) { openURL(page.url) }
            return
        }
        presenter.perform(action)
    }

    // The design's pair of buttons: one line each, side by side, at the card's text size.
    private static let font = Font.subheadline.weight(.semibold)
    #if os(macOS)
    private static let fills = false
    #else
    private static let fills = true
    #endif
    private static let controlSize = ControlSize.regular
}

/// Check Again while the check runs: the person's own waiting, so a spinner after half a
/// second and no fill. Nothing to tap, so the walk can't be restarted halfway.
struct ProblemChecking: View {
    var font = Font.subheadline.weight(.semibold)

    var body: some View {
        HStack(spacing: 8) {
            Spinner(size: .small)
            Text("Checking…")
                .font(font)
                .foregroundStyle(Theme.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Checking"))
    }
}

private extension View {
    /// Ink fill: a capsule on iPhone and iPad, the window's default button on the Mac.
    @ViewBuilder func primaryProblemButton() -> some View {
        #if os(macOS)
        inkDefaultButton()
        #else
        inkFilledButton()
        #endif
    }
}

/// The Details row (`errorCardDetails`): a disclosure with the error's domain and code, and Copy
/// Details, which copies only that. Neither carries an address or a key.
struct ProblemDetails: View {
    let presenter: ProblemPresenter
    let detail: Problem.Detail

    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(reduceMotion ? nil : Theme.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text("Details")
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Details"))
                .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                Spacer(minLength: 8)
                Button("Copy Details", action: copy)
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .modifier(CopyShortcut(active: expanded))
            }
            if expanded {
                Text(detail.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.code, style: .continuous))
                    .transition(.opacity)
            }
        }
    }

    private func copy() {
        presenter.copyDetails()
        AccessibilityNotification.Announcement(String(localized: "Copied")).post()
    }
}

/// Command-C copies the details while they're open, so it never takes Copy from text elsewhere
/// on the screen otherwise.
private struct CopyShortcut: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.keyboardShortcut("c", modifiers: .command)
        } else {
            content
        }
    }
}
