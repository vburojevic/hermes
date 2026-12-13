import HermesKit
import SwiftUI
#if os(macOS)
import HermesMacSupport
#endif

/// The review of one of the app's own plugins (`pluginReview`, `pluginReviewPush`,
/// `docs/plugins.md` §5): what you get, what it can do on the gateway, the promise, the source,
/// then Install on <gateway> in a floating bar. Install is the consent. It installs in Hermes and
/// every Bot (`installBarBusy`), then shows what's ready now and what waits for the next chat
/// (`pluginInstalled`), or what went wrong with the Terminal way round (`pluginInstallFailed`).
struct AppPluginReviewView: View {
    let workspace: BotWorkspace
    let plugin: AppPlugin
    /// Opened from the one ask: the ask has the Install, so the review only reads.
    var readOnly = false
    /// Set Up Push opens it: a Terminal way round under the bar.
    var offersTerminal = false
    /// The Mac's pane draws it in the Settings window, without the sheet's own buttons.
    var inPane = false
    /// Names its page "Plugin" (not in iPad landscape's right column).
    var titled = true

    @Environment(\.dismiss) private var dismiss
    @State private var started = false
    @State private var showsTerminal = false

    private var model: AppPluginsModel { workspace.plugins }
    private var gateway: String { workspace.bot.name }
    private var isInstalling: Bool { model.installing.contains(plugin.name) }
    private var run: AppPluginsModel.Run? { started && !isInstalling ? model.lastRun : nil }

    var body: some View {
        Group {
            if showsTerminal {
                AppPluginTerminalPage(workspace: workspace, plugin: plugin)
            } else if let run, !run.failures.isEmpty {
                AppPluginTerminalPage(workspace: workspace, plugin: plugin, failures: run.failures, tryAgain: { install() })
            } else if let run, run.plugins.contains(plugin.name) {
                AppPluginInstalledPage(workspace: workspace, plugin: plugin, result: run.results[plugin.name])
            } else {
                review
            }
        }
        .animation(Theme.gentle, value: run)
        .animation(Theme.gentle, value: showsTerminal)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder private var review: some View {
        if inPane {
            // The Mac's pane (`macPluginReview`): Install on <gateway> is the header's default button.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    #if os(macOS)
                    PaneReviewHeader(tile: plugin.tile, name: plugin.words.title,
                                     facts: [plugin.words.tagline, String(localized: "For This App"), plugin.words.maker, "v\(plugin.version)",
                                             String(plugin.ref.prefix(7))].joined(separator: " · "),
                                     actionTitle: installTitle, busy: busyText, isEnabled: model.isOnline && !model.isBusy, action: install)
                    #endif
                    AppPluginReviewContent(workspace: workspace, plugin: plugin, showsHero: false)
                }
                .padding(20)
            }
            .background(Theme.groupedBackground)
        } else {
            ScrollView {
                AppPluginReviewContent(workspace: workspace, plugin: plugin)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
            }
            .background(Theme.sheetBackground)
            .detailTitle(String(localized: "Plugin"), shows: titled)
            .safeAreaBar(edge: .bottom) {
                if !readOnly { bar }
            }
        }
    }

    private var bar: some View {
        InstallBar(
            title: installTitle,
            busy: busyText,
            caption: isInstalling ? (model.installWait ?? String(localized: "You can close this. It keeps going on \(gateway)."))
                : (plugin.words.restartReason != nil
                   ? String(localized: "Installs on \(gateway) and turns on. Turn it off any time in Apps and Tools.")
                   : String(localized: "Turns on right away. Turn it off or remove it any time in Apps and Tools.")),
            isEnabled: model.isOnline && !model.isBusy,
            link: offersTerminal && !isInstalling ? String(localized: "Set Up in Terminal Instead") : nil,
            onLink: { showsTerminal = true },
            action: install
        )
        .frame(maxWidth: 560)
    }

    private var installTitle: String {
        let entries = model.survey?.entries(for: plugin) ?? []
        if !entries.isEmpty, entries.allSatisfy({ $0.state == .off || $0.state.isCurrent }), entries.contains(where: { $0.state == .off }) {
            return String(localized: "Turn On in \(AppPluginsModel.places(entries.filter { $0.state == .off }.map(\.profile), title: model.title(of:)))")
        }
        return String(localized: "Install on \(gateway)")
    }

    /// "Installing in Scout… (4 of 5)".
    private var busyText: String? {
        guard isInstalling else { return nil }
        if case .installing(let profile, let done, let total) = model.phase {
            return String(localized: "Installing in \(profile)… (\(done + 1) of \(total))")
        }
        return String(localized: "Installing on \(gateway)…")
    }

    private func install() {
        started = true
        Task { await model.install(only: [plugin.name]) }
    }
}

