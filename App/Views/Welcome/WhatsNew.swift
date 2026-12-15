import HermesKit
import SwiftUI

// What's New (`whatsNew`, `whatsNewCatchUp`, `macWhatsNew`, `macWhatsNewCatchUp`, `ipadWhatsNew`):
// once after an update, on its first launch, never on a first install. It reads the changelog that
// ships inside the app and shows every build since the last one seen, newest first; a feature that
// needs one of the app's plugins has its offer card under its area.
// Spec: docs/onboarding.md §5.

/// The changelog bundled with the app (`CHANGELOG.md`, added by the release before archiving).
enum AppChangelog {
    static let shared: Changelog = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return Changelog(versions: []) }
        return Changelog.parse(text)
    }()

    /// The running app's `CFBundleVersion`; a Debug build is "1".
    static var runningBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    /// The build this app is: tagged Current in Version History.
    static var currentBuild: ChangelogBuild? {
        shared.current(running: runningBuild)
    }
}

/// When What's New shows and what it holds (docs/onboarding.md §5.1).
enum WhatsNewSchedule {
    /// The builds to show now, newest first, if any. A first install marks the current build seen
    /// and shows nothing.
    static func buildsToShow(hasGateways: Bool, defaults: UserDefaults = .standard) -> [ChangelogBuild]? {
        let changelog = AppChangelog.shared
        #if DEBUG
        // `-HERMES_WHATS_NEW YES|multi` shows it regardless (screenshots), `multi` with the four
        // newest builds; `NO` never shows it (UI tests).
        switch defaults.string(forKey: "HERMES_WHATS_NEW") {
        case "NO": return nil
        case "multi": return changelog.builds.isEmpty ? nil : Array(changelog.builds.prefix(WhatsNewGate.shownInFull + 1))
        case .some: return AppChangelog.currentBuild.map { [$0] }
        case nil: break
        }
        #endif
        let decision = WhatsNewGate.decide(
            changelog, running: AppChangelog.runningBuild,
            lastSeen: defaults.string(forKey: WhatsNewGate.lastSeenKey),
            hasLegacySeen: defaults.string(forKey: WhatsNewGate.legacySeenKey) != nil,
            hasGateways: hasGateways)
        switch decision {
        case .nothing:
            return nil
        case .markSeen(let build):
            defaults.set(build, forKey: WhatsNewGate.lastSeenKey)
            return nil
        case .show(let builds):
            return builds.isEmpty ? nil : builds
        }
    }

    static func markSeen(_ builds: [ChangelogBuild], defaults: UserDefaults = .standard) {
        guard let newest = builds.first else { return }
        defaults.set(newest.number, forKey: WhatsNewGate.lastSeenKey)
    }
}

/// The builds one What's New shows.
struct WhatsNewNotice: Identifiable {
    let builds: [ChangelogBuild]
    var id: String { builds.first?.number ?? "" }
}

/// Where What's New pushes on iPhone and iPad.
enum WhatsNewRoute: Hashable {
    /// Version History, scrolled to a build when one is named.
    case history(focus: String?)
}

/// The sheet: "What's New in Hermes", the builds since the last one seen, Continue and Version
/// History.
struct WhatsNewView: View {
    let builds: [ChangelogBuild]
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app: AppModel?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var reviewing: AppPlugin?
    /// Offer cards decided on once: showing one counts as its moment (`PluginAnswers.offered`), so
    /// re-asking while it's up would take it away.
    @State private var offering: Set<String> = []

    private var shown: [ChangelogBuild] { WhatsNewGate.split(builds).shown }
    private var earlier: [ChangelogBuild] { WhatsNewGate.split(builds).earlier }

    var body: some View {
        page
            // Once the app knows where its plugins stand on the gateway.
            .task(id: app?.currentWorkspace?.plugins.survey != nil) {
                guard let workspace = app?.currentWorkspace else { return }
                let plugins = shown.flatMap(\.groups).compactMap(\.plugin)
                for plugin in plugins where PluginOfferCard.shows(plugin, at: .whatsNew, in: workspace) {
                    offering.insert(plugin.name)
                }
            }
            .sheet(item: $reviewing) { plugin in
                if let workspace = app?.currentWorkspace {
                    AppPluginReviewSheet(workspace: workspace, plugin: plugin)
                }
            }
    }

    #if os(macOS)
    private var page: some View {
        VStack(spacing: 0) {
            ScrollView {
                content
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack {
                Button("Version History…") { openHistory(focus: nil) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                Spacer()
                Button("Continue") { dismiss() }
                    .inkDefaultButton()
                    .buttonBorderShape(.capsule)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
    }

    /// The Version History window, at a build when one is named; What's New closes.
    private func openHistory(focus: String?) {
        app?.versionHistoryFocus = focus ?? AppChangelog.currentBuild?.number
        openWindow(id: VersionHistoryWindow.id)
        dismiss()
    }
    #else
    private var page: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, 28)
                    .padding(.top, 40)
                    // Clears the footer's 36 pt fade, so the end of the list rests in full view.
                    .padding(.bottom, 44)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .background(Theme.sheetBackground)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: WhatsNewRoute.self) { route in
                switch route {
                case .history(let focus): VersionHistoryView(focus: focus)
                }
            }
        }
    }

