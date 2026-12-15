import HermesKit
import SwiftUI

/// The sidebar's Projects section in Chats mode (`blocks/sidebar.elyx` → `sidebar`, `macSidebar`):
/// pinned and recent projects, at most five, then All Projects. On the Mac each project is a
/// disclosure row whose lanes (branch or worktree) indent under it.
struct ProjectSidebarSection: View {
    let workspace: BotWorkspace

    /// Collapsed until opened: the chats come first (`docs/inbox.md` §2).
    @AppStorage("sidebar.projectsExpanded") private var isExpanded = false

    private var projects: ProjectsModel { workspace.projects }

    var body: some View {
        if projects.isAvailable {
            ProjectSidebarHeader(projects: projects, isExpanded: isExpanded) {
                withAnimation(Theme.snappy) { isExpanded.toggle() }
            }
            .equatable()
            // The list reads a row's insets, separator and background only outside the equatable
            // wrapper; set inside it, they never reach the row.
            .modifier(SidebarRowInsets())
            if isExpanded {
                ForEach(projects.sidebarProjects) { node in
                    #if os(macOS)
                    MacProjectRows(workspace: workspace, node: node)
                    #else
                    ProjectSidebarRow(workspace: workspace, node: node)
                    #endif
                }
                AllProjectsRow(workspace: workspace)
            }
        }
    }
}

