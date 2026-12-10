import AVFoundation
import HermesKit
import LocalAuthentication
import Observation
import SwiftUI
#if os(iOS)
import Photos
import UIKit
#else
import AppKit
#endif

/// This device's permissions as Settings → Setup shows them (`docs/setup.md` §4.15): what each
/// one lets Hermes do, and the way to System Settings when it's off. Asking happens where the
/// feature starts (dictation, the scanner, an approval), never here.
@MainActor
@Observable
final class DeviceSetup {
    static let shared = DeviceSetup()

    enum ID {
        static let microphone = "device.microphone"
        static let camera = "device.camera"
        static let photos = "device.photos"
        static let deviceOwner = "device.faceID"
        static let hiddenSuggestions = HiddenSuggestionsSync.id
    }

    /// A pane of System Settings: this app's own on iPhone and iPad, the privacy pane on the Mac.
    enum Pane {
        case microphone, camera, photos, app, localNetwork
    }

    private(set) var microphone = AVAudioApplication.shared.recordPermission
    private(set) var camera = AVCaptureDevice.authorizationStatus(for: .video)
    #if os(iOS)
    /// Add-only: the viewer saves pictures to Photos and never reads the library.
    private(set) var photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    #endif
    private(set) var biometry = LABiometryType.none
    private(set) var biometryError: LAError.Code?
    /// A passcode (or a Mac's password) is set, so approvals can be confirmed at all.
    private(set) var canConfirmOwner = true
    /// Signed in to iCloud with it on for this app; nil token when off or signed out.
    private(set) var iCloudAvailable = FileManager.default.ubiquityIdentityToken != nil

    func refresh() {
        microphone = AVAudioApplication.shared.recordPermission
        camera = AVCaptureDevice.authorizationStatus(for: .video)
        #if os(iOS)
        photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        #endif
        let context = LAContext()
        var error: NSError?
        let biometric = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        biometry = context.biometryType
        biometryError = biometric ? nil : error.map { LAError.Code(rawValue: $0.code) } ?? nil
        canConfirmOwner = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        iCloudAvailable = FileManager.default.ubiquityIdentityToken != nil
    }

    /// Every permission the app uses on this device.
    var statuses: [SetupStatus] {
        var all = [microphoneStatus]
        #if os(iOS)
        all.append(cameraStatus)
        all.append(photosStatus)
        #endif
        all.append(deviceOwnerStatus)
        all.append(hiddenSuggestionsStatus)
        return all
    }

    /// Whether plugins hidden from Suggested reach the person's other devices (`docs/setup.md` §4.22).
    var hiddenSuggestionsStatus: SetupStatus {
        HiddenSuggestionsSync(entitled: PluginHubModel.syncsHidden, iCloudAvailable: iCloudAvailable).setupStatus
    }

    var microphoneStatus: SetupStatus {
        let title = String(localized: "Microphone")
        switch microphone {
        case .denied:
            return SetupStatus(
                id: ID.microphone, state: .notSetUp, title: title,
                detail: String(localized: "Dictation, voice messages and Talk can't hear you."),
                fallback: String(localized: "You can still type."),
                fix: .openSettings,
                steps: [SetupStep(Self.settingsPath(for: .microphone))]
            )
        case .granted:
            return SetupStatus(id: ID.microphone, state: .ready, title: title, detail: String(localized: "Allowed"))
        default:
            return SetupStatus(id: ID.microphone, state: .ready, title: title,
                               detail: String(localized: "Hermes asks the first time you dictate or talk."))
        }
    }

    var cameraStatus: SetupStatus {
        let title = String(localized: "Camera")
        switch camera {
        case .denied, .restricted:
            return Self.off(
                id: ID.camera, title: title, restricted: camera == .restricted, pane: .camera,
                cant: String(localized: "You can't scan pairing codes or take photos for a chat."),
                fallback: String(localized: "You can still pick photos from your library."))
        case .authorized:
            return SetupStatus(id: ID.camera, state: .ready, title: title, detail: String(localized: "Allowed"))
        default:
            return SetupStatus(id: ID.camera, state: .ready, title: title,
                               detail: String(localized: "Hermes asks the first time you scan a code or take a photo."))
        }
    }

    #if os(iOS)
    var photosStatus: SetupStatus {
        let title = String(localized: "Photos")
        switch photos {
        case .denied, .restricted:
            return Self.off(
                id: ID.photos, title: title, restricted: photos == .restricted, pane: .photos,
                cant: String(localized: "You can't save pictures from a chat to Photos."),
                fallback: String(localized: "You can still share them."))
        case .authorized, .limited:
            return SetupStatus(id: ID.photos, state: .ready, title: title, detail: String(localized: "Allowed to add"))
        default:
            return SetupStatus(id: ID.photos, state: .ready, title: title,
                               detail: String(localized: "Hermes asks the first time you save a picture."))
        }
    }
    #endif

    /// A permission that's off (`docs/errors.md` §12 `perm.camera`, `perm.photos`): denied, with
    /// the path and Open Settings, or restricted by Screen Time or a profile, which says so and
    /// offers no Open Settings, since Settings can't turn it on.
    private static func off(
        id: String, title: String, restricted: Bool, pane: Pane, cant: String, fallback: String
    ) -> SetupStatus {
        let words = Problem.permission(title, restricted: restricted, path: settingsPath(for: pane), device: VoiceSetup.deviceKind)
        return SetupStatus(
            id: id, state: .notSetUp, title: title,
            detail: restricted ? String(localized: "\(words.headline). \(cant)") : cant,
            fallback: fallback,
            fix: words.opensSettings ? .openSettings : nil,
            steps: words.path.map { [SetupStep($0)] } ?? []
        )
    }

