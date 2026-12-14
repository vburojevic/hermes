import HermesKit
import SwiftUI

/// A board from Hermes Desktop drawn in the reply (`docs/chat.md` §3): its header with the
/// version and the board's menu, its blocks, then what to ask next and the boards it links to.
struct GenuiBoardView: View {
    @Bindable var session: GenuiBoardSession
    /// The copy in the Full Screen sheet: no header buttons, and it answers links while open.
    var isFullScreen = false

    @Environment(\.widgetDensity) private var density
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One copy asks about a link: the full-screen one while it's open, otherwise the reply's.
    private var asksAboutLinks: Bool { isFullScreen == session.showsFullScreen }

    var body: some View {
        VStack(alignment: .leading, spacing: density.gap) {
            if !isFullScreen { GenuiBoardHeader(session: session) }
            if !session.isLatest { OlderVersionBanner(session: session) }
            GenuiBlocksView(blocks: bodyBlocks, session: session)
                .id(session.generation)
            if !session.document.followUps.isEmpty, !session.sentFromBoard {
                AskNextList(session: session)
                    .transition(.opacity)
            }
            if !session.document.links.isEmpty { LinkedBoardsList(session: session) }
        }
        .frame(maxWidth: WidgetDensity.wideMaxWidth, alignment: .leading)
        .animation(reduceMotion ? nil : Theme.snappy, value: session.sentFromBoard)
        .accessibilityIdentifier("chat.board")
        .confirmationDialog(
            String(localized: "Open \(session.pendingOpen.map { $0.host(percentEncoded: true) ?? $0.absoluteString } ?? "")?"),
            isPresented: Binding(get: { asksAboutLinks && session.pendingOpen != nil },
                                 set: { if !$0 { session.pendingOpen = nil } }),
            titleVisibility: .visible
        ) {
            Button("Open") {
                if let url = session.pendingOpen, WebLink.isWeb(url) { openURL(url) }
                session.pendingOpen = nil
            }
        } message: {
            Text(verbatim: session.pendingOpen?.absoluteString ?? "")
        }
        .sheet(isPresented: isFullScreen ? .constant(false) : $session.showsFullScreen) {
            GenuiBoardFullScreen(session: session)
        }
        .sheet(item: isFullScreen ? .constant(nil) : $session.openedBoard) { link in
            LinkedBoardSheet(link: link, title: session.linkTitles[link.id])
        }
        .task { await session.loadLinkTitles() }
    }

    /// The first heading is the board's title, already in the header.
    private var bodyBlocks: [GenuiBlock] {
        let blocks = session.document.blocks
        if !isFullScreen, case .heading(let words) = blocks.first?.content, words == session.document.title {
            return Array(blocks.dropFirst())
        }
        return blocks
    }
}

// MARK: - Header

private struct GenuiBoardHeader: View {
    let session: GenuiBoardSession

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 30, height: 30)
                .background(Theme.controlFill, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: session.document.title ?? String(localized: "Board"))
                    .font(WidgetFont.title)
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(WidgetFont.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            Button {
                session.showsFullScreen = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(Theme.controlFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primaryText)
            .accessibilityLabel("Full Screen")
            .accessibilityIdentifier("chat.board.fullScreen")
            GenuiBoardMenu(session: session)
        }
    }

    private var subtitle: String {
        var parts = [String(localized: "Board")]
        if let version = session.shownVersion {
            let count = session.versions.count
            parts.append(!session.isLatest && count > 1
                         ? String(localized: "version \(version) of \(count)")
                         : String(localized: "version \(version)"))
        }
        if let time = session.shownTime {
            parts.append(time.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
        }
        return parts.joined(separator: " · ")
    }
}

private struct GenuiBoardMenu: View {
    let session: GenuiBoardSession

