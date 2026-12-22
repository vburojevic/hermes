import HermesKit
import SwiftUI

/// The Inspector's body (`docs/inspector.md` §1): the glass tab strip, then the selected tab's
/// content on a solid fill. The same view sits beside the chat (Mac, iPad landscape), in the
/// sheet (iPhone, iPad portrait), and in a tab's own window (Mac).
struct InspectorPanel: View {
    enum Style { case panel, sheet, window }

    let inspector: InspectorModel
    let conversation: ConversationModel
    let workspace: BotWorkspace
    var style = Style.panel
    /// Shows only this tab (a tab's own window).
    var onlyTab: String?
    /// The iPad's Review Desk (`reviewDeskDiffAndBoardPane`, `docs/inspector.md` §1a): the tab's
    /// content in an opaque card inset from the column, so no glass lies over glass.
    var deskPane = false

    @Environment(\.colorScheme) private var colorScheme
    /// The column's width, which decides where + goes.
    @State private var width = 0.0

    /// + moves into the tab row's … menu as New Tab where the column beside the chat is narrow
    /// (`docs/inspector.md` §1, design `duoInnerInspector`). The Mac keeps it in the bar.
    private var foldsNewTab: Bool {
        #if os(iOS)
        style == .panel && WindowLayout.inspectorFoldsNewTab(columnWidth: width)
        #else
        false
        #endif
    }

    private var shown: InspectorTab? {
        if let onlyTab { return inspector.tab(onlyTab) }
        return inspector.selected
    }

    var body: some View {
        VStack(spacing: 0) {
            if onlyTab == nil {
                InspectorTabStrip(inspector: inspector, style: style, foldsNewTab: foldsNewTab)
                    .padding(.horizontal, style == .sheet ? 12 : 8)
                    .padding(.top, style == .sheet ? 4 : 8)
                    .padding(.bottom, 6)
            }
            Group {
                if let tab = shown {
                    InspectorTabContent(tab: tab, inspector: inspector, conversation: conversation, workspace: workspace)
                        .id(tab.id)
                } else {
                    InspectorOpenGrid(inspector: inspector)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(DeskPane(isOn: deskPane))
        }
        .background(style == .sheet ? Color.clear : Theme.canvas)
        #if os(iOS)
        // Read only against the + menu's fold, so it moves in 16 pt steps but at once across it.
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { new in
            let fold = WindowLayout.inspectorColumnFoldsNewTabBelow
            if LayoutBucket.moves(width, to: new, step: 16, marks: [fold]) { width = new }
        }
        #endif
        // Cards inside the Inspector don't offer to open themselves in it.
        .environment(\.chatInspector, nil)
        #if os(macOS)
        .modifier(MacResultFocus(inspector: inspector, conversation: conversation, workspace: workspace, isPanel: style == .panel))
        #endif
        // A field in the panel having focus counts as the panel having it. On the Mac, Open
        // Result's focus is the panel's own first responder (`MacResultFocus`).
        .focusedValue(\.inspectorPanel, inspector)
        .onChange(of: colorScheme, initial: true) { _, scheme in inspector.isDark = scheme == .dark }
        .background {
            // A tab's own window answers ⌘W itself: it docks the tab back.
            if style != .window { InspectorCloseShortcut(inspector: inspector) }
        }
        .alert("Open Address", isPresented: Binding(get: { inspector.showsAddressPrompt }, set: { inspector.showsAddressPrompt = $0 })) {
            AddressPrompt(inspector: inspector)
        } message: {
            Text("A page, a localhost port on \(inspector.gatewayMachineName), or a file on it.")
        }
    }
}

/// The Review Desk's opaque card around a tab's content: `surface`, a hairline and the card
/// radius, 8 pt in from the column's edges.
private struct DeskPane: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content
                .environment(\.inspectorPaneFill, Theme.surface)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding([.horizontal, .bottom], 8)
        } else {
            content
        }
    }
}

/// The + menu's Open Address… field.
private struct AddressPrompt: View {
    let inspector: InspectorModel
    @State private var address = ""

    var body: some View {
        TextField("localhost:5173", text: $address)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            #endif
        Button("Cancel", role: .cancel) {}
        Button("Open") { inspector.openAddress(address) }
    }
}

// MARK: - Tab strip

