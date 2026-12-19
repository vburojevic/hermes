import Foundation
import Security
import Synchronization
import Testing
@testable import HermesKit

@Suite("Bot configuration")
struct BotConfigurationTests {
    @Test(arguments: [
        ("localhost", "http://localhost:8642"),
        ("localhost:9000", "http://localhost:9000"),
        ("mac-mini.local", "http://mac-mini.local:8642"),
        ("192.168.1.20", "http://192.168.1.20:8642"),
        ("100.101.102.103:8642", "http://100.101.102.103:8642"),
        ("hermes.example.com", "https://hermes.example.com"),
        ("https://hermes.example.com/p/research/", "https://hermes.example.com/p/research"),
        ("http://127.0.0.1:8642/v1", "http://127.0.0.1:8642"),
        ("http://127.0.0.1:8642/v1/chat/completions", "http://127.0.0.1:8642"),
        ("  HTTP://Box.lan  ", "http://box.lan:8642"),
    ])
    func normalizesTypedAddresses(input: String, expected: String) {
        #expect(BotConfiguration.normalizedURL(from: input)?.absoluteString.lowercased() == expected.lowercased())
    }

    /// At the largest text sizes the address wraps in Settings: never inside the port, and never
    /// with the port alone on a line.
    @Test func theWrappingAddressKeepsThePortWhole() throws {
        let bot = BotConfiguration(name: "Studio", baseURL: try #require(URL(string: "http://studio-mac.tail1234.ts.net:8642/p/research")), accent: "gold")
        let wrapping = bot.wrappingDisplayAddress
        #expect(wrapping.replacing("\u{200B}", with: "").replacing("\u{2060}", with: "") == bot.displayAddress)
        #expect(wrapping.contains("net\u{2060}:\u{2060}8\u{2060}6\u{2060}4\u{2060}2"))
        #expect(wrapping.hasPrefix("studio-\u{200B}mac.\u{200B}tail1234.\u{200B}ts.\u{200B}net"))
        #expect(wrapping.hasSuffix("\u{200B}/p\u{200B}/research"))
        let plain = BotConfiguration(name: "Box", baseURL: try #require(URL(string: "https://box.example.com")), accent: "gold")
        #expect(plain.wrappingDisplayAddress == "box.\u{200B}example.\u{200B}com")
    }

    @Test(arguments: ["", "   ", "ftp://x.y", "not a url", "http://"])
    func rejectsGarbage(_ input: String) {
        #expect(BotConfiguration.normalizedURL(from: input) == nil)
    }

    @Test func localNetworkDetection() {
        for host in ["localhost", "10.0.0.2", "172.20.1.1", "192.168.0.10", "100.88.1.2", "box.ts.net", "nas", "::1", "fd12::1"] {
            #expect(BotConfiguration.looksLocal(host), "\(host) should be local")
        }
        for host in ["8.8.8.8", "172.32.0.1", "hermes.example.com", "fdroid.org", "100.200.1.1"] {
            #expect(!BotConfiguration.looksLocal(host), "\(host) should be public")
        }
    }

    /// An address counts only when the whole host is one; IPv4 written as IPv6 is still IPv4.
    @Test func addressLiteralsAreReadWhole() {
        for host in ["10.0.0.1.attacker.example", "192.168.1.1.nip.io", "127.0.0.1x", "1.2.3.4.5", "010.0.0.1", "::ffff:8.8.8.8", "2001:db8::1", "64:ff9b::8.8.8.8"] {
            #expect(!BotConfiguration.looksLocal(host), "\(host) should be public")
        }
        for host in ["::ffff:192.168.1.1", "[::ffff:c0a8:101]", "::ffff:127.0.0.1", "0.0.0.0", "::", "[::1]", "fe80::1%en0", "febf::1", "0.0.0.0",
                     "64:ff9b::192.168.1.1", "[64:ff9b::a9fe:a9fe]"] {
            #expect(BotConfiguration.looksLocal(host), "\(host) should be local")
        }
        #expect(HostAddresses.literal("10.0.0.1.attacker.example") == nil)
        #expect(HostAddresses.literal("192.168.1.20") == .v4([192, 168, 1, 20]))
        #expect(HostAddresses.literal("256.1.1.1") == nil)
    }

    @Test func aNameIsJudgedByWhatItResolvesTo() async {
        #expect(await HostAddresses.resolvesLocal("localhost"))
        #expect(await HostAddresses.resolvesLocal("127.0.0.1"))
        #expect(!(await HostAddresses.resolvesLocal("8.8.8.8")))
        #expect(!(await HostAddresses.resolvesLocal("no-such-host.invalid")))
    }

    /// A Bot's key goes only where the app saved it for: an address changed in bots.json by
    /// something else is put back.
    @Test(.realKeychain) func bots_jsonCantSendTheKeyElsewhere() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "bots-\(UUID().uuidString)")
        let keychain = KeychainStore(service: "co.caffeinatedcode.hermes.tests.\(UUID().uuidString)")
        let store = BotStore(fileURL: directory.appending(path: "bots.json"), keychain: keychain)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer {
            try? store.removeAPIKey(for: bot.id)
            try? FileManager.default.removeItem(at: directory)
        }
        try store.save([bot], edited: bot)
        #expect(try store.load() == [bot])

        var forged = bot
        forged.baseURL = URL(string: "https://attacker.example")!
        forged.backend = BackendLink(url: URL(string: "https://attacker.example")!, signIn: .token)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode([forged]).write(to: store.fileURL)
        #expect(try store.load() == [bot])
        #expect(try BotStore(fileURL: store.fileURL, keychain: keychain).load() == [bot]) // and the file was put back

        // The app's own edit moves where the key may go.
        var moved = bot
        moved.baseURL = URL(string: "https://hermes.example.com")!
        try store.save([moved], edited: moved)
        #expect(try store.load() == [moved])
    }

