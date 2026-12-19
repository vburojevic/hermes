import Foundation

/// Where a chat came from, by the gateway's `source` for its session (`docs/inbox.md` §5,
/// `docs/sessions-and-models.md` §1). The list starts with this app's own chats; the others are
/// one pick away in the filter's Show section.
public enum SessionOrigin: Sendable, Equatable {
    /// Started here, in Hermes Desktop or by another API client: no source, `api_server`,
    /// `desktop`, `hermes_app` or `gui`.
    case thisApp
    /// A scheduled task's run: `cron`, the source Hermes's scheduler gives every run.
    case scheduled
    /// Everything else: the terminal (`cli`, `tui`), a messaging platform (`telegram`,
    /// `discord`…), an editor (`acp`), the Board's workers (`kanban`) and the rest.
    case otherPlatform

    /// `gui` is the source this app's own chats carry on Hermes Agent 1.0 (`SessionWire.chatSource`),
    /// so a chat opened here stays in the default list instead of hiding under Other Platforms.
    ///
    /// Hermes Agent 1.0 also stores every interactive chat as `source='local'` and keeps the
    /// surface it was created on in `created_source` (`desktop`, `cli`, `tui`, `acp` —
    /// `session_rules/surfaces.py` `STORED_AS_LOCAL`), relabelling `source` on each peer refresh.
    /// Such a row is read by its `created_source`; a `local` row without one stays Other Platforms.
    private static let thisAppSources: Set<String> = ["", "api_server", "desktop", "hermes_app", "gui"]
    private static let localSource = "local"

    public init(source: String?, createdSource: String? = nil) {
        let source = Self.cleaned(source)
        let surface = source == Self.localSource
            ? (Self.cleaned(createdSource).isEmpty ? source : Self.cleaned(createdSource))
            : source
        if Self.thisAppSources.contains(surface) {
            self = .thisApp
        } else if surface == "cron" {
            self = .scheduled
        } else {
            self = .otherPlatform
        }
    }

    private static func cleaned(_ source: String?) -> String {
        source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }
}

/// The filter's Show section: which chats the list holds before Unread, Needs You or Running
/// narrow it (`docs/inbox.md` §5).
public enum InboxShow: String, CaseIterable, Sendable {
    case thisApp
    case all
    case otherPlatforms
    case scheduled

    /// All Chats is every chat, and a scheduled run isn't one: runs show only under Scheduled
    /// Tasks (`ScheduledRuns`).
    public func includes(_ origin: SessionOrigin) -> Bool {
        switch self {
        case .thisApp: origin == .thisApp
        case .all: origin != .scheduled
        case .otherPlatforms: origin == .otherPlatform
        case .scheduled: origin == .scheduled
        }
    }

    /// Whether a chat is in the list under this choice. A chat the person pinned stays in the
    /// default list wherever it came from (pinning is how they keep a chat in sight), except a
    /// scheduled run, which stays under Scheduled Tasks.
    public func shows(_ origin: SessionOrigin, pinned: Bool) -> Bool {
        includes(origin) || (self == .thisApp && pinned && origin != .scheduled)
    }

    /// Whether the list holds this session under this choice: by its origin, and never an empty
    /// scheduled run.
    public func shows(_ session: HermesSession) -> Bool {
        !session.isEmptyScheduledRun && shows(session.origin, pinned: session.pinned)
    }
}

extension HermesSession {
    public var origin: SessionOrigin { SessionOrigin(source: source, createdSource: createdSource) }
}
