# Composer and voice

This document covers the composer (the panel where the person writes, attaches and sends), what
each control does and which Hermes call it maps to, dictation into the field, and where Talk starts.
Messages sent while a turn runs are in [follow-ups.md](follow-ups.md); commands, skills and the
pills in the field are in [commands-and-references.md](commands-and-references.md).

Code: `App/Views/Composer/ComposerView.swift` (the panel and its controls), `PillTextView.swift`
(the text field), `SlashMenu.swift`, `FollowUpComposer.swift`, `ProjectChip.swift`;
`App/Support/DictationController.swift` (speech to text), `VoiceRecorderViews.swift` (voice
messages), `App/Audio/` (the engine, transcription, voices, the recorder and Listen); `App/Model/TalkSession.swift`,
`TalkCenter.swift` and `App/Views/Talk/` (Talk). The audio design is in [voice.md](voice.md). Names in backticks such as `composerEditing`
are the design's component names, used in code comments.

A chat sends over one of two transports (see [chat.md](chat.md) §2): the backend's JSON-RPC
socket ("gateway protocol", whenever the gateway has a linked Hermes backend, and always for Bot
Chats), or the gateway's API server. Several controls only exist on the first.

## 1. Layout

One floating Liquid Glass panel (regular glass, corner radius 28 at the default text size, see
below). Top to bottom, each row appears only when it has content:

1. The queue tray (Send Next, [follow-ups.md](follow-ups.md) §4), with Edit and Remove on each
   row (§4b) and paused after Stop (§4c)
