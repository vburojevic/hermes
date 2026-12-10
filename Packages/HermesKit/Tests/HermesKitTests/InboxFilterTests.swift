import Testing
@testable import HermesKit

@Suite("Inbox status filters")
struct InboxFilterTests {
    @Test(arguments: [ActivityLine.starting, .thinking, .writing("A reply"),
                      .tool(symbol: "terminal", title: "Run tests", progress: nil), .helpers(2), .routine("Daily digest")])
    func activeWorkBelongsToRunning(activity: ActivityLine) {
        #expect(InboxFilter.running.matches(unread: false, activity: activity))
        #expect(!InboxFilter.needsYou.matches(unread: false, activity: activity))
    }

    @Test(arguments: [ActivityLine.NeedsYou.approval, .question, .key])
    func waitingIsNotRunning(reason: ActivityLine.NeedsYou) {
        #expect(InboxFilter.needsYou.matches(unread: false, activity: .waiting(reason)))
        #expect(!InboxFilter.running.matches(unread: true, activity: .waiting(reason)))
    }

    @Test func unreadDoesNotDependOnActivity() {
        for activity: ActivityLine? in [nil, .thinking, .waiting(.approval), .failed("Stopped")] {
            #expect(InboxFilter.unread.matches(unread: true, activity: activity))
            #expect(!InboxFilter.unread.matches(unread: false, activity: activity))
            #expect(InboxFilter.all.matches(unread: false, activity: activity))
        }
    }

    @Test func idleAndStoppedWorkIsNotRunning() {
        #expect(!InboxFilter.running.matches(unread: true, activity: nil))
        #expect(!InboxFilter.running.matches(unread: false, activity: .failed("Stopped")))
    }

    @Test func backgroundWorkerIsRunningWithoutChatActivity() {
        #expect(InboxFilter.running.matches(unread: false, activity: nil, runningElsewhere: true))
        #expect(!InboxFilter.needsYou.matches(unread: false, activity: nil, runningElsewhere: true))
    }

    @Test(arguments: [ActivityLine.NeedsYou.approval, .question, .key])
    func waitingWinsOverBackgroundWork(reason: ActivityLine.NeedsYou) {
        #expect(!InboxFilter.running.matches(unread: false, activity: .waiting(reason), runningElsewhere: true))
        #expect(InboxFilter.needsYou.matches(unread: false, activity: .waiting(reason), runningElsewhere: true))
    }

    @Test func groupWaitingWinsOverAWorkingMember() {
        #expect(InboxFilter.needsYou.matches(unread: true, needsYou: true, running: true))
        #expect(!InboxFilter.running.matches(unread: true, needsYou: true, running: true))
        #expect(InboxFilter.running.matches(unread: false, needsYou: false, running: true))
        #expect(!InboxFilter.needsYou.matches(unread: false, needsYou: false, running: true))
    }
}
