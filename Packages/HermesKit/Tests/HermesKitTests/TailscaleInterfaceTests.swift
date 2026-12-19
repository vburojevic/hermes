import Testing
@testable import HermesKit

struct TailscaleInterfaceTests {
    @Test func aTunnelWithoutATailnetAddressIsNotTailscale() {
        // What a Mac with Tailscale off looks like: system tunnels with link-local addresses.
        let mac = [
            (name: "en0", address: "192.168.1.20"),
            (name: "utun0", address: "fe80::1%utun0"),
            (name: "utun1", address: "fe80::2%utun1"),
        ]
        #expect(!TailscaleInterface.isUp(mac))
    }

    @Test func aTunnelWithATailnetAddressIsTailscale() {
        #expect(TailscaleInterface.isUp([(name: "utun4", address: "100.101.102.103")]))
        #expect(TailscaleInterface.isUp([(name: "utun4", address: "fd7a:115c:a1e0::1234")]))
    }

    @Test func onlyTheTailnetRangeCounts() {
        #expect(TailscaleInterface.isTailnetAddress("100.64.0.1"))
        #expect(TailscaleInterface.isTailnetAddress("100.127.255.254"))
        #expect(!TailscaleInterface.isTailnetAddress("100.128.0.1"))
        #expect(!TailscaleInterface.isTailnetAddress("100.63.255.255"))
        #expect(!TailscaleInterface.isTailnetAddress("10.0.0.1"))
        #expect(!TailscaleInterface.isTailnetAddress("fd7a:115c:a1e1::1"))
        #expect(!TailscaleInterface.isTailnetAddress("fe80::1%utun3"))
    }

    @Test func aTailnetAddressOnAnotherInterfaceIsNotTailscale() {
        // Carrier-grade NAT hands out 100.64/10 too, on Wi-Fi or cellular, not on a tunnel.
        #expect(!TailscaleInterface.isUp([(name: "pdp_ip0", address: "100.70.1.2")]))
    }

    @Test func thisDevicesTailnetAddressPrefersIPv4() {
        let mac = [
            (name: "en0", address: "192.168.1.20"),
            (name: "pdp_ip0", address: "100.70.1.2"),
            (name: "utun0", address: "fe80::1%utun0"),
            (name: "utun12", address: "fd7a:115c:a1e0::3701:4632"),
            (name: "utun12", address: "100.101.102.103"),
        ]
        #expect(TailscaleInterface.ownAddress(mac) == "100.101.102.103")
        #expect(TailscaleInterface.ownAddress([(name: "utun3", address: "fd7a:115c:a1e0::1")]) == "fd7a:115c:a1e0::1")
        #expect(TailscaleInterface.ownAddress([(name: "en0", address: "192.168.1.20")]) == nil)
    }
}