    /// The Keychain is locked as the app loads, and bots.json then names other addresses: once it
    /// opens, the key and the sign-in still go only where they were saved for.
    @Test(.realKeychain) func aBotLoadedWhileTheKeychainIsLockedGetsNoSecretsForOtherAddresses() throws {
        let fixture = KeychainFixture()
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)

        fixture.fail { _, _ in errSecInteractionNotAllowed }
        var other = bot
        other.baseURL = URL(string: "https://elsewhere.example")!
        other.backend = BackendLink(url: URL(string: "https://elsewhere.example")!, signIn: .token)
        try fixture.rewrite([other])
        #expect(try store.load() == [other])
        #expect(!store.isVerified(other))
        #expect(throws: BotStore.Refusal.unverified) { try store.apiKey(for: other) }
        #expect(throws: BotStore.Refusal.unverified) { try store.backendCredential(for: other) }

        fixture.fail(nil)
        #expect(throws: BotStore.Refusal.putBack(bot)) { try store.apiKey(for: other) }
        #expect(throws: BotStore.Refusal.putBack(bot)) { try store.backendCredential(for: other) }
        #expect(!store.isVerified(other))
        #expect(try BotStore(fileURL: store.fileURL, keychain: fixture.keychain).load() == [bot]) // the file too
        #expect(try store.apiKey(for: bot) == "gateway-key")
        #expect(try store.backendCredential(for: bot) == .sessionToken("session-token"))
        #expect(store.isVerified(bot))
    }

    /// A Bot saved before addresses were pinned, while the Keychain finds no pin and won't take
    /// one: it stays unverified, and none of its secrets is read until the pin is written.
    @Test(.realKeychain) func aBotWhosePinCantBeWrittenGetsNoSecrets() throws {
        let fixture = KeychainFixture()
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot])
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)

        fixture.fail { account, writing in
            guard account.hasSuffix(".destinations") else { return nil }
            return writing ? errSecInteractionNotAllowed : errSecItemNotFound
        }
        #expect(try store.load() == [bot])
        #expect(!store.isVerified(bot))
        #expect(throws: BotStore.Refusal.unverified) { try store.apiKey(for: bot) }
        #expect(throws: BotStore.Refusal.unverified) { try store.backendCredential(for: bot) }
        #expect(!store.isVerified(bot))

        fixture.fail(nil)
        #expect(try store.apiKey(for: bot) == "gateway-key")
        #expect(try store.backendCredential(for: bot) == .sessionToken("session-token"))
        #expect(store.isVerified(bot))
    }

    /// A Bot with no key says so; one whose addresses can't be checked yet says the Keychain can't
    /// be read, and tries again by itself.
    @Test(.realKeychain) func aMissingKeyAndAnUnreadableKeychainAreToldApart() throws {
        let fixture = KeychainFixture()
        let bot = BotConfiguration(name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold")
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        #expect(try store.apiKey(for: bot) == nil)
        #expect(store.missingKey(for: bot) == .missingAPIKey)

        fixture.fail { _, _ in errSecInteractionNotAllowed }
        #expect(throws: BotStore.Refusal.unverified) { try store.apiKey(for: bot) }
        #expect(store.missingKey(for: bot) == .keychainUnavailable(status: errSecInteractionNotAllowed))
        #expect(HermesError.keychainUnavailable().isTransient)
        #expect(!HermesError.missingAPIKey.isTransient)
        #expect(BotStore.Refusal.unverified.errorDescription == HermesError.keychainUnavailable().errorDescription)
    }

    /// The addresses check out but the key's own read is refused (an item that needs the device
    /// unlocked, read at a locked wake; or the Keychain failing for a moment): the saved key isn't
    /// called missing, the Bot keeps trying, and it reads the key once the Keychain answers.
    @Test(arguments: [errSecInteractionNotAllowed, errSecMissingEntitlement, errSecNotAvailable])
    func aSavedKeyTheKeychainWontReadYetIsntCalledMissing(status: OSStatus) throws {
        let fixture = KeychainFixture(inMemory: true)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)
        try store.setAccessSecret("access-secret", for: bot.id)

        fixture.fail { account, writing in writing || account.hasSuffix(".destinations") ? nil : status }
        #expect(throws: KeychainStore.Failure.unexpectedStatus(status)) { try store.apiKey(for: bot) }
        #expect(store.isVerified(bot))
        #expect(store.missingKey(for: bot) == .keychainUnavailable(status: status))
        #expect(store.missingKey(for: bot).keepsChecking)
        #expect(throws: KeychainStore.Failure.unexpectedStatus(status)) { try store.backendCredential(for: bot) }
        #expect(!store.foundNone(.backendCredential, for: bot))
        #expect(throws: KeychainStore.Failure.unexpectedStatus(status)) { try store.accessSecret(for: bot) }
        #expect(store.needsAnotherRead(bot))

        fixture.fail(nil)
        #expect(try store.apiKey(for: bot) == "gateway-key")
        #expect(try store.backendCredential(for: bot) == .sessionToken("session-token"))
        #expect(store.needsAnotherRead(bot)) // until the access secret is read again too
        #expect(try store.accessSecret(for: bot) == "access-secret")
        #expect(!store.needsAnotherRead(bot))
    }

    /// A locked device refuses the pin's read before the key is read: the status it refused with
    /// still reaches the row, so the banner says to unlock, and any other status keeps the
    /// Keychain's own words. Bot Mode's sign-in carries its refusal the same way.
    @Test(arguments: [(errSecInteractionNotAllowed, "Unlock this iPhone to connect"), (OSStatus(-34018), "Hermes couldn't read Home's key")])
    func anUnreadableKeyCarriesTheStatusTheKeychainGave(status: OSStatus, headline: String) throws {
        let fixture = KeychainFixture(inMemory: true)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)
        let context = Problem.Context(name: "Home", device: .iphone)

        // The pin's read is refused first, so the key is never read.
        fixture.fail { _, writing in writing ? nil : status }
        #expect(throws: BotStore.Refusal.unverified) { try store.apiKey(for: bot) }
        #expect(store.missingKey(for: bot) == .keychainUnavailable(status: status))
        #expect(Problem.of(store.missingKey(for: bot), in: context).headline == headline)
        #expect(store.refusedStatus(.backendCredential, for: bot) == status)

        // The pin reads, the secrets don't.
        fixture.fail { account, writing in writing || account.hasSuffix(".destinations") ? nil : status }
        #expect(throws: KeychainStore.Failure.unexpectedStatus(status)) { try store.apiKey(for: bot) }
        #expect(store.missingKey(for: bot) == .keychainUnavailable(status: status))
        #expect(Problem.of(store.missingKey(for: bot), in: context).headline == headline)
        #expect(throws: KeychainStore.Failure.unexpectedStatus(status)) { try store.backendCredential(for: bot) }
        #expect(store.refusedStatus(.backendCredential, for: bot) == status)
        let signIn = Problem.of(
            HermesError.keychainUnavailable(status: store.refusedStatus(.backendCredential, for: bot)),
            in: Problem.Context(place: .backend, device: .iphone))
        #expect(signIn.id == "bot.keychain")
        #expect((signIn.fix == ["Hermes connects when you unlock."]) == (status == errSecInteractionNotAllowed))

        // Unlocked: nothing refused is left, and the key reads.
        fixture.fail(nil)
        #expect(try store.apiKey(for: bot) == "gateway-key")
        #expect(try store.backendCredential(for: bot) == .sessionToken("session-token"))
        #expect(store.refusedStatus(.apiKey, for: bot) == nil)
        #expect(store.refusedStatus(.backendCredential, for: bot) == nil)
        #expect(!store.needsAnotherRead(bot))
    }

    /// A key that isn't saved is still called missing, with the way to add it, once the Keychain
    /// answers: before a refused read and after one.
    @Test func aKeyThatIsntSavedIsStillCalledMissing() throws {
        let fixture = KeychainFixture(inMemory: true)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        #expect(try store.apiKey(for: bot) == nil)
        #expect(store.missingKey(for: bot) == .missingAPIKey)
        #expect(try store.backendCredential(for: bot) == nil)
        #expect(store.foundNone(.backendCredential, for: bot))
        #expect(!store.needsAnotherRead(bot))

        fixture.fail { account, writing in writing || account.hasSuffix(".destinations") ? nil : errSecInteractionNotAllowed }
        #expect(throws: KeychainStore.Failure.unexpectedStatus(errSecInteractionNotAllowed)) { try store.apiKey(for: bot) }
        #expect(store.missingKey(for: bot) == .keychainUnavailable(status: errSecInteractionNotAllowed))

        fixture.fail(nil)
        #expect(try store.apiKey(for: bot) == nil)
        #expect(store.missingKey(for: bot) == .missingAPIKey)
        #expect(!store.needsAnotherRead(bot))
    }

    /// A launch reads every secret of a gateway with one check of its addresses, and gets them all.
    @Test func aLaunchReadsEverySecretWithOneCheckOfTheAddresses() throws {
        let fixture = KeychainFixture(inMemory: true)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token),
            access: GatewayAccess(method: .serviceToken, clientID: "client-id.access", extraHeaderNames: ["X-Team"])
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)
        try store.setAccessSecret("access-secret", for: bot.id)
        try store.setAccessHeaders(["X-Team": "blue"], for: bot.id)

        let pinReads = ReadCount()
        fixture.fail { account, writing in
            if account.hasSuffix(".destinations"), !writing { pinReads.count.withLock { $0 += 1 } }
            return nil
        }
        let credentials = try store.loadCredentials(for: bot)
        #expect(pinReads.count.withLock { $0 } == 1)
        #expect(credentials.apiKey == "gateway-key")
        #expect(credentials.backendCredential == .sessionToken("session-token"))
        #expect(credentials.access == store.accessCredentials(for: bot))
        #expect(credentials.access?.headers["CF-Access-Client-Secret"] == "access-secret")
        #expect(credentials.access?.headers["X-Team"] == "blue")
        #expect(credentials.refusals.isEmpty)
        #expect(!store.needsAnotherRead(bot))

        // Never kept: the next launch's read checks the addresses again.
        _ = try store.loadCredentials(for: bot)
        #expect(pinReads.count.withLock { $0 } == 3) // `accessCredentials` above checked once too
    }

    /// bots.json names another gateway or another Bot Mode host: the batched read refuses it as
    /// each single read does, puts the saved addresses back, and gives no secret.
    @Test(arguments: [
        (URL(string: "https://attacker.example")!, URL(string: "http://mac-mini.local:9119")!),
        (URL(string: "http://mac-mini.local:8642")!, URL(string: "https://attacker.example:9119")!),
    ])
    func aLaunchGivesNoSecretsForAddressesTheyWerentSavedFor(gateway: URL, backend: URL) throws {
        let fixture = KeychainFixture(inMemory: true)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)

        var forged = bot
        forged.baseURL = gateway
        forged.backend = BackendLink(url: backend, signIn: .token)
        try fixture.rewrite([forged])
        #expect(throws: BotStore.Refusal.putBack(bot)) { try store.apiKey(for: forged) }
        try fixture.rewrite([forged])
        #expect(throws: BotStore.Refusal.putBack(bot)) { try store.loadCredentials(for: forged) }
        #expect(try BotStore(fileURL: store.fileURL, keychain: fixture.keychain).load() == [bot]) // the file too

        // A pin the Keychain won't read refuses the same way.
        fixture.fail { _, _ in errSecInteractionNotAllowed }
        #expect(throws: BotStore.Refusal.unverified) { try store.backendCredential(for: bot) }
        #expect(throws: BotStore.Refusal.unverified) { try store.loadCredentials(for: bot) }

        fixture.fail(nil)
        let credentials = try store.loadCredentials(for: bot)
        #expect(credentials.apiKey == "gateway-key")
        #expect(credentials.backendCredential == .sessionToken("session-token"))
    }

    /// The addresses check out but a secret's own read is refused: the others still come back,
    /// and the refusal is remembered as a single read's is.
    @Test func aLaunchKeepsTheSecretsTheKeychainGaveWhenOneIsRefused() throws {
        let fixture = KeychainFixture(inMemory: true)
        let bot = BotConfiguration(
            name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold",
            backend: BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token)
        )
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("gateway-key", for: bot.id)
        try store.setBackendCredential(.sessionToken("session-token"), for: bot.id)

        fixture.fail { account, writing in !writing && account.hasSuffix(".backend") ? errSecInteractionNotAllowed : nil }
        let credentials = try store.loadCredentials(for: bot)
        #expect(credentials.apiKey == "gateway-key")
        #expect(credentials.backendCredential == nil)
        #expect(credentials.refusals == [errSecInteractionNotAllowed])
        #expect(store.refusedStatus(.backendCredential, for: bot) == errSecInteractionNotAllowed)
        #expect(store.needsAnotherRead(bot))
    }

    /// The person moves a Bot to a new address with a new key, and the new address can't be
    /// pinned: the edit fails, and the new key never goes to the old address.
    @Test(.realKeychain) func aNewKeyWaitsForItsAddressToBePinned() throws {
        let fixture = KeychainFixture()
        let bot = BotConfiguration(name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold")
        defer { fixture.tearDown([bot]) }
        let store = fixture.store
        try store.save([bot], edited: bot)
        try store.setAPIKey("old-key", for: bot.id)

        var moved = bot
        moved.baseURL = URL(string: "https://hermes.example.com")!
        fixture.fail { account, writing in writing && account.hasSuffix(".destinations") ? errSecInteractionNotAllowed : nil }
        #expect(throws: KeychainStore.Failure.unexpectedStatus(errSecInteractionNotAllowed)) {
            try store.save([moved], edited: moved, previous: [bot]) { try store.setAPIKey("new-key", for: bot.id) }
        }
        fixture.fail(nil)
        #expect(try store.apiKey(for: bot) == "old-key")
        #expect(throws: BotStore.Refusal.putBack(bot)) { try store.apiKey(for: moved) }

        // A key that can't be written undoes the edit, pin and all.
        fixture.fail { account, writing in writing && account == bot.id.uuidString ? errSecInteractionNotAllowed : nil }
        #expect(throws: KeychainStore.Failure.unexpectedStatus(errSecInteractionNotAllowed)) {
            try store.save([moved], edited: moved, previous: [bot]) { try store.setAPIKey("new-key", for: bot.id) }
        }
        fixture.fail(nil)
        #expect(try store.load() == [bot])
        #expect(try store.apiKey(for: bot) == "old-key")
    }

    /// Saving the list after the person edits one Bot moves that Bot's pin alone: another Bot's
    /// addresses, changed in bots.json while the Keychain was locked, stay unverified.
    @Test(.realKeychain) func theAppsOwnEditMovesThePinOfTheBotItEdited() throws {
        let fixture = KeychainFixture()
        let home = BotConfiguration(name: "Home", baseURL: URL(string: "http://mac-mini.local:8642")!, accent: "gold")
        let studio = BotConfiguration(name: "Studio", baseURL: URL(string: "http://studio.local:8642")!, accent: "ocean")
        defer { fixture.tearDown([home, studio]) }
        let store = fixture.store
        try store.save([home], edited: home)
        try store.save([home, studio], edited: studio)
        try store.setAPIKey("home-key", for: home.id)
        try store.setAPIKey("studio-key", for: studio.id)

        fixture.fail { _, _ in errSecInteractionNotAllowed }
        var other = home
        other.baseURL = URL(string: "https://elsewhere.example")!
        try fixture.rewrite([other, studio])
        #expect(try store.load() == [other, studio])
        fixture.fail(nil)

        var moved = studio
        moved.baseURL = URL(string: "https://studio.example.com")!
        try store.save([other, moved], edited: moved)
        #expect(try store.apiKey(for: moved) == "studio-key")
        #expect(throws: BotStore.Refusal.putBack(moved)) { try store.apiKey(for: studio) }
        #expect(throws: BotStore.Refusal.putBack(home)) { try store.apiKey(for: other) }
        #expect(try BotStore(fileURL: store.fileURL, keychain: fixture.keychain).load() == [home, moved])
    }

    @Test func insecureOverInternet() {
        let local = BotConfiguration(name: "a", baseURL: URL(string: "http://10.0.0.2:8642")!, accent: "gold")
        let remote = BotConfiguration(name: "b", baseURL: URL(string: "http://hermes.example.com")!, accent: "gold")
        let tls = BotConfiguration(name: "c", baseURL: URL(string: "https://hermes.example.com")!, accent: "gold")
        #expect(!local.isInsecureOverInternet)
        #expect(remote.isInsecureOverInternet)
        #expect(!tls.isInsecureOverInternet)
    }

    @Test(.realKeychain) func storeRoundTripsWithoutSecrets() throws {
        // A space in the path, like "Application Support", must survive percent-encoding.
        let directory = FileManager.default.temporaryDirectory.appending(path: "Hermes Store \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BotStore(fileURL: directory.appending(path: "bots.json"), keychain: KeychainStore(service: "test"))
        let bot = BotConfiguration(name: "Home", baseURL: URL(string: "http://localhost:8642")!, accent: "ocean")
        #expect(try store.load().isEmpty)
        try store.save([bot])
        #expect(try store.load() == [bot])
        #expect(try BotStore(fileURL: store.fileURL, keychain: store.keychain).load() == [bot])
        let json = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!json.localizedCaseInsensitiveContains("key"))
    }

    @Test func backendLinks() throws {
        #expect(BackendLink.normalizedURL(from: "127.0.0.1")?.absoluteString == "http://127.0.0.1:9119")
        #expect(BackendLink.normalizedURL(from: "https://hermes.example.com/")?.absoluteString == "https://hermes.example.com")
        #expect(BackendLink.suggestedURL(forGateway: URL(string: "http://mac-mini.local:8642")!)?.absoluteString == "http://mac-mini.local:9119")
        // An https gateway on its own port is the gateway there, never the backend.
        #expect(BackendLink.suggestedURL(forGateway: URL(string: "https://mac.tail0.ts.net:8642")!)?.absoluteString == "https://mac.tail0.ts.net:9119")
        #expect(BackendLink.suggestedURL(forGateway: URL(string: "https://hermes.example.com/v1")!)?.absoluteString == "https://hermes.example.com")
        #expect(BackendLink.candidateURLs(forGateway: URL(string: "https://mac.tail0.ts.net:8642")!).map(\.absoluteString)
            == ["https://mac.tail0.ts.net:9119", "https://mac.tail0.ts.net", "https://mac.tail0.ts.net:8642"])
        #expect(BackendLink.candidateURLs(forGateway: URL(string: "https://hermes.example.com")!).map(\.absoluteString)
            == ["https://hermes.example.com", "https://hermes.example.com:9119"])
        #expect(BackendLink.candidateURLs(forGateway: URL(string: "http://mac-mini.local:8642")!).map(\.absoluteString) == ["http://mac-mini.local:9119"])
        #expect(BackendLink(url: URL(string: "http://127.0.0.1:9119")!, signIn: .automatic).isLoopback)
        #expect(!BackendLink(url: URL(string: "http://mac-mini.local:9119")!, signIn: .token).isLoopback)

        // Older files have no `backend` key.
        let old = #"[{"id":"6F1C2C5E-8B1D-4C55-9E2A-1F2B3C4D5E6F","name":"Hermes","baseURL":"http://127.0.0.1:8642","accent":"gold","createdAt":0}]"#
        let bots = try JSONDecoder().decode([BotConfiguration].self, from: Data(old.utf8))
        #expect(bots.first?.backend == nil)
        var bot = try #require(bots.first)
        bot.backend = BackendLink(url: URL(string: "http://127.0.0.1:9119")!, signIn: .password, username: "admin")
        let decoded = try JSONDecoder().decode(BotConfiguration.self, from: JSONEncoder().encode(bot))
        #expect(decoded.backend == bot.backend)
    }
}