/// Everything above the bar: hero, What you get, What it can do, the promise, the source.
struct AppPluginReviewContent: View {
    let workspace: BotWorkspace
    let plugin: AppPlugin
    var showsHero = true

    private var model: AppPluginsModel { workspace.plugins }
    private var gateway: String { workspace.bot.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if showsHero {
                PluginHero(tile: plugin.tile, name: plugin.words.title, line: plugin.words.tagline,
                           tags: PluginTags(forThisApp: true, maker: plugin.words.maker, version: plugin.version))
            }
            PluginSection(title: String(localized: "What you get")) {
                ForEach(plugin.words.benefits, id: \.self) { BenefitRow(benefit: $0) }
            }
            PluginSection(title: String(localized: "What it can do on \(gateway)"),
                          footer: String(localized: "From the plugin’s manifest at this commit.")) {
                ForEach(plugin.words.review(gateway)) { CapabilityRowView(line: $0) }
            }
            DisclosureNote(label: String(localized: "From Caffeinated Code"), text: plugin.words.promise(gateway))
            PluginSection(title: String(localized: "Source"),
                          footer: String(localized: "Not in the Hermes catalog yet, so Hermes calls it a custom source. The app installs the commit it was tested with, keeps it current, and asks first if an update needs more access.")) {
                PluginInfoRow(label: String(localized: "Made by"), value: String(localized: "\(plugin.words.maker), who make this app"))
                repositoryRow
                PluginInfoRow(label: String(localized: "Version"), value: String(localized: "\(plugin.version) · pinned to \(String(plugin.ref.prefix(7)))"))
                PluginInfoRow(label: String(localized: "Installs into"), value: AppPluginsModel.places(allProfiles, title: model.title(of:)))
                PluginInfoRow(label: String(localized: "Updates"), value: String(localized: "Kept current by this app"))
            }
        }
    }

    private var allProfiles: [String] {
        AppPluginsModel.profiles(workspace.roster?.profiles.map(\.name) ?? [])
    }

    @ViewBuilder private var repositoryRow: some View {
        if let url = URL(string: "https://github.com/\(plugin.repo)"), WebLink.isWeb(url) {
            Link(destination: url) {
                PluginInfoRow(label: String(localized: "Repository"), value: plugin.repo, valueTint: Theme.link)
            }
            .buttonStyle(.plain)
        } else {
            PluginInfoRow(label: String(localized: "Repository"), value: plugin.repo)
        }
    }
}

// MARK: - After it installs

/// `pluginInstalled`: what's on now, what starts with the next chat, then one way to try it, or
/// the restart that finishes it.
struct AppPluginInstalledPage: View {
    let workspace: BotWorkspace
    let plugin: AppPlugin
    let result: PluginActionResult?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.pluginReviewExit) private var exit
    @State private var pendingRestart: PendingRestart?
    private var model: AppPluginsModel { workspace.plugins }
    private var gateway: String { workspace.bot.name }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 8) {
                    PluginTile(symbol: plugin.words.symbol, ink: true, size: 68)
                    Text("\(plugin.words.title) Is On")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Theme.primaryText)
                        .multilineTextAlignment(.center)
                    Text("In \(model.placesWith(plugin)) on \(gateway) · v\(plugin.version)")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                if !ready.isEmpty {
                    PluginSection(title: String(localized: "Ready now")) {
                        ForEach(ready) { line in
                            ResultLine(symbol: "checkmark.circle.fill", tint: Theme.success, words: line.words,
                                       mono: line.mono + " · " + String(localized: "live in the gateway"))
                        }
                    }
                }
                if let next {
                    PluginSection(title: String(localized: "From your next chat"),
                                  footer: String(localized: "Chats already open keep going as they were: Hermes reads a plugin’s tools when a chat starts.")) {
                        ResultLine(symbol: "clock", tint: Theme.secondaryText, words: next.words, mono: next.mono)
                    }
                }
                if model.needsRestart, let reason = plugin.words.restartReason {
                    RestartNote(reason: reason, error: model.restartError, gateway: gateway)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.sheetBackground)
        .navigationBarBackButtonHidden(exit == nil)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Done"), systemImage: "checkmark") { leave() }
            }
        }
        .safeAreaBar(edge: .bottom) { bar.frame(maxWidth: 560) }
    }

    private func leave() { leavePluginPage(exit, dismiss) }

    /// Hooks and commands Hermes says it switched on, in the review's words.
    private var ready: [CapabilityLine] {
        guard let activation = result?.activation else { return [] }
        let live = Set(activation.activatedHooks + activation.activatedCommands.map { "command \($0)" })
        return plugin.words.review(gateway).compactMap { line in
            let names = line.names.filter(live.contains)
            return names.isEmpty ? nil : CapabilityLine(line.kind, line.words, names: names)
        }
    }

    private var next: CapabilityLine? {
        guard let activation = result?.activation, activation.hasNextChat else { return nil }
        let names = activation.deferredTools + (activation.deferredPrompt.isEmpty ? [] : [String(localized: "prompt section")])
        return CapabilityLine(.prompt, String(localized: "\(plugin.words.feature), in every chat you start from now"), names: names)
    }

    @ViewBuilder private var bar: some View {
        if model.needsRestart, plugin.words.restartReason != nil {
            InstallBar(title: String(localized: "Restart Gateway"),
                       busy: model.phase == .restarting ? String(localized: "Restarting \(gateway)…") : nil,
                       caption: String(localized: "Later leaves “Restart the gateway to finish” in Settings."),
                       isEnabled: !model.isBusy, link: String(localized: "Later"), onLink: { leave() }) {
                Task {
                    pendingRestart = await workspace.setup.confirmingRestart {
                        await model.restartGateway()
                        if model.restartError == nil { leave() }
                    }
                }
            }
            .restartWarning($pendingRestart)
        } else if let prompt = plugin.words.tryPrompt {
            InstallBar(title: String(localized: "Try It in a New Chat"),
                       caption: String(localized: "Starts a chat that asks: “\(prompt)”")) {
                leave()
                workspace.startChat(typing: prompt)
            }
        } else {
            InstallBar(title: String(localized: "Done"), caption: "") { leave() }
        }
    }
}

