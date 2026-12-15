import Foundation
@testable import HermesKit
import HermesPush
import Testing

/// A tap on a notice opens the chat it came from; a Bot's own chat still opens the Bot
/// (`docs/notifications.md` §3). The notices are shaped as the push plugin sends them.
@Suite("Notice routing")
struct NoticeRoutingTests {
    /// Bot Mode with two Bots, the researcher's own chat known, and two chats on the list.
    private let routing = NoticeRouting(
        botChats: ["sess_researcher": "researcher", "sess_primary": "default"],
        chatKeys: ["api_1760_welcome": "api_1760_welcome", "sess_listed": "key_listed", "key_listed": "key_listed"]
    )

    private func reply(_ session: String?, profile: String? = nil) -> PushNotice {
        var notice = PushNotice(kind: .reply, id: "reply-1", thread: session ?? "", sessionID: session)
        notice.profile = profile
        return notice
    }

    @Test("A Bot's own chat opens the Bot, with or without a profile")
    func botsOwnChat() {
        #expect(routing.destination(for: reply("sess_researcher", profile: "researcher")) == .bot("researcher"))
        #expect(routing.destination(for: reply("sess_primary")) == .bot("default"))
    }

    @Test("A listed chat with a profile opens that chat, not the Bot")
    func listedChatWithProfile() {
        #expect(routing.destination(for: reply("api_1760_welcome", profile: "researcher")) == .chat("api_1760_welcome"))
        #expect(routing.destination(for: reply("sess_listed", profile: "writer")) == .chat("key_listed"))
    }

    @Test("A listed chat without a profile opens by its list key")
    func listedChatWithoutProfile() {
        #expect(routing.destination(for: reply("sess_listed")) == .chat("key_listed"))
    }

    @Test("A Bot's reply naming no chat opens the Bot")
    func profileWithoutChat() {
        #expect(routing.destination(for: reply(nil, profile: "researcher")) == .bot("researcher"))
        #expect(routing.destination(for: reply(nil)) == nil)
    }

    @Test("A chat the list doesn't hold yet opens by its id, whatever profile ran it")
    func unlistedChat() {
        // A gateway started under a profile on its own URL tags every chat with that profile, and
        // Bot Mode can list the same profile as a Bot: a chat made since the list loaded is still
        // the gateway's.
        #expect(routing.destination(for: reply("sess_new", profile: "researcher")) == .chat("sess_new"))
        #expect(routing.destination(for: reply("sess_new", profile: "work")) == .chat("sess_new"))
        #expect(routing.destination(for: reply("sess_new")) == .chat("sess_new"))
        #expect(NoticeRouting().destination(for: reply("sess_new", profile: "researcher")) == .chat("sess_new"))
    }

    @Test("A group chat's message opens the room, whoever sent it")
    func room() {
        var notice = PushNotice(kind: .message, id: "msg-1", thread: "room:r1", bot: "Ada", memberID: "writer", roomID: "r1")
        notice.profile = "writer"
        #expect(routing.destination(for: notice) == .room("r1"))
        #expect(NoticeRouting.chat(of: notice) == nil)
    }

    @Test("A card's news opens the card, even with the Bot's profile")
    func card() {
        var notice = PushNotice(kind: .cardReview, id: "card-1", thread: "main")
        notice.cardID = "c1"
        notice.board = "main"
        notice.projectID = "p1"
        notice.profile = "writer"
        #expect(routing.destination(for: notice) == .card("c1", board: "main", projectID: "p1"))
        #expect(NoticeRouting.chat(of: notice) == nil)
    }

    @Test("A tidy's report opens tidying for its Bot")
    func tidied() {
        var notice = PushNotice(kind: .tidied, id: "tidy-1")
        notice.profile = "researcher"
        #expect(routing.destination(for: notice) == .tidying(bot: "researcher"))
        #expect(routing.destination(for: PushNotice(kind: .tidied, id: "tidy-2")) == .tidying(bot: nil))
    }

