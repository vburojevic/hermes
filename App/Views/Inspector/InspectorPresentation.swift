import HermesKit
import SwiftUI

/// Where the Inspector shows (`docs/inspector.md` §1): beside the chat on the Mac and in a
/// regular-width window wider than tall, a centered sheet in any other regular-width window and a
/// two-height sheet in a compact-width one (`WindowLayout.inspectorPlacement`). It also tells the
/// model whether it's on screen, so Hermes's requests are answered only while the person can see
/// them.
struct InspectorPresentation: ViewModifier {
    let conversation: ConversationModel
    let workspace: BotWorkspace
    /// Beside the chat (Mac, iPad landscape); otherwise a sheet.
    let usesPanel: Bool
    /// The chat's composer focus: full screen hands the keyboard back by clearing it, so the text
    /// view doesn't take first responder again on its next update.
    let composerFocused: Binding<Bool>
    /// Whether the desk covers the chat, for the chat screen: the call pill then moves onto the
    /// desk, above its bar, instead of over it.
    let deskCoversChat: Binding<Bool>

    @Environment(WindowRouter.self) private var router: WindowRouter?
    /// The window's width, for the panel's 60% limit. Never the chat's own: the panel's column
    /// would then size itself from its own width, around and around.
    @Environment(\.windowWidth) private var windowWidth
    @Environment(\.windowHeight) private var windowHeight
    @State private var shownInspector: InspectorModel?
    /// Where the panel is: over the chat or beside it. It follows `opensOverChat` a turn later, so
    /// the column never goes in the middle of the window's own resize: AppKit left it docked past
    /// the window's edge, with the panel over the chat beside it.
    @State private var overChat = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The chat's size, for the sheet's placement; the column is the caller's call (`usesPanel`).
    @State private var size = CGSize.zero
    /// The iPad's Review Desk: its width preset and the one it docks back to (`docs/inspector.md`
    /// §1a). The window, the Inspector and the chat are read afresh each time (`liveDesk`).
    @State private var desk = ReviewDeskState(
        viewport: .init(width: 0, height: 0, isRegularWidth: false), preset: ReviewDeskLaunch.preset
    )
    #endif

    /// The chat's Inspector if it shows one: a chat that never opened anything has none, and
    /// showing it makes none (`docs/inspector.md` §1).
    private var inspector: InspectorModel? { conversation.shownInspector }

    #if os(iOS)
    /// How the sheet shows where the Inspector isn't beside the chat: a window the column would
    /// suit but the caller kept it from (the chat narrower than its window) gets the centered
    /// sheet.
    private var sheetPlacement: WindowLayout.InspectorPlacement {
        let placement = WindowLayout.inspectorPlacement(
            width: size.width, height: size.height, isRegularWidth: widthClass == .regular,
            isAccessibilitySize: typeSize.isAccessibilitySize
        )
        return placement == .column ? .formSheet : placement
    }
    #endif

    #if os(iOS)
    /// The Review Desk as it is now: the remembered preset with the window, Reduce Motion, Low
    /// Power Mode and the open Inspector read live. The reply it's anchored to is only marked
    /// here; the views that show it find it in the chat's rows themselves, so a streamed reply
    /// never redraws the chat around them.
    private var liveDesk: ReviewDeskState {
        var state = desk
        state.updateViewport(.init(
            width: Double(windowWidth > 0 ? windowWidth : size.width),
            height: Double(windowHeight > 0 ? windowHeight : size.height),
            isRegularWidth: widthClass == .regular, isAccessibilitySize: typeSize.isAccessibilitySize,
            prefersInstantTransitions: reduceMotion || PowerState.shared.isLowPower
        ))
        guard ReviewDesk.isAvailable, let inspector = conversation.inspectorIfLoaded, inspector.isPresented else {
            state.close()
            return state
        }
        state.open()
        // Only whether there is one, for the ⌘[ hint: finding the reply waits for ⌘[ itself.
        let showsChanges = inspector.selected?.kind == .turnChanges
        state.updateSourceAnchor(showsChanges ? .init(turnID: inspector.changesTurn ?? "latest") : nil)
        return state
    }

    /// Changes the desk at once under Reduce Motion or Low Power Mode, with the spring otherwise.
    private func changeDesk(_ change: (inout ReviewDeskState) -> Void) {
        var state = liveDesk
        change(&state)
        withAnimation(state.animation) { desk = state }
    }

