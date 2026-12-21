import Foundation

/// A chat-scoped, revision-checked live reference to a widget in a transcript, diff, or Board card
/// (`docs/widgets.md`, `docs/inspector.md`).
///
/// A pin keeps only scope identity and revision provenance, never raw widget payloads, secrets,
/// credentials, or cloned snapshots masquerading as live data. Existing workspace-wide Inspector
/// tab pins (`InspectorPins`) stay strictly separate.
public struct PinnedWidgetRef: Identifiable, Hashable, Codable, Sendable {
    /// Where the pinned widget originates so Jump to Source returns to the right anchor.
    public enum SourceKind: String, Codable, Hashable, Sendable, CaseIterable {
        case turn
        case diff
        case boardCard
    }

    /// Structured identity key scoped by gateway, canonical profile, chat, turn, and widget id.
    /// Comparing fields directly prevents cross-gateway, cross-profile, cross-chat, and
    /// delimiter-injection collisions.
    public struct Key: Hashable, Codable, Sendable {
        public var gatewayID: UUID
        public var profileID: String
        public var chatID: String
        public var turnID: String
        public var widgetID: String

        public init(gatewayID: UUID, profileID: String?, chatID: String, turnID: String, widgetID: String) {
            self.gatewayID = gatewayID
            self.profileID = PinnedWidgetRef.canonicalProfileID(profileID)
            self.chatID = chatID
            self.turnID = turnID
            self.widgetID = widgetID
        }
    }

    /// Canonical profile name used when a chat runs under the gateway's default profile.
    public static let defaultProfileID = "default"

    public var gatewayID: UUID
    public var profileID: String?
    public var chatID: String
    public var turnID: String
    public var widgetID: String
    public var savedRevision: Int
    public var savedAt: Date
    public var lastCheckedAt: Date?
    public var latestRevision: Int?
    public var sourceKind: SourceKind
    public var sourceLabel: String
    public var title: String {
        didSet {
            if isPrivate && !title.isEmpty {
                title = ""
            }
        }
    }
    /// Whether the referenced widget is marked private (`sensitivity != .normal`). Private pins
    /// stay masked as "Private result hidden" until opened in their source chat.
    public var isPrivate: Bool {
        didSet {
            if isPrivate && !title.isEmpty {
                title = ""
            }
        }
    }
    /// When the widget's revision window closes, if declared by its envelope (`expires_at`).
    public var expiresAt: Date?

    public init(
        gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        turnID: String,
        widgetID: String,
        savedRevision: Int,
        savedAt: Date = .now,
        lastCheckedAt: Date? = nil,
        latestRevision: Int? = nil,
        sourceKind: SourceKind = .turn,
        sourceLabel: String,
        title: String,
        isPrivate: Bool = false,
        expiresAt: Date? = nil
    ) {
        self.gatewayID = gatewayID
        self.profileID = Self.storedProfileID(profileID)
        self.chatID = chatID
        self.turnID = turnID
        self.widgetID = widgetID
        let normalizedSaved = max(1, savedRevision)
        self.savedRevision = normalizedSaved
        self.savedAt = savedAt
        self.lastCheckedAt = lastCheckedAt
        self.latestRevision = latestRevision.map { max(1, $0) }
        self.sourceKind = sourceKind
        self.sourceLabel = sourceLabel
        self.isPrivate = isPrivate
        self.title = isPrivate ? "" : title
        self.expiresAt = expiresAt
    }

    // MARK: - Codable

