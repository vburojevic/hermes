import Foundation
import HermesPush

/// Why one plugin step or read didn't go through in one profile (`docs/errors.md` §11): Hermes
/// refused it in its own words, or the app lost touch with Hermes and never heard. The two read
/// differently, so a dropped connection never blames Hermes.
public struct PluginFailure: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// Hermes answered and said no.
        case refused
        /// Hermes answered without saying whether it went through (no `ok`).
        case unconfirmed
        /// The step never got an answer: the connection dropped, timed out or wasn't there.
        case lostTouch
        /// A read of the profile's plugins got no answer, so nothing is known about them.
        case unread
    }

    public let kind: Kind
    /// Hermes's words for a refusal (empty when it gave none); the short cause otherwise.
    public let message: String
    public let detail: Problem.Detail
    /// What was being done, for the headline.
    public var verb: Problem.PluginVerb = .install

    public init(kind: Kind, message: String, detail: Problem.Detail, verb: Problem.PluginVerb = .install) {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.verb = verb
    }

    /// `plugins.manage` answered `ok: false`, with Hermes's `error` when it sent one.
    public static func refused(_ words: String?) -> PluginFailure {
        PluginFailure(kind: .refused, message: words.map(Problem.firstLine) ?? "",
                      detail: Problem.Detail(domain: "plugins.manage", code: 0))
    }

    /// `plugins.manage` answered without an `ok`.
    public static var unconfirmed: PluginFailure {
        PluginFailure(kind: .unconfirmed, message: "", detail: Problem.Detail(domain: "plugins.manage", code: 1))
    }

    /// A step or read that threw. Hermes's socket refusals keep its words; everything else is a
    /// failure to reach Hermes, worded as the §5 and §7.2 rows word it.
    public static func of(_ error: any Error, gateway: String, reading: Bool = false) -> PluginFailure {
        if let error = error as? GatewayRPCError, error.code != -32601, error.code != 5035 {
            return PluginFailure(kind: .refused, message: error.message,
                                 detail: Problem.Detail(
                                    domain: "GatewayRPCError", code: error.code, token: MachineToken.token(in: error.message)))
        }
        return PluginFailure(kind: reading ? .unread : .lostTouch, message: Problem.pluginCause(error, gateway: gateway),
                             detail: Problem.errorDetail(error))
    }

    /// Bot Mode had no connection to ask through.
    public static func notConnected(gateway: String, reading: Bool = false) -> PluginFailure {
        of(GatewaySocket.Failure.notConnected, gateway: gateway, reading: reading)
    }

    /// The same failure, for `verb`.
    public func doing(_ verb: Problem.PluginVerb) -> PluginFailure {
        var copy = self
        copy.verb = verb
        return copy
    }

    /// One line for places with room for no more, such as a status row: Hermes's words for a
    /// refusal, the cause for a lost connection, and never "Hermes didn't" for one.
    public var line: String {
        switch kind {
        case .refused:
            let words = Problem.refusalWords(message)
            return words.isEmpty ? String(localized: "Hermes didn't \(verb.word) it.") : words
        case .unconfirmed: return String(localized: "Hermes didn't say whether it worked.")
        case .lostTouch, .unread: return message
        }
    }

    // `Problem.Detail` is only Equatable; the kind and words tell failures apart well enough.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(message)
        hasher.combine(verb)
    }
}

extension PluginActionResult {
    /// What to say after one step, the same rule on every plugin page (`docs/errors.md` §11.3
    /// `plugin.manageIgnored`): nothing when Hermes said `ok: true`, its refusal when it said no,
    /// and "didn't say" for a missing `ok`, which claims neither while the list read after it
    /// shows what Hermes has.
    public func problem(_ verb: Problem.PluginVerb, plugin: String, gateway: String) -> Problem? {
        failure.map { Problem.pluginStep($0.doing(verb), plugin: plugin, gateway: gateway) }
    }

    /// Install notes belong to a step that went through; one that didn't shows only its problem.
    public func showsNotes(always: Bool = false) -> Bool {
        ok && (hasNotes || (always && !(activation?.isEmpty ?? true)))
    }
}

/// Thrown where a step's failure travels as an error, it reads as its `line`, so a finished
/// sentence is never wrapped again.
extension PluginFailure: LocalizedError {
    public var errorDescription: String? { line }
}

