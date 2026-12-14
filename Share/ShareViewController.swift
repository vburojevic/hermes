import HermesPush
import Intents
import SwiftUI
import UIKit

/// Entry point for the iOS Share Extension (`docs/composer.md` §8).
///
/// Stages the shared items in the App Group, shows `ShareSheetView` so the person sees what goes
/// and to whom, and hands the share to Hermes with `<scheme>://share?id=<uuid>`. The sheet never
/// sends: Hermes opens the chat with the items waiting in the composer (§8.4).
final class ShareViewController: UIViewController {
    private let shareID = UUID()
    private var model: ShareSheetModel?
    private var loading: Task<Void, Never>?
    /// Set once the share is handed to Hermes, so the sheet closing afterwards keeps its files.
    private var handedOff = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.sheetBackground)
        // iPad shows the sheet as a 600 × 720 pt form sheet (`docs/composer.md` §8.1).
        preferredContentSize = CGSize(width: 600, height: 720)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let model = ShareSheetModel(
            catalog: ShareStore.current.catalog(),
            shareID: shareID,
            lastPickedID: ShareStore.current.lastPickedDestinationID,
            hint: intentHint(),
            expectedPhotoCount: min(ShareItemLoader.photoCount(in: items), ShareMessageComposer.maxImages)
        )
        model.onCancel = { [weak self] in self?.cancel() }
        model.onOpen = { [weak self] in self?.openInHermes() }
        model.onSetUp = { [weak self] in self?.openSetUp() }
        self.model = model

        let host = UIHostingController(rootView: ShareSheetView(model: model))
        host.view.backgroundColor = .clear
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

        // Without a gateway nothing is staged: the sheet shows Set Up alone (`docs/composer.md` §8.1).
        guard !model.needsSetUp else { return }
        loading = Task { [weak self, shareID] in
            let loaded = await ShareItemLoader.load(from: items, shareID: shareID)
            guard !Task.isCancelled else { return }
            self?.model?.finishLoading(loaded)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A swipe down closes the sheet like ✕: nothing shared is kept (`docs/composer.md` §8.1).
        if !handedOff { discardStagedItems() }
    }

    private func intentHint() -> ShareIntentHint {
        guard let intent = extensionContext?.intent as? INSendMessageIntent else { return ShareIntentHint() }
        // A group intent names its conversation; its recipients are members (§8.6). A team's id
        // marks one too, for a team notice whose room came without a name.
        let namesTeam = intent.conversationIdentifier.flatMap(ShareSuggestionID.parse)?.handle.hasPrefix("room/") == true
        if intent.speakableGroupName != nil || namesTeam {
            return ShareIntentHint(conversationIdentifier: intent.conversationIdentifier)
        }
        let recipient = intent.recipients?.first { !$0.isMe } ?? intent.sender
        return ShareIntentHint(
            handle: recipient?.personHandle?.value,
            customIdentifier: recipient?.customIdentifier,
            conversationIdentifier: intent.conversationIdentifier
        )
    }

    private func discardStagedItems() {
        loading?.cancel()
        ShareStore.current.remove(id: shareID)
    }

    private func cancel() {
        discardStagedItems()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func openInHermes() {
        guard let model, model.canOpen, let destination = model.selected, let draft = model.draft else { return }
        let share = StagedShare(
            id: shareID,
            destination: destination,
            note: model.note.trimmingCharacters(in: .whitespacesAndNewlines),
            sharedText: draft.sharedText,
            sharedURLs: draft.sharedURLs,
            attachments: draft.attachments
        )
        guard ShareStore.current.stage(share) else {
            discardStagedItems()
            extensionContext?.cancelRequest(withError: CocoaError(.fileWriteUnknown))
            return
        }
        handedOff = true
        ShareStore.current.lastPickedDestinationID = destination.id
        openHostApp(ShareLink(id: shareID).url(scheme: urlScheme))
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Opens Hermes where a gateway is connected. Nothing shared is kept for later
    /// (`docs/composer.md` §8.1).
    private func openSetUp() {
        discardStagedItems()
        openHostApp(ShareSetupLink.url(scheme: urlScheme))
        extensionContext?.completeRequest(returningItems: nil)
    }

    private var urlScheme: String {
        (Bundle.main.object(forInfoDictionaryKey: "HermesURLScheme") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "hermesapp"
    }

    /// Asks iOS to open the containing Hermes app via the responder chain. If iOS doesn't switch
    /// apps, the staged share waits in the App Group and Hermes picks it up on its next launch
    /// (`docs/composer.md` §8.4).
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

/// The chat the person tapped in the share sheet's suggestions row, as `INSendMessageIntent`
/// names it (`docs/composer.md` §8.2).
struct ShareIntentHint {
    var handle: String?
    var customIdentifier: String?
    var conversationIdentifier: String?
}

/// What the share sheet shows and where the share goes (`docs/composer.md` §8). The view only
/// draws what this decides.
@Observable
final class ShareSheetModel {
    let catalog: ShareCatalog
    let shareID: UUID
    let lastPickedID: String?
    let hint: ShareIntentHint
    /// Photos on their way while the items load, at most `ShareMessageComposer.maxImages`.
    let expectedPhotoCount: Int

    private(set) var draft: LoadedShareDraft?
    private(set) var thumbnails: [UUID: UIImage] = [:]
    var selectedID: String?
    var note = ""
    var showsPicker = false
    var search = ""

    @ObservationIgnored var onCancel: () -> Void = {}
    @ObservationIgnored var onOpen: () -> Void = {}
    @ObservationIgnored var onSetUp: () -> Void = {}
    @ObservationIgnored private var faces: [String: UIImage] = [:]

    init(catalog: ShareCatalog, shareID: UUID, lastPickedID: String?, hint: ShareIntentHint, expectedPhotoCount: Int) {
        self.catalog = catalog
        self.shareID = shareID
        self.lastPickedID = lastPickedID
        self.hint = hint
        self.expectedPhotoCount = expectedPhotoCount
        selectedID = defaultDestination(for: requirements)?.id
    }

    // MARK: State

    /// No gateway yet: the sheet shows Set Up alone (`docs/composer.md` §8.1).
    var needsSetUp: Bool { catalog.isEmpty }

    var isPreparing: Bool { draft == nil }

    /// What the destination must take. While photos load they already count, so a Bot that can't
    /// read them is never chosen.
    var requirements: ShareContentRequirements {
        draft?.requirements ?? ShareContentRequirements(hasImages: expectedPhotoCount > 0)
    }

    /// Whether anything shared will go. When only refused items are left, To and Note hide.
    var hasContent: Bool { draft?.hasContent ?? true }

    /// Nothing in Hermes can take what is shared (`docs/composer.md` §8.2).
    var nothingCanTakeIt: Bool {
        guard let draft, draft.hasContent else { return false }
        return !catalog.hasEligibleDestination(for: draft.requirements)
    }

    var suggested: ShareDestination? {
        catalog.suggestion(
            for: requirements,
            intentHandle: hint.handle,
            intentCustomIdentifier: hint.customIdentifier,
            conversationIdentifier: hint.conversationIdentifier
        )
    }

    var selected: ShareDestination? {
        guard let selectedID else { return nil }
        return catalog.destinations.first { $0.id == selectedID && $0.accepts(requirements) }
    }

    /// The To strip. A chat picked in Send to joins it, like the last chat picked here.
    var strip: [ShareDestination] {
        let pickedChat = selected.flatMap { $0.isBot ? nil : $0.id }
        return catalog.strip(for: requirements, lastPickedID: pickedChat ?? lastPickedID, suggestedID: suggested?.id)
    }

    var canOpen: Bool { !isPreparing && hasContent && !nothingCanTakeIt && selected != nil }

    // MARK: Actions

    func finishLoading(_ loaded: LoadedShareDraft) {
        draft = loaded
        if selected == nil {
            selectedID = defaultDestination(for: loaded.requirements)?.id
        }
        for photo in loaded.photos.prefix(4) {
            thumbnails[photo.id] = ShareItemLoader.thumbnail(of: photo, shareID: shareID)
        }
    }

    func choose(_ destination: ShareDestination) {
        guard catalog.unavailableReason(destination, for: requirements) == nil else { return }
        selectedID = destination.id
    }

    /// Picks the first match in Send to, for Return in its search field.
    func chooseFirstMatch() {
        let sections = catalog.pickerSections(matching: search)
        guard let first = (sections.bots + sections.rooms + sections.chats).first(where: {
            catalog.unavailableReason($0, for: requirements) == nil
        }) else { return }
        selectedID = first.id
        showsPicker = false
    }

    /// A Bot's face, or a team's picture (two member faces, as in the inbox); nil leaves the glyph.
    func face(for destination: ShareDestination) -> UIImage? {
        if let cached = faces[destination.id] { return cached }
        let url: URL?
        if case .room(let roomID) = destination.kind {
            url = PushShared.current.roomFaceURL(gateway: destination.gatewayID, room: roomID)
        } else if let handle = destination.botHandle {
            url = PushShared.current.faceURL(gateway: destination.gatewayID, bot: handle)
        } else {
            return nil
        }
        guard let url, let image = UIImage(contentsOfFile: url.path) else { return nil }
        faces[destination.id] = image
        return image
    }

    private func defaultDestination(for requirements: ShareContentRequirements) -> ShareDestination? {
        catalog.defaultDestination(
            for: requirements,
            lastPickedID: lastPickedID,
            intentHandle: hint.handle,
            intentCustomIdentifier: hint.customIdentifier,
            conversationIdentifier: hint.conversationIdentifier
        )
    }
}
