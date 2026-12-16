# The app's Hermes plugins

Hermes Agent can't do everything the app needs on its own. It can't reach Apple's push service, for
one. So the app ships its own Hermes Agent plugins. They live in this repository under `Tools/`,
run inside the person's own Hermes, and are published to public repositories that
`hermes plugins install` can fetch.

| Plugin | What it adds | Source | State |
|---|---|---|---|
| `hermes-app-push` | Push notifications on iPhone and iPad, answers from the Lock Screen, Live Activity updates, scheduled tasks delivered to the app | [`Tools/hermes-app-push`](../Tools/hermes-app-push/README.md), published to [vburojevic/hermes-app-push](https://github.com/vburojevic/hermes-app-push) | Shipped, 1.5.0 |
| `hermes-app-widgets` | Widgets agents send to the app: approvals, forms, checklists, results, with plain text on every other platform | [`Tools/hermes-app-widgets`](../Tools/hermes-app-widgets/README.md), published to [vburojevic/hermes-app-widgets](https://github.com/vburojevic/hermes-app-widgets) | Shipped, 1.6.1 |

Everything else the app does runs on a stock Hermes Agent: the API server for chats, and
`hermes serve` for Bot Mode ([architecture.md](architecture.md)). Hermes's own bundled plugins
aren't covered here. The Board, for one, uses the bundled kanban plugin ([board.md](board.md)).

## 1. What works without them

Without `hermes-app-push`, everything in the app works while it's open. These are what's missing:

- **Notifications on iPhone and iPad.** Approvals, questions, password prompts, finished replies,
  Bot messages, scheduled tasks, Board cards and skill tidies all need the plugin to reach a phone
  that isn't showing the app ([notifications.md](notifications.md) §2). So do answering from the
  Lock Screen, notifications going away when answered elsewhere, and the badge's count of open
  requests.
- **Live Activity updates while the phone is locked.** The app still starts the activity and
  updates it while it runs, but the step, needs-you and done updates after that come from the plugin
  (§4 there).
- **Scheduled tasks delivered to the app.** A task whose `deliver` is `apppush` has nowhere to go
  ([tasks.md](tasks.md)).

The Mac needs no plugin: while its app runs, it posts its own notifications from its own
connections (`MacNotifier`, [notifications.md](notifications.md) §1.6). It only checks that the
plugin is there, to show its state in Settings.

The app installs them itself once the person says yes (§2.1). What it shows meanwhile: Settings →
Notifications lists each gateway, and one without the plugin reads
"Needs the Hermes app plugin to send notifications." with **Set Up…**. That opens Set Up Push
(`pushSetup`). A gateway without Bot Mode reads "Needs Bot Mode, so Hermes can reach the plugin.",
because the app talks to the plugin over the backend socket ([notifications.md](notifications.md)
§5).

Without `hermes-app-widgets`, agents can't send widgets. They answer in plain text, as
they do today.

## 2. Installing

A plugin runs only in the Hermes homes it's installed and enabled in. Hermes keeps one plugin
manager per home, and each Bot is a profile with its own home (`~/.hermes/profiles/<bot>`), its
own `plugins/` folder and its own `plugins.enabled` list. Hooks reach only the plugins of the
profile a turn runs in. A plugin installed only in the root never hears about a Bot's turns, its
routines or its Bot Chat. So the plugins go in the root **and every profile**.

Each plugin keeps its data in the Hermes root, whichever profile a hook runs in:
`~/.hermes/plugin-data/<plugin>/`.

### 2.1 From the app

The app installs its plugins itself, over Bot Mode (`AppPluginsModel`, `AppPlugin` in HermesKit).
The design is the Elyx project's `docs/plugins.md`; its frames are named below.

- **The registry.** Each of the app's plugins is one `AppPlugin` entry
  (`Packages/HermesKit/Sources/HermesKit/Plugins/AppPluginRegistry.swift`): its repository and
  pinned `ref` (a full SHA), the version there and the minimum the app needs, the capability list
  of every published version (`provides_hooks`, tools, commands, delivery platforms, network hosts,
  skills, prompt sections, from each version's `plugin.yaml` and `register()`), the moments it may
  be offered (the ask, Turn On Notifications, What's New, the checklist), and its words: feature
  title, one sentence, SF Symbol, "What you get", "What it can do" in plain words with the
  manifest's names, and the promise the review quotes. A test checks the hooks and tools of the
  version in `Tools/<plugin>/plugin.yaml` against that manifest (the pinned version's, once the pin
  reaches it) and that every pinned hook is named on the review. A version changed in `Tools/` but
  not yet published has its list ahead of the pin until it's published. A pin that adds access shows
  the consent card: push 1.4.7 added `on_session_delete` ("Knows when chats are deleted or
  archived"). The pins are push 1.5.0 and widgets 1.7.0. Push 1.5.0 starts a Board card's Live
  Activity when a Bot picks it up and counts a chat's helpers ([notifications.md](notifications.md)
  §4.1, §4.3), with `kanban_task_claimed`, `subagent_start` and `subagent_stop` added, so a profile
  on 1.4.11 or older moves to it only after the consent card. Widgets 1.7.0's `client` command takes
  the rich-media render names with 1.6.1's access, so the app moves every profile to it without the
  consent card; it sends a copy older than 1.7.0 only the five names it knows (§6). Push 1.4.11
  opened the app for an approval whose preview isn't the whole command
  ([notifications.md](notifications.md) §3) with 1.4.10's access. Push 1.4.10 read chats through
  Hermes's storage interface (§5.5), with 1.4.9's access, and so did widgets 1.6.1 (§6.5) with
  1.6.0's. Widgets 1.6.0 added the `client` command (the model learns which app and device sent each
  turn, §6) with 1.5.0's access, so a profile with 1.5.0 moves quietly too. A new app plugin is one
  entry and a What's New row.
- **When it looks.** When Bot Mode connects (at most hourly) it reads every profile's plugins
  (`plugins.manage {action: list, profile}` for each profile in `profiles.list`, the root as
  `default`). A plugin is missing, older than the app's minimum version, turned off, or current.
  A profile it can't read is reported, never installed into.
- **The one ask (`pluginsAsk`, `macPluginsAsk`).** The first time it finds an app plugin missing
  or older on a gateway, after setup, it asks once: "Set Up Studio Mac for This App". Never during
  the welcome tour or setup, never over What's New, another sheet or a call. Every app plugin
  missing or older there is listed with a switch (on), and tapping one opens its review
  (`pluginReview`). "Installs into Hermes and 4 Bots", "Kept current by this app". **Install on
  <gateway>** installs the ones switched on, the root first, a profile at a time ("Installing in
  Scout… (4 of 5)"); the sheet can close and it keeps going. **Not Now**, or closing the sheet, is
  the answer for that gateway on this device: it isn't asked again, and the plugins stay offered.
  Afterwards (`pluginsAskDone`) the sheet says where each is on, or what failed in plain words with
  Hermes's message in mono, Try Again and the commands for Terminal. A gateway that already has
  every plugin settles the ask without showing it.
- **The review (`pluginReview`, `pluginReviewPush`).** One page per plugin: hero, What you get,
  What it can do on <gateway> (one line per thing it can reach, an orange shield where it can change
  or block something, the manifest's names in mono), the promise ("From Caffeinated Code"), the
  source (made by, repository, version pinned to the commit, installs into, kept current), then
  **Install on <gateway>** in a floating bar. Install there is the consent for that plugin.
  Afterwards (`pluginInstalled`): "Ready now" (hooks and commands Hermes reports in
  `activation.activated_now`) and "From your next chat" (`deferred` tools and prompt sections),
  then Try It in a New Chat, or Restart Gateway / Later for push.
- **The install** is `plugins.manage {action: install, repo, ref, enable: true, profile}`, pinned
  to the commit the app was tested with (`ref`, a full SHA), with `force: true` to replace an older
  copy (Hermes's `update` only moves catalog installs). An older copy that's turned off is replaced
  with `enable: false`, so it stays off. Hooks and the `/app-push` command work at once; the app
  checks push again straight after.
- **The restart.** When push went into the root, the sheet offers **Restart Gateway**
  (`POST /api/gateway/restart`, the backend's `hermes gateway restart`), because the
  scheduled-task delivery and the Board and tidy watcher start with the gateway. Running replies
  get the gateway's drain time (`restart_drain_timeout`) to finish, then stop, so while any run
  (`/api/status` `active_agents`) the app asks first (`alertRestartRunning`): "Restart the
  gateway?", "2 replies are running on <gateway>. They get a short time to finish, then stop. Your
  chats stay.", Cancel or Restart. Every Restart Gateway asks the same (the sheet, Settings →
  Setup, a plugin's page and profiles, Try Again after a restart failed, `/restart` in a chat); it reads the count fresh, waiting at
  most 3 s before it goes by the last read, and restarts straight away when nothing runs. The
  sheet says "Scheduled tasks and Board cards notify once it restarts. Running replies get a short
  time to finish, then stop." **Later** leaves "Restart the gateway to finish" in Settings. The
  app remembers that per gateway with the gateway's process id at the time (`GET /health/detailed`
  → `pid`) and drops it when a later check sees a new process, however the gateway restarted. On a
  Mac the restart writes the gateway's plist without full priority, so the app reads it again
  afterwards and puts it back as Settings → Setup's restart does ([setup.md](setup.md) §4.17).
- **Keeping current** (`AppPluginsSurvey.plan`). The app remembers, per gateway on this device, the
  version of each plugin the person said yes to (the ask, a review's Install, the consent card).
  Each time it looks, and right after it makes a Bot (`createBot`: a Bot made from scratch has none
  of the root's plugins), it reinstalls the pinned `ref` where a copy is missing or older than its
  minimum, for the plugins the person said yes to or that are on somewhere on the gateway. It never
  restarts the gateway on its own. A copy newer than the app's minimum is left alone, so two
  devices on different app versions don't take turns reinstalling. A plugin turned off everywhere
  isn't installed into new Bots.
- **More access asks first** (`pluginUpdate`, `AppPluginsSurvey.held`). Before moving to a pin
  whose capability list adds hooks, tools, middleware, a command, a platform or a network host to
  the newest version on the gateway (or the one the person last allowed), the app waits: Settings
  shows the consent card, "This update asks for more access", one line per addition in plain words,
  and **Allow and Update**. A version the registry doesn't know can't be compared, so it asks too.
  An update with the same access stays silent.
- **Turned off.** The person's own Install or **Turn On** (the ask, Settings, Set Up Push) turns a
  copy that's off back on: `plugins.manage {action: toggle, key, enable: true, profile}`. Push
  needs it on in the root: Hermes knows `/app-push` only while it is, and answers 4018 otherwise
  (4001 `unsupported_command` from Hermes Agent 0.23.3).
- **Settings:** Hermes on <gateway> → Apps and Tools → Plugins (the Mac: Settings → Apps & Tools)
  lists each app plugin with the others (§9); its row opens its page across Hermes and the Bots
  (`pluginProfiles`, `PluginProfilesView`): a summary with one fix ("Missing in Scout and Ops" →
  **Install in Scout and Ops**, "Turned off in Research Buddy" → **Turn On**), the consent card when
  an update asks for more access, one row per profile with its face and state ("On · 1.2.0", "Not
  installed", "Older (0.9.0)", "Turned off") and Install, Turn On or Update, what went wrong, the
  version, when it was checked and **Check Again**, **Restart Gateway** while one is due, then
  **Turn Off in Hermes and All Bots** (it stays installed; keeping current leaves it off and out of
  new Bots) and **Remove from <gateway>…** (out of every profile; back in Suggested), both
  confirmed. Removing push stops notifications for every device on that gateway; Stop
  Notifications in Settings → Notifications stops just one.
- **Settings → Setup** ([setup.md](setup.md)) reads the same thing per plugin:
  `AppPluginsModel.status(for:)` gives an `AppPluginStatus` (HermesKit): needs Bot Mode, offline,
  checking, current, missing, outdated or off in which profiles, restart pending (push only), or
  failed with Hermes's words. An update waiting for the person reads "An update asks for more
  access". Widgets missing everywhere opens its review there.
- **Set Up Push** (Settings → Notifications → the gateway → **Set Up…**) has the same **Install on
  Studio Mac** for push alone, and the commands below to run by hand.
- **Failures** (`PluginInstallFailure`, HermesKit) read Hermes's 5026 message and say it plainly:
  "<gateway> couldn't download it from GitHub", the pinned version no longer on GitHub (a build
  older than a repository rewrite: update the app), pulled from the catalog, needs another OS or a newer
  Hermes, needs an app on the gateway, Python packages Hermes didn't install, a clash with Hermes's
  own packages, or the security scan. The message itself shows in mono.
- **Telling the states apart** (`Problem.pluginPresence`, `pluginCheck`, `pluginStep`;
  [errors.md](errors.md) §11). Each state reads as itself, on the shared problem card: not
  installed (not in the profile's plugin list) with **Install**, older than this app
  needs ("It has v0.1.0; this app needs v1.5.0 or newer.") with **Update**, turned off with
  **Turn On**. A profile the app couldn't read says "Couldn't check plugins in <profile>" and why
  (offline, lost touch, Hermes's refusal) with **Check Again**; it never reads as not installed.
- **A step that didn't go through.** `plugins.manage` answering `ok: false` is Hermes saying no:
  "Hermes didn't turn on <plugin>" with Hermes's first line, or "It didn't say why." An answer
  without `ok` is "Hermes didn't say whether it worked" with **Check Again**; neither reads as
  done, and every page reads the plugin list again after it. A lost connection says "Lost touch with <gateway> while installing" and never blames
  Hermes. A failed restart says why and the command to run on the gateway.
- **Without Bot Mode** the plugin page shows "<gateway> isn't connected" with **Set Up Bot Mode…**
  (the gateway's editor) and **Check Again**; chats still work.

Without Bot Mode the app can't reach the plugins, so it neither asks nor installs.

### 2.2 By hand

```sh
hermes plugins install vburojevic/hermes-app-push --enable      # the root (the primary Bot)
for p in $(ls ~/.hermes/profiles 2>/dev/null); do                 # every other Bot
  hermes -p "$p" plugins install vburojevic/hermes-app-push --enable
done
hermes gateway restart
```

- `install` clones the repository into that home's `plugins/hermes-app-push`. `--enable` adds it
  to that home's `plugins.enabled` in `config.yaml`. The plugin isn't in Hermes's reviewed catalog,
  so Hermes says it's from a custom, unreviewed source.
- With `--enable`, a running gateway and dashboard pick up the plugin's hooks and commands at once.
  Restart the gateway once anyway: the scheduled-task delivery (`apppush`) and the watcher for
  Board cards and tidies start when the gateway connects its platforms.
- `hermes profile list` shows the profiles; `~/.hermes/profiles` holds one folder for each.
- `hermes-app-push` declares no Python dependencies: it uses `httpx` and `cryptography`, which come
  with Hermes. Without a terminal (Hermes running the command for you), add `--yes-deps` for a
  plugin that does declare some, or Hermes installs it but leaves it off.
- A Bot made later with "copy setup from the primary" (`profiles.create` with `clone_from`) gets the
  root's plugins and their settings. A Bot made from scratch has none: install them for it too.
- An install by hand isn't pinned. The app leaves it as long as its version meets the app's
  minimum.

### 2.3 Widgets in a Bot's chats

A Bot's turns hear only the plugins of its own profile (§2), so a Bot Chat gets widgets only when
`hermes-app-widgets` is installed and on in that Bot's profile. The app marks each Bot Chat through
that profile ([widgets.md](widgets.md) §11), and Settings → Setup → Widgets reads "Missing in
<Bot>" (or older, or turned off) with **Install**, the same fix as the plugin's page here.

`hermes-app-widgets` 1.3.0 keeps a chat the app's after Hermes compacts it into a new session, and
tells the agent plainly that a short question ("Weather today?") gets its widget, again in chats that
heard the older rules. It asks for no more access than 1.2.2, so the app updates every profile to it
quietly. 1.4.0 makes a payload a routine's agent typed into its report into the card it meant, again
with the same access, and the app updates to it the same way. So does 1.5.0, which adds the source
and slider glyphs, `unit_one` and `from_now`, so does 1.6.0, which adds the `client` command, and
so does 1.6.1, which reads a compacted chat's earlier sessions through Hermes's storage interface,
and so does 1.7.0, whose `client` command takes the rich-media render names.

## 3. Updating

**Installed by the app**, a plugin is pinned to the commit the app was tested with, and the app
moves it: an app that needs a newer plugin reinstalls it over the old one (§2.1). `hermes plugins
update` refuses a pinned install ("pinned to <sha>"); by hand, reinstall it with
`hermes plugins install vburojevic/hermes-app-push --enable --force --ref <40-character SHA>`.

**Installed by hand:**

```sh
hermes plugins update hermes-app-push                    # the root
for p in $(ls ~/.hermes/profiles 2>/dev/null); do
  hermes -p "$p" plugins update hermes-app-push          # every Bot
done
```

An update is not a reload. `hermes plugins update` pulls the new files (`git pull --ff-only`) and
stops there, so each process keeps running the code it loaded:

- **The gateway** runs the old code until `hermes gateway restart`.
- **The dashboard** (`hermes serve`, or Hermes Desktop) runs Bot Mode turns, the Bot Chats. It
  keeps the old code until it restarts too, the way it was started.
- **A Bot's own processes** (`hermes -p <bot> …`, which run its routines) load the new code the
  next time they start.

So after an update that changes Bot Mode behaviour, restart the dashboard as well as the gateway.
Check that no Bot is in the middle of a reply first. `hermes plugins check` lists the plugins that
have updates. The app's installs reload hooks and commands themselves (`enable` activates the new
copy in the gateway and the dashboard); the delivery platform and the watcher still need the
gateway restart. The plugin's version (1.0.0) hasn't moved with each published change, so compare
commits to tell copies apart: `git -C ~/.hermes/plugins/hermes-app-push log -1`.

## 4. Turning off and removing

- `hermes plugins disable hermes-app-push` (per home, like install) takes effect from the next
  session. A running gateway keeps the plugin's hooks until it restarts.
- `hermes plugins remove hermes-app-push` deletes the plugin's folder and its settings under
  `plugins.entries`. Its data folder (`~/.hermes/plugin-data/hermes-app-push`: devices, the relay
  secret) is left as it was.
- One device can stop without touching the gateway: **Stop Notifications** on the gateway's page in
  Settings → Notifications, or removing the gateway from the app, unregisters it.

## 5. hermes-app-push

Push notifications for the iPhone, iPad and Mac app. It listens to Hermes's plugin hooks, seals
each notice for every registered device, and sends it through the Caffeinated Code push relay to
APNs. The relay never sees the content. Answers go back over the normal gateway protocol; the
plugin only reports. [notifications.md](notifications.md) is the full design; this section is the
plugin's side of it.

### 5.1 What it uses in Hermes

| Kind | Name | What for |
|---|---|---|
| Hooks | `pre_approval_request`, `post_approval_response` | Approvals: the notice, then its withdrawal |
| | `on_human_input_request`, `on_human_input_resolved` | Questions (`clarify`), password and value prompts |
| | `pre_llm_call`, `post_llm_call`, `on_session_end` | Finished replies (or a widget request, when the reply asks with one) and the Live Activity's start and end; from 1.4.8, a question or approval left open when its turn ends closes ([notifications.md](notifications.md) §2) |
| | `pre_tool_call` | The Live Activity's step, a `clarify` call's questions, and a `widget` claim or resolve withdrawing its notice |
| | `on_room_member_activity` | Bot messages in group chats |
| | `kanban_task_blocked`, `kanban_task_completed` | Board cards that need you or are done |
| | `on_session_delete` (1.4.7) | A chat deleted or archived anywhere leaves every device's badge ([notifications.md](notifications.md) §2, Badge). Not a session Hermes moves to the profile that owns it (`profile_repair`) |
| Command | `/app-push <command> <json>` | How the app registers devices, sets preferences, presence and Live Activities, and says which chats were read. Hidden from the app's "/" list |
| Delivery platform | `apppush` (`ctx.register_platform`) | Scheduled tasks: `deliver: apppush`, `failure_deliver: apppush:fail` |
| Watcher | one thread per gateway process | What Hermes has no hook for: cards ready for review or stopped (each board's `task_events`) and skill tidies (each profile's `logs/curator/<run>/run.json`) |
| Hermes code it reads | `tools.approval`, `persistence_assembly` (`hermes_state.SessionDB` before Hermes Agent 0.23.4), `hermes_cli.kanban_db`, `hermes_cli.profiles`, `gateway.hosted_rooms`, `agent.redact`, `cron.execution_identity` | Request ids, chat titles, card facts, profiles' names and homes, room names, the redactor, a task's name |
| Network | the relay, `POST /v1/installations` and `POST /v1/push` | Its only outgoing calls ([notifications.md](notifications.md) §1.4) |

Plugins can't add gateway RPC methods, so the app calls
`command.dispatch {name: "app-push", arg: "<command> <json>"}` on the backend socket and reads one
line of JSON (`AppPushClient`). The commands are `register`, `unregister`, `preferences`,
`presence`, `read`, `activity`, `status`, `test` and `host` ([notifications.md](notifications.md) §1.2). Error
4018 ("not a quick/plugin/bundle/skill command") means the plugin isn't installed or enabled in that
profile; Hermes Agent 0.23.3 and newer say 4001 `unsupported_command`, read the same way. They run
a command only in a session of its profile, so the socket adds that profile's Bot Chat to a
command without one ([notifications.md](notifications.md) §1.2). A command that fails answers
`{"ok": false, "error": …}` and never raises, because Hermes would turn an exception into the same
4018.

Hooks only do bookkeeping and queue the push. One background thread talks to the relay, so a slow
relay never holds up a prompt or a turn. A failure is logged and never raised into Hermes.

### 5.2 Files

In `~/.hermes/plugin-data/hermes-app-push/` (the root's, for every profile):

| File | What's in it |
|---|---|
| `state.json` | Devices (APNs token, bundle id, public key, name, app version, preferences; at most 32), open requests, recently settled ones, presence (forgotten after 75 s), the chats each device keeps current while away (forgotten after a day), chats and rooms read (forgotten after six hours) and, per device away from the app, which ones it was sent, cleared and counts unread (forgotten when it's back in the app), Live Activity tokens, the relay installation id, the board and tidy cursors. Owner-only (0600), replaced atomically |
| `relay-secret` | The secret the relay issued this gateway. Owner-only, never logged or sent to the app |
| `.lock` | The write lock shared by every Hermes process: `fcntl` on macOS and Linux, a one-byte `msvcrt` lock on Windows |

Owner-only means the file's mode on macOS and Linux. Windows ignores the mode, so there the files take
the access of the Hermes root folder they're in. Windows also refuses to open or replace a file
another process holds for a moment (a reader, a virus scanner), so there a read or a replace of
`state.json` tries again for up to a second before it fails. The hook then skips that one
notice and logs it only at debug level, so it shows in Hermes's logs only with debug logging on.

### 5.3 Configuration

All optional, under `plugins.entries.hermes-app-push.settings` in each home's `config.yaml`. A
profile reads its own, so a setting that should hold for every Bot goes in each profile:

| Setting | Default | What it does |
|---|---|---|
| `relay_url` | `https://push.hermesapp.dev` | The relay. Point it at your own to run one ([Relay/README.md](../Relay/README.md)) |
| `gateway_name` | this computer's name | The name notices give the gateway |
| `card_poll_seconds` | 5 | Seconds between looks at the boards while a card runs or the boards just changed (1–300) |
| `card_idle_poll_seconds` | 30 | The longest wait between those looks while the boards are quiet (up to 600) |
| `tidy_poll_seconds` | 30 | Seconds between looks for a finished skill tidy (5–3600) |

What each device gets is its own preferences, set in the app and sent with `register` and
`preferences`, not gateway settings.

### 5.4 Privacy and security

- Each notice is sealed for one device: X25519, HKDF-SHA256 and ChaCha20-Poly1305. The relay and
  Apple see only routing fields and a kind-only alert such as "Hermes needs your OK"
  ([notifications.md](notifications.md) §1.3).
- Command and prompt text goes through Hermes's own redactor, forced on, before it goes into a
  notice. When the redactor can't run, the text is left out, never sent raw. Hooks never hand a
  password, secret or code to plugins, and the plugin never sends one.
- A command Hermes's safety check flagged gets no Allow outside the app: its notice opens the chat.
- The relay keeps only the gateway's installation id, a hash of its secret, the plugin's version
  and push counts (`Relay/convex/schema.ts`). Addresses are hashed for its rate limits. A dead
  APNs token makes the plugin forget that device.
- Nothing is pushed for the chat a device shows.

### 5.5 Compatibility

- Tested against Hermes Agent 0.23.1, 0.23.4 and 1.0.0. It needs the hooks above (`VALID_HOOKS` in
  `hermes_cli/plugins.py`) and `command.dispatch` on the backend socket, so the app needs Bot Mode
  to reach it.
- From 1.4.10 it reads a chat's title through Hermes's storage interface (`persistence_assembly`,
  a read-only handle that waits at most a second for the store) on Hermes Agent 0.23.4 and newer.
  There `hermes_state` is a stand-in that warns, has no title read and goes away in a later
  release, so 1.4.9 and older send notices titled "Hermes". On older Hermes it reads `SessionDB`.
- The official Hermes Mobile connector (`hermes-mobile-app-connector`, installed by default from
  Hermes Agent 0.23.6) sends its own pushes, through its own relay, for the same moments: finished
  turns, approvals, questions and scheduled tasks. The two don't share data or files, but a person
  who pairs both apps gets two alerts for each (§10).
- With `plugins.isolation: host`, Hermes refuses plugin delivery platforms: notifications and the
  app's commands still work, but scheduled tasks can't deliver to the app. The default,
  `in_process`, has everything.
- A multiplexed gateway imports the plugin once per profile it serves. Those copies share one
  watcher, and every profile reads and writes the root's data.
- Preferences the plugin doesn't know are ignored, and `background` is kept only for older apps.

### 5.6 Tests

They load the plugin through Hermes's own plugin manager in a throwaway `HERMES_HOME`, drive the
real approval queue and human-input hooks, and check what a fake relay receives. That includes the
relay never seeing a command, prompt, reply or secret, and every notice's title and category being
on the relay's list (`Relay/convex/validate.ts`).

```sh
HERMES_SOURCE=<hermes-agent> <its venv>/bin/python -m pytest Tools/hermes-app-push/tests --import-mode=importlib
```

`test_relay_e2e.py` also runs the plugin against a local relay and a fake APNs; it's skipped unless
those are running ([Relay/README.md](../Relay/README.md)). The mock gateway plays the plugin for the
app (`Tools/mock-hermes/push.py`), and `--push-relay none` plays a gateway without it
([development.md](development.md)).

## 6. hermes-app-widgets

Widgets agents send to the app: a card the app draws natively (numbers, lists, schedules, statuses,
choices, approvals), with a plain-text version on every other platform. The contract is
`docs/widgets/payload-contract.md` in the design project; the plugin bundles its generated schemas,
examples, catalogue and rules in `spec/`, and the app bundles the same files (a plugin test checks
they match). [Its README](../Tools/hermes-app-widgets/README.md) has the details. Install, update
and remove it like `hermes-app-push` (§2–§4), in the root and every profile:
`hermes plugins install vburojevic/hermes-app-widgets --enable`. No restart is needed: hooks apply
at once, and the tools and prompt section from each chat's next start. The app installs and updates
it like the push plugin (§2.1), pinned in `AppPlugin.widgets` (1.2.0: the everyday cards' fields;
since 1.1.1 Bot group chats use its `room` command, and the app marks every chat it knows with one
`session` call). 1.4.0 makes a widget a routine typed into its report the way the tool makes it,
with the same access; with an older copy the app reads such a payload as its words (§6.1,
[widgets.md](widgets.md) §2). 1.5.0 adds the source and slider glyphs, `unit_one` and `from_now`
(design cbc510c) with the same access, so the app updates every profile to it quietly; it draws an
older copy's cards as before, since every new field is optional. 1.6.0 adds the `client` command,
which tells a chat's model which Hermes app sent the turn and what it draws
([widgets.md](widgets.md) §11). It uses the `pre_llm_call` hook 1.5.0 already registers, so its
access is the same and the app updates to it quietly; an older copy answers
"unknown command 'client'". 1.6.1 reads a compacted chat's earlier sessions through Hermes's storage
interface (§6.5) with 1.6.0's access, so the app updates to it quietly as well. 1.7.0, the pinned
version, lets `client` name everything the app draws: videos, files and documents from the gateway,
display math, Mermaid, SVG, preview pages and link cards next to 1.6.x's five. It drops a name it
doesn't know instead of refusing the command, and its line to the model grows to at most 500
characters. Its access is 1.6.1's. A 1.6.x copy refuses `client` for any of the new names, so the
app sends it the five, by the survey's version or after one refusal ([widgets.md](widgets.md) §11).

### 6.1 What it uses in Hermes

| Kind | Name | What for |
|---|---|---|
| Tools | `widget` (`op` `create`, `update`, `resolve`, `claim`, `get`), `widget_examples`, toolset `widgets` | Agents make, change and answer widgets. On both servers' tool lists (`GET /v1/toolsets`, socket `tools.list`) |
| Prompt section | `hermes-app-widgets`, ≤ 4,000 characters | The rules and one line per type, only in the app's sessions. Widgets are the default: Bots use the matching one unprompted |
| Skill | `hermes-app-widgets:widgets` | The full guide (`agent-usage.md`) |
| Hooks | `pre_llm_call` | Once per app chat whose system prompt predates its widgets (a long-lived Bot Chat), the same rule as turn context. Since 1.6.0, when a turn's text matches a `client` marker and the app that sent it differs from the one the chat's model was last told about, one line naming it (at most 300 characters, 500 from 1.7.0, formatting only), in the same turn context |
| | `transform_llm_output` | Before a reply is stored: widget fences become `json`; each widget line stays (the app), becomes an inline block (a scheduled task delivering to the app) or becomes the widget's plain text (everyone else). Since 1.4.0, in a scheduled task delivering to the app, a payload the agent typed (a `widget` fence, or a `json` fence holding one) is made by the tool and becomes an inline block, or its plain text when it can be answered, needs a signature or fails the checks |
| | `pre_gateway_dispatch` | On messaging platforms, a plain answer to the one open widget ("check tomatoes") becomes its action |
| | `subagent_start` | Helpers and sub-agents get no widgets |
| Command | `/app-widgets <command> <json>` | The app marks its chats (`session`) and Bot group chats (`room`), says which app sends a turn (`client`, 1.6.0), refreshes payloads (`get`) and registers signing keys (`keys.register`); `status` |
| Hermes code it reads | `gateway.session_context`, `cron.execution_identity`, `cron.jobs`, `agent.redact`, `agent.runtime_cwd`, `hermes_cli.profiles`, `tools.results` (`tools.budget_config` before 1.0.0), `persistence_assembly` (`hermes_state_registry` before Hermes Agent 0.23.4) | The session and sender, a task's delivery target, the redactor, the workspace, a Bot's name, pinning widget results so they're stored whole, and the earlier sessions of a chat Hermes compacted |

The app tells its chats apart with `/app-widgets session` before a chat's first prompt, because the
platform can't: Bot Mode chats report `desktop` like Hermes Desktop, and gateway chats `api_server`
like any other client. The app reads payloads from the stored tool rows (REST
`GET /api/sessions/{id}/messages?include_compacted=true`), since the JSON-RPC history drops tool
content and `/v1/runs` sends only a preview.

### 6.2 Files

In `~/.hermes/widgets/` (the root's, for every profile): `<id>.json` (every revision of one widget,
where it was made, its warnings and claims), `index.json` (chats and scheduled tasks → widgets),
`sessions.json` (the chats the app marked), `keys.json` (devices' public signing keys),
`clients.json` (`client` markers, at most 8 per chat for 10 minutes, and the app each chat's model
was last told about) and `media/` (only with `store_media`). Owner-only, written under an `fcntl`
lock and replaced atomically.

### 6.3 Configuration

Under `plugins.entries.hermes-app-widgets.settings`: `app_platforms` (platforms that are always the
app, for a gateway the app reaches without Bot Mode), `store_media` (off: fetch and store remote
images, waiting for a gateway route to serve them) and `text_answers` (on: plain answers on
messaging platforms).

### 6.4 Privacy and security

- Payloads are checked before anyone sees them: the schemas, the design's rules, and Hermes's
  redaction patterns over every string. A match is refused. `from_file` reads only the session's
  workspace, at most 5 MB, never XML with a DOCTYPE, and file data can't set actions or sensitivity.
- `claim` is the gate before acting on an answer. The first answer wins across every process, and a
  retry never acts twice. It checks the revision and expiry on the gateway clock, and `for` in group
  chats.
- Approvals that cost money, can't be undone, need authentication or move money are approved only
  by a signature from a device's Secure Enclave key, and never by text or a Telegram reply. Their
  plain text says "Open the Hermes app to approve; this can't be approved by text." Until a device
  registers its key, Face ID in the app is the only gate.
- Private widgets are refused in group chats. A reply's widget line for one carries only its title,
  and push notices say "Hermes sent a widget."
- Only the Bot that made a widget can change it, and a `bot:` icon or a handoff's sender must be that
  Bot.
- `client` takes only known fields, each from a short list or pattern: the app's version, build,
  OS and kind of device, what it draws, and a SHA-256 of the turn's text. No device name, no
  identifier, nothing the person typed. The model's line says it is about formatting only and
  grants nothing. Turns from other clients stay unattributed: Hermes doesn't say which client sent
  a turn (upstream NousResearch/hermes-agent#155538).

### 6.5 Compatibility

Tested against Hermes Agent 0.23.1, 0.23.4 and 1.0.0. It needs `jsonschema` and `referencing`
(Hermes's `[all]` extra) and `cryptography`. From 1.6.1 it reads a compacted chat's earlier
sessions through Hermes's storage interface on Hermes Agent 0.23.4 and newer, as push does (§5.5);
1.6.0 and older use the `hermes_state_registry` stand-in there, which warns and finds no earlier
sessions, so a compacted app chat loses its widgets. On Hermes Agent 1.0.0, 1.6.0 and older also
can't pin widget results (Hermes moved that table to `tools.results`), so a large widget may be
stored as a preview. The app's commands need `command.dispatch`, so they need Bot Mode; without it,
`app_platforms` stands in for the chat marks. A gateway without the plugin has no widgets, and
agents answer in Markdown as before.

### 6.6 Tests

```sh
HERMES_SOURCE=<hermes-agent> <its venv>/bin/python -m pytest Tools/hermes-app-widgets/tests --import-mode=importlib
```

They load the plugin through Hermes's plugin manager in a throwaway `HERMES_HOME` and drive Hermes's
own transform caller, prompt sections, `pre_gateway_dispatch`, cron jobs and tool lists. They cover
every parser, every example and invalid payload in the spec, the SSRF guard, the Telegram and CLI
rewrite, fence neutralising, and claims, and the `client` command: its refusals, its limits, the
hash vectors in `tests/client_vectors.json`, and the line in `pre_llm_call` across compaction.

## 7. Changing a plugin

- Change the plugin in `Tools/<plugin>/` and commit it here first. Then publish it to its public
  repository: `Scripts/publish-push-plugin.sh "<message>"` for `hermes-app-push`,
  `Scripts/publish-widgets-plugin.sh "<message>"` for `hermes-app-widgets`. The script copies
  the folder over the public repository, so a change made only in the installed copy or the public
  repository is undone by the next publish.
- Hook names and arguments come from the Hermes Agent source (`hermes_cli/plugins.py`
  `VALID_HOOKS`, `ctx.register_*`), never from guessing.
- Hooks must never raise or block a turn: do the bookkeeping, queue the work, log failures.
- Keep the plugin's data in the Hermes root (`get_default_hermes_root()`), never in a profile's
  home. A Bot's own process starts with `HERMES_HOME` set to its profile.
- A new notice kind needs its fallback title and category on the relay's list
  (`Relay/convex/validate.ts`) and in the app's `HermesPush`. The plugin's tests check the relay's
  list.
- A new command, or a change to one, changes `AppPushClient`, the mock (`Tools/mock-hermes/push.py`)
  and [notifications.md](notifications.md) §1.2 in the same change.
- Run the plugin's tests (§5.6) before publishing. They never touch `~/.hermes`.
- A published change the app needs bumps the plugin's version (`plugin.yaml` and `VERSION` in
  `core.py`), then moves `AppPlugin`'s `ref` to the published commit (the publish script prints
  it) and its `minimumVersion` to that version, and adds the new version's capability list to its
  registry entry (`AppPluginRegistry.swift`). Without the bump, installed copies count as current
  and stay as they are. If the new list adds a hook, a tool, a command, a platform or a network
  host, gateways on the older version wait for the person's yes (§2.1), and the review's lines
  must name the new hook (a test checks once the pin reaches it). Record the new version's list
  with the change in `Tools/`, before it's published: the registry test reads the manifest's version.
- Once published, installed copies change only when the app reinstalls them (§2.1), or with
  `hermes plugins update` in the root and every profile for copies installed by hand, then a
  restart (§3).

## 8. Setup

Settings → Setup shows what each plugin brings and whether it's there ([setup.md](setup.md) §4.13,
§4.14); installing stays here (§2).

## 9. The hub: Apps and Tools → Plugins

Every plugin, the app's and Hermes's catalog's, is offered, reviewed and installed one way
(`PluginHubModel`; the design's `docs/plugins.md` §3–§5). Nothing installs without the person's
tap on a review or the ask.

- **Suggested** (`pluginsHub`, `PluginOffers.suggested`): the app's plugins first (missing:
  Install; installed but off everywhere: Turn On), then Hermes's curated list (`plugins.manage
  {action: onboarding}`) where `app_state` is `present`, five at most. Left out: what's installed and
  on, what's hidden, and what can't run on the gateway (another OS by the feed's `platforms`, a newer
  Hermes by `requires_hermes`, checked against `GET /api/system/stats`). The footer says why they're
  picked. Settings → Hermes on <gateway> → Apps and Tools reads "… · 2 suggested" in plain text.
- **Updates:** catalog plugins with `update_available` (Update, the consent card on
  `consent_required`), and the app's own plugins whose pin adds access (their consent card).
- **Installed:** on, off, needs keys ("Needs 2 keys · tap to add them": required secret fields
  without a value), a problem (Hermes's `servers[].sentence`), or pulled from the catalog: Hermes's
  rows don't say so, so the app matches `catalog_name` (or the repository) against the feed's
  `removed` list. A pulled plugin's switch can't turn it on (Hermes's `toggle` would answer ok and
  load nothing); its detail says why and when, with Remove.
- **New in the Catalog:** names this device hasn't shown for this gateway. The first visit counts
  every name as seen, so it starts empty; names shown are marked seen when the hub closes. Then
  **Browse All N Plugins…** (`pluginsCatalog`: search, chips for For This App, Official and the
  catalog's categories, shelves; installed entries say so) and **Hidden Suggestions**.
- **Without Bot Mode** (`pluginsNeedsBotMode`): "Plugins need Bot Mode" with Link Bot Mode, and the
  app's plugins dimmed with "Needs Bot Mode". Nothing is asked and nothing installs.
- **A list that didn't refresh:** Installed and the toolsets say "Couldn't refresh plugins" (or
  toolsets) and why on the problem card, over the list they had ("This is what it had last"), with
  **Check Again**.
- **iPad landscape:** the hub on the left (Installed, the catalog and Hidden as rows), the selected
  plugin's review on the right. **The Mac:** Suggested heads Settings → Apps & Tools → Plugins
  (`macPluginsSuggested`), the review opens in the pane (`macPluginReview`).

### 9.1 The catalog feed

`https://hermes-agent.nousresearch.com/docs/api/plugin-catalog.json` (`PluginCatalogStore`), the
feed Hermes's own client reads: `entries` (name, title, repo, sha, description with its
`Disclosure —` sentence, tier, category, maintainer, version, `capabilities`, `requires_hermes`,
`platforms`, `known_issues`) and `removed` (the kill list). For display only: installs always go
through the gateway by `catalog_name`, so its pin and kill list apply. The app keeps it six hours
in Caches and uses the copy on disk when the feed can't be read; a deep link to a name the feed
doesn't have falls back to `plugins.catalog.lookup`. Debug builds read
`-HERMES_PLUGIN_CATALOG_URL` instead (the mock serves `Tools/mock-hermes/plugin-catalog.json`), so
tests never reach the network.

### 9.2 A catalog plugin's review and install

- **The review (`pluginReviewCatalog`):** the hero (tier, maintainer, version), What it can do on
  <gateway> (whether its app is there, from `plugins.manage {action: presence, names}`, then its
  hooks in words, middleware, tools and keys; never "sends nothing", since the catalog doesn't list
  network), the catalog's disclosure, known issues, the source (Reviewed: Hermes catalog · scan
  passed, the repository, version and short SHA) and **Installs into**: Hermes by default, any Bot
  with a checkmark. Can't install here: the bar says why and stays off.
- **Install** is `plugins.manage {action: install, catalog_name, enable: true, profile}` in each
  chosen profile, the root first ("Installing in Scout… (2 of 3)"); the page can close and the hub
  row keeps its spinner. Afterwards: Ready now (live MCP tools, skills, hooks switched on) and From
  your next chat (`deferred`), or the keys (`pluginInstalledKeys`): one secure field per
  `missing_env` name, written once with `PUT /api/env` into each profile it went into, then
  `reload.env` (no params: Hermes reloads its own profile). Never shown, logged or kept. Or the
  failure in words with Hermes's message in mono, Try Again and `hermes plugins install <name>`.
- **Answers** (`PluginAnswers`): Not Now (an offer card) answers that moment for that gateway on
  this device, and the card may come back once at its next natural moment after 14 days. Don't
  Suggest Again (a row's or card's … menu) moves it to Hidden Suggestions until Show Again; it
  stays in the catalog. Hidden names are kept per gateway and follow the person's devices (§9.3).
  Remove puts a plugin back in Suggested (the app's) or the catalog.

### 9.3 Hidden Suggestions on every device

`HiddenSuggestions`, `HiddenSuggestionStore` and its two stores (HermesKit,
`Plugins/PluginAnswers.swift`, tested in `HiddenSuggestionsSyncTests.swift`); `PluginHubModel`
holds one gateway's list.

- **What's kept:** each name with its last answer and when: hidden (Don't Suggest Again) or shown
  again (Show Again, kept as a dated tombstone). Two lists merge name by name and the newer answer
  wins, so hiding one plugin on the iPhone and showing another again on the Mac both survive; equal
  dates keep it hidden. A tap starts from every answer that has reached that device and is dated after
  them, even when another device's clock ran ahead; an answer still on its way can outrank it. Tombstones older than 180 days are dropped.
- **This device** (`LocalHiddenSuggestions`): UserDefaults, under the gateway's id on this device.
  A list from before tombstones (names and dates) is read as all hidden and rewritten.
  Forgetting a gateway drops this device's copy only.
- **Every device** (`CloudHiddenSuggestions`): iCloud key-value storage as well, in builds with the
  iCloud key-value entitlement (`HermesICloudKeyValueSync` set in Info.plist). Every device asks
  the gateway for its machine's name (`GET /api/system/stats` `hostname`); the key is
  `hidden-suggestions.` and the first 32 hex digits of that name's SHA-256, trimmed, lowercased and
  without `.local`, so it's 51 bytes (iCloud allows 64 here) and no URL, address, key or token the
  person typed goes into it. Each read and write merges this device's copy with iCloud's and writes
  the result to whichever lacks it, then calls `synchronize()`; so does the app each time it
  becomes active, launch included.
  `didChangeExternallyNotification` (another device, or the first sync) merges the changed keys
  into each gateway that uses them and Suggested and Hidden Suggestions follow on screen. Over
  quota, or another Apple Account (or none), this device's copy stays as it is and is never wiped;
  the next read or write merges it with whatever iCloud holds then. A copy in iCloud this version
  can't read is left for the newer version that wrote it.
- **Which applies** shows in Settings → Setup → On This Device → Hidden Suggestions
  ([setup.md](setup.md) §4.22): synced, this device only because iCloud is off or signed out (with
  the steps to sign in), or this device only because the build has no iCloud entitlement.
- **The entitlement** ships in every iPhone and iPad build and in the Mac's Release builds:
  `com.apple.developer.ubiquity-kvstore-identifier` = `$(TeamIdentifierPrefix)$(CFBundleIdentifier)`
  (`Push/App/Hermes-iOS.entitlements`, `Push/App/Hermes-macOS.entitlements`), so the iPhone, iPad
  and Mac apps share one store (and the dev app its own). iCloud with key-value storage is on for the
  App IDs `co.caffeinatedcode.hermes` and `co.caffeinatedcode.hermes.dev`, and releases sign with
  profiles that carry it ([releasing.md](releasing.md)). `HermesICloudKeyValueSync` in Info.plist
  follows it, from the `HERMES_ICLOUD_KEY_VALUE_SYNC` build setting (`project.yml`). Mac Debug
  builds ("Hermes Dev") go without: the entitlement would need a development profile, which only a
  developer portal change makes, so they keep hidden names on that Mac, as above. A device build
  of the dev app on an iPhone or iPad needs its development profile refreshed in Xcode once.

## 10. Open points

- **Someone at the keyboard elsewhere.** Hermes Agent 0.23.4 and newer tell plugins who is watching
  a chat and how long each client has been idle (`ctx.session_viewers()`), so the push plugin could
  skip a phone's alert while the person types in Hermes Desktop or the terminal. Which notices to
  quiet and after how long is a decision for [notifications.md](notifications.md) first; the plugin
  sends them all today, and 0.23.1 has no such call.
- **The official Hermes Mobile connector** pushes the same moments as `hermes-app-push` (§5.5). A
  person who uses both apps gets each alert twice; neither plugin knows about the other.
- **Two gateways on one machine** (another port, the same `hostname`) share one iCloud list of
  Hidden Suggestions (§9.3): Hermes reports no id of its own that every device reads the same.
- **Git links** install as they did (`install {repo, ref, enable: true}` from Install from a Git
  Link…). The design's review first (install with `enable: false`, read the manifest, review, then
  `toggle`) needs the manifest's hooks, which `plugins.manage list` doesn't report.
- **"Asks for more access" on a catalog update** shows once `update` has answered
  `consent_required`; Hermes has no call that says so beforehand.
- **The app's own plugins in Hermes's catalog** (the design's §13): until they're submitted, Hermes
  calls them a custom source and the review says so.