/// `inspectorBar`: the open tabs on glass, then + (`openMenu`) and the panel's … menu.
struct InspectorTabStrip: View {
    let inspector: InspectorModel
    var style = InspectorPanel.Style.panel

    /// + sits in the … menu as New Tab rather than in the bar (a narrow column).
    var foldsNewTab = false

    @State private var showsMenu = false
    #if os(macOS)
    @Environment(WindowRouter.self) private var router: WindowRouter?
    #endif

    var body: some View {
        HStack(spacing: 2) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        let tabs = inspector.tabs
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            chip(tab, index: index, count: tabs.count)
                        }
                    }
                }
                .onChange(of: inspector.selected?.id) { _, id in
                    guard let id else { return }
                    withAnimation(Theme.snappy) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            if style != .sheet {
                if !foldsNewTab {
                    addButton
                }
                moreMenu
                    // Folded, New Tab opens the same menu from here.
                    .popover(isPresented: foldsNewTab ? $showsMenu : .constant(false), arrowEdge: .bottom) {
                        openMenu
                    }
            }
        }
        .padding(.horizontal, 5)
        // 40 pt at the standard sizes; the accessibility sizes grow it with the chips' titles.
        .padding(.vertical, 5)
        .frame(minHeight: 40)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Inspector tabs"))
    }

    @ViewBuilder
    private func chip(_ tab: InspectorTab, index: Int, count: Int) -> some View {
        let chip = InspectorTabChip(inspector: inspector, tab: tab, index: index, count: count).id(tab.id)
        #if os(macOS)
        chip
            .draggable(InspectorTabTransfer(tabID: tab.id))
            .onDragSessionUpdated { session in
                // Dropped outside any window: the tab gets its own.
                if case .ended(.cancel) = session.phase {
                    openInWindow(tab)
                }
            }
        #else
        chip
        #endif
    }

    private var addButton: some View {
        Button {
            showsMenu = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.primaryText)
        }
        .buttonStyle(IconButtonStyle(size: 30))
        .accessibilityLabel("Open in Inspector")
        .help("Open in Inspector")
        .popover(isPresented: $showsMenu, arrowEdge: .bottom) {
            openMenu
        }
    }

    private var openMenu: some View {
        InspectorOpenMenu(inspector: inspector) { showsMenu = false }
            .presentationCompactAdaptation(.popover)
    }

    private var moreMenu: some View {
        Menu {
            if foldsNewTab {
                Button("New Tab", systemImage: "plus") { showsMenu = true }
                Divider()
            }
            if let tab = inspector.selected {
                // A chat's Pins tab belongs to that chat; it never pins across chats (§2.10).
                if tab.kind.pinsAcrossChats {
                    Button(inspector.isPinned(tab.id) ? "Unpin Tab" : "Pin Tab", systemImage: inspector.isPinned(tab.id) ? "pin.slash" : "pin") {
                        inspector.togglePin(tab.id)
                    }
                }
                #if os(macOS)
                Button("Open in New Window", systemImage: "macwindow.badge.plus") { openInWindow(tab) }
                #endif
                Button("Close Tab", systemImage: "xmark") { inspector.close(tab.id) }
                Divider()
            }
            Button("Open Address…", systemImage: "globe") { inspector.showsAddressPrompt = true }
            Button("Hide Inspector", systemImage: "sidebar.right") { inspector.toggle() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
    }

    private func openInWindow(_ tab: InspectorTab) {
        #if os(macOS)
        // Through the result windows, so the new window knows the chat window and turn it came from.
        MacResultWindows.shared.detach(tab.id, from: inspector, in: router?.windowID)
        #endif
    }
}

/// `inspectorTab`: glyph, title, the ink dot while Hermes uses it, ✕ when selected, a pin when pinned.
struct InspectorTabChip: View {
    let inspector: InspectorModel
    let tab: InspectorTab
    let index: Int
    let count: Int

    @State private var hovering = false
    #if os(macOS)
    @Environment(WindowRouter.self) private var router: WindowRouter?
    #endif

    private var isSelected: Bool { inspector.selected?.id == tab.id }
    private var isPinned: Bool { inspector.isPinned(tab.id) }
    private var hermesUses: Bool { inspector.isUsedByHermes(tab) }
    private var unseen: Bool { inspector.isUnseen(tab) }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: tab.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected ? Theme.primaryText : Theme.secondaryText)
                .frame(width: 14)
            Text(title)
                .font(.footnote.weight(unseen ? .bold : .medium))
                .foregroundStyle(isSelected || unseen ? Theme.primaryText : Theme.secondaryText)
                .lineLimit(1)
            if hermesUses {
                Circle()
                    .fill(Theme.ink)
                    .frame(width: 6, height: 6)
                    .transition(.scale.combined(with: .opacity))
            }
            if isSelected || hovering {
                Button {
                    inspector.close(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.tertiaryText)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close \(title)"))
            } else if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 30)
        .background {
            if isSelected {
                Capsule()
                    .fill(Theme.surfaceRaised)
                    .shadow(color: Theme.shadow, radius: 2, y: 1)
            }
        }
        .contentShape(Capsule())
        .onTapGesture { inspector.select(tab.id) }
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
        .contextMenu {
            #if os(macOS)
            resultItems
            Divider()
            if tab.kind.pinsAcrossChats {
                Button(isPinned ? "Unpin Tab" : "Pin Tab", systemImage: isPinned ? "pin.slash" : "pin") { inspector.togglePin(tab.id) }
            }
            #else
            if tab.kind.pinsAcrossChats {
                Button(isPinned ? "Unpin Tab" : "Pin Tab", systemImage: isPinned ? "pin.slash" : "pin") { inspector.togglePin(tab.id) }
            }
            Button("Close Tab", systemImage: "xmark") { inspector.close(tab.id) }
            #endif
        }
        .animation(Theme.snappy, value: hermesUses)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { inspector.select(tab.id) }
        .accessibilityAction(named: Text("Close")) { inspector.close(tab.id) }
        .accessibilityActions {
            if tab.kind.pinsAcrossChats {
                Button(isPinned ? "Unpin" : "Pin") { inspector.togglePin(tab.id) }
            }
        }
    }

    #if os(macOS)
    /// `macFocusedResultWithContextMenu`: Return to Source, Open in New Window, Copy Gateway Path
    /// and Close Tab & Restore Focus, with their shortcuts.
    @ViewBuilder
    private var resultItems: some View {
        let windows = MacResultWindows.shared
        let items = windows.contextMenuItems(for: tab.id, in: inspector, window: router?.windowID)
        if items.isEmpty {
            Button("Close Tab", systemImage: "xmark") { inspector.close(tab.id) }
        } else {
            let turn = inspector.conversation.flatMap { windows.turn(of: tab.id, in: $0) }
            Button(items[0].command == .returnToSource && turn != nil ? String(localized: "Return to Source (Turn \(turn ?? 0))") : items[0].title,
                   systemImage: "arrow.uturn.backward") { windows.perform(items[0].command, tab: tab.id, in: inspector) }
                .keyboardShortcut(items[0].combo.shortcut)
                .disabled(!items[0].isEnabled)
            Button(items[1].title, systemImage: "macwindow.badge.plus") { windows.perform(items[1].command, tab: tab.id, in: inspector) }
                .keyboardShortcut(items[1].combo.shortcut)
                .disabled(!items[1].isEnabled)
            Button(items[2].title, systemImage: "doc.on.doc") { windows.perform(items[2].command, tab: tab.id, in: inspector) }
                .keyboardShortcut(items[2].combo.shortcut)
                .disabled(!items[2].isEnabled)
            Button(items[3].title, systemImage: "xmark") { windows.perform(items[3].command, tab: tab.id, in: inspector) }
                .keyboardShortcut(items[3].combo.shortcut)
                .disabled(!items[3].isEnabled)
        }
    }
    #endif

    private var title: String {
        if tab.kind == .changes, let count = inspector.changesCount(tab) { return "\(tab.title) · \(count)" }
        if tab.kind == .pins { return "\(tab.title) · \(inspector.chatPins.count)" }
        if tab.kind == .terminal, inspector.terminalRunningCount > 0 { return "\(tab.title) · \(inspector.terminalRunningCount)" }
        return tab.title
    }

    /// "localhost:5173, Hermes is using this, tab 1 of 4".
    private var accessibilityText: String {
        var parts = [title]
        if hermesUses { parts.append(String(localized: "Hermes is using this")) }
        if isPinned { parts.append(String(localized: "Pinned")) }
        parts.append(String(localized: "tab \(index + 1) of \(count)"))
        return parts.joined(separator: ", ")
    }
}

