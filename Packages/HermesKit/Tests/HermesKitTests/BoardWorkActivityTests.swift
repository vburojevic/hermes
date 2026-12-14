import Foundation
@testable import HermesKit
@testable import HermesPush
import Testing

/// Board work's Live Activity and the helper count (`docs/notifications.md` §4.3, `docs/helpers.md` §5):
/// what the plugin seals, what the app sends it, and the plugin version that takes it.
@Suite struct BoardWorkActivityTests {
    /// The plugin's `_board_state` as a Bot picks up a card (1.5.0).
    @Test func aCardsStateReadsAsBoardWork() throws {
        let json = #"{"phase":"working","kind":"board","card_id":"t_1","title":"Rotate the staging keys","board":"launch","board_name":"Launch board","bot":"Ada","bot_face":"ada","step":"Starting","started_at":1792000000,"helpers":2}"#
        let state = try JSONDecoder().decode(TurnActivityState.self, from: Data(json.utf8))
        #expect(state.isBoard && state.cardID == "t_1" && state.boardSlug == "launch" && state.boardName == "Launch board")
        #expect(state.bot == "Ada" && state.botFace == "ada" && state.helperCount == 2)
        #expect(try JSONDecoder().decode(TurnActivityState.self, from: JSONEncoder().encode(state)) == state)
    }

