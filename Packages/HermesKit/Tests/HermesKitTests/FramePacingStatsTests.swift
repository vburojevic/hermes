#if DEBUG
import Foundation
import Testing
@testable import HermesKit

/// Presentation pacing, hitch accounting, and anonymous send-latency summaries (`FramePacingStats`,
/// `docs/development.md`).
@Suite("Frame pacing stats")
struct FramePacingStatsTests {
    private static let interval60Hz = 1.0 / 60.0
    private static let interval120Hz = 1.0 / 120.0

    @Test func steady60HzHasZeroHitchesAndAccurateHz() {
        var stats = FramePacingStats()
        for index in 0..<60 {
            let jitter = (index % 2 == 0) ? 0.0004 : -0.0004
            let sample = stats.recordFrame(
                wallInterval: Self.interval60Hz + jitter,
                expectedInterval: Self.interval60Hz,
                mainCPU: 0.002
            )
            #expect(sample?.isWallHitch == false)
            #expect(sample?.isTwoIntervalStall == false)
            #expect(sample?.isBusyCPU == false)
            #expect(sample?.isBlockedMainThreadStall == false)
        }

        #expect(stats.frameCount == 60)
        #expect(abs(stats.observedHz - 60.0) < 0.01)
        #expect(abs(stats.expectedHz - 60.0) < 0.01)
        #expect(stats.hitchMsPerSecond == 0)
        #expect(stats.hitchFrameCount == 0)
        #expect(stats.twoIntervalStallCount == 0)
        #expect(stats.busyCPUFrameCount == 0)
        #expect(stats.blockedMainThreadStallCount == 0)
    }

    @Test func steady120HzDistinguishesDroppedFrameFrom60HzCadence() {
        var stats120 = FramePacingStats()
        for _ in 0..<119 {
            let sample = stats120.recordFrame(
                wallInterval: Self.interval120Hz,
                expectedInterval: Self.interval120Hz,
                mainCPU: 0.0015
            )
            #expect(sample?.isWallHitch == false)
        }
        // A 16.67 ms wall gap is on time at 60 Hz, but one dropped frame at 120 Hz.
        let droppedAt120 = stats120.recordFrame(
            wallInterval: Self.interval60Hz,
            expectedInterval: Self.interval120Hz,
            mainCPU: 0.002
        )
        #expect(droppedAt120?.isWallHitch == true)
        #expect(droppedAt120?.isTwoIntervalStall == false)
        #expect(droppedAt120?.isBlockedMainThreadStall == true)
        #expect(abs(stats120.expectedHz - 120.0) < 0.01)
        #expect(stats120.observedHz < 120.0)
        #expect(stats120.hitchFrameCount == 1)
        #expect(stats120.blockedMainThreadStallCount == 1)

        var stats60 = FramePacingStats()
        let onTimeAt60 = stats60.recordFrame(
            wallInterval: Self.interval60Hz,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.002
        )
        #expect(onTimeAt60?.isWallHitch == false)
        #expect(stats60.hitchFrameCount == 0)
    }

    @Test func proMotionVariableIntervalsTrackObservedCadenceWithoutFalseHitches() {
        var stats = FramePacingStats()
        let proMotionIntervals = [
            1.0 / 120.0,
            1.0 / 80.0,
            1.0 / 60.0,
            1.0 / 48.0,
            1.0 / 24.0,
            1.0 / 120.0,
        ]
        for interval in proMotionIntervals {
            let sample = stats.recordFrame(
                wallInterval: interval + 0.0005,
                expectedInterval: interval,
                mainCPU: 0.002
            )
            #expect(sample?.isWallHitch == false)
            #expect(sample?.isTwoIntervalStall == false)
        }

        #expect(stats.frameCount == proMotionIntervals.count)
        #expect(stats.hitchFrameCount == 0)
        #expect(stats.hitchMsPerSecond == 0)
        #expect(abs((stats.minExpectedInterval ?? 0) - (1.0 / 120.0)) < 1e-6)
        #expect(abs((stats.maxExpectedInterval ?? 0) - (1.0 / 24.0)) < 1e-6)
        let totalExpected = proMotionIntervals.reduce(0, +)
        let expectedMeanHz = Double(proMotionIntervals.count) / totalExpected
        #expect(abs(stats.expectedHz - expectedMeanHz) < 0.01)
    }

