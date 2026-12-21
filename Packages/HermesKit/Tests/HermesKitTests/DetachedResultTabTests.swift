import Foundation
@testable import HermesKit
import Testing

/// Mac keyboard-first focus and detached result tabs (`docs/inspector.md` §1): the shortcuts, the
/// results palette and context menu, the detached tab's breadcrumb and stale source, focus going
/// back on Esc, ⌘[ and ⌘W, the Talk panel never taking focus, and every command staying in the
/// window in front.
@Suite("Detached result tabs")
struct DetachedResultTabTests {
    let window1 = UUID()
    let window2 = UUID()
    let workspace = UUID()
    let chat1 = UUID()
    let chat2 = UUID()

    func source(_ window: UUID, chat: UUID? = nil, title: String = "Disk cleanup", turn: Int? = 4) -> ResultSource {
        ResultSource(windowID: window, workspaceID: workspace, conversationID: chat ?? chat1, chatTitle: title, turn: turn)
    }

    func focused(_ tabID: String = "changes", in window: UUID, path: String? = "/srv/app/cleanup.sh", turn: Int? = 4) -> FocusedResult {
        FocusedResult(tabID: tabID, window: .chat(window), source: source(window, turn: turn), gatewayPath: path)
    }

    /// A tab's detached window, for a tab of chat 1 unless named.
    func key(_ tabID: String = "changes", chat: UUID? = nil) -> DetachedTabKey {
        DetachedTabKey(workspaceID: workspace, conversationID: chat ?? chat1, tabID: tabID)
    }

    /// Two chat windows, window 1 in front.
    func twoWindows() -> ResultWindows {
        var windows = ResultWindows()
        windows.chatWindowOpened(window1)
        windows.chatWindowOpened(window2)
        windows.becameKey(.chat(window1))
        return windows
    }

    /// Two chat windows and the Changes tab detached from window 1, its window in front.
    func detachedFromWindow1() -> ResultWindows {
        var windows = twoWindows()
        windows.perform(.detachResultTab, focused: focused(in: window1))
        windows.becameKey(.detachedTab(key()))
        return windows
    }

    // MARK: Shortcuts

    @Test("The result commands use the design's keys")
    func resultCombos() {
        #expect(ResultCommand.quickOpen.combo.description == "⌘K")
        #expect(ResultCommand.openResult.combo.description == "⇧⌘O")
        #expect(ResultCommand.returnToSource.combo.description == "⌘[")
        #expect(ResultCommand.detachResultTab.combo.description == "⌥⌘W")
        #expect(ResultCommand.copyGatewayPath.combo.description == "⌥⌘C")
        #expect(ResultCommand.closeTab.combo.description == "⌘W")
        #expect(ResultCommand.escape.combo.description == "⎋")
    }

    @Test("The shortcuts Hermes already had keep their keys")
    func existingShortcutsKept() {
        let expected: [(MacMenuShortcut, String)] = [
            (.openQuickly, "⌘K"), (.chats, "⌘1"), (.bots, "⌘2"), (.inspector, "⌥⌘I"), (.openAddress, "⌘L"),
            (.result(.closeTab), "⌘W"), (.findInChat, "⌘F"), (.board, "⇧⌘B"), (.undoFileChanges, "⌥⌘Z"),
        ]
        for (shortcut, keys) in expected {
            #expect(shortcut.combo.description == keys, "\(shortcut)")
        }
        for index in 1...9 {
            #expect(MacMenuShortcut.inspectorTab(index).combo.description == "⌥⌘\(index)")
            #expect(MacMenuShortcut.gateway(index).combo.description == "⌃⌘\(index)")
        }
    }

    @Test("No two menu items share keys")
    func noConflicts() {
        var seen: [KeyCombo: MacMenuShortcut] = [:]
        for shortcut in MacMenuShortcut.all {
            let clash = seen[shortcut.combo]
            #expect(clash == nil, "\(shortcut) and \(String(describing: clash)) both use \(shortcut.combo)")
            seen[shortcut.combo] = shortcut
        }
        #expect(seen.count == MacMenuShortcut.all.count)
    }

