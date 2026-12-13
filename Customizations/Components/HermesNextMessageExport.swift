import HermesKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum HermesNextExportFormat: String, CaseIterable, Identifiable, Sendable {
    case markdown
    case plainText

    var id: String { rawValue }

    var label: String {
        switch self {
        case .markdown: return "Markdown (.md)"
        case .plainText: return String(localized: "Plain Text (.txt)")
        }
    }

    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .plainText: return "txt"
        }
    }

    var contentType: UTType {
        switch self {
        case .markdown: return UTType(filenameExtension: "md") ?? .plainText
        case .plainText: return .plainText
        }
    }
}

nonisolated struct HermesNextExportMessageItem: Identifiable, Hashable, Sendable {
    let id: String
    let isUser: Bool
    let roleName: String
    let timestamp: Date?
    let finalMarkdown: String
    let fallbackMarkdown: String?
    let hasFinalAnswer: Bool
    let previewLine: String
}

nonisolated struct HermesNextExportDocument: Transferable, Sendable {
    let text: String
    let format: HermesNextExportFormat
    let suggestedFilename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { doc in
            Data(doc.text.utf8)
        }
        .suggestedFileName { doc in
            "\(doc.suggestedFilename).\(doc.format.fileExtension)"
        }
    }
}

enum HermesNextExportFormatter {
    static func snapshot(from conversation: ConversationModel) -> (title: String, items: [HermesNextExportMessageItem]) {
        let assistantLabel = conversation.botName ?? String(localized: "Assistant")
        let chatTitle = resolveChatTitle(for: conversation)
        var items: [HermesNextExportMessageItem] = []

        for row in conversation.rows {
            switch row {
            case .user(let entry):
                guard !entry.id.hasPrefix("local-") else { continue }
                let roleName = entry.sender?.name ?? String(localized: "You")
                let body = userMarkdown(for: entry)
                guard !body.isEmpty else { continue }
                items.append(HermesNextExportMessageItem(
                    id: entry.id,
                    isUser: true,
                    roleName: roleName,
                    timestamp: entry.timestamp,
                    finalMarkdown: body,
                    fallbackMarkdown: nil,
                    hasFinalAnswer: true,
                    previewLine: body.replacingOccurrences(of: "\n", with: " ")
                ))
            case .assistant(let turn):
                guard turn.state != .streaming && turn.state != .waitingForApproval else { continue }
                let rawAnswer = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanedAnswer = rawAnswer.isEmpty ? "" : stripMediaLinesOutsideCodeFences(ReplySplitter.readableText(turn.answer))
                let hasFinal = !cleanedAnswer.isEmpty

                let fallback: String? = {
                    guard !hasFinal else { return nil }
                    let readable = stripMediaLinesOutsideCodeFences(turn.copyableText)
                    return readable.isEmpty ? nil : readable
                }()

                guard hasFinal || fallback != nil else { continue }
                let snippetSource = hasFinal ? cleanedAnswer : (fallback ?? "")
                items.append(HermesNextExportMessageItem(
                    id: turn.id,
                    isUser: false,
                    roleName: assistantLabel,
                    timestamp: turn.finishedAt ?? turn.startedAt,
                    finalMarkdown: cleanedAnswer,
                    fallbackMarkdown: fallback,
                    hasFinalAnswer: hasFinal,
                    previewLine: snippetSource.replacingOccurrences(of: "\n", with: " ")
                ))
            case .notice, .command:
                continue
            }
        }
        return (chatTitle, items)
    }

    static func filteredSelection(
        items: [HermesNextExportMessageItem],
        selectedIDs: Set<String>,
        onlyFinalAssistantAnswers: Bool
    ) -> [HermesNextExportMessageItem] {
        items.filter { item in
            guard selectedIDs.contains(item.id) else { return false }
            if onlyFinalAssistantAnswers {
                return !item.isUser && item.hasFinalAnswer
            }
            return true
        }
    }

