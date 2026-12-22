import Foundation

/// What goes with the next message, counted for the one chip that stands in for its rows where the
/// composer has no height for them: a turned phone with the keyboard up (`docs/composer.md` §1).
public struct ComposerCargo: Hashable, Sendable {
    public enum Kind: CaseIterable, Hashable, Sendable {
        case pictures, files, skills, quotes

        public var symbol: String {
            switch self {
            case .pictures: "photo"
            case .files: "doc"
            case .skills: "book.closed"
            case .quotes: "quote.opening"
            }
        }
    }

    public struct Part: Hashable, Sendable, Identifiable {
        public let kind: Kind
        public let count: Int
        public var id: Kind { kind }
    }

    /// Only what there is, in the order the rows have.
    public let parts: [Part]

    public var isEmpty: Bool { parts.isEmpty }

    public init(pictures: Int, files: Int, skills: Int, quotes: Int) {
        let counts: [Kind: Int] = [.pictures: pictures, .files: files, .skills: skills, .quotes: quotes]
        parts = Kind.allCases.compactMap { kind in
            guard let count = counts[kind], count > 0 else { return nil }
            return Part(kind: kind, count: count)
        }
    }
}

/// The line above the field that says what Send does, as short as a chip needs it: the part before
/// the first " · ". VoiceOver still reads the whole line.
public enum ComposerStripText {
    public static func short(_ line: String) -> String {
        guard let end = line.range(of: " · ") else { return line }
        let head = line[..<end.lowerBound].trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? line : head
    }
}
