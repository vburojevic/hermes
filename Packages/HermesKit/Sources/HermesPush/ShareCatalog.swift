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

/// A Bot or recent chat the Share Extension can send to.
public struct ShareDestination: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        case bot(profile: String, sessionID: String?)
        case chat(sessionKey: String)
    }

    public var id: String
    public var gatewayID: UUID
    public var gatewayName: String
    /// The gateway's push installation id when known, used to match `INSendMessageIntent`
    /// donations from `NotificationService`.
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
        }
    }

    public var isBot: Bool {
        if case .bot = kind { true } else { false }
    }

    /// Whether this destination can accept all attachments in `requirements`.
    public func accepts(_ requirements: ShareContentRequirements) -> Bool {
        if requirements.hasImages, !supportsImages { return false }
        if requirements.hasBinaryFiles, !supportsBinaryFiles { return false }
        return true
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

    /// Eligible Bots, ordered with the preferred gateway first and its primary Bot first.
    public func bots(for requirements: ShareContentRequirements = .init()) -> [ShareDestination] {
        destinations
            .filter { $0.isBot && $0.accepts(requirements) }
            .sorted { lhs, rhs in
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
            .sorted { lhs, rhs in
                let lhsDate = lhs.updatedAt ?? .distantPast
                let rhsDate = rhs.updatedAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                let lhsPref = lhs.gatewayID == preferredGatewayID
                let rhsPref = rhs.gatewayID == preferredGatewayID
                if lhsPref != rhsPref { return lhsPref }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    /// Picks the initial destination for a share sheet: first matching an `INSendMessageIntent`
    /// suggestion when the person tapped a Bot face in the share sheet, otherwise the preferred
    /// Bot (its Bot Chat by default), falling back to the most recent eligible chat.
    public func defaultDestination(
        for requirements: ShareContentRequirements = .init(),
        intentHandle: String? = nil,
        intentCustomIdentifier: String? = nil,
        conversationIdentifier: String? = nil
    ) -> ShareDestination? {
        let eligibleBots = bots(for: requirements)
        let eligibleChats = recentChats(for: requirements)

        if let matched = match(
            in: eligibleBots + eligibleChats,
            intentHandle: intentHandle,
            intentCustomIdentifier: intentCustomIdentifier,
            conversationIdentifier: conversationIdentifier
        ) {
            return matched
        }
        return eligibleBots.first ?? eligibleChats.first
    }

    private func match(
        in candidates: [ShareDestination],
        intentHandle: String?,
        intentCustomIdentifier: String?,
        conversationIdentifier: String?
    ) -> ShareDestination? {
        // `NotificationService` sets `customIdentifier` to "<installationID>/<handle>".
        if let custom = intentCustomIdentifier, let slash = custom.firstIndex(of: "/") {
            let installation = String(custom[..<slash])
            let handle = String(custom[custom.index(after: slash)...]).lowercased()
            if !handle.isEmpty {
                if !installation.isEmpty, let exact = candidates.first(where: {
                    $0.installationID == installation && Self.matchesHandle($0, handle)
                }) {
                    return exact
                }
                if let byHandle = candidates.first(where: { Self.matchesHandle($0, handle) }) {
                    return byHandle
                }
            }
        }
        if let handle = intentHandle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !handle.isEmpty {
            if let byHandle = candidates.first(where: { Self.matchesHandle($0, handle) }) {
                return byHandle
            }
        }
        if let conversation = conversationIdentifier, !conversation.isEmpty {
            if let bySession = candidates.first(where: { destination in
                switch destination.kind {
                case .bot(_, let sessionID):
                    return sessionID == conversation || conversation.hasSuffix(":\(sessionID ?? "")")
                case .chat(let key):
                    return key == conversation || conversation.hasSuffix(":\(key)")
                }
            }) {
                return bySession
            }
        }
        return nil
    }

    private static func matchesHandle(_ destination: ShareDestination, _ handle: String) -> Bool {
        if let botHandle = destination.botHandle?.lowercased(), botHandle == handle { return true }
        if case .bot(let profile, _) = destination.kind, profile.lowercased() == handle { return true }
        return destination.title.lowercased() == handle
    }
}