    /// ⌃⌘F, ⌘[ and Esc on the desk (`docs/inspector.md` §1a). ⌘[ scrolls the chat to the reply
    /// the changes came from and flashes it, docking a full-screen desk first.
    private func perform(_ command: ReviewDeskState.KeyboardCommand) {
        guard let inspector = conversation.inspectorIfLoaded else { return }
        var state = liveDesk
        if command == .toggleFullScreen, !usesPanel { return }
        if command == .returnToSource {
            state.updateSourceAnchor(ReviewDesk.anchor(for: inspector, in: conversation))
        }
        let outcome = state.handle(command)
        withAnimation(state.animation) {
            desk = state
            if !state.isPresented { inspector.isPresented = false }
        }
        if case .returnedToSource(let anchor, _) = outcome.effect {
            conversation.flash(anchor.scrollAnchorID)
        }
    }

    /// The desk's column: the width presets, the reply the changes came from, then the tab in an
    /// opaque card.
    private func dockedDesk(_ inspector: InspectorModel, _ state: ReviewDeskState) -> some View {
        VStack(spacing: 8) {
            let header = VStack(spacing: 8) {
                ReviewDeskColumnControls(
                    selected: state.selectedPreset, hints: state.keyboardHintSummary,
                    stacks: state.viewport.stacksControlsVertically, isInstant: state.transitionStyle == .instant
                ) { preset in
                    changeDesk { $0.selectPreset(preset) }
                }
                .padding([.horizontal, .top], 8)
                ReviewDeskSourceCard(inspector: inspector, conversation: conversation) { _ in perform(.returnToSource) }
                    .padding(.horizontal, 8)
            }
            if typeSize.isAccessibilitySize {
                // At the accessibility sizes the stacked pills and the source card are taller
                // than the column: they scroll in its top part and leave the rest to the tab.
                ScrollView { header }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: size.height * 0.45)
            } else {
                header
            }
            InspectorPanel(inspector: inspector, conversation: conversation, workspace: workspace, style: .panel, deskPane: true)
        }
        .background(Theme.canvas)
    }
    #endif

    private var maxPanelWidth: CGFloat {
        max(380, windowWidth > 0 ? windowWidth * 0.6 : 720)
    }

    /// A Mac window under 840 pt has no room for the panel beside the chat, so it opens over the
    /// chat, under the toolbar (`docs/inspector.md` §1, `macNarrowInspector600`).
    private var opensOverChat: Bool {
        #if os(macOS)
        usesPanel && (router?.layout.inspectorOverlays ?? false)
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        let inspector = inspector
        let isPresented = inspector?.isPresented == true
        let isOverChat = overChat
        #if os(iOS)
        let deskState = liveDesk
        let isDeskFullScreen = usesPanel && deskState.presentation.isFullScreen
        let isDeskDocked = usesPanel && deskState.presentation.isDocked
        #else
        let isDeskFullScreen = false
        #endif
        content
            #if os(iOS)
            // Full screen covers the chat, which stays where it was underneath: its scroll place,
            // draft and cards. The one call pill stays above it, in the chat screen's own inset.
            .accessibilityHidden(isDeskFullScreen)
            .environment(\.panelOverChat, isDeskFullScreen)
            .environment(\.deskCoversChat, isDeskFullScreen)
            .overlay {
                if isDeskFullScreen, let inspector {
                    ReviewDeskFullScreen(
                        inspector: inspector, conversation: conversation, workspace: workspace,
                        hints: deskState.keyboardHintSummary,
                        dock: { perform(.toggleFullScreen) },
                        close: { perform(.closeDesk) },
                        returnToSource: { _ in perform(.returnToSource) }
                    )
                    .transition(.opacity)
                }
            }
            .background {
                if isDeskDocked || isDeskFullScreen {
                    ReviewDeskShortcuts(
                        toggleFullScreen: { perform(.toggleFullScreen) },
                        returnToSource: { perform(.returnToSource) }
                    )
                }
            }
            .onChange(of: isPresented) { _, open in
                // Closed from anywhere: the next open docks beside the chat again.
                if !open { desk.close() }
            }
            .onChange(of: isDeskFullScreen, initial: true) { _, full in
                deskCoversChat.wrappedValue = full
                // The desk covers the composer, so its keyboard would only cover the diff. The
                // draft stays in the composer and shows on the desk's chip.
                if full {
                    composerFocused.wrappedValue = false
                    Keyboard.dismiss()
                }
            }
            #endif
            #if os(macOS)
            .environment(\.panelOverChat, isOverChat && isPresented)
            .overlay {
                if isOverChat, let inspector, inspector.isPresented {
                    InspectorOverChat(inspector: inspector, conversation: conversation, workspace: workspace)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
            }
            .animation(reduceMotion ? nil : Theme.snappy, value: isOverChat && isPresented)
            // One panel covers the chat at a time: the sidebar coming over it puts this one away
            // (`WindowLayout.inspectorChanged` does the reverse).
            .onChange(of: router?.layout.showsSidebarOver ?? false) { _, shows in
                if shows, overChat { conversation.inspectorIfLoaded?.isPresented = false }
            }
            #endif
            .inspector(isPresented: Binding(
                get: { usesPanel && !isOverChat && !isDeskFullScreen && conversation.inspectorIfLoaded?.isPresented == true },
                // The column going because the window narrowed isn't the person closing it: the
                // panel moves over the chat. The width is read now, not when the body ran. Nor is
                // it when the desk goes full screen.
                set: { if !$0, usesPanel, !opensOverChat, !isFullScreenNow { conversation.inspectorIfLoaded?.isPresented = false } }
            )) {
                if let inspector {
                    #if os(iOS)
                    if isDeskDocked {
                        // The preset's width, never a drag (`reviewDeskColumnControls`).
                        dockedDesk(inspector, deskState)
                            .inspectorColumnWidth(deskState.columnMetrics.deskWidth)
                    } else {
                        plainPanel(inspector)
                    }
                    #else
                    plainPanel(inspector)
                    #endif
                }
            }
            #if os(iOS)
            .sheet(isPresented: Binding(
                get: { !usesPanel && conversation.inspectorIfLoaded?.isPresented == true },
                set: { if !usesPanel { conversation.inspectorIfLoaded?.isPresented = $0 } }
            )) {
                if let inspector {
                    InspectorSheet(inspector: inspector, conversation: conversation, workspace: workspace,
                                   placement: sheetPlacement, desk: ReviewDesk.isAvailable ? liveDesk : nil)
                }
            }
            // Read only for whether the chat is wider than tall and 700 pt wide, so it moves in
            // 16 pt steps but at once across either: every point of a resize redrew it.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                if LayoutBucket.moves(size, to: new, step: 16, widthMarks: [WindowLayout.sidebarCutoff]) { size = new }
            }
            #endif
            .onChange(of: isPresented, initial: true) { _, _ in syncPlacement() }
            .onChange(of: opensOverChat, initial: true) { old, over in
                // The first reading is taken at once (`old == over` only then).
                if old == over {
                    overChat = over
                } else {
                    Task { overChat = over }
                }
            }
            .onChange(of: ObjectIdentifier(conversation), initial: true) { old, new in
                // Another chat in the same screen: the last one's Inspector is off screen now.
                syncPlacement()
                #if os(iOS)
                // The full-screen desk belonged to the last chat: the next one opens docked. The
                // first run keeps the preset the desk started with.
                if old != new { _ = desk.dockBesideChat() }
                #endif
            }
            .onDisappear {
                shownInspector?.placement = .hidden
                router?.inspectorIsOpen = false
            }
            // The Team opens as a tab (`docs/helpers.md`: the Team inspector became the Team tab).
            .onChange(of: conversation.helpers.shownTeam) { old, new in
                if let new, conversation.inspectorIfLoaded?.selected?.id != "team:\(new)" {
                    conversation.inspector.openTeam(new)
                } else if new == nil, let old, let inspector = conversation.inspectorIfLoaded, inspector.tab("team:\(old)") != nil {
                    inspector.close("team:\(old)")
                }
            }
            #if DEBUG
            .task(id: ObjectIdentifier(conversation)) { await DebugInspectorFile.open(in: conversation) }
            #endif
    }

    private func plainPanel(_ inspector: InspectorModel) -> some View {
        InspectorPanel(inspector: inspector, conversation: conversation, workspace: workspace, style: .panel)
            .modifier(PanelChrome())
            .inspectorColumnWidth(min: 380, ideal: 600, max: maxPanelWidth)
    }

    /// Whether the desk is full screen, read when asked rather than when the body ran.
    private var isFullScreenNow: Bool {
        #if os(iOS)
        usesPanel && liveDesk.presentation.isFullScreen
        #else
        false
        #endif
    }

    /// Tells the chat's Inspector, and the window, whether it shows; the last chat's Inspector,
    /// when the screen moved on to another chat, is off screen now.
    private func syncPlacement() {
        let inspector = conversation.inspectorIfLoaded
        if let shownInspector, shownInspector !== inspector { shownInspector.placement = .hidden }
        shownInspector = inspector
        inspector?.placement = inspector?.isPresented == true ? .visible : .hidden
        router?.inspectorIsOpen = usesPanel && inspector?.isPresented == true
    }
}

