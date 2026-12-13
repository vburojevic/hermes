import Foundation
import HermesPush

// The notification rows of `docs/errors.md` §13.1 and §13.2: what the app used to drop or show
// as raw text, now with a headline, a cause and a fix or fallback.
extension Problem {
    // MARK: The relay (§13.1 push.relay)

    /// What notifications from a gateway do while its relay is down or unchecked.
    private static func relayFallback(_ gateway: String) -> String {
        String(localized: "Until then, what \(gateway) needs from you shows only while Hermes is open.")
    }

    /// `push.relay`: the gateway's push plugin can't reach the relay, or didn't say whether it
    /// can. Nil when it can. The plugin's own words may carry the relay's address, so the row
    /// names a cause sorted from them and Copy Details carries only the HTTP status.
    public static func pushRelay(_ health: AppPushClient.RelayHealth, gateway: String) -> Problem? {
        switch health {
        case .ok:
            return nil
        case .unknown:
            return Problem(
                "push.relay", .notifications, "§13.1", tone: .warning,
                headline: String(localized: "Couldn't check the push relay"),
                cause: String(localized: "The app's push plugin on \(gateway) didn't say whether it can reach the relay."),
                fix: [String(localized: "Check Again. If it stays unknown, update the plugin.")],
                actions: [.checkAgain], detail: Detail(domain: "AppPushClient.relay", code: 0),
                fallback: relayFallback(gateway))
        case .failing(let words):
            let reason = RelayReason(words)
            return Problem(
                "push.relay", .notifications, "§13.1", tone: .warning,
                headline: String(localized: "The push relay isn't answering"),
                cause: reason.cause(gateway: gateway), fix: [reason.fix(gateway: gateway)],
                actions: [.checkAgain, .copyDetails],
                detail: Detail(domain: "AppPushClient.relay", code: reason.code, status: reason.status),
                fallback: relayFallback(gateway))
        }
    }

    /// The relay's failure, sorted from the push plugin's words (`relay.py`: "relay HTTP 503",
    /// "relay rate limit", "relay refused this installation", or httpx's own error).
    struct RelayReason: Equatable {
        enum Kind: Int { case unknown = 1, timeout, unreachable, rateLimited, refused, serverError }

        let kind: Kind
        let status: Int?

        init(_ words: String) {
            let text = words.lowercased()
            status = Self.httpStatus(in: text)
            if text.contains("rate limit") || status == 429 {
                kind = .rateLimited
            } else if text.contains("refused this installation") || text.contains("refused registration")
                        || status == 401 || status == 403 {
                kind = .refused
            } else if let status, status >= 500 {
                kind = .serverError
            } else if text.contains("timed out") || text.contains("timeout") {
                kind = .timeout
            } else if text.contains("connect") || text.contains("name or service") || text.contains("nodename")
                        || text.contains("unreachable") || text.contains("errno") {
                kind = .unreachable
            } else {
                kind = .unknown
            }
        }

        var code: Int { kind.rawValue }

        /// The number after "HTTP ", when the words carry one.
        static func httpStatus(in text: String) -> Int? {
            guard let range = text.range(of: "http ") else { return nil }
            let digits = text[range.upperBound...].prefix { $0.isNumber }
            guard digits.count == 3, let status = Int(digits) else { return nil }
            return status
        }

        func cause(gateway: String) -> String {
            switch kind {
            case .timeout: String(localized: "The relay didn't answer \(gateway) in time.")
            case .unreachable: String(localized: "\(gateway) couldn't reach the relay.")
            case .rateLimited: String(localized: "The relay is limiting how often \(gateway) sends.")
            case .refused: String(localized: "The relay didn't accept \(gateway)'s installation.")
            case .serverError: String(localized: "The relay had a problem of its own (\(String(status ?? 500))).")
            case .unknown: String(localized: "The relay sent an error this app doesn't recognize.")
            }
        }

        func fix(gateway: String) -> String {
            switch kind {
            case .timeout, .unreachable:
                String(localized: "Check that \(gateway) can reach the internet, then Check Again.")
            case .rateLimited, .serverError:
                String(localized: "It usually clears by itself in a few minutes. Check Again later.")
            case .refused:
                String(localized: "Restart the gateway on \(gateway) so the plugin registers again, then Check Again.")
            case .unknown:
                String(localized: "Check Again. If it keeps failing, restart the gateway on \(gateway).")
            }
        }
    }

