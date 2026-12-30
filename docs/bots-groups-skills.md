# Bots, group chats and skills

This document maps the Bots features (the roster, New Bot and Edit Bot, Bot Chats, routines),
hosted group chats and the Skills page to the Hermes calls behind them, and says what the app
does with each answer. Faces are in [bot-faces.md](bot-faces.md), memory in
[memory.md](memory.md), and What Hermes Learned in [learned.md](learned.md).

Bots and group chats run over Bot Mode: the backend's JSON-RPC socket (`/api/ws`, `GatewaySocket`)
and a few REST routes (`BackendClient`). One socket serves every Bot on a gateway; each call names
the Bot with `profile`. The code is `App/Model/BotRoster.swift` (roster, editing, routines, unread),
`App/Model/GroupChats.swift` (`GroupRooms`, `GroupChatModel`), the Bot Chat parts of
`App/Model/ConversationModel.swift`, `Packages/HermesKit/Sources/HermesKit/BotMode/` (`BotProfile`,
`BotMeta`, `BotRoutine`, `BotMentions`, `GroupRoom`, `RoomTranscript`), and the views in
`App/Views/Bots/`, `App/Views/Groups/` and `App/Views/Skills/`. The mock backend
(`Tools/mock-hermes/backend.py`, group chats in `chats.py`) implements every call listed here; its
Bots are Hermes, Research Buddy, Ops and Ada, plus one hidden Bot.

The protocol comes from Hermes Agent: the contracts in `tui_gateway/contracts/`
(`profiles_vault_complete_foreign_subagents.py`, `groups_bot_relay.py`, `tools_commands.py`,
`tools_mcp_plugins.py`), their handlers in `tui_gateway/methods_*.py`,
`gateway/hosted_room_discussion.py`, and `website/docs/user-guide/bot-mode.md`. Hermes Desktop's
`hermes-bots` plugin is the reference client.

## 1. Bots

**A Bot is a Hermes profile.** There's no separate Bot object. The primary profile (`default`) is
the Bot "Hermes", with the handle `@hermes`. A Bot's look and organisation live in its profile's
`ui_meta["hermes-bots"]` block (`BotMeta`). `agents.list` lists background processes, not Bots.

| Action | Call | Notes |
|---|---|---|
| Roster, grid, "Active now", last active | `profiles.list` | `include_sessions` defaults to true. The app reads name, `is_default`, display_name, description, model, provider, previous_names, has_avatar, `ui_meta` and `ui_meta_revisions`, `last_session`, `worker_session` and `canonical_session` (id, resolved_id, title, preview, last_active). Polled: every 5 s while the roster changes, 10 s after half a minute without changes, 30 s after five quiet minutes or while a Mac window is in the back, 15 s in Low Power Mode, never in the background. Each poll also refreshes the group chat list. |
| New Bot | `profiles.create {name, description, soul, no_skills: false, share_auth: true, clone_from?}`, then `profiles.configure` (look), then `setup.runtime_check {profile}` | `name` is a slug of the title, unique against current and previous names (`research-buddy`, `research-buddy-2`). `description` is "<title> — <role>". `soul` is a short SOUL.md naming the Bot and its role (`BotRoster.soul`). "Start from Hermes's setup" (on by default) sends `clone_from: "default"`. `share_auth` shares the launch profile's sign-ins instead of copying them. The app waits up to 120 s for `profiles.create`. When `setup.runtime_check` doesn't answer `ok: false`, the app sends the hello (below). |
| Look, title, hide, pin | `profiles.configure {name, ui_meta: {"hermes-bots": {...}}, ui_meta_expected_revisions: {"hermes-bots": n}}` | Read, merge, compare-and-swap (`BotRoster.saveMeta`): the app re-reads the row with `profiles.list {include_sessions: false}`, merges its change into the whole stored object, and sends it with the revision it read. A conflict (`applied.ui_meta_conflicts`) retries, up to three times. The dead legacy `chat` key is dropped. Hermes caps the block at 64 KB. Fields the app writes: `title`, `shape`, `color` (`hsl(H 68% 58%)`), `imageKind` (`shape`, or kept as `photo`), `custom`, `created` (ms), `hidden`, `pinned`. |
| Edit Bot: role | `profiles.configure {name, description}` | Only when the role changed: "<title> — <role>". |
| Photo avatars | `profiles.get_asset {name, asset: "avatar"}` | Fetched when `has_avatar` is set and the meta revision changed. Desktop also stores a 160 × 160 PNG raster of every drawn face; the app skips those (unless `imageKind` is `photo`) so the native face can animate. Photos are decoded and downsampled off the main thread (`FaceImageCache`), in a cache of their own that chat images can't push out. When memory pressure drops one, the next face to ask draws the Bot's own face, never a blank, and the roster fetches that same revision again, once however many faces ask (`FacePhotoBook`). A failed fetch is tried at the next roster refresh; a missing or unreadable picture isn't asked for again until the revision changes. |
| Open a Bot's chat | `canonical_session.resolved_id` from the roster, else `session.list {profile, title: "Bot Chat", include_hidden: true, limit: 200}`, then resume; if there is none, `session.create {profile, title: "Bot Chat", hidden: true, follow_profile_config: true}` and `session.title` | **The title "Bot Chat" is the chat's identity.** The lookup fails closed: an error never reads as "no chat", so the app never mints a second one. The session authority has no `session.title` (error -32601, "unknown method"); the chat is created hidden with its title, so the app goes on without it. |
| Bot hello | `prompt.submit` with "Hey, tell me about yourself!" | Sent once, right after creation, so the Bot introduces itself. |
| Compact | `session.compress {session_id}`; Hermes 1.0 (the session authority) answers that -32601 and compacts with `session.mutate {operation: "compress", payload: {}}`, fenced ([sessions-and-models.md](sessions-and-models.md) §3) | In a Bot Chat, `/new`, `/reset`, `/compact` and `/compress` all compact. The transcript reloads and a note says what happened ("Bot Chats are one continuous conversation, so this one was compacted instead."). A refusal shows "Couldn't compact this chat" with Details, whose card has Try Again. |
| Routines | `cron.manage` with `profile` | See §1.3. |
| Bot-to-Bot messages | No client call | The agent uses its `message_agent` tool (`target`, `message`; tools/bot_mode_dm.py). Its step in the sender's chat shows the words it sent and, once the delivery's background process finishes, the reply it carried back ([chat.md](chat.md) §2a). The receiving Bot Chat stores `Message from 🤖 Name (@handle): …`; the app shows it as the sender's card (`AgentMessageRow`, `botMessageCard`), long text folded and a machine-style handoff as a one-line brief. The receiving Bot answers in a one-shot `hermes -p <bot> chat` that sends no events: its row, tile, face and chat show it working from its stored rows ([chat.md](chat.md), a turn going on elsewhere). |
| A Bot's other chats | `GET /api/profiles/sessions?profile=`, `session.create {profile, follow_profile_config}` with its request key (`request_id` under the session authority, else `idempotency_key`), `PATCH /api/sessions/{id} {title}`, `session.archive`, `session.delete` | See §1.2b. An older Hermes answers 404 for the list: no chats, New Chat disabled. |
| Archive and Start Fresh | `GET /api/sessions/<id>/mutation-snapshot?profile=`, then `PATCH /api/sessions/<id> {archived: true, request_id, expected_revision, expected_generation, profile}`; the title read back with `GET /api/sessions/<id>?profile=` | See §1.5. Refusals: 409 `session_busy`, 404, 503 `storage_unavailable` or `runtime_draining`, 403. |
| Mark a Bot Chat read on every device | `GET /api/sessions/<id>/mutation-snapshot?profile=`, then `PATCH /api/sessions/<id> {unread: false, request_id, expected_revision, expected_generation, profile}`; read back with `GET /api/sessions/<id>?profile=` (`last_read_at`) | See §1.2. |

Not built yet:

- Edit Bot's model (`profiles.configure {model, provider}`, with the `confirm_expensive_model`
  retry), skills, toolsets, MCP servers and personality (`profiles.describe`, then
  `profiles.configure {disabled_skills, enabled_toolsets, enabled_mcp_servers, soul}`).
- Uploading a photo (`profiles.set_asset`). Photos set in Hermes Desktop show.
- A "Sign-in needed" state for a Bot whose provider has no login.
- Bots on other gateways (`bot_relay.*`).