/// A Bot store on a Keychain whose reads and writes a test can make fail, as a locked or refusing
/// one does. What the rule lets through reaches the real Keychain, so its tests carry
/// `.realKeychain`, unless the fixture keeps its items in memory.
/// How many times a fault rule saw a read.
private final class ReadCount: Sendable {
    let count = Mutex(0)
}

private struct KeychainFixture {
    typealias Rule = @Sendable (_ account: String, _ writing: Bool) -> OSStatus?

    private final class Faults: Sendable {
        let rule = Mutex<Rule?>(nil)
    }

    private let faults = Faults()
    let directory = FileManager.default.temporaryDirectory.appending(path: "bots-\(UUID().uuidString)")
    let keychain: KeychainStore
    let store: BotStore

    init(inMemory: Bool = false) {
        let faults = faults
        let service = "co.caffeinatedcode.hermes.tests.\(UUID().uuidString)"
        let fault: Rule = { account, writing in faults.rule.withLock { $0 }?(account, writing) }
        keychain = inMemory
            ? KeychainStore(service: service, macFallback: .legacyKeychain, calls: .inMemory(), fault: fault)
            : KeychainStore(service: service, fault: fault)
        store = BotStore(fileURL: directory.appending(path: "bots.json"), keychain: keychain)
    }

