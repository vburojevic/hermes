import HermesKit
import HermesMarkdown
import OSLog
import SwiftUI

// MARK: - Files

/// The Files tab: the chat's folder as a tree (`fileTreeRow`) with git letters. A file opens in
/// its own File tab.
struct FilesTabView: View {
    let inspector: InspectorModel
    let tree: FileTreeModel
    var selectedPath: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if let problem = tree.problems[tree.root] {
                    problemCard(problem)
                }
                ForEach(tree.rows, id: \.entry.path) { row in
                    FileTreeRow(entry: row.entry, depth: row.depth, isExpanded: tree.expanded.contains(row.entry.path),
                                letter: row.entry.isDirectory ? nil : tree.letter(for: row.entry.path),
                                isSelected: row.entry.path == selectedPath) {
                        if row.entry.isDirectory {
                            withAnimation(Theme.snappy) { tree.toggle(row.entry) }
                        } else {
                            inspector.openFile(row.entry.path)
                        }
                    }
                    if row.entry.isDirectory, tree.expanded.contains(row.entry.path), let problem = tree.problems[row.entry.path] {
                        problemCard(problem)
                            .padding(.leading, CGFloat(row.depth + 1) * 14)
                    }
                }
                if tree.loading.contains(tree.root), tree.rows.isEmpty {
                    SkeletonRows(count: 4, twoLines: false)
                        .padding(12)
                }
            }
            .padding(6)
        }
        .refreshable { await tree.refresh() }
        .task { await tree.loadIfNeeded() }
    }

    /// A folder that couldn't be listed says why, in place of its rows (`docs/errors.md` §10.3).
    private func problemCard(_ problem: Problem) -> some View {
        HeldProblemCard(problem: problem, context: inspector.problemContext) { action in
            if action == .tryAgain { Task { await tree.refresh() } }
        }
        .padding(6)
    }
}

/// `fileTreeRow`: disclosure, folder or file glyph, name, git letter.
private struct FileTreeRow: View {
    let entry: WorkspaceEntry
    let depth: Int
    let isExpanded: Bool
    let letter: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.tertiaryText)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .opacity(entry.isDirectory ? 1 : 0)
                    .frame(width: 10)
                Image(systemName: entry.isDirectory ? "folder" : "doc")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 15)
                Text(entry.name)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let letter {
                    Text(letter)
                        .font(.caption2.weight(.semibold).monospaced())
                        .foregroundStyle(GitLetter.color(letter))
                }
            }
            .padding(.leading, 6 + CGFloat(depth) * 14)
            .padding(.trailing, 6)
            .frame(minHeight: 26)
            .background(isSelected ? Theme.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibility))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var accessibility: String {
        var parts = [entry.name, entry.isDirectory ? String(localized: "folder") : String(localized: "file")]
        if let letter { parts.append(GitLetter.name(letter)) }
        if entry.isDirectory { parts.append(isExpanded ? String(localized: "expanded") : String(localized: "collapsed")) }
        return parts.joined(separator: ", ")
    }
}

/// Git status letters and their colours (`changeRow`, `fileTreeRow`).
enum GitLetter {
    static func color(_ letter: String) -> Color {
        switch letter {
        case "A": Theme.success
        case "D", "U": Theme.danger
        default: Theme.warning
        }
    }

    static func name(_ letter: String) -> String {
        switch letter {
        case "A": String(localized: "added")
        case "D": String(localized: "deleted")
        case "U": String(localized: "conflict")
        case "R": String(localized: "renamed")
        default: String(localized: "modified")
        }
    }
}

// MARK: - File

/// A File tab (`macInspectorFiles`): the path, Edited and Save, then the code with line numbers;
/// a picture or video shows as media and a document (PDF, Office, iWork) in Quick Look. Wide
/// panels keep the project tree beside it.
struct FileTabView: View {
    let inspector: InspectorModel
    let editor: FileEditorModel

    /// Whether the panel is wide enough for the project tree. Only this is kept, never the width
    /// itself: a width the layout read back on every pass rebuilt the tab without end.
    @State private var isWide = false

    var body: some View {
        HStack(spacing: 0) {
            if isWide, let root = inspector.workingFolder, editor.path.hasPrefix(root) {
                FilesTabView(inspector: inspector, tree: inspector.tree(root: root), selectedPath: editor.path)
                    .frame(width: 200)
                    .task { await inspector.tree(root: root).reveal(editor.path) }
                Divider().overlay(Theme.hairline)
            }
            // A picture or video opens as media and a document in Quick Look, never
            // read as text (docs/inspector.md §2.8, §2.9).
            if let type = MediaFileType(path: editor.path) {
                FileMediaView(inspector: inspector, path: editor.path, type: type)
                    .id(editor.path)
            } else if let type = DocumentFileType(path: editor.path) {
                FileDocumentView(inspector: inspector, path: editor.path, type: type)
                    .id(editor.path)
            } else {
                FileEditorView(inspector: inspector, editor: editor)
            }
        }
        // A margin either side of the edge, so a width that settles near it can't add the tree
        // and drop it again on every pass.
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
            let wide = isWide ? width >= 520 : width >= 560
            if wide != isWide { isWide = wide }
        }
    }
}