    /// An older plugin's turn has no kind, and a kind this build doesn't know reads as a turn, whose
    /// chat link is the safe fallback.
    @Test func aTurnOrAnUnknownKindIsNotBoardWork() throws {
        let old = try JSONDecoder().decode(TurnActivityState.self, from: Data(#"{"phase":"working"}"#.utf8))
        #expect(old.kind == nil && !old.isBoard && old.helperCount == nil)
        let later = try JSONDecoder().decode(TurnActivityState.self, from: Data(#"{"phase":"working","kind":"sprint","helpers":"x"}"#.utf8))
        #expect(later.kind == nil && !later.isBoard && later.helpers == nil)
    }

    @Test(arguments: [(nil as Int?, nil as Int?), (0, nil), (1, 1), (3, 3)])
    func helpersShowOnlyAboveZero(helpers: Int?, shown: Int?) {
        #expect(TurnActivityState(phase: .working, helpers: helpers).helperCount == shown)
    }

    /// Only a plugin that takes `start_token` gets one: an older one reads it as "the turn ended".
    @Test(arguments: [("1.5.0", true), ("1.5.2", true), ("2.0.0", true), ("1.4.11", false), ("1.4", false), (nil as String?, false)])
    func boardWorkNeedsPlugin150(version: String?, starts: Bool) {
        #expect(AppPushClient.startsBoardWork(pluginVersion: version) == starts)
    }

    /// Settings offers Update… only when the app has a plugin that starts Board work to install.
    @Test(arguments: [
        ("1.4.11", "1.4.11" as String?, false), ("1.4.11", nil, false),
        ("1.5.0", "1.4.11", true), ("1.5.0", nil, true), ("1.5.0", "1.5.0", false), ("1.5.0", "1.6.0", false),
    ])
    func boardWorkUpdateOnlyWhenThePinHasIt(pinned: String, installed: String?, offers: Bool) {
        #expect(AppPushClient.offersBoardWorkUpdate(installed: installed, pinned: pinned) == offers)
    }

    /// With the pin on the published 1.5.0, a gateway still on 1.4.11 is offered the update, and one
    /// already on 1.5.0 isn't.
    @Test func thePinnedPluginOffersTheBoardWorkUpdate() {
        #expect(AppPushClient.offersBoardWorkUpdate(installed: "1.4.11"))
        #expect(!AppPushClient.offersBoardWorkUpdate(installed: "1.5.0"))
    }

    @Test func theStartTokenGoesWithTheAppsGatewayID() {
        let appID = UUID(uuidString: "6F1C2B9E-1D2A-4C3B-9E8F-0A1B2C3D4E5F")!
        #expect(AppPushClient.startTokenArguments(deviceID: "dev-1", token: "abcd", appID: appID)
            == ["device_id": .string("dev-1"), "start_token": .string("abcd"), "app_id": .string(appID.uuidString)])
        // Board work turned off: an empty token, so the plugin forgets it.
        #expect(AppPushClient.startTokenArguments(deviceID: "dev-1", token: nil, appID: appID)["start_token"] == .string(""))
    }

    @Test func aCardsActivityNamesTheCard() {
        let card = AppPushClient.activityArguments(deviceID: "dev-1", token: "ef01", sessionID: nil, activityID: "a1", cardID: "t_1")
        #expect(card == ["device_id": .string("dev-1"), "token": .string("ef01"), "activity_id": .string("a1"), "card_id": .string("t_1")])
        let turn = AppPushClient.activityArguments(deviceID: "dev-1", token: nil, sessionID: "s1", activityID: nil, cardID: nil)
        #expect(turn == ["device_id": .string("dev-1"), "session_id": .string("s1")])
    }

    /// The tokens go over the chat's own socket, so the app builds the dispatch and reads the
    /// answer itself: a refusal still throws.
    @Test func aTokenSentOverASocketReadsThePluginsAnswer() throws {
        let params = try AppPushClient.dispatch("activity", ["device_id": .string("dev-1")])
        #expect(params["name"] == .string("app-push"))
        #expect(params["arg"] == .string(#"activity {"device_id":"dev-1"}"#))
        let ok = try AppPushClient.answer(.object(["output": .string(#"{"ok": true, "version": "1.5.0"}"#)]))
        #expect(ok["version"] == .string("1.5.0"))
        #expect(throws: AppPushClient.Failure.refused("unknown device")) {
            try AppPushClient.answer(.object(["output": .string(#"{"ok": false, "error": "unknown device"}"#)]))
        }
    }

    @Test func boardWorkIsOnByDefaultAndUsesThePluginsKey() throws {
        var prefs = PushPreferences()
        #expect(prefs.boardWork)
        prefs.boardWork = false
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(prefs))
        #expect(json["board_work"]?.boolValue == false)
        // Preferences saved before Board work keep it on.
        let older = try JSONDecoder().decode(PushPreferences.self, from: Data(#"{"live_activity":true}"#.utf8))
        #expect(older.boardWork)
    }

    /// A tap opens the card: by its project, the Board's Copy Link, or by its board's slug.
    @Test func aCardLinkOpensTheCard() {
        let gateway = UUID(uuidString: "6F1C2B9E-1D2A-4C3B-9E8F-0A1B2C3D4E5F")!
        let byProject = CardLink(gateway: gateway, card: "t_1", projectID: "p 1", board: "launch").url(scheme: "hermesapp")
        #expect(byProject.absoluteString == "hermesapp://board/p%201?card=t_1&gateway=\(gateway.uuidString)")
        let bySlug = CardLink(gateway: gateway, card: "t&2", projectID: "", board: "launch").url(scheme: "hermesapp-dev")
        #expect(bySlug.absoluteString == "hermesapp-dev://board/?card=t%262&board=launch&gateway=\(gateway.uuidString)")
        let items = URLComponents(url: bySlug, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "card" }?.value == "t&2")
    }

    /// Plugin 1.5.0 hears of cards being picked up and of helpers: more access, so moving to its
    /// published commit waits for the consent card.
    @Test func push150AsksBeforeItHearsOfPickedUpCardsAndHelpers() throws {
        let push = AppPlugin.push
        let older = try #require(push.capabilities["1.4.11"]), newer = try #require(push.capabilities["1.5.0"])
        #expect(newer.widens(older))
        #expect(newer.additions(since: older) == PluginCapabilities(hooks: ["kanban_task_claimed", "subagent_start", "subagent_stop"]))
        let lines = CapabilityWords.consentLines(for: newer.additions(since: older), gateway: "Studio Mac")
        #expect(lines.map(\.words) == ["Knows when helpers start and stop", "Sees group chat messages and Board cards"])
        #expect(push.version == "1.5.0" && push.minimumVersion == "1.5.0")
        #expect(push.ref == "2e11deceab2a5679810fbf5fc17b2bfa44e397aa")
    }
}
