import Foundation

/// A fenced block the chat draws instead of showing its source (docs/chat.md §3a): a formula, a
/// Mermaid diagram or a small SVG picture. Each keeps its source for Copy, Source and the
/// fallback shown when it can't be drawn.
public enum RichBlock: Hashable, Sendable {
    /// TeX, from ```math or display math (`$$…$$`, `\[…\]`).
    case math(String)
    /// Mermaid, from ```mermaid.
    case diagram(String)
    /// An SVG picture under `svgInlineLimit`, from ```svg, an untagged fence holding only an
    /// `<svg>` or one written straight into the reply. A larger one opens in the Inspector as an
    /// artifact (docs/inspector.md §4).
    case svg(String)

    /// The largest SVG drawn in the reply, in characters; the Inspector takes it from here.
    public static let svgInlineLimit = 2000

    public init?(language: String?, code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch language?.lowercased() {
        case "math":
            self = .math(trimmed)
        case "mermaid":
            self = .diagram(trimmed)
        case "svg":
            guard Self.isInlineSVG(trimmed) else { return nil }
            self = .svg(trimmed)
        case nil:
            guard Self.isInlineSVG(trimmed) else { return nil }
            self = .svg(trimmed)
        default:
            return nil
        }
    }

    /// The source, as Hermes wrote it.
    public var source: String {
        switch self {
        case .math(let source), .diagram(let source), .svg(let source): source
        }
    }

    /// Whether `text` is one whole `<svg>` element small enough to draw in the reply.
    public static func isInlineSVG(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < svgInlineLimit else { return false }
        var body = Substring(trimmed)
        // An XML declaration may come first.
        if body.hasPrefix("<?xml"), let end = body.range(of: "?>") {
            body = body[end.upperBound...].drop(while: \.isWhitespace)
        }
        guard body.prefix(4).lowercased() == "<svg", let after = body.dropFirst(4).first,
              after.isWhitespace || after == ">" || after == "/"
        else { return false }
        return body.lowercased().hasSuffix("</svg>") || body.hasSuffix("/>") && !body.dropLast(2).contains(">")
    }
}
