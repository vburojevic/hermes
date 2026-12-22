import Foundation

/// An SVG from a reply made safe to draw (docs/chat.md §3a): only drawing elements and their
/// attributes are kept, so nothing in it runs or loads. Scripts, event handlers, links, embedded
/// pages and outside references are taken out; a picture can still use what it defines itself
/// (`#gradient`) and pictures it carries inline (`data:image/…`). The page it's drawn in has
/// scripts and every load turned off as well: this is the first of two walls.
public enum SVGSanitizer {
    public struct Result: Equatable, Sendable {
        /// The picture to draw: well-formed XML holding only kept elements and attributes.
        public let svg: String
        /// Whether anything was taken out, which the block says ("Scripts and links removed").
        public let removedSomething: Bool
        /// The picture's width and height from its `viewBox` (or `width` and `height`), for the
        /// room it takes; nil when it names neither.
        public let size: CGSize?

        /// Whether the picture holds still: no CSS animation or transition, no inline GIF, WebP or
        /// SVG, and no inline PNG that is (or can't be read to rule out) an animated PNG. A still
        /// picture looks the same however long it is shown, so the chat can draw it once and keep
        /// the image.
        public var isStill: Bool {
            let lowered = svg.lowercased()
            return !SVGSanitizer.motion.contains { lowered.contains($0) } && !SVGSanitizer.carriesAnimatedPNG(svg)
        }
    }

    /// What makes a kept picture move. An inline SVG is never kept today, but one could carry its
    /// own animation, so it counts in case that changes.
    static let motion = ["@keyframes", "animation", "transition", "data:image/gif", "data:image/webp", "data:image/svg+xml"]

