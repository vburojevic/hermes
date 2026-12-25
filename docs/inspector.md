# The Inspector

One panel for everything a chat can show beside it: a page Hermes opened, an artifact from its
reply, a file, the project tree, the git changes, a running process's output, Hermes's own screen,
the helpers, the plan and the sources. The person opens things with Open on cards in the
transcript or from the panel's + menu; Hermes can open things itself, read them and act in them.

This doc covers the layout on each device, what each tab shows and the Hermes calls behind it, how
Hermes uses the Preview, how a device reaches a dev server on the gateway machine, artifacts, and
what to check.

The state lives in `App/Model/Inspector/` (`InspectorModel`, one per chat, owned by its
`ConversationModel`; `PreviewController` and `PreviewEngine` for Preview tabs; `FileModels`,
`ChangesModel`, `ScreenController`), the views in `App/Views/Inspector/`, and the protocol pieces in
`Packages/HermesKit/Sources/HermesKit/Inspector/` (`PreviewBridge`, `PreviewTarget`,
`PreviewFileAccess`, `Artifacts`, `WorkspaceAPI`, `WorkspaceModels`, `RFBClient`). The mock is
`Tools/mock-hermes/inspector.py`; its chat triggers and mock-only endpoints are in
[development.md](development.md).

Most of it needs Bot Mode: Files, File, Changes, Screen and gateway files use the backend's REST
API and socket, processes and helpers report over that socket, and Hermes's Inspector tools only
exist for sessions on it. Artifacts, the plan, the sources and web pages the person opens work
without it.

Design component names: `inspectorTab` (+ `Selected`, `Agent`, `Pinned`), `inspectorBar`,
`urlBar`, `agentHighlight`, `agentDrivingBar`, `reachNote`, `artifactCard` (+ `Preview`, `Open`),
`artifactBar`, `changeRow` (+ `Selected`, `Added`, `Unstaged`), `shipBar`, `fileTreeRow` (+ `File`,
`Selected`), `processHeader`, `screenBar`, `openMenu`, `inspectorPill`; screens
`macInspectorPreview`, `macInspectorArtifact`, `macInspectorChanges`, `macInspectorFiles`,
`ipadInspectorScreen`, `ipadInspectorTerminal`, `chatInspectorPill`, `inspectorSheet`,
`inspectorChanges`, `inspectorUnreachable`, `inspectorOpen`.

The Inspector replaces two side panels designed earlier: the Team inspector is the **Team** tab
([helpers.md](helpers.md)), and on iPad and Mac, Checkpoints' Review of the latest turn opens the
**Changes** tab on This Turn. The Board's card inspector stays on the Board, since it isn't about
one chat.

Hermes names come from the Hermes Agent source: the tools `tools/preview_tool.py`
(`desktop_preview`), `drive_preview_tool.py`, `annotate_preview_tool.py`, `focus_pane_tool.py`,
`read_terminal_tool.py` and `read_window_tool.py`; `tui_gateway/contracts/events.py` (`preview.*`,
`pane.reveal`) and `contracts/server_requests.py`; `tui_gateway/server_requests.py` (the 4404
decline); `methods_prompt.py` (`preview.restart`); `methods_display.py`; and the REST routers
`hermes_cli/web_routers/files.py` (`/api/fs/*`), `git.py` (`/api/git/*`) and `display.py` (the Bot
Screen socket). Hermes Desktop has the same panel (`apps/desktop/src/app/chat/right-rail/`); the app
follows its behaviour where this doc is silent.

## 1. Look and layout

- **Made when it's needed.** A chat's Inspector is made the first time something opens in it (a
  card, a menu, the toolbar button, Hermes using it), or when the chat is shown and kept tabs from
  last time or the Bot pins some, so those come back on relaunch as before. Otherwise showing or
  switching chats makes none and reads and writes nothing; a chat whose saved tabs are all gone
  has its empty record removed rather than written again. A chat found without kept tabs
  remembers that until any chat writes its tabs, so the screen doesn't read the record on every
  pass. A reply's artifact cards come from the
  chat's replies, not the Inspector.

- **The panel body is content**, so it uses solid fills (`Theme.canvas`, `Theme.surface`), never
  glass. Only the tab strip, the iPhone pill, the floating controls (the driving bar, the Screen
  bar) and the iPhone sheet at medium height are glass.
  - The Screen bar floats over live video, so it is clear glass over a `media-dim` fade.
- **Mac** (`InspectorPresentation`, SwiftUI's `.inspector`):
  - The panel is inset 8 pt with radius 18 and a hairline. It opens about 600 pt wide and resizes
    from 380 pt to 60% of the window.
  - Opening it collapses the sidebar when the window is narrower than 1,400 pt, and so does an
    open panel moving beside the chat as the window crosses 840 pt or 1,400 pt; closing it brings
    the sidebar back (`RootView`, `WindowLayout.inspectorChanged`). A sidebar the person brings
    back beside it stays through a resize.
  - In a window under 840 pt it opens over the chat instead (`macNarrowInspector600`,
    `macNarrowInspector480`): the same panel, inset 8 pt under the toolbar, with radius 18, a
    hairline and a shadow. The chat stays where it is underneath and a sidebar beside it stays. One
    panel covers the chat at a time: the panel puts away a sidebar over the chat, and bringing the
    sidebar over the chat puts the panel away. Narrowing the window past 840 pt moves an open panel
    over the chat, and resizing never brings back the sidebar it collapsed: closing it does. The
    Inspector button, ⌥⌘I or Esc closes it; while it shows, Esc is its own, so an approval's Deny
    waits for the panel to go. VoiceOver moves into it as it opens.
  - In the Chat menu, Show Inspector (⌥⌘I) shows and hides it, Open Address… (⌘L) asks for an
    address and shows the panel, and Inspector Tabs (⌥⌘1–9) switches tabs. ⌘W closes the selected
    tab while the panel has focus, instead of the window.
  - A tab dragged out of the strip and dropped outside any window, or **Open in New Window** from
    the strip's … menu, gets its own window (`InspectorTabWindow`). Closing that window puts the tab
    back in the chat's Inspector.
- **iPad and the iPhone Duo's inner display** (`WindowLayout.inspectorPlacement`, decided by the
  window's size and size class, never the device or its orientation):
  - In a regular-width window wider than tall and at least 700 pt wide (landscape), the panel sits
    beside the chat, and the sidebar hides while it's open (the toolbar's sidebar button brings it
    back). On an iPad it's the Review Desk, with fixed widths and full screen (§1a); the Duo's inner
    display keeps the Mac's widths. The window's width decides, not the chat's: a chat
    beside the sidebar on the Duo's inner display is only 661 pt wide and still gets the column.
  - A column narrower than 585 pt (the Duo's inner display in landscape, where 60% of the window
    gives it 570 pt) moves + from the tab row into the strip's … menu as New Tab, which opens the
    same `openMenu` (`duoInnerInspector`). An iPad's column keeps its 600 pt and its +. The Mac
    keeps + where it is.
  - In any other regular-width window (portrait) it's a centered form sheet at full height
    (`duoInnerPortraitInspectorSheet`): the tab strip on top, the tab's content in its card, the
    chat dimmed behind it and no title bar. It's never a trailing sheet (`docs/design-to-swiftui.md`
    §5).
  - In a compact-width window (a Split View half) it uses the iPhone sheet.