extension Problem {
    /// A change to a plugin, as its rows word it.
    public enum PluginVerb: Sendable, Hashable {
        case install, update, turnOn, turnOff, remove, change

        /// "install": what Hermes didn't do.
        var word: String {
            switch self {
            case .install: String(localized: "install")
            case .update: String(localized: "update")
            case .turnOn: String(localized: "turn on")
            case .turnOff: String(localized: "turn off")
            case .remove: String(localized: "remove")
            case .change: String(localized: "change")
            }
        }

        /// "installing": what was under way when the connection went.
        var doing: String {
            switch self {
            case .install: String(localized: "installing")
            case .update: String(localized: "updating")
            case .turnOn: String(localized: "turning it on")
            case .turnOff: String(localized: "turning it off")
            case .remove: String(localized: "removing it")
            case .change: String(localized: "saving")
            }
        }

        var id: String {
            switch self {
            case .install: "plugin.installOther"
            case .update: "plugin.updateFailed"
            case .turnOn, .turnOff, .remove, .change: "plugin.manageIgnored"
            }
        }
    }

    /// `plugin.hermesVersion`: an install or update Hermes refused because the plugin needs a newer
    /// Hermes. Its Update updates Hermes on the gateway.
    public static let hermesVersionID = "plugin.hermesVersion"

    /// `plugin.installOther`, `plugin.updateFailed`, `plugin.manageIgnored`: one step in one
    /// profile that didn't go through. A refusal Hermes worded keeps the matched install words
    /// (`PluginInstallFailure`) or Hermes's own line; a lost connection says so, never "Hermes
    /// didn't". `plugin` is the plugin's title, nil where the card already names it. `inProfile`
    /// says `plugin` names the profile too ("it in Work"), so a page listing several profiles keeps
    /// it in the headline and the matched words become the cause (`plugin.terminalSteps`).
    public static func pluginStep(
        _ failure: PluginFailure, verb: PluginVerb? = nil, plugin: String? = nil, gateway: String, inProfile: Bool = false
    ) -> Problem {
        let verb = verb ?? failure.verb
        let target = plugin ?? String(localized: "it")
        switch failure.kind {
        case .refused:
            let matched = PluginInstallFailure(message: failure.message)
            if verb == .install || verb == .update, matched.reason != .other {
                // `plugin.hermesVersion`: the fix is a newer Hermes, which the app can start.
                // Its own id, so a card tells this Update (Hermes) from `plugin.tooOld`'s (the plugin).
                var actions = matched.actions
                var id = verb.id
                if case .hermesVersion = matched.reason {
                    actions.insert(.update, at: 0)
                    id = Self.hermesVersionID
                }
                if inProfile {
                    return Problem(id, .plugins, "§11.1", tone: .refusal,
                                   headline: String(localized: "Hermes didn't \(verb.word) \(target)"),
                                   cause: matched.words(gateway: gateway), actions: actions, detail: failure.detail)
                }
                return Problem(id, .plugins, "§11.1", tone: .refusal, headline: matched.words(gateway: gateway),
                               actions: actions, detail: failure.detail)
            }
            let words = refusalWords(failure.message)
            return Problem(
                verb.id, .plugins, verb == .install || verb == .update ? "§11.1" : "§11.3", tone: .refusal,
                headline: String(localized: "Hermes didn't \(verb.word) \(target)"),
                cause: words.isEmpty ? String(localized: "It didn't say why.") : words,
                actions: [.tryAgain, .copyDetails], detail: failure.detail)
        case .unconfirmed:
            return Problem(
                verb.id, .plugins, "§11.3", tone: .warning,
                headline: String(localized: "Hermes didn't say whether it worked"),
                cause: String(localized: "It answered without saying whether it could \(verb.word) \(target)."),
                fix: [String(localized: "Check Again shows what it has now.")],
                actions: [.checkAgain, .copyDetails], detail: failure.detail)
        case .lostTouch, .unread:
            return Problem(
                verb.id, .plugins, "§11.1",
                headline: String(localized: "Lost touch with \(gateway) while \(verb.doing)"),
                cause: failure.message,
                fix: [String(localized: "Check Again shows what it has now.")],
                actions: [.tryAgain, .copyDetails], detail: failure.detail)
        }
    }

