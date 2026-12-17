import CoreGraphics
import Foundation
import SwiftMath

#if canImport(UIKit)
import UIKit
public typealias MathPlatformImage = UIImage
#else
import AppKit
public typealias MathPlatformImage = NSImage
#endif

/// A display formula drawn offline with SwiftMath's own math fonts (docs/chat.md §3a). The image
/// is drawn in black on clear so a view can show it as a template in any color, light or dark.
public struct RenderedFormula {
    public let image: MathPlatformImage
    public let size: CGSize
    /// Distance from the baseline to the top and bottom of the ink, for aligning with text.
    public let ascent: CGFloat
    public let descent: CGFloat
}

/// Typesets display math. SwiftMath's font tables are shared and not thread-safe, so every
/// call runs on the main actor; formulas in chat are small and typeset in well under a frame.
@MainActor
public enum MathRenderer {
    /// Longer sources are shown as text: they are almost never a single formula, and a huge one
    /// would hold up the main actor.
    public static let maxSource = 4_000
    /// A drawing larger than this on either side is shown as text instead of a giant bitmap.
    public static let maxSide: CGFloat = 6_000

    private static var cache: [Key: Entry] = [:]
    private static var order: [Key] = []
    private static let cacheLimit = 64

    /// How many times SwiftMath was asked to typeset, for tests: a formula it can't read is
    /// remembered as such and not typeset again on every redraw.
    package private(set) static var typesetCount = 0

    /// A formula drawn, or one SwiftMath couldn't read or that came out too large: both are
    /// remembered, so a view redrawing a broken formula doesn't typeset it again each time.
    private enum Entry {
        case drawn(RenderedFormula)
        case failed
    }

    private struct Key: Hashable {
        let latex: String
        let fontSize: CGFloat
    }

    /// The formula drawn at `fontSize`, or nil when SwiftMath can't read it (the view then shows
    /// the source with "Couldn't draw this formula").
    public static func render(_ latex: String, fontSize: CGFloat) -> RenderedFormula? {
        let source = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, source.count <= maxSource, fontSize > 0 else { return nil }
        let key = Key(latex: source, fontSize: fontSize)
        switch cache[key] {
        case .drawn(let formula)?: return formula
        case .failed?: return nil
        case nil: break
        }
        let formula = typeset(source, fontSize: fontSize)
        remember(formula.map(Entry.drawn) ?? .failed, for: key)
        return formula
    }

    private static func typeset(_ source: String, fontSize: CGFloat) -> RenderedFormula? {
        typesetCount += 1
        var math = MathImage(latex: source, fontSize: fontSize, textColor: .black,
                             labelMode: .display, textAlignment: .center)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0, size.width <= maxSide, size.height <= maxSide else {
            return nil
        }
        return RenderedFormula(image: image, size: size, ascent: layout.ascent, descent: layout.descent)
    }

    /// Whether SwiftMath reads `latex` at all, without drawing it.
    public static func parses(_ latex: String) -> Bool {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        return list != nil && error == nil
    }

    private static func remember(_ entry: Entry, for key: Key) {
        cache[key] = entry
        order.append(key)
        if order.count > cacheLimit {
            cache[order.removeFirst()] = nil
        }
    }
}