    // MARK: Checking push on a gateway (§13.1)

    /// Why checking push on a gateway failed: the plugin's refusal, an answer this app can't read
    /// (with Update when the plugin is older than this app needs), or the connection's cause.
    public static func pushCheckFailed(_ error: any Error, version: String?, in context: Context) -> Problem {
        if let failure = error as? AppPushClient.Failure {
            if case .malformed = failure { return pushMalformed(version: version, in: context) }
            return Problem.of(failure, in: context)
        }
        return Problem(
            "push.checkFailed", .notifications, "§13.1",
            headline: String(localized: "Couldn't check push on \(context.nameWord)"),
            cause: changeCause(error, in: context), actions: [.checkAgain], detail: detail(of: error))
    }

    /// `push.malformed`, naming the plugin's version and offering Update when it's older than
    /// this app needs.
    public static func pushMalformed(version: String?, in context: Context) -> Problem {
        let minimum = AppPlugin.push.minimumVersion
        let outdated = version.map { !AppPlugin.version($0, isAtLeast: minimum) } ?? false
        let cause: String
        if let version, outdated {
            cause = String(localized: "\(context.nameWord) has version \(version) of the plugin; this app needs \(minimum) or newer.")
        } else if let version {
            cause = String(localized: "\(context.nameWord) has version \(version) of the plugin.")
        } else {
            cause = String(localized: "\(context.nameWord) didn't say which version of the plugin it has.")
        }
        return Problem(
            "push.malformed", .notifications, "§13.1",
            headline: String(localized: "The Hermes app plugin answered in a way this app doesn't understand"),
            cause: cause,
            fix: [outdated
                ? String(localized: "Update the plugin, then Check Again.")
                : String(localized: "Check Again. If it keeps happening, update the plugin and restart the gateway.")],
            actions: outdated ? [.update, .checkAgain] : [.checkAgain],
            detail: Detail(domain: "AppPushClient", code: 2))
    }

    // MARK: Turning push on (§13.1 push.sheetClosed)

    /// The setup sheet's give-up: the gateway didn't finish turning push on within a minute.
    public static func pushSetupNoAnswer(gateway: String) -> Problem {
        Problem(
            "push.sheetClosed", .notifications, "§13.1", tone: .warning,
            headline: String(localized: "\(gateway) didn't finish turning on notifications"),
            cause: String(localized: "The app's push plugin didn't answer for a minute."),
            fix: [String(localized: "Check that \(gateway) is running and the plugin is installed, then Check Again.")],
            actions: [.checkAgain], fallback: String(localized: "Chats still work; notifications start once it answers."))
    }

    /// The setup sheet's stop: the check ended in a state that isn't on (offline, not registered).
    public static func pushSetupEnded(_ reason: String, gateway: String) -> Problem {
        Problem(
            "push.sheetClosed", .notifications, "§13.1", tone: .warning,
            headline: String(localized: "Notifications aren't on for \(gateway) yet"),
            cause: reason, fix: [String(localized: "Check Again once it's fixed.")], actions: [.checkAgain])
    }

    // MARK: Live Activities (§13.1 push.activityEnded)

    /// The words a Live Activity ends with when its turn didn't finish: the short cause, never
    /// Hermes's whole error.
    public static func pushActivityEnded(_ state: AssistantTurn.State?) -> String {
        switch state {
        case .failed(let message):
            let reason = runFailed(message).headline
            let short = reason.count > 80 ? String(reason.prefix(79)) + "…" : reason
            return String(localized: "Didn't finish: \(short)")
        case .stopped:
            return String(localized: "Didn't finish: it was stopped")
        default:
            return String(localized: "Didn't finish")
        }
    }

    // MARK: The permission sheet (§12 perm.notificationsPrime)

