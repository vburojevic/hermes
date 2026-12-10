import HermesPush
import Intents
import SwiftUI
import UIKit

/// Entry point for the iOS Share Extension (`docs/composer.md` §8).
///
/// Extracts shared items into a staging folder in the App Group, presents `ShareSheetView` so the
/// person always reviews the content and destination before sending, and hands the confirmed share
/// to Hermes via `<scheme>://share?id=<uuid>`.
final class ShareViewController: UIViewController {
    private let shareID = UUID()
    private let catalog = ShareStore.current.catalog()
    private var draft: LoadedShareDraft?
    private var isLoading = true
    private var hostingController: UIHostingController<ShareSheetView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        let initial = initialDestinationFromIntent()
        let root = makeSheetView(initialDestination: initial)
        let host = UIHostingController(rootView: root)
        hostingController = host

        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { [weak self] in
            guard let self else { return }
            let loaded = await ShareItemLoader.load(from: items, shareID: self.shareID)
            self.draft = loaded
            self.isLoading = false
            let refreshedInitial = self.initialDestinationFromIntent(requirements: loaded.requirements)
            self.hostingController?.rootView = self.makeSheetView(initialDestination: refreshedInitial)
        }
    }

    private func makeSheetView(initialDestination: ShareDestination?) -> ShareSheetView {
        ShareSheetView(
            catalog: catalog,
            draft: draft,
            isLoading: isLoading,
            initialDestination: initialDestination,
            onCancel: { [weak self] in self?.cancel() },
            onSend: { [weak self] destination, note in self?.send(to: destination, note: note) }
        )
    }

    private func initialDestinationFromIntent(requirements: ShareContentRequirements = .init()) -> ShareDestination? {
        guard let intent = extensionContext?.intent as? INSendMessageIntent else {
            return catalog.defaultDestination(for: requirements)
        }
        let recipient = intent.recipients?.first { !$0.isMe } ?? intent.sender
        return catalog.defaultDestination(
            for: requirements,
            intentHandle: recipient?.personHandle?.value,
            intentCustomIdentifier: recipient?.customIdentifier,
            conversationIdentifier: intent.conversationIdentifier
        )
    }

    private func cancel() {
        ShareStore.current.remove(id: shareID)
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func send(to destination: ShareDestination, note: String) {
        let share = StagedShare(
            id: shareID,
            destination: destination,
            note: note,
            sharedText: draft?.sharedText,
            sharedURLs: draft?.sharedURLs ?? [],
            attachments: draft?.attachments ?? []
        )
        guard ShareStore.current.stage(share) else {
            extensionContext?.cancelRequest(withError: CocoaError(.fileWriteUnknown))
            return
        }

        let scheme = (Bundle.main.object(forInfoDictionaryKey: "HermesURLScheme") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "hermesapp"
        let link = ShareLink(id: shareID).url(scheme: scheme)
        openHostApp(link)
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Asks iOS to open the containing Hermes app via the responder chain; if iOS doesn't switch
    /// apps immediately, the staged share stays in the App Group and Hermes drains it on launch.
    private func openHostApp(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }
}
