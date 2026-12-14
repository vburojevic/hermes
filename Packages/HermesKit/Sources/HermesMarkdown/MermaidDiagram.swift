import Foundation

/// A Mermaid flowchart read offline (docs/chat.md §3a). Only `graph` and `flowchart` are drawn;
/// every other diagram type, and any line this reader doesn't understand, shows the source
/// instead. Nothing in a diagram runs or loads: `click` lines and styling are skipped.
public struct MermaidDiagram: Hashable, Sendable {
    public enum Direction: Hashable, Sendable {
        case down, up, right, left

        /// Whether ranks stack top to bottom (or bottom to top) rather than side by side.
        public var isVertical: Bool { self == .down || self == .up }
    }

    public enum Shape: Hashable, Sendable {
        /// `[ ]`, and the shapes drawn as one (`[[ ]]`, `[( )]`, `>  ]`).
        case box
        /// `( )`.
        case rounded
        /// `{ }` and `{{ }}`, drawn as a capsule.
        case decision
        /// `(( ))`.
        case circle
        /// `([ ])`.
        case stadium
    }

    public struct Node: Hashable, Sendable {
        public let id: String
        public var label: String
        public var shape: Shape
    }

    public enum LineStyle: Hashable, Sendable { case solid, dotted, thick }

    public struct Edge: Hashable, Sendable {
        public let from: Int
        public let to: Int
        public let label: String?
        public let style: LineStyle
        /// An arrowhead at `to`; a plain line (`---`) has none.
        public let arrow: Bool
        /// An arrowhead at `from` too (`<-->`).
        public let backArrow: Bool
    }

    public let direction: Direction
    public let nodes: [Node]
    public let edges: [Edge]

    /// Past these the reply shows the source: a diagram this big doesn't fit a chat bubble.
    public static let maxNodes = 200
    public static let maxEdges = 400
    public static let maxSource = 10_000

    public static func parse(_ source: String) -> MermaidDiagram? {
        guard source.count <= maxSource else { return nil }
        var lines = source.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        lines = Self.droppingFrontMatter(lines)
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let header = lines.first else { return nil }

        var headerStatements = Self.statements(in: header)
        let words = (headerStatements.first ?? "").split(separator: " ", omittingEmptySubsequences: true)
        guard let kind = words.first, kind == "graph" || kind == "flowchart" else { return nil }
        guard words.count <= 2 else { return nil }
        let direction: Direction
        switch words.count == 2 ? String(words[1]).uppercased() : "TD" {
        case "TD", "TB": direction = .down
        case "BT": direction = .up
        case "LR": direction = .right
        case "RL": direction = .left
        default: return nil
        }
        headerStatements.removeFirst()

        var builder = Builder()
        for statement in headerStatements + lines.dropFirst().flatMap(Self.statements(in:)) {
            guard builder.read(statement) else { return nil }
            guard builder.nodes.count <= maxNodes, builder.edges.count <= maxEdges else { return nil }
        }
        guard !builder.nodes.isEmpty else { return nil }
        return MermaidDiagram(direction: direction, nodes: builder.nodes, edges: builder.edges)
    }

    /// Mermaid's optional `---` block of settings before the diagram.
    private static func droppingFrontMatter(_ lines: [String]) -> [String] {
        guard let first = lines.firstIndex(where: { !$0.isEmpty }), lines[first] == "---",
              let close = lines[(first + 1)...].firstIndex(of: "---") else { return lines }
        return Array(lines[(close + 1)...])
    }

