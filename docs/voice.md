# Voice and audio

Everything the app hears and says: dictation, voice messages, Listen (replies read aloud) and
Talk (calls with a Bot), and the one audio coordinator under them. The design is in the design
project (`docs/voice.md`, `blocks/audio.elyx`, `screens/iphone/talk.elyx`,
`voice-messages.elyx`, `voice-settings.elyx`, `screens/ipad/talk.elyx`, `screens/mac/talk.elyx`,
`flows/voice.elyx`). Section numbers here match it, so code can cite `docs/voice.md §n`. Live
captions, the live Transcript, Audio & Voice in a call, the call's transcript in the chat, the
scrubbing waveform, the Listen bar and the voice-reactive rings (§2, §3, §4.3a to §4.3e) have no
design file: their spec is the text here, with its component names, sizes and tokens.

Code: `App/Audio/` (the engine paths: `SpeechInput`, `SpokenPlayer`, `DeviceVoice`,
`HermesVoiceEngine`, `RealtimeTalk`, `RealtimeSocketTalk`, `GeminiLiveTalk`),
`Packages/HermesKit/Sources/HermesKit/Audio/` (`AudioCoordinator`, `AudioGraph`, `AudioPlatform`),
`Packages/HermesKit/Sources/HermesKit/Voice/` (live engines, wire protocol, delegation, approval
gate, turn-taking, spoken answers, which reply is read),
`Packages/HermesKit/Sources/HermesMarkdown/SpokenText.swift` (what a reply sounds like).

## 1. Principles

- Three gestures: tap the microphone to dictate, hold it to send a voice message, tap the
  waveform to Talk.
- Spoken is also written: every voice message has its transcript, every Talk turn is a normal
  message.
- Interrupt any time, with a word or a tap.
- Each Bot sounds like itself.
- Polite by default: nothing records unless you hold or tap; replies speak by themselves only
  when you spoke first and the audio is private.
- On the device first: transcription runs on the device.
- One look for sound: a waveform is rounded 3 pt bars with a 2 pt gap, `ink` for what was played
  or is live and `text-tertiary` for the rest, in a voice message, the recorder, the Listen bar and
  a call alike. Content sits on solid fills (`surface`, `sheet-cell`); only what floats over it
  (the Listen bar, the call pill, the iPad panel) is glass.
- Motion follows sound and stops when it means nothing: decorative motion (rings, the aura,
  sliding captions) stops with `pausesDecorativeMotion` (which includes Low Power Mode) and with
  Reduce Motion; what the person needs to see (a level while they record, the playhead) keeps
  drawing, without animating between values under Reduce Motion.

## 2. Voice messages

**Recording** (`recorder`, `recorderLock`, `recorderButton`, `recorderLocked`, `recorderReview`;
`App/Audio/VoiceRecorder.swift`, `App/Views/Composer/VoiceRecorderViews.swift`):

- Tap the microphone to dictate; hold it (0.28 s) to record. It grows to 76 pt and turns red under
  the finger, and the composer becomes the recorder: the red dot and the time, the live waveform,
  "‹ Slide to cancel", and the words above as they're heard (the newest lighter).
- Let go to send. Slide left past half the composer to cancel (a haptic as it goes). Slide up
  onto the lock to record hands-free; VoiceOver's "Record a voice message" action starts there.
- Locked: the transcript builds above; Delete, Pause and Send below. From 9:30 a line says it
  stops at 10:00, where it pauses into Review.
- Review: play back and scrub (a knob on the waveform), fix the transcript (it's what Hermes
  reads), keep recording (appended), Delete or Send.
- A hold under 0.6 s with no words isn't sent: "Hold to record" shows in the field for 2 s.
- A call, Siri or a phone call takes the microphone: the recording pauses into Review.
- A recording that can't start or can't be kept says what failed and why, never the system's
  words (`docs/errors.md` §9.3): who holds the microphone ("Can't record a voice message", "A call
  is using the microphone."), the device's audio, or no space. A recording that couldn't be kept
  stays in Review to try again.

**Capture:** the coordinator's recording role (with AirPods high-quality recording when Studio
quality is on). One input tap feeds the encoder (`VoiceFileWriter`: AAC mono, 24 kHz, 32 kbps,
`.m4a`, encoded off the audio thread), the waveform (levels every 50 ms) and `SpeechInput`.
Recording starts at once; the transcriber joins when its model is ready (prepared once, and
ahead of time when the model is already on the device). Each stretch between pauses is a file;
pausing joins them.

**Sending** (`ConversationModel.sendVoiceMessage`):

- The message text is the transcript. If the device heard no words, the message still shows at
  once as audio (playable, from the recording on this device), and the gateway transcribes it on
  the way (`POST /api/audio/transcribe`, over the gateway protocol only; `gatewayWords`), beside
  the upload. Hermes reads words, not the recording (`prompt.submit` takes text; an `@file:` of
  audio reaches the model as a binary file), so the prompt goes once the words are back, and
  they fill in under the waveform. Meanwhile the turn's live line says "Transcribing…" (the one
  moving thing; the bubble itself stays still) and VoiceOver reads "Your voice message, 0:07,
  transcribing". A long recording isn't "waiting": the 10 s that turn "Sending…" into "Waiting for
  <Mac>…" don't run while it's transcribed. A gateway that's away, restarting or too busy to answer
  (no answer, 429, 502–504) is asked again after a pause (`SendFailure.pause`) and the line says
  "Waiting for <Mac>…"; the message is kept on the device from the start of the transcription, so
  quitting the app meanwhile loses nothing (after a relaunch it's held at the top of Up Next, with
  its recording, for Send). Stop gives it back, as before the prompt leaves.
- When the gateway heard no words (`""`) or couldn't transcribe it (a 400 such as "No STT provider
  available. …", or a provider's 500), the message goes with the recording alone, as Hermes can
  still reach the file, and the bubble says why under the waveform: "No words were heard in it."
  or "Couldn't transcribe it." with the first sentence of Hermes's reason (`VoiceTranscription`).
  A voice message stored without words, from before a relaunch or another device, says "No
  transcript." On the API server (no upload) a recording without words isn't sent: "No words were
  heard in it, and this chat can only send words."
- Over the gateway protocol the recording goes with it: `file.attach` as `voice-<uuid>.m4a`, an
  `@file:` line after the transcript. Hermes keeps it in the profile's `attachments/` and gives an
  absolute path, which `/api/files/stream` serves to every device. On the API server (no upload)
  it's the transcript alone.
