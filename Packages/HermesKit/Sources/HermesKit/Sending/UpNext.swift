import Foundation

/// Up Next, the app's own queue of messages that go as turns of their own (`docs/follow-ups.md`):
/// whether a message goes now or waits there, and why one is there (`docs/chat.md` §4c).
public enum UpNext {
    /// Whether a message sent as a turn of its own (Send, Send Again, Talk, Try Again, Send as
    /// Message) goes now. It waits behind a running turn, a chat Hermes refused because something
    /// else holds it, and messages already waiting their turn, so it never jumps the line. A queue
    /// Stop paused waits for the person's Send, so a new message doesn't wait behind it. While the
    /// chat is archived for a fresh start, everything waits for the new one (`FreshStart`).
    public static func goesNow(turnRunning: Bool, waitsForChat: Bool, othersWaiting: Bool, queuePaused: Bool,
                               isStartingFresh: Bool = false) -> Bool {
        if turnRunning || waitsForChat || isStartingFresh { return false }
        return !othersWaiting || queuePaused
    }

    /// What Up Next waits on before it sends by itself.
    public struct Chat: Sendable, Equatable {
        /// A turn runs, finishes or is open here.
        public var turnHoldsChat: Bool
        /// The gateway or API server is there to send to.
        public var reachable: Bool
        /// Stop paused the queue: it waits for a Send.
        public var paused: Bool
        /// Hermes refused a message because something else holds the chat (`waitForChat`).
        public var waitsForChat: Bool
        /// The gateway is about to send what it holds as the next turn (a carried-over steer, its
        /// queue's head): that goes first.
        public var expectsGatewayTurn: Bool
        /// A message typed before the chat loaded goes first, once it has.
        public var sendsOnLoad: Bool
        /// The person has opened the chat since the app launched. A chat the app only loaded in
        /// the background (one kept from before a relaunch) sends nothing by itself: nothing goes
        /// out from a chat the person hasn't looked at. A turn's end here counts as looked at.
        public var opened: Bool
        /// The chat is being archived for a fresh start: the queue goes to the new one (`FreshStart`).
        public var isStartingFresh: Bool

        public init(turnHoldsChat: Bool, reachable: Bool, paused: Bool = false, waitsForChat: Bool = false,
                    expectsGatewayTurn: Bool = false, sendsOnLoad: Bool = false, opened: Bool = true,
                    isStartingFresh: Bool = false) {
            self.turnHoldsChat = turnHoldsChat
            self.reachable = reachable
            self.paused = paused
            self.waitsForChat = waitsForChat
            self.expectsGatewayTurn = expectsGatewayTurn
            self.sendsOnLoad = sendsOnLoad
            self.opened = opened
            self.isStartingFresh = isStartingFresh
        }

        /// Nothing holds the chat: what waits in Up Next may go.
        public var isFree: Bool {
            opened && !turnHoldsChat && reachable && !paused && !waitsForChat && !expectsGatewayTurn && !sendsOnLoad
                && !isStartingFresh
        }
    }

    /// The message Up Next sends by itself now, if any (`docs/follow-ups.md` §4): the first one that
    /// doesn't wait for a Send, once nothing holds the chat. The app asks whenever the chat becomes
    /// idle and reachable (a turn's end, a load after a relaunch, an idle reconnect, a turn recovered
    /// as idle, a hold that cleared), and sending it starts a turn, so one goes at a time, in order.
    /// Not sent and Maybe sent messages go only with the person's Send. A message being edited
    /// never goes: the one after it goes instead (§4b).
    public static func next<Item>(in queue: [Item], chat: Chat, isHeld: (Item) -> Bool,
                                  isEditing: (Item) -> Bool = { _ in false }) -> Item? {
        guard chat.isFree else { return nil }
        return queue.first { !isHeld($0) && !isEditing($0) }
    }

    /// How long a removed message's place offers Undo, unless the queue changes first (§4b).
    public static let undoWindow: Duration = .seconds(5)

    /// The queue once Send saves an edited message (§4b): in its own place, so its number stays.
    /// One that left the queue meanwhile goes last rather than being lost.
    public static func saving<Item: Identifiable>(_ item: Item, in queue: [Item]) -> [Item] {
        var queue = queue
        if let index = queue.firstIndex(where: { $0.id == item.id }) {
            queue[index] = item
        } else {
            queue.append(item)
        }
        return queue
    }

