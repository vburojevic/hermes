import Foundation
import HermesKit
import OSLog
import PDFKit
import UniformTypeIdentifiers

/// A document going with the next message (`composerFiles`): a PDF, a log, source, anything.
/// Over the gateway protocol it's uploaded (`file.attach` / `pdf.attach`); the API server has
/// no upload, so its text goes inline.
nonisolated struct FileAttachment: Identifiable, Equatable, Sendable {
    let id = UUID()
    var name: String
    var data: Data

    /// The app takes files up to this size (`FileUpload.appLimit`).
    static let maximumSize = FileUpload.appLimit

    var isPDF: Bool {
        UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .pdf) ?? false
    }

    var symbol: String {
        isPDF ? "doc.richtext.fill" : "doc.text"
    }

    var mimeType: String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    var dataURL: String {
        "data:\(mimeType);base64,\(data.base64EncodedString())"
    }

    /// The file as text for the API server, or `nil` when it isn't text (or a PDF with a text layer).
    var inlineText: String? {
        if isPDF {
            guard let text = PDFDocument(data: data)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\u{0}") else { return nil }
        return text
    }

    /// Why a picked file didn't load, with the system's error when there was one, so the
    /// refusal can say why (`docs/errors.md` §10.1).
    enum LoadError: Error {
        case tooLarge(String)
        case unreadable(String, (any Error)?)
        case notDownloaded(String)

        /// The "Can't Attach" line for this file.
        var problem: Problem {
            switch self {
            case .tooLarge(let name): Problem.attachTooLarge(name: name)
            case .unreadable(let name, let error): Problem.attachUnreadable(name: name, error: error)
            case .notDownloaded(let name): Problem.attachNotDownloaded(name: name)
            }
        }
    }

    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "composer")

    /// Reads a file the person picked, inside its security scope.
    static func load(_ url: URL) throws -> FileAttachment {
        let read = try read(url, limit: maximumSize)
        return FileAttachment(name: read.name, data: read.data)
    }

    /// A picked file's name and contents, up to `limit` bytes when there is one.
    ///
    /// The read is coordinated: a file in iCloud Drive or another provider's folder may not be on
    /// the device yet, and only a coordinated read downloads it first (`Data(contentsOf:)` on it
    /// fails). A package or folder (a Pages document) is read as a zip of it.
    static func read(_ url: URL, limit: Int? = nil) throws -> (name: String, data: Data) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isUbiquitousItemKey, .fileSizeKey])
        let isFolder = values?.isDirectory == true
        let name = FileUpload.uploadName(url.lastPathComponent, isFolder: isFolder)
        if FileUpload.isOver(values?.fileSize, limit: limit) { throw LoadError.tooLarge(name) }

        var outcome: Result<Data, LoadError> = .failure(.unreadable(name, nil))
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: isFolder ? .forUploading : [], error: &coordinationError) { readable in
            if FileUpload.isOver(try? readable.resourceValues(forKeys: [.fileSizeKey]).fileSize, limit: limit) {
                outcome = .failure(.tooLarge(name))
                return
            }
            let data: Data
            do {
                data = try Data(contentsOf: readable)
            } catch {
                outcome = .failure(.unreadable(name, error))
                return
            }
            if FileUpload.isOver(data.count, limit: limit) {
                outcome = .failure(.tooLarge(name))
            } else {
                outcome = .success(data)
            }
        }
        if let coordinationError {
            // Logged as domain and code: the description carries the file's path.
            logger.error("attach: a picked file couldn't be read (\(coordinationError.domain, privacy: .public) \(coordinationError.code, privacy: .public))")
            throw values?.isUbiquitousItem == true ? LoadError.notDownloaded(name) : LoadError.unreadable(name, coordinationError)
        }
        return (name, try outcome.get())
    }
}

// MARK: - Attaching (`docs/errors.md` §10.1)

extension ConversationModel {
    /// Picked, pasted or dropped files: images become pictures where the chat sends them,
    /// anything else goes as a file. The API server can only take files it can read as text.
    /// What can't be attached is said, one line per file, never dropped.
    func attachFiles(_ urls: [URL]) async {
        var problems: [Problem] = []
        for url in urls {
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true, supportsImages {
                let data = await Task.detached(priority: .userInitiated) { try? FileAttachment.read(url).data }.value
                if let data, let attachment = await ImageAttachment.make(from: data) {
                    attachments.append(attachment)
                    continue
                }
            }
            do {
                let file = try await Task.detached { try FileAttachment.load(url) }.value
                if !usesGateway, file.inlineText == nil {
                    problems.append(.attachNotText(name: file.name))
                    continue
                }
                files.append(file)
            } catch let error as FileAttachment.LoadError {
                problems.append(error.problem)
            } catch {
                problems.append(.attachUnreadable(name: url.lastPathComponent, error: error))
            }
        }
        attachProblems += problems
    }

    /// Picture bytes from the photo picker, the camera, a paste or a drop. A picture that
    /// doesn't load or decode is said, so it never just goes missing. `name` is the file's
    /// name when there is one.
    func attachPicture(_ data: Data?, name: String? = nil) async {
        guard supportsImages else {
            attachProblems.append(.attachNoPictures())
            return
        }
        if let data, let attachment = await ImageAttachment.make(from: data) {
            attachments.append(attachment)
        } else {
            attachProblems.append(.attachPicture(name: name))
        }
    }
}
