import Foundation

/// Pure formatting and limit rules for messages shared from the share sheet (`docs/composer.md` §8).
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
}
