import Testing
@testable import HermesKit

@Suite("Bot header status")
struct BotHeaderStatusTests {
    private func status(_ line: ActivityLine?, works: Bool = false, active: Bool = false, busy: Bool = false) -> BotHeaderStatus {
        BotHeaderStatus(line: line, chatWorks: works, isActive: active, isBusy: busy)
    }

    @Test func needsYouWinsOverEverything() {
        for need in [ActivityLine.NeedsYou.approval, .question, .key] {
            let expected = BotHeaderStatus.needsYou(need)
            #expect(status(.waiting(need)) == expected)
            #expect(status(.waiting(need), works: true) == expected)
            #expect(status(.waiting(need), active: true) == expected)
            #expect(status(.waiting(need), busy: true) == expected)
            #expect(status(.waiting(need), works: true, active: true, busy: true) == expected)
        }
    }

    @Test func workingKeepsTheHandle() {
        // The chat's live line says what it does; the title never follows the turn's steps or words.
        let live: [ActivityLine?] = [
            nil, .starting, .thinking, .writing("…the newest words"), .helpers(2), .routine("Daily digest"),
            .tool(symbol: "terminal", title: "Running swift test", progress: .init(done: 1, total: 3)),
            .sending(gateway: "Studio"),
        ]
        for line in live {
            #expect(status(line, works: true) == .handle)
            #expect(status(line, works: true, active: true, busy: true) == .handle)
        }
    }

    @Test func activeComesBeforeBusy() {
        #expect(status(nil, active: true) == .activeNow)
        #expect(status(nil, active: true, busy: true) == .activeNow)
        #expect(status(nil, busy: true) == .background)
    }

    @Test func idleShowsTheHandle() {
        #expect(status(nil) == .handle)
    }

    @Test func aStoppedTurnShowsWhatItWouldWithoutIt() {
        // The stop is the chat's to show (its card and the list's line); the title stays as it was.
        let stopped = ActivityLine.failed("The model is unavailable")
        #expect(status(stopped) == .handle)
        #expect(status(stopped, active: true) == .activeNow)
        #expect(status(stopped, busy: true) == .background)
    }

    @Test func tones() {
        #expect(BotHeaderStatus.handle.tone == .quiet)
        #expect(BotHeaderStatus.background.tone == .quiet)
        #expect(BotHeaderStatus.activeNow.tone == .success)
        #expect(BotHeaderStatus.needsYou(.approval).tone == .needsYou)
        #expect(BotHeaderStatus.needsYou(.question).tone == .needsYou)
        #expect(BotHeaderStatus.needsYou(.key).tone == .needsYou)
    }
}
