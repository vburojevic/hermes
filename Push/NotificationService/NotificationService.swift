import HermesPush
import Intents
import os
import UserNotifications

/// Opens each notice the gateway sealed for this device and fills the notification
/// (`docs/notifications.md` §1.5): text in the device's language with the app's gateway name, the
/// per-gateway category (so a locked phone says only "Needs your OK on Home Server"), the badge
/// (open requests and unread chats across gateways), and a Bot's face for its messages (a
/// communication notification). It also clears notices the gateway says were answered elsewhere,
/// and news for chats read since.
///
/// If anything fails, the notification keeps the relay's kind-only text ("Hermes needs your OK ·
/// Open Hermes to see it."), never content.
nonisolated final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "push")
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var fallback: UNNotificationContent?

    /// UserNotifications types aren't Sendable; the extension hands each one to exactly one task.
    private struct Box<Value>: @unchecked Sendable {
        let value: Value
    }

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        Self.log.info("notice \(request.identifier, privacy: .public) arrived")
        lock.withLock {
            handler = contentHandler
            fallback = request.content
        }
        let content = Box(value: request.content)
        let identifier = request.identifier
        Task {
            let filled = await Self.fill(content.value, identifier: identifier)
            self.deliver(Box(value: filled))
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if deliver(nil) {
            Self.log.error("a notice wasn't opened before iOS ended the extension")
            PushShared.current.noteUnreadable(.timedOut, version: 0)
        }
    }

    /// Hands over the filled content once: whichever of the fill and the deadline comes first.
    /// True when this call handed it over.
    @discardableResult
    private func deliver(_ content: Box<UNNotificationContent>?) -> Bool {
        let (handler, fallback) = lock.withLock { () -> (((UNNotificationContent) -> Void)?, UNNotificationContent?) in
            defer { self.handler = nil }
            return (self.handler, self.fallback)
        }
        guard let handler, let fallback else { return false }
        handler(content?.value ?? fallback)
        return true
    }

    static func fill(_ original: UNNotificationContent, identifier: String) async -> UNNotificationContent {
        let shared = PushShared.current
        guard let content = original.mutableCopy() as? UNMutableNotificationContent else { return original }
        let payload = original.userInfo[PushUserInfo.envelope]
        guard let envelope = PushEnvelope(payload: payload) else {
            // A notice with no sealed part at all is the relay's own; one whose sealed part isn't an
            // envelope is counted, so Notifications settings can say so (`docs/errors.md` §13.2).
            if payload != nil {
                log.error("a notice whose sealed part isn't an envelope")
                shared.noteUnreadable(.malformed, version: 0)
            }
            return original
        }
        // Opened only with the key of the gateway it's from, which it can't then claim to be another
        // (`PushShared.open`). Anything else keeps the relay's kind-only alert.
        guard let opened = shared.open(envelope) else {
            let reason: PushShared.UnreadableNotices.Reason = envelope.v > 1 ? .newerVersion : .noKey
            log.error("a notice this device couldn't open: \(reason.rawValue, privacy: .public), envelope v\(envelope.v, privacy: .public)")
            shared.noteUnreadable(reason, version: envelope.v)
            return original
        }
        var notice = opened.notice
        let gateway: PushShared.Gateway? = opened.gateway
        // A Bot Chat's notice names the Bot: the app keeps the Bots' chats and names for us.
        if let gateway {
            notice.nameBot(chats: shared.botChats(gateway: gateway.appID), names: shared.botNames(gateway: gateway.appID))
        }
        if let gateway, notice.kind == .reply, notice.roomID == nil, let profile = notice.profile,
           let chat = notice.sessionID ?? notice.chatID,
           shared.botChats(gateway: gateway.appID)[chat] == profile,
           let target = BotWidget.Target(gatewayID: gateway.appID, profile: profile),
           BotWidgetDirectoryStore(defaults: shared.defaults).read().bot(target) != nil {
            let store = BotWidgetReplyStore(defaults: shared.defaults)
            let showDetails = shared.preferences.showDetails
            let before = store.read(target: target, showDetails: showDetails)
            store.write(notice.body, at: notice.sentAt ?? .now, target: target, writer: .notification, showDetails: showDetails)
            if before != store.read(target: target, showDetails: showDetails) {
                await BotWidgetReload.matching(target)
            }
        }
        let presentation = NoticePresentation(
            notice, gatewayName: gateway?.name, slot: gateway?.slot,
            showDetails: shared.preferences.showDetails
        )
        presentation.apply(to: content)
        content.userInfo.merge(PushUserInfo.values(for: notice)) { _, new in new }
        if let id = notice.gateway?.id, let open = notice.open {
            shared.recordOpen(open, gateway: id, at: notice.sentAt ?? .now)
        }
        if let gateway {
            // Chats read since, here or on another device, leave no notifications and no count
            // behind; this notice's chat counts until it's read (`docs/notifications.md` §2 Reading).
            if let read = notice.read, !read.isEmpty {
                shared.noteRead(read, gateway: gateway.appID)
                await clearRead(read, gateway: gateway.appID, shared: shared)
            }
            shared.noteUnread(notice, gateway: gateway.appID)
            content.badge = NSNumber(value: shared.badge)
        }
        // A muted chat arrives quietly; what pauses Hermes or names the person still alerts
        // (`docs/inbox.md` §1 Muting).
        if let gateway, notice.quietWhenMuted, shared.isMuted(gateway: gateway.appID, keys: notice.muteKeys) {
            content.interruptionLevel = .passive
            content.sound = nil
        }
        await clearAnswered(notice.resolved, keeping: identifier)

        guard notice.kind == .message || (notice.kind == .reply && notice.bot != nil), !presentation.hidesDetails else {
            return content
        }
        do {
            return try await communicate(notice, content: content, gateway: gateway, shared: shared)
        } catch {
            // The notice still shows, as a plain one without the Bot's face.
            let failure = error as NSError
            log.error("a Bot's notice couldn't become a message: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            return content
        }
    }

    /// Removes delivered news (replies, messages) for chats read since it was sent.
    static func clearRead(_ marks: ReadMarks, gateway appID: UUID, shared: PushShared) async {
        let center = UNUserNotificationCenter.current()
        let gone = await center.deliveredNotifications().compactMap { notification -> String? in
            guard let opened = PushUserInfo.opened(notification.request.content.userInfo, isRemote: true, shared: shared),
                  opened.gateway == appID,
                  ReadNotices.isRead(opened.notice, deliveredAt: notification.date, readAt: marks.readAt)
            else { return nil }
            return notification.request.identifier
        }
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
    }

    /// Removes delivered notices for requests answered elsewhere, and approvals past their deadline.
    static func clearAnswered(_ resolved: [String], keeping identifier: String) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let now = Date.now
        let gone = delivered.compactMap { notification -> String? in
            let info = notification.request.content.userInfo
            guard notification.request.identifier != identifier else { return nil }
            if let request = info[PushUserInfo.request] as? String, resolved.contains(request) {
                return notification.request.identifier
            }
            if let notice = PushUserInfo.notice(in: info), notice.kind.needsYou, notice.isExpired(now: now.addingTimeInterval(-60)) {
                return notification.request.identifier
            }
            return nil
        }
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
    }

    /// A Bot's message as a communication notification: its face and name, in its group.
    static func communicate(_ notice: PushNotice, content: UNMutableNotificationContent, gateway: PushShared.Gateway?, shared: PushShared) async throws -> UNNotificationContent {
        let name = notice.bot ?? notice.title
        let handle = notice.memberID ?? notice.profile ?? name
        var image: INImage?
        if let gateway, let url = shared.faceURL(gateway: gateway.appID, bot: handle), let data = try? Data(contentsOf: url) {
            // No face file yet (the app draws them) leaves the system's initials: nothing to report.
            image = INImage(imageData: data)
        }
        // A Bot's reply in its own chat carries the Bot's suggestion id (`docs/composer.md` §8.7), so
        // the share sheet shows one suggestion per Bot, however it was donated, and removing the Bot
        // removes it. A room's message carries its team's id the same way, so each team is one
        // suggestion; its sender keeps the id it had.
        var suggestion: (id: String, key: String)?
        var roomPictureURL: URL?
        if let gateway {
            if notice.kind == .reply {
                suggestion = (ShareSuggestionID.conversation(gateway: gateway.appID, handle: handle), handle)
            } else if notice.kind == .message, let roomID = notice.roomID, !roomID.isEmpty {
                suggestion = (ShareSuggestionID.room(gateway: gateway.appID, roomID: roomID), ShareSuggestionID.roomKey(roomID))
                roomPictureURL = shared.roomFaceURL(gateway: gateway.appID, room: roomID)
            }
        }
        let botSuggestionID = notice.kind == .reply ? suggestion?.id : nil
        let sender = INPerson(
            personHandle: INPersonHandle(value: handle, type: .unknown), nameComponents: nil, displayName: name,
            image: image, contactIdentifier: nil, customIdentifier: botSuggestionID ?? "\(notice.gateway?.id ?? "")/\(handle)"
        )
        let room = notice.kind == .message && !notice.subtitle.isEmpty ? notice.subtitle : nil
        var recipients: [INPerson]?
        // The team's picture (the app draws it, `PushCenter.renderRoomFaces`), on its name: none
        // without a name or a file, and iOS draws the members.
        let picture = room == nil ? nil : roomPictureURL.flatMap { try? Data(contentsOf: $0) }.map { INImage(imageData: $0) }
        if room != nil {
            let me = INPerson(
                personHandle: INPersonHandle(value: "me", type: .unknown), nameComponents: nil, displayName: nil,
                image: nil, contactIdentifier: nil, customIdentifier: "me", isMe: true, suggestionType: .none
            )
            recipients = [me, sender]
        }
        let intent = INSendMessageIntent(
            recipients: recipients, outgoingMessageType: .outgoingMessageText, content: content.body,
            speakableGroupName: room.map { INSpeakableString(spokenPhrase: $0) },
            conversationIdentifier: suggestion?.id ?? content.threadIdentifier, serviceName: nil, sender: sender, attachments: nil
        )
        if let picture { intent.setImage(picture, forParameterNamed: \.speakableGroupName) }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        if let suggestion, let gateway {
            interaction.groupIdentifier = suggestion.id
            // Recorded first, so the app can delete it with the Bot, the team or its gateway.
            shared.shareSuggestions.record(gateway: gateway.appID, handle: suggestion.key)
        }
        do {
            try await interaction.donate()
            // Recorded again once donated: a cleanup in the app between the two can't leave a
            // suggestion it no longer knows to delete.
            if let suggestion, let gateway {
                shared.shareSuggestions.record(gateway: gateway.appID, handle: suggestion.key)
            }
        } catch {
            // Siri suggestions miss this one; the notification itself still shows the Bot.
            let failure = error as NSError
            log.notice("a Bot's message wasn't donated: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
        }
        return try content.updating(from: intent)
    }
}