    @Test("No menu item takes a key macOS keeps for itself")
    func noSystemKeys() {
        for shortcut in MacMenuShortcut.all {
            #expect(!MacMenuShortcut.systemReserved.contains(shortcut.combo), "\(shortcut) uses \(shortcut.combo)")
        }
    }

    @Test("The registry lists every result command a menu holds, and each Inspector tab and gateway once")
    func registryComplete() {
        let all = MacMenuShortcut.all
        for command in [ResultCommand.openResult, .returnToSource, .detachResultTab, .copyGatewayPath, .closeTab] {
            #expect(all.contains(.result(command)), "\(command)")
        }
        #expect(!all.contains(.result(.quickOpen)), "⌘K is Open Quickly's")
        #expect(!all.contains(.result(.escape)))
        #expect(all.filter { if case .inspectorTab = $0 { true } else { false } }.count == 9)
        #expect(all.filter { if case .gateway = $0 { true } else { false } }.count == 9)
    }

    @Test("Modifiers print in the order macOS menus use")
    func modifierOrder() {
        #expect(KeyCombo(.character("x"), [.command, .shift, .option, .control]).description == "⌃⌥⇧⌘X")
        #expect(KeyCombo(.tab, [.control, .shift]).description == "⌃⇧⇥")
        #expect(KeyCombo(.downArrow, [.command, .option]).description == "⌥⌘↓")
    }

    // MARK: Results palette and context menu

    @Test("Quick Open's results palette offers the three result commands, in order, with their keys")
    func paletteItems() {
        let windows = twoWindows()
        let items = windows.paletteItems(focused: focused(in: window1))
        #expect(items.map(\.command) == [.openResult, .returnToSource, .detachResultTab])
        #expect(items.map(\.title) == ["Open Result", "Return to Source", "Detach Result Tab to New Window"])
        #expect(items.map(\.combo.description) == ["⇧⌘O", "⌘[", "⌥⌘W"])
        #expect(items.allSatisfy { $0.isEnabled })
    }

    @Test("With no result focused, the palette's result commands are off")
    func paletteWithoutFocus() {
        let items = twoWindows().paletteItems(focused: nil)
        #expect(items.allSatisfy { !$0.isEnabled })
    }

    @Test("A focused result's context menu matches the design")
    func contextMenu() {
        let items = twoWindows().contextMenuItems(focused: focused(in: window1))
        #expect(items.map(\.title) == ["Return to Source", "Open in New Window", "Copy Gateway Path", "Close Tab & Restore Focus"])
        #expect(items.map(\.combo.description) == ["⌘[", "⌥⌘W", "⌥⌘C", "⌘W"])
        #expect(items.allSatisfy { $0.isEnabled })
    }

    @Test("Copy Gateway Path is off for a result that isn't a gateway file")
    func copyPathNeedsAFile() {
        let windows = twoWindows()
        let items = windows.contextMenuItems(focused: focused(in: window1, path: nil))
        #expect(items.first { $0.command == .copyGatewayPath }?.isEnabled == false)
        #expect(windows.route(.copyGatewayPath, focused: focused(in: window1, path: "")) == .unavailable)
        #expect(windows.route(.copyGatewayPath, focused: focused(in: window1)) == .copyGatewayPath("/srv/app/cleanup.sh"))
    }

    @Test("A detached tab's context menu docks it back and can't detach it again")
    func detachedContextMenu() {
        let windows = detachedFromWindow1()
        let focusedHere = FocusedResult(tabID: "changes", window: .detachedTab(key()), source: source(window1), gatewayPath: "/a")
        let items = windows.contextMenuItems(focused: focusedHere)
        #expect(items.map(\.isEnabled) == [true, false, true, true])
    }

    // MARK: In a chat window

    @Test("⌘K toggles the Quick Open of the window in front only")
    func quickOpenScoped() {
        var windows = twoWindows()
        #expect(windows.route(.quickOpen) == .toggleQuickOpen(window: window1))
        windows.becameKey(.chat(window2))
        #expect(windows.route(.quickOpen) == .toggleQuickOpen(window: window2))
    }

