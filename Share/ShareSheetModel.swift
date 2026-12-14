import HermesPush
import SwiftUI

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
    private(set) var thumbnails: [UUID: ShareImage] = [:]
    var selectedID: String?
    var note = ""
    var showsPicker = false
    var search = ""

    @ObservationIgnored var onCancel: () -> Void = {}
    @ObservationIgnored var onOpen: () -> Void = {}
    @ObservationIgnored var onSetUp: () -> Void = {}
    @ObservationIgnored private var faces: [String: ShareImage] = [:]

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
    func face(for destination: ShareDestination) -> ShareImage? {
        if let cached = faces[destination.id] { return cached }
        let url: URL?
        if case .room(let roomID) = destination.kind {
            url = PushShared.current.roomFaceURL(gateway: destination.gatewayID, room: roomID)
        } else if let handle = destination.botHandle {
            url = PushShared.current.faceURL(gateway: destination.gatewayID, bot: handle)
        } else {
            return nil
        }
        guard let url, let image = ShareImage(contentsOfFile: url.path) else { return nil }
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
