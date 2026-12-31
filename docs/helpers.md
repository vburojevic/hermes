# Helpers (sub-agents and parallel work)

Hermes can split a task across delegated children (`delegate_task`) that run in parallel, and a
child can have children of its own when `delegation.max_spawn_depth` is 2 or more (the default is
1: no nested helpers). The app calls them **helpers**. The person can see each one live, steer or
stop it, stop Hermes from starting more, and reopen a finished run.

This doc covers the Hermes calls and events behind helpers, the helper cards in the chat, the Team
tab, one helper's detail, and what to check. Helpers need Bot Mode: their calls and events go over
the backend's JSON-RPC socket.

The code lives in `Packages/HermesKit/Sources/HermesKit/Helpers/` (`HelperTracker`, the pure state
machine; `HelpersClient`; `HelperModels`), `App/Model/HelperStore.swift` (one per chat, owned by
its `ConversationModel`) and `App/Views/Helpers/`. The mock is `Tools/mock-hermes/helpers.py`; its
chat triggers and debug flags are in [development.md](development.md).

Design component names: `helperBadge*`, `helperRow*` (running, done, failed, waiting), `teamSummary`,
`helperForkCard`, `helperCard*`, `nestedHelperRow*`, `helperHeader`, `helperThread`,
`helperDetail`, `macTeamInspector`.

## 1. Data

Hermes names come from the gateway source: `tui_gateway/contracts/events.py`
(`SubagentEventPayload`), `methods_subagents.py` (`subagent.list`, `subagent.interrupt`,
`subagent.tail`) and `methods_session.py` (`delegation.status`, `delegation.pause`,
`subagent.steer`, `spawn_tree.*`).

| Need | Source | Fields used |
|---|---|---|
| The delegation | `tool.start` / `tool.complete` of `delegate_task` in the parent turn | The result: `{status: "dispatched", delegation_id, goals[], subagent_ids[], count}`. Helpers it names that haven't started yet show as waiting |
| Helper appears | `subagent.start` | `subagent_id` (`sa-<index>-<hex>`), `parent_id`, `depth`, `goal`, `task_index` (0-based) / `task_count`, `model`, `delegation_id`, `child_session_id` |
| Live line, tools | `subagent.tool`, `subagent.progress` | `tool_name`, `tool_preview`, `tool_count` |
| Thinking | `subagent.thinking` | `text`; a running row's live line when no tool is running, and part of the saved tree |
| Finished | `subagent.complete` | `status` (completed / failed / error / timeout / interrupted), `summary`, `text` (the reason when it failed), `duration_seconds`, `input_tokens`, `output_tokens`, `reasoning_tokens`, `api_calls`, `files_read`, `files_written`, `output_tail[]` (`tool`, `preview`, `is_error`) |
| Snapshot on open or resume | `subagent.list {session_id}` | `subagents[]`: live helpers (`status`, `started_at`, `tool_count`, `last_tool`, `accepting_steer`); `delegations[]`: failed background delegations; `outcomes[]`: known terminal results, matched by delegation and task index |
| Helper transcript | `GET /api/sessions/{child_session_id}/messages` | Newest saved messages, read only while the detail is open. A missing child id or failed read falls back to `subagent.tail` |
| Stop or cancel one | `subagent.interrupt {session_id, subagent_id}` | `found: false` means it had already finished: the app says "It had already finished." |
| Steer one | `subagent.steer {session_id, subagent_id, text}` | `status`: `queued` or `rejected` (§4) |
| Pause new helpers | `delegation.pause {paused}`, `delegation.status` | `paused`, `max_concurrent_children` (default 10), `max_spawn_depth`, `active[]` |
| A finished run | `spawn_tree.save`, `spawn_tree.list {session_id, limit: 50}`, `spawn_tree.load {path}` | §1.2 |

`session_id` in `subagent.*` calls is the parent's **runtime** session, and the socket that owns
it must make the call (4001 "session not found or not owned by this transport" otherwise).
`delegation.*` and `spawn_tree.*` are gateway-wide and take no profile. Unknown parameters are
rejected (4000). A gateway without `subagent.list` (-32601) simply has no snapshot.

**Waiting:** a helper the delegation named that hasn't started yet, usually because
`max_concurrent_children` are already running, shows "Waiting for a free slot".

### 1.1 What the real gateway does

