import Foundation

extension StringProtocol {
    /// Whether `needle` occurs in the text, compared byte for byte (UTF-8, no Unicode
    /// equivalence). For the ASCII markers the app looks for (`proc_`, ` ```widget`) that is the
    /// same answer as `contains`, which walks the text a character at a time: asked of a whole
    /// reply on every redraw while it streams, that added up on the main thread.
    public func containsBytes(_ needle: String) -> Bool {
        let pattern = Array(needle.utf8)
        guard !pattern.isEmpty else { return true }
        let found = utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            guard bytes.count >= pattern.count, let base = bytes.baseAddress else { return false }
            return pattern.withUnsafeBufferPointer { memmem(base, bytes.count, $0.baseAddress, pattern.count) != nil }
        }
        return found ?? contains(needle)
    }

    /// How many times `needle` occurs, without overlaps, byte for byte (see `containsBytes`).
    public func countBytes(_ needle: String) -> Int {
        let pattern = Array(needle.utf8)
        guard !pattern.isEmpty else { return 0 }
        let counted = utf8.withContiguousStorageIfAvailable { bytes -> Int in
            guard let base = bytes.baseAddress else { return 0 }
            return pattern.withUnsafeBufferPointer { pattern -> Int in
                var count = 0
                var start = 0
                while start + pattern.count <= bytes.count,
                      let hit = memmem(base + start, bytes.count - start, pattern.baseAddress, pattern.count) {
                    count += 1
                    start = UnsafeRawPointer(base).distance(to: hit) + pattern.count
                }
                return count
            }
        }
        return counted ?? components(separatedBy: needle).count - 1
    }
}

extension String {
    /// `trimmingCharacters(in: .whitespacesAndNewlines)`, read from both ends byte by byte, and
    /// the text itself when its ends aren't blank, as a streaming reply's almost never are.
    public func trimmedWhitespaceAndNewlines() -> String {
        trimmed(newlines: true) ?? trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `trimmingCharacters(in: .whitespaces)` (spaces and tabs, not line breaks), as above.
    public func trimmedWhitespace() -> String {
        trimmed(newlines: false) ?? trimmingCharacters(in: .whitespaces)
    }

    /// The text without the ASCII blanks at its ends, the same bytes Foundation keeps; nil when
    /// an end past them is a Unicode space, which Foundation trims too.
    private func trimmed(newlines: Bool) -> String? {
        let result = utf8.withContiguousStorageIfAvailable { bytes -> String? in
            func isBlank(_ byte: UInt8) -> Bool {
                byte == 0x20 || byte == 0x09 || (newlines && (0x0A...0x0D).contains(byte))
            }
            var start = 0
            var end = bytes.count
            while start < end, isBlank(bytes[start]) { start += 1 }
            guard start < end else { return "" }
            while isBlank(bytes[end - 1]) { end -= 1 }
            if bytes[start] >= 0x80 || bytes[end - 1] >= 0x80 {
                let set: CharacterSet = newlines ? .whitespacesAndNewlines : .whitespaces
                var last = end - 1
                while last > start, bytes[last] & 0xC0 == 0x80 { last -= 1 }
                for at in [start, last] where bytes[at] >= 0x80 {
                    var decoder = UTF8()
                    var input = UnsafeBufferPointer(rebasing: bytes[at..<end]).makeIterator()
                    guard case .scalarValue(let scalar) = decoder.decode(&input) else { return nil }
                    if set.contains(scalar) { return nil }
                }
            }
            if start == 0, end == bytes.count { return self }
            return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
        }
        return result ?? nil
    }

    /// Whether `needle` occurs in the bytes from `offset` on (see `containsBytes`).
    func containsBytes(_ needle: String, from offset: Int) -> Bool {
        let pattern = Array(needle.utf8)
        let found = utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            let start = min(max(0, offset), bytes.count)
            guard bytes.count - start >= pattern.count, let base = bytes.baseAddress else { return false }
            return pattern.withUnsafeBufferPointer { memmem(base + start, bytes.count - start, $0.baseAddress, pattern.count) != nil }
        }
        return found ?? containsBytes(needle)
    }
}
