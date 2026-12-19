import Darwin
import Foundation

/// Whether Tailscale is up on this device (`docs/errors.md` §3.1, `chk.tailscale`). Any tunnel
/// is a `utun`, and a Mac always has a few, so a tunnel alone says nothing: Tailscale is up when
/// a `utun` holds a tailnet address, in 100.64.0.0/10 or fd7a:115c:a1e0::/48.
public enum TailscaleInterface {
    public static func isUp() -> Bool {
        isUp(addresses())
    }

    /// The decision, over each interface's name and numeric address.
    public static func isUp(_ addresses: [(name: String, address: String)]) -> Bool {
        addresses.contains { $0.name.hasPrefix("utun") && isTailnetAddress($0.address) }
    }

    /// This device's own tailnet address, IPv4 first: what another device on the tailnet reaches
    /// it at (`docs/connecting-and-voice.md` §2.1). Nil while Tailscale is off.
    public static func ownAddress() -> String? {
        ownAddress(addresses())
    }

    /// The decision, over each interface's name and numeric address.
    public static func ownAddress(_ addresses: [(name: String, address: String)]) -> String? {
        let tailnet = addresses.filter { $0.name.hasPrefix("utun") && isTailnetAddress($0.address) }.map(\.address)
        return tailnet.first { !$0.contains(":") } ?? tailnet.first
    }

    static func isTailnetAddress(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let host = UInt32(bigEndian: v4.s_addr)
            return host & 0xFFC0_0000 == 0x6440_0000
        }
        var v6 = in6_addr()
        // A scoped address ("fe80::1%utun3") is link-local, never a tailnet address.
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0.prefix(6)) }
            return bytes == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]
        }
        return false
    }

    /// Every interface's numeric IPv4 and IPv6 addresses.
    static func addresses() -> [(name: String, address: String)] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [(name: String, address: String)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            found.append((String(cString: entry.pointee.ifa_name), text))
        }
        return found
    }
}
