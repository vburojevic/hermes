import AppKit
import HermesPush
import SwiftUI

final class MacShareViewController: NSViewController {
    private let shareID = UUID()
    private let catalog = ShareStore.current.catalog()
    private var draft: LoadedShareDraft?
    private var isCancelled = false
    private var sendFailed = false
    private var host: NSHostingController<ShareSheetView>?

    override func loadView() {
        let size = NSSize(width: 420, height: 400)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        let host = NSHostingController(rootView: makeSheetView())
        addChild(host)
        container.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: container.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        self.host = host
        view = container
        preferredContentSize = size
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let id = shareID
        Task { [weak self] in
            let loaded = await ShareItemLoader.load(from: items, shareID: id)
            guard let self, !self.isCancelled else {
                ShareStore.current.remove(id: id)
                return
            }
            self.draft = loaded
            self.host?.rootView = self.makeSheetView()
        }
    }

    private func makeSheetView() -> ShareSheetView {
        ShareSheetView(
            catalog: catalog,
            draft: draft,
            isLoading: draft == nil,
            initialDestination: draft.flatMap { catalog.defaultDestination(for: $0.requirements) },
            onCancel: { [weak self] in self?.cancel() },
            onSend: { [weak self] destination, note in self?.send(to: destination, note: note) },
            sendFailed: sendFailed
        )
    }

    private func cancel() {
        isCancelled = true
        ShareStore.current.remove(id: shareID)
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func send(to destination: ShareDestination, note: String) {
        guard let draft, !isCancelled else { return }
        let share = StagedShare(
            id: shareID,
            destination: destination,
            note: note,
            sharedText: draft.sharedText,
            sharedURLs: draft.sharedURLs,
            attachments: draft.attachments
        )
        guard ShareStore.current.stage(share) else {
            sendFailed = true
            host?.rootView = makeSheetView()
            return
        }

        let scheme = Bundle.main.object(forInfoDictionaryKey: "HermesURLScheme") as? String ?? "hermesapp"
        let link = ShareLink(id: shareID).url(scheme: scheme)
        NSWorkspace.shared.open(link)
        extensionContext?.completeRequest(returningItems: nil)
    }
}