    @Test("A scheduled task's notice opens Tasks", arguments: [PushNotice.Kind.task, .taskFailed])
    func task(kind: PushNotice.Kind) {
        let notice = PushNotice(kind: kind, id: "task-1", thread: "task:job1")
        #expect(routing.destination(for: notice) == .tasks)
        #expect(NoticeRouting.chat(of: notice) == nil)
    }

    @Test("A link opens a Bot's own chat as the Bot")
    func knownBotChat() {
        #expect(routing.knownChat("sess_researcher") == .bot("researcher"))
        #expect(routing.knownChat("sess_primary") == .bot("default"))
    }

    @Test("A link opens a listed chat by its list key, from its id or its stable id")
    func knownListedChat() {
        #expect(routing.knownChat("sess_listed") == .chat("key_listed"))
        #expect(routing.knownChat("key_listed") == .chat("key_listed"))
        #expect(routing.knownChat("api_1760_welcome") == .chat("api_1760_welcome"))
    }

    @Test("A link to a chat the app doesn't know opens nothing, where a notice still opens it")
    func unknownChatByLink() {
        #expect(routing.knownChat("sess_elsewhere") == nil)
        #expect(routing.knownChat("") == nil)
        #expect(routing.destination(for: reply("sess_elsewhere")) == .chat("sess_elsewhere"))
    }

    // MARK: - A tap before the lists, and a chat no list holds

    private let ready = NoticeReadiness(chatsListed: true, botsListed: true, roomsListed: true, connecting: false)
    private let bots: Set<String> = ["default", "researcher", "writer"]

    private func room(_ id: String, member: String) -> PushNotice {
        var notice = PushNotice(kind: .message, id: "msg-\(id)", thread: "room:\(id)", bot: member, memberID: member, roomID: id)
        notice.profile = member
        return notice
    }

    @Test("A chat the app knows opens at once, before any list is in")
    func knownChatOpensAtOnce() {
        let launching = NoticeReadiness(chatsListed: false, botsListed: false, roomsListed: false, connecting: true)
        #expect(routing.step(for: reply("sess_researcher", profile: "researcher"), readiness: launching, bots: bots) == .go(.bot("researcher")))
        #expect(routing.step(for: reply("sess_listed"), readiness: launching, bots: bots) == .go(.chat("key_listed")))
    }

    @Test("A chat no list holds waits for both the chat list and the Bots")
    func unknownChatWaitsForTheLists() {
        let notice = reply("sess_writer_cron", profile: "writer")
        for readiness in [
            NoticeReadiness(chatsListed: false, botsListed: true, roomsListed: true, connecting: true),
            NoticeReadiness(chatsListed: true, botsListed: false, roomsListed: true, connecting: true),
        ] {
            #expect(routing.step(for: notice, readiness: readiness, bots: bots) == .wait)
        }
    }

