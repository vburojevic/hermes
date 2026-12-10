import Foundation
import Testing
@testable import HermesKit
import HermesPush

/// The notification and widget rows (`docs/errors.md` §12, §13.1 to §13.3): what the app used to
/// drop or show as raw text now has a headline, a cause and a fix or fallback.
@Suite("Problem notification and widget rows")
struct NotificationProblemTests {
    private static let gateway = Problem.Context(host: "studio-mac", port: 8642, name: "Studio Mac", device: .iphone)

    // MARK: The relay (§13.1 push.relay)

    @Test func aMissingRelayFieldIsUnknownNeverOk() {
        #expect(AppPushClient.RelayHealth.registered(nil) == .unknown)
        #expect(AppPushClient.RelayHealth.status(nil) == .unknown)
        #expect(AppPushClient.RelayHealth.status(.number(3)) == .unknown)
        #expect(AppPushClient.RelayHealth.registered(.string("ok")) == .ok)
        #expect(AppPushClient.RelayHealth.status(.null) == .ok)
        #expect(AppPushClient.RelayHealth.status(.string("  ")) == .ok)
        #expect(AppPushClient.RelayHealth.registered(.string("error: relay HTTP 503")) == .failing("relay HTTP 503"))
    }

    @Test func aHealthyRelayHasNoRow() {
        #expect(Problem.pushRelay(.ok, gateway: "Studio Mac") == nil)
    }

    @Test func anUnknownRelayAsksToCheckAgain() throws {
        let problem = try #require(Problem.pushRelay(.unknown, gateway: "Studio Mac"))
        #expect(problem.id == "push.relay")
        #expect(problem.headline == "Couldn't check the push relay")
        #expect(problem.cause == "The app's push plugin on Studio Mac didn't say whether it can reach the relay.")
        #expect(problem.actions == [.checkAgain])
        #expect(problem.fallback == "Until then, what Studio Mac needs from you shows only while Hermes is open.")
    }

    @Test func aFailingRelayNamesItsCauseWithoutItsWords() throws {
        let cases: [(String, String, Int?)] = [
            ("relay HTTP 503", "The relay had a problem of its own (503).", 503),
            ("relay rate limit", "The relay is limiting how often Studio Mac sends.", nil),
            ("relay refused this installation", "The relay didn't accept Studio Mac's installation.", nil),
            ("ReadTimeout: timed out", "The relay didn't answer Studio Mac in time.", nil),
            ("ConnectError: [Errno 8] nodename nor servname provided", "Studio Mac couldn't reach the relay.", nil),
            ("something else", "The relay sent an error this app doesn't recognize.", nil),
        ]
        for (words, cause, status) in cases {
            let problem = try #require(Problem.pushRelay(.failing(words), gateway: "Studio Mac"))
            #expect(problem.headline == "The push relay isn't answering")
            #expect(problem.cause == cause)
            #expect(problem.actions == [.checkAgain, .copyDetails])
            #expect(problem.detail?.domain == "AppPushClient.relay")
            #expect(problem.detail?.status == status)
            #expect(!problem.message.contains(words))
        }
    }

    // MARK: Checking push (§13.1)

    @Test func anOldPluginsUnreadableAnswerOffersUpdate() {
        let old = Problem.pushCheckFailed(AppPushClient.Failure.malformed, version: "1.0.0", in: Self.gateway)
        #expect(old.id == "push.malformed")
        #expect(old.actions == [.update, .checkAgain])
        #expect(old.cause?.contains("version 1.0.0") == true)

        let current = Problem.pushMalformed(version: AppPlugin.push.minimumVersion, in: Self.gateway)
        #expect(current.actions == [.checkAgain])

        let silent = Problem.pushMalformed(version: nil, in: Self.gateway)
        #expect(silent.cause == "Studio Mac didn't say which version of the plugin it has.")
    }

    @Test func aConnectionFailureSaysWhichGateway() {
        let problem = Problem.pushCheckFailed(URLError(.timedOut), version: nil, in: Self.gateway)
        #expect(problem.id == "push.checkFailed")
        #expect(problem.headline == "Couldn't check push on Studio Mac")
        #expect(problem.actions == [.checkAgain])
        #expect(problem.detail?.domain == NSURLErrorDomain)
    }

    // MARK: Turning push on (§13.1 push.sheetClosed)

    @Test func theSetupSheetsGiveUpSaysWhatHappened() {
        let problem = Problem.pushSetupNoAnswer(gateway: "Studio Mac")
        #expect(problem.id == "push.sheetClosed")
        #expect(problem.headline == "Studio Mac didn't finish turning on notifications")
        #expect(problem.actions == [.checkAgain])
        #expect(problem.fallback != nil)

        let ended = Problem.pushSetupEnded("Studio Mac is offline.", gateway: "Studio Mac")
        #expect(ended.cause == "Studio Mac is offline.")
        #expect(ended.actions == [.checkAgain])
    }

    @Test func timeSensitiveOffOpensSettings() {
        let problem = Problem.pushTimeSensitive
        #expect(problem.id == "push.timeSensitive")
        #expect(problem.actions == [.openSettings(.app)])
        #expect(problem.fix.first?.contains("Time Sensitive Notifications") == true)
    }

    // MARK: Live Activities (§13.1 push.activityEnded)

