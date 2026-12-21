#if os(macOS)
import HermesKit
import SwiftUI

/// ⌘K on the Mac (`screens/mac/search.elyx` → `macSearch`): a glass palette over the window with
/// Chats (snippet rows, at most 3, then Show All Results), Projects and Actions. Keyboard only
/// works: ↑↓ move, Return opens, ⌘Return opens in a new window, ⌘1–⌘3 open a project, Esc closes.
/// While a result tab has focus in this window, Actions & Results comes first with that tab's
/// commands (`macQuickOpenResultsPalette`, docs/inspector.md §2.10).
struct SearchPalette: View {
    let workspace: BotWorkspace
    let router: WindowRouter

    @State private var search: ChatSearch
    @State private var selected = 0
    @Environment(\.openWindow) private var openWindow

    init(workspace: BotWorkspace, router: WindowRouter) {
        self.workspace = workspace
        self.router = router
        _search = State(initialValue: ChatSearch(workspace: workspace))
    }

    enum Item: Hashable {
        case chat(ChatSearch.Hit)
        case recent(HermesSession)
        case showAll
        case project(HermesProject)
        case newChat(projectID: String?, name: String?)
        case find(String)
        case result(ResultCommand)
    }

    private struct Section: Identifiable {
        let id: String
        let title: String
        var trailing: String?
        let items: [Item]
    }

    /// The result with focus in this window, when there is one.
    private var focusedResult: FocusedResult? {
        guard let result = MacResultWindows.shared.focusedResult(), result.window == .chat(router.windowID) else { return nil }
        return result
    }

    private var sections: [Section] {
        var sections: [Section] = []
        let typed = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let results = resultSection(typed) { sections.append(results) }
        if typed.isEmpty {
            let recent = workspace.sessions.prefix(3).map(Item.recent)
            if !recent.isEmpty { sections.append(Section(id: "recent", title: String(localized: "Recent Chats"), items: recent)) }
        } else if !search.hits.isEmpty {
            var items = search.hits.prefix(3).map(Item.chat)
            if search.hits.count > 3 { items.append(.showAll) }
            sections.append(Section(id: "chats", title: String(localized: "Chats · \(search.hits.count)"), items: items))
        }
        let projects = typed.isEmpty ? [] : search.projects
        if !projects.isEmpty {
            sections.append(Section(id: "projects", title: String(localized: "Projects"), items: projects.prefix(3).map(Item.project)))
        }
        var actions: [Item] = []
        let active = workspace.projects.activeProjectID.flatMap { workspace.projects.projects[$0] }
        actions.append(.newChat(projectID: active?.id, name: active?.name))
        if !typed.isEmpty, case .session? = workspace.selection {
            actions.append(.find(typed))
        }
        sections.append(Section(id: "actions", title: String(localized: "Actions"), items: actions))
        return sections
    }

    private var items: [Item] { sections.flatMap(\.items) }

    /// Actions & Results: the focused result's commands that act now, the ones whose title has
    /// what's typed in it (or every one when the query is "result").
    private func resultSection(_ typed: String) -> Section? {
        guard let result = focusedResult else { return nil }
        let wantsAll = typed.isEmpty || "results".localizedCaseInsensitiveContains(typed)
        let items = MacResultWindows.shared.paletteItems()
            .filter { $0.isEnabled }
            .filter { wantsAll || resultTitle($0.command, result).localizedCaseInsensitiveContains(typed) }
            .map { Item.result($0.command) }
        guard !items.isEmpty else { return nil }
        let window = MacResultWindows.shared.number(of: router.windowID).map { String(localized: "Window \($0)") }
        let scope = [window, result.source.chatTitle].compactMap { $0 }.joined(separator: " · ")
        return Section(id: "results", title: String(localized: "Actions & Results"),
                       trailing: String(localized: "Scoped to \(scope)"), items: items)
    }

    /// A result row's title: the command and what it acts on.
    private func resultTitle(_ command: ResultCommand, _ result: FocusedResult) -> String {
        switch command {
        case .openResult:
            let tab = MacResultWindows.shared.tab(of: result)?.title
            let turn = result.source.turn.map { String(localized: "Turn \($0)") }
            let what = [tab, turn].compactMap { $0 }.joined(separator: ", ")
            return what.isEmpty ? command.title : "\(command.title) · \(what)"
        case .returnToSource:
            let window = MacResultWindows.shared.number(of: router.windowID).map { String(localized: "Window \($0)") }
            if let turn = result.source.turn {
                let place = window.map { " (\($0))" } ?? ""
                return "\(command.title) · \(String(localized: "Turn \(turn)"))\(place)"
            }
            return "\(command.title) · \(result.source.chatTitle)"
        default:
            return command.title
        }
    }

    var body: some View {
        let sections = sections
        let items = sections.flatMap(\.items)
        VStack(spacing: 0) {
            field(items: items)
            Divider().overlay(Theme.hairline)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            header(section)
                            ForEach(section.items, id: \.self) { item in
                                let index = items.firstIndex(of: item) ?? 0
                                row(item, index: index)
                                    .id(item)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 440)
                .opacity(search.isLoading && !search.shownQuery.isEmpty ? 0.6 : 1)
                .onChange(of: selected) { _, index in
                    if items.indices.contains(index) { proxy.scrollTo(items[index]) }
                }
            }
            if sections.first?.id == "results" {
                Text("↑↓ Select · ↩ Open")
                    .font(.caption2)
                    .foregroundStyle(Theme.tertiaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: Theme.shadow, radius: 30, y: 12)
        .onAppear {
            #if DEBUG
            if let text = UserDefaults.standard.string(forKey: "HERMES_PALETTE"), !text.isEmpty { search.query = text }
            #endif
        }
        .onChange(of: search.hits) { selected = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search")
        .accessibilityAddTraits(.isModal)
    }

    /// A section's title, with what it's scoped to on the trailing side; at large text sizes
    /// the scope wraps under the title instead of clipping.
    private func header(_ section: Section) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                headerTitle(section.title)
                Spacer(minLength: 8)
                if let trailing = section.trailing { headerTrailing(trailing) }
            }
            VStack(alignment: .leading, spacing: 2) {
                headerTitle(section.title)
                if let trailing = section.trailing { headerTrailing(trailing) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 3)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func headerTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.secondaryText)
    }