// MARK: - Open menu

/// `openMenu` (Mac, iPad): everything this chat can show, with live counts.
struct InspectorOpenMenu: View {
    let inspector: InspectorModel
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(inspector.offers) { offer in
                row(symbol: offer.kind.symbol, title: offer.kind.name, detail: offer.detail) {
                    dismiss()
                    inspector.open(offer.kind)
                }
            }
            if !inspector.offers.isEmpty {
                Divider().padding(.vertical, 4)
            }
            row(symbol: "globe", title: String(localized: "Open Address…"), detail: "⌘L") {
                dismiss()
                inspector.showsAddressPrompt = true
            }
        }
        .padding(.vertical, 6)
        .frame(width: 280)
        .task { await inspector.refreshOffers() }
    }

    private func row(symbol: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 18)
                Text(title)
                    .font(.body)
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }
}

private struct MenuRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || hovering ? Theme.rowHover : .clear)
            #if os(macOS)
            .onHover { hovering = $0 }
            #endif
    }
}

/// `inspectorOpen` (iPhone), and the empty Inspector anywhere: tiles for what can open.
struct InspectorOpenGrid: View {
    let inspector: InspectorModel

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if inspector.offers.isEmpty {
                    Text("Pages, artifacts, files and changes from this chat open here, and Hermes can open them too.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 4)
                }
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(inspector.offers) { offer in
                        tile(symbol: offer.kind.symbol, title: offer.kind.name, detail: offer.detail) {
                            inspector.showsOpenGrid = false
                            inspector.open(offer.kind)
                        }
                    }
                    tile(symbol: "globe", title: String(localized: "Open Address…"), detail: String(localized: "A page or localhost")) {
                        inspector.showsAddressPrompt = true
                    }
                }
            }
            .padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .task { await inspector.refreshOffers() }
    }

    private func tile(symbol: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.primaryText)
                    .frame(height: 24, alignment: .leading)
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Tab content

