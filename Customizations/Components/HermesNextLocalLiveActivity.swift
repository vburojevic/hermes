import Foundation
import HermesPush
import Observation
#if os(iOS)
import ActivityKit
import CoreLocation
import UIKit
import UserNotifications
#endif

/// User-selectable maximum background location keep-alive window per turn.
enum HermesNextKeepAliveDuration: Int, CaseIterable, Identifiable, Sendable {
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60
    case twoHours = 120
    case untilFinished = 0

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .fifteenMinutes: return String(localized: "15 minutes")
        case .thirtyMinutes: return String(localized: "30 minutes")
        case .oneHour: return String(localized: "60 minutes")
        case .twoHours: return String(localized: "2 hours")
        case .untilFinished: return String(localized: "Until task finishes")
        }
    }
}

/// How long a finished Live Activity stays visible before auto-dismissal.
enum HermesNextDoneDismissDuration: Int, CaseIterable, Identifiable, Sendable {
    case thirtySeconds = 30
    case twoMinutes = 120
    case fourMinutes = 240

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .thirtySeconds: return String(localized: "30 seconds")
        case .twoMinutes: return String(localized: "2 minutes")
        case .fourMinutes: return String(localized: "4 minutes")
        }
    }
}

/// Persists opt-in settings for local Live Activity fallback, on-demand low-accuracy location keep-alive,
/// and optional local completion notifications.
@MainActor
@Observable
final class HermesNextLocalLiveActivitySettings {
    static let shared = HermesNextLocalLiveActivitySettings()
    private static let enabledKey = "hermesnext.localLiveActivityEnabled"
    private static let keepAliveKey = "hermesnext.locationKeepAliveEnabled"
    private static let durationKey = "hermesnext.locationKeepAliveMinutes"
    private static let doneDismissKey = "hermesnext.liveActivityDoneDismissSeconds"
    private static let localNotifyKey = "hermesnext.localCompletionNotificationEnabled"

    var needsBackgroundKeepAlive: Bool {
        isEnabled || localCompletionNotificationEnabled
    }

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            #if os(iOS)
            if !needsBackgroundKeepAlive {
                HermesNextLocationKeepAlive.shared.endKeepAlive()
            }
            #endif
        }
    }

    var locationKeepAliveEnabled: Bool {
        didSet {
            UserDefaults.standard.set(locationKeepAliveEnabled, forKey: Self.keepAliveKey)
            #if os(iOS)
            if !locationKeepAliveEnabled {
                HermesNextLocationKeepAlive.shared.endKeepAlive()
            }
            #endif
        }
    }

    var keepAliveDuration: HermesNextKeepAliveDuration {
        didSet {
            UserDefaults.standard.set(keepAliveDuration.rawValue, forKey: Self.durationKey)
            #if os(iOS)
            if HermesNextLocationKeepAlive.shared.isKeepingAlive {
                HermesNextLocationKeepAlive.shared.beginKeepAlive()
            }
            #endif
        }
    }

    var doneDismissDuration: HermesNextDoneDismissDuration {
        didSet {
            UserDefaults.standard.set(doneDismissDuration.rawValue, forKey: Self.doneDismissKey)
        }
    }

    /// Optional local completion banner when a turn finishes in background (off by default to avoid duplicating Bark).
    var localCompletionNotificationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(localCompletionNotificationEnabled, forKey: Self.localNotifyKey)
            #if os(iOS)
            if localCompletionNotificationEnabled {
                HermesNextLocationKeepAlive.shared.requestNotificationPermission()
            } else if !needsBackgroundKeepAlive {
                HermesNextLocationKeepAlive.shared.endKeepAlive()
            }
            #endif
        }
    }

    private init() {
        self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if UserDefaults.standard.object(forKey: Self.keepAliveKey) == nil {
            self.locationKeepAliveEnabled = true
        } else {
            self.locationKeepAliveEnabled = UserDefaults.standard.bool(forKey: Self.keepAliveKey)
        }
        if UserDefaults.standard.object(forKey: Self.durationKey) == nil {
            self.keepAliveDuration = .fifteenMinutes
        } else {
            let stored = UserDefaults.standard.integer(forKey: Self.durationKey)
            self.keepAliveDuration = HermesNextKeepAliveDuration(rawValue: stored) ?? .fifteenMinutes
        }
        if UserDefaults.standard.object(forKey: Self.doneDismissKey) == nil {
            self.doneDismissDuration = .twoMinutes
        } else {
            let stored = UserDefaults.standard.integer(forKey: Self.doneDismissKey)
            self.doneDismissDuration = HermesNextDoneDismissDuration(rawValue: stored) ?? .twoMinutes
        }
        self.localCompletionNotificationEnabled = UserDefaults.standard.bool(forKey: Self.localNotifyKey)
    }
}

