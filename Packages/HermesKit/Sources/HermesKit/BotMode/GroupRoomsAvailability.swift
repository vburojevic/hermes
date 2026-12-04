import Foundation

/// Whether a gateway runs group chats, and what each roster poll reads for them
/// (`docs/bots-groups-skills.md` §2).
public struct GroupRoomsAvailability: Equatable, Sendable {
    /// `groups.capabilities.driver` as the gateway last answered it; nil until it has.
    public private(set) var driver: Bool?
    /// Ask `groups.capabilities` on the next refresh.
    public private(set) var asksCapabilities = true

    public init() {}

    /// The gateway runs rooms.
    public var isAvailable: Bool { driver == true }

    /// Read `groups.list` on this refresh.
    public var readsList: Bool { driver != false }

    /// The gateway's Hermes has no `groups.*` methods: it answered -32601 "unknown method".
    public private(set) var hermesMissing = false

    /// What `groups.capabilities` answered. An older Hermes's "unknown method" is an answer: no
    /// rooms, asked again only when Bot Mode connects again. Any other failure is no answer: the
    /// last one stands and the gateway is asked again on the next refresh, so a busy gateway never
    /// reads as one without group chats.
    public mutating func capabilitiesRead(_ read: Result<JSONValue, any Error>) {
        switch read {
        case .success(let answer):
            driver = answer["driver"]?.boolValue ?? false
            hermesMissing = false
        case .failure(let error) where HermesVersionGap.isMissing(error):
            driver = false
            hermesMissing = true
        case .failure:
            return
        }
        asksCapabilities = false
    }

    /// Bot Mode connected again: the room service may have started or stopped meanwhile.
    public mutating func connected() {
        asksCapabilities = true
    }

    /// The rooms to show after a refresh, given what `groups.list` answered (nil when it failed or
    /// wasn't read): none on a gateway without rooms, and the ones already shown when the read
    /// failed.
    public func rooms(shown: [GroupRoom], listed: [GroupRoom]?) -> [GroupRoom] {
        driver == false ? [] : listed ?? shown
    }
}