    @Test("Once the lists are in, a chat with a Bot's profile that no list holds is looked up")
    func unknownBotChatIsLookedUp() {
        // A Bot's scheduled run is in the Bot's profile, not on the chat list, nor its own chat.
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: ready, bots: bots)
            == .lookUp(chat: "sess_writer_cron", bot: "writer"))
        // Several Bots: the notice's own profile is the one looked up, never another's.
        #expect(routing.step(for: reply("sess_researcher_cron", profile: "researcher"), readiness: ready, bots: bots)
            == .lookUp(chat: "sess_researcher_cron", bot: "researcher"))
    }

    @Test("The gateway's answer decides: held opens the chat, not found opens the Bot")
    func lookedUp() {
        #expect(NoticeRouting.lookedUp("sess_writer_cron", bot: "writer", found: false) == .bot("writer"))
        // A gateway run under the writer profile tags its own new chats with it.
        #expect(NoticeRouting.lookedUp("sess_new", bot: "writer", found: true) == .chat("sess_new"))
        // Unreachable: as before the lookup, by its id.
        #expect(NoticeRouting.lookedUp("sess_new", bot: "writer", found: nil) == .chat("sess_new"))
    }

    @Test("A chat no list holds, with no Bot's profile, opens by its id once the lists are in")
    func unknownPlainChat() {
        #expect(routing.step(for: reply("sess_new"), readiness: ready, bots: bots) == .go(.chat("sess_new")))
        #expect(routing.step(for: reply("sess_new", profile: "work"), readiness: ready, bots: bots) == .go(.chat("sess_new")))
    }

    @Test("A tap that has waited its time decides with what it has")
    func waitedDecides() {
        let stuck = NoticeReadiness(chatsListed: false, botsListed: false, roomsListed: false, connecting: true)
        #expect(routing.step(for: reply("sess_new"), readiness: stuck, bots: bots, waited: true) == .go(.chat("sess_new")))
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: stuck, bots: bots, waited: true)
            == .lookUp(chat: "sess_writer_cron", bot: "writer"))
        #expect(routing.step(for: room("r1", member: "writer"), readiness: stuck, bots: bots, waited: true) == .go(.room("r1")))
    }

    @Test("A group chat's message waits for the room list, then opens its own room")
    func roomWaitsForTheList() {
        let unlisted = NoticeReadiness(chatsListed: true, botsListed: true, roomsListed: false, connecting: false)
        #expect(routing.step(for: room("r1", member: "writer"), readiness: unlisted, bots: bots) == .wait)
        // Two rooms with the same member, and a member that is also a Bot with its own chat.
        #expect(routing.step(for: room("r1", member: "writer"), readiness: ready, bots: bots) == .go(.room("r1")))
        #expect(routing.step(for: room("r2", member: "writer"), readiness: ready, bots: bots) == .go(.room("r2")))
        var named = room("r2", member: "researcher")
        named.sessionID = "sess_researcher"
        #expect(routing.step(for: named, readiness: ready, bots: bots) == .go(.room("r2")))
    }

    @Test("Cards, tidying and Tasks never wait")
    func neverWaits() {
        let launching = NoticeReadiness(chatsListed: false, botsListed: false, roomsListed: false, connecting: true)
        #expect(routing.step(for: PushNotice(kind: .task, id: "t1", thread: "task:job1"), readiness: launching, bots: bots) == .go(.tasks))
        #expect(routing.step(for: PushNotice(kind: .tidied, id: "tidy-1"), readiness: launching, bots: bots) == .go(.tidying(bot: nil)))
    }

    @Test("A tap waits a few seconds, and up to half a minute while the gateway reconnects")
    func waitPolicy() {
        let settled = NoticeReadiness(chatsListed: false, botsListed: true, roomsListed: true, connecting: false)
        #expect(settled.keepsWaiting(after: .seconds(4)))
        #expect(!settled.keepsWaiting(after: .seconds(5)))
        var reconnecting = settled
        reconnecting.connecting = true
        #expect(reconnecting.keepsWaiting(after: .seconds(12)))
        #expect(!reconnecting.keepsWaiting(after: .seconds(30)))
    }

    @Test("A resume whose first connect failed and is being retried still counts as connecting")
    func failedThenRetryingResume() {
        #expect(NoticeReadiness.isConnecting(gateway: .failed(retrying: true), botMode: .online(listed: true)))
        #expect(NoticeReadiness.isConnecting(gateway: .online(listed: true), botMode: .failed(retrying: true)))
        // A missing or refused key isn't on its way back: the tap settles.
        #expect(!NoticeReadiness.isConnecting(gateway: .failed(retrying: false), botMode: nil))
        #expect(!NoticeReadiness.isConnecting(gateway: .online(listed: true), botMode: .online(listed: true)))
        #expect(NoticeReadiness.isConnecting(gateway: .online(listed: true), botMode: .online(listed: false)))
        #expect(NoticeReadiness.isConnecting(gateway: .idle, botMode: nil))
        #expect(NoticeReadiness.isConnecting(gateway: .connecting, botMode: nil))
    }

    @Test("A warm resume behind a dead socket keeps asking the gateway for half a minute")
    func staleOnlineResume() {
        // The lists are in from before the app left and everything still reads online, so a chat
        // no list holds goes straight to its lookup, which fails until the socket is back.
        let warm = NoticeReadiness(
            chatsListed: true, botsListed: true, roomsListed: true,
            connecting: NoticeReadiness.isConnecting(gateway: .online(listed: true), botMode: .online(listed: true))
        )
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: warm, bots: bots) == .lookUp(chat: "sess_writer_cron", bot: "writer"))
        #expect(!warm.keepsWaiting(after: .seconds(6)))
        #expect(NoticeReadiness.asksAgain(after: .seconds(6)))
        #expect(NoticeReadiness.asksAgain(after: .seconds(29)))
        #expect(!NoticeReadiness.asksAgain(after: .seconds(30)))
    }

    // MARK: - A Bot's other chats, and a gateway without its key

    /// The researcher's scheduled run and a chat started in the default Bot that the gateway lists
    /// too, as `BotRoster.botOtherChats` hands them over.
    private let withOtherChats = NoticeRouting(
        botChats: ["sess_researcher": "researcher", "sess_primary": "default"],
        chatKeys: ["sess_listed": "key_listed", "key_listed": "key_listed"],
        botOtherChats: ["sess_researcher_cron": "researcher", "sess_listed": "default"]
    )

    /// Bot Mode is in, and the gateway has no key on this device: its chat list never comes.
    private let noKey = NoticeReadiness(
        chatsListed: false, botsListed: true, roomsListed: true, connecting: false, gatewayUnavailable: true
    )

    @Test("A Bot's other chat opens in that Bot on Bots, from a notice or a link")
    func botOtherChat() {
        #expect(withOtherChats.destination(for: reply("sess_researcher_cron", profile: "researcher"))
            == .botChat("researcher", chat: "sess_researcher_cron"))
        // The primary Bot's notices carry no profile.
        #expect(withOtherChats.destination(for: reply("sess_researcher_cron")) == .botChat("researcher", chat: "sess_researcher_cron"))
        #expect(withOtherChats.knownChat("sess_researcher_cron") == .botChat("researcher", chat: "sess_researcher_cron"))
        // The Bot's own chat still opens the Bot.
        #expect(withOtherChats.knownChat("sess_researcher") == .bot("researcher"))
    }

    @Test("A chat the gateway lists opens in Chats, even when it is the default Bot's too")
    func listedChatBeforeBotOtherChat() {
        #expect(withOtherChats.knownChat("sess_listed") == .chat("key_listed"))
        #expect(withOtherChats.destination(for: reply("sess_listed")) == .chat("key_listed"))
    }

    @Test("A Bot's other chat waits for the gateway's chat list, which can hold it too, unless there is no key")
    func botOtherChatWaitsForTheChatList() {
        let notice = reply("sess_researcher_cron", profile: "researcher")
        let launching = NoticeReadiness(chatsListed: false, botsListed: false, roomsListed: false, connecting: true)
        #expect(withOtherChats.step(for: notice, readiness: launching, bots: bots) == .wait)
        #expect(!withOtherChats.decidesNow("sess_researcher_cron", readiness: launching))
        #expect(withOtherChats.step(for: notice, readiness: launching, bots: bots, waited: true)
            == .go(.botChat("researcher", chat: "sess_researcher_cron")))
        let chatsIn = NoticeReadiness(chatsListed: true, botsListed: false, roomsListed: false, connecting: true)
        #expect(withOtherChats.step(for: notice, readiness: chatsIn, bots: bots) == .go(.botChat("researcher", chat: "sess_researcher_cron")))
        // No key: the chat list never comes, so it opens in the Bot at once, even before the Bots load.
        var noKeyLaunching = launching
        noKeyLaunching.gatewayUnavailable = true
        #expect(withOtherChats.step(for: notice, readiness: noKeyLaunching, bots: bots) == .go(.botChat("researcher", chat: "sess_researcher_cron")))
        #expect(withOtherChats.decidesNow("sess_researcher_cron", readiness: noKeyLaunching))
        // A Bot's own chat and a listed chat still open at once.
        #expect(withOtherChats.decidesNow("sess_researcher", readiness: launching))
        #expect(withOtherChats.decidesNow("sess_listed", readiness: launching))
        #expect(!withOtherChats.decidesNow("sess_elsewhere", readiness: noKeyLaunching))
        #expect(withOtherChats.decidesNow("sess_elsewhere", readiness: noKey))
    }

    @Test("With no key, a tap waits only for the Bots, never for the gateway's chat list")
    func noKeyWaitsOnlyForTheBots() {
        let notice = reply("sess_writer_cron", profile: "writer")
        #expect(noKey.listsAreIn)
        #expect(routing.step(for: notice, readiness: noKey, bots: bots) != .wait)
        var botsComing = noKey
        botsComing.botsListed = false
        botsComing.connecting = true
        #expect(!botsComing.listsAreIn)
        #expect(routing.step(for: notice, readiness: botsComing, bots: bots) == .wait)
        // With the gateway connected, its chat list is still waited for.
        let connected = NoticeReadiness(chatsListed: false, botsListed: true, roomsListed: true, connecting: false)
        #expect(!connected.listsAreIn)
        #expect(routing.step(for: notice, readiness: connected, bots: bots) == .wait)
    }

    @Test("With no key, a known Bot's profile opens that Bot instead of asking the gateway")
    func noKeyOpensTheBot() {
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: noKey, bots: bots) == .go(.bot("writer")))
        // After the wait too, it never asks a gateway that can't answer.
        let stuck = NoticeReadiness(chatsListed: false, botsListed: false, roomsListed: false, connecting: true, gatewayUnavailable: true)
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: stuck, bots: bots, waited: true) == .go(.bot("writer")))
        // A profile no Bot runs as stays the gateway's chat, which shows what the gateway needs.
        #expect(routing.step(for: reply("sess_new", profile: "work"), readiness: noKey, bots: bots) == .go(.chat("sess_new")))
        #expect(routing.step(for: reply("sess_new"), readiness: noKey, bots: bots) == .go(.chat("sess_new")))
    }

    @Test("With no key, a tap waits for the Bots' other chats before it opens the Bot")
    func noKeyWaitsForTheBotsOtherChats() {
        let reading = NoticeReadiness(chatsListed: false, botsListed: true, roomsListed: true, connecting: false,
                                      gatewayUnavailable: true, botChatsRead: false)
        #expect(!reading.listsAreIn)
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: reading, bots: bots) == .wait)
        // Read and found there: the Bot's other chat opens.
        let found = NoticeRouting(botChats: routing.botChats, chatKeys: routing.chatKeys, botOtherChats: ["sess_writer_cron": "writer"])
        #expect(found.step(for: reply("sess_writer_cron", profile: "writer"), readiness: noKey, bots: bots)
            == .go(.botChat("writer", chat: "sess_writer_cron")))
        // A read that never ends doesn't hold the tap: after the wait it opens the Bot.
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: reading, bots: bots, waited: true)
            == .go(.bot("writer")))
    }

    @Test("A gateway that is connected or retrying is still asked, as before")
    func availableGatewayIsLookedUp() {
        #expect(!NoticeReadiness.isUnavailable(failure: nil, hasClient: true))
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: ready, bots: bots)
            == .lookUp(chat: "sess_writer_cron", bot: "writer"))
    }

    @Test("A failure the app retries isn't a missing key, even while its keeper is stopped")
    func retryingFailureIsLookedUp() {
        // In the background, or on a Mac gateway no window shows, the keeper isn't running, so the
        // connection reads as failed without a retry; the error itself still says it is temporary.
        let offline = HermesError.unreachable(host: "gateway", reason: .offline)
        #expect(!NoticeReadiness.isUnavailable(failure: offline, hasClient: true))
        #expect(!NoticeReadiness.isUnavailable(failure: .gatewayRestarting, hasClient: true))
        let stopped = NoticeReadiness(chatsListed: false, botsListed: true, roomsListed: true, connecting: false,
                                      gatewayUnavailable: NoticeReadiness.isUnavailable(failure: offline, hasClient: true))
        #expect(routing.step(for: reply("sess_writer_cron", profile: "writer"), readiness: stopped, bots: bots, waited: true)
            == .lookUp(chat: "sess_writer_cron", bot: "writer"))
    }

    @Test("No key, or a failure the app doesn't retry, makes the gateway unavailable")
    func unavailableGateway() {
        #expect(NoticeReadiness.isUnavailable(failure: nil, hasClient: false))
        #expect(NoticeReadiness.isUnavailable(failure: .missingAPIKey, hasClient: true))
        #expect(NoticeReadiness.isUnavailable(failure: .unauthorized, hasClient: true))
        // A gateway without its key isn't on its way: only Bot Mode is waited for, and not for
        // half a minute.
        #expect(!NoticeReadiness.isConnecting(gateway: .idle, botMode: .online(listed: true), gatewayUnavailable: true))
        #expect(!NoticeReadiness.isConnecting(gateway: .connecting, botMode: .online(listed: true), gatewayUnavailable: true))
        #expect(NoticeReadiness.isConnecting(gateway: .idle, botMode: .connecting, gatewayUnavailable: true))
        #expect(!noKey.keepsWaiting(after: .seconds(5)))
    }

    @Test("A link to a chat the app doesn't know keeps Bot Mode on Bots when the gateway has no key")
    func unknownLinkStays() {
        #expect(NoticeRouting.unknownLink(botMode: true, gatewayUnavailable: true, onBots: false) == .stay)
        #expect(NoticeRouting.unknownLink(botMode: true, gatewayUnavailable: false, onBots: true) == .stay)
        #expect(NoticeRouting.unknownLink(botMode: true, gatewayUnavailable: true, onBots: true) == .stay)
        // A working gateway, on its chat list or without Bot Mode, shows the chat list as before.
        #expect(NoticeRouting.unknownLink(botMode: true, gatewayUnavailable: false, onBots: false) == .chatList)
        #expect(NoticeRouting.unknownLink(botMode: false, gatewayUnavailable: true, onBots: false) == .chatList)
        #expect(NoticeRouting.unknownLink(botMode: false, gatewayUnavailable: false, onBots: false) == .chatList)
    }
}