    /// A queued row's number in the tray (§4b): what the gateway holds comes first. While a
    /// removed message's place offers Undo, the rows after it keep their numbers; they close up
    /// once it folds away.
    /// - Parameters:
    ///   - index: the row's place in the app's queue.
    ///   - removedAt: the place of the message just removed, while it offers Undo.
    public static func number(at index: Int, gatewayHeld: Int, removedAt: Int? = nil) -> Int {
        let behindRemoved = removedAt.map { index >= $0 } ?? false
        return gatewayHeld + index + 1 + (behindRemoved ? 1 : 0)
    }

    /// What Resume on a paused Up Next does (§4c). It is the person's Send with an empty field,
    /// by the same rule whether or not the stopped turn has ended: the first message goes, even
    /// one that waits for a Send (Not sent, Maybe sent, cleared by Stop), skipping only the one
    /// being edited, and only once nothing holds the chat and the gateway is there. While the chat
    /// is archived for a fresh start only the pause lifts: the queue goes in the new chat.
    public static func resume<Item>(_ queue: [Item], turnHoldsChat: Bool, reachable: Bool, waitsForChat: Bool,
                                    isStartingFresh: Bool = false, isEditing: (Item) -> Bool) -> UpNextResume<Item> {
        if turnHoldsChat { return .whenTurnEnds }
        guard reachable, !waitsForChat, !isStartingFresh, let first = queue.first(where: { !isEditing($0) }) else { return .lift }
        return .send(first)
    }
}

/// What Resume does now (`UpNext.resume`).
public enum UpNextResume<Item> {
    /// Send this message now.
    case send(Item)
    /// The stopped turn still holds the chat: the same rule runs again once it ends.
    case whenTurnEnds
    /// Nothing can go now (the gateway is away, another process holds the chat, the chat is being
    /// archived, or only the edited message waits): the pause lifts and the queue waits the way it would without it.
    case lift
}

extension UpNextResume: Equatable where Item: Equatable {}

/// What a queued row lets the person do (`docs/follow-ups.md` §4b, §4c). A row the gateway holds
/// is read-only and has none of these.
public struct UpNextRowActions: Sendable, Equatable {
    /// Edit, by its button, a tap on the row, Return on Mac or the menu.
    public var edit: Bool
    /// Remove, by its button, Delete on Mac or the menu.
    public var remove: Bool
    /// Drag to reorder, Move up and Move down, Move to Top.
    public var reorder: Bool
    /// Steer Now while a turn runs, Send Now otherwise.
    public var sendNow: Bool

    public static let all = UpNextRowActions(edit: true, remove: true, reorder: true, sendNow: true)
    public static let none = UpNextRowActions(edit: false, remove: false, reorder: false, sendNow: false)
    public static let removeOnly = UpNextRowActions(edit: false, remove: true, reorder: false, sendNow: false)

    /// - Parameters:
    ///   - beingEdited: the message is in the field: its row says Editing and offers nothing until
    ///     the edit ends.
    ///   - paused: Stop paused Up Next: a row can only be removed until Resume or a Send.
    public static func of(beingEdited: Bool, paused: Bool) -> UpNextRowActions {
        if beingEdited { return .none }
        return paused ? .removeOnly : .all
    }
}

/// A message just removed from Up Next, kept so Undo can put it back in its place
/// (`docs/follow-ups.md` §4b). Undo holds for `UpNext.undoWindow`, and only while nothing else in
/// the queue has changed: a message that sent, moved or arrived since ends it, so Undo never puts
/// a message back ahead of what already went, or twice.
public struct UpNextRemoval<Item: Identifiable & Equatable>: Equatable {
    /// The message as it was.
    public let item: Item
    /// Its place in the queue.
    public let index: Int
    /// The queue as removing it left it.
    public let left: [Item]

    /// Takes the message out of the queue: nil when it's no longer there (it started sending, or
    /// another removal took it first), so nothing offers Undo for it.
    public static func remove(_ id: Item.ID, from queue: inout [Item]) -> UpNextRemoval? {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        let item = queue.remove(at: index)
        return UpNextRemoval(item: item, index: index, left: queue)
    }

    /// Undo still applies: the queue is as the removal left it.
    public func holds(in queue: [Item]) -> Bool {
        queue == left
    }

    /// Puts the message back in its place, if Undo still applies.
    @discardableResult
    public func undo(in queue: inout [Item]) -> Bool {
        guard holds(in: queue) else { return false }
        queue.insert(item, at: min(index, queue.count))
        return true
    }
}

