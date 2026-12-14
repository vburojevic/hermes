import Foundation
import HermesKit
import HermesPush

/// Bridges the Share extensions on iPhone, iPad and Mac (and the "Send to Bot" shortcut) with the
/// main app (`docs/composer.md` §8).
///
/// The app keeps the Share Extension's destination catalog up to date in the App Group
/// (`syncCatalog`), and stages any share the person opened in Hermes (`deliver`, `drainPending`)
/// in the chosen chat's composer. Nothing is sent: shared content is untrusted, so the person
/// reads it there and taps Send (§8.4).
@MainActor
final class ShareInbox {
    static let shared = ShareInbox()

    private var lastSyncedDestinations: [ShareDestination] = []
    private var lastPreferredGatewayID: UUID?
    /// Shares queued or being staged, so a share the link and `drainPending` both name is staged
    /// once.
    private var delivering: Set<UUID> = []
    /// The last delivery in line. Deliveries run one after another, so two shares never race to
    /// select a chat and the second lands in the chat it names.
    private var lastDelivery: Task<Void, Never>?
    private var pendingShortcut: (botProfile: String?, text: String?)?
    /// The app once it has synced or drained, so a shortcut that runs while Hermes is already
    /// active opens right away instead of waiting for the next activation.
    private weak var app: AppModel?

    /// Where the catalog and staged shares live: the App Group the Share extension shares.
    private let store: ShareStore

    private init() {
        #if DEBUG
        // Proof runs point the app at a throwaway folder instead of a real group container.
        if let path = UserDefaults.standard.string(forKey: "HERMES_SHARE_DIRECTORY"), !path.isEmpty {
            store = ShareStore(directory: URL(filePath: path, directoryHint: .isDirectory))
            return
        }
        #endif
        store = .current
    }

    /// Publishes the current gateways' Bots and recent chats into the App Group so the Share
    /// Extension can show a live destination picker without connecting to a gateway first.
    func syncCatalog(from app: AppModel) {
        self.app = app
        let installationsByAppID: [UUID: String] = Dictionary(
            PushShared.current.gateways.map { ($0.value.appID, $0.key) },
            uniquingKeysWith: { first, _ in first }
        )

        var destinations: [ShareDestination] = []
        let sortedWorkspaces = app.workspaces.values.sorted {
            $0.bot.name.localizedStandardCompare($1.bot.name) == .orderedAscending
        }

        for workspace in sortedWorkspaces {
            let installationID = installationsByAppID[workspace.id]
            let gatewayName = workspace.bot.name
            let hasGateway = workspace.roster?.isConnected == true || workspace.bot.backend != nil
            let supportsImages = hasGateway || (workspace.capabilities?.features.sessionChatStreaming ?? false)
            let supportsBinaryFiles = hasGateway

            if let roster = workspace.roster {
                for bot in roster.visibleBots {
                    destinations.append(ShareDestination(
                        gatewayID: workspace.id,
                        gatewayName: gatewayName,
                        installationID: installationID,
                        kind: .bot(profile: bot.name, sessionID: bot.canonicalSession?.resolvedID ?? bot.canonicalSession?.id),
                        title: bot.title,
                        botHandle: bot.name,
                        updatedAt: bot.chatActivity,
                        supportsImages: supportsImages,
                        supportsBinaryFiles: supportsBinaryFiles,
                        isPrimaryBot: bot.isDefault
                    ))
                }
            }

            let live = workspace.sessions.filter { !$0.archived }
            let recent = live.prefix(25)
            // A gateway without Bot Mode is one Bot: a share starts a new chat on it (§8.2).
            if workspace.bot.backend == nil {
                destinations.append(ShareDestination(
                    gatewayID: workspace.id,
                    gatewayName: gatewayName,
                    installationID: installationID,
                    kind: .gateway,
                    title: gatewayName,
                    botHandle: ShareSuggestionID.gatewayHandle(profileName: workspace.bot.profileName),
                    updatedAt: live.compactMap { $0.lastActive ?? $0.startedAt }.max(),
                    supportsImages: supportsImages,
                    supportsBinaryFiles: supportsBinaryFiles,
                    isPrimaryBot: false
                ))
            } else {
                // A Bot Mode gateway offers a new chat and its teams besides its Bots (§8.2).
                destinations.append(ShareDestination(
                    gatewayID: workspace.id,
                    gatewayName: gatewayName,
                    installationID: installationID,
                    kind: .newChat,
                    title: String(localized: "New chat"),
                    botHandle: nil,
                    updatedAt: nil,
                    supportsImages: supportsImages,
                    supportsBinaryFiles: supportsBinaryFiles,
                    isPrimaryBot: false
                ))
                if let rooms = workspace.roster?.groupRooms, rooms.isAvailable {
                    for room in rooms.rooms {
                        destinations.append(ShareDestination(
                            gatewayID: workspace.id,
                            gatewayName: gatewayName,
                            installationID: installationID,
                            kind: .room(roomID: room.id),
                            title: room.name,
                            botHandle: nil,
                            updatedAt: rooms.lines[room.id]?.at ?? room.updatedAt,
                            supportsImages: false,
                            supportsBinaryFiles: false,
                            isPrimaryBot: false
                        ))
                    }
                }
            }
            for session in recent {
                let rawTitle = session.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawPreview = session.preview?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (rawTitle?.isEmpty == false ? rawTitle : nil)
                    ?? (rawPreview?.isEmpty == false ? rawPreview : nil)
                    ?? String(localized: "New chat")
                destinations.append(ShareDestination(
                    gatewayID: workspace.id,
                    gatewayName: gatewayName,
                    installationID: installationID,
                    kind: .chat(sessionKey: session.stableID),
                    title: title,
                    botHandle: nil,
                    updatedAt: session.lastActive ?? session.startedAt,
                    supportsImages: supportsImages,
                    supportsBinaryFiles: supportsBinaryFiles,
                    isPrimaryBot: false
                ))
            }
        }

        reconcileSuggestions(in: app)

        let preferred = app.selectedBotID
        guard destinations != lastSyncedDestinations || preferred != lastPreferredGatewayID else { return }
        lastSyncedDestinations = destinations
        lastPreferredGatewayID = preferred
        store.saveCatalog(ShareCatalog(destinations: destinations, preferredGatewayID: preferred))
    }

