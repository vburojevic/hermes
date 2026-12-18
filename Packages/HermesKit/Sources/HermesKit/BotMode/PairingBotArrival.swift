import Foundation

/// Resolves the first-pairing Bot arrival presentation (`docs/onboarding.md`)
/// and tracks which gateways have already celebrated or been skipped so reconnects, scene
/// foregrounding, and roster refreshes never replay it.
///
/// The presentation always targets real visible roster tiles and flat `BotFace` views:
/// - Single visible Bot: highlights that real tile (`1.5 pt` ink outline) with one subtle aura
///   pulse and one success haptic when motion is allowed, or a static success sentence with a
///   focused primary action under Reduce Motion / Low Power Mode.
/// - Single offscreen Bot: shows a named destination banner (`Show <Bot>`) rather than a dummy
///   cell.
/// - Multiple Bots: highlights real visible tiles with zero per-row shaders and reports offscreen
///   Bots for a named jump when needed.
/// - Zero Bots: shows an honest gateway-only confirmation without fabricating a Bot tile.
/// - Connection failure: surfaces the error with retry without playing a fake arrival or
///   consuming the gateway's first-pairing arrival.
public struct PairingBotArrival: Equatable, Sendable {
    /// UserDefaults key for persisting consumed gateway UUID strings across launches.
    public static let consumedGatewaysKey = "pairing.arrival.consumedGateways"

    /// Fallback wording when a connection failure arrives with an empty message.
    public static let fallbackFailureMessage = "Couldn't connect to the gateway."

    /// A discovered Bot participating in a pairing arrival.
    public struct Bot: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let handle: String

        public init(id: String, name: String, handle: String) {
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            let strippedHandle = handle
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .drop(while: { $0 == "@" })
            let normalizedHandle = strippedHandle.isEmpty ? cleanID : String(strippedHandle)
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.id = cleanID
            self.name = cleanName.isEmpty ? normalizedHandle : cleanName
            self.handle = normalizedHandle
        }