/// The plugin pages' way out: back to where the review was opened, or, in iPad landscape's right
/// column, back to an empty column.
func leavePluginPage(_ exit: PluginReviewExit?, _ dismiss: DismissAction) {
    if let exit { exit.close() } else { dismiss() }
}

/// One line of the result: a glyph, the words, the names in mono.
private struct ResultLine: View {
    let symbol: String
    let tint: Color
    let words: String
    let mono: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(words).font(.subheadline).foregroundStyle(Theme.primaryText)
                Text(mono).font(.caption2.monospaced()).foregroundStyle(Theme.tertiaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }
}

/// "Restart the gateway to finish", with why, and what went wrong the last time it tried.
struct RestartNote: View {
    let reason: String
    /// Why the last restart didn't happen; the page's bar restarts again.
    var error: Problem?
    var gateway = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            note
            if let error {
                PluginProblemCard(problem: error.without(.tryAgain), gateway: gateway)
            }
        }
    }

    private var note: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "arrow.clockwise")
                .foregroundStyle(Theme.primaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Restart the gateway to finish")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(Theme.pluginCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Terminal

/// `pluginInstallFailed`, and Set Up in Terminal Instead: what went wrong (if anything), then the
/// commands to run on the gateway. The page watches the gateway and closes once the plugin is
/// on everywhere, however it got there.
struct AppPluginTerminalPage: View {
    let workspace: BotWorkspace
    let plugin: AppPlugin
    /// Why an install didn't go through, by profile: Hermes's refusal or a lost connection. Every
    /// profile it failed in gets its card (`docs/errors.md` §11.1 plugin.terminalSteps).
    var failures: [String: PluginFailure] = [:]
    var tryAgain: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.pluginReviewExit) private var exit
    private var model: AppPluginsModel { workspace.plugins }
    private var gateway: String { workspace.bot.name }
    private var isInstalling: Bool { model.installing.contains(plugin.name) }

    /// One card per profile, in order. A failure only in Hermes reads as the plugin's; with
    /// Bots, each names where it failed.
    private var problems: [(profile: String, problem: Problem)] {
        let sorted = failures.sorted { $0.key < $1.key }
        if sorted.count == 1, let only = sorted.first, only.key == "default" {
            return [(only.key, Problem.pluginStep(only.value, plugin: plugin.words.title, gateway: gateway))]
        }
        return sorted.map { (profile: $0.key, problem: model.problem(for: $0.value, in: $0.key)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PluginHero(tile: plugin.tile, name: plugin.words.title, line: plugin.words.tagline, tags: PluginTags(forThisApp: true))
                // The bar below is Try Again, so each card keeps only Check Again, Update and the details.
                ForEach(problems, id: \.profile) { item in
                    PluginProblemCard(problem: item.problem.without(.tryAgain), gateway: gateway, workspace: workspace) { action in
                        if action == .checkAgain { Task { await model.check() } }
                    }
                }
                PluginSection(title: failures.isEmpty ? String(localized: "Set it up in Terminal on \(gateway)")
                                                    : String(localized: "Or set it up in Terminal on \(gateway)"),
                              footer: String(localized: "Run the first line with -p <bot> for each Bot too. This sheet checks \(gateway) and closes by itself when the plugin answers.")) {
                    ForEach(Self.commands(for: plugin), id: \.self) { command in
                        SetupCommand(command: command)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.sheetBackground)
        .safeAreaBar(edge: .bottom) {
            if let tryAgain {
                InstallBar(title: String(localized: "Try Again"), busy: isInstalling ? String(localized: "Installing on \(gateway)…") : nil,
                           caption: changedCaption, isEnabled: model.isOnline && !model.isBusy, action: tryAgain)
                    .frame(maxWidth: 560)
            }
        }
        .task { await watch() }
    }

    private func leave() { leavePluginPage(exit, dismiss) }

    private var changedCaption: String {
        let on = model.survey?.profilesWith(plugin) ?? []
        return on.isEmpty ? String(localized: "Nothing was changed on \(gateway).")
            : String(localized: "It’s on in \(AppPluginsModel.places(on, title: model.title(of:))). Try Again finishes the rest.")
    }

    /// The commands, in the order to run them.
    static func commands(for plugin: AppPlugin) -> [String] {
        var commands = ["hermes plugins install \(plugin.repo) --enable"]
        if plugin.words.restartReason != nil { commands.append("hermes gateway restart") }
        return commands
    }

    /// Every few seconds: is it on everywhere now? Then close with it.
    private func watch() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !model.isBusy else { continue }
            await model.check()
            if model.status(for: plugin).isReady || (model.status(for: plugin) == .restartPending) {
                leave()
                return
            }
        }
    }
}

/// A plugin step that didn't go through, a profile that couldn't be read or a failed restart, on
/// the shared error card (`docs/errors.md` §11.1). Its actions the page doesn't handle go to
/// `onAction`. Given the gateway's `workspace`, a plugin that needs a newer Hermes
/// (`plugin.hermesVersion`) offers Update, which updates Hermes there after the same confirmation
/// as Settings → Setup and follows the run under the card; without it, the card drops Update.
struct PluginProblemCard: View {
    let problem: Problem
    let gateway: String
    var workspace: BotWorkspace?
    var onAction: (Problem.Action) -> Void = { _ in }

    @State private var confirmsUpdate = false
    @State private var update: GatewayJob.Ref?
    @State private var updateRefused = false
    #if os(macOS)
    @Environment(Updater.self) private var updater: Updater?
    #endif

    private var updatesHermes: Bool { problem.id == Problem.hermesVersionID }

    private var shown: Problem {
        var shown = problem
        if updatesHermes, workspace == nil || update != nil { shown = shown.without(.update) }
        // Check for Updates is the Mac app's own Sparkle check; a build that doesn't update
        // itself (and iOS, which updates through TestFlight) keeps Try Again and Copy Details.
        if !checksForUpdates { shown = shown.without(.checkForUpdates) }
        return shown
    }

    private var checksForUpdates: Bool {
        #if os(macOS)
        updater?.isAvailable == true
        #else
        false
        #endif
    }

    private func perform(_ action: Problem.Action) {
        switch action {
        case .update where updatesHermes: confirmsUpdate = true
        case .checkForUpdates:
            #if os(macOS)
            updater?.checkForUpdates()
            #endif
        default: onAction(action)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeldProblemCard(problem: shown, context: Problem.Context(place: .backend, name: gateway)) { action in
                perform(action)
            }
            if let workspace, let update, let job = workspace.setup.job(update) {
                GatewayJobView(job: job, setup: workspace.setup, placement: .card)
            } else if updateRefused {
                Text(SetupCenter.needsBotModeToUpdate)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(String(localized: "Update Hermes on \(gateway)?"), isPresented: $confirmsUpdate,
                            titleVisibility: .visible) {
            Button(String(localized: "Update")) { startUpdate() }
        } message: {
            if let workspace { Text(GatewaySetup.updateConfirmation(workspace.setup.facts)) }
        }
    }

    private func startUpdate() {
        guard let workspace else { return }
        update = workspace.setup.updateHermes()
        updateRefused = update == nil
    }
}

/// `plugin.needsBotMode`: plugins are checked and changed through Bot Mode, which isn't linked
/// for this gateway (`docs/errors.md` §11.1). Set Up Bot Mode opens the gateway's editor, as
/// Settings does; Check Again goes to `onCheckAgain`.
struct PluginsNeedBotModeCard: View {
    let workspace: BotWorkspace
    var onCheckAgain: () async -> Void = {}
    @State private var editing = false

    var body: some View {
        PluginProblemCard(problem: .pluginsNotConnected(gateway: workspace.bot.name), gateway: workspace.bot.name) { action in
            switch action {
            case .setUpBotMode: editing = true
            case .checkAgain: Task { await onCheckAgain() }
            default: break
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                BotEditorView(mode: .edit(workspace.bot)) { editing = false }
            }
            #if os(macOS)
            .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
            #endif
        }
    }
}