- Top-level `delegate_task` runs in the **background**. The call returns `dispatched` at once and
  the turn ends; `subagent.*` events keep arriving on the parent's session; the results come back
  as a new turn that starts with an `async_delegation_complete` row. It reads as the helpers it
  names and how they did ("2 helpers finished: Research pricing pages, Review the draft · 1
  failed"), opening to each one's goal and result ([chat.md](chat.md) §2a).
- `subagent.*` events carry no timestamps; the app stamps arrival. Falsy keys are left out, not
  sent as `null`.
- Nested helpers report only `start` and `complete` (Hermes relays nothing else from depth 1).
- `subagent.spawn_requested` is built by Hermes but dropped by its relay, so it never reaches
  clients. The app handles it (only the mock sends it); the waiting state comes from the
  delegation result instead.
- A waiting helper isn't in `subagent.list` (it is registered once it runs). Missing helpers
  without outcomes have an unknown result, not a confirmed success. Outcomes supply known
  terminal statuses; synthetic snapshot entries can lack a child id or thread.
- `queued` from `subagent.steer` isn't "delivered". There is no `missed_steer` event: a helper that
  finished before reading a note gets "[steer did not land — …: <text>]" appended to its summary.
  The app strips that note from the summary it shows and marks the note missed (§4). A delivered
  note is saved in the child's own session as a `role: "user"` row with `display_kind: "steer"`
  (`steer_user_row` in Hermes Agent, applied after the tool batch), and the mock does the same.
- `delegation.pause` is process-wide on the gateway and isn't saved.

### 1.2 Spawn trees

Hermes never saves spawn trees itself (the TUI saves its own). The app saves each team when it
finishes, with `spawn_tree.save {subagents, session_id, label, started_at, finished_at}`:

- `subagents` uses the TUI's `SubagentProgress` rows (camelCase: `id`, `goal`, `status`, `depth`,
  `parentId`, `index`, `taskCount`, `toolCount`, `summary`, `outputTail`, …), so trees the app
  saves open in the TUI's tree viewer and the other way round.
- `session_id` is the chat's stored session id and `label` is the delegation id, so a past turn
  finds its run again after a restart.
- The optional `childSessionId` on each row preserves the child thread's address after restart.
  Older trees without it use the event and tail fallback.
- A team known only from `subagent.list`'s failed delegations (`isPartial`) is never saved: it
  would overwrite the full tree. A team where some helpers ended unseen is saved only when no
  record of it exists yet (another device may have watched it to the end).

Past turns list the chat's trees once (`spawn_tree.list`), keep the fullest record per label (then
the newest), and load one with `spawn_tree.load` when it comes on screen. A saved tree is over:
any helper still marked live in it reads as stopped.

## 2. In the chat

In regular chats and Bot chats, a glass bar above the composer shows live helpers and unseen
failures. The closed bar is a small centred pill, as wide as its content up to 280 pt; long names
truncate. It counts running ones; a failed one stays red until opened or dismissed. One helper
opens its thread directly; multiple entries open a wide scrolling tray. Dismiss a failure with
its x, or open its thread and load the saved thread successfully. The tray stays open while an
entry remains. At most five live faces appear in the closed bar. Faces move only in the bar and
tray, and stop for Reduce Motion or paused decorative motion. The call uses the same bar and opens
the helper over the ongoing call, Bot calls included. The bar sits above the call controls with
the same 10 pt gap as above the chat's composer; while it shows, the call uses its compact face so
the top bar and the controls stay inside the safe area (`docs/voice.md` §4.5). An approval that
waits is never covered by the helper thread (`HelperThreadVisibility`): an approval that arrives
closes a pushed thread, a sheet over a call and an Inspector sheet, so the approval card shows.
A helper tapped from the bar while an approval waits does not open a thread that would cover it;
the Inspector beside the chat stays open, since the approval card stays visible beside it, and a
tap may open its thread there. Bot chats run the `subagent.list` snapshot on connect and reconnect
like regular chats, and their helper thread reads the child thread with the Bot's own profile.

At the delegation's place in the turn, in regular and Bot chats, each helper shows one live card
(`helperForkCard`) while it runs: face, name, current activity, time and chevron. The same card
reads Done, Failed or Stopped in place once that helper ends. A helper whose result is still
unknown (`endedUnseen`) shows a neutral "Ended" card with an undimmed face, and turns to the real
result when it arrives; the card stays, in Bot chats too. Card faces stay still. These cards
replace the grouped team card and the separate ended cards, so a helper is never shown twice.
Five cards appear first; Show more expands the rest in place, and Open Team stays reachable while
they run and after. "Working with N helpers" stays in the turn header while any helper works. A
partial run or one missing helpers keeps today's summary row; a past run with no saved tree shows
the summary from the stored `delegate_task` result, disabled. Opening a card opens that helper's
own thread. Group chats show no helper bar or cards.

