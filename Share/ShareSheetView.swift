import HermesPush
import SwiftUI

/// The Share extension's sheet on iPhone, iPad and Mac (`docs/composer.md` §8.1, §8.6): what is
/// shared, the Bot or chat it goes to and an optional note. Open in Hermes hands it to the app;
/// nothing is ever sent from here.
struct ShareSheetView: View {
    @Bindable var model: ShareSheetModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if os(macOS)
        // A Mac share sheet has no navigation bar, so its title and ✕ sit at the top of the sheet.
        VStack(spacing: 0) {
            ShareTitleBar(title: title) { leadingButton }
            pages
        }
        .background(Palette.sheetBackground)
        #else
        NavigationStack {
            pages
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { leadingButton }
                }
        }
        #endif
    }

    private var title: String {
        model.showsPicker ? "Send to" : "Send to Hermes"
    }

    private var pages: some View {
        ZStack {
            Palette.sheetBackground.ignoresSafeArea()
            if model.needsSetUp {
                ShareSetUpView(onOpen: model.onSetUp)
            } else if model.showsPicker {
                SharePickerPage(model: model)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            } else {
                ShareMainPage(model: model)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3), value: model.showsPicker)
    }

    @ViewBuilder private var leadingButton: some View {
        if model.showsPicker {
            Button {
                model.showsPicker = false
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("Back")
            .keyboardShortcut(.cancelAction)
        } else {
            #if os(macOS)
            // On the Mac a close-role button draws the word Close; the design's ✕ is the glyph.
            Button {
                model.onCancel()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Close")
            .keyboardShortcut(.cancelAction)
            #else
            Button(role: .close) {
                model.onCancel()
            }
            .keyboardShortcut(.cancelAction)
            #endif
        }
    }
}

#if os(macOS)
/// The sheet's title with its ✕ or Back at the leading edge, as the navigation bar shows them on
/// iPhone and iPad.
private struct ShareTitleBar<Leading: View>: View {
    let title: String
    @ViewBuilder var leading: Leading

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(Palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            HStack {
                leading
                    .buttonStyle(.borderless)
                    .controlSize(.large)
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}
#endif

// MARK: - Main page

private struct ShareMainPage: View {
    @Bindable var model: ShareSheetModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ShareSection(title: "Sharing") {
                    SharePreview(model: model)
                }
                if model.hasContent {
                    ShareSection(title: "To") {
                        ShareDestinationsSection(model: model)
                    }
                    ShareSection(title: "Note") {
                        // Return makes a new line here; ⌘Return opens (`docs/composer.md` §8.5).
                        TextField(
                            "Note",
                            text: $model.note,
                            prompt: Text("Add a note").foregroundStyle(Palette.textPlaceholder),
                            axis: .vertical
                        )
                        .lineLimit(1...8)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .foregroundStyle(Palette.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .background(Palette.sheetCell, in: .rect(cornerRadius: 22))
                        .accessibilityLabel("Note, optional")
                    }
                }
                // At accessibility sizes the bar keeps only its button; the line ends the page.
                if typeSize.isAccessibilitySize {
                    Text(ShareBarCopy.line(for: model))
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ShareBottomBar(model: model)
        }
    }
}

/// A section title indented to the card's content, then the card.
private struct ShareSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

// MARK: - Sharing

private struct SharePreview: View {
    let model: ShareSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let draft = model.draft {
                ForEach(Array(draft.sharedURLs.enumerated()), id: \.offset) { index, link in
                    ShareLinkCard(link: link, title: index == 0 ? draft.linkTitle : nil)
                }
                if let text = draft.sharedText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ShareTextCard(text: text)
                }
                if !draft.photos.isEmpty {
                    SharePhotoStrip(photos: draft.photos, thumbnails: model.thumbnails)
                }
                ForEach(draft.files) { file in
                    ShareFileCard(
                        name: file.filename,
                        kind: ShareMessageComposer.fileKind(filename: file.filename),
                        byteCount: file.byteCount,
                        isTooLarge: false
                    )
                }
                ForEach(draft.refused.filter { $0.reason != .unreadable }) { item in
                    ShareFileCard(name: item.name, kind: item.kind, byteCount: item.byteCount, isTooLarge: item.reason == .tooLarge)
                }
                ForEach(ShareNotices.notices(for: draft), id: \.title) { notice in
                    ShareNoticeView(notice: notice)
                }
            } else {
                SharePreparing(photoCount: model.expectedPhotoCount)
            }
        }
    }
}

