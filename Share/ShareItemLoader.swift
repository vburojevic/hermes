import Foundation
import HermesPush
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import UniformTypeIdentifiers

/// Something shared that stays out of the message, shown on its own card with a notice
/// (`docs/composer.md` §8.3).
struct RefusedShareItem: Sendable, Identifiable, Equatable {
    enum Reason: Sendable, Equatable {
        /// A file over `ShareMessageComposer.maxFileBytes`.
        case tooLarge
        /// A kind Hermes can't take, such as a contact card.
        case unsupported
        /// The sharing app never handed it over.
        case unreadable
    }

    let id = UUID()
    var name: String
    var kind: ShareFileKind
    var byteCount: Int?
    var reason: Reason
}

/// Everything extracted from the host app's share items, already staged in the App Group directory
/// for `shareID` so images are scaled to 1600 px JPEG and files are copied on disk without holding
/// 20 MB buffers in extension memory (`docs/composer.md` §8.3).
struct LoadedShareDraft: Sendable {
    var shareID: UUID
    var sharedText: String?
    var sharedURLs: [String]
    /// The page title the sharing app gave with a link. Nothing is ever loaded from the page.
    var linkTitle: String?
    var attachments: [StagedShareAttachment]
    var requirements: ShareContentRequirements
    /// Photos past `ShareMessageComposer.maxImages`, which stay behind.
    var droppedPhotoCount: Int
    var refused: [RefusedShareItem]

    var hasContent: Bool {
        !(sharedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !sharedURLs.isEmpty
            || !attachments.isEmpty
    }

    var photos: [StagedShareAttachment] { attachments.filter { $0.kind == .image } }
    var files: [StagedShareAttachment] { attachments.filter { $0.kind != .image } }
}

/// Extracts links, text, images, PDFs and files from `NSExtensionItem` attachments while staying
/// within a Share extension's memory budget.
enum ShareItemLoader {
    nonisolated private struct ProviderBox: @unchecked Sendable {
        let provider: NSItemProvider
        /// The title the sharing app gave the item this provider belongs to.
        let itemTitle: String?
    }

    /// How many photos are on their way, so the sheet can say "Preparing 3 photos…" before any is
    /// ready. Contact cards are images to some apps; they don't count.
    static func photoCount(in extensionItems: [NSExtensionItem]) -> Int {
        extensionItems
            .flatMap { $0.attachments ?? [] }
            .filter {
                $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                    && !$0.hasItemConformingToTypeIdentifier(UTType.vCard.identifier)
            }
            .count
    }

    static func load(
        from extensionItems: [NSExtensionItem],
        shareID: UUID,
        store: ShareStore = .current
    ) async -> LoadedShareDraft {
        let stagingDir = store.stagingDirectory(for: shareID)
        var textParts: [String] = []
        var urls: [String] = []
        var linkTitle: String?
        var attachments: [StagedShareAttachment] = []
        var refused: [RefusedShareItem] = []
        var droppedPhotos = 0
        var hasBinaryFiles = false
        var hasTextFiles = false

        let providers: [ProviderBox] = extensionItems.flatMap { item in
            let title = (item.attributedTitle ?? item.attributedContentText)?.string
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (item.attachments ?? []).map { ProviderBox(provider: $0, itemTitle: title) }
        }
        func photoCount() -> Int { attachments.count { $0.kind == .image } }

        func record(_ result: FileStageResult) {
            switch result {
            case .staged(let item, let binary):
                if item.kind == .image {
                    if photoCount() >= ShareMessageComposer.maxImages {
                        if let url = stagingDir?.appending(path: item.relativePath) {
                            try? FileManager.default.removeItem(at: url)
                        }
                        droppedPhotos += 1
                    } else {
                        attachments.append(item)
                    }
                } else {
                    attachments.append(item)
                    if binary { hasBinaryFiles = true } else { hasTextFiles = true }
                }
            case .tooLarge(let name, let bytes):
                refused.append(RefusedShareItem(
                    name: name, kind: ShareMessageComposer.fileKind(filename: name), byteCount: bytes, reason: .tooLarge
                ))
            case .failed(let name):
                refused.append(RefusedShareItem(
                    name: name, kind: ShareMessageComposer.fileKind(filename: name), byteCount: nil, reason: .unreadable
                ))
            }
        }

        for box in providers {
            let provider = box.provider

            // A contact card conforms to text, so it is caught before text and files.
            if provider.hasItemConformingToTypeIdentifier(UTType.vCard.identifier) {
                let bytes = await loadByteCount(from: provider, typeIdentifier: UTType.vCard.identifier)
                refused.append(RefusedShareItem(
                    name: String(localized: "Contact card"), kind: .contact, byteCount: bytes, reason: .unsupported
                ))
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if photoCount() >= ShareMessageComposer.maxImages {
                    droppedPhotos += 1
                    continue
                }
                if let staged = await stageImage(from: provider, in: stagingDir) {
                    attachments.append(staged)
                } else {
                    refused.append(RefusedShareItem(
                        name: provider.suggestedName ?? String(localized: "Photo"), kind: .image, byteCount: nil, reason: .unreadable
                    ))
                }
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                #if os(macOS)
                // The Share menu hands a PDF over by its URL with no suggested name, so its file
                // representation is a copy called "PDF document"; read through the URL, it keeps its
                // own name.
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    let byURL = await stageFileURL(from: provider, in: stagingDir)
                    if case .failed = byURL {} else {
                        record(byURL)
                        continue
                    }
                }
                #endif
                record(await stageFile(from: provider, typeIdentifier: UTType.pdf.identifier, defaultExtension: "pdf", in: stagingDir))
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                record(await stageFileURL(from: provider, in: stagingDir))
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await loadWebURL(from: provider) {
                    if !urls.contains(url.absoluteString) {
                        urls.append(url.absoluteString)
                    }
                    if linkTitle == nil, let title = box.itemTitle, !title.isEmpty, title != url.absoluteString {
                        linkTitle = title
                    }
                    continue
                }
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = await loadText(from: provider) {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        textParts.append(trimmed)
                    }
                    continue
                }
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
                record(await stageFile(from: provider, typeIdentifier: UTType.data.identifier, defaultExtension: nil, in: stagingDir))
            }
        }

