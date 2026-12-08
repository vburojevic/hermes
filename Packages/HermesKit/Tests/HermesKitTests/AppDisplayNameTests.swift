import Foundation
import HermesPush
import Testing

struct AppDisplayNameTests {
    @Test(arguments: [
        ("", "Example App", "Example App"),
        ("Example App", "Example App Dev", "Example App"),
        ("Example App", "Example App Requests", "Example App"),
        ("", "", "Hermes"),
    ])
    func readsTheAppName(copyName: String, bundleName: String, expected: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DisplayName-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = ["HermesAppDisplayName": copyName, "CFBundleDisplayName": bundleName]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: folder.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(url: folder))
        #expect(AppDisplayName.name(in: bundle) == expected)
    }
}
