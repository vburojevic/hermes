import Foundation
import Testing
@testable import HermesKit

@Suite("Setup states")
struct SetupStatusTests {
    @Test func notSetUpComesFirstAndReadyLast() {
        let statuses = [
            SetupStatus(id: "a", state: .ready, title: "A"),
            SetupStatus(id: "b", state: .unknown, title: "B"),
            SetupStatus(id: "c", state: .notSetUp, title: "C"),
            SetupStatus(id: "d", state: .limited, title: "D"),
            SetupStatus(id: "e", state: .notSetUp, title: "E"),
        ]
        #expect(statuses.sortedForAttention.map(\.id) == ["c", "e", "d", "b", "a"])
        #expect(statuses.needingAttention == 3)
    }

    @Test func stepsShowUnlessChecking() {
        let steps = [SetupStep.updateHermes]
        #expect(SetupStatus(id: "x", state: .notSetUp, title: "X", steps: steps).showsSteps)
        #expect(SetupStatus(id: "x", state: .limited, title: "X", steps: steps).showsSteps)
        #expect(SetupStatus(id: "x", state: .unknown, title: "X", steps: steps).showsSteps)
        #expect(SetupStatus(id: "x", state: .ready, title: "X", steps: steps).showsSteps)
        #expect(!SetupStatus(id: "x", state: .checking, title: "X", steps: steps).showsSteps)
        #expect(!SetupStatus(id: "x", state: .notSetUp, title: "X").showsSteps)
    }

    @Test func everyStateIsAWordAndASymbol() {
        let expected: [(SetupStatus.State, String, String?)] = [
            (.ready, "Ready", "checkmark.circle.fill"),
            (.limited, "Partly set up", "exclamationmark.circle.fill"),
            (.notSetUp, "Not set up", "circle.dashed"),
            (.unknown, "Can't check", "questionmark.circle"),
            // A spinner stands in for the symbol while checking.
            (.checking, "Checking…", nil),
        ]
        for (state, word, symbol) in expected {
            #expect(state.word == word)
            #expect(state.symbol == symbol)
        }
    }

    @Test func aRowReadsItsNameStateAndLine() {
        let memory = SetupStatus(id: "memory", state: .limited, title: "Memory",
                                 detail: "Honcho isn't set up on Studio Mac.", fallback: "Built-in memory until it is.")
        #expect(memory.line == "Honcho isn't set up on Studio Mac.")
        #expect(memory.spokenLabel == "Memory, Partly set up, Honcho isn't set up on Studio Mac.")

        let fallbackOnly = SetupStatus(id: "talk", state: .limited, title: "Talk", fallback: "Uses this iPhone's voice.")
        #expect(fallbackOnly.line == "Uses this iPhone's voice.")

        let checking = SetupStatus.checking(id: "models", title: "Models")
        #expect(checking.line == nil)
        #expect(checking.spokenLabel == "Models, Checking…")
    }

    @Test func aRowOffersItsFixOnlyWhileThereIsSomethingToFix() {
        let fix = SetupFix(title: "Turn On")
        #expect(SetupStatus(id: "x", state: .notSetUp, title: "X", fix: fix).offersFix)
        #expect(SetupStatus(id: "x", state: .limited, title: "X", fix: fix).offersFix)
        #expect(SetupStatus(id: "x", state: .unknown, title: "X", fix: fix).offersFix)
        #expect(!SetupStatus(id: "x", state: .ready, title: "X", fix: fix).offersFix)
        #expect(!SetupStatus(id: "x", state: .checking, title: "X", fix: fix).offersFix)
        #expect(!SetupStatus(id: "x", state: .notSetUp, title: "X").offersFix)
    }

    @Test func theCountComesFromOneListAndWaitsForTheFirstCheck() {
        let ready = SetupStatus(id: "a", state: .ready, title: "A")
        let missing = SetupStatus(id: "b", state: .notSetUp, title: "B")
        let partly = SetupStatus(id: "c", state: .limited, title: "C")
        let unknown = SetupStatus(id: "d", state: .unknown, title: "D")
        #expect(SetupSummary.text([missing, partly], hasChecked: false) == "Checking…")
        #expect(SetupSummary.text([ready, unknown], hasChecked: true) == "Everything is set up")
        #expect(SetupSummary.text([ready, missing, unknown], hasChecked: true) == "1 thing to set up")
        #expect(SetupSummary.text([ready, missing, partly], hasChecked: true) == "2 things to set up")
    }

    @Test func checkAgainDimsOnTheFirstCheckAndSpinsOnLaterOnes() {
        let first = SetupCheckPhase(hasChecked: false, isChecking: true)
        #expect(first == .firstCheck)
        #expect(!first.canCheck && !first.showsSpinner)
        // Before the first check has started, it's still the first check.
        #expect(SetupCheckPhase(hasChecked: false, isChecking: false) == .firstCheck)

        let again = SetupCheckPhase(hasChecked: true, isChecking: true)
        #expect(again == .checkingAgain)
        #expect(!again.canCheck && again.showsSpinner)

        let idle = SetupCheckPhase(hasChecked: true, isChecking: false)
        #expect(idle == .idle)
        #expect(idle.canCheck && !idle.showsSpinner)
    }

    @Test func docsPagesLiveUnderTheDocsRoot() {
        #expect(HermesDocs.page("user-guide/bot-mode").absoluteString
            == "https://hermes-agent.nousresearch.com/docs/user-guide/bot-mode")
        #expect(HermesDocs.page("user-guide/features/kanban").absoluteString
            == "https://hermes-agent.nousresearch.com/docs/user-guide/features/kanban")
    }
}

@Suite("Gateway setup checks")
struct GatewaySetupTests {
    static let backend = Problem.Context(URL(string: "http://studio.local:9119")!, place: .backend, name: "Studio Mac", device: .iphone)
    static let timedOut = Problem.of(HermesError.unreachable(host: "studio.local", reason: .timedOut), in: backend)