/// A notice opens on the gateway it's from, never the one that happens to be on screen
/// (`docs/notifications.md` §3).
@Suite("Notice gateway")
struct NoticeGatewayTests {
    private let home = UUID(), studio = UUID()

    @Test("The relay's installation id names the gateway, whichever one is selected")
    func installation() {
        let installations = ["inst_home": home, "inst_studio": studio]
        #expect(NoticeGateway.resolve("inst_studio", installations: installations, workspaces: [home, studio], selected: home) == studio)
        #expect(NoticeGateway.resolve("inst_home", installations: installations, workspaces: [home, studio], selected: studio) == home)
    }

    @Test("The Mac's own notices name the gateway by the app's id")
    func appID() {
        #expect(NoticeGateway.resolve(studio.uuidString, installations: [:], workspaces: [home, studio], selected: home) == studio)
    }

    @Test("An unknown gateway opens nothing when there are several, and the one there is otherwise")
    func unknown() {
        #expect(NoticeGateway.resolve("inst_gone", installations: [:], workspaces: [home, studio], selected: home) == nil)
        #expect(NoticeGateway.resolve("inst_gone", installations: ["inst_gone": UUID()], workspaces: [home, studio], selected: home) == nil)
        #expect(NoticeGateway.resolve("inst_new", installations: [:], workspaces: [home], selected: home) == home)
    }

    @Test("A notice that names no gateway opens on the selected one, or the only one")
    func unnamed() {
        #expect(NoticeGateway.resolve(nil, installations: [:], workspaces: [home, studio], selected: studio) == studio)
        #expect(NoticeGateway.resolve("", installations: [:], workspaces: [home], selected: nil) == home)
        #expect(NoticeGateway.resolve(nil, installations: [:], workspaces: [], selected: home) == nil)
    }
}
