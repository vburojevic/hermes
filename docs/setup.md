# Setup: features that need something configured

Much of the app depends on something set up outside it: Bot Mode on the gateway, the app's
plugins, a model and its key, a memory provider, a Bot's voice, a permission on this device.
This doc has the rule every such feature follows, the shared views that draw it, and each
feature's states: what tells them apart, the Hermes calls behind them, what the app shows and how
to set it up. [AGENTS.md](../AGENTS.md) has the short version of the rule.

## 1. The rule

A feature that depends on something configured never just fails or hides. Where it matters,
the app shows:

- **its state:** ready, partly set up or not set up, and what that means for the person;
- **the fix:** configured in the app wherever Hermes accepts it (`PUT /api/config`,
  `profiles.configure`, `plugins.manage`, the env and secret routes…), read from the Hermes Agent
  source, never guessed;
- **otherwise the steps:** what's missing and the exact way to set it up elsewhere (the `hermes`
  command or config key, the Desktop setting, a link to the docs), with Check Again;
- **a fallback:** if the feature can still work in a lesser way, it does, and says why.

Settings on a person's gateway change only when they tap in the app: the app never changes a
setting by itself, and a check never costs money (no model calls).

### 1.1 States

`SetupStatus.State` (HermesKit, `Setup/SetupStatus.swift`):

| State | Label | Meaning |
|---|---|---|
| `ready` | Ready | Set up and working. The detail says what's in use ("ElevenLabs · Adam") |
| `limited` | Partly set up | Works in a lesser way; the fallback line says how and why |
| `notSetUp` | Not set up | Doesn't work until it's set up, and nothing stands in for it |
| `unknown` | Can't check | The app can't tell: the gateway is out of reach, or the check needs Bot Mode |
| `starting` | Starting… | Hermes is bringing it up by itself; the app reads it again until it's ready (§4.25) |
| `notRunning` | Not running | Set up, but stopped, and only the person can start it again (§4.25) |
| `checking` | Checking… | Asking the gateway or the device |

An older Hermes Agent without the route a feature needs is `notSetUp`, with
`SetupStep.updateHermes` (`hermes update`) as its step. A refusal the person can't fix from here
(a 403 on a route that needs the dashboard) is `notSetUp` with the steps that fix it where it can
be fixed.

### 1.2 Fixing it in the app

`SetupStatus.fix` holds the words of the fix ("Turn On", "Install…", "Add Key…"); the view that
shows the status passes the action, so the feature's model makes the call. A fix the app makes:

- goes through a route Hermes has for it, with the same error handling as the rest of the
  feature, and is mocked with its refusals (§5);
- asks first when it restarts something or changes every profile, and says what it changed;
- checks again afterwards, so the state shown is the gateway's, not the app's guess.

A fix that opens a gateway's sheet from a Settings page (Link Bot Mode…, Sign In…, Pair a
Device) opens it over Settings on iPhone and iPad (`WindowRouter.overSettings`), so closing it
lands back on the page that asked, not on the chat behind Settings.

### 1.3 Steps elsewhere

