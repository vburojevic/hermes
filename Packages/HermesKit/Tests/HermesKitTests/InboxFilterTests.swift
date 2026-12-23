import Foundation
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

@Suite("Inbox filters kept per gateway")
struct InboxFilterPreferencesTests {
    /// Runs a test on defaults of its own and deletes them afterwards.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "InboxFilterPreferencesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func aNewGatewayStartsWithThisAppAndNothingNarrowed() throws {
        try withDefaults { defaults in
            let filters = InboxFilterPreferences.load(gatewayID: UUID(), from: defaults)
            #expect(filters == InboxFilterPreferences(show: .thisApp, filter: .all, botFilter: .all))
        }
    }

    @Test(arguments: InboxShow.allCases)
    func showComesBack(show: InboxShow) throws {
        try withDefaults { defaults in
            let gateway = UUID()
            InboxFilterPreferences.save(show: show, gatewayID: gateway, to: defaults)
            #expect(defaults.string(forKey: "inboxShow.\(gateway.uuidString)") == show.rawValue)
            #expect(InboxFilterPreferences.load(gatewayID: gateway, from: defaults) == InboxFilterPreferences(show: show))
        }
    }

    @Test(arguments: InboxFilter.allCases)
    func chatsAndBotsFiltersComeBackApart(filter: InboxFilter) throws {
        try withDefaults { defaults in
            let chats = UUID(), bots = UUID()
            InboxFilterPreferences.save(filter: filter, gatewayID: chats, to: defaults)
            InboxFilterPreferences.save(botFilter: filter, gatewayID: bots, to: defaults)
            #expect(defaults.string(forKey: "inboxFilter.\(chats.uuidString)") == filter.rawValue)
            #expect(defaults.string(forKey: "botInboxFilter.\(bots.uuidString)") == filter.rawValue)
            #expect(InboxFilterPreferences.load(gatewayID: chats, from: defaults) == InboxFilterPreferences(filter: filter))
            #expect(InboxFilterPreferences.load(gatewayID: bots, from: defaults) == InboxFilterPreferences(botFilter: filter))
        }
    }

    @Test func eachGatewayKeepsItsOwn() throws {
        try withDefaults { defaults in
            let home = UUID(), work = UUID()
            save(InboxFilterPreferences(show: .all, filter: .unread, botFilter: .running), gateway: home, to: defaults)
            save(InboxFilterPreferences(show: .scheduled, filter: .needsYou, botFilter: .unread), gateway: work, to: defaults)
            #expect(InboxFilterPreferences.load(gatewayID: home, from: defaults)
                == InboxFilterPreferences(show: .all, filter: .unread, botFilter: .running))
            #expect(InboxFilterPreferences.load(gatewayID: work, from: defaults)
                == InboxFilterPreferences(show: .scheduled, filter: .needsYou, botFilter: .unread))
        }
    }

    @Test func aValueItCannotReadFallsBackAlone() throws {
        try withDefaults { defaults in
            let gateway = UUID()
            defaults.set("everything", forKey: "inboxShow.\(gateway.uuidString)")
            defaults.set(Data([0xFF]), forKey: "inboxFilter.\(gateway.uuidString)")
            defaults.set("running", forKey: "botInboxFilter.\(gateway.uuidString)")
            #expect(InboxFilterPreferences.load(gatewayID: gateway, from: defaults)
                == InboxFilterPreferences(show: .thisApp, filter: .all, botFilter: .running))
        }
    }

    @Test func aLaunchOverrideWinsAndLeavesTheSavedValue() throws {
        try withDefaults { defaults in
            let gateway = UUID()
            let saved = InboxFilterPreferences(show: .all, filter: .unread, botFilter: .needsYou)
            save(saved, gateway: gateway, to: defaults)
            let overridden = InboxFilterPreferences.load(gatewayID: gateway, from: defaults,
                                                         showOverride: .scheduled, botFilterOverride: .running)
            #expect(overridden == InboxFilterPreferences(show: .scheduled, filter: .unread, botFilter: .running))
            #expect(InboxFilterPreferences.load(gatewayID: gateway, from: defaults) == saved)

            // Changing the filter with no override keeps the others as they were saved.
            InboxFilterPreferences.save(filter: .running, gatewayID: gateway, to: defaults)
            #expect(InboxFilterPreferences.load(gatewayID: gateway, from: defaults)
                == InboxFilterPreferences(show: .all, filter: .running, botFilter: .needsYou))
        }
    }

    @Test func removingAGatewayForgetsOnlyItsFilters() throws {
        try withDefaults { defaults in
            let removed = UUID(), kept = UUID()
            let filters = InboxFilterPreferences(show: .otherPlatforms, filter: .running, botFilter: .unread)
            save(filters, gateway: removed, to: defaults)
            save(filters, gateway: kept, to: defaults)
            InboxFilterPreferences.remove(gatewayID: removed, from: defaults)
            for key in ["inboxShow", "inboxFilter", "botInboxFilter"] {
                #expect(defaults.object(forKey: "\(key).\(removed.uuidString)") == nil)
            }
            #expect(InboxFilterPreferences.load(gatewayID: removed, from: defaults) == InboxFilterPreferences())
            #expect(InboxFilterPreferences.load(gatewayID: kept, from: defaults) == filters)
        }
    }

    private func save(_ filters: InboxFilterPreferences, gateway: UUID, to defaults: UserDefaults) {
        InboxFilterPreferences.save(show: filters.show, gatewayID: gateway, to: defaults)
        InboxFilterPreferences.save(filter: filters.filter, gatewayID: gateway, to: defaults)
        InboxFilterPreferences.save(botFilter: filters.botFilter, gatewayID: gateway, to: defaults)
    }
}
