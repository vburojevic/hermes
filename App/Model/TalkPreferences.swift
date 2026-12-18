import Foundation
import HermesKit
import HermesMarkdown
import SwiftUI

/// Settings → Voice & Audio, the rows kept on this device (`docs/voice.md` §6). The Bot's voice
/// lives in its gateway profile instead.
enum TalkPreferences {
    enum Key {
        static let engine = "talk.engine"
        static let useHermesVoiceOnThisDevice = "talk.useHermesVoiceOnThisDevice"
        static let pause = "talk.pause"
        static let replies = "voice.replies"
        static let raiseToListen = "voice.raiseToListen"
        static let studioMic = "voice.studioMic"
        static let listenSpeed = "listen.speed"
        static let codeAndTables = "voice.codeAndTables"
        static let transcribeOn = "voice.transcribeOn"
        static let language = "voice.language"
        static let sounds = "voice.sounds"
        static let heyHermes = "voice.heyHermes"
        static let workingSound = "talk.workingSound"
        static let endByVoice = "talk.endByVoice"
        static let realtimeExplained = "talk.realtimeExplained"
    }

    enum EngineChoice: String, CaseIterable, Identifiable {
        case realtime, hermesVoice
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .realtime: "Realtime"
            case .hermesVoice: "Hermes Voice"
            }
        }
    }

    /// When a reply comes with its own audio strip (Voice replies).
    enum Replies: String, CaseIterable, Identifiable {
        case whenISpeak, always, never
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .whenISpeak: "When I Speak"
            case .always: "Always"
            case .never: "Never"
            }
        }
    }

    enum TranscribeOn: String, CaseIterable, Identifiable {
        case device, gateway
        var id: String { rawValue }
    }

    private static var defaults: UserDefaults { .standard }

    static var engine: EngineChoice {
        EngineChoice(rawValue: defaults.string(forKey: Key.engine) ?? "") ?? .realtime
    }

    /// Per-device override (`docs/voice.md` §6.2): on skips live voice on this device only,
    /// leaving the profile's server `voice.voice_chat_mode` untouched.
    static var useHermesVoiceOnThisDevice: Bool {
        if defaults.object(forKey: Key.useHermesVoiceOnThisDevice) != nil {
            return defaults.bool(forKey: Key.useHermesVoiceOnThisDevice)
        }
        return defaults.string(forKey: Key.engine) == EngineChoice.hermesVoice.rawValue
    }

    static func liveExplainedKey(for engine: VoiceLiveEngine) -> String {
        "\(Key.realtimeExplained).\(engine.rawValue)"
    }

    static var pause: Endpointer.Pause {
        Endpointer.Pause(rawValue: defaults.string(forKey: Key.pause) ?? "") ?? .normal
    }

    static var replies: Replies {
        Replies(rawValue: defaults.string(forKey: Key.replies) ?? "") ?? .whenISpeak
    }

    static var raiseToListen: Bool { defaults.object(forKey: Key.raiseToListen) as? Bool ?? true }
    static var studioMic: Bool { defaults.object(forKey: Key.studioMic) as? Bool ?? true }

    /// The stored speed, snapped to a step. A launch argument (`-listen.speed 1.25`) arrives as
    /// text, which `double(forKey:)` reads too.
    static var listenSpeed: Double {
        ListenSpeed.snapped(defaults.object(forKey: Key.listenSpeed) == nil ? nil : defaults.double(forKey: Key.listenSpeed))
    }

    static var codeAndTables: SpokenDetail {
        SpokenDetail(rawValue: defaults.string(forKey: Key.codeAndTables) ?? "") ?? .describe
    }

    static var transcribeOn: TranscribeOn {
        TranscribeOn(rawValue: defaults.string(forKey: Key.transcribeOn) ?? "") ?? .device
    }

    /// The language to transcribe in; `nil` follows the device.
    static var language: Locale? {
        defaults.string(forKey: Key.language).map(Locale.init(identifier:))
    }

    static var sounds: Bool { defaults.object(forKey: Key.sounds) as? Bool ?? true }
    static var heyHermes: Bool { defaults.bool(forKey: Key.heyHermes) }
    /// A quiet pulse while Hermes works in a call; silent with Sounds and haptics off too.
    static var workingSound: Bool { sounds && isOn(Key.workingSound) }
    /// “Hang up”, “bye for now” and other closings end the call (`EndCallIntent`).
    static var endByVoice: Bool { isOn(Key.endByVoice) }

    /// On unless turned off. A launch argument (`-talk.endByVoice NO`) arrives as text, which
    /// `bool(forKey:)` reads too.
    private static func isOn(_ key: String) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}

/// The one speed Listen and voice messages play at (`docs/voice.md` §2, §3, §6). The speed
/// button, Now Playing and Settings → Voice & Audio → Speed all change it here, so a change from
/// any of them reaches the others, and a reading or clip that's playing, at once.
@MainActor
@Observable
final class ListenSpeedSetting {
    static let shared = ListenSpeedSetting()

    var rate: Double {
        didSet {
            // Now Playing can ask for any speed: it gets the nearest step.
            let snapped = ListenSpeed.snapped(rate)
            if snapped != rate { rate = snapped }
            UserDefaults.standard.set(rate, forKey: TalkPreferences.Key.listenSpeed)
        }
    }

    private init() {
        rate = TalkPreferences.listenSpeed
    }

    /// A tap on the speed button: the next step, from 2× back to 1×.
    func step() {
        rate = ListenSpeed.next(after: rate)
    }
}

/// Voice replies (`docs/voice.md` §2) as a value that changes only when the setting does, for
/// views that redraw with it. Read through `@AppStorage`, every write to the app's settings (a
/// saved draft, a moved window) redrew the whole transcript.
@MainActor
@Observable
final class VoiceRepliesSetting {
    static let shared = VoiceRepliesSetting()

    private(set) var setting: VoiceReplies.Setting
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    private init() {
        setting = Self.stored
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        let now = Self.stored
        if now != setting { setting = now }
    }

    private static var stored: VoiceReplies.Setting {
        VoiceReplies.Setting(rawValue: UserDefaults.standard.string(forKey: TalkPreferences.Key.replies) ?? "") ?? .whenISpeak
    }
}