/// The selected tab's content, by kind. Every body is solid content, never glass.
struct InspectorTabContent: View {
    let tab: InspectorTab
    let inspector: InspectorModel
    let conversation: ConversationModel
    let workspace: BotWorkspace

    var body: some View {
        switch tab.kind {
        case .preview:
            PreviewTabView(inspector: inspector, controller: inspector.preview(for: tab), tab: tab)
        case .browser:
            BrowserTabView(inspector: inspector, controller: inspector.browser)
        case .artifact:
            ArtifactTabView(inspector: inspector, tab: tab)
        case .file:
            FileTabView(inspector: inspector, editor: inspector.editor(for: tab))
        case .files:
            FilesTabView(inspector: inspector, tree: inspector.tree(root: tab.key))
        case .changes:
            ChangesTabView(inspector: inspector, model: inspector.changes(for: tab))
        case .turnChanges:
            TurnChangesTabView(inspector: inspector, conversation: conversation, tab: tab)
        case .terminal:
            TerminalTabView(inspector: inspector, conversation: conversation)
        case .screen:
            ScreenTabView(inspector: inspector, screen: inspector.screenController())
        case .team:
            TeamTabView(store: conversation.helpers, conversation: conversation, workspace: workspace, teamID: tab.key)
        case .plan:
            PlanTabView(inspector: inspector)
        case .sources:
            SourcesTabView(inspector: inspector)
        case .pins:
            PinsTabView(inspector: inspector, conversation: conversation)
        }
    }
}

#if os(macOS)
/// A tab dragged out of the strip.
struct InspectorTabTransfer: Codable, Transferable {
    var tabID: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

/// Which tab a tab window shows: the gateway, the chat (this run of the app) and the tab.
struct InspectorWindowRef: Codable, Hashable {
    var workspaceID: UUID
    var conversationID: UUID
    var tabID: String
}
#endif

#if os(macOS)
/// The Inspector beside a Mac chat as a result with keyboard focus
/// (`macFocusedResultWithContextMenu`, `docs/inspector.md` §2.10): Open Result (⇧⌘O) gives it
/// focus, an ink ring and a Keyboard focus line say so, and Esc gives the composer focus back.
/// Nothing animates, so focus moves at once with or without Reduce Motion.
struct MacResultFocus: ViewModifier {
    let inspector: InspectorModel
    let conversation: ConversationModel
    let workspace: BotWorkspace
    let isPanel: Bool

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.appearsActive) private var appearsActive
    @FocusedValue(\.inspectorPanel) private var focusedInspector
    @State private var keyView = PanelKeyHolder()