    /// `perm.notifications`: the person said no at the system's question, or turned
    /// notifications off. The permission sheet stays open on these words.
    public static var notificationsOff: Problem {
        #if os(macOS)
        let path = String(localized: "In System Settings, open Notifications, then Hermes, and turn on Allow Notifications.")
        #else
        let path = String(localized: "In Settings, open Notifications, then Hermes, and turn on Allow Notifications.")
        #endif
        return Problem(
            "perm.notifications", .notifications, "§12", tone: .warning,
            headline: String(localized: "Notifications are off"),
            cause: String(localized: "Hermes can't reach you when it needs an answer."),
            fix: [path], actions: [.openSettings(.app)],
            fallback: String(localized: "What Hermes needs from you shows while the app is open."))
    }

    /// `perm.notificationsPrime`: asking the system for notifications threw, so no question showed.
    public static func notificationsAskFailed(_ error: any Error) -> Problem {
        #if os(macOS)
        let fix = String(localized: "Try Again. If it keeps happening, turn notifications on for Hermes in System Settings.")
        #else
        let fix = String(localized: "Try Again. If it keeps happening, turn notifications on for Hermes in Settings.")
        #endif
        return Problem(
            "perm.notificationsPrime", .notifications, "§12",
            headline: String(localized: "Couldn't ask for notifications"),
            cause: String(localized: "The system didn't show its question."),
            fix: [fix], actions: [.tryAgain, .copyDetails], detail: detail(of: error))
    }

    // MARK: Time Sensitive (§13.1 push.timeSensitive)

    /// Time Sensitive is off for Hermes: requests that pause Hermes wait in Focus.
    public static var pushTimeSensitive: Problem {
        Problem(
            "push.timeSensitive", .notifications, "§13.1", tone: .warning,
            headline: String(localized: "Time Sensitive is off for Hermes"),
            cause: String(localized: "Requests that pause Hermes wait until a Focus ends."),
            fix: [String(localized: "In Settings, open Notifications, then Hermes, and turn on Time Sensitive Notifications.")],
            actions: [.openSettings(.app)])
    }

    // MARK: Notices this device couldn't read (§13.2 push.undecryptable)

    /// `push.undecryptable`: notices that arrived but couldn't be opened here, so they showed
    /// only the relay's kind-only text.
    public static func pushUndecryptable(_ notices: PushShared.UnreadableNotices) -> Problem {
        let headline = notices.count > 1
            ? String(localized: "\(notices.count) notifications couldn't be read on this device")
            : String(localized: "A notification couldn't be read on this device")
        let cause: String
        let fix: String
        let code: Int
        switch notices.reason {
        case .noKey:
            cause = String(localized: "It was sealed to a key this device doesn't have, usually after Hermes was reinstalled or the device restored.")
            fix = String(localized: "Check Again sends this device's keys to your gateways again.")
            code = 1
        case .newerVersion:
            cause = String(localized: "It was sealed in a newer format than this version of Hermes reads.")
            fix = String(localized: "Update Hermes from the App Store.")
            code = 2
        case .malformed:
            cause = String(localized: "Its sealed part arrived damaged.")
            fix = String(localized: "Check Again. If it keeps happening, update the push plugin on your gateways.")
            code = 3
        case .timedOut:
            cause = String(localized: "iOS gave Hermes too little time to open it.")
            fix = String(localized: "It usually clears by itself. Open Hermes to see what it said.")
            code = 4
        }
        return Problem(
            "push.undecryptable", .notifications, "§13.2", tone: .warning, headline: headline, cause: cause, fix: [fix],
            actions: [.checkAgain, .copyDetails], detail: Detail(domain: "PushEnvelope.v\(notices.version)", code: code),
            fallback: String(localized: "It showed as a plain notice; open Hermes to see it."))
    }

    // MARK: Widgets (§13.3 widget.signer, widget.missing, widget.unknownType)

    /// Why Face ID, Touch ID or the passcode didn't confirm a widget's answer.
    public enum SignerFailure: Sendable, Equatable {
        /// No Face ID, Touch ID or passcode is set up on this device.
        case noPasscode
        /// Face ID or Touch ID has no face or finger enrolled.
        case notEnrolled
        /// Face ID or Touch ID is off for Hermes.
        case biometryOff
        /// Too many failed tries.
        case lockedOut
        /// It didn't recognize the person.
        case failed
    }

