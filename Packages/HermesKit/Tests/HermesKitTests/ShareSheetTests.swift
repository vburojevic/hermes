import Foundation
import HermesPush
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

    @Test func folderBackedStoreSharesCatalogLastPickAndSharesBetweenInstances() throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "hermes-share-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // The Mac app and its Share extension share only the folder, never a defaults suite.
        let app = ShareStore(directory: tempDir)
        let shareExtension = ShareStore(directory: tempDir)
        #expect(shareExtension.catalog().isEmpty)
        #expect(shareExtension.lastPickedDestinationID == nil)

        let catalog = sampleCatalog()
        app.saveCatalog(catalog)
        #expect(shareExtension.catalog() == catalog)

        let destination = try #require(catalog.bots().first)
        shareExtension.lastPickedDestinationID = destination.id
        #expect(app.lastPickedDestinationID == destination.id)

        let share = StagedShare(destination: destination, note: "From Finder", sharedURLs: ["https://example.com"])
        #expect(shareExtension.stage(share))
        // The catalog and last-pick files sit beside the shares and are never read as one.
        #expect(app.pendingShares().map(\.id) == [share.id])
        #expect(app.load(id: share.id) == share)

        shareExtension.lastPickedDestinationID = nil
        #expect(app.lastPickedDestinationID == nil)
        app.remove(id: share.id)
        #expect(shareExtension.pendingShares().isEmpty)
        #expect(shareExtension.catalog() == catalog)
    }

    // MARK: - Setup link and catalog details

    @Test func setupLinkMatchesOnlyItsOwnSchemesAndHost() {
        let schemes: Set<String> = ["hermesapp", "hermesapp-dev"]
        let url = ShareSetupLink.url(scheme: "hermesapp-dev")
        #expect(url.absoluteString == "hermesapp-dev://setup")
        #expect(ShareSetupLink.matches(url, acceptedSchemes: schemes))
        #expect(ShareSetupLink.matches(URL(string: "HermesApp://setup")!, acceptedSchemes: schemes))

        for raw in ["otherapp://setup", "hermesapp://share", "hermesapp://setup/extra", "https://setup"] {
            #expect(!ShareSetupLink.matches(URL(string: raw)!, acceptedSchemes: schemes), "Expected \(raw) to be rejected")
        }
    }

    @Test func catalogPutsTheBotWithTheNewestChatFirst() {
        var catalog = sampleCatalog()
        let zoe = catalog.destinations.firstIndex { $0.title == "Zoe" }!
        catalog.destinations[zoe].updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(catalog.bots().map(\.title) == ["Zoe", "Ada", "Max"])

        // A Bot that never chatted goes after every Bot that did.
        let ada = catalog.destinations.firstIndex { $0.title == "Ada" }!
        catalog.destinations[ada].updatedAt = nil
        #expect(catalog.bots().map(\.title) == ["Zoe", "Max", "Ada"])
    }

    @Test func recentChatsLeaveOutChatsABotAlreadyStandsFor() {
        var catalog = sampleCatalog()
        let gwA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        catalog.destinations.append(ShareDestination(
            gatewayID: gwA, gatewayName: "Home", kind: .chat(sessionKey: "sess-ada"), title: "Ada's chat"
        ))
        #expect(!catalog.recentChats().contains { $0.title == "Ada's chat" })
    }

    @Test func defaultDestinationPrefersTheSuggestionThenTheLastPick() {
        let catalog = sampleCatalog()
        let oldChat = catalog.recentChats().first { $0.title == "Old chat" }!
        let zoe = catalog.bots().first { $0.title == "Zoe" }!

        #expect(catalog.defaultDestination(lastPickedID: oldChat.id)?.id == oldChat.id)
        #expect(catalog.defaultDestination(lastPickedID: oldChat.id, intentCustomIdentifier: "inst-b/zoe")?.id == zoe.id)
        // A last pick that can't take what is shared falls back to the first Bot that can.
        let photos = ShareContentRequirements(hasImages: true)
        let max = catalog.bots().first { $0.title == "Max" }!
        #expect(catalog.defaultDestination(for: photos, lastPickedID: max.id)?.title == "Ada")
        // An unknown last pick falls back to the first Bot.
        #expect(catalog.defaultDestination(lastPickedID: "gone")?.title == "Ada")
    }

    @Test func suggestionMatchesByHandleAndIgnoresEmptyIdentifiers() {
        let catalog = sampleCatalog()
        #expect(catalog.suggestion(intentHandle: "  MAX ")?.title == "Max")
        #expect(catalog.suggestion(intentCustomIdentifier: "other-install/zoe")?.title == "Zoe")
        #expect(catalog.suggestion(intentCustomIdentifier: "inst-a/") == nil)
        #expect(catalog.suggestion(intentHandle: "   ") == nil)
        #expect(catalog.suggestion(conversationIdentifier: "") == nil)
        #expect(catalog.suggestion(conversationIdentifier: "agent:main:chat-old")?.title == "Old chat")
    }

    @Test func suggestionNeverMatchesABotWithoutAChatOrAnEmptyChatKey() {
        let gw = UUID()
        let catalog = ShareCatalog(destinations: [
            ShareDestination(gatewayID: gw, gatewayName: "Home", kind: .bot(profile: "new", sessionID: nil), title: "New"),
            ShareDestination(gatewayID: gw, gatewayName: "Home", kind: .bot(profile: "blank", sessionID: ""), title: "Blank"),
            ShareDestination(gatewayID: gw, gatewayName: "Home", kind: .chat(sessionKey: ""), title: "Untitled"),
        ])
        #expect(catalog.suggestion(conversationIdentifier: "anything") == nil)
        #expect(catalog.suggestion(conversationIdentifier: "agent:main:") == nil)
    }

    @Test func stripPutsTheSuggestionFirstThenBotsThenTheLastPickedChat() {
        let catalog = sampleCatalog()
        let oldChat = catalog.recentChats().first { $0.title == "Old chat" }!
        let newChat = catalog.recentChats().first { $0.title == "New chat" }!

        #expect(catalog.strip().map(\.title) == ["Ada", "Max", "Zoe"])
        #expect(catalog.strip(lastPickedID: oldChat.id).map(\.title) == ["Ada", "Max", "Zoe", "Old chat"])
        #expect(catalog.strip(lastPickedID: oldChat.id, suggestedID: newChat.id).map(\.title)
            == ["New chat", "Ada", "Max", "Zoe", "Old chat"])
        // Nothing that can't take what is shared appears.
        let files = ShareContentRequirements(hasBinaryFiles: true)
        #expect(catalog.strip(for: files, lastPickedID: newChat.id).map(\.title) == ["Zoe"])
    }

    @Test func unavailableReasonSaysWhyADestinationIsDimmed() {
        let catalog = sampleCatalog()
        let max = catalog.bots().first { $0.title == "Max" }!
        let ada = catalog.bots().first { $0.title == "Ada" }!
        let zoe = catalog.bots().first { $0.title == "Zoe" }!
        let both = ShareContentRequirements(hasImages: true, hasBinaryFiles: true)

        #expect(catalog.unavailableReason(max, for: both) == .cantReadPhotos)
        #expect(catalog.unavailableReason(ada, for: both) == .cantTakeFiles)
        #expect(catalog.unavailableReason(zoe, for: both) == nil)
        #expect(catalog.unavailableReason(max, for: .init(hasTextFiles: true)) == nil)
    }

    @Test func pickerSectionsKeepEveryDestinationAndSearchIgnoresCaseAndAccents() {
        var catalog = sampleCatalog()
        catalog.destinations.append(ShareDestination(
            gatewayID: UUID(), gatewayName: "Lab", kind: .chat(sessionKey: "c-1"), title: "Café notes"
        ))
        let all = catalog.pickerSections()
        #expect(all.bots.map(\.title) == ["Ada", "Max", "Zoe"])
        #expect(all.rooms.isEmpty)
        #expect(all.chats.count == 3)

        let cafe = catalog.pickerSections(matching: "  CAFE ")
        #expect(cafe.bots.isEmpty)
        #expect(cafe.chats.map(\.title) == ["Café notes"])
        #expect(catalog.pickerSections(matching: "zz").bots.isEmpty)
    }

    @Test func eligibilityReflectsWhatAnythingCanTake() {
        let catalog = sampleCatalog()
        #expect(catalog.hasEligibleDestination(for: .init(hasImages: true, hasBinaryFiles: true)))
        let textOnly = ShareCatalog(destinations: catalog.destinations.filter { $0.title == "Max" })
        #expect(!textOnly.hasEligibleDestination(for: .init(hasImages: true)))
        #expect(textOnly.hasEligibleDestination(for: .init(hasTextFiles: true)))
        #expect(ShareCatalog().isEmpty)
        #expect(!textOnly.hasMultipleGateways)
    }

    // MARK: - New chat and teams

    private let teamGwA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let teamGwB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    private let teamNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func newChat(_ gateway: UUID, _ name: String) -> ShareDestination {
        ShareDestination(gatewayID: gateway, gatewayName: name, kind: .newChat, title: "New chat")
    }

    private func room(_ gateway: UUID, _ id: String = "launch-crew-a1b2c3", title: String = "Launch Crew", at: Date? = nil) -> ShareDestination {
        ShareDestination(
            gatewayID: gateway, gatewayName: gateway == teamGwA ? "Home" : "Work", kind: .room(roomID: id),
            title: title, updatedAt: at, supportsImages: false, supportsBinaryFiles: false
        )
    }

    @Test func newChatIsNotABotAndRoundTrips() throws {
        let destination = newChat(teamGwA, "Home")
        #expect(destination.id == "\(teamGwA.uuidString)/new")
        #expect(!destination.isBot)
        let catalog = ShareCatalog(destinations: [destination], updatedAt: teamNow)
        #expect(catalog.newChats().map(\.id) == [destination.id])
        #expect(catalog.bots().isEmpty)
        #expect(catalog.rooms().isEmpty)
        #expect(catalog.recentChats().isEmpty)
        let decoded = try JSONDecoder().decode(ShareCatalog.self, from: JSONEncoder().encode(catalog))
        #expect(decoded == catalog)
    }

    @Test func teamTakesTextAndLinksOnlyAndRoundTrips() throws {
        let team = room(teamGwA)
        #expect(team.id == "\(teamGwA.uuidString)/room/launch-crew-a1b2c3")
        #expect(!team.isBot)
        let catalog = ShareCatalog(destinations: [team], updatedAt: teamNow)
        #expect(catalog.rooms().map(\.id) == [team.id])
        #expect(catalog.bots().isEmpty)
        #expect(catalog.newChats().isEmpty)
        #expect(catalog.recentChats().isEmpty)
        let decoded = try JSONDecoder().decode(ShareCatalog.self, from: JSONEncoder().encode(catalog))
        #expect(decoded == catalog)

        #expect(team.accepts(.init()))
        let refused: [ShareContentRequirements] = [.init(hasImages: true), .init(hasBinaryFiles: true), .init(hasTextFiles: true)]
        for requirements in refused {
            #expect(!team.accepts(requirements))
            #expect(catalog.unavailableReason(team, for: requirements) == .textOnly)
        }
    }

    @Test func newChatsAndTeamsHaveTheirOrder() {
        let work = newChat(teamGwA, "Work")
        let home = newChat(teamGwB, "Home")
        #expect(ShareCatalog(destinations: [home, work], preferredGatewayID: teamGwA).newChats().map(\.id) == [work.id, home.id])
        #expect(ShareCatalog(destinations: [work, home]).newChats().map(\.id) == [home.id, work.id])

        let older = room(teamGwA, "older", title: "Older", at: teamNow)
        let newer = room(teamGwA, "newer", title: "Newer", at: teamNow.addingTimeInterval(60))
        let quiet = room(teamGwA, "quiet", title: "A quiet one")
        #expect(ShareCatalog(destinations: [quiet, older, newer]).rooms().map(\.id) == [newer.id, older.id, quiet.id])
    }

    @Test func pickerListsTeamsThenNewChatBeforeRecentChats() {
        let chat = ShareDestination(gatewayID: teamGwA, gatewayName: "Home", kind: .chat(sessionKey: "c-1"), title: "Notes", updatedAt: teamNow)
        let fresh = newChat(teamGwA, "Home")
        let team = room(teamGwA)
        let catalog = ShareCatalog(destinations: [chat, team, fresh])

        let all = catalog.pickerSections()
        #expect(all.rooms.map(\.id) == [team.id])
        #expect(all.chats.map(\.id) == [fresh.id, chat.id])

        let launch = catalog.pickerSections(matching: "launch")
        #expect(launch.bots.isEmpty && launch.chats.isEmpty)
        #expect(launch.rooms.map(\.id) == [team.id])

        let new = catalog.pickerSections(matching: "new")
        #expect(new.bots.isEmpty && new.rooms.isEmpty)
        #expect(new.chats.map(\.id) == [fresh.id])

        let none = catalog.pickerSections(matching: "zzz")
        #expect(none.bots.isEmpty && none.rooms.isEmpty && none.chats.isEmpty)
    }

    @Test func teamsAndNewChatJoinTheStripAndDefaultOnlyWhenPicked() {
        var catalog = sampleCatalog()
        let team = room(teamGwA, at: teamNow)
        let fresh = newChat(teamGwA, "Home")
        catalog.destinations += [team, fresh]

        let strip = catalog.strip()
        #expect(!strip.contains { $0.id == team.id || $0.id == fresh.id })
        #expect(catalog.strip(lastPickedID: team.id).last?.id == team.id)
        #expect(catalog.strip(lastPickedID: fresh.id).last?.id == fresh.id)
        #expect(catalog.defaultDestination(lastPickedID: team.id)?.id == team.id)
        #expect(catalog.defaultDestination()?.id == catalog.bots().first?.id)

        let onlyThese = ShareCatalog(destinations: [team, fresh])
        #expect(onlyThese.defaultDestination()?.id == fresh.id)
        #expect(onlyThese.defaultDestination(for: .init(hasImages: true), lastPickedID: team.id)?.id == fresh.id)
    }

    @Test func newChatIsNeverASuggestion() {
        let catalog = ShareCatalog(destinations: [newChat(teamGwA, "Home")])
        #expect(catalog.suggestion(intentHandle: "new") == nil)
        #expect(catalog.suggestion(intentCustomIdentifier: "\(teamGwA.uuidString)/new") == nil)
        #expect(catalog.suggestion(conversationIdentifier: "\(teamGwA.uuidString)/new") == nil)
    }

    @Test func teamMatchesByItsGatewayScopedOrLegacyIDOnly() {
        let onA = room(teamGwA, at: teamNow)
        let onB = room(teamGwB, at: teamNow.addingTimeInterval(60))
        let catalog = ShareCatalog(destinations: [onA, onB])

        #expect(catalog.suggestion(conversationIdentifier: ShareSuggestionID.room(gateway: teamGwA, roomID: "Launch-Crew-A1B2C3"))?.id == onA.id)
        #expect(catalog.suggestion(conversationIdentifier: ShareSuggestionID.room(gateway: teamGwB, roomID: "launch-crew-a1b2c3"))?.id == onB.id)

        // An older notification's "room:<id>" picks the newest active team, never a Bot whose
        // session ends the same way.
        let bot = ShareDestination(
            gatewayID: teamGwA, gatewayName: "Home", kind: .bot(profile: "ada", sessionID: "launch-crew-a1b2c3"),
            title: "Ada", botHandle: "ada", updatedAt: teamNow.addingTimeInterval(120)
        )
        let withBot = ShareCatalog(destinations: [bot, onA, onB])
        let legacy = withBot.suggestion(conversationIdentifier: "room:launch-crew-a1b2c3")
        #expect(legacy?.id == onB.id)
        #expect(catalog.suggestion(conversationIdentifier: "room:launch-crew-a1b2c3")?.id == onB.id)

        #expect(catalog.suggestion(intentHandle: "Launch Crew") == nil)
        #expect(catalog.suggestion(
            for: .init(hasImages: true),
            conversationIdentifier: ShareSuggestionID.room(gateway: teamGwA, roomID: "launch-crew-a1b2c3")
        ) == nil)
    }

    // MARK: - Composer details

    @Test func composerLimitsMatchTheSheet() {
        #expect(ShareMessageComposer.maxImages == 10)
        #expect(ShareMessageComposer.maxFileBytes == 20 * 1024 * 1024)
        #expect(ShareMessageComposer.maxImagePixelSize == 1600)
        #expect(ShareMessageComposer.droppedPhotoCount(shared: 3) == 0)
        #expect(ShareMessageComposer.droppedPhotoCount(shared: 10) == 0)
        #expect(ShareMessageComposer.droppedPhotoCount(shared: 14) == 4)
    }

    @Test func composerCountsWords() {
        #expect(ShareMessageComposer.wordCount("") == 0)
        #expect(ShareMessageComposer.wordCount("  Hello,   world. It's fine  ") == 4)
        #expect(ShareMessageComposer.wordCount("one\ntwo\tthree") == 3)
    }

    @Test func composerNamesFileKinds() {
        let cases: [(String, ShareFileKind, String, String)] = [
            ("report.pdf", .pdf, "PDF", "doc.text"),
            ("clip.mov", .video, "Video", "film"),
            ("memo.m4a", .audio, "Audio", "waveform"),
            ("photo.heic", .image, "Image", "photo"),
            ("bundle.zip", .archive, "Archive", "doc.zipper"),
            ("notes.txt", .text, "Text", "doc.text"),
            ("card.vcf", .contact, "vCard", "person.crop.rectangle"),
            ("Makefile", .other("File"), "File", "doc.text"),
            ("model.xyzzy", .other("XYZZY"), "XYZZY", "doc.text"),
        ]
        for (name, kind, label, symbol) in cases {
            let found = ShareMessageComposer.fileKind(filename: name)
            #expect(found == kind, "\(name)")
            #expect(found.label == label, "\(name)")
            #expect(found.symbolName == symbol, "\(name)")
        }
    }

    @Test func stagedShareComposesItsMessageText() {
        let destination = sampleCatalog().bots().first!
        let share = StagedShare(destination: destination, note: "Look", sharedText: "Body", sharedURLs: ["https://example.com"])
        #expect(share.composedText == "Look\n\nBody\n\nhttps://example.com")
    }

    // MARK: - Store details

    @Test func macAppGroupNeedsASignatureFromItsOwnTeam() {
        let group = "TEAM123456.co.example.app"
        #expect(ShareStore.canUseAppGroup(group, signingTeamID: "TEAM123456"))
        // An ad-hoc build carries no team, and macOS shields the container from it.
        #expect(!ShareStore.canUseAppGroup(group, signingTeamID: nil))
        #expect(!ShareStore.canUseAppGroup(group, signingTeamID: ""))
        #expect(!ShareStore.canUseAppGroup(group, signingTeamID: "OTHER12345"))
        #expect(!ShareStore.canUseAppGroup("TEAM1234567.co.example.app", signingTeamID: "TEAM123456"))
        #expect(!ShareStore.canUseAppGroup("TEAM123456.", signingTeamID: "TEAM123456"))
        #expect(!ShareStore.canUseAppGroup("", signingTeamID: "TEAM123456"))
    }

    @Test func storeRemembersTheLastPickAndPrunesAbandonedFolders() throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "hermes-share-test-\(UUID().uuidString)")
        let suiteName = "hermes.share.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            defaults.removePersistentDomain(forName: suiteName)
        }
        let store = ShareStore(defaults: defaults, directory: tempDir)

        #expect(store.lastPickedDestinationID == nil)
        store.lastPickedDestinationID = "gw/bot/ada"
        #expect(ShareStore(defaults: defaults, directory: tempDir).lastPickedDestinationID == "gw/bot/ada")
        store.lastPickedDestinationID = nil
        #expect(store.lastPickedDestinationID == nil)

        // A sheet cancelled after it started staging leaves a folder with no manifest. It is kept
        // while a share could still be on its way, and pruned once as old as an expired share.
        let abandoned = UUID()
        let dir = try #require(store.stagingDirectory(for: abandoned))
        try Data("partial".utf8).write(to: dir.appending(path: "photo.jpg"))
        #expect(store.pendingShares().isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.path))
        #expect(store.pendingShares(now: .now.addingTimeInterval(8 * 24 * 60 * 60)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.path))

        // Shares come back oldest first.
        let destination = sampleCatalog().bots().first!
        let older = StagedShare(createdAt: .now.addingTimeInterval(-120), destination: destination)
        let newer = StagedShare(createdAt: .now.addingTimeInterval(-60), destination: destination)
        #expect(store.stage(newer))
        #expect(store.stage(older))
        #expect(store.pendingShares().map(\.id) == [older.id, newer.id])
        store.remove(id: older.id)
        #expect(store.load(id: older.id) == nil)
        #expect(store.pendingShares().map(\.id) == [newer.id])
    }
}
