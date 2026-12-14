import Foundation

/// A paragraph that is nothing but one picture or one link, drawn as a card instead of a line of
/// words (docs/chat.md §3a): a picture, a file on the gateway (how a reply's `MEDIA:` lines
/// arrive) or a link to a service `LinkCard` knows. The Mac's reply text hosts each as a block,
/// so both platforms read paragraphs the same way.
public enum ReplyCard: Hashable, Sendable {
    case picture(source: String, alt: String)
    /// A link to a file on the gateway; `path` as `filePath(fromLink:)` reads it.
    case file(path: String, name: String)
    case link(LinkCard)

    public init?(paragraph inlines: [MarkdownInline]) {
        let meaningful = inlines.filter {
            switch $0 {
            case .softBreak, .lineBreak: false
            case .text(let text): !text.trimmingCharacters(in: .whitespaces).isEmpty
            default: true
            }
        }
        guard meaningful.count == 1 else { return nil }
        switch meaningful[0] {
        case .image(let source?, let alt):
            self = .picture(source: source, alt: alt)
        case .link(let destination?, let content):
            if let path = Self.filePath(fromLink: destination) {
                let words = content.map(\.plainText).joined().trimmingCharacters(in: .whitespaces)
                self = .file(path: path, name: words.isEmpty ? (path as NSString).lastPathComponent : words)
            } else if let url = URL(string: destination), let card = LinkCard(url: url) {
                self = .link(card)
            } else {
                return nil
            }
        default:
            return nil
        }
    }

    /// A link's destination, when it names a file: an absolute or home path, or a local `file:`
    /// URL. `GatewayFileLink` reads links with this, so a card and a tap agree on what's a file.
    public static func filePath(fromLink destination: String) -> String? {
        let trimmed = destination.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("file:") {
            guard let url = URL(string: trimmed), (url.host() ?? "").isEmpty || url.host() == "localhost" else { return nil }
            return file(url.path(percentEncoded: false))
        }
        return file(trimmed.removingPercentEncoding ?? trimmed)
    }

    /// Absolute or home, and a file with an extension (a folder, `/usr/bin/env` or `/health`
    /// isn't one; nor is a hidden name like `.zshrc`).
    public static func file(_ path: String) -> String? {
        guard path.hasPrefix("/") || path.hasPrefix("~/"), !path.hasPrefix("//") else { return nil }
        guard let name = path.split(separator: "/").last,
              name.wholeMatch(of: #/[^.].*\.[A-Za-z0-9]{1,10}/#) != nil else { return nil }
        return path
    }
}
