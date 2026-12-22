import Foundation

/// Files read off the main thread before the app asks for them (a gateway's kept queues at
/// launch), handed out once each, by path.
///
/// A path written in this run is never answered from a read: the read may have started before
/// the write, or landed before a queued write did, so the write is the newer copy. Such a path
/// falls back to the app's own read.
public struct PreloadedReads<Value> {
    private var values: [String: Value] = [:]
    private var written: Set<String> = []

    public init() {}

    /// Takes a read in, leaving out the paths written in this run.
    public mutating func offer(_ read: [String: Value]) {
        for (path, value) in read where !written.contains(path) {
            values[path] = value
        }
    }

    /// The read of `path`, once: a second ask finds nothing and reads the disk.
    public mutating func take(_ path: String) -> Value? {
        values.removeValue(forKey: path)
    }

    /// `path` was written: what was read of it is out of date from now on.
    public mutating func wrote(_ path: String) {
        written.insert(path)
        values[path] = nil
    }

    /// Lets go of reads nobody asked for.
    public mutating func drop(_ paths: some Sequence<String>) {
        for path in paths { values[path] = nil }
    }

    public var isEmpty: Bool { values.isEmpty }
}

/// The folder a chat's queue or outbox is kept in, under Application Support: the key with
/// anything but letters, digits, `-` and `_` turned into `_`, so a key never reaches another
/// folder.
public enum StoredQueueFolder {
    public static func path(for key: String, in root: String) -> String {
        let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return "\(root)/\(safe)"
    }
}
