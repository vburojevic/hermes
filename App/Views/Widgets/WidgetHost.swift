import HermesKit
import SwiftUI

/// Where a chat's widgets live and who answers them (`docs/widgets.md` §5): the transcript sets
/// one per chat. Cards read the chat's facts and the gateway's store through it, so a card redraws
/// when its own widget changes, not with every streamed word.
@MainActor
final class WidgetHost {
    weak var conversation: ConversationModel?
    /// A Bot group chat: answers go to the room, and a widget is answered only by who its `for` names.
    weak var room: GroupChatModel?
    let store: WidgetStore

    init(conversation: ConversationModel?, store: WidgetStore) {
        self.conversation = conversation
        self.store = store
    }

    init(room: GroupChatModel, store: WidgetStore) {
        self.room = room
        self.store = store
    }

    var facts: WidgetChatFacts { conversation?.widgetFacts ?? room?.widgetFacts ?? WidgetChatFacts() }

    /// A newer widget in this chat that replaces `id`.
    func supersedingID(_ id: String) -> String? {
        for other in facts.shown.reversed() where other != id {
            if store.payload(other)?.envelope.supersedes == id { return other }
        }
        return nil
    }

    /// In a group chat, the Bot a widget is for, when it's for one of the room's Bots rather than
    /// the person (contract §9: others see it read-only, "For Ops"). The person is the room's
    /// only human, so a `for` naming anyone else is theirs.
    func forOther(_ payload: WidgetPayload) -> String? {
        guard let room, let target = payload.envelope.for else { return nil }
        let name = target.name.lowercased()
        let isBot = room.room.members.contains { member in
            [member.handle, member.profile, member.displayName ?? ""].contains { $0.lowercased() == name }
        }
        return isBot ? target.name : nil
    }

    func interaction(for payload: WidgetPayload, now: Date) -> WidgetInteraction {
        WidgetInteraction.evaluate(
            payload, facts: facts, local: store.local[payload.id], mine: store.mine, enteredTurn: store.enteredTurn,
            supersededBy: supersedingID(payload.id), forOther: forOther(payload), now: now
        )
    }

    // MARK: - Answers

    /// Sends a tap's answer: through Face ID and the device's signature when the plugin will
    /// check one (`WidgetSignature`), else at once.
    func send(_ answer: WidgetAnswer) {
        guard let sender = sender else { return }
        if let payload = store.payload(answer.widgetID), WidgetSignature.isRequired(payload.json, action: answer.action) {
            store.sendSigned(answer, title: payload.title, via: sender)
        } else {
            sender.sendWidgetAnswer(answer)
        }
    }

    private var sender: (any WidgetAnswerSender)? { conversation ?? room }

    func resend(_ text: String) {
        conversation?.resendWidgetAnswer(text)
        room?.sendWidgetText(text)
    }

    /// A tick waits 5 s for more in a chat; in a group chat it goes at once.
    func tick(_ item: String, in payload: WidgetPayload) {
        if let conversation {
            store.tick(item, in: payload, conversation: conversation)
        } else if let room, case .checklist(let list) = payload.content {
            var batch = ChecklistTicks(rev: payload.rev)
            batch.toggle(item)
            if let answer = batch.takeAnswer(payload, list) { room.sendWidgetAnswer(answer) }
        }
    }

    func rate(_ card: String, _ rating: WidgetAnswer.Rating, in payload: WidgetPayload, total: Int) {
        guard let conversation else { return }
        store.rate(card, rating, in: payload, total: total, conversation: conversation)
    }

    func sendSuggestion(_ words: String) {
        conversation?.sendSuggestion(words)
    }

    // MARK: - Pins (`docs/widgets.md` §4.1)

    /// The chat a pin belongs to: a stored chat on this gateway. A group chat, or a chat with no
    /// session yet, has nowhere to keep one.
    private var pinChat: (profileID: String?, chatID: String)? {
        guard room == nil, let conversation, let chatID = conversation.sessionID, !chatID.isEmpty else { return nil }
        return (conversation.gatewayProfileForCheckpoints, chatID)
    }