    var body: some View {
        Menu {
            if session.versions.count > 1 {
                Section("Versions") {
                    ForEach(session.versions) { version in
                        Button {
                            Task { _ = await session.show(version: version.current ? nil : version.version) }
                        } label: {
                            if version.version == session.shownVersion {
                                Label(words(for: version), systemImage: "checkmark")
                            } else {
                                Text(words(for: version))
                            }
                        }
                    }
                }
            }
            Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                session.showsFullScreen = true
            }
            if let markdown = session.markdown {
                Button("Copy as Text", systemImage: "doc.on.doc") { Pasteboard.copy(markdown) }
                ShareLink(item: markdown) {
                    Label("Share as Markdown", systemImage: "square.and.arrow.up")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(Theme.controlFill, in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(Theme.primaryText)
        .fixedSize()
        .accessibilityLabel("Board options")
        .accessibilityIdentifier("chat.board.menu")
    }

    private func words(for version: GenuiBoardVersion) -> String {
        guard let time = session.time(of: version.version) else { return String(localized: "Version \(version.version)") }
        return String(localized: "Version \(version.version) · \(time.formatted(date: .omitted, time: .shortened))")
    }
}

private struct OlderVersionBanner: View {
    let session: GenuiBoardSession

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            Text(words)
                .font(WidgetFont.label)
                .foregroundStyle(Theme.primaryText)
            Spacer(minLength: 8)
            Button("Show Latest") {
                Task { _ = await session.show(version: nil) }
            }
            .buttonStyle(.plain)
            .font(WidgetFont.label.weight(.semibold))
            .foregroundStyle(Theme.link)
            .accessibilityIdentifier("chat.board.showLatest")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.infoTint, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
    }

    private var words: String {
        guard let time = session.shownTime else { return String(localized: "An earlier version") }
        return String(localized: "An earlier version, from \(time.formatted(date: .omitted, time: .shortened))")
    }
}

private struct GenuiBoardFullScreen: View {
    let session: GenuiBoardSession

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                GenuiBoardView(session: session, isFullScreen: true)
                    .padding()
                    .frame(maxWidth: .infinity)
            }
            .background(Theme.canvas)
            .navigationTitle(Text(verbatim: session.document.title ?? String(localized: "Board")))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 560, idealHeight: 760)
        #endif
    }
}

/// A board this one links to, read and drawn the same way, in a sheet.
private struct LinkedBoardSheet: View {
    let link: GenuiBoardLink
    let title: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                BoardSlot(id: link.id)
                    .padding()
                    .frame(maxWidth: .infinity)
            }
            .background(Theme.canvas)
            .navigationTitle(Text(verbatim: title ?? String(localized: "Board")))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 560, idealHeight: 760)
        #endif
    }
}

// MARK: - Under the board

private struct AskNextList: View {
    let session: GenuiBoardSession
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BoardSectionLabel(words: String(localized: "Ask next"))
            ForEach(session.document.followUps, id: \.self) { followUp in
                Button {
                    result = session.send(followUp.message, force: true)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left")
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityHidden(true)
                        Text(verbatim: followUp.label)
                            .font(WidgetFont.body)
                            .foregroundStyle(Theme.primaryText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Asks Hermes")
            }
            BoardResultLine(words: result)
        }
        .accessibilityIdentifier("chat.board.askNext")
    }
}

private struct LinkedBoardsList: View {
    let session: GenuiBoardSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BoardSectionLabel(words: String(localized: "Linked boards"))
            ForEach(session.document.links) { link in
                Button {
                    session.openedBoard = link
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "square.grid.2x2")
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: session.linkTitles[link.id] ?? String(localized: "A linked board"))
                                .font(WidgetFont.body.weight(.semibold))
                                .foregroundStyle(Theme.primaryText)
                            if let note = link.note {
                                Text(verbatim: note)
                                    .font(WidgetFont.caption)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier("chat.board.linked")
    }
}

private struct BoardSectionLabel: View {
    let words: String

    var body: some View {
        Text(words)
            .font(WidgetFont.label.weight(.semibold))
            .foregroundStyle(Theme.secondaryText)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 4)
    }
}

/// What a tap did ("Sent to chat.", "In the composer. Press Send."), under the block it came from.
struct BoardResultLine: View {
    let words: String?

