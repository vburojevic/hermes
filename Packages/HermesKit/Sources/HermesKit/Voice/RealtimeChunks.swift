import Foundation

/// Text for GPT-Live, cut into appends it keeps whole (`docs/voice.md` §4.2). The pieces join back
/// into the exact text, so a caller that sent only some of them knows how far it got and sends
/// the rest later. Nothing is dropped: a piece ends after a sentence where it can, otherwise after
/// a space, and only a run with no space at all is cut mid-word.
public enum RealtimeChunks {
    public static func split(_ text: String, limit: Int) -> [String] {
        guard limit > 0 else { return text.isEmpty ? [] : [text] }
        var pieces: [String] = []
        var rest = Substring(text)
        while rest.count > limit {
            let window = rest.prefix(limit)
            let cut = window.range(of: ". ", options: .backwards)?.upperBound
                ?? window.lastIndex(where: \.isWhitespace).map { window.index(after: $0) }
                ?? window.endIndex
            pieces.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        if !rest.isEmpty { pieces.append(String(rest)) }
        return pieces
    }
}
