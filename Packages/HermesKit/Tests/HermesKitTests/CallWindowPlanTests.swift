import Testing
@testable import HermesKit

/// The Mac's call window (`docs/voice.md` §4.5): a call always shows in its window, the pill or
/// the Dock.
struct CallWindowPlanTests {
    /// A call running in its window, with a chats window up.
    private func inWindow() -> CallWindowPlan {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        _ = plan.handle(.callChanged(true))
        return plan
    }

    /// The call minimised to the pill in a chats window.
    private func minimised() -> CallWindowPlan {
        var plan = inWindow()
        _ = plan.handle(.windowClosed(byPerson: true))
        return plan
    }

    /// Where the call shows: never nowhere while it lasts.
    private func shows(_ plan: CallWindowPlan) -> Bool {
        plan.window != .closed || (!plan.isExpanded && plan.pillHostOnScreen) || plan.waitsForMainWindow
    }

    // MARK: Start

    @Test func startOpensTheWindow() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        #expect(plan.handle(.callChanged(true)) == [.showWindow])
        #expect(plan.window == .onScreen)
        #expect(plan.showsCallWindow)
    }

    @Test func startWithNoChatsWindowStillOpensTheWindow() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        #expect(plan.handle(.callChanged(true)) == [.showWindow])
    }

    @Test func startTwiceOpensOnce() {
        var plan = inWindow()
        #expect(plan.handle(.callChanged(true)).isEmpty)
        #expect(plan.handle(.windowOpened).isEmpty)
    }

    /// A call that was running before the app started watching (a chats window that came back, a
    /// window that was rebuilt) gets its window.
    @Test func settleOpensTheWindowForARunningCall() {
        var plan = CallWindowPlan(hasCall: true, isExpanded: true, window: .closed, pillHostOnScreen: true)
        #expect(plan.settle() == [.showWindow])
        #expect(plan.settle().isEmpty)
    }

    @Test func settleBringsBackAMinimisedCallWithNoPill() {
        var plan = CallWindowPlan(hasCall: true, isExpanded: false, window: .closed, pillHostOnScreen: false)
        #expect(plan.settle() == [.expand, .showWindow])
    }

    @Test func settleLeavesTheWindowAloneWithoutACall() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        #expect(plan.settle().isEmpty)
    }

    // MARK: Closing the window

    @Test func closingWithAChatsWindowUpMinimisesToThePill() {
        var plan = inWindow()
        #expect(plan.handle(.windowClosed(byPerson: true)) == [.collapse])
        #expect(!plan.isExpanded)
        #expect(plan.window == .closed)
        #expect(shows(plan))
        // `TalkCenter` answers the collapse: nothing more to do.
        #expect(plan.handle(.expandedChanged(false)).isEmpty)
    }

    @Test func closingWithNoChatsWindowBringsOneForward() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        _ = plan.handle(.callChanged(true))
        #expect(plan.handle(.windowClosed(byPerson: true)) == [.collapse, .showMainWindow])
        #expect(plan.waitsForMainWindow)
        // It comes with the pill.
        #expect(plan.handle(.pillHostChanged(true)).isEmpty)
        #expect(!plan.waitsForMainWindow)
        #expect(shows(plan))
    }

    @Test func closingWithNoChatsWindowAndNoneComingReopensTheWindow() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        _ = plan.handle(.callChanged(true))
        _ = plan.handle(.windowClosed(byPerson: true))
        #expect(plan.handle(.mainWindowWaitEnded) == [.expand, .showWindow])
        #expect(plan.isExpanded)
        #expect(plan.window == .onScreen)
    }

    /// The window closing because the app closed it (the call ended or was minimised) is no
    /// minimise of its own.
    @Test func theAppsOwnCloseChangesNothing() {
        var plan = inWindow()
        _ = plan.handle(.callChanged(false))
        #expect(plan.handle(.windowClosed(byPerson: false)).isEmpty)
    }

    @Test func closingWithoutACallDoesNothing() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        #expect(plan.handle(.windowClosed(byPerson: true)).isEmpty)
    }

    // MARK: Minimised by the app

    /// Type, a setup note and a fix minimise the call: the window goes, the pill shows.
    @Test func typeClosesTheWindowForThePill() {
        var plan = inWindow()
        #expect(plan.handle(.expandedChanged(false)) == [.closeWindow])
        #expect(plan.window == .closed)
        #expect(plan.handle(.windowClosed(byPerson: false)).isEmpty)
        #expect(shows(plan))
    }

    @Test func typeWithNoChatsWindowBringsOneForward() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        _ = plan.handle(.callChanged(true))
        #expect(plan.handle(.expandedChanged(false)) == [.closeWindow, .showMainWindow])
    }

    // MARK: Reopening

    @Test func thePillShowsTheCall() {
        var plan = minimised()
        #expect(plan.handle(.showRequested) == [.expand, .showWindow])
        #expect(plan.showsCallWindow)
        // `TalkCenter` answers the expand.
        #expect(plan.handle(.expandedChanged(true)).isEmpty)
        #expect(plan.handle(.windowOpened).isEmpty)
    }

    /// The window opened by the person (the Window menu) while minimised shows the call there.
    @Test func openingTheWindowByHandExpands() {
        var plan = minimised()
        #expect(plan.handle(.windowOpened) == [.expand])
        #expect(plan.showsCallWindow)
    }

    @Test func openingTheWindowWithoutACallClosesIt() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        #expect(plan.handle(.windowOpened) == [.closeWindow])
    }

    /// Show Call, the waveform on the call's chat and ⌥⌘V bring the window forward even when it
    /// is thought to be up: it can be behind other windows.
    @Test func showRequestAlwaysBringsTheWindowForward() {
        var plan = inWindow()
        #expect(plan.handle(.showRequested) == [.showWindow])
    }

    @Test func showRequestWithoutACallDoesNothing() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        #expect(plan.handle(.showRequested).isEmpty)
    }

    /// ⌥⌘V shows the call while its window is down, and ends it only while it's up.
    @Test func optionCommandVShowsBeforeItEnds() {
        var plan = minimised()
        #expect(!plan.showsCallWindow)
        _ = plan.handle(.showRequested)
        #expect(plan.showsCallWindow)
    }

    // MARK: The Dock

    @Test func miniaturizingMinimisesToTheDock() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        _ = plan.handle(.callChanged(true))
        // No chats window is brought forward: the Dock tile shows the call.
        #expect(plan.handle(.windowMiniaturized) == [.collapse])
        #expect(plan.window == .miniaturized)
        #expect(!plan.showsCallWindow)
        #expect(shows(plan))
    }

    @Test func deminiaturizingFromTheDockExpands() {
        var plan = inWindow()
        _ = plan.handle(.windowMiniaturized)
        #expect(plan.handle(.windowDeminiaturized) == [.expand])
        #expect(plan.showsCallWindow)
    }

    @Test func thePillBringsTheWindowBackFromTheDock() {
        var plan = inWindow()
        _ = plan.handle(.windowMiniaturized)
        #expect(plan.handle(.showRequested) == [.expand, .showWindow])
        // The window coming back is the answer, not a new expand.
        #expect(plan.handle(.windowDeminiaturized).isEmpty)
    }

    @Test func endingWhileInTheDockClosesTheWindow() {
        var plan = inWindow()
        _ = plan.handle(.windowMiniaturized)
        #expect(plan.handle(.callChanged(false)) == [.closeWindow])
    }

    // MARK: Chats windows

    @Test func closingTheLastChatsWindowBringsTheCallBack() {
        var plan = minimised()
        #expect(plan.handle(.pillHostChanged(false)) == [.expand, .showWindow])
        #expect(plan.showsCallWindow)
    }

    @Test func closingAChatsWindowWithTheCallUpChangesNothing() {
        var plan = inWindow()
        #expect(plan.handle(.pillHostChanged(false)).isEmpty)
        #expect(plan.showsCallWindow)
    }

    @Test func aChatsWindowComingBackChangesNothing() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        _ = plan.handle(.callChanged(true))
        #expect(plan.handle(.pillHostChanged(true)).isEmpty)
        #expect(plan.showsCallWindow)
    }

    // MARK: Hidden

    @Test func hidingTheAppOpensNothing() {
        var plan = minimised()
        _ = plan.handle(.appHiddenChanged(true))
        #expect(plan.handle(.pillHostChanged(false)).isEmpty)
        // Back from ⌘H with no chats window up: the call comes back in its window.
        #expect(plan.handle(.appHiddenChanged(false)) == [.expand, .showWindow])
    }

    @Test func aCallEndingWhileHiddenStillClosesTheWindow() {
        var plan = inWindow()
        _ = plan.handle(.appHiddenChanged(true))
        #expect(plan.handle(.callChanged(false)) == [.closeWindow])
    }

    // MARK: Waiting to start, then the call

    @Test func waitingCallOpensTheWindowThenTheCallKeepsIt() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        // A call from outside the app waits for Bot Mode.
        #expect(plan.handle(.callChanged(true)) == [.showWindow])
        _ = plan.handle(.windowOpened)
        // Bot Mode connects: the waiting call becomes the call in the same window.
        #expect(plan.handle(.callChanged(true)).isEmpty)
        #expect(plan.showsCallWindow)
        #expect(plan.handle(.callChanged(false)) == [.closeWindow])
        #expect(!plan.showsCallWindow)
    }

    @Test func waitingCallMinimisedThenStartedComesBack() {
        var plan = CallWindowPlan(pillHostOnScreen: true)
        _ = plan.handle(.callChanged(true))
        _ = plan.handle(.windowClosed(byPerson: true))
        // Starting expands it (`TalkCenter.start`), so the call shows in its window.
        #expect(plan.handle(.expandedChanged(true)) == [.showWindow])
    }

    @Test func endingClosesTheWindowAndForgetsTheWait() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        _ = plan.handle(.callChanged(true))
        _ = plan.handle(.windowClosed(byPerson: true))
        #expect(plan.waitsForMainWindow)
        #expect(plan.handle(.callChanged(false)).isEmpty)
        #expect(!plan.waitsForMainWindow)
        #expect(plan.handle(.mainWindowWaitEnded).isEmpty)
    }

    @Test func endingAMinimisedCallLeavesNothingToClose() {
        var plan = minimised()
        #expect(plan.handle(.callChanged(false)).isEmpty)
        // `TalkCenter.end` expands for the next call: no window opens for nothing.
        #expect(plan.handle(.expandedChanged(true)).isEmpty)
    }

    /// `TalkCenter.end` drops the call and expands for next time in one turn: the window never
    /// comes back for the moment in between.
    @Test func endingAMinimisedCallInOneStepOpensNothing() {
        var plan = minimised()
        #expect(plan.handle(.centerChanged(hasCall: false, isExpanded: true)).isEmpty)
        #expect(plan.window == .closed)
    }

    @Test func endingACallInTheDockInOneStepOnlyClosesTheWindow() {
        var plan = inWindow()
        _ = plan.handle(.windowMiniaturized)
        #expect(plan.handle(.centerChanged(hasCall: false, isExpanded: true)) == [.closeWindow])
        #expect(plan.handle(.windowClosed(byPerson: false)).isEmpty)
    }

    @Test func centerChangeMinimisesLikeTheChevron() {
        var plan = inWindow()
        #expect(plan.handle(.centerChanged(hasCall: true, isExpanded: false)) == [.closeWindow])
        #expect(plan.handle(.centerChanged(hasCall: true, isExpanded: false)).isEmpty)
        #expect(plan.handle(.centerChanged(hasCall: true, isExpanded: true)) == [.showWindow])
    }

    @Test func centerChangeStartsAndMinimisesWithNoChatsWindow() {
        var plan = CallWindowPlan(pillHostOnScreen: false)
        #expect(plan.handle(.centerChanged(hasCall: true, isExpanded: true)) == [.showWindow])
        #expect(plan.handle(.centerChanged(hasCall: true, isExpanded: false)) == [.closeWindow, .showMainWindow])
    }

    // MARK: Switching chats and gateways

    /// The call stays with its chat while the window shows another chat or gateway: the chats
    /// window stays up, so nothing changes.
    @Test func switchingChatOrGatewayKeepsTheCallWhereItIs() {
        var up = inWindow()
        #expect(up.handle(.pillHostChanged(true)).isEmpty)
        #expect(up.showsCallWindow)
        var down = minimised()
        #expect(down.handle(.pillHostChanged(true)).isEmpty)
        #expect(!down.isExpanded)
    }

    /// A new call from another chat replaces the minimised one and shows in the window.
    @Test func callFromAnotherChatShowsInTheWindow() {
        var plan = minimised()
        // `TalkCenter.start` ends the old call and starts the new one in the same turn, then asks
        // for it to show.
        #expect(plan.handle(.expandedChanged(true)) == [.showWindow])
        #expect(plan.handle(.showRequested) == [.showWindow])
    }

    // MARK: Always somewhere

    /// Every event, in any order, leaves a call shown somewhere once the app has done what it
    /// was asked, its windows answering as AppKit does.
    @Test func aCallIsNeverLeftWithNothingShowing() {
        let events: [CallWindowPlan.Event] = [
            .windowClosed(byPerson: true), .windowMiniaturized, .windowDeminiaturized,
            .expandedChanged(false), .expandedChanged(true), .pillHostChanged(false),
            .pillHostChanged(true), .showRequested, .mainWindowWaitEnded, .windowOpened,
            .centerChanged(hasCall: true, isExpanded: false),
            .centerChanged(hasCall: true, isExpanded: true),
        ]
        for first in events {
            for second in events {
                for third in events {
                    var plan = CallWindowPlan(pillHostOnScreen: true)
                    _ = plan.handle(.callChanged(true))
                    for event in [first, second, third] {
                        _ = plan.handle(event)
                        // A chats window asked for that never comes: the wait ends.
                        if plan.waitsForMainWindow, event != .pillHostChanged(true) {
                            _ = plan.handle(.mainWindowWaitEnded)
                        }
                        #expect(shows(plan), "after \(first), \(second), \(third)")
                    }
                }
            }
        }
    }
}
