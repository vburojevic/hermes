# iPhone Duo: the design handoff

What the design project holds for Hermes on iPhone Duo, and what the build changes for each state.
The designs live in the design project: `blocks/duo.elyx` (the system's chrome and the pose shells),
`screens/duo/` (the app in each pose) and `docs/iphone-duo.md` there, which has the full tables
this doc condenses. Refs below are design symbols, in backticks, so code and design can be matched.
[docs/design-to-swiftui.md](design-to-swiftui.md) has the app-wide rules these build on.

## 1. Poses

| Pose | Display and size (pt) | Size classes | Bars | Sidebar | Sheets | Talk |
|---|---|---|---|---|---|---|
| Closed, upright | Outer, 466 × 678; safe area trailing 84, bottom 34; corners 8 on the hinge side, 59 elsewhere | Compact width, regular height | Vertical, trailing | None: the iPhone stack | Cancel and Done in the side bar | Full screen |
| Closed, landscape | Outer, 678 × 466; the camera at the bar's foot | Compact both ways | Vertical, beside the camera | None | As upright | Full screen, the face beside the words and controls |
| Open, portrait | Inner, 669 × 951; corners 55 | Regular both ways | Horizontal | Hidden behind its button, shown over the chat | Centered, horizontal bars | Full screen |
| Open, landscape | Inner, 951 × 669; corners 55 | Regular both ways | The chat's bar vertical, trailing; the sidebar keeps a horizontal bar | Beside the chat | Centered | A floating panel |
| Split View half | Inner, about 472 × 669 | Compact width, regular height | Vertical, on the half's outer edge | None | As on the outer display | Full screen |
| Book (partly folded) | Inner, 951 × 669, the fold down the middle | Regular both ways | As inner landscape | The left half | Centered in the right half | A floating panel |
| Tabletop (partly folded) | Inner, 669 × 951, the fold across | Regular both ways | Horizontal | As inner portrait | Centered | Full screen, split at the fold: the face and words above it, the controls below |

The layout follows the size classes and the window's size, never the device name. Nothing crosses
the fold (`reservedRegions(kind: .division)`).

## 2. Settled calls

1. The inner display uses the iPad layout; the outer display and a Split View half use the iPhone
   layout.
2. Outer root bar: the gateway menu and Settings at the top; Filter, Search and New Chat at its foot.
3. Outer chat bar: Back (chevron only, "Back, 3 unread"), New Chat pinned, then Routines and More.
4. Settings is two columns at regular width and regular height, a list elsewhere.
5. Key hints follow a connected hardware keyboard, not the display or the idiom.
6. New Window stays enabled everywhere (section 4).
7. Sheets on the inner display are centered with horizontal bars. On the outer display Cancel and
   Done go in the side bar; a Close-only sheet keeps its horizontal bar.
8. Book and tabletop as designed; hinge motion stops with Reduce Motion.
9. Talk is a floating panel only in inner landscape (and the book) and full screen elsewhere; outer
   landscape puts the face beside the words and controls. In tabletop, full-screen Talk splits at
   the fold: the face and words above it, the controls below.
10. Covers run full-bleed with their controls in the safe area; none of the four has a system
    toolbar, so the side bar shows status only while one is up.

Rules for every bar:

- Only system containers join the vertical bar (`NavigationStack`, `NavigationSplitView`,
  `TabView`); the Inspector gets none.
- Every item is a `Label`, so the overflow menu shows its title. When the bar runs short, the group
  moves into More from the bottom up (`visibilityPriority`); Back and the pinned item stay.
- Inset custom bottom content by `toolbarVerticalEdge` only inside a container whose bar actually
  goes vertical. Never hard-code 84 pt.
- At the accessibility sizes the side bar and the call controls keep their size and show the Large
  Content Viewer; two inset buttons that no longer fit side by side stack full width.

## 3. Handoff

Files are in the design project's `screens/duo/` unless the row says otherwise.

| State | Design file and ref | What the build changes | VoiceOver |
|---|---|---|---|
| Chat list, outer | `root.elyx` `duoOuterChats`, `duoOuterLandscapeChats` | Gateway menu and Settings to the top of the bar; Filter, Search and New Chat to its foot; bottom fade 80 pt | "Gateways", "Settings", "Filter", "Search", "New Chat" |
| Chat, outer | `root.elyx` `duoOuterChat`, `duoOuterLandscapeChat` | Back, New Chat pinned (`.topBarPinnedTrailing`), Routines and More; the picker stays at the top; the composer insets beside the bar | "Back, 3 unread", "New Chat", "Routines", "More", "Model" |
| Inner portrait | `root.elyx` `duoInnerPortrait`, `duoInnerPortraitSidebar` | The iPad split view, sidebar hidden behind its button and shown over the dimmed chat | "Show Sidebar", "Model", "New Chat", "Inspector"; open: "Hide Sidebar", "Filter", "Gateways", "Settings", "Chats", "Bots" |
| Inner landscape | `root.elyx` `duoInnerLandscape` | Sidebar beside the chat; the chat's bar vertical with Routines, Inspector and More. From AX1 up the sidebar's connection line and Settings (`ipadFooterStatusAx`) are its list's last row rather than pinned, with a state such as "Bots are offline" as a row above them ([inbox.md](inbox.md) §6) | "Hide Sidebar", "Filter", "Model", "New Chat", "Routines", "Inspector", "More" |
| Split View halves | `root.elyx` `duoSplitLeading`, `duoSplitTrailing` | The iPhone stack; the bar on the half's outer edge | As the outer chat list and chat |
| Outer, AX5 | `root-ax5.elyx` `duoOuterChatsAx5`, `duoOuterChatAx5`, `duoOuterLandscapeChatsAx5`, `duoOuterLandscapeChatAx5` | The bar and picker keep their size (Large Content Viewer); Think shows its symbol only | As above |
| Group chat, outer | `bars.elyx` `duoOuterGroupChat` | Members and Group Settings into the side bar under Back | "Back, 3 unread", "Members", "Group Settings", "Launch crew, 4 Bots" |
| Sheets, outer | `bars.elyx` `duoOuterSheetCancelDone`, `duoOuterSheetClose` | Cancel and Done in the side bar; a Close-only sheet keeps its own horizontal bar | "Cancel", "Done", "New Card"; "Close", "Assign To" |
| Short bar, outer landscape | `bars.elyx` `duoOuterLandscapeOverflow`; AX5 in `bars-ax5.elyx` | The group moves into More | "Back, 3 unread", "New Chat", "More"; menu "Routines", "More" |
| Inset bottom bars, outer | `bars.elyx` `duoOuterComposer`, `duoOuterPairing`, `duoOuterPluginReview`, `duoOuterCheckpointActions`, `duoOuterCardActions`; AX5 in `bars-ax5.elyx` | Composer, Connect, Install, Undo This Turn, Reopen with Note and Approve inset beside the bar; at AX5 two buttons stack full width | "Message"; "Connect"; "Install on" and the gateway's name; "Done", "Undo This Turn"; "Reopen with Note", "Approve" |
| Board | `board.elyx` `duoOuterBoard`, `duoOuterCard`, `duoInnerLandscapeBoard`, `duoInnerPortraitBoard` | Outer: Back, New Card pinned and Filter in the side bar. Inner: the iPad Board, two columns | "Back", "New Card", "Filter", "Board"; card: "Back", "More", "Stop", "Watch" |
| Settings | `settings.elyx` `duoOuterSettings`, `duoInnerLandscapeSettings`, `duoInnerPortraitSettings` | Outer: the iPhone list, Done only, horizontal bar. Inner: the iPad sheet in two columns | "Settings", "Done", then the list or "General", "Setup" |
| Key hints | `settings.elyx` `duoOuterKeyHintsSoftware`, `duoOuterKeyHintsHardware`, `ipadKeyHints…`, `iphoneKeyHints…` | Hints only with a hardware keyboard (`GCKeyboard.coalesced`), on every device | "Message", then the matches; the key line hidden |
| Book and tabletop | `fold.elyx` `duoBookChat`, `duoTabletopChat`, `duoBookWidgets`, `duoBookBoard`, `duoBookSheet` | Even halves either side of the fold; tabletop keeps the transcript above it and the approval and composer below; the Board pages by half; a sheet centers in the right half | Per frame caption; tabletop adds "Deny", "Allow Once", "Allow in This Chat", "Always Allow" |
| Inner sheet | `covers.elyx` `duoInnerSheet` | Centered form sheet; the side bar dims | "Close", "Connect" |
| Covers | `covers.elyx` Setup, camera, picture viewer and pass code, each `duoOuter…`, `duoOuterLandscape…`, `duoInner…`; AX5 in `covers-ax5.elyx` | Full-bleed background, controls in the safe area, side bar status only. Pass code gets the label "Pass code" (it is decorative today) | Setup: "Step 1 of 3", "Later", "Continue". Picture: "Close", "Picture 2 of 12", "Save to Photos", "Share". Pass: "Pass code", "Done" |
| Inspector | `covers.elyx` `duoInnerInspector`, `duoOuterInspectorSheet`, `duoInnerPortraitInspectorSheet`; `covers-ax5.elyx` `duoOuterInspectorSheetAx5` | Inner landscape: a trailing column, New Tab into More. Outer: a medium-detent sheet (large at AX5). Inner portrait: a centered form sheet | The tabs, the address, "Take Over", "Stop" |
| New Window, outer | `windows.elyx` `duoOuterNewWindow` | When the system cannot place a second window, show `memoryNotice` 12 pt above the composer for 4 s and announce it | "Open iPhone Duo to use a second window" |
| Opened in this window, outer | `windows.elyx` `duoOuterOpenedHere` | Not built: no iOS request carries content, so nothing reaches this notice (§4) | None |
| New Window, outer, AX5 | `windows-ax5.elyx` `duoOuterNewWindowAx5` | The notice wraps upward from above the taller composer (`duoOuterOpenedHereAx5` is not built, §4) | As outer |
| Two windows, inner | `windows.elyx` `duoInnerTwoWindows` | `openWindow(id: HermesApp.mainWindow)` as today; each half gets the iPhone stack and its own bar | Left: "Gateways", "Settings", "Filter", "Search", "New Chat". Right: "Back, 3 unread", "New Chat", "Routines", "More", "Model" |
| Talk, outer | `talk.elyx` `duoOuterTalk` | Full screen in the column left of the side bar; the side bar hides the app's items | "Minimise", "Hermes, 2:14", "Transcript", "Mute", "Audio: AirPods", "Type", "Captions, Off", "End call" |
| Talk, outer landscape | `talk.elyx` `duoOuterLandscapeTalk` | With `verticalSizeClass == .compact`, `TalkScreen` lays out an `HStack`: the compact 84 pt face in its own column, the words and controls beside it | As outer |
| Talk, outer, AX5 | `talk-ax5.elyx` `duoOuterTalkAx5`, `duoOuterLandscapeTalkAx5` | Compact face, no hint, two whole lines of the latest words, `CallButton` labels hidden with `.accessibilityShowsLargeContentViewer()` | As outer |
| Talk, inner portrait | `talk.elyx` `duoInnerPortraitTalk` | Full screen with the large face; no change to `TalkPresentation` | As outer |
| Talk, tabletop | `talk.elyx` `duoTabletopTalk` | Full screen, split at the fold as the chat is: the layout follows the fold's reserved region running across the window (`reservedRegions(kind: .division)`), never the hinge (call 8). The face at its compact 84 pt and the words above the fold, `CallControls` below it, 32 pt from the bottom; nothing crosses the fold. In book the panel sits in the right half, clear of the fold | As outer |
| Talk panel, inner landscape | `talk.elyx` `duoInnerLandscapeTalk` | `TalkPresentation` already picks the panel; `TalkPanel` top trailing, 24 pt from the bar, `CallControls(compact: true)` without Type | "Talking with Hermes, Listening", "Mute", "Audio: AirPods", "Captions, Off", "End call" |
| Talk, Split View half | `talk.elyx` `duoSplitTalk` | Full screen in the half, the iPhone layout | As outer |

## 4. New Window on the outer display

The question (HOLD-2342): the outer display holds one window, so what does New Window do there, and
what does the notice say?

The answer: New Window stays enabled on every display. On the outer display a plain request shows
the passing notice "Open iPhone Duo to use a second window" (`Memory.memoryNotice`, glyph
`rectangle.on.rectangle`) when the system refuses it. The design also has "Opened in this window"
for a request that carries content (Open in New Window on a chat, ⌘Return in Open Quickly, a
dropped chat), but no iOS request carries content, so that notice isn't built. The inner display
opens a second window. Launch, a notification, a link and a widget always reuse the
open window. The notice says "open" because Apple's Human Interface Guidelines do: "A hinge in the
center lets people open and close the device."

What the system does (seen on the iOS 27.1 simulator runtime, Xcode 27.2): the outer display grants
the request. New Window opens a second view of the app there and the system shows its "2 Views
Open" pill, so the notice never appears on the outer display; it shows only where the system
refuses (`WindowRouter.requestNewWindow`, whose fallback runs on the error handler alone). That
handler stays: the SDK documents a refusal (`UISceneErrorCode` `requestDenied`, and
`multipleScenesNotSupported` where the app can't have a second window), and nothing says
beforehand which a display will answer. The second view stays after the app quits until it is
closed or the app is reinstalled.

## 5. Notes on the design files

- `normalize`: `elyx normalize -w` on a `screens/duo` file falls back to syntax-only formatting
  because files it imports (`controls/symbols.elyx` and others) still carry legacy `@variant`
  marks. Those files were left alone. `elyx diagnostics` reports no errors in any duo file;
  `bars.elyx` and `bars-ax5.elyx` each carry 8 warnings for a Menlo Semibold style the font
  doesn't have.
- `flows/all-screens.elyx` lists every `screens/duo` frame, one row per file; the AX5 rows carry
  `@context(text-size="ax5")`, as the other largest-text rows there do. The file is too large to
  normalize or check whole: `normalize -w` ran 40 minutes without finishing, and diagnostics was
  stopped after 47. The new rows were checked on their own, with the same imports, in a copy of the
  project: no errors, and only the warnings their screens already carry plus the variant
  registration warning every `@context` row in the flow has. Splitting the flow is separate work.
- Renders are made per frame at scale 1, in light and dark, and the outer-display states also at
  AX5 and with Increase Contrast.

## 6. Design commits

| Part | What | Commits |
|---|---|---|
| 1 | Pose shells, side bars, the fold, the chat list and chat in every pose | `5cfe708`, `6c81e35`, `e72a0e7`, `bafe732`, `be84cb2`, `9fa3793`, `872647b`, `24e14dd`, `47279ce`, `f9d3116`, `f51a58d` |
| 2 | Bars, the Board and Settings | `685f142`, `a13bb9d`, `0d5c710`, `7b8ebef`, `4447cab`, `f574f63`, `ed86d6c` |
| 3 | Fold, sheets, covers and Inspector | `3c3aa24`, `d605786`, `15a8006`, `b58ecec`, `e5a77de`, `f543dfe` |
| 4 | New Window and Talk | `af44828`, `38a9afd`, `1a0e573`, `8a4e485`, `bbb8382`, `bf641fd`, `315d6b1` |

## 7. Testing on iPhone Duo

`UITests/IPhoneDuoUITests.swift` opens the chat list, a Bot's chat, Settings, the Add Gateway
sheet, New Window and Talk on the pose the simulator is in, and checks where the bars stand against
§1 and §2. It reads the pose from the window's size (outer 466 × 678 pt, inner 669 × 951, a Split
View half about 472 wide) and skips on any other device, so it can run in the whole UI test suite.

- **What it needs.** Xcode 27.2 and the iOS 27.1 or later simulator runtime, with the
  `iPhone Duo` device type. Make a simulator of your own (`xcrun simctl create "<name>"
  com.apple.CoreSimulator.SimDeviceType.iPhone-Duo com.apple.CoreSimulator.SimRuntime.iOS-27-1`),
  boot it by UDID and run the mock (`python3 -I Tools/mock-hermes/backend.py --port 19119
  --gateway-port 18642`; other ports go to `xcodebuild` as `HERMES_MOCK_GATEWAY=` and
  `HERMES_MOCK_BACKEND=`).
- **Running it.** Build once with `build-for-testing`, then run
  `-only-testing:HermesUITests/IPhoneDuoUITests` with `test-without-building` once per pose,
  `-parallel-testing-enabled NO`. Set `TEST_RUNNER_HERMES_DUO_HINGE=<closed|open|tabletop>` to the
  hinge `axe hinge read` gives. It names the screenshots the test attaches
  (`duo-<display>-<hinge>-<portrait|landscape>-<screen>`) and picks the checks: the window's size
  can't tell a partly folded inner display from a flat one, so a wrong name checks the wrong pose.
- **Reaching each pose.** Fold and turn the simulator from the shell before each run: `axe hinge
  set closed|open|tabletop --udid <UDID>` (or an angle, 0 to 180, checked with `axe hinge read`),
  then `axe rotate left|right --udid <UDID>`, which turns a quarter from where it stands. Turn it
  with the app open: the Home Screen stays upright, and the app keeps the turn when the test
  launches it again. Setting
  `XCUIDevice.shared.orientation` in a test doesn't turn the outer display in the simulator, so the
  test never turns the device itself. Closed gives the outer display, open the inner display, and
  partly folded gives tabletop upright and book turned. Never use Device Hub for a test run.
- **What it records instead of failing.** These results go into the test's log, with a screenshot,
  rather than failing it:
  - The outer display: New Window, which the system grants there (§4). The Add Gateway sheet's
    Cancel and Connect are checked in the side bar (call 7).
  - The inner display, either orientation: Settings, which call 4 wants in two columns but which
    comes out one list in the sheet; the test writes how many columns it found. New Window, which
    the iOS 27.1 runtime opens as a second full-screen view rather than Split View halves.
  - Tabletop: Talk, which §3 splits at the fold but which stays one full screen with the face
    across it; the test writes where the words, Mute and End call sit against the fold. A Bot's
    chat, whose transcript §3 keeps above the fold but which runs across it; the test writes its
    frame. The composer below the fold is checked.
  - The book: Settings, whose columns are written as on the inner display. The Add Gateway sheet
    and Settings are checked in the right half (§1).
  - A Split View half: the Add Gateway sheet, written as on the outer display. Arranging the two
    views side by side takes a drag that neither `axe` nor XCUITest makes reliably, so the halves
    are checked only when a run starts in Split View, arranged by hand on a device or by a person
    on the simulator.
- **A chat's title that never came.** A Bot's chat now and then opened without its title in the
  book, so the test waited out its 60 seconds. iOS 27 had shrunk the top bar away: it counted the
  chat opening at its newest message as a scroll down, and only a scroll up brings the bar back.
  The chat's bar now opts out (`keepsTopBarShown`, `docs/design-to-swiftui.md` §6).
- **The layout tests.** `UITests/DuoLayoutUITests.swift` checks Talk and the Inspector in a
  window wider than tall. On the iPhone Duo it takes the pose as the shell left it and never turns
  the device, so run it open or in the book. Talk is the panel beside the chat, and the Inspector
  is the column (§3) even beside the sidebar, with New Tab in its … menu. Talk's clips used to
  start a recording session, and the system's microphone alert covered the panel; with the clips
  the session now only plays (`docs/development.md`).
- **Second views linger.** A second view New Window opened stays after the app quits, and its pill
  covers later screenshots. Reinstall the app (`xcrun simctl uninstall`, then `install`) before a
  run that should start from one view.
- **Capturing each display.** `xcrun simctl io <UDID> screenshot` captures the inner display,
  which is black while the device is closed. For the outer display, list the displays with
  `xcrun simctl io <UDID> enumerate`, take the UUID of the one 1398 px wide, and pass it as
  `--display=<UUID>`. A capture can come back black for a few minutes after boot; wait and take it
  again. Check the window's size after every fold or turn before reading a screenshot.
- **Appearance and text size.** `axe settings set --udid <UDID> --appearance dark
  --text-size accessibility-extra-extra-extra-large --increase-contrast on` switches the simulator
  for a run; `axe describe-ui --udid <UDID>` lists the VoiceOver labels on the display in use.
