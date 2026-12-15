import Foundation
import Testing
@testable import HermesKit

/// A Mac window holding many opened chats (`docs/chat.md` §3c): it lets go of the least recently
/// opened ones past its capacity, never one that's open, pinned or busy; widths read through
/// breakpoints change only when they cross one; a reply's text lays out again once its width
/// settles; and streamed words redraw a frame later.
@Suite("Conversation cache eviction")
struct ConversationCacheEvictionTests {
    @Test func touchingMovesAKeyToTheRecentEnd() {
        #expect(ConversationCacheEviction.touching("b", in: ["a", "b", "c"]) == ["a", "c", "b"])
        #expect(ConversationCacheEviction.touching("d", in: ["a", "b"]) == ["a", "b", "d"])
        #expect(ConversationCacheEviction.touching("a", in: []) == ["a"])
        #expect(ConversationCacheEviction.touching("c", in: ["a", "b", "c"]) == ["a", "b", "c"])
    }

    @Test func nothingGoesAtOrUnderCapacity() {
        let order = (0..<12).map { "c\($0)" }
        #expect(ConversationCacheEviction.victims(order: order, capacity: 12, pinned: [], canEvict: { _ in true }).isEmpty)
        #expect(ConversationCacheEviction.victims(order: [], capacity: 12, pinned: [], canEvict: { _ in true }).isEmpty)
    }

    @Test func theOldestGoFirstDownToCapacity() {
        let order = (0..<15).map { "c\($0)" }
        let victims = ConversationCacheEviction.victims(order: order, capacity: 12, pinned: [], canEvict: { _ in true })
        #expect(victims == ["c0", "c1", "c2"])
    }

    @Test func pinnedChatsStayAndTheNextOldestGoInstead() {
        let order = ["open", "c1", "last", "c3", "c4"]
        let victims = ConversationCacheEviction.victims(order: order, capacity: 3, pinned: ["open", "last"], canEvict: { _ in true })
        #expect(victims == ["c1", "c3"])
    }

    @Test func busyChatsStay() {
        // A chat with a running turn, a queued follow-up or an unsent draft says it can't go.
        let busy: Set = ["running", "draft"]
        let order = ["running", "draft", "idle1", "idle2", "new"]
        let victims = ConversationCacheEviction.victims(order: order, capacity: 3, pinned: ["new"], canEvict: { !busy.contains($0) })
        #expect(victims == ["idle1", "idle2"])
    }

    @Test func aChatInATalkCallStaysWhileTheCallRuns() {
        // The oldest chat is the one a Talk call speaks in, from another place: it stays while the
        // call runs and goes like any other once the call ends.
        let order = ["call", "idle1", "idle2", "new"]
        var talking: String? = "call"
        let during = ConversationCacheEviction.victims(order: order, capacity: 2, pinned: ["new"], canEvict: { $0 != talking })
        #expect(during == ["idle1", "idle2"])
        talking = nil
        let after = ConversationCacheEviction.victims(order: order, capacity: 2, pinned: ["new"], canEvict: { $0 != talking })
        #expect(after == ["call", "idle1"])
    }

    @Test func tooManyKeptMeansFewerGo() {
        let order = ["a", "b", "c", "d"]
        let victims = ConversationCacheEviction.victims(order: order, capacity: 1, pinned: ["a", "d"], canEvict: { $0 != "b" })
        #expect(victims == ["c"])
        #expect(ConversationCacheEviction.victims(order: order, capacity: 0, pinned: Set(order), canEvict: { _ in true }).isEmpty)
    }

    @Test func aNegativeCapacityKeepsOnlyWhatCantGo() {
        let victims = ConversationCacheEviction.victims(order: ["a", "b"], capacity: -3, pinned: ["b"], canEvict: { _ in true })
        #expect(victims == ["a"])
    }

    @Test func breakpointsPickTheLargestReached() {
        let marks: [CGFloat] = [824, 948]
        #expect(LayoutBucket.breakpoint(0, among: marks) == 0)
        #expect(LayoutBucket.breakpoint(823.9, among: marks) == 0)
        #expect(LayoutBucket.breakpoint(824, among: marks) == 824)
        #expect(LayoutBucket.breakpoint(947, among: marks) == 824)
        #expect(LayoutBucket.breakpoint(948, among: marks) == 948)
        #expect(LayoutBucket.breakpoint(2400, among: [948, 824]) == 948)
        #expect(LayoutBucket.breakpoint(500, among: []) == 0)
    }

    @Test func roundingSnapsToSteps() {
        #expect(LayoutBucket.rounded(1013, step: 32) == 1024)
        #expect(LayoutBucket.rounded(1007, step: 32) == 992)
        #expect(LayoutBucket.rounded(600, step: 48) == 624)
        #expect(LayoutBucket.rounded(100.4, step: 1) == 100)
        #expect(LayoutBucket.rounded(37.5, step: 0) == 37.5)
        #expect(LayoutBucket.rounded(.infinity, step: 32) == .infinity)
    }