        public init(_ profile: BotProfile) {
            self.init(id: profile.id, name: profile.title, handle: profile.handle)
        }
    }

    /// Structured inputs describing a pairing moment, roster viewport, and motion settings.
    public struct Input: Equatable, Sendable {
        public var gatewayID: UUID
        public var isFirstPairing: Bool
        public var discoveredBots: [Bot]
        public var visibleBotIDs: Set<String>
        public var reduceMotion: Bool
        public var lowPowerMode: Bool
        public var pausesDecorativeMotion: Bool
        public var userSkipped: Bool
        public var connectionError: String?

        public init(
            gatewayID: UUID,
            isFirstPairing: Bool,
            discoveredBots: [Bot] = [],
            visibleBotIDs: Set<String> = [],
            reduceMotion: Bool = false,
            lowPowerMode: Bool = false,
            pausesDecorativeMotion: Bool = false,
            userSkipped: Bool = false,
            connectionError: String? = nil
        ) {
            self.gatewayID = gatewayID
            self.isFirstPairing = isFirstPairing
            self.discoveredBots = discoveredBots
            self.visibleBotIDs = visibleBotIDs
            self.reduceMotion = reduceMotion
            self.lowPowerMode = lowPowerMode
            self.pausesDecorativeMotion = pausesDecorativeMotion
            self.userSkipped = userSkipped
            self.connectionError = connectionError
        }

        /// Whether arrival encore motion (aura pulse, transitions, and haptic flourish) is allowed.
        public var allowsMotion: Bool {
            !reduceMotion && !lowPowerMode && !pausesDecorativeMotion
        }
    }

    /// How a celebratory arrival presents and whether its one-shot encore effects fire.
    ///
    /// Separating accessibility mode (`.static` vs normal motion) from one-shot encore playback
    /// (`.encore` vs `.settled`) guarantees that scrolling the roster or tapping `Show` on a
    /// normal-motion device disarms aura/haptic replay without switching the arrival into the
    /// Reduce Motion / Low Power static presentation.
    public enum MotionStyle: Hashable, Sendable {
        /// Normal-motion initial arrival: plays one-shot encore feedback (one success haptic,
        /// plus the single subtle aura pulse on `.singleVisible`).
        case encore
        /// Normal-motion settled arrival (after a viewport update or once the one-shot encore
        /// finishes): stays on the normal arrival surface without replaying aura or haptic.
        case settled
        /// Reduce Motion, Low Power Mode, or paused decorative motion: static success sentence
        /// and focused primary action with zero encore motion or haptic.
        case `static`

        /// Disarms one-shot encore effects while preserving whether the device is in static
        /// (Reduce Motion / Low Power) or normal-motion mode.
        public var settled: MotionStyle {
            switch self {
            case .encore, .settled:
                .settled
            case .static:
                .static
            }
        }
    }

    /// The exact presentation outcome for a pairing arrival evaluation.
    public enum Outcome: Hashable, Sendable {
        /// Reconnect, already-celebrated gateway, or skipped/immediate re-entry (0 ms).
        case none
        /// Pairing failed: preserve retry without implying partial or fake arrival.
        case failure(message: String)
        /// Connected to a gateway with zero discovered Bots (Bot Mode off or empty roster).
        case gatewayOnly(motion: MotionStyle)
        /// One newly paired Bot whose real tile is visible in the roster viewport.
        case singleVisible(bot: Bot, motion: MotionStyle)
        /// One newly paired Bot whose tile sits offscreen: named destination banner, never a dummy cell.
        case offscreenBanner(bot: Bot, motion: MotionStyle)
        /// Two or more newly paired Bots: highlights real visible tiles cleanly without per-row shaders.
        case multiBots(bots: [Bot], visibleIDs: [String], motion: MotionStyle)

        /// Motion and encore mode for celebratory outcomes, or `nil` for `.none` and `.failure`.
        public var motionStyle: MotionStyle? {
            switch self {
            case .none, .failure:
                nil
            case .gatewayOnly(let motion),
                 .singleVisible(_, let motion),
                 .offscreenBanner(_, let motion),
                 .multiBots(_, _, let motion):
                motion
            }
        }

        /// Opens chat or roster immediately at 0 ms with no arrival overlay.
        public var opensImmediately: Bool { self == .none }

        /// Whether this outcome uses normal-motion presentation (false under Reduce Motion,
        /// Low Power Mode, paused decorative motion, `.none`, or `.failure`).
        public var isAnimated: Bool {
            switch motionStyle {
            case .encore, .settled:
                true
            case .static, nil:
                false
            }
        }

        /// Whether this outcome renders the static success sentence with a focused primary action
        /// (Reduce Motion, Low Power Mode, or paused decorative motion).
        public var usesStaticPresentation: Bool {
            motionStyle == .static
        }

        /// Whether this outcome should fire one-shot initial arrival encore feedback.
        public var playsEncore: Bool {
            motionStyle == .encore
        }

        /// One subtle aura pulse behind the single newly paired visible Bot only; never per row
        /// and never replayed after viewport updates or settling.
        public var showsAuraPulse: Bool {
            if case .singleVisible(_, motion: .encore) = self { return true }
            return false
        }

        /// One success haptic on initial normal-motion first-pairing arrival; never on failure,
        /// reconnect, skip, viewport scroll/Show updates, or static Reduce Motion / Low Power
        /// presentation.
        public var playsSuccessHaptic: Bool {
            playsEncore
        }

        /// Real visible roster tile IDs to outline with `1.5 pt` ink. Never includes offscreen
        /// or synthetic IDs.
        public var highlightedBotIDs: Set<String> {
            switch self {
            case .singleVisible(let bot, _):
                [bot.id]
            case .multiBots(_, let visibleIDs, _):
                Set(visibleIDs)
            case .none, .failure, .gatewayOnly, .offscreenBanner:
                []
            }
        }

        /// Discovered Bots outside the current roster viewport.
        public var offscreenBots: [Bot] {
            switch self {
            case .offscreenBanner(let bot, _):
                return [bot]
            case .multiBots(let bots, let visibleIDs, _):
                let visible = Set(visibleIDs)
                return bots.filter { !visible.contains($0.id) }
            case .none, .failure, .gatewayOnly, .singleVisible:
                return []
            }
        }

        /// First offscreen Bot for a named destination jump (`Show <Bot>`), when any sits below
        /// or above the current viewport.
        public var offscreenJumpTarget: Bot? {
            offscreenBots.first
        }

        /// Every discovered Bot ID in roster order.
        public var botIDs: [String] {
            switch self {
            case .singleVisible(let bot, _), .offscreenBanner(let bot, _):
                [bot.id]
            case .multiBots(let bots, _, _):
                bots.map(\.id)
            case .none, .failure, .gatewayOnly:
                []
            }
        }

        /// Whether this outcome celebrates a successful pairing (not `.none` or `.failure`).
        public var isCelebratory: Bool {
            switch self {
            case .gatewayOnly, .singleVisible, .offscreenBanner, .multiBots:
                true
            case .none, .failure:
                false
            }
        }
    }

    /// Gateways whose first-pairing arrival has already played, been skipped, or belonged to an
    /// already-paired connection.
    public private(set) var consumedGateways: Set<UUID>

    /// The gateway currently owning `activeOutcome`, if any.
    public private(set) var activeGatewayID: UUID?

    /// The arrival outcome currently on screen, or `.none` once dismissed or skipped.
    public private(set) var activeOutcome: Outcome = .none

    public init(consumedGateways: Set<UUID> = []) {
        self.consumedGateways = consumedGateways
    }

    /// Restores consumption state from persisted UUID strings, ignoring invalid entries.
    public init(consumedGatewayIDStrings: [String]) {
        self.consumedGateways = Set(consumedGatewayIDStrings.compactMap(UUID.init(uuidString:)))
    }

    /// Deterministic sorted UUID strings for persistence in `UserDefaults`.
    public var consumedGatewayIDStrings: [String] {
        consumedGateways.map(\.uuidString).sorted()
    }

    /// Whether this gateway's arrival has already been consumed and must never replay.
    public func hasConsumed(_ gatewayID: UUID) -> Bool {
        consumedGateways.contains(gatewayID)
    }

    /// Pure stateless decision: resolves the presentation outcome from `input` and
    /// the set of already-consumed gateways.
    public static func resolve(_ input: Input, consumedGateways: Set<UUID> = []) -> Outcome {
        guard input.isFirstPairing else { return .none }
        guard !consumedGateways.contains(input.gatewayID) else { return .none }
        guard !input.userSkipped else { return .none }

        if let rawError = input.connectionError {
            let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(message: trimmed.isEmpty ? fallbackFailureMessage : trimmed)
        }

        let bots = normalize(input.discoveredBots)
        let motion: MotionStyle = input.allowsMotion ? .encore : .static

        switch bots.count {
        case 0:
            return .gatewayOnly(motion: motion)
        case 1:
            let bot = bots[0]
            if input.visibleBotIDs.contains(bot.id) {
                return .singleVisible(bot: bot, motion: motion)
            }
            return .offscreenBanner(bot: bot, motion: motion)
        default:
            let visibleIDs = bots.map(\.id).filter { input.visibleBotIDs.contains($0) }
            return .multiBots(bots: bots, visibleIDs: visibleIDs, motion: motion)
        }
    }

    /// Evaluates `input` and updates consumption and active presentation state.
    ///
    /// - Reconnects and already-consumed gateways always return `.none` without replaying.
    /// - Skipping immediately returns `.none` (`0 ms`), clears any active card for that gateway,
    ///   and consumes the gateway so later roster refreshes or foregrounding cannot trigger it.
    /// - Connection failures return `.failure` without consuming the gateway, so a retry that
    ///   succeeds still plays the first-pairing arrival.
    /// - Celebratory outcomes consume the gateway immediately so scene foregrounding, reconnects,
    ///   and roster refreshes cannot replay the encore.
    @discardableResult
    public mutating func present(_ input: Input) -> Outcome {
        if input.userSkipped {
            consumedGateways.insert(input.gatewayID)
            if activeGatewayID == input.gatewayID {
                activeGatewayID = nil
                activeOutcome = .none
            }
            return .none
        }

        if !input.isFirstPairing {
            consumedGateways.insert(input.gatewayID)
            if activeGatewayID == input.gatewayID {
                activeGatewayID = nil
                activeOutcome = .none
            }
            return .none
        }

        guard !consumedGateways.contains(input.gatewayID) else {
            return .none
        }

        let outcome = Self.resolve(input, consumedGateways: consumedGateways)
        switch outcome {
        case .none:
            return .none
        case .failure:
            activeGatewayID = input.gatewayID
            activeOutcome = outcome
            return outcome
        case .gatewayOnly, .singleVisible, .offscreenBanner, .multiBots:
            consumedGateways.insert(input.gatewayID)
            activeGatewayID = input.gatewayID
            activeOutcome = outcome
            return outcome
        }
    }

    /// Records an immediate skip or direct chat re-entry (`0 ms`) for `gatewayID`.
    public mutating func skip(gatewayID: UUID) {
        consumedGateways.insert(gatewayID)
        if activeGatewayID == gatewayID {
            activeGatewayID = nil
            activeOutcome = .none
        }
    }

    /// Dismisses the currently active arrival card or banner. Celebratory arrivals remain
    /// consumed; dismissing a failure leaves the gateway eligible on retry.
    public mutating func dismiss() {
        if let id = activeGatewayID, activeOutcome.isCelebratory {
            consumedGateways.insert(id)
        }
        activeGatewayID = nil
        activeOutcome = .none
    }

    /// Marks one or more already-paired gateways as consumed so they never play an arrival encore.
    public mutating func markConsumed(_ gatewayID: UUID) {
        consumedGateways.insert(gatewayID)
    }

    public mutating func markConsumed(_ gatewayIDs: some Sequence<UUID>) {
        consumedGateways.formUnion(gatewayIDs)
    }

    /// Updates viewport visibility for an already-active Bot arrival (for example after tapping
    /// `Show` on an offscreen banner or scrolling the roster) without ever replaying encore motion
    /// or haptics and without flipping normal-motion arrivals into static Reduce Motion mode.
    public mutating func updateVisibleBots(_ visibleBotIDs: Set<String>, for gatewayID: UUID? = nil) {
        if let gatewayID, activeGatewayID != gatewayID { return }
        switch activeOutcome {
        case .singleVisible(let bot, let motion):
            if !visibleBotIDs.contains(bot.id) {
                activeOutcome = .offscreenBanner(bot: bot, motion: motion.settled)
            }
        case .offscreenBanner(let bot, let motion):
            if visibleBotIDs.contains(bot.id) {
                activeOutcome = .singleVisible(bot: bot, motion: motion.settled)
            }
        case .multiBots(let bots, let currentVisibleIDs, let motion):
            let visibleIDs = bots.map(\.id).filter { visibleBotIDs.contains($0) }
            if visibleIDs != currentVisibleIDs {
                activeOutcome = .multiBots(bots: bots, visibleIDs: visibleIDs, motion: motion.settled)
            }
        case .none, .failure, .gatewayOnly:
            break
        }
    }

    /// Marks the one-shot encore flourish as finished on the active arrival without changing its
    /// visibility or accessibility mode.
    public mutating func settleEncore() {
        switch activeOutcome {
        case .gatewayOnly(let motion):
            activeOutcome = .gatewayOnly(motion: motion.settled)
        case .singleVisible(let bot, let motion):
            activeOutcome = .singleVisible(bot: bot, motion: motion.settled)
        case .offscreenBanner(let bot, let motion):
            activeOutcome = .offscreenBanner(bot: bot, motion: motion.settled)
        case .multiBots(let bots, let visibleIDs, let motion):
            activeOutcome = .multiBots(bots: bots, visibleIDs: visibleIDs, motion: motion.settled)
        case .none, .failure:
            break
        }
    }

    /// Removes a deleted gateway from the consumed set and clears any active presentation for it.
    public mutating func forget(gatewayID: UUID) {
        consumedGateways.remove(gatewayID)
        if activeGatewayID == gatewayID {
            activeGatewayID = nil
            activeOutcome = .none
        }
    }

    private static func normalize(_ bots: [Bot]) -> [Bot] {
        var seen: Set<String> = []
        var result: [Bot] = []
        result.reserveCapacity(bots.count)
        for bot in bots {
            guard !bot.id.isEmpty, seen.insert(bot.id).inserted else { continue }
            result.append(bot)
        }
        return result
    }
}