- While Hermes works it waits in Up Next, like any message with a file (a recording can't steer);
  the tray calls it "Voice message" until it has words, which it gets when it goes.
- The recording is kept on this device under its message name (Caches/VoiceMessages), so the
  sender's bubble never downloads it.

**The bubble** (`voiceMessage`, `VoiceMessageBubble`): a user message carrying a `voice-<uuid>.m4a`
reference (`UserEntry.voicePath`; it's not a file chip). Play/Pause, the waveform (played bars
ink), the length (the position while it plays) and the speed (pitch kept); the transcript under
it, 3 lines then More. The length and speed share a column as wide as the longest speed's button at
every text size, so every speed shows whole and the waveform and bubble stay put when the speed
changes; the button keeps its own width, left-aligned, and grows taller with the text. The speed is
one value for every clip and Listen, Settings → Voice & Audio → Speed (§6): a tap steps 1× → 1.25× →
1.5× → 1.75× → 2× → 1×, changes a clip that's playing at once, and saves the new speed as the
default. A speed changed in Settings shows on the button and reaches a clip that's playing straight
away (`ListenSpeed`, `ListenSpeedSetting`). Tap the waveform to jump; while it's loaded, drag
sideways to scrub (on iPhone and iPad a UIKit pan that begins only sideways, `SidewaysSwipe`, so a
vertical drag on it still scrolls the chat). Long press: Copy Transcript, Save Audio…, Share. Voice
messages from other devices are fetched as they come into view (`GET /api/files/stream?path=`, kept
in the same cache).
VoiceOver reads it as one element with Play/Pause, adjust (±5 s) and Speed.

**The recording waveform** (`recorder`, `recorderLocked`): one bar per 50 ms level, newest on the
right, `ink` while it records and `text-tertiary` while paused; it scrolls left as it grows and
keeps 28 pt of height (bars 4 to 28 pt, the quietest at 4). It's the person's own level, so it
keeps drawing in Low Power Mode; under Reduce Motion new bars appear without the scroll easing.
In Review it becomes the scrubbing waveform below, the whole recording fitted to its width.

**Scrubbing** (`voiceMessageScrubbing`, the bubble and Review alike): dragging along the waveform
shows a playhead under the finger, a 2 pt `ink` line 34 pt tall with rounded ends. The three bars
nearest it rise to 24, 22 and 18 pt (or their own height when taller; in proportion on the Bot's
20 pt strip), dropping back as it moves on, and the length reads the scrub position ("0:06") in
`text-primary` with tabular figures. A light haptic marks each whole second and a firmer one each
end; nothing plays while the finger is down, and letting go plays from there when it was playing. On
the Mac the pointer drags it the same way and the arrow keys move it 5 s while the bubble has focus.
In Review the knob gives way to the playhead while the finger is down. Reduce Motion keeps the bars
at their height and moves only the playhead; Increase Contrast draws the unplayed bars in
`text-secondary`.

**A Bot's audio** (`listenStrip`, `ListenStrip`): a reply's `MEDIA:<path>` line with an audio
extension (Hermes's list: ogg, opus, mp3, m2a, wav, m4a, flac) becomes a strip before the reply's
words, played from `/api/files/stream`. `[[audio_as_voice]]` (the `text_to_speech` tool) makes
every audio file in the message a voice message; other audio is titled with its file name.
Paths inside code blocks are examples and stay text; the same file twice plays once
(`AgentAudio.split`). Other `MEDIA:` lines become pictures and links ([chat.md](chat.md) §2).

**Playback** (`ClipPlayer`): one clip at a time, on the coordinator's playback role, through the
one engine (`AVAudioPlayerNode` → `AVAudioUnitTimePitch`). A call or the headphones coming out
pause it; an engine restart picks up where it was. A clip that can't load or play says why under
its waveform, with Try Again ("Couldn't load this voice message" and the gateway's cause, or a
damaged file; `docs/errors.md` §9.3).

**Replies in kind** (Settings → Voice & Audio → Voice replies: When I Speak, Always, Never;
`VoiceReplies`): each reply after a voice message, until the person writes again, opens with a
strip that reads it in the Bot's voice (Listen, §3). Its waveform is shaped from the words
(`SpeechShape`), as the audio is made on demand.

## 3. Listen (read aloud)

**What it reads** (`MarkdownDocument.spokenScript`, the one cleaner for every spoken path):

- prose, headings, list items and quotes, sentence by sentence (`NLTokenizer`);
- code blocks and tables are described ("I put the Swift code in the chat", "I put a table with
  4 rows in the chat"), or skipped (Code and tables: Skip);
- links read their words, never their address; bare URLs are dropped;
- images, HTML and rules are left out;
- widgets read as their own words (`SpokenWidgets`): each its `fallback_text` (a directive the
  store doesn't have yet, its `alt`), and a scheduled report (`stack`) as a brief: "Your Friday
  brief: Morning brief." (the weekday of its `as_of`, in its time zone), then each widget's words in
  order, a newer revision of a child when the store has one, never the stack's own text, which
  repeats them. Private widgets are read too (the person asked, and Now Playing shows only the chat
  and the Bot), but the mini player shows the chat's title instead of their sentences, which the app
  switcher would keep.

Each sentence knows its block and its place in that block's text, for highlighting.

**Starting it** (`ListenPlayer`, `App/Audio/ListenPlayer.swift`): the speaker in a reply's actions
row, Listen / Stop Listening in its menu, or the strip a reply to a voice message opens with
(`ReplyListenStrip`, replies in kind, §2). A routine's delivery (`RoutineDeliveryRow`) has the
speaker beside its time and Listen in its menu: Listen to the brief. One reply at a time; starting
another stops it.

**The voice:** the Bot's own, from the gateway (`WS /api/audio/speak-stream?profile=`, one sentence
a socket, `POST /api/audio/speak` when the provider can't stream), with `POST /api/audio/tts-lease
{lease: "app:listen"}` held while it reads. A stream that sends `fallback` goes to
`POST /api/audio/speak` for that sentence; audio sent before `start` is kept and played at the rate
`start` gives (24 kHz when none comes). Offline, without a gateway voice, or when a sentence fails
(an error frame, a stream that closes with no audio, or a timeout), the device's best voice for the
reply's language reads on (`DeviceVoice`).

**While it plays:**

- The sentence being read is ink in the reply and everything else is lighter
  (`MarkdownView(highlight:)`): the gateway gives no timings, so the app lights the sentence it
  fed. Paragraphs light the sentence; headings, lists and quotes light the whole block.
- The mini player (`miniPlayer`, `ListenMiniPlayer`) floats 12 pt above the composer in every chat
  while a reply is read, and rides up with it as it grows (more lines, attachments): the Bot's
  face, Listening/Paused and the sentence, Back 15 s, Play/Pause, the speed and Close. The speed
  is the one voice messages use (§2), so it starts at Settings → Voice & Audio → Speed. A tap
  changes the reply being read at once, from the word it's at, and saves the new speed as the
  default; paused, it stays paused and plays on at the new speed. A speed changed in Settings
  reaches the button and the reading the same way, without a relaunch.
- **The Listen bar** is the mini player's layout, the same on every device (`listenBar`): a glass
  capsule 62 pt tall, up to 382 pt wide on iPhone. On the left the Bot's 30 pt face; then two
  lines, who and what ("Hermes · Listening", "Hermes · Paused", caption1 semibold,
  `text-secondary`) and the sentence (subheadline, `text-primary`, one line, truncated at the
  end), with a 3 pt progress line under them (`control-fill` track, `ink` for what was read,
  counted in sentences of the reply, as the gateway gives no timings). Then the controls in one
  order everywhere: Back 15 s (`gobackward.15`), Play/Pause (34 pt `ink` circle, `on-ink` glyph),
  Ahead 15 s (`goforward.15`, 34 pt `control-fill` circle), the speed ("1.5×", footnote semibold,
  tabular) and Close (`xmark`). Every control is at least 44 pt to touch. On iPhone the one row
  leaves Ahead out: five controls would leave the sentence about ten letters. Ahead stays in Now
  Playing, on the Lock Screen and in the two-row bar at accessibility sizes.
- **Wide** (`listenBarWide`, iPad and Mac, 560 pt wide): the same, with "4 of 12" (sentences,
  caption1 semibold, `text-secondary`, tabular) beside the progress line. A click or drag on the
  line goes to that sentence. On the Mac, while the chat (not its field) has focus, Space plays
  and pauses and ⌘← and ⌘→ go back and ahead; in a field, a web page (an artifact, a preview,
  the browser) or a shared screen they keep their usual meaning, and other windows (Talk's
  included) keep theirs. Every control has a tooltip.
- **At accessibility sizes** the bar becomes two rows: the face, who and the sentence (two lines)
  on top, the five controls spread under it at their largest size; the progress line stays.
  VoiceOver reads the bar as "Listening to <Bot>" with the sentence as its value and Play/Pause,
  Back, Ahead, Speed and Close as its own elements. Increase Contrast adds a 1 pt `separator` edge
  (the theme has no glass stroke of its own) and draws the unread track in `text-tertiary`. Nothing
  in the bar animates while it reads; the progress line steps from sentence to sentence (without
  easing under Reduce Motion).
- Back 15 s goes to the sentence that was playing then; Ahead skips sentences worth about 15 s.
- Now Playing (`NowPlayingPublisher`): the chat's title, the Bot, its face as artwork, Play/Pause,
  Back/Ahead 15 s, Stop and the speed (the same five steps; a speed between them goes to the
  nearest). On 27 a NowPlaying `MediaSession` watches the player (`ListenMediaModel`); on 26
  `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`. The elapsed time is given at each change
  (start, pause, skip, speed) and the system runs it on.
- The session is `.playback` / `.spokenAudio` without mixing: Now Playing takes a session that
  doesn't mix, so other audio pauses while a reply is read, like a podcast. Headphones coming out,
  a call or Siri pause it.
- Replies in kind play by themselves only for the newest reply, just arrived, when the route is
  private (headphones); Raise to Listen (iPhone, while that strip shows) plays it to the receiver
  at the ear and pauses when the phone comes away.

## 4. Talk

A call with Hermes or a Bot (`talk.elyx`). Code: `App/Model/TalkCenter.swift` (the one call),
`TalkSession.swift` (its states and turns), `App/Audio/HermesVoiceEngine.swift`,
`RealtimeTalk.swift`, `RealtimeSocketTalk.swift`, `GeminiLiveTalk.swift`, `GraphAudioDevice.swift`,
`App/Views/Talk/`.

### 4.1 Two paths, one experience

| Path | When | How |
|---|---|---|
| **Live voice** (§4.1a) | The gateway profile's `voice.voice_chat_mode` picks a live engine (or `auto` with one ready), "Use Hermes Voice on this device" is off, and `GET /api/audio/voice-live/status` reports an available engine | Direct audio to one of four official Hermes live voice engines: GPT-Live over WebRTC (`RealtimeTalk`), or Grok Voice, Gemini Live and ElevenLabs over vendor WebSockets (`RealtimeSocketTalk`, `GeminiLiveTalk`). `POST /api/audio/voice-live/session` returns the SDP answer or a short-lived vendor token (keys stay on the gateway). `history` carries the recent chat (24 messages, 6000 characters, each cut to 1200). Tasks hand off to Hermes through `ask_hermes`, `steer_hermes` and `cancel_hermes` (or GPT-Live's `session.delegation.created`), progress returns as silent notes, and finished replies read back verbatim (`RealtimeChunks` cuts long pieces without losing a word). A newer request stops or steers the turn still running. |
| **Hermes Voice** (`chained`) | Mode is `chained`, "Use Hermes Voice on this device" is on, or no live engine can start | On-device transcription and endpointing (§4.2). Each turn is `prompt.submit {text, voice_turn: true, surface: "voice-live", voice_context, interrupted?}`. The reply is read as it streams in the Bot's voice: one `WS /api/audio/speak-stream?profile=<bot>` per sentence (`{text, done}` in; `start {sample_rate}`, int16 PCM and `end` back; `fallback` → `POST /api/audio/speak`), played through the call's engine. `POST /api/audio/tts-lease {lease: "app:talk"}` keeps the voice warm for the call. |

- The header names the running engine ("Listening · 2:14 · GPT-Live", "Grok Voice", "Gemini Live",
  "ElevenLabs", or "Hermes Voice").
- The first call on each live engine and credential shows a privacy disclosure naming the vendor
  and billing source (`LiveVoiceStartNotice`), marked seen only once displayed on a Talk surface.
- If a live engine can't start (or Auto has no ready engine left), the call carries on as Hermes
  Voice with a dismissible notice naming Hermes's reason and its fix (§4.1a).
- Without Bot Mode there's no gateway voice or live voice: the device's voice reads, and turns go
  as normal messages.
- `voice_context` is the spoken exchange so far, "User: …" / "Voice assistant: …", newest 6000
  characters (`VoiceTurn`).

### 4.1a Live voice (official engines)

Designed in `screens/iphone/talk.elyx` (second row), `talk-live-ax5.elyx`, and the live frames in
`screens/ipad/talk.elyx` and `screens/mac/talk.elyx`. Hermes Agent 1.0+ runs a live call with one
of four official engines (`VoiceLiveEngine`), straight from the app to the vendor while Hermes
remains the brain for delegated work:

- **GPT-Live** (`RealtimeTalk`, WebRTC via `stasel/WebRTC`): sends the SDP offer with the
  `oai-events` data channel to `POST /api/audio/voice-live/session {sdp, history}` and applies the
  SDP answer. Supports the standard `live` wire dialect and ChatGPT sign-in's `frameless_bidi`
  (`VoiceLiveWire`: maps `delegation.created` ↔ `session.delegation.created`,
  `input_transcript.added` / `output_transcript.added`, and UTF-8-chunked `session.context.append`
  and `delegation.context.append`). On hang-up, calls `POST /api/audio/voice-live/release` with
  `release_id` when present (Nous credits; outcomes `confirmed`, `handed_off`, `unconfirmed`,
  `unknown`).
- **Grok Voice** (`RealtimeSocketTalk`): opens `wss://api.x.ai` with subprotocol
  `xai-client-secret.<token>`, sends `session_update` first, and streams 16 kHz PCM16 audio through
  `LiveSocketAudioIO` on the shared `AudioGraph` (`AudioRole.liveSocket`, with voice processing).
- **ElevenLabs** (`RealtimeSocketTalk`): opens `wss://api.elevenlabs.io` with subprotocols
  `realtime` and `openai-insecure-api-key.<token>`, streams 24 kHz PCM16 through
  `LiveSocketAudioIO`, sends an empty audio keep-alive every 45 s so idle sockets stay open, and
  enforces ElevenLabs' 10-minute `session_limit`. Auto never picks ElevenLabs.
- **Gemini Live** (`GeminiLiveTalk`): opens `wss://generativelanguage.googleapis.com`
  (`BidiGenerateContentConstrained`, `?access_token=<token>`), sends `{setup: ...}` first, captures
  16 kHz PCM16 and plays 24 kHz PCM16 through `LiveSocketAudioIO`, uses `scheduling: "SILENT"` tool
  responses and `[Task result]` / `[Task status]` turns, auto-reconnects on `goAway` or drop using
  `resume_handle` (up to 4 attempts showing `talkReconnecting`), and falls back on startup quota
  errors (first `no_search: true`, then `gemini-2.5-flash-native-audio-latest`).

**Selection, pre-warming and legacy compatibility:**

- Which engine runs comes from the profile's server-backed `voice.voice_chat_mode` (`auto`,
  `chained`, `gpt-live`, `grok-live`, `gemini-live`, `elevenlabs-live`) and each engine's
  `voice.<engine>.auth` (`auto`, `subscription`, `api_key`, `nous`), stored via `PUT /api/config`
  (Hermes's `config.set` only accepts `voice.voice_chat_mode` and refuses all other `voice.*` keys
  with 4001 `invalid_params`). Auto tries ready engines in order: GPT-Live, Grok Voice, Gemini Live (never
  ElevenLabs). Only "Use Hermes Voice on this device" (`TalkPreferences.useHermesVoiceOnThisDevice`)
  stays local to this device (§6.2).
- Readiness comes from `GET /api/audio/voice-live/status` (`engines.<engine>`). While the
  microphone and audio session spin up for a known socket engine, `LiveVoiceGrantStore` pre-warms
  its token grant in memory and discards it on end or failure.
- **Legacy v1.0.2 gateways** (Hermes 0.21.6–1.0.2, whose status omits `engines`): the app builds
  the GPT-Live row from the top-level `mode`/`available`/`reason`/`model`/`voice` fields, sends the
  plain `{sdp, history}` session body, keeps GPT-Live key-only (no provider sign-in or Runs On
  picker), and skips `/api/audio/voice-live/release`.
- **Host and token safety:** `VoiceLiveHosts` allows only each engine's `wss://` vendor host (and
  `ws://`/`wss://` on `127.0.0.1`/`localhost` in Debug builds against a local mock). Tokens stay in
  memory as `VoiceLiveToken` (printing and reflecting as `<redacted>`).

**Delegation, greeting, approvals and call end:**

- **Greeting:** when a session answer carries `greeting`, the engine speaks it once when the
  channel or socket opens.
- **Delegation (`VoiceLiveDelegation`, `LiveDelegationBridge`):** `ask_hermes`, `steer_hermes` and
  `cancel_hermes` (plus GPT-Live's `session.delegation.created`) submit, steer or cancel chat turns
  on Hermes, carrying `voice_aside` when a turn is running. Progress reaches the voice only as
  silent `<system>` notes (at most every 12 s); finished replies speak back verbatim, cut past 90
  words to roughly 60 words plus "The full answer is in the chat.".
- **Spoken approvals vs flagged cards (`LiveApprovalGate`):** a plain approval whose full
  `VisibleText`-decoded command fits unobstructed, unclipped and without scrolling (up to 1,200
  characters) in the foreground on a transport with verifiable speech-onset correlation (GPT-Live,
  Grok Voice, ElevenLabs) is read out and accepts a spoken yes or no after a 2.0 s reading delay
  from fresh user speech only (never from model tool arguments or after hang-up). Gemini Live does
  not emit verifiable speech-onset events (`supportsVerifiedSpokenAnswers == false`), so its
  approvals and clarifications stay tap-only on the card. Flagged (`smart_denied`) commands are
  never answered by voice on any engine: the card shows "Flagged: answer on the card".

| State | What shows | Design |
|---|---|---|
| Engine | The header's meta line names the engine: "Listening · 2:14 · GPT-Live" (Grok Voice, Gemini Live, ElevenLabs, Hermes Voice) | `talkLiveEngine` |
| Billing moved | A start answer with `auth_fallback` shows one notice under the header: "Your ChatGPT voice allowance is used up, so this GPT-Live call runs on your OpenAI API key (billed per minute)."; on Nous credits it says "billed per second". ✕ hides it for the call | `talkLiveFallback`, `liveNotice`, `liveNoticeNous` |
| Auto moved on | "GPT-Live didn't start with your OpenAI account, so Auto is using Grok Voice for this call.", with Open Keys (first-use vendor disclosure included when unseen) | `talkAutoMovedOn`, `liveNoticeMovedOn` |
| Live unavailable | The call runs on Hermes Voice and says why, with Hermes's reason: "Live voice isn't available: no realtime voice credential (OpenAI, xAI or Gemini). Using Hermes Voice instead.", with Set Up Live Voice (Voice & Audio) | `talkLiveUnavailable`, `liveNoticeUnavailable` |
| Key rejected | A 502 `api_key_rejected` at start: Hermes's sentence plus "Using Hermes Voice for this call.", with Replace Key (the key named in `detail.key`) | `talkLiveKeyRejected`, `liveNoticeKeyRejected` |
| Microphone missing | The service connected but the microphone didn't come (§7), so the notice names the microphone, not the service: "The microphone isn't available. “AirPods” reports 0 Hz, 0 channels (hardware: 48000 Hz, 1 channel). Using Hermes Voice instead.", with no button but ✕. If the microphone stays away for Hermes Voice too, Talk stops and says so | `liveNotice` |
| Needs your OK, spoken | A plain approval whose whole command shows (`VisibleText`, unobstructed, non-overflowing) is read out and takes a spoken yes or no, or a tap: "Say yes or no" under the question | `talkLiveApproval`, `liveAnswerHint` |
| Needs your OK, flagged | A `smart_denied` command is never answered by voice: the flagged card and "Flagged: answer on the card" | `talkLiveApprovalFlagged`, `liveAnswerHintFlagged` |
| Ended by the call | Lost connection, closed by the service, ElevenLabs' 10-minute limit, or a microphone that went away and didn't come back (`VoiceLiveCall.EndReason`): the summary card says why ("The live voice session lost its connection."), with the length and engine ("3 min 08 s · GPT-Live"), and Call Again. Talk Again stays for calls the person ended | `talkEndedReason`, `callSummaryEnded` |
| Reconnecting | Gemini Live resuming its session (up to 4 attempts): the face without rings, the spinner (after 0.5 s) and "Reconnecting to Gemini Live · 4:31", "The call picks up where it left off." | `talkReconnecting` |

- Notices are solid `surface` cards, never glass, under the header on iPhone and under the name in
  the iPad and Mac panels (`ipadTalkLiveFallback`, `macTalkLiveFallback`). The glyph is amber
  `caution`, as billing and fallbacks are degraded, not needs-you; the action is `ink`.
- On iPad and Mac the approval card docks above the composer beside the panel, and the panel shows
  the question and the hint (`ipadTalkLiveApproval`, `macTalkLiveApproval`); reconnecting is
  `ipadTalkReconnecting` and `macTalkReconnecting`. The ended summary lands in the chat there, as
  `callSummaryEnded`, with no frame of its own.
- At the largest text sizes (`talkLiveUnavailableAx5`, `talkLiveApprovalAx5`) the header keeps its
  size, the notice's button takes the whole width and the controls drop their labels (§4.5). On
  iPad at AX5 the panel grows to 420 pt and scrolls inside, the face shrinks and the hints wrap
  (`ipadTalkPanelLiveFallbackAx5`, `ipadTalkPanelLiveApprovalAx5`, `ipadTalkPanelReconnectingAx5`
  in `screens/ipad/talk-live-ax5.elyx`). On the Mac's largest size the words wrap inside the panel,
  which keeps its width (`macTalkLiveFallbackLargest`, `macTalkLiveApprovalLargest`,
  `macTalkReconnectingLargest` in `screens/mac/talk-live-largest.elyx`).

### 4.1b What a call writes down

A live voice answers small talk and quick questions itself. Only what it hands to Hermes reaches
the chat, so the call keeps its own record of every spoken word (`LiveVoiceCallTranscript`, in
HermesKit). `TalkSession` owns one for the whole call, across reconnects and engine changes. The
captions (§4.3a), the live Transcript (§4.3b) and the call's card (§4.3d) all read it.

It authorizes nothing. Spoken approvals and answers go through `LiveApprovalGate` and the turn
coordinators alone, which drop words that come late or can't be tied to the start of an answer.
Dropping them is right there and wrong in a transcript, so the two hear the same events separately
and neither reads the other.

| Engine | Your words | The voice's words | Cut off |
|---|---|---|---|
| GPT-Live | Deltas with their place in the audio; a repeated stretch counts once | Deltas | Kept whole: WebRTC plays the audio, so the app doesn't know how much was heard |
| Grok Voice | Guesses at the whole utterance (`input_audio_transcription.updated`), each replacing the last, then the final words | Deltas, then the whole reply | Ends at the last whole word heard |
| ElevenLabs | Deltas, then the final words | Deltas, then the whole reply | Ends at the last whole word heard |
| Gemini Live | Deltas | Deltas | Ends at the last whole word heard |
| Hermes Voice | Already messages in the chat. Answers to a card, "stop" and a goodbye, which never get there, are kept here, and so are words still being heard as the call ends | Replies are already in the chat; what the call itself asks is kept here | As the chat has it |

- **Late words are kept.** Words that arrive after the voice has started to answer still join the
  utterance they belong to, by its item. Words without an item join it for 3 s.
- **Nothing shows twice.** An utterance Hermes takes as a request is a message in the chat, so its
  spoken line goes. A reply the voice reads out for Hermes is in the chat too, and is recognized
  by its words.
- **A request can come before its words.** Hermes may have it before the engine has written it down.
  The small talk before it stays a line, and the request's own words, when they arrive in the next
  5 s, don't become one. When the app can't tell whether words belong to a request, it keeps them:
  a line shown twice is better than one lost.
- **In the order it was said.** With Hermes Voice an answer to a card is written down before the
  next question the call asks. When something was said while a turn worked (the questions it asked,
  small talk), the turn's steps stay where the work began and its words come after what was said.
- **"Mm-hm" isn't a line.** Up to three words of nodding along, said over the voice, are left out,
  unless the voice had just asked something.
- **A reply you talk over** ends in "…" after the last whole word you heard. One the service itself
  stops early keeps the words it had said, as they came.
- **Only the call's own lines.** A routine, another Bot or automation can write into the chat while
  you talk. That message isn't yours and its reply isn't read out, so neither is in the call's
  transcript or its summary. Both stay in the chat, outside the call's card (§4.3d).
- **Hanging up loses nothing.** The end of a call, a reconnect and a change of engine all keep the
  lines still being said.

Grok's guesses are for reading only. An approval waits for the final words, as before.

### 4.2 The audio graph (Hermes Voice)

- One engine for the whole call, with voice processing on the input (echo cancellation, noise
  suppression, gain control). The reply plays on a player node in the same engine, so the echo
  canceller hears it and removes it. There is no text-level echo filter.
- On iPhone and iPad GPT-Live uses the same engine: a custom WebRTC audio device
  (`GraphAudioDevice`) feeds the microphone's tap to WebRTC as 48 kHz 16-bit PCM and renders its
  playout in a source node. WebRTC's Mac SDK has no custom audio device, so on the Mac GPT-Live
  uses WebRTC's own Core Audio module and echo canceller, and its levels come from WebRTC's
  statistics.
- Grok Voice, Gemini Live and ElevenLabs run on both iOS and macOS through `LiveSocketAudioIO` on
  the shared `AudioGraph` under `AudioRole.liveSocket` (with hardware/OS voice processing enabled,
  so echo cancellation hears the playout). Capture resampling, mute gating and PCM16 chunking run
  inside one `Mutex` on the audio thread (`LivePCMChunkBuffer`) with live RMS levels driving
  `BotFace(voiceLevel:)` and the listening rings.
- Kept alive between turns: the coordinator's Talk role is held from start to end, and one
  `SpeechAnalyzer` (a `SpeechTranscriber` where the device has it, else a `DictationTranscriber`)
  runs throughout. `SpeechInput.endTurn()` settles a turn's words without stopping it. Bot names
  are contextual strings.
- **Transcribe on: The gateway** (`GatewayTranscriber`): the words come from the gateway's own
  provider as you speak (`WS /api/audio/transcribe-stream`). The device still hears voice activity
  and decides when a turn ends: Hermes takes one socket per utterance and never ends one itself.
  When the person's near voice starts (`TalkEars`, so a TV never streams to a paid provider) the
  socket opens with `{"sample_rate": 16000}`, then the turn streams as 16 kHz int16 mono from half a
  second before it started; `partial` carries everything heard so far, and the turn's end sends
  `{"eos": true}` and waits up to 10 s for `final`. A near voice that lowers the Bot mid-reply opens
  a turn too (`OverBotTurn`), so the gateway's "stop" stops the reply as the device's does; while
  the Bot speaks the audio passes through the same `NearGate` as the device's transcriber, and a
  turn the Bot comes back up from (a cough, no words) or that has no words when the Bot finishes is
  dropped, its socket closed. A turn the socket lost (Hermes reports provider failures only after
  `eos`) goes whole to `POST /api/audio/transcribe`, as Hermes Desktop does. "No live STT for the
  configured provider", or two turns in a row the gateway couldn't transcribe, switch the rest of
  the call to the device's transcriber, and the call says why. A call checks voice-config's
  `stt.streaming` before it starts, so a gateway that can't never gets the audio. Only OpenAI, xAI
  and ElevenLabs stream in Hermes, all paid; voice messages and dictation always transcribe on the
  device.
- **What Talk hears** (`TalkEars`, in HermesKit): every 20 ms level of the echo-cancelled input
  (`SpeechInput` `.frames`, dBFS), the words with their times, and the Bot's own output level.
  Nothing is polled: the frames are the clock.
  - **Near** is the person, not the room: louder than the noise floor (`VoiceActivityDetector`'s
    adaptive floor), than the room's loudest moments (the `ceiling`: the 90th percentile of the
    last ten seconds that weren't the person, each the middle of 100 ms, so a TV, music or people
    across the room count and key clicks don't), and no more than 12 dB under the person's own
    turns (learned from each turn sent: up quickly, down slowly). Sound that follows the Bot's own
    level, as the room returns it, isn't near, and neither is its echo still dying away for half a
    second after it goes quiet: the transcriber hands over the Bot's last words a moment late, and
    without that they became your turn on the loudspeaker. A turn's words count only where they
    rose above the echo.
  - **The gate** (`NearGate`): while the Bot speaks, the transcriber hears only near sound
    (everything else 40 dB down, with 100 ms of lookahead so a word's soft start passes, open for
    250 ms after). A transcriber hearing the Bot's echo or a TV takes it for one long utterance and
    reports a word said over it seconds late; heard alone, "stop" comes back in about 0.35 s.
- **Realtime hears only the person while it speaks** (iPhone and iPad): GPT-Live's barge-in is
  its own, with no noise settings, and takes any voice for the person. So while its audio was
  loud in the last 0.4 s, what `GraphAudioDevice` sends it goes through a `NearGate` (50 ms of
  lookahead, `NearGate.realtimeLookahead`), with the threshold from `TalkEars` fed the microphone's
  levels in `RealtimeTalk`: a TV or people across the room arrive 40 dB down, the person's voice
  whole. The ears learn the person's level from turns GPT-Live transcribed, and a voice heard just
  before it answered is never the room's (`botAnswered`: its transcript can come later). A loud
  room offers Voice Isolation as with Hermes Voice. On the Mac WebRTC owns the microphone, so
  there's only mute. Checked without OpenAI with `-HERMES_REALTIME_LOOPBACK` (development.md).
- **Barge-in**: a near voice for 100 ms (steady: five of the last six frames, outside the first
  300 ms of each stretch of the Bot's speech) lowers the Bot to 20% within 60 ms, so it yields as
  you start. It stops (an 80 ms fade) only on the person's words: a stop phrase ("stop", "wait",
  "hold on", "one sec"…) with 100 ms of near voice, or two words that aren't backchannels ("mm-hm",
  "yeah", "okay"), hums or the Bot's own (its echo: the words of the last 6 sentences it read in
  this reply, since the echo of a sentence can arrive while a later one plays), with 250 ms of near
  voice (400 ms when the words are still being heard, untimed; 600 ms once the whole reply is
  written and only its voice is still to come). A sent turn clears what the Bot said. Words
  quieter than near, less sure than 0.3, or still being heard from before the person's voice
  began don't count. Without words within 0.9 s of the
  voice stopping (2.5 s at most) the Bot comes back up; a room that keeps doing that has to be
  6 dB louder each time (up to 12) for 30 s. When it was reading the reply, stopping it also stops
  the turn if it's still running (`session.interrupt`); the next turn carries `interrupted: true`.
  A tap does the same. Talking over an ask (an approval, a question, a step note) stops only the
  ask. A lone "stop" is never sent to Hermes as a message. Words heard over the Bot that didn't
  stop it are dropped, and so are words heard while Hermes worked that were nobody's turn.
- **A loud room**: when the room's loudest moments come within 6 dB of the person's level (a TV or
  music right by the phone), no level tells them apart, so talking over the Bot may not stop it.
  The call says so ("It's loud here. Tap to interrupt." while it speaks) and offers Use Voice
  Isolation, which opens the system's Mic Mode (`AVCaptureDevice.showSystemUserInterface`; apps
  can't choose the mode). It goes once the room is 9 dB under the person again. Known after the
  first turn, logged ("loud room: ceiling -26 dB, person -24 dB").
- **Endpointing** (`Endpointer`, fed by `TalkEars`): a turn ends after a silence of Short 0.6 s /
  Normal 0.9 s / Long 1.4 s since the person's last near voice or words (when the words were said,
  not when they arrived), 0.4 s longer when the last word sounds unfinished ("and", "so", "um"). A
  turn's voice asks less than barge-in (`turnThreshold`: never more than 6 dB under the person's
  level), so a person in a loud room is still heard. Noise never holds a turn open: once the words
  stop for the pause plus 0.6 s it ends, whatever the room sounds like. Noise never makes one:
  words that were never near are dropped after 1.2 s.
