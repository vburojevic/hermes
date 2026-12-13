import Foundation
import HermesPush
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import UniformTypeIdentifiers

/// Everything extracted from the host app's share items, already staged in the App Group directory
/// for `shareID` so images are scaled to 1600 px JPEG and files are copied on disk without holding
/// 20 MB buffers in extension memory (`docs/composer.md` §8).
struct LoadedShareDraft: Sendable {
    var shareID: UUID
    var sharedText: String?
    var sharedURLs: [String]
    var attachments: [StagedShareAttachment]
    var requirements: ShareContentRequirements
    var warnings: [String]

    var hasContent: Bool {
        !(sharedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !sharedURLs.isEmpty
            || !attachments.isEmpty
    }
}

/// Extracts links, text, images, PDFs and files from `NSExtensionItem` attachments while staying
/// within an iOS Share Extension's memory budget.
enum ShareItemLoader {
    nonisolated private struct ProviderBox: @unchecked Sendable {
        let provider: NSItemProvider
    }

    static func load(
        from extensionItems: [NSExtensionItem],
        shareID: UUID,
        store: ShareStore = .current
    ) async -> LoadedShareDraft {
        let stagingDir = store.stagingDirectory(for: shareID)
        var textParts: [String] = []
        var urls: [String] = []
        var attachments: [StagedShareAttachment] = []
        var warnings: [String] = []
        var hasImages = false
        var hasBinaryFiles = false
        var hasTextFiles = false

        let providers: [ProviderBox] = extensionItems.flatMap { item in
            (item.attachments ?? []).map(ProviderBox.init(provider:))
        }

        for box in providers {
            let provider = box.provider

            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if attachments.filter({ $0.kind == .image }).count >= ShareMessageComposer.maxImages {
                    let message = String(localized: "Only the first \(ShareMessageComposer.maxImages) photos can be sent at once.")
                    if !warnings.contains(message) { warnings.append(message) }
                    continue
                }
                if let staged = await stageImage(from: provider, in: stagingDir) {
                    attachments.append(staged)
                    hasImages = true
                }
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                switch await stageFile(from: provider, typeIdentifier: UTType.pdf.identifier, defaultExtension: "pdf", in: stagingDir) {
                case .staged(let item, let binary):
                    attachments.append(item)
                    if binary { hasBinaryFiles = true } else { hasTextFiles = true }
                case .tooLarge(let name):
                    warnings.append(String(localized: "“\(name)” is too large to send. Files can be up to 20 MB."))
                case .failed(let name):
                    warnings.append(String(localized: "“\(name)” couldn't be read."))
                }
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                switch await stageFile(from: provider, typeIdentifier: UTType.fileURL.identifier, defaultExtension: nil, in: stagingDir) {
                case .staged(let item, let binary):
                    attachments.append(item)
                    if item.kind == .image {
                        hasImages = true
                    } else if binary {
                        hasBinaryFiles = true
                    } else {
                        hasTextFiles = true
                    }
                case .tooLarge(let name):
                    warnings.append(String(localized: "“\(name)” is too large to send. Files can be up to 20 MB."))
                case .failed(let name):
                    warnings.append(String(localized: "“\(name)” couldn't be read."))
                }
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await loadWebURL(from: provider) {
                    if !urls.contains(url.absoluteString) {
                        urls.append(url.absoluteString)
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
                switch await stageFile(from: provider, typeIdentifier: UTType.data.identifier, defaultExtension: nil, in: stagingDir) {
                case .staged(let item, let binary):
                    attachments.append(item)
                    if binary { hasBinaryFiles = true } else { hasTextFiles = true }
                case .tooLarge(let name):
                    warnings.append(String(localized: "“\(name)” is too large to send. Files can be up to 20 MB."))
                case .failed:
                    break
                }
            }
        }

        let combinedText = textParts.isEmpty ? nil : textParts.joined(separator: "\n\n")
        return LoadedShareDraft(
            shareID: shareID,
            sharedText: combinedText,
            sharedURLs: urls,
            attachments: attachments,
            requirements: ShareContentRequirements(
                hasImages: hasImages,
                hasBinaryFiles: hasBinaryFiles,
                hasTextFiles: hasTextFiles
            ),
            warnings: warnings
        )
    }

    // MARK: - Private loaders

    private enum FileStageResult: Sendable {
        case staged(StagedShareAttachment, isBinary: Bool)
        case tooLarge(String)
        case failed(String)
    }

    private static func loadWebURL(from provider: NSItemProvider) async -> URL? {
        let box = ProviderBox(provider: provider)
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
        let box = ProviderBox(provider: provider)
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
        let box = ProviderBox(provider: provider)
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
        let box = ProviderBox(provider: provider)
        let fallbackName = box.provider.suggestedName ?? "File"

        #if os(macOS)
        if typeIdentifier == UTType.fileURL.identifier {
            let file: FileStageResult? = await withCheckedContinuation { continuation in
                box.provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                    let url = (item as? URL)
                        ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url, url.isFileURL else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    continuation.resume(returning: copyStagedFile(
                        from: url, fallbackName: fallbackName, defaultExtension: defaultExtension, toDirectory: directory
                    ))
                }
            }
            if let file { return file }
        }
        #endif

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
            return .tooLarge(displayName)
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
                outcome = .tooLarge(displayName)
                return
            }
            do {
                try FileManager.default.copyItem(at: readable, to: destination)
                let finalSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? readableSize
                if finalSize > ShareMessageComposer.maxFileBytes {
                    try? FileManager.default.removeItem(at: destination)
                    outcome = .tooLarge(displayName)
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