#if os(iOS)
/// Posts optional local notifications in SideStore/LAN mode with PushUserInfo routing so tapping jumps directly to the chat.
enum HermesNextLocalNotification {
    @MainActor
    static func postTurnFinished(
        title: String,
        body: String?,
        ok: Bool,
        sessionID: String,
        gatewayID: UUID,
        gatewayName: String,
        isMuted: Bool = false
    ) {
        guard HermesNextLocalLiveActivitySettings.shared.localCompletionNotificationEnabled else { return }
        let threadID = "\(gatewayID.uuidString).\(sessionID)"
        let identifier = "hermesnext.local.done.\(gatewayID.uuidString).\(sessionID).\(Int(Date.now.timeIntervalSince1970))"
        let notifTitle = ok
            ? String(localized: "\(title) · Done")
            : String(localized: "\(title) · Didn't finish")
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notifBody = trimmed.isEmpty
            ? (ok
                ? String(localized: "Task finished. Tap to view the reply.")
                : String(localized: "Task stopped or didn't finish."))
            : trimmed
        let notice = PushNotice(
            kind: .reply,
            id: identifier,
            title: notifTitle,
            body: notifBody,
            thread: threadID,
            sessionID: sessionID,
            gateway: .init(id: gatewayID.uuidString, name: gatewayName),
            failed: !ok
        )
        let content = UNMutableNotificationContent()
        content.title = notifTitle
        content.body = notifBody
        content.sound = isMuted ? nil : .default
        content.interruptionLevel = isMuted ? .passive : .active
        content.threadIdentifier = threadID
        content.userInfo = PushUserInfo.values(for: notice).merging([PushUserInfo.localGateway: gatewayID.uuidString]) { $1 }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    @MainActor
    static func postNeedsYou(
        title: String,
        body: String?,
        isApproval: Bool,
        sessionID: String,
        gatewayID: UUID,
        gatewayName: String,
        requestID: String? = nil
    ) {
        guard HermesNextLocalLiveActivitySettings.shared.localCompletionNotificationEnabled else { return }
        let threadID = "\(gatewayID.uuidString).\(sessionID)"
        let identifier = requestID.map { "hermesnext.local.needsyou.\(gatewayID.uuidString).\(sessionID).\($0)" }
            ?? "hermesnext.local.needsyou.\(gatewayID.uuidString).\(sessionID).\(Int(Date.now.timeIntervalSince1970))"
        let notifTitle = isApproval
            ? String(localized: "\(title) · Approval needed")
            : String(localized: "\(title) · Needs your reply")
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notifBody = trimmed.isEmpty
            ? (isApproval
                ? String(localized: "Hermes is waiting for your approval.")
                : String(localized: "Hermes is waiting for your answer."))
            : trimmed
        let notice = PushNotice(
            kind: isApproval ? .approval : .question,
            id: identifier,
            title: notifTitle,
            body: notifBody,
            thread: threadID,
            sessionID: sessionID,
            requestID: requestID,
            gateway: .init(id: gatewayID.uuidString, name: gatewayName)
        )
        let content = UNMutableNotificationContent()
        content.title = notifTitle
        content.body = notifBody
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = threadID
        content.userInfo = PushUserInfo.values(for: notice).merging([PushUserInfo.localGateway: gatewayID.uuidString]) { $1 }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

private nonisolated final class HermesNextLocationDelegateProxy: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let onAuthChange: @Sendable (CLAuthorizationStatus) -> Void

    init(onAuthChange: @escaping @Sendable (CLAuthorizationStatus) -> Void) {
        self.onAuthChange = onAuthChange
        super.init()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthChange(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}

/// On-demand 3 km coarse location keep-alive: active only while a Hermes turn runs in the background,
/// stopped immediately when the turn finishes, when returning to foreground, when disconnected > 3 min,
/// or after the user-selected safety timeout.
@MainActor
@Observable
final class HermesNextLocationKeepAlive {
    static let shared = HermesNextLocationKeepAlive()

    private let manager = CLLocationManager()
    private var delegateProxy: HermesNextLocationDelegateProxy?
    private var safetyStopTask: Task<Void, Never>?
    @ObservationIgnored private var activityUpdatesTask: Task<Void, Never>?
    @ObservationIgnored private var foregroundObserver: (any NSObjectProtocol)?

    private(set) var authorizationStatus: CLAuthorizationStatus
    private(set) var areActivitiesEnabled: Bool
    private(set) var notificationAuthorizationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var isKeepingAlive = false

    private init() {
        self.authorizationStatus = manager.authorizationStatus
        self.areActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        let proxy = HermesNextLocationDelegateProxy { status in
            Task { @MainActor in
                HermesNextLocationKeepAlive.shared.authorizationStatus = status
            }
        }
        self.delegateProxy = proxy
        manager.delegate = proxy

        self.activityUpdatesTask = Task { @MainActor [weak self] in
            for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates {
                self?.areActivitiesEnabled = enabled
            }
        }
        self.foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                HermesNextLocationKeepAlive.shared.refreshPermissions()
            }
        }
        refreshPermissions()
    }

    func refreshPermissions() {
        authorizationStatus = manager.authorizationStatus
        areActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        Task { @MainActor [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            self?.notificationAuthorizationStatus = settings.authorizationStatus
        }
    }

    var notificationAuthorizationLabel: String {
        switch notificationAuthorizationStatus {
        case .authorized, .ephemeral:
            return String(localized: "Allowed")
        case .provisional:
            return String(localized: "Provisional")
        case .denied:
            return String(localized: "Denied (enable in iOS Settings)")
        case .notDetermined:
            return String(localized: "Not Determined")
        @unknown default:
            return String(localized: "Unknown")
        }
    }

    var authorizationLabel: String {
        switch authorizationStatus {
        case .authorizedAlways:
            return String(localized: "Always (recommended, no blue pill)")
        case .authorizedWhenInUse:
            return String(localized: "While Using (shows blue pill in background)")
        case .denied:
            return String(localized: "Denied (enable in iOS Settings)")
        case .restricted:
            return String(localized: "Restricted")
        case .notDetermined:
            return String(localized: "Not Determined")
        @unknown default:
            return String(localized: "Unknown")
        }
    }

    private static let requestedAlwaysUpgradeKey = "hermesnext.requestedAlwaysUpgrade"

    func requestNotificationPermission() {
        Task { @MainActor [weak self] in
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            self?.refreshPermissions()
        }
    }

    func requestPermission() {
        switch authorizationStatus {
        case .notDetermined:
            UserDefaults.standard.set(false, forKey: Self.requestedAlwaysUpgradeKey)
            manager.requestAlwaysAuthorization()
        case .authorizedWhenInUse:
            // iOS only presents the When-In-Use -> Always upgrade dialog once per install;
            // on subsequent taps, jump straight to iOS Settings so the button never silently no-ops.
            if UserDefaults.standard.bool(forKey: Self.requestedAlwaysUpgradeKey) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } else {
                UserDefaults.standard.set(true, forKey: Self.requestedAlwaysUpgradeKey)
                manager.requestAlwaysAuthorization()
            }
        default:
            break
        }
    }

    func beginKeepAlive() {
        let settings = HermesNextLocalLiveActivitySettings.shared
        guard settings.needsBackgroundKeepAlive, settings.locationKeepAliveEnabled else { return }
        let status = manager.authorizationStatus
        authorizationStatus = status
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }

        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = (status != .authorizedAlways)
        if !isKeepingAlive {
            manager.startUpdatingLocation()
            isKeepingAlive = true
        }
        safetyStopTask?.cancel()
        safetyStopTask = nil
        let limitMinutes = settings.keepAliveDuration.rawValue
        if limitMinutes > 0 {
            safetyStopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(limitMinutes * 60))
                guard !Task.isCancelled else { return }
                self?.endKeepAlive()
            }
        }
    }

    func endKeepAlive() {
        safetyStopTask?.cancel()
        safetyStopTask = nil
        if isKeepingAlive {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            isKeepingAlive = false
        }
    }
}
#endif
