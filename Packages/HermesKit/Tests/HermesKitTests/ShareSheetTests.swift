import Foundation
@testable import HermesPush
import Testing

@Suite("Share sheet")
struct ShareSheetTests {

    // MARK: - ShareLink

    @Test func shareLinkRoundTripsWithAcceptedSchemes() {
        let id = UUID()
        let url = ShareLink(id: id).url(scheme: "hermesapp")
        #expect(url.absoluteString == "hermesapp://share?id=\(id.uuidString)")

        let parsed = ShareLink(url: url, acceptedSchemes: ["hermesapp", "hermesapp-dev"])
        #expect(parsed == ShareLink(id: id))

        let devURL = ShareLink(id: id).url(scheme: "hermesapp-dev")
        #expect(ShareLink(url: devURL, acceptedSchemes: ["hermesapp", "hermesapp-dev"]) == ShareLink(id: id))
    }

    @Test func shareLinkRejectsUntrustedOrMalformedURLs() {
        let schemes: Set<String> = ["hermesapp", "hermesapp-dev"]
        let id = UUID().uuidString

        let rejected = [
            "https://share?id=\(id)",
            "hermesapp://chat?id=\(id)",
            "hermesapp://share",
            "hermesapp://share?id=not-a-uuid",
            "otherapp://share?id=\(id)",
        ]
        for raw in rejected {
            let url = URL(string: raw)!
            #expect(ShareLink(url: url, acceptedSchemes: schemes) == nil, "Expected \(raw) to be rejected")
        }
    }

    @Test func shareLinkIgnoresExtraQueryItems() {
        let id = UUID()
        let url = URL(string: "hermesapp://share?id=\(id.uuidString)&text=injected&path=/etc/passwd")!
        #expect(ShareLink(url: url, acceptedSchemes: ["hermesapp"]) == ShareLink(id: id))
    }

    // MARK: - ShareCatalog

    private func sampleCatalog() -> ShareCatalog {
        let gwA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let gwB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        return ShareCatalog(
            destinations: [
                ShareDestination(
                    gatewayID: gwB, gatewayName: "Work", installationID: "inst-b",
                    kind: .bot(profile: "zoe", sessionID: "sess-zoe"),
                    title: "Zoe", botHandle: "zoe", updatedAt: now,
                    supportsImages: true, supportsBinaryFiles: true, isPrimaryBot: true
                ),
                ShareDestination(
                    gatewayID: gwA, gatewayName: "Home", installationID: "inst-a",
                    kind: .bot(profile: "ada", sessionID: "sess-ada"),
                    title: "Ada", botHandle: "ada", updatedAt: now,
                    supportsImages: true, supportsBinaryFiles: false, isPrimaryBot: true
                ),
                ShareDestination(
                    gatewayID: gwA, gatewayName: "Home", installationID: "inst-a",
                    kind: .bot(profile: "max", sessionID: "sess-max"),
                    title: "Max", botHandle: "max", updatedAt: now,
                    supportsImages: false, supportsBinaryFiles: false, isPrimaryBot: false
                ),
                ShareDestination(
                    gatewayID: gwA, gatewayName: "Home", installationID: "inst-a",
                    kind: .chat(sessionKey: "chat-old"),
                    title: "Old chat", updatedAt: now.addingTimeInterval(-3600),
                    supportsImages: true, supportsBinaryFiles: true
                ),
                ShareDestination(
                    gatewayID: gwA, gatewayName: "Home", installationID: "inst-a",
                    kind: .chat(sessionKey: "chat-new"),
                    title: "New chat", updatedAt: now.addingTimeInterval(-60),
                    supportsImages: true, supportsBinaryFiles: false
                ),
            ],
            preferredGatewayID: gwA
        )
    }

    @Test func catalogOrdersBotsFirstWithPreferredGatewayAndPrimaryBot() {
        let catalog = sampleCatalog()
        let bots = catalog.bots()
        #expect(bots.map(\.title) == ["Ada", "Max", "Zoe"])

        let chats = catalog.recentChats()
        #expect(chats.map(\.title) == ["New chat", "Old chat"])
        #expect(catalog.hasMultipleGateways == true)
    }

    @Test func catalogFiltersDestinationsByContentCompatibility() {
        let catalog = sampleCatalog()

        let imageBots = catalog.bots(for: ShareContentRequirements(hasImages: true))
        #expect(imageBots.map(\.title) == ["Ada", "Zoe"])

        let binaryBots = catalog.bots(for: ShareContentRequirements(hasBinaryFiles: true))
        #expect(binaryBots.map(\.title) == ["Zoe"])

        let binaryChats = catalog.recentChats(for: ShareContentRequirements(hasBinaryFiles: true))
        #expect(binaryChats.map(\.title) == ["Old chat"])
    }