private struct ShareCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.sheetCell, in: .rect(cornerRadius: 22))
    }
}

/// The tile beside a card's text, or above it at accessibility sizes.
private struct ShareCardRow<Tile: View, Texts: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var tile: Tile
    @ViewBuilder var texts: Texts

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        layout {
            tile
            texts
        }
    }
}

private struct ShareLinkCard: View {
    let link: String
    let title: String?
    @ScaledMetric(relativeTo: .body) private var tileSize = 52.0
    @ScaledMetric(relativeTo: .body) private var glyphSize = 24.0

    private var host: String {
        guard let host = URLComponents(string: link)?.host, !host.isEmpty else { return link }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var body: some View {
        // The globe, never the site's own icon: nothing loads from the page (`docs/composer.md` §8.1).
        ShareCard {
            ShareCardRow {
                Image(systemName: "globe")
                    .font(.system(size: glyphSize))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: tileSize, height: tileSize)
                    .background(Palette.surface, in: .rect(cornerRadius: 12))
            } texts: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title ?? host)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(2)
                    Text(verbatim: title == nil ? link : host)
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Link, \(title ?? host), \(host)"))
    }
}

private struct ShareTextCard: View {
    let text: String

    private var wordLine: String {
        let count = ShareMessageComposer.wordCount(text)
        return count == 1 ? "1 word" : "\(count) words"
    }

    var body: some View {
        ShareCard {
            VStack(alignment: .leading, spacing: 8) {
                // Plain text, never Markdown or links (`docs/composer.md` §8.1).
                Text(verbatim: text)
                    .font(.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(4)
                Text("Text · \(wordLine)")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Text, \(wordLine)")
        .accessibilityValue(Text(verbatim: text))
    }
}

private struct SharePhotoStrip: View {
    let photos: [StagedShareAttachment]
    let thumbnails: [UUID: ShareImage]
    @ScaledMetric(relativeTo: .body) private var thumbSize = 60.0

    private var countLine: String {
        if photos.count >= ShareMessageComposer.maxImages {
            return "\(ShareMessageComposer.maxImages) photos, the most one message takes"
        }
        return photos.count == 1 ? "1 photo" : "\(photos.count) photos"
    }

    var body: some View {
        ShareCard {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(photos.prefix(4)) { photo in
                            thumbnail(thumbnails[photo.id])
                        }
                        if photos.count > 4 {
                            Text(verbatim: "+\(photos.count - 4)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Palette.textSecondary)
                                .frame(width: thumbSize, height: thumbSize)
                                .background(Palette.surface, in: .rect(cornerRadius: 12))
                        }
                    }
                }
                Label(countLine, systemImage: "photo.on.rectangle")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(photos.count == 1 ? "1 photo" : "\(photos.count) photos")
    }

    private func thumbnail(_ image: ShareImage?) -> some View {
        Rectangle()
            .fill(Palette.surface)
            .overlay {
                if let image {
                    Image(shareImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: thumbSize, height: thumbSize)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.hairline, lineWidth: 1))
    }
}

private struct ShareFileCard: View {
    let name: String
    let kind: ShareFileKind
    let byteCount: Int?
    let isTooLarge: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    // The tile grows with the text but stops at the design's AX5 size (56 x 64, a 32 pt glyph),
    // so the name keeps the width.
    @ScaledMetric(relativeTo: .body) private var tileWidth = 44.0
    @ScaledMetric(relativeTo: .body) private var tileHeight = 52.0
    @ScaledMetric(relativeTo: .body) private var glyphSize = 22.0

    private var size: String? {
        byteCount.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    }

    private var detail: String {
        size.map { "\(kind.label) · \($0)" } ?? kind.label
    }

    private var spokenLabel: String {
        var parts = ["File", name, kind.label]
        if let size { parts.append(size) }
        if isTooLarge { parts.append("too large") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        ShareCard {
            ShareCardRow {
                Image(systemName: kind.symbolName)
                    .font(.system(size: min(glyphSize, 32)))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: min(tileWidth, 56), height: min(tileHeight, 64))
                    .background(Palette.surface, in: .rect(cornerRadius: 10))
            } texts: {
                // At accessibility sizes the tag goes under the name and wraps with it
                // (`shareTooLargeAx5`).
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isTooLarge {
                        Text("Too large")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                            .padding(.vertical, typeSize.isAccessibilitySize ? 3 : 4)
                            .background(
                                Palette.controlFill,
                                in: .rect(cornerRadius: typeSize.isAccessibilitySize ? 10 : 100)
                            )
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spokenLabel))
    }
}

private struct SharePreparing: View {
    let photoCount: Int
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var tileSize = 60.0
    @State private var showsSpinner = false

    private var spokenLine: String {
        switch photoCount {
        case 0: "Preparing"
        case 1: "Preparing 1 photo"
        default: "Preparing \(photoCount) photos"
        }
    }

    var body: some View {
        ShareCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    // Still tiles: the spinner below is the one moving thing (AGENTS.md).
                    ForEach(0..<max(1, min(photoCount, 4)), id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Palette.textPrimary.opacity(contrast == .increased ? 0.16 : 0.08))
                            .frame(width: tileSize, height: tileSize)
                    }
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: spokenLine + "…")
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                }
                .opacity(showsSpinner ? 1 : 0)
            }
        }
        .task {
            // The spinner waits 0.5 s, so a quick load never flashes it.
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeOut(duration: 0.15)) { showsSpinner = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spokenLine))
    }
}