    enum CodingKeys: String, CodingKey {
        case gatewayID
        case profileID
        case chatID
        case turnID
        case widgetID
        case savedRevision
        case savedAt
        case lastCheckedAt
        case latestRevision
        case sourceKind
        case sourceLabel
        case title
        case isPrivate
        case expiresAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        gatewayID = try container.decode(UUID.self, forKey: .gatewayID)
        profileID = Self.storedProfileID(try container.decodeIfPresent(String.self, forKey: .profileID))
        chatID = try container.decode(String.self, forKey: .chatID)
        turnID = try container.decode(String.self, forKey: .turnID)
        widgetID = try container.decode(String.self, forKey: .widgetID)
        savedRevision = max(1, try container.decode(Int.self, forKey: .savedRevision))
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        latestRevision = try container.decodeIfPresent(Int.self, forKey: .latestRevision).map { max(1, $0) }
        sourceKind = try container.decodeIfPresent(SourceKind.self, forKey: .sourceKind) ?? .turn
        sourceLabel = try container.decode(String.self, forKey: .sourceLabel)
        let decodedPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        isPrivate = decodedPrivate
        let decodedTitle = try container.decode(String.self, forKey: .title)
        title = decodedPrivate ? "" : decodedTitle
        expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(gatewayID, forKey: .gatewayID)
        try container.encodeIfPresent(profileID, forKey: .profileID)
        try container.encode(chatID, forKey: .chatID)
        try container.encode(turnID, forKey: .turnID)
        try container.encode(widgetID, forKey: .widgetID)
        try container.encode(savedRevision, forKey: .savedRevision)
        try container.encode(savedAt, forKey: .savedAt)
        try container.encodeIfPresent(lastCheckedAt, forKey: .lastCheckedAt)
        try container.encodeIfPresent(latestRevision, forKey: .latestRevision)
        try container.encode(sourceKind, forKey: .sourceKind)
        try container.encode(sourceLabel, forKey: .sourceLabel)
        try container.encode(isPrivate ? "" : title, forKey: .title)
        try container.encode(isPrivate, forKey: .isPrivate)
        try container.encodeIfPresent(expiresAt, forKey: .expiresAt)
    }

    // MARK: - Identity and scope

