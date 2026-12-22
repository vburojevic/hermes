import HermesKit
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// A sheet a window shows. One at a time, owned by that window, so Mac windows and iPad
/// scenes never mirror each other's sheets.
enum WindowSheet: Identifiable {
    case addGateway
    case editGateway(BotConfiguration)
    /// Settings as a sheet (iPhone and iPad; the Mac has its Settings window).
    case settings
    /// A gateway's pairing QR code.
    case pairing(UUID)
    /// Connecting from a pairing code or link. `rightAway` skips the confirmation step,
    /// for codes the person just scanned in Hermes.
    case connect(PairingLink, rightAway: Bool)
    /// The pairing-code scanner (iPhone and iPad).
    case scanner
    /// ⌘K: jump to a chat, Bot, place or gateway.
    case quickOpen

    /// Sheets about a gateway, which Settings' own pages ask for (Edit Gateway, pairing). On
    /// iPhone and iPad they open over Settings instead of replacing it.
    var opensOverSettings: Bool {
        switch self {
        case .addGateway, .editGateway, .pairing, .connect, .scanner: true
        case .settings, .quickOpen: false
        }
    }

    var id: String {
        switch self {
        case .addGateway: "add"
        case .editGateway(let bot): "edit-\(bot.id)"
        case .settings: "settings"
        case .pairing(let botID): "pairing-\(botID)"
        case .connect(let link, _): "connect-\(link.gateway.absoluteString)"
        case .scanner: "scanner"
        case .quickOpen: "quick-open"
        }
    }
}

/// Presents this window's sheets. Changing `sheet` while one is up swaps it: the scanner hands
/// over to the connect sheet, Add Gateway to the pairing code. The one exception is Settings on
/// iPhone and iPad, which stays under a gateway's sheet opened from it (`overSettings`), so
/// closing that sheet goes back to the page that asked for it.
@MainActor
@Observable
final class WindowRouter {
    /// Names this window to `AppModel`, which keeps the gateway each window shows.
    let windowID = UUID()
    var sheet: WindowSheet? {
        get { shownSheet }
        set {
            #if os(iOS)
            if case .settings = shownSheet, let newValue, newValue.opensOverSettings {
                overSettings = newValue
                return
            }
            #endif
            overSettings = nil
            shownSheet = newValue
        }
    }
    private var shownSheet: WindowSheet?
    /// A gateway's sheet over Settings (iPhone and iPad).
    var overSettings: WindowSheet?

    /// Closes the sheet on top: the one over Settings when there is one, else the window's.
    func closeSheet() {
        if overSettings != nil {
            overSettings = nil
        } else {
            sheet = nil
        }
    }
    /// Runs once the current sheet has gone: for actions that bring up another of the
    /// window's sheets, which can't appear while this one is still leaving.
    @ObservationIgnored var afterDismiss: (() -> Void)?

    /// The Mac's ⌘K search palette (`macSearch`), over the window.
    var showsSearchPalette = false
    /// Bumped to put the sidebar's search field in focus (⌥⌘F, Show All Results).
    private(set) var sidebarSearchFocus = 0

    func focusSidebarSearch() {
        #if os(macOS)
        // A narrow window's sidebar comes over the chat first, and its field takes the focus once
        // it's on screen (`SidebarOverChat`).
        if layout.isNarrow, !layout.showsSidebarOver {
            updateLayout { $0.toggleSidebar() }
            searchesWhenSidebarShows = true
            return
        }
        #endif
        sidebarSearchFocus += 1
    }

    var isShowingQuickOpen: Bool {
        if case .quickOpen = sheet { true } else { false }
    }

    /// ⌘K: opens Quick Open, or closes it if it's up. Leaves other sheets alone.
    func toggleQuickOpen() {
        if isShowingQuickOpen {
            sheet = nil
        } else if sheet == nil {
            sheet = .quickOpen
        }
    }

    func sheetDidDismiss() {
        let action = afterDismiss
        afterDismiss = nil
        action?()
    }

    /// Settings opens on Apps and Tools (Skills' Tools and Apps row).
    var opensAppsAndTools = false

    /// The Inspector is open: on iPad it takes the sidebar's room; on a Mac window under 1,400 pt
    /// opening it beside the chat collapses the sidebar, and opening it over the chat, under
    /// 840 pt, doesn't (`docs/inspector.md` §1, `WindowLayout.inspectorChanged`).
    var inspectorIsOpen = false

    #if os(macOS)
    /// What the window shows at its width (`docs/chat.md` §4): the sidebar beside the chat, over
    /// it or put away, and the Inspector beside the chat or over it. `MainView` measures the
    /// window; the sidebar button and View > Show/Hide Sidebar go through `toggleSidebar()`.
    private(set) var layout = WindowLayout()