    /// Whether an inline PNG in the picture may move: one with an animation control (`acTL`) chunk,
    /// which an animated PNG puts before its image data, or one that can't be read to tell.
    static func carriesAnimatedPNG(_ svg: String) -> Bool {
        let base64 = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/= \n\r\t")
        var search = svg[...]
        while let found = search.range(of: "data:image/png", options: .caseInsensitive) {
            let rest = search[found.upperBound...]
            guard let comma = rest.firstIndex(of: ","), rest[..<comma].lowercased().hasSuffix(";base64") else { return true }
            let payload = rest[rest.index(after: comma)...].prefix { base64.contains($0) }
            guard let data = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters),
                  !pngMayMove(data) else { return true }
            search = rest
        }
        return false
    }

    /// Walks a PNG's chunks up to its first image data, looking for `acTL`.
    private static func pngMayMove(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return true }
        var offset = 8
        while offset + 8 <= bytes.count {
            let length = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
            if type == "acTL" { return true }
            if type == "IDAT" { return false }
            offset += 12 + length
        }
        // Cut short before any image data: it can't be told apart from an animated one.
        return true
    }

    /// The SVG, cleaned; nil when it isn't one well-formed `<svg>` the chat can draw (a DTD or an
    /// entity, which could expand without end, included).
    public static func sanitize(_ source: String) -> Result? {
        let lowered = source.lowercased()
        guard !lowered.contains("<!doctype"), !lowered.contains("<!entity"), let data = source.data(using: .utf8) else { return nil }
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        guard parser.parse(), builder.sawRoot, builder.depth == 0 else { return nil }
        return Result(svg: builder.output, removedSomething: builder.removed, size: builder.size)
    }

    /// Drawing elements. Anything else (script, foreignObject, a, iframe, use of outside files,
    /// animation that can rewrite a link) is dropped with everything inside it.
    static let elements: Set<String> = [
        "svg", "g", "defs", "title", "desc", "symbol", "use", "path", "rect", "circle", "ellipse", "line",
        "polyline", "polygon", "text", "tspan", "textPath", "linearGradient", "radialGradient", "stop",
        "clipPath", "mask", "pattern", "marker", "filter", "feGaussianBlur", "feOffset", "feBlend",
        "feColorMatrix", "feFlood", "feComposite", "feMerge", "feMergeNode", "feDropShadow", "image", "style",
    ]

    /// Attributes drawing needs. Event handlers (`on…`) and anything not listed are dropped.
    static let attributes: Set<String> = [
        "id", "class", "style", "transform", "viewBox", "width", "height", "x", "y", "x1", "y1", "x2", "y2",
        "cx", "cy", "r", "rx", "ry", "d", "points", "fill", "fill-opacity", "fill-rule", "stroke",
        "stroke-width", "stroke-opacity", "stroke-linecap", "stroke-linejoin", "stroke-dasharray",
        "stroke-dashoffset", "stroke-miterlimit", "opacity", "color", "font-family", "font-size",
        "font-weight", "font-style", "text-anchor", "dominant-baseline", "alignment-baseline",
        "letter-spacing", "offset", "stop-color", "stop-opacity", "gradientUnits", "gradientTransform",
        "spreadMethod", "fx", "fy", "fr", "clip-path", "clip-rule", "mask", "maskUnits", "maskContentUnits",
        "patternUnits", "patternContentUnits", "patternTransform", "preserveAspectRatio", "markerWidth",
        "markerHeight", "refX", "refY", "orient", "markerUnits", "marker-start", "marker-mid", "marker-end",
        "filter", "filterUnits", "primitiveUnits", "stdDeviation", "dx", "dy", "in", "in2", "result", "mode",
        "values", "type", "operator", "k1", "k2", "k3", "k4", "flood-color", "flood-opacity", "rotate",
        "textLength", "lengthAdjust", "startOffset", "href", "xlink:href", "xmlns", "xmlns:xlink", "version",
        "visibility", "display", "vector-effect", "paint-order", "shape-rendering", "text-rendering",
        "image-rendering", "pathLength",
    ]

    /// Whether a link-like value stays: a reference into the picture itself, or (on `<image>`)
    /// a picture carried inline.
    static func keepsReference(_ value: String, on element: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") { return true }
        return element == "image" && (value.hasPrefix("data:image/png") || value.hasPrefix("data:image/jpeg")
            || value.hasPrefix("data:image/gif") || value.hasPrefix("data:image/webp"))
    }

    /// A style with nothing that loads or runs: `url(…)` only to the picture's own ids, no
    /// `@import`, `expression(` or `javascript:`. Nil when it can't be kept.
    static func cleanStyle(_ style: String) -> String? {
        let lowered = style.lowercased()
        if lowered.contains("@import") || lowered.contains("expression(") || lowered.contains("javascript:")
            || lowered.contains("behavior:") || lowered.contains("-moz-binding") || lowered.contains("\\") {
            return nil
        }
        var search = lowered[...]
        while let open = search.range(of: "url(") {
            let rest = search[open.upperBound...].drop { $0 == " " || $0 == "\"" || $0 == "'" }
            guard rest.hasPrefix("#") else { return nil }
            search = rest
        }
        return style
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var output = ""
        var removed = false
        var sawRoot = false
        var depth = 0
        var size: CGSize?
        /// How deep inside a dropped element the parser is; nothing in it is written.
        private var skipping = 0
        private var stack: [String] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            depth += 1
            if skipping > 0 {
                skipping += 1
                return
            }
            if stack.isEmpty {
                // The root has to be the picture itself, and only one.
                guard name == "svg", !sawRoot else {
                    parser.abortParsing()
                    return
                }
                sawRoot = true
                size = Self.size(attributes)
            }
            guard SVGSanitizer.elements.contains(name) else {
                removed = true
                skipping = 1
                return
            }
            var kept: [(String, String)] = []
            for (key, value) in attributes.sorted(by: { $0.key < $1.key }) {
                let lowered = key.lowercased()
                if lowered.hasPrefix("on") || !SVGSanitizer.attributes.contains(key) {
                    removed = true
                    continue
                }
                if lowered == "href" || lowered == "xlink:href" {
                    guard SVGSanitizer.keepsReference(value, on: name) else {
                        removed = true
                        continue
                    }
                } else if lowered == "style" {
                    guard let style = SVGSanitizer.cleanStyle(value) else {
                        removed = true
                        continue
                    }
                    kept.append((key, style))
                    continue
                } else if value.lowercased().contains("url("), SVGSanitizer.cleanStyle(value) == nil {
                    // `fill="url(https://…)"` would load.
                    removed = true
                    continue
                }
                kept.append((key, value))
            }
            if stack.isEmpty, !kept.contains(where: { $0.0 == "xmlns" }) {
                kept.insert(("xmlns", "http://www.w3.org/2000/svg"), at: 0)
            }
            output += "<" + name
            for (key, value) in kept { output += " \(key)=\"\(Self.escape(value, quotes: true))\"" }
            output += ">"
            stack.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
            if skipping > 0 {
                skipping -= 1
                return
            }
            guard let open = stack.popLast() else { return }
            output += "</\(open)>"
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard skipping == 0, !stack.isEmpty else { return }
            if stack.last == "style" {
                guard let style = SVGSanitizer.cleanStyle(string) else {
                    removed = true
                    return
                }
                output += Self.escape(style, quotes: false)
            } else {
                output += Self.escape(string, quotes: false)
            }
        }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            guard let text = String(data: block, encoding: .utf8) else { return }
            self.parser(parser, foundCharacters: text)
        }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            if target.lowercased() != "xml" { removed = true }
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            parser.abortParsing()
        }

        private static func escape(_ text: String, quotes: Bool) -> String {
            var result = text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            if quotes { result = result.replacingOccurrences(of: "\"", with: "&quot;") }
            return result
        }

        private static func size(_ attributes: [String: String]) -> CGSize? {
            if let box = attributes["viewBox"] {
                let numbers = box.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
                if numbers.count == 4, numbers[2] > 0, numbers[3] > 0 { return CGSize(width: numbers[2], height: numbers[3]) }
            }
            func length(_ key: String) -> Double? {
                attributes[key].flatMap { Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: "")) }
            }
            if let width = length("width"), let height = length("height"), width > 0, height > 0 {
                return CGSize(width: width, height: height)
            }
            return nil
        }
    }
}