    /// Normalizes `nil` and blank profile names to `"default"` so default-profile references match
    /// consistently without colliding with named Bot profiles.
    public static func canonicalProfileID(_ profileID: String?) -> String {
        guard let trimmed = profileID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return defaultProfileID
        }
        return trimmed
    }

    private static func storedProfileID(_ profileID: String?) -> String? {
        guard let trimmed = profileID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public var canonicalProfileID: String {
        Self.canonicalProfileID(profileID)
    }

    public var key: Key {
        Key(gatewayID: gatewayID, profileID: profileID, chatID: chatID, turnID: turnID, widgetID: widgetID)
    }

    public var id: Key { key }

    public func matchesGateway(_ gatewayID: UUID) -> Bool {
        self.gatewayID == gatewayID
    }

    public func matchesProfile(gatewayID: UUID, profileID: String?) -> Bool {
        self.gatewayID == gatewayID && canonicalProfileID == Self.canonicalProfileID(profileID)
    }

    public func matchesScope(gatewayID: UUID, profileID: String?, chatID: String) -> Bool {
        matchesProfile(gatewayID: gatewayID, profileID: profileID) && self.chatID == chatID
    }

    /// Whether a revision newer than `savedRevision` has been observed.
    public var hasRevisionUpdate: Bool {
        (latestRevision ?? savedRevision) > savedRevision
    }

    /// The exact target this pin points back to inside its owning chat.
    public var sourceReturnTarget: PinnedSourceReturnTarget {
        PinnedSourceReturnTarget(
            gatewayID: gatewayID,
            profileID: profileID,
            chatID: chatID,
            turnID: turnID,
            widgetID: widgetID,
            sourceKind: sourceKind,
            sourceLabel: sourceLabel
        )
    }

    /// Title safe to display for the given evaluated state. Private pins never reveal their title.
    public func displayTitle(for state: PinnedWidgetState) -> String {
        switch state {
        case .privateContent:
            String(localized: "Private result hidden")
        case .sourceMissing:
            String(localized: "Source missing")
        case .expired:
            String(localized: "Pin expired")
        case .accessRemoved:
            String(localized: "Access removed")
        case .offline, .live, .updated:
            isPrivate
                ? String(localized: "Private result hidden")
                : (title.isEmpty ? String(localized: "Pinned widget") : title)
        }
    }

    // MARK: - Eligibility (safety invariants)

    /// Widget types that ask for an approval, decision, or live device command. They are never
    /// eligible to be pinned so Pins never hosts a second live approval or action surface.
    public static let ineligibleTypes: Set<WidgetType> = [
        .approval,
        .choice,
        .form,
        .control,
    ]

    /// Whether a widget type is eligible to be pinned as a chat-scoped live reference.
    public static func canPin(type: WidgetType) -> Bool {
        !ineligibleTypes.contains(type)
    }

    /// Whether a decoded widget payload may be pinned.
    ///
    /// Refuses approvals, decision/input prompts (`choice`, `form`, and a `compare` with
    /// `choose`, whose Go with button sends an answer the agent acts on), live `control`
    /// widgets, payloads with authenticated or destructive actions, and any `stack` containing an
    /// ineligible or unreadable child. Checklists and flashcards stay eligible: their ticks and
    /// ratings are progress, not a decision, and a pin never sends answers.
    public static func canPin(_ payload: WidgetPayload) -> Bool {
        guard canPin(type: payload.type) else { return false }
        if case .compare(let compare) = payload.content, compare.choose { return false }
        if hasPrivilegedAction(in: payload.json) { return false }
        if case .stack(let stack) = payload.content {
            guard !stack.children.isEmpty else { return false }
            for child in stack.children {
                switch child {
                case .payload(let childPayload):
                    guard canPin(childPayload) else { return false }
                case .unreadable:
                    // Fail closed: an unreadable child may be a newer approval or decision type.
                    return false
                }
            }
        }
        return true
    }

    /// Whether raw widget JSON may be pinned, failing closed when `type` is missing or unknown.
    public static func canPin(_ json: JSONValue) -> Bool {
        guard let typeName = json["type"]?.stringValue,
              let type = WidgetType(rawValue: typeName),
              canPin(type: type) else {
            return false
        }
        // A compare that asks the person to choose is a decision; anything but an absent, null or
        // false `choose` fails closed.
        if type == .compare, let choose = json["choose"], !isFalseOrNull(choose) { return false }
        if hasPrivilegedAction(in: json) { return false }
        if type == .stack {
            guard case .array(let children)? = json["children"], !children.isEmpty else { return false }
            return children.allSatisfy(canPin(_:))
        }
        return true
    }

    /// Only explicit `"none"` (or JSON `null`) is unauthenticated; any other `authentication` or
    /// `requires` value fails closed to privileged (`docs/widgets.md` §3).
    private static func isUnauthenticated(_ value: JSONValue) -> Bool {
        if case .null = value { return true }
        return value.stringValue == "none"
    }

    private static func isFalseOrNull(_ value: JSONValue) -> Bool {
        if case .null = value { return true }
        return value.boolValue == false
    }

    private static func hasPrivilegedAction(in value: JSONValue) -> Bool {
        switch value {
        case .object(let object):
            if let auth = object["authentication"], !isUnauthenticated(auth) { return true }
            if let requires = object["requires"], !isUnauthenticated(requires) { return true }
            if object["id"]?.stringValue != nil,
               object["label"]?.stringValue != nil,
               object["style"]?.stringValue == "destructive" {
                return true
            }
            return object.values.contains(where: hasPrivilegedAction(in:))
        case .array(let array):
            return array.contains(where: hasPrivilegedAction(in:))
        default:
            return false
        }
    }

    /// Creates a chat-scoped live reference from an eligible widget payload, or returns `nil` when
    /// the widget is not pinnable (such as an approval or decision widget) or scope ids are empty.
    ///
    /// Private widgets never persist their title in plaintext (`docs/widgets.md` §8).
    public static func make(
        from payload: WidgetPayload,
        gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        turnID: String,
        sourceKind: SourceKind = .turn,
        sourceLabel: String,
        now: Date = .now
    ) -> PinnedWidgetRef? {
        guard canPin(payload), !chatID.isEmpty, !turnID.isEmpty, !payload.id.isEmpty else { return nil }
        let isPrivate = WidgetPrivacy.isPrivate(payload.json)
        return PinnedWidgetRef(
            gatewayID: gatewayID,
            profileID: profileID,
            chatID: chatID,
            turnID: turnID,
            widgetID: payload.id,
            savedRevision: payload.rev,
            savedAt: now,
            lastCheckedAt: now,
            latestRevision: payload.rev,
            sourceKind: sourceKind,
            sourceLabel: sourceLabel,
            title: isPrivate ? "" : payload.title,
            isPrivate: isPrivate,
            expiresAt: WidgetClock.date(payload.envelope.expiresAt)
        )
    }

    // MARK: - Revision tracking and state evaluation

    /// Records a revision verification without downgrading an already-observed newer revision.
    public func recordingCheck(latestRevision: Int?, checkedAt: Date) -> PinnedWidgetRef {
        var updated = self
        updated.lastCheckedAt = checkedAt
        if let latestRevision {
            let floor = max(savedRevision, self.latestRevision ?? savedRevision)
            updated.latestRevision = max(floor, max(1, latestRevision))
        }
        return updated
    }

    /// Reconciles non-secret reference metadata (revision, privacy flag, expiry) against a live
    /// verified payload while preserving `savedRevision` so update badges stay explicit.
    ///
    /// Ignores payloads for a different widget, ineligible payloads (such as approvals or decisions),
    /// and out-of-order older revisions so stale responses never downgrade privacy, restore redacted
    /// titles, or clobber expiry metadata.
    public func reconciling(with payload: WidgetPayload, checkedAt: Date) -> PinnedWidgetRef {
        guard payload.id == widgetID else { return self }
        guard Self.canPin(payload) else { return self }
        let currentFloor = max(savedRevision, latestRevision ?? savedRevision)
        guard payload.rev >= currentFloor else { return self }

        var updated = recordingCheck(latestRevision: payload.rev, checkedAt: checkedAt)
        let nowPrivate = WidgetPrivacy.isPrivate(payload.json)
        let effectivePrivate = payload.rev == currentFloor ? (isPrivate || nowPrivate) : nowPrivate
        updated.isPrivate = effectivePrivate
        updated.title = effectivePrivate ? "" : payload.title
        updated.expiresAt = WidgetClock.date(payload.envelope.expiresAt)
        return updated
    }

    /// Evaluates the honest live or unavailable state for this pin without re-executing tools or
    /// rendering stale payloads as fresh.
    ///
    /// Precedence:
    /// 1. Access removed (`!hasAccess`): always wins, even offline or cached.
    /// 2. Source missing (`sourceExists == false`, online without a live revision, or payload became
    ///    ineligible such as an approval).
    /// 3. Expired (explicit `isExpired` or `now >= expiresAt`).
    /// 4. Private (`isPrivate` on either the reference or live payload): always masked in Pins.
    /// 5. Offline (`!isOnline`): never falls back to rendering cached/stale payloads as live.
    /// 6. Updated (`verifiedRevision > savedRevision`).
    /// 7. Live (`verifiedRevision <= savedRevision`).
    public func evaluateState(_ check: PinnedWidgetCheck) -> PinnedWidgetState {
        guard check.hasAccess else { return .accessRemoved }

        if check.sourceExists == false { return .sourceMissing }
        let payloadMismatch = check.payloadWidgetID.map { $0 != widgetID } ?? false
        if payloadMismatch {
            if check.isOnline { return .sourceMissing }
            if let expiresAt, check.now >= expiresAt { return .expired(at: expiresAt) }
            if isPrivate { return .privateContent }
            return .offline(lastCheckedAt: lastCheckedAt)
        }
        if !check.isEligible { return .sourceMissing }
        if check.isOnline && check.liveRevision == nil { return .sourceMissing }

        let effectiveExpiresAt = check.expiresAt ?? expiresAt
        if check.isExpired {
            return .expired(at: effectiveExpiresAt)
        }
        if let effectiveExpiresAt, check.now >= effectiveExpiresAt {
            return .expired(at: effectiveExpiresAt)
        }

        if isPrivate || check.isPrivate {
            return .privateContent
        }

        guard check.isOnline else {
            return .offline(lastCheckedAt: lastCheckedAt)
        }

        let observedRevision = max(1, check.liveRevision ?? savedRevision)
        let currentRevision = max(observedRevision, latestRevision ?? observedRevision)
        if currentRevision > savedRevision {
            return .updated(savedRevision: savedRevision, latestRevision: currentRevision)
        }
        return .live(revision: savedRevision)
    }

    // MARK: - Source return validation

    /// Verifies that Jump to Source targets the exact active gateway, profile, chat, and turn,
    /// and that the pin's state permits returning to source. Never jumps across chats or gateways.
    public func validateSourceReturn(
        inGateway gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        availableTurnIDs: Set<String>,
        state: PinnedWidgetState? = nil
    ) -> PinnedSourceReturnValidation {
        guard self.gatewayID == gatewayID else { return .gatewayMismatch }
        guard canonicalProfileID == Self.canonicalProfileID(profileID) else { return .profileMismatch }
        guard self.chatID == chatID else { return .chatMismatch }
        if let state, !state.allowsSourceReturn {
            return .unavailable(state)
        }
        guard !turnID.isEmpty, availableTurnIDs.contains(turnID) else { return .turnMissing }
        return .valid(sourceReturnTarget)
    }

    /// Returns the validated `PinnedSourceReturnTarget` when navigation is allowed in the active
    /// chat, or `nil` when scope or availability forbids it.
    public func sourceReturnTarget(
        inGateway gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        availableTurnIDs: Set<String>,
        state: PinnedWidgetState? = nil
    ) -> PinnedSourceReturnTarget? {
        if case .valid(let target) = validateSourceReturn(
            inGateway: gatewayID,
            profileID: profileID,
            chatID: chatID,
            availableTurnIDs: availableTurnIDs,
            state: state
        ) {
            return target
        }
        return nil
    }
}

