import Foundation
@testable import HermesPush
import Testing

/// The compact Island's helper count beside the timer (`docs/notifications.md` §4.1): only under
/// 10:00, and the stale date that draws the Island again at 10:00 when no update comes.
@Suite struct CompactHelpersTests {
    let now = Date(timeIntervalSince1970: 1_792_000_000)

    func working(since seconds: TimeInterval, helpers: Int? = 2) -> TurnActivityState {
        TurnActivityState(phase: .working, startedAt: now.addingTimeInterval(-seconds), helpers: helpers)
    }

    @Test(arguments: [(0.0, true), (252, true), (599.9, true), (600, false), (601, false), (3600, false)])
    func theCountShowsOnlyUnderTenMinutes(elapsed: TimeInterval, shown: Bool) {
        #expect(working(since: elapsed).showsCompactHelpers(at: now, isStale: false) == shown)
    }

    @Test func aStaleActivityNeverShowsTheCount() {
        #expect(!working(since: 30).showsCompactHelpers(at: now, isStale: true))
    }

    @Test func noHelpersNeedsYouOrNoStartShowNoCount() {
        #expect(!working(since: 30, helpers: nil).showsCompactHelpers(at: now, isStale: false))
        #expect(!working(since: 30, helpers: 0).showsCompactHelpers(at: now, isStale: false))
        var needsYou = working(since: 30)
        needsYou.phase = .needsYou
        #expect(!needsYou.showsCompactHelpers(at: now, isStale: false))
        #expect(!TurnActivityState(phase: .working, helpers: 2).showsCompactHelpers(at: now, isStale: false))
    }

    /// Under 10:00 with the count showing, the content goes stale at the 10:00 mark.
    @Test func theStaleDateIsTheTenMinuteMarkWhenItComesFirst() {
        let fifteen = now.addingTimeInterval(900)
        #expect(working(since: 252).staleDate(now: now, otherwise: fifteen) == now.addingTimeInterval(348))
        #expect(working(since: 252).staleDate(now: now, otherwise: nil) == now.addingTimeInterval(348))
        let soon = now.addingTimeInterval(60)
        #expect(working(since: 252).staleDate(now: now, otherwise: soon) == soon)
    }

    /// Past 10:00, or with nothing to take off, the usual stale date stands.
    @Test func otherwiseTheUsualStaleDateStands() {
        let fifteen = now.addingTimeInterval(900)
        #expect(working(since: 600).staleDate(now: now, otherwise: fifteen) == fifteen)
        #expect(working(since: 700).staleDate(now: now, otherwise: nil) == nil)
        #expect(working(since: 30, helpers: nil).staleDate(now: now, otherwise: fifteen) == fifteen)
        var needsYou = working(since: 30)
        needsYou.phase = .needsYou
        #expect(needsYou.staleDate(now: now, otherwise: nil) == nil)
    }
}
