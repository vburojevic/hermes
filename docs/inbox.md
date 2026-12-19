# Unread and live activity

How the chat lists and the chat itself show what's new and what's happening, in the spirit of
Telegram and Grok's Bots. The design's components live in `blocks/inbox.elyx`; the screens are
`inboxChats`, `inboxBots`, `inboxUnread`, `inboxCaughtUp`, `inboxSwipe`, `inboxRowMenu`,
`chatOpenedAtNew`, `chatReadingLive`, `chatNewBelow`, `botChatTyping`, `groupChatMention`,
`chatReplyQuote`, `chatReplyQuoteSent`, `ipadInbox` and `macInbox`.

| Code | What it is |
|---|---|
| `HermesKit/Inbox` | The rules, with tests: `ReadMark`, `UnreadCounter`, `NewMessagesMarker`, `MuteList`, `JumpPill`, `InboxTime`, `ActivityLine` / `ActivityTracker`, `LastLine`, `QuotedReply` |
| `UnreadStore` | One per gateway: each row's badge, Hermes' read marks, counts, mutes, how far each chat was read and where it was left |
| `LiveActivity` | One per gateway: each chat's activity line |
| `ReadRecheck` | When to ask Hermes again about read marks, shared by the chats and the Bots (`BotRoster`) |
| `Views/Inbox` | The rows, badges, activity line, filters, swipes, the New Messages line, the jump pill, the group chat's thinking line, the reply bar and the quote block |

## 1. Read state

Hermes keeps one read mark per chat, `last_read_at`, shared by every device and Hermes Desktop
(`hermes_state_sessions.py`: `set_session_read`, `session_unread`).

| Value | Meaning |
|---|---|
| `null` | Never tracked: read, on every device. The app icon badge doesn't count its replies either, even from a notice on a sleeping iPhone, until a read marks it ([notifications.md](notifications.md) §2 Badge) |
| `0` | Marked unread by hand: the row shows a dot, not a count |
| A time | Read up to then |

Unread means `last_active > last_read_at` (with half a second of slack for Hermes' clock). Any
activity counts, your own messages and turn heartbeats included, so the app marks a chat read
again after each turn it watched end.

| Need | Call | Notes |
|---|---|---|
| Read marks for the list | The dashboard's `GET /api/sessions?order=recent&limit=100` (`BackendClient.recentSessions`) | The API server's rows (`HermesClient.sessions`) carry no `unread` or `last_read_at`, nor does the JSON-RPC `session.list`; the dashboard's do. So with Bot Mode linked, chats get Hermes' marks; without it, a watermark kept on this device (seeded on first sight), and read state doesn't sync |
| Mark read | `PATCH /api/sessions/{id} {unread: false}` on the API server (`HermesClient.setSessionFlags`) | Stamps the mark at the gateway's now. Only when the chat was unread. A gateway older than the field answers `400 unsupported_session_field`; then the dashboard's fenced `markRead` (via `mutation-snapshot`, else the plain PATCH with `profile`) |
| Mark unread | The same with `{unread: true}` | Sets the mark to 0 |
| Read elsewhere | `sessions.changed` (no payload; it fires when any session column it watches moves, `last_read_at` included, at most every 2 s, and so all through a streaming turn). The app turns it into one tick for everything that follows it (project lanes, read marks, the roster, the chat list, live lines): a quarter second after the first change, then at most every 3 s while changes keep coming, every 30 s while the Mac app is behind other apps | `ReadRecheck`: ask at once, then at most every 3 s while changes keep coming; between changes every 15 s (60 s while the Mac app is behind other apps), backing off to 2 minutes while something stays unread. The chat list itself is fetched again too (at most every 3 s), so rows move to the top |
| A mark this device just set | | Holds until Hermes' rows agree, or for 10 s, so an older page can't undo it |
| Bots | The Bot Chat's own mark (`GET /api/sessions/{id}?profile` → `last_read_at`; `BackendClient.readMark`) | `BotRoster` as before (opening a Bot Chat marks it read), plus Mark as Unread and picking up a mark of 0 from other devices (read Bots are asked at most every 30 s) |
| Group chats | none | Rooms have no read mark for the person. This device keeps the last event seen per room (`groupSeen.<gateway>`); a room's count is its members' messages after it (`groups.log`), refreshed when `latest_seq` moves. The log is read page by page from 200 events before that point (`RoomTranscript.countUnread`), so a long room counts all its news and a reply quoting the person's earlier message is still a mention; a read that fails is tried again at the next refresh. A room read on another device reaches this one through the push plugin (`read`, [notifications.md](notifications.md) §2 Reading): it's read here too unless it moved since |

### Counting

The gateway has no count; the app counts (`UnreadCounter`).

- An unread row's newest 100 messages (`GET /api/sessions/{id}/messages?limit=100&order=latest`,
  the Bot Chat's from the dashboard) are folded with `TranscriptBuilder` and counted after the
  mark.
- **Counted:** each reply that ended a turn (an answer after the steps, one however many tool calls
  it made), each Bot's message in the chat (`message_agent`, a group member), each routine delivery.
- **Not counted:** narration, tool calls and their results, reasoning, notices, run events, a reply
  that is only a silence marker (`[SILENT]`, `NO_REPLY`), compaction summaries, your own messages
  and your own commands' results. A chat whose only news is your own message (sent from another
  device), a heartbeat or a compaction shows nothing.
