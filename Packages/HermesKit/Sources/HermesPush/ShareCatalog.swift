import Foundation

/// What a shared payload needs from a destination chat (`docs/composer.md` §8).
public struct ShareContentRequirements: Equatable, Sendable {
    public var hasImages: Bool
    public var hasBinaryFiles: Bool
    public var hasTextFiles: Bool

    public init(hasImages: Bool = false, hasBinaryFiles: Bool = false, hasTextFiles: Bool = false) {
        self.hasImages = hasImages
        self.hasBinaryFiles = hasBinaryFiles
        self.hasTextFiles = hasTextFiles
    }
}

/// Why the picker dims a Bot or chat (`docs/composer.md` §8.2).
public enum ShareUnavailableReason: Sendable, Equatable {
    /// Its model takes text only and photos are shared.
    case cantReadPhotos
    /// It can't take a file attached to the message.
    case cantTakeFiles
    /// A Bot team: its messages carry text and links only, so photos and files can't go.
    case textOnly
}

/// A Bot or recent chat the Share Extension can open in Hermes.
public struct ShareDestination: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        case bot(profile: String, sessionID: String?)
        case chat(sessionKey: String)
        /// A gateway without Bot Mode, offered as one Bot: a share starts a new chat on it
        /// (`docs/composer.md` §8.2). Its handle is in `botHandle`.
        case gateway
        /// A new chat on a gateway with Bot Mode on (§8.2): no Bot, no handle.
        case newChat
        /// A Bot team: a group chat (room) the gateway hosts (§8.2). Text and links only.
        case room(roomID: String)
    }

    public var id: String
    public var gatewayID: UUID
    public var gatewayName: String
    /// The gateway's push installation id when known. Suggestions name a Bot as
    /// "<installationID>/<handle>" (older push donations) or "<gatewayID>/<handle>"
    /// (`ShareSuggestionID`); `ShareCatalog` matches either.
    public var installationID: String?
    public var kind: Kind
    public var title: String
    /// Handle for `PushShared.faceURL(gateway:bot:)` on Bot destinations.
    public var botHandle: String?
    public var updatedAt: Date?
    public var supportsImages: Bool
    public var supportsBinaryFiles: Bool
    public var isPrimaryBot: Bool

    public init(
        gatewayID: UUID,
        gatewayName: String,
        installationID: String? = nil,
        kind: Kind,
        title: String,
        botHandle: String? = nil,
        updatedAt: Date? = nil,
        supportsImages: Bool = true,
        supportsBinaryFiles: Bool = true,
        isPrimaryBot: Bool = false
    ) {
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.installationID = installationID
        self.kind = kind
        self.title = title
        self.botHandle = botHandle
        self.updatedAt = updatedAt
        self.supportsImages = supportsImages
        self.supportsBinaryFiles = supportsBinaryFiles
        self.isPrimaryBot = isPrimaryBot
        switch kind {
        case .bot(let profile, _):
            self.id = "\(gatewayID.uuidString)/bot/\(profile)"
        case .chat(let sessionKey):
            self.id = "\(gatewayID.uuidString)/chat/\(sessionKey)"
        case .gateway:
            self.id = "\(gatewayID.uuidString)/gateway"
        case .newChat:
            self.id = "\(gatewayID.uuidString)/new"
        case .room(let roomID):
            self.id = "\(gatewayID.uuidString)/room/\(roomID)"
        }
    }

    public var isBot: Bool {
        switch kind {
        case .bot, .gateway: true
        case .chat, .newChat, .room: false
        }
    }

    /// Whether this destination can accept all attachments in `requirements`. A team takes text
    /// and links only.
    public func accepts(_ requirements: ShareContentRequirements) -> Bool {
        unavailableReason(for: requirements) == nil
    }

    /// Why this destination can't take what is shared, or nil when it can.
    func unavailableReason(for requirements: ShareContentRequirements) -> ShareUnavailableReason? {
        if isRoom, requirements.hasImages || requirements.hasBinaryFiles || requirements.hasTextFiles { return .textOnly }
        if requirements.hasImages, !supportsImages { return .cantReadPhotos }
        if requirements.hasBinaryFiles, !supportsBinaryFiles { return .cantTakeFiles }
        return nil
    }

    var isRoom: Bool {
        if case .room = kind { true } else { false }
    }
}

