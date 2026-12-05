import Foundation

/// Problem copy as the error views draw it (`docs/errors.md` §2.3). The copy marks commands with
/// backticks, so it is read as inline Markdown and a command shows as code, not as quotes.
public enum ProblemCopy {
    /// The copy with its inline Markdown applied and every link removed: the copy can carry a
    /// gateway's own words, and nothing in a problem may open a link.
    public static func attributed(_ copy: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var text = try? AttributedString(markdown: copy, options: options) else {
            return AttributedString(copy)
        }
        for run in text.runs where run.link != nil {
            text[run.range].link = nil
        }
        return text
    }

    /// The copy as VoiceOver reads it, without the Markdown marks.
    public static func plain(_ copy: String) -> String {
        String(attributed(copy).characters)
    }
}