- Every decision is logged with what it was decided on, never the words (category `talk`):
  `duck: near voice, level -23 dB, near -35 dB, floor -52 dB, person -23 dB, voice 120 ms`.
- **Mute**: `AVAudioApplication.setInputMuted`, so the AirPods stem mutes and unmutes too, and a
  mute from there is the call's mute (a lowered Bot comes back up, Realtime is muted too). Mute
  never stops the Bot. Talking while muted shows "You're muted"
  (`setMutedSpeechActivityEventListener`). A transcriber that fails while muted still says so.
- **Word times** (`AnalyzerClock`): the transcriber's timeline is the audio it was fed, so after a
  gap in the microphone (a phone call, the engine restarting for AirPods) each stretch keeps its
  own origin; otherwise the person's words would land in the past and count as the room's.
- **The face** moves with the real output level: RMS per 1/30 s of the audio being played,
  looked up by play time, into `BotFace(voiceLevel:)`. The same level is what `TalkEars` tells the
  Bot's echo by. A player that runs out (the reply still coming, the person's turn) keeps its
  clock going, so the silence goes on the level's timeline too (`AudioPlayerChain`); otherwise,
  after the first pause in a call, the level read as nothing, the Bot's echo on the loudspeaker
  counted as the person, and its own words came back as their turns. While listening, the rings
  follow the input level.
- **The player keeps going** (`SpokenPlayer`, `SpokenFetch`): each sentence must bring its first
  audio within 8 s (0.12 s a character for long ones, 30 s at most) and the next buffer within
  8 s. A stream that sends `fallback` uses `POST /api/audio/speak` for that sentence; a sentence
  that times out, brings no audio or fails (an error frame, a closed stream or a bad response)
  hands over to the device's voice, which reads the rest of the call; once it reads, a sentence it
  fails is skipped, never tried twice. The device's voice never waits for its best voice to be found
  (the list of voices can take seconds): the default voice reads until it is. One with nothing to
  say (no letters or digits) is skipped. A sentence the player can't play (it was detached,
  `AudioGraphError.playerGone`) is skipped, so the queue never waits on it, and reading goes on
  with the next. When the engine restarts (a route or
  configuration change) it restarts with any player, source or tap still attached and logs what
  failed; the sentence being read starts again, ahead of anything queued meanwhile. A microphone
  that isn't ready then is waited for (§7); if it doesn't come back, Talk stops and says which
  microphone it was, and Try Again starts the engine from nothing. Sentences
  that arrive from the moment a barge-in stops the Bot until its fade is done wait and are read
  after it (`SpokenHold`).
- **Sounds** (`HermesVoiceEngine.cue`): a soft rise on start and after a phone call, a tick when
  a turn is sent, a fall on end. Off with Sounds and haptics off.
- **The working sound** (`WorkingCue` in HermesKit decides, `TalkWorkingSound` plays): while
  Hermes works on a turn (Working, §4.3), with either engine (not Realtime on the Mac, below),
  a soft low pulse every 2.8 s once
  it has worked for 2 s, so a quick answer stays silent and a long one doesn't sound like a
  dropped call. A new tool step gives a lighter tick instead, never within 0.8 s of the last
  sound. It stops at once, and its wait starts again, when the Bot speaks, the person speaks or
  the call is muted, and ends with the turn, the call or the setting (Working sound, and Sounds
  and haptics). It is made in code, about 5% of full volume, and plays on its own player in the
  call's engine, so the echo canceller hears it; `TalkEars` skips the microphone's frames while
  it sounds and for 0.15 s after, as it does a muted microphone, so it never makes a turn, a
  barge-in or a stop. On the Mac, Realtime runs on WebRTC's own audio (§4.1), whose echo
  canceller never hears the call's engine, so GPT-Live would take the pulse for the person:
  there the call stays quiet while Hermes works, and the footer says so.
- From the end of speech to the first audio, and from the call starting to Listening, are logged
  (category `talk`) and shown with `-HERMES_TALK_LATENCY YES`. The call takes the microphone while
  it asks whether Realtime runs, and doesn't wait for the voice's warm-up lease.

### 4.3 What happens in a call

| State | What shows | Design |
|---|---|---|
| Connecting | The face; "Downloading speech model · 40%" while the model downloads | |
| Listening | Rings in the Bot's colour; the words as heard, the last ones lighter until settled; "Pause when you're done" | `talkListening` |
| Working | The face works; the plan step or status line, lighter; the running step in a chip ("df -h /volume1 · 3 s"); a step longer than 4 s gets a short spoken note once ("Running a command."). Speaking now steers (`session.steer`), the same as a typed steer: a steer the turn can't take goes first in Up Next, its row saying why, and a chat something else holds makes it wait its turn there ([follow-ups.md](follow-ups.md) §2, §4) | `talkWorking` |
| Speaking | The sentence being said in ink, the next one lighter; "Talk or tap to interrupt" ("Talk to interrupt" with Realtime, which only a voice stops; "It's loud here. Tap to interrupt." in a loud room) | `talkSpeaking` |
| Needs your OK | Hermes asks out loud ("I need your OK to …"); the approval card docks; spoken answers as [quick-actions.md](quick-actions.md) §6. A tap on Always Allow, a flagged command or anything that can't be undone asks for Face ID | `talkApproval` |
| Question | A clarify question or setup choice read out with its choices, answered by voice ("the second one") or on the card | |
| Needs you to type | Secrets, sudo, vault and sign-ins: "I need you to type that", the card docks; never spoken | |
| On hold | A phone call or Siri has the audio; the call carries on after with a tone | |
| Offline, failed | What failed and its fix in the problem card (`docs/errors.md` §9.1), with Try Again and End. "Can't reach <Bot>" only when the connection is the cause; a refused key, Bot Mode's sign-in or Hermes's own reason says that instead. What was said stays as a draft | |
| Microphone off | Why, in the problem card, with Open Settings and Type Instead | |
| Couldn't transcribe | The gateway couldn't turn a turn into words: "Couldn't transcribe it" with the reason: Hermes's refusal of the whole recording, or the live stream's message when the refusal has no words of its own. The audio is kept and Try Again transcribes it again, so no words are lost and nothing empty is sent. Words heard for a later turn let the lost one go, so it's never sent after the conversation moved on (`LostTalkTurn`) | |
| Waiting for Bot Mode | A call from outside the app that can't start yet (§4.4): the face, "Not started yet", the spinner (after 0.5 s) and "Waiting for Bot Mode", "The call starts as soon as Bot Mode connects.", "Hermes stops waiting after a minute."; Cancel | `talkWaiting` |
| Didn't start: timed out | Bot Mode didn't connect within the minute: "Bot Mode isn't connected", "<Bot> can't take the call until Bot Mode connects."; Try Again (another minute) and Cancel | `talkWaitTimedOut` |
| Didn't start: no such Bot | Bot Mode is connected and the gateway's list has no Bot with that name: "No Bot called <name>"; Cancel | `talkNoBot` |
| Didn't start: no Bot Mode | A Bot named on a gateway without Bot Mode: "Bot Mode isn't set up", "Talk with Hermes works without it."; Set Up Bot Mode (the gateway's sheet) and Cancel | `talkNotSetUp` |
| Didn't start: no gateway | Hermes asleep: "No gateway yet"; Add Gateway and Cancel | `talkNoGateway` |