    @Test func catalogMatchesSendMessageIntentOrFallsBack() {
        let catalog = sampleCatalog()

        // Matches `<installationID>/<botHandle>` from NotificationService donations.
        let byCustomID = catalog.defaultDestination(intentCustomIdentifier: "inst-b/zoe")
        #expect(byCustomID?.title == "Zoe")

        // Matches conversationIdentifier against sessionID / sessionKey.
        let byConversation = catalog.defaultDestination(conversationIdentifier: "chat-old")
        #expect(byConversation?.title == "Old chat")

        // Falls back to first compatible destination when the intent's Bot can't take binary files.
        let incompatibleIntent = catalog.defaultDestination(
            for: ShareContentRequirements(hasBinaryFiles: true),
            intentCustomIdentifier: "inst-a/ada"
        )
        #expect(incompatibleIntent?.title == "Zoe")
    }

    // MARK: - ShareMessageComposer

    @Test func composerCombinesNoteTextAndDeduplicatedURLs() {
        let body = ShareMessageComposer.compose(
            note: "  Take a look at this  ",
            sharedText: "Quoted excerpt",
            sharedURLs: ["https://example.com/a", "https://example.com/a", "https://example.com/b"]
        )
        #expect(body == "Take a look at this\n\nQuoted excerpt\n\nhttps://example.com/a\n\nhttps://example.com/b")

        // Avoids repeating a URL already inside the shared text.
        let deduped = ShareMessageComposer.compose(
            note: "",
            sharedText: "See https://example.com/a for details",
            sharedURLs: ["https://example.com/a"]
        )
        #expect(deduped == "See https://example.com/a for details")
    }

    @Test func composerClassifiesTextAndBinaryFiles() {
        #expect(ShareMessageComposer.isBinaryFile(filename: "notes.md") == false)
        #expect(ShareMessageComposer.isBinaryFile(filename: "report.pdf") == false)
        #expect(ShareMessageComposer.isBinaryFile(filename: "archive.zip") == true)
        #expect(ShareMessageComposer.isBinaryFile(filename: "data.bin", dataSample: Data([0x00, 0x01, 0x02])) == true)
        #expect(ShareMessageComposer.isBinaryFile(filename: "README", dataSample: Data("hello world\n".utf8)) == false)
    }

    // MARK: - ShareStore

    @Test func folderBackedCatalogAndInboxAreSharedBetweenStoreInstances() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "hermes-mac-share-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = ShareStore(directory: directory)
        let extensionStore = ShareStore(directory: directory)
        let catalog = sampleCatalog()
        app.saveCatalog(catalog)
        let destination = try #require(extensionStore.catalog().defaultDestination())
        #expect(destination == catalog.defaultDestination())

        let share = StagedShare(destination: destination, sharedText: "Shared from another Mac app")
        #expect(extensionStore.stage(share))
        #expect(app.pendingShares().map(\.id) == [share.id])
        #expect(app.load(id: share.id)?.composedText == share.composedText)
        app.remove(id: share.id)
        #expect(extensionStore.pendingShares().isEmpty)
    }

    @Test func storePersistsCatalogStagesSharesAndRejectsPathTraversal() throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "hermes-share-test-\(UUID().uuidString)")
        let suiteName = "hermes.share.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = ShareStore(defaults: defaults, directory: tempDir)
        let catalog = sampleCatalog()
        store.saveCatalog(catalog)
        #expect(store.catalog() == catalog)

        let destination = try #require(catalog.bots().first)
        let shareID = UUID()
        let dir = try #require(store.stagingDirectory(for: shareID))
        let fileURL = dir.appending(path: "photo.jpg")
        try Data("fake-jpeg".utf8).write(to: fileURL)

        let goodAttachment = StagedShareAttachment(
            kind: .image, filename: "photo.jpg", relativePath: "photo.jpg", byteCount: 9
        )
        let badAttachment = StagedShareAttachment(
            kind: .file, filename: "passwd", relativePath: "../../etc/passwd", byteCount: 10
        )

        #expect(store.attachmentURL(for: goodAttachment, shareID: shareID)?.lastPathComponent == "photo.jpg")
        #expect(store.attachmentURL(for: badAttachment, shareID: shareID) == nil)

        let share = StagedShare(
            id: shareID,
            destination: destination,
            note: "Please summarize",
            sharedURLs: ["https://example.com"],
            attachments: [goodAttachment]
        )
        #expect(store.stage(share) == true)
        #expect(store.load(id: shareID) == share)
        #expect(store.pendingShares().map(\.id) == [shareID])

        // Pruning drops shares older than 7 days.
        let future = share.createdAt.addingTimeInterval(8 * 24 * 60 * 60)
        #expect(store.pendingShares(now: future).isEmpty)
        #expect(store.load(id: shareID) == nil)
    }
}
