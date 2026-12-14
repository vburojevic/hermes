import Foundation
import HermesPush

/// One share, from the sheet opening to it closing, the same on iPhone, iPad and Mac
/// (`docs/composer.md` §8).
///
/// Builds the sheet's model, stages the shared items in the App Group and hands the share to
/// Hermes with `<scheme>://share?id=<uuid>`. The sheet never sends: Hermes opens the chat with the
/// items waiting in the composer (§8.4). The view controllers only host the sheet and say how
/// their platform opens Hermes.
final class ShareSession {
    let model: ShareSheetModel
    private let shareID = UUID()
    private let items: [NSExtensionItem]
    private weak var context: NSExtensionContext?
    private let store: ShareStore
    private let openURL: (URL) -> Void
    private var loading: Task<Void, Never>?
    /// Set once the share is handed to Hermes, so the sheet closing afterwards keeps its files.
    private var handedOff = false

    convenience init(context: NSExtensionContext?, hint: ShareIntentHint, openURL: @escaping (URL) -> Void) {
        self.init(items: (context?.inputItems as? [NSExtensionItem]) ?? [], context: context, store: .current,
                  hint: hint, openURL: openURL)
    }

    /// `store` is the App Group's everywhere but a Debug proof, which runs a share against a
    /// scratch folder (`docs/development.md`).
    init(items: [NSExtensionItem], context: NSExtensionContext?, store: ShareStore, hint: ShareIntentHint,
         openURL: @escaping (URL) -> Void) {
        self.items = items
        self.context = context
        self.store = store
        self.openURL = openURL
        model = ShareSheetModel(
            catalog: store.catalog(),
            shareID: shareID,
            lastPickedID: store.lastPickedDestinationID,
            hint: hint,
            expectedPhotoCount: min(ShareItemLoader.photoCount(in: items), ShareMessageComposer.maxImages)
        )
        model.onCancel = { [weak self] in self?.cancel() }
        model.onOpen = { [weak self] in self?.openInHermes() }
        model.onSetUp = { [weak self] in self?.openSetUp() }
    }

    /// Starts loading the shared items into the sheet. Without a gateway nothing is staged: the
    /// sheet shows Set Up alone (`docs/composer.md` §8.1).
    func start() {
        guard !model.needsSetUp, loading == nil else { return }
        loading = Task { [weak self, items, shareID, store] in
            let loaded = await ShareItemLoader.load(from: items, shareID: shareID, store: store)
            guard !Task.isCancelled else { return }
            self?.model.finishLoading(loaded)
        }
    }

    /// The sheet closed. Closing it any way other than Open in Hermes (✕, a swipe down, Escape)
    /// keeps nothing shared (`docs/composer.md` §8.1).
    func sheetClosed() {
        if !handedOff { discardStagedItems() }
    }

    private func discardStagedItems() {
        loading?.cancel()
        store.remove(id: shareID)
    }

    private func cancel() {
        discardStagedItems()
        context?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func openInHermes() {
        guard model.canOpen, let destination = model.selected, let draft = model.draft else { return }
        let share = StagedShare(
            id: shareID,
            destination: destination,
            note: model.note.trimmingCharacters(in: .whitespacesAndNewlines),
            sharedText: draft.sharedText,
            sharedURLs: draft.sharedURLs,
            attachments: draft.attachments
        )
        guard store.stage(share) else {
            discardStagedItems()
            context?.cancelRequest(withError: CocoaError(.fileWriteUnknown))
            return
        }
        handedOff = true
        store.lastPickedDestinationID = destination.id
        openURL(ShareLink(id: shareID).url(scheme: urlScheme))
        context?.completeRequest(returningItems: nil)
    }

    /// Opens Hermes where a gateway is connected. Nothing shared is kept for later
    /// (`docs/composer.md` §8.1).
    private func openSetUp() {
        discardStagedItems()
        openURL(ShareSetupLink.url(scheme: urlScheme))
        context?.completeRequest(returningItems: nil)
    }

    private var urlScheme: String {
        (Bundle.main.object(forInfoDictionaryKey: "HermesURLScheme") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "hermesapp"
    }
}
