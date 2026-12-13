import Foundation
import Testing
@testable import HermesKit

/// Apps & Tools, MCP servers and the catalog say what didn't happen, why and the fix
/// (`docs/errors.md` §11.1 to §11.3).
@Suite("Problems in Apps & Tools")
struct ProblemAppsAndToolsTests {
    private func rpc(_ code: Int, _ message: String, reason: String? = nil) -> GatewayRPCError {
        GatewayRPCError(code: code, message: message, data: reason.map { .object(["reason": .string($0)]) })
    }

    // MARK: A step that didn't go through (§11.2)

    @Test func aReasonHermesGaveKeepsItsLineAndOffersTryAgainOnlyWhenItAsks() {
        let failed = Problem.appsStep(rpc(4001, "upstream", reason: "CONNECTOR_REQUEST_FAILED"),
                                      headline: "Couldn't connect Gmail", gateway: "Studio")
        #expect(failed.id == "conn.appReason")
        #expect(failed.headline == "Couldn't connect Gmail")
        #expect(failed.cause == ConnectorErrorReason.connectorRequestFailed.line)
        #expect(failed.actions == [.tryAgain, .copyDetails])
        #expect(failed.detail == Problem.Detail(domain: "GatewayRPCError", code: 4001, method: "CONNECTOR_REQUEST_FAILED"))

        let notOwner = Problem.appsStep(rpc(4002, "no", reason: "NOT_OWNER"), headline: "Couldn't connect Gmail",
                                        gateway: "Studio", undone: true)
        #expect(notOwner.id == "conn.refusedChange")
        #expect(notOwner.cause == ConnectorErrorReason.notOwner.line + " It's back as it was.")
        #expect(notOwner.actions == [.copyDetails])
    }

    @Test func onlyTheReasonsThatSayTryAgainAskForIt() {
        #expect(ConnectorErrorReason.invalidParams.asksToTryAgain)
        #expect(ConnectorErrorReason.connectorRequestFailed.asksToTryAgain)
        #expect(!ConnectorErrorReason.notOwner.asksToTryAgain)
        #expect(!ConnectorErrorReason.connectorNotFound.asksToTryAgain)
    }

    @Test func aReasonTheAppDoesntKnowKeepsHermesFirstLine() {
        let unknown = Problem.appsStep(rpc(4100, "Quota spent\nmore", reason: "SOMETHING_NEW"),
                                       headline: "Couldn't connect Gmail", gateway: "Studio")
        #expect(unknown.id == "conn.appUnknown")
        #expect(unknown.cause == "Quota spent")
        #expect(unknown.actions == [.copyDetails])
        #expect(unknown.detail == Problem.Detail(domain: "GatewayRPCError", code: 4100, method: "SOMETHING_NEW"))

        let silent = Problem.appsStep(rpc(4100, ""), headline: "Couldn't remove it", gateway: "Studio", undone: true)
        #expect(silent.id == "conn.refusedChange")
        #expect(silent.cause == "Hermes didn't say why. It's back as it was.")
    }

    @Test func aPluginStepKeepsItsVerbAndALostConnectionOffersTryAgain() {
        let refused = Problem.appsStep(PluginFailure.refused("disk full").doing(.remove), headline: "Couldn't remove it",
                                       gateway: "Studio", undone: true)
        #expect(refused.id == "plugin.manageIgnored")
        #expect(refused.cause == "disk full It's back as it was.")
        #expect(refused.actions == [.copyDetails])

        let lost = Problem.appsStep(PluginFailure.of(URLError(.timedOut), gateway: "Studio").doing(.update),
                                    headline: "Couldn't update it", gateway: "Studio", undone: true)
        #expect(lost.id == "plugin.updateFailed")
        #expect(lost.cause?.contains("It's back as it was.") == false, "only an answer from Hermes undoes the change")
        #expect(lost.actions == [.tryAgain, .copyDetails])
    }