    /// Changes the layout, and tells the views reading it only when that changed it. Changed in
    /// place (`layout.resize(…)`), the layout told every one of them it had changed even when it
    /// hadn't, so each gateway switch and each pick redrew the split view (`docs/chat.md` §3c).
    func updateLayout(_ change: (inout WindowLayout) -> Void) {
        var updated = layout
        change(&updated)
        if updated != layout { layout = updated }
    }

    /// ⌃⌘S and the sidebar button: beside the chat in a wide window, over it in a narrow one.
    func toggleSidebar() {
        updateLayout { $0.toggleSidebar() }
    }

    /// ⌥⌘F brought the sidebar over the chat: its search field takes the focus as it appears.
    @ObservationIgnored var searchesWhenSidebarShows = false

    /// Bumped to open the Settings window: the Mac has no Settings sheet, and only a view can
    /// call `openSettings` (RootView does).
    private(set) var settingsWindowRequest = 0
    #endif

    /// Settings → Apps and Tools: the Settings sheet (iPhone, iPad), or the Settings window on
    /// its Apps & Tools pane (Mac).
    func showAppsAndTools() {
        #if os(macOS)
        UserDefaults.standard.set("apps", forKey: MacSettingsView.paneKey)
        settingsWindowRequest += 1
        #else
        opensAppsAndTools = true
        sheet = .settings
        #endif
    }

    /// Settings opens on Voice & Audio (a fallback note's Set Up…, `docs/voice.md` §6.1).
    var opensVoiceSettings = false

    /// Settings → Voice & Audio, in the Settings sheet (iPhone, iPad).
    func showVoiceSettings() {
        opensVoiceSettings = true
        sheet = .settings
    }

    /// A catalog plugin a `plugin/install?catalog=` link asked for: Settings → Apps and Tools
    /// takes it and asks before installing. On the Mac, RootView hands it to the gateway's Apps &
    /// Tools for the Settings window, which has no router.
    var pluginInstallRequest: String?

    #if os(iOS)
    /// The passing notice over this window when a window request fell back to it
    /// (`docs/architecture.md`, "Windows and scenes"). A new value each time, so a second refusal
    /// shows its notice again.
    var windowNotice: WindowNotice?
    #endif

    /// Opens `hermesapp://connect` and `hermesapp://plugin/install?catalog=<name>` links; ignores
    /// everything else.
    @discardableResult
    func open(_ url: URL) -> Bool {
        if url.host() == "plugin", url.path() == "/install",
           let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "catalog" })?.value,
           !name.isEmpty {
            pluginInstallRequest = name
            #if os(macOS)
            showAppsAndTools()
            #else
            sheet = .settings
            #endif
            return true
        }
        guard let link = PairingLink(url: url) else { return false }
        sheet = .connect(link, rightAway: false)
        return true
    }
}

#if os(iOS)
/// A window request's notice, shown once (`memoryNotice`).
struct WindowNotice: Identifiable, Equatable {
    let id = UUID()
    let notice: SceneActivation.Notice
}

extension WindowRouter {
    /// New Window on iPad and iPhone Duo (`docs/architecture.md`, "Windows and scenes"). SwiftUI's
    /// `openWindow` has no way to fail on iOS and nothing says beforehand whether a display can
    /// take another window, so this asks UIKit for the main window's scene with an error handler
    /// and falls back to `router`'s window with the design's notice when the system says no.
    static func requestNewWindow(noticeIn router: WindowRouter?) {
        let request = UISceneSessionActivationRequest(role: .windowApplication)
        UIApplication.shared.activateSceneSession(for: request, errorHandler: requestFailed(router: router))
    }

    /// Built outside the main actor: UIKit doesn't promise which queue the handler runs on, and a
    /// main-actor closure called elsewhere traps. It hops to the main actor itself.
    private nonisolated static func requestFailed(router: WindowRouter?) -> (any Error) -> Void {
        { [weak router] error in
            let error = error as NSError
            let outcome = SceneActivation.Outcome(errorDomain: error.domain, code: error.code)
            guard let router else { return }
            Task { @MainActor in
                router.windowRequestFell(back: SceneActivation.result(for: .newWindow, outcome: outcome))
            }
        }
    }

    private func windowRequestFell(back result: SceneActivation.Result) {
        guard case .thisWindow(let notice?) = result else { return }
        windowNotice = WindowNotice(notice: notice)
    }
}
#endif

extension FocusedValues {
    /// The key window's router, for menu commands.
    @Entry var windowRouter: WindowRouter?
}

extension EnvironmentValues {
    /// A Mac window under 700 pt (`docs/chat.md` §4): toolbars keep only what fits.
    @Entry var windowIsNarrow = false
    /// The sidebar is over a narrow window's chat: the toolbar's centered item steps aside, so
    /// the window's toolbar never draws over its glass.
    @Entry var sidebarShowsOverChat = false
}