    /// `plugin.gapFailed`: a profile's plugins couldn't be read, so the app can't say whether
    /// its plugins are there. Never "not installed", never Ready.
    public static func pluginCheck(_ failure: PluginFailure, profile: String) -> Problem {
        if failure.kind == .refused {
            let words = refusalWords(failure.message)
            return Problem(
                "plugin.gapFailed", .plugins, "§11.1", headline: String(localized: "Couldn't check plugins in \(profile)"),
                cause: words.isEmpty ? String(localized: "Hermes didn't list them, and didn't say why.") : words,
                actions: [.checkAgain, .copyDetails], detail: failure.detail)
        }
        return Problem(
            "plugin.gapFailed", .plugins, "§11.1", headline: String(localized: "Couldn't check plugins in \(profile)"),
            cause: failure.message, actions: [.checkAgain, .copyDetails], detail: failure.detail)
    }

    /// `chk.plugin` (`docs/errors.md` §3.2): one of the app's plugins in one profile that isn't
    /// ready, told apart: not installed, too old or turned off. Nil when it's current. A profile
    /// that couldn't be read is `pluginCheck`.
    public static func pluginPresence(_ state: AppPluginState, plugin: AppPlugin, profile: String) -> Problem? {
        let title = plugin.words.title
        switch state {
        case .current: return nil
        case .missing:
            return Problem(
                "plugin.notInstalled", .plugins, "§11.1", tone: .warning,
                headline: String(localized: "\(title) isn't installed in \(profile)"),
                cause: String(localized: "Hermes answered, and it has no \(title) there."),
                // Read from the plugin list, not from an RPC refusal: the code says which state.
                actions: [.install], detail: Detail(domain: "AppPlugin", code: 0))
        case .outdated(let version):
            return Problem(
                "plugin.tooOld", .plugins, "§11.1", tone: .warning,
                headline: String(localized: "\(title) in \(profile) is older than this app needs"),
                cause: String(localized: "It has v\(version); this app needs v\(plugin.minimumVersion) or newer."),
                actions: [.update], detail: Detail(domain: "AppPlugin", code: 1))
        case .off:
            return Problem(
                "plugin.turnedOff", .plugins, "§11.1", tone: .warning,
                headline: String(localized: "\(title) is turned off in \(profile)"),
                cause: String(localized: "It's installed, but Hermes leaves it out of that profile's turns."),
                actions: [.turnOn], detail: Detail(domain: "AppPlugin", code: 2))
        }
    }

    /// `plugin.restartFailed`: the gateway didn't restart, with why, and the command to run there.
    public static func pluginRestart(_ error: any Error, gateway: String) -> Problem {
        Problem(
            "plugin.restartFailed", .plugins, "§11.1", headline: String(localized: "Couldn't restart \(gateway)"),
            cause: pluginCause(error, gateway: gateway),
            fix: [String(localized: "Or run `hermes gateway restart` on \(gateway).")],
            actions: [.tryAgain, .copySteps, .copyDetails], detail: errorDetail(error))
    }

    /// `plugin.notConnectedWrap`, `conn.notConnected`: Bot Mode has no connection to \(gateway),
    /// so nothing about its plugins or apps can be asked or changed now.
    public static func pluginsNotConnected(gateway: String) -> Problem {
        Problem(
            "plugin.notConnected", .botMode, "§11.1", tone: .warning, headline: String(localized: "\(gateway) isn't connected"),
            cause: String(localized: "Bot Mode isn't connected to \(gateway), and plugins are checked and changed through it."),
            actions: [.setUpBotMode, .checkAgain], detail: Detail(domain: "GatewaySocket", code: 2),
            fallback: chatsStillWorkWords)
    }

    /// `plugin.listFailed`, `mcp.listFailed`: a list (`what`, "plugins", "MCP servers") didn't
    /// refresh. Shown over the list it had, which may be out of date.
    public static func pluginList(_ error: any Error, what: String, gateway: String, stale: Bool) -> Problem {
        Problem(
            "plugin.listFailed", .plugins, "§11.3", tone: stale ? .warning : .error,
            headline: String(localized: "Couldn't refresh \(what)"), cause: pluginCause(error, gateway: gateway),
            actions: [.checkAgain, .copyDetails], detail: errorDetail(error),
            fallback: stale ? String(localized: "This is what it had last.") : nil)
    }