    @Test func aFailureToReachHermesNeverBlamesIt() {
        let problem = Problem.appsStep(URLError(.notConnectedToInternet), headline: "Couldn't connect Gmail", gateway: "Studio")
        #expect(problem.id == "plugin.manageThrows")
        #expect(problem.cause?.hasPrefix("Hermes didn't") == false)
        #expect(problem.actions == [.tryAgain, .copyDetails])
    }

    @Test func noConnectionOffersBotModeAndSaysChatsStillWork() {
        let problem = Problem.appsNotConnected(gateway: "Studio")
        #expect(problem.id == "conn.notConnected")
        #expect(problem.headline == "Studio isn't connected")
        #expect(problem.actions == [.setUpBotMode, .checkAgain])
        #expect(problem.fallback == "Chats still work.")
    }

    @Test func turnOnGivesTheCommandToRunInstead() {
        let problem = Problem.appsTurnOn(URLError(.timedOut), gateway: "Studio")
        #expect(problem.id == "conn.turnOnFailed")
        #expect(problem.fix == ["Or run `hermes config set tools.connectors.enabled true` on Studio."])
        #expect(problem.actions == [.tryAgain, .copySteps, .copyDetails])
    }

    @Test func aSignInThatDidntFinishSaysHowItEnded() {
        let cancelled = Problem.signIn(.cancelled, to: "Gmail", gateway: "Studio")
        #expect(cancelled.id == "conn.oauthFailed")
        #expect(cancelled.headline == "Sign-in was cancelled")
        #expect(cancelled.cause == "The browser closed before the sign-in to Gmail finished.")
        #expect(cancelled.actions == [.tryAgain])

        let refused = Problem.signIn(.refused("access_denied"), to: "Nous", nous: true, gateway: "Studio")
        #expect(refused.id == "conn.nousSignIn")
        #expect(refused.headline == "Couldn't sign in to Nous")
        #expect(refused.cause == "access_denied")

        let silent = Problem.signIn(.refused(""), to: "Linear", gateway: "Studio")
        #expect(silent.headline == "Linear didn't finish signing in")
        #expect(silent.cause == "It didn't say why.")

        let failed = Problem.signIn(.failed(URLError(.timedOut)), to: "Linear", gateway: "Studio")
        #expect(failed.headline == "Linear didn't finish signing in")
        #expect(failed.id == "plugin.manageThrows")
    }

    @Test func anUnsavedKeyAsksToBeAddedAgainNeverRetried() {
        let problem = Problem.toolsetKeySave(rpc(4100, "bad key"), toolset: "Web search", gateway: "Studio")
        #expect(problem.id == "tool.keySave")
        #expect(problem.headline == "Couldn't save the key for Web search")
        #expect(problem.cause == "bad key Add it again.")
        #expect(problem.actions == [.copyDetails])
    }

    @Test func anUnreadBlockSaysSoInsteadOfAskingToSignIn() {
        let problem = Problem.appsUnread(URLError(.timedOut), gateway: "Studio")
        #expect(problem.id == "conn.blockUnread")
        #expect(problem.headline == "Couldn't check Studio's apps")
        #expect(problem.actions == [.checkAgain, .copyDetails])
    }

    @Test func aPluginTheCatalogLacksSaysWhichCatalog() {
        let problem = Problem.notInCatalog("acme")
        #expect(problem.id == "plugin.notInCatalog")
        #expect(problem.headline == "acme isn't in the Hermes catalog")
        #expect(problem.actions == [.checkAgain])
    }

    @Test func eachAccountStateHasItsOwnTagAndTitle() {
        #expect(ConnectorStatus.expired.attentionTag == "Signed out")
        #expect(ConnectorStatus.revoked.attentionTag == "Access removed")
        #expect(ConnectorStatus.failed.attentionTag == "Sign-in failed")
        #expect(ConnectorStatus.active.attentionTag == nil)
        #expect(ConnectorStatus.revoked.attentionTitle(app: "Gmail") == "Gmail removed Hermes's access")
        #expect(ConnectorStatus.failed.attentionTitle(app: "Gmail") == "Signing in to Gmail didn't finish")
        #expect(ConnectorStatus.expired.attentionTitle(app: "Gmail") == "Gmail signed Hermes out")
    }

    // MARK: MCP servers (§11.2)