- **Updates** are coalesced: the views see helper state at most every 0.25 s, so ten busy helpers
  don't redraw the transcript on every tool.
- The helper bar state counts running and waiting top-level helpers, with nested work inside its
  parent. Its tray also includes unseen nested failures. A failure is remembered on this device
  when its page has loaded — its saved thread, or its own details (task, status, result) when it
  has no child session id or the server answers that the session does not exist — or the person
  dismisses it; a failed read, a missing connection or a live helper does not clear it.
  The most recent 4096 seen failure keys are kept. Chats with live helpers or unseen failures stay
  in the cache.

## 3. Team page (iPhone, iPad) and Team inspector (Mac)

The Team is a tab of the Inspector (§7a): beside the chat on Mac and iPad landscape, in the
Inspector's sheet on iPhone and iPad portrait. Chat → Show Team / Hide Team (⌥⌘T) toggles it for
the chat's latest team.

- **Team** ("Team · 4 helpers"): "Hermes can start more helpers" at the top (`delegation.pause`),
  with the footer "Turn off to stop new helpers on <gateway>; running ones finish. Up to 10 run at
  once." Then sections Running, Waiting and Finished, each with its count.
- **Opening a helper:** on iPhone (compact width), a helper tapped on its card in the chat pushes its own
  page onto the chat (`helperDetail`, with its own composer for Steer). On iPad and Mac, and from
  the Team tab everywhere, the helper opens inside the Team tab, with a back row to the team.
- **`helperCard`:** badge, goal, status line, metrics line (model, tools, tokens, files read), the
  last three tool lines in mono, then Stop (red) and Steer… (secondary). Steer opens the helper's
  own thread, whose box takes the note; it never borrows the main chat's box.
  - Done: the summary replaces the tail, and files written appear as file chips. No actions.
  - Failed: the tail ends with the error in red, and "Ask Hermes to Retry" sends the parent chat
    "Retry helper 3: <goal>". The gateway has no retry call. Only top-level helpers offer it.
  - Waiting: only Cancel (`subagent.interrupt`).
  - Notes the helper never read show on its card (§4).
- **Nested:** a helper leading others shows them indented under its card with a tree line
  (`nestedHelperRow`, numbered 1.1, 1.2…), and its status reads "Running · leading 3 helpers".

## 4. One helper

- `helperDetail` is a chat-style sub-thread (`helperThread`), not a dashboard: it has no metric
  tiles and no large Stop or Steer buttons. On iPhone it pushes a page (or shows as a sheet over
  a call) on the chat's own canvas background; on iPad and Mac it opens in the Inspector's Team
  tab. The helper's name shows once, in the title, with its status and time beside it; the face is the
  same as the card and the bar (the chat's Bot, or the main profile), and the Team list keeps its
  own look. Its ... menu keeps Copy Transcript, Copy Goal, Open Team, and Stop Helper / Cancel
  Helper. Reply actions in the thread never touch the main chat's draft or messages: quoting,
  Try Again, Branch, Undo File Changes, Inspector cards and Listen are hidden; only copy, share
  and usage stay.
- The saved child thread is drawn with the app's own chat parts (user bubbles and assistant
  turns). It reads every 3 seconds while the helper runs, every 15 seconds in Low Power Mode, and
  once after it ends. Reads stop in the background and resume when the thread returns. If a read
  fails, the thread keeps the messages it last loaded and reads again: a live helper always, and
  an ended one until the final thread arrives, unless Hermes says the session is gone; before its
  first read it uses `subagent.tail` and then the events, as before. A missing child id or a
  session Hermes says is gone keeps that fallback. It
  never resumes, attaches or starts a session. A failed helper's mark clears once its thread, or
  its own details when the session is missing or not found, has loaded.
- **While it runs** (`helperThread`): the app's own message box sits at the bottom, text only, with
  Stop inside it when it is empty and Send once text is typed; Send uses `subagent.steer`. Its
  field has the look of the main chat's message box on the Mac too (`textFieldStyle(.plain)` inside
  the glass panel). The thread keeps its own draft per helper and never reads or changes the main
  chat's draft. A sent note stays at the place in the thread where it was sent,
  also after the helper ends: the saved thread is built once with each note the saved thread does
  not carry yet added as a steer row, so a note never splits a turn or loses a tool result
  (`HelperThreadOrder`). A saved steer row stands for one note, or for consecutive notes whose
  trimmed words joined with a newline equal the row (Hermes saves notes that wait before one step
  as one such row), each with its time not before the send time (5 s clock allowance); each note
  matches once. A saved row without a time never comes before the task. A note reads `waiting to be
  read` until the helper takes its next step, then the saved row shows `Steer · read after …` (or
  `read`); it shows once, not doubled. A note that didn't reach the gateway says "not delivered"
  with Try Again. A queued helper, or one that no longer takes notes, shows no box, only one short
  line why.
