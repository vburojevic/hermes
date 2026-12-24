import Foundation
import Testing
@testable import HermesKit

/// The calls the device keeps and their lines' files (`docs/voice.md` §4.3d).
struct CallRecordStoreTests {
    private struct Call: StoredCall, Equatable {
        var id = UUID()
        var session: String?
        var chat: String?
        var endedAt = CallRecordStoreTests.now
        var summary: String?
        var lines: [CallLine]?
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let key = "calls"

    /// A folder and settings of the test's own, gone when it ends.
    private final class Device {
        let root = FileManager.default.temporaryDirectory.appending(path: "call-records-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suite = "call-records-\(UUID().uuidString)"
        let defaults: UserDefaults
        var folder: URL { root.appending(path: "CallTranscripts", directoryHint: .isDirectory) }

        init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

        /// The store as a launch of the app opens it, with nothing read yet.
        func open(now: Date = CallRecordStoreTests.now) -> CallRecordStore<Call> {
            CallRecordStore(key: CallRecordStoreTests.key, defaults: defaults, files: CallLinesStore(folder: folder), now: now)
        }

        /// The list as it was saved, lines still in it.
        func setList(_ calls: [Call]) throws {
            defaults.set(try JSONEncoder().encode(calls), forKey: CallRecordStoreTests.key)
        }

        func list() throws -> [Call] {
            try JSONDecoder().decode([Call].self, from: #require(defaults.data(forKey: CallRecordStoreTests.key)))
        }

        func write(_ data: Data, named name: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: name))
        }

        var files: Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private static func said(_ text: String) -> [CallLine] {
        [CallLine(id: "1", isUser: true, text: text, offset: 1), CallLine(id: "2", isUser: false, text: "Sure.", offset: 3)]
    }

    private static func names(_ calls: Call...) -> Set<String> { Set(calls.map { "\($0.id.uuidString).json" }) }

    // MARK: Lines in files

    @Test func linesGoToAFilePerCallAndComeBackAfterARelaunch() throws {
        let device = try Device()
        let first = Call(session: "a", lines: Self.said("Book a table"))
        let second = Call(session: "b", lines: Self.said("Call the garage"))
        var store = device.open()
        store.save(first, now: Self.now)
        store.save(second, now: Self.now)

        #expect(device.files == Self.names(first, second))
        #expect(try device.list().allSatisfy { $0.lines == nil })
        #expect(String(decoding: try #require(device.defaults.data(forKey: Self.key)), as: UTF8.self).contains("table") == false)

        let reopened = device.open()
        #expect(reopened.calls.allSatisfy { $0.lines == nil })
        #expect(reopened.calls.map(reopened.withLines) == [first, second])
    }

    @Test func openingTheListReadsNoLines() throws {
        let device = try Device()
        let call = Call(session: "a", lines: Self.said("Book a table"))
        var store = device.open()
        store.save(call, now: Self.now)

        let reopened = device.open()
        // Written after the list was opened: only a store that hadn't read the file finds this.
        try device.write(JSONEncoder().encode(Self.said("Changed since")), named: "\(call.id.uuidString).json")
        #expect(reopened.withLines(reopened.calls[0]).lines == Self.said("Changed since"))
    }

    @Test func savingACallWithoutItsLinesKeepsThem() throws {
        let device = try Device()
        var store = device.open()
        store.save(Call(session: nil, lines: Self.said("Book a table")), now: Self.now)

        var filed = store.calls[0]
        filed.session = "a"
        filed.summary = "Booked a table."
        store.save(filed, now: Self.now)

        let reopened = device.open()
        #expect(reopened.calls == [filed])
        #expect(reopened.withLines(filed).lines == Self.said("Book a table"))
    }

    @Test func aCallWithNoLinesHasNoFile() throws {
        let device = try Device()
        var store = device.open()
        store.save(Call(session: "a", lines: []), now: Self.now)
        store.save(Call(session: "a", lines: nil), now: Self.now)
        #expect(device.files.isEmpty)
        #expect(store.calls.map(store.withLines).allSatisfy { $0.lines == nil })
    }

    @Test func theFolderIsPrivateAndStaysOutOfBackups() throws {
        let device = try Device()
        var store = device.open()
        store.save(Call(session: "a", lines: Self.said("Book a table")), now: Self.now)
        #expect(try device.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: device.folder.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func linesThatCantBeWrittenStayInTheListUntilTheyCan() throws {
        let device = try Device()
        // A file where the folder should go.
        try FileManager.default.createDirectory(at: device.root, withIntermediateDirectories: true)
        try Data().write(to: device.folder)
        let call = Call(session: "a", lines: Self.said("Book a table"))
        var store = device.open()
        store.save(call, now: Self.now)
        #expect(try device.list() == [call])
        #expect(store.withLines(store.calls[0]) == call)

        try FileManager.default.removeItem(at: device.folder)
        let reopened = device.open()
        #expect(try device.list().allSatisfy { $0.lines == nil })
        #expect(device.files == Self.names(call))
        #expect(reopened.withLines(reopened.calls[0]) == call)
    }