    @Test func aTestWithoutOkIsUnknownNeverFailed() {
        let silent = McpTestResult(json: .object(["tools": .array([])]))
        #expect(!silent.answered)
        #expect(!silent.failed)

        let failed = McpTestResult(json: .object(["ok": .bool(false), "error": .string("Connection refused")]))
        #expect(failed.answered && failed.failed)
        #expect(failed.cause(gateway: "Studio") == "Studio couldn't reach it: the connection was refused.")
    }

    @Test func aFailedTestNamesItsCause() {
        func cause(_ error: String?, oauth: Bool = false) -> String {
            McpTestResult(ok: false, error: error, oauthNeeded: oauth).cause(gateway: "Studio")
        }
        #expect(cause(nil, oauth: true) == "It needs you to sign in before Hermes can use it.")
        #expect(cause("Read timed out") == "It didn't answer Studio in time.")
        #expect(cause("HTTP 401 Unauthorized") == "It turned down the key. Update the API key and test again.")
        #expect(cause("npx: command not found") == "Studio couldn't start its command. Check that it's installed there.")
        #expect(cause("boom") == "It didn't connect, and didn't say why.")
    }

    // MARK: A plugin's servers (§11.3 plugin.rowProblem)

    @Test func aPluginRowSaysOneProblemOrHowMany() throws {
        func plugin(_ servers: [(String, String, String)]) throws -> HermesPlugin {
            try #require(HermesPlugin(json: .object([
                "name": .string("xcode"),
                "servers": .array(servers.map { .object(["name": .string($0.0), "state": .string($0.1), "sentence": .string($0.2)]) }),
            ])))
        }
        #expect(try plugin([("xcode", "connected", "")]).problem == nil)
        #expect(try plugin([("xcode", "unknown", "")]).problem == nil)
        let one = try plugin([("xcode", "app_not_running", "Xcode isn't running on Studio"), ("git", "connected", "")])
        #expect(one.problemServers.map(\.name) == ["xcode"])
        #expect(one.problem == "Xcode isn't running on Studio")
        #expect(try plugin([("xcode", "missing_app", "")]).problem == "xcode isn't connected")
        let two = try plugin([("xcode", "missing_app", "a"), ("sim", "version_too_old", "b")])
        #expect(two.problem == "2 of its MCP servers need attention")
    }

    // MARK: The catalog (§11.1 plugin.catalogUnread)

    @Test func aCatalogFailureNamesItsCause() {
        #expect(PluginCatalogFailure(URLError(.notConnectedToInternet)) == .offline)
        #expect(PluginCatalogFailure(URLError(.cannotFindHost)) == .notFound)
        #expect(PluginCatalogFailure(URLError(.timedOut)) == .timedOut)
        #expect(PluginCatalogFailure(URLError(.cannotParseResponse)) == .unreadable)
        #expect(PluginCatalogFailure(URLError(.badURL)) == .other)
        #expect(PluginCatalogFailure(PluginCatalogFailure.status(503)) == .status(503))
        #expect(PluginCatalogFailure(CocoaError(.propertyListReadCorrupt)) == .unreadable)
        #expect(PluginCatalogFailure.status(503).cause == "The catalog answered 503.")
        #expect(PluginCatalogFailure.offline.cause == "This device is offline.")
    }

    @Test func theStoreKeepsWhyItFailedUntilARefreshWorks() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Tools/mock-hermes/plugin-catalog.json").standardizedFileURL)
        let answers = Answers()
        let store = PluginCatalogStore(cacheFile: nil) { _ in
            if await answers.fail { throw URLError(.timedOut) }
            return data
        }
        #expect(await store.catalog() == nil)
        #expect(await store.failure == .timedOut)
        await answers.set(fail: false)
        #expect(await store.catalog() == nil, "a failed fetch isn't retried within the minute")
        #expect(await store.catalog(refresh: true)?.entries.count == 20, "Check Again goes even within the minute")
        #expect(await store.failure == nil)
    }
}

private actor Answers {
    var fail = true
    func set(fail: Bool) { self.fail = fail }
}