### 1.1 Bot Chats

A Bot Chat is the Bot's one continuous chat; the Bot's other chats, started beside it, are in
§1.2b. It runs over the socket rather than the API server:
the app resumes the stored session, sends with `prompt.submit`, receives the turn's events through
the roster, and treats `session.info {running: false}` as the turn having settled.

On Hermes Agent 0.23.3 and newer the backend's socket can be served by the session authority
(`gateway.ready` says `session_authority: true`). There every `prompt.submit` carries the
message's `submission_id` (minted once, reused on a resend), a missing one is refused with 4001
`invalid_params`, and a stale session (4001 with `data.reason` `not_found`, or `permission_denied`
for a chat this socket hasn't resumed) resumes the chat once ([composer.md](composer.md) §2). Its
receipt says `queued` for every new message, an idle chat's too, so a message sent with no turn
seen starts its own turn ([chat.md](chat.md) §4c).

- **Message a Bot from the Home Screen.** On iPhone and iPad, touching and holding the app's icon
  offers "Message <Bot>" for up to four Bots (`BotMessageShortcut`, published by
  `BotQuickActions`): the last-used gateway's shown Bots first, in the Bots list's order, then the
  other gateways', each naming its gateway when more than one gateway is listed. The list follows
  each gateway's roster, the device's copy included, so it changes as Bots are added, renamed,
  hidden or removed. Choosing one, with the app running or not, switches the window to that
  gateway and opens the Bot's chat with the composer focused. A shortcut names the gateway and
  the profile, never a position. The app checks the Bot before the window moves: it waits up to 5
  seconds for the gateway's own Bot list, then goes by the device's copy, so a gateway that is out
  of reach still opens a Bot its Bots list shows, and a Bot or gateway removed since the menu was
  made opens nothing and leaves the window where it was, never on another Bot's chat. The Mac has
  no Home Screen menu.
- **@mentions.** When the person mentions other Bots, the prompt gets a note naming the profiles
  behind them (`BotMentions.prompt`), as Desktop's composer middleware does: the Bot then decides
  whether to message them with `message_agent`. The note is stripped from the message when shown.
  `all`, `everyone`, `user`, `default` and `hermes` are never a Bot's friendly handle.
- **Routine deliveries** arrive as stored user rows starting `[Cronjob "<name>" output …]`
  (`[Cron delivery: <name>]` when mirrored into the chat that made the routine). The app shows them
  in full as `RoutineDeliveryRow`, their output as Markdown; the routine's name opens Routines on
  that routine, and the Bot's reply right after says it's replying to the routine. Anything else
  Hermes tags `internal_notification` (a script's `hermes peer dm`, a plugin's message) is the same
  card tagged "Automation", never the person's bubble ([chat.md](chat.md) §2a). Hermes asks the Bot to summarize each one, and some
  Bots answer with the delivery again: a reply straight after a delivery that used no tools and
  repeats it (30 words or more, most of its three-word runs from the delivery,
  `BotMentions.repeats`) shows only the lines it adds (a note under the brief), and nothing when it
  adds none, since the card has the rest. A fenced block counts whole, by what it holds: the brief
  repeated with its widget as JSON (the widgets plugin turns a widget fence it didn't write into
  `json`) goes entirely, where trimming it line by line once left an empty code frame. Replies of
  their own, and replies that act on it, show as usual.
- **Bots messaging Bots.** Everything one Bot sends another is attributed, never in the
  person's style: the sender's card with its face, name and @handle (its text as Markdown, six
  lines and Show More), "Replying to Engineer" over the turn that answers it, and a handoff brief
  (a bracketed tag, headings, labelled fields or a long list) as one line under a "Brief" tag that
  opens to the whole text (`HandoffBrief`). The sender's side is the "Message to Engineer" step,
  with what it said and the reply, and a notice when the reply comes back ("Engineer replied").
  Group chats already draw each member's message with its face and name (`memberMessage`).
- **Resting chats.** When the gateway puts an idle chat to sleep (`session.reclaimed`), the face
  sleeps and a note says the chat was resting; the next message resumes it.
- **The hello screen** (`BotHelloView`) shows before the first message: the face, the role and
  suggestion chips, including the Bot's routines.
- **The title** (`BotChatTitle`, `botToolbar`) is the face, the name and one line under it. The
  first state that applies wins (`BotHeaderStatus`):

  | State | The line | Its colour | The face |
  |---|---|---|---|
  | Waiting for an approval | "Waiting for your approval" | `warning` | Idle |
  | A question or another request | "Has a question" | `warning` | Idle |
  | A secret, sudo or `vault.*` request | "Needs a key" | `warning` | Idle |
  | Working in this chat | The handle | `text-tertiary` | Thinking or working |
  | Active in the last 90 s | "Active now" | `success` | Idle |
  | Working in the background | "Working in the background" | `text-tertiary` | Working |
  | Idle | The handle | `text-tertiary` | Idle |

  The needs-you words are the Bot row's, the Live Activity's and the notification's
  (`LiveActivity.waitingLine`), and only they are orange. The title reads only what the turn waits
  for, never its steps or streamed words. It never says "Thinking…" or a step. A stopped turn and
  an unreachable gateway have no state of their own: the title shows what it would without them.
  The words keep a least width (134 to 158 pt on iPad, 128 to 184 pt on the Mac), so the face and
  the name stay put as the line changes, and both lines truncate in the tail. VoiceOver reads one
  element, the name and the line ("Research Buddy, Has a question"), with the hint "Edit this Bot",
  and the Mac's help tag shows both whole. On iPhone and iPad the title keeps its size at the
  accessibility text sizes, and a long press shows it in the Large Content Viewer.

### 1.1a The Bot widget

On iPhone and iPad a Bot has a widget (`BotHomeWidget`) in two sizes: small on the Home Screen
(the face, the name, Chat and Talk) and rectangular on the Lock Screen (the face, the name and one
line of its newest reply; tapping it opens the Bot Chat). The Mac has no Bot widget.

- **Picking the Bot.** Edit Widget lists the shown Bots of every gateway the app knows
  (`BotWidgetSelection`, hidden Bots left out), naming the gateway when more than one is listed.
  A widget nobody configured shows the last-used gateway's own Bot (its default profile), else
  that gateway's first shown Bot, else the first Bot of any gateway. A widget names its gateway
  and profile, never a position.
- **Chat** opens the Bot Chat on the widget's gateway, the window switching there first, the same
  way as "Message <Bot>" (§1.1) but without raising the keyboard. It never starts a new chat or
  opens one of the Bot's other chats (§1.2b); a Bot that has never been messaged says hello. **Talk** starts a call with the Bot on that gateway ([voice.md](voice.md) §4.4);
  while it waits, the call never starts on another gateway's Bot of the same name.
- **The face** is the Bot's own look or photo, drawn still (bot-faces.md §5), in the last mood the
  app saw: idle, working or sleeping. WidgetKit draws a working face idle after 5 minutes, so a
  widget the app no longer updates never looks busy for good.
- **The reply line** is the first line of the Bot Chat's newest finished answer, Markdown removed,
  at most 120 characters. The app writes it when an answer finishes in a Bot Chat it has loaded;
  while the app is closed, a reply notice for the Bot Chat writes it from the Notification Service
  extension. The newer of the two wins. A reply too short to send a notice leaves the line as it
  was until the app next loads the chat. Only the Bot Chat writes it, never the Bot's other chats
  or a group chat.
- **Privacy.** Show Message Text decides the line ([notifications.md](notifications.md)). On, the
  line is always `privacySensitive`: iOS hides it while the device is locked, as iPhone's default
  Show Previews hides a notice's text, and shows it once unlocked. Off stores and shows no reply
  text at all, even unlocked; switching it off deletes every stored line. Every change to the
  setting redraws the widgets at once. The widget's data lives in the App Group: the Bots' names,
  looks and moods, and these lines, never a key or a transcript.
- **Removed Bots and gateways.** A Bot removed from its gateway keeps its last face and name on
  the widget, without a reply line. On the Lock Screen it opens nothing; on the Home Screen Chat
  shows the Bots list, and Talk says "There's no Bot with that name on this gateway." Removing a
  gateway forgets its Bots' widget data, and a widget set to one of its Bots shows the default Bot
  above instead. Only when the app knows no Bot at all does the widget say "No gateway yet" and
  "Add Gateway"; a tap opens the app.
- **Hermes calls.** None of its own: the widget reads what the app already knows from the roster
  and the chats, and refreshes only when the app or the extension changes what it shows.

### 1.2 The roster, the grid and unread

- **Filters:** the sidebar's filter button narrows the Bots list to Unread, Needs You or Running,
  its own choice apart from Chats' ([inbox.md](inbox.md) §5a). It covers visible Bots and group
  chats; a Bot whose background worker beat counts as Running. Under Needs You a Bot's row opens
  what it waits on, and a one-time approval or a simple question can be answered there.
- **Order:** pinned first, then by the row's time, then by title. The row's time is its last
  line's message ([inbox.md](inbox.md) §2, `RowTime`): the Bot Chat's newest message, else its
  activity until that's read, else when the Bot was made. A routine's run in a session of its own,
  opening the chat or a compaction moves neither the time nor the place; a turn running in the Bot
  Chat lifts the row until its reply ends.
  Hidden Bots fold under "Hidden · N" in the sidebar. Their news shows on their own rows there,
  and counts like a muted Bot's: never on the app icon or Dock badge, nor in the Bots count
  ([notifications.md](notifications.md) §2 Badge). Show in Roster counts it again. The sidebar's
  "Your Bots" lists group chats first, then Bots, or the sections Desktop made (§1.2a). The context
  menu offers Edit Bot…, Routines…, Pin or Unpin, Hide from Roster or Show in Roster, and Copy
  @handle. Pin and Hide move the Bot at once; roster reads keep the change while `saveMeta` takes it
  to the gateway, and a failure moves it back with the error.
- **Names:** Desktop's precedence: the meta `title`, then `display_name`, then "Hermes" for the
  primary profile, then the profile name title-cased. The role line is the meta `description`,
  else the profile description without its "<title> — " prefix.
- **"Active now":** the Bot wrote in the last 90 s (in any of its sessions, a routine's run
  included), or one of its background workers beat in the last 150 s. "Working" (and a working face) is the Bot Chat's turn running here, or a worker beat
  in the last 150 s, or a turn its stored rows say runs where the app hears nothing
  ([chat.md](chat.md), a turn going on elsewhere). The row, tile, face, jump pill and Live Activity
  follow the chat's settled turn: the moment the chat settles it (finished, stopped, or the reason
  it couldn't find out), the Bot stops showing as working. Where no chat here follows it, a turn
  that answers the person's own message is asked after the way the chat would (whether Hermes runs
  the chat, then its rows), on every roster read while it shows: a turn whose end the app missed
  stops showing as working a few seconds after the app can ask (the socket back), not after 20
  minutes. With no answer within a minute it stops showing as working without being "Stopped",
  and is asked after again. Hermes answers for its own process only, so a turn the person runs in
  a terminal (`--resume`) reads as not running, here as in the chat.