    /// `widget.signer`: the answer wasn't sent because the check didn't pass. `passcodePath` is
    /// where this device sets up a passcode (the app knows its platform's path). The card's
    /// buttons stay as they were, so answering again is the retry.
    public static func widgetSigner(_ failure: SignerFailure, passcodePath: String) -> Problem {
        let headline = String(localized: "Couldn't confirm it's you, so nothing was sent")
        let another = String(localized: "You can answer it on another device.")
        switch failure {
        case .noPasscode:
            return Problem(
                "widget.signer", .widgets, "§13.3", headline: headline,
                cause: String(localized: "This answer needs Face ID, Touch ID or a passcode, and this device has none set up."),
                fix: [passcodePath], actions: [.openSettings(.app)], fallback: another)
        case .notEnrolled:
            return Problem(
                "widget.signer", .widgets, "§13.3", headline: headline,
                cause: String(localized: "Face ID or Touch ID has nothing enrolled on this device."),
                fix: [passcodePath], actions: [.openSettings(.app)], fallback: another)
        case .biometryOff:
            #if os(macOS)
            let fix = String(localized: "Open the lid or connect the Touch ID keyboard, then answer again.")
            let actions: [Action] = []
            #else
            let fix = String(localized: "In Settings, open Hermes and turn on Face ID, then answer again.")
            let actions: [Action] = [.openSettings(.app)]
            #endif
            return Problem(
                "widget.signer", .widgets, "§13.3", headline: headline,
                cause: String(localized: "Face ID or Touch ID isn't available to Hermes right now."),
                fix: [fix], actions: actions, fallback: another)
        case .lockedOut:
            return Problem(
                "widget.signer", .widgets, "§13.3", headline: headline,
                cause: String(localized: "Too many tries that didn't match locked Face ID or Touch ID."),
                fix: [String(localized: "Unlock this device with its passcode, then answer again.")], fallback: another)
        case .failed:
            return Problem(
                "widget.signer", .widgets, "§13.3", headline: headline,
                cause: String(localized: "Face ID or Touch ID didn't recognize you."),
                fix: [String(localized: "Answer again to try once more.")])
        }
    }

    /// `widget.signer`, in Setup: this device's signing key can't sign, so answers that need it
    /// went with Face ID alone, and the plugin decides what that's worth.
    public static var widgetUnsigned: Problem {
        Problem(
            "widget.signer", .widgets, "§13.3", tone: .warning,
            headline: String(localized: "Answers go without this device's signature"),
            cause: String(localized: "This device's signing key can't sign, so Face ID or Touch ID alone confirms answers."),
            fix: [String(localized: "Hermes makes a new key with the next answer that needs one.")],
            fallback: String(localized: "Answers still go once Face ID or Touch ID confirms it's you."))
    }

    /// `widget.missing`: a reply names a widget this device has no copy of. `error` is why
    /// reading the chat again failed; nil when it answered without the widget.
    public static func widgetMissing(_ error: (any Error)?, in context: Context) -> Problem {
        guard let error else {
            return Problem(
                "widget.missing", .widgets, "§13.3",
                headline: String(localized: "Couldn't load this widget"),
                cause: String(localized: "It isn't in this chat on \(context.nameWord) anymore."),
                fix: [String(localized: "Try Again. If it's still missing, ask for it again in the chat.")],
                actions: [.tryAgain])
        }
        let base = Problem.of(error, in: context)
        return Problem(
            "widget.missing", .widgets, "§13.3",
            headline: String(localized: "Couldn't load this widget"),
            cause: areaCause(base, in: context), fix: base.fix, actions: [.tryAgain, .copyDetails],
            detail: base.detail ?? detail(of: error))
    }

    /// `widget.unknownType`: the widget is a kind, or a version, newer than this app draws. The
    /// app is what's behind, never Hermes.
    public static var widgetUnknownType: Problem {
        #if os(macOS)
        let fix = String(localized: "Choose Hermes > Check for Updates… to get the newest version.")
        #else
        let fix = String(localized: "Update Hermes from the App Store.")
        #endif
        return Problem(
            "widget.unknownType", .widgets, "§13.3", tone: .warning,
            headline: String(localized: "Update the Hermes app to see this widget"),
            cause: String(localized: "It's a kind of widget this version of the app doesn't draw yet."),
            fix: [fix], fallback: String(localized: "It's shown as text until then."))
    }
}
