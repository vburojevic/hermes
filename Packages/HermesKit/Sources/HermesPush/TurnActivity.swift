import Foundation

/// A long turn, or a Bot's work on a Board card, on the Lock Screen and in the Dynamic Island
/// (`docs/notifications.md` §4).
public struct TurnActivityState: Codable, Sendable, Hashable {
    public enum Phase: String, Codable, Sendable {
        case working, needsYou, done
    }

    /// What the activity follows: a turn in a chat, or a card a Bot picked up (§4.3).
    public enum Kind: String, Codable, Sendable {
        case turn, board
    }

    public struct Progress: Codable, Sendable, Hashable {
        public var done: Int
        public var total: Int

        public init(done: Int, total: Int) {
            self.done = done
            self.total = total
        }
    }

    public var phase: Phase
    /// The latest step ("Listing snapshots older than 30 days").
    public var step: String?
    public var startedAt: Date?
    public var title: String?
    public var progress: Progress?
    /// Needs you: the command waiting for an OK, or the question.
    public var command: String?
    public var question: String?
    public var requestID: String?
    public var expiresAt: Date?
    /// Done: the result line, and whether it succeeded.
    public var result: String?
    public var ok: Bool?
    public var endedAt: Date?
    public var gateway: String?
    /// How the app answers the approval it's waiting on.
    public var answer: PushNotice.Answer?
    /// Helpers still running for this turn or card (`docs/helpers.md` §5). Nil or 0 shows none.
    public var helpers: Int?
    public var kind: Kind?
    /// Board work: the card, its board's name and slug, the Bot's name and the profile whose face it
    /// wears. The slug travels sealed, so a push-started activity's attributes carry no board name.
    public var cardID: String?
    public var boardName: String?
    public var boardSlug: String?
    public var bot: String?
    public var botFace: String?

    public init(
        phase: Phase, step: String? = nil, startedAt: Date? = nil, title: String? = nil, progress: Progress? = nil,
        command: String? = nil, question: String? = nil, requestID: String? = nil, expiresAt: Date? = nil,
        result: String? = nil, ok: Bool? = nil, gateway: String? = nil, helpers: Int? = nil, kind: Kind? = nil,
        cardID: String? = nil, boardName: String? = nil, boardSlug: String? = nil, bot: String? = nil,
        botFace: String? = nil
    ) {
        self.phase = phase
        self.step = step
        self.startedAt = startedAt
        self.title = title
        self.progress = progress
        self.command = command
        self.question = question
        self.requestID = requestID
        self.expiresAt = expiresAt
        self.result = result
        self.ok = ok
        self.gateway = gateway
        self.helpers = helpers
        self.kind = kind
        self.cardID = cardID
        self.boardName = boardName
        self.boardSlug = boardSlug
        self.bot = bot
        self.botFace = botFace
    }

    /// How many helpers to show: a count above zero, or none.
    public var helperCount: Int? {
        guard let helpers, helpers > 0 else { return nil }
        return helpers
    }

    public var isBoard: Bool { kind == .board }

    /// How long the compact Island keeps the helper count beside the timer: past 10:00 the timer
    /// needs the room (`docs/notifications.md` §4.1).
    public static let compactHelpersLimit: TimeInterval = 600

    /// Whether the compact Island shows the helper count. A stale activity never does: ActivityKit
    /// draws the view again only for an update or at the stale date, and the stale date is set to
    /// the 10:00 mark while the count shows (`staleDate(now:otherwise:)`).
    public func showsCompactHelpers(at now: Date, isStale: Bool) -> Bool {
        guard phase == .working, helperCount != nil, let startedAt, !isStale else { return false }
        return now.timeIntervalSince(startedAt) < Self.compactHelpersLimit
    }

    /// The stale date for content carrying this state: `fallback`, or the 10:00 mark when that comes
    /// first and the compact Island shows the helper count until then, so the Island drops the count
    /// on time even when no update arrives.
    public func staleDate(now: Date, otherwise fallback: Date?) -> Date? {
        guard showsCompactHelpers(at: now, isStale: false), let startedAt else { return fallback }
        let limit = startedAt.addingTimeInterval(Self.compactHelpersLimit)
        return fallback.map { min($0, limit) } ?? limit
    }

