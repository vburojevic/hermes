import Foundation
import Testing
@testable import HermesKit

/// The app's plugins, the catalog and Apps & Tools say what happened and why (`docs/errors.md`
/// §11), and device permissions tell denied from restricted (§12). The strings are the
/// catalog's, so a drift on either side fails a test.
@Suite("Problems with plugins")
struct ProblemPluginsTests {
    private let push = AppPlugin.push

    // MARK: Telling the states apart (§3.2 chk.plugin)

    @Test func notInstalledTooOldAndTurnedOffEachReadAsThemselves() throws {
        let missing = try #require(Problem.pluginPresence(.missing, plugin: push, profile: "Hermes"))
        #expect(missing.id == "plugin.notInstalled")
        #expect(missing.headline == "\(push.words.title) isn't installed in Hermes")
        #expect(missing.actions == [.install])
        // Read from the plugin list, so its details never claim an RPC code it didn't see.
        #expect(missing.detail == Problem.Detail(domain: "AppPlugin", code: 0))
        #expect(missing.emphasis == .caution)

        let old = try #require(Problem.pluginPresence(.outdated(version: "0.1.0"), plugin: push, profile: "scout"))
        #expect(old.id == "plugin.tooOld")
        #expect(old.headline == "\(push.words.title) in scout is older than this app needs")
        #expect(old.cause == "It has v0.1.0; this app needs v\(push.minimumVersion) or newer.")
        #expect(old.actions == [.update])

        let off = try #require(Problem.pluginPresence(.off, plugin: push, profile: "scout"))
        #expect(off.id == "plugin.turnedOff")
        #expect(off.actions == [.turnOn])

        #expect(Problem.pluginPresence(.current(version: push.version), plugin: push, profile: "Hermes") == nil)
    }

    @Test func aProfileThatCouldntBeReadIsNeverNotInstalled() {
        let failure = PluginFailure.of(URLError(.notConnectedToInternet), gateway: "Studio", reading: true)
        #expect(failure.kind == .unread)
        let problem = Problem.pluginCheck(failure, profile: "scout")
        #expect(problem.id == "plugin.gapFailed")
        #expect(problem.headline == "Couldn't check plugins in scout")
        #expect(problem.cause == "This \(Problem.Context.thisDevice == .mac ? "Mac" : "iPhone") is offline.")
        #expect(problem.actions == [.checkAgain, .copyDetails])

        let refused = Problem.pluginCheck(.of(GatewayRPCError(code: 4064, message: "profile 'scout' not found"), gateway: "Studio"), profile: "scout")
        #expect(refused.cause == "profile 'scout' not found")
    }

    @Test func theNewActionsHaveTheirTitles() {
        #expect(Problem.Action.install.title == "Install")
        #expect(Problem.Action.turnOn.title == "Turn On")
    }

    /// A page with its own Try Again bar drops the card's, and keeps the rest in order.
    @Test func withoutDropsOneActionAndKeepsTheRest() {
        let problem = Problem.pluginStep(.of(URLError(.timedOut), gateway: "Studio"), verb: .install, gateway: "Studio")
        let trimmed = problem.without(.tryAgain)
        #expect(!trimmed.actions.contains(.tryAgain))
        #expect(trimmed.actions == problem.actions.filter { $0 != .tryAgain })
        #expect(trimmed.headline == problem.headline && trimmed.id == problem.id)
    }

    // MARK: A step that didn't go through (§11.1, §11.3)

    @Test func aLostConnectionNeverBlamesHermes() {
        let failure = PluginFailure.of(GatewaySocket.Failure.notConnected, gateway: "Studio")
        #expect(failure.kind == .lostTouch)
        let problem = Problem.pluginStep(failure, verb: .install, gateway: "Studio")
        #expect(problem.id == "plugin.installOther")
        #expect(problem.headline == "Lost touch with Studio while installing")
        #expect(problem.cause == "Bot Mode isn't connected to Studio.")
        #expect(problem.tone == .error)
        #expect(!problem.headline.contains("Hermes didn't"))

        let dropped = PluginFailure.of(GatewaySocket.Failure.lost("studio.local"), gateway: "Studio")
        #expect(dropped.message == "Bot Mode's connection to Studio closed.")
    }