    @Test func anEndedActivitySaysWhyInShort() {
        #expect(Problem.pushActivityEnded(.stopped) == "Didn't finish: it was stopped")
        #expect(Problem.pushActivityEnded(nil) == "Didn't finish")
        #expect(Problem.pushActivityEnded(.failed("Provider rate limit\nTraceback…")) == "Didn't finish: Provider rate limit")
        let long = Problem.pushActivityEnded(.failed(String(repeating: "a", count: 200)))
        #expect(long.count <= "Didn't finish: ".count + 80)
        #expect(long.hasSuffix("…"))
    }

    // MARK: Notices this device couldn't read (§13.2 push.undecryptable)

    @Test func unreadableNoticesNameTheirReason() {
        let one = Problem.pushUndecryptable(.init(reason: .noKey, version: 1))
        #expect(one.id == "push.undecryptable")
        #expect(one.headline == "A notification couldn't be read on this device")
        #expect(one.detail == Problem.Detail(domain: "PushEnvelope.v1", code: 1))
        #expect(one.actions == [.checkAgain, .copyDetails])

        let many = Problem.pushUndecryptable(.init(reason: .newerVersion, version: 3, count: 4))
        #expect(many.headline == "4 notifications couldn't be read on this device")
        #expect(many.fix == ["Update Hermes from the App Store."])
        #expect(Problem.pushUndecryptable(.init(reason: .malformed, version: 1)).detail?.code == 3)
        #expect(Problem.pushUndecryptable(.init(reason: .timedOut, version: 1)).detail?.code == 4)
    }

    @Test func unreadableNoticesCountUpAndClear() {
        let shared = PushShared(suiteName: "notification-problem-tests-\(UUID().uuidString)")
        shared.noteUnreadable(.noKey, version: 1)
        shared.noteUnreadable(.timedOut, version: 1)
        #expect(shared.unreadableNotices?.count == 2)
        #expect(shared.unreadableNotices?.reason == .timedOut)
        shared.clearUnreadable()
        #expect(shared.unreadableNotices == nil)
    }

    // MARK: The permission sheet (§12)

    @Test func notificationsOffSaysHowToTurnThemOn() {
        let problem = Problem.notificationsOff
        #expect(problem.id == "perm.notifications")
        #expect(problem.headline == "Notifications are off")
        #expect(problem.actions == [.openSettings(.app)])
        #expect(problem.fix.first?.contains("turn on Allow Notifications") == true)
        #expect(problem.fallback != nil)
    }

    @Test func aFailedAskOffersTryAgain() {
        let problem = Problem.notificationsAskFailed(NSError(domain: "UNErrorDomain", code: 1))
        #expect(problem.id == "perm.notificationsPrime")
        #expect(problem.actions == [.tryAgain, .copyDetails])
        #expect(problem.detail?.domain == "UNErrorDomain")
        #if os(macOS)
        #expect(problem.fix == ["Try Again. If it keeps happening, turn notifications on for Hermes in System Settings."])
        #endif
    }

    // MARK: Widgets (§13.3)

    @Test func everySignerFailureSaysNothingWasSent() {
        let failures: [Problem.SignerFailure] = [.noPasscode, .notEnrolled, .biometryOff, .lockedOut, .failed]
        for failure in failures {
            let problem = Problem.widgetSigner(failure, passcodePath: "In Settings, open Face ID & Passcode.")
            #expect(problem.id == "widget.signer")
            #expect(problem.headline == "Couldn't confirm it's you, so nothing was sent")
            #expect(!problem.fix.isEmpty)
        }
        let noPasscode = Problem.widgetSigner(.noPasscode, passcodePath: "In Settings, open Face ID & Passcode.")
        #expect(noPasscode.fix == ["In Settings, open Face ID & Passcode."])
        #expect(noPasscode.actions == [.openSettings(.app)])
        #expect(noPasscode.fallback == "You can answer it on another device.")
        #expect(Problem.widgetSigner(.failed, passcodePath: "").actions.isEmpty)
        #expect(Problem.widgetSigner(.lockedOut, passcodePath: "").fallback != nil)
    }

    @Test func unsignedAnswersAreAWarningWithAFallback() {
        let problem = Problem.widgetUnsigned
        #expect(problem.id == "widget.signer")
        #expect(problem.tone == .warning)
        #expect(problem.fallback == "Answers still go once Face ID or Touch ID confirms it's you.")
    }

    @Test func aMissingWidgetSaysWhy() {
        let gone = Problem.widgetMissing(nil, in: Self.gateway)
        #expect(gone.id == "widget.missing")
        #expect(gone.cause == "It isn't in this chat on Studio Mac anymore.")
        #expect(gone.actions == [.tryAgain])

        let offline = Problem.widgetMissing(URLError(.notConnectedToInternet), in: Self.gateway)
        #expect(offline.headline == "Couldn't load this widget")
        #expect(offline.actions == [.tryAgain, .copyDetails])
        #expect(offline.detail?.domain == NSURLErrorDomain)
    }

    @Test func anUnknownWidgetAsksForAnUpdate() {
        let problem = Problem.widgetUnknownType
        #expect(problem.id == "widget.unknownType")
        #expect(problem.headline == "Update the Hermes app to see this widget")
        #expect(problem.fallback == "It's shown as text until then.")
    }
}