#if os(iOS)
/// ⌃⌘F (full screen and back) and ⌘[ (back to the reply) while the iPad's desk shows. ⌥⌘I is the
/// Chat menu's Show Inspector. iPad only: on the Mac ⌃⌘F is the window's own full screen.
private struct ReviewDeskShortcuts: View {
    let toggleFullScreen: () -> Void
    let returnToSource: () -> Void

    var body: some View {
        Group {
            Button("Full Screen") { toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.control, .command])
            Button("Back to Source") { returnToSource() }
                .keyboardShortcut("[", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// The desk's preset at launch: `-HERMES_REVIEW_DESK balanced|wideDesk|expand` in Debug builds,
/// for screenshots (`docs/development.md`); 50 / 50 otherwise.
private enum ReviewDeskLaunch {
    static var preset: ReviewDeskState.ColumnPreset {
        #if DEBUG
        UserDefaults.standard.string(forKey: "HERMES_REVIEW_DESK").flatMap(ReviewDeskState.ColumnPreset.init(rawValue:)) ?? .balanced
        #else
        .balanced
        #endif
    }
}
#endif

#if DEBUG
/// `-HERMES_INSPECTOR_FILE <path>` opens that file (relative to the chat's folder) in the first
/// chat's Inspector, `-HERMES_INSPECTOR_FILE_AFTER <s>` later, so a file's card can be seen on a
/// Mac with no click (`docs/development.md`). The chat a launch flag opens replaces the first
/// one in place, so the file goes to whichever chat is still shown when the wait ends.
private enum DebugInspectorFile {
    private static var done = false

    static func open(in conversation: ConversationModel) async {
        guard !done, let path = UserDefaults.standard.string(forKey: "HERMES_INSPECTOR_FILE"), !path.isEmpty else { return }
        let after = UserDefaults.standard.double(forKey: "HERMES_INSPECTOR_FILE_AFTER")
        if after > 0 { try? await Task.sleep(for: .seconds(after)) }
        guard !Task.isCancelled, !done else { return }
        done = true
        conversation.inspector.openFile(path)
    }
}
#endif

extension EnvironmentValues {
    /// The window's width, measured around the split view's columns (`MainView`); 0 where unknown.
    @Entry var windowWidth: CGFloat = 0
    /// The whole window's height on iPad and iPhone, the keyboard's share included (`MainView`);
    /// 0 where unknown.
    @Entry var windowHeight: CGFloat = 0
    /// A panel shows over the chat (a narrow Mac window's sidebar or Inspector) and answers Esc,
    /// so the chat's own Esc (an approval's Deny) steps aside while it does.
    @Entry var panelOverChat = false
    /// The iPad's review desk covers the whole chat (full screen). The chat's bars hide from
    /// VoiceOver themselves: UIKit hosts a safe area bar outside the chat, where hiding the chat
    /// doesn't reach.
    @Entry var deskCoversChat = false
}

/// Takes a chat's bar out of the accessibility tree while the review desk covers the chat.
struct HiddenUnderDesk: ViewModifier {
    @Environment(\.deskCoversChat) private var covered

    func body(content: Content) -> some View {
        content.accessibilityHidden(covered)
    }
}

#if os(macOS)
/// The Inspector over a narrow window's chat (`macNarrowInspector600`): the same panel as beside
/// it, inset 8 pt under the toolbar with 18 pt corners and a shadow. The Inspector button, ⌥⌘I or
/// Esc closes it, and the chat is where it was.
private struct InspectorOverChat: View {
    let inspector: InspectorModel
    let conversation: ConversationModel
    let workspace: BotWorkspace

    @AccessibilityFocusState private var voiceOverInPanel: Bool

    var body: some View {
        InspectorPanel(inspector: inspector, conversation: conversation, workspace: workspace, style: .panel)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .shadow(color: Theme.shadow, radius: 15, y: 8)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Inspector")
            .accessibilityFocused($voiceOverInPanel)
            .background {
                // Esc closes it from anywhere in the window; the chat's own Esc (an approval's
                // Deny) steps aside while it shows (`panelOverChat`).
                Button("Hide Inspector") { inspector.isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .padding([.horizontal, .bottom], 8)
            .onAppear { voiceOverInPanel = true }
    }
}
#endif

/// The Mac's panel: inset 8 pt, radius 18, a hairline; content is solid.
private struct PanelChrome: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .padding([.horizontal, .bottom], 8)
            .background(Theme.canvas)
        #else
        content
            .background(Theme.canvas)
        #endif
    }
}

#if os(iOS)
/// The iPhone sheet (`inspectorSheet`, `inspectorChanges`, `inspectorOpen`): medium keeps the end
/// of the chat and the composer in view and is glass, with the content in a solid card; large is
/// full height with a title bar. At the accessibility text sizes it opens large
/// (`duoOuterInspectorSheetAx5`). In a regular-width window it is a centered form sheet over the
/// dimmed chat, its tabs on top and the content in the card (`duoInnerPortraitInspectorSheet`).
private struct InspectorSheet: View {
    let inspector: InspectorModel
    let conversation: ConversationModel
    let workspace: BotWorkspace
    let placement: WindowLayout.InspectorPlacement
    /// The iPad's Review Desk, collapsed into this sheet; nil on the iPhone.
    var desk: ReviewDeskState?

    @State private var detent = PresentationDetent.medium
    @Environment(\.colorScheme) private var colorScheme

    private var isForm: Bool { placement == .formSheet }
    /// Full height with a title bar; the form sheet keeps the card and has no title bar.
    private var isLarge: Bool { !isForm && detent == .large }
    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }
    /// How far the card's clip reaches past the tab at full height, where nothing is clipped:
    /// further than any screen, so content drawn under the safe area still shows.
    private static let unclipped: CGFloat = 10_000

    var body: some View {
        VStack(spacing: 0) {
            if isLarge || inspector.showsOpenGrid || inspector.tabs.isEmpty {
                header
            }
            // The sheet covers the chat, so one line says a decision waits there; its card stays
            // the only place to answer it (`reviewDeskSingleDecisionBanner`).
            if let desk {
                ReviewDeskDecisionBanner(conversation: conversation, desk: desk)
            }
            if inspector.showsOpenGrid || inspector.tabs.isEmpty {
                InspectorOpenGrid(inspector: inspector)
            } else {
                InspectorTabStrip(inspector: inspector, style: .sheet)
                    .padding(.horizontal, 12)
                    .padding(.top, isLarge ? 0 : 14)
                    .padding(.bottom, 8)
                if let tab = inspector.selected {
                    // Medium: the sheet is glass and the content sits in a solid card. Large: the
                    // sheet's own solid fill, down to the bottom edge. One view for both, so a
                    // detent change resizes the tab instead of building it again (its web view
                    // and scroll place included); at large the card's clip grows past the edges.
                    InspectorTabContent(tab: tab, inspector: inspector, conversation: conversation, workspace: workspace)
                        .id(tab.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(isLarge ? Color.clear : Theme.canvas, in: cardShape)
                        .clipShape(cardShape.inset(by: isLarge ? -Self.unclipped : 0))
                        .padding(.horizontal, isLarge ? 0 : 10)
                        .padding(.bottom, isLarge ? 0 : 10)
                }
            }
        }
        .environment(\.chatInspector, nil)
        .presentationDetents(isForm ? [.large] : [.medium, .large], selection: $detent)
        .modifier(FormSizing(isForm: isForm))
        .presentationBackgroundInteraction(isForm ? .disabled : .enabled(upThrough: .medium))
        .presentationContentInteraction(.resizes)
        .presentationDragIndicator(isForm ? .hidden : .visible)
        .presentationBackground(isLarge ? AnyShapeStyle(Theme.sheetBackground) : AnyShapeStyle(.clear))
        // Only the person's own drag is remembered: never the form sheet's height, nor the full
        // height the accessibility sizes start at.
        .onChange(of: detent) { _, new in
            if !isForm, !startsLarge { inspector.sheetHeight = new == .large ? .large : .medium }
        }
        .onChange(of: placement, initial: true) { _, _ in
            detent = isForm || startsLarge || inspector.sheetHeight == .large ? .large : .medium
        }
        .onChange(of: colorScheme, initial: true) { _, scheme in inspector.isDark = scheme == .dark }
        .alert("Open Address", isPresented: Binding(get: { inspector.showsAddressPrompt }, set: { inspector.showsAddressPrompt = $0 })) {
            SheetAddressPrompt(inspector: inspector)
        } message: {
            Text("A page, a localhost port on \(inspector.gatewayMachineName), or a file on it.")
        }
    }

    private var startsLarge: Bool { placement == .sheet(startsLarge: true) }

    private var header: some View {
        HStack {
            Button {
                if inspector.showsOpenGrid, !inspector.tabs.isEmpty {
                    inspector.showsOpenGrid = false
                } else {
                    inspector.isPresented = false
                }
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .accessibilityLabel(inspector.showsOpenGrid && !inspector.tabs.isEmpty ? "Back" : "Close")
            Spacer()
            Text(inspector.showsOpenGrid || inspector.tabs.isEmpty ? "Open in Inspector" : "Inspector")
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
            Spacer()
            Button {
                inspector.showsOpenGrid.toggle()
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .accessibilityLabel("Open in Inspector")
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

/// The centered form sheet in a regular-width window; a sheet from the bottom elsewhere.
private struct FormSizing: ViewModifier {
    let isForm: Bool

    func body(content: Content) -> some View {
        if isForm {
            content.presentationSizing(.form)
        } else {
            content
        }
    }
}

private struct SheetAddressPrompt: View {
    let inspector: InspectorModel
    @State private var address = ""

    var body: some View {
        TextField("localhost:5173", text: $address)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
        Button("Cancel", role: .cancel) {}
        Button("Open") {
            inspector.showsOpenGrid = false
            inspector.openAddress(address)
        }
    }
}
#endif

/// `inspectorPill` (iPhone, iPad portrait): the current tab, an ink dot while Hermes uses it, and
/// "+N" for the others. Tapping it opens the sheet.
struct InspectorPill: View {
    let inspector: InspectorModel

    var body: some View {
        if let tab = inspector.selected {
            Button {
                inspector.isPresented = true
            } label: {
                InspectorPillLabel(symbol: tab.symbol, title: tab.title, isUsedByHermes: inspector.isUsedByHermes(tab), others: inspector.tabs.count - 1)
            }
            .hermesTip(InspectorTip(), arrowEdge: .bottom)
            .buttonStyle(.plain)
            .accessibilityLabel(Text(pillLabel(tab)))
            .accessibilityHint(Text("Opens the Inspector"))
        }
    }

    private func pillLabel(_ tab: InspectorTab) -> String {
        var parts = [String(localized: "Inspector"), tab.title]
        if inspector.isUsedByHermes(tab) { parts.append(String(localized: "Hermes is using this")) }
        if inspector.tabs.count > 1 { parts.append(String(localized: "\(inspector.tabs.count - 1) more tabs")) }
        return parts.joined(separator: ", ")
    }
}

/// The pill itself: the tab's glyph and title, an ink dot while Hermes uses it, "+N" for the
/// others. Also the welcome tour's (`welcomeWork`).
struct InspectorPillLabel: View {
    let symbol: String
    let title: String
    var isUsedByHermes = false
    var others = 0

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            if isUsedByHermes {
                Circle().fill(Theme.ink).frame(width: 6, height: 6)
            }
            if others > 0 {
                Text("+\(others)")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .foregroundStyle(Theme.primaryText)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// Ink glass while the Inspector is open (the design's filled toolbar circle).
private struct OpenProminence: ViewModifier {
    let isOpen: Bool

    func body(content: Content) -> some View {
        if isOpen {
            content
                .buttonStyle(.glassProminent)
                .tint(Theme.ink)
                .foregroundStyle(Theme.inkForeground)
        } else {
            content
        }
    }
}

/// The toolbar's Inspector button (Mac, iPad): ink while the panel is open.
struct InspectorToolbarButton: View {
    let conversation: ConversationModel

    var body: some View {
        // Reads the Inspector only if the chat shows one: the button makes it when tapped.
        let isOpen = conversation.shownInspector?.isPresented == true
        Button {
            conversation.inspector.toggle()
        } label: {
            // A Label, so the iPhone Duo's vertical bar and its More menu show the title
            // (`docs/chat.md` §4); a horizontal bar still shows only the symbol.
            #if os(macOS)
            Image(systemName: "sidebar.right")
            #else
            Label("Inspector", systemImage: "sidebar.right")
            #endif
        }
        .modifier(OpenProminence(isOpen: isOpen))
        .accessibilityLabel(isOpen ? "Hide Inspector" : "Show Inspector")
        .help(isOpen ? "Hide Inspector (⌥⌘I)" : "Show Inspector (⌥⌘I)")
    }
}
