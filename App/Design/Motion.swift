import Foundation
import HermesKit
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Low Power Mode (and on macOS, screen lock/sleep), observed, so decorative motion can rest.
@MainActor
@Observable
final class PowerState {
    static let shared = PowerState()

    private(set) var isLowPower = PowerState.currentLowPower()
    #if os(macOS)
    private(set) var isScreenLocked = false
    #if DEBUG
    private var debugScreenLocked: Bool?
    func setDebugScreenLocked(_ locked: Bool?) {
        debugScreenLocked = locked
        isScreenLocked = locked ?? ScreenLock.isLocked
    }
    #endif
    #endif
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private static func currentLowPower() -> Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HERMES_LOW_POWER") { return true }
        #endif
        return ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                PowerState.shared.isLowPower = PowerState.currentLowPower()
            }
        })
        #if os(macOS)
        ScreenLock.start()
        AppPresence.startObserving()
        isScreenLocked = ScreenLock.isLocked
        observers.append(NotificationCenter.default.addObserver(
            forName: ScreenLock.didChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                #if DEBUG
                if let override = PowerState.shared.debugScreenLocked {
                    PowerState.shared.isScreenLocked = override
                    return
                }
                #endif
                PowerState.shared.isScreenLocked = ScreenLock.isLocked
            }
        })
        #endif
    }
}

/// A localized pause gate for decorative motion (such as the send glide in `TranscriptView`) that
/// only views actively running decorative loops subscribe to. Passing this reference once in the
/// environment avoids changing `EnvironmentValues.pausesDecorativeMotion` across every row and
/// past `ReplyNSTextView` in a long chat when the glide starts and ends.
@MainActor
@Observable
final class MotionPauseGate {
    var isPaused = false
}

extension EnvironmentValues {
    /// True while the window isn't in front, is occluded, the screen is locked, or Low Power Mode
    /// is on. Decorative loops (blinks, shimmer, auras, pulsing dots) hold still; Reduce Motion
    /// stops them altogether.
    @Entry var pausesDecorativeMotion = false
    /// An optional local pause gate (e.g. during a send glide) observed only by decorative loops.
    @Entry var motionPauseGate: MotionPauseGate? = nil
    /// True while the view's window or container is hidden, occluded, backgrounded, or behind a
    /// locked screen — independent of Low Power Mode so functional loading indicators (`Spinner`)
    /// remain visible in Low Power Mode while still stopping when offscreen or occluded.
    @Entry var isContentHidden = false
}

/// Sets `pausesDecorativeMotion` and `isContentHidden` for a window: the app in the background,
/// Low Power Mode (decorative motion only), and on the Mac a locked screen, an occluded window, or
/// (when `pausesWhenInactive` is true) a window that isn't the key window (decorative motion only;
/// visible non-key windows keep functional loading indicators visible). Every window's root has it.
struct PausesMotionWhenAway: ViewModifier {
    var pausesWhenInactive = true

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    #if os(macOS)
    @State private var isOccluded = false
    #endif

    func body(content: Content) -> some View {
        let state = visibility
        content
            #if os(macOS)
            .background(WindowOcclusionObserver(isOccluded: $isOccluded))
            #endif
            .environment(\.pausesDecorativeMotion, state.pausesDecorativeMotion)
            .environment(\.isContentHidden, state.isContentHidden)
            #if DEBUG
            .onChange(of: probeState, initial: true) { _, next in
                guard MotionProbe.isOn else { return }
                print("MOTION_PROBE \(next)")
                fflush(stdout)
            }
            #endif
    }

    private var visibility: MotionVisibility {
        #if os(macOS)
        MotionVisibility(
            isMacOS: true,
            isScreenLocked: PowerState.shared.isScreenLocked,
            isOccluded: isOccluded,
            isBackground: scenePhase == .background,
            isInactive: scenePhase == .inactive,
            appearsActive: appearsActive,
            pausesWhenInactive: pausesWhenInactive,
            isLowPower: PowerState.shared.isLowPower
        )
        #else
        MotionVisibility(
            isMacOS: false,
            isBackground: scenePhase == .background,
            isInactive: scenePhase == .inactive,
            appearsActive: appearsActive,
            pausesWhenInactive: pausesWhenInactive,
            isLowPower: PowerState.shared.isLowPower
        )
        #endif
    }

    #if DEBUG
    private var probeState: String {
        let state = visibility
        #if os(macOS)
        return "paused=\(state.pausesDecorativeMotion) hidden=\(state.isContentHidden) occluded=\(isOccluded) locked=\(PowerState.shared.isScreenLocked) lowPower=\(PowerState.shared.isLowPower) active=\(appearsActive)"
        #else
        return "paused=\(state.pausesDecorativeMotion) hidden=\(state.isContentHidden) lowPower=\(PowerState.shared.isLowPower) phase=\(scenePhase)"
        #endif
    }
    #endif
}