- **Live voice** adds its own states (engine, notices, spoken approvals, ended by the call,
  reconnecting): §4.1a.
- **Cards:** the table or code a reply put in the chat rises above the controls ("Hermes showed
  you a card") and stays in the chat (`talkCard`). The card is as tall as what it shows, up to
  204 pt (less when the screen has no more room); anything longer scrolls inside it. Widgets will
  show here too once the app has them.
- **The reply read** is the one to each turn sent during the call (spoken or typed into the call),
  followed by turn id (`SpokenReplyTracker`): a reply already in the chat is never read again, a
  later turn never takes over, and a turn that finishes and comes back as a stored row is read to
  its end. Every reply in the call is read, one after another, however fast it came: the call's
  player reads them all from one queue and, between two replies, carries on from the first
  sentence not yet heard (`SpokenQueue`). A change of course (a message sent into the running
  turn, which Hermes answers in a new turn) moves the read to that new live turn from its first
  sentence, so the redirected reply is read too.
- **Minimised** (the chevron, or swipe down; `talkMinimised`): the pill at the top of the chat
  (`callPill`; on the Mac at the top of every page of the chats window, §4.5) with Mute and End;
  the field says "Type into the call", and a typed message is a turn of the call (its reply is
  read). Spoken messages are marked Spoken.
- **Type** minimises and puts the cursor in the call's field.
- **Ended** (`talkEnded`): the call's turns fold into one `callSummary` card in the chat (length,
  turns, approvals, steps, Transcript to open the turns in place, Talk Again). The summary is
  Hermes's last reply when it's short enough to be one; otherwise the device writes it with the
  Foundation Models framework from the last 12,000 characters of the transcript, labelled
  "Summary by Apple Intelligence". No audio is kept, only the text (`CallRecord`, on this
  device). A call where nothing was handed to Hermes gets its card too, as long as anyone spoke.
- **Waiting, minimised** (`talkWaitingMinimised`): the pill reads "Calling <Bot>" and the state
  ("Waiting for Bot Mode"), with Cancel instead of Mute and End. Tap it to open the call screen.
- The live Transcript (§4.3b) shows the call's words so far: the Transcript pill under the
  captions, or a tap on the captions, opens it.
- VoiceOver announces each state once it has held for 0.8 s ("Listening", "Hermes is
  speaking"): a reply with pauses doesn't make it repeat itself.
- The notification permission prompt waits while a call runs.

### 4.3a Live captions

Both sides of the call as words, in place of the single caption (`talkCaptions`, `TalkCaptions`;
`TalkScreen` and `TalkPanel`). The captions sit under the face, bottom-aligned, newest at the
bottom, older lines sliding up under a fade.

**iPhone** (full screen, 354 pt wide in a 402 pt window, up to 236 pt tall, 16 pt between lines):

| Line | Where | Label | Words |
|---|---|---|---|
| An earlier line | Either side, as spoken | caption1 semibold, `text-tertiary` | callout, `text-secondary` |
| You | Right-aligned, 48 pt inset on the left | "You", caption1 semibold, `text-secondary`, with the level (below) while you speak | callout, `text-secondary`; words still being heard `text-tertiary` |
| The Bot | Left-aligned | The Bot's name ("Hermes"), caption1 semibold, `text-secondary` | title3, `text-primary`; what isn't said yet `text-tertiary` |

- **Whose turn is larger.** While listening, your live words are title3 in `text-primary` (the
  unsettled tail `text-tertiary`) and the Bot's last reply settles above them as an earlier line.
  While the Bot speaks, its line is the large one and yours settles. Working shows the plan step
  or status line as now (§4.3), under the last lines.
- **The level** (`talkCaptionsLevel`): five 3 pt `ink` bars, 2 pt apart, at rest 5, 9, 14, 8 and
  11 pt, scaled by the microphone's level, beside "You" only while a near voice is heard. Muted,
  it's hidden and the label reads "You · Muted".
- **Words, never letters.** Lines break between words only. Words join a line whole: a live
  engine's transcript delta (`input_transcript.added`, `output_transcript.added`) is split at the
  call language's word boundaries (`TalkPreferences.language`, through `NLTokenizer(unit: .word)`),
  and its last piece waits for the next delta, a pause of 0.7 s or the turn's end, so no line
  reflows mid-word. Finished words show whole, with or without a full stop. In
  Latin scripts that's the next space; Japanese, Chinese and Thai, written without spaces, still
  show word by word as the tokenizer finds them. With Hermes Voice the
  sentence being said is `text-primary` and the next one `text-tertiary`, as the app knows which
  sentence it fed, not each word's time (§4.2). The line holds the reply being said from its first
  sentence, never an earlier reply. A question the call asks is a line of its own, never part of
  the reply around it. Heard words lighten to settled once the
  transcriber settles them.
- **Every word, in every phase** (live voice, §4.1b). Your words show while the voice speaks and
  while Hermes works, not only while it listens, and late ones still join their line. They stay
  for 4 s after the last one, or until the reply to them ends. A line with a reply below it stays
  in its place: only the newest line is the live one. Grok's words show as it hears them and may
  change until they settle.
- **The short caption** (`TalkSession.caption`, the single caption of the Live Activity and of the
  phases without live captions) keeps the last 160 characters, or 90 of each side when both speak,
  and always starts at a whole word.
- **Auto-scroll.** The newest line is always in view: a new or growing line pushes the others up
  (0.25 s ease-out), and lines that leave the top pass under a 64 pt fade from `canvas` through
  `canvas-veil` (55%) to `canvas-clear`. Nothing scrolls by hand here; the full record is the live
  Transcript (§4.3b).
- **Sharing the screen.** The captions are as tall as their lines, up to 236 pt, and give way when
  the screen is short: a card (§4.3), Voice Isolation, a running step and the controls take their
  height first, and the captions keep what's left, never under 96 pt (about three lines). The
  oldest lines leave first, and the fade is at most a third of what shows. Beside the face (compact
  height) they keep at least 50 pt, and while a card shows there the hint and the Transcript pill
  make room for it; the top bar's Transcript button opens the same sheet.
- **One tap to the Transcript.** A tap anywhere on the captions, or the Transcript pill under
  them (`captionsJump`: a 30 pt `control-fill` capsule, `text.bubble` 14 pt, "Transcript"
  footnote semibold, `chevron.right` 9 pt `text-tertiary`), opens the live Transcript at the
  latest line. The pill shows whenever the call has words, except beside a card in compact
  height. The top bar's Transcript button
  (`TalkTopBar`, top right on full-screen Talk) stays, for when the captions are off or covered
  by a card, and takes the same `text.bubble` glyph; `captions.bubble` is only ever the Captions
  control, so one symbol never means both.
- **Captions off** (the Captions control, remembered on this device, `TalkPreferences`): the
  lines go and only the state line and hint stay ("Pause when you're done"), with the Transcript
  pill, so the words are one tap away. Captions on is the default.
- **The state line keeps its rules** (§4.3, [chat.md](chat.md) §4a): Working shimmers its line;
  while the reply streams or is spoken, nothing in the captions animates but the lines moving up.

**iPad and Mac panel** (`talkCaptionsPanel`, in `TalkPanel` and the Mac window): the panel's full
content width (304 pt in the 340 pt panel, 384 pt in the 420 pt one at AX sizes), up to 176 pt
tall, 12 pt between lines. No earlier line, only the latest of each side. You in subheadline,
the Bot in headline, labels as above, and a 40 pt fade from `glass-fill-strong` at the top. The
Transcript pill sits under them, left-aligned.

**Compact height** (iPhone landscape, §4.5): the captions take the right column above the
controls, the latest two lines, with the pill at their end.

**Accessibility:**

- Dynamic Type: every line grows with the text. At accessibility sizes full-screen Talk keeps two
  whole lines of the latest speaker (§4.5) with its label, the level and earlier lines are
  dropped, and the pill keeps its words and grows taller; at AX5 the panel shows the latest line
  alone and the pill becomes the 44 pt `text.bubble` button with "Transcript" in the Large
  Content Viewer.
- VoiceOver: the captions are one element, "Captions", its value the latest line with its speaker
  ("Hermes: It's at 61%."), with the action "Open Transcript". New lines aren't announced, so
  VoiceOver never talks over the Bot; the state announcements stay as in §4.3.
- Increase Contrast: `text-tertiary` words become `text-secondary`, the fade shortens to 32 pt and
  the pill gets a 1 pt `separator` stroke.
- Reduce Motion: lines appear and move without easing; the level shows as a static glyph
  (`waveform`) while you speak.
- Light and dark use the same tokens; the fade follows `canvas` in each.

### 4.3b The live Transcript

The whole call so far, as a sheet over the call (`liveTranscript`, `TalkTranscript`), opened from
the captions or the pill (§4.3a); on the Mac a sheet on the call's window. The call keeps running
under it, and the microphone stays on.

- **Header:** "Transcript" (headline); under it "Live · 2:14 · GPT-Live" (caption1 semibold,
  `text-secondary`, tabular figures: the call's length and engine, as in the call's header); a
  round Copy button (`doc.on.doc`, glass) and a round Done (`checkmark`, the prominent style in
  `ink`). Copy puts the
  whole call on the clipboard as text, one line each ("You (0:12): How full is the NAS?") with its
  steps; a short confirmation ("Copied") replaces the button's glyph for 1.5 s.
- **Lines** (`transcriptLine`): a meta row with who (caption1 semibold, `text-secondary`) and when
  in the call (caption1, `text-tertiary`, tabular: "1:02"), then the words in body. The Bot's lines
  are left-aligned in `text-primary`; yours (`transcriptLineYou`) are right-aligned in
  `text-secondary` with 48 pt on the left. The live line comes last: its time reads "Now" and its
  unsettled words are `text-tertiary`. 16 pt between lines, 20 pt margins.
- **Steps in place** (`transcriptStepRow`): Hermes's work for a turn sits between the lines it
  came between, as a `surface` card (14 pt corners, at least 44 pt tall): a 28 pt `control-fill`
  circle with the turn's tool glyph (`hammer` when it has several), its title (subheadline semibold,
  "Checked the build settings"), the detail (footnote, `text-secondary`, tabular: "2 steps · 14 s")
  and `chevron.right`. A tap closes the sheet, minimises the call and
  shows that turn in the chat. A running step's detail counts up and its title shimmers
  (`ShimmerText`), the one moving thing in the sheet.
- **Following:** the sheet stays on the latest line as words come, unless the person scrolls up
  (`LatestFollower`): words arriving, or the sheet changing size, never count as scrolling.
  Then a "Latest" pill (`arrow.down`, footnote semibold, a glass capsule) shows at the bottom and goes back
  down; it leaves once the last line is in view. Detents medium and large on iPhone; a form sheet on iPad; 480 by 560 pt on the Mac,
  resizable.
- **Empty:** before anyone has spoken, "Words show here as you talk." (subheadline,
  `text-secondary`), centred.
- **Accessibility:** each line is one element ("You, 1:02, How full is the NAS?"); a step row
  reads its title and detail with the hint "Shows it in the chat". At AX sizes the meta row
  stacks over the words and right-aligned lines become left-aligned with their "You" label, so
  long words never break. Increase Contrast draws your lines in `text-primary` and the live tail
  in `text-secondary`. On the Mac, ⌘C with no selection copies the whole call, Esc closes, and the
  lines are selectable.
- **Which lines:** the chat's messages from this call and everything only spoken (§4.1b), in the
  order they were said. A turn's words show after its steps, or further down when something was said
  in between (§4.1b).

### 4.3c Audio & Voice in a call

Change how the call sounds without leaving it (`callAudioSheet`, `CallAudioSheet`). On iPhone and
iPad the call's Audio control (the route button, §4.4) opens it as a sheet (detent medium; large
at AX sizes); on the iPad panel it's a popover from Audio. The call keeps running underneath: the
microphone stays on and the Bot keeps speaking.

- **Header:** "Audio & Voice" (headline) and Done.
- **Voice** section:
  - "Live voice" (`waveform` tile) with the running engine as its value ("GPT-Live") and a menu
    (`chevron.up.chevron.down`) of Auto, the four engines and Hermes Voice, each with its status
    word; an engine that isn't Ready is shown but not chosen, and choosing it opens its engine page
    (§6.2). The choice is `voice.voice_chat_mode` on the Bot's gateway profile (§6), the same
    setting as Settings → Voice & Audio → Mode.
  - "Use Hermes Voice on this device", a switch (device only, §6).
  - "Voice" (`person.wave.2` tile) with the Bot's voice as its value ("Sol") and the voice
    picker's menu, saved to the Bot's profile like Hermes's voice in §6.
  - Footer: "Changing either reconnects the call. What was said stays in the chat." The call
    reconnects at once on the new engine or voice, with its state line saying so
    ("Reconnecting…") until it hears again, and the turns so far go along as `history` (§4.1).
    A change the gateway doesn't take leaves the call as it was and says why in an alert over the
    sheet (what failed, its cause and the fix), with OK to dismiss it.
- **Sound** section (no footer):
  - "Captions", a switch (the same as the Captions control, §4.3a).
  - "Output" with the current route's glyph and name as its value (AirPods, iPhone, Speaker,
    a Bluetooth or AirPlay device; iPad never offers an earpiece, §4.5) and the system route picker
    (`AVRoutePickerView`) as its button. Apps can't choose a Bluetooth route themselves, so the
    system's list does the choosing and the row follows the change.
- **Microphone** section (every device):
  - "Mic Mode" (`mic.fill` tile) with the current mode as its value
    (`AVCaptureDevice.activeMicrophoneMode`: Standard, Voice Isolation, Wide Spectrum) and
    `chevron.right`; a tap opens the system's Mic Mode
    (`AVCaptureDevice.showSystemUserInterface(.microphoneModes)`), as apps can't set it.
  - Footer: "Voice Isolation keeps the room out of what Hermes hears. Opens the system's Mic
    Mode."
- **Look:** rows are `sheet-cell` on `sheet-background`, in cards with 24 pt corners; tiles are
  28 pt rounded squares, their glyphs in `text-primary` on `control-fill` (`ink` with `on-ink` for
  the current output). Values are `text-secondary`, footers footnote `text-secondary`.
