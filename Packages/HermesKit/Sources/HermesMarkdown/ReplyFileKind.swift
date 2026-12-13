import Foundation

/// What a file card says a file is, from its extension alone (docs/chat.md §3a): the words before
/// its size ("Word document · 48 KB") and the glyph on its tile. Nothing is read to decide it, so
/// the card names a file before the gateway has answered anything about it.
public struct ReplyFileKind: Hashable, Sendable {
    /// "PDF document", "Spreadsheet", "PSD file".
    public let name: String
    /// The SF Symbol on the card's tile.
    public let symbol: String

    public init(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        if let known = Self.known[ext] {
            self = known
        } else {
            name = ext.isEmpty ? String(localized: "File") : String(localized: "\(ext.uppercased()) file")
            symbol = "doc"
        }
    }

    private init(_ name: String, _ symbol: String) {
        self.name = name
        self.symbol = symbol
    }

    private static let known: [String: ReplyFileKind] = {
        var kinds: [String: ReplyFileKind] = [:]
        func add(_ extensions: [String], _ kind: ReplyFileKind) {
            for ext in extensions { kinds[ext] = kind }
        }
        add(["pdf"], .init(String(localized: "PDF document"), "doc.richtext"))
        add(["doc", "docx"], .init(String(localized: "Word document"), "doc.text"))
        add(["odt", "rtf", "pages"], .init(String(localized: "Document"), "doc.text"))
        add(["xls", "xlsx"], .init(String(localized: "Excel spreadsheet"), "tablecells"))
        add(["csv", "tsv", "numbers", "ods"], .init(String(localized: "Spreadsheet"), "tablecells"))
        add(["ppt", "pptx", "key", "odp"], .init(String(localized: "Presentation"), "rectangle.on.rectangle"))
        add(["zip"], .init(String(localized: "ZIP archive"), "doc.zipper"))
        add(["gz", "tgz", "tar", "7z", "rar", "bz2", "xz"], .init(String(localized: "Archive"), "doc.zipper"))
        add(["txt", "md", "markdown", "log"], .init(String(localized: "Text"), "doc.plaintext"))
        add(["json", "yaml", "yml", "toml", "xml", "html", "css", "js", "ts", "py", "swift", "rs", "go",
             "rb", "sh", "sql", "c", "h", "cpp", "java", "kt"],
            .init(String(localized: "Code"), "chevron.left.forwardslash.chevron.right"))
        add(["mp3", "m4a", "wav", "aac", "flac", "ogg", "opus"], .init(String(localized: "Audio"), "waveform"))
        add(["mp4", "mov", "m4v", "webm", "mkv"], .init(String(localized: "Video"), "film"))
        add(["png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "svg"], .init(String(localized: "Picture"), "photo"))
        return kinds
    }()

    /// The card's second line: the kind, then the size once the gateway has given it.
    public func meta(bytes: Int64?) -> String {
        guard let bytes else { return name }
        return "\(name) · \(bytes.formatted(.byteCount(style: .file)))"
    }
}