    // MARK: Lists from before the files

    @Test func linesInAnOlderListMoveToFiles() throws {
        let device = try Device()
        let running = CallLine(id: "2", isUser: false, text: "", offset: 3, work: CallWork(
            title: "Searching the web", symbol: "globe", steps: 1, duration: 0, isRunning: true,
            runningSince: Self.now.addingTimeInterval(-10), doneTitle: "Searched the web"))
        let kept = Call(session: "a", lines: [running])
        let expired = Call(session: "a", endedAt: Self.now.addingTimeInterval(-31 * 86_400), lines: Self.said("Long ago"))
        let wordless = Call(session: "b")
        try device.setList([expired, kept, wordless])

        let store = device.open()
        #expect(store.calls.map(\.id) == [kept.id, wordless.id])
        #expect(try device.list().allSatisfy { $0.lines == nil })
        #expect(device.files == Self.names(kept))
        // A step that still ran when the call was saved is settled at the call's end.
        #expect(store.withLines(store.calls[0]).lines == CallTranscript.settled([running], at: kept.endedAt))
        #expect(store.withLines(store.calls[0]).lines?.first?.work?.isRunning == false)
    }

    @Test func aListThatCantBeReadLeavesTheFilesAlone() throws {
        let device = try Device()
        try device.write(Data("[]".utf8), named: "\(UUID().uuidString).json")
        _ = device.open()
        #expect(device.files.count == 1)
        device.defaults.set(Data("not a list".utf8), forKey: Self.key)
        _ = device.open()
        #expect(device.files.count == 1)
    }

    // MARK: 30 days, 200 calls

    @Test func callsPastThirtyDaysGoOnLoad() throws {
        let device = try Device()
        let old = Call(session: "a", lines: Self.said("Old"))
        let new = Call(session: "a", endedAt: Self.now.addingTimeInterval(86_400), lines: Self.said("New"))
        var store = device.open()
        store.save(old, now: Self.now)
        store.save(new, now: Self.now)

        #expect(device.open(now: Self.now.addingTimeInterval(30 * 86_400 - 1)).calls.count == 2)
        let later = device.open(now: Self.now.addingTimeInterval(30 * 86_400))
        #expect(later.calls.map(\.id) == [new.id])
        #expect(try device.list().map(\.id) == [new.id])
        #expect(device.files == Self.names(new))
    }

    @Test func callsPastThirtyDaysGoOnSave() throws {
        let device = try Device()
        let old = Call(session: "a", lines: Self.said("Old"))
        var store = device.open()
        store.save(old, now: Self.now)
        let later = Self.now.addingTimeInterval(31 * 86_400)
        let new = Call(session: "b", endedAt: later, lines: Self.said("New"))
        store.save(new, now: later)
        #expect(store.calls.map(\.id) == [new.id])
        #expect(try device.list().map(\.id) == [new.id])
        #expect(device.files == Self.names(new))
        #expect(store.withLines(Call(id: old.id)).lines == nil)
    }

    @Test func onlyTheLast200CallsStayOnLoadAndOnSave() throws {
        let device = try Device()
        let calls = (0..<203).map { Call(session: "a", lines: Self.said("Call \($0)")) }
        try device.setList(calls)
        var store = device.open()
        #expect(store.calls.map(\.id) == calls.suffix(200).map(\.id))
        #expect(device.files == Set(calls.suffix(200).map { "\($0.id.uuidString).json" }))

        let next = Call(session: "a", lines: Self.said("One more"))
        store.save(next, now: Self.now)
        #expect(store.calls.map(\.id) == calls.suffix(199).map(\.id) + [next.id])
        #expect(try device.list().count == 200)
        #expect(device.files.count == 200)
        #expect(!device.files.contains("\(calls[3].id.uuidString).json"))
    }

    @Test func filesNoCallGoesWithAreDeletedOnLoad() throws {
        let device = try Device()
        let call = Call(session: "a", lines: Self.said("Book a table"))
        var store = device.open()
        store.save(call, now: Self.now)
        try device.write(Data("[]".utf8), named: "\(UUID().uuidString).json")
        try device.write(Data(), named: "notes.txt")

        _ = device.open()
        #expect(device.files == Self.names(call).union(["notes.txt"]))
    }

