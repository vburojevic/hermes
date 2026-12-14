import Foundation
import Testing
@testable import HermesKit

private func row(_ name: String, version: String, status: String = "enabled") -> HermesPlugin {
    HermesPlugin(json: .object(["name": .string(name), "key": .string(name), "version": .string(version),
                                "source": .string("git"), "status": .string(status)]))!
}

private actor Calls {
    var list: [(method: String, params: [String: JSONValue])] = []
    func add(_ method: String, _ params: [String: JSONValue]) { list.append((method, params)) }
}

@Suite("The app's Hermes plugins")
struct AppPluginsTests {
    private let push = AppPlugin.push

    @Test func everyPluginIsPinnedToAFullCommit() {
        for plugin in AppPlugin.all {
            #expect(plugin.ref.count == 40 && plugin.ref.allSatisfy(\.isHexDigit), "Hermes refuses a ref that isn't a full SHA")
            #expect(AppPlugin.version(plugin.version, isAtLeast: plugin.minimumVersion), "the pinned commit must satisfy its own minimum")
            #expect(plugin.repo.split(separator: "/").count == 2)
        }
    }

    /// Widgets 1.7.0 takes the rich-media render names in `client` with 1.6.1's access, 1.6.1 reads
    /// compacted chats through Hermes's storage interface with 1.6.0's, and 1.6.0 added the `client`
    /// command with 1.5.0's, so a gateway with any of them updates to it without the consent card.
    @Test func widgetsUpdateQuietlyTo170() {
        let widgets = AppPlugin.widgets
        #expect(widgets.version == "1.7.0" && widgets.minimumVersion == "1.7.0")
        #expect(widgets.ref == "69fa1c3a3fc3b1eb5ec41d3b42790413aa69566f")
        #expect(widgets.state(in: [row("hermes-app-widgets", version: "1.6.1")]) == .outdated(version: "1.6.1"))
        #expect(widgets.state(in: [row("hermes-app-widgets", version: "1.6.0")]) == .outdated(version: "1.6.0"))
        #expect(widgets.state(in: [row("hermes-app-widgets", version: "1.5.0")]) == .outdated(version: "1.5.0"))
        #expect(widgets.widening(from: "1.6.1") == nil, "1.7.0 asks for no more access than 1.6.1")
        #expect(widgets.widening(from: "1.6.0") == nil, "nor than 1.6.0")
        #expect(widgets.widening(from: "1.5.0") == nil, "nor than 1.5.0")
        #expect(widgets.widening(from: "1.4.0") == nil, "nor than 1.4.0")
        #expect(widgets.state(in: [row("hermes-app-widgets", version: "1.7.0")]) == .current(version: "1.7.0"))
    }

    @Test func versionsCompareByNumber() {
        #expect(AppPlugin.version("1.0.0", isAtLeast: "1.0.0"))
        #expect(AppPlugin.version("1.10.0", isAtLeast: "1.9.2"))
        #expect(AppPlugin.version("2", isAtLeast: "1.9"))
        #expect(AppPlugin.version("1.0", isAtLeast: "1.0.0"))
        #expect(!AppPlugin.version("1.0.0", isAtLeast: "1.0.1"))
        #expect(AppPlugin.version("1.1.0-beta", isAtLeast: "1.1.0"))
        #expect(!AppPlugin.version("", isAtLeast: "1.0.0"))
        #expect(!AppPlugin.version("dev", isAtLeast: "1.0.0"))
    }

    /// Missing or older is installed; newer (another device's app) and turned off are left alone.
    @Test func eachProfileGetsAState() {
        #expect(push.state(in: []) == .missing)
        #expect(push.state(in: [row("other", version: "9")]) == .missing)
        #expect(push.state(in: [row("hermes-app-push", version: push.version)]) == .current(version: push.version))
        #expect(push.state(in: [row("hermes-app-push", version: "1.0.0")]) == .outdated(version: "1.0.0"))
        #expect(push.state(in: [row("hermes-app-push", version: "3.0.0")]) == .current(version: "3.0.0"))
        #expect(push.state(in: [row("hermes-app-push", version: push.version, status: "not enabled")]) == .off)
        let old = AppPlugin(name: "hermes-app-push", repo: push.repo, ref: push.ref, version: "1.2.0", minimumVersion: "1.2.0")
        #expect(old.state(in: [row("hermes-app-push", version: "1.0.0")]) == .outdated(version: "1.0.0"))
        #expect(old.state(in: [row("hermes-app-push", version: "1.0.0", status: "not enabled")]) == .outdated(version: "1.0.0"))
    }