/// Why something stays out, said neutrally: it is Hermes's limit, not a fault
/// (`docs/composer.md` §8.3).
private struct ShareNotice {
    let title: String
    let message: String
}

private enum ShareNotices {
    static func notices(for draft: LoadedShareDraft) -> [ShareNotice] {
        var notices: [ShareNotice] = []
        let limit = ShareMessageComposer.maxImages
        if draft.droppedPhotoCount > 0 {
            let count = draft.droppedPhotoCount
            notices.append(ShareNotice(
                title: count == 1 ? "1 photo stays behind" : "\(count) photos stay behind",
                message: "Hermes takes up to \(limit) photos in one message. The first \(limit) go."
            ))
        }
        let tooLarge = draft.refused.filter { $0.reason == .tooLarge }
        if !tooLarge.isEmpty {
            notices.append(ShareNotice(
                title: tooLarge.count == 1 ? "This file is too large" : "These files are too large",
                message: "Hermes takes files up to \(maxFileSize). Share a smaller copy, or a link to it."
            ))
        }
        if draft.refused.contains(where: { $0.reason == .unsupported }) {
            notices.append(ShareNotice(
                title: "Hermes can’t take contact cards",
                message: "Share a link, text, photos or a file up to \(maxFileSize)."
            ))
        }
        for item in draft.refused where item.reason == .unreadable {
            notices.append(ShareNotice(
                title: "“\(item.name)” couldn’t be read",
                message: "The app you shared from didn’t hand it over. Share it again."
            ))
        }
        return notices
    }

    static var maxFileSize: String {
        "\(ShareMessageComposer.maxFileBytes / (1024 * 1024)) MB"
    }
}

