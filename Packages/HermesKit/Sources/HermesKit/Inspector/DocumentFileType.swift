import Foundation

/// A document in the File tab (docs/inspector.md §2.9): PDF, Word, Excel, PowerPoint, rich text
/// and iWork files show with Quick Look; OpenDocument files, which Quick Look doesn't draw, are
/// offered to save or share only. Neither is read as text.
public struct DocumentFileType: Sendable, Hashable {
    /// What the tab calls it: "Word document".
    public let name: String
    /// Whether Quick Look draws it on iPhone, iPad and the Mac.
    public let previews: Bool

    private static let byExtension: [String: DocumentFileType] = [
        "pdf": .init(name: String(localized: "PDF document"), previews: true),
        "docx": .init(name: String(localized: "Word document"), previews: true),
        "doc": .init(name: String(localized: "Word document"), previews: true),
        "xlsx": .init(name: String(localized: "Excel spreadsheet"), previews: true),
        "xls": .init(name: String(localized: "Excel spreadsheet"), previews: true),
        "pptx": .init(name: String(localized: "PowerPoint presentation"), previews: true),
        "ppt": .init(name: String(localized: "PowerPoint presentation"), previews: true),
        "rtf": .init(name: String(localized: "Rich text document"), previews: true),
        "pages": .init(name: String(localized: "Pages document"), previews: true),
        "numbers": .init(name: String(localized: "Numbers spreadsheet"), previews: true),
        "key": .init(name: String(localized: "Keynote presentation"), previews: true),
        "odt": .init(name: String(localized: "OpenDocument text"), previews: false),
        "ods": .init(name: String(localized: "OpenDocument spreadsheet"), previews: false),
        "odp": .init(name: String(localized: "OpenDocument presentation"), previews: false),
    ]

    private init(name: String, previews: Bool) {
        self.name = name
        self.previews = previews
    }

    /// The document a path names by its extension; nil for any other file.
    public init?(path: String) {
        var name = Substring(path)
        if let slash = name.lastIndex(of: "/") { name = name[name.index(after: slash)...] }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex,
              let type = Self.byExtension[name[name.index(after: dot)...].lowercased()]
        else { return nil }
        self = type
    }
}