        // Safari hands over a page as its link and again as text; the link card says it once.
        textParts.removeAll { urls.contains($0) }
        let combinedText = textParts.isEmpty ? nil : textParts.joined(separator: "\n\n")
        return LoadedShareDraft(
            shareID: shareID,
            sharedText: combinedText,
            sharedURLs: urls,
            linkTitle: linkTitle,
            attachments: attachments,
            requirements: ShareContentRequirements(
                hasImages: attachments.contains { $0.kind == .image },
                hasBinaryFiles: hasBinaryFiles,
                hasTextFiles: hasTextFiles
            ),
            droppedPhotoCount: droppedPhotos,
            refused: refused
        )
    }

    /// A small copy of a staged photo for the sheet's strip, decoded at about 180 px so the strip
    /// never holds the full photos, and off the main actor so the sheet opens without waiting on it.
    @concurrent
    nonisolated static func thumbnail(of attachment: StagedShareAttachment, shareID: UUID, store: ShareStore = .current) async -> CGImage? {
        guard let url = store.attachmentURL(for: attachment, shareID: shareID),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 180,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - Private loaders

    private enum FileStageResult: Sendable {
        case staged(StagedShareAttachment, isBinary: Bool)
        case tooLarge(String, bytes: Int?)
        case failed(String)
    }

    private static func loadByteCount(from provider: NSItemProvider, typeIdentifier: String) async -> Int? {
        let box = ProviderBox(provider: provider, itemTitle: nil)
        return await withCheckedContinuation { continuation in
            box.provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data?.count)
            }
        }
    }

    private static func loadWebURL(from provider: NSItemProvider) async -> URL? {
        let box = ProviderBox(provider: provider, itemTitle: nil)
        return await withCheckedContinuation { continuation in
            box.provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL, !url.isFileURL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil), !url.isFileURL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str), url.scheme == "http" || url.scheme == "https" {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        let box = ProviderBox(provider: provider, itemTitle: nil)
        return await withCheckedContinuation { continuation in
            box.provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Downscales via `CGImageSourceCreateWithURL` when a file representation is available so
    /// large photos never decode full-resolution bitmaps into extension memory.
    private static func stageImage(from provider: NSItemProvider, in directory: URL?) async -> StagedShareAttachment? {
        guard let directory else { return nil }
        let box = ProviderBox(provider: provider, itemTitle: nil)
        let id = UUID()
        let relative = "\(id.uuidString).jpg"
        let destination = directory.appending(path: relative)
        let suggested = box.provider.suggestedName ?? "Image"
        let filename = suggested.lowercased().hasSuffix(".jpg") || suggested.lowercased().hasSuffix(".jpeg")
            ? suggested : "\(suggested).jpg"

        return await withCheckedContinuation { continuation in
            box.provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                if let url, let bytes = Self.writeScaledJPEG(fromURL: url, to: destination) {
                    continuation.resume(returning: StagedShareAttachment(
                        id: id, kind: .image, filename: filename, relativePath: relative, byteCount: bytes
                    ))
                    return
                }
                box.provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                    let data: Data? = switch item {
                    case let url as URL: try? Data(contentsOf: url)
                    #if os(macOS)
                    case let image as NSImage: image.tiffRepresentation
                    #else
                    case let image as UIImage: image.jpegData(compressionQuality: 0.82)
                    #endif
                    case let raw as Data: raw
                    default: nil
                    }
                    if let data, let bytes = Self.writeScaledJPEG(fromData: data, to: destination) {
                        continuation.resume(returning: StagedShareAttachment(
                            id: id, kind: .image, filename: filename, relativePath: relative, byteCount: bytes
                        ))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    private static func stageFile(
        from provider: NSItemProvider,
        typeIdentifier: String,
        defaultExtension: String?,
        in directory: URL?
    ) async -> FileStageResult {
        guard let directory else { return .failed(provider.suggestedName ?? "File") }
        let box = ProviderBox(provider: provider, itemTitle: nil)
        let fallbackName = box.provider.suggestedName ?? "File"

        return await withCheckedContinuation { continuation in
            box.provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: .failed(fallbackName))
                    return
                }
                let result = Self.copyStagedFile(
                    from: url,
                    fallbackName: fallbackName,
                    defaultExtension: defaultExtension,
                    toDirectory: directory
                )
                continuation.resume(returning: result)
            }
        }
    }

    /// Files hands a file over by its URL. Asking for the file-URL type's file representation
    /// copies the URL record itself (a few hundred bytes called "file URL"), so the URL is read
    /// with `loadItem` and the file it points to is copied.
    private static func stageFileURL(from provider: NSItemProvider, in directory: URL?) async -> FileStageResult {
        guard let directory else { return .failed(provider.suggestedName ?? "File") }
        let box = ProviderBox(provider: provider, itemTitle: nil)
        let fallbackName = box.provider.suggestedName ?? "File"

        return await withCheckedContinuation { continuation in
            box.provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let fileURL: URL? = switch item {
                case let url as URL: url
                case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
                default: nil
                }
                guard let fileURL, fileURL.isFileURL else {
                    continuation.resume(returning: .failed(fallbackName))
                    return
                }
                let scoped = fileURL.startAccessingSecurityScopedResource()
                defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
                continuation.resume(returning: Self.copyStagedFile(
                    from: fileURL,
                    fallbackName: fallbackName,
                    defaultExtension: nil,
                    toDirectory: directory
                ))
            }
        }
    }

    nonisolated private static func copyStagedFile(
        from sourceURL: URL,
        fallbackName: String,
        defaultExtension: String?,
        toDirectory directory: URL
    ) -> FileStageResult {
        let values = try? sourceURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let isFolder = values?.isDirectory == true
        var baseName = sourceURL.lastPathComponent.isEmpty ? fallbackName : sourceURL.lastPathComponent
        if let defaultExtension, (baseName as NSString).pathExtension.isEmpty, !isFolder {
            baseName += ".\(defaultExtension)"
        }
        let displayName = isFolder ? "\(baseName).zip" : baseName

        // Image files picked through Files become image attachments, scaled to 1600 px JPEG.
        if !isFolder, let extType = UTType(filenameExtension: (displayName as NSString).pathExtension), extType.conforms(to: .image) {
            let id = UUID()
            let relative = "\(id.uuidString).jpg"
            let destination = directory.appending(path: relative)
            if let bytes = writeScaledJPEG(fromURL: sourceURL, to: destination) {
                return .staged(
                    StagedShareAttachment(id: id, kind: .image, filename: displayName, relativePath: relative, byteCount: bytes),
                    isBinary: false
                )
            }
        }

        if let size = values?.fileSize, size > ShareMessageComposer.maxFileBytes {
            return .tooLarge(displayName, bytes: size)
        }

        let id = UUID()
        let ext = (displayName as NSString).pathExtension
        let relative = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        let destination = directory.appending(path: relative)

        var outcome: FileStageResult = .failed(displayName)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: isFolder ? .forUploading : [], error: &coordinationError) { readable in
            let readableSize = (try? readable.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if readableSize > ShareMessageComposer.maxFileBytes {
                outcome = .tooLarge(displayName, bytes: readableSize)
                return
            }
            do {
                try FileManager.default.copyItem(at: readable, to: destination)
                let finalSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? readableSize
                if finalSize > ShareMessageComposer.maxFileBytes {
                    try? FileManager.default.removeItem(at: destination)
                    outcome = .tooLarge(displayName, bytes: finalSize)
                    return
                }
                let sample = readPrefix(of: destination, maxBytes: 4096)
                let isBinary = ShareMessageComposer.isBinaryFile(filename: displayName, dataSample: sample)
                outcome = .staged(
                    StagedShareAttachment(id: id, kind: .file, filename: displayName, relativePath: relative, byteCount: finalSize),
                    isBinary: isBinary
                )
            } catch {
                outcome = .failed(displayName)
            }
        }
        if coordinationError != nil { return .failed(displayName) }
        return outcome
    }

    nonisolated private static func readPrefix(of url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }

    nonisolated private static func writeScaledJPEG(fromURL url: URL, to destination: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return writeScaledJPEG(from: source, to: destination)
    }

    nonisolated private static func writeScaledJPEG(fromData data: Data, to destination: URL) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return writeScaledJPEG(from: source, to: destination)
    }

    nonisolated private static func writeScaledJPEG(from source: CGImageSource, to destination: URL) -> Int? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: ShareMessageComposer.maxImagePixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