    @Test func aRefusalKeepsHermesWordsOrTheMatchedInstallWords() {
        let plain = Problem.pluginStep(.refused("Plugin directory is read-only\nTraceback…"), verb: .turnOn, plugin: "Hermes App Push", gateway: "Studio")
        #expect(plain.id == "plugin.manageIgnored")
        #expect(plain.tone == .refusal)
        #expect(plain.headline == "Hermes didn't turn on Hermes App Push")
        #expect(plain.cause == "Plugin directory is read-only")

        let silent = Problem.pluginStep(.refused(nil), verb: .remove, gateway: "Studio")
        #expect(silent.headline == "Hermes didn't remove it")
        #expect(silent.cause == "It didn't say why.")

        let install = Problem.pluginStep(.refused("nope"), verb: .install, gateway: "Studio")
        #expect(install.headline == "Hermes didn't install it")
        #expect(install.cause == "nope")
    }

    /// `plugin.manageIgnored`: `ok: false` is a refusal and a missing `ok` is unknown; neither
    /// reads as done.
    @Test func plugins_manageOkIsThreeWays() {
        let done = PluginActionResult(json: .object(["ok": .bool(true)]))
        #expect(done.ok && done.failure == nil)

        let refused = PluginActionResult(json: .object(["ok": .bool(false), "error": .string("'kanban' is bundled")]))
        #expect(!refused.ok)
        #expect(refused.failure?.kind == .refused)
        let problem = Problem.pluginStep(refused.failure!.doing(.remove), plugin: "kanban", gateway: "Studio")
        #expect(problem.headline == "Hermes didn't remove kanban")
        #expect(problem.cause == "'kanban' is bundled")
        // Thrown, it reads as Hermes's words, never wrapped again.
        #expect((refused.failure!.doing(.remove) as any Error).localizedDescription == "'kanban' is bundled")

        let silent = PluginActionResult(json: .object(["name": .string("kanban")]))
        #expect(!silent.ok)
        #expect(silent.failure?.kind == .unconfirmed)
        let unsure = Problem.pluginStep(silent.failure!.doing(.turnOn), plugin: "kanban", gateway: "Studio")
        #expect(unsure.headline == "Hermes didn't say whether it worked")
        #expect(unsure.checksAgain)
        #expect(silent.failure!.line == "Hermes didn't say whether it worked.")
    }

    /// One rule on every page: only `ok: true` is quiet and shows notes; a refusal and a missing
    /// `ok` each say so, and neither opens the install notes as well.
    @Test func aStepThatDidntGoThroughShowsOnlyItsProblem() throws {
        let notes: JSONValue = .array([.string("Restart the gateway")])
        let done = PluginActionResult(json: .object(["ok": .bool(true), "warnings": notes]))
        #expect(done.problem(.turnOn, plugin: "kanban", gateway: "Studio") == nil)
        #expect(done.showsNotes())

        let refused = PluginActionResult(json: .object(["ok": .bool(false), "error": .string("nope"), "warnings": notes]))
        let refusal = try #require(refused.problem(.install, plugin: "kanban", gateway: "Studio"))
        #expect(refusal.id == "plugin.installOther")
        #expect(!refused.showsNotes(always: true))

        let silent = PluginActionResult(json: .object(["warnings": notes, "restart_required": .bool(true)]))
        let unsure = try #require(silent.problem(.remove, plugin: "kanban", gateway: "Studio"))
        #expect(unsure.id == "plugin.manageIgnored")
        #expect(unsure.headline == "Hermes didn't say whether it worked")
        #expect(unsure.checksAgain)
        #expect(!silent.showsNotes(always: true))
    }