`SetupStatus.steps` are `SetupStep`s: a sentence that says what to do and where ("On the
gateway's computer, …", "In Hermes Desktop, …"), and the command or config line to run, which the
app shows monospaced with a Copy button. Commands are real `hermes` CLI commands and config keys
from the Hermes Agent source. `SetupStatus.docs` is the page in Hermes Agent's documentation
(`HermesDocs.page`), opened as a web link (Learn More). Check Again is always offered with steps.

### 1.4 Fallbacks

`limited` is for a feature that still works: Talk with this device's voice, search over titles
without Bot Mode's full-text search. The fallback line says what happens and why, in one
sentence, and the feature says it again where the person uses it (`SetupNote`).

### 1.5 Copy

Plain, short and specific, like the rest of the app ([AGENTS.md](../AGENTS.md)). The title is
the feature's name. The detail says what the state means for the person ("Hermes can't reach
this iPhone when it needs you."), not what's broken inside. Steps start with where to do them.
Buttons are verbs in title case: Turn On, Install…, Check Again, Learn More.

## 2. The views

`App/Design/SetupViews.swift`, described for design in
[design-to-swiftui.md](design-to-swiftui.md) §12.

| View | Where |
|---|---|
| `SetupStateLabel` | The state as a word and a symbol, in rows and cards: Ready `checkmark.circle.fill` (green), Partly set up `exclamationmark.circle.fill` (orange), Not set up `circle.dashed` (secondary), Can't check `questionmark.circle`, Starting… `clock` (secondary, never a spinner: it isn't the app's own waiting; VoiceOver says "Starting"), Not running `exclamationmark.circle.fill` (orange), Checking… a `Spinner` after 0.5 s. `SetupStatus.State.word` and `.symbol` hold them |
| `SetupSection` | A Form section on a Settings page: state and meaning, fallback, the fix (a button, or the feature's own controls), steps, Check Again, Learn More |
| `SetupRow` | A Settings row opening the feature's page; Settings → Setup is a list of them. It reads the name, the state and its line (`SetupStatus.spokenLabel`), and offers the fix while there is something to fix (`offersFix`): a VoiceOver action on iPhone and iPad, a button before the chevron on the Mac |
| `FeatureSetupPage` | The page a `SetupRow` opens when the feature has no page of its own |
| `SetupCard` | The same as `SetupSection` outside a Form: the top of a list, a panel, the Inspector |
| `SetupMessage` | A full-area message for a panel whose feature can't work at all |
| `SetupNote` | One line where a feature runs on its fallback (the Talk screen, the Listen player) |
| `SetupSteps`, `SetupCommand`, `SetupCheckButton`, `SetupDocsLink` | The parts, for a feature that lays out its own |

## 3. Where it shows

- **Settings → Setup** (iPhone: Settings → Hermes on <gateway> → Setup; iPad: the Setup row in the
  Settings sidebar, under Hermes on <gateway>, with the list in the detail column; Mac: the Setup
  tab, third of the window's ten, 680 pt wide like the panes beside it) lists every feature in this
  doc with its state, in fixed groups (Hermes on the gateway, Features, Reaching You, Voice & Audio,
  On This Device) so rows don't jump while it checks. Each row opens the feature's own page, or its
  `FeatureSetupPage` with the fix and the steps. Transcription shows its steps and no fix. The
  Settings row and the top of the list say how many things need setting up, both counted from the
  one list (`SetupSummary`). `SetupCenter` (one per gateway, `workspace.setup`) reads everything
  when the page or the row appears and again when Bot Mode connects or drops; each read lands as it
  comes back and gives up after 20 s, and a status waiting on a read says Checking… the first time
  round.
- **Check Again** reads everything again, and first connects a stopped Bot Mode once more (§4.1): a
  toolbar button on iPhone and iPad (glass, beside Done on iPad), and pull to refresh there; a
  button beside the count on the Mac, with ⌘R. ⌘R is the Chat menu's Reload Conversation,
  so while Setup is the Settings tab shown, the list or a feature's page, that item reads Check
  Again and runs it (the `tryAgain` focused value), and ⌘R never reloads the chat behind the
  Settings window; the item is dimmed while a check runs. During the first check the button is
  dimmed with no spinner and the count says Checking…; on later checks a `Spinner` takes its place
  (`SetupCheckPhase`). On the Mac ⌘[ goes back from a feature's page to the list.
- **The feature's own page** puts its setup first while it isn't ready (`SetupSection` or
  `SetupCard`), and keeps the rest of the page usable where it can.
- **Where it's used**, a feature that can't run says so in place: a `SetupMessage` instead of an
  empty panel, a `SetupNote` under a control that falls back, a disabled control with its reason.
  Never a silent no-op, a hidden button or a bare error code.

## 4. Feature by feature

For each feature: what it needs, the states and what tells them apart, what the app shows, and
how to set it up. Commands run on the gateway's computer; `-p <profile>` (`hermes -p research …`)
does the same for one Bot. The checks are `GatewaySetup` (HermesKit, `Setup/GatewaySetup.swift`,
tested in `SetupTests.swift`), `DeviceSetup` and `SetupCenter`.

### 4.1 Bot Mode

Needs Hermes's backend (`hermes serve`, or Hermes Desktop, which starts it) linked in Add or Edit
Gateway. Everything in Bot Mode, projects, the Board, memory, Apps and Tools, Learned, the app's
plugins, "/" commands, sending files, searching what was said, Talk's voices and read sync need
it, and so do pictures and videos kept on the gateway, in a card's viewer and the File tab
([widgets.md](widgets.md) §9.2), and pages shown in a reply ([chat.md](chat.md) §3b, "Pages need
Bot Mode" with Set Up Bot Mode); chats, Tasks, Skills and models work without it.

| State | Told by | The app shows |
|---|---|---|
| Not set up | no link (`bot.backend == nil`) | What Bot Mode adds, Link Bot Mode… (Edit Gateway), the steps below |
| Not set up | `BotRoster.State.signInRequired`: a REST 401, socket close 4401 | `bot.signInMissing` (`docs/errors.md` §7.2): "Sign in to Bot Mode on <name>", Sign In… (Edit Gateway) |
| Not set up | `BotRoster.stop == .refused`: the backend refused a token or password, or takes none Bot Mode can use | `bot.refused`: why, Edit Sign-In… and Check Again |
| Not set up | `BotRoster.stop == .wrongServer`: the address answered as the gateway's API server | `bot.wrongServer`: "Bot Mode's address is the gateway, not its backend", why, Edit Backend… and Check Again |
| Not set up | `BotRoster.stop == .tokenWithheld`: an Automatic link to a backend that takes no sign-in, whose start page carries no session token, answers 404, or 503 with Hermes's reason (a gateway's Webapp, Hermes 0.23 and later) | `bot.tokenWithheld`: "Bot Mode needs the session token", why, the steps (copy `webapp/session-token` from its Hermes folder, usually `~/.hermes`, sign in with Session token), Sign In… (Edit Gateway) and Copy Steps |
| Can't check | `BotRoster.State.failed(reason)` | The cause's own row (`bot.urlError`, `docs/errors.md` §7.2), "Chats still work.", and its fix; `hermes serve` only when nothing answered on the port |
| Ready | roster online | "Linked · 5 Bots" |

Set up: `hermes serve` on the gateway's computer. From another device the backend needs a
sign-in: a session token (`HERMES_DASHBOARD_SESSION_TOKEN=<token> hermes serve --host 0.0.0.0`)
or a password (`HERMES_DASHBOARD_BASIC_AUTH_USERNAME`, `…_PASSWORD` and `…_SECRET` in
`~/.hermes/.env`), and the same sign-in in Edit Gateway. A gateway's Webapp (Hermes 0.23 and
later) takes its token from `webapp/session-token` in its Hermes folder (usually `~/.hermes`) on
its computer, signed in with Session token. Docs: `user-guide/bot-mode`,
`user-guide/features/web-dashboard`.

**Edit Gateway fills in the address.** Turning Bot Mode on with the address empty fills in the
usual one (`BackendLink.suggestedURL`, HermesKit): the gateway's host on port 9119 for an http
gateway; for an https gateway its own origin, or port 9119 when the gateway has a port of its own
(Tailscale Serve's `https://mac.tailnet.ts.net:8642` is the gateway there, never the backend).
When that address doesn't answer as a backend, the first of the others that does takes its place
(`BackendLink.candidateURLs`): the host's https root, where Tailscale Serve often shares the
dashboard behind a proxy that gives `hermes serve` its own Host header, then port 9119, then the
gateway's own origin (a proxy on a port of its own may share it with the backend). Nothing changes
once the address is edited.

**Edit Gateway checks the address.** When Bot Mode turns on, 0.6 s after the address stops
changing, on Check Again and on Save, it reads `GET /api/status` (no sign-in, through the Access
settings on screen) and offers only the sign-ins the answer allows (`BackendCheck`, HermesKit):

| `/api/status` says | Sign-ins offered | The app shows |
|---|---|---|
| `auth_required: false` (a loopback backend) | Automatic, Session token | the sign-in picker |
| `auth_required: true`, `auth_providers` has `session-token` and `basic` | Session token, Password | the sign-in picker |
| only `session-token` | Session token | "Signs in with a session token", "This backend has no password sign-in." |
| only `basic` | Password | the username and password fields |
| no `session-token` or `basic` (Nous, single sign-on) | none | `botModeUnsupported`: why, the steps, Check Again |
| no `/api/status`, and `/health` says `"platform": "hermes-agent"` | none | `botModeNotBackend`: "This is the gateway, not Bot Mode's backend" |
| no `/api/status`, and not the gateway | none | no card (the design has none): the field's usual footer, and Bot Mode connects as usual, with its error |
| no answer | all, as before | the sign-in picker; Save tries to connect |

Password is selected only where the backend said it has one. While the check runs, a Checking
row stands where the sign-in goes.

**Save never waits on Bot Mode.** It stays enabled whatever the check says, checks again, and
saves the gateway's edits and Bot Mode's fields as typed (`BotModeSave`, HermesKit). Where Bot
Mode can't work there, it starts stopped (below) instead of trying: the address answered as the
gateway (`.wrongServer`), the backend takes no sign-in Bot Mode can use or not the one chosen, or
the typed token or password was tried once on Save and refused (`.refused`). The sheet closes,
and Settings carries the state. Save still waits when the gateway itself doesn't answer, as it
always did.

**After a refused sign-in Bot Mode stops trying.** A 401 to a token or password, a socket closed
for its sign-in (at connect or mid-session, 4401), a gated backend refusing Automatic, a connect
that failed on an address that turned out (`BackendClient.check()`) to be the gateway's, or Save
(above) sets `BotRoster.stop`. Then no retry, poll or network change sends anything:
`BackendClient` itself fails signed-in requests and opens no socket (`connectGatewaySocket`) while
`isRefused`, so the backend hears about two requests and then nothing. The stop lifts when the
address, the sign-in or Bot Mode changes, when Save in Edit Gateway signs in with the same sign-in
(the backend may have been fixed since), or when the person asks again (Retry, a reconnect, or
Check Again anywhere in Settings → Setup). Before, a refused sign-in was asked again every few
seconds for as long as the app ran.

Every Check Again the person asks for in Setup goes through `SetupCenter.checkAgain()`: the list's
button, ⌘R and pull to refresh, the stop's card, and Check Again on a feature's page, Bot Mode's
included. While Bot Mode is stopped (`GatewaySetupFacts.BotMode.checkAgainReconnects`) it first
connects once more (`BotRoster.reconnectNow`, which lifts the stop), then reads everything again.
The checks the page runs by itself, when it appears or Bot Mode connects or drops, never lift
the stop. Before, Check Again on Bot Mode's own page only read the page again and sent the backend
nothing, so the stop never lifted there.

**A gateway's Webapp and Hermes 1.0+ keep their token out of HTML.** From Hermes 0.23 the gateway
serves Bot Mode from its Webapp listener, whose start page never carries the session token
(`html_token=False`, `withhold_session_token`), and Hermes 1.0+ sets `html_token=False` on
`hermes dashboard` and `hermes serve` too (`hermes_cli/web_server_surface.py`): with the page
built it has no token, without it (`serves_spa=False` or an unbuilt Webapp) `GET /` answers 404,
and when `hermes update` couldn't rebuild it, 503 with that reason (a proxy's 503 has none, so it
stays busy). `/api/status` still says `auth_required: false`, so Edit Gateway offers Automatic. On
macOS loopback (`127.0.0.1`, `localhost`, `::1`), `BackendClient.discoverSessionToken` falls back
to the same-user rendezvous token that `hermes dashboard` / `hermes serve` writes beside its live
host record (`LocalRendezvousToken`: `host-serve.json` + mode-0600 `host-serve.token`, or
`host-desktop-serve.*`, inside `$HERMES_GATEWAY_LOCK_DIR`, `$XDG_STATE_HOME/hermes/gateway-locks`
or `~/.local/state/hermes/gateway-locks`, falling back to Hermes 1.0's persistent user-only
`$HERMES_HOME/webapp/session-token` when no `host-serve` record matches the loopback port,
rejecting symlinks, wrong UIDs, group/other permissions, port mismatches and dead PIDs, and never
reading `~/.hermes/.env`). When no HTML token and no
valid local rendezvous token is available (including on iOS or off loopback), Automatic propagates
`Failure.tokenNotFound` on both initial discovery and restart re-reads, and Bot Mode stops
(`.tokenWithheld`) and asks for the token instead of retrying or showing `bot.refused`: the
sidebar and the Bots page read "Bot Mode needs the session token" with the steps, and Sign In…
opens Edit Gateway, where Session token takes the token from `webapp/session-token` in the
gateway's Hermes folder (usually `~/.hermes`). Save with that sign-in lifts the stop. Before, the
app retried Automatic every few seconds and showed "Bots offline" with "The Hermes backend
answered 404.", or swallowed `tokenNotFound` on re-read into `bot.refused`.

An Automatic link reads its session token from the backend's start page (or, on macOS loopback,
its live rendezvous token file), and Hermes mints a new one each time `hermes dashboard` or
`hermes serve` starts, so one 401 to a signed-in call isn't a refusal yet. `BackendClient` (made
with `rereadsSessionToken` for Automatic links) re-reads the token once, lifts its stop even when
the same token comes back, and asks that call once again. Calls refused while the re-read runs
wait for that one read and share it, and a 401 that comes after it, before any signed-in call has
succeeded with the token it found, reads nothing more. When no token is found on re-read, it stops
with `Failure.tokenNotFound` (`.tokenWithheld` on an ungated backend, `.refused` on a gated one);
a second 401 with a token counts as refused: the backend hears about two requests and one re-read,
and then nothing, as above. Token and password links stop at the first 401. Before, one passing
401 on an Automatic link stopped every call, and the chat showed "The backend refused Bot Mode's
sign-in…" while the backend was fine.

Bot Mode's socket goes through the same stop (`BackendClient.connectGatewaySocket`): a close for
its sign-in (4401) is a 401. Hermes 1.0+ (`web_routers/chat_ws.py`) closes `/api/ws` with 4401
before `ws.accept()`, so Starlette/Uvicorn rejects the HTTP upgrade with 403 and
`URLSessionWebSocketTask` throws `URLError.badServerResponse`. On an Automatic link, either a
close 4401 or `URLError.badServerResponse` triggers one token re-read (recovering via the macOS
loopback rendezvous token on restarts, or propagating `Failure.tokenNotFound` when no token is
available); if the retried socket still fails with `URLError.badServerResponse` (or on a token or
password link on the first `URLError.badServerResponse`), one lightweight authenticated REST read
(`GET /api/sessions?limit=1`) distinguishes an auth refusal (HTTP 401 latches `isRefused` and
throws `Failure.signInRequired` -> `bot.refused`) from a transport or proxy failure such as 502
(rethrows `URLError.badServerResponse` for normal reconnect backoff). A socket that opened vouches
for its token, so a 4401 or pre-accept rejection after a later restart re-reads the token again.
Before, an Automatic link whose sign-in was refused reconnected for as long as the app ran, and
pre-accept WS 4401 looped `conn.badResponse` instead of recovering or stopping.

**A sign-in the backend would take is never left refused.** Each of these once kept "Sign-in
needed" up for good, Retry included:

- A 401 to a password sign-in clears its cookies (`_session_expired_response`), as a browser needs.
  The app keeps the saved ones: the backend may take them again (`hermes serve` came back with its
  own signing secret), and without them Retry had nothing to send. Cookies on any other answer are
  still saved.
- The call that follows a token re-read may end without a verdict (a dropped connection, a proxy, a
  cancelled connect). The next 401 then reads the token again, since `hermes serve` may have
  restarted once more. Only a second refusal in a row counts.
- A page without a token counts as withheld (`.tokenWithheld`) only once `/api/status` says Hermes
  answered, and a socket ticket's answer without a ticket refuses nothing. A Wi-Fi sign-in page
  gives both. With Bots already listed, Bot Mode keeps trying that address again by itself.
- Retry waits for a stop that is still on its way to `BackendClient` (`BotRoster.stopTrying`), so
  the stop can't land after Retry lifted it.
- Check Again on a problem's card asks the backend once, though Bot Mode is stopped
  (`BackendClient.checkSignIn`). Refused again, the stop holds; taken, Bot Mode connects. With no
  sign-in to ask with, it reads the Keychain again and still says none is saved
  (`bot.signInMissing`) when none is, never that one was refused.

Where the stop shows, as drawn:

- Settings → Setup: Bot Mode's row, Not set up with the stop's row from `docs/errors.md` §7.2
  (headline, cause and fix) and its one fix (Edit Sign-In…, Edit Backend…, Sign In…), the same
  on every device, and the stop's card at the top of Features (`ProblemCard`) with Check Again.
- Settings' gateway list, after Bot Mode stopped: the problem's status words ("Needs you ·
  Sign-in needed", "Needs you · Wrong address") in place of the address on iPhone and iPad,
  after it on the Mac (`docs/errors.md` §5.3).
- Features that need Bot Mode say "Needs Bot Mode: <the short cause>" with the cause's fix
  (`bot.featureRows`). Their pages (`BotModeSetupMessage`) take the card's headline and its fix.
- The sidebar and the Bots page show the same card: the headline, why, the fix, its button and
  "Chats still work.". Search and the connection line add nothing. With Bots already listed, they
  stay under one line with the stop's fix and Details, which open that card (`docs/errors.md` §7.2).

When signing in by itself (Automatic) fails and `/api/status.auth_required` is true, Bot Mode
stops (`.refused`), as above: Settings shows "Bot Mode can't sign in to this backend", whose
Edit Sign-In… offers the sign-ins the backend takes. The sidebar's
"Bots are offline" shows the roster's reason. Pages that run on Bot Mode show its setup where
they'd be empty (`BotModeSetupMessage`: the Board, Learned, Projects) or a Link Bot Mode… button
in their note (`BotModeLinkButton`: Memory, Apps and Tools, Set Up Push).

While the app is still asking Bot Mode how it is, such a page shows the feature's glyph and name
and one line, "Checking Bot Mode on <gateway>…", in the message's place, never a bare spinner.
The words show at once; the spinner beside them waits its half second (`Spinner`).

### 4.1a A Bot's other chats

Needs Bot Mode (§4.1) and a Hermes whose backend lists a profile's sessions
(`GET /api/profiles/sessions`). [bots-groups-skills.md](bots-groups-skills.md) §1.2b.

| State | Told by | The app shows |
|---|---|---|
| Ready | the list answers (`BotChatsSupport.supported`) | Each Bot's other chats under its row, New Chat |
| Partly set up | the route answers 404 (`BotChatsSupport.unsupported`, an older Hermes) | No chats line; New Chat disabled, with "New chats need a newer Hermes on <gateway>." Fallback: the Bot Chat |

Set up: `hermes update` on the gateway's computer. Settings → Setup lists it as "A Bot's other
chats" (`GatewaySetup.botChats`).

### 4.2 Hermes Agent

The version comes from `/api/status.version` (backend) or `/health` (gateway). A gateway too old
for the app fails to connect with `unsupportedServer` (Not set up: `hermes update`, then `hermes
gateway restart`). `GET /api/hermes/update/check` (cached by Hermes for a day; the app never
forces it; the cache is keyed by the checkout's commit, so it's fresh after an update) gives
`behind`, `can_apply` and `update_command`: an update keeps the row Ready, with "an update is
available" and the command. Docs: `getting-started/updating`.

Where `can_apply` (a git checkout), Update Hermes… updates it from the app, after a confirmation
("Hermes restarts once running chats and tasks finish"), the way the dashboard does
(`web/src/contexts/SystemActions.tsx`):

- `POST /api/hermes/update` starts `hermes update` and returns its `action_id`, or `ok: false`
  with Hermes's words when this install doesn't update itself (a desktop app bundle, Nix, a
  container). The app shows those words, without the CLI's "✗", and the command when the words
  don't already carry it.
- `GET /api/actions/hermes-update/status?lines=300` every 2 s: its lines and the step running
  now show under the section while it runs (§4.2a). The dashboard restarts along the way, so
  failed polls are expected. Bot Mode signs in
  again by itself, and each poll uses its current client. Ten minutes without an answer stops the
  follow ("stopped answering… Check Again in a minute").
- Done: only a receipt carrying the start's `action_id` counts; the route attaches the latest
  receipt, which may be another profile's run. A `success` or `partial` receipt with `followups`
  or a `user_action` is Partly set up: Update Again… finishes the follow-ups, and the person's
  own step is shown in Hermes's words (a rerun doesn't do it). Otherwise exit 0 is Ready with
  the new version, any other exit is Partly set up with the last log line and Try Again…. Not
  running with no exit code stays "updating" for 90 s (the record lags a restart), then reads
  as unknown.

`HermesUpdateStart`, `HermesUpdateStatus.outcome(actionID:)` and `HermesUpdateRun` (HermesKit)
hold these rules; `SetupCenter.updateHermes()` runs it.

### 4.2a Long jobs: their lines as they run

On Telegram, `/update` streams: `_handle_update_command` (`gateway/slash_commands.py`) starts
`hermes update --gateway` detached into `~/.hermes/.update_output.txt`, and
`_watch_update_progress` (`gateway/run_notifications.py`) polls it every 2 s and sends the new
output as code blocks at most every 4 s, then "✅ Hermes update finished." or the failure notice;
the gateway after the restart sends the last lines again. `/restart` sends "♻ Restarting
gateway…", then a notice once it's back. Hermes refuses `/update` off messaging platforms
("only available from messaging platforms"), and its desktop surface marks both `terminal`.

The app gets the same lines from the dashboard, which starts long jobs with their output in
`~/.hermes/logs/<job>.log` and tails it at `GET /api/actions/{name}/status?lines=N` (1 to 2000;
`running`, `exit_code`, `lines`; `hermes_cli/web_routers/actions.py`). The file keeps every run,
each after `=== <name> started <time> [<action id>] ===`. The app runs two of them:

| Job | Started by | Started with | Followed at | Done |
|---|---|---|---|---|
| Update Hermes | Settings → Setup → Hermes Agent, /update | `POST /api/hermes/update` | `actions/hermes-update/status` | its receipt (§4.2) |
| Restart the gateway | /restart | `POST /api/gateway/restart` | `actions/gateway-restart/status` | exit 0; any other exit failed |

- **What shows** (`GatewayJobView`): while it runs, the step running now in words that shimmer,
  the one moving thing there (`docs/chat.md` §4a), with its time counting up (the system's
  timer text); the newest 6 lines below, mono, as they arrive. Under them, Show All n Lines
  (up to 400) or Show Fewer Lines, past 6 lines, and Copy Lines, which copies them all; side by
  side, stacked at the accessibility text sizes. Then how it ended, still: "Updated to 0.22.0",
  "The update stopped (exit 1)" with "The previous version is still running.", "Hermes doesn't
  update itself here" with Hermes's words and command. The glyphs take the text's own styles
  (`.subheadline`, `.footnote`), so they grow with it.
- **Where it sits**: in a chat, a card at most 460 pt wide on the surface, its lines and command
  boxes on the chat's background; in Settings → Setup, under the section, its boxes on the
  surface. Under Hermes Agent a refused update keeps only its headline, because that section
  already shows Hermes's words and "To update, on <gateway>:" with the command; under Bot-to-Bot
  Replies, whose section shows neither, it keeps both.
- **States drawn**: running, done, refused and failed, and under an ended job priority's three:
  reset (Run at Full Priority… or the steps), restoring and restored (§4.17).
- **Lines** (`ActionLog`): only this run's, after its header (the one with the start's
  `action_id` when there is one), up to the next header. Colour codes go, and a progress line
  redrawn with `\r` keeps its last state. Once a long run pushes its header out of the tail, new
  lines continue from the overlap with the last poll. The step is the newest line marked `→`,
  `↻`, `☤` or `⏳`, without its mark, else the newest line.
