import Testing
@testable import HermesKit

@Suite("Saved widget view state read after launch")
struct SavedValuesTests {
    @Test func theSavedCopyFillsInWhenNothingChanged() {
        var views = SavedValues<Int>()
        #expect(views.restore(["a": 1, "b": 2]) == .changed(needsSave: false))
        #expect(views.values == ["a": 1, "b": 2])
    }

    @Test func anEarlyEditWinsAndTheRestStillComesBack() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 10) == true)
        #expect(views.restore(["a": 1, "b": 2]) == .changed(needsSave: true))
        #expect(views.values == ["a": 10, "b": 2])
    }

    @Test func anEarlyEditOfSomethingNeverSavedJoinsTheRest() {
        var views = SavedValues<Int>()
        #expect(views.update("new", to: 3) == true)
        #expect(views.restore(["a": 1]) == .changed(needsSave: true))
        #expect(views.values == ["new": 3, "a": 1])
    }

    @Test func oneForgottenEarlyDoesntComeBack() {
        var views = SavedValues<Int>()
        // Nothing had a value yet, so nothing on screen changes.
        #expect(views.forget(["a"]).isEmpty)
        #expect(views.restore(["a": 1, "b": 2]) == .changed(needsSave: true))
        #expect(views.values == ["b": 2])
    }

    @Test func oneEditedThenForgottenEarlyStaysForgotten() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 10) == true)
        #expect(views.forget(["a"]) == ["a"])
        #expect(views.restore(["a": 1, "b": 2]) == .changed(needsSave: true))
        #expect(views.values == ["b": 2])
    }

    @Test func oneForgottenThenEditedEarlyKeepsTheEdit() {
        var views = SavedValues<Int>()
        #expect(views.forget(["a"]).isEmpty)
        #expect(views.update("a", to: 10) == true)
        #expect(views.restore(["a": 1, "b": 2]) == .changed(needsSave: true))
        #expect(views.values == ["a": 10, "b": 2])
    }

    @Test func everythingForgottenEarlyIsSavedAsForgotten() {
        var views = SavedValues<Int>()
        // Nothing had a value yet, so the forgetting itself saves nothing.
        #expect(views.forget(["a", "b"]).isEmpty)
        #expect(views.restore(["a": 1, "b": 2]) == .needsSave)
        #expect(views.values.isEmpty)
    }

    @Test func everythingSavedForgottenEarlyLeavesAnEditAlone() {
        var views = SavedValues<Int>()
        #expect(views.update("new", to: 3) == true)
        #expect(views.forget(["a"]).isEmpty)
        #expect(views.restore(["a": 1]) == .needsSave)
        #expect(views.values == ["new": 3])
    }

    @Test func anEarlyEditOfTheOnlySavedOneOutdatesTheSavedCopy() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 10) == true)
        #expect(views.restore(["a": 1]) == .needsSave)
        #expect(views.values == ["a": 10])
    }

    @Test func anEarlyEditToWhatWasSavedNeedsNoSave() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 1) == true)
        #expect(views.restore(["a": 1]) == .unchanged)
        #expect(views.values == ["a": 1])
    }

    @Test func anEarlyEditToWhatWasSavedStillSavesTheRest() {
        var views = SavedValues<Int>()
        // The edit's own save may have written "a" alone over the saved copy by now.
        #expect(views.update("a", to: 1) == true)
        #expect(views.restore(["a": 1, "b": 2]) == .changed(needsSave: true))
        #expect(views.values == ["a": 1, "b": 2])
    }

    @Test func forgettingSomethingNeverSavedNeedsNoSave() {
        var views = SavedValues<Int>()
        #expect(views.forget(["missing"]).isEmpty)
        #expect(views.restore(["a": 1]) == .changed(needsSave: false))
        #expect(views.values == ["a": 1])

        var empty = SavedValues<Int>()
        #expect(empty.forget(["missing"]).isEmpty)
        #expect(empty.restore([:]) == .unchanged)
        #expect(empty.values.isEmpty)
    }

    @Test func anEmptySavedCopyLeavesTheEditsAlone() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 10) == true)
        #expect(views.restore([:]) == .unchanged)
        #expect(views.values == ["a": 10])
    }

    @Test func theSavedCopyIsTakenInOnce() {
        var views = SavedValues<Int>()
        #expect(views.restore(["a": 1]) == .changed(needsSave: false))
        #expect(views.update("a", to: 10) == true)
        #expect(views.restore(["a": 1, "b": 2]) == .unchanged)
        #expect(views.values == ["a": 10])
    }

    @Test func aCopyThatLandsAfterTheOwnerLeftIsLeftOut() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 10) == true)
        views.stopAwaitingSaved()
        #expect(views.restore(["a": 1, "b": 2]) == .unchanged)
        #expect(views.values == ["a": 10])
    }

    @Test func anOlderBuildsCopyIsSavedEvenWhenNothingChanged() {
        var views = SavedValues<Int>()
        #expect(views.restore(["a": 1, "b": 2], mustSave: true) == .changed(needsSave: true))
        #expect(views.values == ["a": 1, "b": 2])
    }

    @Test func anEarlyEditJoinsAnOlderBuildsCopy() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 10) == true)
        #expect(views.restore(["a": 1, "b": 2], mustSave: true) == .changed(needsSave: true))
        #expect(views.values == ["a": 10, "b": 2])
    }

    @Test func anEarlyEditToWhatAnOlderBuildKeptIsStillSaved() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 1) == true)
        #expect(views.restore(["a": 1], mustSave: true) == .needsSave)
        #expect(views.values == ["a": 1])
    }

    @Test func oneForgottenEarlyDoesntComeBackFromAnOlderBuildsCopy() {
        var views = SavedValues<Int>()
        #expect(views.forget(["a"]).isEmpty)
        #expect(views.restore(["a": 1, "b": 2], mustSave: true) == .changed(needsSave: true))
        #expect(views.values == ["b": 2])
    }

    @Test func forgettingAllOfAnOlderBuildsCopyIsSaved() {
        var views = SavedValues<Int>()
        #expect(views.forget(["a", "b"]).isEmpty)
        #expect(views.restore(["a": 1, "b": 2], mustSave: true) == .needsSave)
        #expect(views.values.isEmpty)
    }

    @Test func anOlderBuildsCopyThatLandsAfterTheOwnerLeftSavesNothing() {
        var views = SavedValues<Int>()
        views.stopAwaitingSaved()
        // Its file stays, so the next launch takes it in.
        #expect(views.restore(["a": 1], mustSave: true) == .unchanged)
        #expect(views.values.isEmpty)
    }

    @Test func onlyRealChangesAreReported() {
        var views = SavedValues<Int>()
        #expect(views.update("a", to: 1) == true)
        #expect(views.update("a", to: 1) == false)
        #expect(views["a"] == 1)
        #expect(views.forget(["a", "missing", "a"]) == ["a"])
        #expect(views["a"] == nil)
    }
}