    // MARK: A deleted chat

    @Test func aDeletedChatTakesItsCallsAndTheirLinesWithIt() throws {
        let device = try Device()
        let bySession = Call(session: "a", lines: Self.said("First"))
        let beforeCompression = Call(session: "a-2", chat: "a", lines: Self.said("Second"))
        let other = Call(session: "b", chat: "b", lines: Self.said("Other"))
        let unfiled = Call(session: nil, lines: Self.said("Unfiled"))
        var store = device.open()
        for call in [bySession, beforeCompression, other, unfiled] { store.save(call, now: Self.now) }

        store.remove(chats: ["a", "a-3"])
        #expect(store.calls.map(\.id) == [other.id, unfiled.id])
        #expect(try device.list().map(\.id) == [other.id, unfiled.id])
        #expect(device.files == Self.names(other, unfiled))
        #expect(store.withLines(Call(id: bySession.id)).lines == nil)

        let reopened = device.open()
        #expect(reopened.calls.map(reopened.withLines) == [other, unfiled])
    }

    @Test func aCallFromAChatWithNoIdIsRemovedByItsOwn() throws {
        let device = try Device()
        let unfiled = Call(session: nil, lines: Self.said("Unfiled"))
        let other = Call(session: nil, lines: Self.said("Other"))
        var store = device.open()
        store.save(unfiled, now: Self.now)
        store.save(other, now: Self.now)
        store.remove(calls: [unfiled.id])
        #expect(store.calls.map(\.id) == [other.id])
        #expect(device.files == Self.names(other))
    }

    @Test func aChatDeletedWhileItWaitsAfterARelaunchTakesItsCallsWithIt() throws {
        let device = try Device()
        // One ended before the chat's first message, one while that message waited.
        let before = Call(lines: Self.said("Before"))
        let during = Call(chat: "waiting-1", lines: Self.said("During"))
        let other = Call(chat: "waiting-2", lines: Self.said("Other"))
        var store = device.open()
        for call in [before, during, other] { store.save(call, now: Self.now) }
        store.keep(calls: [before.id], under: "waiting-1")

        var reopened = device.open()
        #expect(reopened.calls.map(\.chat) == ["waiting-1", "waiting-1", "waiting-2"])
        #expect(reopened.calls.allSatisfy { $0.session == nil })
        reopened.remove(chats: ["waiting-1"])
        #expect(try device.list().map(\.id) == [other.id])
        #expect(device.files == Self.names(other))
    }

    @Test func callsFromAChatThatWaitedAreFiledOnceHermesMakesIt() throws {
        let device = try Device()
        let earlier = Call(chat: "waiting-1", lines: Self.said("Before the relaunch"))
        let other = Call(chat: "waiting-2", lines: Self.said("Other"))
        var store = device.open()
        store.save(earlier, now: Self.now)
        store.save(other, now: Self.now)

        var reopened = device.open()
        reopened.file(calls: [], under: "waiting-1", in: "a")
        #expect(reopened.calls.map(\.session) == ["a", nil])
        // The message never left, so another relaunch has Hermes make the chat again.
        reopened = device.open()
        reopened.file(calls: [], under: "waiting-1", in: "b")
        #expect(reopened.calls.map(\.session) == ["b", nil])
        #expect(reopened.withLines(reopened.calls[0]).lines == Self.said("Before the relaunch"))
        reopened.remove(chats: ["b"])
        #expect(try device.list().map(\.id) == [other.id])
        #expect(device.files == Self.names(other))
    }

    @Test func callsFromAChatThatNeverWaitedAreFiledByTheirOwnIds() throws {
        let device = try Device()
        let mine = Call(lines: Self.said("Mine"))
        let other = Call(lines: Self.said("Other"))
        var store = device.open()
        store.save(mine, now: Self.now)
        store.save(other, now: Self.now)
        store.file(calls: [mine.id], under: nil, in: "a")
        #expect(try device.list().map(\.session) == ["a", nil])
        #expect(try device.list().map(\.chat) == ["a", nil])
        #expect(device.files == Self.names(mine, other))
    }

    @Test func removingTheLastCallLeavesNothing() throws {
        let device = try Device()
        var store = device.open()
        store.save(Call(session: "a", lines: Self.said("Book a table")), now: Self.now)
        store.remove(chats: ["a"])
        #expect(try device.list().isEmpty)
        #expect(device.files.isEmpty)
        #expect(device.open().calls.isEmpty)
    }
}