- **Selection:** the sidebar's selection decides the main area (`DetailRoute`). A selected Bot
  shows its Bot Chat, also when it was picked before the Bots loaded, and the grid shows only
  while nothing is picked (All Bots). Picking the selected row again (in the sidebar, its search
  results or the Mac's ⌘K palette) shows its screen again, and what a window opened on (restored
  from when it closed, or named by a launch flag) is shown again once the gateway answers
  (`DetailPass`): the Mac's detail didn't always redraw for a selection made while the window's
  first frame was built, and kept the grid or a new chat under a selected row.
- **Grid tiles** (`BotsHomeView`) show the face, title, @handle, role and one status line:
  "Working: <step>", "New: <preview>", "Active now", "Last active <time>" (the row's time) or
  "Say hi to start". At the accessibility text sizes on iPhone and iPad the grid is one column
  of full-width tiles, and the title, handle, role and status wrap in full instead of cutting off.
- **Previews** describe the Bot Chat when there is one. Hermes's control frames read as what they
  mean ("Steered the reply", "Used the <name> skill") or are hidden, messages from other Bots read
  "Name: text", and routine deliveries read "⏰ <routine>: <output>". A compaction's summary is
  never a preview or a last line (`CompactionSummary`), nor are Hermes's own notes; a routine's or a
  webhook's mirrored delivery reads "⏰ <name>: <output>" too.
- **Fresh:** the roster is read on its poll and again on `sessions.changed` (at once, then at most
  every 3 s while changes keep coming), so a Bot that wrote where nothing streamed here (a
  routine's result, another Bot's message, a turn on another device) shows on its tile and in its
  open chat within seconds.
- **Unread** is kept per device as a watermark of the Bot Chat's activity (seeded on first sight;
  other sessions, a routine's runs included, don't count) and shared through
  Hermes's own read mark, the one Desktop keeps (`last_read_at`). Opening a Bot Chat marks it read
  on the server, but only while the app is in front, so a Mac that keeps a Bot open all day doesn't
  mark everything read for the iPhone. A Bot unread here asks the server whether another device
  read it: every 15 s at first, backing off to every 2 minutes. A stale revision answers 409
  `revision_conflict`; the app retries once with a fresh snapshot.

### 1.2a Roster sections

Hermes Desktop files Bots into sections of its own (`sidebarBotsSections`, `rosterSectionHeader`
in the design). Membership lives on the Bot: `sectionId` and `sectionName` in its
`ui_meta['hermes-bots']`, written by Desktop (`user-sections.ts`). The order of the sections is
kept only on that Desktop, so the app reads them in roster order (`RosterSections`).

- **Order:** "Group chats", then the named sections in the order their first Bot appears in
  `profiles.list`, then "Other Bots" for Bots without a section, then "Hidden · N", which stays
  flat. A section takes the first name one of its Bots carries; an id that no Bot names can't be
  shown, so its Bots go under "Other Bots". Inside a heading the rows keep the roster's order
  (§1.2). A heading shows only when it has rows.
- **Flat:** when no shown Bot has a section, the sidebar keeps one "Your Bots" list (group chats,
  then Bots), as before. Hidden Bots decide nothing.
- **Writes keep them:** Pin and Hide replace the meta from what the gateway sent, so a Bot keeps
  its section. The app doesn't move Bots between sections or rename them; that happens in Desktop.
- **Heading:** the name, "· N" for its rows, and a chevron: down while open, right when folded.
  Tapping or clicking the heading folds it or opens it. Folds are remembered on the device, per
  gateway; every section starts open. "Your Bots" never folds.
- **Folded rollup:** a folded heading shows what its rows would: the needsYou hand when any row
  needs the person, muted or not, and the unread number, summed over the rows that aren't muted
  (a row marked unread by hand counts as one). Needing the person adds nothing to the number. The
  heading never shimmers; what a Bot is doing shows on its row.
- **Search and filter:** while a search or a filter (§1.2) narrows the list, every section with
  matches is open, headings without matches go away, and "· N" counts the matches, so nothing a
  filter finds hides in a folded section. Under a filter the flat list has no "Your Bots" title
  and "Hidden · N" goes away, as in [inbox.md](inbox.md) §5a, while section headings stay. The
  folds come back when the list is whole again.
- **Grid:** All Bots (`BotsHomeView`) shows the same named sections and "Other Bots" as headings
  over the tiles (`rosterGridHeading`). They never fold, and the New Bot tile stays last.
- **Sizes:** at the accessibility text sizes the name and count wrap, with the marks and chevron
  on the first line; the chevron and the hand's glyph grow to 22 pt and the hand to 40 pt. The Mac
  uses its smaller sidebar heading (`macRosterSectionHeader`).
- **VoiceOver:** the heading is one button read as "Work, 2 Bots" ("Group chats, 3 chats"), with
  the value "Expanded" or "Collapsed"; folded, the rollup comes first ("Needs you", "2 unread").
  The heading carries the header trait, so the Headings rotor moves from section to section. The
  rows stay the sidebar list's own rows, beside the heading rather than inside a container,
  because a list row can't hold the rows below it.
  On the Mac, Left Arrow folds a focused heading and Right Arrow opens it.
- **Not read:** Desktop can also put group chats into sections, but it keeps that in its own
  local store, not on the gateway, so the app shows every group chat under "Group chats".
