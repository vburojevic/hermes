import Foundation
@testable import HermesKit
import Testing

@Suite("This machine")
struct ThisMachineTests {
    let names: Set<String> = ["studio-mac", "studio-mac.local", "Studio-Mac.home.lan"]
    let addresses: Set<String> = ["127.0.0.1", "192.168.1.20", "fe80::1c2b:3d4e%en0", "fd7a:115c:a1e0::5", "::1"]

    @Test func loopbackIsAlwaysThisMachine() {
        for host in ["localhost", "localhost.", "127.0.0.1", "0.0.0.0", "::1", "[::1]", "app.localhost"] {
            #expect(ThisMachine.matches(host: host, names: [], addresses: []))
        }
    }

    @Test func itsOwnNamesMatch() {
        #expect(ThisMachine.matches(host: "studio-mac.local", names: names, addresses: addresses))
        #expect(ThisMachine.matches(host: "STUDIO-MAC.LOCAL", names: names, addresses: addresses))
        #expect(ThisMachine.matches(host: "studio-mac.local.", names: names, addresses: addresses))
        #expect(ThisMachine.matches(host: "studio-mac.home.lan", names: names, addresses: addresses))
    }

    @Test func aTailnetNameStartingWithItsNameMatches() {
        #expect(ThisMachine.matches(host: "studio-mac.tail1234.ts.net", names: names, addresses: addresses))
        #expect(!ThisMachine.matches(host: "studio-mini.tail1234.ts.net", names: names, addresses: addresses))
    }

    @Test func itsOwnAddressesMatch() {
        #expect(ThisMachine.matches(host: "192.168.1.20", names: names, addresses: addresses))
        #expect(ThisMachine.matches(host: "[fd7a:115c:a1e0::5]", names: names, addresses: addresses))
        #expect(ThisMachine.matches(host: "fe80::1c2b:3d4e", names: names, addresses: addresses))
        #expect(ThisMachine.matches(host: "[fe80::1c2b:3d4e%en0]", names: names, addresses: addresses))
    }

    @Test func anotherMachineDoesNot() {
        #expect(!ThisMachine.matches(host: "build-box.local", names: names, addresses: addresses))
        #expect(!ThisMachine.matches(host: "192.168.1.21", names: names, addresses: addresses))
        #expect(!ThisMachine.matches(host: "fd7a:115c:a1e0::6", names: names, addresses: addresses))
        #expect(!ThisMachine.matches(host: "", names: names, addresses: addresses))
    }

    /// An address's first part is a number, never a machine's name, even when a name looks like one.
    @Test func anAddressIsNeverMatchedByItsFirstPart() {
        #expect(!ThisMachine.matches(host: "192.168.1.21", names: ["192"], addresses: []))
        #expect(ThisMachine.isAddress("10.0.0.1"))
        #expect(ThisMachine.isAddress("fe80::1"))
        #expect(!ThisMachine.isAddress("studio-mac.local"))
        #expect(!ThisMachine.isAddress("1.2.3"))
    }
}