    @Test func invalidExpectedIntervalsFallBackSafely() {
        #expect(FramePacingStats.sanitizedExpectedInterval(0) == FramePacingStats.defaultExpectedInterval)
        #expect(FramePacingStats.sanitizedExpectedInterval(-0.016) == FramePacingStats.defaultExpectedInterval)
        #expect(FramePacingStats.sanitizedExpectedInterval(.nan) == FramePacingStats.defaultExpectedInterval)
        #expect(FramePacingStats.sanitizedExpectedInterval(.infinity) == FramePacingStats.defaultExpectedInterval)
        #expect(FramePacingStats.sanitizedExpectedInterval(0.0001) == FramePacingStats.defaultExpectedInterval)
        #expect(FramePacingStats.sanitizedExpectedInterval(1.0) == FramePacingStats.defaultExpectedInterval)
        #expect(
            FramePacingStats.sanitizedExpectedInterval(0, fallback: Self.interval120Hz) == Self.interval120Hz
        )
        #expect(
            FramePacingStats.sanitizedExpectedInterval(.nan, fallback: -1) == FramePacingStats.defaultExpectedInterval
        )

        var stats = FramePacingStats()
        let sample = stats.recordFrame(
            wallInterval: 0.025,
            expectedInterval: .nan,
            mainCPU: 0.001,
            fallbackExpectedInterval: Self.interval120Hz
        )
        #expect(sample?.expectedInterval == Self.interval120Hz)
        #expect(sample?.isTwoIntervalStall == true)
    }

    @Test func blockedMainThreadWallStallDetectedWhenCPUIsLow() {
        var stats = FramePacingStats()
        // Main thread blocked on a lock or delayed presentation: 45 ms wall, only 1.2 ms main CPU.
        let sample = stats.recordFrame(
            wallInterval: 0.045,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.0012
        )

        #expect(sample?.isBusyCPU == false)
        #expect(sample?.isWallHitch == true)
        #expect(sample?.isTwoIntervalStall == true)
        #expect(sample?.isBlockedMainThreadStall == true)
        #expect(stats.busyCPUFrameCount == 0)
        #expect(stats.hitchFrameCount == 1)
        #expect(stats.twoIntervalStallCount == 1)
        #expect(stats.blockedMainThreadStallCount == 1)
        #expect(abs(stats.worstWallMs - 45.0) < 0.01)
        #expect(abs(stats.worstMainCPUMs - 1.2) < 0.01)
    }

    @Test func busyCPUAndWallHitchAreClassifiedSeparately() {
        var stats = FramePacingStats()
        // Busy CPU that still meets its 60 Hz frame budget: busy frame, not a wall hitch.
        let busyOnTime = stats.recordFrame(
            wallInterval: Self.interval60Hz,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.010
        )
        #expect(busyOnTime?.isBusyCPU == true)
        #expect(busyOnTime?.isWallHitch == false)
        #expect(busyOnTime?.isBlockedMainThreadStall == false)

        // Busy CPU that overruns into a wall hitch: busy + wall hitch, not blocked-main-thread.
        let busyOverrun = stats.recordFrame(
            wallInterval: 0.040,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.024
        )
        #expect(busyOverrun?.isBusyCPU == true)
        #expect(busyOverrun?.isWallHitch == true)
        #expect(busyOverrun?.isTwoIntervalStall == true)
        #expect(busyOverrun?.isBlockedMainThreadStall == false)

        #expect(stats.busyCPUFrameCount == 2)
        #expect(stats.hitchFrameCount == 1)
        #expect(stats.twoIntervalStallCount == 1)
        #expect(stats.blockedMainThreadStallCount == 0)
    }

    @Test func twoIntervalStallCountingUsesStrictTwoIntervalBoundaryAt60And120Hz() {
        var stats60 = FramePacingStats(hitchTolerance: 0.002)
        // Exact 2-interval equality at 60 Hz (33.33 ms): hitch, NOT strictly >2 intervals.
        let exactTwo60 = stats60.recordFrame(
            wallInterval: Self.interval60Hz * 2,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.002
        )
        #expect(exactTwo60?.isWallHitch == true)
        #expect(exactTwo60?.isTwoIntervalStall == false)
        // Hitch duration still honors the 2 ms tolerance.
        let expectedHitch60 = (Self.interval60Hz * 2) - (Self.interval60Hz + 0.002)
        #expect(abs((exactTwo60?.hitchDuration ?? 0) - expectedHitch60) < 1e-6)

        // Just above 2 intervals at 60 Hz (34 ms, inside the old +tolerance margin): IS a >2-interval stall.
        let justAboveTwo60 = stats60.recordFrame(
            wallInterval: 0.034,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.002
        )
        #expect(justAboveTwo60?.isWallHitch == true)
        #expect(justAboveTwo60?.isTwoIntervalStall == true)
        #expect(stats60.hitchFrameCount == 2)
        #expect(stats60.twoIntervalStallCount == 1)

        var stats120 = FramePacingStats(hitchTolerance: 0.002)
        // Exact 2-interval equality at 120 Hz (16.67 ms): hitch, NOT strictly >2 intervals.
        let exactTwo120 = stats120.recordFrame(
            wallInterval: Self.interval120Hz * 2,
            expectedInterval: Self.interval120Hz,
            mainCPU: 0.002
        )
        #expect(exactTwo120?.isWallHitch == true)
        #expect(exactTwo120?.isTwoIntervalStall == false)
        let expectedHitch120 = (Self.interval120Hz * 2) - (Self.interval120Hz + 0.002)
        #expect(abs((exactTwo120?.hitchDuration ?? 0) - expectedHitch120) < 1e-6)

        // Just above 2 intervals at 120 Hz (18 ms, inside the old +tolerance margin): IS a >2-interval stall.
        let justAboveTwo120 = stats120.recordFrame(
            wallInterval: 0.018,
            expectedInterval: Self.interval120Hz,
            mainCPU: 0.002
        )
        #expect(justAboveTwo120?.isWallHitch == true)
        #expect(justAboveTwo120?.isTwoIntervalStall == true)
        #expect(stats120.hitchFrameCount == 2)
        #expect(stats120.twoIntervalStallCount == 1)
    }

    @Test func displayLinkSequenceMatchesPrecedingBudgetAcross60And120HzTransitions() {
        var stats = FramePacingStats(hitchTolerance: 0.002)
        var t = 10.0
        var cpu = 1.0

        // Tick 0 primes the 60 Hz budget for the gap ending at tick 1.
        let prime = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        )
        #expect(prime == nil)
        #expect(stats.frameCount == 0)

        // Tick 1 arrives cleanly 16.67 ms later, while the display ramps to 120 Hz for the NEXT interval.
        // The completed 16.67 ms gap must be evaluated against tick 0's 16.67 ms budget (0 hitch).
        t += Self.interval60Hz
        cpu += 0.002
        let transitionUp = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval120Hz,
            threadCPU: cpu
        )
        #expect(transitionUp != nil)
        #expect(abs((transitionUp?.expectedInterval ?? 0) - Self.interval60Hz) < 1e-6)
        #expect(transitionUp?.isWallHitch == false)
        #expect(transitionUp?.hitchDuration == 0)

        // Tick 2 arrives cleanly 8.33 ms later at 120 Hz.
        t += Self.interval120Hz
        cpu += 0.0015
        let steady120 = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval120Hz,
            threadCPU: cpu
        )
        #expect(abs((steady120?.expectedInterval ?? 0) - Self.interval120Hz) < 1e-6)
        #expect(steady120?.isWallHitch == false)

        // Tick 3 drops one 120 Hz frame (16.67 ms gap) right as the display drops to 60 Hz for the next frame.
        // The completed gap must still be evaluated against tick 2's 8.33 ms budget, so the drop is NOT hidden.
        t += Self.interval60Hz
        cpu += 0.002
        let dropOnDownshift = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        )
        #expect(abs((dropOnDownshift?.expectedInterval ?? 0) - Self.interval120Hz) < 1e-6)
        #expect(dropOnDownshift?.isWallHitch == true)
        let expectedHitch = Self.interval60Hz - (Self.interval120Hz + 0.002)
        #expect(abs((dropOnDownshift?.hitchDuration ?? 0) - expectedHitch) < 1e-6)

        // Tick 4 arrives cleanly 16.67 ms later against tick 3's 60 Hz budget (0 hitch).
        t += Self.interval60Hz
        cpu += 0.002
        let steady60Again = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        )
        #expect(abs((steady60Again?.expectedInterval ?? 0) - Self.interval60Hz) < 1e-6)
        #expect(steady60Again?.isWallHitch == false)

        // Re-priming (for example on a display rebind) drops the gap across the rebind without losing totals.
        stats.reprimeDisplayLink()
        t += 0.500
        cpu += 0.005
        #expect(stats.recordDisplayLinkTick(timestamp: t, targetTimestamp: t + Self.interval120Hz, threadCPU: cpu) == nil)
        t += Self.interval120Hz
        cpu += 0.001
        let afterRebind = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval120Hz,
            threadCPU: cpu
        )
        #expect(afterRebind?.isWallHitch == false)
        #expect(stats.frameCount == 5)
        #expect(stats.hitchFrameCount == 1)
    }

    @Test func moveWaitResumeExcludesEdgeWaitAndCoveredSpansWithoutLosingLegTotals() {
        var stats = FramePacingStats(hitchTolerance: 0.002)
        var t = 100.0
        var cpu = 2.0

        // Prime + 1 second of active scrolling at 60 Hz (59 clean frames + 1 hitch frame of +10 ms excess).
        stats.recordDisplayLinkTick(timestamp: t, targetTimestamp: t + Self.interval60Hz, threadCPU: cpu, active: true)
        for _ in 0..<59 {
            t += Self.interval60Hz
            cpu += 0.002
            stats.recordDisplayLinkTick(timestamp: t, targetTimestamp: t + Self.interval60Hz, threadCPU: cpu, active: true)
        }
        t += Self.interval60Hz + 0.012 // 10 ms excess hitch beyond 2 ms tolerance
        cpu += 0.002
        stats.recordDisplayLinkTick(timestamp: t, targetTimestamp: t + Self.interval60Hz, threadCPU: cpu, active: true)

        let hitchRateBeforeWait = stats.hitchMsPerSecond
        let framesBeforeWait = stats.frameCount
        #expect(framesBeforeWait == 60)
        #expect(hitchRateBeforeWait > 9.5 && hitchRateBeforeWait < 10.5)

        // 4 seconds of stationary edge wait (240 smooth visible ticks with active: false) must NOT dilute hitch ms/s.
        for _ in 0..<240 {
            t += Self.interval60Hz
            cpu += 0.0005
            let waitTick = stats.recordDisplayLinkTick(
                timestamp: t,
                targetTimestamp: t + Self.interval60Hz,
                threadCPU: cpu,
                active: false,
                visible: true
            )
            #expect(waitTick?.isWallHitch == false)
            #expect(waitTick?.isBusyCPU == false)
        }
        #expect(stats.frameCount == framesBeforeWait)
        #expect(stats.idleFrameCount == 240)
        #expect(abs(stats.hitchMsPerSecond - hitchRateBeforeWait) < 1e-6)

        // Resume after more rows arrive: the boundary tick still classifies for diagnostics without
        // leaking a pre-movement wait gap into the leg totals, and subsequent active frames accumulate.
        t += 0.045
        cpu += 0.001
        let resumeBoundary = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        )
        #expect(resumeBoundary?.isWallHitch == true)
        #expect(stats.frameCount == framesBeforeWait)
        #expect(stats.hitchFrameCount == 1)

        t += Self.interval60Hz
        cpu += 0.002
        let resumedFrame = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        )
        #expect(resumedFrame?.isWallHitch == false)
        #expect(stats.frameCount == framesBeforeWait + 1)
        #expect(stats.hitchFrameCount == 1)

        // Window becomes covered (visible: false) for 300 ms, then uncovers (visible: true):
        // occlusion ticks return nil and uncover re-primes without injecting a false hitch or clearing totals.
        t += Self.interval60Hz
        cpu += 0.0005
        #expect(stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: false
        ) == nil)
        t += 0.300
        cpu += 0.001
        #expect(stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        ) == nil)
        t += Self.interval60Hz
        cpu += 0.002
        let afterUncover = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        )
        #expect(afterUncover?.isWallHitch == false)
        #expect(stats.frameCount == framesBeforeWait + 2)
        #expect(stats.hitchFrameCount == 1)
    }

    @Test func visibleScrollPauseAndJumpFirstIntervalLogDiagnosticsWithoutAlteringLegTotals() {
        var stats = FramePacingStats(hitchTolerance: 0.002)
        var t = 200.0
        var cpu = 3.0

        // Prime and record 3 clean active scroll frames.
        #expect(stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        ) == nil)
        for _ in 0..<3 {
            t += Self.interval60Hz
            cpu += 0.002
            let sample = stats.recordDisplayLinkTick(
                timestamp: t,
                targetTimestamp: t + Self.interval60Hz,
                threadCPU: cpu,
                active: true,
                visible: true
            )
            #expect(sample?.isWallHitch == false)
            #expect(sample?.isBusyCPU == false)
        }
        let summaryBeforePause = stats.legSummary
        #expect(summaryBeforePause.frameCount == 3)
        #expect(summaryBeforePause.busyCPUFrameCount == 0)
        #expect(summaryBeforePause.hitchFrameCount == 0)
        #expect(summaryBeforePause.twoIntervalStallCount == 0)

        // Visible edge wait / between-round pause: a busy tick (12 ms main CPU) still classifies and formats
        // for FRAMELOG while leaving the scroll leg's totals untouched.
        t += Self.interval60Hz
        cpu += 0.012
        let busyWait = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: false,
            visible: true
        )
        #expect(busyWait?.isBusyCPU == true)
        #expect(busyWait?.isWallHitch == false)
        let busyWaitLine = busyWait.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 500.0, classification: $0) }
        #expect(busyWaitLine == "FRAMELOG    500.0ms busy frame: main cpu 12.0ms (wall 16.7ms) [expected 16.7ms]")
        #expect(stats.legSummary == summaryBeforePause)

        // Visible pause low-CPU wall hitch (40 ms gap, 1.5 ms CPU) still logs while leaving leg totals untouched.
        t += 0.040
        cpu += 0.0015
        let lowCPUWaitHitch = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: false,
            visible: true
        )
        #expect(lowCPUWaitHitch?.isBusyCPU == false)
        #expect(lowCPUWaitHitch?.isWallHitch == true)
        #expect(lowCPUWaitHitch?.isTwoIntervalStall == true)
        #expect(lowCPUWaitHitch?.isBlockedMainThreadStall == true)
        let waitHitchLine = lowCPUWaitHitch.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 540.0, classification: $0) }
        #expect(waitHitchLine?.contains("wall hitch: wall 40.0ms") == true)
        #expect(waitHitchLine?.contains("low cpu, >2-int stall") == true)
        #expect(stats.legSummary == summaryBeforePause)

        // HERMES_SCROLL_THEN_JUMP posts jumpToEnd and endScrollSession returns active to true on the still-visible
        // window: the very first interval containing the jump work (38 ms wall, 14 ms CPU) must NOT be dropped.
        t += 0.038
        cpu += 0.014
        let firstJumpInterval = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        )
        #expect(firstJumpInterval?.isBusyCPU == true)
        #expect(firstJumpInterval?.isWallHitch == true)
        #expect(firstJumpInterval?.isTwoIntervalStall == true)
        let jumpLine = firstJumpInterval.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 578.0, classification: $0) }
        #expect(jumpLine?.hasPrefix("FRAMELOG    578.0ms busy frame: main cpu 14.0ms (wall 38.0ms)") == true)
        #expect(jumpLine?.contains(">2-int stall") == true)

        // Preserving timeline across resetFrameWindow keeps continuous diagnostics unbroken at a new leg start.
        stats.resetFrameWindow(preserveTimeline: true)
        #expect(stats.frameCount == 0)
        t += 0.035
        cpu += 0.001
        let legStartBoundary = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        )
        #expect(legStartBoundary?.isWallHitch == true)
        #expect(stats.frameCount == 0)
        t += Self.interval60Hz
        cpu += 0.002
        let firstLegFrame = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            active: true,
            visible: true
        )
        #expect(firstLegFrame?.isWallHitch == false)
        #expect(stats.frameCount == 1)
    }

    @Test func entirelyInactiveLegReportsZeroFramesInactive() {
        var covered = FramePacingStats()
        var t = 50.0
        for _ in 0..<30 {
            t += Self.interval60Hz
            let sample = covered.recordDisplayLinkTick(
                timestamp: t,
                targetTimestamp: t + Self.interval60Hz,
                threadCPU: 0.001,
                active: false,
                visible: false
            )
            #expect(sample == nil)
        }
        #expect(covered.frameCount == 0)
        #expect(covered.idleFrameCount == 29)
        #expect(covered.hitchMsPerSecond == 0)
        #expect(covered.legSummary.formattedLine == "0 frames (inactive)")

        var stationary = FramePacingStats()
        t = 80.0
        for _ in 0..<10 {
            t += Self.interval60Hz
            stationary.recordDisplayLinkTick(
                timestamp: t,
                targetTimestamp: t + Self.interval60Hz,
                threadCPU: 0.001,
                active: false,
                visible: true
            )
        }
        #expect(stationary.frameCount == 0)
        #expect(stationary.idleFrameCount == 9)
        #expect(stationary.hitchMsPerSecond == 0)
        #expect(stationary.legSummary.formattedLine == "0 frames (inactive)")
    }

    @Test func macWindowPriorityKeepsKeyPanelAuthoritativeOverMainWindowScreenChange() {
        typealias Candidate = FramePacingStats.WindowCandidate<String, Int>

        // Main window is on display 1; a distinct panel is key on display 2.
        let initial = [
            Candidate(windowID: "main", screenID: 1, isKey: false, isMain: true, isVisible: true),
            Candidate(windowID: "panel", screenID: 2, isKey: true, isMain: false, isVisible: true),
        ]
        #expect(FramePacingStats.authoritativeWindow(pinnedWindowID: nil, candidates: initial)?.windowID == "panel")
        #expect(FramePacingStats.authoritativeWindow(pinnedWindowID: nil, candidates: initial)?.screenID == 2)

        // Main window moves to display 3 while panel stays key: screen change on main is ignored.
        let mainMoved = [
            Candidate(windowID: "main", screenID: 3, isKey: false, isMain: true, isVisible: true),
            Candidate(windowID: "panel", screenID: 2, isKey: true, isMain: false, isVisible: true),
        ]
        #expect(FramePacingStats.shouldApplyWindowEvent(for: "main", pinnedWindowID: nil, candidates: mainMoved) == false)
        #expect(FramePacingStats.shouldApplyWindowEvent(for: "panel", pinnedWindowID: nil, candidates: mainMoved) == true)
        // Display parameter changes resolve the same authoritative target (still panel on display 2).
        #expect(FramePacingStats.authoritativeWindow(pinnedWindowID: nil, candidates: mainMoved)?.screenID == 2)

        // Once the panel resigns key, main window on display 3 becomes authoritative.
        let panelResigned = [
            Candidate(windowID: "main", screenID: 3, isKey: false, isMain: true, isVisible: true),
            Candidate(windowID: "panel", screenID: 2, isKey: false, isMain: false, isVisible: true),
        ]
        #expect(FramePacingStats.authoritativeWindow(pinnedWindowID: nil, candidates: panelResigned)?.windowID == "main")
        #expect(FramePacingStats.shouldApplyWindowEvent(for: "main", pinnedWindowID: nil, candidates: panelResigned) == true)

        // During a pinned scroll run on main, pinned beats key panel.
        #expect(FramePacingStats.authoritativeWindow(pinnedWindowID: "main", candidates: mainMoved)?.windowID == "main")
        #expect(FramePacingStats.shouldApplyWindowEvent(for: "panel", pinnedWindowID: "main", candidates: mainMoved) == false)
        #expect(FramePacingStats.shouldApplyWindowEvent(for: "main", pinnedWindowID: "main", candidates: mainMoved) == true)
    }

    @Test func frameLogLinePreservesLegacyBusyFramePrefixThroughClosingParenthesis() {
        var stats = FramePacingStats(hitchTolerance: 0.002)

        let clean = stats.recordFrame(wallInterval: Self.interval60Hz, expectedInterval: Self.interval60Hz, mainCPU: 0.002)!
        #expect(FramePacingStats.frameLogLine(sinceStartMs: 100.0, classification: clean) == nil)

        let busyOnTime = stats.recordFrame(wallInterval: Self.interval60Hz, expectedInterval: Self.interval60Hz, mainCPU: 0.0102)!
        let busyOnTimeLine = FramePacingStats.frameLogLine(sinceStartMs: 120.5, classification: busyOnTime)
        #expect(busyOnTimeLine == "FRAMELOG    120.5ms busy frame: main cpu 10.2ms (wall 16.7ms) [expected 16.7ms]")

        let busyHitch = stats.recordFrame(wallInterval: 0.042, expectedInterval: Self.interval60Hz, mainCPU: 0.014)!
        let busyHitchLine = FramePacingStats.frameLogLine(sinceStartMs: 250.0, classification: busyHitch)
        #expect(busyHitchLine?.hasPrefix("FRAMELOG    250.0ms busy frame: main cpu 14.0ms (wall 42.0ms)") == true)
        #expect(busyHitchLine?.contains("[expected 16.7ms, hitch 23.3ms, >2-int stall]") == true)

        let lowCPUHitch = stats.recordFrame(wallInterval: 0.036, expectedInterval: Self.interval60Hz, mainCPU: 0.0012)!
        let lowCPUHitchLine = FramePacingStats.frameLogLine(sinceStartMs: 310.0, classification: lowCPUHitch)
        #expect(lowCPUHitchLine == "FRAMELOG    310.0ms wall hitch: wall 36.0ms (expected 16.7ms, hitch 17.3ms, main cpu 1.2ms, low cpu, >2-int stall)")
    }

    @Test func hitchMsPerSecondMatchesExcessHitchOverActiveWallDuration() {
        var stats = FramePacingStats(hitchTolerance: 0.002)
        // 99 frames at 20 ms expected + 20 ms wall (1.980 s, 0 hitch), plus 1 frame at 32 ms
        // (expected 20 ms + 2 ms tolerance = 22 ms -> 10 ms hitch). Total wall = 2.012 s.
        for _ in 0..<99 {
            stats.recordFrame(wallInterval: 0.020, expectedInterval: 0.020, mainCPU: 0.002)
        }
        let hitch = stats.recordFrame(wallInterval: 0.032, expectedInterval: 0.020, mainCPU: 0.002)
        #expect(abs((hitch?.hitchMs ?? 0) - 10.0) < 1e-6)
        #expect(abs(stats.totalHitchMs - 10.0) < 1e-6)
        let expectedRatio = 10.0 / (99 * 0.020 + 0.032)
        #expect(abs(stats.hitchMsPerSecond - expectedRatio) < 1e-6)
    }

    @Test func idleWindowsAndInvalidWallIntervalsStayClean() {
        var stats = FramePacingStats()
        #expect(stats.frameCount == 0)
        #expect(stats.observedHz == 0)
        #expect(stats.expectedHz == 0)
        #expect(stats.hitchMsPerSecond == 0)
        #expect(stats.worstWallMs == 0)
        #expect(stats.worstMainCPUMs == 0)
        #expect(stats.legSummary.formattedLine == "0 frames (inactive)")

        // Invalid wall intervals are ignored.
        #expect(stats.recordFrame(wallInterval: 0, expectedInterval: Self.interval60Hz, mainCPU: 0) == nil)
        #expect(stats.recordFrame(wallInterval: -0.01, expectedInterval: Self.interval60Hz, mainCPU: 0) == nil)
        #expect(stats.recordFrame(wallInterval: .nan, expectedInterval: Self.interval60Hz, mainCPU: 0) == nil)
        #expect(stats.recordFrame(wallInterval: .infinity, expectedInterval: Self.interval60Hz, mainCPU: 0) == nil)
        #expect(stats.frameCount == 0)

        // Idle frames do not dilute active hitch ratios or divide by zero when no active frames exist.
        stats.recordFrame(wallInterval: 1.0, expectedInterval: Self.interval60Hz, mainCPU: 0, active: false)
        #expect(stats.frameCount == 0)
        #expect(stats.idleFrameCount == 1)
        #expect(stats.idleWallDuration == 1.0)
        #expect(stats.hitchMsPerSecond == 0)
        #expect(stats.observedHz == 0)

        // Adding active frames computes hitch ratio strictly against active wall time.
        stats.recordFrame(wallInterval: 0.032, expectedInterval: 0.020, mainCPU: 0.001, active: true)
        let expectedRatio = 10.0 / 0.032
        #expect(abs(stats.hitchMsPerSecond - expectedRatio) < 1e-6)
    }

    @Test func latencySummaryHandlesEmptySingleAndThirtySampleWindowsDeterministically() {
        var stats = FramePacingStats()
        #expect(stats.latencySummary(for: .accepted) == nil)
        #expect(stats.allLatencySummaries().isEmpty)

        // Single sample: p50 == p95 == worst.
        stats.recordLatency(0.012, for: .accepted)
        let single = stats.latencySummary(for: .accepted)
        #expect(single?.count == 1)
        #expect(single?.p50 == 0.012)
        #expect(single?.p95 == 0.012)
        #expect(single?.worst == 0.012)

        // 30 samples inserted in scrambled order: deterministic nearest-rank p50, p95, and worst.
        stats.resetLatencies()
        let scrambledMs: [Double] = [
            19, 3, 27, 1, 15, 29, 8, 12, 30, 5,
            22, 14, 7, 25, 11, 2, 28, 18, 9, 24,
            6, 20, 16, 4, 26, 13, 21, 10, 17, 23,
        ]
        for ms in scrambledMs {
            stats.recordLatency(ms / 1000.0, for: .layout)
        }
        // Invalid latency values are ignored.
        stats.recordLatency(-0.005, for: .layout)
        stats.recordLatency(.nan, for: .layout)
        stats.recordLatency(0.010, for: .input)

        let summary = stats.latencySummary(for: .layout)
        #expect(summary?.count == 30)
        #expect(abs((summary?.p50Ms ?? 0) - 15.0) < 1e-6)
        #expect(abs((summary?.p95Ms ?? 0) - 29.0) < 1e-6)
        #expect(abs((summary?.worstMs ?? 0) - 30.0) < 1e-6)
        #expect(stats.latencySummary(for: .input) == nil)
    }

    @Test func sendMilestoneLifecycleTracksAllPhasesDeduplicatesAndSurvivesSettled() {
        var stats = FramePacingStats()
        // Recording a phase before a send starts is ignored.
        #expect(stats.recordSendPhase(.accepted, at: 10.0) == nil)

        stats.beginSend(at: 100.0)
        // Timestamp moving backwards is ignored.
        #expect(stats.recordSendPhase(.accepted, at: 99.5) == nil)

        #expect(abs((stats.recordSendPhase(.accepted, at: 100.008) ?? 0) - 0.008) < 1e-6)
        #expect(abs((stats.recordSendPhase(.layout, at: 100.020) ?? 0) - 0.020) < 1e-6)
        #expect(abs((stats.recordSendPhase(.userTakeover, at: 100.150) ?? 0) - 0.150) < 1e-6)
        #expect(abs((stats.recordSendPhase(.settled, at: 100.420) ?? 0) - 0.420) < 1e-6)
        // First work and first prose can arrive after the 0.42 s anchor settles and still measure from input.
        #expect(abs((stats.recordSendPhase(.firstWork, at: 100.600) ?? 0) - 0.600) < 1e-6)
        #expect(abs((stats.recordSendPhase(.firstProse, at: 101.100) ?? 0) - 1.100) < 1e-6)
        // Repeated arrivals of the same phase within one send do not add duplicate samples.
        #expect(stats.recordSendPhase(.firstProse, at: 101.200) == nil)

        // Starting a second send via `.input` allows every phase to record a second sample.
        #expect(stats.recordSendPhase(.input, at: 200.0) == 0)
        #expect(abs((stats.recordSendPhase(.accepted, at: 200.014) ?? 0) - 0.014) < 1e-6)
        #expect(abs((stats.recordSendPhase(.firstProse, at: 200.900) ?? 0) - 0.900) < 1e-6)

        #expect(stats.latencySamples(for: .accepted).count == 2)
        #expect(stats.latencySamples(for: .firstProse).count == 2)
        let summaries = stats.allLatencySummaries()
        #expect(summaries.map(\.phase) == [.accepted, .layout, .firstWork, .firstProse, .userTakeover, .settled])
        #expect(abs((stats.latencySummary(for: .firstProse)?.worstMs ?? 0) - 1100.0) < 1e-6)
    }

    @Test func cancelSendDiscardThenIdleThenSendPreservesSamplesWithoutFalseMilestones() {
        var stats = FramePacingStats()
        // Accumulate frame pacing samples and one completed prior send.
        stats.recordFrame(wallInterval: Self.interval60Hz, expectedInterval: Self.interval60Hz, mainCPU: 0.002)
        stats.recordFrame(wallInterval: 0.045, expectedInterval: Self.interval60Hz, mainCPU: 0.003)
        stats.beginSend(at: 10.0, generation: 1)
        #expect(abs((stats.recordSendPhase(.accepted, at: 10.010, generation: 1) ?? 0) - 0.010) < 1e-6)
        #expect(abs((stats.recordSendPhase(.settled, at: 10.300, generation: 1) ?? 0) - 0.300) < 1e-6)
        let pacingBeforeDiscard = stats.legSummary

        // Aborted send starts (for example, a too-short voice recording before finish() returns nil),
        // then discards cleanly.
        stats.beginSend(at: 50.0, generation: 2)
        #expect(stats.hasActiveSend == true)
        #expect(stats.activeSendGeneration == 2)
        #expect(stats.cancelSend(generation: 2) == true)
        #expect(stats.hasActiveSend == false)
        #expect(stats.activeSendGeneration == nil)

        // Cancelling emits no false milestone and keeps both frame pacing and prior send latencies.
        #expect(stats.legSummary == pacingBeforeDiscard)
        #expect(stats.latencySamples(for: .accepted).count == 1)
        #expect(abs((stats.latencySamples(for: .accepted).first ?? 0) - 0.010) < 1e-6)
        #expect(stats.latencySamples(for: .settled).count == 1)
        #expect(abs((stats.latencySamples(for: .settled).first ?? 0) - 0.300) < 1e-6)
        #expect(stats.latencySamples(for: .layout).isEmpty)
        #expect(stats.latencySamples(for: .userTakeover).isEmpty)
        #expect(stats.latencySamples(for: .firstWork).isEmpty)
        #expect(stats.latencySamples(for: .firstProse).isEmpty)

        // Repeating the cancel or recording phases during the following idle period is ignored.
        #expect(stats.cancelSend(generation: 2) == false)
        #expect(stats.recordSendPhase(.accepted, at: 65.0, generation: 2) == nil)
        #expect(stats.recordSendPhase(.settled, at: 65.0) == nil)
        #expect(stats.recordSendPhase(.userTakeover, at: 65.0) == nil)
        stats.recordFrame(wallInterval: 5.0, expectedInterval: Self.interval60Hz, mainCPU: 0.001, active: false)

        // After idle time, a subsequent successful send measures cleanly from its own input time.
        stats.beginSend(at: 120.0, generation: 3)
        #expect(stats.hasActiveSend == true)
        #expect(stats.activeSendGeneration == 3)
        #expect(abs((stats.recordSendPhase(.accepted, at: 120.012, generation: 3) ?? 0) - 0.012) < 1e-6)
        #expect(abs((stats.recordSendPhase(.layout, at: 120.028, generation: 3) ?? 0) - 0.028) < 1e-6)
        #expect(abs((stats.recordSendPhase(.settled, at: 120.410, generation: 3) ?? 0) - 0.410) < 1e-6)
        #expect(abs((stats.recordSendPhase(.firstWork, at: 120.520, generation: 3) ?? 0) - 0.520) < 1e-6)
        #expect(abs((stats.recordSendPhase(.firstProse, at: 120.900, generation: 3) ?? 0) - 0.900) < 1e-6)

        #expect(stats.latencySamples(for: .accepted).count == 2)
        #expect(stats.latencySamples(for: .settled).count == 2)
        #expect(stats.latencySamples(for: .layout).count == 1)
        #expect(stats.latencySamples(for: .userTakeover).isEmpty)
        #expect(stats.legSummary == pacingBeforeDiscard)
    }

    @Test func staleGenerationCancelNeverClosesNewerActiveSend() {
        var stats = FramePacingStats()
        stats.beginSend(at: 100.0, generation: 10)
        // A newer send supersedes generation 10 before the earlier discard arrives.
        stats.beginSend(at: 101.0, generation: 11)
        #expect(stats.activeSendGeneration == 11)

        // Stale discard and stale milestone for generation 10 are ignored.
        #expect(stats.cancelSend(generation: 10) == false)
        #expect(stats.hasActiveSend == true)
        #expect(stats.activeSendGeneration == 11)
        #expect(stats.recordSendPhase(.accepted, at: 101.005, generation: 10) == nil)

        // Generation 11 continues recording normally against its own start timestamp.
        #expect(abs((stats.recordSendPhase(.accepted, at: 101.015, generation: 11) ?? 0) - 0.015) < 1e-6)
        #expect(abs((stats.recordSendPhase(.settled, at: 101.350, generation: 11) ?? 0) - 0.350) < 1e-6)

        // A send started without a generation is never cancelled by an arbitrary generation token.
        stats.beginSend(at: 200.0)
        #expect(stats.hasActiveSend == true)
        #expect(stats.activeSendGeneration == nil)
        #expect(stats.cancelSend(generation: 11) == false)
        #expect(stats.hasActiveSend == true)
    }

    @Test func resetsClearFrameWindowLatenciesOrAllStateExplicitly() {
        var stats = FramePacingStats()
        stats.recordFrame(wallInterval: 0.050, expectedInterval: Self.interval60Hz, mainCPU: 0.002)
        stats.beginSend(at: 10.0)
        stats.recordSendPhase(.accepted, at: 10.010)

        // Per-leg frame reset preserves accumulated send latencies.
        stats.resetFrameWindow()
        #expect(stats.frameCount == 0)
        #expect(stats.hitchFrameCount == 0)
        #expect(stats.twoIntervalStallCount == 0)
        #expect(stats.blockedMainThreadStallCount == 0)
        #expect(stats.worstWallDuration == 0)
        #expect(stats.minExpectedInterval == nil)
        #expect(stats.maxExpectedInterval == nil)
        #expect(stats.latencySummary(for: .accepted)?.count == 1)

        // Latency reset preserves frame counters.
        stats.recordFrame(wallInterval: 0.020, expectedInterval: Self.interval60Hz, mainCPU: 0.002)
        stats.resetLatencies()
        #expect(stats.frameCount == 1)
        #expect(stats.latencySummary(for: .accepted) == nil)
        #expect(stats.recordSendPhase(.layout, at: 10.050) == nil)

        // Full reset restores initial empty state.
        stats.recordLatency(0.015, for: .settled)
        stats.reset()
        #expect(stats == FramePacingStats())
    }

    @Test func legSummaryFormatsObservedHzHitchRateStallsAndWorstFrame() {
        var stats = FramePacingStats()
        stats.recordFrame(wallInterval: Self.interval60Hz, expectedInterval: Self.interval60Hz, mainCPU: 0.002)
        stats.recordFrame(wallInterval: 0.050, expectedInterval: Self.interval60Hz, mainCPU: 0.003)

        let line = stats.legSummary.formattedLine
        #expect(line.contains("Hz (target 60.0)"))
        #expect(line.contains("hitch "))
        #expect(line.contains("ms/s"))
        #expect(line.contains(">2-int stalls 1 (low-cpu 1)"))
        #expect(line.contains("worst wall 50.0ms / cpu 3.0ms"))
        #expect(line.contains("(2 frames)"))
    }

    @Test func callbackArrivalDelayTracksNormalExecutionWithoutChangingPacingStats() {
        var withArrival = FramePacingStats(hitchTolerance: 0.002)
        var withoutArrival = FramePacingStats(hitchTolerance: 0.002)
        var t = 40.0
        var cpu = 0.5

        // Prime both stats identically.
        #expect(withArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0012
        ) == nil)
        #expect(withoutArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        ) == nil)

        // Clean frame with normal 1.2 ms callback arrival delay: still emits no FRAMELOG line.
        t += Self.interval60Hz
        cpu += 0.002
        let cleanTracked = withArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0012
        )
        let cleanBaseline = withoutArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        )
        #expect(abs((cleanTracked?.callbackArrivalDelay ?? -1) - 0.0012) < 1e-9)
        #expect(abs((cleanTracked?.callbackArrivalDelayMs ?? -1) - 1.2) < 1e-6)
        #expect(cleanBaseline?.callbackArrivalDelay == nil)
        #expect(cleanBaseline?.callbackArrivalDelayMs == nil)
        #expect(cleanTracked.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 100.0, classification: $0) } == nil)

        // Follow with a busy hitch frame and a low-CPU wall hitch frame to verify pacing totals match identically.
        t += 0.042
        cpu += 0.014
        let busyTracked = withArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0034
        )
        let busyBaseline = withoutArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        )
        #expect(abs((busyTracked?.callbackArrivalDelayMs ?? -1) - 3.4) < 1e-6)
        #expect(busyTracked?.wallInterval == busyBaseline?.wallInterval)
        #expect(busyTracked?.expectedInterval == busyBaseline?.expectedInterval)
        #expect(busyTracked?.hitchDuration == busyBaseline?.hitchDuration)
        #expect(busyTracked?.isWallHitch == busyBaseline?.isWallHitch)
        #expect(busyTracked?.isTwoIntervalStall == busyBaseline?.isTwoIntervalStall)
        #expect(busyTracked?.isBusyCPU == busyBaseline?.isBusyCPU)
        #expect(busyTracked?.isBlockedMainThreadStall == busyBaseline?.isBlockedMainThreadStall)

        t += 0.036
        cpu += 0.0012
        let lowCPUTracked = withArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0008
        )
        _ = withoutArrival.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu
        )
        #expect(abs((lowCPUTracked?.callbackArrivalDelayMs ?? -1) - 0.8) < 1e-6)
        #expect(withArrival.legSummary == withoutArrival.legSummary)
        #expect(withArrival.hitchMsPerSecond == withoutArrival.hitchMsPerSecond)
        #expect(withArrival.observedHz == withoutArrival.observedHz)
        #expect(withArrival.expectedHz == withoutArrival.expectedHz)
    }

    @Test func delayedCallbackSplitsHeavyCPUAndWallGapAcrossAdjacentTicks() {
        var stats = FramePacingStats(hitchTolerance: 0.002)
        var t = 10.0
        var cpu = 1.0

        // Tick 0 primes the 60 Hz display-link budget.
        #expect(stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0005
        ) == nil)

        // Tick 1: main-thread jump work delays callback execution by 200.3 ms after link.timestamp.
        // Wall cadence uses link.timestamp (still 16.7 ms), while CPU sampled at execution is 184.5 ms.
        t += Self.interval60Hz
        cpu += 0.1845
        let delayedTick = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.2003
        )
        #expect(delayedTick?.isBusyCPU == true)
        #expect(delayedTick?.isWallHitch == false)
        #expect(delayedTick?.isTwoIntervalStall == false)
        #expect(abs((delayedTick?.wallMs ?? 0) - (Self.interval60Hz * 1000)) < 0.05)
        #expect(abs((delayedTick?.mainCPUMs ?? 0) - 184.5) < 1e-6)
        #expect(abs((delayedTick?.callbackArrivalDelayMs ?? 0) - 200.3) < 1e-6)

        let line1 = delayedTick.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 1200.0, classification: $0) }
        #expect(
            line1 == "FRAMELOG   1200.0ms busy frame: main cpu 184.5ms (wall 16.7ms) [expected 16.7ms, arrival +200.3ms]"
        )

        // Tick 2: next callback runs promptly (+0.4 ms arrival) and carries the 217.9 ms wall cadence gap
        // beside only its own 27.6 ms CPU delta.
        t += 0.2179
        cpu += 0.0276
        let gapTick = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0004
        )
        #expect(gapTick?.isBusyCPU == true)
        #expect(gapTick?.isWallHitch == true)
        #expect(gapTick?.isTwoIntervalStall == true)
        #expect(abs((gapTick?.wallMs ?? 0) - 217.9) < 1e-6)
        #expect(abs((gapTick?.mainCPUMs ?? 0) - 27.6) < 1e-6)
        #expect(abs((gapTick?.callbackArrivalDelayMs ?? 0) - 0.4) < 1e-6)

        let line2 = gapTick.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 1417.9, classification: $0) }
        #expect(
            line2 == "FRAMELOG   1417.9ms busy frame: main cpu 27.6ms (wall 217.9ms) [expected 16.7ms, hitch 199.2ms, >2-int stall, arrival +0.4ms]"
        )

        // Low-CPU follow-up gap also preserves the wall hitch format and appends arrival delay.
        t += 0.050
        cpu += 0.0012
        let lowCPUGapTick = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t + 0.0006
        )
        #expect(lowCPUGapTick?.isBlockedMainThreadStall == true)
        let line3 = lowCPUGapTick.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 1467.9, classification: $0) }
        #expect(
            line3 == "FRAMELOG   1467.9ms wall hitch: wall 50.0ms (expected 16.7ms, hitch 31.3ms, main cpu 1.2ms, low cpu, >2-int stall, arrival +0.6ms)"
        )
    }

    @Test func callbackArrivalDelayGuardsNegativeAndNonFiniteClockSkew() {
        // Pure helper: absent and non-finite inputs yield nil; negative clock skew clamps to +0.0.
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: 10.0, callbackExecutionMediaTime: nil) == nil)
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: .nan, callbackExecutionMediaTime: 10.0) == nil)
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: .infinity, callbackExecutionMediaTime: 10.0) == nil)
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: -.infinity, callbackExecutionMediaTime: 10.0) == nil)
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: 10.0, callbackExecutionMediaTime: .nan) == nil)
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: 10.0, callbackExecutionMediaTime: .infinity) == nil)
        #expect(FramePacingStats.callbackArrivalDelay(linkTimestamp: 10.0, callbackExecutionMediaTime: -.infinity) == nil)
        #expect(
            FramePacingStats.callbackArrivalDelay(
                linkTimestamp: -Double.greatestFiniteMagnitude,
                callbackExecutionMediaTime: Double.greatestFiniteMagnitude
            ) == nil
        )
        #expect(
            FramePacingStats.callbackArrivalDelay(
                linkTimestamp: Double.greatestFiniteMagnitude,
                callbackExecutionMediaTime: -Double.greatestFiniteMagnitude
            ) == nil
        )
        #expect(FramePacingStats.sanitizedCallbackArrivalDelay(Double.greatestFiniteMagnitude) == nil)

        let negativeSkew = FramePacingStats.callbackArrivalDelay(
            linkTimestamp: 10.0,
            callbackExecutionMediaTime: 9.994
        )
        #expect(negativeSkew == 0)
        #expect(negativeSkew?.sign == .plus)

        let exactZero = FramePacingStats.callbackArrivalDelay(
            linkTimestamp: 10.0,
            callbackExecutionMediaTime: 10.0
        )
        #expect(exactZero == 0)
        #expect(exactZero?.sign == .plus)

        // Display-link ticks with negative or non-finite execution media times keep cadence math intact.
        var stats = FramePacingStats(hitchTolerance: 0.002)
        var t = 25.0
        var cpu = 0.2
        stats.recordDisplayLinkTick(timestamp: t, targetTimestamp: t + Self.interval60Hz, threadCPU: cpu)

        t += Self.interval60Hz
        cpu += 0.011
        let skewedSample = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: t - 0.004
        )
        #expect(skewedSample?.callbackArrivalDelay == 0)
        #expect(skewedSample?.callbackArrivalDelayMs == 0)
        #expect(skewedSample?.isBusyCPU == true)
        #expect(skewedSample?.isWallHitch == false)
        let skewedLine = skewedSample.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 250.0, classification: $0) }
        #expect(skewedLine == "FRAMELOG    250.0ms busy frame: main cpu 11.0ms (wall 16.7ms) [expected 16.7ms, arrival +0.0ms]")

        t += 0.040
        cpu += 0.001
        let nonFiniteSample = stats.recordDisplayLinkTick(
            timestamp: t,
            targetTimestamp: t + Self.interval60Hz,
            threadCPU: cpu,
            callbackExecutionMediaTime: .nan
        )
        #expect(nonFiniteSample?.callbackArrivalDelay == nil)
        #expect(nonFiniteSample?.callbackArrivalDelayMs == nil)
        #expect(nonFiniteSample?.isBlockedMainThreadStall == true)
        let nonFiniteLine = nonFiniteSample.flatMap { FramePacingStats.frameLogLine(sinceStartMs: 290.0, classification: $0) }
        #expect(
            nonFiniteLine == "FRAMELOG    290.0ms wall hitch: wall 40.0ms (expected 16.7ms, hitch 21.3ms, main cpu 1.0ms, low cpu, >2-int stall)"
        )

        // Direct recordFrame calls also clamp negative arrival delays and discard non-finite ones.
        let directNegative = stats.recordFrame(
            wallInterval: Self.interval60Hz,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.002,
            callbackArrivalDelay: -0.005
        )
        #expect(directNegative?.callbackArrivalDelay == 0)
        #expect(directNegative?.callbackArrivalDelayMs == 0)

        let directInfinity = stats.recordFrame(
            wallInterval: Self.interval60Hz,
            expectedInterval: Self.interval60Hz,
            mainCPU: 0.002,
            callbackArrivalDelay: .infinity
        )
        #expect(directInfinity?.callbackArrivalDelay == nil)
        #expect(directInfinity?.callbackArrivalDelayMs == nil)
    }
}
#endif
