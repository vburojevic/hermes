# Push notifications

Hermes keeps working after the person leaves the app. Notifications bring them back when it
matters: Hermes is paused waiting for them (an approval, a question, a password), a long reply
finished, a scheduled task ran or failed, a Bot mentioned them in a group chat, or a Board card
needs them. A Live Activity shows a long turn while the phone is locked.

This doc covers how a notice travels from the gateway to the device, what each Hermes event sends,
answering from a notification, the Live Activity, permission and settings, and the Apple setup.

The code lives in `Tools/hermes-app-push/` (the Hermes Agent plugin), `Relay/` (the relay),
`Packages/HermesKit/Sources/HermesPush/` (notices, categories, crypto, preferences, Live Activity
state; shared with the extensions),
`Packages/HermesKit/Sources/HermesKit/Networking/AppPushClient.swift` (the plugin's commands),
`Push/App/` (`PushCenter`, `PushResponder`, `TurnActivityController`, `MacNotifier`, the
settings and sheets), `Push/NotificationService/`, `Push/NotificationContent/` and
`Push/Widgets/`. The app's push layer compiles under `HERMES_PUSH`, which the app target sets.
The mock plays the plugin (`Tools/mock-hermes/push.py`); how to run it end to end is in
[development.md](development.md).

Design component names: `notification`, `notificationApproval`, `notificationExpanded`,
`notificationActions`, `notificationQuestion`, `notificationExpandedQuestion`,
`notificationActionsQuestion`, `notificationReplyField`, `notificationTask`,
`notificationTaskFailed`, `notificationBot`, `notificationStack`, `notificationHidden`,
`bannerInApp`, `liveActivity`, `liveActivityNeedsYou`, `liveActivityDone`, `islandCompact`,
`islandCompactNeedsYou`, `islandExpanded`, `permissionPrime`, `settingsNotifications`,
`settingsNotificationsOff`, `macSettingsNotifications`, `pushSetup`, `pushSetupWaiting`,
`macNotification`.

Hermes names come from the Hermes Agent source: the plugin hooks (`hermes_cli/plugins.py`
`VALID_HOOKS`, `ctx.register_hook`), `command.dispatch` (`tui_gateway/methods_tools.py`),
`approval.respond` and `request.answer` (`tui_gateway/methods_prompt.py`), the approval queue
(`tools/approval*.py`) and `POST /v1/runs/{run_id}/approval` (`gateway/platforms/api_server.py`).

## 1. How a notification gets to the phone

Hermes Agent has no Apple push support. Over the backend socket the app hears everything, but iOS
suspends the app and closes the socket soon after it goes to the background. So:

```
Hermes gateway ── plugin "hermes-app-push" ──HTTPS──▶ push relay ──APNs──▶ iPhone / iPad
   (hooks)          seals each notice per device      (push.hermesapp.dev,   Notification Service
                                                       holds the APNs key)    Extension opens it
```

### 1.1 Gateway plugin

`hermes-app-push` (`Tools/hermes-app-push`) is a standalone Hermes plugin. People install it with
`hermes plugins install … --enable` in the Hermes root and in every profile, since each Bot's
profile has its own plugins, then restart the gateway ([plugins.md](plugins.md) §2; the app's Set
Up Push sheet, §5). Updating and what works without it are in [plugins.md](plugins.md) too. It
registers:

- Hooks: `pre_approval_request` / `post_approval_response` (approvals), `on_human_input_request` /
  `on_human_input_resolved` (questions and password prompts), `pre_llm_call`, `post_llm_call` and
  `on_session_end` (replies, the Live Activity and chats kept current while the app is away),
  `pre_tool_call` (the Live Activity's step and a `clarify` call's questions),
  `on_room_member_activity` (group chats), `kanban_task_blocked` and `kanban_task_completed`
  (the Board).
- A delivery platform, `apppush` (`ctx.register_platform` with `standalone_sender_fn`), so a
  scheduled task's `deliver: apppush` or `failure_deliver: apppush:fail` reaches the app.
- A watcher in the gateway process for what Hermes has no hook for: Board cards ready for review or
  stopped (the boards' events), and the curator's tidies (each profile's
  `logs/curator/<run>/run.json`, every 30 s).
- The `/app-push` command the app talks to (§1.2).

Every hook only does bookkeeping and queues; one background thread talks to the relay, so a slow
relay never delays a prompt or a turn. A gateway process runs one watcher however many profiles it
serves: every 5 s while a card runs or the boards just changed, slowing to 30 s while they're quiet.
Settings in `config.yaml` under `plugins.entries.hermes-app-push.settings`: `relay_url` (default
`https://push.hermesapp.dev`), `gateway_name` (default the machine's host name) and the watcher's
`card_poll_seconds`, `card_idle_poll_seconds` and `tidy_poll_seconds` ([plugins.md](plugins.md)
§5.3). Its state lives in `<Hermes root>/plugin-data/hermes-app-push`.

### 1.2 Registration

Plugins can't add gateway RPC methods, so the app calls `command.dispatch {name: "app-push",
arg: "<command> <json>"}` on the backend socket and reads one line of JSON from `output`
(`AppPushClient`). Error 4018 (4001 `unsupported_command` on the session authority) means the
plugin isn't installed or isn't enabled. This needs Bot Mode: without a backend link the gateway
shows "Needs Bot Mode" (§5).

On a socket the session authority serves (Hermes Agent 0.23.3 and newer, `gateway.ready` says
`session_authority`), every command runs in a session of the profile it names, and one without a
session is refused 4001 `not_found`. Before, that read as "Can't check". So the socket adds a
session to a command that has none (`GatewaySocket`, `CommandDispatchSession`): that profile's Bot
Chat, found by its title (hidden ones too) and resumed, or created hidden with that title as Bot
Mode creates it, once per socket and profile. No turn runs in it, so no new chat shows. When Hermes
answers that the session is gone (closed or deleted elsewhere), the socket looks it up again once
and sends the command once more; a second refusal is the error. A command a chat sends keeps its
chat, and an older Hermes gets the command without a session, as before. `/app-widgets` and
`/memory` go the same way.

| Command | Arguments | Answer |
|---|---|---|
| `register` | `device_id`, `token` (APNs, hex), `topic` (bundle id), `environment` (`development` / `production`, from the provisioning profile), `public_key` (base64 X25519), `platform` (`ios` / `ipados`), `name`, `app_version`, `preferences` | `ok`, `gateway {id, name}` (the relay installation id and the gateway's name), `relay` (`ok` or the error), `devices` |
| `unregister` | `device_id` | `removed` |
| `preferences` | `device_id`, `preferences` | the stored preferences |
| `presence` | `device_id`, `state` (`foreground` with `session_id`, `running`, `away`), `live`, `sync` (with `away`: the chats to keep current, at most 20), `unread` and `muted` (with `away`: `{chats, rooms}`, the chats the app icon badge counts, one session id each, and the muted ones, when it counts unread chats) with `listed` (every chat its list shows, the only ones the plugin may add; 1.4.2), `unmarked` (the listed chats Hermes never marked, which it adds only once a `read` names them; 1.4.7), `badge_others` (what the person's other gateways add to the badge; plugin 1.4.0) and `badge` (what the icon shows as the app leaves; 1.4.5) | `open` (open requests), `read` (the last six hours' reads, as notices list them; 1.4.6) |
| `read` | `device_id` (the device that read), `chats` (session ids: each chat's id and its lineage root, a Bot Chat's stored id), `rooms` (group room ids). Plugin 1.4.0 | `ok`, `open` |
| `activity` | `device_id`, `token` (none to end), `session_id`, `activity_id`; from plugin 1.5.0 `card_id` (the activity a push started for a card, §4.3), or `start_token` (Board work's push-to-start token, hex, empty to stop) with `app_id` (the app's id for this gateway) | `ok`, `version` |
| `status` | `device_id` | `version`, `gateway`, `relay_error`, `devices`, `registered`, `preferences`, `open`, `read` (1.4.6) |
| `test` | `device_id` | sends a test notice now |
| `host` | none | `host {os, machine_id, jobs}`: Hermes's launchd jobs on the gateway's Mac and how launchd runs them, for Settings → Setup → Priority ([setup.md](setup.md) §4.17; plugin 1.3.0) |

- On iPhone and iPad, once there's permission and an APNs token, the app registers with every
  connected gateway, then checks again hourly, when the gateway comes back online and when the token
  changes. A check that finds no plugin or fails waits 30 s, then twice as long each time, up to an
  hour; the Set Up Push sheet asks at once.
- `relay` in `register` and `relay_error` in `status` say whether the plugin can reach the
  relay. An answer without the field reads as unknown, never as ok (`AppPushClient.RelayHealth`):
  the row and Setup say "Couldn't check the push relay" with Check Again (§5).
- `device_id` is this installation's id (survives updates, not reinstalls). The gateway's relay
  installation id names it in notices; the app keeps the mapping in its App Group.
- Preference changes go to every gateway with push on, 0.6 s after the last change.
- While the app is in front it reports `presence foreground` to each gateway with the chat open on
  that gateway in a visible scene (none when no visible scene shows it), every 50 s or when that
  chat changes (the plugin forgets a report after 75 s), and `away` as it leaves, naming the chats
  to keep current meanwhile (`sync`, §2). Each iPad scene keeps its own gateway, so two scenes on
  two gateways each tell theirs; scenes on the same gateway share its open chat (`VisibleChats`,
  `WindowGateways.visibleGateways`). A scene in the background shows nothing.
- Removing a gateway from the app, or Stop Notifications on its detail page, sends `unregister`.
  On every device a stop sticks (`PushShared.stopPush`, kept by gateway in the App Group, on the
  Mac in the app's own defaults): every check after it (the page's, the hourly one, a new push
  address, the gateway coming back, a relaunch, and on the Mac a read or the Dock's) asks
  `gatewayCheck`, which answers `stopped`, so this device never registers there on its own again,
  and a plugin that still lists it (the stop was made while the gateway was away) hears
  `unregister` again. The Mac is on no list, so for it the stop means its checks ask the gateway
  nothing: the row stays stopped and the gateway's requests stay off the Dock (§1.6, §2 Badge).
  Set Up… on the gateway's row clears the stop (`resumePush`) and the Set Up Push sheet registers
  again (on the Mac, checks again). A check reads the stop before it asks the gateway and again
  once the gateway answers: a stop made meanwhile wins (what the check registered hears
  `unregister`, and the row stays stopped), and Set Up made meanwhile keeps the device on. Removing
  the gateway forgets the stop, so added again it registers like any new one. Before, the page's
  own check registered the device again at once, and the Mac kept no stop: its next check, at most
  30 s later, showed the gateway on and counted its requests on the Dock again.
- Reading a chat, a Bot or a group chat in the app (opening it, or Mark as Read) sends `read` to
  that gateway, at most once a second with everything read meanwhile (§2, Reading). Until the
  plugin has them the reads wait on the device (`PushReadQueue`, kept across launches), in front or
  not: a gateway that can't be reached gets them when Bot Mode is back, a failed send goes again
  after 5 s, 15 s, 45 s, then up to every 5 minutes, and an app that hasn't checked for the plugin
  yet (a Mac app opened but never brought to the front) checks first. Each goes once: a read whose
  chat has news since it was read is dropped, since the plugin would stamp that news read. Waiting
  reads are judged against the chat list fetched since Bot Mode came back, never one from before
  the outage or the launch; a read of a chat the list doesn't show yet waits for it, up to six hours
  (as long as the plugin remembers reads). A gateway without the plugin, or an older plugin that
  answers `read` with an error, drops them.
- `start_token` goes only to a plugin at 1.5.0 or later (`AppPushClient.startsBoardWork`, from the
  version `register` and `status` answer). An older plugin reads an `activity` call without `token`
  as "the chat's activity ended", so it is never sent one; Settings offers the plugin update
  once the app has one to install (§5).

### 1.3 Encryption

The plugin seals each notice for each device: an ephemeral X25519 key, HKDF-SHA256 (salt = the
ephemeral public key ‖ the device public key, info `hermes-app-push v1`, 32 bytes) and
ChaCha20-Poly1305. The envelope is `{"v": 1, "epk": base64, "box": base64(nonce ‖ ciphertext ‖
tag)}`, CryptoKit's `ChaChaPoly.SealedBox.combined` (`PushEnvelope`, `crypto.py`). Alert pushes
carry it in `payload.hermes`; Live Activity updates in `content-state.sealed`.

Each gateway's push plugin (one relay installation, which the profiles of one Hermes share) gets
a device key of its own (`PushShared.deviceKey(installation:)`). The app asks the plugin which
installation it is (`status`) the first time, then registers with that installation's key, and
deletes the key when the gateway is removed (`PushShared.forget`). A notice opens with one key
only, so it's from that installation whatever it says about itself: one that names another
installation, or comes from a gateway no longer in the app, keeps the relay's kind-only alert and
can't be answered (`PushShared.open`). Live Activity states open with their gateway's keys.
Builds before this sealed every gateway's notices to one shared key; it keeps opening notices of
known installations until each gateway has registered with its own, and is then deleted.

The service extension stores the opened notice in the notification's `userInfo`
(`hermes.notice`) for display, but nothing that answers a request trusts that copy: the app, the
content extension and background pushes open the envelope again with the device key
(`NotificationDelegate.notice(from:isRemote:)`). Anyone controlling the relay could write a plain
`hermes.notice` of their own. A plain notice counts only in a notification the app posted itself
(the Mac's).

The relay sees only the routing fields APNs needs (device token, environment, topic, push type,
priority, collapse id, expiration), the `aps` fields (category, interruption level, relevance,
sound) and a kind-only fallback alert ("Hermes needs your OK", "Open Hermes to see it."). Every
command or prompt text the plugin puts in a notice goes through Hermes's own redactor first; when
the redactor can't run, the text is left out. Hooks never hand a secret, password, code or sudo
password to plugins, and the plugin never sends one ([quick-actions.md](quick-actions.md)).

The device key is made by the app on first registration and kept in the Keychain, in an access
group the extensions share, readable after first unlock, on this device only (never backed up or
synced). Only its public half leaves the device.

### 1.4 Relay

A small HTTPS service run by Caffeinated Code at `https://push.hermesapp.dev` (`Relay/`, a Convex
app behind a Vercel rewrite). It holds the APNs key, stores no content and needs no account:

- `POST /v1/installations {client, name}` → `{installation_id, secret}` on a gateway's first
  contact. The relay keeps only a hash of the secret; the plugin keeps the secret owner-only in its
  data folder. 20 registrations an hour per address, as the Vercel proxy saw it (calls that
  skip the proxy share one bucket).
- `POST /v1/push` with `X-Hermes-Installation` and `Authorization: Bearer <secret>` → APNs's answer
  `{status, reason?, apns_id?}`. 120 pushes a minute and 5,000 a day per gateway.
- It refuses anything that could carry content: topics other than the app's, alert titles and
  bodies other than the kind-only ones, `aps` fields it doesn't forward, payloads without a sealed
  envelope, Live Activity states other than `{phase, sealed}`, and payloads over 4 KB. Its logs say
  only the push type, environment and APNs status.
- A token APNs calls dead (410, `Unregistered`, `BadDeviceToken`…) makes the plugin forget that
  device.

### 1.5 Notification Service Extension

`HermesNotificationService` (`NotificationService.swift`) opens each notice with the device key and
fills the notification (`NoticePresentation`): text in the device's language with the app's own name
for the gateway, the per-gateway category (§2, Hidden details), the badge, and for a Bot's message
(or a Bot's reply) a communication notification (`INSendMessageIntent`, the Bot's face as
`INImage`, rendered by the app into the App Group). The plugin tags a Bot Chat's notice with the
Bot's profile, except the primary Bot's (the gateway's own profile): the app shares each Bot's own
chat by session id (`PushShared.botChats`, from the roster's `canonical_session`), so that Bot's
notices still carry its name and face (`PushNotice.nameBot`). On a gateway that runs under a Bot's
profile every chat's notice carries that profile, so it shows that Bot's name and face when Bot
Mode lists it: that profile is who answered, with its own model, memory and persona, so its name
says who replied. A tap still opens the chat it came from (§3). It also clears delivered notices
for requests answered elsewhere and for chats read since (`read`, §2 Reading), adds the notice's
chat to the unread list and sets the badge (§2, Badge). If anything fails or time runs out, the
notification keeps the relay's kind-only text, never content. A notice it couldn't open (no key,
a newer format, a damaged envelope, out of time) is counted in the App Group with its reason and
envelope version (`PushShared.noteUnreadable`), and Settings → Notifications shows it with the
reason's fix and Check Again (`docs/errors.md` §13.2 `push.undecryptable`).

### 1.6 Mac

The Mac app hears its chats over its own connections and posts local notifications (`MacNotifier`,
`UNUserNotificationCenter`) only while it runs, and only when Hermes isn't in front or the chat
isn't on screen. A chat open in any visible window counts, on that window's own gateway: two windows
on two gateways each keep their chat quiet, and a minimized window's chat notifies again. Behind
other apps or with the screen locked no chat is on screen (`PushCenter.visibleChats`,
`BotRoster.isInFront`): the open chat's reply posts its notification as it counts on the Dock.
Before, the scene stayed active behind other apps and the open chat never counted, so that reply
did neither. Answers go straight back through the chat. The Mac checks that the plugin is there
(`status`) but doesn't register, so the relay never pushes to it. It remembers the gateway's
installation from that answer and asks `status` again every 30 s for the open requests, which its
Dock badge counts as the iPhone's icon does (§2 Badge). A click opens where a push's tap does, by
the same rules (§3).

After Stop Notifications the Mac keeps the stop until Set Up… (§1.2): the gateway's row shows "You
stopped notifications from this gateway." with Set Up…, its checks and reads ask the plugin
nothing, its open requests stay off the Dock, and its chats post no notifications on the Mac
either. Its unread chats still count on the Dock, like any gateway's.

Not built yet: notifications on the Mac while its app is closed (the plugin already understands a
`running` presence with the chats the Mac notifies about itself, `live`).

Privacy copy in Settings says this plainly: "They are encrypted on the gateway; only this device can
read them, and they reach Apple through our relay."

## 2. What sends a notification

| Hermes event | Notification | Category / actions | Interruption level | Thread | Design |
|---|---|---|---|---|---|
| Approval: `pre_approval_request` on the gateway or transport surface, or a card fill's `vault-payment` (plugin 1.4.3; not a coalesced follower) | "Hermes needs your OK" ("Ada needs your OK" for a Bot) · chat title · "Run `<command>` on `<gateway>`?" (one line, clipped at 80) | `APPROVAL`: Allow Once, Deny (destructive), More Options…. `APPROVAL_APP`: Open in Hermes only, for a command Hermes's safety check flagged (`smart_denied`), a card fill ("Fill your card on amazon.com?", surface `vault-payment` or a "Fill payment card '…'" command, [web.md](web.md) §4.3), a command the notice doesn't carry whole, and on the Mac for one the banner can't show whole (§3) | Time Sensitive | session | `notificationApproval`, `notificationExpanded`, `notificationActions` |
| "Save to memory?" (an approval whose description starts with "Save to memory", Ask Before Saving on) | "Hermes wants to remember something" · chat · the entry | `MEMORY`: Save, Don't Save. `MEMORY_APP`: Open in Hermes only, for an entry the body can't show whole (§3) | Active | session | `notificationApproval` with memory copy ([memory.md](memory.md)) |
| Question: `on_human_input_request` `clarify` | "Hermes has a question" · chat · the first question | `QUESTION`: up to 3 choices (for a single, single-select question), Reply… | Time Sensitive | session | `notificationQuestion`, `notificationExpandedQuestion`, `notificationActionsQuestion`, `notificationReplyField` |
| Password: `on_human_input_request` for `sudo`, secrets and other value prompts | "Hermes needs a password" · chat · "For `<command>`" for sudo (never the value) | `PASSWORD` (`OPEN` on the wire): no actions; opens the chat with its card docked | Time Sensitive | session | `notificationApproval` text variant |
| Turn finished: `pre_llm_call` → `on_session_end`, completed with text, when the turn ran at least the Replies threshold (30 s) or this device was watching the chat when it started and has left since | chat title (or the Bot) · the reply's first 4 lines | `REPLY`: Reply… | Active | session | `notification` |
| Scheduled task delivered (`deliver: apppush`, `failure_deliver: apppush:fail`) | task name · "Failed" when it failed · the result's first lines | `TASK`: Open | Passive (Active if failed) | `task:<job id>` | `notificationTask`, `notificationTaskFailed` |
| Bot message in a group chat: `on_room_member_activity` `message.delta`, settled after 5 s of quiet | Bot name · room · the message's first lines | `MESSAGE`: Reply… (a communication notification) | Active | `room:<id>` | `notificationBot` |
| Board card needs you (`kanban_task_blocked`, waiting on a person), is ready for review or stopped (the watcher: `review_requested`, `gave_up`, `crashed`), is done (`kanban_task_completed`) | "Ada needs you on “…”" with the question; "Ready for review"; "Stopped"; "Done" | `CARD`: Reply…, Open (needs you); `BOARD`: Open | Time Sensitive for needs-you; Active for review and stopped; Passive for done | `board:<board>` | `notificationApproval` with card copy ([board.md](board.md)) |
| A widget request: a reply (`on_session_end`) with an `approval`, `choice` or `form` that isn't resolved (`hermes-app-widgets`: a directive whose widget is in its store, or an inline block), whatever the Replies threshold | "Hermes needs your OK" ("Ops needs your OK") · chat · the widget's title; a private one says only "Hermes sent a request" | `OPEN` only (kind `widget`): answered on its card, where Face ID and the signature are ([widgets.md](widgets.md) §12). Its claim (`pre_tool_call` on `widget` claim or resolve) withdraws it | Time Sensitive for approvals, else Active | session | `notificationApproval` with widget copy |
| The curator tidied and changed something (the watcher) | "Hermes tidied its skills" · "Merged 2 overlapping skills and archived 3 unused ones." | `OPEN`: opens Tidying | Passive | `learned:<profile>` | [learned.md](learned.md) |
| Send a Test Notification (a gateway's detail page) | "Push notifications are on" · "Home Server can reach this device." | `OPEN` | Active | — | — |
| Answered anywhere, timed out or cancelled (`post_approval_response`, `on_human_input_resolved`) | The delivered notification goes (a background push) | — | — | — | — |

Not built yet: notices for a finished background process or side task. The plugin sends none
(helpers don't notify on their own), and the `background` preference is kept only for older apps.

Board cards and tidies follow the Scheduled tasks setting: a card that needs you or stopped counts
as a failure; review, done and tidies need All.

A turn that ends in Hermes' silence marker (`[SILENT]`, `NO_REPLY`; for a routine's output also
`[SILENT]` with a note after it) is the agent choosing to say nothing. Hermes delivers nothing for
it and the app hides it in the chat, so the plugin sends no reply for it either (Hermes' own
`gateway.response_filters` rule, plain markers on an older Hermes; plugin 1.2.1).

Rules:

- **Grouping.** `threadIdentifier` is the chat (session), room, task, board or profile, so a chat's
  notifications stack (`notificationStack`); the chat title is the subtitle.
- **One per request.** `apns-collapse-id` is the request id, so a repeat replaces, never duplicates.
  Replies collapse per chat, task results per job, card news per card, tidies per profile.
- **Size.** The relay and APNs take 4096 bytes. The plugin clips each text by UTF-8 bytes (a command
  600, a body 400…), between characters and marked "…", so a clipped command offers no Allow (§3).
  A notice still over the limit drops the oldest reads it lists, then halves its longest text until
  it fits (`notices._fit`; plugin 1.4.1).
- **Withdrawing.** When a request settles (answered anywhere, timed out, cancelled), the plugin
  sends every device a background push (`withdraw`, with the request ids, the open count and, from
  plugin 1.4.6, the latest reads as notices list them). The app removes the delivered notifications,
  updates the badge and moves the Live Activity back to working. Each new notice also lists recently
  settled requests (`resolved`), and the service extension clears their notifications and any
  "needs you" notification more than a minute past its deadline. In the chat, a cancelled request
  leaves a receipt ("Hermes stopped waiting · no answer in time", "Answered on another device").
  Stop settles a waiting approval too: Hermes ends the wait interrupted and fires
  `post_approval_response` with `cancelled` (`on_human_input_resolved` for a question), so the
  request goes then.
- **Open requests are only what someone can still answer** (plugin 1.4.8, #86). The plugin counts,
  and every notice, answer and badge push carries, only the requests whose wait is still on: not one
  past its deadline (30 s after it, for its own close to land first), not one without a deadline
  (a widget that asks without `expires_at`, a question when `agent.clarify_timeout` is 0) after six
  hours, and not a question, approval or password prompt whose Hermes process has ended (each
  request keeps the process that waits on it). A restart or a crash ends that wait with no hook, and
  before 1.4.8 the request stayed counted: every device's icon read 1 with every chat read and
  nothing to answer, in front too. When a turn ends (`on_session_end`, however it ended), a question
  or approval left open in its chat closes and is withdrawn, and a gateway that starts closes what
  the last one left (`Store.sweep`) and withdraws it, so a device away from the app gets its badge
  push. Each request that goes this way is listed as settled (`resolved`) on the next notice.
- **Keeping chats current.** Leaving the app, the iPhone or iPad names the chats it keeps current
  while away (`presence away` with `sync`): the one on screen, the Bots' own chats and the five
  most recent chats in the list, at most 20 (`BotWorkspace.chatsToKeepCurrent`). The plugin keeps
  that list for a day. When a turn ends in one of them (`on_session_end`) and the device isn't
  back in the app, it sends a background push (`sync`, with the chat ids), at most one a minute per
  device: a change inside the minute waits for it, and goes then. The app reads those chats'
  stored rows over HTTP, with the chat list, and keeps them on the device (`keepCurrent`, at most
  20 s), so they show as they are when the person comes back, even before the socket has. It only
  reads: attaching a chat would bring the socket back in the background. iOS also runs an app
  refresh now and then (`co.caffeinatedcode.hermes.refresh`, `.backgroundTask(.appRefresh)`,
  asked for 15 minutes after leaving) that reads the same chats, for when no push comes: iOS
  rations background pushes, and none reach an app the person force-quit.
- **Expiry.** Approvals time out after `approvals.timeout` (default 300 s), questions after
  `agent.clarify_timeout` (default 3600 s), sudo prompts after 120 s and other value prompts after
  300 s. `apns-expiration` is the deadline (24 hours for other notices) and approvals get relevance
  1.0. The expanded view says how long is left ("It expires in 4 minutes if no one answers").
- **Not in the open chat.** The plugin sends nothing for the chat a device shows; a request held
  back that way goes out when the person leaves. In the app
  (`userNotificationCenter(_:willPresent:)`, `PushCenter.presentation(for:)`), a notice for a
  chat on screen (open in any visible window or scene, on the notice's own gateway) doesn't
  banner: its card docks above the composer, and a request goes quietly into Notification Center
  in case the person walks away. Other chats banner (`bannerInApp`); task results and tidies
  only go into the list.
- **Reading.** A chat read anywhere leaves no notifications behind for it.
  - On the device that read it (opening it, or Mark as Read, chats, Bots and group chats alike)
    the app removes the chat's delivered notifications at once: replies, Bot and group messages,
    never a request still waiting for an answer, a task result or a card. It decides from what each
    notification carries (`hermes.notice`, or the sealed envelope when the extension didn't run)
    and removes only those sent before the chat was read (`ReadNotices`). It does the same for
    chats read elsewhere whenever it learns of the read (`sessions.changed`, the list, coming back
    to the app, an app refresh), and on the Mac for its own notifications.
  - The app tells the gateway (`read`, §1.2), whenever it can be reached: a read waits on the device
    until the plugin has it, so one made on a Mac behind other apps, or never brought to the front
    since it opened, still reaches the other devices (Bot Chats too: their Mark as Read goes to
    Hermes in front or not, while what a Bot writes in a chat left open behind other apps stays
    unread elsewhere). Before, such a read was dropped. The plugin remembers each read for six hours
    and lists the latest in every notice (`read: {chats, rooms}` with the times), so the service
    extension clears those chats' notifications whenever the next one arrives.
  - Devices that aren't in the app and were sent a reply or Bot message for a chat read since, or
    count it in their badge, get a background push (`read`, with the chats and rooms read since the
    device was last in front and when each was read, at most 40 each, and the open count): the app
    removes their notifications and sets the badge. At most one a device every 30 s (a read
    inside the window waits for it), collapse id `read`, and none when the plugin neither sent
    that device anything for those chats nor counts them there: iOS rations background pushes to
    two or three an hour, and none reach an app the person force-quit. What a push doesn't reach,
    the next notice, the next app refresh or coming back to the app catches up.
  - A device that counts unread chats in its badge told the gateway which ones as it left
    (`presence away` with `unread`, `muted` and `listed`). The plugin keeps that set, adds the chats
    it notifies the device about that the app lists (not the muted ones), drops chats read anywhere,
    and when the number changes while the device is away sends a badge-only push (`aps {badge}`,
    nothing shown, priority 5, collapse id `badge`, plus `badge_others`), so the Lock Screen's
    badge is right even when the app isn't woken.
  - The icon never keeps a count the person can't see (plugin 1.4.5). Leaving, the app says what its
    icon shows (`badge`) and takes the `open` count the gateway answers, so a count kept from a
    notice hours ago (requests answered elsewhere while the phone slept, whose background withdraw
    iOS dropped: 8 on the icon, 0 unread chats) goes then. When the icon's count isn't the plugin's
    (or an older app doesn't say), a badge push sets it. A request's notice counts as shown on the
    devices it went to, and a withdraw is followed by a badge push, so a request answered elsewhere
    comes off the icon even when the withdraw never arrives. In front, the open count is read again
    as soon as Bot Mode comes online, not at the next presence 50 s later.
  - News read before its notice goes is news the person has seen (plugin 1.4.6): a reply whose chat
    was read on some device after the answer landed, or a Bot's message in a group chat read while
    it settles (the 5 s before it notifies), goes to no device and counts on none. The Mac with the
    room open used to leave a count for it on the sleeping phone until the app was opened.
  - Group chats have no read mark on the gateway (`docs/inbox.md` §1), so the plugin's reads are
    how a room read on one device reaches the others: an app that hears of one (the `read` push,
    or a notice's list, applied when it next comes to the front, and from plugin 1.4.6 the answer
    to its `presence`, every 50 s in front, and the Mac's `status`, every 30 s) marks the room read
    too, unless it moved since. A room read on the Mac while its Bot's message settled sends no
    notice to carry the read, so without those answers it stayed unread on the iPhone.
- **Badge** counts unread, unmuted chats, Bots and group chats (one each, however many messages)
  plus open "needs you" requests across gateways by default (Settings → Notifications → App Icon
  Badge, Dock Badge on the Mac → Unread Chats; Needs You counts only the requests). A hidden Bot
  (folded under "Hidden · N") counts like a muted one: never on the badge or in the Bots count, on
  any device, and its chat leaves what the extension and the plugin may count (`BadgeScope`,
  `countableChats`, `listed`), while its own row still shows its news. Its notices are unchanged. It
  once left the icon at 1 with nothing unread in the list. Requests: each gateway's latest `open`
  count, ignoring counts older than six hours. The app asks a gateway's plugin for it, and for reads
  made on other devices, only while Push is on there, so on an iPhone or iPad without notification
  permission (which shows no badge anyway) neither reaches the count. In front, and on the Mac
  whenever it runs, a gateway's count adds no more than the app shows waiting there
  (`PushShared.recordShown`, `ShownRequests`): the approvals and questions on its chats' cards and
  docks, plus one for each chat or group chat whose row waits on the person. The plugin's `open` is
  only a number, and an older plugin's count for a request nobody could answer held both devices'
  icons at 1 with nothing waiting (#86). A widget that asks counts on the icon while the app is away
  (its notification) but not in front, where its card is in the chat. What the app counted lapses
  after two minutes (it counts again at least every 50 s in front), and the iPhone drops it as it
  leaves: away, a plugin's count stands alone (1.4.8 never counts a request nobody can answer). A
  plugin before 1.4.8 still may, so as the iPhone leaves, what that gateway counts beyond what the
  app showed (its last count, and its answer to `presence away`) stays off the icon until the app is
  back in front (`PushShared.leave`, `recordLeavingOpen`), in the app and in the service extension,
  while a request that comes in meanwhile adds to it. When the app already knew of such a count as
  it left, it sends that plugin no unread lists, so it sends no badge-only pushes, which would set
  the stale count again; reads elsewhere then reach that iPhone's icon when a notice or the app next
  runs. A request that went stale in the moments before the app left, which it hadn't heard of yet,
  can still come back with that plugin's next badge push. Counts kept for a gateway the app no
  longer has go (`keepUnread`). Removing a gateway sets the badge at once without its requests and
  chats (`PushShared.forget`), and Stop Notifications without its requests (`stopPush`): its chats
  still count, like any gateway's. On every device its requests stay off until Set Up…: a stopped
  gateway's checks and reads record none (§1.2), and the badge leaves out any count it still holds
  for a stopped gateway. Before, it stayed until the app next counted (the Dock's 30 s check, the
  iPhone's next activation or push), and Stop Notifications dropped its chats too until its next
  count; on the Mac, with no stop, the next check put its requests back. A removed gateway's own
  `UnreadStore.update()` still ran for a moment, first as its last turn finished, and recorded its
  chats again, so the app takes no counts for a gateway removed while it runs. Removing the last
  gateway once set 0, then its count again a second later, and it stayed: with no gateway left
  nothing dropped them. No gateways at all is a list not read yet (at launch), which drops nothing.
  On the Mac the Dock takes the new count in the same turn when a gateway is removed or stops
  notifications; set once the removal and its redraw were done, it came more than a second late. In
  front, the app counts again as soon as a row starts or stops waiting on the person, so a new
  request reaches the Dock at once. Chats: one list per gateway in the App Group
  (`PushShared.unread`; the Mac has no App Group, so its lists live in the app's own defaults,
  and an empty group name counts as none: a suite named "" kept nothing between launches, and in
  a running app it read back the empty lists of launch seconds after each write, so the Dock fell
  to 0 with unread rows in the list until the next count, every 30 s, and again after it), which
  the app writes whenever its counts move (`UnreadStore`), the service extension adds a chat to
  when a reply or message for it arrives (unless it's muted), and every read takes chats off. A
  chat the app knows is unread but hasn't counted yet (its count in flight, or a cached one from
  an earlier read, `docs/inbox.md` §1 Counting) keeps what the extension already noted for it
  (`recordUnread(awaiting:)`) and adds nothing of its own: the app's list used to replace the
  extension's, so a reply that woke the app in the background put the icon back to 0 before anyone
  read it. The chat open in front adds nothing; out of front (the app in the background, another
  app in front on the Mac, a locked screen) it counts like any other, and every move in or out of
  front counts again (`docs/inbox.md` §4 Marking read). Only chats the app's list shows ever count
  (`PushShared.countable`, written with the list): a routine's run, a Bot-to-Bot one-shot chat or a
  helper's session is a new session the list never shows, and counting their replies took a badge to
  120 for two unread chats (build 2610210714). A list from before that rule keeps only the app's own
  entries, and lists for gateways the app no longer has go. Everything else the app keeps there
  (`PushShared`) now outlasts a launch on the Mac too: the Dock Badge mode and the mention names in
  Settings → Notifications, the gateways with their mutes and open counts, Talk's entries and the
  device id, so the widgets plugin sees one Mac instead of a new device at every launch.
  A chat is unread on the icon only while its count has a message in it (`docs/inbox.md` §1
  Counting): tool calls, their results, narration, status, a background process's heartbeats and a
  silent answer to them never make it unread. The extension and the plugin add a chat only for a
  `reply` or `message` notice, which goes once per turn that ended with words (`on_session_end`) or
  for a group chat's message, and each keeps one entry per chat or room, so no step or run event
  adds to their count either. The badge (`PushShared.badge`) is set by the app whenever that
  list or a count moves and at launch (`setBadgeCount`, `NSApp.dockTile.badgeLabel`, so the
  Mac's Dock shows it too), by the extension on every notice, and by the plugin's badge-only
  push (`docs/inbox.md` §5). Every push carries absolute numbers, never an increment: a notice
  its `open` count and its reads, a badge-only push the whole count. Each writer works from what
  it knows, so each learns the reads first:
  - The extension takes the notice's `read` list off the list before it adds the notice's chat.
  - A background push (`read`, `withdraw`, `sync`) is followed by its reads and open count before
    the app sets the badge (`PushShared.noteBackground`). Before plugin 1.4.6 only a `read` push
    carried reads, and only for chats the device was sent: a chat counted as the phone left, read
    on the Mac, went off the icon with the badge-only push and came back with the next withdrawal.
  - Woken in the background (a `sync` push, an app refresh), the app reads Hermes' read marks with
    the chats before it counts again (`UnreadStore.catchUpMarks`), never the marks it left with.
  - A chat Hermes never marked (`last_read_at` empty) is read by Hermes' rule (`session_unread`),
    and the list shows it so. Its news counts on no device until a read marks it: the app names
    those chats with what the list shows (`CountableChats.unmarked`, Bot Chats excepted, which
    count by the Bot's read point) and as it leaves (`presence away` with `unmarked`, plugin
    1.4.7), and the extension and the plugin add none of their replies. A read on any app device
    (`read`, or a notice's or push's reads) gives the chat Hermes' mark, so from then on its replies
    count everywhere. Before, its reply counted on a sleeping iPhone from the notice while the Mac
    showed it read, until the iPhone's app ran. Against an older plugin, which counts them in its
    badge pushes, the app names none to the extension (`AppPushClient.namesUnmarked`, from the
    version its last check answered, kept on the device so an app woken in the background names
    them before any check), so the two count alike, as before.
  What the plugin can't hear: a read in another Hermes client (Hermes Desktop, the dashboard, the
  CLI) moves the chat's mark but fires no hook, so a sleeping device's badge keeps that chat until
  the app next runs (comes to the front, or is woken by a push or an app refresh), when it counts
  from Hermes' marks. A chat such a client marks for the first time doesn't count its next replies
  on a sleeping device either, until the app runs.
  - A chat deleted or archived anywhere (another device, Hermes Desktop, the CLI, a prune) leaves
    every device's badge (plugin 1.4.7, Hermes' `on_session_delete`). The plugin drops it from each
    device's lists, and one a device away from the app counts or was sent news for is read on no
    device: that device gets the badge-only push and a `read` push, and every notice lists it with
    the reads, so neither the app, woken, nor the extension counts it again and its notifications
    go. A session Hermes moves to the profile that owns it (`profile_repair`) keeps counting.
    Before, a chat deleted on the Mac left a sleeping iPhone's icon at 1 with nothing unread in
    the list until the app ran. The hook widens what the plugin sees, so the app's move to 1.4.7
    waits for the person's tap on the consent card (`docs/plugins.md` §2.1).
  Known gaps of the same kind, until the app next runs:
  - A chat deleted in a short-lived process (`hermes sessions delete` in a terminal) leaves the
    plugin's count right, but the badge and read pushes wait for the next push, since that process
    ends before they go.
  - A chat archived and brought back with Undo (`docs/inbox.md` §5) leaves sleeping devices' badges
    and its notifications there: Hermes fires `on_session_delete` for the archive but has no
    hook for the unarchive, so the plugin can't put it back. The chat is still unread in the
    list, and counts again once that device's app runs.
  - Reads are timed when the plugin hears them, so a read the app sends late (it waited for a busy
    gateway) can count a newer reply as read, and skip its notice, if one lands in between.
- **Muted chats** are on the device (`docs/inbox.md` §1). The extension delivers their notices
  quietly (`interruptionLevel = .passive`, no sound); approvals, questions, keys and mentions in
  group chats still alert (`PushNotice.quietWhenMuted`, `muteKeys`).
- **Hidden details.** iOS can't vary the hidden-preview text per notification, only per category,
  so each category also exists once per gateway slot (`APPROVAL.3`, 16 slots) whose
  `hiddenPreviewsBodyPlaceholder` names that gateway. With iPhone's Show Previews at When Unlocked,
  a locked phone shows "Needs your OK on Home Server" (`notificationHidden`) and the text after Face
  ID. With Show Message Text off, every notification says only the kind and the gateway ("Reply
  ready on Home Server").

## 3. Answering from a notification

- **Allow Once / Deny** (`UNNotificationAction` with `.authenticationRequired`; Deny also
  `.destructive`). The app wakes in the background, uses the gateway's live backend socket or opens
  a fresh one with the saved sign-in (`PushResponder`), and answers the request the notification
  showed, by id. Allow Once goes only when the notification's text is what this device makes of the
  notice (`PushResponder.showed`): when the service extension didn't run, the text is the relay's,
  and the chat opens instead:
  - `answer.via: "socket"`: the app resumes the session first (`session.resume`) and answers in the
    shape its snapshot asked in (`NotificationAnswer`), never both:
    - Hermes Agent 0.23 lists the session's `prompts`, and takes only `approval.respond
      {session_id, execution_generation, prompt_id, choice: "once" | "deny"}` with exactly those
      keys, from a socket that resumed the session; `session_id` is the runtime id the snapshot
      names, `prompt_id` is the notice's request id (`gateway/session_controls.py`). A request
      the snapshot doesn't list is "Already answered".
    - An older gateway (no `prompts`, or a resume it refuses with no reason): `approval.respond
      {session_id, choice: "once" | "deny", request_id}`. The gateway falls back from a stale
      session id to the request id (`tui_gateway/methods_prompt.py`); `resolved: 0` means it was
      already settled.
  - `answer.via: "run"` (an API server run): `POST /v1/runs/{run_id}/approval {choice, request_id}`
    with the gateway's key; 409 means already settled.
- Allow is offered only for a command the notification shows whole (`PushNotice.answersInBanner`):
  on iPhone and iPad the long-press view shows the command the notice carries; on the Mac, which
  has no expanded view, only a single line of at most 80 characters. The plugin clips a command at
  600 characters, ending the cut with "…", and sends none when its redactor can't run, so a notice
  whose command is cut or empty is never answered from the notification either. Nor is a command
  Hermes's safety check flagged, or a card fill. Those open the chat, where the card shows the whole
  command; the plugin sends both as `OPEN` in the fallback notification, with no request id in
  the Live Activity (`notices.opens_only`; a card fill since plugin 1.4.3). From 1.4.4 a card fill
  is sealed as `smart_denied` too, so app builds from before card fills refuse its Allow as well.
- From plugin 1.4.11 an approval also seals `command_is_exact`, true only when the preview is the
  command itself. Redaction, whitespace folded onto one line (a tab, a newline, a double space, a
  leading or trailing space), the 600-character clip and a cut to fit the 4096-byte payload each
  make it false, and a non-empty incomplete preview always ends in "…" so older app builds refuse
  it too. Such a notice is answered in Hermes, a memory save included; its Live Activity carries no
  request id when the preview itself is incomplete. The app refuses Allow and Save for
  `command_is_exact: false` (`PushNotice.carriesWholeCommand`); a notice from an older plugin has
  no flag and is judged by its length and "…" as before.
- A notice answered in Hermes (`PushNotice.answeredInApp`) goes as `APPROVAL_APP`, or as
  `MEMORY_APP` when it's a memory save. A locked phone still reads "Needs your OK on Home
  Server", or "Wants to remember something on Home Server" for the memory save, and its one
  action, **Open in Hermes** (foreground), opens the chat with the card docked, like a tap. It
  has no Allow, Deny or Save: a flagged command and a card fill are answered only on their card,
  and nothing is answered beside text the person couldn't read whole. The long-press view shows
  what the notice carries and says why, in the notice's own words
  (`PushNotice.InAppReason.guidance`). A card fill shows its card and site, and a memory save
  its entry, as plain words, never in the command box or with a risk line. A command the notice
  doesn't carry whole reads "A command needs your OK", and its box is labeled Preview,
  since that text isn't the command itself. These states reuse `notificationExpanded`'s footnote
  and boxes until the design project has its own variant.
  - flagged: "Hermes's safety check flagged this command, so it's answered in Hermes. Open in
    Hermes to read it whole and decide."
  - a card fill: "A card fill is answered in Hermes, where Fill Card asks for Face ID. Open in
    Hermes to decide."
  - a command cut, not exact or too long for the Mac's banner: "This notification can't show the
    whole command, so it's answered in Hermes. Open in Hermes to read it whole and decide."
  - a memory entry it can't show whole: the same, about "the whole entry".
  The relay's fallback notification (the service extension didn't run) keeps the plugin's `OPEN`:
  the plugin names that category, and the app's pin of the plugin is unchanged.
- Approval text is decoded through `VisibleText`, so invisible and reordering characters show as
  their codes (`⟨U+202E⟩`) on the notification, the expanded view and the Live Activity.
- **More Options…** opens the chat with the approval card docked, showing every answer it allows
  (Deny, Allow Once, Allow in This Chat, Always Allow, the last behind a confirmation). "Always" is
  never one tap from the Lock Screen.
- **Save / Don't Save** answer a "Save to memory?" request like Allow Once and Deny, offered only
  when the body shows the whole entry (240 characters, 80 on the Mac; `PushNotice.savesInBanner`).
  A longer entry opens the chat's card. `NotificationCatalog.Action.allows` says for iPhone, iPad
  and Mac which buttons allow and which refuse. On the Mac, Save answers only a request Hermes
  asked as a memory save (`NotificationAnswer.choice`); a tool's request whose description starts
  with the same words opens the chat's card instead.
- **Question choices** answer `clarify` with that choice; **Reply…**
  (`UNTextInputNotificationAction`) answers it with the typed text. The app finds the question in
  the session's `session.resume` snapshot, matched by its first question (the notice's request id
  is the plugin's, not the question's), else the first one open:
  - Hermes Agent 0.23: a `clarify` prompt in `prompts`, answered with `clarify.respond
    {session_id, execution_generation, prompt_id, answer}`, exactly those keys.
  - An older gateway: a `clarify` request in `open_requests`, answered with `request.answer {id,
    result: {answers}}`; a question with several parts gets the answer for the first and the rest
    in the app.
- Hermes Agent 0.23 refuses an answer with a reason: `already_resolved` (answered elsewhere or
  timed out) is "Already answered"; `stale_generation` (the turn that asked ended or moved on) is
  "Hermes stopped waiting · The turn on Home Server ended before your answer got there."; any other
  refusal is the quiet failure notification "Home Server didn't take your answer" with Hermes's
  words as its body.
- **Reply…** on a reply or a message sends a new message: a chat's as a new run on the API server
  (`POST /v1/runs`), a Bot Chat's with `session.resume` in the Bot's profile and `prompt.submit`, a
  room's with `groups.send`. Which of the first two is decided by the chat, as a tap is: a Bot's
  own chat or another of its chats (`BotRoster.botOtherChats`) is answered in that Bot's profile
  through Bot Mode, and any other chat runs on the gateway even when its notice carries a profile,
  so it needs no Bot Mode. With no key on the device the gateway can't run it, so a chat whose
  notice names a Bot is answered in that Bot through Bot Mode. On a card that needs you it
  comments on the card and moves it back to Ready ([board.md](board.md)).
- A tap or **Open** shows the chat, Bot Chat, room, Tasks, the card or Tidying (`NoticeRouting`, for
  pushes and the Mac's own notifications alike). The chat a notice names decides, never its profile:
  a Bot's own chat (the roster's, or the copy shared with the extension) opens the Bot, a chat the
  gateway lists opens in Chats, a Bot's other chat (a scheduled run, a helper, one started in the
  Bot: `BotRoster.botOtherChats`, also shared with the extension) opens in that Bot on Bots, and any
  other chat opens that chat, by its place in the list or, when the list doesn't hold it yet, by its
  id. The gateway's list comes first, since the primary Bot's other chats can be the gateway's own
  too, so a tap on a Bot's other chat waits for that list unless the gateway can't list chats. The
  plugin tags a reply with the profile that ran it, so a gateway that runs under a profile tags
  every chat it has, and nothing tells the app which profile that is when its address isn't a
  `/p/<name>` one. A Bot's reply that names no chat opens the Bot. A room's notice opens that room,
  never one of its members' chats.
- The tap opens on the gateway the notice is from (`NoticeGateway`): the relay installation whose
  key opened it, or the app's own gateway id on the Mac's notifications. A notice that names no
  gateway takes the installation whose key opened it, so it never falls back to the gateway the
  window shows. One the app can't place among several gateways opens nothing.
- A tap that comes before the gateway's lists (the app launching, or reconnecting as it comes
  back from the background) waits for them before it decides (`NoticeRouting.step`), never for
  the copies on the device: a chat waits for the Bots and the chat list, a room for the room list.
  It waits 5 s, and up to 30 s while the gateway or Bot Mode is still connecting
  (`NoticeReadiness`), so it opens late rather than on the chat list with an error. A failure the
  app is retrying by itself counts as connecting: right after a wake the first connect often
  fails before the network is back. A chat neither list holds whose notice names a Bot (a Bot's
  scheduled job, or a chat begun since) is looked up on the gateway (`GET /api/sessions/{id}`):
  one the gateway holds opens in Chats, and one it answers `session_not_found` for is that Bot's,
  so the Bot opens. A gateway that doesn't answer is asked again each second for up to 30 s, even
  while it still reads online, since its socket can be dead until the next check.
- A gateway that can't list chats until the person fixes something (no key on this device, or a
  failure the app doesn't retry, `NoticeReadiness.gatewayUnavailable`) isn't waited for or asked:
  a tap waits only for Bot Mode and the Bots' other chats it reads right after the Bots come in
  (`NoticeReadiness.botChatsRead`). A chat found there opens in that Bot; any other chat whose
  notice names a Bot opens that Bot on Bots: a routine's run, which isn't one of a Bot's chats
  (`BotChats.excludedSources`), opens its Bot Chat, where the routine's cards are. A chat that
  names no Bot still opens in Chats, where the gateway shows what it needs. A failure the app
  retries isn't this, even while the app is in the background or no Mac window shows the
  gateway: the tap waits and asks, as above.
- Only the newest tap or chat link opens: one still waiting is dropped when another comes in. A
  window that restores where it was (the Mac does that after the window appears) leaves what a
  tap chose in place: it holds back while the tap decides and for 45 s from the tap once it opened
  something (`OutsideChoice`). A tap or link that opens nothing (a chat link that leaves the window
  where it is, §4) lets the window come back where it was at once, unless the person picked
  something meanwhile. Reopening a Bot, a Bot Chat or a group chat puts the sidebar on Bots.
- A reply or message it opens is fetched at once (`ConversationModel.notificationOpened`), not
  when the roster next notices the chat moved: on a busy Mac that waited for the socket, then
  `profiles.list`, then the whole page. Until the newest row is Hermes's, stored no earlier than
  15 s before the notice's `sent_at`, it looks again after 2, 5, 10 and 20 s: Hermes notifies as
  a turn ends, and a busy Mac can store the reply after that. A notice that arrives for the chat
  on screen (no banner) does the same.
- On the Mac, answers from its own notifications go straight back through the chat's live
  connection (`MacNotifier.handle`): Allow Once and Deny answer the approval card, a choice or a
  typed answer answers the question, and Reply… sends a message.
- Only a failure leaves a notification, a quiet one, worded by the `push.answerFailed` and
  `push.notSent` rows (docs/errors.md §13.2):
  - An answer that never left the device: "Your answer didn't go out · Home Server didn't get it.
    Open Hermes to answer." It never says "Already answered".
  - Anything else that stopped it: "Your answer didn't go out" (or "Your reply didn't go out")
    with the short cause, such as "Home Server is offline." or "Bot Mode needs you to sign in
    again.", then "Open Hermes to answer."
  - A gateway this device no longer knows, or a Live Activity that no longer names one: "Hermes on
    this iPhone isn't connected to Home Server." A notice that needs Bot Mode on a gateway with
    none linked says so.
  - "Already answered" only when Hermes no longer had the request pending, and the refusals above.
- Answering in the background needs the gateway reachable from the device (the same network,
  Tailscale and so on). If it isn't, the failure notification gives that cause; the app shows its
  offline banner when opened.

### 3.1 What the Watch sees

Hermes has no Apple Watch app. A paired Watch shows the iPhone's notifications as watchOS mirrors
them, and an action tapped there runs on the iPhone, which answers in the background as above.

- An approval raised while the iPhone is locked reaches the Watch with Allow Once and Deny, and
  either one answers it from the wrist. A notice that opens the chat instead (a flagged command, a
  card fill, a command that's cut or not shown whole) has no Allow Once there either: the iPhone
  offers it only Open in Hermes, and it's answered on the chat's card in the app. Whether watchOS
  shows that action on the mirrored notice, which opens Hermes on the iPhone, hasn't been checked on
  a paired Watch yet.
- While the iPhone is awake and in use, watchOS doesn't mirror notifications to the Watch at all.
  That is watchOS's own rule, not the app's: to answer from the wrist, lock the iPhone first.
- When a banner doesn't show the actions under it, expanding the notification, or long-pressing it
  in Notification Center, shows them.
- iMessage through BlueBubbles is no way around this. The gateway can only send as the owner's own
  Apple ID, so an answer typed on the Watch arrives as `isFromMe`, and Hermes's BlueBubbles adapter
  drops it by design.

## 4. Live Activity and Dynamic Island

- ActivityKit starts activities only for an app in front, so the app starts one
  (`TurnActivityController`, `pushType: .token`) when a turn has run 15 s while the app is showing,
  or as the person leaves if a turn already has. One activity per gateway: the newest running turn
  wins and replaces the older one. Its push token goes to the plugin (`/app-push activity`), which
  sends the updates through the relay.
- The plugin's updates carry only the phase in the clear (`content-state {phase, sealed}`); the
  widget opens the rest with the device key. Updates the app makes itself carry the state as is
  (`local`) with this installation's token (`PushShared.activityToken`, random, in the shared
  Keychain, never sent anywhere); a `local` state without it, as a push through the relay would be,
  is ignored.
- States (`TurnActivityState`):
  - **Working:** the step from the latest tool ("Running a command: npm test", "Searching the web"),
    progress from the plan (steps done of total), elapsed time, and the helpers still running
    (§4.1). The plugin sends at most one working update every 12 s.
  - **Needs you:** the command (or the question). Deny and Allow Once (`AnswerFromActivityIntent`, a
    `LiveActivityIntent` that needs Face ID or the passcode) show only beside a command on one line
    of at most 50 characters; anything longer opens the app. The app never puts a flagged command's
    request on the activity it starts. Allow first reads the request back from Hermes (the session's
    `prompts` on Hermes Agent 0.23, else its `open_requests`, or the run's pending approval): one
    Hermes no longer lists is "Already answered", and a card fill or a flagged command gets "Answer
    in Hermes" instead of an answer. A 0.23 prompt doesn't say whether the command was flagged, so
    one that offers neither Allow in This Chat nor Always Allow, or carries an edit, is treated as
    flagged.
  - **Done:** the result line and whether it succeeded; it ends after 4 minutes. A turn that
    didn't finish ends on "Didn't finish: " and its short cause (the §8 headline of
    [errors.md](errors.md), at most 80 characters), or "Didn't finish: it was stopped".
- Designs: `liveActivity`, `liveActivityNeedsYou`, `liveActivityDone`, `islandCompact`,
  `islandCompactNeedsYou`, `islandExpanded`. A Bot with a drawn face shows it in the Island; others
  show the Hermes wing.
- A needs-you update alerts once (a kind-only alert with sound), so the Island expands by itself.
- Answering anywhere moves the activity back to working ("Continuing"); the turn ending ends it,
  from the app and from the plugin.
- **Tapping it** (the Lock Screen view, the Island's compact or expanded view, anywhere but Deny and
  Allow Once) opens its chat: the widget links to `<scheme>://chat?gateway=<gateway
  id>&session=<session id>` (`ChatLink`, `hermesapp`, or `hermesapp-dev` in Debug builds), and
  the app reads it beside the Board link. A Bot's own chat opens as its Bot Chat, any other chat
  the list holds opens in Chats, and a Bot's other chat opens in that Bot on Bots, switching the
  window to that gateway first. The link only shows a chat: it never sends, answers, approves or
  starts anything, and the app ignores whatever else it carries. A tap before the lists load
  waits for them as a notice's does (§3), and a newer tap or notice replaces it. An unknown
  gateway, or a chat the gateway's Bots and chat list don't hold (once both have loaded), lands
  on the chat list and changes nothing else: on iPhone the list comes back over what was open,
  and on iPad and Mac a sidebar put away comes out beside it. With Bot Mode on, the
  window stays where it is instead when the gateway can't list chats (no key) or the person is on
  Bots, in a Bot or a group chat (`NoticeRouting.unknownLink`).
- Toggle: Settings → Notifications → Live Activity.

### 4.1 Helpers

- The state carries `helpers`, how many of the chat's top-level helpers still run or wait for a
  free slot ([helpers.md](helpers.md) §5; nested helpers count inside their parent); nil or 0
  shows none. The app's own line counts them from the helper bar (`HelperBarState.live`,
  `LiveActivity.swift`). The plugin counts them from Hermes's `subagent_start` and
  `subagent_stop` (1.5.0) and updates the activity as the count changes.
- Working, the count rides at the end of the step row as a chip (`helpersChip`: `person.2.fill`
  and "3 helpers", footnote medium, never truncated). Needs you, it moves to the subtitle beside
  the orange Waiting cue ("Ada · 2 helpers running"), so the step row holds only what the person
  answers.
- The Island's compact view shows the count beside the timer only while the timer reads under
  10:00, and never during Needs you; the minimal view shows only the face or the wing.
- A turn that ends while helpers still run keeps its activity working, without a step, until the
  last helper stops; then it ends with the turn's result. Delegation runs in the background
  ([helpers.md](helpers.md) §1.1), so without this the activity would end before the work did.

### 4.2 Larger text

- The Lock Screen view and the expanded Island cap Dynamic Type at the first accessibility size.
  From there Deny and Allow Once stack (an `AnyLayout`), the step wraps to its line limit and the
  timer keeps its width (72 on the Lock Screen, 52 in the compact Island).

### 4.3 Board work

- **Settings → Notifications → Board work** (on by default, dimmed while Live Activity is off):
  a Live Activity starts when a Bot picks up a Board card, even while Hermes is closed.
- ActivityKit can't start an activity for an app that isn't in front, so this one starts by push
  (push-to-start). The app follows `pushToStartTokenUpdates` and sends the token to each gateway
  with push on whose plugin is 1.5.0 or later (`/app-push activity` with `start_token` and
  `app_id`, §1.2). Turning Board work or Live Activity off sends an empty token, and the plugin
  starts nothing on this device.
- When a Bot claims a card (Hermes's `kanban_task_claimed`), the plugin sends an `event: start`
  push through the relay, once per run of the card, to every device with a start token and no
  activity for that card yet. Its attributes carry ids only (the app's id for the gateway, the
  card, its project, `kind: board`); the card's title, board name, the Bot and its face go sealed
  in `content-state` like any update. The alert is kind-only (`loc-key` "A Bot picked up a card",
  "Open Hermes to see it."), and the relay checks both (`Relay/convex/validate.ts`).
- The app sees the new activity (`activityUpdates`) and sends its push token back with `card_id`;
  the plugin updates and ends it from there. A turn never ends a Board activity, and a Board
  activity never replaces the gateway's turn activity.
- States: **Working** shows the card's title, the Bot and the board, the latest line of the card's
  log as the step, the elapsed time and the helpers (§4.1). **Needs you** (the card is blocked on
  the person) shows the question with the orange Waiting cue and "Open the card to answer"; the
  card's own notification alerts, so this update doesn't. **Done** says what became of the card
  ("moved to Done", "moved to In review", or why it stopped) and ends.
- Designs: `liveActivityBoard`, `liveActivityBoardNeedsYou`, `liveActivityBoardDone`
  (`screens/iphone/live-activity-board.elyx`).
- **Tapping it** opens the card: `<scheme>://board/<project id>?card=<id>&gateway=<id>`
  (`CardLink`, the Board's Copy Link). A card whose board has no project names the board instead
  (`board/?card=<id>&board=<slug>`), and the app opens it only when that board is one of the
  gateway's own. Like the chat link it only shows the card.

## 5. Asking for permission and settings

- **When to ask.** Never at first launch or during setup after pairing. The app asks with
  `permissionPrime` (a partial sheet) at the first approval or question, after the first turn that
  ran over 30 s, or when the person leaves while a turn runs. A moment that comes while the app
  isn't in front is kept and asked about when they're back. Turn On Notifications calls
  `requestAuthorization([.alert, .sound, .badge, .providesAppNotificationSettings])`; Time Sensitive
  comes from the entitlement. Not Now waits 7 days and asks once more at the next moment, then only
  from Settings. A no at the system's question keeps the sheet open on "Notifications are off",
  the path to turn them on and Open Settings; a request that fails says "Couldn't ask for
  notifications" with Try Again (`docs/errors.md` §12).
- **Settings → Notifications** (`settingsNotifications`, `macSettingsNotifications`). The gateway
  decides what to send, so the preferences go to every gateway with push on (`PushPreferences`):
  - Needs you: Approvals and questions (on), Passwords and sign-ins (on).
  - While you're away: Replies (on, turns over 30 s), Scheduled tasks (All / Failures Only / Off;
    default All), Bots and group chats (All / Mentions / Off; default Mentions).
  - Lock Screen (iPhone and iPad): Show Message Text (on), Live Activity (on) and Board work (on,
    dimmed while Live Activity is off, §4.3). The footer explains Show Previews' When Unlocked and
    ends in the Notification Settings link (ink), which opens Hermes's page in iOS Settings. "When
    Unlocked" is left to iOS's Show Previews. The words fit the device (`LockScreenWording`): iPad
    says iPad and leaves out the Dynamic Island, and the footer names Face ID or Touch ID only on a
    device that unlocks with it (hardware with no face or finger enrolled doesn't count), otherwise
    the text waits until the device is unlocked.
  - App Icon Badge (Dock Badge on the Mac): a menu, Unread Chats or Needs You, with a footer that
    says what each counts.
  - Gateways: each gateway's state ("Push on", "Needs the Hermes app plugin…" with Set Up…, "Needs
    Bot Mode…" with Set Up…, "You stopped notifications from this gateway." with Set Up… after
    Stop Notifications, on the Mac too (§1.2), Offline, or the error, with Check Again). A plugin
    that answers while this iPhone isn't on its list (`status.registered` false: no permission, or
    no push address from Apple, `didFailToRegisterForRemoteNotifications`) says why instead of "Push
    on". On the Mac, a gateway without the plugin says the Mac is notified while Hermes is open and
    the plugin reaches iPhone and iPad (§1.6). A gateway with push on opens its detail page: status,
    the relay's gateway id, Send a Test Notification, and Stop Notifications from it.
  - A gateway with push on whose plugin is older than 1.5.0, while Live Activity and Board work
    are on and the app's pinned plugin (`AppPlugin.push`) is 1.5.0 or later, reads "Push on.
    Board work needs a plugin update." with Update…, which opens the plugin's review as Set Up…
    does (`AppPushClient.offersBoardWorkUpdate`). The row still opens its detail page; Update…
    is its own button. While the pin is older there is nothing to install, so the row reads
    "Push on" as usual. Everything else push does keeps working meanwhile; only Board work's Live
    Activity waits for the update.
  - Check Again on an Offline row asks that gateway's Bot Mode connection to reconnect now,
    skipping its backoff, then checks once the connection is back or 8 s have passed
    (`PushShared.CheckAgain`). Meanwhile the row says Checking… and a spinner takes the button's
    place after half a second, so the row keeps its size. A gateway still down goes back to
    Offline. Leaving the page ends the wait. It never lifts a Bot Mode stop: a refused sign-in is
    its own row, "Needs Bot Mode, which needs you to sign in again.", with Edit Sign-In… (Bot
    Mode's own fix), never Check Again. A gateway whose Bot Mode reached the wrong server stays
    Offline, and its Check Again only checks; Bot Mode's own row says why. Failed and Not
    registered check again at once.
  - A gateway whose plugin can't reach the relay, or didn't say, reads "On · The push relay isn't
    answering" or "On · Couldn't check the push relay", and a card under that gateway gives the
    cause, that until then what the gateway needs shows only while Hermes is open, and Check Again.
    The relay's own words stay out of the row; Copy Details carries the HTTP status. A plugin
    answer this app can't read names the plugin's version and offers Update when it's older than
    the app needs (`docs/errors.md` §13.1).
  - The Settings row sums it up: "Approvals, replies, tasks · 2 of 3 gateways".
- **Not asked yet** (`notificationsNotDetermined`): a card at the top with Turn On Notifications
  (ink) and the footer "Hermes asks when it first needs you. You can also turn notifications on
  here." The rows keep their places below it.
- **Partly off** in iOS Settings (`notificationsSystemOff`): Time Sensitive off adds "Time Sensitive
  is off for Hermes in iOS Settings, so a Focus holds them back." and Open iOS Settings to the Needs
  you footer, and Setup shows Notifications as Partly set up; Live Activities off adds "Live
  Activities are off for Hermes in iOS Settings, so none show." above the link, or says the last one
  failed to start.
- **Denied** in the system settings (`settingsNotificationsOff`): a card at the top, a bell on
  orange, says Hermes can't reach the person when it needs an answer, and Open iOS Settings (ink;
  Open System Settings on the Mac) opens the system's settings for Hermes
  (`UIApplication.openNotificationSettingsURLString` on iPhone and iPad). The preferences below
  stay in place, dimmed.
- **Largest text** (`settingsNotificationsAX5`): titles wrap, pickers put their value under the
  title, gateway rows wrap with the chevron trailing, and the link and Set Up… wrap rather than
  truncate. On iPhone and iPad a gateway row with a capsule (Check Again, Set Up…, Edit Sign-In…)
  wraps: the avatar, then the words, then the capsule under them at the leading edge. After Check
  Again the spinner stands at the leading edge of the capsule's kept place (the trailing edge in
  the one-line row), and the row keeps its height (`settingsNotificationsOfflineAX5`,
  `settingsNotificationsCheckingAX5`, `settingsNotificationsSignInAX5`). The Mac pane keeps its
  buttons trailing at every size. The frames are in `screens/iphone/notifications.elyx`, the
  states in `screens/iphone/voice-settings-states.elyx`.
- The system's "Hermes Notification Settings" link opens Settings → Notifications in the app.
- **Set Up Push** (`pushSetup`, which is push's review `pluginReviewPush`, [plugins.md](plugins.md)
  §2.1): shown for a gateway without the plugin (`plugins.manage list` has no `hermes-app-push`, or
  `/app-push status` answers 4018), from Turn On Notifications or Settings → Notifications →
  Set Up…. What you get, what the plugin can do on the gateway (its hooks in words with their
  names, the relay), the promise, the source pinned to the tested commit, then **Install on
  <gateway>**: Hermes and every Bot, a profile at a time ("Installing in Ada… (2 of 5)"), then
  Restart Gateway / Later. **Set Up in Terminal Instead** shows the commands to copy. The sheet asks
  the gateway every 3 s and closes with a check mark when the plugin answers, however it got
  there. It offers the install only once a check says the plugin is missing, and keeps the review
  from then on; until then (Set Up… on a stopped gateway) it shows its title, Close and a spinner
  after half a second (`pushSetupWaiting`, `PushSetupFlow`). A check that ends without push
  (offline, not set up for want of permission or a push address, or an error) keeps the sheet open
  on "Notifications aren't on for \(gateway) yet" and the row's reason, with Check Again. A plugin
  that doesn't answer for 60 s ends the wait on "\(gateway) didn't finish turning on notifications",
  with Check Again, which waits another 60 s. A gateway without Bot Mode is asked to link it first
  (Link Bot Mode…, the docs), with the commands. The first time Bot Mode connects, the one ask
  (`pluginsAsk`) offers push together with the app's other plugins.

## 6. Apple setup

- Capabilities (`Push/App/Hermes-iOS.entitlements`, `App/Resources/Info.plist`): Push Notifications
  (`aps-environment` from the build configuration), Time Sensitive Notifications, Communication
  Notifications, an App Group and a Keychain access group shared with the extensions, Background
  Modes → Remote notifications (withdrawals and `sync`) and Background fetch (the app refresh, with
  `BGTaskSchedulerPermittedIdentifiers`), `NSUserActivityTypes` → `INSendMessageIntent`, and
  `NSSupportsLiveActivities`.
- iOS targets embedded in the app (`project.yml`): `HermesNotificationService` (opens notices, the
  communication intent), `HermesNotificationContent` for the `APPROVAL`, `APPROVAL_APP`,
  `MEMORY_APP`, `QUESTION` and `CARD` categories and their slots (`notificationExpanded`: the
  command, Hermes's description of the risk, why it's answered in Hermes, how long is left; a
  question; a card's question), and `HermesWidgets` for the Live Activity.
- Categories are registered at launch and whenever the gateways change (`NotificationCatalog`):
  `APPROVAL`, `APPROVAL_APP`, `QUESTION`, `REPLY`, `MESSAGE`, `TASK`, `OPEN`, `PASSWORD`, `MEMORY`,
  `MEMORY_APP`, `CARD` and `BOARD`, each also once per gateway slot. A question's choices change
  per request: the payload carries them and the content extension sets them as the expanded
  notification's actions (`extensionContext.notificationActions`).
- Mac: the same categories, without hidden-preview text. A local question with choices gets its own
  category (`QUESTION.local.<id>`). Banners show the first action and an Options menu
  (`macNotification`).

## 7. Acceptance checks

- With the app closed, an approval on a gateway with the plugin reaches the Lock Screen within 5 s,
  and Allow Once from the Lock Screen (after Face ID) lets Hermes continue.
- A flagged (`smart_denied`) command's notification has no Allow: it reads "Needs your OK" when
  locked, offers Open in Hermes, which opens the chat with the card docked, and its long-press view
  says the safety check flagged it. So does a card fill's, with its own words.
- A long or multi-line command shows whole in the long-press view; on the Mac its banner has no
  Allow.
- Answering on the Mac removes the iPhone notification within 5 s, and vice versa.
- No notification payload contains a secret, password, code or sudo password; the relay sees only
  kind-only alerts and sealed envelopes, and its logs contain no content.
- With Show Previews at When Unlocked, the locked screen shows only the kind and the gateway; with
  Show Message Text off, so does every notification.
- No banner for the chat on screen; banners for other chats.
- With two iPad scenes or two Mac windows on two gateways, each with a chat open, a reply or an
  approval in either chat posts no banner (for the iPad the mock sends nothing, and logs
  `held … (chat on screen)` for a request); a chat on a gateway no visible window shows still
  notifies, and so does a chat in a minimized window or a scene in the background.
- Opening a reply's notification shows the reply within a second or two of the chat opening, even
  when it was stored after the notice (`-HERMES_PUSH_OPEN botreply:ops` against the mock, with
  `POST /api/mock/message-agent` just before it opens).
- The badge follows its mode (§2 Badge). Unread Chats, the default: one for each unread, unmuted
  chat, Bot and group chat, however many messages, plus the open requests; a muted chat, a muted
  Bot, a muted group chat and a hidden Bot add nothing while their rows still count, the chat on
  screen adds nothing while Hermes is in front (it counts once the app leaves or the Mac locks),
  and a read on another device takes its chat off. Needs You: the open requests only, reaching 0
  when they're answered, whatever is unread. The Mac's Dock shows the same number as the icon,
  and keeps it after a relaunch.
- Time Sensitive approvals break through a Focus that allows Hermes; passive task results never
  light the screen.
- A turn over 15 s shows a Live Activity that moves to needs-you for an approval and ends with the
  result.
- Tapping the Live Activity (Lock Screen and Island) opens its chat, a Bot's as its Bot Chat or
  in its Bot on Bots; with the app on another gateway it switches to the activity's.
  `xcrun simctl openurl` with the chat link does the same against the mock, and the mock logs no
  message, answer or run from it. A link to an unknown gateway or chat lands on the chat list and
  changes nothing else; on an iPad in portrait the sidebar comes out. On a gateway with Bot Mode and
  no key on the device, a push, a Live Activity and reopening the app stay on Bots and never show
  the chat list's No key error.
- Light, dark and Increase Contrast match the design.

## 8. Setup

The permission, the plugin and the relay, as Settings → Setup shows them: [setup.md](setup.md)
§4.13.