- **iPhone** (and the Duo's outer display):
  - A sheet with two heights. Medium (`inspectorSheet`) keeps the end of the chat and the composer
    in view and usable behind it; the sheet is glass and the tab's content sits in a solid card.
    Large (`inspectorChanges`) is full height on the sheet's solid fill, with a title bar.
    At the accessibility text sizes it opens large (`duoOuterInspectorSheetAx5`), so the tabs and
    their content have room, and the height the person picks isn't kept.
  - `inspectorPill` above the composer shows the current tab, an ink dot while Hermes uses it, and
    "+N" for the others. Tapping it opens the sheet (the form sheet in a regular-width portrait
    window, which shows the pill too). It shows only while the chat has tabs and the
    sheet is closed. A Bot's Screen running on the gateway doesn't bring it up on its own (it may
    run for hours, Hermes not using it, and the pill would sit over every one of that Bot's chats);
    Open Screen in the Bot's ··· menu opens it (§2.6), and from then the Screen is a tab like any
    other.
  - When Hermes opens something, the sheet doesn't rise over the chat: the tab waits behind the
    pill. On the Mac and iPad landscape the panel opens.
- **Toolbar** (Mac, iPad): an Inspector button, ink-filled while the panel is open.
- **Tabs** (`inspectorTab`, `InspectorTabChip`): a kind glyph and a short title.
  - The selected tab shows ✕ (on the Mac, any tab under the pointer does).
  - **Ink dot:** Hermes opened the tab (`preview.open`) or acted in it and its turn is still
    running, or Hermes is driving it right now.
  - **Pin:** the tab stays across every chat on that gateway. Pin and unpin from the tab's context
    menu or the strip's … menu. The Pins tab (§2.10) belongs to its chat and has no Pin Tab.
  - A tab that changes while unseen (new terminal output, a file a turn changed, Changes after a
    turn) bolds its title until it's shown.
  - A Changes tab reads "Changes · 4" once it has looked.
- **+** opens `openMenu` (a popover on Mac and iPad) or `inspectorOpen` (a grid in the iPhone sheet,
  and in an empty Inspector anywhere): everything this chat can show, with live counts, and Open
  Address…. Only kinds with something behind them appear: Files and Changes when the chat has a
  working folder, Terminal when it has processes, Screen when the gateway's Bot Screen is running,
  Plan, Team and Sources when the chat has them. Opening the menu asks the gateway how many files
  are uncommitted and whether the screen runs.
- **Persistence:** a chat's tabs, its selected tab and the commit its latest turn started from are
  kept on the device under its stored session id; pinned tabs are kept per gateway. Which artifact
  version a tab shows and which artifacts may reach the network are kept only while the app runs.
- **Memory:** two minutes after a chat leaves the screen, its Preview tabs let go of their web views
  (one WebContent process each). The tabs stay, and a page loads again when it's next shown. Tabs in
  their own window keep theirs.

### 1a Review Desk (iPad)

The iPad's Inspector beside the chat is a review desk (design: `ipadReviewDeskLandscape`,
`ipadReviewDeskFullScreen`, `ipadReviewDeskPortraitCollapse`, `ipadReviewDeskAx5`). Its rules are
`ReviewDeskState`'s, in HermesKit, and `ReviewDeskViews.swift` draws it.

- **Widths** (`reviewDeskColumnControls`): a bar at the top of the column picks 50 / 50, Wide Desk
  or Expand. 50 / 50 gives the desk half the window and Wide Desk 58%, never under 380 pt, never
  over 60% of the window, and always leaving the chat 320 pt. The width is the preset's, not a drag.
  The keys for what can be done now sit under the pills, which stack at accessibility sizes, where
  they and the source card scroll in the column's top part.
- **Full screen:** Expand, or ⌃⌘F, covers the chat with the desk: Back to Turn N on the left, the
  tab's title, Dock Beside Chat on the right, the composer's draft as a chip ("Draft kept: …") and
  the keys at the bottom. The software keyboard goes away, since the composer is covered. Dock
  Beside Chat, or ⌃⌘F again, returns to the last docked width; Esc closes the Inspector. The chat
  stays mounted underneath, so its scroll place, draft and attachments stay where they were, and
  VoiceOver reads only the desk. Closing the Inspector or going to another chat forgets full
  screen, so the next open docks beside the chat.
- **Source turn** (`reviewDeskSourceAnchor`): while the desk shows a turn's Changes, a card above
  the tab names the reply they came from ("Turn 4 · Source of these changes", or "Source turn"
  while earlier messages aren't loaded) and holds the start of its answer. Back to Turn N, or ⌘[,
  scrolls the chat to that reply and flashes it, docking a full-screen desk first.
- **The tab's pane** (`reviewDeskDiffAndBoardPane`): the tab's content sits on an opaque `surface`
  card, never glass on glass, inside the desk's canvas. The tabs paint their own fill in that
  colour too (`inspectorPaneFill`), so the card shows from edge to edge.
- **Collapse:** in portrait, or a window under 700 pt, the desk becomes the form sheet of §1. The
  window's whole height decides, the keyboard's share included, so typing never docks it. A
  decision waiting in the chat (an approval or a question) shows once at the top of it
  (`reviewDeskSingleDecisionBanner`): "1 decision waits in the chat". Its card stays in the chat,
  the only place to answer it, so the banner never doubles it.
- **Calls:** the minimized call pill stays the chat's one pill. Docked, it spans the chat's
  column only, so the desk's controls stay clear. In full screen it moves onto the desk, above
  Back to Turn N and Dock Beside Chat, so it never covers them.
- **Keys:** ⌥⌘I shows and hides the Inspector (the Chat menu's), ⌃⌘F toggles full screen and ⌘[
  goes back to the source turn. On the Mac, ⌃⌘F stays the window's full screen.
- **Motion:** a new width lands at once while the picked button's colors fade, full screen fades in
  and out, and the sidebar springs away. Under Reduce Motion or Low Power Mode all of it changes at
  once.

## 2. What opens

| Tab | Opens from | Data |
|---|---|---|
| **Preview** (web page, localhost, gateway file: HTML, PDF, image) | `preview.open {url, label}` from Hermes; a page card in the reply (Hermes's `desktop_preview` open); Open Address… (⌘L) and the URL bar | The app's own `WKWebView` (`PreviewController`). Gateway files load through the `hermes-fs` scheme from `GET /api/fs/download` (§2.4). Links in replies open in the browser, not here |
| **Artifact** (HTML, SVG, code) | `artifactCard` in the reply | Found in the reply by the app (§4). Rendered offline in a sandboxed web view; Allow Network is a toggle per artifact |
| **File** | File pills (`fileRefChip`), Open on a diff card, the Files tree, Open File on a change, a file a reply names (a link to it, or a whole path in inline code: `GatewayFileLink`) | `GET /api/fs/read-text?path&profile` (`text`, `language`, `binary`, `truncated` over 512 KB). Save is `POST /api/fs/write-text {path, content}`, after reading the file again: if it changed on the gateway since it was opened, "Hermes changed this file" offers Reload or Keep Mine. A picture or video file, and Open on a media card ([widgets.md](widgets.md) §9), open as media instead: `GET /api/fs/download` for a picture, Range reads of `GET /api/files/stream` for a video (§2.8) |
| **Files** | + menu | `GET /api/fs/list?path&profile`, folders loaded as they open; the app also hides `node_modules`, `.git` and `.DS_Store`. Git letters from `GET /api/fs/git-root` and `GET /api/git/status` |
| **Changes** | Review on the latest file-changing turn's `turnCheckpoint` (iPad and Mac; elsewhere Review is its own sheet, [checkpoints.md](checkpoints.md)), Show in Changes on a diff card, + menu, `pane.reveal review` | `GET /api/git/review/list?path&scope&base` with scope `lastTurn` (This Turn), `branch` or `uncommitted`; `GET /api/git/review/diff?path&file&scope&base&staged`; `POST /api/git/review/stage` / `unstage {path, file}`; `commit {path, message, push}`; `create-pr {path}`. `GET /api/git/review/ship-info` finds the branch's open pull request; `GET /api/git/gh-auth` says whether Create Pull Request can work (§2.5) |
| **Changed Files** | A turn's Changes row in the chat, on the Mac and iPad landscape (iPhone and iPad portrait open the Changes sheet instead, [chat.md](chat.md) §2), + menu (the latest turn's) | None: the turn's own edits (`TurnChanges`), so it works without Bot Mode (§2.7) |
| **Terminal** | A process step or the composer's process chip, + menu, `pane.reveal terminal`, ⌥⌘P | One tab for the chat's processes: running first with Stop, then Finished with Clear; a process's page with all its output ([background-processes.md](background-processes.md) §6). Live output from `agent.terminal.output {process_id, chunk}`; `process.list {session_id}` when the tab shows. Stop is `process.kill {session_id, process_id}` |
| **Screen** (the Bot Screen) | + menu, Open Screen in a Bot's ··· menu, `pane.reveal screen` | `display.status`, `display.observe` → a single-use ticket → `WS /api/display/ws?display_ticket=`; `display.start` (§2.6) |
| **Team** | `teamCard`, + menu | As in [helpers.md](helpers.md): the team, or one helper's transcript |
| **Plan** | + menu | The latest plan (`todo.updated`), the running turn's first |
| **Sources** | + menu | The latest turn's search results (no gateway call) |
| **Pins** | + menu ("2 in this chat"), Open Pins on iPhone's `pinStrip` | The widgets pinned to this chat, read from the gateway's widget store (no extra call; §2.10, [widgets.md](widgets.md) §4.1) |

Paths are the gateway machine's. A file path from a pill that isn't absolute is resolved against
the chat's working folder: the live session's `cwd`, else its project's folder, else the gateway's
default folder. A Bot's files are read through its profile (`?profile=`).

A file a reply names opens only here, in that chat's File tab, read through the gateway: never
through the system or another app, since the reply may quote a page or email Hermes read. The
gateway refuses `.env` files, credential stores (`auth.json`, `config.yaml`, `credentials`…) and
anything under `mcp-tokens/` or `pairing/` (`hermes_cli/web_routers/files.py`), and the tab says
so: "Couldn't open this file", "Hermes keeps this file private.", and to open it on the gateway's
computer instead, with no Try Again. A file that's gone, too big or not text, a folder in Files
that didn't list and a failed Save each say why in a card the same way, with Try Again where trying
again can help ([errors.md](errors.md) §10.3).

Not built yet: Revert in Changes (`POST /api/git/review/revert`), and opening links from replies in
the Preview (⌥-click on the Mac).

### 2.1 Hermes using the Inspector

Hermes's `desktop_ui` toolset exists only for sessions whose platform is `desktop`. The gateway
takes the client's `source` as given (`tui_gateway/methods_session.py`) and folds the toolset in for
desktop sessions (`toolsets.py`), so chats start (`session.create`) and resume (`session.resume`)
with `source: "desktop"` (`PreviewBridge.sessionSource`). Bot Chats keep the source their session
already has.

The tools reach the app as events, and as server requests on the backend socket that the app
answers with `{value: "<json text>"}` (the gateway's `ValueResult`):

| Tool | Reaches the app as | What the app does |
|---|---|---|
| `desktop_preview` `open` / `close` | `preview.open {url, label}`, `preview.close {url}` events | Opens or focuses a Preview tab with the ink dot; closes that tab, or every Preview tab for `url: ""` |
| `desktop_preview` `read` | `preview.read {start, count}` request | `{kind, url, title, text, start, end, total_chars}`: the page's visible text, paged by character (`count` defaults to 8,000, at most 20,000). `kind` is `file` for a gateway file, else `browser`. A page that hasn't loaded answers empty text with a `note` |
| `drive_preview` | `preview.act {action, ref, selector, text, key, submit, full, to, amount, max, allow_shortcut}` | Acts in the page (§2.2) |
| `annotate_preview` | `preview.act` with `action` `pin`, `hold` or `unpin` | Not built yet: answered `{success: false, error: "Unknown action."}` |
| `read_terminal` | `terminal.read {start, count}` | `{total_lines, start, end, viewport_rows, cursor_row, text}` for the process the Terminal's page shows, else the newest running one (40-line window) |
| `close_terminal` | `terminal.close {process_id}` event | Not an exit: the process keeps running. A page showing that process goes back to the list |
| `read_window_below` | `window.read` | Mac: the app, title and bounds of the window behind Hermes's (never pixels; titles need Screen Recording permission). iPhone and iPad answer an error: one app shows at a time |
| `focus_pane` | `pane.reveal {pane}` event | `files`, `terminal` and `review` (Changes) open that tab; `chat` and `sessions` do nothing |
| `preview.restart` (a gateway method, §3) | `preview.restart.progress`, `preview.restart.complete` events | Localhost Preview tabs load again on `complete` |

The app answers a request only while that chat's Inspector is on screen (the panel is open, or on
iPhone the sheet is). Otherwise it declines with error 4404 ("This chat's Inspector isn't on screen
in the Hermes app.", `server_requests.NOT_SHOWN_CODE`), so the gateway stops waiting at once; a
request for a session no chat in the app shows is declined with 4404 too. Hermes Desktop's other
GUI requests (`tour`) are declined as unsupported. `preview.read` and `preview.act` work on the tab
Hermes means: the selected Preview tab, else the newest one Hermes opened, else any. That tab comes
to the front first (a web view that isn't on screen stops running the page's scripts).

### 2.2 While Hermes drives the Preview

- Every Preview page runs `PreviewEngine`, an in-page script whose shapes follow Hermes Desktop's
  `lib/preview-act/types.ts`. `elements` lists up to 120 things that can be clicked or typed into
  under legible refs (`btn-join-the-beta`, `inp-email`) and answers later looks with a delta. An
  action resolves a ref or a CSS selector, acts, waits 220 ms and answers with a fresh look. Back,
  Forward and Reload are the web view's own. A page call that takes longer than 8 s answers that
  it may not have acted.
- A printable key pressed on the page itself is refused unless `allow_shortcut` is set: it would be
  a shortcut.
- The tab has the ink dot.
- `agentHighlight` rings the element for 0.6 s before a click, hover, type or key press, labelled
  "✦ Hermes · click" in ink.
- `agentDrivingBar` floats at the bottom while Hermes acts and for 8 s after its last action: the
  plan's current item (or "Hermes is using this page"), the action and step ("Clicking “Join the
  beta” · step 3 of 5"), Take Over (Hermes's actions are refused; the page stays) and Stop
  (interrupts the turn).
- A touch or key press of the person's own in that page (the page reports only trusted events)
  takes over too: "You're in control" with Hand Back. While the person is in control, `preview.act`
  answers that the person took over and nothing was done. The turn ending clears it.

### 2.3 Auto-refresh

When a `tool.complete` carries an `inline_diff`, localhost Preview tabs that have loaded reload (as
Hermes Desktop does), File tabs the person isn't editing read the file again, Changes tabs and the
Files tree refresh, and the tabs that changed bold until seen. A person's own save refreshes Files
and Changes.

### 2.4 Gateway files in the Preview

A path (`/…`, `~/…` or `file://…`) opens as `hermes-fs://gateway/<path>` (`GatewayFileScheme`). The
app's scheme handler loads each request through the gateway (below), so an HTML file's relative
images, scripts and styles resolve too; PDFs and images show as they would in a browser.

A page reads only from the folders of the files opened in its tab and what's below them, never a
hidden file or folder below them and never a path that steps up (`.` or `..`): `PreviewFileAccess`.
Anything else fails with a permission error, so a page's script can't fetch `~/.ssh` or another
project's files and send them away. The gateway follows symlinks, so the path's text isn't
trusted alone: each request first goes to `GET /api/fs/read-text`, whose `path` is where the file
really is, and that must lie inside where the opened file really is, with nothing hidden below it.
A link in the folder (`keys -> ../../.ssh`) therefore fails like any other path outside it. A text
file up to 512 KB is served from that answer; anything bigger or binary is then downloaded from
the resolved path. A file at the top of the disk (`/index.html`) doesn't open: its folder would be
the whole disk.

The address bar's Share shares a gateway file as itself, with Save a Copy beside it (§2.8); a
web page is shared as its address.

### 2.5 Shipping from Changes

- **This Turn** diffs from the commit HEAD pointed at when the chat's latest turn started (recorded
  with `GET /api/git/review/rev-parse?ref=HEAD`). With no turn since the app opened the chat, it
  shows what's uncommitted. A chat whose Inspector hasn't opened keeps the base in its saved
  tabs, so a turn starting doesn't set up the Inspector, and a record holding only the base
  doesn't count as kept tabs when the chat is shown.
- Each row has a stage box, the status letter (A added or untracked, M, D, R, U conflicted), the
  path and the lines added and removed. Selecting a row shows its diff.
- `shipBar`: the commit message (a subject and a description), the branch ("feature/beta-page →
  main · 3 of 4 files staged"), and **Draft with Hermes**, which asks `llm.oneshot {template:
  "commit_message", variables: {diff, recent_commits, avoid}, session_id}` with the diff and recent
  subjects from `GET /api/git/review/commit-context`. Drafting is asked for, never automatic.
- **Commit and Push** commits what's staged with the message and pushes. **Create Pull Request**
  commits what's staged when there's a message, then `create-pr` (push and `gh pr create --fill`)
  and opens the pull request; when the branch has one already, the button is **Open Pull
  Request**.
- When `gh` is missing or signed out on the gateway, the bar says "Install the GitHub CLI (gh) on
  Studio Mac…" or "Sign in to GitHub on Studio Mac" (the gateway's name) and Create Pull Request is
  off.
- A failed step shows a card above the bar ("Couldn't commit and push", "Couldn't stage
  index.html", "Couldn't draft the message") with git's or gh's words and Copy Details. A list or a
  diff that didn't load says so with Try Again, never as "no changes" ([errors.md](errors.md)
  §10.3).

### 2.6 The Bot Screen

- **Open Screen** in a Bot's ··· menu (the chat toolbar's More, on every device) opens the Screen
  tab whether or not the chat has tabs, as Hermes Desktop's roster menu does. It shows wherever
  `display.status` says the host can have one (`supported`: a Linux gateway), running or not
  (`BotScreenStatus.offersOpenScreen`); macOS and Windows hosts have no Bot Screen, and Hermes
  offers none there. The chat asks `display.status` once it has been on screen for a second with
  Bot Mode up (passing through chats asks nothing) and keeps the answer itself, so asking makes
  no Inspector; it asks again when the gateway broadcasts `display.status` (a screen started or
  stopped outside the app).
- **Not running:** the tab shows the Screen's setup in place of the video ([setup.md](setup.md)
  §4.21): stopped, Start Screen (`display.start {profile}`, which answers the new status, then the
  tab connects); without TigerVNC and Xfce, the install line Hermes reports (`install_command`),
  with Check Again; a `blocker` (too little memory, a sandbox image without the desktop) in
  Hermes's words. A refused start shows "The screen didn't start" with Hermes's reason there. The socket closing with 4001 brings
  the same setup back.
- `display.status {profile}` says whether the gateway can run Hermes's own desktop and whether it
  runs, and who holds the lease (`holder: agent | human`, `viewer_hash`).
- `display.observe` gives a ticket, a `viewer_id` and the socket path. The socket carries raw RFB
  3.8 (VNC) with security type None, since the ticket already authenticated the viewer; the app
  asks for Raw, CopyRect and DesktopSize (`RFBClient`) and draws the framebuffer itself.
- **Take Control** is `display.lease.acquire {viewer_id, reason}`, **Hand Back**
  `display.lease.release {viewer_id}`. `display.lease`, broadcast to every client, moves the
  controls on every device ("Live · Someone else is in control"). Taps, drags and keys reach the
  screen only while this device holds the lease. A Take Control or Hand Back that fails says
  "Couldn't take control" or "Couldn't hand it back" with the cause.
- **Keys** during Take Control (`ScreenKeyInput`, `ScreenKeyboard`): Take Control and a tap on the
  screen bring up the keyboard. What's typed goes to the screen as X11 keysyms, each pressed and
  released (RFB KeyEvent): text as typed, Backspace as BackSpace (also with nothing typed yet, so
  it deletes what's on the screen), Return, Tab, Escape, Delete, the arrows, Home, End, Page Up and
  Down and F1–F12 where the keyboard has them, and ⌃ with a letter as Control and the letter.
  Shift, ⌃ and ⌥ wrap the keys that aren't text. On iPad a held hardware key stays down on the
  screen until it comes up, so the screen repeats it; on the Mac each repeat is sent. ⌘ shortcuts stay the app's. Nothing is corrected
  on the way: no autocorrect, capitals, smart quotes or dashes, or predictions.
- Close codes: 4000 someone else took control, 4001 the desktop stopped, 4401 the ticket expired
  (the app asks for another once), 4403 viewing isn't allowed from here. Each closed state is a
  card with what happened and Reconnect; 4403 has no Reconnect and gives the fix instead (run
  `hermes serve --host 0.0.0.0`, or allow this device's address). A socket that didn't open says
  "Couldn't show the screen" with the cause. The socket closes when the tab leaves the screen.

### 2.7 Changed Files

What one turn did to files, read from the chat itself ([chat.md](chat.md) §2, "File changes"):
the same files and diffs as the Changes sheet on iPhone, laid out for the panel. It is one tab
(`turnChanges`, `TurnChangesTabView`); a turn's Changes row points it at that turn and the + menu
at the latest one. Unlike **Changes** it needs no git and no Bot Mode, and it shows what Hermes's
edits did, not what's uncommitted.

- The turn's summary on top ("Changed 4 files · +115 −7"; "Hermes is still working" while the
  turn runs, still words), then its files, each once (about five rows show, then the list
  scrolls), then the selected file: its name, Wrap Lines and Open, its notes (failed edits, sent
  in part, written whole, edits shown one by one) and its diff, numbered and highlighted.
- A running turn's files and counts follow its edits as they land.
- Between the summary and the files, the turn's links: its Board card and checkpoint, checked by id
  ([checkpoints.md](checkpoints.md) §2.1). At accessibility sizes they scroll with the files.
- **Mac:** ↑ and ↓ move between files once the list has focus (a click on a file gives it), Esc
  gives the composer keyboard focus (in its own window, docks the tab back, §2.10), and the tab
  is in Inspector Tabs (⌥⌘1–9) like any other.
- Open opens the file in a File tab, read through the gateway; a deleted file has no Open.

### 2.8 Pictures and videos in the File tab

A picture (JPEG, PNG, GIF, HEIC, WebP, TIFF) or a video (MP4, MOV) opens in its File tab as media
(`inspectorPicture`, `inspectorVideo`), never as "This file isn't text". It opens from anywhere a
File tab does, and from a media card's Open action (`references.openWidgetFile`).

- The path on top, as for any file; the picture fitted in the middle with rounded corners, or
  the video's first frame with a play button and its length in a corner; a footer that says
  what it is once it has answered: "JPEG · 4,032 × 3,024 · 3.1 MB", "MPEG-4 video · 1,280 × 720
  · 0:12 · 2.4 MB".
- A pinch or a double tap zooms the picture, and it pans once zoomed; VoiceOver has a Zoom
  action. Play starts the video in the system player, with its own controls from then on.
- The tab's glyph is a photo or a film instead of the page.
- A picture is read whole through `GET /api/fs/download?path&profile` (`downloadPicture`): a
  `HEAD` first for its size, then the bytes. A video plays through the same loader as the
  viewer's ([widgets.md](widgets.md) §9.3): Range reads of `GET /api/files/stream?path&profile`,
  a megabyte at a time, with the key in headers. Both go through the chat's Bot profile.
- Nothing is written to disk: the picture and the video's reads are let go when the tab closes,
  and read again when it opens.
- Share and Save a Copy sit beside the path (`FileSaveShare`). Share is the system sheet with the
  file under its own name; Save a Copy asks where to put it (Files on iPhone and iPad, a save
  panel on the Mac). A picture shares the bytes the tab already holds; a video is read whole
  only when Share or Save is chosen, up to the same 50 MB, through `downloadPicture`. Both are
  held in memory on the way, never written to a temporary file, and a read that fails says why
  in an alert in the File tab's words ([errors.md](errors.md) §10.3).
- The states are the viewer's ([widgets.md](widgets.md) §9.2), in the same card: gone, too big
  (a picture over 50 MB; videos have no cap), not allowed (a file the gateway keeps private),
  couldn't load or play with Try Again, and Bot Mode isn't linked with its fix.

### 2.9 Documents in the File tab

A PDF, a Word, Excel or PowerPoint file (`docx`, `doc`, `xlsx`, `xls`, `pptx`, `ppt`), rich text
(`rtf`) or a Pages, Numbers or Keynote file opens in its File tab in Quick Look, never as "This
file isn't text" (`DocumentFileType`, `FileDocumentView`). It opens from anywhere a File tab does,
a link to a file a reply sends included ([chat.md](chat.md) §2).

- The path on top with Share and Save a Copy (§2.8), the document in the middle as Quick Look
  draws it (`QLPreviewController` on iPhone and iPad, `QLPreviewView` on the Mac), and a footer
  that says what it is: "Word document · 84 KB".
- It's read whole through `GET /api/fs/download?path&profile` (`downloadPicture`, a `HEAD` for
  its size first), up to 50 MB, through the chat's Bot profile.
- Quick Look draws only files on disk, so the document gets one copy in the app's caches
  (`Caches/QuickLook/<id>/<name>`, readable on iPhone and iPad only while the device is
  unlocked), deleted when the tab closes. Copies a crash left behind are swept at the first
  document the app opens after a launch.
- An OpenDocument file (`odt`, `ods`, `odp`), which Quick Look doesn't draw, says "This document
  can't be shown here" and offers Share and Save a Copy, which read it only then. Nothing is
  written to the caches for it.
- The states are the File tab's: loading, gone, too big ("This file is too big to open here"),
  not allowed (a file the gateway keeps private), and couldn't load with Try Again
  ([errors.md](errors.md) §10.3).

### 2.10 Results on the Mac

On the Mac a result tab (Changed Files, a File tab, a Preview) is reached, moved and left from the
keyboard, and a tab in its own window remembers where it came from. Each window keeps its own
state, so the commands below act on the window in front only (`ResultWindows`, `MacResultWindows`).

| Command | Keys | Does |
|---|---|---|
| Open Quickly… | ⌘K | Search, with Actions & Results on top while a result has focus |
| Open Result | ⇧⌘O | Shows the focused result's tab in the Inspector and gives it focus |
| Return to Source | ⌘[ | Shows the turn the result came from in its chat window |
| Detach Result Tab to New Window | ⌥⌘W | Moves the tab into its own window |
| Copy Gateway Path | ⌥⌘C | Copies the result's file path on the gateway |
| Close Tab | ⌘W | In a tab's own window, docks it back; in the panel, closes the tab |
| Close | Esc | Closes ⌘K first; in a tab's own window, docks it back |

- The Chat menu lists Open Result, Return to Source, Detach Result Tab to New Window and Copy
  Gateway Path, each turned off when the window in front has no result for it. ⌘K, ⌘1/2, ⌥⌘I,
  ⌘L, ⌥⌘1–9, ⌘F, ⇧⌘B and ⌥⌘Z keep what they did.
- **Focus** (`macFocusedResultWithContextMenu`): the Inspector panel with keyboard focus draws a
  focus ring and a line along its bottom, "Keyboard focus · Source: <chat> · Turn N · Press ⌘[
  to return or Esc to give the composer focus". A tab's context menu starts with Return to Source
  (Turn N), Open in New Window, Copy Gateway Path and Close Tab & Restore Focus, with their keys,
  then Pin Tab; Close Tab & Restore Focus is its only close item.
- **⌘K** (`macQuickOpenResultsPalette`): while a result in this window has focus, the palette
  starts with Actions & Results, "Scoped to Window N · <chat>": Open Result with the tab and turn
  and its gateway path, Return to Source with the turn and window, and Detach Result Tab to New
  Window. Typing filters them with the rest; ↑ and ↓ select and Return runs one. Esc closes the
  palette before anything else.
- **A tab in its own window** (`macDetachedTabWindow`): a header names where it came from
  ("From: Release notes · Turn 3"), with the window and the gateway under it, and Return to
  Source ⌘[. Esc and ⌘W dock the tab back in its chat and give that window's composer keyboard
  focus, as its footer says. Return to Source brings the chat window in front, shows the turn
  and leaves the tab where it is.
- **Stale source** (`macStaleSourceBanner`): once the chat window the tab came from closes, the
  header says "Source chat window was closed", that the chat is still on the gateway, and offers
  Reopen Turn N, which opens the chat in a new window and shows the turn. The tab keeps working.
- **Talk** (`macCallPanelFocusGuard`): the Talk panel takes clicks without taking keyboard focus;
  focus goes back to the window it was in once the click is done, so typing carries on there.
- Under Reduce Motion or Low Power Mode, Esc, ⌘[ and ⌘W move keyboard focus and show the turn at
  once: no scroll, and the turn's mark comes and goes without fading. Otherwise the chat scrolls to
  the turn as it does for any jump. With the chat open in two windows, only the one the command
  names moves.
- In a narrow window the header, the banner and the palette's section titles wrap their trailing
  button or scope under the text instead of clipping it. Mac text doesn't follow Dynamic Type.

### 2.11 Pins

The Pins tab ("Pins · 2") holds the widgets pinned to this chat ([widgets.md](widgets.md) §4.1).
It is the chat's own: it never becomes a workspace pin, and a widget pinned in one chat never
shows in another. On iPad landscape and the Mac it docks beside the chat like any tab; on iPhone
it opens in the sheet at medium height, from Open Pins or a chip on `pinStrip`.

- A line on top says what it is: "Chat-scoped live references · Never copied to workspace pins".
- **`pinInspectorCard`** for a pin that checks out: its title with a Live or Updated (rev 2)
  badge, its value as it reads now (the widget's summary and subtitle), "Source: Turn 4 · Saved
  09:14 (rev 1) · Last checked 14:20 (rev 2)" (or Unchanged), then Jump to Source and Unpin. At
  the accessibility sizes the badge wraps under the title and the buttons stack full width.
- **`pinUnavailableStates`** for one that doesn't: Offline ("Can't verify latest revision", the
  last check time, Retry), Private (Open goes to its card in the chat), Missing, Expired and
  Access removed (Unpin). Offline and Expired are cautions; the others are neutral. At the
  accessibility sizes the button goes below the words, full width. A pin whose widget isn't read
  yet shows a skeleton row while it loads.
- Cards and rows are opaque (the surface color with a hairline edge, the value box on the canvas
  color), so the chat never shows through a glass Inspector.
- **Jump to Source** goes to the exact turn in this chat and outlines it
  ([widgets.md](widgets.md) §4.1). Beside the chat the Inspector stays open; on iPhone the sheet
  closes so the reply shows.
- On the Mac a focused card takes ↩ (Jump to Source) and ⌘⌫ (Unpin). Esc clears the outline
  wherever focus is, unless an approval or a panel over the chat takes it first; with no outline,
  Esc goes on to the Inspector. A hint line at the bottom says so: "↩ Jump to Source
  · ⌥⌘I Inspector · ⌘⌫ Unpin · Esc Clear highlight".
- With Reduce Motion the list changes in one step.

## 3. Reaching localhost

`preview.open localhost:5173` means the gateway machine's localhost (`localhost`, `127.0.0.1`,
`0.0.0.0`, `::1` and `*.localhost`; `PreviewTarget`). The gateway has no proxy for it.

- **When the gateway runs on this machine** (a Mac running Hermes, or a loopback gateway): loads it
  directly. A Mac recognises itself by host name, Bonjour name, interface address, or a tailnet
  name that starts with the machine's name (`ThisMachine`). It reads them from the system without
  a network lookup, so a slow DNS never holds the Preview up.
- **Another device:** rewrites the host to the backend's host (usually its tailnet name) and tries
  once. The URL bar still says `localhost:5173`, with "on Studio Mac" when there's room.
  - If the connection is refused, the tab shows `reachNote`: "localhost:5173 is on Studio Mac", and
    why. Any other failure (offline, a timeout, a name that can't be found) shows "This page didn't
    load" with its own cause (`docs/errors.md` §5).
  - **Ask Hermes to Share It on the Tailnet** calls `preview.restart {session_id, url, cwd,
    context}`, which starts Hermes's hidden restart agent on the gateway; the context asks it to
    restart the server on the same port listening on all interfaces and to open no tunnels or other
    ports. `preview.restart.complete` reloads the page. If the call fails (an older gateway), the
    same request goes to Hermes as a chat message, and the tab says "Couldn't restart the preview,
    so Hermes was asked to".
  - **Show a Screenshot Instead** asks Hermes in the chat for a screenshot with its browser tool.
  - **Try Again** reloads.
- Nothing opens a port or a tunnel without being asked.

### 3.1 Pages on this device's network

A web page Hermes opens on this device's own network (a private or link-local address, Tailscale's
100.64.0.0/10, `.local`, `.lan`, `.home.arpa`, `.internal`, `.ts.net` or a single-label name like
`nas`) doesn't load by itself: the tab asks "Open a page on your network?" with **Open <host>**
(`Reach.asks`). An address counts only when the whole host is one (`10.0.0.1.example.com` is a
name), IPv4 written as IPv6 (`::ffff:192.168.1.1`) and `0.0.0.0` count as local, and any other
name is looked up first (`HostAddresses.resolvesLocal`), since a public name (`192-168-1-1.nip.io`)
can point into this network. The gateway's own host is exempt, and an address the person typed in
the URL bar counts as their say-so. Answers last for that tab while the app runs. The check runs
when the tab loads an address (Hermes's `preview.open`, the URL bar, Try Again) and again for every
link, redirect or script navigation inside the page; a frame inside the page that would reach this
network doesn't load at all. A name that changes its answer between the lookup and the load (DNS
rebinding) isn't caught.

### 3.2 Web views

- Web pages load only over http and https (`WebLink.isWeb`); a bare domain gets https, a bare
  localhost address http.
- Each gateway's Preview pages keep their own cookies and storage
  (`WKWebsiteDataStore(forIdentifier:)` with the gateway's id): one gateway's pages never see
  another's. Removing the gateway closes its pages at once and deletes the store at the app's next
  launch, never while a page uses it (`RetiredWebStores`, `docs/connecting-and-voice.md` §7): WebKit
  crashes when a store is deleted under a web view that still uses it.
- Safari's Web Inspector can attach to Preview pages only in Debug builds.
- A chat that leaves memory (`docs/chat.md` §3c) takes its Inspector with it: its Previews, the
  browser, the Terminal's watch and the Bot Screen's connection close, and a closed tab lets go of
  what it held, a Files tab's project tree included (`InspectorTreeRoots`). A web view that leaves
  the screen for good stops its page and removes its script handlers.
- Open in Browser (the URL bar's Safari button) is offered for http and https pages.

## 4. Artifacts

- **Detection** (`ArtifactDetector`, ported from Hermes Desktop's `lib/artifact-detect.ts` so both
  apps agree): a fenced block in a finished reply is an artifact when it is
  - `html` (or `htm`, `xhtml`): a full document of at least 160 characters, or a fragment with a tag
    of at least 1,200;
  - `svg` of at least 2,000 characters with an `<svg>` element;
  - code of 48 lines or 3,000 characters or more that doesn't read as prose. Untagged fences and
    fences tagged as text, Markdown, logs, output, diffs, patches or Mermaid never are.
- In the transcript the finished reply loses the fence and gets an `artifactCard` instead ("HTML ·
  version 3 · updated just now", Open, or Showing while it's the selected tab). Pages Hermes opened
  during the turn get a card of the same shape.
- **Title and versions:** the title comes from `<title>` or `<h1>`, a file name in a first-line
  comment (`// app.py`), or a named declaration. The same kind, language and title in a later reply
  of the chat, with new content, is a new version. The gateway has no artifact store: versions are
  found again from the transcript.
- **Header** (`artifactBar`): the version stepper, Preview / Code (HTML and SVG), Allow Network (HTML
  Preview), Copy, and Save to the Project…, which asks for a path on the gateway, suggested from the
  working folder and the title (`pricing-card.html`), and writes it with `POST /api/fs/write-text`.
  Share and Save a Copy (§2.8) share or save the version shown as a file on this device, named
  from its title. On a phone the actions fold into a … menu, with Share in it.
- **Rendering** (`SandboxedArtifactView`): a web view with no cookies or storage of its own. The
  artifact loads with `loadSimulatedRequest` from `https://artifact.hermes.invalid/`, a name that
  never resolves. With the network off (the default), the response carries a
  `Content-Security-Policy` header that allows only inline code and `data:`/`blob:` resources:
  `default-src 'none'; img-src data: blob:; media-src data: blob:; style-src 'unsafe-inline' data:;
  script-src 'unsafe-inline'; font-src data:; frame-src data: blob: about:; form-action 'none'`.
  As a header it covers the page from its first byte, wherever the page's own head sits.
- Only the artifact's own first load is allowed in the main frame (plus jumps within the page), so a
  script or a meta refresh can't take the view elsewhere. A link the person taps to a web page opens
  in the browser. Allow Network reloads the artifact without the policy, for that artifact while
  the app runs.
- SVG renders centred on an empty page. A viewport tag is added when the HTML has none.
- **Code view** (`CodeTextView`, also the File tab's editor): monospaced, with line numbers and
  Xcode's colours (`syntax.*`), lines never wrapping, text selection and the system find bar (⌘F).
  It follows Dynamic Type on iPhone and iPad. In a File tab, lines changed since opening are tinted
  and the status line says "TypeScript · line 8 · you changed 1 line · Hermes sees your edit next
  turn"; a file over 512 KB opens its first 512 KB read only.

## 5. Accessibility

- The tab strip ("Inspector tabs") holds one button per tab, read as "localhost:5173, Hermes is
  using this, tab 1 of 4", with Close and Pin actions.
- The driving bar updates frequently and announces each new step.
- Code and terminal text support text selection; code follows Dynamic Type on iPhone and iPad.
- The Screen view reads "Hermes's screen, live", and Take Control / Hand Back is its own button.
- The URL bar reads as one "Address" button until it's being edited.
- A picture in the File tab reads as its file name, an image; a video's player reads as its file
  name with the system player's own controls. The footer reads as text.
- Share and Save a Copy are buttons with their names; a document in Quick Look reads as its file
  name, with Quick Look's own reading of what's in it.
- The pill reads "Inspector, localhost:5173, Hermes is using this, 2 more tabs", hint "Opens the
  Inspector".
- The Review Desk's width bar reads as "Inspector width", its pills as buttons with the selected
  one marked; Expand reads "Expand to full screen". Full screen is modal: VoiceOver lands on its
  bar, never reaches the chat under it (its composer and banners included), and the escape
  gesture closes it. The decision banner reads as one line (§1a).
- On the Mac, a tab window's header reads as one element ("From: Release notes · Turn 3, Window
  1 · Home") with Return to Source as its own button; the stale banner reads as one element with
  Reopen Turn N after it. The panel's focus line reads its source and keys once.

## 6. Acceptance checks

- `preview.open` from Hermes opens or focuses a Preview tab with the ink dot (behind the pill on
  iPhone); `preview.close` closes it.
- `preview.read` and `preview.act` answer while the Inspector is on screen and decline with 4404
  when it isn't. Hermes can fill and submit the beta sign-up form in the mock's Preview.
- A person's touch in the page while Hermes drives shows "You're in control", and Hermes's next
  action is refused until Hand Back.
- A localhost page from another device rewrites to the gateway's host, or shows `reachNote`; Ask
  Hermes to Share It reloads the page after `preview.restart.complete`.
- A page on this device's network asks before loading; a typed address doesn't.
- A gateway HTML file loads its relative assets, and its script can't read a hidden folder or a
  sibling project.
- An HTML artifact in a reply shows a card; opening it renders it with no network; a later version
  adds to the stepper.
- Editing and saving a file writes it, and a change made on the gateway meanwhile is caught.
- In the mock, `photos/home-hero.png` opens as a picture with its footer and
  `media/walkthrough.mp4` plays from the Files tree; `photos/print-scan.png` says it's too big.
  Open on a "widget media" card opens the same tabs; from "widget media refused", the private
  video says Hermes doesn't share it and the missing one that it's gone. Without Bot Mode the tab
  says Bot Mode isn't linked.
- In the mock's "attachments" chat, `out/brief.pdf` and `out/launch-plan.docx` open in Quick Look
  with their footers, `out/notes.odt` offers Share and Save a Copy, and closing the tab deletes
  the cached copy. Share and Save a Copy in a picture's, a video's, a Preview's and an artifact's
  header hand the file to the system sheet or a save panel.
- Changes stages files, commits with the message, pushes and creates a pull request, with a
  failure shown as a card in git's or gh's words.
- In a Bot Mode chat in the mock's Hermes Site project, "unreadable" answers with a link to the
  project's `config.yaml`: it opens in a File tab that says Hermes keeps it private ([errors.md](errors.md)
  §17.1).
- Terminal streams live output and Stop ends the process.
- Screen shows the live desktop, and Take Control / Hand Back move the lease (the mock's `POST
  /api/mock/inspector/screen` with `evict` and `stop` shows 4000 and 4001).
- During Take Control, typing into a field on the screen and Backspace deleting it reach the
  screen (the mock types into its sign-in form and logs every key at `GET
  /api/mock/inspector/screen/keys`), from the iPhone keyboard and a hardware keyboard on iPad and
  Mac, with nothing autocorrected.
- In a Bot Chat with no Inspector tabs, the ··· menu's Open Screen opens the running Screen (on
  iPhone, the sheet rises with it). Stopped (`stop`), the tab offers Start Screen, and Start
  Screen brings the desktop up; `uninstall` shows the install line; `unsupported` takes Open
  Screen out of the menu.
- Tabs come back with the chat; pinned tabs stay across chats; a tab dragged out on the Mac returns
  when its window closes.
- In a Mac window under 840 pt the panel opens over the chat; ⌥⌘I, Esc and the toolbar button
  close it, ⌘L and ⌥⌘1–9 still work, and widening the window puts it back beside the chat.
- On an iPad in landscape, 50 / 50 and Wide Desk resize the desk, Expand and ⌃⌘F cover the chat
  and come back with the chat's scroll place and draft unchanged, and ⌘[ flashes the source turn.
  In portrait the sheet shows one decision banner while the approval card stays in the chat, and
  a minimized call keeps one pill (§1a).
- On the Mac, against the mock's "many edits" reply: ⌘K with Changed Files focused starts with
  Actions & Results; ⌥⌘W moves the tab into its own window with "From: <chat> · Turn N";
  ⌘[ there brings the chat in front at that turn; Esc and ⌘W dock it back and the composer has
  focus. Closing the chat window shows the stale banner, and Reopen Turn N opens the chat again.
  With two chat windows, each command acts on the one in front only.
- Light, dark and Increase Contrast match the design.

## 7. Setup

Most tabs need Bot Mode ([setup.md](setup.md) §4.1). The Screen needs a Linux gateway with TigerVNC
and Xfce, and the Bot's screen started ([setup.md](setup.md) §4.21).