- **Mock:** `backend.py --roster-sections` files the mock's Bots into Home, Research and Work,
  leaves one Bot in Other Bots and shows the hidden one ([development.md](development.md)).

### 1.2b A Bot's other chats

A Bot keeps its Bot Chat and can have other chats beside it: sessions of its profile started from
New Chat here, from Hermes Desktop or from `hermes -p <bot> chat`. They share the Bot's memory and
skills, and each runs on its own, in parallel with the Bot Chat (`botOtherChats` in the design).

- **Tapping the Bot** opens its Bot Chat, as before. It never makes a session; nothing is made
  until the first message of a New Chat is sent, so an abandoned New Chat leaves nothing behind.
- **The list:** `GET /api/profiles/sessions?profile=<bot>&archived=exclude&order=recent&
  exclude_sources=…&limit=50` (`BackendClient.botChats`), read again whenever the roster says the
  Bot's last session moved. The Bot Chat (its stored and resolved ids) and sessions that aren't
  chats with the Bot drop out: routines (`cron`), Board workers (`kanban`), helpers (`subagent`),
  one-shot tools, editor runs (`acp`) and the messaging platforms, which stay in their own apps
  (`BotChats.excludedSources`). Newest first.
- **Folded** (the default): under the Bot's row one line, "4 more chats". The Bot's row rolls its
  chats in: the hand when any chat needs the person, the face working while any chat runs, the
  unread number summed over its chats (muted ones add nothing), the newest chat's time, and its
  line names the chat that needs you, else the one that runs (`BotChatsRollup`).
