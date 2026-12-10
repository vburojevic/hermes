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

    @Test func onlyABookFoldSendsSheetsToTheTrailingHalf() {
        let bookFold = FoldLayout(size: book, divisions: [CGRect(x: 465, y: 0, width: 21, height: 669)])
        #expect(bookFold.sheetPlacement == .trailing)
        // Flat, closed (the outer display) and tabletop leave the sheet where the system puts it.
        #expect(FoldLayout(size: book, divisions: [CGRect(x: 475.5, y: 0, width: 0, height: 669)]).sheetPlacement == .automatic)
        #expect(FoldLayout(size: CGSize(width: 402, height: 874), divisions: []).sheetPlacement == .automatic)
        #expect(FoldLayout(size: tabletop, divisions: [CGRect(x: 0, y: 465, width: 669, height: 21)]).sheetPlacement == .automatic)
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

    // MARK: Widget grids

    /// A widget card as wide as a reply on the inner display, 560 pt, its middle over the fold.
    private let card: CGFloat = 560
    private func spans(_ columns: [ClosedRange<CGFloat>]) -> [[CGFloat]] { columns.map { [$0.lowerBound, $0.upperBound] } }

    @Test func aGridWithoutAFoldKeepsItsColumns() {
        // The outer display and every other iPhone, iPad and Mac: nothing changes.
        let grid = FoldLayout.Grid(width: card, divisions: [])
        #expect(grid.fold == nil)
        #expect(!grid.isDivided)
        #expect(grid.columnCount(preferring: 3) == 3)
        #expect(grid.columnCount(preferring: 1) == 1)
        #expect(spans(grid.columns(count: 2, spacing: 8)) == [[0, 276], [284, 560]])
        #expect(spans(grid.columns(count: 3, spacing: 10)) == [[0, 180], [190, 370], [380, 560]])
        #expect(grid.columns(count: 0, spacing: 8).isEmpty)
    }

    @Test func aFlatDuosFoldMakesTheCountEvenButLeavesTheColumnsEven() {
        // Flat, the division is inactive and has no width; Apple's guidance asks for an even count
        // anyway, so nothing jumps when the Duo starts to fold.
        let grid = FoldLayout.Grid(width: card, divisions: [CGRect(x: 280, y: -200, width: 0, height: 900)])
        #expect(grid.fold == 280...280)
        #expect(grid.isDivided)
        #expect(grid.columnCount(preferring: 3) == 2)
        #expect(grid.columnCount(preferring: 4) == 4)
        #expect(grid.columnCount(preferring: 1) == 1)
        #expect(spans(grid.columns(count: 2, spacing: 8)) == [[0, 276], [284, 560]])
    }

    @Test func anActiveFoldSplitsTheColumnsEitherSide() {
        // Book: the fold runs down the card, 21 pt wide, from 269.5 to 290.5.
        let grid = FoldLayout.Grid(width: card, divisions: [CGRect(x: 269.5, y: 0, width: 21, height: 669)])
        #expect(grid.fold == 269.5...290.5)
        #expect(grid.columnCount(preferring: 3) == 2)
        #expect(spans(grid.columns(count: 2, spacing: 8)) == [[0, 269.5], [290.5, 560]])
        let four = grid.columns(count: 4, spacing: 6)
        #expect(spans(four) == [[0, 131.75], [137.75, 269.5], [290.5, 422.25], [428.25, 560]])
        // The outer margins hold and nothing crosses the fold.
        #expect(four.allSatisfy { $0.upperBound <= 269.5 || $0.lowerBound >= 290.5 })
    }

    @Test func aFoldOffTheCardsMiddleKeepsColumnsOneWidth() {
        // A card that starts left of the reply's middle: the narrower side sets the width and the
        // extra room goes to the gap at the fold.
        let grid = FoldLayout.Grid(width: card, divisions: [CGRect(x: 200, y: 0, width: 20, height: 669)])
        #expect(spans(grid.columns(count: 2, spacing: 8)) == [[0, 200], [360, 560]])
    }

    @Test func aFoldNearTheCardsEdgeIsIgnored() {
        // Following it would leave a sliver of a column on one side; the card keeps its columns.
        let grid = FoldLayout.Grid(width: card, divisions: [CGRect(x: 100, y: 0, width: 21, height: 669)])
        #expect(grid.fold == nil)
        #expect(grid.crossing == 100...121)
        #expect(grid.columnCount(preferring: 3) == 3)
        let edge = FoldLayout.Grid(width: card, divisions: [CGRect(x: 0, y: 0, width: 21, height: 669)])
        #expect(edge.fold == nil)
        #expect(edge.crossing == 0...21)
    }

    @Test func aFoldAcrossTheCardIsIgnored() {
        // Tabletop: the fold runs across the card, so its columns don't meet it.
        let grid = FoldLayout.Grid(width: card, divisions: [CGRect(x: -40, y: 300, width: 669, height: 21)])
        #expect(grid.fold == nil)
        #expect(grid.columnCount(preferring: 3) == 3)
    }

    @Test func aRegionReachingPastTheCardIsClippedToIt() {
        let grid = FoldLayout.Grid(width: card, divisions: [CGRect(x: 269.5, y: -300, width: 21, height: 1300)])
        #expect(grid.fold == 269.5...290.5)
    }

    // MARK: Project cards

    /// All Projects beside the sidebar on the inner display: 951 less a 290 pt sidebar and 36 pt
    /// margins either side.
    private let projects: CGFloat = 589
    private let cardWidth: CGFloat = 230

    @Test func projectCardsWithoutAFoldShareTheWidth() {
        // Every other iPhone, iPad and Mac: as many 230 pt cards as fit, 14 apart.
        #expect(FoldLayout.Grid(width: 879, divisions: []).columns(fitting: cardWidth, spacing: 14).count == 3)
        #expect(spans(FoldLayout.Grid(width: 1028, divisions: []).columns(fitting: cardWidth, spacing: 14))
            == [[0, 246.5], [260.5, 507], [521, 767.5], [781.5, 1028]])
        // Narrower than one card still shows one.
        #expect(spans(FoldLayout.Grid(width: 200, divisions: []).columns(fitting: cardWidth, spacing: 14)) == [[0, 200]])
    }

    @Test func projectCardsBesideACenteredFoldSplitEvenly() {
        // The sidebar hidden: 879 pt with the fold at 429–450. Three would fit; two show, one
        // either side, and the gap is the fold.
        let grid = FoldLayout.Grid(width: 879, divisions: [CGRect(x: 429, y: 0, width: 21, height: 669)])
        #expect(spans(grid.columns(fitting: cardWidth, spacing: 14)) == [[0, 429], [450, 879]])
    }

    @Test func projectCardsBesideAnOffCenterFoldStayOffIt() {
        // The sidebar showing: the fold crosses the grid at 139–160, past a quarter of its width,
        // and the leading side can't hold a card, so the one column starts past the fold.
        let grid = FoldLayout.Grid(width: projects, divisions: [CGRect(x: 139, y: 0, width: 21, height: 669)])
        #expect(grid.crossing == 139...160)
        let columns = grid.columns(fitting: cardWidth, spacing: 14)
        #expect(spans(columns) == [[160, 589]])
        #expect(columns.allSatisfy { $0.upperBound <= 139 || $0.lowerBound >= 160 })
    }

    @Test func projectCardsStayOffAFoldNearTheGridsEdge() {
        // Too near the edge to split a widget's columns at, but a card would still cover it.
        let grid = FoldLayout.Grid(width: projects, divisions: [CGRect(x: 40, y: 0, width: 21, height: 669)])
        #expect(grid.fold == nil)
        #expect(grid.crossing == 40...61)
        #expect(spans(grid.columns(fitting: cardWidth, spacing: 14)) == [[61, 318], [332, 589]])
    }

    @Test func projectCardsKeepTheirCountAsTheDuoStartsToFold() {
        // Flat, the fold has no width and the cards share the width evenly; folded, the same two
        // split either side of it, so nothing reflows.
        let flat = FoldLayout.Grid(width: projects, divisions: [CGRect(x: 294.5, y: -200, width: 0, height: 900)])
        #expect(spans(flat.columns(fitting: cardWidth, spacing: 14)) == [[0, 287.5], [301.5, 589]])
        let folded = FoldLayout.Grid(width: projects, divisions: [CGRect(x: 284, y: 0, width: 21, height: 669)])
        #expect(spans(folded.columns(fitting: cardWidth, spacing: 14)) == [[0, 284], [305, 589]])
    }

    @Test func projectCardsIgnoreAFoldAcrossTheGrid() {
        // Tabletop: the fold runs across, so the cards keep the whole width.
        let grid = FoldLayout.Grid(width: 1028, divisions: [CGRect(x: -40, y: 300, width: 1100, height: 21)])
        #expect(grid.crossing == nil)
        #expect(grid.columns(fitting: cardWidth, spacing: 14).count == 4)
    }

    // MARK: Board columns

    /// The Board's columns on the inner display in landscape: 951 pt wide, at least 255 pt each,
    /// 20 pt in from either side of the fold.
    private func boardPages(_ divisions: [CGRect], width: CGFloat = 951) -> FoldLayout.Pages? {
        FoldLayout.Grid(width: width, divisions: divisions).pages(minimumColumnWidth: 255, margin: 20)
    }

    @Test func boardColumnsWithoutAFoldKeepTodaysLayout() {
        // Every other iPhone, iPad and Mac, and the Duo's outer display.
        #expect(boardPages([]) == nil)
    }

    @Test func boardColumnsTakeOneSideOfAFlatDuosFoldEach() {
        // Flat, the fold has no width: two columns, one either side of the middle, paging by half.
        let pages = boardPages([CGRect(x: 475.5, y: -200, width: 0, height: 900)])
        #expect(pages == FoldLayout.Pages(columnWidth: 435.5, leadingInset: 20, spacing: 40, trailingInset: 20))
        #expect(pages?.step == 475.5)
    }

    @Test func boardColumnsStayEitherSideOfAFoldedDuosFold() {
        // Folded, the same two columns narrow to their sides and the gap spans the fold, so
        // nothing reflows as the Duo starts to fold.
        let fold = CGRect(x: 465, y: 0, width: 21, height: 669)
        let pages = boardPages([fold])
        #expect(pages == FoldLayout.Pages(columnWidth: 425, leadingInset: 20, spacing: 61, trailingInset: 20))
        guard let pages else { return }
        // Wherever a page rests, the column ending before the fold and the one after it sit 20 pt
        // clear of it.
        let starts = (0..<4).map { pages.leadingInset + CGFloat($0) * pages.step }
        for offset in [0, pages.step, 2 * pages.step] {
            let onScreen = starts.map { $0 - offset }.filter { $0 + pages.columnWidth > 0 && $0 < 951 }
            #expect(onScreen == [20, 506])
            #expect(onScreen.allSatisfy { $0 + pages.columnWidth <= fold.minX - 20 || $0 >= fold.maxX + 20 })
        }
    }

    @Test func boardColumnsFillTheWiderSideBesideAnOffCenterFold() {
        // Too little room for a column on one side: they fill the other, and the one before rests
        // 20 pt clear of the fold in the narrow side.
        let trailing = boardPages([CGRect(x: 200, y: 0, width: 21, height: 669)])
        #expect(trailing == FoldLayout.Pages(columnWidth: 690, leadingInset: 241, spacing: 61, trailingInset: 20))
        #expect(trailing.map { $0.leadingInset - $0.step + $0.columnWidth } == 180)
        let leading = boardPages([CGRect(x: 800, y: 0, width: 21, height: 669)])
        #expect(leading == FoldLayout.Pages(columnWidth: 760, leadingInset: 20, spacing: 61, trailingInset: 171))
    }

    @Test func boardColumnsKeepTheWiderSideAsTheDuoStartsToFold() {
        // Flat, the same side holds the columns as folded, so nothing reflows.
        let flat = boardPages([CGRect(x: 210.5, y: -200, width: 0, height: 900)])
        #expect(flat == FoldLayout.Pages(columnWidth: 700.5, leadingInset: 230.5, spacing: 40, trailingInset: 20))
    }

    @Test func boardColumnsIgnoreAFoldThatLeavesNeitherSideRoom() {
        // Neither side holds a column: today's layout.
        #expect(boardPages([CGRect(x: 250, y: 0, width: 21, height: 669)], width: 521) == nil)
    }

    @Test func boardColumnsIgnoreAFoldAcrossTheBoard() {
        // Tabletop: the fold runs across, so the Board's columns keep their layout.
        #expect(boardPages([CGRect(x: -40, y: 465, width: 1100, height: 21)], width: 669) == nil)
    }

    @Test func aBoardScrollRestsOnAWholePage() {
        // Four columns beside a folded Duo's fold: 1,923 pt of content in a 951 pt window, so
        // the last page rests at 972, two steps in.
        let pages = FoldLayout.Pages(columnWidth: 425, leadingInset: 20, spacing: 61, trailingInset: 20)
        let content = pages.leadingInset + 4 * pages.columnWidth + 3 * pages.spacing + pages.trailingInset
        #expect(content == 1923)
        #expect(pages.restingOffset(near: 200, contentWidth: content, viewportWidth: 951) == 0)
        #expect(pages.restingOffset(near: 300, contentWidth: content, viewportWidth: 951) == 486)
        #expect(pages.restingOffset(near: 1500, contentWidth: content, viewportWidth: 951) == 972)
        #expect(pages.restingOffset(near: -80, contentWidth: content, viewportWidth: 951) == 0)
        // Content narrower than the window doesn't scroll.
        #expect(pages.restingOffset(near: 300, contentWidth: 600, viewportWidth: 951) == 0)
    }
}