    /// A permission that's off, in the words Setup uses, for the alert a feature shows when it
    /// needs it (`docs/errors.md` §12): restricted says who can allow it and offers no Open Settings.
    static func offWords(_ pane: Pane, restricted: Bool = false) -> Problem.PermissionWords {
        let title = switch pane {
        case .microphone: String(localized: "Microphone")
        case .camera: String(localized: "Camera")
        case .photos: String(localized: "Photos")
        case .localNetwork: String(localized: "Local Network")
        case .app: String(localized: "Face ID")
        }
        return Problem.permission(title, restricted: restricted, path: settingsPath(for: pane), device: VoiceSetup.deviceKind)
    }

    /// Face ID, Touch ID or the passcode: what confirms a widget's approval is you.
    var deviceOwnerStatus: SetupStatus {
        let title = biometryTitle ?? String(localized: "Passcode")
        guard canConfirmOwner else {
            return SetupStatus(
                id: ID.deviceOwner, state: .notSetUp, title: title,
                detail: String(localized: "Approvals in widgets need Face ID, Touch ID or a passcode on this device, and none is set up."),
                steps: [SetupStep(Self.passcodePath)]
            )
        }
        if biometryError == .biometryNotAvailable, biometry != .none {
            // The person turned Face ID off for Hermes: the passcode stands in.
            return SetupStatus(
                id: ID.deviceOwner, state: .limited, title: title,
                detail: String(localized: "\(title) is off for Hermes."),
                fallback: String(localized: "Approvals in widgets ask for your passcode instead."),
                fix: .openSettings,
                steps: [SetupStep(Self.settingsPath(for: .app))]
            )
        }
        return SetupStatus(id: ID.deviceOwner, state: .ready, title: title,
                           detail: String(localized: "Confirms approvals in widgets are yours."))
    }

    private var biometryTitle: String? {
        switch biometry {
        case .faceID: String(localized: "Face ID")
        case .touchID: String(localized: "Touch ID")
        case .opticID: String(localized: "Optic ID")
        default: nil
        }
    }

    // MARK: System Settings

    static func settingsPath(for pane: Pane) -> String {
        #if os(iOS)
        switch pane {
        case .microphone: String(localized: "In Settings → Apps → Hermes, turn on Microphone.")
        case .camera: String(localized: "In Settings → Apps → Hermes, turn on Camera.")
        case .photos: String(localized: "In Settings → Apps → Hermes → Photos, choose Add Photos Only.")
        case .app: String(localized: "In Settings → Apps → Hermes, turn on Face ID.")
        case .localNetwork: String(localized: "In Settings → Apps → Hermes, turn on Local Network.")
        }
        #else
        switch pane {
        case .microphone: String(localized: "In System Settings → Privacy & Security → Microphone, turn on Hermes.")
        case .camera: String(localized: "In System Settings → Privacy & Security → Camera, turn on Hermes.")
        case .photos: String(localized: "In System Settings → Privacy & Security → Photos, turn on Hermes.")
        case .app: String(localized: "In System Settings → Touch ID & Password, set up Touch ID.")
        case .localNetwork: String(localized: "In System Settings → Privacy & Security → Local Network, turn on Hermes.")
        }
        #endif
    }

    static var passcodePath: String {
        #if os(iOS)
        String(localized: "In Settings → Face ID & Passcode, turn on a passcode.")
        #else
        String(localized: "In System Settings → Users & Groups, give your account a password.")
        #endif
    }

    static func openSettings(_ pane: Pane) {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #else
        let anchor = switch pane {
        case .microphone: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .camera: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        case .photos: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"
        case .app: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension"
        case .localNetwork: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        }
        if let url = URL(string: anchor) { NSWorkspace.shared.open(url) }
        #endif
    }

    /// The fix for one of `statuses`.
    func fix(for id: String) -> (() -> Void)? {
        switch id {
        case ID.microphone: { Self.openSettings(.microphone) }
        case ID.camera: { Self.openSettings(.camera) }
        case ID.photos: { Self.openSettings(.photos) }
        case ID.deviceOwner: { Self.openSettings(.app) }
        case ID.hiddenSuggestions: { Self.openSettings(.app) }
        default: nil
        }
    }
}

/// The alert a feature shows when the permission it needs is off (`docs/errors.md` §12): the
/// common headline, the way to turn it on (or who can, when it's restricted), what still works,
/// and Open Settings only where Settings can turn it on.
struct PermissionOffAlert: ViewModifier {
    let pane: DeviceSetup.Pane
    var restricted = false
    @Binding var isPresented: Bool
    /// What still works meanwhile.
    let fallback: String

    func body(content: Content) -> some View {
        let words = DeviceSetup.offWords(pane, restricted: restricted)
        content.alert(words.headline, isPresented: $isPresented) {
            if words.opensSettings {
                Button("Open Settings") { DeviceSetup.openSettings(pane) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text([words.path, fallback].compactMap(\.self).joined(separator: " "))
        }
    }
}