/// The Bots and recent chats the app last saw, kept in the App Group so the Share Extension can
/// offer a destination picker without connecting to a gateway first (`docs/composer.md` §8).
public struct ShareCatalog: Codable, Sendable, Equatable {
    public var destinations: [ShareDestination]
    public var preferredGatewayID: UUID?
    public var updatedAt: Date

    public init(destinations: [ShareDestination] = [], preferredGatewayID: UUID? = nil, updatedAt: Date = .now) {
        self.destinations = destinations
        self.preferredGatewayID = preferredGatewayID
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool { destinations.isEmpty }

    public var hasMultipleGateways: Bool {
        Set(destinations.map(\.gatewayID)).count > 1
    }

    /// Eligible Bots, newest chat first (`docs/composer.md` §8.2); Bots that never chatted follow,
    /// the preferred gateway's first and its primary Bot first.
    public func bots(for requirements: ShareContentRequirements = .init()) -> [ShareDestination] {
        destinations
            .filter { $0.isBot && $0.accepts(requirements) }
            .sorted { lhs, rhs in
                let lhsDate = lhs.updatedAt ?? .distantPast
                let rhsDate = rhs.updatedAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                let lhsPref = lhs.gatewayID == preferredGatewayID
                let rhsPref = rhs.gatewayID == preferredGatewayID
                if lhsPref != rhsPref { return lhsPref }
                if lhs.gatewayID != rhs.gatewayID {
                    return lhs.gatewayName.localizedStandardCompare(rhs.gatewayName) == .orderedAscending
                }
                if lhs.isPrimaryBot != rhs.isPrimaryBot { return lhs.isPrimaryBot }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    /// Eligible recent non-Bot chats, newest first, excluding any chat already represented by a Bot.
    public func recentChats(for requirements: ShareContentRequirements = .init()) -> [ShareDestination] {
        let botSessionIDs = Set(destinations.compactMap { destination -> String? in
            guard case .bot(_, let sessionID) = destination.kind else { return nil }
            return sessionID.map { "\(destination.gatewayID.uuidString)/\($0)" }
        })
        return destinations
            .filter { destination in
                guard case .chat(let key) = destination.kind, destination.accepts(requirements) else { return false }
                return !botSessionIDs.contains("\(destination.gatewayID.uuidString)/\(key)")
            }
            .sorted(by: newestThenPreferred)
    }

    /// Eligible New chats, one per Bot Mode gateway: the preferred gateway's first, then by
    /// gateway name.
    public func newChats(for requirements: ShareContentRequirements = .init()) -> [ShareDestination] {
        destinations
            .filter { destination in
                guard case .newChat = destination.kind else { return false }
                return destination.accepts(requirements)
            }
            .sorted { lhs, rhs in
                let lhsPref = lhs.gatewayID == preferredGatewayID
                let rhsPref = rhs.gatewayID == preferredGatewayID
                if lhsPref != rhsPref { return lhsPref }
                return lhs.gatewayName.localizedStandardCompare(rhs.gatewayName) == .orderedAscending
            }
    }

    /// Eligible Bot teams, newest message first (no time last), then the preferred gateway's,
    /// then by name.
    public func rooms(for requirements: ShareContentRequirements = .init()) -> [ShareDestination] {
        destinations
            .filter { $0.isRoom && $0.accepts(requirements) }
            .sorted(by: newestThenPreferred)
    }

    /// Newest first (no time last), then the preferred gateway's, then by title.
    private func newestThenPreferred(_ lhs: ShareDestination, _ rhs: ShareDestination) -> Bool {
        let lhsDate = lhs.updatedAt ?? .distantPast
        let rhsDate = rhs.updatedAt ?? .distantPast
        if lhsDate != rhsDate { return lhsDate > rhsDate }
        let lhsPref = lhs.gatewayID == preferredGatewayID
        let rhsPref = rhs.gatewayID == preferredGatewayID
        if lhsPref != rhsPref { return lhsPref }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }

    /// Picks the initial destination for a share sheet: the chat the person tapped in the share
    /// sheet's suggestions (`INSendMessageIntent`), then the last Bot, chat, team or New chat
    /// picked in the sheet, then the Bot with the newest chat, then the newest chat, then the first
    /// New chat. A team is the default only when suggested or picked last.
    public func defaultDestination(
        for requirements: ShareContentRequirements = .init(),
        lastPickedID: String? = nil,
        intentHandle: String? = nil,
        intentCustomIdentifier: String? = nil,
        conversationIdentifier: String? = nil
    ) -> ShareDestination? {
        let eligibleBots = bots(for: requirements)
        let eligibleChats = recentChats(for: requirements)

        if let matched = suggestion(
            for: requirements,
            intentHandle: intentHandle,
            intentCustomIdentifier: intentCustomIdentifier,
            conversationIdentifier: conversationIdentifier
        ) {
            return matched
        }
        let eligibleRooms = rooms(for: requirements)
        let eligibleNewChats = newChats(for: requirements)
        if let lastPickedID,
           let last = (eligibleBots + eligibleChats + eligibleRooms + eligibleNewChats).first(where: { $0.id == lastPickedID }) {
            return last
        }
        return eligibleBots.first ?? eligibleChats.first ?? eligibleNewChats.first
    }

    /// The eligible destination an `INSendMessageIntent` suggestion names, if any.
    public func suggestion(
        for requirements: ShareContentRequirements = .init(),
        intentHandle: String? = nil,
        intentCustomIdentifier: String? = nil,
        conversationIdentifier: String? = nil
    ) -> ShareDestination? {
        match(
            in: bots(for: requirements) + rooms(for: requirements) + recentChats(for: requirements),
            intentHandle: intentHandle,
            intentCustomIdentifier: intentCustomIdentifier,
            conversationIdentifier: conversationIdentifier
        )
    }

    /// The faces in the sheet's To strip, before More: the suggested chat first, then every
    /// eligible Bot, newest chat first, then the last recent chat, team or New chat picked here
    /// (`docs/composer.md` §8.2).
    /// A destination that can't take what is shared never appears.
    public func strip(
        for requirements: ShareContentRequirements = .init(),
        lastPickedID: String? = nil,
        suggestedID: String? = nil
    ) -> [ShareDestination] {
        let eligibleBots = bots(for: requirements)
        let eligibleChats = recentChats(for: requirements)
        let eligibleRooms = rooms(for: requirements)
        var result: [ShareDestination] = []
        if let suggestedID, let suggested = (eligibleBots + eligibleRooms + eligibleChats).first(where: { $0.id == suggestedID }) {
            result.append(suggested)
        }
        for bot in eligibleBots where !result.contains(where: { $0.id == bot.id }) {
            result.append(bot)
        }
        if let lastPickedID,
           let last = (eligibleChats + eligibleRooms + newChats(for: requirements)).first(where: { $0.id == lastPickedID }),
           !result.contains(where: { $0.id == last.id }) {
            result.append(last)
        }
        return result
    }

    /// Why a destination can't take what is shared, or nil when it can. The picker dims these rows
    /// and says why instead of hiding them.
    public func unavailableReason(_ destination: ShareDestination, for requirements: ShareContentRequirements) -> ShareUnavailableReason? {
        destination.unavailableReason(for: requirements)
    }

    /// Every Bot, team and chat for the picker, whether or not it can take what is shared, narrowed
    /// to names containing `query` (case and accent insensitive). `chats` holds the New chats,
    /// then the recent chats.
    public func pickerSections(matching query: String = "") -> (bots: [ShareDestination], rooms: [ShareDestination], chats: [ShareDestination]) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ destination: ShareDestination) -> Bool {
            term.isEmpty || destination.title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return (bots().filter(matches), rooms().filter(matches), (newChats() + recentChats()).filter(matches))
    }

    /// Whether anything at all can take what is shared.
    public func hasEligibleDestination(for requirements: ShareContentRequirements) -> Bool {
        destinations.contains { $0.accepts(requirements) }
    }

    private func match(
        in candidates: [ShareDestination],
        intentHandle: String?,
        intentCustomIdentifier: String?,
        conversationIdentifier: String?
    ) -> ShareDestination? {
        // A suggestion names its Bot as "<gateway>/<handle>": the gateway is the app's id for it
        // (`ShareSuggestionID`) or, from older push donations, its push installation id. A gateway
        // this catalog knows scopes the match to it, so two gateways' "default" never cross. So
        // does the app's id of a gateway that's gone: its Bot matches nothing rather than another's.
        for (identifier, fallsBackToHandle) in [(intentCustomIdentifier, true), (conversationIdentifier, false)] {
            guard let identifier, let slash = identifier.firstIndex(of: "/") else { continue }
            let prefix = String(identifier[..<slash])
            let handle = String(identifier[identifier.index(after: slash)...]).lowercased()
            guard !handle.isEmpty else { continue }
            if ShareSuggestionID.parse(identifier) != nil
                || (!prefix.isEmpty && destinations.contains(where: { Self.isGateway($0, prefix) })) {
                return candidates.first { Self.isGateway($0, prefix) && Self.matchesHandle($0, handle) }
            }
            // A team matches only by its gateway-scoped id or its notification's `room:<id>`.
            if fallsBackToHandle, let byHandle = candidates.first(where: { !$0.isRoom && Self.matchesHandle($0, handle) }) {
                return byHandle
            }
        }
        if let handle = intentHandle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !handle.isEmpty {
            if let byHandle = candidates.first(where: { !$0.isRoom && Self.matchesHandle($0, handle) }) {
                return byHandle
            }
        }
        if let conversation = conversationIdentifier, !conversation.isEmpty {
            // An older team notification names its room "room:<id>" with no gateway: only a team
            // matches it, the newest active first, never a Bot or chat by session suffix.
            if conversation.hasPrefix("room:") {
                return candidates.first { destination in
                    guard case .room(let roomID) = destination.kind else { return false }
                    return conversation == "room:\(roomID)"
                }
            }
            if let bySession = candidates.first(where: { destination in
                switch destination.kind {
                case .bot(_, let sessionID):
                    // A Bot without a chat yet has no session to match.
                    guard let sessionID, !sessionID.isEmpty else { return false }
                    return sessionID == conversation || conversation.hasSuffix(":\(sessionID)")
                case .chat(let key):
                    guard !key.isEmpty else { return false }
                    return key == conversation || conversation.hasSuffix(":\(key)")
                case .gateway, .newChat, .room:
                    return false
                }
            }) {
                return bySession
            }
        }
        return nil
    }

    private static func isGateway(_ destination: ShareDestination, _ prefix: String) -> Bool {
        destination.installationID == prefix
            || destination.gatewayID.uuidString.caseInsensitiveCompare(prefix) == .orderedSame
    }

    private static func matchesHandle(_ destination: ShareDestination, _ handle: String) -> Bool {
        if let botHandle = destination.botHandle?.lowercased(), botHandle == handle { return true }
        if case .room(let roomID) = destination.kind {
            return ShareSuggestionID.roomKey(roomID) == handle
        }
        // A team's key names a team, never a Bot or chat that happens to bear it as a title.
        if handle.hasPrefix("room/") { return false }
        if case .bot(let profile, _) = destination.kind, profile.lowercased() == handle { return true }
        return destination.title.lowercased() == handle
    }
}