- **Open:** tapping the line (or Right Arrow on the Mac's focused Bot row; Left Arrow folds) shows
  up to five chat rows, then "Show N More", then "New Chat". Folds are remembered on the device,
  per gateway and Bot (`BotChatFolds`).
- **A chat row:** its title ("New chat" until Hermes titles it), the time, a rail while it runs,
  the hand when it needs the person, a bold title and the number when it's unread. Swipes: Read
  (leading) and Archive (trailing). Its context menu and the chat's ••• menu hold Mark as Read,
  Rename…, Archive and Delete…, and the ••• menu adds Edit Bot…, Routines… and Copy @handle.
  - Rename: the stored row's edit, `PATCH /api/sessions/{id} {title, profile}` fenced on its
    revision (`BackendClient.setTitle`), as Hermes Desktop renames; the chat isn't resumed for it.
    The session authority has no `session.title` (-32601).
  - Archive: `session.archive {session_id, archived: true, profile}`; Hermes keeps it, the list
    drops it.
  - Delete: `session.delete {session_id, profile}`, after "The chat is removed from Hermes on every
    device. Bot Chat and the Bot's memory stay." It's disabled while the chat runs ("Stop the chat
    to delete it."); the app lets go of its own session first, and Hermes's refusal while another
    holds it (4023) says the same.
- **The chat itself:** the toolbar's subtitle is the chat's title. The title opens a menu (⌃⌘C on
  the Mac): Bot Chat, the four newest other chats (the open one checked), New Chat, and All Chats
  when there are more than four, which opens the Bots list with the Bot unfolded; there is no
  sheet. Edit Bot… is the menu's last item.
- **New Chat** (the open Bot's row, the title menu, and ⌘N "New Chat with <Bot>" while the Bots
  list shows that Bot): the hello reads "A new chat with <Bot>" and "<Bot> starts fresh here, with
  the same memory and skills. Bot Chat keeps going on its own." The first send makes the session
  with `session.create {profile}` and one request key per new chat, so a create whose answer was
  lost and is sent again gets the same chat back, not a second one; its `stored_session_id` keys
  the chat from then on.
- **Unread:** each chat's read mark is kept on the device, keyed `botchat:<bot>:<id>`. A chat is
  unread when it has messages newer than the mark; opening it marks it read.
- **Search and filters** (§1.2): a Bot matches when any of its chats does, and its matching chats
  show open while the list is narrowed.
- **Older Hermes:** a Hermes without the list answers 404 for the route. The Bot shows no chats
  line, and New Chat is disabled with "New chats need a newer Hermes on <gateway>." (Settings →
  Setup, [setup.md](setup.md) §4.1a.)
- **Sizes:** a chat row is laid out as the Bots list's other rows (`InboxRowLayout`), so at the
  accessibility text sizes it wraps as they do; the folded line wraps under the Bot's face.
- **VoiceOver:** the folded line reads "4 more chats, collapsed" ("expanded" when open); a chat row
  is one element read "<title>, <Bot>, running, <line>" ("needs you" in place of "running" when
  it waits on the person), or, while idle, "<title>, <Bot>, unread, <time>, <last line>".
- **Mock:** `backend.py --bot-chats` gives Research Buddy six other chats, one of them ("KV cache
  papers") working now, and Ada one; `--older-hermes-chats` answers 404 for the list
  ([development.md](development.md)).

### 1.3 Routines

A Bot's routines are cron jobs in its profile (`RoutinesView`, `RoutinesModel`, `BotRoutine`).
Every change shows at once and settles when the gateway answers (`PendingChanges`,
[chat.md](chat.md) §4a); a refusal puts it back and says what and why.

| Action | Call | Notes |
|---|---|---|
| List | `cron.manage {action: "list", profile, include_disabled: true}` | A backend that ignores `profile` answers without a `scoped` key; the app then keeps only jobs named `[bot:<name>] …`. |
| Add | `cron.manage {action: "add", profile, name: "[bot:<name>] <title>", schedule, prompt, deliver}` | `deliver` is `bot-chat` ("Post results in the Bot Chat") or `local`. Schedules: every day, weekdays or every week at a time, every N hours, once after a delay, or a cron expression. Save goes back to the list at once; the routine shows "Adding…" until the `job` in the answer replaces it. A refusal takes it away and offers Edit Routine with what was chosen. |
| Pause, resume | `cron.manage {action: "pause" \| "resume", profile, name: <job id>}` | The switch flips at once; the `job` in the answer settles the row. |
| Delete | `cron.manage {action: "remove", profile, name: <job id>}` | Asks first; past results stay in the chat. The row goes once confirmed. |
| Run now | `POST /api/cron/jobs/<id>/trigger?profile=` | REST only; there is no RPC for it. The row says "Starting…" until it's answered. |
| Past runs | `GET /api/cron/jobs/<id>/runs?profile=&limit=100`, per routine | `RoutineRunsView`: the runs that said something, newest first. They read in place and don't open as chats, because the Bot's profile keeps them ([tasks.md](tasks.md) §5). |

`success: false` with an `error` is shown as the gateway's words. Opened from a delivery's name in a
chat, Routines scrolls to that routine and picks it out (matched by title, `RoutinesView(focus:)`).
Scheduled tasks outside Bots are in [tasks.md](tasks.md).

### 1.4 The Bot's cards

A Bot Chat shows the Board cards assigned to its Bot, across every board on the gateway, as one
line of counts by the toolbar that opens the cards by group (`BotTaskStrip` in HermesKit,
`BotCardsModel`, `App/Views/Bots/BotCardsViews.swift`; design `botCardsPill`, `botCardsPanel`,
`macBotCardsButton`). Board calls and their refusals are in [board.md](board.md) §1.

**Where it sits.** On iPhone and iPad in portrait, a glass pill under the toolbar that grows in
place into the list, ending 12 pt above the composer (or a card docked there), with a head ("9
cards") that closes it. On iPad in landscape, a toolbar item left of Routines with two groups, and
the list in a popover (380 pt wide, at most 560 tall). On the Mac, a toolbar item with three groups
when the chat is at least 948 pt wide, two from 824 pt, and under 824 pt the pill under the
toolbar; each opens a popover (340 pt wide, at most 520 tall). At the accessibility text sizes on
iPhone and iPad, the pill is a bar as wide as the column that wraps, with the first group and "+N".
The open list closes on a tap on its head or anywhere in the chat, a scroll, or typing.
While someone types with too little height left (a turned iPhone, an iPhone Duo's cover, or a small
iPhone at the accessibility sizes), the pill hides until typing ends ([composer.md](composer.md) §1).

**What it shows.** Cards whose `assignee` is the Bot's profile (`default` for Hermes), archived
cards left out and done cards for 24 hours. The line counts the groups ("2 need you · 1 running ·
+3"), needs you in orange and the rest secondary. The groups, in order, come from each card's
`BoardCardState`:

| Group | Cards |
|---|---|
| Needs you | Waiting for an answer, or stopped after its tries |
| Running | Running, quiet ones too ("No word for 9 minutes") |
| In review | Review |
| Ready | Ready |
| Waiting | To do, triage, scheduled, blocked for a while, after other cards, split |
| Done | Done in the last 24 hours |

The list shows group headers when there is more than one group, five cards and every card that
needs you, then Show All N Cards. With cards from more than one board, each row names its board.
A row is the card's title and its state badge, as the Board draws it. At the accessibility sizes
the badge grows with its text and wraps, so "Stopped after 3 tries" reads whole.

| Action | Call | Notes |
|---|---|---|
| Read the cards | `GET /boards` and `GET /workflow`, then `GET /board?board=` for each board | Again every 30 s while the chat is on screen (not while a Mac app is behind other apps), and at once when the gateway comes back. Cards after others read `GET /tasks/{id}` for how many are still open, as the Board does |
| Inspect | No call | Opens the card on its project's Board (`openCard`). A tap on the row on iOS; Return on the Mac |
| Open Chat | `GET /api/sessions?source=kanban&cwd_prefix=…` for a card run in this gateway's profile, else the card's `session_id` | Only on a card with a chat, looked up when the list opens |
| Mark Done | `PATCH /tasks/{id}?board= {status: "done"}` | Only where the board's workflow allows a move to Done, never on a done card. The card reads "Done · now" at once and stays in place; a spinner takes the menu's place after 0.5 s. Then the board is read again |

On iOS a row's ellipsis or a long press offers Inspect, Open Chat and Mark Done; a row with only
Inspect has no ellipsis. On the Mac the buttons show under the pointer or with focus, each with a
help tag, and a right click offers the same. Up and Down move between cards, Esc closes the popover.

**Refusals.** A refused Mark Done puts the card back as it was and shows "Couldn't mark it done."
with Hermes's reason under it (`BoardCopy.message(for:)`, for example "It's running. Stop it
first." or "It waits for cards that aren't done yet."), beside a red glyph, and VoiceOver reads
it. The app never tries again by itself. The words stay until the list closes or the card moves.

**When it's absent.** No line and no words when Bot Mode is off or not connected, the gateway has
no Board (`/boards` answers 404), there is no board, or no card is the Bot's. Nothing else moves.
While no board has answered 0.5 s after the chat opened, a still skeleton in the pill's shape shows
("Loading cards"), never a spinner; it leaves without a word if the Bot has no cards. When no board
could be read: "Couldn't load cards · Try Again" in ink, the whole pill a button. When one board
couldn't be read, the others' cards show, then "Couldn't load cards from <board>" and Try Again;
boards still answering show skeleton rows ("More cards loading"). A later refresh that fails keeps
the last cards and says nothing.

**VoiceOver.** The line reads "Cards, 2 need you, 1 running, …" with the hint "Shows this Bot's
cards". Group headers are headings ("Needs you, 2 cards"). A row reads its title and state
("Running for 6 minutes", "No word for 9 minutes", "Done 2 hours ago"), its board when there are
several, and offers Open Chat and Mark Done as actions; saving, it reads "<title>, Done, saving".

### 1.5 Archive and Start Fresh

A Bot Chat is one continuous chat, and `/new` only compacts it (§1). When the chat itself is what
fails (a provider that refuses it as it stands, for example a tool call stored without its
result), every message fails the same way. Archive and Start Fresh archives the chat on Hermes and
opens a new one in its place, as Archive does in Hermes Desktop: the old chat stays on Hermes with
all its messages, under Archived there, and the Bot keeps its memory, skills and settings
(`BotRoster.archiveAndStartFresh`, `BotChatArchive` in HermesKit; design `startFreshFailedRow`,
`startFreshMenu`, `startFreshAlert`, `startFreshToast`, `startFreshErrorAlert`,
`startFreshDivider`).

**Where it's offered.**

- The Bot's menu in the chat's toolbar, after Compact Chat and a separator: "Archive and Start
  Fresh…" with the archivebox glyph. While a reply runs it's dimmed with "Stop the reply first"
  under it (a help tag on the Mac). It's dimmed in a chat that has no session yet.
- The failure row under a turn that failed in a way sending again repeats: `run.failed` with no
  actions, because Hermes's `error_surface` says `retryable: false` and it isn't the provider's
  key or sign-in (those keep their own fix, [setup.md](setup.md) §4.3). The row's title is "<Bot>
  couldn't reply", the reason ends "Sending again gets the same answer, so start a fresh chat to
  carry on.", and a bordered "Archive and Start Fresh…" button comes before Details, with the hint
  "Keeps this chat archived on Hermes and opens a new one". While a reply runs it's dimmed, with
  the hint "Available when the reply stops". Other chats keep the ordinary row
  ([chat.md](chat.md) §2).

**Confirm.** An alert, "Archive this chat and start fresh?", says "This chat stays archived on
Hermes with all its messages. <Bot> keeps its memory, skills and settings, and a new chat opens."
with Cancel and Start Fresh (the default button, Return on the Mac).

**What the app does.**

1. Finds the Bot's chat as opening it does (§1, the lookup that fails closed), else the open
   chat's own session.
2. Archives it with the fenced session edit ([sessions-and-models.md](sessions-and-models.md) §3:
   the mutation snapshot, then `PATCH` with its revision and generation, a conflict read again and
   retried; a Hermes without the fences gets a plain `PATCH`).
3. Reads the title back. Hermes with #139779 retires an archived Bot Chat's "Bot Chat" name in
   the same edit (`hermes_state_titles.py` `_retire_canonical_bot_chat_in_transaction`), and
   `profiles.list` reports an archived chat absent, so the Bot's next message creates a new "Bot
   Chat". An older Hermes keeps the name, and the lookup by title would open the archived chat
   again: the app unarchives it, so nothing changed, and says Hermes needs an update. A title that
   can't be read leaves the archive standing.
4. Lets the old chat go on this device: its socket session and cached transcript.
5. Reads the roster again and opens the Bot's chat, which is new and created on the first message
   (§1, Open a Bot's chat). What the person was writing moves there, attachments, skills and quotes
   included, and so does Up Next, in its order (`FreshStart`, `ConversationModel.pickUp`). A queue
   Stop paused stays paused until Resume or a Send ([follow-ups.md](follow-ups.md) §4c); otherwise
   its first message goes as the new chat's first.

While it archives, a glass capsule under the toolbar says "Starting fresh…" beside a spinner
(VoiceOver announces "Starting fresh"), and the chat's menu item and row button wait for it. So
does everything that sends (`FreshStart.holdsSends`): Send, an answer to a waiting question, an
edited message sent again, a command, and Up Next, whether by Resume, Send Now or a turn that ends
meanwhile. Sent now, it would land in the chat being archived. The field stays open, and what's
typed moves to the new chat; what Talk, a widget or a voice message sends waits in Up Next and
moves with it. The Bot's other chats go on as usual.

**The fresh chat.** Above its first exchange a divider reads "Started fresh · earlier chat
archived · 14:06", with the archivebox glyph; VoiceOver reads "Started fresh at 14:06. The earlier
chat is archived on Hermes." It isn't a button. The time is kept per gateway on this device
(`botFreshStarts.<gateway id>` in the app's defaults, dropped with the gateway), so other devices
show the new chat without it. An empty fresh chat shows the Bot's hello screen, without the divider.

**Refusals.** Nothing changes, and an alert "Couldn't archive the chat with <Bot>" gives the reason
with OK and Try Again (the default). OK lets Up Next go on in the chat, unless Stop paused it:

| Hermes answers | The alert says |
|---|---|
| 409 `session_busy` | A reply is still running. Stop the reply first. |
| 404 | Hermes doesn't have this chat anymore (the roster is read again, so Try Again finds the Bot's current chat). |
| 503 `storage_unavailable`, `runtime_draining` | The gateway's database didn't take the change. |
| 403 or another refusal | Hermes's own words. |
| The name stayed (a Hermes before #139779) | This version of Hermes keeps an archived chat as the Bot's chat. Update Hermes to start fresh. If unarchiving failed too, it says the chat is archived and can be unarchived in Hermes Desktop. |

Mock: "no result" in a Bot Chat fails the turn as a provider that refuses the chat, so the row
offers Archive and Start Fresh. `backend.py --keeps-bot-chat-title` is a Hermes before #139779.
`POST /api/mock/fail {"status": 503, "message": "storage_unavailable", "path":
"/api/sessions/<id>"}` refuses the archive ([development.md](development.md)).

## 2. Group chats (rooms)

A group chat is a room hosted by the gateway (`groups.*`): two to six Bots who take turns on the
person's message, server-side. The first round asks every member, or only the members the message
@mentions (`@all` and `@everyone` ask everyone); later rounds give a turn only to members another
member cited. A discussion ends when a round is silent ("Room settled"), or at the driver's limit
of three rounds or its message cap ("Room paused · reached its limit").

**There are no push events for rooms on the socket.** An open room polls `groups.log {since_seq}`
(paging while `has_more`) and then `groups.state`: every 1.2 s while Bots are replying or an
approval waits, every 5 s otherwise, and every 15 s while the app isn't in front.

A room opens on its newest messages. Its log arrives a moment after the screen, and those first
rows land at once, at the bottom, along with any message of yours kept from the last launch; only
rows that come in after the first read fade in, in an empty room too, where the first message
fades in as the room's welcome fades out. Animating a whole transcript into the scroll view's lazy
stack kept it at its top and blank, sometimes until the person scrolled. The open is placed by the
scroll view's initial anchor; the scroll position holds only the pill's jumps. Held at the bottom
edge, it was put back each time the iPad sidebar folded and left the column pressed to the left
side.

A member's message (`memberMessage`) is its face, name and time over its words on the canvas.
Settings → Chat → Bubbles in group chats (off until turned on) puts the words on their own surface
(`MemberBubble`), so a long reply shows where it ends. The fill is a half-step off the canvas with a
thin edge, not the person's `surface`, so tables, code and cards inside still stand out. The
person's messages turn blue with white words (`Theme.personBubble`). Passes and dividers don't
change, and neither do chats with one Bot.

| Action | Call | Notes |
|---|---|---|
| Feature check | `groups.capabilities` | Asked when Bot Mode connects, and on each roster poll until the gateway answers. `driver: true` means rooms run on the gateway. `driver: false` (or no `driver`) means they don't, and so does -32601 "unknown method" from a Hermes without group chats: no rooms show, and the app asks that gateway nothing more about rooms until Bot Mode reconnects. A check that fails any other way is no answer: the app keeps the last one, reads the rooms anyway, and Setup reads Can't check, "Hermes didn't answer about group chats.", until it does (`GroupRoomsAvailability`). |
| Rooms in the sidebar | `groups.list {limit: 100}` | `room_id`, `name`, `members`, `revision`, `updated_at`, `latest_seq`, `disbanded_at`. Disbanded rooms are left out. Refreshed with every roster poll; a read that fails keeps the rooms already shown. |
| New Group Chat → Create | `groups.create {room_id, name, members: [{member_id, profile, handle, display_name, target: {kind: "local", profile}}]}` | The app makes `room_id` (the name as a slug plus six random hex digits). `member_id` is the profile name, `handle` the Bot's mention tag, `display_name` its title. Hermes requires 2–6 members, unique handles, and refuses `all` and `everyone` as handles. The call is idempotent on `room_id`. |
| Send (with @mentions, @all) | `groups.send {room_id, event_id, payload: {text, thread_id: "main"}}` | `event_id` is a fresh UUID, the idempotency key (Hermes appends a person's message once per id). `thread_id` is required. Members picked from the `@` menu are drawn as pills and sent as `@handle`. The message shows at once, with "Sending…" and after 1.5 s "Waiting for <Mac>…" under it, until the log has it; with the Bots away it waits for them, and a timeout or a dropped socket sends it again under the same `event_id`. Only a refusal puts it back in the field, and its menu has Don't Send meanwhile. |
| Timeline | `groups.log` events | `message.user`; `message.member`; `turn.started`; `turn.settled` (with `passed: true`, "<Bot> passed"); `turn.failed` ("<Bot> couldn't reply · <error>"); `turn.cancelled`, `turn.deferred` and `turn.reassigned` (end the member's turn); `room.activity {status: "settled" \| "bounded" \| "stopped"}`; `room.renamed`; `room.members_changed {previous_members, members}`, a divider naming who joined and who left ("Scout joined · Ops left"); `turn.tools {member_id, message_event_id, tools: [{name, status, duration_s}], omitted}`, a "Used 3 tools · 1 failed" line under that reply that opens the list, with "4 more not listed" for the calls Hermes left out (it keeps no arguments or results). A record without `message_event_id` goes with that member's latest reply. Events carry `round_index` (0–2), shown as "Round 2 of 3" dividers. |
| A member wants to run a command | `groups.state` → `driver_status.pending_actions`, `kind: "approval"` | Shown as an approval card naming the member. |
| Approve | `groups.approve {room_id, member_id, task_id, execution_generation, choice, request_id}` | The app offers Allow once and Deny only. It answers the request the card showed, by `request_id`. |
| Retry a failed member | `pending_actions` with `kind: "retry"`, then `groups.retry {room_id, task_id, member_id, execution_generation}` | "A Bot's turn didn't finish." with Retry; tapping Retry is the confirmation Hermes asks for. The app sends back the member and generation the pending action named (`RoomAttempt`), never one it made up; a Hermes before 1.0 names only the task, and gets only the task. Hermes 1.0 refuses with error 5118 and a bare reason, shown after "Hermes didn't retry that turn:" in words: `stale_generation` "it already finished or was retried on another device.", `session_busy` "it may still be running. Try again once it stops.", `unknown_execution`, `invalid_params` and `permission_denied` each their own; any other message shows as it came. |
| Discard a stopped turn | `pending_actions` with `kind: "discard"`, then `groups.discard {room_id, task_id, member_id, execution_generation}` (Hermes 1.0). The `discard` action is the offer: only the gateway that owns the room makes it, and a local `groups.capabilities` never lists the method | For a turn whose outcome Hermes doesn't know: the tray over the composer (`failedTurnTray`) reads "Ada's turn stopped partway" and offers Retry and Discard, one row on the Mac and stacked at narrow widths and large text. Discard asks first ("Discard Ada's turn?"). The toolbar reads "Needs you" while the tray shows. A refusal shows on a card, 4127 (a room another gateway owns) in Hermes's words and the rest as for Retry, and the tray then offers Retry only. A turn Hermes offers only Retry for reads "Ada's turn didn't finish". |
| Teammates a member asked | `bot_delivery.list {profile}` (Hermes 1.0) | Read with each quick poll for the members at work, never for a Bot on another gateway. A member waiting on its messages shows "Ada is waiting on Ops and Research Buddy" instead of thinking (`botWaitingLine`), the toolbar reads "Ada is waiting on teammates" (on a wide Mac, after "Round 2 of 3 · "), and Activity tags it "Waiting on 2" with "Asked 2 teammates" and one row per message: Queued, Working with its time, Needs you, Failed with Hermes's reason, or May have acted ("Hermes won't send it again."). A Hermes without the method (-32601) is asked nothing more until Bot Mode reconnects. Not built yet: opening the teammate's chat from a "Needs you" row. |
| Change members | `groups.members.update {room_id, event_id, expected_revision, members}` (Hermes 1.0) | Group Settings → Manage Members. Offered when `groups.capabilities` lists the method and `seatable_profiles`; an older gateway shows the row dimmed with "Update Hermes on this gateway to change members. For now, start a new group chat." `members` is the whole new roster, kept members as Hermes gave them. Save needs a change and 2 to 6 Bots, and waits while Bots reply (`MembersBusyNote`). A Bot that isn't in `seatable_profiles` reads unavailable, a Bot on another gateway keeps its seat, and the rest dim once six are picked. Refusals show on a card: 4129 `authority_conflict` and 5127 "A new Bot must be eligible on this gateway." in Hermes's words (the second reads `seatable_profiles` again); `room_membership_conflict` reloads the members, keeps the person's picks on them and leaves Save on; the other reasons are said plainly. Logs carry the error's domain and code only. |
| Stop | `groups.stop {room_id, cancel_id}` | **Stops the whole room.** There's no per-member stop on the gateway. The send button turns into Stop while Bots reply. |
| Rename | `groups.rename {room_id, event_id, name}` | Group Settings. Renaming keeps the history. |
| Delete Group | `groups.disband {room_id, cancel_id}` | Permanent for every member; confirmed with an alert. |

A room's row counts its members' messages since this device last read it ([inbox.md](inbox.md)
§1), and shows the count unless the room is open, also when it's still selected after going back
to the list on iPhone ([inbox.md](inbox.md) §2). Rooms keep no read mark, so the app reads
`groups.log` from 200 events before that point, page by page while `has_more` (500 a page,
Hermes' most), and never from a `since_seq` past `latest_seq`, which Hermes refuses. Under the
room's name, "N Bots" is its current members, which can include a hidden Bot and one since
deleted (Hermes keeps both; a deleted one's turn ends in `member.unavailable`), as Group
Settings' "Members · N" lists them.

A room's row in the chat list and the sidebar shows its newest message, a member's ("Ada: …") or
the person's, and that message's time, for every room, opened this launch or not
(`RoomRowLine`). `groups.list` carries no last message and its `updated_at` moves on every event,
so on each refresh where a room's `latest_seq` moved, the app reads the log's tail
(`RoomTranscript.lastLine`): the last 50 events, then four times further back up to 500 a page
while the tail holds only bookkeeping, never before the line it already has. Presence, rounds,
settling and renames never move the time. An open room's poll hands the newest message it read to
the same line, so whichever reads first, the newer message stays. "Needs you" shows only for rooms
opened since the app started (their chat model reads `groups.state`). Notifications for room
messages, all or only those that mention the person, are sent by the gateway plugin
([notifications.md](notifications.md)). Tapping one opens that room on its gateway, never a
member's Bot Chat or another room that shares members; a tap that comes before `groups.list` has
answered waits for it (up to 30 s while Bot Mode connects) rather than showing "Group chat not
found" ([notifications.md](notifications.md) §3).

### What the app does about members, the lead and pausing

- **Members change in Manage Members** on a Hermes 1.0 gateway (`groups.members.update`, above).
  The change lands in the log as `room.members_changed`, so every device draws the same divider.
  A Bot that left keeps the name and face that change gave it on what it said before.
  An older gateway keeps a room's members as created, and Group Settings says so.
- **"Lead"** is not a protocol role, and the speaking order rotates each round. The app tags the
  first member, the first Bot picked in New Group Chat, as Lead in messages, Group Settings and
  Activity. Not built yet: "Hand off to the lead".
- **Pausing one member** isn't possible on the gateway, and the app doesn't offer it. Activity
  shows each member as Replying…, Waiting, Replied, Passed or (after a failure) Paused.
- Not built yet: counting an @mention of the person in a member's text as "Needs you". Only a
  pending approval does.

## 3. Skills

| Action | Call | Notes |
|---|---|---|
| Skills page (by category) | With Bot Mode linked, `GET /api/skills?profile=<profile>` (`BackendClient.backendSkills`); without it, or when that read fails, `GET /v1/skills` (`HermesClient.skills()`) | Name, description and category, grouped by category, with search. Bot Mode's list has every skill with `enabled`, `locked` and `provenance`; the API server's has only the skills that are on. Not `skills.manage {action: "list"}`, which only plugin skills use. |
| Turn a skill on or off | `PUT /api/skills/toggle?profile=<profile>` with `{name, enabled, profile}` → `{ok, name, enabled}` (`BackendClient.toggleSkill`) | Bot Mode only. The switch moves at once and goes back if the call fails (`skill.toggle`). |
| Use | none | Puts the skill in the composer's skill tray of the chat that was open last, or of a new chat. A chat that only talks to the API server gets "Use the <name> skill to " typed instead. |
| "/" menu skills | `commands.catalog {profile}` for names, `complete.slash {profile, text: "/"}` for descriptions | Over the socket only (`SlashCatalog`). |
| Run with skills | `command.dispatch {name: <first skill>, arg: "/<other skills> <message>", session_id}`, then `prompt.submit` with the expanded message | The gateway expands the skills into the message. See [commands-and-references.md](commands-and-references.md). |
| Skills from plugins | `skills.manage {action: "list"}` (names qualified `<plugin>:<skill>`) | Shown in the plugin's "What it adds" ([connections.md](connections.md)). |
| Archive a learned skill | `DELETE /api/learning/node {id}` | Restorable. See [learned.md](learned.md). |

Not built yet: hub search, browse, inspect and install (`skills.manage {action: "search" |
"browse" | "inspect" | "install"}`; a failed install answers 5031 with a log), and Rescan
(`skills.reload`).

### Skills that are off

- With Bot Mode linked, Skills reads Bot Mode's list for the open Bot's profile, so skills that are
  off show too, with a switch and no Use; their tile fades and their words step down a level, so
  off never rests on color alone (`skillRowOff`, `skillCardOff`). A skill that's on has Use and
  its switch. `locked` is not shown and doesn't stop the switch.
- Flipping a switch turns the skill on or off for that profile at once, and goes back if Hermes
  says no. The failure floats over the foot of the page (`skillsToggleFailed`): "Couldn't turn off
  arxiv", why, "It's still on.", and Try Again. Leaving Skills dismisses it. One switch saves at a
  time per skill; a second flip while one saves is ignored.
- The footer under Tools and Apps says "Turning a skill on or off applies to new chats." whenever
  Bot Mode is linked, in every state of the page.
- On the Mac a card's menu adds Turn On or Turn Off after a divider; Use in a Chat is dimmed on a
  skill that's off (`macSkillsMenuOff`).
- If Bot Mode's list fails, Skills reads the API server's list instead and shows no switches. If
  both fail, Bot Mode's error is shown.
- Without Bot Mode, Skills lists what the API server returns, Use only, and shows the Skills setup
  row ("Partly set up", Link Bot Mode…) below Tools and Apps: a row on iPhone, a wide card on iPad
  and the Mac (`skillsGatewayOnly`). It hides while searching or when the list failed.
- A Hermes older than 0.23.6 answers `/v1/skills` with a 500. Without Bot Mode that's
  `skill.listOld` ([errors.md](errors.md) §14.4): the notice offers Link Bot Mode… and Try Again
  (`skillsOldHermes`). With Bot Mode linked the list comes from Bot Mode and that 500 is never seen.

### Skills on iPad and Mac

- iPhone shows rows (`skillRow`: glyph, name, description, Use). iPad (regular width) and the Mac
  show a grid of `Skills.skillCard` (glyph tile, name, two-line description, Use), with search in
  the toolbar: three cards a row, in iPad portrait too, where the What Hermes Learned row is its
  own card.
- Skills starts with a "Tools and Apps" row that opens Settings → Apps and Tools
  ([connections.md](connections.md)). Toolsets are not switched from Skills. While the gateway's
  tools load, the row's second line is a placeholder line (`SkeletonRows`), never the word
  Loading. Skills opened before Bot Mode connects asks for them once it does.
- The list is read once per gateway, when Skills first opens or the gateway first comes online,
  and kept while the app runs: opening Skills again shows it at once, and pull to refresh (iPhone
  and iPad) reads it again. A read that failed is tried again the next time Skills opens. A turn
  that writes a skill ("Learned a new skill" under the reply) marks the list stale: it is read
  again the next time Skills opens, or at once when Skills is on screen, keeping the old list
  shown meanwhile. That is how a new skill reaches the Mac, which has no pull to refresh. Until
  the first answer the page shows placeholders, never an empty page: a card of placeholder rows
  on iPhone (`SkeletonRows`), six placeholder cards in the grid on iPad and the Mac.
- With no skills to show, the page says why (`SkillCatalog.shown`, `skillsStates`):
  - No skills yet: where skills come from, `hermes skills` on the gateway or /learn in a chat.
  - Couldn't list skills: the reason, with Try Again (⌘R on the Mac, from the Chat menu).
  - The gateway is offline: "Skills show when it's back."
  The failed and offline notices are the warning card Memory and Learned use (`MemoryNotice`).
  A list that loaded stays shown through a later failure.
- On the Mac a card fills on hover, shows its description as help, and has a menu: Use in a
  Chat and Copy Name, then Turn On or Turn Off with Bot Mode (`macSkills`).
- At the accessibility text sizes iPhone rows stack the glyph, then the words, then Use and the
  switch (`skillsAx5`); iPad and the Mac show two wider cards a row, each as tall as its words,
  with Use and the switch at the top right (`ipadSkillsAx5`). Glyph tiles keep their size.
- The top of Skills links to What Hermes Learned. On the Mac, Skills has a Library | Learned
  picker in the toolbar (`macLearned`).
- The sidebar button sits at the top left on iPhone and iPad, as in Tasks; in iPad portrait the
  navigation placement would put it beside search, on the right.

## 4. Acceptance checks

- The roster matches `profiles.list`: pinned first, hidden Bots folded away, titles and roles as
  Desktop shows them.
- With `backend.py --roster-sections`, the sidebar shows Group chats, Home, Research, Work and
  Other Bots; a folded section shows its hand and unread number, a search opens every section
  with matches, and the grid shows the same headings. Without the flag the sidebar is one "Your
  Bots" list.
- With `backend.py --bot-chats`, Research Buddy's row reads "6 more chats" folded, with the face
  working for "KV cache papers"; opened it shows five chat rows, Show 1 More and New Chat. Tapping
  the Bot opens its Bot Chat and makes no session. New Chat says hello, makes its session only
  when the first message is sent, and the row says "New chat" until Hermes titles it. Rename
  keeps the new title on every device, Archive drops the row, and Delete is refused while the chat
  runs ("Stop the chat to delete it."). With `--older-hermes-chats` no Bot shows a chats line and
  New Chat says to update Hermes.
- The Bot widget on iPhone, small and rectangular, light and dark: Edit Widget lists the shown
  Bots of each gateway; Chat opens the Bot Chat on the widget's gateway with no new session; Talk
  calls that Bot there; the Lock Screen line is the Bot Chat's newest answer, hidden while locked
  unless Show Message Text is Always (switching from Always hides it at once), and gone with
  Never. A removed Bot keeps its face and name; a removed gateway's widget shows the default Bot;
  with no gateway the widget says "No gateway yet".
- A new Bot appears with the shape and colour picked, its Bot Chat says hello, and Desktop shows
  the same face.
- Two clients editing the same Bot's look at once both land, or the second gets "Someone else
  changed this Bot at the same time."
- A Bot Chat lookup that fails never creates a second "Bot Chat".
- `/new` in a Bot Chat compacts instead of starting over.
- Reading a Bot Chat on one device clears its unread dot on the others within about 15 s, but
  only when it was read with the app in front.
- A group chat runs its rounds, shows passes, failures and the settled divider, takes an approval,
  stops the whole room, renames and deletes after confirmation.
- Group chats show in the chat list once Bot Mode is connected, by the first roster poll after the
  gateway answers, even when its first `groups.capabilities` and `groups.list` reads failed, on
  iPhone, iPad and Mac. Mock: `POST /api/mock/setup {"states": ["groups-check-fails",
  "groups-list-fails"]}` before launch. With `no-driver` or `groups-missing`, none show and the
  check isn't repeated.
- A group chat opens on its newest messages within about a second, with no scroll, for a long
  room and a short one, on iPhone, iPad and Mac. Its column stays centered on iPad as the sidebar
  folds, in both orientations, and on the Mac as the sidebar hides and comes back. Mock:
  `backend.py --group-counts`, then `-HERMES_OPEN group:release-log`; on iPad,
  `GroupChatUITests`.
- A group chat's row shows its newest message and that message's time within a refresh of it
  arriving, with the list on screen and with another chat open, for a room opened earlier this
  launch and left, and for one never opened. Mock: `backend.py --group-counts`, then `POST
  /api/mock/room-say` with `{"room": "launch-crew", "text": "Status check", "reply": "…"}`
  (with `X-Hermes-Session-Token`, as in [development.md](development.md)): the last member's words
  in the second round are `reply`, so each post leaves a newest message of its own to look for.
- A Bot Chat's title says "Waiting for your approval", "Has a question" or "Needs a key" in orange,
  with the face idle, while the turn waits for the person, and the handle while the Bot works. It
  goes back to the handle, "Active now" or "Working in the background" once the person answers.
  The face and the name don't move as the line changes, on iPhone, iPad and Mac. Mock: "approve",
  "clarify open", "sudo" and "slow" in a Bot Chat.
- A Bot Chat shows its Bot's cards and no one else's: on the mock, Hermes counts 1 needs you, 1
  running, 2 ready, 2 waiting and 1 done; the Writer Bot 1 needs you and 1 done. Inspect opens the
  card on its Board, Open Chat its chat, and Mark Done moves an allowed card to Done. A refused
  Mark Done (a card whose checks failed: `POST /api/mock/kanban/act {card, "action": "review",
  "ok": false}`) leaves the
  card where it was with "Couldn't mark it done." and Hermes's reason. A Bot with no cards, and a
  gateway without the backend, show no line. On iPhone, iPad in both orientations and the Mac,
  in light and dark, at the largest text size and with Increase Contrast.
- Archive and Start Fresh, from the Bot's menu or from the failure row after "no result", archives
  the chat on Hermes (Desktop shows it under Archived, untitled, with all its messages), shows
  "Starting fresh…" while it runs, and opens an empty chat for the same Bot; the next message
  creates a new "Bot Chat", whose top shows the "Started fresh" divider. Cancel changes nothing.
  The menu item is dimmed while a reply runs. With `--keeps-bot-chat-title`, or the archive
  refused with `/api/mock/fail`, the error alert shows and the old chat is still the Bot's chat.
  With Up Next paused after Stop, the same messages show in the new chat, still paused, and Resume
  sends the first there.
  On iPhone, iPad and Mac, in light and dark.
- Use on a skill puts it in the tray of the last chat, or of a new chat.
- Opening Skills a second time asks the gateway for nothing and shows the list at once; the first
  time it shows placeholder rows until the list arrives.
- On the Mac, a launch on a Bot or a chat (`-HERMES_RESTORE bot:default` with `-HERMES_OPEN
  bot:default`, or `-HERMES_RESTORE session:<id>` with `-HERMES_OPEN_SESSION <id>`) shows its chat
  under its selected row every time; clicking the selected row again keeps it.
- A Bot turn whose end the app misses stops showing as working within seconds of the socket
  coming back, in the list, the Mac sidebar and the grid, on a device with its chat open or not. Mock: "slow" in a Bot Chat, then
  `POST /api/mock/restart-gateway` (or `/api/mock/drop-sockets {"outage": 25, "reap": 20}`) while
  it runs.

Edit Bot shows a Bot's colour at its nearest swatch (345° is red, not pink) but writes colour and
shape only when the person picks another one, with `custom: true`. A hex colour, a hue between
swatches or the colour Hermes derives from the name stays as it was when only the title or role
changes (`BotDraft.changesColor`, `BotRoster.updateBot`).

Against the mock backend with `--withhold-token page`, the Bots page and the sidebar show "Bot
Mode needs the session token" with the steps and Sign In…; with `--password pw` and no password
saved, "Sign in to Bot Mode on <name>"; with Bot Mode's address set to the gateway's port, "Bot
Mode's address is the gateway, not its backend" with Edit Backend….

## 5. Setup

Bots need Bot Mode ([setup.md](setup.md) §4.1). On a gateway's Webapp (Hermes 0.23 and later)
Bot Mode can't sign in by itself: the roster and the sidebar show "Bot Mode needs the session
token" (`bot.tokenWithheld`, [errors.md](errors.md) §7.2) with where to copy the token, Sign In…,
which opens Edit Gateway, where Session token takes it, and Copy Steps. Every other Bot Mode
failure (a sign-in needed or refused, the gateway's address, a backend not answering) shows its
own §7.2 row in the same card, with "Chats still work." and its fix.
A Bot Chat's cards also need the Board ([board.md](board.md) §8); without it they don't show, and
the chat says nothing about them. Group chats need the room service, two Bots and turn isolation
off (§4.12): with it on, the room shows a note with Turn Off… above the composer, and New Group
Chat a setup section; with one Bot, New Group Chat says to make another.
A Bot's other chats (§1.2b) need a Hermes that lists a profile's sessions
(`/api/profiles/sessions`); an older one keeps the Bot Chat and shows New Chat disabled, with
"New chats need a newer Hermes on <gateway>." ([setup.md](setup.md) §4.1a).