    var body: some View {
        if let words {
            Text(words)
                .font(WidgetFont.caption)
                .foregroundStyle(Theme.secondaryText)
                .transition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

// MARK: - Blocks

struct GenuiBlocksView: View {
    let blocks: [GenuiBlock]
    let session: GenuiBoardSession

    @Environment(\.widgetDensity) private var density

    var body: some View {
        VStack(alignment: .leading, spacing: density.gap) {
            ForEach(blocks) { block in
                GenuiBlockView(block: block, session: session)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GenuiBlockView: View {
    let block: GenuiBlock
    let session: GenuiBoardSession

    @Environment(\.widgetDensity) private var density
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            content
            BoardResultLine(words: result)
        }
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }

    private var frameAlignment: Alignment {
        switch block.align ?? session.document.textAlign {
        case .center: .center
        case .right: .trailing
        default: .leading
        }
    }

    private var textAlignment: TextAlignment {
        switch block.align ?? session.document.textAlign {
        case .center: .center
        case .right: .trailing
        default: .leading
        }
    }

    @ViewBuilder private var content: some View {
        switch block.content {
        case .heading(let words):
            Text(verbatim: words)
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(textAlignment)
                .accessibilityAddTraits(.isHeader)
        case .text(let words):
            Text(verbatim: words)
                .font(WidgetFont.body)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(textAlignment)
                .textSelection(.enabled)
        case .stat(let stat):
            GenuiStatView(stat: stat)
        case .kpis(let stats):
            GenuiKpisView(stats: stats)
        case .divider:
            Rectangle().fill(Theme.separator).frame(height: 1)
                .accessibilityHidden(true)
        case .badge(let words, let tone):
            GenuiBadgeView(words: words, tone: tone)
        case .link(let words, let url):
            Button {
                session.pendingOpen = url
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: words)
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .font(WidgetFont.body.weight(.medium))
                .foregroundStyle(Theme.link)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isLink)
        case .button(let words, let action):
            Button(words) { perform(action) }
                .buttonStyle(WidgetActionButtonStyle(role: .secondary, fillsWidth: false))
        case .bar(let bar):
            GenuiBarView(bar: bar)
        case .image(let caption, let url):
            GenuiImagePlace(caption: caption, url: url, session: session)
        case .callout(let callout):
            GenuiCalloutView(tone: callout.tone, title: callout.title, text: callout.text)
        case .list(let list):
            GenuiListView(list: list, perform: perform)
        case .progress(let progress):
            GenuiProgressView(progress: progress)
        case .table(let table):
            GenuiTableView(table: table, session: session, result: $result)
        case .checklist(let checklist):
            GenuiChecklistView(checklist: checklist, path: block.path, session: session)
        case .actions(let items):
            FlowLayout(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    Button { perform(item.action) } label: {
                        Label(item.label, systemImage: "bubble.left")
                            .font(WidgetFont.label.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(Theme.controlFill, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primaryText)
                }
            }
        case .tiles(let tiles):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : 140), spacing: 8, alignment: .top)],
                      alignment: .leading, spacing: 8) {
                ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                    GenuiTileView(tile: tile, perform: perform)
                }
            }
        case .form(let form):
            GenuiFormView(form: form, session: session, result: $result)
        case .calculator(let calculator):
            GenuiCalculatorView(calculator: calculator, path: block.path, session: session)
        case .section(let title, let collapsed, let children):
            GenuiSectionView(path: block.path, title: title, startsFolded: collapsed, children: children, session: session)
        case .tabs(let tabs):
            GenuiTabsView(path: block.path, tabs: tabs, session: session)
        case .row(let children):
            let layout = typeSize.isAccessibilitySize || children.count > 3
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: density.gap))
                : AnyLayout(HStackLayout(alignment: .top, spacing: density.gap))
            layout {
                ForEach(children) { child in
                    GenuiBlockView(block: child, session: session)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        case .columns(let children):
            let count = typeSize.isAccessibilitySize ? 1 : min(max(children.count, 1), 3)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: density.gap, alignment: .top), count: count),
                      alignment: .leading, spacing: density.gap) {
                ForEach(children) { child in GenuiBlockView(block: child, session: session) }
            }
        case .grid(let children):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : 150), spacing: density.gap, alignment: .top)],
                      alignment: .leading, spacing: density.gap) {
                ForEach(children) { child in GenuiBlockView(block: child, session: session) }
            }
        case .unsupported(_, let text):
            GenuiUnsupportedView(text: text)
        }
    }

    private func perform(_ action: GenuiAction) {
        let words = session.perform(action)
        withAnimation(Theme.snappy) { result = words }
    }
}

// MARK: - Atoms

private struct GenuiStatView: View {
    let stat: GenuiStat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: stat.label)
                .font(WidgetFont.caption)
                .foregroundStyle(Theme.secondaryText)
            Text(verbatim: stat.shown())
                .font(WidgetFont.valueSmall)
                .foregroundStyle(Theme.primaryText)
                .monospacedDigit()
            if let change = stat.changeText {
                Text(verbatim: change)
                    .font(WidgetFont.caption.weight(.semibold))
                    .foregroundStyle(stat.changeIsGood.map { $0 ? Theme.success : Theme.danger } ?? Theme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct GenuiKpisView: View {
    let stats: [GenuiStat]

    @Environment(\.widgetDensity) private var density
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: density.gap))
            : AnyLayout(HStackLayout(alignment: .top, spacing: density.gap))
        layout {
            ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                if index > 0 {
                    if stacked {
                        Rectangle().fill(Theme.separator).frame(height: 1).accessibilityHidden(true)
                    } else {
                        Rectangle().fill(Theme.separator).frame(width: 1).accessibilityHidden(true)
                    }
                }
                GenuiStatView(stat: stat)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .boardCard()
    }
}

