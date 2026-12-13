import Foundation

/// The Skills page's list (`docs/bots-groups-skills.md` §3). It is read once per gateway address and
/// kept with the window's workspace, so Skills opened again shows its list at once instead of asking
/// the gateway each time the page appears.
public struct SkillCatalog: Sendable, Equatable {
    /// Skills of one category, sorted by name.
    public struct Group: Sendable, Equatable, Identifiable {
        public var title: String
        public var skills: [Skill]
        public var id: String { title }
    }

    public private(set) var skills: [Skill] = []
    /// The list came from Bot Mode's `/api/skills`, so it has the skills that are off and each
    /// one's switch works. The gateway's `/v1/skills` lists only the ones that are on.
    public private(set) var canToggle = false
    /// The last switch that didn't save, until another change or Try Again.
    public private(set) var toggleFailure: ToggleFailure?
    /// Why the last read failed, while nothing newer has arrived: its `skill.list` row
    /// (`docs/errors.md` §14.4) and where it happened.
    public private(set) var failure: Failure?
    /// The gateway address the list was read from; nil until the first answer.
    private var source: URL?
    /// A turn wrote a skill since the list was read.
    private var isStale = false

    public init() {}

    /// Whether Skills asks the gateway: once per address, and again after a read that failed or a
    /// turn that wrote a skill. While the gateway is offline it waits until it comes online.
    public func needsLoad(from address: URL, isOnline: Bool) -> Bool {
        isOnline && (source != address || failure != nil || isStale)
    }

    /// Nothing has been read from this address yet: the page shows placeholders, not an empty list.
    public func isWaiting(for address: URL) -> Bool {
        source != address
    }

    public mutating func received(_ skills: [Skill], from address: URL, canToggle: Bool = false) {
        self.skills = skills
        self.canToggle = canToggle
        failure = nil
        toggleFailure = nil
        source = address
        isStale = false
    }

    /// A turn wrote a skill: the next open reads the list again, showing the one it has meanwhile.
    public mutating func markStale() {
        isStale = true
    }

    /// A failed read keeps a list already read from the same address, and drops one from another.
    public mutating func failed(_ problem: Problem, in context: Problem.Context, from address: URL) {
        if source != address {
            skills = []
            canToggle = false
        }
        failure = Failure(problem: problem, context: context)
        source = address
    }

    // MARK: Turning skills on and off

    /// A switch that didn't save: the skill, what the person asked for, and why.
    public struct ToggleFailure: Sendable, Equatable {
        public let skill: String
        public let enabled: Bool
        public let problem: Problem
        public let context: Problem.Context
    }

    /// Flips a skill's switch before Hermes answers, so it moves under the finger. False when
    /// there's nothing to send: no switches on this list, no such skill, or it's already so.
    public mutating func setEnabled(_ enabled: Bool, for name: String) -> Bool {
        guard canToggle, let index = skills.firstIndex(where: { $0.name == name }),
              skills[index].isEnabled != enabled else { return false }
        skills[index].enabled = enabled
        toggleFailure = nil
        return true
    }

    /// Hermes saved the switch: it keeps what Hermes says it saved.
    public mutating func toggleSaved(_ name: String, enabled: Bool) {
        guard let index = skills.firstIndex(where: { $0.name == name }) else { return }
        skills[index].enabled = enabled
    }

    /// The switch didn't save: it goes back, and the page says why with Try Again.
    public mutating func toggleFailed(_ name: String, enabled: Bool, problem: Problem, in context: Problem.Context) {
        if let index = skills.firstIndex(where: { $0.name == name }) {
            skills[index].enabled = !enabled
        }
        toggleFailure = ToggleFailure(skill: name, enabled: enabled, problem: problem, context: context)
    }

    public mutating func dismissToggleFailure() {
        toggleFailure = nil
    }

    // MARK: Reading the list

    /// How a read ended: the list and whether its switches work, or the error and whether Bot
    /// Mode was linked (`Problem.skillsList(_:gatewayOnly:in:)` words it).
    public enum Read: Sendable {
        case listed([Skill], canToggle: Bool)
        case failed(any Error, gatewayOnly: Bool)
    }

    /// Reads the list from Bot Mode's `/api/skills` when Bot Mode is linked, else from the
    /// gateway's `/v1/skills`. Bot Mode failing falls back to the gateway's list, without
    /// switches; when both fail, Bot Mode's error is the one shown. Without Bot Mode, a 500 from
    /// an older Hermes reads as `skill.listOld`, which offers Link Bot Mode.
    public static func read(
        botMode: (@Sendable () async throws -> [Skill])?,
        gateway: @Sendable () async throws -> [Skill]
    ) async -> Read {
        if let botMode {
            do {
                return .listed(try await botMode(), canToggle: true)
            } catch {
                if let skills = try? await gateway() { return .listed(skills, canToggle: false) }
                return .failed(error, gatewayOnly: false)
            }
        }
        do {
            return .listed(try await gateway(), canToggle: false)
        } catch {
            return .failed(error, gatewayOnly: true)
        }
    }

    /// What the Skills page shows where the skills go (`docs/bots-groups-skills.md` §3).
    /// A failed read's row and where it happened.
    public struct Failure: Sendable, Equatable {
        public let problem: Problem
        public let context: Problem.Context
    }

    public enum Shown: Sendable, Equatable {
        /// Skeleton cards: the first read is on its way, or the gateway is still connecting.
        case placeholders
        case list
        /// The gateway answered with no skills.
        case empty
        /// The read failed and there's nothing to show: why, and Try Again.
        case failed(Problem, Problem.Context)
        /// The gateway can't be reached and nothing was read: "Skills show when it's back."
        case offline
    }

    /// A list already read stays on screen through a reload, a failure or the gateway going away;
    /// otherwise the page says why it has none.
    public func shown(for address: URL, isLoading: Bool, isUnreachable: Bool) -> Shown {
        if !skills.isEmpty, source == address { return .list }
        if isLoading { return .placeholders }
        if isUnreachable { return .offline }
        if source == address, let failure { return .failed(failure.problem, failure.context) }
        if isWaiting(for: address) { return .placeholders }
        return .empty
    }

    /// The skills whose name or description contains `query`, by category (sorted by title), with
    /// uncategorised skills under `generalTitle`.
    public func groups(matching query: String, generalTitle: String) -> [Group] {
        let matches = query.isEmpty ? skills : skills.filter {
            $0.name.localizedCaseInsensitiveContains(query) || ($0.description?.localizedCaseInsensitiveContains(query) ?? false)
        }
        return Dictionary(grouping: matches) { $0.category?.replacingOccurrences(of: "-", with: " ").capitalized ?? generalTitle }
            .map { Group(title: $0.key, skills: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.title < $1.title }
    }
}
