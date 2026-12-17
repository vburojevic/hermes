import HermesMarkdown
import SwiftUI

/// A fenced code block: language label, copy button, tinted code that scrolls sideways when it's
/// wider than the reply. A block with a very long line wraps instead, and a very long block shows
/// its start (`CodeBlockLayout`): one text run past a few thousand points draws nothing at all.
struct CodeBlockView: View {
    let language: String?
    let code: String

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.markdownCaches) private var caches
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(CodeHighlighter.displayName(for: language) ?? String(localized: "Code"))
                    .font(Theme.Typography.caption.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                Button {
                    Pasteboard.copy(code)
                    resetTask?.cancel()
                    if reduceMotion {
                        copied = true
                    } else {
                        withAnimation(Theme.gentle) { copied = true }
                    }
                    AccessibilityNotification.Announcement(String(localized: "Copied code")).post()
                    resetTask = Task {
                        try? await Task.sleep(for: .seconds(BlockCopyCoordinator.receiptHoldDuration))
                        guard !Task.isCancelled else { return }
                        if reduceMotion {
                            copied = false
                        } else {
                            withAnimation(Theme.gentle) { copied = false }
                        }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "square.on.square")
                        .font(Theme.Typography.caption.weight(.medium))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityLabel(copied ? Text("Copied") : Text("Copy code"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .onDisappear { resetTask?.cancel() }

            let shown = CodeBlockLayout.shown(code)
            if CodeBlockLayout.wraps(shown.text) {
                Self.renderedText(shown.text, language: language, caches: caches)
                    .font(Theme.Typography.code)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, shown.hidden > 0 ? 6 : 14)
                    .padding(.top, 2)
            } else {
                let lines = Self.renderedText(shown.text, language: language, caches: caches)
                    .font(Theme.Typography.code)
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, shown.hidden > 0 ? 6 : 14)
                    .padding(.top, 2)
                // Only a block wider than the reply scrolls: every scroll view in a long chat is
                // work on each frame of scrolling back past it (docs/chat.md §3).
                ViewThatFits(in: .horizontal) {
                    lines
                    ScrollView(.horizontal, showsIndicators: false) { lines }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if shown.hidden > 0 {
                Text("\(shown.hidden) more characters. Copy copies all of it.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        .surface()
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }

    static func renderedText(_ code: String, language: String?, caches: Bool) -> Text {
        guard !caches else {
            return Text(MarkdownCache.highlighted(code, language: language, build: attributed))
        }
        let parts = MarkdownCache.streamingHighlightParts(code, language: language, build: attributed)
        if parts.rest.characters.isEmpty { return Text(parts.final) }
        if parts.final.characters.isEmpty { return Text(parts.rest) }
        return Text("\(Text(parts.final))\(Text(parts.rest))")
    }

    static func highlight(_ code: String, language: String?) -> AttributedString {
        MarkdownCache.highlighted(code, language: language, build: attributed)
    }

    /// Off the main thread too: `MarkdownCache.prewarm` builds a transcript's code ahead.
    nonisolated static func attributed(_ tokens: [CodeHighlighter.Token]) -> AttributedString {
        var result = AttributedString()
        for token in tokens {
            var run = AttributedString(token.text)
            run.foregroundColor = color(for: token.kind)
            if token.kind == .inserted || token.kind == .deleted {
                run.backgroundColor = color(for: token.kind).opacity(0.12)
            }
            result += run
        }
        return result
    }

    nonisolated private static func color(for kind: CodeHighlighter.Token.Kind) -> Color {
        switch kind {
        case .plain: Theme.primaryText
        case .keyword: Theme.Syntax.keyword
        case .type: Theme.Syntax.type
        case .string: Theme.Syntax.string
        case .number: Theme.Syntax.number
        case .comment: Theme.Syntax.comment
        case .function: Theme.Syntax.function
        case .property: Theme.Syntax.property
        case .meta: Theme.Syntax.meta
        case .inserted: Theme.Syntax.inserted
        case .deleted: Theme.Syntax.deleted
        }
    }
}
