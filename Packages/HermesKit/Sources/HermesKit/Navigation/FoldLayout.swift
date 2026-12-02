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
}