/// Why a message is in Up Next when it wasn't sent there, for its row (`docs/follow-ups.md` §4).
public enum UpNextNote: Sendable, Equatable {
    /// It couldn't go the way it was sent (a steer the turn couldn't take, Ask Aside or Run in
    /// Background with no live chat to do it): it goes as the next message instead.
    case sendsNextInstead(SendsNextReason)
    /// Stop emptied the gateway's queue with the turn: it never ran, and waits for a Send.
    case clearedByStop
    /// Hermes let the chat go while this device was away and dropped its queue with it: it
    /// never ran, and waits for a Send.
    case droppedByGateway
    /// Hermes refused it; it waits for what the refusal says (`SendRefusal.action`).
    case refused(SendRefusal)
    /// Kept from before a relaunch, or shown by the chat after a missed turn end: Hermes may
    /// already have it (in another form: mentions, files, skills), so it waits for the person.
    case mayHaveArrived
    /// The gateway didn't hold it for the next turn, so it waits here and goes when the reply is
    /// done; the cause in short (`docs/errors.md` §8.5 follow.holdSilent).
    case keptOnDevice(cause: String)

    /// Went as the next message instead of the way it was sent.
    public var sendsNext: Bool {
        if case .sendsNextInstead = self { true } else { false }
    }

    /// The row's second line, or nil when the tray already says it (a refusal the queue waits
    /// out is the tray's hold note).
    public func line(gateway: String) -> String? {
        switch self {
        case .sendsNextInstead(let reason):
            return reason.line(gateway: gateway)
        case .clearedByStop:
            return String(localized: "Stop cleared it from \(gateway)'s queue before it ran.")
        case .droppedByGateway:
            return String(localized: "\(gateway) cleared it from its queue before it ran.")
        case .mayHaveArrived:
            return String(localized: "Hermes may already have this. Check the chat before you send it.")
        case .keptOnDevice(let cause):
            let kept = Problem.holdKept(gateway: gateway, cause: cause)
            return ([kept.message] + [kept.explanation].compactMap { $0 }).joined(separator: " ")
        case .refused(let refusal):
            switch refusal.action {
            case .waitsForChat: return nil // the tray's hold note says it
            case .settleOnGateway: return String(localized: "Not sent: only the gateway can settle this chat.")
            case .checkTheChat, .tryAgain: return refusal.line
            }
        }
    }

    /// Kept with the queue on the device, so a held row still says why after a relaunch. A
    /// refusal isn't kept: the next send asks Hermes again.
    public var storedKey: String? {
        switch self {
        case .sendsNextInstead(let reason): "next.\(reason.rawValue)"
        case .clearedByStop: "cleared"
        case .droppedByGateway: "dropped"
        case .mayHaveArrived: "maybe"
        case .refused, .keptOnDevice: nil
        }
    }

    public init?(storedKey: String?) {
        switch storedKey {
        case "cleared": self = .clearedByStop
        case "dropped": self = .droppedByGateway
        case "maybe": self = .mayHaveArrived
        case let key? where key.hasPrefix("next."):
            guard let reason = SendsNextReason(rawValue: String(key.dropFirst(5))) else { return nil }
            self = .sendsNextInstead(reason)
        default: return nil
        }
    }
}

/// Why a message goes as the next message instead of the way it was sent.
public enum SendsNextReason: String, Sendable, Equatable {
    /// The turn ended before Hermes read the steer (`rejected`), or it was stopped.
    case turnEnded
    /// The turn's agent was still being built (4010 "agent does not support steer").
    case turnStarting
    /// The turn waits on the person's approval (409 `run_not_accepting_steer` over the API
    /// server).
    case waitsOnApproval
    /// The API server hasn't started the run yet: it waits behind another turn (409
    /// `run_not_accepting_steer`).
    case runQueued
    /// The running turn couldn't take it, for a reason Hermes didn't give (409 while the turn
    /// still runs).
    case turnBusy
    /// The chat never came back while the steer waited for it.
    case notBack
    /// Ask Aside with no live chat to ask beside.
    case noAside
    /// Run in Background where nothing runs beside the chat (the API server).
    case noBackground

    func line(gateway: String) -> String {
        switch self {
        case .turnEnded: String(localized: "Hermes finished before reading it, so it sends next.")
        case .turnStarting: String(localized: "Hermes was still starting the reply, so it sends next.")
        case .waitsOnApproval: String(localized: "Hermes is waiting for your approval, so it sends next.")
        case .runQueued: String(localized: "Hermes hasn't started this reply yet, so it sends next.")
        case .turnBusy: String(localized: "Hermes couldn't take it into this reply, so it sends next.")
        case .notBack: String(localized: "Couldn't reach \(gateway) in time, so it sends next.")
        case .noAside: String(localized: "Ask Aside needs a live chat, so it sends next.")
        case .noBackground: String(localized: "Run in Background isn't available here, so it sends next.")
        }
    }

