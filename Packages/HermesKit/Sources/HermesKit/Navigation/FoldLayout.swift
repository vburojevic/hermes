import Foundation

/// Where a screen's bottom content goes around the iPhone Duo's fold (`docs/composer.md` §1): the
/// composer and the bars under a chat, a helper's page and a Board card never cross it.
///
/// It is decided from the screen's size and the fold's reserved region (`reservedRegions(kind:
/// .division)`, active only while the Duo is partly folded), both in the screen's own coordinates,
/// never from a midpoint: the region the system reports need not sit in the middle of the view.
/// A fold running down the screen (book) puts the bar in the trailing half, as Apple's guidance
/// does for controls, unless that half is too narrow for it and the leading one isn't. A fold
/// running across (tabletop) keeps the bar where it is, in the bottom half, and nothing in it rises
/// above the fold. Columns split evenly either side, keeping the outer margins and widening the
/// gap at the fold.
public struct FoldLayout: Equatable, Sendable {
    /// Which way the fold divides the screen.
    public enum Split: Equatable, Sendable {
        /// No fold over this screen: flat, closed, or another device.
        case none
        /// The fold runs down the screen; content sits side by side (book).
        case sideBySide
        /// The fold runs across the screen; content stacks above and below it (tabletop).
        case stacked
    }

    /// How far the bottom bar stands in from each side, in points.
    public struct BarInsets: Equatable, Sendable {
        public var leading: CGFloat
        public var trailing: CGFloat

        public static let zero = BarInsets(leading: 0, trailing: 0)

        public init(leading: CGFloat, trailing: CGFloat) {
            self.leading = leading
            self.trailing = trailing
        }
    }

    /// Narrower than this, a half is too tight for the composer and the bar moves to the other one.
    public static let minimumBarWidth: CGFloat = 320

    /// The screen's size.
    public let size: CGSize
    /// The fold, clipped to the screen; `nil` when none crosses it.
    public let fold: CGRect?

    /// - Parameters:
    ///   - size: the screen's size.
    ///   - divisions: the frames of the active division regions, in the screen's coordinates. A
    ///     frame without width or height (the fold of a flat Duo) or outside the screen is ignored.
    public init(size: CGSize, divisions: [CGRect]) {
        self.size = size
        let bounds = CGRect(origin: .zero, size: size)
        fold = divisions.lazy
            .map { $0.standardized.intersection(bounds) }
            .first { !$0.isNull && $0.width > 0 && $0.height > 0 }
    }

    public var split: Split {
        guard let fold else { return .none }
        return fold.height > fold.width ? .sideBySide : .stacked
    }

    /// The screen's regions either side of the fold, leading then trailing or top then bottom; the
    /// whole screen when there is no fold.
    public var regions: [CGRect] {
        guard let fold else { return [CGRect(origin: .zero, size: size)] }
        switch split {
        case .sideBySide:
            return [
                CGRect(x: 0, y: 0, width: fold.minX, height: size.height),
                CGRect(x: fold.maxX, y: 0, width: size.width - fold.maxX, height: size.height),
            ]
        case .stacked:
            return [
                CGRect(x: 0, y: 0, width: size.width, height: fold.minY),
                CGRect(x: 0, y: fold.maxY, width: size.width, height: size.height - fold.maxY),
            ]
        case .none:
            return [CGRect(origin: .zero, size: size)]
        }
    }

    /// Where the bottom bar stands: clear of a fold running down the screen, in the trailing
    /// region unless it is narrower than `minimumBarWidth` and the leading region is wider. Under
    /// a fold running across, or none, the bar keeps the screen's width.
    public var barInsets: BarInsets {
        guard let fold, split == .sideBySide else { return .zero }
        let leadingWidth = fold.minX
        let trailingWidth = size.width - fold.maxX
        if trailingWidth >= Self.minimumBarWidth || trailingWidth >= leadingWidth {
            return BarInsets(leading: fold.maxX, trailing: 0)
        }
        return BarInsets(leading: 0, trailing: size.width - fold.minX)
    }

    /// How high anything in the bottom bar may rise (the composer's menus), in the screen's
    /// coordinates: the fold's lower edge when it runs across the screen, otherwise no limit.
    public var barCeiling: CGFloat? {
        guard let fold, split == .stacked else { return nil }
        return fold.maxY
    }

    /// Where a window's sheet opens (`docs/iphone-duo-design.md` §1).
    public enum SheetPlacement: Equatable, Sendable {
        /// Wherever the system puts it: flat, closed, tabletop and every other device.
        case automatic
        /// Centered in the trailing half, clear of the fold (`duoBookSheet`).
        case trailing
    }

    /// Beside a fold running down the screen (book), a sheet centers in the trailing half, where
    /// the design puts it and where the system gives it a vertical bar; left alone, it opened in
    /// the leading half. Anywhere else the system places it.
    public var sheetPlacement: SheetPlacement {
        split == .sideBySide ? .trailing : .automatic
    }

