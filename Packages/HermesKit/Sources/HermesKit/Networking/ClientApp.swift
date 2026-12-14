import CryptoKit
import Foundation

/// Which Hermes app sends a turn, as the widgets plugin's `/app-widgets client` takes it
/// (`docs/widgets.md` §11): the app, its version, the system and the kind of device, and what it
/// draws. The plugin tells the model only how to format; it never grants anything.
///
/// It holds nothing that names a person or a device: no device name, no identifier and nothing
/// typed. The plugin checks each value against a short list or pattern and refuses anything else.
public struct ClientApp: Sendable, Hashable {
    public enum Device: String, Sendable, Hashable, CaseIterable {
        case iphone, ipad, mac

        /// The system's name as the plugin lists it: an iPad says iPadOS.
        public var os: String {
            switch self {
            case .iphone: "iOS"
            case .ipad: "iPadOS"
            case .mac: "macOS"
            }
        }
    }

    /// What the app draws in a reply, in the plugin's words (`CLIENT_RENDERS` in its `core.py`).
    public enum Render: String, Sendable, Hashable, CaseIterable {
        case widgets
        case gatewayFileImages = "gateway-file-images"
        case markdown, code, tables
        // Plugin 1.7.0 added the rest; 1.6.x refuses the whole command for any of them.
        case gatewayFileVideos = "gateway-file-videos"
        case gatewayFiles = "gateway-files"
        case documents, math, mermaid, svg, preview
        case linkCards = "link-cards"

        /// Not one of the five every plugin from 1.6.0 on knows.
        public var isRichMedia: Bool {
            switch self {
            case .widgets, .gatewayFileImages, .markdown, .code, .tables: false
            default: true
            }
        }
    }

    public static let id = "hermes-app"
    /// The first plugin that takes the rich-media render names and drops names it doesn't know.
    public static let richMediaVersion = "1.7.0"
    /// Everything but widgets, which the gateway's widget store answers for (`WidgetStore`).
    public static let alwaysRenders: [Render] = Render.allCases.filter { $0 != .widgets }

    public let version: String
    public let build: String
    public let device: Device
    public let osVersion: String
    public let renders: [Render]

    public init(version: String, build: String, device: Device, osVersion: String, renders: [Render]) {
        self.version = version
        self.build = build
        self.device = device
        self.osVersion = osVersion
        // In the plugin's order, each once: it refuses a list that repeats one.
        self.renders = Render.allCases.filter(renders.contains)
    }

    /// This client as a 1.6.x plugin takes it: without the rich-media render names.
    public var withoutRichMedia: ClientApp {
        ClientApp(version: version, build: build, device: device, osVersion: osVersion, renders: renders.filter { !$0.isRichMedia })
    }

    /// "26.1", or "26.1.2" when there is a patch.
    public static func osVersion(_ version: OperatingSystemVersion) -> String {
        let parts = [version.majorVersion, version.minorVersion] + (version.patchVersion > 0 ? [version.patchVersion] : [])
        return parts.map(String.init).joined(separator: ".")
    }

    /// The `client` object of `/app-widgets client`.
    public var json: [String: JSONValue] {
        [
            "id": .string(Self.id),
            "version": .string(version),
            "build": .string(build),
            "os": .string(device.os),
            "os_version": .string(osVersion),
            "device": .string(device.rawValue),
            "renders": .array(renders.map { .string($0.rawValue) }),
        ]
    }

    /// The hash the plugin matches a turn by: SHA-256 of the text's UTF-8 bytes exactly as it goes
    /// to `prompt.submit`, nothing trimmed or normalised, as lowercase hex
    /// (`Tools/hermes-app-widgets/tests/client_vectors.json`).
    public static func textHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Which profiles of one gateway can't be told the client (`docs/widgets.md` §11): a plugin older
/// than 1.6.0 doesn't know the command, and a profile without the plugin has no such command
/// (4018, or 4001 `unsupported_command` on a session authority). Those aren't asked again every
/// turn, only once the plugin may have changed (an install, an update, a new connection). A 1.6.x
/// plugin is told the client without the rich-media render names, which it would refuse.
public struct ClientAnnouncements: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case announced
        /// Told without the rich-media render names, after the plugin refused them: older than 1.7.0.
        case announcedWithoutRichMedia
        /// The plugin is missing or older than 1.6.0.
        case unsupported
        /// Anything else (a timeout, a refusal, a dropped socket): the turn goes on, and the next asks again.
        case failed
    }

    private var unsupported: Set<String> = []
    /// Profiles whose plugin refused the rich-media render names.
    private var withoutRichMedia: Set<String> = []

    public init() {}

    public func shouldAnnounce(profile: String?) -> Bool {
        !unsupported.contains(Self.key(profile))
    }

    /// What `profile`'s plugin is told: `client` whole, or without the rich-media render names
    /// where the survey read a plugin older than 1.7.0 (`pluginVersion`) or it refused them before.
    /// A version nobody read gets the whole client, and a refusal falls back
    /// (`AppWidgetsClient.announceClientFallingBack`).
    public func client(_ client: ClientApp, profile: String?, pluginVersion: String?) -> ClientApp {
        let older = pluginVersion.map { !AppPlugin.version($0, isAtLeast: ClientApp.richMediaVersion) } ?? false
        return older || withoutRichMedia.contains(Self.key(profile)) ? client.withoutRichMedia : client
    }

    public mutating func record(_ outcome: Outcome, profile: String?) {
        switch outcome {
        case .unsupported: unsupported.insert(Self.key(profile))
        case .announced: unsupported.remove(Self.key(profile))
        case .announcedWithoutRichMedia:
            unsupported.remove(Self.key(profile))
            withoutRichMedia.insert(Self.key(profile))
        case .failed: break
        }
    }

    /// The plugin may have changed: every profile is asked again, with every render name.
    public mutating func forgetUnsupported() {
        unsupported.removeAll()
        withoutRichMedia.removeAll()
    }

    /// A 1.6.x plugin's refusal of a render name it doesn't know (`client.renders must list …`).
    public static func refusesRenders(_ error: any Error) -> Bool {
        guard case .refused(let message)? = error as? AppWidgetsClient.Failure else { return false }
        return message.hasPrefix("client.renders")
    }

    public static func outcome(of error: any Error) -> Outcome {
        switch error as? AppWidgetsClient.Failure {
        case .notInstalled?:
            return .unsupported
        case .refused(let message)? where message.hasPrefix("unknown command"):
            return .unsupported
        default:
            return .failed
        }
    }

    private static func key(_ profile: String?) -> String {
        profile ?? "default"
    }
}
