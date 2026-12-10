# Sending while Hermes works (steer, redirect, queue, aside, background)

The app never refuses a message typed while a turn is running. The person picks what Hermes
should do with it, and the chat shows what actually happened to it, from the gateway's answer and
the events after it, never just from the mode that was picked. This document covers the five
modes, how each reaches Hermes on each transport, the queue tray, and how the chat shows each
message along the way.

Code: `App/Model/FollowUps.swift` (modes, records, the queue store, the Settings picker), the
"Sending while Hermes works" section of `App/Model/ConversationModel.swift`,
`App/Views/Composer/FollowUpComposer.swift` (mode chip, mode menu, queue tray, editing strip),
`App/Views/Chat/FollowUpTranscript.swift` (captioned bubbles, redirect mark, missed card), and
`FollowUpStatus` in HermesKit. Names in backticks such as `modeChip` or `steerMissed` are the
design's component names, used in code comments.

## 1. The five modes

| Mode (chip label) | What it does | Hermes call | In the chat |
|---|---|---|---|
| **Steer** | Hermes reads it after the current step and keeps going | Gateway protocol: `session.steer {session_id, text}`; `queued` means accepted, not read yet. API server: `POST /v1/runs/{id}/steer {input}` | A dashed bubble with a spinner, then the read bubble and a "Read your note" step in the timeline (§2) |
| **Redirect** | Stops the current step and changes course | `session.redirect {session_id, text}` (gateway protocol only). On Hermes 1.0 both corrections also name the running turn's `execution_generation` (from its events; the app waits up to 5 s for them), and Hermes takes them only into that turn. Without one they wait in Up Next for the next turn, "Hermes was still starting the reply, so it sends next" | `redirectMark`, the message captioned "Redirect", then a new running turn (§3) |
| **Send Next** | Waits until this reply is done, then sends it as the next turn | Held by the app in the queue tray; sent with `prompt.submit {session_id, text, queued: true}` over the gateway protocol (plus the message's `submission_id` on the session authority, §4), or as a new `/v1/runs` turn | Nothing until it sends; then the bubble captioned "Sent from the queue" (§4) |
| **Ask Aside** | A quick answer on the side; the turn keeps going | `prompt.btw {session_id, text}` → `{task_id}`, answered by `btw.complete {task_id, question, text}` | The side answer after the chat (`asideCard`): "Aside", the question, "Answering…" then the answer, and Dismiss |
| **Run in Background** (chip: "Background") | Another Hermes works on it; the result lands here | `prompt.background {session_id, text}` → `{task_id}`, answered by `background.complete {task_id, text}` | The bubble captioned "Run in Background", "Working in the background: …" (`backgroundStarted`), then "Finished in the background" with Open (`backgroundCard`) |

- **Which modes a chat has.** Over the gateway protocol (the backend's socket, Bot Mode) all five.
  A chat that only has the API server can Steer and Send Next; a picked or default mode the chat
  can't do falls back to Steer.
- **Default mode.** Settings → Chat → "Sending while Hermes works" offers Steer, Redirect and Send
  Next (the modes Hermes' own `busy` setting has). The choice is app-wide, stored on the device
  (`followUpDefault`), and **defaults to Steer**, because Steer never throws work away. Changing it
  also writes Hermes' setting on every connected gateway with `config.set {key: "busy", value}`
  (`steer`, `interrupt` for Redirect, `queue` for Send Next), so other clients behave the same.
  While the app has no choice of its own, opening Settings adopts a gateway's value from
  `config.get {key: "busy"}`, unless it is Hermes' default, `interrupt`.
- **Per message.** The mode chip (`modeChip`) takes Think's place while a turn runs and the field
  has text or an attachment (not while dictating, in command mode, or while steering a helper). It
  shows the mode Send will use. Tapping it puts the keyboard away and opens the mode menu
  (`modeMenu`): each mode with its one-line detail, and a footer naming the default and where to
  change it. The pick applies to this message only; the chip goes back to the default after
  sending. While a turn runs, the Send button reads "Send, Steer" (or the picked mode) to
  VoiceOver.
- **Mac keys.** Return sends with the default mode, ⌥Return sends next, ⌘Return redirects. The
  Settings picker's caption on the Mac says so: "Return uses this; ⌥Return sends next, ⌘Return
  redirects." With no turn running, ⌥Return is a new line and ⌘Return sends. ⌘Return redirects
  only when "Send with Return" is on and the chat can redirect; otherwise it sends with the
  default mode.
- **Quotes.** A reply with quotes in the bar ([inbox.md](inbox.md) §4) takes them in every mode:
  each goes in front of the words as its own block quote, in order, and the bar empties as the
  message goes. Steer and Redirect carry them as text, so the steer bubble shows them too. An
  aside or background task Hermes refuses comes back with its quotes in the bar and its words in
  the field.
- **Fall-backs.** Hermes can only steer with text:
  - A Steer or Redirect with images, files or skills waits for the next turn instead. Over the
    gateway protocol (without skills) the app attaches the images and files to the session and
    sends `prompt.submit {queued: true}`, so the gateway holds it: it shows in the tray,
    read-only (§4). Otherwise it goes to the app's own queue.
  - A redirect the gateway answers with `queued` (the agent was still starting, or the chat is
    being compacted) is held by the gateway for the next turn, and shows in the tray.
  - A redirect sent while a tool runs is delivered by Hermes like a steer, after the tool's
    result: it shows as a steer captioned "Redirect · Hermes reads it after this step".
  - The chat always shows the state the gateway's answer implies (`FollowUpStatus`: `streaming`,
    `queued`, `steered`, `redirected`, `rejected`), not the mode that was picked.

## 2. Steer, in detail

1. On Send, a dashed bubble appears at the end of the running turn, captioned "Steer · Hermes
   reads it after this step" (`followUpBubble`). No spinner: the dashed border is the sign it
   hasn't been read ([chat.md](chat.md) §4a). `session.steer` answering
   `queued` (or `steered`) means Hermes accepted it. When the turn can't take it, the bubble
   leaves and the message goes first in Up Next as the next message, its row saying why
   (`queueItemSendsNext`, `SendsNextReason`):

   | Why | The row says |
   |---|---|
   | The turn ended first (`rejected`) | "Hermes finished before reading it, so it sends next" |
   | Its agent was still being built (4010) | "Hermes was still starting the reply, so it sends next" |
   | It waits on an approval (409 `run_not_accepting_steer` over the API server) | "Hermes is waiting for your approval, so it sends next" |
   | The chat never came back while it waited (40 s) | "Couldn't reach <gateway> in time, so it sends next" |
   | The API server hasn't started the run (it waits behind another turn) | "Hermes hasn't started this reply yet, so it sends next" |
   | The running turn refused it without a reason the app can see (409) | "Hermes couldn't take it into this reply, so it sends next" (never "finished" while it runs) |

   While Hermes compacts the chat (`status.update` kind `compacting`, until kind `compacted`), its
   `queued` means it put the note in its queue as the next turn (hermes-agent
   `tui_gateway/methods_session_interrupt.py`, `_session_compression_in_flight` → `_enqueue_prompt`): it shows in the tray, on the gateway (`queueItemOnGateway`), never
   as a steer it will read. A lost answer leaves it waiting, and the stored turn says whether it
   was read ([chat.md](chat.md) §4c).
2. Hermes has no event for a steer being read: it goes in with the result of the step that was
   running. So a tool finishing arms the steers waiting at that moment, and whatever Hermes does
   next (a tool starts, text, reasoning, narration, a subagent) marks them read. The bubble turns
   solid and moves before what Hermes went on to say, captioned "Steer · read after “Listed
   snapshots”" (the step's past-tense title), and a `steerStep` ("Read your note" and the quote)
   is inserted in the timeline at that point.
3. If the turn ends before Hermes read it:
   - Over the gateway protocol, Hermes sends unread steers as the next turn by itself, right
     after the idle notice. The bubble stays dashed, captioned "Steer · sends as the next
     message", and when that turn starts the message appears captioned "Steer · sent after the
     reply", once: the tray lets go of it and it is never offered again. That turn's start often
     comes while the app still finishes the turn before; it waits for that and then starts the
     turn ([chat.md](chat.md) §2), so the steer is never marked missed while Hermes answers it. If
     no turn comes within 6 s of the end, the steer is missed.
   - After Stop, or over the API server, it is missed straight away.
   - Steers the stored transcript shows as read are taken from there.
4. A missed steer (`steerMissed`: one whose answer was lost and the stored turn shows unread, or
   one Hermes carried over and never sent) shows "Hermes finished before reading your note", the
   quoted message, Discard, and Send as Message (ink). Send as Message sends it as a normal message, or
   puts it first in the queue if a turn is running. Nothing is ever sent without asking.
5. Several steers in a row keep their order; each gets its own bubble.

## 3. Redirect

- `session.redirect`. When Hermes answers `redirected` (or `steered`) with no tool running, the
  work so far stays in the chat as it was, `redirectMark` ("Changed course · Stopped while
  thinking", or "writing", or the running step) closes it, the message follows captioned
  "Redirect" (`followUpBubbleRedirect`), and a new running header starts below.
- With a tool running, Hermes doesn't stop the tool: the redirect shows as a steer (§1).
- `queued`: the gateway holds it for the next turn; it shows in the tray, read-only.
- `rejected` (the reply ended first): it goes first in the app's queue and sends next.
- No answer: the text goes back in the field with "Couldn't redirect Hermes. Your message is
  back in the field."
- Over the API server there is no redirect; Redirect sends a steer.

## 4. The queue (Send Next)

- **Where:** at the top of the composer (`queueTray`). The header says what the queue waits for
  (`UpNextWait`), with Clear:

  | The chat | "Up next · …" |
  |---|---|
  | A turn runs, finishes or stops here | "sends when this reply is done" |
  | Nothing runs and the queue waits for a Send (after Stop, or only Not sent and Maybe sent messages wait) | "Send sends the first" |
  | The gateway can't be reached | "sends when <gateway> is back" |
  | Every message is Not sent or Maybe sent, while a turn runs | "waits for you to send" |
  | The gateway's own queue holds the next message | "sends when the gateway's turn ends" |
  | Something else holds the chat ([chat.md](chat.md) §4d) | what holds it ("sends when Atlas is free"), with Hermes's sentence under it |

  It never says "when this reply is done" with no reply running, or above messages that only go
  with a Send (#62).
- **Why a message is there.** A row the person didn't put there says why on a second line
  (`UpNextNote`): a steer that goes next instead (§2), Ask Aside or Run in Background with no live
  chat ("Ask Aside needs a live chat, so it sends next"), one Stop cleared from the gateway's
  queue ("Stop cleared it from <gateway>'s queue before it ran", marked **Not sent**), one the
  gateway dropped from its queue while the app was away ("<gateway> cleared it from its queue
  before it ran", marked **Not sent**, below), one kept
  from before a relaunch that the chat doesn't show, or that the chat shows after a missed turn
  end ("Hermes may already have this. Check the chat before you send it.", marked **Maybe
  sent**), and a refusal only the gateway can settle (Hermes's words). Not sent and Maybe sent go
  only with a Send. The reason is kept with the queue across a relaunch; a refusal isn't (the
  next send asks Hermes again). Items are numbered
  in send order (`queueItem`: number, one line of text or the file name or "Photo", a paperclip
  if it has attachments, a drag handle). A message with quotes shows a line above its text with
  the first quote's author and words, and "+N" for the others (`queueItemQuoted`). Three show;
  more fold into "+N more", which shows them all.
- **Actions:**
  - Drag to reorder.
  - Tap to edit (`composerQueueEditing`): the item leaves the queue while it is in the field, its
    attachments and skills come with it, its quotes go back in the reply bar and its own words in
    the field, and anything already typed or quoted is set aside until it goes. The strip says
    "Editing queued message 2 · Send puts it back", and Send returns it to its place; the close
    button puts it back unchanged. Picking another mode on the chip while editing sends it now
    that way instead. Edited down to attachments with no words, it goes without its quotes, which
    stay in the bar; what was set aside comes back beside them, while the bar has room.
  - Long press (`queueItemMenu`): Edit, Steer Now (sends it as a steer into the running turn; Send
    Now when nothing runs), Move to Top, Remove.
- **Draining:** when the turn has settled (`session.info {running: false}` over the gateway
  protocol, the run's end over the API server) the first item goes as the next turn. Over the
  gateway protocol it is sent with `prompt.submit {queued: true}`, so Hermes never turns it into a
  steer. On the session authority it also carries the `submission_id` the message got when it was
  queued, and a resend after a resume keeps it ([composer.md](composer.md) §2). It appears
  captioned "Sent from the queue" and the rest move up. One at a time: the next item waits for
  that turn to end too. Messages the gateway holds go before the app's queue. A turn whose end the
  app never heard doesn't hold the queue for long: after 10 s the gateway is asked, and the chat
  settles ([chat.md](chat.md) §4b). Behind a turn that can't take a note (finishing, stopping, or
  running elsewhere) Send queues what's typed, and the chip shows Send Next.
- **Stop:** the trailing Stop interrupts the turn (`session.interrupt`, or
  `POST /v1/runs/{id}/stop`) and does **not** drain the app's queue. On the legacy dispatcher
  Hermes also empties its own queue, ends the chat's running helpers and declines the approval the
  turn waited on; background processes keep running. What its queue held comes back first in Up
  Next, Not sent ([chat.md](chat.md) §4c), and a receipt under the turn names the rest ("Stop also
  stopped 2 helpers and declined the approval Hermes was waiting on.", `StopReceipt`). The session
  authority stops only the turn on screen (Stop names its `execution_generation`) and keeps its
  queue, which runs once the turn ends; its helpers keep running, so there is no receipt. Over the API
  server Stop ends only that run: other runs Hermes queued still run. The tray stays, and Send with an
  empty field sends the first item. The next turn that starts resumes draining. A message sent
  with Send while the turn is still stopping goes to Up Next, and the queue drains when it ends.
- **Survives:** the queue is kept per chat on the device (Application Support, in the app's own
  folder on the Mac, `FollowUpQueues/<chat>/`, attachments included) and survives app restarts. It
  waits while the gateway is unreachable. It sends by itself whenever the chat becomes idle and
  reachable, not only when a turn ends here (`UpNext.next`): once the chat has loaded after a
  relaunch (and attached, with nothing running), on a reconnect with nothing running (or after a
  resumed turn ends), once a turn recovered as over, and once what held it clears (a refusal's wait,
  a turn open on the gateway, the gateway's own held message). Each time the first message that
  doesn't wait for a Send goes, one per turn, in order; Not sent and Maybe sent messages go only
  with a Send. After a relaunch, a chat's queue sends once that chat is opened, never in the
  background: nothing goes out from a chat the person hasn't looked at, including one the app loads
  by itself (a new chat kept from before the relaunch, even once its message went again,
  `UpNext.Chat.opened`). A held message at the top stays there, its line still saying why, while the
  ones behind it go. Before, after a relaunch or an idle reconnect it said "Send sends the first"
  and waited for a Send that nothing asked for. Removing the gateway removes its chats' queues
  (on the Mac, not one an older build left in the shared folder, `docs/development.md`).
- **The gateway's own queue.** A message Hermes holds itself (attachments or a fall-back, §1, a
  steer while it compacts, or one it queued behind a turn this device hadn't seen) shows first in
  the tray, read-only, marked "on <gateway name>" (`queueItemOnGateway`). After a reconnect the app
  reads it from `session.resume` (`queued`), shows one held message, and expects it as the next
  turn. A held row Hermes lists as `display_kind: hidden` (model-facing text, such as a widget
  intent or a goal control) is never shown as the person's message and doesn't count. When an
  attach finds Hermes holding nothing the tray showed, Hermes either ran it while the app was
  away or let the chat go: a session no socket came back to within 20 s is closed with
  its queue, and the next `session.resume` sets aside the rows it kept for messages that never ran
  (`retire_undrained_queue_rows`). The stored chat says which, as after Stop: a message whose own
  turn is stored ran and stays gone (messages Hermes joined into one turn ran together); the rest come back to the top of Up Next, in order and whole
  (attachments and skills included), marked **Not sent** ("<gateway> cleared it from its queue
  before it ran"), or **Maybe sent** when Hermes still stores its waiting row or the chat can't be
  read. Only this device's own messages come back, held steers included: one it heard of from
  Hermes stays with the device that sent it (`GatewayHeldQueue.Dropped`).

## 4a. iPad

The same caption lines and queue tray, with the composer centred at the reading width. With a
hardware keyboard (iPad, or an iPhone with one): Return sends in the default mode, ⌥Return opens
the mode menu while a turn runs (when the chat has more than one mode), and ⌘Return sends as Send
Next while a turn runs, or sends normally otherwise. With no turn running, ⌥Return is a new line.

## 5. Accessibility

- The mode chip reads "Send mode, Steer, button". The menu options read their title and detail,
  and the current one is selected.
- The queue tray is a container labelled "Up next". Each item reads "2. the message" (with quotes,
  "2. Quote from Hermes: the passage, and 1 more. the message"; ", with
  attachments" when it has them, ", not sent" or ", maybe sent" when it waits for a Send, then the
  line that says why it's there), with the hint "Edits the message" and the actions "Move up",
  "Move down", "Steer Now" (while a turn runs) and "Remove". The drag handle, number badge and
  paperclip are hidden from VoiceOver. A held gateway item has the hint "Waiting on <gateway>; it
  can't be changed here".
- Bubble captions are read before the message ("Steer, read after Listed snapshots: Skip the
  snapshots from this week").

## 6. Acceptance checks

- Each mode sends the call in §1 and the chat shows the matching state.
- A steer never becomes an interrupt, and a queued message never becomes a steer: queued sends
  carry `queued: true`; don't bypass it.
- With three queued messages, they send one per turn, in tray order, after reordering.
- A steer the turn can't take goes first in Up Next, its row saying why; one whose answer was lost
  and never read ends as `steerMissed`. Never silently lost, never sent twice.
- Stop leaves the queue intact, gives back what the gateway held (Not sent), and Send then sends the first item.
- Up Next never says "sends when this reply is done" with no reply running or above messages that only go with a Send.
- A steer Hermes carries into the next turn shows as that turn's message, once, even when the turn
  says nothing for seconds (a steer with "quietly" in it, `docs/development.md`): never missed,
  never offered again.
- With a message in Up Next, a relaunch (once the chat opens) and an idle reconnect send it by
  itself, once; Not sent and Maybe sent messages stay for a Send.
- The Mac shortcuts match the Settings caption.
- Against the mock backend, a message with the word "snapshot" starts a long turn to steer,
  redirect and queue against (`run_snapshots_turn` in `Tools/mock-hermes/chats.py`).

## 7. Setup

Which modes a chat has depends on its connection: all five over Bot Mode ([setup.md](setup.md)
§4.1).