    @Test func aWidthMovesInStepsButNeverMissesAMark() {
        #expect(!LayoutBucket.moves(1000, to: 1000, step: 16))
        #expect(!LayoutBucket.moves(1000, to: 1015.5, step: 16))
        #expect(LayoutBucket.moves(1000, to: 1016, step: 16))
        #expect(LayoutBucket.moves(1000, to: 984, step: 16))
        // The first reading and a width that goes away always count.
        #expect(LayoutBucket.moves(0, to: 3, step: 16))
        #expect(LayoutBucket.moves(3, to: 0, step: 16))
        // One point across the sidebar's cutoff, either way, is taken at once.
        #expect(LayoutBucket.moves(699, to: 700, step: 16, marks: [700]))
        #expect(LayoutBucket.moves(700, to: 699.5, step: 16, marks: [700]))
        #expect(!LayoutBucket.moves(700, to: 710, step: 16, marks: [700]))
        #expect(!LayoutBucket.moves(690, to: 699, step: 16, marks: [700, 824]))
    }

    @Test func aSizeMovesWhenItTurns() {
        let landscape = CGSize(width: 1000, height: 995)
        #expect(!LayoutBucket.moves(landscape, to: CGSize(width: 1001, height: 999), step: 16))
        #expect(LayoutBucket.moves(landscape, to: CGSize(width: 1001, height: 1001), step: 16))
        #expect(LayoutBucket.moves(landscape, to: CGSize(width: 1000, height: 1011), step: 16))
        // Turned against the window's width, not the view's own.
        let chat = CGSize(width: 700, height: 900)
        #expect(!LayoutBucket.moves(chat, to: CGSize(width: 700, height: 905), step: 16, comparedWidth: 910))
        #expect(LayoutBucket.moves(chat, to: CGSize(width: 700, height: 911), step: 16, comparedWidth: 910))
        #expect(LayoutBucket.moves(chat, to: CGSize(width: 701, height: 900), step: 16, widthMarks: [701]))
    }

    @Test func aReplyLaysOutAtOnceTheFirstTimeAndAfterAPause() {
        #expect(ReplyRelayout.decide(laidOut: nil, width: 600, inLiveResize: true, sinceLayout: 0) == .now)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 620, inLiveResize: false, sinceLayout: 1) == .now)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 620, inLiveResize: true, sinceLayout: ReplyRelayout.interval) == .now)
    }

    @Test func aMovingWidthLaysOutAtMostEveryInterval() {
        #expect(ReplyRelayout.decide(laidOut: 600, width: 612, inLiveResize: false, sinceLayout: 0.016) == .settleLater)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 620, inLiveResize: true, sinceLayout: 0.05) == .settleLater)
        // A live resize waits even for a large change; anywhere else a jump lays out at once.
        #expect(ReplyRelayout.decide(laidOut: 600, width: 900, inLiveResize: true, sinceLayout: 0) == .settleLater)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 900, inLiveResize: false, sinceLayout: 0.01) == .now)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 440, inLiveResize: false, sinceLayout: 0.01) == .now)
    }

    @Test func aTinyChangeKeepsTheLayout() {
        #expect(ReplyRelayout.decide(laidOut: 600, width: 600.2, inLiveResize: false, sinceLayout: 1) == .keep)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 600, inLiveResize: true, sinceLayout: 0) == .keep)
    }

    @Test func aZeroWidthLaysOutAtOnce() {
        #expect(ReplyRelayout.decide(laidOut: 600, width: 0, inLiveResize: true, sinceLayout: 0) == .now)
    }

    @Test func streamedWordsRedrawLaterOnlyWhileWriting() {
        var live = LiveTurn(id: "t", sessionID: "s")
        #expect(live.redrawsLater(for: .textDelta("Hi")))
        #expect(!live.redrawsLater(for: .toolStarted(id: "c1", name: "terminal", preview: nil, at: nil)))
        #expect(!live.redrawsLater(for: .finalText("Hi")))
        #expect(!live.redrawsLater(for: .settled))
        live.apply(SequencedTurnEvent(seq: 1, event: .approvalRequested(Self.approval)))
        #expect(live.turn.state == .waitingForApproval)
        #expect(!live.redrawsLater(for: .textDelta("more")))
        #expect(!live.redrawsLater(for: .reasoning("more", replacing: false)))
    }

    @Test func aDeltaThatChangesMoreThanTheTextRedrawsAtOnce() {
        var live = LiveTurn(id: "t", sessionID: "s")
        // The first reasoning starts a step; the rest only grow it.
        #expect(!live.redrawsLater(for: .reasoning("hm", replacing: false)))
        live.apply(SequencedTurnEvent(seq: 1, event: .reasoning("hm", replacing: false)))
        #expect(live.redrawsLater(for: .reasoning(" more", replacing: false)))
        #expect(!live.redrawsLater(for: .reasoning("", replacing: false)))
        // Words clear a status line, so the first after one redraws at once.
        live.apply(SequencedTurnEvent(seq: 2, event: .status("Searching")))
        #expect(!live.redrawsLater(for: .textDelta("Hi")))
        live.apply(SequencedTurnEvent(seq: 3, event: .textDelta("Hi")))
        #expect(live.status == nil)
        #expect(live.redrawsLater(for: .textDelta(" there")))
        live.apply(SequencedTurnEvent(seq: 4, event: .compacting(true)))
        #expect(!live.redrawsLater(for: .textDelta(" again")))
    }

    static let approval = ApprovalRequest(requestID: "r1", command: "rm -rf build", description: "Recursive delete", choices: [.once, .deny])
}
