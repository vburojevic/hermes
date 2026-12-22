import HermesKit
import OSLog
import QuickLook
import SwiftUI
#if os(macOS)
import Quartz
#endif

/// A PDF, Word, Excel, PowerPoint, rich text or iWork file in the File tab: the path with Save and
/// Share, the document drawn by Quick Look, and a footer that says what it is
/// (docs/inspector.md §2.9). Quick Look reads only files on disk, so the document gets one
/// copy in the app's caches, deleted when the tab closes. An OpenDocument file, which Quick
/// Look doesn't draw, is offered to save or share.
struct FileDocumentView: View {
    let inspector: InspectorModel
    let path: String
    let type: DocumentFileType

    @State private var model: FileDocumentModel
    @Environment(\.inspectorPaneFill) private var paneFill

    init(inspector: InspectorModel, path: String, type: DocumentFileType) {
        self.inspector = inspector
        self.path = path
        self.type = type
        _model = State(initialValue: FileDocumentModel(path: path, type: type, backend: inspector.backend, profile: inspector.profile))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(paneFill)
            Divider().overlay(Theme.hairline)
            Text(model.footer)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.tertiaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
        }
        .task { model.load() }
        .onDisappear { model.tearDown() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(relativePath)
                .font(Theme.Typography.code)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if let file = model.shared {
                FileSaveShare(file: file, readProblem: { Problem.fileOpen($0, in: inspector.problemContext) })
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 44)
    }

    @ViewBuilder
    private var content: some View {
        switch model.content {
        case .loading:
            MediaLoadingView()
        case .preview(let url):
            DocumentPreview(url: url)
                .accessibilityLabel(model.name)
        case .saveOnly:
            StateMessage(symbol: "doc.richtext", title: String(localized: "This document can't be shown here"),
                         message: String(localized: "Save a copy or share it to open it in an app that reads \(type.name) files."))
        case .failed(let error):
            ScrollView {
                HeldProblemCard(problem: Problem.fileOpen(error, in: inspector.problemContext), context: inspector.problemContext,
                                size: .screen) { action in
                    if action == .tryAgain { model.start() }
                }
                .frame(maxWidth: 520)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("inspector.fileProblem")
        }
    }

    private var relativePath: String {
        if let root = inspector.workingFolder, path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        return path
    }
}

/// Reads one document for the File tab and keeps its one cached copy for Quick Look
/// (docs/inspector.md §2.9). The bytes are read through the backend in memory, no bigger than
/// the app opens (`MediaViewing.maxBytes`), and the copy goes when the tab closes.
@Observable
final class FileDocumentModel {
    enum Content {
        case loading
        case preview(URL)
        case saveOnly
        case failed(any Error)
    }

    let path: String
    let type: DocumentFileType
    private(set) var content = Content.loading
    private(set) var bytes: Int64?
    /// The document's own bytes, kept for Save and Share; let go with the tab.
    @ObservationIgnored private var data: Data?
    /// The folder holding the cached copy, removed with it.
    @ObservationIgnored private var folder: URL?

    @ObservationIgnored private let backend: BackendClient?
    @ObservationIgnored private let profile: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "inspector")

    init(path: String, type: DocumentFileType, backend: BackendClient?, profile: String?) {
        self.path = path
        self.type = type
        self.backend = backend
        self.profile = profile
    }

    var name: String { ProjectPath.lastComponent(path) }

    /// "Word document · 84 KB"; the size once the file has answered.
    var footer: String {
        [type.name, bytes.map { $0.formatted(.byteCount(style: .file)) }].compactMap(\.self).joined(separator: " · ")
    }

    /// The file for Save and Share: the bytes already read for a preview, or read when asked for
    /// a document that only saves.
    var shared: SharedFile? {
        switch content {
        case .preview:
            return data.map { SharedFile(name: name, data: $0) }
        case .saveOnly:
            guard let backend else { return nil }
            let path = path, profile = profile
            return SharedFile(name: name) { try await backend.downloadPicture(path, profile: profile).0 }
        case .loading, .failed:
            return nil
        }
    }

    /// Opens the document when the tab shows it, and again after it was closed and shown once more.
    func load() {
        guard task == nil, case .loading = content else { return }
        start()
    }

    /// Try Again.
    func start() {
        guard type.previews else {
            content = .saveOnly
            return
        }
        // The File tab opens only with Bot Mode's backend, as the text editor does.
        guard let backend else { return }
        task?.cancel()
        removeCopy()
        content = .loading
        let path = path, profile = profile, name = name
        task = Task { [weak self] in
            do {
                let (data, _) = try await backend.downloadPicture(path, profile: profile)
                try Task.checkCancellation()
                let url = try await Self.cache(data, name: name)
                guard let self, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    return
                }
                self.folder = url.deletingLastPathComponent()
                self.data = data
                self.bytes = Int64(data.count)
                self.content = .preview(url)
            } catch is CancellationError {
            } catch {
                if let error = error as? URLError {
                    Self.log.error("file document failed: \(error.code.rawValue, privacy: .public)")
                } else {
                    Self.log.error("file document failed: \(String(describing: Swift.type(of: error)), privacy: .public)")
                }
                self?.content = .failed(error)
            }
            self?.task = nil
        }
    }

    /// The tab closed: the copy, the bytes and every read in flight go with it.
    func tearDown() {
        task?.cancel()
        task = nil
        removeCopy()
        data = nil
        content = .loading
    }

    private func removeCopy() {
        guard let folder else { return }
        self.folder = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// Where every tab's copy lives: one folder of its own each, so closing one tab never takes
    /// another's document.
    private static let root = URL.cachesDirectory.appending(path: "QuickLook", directoryHint: .isDirectory)

    /// Copies a quit or a crash left behind go before the first new one is written.
    @MainActor private static var swept = false

    /// Writes the one copy Quick Look reads, off the main actor, readable only while the device
    /// is unlocked.
    private static func cache(_ data: Data, name: String) async throws -> URL {
        if !swept {
            swept = true
            try? FileManager.default.removeItem(at: root)
        }
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        return try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            return url
        }.value
    }
}

#if os(iOS)
/// Quick Look's own document view, without its bars: the File tab's header carries Save and
/// Share.
private struct DocumentPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Source { Source(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Source: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
#else
/// Quick Look's own document view on the Mac.
private struct DocumentPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
#endif
