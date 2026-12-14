import Foundation
import HermesPush
import os
#if os(iOS)
import Intents
#endif

/// Bots in the iOS share sheet's suggestions row (`docs/composer.md` §8.6).
///
/// A message the person sends to a Bot donates one outgoing `INSendMessageIntent` naming that Bot
/// (`ShareSuggestionID`), never what they wrote. iOS ranks the row from those donations; tapping a
/// suggestion opens the Share Extension with the Bot picked (`ShareCatalog.suggestion`). The Bots
/// donated, here and by the Notification Service, are kept in `PushShared.shareSuggestions`, so
/// their suggestions are deleted when the gateway goes or the Bot leaves its roster
/// (`ShareInbox.syncCatalog`).
///
/// Donations and deletions run one at a time in the order asked, so a deletion never races a
/// donation of the same Bot, and none of it ever holds up a send. The Share Extension is iOS
/// only, so on the Mac every call does nothing.
@MainActor
enum ShareSuggestions {
    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "share")
    private static var tail: Task<Void, Never>?

    /// The person sent a message to the Bot `name`; nothing while it isn't on the roster (hidden).
    static func sent(toBot name: String, in roster: BotRoster) {
        guard let bot = roster.visibleBots.first(where: { $0.name == name }) else { return }
        donate(gateway: roster.botID, handle: name, title: bot.title)
    }

    /// The person sent a message on a gateway without Bot Mode, which is its one Bot.
    static func sent(toGateway workspace: BotWorkspace) {
        guard workspace.bot.backend == nil else { return }
        donate(
            gateway: workspace.id,
            handle: ShareSuggestionID.gatewayHandle(profileName: workspace.bot.profileName),
            title: workspace.bot.name
        )
    }

    /// The person sent a message to `handle` on `gateway`, shown as `title`.
    private static func donate(gateway: UUID, handle: String, title: String) {
        #if os(iOS)
        let id = ShareSuggestionID.conversation(gateway: gateway, handle: handle)
        let faceURL = PushShared.current.faceURL(gateway: gateway, bot: handle)
        // Recorded before it's queued: a deletion asked for while it waits then finds it, and a
        // donation the ledger doesn't know could never be deleted.
        PushShared.current.shareSuggestions.record(gateway: gateway, handle: handle)
        enqueue {
            // Again in line: a deletion queued before this one may have just forgotten the Bot.
            PushShared.current.shareSuggestions.record(gateway: gateway, handle: handle)
            // No face file yet (gateways without Bot Mode have none) leaves the system's initials.
            let face = await Task.detached { faceURL.flatMap { try? Data(contentsOf: $0) } }.value
            let person = INPerson(
                personHandle: INPersonHandle(value: handle, type: .unknown), nameComponents: nil, displayName: title,
                image: face.map { INImage(imageData: $0) }, contactIdentifier: nil, customIdentifier: id
            )
            let intent = INSendMessageIntent(
                recipients: [person], outgoingMessageType: .outgoingMessageText, content: nil,
                speakableGroupName: nil, conversationIdentifier: id, serviceName: nil, sender: nil, attachments: nil
            )
            let interaction = INInteraction(intent: intent, response: nil)
            interaction.direction = .outgoing
            interaction.groupIdentifier = id
            do {
                try await interaction.donate()
                log.debug("donated a share suggestion")
            } catch {
                let failure = error as NSError
                log.notice("a share suggestion wasn't donated: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            }
        }
        #endif
    }

    /// Deletes every suggestion donated on `gateway` (it was removed).
    static func forget(gateway: UUID) {
        delete { $0.groups(gateway: gateway) }
    }

    /// Deletes the suggestions on gateways the app no longer has.
    static func forgetGateways(notIn known: Set<UUID>) {
        delete { ledger in ledger.gateways(notIn: known).flatMap { ledger.groups(gateway: $0) } }
    }

    /// Deletes the suggestions on `gateway` for Bots not in `present`.
    static func forgetMissing(gateway: UUID, present: Set<String>) {
        delete { $0.missing(gateway: gateway, present: present) }
    }

    private static func delete(_ groups: @escaping @MainActor (ShareSuggestionLedger) -> [String]) {
        #if os(iOS)
        // Cheap check before queuing: nothing donated there, nothing to do. Donations record
        // before they queue, so one still waiting is already here.
        guard !groups(PushShared.current.shareSuggestions).isEmpty else { return }
        enqueue {
            for group in groups(PushShared.current.shareSuggestions) {
                do {
                    try await INInteraction.delete(with: group)
                    // Forgotten only once deleted, so a failure is retried at the next sync.
                    PushShared.current.shareSuggestions.remove(groups: [group])
                } catch {
                    let failure = error as NSError
                    log.notice("a share suggestion wasn't deleted: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
                }
            }
        }
        #endif
    }

    private static func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await work()
        }
    }
}