    /// `plugin.secretSave`: a plugin's key didn't save.
    public static func pluginSecret(_ error: any Error, key: String, gateway: String) -> Problem {
        Problem(
            "plugin.secretSave", .plugins, "§11.3", headline: String(localized: "Couldn't save \(key)"),
            cause: pluginCause(error, gateway: gateway), actions: [.tryAgain, .copyDetails], detail: errorDetail(error))
    }

    /// `plugin.manageUpdate`: Hermes refused an update in Apps & Tools.
    public static func pluginUpdateRefused(_ words: String?, plugin: String) -> Problem {
        let words = words.map { VisibleText.of(firstLine($0)) } ?? ""
        return Problem(
            "plugin.manageUpdate", .plugins, "§11.3", tone: .refusal, headline: String(localized: "Couldn't update \(plugin)"),
            cause: words.isEmpty ? String(localized: "Hermes didn't say why.") : words,
            actions: [.copyDetails], detail: Detail(domain: "plugins.manage", code: 0))
    }

    /// The short cause for a failure to reach Hermes: the §5 or §7.2 row's own sentence. A
    /// socket with no connection says so in words, since its row is only "Reconnecting…".
    static func pluginCause(_ error: any Error, gateway: String) -> String {
        if let failure = error as? GatewaySocket.Failure {
            switch failure {
            case .notConnected:
                return String(localized: "Bot Mode isn't connected to \(gateway).")
            case .closed where failure.closeKind == .lost:
                return String(localized: "Bot Mode's connection to \(gateway) closed.")
            default: break
            }
        }
        if let error = error as? GatewayRPCError, error.code != -32601, error.code != 5035 {
            let words: String = refusalWords(error.message)
            return words.isEmpty ? String(localized: "Hermes refused without saying why.") : words
        }
        if let error = error as? HermesError, case .invalidResponse(let detail) = error, isSentence(detail) {
            return detail
        }
        return reason(of(error, in: Context(place: .backend, name: gateway)))
    }

    static var chatsStillWorkWords: String { String(localized: "Chats still work.") }

    /// The same problem without `action`, for a page whose own bar already offers it (Try Again
    /// on a failed install, Restart Gateway after a failed restart).
    public func without(_ action: Action) -> Problem {
        Problem(id, family, section, tone: tone, headline: headline, cause: cause, fix: fix,
                actions: actions.filter { $0 != action }, detail: detail, fallback: fallback, status: status)
    }
}

// MARK: - Apps & Tools

extension ConnectorErrorReason {
    /// The lines that ask the person to try again, so the alert offers Try Again beside them.
    public var asksToTryAgain: Bool {
        switch self {
        case .invalidParams, .invalidAnswer, .connectorRequestFailed, .reissueRefused, .unknownOperation: true
        default: false
        }
    }
}

extension Problem {
    /// `conn.appReason`, `conn.appUnknown`, `conn.refusedChange`, `plugin.manageThrows`, `mcp.*`
    /// (`docs/errors.md` §11.2, §11.3): one step in Apps & Tools that didn't go through, under a
    /// headline that names it ("Couldn't connect Gmail"). A reason Hermes gave keeps its line; one
    /// the app doesn't know keeps Hermes's first line with the code in Copy details; a failure to
    /// reach Hermes gets the §5 or §7.2 short cause. `undone` says the change went back on screen,
    /// which the body says only when Hermes answered.
    public static func appsStep(_ error: any Error, headline: String, gateway: String, undone: Bool = false) -> Problem {
        let back = undone ? " " + String(localized: "It's back as it was.") : ""
        if let reason = ConnectorErrorReason(error: error) {
            return Problem(
                undone ? "conn.refusedChange" : "conn.appReason", .plugins, "§11.2", tone: .refusal, headline: headline,
                cause: reason.line + back,
                actions: reason.asksToTryAgain ? [.tryAgain, .copyDetails] : [.copyDetails],
                detail: Detail(domain: "GatewayRPCError", code: (error as? GatewayRPCError)?.code ?? 0, method: reason.rawValue))
        }
        if let failure = error as? PluginFailure {
            let refused = failure.kind == .refused
            return Problem(
                failure.verb.id, .plugins, "§11.3", tone: refused ? .refusal : .error, headline: headline,
                cause: failure.line + (refused ? back : ""),
                actions: refused ? [.copyDetails] : [.tryAgain, .copyDetails], detail: failure.detail)
        }
        if let error = error as? GatewayRPCError, error.code != -32601, error.code != 5035 {
            let words: String = refusalWords(error.message)
            return Problem(
                undone ? "conn.refusedChange" : "conn.appUnknown", .plugins, "§11.2", tone: .refusal, headline: headline,
                cause: (words.isEmpty ? String(localized: "Hermes didn't say why.") : words) + back,
                actions: [.copyDetails],
                detail: Detail(
                    domain: "GatewayRPCError", code: error.code, method: error.data?["reason"]?.stringValue,
                    token: MachineToken.token(in: error.message)))
        }
        return Problem(
            "plugin.manageThrows", .plugins, "§11.3", headline: headline, cause: pluginCause(error, gateway: gateway),
            actions: [.tryAgain, .copyDetails], detail: errorDetail(error))
    }