    @Test("Esc closes this window's Quick Open, then gives focus from the Inspector back to the composer")
    func escapeInChat() {
        var windows = twoWindows()
        #expect(windows.route(.escape, quickOpenShowing: true) == .closeQuickOpen(window: window1))
        // Quick Open closes first, even over a focused Inspector.
        #expect(windows.route(.escape, quickOpenShowing: true, inspectorFocused: true) == .closeQuickOpen(window: window1))
        let back = ResultAction.focus(FocusTransfer(window: window1, target: .composer, animated: false))
        #expect(windows.route(.escape, inspectorFocused: true) == back)
        #expect(windows.route(.escape, focused: focused(in: window1), inspectorFocused: true) == back)
        // Outside the Inspector, Esc is the focused view's.
        #expect(windows.route(.escape) == .passThrough)
        #expect(windows.route(.escape, focused: focused(in: window1)) == .passThrough)
        // From window 2's Inspector, focus goes to window 2's composer only.
        windows.becameKey(.chat(window2))
        #expect(windows.route(.escape, inspectorFocused: true)
            == .focus(FocusTransfer(window: window2, target: .composer, animated: false)))
    }

    @Test("Esc from the Inspector moves focus at once under any motion setting",
          arguments: [MotionPreference.standard, MotionPreference(reduceMotion: true), MotionPreference(lowPowerMode: true)])
    func escapeFromInspectorNeverAnimates(motion: MotionPreference) {
        #expect(twoWindows().route(.escape, inspectorFocused: true, motion: motion)
            == .focus(FocusTransfer(window: window1, target: .composer, animated: false)))
    }

    @Test("⇧⌘O opens the focused result in this window's Inspector")
    func openResult() {
        let windows = twoWindows()
        #expect(windows.route(.openResult, focused: focused(in: window1)) == .openResult(tabID: "changes", window: window1))
        #expect(windows.route(.openResult) == .unavailable)
    }

    @Test("⌘[ in a chat window goes to the result's turn in that window")
    func returnToSourceInChat() {
        let windows = twoWindows()
        #expect(windows.route(.returnToSource, focused: focused(in: window1))
            == .focus(FocusTransfer(window: window1, target: .turn(4), animated: true)))
        #expect(windows.route(.returnToSource, focused: focused(in: window1, turn: nil)) == .unavailable)
    }

    @Test("⌘W closes the focused tab and gives focus to the composer only while the Inspector has focus")
    func closeTabInChat() {
        let windows = twoWindows()
        #expect(windows.route(.closeTab, focused: focused(in: window1), inspectorFocused: true)
            == .closeInspectorTab(tabID: "changes", window: window1,
                                  then: FocusTransfer(window: window1, target: .composer, animated: false)))
        // Otherwise ⌘W closes the window, as before.
        #expect(windows.route(.closeTab, focused: focused(in: window1)) == .passThrough)
        #expect(windows.route(.closeTab, inspectorFocused: true) == .passThrough)
    }

    @Test("⌥⌘W detaches the focused result, recording where it came from")
    func detach() {
        var windows = twoWindows()
        let action = windows.perform(.detachResultTab, focused: focused(in: window1))
        #expect(action == .detach(tabID: "changes", source: source(window1)))
        #expect(windows.detachedTab(key()) == DetachedResultTab(tabID: "changes", source: source(window1)))
        // Already in its own window: a second ⌥⌘W does nothing.
        #expect(windows.route(.detachResultTab, focused: focused(in: window1)) == .unavailable)
    }

    @Test("The same tab of two chats detaches into two windows, each going back to its own chat")
    func sameTabFromTwoChats() {
        var windows = twoWindows()
        let tabID = "turnChanges:turn"
        windows.perform(.detachResultTab, focused: focused(tabID, in: window1))
        windows.becameKey(.chat(window2))
        let fromWindow2 = FocusedResult(tabID: tabID, window: .chat(window2), source: source(window2, chat: chat2, title: "Logs", turn: 9))
        // Chat 1's copy being detached doesn't stop chat 2's.
        #expect(windows.perform(.detachResultTab, focused: fromWindow2) == .detach(tabID: tabID, source: fromWindow2.source))
        #expect(windows.detached.count == 2)
        #expect(windows.breadcrumb(for: key(tabID)) == "From: Disk cleanup · Turn 4 · Window 1")
        #expect(windows.breadcrumb(for: key(tabID, chat: chat2)) == "From: Logs · Turn 9 · Window 2")

        windows.becameKey(.detachedTab(key(tabID, chat: chat2)))
        #expect(windows.route(.returnToSource) == .focus(FocusTransfer(window: window2, target: .turn(9), animated: true)))
        // Closing chat 2's window leaves chat 1's tab current.
        windows.chatWindowClosed(window2)
        #expect(windows.detachedTab(key(tabID, chat: chat2))?.isStale == true)
        #expect(windows.detachedTab(key(tabID))?.isStale == false)
        // Docking chat 1's copy back leaves chat 2's window open.
        windows.becameKey(.detachedTab(key(tabID)))
        #expect(windows.perform(.closeTab) == .redock(key(tabID), then: FocusTransfer(window: window1, target: .composer, animated: false)))
        #expect(windows.detachedTab(key(tabID)) == nil)
        #expect(windows.detachedTab(key(tabID, chat: chat2)) != nil)
    }

    // MARK: Detached windows opened another way

    @Test("A tab dragged out or opened from the strip's menu gets its breadcrumb and focus rules")
    func registeredByDrag() {
        var windows = twoWindows()
        let key = windows.detachedWindowOpened(tabID: "files:/srv/app", source: source(window2, chat: chat2, title: "Deploy", turn: 3))
        #expect(key == self.key("files:/srv/app", chat: chat2))
        #expect(windows.detachedTab(key)?.isStale == false)
        #expect(windows.breadcrumb(for: key) == "From: Deploy · Turn 3 · Window 2")
        windows.becameKey(.detachedTab(key))
        #expect(windows.keyWindow == .detachedTab(key))
        #expect(windows.route(.returnToSource) == .focus(FocusTransfer(window: window2, target: .turn(3), animated: true)))
        #expect(windows.route(.escape) == .redock(key, then: FocusTransfer(window: window2, target: .composer, animated: false)))
        // ⌥⌘W from the chat finds it already detached.
        windows.becameKey(.chat(window2))
        let inChat = FocusedResult(tabID: "files:/srv/app", window: .chat(window2), source: source(window2, chat: chat2, title: "Deploy", turn: 3))
        #expect(windows.route(.detachResultTab, focused: inChat) == .unavailable)
    }

    @Test("A window restored at launch before its chat window is stale, and stays as it was when reported again")
    func registeredStale() {
        var windows = ResultWindows()
        let key = windows.detachedWindowOpened(tabID: "changes", source: source(window1))
        #expect(windows.detachedTab(key)?.isStale == true)
        windows.becameKey(.detachedTab(key))
        #expect(windows.route(.returnToSource) == .reopen(key, source: source(window1)))
        // A second report of the same window doesn't reset it.
        windows.sourceReopened(key, in: window2)
        windows.detachedWindowOpened(tabID: "changes", source: source(window1))
        #expect(windows.detachedTab(key)?.source.windowID == window2)
        #expect(windows.detachedTab(key)?.isStale == false)
    }

    // MARK: Breadcrumb

    @Test("The breadcrumb names the chat and turn, and the window only while there are two")
    func breadcrumb() {
        var windows = detachedFromWindow1()
        #expect(windows.breadcrumb(for: key()) == "From: Disk cleanup · Turn 4 · Window 1")
        windows.chatWindowClosed(window2)
        #expect(windows.breadcrumb(for: key()) == "From: Disk cleanup · Turn 4")
        #expect(windows.breadcrumb(for: key("missing")) == nil)
        #expect(windows.breadcrumb(for: key(chat: chat2)) == nil)
    }

    @Test("A breadcrumb without a turn or a title still reads")
    func breadcrumbFallbacks() {
        #expect(source(window1, turn: nil).breadcrumb() == "From: Disk cleanup")
        #expect(source(window1, title: "  ", turn: 2).breadcrumb() == "From: New Chat · Turn 2")
        #expect(source(window1, turn: 4).breadcrumb(windowNumber: 2) == "From: Disk cleanup · Turn 4 · Window 2")
    }

    @Test("Window numbers stay put and reuse the lowest free one")
    func windowNumbers() {
        var windows = ResultWindows()
        let third = UUID()
        #expect(windows.chatWindowOpened(window1) == 1)
        #expect(windows.chatWindowOpened(window2) == 2)
        #expect(windows.chatWindowOpened(window1) == 1)
        windows.chatWindowClosed(window1)
        #expect(windows.chatWindows[window2] == 2)
        #expect(windows.chatWindowOpened(third) == 1)
    }

    // MARK: Detached tab window

    @Test("⌘[ in a detached tab focuses the chat window and turn it came from")
    func returnToSourceFromDetached() {
        var windows = detachedFromWindow1()
        let action = windows.perform(.returnToSource)
        #expect(action == .focus(FocusTransfer(window: window1, target: .turn(4), animated: true)))
        #expect(windows.keyWindow == .chat(window1))
        // The tab stays in its window.
        #expect(windows.detachedTab(key()) != nil)
    }

    @Test("A detached result from window 2 goes back to window 2, not to window 1")
    func returnToSourceFollowsTheSource() {
        var windows = twoWindows()
        windows.becameKey(.chat(window2))
        windows.perform(.detachResultTab, focused: FocusedResult(tabID: "file", window: .chat(window2), source: source(window2, chat: chat2, turn: 7)))
        windows.becameKey(.chat(window1))
        windows.becameKey(.detachedTab(key("file", chat: chat2)))
        #expect(windows.route(.returnToSource) == .focus(FocusTransfer(window: window2, target: .turn(7), animated: true)))
    }

    @Test("A detached result with no turn returns to the composer")
    func returnToSourceWithoutTurn() {
        var windows = twoWindows()
        windows.perform(.detachResultTab, focused: focused("page", in: window1, turn: nil))
        windows.becameKey(.detachedTab(key("page")))
        #expect(windows.route(.returnToSource) == .focus(FocusTransfer(window: window1, target: .composer, animated: true)))
    }

    @Test("Esc and ⌘W dock the tab back and give focus to its chat window's composer",
          arguments: [ResultCommand.escape, .closeTab])
    func redock(command: ResultCommand) {
        var windows = detachedFromWindow1()
        let action = windows.perform(command)
        #expect(action == .redock(key(), then: FocusTransfer(window: window1, target: .composer, animated: false)))
        #expect(windows.detachedTab(key()) == nil)
        #expect(windows.keyWindow == .chat(window1))
    }

    @Test("Quick Open, Open Result and Detach are off in a detached tab's window",
          arguments: [ResultCommand.quickOpen, .openResult, .detachResultTab])
    func offInDetached(command: ResultCommand) {
        #expect(detachedFromWindow1().route(command) == .unavailable)
    }

    @Test("Closing a detached window by its button forgets the tab")
    func closedByButton() {
        var windows = detachedFromWindow1()
        windows.detachedWindowClosed(key())
        #expect(windows.detachedTab(key()) == nil)
        #expect(windows.keyWindow == nil)
    }

    @Test("A window reported for a tab that isn't detached doesn't take focus")
    func unknownDetachedWindow() {
        var windows = twoWindows()
        windows.becameKey(.detachedTab(key("nothing")))
        #expect(windows.keyWindow == .chat(window1))
    }

    // MARK: Stale source

    @Test("Closing the chat window keeps the detached tab readable, marked stale, with Reopen Turn N")
    func staleSource() {
        var windows = detachedFromWindow1()
        windows.chatWindowClosed(window1)
        let tab = windows.detachedTab(key())
        #expect(tab?.isStale == true)
        #expect(tab?.source.reopenTitle == "Reopen Turn 4")
        #expect(DetachedResultTab.staleMessage == "Source chat window was closed")
        #expect(windows.keyWindow == .detachedTab(key()))
        #expect(windows.route(.returnToSource) == .reopen(key(), source: source(window1)))
    }

    @Test("Closing another chat window leaves a detached tab's source alone")
    func otherWindowClosed() {
        var windows = detachedFromWindow1()
        windows.chatWindowClosed(window2)
        #expect(windows.detachedTab(key())?.isStale == false)
    }

    @Test("Esc and ⌘W on a stale tab dock it back without focusing any window",
          arguments: [ResultCommand.escape, .closeTab])
    func staleRedock(command: ResultCommand) {
        var windows = detachedFromWindow1()
        windows.chatWindowClosed(window1)
        #expect(windows.perform(command) == .redock(key(), then: nil))
        #expect(windows.keyWindow == nil)
    }

    @Test("Reopening the turn makes the new window the tab's source")
    func reopened() {
        var windows = detachedFromWindow1()
        windows.chatWindowClosed(window1)
        let reopened = UUID()
        windows.sourceReopened(key(), in: reopened)
        #expect(windows.detachedTab(key())?.isStale == false)
        #expect(windows.detachedTab(key())?.source.windowID == reopened)
        #expect(windows.route(.returnToSource) == .focus(FocusTransfer(window: reopened, target: .turn(4), animated: true)))
        // Window 1's number was free again.
        #expect(windows.chatWindows[reopened] == 1)
    }

    @Test("A result with no turn reopens its chat")
    func reopenChat() {
        #expect(source(window1, turn: nil).reopenTitle == "Reopen Chat")
    }

    // MARK: Reduce Motion and Low Power Mode

    @Test("Under Reduce Motion or Low Power Mode, ⌘[ moves focus at once",
          arguments: [MotionPreference(reduceMotion: true), MotionPreference(lowPowerMode: true),
                      MotionPreference(reduceMotion: true, lowPowerMode: true)])
    func atomicReturn(motion: MotionPreference) {
        #expect(!motion.animatesFocus)
        #expect(twoWindows().route(.returnToSource, focused: focused(in: window1), motion: motion)
            == .focus(FocusTransfer(window: window1, target: .turn(4), animated: false)))
        #expect(detachedFromWindow1().route(.returnToSource, motion: motion)
            == .focus(FocusTransfer(window: window1, target: .turn(4), animated: false)))
    }

    @Test("Esc and ⌘W never animate the move back to the composer",
          arguments: [MotionPreference.standard, MotionPreference(reduceMotion: true), MotionPreference(lowPowerMode: true)])
    func closeNeverAnimates(motion: MotionPreference) {
        for command in [ResultCommand.escape, .closeTab] {
            if case .redock(_, let then) = detachedFromWindow1().route(command, motion: motion) {
                #expect(then?.animated == false)
            } else {
                Issue.record("\(command) didn't dock back")
            }
        }
        if case .closeInspectorTab(_, _, let then) = twoWindows().route(.closeTab, focused: focused(in: window1), inspectorFocused: true, motion: motion) {
            #expect(!then.animated)
        } else {
            Issue.record("⌘W didn't close the tab")
        }
    }

    // MARK: Multi-window isolation

    @Test("No command in window 1 touches or focuses window 2",
          arguments: ResultCommand.allCases)
    func isolatedInChat(command: ResultCommand) {
        let windows = twoWindows()
        for quickOpen in [false, true] {
            for inspector in [false, true] {
                for result in [focused(in: window1), nil] {
                    let action = windows.route(command, focused: result, quickOpenShowing: quickOpen, inspectorFocused: inspector)
                    #expect(action.windows.isSubset(of: [window1]), "\(command) → \(action)")
                }
            }
        }
    }

    @Test("A focused result reported for window 2 can't act from window 1",
          arguments: ResultCommand.allCases)
    func staleFocusIgnored(command: ResultCommand) {
        let windows = twoWindows()
        let other = focused(in: window2)
        let action = windows.route(command, focused: other, inspectorFocused: true)
        #expect(!action.windows.contains(window2), "\(command) → \(action)")
        if command != .quickOpen, command != .closeTab, command != .escape {
            #expect(action == .unavailable, "\(command)")
        }
        // A result that claims window 2 as its source while focused in window 1 is ignored too.
        let mismatched = FocusedResult(tabID: "x", window: .chat(window1), source: source(window2), gatewayPath: "/p")
        #expect(!windows.route(command, focused: mismatched, inspectorFocused: true).windows.contains(window2))
    }

    @Test("A detached tab from window 1 only ever reaches window 1",
          arguments: ResultCommand.allCases)
    func isolatedInDetached(command: ResultCommand) {
        let windows = detachedFromWindow1()
        let action = windows.route(command)
        #expect(action.windows.isSubset(of: [window1]), "\(command) → \(action)")
    }

    @Test("Performing every command in window 1 never changes window 2's state")
    func performIsolated() {
        for command in ResultCommand.allCases {
            var windows = twoWindows()
            windows.perform(command, focused: focused(in: window1), inspectorFocused: true)
            #expect(windows.chatWindows[window2] == 2)
            #expect(windows.keyWindow != .chat(window2), "\(command)")
            #expect(windows.detached.values.allSatisfy { $0.source.windowID == window1 })
        }
    }

    // MARK: Talk panel

    @Test("The Talk panel never becomes the key window")
    func talkPanelNeverKey() {
        var windows = twoWindows()
        windows.becameKey(.talkPanel)
        #expect(windows.keyWindow == .chat(window1))
        #expect(!TalkPanelFocusGuard.becomesKey)
        #expect(!TalkPanelFocusGuard.becomesMain)
        #expect(!TalkPanelFocusGuard.activatesApp)
        #expect(!TalkPanelFocusGuard.mayBecomeKey(.talkPanel))
        #expect(TalkPanelFocusGuard.mayBecomeKey(.chat(window1)))
        #expect(TalkPanelFocusGuard.keyWindow(afterPanelEventWith: .chat(window2)) == .chat(window2))
    }

    @Test("Commands keep acting on the chat window while the Talk panel floats over it",
          arguments: ResultCommand.allCases)
    func talkPanelDoesNotRedirect(command: ResultCommand) {
        var windows = twoWindows()
        let before = windows.route(command, focused: focused(in: window1), inspectorFocused: true)
        windows.becameKey(.talkPanel)
        #expect(windows.route(command, focused: focused(in: window1), inspectorFocused: true) == before)
    }

    @Test("No focus move ever lands on the Talk panel")
    func noFocusOnTalkPanel() {
        var windows = detachedFromWindow1()
        windows.becameKey(.talkPanel)
        for command in ResultCommand.allCases {
            windows.perform(command)
            #expect(windows.keyWindow != .talkPanel)
        }
    }

    @Test("Outside chat and result windows, result commands are off and ⌘W and Esc are the system's",
          arguments: ResultCommand.allCases)
    func otherWindows(command: ResultCommand) {
        var windows = twoWindows()
        windows.becameKey(.other)
        let expected: ResultAction = command == .closeTab || command == .escape ? .passThrough : .unavailable
        #expect(windows.route(command, focused: focused(in: window1)) == expected)
    }

    // MARK: Turns

    /// A chat as the transcript shows it: questions, replies and a notice between them.
    var transcript: [TranscriptItem] {
        [
            .user(UserEntry(id: "u1", text: "Clean up the disk")),
            .assistant(AssistantTurn(id: "r1", answer: "Looking.")),
            .user(UserEntry(id: "u2", text: "Go on")),
            .assistant(AssistantTurn(id: "r2", answer: "Found it.")),
            .notice(Notice(id: "n1", kind: "info", text: "Model changed")),
            .assistant(AssistantTurn(id: "r3", answer: "Done.")),
        ]
    }

    @Test("A result's turn is its reply's place among the replies, counted from 1")
    func turnNumbers() {
        #expect(ResultTurns.number(ofChanges: "r1", in: transcript) == 1)
        #expect(ResultTurns.number(ofChanges: "r2", in: transcript) == 2)
        #expect(ResultTurns.number(ofChanges: "r3", in: transcript) == 3)
        #expect(ResultTurns.number(ofChanges: "u1", in: transcript) == nil)
        #expect(ResultTurns.number(ofChanges: "gone", in: transcript) == nil)
        #expect(ResultTurns.number(ofChanges: "r1", in: []) == nil)
    }

    @Test("Return to Source finds the row of turn N, and nothing past the last reply")
    func turnRows() {
        #expect(ResultTurns.rowID(ofTurn: 1, in: transcript) == "r1")
        #expect(ResultTurns.rowID(ofTurn: 3, in: transcript) == "r3")
        #expect(ResultTurns.rowID(ofTurn: 4, in: transcript) == nil)
        #expect(ResultTurns.rowID(ofTurn: 0, in: transcript) == nil)
        for number in 1...3 {
            let row = ResultTurns.rowID(ofTurn: number, in: transcript)
            #expect(row.flatMap { ResultTurns.number(ofChanges: $0, in: transcript) } == number)
        }
    }
}