#if os(macOS)
/// Tracks whether the enclosing `NSWindow` is occluded (fully covered, minimized, or on another
/// Space) so decorative animations stop while the window isn't visible and resume cleanly on return.
private struct WindowOcclusionObserver: NSViewRepresentable {
    @Binding var isOccluded: Bool

    func makeNSView(context: Context) -> ObserverView {
        ObserverView { occluded in
            if isOccluded != occluded { isOccluded = occluded }
        }
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = { occluded in
            if isOccluded != occluded { isOccluded = occluded }
        }
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) {
        view.stopObserving()
    }

    final class ObserverView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: (any NSObjectProtocol)?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            stopObserving()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            report(window)
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.report(window)
                }
            }
            #if DEBUG
            MacMotionTestDriver.startIfNeeded(for: window)
            #endif
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        private func report(_ window: NSWindow) {
            onChange?(!window.occlusionState.contains(.visible))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}

#if DEBUG
/// Isolated app-local Mac probe (`-HERMES_MAC_MOTION_TEST YES`) that exercises real NSWindow
/// key-window focus changes, occlusion (miniaturize/deminiaturize), and app-local screen lock
/// transitions without disturbing other apps or locking the host desktop.
@MainActor
private enum MacMotionTestDriver {
    private static var started = false

    static func startIfNeeded(for window: NSWindow) {
        guard !started, UserDefaults.standard.bool(forKey: "HERMES_MAC_MOTION_TEST") else { return }
        started = true
        Task { @MainActor [weak window] in
            try? await Task.sleep(for: .seconds(6))
            guard let window else { return }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(2))
            logStep("visible-active", window: window)

            // Open a small non-overlapping key window beside the main window so the main window
            // stays visible (unoccluded) while losing key focus.
            let sideFrame = NSRect(x: window.frame.maxX + 12, y: window.frame.minY, width: 220, height: 140)
            let side = NSWindow(
                contentRect: sideFrame,
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            side.isReleasedWhenClosed = false
            side.title = "Side Window"
            side.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(2))
            logStep("visible-nonkey", window: window)

            side.close()
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1.5))
            logStep("restored-key", window: window)

            // Occlude via real AppKit miniaturize -> didChangeOcclusionStateNotification.
            window.miniaturize(nil)
            try? await Task.sleep(for: .seconds(2))
            logStep("occluded-miniaturized", window: window)

            window.deminiaturize(nil)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(2))
            logStep("resumed-after-occlusion", window: window)

            // App-local screen lock -> unlock probe.
            PowerState.shared.setDebugScreenLocked(true)
            try? await Task.sleep(for: .seconds(2))
            logStep("screen-locked", window: window)

            PowerState.shared.setDebugScreenLocked(false)
            try? await Task.sleep(for: .seconds(2))
            logStep("screen-unlocked", window: window)
            PowerState.shared.setDebugScreenLocked(nil)
        }
    }

    private static func logStep(_ label: String, window: NSWindow) {
        let occluded = !window.occlusionState.contains(.visible)
        let spinners = countProgressIndicators(in: window.contentView)
        print("MAC_MOTION_TEST step=\(label) key=\(window.isKeyWindow) occluded=\(occluded) locked=\(PowerState.shared.isScreenLocked) spinners=\(spinners) sweeps=\(MotionProbe.shared.sweeps)")
        fflush(stdout)
    }

    private static func countProgressIndicators(in view: NSView?) -> Int {
        guard let view else { return 0 }
        let own = view is NSProgressIndicator ? 1 : 0
        return own + view.subviews.reduce(0) { $0 + countProgressIndicators(in: $1) }
    }
}
#endif
#endif

extension View {
    func pausesMotionWhenAway(pausesWhenInactive: Bool = true) -> some View {
        modifier(PausesMotionWhenAway(pausesWhenInactive: pausesWhenInactive))
    }

    /// Applies one per-event curve from the 0C motion contract (`Theme.Motion`, `docs/chat.md` §4a)
    /// for a single local value, respecting Reduce Motion without wrapping whole screens in a spring.
    func motionContract<Value: Equatable>(_ event: MotionEvent, value: Value) -> some View {
        modifier(MotionContractModifier(event: event, value: value))
    }

    /// Immediate (`0 ms`) local press-down feedback and snappy spring release (`0.26 s / 0.90 damping`),
    /// instant under Reduce Motion.
    func pressContractAnimation(isPressed: Bool) -> some View {
        modifier(PressContractModifier(isPressed: isPressed))
    }
}

