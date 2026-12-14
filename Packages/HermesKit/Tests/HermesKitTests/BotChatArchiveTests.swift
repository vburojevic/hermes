import Foundation
import Testing
@testable import HermesKit

/// Archive and Start Fresh (`docs/bots-groups-skills.md` §1.5).
struct BotChatArchiveTests {
    /// A Hermes standing in for the archive edit and the title read.
    private actor FakeHermes {
        var edits: [Bool] = []
        var title: String?
        let archiveRefusal: (any Error)?
        let unarchiveRefusal: (any Error)?
        let retiresName: Bool
        let titleUnreadable: Bool

        init(title: String? = botChatTitle, retiresName: Bool = true, archiveRefusal: (any Error)? = nil,
             unarchiveRefusal: (any Error)? = nil, titleUnreadable: Bool = false) {
            self.title = title
            self.retiresName = retiresName
            self.archiveRefusal = archiveRefusal
            self.unarchiveRefusal = unarchiveRefusal
            self.titleUnreadable = titleUnreadable
        }

        func setArchived(_ archived: Bool) throws {
            if archived, let archiveRefusal { throw archiveRefusal }
            if !archived, let unarchiveRefusal { throw unarchiveRefusal }
            edits.append(archived)
            if archived, retiresName { title = nil }
        }

        func readTitle() throws -> String? {
            if titleUnreadable { throw BackendClient.Failure.http(500, nil) }
            return title
        }
    }

    private func archive(_ hermes: FakeHermes) -> BotChatArchive {
        BotChatArchive(setArchived: { try await hermes.setArchived($0) }, title: { try await hermes.readTitle() })
    }

    @Test func archivingRetiresTheBotChatName() async throws {
        let hermes = FakeHermes()
        try await archive(hermes).run()
        #expect(await hermes.edits == [true])
        #expect(await hermes.title == nil)
    }

    /// A Hermes before #139779 keeps the name, so the archived chat would come back as the Bot's
    /// chat: it's unarchived again and the person is told to update Hermes.
    @Test func aHermesThatKeepsTheNameGetsTheChatBack() async throws {
        let hermes = FakeHermes(retiresName: false)
        let error = await #expect(throws: BotChatArchive.Failure.self) { try await archive(hermes).run() }
        #expect(error == .keepsName(restored: true))
        #expect(await hermes.edits == [true, false])
        #expect(error?.localizedDescription.contains("Update Hermes") == true)
        #expect(error?.localizedDescription.contains("Nothing changed") == true)
    }

    @Test func aChatThatCannotBeRestoredSaysItStaysArchived() async throws {
        let hermes = FakeHermes(retiresName: false, unarchiveRefusal: BackendClient.Failure.http(503, "storage_unavailable"))
        let error = await #expect(throws: BotChatArchive.Failure.self) { try await archive(hermes).run() }
        #expect(error == .keepsName(restored: false))
        #expect(error?.localizedDescription.contains("Nothing changed") == false)
        #expect(error?.localizedDescription.contains("archived") == true)
    }

    /// The archive landed; a title read that fails doesn't undo it.
    @Test func anUnreadableTitleLeavesTheArchiveStanding() async throws {
        let hermes = FakeHermes(titleUnreadable: true)
        try await archive(hermes).run()
        #expect(await hermes.edits == [true])
    }

    @Test(arguments: [
        (BackendClient.Failure.http(409, "session_busy"), BotChatArchive.Failure.busy),
        (BackendClient.Failure.http(404, "not_found"), .notFound),
        (BackendClient.Failure.http(503, "storage_unavailable"), .storage),
        (BackendClient.Failure.http(503, "runtime_draining"), .storage),
        (BackendClient.Failure.http(503, nil), .storage),
    ])
    func refusalsReadAsWhatHappened(refusal: BackendClient.Failure, expected: BotChatArchive.Failure) async throws {
        let hermes = FakeHermes(archiveRefusal: refusal)
        let error = await #expect(throws: BotChatArchive.Failure.self) { try await archive(hermes).run() }
        #expect(error == expected)
        #expect(await hermes.edits.isEmpty)
    }

    @Test func anotherRefusalKeepsHermesWordsAndSaysNothingChanged() async throws {
        let hermes = FakeHermes(archiveRefusal: BackendClient.Failure.http(403, "permission_denied"))
        let error = await #expect(throws: BotChatArchive.Failure.self) { try await archive(hermes).run() }
        guard case .refused(let reason)? = error else {
            Issue.record("expected a refusal, got \(String(describing: error))")
            return
        }
        #expect(reason.hasSuffix("."))
        #expect(error?.localizedDescription.hasSuffix("Nothing changed, and this chat is still here.") == true)
    }

    @Test func everyMessageIsPlainCopy() {
        let failures: [BotChatArchive.Failure] = [
            .keepsName(restored: true), .keepsName(restored: false), .busy, .notFound, .storage, .refused("No."),
        ]
        for failure in failures {
            let text = failure.localizedDescription
            #expect(!text.contains("!"))
            #expect(!text.contains("\u{2014}"))
            #expect(text.hasSuffix("."))
        }
    }
}
