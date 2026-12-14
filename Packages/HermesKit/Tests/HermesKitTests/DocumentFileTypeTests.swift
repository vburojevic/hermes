import Testing
@testable import HermesKit

/// Which files the Inspector's File tab shows with Quick Look and which it offers to save only
/// (docs/inspector.md §2.9).
@Suite("Office documents in the File tab")
struct DocumentFileTypeTests {
    @Test("PDF, Office, rich text and iWork files preview", arguments: [
        "paper.pdf", "report.docx", "old.doc", "budget.xlsx", "budget.xls", "deck.pptx", "deck.ppt",
        "notes.rtf", "letter.pages", "sheet.numbers", "talk.key",
    ])
    func previews(_ name: String) {
        #expect(DocumentFileType(path: "/srv/out/\(name)")?.previews == true)
    }

    @Test("OpenDocument files are recognized but offered to save only",
          arguments: ["text.odt", "sheet.ods", "slides.odp"])
    func savesOnly(_ name: String) {
        let type = DocumentFileType(path: "docs/\(name)")
        #expect(type != nil)
        #expect(type?.previews == false)
    }

    @Test("The extension is matched case-insensitively and names the kind")
    func names() {
        #expect(DocumentFileType(path: "REPORT.DOCX")?.name == "Word document")
        #expect(DocumentFileType(path: "a/b/Plan.Numbers")?.name == "Numbers spreadsheet")
    }

    @Test("Other files, folders with dots and dotfiles aren't documents", arguments: [
        "main.swift", "README.md", "photo.png", "archive.docx.zip", "docx", ".docx",
        "folder.docx/readme", "", "notes.",
    ])
    func others(_ path: String) {
        #expect(DocumentFileType(path: path) == nil)
    }
}
