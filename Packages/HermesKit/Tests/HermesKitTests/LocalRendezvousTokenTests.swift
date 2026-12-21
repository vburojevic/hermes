import Foundation
import Testing
@testable import HermesKit
#if os(macOS)
import Darwin
#endif

@Suite("Local rendezvous token")
struct LocalRendezvousTokenTests {
    @Test func identifiesLoopbackHosts() {
        #expect(LocalRendezvousToken.isLoopback(URL(string: "http://127.0.0.1:9119")!))
        #expect(LocalRendezvousToken.isLoopback(URL(string: "http://localhost:9119")!))
        #expect(LocalRendezvousToken.isLoopback(URL(string: "http://LOCALHOST:9119")!))
        #expect(LocalRendezvousToken.isLoopback(URL(string: "http://[::1]:9119")!))
        #expect(LocalRendezvousToken.isLoopback(URL(string: "https://localhost")!))

        #expect(!LocalRendezvousToken.isLoopback(URL(string: "http://192.168.1.5:9119")!))
        #expect(!LocalRendezvousToken.isLoopback(URL(string: "https://mac.tail1234.ts.net")!))
        #expect(!LocalRendezvousToken.isLoopback(URL(string: "http://example.com:9119")!))
        #expect(!LocalRendezvousToken.isLoopback(URL(string: "http://127.0.0.2:9119")!))
    }

    @Test func resolvesEffectivePort() {
        #expect(LocalRendezvousToken.effectivePort(for: URL(string: "http://127.0.0.1:9119")!) == 9119)
        #expect(LocalRendezvousToken.effectivePort(for: URL(string: "http://localhost")!) == 80)
        #expect(LocalRendezvousToken.effectivePort(for: URL(string: "https://localhost")!) == 443)
        #expect(LocalRendezvousToken.effectivePort(for: URL(string: "https://[::1]:8443")!) == 8443)
        #expect(LocalRendezvousToken.effectivePort(for: URL(string: "ftp://localhost")!) == nil)
    }

    #if os(macOS)
    @Test func lockDirectoryResolutionOrder() {
        let home = URL(fileURLWithPath: "/tmp/test-home", isDirectory: true)

        let override = LocalRendezvousToken.lockDirectory(
            environment: ["HERMES_GATEWAY_LOCK_DIR": "/var/tmp/custom-locks", "XDG_STATE_HOME": "/var/tmp/xdg"],
            homeDirectory: home
        )
        #expect(override.path == "/var/tmp/custom-locks")

        let xdg = LocalRendezvousToken.lockDirectory(
            environment: ["HERMES_GATEWAY_LOCK_DIR": "   ", "XDG_STATE_HOME": "/var/tmp/xdg"],
            homeDirectory: home
        )
        #expect(xdg.path == "/var/tmp/xdg/hermes/gateway-locks")

        let relativeXDG = LocalRendezvousToken.lockDirectory(
            environment: ["XDG_STATE_HOME": "relative/state"],
            homeDirectory: home
        )
        #expect(relativeXDG.path == "/tmp/test-home/.local/state/hermes/gateway-locks")

        let fallback = LocalRendezvousToken.lockDirectory(environment: [:], homeDirectory: home)
        #expect(fallback.path == "/tmp/test-home/.local/state/hermes/gateway-locks")
    }