    /// `conn.notConnected`: Apps & Tools has no connection to \(gateway) to ask through.
    public static func appsNotConnected(gateway: String) -> Problem {
        Problem(
            "conn.notConnected", .botMode, "§11.2", tone: .warning, headline: String(localized: "\(gateway) isn't connected"),
            cause: String(localized: "Bot Mode isn't connected to \(gateway), and apps, servers and plugins are changed through it."),
            actions: [.setUpBotMode, .checkAgain], detail: Detail(domain: "GatewaySocket", code: 2),
            fallback: chatsStillWorkWords)
    }

    /// `conn.turnOnFailed`: Turn On didn't change the gateway's config; the command does the same.
    public static func appsTurnOn(_ error: any Error, gateway: String) -> Problem {
        Problem(
            "conn.turnOnFailed", .plugins, "§11.2", headline: String(localized: "Couldn't turn on apps"),
            cause: pluginCause(error, gateway: gateway),
            fix: [String(localized: "Or run `hermes config set tools.connectors.enabled true` on \(gateway).")],
            actions: [.tryAgain, .copySteps, .copyDetails], detail: errorDetail(error))
    }

    /// How a browser sign-in ended without signing in (`conn.nousSignIn`, `conn.oauthFailed`,
    /// `mcp.oauth`).
    public enum SignInEnd: Sendable, Equatable {
        /// The browser closed and the sign-in never finished.
        case cancelled
        /// The provider or Hermes said no, in these words (empty when they gave none).
        case refused(String)
        /// The sign-in couldn't start or be followed.
        case failed(any Error)

        public static func == (lhs: SignInEnd, rhs: SignInEnd) -> Bool {
            switch (lhs, rhs) {
            case (.cancelled, .cancelled): true
            case (.refused(let a), .refused(let b)): a == b
            default: false
            }
        }
    }

    /// `conn.nousSignIn`, `conn.oauthFailed`, `mcp.oauth`: a sign-in to `what` (Nous, an app or an
    /// MCP server) that didn't finish, said every time, never silent.
    public static func signIn(_ end: SignInEnd, to what: String, nous: Bool = false, gateway: String) -> Problem {
        let id = nous ? "conn.nousSignIn" : "conn.oauthFailed"
        let headline = nous ? String(localized: "Couldn't sign in to Nous") : String(localized: "\(what) didn't finish signing in")
        switch end {
        case .cancelled:
            return Problem(
                id, .plugins, "§11.2", tone: .warning, headline: String(localized: "Sign-in was cancelled"),
                cause: String(localized: "The browser closed before the sign-in to \(what) finished."),
                actions: [.tryAgain], detail: Detail(domain: "SignIn", code: 1))
        case .refused(let words):
            let words: String = VisibleText.of(firstLine(words))
            return Problem(
                id, .plugins, "§11.2", tone: .refusal, headline: headline,
                cause: words.isEmpty ? String(localized: "It didn't say why.") : words,
                actions: [.tryAgain, .copyDetails], detail: Detail(domain: "SignIn", code: 2))
        case .failed(let error):
            return appsStep(error, headline: headline, gateway: gateway)
        }
    }