    /// This chat's pins, oldest first.
    var chatPins: [PinnedWidgetRef] {
        guard let pinChat else { return [] }
        return store.pins(profileID: pinChat.profileID, chatID: pinChat.chatID)
    }

    func pin(for widgetID: String) -> PinnedWidgetRef? {
        guard let pinChat else { return nil }
        return store.pin(for: widgetID, profileID: pinChat.profileID, chatID: pinChat.chatID)
    }

    /// Whether a card offers Pin: a widget that shows supplied data (never an approval or a
    /// decision), in a stored chat. Cheap enough for every card's body; `pin(_:)` finds the reply.
    func canPin(_ payload: WidgetPayload) -> Bool {
        pinChat != nil && PinnedWidgetRef.canPin(payload)
    }

    /// Pins a widget to this chat, linked to the reply that shows it.
    @discardableResult
    func pin(_ payload: WidgetPayload, now: Date = .now) -> PinnedWidgetRef? {
        guard let pinChat, let conversation,
              let location = PinnedWidgetSource.locate(widgetID: payload.id, in: conversation.rows),
              let ref = PinnedWidgetRef.make(
                from: payload, gatewayID: store.gatewayID, profileID: pinChat.profileID, chatID: pinChat.chatID,
                turnID: location.turnID, sourceLabel: location.label, now: now
              ) else { return nil }
        store.pin(ref)
        return ref
    }

    func unpin(_ ref: PinnedWidgetRef) {
        store.unpin(ref.key)
    }

    /// The pin as the chat shows it now (`PinnedWidgetSource.anchored`), with its reply's label
    /// kept current.
    func current(_ ref: PinnedWidgetRef) -> (ref: PinnedWidgetRef, label: String) {
        guard let conversation, let location = PinnedWidgetSource.locate(ref, in: conversation.rows) else {
            return (ref, ref.sourceLabel)
        }
        var current = ref
        current.turnID = location.turnID
        return (current, location.label)
    }

    /// What a pin shows now, from the store and the chat as loaded: `nil` while its widget is
    /// still being read. Never runs a tool again.
    func state(of ref: PinnedWidgetRef, now: Date = .now) -> PinnedWidgetState? {
        #if DEBUG
        if let held = Self.debugStates[ref.widgetID] { return held }
        #endif
        guard let conversation else { return nil }
        let isOnline = conversation.workspace?.connection.isOnline == true && conversation.canSendWidgetAnswer
        // A reply that isn't in the chat is gone only once every page of it is loaded: a long
        // chat opens on its newest page.
        let sourceExists: Bool? = if conversation.loadState != .loaded {
            nil
        } else if PinnedWidgetSource.locate(ref, in: conversation.rows) != nil {
            true
        } else {
            conversation.hasEarlierMessages ? nil : false
        }
        return store.pinState(ref, isOnline: isOnline, sourceExists: sourceExists, now: now)
    }

    /// Reads a pinned widget this device hasn't seen yet, from the cache or the chat's rows.
    func load(_ ref: PinnedWidgetRef) {
        store.loadMissing(ref.widgetID, conversation: conversation)
    }

    /// Retry on an Offline pin: the gateway reconnected if it dropped, then the widget read again
    /// from the chat's rows.
    func recheck(_ ref: PinnedWidgetRef) {
        guard let conversation else { return }
        Task { [store] in
            if let workspace = conversation.workspace, !workspace.connection.isOnline {
                await workspace.connect(quietly: true)
            }
            store.recheckPin(ref.widgetID, conversation: conversation)
        }
    }