private struct ShareNoticeView: View {
    let notice: ShareNotice
    @ScaledMetric(relativeTo: .footnote) private var glyphSize = 18.0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised")
                .font(.system(size: glyphSize))
                .foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(notice.message)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Palette.sheetCell, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - To

private struct ShareDestinationsSection: View {
    let model: ShareSheetModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.nothingCanTakeIt {
            ShareNoticeView(notice: noMatchNotice)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if typeSize.isAccessibilitySize {
                    // Names can't sit side by side at these sizes: the same choices as rows.
                    ShareRowsCard {
                        ForEach(model.strip) { destination in
                            ShareDestinationRow(model: model, destination: destination, showsDivider: true) {
                                model.choose(destination)
                            }
                        }
                        ShareMoreRow { openPicker() }
                    }
                } else {
                    // More stays in sight at the end, however many tiles scroll beside it.
                    HStack(alignment: .top, spacing: 4) {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 4) {
                                    ForEach(model.strip) { destination in
                                        ShareDestinationTile(
                                            title: destination.title,
                                            spokenLabel: ShareRowCopy.spokenLabel(destination, reason: nil),
                                            isSelected: destination.id == model.selectedID
                                        ) {
                                            ShareAvatar(destination: destination, face: model.face(for: destination))
                                        } action: {
                                            model.choose(destination)
                                        }
                                        .id(destination.id)
                                    }
                                }
                                .padding(.leading, 12)
                                .padding(.vertical, 14)
                            }
                            // The picked tile is always in sight, even past the first few or picked in Send to.
                            .onAppear { proxy.scrollTo(model.selectedID) }
                            .onChange(of: model.selectedID) { _, id in
                                withAnimation(reduceMotion ? nil : .smooth) { proxy.scrollTo(id) }
                            }
                        }
                        ShareDestinationTile(title: "More", spokenLabel: "More Bots and chats", isSelected: false) {
                            ShareGlyphCircle(systemName: "ellipsis")
                        } action: {
                            openPicker()
                        }
                        .padding(.trailing, 12)
                        .padding(.vertical, 14)
                    }
                    .background(Palette.sheetCell, in: .rect(cornerRadius: 22))
                }
                if let line = goesToLine {
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, 16)
                }
            }
        }
    }

    private func openPicker() {
        model.search = ""
        model.showsPicker = true
    }

    private var noMatchNotice: ShareNotice {
        if model.requirements.hasImages {
            return ShareNotice(
                title: "No Bot or chat here can read photos",
                message: "Their models take text only. Choose a model that reads images in Hermes, then share again."
            )
        }
        return ShareNotice(
            title: "No Bot or chat here can take files",
            message: "Files go through a gateway. Connect one in Hermes, then share again."
        )
    }

    /// Says exactly where it goes, with the gateway's name (`docs/composer.md` §8.2).
    private var goesToLine: String? {
        guard let destination = model.selected else { return nil }
        let line: String
        switch destination.kind {
        case .bot(_, let sessionID) where sessionID?.isEmpty == false:
            line = "Goes to \(destination.title)’s Bot chat on \(destination.gatewayName)"
        case .bot:
            line = "Starts a new chat with \(destination.title) on \(destination.gatewayName)"
        case .chat:
            line = "Goes to \(destination.title) on \(destination.gatewayName)"
        case .gateway, .newChat:
            line = "Starts a new chat on \(destination.gatewayName)"
        case .room:
            line = "Goes to the \(destination.title) group chat on \(destination.gatewayName)"
        }
        if destination.id == model.suggested?.id {
            return line + ", the chat you picked in the share sheet."
        }
        return line + "."
    }
}

private struct ShareDestinationTile<Avatar: View>: View {
    let title: String
    let spokenLabel: String
    let isSelected: Bool
    @ViewBuilder var avatar: Avatar
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                avatar
                    .frame(width: 56, height: 56)
                    .overlay {
                        if isSelected {
                            Circle().strokeBorder(Palette.ink, lineWidth: 2)
                        }
                    }
                Text(verbatim: title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(Palette.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .frame(width: 66)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spokenLabel))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A Bot's face, or a glyph for a chat, a New chat or a team, on the same footprint.
private struct ShareAvatar: View {
    let destination: ShareDestination
    let face: ShareImage?
    var diameter: CGFloat = 46

    var body: some View {
        if let face {
            Image(shareImage: face)
                .resizable()
                .scaledToFit()
                .frame(width: diameter * 36 / 46, height: diameter * 40 / 46)
                .frame(width: diameter, height: diameter)
                .accessibilityHidden(true)
        } else if destination.isBot {
            Circle()
                .fill(Palette.surface)
                .overlay {
                    HermesWing()
                        .fill(Palette.textSecondary)
                        .frame(width: diameter * 0.46, height: diameter * 0.46)
                }
                .frame(width: diameter, height: diameter)
                .accessibilityHidden(true)
        } else {
            switch destination.kind {
            case .newChat: ShareGlyphCircle(systemName: "square.and.pencil", diameter: diameter)
            case .room: ShareGlyphCircle(systemName: "person.3", diameter: diameter)
            default: ShareGlyphCircle(systemName: "bubble.left", diameter: diameter)
            }
        }
    }
}

private struct ShareGlyphCircle: View {
    let systemName: String
    var diameter: CGFloat = 46

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: diameter * 0.4))
            .foregroundStyle(Palette.textSecondary)
            .frame(width: diameter, height: diameter)
            .background(Palette.surface, in: .circle)
            .accessibilityHidden(true)
    }
}

