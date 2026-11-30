import Foundation
import HermesPush
import Testing

/// A Live Activity's tap opens its chat through `<scheme>://chat?gateway=&session=`
/// (`docs/notifications.md` §4). Any app or page can send the link, so it reads only the two ids,
/// in the app's own schemes.
@Suite("Chat link")
struct ChatLinkTests {
    private let schemes: Set<String> = ["hermesapp", "hermesapp-dev"]
    private let gateway = UUID(uuidString: "6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B")!

    @Test("A link reads back as it was built, in either scheme", arguments: ["hermesapp", "hermesapp-dev"])
    func roundTrip(scheme: String) {
        let link = ChatLink(gateway: gateway, session: "20261128_101500_ab12cd")
        let url = link.url(scheme: scheme)
        #expect(url.scheme == scheme)
        #expect(url.host() == "chat")
        #expect(ChatLink(url: url, acceptedSchemes: schemes) == link)
    }

    @Test("A session id with characters a query uses reads back whole")
    func encodedSession() {
        let session = "sess a&b=c+d/e?f#g%h✓"
        let url = ChatLink(gateway: gateway, session: session).url(scheme: "hermesapp")
        #expect(ChatLink(url: url, acceptedSchemes: schemes)?.session == session)
    }

    @Test("The link carries the two ids and nothing else")
    func onlyTwoItems() throws {
        let url = ChatLink(gateway: gateway, session: "sess_1").url(scheme: "hermesapp-dev")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["gateway", "session"])
        #expect(items.first?.value == gateway.uuidString)
        #expect(url.path().isEmpty)
    }

    @Test("A scheme in capitals is still the app's own")
    func schemeCase() {
        let url = URL(string: "HermesApp://chat?gateway=\(gateway.uuidString)&session=sess_1")!
        #expect(ChatLink(url: url, acceptedSchemes: schemes) == ChatLink(gateway: gateway, session: "sess_1"))
    }

    @Test("Items it doesn't know are ignored")
    func extraItems() {
        let url = URL(string: "hermesapp://chat?gateway=\(gateway.uuidString)&send=hello&session=sess_1&approve=1")!
        #expect(ChatLink(url: url, acceptedSchemes: schemes) == ChatLink(gateway: gateway, session: "sess_1"))
    }

    @Test("Anything but the app's own chat link with both ids is refused", arguments: [
        "otherapp://chat?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B&session=sess_1",
        "https://chat?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B&session=sess_1",
        "file://chat?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B&session=sess_1",
        "hermesapp://board?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B&session=sess_1",
        "hermesapp://connect?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B&session=sess_1",
        "hermesapp://chat?session=sess_1",
        "hermesapp://chat?gateway=not-a-uuid&session=sess_1",
        "hermesapp://chat?gateway=&session=sess_1",
        "hermesapp://chat?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B",
        "hermesapp://chat?gateway=6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B&session=",
        "hermesapp://chat",
    ])
    func refused(link: String) throws {
        let url = try #require(URL(string: link))
        #expect(ChatLink(url: url, acceptedSchemes: schemes) == nil)
    }
}