    /// Loads earlier pages of a long chat until the reply a pin came from is in it, or the chat
    /// has no earlier pages, so Jump to Source can reach it.
    func loadSource(of ref: PinnedWidgetRef) async {
        guard let conversation else { return }
        while PinnedWidgetSource.locate(ref, in: conversation.rows) == nil, conversation.hasEarlierMessages {
            let before = conversation.rows.count
            await conversation.loadEarlier()
            // A page that didn't arrive (offline, refused) ends the search rather than spinning.
            if conversation.rows.count == before { return }
        }
    }

    /// Jump to Source's target, checked against this exact gateway, profile, chat and reply.
    func sourceReturn(for ref: PinnedWidgetRef, state: PinnedWidgetState?) -> PinnedSourceReturnTarget? {
        guard let pinChat, let conversation else { return nil }
        let rows = conversation.rows
        return PinnedWidgetSource.anchored(ref, in: rows).sourceReturnTarget(
            inGateway: store.gatewayID, profileID: pinChat.profileID, chatID: pinChat.chatID,
            availableTurnIDs: PinnedWidgetSource.turnIDs(in: rows), state: state
        )
    }

    #if DEBUG
    /// Pins held in one state for screenshots (`-HERMES_PINS`, `docs/development.md`), by widget id.
    static var debugStates: [String: PinnedWidgetState] = [:]

    /// `-HERMES_PINS all`: every widget this chat shows that can be pinned, pinned.
    func debugPinAll() {
        guard pinChat != nil, let conversation else { return }
        for item in conversation.rows {
            guard case .assistant(let turn) = item else { continue }
            for id in WidgetChatFacts.widgetIDs(in: turn) where pin(for: id) == nil {
                if let payload = store.payload(id), canPin(payload) { pin(payload) }
            }
        }
    }

    /// `-HERMES_PINS missing,offline,expired,access`: made-up pins on the chat's first reply, the
    /// missing one read like any other and the rest held in their state.
    /// False while the chat has no id or reply to pin to yet, so the caller tries again.
    @discardableResult
    func debugAddPins(_ states: [String]) -> Bool {
        guard let pinChat, let conversation,
              let turnID = conversation.rows.lazy.compactMap({ item -> String? in
                  if case .assistant(let turn) = item { turn.id } else { nil }
              }).first else { return false }
        let titles = ["offline": "Steps this week", "missing": "Weekly report", "expired": "Flight status", "access": "Team roster"]
        for name in states {
            guard let title = titles[name] else { continue }
            let id = "w_debug_\(name)"
            switch name {
            case "offline": Self.debugStates[id] = .offline(lastCheckedAt: .now.addingTimeInterval(-600))
            case "expired": Self.debugStates[id] = .expired(at: .now.addingTimeInterval(-3600))
            case "access": Self.debugStates[id] = .accessRemoved
            default: break
            }
            store.pin(PinnedWidgetRef(
                gatewayID: store.gatewayID, profileID: pinChat.profileID, chatID: pinChat.chatID, turnID: turnID,
                widgetID: id, savedRevision: 1, sourceLabel: PinnedWidgetSource.label(ordinal: 1), title: title
            ))
        }
        return true
    }
    #endif
}

/// Where a chat's answers go: a chat's turn, or a group chat's room.
@MainActor
protocol WidgetAnswerSender: AnyObject {
    var canSendWidgetAnswer: Bool { get }
    /// Why an answer can't go now, as the card's status line says it (`docs/errors.md` §13.3).
    var widgetNotSentLine: String { get }
    func sendWidgetAnswer(_ answer: WidgetAnswer)
}

extension ConversationModel: WidgetAnswerSender {}

extension EnvironmentValues {
    @Entry var widgetHost: WidgetHost?
    /// The gallery's stand-ins for the clock and the round trip (Debug only in practice).
    @Entry var widgetPreview: WidgetPreview?
}

/// A card drawn at another moment or in another state, for the gallery.
struct WidgetPreview: Hashable {
    var now: Date?
    var interaction: WidgetInteraction?
}