    /// A line's statements, split on `;` outside quotes.
    private static func statements(in line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoted = false
        for character in line {
            if character == "\"" { quoted.toggle() }
            if character == ";" && !quoted {
                result.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        result.append(current)
        return result.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

// MARK: - Reading statements

private struct Builder {
    var nodes: [MermaidDiagram.Node] = []
    var edges: [MermaidDiagram.Edge] = []
    private var index: [String: Int] = [:]

    /// Lines that only style, group or script a diagram; groups are drawn flat.
    private static let skippedKeywords: Set<String> = [
        "classDef", "class", "style", "linkStyle", "click", "subgraph", "end", "direction",
        "accTitle", "accDescr",
    ]

    /// Reads one statement; false when it isn't flowchart syntax this reader knows.
    mutating func read(_ statement: String) -> Bool {
        let keyword = statement.prefix { !$0.isWhitespace && $0 != ":" }
        if Self.skippedKeywords.contains(String(keyword)) { return true }

        var scanner = Scanner(statement)
        guard var group = readGroup(&scanner) else { return false }
        while true {
            scanner.skipSpaces()
            if scanner.atEnd { return true }
            guard let link = scanner.readLink() else { return false }
            scanner.skipSpaces()
            guard let next = readGroup(&scanner) else { return false }
            if !link.invisible {
                for from in group {
                    for to in next {
                        edges.append(MermaidDiagram.Edge(
                            from: from, to: to, label: link.label, style: link.style,
                            arrow: link.arrow, backArrow: link.backArrow))
                    }
                }
            }
            group = next
        }
    }

    /// `A`, `A[Label]` or `A & B[Label] & C`.
    private mutating func readGroup(_ scanner: inout Scanner) -> [Int]? {
        var group: [Int] = []
        repeat {
            scanner.skipSpaces()
            guard let node = readNode(&scanner) else { return nil }
            group.append(node)
            scanner.skipSpaces()
        } while scanner.take("&")
        return group
    }

    private mutating func readNode(_ scanner: inout Scanner) -> Int? {
        guard let id = scanner.readIdentifier() else { return nil }
        var shaped: (String, MermaidDiagram.Shape)?
        if scanner.peekShapeOpener {
            guard let shape = scanner.readShape() else { return nil }
            shaped = shape
        }
        // A class attached with `:::name` only styles the node.
        if scanner.take(":::") { _ = scanner.readIdentifier() }

        if let existing = index[id] {
            // The first label a node is given is the one it keeps, as in Mermaid's own reading
            // of later bare mentions; a later label replaces a bare first mention.
            if let shaped, nodes[existing].label == id {
                nodes[existing].label = shaped.0
                nodes[existing].shape = shaped.1
            }
            return existing
        }
        index[id] = nodes.count
        nodes.append(MermaidDiagram.Node(id: id, label: shaped?.0 ?? id, shape: shaped?.1 ?? .box))
        return nodes.count - 1
    }
}

private struct Link {
    var label: String?
    var style: MermaidDiagram.LineStyle
    var arrow: Bool
    var backArrow: Bool
    var invisible: Bool
}

private struct Scanner {
    private let characters: [Character]
    private var position = 0

    init(_ text: String) { characters = Array(text) }

    var atEnd: Bool { position >= characters.count }

    private func peek(_ offset: Int = 0) -> Character? {
        let at = position + offset
        return at < characters.count ? characters[at] : nil
    }

    private func matches(_ text: String, at offset: Int = 0) -> Bool {
        var at = position + offset
        for character in text {
            guard at < characters.count, characters[at] == character else { return false }
            at += 1
        }
        return true
    }

    mutating func take(_ text: String) -> Bool {
        guard matches(text) else { return false }
        position += text.count
        return true
    }

    mutating func skipSpaces() {
        while let character = peek(), character.isWhitespace { position += 1 }
    }

    private static func isIdentifier(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    mutating func readIdentifier() -> String? {
        let start = position
        while let character = peek(), Self.isIdentifier(character) { position += 1 }
        return position > start ? String(characters[start..<position]) : nil
    }

    var peekShapeOpener: Bool {
        guard let character = peek() else { return false }
        return "[({>".contains(character)
    }

    /// The shapes, longest opener first so `((` isn't read as `(`.
    private static let shapes: [(open: String, close: String, shape: MermaidDiagram.Shape)] = [
        ("(((", ")))", .circle), ("((", "))", .circle), ("([", "])", .stadium),
        ("[[", "]]", .box), ("[(", ")]", .box), ("{{", "}}", .decision),
        ("[/", "/]", .box), ("[\\", "\\]", .box), ("[/", "\\]", .box), ("[\\", "/]", .box),
        ("[", "]", .box), ("(", ")", .rounded), ("{", "}", .decision), (">", "]", .box),
    ]

    mutating func readShape() -> (String, MermaidDiagram.Shape)? {
        for candidate in Self.shapes where matches(candidate.open) {
            let start = position
            position += candidate.open.count
            if let label = readLabel(closingWith: candidate.close) {
                return (label, candidate.shape)
            }
            position = start
        }
        return nil
    }

    /// A node's words up to `close`, quoted or not.
    private mutating func readLabel(closingWith close: String) -> String? {
        var raw: String
        if peek() == "\"" {
            position += 1
            let start = position
            while let character = peek(), character != "\"" { position += 1 }
            guard !atEnd else { return nil }
            raw = String(characters[start..<position])
            position += 1
            guard take(close) else { return nil }
        } else {
            let start = position
            while !atEnd && !matches(close) {
                // An opener inside an unquoted label isn't Mermaid; refuse rather than guess.
                if let character = peek(), "[]{}()".contains(character) && !close.contains(character) {
                    return nil
                }
                position += 1
            }
            guard !atEnd else { return nil }
            raw = String(characters[start..<position])
            position += close.count
        }
        raw = Self.plainLabel(raw)
        return raw.isEmpty ? nil : raw
    }

    /// Line breaks from `<br>`, other tags and entities dropped to their words.
    static func plainLabel(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        for (entity, character) in ["#quot;": "\"", "#amp;": "&", "#lt;": "<", "#gt;": ">"] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let linkCharacters: Set<Character> = ["-", "=", ".", "~"]

    /// `-->`, `---`, `-.->`, `==>`, `<-->`, `~~~`, `-- words -->`, `-->|words|` and their kin.
    mutating func readLink() -> Link? {
        let start = position
        let backArrow = take("<")
        var run = readRun()
        var label: String?

        // A two-character opener followed by words: `-- yes -->`, `-. maybe .->`, `== go ==>`.
        if ["--", "-.", "=="].contains(run), let space = peek(), space.isWhitespace {
            let closers: [String] = switch run {
            case "--": ["-->", "---", "--x", "--o"]
            case "==": ["==>", "===", "==x", "==o"]
            default: [".->", ".-"]
            }
            let textStart = position
            while !atEnd && !closers.contains(where: { matches($0) }) { position += 1 }
            guard !atEnd else { position = start; return nil }
            label = String(characters[textStart..<position]).trimmingCharacters(in: .whitespaces)
            run += readRun()
        }

        var arrow = false
        if take(">") {
            arrow = true
        } else if let head = peek(), head == "x" || head == "o",
                  !(peek(1).map(Self.isIdentifier) ?? false) {
            // `--x` and `--o` heads; `--oNode` would be a node, so a head stands alone.
            position += 1
            arrow = true
        }
        guard run.count >= 2 || (run.count >= 1 && arrow) else { position = start; return nil }

        let invisible = run.allSatisfy { $0 == "~" }
        guard invisible || !run.contains("~") else { position = start; return nil }

        skipSpaces()
        if take("|") {
            let textStart = position
            while let character = peek(), character != "|" { position += 1 }
            guard !atEnd else { position = start; return nil }
            label = String(characters[textStart..<position])
            position += 1
        }
        if let raw = label {
            let plain = Self.plainLabel(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
            label = plain.isEmpty ? nil : plain
        }

        let style: MermaidDiagram.LineStyle =
            run.contains("=") ? .thick : run.contains(".") ? .dotted : .solid
        return Link(label: label, style: style, arrow: arrow, backArrow: backArrow && arrow,
                    invisible: invisible)
    }

    private mutating func readRun() -> String {
        let start = position
        while let character = peek(), Self.linkCharacters.contains(character) { position += 1 }
        return String(characters[start..<position])
    }
}
