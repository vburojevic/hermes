import Foundation
@testable import HermesKit
import Testing

/// A notice or chat link holds the window against its restore only while it decides and after it
/// opens something; one that opens nothing lets the window come back where it was
/// (`docs/notifications.md` §3).
@Suite("Outside choice")
struct OutsideChoiceTests {
    private let tap = ContinuousClock.now

    @Test("Nothing tapped holds nothing")
    func idle() {
        #expect(OutsideChoice().hold(at: tap) == .free)
    }

    @Test("A tap still deciding holds the window, as one waiting for the gateway's lists does")
    func decidingHolds() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        #expect(choice.hold(at: tap) == .deciding)
        #expect(choice.hold(at: tap + .seconds(30)) == .deciding)
        #expect(choice.hold(at: tap + OutsideChoice.holds) == .free)
    }

    @Test("A tap that opened a chat holds the window for 45 s from the tap, and a restore is dropped")
    func openedHolds() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        #expect(choice.ended(opened: true, at: tap + .seconds(5)) == .opened)
        #expect(choice.hold(at: tap + .seconds(5)) == .chosen)
        #expect(choice.hold(at: tap + .seconds(44)) == .chosen)
        #expect(choice.hold(at: tap + .seconds(45)) == .free)
    }

    @Test("A route that opens something after the hold ran out still settles as opened, never released")
    func lateOpenIsNotRelease() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        #expect(choice.ended(opened: true, at: tap + OutsideChoice.holds) == .opened)
        #expect(choice.hold(at: tap + OutsideChoice.holds) == .free)
    }

    @Test("A link that stays put lets the window come back where it was at once")
    func stayReleases() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        #expect(choice.ended(opened: false, at: tap + .seconds(5)) == .released)
        #expect(choice.hold(at: tap + .seconds(5)) == .free)
    }

    @Test("An earlier tap's choice wins over a newer one still deciding, and a stay keeps it held")
    func chosenWinsOverDeciding() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        choice.ended(opened: true, at: tap)
        choice.began(at: tap + .seconds(10))
        #expect(choice.hold(at: tap + .seconds(12)) == .chosen)
        #expect(choice.ended(opened: false, at: tap + .seconds(12)) == .held)
        #expect(choice.hold(at: tap + .seconds(12)) == .chosen)
        #expect(choice.hold(at: tap + .seconds(45)) == .free)
    }

    @Test("Once an earlier choice runs out, a newer tap still deciding holds as deciding")
    func decidingAfterChoiceRunsOut() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        choice.ended(opened: true, at: tap)
        choice.began(at: tap + .seconds(40))
        #expect(choice.hold(at: tap + .seconds(50)) == .deciding)
    }

    @Test("A newer tap replaces the one deciding, and only its end counts")
    func newerTapReplaces() {
        var choice = OutsideChoice()
        choice.began(at: tap)
        choice.began(at: tap + .seconds(20))
        #expect(choice.hold(at: tap + .seconds(50)) == .deciding)
        #expect(choice.ended(opened: false, at: tap + .seconds(25)) == .released)
        #expect(choice.hold(at: tap + .seconds(25)) == .free)
    }

    @Test("An end with no tap deciding settles nothing")
    func endWithoutTap() {
        var choice = OutsideChoice()
        #expect(choice.ended(opened: true, at: tap) == nil)
        #expect(choice.hold(at: tap) == .free)
        choice.began(at: tap)
        choice.ended(opened: false, at: tap)
        #expect(choice.ended(opened: false, at: tap + .seconds(1)) == nil)
    }
}