private struct GenuiBadgeView: View {
    let words: String
    let tone: GenuiTone

    var body: some View {
        if let widgetTone = tone.widgetTone {
            WidgetBadge(tone: widgetTone, word: words)
        } else {
            Text(verbatim: words)
                .font(WidgetFont.badge)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minHeight: 20)
                .background(Theme.controlFill, in: Capsule())
        }
    }
}

private struct GenuiBarView: View {
    let bar: GenuiBar

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: bar.label)
                    .font(WidgetFont.label)
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                if let value = bar.value {
                    Text(String(localized: "\(GenuiNumber.format(value)) of \(GenuiNumber.withUnit(bar.max, unit: bar.unit))"))
                        .font(WidgetFont.label)
                        .foregroundStyle(Theme.secondaryText)
                        .monospacedDigit()
                } else {
                    Text("No data")
                        .font(WidgetFont.label)
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            WidgetBar(fraction: bar.max > 0 ? (bar.value ?? 0) / bar.max : 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A picture on the board (`skeletonMedia`): its place and caption. The app doesn't load a
/// picture from a server a board names; a tap opens the page, asked first like any link.
private struct GenuiImagePlace: View {
    let caption: String?
    let url: URL?
    let session: GenuiBoardSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url {
                Button { session.pendingOpen = url } label: { place }
                    .buttonStyle(.plain)
                    .accessibilityLabel(caption ?? String(localized: "Picture"))
                    .accessibilityHint(String(localized: "Opens \(url.host(percentEncoded: false) ?? url.absoluteString)"))
                    .accessibilityAddTraits(.isLink)
            } else {
                place
                    .accessibilityLabel(caption ?? String(localized: "Picture"))
                    .accessibilityAddTraits(.isImage)
            }
            if let caption {
                Text(verbatim: caption)
                    .font(WidgetFont.label)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
    }

    private var place: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Theme.controlFill)
            .frame(maxWidth: .infinity)
            .frame(height: 120)
            .overlay {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
    }
}

private struct GenuiCalloutView: View {
    let tone: GenuiTone
    let title: String?
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: tone.symbol)
                .foregroundStyle(tone.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(verbatim: title)
                        .font(WidgetFont.body.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                }
                Text(verbatim: text)
                    .font(WidgetFont.body)
                    .foregroundStyle(Theme.primaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(tone.tint, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct GenuiListView: View {
    let list: GenuiList
    let perform: (GenuiAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = list.title { BoardCardTitle(words: title).padding(.bottom, 6) }
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(Theme.separator).frame(height: 1).accessibilityHidden(true) }
                row(index: index, item: item)
            }
        }
        .boardCard()
    }

    @ViewBuilder private func row(index: Int, item: GenuiList.Item) -> some View {
        let label = HStack(alignment: .firstTextBaseline, spacing: 10) {
            if list.ranked {
                Text(verbatim: "\(index + 1)")
                    .font(WidgetFont.label.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.title).font(WidgetFont.body).foregroundStyle(Theme.primaryText)
                if let subtitle = item.subtitle {
                    Text(verbatim: subtitle).font(WidgetFont.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if let value = item.value {
                Text(verbatim: value).font(WidgetFont.body).foregroundStyle(Theme.secondaryText).monospacedDigit()
            }
            if item.action != nil {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        if let action = item.action {
            Button { perform(action) } label: { label }.buttonStyle(.plain)
        } else {
            label.accessibilityElement(children: .combine)
        }
    }
}

private struct GenuiProgressView: View {
    let progress: GenuiProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                if let title = progress.title {
                    Text(verbatim: title).font(WidgetFont.label).foregroundStyle(Theme.primaryText)
                }
                Spacer(minLength: 8)
                Text(String(localized: "\(GenuiNumber.format(progress.value)) of \(GenuiNumber.withUnit(progress.goal, unit: progress.unit))"))
                    .font(WidgetFont.label)
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
            WidgetBar(fraction: progress.fraction, color: progress.tone == .neutral ? Theme.ink : progress.tone.color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(progress.fraction, format: .percent.precision(.fractionLength(0))))
    }
}

private struct GenuiTileView: View {
    let tile: GenuiTile
    let perform: (GenuiAction) -> Void

    var body: some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: tile.title).font(WidgetFont.body.weight(.semibold)).foregroundStyle(Theme.primaryText)
            if let subtitle = tile.subtitle {
                Text(verbatim: subtitle).font(WidgetFont.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
        .contentShape(Rectangle())
        if let action = tile.action {
            Button { perform(action) } label: { label }.buttonStyle(.plain)
        } else {
            label.accessibilityElement(children: .combine)
        }
    }
}

private struct GenuiUnsupportedView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: text)
                .font(WidgetFont.body)
                .foregroundStyle(Theme.primaryText)
                .textSelection(.enabled)
            Label("Shown as text · open in Hermes Desktop to see it drawn", systemImage: "info.circle")
                .font(WidgetFont.caption)
                .foregroundStyle(Theme.secondaryText)
        }
        .boardCard()
    }
}

private struct BoardCardTitle: View {
    let words: String

    var body: some View {
        Text(verbatim: words)
            .font(WidgetFont.title)
            .foregroundStyle(Theme.primaryText)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Containers

private struct GenuiSectionView: View {
    let path: String
    let title: String?
    let startsFolded: Bool
    let children: [GenuiBlock]
    let session: GenuiBoardSession

    @Environment(\.widgetDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var folded: Bool { session.folds[path] ?? startsFolded }

    var body: some View {
        VStack(alignment: .leading, spacing: density.rowGap) {
            if let title {
                Button {
                    withAnimation(reduceMotion ? nil : Theme.snappy) { session.folds[path] = !folded }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .font(WidgetFont.label.weight(.semibold))
                            .foregroundStyle(Theme.secondaryText)
                        Spacer(minLength: 8)
                        if folded {
                            Text("^[\(children.count) block](inflect: true)")
                                .font(WidgetFont.caption)
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.tertiaryText)
                            .rotationEffect(.degrees(folded ? 0 : 90))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(folded ? Text("Folded") : Text("Open"))
            }
            if !folded || title == nil {
                GenuiBlocksView(blocks: children, session: session)
            }
        }
    }
}

private struct GenuiTabsView: View {
    let path: String
    let tabs: [GenuiTab]
    let session: GenuiBoardSession

    @Environment(\.widgetDensity) private var density

    private var selected: Int { min(session.tabs[path] ?? 0, max(tabs.count - 1, 0)) }

    var body: some View {
        VStack(alignment: .leading, spacing: density.gap) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                        chip(index: index, tab: tab)
                    }
                }
            }
            .scrollClipDisabled()
            if tabs.indices.contains(selected) {
                GenuiBlocksView(blocks: tabs[selected].children, session: session)
                    .id(selected)
            }
        }
    }

    private func chip(index: Int, tab: GenuiTab) -> some View {
        let isSelected = index == selected
        return Button {
            session.tabs[path] = index
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: tab.label)
                    .font(WidgetFont.label.weight(.semibold))
                if let badge = tab.badge {
                    Text(verbatim: "\(badge)")
                        .font(WidgetFont.caption.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(isSelected ? Theme.inkForeground.opacity(0.2) : Theme.controlFill, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? Theme.inkForeground : Theme.primaryText)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(isSelected ? Theme.ink : Theme.surface, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityValue(tab.badge.map { Text("\($0)") } ?? Text(verbatim: ""))
    }
}

// MARK: - Table

private struct GenuiTableView: View {
    let table: GenuiTable
    let session: GenuiBoardSession
    @Binding var result: String?

    @State private var picked: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let caption = table.caption { BoardCardTitle(words: caption) }
            if table.columns.count > 4 {
                ScrollView(.horizontal, showsIndicators: false) { grid }
            } else {
                grid
            }
            if table.interactive {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Clear") { picked = [] }
                        .buttonStyle(WidgetActionButtonStyle(role: .secondary, fillsWidth: false))
                        .disabled(picked.isEmpty)
                    Button {
                        let words = session.send(table.pickedMessage(picked.sorted()), force: true)
                        withAnimation(Theme.snappy) { result = words }
                        picked = []
                    } label: {
                        Text("Send ^[\(picked.count) row](inflect: true)")
                    }
                    .buttonStyle(WidgetActionButtonStyle(role: .primary, fillsWidth: false))
                    .disabled(picked.isEmpty)
                    .accessibilityIdentifier("chat.board.table.send")
                }
            }
        }
        .boardCard()
    }

    /// A table narrow enough not to scroll fills the card: its last text column takes the spare width.
    private var stretchColumn: Int? {
        guard table.columns.count <= 4 else { return nil }
        return table.columns.lastIndex { !$0.numeric } ?? 0
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
            GridRow {
                // A fixed placeholder: a flexible one would take the spare width the stretched column needs.
                if table.interactive { Color.clear.frame(width: 0, height: 0) }
                ForEach(Array(table.columns.enumerated()), id: \.offset) { index, column in
                    Text(verbatim: column.label.uppercased())
                        .font(WidgetFont.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: index == stretchColumn ? .infinity : nil, alignment: .leading)
                        .gridColumnAlignment(column.numeric ? .trailing : .leading)
                }
            }
            .padding(.bottom, 6)
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    if table.interactive {
                        Image(systemName: picked.contains(index) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(picked.contains(index) ? Theme.ink : Theme.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    ForEach(Array(table.columns.enumerated()), id: \.offset) { column, info in
                        let cell = column < row.count ? row[column] : ""
                        Text(verbatim: cell.isEmpty ? "–" : cell)
                            .font(WidgetFont.body)
                            .foregroundStyle(column == 0 ? Theme.secondaryText : Theme.primaryText)
                            .monospacedDigit()
                            .multilineTextAlignment(info.numeric ? .trailing : .leading)
                            .frame(maxWidth: column == stretchColumn ? .infinity : nil, alignment: .leading)
                    }
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard table.interactive else { return }
                    if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(table.interactive ? [.isButton] : [])
                .accessibilityAddTraits(picked.contains(index) ? [.isSelected] : [])
            }
        }
    }
}

// MARK: - Checklist

private struct GenuiChecklistView: View {
    let checklist: GenuiChecklist
    let path: String
    let session: GenuiBoardSession

    /// Ticks changed here, shown at once; the board's saved ticks until then.
    @State private var changed: Set<Int>?
    @State private var failed = false

    private var ticks: Set<Int> {
        changed ?? session.state.ticks(at: path, count: checklist.items.count) ?? checklist.startingTicks
    }

    var body: some View {
        let ticks = ticks
        let count = checklist.items.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if let title = checklist.title { BoardCardTitle(words: title) }
                Spacer(minLength: 8)
                Text("\(ticks.count) of \(count)")
                    .font(WidgetFont.label)
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
            WidgetBar(fraction: count > 0 ? Double(ticks.count) / Double(count) : 0, color: Theme.success)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(checklist.items.enumerated()), id: \.offset) { index, item in
                    if let group = item.group, index == 0 || checklist.items[index - 1].group != group {
                        Text(verbatim: group)
                            .font(WidgetFont.caption.weight(.semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.top, 6)
                            .accessibilityAddTraits(.isHeader)
                    }
                    row(index: index, item: item, ticked: ticks.contains(index))
                }
            }
            if failed {
                GenuiCalloutView(tone: .warn, title: nil,
                                 text: String(localized: "Couldn't save that change, so the tick went back. Try again."))
            } else if session.savesTicks {
                Label("Saved with the board", systemImage: "checkmark")
                    .font(WidgetFont.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .boardCard()
    }

    private func row(index: Int, item: GenuiChecklist.Item, ticked: Bool) -> some View {
        Button {
            toggle(index)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(ticked ? Theme.success : Theme.tertiaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: checklist.numbered ? "\(index + 1). \(item.text)" : item.text)
                        .font(WidgetFont.body)
                        .foregroundStyle(ticked ? Theme.secondaryText : Theme.primaryText)
                        .strikethrough(ticked)
                    if let note = item.note {
                        Text(verbatim: note).font(WidgetFont.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let word = stateWord(item.state) {
                    Text(word).font(WidgetFont.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ticked ? [.isSelected] : [])
        .accessibilityValue(ticked ? Text("Done") : Text("Not done"))
    }

    private func stateWord(_ state: GenuiChecklist.ItemState) -> LocalizedStringKey? {
        switch state {
        case .active: "In progress"
        case .blocked: "Blocked"
        case .skipped: "Skipped"
        case .pending, .done: nil
        }
    }

    private func toggle(_ index: Int) {
        let before = ticks
        var next = before
        if next.contains(index) { next.remove(index) } else { next.insert(index) }
        failed = false
        changed = next
        // An earlier version, or ticks Desktop keeps its own way, change here only.
        guard session.savesTicks else { return }
        Task {
            if !(await session.saveTicks(next, at: path)), changed == next {
                changed = before
                failed = true
            }
        }
    }
}

// MARK: - Calculator

private struct GenuiCalculatorView: View {
    let calculator: GenuiCalculator
    let path: String
    let session: GenuiBoardSession

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var values: [String: Double] = [:]
    @State private var saved: [String: Double] = [:]
    @State private var failed = false
    @State private var saving: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
                BoardCardTitle(words: calculator.title ?? String(localized: "Calculator"))
            }
            ForEach(calculator.inputs) { input in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: input.label).font(WidgetFont.label).foregroundStyle(Theme.primaryText)
                        Spacer(minLength: 8)
                        Text(verbatim: GenuiNumber.withUnit(value(of: input), unit: input.unit))
                            .font(WidgetFont.label.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .monospacedDigit()
                    }
                    WidgetBarSlider(value: binding(for: input), range: input.min...max(input.max, input.min + input.step),
                                    step: input.step)
                        .accessibilityLabel(Text(verbatim: input.label))
                }
            }
            Rectangle().fill(Theme.separator).frame(height: 1).accessibilityHidden(true)
            let results = calculator.results(current)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                ForEach(Array(calculator.outputs.enumerated()), id: \.offset) { index, output in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: output.label).font(WidgetFont.caption).foregroundStyle(Theme.secondaryText)
                        Text(verbatim: results.indices.contains(index) && results[index] != nil
                             ? GenuiNumber.withUnit(results[index] ?? 0, unit: output.unit) : "–")
                            .font(WidgetFont.valueSmall)
                            .foregroundStyle(Theme.primaryText)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            if failed {
                GenuiCalloutView(tone: .warn, title: nil,
                                 text: String(localized: "Couldn't save that change, so the slider went back. Try again."))
            } else if session.savesState {
                Label("Saved with the board", systemImage: "checkmark")
                    .font(WidgetFont.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .boardCard()
        .onAppear {
            guard values.isEmpty else { return }
            let start = calculator.startingValues.merging(session.state.calculatorValues(at: path)) { _, kept in kept }
            values = start
            saved = start
        }
        .onDisappear { saving?.cancel() }
    }

    private var current: [String: Double] {
        values.isEmpty ? calculator.startingValues.merging(session.state.calculatorValues(at: path)) { _, kept in kept } : values
    }

    private func value(of input: GenuiCalculator.Input) -> Double { current[input.id] ?? input.value }

    private func binding(for input: GenuiCalculator.Input) -> Binding<Double> {
        Binding {
            value(of: input)
        } set: { new in
            var next = current
            next[input.id] = GenuiCalculator.onStep(new, min: input.min, max: input.max, step: input.step)
            guard next != values else { return }
            values = next
            failed = false
            save()
        }
    }

    /// Saves once the slider rests; a failed save puts the sliders back where they were saved.
    private func save() {
        guard session.savesState else { return }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let toSave = values
            if await session.saveCalculator(toSave, at: path) {
                saved = toSave
            } else if values == toSave {
                values = saved
                failed = true
            }
        }
    }
}

// MARK: - Form

private struct GenuiFormView: View {
    let form: GenuiForm
    let session: GenuiBoardSession
    @Binding var result: String?

    @State private var values: [String: GenuiForm.Value]?

    private var current: [String: GenuiForm.Value] { values ?? form.startingValues }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = form.title { BoardCardTitle(words: title) }
            ForEach(Array(form.fields.enumerated()), id: \.offset) { index, field in
                if let group = field.group, index == 0 || form.fields[index - 1].group != group {
                    Text(verbatim: group)
                        .font(WidgetFont.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: field.required ? "\(field.label) *" : field.label)
                        .font(WidgetFont.label)
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityHidden(true)
                    control(for: field)
                        .accessibilityLabel(Text(verbatim: field.label))
                        .accessibilityHint(field.required ? Text("Required") : Text(verbatim: ""))
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { values = nil }
                    .buttonStyle(WidgetActionButtonStyle(role: .secondary, fillsWidth: false))
                    .disabled(values == nil)
                Button(form.submit) {
                    let words = session.send(form.answerMessage(current))
                    withAnimation(Theme.snappy) { result = words }
                }
                .buttonStyle(WidgetActionButtonStyle(role: .primary, fillsWidth: false))
                .disabled(!form.canSend(current))
                .accessibilityIdentifier("chat.board.form.send")
            }
        }
        .boardCard()
    }

    private func set(_ id: String, _ value: GenuiForm.Value) {
        var next = current
        next[id] = value
        values = next
    }

    @ViewBuilder private func control(for field: GenuiForm.Field) -> some View {
        switch field.kind {
        case .text:
            TextField(field.placeholder ?? "", text: Binding {
                if case .text(let words) = current[field.id] { words } else { "" }
            } set: { set(field.id, .text($0)) }, axis: field.multiline ? .vertical : .horizontal)
                .lineLimit(field.multiline ? 3...6 : 1...1)
                .textFieldStyle(.plain)
                .font(WidgetFont.body)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
        case .select:
            let chosen: String? = if case .choice(let value) = current[field.id] { value } else { nil }
            Menu {
                Picker(selection: Binding { chosen ?? "" } set: { set(field.id, .choice($0)) }) {
                    ForEach(field.options, id: \.value) { option in Text(verbatim: option.label).tag(option.value) }
                } label: {
                    Text(verbatim: field.label)
                }
                .pickerStyle(.inline)
            } label: {
                HStack {
                    Text(verbatim: field.options.first { $0.value == chosen }?.label ?? field.placeholder ?? String(localized: "Choose"))
                        .foregroundStyle(chosen == nil ? Theme.secondaryText : Theme.primaryText)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityHidden(true)
                }
                .font(WidgetFont.body)
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        case .radio, .checkbox:
            FlowLayout(spacing: 6) {
                ForEach(field.options, id: \.value) { option in
                    let on = isOn(option.value, in: field)
                    Button {
                        toggle(option.value, in: field)
                    } label: {
                        HStack(spacing: 5) {
                            if on {
                                Image(systemName: "checkmark").font(.caption.weight(.bold)).accessibilityHidden(true)
                            }
                            Text(verbatim: option.label)
                        }
                        .font(WidgetFont.label.weight(.semibold))
                        .foregroundStyle(on ? Theme.inkForeground : Theme.primaryText)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(on ? Theme.ink : Theme.surfaceRaised, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? [.isSelected] : [])
                }
            }
        case .slider:
            let number: Double = if case .number(let value) = current[field.id] { value } else { field.min }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: GenuiNumber.withUnit(number, unit: field.unit))
                    .font(WidgetFont.label.weight(.semibold))
                    .monospacedDigit()
                WidgetBarSlider(value: Binding { number } set: {
                    set(field.id, .number(GenuiCalculator.onStep($0, min: field.min, max: field.max, step: field.step)))
                }, range: field.min...field.max, step: field.step)
            }
        }
    }

    private func isOn(_ value: String, in field: GenuiForm.Field) -> Bool {
        switch current[field.id] {
        case .choice(let chosen): chosen == value
        case .choices(let chosen): chosen.contains(value)
        default: false
        }
    }

    private func toggle(_ value: String, in field: GenuiForm.Field) {
        if field.kind == .radio {
            set(field.id, .choice(value))
            return
        }
        var chosen: [String] = if case .choices(let list) = current[field.id] { list } else { [] }
        if let index = chosen.firstIndex(of: value) { chosen.remove(at: index) } else { chosen.append(value) }
        // In the options' order, as the answer reads them.
        let order = field.options.map(\.value)
        set(field.id, .choices(order.filter(chosen.contains)))
    }
}

// MARK: - Style

private extension View {
    /// A block that stands on its own: the widget card's surface and radius.
    func boardCard() -> some View {
        modifier(BoardBlockCard())
    }
}

private struct BoardBlockCard: ViewModifier {
    @Environment(\.widgetDensity) private var density

    func body(content: Content) -> some View {
        content
            .padding(density.pad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: density.radius, style: .continuous))
    }
}

extension GenuiTone {
    /// The widget badge tone for this one; nil for neutral, drawn as a plain pill.
    var widgetTone: WidgetTone? {
        switch self {
        case .neutral: nil
        case .good: .ok
        case .warn: .warning
        case .bad: .critical
        case .info, .tip: .info
        }
    }

    var color: Color {
        switch self {
        case .neutral: Theme.secondaryText
        case .good: Theme.success
        case .warn: Theme.warning
        case .bad: Theme.danger
        case .info, .tip: Theme.info
        }
    }

    var tint: Color {
        switch self {
        case .neutral: Theme.controlFill
        case .good: Theme.successTint
        case .warn: Theme.warningTint
        case .bad: Theme.dangerTint
        case .info: Theme.infoTint
        case .tip: Theme.cautionTint
        }
    }

    var symbol: String {
        switch self {
        case .neutral: "info.circle"
        case .good: "checkmark.circle"
        case .warn: "exclamationmark.triangle"
        case .bad: "xmark.octagon"
        case .info: "info.circle"
        case .tip: "lightbulb"
        }
    }
}
