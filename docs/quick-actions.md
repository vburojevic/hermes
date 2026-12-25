# Quick actions: approvals and other requests from Hermes

Mid-turn, Hermes can stop and ask the person for something: permission to run a command, an
answer to a question, a key, a password, a code, a sign-in. The app answers each request with a
card of buttons and small inputs so the person rarely has to type. This document covers where the
cards appear, which card each request gets, what each answer sends back, approvals in detail, and
the rules that keep secrets out of the chat.

Code: `HermesRequest` (`Packages/HermesKit/Sources/HermesKit/BotMode/HermesRequest.swift`) and
`ApprovalRequest` (`Models/SessionModels.swift`) in HermesKit; the "Requests" section of
`App/Model/ConversationModel.swift`; `App/Views/Chat/ApprovalCard.swift`; and
`App/Views/Requests/` (`RequestCard` for everything but approvals, `RequestDock` for the dock,
receipts and the permissions sheet, `RequestParts` for the shared pieces). Server requests arrive
over the backend socket, which opts in with `client.capabilities {server_requests: true}`, and are
routed to their chat by `BotRoster`. Names in backticks such as `approvalAsk` or `needsYouDock` are
the design's component names, used in code comments.

## 1. Where a card appears

- One request card at a time, docked above the composer as a single Liquid Glass card, not inline
  in the transcript. It rises out of the composer and sinks back into it once answered. While an
  approval waits, the turn header reads "Waiting for your approval"; for other requests it keeps
  the running tool's title ("Asking a question…").
- An approval always takes the card first; other requests follow, oldest first. Several approvals
  at once (parallel tool calls) share one batch card (§3).
- The card takes its height in one layout pass, so nothing in it sizes itself after it appears.
  The command box is as tall as its command, up to 190 pt (96 pt in landscape on iPhone, 220 pt
  on Mac), and scrolls past that. The composer stays drawn below it.
- The card never pushes the composer off the screen. When it is taller than the room between the
  top bar and the rest of the bar (a long command on a turned iPhone), it stops under the top bar
  and scrolls, opening at its bottom so the answers sit just above the composer. It never takes
  more than the height the bar offers it either (`RequestDock.height`), so it fits in its first
  layout. Laid out taller than the screen (an approval at the largest text sizes, before its room
  was measured), it moved the whole screen and the room with it: the room shrank 12 pt a pass and
  took about 80 redraws of the chat to settle. Once the person
  scrolls it, it stays where they left it while the keyboard or the composer changes its room; it
  goes back to the answers when it turns or starts to overflow.
- The card is never wider than the screen. Questions and picks wrap; in a card of several
  questions each earlier answer is one line ("Which Google Workspace…: Yes—Gmail, Calendar…") that
  truncates inside the card, and tapping it goes back to that question. Rows of chips wrap and a
  chip too long for a line shortens its text (`FlowLines`).
- On the Mac a card's words can be selected and copied, as a reply's can: the question or prompt,
  the description, each command and its risk, the scope line and the fine print. A right click on
  a selection offers Copy. Rows, buttons, tiles, fields and the countdown don't select: one click
  still picks, answers or types, and selecting never answers or closes the card. On iPhone and
  iPad a card's text stays as it is ([chat.md](chat.md) §3, Selection).
- A card with a deadline shows a countdown in its header ("m:ss", red under 30 s). Connection
  requests carry one (`deadline_at` or `timeout_seconds`); other requests do when their params
  include `timeout_seconds`.
