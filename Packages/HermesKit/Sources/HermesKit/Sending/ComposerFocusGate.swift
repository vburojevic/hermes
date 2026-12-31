import Foundation

/// A composer field's queued focus request (`App/Views/Composer/PillTextView.swift`). The field's
/// focus binding reaches a render one run-loop turn after the field resigns, so a render can
/// still see "focused" while the field has already given focus to another text box; a queued
/// request then takes focus back from it. The gate is told each change and decides whether a
/// render queues a request and whether a queued request may still take focus when it runs.
public struct ComposerFocusGate: Equatable, Sendable {
    /// The field resigned while the binding still wanted focus, and no render has shown the
    /// unfocused binding yet.
    public private(set) var unfocusOnItsWay = false
    /// The field itself asked to resign for an unfocused binding, so the next resign is expected.
    private var resignRequested = false

    public init() {}

    /// The field became first responder.
    public mutating func becameFirstResponder() { unfocusOnItsWay = false }

    /// The field was told to give up focus for an unfocused binding. The resign that follows is
    /// not a move to another text box, even if the binding asks for focus again before it lands.
    public mutating func askedToResign() { resignRequested = true }

    /// The field gave up first responder. `wasFocused` is the binding the field last rendered
    /// with: when it already said unfocused, no unfocus is on its way.
    public mutating func resigned(wasFocused: Bool = true) {
        if resignRequested {
            resignRequested = false
            return
        }
        guard wasFocused else { return }
        unfocusOnItsWay = true
    }

    /// A render with the binding's value. Returns true when the field should queue a request to
    /// take focus: the binding wants focus, the field is not first responder yet, and no change
    /// to unfocused is still on its way.
    public mutating func render(isFocused: Bool, isFirstResponder: Bool) -> Bool {
        guard isFocused else {
            unfocusOnItsWay = false
            return false
        }
        return !isFirstResponder && !unfocusOnItsWay
    }

    /// A queued request runs. `stillWantsFocus` is the binding the field last rendered with;
    /// `focusMoved` says the window's first responder is not the one there when the request was
    /// queued, so the person moved focus in the meantime.
    public func queuedRequestMayTakeFocus(stillWantsFocus: Bool, focusMoved: Bool) -> Bool {
        stillWantsFocus && !unfocusOnItsWay && !focusMoved
    }
}
