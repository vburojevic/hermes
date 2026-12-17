import Foundation

/// Display math in a reply (`$$…$$` and `\[…\]` on lines of their own) becomes a ```math fence
/// before the Markdown is parsed, so it reaches the views as a code block the chat draws as a
/// formula (docs/chat.md §3a). Inline `$…$` is left as text: prices in a reply ("$5 and $10")
/// would read as math.
enum DisplayMath {
    /// The longest formula taken, in lines: anything longer stays as text.
    static let maxLines = 200

    /// The source with each display formula outside a code fence written as a ```math fence. A
    /// formula starts at a line's start (at most three spaces in), has no blank line inside and
    /// ends where its closing mark ends a line; one that never closes stays as text, so a reply
    /// still arriving shows its words until the formula is whole.
    static func fencing(_ source: String) -> String {
        fencingTrackingLines(source, transformed: IndexSet()).text
    }

    /// Runs `fencing(_:)` while preserving untouched line endings and remapping/marking the 0-based
    /// line indices of lines modified or synthesized by preprocessing.
    static func fencingTrackingLines(_ source: String, transformed: IndexSet) -> (text: String, transformedLines: IndexSet) {
        guard source.containsBytes("$$") || source.containsBytes("\\[") else { return (source, transformed) }
        let sourceLines = MarkdownDocument.splitSourceLines(source)
        let contents = sourceLines.map(\.content)
        var output: [(content: Substring, separator: Substring)] = []
        output.reserveCapacity(sourceLines.count)
        var nextTransformed = IndexSet()
        var changed = false
        var fence: (marker: Character, length: Int)?
        var index = 0
        while index < sourceLines.count {
            let entry = sourceLines[index]
            let line = entry.content
            let indent = line.prefix { $0 == " " }
            let trimmed = line.dropFirst(indent.count)
            if let open = Self.fenceOpening(trimmed) {
                if let current = fence {
                    if open.marker == current.marker, open.length >= current.length,
                       trimmed.dropFirst(open.length).allSatisfy(\.isWhitespace) {
                        fence = nil
                    }
                } else if indent.count <= 3 {
                    fence = open
                }
                if transformed.contains(index) { nextTransformed.insert(output.count) }
                output.append((line, entry.separator))
                index += 1
                continue
            }
            guard fence == nil, indent.count <= 3, let formula = Self.formula(startingAt: index, in: contents) else {
                if transformed.contains(index) { nextTransformed.insert(output.count) }
                output.append((line, entry.separator))
                index += 1
                continue
            }
            let ticks = String(repeating: "`", count: max(3, Self.longestTickRun(formula.text) + 1))
            let closingSeparator = sourceLines[formula.next - 1].separator
            nextTransformed.insert(output.count)
            output.append((Substring(ticks + "math"), "\n"))
            for formulaLine in MarkdownDocument.splitSourceLines(formula.text) {
                nextTransformed.insert(output.count)
                output.append((formulaLine.content, "\n"))
            }
            nextTransformed.insert(output.count)
            output.append((Substring(ticks), closingSeparator))
            changed = true
            index = formula.next
        }
        guard changed else { return (source, transformed) }
        var joined = ""
        joined.reserveCapacity(source.utf8.count)
        for part in output {
            joined += part.content
            joined += part.separator
        }
        return (joined, nextTransformed)
    }

    /// The formula that opens on `lines[start]`, and the line after it; nil when there is none.
    private static func formula(startingAt start: Int, in lines: [Substring]) -> (text: String, next: Int)? {
        let first = lines[start].drop { $0 == " " }
        let delimiters: (open: String, close: String)
        if first.hasPrefix("$$") {
            delimiters = ("$$", "$$")
        } else if first.hasPrefix("\\[") {
            delimiters = ("\\[", "\\]")
        } else {
            return nil
        }
        var body: [Substring] = []
        var rest = first.dropFirst(delimiters.open.count)
        var index = start
        while index < lines.count, index - start < maxLines {
            let line = trimmingTrailing(index == start ? rest : lines[index])
            if index > start, line.allSatisfy(\.isWhitespace) { return nil }
            // The closing mark ends the line. On the first line it has to follow the opening one.
            if line.hasSuffix(delimiters.close), !(index == start && line.count < delimiters.close.count) {
                body.append(line.dropLast(delimiters.close.count))
                let text = body.map { String($0) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : (text, index + 1)
            }
            body.append(line)
            index += 1
            rest = ""
        }
        return nil
    }

    /// A line opening or closing a code fence: three or more backticks or tildes.
    private static func fenceOpening(_ line: Substring) -> (marker: Character, length: Int)? {
        guard let marker = line.first, marker == "`" || marker == "~" else { return nil }
        let length = line.prefix { $0 == marker }.count
        return length >= 3 ? (marker, length) : nil
    }

    private static func trimmingTrailing(_ line: Substring) -> Substring {
        var line = line
        while let last = line.last, last.isWhitespace { line = line.dropLast() }
        return line
    }

    private static func longestTickRun(_ text: String) -> Int {
        var longest = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }
}