    enum CodingKeys: String, CodingKey {
        case phase, step, title, progress, command, question, result, ok, gateway
        case answer, helpers, kind, bot
        case cardID = "card_id"
        case boardName = "board_name"
        case boardSlug = "board"
        case botFace = "bot_face"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case requestID = "request_id"
        case expiresAt = "expires_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func date(_ key: CodingKeys) throws -> Date? {
            try c.decodeIfPresent(Double.self, forKey: key).map { Date(timeIntervalSince1970: $0) }
        }
        phase = (try? c.decodeIfPresent(Phase.self, forKey: .phase)) ?? .working
        step = try c.decodeIfPresent(String.self, forKey: .step)
        startedAt = try date(.startedAt)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        progress = try? c.decodeIfPresent(Progress.self, forKey: .progress)
        command = VisibleText.of(try c.decodeIfPresent(String.self, forKey: .command))
        question = try c.decodeIfPresent(String.self, forKey: .question)
        requestID = try c.decodeIfPresent(String.self, forKey: .requestID)
        expiresAt = try date(.expiresAt)
        result = try c.decodeIfPresent(String.self, forKey: .result)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
        endedAt = try date(.endedAt)
        gateway = try c.decodeIfPresent(String.self, forKey: .gateway)
        answer = try? c.decodeIfPresent(PushNotice.Answer.self, forKey: .answer)
        helpers = try? c.decodeIfPresent(Int.self, forKey: .helpers)
        // A kind this build doesn't know reads as a turn: its chat link is the safe fallback.
        kind = try? c.decodeIfPresent(Kind.self, forKey: .kind)
        cardID = try c.decodeIfPresent(String.self, forKey: .cardID)
        boardName = try c.decodeIfPresent(String.self, forKey: .boardName)
        boardSlug = try c.decodeIfPresent(String.self, forKey: .boardSlug)
        bot = try c.decodeIfPresent(String.self, forKey: .bot)
        botFace = try c.decodeIfPresent(String.self, forKey: .botFace)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(phase, forKey: .phase)
        try c.encodeIfPresent(step, forKey: .step)
        try c.encodeIfPresent(startedAt?.timeIntervalSince1970, forKey: .startedAt)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(progress, forKey: .progress)
        try c.encodeIfPresent(command, forKey: .command)
        try c.encodeIfPresent(question, forKey: .question)
        try c.encodeIfPresent(requestID, forKey: .requestID)
        try c.encodeIfPresent(expiresAt?.timeIntervalSince1970, forKey: .expiresAt)
        try c.encodeIfPresent(result, forKey: .result)
        try c.encodeIfPresent(ok, forKey: .ok)
        try c.encodeIfPresent(endedAt?.timeIntervalSince1970, forKey: .endedAt)
        try c.encodeIfPresent(gateway, forKey: .gateway)
        try c.encodeIfPresent(answer, forKey: .answer)
        try c.encodeIfPresent(helpers, forKey: .helpers)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(cardID, forKey: .cardID)
        try c.encodeIfPresent(boardName, forKey: .boardName)
        try c.encodeIfPresent(boardSlug, forKey: .boardSlug)
        try c.encodeIfPresent(bot, forKey: .bot)
        try c.encodeIfPresent(botFace, forKey: .botFace)
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// One turn activity per gateway, the newest running turn winning, and one per card a Bot picked up
/// while Board work is on. A Board activity is started by a push (push-to-start), so its
/// attributes carry ids only: every word arrives sealed in the content state (§4.3).
public struct TurnActivityAttributes: ActivityAttributes {
    /// What the plugin pushes (`notices.activity_request`): only the phase in the clear, the rest
    /// sealed for this device. Updates the app makes itself carry `local` instead, with this
    /// installation's token, so a push through the relay can't pass for one.
    public struct ContentState: Codable, Hashable, Sendable {
        public var phase: TurnActivityState.Phase
        public var sealed: PushEnvelope?
        public var local: TurnActivityState?
        /// With `local`: `PushShared.activityToken`, which never leaves this device.
        public var token: String?

        public init(phase: TurnActivityState.Phase, sealed: PushEnvelope? = nil, local: TurnActivityState? = nil, token: String? = nil) {
            self.phase = phase
            self.sealed = sealed
            self.local = local
            self.token = token
        }

        public init(_ state: TurnActivityState, token: String?) {
            self.init(phase: state.phase, local: state, token: token)
        }

        /// The readable state: the app's own (`local` with this installation's token), or opened
        /// with the first of the gateway's keys that opens it (`PushShared.keys(for:)`).
        public func state(keys: [PushDeviceKey], token expected: String?) -> TurnActivityState {
            if let local, let token, let expected, token == expected { return local }
            if let sealed {
                for key in keys {
                    if let opened = try? key.open(TurnActivityState.self, from: sealed) { return opened }
                }
            }
            return TurnActivityState(phase: phase)
        }
    }

    /// The app's id for the gateway.
    public var gatewayID: UUID
    public var gatewayName: String
    /// The chat's stored session id.
    public var sessionID: String
    public var chatTitle: String
    /// The Bot, in a Bot Chat.
    public var bot: String?
    /// The Bot's face, for the Island and the Lock Screen (`docs/bot-faces.md` §5.6).
    public var face: FaceLook?
    /// Nil for a turn: activities from before Board work carry no kind.
    public var kind: TurnActivityState.Kind?
    /// Board work: the card, its board's slug and the project the app keeps that board for.
    public var cardID: String?
    public var board: String?
    public var projectID: String?

    public init(gatewayID: UUID, gatewayName: String, sessionID: String, chatTitle: String, bot: String? = nil, face: FaceLook? = nil,
                kind: TurnActivityState.Kind? = nil, cardID: String? = nil, board: String? = nil, projectID: String? = nil) {
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.sessionID = sessionID
        self.chatTitle = chatTitle
        self.bot = bot
        self.face = face
        self.kind = kind
        self.cardID = cardID
        self.board = board
        self.projectID = projectID
    }

    public var isBoard: Bool { kind == .board }
}
#endif
