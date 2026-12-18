#if DEBUG
import HermesKit
import os
import QuartzCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Debug only (`-HERMES_FRAME_LOG YES` or during `ScrollRun`): tracks display-link presentation
/// cadence estimates (wall interval vs preceding tick's expected interval), low-CPU wall hitches,
/// main-thread CPU, anonymous send-latency milestones, and `OSSignposter` intervals. Times count
/// from process start.
@MainActor
final class FrameMonitor: NSObject {
    static let shared = FrameMonitor()

    private static let signposter = OSSignposter(
        subsystem: "co.caffeinatedcode.hermes",
        category: "FramePacing"
    )

    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var lastCPUForMark: Double = 0
    /// Main-thread CPU time (ms) since the last mark: unlike wall time, a busy machine doesn't inflate it.
    private var cpuSinceMark: Double = 0
    private var logsFrames = false
    private var loggedFirstFrame = false
    private var scrollSessionCount = 0
    private var scrollLegMoving = false
    private var isWindowVisible = true
    private var fallbackExpectedInterval: TimeInterval = FramePacingStats.defaultExpectedInterval

    /// Accumulated display-link pacing and anonymous send-latency statistics for the current window.
    private(set) var stats = FramePacingStats()

    private var activeSendSignpostID: OSSignpostID?
    private var activeSendInterval: OSSignpostIntervalState?
    private var activeScrollLegInterval: OSSignpostIntervalState?

    #if os(macOS)
    private weak var pinnedWindow: NSWindow?
    private var attachedScreenID: UInt32?
    private var windowObservers: [any NSObjectProtocol] = []
    #endif

    private var isActiveForPacing: Bool {
        guard isWindowVisible else { return false }
        return scrollSessionCount == 0 || scrollLegMoving
    }

