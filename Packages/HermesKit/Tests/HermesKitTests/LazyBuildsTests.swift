import Testing
@testable import HermesKit

@Suite("Workspaces built when first asked for")
struct LazyBuildsTests {
    @Test func aWaitingOneIsBuiltOnceHoweverOftenItsAskedFor() {
        var builds = LazyBuilds<String, Int>()
        #expect(builds.wait(for: "home") == true)
        #expect(builds.ask(for: "home") == .build)
        builds.store(1, for: "home")
        #expect(builds.ask(for: "home") == .built(1))
        #expect(builds.ask(for: "home") == .built(1))
        #expect(builds.ids == ["home"])
    }

    @Test func askingAgainDuringTheBuildStartsNoOther() {
        // A build can read its own gateway back before it is stored.
        var builds = LazyBuilds<String, Int>()
        builds.wait(for: "home")
        #expect(builds.ask(for: "home") == .build)
        #expect(builds.ask(for: "home") == .none)
        #expect(builds.release().isEmpty)
        builds.store(1, for: "home")
        #expect(builds.ask(for: "home") == .built(1))
    }

    @Test func aBuildThatFailsIsntTriedAgain() {
        var builds = LazyBuilds<String, Int>()
        builds.wait(for: "home")
        #expect(builds.ask(for: "home") == .build)
        #expect(builds.ask(for: "home") == .none)
        #expect(builds.isEmpty)
    }

    @Test func oneRemovedWhileWaitingIsNeverBuilt() {
        var builds = LazyBuilds<String, Int>()
        builds.wait(for: "home")
        builds.wait(for: "work")
        builds.store(nil, for: "home")
        #expect(builds.ask(for: "home") == .none)
        #expect(builds.ids == ["work"])
        #expect(builds.release() == ["work"])
    }

    @Test func oneRemovedAfterTheWaitingOnesWereListedIsntBuiltEither() {
        // Building one can remove another that `release` already named.
        var builds = LazyBuilds<String, Int>()
        builds.wait(for: "home")
        builds.wait(for: "work")
        let waiting = builds.release()
        #expect(waiting == ["home", "work"])
        builds.store(nil, for: "work")
        #expect(builds.ask(for: "work") == .none)
        #expect(builds.ask(for: "home") == .build)
    }

    @Test func oneStoredWhileWaitingIsKeptAndNotBuilt() {
        var builds = LazyBuilds<String, Int>()
        builds.wait(for: "home")
        builds.store(7, for: "home")
        #expect(builds.ask(for: "home") == .built(7))
        #expect(builds.release().isEmpty)
        #expect(builds.ids == ["home"])
    }

    @Test func aBuiltOneNeverWaitsAgain() {
        var builds = LazyBuilds<String, Int>()
        builds.store(1, for: "home")
        #expect(builds.wait(for: "home") == false)
        #expect(builds.release().isEmpty)
        #expect(builds.ask(for: "home") == .built(1))
    }

    @Test func waitingTwiceListsItOnce() {
        var builds = LazyBuilds<String, Int>()
        builds.wait(for: "home")
        builds.wait(for: "home")
        #expect(builds.ids == ["home"])
    }

    @Test func aRemovedOneCanWaitAgain() {
        var builds = LazyBuilds<String, Int>()
        builds.store(1, for: "home")
        builds.store(nil, for: "home")
        #expect(builds.isEmpty)
        #expect(builds.wait(for: "home") == true)
        #expect(builds.ask(for: "home") == .build)
    }

    @Test func waitingOnesCountButArentBuilt() {
        var builds = LazyBuilds<String, Int>()
        #expect(builds.isEmpty)
        builds.store(1, for: "home")
        builds.wait(for: "work")
        #expect(!builds.isEmpty)
        #expect(builds.built == [1])
        #expect(Set(builds.ids) == ["home", "work"])
    }

    @Test func waitingOnesAreHeldUntilReleased() {
        var builds = LazyBuilds<String, Int>()
        #expect(builds.holdsWaiting)
        // Asking for one by id builds it all the same.
        builds.wait(for: "home")
        #expect(builds.ask(for: "home") == .build)
        #expect(builds.holdsWaiting)
        _ = builds.release()
        #expect(!builds.holdsWaiting)
        // Released for good: one added later isn't held back.
        builds.wait(for: "work")
        #expect(!builds.holdsWaiting)
    }
}