// MARK: - State

/// Freshness, revision, and explicit unavailable states for a chat-scoped Pin
/// (`docs/widgets.md`, `docs/inspector.md`).
public enum PinnedWidgetState: Hashable, Sendable {
    /// Verified live at the same revision that was pinned (`Live · rev 1`).
    case live(revision: Int)
    /// Verified live at a newer revision than was pinned (`Saved · Updated (rev 2)`).
    case updated(savedRevision: Int, latestRevision: Int)
    /// Gateway unreachable; cannot verify latest revision (`Offline`, offers Retry).
    case offline(lastCheckedAt: Date?)
    /// Private widget content hidden in Pins (`Private`, offers Open in source chat).
    case privateContent
    /// Original turn or widget was deleted (`Source missing`, offers Unpin).
    case sourceMissing
    /// Revision window closed and not refreshed (`Pin expired`, offers Unpin).
    case expired(at: Date?)
    /// Gateway, profile, or chat access is no longer valid (`Access removed`, offers Unpin).
    case accessRemoved

    /// Recovery action offered on an unavailable pin row.
    public enum RecoveryAction: String, Hashable, Sendable, CaseIterable {
        case retry
        case openSource
        case unpin

        public var label: String {
            switch self {
            case .retry: String(localized: "Retry")
            case .openSource: String(localized: "Open")
            case .unpin: String(localized: "Unpin")
            }
        }
    }