/// Event kinds in the 0C motion contract (`blocks/polish-continuity.elyx#motionContractCard`).
nonisolated enum MotionEvent: Sendable, Hashable {
    /// Touch-down / press: immediate (`0 ms`), zero bounce.
    case press
    /// Release / cancel: snappy spring (`0.26 s / 0.90 damping`), instant under Reduce Motion.
    case release
    /// Semantic replacement (turn header title, anchor label, headline): `0.24 s` crossfade,
    /// atomic instant swap under Reduce Motion.
    case replace
    /// Card, popover, or approval arrival: card spring (`0.42 s / 0.16 bounce`), atomic fade under Reduce Motion.
    case cardArrival
    /// Neutral refusal appearance: `0.24 s` gentle fade, zero shake, instant under Reduce Motion.
    case refusal

    func animation(reduceMotion: Bool) -> Animation? {
        switch self {
        case .press: Theme.Motion.press
        case .release: Theme.Motion.release(reduceMotion: reduceMotion)
        case .replace: Theme.Motion.replace(reduceMotion: reduceMotion)
        case .cardArrival: Theme.Motion.cardArrival(reduceMotion: reduceMotion)
        case .refusal: Theme.Motion.refusal(reduceMotion: reduceMotion)
        }
    }
}

private struct MotionContractModifier<Value: Equatable>: ViewModifier {
    let event: MotionEvent
    let value: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(event.animation(reduceMotion: reduceMotion), value: value)
    }
}

private struct PressContractModifier: ViewModifier {
    let isPressed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(Theme.Motion.pressInteraction(isPressed: isPressed, reduceMotion: reduceMotion), value: isPressed)
    }
}

extension AnyTransition {
    /// Semantic replacement transition (`0.24 s` gentle crossfade, atomic swap under Reduce Motion).
    static func semanticReplacement(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .identity : .opacity.animation(Theme.gentle)
    }

    /// Card, popover, or approval arrival transition (`0.42 s / 0.16 bounce` with subtle rise,
    /// atomic opacity fade with zero vertical travel under Reduce Motion).
    static func cardArrival(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity.animation(Theme.Motion.reduceMotionCardFade)
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)).animation(Theme.cardMotion),
            removal: .opacity.animation(Theme.snappy)
        )
    }

    /// Neutral refusal transition (`0.24 s` gentle fade, zero shake, atomic under Reduce Motion).
    static func neutralRefusal(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .identity : .opacity.animation(Theme.gentle)
    }
}

/// A decorative loop (a pulsing halo, waving dots, a shimmer) that runs only while it can be seen:
/// shown, on screen, the window in front, no Reduce Motion. `content` gets `true` then, and its
/// moving part must exist only while it does: SwiftUI doesn't end a `repeatForever` animation
/// when its value is set back without one. A live dot in a row the sidebar's list had hidden for
/// reuse pulsed at the display's frame rate until the app quit, window in front or not (a Mac
/// core at 100% for 20 minutes). Taking the view away is what ends its animation. A hidden row
/// gets no `onDisappear`, so the sidebar also starts a new list when it swaps its rows.
struct DecorativeLoop<Content: View>: View {
    @ViewBuilder let content: (_ runs: Bool) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pausesDecorativeMotion) private var motionPaused
    @Environment(\.motionPauseGate) private var motionPauseGate
    @State private var isShown = false
    @State private var isOnScreen = true

    var body: some View {
        let gatePaused = motionPauseGate?.isPaused ?? false
        content(isShown && isOnScreen && !reduceMotion && !motionPaused && !gatePaused)
            .onAppear { isShown = true }
            .onDisappear { isShown = false }
            .onScrollVisibilityChange(threshold: 0.01) { isOnScreen = $0 }
    }
}

#if DEBUG
/// How many shimmers sweep right now, for the UI tests' "one moving thing per place" checks
/// (`docs/chat.md` §4a). `-HERMES_MOTION_PROBE YES` shows it as a near-invisible element,
/// `motionProbe`, whose value is the count.
@MainActor
@Observable
final class MotionProbe {
    static let shared = MotionProbe()

    var sweeps = 0 {
        didSet {
            guard Self.isOn, sweeps != oldValue else { return }
            print("MOTION_PROBE sweeps=\(sweeps)")
        }
    }

    private init() {}

    static let isOn = UserDefaults.standard.bool(forKey: "HERMES_MOTION_PROBE")
}

private struct MotionProbeOverlay: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomLeading) {
            if MotionProbe.isOn {
                Text(verbatim: "\(MotionProbe.shared.sweeps)")
                    .font(.system(size: 2))
                    .opacity(0.05)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("motionProbe")
                    .accessibilityLabel(Text(verbatim: "Motion probe"))
                    .accessibilityValue(Text(verbatim: "\(MotionProbe.shared.sweeps)"))
            }
        }
    }
}

extension View {
    /// `-HERMES_MOTION_PROBE YES`: the shimmer count on screen, for UI tests.
    func motionProbe() -> some View {
        modifier(MotionProbeOverlay())
    }
}
#endif
