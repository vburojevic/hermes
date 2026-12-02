import Foundation
import Testing
@testable import HermesKit

@Suite("Fold layout")
struct FoldLayoutTests {
    /// The Duo's inner display in book: 951 × 669 pt, the fold down the screen.
    private let book = CGSize(width: 951, height: 669)
    /// The same display in tabletop: 669 × 951 pt, the fold across it.
    private let tabletop = CGSize(width: 669, height: 951)

    private func xs(_ frames: [CGRect]) -> [CGFloat] { frames.map(\.minX) }
    private func widths(_ frames: [CGRect]) -> [CGFloat] { frames.map(\.width) }

    // MARK: No fold

    @Test func withoutAFoldTheBarKeepsTheScreensWidth() {
        let layout = FoldLayout(size: CGSize(width: 402, height: 874), divisions: [])
        #expect(layout.fold == nil)
        #expect(layout.split == .none)
        #expect(layout.barInsets == .zero)
        #expect(layout.barCeiling == nil)
        #expect(layout.regions == [CGRect(x: 0, y: 0, width: 402, height: 874)])
    }

    @Test func aFlatDuosFoldTakesNoRoomAndChangesNothing() {
        // Flat, the division is inactive and has no width; a caller that asks for inactive
        // regions too still gets today's layout.
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 475.5, y: 0, width: 0, height: 669)])
        #expect(layout.fold == nil)
        #expect(layout.split == .none)
        #expect(layout.barInsets == .zero)
    }

    @Test func aRegionOutsideTheScreenIsIgnored() {
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 1200, y: 0, width: 21, height: 669)])
        #expect(layout.fold == nil)
        #expect(layout.barInsets == .zero)
    }

    @Test func withoutAFoldColumnsShareTheWholeWidth() {
        let layout = FoldLayout(size: CGSize(width: 1000, height: 700), divisions: [])
        let columns = layout.columns(count: 3, spacing: 20)
        #expect(widths(columns) == [320, 320, 320])
        #expect(xs(columns) == [0, 340, 680])
        #expect(layout.columns(count: 0, spacing: 20).isEmpty)
    }

    // MARK: A fold down the screen (book)

    @Test func aFoldDownTheScreenPutsTheBarInTheTrailingHalf() {
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 465, y: 0, width: 21, height: 669)])
        #expect(layout.split == .sideBySide)
        #expect(layout.barInsets == FoldLayout.BarInsets(leading: 486, trailing: 0))
        #expect(layout.barCeiling == nil)
        #expect(layout.regions == [
            CGRect(x: 0, y: 0, width: 465, height: 669),
            CGRect(x: 486, y: 0, width: 465, height: 669),
        ])
    }

    @Test func columnsSplitEvenlyEitherSideOfAFoldDownTheScreen() {
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 465, y: 0, width: 21, height: 669)])
        let two = layout.columns(count: 2, spacing: 16)
        #expect(widths(two) == [465, 465])
        #expect(xs(two) == [0, 486])

        let four = layout.columns(count: 4, spacing: 15)
        #expect(widths(four) == [225, 225, 225, 225])
        #expect(xs(four) == [0, 240, 486, 726])
        // The outer margins hold and nothing crosses the fold.
        #expect(four.last?.maxX == 951)
        #expect(four.allSatisfy { $0.maxX <= 465 || $0.minX >= 486 })
    }

    @Test func anOddColumnCountPutsTheExtraColumnInTheTrailingHalf() {
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 465, y: 0, width: 21, height: 669)])
        let three = layout.columns(count: 3, spacing: 15)
        #expect(widths(three) == [225, 225, 225])
        #expect(xs(three) == [0, 486, 726])

        let one = layout.columns(count: 1, spacing: 15)
        #expect(widths(one) == [465])
        #expect(xs(one) == [486])
    }

    // MARK: A fold across the screen (tabletop)

    @Test func aFoldAcrossTheScreenKeepsTheBarBelowIt() {
        let layout = FoldLayout(size: tabletop, divisions: [CGRect(x: 0, y: 465, width: 669, height: 21)])
        #expect(layout.split == .stacked)
        #expect(layout.barInsets == .zero)
        #expect(layout.barCeiling == 486)
        #expect(layout.regions == [
            CGRect(x: 0, y: 0, width: 669, height: 465),
            CGRect(x: 0, y: 486, width: 669, height: 465),
        ])
    }

    @Test func aFoldAcrossTheScreenLeavesColumnsAsTheyAre() {
        let layout = FoldLayout(size: tabletop, divisions: [CGRect(x: 0, y: 465, width: 669, height: 21)])
        let two = layout.columns(count: 2, spacing: 0)
        #expect(widths(two) == [334.5, 334.5])
        #expect(xs(two) == [0, 334.5])
    }

    // MARK: Odd widths

    @Test func oddWidthsSplitWithoutRounding() {
        let flat = FoldLayout(size: book, divisions: [])
        #expect(widths(flat.columns(count: 2, spacing: 0)) == [475.5, 475.5])

        // A 21 pt fold in a 951 pt screen leaves 465 pt either side; a 20 pt one leaves 465.5.
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 465.5, y: 0, width: 20, height: 669)])
        #expect(layout.barInsets.leading == 485.5)
        let two = layout.columns(count: 2, spacing: 0)
        #expect(widths(two) == [465.5, 465.5])
        #expect(xs(two) == [0, 485.5])
    }

    // MARK: A region off the middle

    @Test func aRegionOffTheMiddleIsFollowedNotTheMidpoint() {
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 400, y: 0, width: 20, height: 669)])
        #expect(layout.barInsets == FoldLayout.BarInsets(leading: 420, trailing: 0))

        // Even columns: as wide as the narrower side allows, the extra room at the fold.
        let two = layout.columns(count: 2, spacing: 0)
        #expect(widths(two) == [400, 400])
        #expect(xs(two) == [0, 551])
        let four = layout.columns(count: 4, spacing: 0)
        #expect(widths(four) == [200, 200, 200, 200])
        #expect(xs(four) == [0, 200, 551, 751])
        let spaced = layout.columns(count: 4, spacing: 10)
        #expect(widths(spaced) == [195, 195, 195, 195])
        #expect(xs(spaced) == [0, 205, 551, 756])
    }

    @Test func aTrailingHalfTooNarrowForTheBarSendsItToTheLeadingOne() {
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 800, y: 0, width: 20, height: 669)])
        #expect(layout.barInsets == FoldLayout.BarInsets(leading: 0, trailing: 151))
    }

    @Test func aFoldAcrossOffTheMiddleSetsTheCeilingAtItsLowerEdge() {
        let layout = FoldLayout(size: tabletop, divisions: [CGRect(x: 0, y: 300, width: 669, height: 24)])
        #expect(layout.barCeiling == 324)
        #expect(layout.regions.last == CGRect(x: 0, y: 324, width: 669, height: 627))
    }

    @Test func aRegionReachingPastTheScreenIsClippedToIt() {
        // Regions come back with their margins; the part outside the screen doesn't count.
        let layout = FoldLayout(size: book, divisions: [CGRect(x: 465, y: -40, width: 21, height: 749)])
        #expect(layout.fold == CGRect(x: 465, y: 0, width: 21, height: 669))
        #expect(layout.split == .sideBySide)
    }
}
