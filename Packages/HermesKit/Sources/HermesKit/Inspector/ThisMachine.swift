import Foundation

/// Whether a gateway's host is this very machine, so its localhost is ours (docs/inspector.md §3).
/// The app gathers the machine's own names and addresses from the system; the matching lives here
/// so it can be tested without them.
public enum ThisMachine {
    /// - Parameters:
    ///   - host: The gateway's host, as its address gives it (`studio-mac.local`, `192.168.1.20`,
    ///     `[fe80::1%en0]`, `studio-mac.tail1234.ts.net`).
    ///   - names: This machine's names (its host name, its Bonjour name with and without `.local`).
    ///   - addresses: This machine's interface addresses, as numbers.
    public static func matches(host: String, names: Set<String>, addresses: Set<String>) -> Bool {
        if PreviewTarget.isLocalHost(host) { return true }
        var bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bare.hasSuffix(".") { bare.removeLast() }
        guard !bare.isEmpty else { return false }
        if PreviewTarget.isLocalHost(bare) { return true }
        if isAddress(bare) {
            let own = Set(addresses.map { $0.lowercased() })
            let unzoned = bare.split(separator: "%", maxSplits: 1).first.map(String.init) ?? bare
            return own.contains(bare) || own.contains(unzoned)
                || own.contains { $0.split(separator: "%", maxSplits: 1).first.map(String.init) == unzoned }
        }
        let own = Set(names.map { $0.lowercased() }.filter { !$0.isEmpty })
        if own.contains(bare) { return true }
        // A tailnet name starts with the machine's own name (`studio-mac.tail1234.ts.net`).
        let theirs = firstLabel(bare)
        return !theirs.isEmpty && own.contains { firstLabel($0) == theirs }
    }

    /// An IPv4 or IPv6 number rather than a name, whose first part says nothing about the machine.
    static func isAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private static func firstLabel(_ name: String) -> String {
        name.split(separator: ".").first.map(String.init) ?? ""
    }
}
