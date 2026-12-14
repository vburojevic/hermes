import Foundation

/// A `::name{key="value"}` directive in a reply, read the way Hermes Desktop reads one
/// (`docs/chat.md` §3): a lowercase name after start of text or whitespace, and an optional set of
/// quoted attributes. Plugins write them for the clients that know them: `::blocks{id="…"}` from
/// the hermes-genui plugin today, `::preview{…}` later.
public struct TranscriptDirective: Hashable, Sendable {
    public var name: String
    public var attributes: [String: String]
    /// Where the directive sits in the text it was read from.
    public var range: Range<String.Index>

    /// Desktop's grammar: `(?<=^|\s)::name{attributes}`, a name of up to 64 lowercase letters,
    /// digits and hyphens, attributes of up to 2,048 characters with no braces.
    private static let directive = try! NSRegularExpression(pattern: #"(?<=^|\s)::([a-z][a-z0-9-]{0,63})(?:\{([^{}]{0,2048})\})?"#)
    private static let attribute = try! NSRegularExpression(pattern: #"([a-z][\w-]{0,63})=(?:"([^"]*)"|'([^']*)')"#)
    /// The ids hermes-genui's store gives its boards.
    private static let boardID = try! NSRegularExpression(pattern: #"^[0-9a-f]{8}$"#)

    /// Every directive in `text`, in order.
    public static func all(in text: String) -> [TranscriptDirective] {
        let whole = NSRange(text.startIndex..., in: text)
        return directive.matches(in: text, range: whole).compactMap { match in
            guard let range = Range(match.range, in: text), let nameRange = Range(match.range(at: 1), in: text) else { return nil }
            let body = Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? ""
            return TranscriptDirective(name: String(text[nameRange]), attributes: attributes(body), range: range)
        }
    }

    /// The attributes of a directive's braces. A key given twice keeps its first value.
    static func attributes(_ body: String) -> [String: String] {
        var result: [String: String] = [:]
        for match in attribute.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            guard let key = Range(match.range(at: 1), in: body).map({ String(body[$0]) }) else { continue }
            let value = (Range(match.range(at: 2), in: body) ?? Range(match.range(at: 3), in: body)).map { String(body[$0]) } ?? ""
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    /// The board a line names, when the line is one `::blocks{id="…"}` and nothing else: how
    /// hermes-genui writes it, on its own line. A directive inside a sentence stays text.
    public static func boardID(inLine line: Substring) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("::blocks{"), trimmed.hasSuffix("}") else { return nil }
        let found = all(in: trimmed)
        guard found.count == 1, let only = found.first, only.name == "blocks",
              only.range == trimmed.startIndex..<trimmed.endIndex,
              let id = only.attributes["id"],
              isBoardID(id)
        else { return nil }
        return id
    }

    /// Whether `id` is shaped like a hermes-genui board id: eight lowercase hex digits.
    public static func isBoardID(_ id: String) -> Bool {
        boardID.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
    }
}