    private func facts(_ botMode: GatewaySetupFacts.BotMode = .online, config: JSONValue? = nil) -> GatewaySetupFacts {
        var facts = GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: botMode)
        facts.config = config
        facts.botCount = 3
        facts.version = "0.21.6"
        return facts
    }

    private func config(_ text: String) -> JSONValue {
        JSONValue.parse(Data(text.utf8))!
    }

    @Test func botModeStates() {
        #expect(GatewaySetup.botMode(facts(.notLinked)).state == .notSetUp)
        #expect(GatewaySetup.botMode(facts(.notLinked)).fix != nil)
        #expect(GatewaySetup.botMode(facts(.notLinked)).steps.first?.command == "hermes serve")
        #expect(GatewaySetup.botMode(facts(.stopped(Problem.botSignInMissing(in: Self.backend)))).fix?.title == "Sign In…")
        let offline = GatewaySetup.botMode(facts(.stopped(Self.timedOut)))
        #expect(offline.state == .unknown)
        #expect(offline.detail?.hasPrefix(Self.timedOut.message) == true)
        // Retrying is the row's own Check Again, never a fix that opens Edit Gateway.
        #expect(offline.fix == nil)
        #expect(GatewaySetup.botMode(facts()).state == .ready)
        #expect(GatewaySetup.botMode(facts()).detail == "Linked · 3 Bots")
    }

    @Test func checkAgainConnectsAStoppedBotModeAgain() {
        // A refused sign-in sends nothing until the person asks: Check Again lifts the stop.
        #expect(GatewaySetupFacts.BotMode.stopped(Problem.botRefused(in: Self.backend)).checkAgainReconnects)
        #expect(GatewaySetupFacts.BotMode.stopped(Self.timedOut).checkAgainReconnects)
        // Nothing to lift: a link that's up or on its way isn't dropped, and there's none to try.
        #expect(!GatewaySetupFacts.BotMode.online.checkAgainReconnects)
        #expect(!GatewaySetupFacts.BotMode.connecting.checkAgainReconnects)
        #expect(!GatewaySetupFacts.BotMode.notLinked.checkAgainReconnects)
    }

    @Test func botModeFeaturesSayWhatTheyNeed() {
        for check in [GatewaySetup.memory, GatewaySetup.board, GatewaySetup.projects, GatewaySetup.learned, GatewaySetup.groupChats] {
            let status = check(facts(.notLinked))
            #expect(status.state == .notSetUp)
            #expect(status.fix?.title == "Link Bot Mode…")
            #expect(check(facts(.connecting)).state == .checking)
            #expect(check(facts(.stopped(Self.timedOut))).state == .unknown)
        }
        let search = GatewaySetup.search(facts(.notLinked))
        #expect(search.state == .limited)
        #expect(search.fallback == "Search finds chats by their titles.")
    }

    @Test func hermesVersion() {
        var tooOld = facts()
        tooOld.gatewayTooOld = true
        #expect(GatewaySetup.hermes(tooOld).state == .notSetUp)
        #expect(GatewaySetup.hermes(tooOld).steps.map(\.command) == ["hermes update", "hermes gateway restart"])
        #expect(GatewaySetup.hermes(facts()).detail == "Version 0.21.6")
        var behind = facts()
        behind.update = .init(json: config(#"{"behind": 12, "can_apply": true, "update_command": "hermes update"}"#))
        let update = GatewaySetup.hermes(behind)
        #expect(update.state == .ready)
        #expect(update.showsSteps)
        #expect(update.detail == "Version 0.21.6 · an update is available")
        #expect(update.fix?.title == "Update Hermes…")
        #expect(update.steps.map(\.text) == ["Or on Studio Mac:"])
        var container = facts()
        container.update = .init(json: config(#"{"behind": -1, "can_apply": false, "update_command": "docker pull nousresearch/hermes-agent:latest"}"#))
        #expect(GatewaySetup.hermes(container).fix == nil)
        #expect(GatewaySetup.hermes(container).steps.map(\.command) == ["docker pull nousresearch/hermes-agent:latest"])
        var unknown = facts()
        unknown.version = nil
        #expect(GatewaySetup.hermes(unknown).state == .unknown)
    }

    @Test func hermesWhileTheAppUpdatesIt() {
        var run = facts()
        run.update = .init(json: config(#"{"behind": 12, "can_apply": true, "update_command": "hermes update"}"#))
        run.updateRun = .running
        let running = GatewaySetup.hermes(run)
        #expect(running.detail == "Version 0.21.6 · updating…")
        #expect(running.fallback == nil)
        #expect(running.fix == nil)
        run.updateRun = .finished(.updated(version: "0.22.0"))
        #expect(GatewaySetup.hermes(run).detail == "Version 0.22.0")
        run.updateRun = .finished(.owes(followups: "restart gateway (still draining)", userAction: nil))
        #expect(GatewaySetup.hermes(run).state == .limited)
        #expect(GatewaySetup.hermes(run).fix?.title == "Update Again…")
        run.updateRun = .finished(.owes(followups: "", userAction: "stash: run git stash pop in ~/.hermes/hermes-agent"))
        #expect(GatewaySetup.hermes(run).fix == nil)
        #expect(GatewaySetup.hermes(run).steps.map(\.text) == ["stash: run git stash pop in ~/.hermes/hermes-agent"])
        run.updateRun = .finished(.failed(exitCode: 1, lastLine: "error: Your local changes would be overwritten"))
        #expect(GatewaySetup.hermes(run).fallback == "error: Your local changes would be overwritten")
        #expect(GatewaySetup.hermes(run).fix?.title == "Try Again…")
        run.updateRun = .lostTouch
        #expect(GatewaySetup.hermes(run).state == .unknown)
        run.updateRun = .refused(message: "Hermes updates are managed outside this dashboard.", command: nil)
        #expect(GatewaySetup.hermes(run).fallback == "Hermes updates are managed outside this dashboard.")
        #expect(GatewaySetup.hermes(run).fix == nil)
    }

    @Test func models() {
        var none = facts()
        none.providerConfigured = false
        #expect(GatewaySetup.models(none).state == .notSetUp)
        #expect(GatewaySetup.models(none).fix != nil)
        var chatsOnly = facts(.notLinked)
        chatsOnly.usableProviders = 0
        #expect(GatewaySetup.models(chatsOnly).state == .notSetUp)
        #expect(GatewaySetup.models(chatsOnly).fix == nil)
        var ready = facts()
        ready.providerConfigured = true
        ready.defaultModel = "claude-opus-5-5"
        #expect(GatewaySetup.models(ready).detail == "Default: claude-opus-5-5")
        #expect(GatewaySetup.models(facts()).state == .unknown)
    }

    @Test func memoryProviderThatIsntSetUpFallsBackToBuiltIn() {
        var honcho = facts()
        honcho.memory = MemoryStatus(active: "honcho", providers: [MemoryProvider(name: "honcho", status: "needs_config")])
        let status = GatewaySetup.memory(honcho)
        #expect(status.state == .limited)
        #expect(status.steps.first?.command == "hermes memory setup honcho")
        var builtIn = facts()
        builtIn.memory = MemoryStatus()
        #expect(GatewaySetup.memory(builtIn).state == .ready)
        #expect(GatewaySetup.memory(builtIn).detail == "Built-in")
    }

    @Test func checkpoints() {
        #expect(GatewaySetup.checkpoints(facts(config: config(#"{"checkpoints": {"enabled": false}}"#))).state == .notSetUp)
        #expect(GatewaySetup.checkpoints(facts(config: config(#"{"checkpoints": {"enabled": false}}"#))).fix?.title == "Turn On")
        let docker = GatewaySetup.checkpoints(facts(config: config(#"{"checkpoints": {"enabled": true}, "terminal": {"backend": "docker"}}"#)))
        #expect(docker.state == .limited)
        #expect(docker.detail == "Hermes runs commands in docker, where it takes no checkpoints.")
        #expect(GatewaySetup.checkpoints(facts(config: config(#"{"checkpoints": {"enabled": true}, "terminal": {"backend": "ssh"}}"#))).state == .ready)
    }

    @Test func board() {
        var off = facts()
        off.board = .turnedOff
        #expect(GatewaySetup.board(off).fix?.title == "Turn On")
        #expect(GatewaySetup.board(off).steps.first?.command == "hermes plugins enable kanban")
        var missing = facts()
        missing.board = .missing
        #expect(GatewaySetup.board(missing).steps == [.updateHermes])
        var stopped = facts()
        stopped.board = .on
        stopped.gatewayRunning = false
        #expect(GatewaySetup.board(stopped).state == .limited)
        stopped.gatewayRunning = true
        #expect(GatewaySetup.board(stopped).state == .ready)
    }

    @Test func tidying() {
        var off = facts()
        off.curator = CuratorStatus(enabled: false)
        #expect(GatewaySetup.learned(off).state == .limited)
        #expect(GatewaySetup.learned(off).fix?.title == "Turn On")
        var paused = facts()
        paused.curator = CuratorStatus(paused: true)
        #expect(GatewaySetup.learned(paused).fix?.title == "Resume")
        var on = facts()
        on.curator = CuratorStatus()
        #expect(GatewaySetup.learned(on).state == .ready)
    }

    @Test func tasksNeedTheGatewayRunning() {
        var stopped = facts()
        stopped.gatewayRunning = false
        #expect(GatewaySetup.tasks(stopped).state == .notSetUp)
        #expect(GatewaySetup.tasks(stopped).steps.first?.command == "hermes gateway start")
        var running = facts()
        running.gatewayRunning = true
        #expect(GatewaySetup.tasks(running).state == .ready)
    }

    @Test func tasksSayWhenResultsDidntArrive() throws {
        let undelivered = try JSONDecoder().decode(CronJob.self, from: Data(#"{"id": "j1", "name": "Morning brief", "last_status": "delivery_failed", "last_delivery_error": "no home channel"}"#.utf8))
        let failed = try JSONDecoder().decode(CronJob.self, from: Data(#"{"id": "j2", "name": "Backup", "last_status": "error", "last_error": "refused"}"#.utf8))
        var one = facts()
        one.gatewayRunning = true
        one.taskProblems = [undelivered, failed]
        let status = GatewaySetup.tasks(one)
        #expect(status.state == .limited)
        #expect(status.detail == "Morning brief's results didn't arrive: no home channel")
        one.taskProblems = [failed]
        #expect(GatewaySetup.tasks(one).detail == "Backup's last run didn't work: refused")
    }

    @Test func groupChats() {
        let isolated = GatewaySetup.groupChats(facts(config: config(#"{"dashboard": {"turn_isolation": true}}"#)))
        #expect(isolated.state == .notSetUp)
        #expect(isolated.fix != nil)
        var noDriver = facts()
        noDriver.groupDriver = false
        #expect(GatewaySetup.groupChats(noDriver).state == .notSetUp)
        // A check that failed says nothing about the driver: neither Not set up nor Ready.
        var unanswered = facts()
        unanswered.groupDriver = nil
        unanswered.botCount = 2
        #expect(GatewaySetup.groupChats(unanswered).state == .unknown)
        // An older Hermes without group chats: Not set up, with the update.
        var older = facts()
        older.groupDriver = false
        older.groupsMissing = true
        let olderStatus = GatewaySetup.groupChats(older)
        #expect(olderStatus.state == .notSetUp)
        #expect(olderStatus.steps == [.updateHermes])
        var oneBot = facts()
        oneBot.groupDriver = true
        oneBot.botCount = 1
        #expect(GatewaySetup.groupChats(oneBot).state == .limited)
        oneBot.botCount = 2
        #expect(GatewaySetup.groupChats(oneBot).state == .ready)
    }
}

@Suite("Scheduled task problems")
struct TaskProblemTests {
    private func job(_ fields: String) throws -> CronJob {
        try JSONDecoder().decode(CronJob.self, from: Data(#"{"id": "j1", "name": "Brief", \#(fields)}"#.utf8))
    }

    @Test func resultsThatDidntArriveAreNotASuccess() throws {
        let brief = try job(#""last_status": "delivery_failed", "last_delivery_error": "telegram: no home channel set", "last_error": null"#)
        #expect(!brief.hasFailed)
        #expect(brief.deliveryFailed)
        #expect(brief.problem == "telegram: no home channel set")
    }

    @Test func blockedConfigIsAFailure() throws {
        let blocked = try job(#""last_status": "blocked_config", "last_error": "[blocked_config] no API key for openai""#)
        #expect(blocked.hasFailed)
        #expect(!blocked.deliveryFailed)
    }

    @Test func aRunThatNeverStartedKeepsItsReason() throws {
        let missed = try job(#""last_status": "ok", "last_fire_error": {"at": "2026-10-18T07:30:01+02:00", "detail": "connection refused"}"#)
        #expect(missed.missedRun)
        #expect(missed.problem == "connection refused")
        #expect(!(try job(#""last_status": "ok", "last_fire_error": null, "last_delivery_error": """#)).missedRun)
        #expect(!(try job(#""last_status": "ok", "last_delivery_error": """#)).deliveryFailed)
    }

    @Test func routinesReadTheFireErrorsDetail() throws {
        let json = try #require(JSONValue.parse(Data(#"{"job_id": "r1", "name": "[bot:ops] Digest", "deliver": "bot-chat", "schedule": {"display": "every day"}, "enabled": true, "last_status": "blocked_config", "last_fire_error": {"detail": "runner down"}}"#.utf8)))
        let routine = try #require(BotRoutine(json: json))
        #expect(routine.hasFailed)
        #expect(routine.issue == "runner down")
    }
}

@Suite("Provider problems in a turn")
struct ProviderProblemTests {
    private func decode(_ type: String, _ payload: String) -> [TurnEvent] {
        GatewayTurnDecoder.decode(GatewayEvent(type: type, sessionID: "s", seq: 1, payload: JSONValue.parse(payload)!)).map(\.event)
    }

    @Test func aRefusedKeyComesWithTheProviderAndItsVariable() {
        let events = decode("message.complete", #"{"status": "error", "text": "", "error": "Provider authentication failed: 401", "error_surface": {"layer": "auth", "code": "auth", "provider": "anthropic", "provider_label": "Anthropic", "auth_kind": "api_key", "api_key_env": "ANTHROPIC_API_KEY"}}"#)
        #expect(events == [
            .finalText(""),
            .providerFailure(ProviderFailure(layer: "auth", code: "auth", provider: "anthropic", providerLabel: "Anthropic")),
            .providerProblem(ProviderProblem(kind: .key(envVar: "ANTHROPIC_API_KEY"), provider: "anthropic", providerLabel: "Anthropic")),
            .failed("Provider authentication failed: 401"),
        ])
    }

    @Test func otherFailuresCarryNoProblem() {
        let events = decode("message.complete", #"{"status": "error", "text": "", "error": "529 overloaded", "error_surface": {"layer": "provider", "code": "overloaded"}}"#)
        #expect(events == [.finalText(""), .providerFailure(ProviderFailure(layer: "provider", code: "overloaded")), .failed("529 overloaded")])
    }

    @Test func noProviderIsSaidByItsCode() {
        let events = decode("error", #"{"message": "No inference provider configured.", "code": "provider_not_configured"}"#)
        #expect(events == [.providerProblem(ProviderProblem(kind: .notConfigured)), .failed("No inference provider configured.")])
    }

    @Test func anAgentThatCouldNotStartNamesItsProvider() {
        // Hermes 1.0's agent build failure carries the provider's surface on the session `error`.
        let events = decode("error", #"{"message": "Agent init failed: 401", "error_surface": {"layer": "auth", "code": "auth", "provider": "anthropic", "provider_label": "Anthropic", "auth_kind": "api_key", "api_key_env": "ANTHROPIC_API_KEY"}}"#)
        #expect(events == [
            .providerProblem(ProviderProblem(kind: .key(envVar: "ANTHROPIC_API_KEY"), provider: "anthropic", providerLabel: "Anthropic")),
            .failed("Agent init failed: 401"),
        ])
        let overloaded = decode("error", #"{"message": "Agent init failed: 529", "error_surface": {"layer": "provider", "code": "overloaded"}}"#)
        #expect(overloaded == [.failed("Agent init failed: 529")])
    }

    @Test func aSignInComesFromOAuth() {
        let problem = ProviderProblem.from(surface: JSONValue.parse(#"{"layer": "auth", "provider": "openai-codex", "provider_label": "OpenAI Codex", "auth_kind": "oauth"}"#))
        #expect(problem?.kind == .signIn)
        let status = problem?.status(gatewayName: "Studio Mac")
        #expect(status?.fix?.title == "Sign In…")
        #expect(status?.steps.first?.command == "hermes auth add openai-codex --type oauth")
        // Anthropic's sign-in goes through its own CLI: steps only.
        let anthropic = ProviderProblem(kind: .signIn, provider: "anthropic", providerLabel: "Anthropic")
        #expect(!anthropic.signsInFromApp)
        #expect(anthropic.status(gatewayName: "Studio Mac").fix == nil)
    }

    @Test func theAPIServerSaysSoInWords() {
        #expect(ProviderProblem.from(message: "⚠️ Provider authentication failed: invalid key")?.kind == .key(envVar: nil))
        #expect(ProviderProblem.from(message: "Provider returned 500") == nil)
        var live = LiveTurn(id: "t", sessionID: nil)
        live.apply(SequencedTurnEvent(seq: 1, event: .failed("⚠️ Provider authentication failed: invalid key")))
        #expect(live.turn.providerProblem?.kind == .key(envVar: nil))
    }

    @Test func aRefusedKeyOffersAddKey() {
        let status = ProviderProblem(kind: .key(envVar: "ANTHROPIC_API_KEY"), provider: "anthropic", providerLabel: "Anthropic").status(gatewayName: "Studio Mac")
        #expect(status.detail == "Anthropic refused Hermes's key.")
        #expect(status.fix?.title == "Add Key…")
        #expect(status.steps.map(\.command) == ["hermes auth add anthropic --type api-key", nil])
    }
}

@Suite("Toolset keys")
struct ToolsetKeysTests {
    @Test func keysAreReadWithoutValuesAndManagedRowsAreLeftOut() throws {
        let json = try #require(JSONValue.parse(Data(#"""
        {"name": "web", "providers": [
          {"name": "Nous Subscription", "env_vars": [], "requires_nous_auth": true, "managed_nous_feature": "web", "status": "needs_auth"},
          {"name": "Exa", "badge": "paid", "env_vars": [{"key": "EXA_API_KEY", "prompt": "Exa API key", "url": "https://exa.ai", "is_set": false}], "status": "needs_keys", "is_active": false},
          {"name": "DuckDuckGo", "env_vars": [], "status": "ready", "is_active": true}
        ]}
        """#.utf8)))
        let keys = ToolsetKeys(json: json)
        #expect(keys.providers.map(\.name) == ["Exa", "DuckDuckGo"])
        #expect(keys.takingKeys.map(\.name) == ["Exa"])
        #expect(keys.takingKeys.first?.keys.first == .init(name: "EXA_API_KEY", prompt: "Exa API key", url: URL(string: "https://exa.ai"), isSet: false))
    }
}

@Suite("Updating Hermes")
struct HermesUpdateTests {
    private func json(_ text: String) -> JSONValue {
        JSONValue.parse(Data(text.utf8))!
    }

    @Test func startIsRunningOrRefused() {
        #expect(HermesUpdateStart(json: json(#"{"ok": true, "pid": 4120, "name": "hermes-update", "action_id": "a1"}"#)) == .started(actionID: "a1"))
        #expect(HermesUpdateStart(json: json(#"{"ok": true, "pid": 4120, "already_running": true}"#)) == .started(actionID: nil))
        let refused = HermesUpdateStart(json: json(#"{"ok": false, "error": "nix_update_unsupported", "message": "Managed by Nix.", "update_command": ""}"#))
        #expect(refused == .refused(message: "Managed by Nix.", command: nil))
        let desktop = HermesUpdateStart(json: json(#"{"ok": false, "error": "update_not_in_place", "message": "✗ This Hermes runs from inside the desktop app bundle.\n\nManage updates from within the desktop app.\nSee:\n  https://hermes-agent.nousresearch.com/docs/user-guide/switching-to-source", "update_command": "Manage updates from within the desktop app"}"#))
        #expect(desktop == .refused(message: "This Hermes runs from inside the desktop app bundle.\n\nManage updates from within the desktop app.\nSee:\nhttps://hermes-agent.nousresearch.com/docs/user-guide/switching-to-source", command: nil))
        let docker = HermesUpdateStart(json: json(#"{"ok": false, "message": "Pull a fresh image.", "update_command": "docker pull nousresearch/hermes-agent:latest"}"#))
        #expect(docker == .refused(message: "Pull a fresh image.", command: "docker pull nousresearch/hermes-agent:latest"))
    }

    @Test func runningHasNoOutcomeAndShowsItsLastLine() {
        let status = HermesUpdateStatus(json: json(#"{"name": "hermes-update", "running": true, "exit_code": null, "lines": ["=== hermes-update started 2026-10-18 a1 ===", "Fetching updates…", "  "]}"#))
        #expect(status.outcome(actionID: "a1") == nil)
        #expect(status.lastLine == "Fetching updates…")
    }

    @Test func ownReceiptNamesTheVersionAndWhatIsOwed() {
        let done = HermesUpdateStatus(json: json(#"{"running": false, "exit_code": 0, "lines": [], "receipt": {"outcome": "success", "action_id": "a1", "post_version": "0.22.0", "followups": []}}"#))
        #expect(done.outcome(actionID: "a1") == .updated(version: "0.22.0"))
        let owed = HermesUpdateStatus(json: json(#"{"running": false, "exit_code": 1, "lines": [], "receipt": {"outcome": "partial", "action_id": "a1", "followups": [{"step": "restart gateway", "reason": "still draining"}, {"step": "plugins"}], "user_action": {"step": "stash", "reason": "run git stash pop"}}}"#))
        #expect(owed.outcome(actionID: "a1") == .owes(followups: "restart gateway (still draining); plugins", userAction: "stash: run git stash pop"))
    }

    @Test func anotherRunsReceiptDoesNotCount() {
        let status = HermesUpdateStatus(json: json(#"{"running": false, "exit_code": 1, "lines": ["error: merge conflict", "=== hermes-update completed ==="], "receipt": {"outcome": "partial", "action_id": "b2", "followups": [{"step": "plugins"}]}}"#))
        #expect(status.outcome(actionID: "a1") == .failed(exitCode: 1, lastLine: "error: merge conflict"))
        #expect(status.outcome(actionID: nil) == .failed(exitCode: 1, lastLine: "error: merge conflict"))
    }

    @Test func noExitCodeAfterARestartIsUnknown() {
        #expect(HermesUpdateStatus(json: json(#"{"running": false, "exit_code": null, "lines": []}"#)).outcome(actionID: "a1") == .unknown)
    }
}

@Suite("Features an older Hermes lacks")
struct HermesVersionGapTests {
    @Test func unknownMethodsAndMissingRoutesSayToUpdate() {
        let method = GatewayRPCError(code: -32601, message: "unknown method: board.list — the client and the Hermes backend are out of sync (different versions); run `hermes update` and restart both")
        let route = BackendClient.Failure.http(404, "No such API endpoint: /api/hermes/update")
        #expect(HermesVersionGap.isMissing(method))
        #expect(HermesVersionGap.isMissing(route))
        #expect(method.errorDescription == HermesVersionGap.message)
        #expect(route.errorDescription == HermesVersionGap.message)
    }

    @Test func otherNotFoundsKeepTheirWords() {
        let plugin = BackendClient.Failure.http(404, "Plugin not found")
        #expect(!HermesVersionGap.isMissing(plugin))
        #expect(plugin.errorDescription == "Plugin not found")
        #expect(!HermesVersionGap.isMissing(GatewayRPCError(code: 4001, message: "session not found")))
    }
}

@Suite("Connected apps setup")
struct ConnectedAppsSetupTests {
    private func json(_ text: String) throws -> JSONValue {
        try #require(JSONValue.parse(Data(text.utf8)))
    }

    @Test func appsAreOnUnlessTheSwitchSaysOff() throws {
        #expect(GatewaySetup.appsTurnedOn(config: try json(#"{"model": {"default": "x"}}"#)))
        #expect(GatewaySetup.appsTurnedOn(config: try json(#"{"tools": {"connectors": {"enabled": true}}}"#)))
        #expect(!GatewaySetup.appsTurnedOn(config: try json(#"{"tools": {"connectors": false}}"#)))
        #expect(!GatewaySetup.appsTurnedOn(config: try json(#"{"tools": {"connectors": {"enabled": false}}}"#)))
    }

    @Test func nousSignInIsReadFromItsOwnRow() throws {
        let signedIn = try json(#"{"providers": [{"id": "openai-codex", "status": {"logged_in": true}}, {"id": "nous", "status": {"logged_in": true}}]}"#)
        let signedOut = try json(#"{"providers": [{"id": "openai-codex", "status": {"logged_in": true}}, {"id": "nous", "status": {"logged_in": false}}]}"#)
        #expect(GatewaySetup.signedInToNous(oauthProviders: signedIn))
        #expect(!GatewaySetup.signedInToNous(oauthProviders: signedOut))
        #expect(!GatewaySetup.signedInToNous(oauthProviders: try json(#"{"providers": []}"#)))
    }
}

@Suite("Memory provider setup")
struct MemoryProviderFormTests {
    private let form = MemoryProviderForm(json: JSONValue.parse(Data(#"""
    {"name": "mem0", "label": "Mem0", "fields": [
      {"key": "api_key", "label": "API key", "kind": "secret", "required": true, "value": "", "is_set": false, "options": [], "url": "https://app.mem0.ai"},
      {"key": "mode", "label": "Mode", "kind": "select", "required": false, "value": "cloud", "is_set": true, "options": [{"value": "cloud", "label": "Cloud"}, {"value": "local", "label": "Local"}]},
      {"key": "host", "label": "Host", "kind": "text", "required": true, "value": "", "is_set": false, "options": [], "when": {"mode": "local"}}
    ]}
    """#.utf8))!)

    @Test func setupListsWhatInstallingRuns() throws {
        let json = try #require(JSONValue.parse(Data(#"""
        {"name": "hindsight", "label": "Hindsight", "fields": [], "setup": {
          "pip_dependencies": ["hindsight-client>=0.4"], "python_dependencies_declared": true,
          "external_dependencies": [{"name": "hindsight-api", "install": "uv tool install hindsight-api", "check": "hindsight-api --version"},
                                    {"name": "docs only", "install": "", "check": "true"}],
          "required_env": [], "dependencies_installed": false}}
        """#.utf8)))
        let setup = try #require(MemoryProviderForm(json: json).setup)
        #expect(setup.packages == ["hindsight-client>=0.4"])
        #expect(setup.commands == [.init(name: "hindsight-api", install: "uv tool install hindsight-api")])
        #expect(!setup.installed)
        #expect(setup.hasSteps)
        #expect(form.setup == nil)
    }

    @Test func installReportsEachStep() throws {
        let json = try #require(JSONValue.parse(Data(#"""
        {"ok": false, "provider": "hindsight", "status": {"name": "hindsight", "status": "unavailable"}, "results": [
          {"kind": "pip", "name": "hindsight", "status": "installed", "command": "hermes pm install", "returncode": null, "stdout": "", "stderr": ""},
          {"kind": "external_install", "name": "hindsight-api", "status": "failed", "command": "uv tool install hindsight-api", "returncode": 127, "stdout": "", "stderr": "bash: uv: command not found\n"}
        ]}
        """#.utf8)))
        let install = MemoryProviderInstall(json: json)
        #expect(!install.ok)
        #expect(install.providerStatus == "unavailable")
        #expect(install.steps.filter(\.failed).map(\.output) == ["bash: uv: command not found"])
    }

    @Test func fieldsFollowWhen() {
        #expect(form.visibleFields(edits: [:]).map(\.key) == ["api_key", "mode"])
        #expect(form.visibleFields(edits: ["mode": "local"]).map(\.key) == ["api_key", "mode", "host"])
    }

    @Test func requiredFieldsMustBeFilled() {
        #expect(!form.isComplete(edits: [:]))
        #expect(form.isComplete(edits: ["api_key": "m0-key"]))
        #expect(!form.isComplete(edits: ["api_key": "m0-key", "mode": "local"]))
    }

    @Test func onlyChangesAreSentAndEmptySecretsAreLeft() {
        #expect(form.changes(["api_key": "m0-key", "mode": "cloud"]) == ["api_key": .string("m0-key")])
        #expect(form.changes(["api_key": ""]).isEmpty)
        #expect(form.changes(["mode": "local", "host": "http://nas:8000"]) == ["mode": .string("local"), "host": .string("http://nas:8000")])
    }

    /// Shaped like Hermes's answer for Hindsight, which declares `api_url` and `api_key` once per
    /// mode; Hermes also drops a field whose key is empty once trimmed.
    private let repeated = MemoryProviderForm(json: JSONValue.parse(Data(#"""
    {"name": "hindsight", "label": "Hindsight", "fields": [
      {"key": "mode", "label": "Mode", "kind": "select", "description": "Connection mode", "placeholder": "", "required": false, "value": "cloud", "is_set": true,
       "options": [{"value": "cloud", "label": "cloud"}, {"value": "local_embedded", "label": "local_embedded"}, {"value": "local_external", "label": "local_external"}], "url": "", "when": null},
      {"key": "api_url", "label": "Api Url", "kind": "text", "description": "Hindsight Cloud URL", "placeholder": "", "required": false, "value": "https://api.hindsight.vectorize.io", "is_set": true, "options": [], "url": "", "when": {"mode": "cloud"}},
      {"key": "api_key", "label": "Api Key", "kind": "secret", "description": "Hindsight Cloud key", "placeholder": "", "required": true, "value": "", "is_set": false, "options": [], "url": "", "when": {"mode": "cloud"}},
      {"key": "api_url", "label": "Api Url", "kind": "text", "description": "Your Hindsight server", "placeholder": "", "required": false, "value": "http://localhost:8888", "is_set": true, "options": [], "url": "", "when": {"mode": "local_external"}},
      {"key": "api_key", "label": "Api Key", "kind": "secret", "description": "Your server's key", "placeholder": "", "required": false, "value": "", "is_set": false, "options": [], "url": "", "when": {"mode": "local_external"}},
      {"key": "", "label": "Nameless", "kind": "text", "value": "", "is_set": false, "options": []},
      {"key": "   ", "label": "Blank", "kind": "text", "value": "", "is_set": false, "options": []},
      {"key": " bank_id ", "label": "Bank Id", "kind": "text", "required": false, "value": "hermes", "is_set": true, "options": [], "when": null}
    ]}
    """#.utf8))!)

    @Test func repeatedKeysAreKeptAndEmptyKeysDropped() {
        #expect(repeated.fields.map(\.key) == ["mode", "api_url", "api_key", "api_url", "api_key", "bank_id"])
    }

    @Test func aRepeatedKeyShowsTheFieldForItsMode() {
        let cloud = repeated.visibleFields(edits: [:])
        #expect(cloud.map(\.key) == ["mode", "api_url", "api_key", "bank_id"])
        #expect(cloud.first { $0.key == "api_url" }?.value == "https://api.hindsight.vectorize.io")
        #expect(cloud.first { $0.key == "api_key" }?.required == true)

        let local = repeated.visibleFields(edits: ["mode": "local_external"])
        #expect(local.map(\.key) == ["mode", "api_url", "api_key", "bank_id"])
        #expect(local.first { $0.key == "api_url" }?.value == "http://localhost:8888")
        #expect(local.first { $0.key == "api_key" }?.required == false)

        #expect(repeated.visibleFields(edits: ["mode": "local_embedded"]).map(\.key) == ["mode", "bank_id"])
    }

    @Test func twoShownFieldsWithOneKeyShowOneRowTheLast() throws {
        let form = MemoryProviderForm(json: try #require(JSONValue.parse(Data(#"""
        {"name": "p", "fields": [
          {"key": "host", "label": "First", "kind": "text", "value": "a"},
          {"key": "port", "label": "Port", "kind": "number", "value": "1", "when": {"host": "b"}},
          {"key": "host", "label": "Second", "kind": "text", "value": "b"}
        ]}
        """#.utf8))))
        let fields = form.visibleFields(edits: [:])
        #expect(fields.map(\.label) == ["Port", "Second"])
        #expect(Set(fields.map(\.id)).count == fields.count)
        #expect(form.changes(["host": "c"]) == ["host": .string("c")])
    }

    @Test func aRepeatedKeySavesWhatItsModeShows() {
        #expect(!repeated.isComplete(edits: [:]))
        #expect(repeated.isComplete(edits: ["api_key": "hs-key"]))
        #expect(repeated.isComplete(edits: ["mode": "local_external"]))
        #expect(repeated.changes(["api_key": "hs-key"]) == ["api_key": .string("hs-key")])
        #expect(repeated.changes(["mode": "local_external", "api_url": "http://localhost:8888"]) == ["mode": .string("local_external")])
        #expect(repeated.changes(["mode": "local_external", "api_url": "http://nas:8888"])
            == ["mode": .string("local_external"), "api_url": .string("http://nas:8888")])
    }
}

@Suite("Gateway priority")
struct GatewayPriorityTests {
    private let report = GatewayHostReport(json: JSONValue.parse(Data(#"""
    {"os": "darwin", "machine_id": "666ff6ccaa5b3c07", "jobs": [
      {"label": "ai.hermes.gateway", "role": "gateway", "plist": "/Users/sam/Library/LaunchAgents/ai.hermes.gateway.plist", "process_type": null, "spawn_type": "background", "pid": 40, "priority": 20},
      {"label": "ai.hermes.dashboard", "role": "dashboard", "plist": "/Users/sam/Library/LaunchAgents/ai.hermes.dashboard.plist", "process_type": "Interactive", "spawn_type": "interactive", "pid": 41, "priority": 31},
      {"label": "ai.hermes.dashboard-proxy", "role": "dashboard", "plist": "/Users/sam/Library/LaunchAgents/ai.hermes.dashboard-proxy.plist", "process_type": "Interactive", "spawn_type": "background", "pid": 42, "priority": 20},
      {"label": "ai.hermes.odd", "role": "nonsense", "plist": "/x"}
    ]}
    """#.utf8))!)

    private func facts(_ priority: GatewaySetupFacts.HostPriority?, thisMac: Bool = false) -> GatewaySetupFacts {
        var facts = GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: .online)
        facts.hostPriority = priority
        facts.hostIsThisMac = thisMac
        return facts
    }

    @Test func readsTheJobsAndWhichAreThrottled() {
        #expect(report.jobs.map(\.label) == ["ai.hermes.gateway", "ai.hermes.dashboard", "ai.hermes.dashboard-proxy"])
        #expect(report.throttled.map(\.label) == ["ai.hermes.gateway", "ai.hermes.dashboard-proxy"])
        #expect(report.jobs[2].needsReload)
        #expect(!report.jobs[0].needsReload)
        #expect(GatewayHostReport.machineID(hardwareUUID: "11111111-2222-3333-4444-555555555555") == "666ff6ccaa5b3c07")
        let unloaded = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "", processType: "Interactive")
        #expect(!unloaded.isThrottled)
    }

    @Test func onlyHermesJobsInTheAgentsFolderMayBeChanged() {
        let folder = "/Users/sam/Library/LaunchAgents"
        #expect(report.jobs.allSatisfy { $0.isSafeToChange(agentsFolder: folder) })
        let elsewhere = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "/tmp/ai.hermes.gateway.plist")
        let notHermes = GatewayHostReport.Job(label: "com.apple.something", role: .own, plistPath: folder + "/com.apple.something.plist")
        let sneaky = GatewayHostReport.Job(label: "ai.hermes../../x", role: .gateway, plistPath: folder + "/ai.hermes../../x.plist")
        #expect(!elsewhere.isSafeToChange(agentsFolder: folder))
        #expect(!notHermes.isSafeToChange(agentsFolder: folder))
        #expect(!sneaky.isSafeToChange(agentsFolder: folder))
    }

    @Test func throttledOffersTheFixOnlyOnThisMac() {
        let remote = GatewaySetup.priority(facts(.report(report)))
        #expect(remote.state == .limited)
        #expect(remote.fix == nil)
        #expect(remote.steps.compactMap(\.command).count == 2)
        #expect(remote.steps.first?.text == "For ai.hermes.gateway, in Terminal on Studio Mac:")
        #expect(remote.steps.last?.text.contains("hermes update") == true)
        #expect(GatewaySetup.priority(facts(.report(report), thisMac: true)).fix?.title == "Run at Full Priority…")
    }

    @Test func readyOtherSystemsAndOlderPlugins() {
        let fine = GatewayHostReport(os: "darwin", jobs: [report.jobs[1]])
        #expect(GatewaySetup.priority(facts(.report(fine))).state == .ready)
        #expect(GatewaySetup.priority(facts(.report(GatewayHostReport(os: "linux")))).state == .ready)
        #expect(GatewaySetup.priority(facts(.pluginTooOld)).state == .unknown)
        #expect(GatewaySetup.priority(facts(.noPlugin)).state == .unknown)
        #expect(GatewaySetup.priority(facts(nil)).state == .checking)
        var linked = facts(nil)
        linked.botMode = .notLinked
        #expect(GatewaySetup.priority(linked).state == .notSetUp)
    }

    @Test func theStepIsOneCommandPerJob() {
        let job = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "/Users/sam/Library/LaunchAgents/ai.hermes.gateway.plist")
        #expect(GatewayHostReport.command(for: job) == "plutil -replace ProcessType -string Interactive ~/Library/LaunchAgents/ai.hermes.gateway.plist && launchctl bootout gui/$(id -u)/ai.hermes.gateway; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/ai.hermes.gateway.plist")
    }

    /// Right after `hermes update` the gateway still runs as launchd loaded it, while its plist no
    /// longer says Interactive: throttled from its next start, and the plist alone fixes it.
    @Test func aRewrittenPlistCountsBeforeTheReload() {
        let rewritten = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "/Users/sam/Library/LaunchAgents/ai.hermes.gateway.plist",
                                              processType: nil, spawnType: "interactive", pid: 50, priority: 31)
        #expect(rewritten.isThrottled)
        #expect(rewritten.losesPriorityAtNextStart)
        #expect(!rewritten.needsReload)
        #expect(GatewayHostReport.command(for: rewritten) == "plutil -replace ProcessType -string Interactive ~/Library/LaunchAgents/ai.hermes.gateway.plist")
        let status = GatewaySetup.priority(facts(.report(GatewayHostReport(os: "darwin", jobs: [rewritten, report.jobs[1]]))))
        #expect(status.state == .limited)
        #expect(status.detail == "From its next start, macOS runs Hermes on Studio Mac as a background job, so when the Mac is busy it will answer late or not at all.")
        #expect(status.fallback == "It runs at full priority until then.")
        // launchd says "daemon" for a LaunchAgent without ProcessType.
        let daemon = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "", spawnType: "daemon")
        #expect(daemon.isThrottled && !daemon.losesPriorityAtNextStart)
        let full = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "", processType: "Interactive", spawnType: "interactive")
        #expect(!full.isThrottled)
    }

    @Test func anUpdateThatResetsPrioritySaysSoWithTheFixOrTheSteps() throws {
        let here = try #require(GatewaySetup.priorityReset(facts(.report(report), thisMac: true), after: .update, wasThrottled: false))
        #expect(here.headline == "Updating reset Hermes to background priority")
        #expect(here.detail == "macOS runs Hermes on this Mac as a background job, so when the Mac is busy it answers late or not at all.")
        #expect(here.canFixHere)
        #expect(here.steps.isEmpty)
        let elsewhere = try #require(GatewaySetup.priorityReset(facts(.report(report)), after: .restart, wasThrottled: false))
        #expect(elsewhere.headline == "Restarting reset Hermes to background priority")
        #expect(!elsewhere.canFixHere)
        #expect(elsewhere.steps.map(\.text) == ["For ai.hermes.gateway, in Terminal on Studio Mac:", "For ai.hermes.dashboard-proxy, in Terminal on Studio Mac:"])
        #expect(elsewhere.steps.allSatisfy { $0.command?.hasPrefix("plutil -replace ProcessType -string Interactive") == true })
        #expect(GatewaySetup.priorityReset(facts(.report(report)), after: .update, wasThrottled: true)?.headline == "Hermes still runs at background priority")
        // Nothing to say at full priority, about dashboards alone (updating doesn't touch theirs), or off a Mac.
        let dashboards = GatewayHostReport(os: "darwin", jobs: [report.jobs[1], report.jobs[2]])
        #expect(GatewaySetup.priorityReset(facts(.report(dashboards)), after: .update, wasThrottled: false) == nil)
        #expect(GatewaySetup.priorityReset(facts(.report(GatewayHostReport(os: "linux"))), after: .update, wasThrottled: false) == nil)
        #expect(GatewaySetup.priorityReset(facts(.failed), after: .update, wasThrottled: false) == nil)
    }

    private let fullGateway = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: "/Users/sam/Library/LaunchAgents/ai.hermes.gateway.plist",
                                                    processType: "Interactive", spawnType: "interactive", pid: 40, priority: 31)

    @Test func theMacsNoticeAndTheUpdateConfirmation() throws {
        let notice = try #require(GatewaySetup.priorityNotice(facts(.report(report), thisMac: true)))
        #expect(notice.headline == "Hermes runs at background priority")
        #expect(notice.label == "Background priority")
        #expect(notice.detail == "When this Mac is busy, Hermes answers late or not at all.")
        #expect(GatewaySetup.priorityNotice(facts(.report(report)))?.detail == "When Studio Mac is busy, Hermes answers late or not at all.")
        #expect(notice.canFixHere)
        #expect(GatewaySetup.priorityNotice(facts(.report(report)))?.steps.count == 2)
        var connecting = facts(.report(report), thisMac: true)
        connecting.botMode = .connecting
        #expect(GatewaySetup.priorityNotice(connecting) == nil)
        #expect(GatewaySetup.priorityNotice(facts(.report(GatewayHostReport(os: "darwin", jobs: [report.jobs[1]])))) == nil)

        let plain = "Hermes updates itself, then restarts once running chats and tasks finish. The app reconnects by itself."
        #expect(GatewaySetup.updateConfirmation(facts(.report(report))) == plain + "\n\nUpdating resets Hermes to background priority on Studio Mac. The app offers to restore it when it's done.")
        #expect(GatewaySetup.updateConfirmation(facts(.report(report), thisMac: true)).hasSuffix("on this Mac. The app offers to restore it when it's done."))
        // At full priority on this Mac, the app puts it back by itself.
        let full = GatewayHostReport(os: "darwin", jobs: [report.jobs[1], fullGateway])
        #expect(GatewaySetup.updateConfirmation(facts(.report(full), thisMac: true)).hasSuffix("on this Mac. The app puts it back when it's done."))
        #expect(GatewaySetup.updateConfirmation(facts(.report(full))).hasSuffix("on Studio Mac. The app offers to restore it when it's done."))
        #expect(GatewaySetup.updateConfirmation(facts(.report(GatewayHostReport(os: "linux")))) == plain)
        #expect(GatewaySetup.updateConfirmation(facts(nil)) == plain)
    }
}

extension GatewayPriorityTests {
    /// The sidebar's line is short whichever way the gateway is throttled.
    @Test func theNoticesLineIsShort() throws {
        let rewritten = GatewayHostReport.Job(label: "ai.hermes.gateway", role: .gateway, plistPath: fullGateway.plistPath,
                                              processType: nil, spawnType: "interactive", pid: 40, priority: 31)
        let later = try #require(GatewaySetup.priorityNotice(facts(.report(GatewayHostReport(os: "darwin", jobs: [rewritten])), thisMac: true)))
        #expect(later.label == "Priority drops at next start")
        #expect(later.headline == "Hermes is set to background priority")
        #expect(PriorityNotice.cause.contains("pull request 72211"))
    }

    /// After the app's own update or restart, it puts the gateway back by itself only on this Mac,
    /// only when it ran at full priority before the run, and only while it's throttled now.
    @Test func theAppRestoresPriorityOnlyWhereItWasAndOnlyHere() {
        let before = GatewaySetupFacts.HostPriority.report(GatewayHostReport(os: "darwin", jobs: [fullGateway, report.jobs[1]]))
        #expect(GatewaySetup.runsAtFullPriority(before))
        #expect(!GatewaySetup.runsAtFullPriority(.report(report)))
        #expect(!GatewaySetup.runsAtFullPriority(.report(GatewayHostReport(os: "linux"))))
        #expect(!GatewaySetup.runsAtFullPriority(.report(GatewayHostReport(os: "darwin", jobs: [report.jobs[1]]))))
        #expect(!GatewaySetup.runsAtFullPriority(.failed))
        #expect(!GatewaySetup.runsAtFullPriority(nil))

        #expect(GatewaySetup.restoresPriority(before: before, after: facts(.report(report), thisMac: true)))
        // Not on another Mac (the app can't), not when it was already throttled (the person's
        // choice, or Not Now), not before the app knew, and not when nothing changed.
        #expect(!GatewaySetup.restoresPriority(before: before, after: facts(.report(report))))
        #expect(!GatewaySetup.restoresPriority(before: .report(report), after: facts(.report(report), thisMac: true)))
        #expect(!GatewaySetup.restoresPriority(before: nil, after: facts(.report(report), thisMac: true)))
        #expect(!GatewaySetup.restoresPriority(before: before, after: facts(before, thisMac: true)))
        // Only the gateway goes back: Hermes never writes a dashboard's plist.
        #expect(GatewaySetup.jobsToRestore(report).map(\.label) == ["ai.hermes.gateway"])
    }
}

@Suite("Bot-to-Bot replies")
struct BotRepliesSetupTests {
    private func facts(_ record: DeliveryProtection?, canApply: Bool = true) -> GatewaySetupFacts {
        var facts = GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: .online)
        facts.deliveryProtection = record
        facts.update = .init(behind: 3, canApply: canApply, updateCommand: "hermes update")
        return facts
    }

    @Test func hiddenUntilADeliveryIsSeen() {
        #expect(GatewaySetup.botReplies(facts(nil)) == nil)
    }

    @Test func protectedIsReady() {
        let status = GatewaySetup.botReplies(facts(DeliveryProtection(version: "0.22.2", protected: true)))
        #expect(status?.state == .ready)
        #expect(status?.fix == nil)
    }

    @Test func unprotectedWarnsAndOffersTheUpdateOnlyOnceAFixShips() {
        let lost = DeliveryProtection(version: "0.22.2", protected: false)
        let unfixed = GatewaySetup.botReplies(facts(lost), fixedIn: nil)
        #expect(unfixed?.state == .limited)
        #expect(unfixed?.fix == nil)
        #expect(unfixed?.steps.isEmpty == true)
        #expect(unfixed?.fallback == "Keeping the app open while Bots reply to each other avoids it.")
        #expect(unfixed?.docs?.absoluteString.hasSuffix("/pull/136220") == true)
        let fixed = GatewaySetup.botReplies(facts(lost), fixedIn: "0.22.4")
        #expect(fixed?.fix?.title == "Update Hermes…")
        #expect(fixed?.steps.first?.command == "hermes update")
        #expect(GatewaySetup.botReplies(facts(lost, canApply: false), fixedIn: "0.22.4")?.fix == nil)
        // Already on the fixed version or newer: unprotected there is something else, so no update.
        #expect(GatewaySetup.botReplies(facts(DeliveryProtection(version: "0.23.0", protected: false)), fixedIn: "0.22.4")?.fix == nil)
    }
}

/// Hermes Agent 1.0's gateway relay (`docs/setup.md` §4.25, `docs/errors.md` §7.5) and the
/// restart warning (`docs/plugins.md` §2): what `/api/status` and a 4513 close say, in the app's
/// words.
@Suite("Gateway relay")
struct GatewayRelayTests {
    static let backend = Problem.Context(URL(string: "http://studio.local:9119")!, place: .backend, name: "Studio Mac", device: .iphone)

    private func relay(_ text: String) -> SessionRelay? {
        SessionRelay(json: JSONValue.parse(Data(text.utf8)))
    }

    private func facts(_ relay: SessionRelay?, botMode: GatewaySetupFacts.BotMode = .online) -> GatewaySetupFacts {
        var facts = GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: botMode)
        facts.sessionRelay = relay
        facts.device = .iphone
        return facts
    }

    // MARK: session_relay

    /// `web_server_session_relay.py` `snapshot()`: a starting gateway is `starting`, or
    /// `unavailable` with a `gateway_starting:` reason until its deadline passes.
    @Test func snapshotsReadAsTheirState() {
        #expect(relay(#"{"mode":"gateway","state":"ready","reason":null}"#) == .ready)
        #expect(relay(#"{"mode":"gateway","state":"starting"}"#) == .starting)
        #expect(relay(#"{"mode":"gateway","state":"unavailable","reason":"gateway_starting:waiting"}"#) == .starting)
        #expect(relay(#"{"mode":"gateway","state":"unavailable","reason":"gateway_starting:deadline"}"#)
                == .down(reason: "gateway_starting:deadline"))
        #expect(relay(#"{"mode":"gateway","state":"unavailable","reason":"gateway_absent:runtime_exited"}"#)
                == .down(reason: "gateway_absent:runtime_exited"))
        #expect(relay(#"{"mode":"gateway","state":"unavailable"}"#) == .down(reason: nil))
        #expect(relay(#"{"mode":"local","state":"ready","reason":"disabled"}"#) == .local(reason: "disabled"))
        #expect(relay(#"{"mode":"gateway","state":"local"}"#) == .local(reason: nil))
        // A state this app doesn't know hides the row rather than guess.
        #expect(relay(#"{"mode":"gateway","state":"rebalancing"}"#) == nil)
        #expect(relay(#""ready""#) == nil)
        #expect(SessionRelay(json: nil) == nil)
    }

    @Test func statusCarriesTheRelayAndRunningReplies() throws {
        let status = BackendStatus(json: try #require(JSONValue.parse(
            #"{"version":"1.0.0","active_agents":2,"session_relay":{"mode":"gateway","state":"ready"}}"#)))
        #expect(status.sessionRelay == .ready)
        #expect(status.activeAgents == 2)

        let older = BackendStatus(json: try #require(JSONValue.parse(#"{"version":"0.23.4","active_agents":-1}"#)))
        #expect(older.sessionRelay == nil)
        #expect(older.activeAgents == 0)
    }

    /// Bot Mode waiting out a 4513 dials again once the relay isn't down, or once Hermes says the
    /// gateway that stalled runs: Hermes keeps a failed dial's verdict on `session_relay` until a
    /// socket gets through, so after a stall that passed only a dial clears it (`docs/errors.md`
    /// §7.5). A running gateway that refuses for another reason would refuse the dial too.
    @Test func aRunningGatewayIsDialedEvenWhileTheRelaySaysDown() throws {
        func status(_ relay: String, running: Bool?) throws -> BackendStatus {
            let flag = running.map { #","gateway_running":\#($0)"# } ?? ""
            return BackendStatus(json: try #require(JSONValue.parse(#"{"version":"1.0.7"\#(flag),"session_relay":\#(relay)}"#)))
        }
        let stalled = #"{"mode":"gateway","state":"unavailable","reason":"gateway_starting:deadline"}"#
        #expect(try status(stalled, running: true).relayTakesSockets)
        for stall in ["dial_failed", "dial_timeout", "gateway_inaccessible:control_timeout"] {
            #expect(try status(#"{"mode":"gateway","state":"unavailable","reason":"\#(stall)"}"#, running: true).relayTakesSockets)
        }
        for lasting in ["protocol_mismatch", "dial_refused", "gateway_incompatible:runtime_protocol", "gateway_inaccessible:authorization"] {
            #expect(try !status(#"{"mode":"gateway","state":"unavailable","reason":"\#(lasting)"}"#, running: true).relayTakesSockets)
        }
        // A gateway that stopped stays waited on: a dial would only be refused again.
        #expect(try !status(stalled, running: false).relayTakesSockets)
        #expect(try !status(#"{"mode":"gateway","state":"unavailable","reason":"gateway_inaccessible:runtime_exited"}"#,
                             running: nil).relayTakesSockets)
        #expect(try status(#"{"mode":"gateway","state":"ready"}"#, running: false).relayTakesSockets)
        #expect(try status(#"{"mode":"local","state":"ready"}"#, running: nil).relayTakesSockets)
    }

    /// The re-read while starting stops after two minutes, so an idle Setup page doesn't poll
    /// forever.
    @Test func startingIsReadAgainForTwoMinutesAtMost() {
        #expect(SessionRelay.rereadEvery == .seconds(4))
        #expect(SessionRelay.rereadEvery * SessionRelay.rereadLimit == .seconds(120))
    }

    // MARK: Reasons

    @Test func closeReasonsLoseTheirPrefix() {
        #expect(GatewayUnavailable.reason(fromClose: "gateway_unavailable: gateway_absent:runtime_exited") == "gateway_absent:runtime_exited")
        #expect(GatewayUnavailable.reason(fromClose: "dial_failed") == "dial_failed")
        #expect(GatewayUnavailable.reason(fromClose: "gateway_unavailable: ") == nil)
        #expect(GatewayUnavailable.reason(fromClose: "  ") == nil)
    }

    @Test func reasonsBecomeTheCardsAndRowsWords() {
        let expected: [(String?, String, String)] = [
            ("gateway_absent:runtime_exited", "Stopped, couldn't restart", "Stopped, couldn't restart"),
            ("runtime_start_failed", "Stopped, couldn't restart", "Stopped, couldn't restart"),
            ("gateway_draining:update_paused", "Updating", "Hermes is updating"),
            ("gateway_draining", "Updating", "Hermes is updating"),
            ("gateway_starting:deadline", "Too slow to start", "The gateway isn't running"),
            ("protocol_mismatch", "Different version", "A different version"),
            ("profile_unknown", "This Bot's profile is missing", "The gateway isn't running"),
            ("gateway_absent:dial_refused", "Refused Hermes", "The gateway isn't running"),
            ("dial_failed", "Not running", "The gateway isn't running"),
            (nil, "Not running", "The gateway isn't running"),
        ]
        for (reason, check, row) in expected {
            #expect(GatewayUnavailable.checkValue(reason) == check)
            #expect(GatewayUnavailable.rowLine(reason) == row)
        }
    }

    // MARK: Setup row

    @Test func theRowHidesWithoutARelay() {
        #expect(GatewaySetup.relay(facts(.ready, botMode: .notLinked)) == nil)
        #expect(GatewaySetup.relay(facts(nil)) == nil)
        #expect(GatewaySetup.relay(facts(nil, botMode: .connecting))?.state == .checking)
    }

    @Test func everyRelayStateIsARow() throws {
        let ready = try #require(GatewaySetup.relay(facts(.ready)))
        #expect(ready.id == GatewaySetup.ID.relay)
        #expect(ready.title == "Chats on the gateway")
        #expect(ready.state == .ready)
        #expect(ready.detail == "Chats run on Studio Mac's gateway")

        let starting = try #require(GatewaySetup.relay(facts(.starting)))
        #expect(starting.state == .starting)
        #expect(starting.detail == "Starting Hermes")
        #expect(starting.steps.isEmpty)
        #expect(starting.docs == nil)
        #expect(!starting.state.needsAttention)

        let down = try #require(GatewaySetup.relay(facts(.down(reason: "gateway_absent:runtime_exited"))))
        #expect(down.state == .notRunning)
        #expect(down.detail == "Stopped, couldn't restart")
        #expect(down.fallback == "Chats you already have stay on this iPhone.")
        #expect(down.steps.first?.command == "hermes gateway start")
        #expect(down.docs != nil)

        let local = try #require(GatewaySetup.relay(facts(.local(reason: nil))))
        #expect(local.state == .limited)
        #expect(local.detail == "Running in Hermes's backend for now")
        #expect(local.steps.first?.command == "hermes gateway start")
    }

    @Test func thePageSaysTheReasonAsASentence() {
        #expect(GatewaySetup.relayPageDetail(facts(.starting)) == "Hermes is starting its gateway on Studio Mac.")
        #expect(GatewaySetup.relayPageDetail(facts(.down(reason: "gateway_absent:runtime_exited")))
                == "Studio Mac's gateway stopped and couldn't restart, so Bots can't answer.")
        #expect(GatewaySetup.relayPageDetail(facts(.down(reason: nil)))
                == "Studio Mac's gateway isn't running, so Bots can't answer.")
        #expect(GatewaySetup.relayPageDetail(facts(nil)) == nil)
    }

    @Test func startingAndNotRunningAreStates() {
        #expect(SetupStatus.State.starting.word == "Starting…")
        #expect(SetupStatus.State.starting.spokenWord == "Starting")
        #expect(SetupStatus.State.starting.symbol == "clock")
        #expect(SetupStatus.State.notRunning.word == "Not running")
        #expect(SetupStatus.State.notRunning.spokenWord == "Not running")
        #expect(SetupStatus.State.notRunning.needsAttention)
        let statuses = [
            SetupStatus(id: "a", state: .ready, title: "A"),
            SetupStatus(id: "b", state: .starting, title: "B"),
            SetupStatus(id: "c", state: .notRunning, title: "C"),
            SetupStatus(id: "d", state: .limited, title: "D"),
        ]
        #expect(statuses.sortedForAttention.map(\.id) == ["c", "d", "b", "a"])
        #expect(SetupSummary.text(statuses, hasChecked: true) == "2 things to set up")
        #expect(SetupStatus(id: "b", state: .starting, title: "Chats on the gateway", detail: "Starting Hermes").spokenLabel
                == "Chats on the gateway, Starting, Starting Hermes")
    }

    // MARK: 4513

    @Test func aStoppedGatewayIsItsOwnCard() throws {
        let problem = Problem.gatewayUnavailable(reason: "gateway_absent:runtime_exited", in: Self.backend)
        #expect(problem.id == "bot.close4513")
        #expect(problem.headline == "studio.local's gateway isn't running")
        #expect(problem.symbol == "power")
        #expect(problem.actions.contains(.checkAgain))
        #expect(problem.detail?.text == "GatewaySocket.close 4513\ngateway_unavailable: gateway_absent:runtime_exited")
        #expect(problem.fix.first?.contains("`hermes gateway start`") == true)

        let words = StatusWords.botMode(problem)
        #expect(words.tone == .down)
        #expect(words.title == "Not running")

        let steps: [ConnectionCheck.Step] = [.network, .nameLookup, .connect, .answer, .signIn]
        let rows = try #require(ProblemChecklist.rows(implying: problem, steps: steps, context: Self.backend))
        #expect(rows.map(\.state) == [.passed, .passed, .passed, .passed, .passed, .failed])
        #expect(rows.last?.label == "Gateway")
        #expect(rows.last?.value == "Stopped, couldn't restart")
        #expect(rows[4].value == "Yes")
    }

    @Test func aStartingGatewayRetriesByItself() {
        let problem = Problem.gatewayUnavailable(reason: "gateway_starting:waiting", in: Self.backend)
        #expect(problem.id == "bot.gatewayStarting")
        #expect(problem.headline == "studio.local's gateway is starting")
        #expect(problem.symbol == "clock")
        #expect(problem.actions == [.checkAgain])
        #expect(StatusWords.botMode(problem).tone == .retrying)
        #expect(StatusWords.botMode(problem).title == "Starting…")
        #expect(ProblemChecklist.rows(implying: problem, steps: [.network, .answer], context: Self.backend) == nil)

        // The kinds the roster acts on: a starting gateway reconnects, a stopped one waits.
        #expect(GatewaySocket.Failure.CloseKind.gatewayUnavailable(reason: "gateway_starting:waiting").gatewayStarting)
        #expect(GatewaySocket.Failure.CloseKind.gatewayUnavailable(reason: "gateway_starting:deadline").gatewayDown)
        #expect(GatewaySocket.Failure.CloseKind.gatewayUnavailable(reason: nil).gatewayDown)
        #expect(!GatewaySocket.Failure.CloseKind.lost.gatewayDown)
    }

    @Test func aRefusedOriginNamesItsSteps() {
        let problem = Problem.of(GatewaySocket.Failure.originRefused("studio.local"), in: Self.backend)
        #expect(problem.id == "bot.close4403")
        #expect(problem.symbol == "lock.shield.fill")
        #expect(problem.fix.first == "On studio.local, let other devices connect: `hermes serve --host 0.0.0.0`")
    }

    // MARK: Restart warning

    @Test func theRestartWarningCountsRunningReplies() throws {
        #expect(RestartWarning(running: 0, host: "Studio Mac") == nil)
        let one = try #require(RestartWarning(running: 1, host: "Studio Mac"))
        #expect(one.title == "Restart the gateway?")
        #expect(one.message == "1 reply is running on Studio Mac. They get a short time to finish, then stop. Your chats stay.")
        let two = try #require(RestartWarning(running: 2, host: "Studio Mac"))
        #expect(two.message == "2 replies are running on Studio Mac. They get a short time to finish, then stop. Your chats stay.")
        #expect(RestartWarning.readTimeout == .seconds(3))
    }
}