    private static func threadCPU() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
    }

    /// When the process started, on the display link's clock.
    private static func processStart() -> CFTimeInterval {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return CACurrentMediaTime() }
        let started = info.kp_proc.p_starttime
        let wall = Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000
        return CACurrentMediaTime() - (Date.now.timeIntervalSince1970 - wall)
    }

    func startIfRequested() {
        guard UserDefaults.standard.bool(forKey: "HERMES_FRAME_LOG"), !logsFrames else { return }
        logsFrames = true
        if start == 0 { start = Self.processStart() }
        #if os(macOS)
        installWindowObserversIfNeeded()
        syncDisplayLinkToAuthoritativeWindow(reason: nil)
        #else
        ensureDisplayLink()
        #endif
        mark("launch: root view appears")
    }

    #if os(macOS)
    /// Starts display-link pacing measurement for a `ScrollRun` session pinned to `window` without
    /// enabling per-frame `FRAMELOG` lines when `-HERMES_FRAME_LOG YES` is not set.
    func beginScrollSession(window: NSWindow?) {
        scrollSessionCount += 1
        scrollLegMoving = false
        pinnedWindow = window
        if start == 0 { start = Self.processStart() }
        installWindowObserversIfNeeded()
        syncDisplayLinkToAuthoritativeWindow(reason: nil)
    }
    #else
    /// Starts display-link pacing measurement for a `ScrollRun` session without enabling per-frame
    /// `FRAMELOG` lines when `-HERMES_FRAME_LOG YES` is not set.
    func beginScrollSession() {
        scrollSessionCount += 1
        scrollLegMoving = false
        if start == 0 { start = Self.processStart() }
        ensureDisplayLink()
    }
    #endif

    /// Marks whether the active `ScrollRun` leg is currently moving (`true`) or stationary at an
    /// edge / between legs (`false`). Stationary spans are excluded from active leg totals while
    /// continuous `FRAMELOG` diagnostics keep running on a visible window.
    func setScrollLegMoving(_ moving: Bool) {
        scrollLegMoving = moving
    }

    /// Ends a `ScrollRun` measurement session, tearing down the display link when `-HERMES_FRAME_LOG`
    /// is off so idle screens do not keep waking up. Keeps the continuous visible timeline intact
    /// when `-HERMES_FRAME_LOG YES` is active so post-run work (such as `HERMES_SCROLL_THEN_JUMP`)
    /// is never dropped on its first interval.
    func endScrollSession() {
        scrollSessionCount = max(0, scrollSessionCount - 1)
        if scrollSessionCount == 0 {
            scrollLegMoving = false
        }
        endScrollLegSignpost()
        #if os(macOS)
        if scrollSessionCount == 0 {
            pinnedWindow = nil
            if logsFrames {
                syncDisplayLinkToAuthoritativeWindow(reason: nil)
            }
        }
        #endif
        if !logsFrames, scrollSessionCount == 0 {
            tearDownDisplayLink()
        }
    }

    /// Starts an anonymous animation signpost interval for the current `ScrollRun` leg.
    func beginScrollLegSignpost() {
        endScrollLegSignpost()
        activeScrollLegInterval = Self.signposter.beginAnimationInterval("ScrollLeg")
    }

    /// Ends the current `ScrollRun` leg animation signpost interval, if active.
    func endScrollLegSignpost() {
        guard let state = activeScrollLegInterval else { return }
        Self.signposter.endInterval("ScrollLeg", state)
        activeScrollLegInterval = nil
    }

    /// Resets per-leg frame pacing counters. Keeps the continuous display-link timeline alive
    /// when `-HERMES_FRAME_LOG YES` is running on a visible window so diagnostics never drop a
    /// tick across leg boundaries.
    func resetWindowStats() {
        stats.resetFrameWindow(preserveTimeline: logsFrames && isWindowVisible)
        if lastCPUForMark == 0 {
            lastCPUForMark = Self.threadCPU()
        }
    }

    /// Resets both frame pacing counters and accumulated send latency samples.
    func resetAllStats() {
        endSendSignpostInterval()
        activeSendSignpostID = nil
        stats.reset()
        lastCPUForMark = Self.threadCPU()
    }

    /// Concise pacing snapshot for the active frames observed since the last `resetWindowStats()`.
    func legSummary() -> FramePacingStats.LegSummary {
        stats.legSummary
    }

    /// Deterministic p50, p95, and worst-outlier latency summary for one send milestone.
    func latencySummary(for phase: FramePacingStats.SendPhase) -> FramePacingStats.LatencySummary? {
        stats.latencySummary(for: phase)
    }

    /// Marks the start of a user send (`send.input`) with an anonymous signpost interval.
    func beginSendTiming(generation: UInt64? = nil) {
        endSendSignpostInterval()
        activeSendSignpostID = nil
        let now = CACurrentMediaTime()
        if start == 0 { start = Self.processStart() }
        stats.beginSend(at: now, generation: generation)
        let id = Self.signposter.makeSignpostID()
        activeSendSignpostID = id
        activeSendInterval = Self.signposter.beginInterval("SendLifecycle", id: id)
        Self.signposter.emitEvent("send.input", id: id)
        if logsFrames {
            print(String(format: "FRAMELOG %8.1fms send.input", (now - start) * 1000))
        }
    }

    /// Cancels an in-progress send when its generation matches `generation`, closing its
    /// `SendLifecycle` signpost interval without emitting a false milestone or clearing
    /// accumulated frame pacing or latency samples. Stale generations are ignored.
    @discardableResult
    func cancelSend(generation: UInt64) -> Bool {
        guard stats.cancelSend(generation: generation) else { return false }
        endSendSignpostInterval()
        activeSendSignpostID = nil
        return true
    }

    /// Records an anonymous send milestone relative to `beginSendTiming()` and emits a static
    /// signpost event. Never accepts or logs user text, prompts, or chat titles.
    @discardableResult
    func recordSendPhase(_ phase: FramePacingStats.SendPhase, generation: UInt64? = nil) -> TimeInterval? {
        if phase == .input {
            beginSendTiming(generation: generation)
            return 0
        }
        let now = CACurrentMediaTime()
        guard let elapsed = stats.recordSendPhase(phase, at: now, generation: generation) else { return nil }
        let id = activeSendSignpostID ?? .exclusive
        emitSendPhaseSignpost(phase, elapsedMs: elapsed * 1000, id: id)
        if phase == .settled || phase == .userTakeover {
            endSendSignpostInterval()
        }
        if logsFrames {
            print(String(format: "FRAMELOG %8.1fms %@ (+%.1fms)", (now - start) * 1000, phase.rawValue, elapsed * 1000))
        }
        return elapsed
    }

    /// Marks an event in the log (a tap, a chat opening) so long frames can be read against it.
    func mark(_ event: String) {
        guard logsFrames else { return }
        print(String(format: "FRAMELOG %8.1fms %@ (main cpu since last mark %.1fms, in all %.1fms)", (CACurrentMediaTime() - start) * 1000, event, cpuSinceMark, Self.threadCPU()))
        cpuSinceMark = 0
    }

    private func updateWindowVisibility(_ visible: Bool) {
        let wasVisible = isWindowVisible
        isWindowVisible = visible
        if !wasVisible, visible {
            stats.reprimeDisplayLink()
        }
    }

    private func emitSendPhaseSignpost(_ phase: FramePacingStats.SendPhase, elapsedMs: Double, id: OSSignpostID) {
        switch phase {
        case .input:
            Self.signposter.emitEvent("send.input", id: id)
        case .accepted:
            Self.signposter.emitEvent("send.accepted", id: id, "\(elapsedMs, format: .fixed(precision: 1))ms")
        case .layout:
            Self.signposter.emitEvent("send.layout", id: id, "\(elapsedMs, format: .fixed(precision: 1))ms")
        case .firstWork:
            Self.signposter.emitEvent("send.firstWork", id: id, "\(elapsedMs, format: .fixed(precision: 1))ms")
        case .firstProse:
            Self.signposter.emitEvent("send.firstProse", id: id, "\(elapsedMs, format: .fixed(precision: 1))ms")
        case .userTakeover:
            Self.signposter.emitEvent("send.userTakeover", id: id, "\(elapsedMs, format: .fixed(precision: 1))ms")
        case .settled:
            Self.signposter.emitEvent("send.settled", id: id, "\(elapsedMs, format: .fixed(precision: 1))ms")
        }
    }

    private func endSendSignpostInterval() {
        guard let state = activeSendInterval else { return }
        Self.signposter.endInterval("SendLifecycle", state)
        activeSendInterval = nil
    }

    #if os(iOS)
    private func ensureDisplayLink() {
        updateFallbackExpectedInterval()
        isWindowVisible = true
        guard link == nil else { return }
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
        stats.reprimeDisplayLink()
        lastCPUForMark = Self.threadCPU()
    }

    private func updateFallbackExpectedInterval() {
        let maxFPS = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen.maximumFramesPerSecond }
            .first(where: { $0 > 0 })
        fallbackExpectedInterval = maxFPS.map { 1.0 / Double($0) } ?? FramePacingStats.defaultExpectedInterval
    }

    private func tearDownDisplayLink() {
        link?.invalidate()
        link = nil
        stats.reprimeDisplayLink()
    }
    #else
    private static func screenNumber(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func macWindowCandidates() -> (
        lookup: [ObjectIdentifier: NSWindow],
        candidates: [FramePacingStats.WindowCandidate<ObjectIdentifier, UInt32>]
    ) {
        var allWindows = NSApp.windows
        for extra in [pinnedWindow, NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self) {
            if !allWindows.contains(where: { $0 === extra }) {
                allWindows.insert(extra, at: 0)
            }
        }
        var lookup: [ObjectIdentifier: NSWindow] = [:]
        var candidates: [FramePacingStats.WindowCandidate<ObjectIdentifier, UInt32>] = []
        candidates.reserveCapacity(allWindows.count)
        for window in allWindows {
            let id = ObjectIdentifier(window)
            lookup[id] = window
            candidates.append(FramePacingStats.WindowCandidate(
                windowID: id,
                screenID: window.screen.flatMap(Self.screenNumber(of:)),
                isKey: window.isKeyWindow,
                isMain: window.isMainWindow,
                isVisible: window.isVisible
            ))
        }
        return (lookup, candidates)
    }

    private func authoritativeMacWindow() -> NSWindow? {
        let (lookup, candidates) = macWindowCandidates()
        guard let winner = FramePacingStats.authoritativeWindow(
            pinnedWindowID: pinnedWindow.map(ObjectIdentifier.init),
            candidates: candidates
        ) else { return nil }
        return lookup[winner.windowID]
    }

    private func syncDisplayLinkToAuthoritativeWindow(reason: String?) {
        let target = authoritativeMacWindow()
        updateWindowVisibility(target?.occlusionState.contains(.visible) ?? true)
        rebindDisplayLinkIfNeeded(to: target?.screen ?? NSScreen.main, reason: reason)
    }

    private func installWindowObserversIfNeeded() {
        guard windowObservers.isEmpty else { return }
        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.handleWindowScreenChange(window)
            }
        })
        windowObservers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncDisplayLinkToAuthoritativeWindow(reason: "key window display")
            }
        })
        windowObservers.append(center.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncDisplayLinkToAuthoritativeWindow(reason: "key window changed")
            }
        })
        windowObservers.append(center.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncDisplayLinkToAuthoritativeWindow(reason: "main window display")
            }
        })
        windowObservers.append(center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.handleWindowOcclusionChange(window)
            }
        })
        windowObservers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncDisplayLinkToAuthoritativeWindow(reason: "display parameters changed")
            }
        })
    }

    private func handleWindowScreenChange(_ window: NSWindow) {
        let (_, candidates) = macWindowCandidates()
        guard FramePacingStats.shouldApplyWindowEvent(
            for: ObjectIdentifier(window),
            pinnedWindowID: pinnedWindow.map(ObjectIdentifier.init),
            candidates: candidates
        ) else { return }
        updateWindowVisibility(window.occlusionState.contains(.visible))
        rebindDisplayLinkIfNeeded(to: window.screen ?? NSScreen.main, reason: "window changed screen")
    }

    private func handleWindowOcclusionChange(_ window: NSWindow) {
        let (_, candidates) = macWindowCandidates()
        guard FramePacingStats.shouldApplyWindowEvent(
            for: ObjectIdentifier(window),
            pinnedWindowID: pinnedWindow.map(ObjectIdentifier.init),
            candidates: candidates
        ) else { return }
        updateWindowVisibility(window.occlusionState.contains(.visible))
    }

    private func rebindDisplayLinkIfNeeded(to screen: NSScreen?, reason: String?) {
        guard let screen else { return }
        let maxFPS = screen.maximumFramesPerSecond
        fallbackExpectedInterval = maxFPS > 0 ? 1.0 / Double(maxFPS) : FramePacingStats.defaultExpectedInterval
        let screenID = Self.screenNumber(of: screen)
        if link != nil, screenID != nil, screenID == attachedScreenID { return }

        let wasAttached = link != nil
        link?.invalidate()
        let displayLink = screen.displayLink(target: self, selector: #selector(tick(_:)))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
        attachedScreenID = screenID
        stats.reprimeDisplayLink()
        lastCPUForMark = Self.threadCPU()

        if wasAttached, let reason {
            Self.signposter.emitEvent("DisplayRebound", "maxFPS=\(maxFPS)")
            if logsFrames {
                mark("display rebound: \(reason) (\(maxFPS) Hz)")
            }
        }
    }

    private func tearDownDisplayLink() {
        link?.invalidate()
        link = nil
        attachedScreenID = nil
        isWindowVisible = true
        stats.reprimeDisplayLink()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
    }
    #endif

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        // Display cadence uses `link.timestamp` while `CLOCK_THREAD_CPUTIME_ID` is read when
        // `tick(_:)` actually runs; sampling `CACurrentMediaTime()` here lets the Debug log expose
        // callback-arrival delay alongside wall and CPU times (`docs/development.md`).
        let callbackExecutionTime = CACurrentMediaTime()
        let cpuMs = Self.threadCPU()
        if lastCPUForMark > 0 {
            cpuSinceMark += max(0, cpuMs - lastCPUForMark)
        }
        lastCPUForMark = cpuMs

        if logsFrames, !loggedFirstFrame {
            loggedFirstFrame = true
            mark("launch: first frame")
        }

        guard let sample = stats.recordDisplayLinkTick(
            timestamp: now,
            targetTimestamp: link.targetTimestamp,
            threadCPU: cpuMs / 1000,
            callbackExecutionMediaTime: callbackExecutionTime,
            fallbackExpectedInterval: fallbackExpectedInterval,
            active: isActiveForPacing,
            visible: isWindowVisible
        ) else { return }

        if sample.isBlockedMainThreadStall {
            if let arrivalMs = sample.callbackArrivalDelayMs {
                Self.signposter.emitEvent(
                    "BlockedWallHitch",
                    "wall=\(sample.wallMs, format: .fixed(precision: 1))ms exp=\(sample.expectedMs, format: .fixed(precision: 1))ms cpu=\(sample.mainCPUMs, format: .fixed(precision: 1))ms arrival=+\(arrivalMs, format: .fixed(precision: 1))ms"
                )
            } else {
                Self.signposter.emitEvent(
                    "BlockedWallHitch",
                    "wall=\(sample.wallMs, format: .fixed(precision: 1))ms exp=\(sample.expectedMs, format: .fixed(precision: 1))ms cpu=\(sample.mainCPUMs, format: .fixed(precision: 1))ms"
                )
            }
        } else if sample.isWallHitch {
            if let arrivalMs = sample.callbackArrivalDelayMs {
                Self.signposter.emitEvent(
                    "WallHitch",
                    "wall=\(sample.wallMs, format: .fixed(precision: 1))ms exp=\(sample.expectedMs, format: .fixed(precision: 1))ms cpu=\(sample.mainCPUMs, format: .fixed(precision: 1))ms arrival=+\(arrivalMs, format: .fixed(precision: 1))ms"
                )
            } else {
                Self.signposter.emitEvent(
                    "WallHitch",
                    "wall=\(sample.wallMs, format: .fixed(precision: 1))ms exp=\(sample.expectedMs, format: .fixed(precision: 1))ms cpu=\(sample.mainCPUMs, format: .fixed(precision: 1))ms"
                )
            }
        }

        guard logsFrames,
              let line = FramePacingStats.frameLogLine(
                sinceStartMs: (now - start) * 1000,
                classification: sample
              ) else { return }
        print(line)
    }
}
#endif