- **One run, two places**: `SetupCenter` runs both jobs, so /update in a chat while Settings
  updates shows the same run, and a page opened later shows it too. Each run has a number
  (`GatewayJob.Ref`); a chat card keeps showing its own run, as it ended, after a newer one
  starts. The cards live with the chat's other command cards (local, not in Hermes's transcript).
- **From a chat**: /update and /restart are commands the app runs (`ConversationModel.runCommand`).
  Picking one from the "/" menu puts it in command mode; nothing runs until Send (the composer's
  `confirmsOnSend`). Send is the confirmation, as on Telegram; Settings asks first.
- **Not in the app**: Hermes's questions during an update. Telegram gets them as buttons through
  `--gateway`'s prompt file; the dashboard starts `hermes update` without input, so Hermes takes
  its defaults.
- **Polling**: every 2 s (Hermes's dashboard: 1.5 s; Telegram: new lines every 4 s). A restart
  that stops answering for 10 minutes, or reads not running with no exit code for 90 s, says
  so and stops following.
- **Priority afterwards**: both jobs write the gateway's launchd plist again without
  `ProcessType`, so on a Mac each result can end with Hermes at background priority (§4.17).

`ActionLog`, `ActionStatus`, `ActionRunState` and `GatewayJob` (HermesKit) hold these rules.

A feature whose method or route this gateway's Hermes doesn't have yet (the socket's -32601
"unknown method: … run `hermes update`", the dashboard's 404 "No such API endpoint") says so in
the same words everywhere: `HermesVersionGap.message` ("This needs a newer Hermes Agent on the
gateway. Update it in Settings → Setup → Hermes Agent, or run hermes update there."), which both
errors' descriptions carry, so any alert or failure line shows it. A feature with its own empty
state checks `HermesVersionGap.isMissing(error)` and shows the update steps there (the Board's
`missing`, Projects).

### 4.3 Models, providers and keys

`setup.status.provider_configured` (Bot Mode) and the usable providers in `GET /api/model/options`
(gateway). None: Not set up, "chats get no answers", Choose a Provider… (the setup flow's model
step on its own, `SetupFlowView(modelOnly:)`, which saves a key with `model.save_key` or signs in
with a device code), and `hermes model`. Ready: the default model. Docs: `integrations/providers`.

A turn that fails on its provider's credentials says so in the chat instead of Hermes's bare
error (`ProviderProblem`): the gateway protocol's `error_surface` (`layer: "auth"`, `auth_kind`,
`api_key_env`) on the turn's end or, when the agent couldn't start (Hermes 1.0), on the session's
`error` event, that event's `code: provider_not_configured`, or the API server's "Provider
authentication failed". A refused key offers Add Key… (`model.save_key {slug, api_key, profile}`
over Bot Mode; the key goes to the gateway and isn't kept on the device), a revoked sign-in offers
Sign In… or `hermes auth add <provider> --type oauth` (below), and no provider opens Choose a
Provider…. Try Again stays. Mock: a message with "key expired" or "signed out" (OpenAI Codex,
whose mock sign-in is approved on its second poll), or "agent key expired" in a Bot chat for the
agent that couldn't start.

**The key sheet** (`ProviderKeySheet`), "Key for <provider>": one secure field, then where the
key goes, "Saved on <gateway> as <VARIABLE>, where Hermes keeps its keys. Not kept on this
device.", without "as <VARIABLE>" when Hermes named none. Save is dimmed until a key is typed;
while it saves a spinner takes its place, and a refusal shows Hermes's words under the field
and keeps the key typed. On iPhone and iPad it's a medium-height sheet with ✕ to cancel and ✓ to
save. On the Mac it's a 440 pt sheet with Cancel and Save, where Return saves and Escape cancels.

The model picker lists providers Hermes reports without credentials (`authenticated: false`)
under Needs a key, with Add Key…, instead of hiding them, and a list that didn't load says why
with Try Again instead of "Loading models…".

A sign-in that expired for a provider Hermes signs in to by device code (Nous Portal, OpenAI
Codex, MiniMax, xAI: `_DEVICE_CODE_STARTERS`) offers Sign In… on the card: Hermes's device-code
flow in the browser (`POST /api/providers/oauth/<provider>/start`, then its poll), as the setup
flow does for Nous. Others (Anthropic, Claude Code) give `hermes auth add <provider> --type
oauth`.

### 4.4 Memory

`GET /api/memory`: the active provider and each provider's `status` (`ready`, `needs_config`,
`unavailable`, `missing`). An active provider that isn't ready is Partly set up: Hermes falls back
to its built-in memory by itself; the step is `hermes memory setup <provider>`. Needs Bot Mode.
The Memory page has the switches and the provider picker ([memory.md](memory.md)). Docs:
`user-guide/features/memory-providers`.

The Memory page marks a provider in use that isn't set up ("Honcho · not set up") and gives
its command. A provider that needs its settings (`needs_config`) opens Set Up from the provider
list (iPhone, iPad) or Set Up a Provider (Mac): Hermes's own fields for it (`GET
/api/memory/providers/{name}/config`: secrets, text, choices, switches, numbers, each shown or
hidden by its `when` as Hermes does), saved with `PUT …/config` (only what changed; an empty
secret is left as it is). A key can repeat: a provider may declare one field per mode under the
same key (Hindsight's `api_url` and `api_key`). Hermes trims keys and drops an empty one, lists
every field, reads a `when` against the last field with that key and saves the last one shown
(`_normalize_memory_provider_schema`, `_write_memory_provider_config_values`), so the form shows
one row per key, the last one whose `when` holds. Mock: Mem0 needs its key; saving one makes it
ready.

An `unavailable` provider offers Install… (Install a Provider on the Mac). Its sheet first lists
what Hermes will run on the gateway, from the provider's plugin (the config route's `setup`:
`pip_dependencies`, installed with `hermes pm install`, and each `external_dependencies` install
command), through `VisibleText` as approvals are. Install runs them with `POST …/{name}/setup`
(body `{"values": {}}`). Hermes answers only when they're done (five minutes a command at most),
so the request waits up to ten minutes. A proxy's 502 or a timeout before then is followed by
re-reading the provider every 5 s, for up to six minutes, until `setup.dependencies_installed`.
Then:

- Installed, needing its settings: Set Up… opens the settings form.
- Installed and ready: Use <provider>.
- A step failed: the failed commands with Hermes's output, Try Again, and `hermes memory setup`.
- Its packages are in place but it's still unavailable: says so, with `hermes memory setup`.

A provider Hermes can't find (`missing`) gives `hermes memory setup`. Mock: Hindsight installs in
about 4 s and then needs its key in Cloud mode; its form repeats `api_url` and `api_key` per mode,
as Hindsight's schema does. `POST /api/mock/memory/install {"fails": true}` makes its `uv` step
fail.

A provider that signs in with OAuth (Honcho) signs in on the gateway with `hermes memory setup
<provider>`: Hermes has no dashboard route to start that sign-in, and its settings route leaves a
key an OAuth token holds as it is (`_write_provider_honcho`), so the app's form can't replace it.

### 4.5 Apps and Tools, MCP

Its page ([connections.md](connections.md)) shows sign-ins that expired, MCP servers that fail
(with Update API Key, Test Again, Sign In) and plugins. Needs Bot Mode.

A built-in toolset that's on but has no key (`GET /api/tools/toolsets`, `configured` false;
Hermes leaves its tools out) reads Needs a key on <gateway>, with an Add a Key… row under it: the
providers that take a key (`GET /api/tools/toolsets/{name}/config`, leaving out the Nous-managed
rows), the picked one's fields, and Save, which writes them to the gateway's `.env` (`PUT
…/{name}/env`, only the toolset's own variables) and makes that provider the one in use (`PUT
…/{name}/provider`). The section's footer also gives `hermes tools`. Mock: image generation and
the browser have no keys; saving Browserbase's or FAL's makes them ready.

When `connectors.list` says `available: false`, the Apps tab tells Hermes's three reasons apart:
apps turned off in config (`tools.connectors`, read with `GET /api/config`; Turn On writes
`tools.connectors.enabled: true`, or `hermes config set tools.connectors.enabled true`), signed in
to Nous without apps in the plan (`GET /api/providers/oauth`, `nous` logged in; the docs), or not
signed in (Sign In to Nous).

### 4.6 Undo for Files (checkpoints)

`GET /api/config` → `checkpoints.enabled` and `terminal.backend`. Off: Not set up, Turn On
(`PUT /api/config`, as the Checkpoints sheet does, [checkpoints.md](checkpoints.md)) or `hermes
config set checkpoints.enabled true`. On, with commands running in docker, modal or another
container: Partly set up, no checkpoints there, `hermes config set terminal.backend local`. Docs:
`user-guide/checkpoints-and-rollback`.

### 4.7 Search

Bot Mode online: Ready, unless `/api/status.fts_rebuild` says the index is rebuilding (Partly set
up, results may be missing). Without Bot Mode: Partly set up, search finds chats by their titles,
and its line says why (not linked, a sign-in, or not answering); a failed full-text search shows
title matches with the reason ([search.md](search.md) §5). Docs: `user-guide/sessions`.

### 4.8 Board

`GET /api/plugins/kanban/workflow`: 404 "Plugin not found" means `kanban` is in
`plugins.disabled` (Not set up, Turn On: the app removes it from the list with `PUT /api/config`,
and the routes come back without a restart; or `hermes plugins enable kanban`); any other 404 is
a Hermes without the Board (`hermes update`). With the Board on and `/api/status.gateway_running`
false, cards wait in Ready (Partly set up, `hermes gateway start`). Docs:
`user-guide/features/kanban`.

The Board screen tells them apart itself, with Turn On for a Board turned off, the update step
for a Hermes without it, and Bot Mode's setup without Bot Mode ([board.md](board.md) §8).

### 4.9 Projects

Bot Mode, and `projects.*`; -32601 means an older Hermes (`hermes update`). All Projects and a
project's home show Bot Mode's setup without it and the update step on an older Hermes
([projects.md](projects.md) §7). Docs: `user-guide/desktop`.

### 4.9a Skills

Skills lists the skills that are on without Bot Mode (`GET /v1/skills`). Bot Mode adds the skills
that are off and a switch on each (`GET /api/skills`, `PUT /api/skills/toggle`,
[bots-groups-skills.md](bots-groups-skills.md) §3). `GatewaySetup.skills`, listed under Features.

| State | Told by | The app shows |
|---|---|---|
| Ready | Bot Mode online | "Lists every skill and turns them on or off." |
| Checking | Bot Mode connecting | Checking… |
| Partly set up | Bot Mode not linked or stopped | "Link Bot Mode to see skills that are off and turn skills on or off.", fallback "Skills lists the skills that are on.", Bot Mode's fix (Link Bot Mode… or its own), its steps when not linked |

Skills itself shows the same row (iPhone) or card (iPad, Mac) below Tools and Apps while Bot Mode
isn't linked. A Hermes older than 0.23.6 can't list skills without Bot Mode (`skill.listOld`):
Link Bot Mode… or update Hermes. Docs: `user-guide/desktop`.

### 4.10 Learning and tidying

`GET /api/curator` → `enabled`, `paused`. Turned off in config: Partly set up, Hermes still learns
skills but nothing tidies them; Turn On writes `curator.enabled: true` (`PUT /api/config`), or
`hermes config set curator.enabled true`. Paused: Resume (`PUT /api/curator/paused`), or `hermes
curator resume`. Docs: `user-guide/features/curator`.

The Learned page's Tidying card says "Tidying is off" while the curator is off in config, its
switch turns it on, and Tidy Up Now waits for it ([learned.md](learned.md) §9).

### 4.11 Scheduled tasks and delivery

Tasks run in the messaging gateway's scheduler: `/api/status.gateway_running` false means they
don't run (Not set up: `hermes gateway start`, `hermes gateway install` to keep it running).
Active tasks from `GET /api/jobs` whose results didn't arrive (`last_status: delivery_failed`,
`last_delivery_error`) make it Partly set up, with Hermes's reason and `hermes gateway setup` for
the platform they deliver to; tasks whose last run failed (`error`, `blocked_config`) or didn't
start (`last_fire_error`) too, since each tries again at its next run. Tasks shows the same on
each task ([tasks.md](tasks.md) §6). Docs: `user-guide/features/cron`.

### 4.12 Group chats

Needs Bot Mode, the room service (`groups.capabilities.driver`), at least two Bots, and
`dashboard.turn_isolation` off: with it on, Hermes refuses members' turns (4121) and requeues them
forever, so rooms never answer. Turn isolation on: Not set up, Turn Off Turn Isolation (after a
confirmation that says what isolation is for) writes `dashboard.turn_isolation: false` with `PUT
/api/config`; or `hermes config set dashboard.turn_isolation false`. An older Hermes without
`groups.*` ("unknown method"): Not set up, update Hermes. No driver: Not set up, restart Hermes's
backend. A check that failed: Can't check, "Hermes didn't answer about group chats.", never Not
set up. One Bot: Partly set up. Docs: `user-guide/bot-mode`.

### 4.13 Notifications and the push plugin

The permission (`UNUserNotificationCenter`), and on iPhone and iPad the gateway's push plugin
reached through Bot Mode (`PushCenter.GatewayState`). Off in Settings: Open Settings. Not asked yet:
Turn On Notifications. No plugin: Set Up… on the Notifications page, or `hermes plugins install
vburojevic/hermes-app-push --enable` and `hermes gateway restart`. The plugin there but this iPhone
not on its list (`status.registered` false, for want of permission or a push address from Apple):
Not set up, with the reason. A gateway this iPhone stopped (Stop Notifications on its detail page):
Not set up, "You stopped notifications from <gateway>.", with Set Up…, which clears the stop and
registers again, the sheet waiting on its check rather than offering an install the gateway already
has, and closing when the check ends offline, not set up or with an error, so the row says why with
Check Again; the row keeps the stop across checks and relaunches until then
([notifications.md](notifications.md) §1.2). On the Mac a stopped gateway reads the same and
keeps the stop the same way: its checks ask the gateway nothing, its requests stay off the Dock and
its chats post no notifications until Set Up…, which checks again. A relay problem: Partly set up,
the app still reaches you while it's open. Every gateway row that isn't on has Check Again, except
one whose Bot Mode refused its sign-in: Not set up, "Needs Bot Mode, which needs you to sign in
again.", with Edit Sign-In…. On an Offline row, Check Again asks Bot Mode to reconnect now and
checks once it's back or 8 s have passed; a Bot Mode stop stays until its own fix
([notifications.md](notifications.md) §5). With push on, a plugin missing, older or turned off in
some Bots, or a restart still to do, is Partly set up in the plugins page's words (`AppPluginStatus`, [plugins.md](plugins.md) §2); an update whose pin
adds access reads "An update asks for more access" until the person allows it. Board work's Live
Activity (iPhone and iPad) needs push plugin 1.5.0 or later: with an older one, push on and Live
Activity and Board work on, the gateway's row on the Notifications page reads "Push on. Board work
needs a plugin update." with Update…, which opens the plugin's review, once the app pins 1.5.0
(`AppPushClient.offersBoardWorkUpdate`); before that the row reads "Push on". The fallback: turn
Live Activities and every other notice keep working, and Board work starts none
([notifications.md](notifications.md) §4.3, §5). Hermes Agent 0.23.3
and newer run a plugin command only in a session, so the checks run in the gateway's Bot Chat there;
without one, every check read Can't check ([notifications.md](notifications.md) §1.2). The Mac
notifies while the app runs and needs no plugin. Installing the plugin is [plugins.md](plugins.md)
§2; [notifications.md](notifications.md) §5 has the page.

### 4.14 Widgets

The `widget` tool in the gateway's toolsets (`WidgetStore.isAvailable`). Without the plugin:
Partly set up, Hermes sends lists, numbers and choices as text; the row opens the plugin's review
to install it (`pluginReview`, [plugins.md](plugins.md) §2.1), or `hermes plugins install
vburojevic/hermes-app-widgets --enable`. Missing, older or turned off in some Bots: Partly set up,
with the plugins page's words, and the page lists each profile; an update that asks for more access
shows its consent card there. A tool list that couldn't be read is Can't check, "Couldn't check
widgets on <Bot>" with the cause ([errors.md](errors.md) §13.3), never Not set up.
[widgets.md](widgets.md) has the rest.

### 4.15 Permissions on this device

`DeviceSetup`: the microphone (`AVAudioApplication.recordPermission`), the camera on iPhone and
iPad (`AVCaptureDevice.authorizationStatus`), adding to Photos on iPhone and iPad
(`PHPhotoLibrary.authorizationStatus(for: .addOnly)`), and Face ID, Touch ID or the passcode
(`LAContext`), which confirms widget approvals. Not asked yet is Ready ("Hermes asks the first
time…"): the app asks where the feature starts, never from Setup. Denied: Not set up, what it
stops and what still works, Open Settings (the app's page on iPhone and iPad, the privacy pane on
the Mac). Face ID turned off for Hermes: Partly set up, the passcode stands in. No passcode: Not
set up.

Where they're used: the microphone alert has Open Settings on every platform and covers voice
messages; the attachment camera checks access first and says how to turn it on; the connection
banner offers Open Settings when Local Network, Wi-Fi or Mobile Data is off for Hermes; Photos
and Camera say when the model can't read pictures; the viewer's Save says when Photos is off for
Hermes, with Open Settings, and Share still works. Widget approvals without Face ID, Touch ID or
a passcode: [widgets.md](widgets.md).

### 4.16 Voice and audio

Talk, Listen and voice messages, per gateway and per Bot (`VoiceSetup`, one per gateway,
`workspace.voiceSetup`; the rules are `VoiceSetupRules` in HermesKit, tested in
`VoiceMediaTests.swift` and `VoiceLiveTests.swift`). Read from `GET /api/config?profile=` (the
speech, transcription and `voice.*` settings), `GET /api/env?profile=` (which keys are set, by name
only), `GET /api/audio/voice-live/status`, `GET /api/audio/voice-live/gemini/models`, `GET
/api/audio/voice-config` (its verdicts, never its keys) and `GET /api/providers/oauth` (the
sign-ins). A provider has what it needs when its key is set, when voice-config hands out its
settings (`direct`: Hermes does that only with credentials, a key from `hermes auth add` or a Nous
subscription's included), or when a sign-in covers it: xAI's speech and voice messages work through
the xAI Grok sign-in (`xai-oauth`) with no `XAI_API_KEY`, so the app never asks for a key the
gateway doesn't need. Transcribing as you speak takes a key of its own (Hermes: "API key only"),
and its row says so.

| Feature | Ready | Partly set up (and the fallback) |
|---|---|---|
| Talk | A live voice engine can take the call ("Auto · GPT-Live, 2 of 4 engines"), or mode is Hermes Voice. The count leaves out an engine whose key was refused and a Gemini key with no live model | Hermes Voice answers, in the gateway's voice or the device's: Hermes's reason for no live voice, a rejected key or a Gemini key with no live model. On Auto the next ready engine answers instead, by name. Also a Gemini model list that can't be read (calls still use Gemini Live) and Nous-credit calls |
| Listen | The speech provider has its key or a sign-in that covers it ("ElevenLabs · Adam", "xAI") | Replies are read in the device's voice; also after a read fails on the gateway, in a sentence |
| Voice messages | The transcription provider has its key or a sign-in that covers it, or needs none | The device transcribes; only "heard no words" needs the gateway |
| Transcribe on the gateway (only while chosen) | "OpenAI, as you speak" (voice-config `stt.streaming`) | Calls transcribe on the device: the provider can't stream, its key is missing (Add Key…; with the xAI Grok sign-in: "the xAI sign-in doesn't cover transcribing as you speak, which needs XAI_API_KEY on the gateway"), `stt.streaming` is off (Turn On), or a call just failed |
| Hey Hermes (only while on, the gateway's own) | Listening, or the gateway's own microphone listens (`wake.status`) | Waiting for charging (iPhone, iPad); another device is listening. Not set up: off on the gateway (Turn On, `wake.start {persist: true}`), kept for another surface, or no engine (Hermes's hint) |

Without Bot Mode, while the gateway is out of reach, or on a Hermes too old to answer, all three
say Can't check (Hey Hermes too on a Hermes without `wake.*`). Fixes: Add Key… (`PUT
/api/env?profile=` or `PUT /api/config?profile=` for `voice.<section>.api_key`, sent once, pinned by
`VoiceKeyDestination` and allowlisted by `VoiceKeyValidation`, never kept or logged; a refusal
shows Hermes's reason), Sign In with ChatGPT… / Sign In with xAI… (device-code OAuth) and Choose a
Voice…. The steps are `hermes config set OPENAI_API_KEY <your key>` and `hermes config set
tts.provider edge` (with `-p <bot>` for a Bot). Each row in Settings → Setup opens Voice & Audio,
except Talk, which opens its own checks page (below). Talk, the Listen player and the chat show a
`SetupNote` with Set Up… when they fall back. [voice.md](voice.md) §6.1 has the rest.

**Talk with live voice** (`LiveVoiceSetupPage` in `SetupOverviewView.swift`, designed as
`setupLiveVoice`, `setupLiveVoicePage` and its `NotSetUp`, `KeyRejected` and `Ax5` frames in
`screens/iphone/setup.elyx`, `ipadSetupLiveVoice` in `screens/ipad/setup.elyx`, `macSetupLiveVoice`
and `macSetupLiveVoiceLargest` in `screens/mac/setup.elyx`): `VoiceSetup` folds `VoiceSetupRules`'s
live call status into the single `voice.talk` row under Voice & Audio, reading the mode, engine and
ready count ("Auto · GPT-Live, 2 of 4 engines"), and opening the checks below. Read from `GET
/api/audio/voice-live/status`, `GET /api/audio/voice-live/gemini/models` and
`voice.voice_chat_mode`. Its page opens with a summary card carrying Open Voice & Audio, Check
Again and Learn More, followed by Prerequisites, Engines (`setupRowLiveEngine` /
`setupRowLiveEngineMac`, in Auto's order) and On This `<device>` (Microphone). When Bot Mode is
disconnected, `/api/audio/voice-live/status` returns 404 or fails to read (`VoiceLiveEnginesState`),
the page shows that state on Bot Mode instead of manufacturing four "Not set up" engine rows.

| Row | Ready | Partly set up | Not set up / Can't check | Fix and manual steps |
|---|---|---|---|---|
| Bot Mode | Linked, and live voice status answers | | Not set up: gateway only, or 404 (older Hermes). Can't check: status read failed | Set Up Bot Mode…, `hermes update` + `hermes gateway restart`, Check Again |
| Hermes version | Supports all four live voice engines (`listsEngines`) and `/release` | Legacy v1.0.2 (`!listsEngines`, GPT-Live only), or a Nous-credit session observed without `/release` support (pre-1.0.4) | | `hermes update`, `hermes gateway restart` |
| Live voice mode | A ready engine, or Auto with one ready | Auto with nothing ready (falls back to Hermes Voice) | Hermes Voice (`chained`) | Mode picker (`PUT /api/config`), `hermes config set voice.voice_chat_mode auto` (or `gpt-live` on legacy) |
| GPT-Live | Runs on ChatGPT sign-in or an OpenAI API key | Nous credits only (billed per second), or a 502 `api_key_rejected` key | No sign-in, key or Nous credits | Sign In with ChatGPT…, Add/Replace `OPENAI_API_KEY`…, `hermes config set OPENAI_API_KEY <your key>`, `hermes auth add openai-codex` |
| Grok Voice | Runs on xAI sign-in or `XAI_API_KEY` | A 502 `api_key_rejected` key | Neither | Sign In with xAI…, Add/Replace `XAI_API_KEY`…, `hermes config set XAI_API_KEY <your key>`, `hermes auth add xai-oauth` |
| Gemini Live | Runs on `GEMINI_API_KEY` with models available | Rejected key, `/gemini/models` read failed, or key reaches no Live model | No key | Add/Replace `GEMINI_API_KEY`…, `hermes config set GEMINI_API_KEY <your key>` |
| ElevenLabs | Runs on `ELEVENLABS_API_KEY` | A 502 `api_key_rejected` key | No key; Auto never picks it | Add/Replace `ELEVENLABS_API_KEY`…, `hermes config set ELEVENLABS_API_KEY <your key>` |
| Microphone | Allowed (or not asked yet) | | Denied | Open Settings |

A 502 `api_key_rejected` response is tracked per `(profile, engine)` in `LiveKeyRejectionStore`,
reads "Replace `<KEY>`…" in the engine row, Voice Settings and Talk (`docs/voice.md` §4.1a),
persists across automatic background refreshes, and clears when the person taps Check Again (or
pulls to refresh Setup) or repairs that engine's key or sign-in. With no live engine ready, Talk
falls back to Hermes Voice and the summary row says so.

### 4.17 Priority (the gateway's Mac)

On macOS, launchd runs a LaunchAgent with no `ProcessType` as a background job (`launchctl print`
says "spawn type = daemon"; older notes say "background"): the system throttles its CPU and I/O,
so when the Mac is busy Hermes answers late or not at all while the person's apps carry on (`man
launchd.plist`, ProcessType). `Interactive` gives a job the limits apps have, none. Hermes writes
its gateway plist without one, and writes it again (still without) on `hermes gateway start`,
`restart`, `install` and `hermes update`, whenever the file differs from the one it generates
(`refresh_launchd_plist_if_needed`, which compares all of it but `PATH`); it never writes a
dashboard's plist. The gateway itself (`hermes gateway run`) and `launchctl kickstart` leave the
file alone. So the app's own Update Hermes, /restart and Plugins' Restart Gateway reset it, and the
app puts it back afterwards (below). The cause is in Hermes Agent: `generate_launchd_plist`
(`hermes_cli/gateway_launchd.py`) writes no ProcessType, and `refresh_launchd_plist_if_needed`
counts one added by hand as a difference to undo. Upstream: issue #72210, PR #72211 (open, not
merged); until it's in, the app puts it back only after its own runs.

- **Read:** `/app-push host` (push plugin 1.3.0, `hostinfo.report`) lists Hermes's launchd jobs on
  the gateway's Mac: its gateways (`ai.hermes.gateway*`), the `ai.hermes.*` jobs that run a
  dashboard or a proxy in front of one, and the job the plugin itself runs in
  (`XPC_SERVICE_NAME`). For each: the plist's ProcessType, the spawn type launchd loaded it with,
  its pid and priority. It runs in the dashboard (the command goes through Bot Mode), so it reports
  the whole Mac, not its own process. A job is throttled when it's loaded as anything but
  interactive, or when its plist no longer says Interactive: launchd keeps running a job as it
  loaded it, and Hermes's update reloads the gateway only once the old one has drained
  ("reload deferred to a transient launchd job"), so right after an update the gateway still
  runs at full priority while its next start won't (`losesPriorityAtNextStart`: "From its next
  start, macOS runs Hermes…", "It runs at full priority until then.").
- **States:** Ready on other systems and when every job is interactive. Partly set up while a job
  is throttled ("macOS runs Hermes on <gateway> as a background job, so when the Mac is busy it
  answers late or not at all"), with one Terminal step per job (`plutil -replace ProcessType
  -string Interactive <plist> && launchctl bootout …; launchctl bootstrap …`) and, for a gateway,
  that updating writes it again. A job whose plist already says Interactive only needs a reload.
  Can't check without the plugin, on an older plugin (with the update step) or when it doesn't
  answer. Needs Bot Mode.
- **Fix, on the Mac, for a gateway on this Mac:** Run at Full Priority…, after a confirmation
  (replies in progress stop; Bot Mode reconnects). The plugin's `machine_id` (a hash of the Mac's
  hardware id, `GatewayHostReport.machineID`) says it's this Mac; with an older plugin, the
  gateway's address resolving to one of this Mac's addresses does, and the app reads the jobs
  itself (`LocalLaunchJobs.report`). Each throttled job gets `ProcessType Interactive` (inserted as
  text, so Hermes's comments stay) and is reloaded with `bootout` and `bootstrap` (`kickstart`
  doesn't read the plist again), dashboards first and the gateway last. A job that still runs at
  full priority only gets the plist (its Terminal step too): nothing restarts. Only `ai.hermes.*`
  jobs whose plist is in `~/Library/LaunchAgents` are touched, whatever the report says.
- **After the app's own update or restart** (Settings → Setup, /update, /restart; §4.2a; and
  Restart Gateway in Apps and Tools → Plugins, which has no result of its own and waits for
  `gateway-restart` to finish): once it's done (any end but a failed update), the app reads
  `/app-push host` again as soon as Bot Mode is back, every 10 s for up to two minutes while the
  dashboard restarts.
  - **On this Mac, when the read before the run saw the gateway at full priority**, the app puts it
    back by itself, the way Run at Full Priority does, without asking again: the person had it
    there, and the run they started is what took it (a run started while Bot Mode's first read is
    still on its way waits for it). Only the gateway's job (Hermes never writes a dashboard's
    plist): the plist alone while it still runs at full priority, otherwise a reload.
    When Hermes's own deferred reload loads it first, it has already read the edited plist, so that
    counts. The result says "Putting Hermes back at full priority" (`PriorityRestoreView`), then
    "Put Hermes back at full priority, as it was", and a read after it.
  - **Otherwise** (another Mac, already throttled before, or the putting back failed) the result
    says so in one line under how it ended (`PriorityResetView`, in Setup and on the chat card):
    "Updating reset Hermes to background priority" ("Restarting reset…"; "Hermes still runs at
    background priority" when the read before the run already said so) with Run at Full Priority…
    beside it on the gateway's own Mac, otherwise the same Terminal steps as the Priority row. What
    it means is its help and VoiceOver hint. It follows the reads, so the fix takes it away.
- **The update's confirmation** says it up front on a Mac gateway (a report from `darwin` with a
  gateway job): "Updating resets Hermes to background priority on <gateway>. The app offers to
  restore it when it's done.", or on this Mac at full priority "…on this Mac. The app puts it back
  when it's done." (`GatewaySetup.updateConfirmation`).
- **Beside Settings, on the Mac** (`macPriorityNotice`): while the gateway runs throttled (or will
  from its next start) and Bot Mode is online, one line in the sidebar's footer, above the
  connection and Settings: the warning glyph, "Background priority" ("Priority drops at next
  start", `macPriorityNoticeNextStart`), Fix… (ink) and × (Not Now). The words and glyph are
  `.subheadline` (11 pt on macOS), × is `.caption2.bold()` in a 20 pt square that brightens under
  the pointer, and all of it grows with the text size. It never wraps: the words truncate and
  Fix… and × never do, so it can't change the window's layout at any sidebar width or text size.
  The words' help is the headline, what it means and the cause ("Hermes runs at background
  priority. When <gateway> is busy, Hermes answers late or not at all. Hermes Agent writes its
  plist without it on every restart and update; the fix is hermes-agent pull request 72211.");
  VoiceOver reads the headline, then what it means. Fix…'s help is "Run at Full Priority…" on
  this Mac, where it asks first (`macPriorityConfirm`), and "Show the steps in Settings → Setup"
  for another, where it opens them; ×'s is "Not Now". While Run at Full Priority restarts
  Hermes's services, the line is the `Spinner` (after 0.5 s; still with Reduce Motion) and
  "Restarting Hermes's services", which VoiceOver announces (`macPriorityNoticeRestarting`).
  When it worked, the line says "Put Hermes back at full priority, as it was" with a green check
  for 4 s, then goes (`macPriorityNoticeRestored`); where it truncates, its help is the sentence.
  Not Now puts it away on this Mac until a read sees the gateway at full priority again, so it
  comes back only after something resets it, never on a timer. The Mac reads `/app-push host`
  when Bot Mode connects (at most hourly), so the line doesn't wait for Settings. The iPhone and
  iPad keep it to Setup and the job results: they can't fix it.

### 4.18 Bot-to-Bot replies

Hermes 0.22 runs `message_agent`'s delivery (`… bot_mode_dm.py --run-delivery …`) as a background
process of the sender's chat without `persist_on_release`, so when the dashboard reaps that chat
(its turn ended while no app was connected) the delivery dies, and the receiving Bot's reply with
it. Upstream: issue #134898, PR #136220. Bot-to-Bot itself needs nothing set up, so the app doesn't
probe or guess from the version: it reads the deliveries it already lists in `process.list`
([background-processes.md](background-processes.md)), and `DeliveryProtection` records per gateway
whether they carried `persist_on_release: true`, on which Hermes version (a new version clears it).

- No row until a delivery has been seen on this version.
- Ready once a protected one was: "A Bot's reply to another Bot survives the sender's chat
  closing."
- Partly set up after an unprotected one: "On this Hermes, a Bot's reply to another Bot can be
  lost when the sender's chat closes before it", with the fallback that keeping the app open
  avoids it, and Learn More on the upstream PR. Once `DeliveryProtection.botDeliveryFixedIn` names
  the release with the fix and the gateway is older, Update Hermes… (§4.2) and its command join
  it. No source-patch steps: the app doesn't suggest editing Hermes.

### 4.19 Passwords

`vault.sources` on Bot Mode's socket ([web.md](web.md) §1). Needs Bot Mode. Hermes's own vault
always works, so Passwords is Ready once Bot Mode is up: the detail names the sources in use
("Hermes vault and 1Password"). A manager whose CLI isn't on the gateway (`installed: false`) adds
its step without counting as something to set up: "To use your Bitwarden logins, install its CLI
(bw) on Studio Mac, then sign in to it there once:" `npm install -g @bitwarden/cli` (1Password:
`brew install 1password-cli`). A Hermes from before Passwords (-32601) is Not set up with "Needs a
newer Hermes Agent on Studio Mac." and `hermes update`. The page itself opens from the row
(Passwords on iPhone and iPad, Open the Passwords Tab on the Mac). Docs:
`user-guide/features/credential-vault`. Mock: `POST /api/mock/vault {"bitwarden": "unlocked"}`,
`{"onepassword": "missing"}`, `{"older": true}` ([web.md](web.md) §10).

### 4.20 Browser

`GET /api/config` (the `.config` read) and Bot Mode ([web.md](web.md) §5): where Hermes browses is
read and written on the backend, so Browser needs Bot Mode. Once read it's Ready, with the place
new chats use as the detail ("A browser on Studio Mac", "With your logins on Studio Mac", "In the
cloud · Browserbase"); the row opens the Browser page (Open Apps & Tools on the Mac). Docs:
`user-guide/features/browser`.

With **In this app** (`browser.extension_control.enabled`, [web.md](web.md) §6) it's Ready ("In
this app") until a chat's registration is refused, then Partly set up, with the fallback "Meanwhile
Hermes browses with its own browser on Studio Mac." and what would fix it
(`GatewaySetup.inAppBrowser`): **needs a newer Hermes Agent** (`hermes update`); **needs a sign-in**
(Bot Mode with Automatic sign-in: Hermes lets only a signed-in client drive its browser, so the
steps add the dashboard's username and password to `~/.hermes/.env` there and sign in with them in
Edit Gateway); **needs the gateway's key** (`API_SERVER_KEY`); **the key was refused** (check it in
Edit Gateway); **turned off** on the gateway though the page says In this app (choose it again);
anything else in Hermes's words. A refusal for a chat Hermes doesn't know yet stays Ready: the next
turn registers again.

### 4.21 Bot Screen

`display.status {profile}` (backend socket, `tui_gateway/methods_display.py`;
`tools/bot_desktop/runtime.py` `DesktopStatus`): a Bot's own desktop on the gateway, shown in the
Inspector's Screen tab ([inspector.md](inspector.md) §2.6). Hermes offers it only on Linux hosts:
macOS and Windows already have a display, so there's no row and no Open Screen there
(`supported: false`), nor on a Hermes without `display.*`.

| State | Told by | The app shows |
|---|---|---|
| Not set up | `installed: false` | "Lab needs TigerVNC and the Xfce core to give a Bot its own screen.", the `install_command` Hermes reports (else `hermes computer-use screen install`), then `hermes computer-use screen start` |
| Ready | `installed: true` | "Each Bot can have its own screen on Lab, which you can watch and take over." |

Each Bot starts its own screen, so stopped isn't a setup state on the row; the Screen tab shows it
(`GatewaySetup.screen`): Start Screen (`display.start`, refused in `runtime.start()`'s words), or
`hermes -p <profile> computer-use screen start`; a `blocker` (memory, a sandbox image without the
desktop) is shown in Hermes's words with no Start. Installing from the app (`display.install`) asks
for the host's sudo password through a server request and isn't built, so the app gives the line
to run. Docs: `user-guide/features/bot-screen`.

### 4.22 Hidden Suggestions sync

`HiddenSuggestionsSync` (HermesKit, `Plugins/PluginAnswers.swift`, tested in
`HiddenSuggestionsSyncTests.swift`), shown by `DeviceSetup` under On This Device: whether plugins
hidden from Suggested ([plugins.md](plugins.md) §9.3) reach the person's other devices. Nothing on
the gateway takes part; it needs the build's iCloud key-value entitlement (the app reads
`HermesICloudKeyValueSync` in Info.plist) and iCloud on this device
(`FileManager.ubiquityIdentityToken`, read again with each check).

| State | Told by | The app shows |
|---|---|---|
| Ready | The build has the entitlement and iCloud is on | "Synced with your other devices through iCloud." |
| Partly set up | The build has the entitlement; iCloud is off or signed out here | "iCloud is off or signed out on this device.", the fallback, and the step: in Settings (System Settings on the Mac) → your name → iCloud, sign in, then turn on Hermes under Saved to iCloud |
| Ready | The build has no iCloud entitlement | "This version of Hermes keeps them on this device.", the fallback, no steps |

The fallback is the same for the last two: "Plugins you hide stay hidden on this device only."
Without the entitlement the row is Ready, so it doesn't count as something to set up: hiding works,
and nothing on the device can make it sync. There's no fix button: iOS and macOS have no link to
iCloud's settings. Builds without the entitlement (the Mac's Debug builds) always read as the last
row; iPhone and iPad builds carry it, so a simulator signed out of iCloud reads Partly set up.
With `-HERMES_SETTINGS_SETUP device.hiddenSuggestions` the row's page opens straight away.

### 4.24 Access

`GatewaySetup.access` (HermesKit, tested in `GatewayAccessTests.swift` and
`AccessSignInTests.swift`), shown by `GatewaySetup` for a gateway with Access settings or one an
access gateway or proxy turned away ([connecting-and-voice.md](connecting-and-voice.md) §11).
Hidden for every other gateway.

| State | Told by | The app shows |
|---|---|---|
| Ready | Access settings saved, the gateway answers | What's set ("Service token", "Browser sign-in", "Certificate", "Service token, certificate", "2 headers", "Browser sign-in, 1 header"), Edit Access… |
| Not set up | An access gateway turned the app away (`signInNeeded`) | Its line, Edit Access…, and the steps: choose Browser sign-in and sign in on its page, or create a service token in the access gateway's dashboard and enter it in Edit Gateway → Access |
| Not set up | Browser sign-in is chosen and nobody signed in (`signInNeeded`), or the sign-in ran out (`signInExpired`) | Its line ("Sign in again to reach …"), Sign In…, and the step: choose Sign In… in Edit Gateway → Access and sign in on the access gateway's page |
| Not set up | It refused the token sent (`tokenRejected`) | Its line, Edit Access…, and the steps: check the token hasn't expired and a policy allows it, then enter it again |
| Not set up | It refused a request that carried only extra headers (`headersRejected`) | Its line, Edit Access…, and the steps: check which headers the access gateway expects and that their values are current, then check the names under Extra headers and enter their values again |
| Not set up | A proxy wants a client certificate and none is set (`certificateNeeded`) | Its line, Edit Access…, and the steps: get a .p12 or .pfx for this device, then import it under Client certificate |
| Not set up | The proxy refused the certificate (`certificateRejected`) | Its line, Edit Access…, and the steps: ask for one the proxy accepts, then replace it |
| Not set up | The proxy refused a certificate that ran out (`certificateExpired`) | "The certificate expired", Edit Access…, and the steps: ask for a current one, then replace it |
| Unknown | The gateway is offline | "Service token. Can't check until … answers." |

Access is checked before Hermes's key, so a sign-in page never reads as a wrong key. A certificate
refusal is told apart from a dropped connection as
[connecting-and-voice.md](connecting-and-voice.md) §11.2 says.

### 4.25 Chats on the gateway

`GatewaySetup.relay` (HermesKit, `Setup/SessionRelay.swift`, tested in `SetupTests.swift`
`GatewayRelayTests`), from `/api/status` `session_relay` (Hermes Agent 1.0,
`hermes_cli/web_server_session_relay.py` `SessionRelay.snapshot`: `mode`, `state`, `reason`). It
says where Bot Mode's chats run: Hermes 1.0's backend relays them to the gateway, and closes a new
socket with 4513 while the gateway can't take it ([errors.md](errors.md) §7.5). The row
(`bubble.left.and.bubble.right`) sits after Bot Mode under Hermes on the gateway, and is hidden for
an older Hermes, which doesn't send `session_relay`, and while Bot Mode isn't linked.

| State | Told by | The row says | Its page says |
|---|---|---|---|
| Ready | `state: ready` | "Chats run on <host>'s gateway" | "Chats run on <host>'s gateway." |
| Starting… | `state: starting`, or `unavailable` with a `gateway_starting:` reason other than `deadline` | "Starting Hermes"; fallback "Chats open as soon as it's running." | "Hermes is starting its gateway on <host>." |
| Not running | `state: unavailable` with any other reason | The reason's line: "Stopped, couldn't restart" (`runtime_exited`, `runtime_start_failed`), "Hermes is updating" (`update_paused`, `gateway_draining`), "A different version" (`protocol_mismatch`), otherwise "The gateway isn't running"; fallback "Chats you already have stay on this <device>." | "<host>'s gateway stopped and couldn't restart, so Bots can't answer." (stopped), otherwise "<host>'s gateway isn't running, so Bots can't answer." |
| Partly set up | `mode: local`: the backend runs chats itself | "Running in Hermes's backend for now"; fallback "Chats still work, without what only the gateway gives them." | "<host>'s gateway isn't running, so chats run in Hermes's backend for now." |

Not running and Partly set up give the step "On <host>, start the gateway:" `hermes gateway
start`, with Copy, and count as things to set up; Starting doesn't. While it says Starting,
`SetupCenter` reads `/api/status` again every 4 s (`SessionRelay.rereadEvery`) until it doesn't,
at most 30 times (two minutes, `rereadLimit`), and Check Again reads it at once. Setup reads
`/api/status` for the row even while Bot Mode is stopped on a 4513, so the row tells why.

### 4.26 Boards from Hermes Desktop

Boards come from the community hermes-genui plugin, which Desktop and the dashboard use: it
writes `::blocks{id="…"}` into their replies, and other platforms get text instead. The app reads
a board through Bot Mode (`GET /api/plugins/hermes-genui/blocks/{id}`, its `/versions` and
`/state`, `GenuiBoardsAPI.swift`, tested in `GenuiBoardTests.swift`) and draws it in the reply
([chat.md](chat.md) §3). When the board can't be drawn it shows the board's Markdown text from
`/blocks/{id}/markdown` instead. The app doesn't install the plugin and doesn't need it, so there
is no row on Settings → Setup: each state shows where the board is. Its fallback in every state
below but Ready is the line "A board from Hermes Desktop. Open it there.", never the raw tag.

| State | Told by (`GenuiBoard.unavailable`) | The step elsewhere |
|---|---|---|
| Ready | 200 `{blocks, stored, version, updated_at}`, or 200 `{"markdown": "…"}` from the text route | None: the board draws in the reply, or its text shows |
| Not set up: no Bot Mode | Bot Mode not linked or offline, or a group chat | Link Bot Mode (§4.1) |
| Not set up: plugin off | 404 "Plugin not found" (`hermes-genui` in `plugins.disabled`) | `hermes plugins enable hermes-genui`, then a restart |
| Not set up: not installed | 404 "Not Found" or "No such API endpoint" | Install hermes-genui from its repository: `hermes plugins install <repository> --enable`, then a restart |
| Gone | 404 `{"error": "not found"}`: another profile's board, or deleted | None: it lives in Desktop, if anywhere |
| Can't read | 400 (an id or version the plugin refuses), or 500 "text writer unavailable" | Update hermes-genui |
| Can't check | Offline, signed out, busy | Read again when the chat shows the reply again |

The mock serves each state ([development.md](development.md), "desktop board"): `--genui
installed|disabled|absent` on the backend, `POST /api/mock/genui {"plugin", "writer"}` while it
runs.

## 5. Mocks and launch flags

`Tools/mock-hermes/setup.py` serves each "not set up" state: start the backend with `--setup
<state>[,<state>…]`, or change them while it runs with `POST /api/mock/setup {"states": [...]}`
(`["ready"]` clears them).

| State | What the mock answers |
|---|---|
| `board-off` | `kanban` in `plugins.disabled`; the Board's routes answer 404 "Plugin not found" |
| `board-missing` | The Board's routes answer 404 "Not Found" (an older Hermes) |
| `tidying-off`, `tidying-paused` | `curator.enabled: false`; or paused. Tidy Up Now refuses while off |
| `turn-isolation` | `dashboard.turn_isolation: true` |
| `no-driver` | `groups.capabilities.driver: false` |
| `gateway-stopped` | `/api/status.gateway_running: false` |
| (relay, `--session-relay`) | `--relay-state unavailable\|starting\|local\|ready` (and `--relay-reason <code>`), or `POST /api/mock/relay {"state", "reason", "close", "stalled"}` while it runs (`{}` is ready again; `close: true` also closes open sockets with 4513; `stalled: SECONDS` refuses sockets that long, then keeps the unavailable verdict on status with `gateway_running` true until a socket gets through, as after a gateway stall; a stopped gateway says `gateway_running: false`): §4.25's states and the 4513 cards. Each `/api/status` read is logged with its number (`[backend] status read N: session_relay …`), so Check Again and the 4 s re-reads can be counted |
| (relay, `--session-relay`) | `--active-agents COUNT`, or `POST /api/mock/active-agents {"count"}` (`null` counts the turns running): `/api/status.active_agents`, which the restart warning reads ([plugins.md](plugins.md) §2) |
| `update` | `GET /api/hermes/update/check` says 12 commits behind; Update Hermes… (or /update) runs about 9 s, its log growing like the real one (an earlier run first, colour codes, a `\r` progress line, indented details; a 2 s "restart" answers 502), and moves the version to 0.22.0 |
| `update-fails`, `update-owes`, `update-refused`, `update-slow` | the update exits 1 on a merge conflict; a partial run owes a plugin reinstall; Hermes runs from the desktop app bundle and refuses; the same run over 36 s (screenshots under load) |
| (always, `app_plugins.py`) | /restart runs about 5 s of `hermes gateway restart` lines, then exit 0; `POST /api/mock/restart {"fails": true}` makes the next ones exit 1 |
| `throttled`, `throttled-here` | `/app-push host` reports the gateway and dashboard as background jobs, on another Mac; or on this Mac (its machine id), with plists in `build/mock-launch-agents` that Run at Full Priority edits under `-HERMES_LAUNCH_AGENTS_DIR` |
| `priority-here` | the same Mac at full priority. On any darwin host (all but `host-linux`), a good update (6 s in) or restart (when it's done) takes `ProcessType` out of the gateway's plist, as Hermes does; the report keeps the gateway loaded interactive for 20 s more (the deferred reload), then from the plist |
| `host-linux`, `push-old` | the gateway runs on Linux; the push plugin is older than `host` |
| (processes mock) | "trailhead" in a chat starts a delivery to Ada; `POST /api/mock/processes/deliveries {persist}` makes later ones protected or not (default not, like Hermes 0.22), for §4.18 |
| `docker` | `terminal.backend: docker` |
| `memory-provider` | Honcho active and `needs_config` |
| `search-index` | `/api/status.fts_rebuild` while the index rebuilds |
| `delivery-failed`, `missed-run` | The morning briefing's results didn't arrive, or its last run didn't start |
| `apps-off`, `apps-not-included` | `tools.connectors.enabled: false`; or signed in to Nous without apps in the plan |
| (inspector mock) | `POST /api/mock/inspector/screen {action}`: `stop` (Start Screen), `uninstall` / `install` (the packages), `unsupported` / `supported` (a macOS host), `start` |

Fixes write through `PUT /api/config`, which the mock deep-merges like Hermes, so Turn On and Turn
Off change what the next check reads. Other states have flags of their own: `--checkpoints off`,
`--no-model`, `--app-plugins missing|partial|old`, `--push-relay none`, `--no-widgets`,
`--password <pw>` (a backend that needs a sign-in); leave out `-HERMES_BOOTSTRAP_BACKEND` for a
gateway without Bot Mode. Voice has its own switches (`Tools/mock-hermes/audio.py`): `PUT
/api/config` sets a profile's `tts.provider`, `POST /api/mock/audio {"realtime": false}` takes
Realtime away, `{"env_refusal": "…"}` makes `PUT /api/env` refuse with that reason, and
`{"xai_oauth": true}` signs the gateway in to xAI Grok (with `tts.provider` and `stt.provider` set
to `xai` and no key: speech and voice messages ready, Transcribe on the gateway asking for the key).

`-HERMES_SETTINGS_SETUP YES` opens Settings → Setup (with `-HERMES_OPEN settings` on iPhone and
iPad; the Mac opens its Settings window on the Setup tab), and `-HERMES_SETTINGS_SETUP <id>`
opens one feature's page there (`checkpoints`, `board`, `learned`, `groupChats`, `models`,
`botMode`…).

## 6. Checks

- Every state in §5 shows on Setup with the right label, line and fix, on iPhone, iPad and Mac,
  in light, dark and Increase Contrast; VoiceOver reads a row as its name, line and state.
- Each fix (Turn On for checkpoints, the Board and tidying, Turn Off Turn Isolation) changes the
  mock's config and the row turns Ready after its check, without leaving the page.
- A gateway without Bot Mode: Bot Mode, and every feature that needs it, say Link Bot Mode…, which
  opens Edit Gateway.
- Copy buttons copy the command; Learn More opens the docs page.
- A slow or missing answer leaves only its own rows on Checking… or Can't check.
- Chats on the gateway (§4.25) shows each of its four states from the relay mock, with VoiceOver
  reading "Chats on the gateway, Starting, Starting Hermes"; a starting gateway turns Ready by
  itself once the mock says `{}`, and the backend log shows one status read every 4 s until then.

## 7. A new feature

1. If it needs anything configured, list its states here (§4) with the Hermes calls that tell
   them apart, read from the Hermes Agent source.
2. Give it a check that returns a `SetupStatus` (in `GatewaySetup` when it reads the gateway,
   with tests), and a row on Settings → Setup (`SetupCenter`, `SetupOverviewView`).
3. Where Hermes accepts the change, make the fix in the app; otherwise give the steps with the
   real command and the docs page. Say what still works.
4. Show the state where the feature is used: a `SetupSection` or `SetupCard` on its page, a
   `SetupMessage` for an empty panel, a `SetupNote` where it falls back.
5. Mock every new call and each "not set up" state (`setup.py` or the feature's own mock), and add
   a Setup section to the feature's doc pointing here.
6. On a Hermes older than the feature, its calls fail with `HermesVersionGap`'s words (§4.2) on
   their own; an empty state of its own checks `HermesVersionGap.isMissing(error)` instead of
   showing a bare error.