    private func headerTrailing(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(Theme.secondaryText)
    }

    // MARK: Field

    private func field(items: [Item]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            MacSearchField(text: $search.query, prompt: String(localized: "Search chats, projects and actions"),
                           font: .preferredFont(forTextStyle: .title3), focusesOnAppear: true) { key in
                handle(key, items: items)
            }
            if search.isLoading { Spinner() }
            Text("esc")
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    /// The field is an `NSTextField` (`MacSearchField`, `docs/search.md` §3), so the palette's keys
    /// come from it rather than from SwiftUI.
    private func handle(_ key: MacSearchField.Key, items: [Item]) -> Bool {
        switch key {
        case .down:
            move(1, count: items.count)
        case .up:
            move(-1, count: items.count)
        case .escape:
            close()
        case .open(let newWindow):
            if items.indices.contains(selected) { open(items[selected], newWindow: newWindow) }
        case .command(let digit):
            let projects = items.compactMap { item -> Item? in if case .project = item { item } else { nil } }
            guard digit <= 3, projects.indices.contains(digit - 1) else { return false }
            open(projects[digit - 1], newWindow: false)
        }
        return true
    }

    private func move(_ step: Int, count: Int) {
        guard count > 0 else { return }
        selected = min(max(selected + step, 0), count - 1)
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ item: Item, index: Int) -> some View {
        Button {
            open(item, newWindow: false)
        } label: {
            label(for: item)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(index == selected ? Theme.rowSelected : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { if $0 { selected = index } }
        .accessibilityAddTraits(index == selected ? .isSelected : [])
    }

    @ViewBuilder
    private func label(for item: Item) -> some View {
        switch item {
        case .chat(let hit):
            SearchResultRow(hit: hit, time: search.time(of: hit), place: search.place(of: hit), isCompact: true) {}
                .allowsHitTesting(false)
        case .recent(let session):
            actionLabel(symbol: "bubble.left", title: session.displayTitle, shortcut: nil)
        case .showAll:
            actionLabel(symbol: "list.bullet", title: String(localized: "Show All Results"), shortcut: nil)
        case .project(let project):
            let path = project.primaryPath.map(CheckpointsModel.shortened) ?? ""
            let number = (search.projects.firstIndex(of: project) ?? 0) + 1
            actionLabel(symbol: "folder", title: path.isEmpty ? project.name : "\(project.name) · \(path)", shortcut: number <= 3 ? "⌘\(number)" : nil)
        case .newChat(_, let name):
            actionLabel(symbol: "square.and.pencil", title: name.map { String(localized: "New Chat in \($0)") } ?? String(localized: "New Chat"), shortcut: "⌘N")
        case .find(let text):
            actionLabel(symbol: "text.magnifyingglass", title: String(localized: "Find “\(text)” in This Chat"), shortcut: "⌘F")
        case .result(let command):
            if let result = focusedResult {
                resultLabel(command, result)
            }
        }
    }

    private func resultLabel(_ command: ResultCommand, _ result: FocusedResult) -> some View {
        let symbol = switch command {
        case .openResult: "plus.forwardslash.minus"
        case .returnToSource: "arrow.uturn.backward"
        default: "macwindow"
        }
        return HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(command == .openResult ? Theme.ink : Theme.secondaryText)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(resultTitle(command, result))
                    .font(.subheadline)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                if command == .openResult, let path = result.gatewayPath {
                    Text(path)
                        .font(.caption2)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            Text(command.combo.description)
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }

    private func actionLabel(symbol: String, title: String, shortcut: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let shortcut {
                Text(shortcut)
                    .font(.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 28)
    }

    // MARK: Acting

    private func open(_ item: Item, newWindow: Bool) {
        let query = search.query
        close()
        switch item {
        case .result(let command):
            // After the palette closed, so the command acts on the window rather than on ⌘K.
            MacResultWindows.shared.perform(command)
            return
        case .chat(let hit):
            workspace.open(hit)
        case .recent(let session):
            workspace.sidebarMode = .chats
            workspace.pick(.session(session.stableID))
        case .showAll:
            // The sidebar's search, filtered in place.
            workspace.sidebarMode = .chats
            workspace.searchText = query
            router.focusSidebarSearch()
        case .project(let project):
            workspace.sidebarMode = .chats
            workspace.pick(.project(project.id))
        case .newChat(let projectID, _):
            workspace.sidebarMode = .chats
            workspace.startNewChat(inProject: projectID)
        case .find(let text):
            workspace.currentConversation.find(text)
        }
        // Every window shows the gateway's selection; ⌘Return gives it a window of its own.
        if newWindow { openWindow(id: HermesApp.mainWindow) }
    }

    private func close() {
        router.showsSearchPalette = false
    }
}
#endif