2. A strip for what the field is doing: editing a queued message ("Editing message 2 in Up Next ·
   Send saves it", `composerQueueEditing`; ✕ or Escape cancels the edit),
   steering a helper (`helperSteer`), Edit and Resend ("Editing · goes in a new chat; this one stays",
   `composerEditing`), or a message given back by Undo ("Undone · your message is back to edit")
3. Image thumbnails
4. Skill chips (up to five, `composerSkills`), then file and PDF chips (`composerFiles`)
5. The text field, with Bot and gateway-file pills inline
6. The command hint line, in command mode (`composerCommand`)
7. Controls: **+**, **Think** (or the mode chip while a turn runs and the field has content), the
   background-process chip (`processChip`, [background-processes.md](background-processes.md)
   §5), the project chip (`projectChip`, [projects.md](projects.md)), a spacer, a short status
   when the gateway is busy, connecting or needs a sign-in, **Dictate**, then one trailing
   button. Bot Chats have no Think control, and its slot takes no room until the mode chip shows
   in it. While dictating, the whole controls row becomes the dictation row (§3). Holding
   Dictate records a voice message instead: the field and controls become the recorder, locked
   and Review panels ([voice.md](voice.md) §2).

   The composer grows with the text (`composerTypeLarge`, `composerTypeAX1`, `composerTypeAX3`,
   `composerTypeAX5`, `composerTypeAX5Busy`, `composerTypeAX5Pad`; the sizes are
   `ComposerSizing`). +, Dictate, the trailing button and the dictation row's buttons are 36 pt
   circles at Large, the default, and grow 2 pt a size to 52 pt at AX5; their glyphs grow with
   them and keep their size against the circle (the design draws each glyph's frame at half its
   circle, 18 pt at Large and 26 pt at AX5; the + symbol draws at 16 pt at Large and 23 pt at
   AX5). Each has a hit area of at least 44 pt, centered on the circle, and so does the close
   button on a dictation error. The panel's corner radius follows the buttons, half a button plus
   10 pt: 28 at Large, 36 at AX5. The buttons and chips on the controls row are 8 pt apart at
   every size. The chips (Think or the mode chip, the process chip, the project
   chip and the status) grow until the first accessibility size, AX1, and stop there at 44 pt
   tall, with 20 pt glyphs, a 21 pt running dot and a 28 pt project tile; a long press shows a
   chip large (the Large Content Viewer).

   Up to xxxLarge, and on iPad and the Mac at every size, the controls are one row and it is
   never wider than the panel: when it runs out of room, the process chip truncates first, then
   the project chip (its branch before its name), then Think. From AX1 in a compact width (an
   iPhone, an iPad in Slide Over), the chips move to their own row (`chipRow`) under the field,
   8 pt apart: it scrolls sideways within the panel's edges and never truncates, a chip that isn't shown takes no room,
   and the project chip stays beside the mode chip while a turn runs. The controls row under it
   keeps +, the status, Dictate and the trailing button. VoiceOver and the keyboard
   go field, chips, +, Dictate, then the trailing button, and VoiceOver reads each chip's full
   label. The Mac keeps the Large sizes at every text size.

   At the accessibility sizes the field's placeholder ("Reply to Hermes…") wraps and the field
   grows to hold it, rather than cutting it off.

The model picker is in the chat's title, not in the composer.

Menus that grow up from the composer (the "/" and "@" menus, a group chat's members) never pass
the top bar or a banner under it, with the keyboard up or down: each is as tall as its rows, at
most 440 pt, and at most the room between the bar's bottom edge and the composer less 8 pt
(`ComposerMenuRoom`); what doesn't fit scrolls inside it. The chat screens measure where the bar
ends (`composerCeiling`), the composer measures its own top (`ComposerTop`, read only by the menu,
so the keyboard moving doesn't redraw the composer), and the bar's height is never animated. The
chat's jump pill sits in the same room: while a menu leaves it none, it steps aside rather than
rise over the top bar.

On an iPhone Duo held partly folded, nothing under a screen crosses the fold (`fold.elyx`
`duoBookChat`, `duoTabletopChat`; [iphone-duo-design.md](iphone-duo-design.md)). The screen reads
the fold's reserved region (`reservedRegions(kind: .division)`) and `FoldLayout` decides from it and
the screen's size, never from a midpoint. With the fold down the screen (book), the composer and the
bars of a group chat, a helper's page and a Board card move into the trailing half, or the leading
one when the trailing half is under 320 pt and the leading one is wider; the jump pill moves with
them. With the fold across it (tabletop), the composer stays below the fold and its menus stop at
the fold's lower edge, as they stop at the top bar. For a screen laid out in columns, `FoldLayout`
splits them evenly either side, keeping the outer margins and widening the gap at the fold. The bar
moves without animation and nothing follows the hinge. Held flat, before iOS 27.1, on other iPhones,
iPad and the Mac, the bar spans the screen as above.

The trailing button is the only tinted control:

| Situation | Trailing button |
|---|---|
| Field empty, nothing attached | Talk (waveform) |
| Text, images, files, skills or a command present | Send (arrow) |
| Nothing running, field empty, messages queued after a Stop | Send: sends the first queued message |
| A turn is running, field empty | Stop |
| A turn is running, field has content | Send, read to VoiceOver as "Send, Steer" (the mode it will use) |
| Dictating | Done (checkmark), at the end of the dictation row |

Where Talk isn't offered (a helper's page, the Mac project home), the trailing button is a
disabled Send instead of the waveform.

Offline, the panel dims to half opacity and +, Dictate and the trailing button are disabled.

## 2. What each control does

| Control | Behaviour | Hermes |
|---|---|---|
| Send | Submits the text with its images, files and skills; the message appears at once and the chat turns the page ([chat.md](chat.md) §4). If the turn can't start, everything goes back into the field | Gateway protocol: `session.create` or `session.resume`, then `prompt.submit {session_id, text}` (see below). API server: `POST /v1/runs {input, session_id, model, provider, model_options}` with an `Idempotency-Key`, or `POST /api/sessions/{id}/chat/stream` when there are images |
| Stop | Interrupts the running turn; queued messages wait for a Send. On the legacy dispatcher, what the gateway's own queue held comes back first in Up Next, Not sent, and a receipt names helpers stopped and an approval declined with it; the session authority keeps its queue and runs it next ([follow-ups.md](follow-ups.md) §4) | `session.interrupt {session_id}` (on the session authority `{session_id, execution_generation, profile}`, naming the turn on screen), or `POST /v1/runs/{id}/stop` (retried while a queued run answers 409). If no end arrives, the app marks the turn stopped after 12 s (15 s over the API server); on the session authority it waits for Hermes's own end, and a refused Stop leaves the turn running |
| + → Photos, Camera, Paste | Attach images (up to four per pick from Photos; Camera on iPhone and iPad; Paste takes an image from the clipboard). Images are scaled to 1600 px and kept as JPEG. Disabled where the chat can't send images | `image.attach_bytes {session_id, content_base64, filename}` per image at send time. Over the API server, images need the gateway's session chat stream |
| + → Files | Attach files or PDFs from the device, up to 20 MB each; images picked here become image attachments. A file in iCloud Drive or another provider is downloaded first; a package or folder (a Pages document) goes as a zip of it. A file that can't be read or downloaded, or a pick Files couldn't hand over, says so in an alert. When Hermes refuses a file at send time, everything goes back into the field and the refusal row above the composer says why in plain words, with the file's name (a full disk, over Hermes's cap, a file that arrived broken, a Hermes without uploads), never the raw error. A Hermes before 0.23.1 reads a file in one socket message of at most 16 MiB, so a file over 12 MB isn't sent to it: the row says it's larger than this Hermes takes until Hermes is updated. A chat whose session Hermes closed meanwhile resumes and uploads again, once | `pdf.attach {session_id, content_base64, filename}` sends a PDF's pages as images; anything else, or a PDF the gateway can't render, goes with `file.attach {session_id, data_url, name}` and the prompt carries its `@file:` reference. A file over 12 MB waits for `/api/status`'s `version` first. A 4001 "session not found" on an upload resumes the chat (`session.resume`) and uploads everything again. The API server has no upload: text files and PDFs with a text layer go inline after the message, anything else is refused with an alert |
| + → File on Gateway… | Puts `@` in the field to pick a file on the Hermes machine; the same as typing `@path`. Gateway protocol only, not in Bot Chats | `complete.path` |
| + → Skills…, Commands… | Put `/` in the field and open the slash menu (Skills… opens the full skill list). Shown over the gateway protocol when the gateway has skills | the catalog from `commands.catalog` and `complete.slash`; see [commands-and-references.md](commands-and-references.md) |
| Think | Reasoning effort for this chat: Auto, Off, Minimal, Low, Medium, High, Extra High, Max. Applied when the next turn starts. On Hermes 1.0 a model that declares its levels offers Off and only those, and a level it doesn't declare shows as the one Hermes runs ([sessions-and-models.md](sessions-and-models.md) §4) | Gateway protocol: `config.set {session_id, key: "reasoning", value}` when it changed; API server: `model_options.reasoning_effort` |
| Typing `/` | A query capsule in the field and the slash menu above the composer, filtered on the device | — |
| Picking a command that takes an argument | Command mode: command pill, argument placeholder, hint line; Send disabled until the argument is there (`composerCommand`) | on Send: the app's own handling, or `slash.exec` / `command.dispatch` |
| Typing `@`, picking a Bot or path | A query capsule, then an atomic pill inline (`composerReferences`) | `complete.path {word, session_id}` for files (debounced, up to 12 items); the roster for Bots |
| Mode chip (turn running, field has content) | How Send delivers this message: Steer, Redirect, Send Next, Ask Aside, Run in Background (`FollowUps.modeMenu`) | `session.steer`, `session.redirect`, `prompt.submit {queued: true}` at turn end, `prompt.btw`, `prompt.background`; [follow-ups.md](follow-ups.md) |
| Queue tray | Messages waiting for the turn to end; Edit and Remove on each row (Remove only while paused after Stop), reorder, Steer Now, Undo after Remove | held by the app, sent one per turn; Edit and Remove make no gateway call ([follow-ups.md](follow-ups.md) §4b, §4c) |

Over the gateway protocol, Send also sets the chat's model and reasoning effort on its session when
they changed (`config.set` with `key: "model"`, value `"<model> --provider <provider>"`, and
`key: "reasoning"`), and expands skills with `command.dispatch {name, arg, session_id}`, whose
`message` becomes the prompt ([commands-and-references.md](commands-and-references.md) §4). If
the backend no longer knows the session, the app resumes it and sends once more. If the socket
refuses a normal chat's turn before anything started, the turn goes to the API server instead.

When `gateway.ready` says `session_authority: true` (Hermes Agent 0.23.3 and newer, Bot Mode
backends), `prompt.submit` also carries a `submission_id`. The app mints it once per message and
sends the same one when it resends that message after a resume, so Hermes admits it once. Besides a
session it no longer has (`not_found`), the authority refuses a message with 4001
`permission_denied` when this socket hasn't resumed the chat, as after a reconnect: it refuses
before taking anything, so the app resumes and sends once more there too. Photos uploaded with the
message (`image.attach_bytes`) are refused the same way and uploaded again after the same resume. A
Bot's chat names that Bot's `profile` on every message and upload, as its resume does, queued
messages and notification replies included: without it the authority looks for the chat on the
gateway's own Bot and refuses it `permission_denied`, even right after the resume. The authority
only stages an uploaded photo: each message names its own photos in `attachments`, by path and type,
queued messages included, so a photo always goes with the message it was sent with. It takes at most
ten per message, so a message with more stays unsent, in the field or held in Up Next, and says
"Hermes takes up to 10 photos per message" as a refusal without Try Again (`refusalRow`,
docs/chat.md §4d). Send Again is a new message with a new id. Other sockets get exactly the keys they always got: their
`prompt.submit` refuses any key it doesn't know with error 4000.

Attachments are uploaded only when the message is sent, so removing one from the composer needs
no call.

Not built yet: Hermes' `image.generate` and `image.detach`.

## 3. Dictation (speech to text)

Words are transcribed **on the device** and land in the field as normal text. Nothing is sent
until the person taps Send. Dictation holds the audio coordinator's dictation role while it
listens ([voice.md](voice.md) §7): it never sets up the audio session itself, and during a call
it's refused ("Dictation is off during a call").

- Tapping Dictate turns the controls row into the dictation row (`dictationLive`): Cancel, a live
  level meter, the language, the elapsed time and Done. The words land at the caret (over a
  selection), the newest lighter until they settle; typing carries on around them, because the
  dictated span is marked in the field (`PillTextController.beginDictation`).
- Done keeps the words as ordinary text, with the field focused. Cancel takes out only the
  dictated words. There is no silence timeout or time limit.
- The language chip lists the languages on the device, Device Language and Add Language (the
  ones that can download); picking one keeps what was heard and listens again in it. Holding
  the microphone records a voice message ([voice.md](voice.md) §2), so the language switch lives
  in the dictation row rather than on a long press.
- Group chats have Dictate and voice messages too; a voice message there sends its transcript,
  as group chats carry text.
- Speech: `SpeechAnalyzer` with a `DictationTranscriber` (progressive long dictation,
  punctuation, emoji) for the device's language, falling back to US English, fed from the
  coordinator's microphone tap (`SpeechInput`).
- The speech model downloads on first use (`AssetInventory`): the row says "Downloading English
  for dictation · 40%" with a bar.
- It works offline: Dictate stays enabled when the gateway can't be reached.
- Failures are shown in the row, with Try Again and close.
- The level meter follows the audio's power (−50 to 0 dB), updated about 20 times a second.
- Permissions: the microphone, asked on first use. On-device transcription needs no
  speech-recognition permission. If the microphone is off, an alert says "Microphone is off for
  Hermes", with Open Settings on iPhone and iPad.

## 4. Talk

A call with Hermes or a Bot, in the same chat: every spoken turn is a normal message (marked
Spoken), and the reply is read in the Bot's own voice. It opens from the trailing waveform button,
or Chat → Talk (⌥⌘V). The call lives outside the chat: minimising it (the chevron, swiping down)
keeps it going with a pill at the top of the chat ("Type into the call" in the field), and it
survives leaving the chat and the app going to the background. Everything about it, including
its states, audio and system integration, is in [voice.md](voice.md) §4.

## 5. Platform notes

- **Send with Return** (Settings → Chat, on by default): with a hardware keyboard, Return sends
  and Shift-Return starts a new line. The on-screen keyboard's Return always inserts a new line.
- **iPad** (and iPhone with a hardware keyboard): ⌥Return opens the send-mode menu while a turn
  runs, ⌘Return sends as Send Next while a turn runs and sends otherwise, whether or not Return
  sends ([follow-ups.md](follow-ups.md) §4a).
- **Mac:** ⌥Return sends next and ⌘Return redirects while a turn runs; ⌘. (Chat → Stop
  Responding) stops; ⌥⌘V starts Talk, and ends it while a call runs. Dictate is the button only; it has no shortcut of
  its own.
- **A narrow Mac window** (under 700 pt, `macNarrow480`): the processes chip shows only its
  count and the project chip drops its branch, so Send keeps its place (`docs/chat.md` §4).
- The slash and `@` menus follow the arrow keys, Tab and Escape. The slash menu's key hints
  (Move, Choose, Complete · esc Close) show on the Mac, and on iPhone and iPad while a hardware
  keyboard is connected (`GCKeyboard.coalesced`, `HardwareKeyboard`), on any display: the iPhone
  Duo's outer and inner displays alike, never chosen by the device. With the on-screen keyboard
  they are gone. VoiceOver skips the key line. A group chat's `@` menu has no key hints.
- **Paste** (⌘V, Edit ▸ Paste, the field's edit menu): files copied in the Finder or the Files
  app attach as files (pictures among them as pictures); a copied picture attaches as a picture,
  even with its address alongside it (a browser's Copy Image); text goes into the field (pasted
  `@handle`s and `@file:` paths become pills), and wins over a picture of itself (Pages, Numbers).
  `PastePlan` decides. A chat that can't send pictures says so instead. Pastes always land in the
  chat on screen: the field outlives a switch to another chat.
- **Drag and drop:** images dropped on the chat attach on every platform, where the chat can send
  pictures (elsewhere the drop is refused). Not built yet: dropping other files.
- **Input methods** (Pinyin, Kana, Korean, the accent popup): the word being composed sits in
  the field as marked text until it's chosen. The composer never writes the draft over it, so a
  reply streaming in or a chat list update leaves the word and the caret where they are. The
  Mac reports the field changed only when the word is chosen, so the draft catches up then (or
  when it's cancelled); the iPhone and iPad report each letter. A draft changed from elsewhere
  while a word is composed (sent, cleared, a reference inserted) goes into the field once the
  word is chosen or cancelled, unless the field already shows it. `ComposerFieldSync` decides.

## 6. Acceptance checks

- The trailing button follows the table in §1 in every state.
- Dictated text can be edited before sending, and Cancel restores the field.
- A follow-up sent with each mode reaches Hermes as [follow-ups.md](follow-ups.md) §1 says.
- Talk turns appear in the transcript like typed ones, marked Spoken.
- Denied microphone permission never leaves the person stuck: Type Instead and End both work.
- Nothing typed or attached is lost when a send fails: it is back in the field.
- With Pinyin, while a reply streams: type 你好世界, put the caret after 你好 and compose "dajia".
  The letters stay marked and the caret stays put; choosing 大家 gives 你好大家世界 with the caret
  after 大家, on the Mac, iPhone and iPad (`-HERMES_IME`, [development.md](development.md)).
- A PDF and another file attach from Files and send; Hermes receives both, and a file it refuses
  comes back with the reason in plain words (the mock's "refuseupload" and "toolarge" names).
- After `POST /api/mock/close-sessions`, a PDF and another file still send; on a mock started with
  its default `--hermes-version 0.21.6`, a file over 12 MB comes back with the update-Hermes reason
  and the socket stays up.
- Light, dark and Increase Contrast match the design.
- With the keyboard up on the smallest iPhone, typing "/" opens a menu that ends below the top bar
  and scrolls; the same on iPad, the Mac and in a group chat's "@" menu.
- At the largest text size on the largest iPhone, in a new chat and a project chat, with the
  keyboard up and down, +, Dictate and Talk or Send are on screen, the project chip truncates,
  and a long press on a chip shows it large.

## 7. Setup

Dictation and voice messages need the microphone ([setup.md](setup.md) §4.15); the camera button
needs the camera. Talk's setup is [voice.md](voice.md) §6.1.

## 8. Sharing into Hermes

On iPhone and iPad, the `HermesShare` Share Extension puts Hermes in the system share sheet for
links, text, photos, PDFs and other files; on the Mac, `HermesMacShare` puts it in the Share menu
(§8.6). Code: `Share/` (the sheet, shared by both), `HermesPush`'s `ShareCatalog`, `ShareStore`,
`ShareLink` and `ShareMessageComposer` (shared with the extensions), and
`App/Model/ShareInbox.swift` (the app's side). The design is the Share Sheet board.

### 8.1 What the sheet shows

- **Send to Hermes.** A sheet titled "Send to Hermes", ✕ at the leading edge. Sharing shows what
  came in: a link card (the globe, the page's title and host; nothing loads from the page), a text
  card (four lines of plain text and "Text · N words"), a photo strip (up to four thumbnails and
  "+N") or file cards (glyph, name, kind and size, "Too large" on one over the limit). To is the
  destination strip (§8.2); Note is an optional note, "Add a note".
- **Open in Hermes, never send.** The bottom bar's line says "Nothing is sent yet. You check it in
  Hermes, then tap Send." and the button is Open in Hermes. While items load the line waits
  ("Waiting for the photos to be ready.") and the cards show still skeleton tiles; after 0.5 s a
  "Preparing N photos" line with a spinner appears. Open in Hermes is off until something can go
  and a destination is picked, and the line says why.
- **Notices.** Something left out says so in a notice on the page: photos over the limit, files
  too large, contact cards, an item the other app didn't hand over.
- **Set Up.** With no gateway connected the sheet shows only "Connect Hermes first" and Open Hermes,
  which opens `<scheme>://setup` (`ShareSetupLink`): Settings when Hermes has a gateway, otherwise
  its own pairing. Nothing is staged.
- **Closing.** ✕ or a swipe down closes the sheet; nothing shared is kept.
- On iPad the sheet is a 600 × 720 pt form sheet. It follows light and dark, Increase Contrast and
  Dynamic Type; at accessibility sizes the strip becomes rows and the bar's line moves to the end of
  the page. Every card, face and row has a VoiceOver label.

### 8.2 Where it goes

- The app writes its Bots and recent chats to the App Group (`ShareInbox.syncCatalog`, saved as a
  `ShareCatalog`), so the sheet never connects to a gateway. Faces come from the App Group too:
  `PushCenter.renderFaces` draws them for every online gateway, push on or off.
- A gateway without Bot Mode is one Bot (`ShareDestination.Kind.gateway`), named after the gateway,
  shown with the Hermes mark in the sheet and initials in the people row: a share to it starts a new
  chat there ("Starts a new chat on Home.").
- A gateway with Bot Mode on also offers New chat (`Kind.newChat`): not a Bot, no face and no
  suggestion; a share to it starts a new chat there, as New Chat (⌘N) does.
- Each of its Bot teams (`Kind.room`) is a destination: text and links only (photos and files read
  "Text and links only"); a share opens the team with the text in its composer, or a new chat if
  the team was disbanded. Its row and tile show the team's picture, two member faces as in the
  inbox (`GroupAvatar`), which `PushCenter.renderRoomFaces` saves to `PushShared.roomFaceURL`
  whenever the faces it shows change; a team with no known member keeps the `person.3` glyph.
- **The strip** (`ShareCatalog.strip`): the chat the person tapped in the share sheet's
  suggestions (an `INSendMessageIntent`, matched by `<gateway>/<handle>` (§8.7) or the older
  `<installation>/<handle>`, then handle or session; a gateway the catalog knows never matches
  another gateway's Bot; a group intent (a team) is matched by its conversation id alone),
  then every Bot that can take what is shared, newest chat first, then the last recent chat, team
  or New chat picked here.
  More opens the picker.
- **The default** (`defaultDestination`): the suggestion, then the last Bot or chat picked here
  (`ShareStore.lastPickedDestinationID`), then the Bot with the newest chat, then the newest chat;
  a team only when suggested or picked last; New chat only when picked last or when nothing else
  can take it.
- **The picker** ("Send to"): Bots, then Group chats, then Chats (New chat on each Bot Mode
  gateway, then recent chats), searchable (case and accent insensitive).
  One that can't take what is shared stays in the list, dimmed, and says why ("Can’t read photos",
  "Can’t take files", "Text and links only"). A line under the strip says where it goes: "Goes to
  Ada’s Bot chat on Home.", "Starts a new chat with Ada on Home.", "Goes to Notes on Home.",
  "Starts a new chat on Home." (New chat) or "Goes to the Launch crew group chat on Home." (a
  team).
- When nothing can take what is shared, the To section says so ("No Bot or chat here can read
  photos", or files) and Open in Hermes stays off.

### 8.3 Limits and staging

- Photos are downscaled with `ImageIO` to 1600 px JPEG; one message takes at most 10 photos (the
  first 10 go). Each file is capped at 20 MB (`FileUpload.appLimit`); a larger one is refused on its
  card and never read into the extension's memory. Contact cards aren't taken.
- On Open in Hermes the extension writes the attachments and a manifest (`StagedShare`) into the App
  Group (`ShareStore`). The manifest is written last and atomically, so Hermes never reads a half
  written share. Attachment paths are resolved inside their own share's folder only.
- Staged shares older than 7 days are pruned, and so are folders a closed sheet left without a
  manifest once they are as old.

### 8.4 Hand-off

- The extension opens Hermes with `<scheme>://share?id=<uuid>` (`ShareLink`). The link carries only
  the id; other query items are ignored, and an unknown id does nothing.
- Hermes (`ShareInbox.deliver`, and `drainPending` at launch for shares iOS didn't hand over) opens
  the chosen Bot's chat or the chat, reads the attachments into memory, removes the staged share and
  puts the note, text, links, photos and files in the composer. It never sends: shared content is
  untrusted, so the person reads it and taps Send. Deliveries run one at a time, so two links never
  stage one share twice.

### 8.5 Keyboard and Shortcuts

- With a hardware keyboard, ⌘Return opens in Hermes; Return in the note makes a new line, and in
  the picker's search it picks the first match. Escape closes.
- The Shortcuts action Send to Bot (`SendToBotIntent`) opens the chosen Bot's chat, or the primary
  Bot's, with the message waiting in the composer. It never sends either.

### 8.6 The Mac Share menu

- **Same sheet.** The Mac Share extension (`Share/Mac/MacShareViewController.swift`) hosts the same
  `ShareSheetView`, `ShareSheetModel` and `ShareItemLoader` as iPhone and iPad, at 480 × 600 pt: what
  came in, To, Note, the bottom bar's line and Open in Hermes, Set Up and the notices, with the same
  words. `ShareSession` (`Share/ShareSession.swift`) runs a share on both platforms: loading,
  staging, the hand-off and discarding what a closed sheet leaves; the controllers only host it.
  A Mac share sheet has no navigation bar, so the title and ✕ are drawn at the top of the sheet.
  ✕ and Escape cancel; ⌘Return opens in Hermes.
- **What it takes.** Files from Finder (up to 10), images (up to 50 offered, 10 go), text, and a web
  page or link from Safari and other apps, as on iOS. Files are read through the security scope the
  Share menu grants; the extension is sandboxed with read-only access to what the person shared.
- **The App Group.** The Mac app isn't sandboxed and has no `HERMES_APP_GROUP`, so the extension and
  the app share the team-prefixed group `<team>.<app bundle id>` (`HERMES_SHARE_APP_GROUP`, named to
  both through the `HermesShareAppGroup` Info key). A non-sandboxed app's suite defaults aren't the
  extension's, so on the Mac `ShareStore` keeps the catalog (`catalog.json`) and the last pick
  (`last-picked.txt`) as files in the group's `Shares` folder, next to the staged shares.
- **Keeping it current.** The app writes the catalog each time it goes behind another app (resign
  active), which is when the person reaches for the Share menu in Finder or another app.
- **Hand-off.** On Open in Hermes the extension stages the share, then opens `<scheme>://share?id=`
  with `NSWorkspace`, which brings Hermes to the front. Hermes delivers it through
  `ShareInbox.deliver`, and drains anything left (`drainPending`) each time it becomes active.
- **Debug only for now.** Release builds neither embed the extension nor name the App Group: a
  release needs the extension's Developer ID profile and the group set up for Developer ID first.
  Until then a Release Mac app has no Share menu entry and keeps no catalog.
- **Team-signed builds only.** macOS shields a group container from a build signed without the
  group's team, so the app and the extension use the group only when their own signature carries
  that team (`ShareStore.canUseAppGroup`). An ad-hoc Debug build keeps no catalog and its sheet
  shows Set Up; `-HERMES_SHARE_DIRECTORY` covers the app side ([development.md](development.md)).
- **Faces.** The push layer has no App Group on the Mac, so a Bot shows the Hermes mark on its circle
  instead of its face.

### 8.7 Share suggestions

On iPhone and iPad, Bots the person messages show in the system share sheet's suggestions row, so a
share goes to a Bot in one tap. Code: `ShareSuggestions` (the app), `ShareSuggestionID` and
`ShareSuggestionLedger` (`HermesPush`).

- **What donates:** each message the person sends to a Bot donates one outgoing
  `INSendMessageIntent` naming that Bot: typed, voice, queued and held messages, steers and
  redirects (`ConversationModel.start`, `holdForNextTurn`, `steer`, `redirect`) and Reply… from a notification
  (`PushResponder.reply`). In a Bot Chat that's its Bot while it's on the roster (a hidden Bot
  donates nothing); on a gateway without Bot Mode, the gateway as its one Bot. Slash commands and
  the first-run kickoff don't donate, and gateway chats in Bot Mode aren't Bots. A Bot's reply
  notice (`NotificationService.communicate`) names the Bot the same way, so each Bot is one
  suggestion however it was donated. Each message the person sends to a team
  (`GroupChatModel.send`, `sendSpoken`, Reply… on a room notice) donates the team as an outgoing
  group conversation with its members, the team's name and its picture (§8.2), as
  `<gateway-uuid>/room/<id>`; a room notice names the team the same way, picture included, so
  each team is one suggestion. A card's button answer
  doesn't donate. Both record the Bot in `PushShared.shareSuggestions` (the App
  Group) before donating, so the app can delete what either donated.
- **What it carries:** the Bot's name, handle and face, and `<gateway-uuid>/<handle>`
  (`ShareSuggestionID`, the app's own id for the gateway) as its custom identifier, conversation
  and group. A message sent donates never what was written: its intent's content is empty. A
  reply notice carries the notice's text as before, since the notification shows it.
- **Removal:** `ShareInbox.syncCatalog` (each activation and push refresh) deletes the suggestions
  of gateways the app no longer has (unless its gateways couldn't be read), and on each gateway
  those of Bots it no longer offers. A Bot Mode roster counts only once its live list has arrived
  with any Bot, hidden ones included, so a reconnect deletes nothing and hiding the last shown Bot
  deletes its suggestion. A disbanded team's suggestion is deleted once the room list is read and
  holds fewer than 100 rooms; while it's unread, group chats are unavailable or the list is a full
  page of 100, every team donated on the gateway is kept. A suggestion naming a gateway that's gone
  picks no Bot in the sheet. Removing a gateway (`AppModel.removeBot`) deletes its suggestions at once. Deletions are
  by group; a Bot stays in the ledger until its deletion succeeds, so a failure is retried.
- **What iOS decides:** the row is ranked by iOS from these donations and the person's other
  apps; a Bot may not appear even after messages, and the row isn't in the Simulator. Check it on
  a device. Donations and deletions log under `co.caffeinatedcode.hermes`, category `share`.