    /// Why a steer the turn couldn't take fell back, from what refused it first, then from the
    /// turn's state. Never "finished" for a turn that still runs, unless Hermes said it isn't
    /// running (`rejected`).
    /// - Parameters:
    ///   - error: what the steer failed with; nil when Hermes answered `rejected`, or it never went.
    ///   - turnRunning: the turn was still running here when the answer came.
    ///   - waitingForApproval: the turn was waiting on the person's approval.
    ///   - runQueued: the API server holds the run behind another turn (`runWaitsInQueue`).
    ///   - attached: the chat was attached (it had a live session or run to steer).
    public static func steer(error: (any Error)?, turnRunning: Bool, waitingForApproval: Bool, runQueued: Bool = false,
                             attached: Bool) -> SendsNextReason {
        if let rpc = error as? GatewayRPCError, rpc.code == 4010 { return .turnStarting }
        // The session authority takes a steer only for a turn it has named (`SessionWire.correction`).
        if case GatewaySocket.Failure.missingExecutionGeneration? = error { return .turnStarting }
        if case GatewaySocket.Failure.notConnected? = error { return .notBack }
        if case .server(409, _, _)? = error as? HermesError {
            // `run_not_accepting_steer` doesn't say why (hermes-agent `api_server_runs.py`).
            if waitingForApproval { return .waitsOnApproval }
            if runQueued { return .runQueued }
            return turnRunning ? .turnBusy : .turnEnded
        }
        if !turnRunning { return .turnEnded }
        if !attached { return .notBack }
        // Hermes answered `rejected`: its session isn't running, though this device hasn't heard the end yet.
        if error == nil { return .turnEnded }
        return waitingForApproval ? .waitsOnApproval : .turnBusy
    }
}

/// What the Up Next tray says it waits for, in its header (`docs/follow-ups.md` §4).
public enum UpNextWait: Sendable, Equatable {
    /// A queued message is being edited: just "Up next".
    case editing
    /// Stop paused Up Next: it waits for Resume or a Send ("paused after Stop", §4c).
    case paused
    /// Something else holds the chat (another process, the gateway's turn, the chat limit): the
    /// tray says what, from `ChatHolder`.
    case chat
    /// The gateway's own queue holds the next message, behind its own turn.
    case gatewayTurn
    /// A turn runs here: "sends when this reply is done".
    case reply
    /// The gateway can't be reached: "sends when <gateway> is back".
    case gatewayAway
    /// Every message waits for the person's Send (Not sent, Maybe sent).
    case yourSend
    /// Nothing runs: Send with an empty field sends the first (after Stop, or a queue that didn't
    /// go by itself).
    case sendSendsFirst

    /// - Parameters:
    ///   - turnHoldsChat: a turn runs, finishes or stops here, or is open on the gateway.
    ///   - heldOnGateway: the gateway's own queue holds messages and nothing runs here.
    ///   - allHeld: every message in the app's queue waits for a Send.
    ///   - paused: Stop paused the queue, and nothing has resumed it since.
    public static func of(isEditing: Bool, paused: Bool = false, waitsForChat: Bool, turnHoldsChat: Bool, reachable: Bool,
                          heldOnGateway: Bool, allHeld: Bool) -> UpNextWait {
        if isEditing { return .editing }
        if paused { return .paused }
        if waitsForChat { return .chat }
        if allHeld { return turnHoldsChat ? .yourSend : .sendSendsFirst }
        if !reachable { return .gatewayAway }
        if turnHoldsChat { return .reply }
        if heldOnGateway { return .gatewayTurn }
        return .sendSendsFirst
    }
}

/// What else a Stop ended, beyond the turn, for its receipt (`docs/follow-ups.md` §4). Hermes's
/// `session.interrupt` also ends the chat's running helpers and declines the approval the turn
/// waited on (hermes-agent `tui_gateway/session_lifecycle.py`); background processes keep running,
/// and what its queue held comes back in Up Next, which says so itself.
public enum StopReceipt {
    public static func line(helpersStopped: Int, approvalDeclined: Bool) -> String? {
        let helpers = helpersStopped == 1 ? String(localized: "1 helper") : String(localized: "\(String(helpersStopped)) helpers")
        switch (helpersStopped > 0, approvalDeclined) {
        case (true, true): return String(localized: "Stop also stopped \(helpers) and declined the approval Hermes was waiting on.")
        case (true, false): return String(localized: "Stop also stopped \(helpers).")
        case (false, true): return String(localized: "Stop also declined the approval Hermes was waiting on.")
        case (false, false): return nil
        }
    }
}