- **Mac:** the call's window gains an Audio control between Mute and Captions (`speaker.wave.2`,
  "Audio") that opens it as a popover, with all three sections. "Audio & Voice…" in the menu bar
  item (`TalkMenuBar`) first brings the call's window back, as Show Call does (§4.5), then opens
  the popover from that control. Output uses `AVRoutePickerView` here too (macOS lists the Mac's
  outputs and AirPlay), and Mic Mode opens the system's Mic Mode as the loud room's Use Voice
  Isolation already does on the Mac (`TalkActions.showMicrophoneModes`). With GPT-Live on the
  Mac, WebRTC owns the microphone, so the app's own near-voice gate doesn't run (§4.2); the Mic
  Mode row still shows the mode macOS reports and opens the system's choice the same way.
- **Accessibility:** rows read as "Live voice, GPT-Live, button" and "Mic Mode, Voice Isolation,
  opens the system's Mic Mode". At AX sizes the value goes under the title, as in §6. Increase
  Contrast adds `separator` lines between rows. The sheet's own changes don't animate under
  Reduce Motion.

### 4.3d The call in the chat

An ended call is one card in the chat (`callSummary`, `CallSummaryCard`, §4.3 Ended), with its
words a tap away and its delegated work beside them (`callTranscriptCard` when open).

- **Head:** a 36 pt `ink` circle with `waveform` in `on-ink`; "Talk with Hermes" (or the Bot's
  name, headline); the meta "6 min 12 s · 09:41–09:47" (footnote, `text-secondary`, tabular); and
  the engine tag (`callEngineTag`: `waveform` and the engine's name, caption2 semibold, on
  `canvas`, as the card itself is `surface`, 6 pt corners), so a live call and a Hermes Voice one
  read apart at a glance. A call that fell back names both ("GPT-Live → Hermes Voice"): the record
  keeps the live engine it started on (`CallRecord.startedEngineTitle`) beside the one it ended
  on. The head's `chevron.down` turns to `chevron.up` while the transcript is open.
- **Ended by the call** (`callSummaryEnded`, §4.1a): when a live call was ended by its service
  or by a lost microphone (`VoiceLiveCall.EndReason`), the meta reads its length ("3 min 08 s")
  without the times, beside the engine tag that names the engine, and a reason line follows the head
  ("The live voice session lost its connection.", footnote, `text-secondary`).
- **Body:** the summary (§4.3) and the facts as chips ("9 turns", "1 approval", "2 steps").
- **Transcript, open in place:** under a `hairline`, the call's lines as in the live Transcript
  (§4.3b) at subheadline, each with its time, and each delegated turn as a `transcriptStepRow` on
  `canvas` between the lines it came between; a tap opens that turn in the chat (the call's
  turns show in the chat above the card, and the turn flashes). The first 6 lines show, then
  "Show all 18 lines" (`chevron.down`) opens the rest in place.
- **Actions:** "Transcript" (closed) or "Hide Transcript" (open), and "Talk Again", which reads
  "Call Again" when the call was ended by its service.
- **Where the lines come from:** the call's `CallRecord` on this device (text only, no audio): the
  chat's messages from the call and everything only spoken (§4.1b). The spoken lines aren't
  messages, so Hermes doesn't get them as part of the chat. On another device, or after it's gone,
  the card shows the turns that are in the chat, which carry their Spoken mark, with "The full
  transcript is on the device that made the call."
- **How long they're kept:** this device keeps the last 200 calls, for 30 days, checked when the
  calls are first read after launch and each time one is saved (`CallRecordStore`). The lines are in
  a file per call, `CallTranscripts/<call id>.json` in the app's support folder (`CallLinesStore`),
  which is left out of backups and read only when the call's chat is shown. A call that's dropped
  takes its file with it, and a file no call goes with is deleted. Lines that older versions kept in
  the app's settings move to files on the first read.
- **Deleting the chat** in the app deletes its calls and their lines from this device, also when it
  was still waiting to be sent, before or after a relaunch (its calls are kept under
  `WaitingChat.key` until Hermes makes it). A call still running in it leaves nothing when it ends.
  Archiving keeps them. A chat deleted on another device leaves its calls here until their 30 days
  are up.
- **What the card folds away:** the call's own messages and replies. What a routine, another Bot or
  automation wrote meanwhile stays in the chat with its reply (§4.1b).
- **Where the card goes:** after the call's last message. A call with no message in the chat has
  its card where it happened, between the messages before and after it (`CallFolding`). One made
  in a new chat shows there at once, and is kept with the chat when its first message creates it.
- **Accessibility:** the head reads "Call with Hermes, 6 minutes 12 seconds, GPT-Live"; the lines
  read as in §4.3b. At AX sizes the engine tag goes under the meta and the chips wrap. Increase
  Contrast strokes the tag and the step rows with `separator`. Open and close don't animate under
  Reduce Motion. Light and dark use the same tokens; on the Mac the card has the same context
  menu as other cards, with Copy Transcript.

### 4.3e The face, rings and aura

The call's one decorative motion (`talkRings`; `BotFace(dots: true)`): three rings around the face
in the Bot's colour (`aura`, `aura-soft`), 300, 236 and 176 pt across around a 160 by 176 pt face
on iPhone, and 228, 180 and 136 pt around the 120 by 132 pt face on the iPad panel and the Mac
window.

- **They follow the voice:** your microphone level while listening, the Bot's output level while it
  speaks, none while Hermes works (the face's mood shows that). Each ring scales from 1.0 to 1.08
  (the outer most) and its opacity from 0.10 to 0.28, smoothed (120 ms rising, 300 ms falling), at
  most 30 frames a second.
- **Still when it means nothing:** with `pausesDecorativeMotion` (backgrounded, occluded, a locked
  Mac, Low Power Mode) or Reduce Motion the rings hold at rest (scale 1.0, opacity 0.16) and the
  face's dots still show the state. Nothing draws while the call is minimised.
- Increase Contrast gives each ring a 1 pt `aura` stroke. In dark the rings use the same tokens,
  which are brighter there.

### 4.4 Beyond the app

- **iPhone and iPad:** background audio (`UIBackgroundModes: audio`) and a Live Activity
  (`liveActivityTalk`, `islandTalk`, `islandTalkExpanded`; `TalkActivityAttributes`) with Mute
  and End as `LiveActivityIntent`s. It shows the face, the state and length, and the last words
  (updated at most every 4 s, the newest shown once the budget allows; the state and Mute at
  once, from the app, the Island or an AirPods stem). AirPods mute through `AVAudioApplication`.
  A call ends with the app that ran it, but its Live Activity doesn't: one left by a crash or by
  the app being stopped mid-call is ended at the next launch (`TalkActivity.endLeftovers`).
- **LiveCommunicationKit isn't used.** Apple presents it for calls between people (handles,
  Recents, PushKit), and App Review guideline 2.5.4 limits the `voip` background mode to its
  intended use; an AI conversation isn't a VoIP call. ChatGPT ships background voice the same way
  (a Live Activity and background audio). So there's no system call screen or CarPlay.
- **Interruptions and routes:** handled by the coordinator (§7). After a real phone call the call
  resumes with a tone. When AirPods connect or disconnect the engine restarts on the new route and
  what was playing is read on. The route button (Audio) shows the current output (AirPods,
  Speaker, iPhone) and opens Audio & Voice (§4.3c), whose Output row has the system picker
  (`AVRoutePickerView`).
- **Entry points:**
  - the composer's waveform and ⌥⌘V (Chat → Talk; End Call while one runs, and on the Mac Show
    Call first while its window is down, §4.5);
  - Siri and Shortcuts: "Talk to Hermes", "Call Hermes", "Talk to <Bot> in Hermes"
    (`StartTalkIntent`, `HermesShortcuts`; the Bots are kept in the App Group for Shortcuts);
  - a control (`TalkControl`) for Control Center, the Lock Screen and the Action button.
  - From outside the app (these, and Hey Hermes, §4.6) the call starts at once when it can. When it
    has to wait for Bot Mode to connect, or for the Bots to load, the call screen shows that at once
    (`talkWaiting`, §4.3) with Cancel, and VoiceOver says the state once. While it waits, Bot Mode
    tries to connect every 5 seconds rather than on its usual backoff, quietly, so offline Bots
    don't flicker to "Connecting…". On iPhone and iPad the wait stands still while the app is behind
    other apps: nothing reconnects and no call starts, so the microphone never opens out of sight.
    Back in front, the call starts if Bot Mode connects within the minute, or the wait has timed
    out. The wait ends by itself after a minute (`PendingCall.timeLimit`): the screen says Bot Mode
    isn't connected, with Try Again, and the call never starts later on its own, so the microphone
    doesn't open when nobody expects it. A call that can't start says why at once: no gateway, no
    Bot Mode for a Bot, or no Bot with that name. Only the gateway's own list says a Bot isn't
    there: the list the device kept from last time, shown at a launch, can be missing a Bot made
    since, so a call to a Bot it doesn't name waits for the gateway's (`RosterLoad`). A new request
    replaces the waiting one; a call started in the app ends the wait. A request that arrives during
    a call waits behind that call's screen, and if it becomes ready within the minute it ends that
    call and starts its own, as a request that could start at once would. The wait is kept in memory
    only, so it never survives a relaunch (`PendingCall`, `PendingCallSlot` in HermesKit;
    `TalkCenter.request(botName:)`).

### 4.5 iPad and Mac

- **iPad:** in landscape a floating glass panel over the chat (`ipadTalk`, `TalkPanel`), with the
  turns landing in the chat behind it, and the waiting call in the same place
  (`PendingCallPanel`); in portrait the iPhone layout. The route button never offers
  an earpiece. VoiceOver reads the panel as "Talking with <name>" and its state.
- **Where the call goes** is decided by the window, never the device or its orientation
  (`WindowLayout.talkArrangement`): the panel in a regular-width window wider than tall (an iPad,
  or the iPhone Duo's inner display, in landscape); the face beside the words in a compact-height
  window (an iPhone, or the Duo's outer display, in landscape: the 84 pt face in a column on the
  left, the words and the controls on the right); full screen otherwise.
- **The compact face** (84 pt) also shows whenever something shares the screen with the words: a
  card, an ask, a problem or Voice Isolation in a loud room, so the captions and the controls
  still fit. The subagent bar above the call controls takes the room too: while it shows, the
  call always uses the compact face and gives up its own gaps (`WindowLayout.TalkScreenStyle`,
  `hasHelperBar`) so the bar keeps the same 10 pt gap above the call buttons as above the chat's
  message box, and every button and label stays inside the safe area with the Live Voice notice.
  The iPad/Mac call panel keeps the same 10 pt gap between the bar and its controls.
- **Accessibility sizes** (`WindowLayout.TalkScreenStyle`): full-screen Talk shows the compact
  face, two whole lines of the latest words and no hint; the controls keep their size and drop
  their labels, which the Large Content Viewer shows on a long press.
- **The full-screen call** is a cover in a system container (`docs/design-to-swiftui.md` §5):
  its background runs under the Duo's side bar and the home indicator, its controls stay in the
  safe area.
- **Tabletop** (the Duo half folded, the call split at the fold) is pending.
- **Mac:** its own small window (`macTalk`), floating over every app and on every Space, full
  screen apps included, opened with the call, and also while a call from outside the app waits to
  start (§4.4); Space mutes while it's focused. A live call always shows somewhere, so the
  microphone is never on behind nothing (`CallWindowPlan` in HermesKit, run by
  `TalkWindowDriver`):
  - Closing the window (its close button, ⌘W), and Type Instead or a setup link when the
    microphone is missing, minimise the call to its pill at the top of the chats window, on every
    page there (Bots, groups, projects, the Board, Tasks, Skills), not only the call's chat. With
    no chats window open, one opens to show the pill; if none comes, or the last one closes, the
    call goes back to its window.
  - Minimising the window puts the call in the Dock; clicking its tile brings it back.
  - The pill, Show Call in the menu bar, the waveform on the call's chat and ⌥⌘V bring the window
    back, from the Dock or from behind other windows, and put it in front.
  - ⌥⌘V reads Show Call while the window of a live or waiting call is down and End Call once it
    shows a live call, so it never ends a call the person can't see.
  - Hidden with ⌘H, the call stays in the menu bar and its window comes back with the app; Show
    Call and ⌥⌘V bring the app back with it.
  - Opening the window by hand (Window → Talk) shows the call there; with no call it closes again.
  - Show Call and ⌥⌘V work with no chats window open, the welcome window included, and so does a
    call started from outside the app.
  - ActivityKit doesn't run in Mac apps, so the call also shows in the menu bar (`TalkMenuBar`:
    who, the state, Mute, Show Call, End Call; Show Call and Cancel Call while it waits). The menu
    bar item comes and goes with the call alone: macOS 26 tells the app it was removed just after
    inserting it, which ended the call, so the app no longer listens.
  - No `AVAudioSession`: voice processing on the engine, with other audio ducked moderately.
    Every state has its buttons, including Try Again and Open Settings.
- **Both:** the panel and the window show the same problem card, setup note and Type Instead as
  the iPhone layout (§4.3).
- **Live voice** on both: the notice under the name, the approval card docked beside the panel,
  and reconnecting (§4.1a).
- **Captions** on both: the panel's two lines and the Transcript pill (§4.3a), the live Transcript
  as a form sheet on iPad and a sheet on the call's window on the Mac (§4.3b).
- **Controls:** the iPad panel has Mute, Audio, Captions and End, and Audio opens Audio & Voice as
  a popover (§4.3c). The Mac window has Mute, Audio, Captions and End, Audio opening the same
  popover, with "Audio & Voice…" in the menu bar item (§4.3c).

### 4.6 "Hey Hermes"

Settings → Voice & Audio → Hey Hermes (off by default) starts a call by voice (`HeyHermes`):

- **Where:** the Mac whenever Hermes runs; iPhone and iPad while charging with Hermes in front (the
  app's socket closes in the background, so it couldn't listen there). The setup says which.
- **The gateway listens:** `wake.start {surface: "gui", client_capture: true}` on the backend
  socket. The engine (openWakeWord, sherpa-onnx or Porcupine) runs on the gateway's computer and
  costs nothing per use; the app streams the microphone to it as 16 kHz int16, 80 ms frames four
  at a time (`wake.feed {pcm, sample_rate}`). A gateway whose own microphone listens
  (`capture: "local"`) gets nothing from the app.
- **Heard:** `wake.detected {phrase, profile, start_new_session}` opens Talk with the Bot it names
  (`TalkCenter.request(botName:)`, waiting for Bot Mode as §4.4 says), else Hermes in a new chat.
  Hermes pauses its detector before it says so; the app sends `wake.resume` when the call is over,
  or once it stopped waiting without starting (cancelled, timed out or refused).
- **The microphone** is the coordinator's lowest role (`.wake`, §7): play and record, mixed with
  other audio, no Bluetooth call mode, no voice processing. A call, a recording, dictation or a
  reply read aloud pause it, and it listens again after; it lets go of its input on a pause, so
  Listen can play.
