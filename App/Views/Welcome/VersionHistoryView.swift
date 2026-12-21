import HermesKit
import SwiftUI

// Version History (`versionHistory`, `versionHistoryEnd`, `ipadVersionHistory`,
// `macVersionHistory`, `macVersionHistoryOverview`): every build in the bundled changelog, newest
// first, then the private beta day by day and each version's highlights. Settings → About and
// What's New open it; on the Mac it's its own window. Spec: docs/onboarding.md §5.3.

/// iPhone and iPad: the builds as dated cards, pushed in Settings or What's New.
struct VersionHistoryView: View {
    /// A build to scroll to as it opens.
    var focus: String?
    /// `-HERMES_CHANGELOG private` opens the private beta (screenshots).
    @State private var opensPrivateBeta = DebugFlags.versionHistory == "private"

    private let changelog = AppChangelog.shared
    private let current = AppChangelog.currentBuild?.number

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if changelog.versions.isEmpty {
                        Text("This build has no changelog.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    ForEach(changelog.versions) { version in
                        ForEach(version.builds) { build in
                            VersionHistoryBuildHeader(date: build.date, number: build.number, isCurrent: build.number == current)
                            VersionHistoryCard {
                                ForEach(build.groups) { group in
                                    ChangelogGroupView(group: group)
                                }
                            }
                            .id(build.number)
                        }
                        if !version.privateBeta.isEmpty {
                            NavigationLink {
                                PrivateBetaView(version: version)
                            } label: {
                                PrivateBetaRow(span: version.privateBetaSpan)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 20)
                        }
                        VersionOverview(version: version)
                            .padding(.top, 28)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .task {
                guard let focus else { return }
                // After the first layout, so the lazy stack knows where the build sits.
                await Task.yield()
                proxy.scrollTo(focus, anchor: .top)
            }
        }
        .background(Theme.sheetBackground)
        .navigationTitle("Version History")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(isPresented: $opensPrivateBeta) {
            if let version = changelog.versions.first(where: { !$0.privateBeta.isEmpty }) {
                PrivateBetaView(version: version)
            }
        }
    }
}