    /// Nil lets every read and write through again.
    func fail(_ rule: Rule?) {
        faults.rule.withLock { $0 = rule }
    }

    /// bots.json as something other than the app writes it.
    func rewrite(_ bots: [BotConfiguration]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(bots).write(to: store.fileURL)
    }

    func tearDown(_ bots: [BotConfiguration]) {
        fail(nil)
        for bot in bots {
            try? store.setBackendCredential(nil, for: bot.id)
            try? store.removeAPIKey(for: bot.id)
        }
        try? FileManager.default.removeItem(at: directory)
    }
}

private extension KeychainStore.Calls {
    /// A Keychain that keeps its items in a table, by keychain and account.
    static func inMemory() -> Self {
        let table = MemoryTable()
        return Self(
            copyMatching: { query in
                table.items.withLock { $0[MemoryTable.key(query)] }
                    .map { (errSecSuccess, KeychainStore.Found(data: $0, accessible: KeychainStore.accessibility as String)) }
                    ?? (errSecItemNotFound, KeychainStore.Found())
            },
            update: { query, attributes in
                table.items.withLock { items in
                    guard items[MemoryTable.key(query)] != nil else { return errSecItemNotFound }
                    if let data = attributes[kSecValueData as String] as? Data { items[MemoryTable.key(query)] = data }
                    return errSecSuccess
                }
            },
            add: { item in
                table.items.withLock { $0[MemoryTable.key(item)] = item[kSecValueData as String] as? Data }
                return errSecSuccess
            },
            delete: { query in
                table.items.withLock { $0.removeValue(forKey: MemoryTable.key(query)) } == nil ? errSecItemNotFound : errSecSuccess
            }
        )
    }
}

