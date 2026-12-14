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

    private static var cache: [Key: RenderedFormula] = [:]
    private static var order: [Key] = []
    private static let cacheLimit = 64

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
        if let hit = cache[key] { return hit }

        var math = MathImage(latex: source, fontSize: fontSize, textColor: .black,
                             labelMode: .display, textAlignment: .center)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0, size.width <= maxSide, size.height <= maxSide else {
            return nil
        }
        let formula = RenderedFormula(image: image, size: size,
                                      ascent: layout.ascent, descent: layout.descent)
        remember(formula, for: key)
        return formula
    }

    /// Whether SwiftMath reads `latex` at all, without drawing it.
    public static func parses(_ latex: String) -> Bool {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        return list != nil && error == nil
    }

    private static func remember(_ formula: RenderedFormula, for key: Key) {
        cache[key] = formula
        order.append(key)
        if order.count > cacheLimit {
            cache[order.removeFirst()] = nil
        }
    }
}
