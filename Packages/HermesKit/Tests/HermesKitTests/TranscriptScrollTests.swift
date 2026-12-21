import Testing
@testable import HermesKit

/// Reading back through a long chat holds a few rows around the screen (`docs/chat.md` §4).
@Suite("Reading back holds a few rows around the screen")
struct TranscriptScrollTests {
    @Test("Rows below the screen stay until there are more than a few past it")
    func dropBelow() {
        // On screen through row 50: four rows past it stay, and up to three more may wait.
        #expect(TranscriptWindow.lastAfterDropBelow(lastVisible: 50, end: 58) == nil)
        #expect(TranscriptWindow.lastAfterDropBelow(lastVisible: 50, end: 59) == 54)
        #expect(TranscriptWindow.lastAfterDropBelow(lastVisible: 50, end: 80) == 54)
    }

    @Test("Rows above the screen stay until there are more than a few before it")
    func dropAbove() {
        #expect(TranscriptWindow.firstAfterDropAbove(firstVisible: 20, first: 13) == nil)
        #expect(TranscriptWindow.firstAfterDropAbove(firstVisible: 20, first: 12) == 16)
        #expect(TranscriptWindow.firstAfterDropAbove(firstVisible: 20, first: 0) == 16)
    }

    @Test("Dropping never takes a row on screen or the ones kept past it")
    func keepsTheScreen() {
        for visible in 0..<40 {
            for edge in 0..<80 {
                if let last = TranscriptWindow.lastAfterDropBelow(lastVisible: visible, end: edge) {
                    #expect(last == visible + TranscriptWindow.keptBeyond)
                    #expect(last < edge)
                }
                if let first = TranscriptWindow.firstAfterDropAbove(firstVisible: visible, first: edge) {
                    #expect(first == visible - TranscriptWindow.keptBeyond)
                    #expect(first > edge)
                }
            }
        }
    }

    @Test("Back down, a few screens of rows come back, and none past the end")
    func showLater() {
        #expect(TranscriptWindow.lastAfterShowLater(last: 30, count: 100) == 40)
        #expect(TranscriptWindow.lastAfterShowLater(last: 95, count: 100) == 99)
        #expect(TranscriptWindow.lastAfterShowLater(last: 99, count: 100) == nil)
    }

    @Test("Rows coming back above cover a page of reading")
    func bringBack() {
        #expect(TranscriptWindow.bringBackSteps * TranscriptWindow.fillStep >= TranscriptWindow.readingPage)
        #expect((TranscriptWindow.bringBackSteps - 1) * TranscriptWindow.fillStep < TranscriptWindow.readingPage)
    }

    @Test("The earlier page is asked for before the window reaches the oldest held message")
    func fetchesAhead() {
        let ahead = TranscriptWindow.fetchAheadRows
        #expect(TranscriptWindow.fetchesEarlier(first: ahead, hasEarlier: true, isLoading: false))
        #expect(TranscriptWindow.fetchesEarlier(first: 0, hasEarlier: true, isLoading: false))
        #expect(!TranscriptWindow.fetchesEarlier(first: ahead + 1, hasEarlier: true, isLoading: false))
        #expect(!TranscriptWindow.fetchesEarlier(first: 10, hasEarlier: false, isLoading: false))
        #expect(!TranscriptWindow.fetchesEarlier(first: 10, hasEarlier: true, isLoading: true))
    }

    @Test("A drop below never takes a row that starts on screen")
    func dropsOnlyBelow() {
        #expect(TranscriptWindow.dropsOnlyBelow(firstGoingTop: 1200, screenBottom: 1000))
        #expect(TranscriptWindow.dropsOnlyBelow(firstGoingTop: 1000, screenBottom: 1000))
        // Counted from rows a page had pushed far above the view.
        #expect(!TranscriptWindow.dropsOnlyBelow(firstGoingTop: 2322, screenBottom: 11514))
    }

    @Test("Send glide timing curve matches (0.32, 0, 0.12, 1) endpoints and monotonicity")
    func sendGlideTimingCurve() {
        #expect(SendGlideMath.timingCurve(-0.2) == 0)
        #expect(SendGlideMath.timingCurve(0) == 0)
        #expect(SendGlideMath.timingCurve(1) == 1)
        #expect(SendGlideMath.timingCurve(1.4) == 1)

        var previous = 0.0
        for step in 1...100 {
            let x = Double(step) / 100.0
            let y = SendGlideMath.timingCurve(x)
            #expect(y >= previous)
            #expect(y <= 1.0)
            previous = y
        }
        // Fast-out, slow-in ease: well past linear by mid-glide.
        let mid = SendGlideMath.timingCurve(0.5)
        #expect(mid > 0.75 && mid < 0.90)
    }

    @Test("Send glide target offset subtracts top inset and clamps to scroll bounds")
    func sendGlideTargetOffset() {
        // Real landing example: anchorTop 4406 - landingGap 14 = 4392, topInset 52 -> 4340.
        let normal = SendGlideMath.targetContentOffset(
            targetTop: 4392, topInset: 52, bottomInset: 101, contentHeight: 5051, clipHeight: 800
        )
        #expect(normal == 4340)

        // Past the bottom of content: clamps to contentHeight - clipHeight + bottomInset.
        let clampedBottom = SendGlideMath.targetContentOffset(
            targetTop: 9000, topInset: 52, bottomInset: 101, contentHeight: 5051, clipHeight: 800
        )
        #expect(clampedBottom == 4352)

        // Above the top of content: clamps to -topInset.
        let clampedTop = SendGlideMath.targetContentOffset(
            targetTop: -20, topInset: 52, bottomInset: 101, contentHeight: 5051, clipHeight: 800
        )
        #expect(clampedTop == -52)

        // Content shorter than clip view: stays at -topInset.
        let shortContent = SendGlideMath.targetContentOffset(
            targetTop: 100, topInset: 52, bottomInset: 101, contentHeight: 300, clipHeight: 800
        )
        #expect(shortContent == -52)
    }

    @Test("Send glide clip origin converts content offset for flipped and non-flipped views")
    func sendGlideClipOrigin() {
        #expect(SendGlideMath.clipOriginY(contentOffset: 4340, contentHeight: 5051, clipHeight: 800, isFlipped: true) == 4340)
        #expect(SendGlideMath.clipOriginY(contentOffset: 4340, contentHeight: 5051, clipHeight: 800, isFlipped: false) == -89)
    }
}