    /// Deletes share suggestions for Bots and teams that are gone (§8.7): every gateway no longer in
    /// the app, and on each gateway the Bots it no longer offers and, once its room list is known
    /// whole, the teams it no longer has. A Bot Mode roster only counts once its
    /// live list arrived with any Bot at all, so a reconnect or a failed read deletes nothing; a
    /// roster whose Bots are all hidden offers none.
    private func reconcileSuggestions(in app: AppModel) {
        // The gateways load with the app; when they couldn't be read, none counts as gone.
        if app.storageError == nil {
            ShareSuggestions.forgetGateways(notIn: Set(app.workspaces.keys))
        }
        for workspace in app.workspaces.values {
            if workspace.bot.backend == nil {
                ShareSuggestions.forgetMissing(
                    gateway: workspace.id,
                    present: [ShareSuggestionID.gatewayHandle(profileName: workspace.bot.profileName)]
                )
            } else if let roster = workspace.roster, roster.hasLiveList, !roster.profiles.isEmpty {
                let bots = Set(roster.visibleBots.map(\.name))
                let rooms = roster.groupRooms
                // A team counts as gone only while the room list is known whole; otherwise every
                // team donated on the gateway stays.
                let whole = rooms.hasListed && rooms.isAvailable && rooms.listIsComplete
                ShareSuggestions.forgetMissing(
                    gateway: workspace.id,
                    present: whole ? bots.union(rooms.rooms.map { ShareSuggestionID.roomKey($0.id) }) : bots,
                    keepingRooms: !whole
                )
            }
        }
    }

    /// Opens the Bot or chat a staged share names and stages it in that chat's composer, unsent.
    func deliver(id: UUID, in app: AppModel, window: UUID? = nil) {
        guard !delivering.contains(id) else { return }
        guard let share = store.load(id: id) else { return }
        delivering.insert(id)
        let previous = lastDelivery
        lastDelivery = Task { [weak self] in
            await previous?.value
            await self?.runDelivery(share, in: app, window: window)
            self?.delivering.remove(id)
        }
    }

    /// Stages any shares left waiting in the App Group (for example when iOS didn't switch straight
    /// to Hermes on Open in Hermes) and any pending "Send to Bot" shortcut request.
    func drainPending(in app: AppModel) {
        self.app = app
        for share in store.pendingShares() {
            deliver(id: share.id, in: app)
        }
        if let shortcut = pendingShortcut {
            pendingShortcut = nil
            openComposer(botProfile: shortcut.botProfile, text: shortcut.text, in: app)
        }
    }