    static func render(
        title: String,
        items: [HermesNextExportMessageItem],
        selectedIDs: Set<String>,
        onlyFinalAssistantAnswers: Bool,
        format: HermesNextExportFormat,
        exportedAt: Date = .now
    ) -> String {
        let chosen = filteredSelection(
            items: items,
            selectedIDs: selectedIDs,
            onlyFinalAssistantAnswers: onlyFinalAssistantAnswers
        )
        let dateString = exportedAt.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))

        switch format {
        case .markdown:
            var sections: [String] = []
            sections.append("# \(title)\n\n> \(String(localized: "Exported")): \(dateString) · \(chosen.count) \(String(localized: "messages"))")
            for item in chosen {
                let tsSuffix = item.timestamp.map { " (\($0.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))))" } ?? ""
                let content = item.hasFinalAnswer ? item.finalMarkdown : (item.fallbackMarkdown ?? "")
                sections.append("## \(item.roleName)\(tsSuffix)\n\n\(content)")
            }
            return sections.joined(separator: "\n\n---\n\n") + "\n"

        case .plainText:
            var sections: [String] = []
            sections.append("\(title)\n\(String(localized: "Exported")): \(dateString) · \(chosen.count) \(String(localized: "messages"))")
            for item in chosen {
                let tsSuffix = item.timestamp.map { " [\($0.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))]" } ?? ""
                let raw = item.hasFinalAnswer ? item.finalMarkdown : (item.fallbackMarkdown ?? "")
                sections.append("\(item.roleName)\(tsSuffix)\n\(markdownToPlainText(raw))")
            }
            return sections.joined(separator: "\n\n====================\n\n") + "\n"
        }
    }

    static func sanitizeFilename(_ raw: String, now: Date = .now) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let dateTag = now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard !cleaned.isEmpty else { return "HermesNext-Export-\(dateTag)" }
        let truncated = String(cleaned.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(truncated)-\(dateTag)"
    }

    /// Strips `MEDIA:` internal audio lines only outside fenced code blocks (` ``` ` / `~~~`).
    static func stripMediaLinesOutsideCodeFences(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var inFence = false
        var fenceChar: Character = "`"
        var fenceCount = 0
        var kept: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~" {
                let runCount = trimmed.prefix(while: { $0 == first }).count
                if runCount >= 3 {
                    if !inFence {
                        inFence = true
                        fenceChar = first
                        fenceCount = runCount
                    } else if first == fenceChar && runCount >= fenceCount && trimmed.dropFirst(runCount).trimmingCharacters(in: .whitespaces).isEmpty {
                        inFence = false
                    }
                }
            }
            if !inFence && trimmed.hasPrefix("MEDIA:") {
                continue
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func userMarkdown(for entry: UserEntry) -> String {
        var parts: [String] = []
        let body = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { parts.append(body) }

        var attachments: [String] = []
        let imageCount = entry.imagePlaceholderCount + entry.inlineImageURLs.count
        if imageCount > 0 {
            attachments.append("\(String(localized: "Images")): \(imageCount)")
        }
        if entry.voicePath != nil {
            attachments.append(String(localized: "Voice Message"))
        }
        if !entry.fileNames.isEmpty {
            attachments.append("\(String(localized: "Files")): \(entry.fileNames.joined(separator: ", "))")
        }
        if !attachments.isEmpty {
            parts.append("[\(attachments.joined(separator: " · "))]")
        }
        return parts.joined(separator: "\n\n")
    }

    private static func markdownToPlainText(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var inFence = false
        var output: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence {
                output.append(line)
                continue
            }
            var plain = line.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            plain = plain.replacingOccurrences(of: #"\[([^\]]+)\]\(([^)]+)\)"#, with: "$1 ($2)", options: .regularExpression)
            plain = plain.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            plain = plain.replacingOccurrences(of: #"__([^_]+)__"#, with: "$1", options: .regularExpression)
            plain = plain.replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            output.append(plain)
        }
        return output.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveChatTitle(for conversation: ConversationModel) -> String {
        if let key = conversation.stableKey, let title = conversation.workspace?.session(forKey: key)?.title, !title.isEmpty {
            return title
        }
        if let botName = conversation.botName, !botName.isEmpty {
            return botName
        }
        return String(localized: "HermesNext Chat")
    }
}

struct HermesNextMessageExportSheet: View {
    let chatTitle: String
    let snapshotItems: [HermesNextExportMessageItem]
    @State private var selectedIDs: Set<String>
    @State private var onlyFinalAssistantAnswers = false
    @State private var format: HermesNextExportFormat = .markdown
    @State private var previewPayload: String?
    @State private var copiedFeedback = false

    @Environment(\.dismiss) private var dismiss

    init(conversation: ConversationModel, preselectedRowID: String?) {
        let snap = HermesNextExportFormatter.snapshot(from: conversation)
        self.chatTitle = snap.title
        self.snapshotItems = snap.items
        if let preselectedRowID, snap.items.contains(where: { $0.id == preselectedRowID }) {
            _selectedIDs = State(initialValue: [preselectedRowID])
        } else {
            _selectedIDs = State(initialValue: [])
        }
    }

    private var exportableCount: Int {
        HermesNextExportFormatter.filteredSelection(
            items: snapshotItems,
            selectedIDs: selectedIDs,
            onlyFinalAssistantAnswers: onlyFinalAssistantAnswers
        ).count
    }

    private var allSelected: Bool {
        !snapshotItems.isEmpty && selectedIDs.count == snapshotItems.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    Section {
                        Picker(String(localized: "Export Format"), selection: $format) {
                            ForEach(HermesNextExportFormat.allCases) { fmt in
                                Text(fmt.label).tag(fmt)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle(isOn: $onlyFinalAssistantAnswers) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "Final Assistant Answers Only"))
                                Text(String(localized: "Excludes user messages and turns without a final answer; keeps your checkmarks intact."))
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }

                    Section {
                        if snapshotItems.isEmpty {
                            ContentUnavailableView(
                                String(localized: "No Exportable Messages"),
                                systemImage: "doc.text",
                                description: Text(String(localized: "Completed messages in this loaded chat will appear here."))
                            )
                            .listRowBackground(Color.clear)
                        } else {
                            ForEach(snapshotItems) { item in
                                let isSelected = selectedIDs.contains(item.id)
                                let dimmedByFilter = onlyFinalAssistantAnswers && (item.isUser || !item.hasFinalAnswer)
                                Button {
                                    if isSelected {
                                        selectedIDs.remove(item.id)
                                    } else {
                                        selectedIDs.insert(item.id)
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 12) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(isSelected ? Color.accentColor : Theme.tertiaryText)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack {
                                                Text(item.roleName)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(item.isUser ? Color.accentColor : Theme.secondaryText)
                                                if let ts = HermesNextQuestionOutlineBuilder.formatTimestamp(item.timestamp) {
                                                    Text(ts)
                                                        .font(.caption2)
                                                        .foregroundStyle(Theme.tertiaryText)
                                                }
                                                Spacer()
                                            }
                                            Text(item.previewLine)
                                                .font(.subheadline)
                                                .foregroundStyle(Theme.primaryText)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .opacity(dimmedByFilter ? 0.45 : 1.0)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        Text(String(localized: "Selected \(exportableCount) of \(snapshotItems.count) messages"))
                    }
                }

                Divider()
                bottomActionBar
            }
            .navigationTitle(String(localized: "Export Messages"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(allSelected ? String(localized: "Deselect All") : String(localized: "Select All")) {
                        if allSelected {
                            selectedIDs.removeAll()
                        } else {
                            selectedIDs = Set(snapshotItems.map(\.id))
                        }
                    }
                    .disabled(snapshotItems.isEmpty)
                }
            }
            .sheet(isPresented: Binding(get: { previewPayload != nil }, set: { if !$0 { previewPayload = nil } })) {
                if let text = previewPayload {
                    HermesNextExportPreviewSheet(
                        text: text,
                        format: format,
                        suggestedFilename: HermesNextExportFormatter.sanitizeFilename(chatTitle)
                    )
                }
            }
        }
        .presentationDetents([.large])
    }

    private var bottomActionBar: some View {
        let disabled = exportableCount == 0
        return HStack(spacing: 12) {
            Button {
                previewPayload = renderNow()
            } label: {
                Label(String(localized: "Preview"), systemImage: "eye")
                    .font(.subheadline.weight(.medium))
            }
            .disabled(disabled)

            Spacer()

            Button {
                Pasteboard.copy(renderNow())
                copiedFeedback = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copiedFeedback = false
                }
            } label: {
                Label(
                    copiedFeedback
                        ? String(localized: "Copied")
                        : (format == .markdown ? String(localized: "Copy Markdown") : String(localized: "Copy Text")),
                    systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                )
                .font(.subheadline.weight(.medium))
            }
            .disabled(disabled)

            if disabled {
                Label(String(localized: "Share File"), systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
            } else {
                ShareLink(
                    item: HermesNextExportDocument(
                        text: renderNow(),
                        format: format,
                        suggestedFilename: HermesNextExportFormatter.sanitizeFilename(chatTitle)
                    ),
                    preview: SharePreview("\(HermesNextExportFormatter.sanitizeFilename(chatTitle)).\(format.fileExtension)")
                ) {
                    Label(String(localized: "Share File"), systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func renderNow() -> String {
        HermesNextExportFormatter.render(
            title: chatTitle,
            items: snapshotItems,
            selectedIDs: selectedIDs,
            onlyFinalAssistantAnswers: onlyFinalAssistantAnswers,
            format: format
        )
    }
}

private struct HermesNextExportPreviewSheet: View {
    let text: String
    let format: HermesNextExportFormat
    let suggestedFilename: String

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle(String(localized: "Export Preview"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        Pasteboard.copy(text)
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel(String(localized: "Copy"))

                    ShareLink(
                        item: HermesNextExportDocument(
                            text: text,
                            format: format,
                            suggestedFilename: suggestedFilename
                        ),
                        preview: SharePreview("\(suggestedFilename).\(format.fileExtension)")
                    ) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(String(localized: "Share File"))
                }
            }
        }
    }
}