// MARK: - Send to

private struct SharePickerPage: View {
    @Bindable var model: ShareSheetModel

    var body: some View {
        let sections = model.catalog.pickerSections(matching: model.search)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ShareSearchField(text: $model.search, onSubmit: model.chooseFirstMatch)
                if sections.bots.isEmpty, sections.rooms.isEmpty, sections.chats.isEmpty {
                    VStack(spacing: 6) {
                        Text("No Bots or chats match “\(model.search.trimmingCharacters(in: .whitespacesAndNewlines))”")
                            .font(.headline)
                            .foregroundStyle(Palette.textPrimary)
                        Text("Try a different word.")
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 32)
                    .accessibilityElement(children: .combine)
                } else {
                    if !sections.bots.isEmpty {
                        ShareSection(title: "Bots") { rows(sections.bots) }
                    }
                    if !sections.rooms.isEmpty {
                        ShareSection(title: "Group chats") { rows(sections.rooms) }
                    }
                    if !sections.chats.isEmpty {
                        ShareSection(title: "Chats") { rows(sections.chats) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func rows(_ destinations: [ShareDestination]) -> some View {
        ShareRowsCard {
            ForEach(destinations) { destination in
                ShareDestinationRow(model: model, destination: destination, showsDivider: destination.id != destinations.last?.id) {
                    model.choose(destination)
                    model.showsPicker = false
                }
            }
        }
    }
}

private struct ShareSearchField: View {
    @Binding var text: String
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            // Return picks the first match (`docs/composer.md` §8.5).
            TextField(
                "Search",
                text: $text,
                prompt: Text("Search Bots and chats").foregroundStyle(Palette.textPlaceholder)
            )
            .textFieldStyle(.plain)
            .foregroundStyle(Palette.textPrimary)
            .submitLabel(.done)
            .autocorrectionDisabled()
            .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.body)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Palette.controlFill, in: .capsule)
    }
}

private struct ShareRowsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Palette.sheetCell, in: .rect(cornerRadius: 22))
    }
}

private struct ShareDestinationRow: View {
    let model: ShareSheetModel
    let destination: ShareDestination
    let showsDivider: Bool
    let action: () -> Void