    /// Semantic surface/badge tone for a pin card or strip chip.
    public enum Tone: String, Hashable, Sendable, CaseIterable {
        case live
        case updated
        case caution
        case neutral
    }

    /// Whether the pin is verified live (either unchanged or updated).
    public var isAvailable: Bool {
        switch self {
        case .live, .updated: true
        case .offline, .privateContent, .sourceMissing, .expired, .accessRemoved: false
        }
    }

    public var isUnavailable: Bool { !isAvailable }

    /// Whether live widget content may be drawn inside Pins. Unavailable states always return
    /// `false` so stale or hidden data never renders as fresh.
    public var showsLiveContent: Bool { isAvailable }

    /// Whether tapping Jump to Source / Open can scroll to the source turn in the owning chat.
    public var allowsSourceReturn: Bool {
        switch self {
        case .live, .updated, .privateContent: true
        case .offline, .sourceMissing, .expired, .accessRemoved: false
        }
    }

    public var isUpdated: Bool {
        if case .updated = self { true } else { false }
    }

    public var tone: Tone {
        switch self {
        case .live: .live
        case .updated: .updated
        case .offline, .expired: .caution
        case .privateContent, .sourceMissing, .accessRemoved: .neutral
        }
    }

    /// Full badge text for Inspector cards and return highlights.
    public var badgeText: String {
        switch self {
        case .live(let revision):
            String(localized: "Live · rev \(revision)")
        case .updated(_, let latestRevision):
            String(localized: "Saved · Updated (rev \(latestRevision))")
        case .offline:
            String(localized: "Offline")
        case .privateContent:
            String(localized: "Private")
        case .sourceMissing:
            String(localized: "Source missing")
        case .expired:
            String(localized: "Pin expired")
        case .accessRemoved:
            String(localized: "Access removed")
        }
    }