    private var hasFocus: Bool { focusedInspector === inspector || MacResultWindows.shared.hasKeyFocus(inspector) }
    private var showsFocus: Bool { isPanel && appearsActive && hasFocus && inspector.selected != nil }

    func body(content: Content) -> some View {
        if isPanel {
            content
                .background {
                    PanelKeyAnchor(holder: keyView, inspector: inspector, window: router?.windowID)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
                .onChange(of: MacResultWindows.shared.panelFocusRequest) { _, request in
                    guard let request, request.window == router?.windowID else { return }
                    keyView.takeFocus()
                }
                // Esc from a focused view inside the panel (Changed Files' file list, say), which
                // takes first responder from the panel's own key view.
                .onExitCommand { MacResultWindows.shared.perform(.escape, inspectorFocused: true) }
                .overlay {
                    if showsFocus { ring }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showsFocus { hint }
                }
        } else {
            content
        }
    }

    private var ring: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Palette.focusRing, lineWidth: 4)
                .blur(radius: 3)
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Theme.ink, lineWidth: 2)
        }
        .padding(2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var hint: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Keyboard focus")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.inkForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Theme.ink, in: Capsule())
                .fixedSize()
            Text(source)
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                // A capped line count, never a fixed height: the split view measures the column's
                // minimum size at a narrow width, and a line free to wrap there made the whole
                // window's content taller than the window.
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.canvas)
        .accessibilityElement(children: .combine)
    }

    /// "Source: Disk cleanup · Turn 4 · Studio Mac · Press ⌘[ to return or Esc to …"
    private var source: String {
        let title = ChatContent.title(of: conversation, workspace: workspace)
        var parts = [title.isEmpty ? String(localized: "New Chat") : title]
        let turn = inspector.selected.flatMap { MacResultWindows.shared.turn(of: $0.id, in: conversation) }
        if let turn { parts.append(String(localized: "Turn \(turn)")) }
        if !workspace.bot.name.isEmpty { parts.append(workspace.bot.name) }
        let keys = turn == nil
            ? String(localized: "Press Esc to give the composer focus")
            : String(localized: "Press ⌘[ to return or Esc to give the composer focus")
        return String(localized: "Source: \(parts.joined(separator: " · ")) · \(keys)")
    }
}

/// The panel's keyboard focus as an AppKit first responder. The Inspector column has its own
/// hosting view, which SwiftUI focus doesn't reach, so Open Result makes this view the window's
/// first responder instead, and Esc reaches it as Cancel.
private final class PanelKeyView: NSView {
    weak var inspector: InspectorModel?
    var windowID: UUID?

    override var acceptsFirstResponder: Bool { true }

    // Clicks go to the panel's own views, never to this one.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func becomeFirstResponder() -> Bool {
        report(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        report(false)
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window?.firstResponder === self { report(false) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func cancelOperation(_ sender: Any?) {
        MacResultWindows.shared.perform(.escape, inspectorFocused: true)
    }

    private func report(_ focused: Bool) {
        guard let inspector, let windowID else { return }
        MacResultWindows.shared.panelFocusChanged(focused, inspector: inspector, window: windowID)
    }
}

@MainActor
private final class PanelKeyHolder {
    weak var view: PanelKeyView?

    func takeFocus() {
        guard let view, let window = view.window, window.firstResponder !== view else { return }
        window.makeFirstResponder(view)
    }
}

private struct PanelKeyAnchor: NSViewRepresentable {
    let holder: PanelKeyHolder
    let inspector: InspectorModel
    let window: UUID?

    func makeNSView(context: Context) -> PanelKeyView {
        let view = PanelKeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PanelKeyView, context: Context) {
        view.inspector = inspector
        view.windowID = window
        holder.view = view
    }
}
#endif