    @Test(arguments: [
        "http://127.0.0.1:9119",
        "http://localhost:9119",
        "http://[::1]:9119",
    ])
    func readsValidHostServeTokenOnLoopback(urlString: String) throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "  secret-token_123 \n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: urlString)!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { $0 == 4242 }
        )
        #expect(token == "secret-token_123")
    }

    @Test func supportsDefaultSchemePorts() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 80, pid: 100)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "http-port-80\n", mode: 0o400)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { $0 == 100 }
        )
        #expect(token == "http-port-80")
    }

    @Test func fallsBackToHostDesktopServeWhenHostServePortDoesNotMatch() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9120, pid: 1001)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "other-port-token\n", mode: 0o600)
        try Self.writeRecord(in: dir, name: "host-desktop-serve.json", port: 9119, pid: 1002)
        try Self.writeToken(in: dir, name: "host-desktop-serve.token", content: "desktop-token\n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { $0 == 1001 || $0 == 1002 }
        )
        #expect(token == "desktop-token")
    }

    @Test func rejectsNonLoopbackHost() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://192.168.1.50:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test func rejectsPortMismatch() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9999")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test(arguments: [Int32(0), Int32(-5), Int32(4242)])
    func rejectsDeadOrNonPositivePID(pid: Int32) throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: pid)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in false }
        )
        #expect(token == nil)
    }

    @Test func rejectsWrongUID() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid() &+ 1,
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test(arguments: [mode_t(0o640), mode_t(0o644), mode_t(0o604), mode_t(0o620), mode_t(0o601)])
    func rejectsGroupOrWorldAccessibleTokenMode(mode: mode_t) throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: mode)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test func rejectsSymlinkedLockDirectory() throws {
        let parent = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let realDir = parent.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try Self.writeRecord(in: realDir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: realDir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        let linkDir = parent.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: linkDir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test func rejectsSymlinkedRecordFile() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("real-record.json")
        try Self.writeRecord(in: dir, name: "real-record.json", port: 9119, pid: 4242)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("host-serve.json"), withDestinationURL: target)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test func rejectsSymlinkedTokenFile() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "real-token", content: "secret-token\n", mode: 0o600)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("host-serve.token"),
            withDestinationURL: dir.appendingPathComponent("real-token")
        )

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test(arguments: ["", "   \n", "has space", "line1\nline2", "bad\u{0007}ctrl", "bad\tchar"])
    func rejectsEmptyOrInvalidTokenCharacters(content: String) throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: content, mode: 0o600)

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test func rejectsNonRegularTokenEntry() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        let fakeTokenDir = dir.appendingPathComponent("host-serve.token", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTokenDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(token == nil)
    }

    @Test func rejectsConcurrentSwapOfRecordAndTokenToAnotherPort() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "token-port-9119\n", mode: 0o600)

        var swapped = false
        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in
                if !swapped {
                    swapped = true
                    // Simulate another server atomically replacing both record and token for a
                    // different port between validating record A and reading the token.
                    let recordTmp = dir.appendingPathComponent("host-serve.json.new")
                    let tokenTmp = dir.appendingPathComponent("host-serve.token.new")
                    try? Data(#"{"port":9999,"pid":5151,"role":"serve"}"#.utf8).write(to: recordTmp)
                    try? Data("token-port-9999\n".utf8).write(to: tokenTmp)
                    _ = chmod(tokenTmp.path, 0o600)
                    _ = rename(recordTmp.path, dir.appendingPathComponent("host-serve.json").path)
                    _ = rename(tokenTmp.path, dir.appendingPathComponent("host-serve.token").path)
                }
                return true
            }
        )
        #expect(swapped)
        #expect(token == nil)
    }

    @Test func rejectsInPlaceRecordOverwriteAcrossTokenRead() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "token-port-9119\n", mode: 0o600)

        var overwritten = false
        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in
                if !overwritten {
                    overwritten = true
                    // In-place overwrite preserves the inode while changing the port.
                    let recordURL = dir.appendingPathComponent("host-serve.json")
                    if let handle = try? FileHandle(forWritingTo: recordURL) {
                        try? handle.truncate(atOffset: 0)
                        try? handle.write(contentsOf: Data(#"{"port":9999,"pid":4242,"role":"serve"}"#.utf8))
                        try? handle.close()
                    }
                    try? Self.writeToken(in: dir, name: "host-serve.token", content: "token-port-9999\n", mode: 0o600)
                }
                return true
            }
        )
        #expect(overwritten)
        #expect(token == nil)
    }

    @Test func rejectsProcessThatExitsDuringTokenRead() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.writeRecord(in: dir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: dir, name: "host-serve.token", content: "secret-token\n", mode: 0o600)

        var checks = 0
        let token = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: dir,
            uid: getuid(),
            isProcessAlive: { _ in
                checks += 1
                return checks == 1
            }
        )
        #expect(checks == 2)
        #expect(token == nil)
    }

    @Test func hermesHomeResolutionOrder() {
        let home = URL(fileURLWithPath: "/tmp/test-home", isDirectory: true)
        let override = LocalRendezvousToken.hermesHomeDirectory(
            environment: ["HERMES_HOME": "/var/tmp/custom-hermes"],
            homeDirectory: home
        )
        #expect(override.path == "/var/tmp/custom-hermes")

        let relative = LocalRendezvousToken.hermesHomeDirectory(
            environment: ["HERMES_HOME": "relative/hermes"],
            homeDirectory: home
        )
        #expect(relative.path == "/tmp/test-home/.hermes")

        let fallback = LocalRendezvousToken.hermesHomeDirectory(environment: [:], homeDirectory: home)
        #expect(fallback.path == "/tmp/test-home/.hermes")
    }

    @Test func readsValidWebappSessionTokenAndFallsBackOnLoopback() throws {
        let lockDir = try Self.makeTempDir()
        let hermesHome = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: lockDir)
            try? FileManager.default.removeItem(at: hermesHome)
        }
        let webappDir = hermesHome.appendingPathComponent("webapp", isDirectory: true)
        try FileManager.default.createDirectory(at: webappDir, withIntermediateDirectories: true)
        try Self.writeToken(in: webappDir, name: "session-token", content: "persistent_webapp_token_43chars_ok\n", mode: 0o600)

        #expect(LocalRendezvousToken.readWebappToken(hermesHome: hermesHome, uid: getuid()) == "persistent_webapp_token_43chars_ok")

        // Loopback port without a host-serve record falls back to webapp/session-token.
        let fallback = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9120")!,
            lockDirectory: lockDir,
            webappHome: hermesHome,
            uid: getuid(),
            isProcessAlive: { _ in false }
        )
        #expect(fallback == "persistent_webapp_token_43chars_ok")

        // Exact host-serve port match still wins over webapp/session-token.
        try Self.writeRecord(in: lockDir, name: "host-serve.json", port: 9119, pid: 4242)
        try Self.writeToken(in: lockDir, name: "host-serve.token", content: "serve-9119-token\n", mode: 0o600)
        let exact = LocalRendezvousToken.read(
            for: URL(string: "http://127.0.0.1:9119")!,
            lockDirectory: lockDir,
            webappHome: hermesHome,
            uid: getuid(),
            isProcessAlive: { $0 == 4242 }
        )
        #expect(exact == "serve-9119-token")

        // Non-loopback hosts never read webapp/session-token.
        let remote = LocalRendezvousToken.read(
            for: URL(string: "https://mac.tail1234.ts.net")!,
            lockDirectory: lockDir,
            webappHome: hermesHome,
            uid: getuid(),
            isProcessAlive: { _ in true }
        )
        #expect(remote == nil)
    }

    @Test func rejectsWebappTokenWithUnsafePermissionsOrSymlink() throws {
        let hermesHome = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: hermesHome) }
        let webappDir = hermesHome.appendingPathComponent("webapp", isDirectory: true)
        try FileManager.default.createDirectory(at: webappDir, withIntermediateDirectories: true)

        try Self.writeToken(in: webappDir, name: "session-token", content: "too-open-token\n", mode: 0o644)
        #expect(LocalRendezvousToken.readWebappToken(hermesHome: hermesHome, uid: getuid()) == nil)

        try Self.writeToken(in: webappDir, name: "session-token", content: "owner-only-token\n", mode: 0o600)
        #expect(LocalRendezvousToken.readWebappToken(hermesHome: hermesHome, uid: getuid() &+ 1) == nil)

        // Symlinked session-token is refused.
        let target = hermesHome.appendingPathComponent("real-token")
        try Data("symlink-token\n".utf8).write(to: target)
        #expect(chmod(target.path, 0o600) == 0)
        let link = webappDir.appendingPathComponent("session-token")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(LocalRendezvousToken.readWebappToken(hermesHome: hermesHome, uid: getuid()) == nil)
    }

    // MARK: Helpers

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hermes-rendezvous-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeRecord(in dir: URL, name: String, port: Int, pid: Int32) throws {
        let payload = #"{"port":\#(port),"pid":\#(pid),"role":"serve"}"# + "\n"
        try Data(payload.utf8).write(to: dir.appendingPathComponent(name))
    }

    private static func writeToken(in dir: URL, name: String, content: String, mode: mode_t) throws {
        let url = dir.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        #expect(chmod(url.path, mode) == 0)
    }
    #endif
}