    /// `plugin.hermesVersion`: the fix is a newer Hermes, so the card offers Update with its own
    /// id, never `plugin.tooOld`'s (which updates the plugin).
    @Test func aPluginThatNeedsANewerHermesOffersUpdate() {
        let refusal = PluginFailure.refused("Plugin 'memory-palace' requires hermes >=0.30.0, running 0.22.2 Run hermes update to update Hermes.")
        let problem = Problem.pluginStep(refusal, verb: .install, gateway: "Studio")
        #expect(problem.id == Problem.hermesVersionID)
        #expect(problem.actions.first == .update)
        #expect(problem.actions.contains(.tryAgain))
        #expect(problem.headline == "It needs Hermes >=0.30.0 on Studio. Update Hermes there, then try again.")
        // Another matched reason keeps its verb's id and has no Update.
        let gone = Problem.pluginStep(.refused("Git commit 'abc' could not be fetched:\nfatal: remote error: upload-pack: not our ref abc"), verb: .install, gateway: "Studio")
        #expect(gone.id == "plugin.installOther")
        #expect(!gone.actions.contains(.update))
    }

    /// `plugin.terminalSteps`: a page listing several profiles names the profile in the headline
    /// and keeps the matched words as the cause.
    @Test func aStepInOneOfSeveralProfilesNamesTheProfile() {
        let refusal = PluginFailure.refused("Plugin 'memory-palace' requires hermes >=0.30.0, running 0.22.2")
        let problem = Problem.pluginStep(refusal, verb: .install, plugin: "it in Work", gateway: "Studio", inProfile: true)
        #expect(problem.headline == "Hermes didn't install it in Work")
        #expect(problem.cause == "It needs Hermes >=0.30.0 on Studio. Update Hermes there, then try again.")
        #expect(problem.id == Problem.hermesVersionID)
    }

    // MARK: Waiting on Bot Mode (§11 plugin.socketWait, plugin.status)

    @Test func aStepWaitingOnBotModeSaysSoAt10SecondsAndWhyAt30() {
        var wait = PluginConnectionWait()
        for _ in 0..<9 { wait.tick(online: false) }
        #expect(wait.line(gateway: "Studio", cause: "Studio is asleep.") == nil)
        wait.tick(online: false)
        #expect(wait.line(gateway: "Studio", cause: "Studio is asleep.") == "Waiting for Bot Mode on Studio…")
        for _ in 0..<19 { wait.tick(online: false) }
        #expect(wait.offlineFor == .seconds(29))
        #expect(wait.line(gateway: "Studio", cause: "Studio is asleep.") == "Waiting for Bot Mode on Studio…")
        wait.tick(online: false)
        #expect(wait.line(gateway: "Studio", cause: "Studio is asleep.") == "Waiting for Bot Mode on Studio… Studio is asleep.")
        // Without a cause it keeps the waiting line alone.
        #expect(wait.line(gateway: "Studio", cause: nil) == "Waiting for Bot Mode on Studio…")
        // Back online, the count starts again.
        wait.tick(online: true)
        #expect(wait.offlineFor == .zero)
        #expect(wait.line(gateway: "Studio", cause: "Studio is asleep.") == nil)
    }