- While the person types in the composer on iPhone (and iPad in compact width), the card steps
  aside for the `needsYouDock` (`RequestDock` in HermesKit decides when, and what it offers):
  "Hermes is waiting for you" (or the Bot's name), then what is waiting, whole: the question wraps
  over up to four lines (two at the largest text sizes) and is never cut in the middle; the rest
  is on the card, one tap on the question or the chevron away. VoiceOver reads the whole question.
  - A request that arrives while the keyboard is up over an empty composer gets its full card: the
    keyboard steps aside. One that arrives mid-typing docks, and the typing carries on.
  - A `clarify` of one question with a single pick shows its picks as chips (up to four, each
    short enough for a chip; a pick's detail after " — " stays on the card). A tap answers with that
    pick, by the request's id, as Send on the card would. At the largest text sizes the chips stay
    on the card. Several questions or several picks open the card.
  - Where Send takes the composer's words while something waits is decided in one place,
    `ComposerRoute` in HermesKit, for the item on show (approvals first), on both transports: a Bot
    Chat answers over the socket (`sendAnswer`), a Hermes chat over `/v1/runs` (`answerRunQuestion`).
    A blocking question reads no steer, so words that don't answer it never go as if they did: the
    composer says where they go before Send (`composerNotAnswer`, a strip above the field that
    shows from the first character and that VoiceOver reads before the field).

| What is on show | Send | The composer says | The dock says |
|---|---|---|---|
| One question that takes words (`composerAnswer`) | answers it by its id, `{answers: {qid: text}}`, receipt "Answered · …" | "Answer <name>"; no send mode, no Think | "Or type your own answer below." (picks) or "Type your answer below and send it." |
| A step of several questions (`composerAnswerStep`) | saves the step on show and the card moves on; Send on the last step sends all the answers and settles the card | "Answer question 2 of 3", Send reads "Send answer" | "Question 2 of 3. Open it to pick one, or type your answer below." (`needsYouDockStep`); after a saved step it starts "Answer saved." (`needsYouDockStepSaved`) |
| A question of several picks, or a step that takes several | a message (steer or next, as the mode chip says); the question still waits | "Sends as a message · answer on the card" (first half follows the mode) | "Open it to pick. What you type below sends as a message." (`needsYouDockPicks`) |
| An approval | the next message: the chip reads Send Next unless the person picks another | "Sends next · the approval comes first" | the approval's own line |
| A picture or a file in the draft | the next message | "Sends next · answers are words only" | "Type your answer below in words. A picture, a file, a quote or a command sends without answering." (`needsYouDockWords`) |
| A reply to a passage (a quote) | a message | "Sends as a message · answers are words only" | the same line as a picture |
| A `/command` | runs as ever; the question still waits | "Runs as a command · the question still waits" | the same line as a picture |
| A secret, sudo password, vault unlock, login or code | a message, as the mode chip says; the ask is answered only on its card | "Sends as a message · answer on the card" | "Open it to answer." |
| Nothing waiting | as ever | nothing | no dock |

  - A message sent while a question waits shows under its bubble "Sent as a message · Hermes
    reads it after you answer" (`followUpBubbleAfterAnswer`); it never stands in for the answer.
  - The value typed into a secret, sudo, vault or code card's own field is answered by its id and
    never shown again: not in a message, a receipt, a settled item, the follow-up bubble, a log
    or an accessibility label (`HermesRequest.Kind.carriesSecret`).
  - The composer and the card share the steps of a card of several questions
    (`ClarifySteps`), so the step the card shows is the step Send answers, and the answers so far
    survive the card stepping aside for the dock.
  - An approval offers Deny and Allow (Don't Save and Save for a memory save) beside the command,
    only for a short command shown whole (`VisibleText.fitsAtAGlance`, 44 characters, one line),
    never for a flagged command or a card fill: those say "Open it to answer." Other requests say
    the same. A flagged command's tile shows the shield (`exclamationmark.shield`) in place of the
    raised hand.
  - Several waiting (approvals first, then the rest, oldest first): "‹ 1 of 3 ›" beside the title
    steps through them, and each is answered by its own id. The full card shows the same stepper
    above it when several requests other than approvals wait; approvals keep their batch card.
    The card shows the request stepped to.
- When a request is settled, the card leaves and a one-line receipt is added to the transcript
  (`ReceiptRow`). Receipts are the app's own; Hermes doesn't store them. No secret, password or
  code ever goes into a receipt.
- A question (`clarify`, or a `setup_choose` choice) settles into the design's `settledQuestion`
  (`SettledQuestionView`, built from `SettledQuestion` in HermesKit) instead of a receipt. It
  sits in the reply of the turn that asked, where the question was:
  - "Hermes asked" (or the Bot's name), or "… asked 3 questions", then each question as Hermes
    asked it, with invisible characters shown (`VisibleText`).
  - Under "You answered", the person's answer in their own bubble at the trailing edge. A pick
    has a check mark. Words typed under Other, or in the composer, show as typed. A skipped
    question reads "You skipped this".
  - When the wait ended without an answer, one line says why. "Hermes stopped waiting · no
    answer after 5 min", "Cancelled · you stopped this reply", "Answered on another device" or
    "Not answered". An answer that got there too late shows dashed under "Not sent", with
    "… stopped waiting before your answer got there".
  - The answer stays put after the turn, a reload, a relaunch and loading earlier messages, and
    on other devices. Hermes stores the `clarify` call and its result (`tools/clarify_tool.py`
    `_result`: `{responses: [{question, choices_offered, status, user_response}], outcome}`),
    and the chat rebuilds the item from them. Older Hermes stored one `user_response`; that
    reads too. The `clarify` step stays in the reply's steps.
  - The item made the moment the person answers is the app's own. It joins its turn's reply
    by the message it follows, never by position, so loading earlier messages doesn't move it.
    It follows that message through compaction and is hidden while the message isn't loaded.
    It gives way to the stored item once the chat reads that back (the same call, or the same
    questions in order), so it shows once.
  - VoiceOver reads it as one element, from the design's captions: "Hermes asked: Which
    environment? You picked Staging." Copy puts each question and its answer on the
    clipboard, one per line. It is a long press on iPhone and iPad. On the Mac it is a button
    on hover, ⌘C when the item has focus (with the design's focus ring) and a right click.
  - Secrets, sudo passwords and the vault prompts never make this item. They keep their
    receipt, which has no value in it.
- Hermes can withdraw a request (`request.cancel` with `id`, `method`, `reason`). Only the card or
  waiting approval with that id is removed, with a receipt for the reason:

| `reason` | Receipt |
|---|---|
| `timeout` | "Hermes stopped waiting · no answer in time" (`requestTimedOut`) |
| `resolved` | "Answered on another device" (`requestAnsweredElsewhere`) |
| `interrupted` | "Cancelled · you stopped this reply" (`requestInterrupted`) |
| anything else (`shutdown`, `session_closed`…) | none; the card just goes |

- After a reconnect, `session.resume` brings back the chat's open requests (`open_requests`) and
  any pending connection (`pending_connection`), so their cards return.
- Answered on another device: Hermes settles a request with the first answer from any client and
  tells the others nothing (no `request.cancel`; a later answer to that id is dropped without a
  word). So each device asks itself (`RequestSync`): when it attaches or comes back, while a card is
  up and the chat moves on (`session.events.since` lists `open_requests` and changes nothing), and
  just before sending an answer. A card Hermes no longer lists goes with "Answered on another
  device", or "Hermes stopped waiting · no answer in time" past its deadline; an answer, password
  or key for it is not sent, and the chat says "Not sent · already answered on another device".
  Questions, approvals, secrets, sudo and the vault prompts all work this way. The mock settles one
  as another device would with `POST /api/mock/answer-elsewhere {"method"}`.

## 2. Request to card

| Request | Card | Inputs | Answer |
|---|---|---|---|
| `approval` | `approvalAsk` | an answer tile per choice Hermes offers | `{choice, all: false}` |
| `approval` with `smart_denied` | `approvalFlagged` | Run Once Anyway, Keep Blocked | `{choice: "once"}` or `{choice: "deny"}` |
| several `approval`s at once | `approvalBatch` | Deny All, Allow All Once, Allow All in Chat, Review Each | one answer per request shown on the card |
| an `approval` titled "Save to memory?" | `Memory.memorySaveAsk` ([memory.md](memory.md)) | Don't Save, Save, Save All in This Chat | `{choice}` |
| `clarify`, one question with choices | `clarifySingle` | radio rows, Something else… | `{answers: {qid: text}}` |
| `clarify`, `multi_select` | `clarifyMulti` | checkbox rows | `{answers: {qid: [label, …]}}`: the chosen labels as a list (a string would be read as one typed answer) |
| `clarify`, several questions | `clarifySteps` | one question per step, Back and Next | all answers in one result; a skipped question is `null` |
| `clarify`, no choices | `clarifyFree` | multi-line text | `{answers: {qid: text}}` |
| `secret` | `secretAsk` | masked field for `env_var` | `{value}` |
| `sudo` | `sudoAsk` | masked password for `command` | `{value}` |
| `vault.unlock_prompt` | `vaultUnlock` | master password | `{value}` |
| `vault.save_login` | `vaultSaveLogin` | username and password | `{value}` holding JSON `{identifier, password}` |
| `vault.code` | `codeAsk` | six digit boxes | `{value}` |
| `connection.request` event, fields needed | `connectCredentials` | one field per `required_env` entry | `connection.respond` |
| `connection.request`, OAuth | `connectSignIn` → `connectWaiting` → `connectDone` | one button, then the browser | `connection.respond`, then `connectors.operation.wake` |
| `connection.request`, plugins or skills | `installAsk` | a switch per item | `connection.respond` |
| `setup_choose`, kind `accent` | `chooseAccent` | colour swatches | `{picked, label}` |
| `setup_choose`, kind `theme` | `chooseTheme` | System, Light, Dark | `{picked, label}` |
| `setup_choose`, other kinds | `chooseOptions` | option rows with detail; `preselected` arrive ticked; `multi_select` decides radio or checkbox | `{picked, label}` (`picked` a list for multi-select), or `{picked: null, said}` for a typed answer |

Server requests are answered with a JSON-RPC response to their id (`srq-…`, and `relay-prompt-…`
for the approvals and questions Hermes v1 relays to an older-shaped socket; [chat.md](chat.md) §2).
A Bot chat's answers name its profile, since Hermes finds a Bot's session by it. A connection is
answered with `connection.respond {owner: {type: "session", session_id}, op_id, result}`, where
`result` is `{targets: [{name, status: "approved" | "skipped", env?}]}`; its card follows
`connection.update` (each target's `state`) until the update says `settled`. Managing connections
outside a chat (accounts, tool switches, servers, built-in toolsets) is in
[connections.md](connections.md).

Skipping or cancelling a value request (secret, sudo, vault) answers with an empty `value`
("Skipped · …"). In a `clarify` card Skip moves past a question, answering it `null`; skipping
every question sends them all as `null`. Skipping a choice sends `{picked: null}`. Skipping a
connection answers each of its targets `skipped`.

What a question was answered with goes into its `settledQuestion` (§1). The answer is read from
what the app sent until the chat reads back the stored result. Hermes stores the text as
`user_response`, and the app reads a text that matches one of `choices_offered` as a pick and
anything else as the person's words, item by item for a multi-select's list. A `null` is
stored as `skipped`.

Requests without a card:

- `preview.read`, `preview.act`, `terminal.read` and `window.read` are answered by the chat's
  Inspector when it is on screen ([inspector.md](inspector.md)); otherwise they are declined, so
  Hermes stops waiting at once.
- A request for a session no open chat shows is declined with code 4404 ("This chat isn't open in
  the Hermes app.").
- Everything else (`tour`, `display.install.sudo`, and any method the app doesn't know) is
  declined as unsupported (-32601), never left waiting.

Not built yet: Hermes' current onboarding and theme requests, `setup_beat`, `theme.pick` and
`theme.apply`. They are declined as unsupported. The `setup_choose` cards above serve gateways that
still send it (and the mock).

## 3. Approvals in detail

Fields used: `request_id`, `command`, `description`, `tool_name`, `choices`, `allow_session`,
`allow_permanent`, `smart_denied`, `pattern_keys` (or `pattern_key`), and `title` for memory
saves. `command`, `description` and `title` pass through `VisibleText`, so invisible and
reordering characters show as their codes (`⟨U+202E⟩`) and the person sees what will really run.

- Header: "Run this command?" ("Hermes needs your permission" when there is no command), then
  who is asking and the tool ("Hermes · terminal"; the Bot's name in a Bot Chat).
- Command box: `command` in monospace; the risk chip shows `description`.
- Every answer Hermes offers is a visible tile with its scope in one line. No answer is hidden
  in a menu.

| Tile | Shown when | Sends |
|---|---|---|
| Deny ("Don't run it") | always | `choice: deny` |
| Allow Once ("Only this command", primary) | always | `choice: once` |
| Allow in This Chat ("Until this chat ends") | `choices` has `session`, `allow_session` is not false, and the command isn't flagged | `choice: session` |
| Always Allow ("Every chat, saved") | `choices` has `always`, `allow_permanent` is not false, and the command isn't flagged | after "Always allow commands like this?", `choice: always` |

- With two tiles only (Deny, Allow Once) they sit in one row.
- The footnote names what an allow covers, from `pattern_keys` or `description` ("Allowing covers
  recursive deletes like this one. Change it any time in Chat Permissions."), when a session or
  permanent allow is offered.
- A flagged command (`smart_denied`) gets its own card: "Hermes's safety check flagged this",
  "You can still run it once if you trust it.", Run Once Anyway and Keep Blocked (recommended).
  It is answered only here, never from a notification, the Lock Screen or the dock.
- Keyboard on Mac and iPad: Return allows once, Escape denies. On a flagged card Return keeps it
  blocked. On the batch card Return allows all once and Escape denies all.
- **Batch card.** Shown only when every waiting command shows whole on the card and none is
  flagged or a memory save; otherwise they are answered one at a time. Allow All in Chat appears
  when every one offers it, and an "Always Allow All…" link when every one offers that, with its
  own confirmation. The batch answers exactly the approvals it showed (by id); one that arrived
  after it was drawn waits for its own answer.
- The … menu holds optional extras only. Copy Command is always there; the rest need the gateway
  protocol:

| Item | Does |
|---|---|
| Copy Command | copies `command` |
| Ask Hermes to Explain | denies, then sends "Explain what this command does and why you need it." as a steer (or a new message if the turn has ended) |
| Deny with a Note… | denies, then sends the note the same way |
| Allow Everything in This Chat… | after a confirmation, `config.set {key: "yolo", value: "on", session_id, profile?}` (adding `scope: "session"` only on pre-authority gateways, since Hermes 1.0 refuses `scope != "global"` with 4001), and allows the command on the card once |
| Chat Permissions | opens the permissions sheet (`qaPermissions`) |

- Receipts: "Allowed once · …", "Denied · …", "Always allowed · …", and for a session allow
  "Allowed in this chat · …" with Manage, which opens the permissions sheet (`approvalReceipt`).
  A batch says "3 commands". Memory saves: "Saved to memory · …", "Not saved · …", "Saving to
  memory in this chat · …".
- The permissions sheet ("Chat Permissions") has an "Allow Everything in This Chat" switch, which
  follows `session.info`'s `yolo`, and lists what was allowed in this chat from approval cards on
  this device ("Nothing allowed for this chat yet."). Its footer says these end with the chat, and
  that commands always allowed apply in every chat and are reviewed with `/approvals`. Hermes has
  no call to revoke a single session permission, so the list can't remove one.
- Over the API server (no backend socket), Hermes asks for approvals and questions:
  `POST /v1/runs/{id}/approval {request_id, execution_generation, choice}`, one at a time
  (`RunPromptAnswer`; a question's answer goes to `/clarify` with `answer`, below). Hermes takes
  exactly those keys and refuses any other body with 400 `invalid_params`. The generation is the one the
  approval was asked in: `approval.request` carries it, and the run's status
  (`execution_generation`, with the prompts it waits on in `pending_controls`) supplies it when
  the event didn't. A gateway whose runs have no generation gets `{choice, request_id}`.
  The … menu offers only Copy Command.
  - `approval.settled` on the run's events (`{prompt_id, execution_generation}`) says Hermes
    stopped waiting on an approval: answered here or on another device, timed out, or its
    generation ended (`gateway/session_pending_controls.py`). It doesn't say which, so, as for a
    question (below), the card for that prompt (and generation, when the card has one), and only
    that card, goes with "Answered on another device", or "Hermes stopped waiting · no answer in
    time" past its `timeout_s`, counted from when Hermes asked (the event's `timestamp`, so a
    request the app heard late keeps Hermes's deadline, and one the status raised first takes it
    when the event comes). One answered here goes without a word (`RunApprovals`), and so does one
    Stop ended (the turn says how it ended). An answer tapped after that isn't sent: the chat says
    "Not sent · already answered on another device". Older gateways say `approval.responded` after
    an answer over HTTP instead, which clears the card.
  - `stale_generation` (409): the run moved on (claimed again after a restart or a drain). Its
    status is read again. Hermes drops a prompt with its generation, so it's usually gone: the card
    settles as below, and the claimed turn asks again on a new card. Only if the same prompt still
    waits does the answer go once more, with the new generation. Stale a second time, or refused as
    `invalid_params`, the card comes back with the reason in words, never the code.
  - When the approval's event carried no generation, the run's status is read for it; a read that
    fails is retried as below (a gateway that wants the generation refuses the short body for
    good), and a run the gateway doesn't list gets the short body.
  - `approval_not_pending` (409), or a 200 that says `already_resolved`: it was answered on another
    device, timed out, or the turn ended. The card goes, and the chat says "Hermes stopped waiting
    before your answer got there · …", never a code.
  - A busy or unreachable gateway gets the answer when it can: it's asked again after 2, 4, 8, 16,
    then every 30 s, for up to four minutes (Hermes waits five). A repeat that lands after the first
    may find its own first answer settled, so it says nothing. Only then does the card come back
    with the error.
  - **Questions** (`RunQuestions`). Hermes's clarify tool asks one question per prompt, listed in
    the run's status (`pending_controls`, `kind: clarify`, with `question`, `choices`,
    `multi_select` and, when Hermes says, `timeout_s`) and sent on the run's events as
    `clarify.request` (`gateway/session_pending_controls.py`). Each gets the card a socket chat's
    `clarify` of one question gets (§2), by its `prompt_id`, and the turn header says "Waiting for
    your answer". The line Hermes adds for chat apps ("Reply "skip" to skip this question.") is
    left off: the card has Skip, and a typed "skip" would be taken as the answer here.
  - A gateway that lists the question only in the status sends nothing while it waits, so while the
    run's events are quiet the app reads the status (`RunStatusWatch`): after 10 s of quiet, every
    2 s while Hermes's question step runs with no card up, and every 15 s while a card is up.
  - The answer is one string, `{request_id, execution_generation, answer}`: the words or the pick
    as shown (Hermes strips "(Recommended)"), several picks as a JSON list of their labels, and a
    skip as `""`, which Hermes records as skipped. It's sent and refused as an approval's is
    (above), with the same receipts.
  - `clarify.settled`, or a status that no longer lists the question, while its card is still up
    here: Hermes stopped waiting without this device's answer. The card goes with "Answered on
    another device", or "Hermes stopped waiting · no answer in time" past its `timeout_s`, counted
    from when Hermes asked: the event's `timestamp`, so a question the app heard late keeps
    Hermes's deadline, or, for one only the status listed (it carries no time), when that read
    began. The event, arriving after a status read raised the card, brings its deadline forward:
    the countdown on the card and the line it ends with both go by Hermes's deadline from then on,
    also for a card that comes back after an answer that didn't go. A question the turn still asks
    when it ends goes with it, without a word.
- **Answers the gateway can't take yet** (`AnswerLedger`). Hermes acknowledges no answer: it
  resolves the request id it's given if that request is still open and drops it otherwise. So an
  approval, question or choice answered over the socket is kept by its id until the next attach
  says how it went. With no socket to send it on (reconnecting, a pause), the card goes as usual
  and a receipt says "Your answer goes to <Mac> when it's back"; on attaching, if Hermes lists
  that request in `open_requests` the answer goes again, to that id only, and the card isn't
  shown a second time. An answer written to a socket that died before Hermes read it goes again
  the same way. One that never went out to a request Hermes stopped waiting for (approvals wait 5
  minutes) says "Hermes stopped waiting before your answer got there". A flagged command's answer
  still comes only from its card. Passwords, keys and codes are never kept: with no socket the
  card comes back to be answered again.

## 4. Inputs inside cards

- Choice rows are whole-row buttons. A pick is a choice, not a send: Send (or Next, in a
  multi-step card) confirms it, and Return does the same on a keyboard. In multi-select the
  Submit button shows the count and needs at least one pick.
- "Something else…" turns into an inline "Your answer" field; Send in the footer sends it.
- Masked fields never echo into the transcript. The eye reveals the value. On iPhone and iPad an
  empty key field offers the system Paste button; password fields don't. Password fields set
  `.textContentType(.password)` so AutoFill offers passwords; the code card uses `.oneTimeCode`
  and the number pad, and has Paste Code on the Mac.
- The code card takes six digits and sends on the sixth.
- The fine-print line under a field says where the value goes and how long it is kept. Keep that
  text; it is part of the trust model:

| Card | Fine print |
|---|---|
| `secretAsk` | "Saved to the gateway's .env. Never shown in chat or sent to the model." |
| `sudoAsk` | "Used for this command only. Hermes doesn't keep it." |
| `vaultUnlock` | "Goes straight to {name} on {gateway}. Only a session token stays, and it locks after 30 minutes idle." (Keep Locked / Unlock) |
| `vaultSaveLogin` | "Saved encrypted in Hermes's vault on {gateway}. Hermes fills it in and never sees it." (Not Now / Save & Sign In) |
| `connectSignIn` | "Opens {host} in your browser. Hermes never sees your password." |

- Connection fields: the label is the variable name plus "required" or "optional"; `secret`
  decides masked or plain; defaults fill in; Connect waits for every required field.
- OAuth: Sign In tells Hermes to go ahead (`connection.respond` with `approved`), opens the
  sign-in in `ASWebAuthenticationSession`, then tells Hermes the browser came back
  (`connectors.operation.wake {owner, op_id}`). The card shows `connectWaiting` ("Waiting for you
  to finish in the browser…", Cancel, Open Again) until `connection.update` reports the target
  connected, then `connectDone`.

## 5. Buttons

Every card footer is a pair: secondary (Skip, Cancel, Back, Not Now, Skip All) on the left and
the primary action on the right (Save Key, Run, Unlock, Save & Fill, Continue, Connect, Install N,
Send, Next, Submit), equal widths. Escape triggers the secondary and Return the primary.
Approvals use answer tiles instead, and the first OAuth step is one full-width "Sign In with …"
button.

## 6. Voice

During a call the approval card docks at the bottom and can also be answered by voice
(`talkApproval`, [voice.md](voice.md) §4.3; `SpokenAnswers.approval`): "allow once" (or a short
yes such as "yes", "go ahead", "run it"), "allow in this chat", or "deny" (any no, at any time).

- A yes said within 2 s of the card appearing is refused, so the person reads it first.
- "Allow in this chat" falls back to Allow Once when the chat allow isn't offered.
- These need a tap on the card, whatever is said:
  - Always Allow;
  - a command Hermes's safety check flagged (`smart_denied`);
  - anything that deletes, wipes, kills or spends (`SpokenAnswers.isIrreversible`).
- Allowing everything in the chat can only be turned on from the card's … menu.

## 7. Acceptance checks

- Every request in the table produces its card, and every answer reaches Hermes in the shape
  listed.
- Tiles shown match the `choices` and `allow_*` flags exactly.
- A withdrawn request clears only its own card.
- Answers go to the request the person saw, by id, never to "whatever is pending now".
- A question answered on the iPhone leaves the Mac within a second of the turn moving on, and the
  other way round; a device that was asleep or in the background takes the card down when it comes
  back; a card answered on both sends only the first answer (`POST /api/mock/answer-elsewhere`).
- With the mock backend's sockets cut (`POST /api/mock/drop-sockets {"outage": 10}`) just before
  Allow Once on an "approve" card, the receipt says the answer goes when the Mac is back, and the
  command runs once the socket is back, without the card showing again.
- No secret, password or code ever appears in the transcript, receipts, logs or notifications
  (push rules: [notifications.md](notifications.md)).
- Flagged commands can only be run from their card in the app.
- Cards work with VoiceOver, Dynamic Type and a hardware keyboard.
- On an iPhone, "clarify dose" sent with the keyboard up shows the full card and the keyboard goes;
  "clarify dose later" with something typed meanwhile docks with the whole question and its chips,
  and the typing carries on. A chip answers it; so does Send with words in the composer ("clarify
  open later"). "clarify twice" says "1 of 2" on the card and in the dock, and steps through them.
  The line above the card reads "Waiting for your answer" and holds still.
- Over the API server alone (the mock gateway, `Tools/mock-hermes/server.py`), "clarify" shows its
  question on the card while the turn waits, and the turn goes on with the answer; so does "clarify
  quiet", which Hermes lists only in the run's status. "clarify multi" and "clarify open" answer
  with several picks and with words, Skip answers nothing, "clarify elsewhere" takes the card down
  with "Answered on another device", and "clarify timeout" with "Hermes stopped waiting · no answer
  in time", also with the mock's `--late-events 8`, which brings the question 8 s late. With
  `--late-events 12` the run's status raises the card first, its countdown from that read, and when
  the event lands the countdown drops to Hermes's own time left. The same goes for approvals:
  "approve elsewhere" takes its card down within a few seconds with "Answered on another device",
  while the command runs, and "approve timeout" with "Hermes stopped waiting · no answer in time";
  "approve elsewhere legacy" (an older gateway, which says nothing) leaves it up until the reply
  moves on.
- Every answer stays next to its question (§1): in a Bot Chat, "clarify dose" answered with a
  pick and again with Other, "clarify open" answered from the composer, and "clarify pair". In a
  Hermes chat over the API server, "clarify", "clarify multi" and "clarify open". After the turn,
  a relaunch, and an answer from another device while Hermes is still saving the turn, it shows
  once, with the answer under "You answered" (`RequestCardUITests`); after loading earlier
  messages and compaction too (`theAnswerKeepsItsTurnAfterOlderPagesLoad`, `cardsKeepTheirReplyAfterCompaction`). A second device that opens the chat
  reads the same stored answer, as a relaunch does. Nothing from a secret, sudo or vault
  request shows.
- Where the composer's words go (§1, `ComposerAnswerRoutingTests`), in a Bot Chat and in a Hermes
  chat over the API server alike: "clarify pair" answered from the composer saves question 1,
  the card moves to "Question 2 of 2" and Send there settles the card with both answers;
  "clarify multi" (or a step with several picks) sends the words as a message under "Sends as a
  message · answer on the card"; a picture, a quote and a `/command` each say their strip and
  leave the question waiting; "approve clarify" puts the approval first, the chip reads Send
  Next and the words wait behind it with "Sends next · the approval comes first"; a secret or
  sudo ask sends the words as a message under its strip from the first character, and the value
  typed on the card shows nowhere. Each message that didn't answer reads "Sent as a message ·
  Hermes reads it after you answer" under its bubble.
- No card is wider than the screen: "clarify pair", answered with its long first pick, shows
  "Question 2 of 2" whole on the smallest iPhone, an iPad and the Mac (`RequestCardUITests`).
- On the Mac, a double click on the question of "clarify multi" or on the "Recursive delete" risk
  of "approve" selects a word, and a right click over it offers Copy. A single click still picks a
  row or presses Allow Once, and "approve script" still scrolls and fades its command.
- Against the mock backend (`Tools/mock-hermes/chats.py`), words in a message ask for each card:
  "approve", "batch", "flagged", "clarify" (and "clarify steps", "clarify multi", "clarify open",
  "clarify long" for picks of three lines, "clarify pair" for two questions with a long first answer,
  "clarify dose" for a long question with short picks, "clarify twice" for two at once),
  "secret", "sudo", "unlock", "save login", "2fa", "choose accent", "choose theme", "choose apps",
  "connect linear", "sign in", "install" and "timeout".

## 8. Setup

Requests are answered in the chat with nothing to set up. Answering from a notification needs
notifications and, on iPhone and iPad, the push plugin ([setup.md](setup.md) §4.13); approvals in
widgets need Face ID, Touch ID or a passcode (§4.15).