    /// Compact status label for floating `pinStrip` chips.
    public var compactStatusText: String {
        switch self {
        case .live: String(localized: "Live")
        case .updated: String(localized: "Updated")
        case .offline: String(localized: "Offline")
        case .privateContent: String(localized: "Private")
        case .sourceMissing: String(localized: "Missing")
        case .expired: String(localized: "Expired")
        case .accessRemoved: String(localized: "No access")
        }
    }

    /// SF Symbol name for unavailable pin rows.
    public var unavailableSymbol: String? {
        switch self {
        case .live, .updated: nil
        case .offline: "wifi.slash"
        case .privateContent: "lock.fill"
        case .sourceMissing: "questionmark.circle"
        case .expired: "clock.badge.exclamationmark"
        case .accessRemoved: "hand.raised"
        }
    }

    /// Headline for an unavailable pin row.
    public var unavailableTitle: String? {
        switch self {
        case .live, .updated: nil
        case .offline: String(localized: "Offline")
        case .privateContent: String(localized: "Private result hidden")
        case .sourceMissing: String(localized: "Source missing")
        case .expired: String(localized: "Pin expired")
        case .accessRemoved: String(localized: "Access removed")
        }
    }

    /// Explanatory subtitle for an unavailable pin row.
    public var unavailableDetail: String? {
        switch self {
        case .live, .updated: nil
        case .offline: String(localized: "Can't verify latest revision")
        case .privateContent: String(localized: "Open in source chat to view private data")
        case .sourceMissing: String(localized: "The original turn or widget was deleted")
        case .expired: String(localized: "Revision window closed · Not refreshed")
        case .accessRemoved: String(localized: "Gateway profile no longer grants access")
        }
    }

    public var recoveryAction: RecoveryAction? {
        switch self {
        case .live, .updated: nil
        case .offline: .retry
        case .privateContent: .openSource
        case .sourceMissing, .expired, .accessRemoved: .unpin
        }
    }

    public var recoveryActionLabel: String? {
        recoveryAction?.label
    }
}

// MARK: - Live check input

