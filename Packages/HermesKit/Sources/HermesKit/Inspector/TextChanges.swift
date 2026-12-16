import Foundation

/// What an edit changed in a file (docs/inspector.md §4): the lines the editor tints and the count
/// the status line gives. Worked out with a line diff, which on a long file takes long enough to
/// work out off the main thread.
public struct TextChanges: Sendable, Equatable {
    /// 1-based lines in the new text that aren't in the old one.
    public let lines: Set<Int>
    /// Lines changed: the larger of lines added and lines removed.
    public let count: Int

    public static let none = TextChanges(lines: [], count: 0)

    public init(lines: Set<Int>, count: Int) {
        self.lines = lines
        self.count = count
    }

    /// The changes from `old` to `new`.
    public static func between(_ old: String, _ new: String) -> TextChanges {
        guard old != new else { return .none }
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let difference = b.difference(from: a)
        var lines = Set<Int>()
        for change in difference.insertions {
            if case .insert(let offset, _, _) = change { lines.insert(offset + 1) }
        }
        return TextChanges(lines: lines, count: max(difference.insertions.count, difference.removals.count))
    }

    /// The same, off the caller's actor.
    @concurrent
    public static func working(from old: String, to new: String) async -> TextChanges {
        between(old, new)
    }
}
