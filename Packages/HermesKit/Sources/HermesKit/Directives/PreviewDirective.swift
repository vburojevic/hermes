import Foundation

/// `::preview{file="site/planner.html"}`: a page from the gateway shown in the reply, in a
/// sandbox with no network, once the person says yes for that chat (`docs/chat.md` §3b). Hermes
/// Desktop writes `path=`; models write `file=`. Both are read, `file` first.
public struct PreviewDirective: Hashable, Sendable {
    /// The page as the reply names it: absolute, from home (`~/`), or inside the chat's folder.
    public var file: String
    public var title: String?

    public init(file: String, title: String? = nil) {
        self.file = file
        self.title = title
    }

    static let maxPath = 1024
    static let maxTitle = 140
    /// More are the agent's mistake; the rest stay their words.
    public static let maxPerReply = 2
    /// What a page can be. Anything else opens in the Inspector from its link like any file.
    static let pageExtensions: Set<String> = ["html", "htm", "xhtml"]

    /// The directive when the line is one `::preview{…}` and nothing else, naming a page. A
    /// directive inside a sentence stays text, as `::blocks` does.
    public static func parse(_ line: some StringProtocol) -> PreviewDirective? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.utf8.count <= maxPath + 200, trimmed.hasPrefix("::preview{"), trimmed.hasSuffix("}") else { return nil }
        let found = TranscriptDirective.all(in: trimmed)
        guard found.count == 1, let only = found.first, only.name == "preview",
              only.range == trimmed.startIndex..<trimmed.endIndex,
              let file = (only.attributes["file"] ?? only.attributes["path"])?.trimmingCharacters(in: .whitespaces),
              isPage(file)
        else { return nil }
        let title = only.attributes["title"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PreviewDirective(file: file, title: title.flatMap { $0.isEmpty ? nil : String($0.prefix(maxTitle)) })
    }

    /// A path to an HTML page that steps nowhere: no `..` or inner `.`, no hidden folder or file, no
    /// control characters, no scheme.
    static func isPage(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= maxPath, !path.hasPrefix("//"),
              !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0 == "\\" }),
              !path.contains(":") else { return false }
        // `./` at the start is the chat's folder, written out; anywhere else `.` steps sideways.
        let parts = (path.hasPrefix("./") ? path.dropFirst(2) : path[...]).split(separator: "/", omittingEmptySubsequences: true)
        guard let name = parts.last,
              !parts.contains(where: { $0.hasPrefix(".") }),
              let dot = name.lastIndex(of: "."), dot > name.startIndex else { return false }
        return pageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// The page's gateway path: as written when absolute or from home, else inside `folder` (the
    /// chat's working folder). Nil for a relative page in a chat with no folder.
    public func path(in folder: String?) -> String? {
        if file.hasPrefix("/") || file.hasPrefix("~/") { return file }
        guard let folder = folder?.trimmingCharacters(in: .whitespaces), !folder.isEmpty,
              folder.hasPrefix("/") || folder.hasPrefix("~/") else { return nil }
        let base = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let relative = file.hasPrefix("./") ? String(file.dropFirst(2)) : file
        return base + "/" + relative
    }

    /// The page's name for its card: the title it was given, else its file name.
    public var displayTitle: String {
        title ?? file.split(separator: "/").last.map(String.init) ?? file
    }

    /// The directive as the agent wrote it, for redaction and copies that keep it.
    public var line: String {
        var attributes = #"file="\#(file)""#
        if let title { attributes += #" title="\#(title.replacing("\"", with: "'"))""# }
        return "::preview{\(attributes)}"
    }
}

/// Words a page offers for the composer (`docs/chat.md` §3b): plain text only, never sent by
/// itself. Control and invisible reordering characters go, lines are kept, and the length is
/// capped so a page can't bury the person's own draft.
public enum PageDraft {
    public static let maxLength = 2000

    /// The words to put in the composer, or nil when nothing readable is left.
    public static func clean(_ text: String) -> String? {
        let kept = text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
        let cleaned = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(maxLength))
    }
}

/// The chats where the person said yes to showing pages (`docs/chat.md` §3b): asked once per
/// chat, remembered on this device. Only chat ids are kept, the newest last, so the list stays
/// small however many chats there are.
public struct PreviewConsent: Codable, Hashable, Sendable {
    public static let limit = 300
    private(set) var chats: [String] = []

    public init() {}

    public func allows(_ chatID: String) -> Bool {
        chats.contains(chatID)
    }

    public mutating func allow(_ chatID: String) {
        guard !chatID.isEmpty else { return }
        chats.removeAll { $0 == chatID }
        chats.append(chatID)
        if chats.count > Self.limit { chats.removeFirst(chats.count - Self.limit) }
    }

    public mutating func forget(_ chatID: String) {
        chats.removeAll { $0 == chatID }
    }

    public mutating func forgetAll() {
        chats.removeAll()
    }
}