/// `versionHistoryBuild`'s header: the date, the build and Current on the build this app is.
private struct VersionHistoryBuildHeader: View {
    let date: String
    var number: String?
    var isCurrent = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the accessibility sizes the date and the build take their own lines
        // (`versionHistoryAx5`).
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Text(date)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
            if let number {
                Text("Build \(number)")
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
            }
            if isCurrent {
                TagLabel(title: String(localized: "Current"), style: .ink)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A white card of area groups.
private struct VersionHistoryCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sheetCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The row that opens the private beta: "October 14 to 20, 2026, day by day".
private struct PrivateBetaRow: View {
    let span: String

    var body: some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: "book", ink: true, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Private beta")
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                Text("\(span), day by day")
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
    }
}

/// A version's title, its introduction and its highlights (`versionHistoryEnd`).
private struct VersionOverview: View {
    let version: ChangelogVersion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(version.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                if !version.intro.isEmpty {
                    Text(version.intro)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            if !version.highlights.isEmpty {
                VersionHistoryCard {
                    ForEach(version.highlights) { highlight in
                        HighlightRow(highlight: highlight)
                    }
                }
            }
        }
    }
}

/// One highlight: its 40 pt glyph, its title and what it means.
struct HighlightRow: View {
    let highlight: ChangelogHighlight
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    GlyphTile(symbol: highlight.symbol, ink: true, size: 44)
                    text
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    GlyphTile(symbol: highlight.symbol, ink: true, size: 40)
                    text
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(highlight.title)
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
            Text(highlight.detail)
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The private beta, day by day, newest first.
private struct PrivateBetaView: View {
    let version: ChangelogVersion

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !version.privateBetaIntro.isEmpty {
                    Text(version.privateBetaIntro)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }
                ForEach(version.privateBeta) { day in
                    VersionHistoryBuildHeader(date: day.date)
                    VersionHistoryCard {
                        ForEach(day.groups) { group in
                            ChangelogGroupView(group: group)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.sheetBackground)
        .navigationTitle("Private beta")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if os(macOS)
/// The Mac's Version History window (`macVersionHistory`): days by month in the sidebar, then the
/// private beta and each version's overview; the selected day's builds beside it. ↑ and ↓ move
/// through the days; it opens on the build this app is.
struct VersionHistoryWindow: View {
    static let id = "version-history"

    enum Page: Hashable {
        case day(String)
        case privateBeta(String)
        case overview(String)
    }

    private struct Month: Identifiable {
        let title: String
        var days: [ChangelogDay]
        var id: String { title }
    }

    @Environment(AppModel.self) private var app
    @AppStorage(PreferenceKey.appearance) private var appearance = AppearancePreference.system
    @State private var page: Page?
    @State private var scrollTarget: String?
    /// Counts requests for the page already shown, which change neither the page nor always the
    /// target, so the detail still scrolls back to the build asked for.
    @State private var focusRevision = 0

    private let changelog = AppChangelog.shared
    private let current = AppChangelog.currentBuild?.number

    private var months: [Month] {
        var months: [Month] = []
        for day in changelog.days {
            if let last = months.last, last.title == day.monthTitle {
                months[months.count - 1].days.append(day)
            } else {
                months.append(Month(title: day.monthTitle, days: [day]))
            }
        }
        return months
    }

    var body: some View {
        NavigationSplitView {
            // Picking a page in the sidebar opens it at its start.
            List(selection: Binding(get: { page }, set: { scrollTarget = nil; page = $0 })) {
                ForEach(months) { month in
                    Section(month.title) {
                        ForEach(month.days) { day in
                            HStack(spacing: 8) {
                                Text(day.title)
                                Spacer(minLength: 8)
                                if day.builds.contains(where: { $0.number == current }) {
                                    TagLabel(title: String(localized: "Current"), style: .ink)
                                }
                            }
                            .tag(Page.day(day.date))
                        }
                    }
                }
                Section("Beta") {
                    ForEach(changelog.versions) { version in
                        if !version.privateBeta.isEmpty {
                            Label("Private beta", systemImage: "book")
                                .tag(Page.privateBeta(version.title))
                        }
                        Label(version.title, systemImage: "sparkles")
                            .tag(Page.overview(version.title))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.pageTop)
                        detail
                            .padding(.horizontal, 40)
                            .padding(.vertical, 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                // A new page opens at its start, or at the build asked for, never under its heading.
                .onChange(of: page) { _, _ in
                    proxy.scrollTo(scrollTarget ?? Self.pageTop, anchor: .top)
                }
                .onChange(of: focusRevision) { _, _ in
                    proxy.scrollTo(scrollTarget ?? Self.pageTop, anchor: .top)
                }
            }
            .navigationTitle("Version History")
        }
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { applyFocus() }
        .onChange(of: app.versionHistoryFocus) { _, _ in applyFocus() }
    }

    /// The start of the page, above its heading.
    private static let pageTop = "version-history-page-top"

    /// Selects the build asked for (What's New, the menu, Settings), or this app's build.
    private func applyFocus() {
        #if DEBUG
        if page == nil, DebugFlags.versionHistory == "private",
           let version = changelog.versions.first(where: { !$0.privateBeta.isEmpty }) {
            scrollTarget = nil
            page = .privateBeta(version.title)
            return
        }
        #endif
        let focus = app.versionHistoryFocus ?? (page == nil ? current : nil)
        app.versionHistoryFocus = nil
        guard let focus else { return }
        if let day = changelog.days.first(where: { $0.builds.contains { $0.number == focus } }) {
            // The first build of a day starts with the day's heading, so the page opens at its start.
            show(.day(day.date), at: day.builds.first?.number == focus ? nil : focus)
        } else if page == nil, let version = changelog.versions.first {
            show(.overview(version.title), at: nil)
        }
    }

    /// Opens a page at a build, or at its start when `target` is nil. Asking for the page already
    /// shown scrolls back too, even when the person has scrolled away from the build since.
    private func show(_ newPage: Page, at target: String?) {
        scrollTarget = target
        if page == newPage {
            focusRevision += 1
        } else {
            page = newPage
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .day(let date):
            if let day = changelog.days.first(where: { $0.date == date }) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(day.date)
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(day.builds) { build in
                        HStack(spacing: 8) {
                            Text("Build \(build.number)")
                                .font(.callout)
                                .foregroundStyle(Theme.secondaryText)
                            if build.number == current {
                                TagLabel(title: String(localized: "Current"), style: .ink)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.top, 6)
                        .padding(.bottom, 22)
                        .id(build.number)
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(build.groups) { group in
                                ChangelogGroupView(group: group)
                            }
                        }
                        .padding(.bottom, 28)
                    }
                }
            }
        case .privateBeta(let title):
            if let version = changelog.versions.first(where: { $0.title == title }) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Private beta")
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    Text(version.privateBetaIntro)
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                    ForEach(version.privateBeta) { day in
                        Text(day.date)
                            .font(.headline)
                            .foregroundStyle(Theme.primaryText)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 18)
                            .padding(.bottom, 14)
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(day.groups) { group in
                                ChangelogGroupView(group: group)
                            }
                        }
                    }
                }
            }
        case .overview(let title):
            if let version = changelog.versions.first(where: { $0.title == title }) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(version.title)
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    Text(version.intro)
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(version.highlights) { highlight in
                            HighlightRow(highlight: highlight)
                        }
                    }
                }
            }
        case nil:
            Text("This build has no changelog.")
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

/// App menu → What's New…: the Version History window on this build.
struct WhatsNewMenuItem: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("What’s New…") {
            model.versionHistoryFocus = AppChangelog.currentBuild?.number
            openWindow(id: VersionHistoryWindow.id)
        }
    }
}
#endif