/// Supplied live verification facts used by `PinnedWidgetRef.evaluateState(_:)`.
/// Built from already-loaded gateway/chat state; never re-executes tools or asks for new
/// device permissions.
public struct PinnedWidgetCheck: Hashable, Sendable {
    public var hasAccess: Bool
    public var isOnline: Bool
    public var sourceExists: Bool?
    public var payloadWidgetID: String?
    public var liveRevision: Int?
    public var isPrivate: Bool
    public var expiresAt: Date?
    public var isExpired: Bool
    public var isEligible: Bool
    public var now: Date

    public init(
        hasAccess: Bool = true,
        isOnline: Bool = true,
        sourceExists: Bool? = nil,
        payloadWidgetID: String? = nil,
        liveRevision: Int? = nil,
        isPrivate: Bool = false,
        expiresAt: Date? = nil,
        isExpired: Bool = false,
        isEligible: Bool = true,
        now: Date = .now
    ) {
        self.hasAccess = hasAccess
        self.isOnline = isOnline
        self.sourceExists = sourceExists
        self.payloadWidgetID = payloadWidgetID
        self.liveRevision = liveRevision
        self.isPrivate = isPrivate
        self.expiresAt = expiresAt
        self.isExpired = isExpired
        self.isEligible = isEligible
        self.now = now
    }

    /// Builds a check input directly from a live `WidgetPayload` (when present) and connectivity/access
    /// flags. Passing a cached payload while `isOnline == false` still yields `.offline`, never `.live`.
    public static func from(
        payload: WidgetPayload?,
        hasAccess: Bool = true,
        isOnline: Bool = true,
        sourceExists: Bool? = nil,
        now: Date = .now
    ) -> PinnedWidgetCheck {
        guard let payload else {
            return PinnedWidgetCheck(
                hasAccess: hasAccess,
                isOnline: isOnline,
                sourceExists: sourceExists,
                payloadWidgetID: nil,
                liveRevision: nil,
                isPrivate: false,
                expiresAt: nil,
                isExpired: false,
                isEligible: true,
                now: now
            )
        }
        let expiresAt = WidgetClock.date(payload.envelope.expiresAt)
        let isExpired = payload.envelope.resolution?.state == .expired
            || (expiresAt.map { now >= $0 } ?? false)
        let isPrivate = WidgetPrivacy.isPrivate(payload.json)
        return PinnedWidgetCheck(
            hasAccess: hasAccess,
            isOnline: isOnline,
            sourceExists: sourceExists,
            payloadWidgetID: payload.id,
            liveRevision: payload.rev,
            isPrivate: isPrivate,
            expiresAt: expiresAt,
            isExpired: isExpired,
            isEligible: PinnedWidgetRef.canPin(payload),
            now: now
        )
    }
}

// MARK: - Source return target

/// Validated Jump to Source destination for scroll-and-highlight return inside the owning chat.
public struct PinnedSourceReturnTarget: Hashable, Codable, Sendable {
    public var gatewayID: UUID
    public var profileID: String?
    public var chatID: String
    public var turnID: String
    public var widgetID: String
    public var sourceKind: PinnedWidgetRef.SourceKind
    public var sourceLabel: String

    public init(
        gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        turnID: String,
        widgetID: String,
        sourceKind: PinnedWidgetRef.SourceKind = .turn,
        sourceLabel: String
    ) {
        self.gatewayID = gatewayID
        self.profileID = profileID
        self.chatID = chatID
        self.turnID = turnID
        self.widgetID = widgetID
        self.sourceKind = sourceKind
        self.sourceLabel = sourceLabel
    }

    public var canonicalProfileID: String {
        PinnedWidgetRef.canonicalProfileID(profileID)
    }

    /// Returns `true` only when gateway, canonical profile, chat, and turn all match exactly.
    public func matches(
        gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        turnID: String
    ) -> Bool {
        self.gatewayID == gatewayID
            && canonicalProfileID == PinnedWidgetRef.canonicalProfileID(profileID)
            && self.chatID == chatID
            && !self.turnID.isEmpty
            && self.turnID == turnID
    }

