import Testing
@testable import HermesKit

@Suite("Composer field's queued focus request")
struct ComposerFocusGateTests {
    @Test func aStaleRenderAfterResignDoesNotQueueAndItsRequestRefusesToRun() {
        var gate = ComposerFocusGate()
        // The field was focused, then gave focus to the thread's box.
        gate.resigned()
        // A render still carrying the old focused binding must not take focus back.
        #expect(gate.render(isFocused: true, isFirstResponder: false) == false)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: false) == false)
    }

    @Test func theUnfocusedRenderClearsTheWaitAndTheNextRequestWorks() {
        var gate = ComposerFocusGate()
        gate.resigned()
        #expect(gate.render(isFocused: false, isFirstResponder: false) == false)
        #expect(gate.unfocusOnItsWay == false)
        // Opening a chat, Reply, Follow up: the binding asks for focus.
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: false))
    }

    @Test func programmaticFocusStillTakesFocusFromAnotherTextBox() {
        var gate = ComposerFocusGate()
        // Reply pressed while the thread's field holds focus: the main field never resigned.
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
        // The thread's field is still first responder when the request runs.
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: false))
    }

    @Test func aRequestRefusesWhenFocusMovedAfterItWasQueued() {
        var gate = ComposerFocusGate()
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: true) == false)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: false, focusMoved: false) == false)
    }

    @Test func programmaticUnfocusThenResignThenFocusIsAllowed() {
        var gate = ComposerFocusGate()
        // Field focused, then the binding asks to unfocus (Edit done, chat switched) and the
        // field is told to resign; the resign arrives after the unfocused render.
        #expect(gate.render(isFocused: true, isFirstResponder: true) == false)
        #expect(gate.render(isFocused: false, isFirstResponder: true) == false)
        gate.askedToResign()
        gate.resigned()
        #expect(gate.unfocusOnItsWay == false)
        // Reply, edit, Follow up: the binding asks for focus.
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: false))
    }

    @Test func aResignWithAnUnfocusedBindingLeavesNoUnfocusOnItsWay() {
        var gate = ComposerFocusGate()
        // On the Mac the binding already says unfocused when the field resigns.
        gate.resigned(wasFocused: false)
        #expect(gate.unfocusOnItsWay == false)
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: false))
    }

    @Test func aCoalescedUnfocusAndFocusDoesNotLeaveTheGateStuck() {
        var gate = ComposerFocusGate()
        #expect(gate.render(isFocused: true, isFirstResponder: true) == false)
        // The binding goes false and true again before any render shows false.
        #expect(gate.render(isFocused: false, isFirstResponder: true) == false)
        gate.askedToResign()
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
        // The queued resign lands after the focus render.
        gate.resigned(wasFocused: true)
        #expect(gate.unfocusOnItsWay == false)
        #expect(gate.queuedRequestMayTakeFocus(stillWantsFocus: true, focusMoved: false))
        #expect(gate.render(isFocused: true, isFirstResponder: false) == true)
    }

    @Test func becomingFirstResponderClearsAPendingUnfocus() {
        var gate = ComposerFocusGate()
        gate.resigned()
        #expect(gate.unfocusOnItsWay)
        gate.becameFirstResponder()
        #expect(gate.unfocusOnItsWay == false)
        #expect(gate.render(isFocused: true, isFirstResponder: true) == false)
    }
}