private struct FileEditorView: View {
    let inspector: InspectorModel
    let editor: FileEditorModel
    /// What the edit changed, worked out off the main thread a moment after typing stops, so
    /// moving the caret or resizing never runs the diff.
    @State private var changes = TextChanges.none

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            if let conflict = editor.conflict, case .changedOnGateway = conflict {
                conflictNote
            }
            if let problem = editor.saveProblem {
                HeldProblemCard(problem: problem, context: inspector.problemContext)
                    .padding(12)
            }
            content
            if editor.hasLoaded {
                Divider().overlay(Theme.hairline)
                Text(statusLine)
                    .font(.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
            }
        }
        .task { await editor.loadIfNeeded() }
        .task(id: Edit(original: editor.original, text: editor.text)) { await recount() }
    }

    /// The texts the changes are worked out between.
    private struct Edit: Equatable {
        let original: String
        let text: String
    }

    private func recount() async {
        let original = editor.original, text = editor.text
        guard original != text else {
            changes = .none
            return
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let changes = await TextChanges.working(from: original, to: text)
        guard !Task.isCancelled else { return }
        self.changes = changes
        #if DEBUG
        Self.logger.debug("file editor: changes counted after the pause, \(changes.count, privacy: .public) lines")
        #endif
    }

    #if DEBUG
    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "frames")
    #endif

    private var header: some View {
        HStack(spacing: 8) {
            Text(relativePath)
                .font(Theme.Typography.code)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if editor.isEdited {
                TagLabel(title: String(localized: "Edited"), style: .warning)
            }
            if editor.isEditable {
                Button {
                    Task { await editor.save() }
                } label: {
                    if editor.isSaving {
                        Spinner()
                    } else {
                        Text("Save")
                    }
                }
                .font(.footnote.weight(.semibold))
                .inkFilledButton()
                .disabled(!editor.isEdited || editor.isSaving)
                .keyboardShortcut("s", modifiers: .command)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
    }

    @ViewBuilder
    private var content: some View {
        if let problem = editor.loadProblem {
            ScrollView {
                HeldProblemCard(problem: problem, context: inspector.problemContext, size: .screen) { action in
                    if action == .tryAgain { Task { await editor.load() } }
                }
                .frame(maxWidth: 520)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("inspector.fileProblem")
        } else if !editor.hasLoaded {
            Spinner(size: .regular).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if editor.isBinary {
            StateMessage(symbol: "doc", title: String(localized: "This file isn't text"), message: nil)
        } else {
            CodeTextView(
                text: Binding(get: { editor.text }, set: { editor.text = $0 }),
                language: editor.language,
                isEditable: editor.isEditable,
                changedLines: changes.lines,
                onCaretLine: { editor.caretLine = $0 }
            )
        }
    }

    /// "Hermes changed this file": Reload or Keep Mine.
    private var conflictNote: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text("Hermes changed this file")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text("It changed on \(inspector.gatewayMachineName) since you opened it.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            Button("Reload") { editor.takeTheirs() }
                .font(.footnote)
                .cardButton()
            Button("Keep Mine") { Task { await editor.keepMine() } }
                .font(.footnote.weight(.semibold))
                .inkFilledButton()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.warningTint)
    }

    private var relativePath: String {
        if let root = inspector.workingFolder, editor.path.hasPrefix(root + "/") { return String(editor.path.dropFirst(root.count + 1)) }
        return editor.path
    }

    /// "TypeScript · line 8 · you changed 1 line · Hermes sees your edit next turn".
    private var statusLine: String {
        var parts: [String] = []
        if let language = CodeHighlighter.displayName(for: editor.language) { parts.append(language) }
        parts.append(String(localized: "line \(editor.caretLine)"))
        if editor.isTruncated { parts.append(String(localized: "first 512 KB, read only")) }
        let changed = editor.isEdited ? changes.count : 0
        if changed > 0 {
            parts.append(changed == 1 ? String(localized: "you changed 1 line") : String(localized: "you changed \(changed) lines"))
        }
        if editor.savedOnce, !editor.isEdited { parts.append(String(localized: "Hermes sees your edit next turn")) }
        return parts.joined(separator: " · ")
    }
}