- **It never changes the gateway by itself:** `wake.start` goes without `persist`. A gateway with
  the wake word off (`wake_word.enabled`, off by default in Hermes) says so in the setup, whose
  Turn On sends `wake.start {persist: true}`; Hermes may install its engine then.
- **The setup** (`voice.wake`, only while it's on, §6.1): listening; the gateway's microphone
  listens; another device is listening (one detector per gateway); waiting for charging; off on
  the gateway (Turn On); kept for another surface (`wake_word.surface`); no engine or no voice on
  the gateway (Hermes's hint); can't check on a Hermes without `wake.*`, or, when the check failed
  for another reason, that reason; didn't start here, with the cause.
- **When it fails:** a line under the switch says so ("“Hey Hermes” isn't listening" and the
  cause: no wake word on that Hermes, the microphone off for Hermes, the gateway's reason) with
  Try Again; the setup row shows the same cause, and its Check Again tries again. While something
  else has the microphone the line reads "Paused while <who> uses the microphone"
  (`docs/errors.md` §9.4).

### 4.7 Ending a call by voice

Settings → Voice & Audio → End call by voice (on by default): saying "hang up" or a closing
ends the call (`EndCallIntent`, in HermesKit).

- **What ends it:** "hang up", "end call", "end the call", "hang up the call" and the like, or a
  farewell ("goodbye", "bye for now", "see you later, bye", "good night"), with any of "okay",
  "alright", "so", "thanks" or the Bot's name around them. "That's all" or "we're done" alone
  could answer a question, so they end the call only with thanks or "for now" ("that's all,
  thanks", "that's all for now", "we're done, thanks").
- **What never ends it:** a question ("how do I end a call?"), a negation ("don't hang up yet"),
  talk about hanging up ("can you explain how hang up works", "before we hang up, check …"),
  or a farewell inside a longer request: every word of the turn has to belong to a closing, and
  a closing is at most 10 words. Thanks alone, "okay" and the stop words never end a call.
- **Heard when:** only on the person's settled turns (`EndCallTracker`, in HermesKit, with
  tests). With Hermes Voice, never on words heard while the Bot speaks (its echo could say
  goodbye). With GPT-Live and the other live voice engines, on the person's turn once the engine
  starts answering it, or on its delegation; never on words that start after the engine has spoken
  for 2.5 s (a barge-in or its echo; a turn's transcript often arrives just after the voice starts
  answering it).
- **Then:** the words aren't sent to Hermes. The call says "Ending the call" and waits 0.6 s
  (1.2 s with a live voice engine, and up to 2.5 s more while the voice says goodbye), then ends as
  the End button does, with the end tone.
- **Called off:** with a live voice engine, the rest of the turn's transcript is judged with the
  start, so "Thanks, bye. Actually, check my calendar first" carries on. A turn or a delegated
  request that arrives while the call waits calls the ending off and goes ahead, unless it is a
  goodbye too. The notice goes, and the call carries on as before.
- English only, like the stop words. With the setting off, a closing is an ordinary turn.

## 5. Dictation

The composer's (`docs/composer.md` §3): on the device (`DictationTranscriber`, punctuation and
emoji, with the chat's Bot, project and skill names as contextual strings), so it works offline.
Words land at the caret, lighter until final, and typing carries on; the model's download shows
its progress; a failure shows in the dictation row with what stopped and why ("Dictation stopped"
and the cause, or who has the microphone; `docs/errors.md` §9.3), with Try Again. The language is
picked from the dictation row (a long press on the microphone records a voice message instead).
Group chats have it too.

## 6. Voices and settings

**Settings → Voice & Audio** (`VoiceSettingsView`; a pane on the Mac), pushed from Settings with
a back button. The page leads with the voice a call speaks in, folds setup to one line, and
groups the rest into three pillars, so each choice sits beside the ones it affects:

1. **Call voice card** (`callVoiceCard`; Mac `macCallVoiceCard`). "Call voice", the voice's name,
   the engine and what it runs on ("GPT-Live · OpenAI API key"), Talk's status pill (Ready,
   Partly set up) and Play Preview. Under it the engine chips (`engineChip`) switch the mode in
   one tap: Auto (with the engine it picks, "Auto · GPT-Live"), GPT-Live, Grok Voice, Gemini Live,
   ElevenLabs and Hermes Voice. A chip for an engine that needs setup has a dashed ring and opens
   that engine's page with its fix instead of switching. That includes an engine whose key was
   refused and a Gemini key that reaches no live model: the gateway calls both available, but their
   calls fail, so they don't count as ready here or in Settings → Setup. The row scrolls sideways
   and keeps the chosen chip in view. On the Mac, Mode and Voice are pop-up menus in the card. The
   card works out what answers with `VoiceCallPlan` (HermesKit), and says why when Hermes Voice
   answers although a live voice was chosen. Talk's status uses the same rules, so when Auto walks
   past a refused key the strip and Settings → Setup name the engine that answers instead.
2. **Setup health** (`voiceHealthStrip`; Mac `macVoiceHealthRow`), the §6.1 statuses folded into
   one line. While Talk, Listen and voice messages are all Ready it reads "Talk, Listen and voice
   messages are ready" with a green check, and a tap opens the three statuses with their detail
   lines (`voiceHealthStripOpen`). When one falls back it opens on its own
   (`voiceHealthStripNeedsSetup`): what falls back first, then its one-tap fixes, Check Again and
   Learn More, and what is ready as one line at the end. Transcribe on the gateway joins it while
   it's chosen.
3. **Voice Calls** (`voicePillarHeader`): who answers a call, in which voice, and how it behaves.
4. **Read Aloud & Voice Messages**: the voice replies are read in, and how they play.
5. **Transcription & Audio**: what hears you, and the sounds and haptics.

Every card carries a scope tag (`voiceScopeTag`; Mac `macVoiceScopeLabel`) that says where its
choices are kept: "On the gateway · Hermes" (the profile, shared by every device) or "On this
iPhone only". The call voice card says "Saved on the gateway for Hermes". Pickers are menus.

| Pillar | Row | Stored | Values |
|---|---|---|---|
| Call voice card | Mode (engine chips) | gateway profile | Auto / GPT-Live / Grok Voice / Gemini Live / ElevenLabs / Hermes Voice (`voice.voice_chat_mode`, §6.2) |
| Voice Calls | Engines | read | "2 of 4 ready"; opens the engine list, each engine's page (§6.2) |
| Voice Calls | The engine's voices | gateway profile | the answering engine's voice and the first of its others, with their previews, then All Voices (`voicePickRow`, §6.2); the Mac has only All Voices, because the card's Voice menu lists them. Not shown when Hermes Voice answers, in the replies voice |
| Voice Calls | Use Hermes Voice on this device | device | off; on overrides the gateway's live voice mode on this device only |
| Voice Calls | Answer after a pause of | device | Short / Normal / Long; shown only when calls use Hermes Voice (the live engines hear the pause themselves) |
| Voice Calls | Working sound | device | on (`talk.workingSound`; off with Sounds and haptics, §4.2) |
| Voice Calls | End call by voice | device | on (`talk.endByVoice`, §4.7) |
| Voice Calls | Hey Hermes | device | Mac; iPhone and iPad while charging with Hermes open (§4.6) |
| Read Aloud & Voice Messages | Replies voice | gateway profile | the provider and voice (`voicePickRow`, opens `botVoicePicker`) with a preview button |
| Read Aloud & Voice Messages | Speed | device | 1× / 1.25× / 1.5× / 1.75× / 2×, the speed button's (§2, §3) |
| Read Aloud & Voice Messages | Code and tables | device | Describe them / Skip |
| Read Aloud & Voice Messages | Voice replies | device | When I Speak / Always / Never |
| Read Aloud & Voice Messages | Raise to Listen | device | on (iPhone) |
| Read Aloud & Voice Messages | AirPods studio-quality mic | device | on (voice messages only) |
| Transcription & Audio | Transcribe calls on | device | This iPhone / The Gateway (calls, §4.2), with what each costs |
| Transcription & Audio | Language | device | Device Language, or an installed on-device model |
| Transcription & Audio | Sounds and haptics | device | on |

Transcribe calls on is a segmented choice with a note under it on privacy and cost. On this
device it reads "Private and free: nothing you say leaves this iPhone until you send it. Speech
models download once per language and work offline." The Mac pane has the same pillars without the
two rows it has no use for: Raise to Listen and AirPods studio-quality mic.

The frames are in `screens/iphone/voice-audio.elyx`:

- **Ready** (`voiceAudio`, scrolled `voiceAudioScrolled` and `voiceAudioScrolledEnd`): the card,
  the folded strip and the three pillars.
- **No live voice** (`voiceAudioNeedsSetup`): the card reads "Auto · none ready" and "Call voice ·
  Hermes Voice" in the replies voice, which still previews, and says why; the strip opens on Talk,
  Partly set up, with Sign In with ChatGPT… and Add OpenAI Key… (§6.1).
- **Hermes Voice** (`voiceAudioHermesVoice`): the card reads "Hermes Voice is on for this iPhone
  only", and Answer after a pause appears under Use Hermes Voice.
- **A voice with no preview** (`callVoiceCardCallOnly`) no longer happens: a ChatGPT sign-in voice
  such as Sol plays a sample too (Previews, below), so the card always has Play Preview.
- **Dark, Increase Contrast and largest text** (`screens/iphone/voice-audio-states.elyx`):
  `voiceAudioDark`, `voiceAudioNeedsSetupDark`, `botVoiceDark`, `voiceAudioContrast` and
  `voiceAudioAX5`, where the card stacks its icon, words and state, the engine chips grow and
  keep scrolling sideways, scope tags wrap, and pickers put their choice under their title.
- **iPad** (`screens/ipad/voice-audio.elyx`): the same page in the Settings detail column
  (`ipadVoiceAudio`, `ipadVoiceAudioNeedsSetup`, `ipadVoiceAudioPortrait` and their dark frames)
  and Edit Bot → Voice in a form sheet (`ipadBotVoice`).
- **Mac** (`screens/mac/voice-audio.elyx`): the Voice pane (`macVoiceAudio`,
  `macVoiceAudioNeedsSetup` with the Talk setup section, `macVoiceAudioHermesVoice`) and the Bot's
  voice sheet (`macBotVoice`), each with a dark frame.

The older layout, with the setup statuses stacked at the top, is still drawn in
`screens/iphone/voice-settings.elyx` and `voice-settings-states.elyx` (`voiceSettings`,
`voiceRealtimeUnavailable`, `voiceGatewayTranscription`, `voiceSettingsAX5`). The app no longer
uses it; its engine pages, full voice lists and setup rows carry over unchanged.

A voice row (`botVoicePicker`, `VoiceChoiceRow`) is a radio, the voice's name and its description
with its kind, and a preview button. The radio, the play and stop glyphs and the button grow with
the text (`.title2`, `.caption2` bold, 34 pt at the default size) up to the first accessibility
size, then stop, so at the largest sizes the name keeps its room and never breaks inside a word.
VoiceOver reads the row as
"Marin, Warm and unhurried, realtime", selected or not, and the button as "Preview Marin", or
"Stop preview" while it loads or plays.

**A Bot's voice** (`botVoicePicker`, `BotVoiceView`, `BotVoiceModel`; Edit Bot → Voice): the
same call voice card and setup health for the Bot (`botVoice`; iPad `ipadBotVoice`, Mac
`macBotVoice`), then Voice Calls, the voice the Bot answers a call in, and Replies & Voice
Messages, its provider, voice and speed. Voice Calls starts with Engines ("2 of 4 ready"): the
engine list with the Bot's own voice on GPT-Live, Grok Voice, Gemini Live and ElevenLabs, each
engine's state and its page, so the voice Auto falls back to is set without changing the Bot's
mode. Everything on the page is saved to the Bot's profile on the gateway, and the page says so
("On the gateway · Research Buddy"). This device's playback speed, transcription and sounds are
in Settings → Voice & Audio, which the iPhone and iPad link to and the Mac names in its footer.
Read with `GET /api/config?profile=` and saved with `PUT /api/config?profile=` (Hermes
deep-merges the partial config sent):

- Realtime: `voice.gpt_live.voice`, from Hermes's own list (marin, cedar, quartz, … bundled).
  `GET /api/audio/voice-live/status` names the saved voice, and Talk reads it fresh each call.
- Replies and voice messages: `tts.provider` (Hermes's built-in providers) and that provider's
  voice key (`VoiceProfile`): `voice` for OpenAI, Edge, Gemini, DeepInfra, KittenTTS and Piper,
  `voice_id` for ElevenLabs, xAI, MiniMax and Mistral, none for NeuTTS. OpenAI's voices are
  bundled, ElevenLabs' come from `GET /api/audio/elevenlabs/voices`, others are typed. A typed
  voice is saved on Return and when the field loses focus or the screen closes.
- Speed: OpenAI, DeepInfra, Edge and xAI read their own `tts.<provider>.speed` before
  `tts.speed`; MiniMax and KittenTTS read only their own; the others ignore it. The picker shows
  what the provider reads and saves both keys, so a provider's own speed never hides a pick.
- Every save is optimistic and undone with "Couldn't save the voice. Check the gateway and try
  again." and the short cause. After a save the model reads `GET /api/audio/voice-config` again,
  so previews never use the settings of a provider the Bot left. Talk, Listen and voice messages
  read the profile's config on each use, so a new voice takes effect on the next sentence.

**Previews** (`VoicePreview` and `LiveVoicePreviewEngine` in HermesKit, `BotVoiceModel`,
`LiveVoicePreviewPlayer`): every voice row in the Live Voice and Replies lists has a Play button. It
says one sentence, or says under the row why it can't.

| Voices | What plays |
|---|---|
| GPT-Live's Marin and Cedar, when voice-config hands out an OpenAI key | OpenAI's speech model (`gpt-4o-mini-tts`), whichever provider speaks the replies |
| ElevenLabs voices saved by id, when voice-config hands out an ElevenLabs key | ElevenLabs' speech endpoint |
| Any other live voice | A sample from the engine itself |
| Replies, when voice-config is `direct` for the saved provider (`openai-speech` for OpenAI and DeepInfra, `elevenlabs-tts`, at the `base_url` it names) | The provider's speech endpoint, any voice, with the saved model and speed |
| Replies otherwise | `POST /api/audio/speak`, which takes no voice and speaks with the profile's saved one |

"Hands out a key" is voice-config's `tts` or `stt` side being `direct` for that provider: a key only
in the gateway's environment, with other providers saved for both, reaches the app through neither,
so the engine says the sentence itself. Marin and Cedar also need that side to be at OpenAI's own
address: a speech or transcription server of the person's own, on this machine too, may have other
voices under those names or none, so it is never asked and the sample is used. A key is used for its
one request, through a session that never follows a redirect to another server.

A **sample** is a live session opened for one sentence and closed as soon as it has been said, with
Google Search off (`no_search`):

- **Gemini Live**: `POST /api/audio/voice-live/session` with `voice` set to the row's. The profile's
  own voice stays as it is.
- **Grok Voice and ElevenLabs**: Hermes ignores a request's voice for these, so the app names it in
  its `session.update` (`session.voice`, and `session.audio.output.voice` for ElevenLabs).
- **GPT-Live**: Hermes ignores a request's voice here too, and OpenAI fixes the voice when the
  session starts, so only the chosen voice can be heard. It is asked with
  `session.instructions.append` on the Live API and `session.commentary.append` on a ChatGPT
  sign-in, then sent `session.close`. However the sample ends (said, stopped, refused or timed out)
  the app closes its side first, so nothing is heard after a stop, and then sends the session's
  `release_id`, when there is one, to `POST /api/audio/voice-live/release`. The clip doesn't wait
  for that answer, which gets 25 seconds, as after a call.
- One sample runs at a time: the next waits until the last session is over and given back, for 5
  seconds at most.
- A sample gives up after 20 seconds and keeps at most 8 seconds of sound. It ends with the vendor's
  own end of turn, or for GPT-Live, which sends none, when the voice goes quiet (`SentenceMeter`).
- It runs on what Talk runs on, a plan, a key or Nous credits, and the list's footer says so.
- iPhone and iPad send GPT-Live silence from an audio device of their own, so no microphone
  permission is asked for. On the Mac the microphone track is off and WebRTC plays the sentence
  itself, so macOS may ask for the microphone the first time, and the sentence isn't kept.

What was spoken is kept in memory (`ClipCache`) by engine, voice and what paid for it, so playing it
again is instant and costs nothing. Replies' clips also go by their provider and speed. The gateway
and GPT-Live speak whatever voice is saved, so their previews wait while a new voice, provider or
speed is being saved, and a clip made while one changed plays but isn't kept (`VoiceChanges`). The
Mac's GPT-Live samples aren't kept either: each one is a new session.

The button is Play, then a stop button with a `Spinner` while the voice is on its way (after 0.5 s,
like every other), then with moving sound bars while it speaks (still with Reduce Motion or Low
Power Mode). A second tap, another row's Play, picking a voice, provider or speed, leaving the page,
sending the app to the background or starting a call stops it, and closes its session. During a call
Play says "Previews wait until your call ends."

When a row can't play, it says so under its name:

- **Only the chosen voice plays** (GPT-Live samples, and Replies through the gateway): "GPT-Live
  plays only the voice you chose." with "Choose Quartz and Play", which saves the voice, then plays
  it. Another Play tapped, or the page left, while it saves keeps the choice and drops only the
  playing. Play alone never changes the saved voice.
- **The engine isn't set up**: "Set up Grok Voice to hear this voice." with its sign-in and Add Key
  buttons, the ones the list shows on top while the engine needs them.
- **It failed**: the provider's own words when it refused, or the short cause. A rejected key also
  marks the engine's access, as a refused call does.

A typed voice belongs to the provider it was typed for: switching the provider saves a pending
name for the old one first and never carries it over. A cleared name saves the provider's default
voice (the one Hermes ships, such as `en-US-AriaNeural` for Edge), because Hermes reads a saved
empty name as the voice and its Edge, OpenAI, ElevenLabs, MiniMax, KittenTTS and DeepInfra
speech then fails. After every saved change (provider, voice, speed, Realtime voice) the page
checks the gateway's voice setup again (`VoiceSetup`, §6.1), so a fallback note clears or
appears at once; a key saved from a setup row reloads the direct previews.

### 6.1 What the gateway has (setup)

Voice never hides because the gateway lacks something: it falls back, and says why
(`VoiceSetup`, the shared setup pattern in `docs/setup.md` §4.16). Settings → Voice & Audio and
Edit Bot → Voice show them in the setup health strip (§6), per gateway and per Bot (Settings →
Setup lists the gateway's three under Voice & Audio, and counts them):

| Status | Ready | Partly set up (falls back) | How to fix |
|---|---|---|---|
| Talk (`voice.talk`) | A live voice engine is ready ("Auto · GPT-Live, 2 of 4 engines"), or mode is Hermes Voice. The count leaves out an engine whose key was refused and a Gemini key with no live model | Hermes Voice answers in the gateway's or device's voice when no live engine is ready, a key was rejected or a Gemini key has no live model; on Auto the next ready engine answers instead, by name. Also when Gemini's models can't be read (calls still use Gemini Live) or calls run on Nous credits | Sign In with ChatGPT… / Sign In with xAI…, Add or Replace Key… (`PUT /api/env` or `PUT /api/config`), Mode picker, or `hermes config set <KEY> <your key>` |
| Listen (`voice.listen`) | The provider and voice (`tts.provider`, `tts.<provider>.<voice key>`) | This device's voice: the provider has no key or sign-in, or it failed last time | Choose a provider and voice; add the provider's key; `hermes config set tts.provider edge` |
| Voice messages (`voice.messages`) | Transcribed on this device | When the device hears nothing the gateway transcribes (`stt.provider`); its key (or sign-in) may be missing | Add the key, or `hermes config set stt.provider local` |
| Transcribe on the gateway (`voice.transcription`, only while it's chosen) | The provider, "OpenAI, as you speak" (voice-config `stt.streaming`) | This device hears the call: the provider can't stream (only OpenAI, xAI and ElevenLabs can), its key is missing (a sign-in never streams), `stt.streaming` is off, or a call just failed | Add the key; Turn On (`PUT /api/config {stt: {streaming: true}}`); `hermes config set stt.provider openai`, `… stt.streaming true` |

Code: `VoiceSetup` (one per gateway, `VoiceSetup.of(workspace)`), `VoiceSetupRules` and
`VoiceFacts` in HermesKit, `VoiceHealthStrip` (its line and what opens it: `VoiceSetupHealth` in
HermesKit) and `VoiceKeySheet` (its sheet hangs off the page's Form through
`voiceSetup(_:profile:keyEntry:showsSignIn:)`: on the sections it would repeat per row, and only
the page in front shows the sign-in's); the notes are `VoiceSetupNote` on the Talk screen (when the gateway can't speak) and over
Listen's mini player.

What's read: `GET /api/config?profile=` (providers, voices and `voice.*`), `GET /api/env?profile=`
(which keys are set, by name only), `GET /api/audio/voice-live/status` (all four live engines and
reasons, or legacy GPT-Live), `GET /api/audio/voice-live/gemini/models` (when Gemini has a key),
`GET /api/audio/voice-config` (its verdicts: `direct` means the gateway has the provider's
credentials, whatever their source; its keys aren't read), `GET /api/providers/oauth` (sign-ins:
`xai-oauth` covers xAI's speech and whole-recording transcription, as Hermes's
`resolve_xai_http_credentials` falls back to it, but never live transcription, which is API key
only in `transcription_streaming`), and failures seen while speaking or starting a live call
(`LiveKeyRejectionStore` records 502 `api_key_rejected` per `(profile, engine)` across automatic
refreshes and clears on explicit Check Again, key/sign-in repair or a call that connects). A provider with a key, a
direct verdict or a sign-in that covers it is never asked for a key: an xAI gateway signed in to
xAI Grok speaks through `speak-stream`/`POST /api/audio/speak` and transcribes voice messages
through `POST /api/audio/transcribe`. Keys typed in the app go straight to `PUT /api/env` (or
`PUT /api/config` for `voice.<section>.api_key`, pinned by `VoiceKeyDestination` and allowlisted by
`VoiceKeyValidation`) and are kept nowhere. Can't reach Bot Mode: "Can't check", with how to turn
it on. Steps name the `hermes` command (`hermes -p <bot> …` for a Bot) and link the Hermes docs
(`user-guide/features/tts`, `voice-mode`), with Check Again. A key or change Hermes refuses (400: a
pinned key, a name it won't take) shows Hermes's own sentence; one made while the gateway is down
says "Can't reach <gateway>. Nothing changed", and one without Bot Mode says to set it up
(`docs/errors.md` §9.4). Only a gateway without the method is told it may need a newer Hermes
Agent; any other failed read says what happened. Checked when a chat or call opens (at most
every ten minutes), on Check Again, and again whenever Talk or Listen falls back.

### 6.2 Live Voice settings (official engines)

Built in `CallVoiceCard`, `VoiceCallRows` and `LiveEnginesView`
(`App/Views/Settings/VoiceSettingsView.swift`). The page's
layout is designed in `screens/iphone/voice-audio.elyx`, `screens/ipad/voice-audio.elyx` and
`screens/mac/voice-audio.elyx` (§6); the engine pages and voice lists in
`screens/iphone/voice-settings.elyx`, `screens/iphone/voice-settings-states.elyx`,
`screens/ipad/voice-live.elyx`, `screens/mac/settings-panes.elyx` (`macSettingsVoice`) and
`screens/mac/voice-live.elyx`, with the rows in `blocks/live-voice.elyx`. It replaces the old
device-only Talk engine row. What a call does with the choice is §4.1a.

| Section | Row | Stored | Values |
|---|---|---|---|
| Call voice card | Mode (`engineChip`; on the Mac a pop-up in `macCallVoiceCard`) | gateway profile | Auto / GPT-Live / Grok Voice / Gemini Live / ElevenLabs / Hermes Voice (`voice.voice_chat_mode`: `auto`, the engine, `chained`); Auto shows the engine it picks ("Auto · GPT-Live") |
| Voice Calls | Use Hermes Voice on this device | device | off; on overrides `voice.voice_chat_mode` on this device only |
| Engines | GPT-Live, Grok Voice, Gemini Live, ElevenLabs (`liveEngineRow`) | read | Ready with "Runs on …", or Not set up and Partly set up with "Needs: …" / "Replace …"; each opens its page |

- **Prerequisite states (`VoiceLiveEnginesState`):** when Bot Mode is disconnected, the route
  answers 404 (older Hermes), the status read failed, or status is still loading, the Engines
  section shows that state (with Check Again or update steps) instead of fabricating four "Not set
  up" rows. On a legacy v1.0.2 gateway (`!listsEngines`), only GPT-Live appears alongside an update
  note for the other engines and provider sign-in.
- **Engine page** (`voiceLiveEngine`; Mac `macVoiceLiveEngine`): Access shows the engine's state
  and fixes (Sign In with ChatGPT… or Sign In with xAI… via a device-code sheet, Add or Replace
  Key… pinned to the gateway and profile by `VoiceKeyDestination`, Check Again, Learn More). Runs
  On (`liveChoiceRow`, shown when `supportsAuthChoice` is true) saves `voice.<engine>.auth`: Auto,
  ChatGPT / SuperGrok sign-in, vendor API key (billed per minute), or Nous credits (billed per
  second, GPT-Live). Voice & Model (`liveVoiceRow`) saves `voice.<engine>.voice` and `.model`.
  GPT-Live's voice list (`voiceLiveVoices`) defaults to Cedar; with ChatGPT sign-in it speaks in
  the sign-in's own voices (Sol, Arbor, Breeze and others), and the footer says so. Every voice in
  an engine's list has a preview (§6), and an engine that isn't set up shows its state, sign-in and
  Add Key above its voices.
- **Gemini Live** (`voiceLiveGemini`): Voice (Kore), Model from `GET
  /api/audio/voice-live/gemini/models`, Turn Detection (Patient, Balanced, Snappy) and Google
  Search (off).
- **ElevenLabs** (`voiceLiveElevenLabs`): Voice (Brian), Model Mini or Max; the footer says Auto
  never picks it, and calls end after 10 minutes, billed per minute.
- **Key rejected** (`voiceLiveKeyRejected`): Partly set up, naming the vendor and key (such as
  "OpenAI rejected OPENAI_API_KEY"), with Replace `<KEY>`…. It lasts until the key is saved, Check
  Again is used or a call with that engine connects.
- **Nothing ready** (`voiceRealtimeUnavailable`): Mode reads "Auto · none ready", Talk is Partly
  set up on Hermes Voice, and each engine row shows what it needs.
- **Dark and largest text**: the `…Dark` frames, `voiceSettingsAX5` and `voiceLiveEngineAX5`; iPad
  puts the page in the Settings detail column (`ipadVoiceLive`, `ipadVoiceLiveEngine`,
  `ipadVoiceLivePortrait`).

## 7. One audio coordinator

`AudioCoordinator` (an actor) owns the audio session and the engine (`AudioGraph`). Everything
else asks it for a role and gets an `AudioLease`, whose events say when to pause, carry on or
stop.

- **Roles, in priority order:** Talk > recording a voice message > Dictation > Listen > playing
  a voice message > Hey Hermes listening (§4.6).
- **A higher role pauses or stops a lower one** (`AudioRole.whenPreempted(by:)`):
  - Listen and playback pause for a recording or dictation, and carry on after; they stop when a
    call starts;
  - dictation stops for a recording or a call (its words stay);
  - a recording pauses for a call;
  - Hey Hermes pauses for everything, and listens again after.
- One output replaces another: Listen stops a voice message playing and the other way round.
- A lower role than a microphone role is refused (`busy`): no dictation during a call.
- No other code calls `setCategory` or `setActive`. The session is reconfigured once per role
  change (`AudioSessionProfile`), and released with `notifyOthersOnDeactivation` when nothing
  holds it.

| Role | Category / mode | Options | Voice processing |
|---|---|---|---|
| Talk | play and record / voice chat | Bluetooth HFP, speaker (or the earpiece), duck others | on |
| Recording | play and record / default | Bluetooth HFP (studio-quality AirPods when on), speaker, duck others | off |
| Dictation | play and record / measurement | Bluetooth HFP, speaker, duck others | off |
| Listen | playback / spoken audio | interrupt spoken audio and mix, duck others | off |
| Playback | playback / spoken audio (play and record at the ear) | duck others | off |
| Hey Hermes | play and record / default | mix with others, speaker | off |

**Handled in one place:**

- Interruptions (a phone call, Siri): the holder pauses. On 27 the session's
  `didBecomeInactive` (system source) and `resumptionRecommendation` notifications; on 26 the
  interruption notification. After an interruption the session is taken back before anything
  plays; a call carries on, Listen and playback only when the system recommends it.
- Route changes: the holder is told the new route; headphones coming out pause Listen and
  playback (Apple's rule).
- `AVAudioEngineConfigurationChange` (AirPods connecting): the engine restarts with the tap on
  the new input format and the holder reschedules what was playing. The node can still report the
  old tap's rate, so the tap goes on at the hardware's rate (`TapFormat`); everyone listening
  converts each buffer by its own format, so a voice message carries on across the change.
- A microphone that isn't ready (it reports 0 Hz or no channels, or is between two devices): Talk
  and dictation wait for it, when they start and after a configuration change (`InputRetry` in
  HermesKit). An engine that doesn't start again after the change counts as one too. They try again
  after 0.1, 0.25, 0.5, 1 and 1.5 s. The second and fourth of these tries set the input up afresh
  first, as an input node that once read 0 Hz can keep saying so: a new engine when nothing plays,
  otherwise voice processing off and on. Stopping, or releasing the audio, ends the wait. When the
  tries are used up, the error names the microphone and what it reported
  (`AudioGraphError.inputUnavailable`). The log carries the formats and whether voice processing was
  on, with the device's name private, and Copy Details carries the same without the name. A live
  call that captures through the engine (every live voice but GPT-Live) waits the same way; when the
  microphone doesn't come back during the call, the call ends and its card says so
  (`VoiceLiveCall.EndReason.microphoneLost`, §4.1a). A voice message, the wake word and GPT-Live on
  iPhone and iPad fail at once when they start, and get the microphone back after a configuration
  change as the others do.
- `mediaServicesWereReset`: a new engine, the session set up again, and the holder makes its
  players again (`AudioGraph.contains`); whoever listens to the microphone carries on, as the tap
  goes back on the new engine.
- `AVAudioApplication` input mute changes are passed on (AirPods stem).
- Every role change is logged (category `audio`, `AudioLogEntry`):
  `log show --last 1h --predicate 'subsystem == "co.caffeinatedcode.hermes" && category == "audio"'`.

**The engine** (`AudioGraph`): one microphone tap shared by everyone listening (a voice message
feeds its encoder, waveform and transcriber from the same buffers), player nodes through a
time-pitch unit (speed with the pitch kept) into the mixer, and voice processing switched only
when the role changes or a missing microphone is set up afresh. Listeners that can wait hold the
microphone through `MicrophoneHold`, which can be stopped before, during or after the wait. On 27
the analyzer's input is converted by `AnalyzerInputConverter`.

## 8. Privacy and permissions

- The microphone is asked for on first use, in context, never at launch. On-device
  transcription (`SpeechAnalyzer`) needs no speech-recognition permission.
- Nothing said leaves the device until it's sent: transcription is on the device.
  - Live voice calls send audio directly to the chosen engine's vendor (OpenAI, xAI, Google or
    ElevenLabs) using the gateway's credential; the first call on each engine and credential shows
    a disclosure notice before marking it seen (`LiveVoiceStartNotice`).
- Replies spoken in the Bot's voice send the reply text to the gateway's speech provider.
- Calls keep text only, on the device that made them: `CallRecord` holds every line said on both
  sides with its time, the steps Hermes ran, the counts, the engine titles, the end reason and a
  summary. No audio is kept. The lines stay on that device, out of its backups; the gateway has only
  the turns. They're deleted with their chat, or after 30 days (§4.3d).
- A voice preview (§6) sends the sample sentence, and nothing of yours, to the provider that speaks
  it. Its sound is kept only in memory.
- The client-direct keys from `voice-config` and short-lived vendor tokens (`VoiceLiveToken`) live
  only in memory for the request or call that needs them: both print, dump and reflect as
  `<redacted>`, and are never logged or stored. Socket URLs are checked against `VoiceLiveHosts`.

## 10. Gateway mapping

All on the backend (`hermes serve`, `hermes_cli/web_routers/audio.py`); the API server has no
audio routes. REST takes the backend's session token or cookie; sockets take `?token=` or a
one-time `?ticket=`; a Bot is `?profile=`.

| Feature | Call |
|---|---|
| What's available | `GET /api/audio/voice-live/status`, `GET /api/audio/voice-live/gemini/models`, `GET /api/audio/voice-config`, `GET /api/providers/oauth` (sign-ins) |
| Talk turn (Hermes Voice) | `prompt.submit {text, voice_turn: true, surface: "voice-live", voice_context, interrupted, voice_aside?}` → `{status, user_row_id}` |
| The Bot's voice | `WS /api/audio/speak-stream?profile=` (one sentence a socket: `{text, done}`, `{stop}`), `POST /api/audio/speak`, `POST /api/audio/tts-lease` |
| Live voice | `POST /api/audio/voice-live/session {engine?, sdp?, history, model?, voice?, resume_handle?, no_search?}` (WebRTC to GPT-Live, or vendor WebSocket to Grok Voice, Gemini Live or ElevenLabs), `POST /api/audio/voice-live/release {engine, release_id}` on hang-up; delegations as `prompt.submit` / `session.redirect` / `session.steer` (`surface: "voice-live"`, `voice_context`, `voice_aside?`) |
| Steer while working, interrupt | `session.steer`, `session.redirect`, `session.interrupt` |
| Voice previews (§6) | `GET /api/audio/voice-config` for a direct key, else `POST /api/audio/voice-live/session {engine, voice?, no_search: true}` and, for GPT-Live, `POST /api/audio/voice-live/release`; Replies without a direct key: `POST /api/audio/speak` |
| Voices and live config | `PUT /api/config?profile=` (`tts.*`, `stt.*`, `voice.*`), `GET /api/audio/elevenlabs/voices` |
| Hey Hermes | `wake.status`, `wake.start {surface: "gui", client_capture: true, persist?}`, `wake.feed {pcm, sample_rate: 16000}`, `wake.resume`, `wake.stop`; event `wake.detected {phrase, profile, start_new_session}` |
| Talk's words from the gateway | `WS /api/audio/transcribe-stream?profile=` (one utterance a socket: `{sample_rate}`, int16 PCM, `{eos}` → `partial {text}`, `final {transcript}`, `error {message}`); `POST /api/audio/transcribe` for a turn it lost |
| Voice messages | `file.attach {session_id, data_url, name: "voice-<uuid>.m4a"}` → `{path, ref_text}`; `POST /api/audio/transcribe {data_url, mime_type}` when the device heard nothing |
| Playing gateway audio | `GET /api/files/stream?path=<absolute path>` (Range; 415 for non-media) |

## 11. Fixes made to the old Voice mode

- The speaker's queue count race is gone with `VoiceSpeaker`: sentences play from one queue on
  the engine (`SpokenPlayer`).
- The reply read is tied to its turn id; a message queued behind a finishing turn no longer
  re-reads the previous reply.
- Every reply in a call is read, not only the first: after a reply was heard to its end the
  player asked for the next sentence only near the start of its queue, so the next reply waited
  there unread.
- The Bot's voice no longer goes missing while its reply shows. A sentence whose stream stalled
  held the queue for good; a stream that ended with no audio, an error frame or a close before
  `end` played nothing instead of falling back; a player lost to an engine restart dropped the
  sentence and everything after it; a redirected turn's reply wasn't followed; a reply that
  finished before Talk saw it streaming wasn't read (`SpokenReplyFollower` takes the newest reply
  once the turn is done, never the one there when the turn was sent); the Bot's echo of an
  earlier sentence stopped it once the reply was written; and a Realtime result the data channel
  dropped was taken as said.
- When an empty live reply finishes before its saved text arrives, Talk can still read the
  saved reply once. Sentences already queued stay queued, and a new send can move on.
- Mute stops only the microphone, and unmuting doesn't restart anything.
- Clarify questions are answered by voice; secrets, sudo and sign-ins ask to be typed.
- Dictation shows its failures (with Try Again) and the model download's progress.
- The Mac panel has Open Settings and Try Again; the iPad has no Earpiece control.
- Tests: `SpokenTextTests` (the cleaner), `SpokenAnswersTests` (approval phrases, clarify
  choices), `TurnTakingTests` (voice activity, endpointing), `TalkEarsTests` (barge-in and turns
  with noise, echo, backchannels and untimed words, a loud room, a voice Realtime answered),
  `NearGateTests` (what the transcriber hears over the Bot, Realtime's shorter lookahead),
  `AnalyzerClockTests` (word times across gaps in the microphone),
  `AudioCoordinatorTests` (role changes, interruptions, routes, resets), `SpokenReplyTests`
  (with redirected turns), `SpokenReplyFollowerTests` (which reply a call reads: fast replies,
  redirects, barge-ins), `SpokenQueueTests` (replies one after another in one queue, a lost
  sentence skipped), `SpokenHoldTests` (what's queued while a stop fades or the engine
  restarts), `SpokenFetchTests` (play, fall back or skip; the sentence deadline),
  `GatewayAudioTests` (speak-stream frames, audio before `start`, error frames),
  `RealtimeChunksTests` (long results cut without losing a word), `VoiceLiveTests` (live engines,
  `frameless_bidi`, release, delegation, approval gate, setup rules, errors) and
  `VoiceLiveSocketTests` (Grok, ElevenLabs and Gemini socket framing, reconnect and PCM gating).
- The mock's voice can fail on purpose (`POST /api/mock/audio {"tts": <mode>}`, with `"n"` for
  `fail-nth`): `fallback`, `broken`, `slow`, `fail-nth` (the nth stream sends `fallback`), `stall`
  (`start`, then nothing), `error` (an error frame and close 1011), `empty` (`start` and `end`
  with no audio), `pcm-before-start`, `close-no-end` and `ogg-speak` (`POST /api/audio/speak`
  answers Ogg the app can't decode, so the device's voice reads).

## 12. Acceptance checks

- No two audio paths reconfigure the session at once: the coordinator's log shows one session
  change per role change.
- Noise never stops the Bot, and the person can: the Talk noise bench (below) has no false stops,
  and the Bot dips within about 150 ms of the person starting.
- "Stop" alone interrupts the Bot: it dips as the word starts and stops when the word is heard.
  It never ends the call.
- While Hermes works for more than 2 s, a quiet pulse plays; it stops the moment anyone speaks,
  and it never makes a turn or stops the Bot. Off with Working sound or Sounds and haptics off.
- "Bye for now" or "hang up" ends the call without sending the words; "don't hang up yet" and
  "how do I end a call?" don't. Off with End call by voice off.
- The time from the end of speech to the first audio is in the log and the debug overlay: under
  1.2 s with Realtime and 2 s with Hermes Voice on a good connection.
- A clarify question can be answered by voice; a secret is never spoken.
- A call keeps going with the phone locked, after switching apps, through a phone call, and with
  AirPods connected or disconnected mid-call.
- Dictation works offline and shows a failure instead of doing nothing.
- A voice message recorded on the iPhone plays on the Mac (and the other way round), with its
  transcript; a Bot's `text_to_speech` reply plays as a strip.
- Live captions show both sides on iPhone, iPad and Mac: your words right-aligned and the Bot's
  left, no line ever reflows mid-word, the newest line always in view, and a tap opens the live
  Transcript at the latest line. Captions off leaves the state line and the Transcript pill.
- The live Transcript follows the call until scrolled up, puts each turn's steps between its
  lines, and Copy gives the whole call as text.
- Audio & Voice opens from the call without ending or pausing it: a new engine or voice
  reconnects the call with its turns kept, Output opens the system's route picker, and Mic Mode
  opens the system's Mic Mode, on iPhone, iPad and Mac (from the menu bar too).
- Everything said on a live call is in its Transcript and, after it, in its card: words said over
  the voice, words that came as it began to answer, and a call where Hermes was never asked.
- An ended call's card names its engine, opens its lines and steps in place, and says where the
  full transcript is when this device doesn't have it.
- Scrubbing a voice message shows the playhead and the time under the finger, with a haptic each
  second; the Listen bar keeps one control order on every device and fits AX5 in two rows.
- Every voice of every live engine and of Replies has a Play button: it says one sentence, or says
  why it can't with the fix beside it. A second tap, another row, leaving the page or a call stops
  it, no live session stays open after it, and playing the same voice again opens none.
- The rings follow the voice, and hold still with Reduce Motion, Low Power Mode, a backgrounded
  app or an occluded Mac window.
- Each of these in light and dark, with Increase Contrast, at AX5 and with VoiceOver, on iPhone,
  iPad in both orientations and Mac.

**The Talk noise bench** (`Tools/talk-bench`, Mac only): a call in a noisy room, heard by the
Mac's own on-device transcriber in real time and decided by the old rule (voice activity) and by
`TalkEars` side by side, each in its own call. Speech is the Mac's voices (`make-clips.sh`, nothing
downloaded or committed); the rooms are synthesised at the microphone against the person at
−24 dBFS: a quiet room, a fan (−42), a street with cars and a horn (−46 to −30), a laptop keyboard,
music with a sung voice (−36, and −26 "loud"), a TV across the room (−40) and three people talking
(−45). The Bot's reply comes back through the room 35 dB down. Each room gets nothing, a stop
phrase, a sentence or a backchannel said over the Bot.

```sh
Tools/talk-bench/make-clips.sh build/talk-bench/clips
swift build -c release --package-path Tools/talk-bench --scratch-path build/talk-bench/.build
build/talk-bench/.build/release/talk-bench --clips build/talk-bench/clips   # --noise tv,fan --phrase stop --verbose
```

Measured 2026-10-21 (64 calls, `DictationTranscriber`):

| | Before (voice activity) | `TalkEars` |
|---|---|---|
| False stops (nothing or "mm-hm" said) | 17 of 24 | 0 of 24 |
| Stopped before the person spoke | 10 of 40 | 0 of 40 |
| Interruptions caught | 27 of 40 (10 of them by noise first) | 34 of 40 |
| Stop after the phrase ends | –740 ms median (noise, before the words) | 220 ms median, 830 ms worst |
| The Bot yields from the phrase's start | – | 130 ms median, 400 ms worst |
| Dips with nobody talking | – | 0 in 8 calls |
| First turn held open past the Bot's start by noise | 17 of 64 | 1 of 64 |

The misses are music as loud as the person (−26 against −24: no level tells them apart; tap to
interrupt) and one "hold on" under the TV. `SpeechTranscriber` with the same rule: no false stops,
35 of 40 caught, but 360 ms median and 1.9 s worst. Voice processing isn't in the loop (it runs
only on a live microphone), so the app's input is cleaner than the bench's.

Realtime's gate, measured through the loopback (`-HERMES_REALTIME_LOOPBACK`, simulator,
2026-10-22): a TV across the room arrived at about -41 dB while GPT-Live was quiet and -81 to
-83 dB while it spoke; a near voice said over it, -18 to -22 dB. For about a second at the start of
a burst the TV still came through while the person's level wasn't known yet (no turn heard).

From the call starting to Listening, on the mock in a simulator: 1.6–1.9 s with Hermes Voice
(0.4 s the audio session, about 1.1 s the speech framework's model check, which a simulator may
not time as a device does), 0.7 s when Realtime fails and Hermes Voice takes over.

**Hand checks on a real phone in a real room** (what the bench can't prove): Talk on the speaker
with a TV on, music playing, a fan, people talking nearby and typing on a laptop beside the phone;
the Bot keeps talking through all of it and dips at most briefly, and "stop" (said normally, from
arm's length) cuts it every time. Then the same with AirPods, and with the phone on the table a
metre away. The Bot never stops for its own voice at full volume on the speaker.

Checked on the mock in a simulator (`-HERMES_VOICE_INPUT` clips): a spoken turn goes with its voice
fields, an approval is asked aloud and answered by voice, the reply is read in the Bot's gateway
voice, "stop" cuts a long reply (heard by the gateway too, with Transcribe on: The gateway) and the
next turn says it was interrupted, a clarify question is answered by "the second one", Realtime that
can't connect falls back to Hermes Voice, and a TV as loud as the person playing over a long reply
(`loud-tv`, no words) neither stops it nor makes a turn, and the call offers Voice Isolation. The
mock's audio routes have their own tests (`Tools/mock-hermes/tests`). Voice messages: hold to record
and let go to send, lock then Pause into Review, play back and send from there, slide left to
cancel; a message sent while Hermes works waits in Up Next; messages from elsewhere are fetched from
`/api/files/stream` and drawn as bubbles; "send it as audio" to a Bot plays its `text_to_speech`
reply as a strip; VoiceOver's adjust (the accessibility increment and decrement, sent as VoiceOver
sends them) moves a playing voice message and a Bot's audio 5 s forward and back. A real VoiceOver
pass on a device stays welcome.