    /// Returns `true` only when gateway, canonical profile, and chat match and `turnID` is present
    /// in the active chat's transcript.
    public func matches(
        gatewayID: UUID,
        profileID: String? = nil,
        chatID: String,
        availableTurnIDs: Set<String>
    ) -> Bool {
        self.gatewayID == gatewayID
            && canonicalProfileID == PinnedWidgetRef.canonicalProfileID(profileID)
            && self.chatID == chatID
            && !turnID.isEmpty
            && availableTurnIDs.contains(turnID)
    }
}

/// Outcome of validating a Jump to Source request against the currently open chat.
public enum PinnedSourceReturnValidation: Hashable, Sendable {
    case valid(PinnedSourceReturnTarget)
    case gatewayMismatch
    case profileMismatch
    case chatMismatch
    case turnMissing
    case unavailable(PinnedWidgetState)
}

// MARK: - Scope-isolated collection helpers

public extension Array where Element == PinnedWidgetRef {
    /// Returns only the pins belonging to the exact gateway, profile, and chat.
    func scoped(gatewayID: UUID, profileID: String? = nil, chatID: String) -> [PinnedWidgetRef] {
        filter { $0.matchesScope(gatewayID: gatewayID, profileID: profileID, chatID: chatID) }
    }

    /// Returns only the pins belonging to the exact gateway and profile.
    func scoped(gatewayID: UUID, profileID: String?) -> [PinnedWidgetRef] {
        filter { $0.matchesProfile(gatewayID: gatewayID, profileID: profileID) }
    }

    /// Returns only the pins belonging to the given gateway.
    func scoped(gatewayID: UUID) -> [PinnedWidgetRef] {
        filter { $0.matchesGateway(gatewayID) }
    }

    /// Inserts `ref` or updates an existing pin with the exact same `Key` in place. Matching
    /// `widgetID` + `chatID` on a different gateway or profile stays isolated and never collides.
    func pinning(_ ref: PinnedWidgetRef) -> [PinnedWidgetRef] {
        var result = self
        if let index = result.firstIndex(where: { $0.key == ref.key }) {
            result[index] = ref
        } else {
            result.append(ref)
        }
        return result
    }

    /// Removes the pin matching the exact `Key`.
    func unpinning(_ key: PinnedWidgetRef.Key) -> [PinnedWidgetRef] {
        filter { $0.key != key }
    }

    /// Removes every pin belonging to `gatewayID`, leaving other gateways untouched.
    func purging(gatewayID: UUID) -> [PinnedWidgetRef] {
        filter { !$0.matchesGateway(gatewayID) }
    }

    /// Removes every pin belonging to `(gatewayID, profileID)`, leaving other profiles and
    /// gateways untouched.
    func purging(gatewayID: UUID, profileID: String?) -> [PinnedWidgetRef] {
        filter { !$0.matchesProfile(gatewayID: gatewayID, profileID: profileID) }
    }

    /// Removes every pin matching `chatID`.
    func purging(chatID: String) -> [PinnedWidgetRef] {
        filter { $0.chatID != chatID }
    }

    /// Removes pins matching `chatID` on `gatewayID` across profiles, leaving other gateways untouched.
    func purging(gatewayID: UUID, chatID: String) -> [PinnedWidgetRef] {
        filter { !($0.gatewayID == gatewayID && $0.chatID == chatID) }
    }

    /// Removes pins matching the exact `(gatewayID, profileID, chatID)`, leaving all other scopes untouched.
    func purging(gatewayID: UUID, profileID: String?, chatID: String) -> [PinnedWidgetRef] {
        filter { !$0.matchesScope(gatewayID: gatewayID, profileID: profileID, chatID: chatID) }
    }
}
