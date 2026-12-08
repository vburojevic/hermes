import Foundation
import HermesKit
import HermesPush

/// Bridges the iOS Share Extension (and the "Send to Bot" shortcut) with the main app
/// (`docs/composer.md` §8).
///
/// The app keeps the Share Extension's destination catalog up to date in the App Group
/// (`syncCatalog`), and delivers any share the person confirmed with Send (`deliver`, `drainPending`)
/// through the composer's normal upload and send path.
@MainActor
final class ShareInbox {
    static let shared = ShareInbox()

    private var lastSyncedDestinations: [ShareDestination] = []
    private var lastPreferredGatewayID: UUID?
    private var delivering: Set<UUID> = []
    private var pendingShortcut: (botProfile: String?, text: String?)?

    private init() {}

    /// Publishes the current gateways' Bots and recent chats into the App Group so the Share
    /// Extension can show a live destination picker without connecting to a gateway first.
    func syncCatalog(from app: AppModel) {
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
                        updatedAt: nil,
                        supportsImages: true,
                        supportsBinaryFiles: true,
                        isPrimaryBot: bot.isDefault
                    ))
                }
            }

            let recent = workspace.sessions
                .filter { !$0.archived }
                .prefix(25)
            for session in recent {
                let rawTitle = session.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawPreview = session.preview?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (rawTitle?.isEmpty == false ? rawTitle : nil)
                    ?? (rawPreview?.isEmpty == false ? rawPreview : nil)
                    ?? String(localized: "New Chat")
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

        let preferred = app.selectedBotID
        guard destinations != lastSyncedDestinations || preferred != lastPreferredGatewayID else { return }
        lastSyncedDestinations = destinations
        lastPreferredGatewayID = preferred
        ShareStore.current.saveCatalog(ShareCatalog(destinations: destinations, preferredGatewayID: preferred))
    }

    /// Opens the target Bot or chat for a staged share and sends it through the composer.
    func deliver(id: UUID, in app: AppModel, window: UUID? = nil) {
        guard !delivering.contains(id) else { return }
        guard let share = ShareStore.current.load(id: id) else { return }
        delivering.insert(id)
        Task { [weak self] in
            defer { self?.delivering.remove(id) }
            await self?.runDelivery(share, in: app, window: window)
        }
    }

    /// Delivers any shares left waiting in the App Group (for example when iOS didn't switch straight
    /// to Hermes on Send) and any pending "Send to Bot" shortcut request.
    func drainPending(in app: AppModel) {
        for share in ShareStore.current.pendingShares() {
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
        pendingShortcut = (botProfile, text)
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
                workspace.currentConversation.receiveShared(text: text, images: [], files: [], autoSend: false)
            }
        }
    }

    // MARK: - Delivery

    private func runDelivery(_ share: StagedShare, in app: AppModel, window: UUID?) async {
        guard let workspace = app.workspaces[share.destination.gatewayID] else {
            ShareStore.current.remove(id: share.id)
            return
        }
        app.select(share.destination.gatewayID, in: window)

        let loading = {
            (workspace.roster.map { !$0.hasLiveList } == true) || !workspace.hasFetchedSessions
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
        }

        let loaded = await loadAttachments(for: share)
        // Remove once read into memory so a relaunch or second openURL can never send it twice.
        ShareStore.current.remove(id: share.id)

        workspace.currentConversation.receiveShared(
            text: share.composedText,
            images: loaded.images,
            files: loaded.files,
            autoSend: true
        )
    }

    private func loadAttachments(for share: StagedShare) async -> (images: [ImageAttachment], files: [FileAttachment]) {
        let items: [(StagedShareAttachment, URL)] = share.attachments.compactMap { attachment in
            guard let url = ShareStore.current.attachmentURL(for: attachment, shareID: share.id) else { return nil }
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
