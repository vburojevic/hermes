import Foundation
#if os(macOS)
import Darwin
#endif

/// Reads the live same-user rendezvous session token that Hermes Agent 1.0+ (`hermes dashboard` /
/// `hermes serve`) writes beside its host lock record on macOS loopback (`gateway/host_rendezvous.py`).
///
/// Fails closed on every security check: non-loopback hosts, symlinks, non-regular files, wrong UID,
/// group/other permissions on the token file, port mismatch, dead PIDs, and malformed tokens all
/// return `nil`. Never reads `~/.hermes/.env` or any user configuration file.
public enum LocalRendezvousToken {
    /// Whether `url` points to this machine over loopback (`127.0.0.1`, `localhost`, `::1`).
    public static func isLoopback(_ url: URL) -> Bool {
        let host = (url.host(percentEncoded: false) ?? "").lowercased()
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    /// The TCP port `url` connects to: explicit port when present, else 80 for `http` or 443 for `https`.
    public static func effectivePort(for url: URL) -> Int? {
        if let port = url.port {
            return (1...65535).contains(port) ? port : nil
        }
        switch url.scheme?.lowercased() {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    #if os(macOS)
    private struct RendezvousRecord: Decodable {
        let port: Int
        let pid: pid_t
    }

    private static let candidates: [(record: String, token: String)] = [
        ("host-serve.json", "host-serve.token"),
        ("host-desktop-serve.json", "host-desktop-serve.token"),
    ]

    private static let maxRecordBytes = 64 * 1024
    private static let maxTokenBytes = 4096

    /// Resolves the gateway lock directory matching `hermes-agent`'s `gateway/status.py:_get_lock_dir()`:
    /// `HERMES_GATEWAY_LOCK_DIR` if non-empty, else `XDG_STATE_HOME` (only if absolute) +
    /// `/hermes/gateway-locks`, else `<homeDirectory>/.local/state/hermes/gateway-locks`.
    static func lockDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = environment["HERMES_GATEWAY_LOCK_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let xdg = environment["XDG_STATE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("hermes/gateway-locks", isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".local/state/hermes/gateway-locks", isDirectory: true)
    }

    /// Resolves the Hermes home directory (`HERMES_HOME` if non-empty and absolute, else
    /// `<homeDirectory>/.hermes`) so macOS loopback can read Hermes 1.0's user-only Webapp
    /// session token (`webapp/session-token`, never `.env` or `config.yaml`).
    static func hermesHomeDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = environment["HERMES_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".hermes", isDirectory: true)
    }

    private struct ValidatedFile {
        let data: Data
        let dev: dev_t
        let ino: ino_t
    }

    /// Reads the live same-user rendezvous session token for `url`, or `nil` if unavailable or invalid.
    /// Falls back to Hermes 1.0's persistent user-only Webapp session token (`webapp/session-token`)
    /// when no `host-serve`/`host-desktop-serve` record matches `url`'s loopback port.
    public static func read(for url: URL) -> String? {
        read(
            for: url,
            lockDirectory: lockDirectory(),
            webappHome: hermesHomeDirectory(),
            uid: getuid(),
            isProcessAlive: defaultIsProcessAlive
        )
    }

    /// Reads Hermes 1.0's persistent user-only Webapp session token (`<hermesHome>/webapp/session-token`),
    /// enforcing the same symlink, ownership, and `0600` permission checks as `host-serve.token`.
    public static func readWebappToken() -> String? {
        readWebappToken(hermesHome: hermesHomeDirectory(), uid: getuid())
    }

    static func readWebappToken(hermesHome: URL, uid: uid_t) -> String? {
        var webappPath = hermesHome.appendingPathComponent("webapp", isDirectory: true).path
        while webappPath.count > 1 && webappPath.hasSuffix("/") {
            webappPath.removeLast()
        }

        var dirStat = stat()
        guard lstat(webappPath, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              dirStat.st_uid == uid else { return nil }

        let dirFD = open(webappPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return nil }
        defer { close(dirFD) }

        var openDirStat = stat()
        guard fstat(dirFD, &openDirStat) == 0,
              (openDirStat.st_mode & S_IFMT) == S_IFDIR,
              openDirStat.st_uid == uid,
              openDirStat.st_dev == dirStat.st_dev,
              openDirStat.st_ino == dirStat.st_ino else { return nil }

        guard let tokenFile = readRegularFile(
            in: dirFD, name: "session-token", uid: uid, requireOwnerOnly: true, maxBytes: maxTokenBytes
        ),
              let token = validatedToken(from: tokenFile.data) else { return nil }

        var tokenAfterStat = stat()
        guard fstatat(dirFD, "session-token", &tokenAfterStat, AT_SYMLINK_NOFOLLOW) == 0,
              (tokenAfterStat.st_mode & S_IFMT) == S_IFREG,
              tokenAfterStat.st_uid == uid,
              (tokenAfterStat.st_mode & 0o077) == 0,
              tokenAfterStat.st_dev == tokenFile.dev,
              tokenAfterStat.st_ino == tokenFile.ino else { return nil }

        return token
    }

    static func read(
        for url: URL,
        lockDirectory: URL,
        webappHome: URL? = nil,
        uid: uid_t,
        isProcessAlive: (pid_t) -> Bool
    ) -> String? {
        guard isLoopback(url), let targetPort = effectivePort(for: url) else { return nil }

        // Strip trailing slashes before `lstat`: POSIX `lstat` follows a symlink when given a trailing `/`.
        var dirPath = lockDirectory.path
        while dirPath.count > 1 && dirPath.hasSuffix("/") {
            dirPath.removeLast()
        }

        var dirStat = stat()
        if lstat(dirPath, &dirStat) == 0,
           (dirStat.st_mode & S_IFMT) == S_IFDIR,
           dirStat.st_uid == uid {
            let dirFD = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if dirFD >= 0 {
                defer { close(dirFD) }

                var openDirStat = stat()
                if fstat(dirFD, &openDirStat) == 0,
                   (openDirStat.st_mode & S_IFMT) == S_IFDIR,
                   openDirStat.st_uid == uid,
                   openDirStat.st_dev == dirStat.st_dev,
                   openDirStat.st_ino == dirStat.st_ino {
                    let decoder = JSONDecoder()
                    for candidate in candidates {
                        guard let recordBefore = readRegularFile(
                            in: dirFD, name: candidate.record, uid: uid, requireOwnerOnly: false, maxBytes: maxRecordBytes
                        ) else { continue }
                        guard let record = try? decoder.decode(RendezvousRecord.self, from: recordBefore.data),
                              record.port == targetPort,
                              record.pid > 0,
                              isProcessAlive(record.pid) else { continue }
                        guard let tokenFile = readRegularFile(
                            in: dirFD, name: candidate.token, uid: uid, requireOwnerOnly: true, maxBytes: maxTokenBytes
                        ),
                              let token = validatedToken(from: tokenFile.data) else { continue }

                        // Revalidate the record's identity, contents, token identity, and PID liveness across
                        // the token read so a concurrent restart cannot pair record A's port/PID with server B's token.
                        guard let recordAfter = readRegularFile(
                            in: dirFD, name: candidate.record, uid: uid, requireOwnerOnly: false, maxBytes: maxRecordBytes
                        ),
                              recordAfter.dev == recordBefore.dev,
                              recordAfter.ino == recordBefore.ino,
                              recordAfter.data == recordBefore.data else { continue }
                        var tokenAfterStat = stat()
                        guard fstatat(dirFD, candidate.token, &tokenAfterStat, AT_SYMLINK_NOFOLLOW) == 0,
                              (tokenAfterStat.st_mode & S_IFMT) == S_IFREG,
                              tokenAfterStat.st_uid == uid,
                              (tokenAfterStat.st_mode & 0o077) == 0,
                              tokenAfterStat.st_dev == tokenFile.dev,
                              tokenAfterStat.st_ino == tokenFile.ino else { continue }
                        guard isProcessAlive(record.pid) else { continue }

                        return token
                    }
                }
            }
        }

        if let webappHome {
            return readWebappToken(hermesHome: webappHome, uid: uid)
        }
        return nil
    }

    private static func readRegularFile(
        in dirFD: Int32,
        name: String,
        uid: uid_t,
        requireOwnerOnly: Bool,
        maxBytes: Int
    ) -> ValidatedFile? {
        var entryStat = stat()
        guard fstatat(dirFD, name, &entryStat, AT_SYMLINK_NOFOLLOW) == 0,
              (entryStat.st_mode & S_IFMT) == S_IFREG,
              entryStat.st_uid == uid,
              entryStat.st_size > 0,
              entryStat.st_size <= off_t(maxBytes) else { return nil }
        if requireOwnerOnly, (entryStat.st_mode & 0o077) != 0 { return nil }

        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var openStat = stat()
        guard fstat(fd, &openStat) == 0,
              (openStat.st_mode & S_IFMT) == S_IFREG,
              openStat.st_uid == uid,
              openStat.st_dev == entryStat.st_dev,
              openStat.st_ino == entryStat.st_ino else { return nil }
        if requireOwnerOnly, (openStat.st_mode & 0o077) != 0 { return nil }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            if data.count + count > maxBytes { return nil }
            data.append(contentsOf: buffer[0..<count])
        }
        guard !data.isEmpty else { return nil }
        return ValidatedFile(data: data, dev: openStat.st_dev, ino: openStat.st_ino)
    }

    private static func validatedToken(from data: Data) -> String? {
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else { return nil }
        return trimmed
    }

    private static func defaultIsProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
    #endif
}
