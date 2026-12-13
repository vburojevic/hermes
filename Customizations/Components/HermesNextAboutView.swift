import HermesKit
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// One-line entry injected into Settings -> About.
struct HermesNextAboutEntryRow: View {
    var body: some View {
        NavigationLink {
            HermesNextCustomizationsView()
        } label: {
            HStack(spacing: 12) {
                HermesNextIconTile(symbol: "sparkles")
                VStack(alignment: .leading, spacing: 2) {
                    Text("HermesNext Customizations")
                        .foregroundStyle(Theme.primaryText)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(HermesNextBuildManifest.allApplied ? Theme.secondaryText : Theme.warning)
                }
            }
        }
    }

    private var statusSubtitle: String {
        let applied = HermesNextBuildManifest.appliedCount
        let total = HermesNextBuildManifest.totalCount
        if applied == total {
            return String(localized: "Toggles & build patch status · \(applied) active")
        }
        return String(localized: "Toggles & build patch status · \(applied)/\(total) active, \(total - applied) degraded")
    }
}

/// Dedicated secondary page for HermesNext UI toggles, Bark deep-link helper, local Live Activity, built-in enhancements, and release links.
struct HermesNextCustomizationsView: View {
    @Bindable private var prefs = HermesNextPreferences.shared
    @Bindable private var gatewayOrder = HermesNextGatewayOrder.shared
    @Bindable private var localLiveActivity = HermesNextLocalLiveActivitySettings.shared

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    HermesNextIconTile(symbol: "sparkles", size: 42, cornerRadius: 11)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("HermesNext \(HermesNextBuildManifest.version) (\(HermesNextBuildManifest.build))")
                                .font(.headline)
                                .foregroundStyle(Theme.primaryText)
                            HermesNextStatusPill(
                                text: HermesNextBuildManifest.allApplied
                                    ? String(localized: "\(HermesNextBuildManifest.appliedCount)/\(HermesNextBuildManifest.totalCount) active")
                                    : String(localized: "\(HermesNextBuildManifest.appliedCount)/\(HermesNextBuildManifest.totalCount) · Degraded"),
                                ok: HermesNextBuildManifest.allApplied
                            )
                        }
                        Text("Upstream \(HermesNextBuildManifest.upstreamCommit) · Zero upstream diff")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                Toggle(isOn: $prefs.chatCardStyleEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Compact Card Chat List")
                        Text("Group chats by time with light cards; turn off to restore the stock list")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                Toggle(isOn: $gatewayOrder.isEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Custom Gateway Order")
                        Text("Show gateways in your drag-and-drop order in Settings and the top switcher")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            } header: {
                Text("Appearance & Interaction")
            } footer: {
                Text("Only visual and preference toggles are shown here. Chinese localization, Return-to-Send, and stability fixes are always active.")
            }

            Section {
                NavigationLink {
                    HermesNextBarkHelperView()
                } label: {
                    HStack(spacing: 12) {
                        HermesNextIconTile(symbol: "bell.badge")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bark Push Deep-Link Setup")
                                .foregroundStyle(Theme.primaryText)
                            Text("Test hermesnext:// launch & copy gateway UUID")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
                #if os(iOS)
                NavigationLink {
                    HermesNextLocalLiveActivityView()
                } label: {
                    HStack(spacing: 12) {
                        HermesNextIconTile(symbol: "platter.filled.top.iphone")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Local Live Activity & Keep-Alive")
                                .foregroundStyle(Theme.primaryText)
                            Text(localLiveActivity.isEnabled
                                ? String(localized: "On · Keep-alive limit \(localLiveActivity.keepAliveDuration.label)")
                                : (localLiveActivity.localCompletionNotificationEnabled
                                    ? String(localized: "Alerts only · Keep-alive limit \(localLiveActivity.keepAliveDuration.label)")
                                    : String(localized: "Off · Native Live Activity without APNs")))
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
                #endif
            } header: {
                Text("Notifications, Live Activity & Deep Links")
            } footer: {
                Text("Bark handles remote completion alerts while Local Live Activity shows Lock Screen and Dynamic Island progress. Both share hermesnext:// without conflict.")
            }

            Section {
                builtInRow(
                    title: String(localized: "Full Simplified Chinese Catalog"),
                    detail: String(localized: "Main app, HermesKit, Push, Widgets, Notification Content & system prompts"),
                    applied: HermesNextBuildManifest.isApplied("catalog")
                        && HermesNextBuildManifest.isApplied("widgets_catalog")
                        && HermesNextBuildManifest.isApplied("notification_content_catalog")
                        && HermesNextBuildManifest.isApplied("tool_descriptor_localization")
                )
                builtInRow(
                    title: String(localized: "iOS Keyboard Return-to-Send"),
                    detail: String(localized: "Uses the system Send key without interrupting Chinese IME composition"),
                    applied: HermesNextBuildManifest.isApplied("keyboard_send")
                )
                builtInRow(
                    title: String(localized: "Bot Re-Login Refresh & M Tokens"),
                    detail: String(localized: "Applies re-login immediately · formats ≥1M tokens as x.xM"),
                    applied: HermesNextBuildManifest.isApplied("bot_reconnect_refresh") && HermesNextBuildManifest.isApplied("usage_millions")
                )
                builtInRow(
                    title: String(localized: "Dedicated hermesnext:// Scheme"),
                    detail: String(localized: "Independent URL scheme that won't conflict with official Hermes"),
                    applied: HermesNextBuildManifest.isApplied("url_scheme")
                )
                builtInRow(
                    title: String(localized: "Local Live Activity & Location Keep-Alive"),
                    detail: String(localized: "Compact step counter, progress bar, prompts, local completion alerts & keep-alive"),
                    applied: HermesNextBuildManifest.isApplied("local_live_activity")
                )
                builtInRow(
                    title: String(localized: "Stability & Model Settings Fixes"),
                    detail: String(localized: "Helper team dedup & resilience, resting state, and model effort persistence"),
                    applied: HermesNextBuildManifest.isApplied("helper_team_dedup")
                        && HermesNextBuildManifest.isApplied("resting_and_local_items_fix")
                        && HermesNextBuildManifest.isApplied("inspector_team_tab_fix")
                        && HermesNextBuildManifest.isApplied("helper_team_completeness_fix")
                        && HermesNextBuildManifest.isApplied("model_settings_fix")
                )
                NavigationLink {
                    HermesNextPatchReportView()
                } label: {
                    Text("View All \(HermesNextBuildManifest.totalCount) Build Patches")
                }
            } header: {
                Text("Built-In Enhancements & Fixes")
            }

            Section {
                externalLinkRow(
                    title: "HermesNext Releases",
                    symbol: "arrow.down.circle",
                    url: URL(string: "https://github.com/Whale7-git/HermesNext/releases")!
                )
                externalLinkRow(
                    title: String(localized: "Customizations Guide (GitHub)"),
                    symbol: "list.bullet.rectangle",
                    url: URL(string: "https://github.com/Whale7-git/HermesNext/blob/main/Customizations/README.md")!
                )
            } header: {
                Text("Project & Releases")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("HermesNext Customizations")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func builtInRow(title: String, detail: String, applied: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(Theme.primaryText)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            HermesNextStatusPill(text: applied ? String(localized: "Active") : String(localized: "Degraded"), ok: applied)
        }
    }

    private func externalLinkRow(title: String, symbol: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                HermesNextIconTile(symbol: symbol)
                Text(title)
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
    }
}

#if os(iOS)
/// Settings page for local Live Activity fallback, on-demand 3 km location keep-alive, and local completion banner.
struct HermesNextLocalLiveActivityView: View {
    @Bindable private var settings = HermesNextLocalLiveActivitySettings.shared
    @Bindable private var keepAlive = HermesNextLocationKeepAlive.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.isEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Local Live Activity (No APNs)")
                        Text("Show native Dynamic Island (with step progress like 3/5) and Lock Screen card immediately when you lock or leave the app")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                if settings.isEnabled {
                    Picker("Keep finished card for", selection: $settings.doneDismissDuration) {
                        ForEach(HermesNextDoneDismissDuration.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                }
                Toggle(isOn: $settings.localCompletionNotificationEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Background Local Notifications")
                        Text("Notify on background completion, approvals, and questions; off by default to avoid duplicating Bark")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                if settings.needsBackgroundKeepAlive {
                    Toggle(isOn: $settings.locationKeepAliveEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("On-Demand Coarse Location Keep-Alive")
                            Text("Uses 3 km coarse location only while a long turn runs in the background; stops when finished or disconnected for over 3 minutes")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    if settings.locationKeepAliveEnabled {
                        Picker("Keep-alive limit", selection: $settings.keepAliveDuration) {
                            ForEach(HermesNextKeepAliveDuration.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    }
                }
            } header: {
                Text("Feature Toggles")
            } footer: {
                Text("Local Live Activity shows compact step counts, progress bars, agent questions, and active task counts. Leave local completion notifications off to pair cleanly with Bark.")
            }

            Section {
                HStack {
                    Text("Live Activities Permission")
                    Spacer()
                    HermesNextStatusPill(
                        text: keepAlive.areActivitiesEnabled ? String(localized: "Enabled") : String(localized: "Disabled"),
                        ok: keepAlive.areActivitiesEnabled
                    )
                }
                HStack {
                    Text("Notification Permission")
                    Spacer()
                    Text(keepAlive.notificationAuthorizationLabel)
                        .font(.caption)
                        .foregroundStyle(keepAlive.notificationAuthorizationStatus == .denied ? Theme.warning : Theme.secondaryText)
                }
                HStack {
                    Text("Location Permission")
                    Spacer()
                    Text(keepAlive.authorizationLabel)
                        .font(.caption)
                        .foregroundStyle(keepAlive.authorizationStatus == .denied ? Theme.warning : Theme.secondaryText)
                }
                if keepAlive.notificationAuthorizationStatus == .notDetermined {
                    Button("Request Notification Permission") {
                        keepAlive.requestNotificationPermission()
                    }
                }
                if keepAlive.authorizationStatus == .notDetermined || keepAlive.authorizationStatus == .authorizedWhenInUse {
                    Button(keepAlive.authorizationStatus == .notDetermined
                        ? String(localized: "Request Location Permission")
                        : String(localized: "Upgrade to \"Always\" to Hide Blue Pill")) {
                        keepAlive.requestPermission()
                    }
                }
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } header: {
                Text("Permissions & Status")
            } footer: {
                Text("Note: Keep the HermesWidgets extension when sideloading with SideStore (not supported inside LiveContainer). Granting \"Always\" location hides the blue background location pill.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Local Live Activity & Keep-Alive")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            keepAlive.refreshPermissions()
        }
    }
}
#endif

/// Stores the user's Bark push endpoint (which contains the device key) in the device-only Keychain,
/// migrating any legacy UserDefaults entry only after Keychain write + read-back verification succeeds.
private enum HermesNextBarkEndpointStore {
    private static let legacyKey = "hermesnext.barkEndpoint"
    private static let account = "endpoint"

    private static var keychain: KeychainStore {
        KeychainStore(service: "\(Bundle.main.bundleIdentifier ?? "co.caffeinatedcode.hermes").bark-endpoint")
    }

    static func load() -> String {
        if let saved = try? keychain.string(for: account), !saved.isEmpty {
            return saved
        }
        if let legacy = UserDefaults.standard.string(forKey: legacyKey), !legacy.isEmpty {
            if (try? keychain.setString(legacy, for: account)) != nil,
               (try? keychain.string(for: account)) == legacy {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
            return legacy
        }
        return ""
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? keychain.removeValue(for: account)
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return true
        }
        do {
            try keychain.setString(value, for: account)
            guard (try? keychain.string(for: account)) == value else { return false }
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return true
        } catch {
            return false
        }
    }
}

/// Bark push deep-link helper: stores local Bark endpoint in device-only Keychain, lists each gateway's local UUID,
/// sends a live test push with `hermesnext://chat?...`, and copies a ready-to-paste prompt for Hermes.
struct HermesNextBarkHelperView: View {
    @Environment(AppModel.self) private var app
    @State private var barkEndpoint = HermesNextBarkEndpointStore.load()
    @State private var sendingBotID: UUID?
    @State private var copiedBotID: UUID?
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var includeBarkURLInPrompt = false

    private var orderedBots: [BotConfiguration] {
        HermesNextGatewayOrder.shared.ordered(app.bots)
    }

    var body: some View {
        Form {
            Section {
                TextField("https://api.day.app/YourKey or self-hosted URL", text: $barkEndpoint)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onChange(of: barkEndpoint) { _, newValue in
                        if !HermesNextBarkEndpointStore.save(newValue) {
                            statusIsError = true
                            statusMessage = String(localized: "Couldn't save Bark endpoint to Keychain.")
                        }
                    }
                Toggle("Include Bark URL (with key) in copied text", isOn: $includeBarkURLInPrompt)
            } header: {
                Text("Bark Push Endpoint")
            } footer: {
                Text("Enter your full Bark endpoint URL (including key). Stored locally on this device only. By default, \"Copy for Hermes\" omits your Bark URL so your device key is not saved into agent chat history.")
            }

            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(statusIsError ? Theme.warning : Theme.success)
                }
            }

            Section {
                if orderedBots.isEmpty {
                    Text("No gateways added yet")
                        .foregroundStyle(Theme.secondaryText)
                } else {
                    ForEach(orderedBots) { bot in
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bot.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(Theme.primaryText)
                                Text(bot.id.uuidString)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(Theme.tertiaryText)
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    Task { await sendTestPush(for: bot) }
                                } label: {
                                    if sendingBotID == bot.id {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Label("Test Push", systemImage: "paperplane")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(barkEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sendingBotID != nil)

                                Button {
                                    copyPrompt(for: bot)
                                } label: {
                                    Label(
                                        copiedBotID == bot.id ? String(localized: "Copied") : String(localized: "Copy for Hermes"),
                                        systemImage: copiedBotID == bot.id ? "checkmark" : "doc.on.doc"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                Text("Gateway Deep-Link UUIDs")
            } footer: {
                Text("Tap \"Copy for Hermes\" and paste into the matching gateway's chat so it adds the url field to your Bark script. Direct chats and Bot Chats jump straight in; group chats fall back safely to the chat list.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Bark Push Deep-Link Setup")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func copyPrompt(for bot: BotConfiguration) {
        let endpoint = barkEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointNote = (includeBarkURLInPrompt && !endpoint.isEmpty) ? "\n- Bark URL: \(endpoint)" : ""
        let prompt = String(
            localized: "Update your existing Bark push script to send POST JSON and include these fields so tapping the notification opens the matching chat in HermesNext:\n- url: \"hermesnext://chat?gateway=\(bot.id.uuidString)&session=<current_session_id>\"\n- group: \"HermesNext\"\(endpointNote)\n(Keep gateway fixed to \"\(bot.name)\" UUID \(bot.id.uuidString), and replace session with the actual session_id that triggered the alert.)"
        )
        #if os(iOS)
        UIPasteboard.general.string = prompt
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        #endif
        copiedBotID = bot.id
        statusIsError = false
        statusMessage = String(localized: "Copied Bark setup prompt for \"\(bot.name)\". Paste it directly to Hermes.")
    }

    private func sendTestPush(for bot: BotConfiguration) async {
        let trimmed = barkEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            statusIsError = true
            statusMessage = String(localized: "Enter a valid http:// or https:// Bark endpoint URL first.")
            return
        }
        sendingBotID = bot.id
        defer { sendingBotID = nil }

        let sessionID = app.workspaces[bot.id]?.allSessions.first?.stableID ?? "test"
        var components = URLComponents()
        components.scheme = "hermesnext"
        components.host = "chat"
        components.queryItems = [
            URLQueryItem(name: "gateway", value: bot.id.uuidString),
            URLQueryItem(name: "session", value: sessionID),
        ]
        let deepLink = components.url?.absoluteString ?? "hermesnext://chat?gateway=\(bot.id.uuidString)"
        let payload: [String: String] = [
            "title": String(localized: "HermesNext Deep-Link Test"),
            "body": String(localized: "Tap to verify launching \"\(bot.name)\""),
            "url": deepLink,
            "group": "HermesNext",
        ]

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                statusIsError = false
                statusMessage = String(localized: "Test notification sent. Lock your screen or switch to Home Screen and tap the banner to verify.")
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                statusIsError = true
                statusMessage = String(localized: "Bark returned HTTP \(code). Check your endpoint URL and key.")
            }
        } catch {
            statusIsError = true
            statusMessage = String(localized: "Failed to send: \(error.localizedDescription)")
        }
    }
}

/// Third-level read-only report generated at build time from apply-hermesnext-customizations.py.
struct HermesNextPatchReportView: View {
    var body: some View {
        Form {
            Section {
                ForEach(HermesNextBuildManifest.items) { item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: String.LocalizationValue(item.title)))
                                .foregroundStyle(Theme.primaryText)
                            Text(item.target)
                                .font(.caption2.monospaced())
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        Spacer(minLength: 8)
                        HermesNextStatusPill(
                            text: item.applied ? String(localized: "Active") : String(localized: "Degraded"),
                            ok: item.applied
                        )
                    }
                }
            } header: {
                Text("Build Patch Status (\(HermesNextBuildManifest.appliedCount)/\(HermesNextBuildManifest.totalCount))")
            } footer: {
                Text("Generated automatically at build time and mapped 1:1 to Customizations/README.md. If an upstream change breaks an anchor, that item is highlighted as Degraded.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Build Patch Status")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct HermesNextIconTile: View {
    let symbol: String
    var size: CGFloat = 30
    var cornerRadius: CGFloat = 8

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.ink)
            )
            .accessibilityHidden(true)
    }
}

private struct HermesNextStatusPill: View {
    let text: String
    let ok: Bool

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(ok ? Theme.success : Theme.warning)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill((ok ? Theme.success : Theme.warning).opacity(0.14))
            )
    }
}