    /// `count` columns of one width, `spacing` apart, across the screen's width. Beside a fold
    /// running down the screen, the leading region takes half of them (the smaller half when the
    /// count is odd) and the trailing region the rest: leading columns start at the leading edge
    /// and trailing ones end at the trailing edge, so the outer margins hold and the gap at the
    /// fold widens. No column crosses the fold. The frames run the screen's full height.
    public func columns(count: Int, spacing: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        guard let fold, split == .sideBySide else {
            let width = Self.columnWidth(across: size.width, count: count, spacing: spacing)
            return (0..<count).map { index in
                CGRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: size.height)
            }
        }
        let leadingCount = count / 2
        let trailingCount = count - leadingCount
        var width = Self.columnWidth(across: size.width - fold.maxX, count: trailingCount, spacing: spacing)
        if leadingCount > 0 {
            width = min(width, Self.columnWidth(across: fold.minX, count: leadingCount, spacing: spacing))
        }
        let leading = (0..<leadingCount).map { index in
            CGRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: size.height)
        }
        let trailing = (0..<trailingCount).map { index in
            let fromEnd = CGFloat(trailingCount - index)
            let x = size.width - fromEnd * width - (fromEnd - 1) * spacing
            return CGRect(x: x, y: 0, width: width, height: size.height)
        }
        return leading + trailing
    }

    private static func columnWidth(across room: CGFloat, count: Int, spacing: CGFloat) -> CGFloat {
        max(0, (room - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// `count` columns of one width, `spacing` apart, across `width`, split either side of `fold`
    /// (a range across the width) as `columns(count:spacing:)` describes. A fold without width, or
    /// none, leaves even columns across the whole width.
    fileprivate static func columnSpans(
        width: CGFloat, fold: ClosedRange<CGFloat>?, count: Int, spacing: CGFloat
    ) -> [ClosedRange<CGFloat>] {
        guard count > 0 else { return [] }
        guard let fold, fold.upperBound > fold.lowerBound else {
            let column = columnWidth(across: width, count: count, spacing: spacing)
            return (0..<count).map { index in
                let x = CGFloat(index) * (column + spacing)
                return x...(x + column)
            }
        }
        let leadingCount = count / 2
        let trailingCount = count - leadingCount
        var column = columnWidth(across: width - fold.upperBound, count: trailingCount, spacing: spacing)
        if leadingCount > 0 {
            column = min(column, columnWidth(across: fold.lowerBound, count: leadingCount, spacing: spacing))
        }
        let leading = (0..<leadingCount).map { index in
            let x = CGFloat(index) * (column + spacing)
            return x...(x + column)
        }
        let trailing = (0..<trailingCount).map { index in
            let fromEnd = CGFloat(trailingCount - index)
            let x = width - fromEnd * column - (fromEnd - 1) * spacing
            return x...(x + column)
        }
        return leading + trailing
    }
}

extension FoldLayout {
    /// A grid's columns beside the iPhone Duo's fold (`docs/widgets.md` §9): a widget's tiles, the
    /// project cards. Apple's guidance asks for an even number of columns wherever a division
    /// region is present, active or not, so nothing reflows as the Duo starts to fold; while it is
    /// folded, the columns split either side of it, as `FoldLayout.columns` does for a screen.
    ///
    /// It is decided from the grid's width and the division regions over it, in the grid's own
    /// coordinates (`reservedRegions(kind: .division, options: .includeInactive)`).
    public struct Grid: Equatable, Sendable {
        /// The grid's width.
        public let width: CGFloat
        /// Where the fold crosses the grid, along its width, clipped to it; `nil` when none runs
        /// down it or it is near an edge (below). A flat Duo's fold has no width.
        public let fold: ClosedRange<CGFloat>?
        /// Where any fold running down the grid crosses it, near an edge or not, clipped to it:
        /// what `columns(fitting:spacing:)` keeps cards off.
        public let crossing: ClosedRange<CGFloat>?

        /// - Parameters:
        ///   - width: the grid's width.
        ///   - divisions: the frames of the division regions, active or not, in the grid's
        ///     coordinates. Only one running down the grid counts, and for `fold` only when its
        ///     middle is at least a quarter of the width from either edge: closer, splitting a
        ///     widget's columns at it would leave a sliver of a column on that side.
        public init(width: CGFloat, divisions: [CGRect]) {
            self.width = width
            let margin = width / 4
            let down = divisions.lazy
                .map(\.standardized)
                .filter { $0.height > $0.width && $0.midX > 0 && $0.midX < width }
            crossing = down.map { max(0, $0.minX)...min(width, $0.maxX) }.first
            fold = down
                .filter { $0.midX >= margin && $0.midX <= width - margin }
                .map { max(0, $0.minX)...min(width, $0.maxX) }
                .first
        }

        /// Whether a fold runs down the grid, flat or folded.
        public var isDivided: Bool { fold != nil }

        /// The number of columns to show for `count`: one less when it is odd and a fold runs
        /// down the grid, so the columns stay even and as wide as they were. One column stays one.
        public func columnCount(preferring count: Int) -> Int {
            guard isDivided, count > 1, count % 2 == 1 else { return count }
            return count - 1
        }

        /// As many columns at least `minimum` wide, `spacing` apart, as fit, as ranges across the
        /// width: the project cards. Without a fold they share the whole width. Beside one, flat
        /// or folded and wherever it falls, each side takes as many as fit in the narrower side,
        /// so the count stays even and no column crosses it; when the narrower side can't hold
        /// one, the columns fill the wider side alone and the other stays empty. At least one.
        public func columns(fitting minimum: CGFloat, spacing: CGFloat) -> [ClosedRange<CGFloat>] {
            func fits(_ room: CGFloat) -> Int { Int(((room + spacing) / (minimum + spacing)).rounded(.down)) }
            guard let crossing else {
                return FoldLayout.columnSpans(width: width, fold: nil, count: max(1, fits(width)), spacing: spacing)
            }
            let leading = crossing.lowerBound
            let trailing = width - crossing.upperBound
            let perSide = min(fits(leading), fits(trailing))
            if perSide > 0 {
                return FoldLayout.columnSpans(width: width, fold: crossing, count: perSide * 2, spacing: spacing)
            }
            let room = max(leading, trailing)
            let start = leading > trailing ? 0 : crossing.upperBound
            return FoldLayout.columnSpans(width: room, fold: nil, count: max(1, fits(room)), spacing: spacing)
                .map { ($0.lowerBound + start)...($0.upperBound + start) }
        }

        /// `count` columns of one width, `spacing` apart, as ranges across the width. Beside a
        /// folded Duo's fold they split either side of it, the outer margins held and the gap at
        /// the fold widened; otherwise they share the whole width evenly.
        public func columns(count: Int, spacing: CGFloat) -> [ClosedRange<CGFloat>] {
            FoldLayout.columnSpans(width: width, fold: fold, count: count, spacing: spacing)
        }
    }
}

extension FoldLayout {
    /// The Board's columns beside the iPhone Duo's fold (`docs/board.md` §2): one column of one
    /// width in each side of it, the gap between them spanning the fold, so scrolling a page at a
    /// time moves one column across and none ever rests on the fold.
    public struct Pages: Equatable, Sendable {
        /// Each column's width.
        public let columnWidth: CGFloat
        /// Room before the first column.
        public let leadingInset: CGFloat
        /// The gap between two columns.
        public let spacing: CGFloat
        /// Room after the last column, so it can scroll into its side.
        public let trailingInset: CGFloat

        public init(columnWidth: CGFloat, leadingInset: CGFloat, spacing: CGFloat, trailingInset: CGFloat) {
            self.columnWidth = columnWidth
            self.leadingInset = leadingInset
            self.spacing = spacing
            self.trailingInset = trailingInset
        }

        /// How far one page scrolls: from one column's start to the next one's.
        public var step: CGFloat { columnWidth + spacing }

        /// Where a scroll aimed at `proposed` comes to rest: the nearest whole page, kept inside
        /// the content, so each side of the fold shows a whole column.
        public func restingOffset(near proposed: CGFloat, contentWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
            let end = max(0, contentWidth - viewportWidth)
            guard step > 0 else { return min(max(0, proposed), end) }
            let page = (proposed / step).rounded() * step
            return min(max(0, page), end)
        }
    }
}

extension FoldLayout.Grid {
    /// The Board's columns beside a fold running down it (`docs/board.md` §2), or `nil` for
    /// today's layout.
    ///
    /// When both sides hold a column at least `minimumColumnWidth` wide inside `margin` either
    /// side, each takes one. When one side is too narrow, the columns fill the wider side alone
    /// and the one before rests clear of the fold in the narrow side, as the project cards do.
    /// Either way, flat or folded alike, so nothing reflows as the Duo starts to fold. A fold
    /// that leaves neither side room for a column, or none, changes nothing.
    public func pages(minimumColumnWidth: CGFloat, margin: CGFloat) -> FoldLayout.Pages? {
        guard let crossing else { return nil }
        let leading = crossing.lowerBound
        let trailing = width - crossing.upperBound
        let room = minimumColumnWidth + 2 * margin
        if leading >= room, trailing >= room {
            let column = min(leading, trailing) - 2 * margin
            return FoldLayout.Pages(
                columnWidth: column,
                leadingInset: margin,
                spacing: crossing.upperBound - column,
                trailingInset: width - crossing.upperBound - margin - column
            )
        }
        guard max(leading, trailing) >= room else { return nil }
        let column = max(leading, trailing) - 2 * margin
        let spacing = crossing.upperBound - crossing.lowerBound + 2 * margin
        if trailing >= leading {
            return FoldLayout.Pages(columnWidth: column, leadingInset: crossing.upperBound + margin,
                                    spacing: spacing, trailingInset: margin)
        }
        return FoldLayout.Pages(columnWidth: column, leadingInset: margin,
                                spacing: spacing, trailingInset: width - crossing.lowerBound + margin)
    }
}