    /// `tool.keySave`: a toolset key the gateway didn't take. The app doesn't keep keys, so the
    /// fix is to add it again, never Try Again.
    public static func toolsetKeySave(_ error: any Error, toolset: String, gateway: String) -> Problem {
        let step = appsStep(error, headline: String(localized: "Couldn't save the key for \(toolset)"), gateway: gateway)
        return Problem(
            "tool.keySave", .plugins, "§11.3", tone: step.tone, headline: step.headline,
            cause: [step.cause, String(localized: "Add it again.")].compactMap { $0 }.joined(separator: " "),
            actions: [.copyDetails], detail: step.detail)
    }

    /// `conn.blockUnread`: whether apps are off, signed out or not in the plan couldn't be read,
    /// so the page says so rather than asking to sign in.
    public static func appsUnread(_ error: any Error, gateway: String) -> Problem {
        Problem(
            "conn.blockUnread", .plugins, "§11.2", headline: String(localized: "Couldn't check \(gateway)'s apps"),
            cause: pluginCause(error, gateway: gateway), actions: [.checkAgain, .copyDetails], detail: errorDetail(error))
    }

    /// `plugin.hubUnread` (`docs/errors.md` §15.4): a read the Plugins hub needs, of the gateway's
    /// machine (`what` is "\(gateway)'s system") or of one plugin there, didn't answer. The page
    /// keeps going without it, and `fallback` says what it can't show meanwhile.
    public static func pluginHubUnread(_ error: any Error, what: String, gateway: String, fallback: String) -> Problem {
        Problem(
            "plugin.hubUnread", .plugins, "§11.1", tone: .warning, headline: String(localized: "Couldn't check \(what)"),
            cause: pluginCause(error, gateway: gateway), actions: [.checkAgain, .copyDetails], detail: errorDetail(error),
            fallback: fallback)
    }

    /// `plugin.lookupFailed`: the gateway couldn't be asked whether `name` is in the catalog,
    /// which is never the same as "not in the catalog".
    public static func catalogLookUp(_ error: any Error, name: String, gateway: String) -> Problem {
        Problem(
            "plugin.lookupFailed", .plugins, "§11.1", headline: String(localized: "Couldn't look up \(name)"),
            cause: pluginCause(error, gateway: gateway), actions: [.checkAgain, .copyDetails], detail: errorDetail(error))
    }

    /// `plugin.envReload`: a plugin's keys were written, but Hermes didn't reload them, so the
    /// plugin doesn't have them yet. Try Again asks for the reload alone; the keys stay saved.
    public static func keysNotReloaded(_ error: any Error, gateway: String) -> Problem {
        Problem(
            "plugin.envReload", .plugins, "§11.3", tone: .warning, headline: String(localized: "Keys saved, but not loaded yet"),
            cause: pluginCause(error, gateway: gateway),
            fix: [String(localized: "Try again, or restart the gateway on \(gateway) to load them.")],
            actions: [.tryAgain, .copyDetails], detail: errorDetail(error))
    }

    /// `plugin.notInCatalog`: a link named a plugin the catalog, as this device read it, hasn't got.
    public static func notInCatalog(_ name: String) -> Problem {
        Problem(
            "plugin.notInCatalog", .plugins, "§11.1", tone: .warning, headline: String(localized: "\(name) isn't in the Hermes catalog"),
            cause: String(localized: "The catalog this device read last doesn't list it."),
            actions: [.checkAgain], detail: Detail(domain: "Catalog", code: 0))
    }
}

// MARK: - Device permissions

extension Problem {
    /// The words for a device permission that's off (`docs/errors.md` §12): denied, which the
    /// person can turn on in Settings, or restricted by Screen Time or a profile, which they
    /// can't from here.
    public struct PermissionWords: Sendable, Equatable {
        public let headline: String
        /// The way to turn it on, nil when Settings on this device can't.
        public let path: String?
        public let opensSettings: Bool
    }

    public static func permission(_ name: String, restricted: Bool, path: String, device: ClientApp.Device) -> PermissionWords {
        if restricted {
            let deviceWord = Context(device: device).deviceWord
            return PermissionWords(
                headline: String(localized: "\(name) is blocked on this \(deviceWord) by Screen Time or a profile"),
                path: String(localized: "Whoever manages Screen Time or the profile on this \(deviceWord) can allow it."),
                opensSettings: false)
        }
        return PermissionWords(headline: String(localized: "\(name) is off for Hermes"), path: path, opensSettings: true)
    }
}