    var body: some View {
        let reason = model.catalog.unavailableReason(destination, for: model.requirements)
        let isSelected = destination.id == model.selectedID
        Button(action: action) {
            HStack(spacing: 12) {
                ShareAvatar(destination: destination, face: model.face(for: destination), diameter: 40)
                    .opacity(reason == nil ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: destination.title)
                        .font(.body)
                        .foregroundStyle(Palette.textPrimary)
                        .opacity(reason == nil ? 1 : 0.5)
                    // The reason stays readable on a dimmed row (`docs/composer.md` §8.2).
                    Text(ShareRowCopy.subtitle(destination, reason: reason))
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(reason != nil)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(Palette.separator).frame(height: 1 / 3).padding(.leading, 68)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ShareRowCopy.spokenLabel(destination, reason: reason)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct ShareMoreRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ShareGlyphCircle(systemName: "ellipsis", diameter: 40)
                Text("More")
                    .font(.body)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More Bots and chats")
    }
}

private enum ShareRowCopy {
    static func subtitle(_ destination: ShareDestination, reason: ShareUnavailableReason?) -> String {
        if let reason { return reasonText(reason) }
        switch destination.kind {
        case .bot(_, let sessionID) where sessionID?.isEmpty == false:
            return "Bot chat · \(destination.gatewayName)"
        case .bot, .gateway:
            return "New chat · \(destination.gatewayName)"
        case .chat:
            guard let date = destination.updatedAt else { return destination.gatewayName }
            return "\(destination.gatewayName) · \(day(date))"
        case .newChat:
            return destination.gatewayName
        case .room:
            return "Group chat · \(destination.gatewayName)"
        }
    }

    static func spokenLabel(_ destination: ShareDestination, reason: ShareUnavailableReason?) -> String {
        if let reason {
            return "\(destination.title), \(reasonText(reason).lowercased()), dimmed"
        }
        switch destination.kind {
        case .bot(_, let sessionID) where sessionID?.isEmpty == false:
            return "\(destination.title), Bot chat on \(destination.gatewayName)"
        case .bot, .gateway:
            return "\(destination.title), new chat on \(destination.gatewayName)"
        case .chat:
            return "\(destination.title), chat on \(destination.gatewayName)"
        case .newChat:
            return "New chat on \(destination.gatewayName)"
        case .room:
            return "\(destination.title), group chat on \(destination.gatewayName)"
        }
    }

    private static func reasonText(_ reason: ShareUnavailableReason) -> String {
        switch reason {
        case .cantReadPhotos: "Can’t read photos"
        case .cantTakeFiles: "Can’t take files"
        case .textOnly: "Text and links only"
        }
    }

    /// The time today, Yesterday, the weekday within a week, then the date.
    private static func day(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? .max
        if days > 0, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: - Bottom bar

private enum ShareBarCopy {
    /// The promise, or why Open in Hermes is off (`docs/composer.md` §8.1).
    static func line(for model: ShareSheetModel) -> String {
        if model.isPreparing {
            return model.expectedPhotoCount > 0 ? "Waiting for the photos to be ready." : "Waiting for the items to be ready."
        }
        if !model.hasContent { return "Nothing here can go to Hermes." }
        if model.nothingCanTakeIt {
            return model.requirements.hasImages ? "Nothing here can take photos yet." : "Nothing here can take files yet."
        }
        if model.selected == nil { return "Choose a Bot or chat." }
        return "Nothing is sent yet. You check it in Hermes, then tap Send."
    }
}

private struct ShareBottomBar: View {
    let model: ShareSheetModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Text(ShareBarCopy.line(for: model))
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            Button(action: model.onOpen) {
                HStack(spacing: 8) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: "arrow.up.forward.app")
                            .accessibilityHidden(true)
                    }
                    Text("Open in Hermes")
                        .multilineTextAlignment(.center)
                }
            }
            .buttonStyle(ShareOpenButtonStyle(isEnabled: model.canOpen))
            .disabled(!model.canOpen)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .background {
            // Content scrolls under a fade into the sheet's background, never glass.
            LinearGradient(
                stops: [
                    .init(color: Palette.sheetBackground.opacity(0), location: 0),
                    .init(color: Palette.sheetBackground, location: 0.3),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        }
    }
}

private struct ShareOpenButtonStyle: ButtonStyle {
    let isEnabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isEnabled ? Palette.onInk : Palette.textPlaceholder)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(isEnabled ? Palette.ink : Palette.surfaceRaised, in: .capsule)
            .overlay {
                if isEnabled {
                    Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
            }
            .shadow(color: isEnabled ? Palette.shadow : .clear, radius: 12, y: 4)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(.capsule)
    }
}

// MARK: - Set Up

/// No gateway yet: one way forward, to Hermes (`docs/composer.md` §8.1).
private struct ShareSetUpView: View {
    let onOpen: () -> Void
    @ScaledMetric(relativeTo: .title3) private var iconSize = 72.0

    var body: some View {
        // Centered when it fits, scrolling at the largest text sizes.
        ViewThatFits(in: .vertical) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            ScrollView { content }
        }
    }

    private var content: some View {
        VStack(spacing: 16) {
            RoundedRectangle(cornerRadius: iconSize * 16 / 72)
                .fill(Color.black)
                .frame(width: iconSize, height: iconSize)
                .overlay {
                    HermesWing()
                        .fill(Color.white)
                        .frame(width: iconSize * 0.56, height: iconSize * 0.56)
                }
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Connect Hermes first")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("Open Hermes and connect it to your gateway. Then share this again.")
                    .font(.body)
                    .foregroundStyle(Palette.textSecondary)
            }
            .multilineTextAlignment(.center)
            Button(action: onOpen) {
                Text("Open Hermes")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Palette.controlFill, in: .capsule)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(32)
    }
}
