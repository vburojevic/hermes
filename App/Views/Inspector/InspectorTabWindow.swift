import HermesKit
import SwiftUI

#if os(macOS)
/// One Inspector tab in its own window (Mac): dragged out of the strip, or Open in New Window
/// (`macDetachedTabWindow`, `docs/inspector.md` §2.10). Its header names the chat and turn it came
/// from, with Return to Source (⌘[); Esc or ⌘W docks it back and gives that chat window's
/// composer keyboard focus. Closing the window also puts the tab back in the chat's Inspector.
struct InspectorTabWindow: View {
    let ref: InspectorWindowRef

    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @FocusState private var focused: Bool

    private var workspace: BotWorkspace? { app.workspaces[ref.workspaceID] }
    private var conversation: ConversationModel? { workspace?.loadedConversation(id: ref.conversationID) }
    private var key: DetachedTabKey {
        DetachedTabKey(workspaceID: ref.workspaceID, conversationID: ref.conversationID, tabID: ref.tabID)
    }

    var body: some View {
        Group {
            if let workspace, let conversation, let tab = conversation.inspector.tab(ref.tabID) {
                VStack(spacing: 0) {
                    if let detached = MacResultWindows.shared.state.detachedTab(key) {
                        DetachedTabHeader(detached: detached, key: key, gatewayName: workspace.bot.name)
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            .padding(.bottom, 8)
                    }
                    InspectorPanel(inspector: conversation.inspector, conversation: conversation, workspace: workspace, style: .window, onlyTab: tab.id)
                }
                .navigationTitle(String(localized: "\(tab.title) (Detached)"))
                .onDisappear { conversation.inspector.reattach(tab.id) }
            } else {
                StateMessage(symbol: "sidebar.right", title: String(localized: "This tab is closed"), message: nil)
                    .navigationTitle(String(localized: "Inspector"))
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .background(Theme.canvas)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        // Keys this window gets act for its own tab, even before AppKit reports it as key.
        .onExitCommand { MacResultWindows.shared.perform(.escape, inDetached: key) }
        .background {
            Button(ResultCommand.closeTab.title) { MacResultWindows.shared.perform(.closeTab, inDetached: key) }
                .keyboardShortcut("w", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            ResultWindowReporter { [ref, app, openWindow] window in
                MacResultWindows.shared.detachedWindowAppeared(window, ref: ref, app: app, openWindow: openWindow)
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
}

/// The detached window's header: where the tab came from and the way back
/// (`macDetachedTabWindow`), or, once that chat window has closed, `macStaleSourceBanner`.
private struct DetachedTabHeader: View {
    let detached: DetachedResultTab
    let key: DetachedTabKey
    let gatewayName: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var windows: MacResultWindows { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if detached.isStale {
                staleBanner
                    .transition(.opacity)
            } else {
                originCard
                    .transition(.opacity)
            }
            Text(footer)
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduceMotion ? nil : Theme.snappy, value: detached.isStale)
    }

    private var windowNumber: Int? { detached.isStale ? nil : windows.number(of: detached.source.windowID) }

    private var footer: String {
        if let windowNumber {
            return String(localized: "Esc or ⌘W docks the tab back and gives keyboard focus to Window \(windowNumber)'s composer.")
        }
        return String(localized: "Esc or ⌘W docks the tab back in its chat.")
    }

    // MARK: Origin

    private var originCard: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                crumb
                Spacer(minLength: 0)
                returnButton
            }
            VStack(alignment: .leading, spacing: 8) {
                crumb
                returnButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }

    private var crumb: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(detached.source.breadcrumb())
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(subline)
                .font(.caption2)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var subline: String {
        [windowNumber.map { String(localized: "Window \($0)") }, gatewayName.isEmpty ? nil : gatewayName]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var returnButton: some View {
        Button {
            windows.perform(.returnToSource, inDetached: key)
        } label: {
            Text(String(localized: "Return to Source \(ResultCommand.returnToSource.combo.description)"))
                .font(.caption)
                .fixedSize()
        }
        .inkFilledButton()
        .controlSize(.small)
        .accessibilityLabel(ResultCommand.returnToSource.title)
        .help(String(localized: "Show this turn in its chat window"))
    }

    // MARK: Stale

    private var staleBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                staleText
                Spacer(minLength: 0)
                reopenButton
            }
            VStack(alignment: .leading, spacing: 10) {
                staleText
                reopenButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cautionTint, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.caution, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var staleText: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 16))
                .foregroundStyle(Theme.caution)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DetachedResultTab.staleMessage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(staleBody)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var staleBody: String {
        let source = detached.source
        let title = source.chatTitle.isEmpty ? String(localized: "New Chat") : source.chatTitle
        let place = source.turn.map { String(localized: "\(title) · Turn \($0)") } ?? title
        if gatewayName.isEmpty {
            return String(localized: "\(place) is still there. Reopen the chat or keep reading here.")
        }
        return String(localized: "\(place) is still on \(gatewayName). Reopen the chat or keep reading here.")
    }

    private var reopenButton: some View {
        Button(detached.source.reopenTitle) { windows.perform(.returnToSource, inDetached: key) }
            .font(.caption)
            .fixedSize()
            .inkFilledButton()
            .controlSize(.small)
            .help(String(localized: "Open the chat in a new window and show this turn"))
    }
}
#endif

extension FocusedValues {
    /// The Inspector whose panel has focus (⌘W closes its tab rather than the window).
    @Entry var inspectorPanel: InspectorModel?
}

/// ⌘W closes the selected tab while the panel has focus. On the Mac it goes through the result
/// commands first, so keyboard focus lands back on the composer (`docs/inspector.md` §2.10).
struct InspectorCloseShortcut: View {
    let inspector: InspectorModel
    @FocusedValue(\.inspectorPanel) private var focused

    private var hasFocus: Bool {
        #if os(macOS)
        if MacResultWindows.shared.hasKeyFocus(inspector) { return true }
        #endif
        return focused === inspector
    }

    var body: some View {
        if hasFocus, inspector.selected != nil {
            Button("Close Tab") { close() }
                .keyboardShortcut("w", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func close() {
        #if os(macOS)
        if MacResultWindows.shared.perform(.closeTab, inspectorFocused: true) { return }
        #endif
        inspector.closeSelected()
    }
}