    @Test func aSlowFirstCheckGivesUpAfter20SecondsWithItsCause() {
        #expect(PluginConnectionWait.checkPatience == .seconds(20))
        #expect(PluginConnectionWait.slowCheckLine(gateway: "Studio", cause: nil)
                == "Couldn't check the app's plugins. Studio didn't answer in 20 seconds.")
        #expect(PluginConnectionWait.slowCheckLine(gateway: "Studio", cause: "Bot Mode isn't connected to Studio.")
                == "Couldn't check the app's plugins. Bot Mode isn't connected to Studio.")
    }

    @Test func aRefusedSocketCallIsARefusalWithItsCode() {
        let failure = PluginFailure.of(GatewayRPCError(code: 5026, message: "Git clone failed"), gateway: "Studio")
        #expect(failure.kind == .refused)
        #expect(failure.detail == Problem.Detail(domain: "GatewayRPCError", code: 5026))
        // A method this Hermes doesn't have is a version gap, not Hermes saying no.
        #expect(PluginFailure.of(GatewayRPCError(code: -32601, message: "Method not found"), gateway: "Studio").kind == .lostTouch)
    }

    @Test func aFinishedSentenceIsNeverWrappedAsNotUnderstood() {
        let cause = Problem.pluginCause(HermesError.invalidResponse("Studio isn't connected."), gateway: "Studio")
        #expect(cause == "Studio isn't connected.")
        let notConnected = Problem.pluginsNotConnected(gateway: "Studio")
        #expect(notConnected.headline == "Studio isn't connected")
        #expect(notConnected.actions == [.setUpBotMode, .checkAgain])
        #expect(notConnected.fallback == "Chats still work.")
    }

    @Test func aFailedRestartSaysWhyAndTheCommand() {
        let problem = Problem.pluginRestart(GatewaySocket.Failure.notConnected, gateway: "Studio")
        #expect(problem.headline == "Couldn't restart Studio")
        #expect(problem.cause == "Bot Mode isn't connected to Studio.")
        #expect(problem.fix == ["Or run `hermes gateway restart` on Studio."])
    }

    @Test func aStaleListSaysItsOutOfDate() {
        let problem = Problem.pluginList(GatewaySocket.Failure.notConnected, what: "plugins", gateway: "Studio", stale: true)
        #expect(problem.headline == "Couldn't refresh plugins")
        #expect(problem.fallback == "This is what it had last.")
        #expect(problem.checksAgain)
        #expect(Problem.pluginList(URLError(.timedOut), what: "MCP servers", gateway: "Studio", stale: false).fallback == nil)
    }

    @Test func aRefusedUpdateAndAnUnsavedKeyNameWhatFailed() {
        #expect(Problem.pluginUpdateRefused("Not a git checkout", plugin: "kanban").headline == "Couldn't update kanban")
        #expect(Problem.pluginUpdateRefused(nil, plugin: "kanban").cause == "Hermes didn't say why.")
        #expect(Problem.pluginSecret(GatewaySocket.Failure.notConnected, key: "GITHUB_TOKEN", gateway: "Studio").headline == "Couldn't save GITHUB_TOKEN")
    }

    @Test func aHubReadThatDidntAnswerSaysWhatItCantShowMeanwhile() {
        let problem = Problem.pluginHubUnread(
            GatewaySocket.Failure.notConnected, what: "Studio’s system", gateway: "Studio",
            fallback: "Suggestions aren’t checked against its system or Hermes version until then.")
        #expect(problem.id == "plugin.hubUnread")
        #expect(problem.headline == "Couldn't check Studio’s system")
        #expect(problem.cause == "Bot Mode isn't connected to Studio.")
        #expect(problem.fallback == "Suggestions aren’t checked against its system or Hermes version until then.")
        #expect(problem.checksAgain)
    }

    @Test func aLookUpThatFailedIsNeverNotInTheCatalog() {
        let failed = Problem.catalogLookUp(URLError(.timedOut), name: "kanban", gateway: "Studio")
        #expect(failed.id == "plugin.lookupFailed")
        #expect(failed.headline == "Couldn't look up kanban")
        #expect(failed.checksAgain)
        #expect(failed.id != Problem.notInCatalog("kanban").id)
    }

    @Test func keysThatDidntReloadStaySavedAndTryTheReloadAgain() {
        let problem = Problem.keysNotReloaded(GatewaySocket.Failure.notConnected, gateway: "Studio")
        #expect(problem.id == "plugin.envReload")
        #expect(problem.headline == "Keys saved, but not loaded yet")
        #expect(problem.fix == ["Try again, or restart the gateway on Studio to load them."])
        #expect(problem.actions.first == .tryAgain)
    }

    // MARK: Device permissions (§12)

    @Test func restrictedIsNotDenied() {
        let denied = Problem.permission("Camera", restricted: false, path: "Settings → Hermes → Camera", device: .iphone)
        #expect(denied.headline == "Camera is off for Hermes")
        #expect(denied.opensSettings)
        #expect(denied.path == "Settings → Hermes → Camera")

        let restricted = Problem.permission("Camera", restricted: true, path: "Settings → Hermes → Camera", device: .ipad)
        #expect(restricted.headline == "Camera is blocked on this iPad by Screen Time or a profile")
        #expect(!restricted.opensSettings)
        #expect(restricted.path?.contains("Settings → Hermes") == false)
    }
}
