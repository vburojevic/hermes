import Foundation

/// A call that ended, as the device keeps it (the app's `CallRecord`): its facts in one list, its
/// lines in a file of their own (`docs/voice.md` §4.3d).
public protocol StoredCall: Codable, Identifiable where ID == UUID {
    /// The session the call was made in, as it was called when the call ended.
    var session: String? { get set }
    /// The chat's lasting key, which compression doesn't change; for a call from a chat whose first
    /// message waited for the gateway, the key that chat had on the device (`WaitingChat.key`).
    var chat: String? { get set }
    var endedAt: Date { get }
    var lines: [CallLine]? { get set }
}

/// What was said in each call, one `<id>.json` per call in a folder only this device has: written
/// when the call ends, read when its chat shows it, deleted with it.
public final class CallLinesStore {
    private let folder: URL
    /// The lines read or written since launch; empty for a call that has none.
    private var known: [UUID: [CallLine]] = [:]

    public init(folder: URL) {
        self.folder = folder
    }

    /// The call's lines, read from its file the first time; nil when it has none.
    public func lines(for id: UUID) -> [CallLine]? {
        if let lines = known[id] { return lines.isEmpty ? nil : lines }
        do {
            let data = try Data(contentsOf: file(for: id))
            known[id] = (try? JSONDecoder().decode([CallLine].self, from: data)) ?? []
        } catch CocoaError.fileReadNoSuchFile {
            known[id] = []
        } catch {
            // Locked away until the device is first unlocked, say: asked for again next time.
            return nil
        }
        return known[id].flatMap { $0.isEmpty ? nil : $0 }
    }

    func write(_ lines: [CallLine], for id: UUID) throws {
        let data = try JSONEncoder().encode(lines)
        try prepareFolder()
        try data.write(to: file(for: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        known[id] = lines
    }

    /// Deletes the lines of every call but these, files no call goes with any more included.
    func keepOnly(_ ids: Set<UUID>) {
        known = known.filter { ids.contains($0.key) }
        let names = Set(ids.map(Self.name(for:)))
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" && !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The folder is the person's alone and stays out of backups: what was said is kept on the
    /// device that made the call.
    private func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func file(for id: UUID) -> URL {
        folder.appending(path: Self.name(for: id), directoryHint: .notDirectory)
    }

    private static func name(for id: UUID) -> String { "\(id.uuidString).json" }
}

/// The calls this device keeps: the last 200, for 30 days, and never longer than their chat.
public struct CallRecordStore<Call: StoredCall> {
    public static var lifetime: TimeInterval { 30 * 86_400 }
    public static var limit: Int { 200 }

    /// Without their lines, which `withLines` puts back. A call whose lines couldn't be written to
    /// their file still carries them, and they're tried again with the next change.
    public private(set) var calls: [Call] = []
    private let files: CallLinesStore
    private let defaults: UserDefaults
    private let key: String

    /// Reads the calls kept, drops the ones past their time and moves lines still kept in the list
    /// (as versions before the files did) to files of their own.
    public init(key: String, defaults: UserDefaults, files: CallLinesStore, now: Date = .now) {
        self.key = key
        self.defaults = defaults
        self.files = files
        // A list that isn't there or can't be read says nothing about which files to keep.
        guard let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([Call].self, from: data) else { return }
        calls = Self.kept(saved, now: now)
        if calls.count != saved.count || calls.contains(where: { $0.lines != nil }) {
            persist()
        } else {
            files.keepOnly(Set(calls.map(\.id)))
        }
    }

    public func withLines(_ call: Call) -> Call {
        guard call.lines == nil else { return call }
        var call = call
        call.lines = files.lines(for: call.id)
        return call
    }

    /// Adds the call or replaces it. Without `lines` it leaves the ones it has as they are.
    public mutating func save(_ call: Call, now: Date = .now) {
        calls.removeAll { $0.id == call.id }
        calls.append(call)
        calls = Self.kept(calls, now: now)
        persist()
    }

    /// The chat these calls were made in waits for the gateway: they're known by its key on the
    /// device, which a relaunch keeps.
    public mutating func keep(calls ids: Set<UUID>, under key: String) {
        change { call in
            guard ids.contains(call.id) else { return false }
            call.chat = key
            return true
        }
    }

    /// Hermes made the chat these calls and the ones kept under `key` were made in. They keep the
    /// key: a chat whose message never left is made again after a relaunch, under another id.
    public mutating func file(calls ids: Set<UUID>, under key: String?, in session: String) {
        change { call in
            guard ids.contains(call.id) || (key != nil && call.chat == key) else { return false }
            call.session = session
            call.chat = key ?? session
            return true
        }
    }

    private mutating func change(_ edit: (inout Call) -> Bool) {
        var changed = false
        for index in calls.indices where edit(&calls[index]) { changed = true }
        if changed { persist() }
    }

    /// Deletes the calls made in a chat that was deleted, whichever of these ids or keys it was
    /// known by.
    public mutating func remove(chats ids: Set<String>) {
        remove { call in [call.session, call.chat].contains { $0.map(ids.contains) ?? false } }
    }

    public mutating func remove(calls ids: Set<UUID>) {
        remove { ids.contains($0.id) }
    }

    private mutating func remove(where isGone: (Call) -> Bool) {
        let left = calls.filter { !isGone($0) }
        guard left.count != calls.count else { return }
        calls = left
        persist()
    }

    private static func kept(_ calls: [Call], now: Date) -> [Call] {
        let cutoff = now.addingTimeInterval(-lifetime)
        return Array(calls.filter { $0.endedAt > cutoff }.suffix(limit))
    }

    /// Lines go to their files before the list lets go of them, and files go only after the list
    /// has: stopped halfway, no call that's kept loses its lines.
    private mutating func persist() {
        for index in calls.indices {
            guard let lines = calls[index].lines else { continue }
            // Settled here too, for a call an older version saved while a step still ran.
            let settled = CallTranscript.settled(lines, at: calls[index].endedAt)
            if settled.isEmpty || (try? files.write(settled, for: calls[index].id)) != nil {
                calls[index].lines = nil
            }
        }
        guard let data = try? JSONEncoder().encode(calls) else { return }
        defaults.set(data, forKey: key)
        files.keepOnly(Set(calls.map(\.id)))
    }
}
