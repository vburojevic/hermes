import HermesKit
import SwiftUI

struct HermesNextQuestionItem: Identifiable, Hashable {
    var id: String { rowID }
    let rowID: String
    let displayID: String
    let ordinal: Int
    let timestamp: Date?
    let previewText: String
    let searchText: String
    let isSteer: Bool
}

enum HermesNextQuestionOutlineBuilder {
    static func items(in conversation: ConversationModel) -> [HermesNextQuestionItem] {
        var result: [HermesNextQuestionItem] = []
        var ordinal = 0
        for item in conversation.rows {
            guard case .user(let entry) = item, entry.isFromPerson else { continue }
            ordinal += 1
            let rawText = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = previewLabel(for: entry, rawText: rawText)
            let search = searchBody(for: entry, rawText: rawText, fallback: preview)
            result.append(HermesNextQuestionItem(
                rowID: entry.id,
                displayID: conversation.displayID(for: item),
                ordinal: ordinal,
                timestamp: entry.timestamp,
                previewText: preview,
                searchText: search,
                isSteer: entry.isSteer
            ))
        }
        return result
    }

    static func formatTimestamp(_ date: Date?, now: Date = .now) -> String? {
        guard let date else { return nil }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private static func previewLabel(for entry: UserEntry, rawText: String) -> String {
        if !rawText.isEmpty {
            return rawText.replacingOccurrences(of: "\n", with: " ")
        }
        var badges: [String] = []
        if entry.voicePath != nil {
            badges.append("[\(String(localized: "Voice Message"))]")
        }
        let imageCount = entry.imagePlaceholderCount + entry.inlineImageURLs.count
        if imageCount > 0 {
            badges.append("[\(String(localized: "Image")) ×\(imageCount)]")
        }
        if !entry.fileNames.isEmpty {
            let names = entry.fileNames.prefix(2).joined(separator: ", ")
            let suffix = entry.fileNames.count > 2 ? " +\(entry.fileNames.count - 2)" : ""
            badges.append("[\(String(localized: "File")): \(names)\(suffix)]")
        }
        if !entry.skillNames.isEmpty {
            badges.append("[\(entry.skillNames.map { "/\($0)" }.joined(separator: " "))]")
        }
        return badges.isEmpty ? "[\(String(localized: "Message"))]" : badges.joined(separator: " ")
    }

    private static func searchBody(for entry: UserEntry, rawText: String, fallback: String) -> String {
        var parts: [String] = []
        if !rawText.isEmpty { parts.append(rawText) }
        if !entry.fileNames.isEmpty { parts.append(entry.fileNames.joined(separator: " ")) }
        if !entry.skillNames.isEmpty { parts.append(entry.skillNames.joined(separator: " ")) }
        if parts.isEmpty { parts.append(fallback) }
        return parts.joined(separator: " ")
    }
}

struct HermesNextQuestionsOutlineSheet: View {
    @Bindable var conversation: ConversationModel
    let onSelectQuestion: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var allItems: [HermesNextQuestionItem] {
        HermesNextQuestionOutlineBuilder.items(in: conversation)
    }

    private var filteredItems: [HermesNextQuestionItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return allItems }
        return allItems.filter { item in
            item.searchText.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if filteredItems.isEmpty {
                        ContentUnavailableView {
                            Label(
                                query.isEmpty ? String(localized: "No Questions Yet") : String(localized: "No Matching Questions"),
                                systemImage: query.isEmpty ? "text.bubble" : "magnifyingglass"
                            )
                        } description: {
                            if query.isEmpty {
                                Text(String(localized: "Your sent questions in this loaded conversation will appear here."))
                            } else {
                                Text(String(localized: "Try a different keyword or load earlier messages."))
                            }
                        }
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(filteredItems.reversed()) { item in
                            Button {
                                onSelectQuestion(item.rowID, item.displayID)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text("#\(item.ordinal)")
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(Theme.secondaryText)
                                        if let ts = HermesNextQuestionOutlineBuilder.formatTimestamp(item.timestamp) {
                                            Text(ts)
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(Theme.tertiaryText)
                                        }
                                        if item.isSteer {
                                            Text(String(localized: "Steer"))
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        }
                                        Spacer()
                                    }
                                    Text(item.previewText)
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.primaryText)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    HStack {
                        Text(String(localized: "Loaded \(allItems.count) questions"))
                        if conversation.hasEarlierMessages {
                            Text("·")
                            Text(String(localized: "Earlier history not loaded"))
                        }
                    }
                    .font(.caption)
                }

                if conversation.hasEarlierMessages {
                    Section {
                        Button {
                            Task { await conversation.loadEarlier() }
                        } label: {
                            HStack {
                                Spacer()
                                if conversation.isLoadingEarlier {
                                    ProgressView()
                                        .padding(.trailing, 6)
                                    Text(String(localized: "Loading earlier questions…"))
                                } else {
                                    Label(String(localized: "Load Earlier Questions"), systemImage: "arrow.up.circle")
                                }
                                Spacer()
                            }
                        }
                        .disabled(conversation.isLoadingEarlier)
                    }
                }
            }
            .searchable(text: $query, prompt: Text(String(localized: "Search questions…")))
            .navigationTitle(String(localized: "My Questions"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