    /// Continue and Version History over the end of the list, which fades out under them.
    private var footer: some View {
        VStack(spacing: 6) {
            Button { dismiss() } label: {
                Text("Continue")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .inkFilledButton()
            NavigationLink(value: WhatsNewRoute.history(focus: nil)) {
                HStack(spacing: 4) {
                    Text("Version History")
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        // The footer stays put, so at the largest sizes it stops growing and leaves the list room.
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .background {
            Theme.sheetBackground
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Theme.sheetBackground.opacity(0), Theme.sheetBackground], startPoint: .top, endPoint: .bottom)
                        .frame(height: 36)
                        .offset(y: -36)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }
    #endif

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What’s New in Hermes")
                #if os(macOS)
                .font(.title2.weight(.bold))
                #else
                .font(.largeTitle.weight(.bold))
                #endif
                .foregroundStyle(Theme.primaryText)
                .accessibilityAddTraits(.isHeader)
            meta
                .padding(.top, 10)
                .padding(.bottom, 22)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, build in
                if shown.count > 1 {
                    if index > 0 {
                        Divider().padding(.top, 6)
                    }
                    WhatsNewBuildHeader(build: build)
                        .padding(.top, index > 0 ? 18 : 0)
                        .padding(.bottom, 14)
                }
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(build.groups) { group in
                        ChangelogGroupView(group: group)
                        if let plugin = group.plugin, let workspace = app?.currentWorkspace, offering.contains(plugin.name) {
                            PluginOfferCard(workspace: workspace, plugin: plugin, moment: .whatsNew) { reviewing = plugin }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            if !earlier.isEmpty {
                earlierRow
            }
        }
    }

    /// `whatsNewMeta`: the version, then the build and its date, or how many updates there were.
    /// At the accessibility sizes the line goes under the version, so the build number never breaks.
    private var meta: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let version = AppChangelog.shared.version(of: builds.first) {
                Text(version)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.controlFill, in: Capsule())
            }
            Group {
                if builds.count == 1, let build = builds.first {
                    Text("Build \(build.number) · \(build.date)")
                } else {
                    Text("\(builds.count) updates since you last opened Hermes")
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// `whatsNewEarlierRow`: the updates beyond the first three, opening Version History at the
    /// newest of them.
    private var earlierRow: some View {
        let label = HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(earlier.count == 1 ? String(localized: "1 earlier update") : String(localized: "\(earlier.count) earlier updates"))
                    .font(.body)
                    .foregroundStyle(Theme.primaryText)
                Text(Changelog.span(earlier.map(\.date)))
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.sheetCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Version History")

        #if os(macOS)
        return Button { openHistory(focus: earlier.first?.number) } label: { label }
            .buttonStyle(.plain)
            .padding(.top, 4)
        #else
        return NavigationLink(value: WhatsNewRoute.history(focus: earlier.first?.number)) { label }
            .buttonStyle(.plain)
            .padding(.top, 4)
        #endif
    }
}

/// `whatsNewBuildHeader`: a build's date, then its number at the trailing edge.
/// At the accessibility sizes the number goes under the date.
private struct WhatsNewBuildHeader: View {
    let build: ChangelogBuild
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(build.date)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            Text("Build \(build.number)")
                .font(.footnote)
                .foregroundStyle(Theme.tertiaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// `whatsNewAreaGroup`: an area's glyph and name, then its changes as bullets. At the
/// accessibility sizes the glyph grows and sits above the name, and the bullets use the full width.
struct ChangelogGroupView: View {
    let group: ChangelogAreaGroup
    @Environment(\.dynamicTypeSize) private var typeSize

    #if os(macOS)
    private let tile: CGFloat = 26
    private let spacing: CGFloat = 12
    #else
    private let tile: CGFloat = 30
    private let spacing: CGFloat = 14
    #endif

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    GlyphTile(symbol: group.symbol, ink: true, size: 44)
                    title
                    lines
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: spacing) {
                        GlyphTile(symbol: group.symbol, ink: true, size: tile)
                        title
                    }
                    lines
                        .padding(.leading, tile + spacing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(group.title)
            #if os(macOS)
            .font(.body.weight(.semibold))
            #else
            .font(.headline)
            #endif
            .foregroundStyle(Theme.primaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(group.lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•")
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                    Text(line)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #if os(macOS)
                .font(.callout)
                #else
                .font(.subheadline)
                #endif
            }
        }
    }
}

extension Changelog {
    /// The version a build belongs to ("1.0 beta").
    func version(of build: ChangelogBuild?) -> String? {
        guard let build else { return nil }
        return versions.first { $0.builds.contains(build) }?.title ?? (build.version.isEmpty ? nil : build.version)
    }
}

/// Shows What's New over the main window once an update has settled (never during setup).
struct WhatsNewPresentation: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var notice: WhatsNewNotice?

    func body(content: Content) -> some View {
        content
            .sheet(item: $notice, onDismiss: { app.isShowingWhatsNew = false }) { notice in
                WhatsNewView(builds: notice.builds)
                    #if os(macOS)
                    .frame(width: 540, height: 640)
                    #else
                    .presentationDetents([.large])
                    #endif
            }
            .task {
                try? await Task.sleep(for: .seconds(1))
                guard app.setupGatewayID == nil,
                      let builds = WhatsNewSchedule.buildsToShow(hasGateways: !app.bots.isEmpty) else { return }
                // Seen once it's up: quitting with it open doesn't bring it back.
                WhatsNewSchedule.markSeen(builds)
                app.isShowingWhatsNew = true
                notice = WhatsNewNotice(builds: builds)
            }
    }
}