/// The section's heading, a button that opens and closes it. It reads only the number of
/// projects, which the model changes only when that number does, so a chat moving or a project's
/// time changing never redraws it. It gets the open state as a value, not a binding to the stored
/// setting: through a binding every write to the app's settings redrew it.
private struct ProjectSidebarHeader: View, Equatable {
    let projects: ProjectsModel
    let isExpanded: Bool
    let toggle: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated { lhs.projects === rhs.projects && lhs.isExpanded == rhs.isExpanded }
    }

    var body: some View {
        Button(action: toggle) {
            HStack {
                // Collapsed, it says how many there are ("Projects · 3").
                Text(isExpanded ? String(localized: "Projects") : String(localized: "Projects · \(projects.activeProjectCount)"))
                    .contentTransition(.opacity)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
            }
            .font(SidebarMetrics.sectionFont)
            .foregroundStyle(Theme.tertiaryText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .accessibilityLabel("Projects")
        .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        .accessibilityHint(isExpanded ? String(localized: "Hides your projects") : String(localized: "Shows your projects"))
        .accessibilityAddTraits(.isHeader)
    }
}

/// All Projects, under the section's projects.
private struct AllProjectsRow: View {
    let workspace: BotWorkspace

    var body: some View {
        let count = workspace.projects.activeProjects.count
        SidebarRow(isSelected: workspace.selected.isSelected(.allProjects)) {
            workspace.pick(.allProjects)
        } label: {
            HStack(spacing: SidebarMetrics.rowPadding) {
                OutlineTile(symbol: "square.grid.2x2", size: ProjectSidebarRow.tileSize)
                    #if os(macOS)
                    .padding(.leading, MacProjectRows.disclosureWidth)
                    #endif
                Text("All Projects")
                    .font(SidebarMetrics.titleFont)
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 4)
                Text(count, format: .number)
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .accessibilityLabel(String(localized: "All Projects, \(count) projects"))
    }
}

/// One project in the iPhone chat list or the sidebar (`projectRow`): tile, name, then a working dot
/// or the chat count. Long-press for the project menu.
struct ProjectSidebarRow: View {
    let workspace: BotWorkspace
    let node: ProjectNode

    #if os(macOS)
    static let tileSize: CGFloat = 16
    #else
    static let tileSize: CGFloat = 24
    #endif

    private var projects: ProjectsModel { workspace.projects }

    var body: some View {
        let isSelected = workspace.selected.isSelected(.project(node.id))
        SidebarRow(isSelected: isSelected) {
            workspace.pick(.project(node.id))
        } label: {
            ProjectRowLabel(workspace: workspace, node: node, isSelected: isSelected)
        }
        .contextMenu {
            ProjectMenuItems(workspace: workspace, projectID: node.id)
        }
    }
}

/// Tile, name, working dot or count, for the sidebar rows.
struct ProjectRowLabel: View {
    let workspace: BotWorkspace
    let node: ProjectNode
    var isSelected = false

    var body: some View {
        let projects = workspace.projects!
        let working = projects.isWorking(node.id)
        HStack(spacing: SidebarMetrics.rowPadding) {
            ProjectTile(appearance: projects.appearance(node.id), size: ProjectSidebarRow.tileSize)
            Text(projects.project(node.id)?.name ?? node.label)
                .font(isSelected ? SidebarMetrics.selectedTitleFont : SidebarMetrics.navFont)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            if working {
                StatusDot(color: Theme.warning)
            } else {
                Text(node.sessionCount, format: .number)
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ProjectRowLabel.accessibilityText(name: projects.project(node.id)?.name ?? node.label, count: node.sessionCount, working: working))
    }

    /// "Hermes App, project, 9 chats" or "Hermes App, project, working".
    static func accessibilityText(name: String, count: Int, working: Bool) -> String {
        working
            ? String(localized: "\(name), project, working")
            : String(localized: "\(name), project, \(ProjectCount.chats(count))")
    }
}

#if os(macOS)
/// A project on the Mac (`macProjectRow*`, `macLaneRow`): a disclosure arrow that shows its lanes;
/// a lane opens the project home scrolled to it.
struct MacProjectRows: View {
    let workspace: BotWorkspace
    let node: ProjectNode

    static let disclosureWidth: CGFloat = 16

    private var projects: ProjectsModel { workspace.projects }
    private var isExpanded: Bool { projects.expandedIDs.contains(node.id) }

    var body: some View {
        let isSelected = workspace.selected.isSelected(.project(node.id)) && projects.focusLane == nil
        SidebarRow(isSelected: isSelected) {
            projects.focusLane = nil
            workspace.pick(.project(node.id))
        } label: {
            HStack(spacing: 0) {
                Button {
                    toggle()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: Self.disclosureWidth, height: SidebarMetrics.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? String(localized: "Collapse \(node.label)") : String(localized: "Expand \(node.label)"))
                ProjectRowLabel(workspace: workspace, node: node, isSelected: isSelected)
            }
        }
        .contextMenu {
            ProjectMenuItems(workspace: workspace, projectID: node.id)
        }
        .task(id: isExpanded) {
            if isExpanded, projects.details[node.id] == nil { await projects.loadDetail(node.id) }
        }
        if isExpanded {
            if workspace.roster != nil { boardRow }
            ForEach(lanes) { lane in
                laneRow(lane)
            }
        }
    }

    /// The project's Board (⇧⌘B), first under the project.
    private var boardRow: some View {
        let isSelected = workspace.selected.isSelected(.board(node.id))
        return SidebarRow(isSelected: isSelected) {
            workspace.pick(.board(node.id))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                    .font(.caption2)
                    .foregroundStyle(Theme.tertiaryText)
                Text("Board")
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 4)
                let needsYou = workspace.board(for: node.id).needsYouCount
                if needsYou > 0 {
                    Text(needsYou, format: .number)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.warning)
                }
            }
            .padding(.leading, Self.disclosureWidth + 16)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Board, \(node.label)"))
    }

    /// Branches and worktrees with chats (card worktrees live on the project home).
    private var lanes: [ProjectLane] {
        (projects.details[node.id] ?? node).lanes.filter { $0.kind != .tasks && (!$0.sessions.isEmpty || projects.details[node.id] == nil) }
    }

    private func laneRow(_ lane: ProjectLane) -> some View {
        let isSelected = workspace.selected.isSelected(.project(node.id)) && projects.focusLane == lane.id
        return SidebarRow(isSelected: isSelected) {
            projects.focusLane = lane.id
            workspace.pick(.project(node.id))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption2)
                    .foregroundStyle(Theme.tertiaryText)
                Text(lane.displayName)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if !lane.sessions.isEmpty {
                    Text(lane.sessions.count, format: .number)
                        .font(.subheadline)
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .padding(.leading, Self.disclosureWidth + 16)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(lane.displayName), \(lane.kind == .main ? String(localized: "branch") : String(localized: "worktree")), \(ProjectCount.chats(lane.sessions.count))"))
    }

    private func toggle() {
        withAnimation(Theme.snappy) {
            if isExpanded { projects.expandedIDs.remove(node.id) } else { projects.expandedIDs.insert(node.id) }
        }
    }
}
#endif

/// The project menu (`projectMenu`): Edit, Add Folder, Copy Path, Pin, then Archive and Delete.
struct ProjectMenuItems: View {
    let workspace: BotWorkspace
    let projectID: String

    private var projects: ProjectsModel { workspace.projects }

    var body: some View {
        Button("Edit Project…", systemImage: "pencil") {
            projects.editing = .edit(projectID)
        }
        Button("Add Folder…", systemImage: "folder") {
            projects.addingFolder = projectID
        }
        if let path = projects.project(projectID)?.primaryPath {
            Button("Copy Path", systemImage: "doc.on.doc") {
                Pasteboard.copy(path)
            }
        }
        if projects.isPinned(projectID) {
            Button("Unpin from Sidebar", systemImage: "pin.slash") {
                projects.setPinned(projectID, false)
            }
        } else {
            Button("Pin to Sidebar", systemImage: "pin") {
                projects.setPinned(projectID, true)
            }
        }
        Divider()
        Button("Archive", systemImage: "archivebox") {
            Task { await projects.attempt(String(localized: "archive"), project: projectID) { try await projects.archive(projectID) } }
        }
        Button("Delete Project…", systemImage: "trash", role: .destructive) {
            projects.deleting = projectID
        }
    }
}

extension ProjectLane {
    /// What a lane is called: the branch for the main checkout and for a worktree whose chats all
    /// recorded one (the gateway names worktree lanes by folder), "Card worktrees" for the Board's runs.
    var displayName: String {
        switch kind {
        case .main: return label
        case .tasks: return String(localized: "Card worktrees")
        case .worktree:
            let branches = Set(sessions.compactMap(\.gitBranch))
            if branches.count == 1, let branch = branches.first, !branch.isEmpty { return branch }
            return label
        }
    }
}