    /// Called by `SendToBotIntent`: opens the Bot's chat with `text` staged in the composer (never
    /// auto-sent, so the person reviews before sending).
    func requestShortcut(botProfile: String?, text: String?) {
        if let app {
            openComposer(botProfile: botProfile, text: text, in: app)
        } else {
            pendingShortcut = (botProfile, text)
        }
    }

    func openComposer(botProfile: String?, text: String?, in app: AppModel) {
        guard let workspace = targetWorkspace(forBot: botProfile, in: app) else { return }
        app.select(workspace.id)
        Task {
            let loading = { workspace.roster.map { !$0.hasLiveList } == true }
            for _ in 0..<20 where loading() {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let profile = botProfile, workspace.roster?.visibleBots.contains(where: { $0.name == profile }) == true {
                workspace.sidebarMode = .bots
                workspace.selection = .bot(profile)
            } else if let primary = workspace.roster?.visibleBots.first(where: \.isDefault) ?? workspace.roster?.visibleBots.first {
                workspace.sidebarMode = .bots
                workspace.selection = .bot(primary.name)
            } else {
                workspace.showChatList()
            }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                workspace.currentConversation.receiveShared(text: text, images: [], files: [])
            }
        }
    }

    // MARK: - Delivery

    private func runDelivery(_ share: StagedShare, in app: AppModel, window: UUID?) async {
        // An earlier delivery in line may have staged this share already.
        guard store.load(id: share.id) != nil else { return }
        guard let workspace = app.workspaces[share.destination.gatewayID] else {
            store.remove(id: share.id)
            return
        }
        app.select(share.destination.gatewayID, in: window)

        let loading = {
            if (workspace.roster.map { !$0.hasLiveList } == true) || !workspace.hasFetchedSessions { return true }
            // A team opens once the gateway's rooms are listed.
            if case .room = share.destination.kind, workspace.roster?.groupRooms.hasListed != true { return true }
            return false
        }
        for _ in 0..<20 where loading() {
            try? await Task.sleep(for: .milliseconds(250))
        }

        switch share.destination.kind {
        case .bot(let profile, _):
            workspace.sidebarMode = .bots
            workspace.selection = .bot(profile)
        case .chat(let sessionKey):
            workspace.sidebarMode = .chats
            workspace.selection = .session(sessionKey)
        case .gateway, .newChat:
            workspace.sidebarMode = .chats
            workspace.startNewChat()
        case .room(let roomID):
            if share.attachments.isEmpty, let chat = workspace.roster?.groupRooms.chat(for: roomID) {
                // Switched only once the team takes it: a detour through Bots would reopen, and mark
                // read, whatever was last selected there.
                workspace.sidebarMode = .bots
                workspace.selection = .group(roomID)
                ShareStore.current.remove(id: share.id)
                chat.receiveShared(text: share.composedText)
                return
            }
            // The team was disbanded, or the share carries what a team can't take: a new chat on
            // the gateway gets it instead, so nothing is lost.
            workspace.sidebarMode = .chats
            workspace.startNewChat()
        }

        let loaded = await loadAttachments(for: share)
        // Removed once read into memory, so a relaunch or a second link never stages it twice.
        store.remove(id: share.id)

        workspace.currentConversation.receiveShared(text: share.composedText, images: loaded.images, files: loaded.files)
    }

    private func loadAttachments(for share: StagedShare) async -> (images: [ImageAttachment], files: [FileAttachment]) {
        let items: [(StagedShareAttachment, URL)] = share.attachments.compactMap { attachment in
            guard let url = store.attachmentURL(for: attachment, shareID: share.id) else { return nil }
            return (attachment, url)
        }
        let rawData: [(StagedShareAttachment, Data)] = await Task.detached(priority: .userInitiated) {
            items.compactMap { attachment, url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (attachment, data)
            }
        }.value

        var images: [ImageAttachment] = []
        var files: [FileAttachment] = []
        for (attachment, data) in rawData {
            switch attachment.kind {
            case .image:
                if let image = ImageAttachment(jpegData: data, id: attachment.id) {
                    images.append(image)
                }
            case .file:
                files.append(FileAttachment(name: attachment.filename, data: data))
            }
        }
        return (images, files)
    }

    private func targetWorkspace(forBot profile: String?, in app: AppModel) -> BotWorkspace? {
        if let profile {
            if let current = app.currentWorkspace, current.roster?.visibleBots.contains(where: { $0.name == profile }) == true {
                return current
            }
            if let match = app.workspaces.values.first(where: { $0.roster?.visibleBots.contains(where: { $0.name == profile }) == true }) {
                return match
            }
        }
        return app.currentWorkspace ?? app.workspaces.values.first
    }
}
