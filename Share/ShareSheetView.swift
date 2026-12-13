import HermesPush
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Compose sheet for the iOS Share Extension (`docs/composer.md` §8): lets the person pick a Bot
/// or compatible recent chat, review the shared link/text/photos/files, add a note, and confirm
/// with Send. Never auto-sends.
struct ShareSheetView: View {
    let catalog: ShareCatalog
    let draft: LoadedShareDraft?
    let isLoading: Bool
    let initialDestination: ShareDestination?
    let onCancel: () -> Void
    let onSend: (ShareDestination, String) -> Void
    var sendFailed = false

    @State private var selectedDestination: ShareDestination?
    @State private var note = ""
    @State private var showingPicker = false

    private var requirements: ShareContentRequirements {
        draft?.requirements ?? ShareContentRequirements()
    }

    private var eligibleBots: [ShareDestination] {
        catalog.bots(for: requirements)
    }

    private var eligibleChats: [ShareDestination] {
        catalog.recentChats(for: requirements)
    }

    private var canSend: Bool {
        !isLoading
            && selectedDestination != nil
            && (draft?.hasContent == true || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        platformSheet
            .sheet(isPresented: $showingPicker) {
                DestinationPickerSheet(
                    bots: eligibleBots,
                    chats: eligibleChats,
                    showGatewayName: catalog.hasMultipleGateways,
                    selected: $selectedDestination
                )
            }
            .onAppear {
                if selectedDestination == nil {
                    selectedDestination = initialDestination ?? eligibleBots.first ?? eligibleChats.first
                }
            }
            .onChange(of: isLoading) { _, loading in
                if !loading {
                    if let current = selectedDestination, current.accepts(requirements) {
                        return
                    }
                    selectedDestination = initialDestination.flatMap { $0.accepts(requirements) ? $0 : nil }
                        ?? eligibleBots.first
                        ?? eligibleChats.first
                }
            }
    }

    @ViewBuilder private var platformSheet: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text("Send to Hermes")
                .font(.headline)
                .padding(12)
            Divider()
            sheetContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if sendFailed {
                    Text("The share couldn’t be saved.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                sendButton
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 420, height: 400)
        #else
        NavigationStack {
            sheetContent
            .navigationTitle("Send to Hermes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    sendButton
                }
            }
        }
        #endif
    }

    @ViewBuilder private var sheetContent: some View {
        if isLoading {
            VStack(spacing: 12) {
                ProgressView()
                Text("Preparing shared items…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if catalog.isEmpty {
            ContentUnavailableView(
                "Connect a Gateway First",
                systemImage: "paperplane",
                description: Text("Open Hermes and connect to a gateway so your Bots and chats appear here.")
            )
        } else if eligibleBots.isEmpty && eligibleChats.isEmpty {
            ContentUnavailableView(
                "No Compatible Chat",
                systemImage: "doc.badge.ellipsis",
                description: Text("None of your connected chats can accept this attachment type.")
            )
        } else {
            composeBody
        }
    }

    private var sendButton: some View {
        Button("Send") {
            guard let destination = selectedDestination else { return }
            onSend(destination, note)
        }
        .fontWeight(.semibold)
        .disabled(!canSend)
    }

    private var composeBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let destination = selectedDestination {
                    destinationRow(destination)
                }

                if let warnings = draft?.warnings, !warnings.isEmpty {
                    ForEach(warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }

                if let draft {
                    sharedPreview(draft)
                }

                TextField(
                    selectedDestination.map { "Add a note for \($0.title)…" } ?? "Add a note…",
                    text: $note,
                    axis: .vertical
                )
                .lineLimit(3...8)
                .padding(12)
                .background(ShareSheetPalette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel("Note")
            }
            .padding(16)
        }
        .background(ShareSheetPalette.background)
    }

    private func destinationRow(_ destination: ShareDestination) -> some View {
        Button {
            showingPicker = true
        } label: {
            HStack(spacing: 12) {
                DestinationAvatar(destination: destination)
                VStack(alignment: .leading, spacing: 2) {
                    Text(destination.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(destinationSubtitle(destination))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(ShareSheetPalette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("To \(destination.title)")
        .accessibilityHint("Choose a different Bot or chat")
    }

    private func destinationSubtitle(_ destination: ShareDestination) -> String {
        let role = destination.isBot ? String(localized: "Bot Chat") : String(localized: "Recent chat")
        if catalog.hasMultipleGateways {
            return "\(role) · \(destination.gatewayName)"
        }
        return role
    }

    @ViewBuilder
    private func sharedPreview(_ draft: LoadedShareDraft) -> some View {
        if !draft.sharedURLs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(draft.sharedURLs, id: \.self) { raw in
                    HStack(spacing: 10) {
                        Image(systemName: "link")
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            if let host = URL(string: raw)?.host() {
                                Text(host)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                            }
                            Text(raw)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(ShareSheetPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }

        let images = draft.attachments.filter { $0.kind == .image }
        if !images.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(images) { item in
                        if let url = ShareStore.current.attachmentURL(for: item, shareID: draft.shareID),
                           let image = sharePreviewImage(at: url) {
                            image
                                .resizable()
                                .scaledToFill()
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .accessibilityLabel(item.filename)
                        }
                    }
                }
            }
        }

        let files = draft.attachments.filter { $0.kind == .file }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(files) { file in
                    HStack(spacing: 10) {
                        Image(systemName: file.filename.lowercased().hasSuffix(".pdf") ? "doc.richtext.fill" : "doc.text")
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.filename)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(ShareSheetPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }

        if let text = draft.sharedText, !text.isEmpty {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(5)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ShareSheetPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

private struct DestinationPickerSheet: View {
    let bots: [ShareDestination]
    let chats: [ShareDestination]
    let showGatewayName: Bool
    @Binding var selected: ShareDestination?
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text("Send To").font(.headline).padding(12)
            destinations
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .padding(12)
        }
        .frame(width: 380, height: 320)
        #else
        NavigationStack {
            destinations
            .navigationTitle("Send To")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #endif
    }

    private var destinations: some View {
        List {
            if !bots.isEmpty {
                Section("Bots") {
                    ForEach(bots, content: row)
                }
            }
            if !chats.isEmpty {
                Section("Recent Chats") {
                    ForEach(chats, content: row)
                }
            }
        }
    }

    private func row(_ destination: ShareDestination) -> some View {
        Button {
            selected = destination
            dismiss()
        } label: {
            HStack(spacing: 12) {
                DestinationAvatar(destination: destination)
                VStack(alignment: .leading, spacing: 2) {
                    Text(destination.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if showGatewayName {
                        Text(destination.gatewayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if selected?.id == destination.id {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

private struct DestinationAvatar: View {
    let destination: ShareDestination

    var body: some View {
        if let handle = destination.botHandle,
           let url = PushShared.current.faceURL(gateway: destination.gatewayID, bot: handle),
           let image = sharePreviewImage(at: url) {
            image
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Image(systemName: destination.isBot ? "sparkles" : "bubble.left.and.text.bubble.right")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .background(ShareSheetPalette.avatar, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

private func sharePreviewImage(at url: URL) -> Image? {
    #if os(macOS)
    NSImage(contentsOf: url).map { Image(nsImage: $0) }
    #else
    UIImage(contentsOfFile: url.path).map { Image(uiImage: $0) }
    #endif
}

private enum ShareSheetPalette {
    #if os(macOS)
    static let background = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .controlBackgroundColor)
    static let avatar = Color.secondary.opacity(0.12)
    #else
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let avatar = Color(uiColor: .tertiarySystemFill)
    #endif
}
