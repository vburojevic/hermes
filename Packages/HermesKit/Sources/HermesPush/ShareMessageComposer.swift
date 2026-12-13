import Foundation
import UniformTypeIdentifiers

/// Pure formatting and limit rules for messages shared from the share sheet (`docs/composer.md` §8.3).
public enum ShareMessageComposer {
    /// Same per-file cap as `+ → Files` (`FileUpload.appLimit`).
    public static let maxFileBytes = 20 * 1024 * 1024
    /// Same per-message image cap as the composer (`docs/composer.md` §2).
    public static let maxImages = 10
    /// Same longest-edge pixel size as `ImageAttachment.maxPixelSize`.
    public static let maxImagePixelSize = 1600

    /// Combines the person's note, any shared text and any shared URLs into the outgoing message
    /// text, deduplicating URLs that already appear in the note or shared text.
    public static func compose(note: String, sharedText: String?, sharedURLs: [String]) -> String {
        var sections: [String] = []
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            sections.append(trimmedNote)
        }
        if let text = sharedText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text != trimmedNote {
            sections.append(text)
        }
        let existing = sections.joined(separator: "\n")
        var seenURLs = Set<String>()
        for raw in sharedURLs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenURLs.insert(trimmed).inserted else { continue }
            if existing.contains(trimmed) { continue }
            sections.append(trimmed)
        }
        return sections.joined(separator: "\n\n")
    }

    /// Classifies whether a file name is likely plain text or a PDF with text (accepted inline by
    /// API-server-only gateways) versus a binary file that needs the gateway protocol.
    public static func isBinaryFile(filename: String, dataSample: Data? = nil) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        if ext == "pdf" { return false }
        let knownTextExtensions: Set<String> = [
            "txt", "md", "markdown", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css",
            "csv", "tsv", "log", "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "h",
            "cpp", "hpp", "m", "mm", "java", "kt", "rb", "sh", "zsh", "bash", "sql", "ini", "cfg",
            "conf", "env", "rtf", "svg"
        ]
        if knownTextExtensions.contains(ext) { return false }
        if let dataSample {
            if let text = String(data: dataSample, encoding: .utf8), !text.contains("\u{0}") {
                return false
            }
            return true
        }
        return true
    }

    /// How many photos stay behind when `count` are shared: the first `maxImages` go.
    public static func droppedPhotoCount(shared count: Int) -> Int {
        max(0, count - maxImages)
    }

    /// The number of words in shared text, for the text card's "Text · N words" line.
    public static func wordCount(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    /// What a shared file is, in a word, for its card ("PDF · 2.4 MB"): the kind people know it
    /// by, else its extension in capitals, else "File".
    public static func fileKind(filename: String) -> ShareFileKind {
        let ext = (filename as NSString).pathExtension
        guard !ext.isEmpty else { return .other("File") }
        guard let type = UTType(filenameExtension: ext) else { return .other(ext.uppercased()) }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .vCard) { return .contact }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .text) { return .text }
        return .other(ext.uppercased())
    }
}

/// The kind of a shared file, which picks its card's glyph and names it in a word.
public enum ShareFileKind: Sendable, Equatable {
    case pdf, video, audio, image, archive, text, contact
    case other(String)

    /// The word on the card, in front of the size.
    public var label: String {
        switch self {
        case .pdf: "PDF"
        case .video: "Video"
        case .audio: "Audio"
        case .image: "Image"
        case .archive: "Archive"
        case .text: "Text"
        case .contact: "vCard"
        case .other(let label): label
        }
    }

    /// The SF Symbol on the card's tile.
    public var symbolName: String {
        switch self {
        case .video: "film"
        case .audio: "waveform"
        case .image: "photo"
        case .archive: "doc.zipper"
        case .contact: "person.crop.rectangle"
        case .pdf, .text, .other: "doc.text"
        }
    }
}