- **Run events:** a background process a tool started wakes the chat while it runs. Hermes stores
  each wake as an `internal_notification` row: a heartbeat (`[Background process … heartbeat #N`),
  and every process wake ends with Hermes's footer (`[INTERNAL NOTIFICATION — generated by the
  Hermes gateway…]`, `gateway/run_notifications.py`). It shows as a notice in Hermes's own words
  ("Background process output after 2m: make test", `heartbeat_display_text`), never as an
  automation's message, and the model's silent answer to it isn't news. Each one used to count, and
  so did each `[SILENT]` answer in a chat, so a reply that started a long build counted one more for
  every heartbeat (#83). The model's reply when the process ends is a message. Hermes stores a compaction's handoff summary as an ordinary message,
  the person's or its own; the app knows it as Hermes' session search does (`CompactionSummary`,
  mirroring `_is_compaction_summary` in `tools/session_search_tool.py`).
- Capped at "99+". With a mark of 0, the dot.
- A row is counted again when its `last_active` or its mark moves, at most every 2 s, and not while
  its turn runs (its row moves with every heartbeat; it's counted when the activity line ends). The
  rows are built and counted off the main actor. Counts are
  cached per gateway on the device (`inbox.<gateway>` in `UserDefaults`: ids, times and counts,
  never message text), so the list draws them at once on launch.
- A running turn shows no count until it ends (the activity line says what's happening).
- A cached count stands only for the mark it was counted from (`BadgeScope.lastCount`). Read with
  3 new and then given one more, a row used to say 3 until it was counted again; now its row is
  blank and it's off the segment counts until the new count lands, usually within 2 s. The badge
  keeps only what the push layer already noted for that chat meanwhile (`docs/notifications.md` §2
  Badge); on the Mac, which has no extension to note it, the chat is off the Dock until then.

### Muting

The gateway has no mute; it's on the device (`MuteList`), per gateway: For 1 Hour, For 8 Hours,
For 1 Week, Until I Turn It Back On. A swipe mutes until turned back on.

- A muted chat keeps a grey count and shows the slashed bell; it's left out of the back button's count,
  the mode switch and the app icon badge.
- The mutes are shared with the Notification Service (`PushShared.setMutes`, under the chat's key
  and its live session id). It delivers a muted chat's notices quietly (`interruptionLevel =
  .passive`, no sound). Approvals, questions, keys and mentions in group chats still alert
  (`PushNotice.quietWhenMuted`). See `docs/notifications.md`.
- Not done: syncing mutes between devices (`NSUbiquitousKeyValueStore` would need the iCloud
  key-value entitlement on every App ID).

### What this device remembers

Per chat: the last row it showed (`seenThrough`, for the New Messages line next time) and, when a
chat was left scrolled up, the row at the top (it opens there next time unless there's something
new). Each row's last message (`LastLineBook`): Hermes' list rows carry the first message, so
the app reads the last one itself and keeps it on the device (`LastLinesCache`, in Caches with the
transcripts), with the time it was written and the chat activity it was read at. A launch shows
them before the gateway answers; a line kept without its time is read again once. The list
itself is kept the same way and its first screenful is in the window's first frame
([connecting-and-voice.md](connecting-and-voice.md) §8). The list then grows 40 rows at a time as a
scroll nears the end of the rows listed (`ChatListSnapshot.limit`): a Mac list measures every row
it lists, on screen or not, so listing all 200 after the first frame, or after a gateway switch
rebuilt the list, held the window up while it measured rows nobody could see. Once every chat
shown is listed the limit stops growing, and once a scroll reaches the gateway's next page, the
list stays whole.

- **The chats the app follows** (open, or opened this launch): the line follows the chat as it
  changes, the reply that just ended included, before Hermes stores it (`rowLastLine`: the rows,
  then the message on its way and the finished turn). It moves when the turn ends or the rows
  reload, not on each word. It stands for now while something isn't stored yet, else for its
  newest row's time, so the copy kept on the device never puts back an older line.
- **The others**: when a row's activity (the list's `last_active`, a Bot's chat's) moves past
  the activity its line was read at, by more than a second, the chat's newest 8 rows are read
  again: the Bots, the 20 newest chats and each project's newest three (the tree's preview rows)
  as soon as the lists move, rows further down as they
  come on screen, 4 reads at a time (1 while the Mac is busy), once per activity. A chat in a
  turn shows its activity line and is read when it stops.
- **Group chats**, open or not, opened this launch or never: when a room's `latest_seq` moves, the
  list refresh reads its log's tail for the newest message, a member's or the person's
  (`RoomRowLine`, [bots-groups-skills.md](bots-groups-skills.md) §2); an open room's poll hands
  over what it read. Presence, rounds, settling and renames move `updated_at` but not the line or
  its time.
- A line read at an earlier activity never replaces one read at a later activity: reads come
  back in any order, and one asked for before the reply landed mustn't bring back the message.

## 2. The rows

Two lines: 62 pt on iPhone and iPad, 46 pt on the Mac with 13 pt type (`InboxMetrics`).

| State | Line 1 | Line 2 | Trailing |
|---|---|---|---|
| Read | Title, time grey | Last message ("You:" or a Bot's name before it) | – |
| Unread | Title semibold, time primary | Last message, brighter | Ink count |
| Marked unread | Semibold | Last message | Ink dot |
| Muted | Title, slashed bell, time | Last message | Grey count |
| Live | Semibold title, still ink rail at the leading edge | The activity line, shimmering | – |
| Needs you | Semibold | Orange hand + what it needs | Orange hand badge |
| Draft | Title | **Draft:** then the draft (a chat or Bot Chat opened this launch, `RowDraft`) | – |
| Failed | Title | Red triangle + "Stopped: …" until opened | – |
| Mention (group chat) | Semibold | Last message or who's working | @ badge, then the count |

- Pinned first, then by each row's time, newest first; no date sections (`RowTime.ordered`).
- **A row's time is its last line's message** (`RowTime`): the newest message a person or a Bot
  wrote (a reply: when it ended), the same one line 2 shows. It's also what the row sorts by, in
  the chats, the Bots, group chats (their log's newest message) and a project's lanes. A project
  takes the newest of its chats' times (`RowTime.ofProject`, [projects.md](projects.md) §2), and a
  search result its chat's row's ([search.md](search.md) §2). Hermes'
  `last_active` moves for more than messages, so it only stands in until the line is read:
  - it's the newer of the turn heartbeat (`last_activity_at`, stamped about once a minute by any
    turn: API calls, tools, compaction, retries) and the newest stored row of any kind, a
    compaction's summary and tool rows included (`hermes_state_common._sql_session_last_active`);
  - a Bot's `canonical_session.last_active` is its tip's heartbeat alone, and a compaction starts a
    new tip, so it moves too;
  - a Bot's `last_session` is the profile's newest session of any kind but workers, so a routine's
    run in a session of its own (`source='cron'`, also when it delivers nothing) moves the Bot's
    `last_active` without a word in its chat.

  Opening, reading, resuming or re-attaching a chat moves nothing, nor do notices ("Background
  process finished"), tool steps, titles or compaction summaries. While a turn runs in the chat the
  row stands at its activity (so it rises), and when the reply ends it settles at the reply's time.
  A row with no messages uses its creation time (a Bot's `created`). A chat opened from elsewhere
  before the list has it (the Board, a task's run) has no time until its line is read.
- The time reads "now", "2 min", "14:21", "Yesterday", "Thu", "12 Oct", "12 Oct 2025"
  (`InboxTime`), in the system's calendar and time zone, the same on every device. It redraws only
  when its words change (`InboxTime.nextChange`): each minute in the first hour, then at midnight,
  so an idle list wakes nothing.
- Projects stay above the chats, collapsed with their count ("Projects · 3").
- Bot rows (`BotInboxRow`) have the face at 44 pt (32 on the Mac) in the mood of what it's doing
  (`ActivityLine.faceMood`, `docs/bot-faces.md` §5.9). Group rows (`GroupInboxRow`) stack the
  members' faces with whoever is working in front.
- Line 2 is one line, cut at the tail.
- **Hairlines** (`chatRow.rule`): a chat row ends in a 0.5 pt hairline in the separator colour
  (darker with Increase Contrast), inset to the text on both sides: 12 pt in from the row's edge,
  8 pt on the Mac, matching its 8 pt row padding (the design pads 10). None under the selected
  row, none under the row above it (the wash parts them already) and none under the list's last
  row (`InboxRowChrome.showsSeparator`). On iPhone the list shows no selection, so only the last row
  goes without. Each row reads the selection itself and learns only the key of the row below it,
  so picking a chat still redraws rows, not the sidebar. Bot and group rows draw none.
- **Each row redraws for itself.** A row reads its own badge and last line (`UnreadStore.slot(for:)`)
  and its own activity (`LiveActivity.slot(for:)`), and whether it's selected from its own entry
  (`SelectionTracker`), never the whole list's. A count changing, a line arriving or a selection
  moving redraws the rows it's about, and a chat writing its reply redraws only its line: the
  face and the rail read whether the chat is live and the face's mood, which a reply's words don't
  change. A group chat's row reads its room's newest message and mention from the room's own
  entry (`GroupRooms.rowSlot(_:)`), so news in one room redraws that row alone. A roster poll
  hands every row its room afresh; the row keeps only what it shows of it (name, members), and
  reads the room's time from its own entry, only before the first message and while a turn runs,
  so a poll that moved a room's log without changing what its row shows leaves every row alone.
  A Bot's row and its tile read what they show of the roster (photo, other chats and their read
  marks, the open chat, work elsewhere, active, new, hidden) from that Bot's own entry
  (`BotRoster.botSlot(_:)`, `BotChats.share`), written only when it changes, so another Bot's
  photo, chats or work redraws neither.
  The hidden Bots under "Hidden · N" read their list on their own, so a roster read that re-sorts
  them redraws none of the rows above. The last lines read at launch land together, at most once
  a frame. Entries for chats that left the list go.
  The entries share one table (`RowSlots` in HermesKit, with its tests): a value is written only
  when it changes, and a selection or open chat moving touches two rows.
- **The rail** (`chatRowLive`): a chat Hermes is working on (its activity line shimmers:
  starting, thinking, writing, a tool, helpers, a routine) has a still 3 pt ink rail in its
  leading padding, 4 pt in from the row's edge (2 pt on the Mac), as tall as the two lines, so it
  clears the text and nothing in the row moves for it (`InboxRowChrome.showsRail`). It isn't on a
  row that waits for you (orange), one sending to the gateway, or one that stopped. It never
  moves: the shimmer is the row's one moving thing, and with Reduce Motion the line stands still
  in grey and the rail stays (`chatRowLiveStill`). Hover and selection wash the row behind it and
  never move it; the title, time and marks keep their places on a selected running row.
- Only the open chat's row hides what's new (`BadgeScope.rowBadge`): it's read as it's shown. A
  chat backed out of on iPhone (or an iPad window as narrow) stays selected under the list but
  isn't open, so its row shows its count, its @ and its draft, a Bot's and a group chat's too.

### The activity line

One line per chat (`LiveActivity`), the same words on the row, the jump pill and the Live
Activity's first state.

| Source | Line |
|---|---|
| `session.active_list` status `starting` | "Starting…", shimmering |
| `working`, preview still the prompt | "Thinking…", shimmering |
| This device's message waits for the gateway, away or busy (`ConversationModel.deliveryNote`, [chat.md](chat.md) §4) | Clock + "Waiting for <Mac>…", still: nothing works on it yet, and the Bot's face rests |
| `working`, preview moved on | Writing: “the newest ~40 characters” |
| A tool running (chats the app is attached to) | The tool's glyph and what it does ("Running swift test"), with the plan's progress ("· 2 of 3") |
| Helpers running (`subagent.*`, attached chats) | "3 helpers working" |
| `waiting`, or an approval, question or key in an attached chat | Orange hand + "Waiting for your approval" / "Has a question" / "Needs a key" |
| The last turn failed (an attached chat's error, or a `failed_turn` row seen while counting) | Red triangle + "Stopped: …" until opened |
| A Bot answering another Bot (Hermes's one-shot `hermes -p <bot> chat`, not in `session.active_list`; read from its Bot Chat's stored rows, `BotRoster.runningElsewhere`) | The open call's glyph and what it does ("Running a command"), else "Thinking…" ([chat.md](chat.md), a turn going on elsewhere) |

- `session.active_list` lists the live sessions in the dashboard's gateway process (Bot Chats,
  chats run over Bot Mode, Hermes Desktop). Turns run on the API server (`/v1/runs`) by other
  devices don't appear; this device's own runs come from the chat itself. It's asked every 5 s
  while active with a list on screen (backing off exponentially to 15 s, 30 s, then 60 s when idle,
  and resetting on activity or 0.5 s after a `sessions.changed` tick). One answer
  serves the chat list and the projects' running chats (`ProjectsModel.activeSessions`: a
  request under way is joined, a recent answer reused). A Mac app behind other apps asks at most
  every 30 s (backing off to 60 s when idle) and not on changes (its list never leaves the screen,
  and the dashboard is often the busy process on that Mac); coming to the front asks at once.
  Hermes' `preview` is the prompt until the first words, then the reply; `ActivityTracker` tells
  them apart by watching it move.
- There is no `tool.progress` event and no step counts in Hermes' events: "212 of 240" isn't
  available; the plan's progress is.
- Attached chats update at most 4 times a second.
- Without Bot Mode the chat list is fetched again every 15 s while it's on screen.

## 3. Motion

Quiet and quick; with Reduce Motion only cross-fades. Only one thing moves in a row: the activity
line's shimmer (`ShimmerText`, [chat.md](chat.md) §4a); waiting for you and stopped are solid and
still. Decorative loops hold still when the window is behind, occluded, screen-locked, hidden in a
sidebar list (`KeptList`), off screen, or in Low Power Mode (`pausesDecorativeMotion`). The shimmer is a Core Animation layer (`ShimmerLayer`): with a Bot
working and the list on screen the app's CPU went from about 8% of a core to 1%. Its moving part
exists only while it moves (`DecorativeLoop`):
a `repeatForever` doesn't stop when its value is set back without an animation, and a pulsing dot
in a list row hidden for reuse kept a Mac core at 100% with the window in the back. A hidden row gets
no `onDisappear`, so the Mac sidebar starts a new list when it swaps its rows (mode, filter,
search).

| Element | Motion |
|---|---|
| Count appears / changes | Scale 0.6 → 1 (spring 0.3 / 0.7), digits roll (`.numericText`) |
| Live rail | Still: fades in and out (0.2 s) as a turn starts and ends, never moves |
| Activity shimmer | A soft `thinking-shimmer` band, the words' full ink, crosses them at a steady pace every 1.6 s, then rests ([chat.md](chat.md) §4a) |
| Activity text | Cross-fades when the chat does something else (thinking, a step, writing); a reply's newest words, at most 4 updates a second, switch in place. Cross-faded, a streaming chat's row was always mid-fade, and on the Mac that fade is drawn on the CPU: about a third of the app's main-thread time while an essay streamed (`ActivityLine.fadeKey`) |
| Rows | Spring to the top (0.4 / 0.85) |
| New Messages line | Fades in with the chat, out (0.3 s) |
| Jump pill | Rises 12 pt with scale 0.9 → 1; its content morphs |
| The live line before the first words | Fades in with the turn header; its words cross-fade into the running step, then "Worked for …" |
| Haptics | A tick when messages arrive below (never as they're seen), a light impact on a jump |
| Sounds | Off; Settings → Chat → Sounds plays soft sent and received sounds |

## 4. In the chat

### Opening a chat

- On iPhone the chat list is the first screen and a chat opens on top of it. A launch comes back
  where the window was, the way the system restores apps: a chat that was open is open again,
  already pushed, with the back button to the list; a window that was back on the list opens on
  the list, its last chat selected under it but not open (`BotWorkspace.openAtLaunch`).
- A chat deleted or archived while it's open, or a Bot removed while its chat is open, goes back
  to the list rather than leave an empty screen (`CompactNavigation.dismiss`).
- Just before a chat opens (`BotWorkspace.selection` `willSet`), the store notes how far it was
  read (`UnreadStore.noteOpening`). Opening isn't reading: what's been on screen is (below).
- Something new: the transcript finds the New Messages line (`NewMessagesMarker`): above the head
  of the first new turn (the message that started it, when that's new too), or the first new Bot
  message. A chat left half-way resumes after the last row this device showed.
- It opens with the line a quarter of the way down; when everything new fits on screen, at the
  end with the line in view. If the rows on the device stop short, it waits up to 1.2 s for the
  gateway's.
- Settings → Chat → Open chats at: First Unread (default) or Latest (the line is still drawn).
- Settings → Chat → Keep chat at bottom when sending: off (default), sending turns the page; on,
  the message you send stays at the bottom and the reply fills in below it (`docs/chat.md` §4).
- The line stays until the chat closes, and never appears for messages that arrive while it's
  open.
- Nothing new: where it was left scrolled up, else at the end.

### Marking read

- Read follows what's been on screen. On the gateway when the newest message has been on screen
  for a second, or on a jump to the end (`TranscriptView.markRead`): chats and Bot Chats alike,
  also while a Bot works on screen (at most every 10 s, `ReadThrottle`, the last carrying what came
  meanwhile). Opening a chat at its newest message reads it all at once; opening it partway up
  reads nothing until you reach the end.
- Only where someone can be reading: the app in front, on the Mac the window in front
  (`controlActiveState`) with the screen unlocked and awake (`ScreenLock`). A window behind
  another, a locked Mac and notification previews never mark anything read.
- Out of front, the open chat counts like any other (`UnreadStore.readingKey`,
  `BadgeScope.reading`): a reply in a chat left open on an iPhone that locked, or on a Mac behind
  other apps or locked, shows on its row, on the icon or Dock and in a notification. A Bot's turn
  or a group chat's message that ends then isn't marked read either (`BotRoster.turnFinished`,
  `GroupChats`). Every move in or out of front (active, background, another app in front, lock
  and unlock) counts again at once (`UnreadStore.frontMoved`), and coming back to the open chat
  at its end reads it within a second, unlocking a Mac included.
- Only the open chat (`BadgeScope.readsAsShown`). On iPhone, a chat you went back from stays
  selected under the list, its transcript still there, but what comes in then isn't seen: its row
  shows it (§2) until you open the chat again.
- Scrolled up with new messages below, the chat stays unread: Hermes' mark only means "read until
  now" (it stamps the time it lands, there's no "read up to this message"). This device remembers
  how far it got; the jump pill offers what's new below.
- A mark that doesn't reach the gateway (busy, offline) waits in the read outbox (`ReadOutbox`,
  kept on the device) and goes when it answers, after 5 s, 15 s, 45 s, up to every 5 minutes;
  marks only move forward, and a waiting mark is dropped once new messages came into its chat
  (sending it then would mark them read unseen).
- Mark as Unread (menu, swipe, ⇧⌘U); opening the chat clears it.

### The jump pill

A glass capsule 12 pt above the composer, shown once you scroll up (`JumpPillView`), while it
fits between the bars: a "/" or "@" menu that takes that room hides it ([composer.md](composer.md) §1).

| Below | Pill | Tap |
|---|---|---|
| Nothing new | The round arrow | To the end |
| A turn running | "Hermes is writing…" or the running step, shimmering | To the end, following |
| New messages | ↓ "2 new messages" | To the first (a quarter down), then to the end, following |
| A mention (group chats) | Face + @ + "Ada mentioned you" | To the mention |
| A Bot chat | The Bot's face leads | As above |

Mentions come first, then new messages, then the running turn (`JumpPill.choose`).

What counts is every message below where you got to (`NewMessagesBelow`), in the chat's order:

- Leaving the end, what's there is seen. From then on, every message that lands below counts,
  however many come in one update (a chat read again while another Hermes process held it) and
  in whatever order their replies end. A reply still running isn't seen while it runs: it counts
  once it ends, wherever its stored copy lands (above messages that came in while it ran, too),
  unless it's on screen then.
- Messages count as seen as they come on screen (`onScrollTargetVisibilityChange`), with
  everything above them, so the count only goes down as you read. Scrolling back up doesn't
  count them again.
- Where you got to is kept by the row and its neighbours, so a reply settling into the stored one
  or a reload under new ids neither counts it again nor counts the whole chat.
- The first tap goes to the first new message and the next to the end. Messages that arrive
  after the first tap, or scrolling back up above where it went, start over at the first new
  message.
- The tick sounds once per update that brings messages, never as they're seen or as rows change
  identity. Group chats count their members' messages the same way.

### Before the first words

Every chat, a Bot's included, shows the turn header's live line ("Thinking…", shimmering) from the
moment the message goes until the reply's first words. No typing bubble, no dots, no face in the
transcript. The Bot Chat's toolbar face looks up; its subtitle keeps the handle. Group chats name
who's thinking (`BotThinkingLine`): the Bot's face thinking, without dots, and "Ada is thinking…"
shimmering, one line per Bot, at most two, then "+1 more" (`RoomTranscript.thinkingMembers`).
[chat.md](chat.md) §4a has the rules.

### Reply with a quote

- **Start:** the message menu's Reply (on replies and your messages), Reply to Words… (a sheet
  where you select the words), or a swipe left on a message. Replies with code blocks or tables
  scroll sideways themselves, so they take Reply from the menu.
  - On the Mac, words selected in a finished reply quote in one step (`selectionReplyButton`).
    Reply floats 6 points under the selection's end, kept inside the reply's column, or 6 points
    above its first line when below would reach the composer or the chat's faded edges
    (`QuotedReply.SelectionPlacement`). It shows once the drag that selects ends, and steps aside
    while the selection is empty or only spaces, while the chat scrolls, while a reply streams and
    while the selection's menu is open. The selection's own menu puts Reply above the system's
    items (macOS may still add Ask Siri at the very top), and Chat → Reply to Selection (⇧⌘R)
    does the same from the keyboard; it is dimmed when no words in a finished reply are selected.
    Reply clears the selection and puts the cursor in the composer. Right-click outside the
    selection still opens the message menu. Reply to Words… stays, for picking words from the
    whole reply.
  - On iPhone and iPad, words selected in a finished reply quote in one step too. A long press on
    the words selects them in place ([chat.md](chat.md) §3), and Reply comes first in the edit
    menu, before Copy and the system's items, for a selection that isn't only spaces. Reply quotes
    the selected words from that reply, clears the selection and puts the cursor in the composer;
    selecting more and choosing Reply again adds another quote, up to three. A streaming reply and
    your own messages aren't selectable in place: their long press opens the message menu, as a
    long press off the words does (a code block, a table, an image, the margin) and as "…" and
    VoiceOver's actions do. Select Text and Reply to Words… stay in that menu.
  - On iPhone and iPad the swipe is a UIKit pan that begins only on a drag to the left
    (`SidewaysSwipe`): a SwiftUI drag on each reply took the chat's vertical drags, and the chat
    stopped scrolling under a finger that started on a reply. A drag to the right from the
    screen's edge stays the system's back swipe. The message follows the finger from where it
    touched down (`SidewaysSwipe.travel`), so it replies when let go 64 points to the left of
    there, and a shorter swipe springs back.
  - On the Mac a mouse drag to the left does it, and so does a sideways scroll: a trackpad's or a
    Magic Mouse's swipe, or a mouse that scrolls sideways (`SidewaysScroll`). SwiftUI has no
    scroll-wheel events, so the message reads them from the window before the chat does. A scroll
    that starts up or down stays the chat's, and one that starts over something scrolling sideways
    inside the message (a widget's strip of hours, a wide table) stays that one's.
- **Composing:** the reply bar ("Replying to Hermes", the quote, ✕) sits in the composer and the
  passage flashes where it is. Quoting never scrolls the chat to the passage (`QuotedReply.Flash`):
  the chat counts a row as visible only once 40% of it shows, so a tall reply read near its top
  would otherwise count as off screen. At the end of the chat, the bar's own height lifts the last
  lines by that much.
- **Several quotes:** each Reply adds a passage to the bar, up to three, in the order they were
  picked (`QuotedReply.Draft`, `replyQuotes`). The same passage of the same message is added once
  (it flashes again). Two or three show under "Replying with N quotes", each with its own ✕; on a
  short iPhone screen the list stops at 120 points and scrolls. In iPhone landscape, typing on a
  hardware keyboard shows only the head, and with the keyboard on screen the quotes are counted in a
  chip in the buttons' row ([composer.md](composer.md) §1). With three in the bar, Reply adds
  nothing and the bar says "You can quote up to 3 passages. Remove one to add another."
  (`replyQuotesLimit`) until one is removed. The bar says the same when a draft set aside to edit a
  queued message comes back to a bar with no room for all its quotes.
- **Sent:** each quote as its own `> quote` lines, in order, each followed by a blank line, then
  your words (`QuotedReply`, at most 280 characters per quote). Quotes go only with words of
  your own: without them they stay in the bar. Every way a message goes takes the bar's quotes
  and empties it: Send, and while Hermes works Steer, Redirect, Send Next, Ask Aside and Run in
  Background, and a queued message edited and sent again ([follow-ups.md](follow-ups.md) §1).
  Hermes needs nothing new.
- **Shown:** leading block quotes are drawn as quote blocks (`QuotedBlock`), one per quote, never
  as ">". Up to three leading block quotes separated by blank lines are read as quotes, so a
  message whose own words open with a block quote shows it as one more quote block. This device remembers each quote's author and row by a hash of the quote
  (`QuoteMemory`); tapping one goes back to its passage. Elsewhere the quotes show without an
  author.

### Mac

⌘↓ Jump to Latest, ⌥⌘↓ / ⌥⌘↑ Next / Previous Unread Chat, ⇧⌘U Mark as Read / Unread, ⇧⌘R Reply to
Selection (Chat menu).
The design also gives ⌥⌘↓ to "next mention"; in group chats the mention pill does that.

## 5. Lists: filters, menus, swipes, counts

- **Filters** (Chats and Bots): one filter button (`inboxFilterMenu`; `InboxFilterButton`) with a
  menu: a Show section, then Only Unread n, Only Needs You n, Only Running n (one at a time;
  turning the one that's on off shows everything again), then Clear Filter while one is on, then
  Mark All as Read. On iPhone it leads the root's bottom toolbar, on iPad it sits in the
  sidebar's toolbar, on the Mac in the source list's titlebar and as View ▸ Filter. For anything
  but This App with no Only the button fills, and VoiceOver reads both choices ("This App",
  "Other Platforms, Unread"). Bots has the same Only choices without Show, and keeps its own
  (§5a). While an Only is on, a heading card above the rows names it with its count, says what it
  covers and has Clear (`filterHeading`, `InboxFilterSummary`). At accessibility text sizes Clear
  sits below the words, so a narrow sidebar keeps its width for them.
- **Show** picks which chats the list holds, by the session's `source`
  ([sessions-and-models.md](sessions-and-models.md) §1; `SessionOrigin`, `InboxShow`):
  - **This App**, the default: chats started here, in Hermes Desktop or another API client (no
    source, `api_server`, `desktop`, `hermes_app`, `gui`), plus any chat the person pinned,
    wherever it came from. A new gateway starts here. On Hermes Agent 1.0 an interactive chat is
    stored as `source` `local` with the surface it was created on in `created_source`
    (`desktop`, `cli`, `tui`, `acp`…), which the peer refresh leaves alone, so a `local` row is
    read by its `created_source`: `desktop`/`gui`/`hermes_app`/`api_server` are this app's chats,
    and `cli`/`tui`/`acp` are Other Platforms. A `local` row with no `created_source` stays under
    Other Platforms.
  - **All Chats**: every chat, scheduled runs left out (below).
  - **Other Platforms**: the terminal, messaging platforms, editors and the Board's workers
    (`cli`, `tui`, `telegram`, `discord`, `acp`, `kanban`…).
  - **Scheduled Tasks**: the runs of scheduled tasks (`cron`) that have something in them.

  The device keeps the chosen Show and Only for each gateway, Chats and Bots apart, so a launch
  starts where the person left them (`InboxFilterPreferences`). A gateway with nothing saved
  starts with This App and no Only. Removing a gateway forgets its choices.

  **Scheduled runs aren't chats** (`ScheduledRuns`). Hermes's scheduler runs each task in a
  session of its own (`source` `cron`, an id like `cron_<job>_<YYYYmmdd_HHMMSS>`, often no
  title), also when the run has nothing to say: a task every ten minutes leaves well over a
  hundred sessions a day, most of them empty, and they used to fill the list as "New chat". A run
  is known by its source alone, since the newer runtime's ids (`local-…`) look like any other.
  Runs with output have two homes: Show → Scheduled Tasks, and their task's runs in Tasks
  ([tasks.md](tasks.md) §5). A run Hermes lists with no messages shows nowhere: the app drops it
  as each page comes in (a row without a count isn't taken for empty). Nothing else that lists or
  counts chats sees a run, even pinned: This App, All Chats, Other Platforms, the Only counts,
  unread badges, the back button, the app icon, Quick Open and search.

  The Only filters narrow what Show holds, and their counts count it. Projects show only under
  This App or All Chats with no Only; the rest is one flat list. Older pages load while the end
  of the list is on screen, under every Show: a page that brings too few chats the list shows to
  fill the screen loads the next one, until the end is off screen or the gateway has no more.
  Search finds every chat, whatever Show holds, and scheduled runs only under its Tasks filter
  ([search.md](search.md) §1).
- **A list per mode on the Mac** (`KeptList`): Chats and Bots each keep a list of their own in
  the sidebar, and the Chats / Bots switch shows one and hides the other. A switch moves no rows:
  each list keeps its rows, their measured heights and its scroll position, so going back finds
  the list where it was left. With one list for both modes every switch replaced each row, and
  AppKit compared and measured the whole list again, which held up the window for a quarter of a
  second or more. While Bots shows, the chats list keeps what it showed before the switch, with
  no search results in it (entering Bots clears the search). The filter button stays in the
  toolbar in both modes, so a switch doesn't build the toolbar again. A launch or gateway switch
  builds the list that shows first and the other one 0.4 s later, so the window's first frame
  measures one list's rows, not both; switching mode before then builds the other list at once.
  iPhone and iPad keep one list for every mode.
- **Empty lists** (`CaughtUpState`): an Only with nothing in it shows "You're all caught up". A
  Show that holds nothing, once every page is in, says so, with or without an Only: "No chats
  from this app" (This App), "No chats from other platforms", "No scheduled runs", each with
  where they come from (design: `caughtUpThisApp`, `caughtUpOtherPlatforms`,
  `caughtUpScheduled`). A gateway with no chats at all shows "No chats yet" instead.
- **Mark All as Read** at the end of the Unread list and in the filter menu: every badge clears at
  once, and the gateway hears of them 4 calls at a time. A mark this device set holds over the
  gateway's until its call is back and 10 s more (or the gateway agrees), so a busy Mac's list
  read meanwhile doesn't bring a badge back.
- **Swipes:** from the leading edge Read / Unread (the main one) and Pin; from the trailing edge
  Mute and Archive. Every list is a `List` and uses the system's swipe actions, on iPhone as on
  iPad and the Mac. The system draws their symbols white on the tint in both modes, so the main
  action is ink in Light Mode and a raised grey in Dark Mode (`Theme.swipeAction`; white ink hid
  its envelope), the others a quieter grey (`Theme.swipeActionQuiet`). A project's lanes aren't a
  `List`, so their chats get the trailing edge's swipe from `TrailingSwipeActions`, on iPhone and
  iPad only, with the system's numbers measured on iOS 27 (`RowSwipe`, `docs/projects.md` §2):
  buttons 60 points wide with 10 around them, the row following the finger from where it touched
  down (a pan's own translation leaves out the move that began it, and a short swipe shut), a
  let-go past half of the buttons opening the row, and a full swipe at the larger of 52% of the
  row and one button past them.
- **Archive:** `PATCH /api/sessions/{id} {archived: true}` (the same as `session.archive`), with
  Undo for 5 s. Archived chats leave the list (Hermes' lists leave them out). The row goes and
  Undo shows at once; Undo brings the row back at once and sends its call after the archive's,
  never alongside it.
- **Menus:** Mark as Read / Unread, Pin, Mute ▸ first, then Rename…, Move to Project…, Branch,
  Checkpoints…, Copy Session ID, Delete…. The Mac adds Archive. Bot menus: Mark as Read / Unread,
  Pin, Mute ▸, then Edit Bot…, Routines…, Hide, Copy @handle.
- **Counts outside the list:**
  - iPhone's back button, over a pushed chat: unread chats (not messages) elsewhere, muted and
    open ones left out (`UnreadStore.unreadElsewhere`). Without any it shows the chevron alone.
    The system's sidebar button on iPad and the Mac has no count, as in Mail: the sidebar it
    opens shows them.
  - Chats / Bots: each segment shows the other mode's unread count: unread chats again, not
    messages, with the same rows left out. Bots and group chats count on Bots, every other chat on
    Chats (`BadgeScope.isBotsRow`).
  - A group chat's row: its members' messages since this device last read it (§1). A hidden Bot's
    news shows on its own row under "Hidden · N" and counts nowhere else (`BadgeScope`).
  - App icon and Dock: Settings → Notifications → App Icon Badge (Dock Badge on the Mac): Unread
    Chats (the default: open requests plus unread, unmuted chats, Bots and group chats) or Needs
    You (the requests only). One list of the chats it counts per gateway, in the App Group: the
    app writes it whenever its counts move, the Notification Service adds a chat as its news
    arrives, and reads anywhere take chats off; while the app is away, the push plugin sends a
    badge-only push when the number changes ([notifications.md](notifications.md) §2 Reading,
    Badge). Woken in the background, the app reads Hermes' marks with the chats before it counts
    again (`UnreadStore.catchUpMarks`), so a chat read on another device while it slept stays off.
    Set with `UNUserNotificationCenter.setBadgeCount` and `NSApp.dockTile.badgeLabel`.

## 5a. Filtering Bots and answering from the list

- **Bots filters** (`BotWorkspace.botInboxFilter`, `InboxFilter`): Only Unread, Only Needs You and
  Only Running over the Bots list, kept apart from the Chats filter, so switching tabs keeps each
  one, and so does the next launch (§5). They cover the visible Bots and the group chats on this
  gateway; hidden Bots show only with no filter, and "Your Bots" and "Hidden · N" go while one is
  on. The menu's counts and Mark All as Read cover the same rows. A Bot is Running while its chat
  runs a turn or one of its background workers beat in the last 150 s (`BotRoster.isBusy`,
  [bots-groups-skills.md](bots-groups-skills.md)
  §1.2); a group chat while a member works. A request waiting for the person puts the row under
  Needs You, not Running. Search narrows the filtered rows further. A filter with no rows shows
  its own empty state with Clear Filter: "You’re all caught up" / "Nothing unread from your Bots.",
  "Nothing needs you" / "No Bot or group chat is waiting for you.", "Nothing running" / "No Bot or
  group chat is working right now."; a search with no match in it, "No results" / "No Bot that
  needs you matches “…”." (`CaughtUpState`).
- **Needs You rows** (`needsYouRow`, `InboxRequestRow`): under Only Needs You a Bot's row and a
  chat's row carry a chevron. On iPhone a tap on the row unfolds a panel under it with what waits,
  and a 12 pt chevron after the time marks that it does; on iPad and the Mac (`sidebarRequest`,
  `macRequestPanel`) a tap on the row opens the chat and the chevron button beside the badge
  unfolds the panel. Unfolding never opens the chat or answers. The unfolded row sits on
  `surfaceRaised` and the panel on `surface`. What the panel offers comes from the chat's open
  card, by its request id (`InboxRequestActions`):
  - A one-time approval whose command shows whole (240 characters on four lines at most, through
    `VisibleText`): the command, Deny and Allow Once. Always, Session and the batch's choices stay
    on the card.
  - One clarifying question with a single pick: its choices as capsules, and "Or open the chat to
    answer in your own words."
  - On iPhone the approval and the question also offer Open Chat. In the iPad and Mac sidebar
    they don't: selecting the row opens the chat.
  - Open Chat only, with why: a flagged command (`smart_denied`), a command too long to show
    whole, a memory save, a payment card, several questions or one that takes words, one that
    takes several picks, a key or a password, a request that ran out of time ("Ops stopped
    waiting · no answer after 5 min") and a chat not open in this launch ("Couldn’t load this
    request"). The list never attaches to a chat to find its requests.
- **Answering:** a tap checks that what waits is still exactly what the panel showed (the same
  request, command and choices, not out of time) and then answers through the chat's own path
  (`ConversationModel.respond`, `answer`), as the card would. A request that changed sends nothing
  and the row says "This request changed. Check it again before you answer." The row shows
  "Allowing once…" (or Denying…, Sending…) until the chat reports what became of the answer
  (`AnswerOutcome`, `InlineAnswerPhase`), and stays under Needs You while it's on its way:
  - Hermes took it: "Allowed once" (Denied, "Answered · <pick>") for 2 s.
  - Someone answered first: "Answered on another device", and the buttons go.
  - Hermes stopped waiting before it arrived: "<Bot> stopped waiting", and the buttons go.
  - It couldn't be sent: "Couldn’t send your answer. <Bot> is still waiting." with Open Chat and
    Try Again, which sends the same pick again only if the same request still waits.
  - A question's answer the chat holds until its turn can take it: the row lets go, and the
    chat's own receipt says it's queued.
  VoiceOver announces each of these. A panel whose request was answered elsewhere before it
  opened says "Nothing waits here any more."
- **Group chats** under Needs You stay plain rows and open their chat.
- **Mac:** with a panel focused, Return is Allow Once, Esc folds it and ⌘O opens the chat. The
  design's ⌥⌘ shortcuts for the filters aren't used: ⌥⌘1–9 already pick the Inspector's tabs.
- **Accessibility:** on iPhone the row's hint is "Shows the request" (or "Hides the request")
  and Open Chat is a custom action on it; on iPad and the Mac the chevron reads "Show Request" /
  "Hide Request" and is a custom action on the row; the command reads as "Command: …"; Deny and Allow Once have hints. Under Increase
  Contrast the heading card and the panel get a stronger edge. A question's choices wrap onto
  more lines. The buttons sit in one row against the trailing edge; at the accessibility text
  sizes they stack, each on its own line across the panel, and a label too long for a narrow
  sidebar wraps rather than cutting off.

## 6. Accessibility

- Rows read "Release notes for 1.3, 3 unread, 14:21, 23 merged PRs"; live "…, Hermes: Running
  swift test"; muted "…, muted, 12 unread"; needs you "…, waiting for your approval".
- Rows have custom actions: Mark as Read / Unread, Pin / Unpin, Mute / Unmute, Archive.
- VoiceOver stays where the person put it while replies arrive: on a row of the list, and on a
  message in the open chat. A reply changes a row's words and moves it up, but never takes the
  focus with it (`VoiceOverFocusUITests`, against the mock's "slow marathon" turn).
- The New Messages line is a header; an "Unread" rotor goes between it and the new messages.
- The pill is a button that says where it goes: "2 new messages. Jump to the first one.", after
  the first tap "2 new messages. Jump to the latest.", for one message "1 new message. Jump to
  it.". The count rolls to its new value; with Reduce Motion it just changes.
- The open chat's activity line is announced at most every 10 s, never the words as they stream.
- With one quote the reply bar reads "Replying to Hermes", then the passage, and its ✕ reads
  "Stop replying". With two or three its head is a heading ("Replying with 2 quotes"), and each
  quote says where it sits, so the same words twice can be told apart: "Quote 2 of 3, from
  Hermes: the passage" and "Remove quote 2 of 3, from Hermes: the passage". The limit note reads
  as one line, and a Reply refused for the limit announces it. A sent bubble reads every quote in
  order, with whose it was when this device knows: "You, quoting Hermes, “the first passage” and
  “the second”: your words".
- On the Mac, the list of the mode that isn't shown (§5) is out of reach: its scroll view is
  hidden, so Tab and the arrow keys never move into it, VoiceOver doesn't list it, and it takes
  no clicks, hover or scrolling. Only the shown list is in the window's accessibility tree.
- Never colour alone: needs you has the hand, failed the triangle, muted the slashed bell, unread
  the weight and the count.
- At the accessibility text sizes on iPhone and iPad the list keeps everything and cuts nothing
  off: the Chats / Bots switcher stacks its two halves, a row's title wraps with its marks and time on the line below it, the New Chat, Tasks,
  Skills and settings glyphs grow with the text up to a cap, and the connection line wraps with
  the settings button below it. On iPhone the connection line leaves the subtitle under the large
  title, which the system cuts off, and is the list's first row instead
  ([design-to-swiftui.md](design-to-swiftui.md) §6). On iPad and the iPhone Duo's unfolded
  display the same footer stops being pinned and is the list's last row
  (`SidebarFooterPlacement`): pinned, it and the header left the Duo's sidebar 15 of its 669
  points and the list showed through it. The footer keeps its design, `ipadFooterStatusAx`;
  only its place follows the iPhone's `navStatusRow` rule. The sidebar's states (can't reach, connecting, no chats, caught up) are
  then rows too, under the navigation rows and above the footer: drawn over the list, they were
  placed below rows of the default height and covered the taller rows and the footer. Below AX1
  the footer stays pinned and the states stay centered over the list.

## 7. Checks

Against the mock (`Tools/mock-hermes/backend.py --gateway-port 18642`, `inbox.py`; add
`--inbox-demo` for a chat that keeps writing and one waiting on an approval) and a real Hermes:

- A reply that lands while you're away makes the row semibold with a count equal to the replies
  after `last_read_at` (seeded: Release prep 3, Morning briefing 1, Stand-up summary the dot).
- Reading it on one device clears it on the other within a few seconds (`sessions.changed`), and
  the reverse; Mark as Unread shows the dot on every device and opening clears it.
- A chat with unread opens at the New Messages line; reaching the end marks it read on the
  gateway (`curl` the dashboard's `GET /api/sessions/{id}?profile=default` for `last_read_at`).
- Scrolled up during a turn ("marathon"), the pill shows what Hermes is doing; when the turn ends
  it says "1 new message" and goes to it.
- Scrolled up in a Bot Chat, `POST /api/mock/message-agents` sends six messages from three Bots:
  the pill counts all six, goes to the first a quarter down, counts down as they come on screen,
  and the next tap goes to the end. In a group chat several `room-say` posts count one each.
- In a group chat, a mention shows the @ on the row and the mention pill in the chat (`POST
  /api/mock/room-say`).
- A group chat whose log ran past 200 events counts every member's message after the last one read
  (`backend.py --group-counts`, `room-say` into `release-log`: 4 on its row).
- A muted chat shows a grey count, isn't in the badges, and its pushes are quiet; approvals in it
  still alert.
- Rows move to the top when they get a message; pinned rows stay on top. Opening a day-old chat,
  compacting it (the mock's "Release notes draft" was compacted 12 minutes ago: it keeps its
  reply as the last line and its date, with no badge) or a Bot's silent routine run (Ada's "Weekly
  newsletter draft" ran 7 minutes ago) leaves its time and place alone.
- A reply in the open chat shows on its row within a second of ending, a Bot's included, and
  stays when Hermes stores it; a reply in another chat (`POST /api/mock/room-say`, a routine, a
  reply read on another device) shows on its row within a second of the list moving. A cold launch
  shows the last messages from the device before the gateway answers (`-HERMES_LAUNCH_LOG YES`:
  "kept last lines shown").
- The back button's count is the unread, unmuted chats other than the open one.
- Open a group chat, put the app in the background (iPhone) or another app in front (Mac), and
  `POST /api/mock/room-say` to it (a Bot's chat: `POST /api/mock/deliver`): its row and the badge
  go up by one, and the Mac posts its notification. Back in front at the end of the chat, it's
  read and the badge goes down within a second. With the app in front, the same reply never
  touches the badge.
- On iPhone, open a group chat, go back to the list and `POST /api/mock/room-say` to it: within a
  minute its row shows the new messages' count (and the Bots count and the back button with it),
  as a chat's or a Bot's row does; opening it again clears it. A Bot's row (`POST /api/mock/deliver`
  with `researcher`) counts the same way, and both rows keep their counts and count on after
  `POST /api/mock/drop-sockets`, on iPhone and on iPad in portrait and landscape
  (`RowCountUITests` runs these steps).
- A group chat's row shows its newest message ("Ada: …") and that message's time, never "N Bots"
  or a frozen line, with the list on screen or another chat open, for a room left earlier and for
  one never opened (`room-say` with `reply`, [bots-groups-skills.md](bots-groups-skills.md) §4).
- On the Mac, switch between Chats and Bots a few times with each list scrolled: each comes
  back where it was left, with the same rows, counts, sections and selection (the `sidebarlists`
  and `sidebarat` drive steps, [development.md](development.md)). A switch can still log one or
  two hangs of up to about 650 ms (`-HERMES_HANG_LOG`), spent mostly in window layout: the toolbar
  and the window's key view loop. The hidden list isn't in the window's accessibility tree, and Tab
  never reaches it.
- Reduce Motion: no shimmer or slide. Light, dark and Increase Contrast match the renders.
- Hairlines and the rail ("slow" or `--inbox-demo`'s writing chat): hairlines between rows,
  none under the last row; on iPad and the Mac none under the selected row or the row above it.
  The running row has the still rail clear of its text; selected on the Mac, its time stays
  beside the title. With Reduce Motion the rail stays and the line goes still. Check at the
  largest text sizes (AX5 on iPhone, the largest on the Mac) and in a narrow Mac window.
- Fast flicks up and down that start on a reply's text, a message, a row or a row with its
  actions open all scroll the chat and the list; a swipe left on a reply still replies, and one
  right from the edge goes back to the list on iPhone. The message keeps under the finger from
  touch-down: let go 64 points left of it and it replies, short of that and it springs back.
- On the Mac, a sideways scroll to the left on a reply (trackpad, Magic Mouse, a mouse that
  scrolls sideways) quotes it in the composer, and a scroll up or down that starts on a reply
  scrolls the chat.
- Reply to three messages: the bar says "Replying with 3 quotes"; a fourth Reply shows the limit
  note, and ✕ on one removes only that one. Sent, the bubble shows the quotes in the order picked,
  each jumping back to its own passage. While a turn runs ("approve", "slow"), quote and send
  with each mode: the bar empties every time, and the queued row, the steer bubble, the aside and
  the background bubble carry the quotes.
- On iPhone and iPad, long press words in a finished reply: they select in place and Reply is
  first in the edit menu; choose it, select other words and choose it again, and the bar shows
  two quotes, in portrait and landscape (`SelectedWordsUITests` runs these steps). A long press on
  a code block, a table or the margin, and on a streaming reply or your own message, opens the
  message menu; a link opens with no preview.
- Unit tests: `InboxRowChromeTests` (where hairlines go around the selection and the last row,
  which lines get the rail), `InboxTests` (counting, read marks null / 0 / time, mute expiry, the
  line with partial reads, pill priority, the messages below the pill, activity, quotes, row times
  and their order, compaction summaries, Bot faces, group mentions, last lines and the
  `LastLineBook`),
  `SidebarCountsTests` (a group chat's count read page by page, the segments' rows),
  `GroupRowSummaryTests` (a group chat's newest message and its time, opened or not),
  `SidewaysSwipeTests` (which drags a row's swipe takes, and `RowSwipe`'s geometry),
  `SidewaysScrollTests` (which Mac scrolls reply).

## 8. Setup

Read marks shared between devices and Bots' unread need Bot Mode ([setup.md](setup.md) §4.1);
unread that arrives while the app is closed needs notifications and the push plugin (§4.13).