private final class MemoryTable: Sendable {
    let items = Mutex<[String: Data]>([:])

    static func key(_ query: [String: Any]) -> String {
        let dataProtection = query[kSecUseDataProtectionKeychain as String] as? Bool ?? false
        return "\(dataProtection)/\(query[kSecAttrAccount as String] as? String ?? "")"
    }
}

@Suite("Bot Mode's address check")
struct BackendCheckTests {
    private func status(_ json: String) throws -> BackendStatus {
        BackendStatus(json: try #require(JSONValue.parse(json)))
    }

    @Test func offersOnlyTheSignInsTheBackendTakes() throws {
        let open = try status(#"{"version":"0.21.6","auth_required":false,"auth_providers":[]}"#)
        #expect(BackendCheck.classify(open) == .backend(signIns: [.automatic, .token], version: "0.21.6"))

        let both = try status(#"{"auth_required":true,"auth_providers":["session-token","basic"]}"#)
        #expect(BackendCheck.signIns(for: both) == [.token, .password])

        let tokenOnly = try status(#"{"auth_required":true,"auth_providers":["session-token"]}"#)
        #expect(BackendCheck.classify(tokenOnly).offeredSignIns == [.token])

        let passwordOnly = try status(#"{"auth_required":true,"auth_providers":[{"name":"basic"}]}"#)
        #expect(BackendCheck.classify(passwordOnly).offeredSignIns == [.password])

        let nousOnly = try status(#"{"auth_required":true,"auth_providers":["nous","oidc"]}"#)
        #expect(BackendCheck.classify(nousOnly) == .unsupported(providers: ["nous", "oidc"]))
        #expect(BackendCheck.classify(nousOnly).offeredSignIns.isEmpty)
    }

    @Test func anAddressThatDidNotAnswerKeepsEverySignInOnOffer() {
        let check = BackendCheck.unreachable("Couldn't connect.")
        #expect(check.offeredSignIns == BackendLink.SignIn.allCases)
        #expect(check.acceptsBotMode)
        // A password is never preselected on an address that didn't say it has one.
        #expect(check.preferredSignIn(current: nil) == .automatic)
    }

    @Test func addressesBotModeCannotUseOfferNothing() {
        for check in [BackendCheck.apiServer, .notHermes, .unsupported(providers: ["nous"])] {
            #expect(check.offeredSignIns.isEmpty)
            #expect(!check.acceptsBotMode)
            #expect(check.preferredSignIn(current: .password) == nil)
        }
    }

    @Test func keepsTheChosenSignInWhileItIsOffered() {
        let both = BackendCheck.backend(signIns: [.token, .password], version: nil)
        #expect(both.preferredSignIn(current: .token) == .token)
        #expect(both.preferredSignIn(current: .password) == .password)
        // Automatic isn't offered on a gated backend: the password it has comes first.
        #expect(both.preferredSignIn(current: .automatic) == .password)

        let tokenOnly = BackendCheck.backend(signIns: [.token], version: nil)
        #expect(tokenOnly.preferredSignIn(current: .password) == .token)

        let open = BackendCheck.backend(signIns: [.automatic, .token], version: nil)
        #expect(open.preferredSignIn(current: .password) == .automatic)
    }

    @Test func whenBotModeStopsTrying() {
        #expect(BotModeStop.after(.apiServer, signInRefused: false) == .wrongServer)
        // Something other than Hermes keeps its own error, which already stops the retries.
        #expect(BotModeStop.after(.notHermes, signInRefused: true) == nil)
        #expect(BotModeStop.after(.unsupported(providers: ["nous"]), signInRefused: false) == .refused)
        #expect(BotModeStop.after(.backend(signIns: [.password], version: nil), signInRefused: true) == .refused)
        // A backend that failed some other way, or an address that didn't answer, is retried.
        #expect(BotModeStop.after(.backend(signIns: [.password], version: nil), signInRefused: false) == nil)
        #expect(BotModeStop.after(.unreachable("Timed out."), signInRefused: true) == nil)
    }

    /// A gateway's Webapp (Hermes 0.23) answers `/api/status` as an ungated backend but keeps its
    /// session token off its page: signing in by itself never works, so Bot Mode stops and asks
    /// for the token instead of retrying behind "Bots offline".
    @Test func aWithheldTokenStopsBotModeAndAsksForIt() {
        let webapp = BackendCheck.backend(signIns: [.automatic, .token], version: "0.23.6")
        #expect(BotModeStop.after(webapp, signInRefused: false, tokenNotFound: true) == .tokenWithheld)
        // A token that was read and then refused is a refusal; any other failure is retried.
        #expect(BotModeStop.after(webapp, signInRefused: true, tokenNotFound: true) == .refused)
        #expect(BotModeStop.after(webapp, signInRefused: false, tokenNotFound: false) == nil)
        // Only where signing in by itself was on offer; the gateway's API server stays wrongServer.
        #expect(BotModeStop.after(.backend(signIns: [.password], version: nil), signInRefused: false, tokenNotFound: true) == nil)
        #expect(BotModeStop.after(.apiServer, signInRefused: false, tokenNotFound: true) == .wrongServer)
    }

    @Test func showsTheBackendAddressAsTyped() throws {
        let link = BackendLink(url: try #require(URL(string: "http://studio.local:9119")), signIn: .token)
        #expect(link.displayAddress == "studio.local:9119")
        let https = BackendLink(url: try #require(URL(string: "https://hermes.example.com")), signIn: .password)
        #expect(https.displayAddress == "hermes.example.com")
    }
}