- **When it ends, fails or is stopped**: the box goes and "Follow up in main chat" takes its place
  (a failed top-level helper also keeps Ask Hermes to Retry), at the app's normal button height.
  Nothing is sent: the main chat opens (iPad/Mac focuses its composer) with a started message
  that names the helper. On iPhone the pushed page closes by the same route as its Back button
  (SwiftUI dismiss inside the page), so the chat stays under it even after an earlier Back. An
  existing draft stays exactly as it is, with the started text on a new line after it, and text
  typed in the thread at that moment goes along. Pressing the button
  again for the same helper never adds the header or the same text twice, and text typed in the
  thread is skipped only when the draft already carries it as a whole line or block of lines; a
  shorter piece of a draft line, even at its end, is still added. Over a call, the sheet closes and the call is minimised so the
  chat's box shows while the call keeps going. From the Team tab in the iPhone Inspector sheet,
  the sheet closes so the chat's box shows; the iPad/Mac side panel stays.
- A note the helper never read (`steerMissed`, rejected or finished before reading it) is offered
  the same way: "Follow up in main chat" puts it in the main chat's started message, never sent
  twice, with Discard beside it. A note that didn't reach the gateway isn't missed: it says "Your
  note didn't reach helper N" with the cause and Try Again (`docs/errors.md` §8.5).

## 5. Elsewhere

- Live Activity: a turn's activity counts running and waiting top-level helpers, like the bar and
  the Stop receipt. A Board card counts the helpers still running ("3
  helpers" beside the step; in Needs you, "2 helpers running" under the title). Delegation runs
  in the background (§1.1), so the push plugin (1.5.0) hears each helper start and stop
  (`subagent_start`, `subagent_stop`) and keeps the activity working until the last one stops
  ([notifications.md](notifications.md) §4.1).
- Notifications: helpers send none of their own. The turn that brings their results back is a
  normal reply.

## 6. Accessibility

- A helper row reads "Helper 1 of 4, Audit the app targets for strict concurrency, running,
  1 minute 42" (waiting: "waiting for a free slot"; done; stopped).
- Live lines update for VoiceOver at most every 2 s, with `.updatesFrequently`; a finished helper's
  line holds still.
- Stop on a helper asks for confirmation only if it has written files (a write tool such as
  `write_file` or `patch` ran): "Stop helper 1?", "It has written files. What it wrote so far
  stays."

## 7. Acceptance checks

- The helper cards match `subagent.*` events live, in `task_index` order, with correct states
  including waiting and every terminal status.
- The helper cards stay live after the dispatching turn ends, and read Done, Failed or Stopped
  once the team is done.
- Stop, Steer and Pause call the right methods and the UI reflects the results (`found: false`,
  `rejected`, a steer that didn't land).
- A finished turn's Team opens from the saved spawn tree after the app restarts.
- Reopening a chat whose helpers finished while the app was away shows them finished, and never
  overwrites the saved tree with a partial one.
- Nested helpers render at depth 2 without breaking the numbering.
- Snapshot and event order do not revive ended helpers; unknown results do not become failures.
- A failed helper stays unseen after a failed thread read, a missing connection or while live; it clears after a successful read, after its own details load when it has no child session id or the server says the session does not exist, or on dismissal.
- Light, dark and Increase Contrast render correctly.

## 7a. In the Inspector

The Team inspector is the **Team** tab of the Inspector (`docs/inspector.md`). It opens from a
helper's card, a summary row, Open Team, ⌥⌘T, or the Inspector's + menu (which offers "Team" with
"2 helpers working" or the team size). Closing the tab clears the shown team and helper.

## 8. iPad

The Team tab docks on the right of the chat in landscape, as on the Mac, with the same rows, Stop /
Steer and the pause switch; in portrait it is in the Inspector's sheet. A full-screen iPad has regular width in
both orientations, so a helper opens its sub-thread inside the Team tab there, with the thread's
own box; in compact width (Split View, Slide Over) it pushes its own page, as on iPhone.

## 9. Setup

Helpers need Bot Mode ([setup.md](setup.md) §4.1).
