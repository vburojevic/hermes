import Foundation
@testable import HermesKit
import Testing

/// The list starts with this app's chats; other platforms and scheduled runs are a filter away
/// (`docs/inbox.md` §5). The sources are the ones Hermes Agent writes: the gateway's platforms
/// (`gateway/config.py`), the scheduler's `cron`, the terminal's `cli` and `tui`, and the rest.
@Suite("Session origin")
struct SessionOriginTests {
    @Test(arguments: [nil, "", "api_server", "desktop", "hermes_app", "gui", " GUI ", " API_SERVER "])
    func thisAppsOwnChats(source: String?) {
        #expect(SessionOrigin(source: source) == .thisApp)
    }

    /// Hermes Agent 1.0 stores an interactive chat as `source='local'` with the surface it was
    /// created on in `created_source` (`session_rules/surfaces.py` `STORED_AS_LOCAL`), and the
    /// peer refresh relabels `source` to `local` again. The creation surface decides where it
    /// lands, so a chat from this app or Desktop stays under This App.
    @Test(arguments: ["desktop", "gui", "hermes_app", "api_server", " API_SERVER "])
    func localChatsFromThisAppOrDesktop(createdSource: String) {
        #expect(SessionOrigin(source: "local", createdSource: createdSource) == .thisApp)
    }

    @Test(arguments: ["cli", "tui", "acp", nil, "", "  ", "telegram", "kanban"])
    func localChatsFromOtherSurfaces(createdSource: String?) {
        #expect(SessionOrigin(source: "local", createdSource: createdSource) == .otherPlatform)
    }

    /// A row whose `source` already names a platform is read by it, whatever `created_source` says.
    @Test func aRealSourceWinsOverCreatedSource() {
        #expect(SessionOrigin(source: "telegram", createdSource: "desktop") == .otherPlatform)
        #expect(SessionOrigin(source: "cli", createdSource: "desktop") == .otherPlatform)
        #expect(SessionOrigin(source: "gui", createdSource: "cli") == .thisApp)
        #expect(SessionOrigin(source: "cron", createdSource: "cron") == .scheduled)
    }

    @Test func aLocalChatIsReadByItsCreatedSource() {
        let desktop = HermesSession(id: "local-d", source: "local", createdSource: "desktop")
        #expect(desktop.origin == .thisApp)
        #expect(InboxShow.thisApp.shows(desktop))
        let terminal = HermesSession(id: "local-c", source: "local", createdSource: "cli")
        #expect(terminal.origin == .otherPlatform)
        #expect(!InboxShow.thisApp.shows(terminal))
    }

    @Test func createdSourceDecodesFromTheRow() throws {
        let json = #"{"id": "local-a", "source": "local", "created_source": "desktop", "pinned": true}"#
        let row = try JSONDecoder().decode(HermesSession.self, from: Data(json.utf8))
        #expect(row.createdSource == "desktop")
        #expect(row.origin == .thisApp)
        // A gateway that doesn't send it decodes as nil, and the row stays where its source says.
        let plain = try JSONDecoder().decode(HermesSession.self, from: Data(#"{"id": "x", "source": "local"}"#.utf8))
        #expect(plain.createdSource == nil)
        #expect(plain.origin == .otherPlatform)
        // The device's chat list keeps the field across its cache read.
        let again = try JSONDecoder().decode(HermesSession.self, from: JSONEncoder().encode(row))
        #expect(again == row)
        #expect(again.createdSource == "desktop")
    }

    /// A chat this app opens on Hermes Agent 1.0 names `gui` (`SessionWire.chatSource`), so it
    /// stays in the default list and out of Other Platforms.
    @Test func aChatOpenedHereStaysUnderThisApp() {
        let origin = SessionOrigin(source: SessionWire.chatSource(sessionAuthority: true))
        #expect(InboxShow.thisApp.includes(origin))
        #expect(InboxShow.all.includes(origin))
        #expect(!InboxShow.otherPlatforms.includes(origin))
        #expect(!InboxShow.scheduled.includes(origin))
        #expect(InboxShow.thisApp.includes(SessionOrigin(source: "gui")))
        #expect(!InboxShow.otherPlatforms.includes(SessionOrigin(source: "gui")))
    }

    @Test(arguments: ["cron", "Cron"])
    func scheduledRuns(source: String) {
        #expect(SessionOrigin(source: source) == .scheduled)
    }

    @Test(arguments: [
        "cli", "tui", "telegram", "discord", "whatsapp", "slack", "signal", "matrix", "email", "sms",
        "acp", "kanban", "webhook", "local", "subagent", "bot_room", "tool", "oneshot",
        "a_platform_from_next_year",
    ])
    func otherPlatforms(source: String) {
        #expect(SessionOrigin(source: source) == .otherPlatform)
    }

    /// A session reads its own origin, so a cron run's id shape doesn't matter, only its source.
    @Test func aSessionKnowsWhereItCameFrom() {
        #expect(HermesSession(id: "a").origin == .thisApp)
        #expect(HermesSession(id: "b", source: nil).origin == .thisApp)
        #expect(HermesSession(id: "cron_9f2c_20261114_080000", source: "cron").origin == .scheduled)
        #expect(HermesSession(id: "c", source: "telegram").origin == .otherPlatform)
    }

    /// Show picks one origin, or every chat with All Chats: a scheduled run isn't a chat.
    @Test func showIncludesItsOwnOrigin() {
        let origins: [SessionOrigin] = [.thisApp, .otherPlatform, .scheduled]
        #expect(origins.filter(InboxShow.thisApp.includes) == [.thisApp])
        #expect(origins.filter(InboxShow.all.includes) == [.thisApp, .otherPlatform])
        #expect(origins.filter(InboxShow.otherPlatforms.includes) == [.otherPlatform])
        #expect(origins.filter(InboxShow.scheduled.includes) == [.scheduled])
    }

    /// A pinned chat stays in the default list wherever it came from, a scheduled run excepted;
    /// the narrowed choices still show only their own origin.
    @Test func pinnedChatsStayInTheDefaultList() {
        #expect(InboxShow.thisApp.shows(.otherPlatform, pinned: true))
        #expect(!InboxShow.thisApp.shows(.scheduled, pinned: true))
        #expect(!InboxShow.thisApp.shows(.otherPlatform, pinned: false))
        #expect(!InboxShow.scheduled.shows(.otherPlatform, pinned: true))
        #expect(!InboxShow.otherPlatforms.shows(.thisApp, pinned: true))
        #expect(!InboxShow.all.shows(.scheduled, pinned: false))
        #expect(InboxShow.scheduled.shows(.scheduled, pinned: true))
    }
}