    @Test func thePlanInstallsTheRootFirstAndReplacesOlderCopies() async {
        let newer = AppPlugin(name: "hermes-app-push", repo: push.repo, ref: push.ref, version: "1.1.0", minimumVersion: "1.1.0")
        let installed: [String: [HermesPlugin]] = [
            "ops": [row("hermes-app-push", version: "1.0.0")],
            "writer": [row("hermes-app-push", version: "1.1.0")],
            "default": [],
        ]
        let survey = await AppPluginsSurvey.read(profiles: ["ops", "writer", "default", "scout"], plugins: [newer], gateway: "Studio") { profile in
            if profile == "scout" { throw GatewayRPCError(code: 4064, message: "profile 'scout' not found") }
            return installed[profile] ?? []
        }
        #expect(survey.plan().map(\.profile) == ["default", "ops"])
        #expect(survey.plan().map(\.replaces) == [false, true])
        #expect(survey.failures.keys.sorted() == ["scout"])
        #expect(survey.profilesWith(newer) == ["writer"])
        #expect(!survey.isCurrent)

        let done = await AppPluginsSurvey.read(profiles: ["default"], plugins: [newer], gateway: "Studio") { _ in [row("hermes-app-push", version: "1.1.0")] }
        #expect(done.isCurrent && done.plan().isEmpty)
    }

    /// The client announcement picks its render names from the installed widgets version, so the survey
    /// gives that version for a current or older copy and nothing when the copy is missing, off or unread.
    @Test func theSurveyGivesEachProfilesInstalledVersion() async {
        let widgets = AppPlugin(name: "hermes-app-widgets", repo: "owner/hermes-app-widgets", ref: push.ref,
                                version: "1.6.1", minimumVersion: "1.6.1")
        let installed: [String: [HermesPlugin]] = [
            "default": [row("hermes-app-widgets", version: "1.7.0")],
            "ops": [row("hermes-app-widgets", version: "1.6.0")],
            "writer": [row("hermes-app-widgets", version: "1.6.1", status: "not enabled")],
            "scout": [],
        ]
        let survey = await AppPluginsSurvey.read(profiles: ["default", "ops", "writer", "scout", "gone"],
                                                 plugins: [widgets], gateway: "Studio") { profile in
            if profile == "gone" { throw GatewayRPCError(code: 4064, message: "profile 'gone' not found") }
            return installed[profile] ?? []
        }
        #expect(survey.version(of: widgets, in: "default") == "1.7.0")
        #expect(survey.version(of: widgets, in: "ops") == "1.6.0")
        #expect(survey.version(of: widgets, in: "writer") == nil)
        #expect(survey.version(of: widgets, in: "scout") == nil)
        #expect(survey.version(of: widgets, in: "gone") == nil)
    }

    /// A read its caller stopped records no failure: a stopped check isn't a profile that
    /// couldn't be read (`docs/errors.md` §11.1 `plugin.gapFailed`).
    @Test func aReadStoppedPartwayRecordsNoFailure() async {
        let push = push
        let survey = await Task {
            await AppPluginsSurvey.read(profiles: ["default", "ops"], plugins: [push], gateway: "Studio") { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
        }.value
        #expect(survey.failures.isEmpty)
        #expect(survey.entries.isEmpty)
    }

    /// Keeping current leaves a copy someone turned off; the person's Install or Turn On turns it on.
    @Test func aCopyTurnedOffIsTurnedOnOnlyWhenAsked() async {
        let survey = await AppPluginsSurvey.read(profiles: ["default", "ops"], plugins: [push], gateway: "Studio") { profile in
            [row("hermes-app-push", version: push.version, status: profile == "default" ? "not enabled" : "enabled")]
        }
        #expect(survey.plan().isEmpty)
        #expect(survey.fixes.map(\.action) == [.turnOn])
        #expect(survey.profilesToFix == ["default"])
        #expect(!survey.isCurrent)
    }

    /// Settings → Setup shows the first thing to fix: missing, then older, then off, then the restart.
    @Test func statusNamesWhatToFixFirst() {
        func survey(_ states: [String: AppPluginState]) -> AppPluginsSurvey {
            AppPluginsSurvey(entries: states.sorted { $0.key < $1.key }.map { .init(profile: $0.key, plugin: push, state: $0.value) })
        }
        let current = AppPluginState.current(version: push.version)
        #expect(AppPluginStatus.of(push, in: survey(["default": current, "ops": .missing, "writer": .off]), restartPending: true)
                == .missing(profiles: ["ops"]))
        #expect(AppPluginStatus.of(push, in: survey(["default": .off, "ops": .outdated(version: "1.0.0")]), restartPending: false)
                == .outdated(profiles: ["ops"]))
        #expect(AppPluginStatus.of(push, in: survey(["default": .off, "ops": current]), restartPending: true) == .off(profiles: ["default"]))
        #expect(AppPluginStatus.of(push, in: survey(["default": current]), restartPending: true) == .restartPending)
        let ready = AppPluginStatus.of(push, in: survey(["default": current, "ops": current]), restartPending: false)
        #expect(ready == .current(profiles: ["default", "ops"]) && ready.isReady)
        #expect(AppPluginStatus.of(push, in: survey(["default": current]), restartPending: false,
                                   installFailures: ["ops": .refused("already exists")]) == .failed("already exists"))
        // A profile that couldn't be read is never Ready and never "Hermes didn't install it".
        let unread = AppPluginsSurvey(entries: [], failures: ["scout": .notConnected(gateway: "Studio", reading: true)])
        #expect(AppPluginStatus.of(push, in: unread, restartPending: false) == .failed("Couldn't check plugins in scout"))
        // A read Hermes refused says the same, never the raw refusal.
        let refused = AppPluginsSurvey(entries: [], failures: ["writer": .refused("[Errno 13] Permission denied: 'plugins'")])
        #expect(AppPluginStatus.of(push, in: refused, restartPending: false, title: { _ in "Ada" })
                == .failed("Couldn't check plugins in Ada"))
        let dropped = PluginFailure.notConnected(gateway: "Studio")
        #expect(AppPluginStatus.of(push, in: survey(["default": current]), restartPending: false,
                                   installFailures: ["ops": dropped]) == .failed("Bot Mode isn't connected to Studio."))
    }

    /// Turning on is plugins.manage toggle in that profile, not a reinstall.
    @Test func turningOnTogglesInTheProfile() async throws {
        let calls = Calls()
        let client = ConnectionsClient(profile: "default") { method, params in
            await calls.add(method, params)
            return .object(["ok": .bool(true), "name": .string(AppPlugin.push.name)])
        }
        _ = try await client.apply(AppPluginsSurvey.Step(profile: "default", plugin: push, action: .turnOn))
        let sent = await calls.list
        #expect(sent.count == 1)
        #expect(sent[0].params["action"]?.stringValue == "toggle")
        #expect(sent[0].params["key"]?.stringValue == "hermes-app-push")
        #expect(sent[0].params["enable"]?.boolValue == true)
        #expect(sent[0].params["profile"]?.stringValue == "default")
    }

    /// The install is pinned, scoped to the profile, and forced only over an older copy.
    @Test func installSendsTheRepoPinAndProfile() async throws {
        let calls = Calls()
        let client = ConnectionsClient(profile: "ops") { method, params in
            await calls.add(method, params)
            return .object(["ok": .bool(true), "restart_required": .bool(false), "name": .string("hermes-app-push")])
        }
        _ = try await client.install(push, replacing: false)
        _ = try await client.install(push, replacing: true)
        let sent = await calls.list
        #expect(sent.map(\.method) == ["plugins.manage", "plugins.manage"])
        let first = sent[0].params
        #expect(first["action"]?.stringValue == "install")
        #expect(first["repo"]?.stringValue == "vburojevic/hermes-app-push")
        #expect(first["ref"]?.stringValue == push.ref)
        #expect(first["profile"]?.stringValue == "ops")
        #expect(first["enable"]?.boolValue == true)
        #expect(first["force"] == nil)
        #expect(sent[1].params["force"]?.boolValue == true)
    }
}
