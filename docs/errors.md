# Errors: what happened, why, and how to fix it

Every error and warning the app shows, what it says today, and what it should say. One person
lost half a day to "Can't reach Hermes at the Hermes backend.": the gateway was fine, and the real
cause was that their Mac couldn't look up the gateway's Tailscale name. The app knew it was a name
lookup failure, then threw that away, named a placeholder instead of the host, and offered only
Retry. This doc is the spec that stops that from happening again.

It has the rule every error follows (§1), the parts of an error and the surfaces that show them
(§2), the checks that tell one cause from another (§3), the ten worst errors today (§4), one
section per family with the current state and the target (§5 to §14), the failures that show
nothing at all (§15), the platform differences (§16) and how to check the work (§17).

The visual design of the error surfaces lives in the design project, like every other screen.
This doc carries the words, the actions and the checks, and the component names the design uses.
[setup.md](setup.md) covers the related rule for features that need something configured, and
[connecting-and-voice.md](connecting-and-voice.md) §8 to §11 covers reconnecting, setup checks,
Local Network and access gateways in more depth.

**How to read the tables.** A family has up to two tables keyed by the same row ID (`conn.dns`,
`bot.wrongServer`…). The first, "Today", records the current state:

- when the error happens;
- its surfaces;
- its copy, quoted (`\(host)` marks an interpolation);
- whether a fix is shown;
- whether the cause is lost;
- how the platforms differ.

The second, "Target", records what the error should do:

- the headline;
- the likely cause, as one line;
- the fix;
- the actions;
- the checks from §3 that tell its causes apart.

The connection, sign-in and Bot Mode families (§5 to §7.2) need both tables, because their causes
are many and their checks matter most. The rest (§7.3 to §14) use one table with the same "Today"
columns and a last "Target" column that names the change, citing a row in §5 to §7 where the cause
is a connection or Bot Mode one ("the §5 short cause", "the §7.2 short cause"). A **Yes** in
"Cause lost" marks a row that throws its cause away.

Code cites a row as `docs/errors.md §5 conn.dns`. Row IDs and section numbers stay stable: add new
rows, and mark a retired row "(retired)" rather than deleting it. File paths are relative to the
repository, shortened to the file name where the name is unique. Line numbers are as of this doc's
first version and drift as code changes; the row ID is the handle that stays.

## 1. The rule

Every error and warning says three things, in this order, and offers the way out:

1. **What happened**, in the person's terms, naming the real thing: the gateway's name or host,
   the Bot, the file, the plugin. Never a placeholder such as "the Hermes backend".
2. **Why**: the likely cause, from the checks the app ran (§3). Say what the app saw, not a
   guess: "This device couldn't look up studio-mac.example.ts.net" rather than "Can't reach".
   When the checks can't tell two causes apart, name both, the more likely one first.
3. **How to fix it**: in the app wherever Hermes accepts the fix (Edit Gateway, Sign In, Install,
   Turn On), otherwise the exact steps elsewhere: the setting's path on this platform, or the
   `hermes` command and config key, read from the Hermes Agent source. Then Check Again.

And it follows these rules:

- **It keeps the cause.** No surface turns a specific cause into a general one: no `try?` or
  `catch {}` on a path the person waits on, no URLError code folded into another, no status code
  dropped, no host replaced. The raw domain and code always reach Copy Details (§2.2), even when
  the copy is plain.
- **It shows the whole error everywhere.** A surface too small for the cause and the fix (a
  status pill, a composer hint, a list row) says the headline and leads to a surface that shows the
  rest. No surface drops the fix line on the floor.
- **It never misleads.** Retry is offered only when trying again can help. A cause that needs the
  person (a key, a sign-in, an update, a setting) says so and never reads "Offline", and the app
  stops retrying it on a timer (connecting-and-voice.md §8). Success is never shown for something
  that failed or wasn't checked.
- **It never shows Apple's or Swift's raw wording** ("The operation couldn't be completed.",
  "Keychain error: …", decoding paths, HTML). It shows the app's own sentence, with the system's
  text in Copy Details.
- **It never shows secrets.** No API key, token, password, session cookie or pairing link in the
  copy, in Copy Details or in logs (AGENTS.md, Security and privacy). Hosts and ports are fine.
- **A feature that needs setup** shows its setup state the way [setup.md](setup.md) §1 says,
  through `SetupStatus` and the setup views, and its Settings → Setup row agrees with what the
  feature itself says.

## 2. The parts of an error

### 2.1 Parts

| Part | What it is | Rules |
|---|---|---|
| Headline | What happened, one short sentence | Sentence case, no ending period in titles, names the thing ("Can't find studio-mac.example.ts.net", "Bot Mode on Studio Mac needs a sign-in"). Never "Something went wrong", "Error" or "Failed". |
| Cause | Why, one sentence | From the checks (§3). Starts from what the app saw. Two candidate causes at most, likelier first. |
| Fix | How to fix it | One to three short steps. In-app steps name the button. Steps elsewhere give the exact path for this platform (§16) or the exact command. |
| Actions | Buttons | From §2.2 only, the one that fixes it first. At most three. |
| Details | For support and for people who want them | Behind Copy Details: the error's domain and code, the host and port, the check results from §3, the app version and the gateway's Hermes version. Never a secret. |
| Fallback | What still works | When something lesser still works, say it: "Chats still work", "Using Hermes Voice", "Typed messages still send". |

Hermes sometimes answers with a name for code instead of a sentence (`use_session_mutation_model`,
`session_busy`, `invalid_params`). `MachineToken` finds one (a single word joined by `_`, `-` or
`.`, with no spaces) on the first line, the one a banner shows, and the headline and cause say it in
words: "This gateway couldn't change the setting here. It may need an update.", "Hermes is still
busy with this chat. Try again when it's done.", and for a name the app doesn't know, "The gateway
rejected the request." The name itself stays in Details, so Copy Details carries it.

`HermesError` already has `errorDescription` and `recoverySuggestion`. In the target, every
`LocalizedError` the app throws carries the cause and fix as separate parts, and every surface in
§2.3 shows them or leads to a surface that does. A finished sentence is never wrapped in another
error's template: `invalidResponse` is for responses the app can't read, not a carrier for
messages (§8 chat.invalidWrap).

### 2.2 Actions

The same action has the same name everywhere. Buttons are title case, with an ellipsis when they
open a sheet or window:

| Action | Does | Offer it when |
|---|---|---|
| Check Again | Runs the checks in §3 again and updates the error in place | The person may have fixed it elsewhere (turned on Tailscale, started `hermes gateway`, ran a command). Replaces Retry when the cause needs the person. |
| Try Again | Repeats the failed action (send, save, load) | Only when repeating can succeed: a timeout, a dropped connection, a busy gateway. |
| Open Settings | Opens the exact settings page for this cause on this platform (§12, §16) | A device setting is the cause: Local Network, Mobile Data, Wi-Fi, microphone, camera, notifications. Never when the setting is restricted by Screen Time or a profile. |
| Edit Gateway… | Opens the gateway's editor at the field to fix | The address, port, key or Bot Mode settings are the cause. |
| Sign In… | Opens the sign-in for whatever refused: Bot Mode, an access gateway, a provider, Nous | A sign-in is missing, expired or refused. |
| Access… | Opens Edit Gateway → Access | A service token or client certificate is the cause. |
| Install…, Update…, Turn On | Fix in the app through Hermes | Hermes accepts the fix (`plugins.manage`, `PUT /api/config`…). |
| Copy Details | Copies the details part (§2.1) | Every error with a cause, as the last action or in the context menu. |
| Learn More | Opens the relevant doc page | Only when the fix doesn't fit in three steps. |

### 2.3 Surfaces

Every place an error reaches a person, and what it must show. Names in backticks are the views
the code uses.

| Surface | Where | Shows today | Must show |
|---|---|---|---|
| `ConnectionBanner` | Top of a chat, when the gateway is failed (`ChatScreen.swift:935-1043`) | Description, recovery line, Edit Gateway / Open Settings / Retry | Headline, cause, fix, the action that fixes it, Copy Details |
| `ConnectionBanner.accessBanner` | Same place, for an access refusal (`ChatScreen.swift:991-1036`) | Banner title and detail, Sign In… / Access | Same, plus the host that answered |
| `BotModeProblem` / `BotModeBanner` | Top of a Bot chat (`BotRosterSections.swift:199-240`) | "Bots are offline" or "Sign in to see your Bots", then the roster's text, Retry / Sign In… | Headline, cause and fix from the roster's typed state (§7), the fixing action |
| Sidebar failed state | Chat list with no chats loaded (`SidebarView.swift`: a row under Tasks and Skills that scrolls with them, so they stay in reach) | "Can't reach \(name)", description, Retry | Headline, cause, fix, fixing action |
| Sidebar `botsProblem`, Bots grid `notLoaded` | Bots list and grid before the roster loads (`SidebarView.swift`: a row under the Bot rows, as above; `BotChatViews.swift:535-566`) | "Bots are offline" / "Can't reach your Bots" + text | Same as `BotModeProblem`; once the roster has loaded, a later failure still shows (today it draws nothing) |
| `ErrorBanner` | Chat, for a request that failed (`ChatProblemBanner`) | Description only | Headline, cause, fix; Try Again when the request can be repeated; Dismiss (✕, 44 pt) inside the card, at its trailing edge, never beside it. In a short bar ([composer.md](composer.md) §1) two lines in all: the headline and its cause where the headline fits on one line, else the headline alone; the card opens the rest, and VoiceOver reads both whole |
| `StateMessage` | Chat body when the chat can't load (`ChatScreen.swift:493-499`) | "Couldn't load this chat", description, Try Again | Headline, cause, fix |
| `RefusedBanner` | Chat, when Hermes refuses a message (`ChatScreen.swift:1048`) | "Hermes didn't take this message" + reason | Unchanged in shape; every refusal reaches it, file refusals included (§10) |
| `ConnectionStatus` | Sidebar footer (iPad, Mac), navigation subtitle (iPhone), Settings gateway rows | "Offline" for every failure | The status words in §5.3 |
| Composer hint | Under the composer (`ComposerView.swift:107-128`) | "Offline · messages wait for \(name)" | Whether messages wait or can't send, and the short cause (§5.3) |
| Settings → Setup rows | `SetupRow`, `SetupCard` (setup.md §2) | `detail ?? fallback`, often "Can't reach \(name) to ask." | The cause from the check that failed, never "Can't reach" for a refusal or a read error (§14 setup.*) |
| Alerts | `RootView` "Couldn't Save", Mac welcome "Couldn't Connect", Apps & Tools, voice | Title + raw description | Title says what failed, body has cause and fix; never a raw description |
| Pairing failed label | `PairingConnectView.swift:160-174` | Description + a reachability hint for every cause | Headline, cause, fix matching the cause |
| Gateway editor status | `BotEditorView.swift:539-581`, `:747-754` | Description + recovery, or raw text | Same as the banner |
| Talk notice and `TalkPanel` | Talk screen, iPad landscape and Mac panel | A notice line, some dropped in the panel | The same notice, setup note and fallback in both (§9) |
| Notifications and Lock Screen | Push answers, approvals | "Couldn't reach \(name)" / "Already answered" | What happened to the answer and whether it went through (§13) |
| Live Activity, widgets | Lock Screen, Dynamic Island, Home Screen | "On hold" for every problem | The short cause (§13) |

### 2.4 Copy

- Plain, short, sentence case, US English, no exclamation marks, no em dashes. "Hermes",
  "gateway", "Bot", "Bot Mode", "chat", "Board", "card" (AGENTS.md).
- Name the real thing: the gateway's name in headlines ("Studio Mac"), its host where the host is
  the problem ("Can't find studio-mac.example.ts.net"). Never "the Hermes backend", "this server"
  or a raw RPC method name (`profiles.list`).
- Say it once. No "Error:" prefixes, no "Please".
- The platform decides the words: "this iPhone", "this iPad", "this Mac" from the device, never a
  hard-coded "this Mac" on iPhone. Settings paths come from §16.
- Commands are exact and in code style: `hermes gateway restart`, `hermes plugins install
  vburojevic/hermes-app-push --enable`. Config keys too: `API_SERVER_HOST`. The copy marks them
  with backticks, and the error views draw it as inline Markdown (`ProblemCopy`), so they show as
  code. Links in it are dropped: nothing in an error opens a link.
- A retry the app does by itself says when: "Trying again in 16 s". A wait for the person says so:
  "Waiting for you to sign in".
- Every string is localizable (`String(localized:)`), refusal texts from HermesKit included.

## 3. Telling causes apart

The checks the app runs, or should run, to turn "it failed" into one cause. Each check has an ID
the family tables cite. A check runs when an error happens on any path that can show it (pairing,
the gateway editor, the Mac welcome, chat connect, the Bot Mode roster, Setup, liveness), not just
the one path that runs it today.

### 3.1 The connection ladder

When a connection to a gateway or its Bot Mode backend fails, the app walks this ladder and stops
at the first step that fails. That step is the cause.

1. **Device online** (`chk.path`). No usable route at all: offline. Mobile Data or Wi-Fi off for
   the app: say which, and open Settings.
2. **Address type** (`chk.address`). Loopback, local network, Tailscale (100.64.0.0/10,
   `.ts.net`) or internet. Decides which of the next checks apply and which fix to show.
3. **Local Network permission** (`chk.localNetwork`), for local and tailnet-by-IP hosts on iPhone,
   iPad and Mac.
4. **Name lookup** (`chk.dns`). The host name resolves to an address. A Tailscale name that
   doesn't resolve is a MagicDNS problem on this device (`chk.tailscale`).
5. **TCP connect** (`chk.tcp`). Something accepts a connection on the port. Refused (nothing
   listening, or `API_SERVER_HOST` doesn't include this interface), unreachable (route, firewall)
   or timed out (asleep, firewall dropping).
6. **TLS** (`chk.tls`), for https: untrusted, expired, not yet valid, or a name mismatch.
7. **HTTP and who answered** (`chk.http`, `chk.access`, `chk.identity`). The status, the content
   type, a redirect and where it goes, an access gateway, a proxy's error page, a web server that
   isn't Hermes, a captive portal.
8. **Hermes and its version** (`chk.version`). Hermes Agent answered and supports the app.
9. **The key or sign-in** (`chk.key`, `chk.botSignIn`, `chk.keychain`). The key is on this device
   and Hermes accepts it; Bot Mode's sign-in works.

### 3.2 The checks

| ID | Answers | How | Runs today | Gaps to close |
|---|---|---|---|---|
| `chk.path` | Is this device online, and is the app allowed to use the route? | `NWPath` status and `unsatisfiedReason` (`.cellularDenied`, `.wifiDenied`, `.localNetworkDenied`) through `RouteWatcher` (`RouteWatcher.swift:43-48`) | Chat connect (`BotWorkspace.explained`, `BotWorkspace.swift:1191-1202`) and the roster's blocked route (`BotRoster.swift:770-772`) | Run it in pairing, the editor, the Mac welcome, Setup, liveness and every roster failure. Say "no route" separately from "offline". |
| `chk.address` | What kind of address is this? | `HermesError.isLocalNetwork` (`HermesError.swift:145-157`), `isTailnet` (`:161-167`), `PairingLink.isLoopback` (`PairingLink.swift:98-112`) | To pick the recovery text | Add `.lan`, `.home.arpa`, bare host names, IPv6 unique local (fd00::/8) and names that resolve to private addresses. |
| `chk.localNetwork` | Has the person turned Local Network off for Hermes? | `LocalNetworkAccess.isDenied` (`RouteWatcher.swift:84-105`): an `NWConnection` that waits with `.localNetworkDenied` | Chat connect only, 2 s limit; a timeout counts as "allowed" | Run it everywhere `chk.path` runs; a timeout is "couldn't tell", not "allowed". On the first try, wait for the system prompt's answer rather than reading the denial as "can't reach" (`AppModel.swift:569-573`). |
| `chk.dns` | Does the host name resolve, and to what? | Resolve the host alone (an `NWConnection` reports `NWError.dns`, or `getaddrinfo`); keep URLError `.cannotFindHost` and `.dnsLookupFailed` as their own case instead of folding them into `.cannotConnect` (`HermesError.swift:217`) | Never as a step; the codes are folded away | New. Keep the address the name last resolved to (not a secret) so `chk.tailscale` can test it. |
| `chk.tailscale` | Is the tailnet reachable from this device, and is MagicDNS answering? | Host is tailnet (`chk.address`); Tailscale is up: a `utun` interface holds a tailnet address, 100.64.0.0/10 or fd7a:115c:a1e0::/48 (`TailscaleInterface`, from `getifaddrs`; any VPN is a `utun`, and a Mac always has some); the `.ts.net` name doesn't resolve while the last known 100.x address still connects | `isTailnet` picks the recovery text only | New. The copy says "Tailscale is off, or MagicDNS is off" when no `utun` holds a tailnet address, and "MagicDNS isn't answering on this device" when one does and the name still doesn't resolve. |
| `chk.tcp` | Does anything accept a connection on the port? | Connect without TLS or HTTP; tell `ECONNREFUSED` (refused), `EHOSTUNREACH` / `ENETUNREACH` (no route) and a timeout apart; URLError `.cannotConnectToHost` vs `.timedOut` | Folded into `.cannotConnect` | Keep refused, unreachable and timed out apart. |
| `chk.tls` | Why did TLS fail? | URLError `.serverCertificateUntrusted`, `.serverCertificateHasBadDate`, `.serverCertificateNotYetValid`, `.serverCertificateHasUnknownRoot`, `.secureConnectionFailed`, and the peer trust from `NSURLErrorFailingURLPeerTrustErrorKey` evaluated with `SecTrustEvaluateWithError` | All folded into `.tls` (`HermesError.swift:214-216`) | Keep each code. A failure within 30 s of a client-certificate challenge stays an access problem only when the certificate is the likely cause (`GatewayAccess.swift:522-536`). |
| `chk.http` | What did the server answer? | Status, content type, a cross-origin redirect's target (`SameOriginRedirects`, `LinkSafety.swift:100-184`), the first bytes of a non-JSON body | `HermesError.from(status:)` (`HermesError.swift:234-259`) | Keep the status in every error. Tell a redirect to the same host on https ("use https://") from an access gateway's sign-in redirect. Never show HTML; recognise a proxy's 502/503/504 page. |
| `chk.access` | Is an access gateway or a client-certificate proxy in the way? | `AccessRefusal.classify` (`GatewayAccess.swift:448-536`) | Every gateway request | Classify as an access gateway only on a sign-in redirect or a sign-in page, not on any non-JSON 401/403 or any cross-origin 3xx. Add "couldn't check" to `AccessCheck` (`GatewayAccessView.swift:9-14`). |
| `chk.identity` | Is this Hermes at all, and which part? | The gateway's `/health` and `/v1/capabilities`, the backend's `/api/status`; `BackendClient.answersAsAPIServer` (`BackendClient.swift:184`) tells the gateway from the backend | Partly: `notHermes`, `wrongServer`, the probe | Run on every connect failure that got an HTTP answer, so a web server, the wrong port or the gateway-for-backend mix-up reads as such, not as "doesn't understand". |
| `chk.version` | Is the gateway new enough? | `supportsNativeClient` (`BotWorkspace.swift:1158`), Hermes's bare "404: Not Found" (`HermesError.swift:254`), `HermesVersionGap.isMissing` (RPC -32601, a backend 404 for a missing route) | Yes | Name the feature that needs the newer Hermes, and offer the update in the app where Hermes accepts it (setup.md §4.2). |
| `chk.key` | Is there a key, and does Hermes accept it? | `BotStore.check` / `isVerified` / `missingKey` (`BotConfiguration.swift:450-468`), a 401 from the API server | Yes, but a Keychain error reads as a missing key | Tell 401 (key rejected) from 403 (origin or proxy refused) and from a missing key, and from a Keychain read failure (`chk.keychain`). |
| `chk.keychain` | Why couldn't the Keychain read or write? | The `OSStatus`: `errSecInteractionNotAllowed` (-25308, device locked), `errSecItemNotFound` (-25300), `errSecMissingEntitlement` (-34018), `errSecAuthFailed` (-25293) | Dropped by `AppModel.readSecret`'s catch-all (`AppModel.swift:252-262`) | Keep the status; say "Unlock this iPhone" for -25308; never ask for a key that exists. |
| `chk.botSignIn` | Does Bot Mode's sign-in work, and which kind does the backend want? | The backend's `/api/status` auth mode, the session-token start page, a 401 or socket close 4401, close 4403 for host or origin | Yes, through `BotModeWarning` and the roster's stop states | Keep Hermes's own reason (the 503 "Run: hermes webapp"), name the credential that was refused, and say where to fix it on this platform. |
| `chk.plugin` | Is the app's plugin installed and new enough on this gateway? | The plugin's command answers, RPC 4018 or 4001 `unsupported_command` means not installed (`CommandDispatchSession.swift:84-89`); the version it reports against `AppPlugin.minimumVersion` | Yes, but a read failure reads as "not installed" (widgets) or "Ready" | Tell "not installed", "too old", "turned off" and "couldn't ask" apart (§11). |
| `chk.permission` | Is a device permission granted, denied or restricted? | `AVAudioApplication.recordPermission`, `AVCaptureDevice.authorizationStatus`, `PHPhotoLibrary.authorizationStatus`, `UNUserNotificationCenter` settings, `SFSpeechRecognizer.authorizationStatus`, `LAContext.canEvaluatePolicy` | `DeviceSetup` (`DeviceSetup.swift`) | Tell restricted (no fix on this device) from denied (Open Settings). |
| `chk.socket` | Why did a Bot Mode socket close? | The close code and reason from `GatewaySocket` (4401, 4403, 1000…), the handshake timeout | Codes are turned into fixed sentences; reasons dropped (`GatewaySocket.swift:465-466`) | Keep code and reason in details; 4403 stops the retry loop. |

### 3.3 Where the checks run

One function walks the ladder for a host and returns a typed diagnosis; every connect path calls
it on failure and every surface reads its result. Today the pieces are spread out:
`BotWorkspace.explained` (chat connect only), `RouteWatcher`, `LocalNetworkAccess`,
`AccessRefusal.classify`, `BackendClient.check`, `HermesError.from`. The diagnosis must be cheap
and safe: it never sends the key to a host other than the gateway's, never follows a cross-origin
redirect, never costs a model call, and gives up within a few seconds per step.

## 4. The worst ten

Ranked by how likely a person is to hit the error times how long it costs them when they do.
Likelihood counts how many setups can hit it (Tailscale is the common way to reach a gateway from
an iPhone, so tailnet causes rank high). Time counts how far the copy sends them from the cause.

| Rank | Rows | What goes wrong | Likely | Time lost | Why it ranks here |
|---|---|---|---|---|---|
| 1 | `bot.urlError`, `conn.dns` | A Bot Mode connection that can't find the host says "Can't reach Hermes at the Hermes backend." with Retry. The host is a placeholder, the DNS cause is folded into "can't connect", the recovery line is dropped, and the roster never runs the device checks. | High | Hours | The trigger for this doc. Every word points at the gateway, which is fine; the cause is on this device. |
| 2 | `conn.dns`, `conn.refused`, `conn.other` | For the gateway itself, a name that doesn't resolve, a refused port, a bad server response and any other URLError all read "Can't reach Hermes at \(host)." with the `hermes gateway` hint. | High | Hours | Sends people to restart a healthy gateway when the problem is MagicDNS, a typo or a VPN on this device. |
| 3 | `conn.status`, `key.rejected`, `key.missing`, `conn.tooOld` | Every failure reads "Offline", and the composer says "messages wait", even when nothing will connect until the person acts: a rejected or missing key, a gateway too old, an access sign-in. Retry is offered and can't help. | High | Hours | People wait for a reconnect that never comes. |
| 4 | `conn.fixDropped` | The recovery line reaches four surfaces only (`ConnectionBanner`, pairing, the editor twice). The sidebar, `ErrorBanner`, `StateMessage`, the roster, the Mac welcome and alerts show the headline alone. | High | Tens of minutes | The fix exists in the code and never reaches the screen. |
| 5 | `conn.localNetwork`, `conn.mobileData`, `perm.localNetwork` | Device settings are checked only when a chat connects. Pairing, the editor, the Mac welcome, the roster and Setup read a Local Network denial as "Can't reach". The local-address test misses `.lan`, `.home.arpa` and bare names, and a check slower than 2 s counts as allowed. Setup has no Local Network row. | Medium | Hours | The fix is one switch, and nothing points to it. |
| 6 | `bot.wrongServer`, `bot.tokenWithheld`, `bot.close4401`, `bot.close4403`, `bot.webappMissing` | Bot Mode's stop states are told wrong: "Bots are offline" with Retry for the wrong address, the token steps lost in Setup, a 4401 that points to Settings when the fix is in Edit Gateway, a 4403 that retries every 15 s with no hint, and Hermes's own "Run: hermes webapp" dropped. | Medium | Hours | Each looks like a network problem and none is one. |
| 7 | `conn.notHermes`, `conn.redirect`, `access.misread`, `key.forbidden`, `conn.proxyError` | A wrong port shows a web server's raw HTML. A plain http→https redirect or a proxy's HTML 401/403 reads as an access gateway. A 403 for a disallowed origin reads as a rejected key. A proxy's 502 page shows raw. | Medium | Tens of minutes to hours | The copy names the wrong layer. |
| 8 | `key.keychainRead`, `cert.catchAll`, `access.keychain` | A Keychain read error (a locked device, a missing entitlement) reads as "No API key is saved", so the person pastes a key that's already there. **Done** for the key and Bot Mode's sign-in: "no key" is said only when the Keychain answered (`BotStore.foundNone`), the read runs again when the device unlocks or the app comes forward (`needsAnotherRead`), and a locked device reads "Unlock this \(device) to connect". A Keychain save failure while importing a certificate reads as a bad file. | Medium | Tens of minutes | People redo setup that was never wrong. |
| 9 | `setup.flattened`, `widget.readFailed`, `plugin.gapFailed`, `plugin.manageIgnored` | Setup reads use `try?` with a 20 s cutoff, so every failure reads "Can't reach \(name) to ask." A failed toolset read says the widgets plugin is missing; a failed plugin check shows Ready; `plugins.manage` answering `ok: false` is ignored for install, toggle, remove and settings. | Medium | Tens of minutes | Setup is where people go to find the cause, and it hides it. |
| 10 | `push.answerFailed`, `push.notSent` | An answer from a notification that didn't go through reads "Already answered" or "Couldn't reach \(name) / Open Hermes to answer.", and a refusal is titled "Couldn't reach". | Medium | Hours | An approval the person believes they gave sits unanswered and the turn waits. |

Just below the line: voice errors shown as Apple's raw wording ("The operation couldn't be
completed. (HermesKit.AudioCoordinatorError error 1.)", `voice.audioBusy`), Talk reading every
send failure as "Can't reach" (`voice.offline`), and finished sentences wrapped as "Hermes sent a
response this app doesn't understand (… isn't connected.)" (`chat.invalidWrap`,
`plugin.notConnectedWrap`).

## 5. Connection

Reaching a gateway: the device's network, the path to the host, and who answers there.
`HermesError` (`Packages/HermesKit/Sources/HermesKit/Networking/HermesError.swift`) carries these
errors; `HermesError.from(urlError:)` (`:207-221`) and `from(status:)` (`:234-259`) make them.
`ConnectionBanner`'s button and headline: **Done.** It has room for one button, chosen by
`Problem.bannerAction`: the row's own fix (Edit Gateway…, or Open Settings on the pane for the
cause it shows), Try Again for a request that failed, otherwise Check Again, never Retry
([setup.md](setup.md) §1). A headline that opens with the stand-in for an unnamed gateway is
sentence cased ("The gateway didn't accept the key"); a host name keeps its own case. Copy
Details: **Done**, in the banner's context menu (a long press, or a right-click on the Mac), since
the banner has room for one button; it copies the error's domain and code, as everywhere else.

The reconnect cadence is in [connecting-and-voice.md](connecting-and-voice.md) §8. Bot Mode's own
connection is in §7.

### 5.1 Today

"Usual surfaces" below means: `ConnectionBanner` (description, recovery line, Retry), the sidebar's
failed state (description only, Retry), `ConnectionStatus` "Offline", the composer's "Offline ·
messages wait for \(name)", and the pairing, gateway editor and Mac welcome status (description,
sometimes the recovery line).

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Platforms |
|---|---|---|---|---|---|---|---|
| `conn.offline` | `.unreachable(.offline)` (`HermesError.swift:48`) | URLError `notConnectedToInternet`, `dataNotAllowed`, `internationalRoamingOff` (`:210`) | Usual surfaces | "You're offline." (no recovery line) | None; Retry | `dataNotAllowed` (Mobile Data off for the app) and roaming off read as offline wherever `explained()` doesn't run: pairing, the editor, the Mac welcome | All; Mobile Data and roaming on cellular iPhone and iPad |
| `conn.mobileData` | `.mobileDataOff` (`:54`, recovery `:119`) | `explained()` sees `NWPath.unsatisfiedReason == .cellularDenied` (`RouteWatcher.swift:43-47`); the roster's blocked route (`BotRoster.swift:772`) | `ConnectionBanner` with Open Settings (`ChatScreen.swift:968-971`); sidebar (description only); status "Offline" | "Mobile Data is off for Hermes." / "Turn on Mobile Data for Hermes in Settings, or join Wi-Fi." | Open Settings in the banner only | Only the chat connect checks it | iPhone, iPad with cellular |
| `conn.wifi` | `.wifiOff` (`:55`, `:121`) | `.wifiDenied` | Same | "Wi-Fi is off for Hermes." / "Allow Wi-Fi for Hermes in Settings, or use Mobile Data." | Same | Same | iPhone, iPad (the per-app WLAN setting) |
| `conn.localNetwork` | `.localNetworkDenied` (`:56`, `:123`) | A local host (`isLocalNetwork`, `:145-157`) and `LocalNetworkAccess.isDenied` answering within 2 s (`RouteWatcher.swift:84-105`) | `ConnectionBanner` with Open Settings; sidebar (description only); status "Offline" | "Hermes isn't allowed on your local network." / "\(host) is on your local network. Turn on Local Network for Hermes in Settings → Privacy & Security → Local Network." | Open Settings in the banner only | Missed for `.lan`, `.home.arpa`, bare names, IPv6 ULA and names that resolve to private addresses, and when the probe takes over 2 s; never checked in pairing, the editor, the Mac welcome or the roster. The path differs from Setup's ("In Settings → Apps → Hermes, turn on Local Network.") | iPhone, iPad, Mac (paths differ) |
| `conn.dns` | `.cannotConnect` (`:53`) via `.cannotFindHost`, `.dnsLookupFailed` (`:217`) | The host name doesn't resolve: a typo, MagicDNS off or Tailscale off on this device, a `.local` name over a VPN | Usual surfaces | "Can't reach Hermes at \(host)." / tailnet: "This is a Tailscale address: turn on Tailscale on this device, and check that the computer running Hermes is awake." / other: "Make sure `hermes gateway` is running with API_SERVER_ENABLED=true, and that API_SERVER_HOST allows connections from this device." | Words only | **Yes**: a lookup failure reads the same as a refused port, and the hint sends the person to the gateway | All |
| `conn.refused` | `.cannotConnect` via `.cannotConnectToHost` | The name resolved, nothing accepted the connection: `hermes gateway` stopped, `API_SERVER_ENABLED` off, `API_SERVER_HOST` bound to 127.0.0.1, the wrong port, a firewall | Usual surfaces | Same as `conn.dns` | Words only | The port isn't named; refused and unreachable read the same | All |
| `conn.timeout` | `.timedOut` (`:49`) | URLError `.timedOut`; also `AppModel.withDeadline` after 12 s (`AppModel.swift:637-652`) | Usual surfaces; `GatewayLiveness` reads a timeout after `reachedServer` as busy (`GatewayLiveness.swift:24`) | "\(host) took too long to respond." + the Tailscale or `hermes gateway` line | Words only | The pairing deadline for the whole flow reads as a host timeout (§6 `pair.deadline`) | All |
| `conn.lost` | `.connectionLost` (`:50`) | `networkConnectionLost` with no recent client-certificate challenge (`:212`) | Usual surfaces | "The connection to \(host) was lost." (no recovery line) | None | No fix at all | All |
| `conn.tls` | `.tls` (`:52`) | `secureConnectionFailed` or any `serverCertificate*` code (`:214-216`) with no recent challenge | Usual surfaces; pairing adds "Make sure this device can reach \(host): the same network, or Tailscale on." | "A secure connection to \(host) couldn't be established. Check its TLS certificate." | Words only | Untrusted, expired, not yet valid and unknown root are merged; pairing's hint blames reachability | All |
| `conn.insecure` | `.insecure` (`:51`) | An App Transport Security refusal (`:213`) | Usual surfaces | "This connection must use HTTPS." | None | Not rare: with `NSAllowsLocalNetworking` in Info.plist the system ignores `NSAllowsArbitraryLoads`, so plain http to any name that isn't local is refused, before the name is looked up | All |
| `conn.other` | `.other(String)` (`:53`, `:218`) | Any other URLError code | Usual surfaces | "Can't reach Hermes at \(host)." + the same recovery | Words only | **Yes**: the stored URLError text is never shown or copied | All |
| `conn.badResponse` | `.cannotConnect` via `.badServerResponse` (`:217`) | The server answered something that isn't HTTP | Usual surfaces | Same as `conn.dns` | Words only | Reads as "can't reach" when something did answer | All |
| `conn.notHermes` | `.notFound(message)` (`:9`, `:36`, `:255`), `.invalidResponse` | A web server or another app on the gateway's port answers 404 or 200 HTML | `ErrorBanner`, `StateMessage`, sidebar, the editor's probe (`AppModel.swift:777-785`), pairing | The first 300 bytes of its HTML (`:245-246`), or "Hermes doesn't recognise this request.", or "Hermes sent a response this app doesn't understand (/health: …)." | None | **Yes**: nothing says "this isn't Hermes" | All |
| `conn.redirect` | `AccessRefusal.signInNeeded` via a cross-origin 3xx (`GatewayAccess.swift:448-465`, `SameOriginRedirects`) | A reverse proxy redirects http to https, or to a canonical host | Access banner, Access card, pairing access card | "An access gateway at \(host) answered, not Hermes." / "Set up a service token for this gateway in Edit Gateway → Access." | Set Up Access… (wrong) | **Yes**: a plain redirect reads as an access gateway, and the target is never shown | All |
| `conn.proxyError` | `.server(status, code, message)` (`:13`, `:45`, `:257`) | A reverse proxy or tunnel answers 502, 503 or 504 with its own page | `ErrorBanner`, `StateMessage`, sidebar (Retry), connect status | The page's first 300 bytes, or "Hermes ran into a problem." | None | **Yes**: the status is never shown; the proxy's fault reads as Hermes's | All |
| `conn.serverError` | `.server`, other statuses | Hermes answers a 5xx or an unexpected 4xx with JSON | Same | Hermes's message, or "Hermes ran into a problem." | None | The status code | All |
| `conn.busy` | `.rateLimited` (`:10`, `:251`) | HTTP 429 | `ErrorBanner`, sidebar, connect status | "Hermes is busy with other runs. Try again in a moment." | Words only | A proxy's or access gateway's 429 reads as Hermes being busy | All |
| `conn.restarting` | `.gatewayRestarting` (`:11`, `:252`) | 503 with `gateway_draining` | Same | "Hermes is restarting. Try again in a moment." | Words only | No | All |
| `conn.tooOld` | `.unsupportedServer` (`:16`, `:61`, `:254`); `!supportsNativeClient` (`BotWorkspace.swift:1159`) | Hermes answers its bare "404: Not Found" for a route the app needs | `ConnectionBanner` (Retry), sidebar (Retry), status "Offline", composer "Offline · messages wait…", pairing (with the reachability hint), Setup → Hermes Agent | "This Hermes gateway is too old for the app. Run `hermes update`, then restart the gateway." | Words only; Retry can't help | Status says "Offline"; pairing blames reachability | All |
| `conn.versionGap` | `HermesVersionGap.message` | A feature's RPC answers -32601, or the backend 404s a route | The feature's own surface | "This needs a newer Hermes Agent on the gateway. Update it in Settings → Setup → Hermes Agent, or run hermes update there." | Words only | Which feature needs it | All |
| `conn.invalidResponse` | `.invalidResponse(detail)` (`:15`, `:59`) | A decode failure (`HermesClient.swift:439`), a non-URLError in liveness (`:90-111`), the fallback in `performConnect` (`BotWorkspace.swift:1139-1186`) | `ErrorBanner`, sidebar, connect status, pairing | "Hermes sent a response this app doesn't understand (\(detail))." with Swift's decoding text | None | A captive portal answering 200 reads as this; raw decoding paths show | All |
| `conn.status` | `ConnectionStatus.failed` (`SidebarView.swift:1046-1118`, `:1085`) | Any failure | Sidebar footer, iPhone navigation subtitle, bot switcher (`:659-665`), gateway menu (`:736-743`), Settings rows; Mac Settings shows "Not connected" (`MacSettingsView.swift:405`) | "Offline" | None | **Yes**: a rejected or missing key, a gateway too old and an access refusal all read "Offline" | All |
| `conn.composer` | Composer hint (`ComposerView.swift:107-128`) | Not connected | Composer | "Offline · messages wait for \(name)"; "Sign-in needed" for an access refusal | None | Says messages wait when they won't go out without the person | All |
| `conn.fixDropped` | `recoverySuggestion` read in four places only (`ChatScreen.swift:954`, `PairingConnectView.swift:447`, `BotEditorView.swift:643`, `:750`) | Every failure on any other surface | Sidebar failed (`SidebarView.swift:511-520`, wifi.slash icon, "Can't reach \(name)"), `ErrorBanner` (`ChatScreen.swift:1094-1127`), `StateMessage` (`:493-499`), Mac welcome alert, `RootView` alert, roster lines, status | The description alone | None | **Yes**: the fix exists and isn't shown; the sidebar says "Can't reach" with a no-Wi-Fi icon for every cause | All |
| `conn.liveness` | `BotWorkspace.isStillOnline` (`BotWorkspace.swift:1677-1717`, `try?` at `:1689`) | The periodic liveness check fails with a non-URLError, or with an unreachable error that doesn't keep checking | Nothing: status stays "Connected" | (none) | None | **Yes**: a 401 or 404 on `/health` keeps "Connected" | All |
| `conn.refreshSilent` | `refreshSessions` catch (`BotWorkspace.swift:1252-1258`) | Refreshing the chat list fails after the first load | Nothing after the first fetch; before it, `.failed` without `explained()` | (none) | None | **Yes** | All |
| `conn.waitSilent` | `nextCheck` backoff (`BotWorkspace.swift:1655`) | After a failure, the app retries on a timer, or stops for a cause that needs the person | Nothing | (none) | None | The person can't tell whether the app is retrying or waiting for them | All |
| `conn.welcomeMissing` | `LocalGateway.look()` (`MacWelcome.swift:61-77`, `try?` health) | Health on 127.0.0.1:8642 is anything but 200 | Mac welcome, Look Again | "Hermes Agent isn't running on this Mac" / "Start it with hermes gateway, or get it below. A gateway on another machine works too." | Look Again | **Yes**: another port, `API_SERVER_ENABLED=false`, draining (503) and a 401 all read "isn't running" | Mac |
| `conn.welcomeOther` | Other listener (`MacWelcome.swift:92`) | Another process owns the port | Alert "Couldn't Connect" (`:153-157`) | "Something other than Hermes Agent is answering on \(address). Quit it or restart Hermes Agent, then try again." | Words only | The other process's name, which the app has | Mac |
| `conn.welcomeNoKey` | No key (`MacWelcome.swift:84-108`, `try?` read `:113`) | `API_SERVER_KEY` missing, or the `.env` unreadable | Alert "Couldn't Connect" | "Hermes Agent on this Mac has no API key yet. Set API_SERVER_KEY in ~/.hermes/.env, restart it, then try again." | Words only | An unreadable `.env` reads as "no key" | Mac |
| `conn.welcomeAlert` | connect catch (`MacWelcome.swift:84-108`) | Connecting from the welcome window fails | Alert "Couldn't Connect" | The description, or raw `localizedDescription`; recovery dropped | None | Recovery line; no device checks | Mac |

### 5.2 Target

Every row walks the ladder in §3.1. "Gateway fix" below is the step list for a gateway that
doesn't answer, read from the Hermes source: `hermes gateway` running, `API_SERVER_ENABLED=true`,
`API_SERVER_HOST` set to an address this device can reach (`0.0.0.0` or the Tailscale address,
not `127.0.0.1`), and `API_SERVER_PORT` matching the port in the gateway's address.

| ID | Headline | Likely cause | Fix | Actions | Checks |
|---|---|---|---|---|---|
| `conn.offline` | "This \(device) is offline" | No network route at all | "Connect to Wi-Fi or Mobile Data. Hermes connects again by itself." | (none; reconnects when the path comes back) | `chk.path` |
| `conn.mobileData` | "Mobile Data is off for Hermes" | The person turned Mobile Data off for the app | "Turn on Mobile Data for Hermes in Settings, or join Wi-Fi." | Open Settings, Check Again | `chk.path` |
| `conn.wifi` | "Wi-Fi is off for Hermes" | Wi-Fi is turned off for the app | "Allow Wi-Fi for Hermes in Settings, or use Mobile Data." | Open Settings, Check Again | `chk.path` |
| `conn.localNetwork` | "Hermes can't use your local network" | Local Network is off for Hermes, and \(host) is on the local network | iPhone and iPad: "In Settings → Apps → Hermes, turn on Local Network." Mac: "In System Settings → Privacy & Security → Local Network, turn on Hermes." | Open Settings, Check Again | `chk.address`, `chk.localNetwork` |
| `conn.dns` | "Can't find \(host)" | Tailnet name: "This \(device) couldn't look up \(host). Tailscale is off on this \(device), or MagicDNS is off." (or, with a VPN up: "MagicDNS isn't answering on this \(device).") Other names: "No server by that name answered. The address may have a typo, or the name only works on another network." | Tailnet: "Open Tailscale and turn it on. If it's on, turn on Use Tailscale DNS in its settings, or use the gateway's 100.x address in Edit Gateway." Other: "Check the address in Edit Gateway. For a `.local` or home-network name, use the computer's IP address." When the last-known address still answers: "\(host) answered at \(address) before. Use that address?" with Use Address. | Check Again, Edit Gateway…, Copy Details | `chk.dns`, `chk.tailscale`, `chk.address`, `chk.path` |
| `conn.refused` | "Hermes isn't answering at \(host)" | "The computer was found, but nothing accepted the connection on port \(port)." | The gateway fix, as three steps, plus "Check that the port in Edit Gateway matches API_SERVER_PORT." | Check Again, Edit Gateway…, Copy Details | `chk.tcp`, `chk.identity` |
| `conn.unreachableHost` (new) | "\(host) can't be reached from this \(device)" | "There's no route to it: the network or a firewall blocks it." For a tailnet address: "Tailscale is off on this \(device), or the computer running Hermes is offline in Tailscale." | Tailnet: "Turn on Tailscale here and check the computer shows as connected in Tailscale." Other: "Join the same network as the gateway." | Check Again, Copy Details | `chk.tcp`, `chk.tailscale`, `chk.path` |
| `conn.timeout` | "\(host) didn't answer in time"; a tailnet address while Tailscale is off on this device (no `utun` holds a tailnet address): "Tailscale is off on this \(device)" (warning) | "The computer may be asleep, or a firewall is dropping the connection." Tailscale off: "\(host) is a Tailscale address, and Tailscale isn't connected on this \(device)." | "Wake the computer running Hermes, and keep it from sleeping while you use the app." Tailnet: "Check Tailscale is on, on both devices." Tailscale off: "Open the Tailscale app, turn it on and sign in to the same tailnet as the computer running Hermes. Then Try Again." | Try Again, Copy Details | `chk.tcp`, `chk.tailscale` |
| `conn.lost` | "The connection to \(host) dropped" | The network changed or the gateway restarted | "Hermes reconnects by itself. Your chat is safe on the gateway." | Try Again | `chk.path` |
| `conn.tls` | "\(host)'s certificate isn't trusted" (untrusted, unknown root), "\(host)'s certificate has expired", "\(host)'s certificate isn't valid yet" | The named certificate problem | Expired: "Renew the certificate on the server in front of Hermes." Untrusted: "Install the certificate's root on this \(device), or use the gateway's Tailscale https address, which has a trusted certificate." Not yet valid: "Check the date and time on this \(device)." A failed handshake (`.secureConnectionFailed`) reads its Secure Transport code, then the peer trust (`chk.tls`); when neither names a certificate problem: "Couldn't make a secure connection to \(host)", cause "The secure connection (TLS) failed before Hermes answered.", fix "Check the certificate and TLS settings on the server in front of Hermes, or use the gateway's Tailscale https address." | Check Again, Copy Details | `chk.tls`, `chk.access` |
| `conn.insecure` | "Couldn't connect to \(host)" (plain http to a name that isn't local; the app looks the name up first, and one it can't find reads as `conn.dns`) | "This connection must use HTTPS." | "Use the gateway's https address in Edit Gateway." | Edit Gateway…, Copy Details | |
| `conn.other` | "Couldn't connect to \(host)" | The URLError's own meaning, in the app's words (the table below) | Depends on the code (the table below); never the gateway fix unless `chk.tcp` failed | Check Again, Copy Details (with the code); Edit Gateway… where the fix is there | The ladder |
| `conn.badResponse` | "Something other than Hermes answered at \(host)" | "It didn't answer like a web server: the port may belong to another service." | "Check the port in Edit Gateway. Hermes's API server listens on API_SERVER_PORT, 8642 unless changed." | Edit Gateway…, Copy Details | `chk.identity` |
| `conn.notHermes` | "\(host) isn't a Hermes gateway" | "A web server answered on port \(port), not Hermes." Backend port: "That's Hermes's Bot Mode backend. The gateway's API server is on another port." | "Check the address and port in Edit Gateway." | Edit Gateway…, Copy Details | `chk.identity`, `chk.http` |
| `conn.redirect` | "\(host) sent the app to another address" | "It redirects to \(target)." For http to https on the same host: "It wants a secure connection." | Same host, https: "Use https:// in the gateway's address." with Use HTTPS. Another host: "Use \(target host) as the gateway's address, if you trust it." | Use HTTPS / Edit Gateway…, Copy Details | `chk.http`, `chk.access` |
| `conn.captive` (new) | "This Wi-Fi needs a sign-in first" | A captive portal answered instead of the gateway | "Open Safari and sign in to the Wi-Fi, then try again." | Check Again | `chk.http`, `chk.identity` |
| `conn.proxyError` | "The server in front of Hermes answered \(status)" | 502/504: "Hermes didn't answer it: `hermes gateway` may have stopped behind it." 503: "It's unavailable right now." | "Check `hermes gateway` is running on the computer behind the proxy." | Try Again, Copy Details | `chk.http`, `chk.identity` |
| `conn.serverError` | "Hermes couldn't do that" | Hermes's own message, with the status in details | Hermes's own advice; otherwise "Try again. If it keeps happening, check the gateway's log with `hermes logs`." | Try Again, Copy Details | `chk.http` |
| `conn.busy` | "Hermes is busy" | "It's running as many turns as it takes." If the 429 came from an access gateway or proxy, name it instead. | "It goes on by itself when a turn finishes." | Try Again | `chk.http`, `chk.access` |
| `conn.restarting` | "Hermes is restarting" | The gateway is draining before a restart | "It connects again by itself in a moment." | (none; reconnects) | `chk.http` |
| `conn.tooOld` | "\(name) needs a newer Hermes" | "Its Hermes Agent \(version) is older than the app supports." | "Update Hermes Agent: in Settings → Setup → Hermes Agent, or run `hermes update`, then `hermes gateway restart`." Status: "Update Hermes" (§5.3). | Update… where Hermes accepts it (setup.md §4.2), Check Again | `chk.version` |
| `conn.versionGap` | "\(feature) needs a newer Hermes" | Names the feature and the version that added it | Same as `conn.tooOld` | Update…, Check Again | `chk.version` |
| `conn.invalidResponse` | "Hermes answered in a way the app can't read" | Hermes and the app may be out of step | "Update the app and Hermes Agent. If it keeps happening, send the details to support." Never Swift's decoding text in the copy. | Copy Details | `chk.identity`, `chk.version` |
| `conn.status` | The status words in §5.3 | | | | All |
| `conn.composer` | "Can't send until \(fix)" when the cause needs the person; "Offline · messages wait for \(name)" only while the app retries | | | | |
| `conn.fixDropped` | (rule) Every surface in §2.3 shows the cause and fix or leads to one that does. The sidebar's failed state uses the cause's own icon and headline, not wifi.slash and "Can't reach". | | | | |
| `conn.liveness` | The headline of whatever failed | | A key, access or version failure moves the status to "Needs you"; it never stays "Connected". | | `chk.http`, `chk.key` |
| `conn.refreshSilent` | The error, on the chat list, after any refresh | | | Try Again | The ladder |
| `conn.waitSilent` | "Trying again in \(n) s" or "Waiting for you: \(fix)" on the banner and in the status | | | Check Again | |
| `conn.welcomeMissing` | "Hermes Agent isn't running on this Mac" only when nothing listens; otherwise the cause | Draining: "Hermes Agent is restarting." 401: "Hermes Agent answered but wants its API key." API server off: "Hermes Agent is running without its API server." Another port: "Hermes Agent's API server is on port \(port)." | API server off: "Set API_SERVER_ENABLED=true in its .env file, then run `hermes gateway restart`." | Look Again, Connect to Another Gateway… | `chk.tcp`, `chk.identity`, `chk.http` |
| `conn.welcomeOther` | "Another app is using port \(port)" | "\(process) is answering there, not Hermes Agent." | "Quit \(process), or set API_SERVER_PORT to another port and restart Hermes Agent." | Look Again | `chk.identity` |
| `conn.welcomeNoKey` | "Hermes Agent on this Mac has no API key" | Or: "The app couldn't read Hermes Agent's settings file." | "Set API_SERVER_KEY in Hermes's .env file, run `hermes gateway restart`, then Look Again." | Look Again (no Copy Details: a missing setting has no error to copy) | `chk.key` |
| `conn.welcomeAlert` | The row for the cause, with its fix | | | | The ladder |

`conn.other` by code: the cause and fix for each URLError code that has no row of its own.

| Code | Cause | Fix |
|---|---|---|
| `.cancelled` | "The request stopped before it finished." | "Try again." |
| `.badURL`, `.unsupportedURL` | "The address isn't one the app can open." | "Check the address in Edit Gateway. It starts with http:// or https://." |
| `.httpTooManyRedirects`, `.redirectToNonExistentLocation` | "\(host) sent the app on to another address it couldn't follow." | "Use the address Hermes answers at in Edit Gateway, not one that forwards to it." |
| `.cannotParseResponse`, `.cannotDecodeRawData`, `.cannotDecodeContentData`, `.zeroByteResource`, `.resourceUnavailable` | "\(host) answered with something the app couldn't read." | "Check Again. If it keeps happening, check the proxy in front of Hermes." |
| `.userAuthenticationRequired`, `.userCancelledAuthentication` | "\(host) asked for a sign-in the app couldn't give." | "Set up the proxy's sign-in in Edit Gateway → Access." |
| `.clientCertificateRequired`, `.clientCertificateRejected` | "\(host) wants a client certificate this \(device) didn't send." | "Import the certificate you were given in Edit Gateway → Access." |
| `.dataLengthExceedsMaximum` | "The answer was larger than the app accepts." | "Try again with less, such as a smaller file." |
| `.callIsActive` | "A phone call is using this \(device)'s mobile connection." | "Try again after the call, or join Wi-Fi." |
| `.backgroundSession*` | "The system stopped the app's background connection." | "Open Hermes and try again." |
| `.requestBodyStreamExhausted` | "What the app was sending couldn't be sent again." | "Try again." |
| `.cannotCreateFile` and the other file codes | "The app couldn't save what it downloaded." | "Free up space on this \(device) and try again." |
| Anything else | "The system reported an error the app has no explanation for yet." | "Check Again. If it keeps happening, copy the details into a bug report." |

### 5.3 Status words

`ConnectionStatus` today has Connected, Connecting…, Busy and Offline. In the target it says which
of these is true, everywhere it shows (sidebar footer, navigation subtitle, bot switcher, gateway
menu, Settings rows):

| Status | When | Composer |
|---|---|---|
| Connected · Hermes \(version) | The gateway answers | (none) |
| Connecting… / Reconnecting… | The first try, or a retry after a drop, within its grace time | (none) |
| Busy | The gateway answers slowly (`GatewayLiveness`) | "\(name) is busy, replies are slow" |
| Offline | This device has no network (`conn.offline`) | "Offline · messages wait for \(name)" |
| Can't reach · trying again in \(n) s | A cause the app retries by itself: DNS, refused, timed out, lost, a proxy 5xx | "Can't reach \(name) · messages wait" |
| Needs you · \(short cause) | A cause only the person can fix: "Key rejected", "No key", "Sign-in needed", "Update Hermes", "Local Network off", "Mobile Data off", "Certificate needed" | "Can't send until \(short fix)" |

The dot's colour follows the status: green, grey, amber for Busy and Can't reach, orange for Needs
you (AGENTS.md: orange only when something needs the person). In the sidebar footer a long status
takes a second line, with the dot beside the first, rather than cutting off the countdown.

## 6. Sign-in and keys

The gateway's API key, the Keychain that holds it, access gateways and client certificates in
front of Hermes (`GatewayAccess.swift`; [connecting-and-voice.md](connecting-and-voice.md) §11),
pairing ([onboarding.md](onboarding.md)) and the gateway editor (`BotEditorView.swift`). Bot
Mode's sign-in is in §7.

### 6.1 Today

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Platforms |
|---|---|---|---|---|---|---|---|
| `key.missing` | `HermesError.missingAPIKey` (`HermesError.swift:6`) | A verified gateway whose key the Keychain answered as not saved (`BotStore.foundNone`, `BotConfiguration.swift:494`); a nil client in `performConnect` (`BotWorkspace.swift:1187`) | `ConnectionBanner` with Edit Gateway (`ChatScreen.swift:961-966`); sidebar (Retry); status "Offline"; composer "Offline" | "No API key is saved for this gateway on this device." / "Add the key in Settings → Hermes Gateways." | Edit Gateway in the banner; Retry elsewhere can't help | Status says "Offline" | All |
| `key.keychainRead` | `AppModel.readSecret` (`AppModel.swift:255`); `HermesError.keychainUnavailable(status:)` (`:10`); `BotStore.missingKey` (`BotConfiguration.swift:465`) | Any Keychain read error | Banner, sidebar and roster line | **Done.** A refused read is recorded per account (`BotStore.secret`, `:572`), so `missingKey` answers `.keychainUnavailable`, never "No API key is saved…". It keeps checking, and `retryUnreadBots` (`needsAnotherRead`) connects again when protected data comes back, on iOS when the app comes forward, and on the Mac when it activates. **Done**: the refused `OSStatus` rides on `keychainUnavailable(status:)` (`BotStore.refusedStatus`), so -25308 reads "Unlock this \(device) to connect" / "Hermes connects when you unlock."; any other status, or none, reads "Hermes couldn't read \(name)'s key" | Words only for a locked device, which connects by itself once it unlocks; Try Again, Edit Gateway and Copy Details otherwise | None | All; Mac Debug builds keep keys in memory, gone after a relaunch (`KeychainStore.swift:26-43`) |
| `key.rejected` | `HermesError.unauthorized` (`:8`, `:34`, `:125`, `:249`) | Any 401 with JSON or an empty body | `ConnectionBanner` (Edit Gateway), sidebar (Retry), status "Offline", composer "Offline", pairing (`PairingConnectView.swift:160-174`), editor (`BotEditorView.swift:747-750`), Mac welcome alert | "Hermes rejected the API key. Check API_SERVER_KEY in the gateway's .env file." / "Profile URLs (/p/<name>) need that profile's own key." | Edit Gateway in the banner only | Status says "Offline"; the line doesn't say to paste the key again | All |
| `key.forbidden` | `HermesError.unauthorized` for a 403 (`:249`) | A 403 for a disallowed origin or host, or a proxy's JSON 403 | Same as `key.rejected` | Same | Same | **Yes**: 401 and 403 are merged, so a refused origin reads as a bad key | All |
| `key.keychainWrite` | `KeychainStore.Failure.unexpectedStatus` (`KeychainStore.swift:12-22`) | A Keychain write or delete fails | Editor generic catch (`BotEditorView.swift:751-754`), `RootView` "Couldn't Save" (`RootView.swift:206-213`), pairing save (`PairingConnectView.swift:414`) | "Keychain error: \(SecCopyErrorMessageString or "OSStatus \(status)")" | None | Raw Apple text | All; the Mac falls back for `errSecMissingEntitlement` |
| `key.putBack` | `Refusal.putBack`, `try? putBackInFile` (`BotConfiguration.swift:457`) | Writing a key back fails | Nothing | (none) | None | **Yes** | All |
| `key.loadFailed` | `AppModel` load (`AppModel.swift:48-49`) | Gateways fail to load at launch | `RootView` alert | "Couldn't Save" + the error, OK | None | The title says save for a load | All |
| `access.signInNeeded` | `AccessRefusal.signInNeeded` (`GatewayAccess.swift:448-465`; `HermesError.swift:64`, `:129`) | An access gateway refuses and no token or session was sent | Access banner (`ChatScreen.swift:991-1036`, `:597-617`), Access card (`GatewayAccessView.swift:561-586`), pairing card (`PairingConnectView.swift:288-310`), sidebar (description only), status "Sign-in needed" or "Offline", composer "Sign-in needed" | "An access gateway at \(host) answered, not Hermes." / "Set up a service token for this gateway in Edit Gateway → Access." · banner "An access gateway turned the app away" / "Sign in for \(name) in Access, or set up a service token." · card "An access gateway answered, not Hermes" · pairing "It showed a sign-in page. Set up Access for this gateway, then the app pairs with Hermes's key as usual." | Sign In… / Access / Set Up Access… | The banner doesn't show which host answered | All |
| `access.signInExpired` | `.signInExpired` (`HermesError.swift:65`, `:131`) | Refused while a session cookie was sent | Same | "Your sign-in to the access gateway at \(host) expired." / "Sign in again in Edit Gateway → Access." · banner "Your access sign-in expired" / "The access gateway in front of \(name) wants you to sign in again." · card "Sign in to reach \(name)" / "Sign in again to reach \(name). Your chats are safe on the gateway." | Sign In… | A policy change (no longer allowed) reads as expired | All |
| `access.tokenRejected` | `.tokenRejected` (`:66`, `:133`) | Refused while service-token headers were sent | Same | "The access gateway at \(host) refused the service token." / "Check the client ID and secret, and that the token is allowed for this gateway and hasn't expired." · banner "The access gateway refused the token" / "Check the service token for \(name) in Access." | Access | No | All |
| `access.headersRejected` | `.headersRejected` (`GatewayAccess.swift`) | Refused while only extra headers were sent (no token, no session cookie) | Same | "The access gateway refused the app's headers" / "Check the extra headers' names and values, and that the access gateway allows them for this gateway." · banner "The access gateway refused the headers" / "Check the extra headers for \(name) in Access." | Access | No | All |
| `access.misread` | `classify(response)` (`GatewayAccess.swift:448-465`) | Any cross-origin 3xx, or any non-JSON 401/403 with a body | As `access.signInNeeded` | As `access.signInNeeded` | Set Up Access… (wrong) | **Yes**: a plain proxy's HTML 401/403 or redirect reads as an access gateway (`conn.redirect`) | All |
| `access.keychain` | `BotStore.accessCredentials` `try?` (`BotConfiguration.swift:576-586`) | The Keychain can't read the token, session or certificate | As `access.signInNeeded` | As `access.signInNeeded` | Sign In… / Access (wrong) | **Yes**: nothing is sent, so a Keychain failure reads as a missing sign-in | All |
| `access.cantCheck` | `AccessCheck` has no failed case (`GatewayAccessView.swift:9-14`); `PairingConnectView.checkAccess` (`:344-357`); `BotEditorView.checkAccess` (`:629-646`) | Check Again hits offline, DNS or a 5xx | The card disappears or keeps its old state | (none) | None | **Yes** | All; the editor shows the card on iPhone and iPad only |
| `access.setupRow` | Setup → Access (`GatewaySetup.swift:212`) | The Access row can't check | Settings → Setup | "\(summary). Can't check until \(name) answers." | None | Why it can't | All |
| `access.sheetLoad` | `AccessSignInSheet` failed (`AccessSignInSheet.swift:205-210`) | The sign-in page fails to load | The sheet closes; the chat connects again | (none) | None | **Yes**: the page's DNS, TLS or offline error | All |
| `access.sessionSave` | `saveAccessSession` (`ChatScreen.swift:1031-1034`) | Saving the sign-in to the Keychain fails | Log only | (none) | None | **Yes**: the next request is refused again as expired | All |
| `access.draft` | `GatewayAccess` draft problems (`:62-77`); editor fallback (`BotEditorView.swift:655-656`) | Saving Access with a missing or invalid field | Access form, editor status | "Enter the service token's client ID." / "Enter the service token's secret." / "The client ID and secret can't contain line breaks or control characters." / "Header names use letters, digits and dashes, and can't be one the app sends itself." / "The client ID and secret need different header names." · fallback "Check the service token in Access." | Words only | The fallback loses which field | All |
| `cert.needed` | `.certificateNeeded` (`HermesError.swift:67`, `:135`) | `clientCertificateRequired`, or a TLS failure or dropped connection within 30 s of a challenge with no certificate offered (`GatewayAccess.swift:522-536`) | Access banner, card, sidebar | "The proxy at \(host) asks for a client certificate." / "Import the client certificate in Edit Gateway → Access." · banner "The proxy asks for a certificate" / "\(name)'s proxy asks for a certificate. Import one in Access." | Access / Import… | After 30 s, the same failure reads as `conn.lost` | All |
| `cert.rejected` | `.certificateRejected` (`:68`, `:137`) | `clientCertificateRejected`, or a failure after a challenge where one was offered | Same | "The proxy at \(host) refused the client certificate." / "Replace the client certificate in Edit Gateway → Access." · banner "The proxy refused this certificate" · card "It may be for another server, or revoked. Import the certificate this proxy expects." | Replace… | A server certificate problem right after a challenge reads as this | All |
| `cert.expired` | `.certificateExpired(date)` (`:69`) | As rejected, with an expired certificate | Same | "The proxy at \(host) refused the client certificate, which has expired." · banner "The certificate expired" / "\(name)'s certificate ran out. Replace it in Access." · card "It ran out on \(date), so the proxy turns the app away. Import a current one." | Replace… | No | All |
| `cert.unreadable` | Import (`ClientCertificateViews.swift:150`) | The file can't be read | Alert "Couldn't import the certificate" (`:131-138`) | "\(name) couldn't be read." | None | No | All |
| `cert.noKey` | Import (`:166`) | The file has no private key | Same alert | "\(name) has no certificate with its private key. Export it again with the key included." | Words only | No | All |
| `cert.catchAll` | Import catch-all (`:167-169`) | Any other error, a Keychain save failure included | Same alert | "\(name) isn't a .p12 or .pfx file the app can read." | Words only | **Yes**: Keychain errors are blamed on the file | All |
| `cert.password` | Wrong password (`:119-129`) | The PKCS#12 password is wrong | Password alert | "That password didn't open \(file.name). Try again." | Words only | No | All |
| `cert.elsewhere` | Certificate not on this device (`:77-82`) | It was imported on another device | Access row | "Not on this device. Replace it to use it here." | Words only | No | All |
| `cert.picker` | `fileImporter` failure (`:142`) | The file picker fails | Nothing | (none) | None | **Yes** | All |
| `pair.linkIgnored` | `PairingLink(url:)` nil (`PairingLink.swift:71-94`); `WindowRouter.open` (`WindowRouter.swift:139-155`); `RootView.onOpenURL` (`RootView.swift:214-215`) | A malformed or cut-off pairing link opens from Camera, Safari or Messages | Nothing | (none) | None | **Yes** | All |
| `pair.notHermes` | `ScanProblem.notHermes` (`PairingScanner.swift`) | The scanned code isn't a Hermes link | Scanner overlay | "That isn't a Hermes pairing code." | None | No | iPhone, iPad |
| `pair.newerVersion` | `ScanProblem.newerVersion` (`PairingScanner.swift:163-183`) | A `hermesapp://` code fails to parse: a missing key, a bad address, or `v` ≠ 1 | Scanner overlay | "This code needs a newer Hermes. Update the app, then scan again." | Words only (wrong) | **Yes**: a damaged code reads as a version problem | iPhone, iPad |
| `pair.camera` | Camera denied (`PairingScanner.swift:90-100`) | Camera permission is off | Scanner | "Camera access is off" / "Allow Hermes to use the camera in Settings, or scan the code with the Camera app." | Open Settings | No | iPhone, iPad |
| `pair.noScanner` | Scanner unsupported | No camera, or scanning unavailable | Scanner | "This device can't scan codes" / "Open the Camera app and point it at the code instead; Hermes opens from there." | Words only | No | iPhone, iPad |
| `pair.scanStart` | `try? scanner.startScanning()` (`PairingScanner.swift:303`) | Starting the scanner throws | The idle hint stays | (none) | None | **Yes** | iPhone, iPad |
| `pair.loopback` | `PairingSheet` (`PairingSheet.swift:203-207`) | The Mac's gateway address is 127.0.0.1 or localhost | Pair a Device | "Other devices can't reach this address" / "\(address) only works on this machine. Give the gateway an address your iPhone can reach, such as its Tailscale name or network address, then pair." | Words only | No | Mac |
| `pair.warning` | `PairingSheet` (`:188`) | Always | Pair a Device | "Anyone who scans this code can use your Hermes. Show it only to devices you own." | n/a | n/a | Mac |
| `pair.insecure` | `PairingConnectView` (`:130`) | Plain http to a host that isn't local or tailnet | Connect sheet | "This address isn't encrypted and isn't on your network: the API key and your chats would travel readable. Connect only if you trust every network in between." | Words only | No | All |
| `pair.nameCollision` | `PairingConnectView` (`:133`) | Same name, another address | Connect sheet | "You already have a gateway called \(saved.name) at another address. Connect only if you made this code yourself." | Words only | No | All |
| `pair.deadline` | `AppModel.checkPairing` (`AppModel.swift:562-600`, `withDeadline` `:637-652`) | The whole check takes over 12 s | Failed label | "\(host) took too long to respond." + the Tailscale or `hermes gateway` line | Words only | **Yes**: which step was slow | All |
| `pair.firstTry` | `failedFast` retry (`AppModel.swift:569-573`, `:630`) | The first try fails fast; the app retries once after 1.5 s for the Local Network prompt | Nothing, then the failed label | (none), then "Can't reach…" | None | **Yes**: a denial at the prompt reads as "Can't reach"; pairing never runs `explained()` | iPhone, iPad, Mac |
| `pair.wrongHint` | `describe` fallback (`PairingConnectView.swift:427-459`, `:447`) | Any error without its own recovery line: TLS, offline, lost, too old, server, invalid response | Failed label | The description + "Make sure this device can reach \(host): the same network, or Tailscale on." | Words only (often wrong) | **Yes** | All |
| `pair.botMode` | `describe` Bot Mode cases | Bot Mode's password is wrong, or `hermes serve` can't be reached | Failed label, Connect Without Bot Mode (`:221`) | "Check the password, or connect without Bot Mode and sign in later." / "Check that hermes serve is running, or connect without Bot Mode for now." | Connect Without Bot Mode | No | All |
| `pair.genericCatch` | Generic catch (`:423`) via `BotRoster.describe` (`BotRoster.swift:850-861`) | A non-`HermesError` | Failed label | "Can't reach Hermes at the Hermes backend." / "Can't reach the Hermes backend right now." | None | **Yes**: the placeholder replaces the host | All |
| `pair.saveFailed` | Pairing save (`PairingConnectView.swift:389-424`, `:414`) | Saving the gateway or key fails after "Connected" | The sheet closes, then "Couldn't Save" + "Keychain error: …" | As `key.keychainWrite` | None | The success screen came first, then the gateway is missing | All |
| `editor.insecure` | `BotEditorView` (`:189-190`) | Plain http to an internet host | Form | "Plain HTTP over the internet sends your key unencrypted. Use HTTPS or a private network such as Tailscale." | Words only | No | All |
| `editor.noDiagnosis` | `submit` (`:747-750`) | Connect fails | Form status | The description and recovery line from §5 | Words only | **Yes**: no route or Local Network check, so a denial reads as "Can't reach" with the gateway hint | All |
| `editor.rawCatch` | `submit` generic catch (`:751-754`) | A non-`HermesError` | Form status | Raw `localizedDescription` ("Keychain error: …") | None | Raw text | All |
| `editor.botMode` | Bot Mode probe (`:705-708`) | The backend probe fails | Form status | "Bot Mode: …" / "Check that `hermes serve` (or Hermes Desktop) is running and reachable at \(url)." | Words only | Which step failed | All |
| `editor.checkAccess` | `checkAccess` (`:629-646`) | Check Again in Access | Access card | The description or "Couldn't connect." + recovery | Words only | Non-`HermesError`s are swallowed | iPhone, iPad |
| `editor.probeBackend` | `AppModel.probeBackend` (`AppModel.swift:794-829`) | The Bot Mode backend wants credentials | Form | "This backend needs a sign-in. Choose “Username & password”." / "Paste the backend's session token." / "Enter the backend's username and password." | Words only | No | All |

### 6.2 Target

| ID | Headline | Likely cause | Fix | Actions | Checks |
|---|---|---|---|---|---|
| `key.missing` | "No key for \(name) on this \(device)" | The key was never added here, or was removed | "Paste the gateway's API_SERVER_KEY in Edit Gateway, or scan its pairing code." Status: "Needs you · No key". | Edit Gateway…, Scan Code (iPhone, iPad) | `chk.key`, `chk.keychain` |
| `key.keychainRead` | Locked device: "Unlock this \(device) to connect"; other statuses: "Hermes couldn't read \(name)'s key" | -25308: the device is locked. -34018: the build can't use the Keychain. Other: the status, in details | Locked: "Hermes connects when you unlock." Other: "Try again. If it keeps happening, paste the key again in Edit Gateway." Never "No key" when a key exists. | Try Again, Edit Gateway…, Copy Details | `chk.keychain` |
| `key.rejected` | "\(name) didn't accept the key" | "The key on this \(device) doesn't match the gateway's API_SERVER_KEY." Profile URL: "Profile addresses (/p/\(profile)) need that profile's own key." | "Copy API_SERVER_KEY from the gateway's .env file and paste it in Edit Gateway, or scan a new pairing code." Status: "Needs you · Key rejected". | Edit Gateway…, Copy Details | `chk.key`, `chk.http` |
| `key.forbidden` | "\(host) refused this \(device)" | "Hermes didn't allow this connection's origin or host." For a proxy's 403: "The server in front of Hermes refused it." | Hermes: "Add this \(device)'s address to API_SERVER_CORS_ORIGINS or the allowed hosts on the gateway, then restart it." (exact keys from the Hermes source). Proxy: "Check the proxy's access rules." | Check Again, Copy Details | `chk.http`, `chk.access`, `chk.identity` |
| `key.keychainWrite` | "Hermes couldn't save \(what) on this \(device)" | The Keychain status, in the app's words | Locked: "Unlock and try again." Other: "Try again. Your other gateways aren't affected." | Try Again, Copy Details | `chk.keychain` |
| `key.putBack` | "Hermes couldn't save \(name)'s key" | As `key.keychainWrite` | As `key.keychainWrite` | Try Again | `chk.keychain` |
| `key.loadFailed` | Title "Couldn't Load Your Gateways" | The status | "Quit and reopen Hermes. Your gateways are still saved." | OK, Copy Details | `chk.keychain` |
| `access.signInNeeded` | "Sign in to reach \(name)" | "An access gateway at \(host) stands in front of Hermes and asks for a sign-in." | "Sign in, or add a service token in Edit Gateway → Access." Status: "Needs you · Sign-in needed". | Sign In…, Access…, Copy Details | `chk.access`, `chk.keychain` |
| `access.signInExpired` | "Your sign-in to \(host) ended" | "It expired, or you're no longer allowed in." | "Sign in again. Your chats are safe on the gateway." | Sign In… | `chk.access` |
| `access.tokenRejected` | "\(host) refused the service token" | "The client ID or secret is wrong, or the token isn't allowed for this application, or it expired." | "Check the client ID and secret in Edit Gateway → Access against the access gateway's settings." | Access…, Copy Details | `chk.access` |
| `access.headersRejected` | "\(host) refused the app's headers" | "An extra header's name or value is wrong, or the access gateway doesn't allow them for this application." | "Check the extra headers in Edit Gateway → Access against the access gateway's settings." | Access…, Copy Details | `chk.access` |
| `access.misread` | (retired into `conn.redirect`, `conn.proxyError` and `key.forbidden`) Classify as an access gateway only on a sign-in redirect or page | | | | `chk.access`, `chk.http` |
| `access.keychain` | "Hermes couldn't read \(name)'s access sign-in" | The Keychain status | As `key.keychainRead` | Try Again, Access… | `chk.keychain` |
| `access.cantCheck` | "Couldn't check access to \(name)" | The row from §5 for what failed | That row's fix | Check Again | The ladder |
| `access.setupRow` | "\(summary). Can't check: \(short cause)" | The cause from the ladder | That row's fix | Check Again | The ladder |
| `access.sheetLoad` | "The sign-in page didn't load" | The page's error, read through the ladder | That row's fix | Try Again, Copy Details | The ladder |
| `access.sessionSave` | "You're signed in, but Hermes couldn't keep the sign-in" | The Keychain status | "Sign in again. If it keeps happening, restart this \(device)." | Sign In…, Copy Details | `chk.keychain` |
| `access.draft` | The field's own line, beside the field | | | | |
| `cert.needed` | "\(host) asks for a client certificate" | "A proxy in front of Hermes lets in only devices with one." | "Import the .p12 or .pfx file you were given in Edit Gateway → Access." | Import…, Access… | `chk.access`, `chk.tls` |
| `cert.rejected` | "\(host) refused this certificate" | "It may be for another server, or revoked." Only when the server's own certificate checked out; otherwise `conn.tls`. | "Import the certificate this proxy expects." | Replace…, Copy Details | `chk.access`, `chk.tls` |
| `cert.expired` | "The certificate for \(host) expired on \(date)" | | "Import a current one." | Replace… | `chk.access` |
| `cert.unreadable` | "Hermes couldn't open \(file)" | "The file may still be downloading, or be in a folder Hermes can't read." | "Move it to Files on this \(device) and import it again." | Choose Another… | |
| `cert.noKey` | Unchanged | | | Choose Another… | |
| `cert.catchAll` | File errors: "\(file) isn't a certificate Hermes can read"; Keychain errors: "Hermes couldn't save the certificate on this \(device)" | The real error, by type | File: "Export it again as .p12 with its private key." Keychain: as `key.keychainWrite`. | Choose Another…, Copy Details | `chk.keychain` |
| `cert.password` | Unchanged | | | | |
| `cert.elsewhere` | Unchanged | | | Replace… | |
| `cert.picker` | "Hermes couldn't open the file picker" | | "Try again." | Try Again | |
| `pair.linkIgnored` | "This pairing link is damaged" | "Part of it is missing: links cut by a chat app or an email often lose the end." | "Scan the code instead, or copy the whole link again." Shown in the app, never nothing. | Scan Code (iPhone, iPad), OK | |
| `pair.notHermes` | Unchanged | | | | |
| `pair.newerVersion` | Only for a code with a newer `v`: "This code needs a newer Hermes app". Otherwise: "This pairing code is damaged" | | Newer: "Update Hermes from the App Store or TestFlight, then scan again." Damaged: "Show a new code on the gateway and scan again." | (none) | |
| `pair.camera` | Unchanged | | | Open Settings | `chk.permission` |
| `pair.noScanner` | Unchanged | | | | |
| `pair.scanStart` | "The camera didn't start" | Another app may be using it | "Close other apps using the camera, then try again." | Try Again | `chk.permission` |
| `pair.loopback` | Unchanged | | | | |
| `pair.warning`, `pair.insecure`, `pair.nameCollision` | Unchanged | | | | |
| `pair.deadline` | The row for the step that was slow, from §5 or §7 | | | Try Again | The ladder |
| `pair.firstTry` | Wait for the Local Network answer; a denial is `conn.localNetwork` | | | Open Settings | `chk.localNetwork` |
| `pair.wrongHint` | (rule) Each cause's own fix from §5; never a reachability hint for a cause that reached the server | | | | The ladder |
| `pair.botMode` | The §7 row for the cause, plus "Chats work without Bot Mode." | | | Connect Without Bot Mode, Try Again | `chk.botSignIn` |
| `pair.genericCatch` | The row for the cause, with the real host | | | | The ladder |
| `pair.saveFailed` | Before the success screen: "Hermes couldn't save \(name)" | The Keychain status | As `key.keychainWrite`; save first, then say "Connected" | Try Again, Copy Details | `chk.keychain` |
| `editor.insecure` | Unchanged | | | | |
| `editor.noDiagnosis` | The §5 row from the ladder, shown under the address field | | | Check Again, Open Settings where it applies | The ladder |
| `editor.rawCatch` | The row for the error's type (Keychain errors are `key.keychainWrite`) | | | | `chk.keychain` |
| `editor.botMode` | The §7 row for the cause, naming the backend's host | | | Try Again | `chk.botSignIn`, the ladder |
| `editor.checkAccess` | As `access.cantCheck`; on Mac too | | | Check Again | |
| `editor.probeBackend` | Unchanged | | | | `chk.botSignIn` |

## 7. Bot Mode

Bot Mode talks to Hermes's backend (`hermes serve`) over REST (`BackendClient`) and a JSON-RPC
socket (`GatewaySocket`). Both feed `BotRoster.State`, which the Bots list, the Bots grid, the
chat's `BotModeBanner`, `ConnectionStatus`, the composer and Settings → Setup all read
([setup.md](setup.md) §4.1). Roster states are plain strings today, so no recovery line reaches
any of those places; the target gives the roster a `Problem` with every part from §2.1. Bots,
group chats and the Bot Screen follow in §7.3 and §7.4.

### 7.1 Today: the backend and the roster

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Platforms |
|---|---|---|---|---|---|---|---|
| `bot.urlError` | `BotRoster.describe` URLError branch (`BotRoster.swift:850-862`) via `HermesError.from(urlError:, host: "the Hermes backend")` | The socket can't connect: DNS, refused, timeout, TLS, lost | Bots offline card (`SidebarView.swift:541-556`), grid "Can't reach your Bots" (`BotChatViews.swift:556-563`), chat `BotModeProblem` (`BotRosterSections.swift:199-240`), Setup `.unreachable` (`SetupCenter.swift:118`), BotSheet, pairing, Edit Gateway "Bot Mode: …" | "Can't reach Hermes at the Hermes backend." / "the Hermes backend took too long to respond." / "The connection to the Hermes backend was lost." Setup adds "Chats still work." and "Check that Hermes's backend is running on \(gatewayName):" `hermes serve` | Retry; Setup: Edit Gateway… | **Yes, the trigger**: the host becomes a placeholder, DNS and refused merge, `.other` text is dropped, no recovery line, no device checks, and the same outage reads with the real host when a REST call fails first | All |
| `bot.posix` | `describe` POSIX branch | "Socket is not connected", "Connection reset" | Same | "Can't reach the Hermes backend right now." | Retry | The errno | All |
| `bot.rawFallback` | `describe` fallback | Any other error | Same | Raw `localizedDescription` | Retry | Raw text | All |
| `bot.notHermes` | `BackendClient.Failure.notHermes` (`BackendClient.swift:51`) | The backend address answers, but not as Hermes's backend | Same as `bot.urlError` | "That address isn't a Hermes backend (`hermes serve`)." | Retry; Setup: Edit Gateway… | What did answer | All |
| `bot.wrongServer` | `stopTrying(.wrongServer)` (`BotRoster.swift:647`); `BotModeWarning.stopped(.wrongServer)` (`BotModeWarning.swift:60-66`) | `check()` finds the gateway's API server at Bot Mode's address | Grid, card and banner as `failed`; Setup row and card; feature rows | Titles "Bots are offline" / "Can't reach your Bots" over "\(address) answered as Hermes's API server, so the sign-in could never work. Bot Mode stopped trying. Chats still work." · Setup "The address is the gateway, not its backend." · feature rows "Bot Mode on \(gatewayName) isn't answering." | Chat, sidebar, grid: Retry only. Setup: Edit Backend… | Three ways of telling one cause; the titles contradict the body | All |
| `bot.apiServerTyped` | `BotModeWarning.check(.apiServer)` (`:31-37`) | Edit Gateway's backend address answers as the API server | `BotModeWarningCard` in Edit Gateway and Setup | "This is the gateway, not Bot Mode's backend" / "\(address) answered as Hermes's API server. Bot Mode needs the backend, which has its own address, usually port 9119." + steps (`HERMES_DASHBOARD_SESSION_TOKEN`, `hermes serve --host 0.0.0.0`, Session token) | Check Again | No | All |
| `bot.unsupportedSignIn` | `BotModeWarning.check(.unsupported)` (`:38-44`) | The backend signs in only with Nous or SSO | Same card | "Bot Mode can't sign in to this backend" / "This backend signs in only with Nous or single sign-on, which Bot Mode can't use. It needs a password or a session token." + steps | Check Again | No | All |
| `bot.checkSilent` | `check()` `.unreachable` and `.notHermes` → nil (`BotModeWarning.swift:45-46`); `BotEditorView.readBackend` catch (`BotEditorView.swift:508-518`) | Edit Gateway's address check fails | Nothing; the footer keeps its default text | (none) | None | **Yes** | All |
| `bot.tokenWithheld` | `stopTrying(.tokenWithheld)` (`BotRoster.swift:648-649`) | An Automatic link on a 0.23+ backend that withholds its token | Sidebar, grid, banner (`signInRequired`); Setup row `.signInNeeded` (`GatewaySetup.swift:228-277`) | "Hermes doesn't share its session token with apps. On the computer running Hermes, copy it from webapp/session-token in its Hermes folder (usually ~/.hermes), then sign in to Bot Mode with Session token." · Setup "Bot Mode on \(gatewayName) needs you to sign in again." | Sign In… | **Yes, in Setup**: the only steps that fix it | All |
| `bot.webappMissing` | `Failure.tokenNotFound` (`BackendClient.swift:52`); `discoverSessionToken` (`:209-220`) | 404 "The Webapp is not built. Run: hermes webapp", or a 503 when `hermes update` couldn't rebuild it | As `bot.tokenWithheld`, or `failed` | "Couldn't read the session token. Is `hermes serve` running on this Mac?" or the tokenWithheld steps | Retry / Sign In… (wrong) | **Yes**: Hermes's own reason and its command; "this Mac" on iPhone and iPad | All |
| `bot.signInMissing` | `signInRequired(nil)` (`BotRoster.swift:523`) | A Token or Password link with no saved credential | Sidebar, grid, banner | "Sign in to see your Bots" | Sign In… | Doesn't say the credential is missing | All |
| `bot.refused` | `stopTrying(.refused)` (`BotRoster.swift:645-646`); `Failure.signInRequired` (`:53`); `Failure.invalidCredentials` (`:54`) | A 401 on a Token or Password link, a missing ticket, a wrong password | Sidebar, grid, banner; Setup row and card (`BotModeWarning.swift:53-59`); Settings gateway list (`botModeStopLine`) | "The backend refused Bot Mode's sign-in. Check the username and password, or the session token." · Setup "Sign-in refused, so Bot Mode stopped trying." · list "Bot Mode can't sign in" · "The username or password is wrong." never reaches the roster | Sign In… / Edit Sign-In… | Which credential, and an Automatic link reads "username and password" it doesn't have | Mac shows the list line after the address; iPhone and iPad replace the address |
| `bot.keychain` | `failed(HermesError.keychainUnavailable(status:))` (`BotRoster.swift:575`) | Bot Mode's credential can't be read. **Done**: a refused read of a saved sign-in lands here, not on `bot.signInMissing` (`BotStore.foundNone(.backendCredential)`), and carries the status the Keychain refused with (`BotStore.refusedStatus(.backendCredential)`) | Card, grid, banner, Setup | "Hermes couldn't read Bot Mode's sign-in" / -25308: "Hermes connects when you unlock."; otherwise "Try again. If it keeps happening, paste the key again in Edit Gateway." | Retry | None | Mostly iPhone and iPad (locked) |
| `bot.rateLimited` | `Failure.rateLimited` (`BackendClient.swift:55`) | Any 429 | Card, grid, banner | "Too many sign-in attempts. Wait a minute and try again." | Retry (runs at once) | Every 429 reads as a sign-in limit | All |
| `bot.versionGap` | `Failure.http(404)` with `HermesVersionGap.isMissingRoute`; RPC -32601 | The backend is older than the route or method | Wherever the call shows | `HermesVersionGap.message` | Words only | The route or method | All |
| `bot.httpMessage` | `Failure.http(status, message)` (`:58-60`) | A non-2xx with a message | Roster or the view | The server's message | Retry | The status | All |
| `bot.httpBare` | `Failure.http(other, nil)` (`:62`) | A non-2xx without a body | Roster | "The Hermes backend answered \(status)." | Retry | No host or meaning (the old "answered 404" loop) | All |
| `bot.busy` | `isSlowAnswer` (`BackendClient.swift:74-87`); `markBusy` | 502/503/504, a handshake or request timeout | Sidebar footer, grid, composer | "\(botName) is busy · Bots are slow" / "\(botName) is busy · Bots will catch up" / "\(gateway) is busy. Your Bots show as soon as it answers." / "\(gateway) is busy" | None (it waits) | A stopped `hermes serve` reads as busy for 5 minutes | All |
| `bot.busyGiveUp` | `BotRoster.swift:762` | Slow answers for 300 s | All `failed` surfaces | "Your Bots haven't answered for 5 minutes. \(name ?? "The Mac") may be overloaded, or hermes serve stopped there." | Retry | The last real error; "The Mac" on a Linux host | All |
| `bot.notConnected` | `GatewaySocket.Failure.notConnected` (`GatewaySocket.swift:148-164`) | A request with no socket | BotSheet, New Group, Bot chat | "Not connected to the Hermes backend." | None | Why it isn't connected | All |
| `bot.handshake` | `Failure.handshakeTimedOut` | The socket isn't ready in 60 s | Busy, then `failed` | "The Hermes backend didn't answer. Check the address and that `hermes serve` is running." | Retry | Counted as busy for 5 minutes | All |
| `bot.rpcTimeout` | `Failure.timedOut(method)` | A request's own timeout | Every RPC caller ("Bot Mode: Hermes didn't answer profiles.list in time.") | "Hermes didn't answer \(method) in time." | Words only | Shows the method name | All |
| `bot.closed` | `closed("Disconnected…")`, `closed("Lost the connection…")` (`GatewaySocket.swift:233`, `:291`, `:525`, `:587`, `:618`) | Shutdown, heartbeat, probe | `connecting`, then `failed` after the 20 s grace | "Disconnected from the Hermes backend." / "Lost the connection to the Hermes backend." | Retry | The close code and the underlying error | All |
| `bot.close4401` | Close 4401 (`GatewaySocket.swift:465`) | The socket is closed for its sign-in | Token and Password links: as `bot.refused`. Automatic: Bots offline card | "The Hermes backend rejected the sign-in. Sign in again in Settings." | Retry (wrong) | Points to Settings; the fix is Edit Gateway, a separate window on Mac | All |
| `bot.close4403` | Close 4403 (`:466`) | The backend refuses the Host or Origin | `failed` + reconnect every 15 s | "The Hermes backend refused this connection (host or origin not allowed)." | Retry (loops) | No fix; the loop never stops | All |
| `bot.routeBlocked` | `route?.blocked` (`BotRoster.swift:770-772`) | Wi-Fi, Mobile Data or Local Network is off for Hermes | All `failed` surfaces | "Hermes isn't allowed on your local network." / "Wi-Fi is off for Hermes." / "Mobile Data is off for Hermes." | Retry only | The recovery line and Open Settings (the gateway banner has both) | iPhone, iPad; Mac Local Network |
| `bot.access` | `waitForAccess` (`BotRoster.swift:781-786`) | An access gateway wants a sign-in | Chat: `ConnectionBanner`; sidebar: Sign In… / Access; grid: Retry | §6 access copy | Grid: Retry only | No | All |
| `bot.refreshSilent` | `refresh()` (`BotRoster.swift:1685-1714`) | `profiles.list` fails after the roster loaded | Nothing | (none) | None | **Yes** | All |
| `bot.loadedHidden` | Sidebar `botsState` (`SidebarView.swift:557-558`); grid | `failed` with a cached or loaded roster | Nothing in the list | (none) | None | **Yes**: only a Bot chat's banner or Setup shows it | All |
| `bot.statusMode` | `ConnectionStatus` (`SidebarView.swift:1055-1060`) | Bot Mode fails while the sidebar shows Chats | Footer, subtitle, Mac Settings list | "Connected · Hermes \(v)" | None | **Yes**: Bot Mode is read only in Bots mode | iPad and Mac footer; iPhone subtitle |
| `bot.composer` | Composer hint (`ComposerView.swift:108-125`) | In a Bot chat | Under the composer | "Sign-in needed" / "Offline · messages wait for \(gateway)" / "Connecting…" / "\(gateway) is busy" | None | No reason | All |
| `bot.setupUnreachable` | `GatewaySetup.botMode` `.unreachable(reason)` (`SetupCenter.swift:118`) | Any `failed` | Setup row and page | The reason + "Chats still work." + "Check that Hermes's backend is running on \(gatewayName):" `hermes serve` | Edit Gateway… | Every cause (Keychain, route, access) gets the `hermes serve` step | All |
| `bot.featureRows` | `GatewaySetup.needsBotMode` (`GatewaySetup.swift:610-632`); `BotModeSetupMessage` (`BotModeSetup.swift:60-115`) | Board, Learned, Projects and other features without Bot Mode | Feature rows, full-area messages | "Bot Mode on \(gatewayName) isn't answering." / "Needs Bot Mode, which needs you to sign in again." / "Needs Bot Mode, which isn't linked for \(gatewayName)." / "Bot Mode isn't answering" | `botModeFix` + Check Again | The reason | All |
| `bot.probe` | Edit Gateway Save, Bot Mode probe (`BotEditorView.swift:702-709`; `AppModel.probeBackend` `:794-829`) | The probe fails | Form status | "Bot Mode: \(describe(error))" + "Check that `hermes serve` (or Hermes Desktop) is running and reachable at \(url)." · Automatic + `auth_required`: "This backend needs a sign-in. Choose “Username & password”." | Words only | As `bot.urlError`; it suggests Username & password where only Session token works | All |
| `bot.noSession` | `signIn` (`BackendClient.swift:252-261`) | A password sign-in returns no session | Edit Gateway, pairing | "Bot Mode: Signed in, but the backend didn't start a session." | Words only | The status | All |

### 7.2 Target: the backend and the roster

Every row here names the backend's real host. The checks in §3 run against the backend's own
address, so a DNS failure there gets `conn.dns`'s fix with the backend's name in it. "Chats still
work." follows the Bot Mode headlines, because the gateway can be fine while Bot Mode is not. In a
Bot's chat, which is the one that doesn't work, it reads "Gateway chats still work. Sign in to Bot
Mode to message here." for a sign-in and "Gateway chats still work." for the rest
(`Problem.inBotChat`).

| ID | Headline | Likely cause | Fix | Actions | Checks |
|---|---|---|---|---|---|
| `bot.urlError` | (retired) Each cause gets its §5 row with the backend's host: `conn.dns`, `conn.unreachableHost`, `conn.refused`, `conn.timeout`, `conn.tls`, `conn.lost`, prefixed "Bot Mode: " where the place doesn't say it | The ladder's answer | That row's fix, with `hermes serve` in place of `hermes gateway`: "Run `hermes serve --host 0.0.0.0` on \(host)" for a refused port | That row's actions | The ladder, on the backend address |
| `bot.posix`, `bot.rawFallback` | (retired into the ladder) | | | | The ladder |
| `bot.notHermes` | "\(host):\(port) isn't Hermes's backend" | "Something else answered there (\(what answered: a web page, another app))." | "Check the backend address in Edit Gateway. Hermes's backend usually listens on port 9119." | Edit Backend…, Copy Details | `chk.identity` |
| `bot.wrongServer` | Everywhere: "Bot Mode's address is the gateway, not its backend" | "\(address) answered as Hermes's API server." | "In Edit Gateway, set Bot Mode's address to the backend, usually port 9119. On the computer running Hermes, run `hermes serve --host 0.0.0.0`." | Edit Backend… (never Retry) | `chk.identity` |
| `bot.apiServerTyped`, `bot.unsupportedSignIn` | Unchanged | | | Check Again | `chk.identity`, `chk.botSignIn` |
| `bot.checkSilent` | Under the field: the §5 row for what the check found ("Can't find \(host)", "Nothing answers at \(host):\(port)", "\(host) isn't Hermes's backend") | | | Check Again | The ladder |
| `bot.tokenWithheld` | Everywhere, Setup included: "Bot Mode needs the session token" | "Hermes 0.23 and later don't share the token with apps." (Hermes 1.0+ also sets `html_token=False` on `hermes dashboard`/`hermes serve`; macOS loopback recovers via `LocalRendezvousToken` from `host-serve.token`, while non-local or missing-rendezvous Automatic links preserve `Failure.tokenNotFound` across initial discovery and restart re-reads.) | "On the computer running Hermes, copy the token from webapp/session-token in its Hermes folder (usually ~/.hermes). In Edit Gateway, choose Session token and paste it." | Sign In…, Copy Steps | `chk.botSignIn` |
| `bot.webappMissing` | "Hermes's web app isn't built on \(host)" | Hermes's own reason, quoted | "On \(host), run `hermes webapp`, then Check Again." (Hermes's command, from its message) | Check Again, Copy Details | `chk.botSignIn`, `chk.http` |
| `bot.signInMissing` | "Sign in to Bot Mode on \(name)" | "No sign-in is saved on this \(device)." | "Add the password or session token in Edit Gateway." | Sign In… | `chk.keychain` |
| `bot.refused` | "\(host) refused Bot Mode's \(password or session token)" | Password: "The username or password is wrong." Token: "The token changed when Hermes restarted, or it was mistyped." Automatic: "The backend wants a sign-in now." | "Enter it again in Edit Gateway. Bot Mode stopped trying until you do." | Edit Sign-In… | `chk.botSignIn` |
| `bot.keychain` | "Hermes couldn't read Bot Mode's sign-in" | The Keychain status (`key.keychainRead`) | As `key.keychainRead` | Try Again | `chk.keychain` |
| `bot.rateLimited` | Sign-in routes: "Too many sign-in attempts"; others: "\(host) asked Hermes to slow down" | | "Hermes tries again in \(Retry-After or 60 s)." Retry stays disabled until then. | Try Again (counted down) | `chk.http` |
| `bot.versionGap` | "\(feature) needs a newer Hermes on \(host)" | | "Run `hermes update` on \(host), then restart `hermes serve`." | Copy Details | `chk.version` |
| `bot.httpMessage` | The server's message, with the host and status in details | | | Retry, Copy Details | `chk.http` |
| `bot.httpBare` | "\(host) answered \(status meaning)" (as `conn.status`) | | The `conn.status` fix for that status | Retry, Copy Details | `chk.http` |
| `bot.busy` | Unchanged for the first 30 s; then the §3 checks run once, and a refused or missing backend gets its own row instead of "busy" | | | | `chk.tcp`, `chk.http` |
| `bot.busyGiveUp` | "Your Bots haven't answered for 5 minutes" | The last real error, in the app's words; "\(gateway name)", never "The Mac" | That error's fix | Retry, Copy Details | The ladder |
| `bot.notConnected` | The roster's current problem, never its own line | | | | |
| `bot.handshake` | As `bot.busy`, then the ladder | | | | The ladder |
| `bot.rpcTimeout` | "Hermes didn't answer in time" | The feature by name ("listing your Bots"), never the method; the method goes in details | "Try again. If it keeps happening, check that `hermes serve` is running on \(host)." | Try Again, Copy Details | `chk.socket` |
| `bot.closed` | "Reconnecting…" during the grace, then the ladder's row | | | | `chk.socket` |
| `bot.close4401` | As `bot.refused`; "Sign in again in Edit Gateway" (includes Hermes 1.0+'s pre-accept `ws.close(code=4401)` HTTP 403 -> `URLError.badServerResponse`, classified as `Failure.signInRequired` once a lightweight `GET /api/sessions?limit=1` probe confirms 401 while leaving non-401 proxy 502 on normal backoff) | | | Edit Sign-In… | `chk.botSignIn` |
| `bot.close4403` | "\(host) didn't allow this \(device)'s connection" (`lock.shield.fill`; status "connection not allowed") | "Hermes's backend accepts connections only from its own host or allowed origins, and only for the Bot this device signed in to. Check Again signs in for the Bot you picked." | Two steps: "On \(host), let other devices connect: `hermes serve --host 0.0.0.0`" and "Or add this \(device)'s address to the backend's allowed origins. Bot Mode stops retrying until you Check Again." The roster stops its reconnect loop | Check Again, Copy Details | `chk.http`, `chk.identity` |
| `bot.close4513`, `bot.gatewayStarting` | §7.5 | | | | |
| `bot.routeBlocked` | The §5 rows `conn.localNetwork`, `conn.mobileData`, `conn.wifi` | | | Open Settings | `chk.path`, `chk.localNetwork` |
| `bot.access` | The §6 access rows; the grid offers Sign In… or Access too | | | Sign In…, Access… | `chk.access` |
| `bot.refreshSilent` | After the roster loaded: a quiet line in the Bots list and on All Bots ("Couldn't refresh your Bots · \(short cause)"); the roster stays | The row for the cause, in the card its Details open | That row's fix | Retry for what Bot Mode tries again by itself; otherwise the row's own fix, and Details (below) | The ladder |
| `bot.loadedHidden` | The same line, above the cached Bots | As `bot.refreshSilent` | As `bot.refreshSilent` | As `bot.refreshSilent` | The ladder |
| `bot.statusMode` | `ConnectionStatus` reads Bot Mode in every sidebar mode: "Connected · Bots offline" | | | | |
| `bot.composer` | §5.3 status words with the short cause. "\(gateway) is busy" only when the busy Mac is the reason: a sign-in that's needed, for Bot Mode or the access gateway, reads "Sign-in needed" (`Problem.waitsOnBusyMac`) | | | | |
| `bot.setupUnreachable` | The row for the cause, its own fix (never `hermes serve` for a Keychain or route cause) | | | | The ladder |
| `bot.featureRows` | "Needs Bot Mode: \(short cause)" with the cause's fix | | | | |
| `bot.probe` | The row for the cause, with the backend's host. Automatic + `auth_required` names the sign-ins the backend offers | | | | `chk.botSignIn` |
| `bot.noSession` | "\(host) signed in but didn't start a session" | | "Restart `hermes serve` on \(host), then try again." | Try Again, Copy Details | `chk.botSignIn` |

**The line above Bots already listed** (`BotRefreshLine`) has one button,
`Problem.botRefreshAction`. When only the person can fix the cause, it's that row's fix, since
reading the Bots again can't help: Edit Sign-In… (`bot.refused`, `bot.close4401`), Sign In…
(`bot.tokenWithheld`, `bot.signInMissing`, an access gateway's sign-in), Edit Backend…
(`bot.wrongServer`), Access…, Import… or Replace… (the other access rows), Open Settings
(`bot.routeBlocked`) and Check Again (`bot.close4403`). The words are then a button too, with
Details under them: they open the whole card in a sheet (Done, or Escape on the Mac), with why, what
Hermes checked, the steps, Copy Steps where the row has it, and Check Again
(`Problem.withCheckAgain`). A check that finds nothing wrong connects Bot Mode and closes the sheet.
Everything else keeps Retry and plain words; `bot.notHermes` too, since the address listed these
Bots before and is tried again. At the accessibility text sizes the button sits under the words.
Before, the button was Retry whatever the cause, so a sign-in only the person could give had no way
in from the Bots list.

### 7.3 Bots and the Bot chat

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `bots.gone` | `saveMeta` (`BotRoster.swift:2276-2278`) | The profile was removed | BotSheet label (`BotSheet.swift:203-206`, `:300`); roster alert "Something went wrong" (`BotRosterSections.swift:47-51`) | "That Bot no longer exists." | None | No | "\(name) was removed on \(gateway)" + Close; the list refreshes |
| `bots.tooOld` | `saveMeta` without `ui_meta_conflicts` (`:2293-2295`) | An old backend | Same | "This Hermes gateway is too old for the app. Run `hermes update`, then restart the gateway." | Words only | Says gateway for the backend | "Hermes on \(host) is too old to save a Bot's look" + "Run `hermes update`, then restart `hermes serve`." (`chk.version`) |
| `bots.conflict` | `saveMeta` conflicts (`:2297`) | Concurrent edits | Same | "Someone else changed this Bot at the same time. Try again." | None | No | Unchanged; the sheet reloads the other change first |
| `bots.saveFailed` | BotSheet save (`BotSheet.swift:280-304`) | create or update throws | Red label + VoiceOver announcement | `describe(error)` | None | As `bot.urlError` | The §7.2 row for the cause |
| `bots.halfMade` | `createBot` (`BotRoster.swift:2345-2377`) | The profile is made, then `saveMeta` fails | BotSheet error | The describe text | None | **Yes**: doesn't say the Bot exists, so saving again makes a "-2" copy | "\(name) was created, but its look wasn't saved" + Try Again saves the look on the same Bot |
| `bots.runtimeCheck` | `setup.runtime_check` `try?` (`:2372`) | The check errors | Nothing | (none) | None | **Yes** | Logged; the Bot's first chat shows its setup state if the check later fails |
| `bots.roleSilent` | `profiles.configure` result unchecked (`:2394-2399`) | The role change is refused | Nothing | (none) | None | **Yes** | "Hermes didn't save \(name)'s description" + Hermes's reason, Try Again |
| `bots.pinAlert` | `saveFlag` from the roster list (`BotRosterSections.swift:87-93`, `:187-194`) | Pin or Hide fails | Alert "Something went wrong" | describe text via `HermesError.botMode` | OK | Wrapped as status 0 | "Couldn't \(pin or hide) \(name)" + the cause's short line |
| `bots.pinSilent` | `BotActions` default `onError` (`ChatScreen.swift:784`; `BotChatViews.swift:587`) | Same, from the More menu or grid | Nothing; the pin flips back | (none) | None | **Yes** | As `bots.pinAlert` |
| `bots.chatLoad` | Bot chat load (`ConversationModel.swift:5179-5188`) | Fetching the Bot chat fails | `StateMessage` "Couldn't load this chat" (`ChatScreen.swift:492-498`) or `ErrorBanner` (`:583-584`, `:1102`) | "Couldn't load this chat" + describe text | Try Again | The recovery line (ErrorBanner shows the description only) | Headline + the cause's fix, from the roster's `Problem` |
| `bots.malformed` | `resolveBotChat` (`BotRoster.swift:2249`) | `session.list` is malformed | Same | "Hermes sent a response this app doesn't understand (session.list)." | Try Again | Shows the method | "Hermes sent something this app can't read" + "Update Hermes and this app." (`chk.version`); the method goes in details |
| `bots.sendFailed` | Bot chat send (`ConversationModel.swift:5598-5608`, `:2543`) | The turn or a command fails | Draft restored, `live.markFailed`, command `.failed(message)` | describe text, or raw `GatewayRPCError.message` | Send Again | Commands show raw text | The §8 send rows |
| `bots.needsYouFace` | `BotFace` (`BotFace.swift:164-165`, `:287-293`); `faceMood` (`BotRoster.swift:401-407`) | An approval or question waits, or the roster is signed out | Only Inbox rows wiggle; tiles and the header sleep | Header line `ActivityLine.waiting(need).text` | None | **Yes**: a sleeping face hides that the person is needed | Faces show needs-you wherever a Bot waits on the person; a signed-out roster shows the Sign In… line, not sleeping faces |
| `bots.rpc4009` | RPC 4009 | A Bot is still busy | Bot chat, checkpoints | "This Bot is still busy with its last message. Try again when it's done." | None | No | **Done.** Unchanged, used in group chats too |
| `bots.rpc4062`, `bots.rpc4064` | RPC 4062, 4064 | Name taken; Bot doesn't exist | BotSheet, Bot chat | "A Bot with that name already exists." / "That bot doesn't exist on this Hermes backend." | None | No | **Done.** Unchanged, used in group chats too |
| `bots.refusal` | RPC 4090 `SendRefusal` (`SendRefusal.swift:62-131`) | Hermes refuses a turn | Bot chat | `SendRefusal.line` texts | Retry for `.tryAgain` | No | **Done.** Unchanged, used in group chats too |
| `bots.retiring` | RPC 5035 | The backend is restarting | Bot chat | "Hermes is restarting. Reconnecting…" | Automatic | No | Unchanged |

### 7.4 Group chats and the Bot Screen

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `group.capabilities` | `groups.capabilities` `try?` (`GroupChats.swift:64-65`) | The call fails | Setup (`GatewaySetup.swift:575-605`) | "Group chats aren't running on \(gatewayName)." | Words only | **Yes**: a timeout reads as not running | "Couldn't check group chats on \(gateway)" + the cause; "aren't running" only when Hermes says so |
| `group.listSilent` | `groups.list` `try?` (`:70-74`) | The list fails | Nothing | (none) | None | **Yes** | A quiet line above the rooms with Retry |
| `group.isolation` | `dashboard.turn_isolation` true (`SetupNote`, `GroupScreens.swift:368`) | Turn isolation is on | Setup row, room note | "Bots can't reply in group chats while turn isolation is on: their turns wait forever." + "Turn off turn isolation?" | Turn Off Turn Isolation | No | Unchanged |
| `group.isolationOff` | `PUT /api/config` fails (`GroupScreens.swift:97-101`, `:822-829`, `:979-990`) | Turning it off fails | Alert "Couldn't Change It" | Raw `localizedDescription` | OK | Raw text | "Couldn't turn off turn isolation" + the §7.2 row for the cause |
| `group.tooFew` | Fewer than two Bots | Setup | Setup row | "A group chat needs two Bots." | None | No | Unchanged + New Bot… |
| `group.create` | `groups.create` (`GroupScreens.swift:832-843`; `GroupChats.swift:232-243`) | Create fails | New Group sheet | The refusal in plain words (§2.1), or the short cause (`Problem.changeCause`); "Hermes sent a response this app doesn't understand (groups.create)." | None | No | **Done.** The app's RPC copy and the §7.2 rows |
| `group.sendRefused` | `groups.send` (`GroupChats.swift:651-653`, `:679-685`) | Hermes refuses | Text back in the field + `TurnNote` (`GroupScreens.swift:168-170`) | The refusal in plain words (§2.1), or the short cause (`Problem.changeCause`) | None | No | **Done.** The refusal in plain words, with the app's RPC copy |
| `group.sendRetrying` | `groups.send` other errors (`:657-660`) | Network or timeout | "Sending…" / "Waiting for <Mac>…" | (docs) "Sending…", "Waiting for \(gateway)…" | Don't Send | The error, and it retries forever | After 30 s: "Still sending · \(short cause)" with Don't Send |
| `group.poll` | `groups.log` / `groups.state` (`:486-488`) | A read fails | `TurnNote` | The refusal in plain words (§2.1), or the short cause (`Problem.changeCause`) | None | No | **Done.** The roster's short cause |
| `group.turnFailed` | `turn.failed` event (`GroupRooms.swift:335-336`; `GroupScreens.swift:332-333`) | A member's turn fails | Timeline row | "\(name) couldn't reply · \(error)", where a missing error reads "The turn failed." (unlocalized) | None | Hermes's raw error | Unchanged headline; the error goes through `VisibleText` and its first line only, the rest in details |
| `group.retry` | Retry bar (`GroupScreens.swift`); `GroupChatModel.retry()` (`GroupChats.swift`) | A member's turn stopped | Room bar | "A Bot's turn didn't finish." + Retry | Retry | A failed retry was silent, then showed a bare code | **Done.** "Hermes didn't retry that turn" and the reason in words (`RoomAttempt.retryRefusal`, `Problem.notDone`) |
| `group.stopApprove` | `groups.stop` / `groups.approve` `try?` (`:686-708`) | Stop or approve fails | Nothing; `pendingApproval` is cleared | (none) | None | **Yes**: a failed approve looks answered | The approval card stays with "Hermes didn't get your answer · \(short cause)" and Try Again |
| `group.settings` | Rename or delete (`GroupScreens.swift:917-925`, `:941-950`) | Fails | Sheet error | The refusal in plain words (§2.1), or the short cause (`Problem.changeCause`) | None | No | **Done.** The §7.2 row for the cause |
| `screen.packages` | `BotScreenSetup` (`BotScreenSetup.swift:49-54`) | `installed: false` | Setup row, Screen tab | "\(gatewayName) needs TigerVNC and the Xfce core to give a Bot its own screen." + steps | Steps | No | Unchanged |
| `screen.notLinux`, `screen.stopped`, `screen.blocker` | `BotScreenSetup.swift:28-43` | Not Linux; not running; Hermes's blocker | Screen tab | As written there | Start Screen / steps | No | Unchanged |
| `screen.start` | `display.start` (`ScreenController.swift:96-101`) | Start refused | `startError` | Raw `localizedDescription` | Start Screen | Raw text | "The screen didn't start" + Hermes's reason or the §7.2 row |
| `screen.lease` | Lease acquire or release (`:113-145`) | Take Control or Hand Back fails | `leaseError` | Raw text | None | Raw text | "Couldn't take control" / "Couldn't hand back" + cause, Try Again |
| `screen.observe` | `display.observe` (`:154-178`) | The stream doesn't open | Phase `.closed` | "The gateway didn't open the screen." or raw text | None | Raw text | "The screen didn't open" + cause, Try Again |
| `screen.close` | Stream close codes (`:229-251`) | The WebSocket closes | Phase `.closed` | 4000 "Someone else took control of the screen." / 4001 "Hermes's screen stopped." / 4403 "The gateway doesn't allow viewing its screen from here." / other "The screen disconnected." | 4001: Start Screen | A second 4401 reads as "disconnected" | Unchanged; a second 4401 reads as `bot.refused` |
| `screen.statusSilent` | `display.status` `try?` (`:75`) | The status read fails | Nothing | (none) | None | **Yes** | The Screen tab shows "Couldn't check the screen · \(short cause)" with Check Again |

### 7.5 The gateway behind the backend (4513)

Hermes Agent 1.0's backend relays Bot Mode's chats to the gateway, and closes a socket with
4513 (`CLOSE_GATEWAY_UNAVAILABLE`, `hermes_cli/web_server_session_relay.py`) when the gateway
can't take it, with the reason `gateway_unavailable: <reason>`. The reason is
`gateway_<state>:<code>` (`gateway_inaccessible:runtime_exited`, `gateway_starting:not_ready`) or
a bare code (`ticket_unavailable`, `dial_failed`). `GatewaySocket` reads the close as
`.gatewayUnavailable(reason:)`, distinct from 4403 (origin, §7.2) and 4514 (lost), and
`GatewayUnavailable` (HermesKit, `Setup/SessionRelay.swift`) puts the reason in the app's words.
Setup's Chats on the gateway row says the same from `/api/status` ([setup.md](setup.md) §4.25).

| ID | When | Headline | Cause | Fix | Actions | Roster |
|---|---|---|---|---|---|---|
| `bot.close4513` | Any reason but a starting one (`power`) | "\(host)'s gateway isn't running" | "Bot Mode reached Hermes on \(host), but its gateway isn't running, so Bots can't answer. Nothing was sent." | "On \(host), start the gateway: `hermes gateway start`", then "Bot Mode connects again once it's running. Check Again to try now." | Check Again, Copy Steps, Copy Details | No reconnect loop: `/api/status` every 15 s, and a connect once `session_relay` isn't down, or it's down from a stall (`gateway_starting:deadline`, `dial_failed`, `dial_timeout`, `gateway_inaccessible:control_timeout`) and `gateway_running` is true (`BackendStatus.relayTakesSockets`): Hermes keeps a failed dial's verdict on `session_relay` until a socket gets through, so after a stall that passed only a dial clears it (`ticket_unavailable` is left out: it also covers lasting refusals); Check Again tries at once |
| `bot.gatewayStarting` | `gateway_starting:` with any code but `deadline` (`clock`) | "\(host)'s gateway is starting" | "Hermes answered, and its gateway is on its way up. Bot Mode connects as soon as it's running." Fallback "Chats you already have stay on this \(device)." | None: it retries by itself | Check Again | Reconnects as usual |

Status words (`StatusWords.botMode`): `bot.close4513` is "Not running" (tone `.down`) with the
headline as its line; `bot.gatewayStarting` is "Starting…" with the headline and an ellipsis.
The 4513 card's checks (`ProblemChecklist`) pass every step of the ladder, sign-in reads "Yes",
and a last row, Gateway, fails with the reason's words: "Stopped, couldn't restart"
(`runtime_exited`, `runtime_start_failed`), "Updating" (`update_paused`, `gateway_draining`),
"Too slow to start" (`gateway_starting:deadline`), "Different version" (`protocol_mismatch`),
"This Bot's profile is missing" (`profile_unknown`), "Refused Hermes" (`ticket_unavailable`,
`dial_refused`), otherwise "Not running". The starting card has no checks. Details read
`GatewaySocket.close 4513` with `gateway_unavailable: <reason>` on its own line.

The relay mock serves both: `--session-relay --relay-state unavailable|starting`, or `POST
/api/mock/relay` ([setup.md](setup.md) §5). `POST /api/mock/relay {"state": "unavailable", "stalled":
20, "close": true}` plays a stall: open sockets close with `gateway_starting:deadline` (a shortcut: real
Hermes passes the gateway's own close on a relayed socket), new ones are refused at once for 20 s
(Hermes takes 11 s to refuse each), status keeps the verdict with `gateway_running` true, and the first socket after the
stall gets through and sets the relay ready.

## 8. Chat and runs

Sending a message, the turn that answers it, Hermes refusing it, approvals and questions during
the turn, follow-ups, helpers, background processes, the chat list, models and slash commands.
`ConversationModel.swift` is shortened to CM. Three problems run through the whole family, and
fixing them once fixes most rows below:

- **Finished sentences wrapped as "doesn't understand"** (`chat.invalidWrap`). About fourteen
  places wrap a sentence the app wrote itself in `HermesError.invalidResponse`, so the person
  reads "Hermes sent a response this app doesn't understand (… isn't connected.)". The target is
  one `HermesError.message(String)` case (or `Problem` from §2.1) for the app's own sentences, as
  CM 7152-7156 already does with `.server(0, nil, …)`.
- **The fix never reaches the screen.** `ErrorBanner` and `StateMessage` show the description
  alone, so every `recoverySuggestion` is dead, and the banner has no Retry even for "Try again in
  a moment." The target renders every part from §2.1 on both.
- **Errors that aren't `HermesError` vanish.** `banner = error as? HermesError` (CM 992, 1374,
  4994) drops the rest. The target maps every error through the §5 and §7 rows.

### 8.1 Sends

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `chat.noKey` | `HermesError.missingAPIKey` (CM 4856-4884) | Send over the API server with no key saved | `ErrorBanner` | "No API key is saved for this gateway on this device." Recovery (not shown): "Add the key in Settings → Hermes Gateways." | None | The fix | **Done.** The §6 `key.missing` row; Add Key opens Edit Gateway; the draft stays |
| `chat.unauthorized` | `HermesError.unauthorized` | 401 or 403 from `/v1` | `ErrorBanner`; `TurnErrorRow` mid-turn | "Hermes rejected the API key. Check API_SERVER_KEY in the gateway's .env file." Recovery (not shown): "Profile URLs (/p/<name>) need that profile's own key." | Words only | 403 folded into 401 | **Done.** §6 `key.rejected` or `key.forbidden` by status |
| `chat.rateLimited` | `HermesError.rateLimited` | 429 | `ErrorBanner` / `TurnErrorRow` | "Hermes is busy with other runs. Try again in a moment." | None; no Retry on the banner | No | Unchanged words + Try Again; with a `Retry-After`, it counts down and sends |
| `chat.restarting` | `HermesError.gatewayRestarting` | 502 or 503 while the gateway restarts | Same | "Hermes is restarting. Try again in a moment." | None | No | "\(gateway) is restarting" + the draft sends when it's back (auto, one try) |
| `chat.tooLarge` | `HermesError.requestTooLarge` | 413 | `ErrorBanner` | "That message is too large for Hermes (10 MB limit). Try fewer or smaller images." | Words | No | **Done.** Unchanged, in `RefusedBanner`, with the draft and its attachments kept |
| `chat.server` | `HermesError.server` | Any other 5xx | `ErrorBanner` / `TurnErrorRow` | "Hermes ran into a problem." | None | **Yes**: status and Hermes's detail | **Done.** "Hermes ran into a problem (\(status))" + Hermes's first line through `VisibleText`; Try Again; Copy details carries the rest |
| `chat.invalidWrap` | `HermesError.invalidResponse` wrapping the app's own sentences: CM 1372, 2919, 3703, 3715, 3811, 4882, 5327, 6347, 6374; `BotWorkspace.swift:423`, `:1179`, `:1254`, `:1400`; `SidebarView.swift:601`; `TasksModel.swift:65` | Many | `ErrorBanner`, `StateMessage`, alerts, `ProviderKeySheet` | "Hermes sent a response this app doesn't understand (\(sentence))" | None | **Yes**: blames Hermes for the app's own sentence | **Done.** The sentence itself, as a headline with its fix (each site's row below); "doesn't understand" only for a reply that really fails to decode |
| `chat.undecodable` | `HermesError.invalidResponse` for a real decode failure | A reply the app can't read | Same | "Hermes sent a response this app doesn't understand (\(detail))." | None | Shows a method name | **Done.** "Hermes sent something this app can't read" + "Update Hermes and this app." (`chk.version`); the method and detail go in Copy details |
| `chat.tooOld` | `HermesError.unsupportedServer` | Gateway too old | `ErrorBanner` / Setup | "This Hermes gateway is too old for the app. Run `hermes update`, then restart the gateway." | Words | No | **Done.** §5 `conn.tooOld` |
| `chat.photoLimit` | `PromptSubmitContract.swift:27`; CM 5371-5376, 3305-3379 | More than 10 photos | `RefusedBanner` | "Hermes takes up to 10 photos per message. Remove some and send it again." | Words | No | Unchanged; the composer marks the photos past ten before sending |
| `chat.unconfirmed` | `runTurn` (CM 3906); `runGatewayTurn` (CM 5506-5611) | The send threw after the request may have landed | `TurnErrorRow` / footer | "Couldn't tell whether Hermes got this message. Reload to see." / "… It may still show up; if it doesn't, send it again." | Reload | **Yes**: the transport error | "Couldn't tell whether Hermes got this message" + the short cause (§5 row) + Reload; Send Again only after the reload shows it missing |
| `chat.stoppedEarly` | `runTurn` (CM 3902) | Stop before the first event | Footer | "Stopped before Hermes answered. It may still have this message: reload to see." | Reload | No | **Done.** Unchanged |
| `chat.sendOther` | `runTurn` other error (CM 3908) | Any other error at send | `TurnErrorRow` | The error's description | Try Again / Send Again | The recovery line | **Done.** The §5 or §6 row for the cause, every part shown |
| `chat.reattach` | `runGatewayTurn` (CM 5506-5611) | Re-attaching to a gateway chat fails mid-turn | Footer + `TurnErrorRow` | "Couldn't reconnect to this chat. Reload to see how it ended." | Reload | **Yes** | **Done.** Same + the short cause from the §7.2 row |
| `chat.sendWaiting` | `UserBubble.swift:376-386` | A message waits for the gateway to come back | Line under the bubble | "Waiting for \(gateway)…" (VoiceOver "Not sent yet, waiting for \(gateway)") | Sends when it's back | **Yes**: why it's waiting isn't said | After 2 minutes, adds the §5 short cause and Check Again |
| `chat.attach` | `attachForSend` (CM 5196-5207) | Four attach tries fail | `ErrorBanner` | "Hermes wouldn't open this chat just now. Try again in a moment." or "Not connected to the Hermes backend." | None | **Yes** | **Done.** "\(gateway) didn't open this chat" + the §7.2 row's cause; Try Again; the draft stays |
| `chat.createMalformed` | `session.create` returns no session (CM 5326-5327) | A malformed reply | `ErrorBanner` | "Hermes sent a response this app doesn't understand (session.create)." | None | Shows the method | **Done.** As `chat.undecodable` |
| `chat.notText` | CM 3811 | A file that isn't text, over the API server, without Bot Mode | `ErrorBanner` (wrapped) | "Hermes sent a response this app doesn't understand (“\(name)” isn't text. Turn on Bot Mode to send other files)" | Hidden in the wrapper | Blames Hermes | **Done.** `RefusedBanner`: "\(gateway) takes only text files without Bot Mode" + Set Up Bot Mode; the file stays in the draft (§10) |
| `chat.noBotModeKey` | CM 3701-3727 | Add Key… or Sign In… from a turn while the backend socket is down | `ProviderKeySheet` / banner (wrapped) | "Hermes sent a response this app doesn't understand (Bot Mode isn't connected…)" | None | Blames Hermes | **Done.** "Bot Mode isn't connected, so the key can't go to \(gateway) from here" + the §7.2 row for why, and the `hermes auth` step as the fallback |
| `chat.socket` | `GatewaySocket.swift:155-163` | Socket not open, handshake or call timeout | Banner / `TurnErrorRow` | "Not connected to the Hermes backend." / "The Hermes backend didn't answer. Check the address and that `hermes serve` is running." / "Hermes hasn't identified the running turn yet." / "Hermes didn't answer \(method) in time." | Partly | Shows a method name | **Done.** §7.2 `bot.notConnected`, `bot.handshake`, `bot.rpcTimeout`; the method goes in Copy details |
| `chat.rpcFallback` | `GatewaySocket.swift:102-115` | An RPC error the app has no copy for | Banner / command card | "Request failed" | None | **Yes** | **Done.** "Hermes refused this (\(code))" + Hermes's message through `VisibleText`, in words when it is only a name for code (§2.1); Copy details carries the name |

### 8.2 Runs, lost turns and providers

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `run.failed` | `LiveTurn.swift:201-214` | `run.failed` with no message | Failed footer (`AssistantTurnView.swift:362-370`) and `TurnErrorRow`, the same words twice | "Hermes couldn't finish this reply." | Try Again | **Yes**; unlocalized | **Done.** Localized; shown once, in the failure row under the turn (`ProblemRow`; the footer gives way to it), with Hermes's error as the reason, or "Hermes didn't say why". The reason is never a bare code ("unknown"): see the rule under this table |
| `run.truncated` | Same | The reply hit the length limit | Same | "The reply was cut short." | Try Again | Unlocalized | "The reply hit the model's length limit" + Continue (sends "continue") and Try Again |
| `run.restarted` | Same | The gateway restarted mid-reply | Same | "The gateway restarted before the reply finished." | Try Again | Unlocalized | "\(gateway) restarted before the reply finished" + Try Again |
| `run.streamClosed` | `streamChat` (CM 4197) | The stream dropped and the run isn't finished | Same | "The connection closed before Hermes finished." | Try Again | **Yes**: the transport error | Re-attach first (`last_seq`); only when that fails, the §5 row's short cause + Reload |
| `run.reconnecting` | CM 4149-4152 | Two or more stream failures | Chat header `connectionNote` | "Reconnecting…" | Automatic | No | Unchanged; after 30 s, "Reconnecting · \(short cause)" from the ladder |
| `run.eventsGone` | Events 404 (CM 4078-4080, 4139) | The run's events expired | `connectionNote` (`RunFollow.line`) | `RunFollow.line` | Automatic | Logged only | Unchanged |
| `run.signInWait` | `waitForSignIn` (CM 4107-4125) | An access gateway asks to sign in mid-run | Connection banner | §6 access copy | Sign In… | No | §6 `access.signInExpired`; the run resumes after sign-in |
| `run.heldNoReply` | `stopWaitingForReply` (CM 4219-4229) | A held turn has no stored reply after 3 minutes | Footer + `TurnErrorRow` | "Hermes hasn't answered this here yet. Reload to see whether it has." | Reload | No | **Done.** Unchanged |
| `run.lostUnreachable` | `TurnRecovery.swift:157` | No look could read the chat | Lost header (`AssistantTurnView.swift:645-682`) + `TurnErrorRow` | "Couldn't reach the gateway to see how this reply ended." | Reload | The reachability cause | Same + the short cause from the ladder; Reload |
| `run.lostGone` | `TurnRecovery.swift:158` | Hermes no longer has the reply | Same | "Hermes no longer has this reply." | Reload | No | **Done.** Same + "Send it again to get a new reply." with Send Again |
| `run.stopped` | `markStopped` (CM 1716-1722, 3902, 4190) | The run ended as stopped | Footer | "Stopped" | None | **Yes**: who or what stopped it | "Stopped by you", "Stopped on \(gateway)" or "Stopped: \(reason)" |
| `run.noProvider` | `ProviderProblem.notConfigured` | The gateway has no model provider | `TurnErrorRow` | "Hermes on \(gatewayName) has no model provider, so it can't answer." | Choose a Provider… | No | **Done.** Unchanged |
| `run.providerSignIn` | `ProviderProblem.signIn` | The provider's sign-in expired | `TurnErrorRow` | "\(name) needs you to sign in again: its sign-in expired or was revoked." | Sign In… | No | **Done.** Unchanged |
| `run.providerKey` | `ProviderProblem.key` | The provider refused the key | `TurnErrorRow` | "\(name) refused Hermes's key." + steps | Add Key… in Bot Mode only | Over the API server the provider is nil, so no Add Key… | **Done.** The provider's name from the run's model; Add Key… when Bot Mode is connected, otherwise the `hermes model` step |
| `run.keySheet` | `ProviderKeySheet.swift:161` | `model.save_key` fails | Inline row in the sheet | Raw `GatewayRPCError.message` or `localizedDescription` | None | Raw text | The §7.2 row for the cause; Hermes's refusal through `VisibleText` |
| `run.keySetup` | `SetupFlow.swift:228-241` | Saving a provider key during setup (`model.save_key`) fails | Setup step message | 4003 "\(provider) signs in on \(gateway): run hermes model there." / 4006 "\(gateway)'s keys are managed for it and can't be changed from here." / other codes "\(gateway) didn't take the key. Check it and try again." / transport: raw `localizedDescription` | Words | Other codes drop Hermes's message; transport is raw | Other codes add Hermes's message through `VisibleText`; transport uses the §7.2 short cause |
| `run.toolFailed` | `AssistantTurnView.swift:1088`, `:1330`, `:1369` | A terminal step exits non-zero | Step row | "Command failed" / "exit \(code)" | None | No | Unchanged; it is the command's result, not the app's error |
| `run.notDelivered` | `AssistantTurnView.swift:1554` | A message wasn't delivered | Row label | "Not delivered" | None | **Yes** | "Not delivered · \(short reason)" |
| `run.stopFailed` | CM 7006, 7012 | Stop is refused or can't reach the gateway | Receipt / banner | "\(gatewayName) didn't stop this. It's still running." / "Couldn't reach \(gatewayName) to stop this. It may still be running." | None | No | **Done.** Same + Stop Again |
| `run.apiStopSilent` | `stopRun` polling (CM 4905-4939) | Status polled 12 times with `try?`, gives up after 15 s | Nothing | (none) | None | **Yes** | After 15 s, "\(gateway) hasn't confirmed the stop" + Stop Again |
| `run.failedNote` | `Transcript.swift:1235` | A stored chat has a `failed_turn` note from Hermes | Notice row in the chat | Hermes's text, or "This turn failed" when it has none (unlocalized) | None | **Yes** when Hermes gave no text | Localized, "This turn failed on \(gateway)" + Try Again when it is the last turn |

**A failed turn's reason** (`message.complete` with `status: error`, `GatewayTurnDecoder.failureReason`):
Hermes's words first, in this order: its `error`; else the text it put in the reply's place, unless
`partial` says that text is the answer so far; else what its `error_surface` says (its own `message`,
or Hermes's title for its `code`, else for its `layer`, with the provider's `provider_label` in
brackets: "The model provider refused this request (content policy) (Anthropic)"); else a
`failure_reason` Hermes has words for. "unknown", from any of them, is never shown: with nothing else
the row says "Hermes didn't say why". The titles are Hermes's own (`tui_gateway/user_messages.py`
`_TURN_ERROR_CODE_COPY`, `_TURN_ERROR_LAYER_COPY`), so the app and Hermes Desktop say the same thing.
A surface with `retryable: false` (a safety or policy refusal, a refused key, no credit left) means
the same message fails the same way again: the row offers no Try Again, and nothing sends it again by
itself. An `auth` surface still shows the provider's fix instead (`ProviderProblem`, `run.providerKey`
and `run.providerSignIn` above, [setup.md](setup.md) §4.3). The mock's "safety" message shows it (#250).

### 8.3 Refusals and Up Next

Hermes's refusals reach `RefusedBanner`, titled "Hermes didn't take this message", with Try Again
when the refusal allows it. The texts in `SendRefusal.swift` and `UpNext.swift` are unlocalized,
and the Up Next notes have no final period; the target localizes them and ends each with one.
Every row keeps the draft.

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `refuse.gatewayChat` | Store `permission_denied` (`HermesError.swift:133-141`) | A gateway-owned chat sent over the API server | `RefusedBanner` | "This chat belongs to the gateway's own chats, so it can't take a message over the API server. Send it again when the connection to the gateway is back." | Words | No | Same + the §7.2 row for why Bot Mode is down; it sends by itself when Bot Mode is back |
| `refuse.queueFull` | Store `queue_full` | The chat's queue is full | `RefusedBanner` | "Hermes already has as many messages waiting in this chat as it takes. Send it again when some have run." | Try Again | No | Unchanged; it moves to Up Next and sends when one has run |
| `refuse.settling` | Store `admission_conflict` | Another message is settling | `RefusedBanner` | "Hermes is settling another message in this chat. Send it again in a moment." | Try Again | No | **Done.** Unchanged |
| `refuse.chatGone` | Store `not_found` | The chat was deleted on Hermes | `RefusedBanner` | "Hermes doesn't have this chat any more." | None | No | **Done.** Same + New Chat with This Message |
| `refuse.storageBusy` | Store `storage_unavailable`, a 503 with `Retry-After: 1` | Hermes's chat storage was busy or failed a write, taking a message, an approval or question answer, or Stop | `RefusedBanner`; elsewhere `chat.refused` with the same words, and an answer's banner as `approve.refused` (§8.4) | "Hermes couldn't save this chat just now" / "Try again in a moment." | Try Again | No | **Done.** A text send asks again by itself (`SendFailure.overHTTP`); the row shows where it can't, such as a message with photos. The words fit every request, not only a message: an answer still refused after its retries reads them too |
| `refuse.draining` | Store `runtime_draining`, a 503 with `Retry-After: 1` | Hermes's runtime is retiring for a restart, or serves a profile it parked, taking a message, an answer or Stop | Same | "Hermes isn't taking requests right now" / "It's usually restarting." / "Try again in a moment." | Try Again | No | **Done.** Same |
| `refuse.chatMoved` | Store `chain_moved`, a 503 with `Retry-After: 1` | The chat changed between Hermes looking it up and taking the message. Only a message gets it: Hermes raises it when it binds a chat to take one | Same | "This chat changed while Hermes was taking your message" / "Send it again." | Try Again | No | **Done.** Same |
| `refuse.waitsForChat` | `SendRefusal` | Another process is answering | Up Next note / `RefusedBanner` | "Another Hermes process is answering in this chat right now (another Bot's message, or a routine). Your message sends when it's done." | Waits | Unlocalized | **Done.** Localized |
| `refuse.settleOnGateway` | `SendRefusal` | Unconfirmed work on the gateway | `RefusedBanner`; Up Next "Not sent: only the gateway can settle this chat" | "The gateway has unfinished work in this chat it couldn't confirm. Open the chat where the gateway runs (Hermes Desktop, or hermes chat --resume) to settle it. Nothing was sent." | Words | Unlocalized | **Done.** Localized; the command in plain words, since the shared views show text as written |
| `refuse.ownerBusy` | `SendRefusal` | The gateway is running a turn | Up Next note | "The gateway is running a turn in this chat and can't queue a photo behind it. Your message sends, with its photo, when that turn ends." (and without a photo) | Waits | Unlocalized | **Done.** Localized |
| `refuse.ownerUnconfirmed` | `SendRefusal` | The gateway didn't confirm in time | `RefusedBanner`; "Maybe sent" badge (`FollowUpComposer.swift:305-307`) | "The gateway is running a turn in this chat and didn't confirm your message in time. It may already be queued there: check the chat before sending it again." | Words | Unlocalized | **Done.** Localized + Reload |
| `refuse.atLimit` | `SendRefusal` | The concurrency limit | Up Next note | "Hermes is running as many chats at once as it's set to allow (\(active) of \(limit)). Your message sends when one finishes." | Waits | Unlocalized | **Done.** Localized |
| `refuse.unknown` | `SendRefusal` fallback | A refusal the app doesn't know | `RefusedBanner` | "Hermes refused this message." | None | **Yes** | **Done.** Same + Hermes's message through `VisibleText`; Copy details |
| `refuse.upNextNotes` | `UpNext.swift:85-103` | An item was cleared, maybe sent or blocked | Up Next rows; "Maybe sent" / "Not sent" badges | "Stop cleared it from \(gateway)'s queue before it ran" / "\(gateway) cleared it from its queue before it ran" / "Hermes may already have this. Check the chat before you send it." / "Not sent: only the gateway can settle this chat" | Words | Unlocalized, no periods | **Done.** Localized, with periods |
| `refuse.sendsNext` | `SendsNextReason` (`UpNext.swift:152-162`; CM 3103-3141, 3227-3263) | A steer or redirect wasn't taken into the reply | Up Next note | "Hermes finished before reading it, so it sends next" / "Hermes was still starting the reply, so it sends next" / "Hermes is waiting for your approval, so it sends next" / "Hermes hasn't started this reply yet, so it sends next" / "Hermes couldn't take it into this reply, so it sends next" / "Couldn't reach \(gateway) in time, so it sends next" (`follow.asideUnavailable` has the last two) | Sends next | Unlocalized | **Done.** Localized, with periods |

### 8.4 Approvals and questions

Approval text goes through `VisibleText` (AGENTS.md, security rules). An answer the person gave
is shown as given only once Hermes has it. Until then the card shows "Sending…", and a failure
puts the card back with the reason.

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `approve.apiFailed` | `sendRunAnswer` (CM 4941-4999) | The answer fails after 240 s of retries, or with an error that won't pass | The card comes back + `ErrorBanner`; the receipt added at 4941-4970 stays | "Allowed once · …" receipt + the banner's description | The card | **Yes**: a receipt for an answer that didn't go; non-`HermesError` errors show no banner (4994) | **Done.** No receipt until Hermes has it; the card comes back with "Hermes didn't get your answer" + the short cause and Try Again |
| `approve.tooLate` | CM 4988 | The run stopped waiting first | Settled receipt | "Hermes stopped waiting before your answer got there · \(summary)" | None | No | Unchanged |
| `approve.elsewhere` | CM 4947 | Another device answered first | Receipt | "Not sent · already answered on another device" | n/a | No | Unchanged |
| `approve.queued` | CM 7143; `AnswerLedger` | Answering a gateway request while disconnected | Receipt / dock | "Your answer goes to \(gatewayName) when it's back" | Sends on attach | No period | **Done.** With a period; after 2 minutes still waiting, the line adds the short cause from the gateway's §5 row or Bot Mode's §7.2 row |
| `approve.noRoster` | CM 6347, 6374 | No gateway roster | `ErrorBanner` (wrapped) | "Hermes sent a response this app doesn't understand (\(gatewayName) isn't connected, so that didn't go. Answer again when it's back.)" | None | Blames Hermes | **Done.** "\(gateway) isn't connected, so that didn't go" as written; a question's answer waits as `approve.queued`, an approval stays on its card |
| `approve.noRun` | `respond(to:with:)` (CM, `ApprovalRequest.answeringRun`) | A `/v1/runs` approval whose run neither its event (`run_id`) nor the turn named | `ErrorBanner` | Nothing: the tap did nothing and the approval timed out (#248) | None | **Yes**: silent | **Done.** "Hermes didn't say which turn is waiting, so your answer didn't go" with "This request can't be answered from the app. Stop the reply, or update Hermes so the next one can be."; no receipt, and the card stays up. A gateway that isn't connected reads as `approve.noRoster` |
| `approve.blamedConnection` | `answerSessionPrompt` (CM 7152-7192; `RunPrompts.swift:433-441`) | Any error that isn't a `GatewayRPCError` | `ErrorBanner` | "\(gatewayName) isn't connected, so that didn't go. Answer again when it's back." | Words | **Yes**: a timeout is blamed on the connection | **Done.** The §7.2 row for the real cause, as `approve.apiFailed`; a socket that drops under it reads as `bot.closed` |
| `approve.refused` | `RunPrompts.swift:157-168`, `:433-441` | Hermes refused the answer | Banner / receipt | "This turn restarted on the gateway before your answer got there. Try again." / "Hermes couldn't take that answer. Try again." / "Hermes didn't take that answer from this device. Open the chat again and answer it there." | Words | Unlocalized | **Done.** Localized; Hermes's words through `VisibleText`, never red; Try Again where the words say so |
| `approve.connectionCard` | CM 6335-6380; `RequestCard.swift:852` | A connect request is answered | Card removed + "Connected · …" | "Connected · …" | n/a | **Yes**: shown when there is no runtime or `try? connection.respond` fails (6379) | **Done.** The card stays with "Hermes didn't get your answer · \(short cause)" and Try Again |
| `approve.yolo` | CM 6202-6205 | Allow-all is turned on from a card | Receipt | (receipt) | n/a | **Yes**: `config.set` uses `try?` | **Done.** The receipt only after `config.set` succeeds; otherwise "Allow-all didn't turn on · \(short cause)" |
| `approve.flagged` | `ApprovalCard.swift:183-206`; `RequestDock.swift:122` | Hermes's safety check flagged a command | `ApprovalCard`, dock | "\(asker)'s safety check flagged this" + "You can still run it once if you trust it." / dock "Flagged by Hermes's safety check. Open it to answer." | Run Once Anyway / Keep Blocked | No | Unchanged; answered on the card only |
| `approve.hiddenMarks` | `VisibleText` | A command holds invisible or reordering characters | Inline "⟨U+XXXX⟩" | (marks only) | None | **Yes**: no word on why | **Done.** A line under the command: "This command has hidden characters, shown as ⟨U+…⟩. Check it before you allow it." Allow is still offered only where the whole command shows |
| `approve.settledQuestion` | `SettledQuestion.swift:103`, `:121` | A question expired or wasn't sent | Settled card | "Not answered" / "Not sent" | None | **Yes** | **Done.** "Not answered · \(asker) stopped waiting" / "Not sent · \(short cause)" |

### 8.5 Follow-ups, helpers and background processes

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `follow.steerUnknown` | CM 3103-3141 | A steer hears no outcome | The item stays "waiting" | (waiting subtitle) | None | **Yes** | **Done.** After 30 s the note reads "No word from \(gateway) on this note"; Send Next needs a design first |
| `follow.holdSilent` | `holdForNextTurn` (CM 3305-3379) | The hold RPC fails (not the photo limit) | The item moves from the gateway's tray to the app's queue | (none) | None | **Yes** | **Done.** The Up Next note "Kept on this device: \(gateway) didn't take it." + the short cause |
| `follow.asideUnavailable` | CM 3410-3426, 3429-3451 | Ask Aside or Run in Background with no live chat | Queued with a note | "Ask Aside needs a live chat, so it sends next" / "Run in Background isn't available here, so it sends next" | Sends next | Unlocalized | **Done.** Already localized, with periods (`SendsNextReason`) |
| `follow.asideFailed` | Same | The RPC fails | `ErrorBanner` (`HermesError.botMode`) + the draft back | The description | None | The recovery line | **Done.** The §7.2 row, without Try Again (asking again is the retry); the draft stays |
| `follow.stopReceipt` | `UpNext.swift:232-240` | Stop also stopped helpers or declined an approval | Receipt | "Stop also stopped N helpers and declined the approval Hermes was waiting on." | n/a | No | Unchanged |
| `follow.goalClear` | `clearGoal` (CM) | Clearing the goal fails | The goal leaves the chat | (none) | None | **Yes** | **Done.** "\(gateway) still has this goal" + the short cause; a refusal is never red |
| `helper.failed` | `HelperViews.swift:54-64` | A helper timed out, stopped or failed | Helper row, team page | "Timed out after \(time)" / "Timed out" / "Stopped" / failure text or "Failed" | None | Only "Failed" with no text | **Done.** "Failed · \(Hermes's first line)" when there is one, hidden characters shown |
| `helper.stopAlert` | `HelperStore.swift:214-215`; `TeamViews.swift:217`, `:442` | Stop fails | Alert whose **title** is the raw error | `localizedDescription` / "It had already finished." | None | Raw text as a title | **Done.** Title "Couldn't stop helper \(number)", the §7.2 short cause as the message |
| `helper.steerMissed` | `HelperStore.swift:233`; `HelperViews.swift:649` | A `try?` steer fails, network included | `HelperMissedNoteCard` | "Helper \(number) finished before reading your note" + Send to Hermes | Send to Hermes | **Yes**: a network failure reads as "finished" | **Done.** "finished before reading" only when Hermes says so; otherwise "Your note didn't reach helper \(number) · \(short cause)" + Try Again |
| `helper.targetLapsed` | CM 2161-2166 | The helper the person picked finished before the note was sent | Receipt | "Not sent · helper \(number) finished. Send again to send it to Hermes" | Words | No | Unchanged, with a period |
| `process.failed` | `BackgroundProcess.swift:94-110`, `:255-259`; `ProcessViews.swift:155`, `:166`; `FinishedWork.swift:316-318`, `:363` | A process ended | Process step, chip | "Failed · exit N" / "Failed" / "Stopped · \(time)" / "Ended"; the chip "\(n) failed", spoken "1 background process failed" / "\(n) background processes failed"; the finished line "\(name) failed" or "Tests failed" + "exit N" | None | **Yes**: `completionReason` (lost, failed to start) is never shown | **Done.** The row: "Didn't start", "Lost when \(gateway) restarted", "Failed · exit N"; one failed process's chip: "\(name) · Didn't start" or "\(name) · Lost"; the finished line: "\(name) was lost when the gateway restarted" |
| `process.stopSilent` | `BackgroundProcess.swift:274`; CM 2655-2668 | A `try?` stop fails | "Stopping…" goes back | (none) | None | **Yes** | **Done.** "Didn't stop · \(short cause)" + Stop Again |

### 8.6 The chat list, models and commands

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `list.firstLoad` | `BotWorkspace.swift:1178-1185`, `:1203-1259`; `SidebarView.swift:540-558` | Connecting or the first fetch fails | Sidebar offline row | "Bots are offline" + reason, or "Check that hermes serve is running on \(host), then try again."; Retry / Sign In… / Access | Yes | Wrapped in `invalidResponse` (1179, 1254) | The §7.2 row for the cause |
| `list.refreshSilent` | Same | A refresh fails after the first success | Nothing; old rows stay | (none) | None | **Yes** | A quiet "Updated \(time) · \(short cause)" line at the list's foot |
| `list.change` | `SidebarView.swift:122-146`, `:597-602`; `BotWorkspace.swift:1415`, `:1505` | Rename, delete, archive or unarchive fails | Alert "Something went wrong" | The description; non-Hermes errors wrapped (601) | OK | Generic title | "Couldn't rename \(chat)" (delete, archive…) + the short cause; " It's back as it was." when undone |
| `list.titleBlamed` | `/title` (CM 2405-2475) | Any rename error from the command | Command card | "Send a message first, then rename the chat." | None | **Yes**: every error is blamed on an empty chat | **Done.** That line only for a chat Hermes hasn't saved; otherwise "Couldn't rename this chat" + the short cause and Try Again |
| `list.compact` | CM 5743-5759 | `/compact` on a Bot chat | Command card | "Bot Chats are one continuous conversation, so this one was compacted instead. \(headline)" | n/a | Failure path not shown | **Done.** Failure: "Couldn't compact this chat · \(short cause)" + Try Again |
| `list.contextFull` | `TurnExtras.swift:743-770` | The context is nearly full | Context notice | "This chat is N% full" + "Compacting keeps a summary and frees space." | Compact | No | Unchanged |
| `model.options` | `BotWorkspace.swift:1378-1391`; `ModelPicker.swift:165-172`, `:290-316` | The options read fails | Picker error row | Raw `localizedDescription` + Try Again | Try Again | Raw text | **Done.** The §7.2 row's short cause + Try Again |
| `model.needsKey` | `ModelPicker.swift:84-110` | A provider has no key | Picker row; footer on iPhone and iPad | "No key on \(bot)" + Add Key… with a connected roster; iPhone footer "Hermes on X has no key for these. Or add one there with `hermes model`." | Add Key… | The Mac has no header or explanation | **Done.** The same header and footer on the Mac |
| `model.empty` | Same | No other models | Picker | "Hermes didn't report any other models. Configure providers with `hermes model` on the gateway." | Words | No | Unchanged |
| `model.keyOffline` | `BotWorkspace.swift:1398-1406` | Saving a key with Bot Mode down | `ProviderKeySheet` | Wrapped in "doesn't understand" | None | Blames Hermes | **Done.** As `chat.noBotModeKey`; the sheet shows its headline and fix |
| `model.unknown` | `/model` (CM 2405-2475) | An unknown model name | Command card | "No model called “\(name)” on this gateway." | None | No | **Done.** Same + "Choose one in the model picker, or type /model and a name from it." |
| `model.reasoningSilent` | `/reasoning` | An invalid value | Nothing | (none) | None | **Yes** | **Done.** "“\(value)” isn't a reasoning level. Use \(levels)." |
| `model.switchSilent` | `applyRunSettings`, `confirmModel` (CM) | The model or reasoning `config.set` fails | Nothing; the chat records the new setting | (none) | None | **Yes** | **Done.** "Couldn't switch to \(setting), so the chat keeps what it had" + the short cause, never a method's name (§2.1); the old setting stays |
| `cmd.noBotMode` | CM 2405-2475 | A command on a gateway without Bot Mode | Command note | "/\(name) runs over Bot Mode. Link this gateway's Hermes backend to use commands." | Words | No | **Done.** Same + Set Up Bot Mode |
| `cmd.failed` | `executeOnGateway` (CM 2520-2543) | The command's RPC fails | Command card `.failed` | `GatewayRPCError.message` or the `botMode` description, else "" | None | Can show an empty failed card | **Done.** "/\(name) didn't run" + Hermes's message, in words when it is only a name for code (§2.1), or the §7.2 short cause; never empty |
| `cmd.completeSilent` | `completePath` (CM 2602-2610) | Path completion fails | Nothing | (none) | None | Silent `try?` | Stays quiet; logged (completion is a hint) |
| `search.content` | `ChatSearch.swift:160` | Full-text search fails | Results note | "Couldn't search what was said (\(localizedDescription)). Showing titles that match." | Falls back | Raw system text in the sentence | **Done.** "Couldn't search what was said, so these are titles that match" + the short cause |
| `search.botSilent` | `ChatSearch.swift:222` | One Bot's search fails | Nothing | (none) | None | **Yes** | **Done.** "\(bots) didn't answer, so its (their) chats aren't in these results" under the results |

## 9. Voice

Talk, Realtime, Listen, dictation, voice messages, transcription, voice settings and "Hey Hermes"
([connecting-and-voice.md](connecting-and-voice.md), [voice.md](voice.md)). Four problems cut
across the family:

- `AudioCoordinatorError` (`AudioCoordinator.swift:263-268`) isn't a `LocalizedError`, so a busy
  microphone reads "The operation couldn't be completed. (HermesKit.AudioCoordinatorError error
  0.)" in Talk, dictation and "Hey Hermes" at once. Giving it, `AudioGraphError`, `FileRefusal` and
  the `RFBClient` errors localized descriptions fixes the raw wording at its source.
- Talk turns every send failure into `.offline` (`TalkSession.swift:706-707`), so a rejected key,
  a refused message and a timeout all read "Can't reach \(bot)".
- `TalkPanel` (iPad landscape and Mac, `TalkView.swift:616-682`) drops three things the iPhone's
  `TalkBottom` shows: the notice line, the setup note and Type Instead.
- "Hey Hermes" sets a failed state that no view reads, so its failures show nowhere.

The target for all four: one localized description per error, the §5 and §7.2 row for any
connection cause, and the same notice, setup note and fallback in every Talk layout.

All four are fixed. The voice rows are built in `Problem+Voice.swift` and drawn by the shared
error views; rows marked Done show what the app says now.

### 9.1 Talk and calls

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `voice.noMicrophone` | `TalkSession`; `TalkView.swift:616-682` | Microphone permission is off | Talk notice, in every layout | "Microphone is off" + "\(speakerName) needs the microphone to hear you. Speech is turned into text on this device." | Open Settings, Type Instead | No | Done |
| `voice.offline` | `TalkSession.swift:706-707` | Any send failure | Talk notice | "Can't reach \(bot)" + the §5 cause for a connection cause, "Talk needs a connection to your gateway." when there's none; any other cause shows its own headline and cause (key rejected, Bot Mode sign-in, refused). Both keep "What you said is kept as a draft." | The cause's fix and Try Again | No | Done |
| `voice.audioBusy` | `AudioCoordinator.swift:263-268` | Another audio user holds the session, or the session fails to start | Talk "Talk stopped", dictation row, voice message alert | busy: "\(holder) is using the microphone" + "End it, then try again." sessionFailed: "The microphone didn't start" + "Try again; if it keeps failing, restart this \(device)." | Try Again | No | Done |
| `voice.audioGraph` | `AudioGraphError` | No input, the input is switching, or it still reports 0 Hz or no channels after the retries (voice.md §7) | Talk "Talk stopped" | "The microphone isn't available" + "It's switching to another device." (when it is) or "“\(microphone)” reports 0 Hz, 0 channels (hardware: 48000 Hz, 1 channel)." ("It reports…" without a name) + "Try again in a moment." Copy Details carries the formats and voice processing, never the microphone's name. | Try Again | No | Done |
| `voice.failed` | `SpeechInput.swift:422`; `HermesVoiceEngine.swift:203`, `:257`, `:301` | Speech input or the voice engine fails | Talk "Talk stopped" | "Talk stopped" + the cause in the app's words ("The audio on this \(device) stopped.", "Speech recognition on this \(device) stopped.", or the error's own description). A missing microphone's Copy Details are those of `voice.audioGraph`. | Try Again | No | Done |
| `voice.modelDownload` | `SpeechInput` | The speech model isn't on the device yet | Talk notice | "The speech model isn't available yet. Try again in a moment." / "Downloading speech model · N%" | Waits | No | Unchanged |
| `voice.language` | `SpeechInput.swift:169` | The language isn't supported | Nothing | (falls back to en-US) | None | **Yes**: `unsupportedLanguage` is dead code | Notice "Talk listens in English: \(language) isn't available on this \(device)." |
| `voice.onHold` | `TalkSession` | Other audio takes the session | Talk notice, Live Activity "On hold" | "The call carries on when the other audio ends." | Waits | Doesn't say which audio | Unchanged; names the app when iOS says |
| `voice.muted` | `TalkSession` | The person muted the call | Talk notice | "You're muted" | Unmute | No | Unchanged |
| `voice.toolError` | `RealtimeTalk` | A tool call to Hermes fails mid-call | Spoken | "Sorry, I could not reach Hermes for that request." | None | **Yes** | Spoken: "Hermes didn't answer that one." The §7.2 short cause in the transcript |
| `voice.approvalHint` | `TalkSession.swift:847-857`, `:955-962` | Biometry check before an approval | Talk hint | (approval hints) | n/a | **Yes**: `try? LAContext` turns a biometry error into a silent "no" | "Face ID didn't confirm it. Answer on the screen." |
| `voice.botModeWait` | `TalkSession.swift:485-489` | Talk waits for Bot Mode | Nothing for up to 5 s | (none) | None | **Yes** | "Waiting for Bot Mode" shimmer line, as `voice.pendingWaiting` |
| `voice.pendingWaiting` | `PendingCallCopy` | A call waits for Bot Mode | Pending call screen | "Waiting for Bot Mode" + "The call starts as soon as Bot Mode connects." + "Hermes stops waiting after a minute." | Waits | No | Unchanged |
| `voice.pendingTimedOut` | `PendingCallCopy` | Bot Mode didn't connect in a minute | Pending call screen | "Bot Mode isn’t connected" + "\(name) can’t take the call until Bot Mode connects." | Try Again | **Yes**: doesn't say why | The roster's §7.2 cause and its fix; Try Again |
| `voice.pendingSetup` | `PendingCallCopy` | No such Bot, Bot Mode not set up, no gateway | Pending call screen | (per case) | Set Up Bot Mode / Add Gateway | No | Unchanged |
| `voice.macNoCall` | Mac Talk window | The window opens with no call | Window | "No call" | None | n/a | Unchanged |
| `voice.liveActivity` | `TalkActivity.swift:103`; `TalkActivityWidget.swift:157` | Offline, no microphone or failed | Live Activity, Dynamic Island | "On hold" for all three | n/a | **Yes** | "Offline", "Microphone off", "Stopped"; "Needs you" for approvals stays |
| `voice.liveKeyRejected` | `Problem+Voice.swift` (`Problem.liveCall`), `VoiceLiveError.apiKeyRejected` | `POST /api/audio/voice-live/session` answers 502 `api_key_rejected` | Talk `liveNoticeKeyRejected` (falls back to Hermes Voice); Voice Settings & Setup engine row (Partly set up) | "\(engine.vendor) rejected the key" + Hermes's message + "Replace \(key) on the gateway, then call again."; Talk notice adds "Using Hermes Voice for this call." | Replace Key / Add Key…, Try Again | No | Done (tracks key per `(profile, engine)` in `LiveKeyRejectionStore` until repaired or explicitly rechecked) |
| `voice.liveNoKey` | `Problem+Voice.swift` (`Problem.liveCall`), `VoiceLiveError.missingCredential` | `POST /api/audio/voice-live/session` answers 503 (`MissingLiveCredential`) | Talk `liveNoticeUnavailable` (falls back to Hermes Voice); Voice Settings & Setup | "\(engine.title) isn't set up" + Hermes's message + "Give the gateway a key or sign-in for it, or choose another engine." | Add Key…, Check Again; Set Up Live Voice on Talk | No | Done |
| `voice.liveRefused` | `Problem+Voice.swift` (`Problem.liveCall`), `VoiceLiveError.refused` | `POST /api/audio/voice-live/session` answers 502 with Hermes's refusal sentence | Talk notice (falls back to Hermes Voice) | "\(engine.title) didn't start the call" + Hermes's message; Talk notice adds "Using Hermes Voice instead." | Try Again; Set Up Live Voice on Talk | No | Done (bare 502 without Hermes's sentence stays a proxy/busy error) |
| `voice.liveBadRequest` | `Problem+Voice.swift` (`Problem.liveCall`), `VoiceLiveError.badRequest` | `POST /api/audio/voice-live/session` answers 400 with Hermes's sentence | Talk notice (falls back to Hermes Voice) | "Hermes couldn't start the call" + Hermes's message + "Choose another engine, or update Hermes Agent on the gateway." | Try Again; Set Up Live Voice on Talk | No | Done |
| `voice.liveNoAnswer` | `Problem+Voice.swift` (`Problem.liveCall`), `VoiceLiveError.noAnswer` / `.hostNotAllowed` | Session answer omitted SDP/token or returned a socket host outside `VoiceLiveHosts` | Talk notice (falls back to Hermes Voice) | "\(engine.title) didn't answer" + "\(engine.title) didn't answer the call." or "\(engine.title) answered with an address that isn't its service." | Try Again; Set Up Live Voice on Talk | No | Done |
| `voice.liveEnded` | `Problem+Voice.swift` (`Problem.liveCallEnded`), `VoiceLiveCall.EndReason` | A live call ended by itself (`session_limit`, `closed`, `connection_lost`, or `microphone_lost` when the microphone didn't come back) | Chat `callSummaryEnded` card (every layout) | "The call ended" + reason ("The live voice call reached the service's 10-minute limit." / "The live voice session was closed by the service." / "The live voice session lost its connection." / "The microphone isn't available anymore.") | Call Again | No | Done |

### 9.2 Realtime and Listen

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `voice.realtimeFallback` | `TalkSession.swift` (`failureNotice`), `Problem+Voice.swift` (`Problem.liveFallback`); `VoiceLiveSession.swift` | A live voice engine can't start (502/503/400/no answer, or no microphone) and the call falls back to Hermes Voice | Dismissible `LiveNoticeBanner` in every Talk layout (iPhone, iPad panel, Mac window) | Hermes's cause + "Using Hermes Voice instead." (or "Using Hermes Voice for this call." for a rejected key). A missing microphone gives the `voice.audioGraph` cause, never "couldn’t connect" | Set Up Live Voice or Replace Key, none for a missing microphone; ✕ dismisses | No | Done (structured causes mapped in §9.1 `voice.live*`) |
| `voice.realtimeError` | `RealtimeTalk.swift`, `RealtimeSocketTalk.swift`, `GeminiLiveTalk.swift` | Live engine sends an error event | Logged; ends call via `voice.liveEnded` when fatal | Reason in `callSummaryEnded` when the session closes; logged otherwise | Call Again when ended | No | Done |
| `voice.realtimeLost` | `TalkSession.swift`; `VoiceLiveCall.EndReason` | Live engine connection drops mid-call (after Gemini's 4 reconnect attempts if applicable) | Chat `callSummaryEnded` card | "The live voice session lost its connection." with length and engine | Call Again | No | Done |
| `voice.realtimePrivacy` | `LiveVoiceStartNotice` (`VoiceLiveSocketProtocol.swift`) | First live call on each engine and actual credential (including auth or Auto fallback) | Talk notice pill or combined `LiveNoticeBanner` (marked seen only once rendered) | "\(engine.title): your voice goes to \(engine.vendor) with your \(source)." (or API key / Nous credits) | n/a | No | Done |
| `voice.ttsInvalid` | `GatewayAudio` | The gateway's speech answer can't be read | Folded into the fallback | "Invalid TTS response" | None | Unlocalized | "The gateway's voice sent audio this app can't play." |
| `voice.listenFallback` | `SpokenPlayer.swift:284` (`failureSentence`) | The gateway's voice fails and Listen uses the device voice | Setup only: "Replies are read in this \(device)'s voice: \(problem)." | "the gateway's voice didn't answer (\(message))" | None at the moment | **Yes**: nothing shows when it happens | A one-line note in the player: "Reading in this \(device)'s voice · \(short cause)" |
| `voice.listenSilent` | `SpokenPlayer.swift:284`, `:161`, `:320`; `ListenPlayer.swift:257` | The device-voice fallback also fails | Nothing | (none) | None | **Yes**: `catch {}` | "Couldn't read this reply aloud" + Try Again |

### 9.3 Dictation, voice messages and transcription

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `voice.dictationDenied` | `ComposerView` | Microphone is off when dictating | Alert | "Microphone is off for Hermes" + "\(settingsPath) Until then you can't dictate or send voice messages; you can keep typing." | Open Settings, OK | No | Unchanged |
| `voice.dictationBusy` | `ComposerView` | The microphone is held | Dictation row | "Dictation is off during a call" + "Talking is the input."; "Dictation is off while \(holder) uses the microphone" + "End it, then try again." | Try Again (not during a call) | No | Done |
| `voice.dictationFailed` | `ComposerView.swift:120`, `:168-169`, `:1430` | Other dictation errors | `DictationFailureRow` | "Dictation stopped" + the §9.1 cause, with the details of `voice.audioGraph` when the microphone was missing | Try Again | No | Done |
| `voice.messageBusy` | `VoiceRecorder` | Recording can't start because the microphone is held | Alert "Can't record a voice message" | "\(holder) is using the microphone." + "End it, then try again." | Try Again, OK | No | Done |
| `voice.messageStart` | `VoiceRecorder` | Recording fails to start | Alert "Couldn't start recording" | The §9.1 cause | Try Again, OK | No | Done |
| `voice.messageKeep` | `ComposerView.swift:999` | Keeping the recording fails | Alert | "Couldn't keep the voice message" + the cause ("This device is out of space.") + "The recording is still here. Try again." | Try Again, OK | No | Done |
| `voice.messageEncode` | `VoiceRecorder.swift:529-532` | Encoding the audio fails | A note in Review; recording pauses | "Couldn't save the recording. This device couldn't write the audio." What was recorded so far stays | Keep recording, Send | No | Done |
| `voice.messageLimit` | `VoiceRecorder` | A recording reaches 600 s | A note in Review; recording pauses | "Voice messages stop at 10 minutes. This one is ready to send." | Send | No | Done |
| `voice.messageNoWords` | `VoiceRecorder` | A chat that only takes words hears none | Composer note | "No words were heard in it, and this chat can only send words. Try again, or type." | Words | No | Unchanged |
| `voice.clipLoad` | `VoiceMessageViews.swift:118-127`, shown at `:261`, `:383`; `ClipPlayer.swift:217`, `:233` | A voice message's audio can't be fetched from the backend | Line under the clip | "Couldn't load this voice message" + the §7.2 short cause | Try Again | No | Done |
| `voice.clipPlay` | `ClipPlayer.swift:70-78` (logged as domain and code); `VoiceMessageViews.swift:134` | The audio session or player can't start the clip | Line under the clip | "Can't play this voice message" + "\(holder) is using the audio." or "The file is damaged, or in a format this device can't play." | Try Again | No | Done |
| `voice.transcribeFailed` | `GatewayTranscriber` | Transcription fails | Voice message bubble | "Couldn't transcribe it. \(reason)" (first sentence, 160 characters) | None | **Yes**: setup steps after the first sentence are cut | The whole reason; setup steps become a §14 `setup.*` link |
| `voice.transcribeTransport` | `GatewayTranscriber` | The transcription connection fails | Same | "The gateway didn't finish the words in time." / "The connection to the gateway dropped." / "The gateway closed the connection." / "The gateway didn't answer." | None | No | Unchanged; Try Again |
| `voice.transcribeLost` | `GatewayTranscriber.swift:285-291`, `:229` | Whole-turn transcription fails | Talk card | "Couldn't transcribe it" + the reason + "What you said is kept. Try again to send it."; nothing empty is sent | Try Again | No | Done |
| `voice.noTranscript` | Voice message | No transcript came back | Bubble | "No words were heard in it." / "No transcript." | n/a | No | Unchanged |

### 9.4 Voice settings and "Hey Hermes"

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `voice.settingNoBotMode` | `VoiceSetup.swift:127` | Changing a voice setting without Bot Mode | Alert, key sheet | "Bot Mode isn't connected, so the app can't change this setting" + "Set up Bot Mode for this gateway in Settings.", or the §7.2 cause when Bot Mode is set up and stopped | None | No | Done |
| `voice.settingRefused` | `VoiceSetup.swift:137`; `VoiceKeySheet` | The gateway didn't take a change or a key | Alert, key sheet | "The gateway didn't take the change" + Hermes's message, or the §7.2 short cause | Words | No | Done |
| `voice.settingOffline` | `VoiceSetup.swift:153` | A change while the gateway is down | Alert, key sheet | "Can't reach \(gateway). Nothing changed." | None | No | Done |
| `voice.voiceNoBotMode` | `VoiceSetup.swift:173` | Reading the gateway's voice without Bot Mode | Setup row | "Turn on Bot Mode for this gateway to see what voice it has." | Words | No | Same + Set Up Bot Mode |
| `voice.voiceOffline` | `VoiceSetup.swift:176` | The gateway is down | Setup row | "Can't reach the gateway. Talk and Listen use this \(device)'s voice until it's back." | Falls back | No | Unchanged; the §5 short cause |
| `voice.voiceUnknown` | `VoiceSetup.swift:223`, `:187-217` | Any read error | Setup row | A missing method (-32601): "This gateway didn't say what voice it has. It may need a newer Hermes Agent." Any other error: "Couldn't read the gateway's voice. \(short cause)" | Update steps (missing method only) | No | Done |
| `voice.botVoice` | `BotVoiceModel`, `VoicePreview` | Reading, saving or previewing a Bot's voice fails | Bot voice sheet | "Couldn't read the voice from the gateway." / "Couldn't save the voice. Check the gateway and try again." / "Couldn't play the preview." + the short cause, the provider's own words when it refused; a voice with no preview shows no button, and the footer says which voices preview | Words | No (voice-config and ElevenLabs voices are logged; previews fall back to the gateway) | Done |
| `voice.wakeUnknown` | `VoiceSetupRules` | Wake-word support can't be read | Setup row | A missing method: "The gateway didn't say whether it can listen for “Hey Hermes”. It may need a newer Hermes Agent." Any other error: "Couldn't read whether the gateway listens for “Hey Hermes”. \(short cause)" | None | No | Done |
| `voice.wakeFailed` | `HeyHermes.swift:153`, `:157`, `:183`, `:208`, `:221` | "Hey Hermes" fails to start | A line under the "Hey Hermes" switch; Settings → Setup row (limited) | "“Hey Hermes” isn't listening" + the cause ("The microphone is off for Hermes.", "The gateway didn't start listening.", the §9.1 cause) | Try Again; Check Again in Setup | No | Done |
| `voice.wakeBusy` | `HeyHermes` | The microphone is held | A line under the switch | "Paused while \(holder) uses the microphone" | n/a | No | Done |
| `voice.setupRules` | `VoiceSetupRules` | Talk, Listen, voice messages, transcription or wake not set up | Settings → Setup | Detailed per feature, with Add Key… / Turn On / steps | Yes | No | Unchanged; the reference for the rest of this section |

## 10. Files and media

Attachments, drag and drop, pictures and video from the gateway, saving and sharing, links, and
the Inspector's Files, Changes, Preview, Bot Screen and Terminal tabs ([chat.md](chat.md),
[inspector.md](inspector.md)). Three problems cut across the family:

- `FileRefusal` (`FileRefusal.swift:80-99`) is unlocalized and goes through `HermesError.botMode`
  into `.server(status: 0)` (`ConversationModel.swift:7520-7523`), so a refused file shows in the
  generic `ErrorBanner` and `restoreDraft` doesn't treat it as a refusal. The socket path
  (`SendFailure.overSocket`) maps the same refusal to `.refused`. Both paths should reach
  `RefusedBanner` with the draft kept.
- `MediaProblem.couldntLoad` reads "Can't reach Hermes" for a picture that downloaded but didn't
  decode, a 401 and a 500.
- Many failures show nothing at all: blocked links, a photo that didn't save, a Mac export, a
  subfolder that didn't list, a diff that didn't load (§15).

### 10.1 Attachments and drag and drop

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `file.refused` | `FileRefusal.swift:80-99`; CM 7520-7523, 4879-4883 | Hermes refuses a file | `ErrorBanner` (as `.server(0)`) | notSupported "This Hermes can't take files. Update Hermes on its computer to send “\(name)”." / tooLarge "“\(name)” is larger than Hermes takes. Files can be up to \(cap)." (or without the cap) / tooLargeForThisHermes "“\(name)” is larger than this Hermes takes. Files can be up to \(limit) until Hermes on its computer is updated." / diskFull "Hermes couldn't save “\(name)”: its computer is out of disk space." / noPermission "Hermes couldn't save “\(name)”: it isn't allowed to write to this chat's folder." / damaged "“\(name)” didn't reach Hermes whole. Send it again." / other "Hermes couldn't take “\(name)”: \(firstLine ?? "it gave no reason.")" | Words | Unlocalized; the wrong surface; the draft isn't kept | **Done.** Localized; shown in `RefusedBanner` on both send paths; the draft and the file stay |
| `file.pickFailed` | `ComposerView.swift:170` (`fileImporter`) | What was picked can't be opened | Alert "Can't Attach" (`ComposerView.swift:196`) | Title "Can't Attach"; "What you picked couldn't be opened. Try picking it again." | Words | **Yes** | Adds the cause: "It's in iCloud and didn't download" / "Hermes isn't allowed to read it" |
| `file.pictureLoad` | `ComposerView.swift:156`, `:178`, `:886`, `:901-905` | A picked photo fails to load or decode | Nothing; the photo isn't attached | (none) | None | **Yes**: `try?` | "“\(name)” couldn't be read, so it isn't attached." |
| `file.pickerCap` | `ComposerView.swift:150` | More than 4 photos picked | Picker | (picker stops at 4) | n/a | No | Unchanged; the composer says "Up to 4 pictures per message" when the picker hides more |
| `file.noPictures` | `ComposerView.swift:875` (paste, photos) | The chat can't send pictures | Alert "Can't Attach" (`ComposerView.swift:196`) | Title "Can't Attach"; "This chat can't send pictures. Turn on Bot Mode to send them." | Words | No | Same + Set Up Bot Mode |
| `file.notText` | `ComposerView.swift:910`, joined at `:918` | A non-text file in a chat that only sends text | Alert "Can't Attach" (`ComposerView.swift:196`), one line per file | Title "Can't Attach"; "“\(file.name)” isn't text, and this chat can only send text files and PDFs. Turn on Bot Mode to send any file." | Words | No | Same + Set Up Bot Mode |
| `file.tooLarge` | `FileAttachment.swift:51`; joined at `ComposerView.swift:915-918` | A file over the app's limit | Alert "Can't Attach" (`ComposerView.swift:196`), one line per file | Title "Can't Attach"; "“\(name)” is too large to send. Files can be up to 20 MB." | None | Hard-coded while the limit is `FileUpload.appLimit` | "Files can be up to \(FileUpload.appLimit)" |
| `file.unreadable` | `FileAttachment.swift:52`, `:95` (logged as domain and code); joined at `ComposerView.swift:915-918` | A file can't be read | Alert "Can't Attach" (`ComposerView.swift:196`), one line per file | Title "Can't Attach"; "“\(name)” couldn't be read." | None | **Yes** | Adds the cause when known |
| `file.notDownloaded` | `FileAttachment.swift:53`; joined at `ComposerView.swift:915-918` | An iCloud file didn't download | Alert "Can't Attach" (`ComposerView.swift:196`), one line per file | Title "Can't Attach"; "“\(name)” couldn't be downloaded. Check your connection and attach it again." | Words | No | Unchanged |
| `file.modelNoPictures` | `ComposerView.swift:1075` | The chat can't send pictures | Composer note | "This chat can't send pictures." | Set Up Bot Mode in the "Can't Attach" alert | No | **Done.** The note describes the chat, not the model: it follows the chat's `supportsImages`, which is what greys the buttons out, so it has its period and its fix is Set Up Bot Mode (Choose a Model… wouldn't help). Hermes does say whether the active model reads pictures (`GET /api/model/info`, `capabilities.supports_vision`), though its model list (`/api/model/options`) doesn't; a warning for a model that can't read pictures is separate work |
| `file.pdfAttach` | `ConversationModel.attach` (`pdf.attach`) | The gateway can't read a PDF's pages (no pdftoppm, over its 50 MB, or `attached: false`), so it goes as a file | Alert "Can't Attach" (`ComposerView.swift:196`) | "Couldn't read the pages in “\(name)”. It was sent as a file instead." | Words | No | **Done.** The PDF still goes, as an `@file:` reference; the alert says its pages weren't read |
| `file.dropRefused` | `ChatScreen.swift:259-264`; `AttachmentLoader` (`ComposerView.swift:1609-1610`) | A drop into a chat that can't take pictures, or of a non-image file, or a load that fails | Nothing | (none) | None | **Yes**: the drop is refused silently | The same "Can't Attach" alert as picking: `file.noPictures`, `file.notText`, `file.unreadable` |

Each target above has its builder in `Problem+Files.swift` (`Problem.attach…`, `modelNoPictures`,
`attachMessage` for the alert's lines, `fileReason` for the cause), tested in
`ProblemFilesTests`. **Done** for the alert and the drop: picking, pasting, the camera and a drop
on the chat all go through `ConversationModel.attachFiles` and `attachPicture` (`FileAttachment.swift`),
which collect `attachProblems`; the "Can't Attach" alert shows `attachMessage` (each refusal once)
and Set Up Bot Mode… when Bot Mode would take the file. A drop is never refused silently. The
greyed-out photo note says "This chat can't send pictures.", since it follows the chat, not the
model. `attachPDFText` is **Done**: a PDF whose pages the gateway can't read still goes as a file, and
the send adds the refusal to the same alert. `modelNoPictures` is done by ruling (the row above).

### 10.2 Pictures, video and links

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `media.inlineUnavailable` | `MarkdownView.swift:658`, `:676`, `:684` | An image in a reply fails | Placeholder | "Image unavailable" | None | **Yes**: Bot Mode missing, 404, 403 and decode look the same | The `MediaProblem` headline for the cause |
| `media.inlineBlocked` | `MarkdownView.swift:689` | A non-web scheme, or http on the internet | Placeholder | "Image" | None | **Yes** | "This image isn't on a web address, so it isn't loaded." |
| `media.consent` | `MarkdownView.swift:666` | A remote image waits for consent | Button | "Show Image from \(host)" | Button | n/a | Unchanged |
| `media.referenceNoBotMode` | `ReferenceContext.swift:272` | A gateway image without Bot Mode | Widget placeholders | "Turn on Bot Mode to load this image" | None | No | Same + Set Up Bot Mode |
| `media.referenceFailed` | `ReferenceContext.swift:274`, `:293` | Loading a gateway image fails | Same | "Couldn't load this image" | None | **Yes**: domain, code and status are only logged | The `MediaProblem` headline for the cause |
| `media.missingFromHistory` | `UserBubble` | Images missing from history | Bubble | "1 image" / "N images" | n/a | n/a | Unchanged |
| `media.needsBotMode` | `WidgetMediaViewing.swift:164-196`; `MediaViewerChrome.swift:355-435` | Opening a gateway file without Bot Mode | Media viewer | "Bot Mode isn't linked" + "Files Hermes keeps on the gateway open through Bot Mode. On the gateway's computer, run hermes serve, then link it in Edit Gateway." | Link Bot Mode, Check Again | No | Unchanged |
| `media.gone` | Same | 404 | Media viewer | "This picture is gone" (or video) + "\(fileName) isn't on the gateway anymore. Ask Hermes to send it again." | None | Partly: a missing route or profile also reads "gone" or `couldntLoad` | "gone" only when the file route answered; a missing route is `media.couldntLoad` with "This Hermes can't send files" |
| `media.tooBig` | Same | Over 50 MB | Media viewer | "This picture is too big to open" + "It's \(size), and the app opens pictures up to 50 MB. Ask Hermes for a smaller copy." | Words | Says "picture" for a video | "picture" or "video" as the file is |
| `media.notAllowed` | Same | 403 | Media viewer | "Hermes doesn't share this file" + "The gateway keeps files like this one private, so the app can't open it." | None | No | Unchanged |
| `media.couldntLoad` | Same; `FileMediaView.swift:225`, `:253` | Network failure, decode, 401, 5xx | Media viewer | "Couldn't load this picture" + "Can't reach \(host). Try again later." / "Can't reach Hermes at \(host)." / "Check that Hermes is reachable, then try again." | Try Again | **Yes**: decode, 401 and 500 read as network | Decode: "This file isn't a picture this app can show." 401: the §6 key row. 5xx: "The gateway failed to send it (\(status))." Network: the §5 row |
| `media.couldntPlay` | Same | A stream fails | Media viewer | "Couldn't play this video" + "Couldn't stream it from \(host). Try again later." / "The gateway stopped sending it. …" | Try Again | Partly | Adds the §5 short cause |
| `media.photoDenied` | `MediaViewerChrome.swift:264-275`, `:283-290` | Saving to Photos is denied | Alert | "Photos is off for Hermes" + "\(settingsPath(.photos)) Until then you can share the picture instead." | Open Settings, OK | No | Unchanged; §12 `perm.photos` |
| `media.photoFailed` | `MediaViewerChrome.swift:272`, `:327-329` | Photos refuses the save | Nothing | (none) | None | **Yes** | "Couldn't save to Photos" + the cause + Share instead |
| `media.exportFailed` | `MediaViewerChrome.swift:292-296` | The Mac export fails | Nothing | (none) | None | **Yes**: `{ _ in }` | Alert "Couldn't save \(fileName)" + the cause |
| `media.artifactSave` | `ArtifactViews.swift:321-333`, `:155-162` | Saving an artifact to the gateway fails | Inline text styled like success | describe(error), e.g. "This file is too big to open here." for a 413 | None | Reads like success; a 413 says "open" | Error styling; "This file is too big to save on \(gateway)." |
| `link.blocked` | `MarkdownView.swift:43-49`; `TurnExtras` 347, 396; `BoardParts` 264, 319; `MemoryEditViews` 371 | A link with a scheme other than web or mail | Nothing; the tap does nothing | (none) | None | **Yes** | A short note at the tap: "Hermes doesn't open \(scheme) links from chats." Never opens it |
| `link.browserCancelled` | `BrowserController.swift:731` | The in-app browser goes to a non-web scheme | Nothing | (none) | None | **Yes** | The same note in the browser |

Where these render now: the media viewer, the Inspector's picture and video files and the widget
pages show `Problem.media` (built from `MediaProblem` and the error) in a `ProblemCard`
(`MediaViewerChrome.swift` `MediaStateView`, `FileMediaView.swift`, `MediaPages.swift`,
`MediaStreamLoader.swift`); a reply's picture shows `Problem.inlinePicture` or `inlineBlocked` as
its short note (`MarkdownView.swift`, `ReferenceContext.swift`); a failed save to Photos or a Mac
export shows `photoSave` or `export` in an alert (`MediaViewerChrome.swift` `SaveProblemAlert`); a
refused link in a reply shows `linkBlocked` in an alert (`MarkdownView.swift`). Still to wire:
`linkBlocked` in `TurnExtras` 347, 396, `BoardParts` 264, 319 and `MemoryEditViews` 371;
`link.browserCancelled` in `BrowserController.swift:731`; Set Up Bot Mode on
`media.referenceNoBotMode` (`ReferenceContext.swift:272`).

### 10.3 The Inspector

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `insp.filesRoot` | `FileModels.swift:49-59`; `FileTabViews.swift:17-22` | Listing the root fails | Red footnote | `localizedDescription` | None | Raw text | "Couldn't list \(folder)" + the §7.2 short cause + Try Again |
| `insp.filesSubfolder` | `FileModels.swift:49-59` | Listing a subfolder fails | Nothing; the folder expands empty | (stored, never shown) | None | **Yes** | The same line under the folder |
| `insp.filesGit` | `FileModels.swift:62-66` | Reading git status fails | Nothing; letters missing | (none) | None | **Yes** | Stays quiet; logged (letters are a hint) |
| `insp.fileOpen` | `FileModels.swift:215-225`; `FileTabViews.swift:219-221` | Opening a file fails | `StateMessage` "Couldn't open this file" | "This file is too big to open here." (413) / "This file isn't text." (415) / Hermes's message / raw text | Try Again (useless for a 403) | Partly | 403: "Hermes keeps this file private." without Try Again; others unchanged |
| `insp.fileSave` | `FileTabViews.swift:161-168` | Saving a file fails | Red footnote | describe(error): a 413 says "too big to open here" | None | Wrong verb | Its own wording: "Couldn't save: …" |
| `insp.fileConflict` | `FileTabViews.swift:238-262` | The file changed on disk | Note | "Hermes changed this file" + "It changed on \(gatewayMachineName) since you opened it." | Reload, Keep Mine | No | Unchanged |
| `insp.changesLoad` | `ChangesModel.swift:114`; `ChangesTabView.swift:20-21`, `:97-104` | The status load fails | Red inline error | describe(error) | None | Partly | Adds Try Again and the §7.2 short cause |
| `insp.changesDiff` | `ChangesModel.swift:116-118`, `:127` | A diff or the GitHub state fails | Nothing; the diff is empty | (none) | None | **Yes** | "Couldn't load this diff" + Try Again |
| `insp.changesShip` | `ChangesModel.swift:142`, `:174`, `:232`; `ChangesTabView.swift:219-224` | Stage, draft, commit, push or a PR fails | Red footnote | describe(error) | None | Partly | "Couldn't \(verb)" + Hermes's message |
| `insp.changesNoRoster` | `ChangesModel.swift:152` | No roster | Nothing | (none) | None | **Yes** | The §7.2 roster cause |
| `insp.changesBlocker` | `ChangesModel.swift:212-218` | No GitHub CLI or not signed in | Footnote | "Install the GitHub CLI (gh) on \(machine) to create pull requests." / "Sign in to GitHub on \(machine)" | Words | No | Unchanged; the second gets a period |
| `insp.turnEdit` | `TurnChangesViews.swift:92-93`, `:342`, `:438-448`, `:478-482`, `:609` | An edit failed, a whole-file write, a diff too big | Change row, notes | "An edit failed and changed nothing." / per edit "Failed: \(failure)" or "Failed: it changed nothing." / counts "1 failed", "\(n) edits failed" / "These edits couldn't be combined, so each shows on its own, in order." / "A binary file. Its changes can't be shown here." / "Nothing changed: its edits failed." / "Hermes wrote the whole file. …" / "This change is too big to show here (\(bytes)). Open the file to see it." | Words | No | Unchanged |
| `insp.referenceUnreadable` | `ReferencePreview.swift:226-228` | A file pill's preview can't be read | Preview card | "Hermes couldn't read this file on \(gateway)." | None | **Yes** | Adds the cause (not found, not allowed, the §5 short cause) |
| `insp.browserScreenshot` | `BrowserController.swift:595-602` | The in-app browser can't take a screenshot Hermes asked for | Hermes's tool result; the person sees it only if Hermes repeats it | "Couldn't take a screenshot." (unlocalized, to Hermes) | None | No | Unchanged: it's Hermes's to explain |
| `insp.browserCommand` | `BrowserController.swift:536`; `WebSteps.swift:81-88` | Hermes asks this app's browser for a command it lacks, or the command times out, isn't connected, is stopped or is rejected | Hermes's tool result; the step row says it for a person | "This app's browser can't do \(action)." (unlocalized, to Hermes) / "This app's browser didn't answer in 30 seconds." / "This app's browser wasn't connected, so Hermes couldn't use it." / "Stopped before it finished." / "This app's browser couldn't do it." | None | No | Unchanged; the unsupported command adds "Update the Hermes app" when Hermes is newer than the app |
| `insp.browserControl` | `BrowserTabView.swift:108-120`, `:208-224` | This app's browser isn't Hermes's right now, or Hermes refused it | Browser tab note | "Not Hermes's browser right now" + when it is used / "Hermes can't use this app's browser" + per refusal: "In this app is off on \(gateway). Turn it on in Settings → Browser." / "This needs a newer Hermes Agent on \(gateway)…" / "\(gateway)'s API server has no key… Set API_SERVER_KEY there." / "\(gateway) didn't accept this app's key. Check it in Edit Gateway." / "Hermes doesn't know this chat yet…" / "Bot Mode on \(gateway) signs in automatically… Sign in to Bot Mode with a password or a session token in Edit Gateway." / "Hermes said: \(message)" | Words | No | Adds buttons: Open Settings → Browser, Edit Gateway, Update |
| `insp.previewBadAddress` | `PreviewController.swift:152` | A bad address | Preview | "This address can't be opened." | None | No | Unchanged |
| `insp.previewFailed` | `PreviewController.swift:390-401`; `PreviewTabView.swift:34-36` | Other load errors | `StateMessage` "This page didn't load" | Raw `localizedDescription` | Try Again | Raw Apple wording | The §5 row's short cause for a URLError; the status for an HTTP error |
| `insp.previewUnreachable` | Same; `PreviewTabView.swift:278-306` | Localhost connect, timeout, lost connection, unknown host, offline | Unreachable card | "\(displayURL) is on \(host)" + "\(device) can reach \(host) over your tailnet, but the dev server only listens on the machine itself." | Ask Hermes to Share It on the Tailnet, Show a Screenshot Instead, Try Again | **Yes**: unknown host, offline and timeout all read "listens only on the machine" | That copy only for a refused connection; unknown host is `conn.dns`, offline and timeout the §5 rows |
| `insp.previewConsent` | `PreviewTabView.swift:29-33` | A page on the local network | Consent | "Open a page on your network?" + … | "Open \(host)" | n/a | Unchanged |
| `insp.previewRestart` | `InspectorModel.swift:876-878` | Restarting the preview fails | Falls back to a message to Hermes | (none) | None | **Yes** | "Couldn't restart the preview, so Hermes was asked to" |
| `insp.screenStart` | `ScreenController.swift:99`; `InspectorTabs.swift:441-445` | Starting the Bot Screen fails | Setup message | `localizedDescription` | Check, Start Screen | Raw text | "The screen didn't start" + Hermes's message |
| `insp.screenLease` | `ScreenController.swift:126`, `:142`; `InspectorTabs.swift:564-566` | Taking or handing back control fails | One-line caption | `localizedDescription` | None | Raw, truncated | "Couldn't take control" / "Couldn't hand it back" + the short cause |
| `insp.screenClosed` | `ScreenController.swift:164`, `:177` | The socket is refused or closes | Placeholder | "The gateway didn't open the screen." / `localizedDescription` | Reconnect | **Yes** for the refusal | The status Hermes gave, or the §5 short cause |
| `insp.screenCloseCode` | Same | Close 4000, 4001, 4403, other | Placeholder | "Someone else took control of the screen." / "Hermes's screen stopped." / "The gateway doesn't allow viewing its screen from here." / "The screen disconnected." | Reconnect | No | No Reconnect for 4403; it says where to allow it |
| `insp.screenProtocol` | `RFBClient` 69, 128, 150, 157 | Protocol failures | Placeholder | "The screen asks for a password this app doesn't send." / … | Reconnect | Unlocalized | Localized |
| `insp.screenSilent` | `ScreenController.swift:74-78` | A status read fails, or there's no roster | Nothing | (none) | None | **Yes** | The §7.2 roster cause in the setup message |
| `insp.screenSetup` | `BotScreenSetup.swift:29`, `:41-43`, `:54` | Not Linux, not running, missing packages | Setup | (per case) | Start Screen / steps | No | Unchanged |
| `insp.processStop` | CM 2656-2668; `BackgroundProcess.swift:274-277` | Stopping a process fails | The row goes back to Running | (none) | None | **Yes** | As §8.5 `process.stopSilent` |

Where these render now: every row with a target above builds its `Problem` in the model
(`FileModels.swift` `folderList`, `fileOpen`, `fileSave`; `ChangesModel.swift` `changesLoad`,
`changesDiff`, `changesShip`; `PreviewController.swift` `previewBadAddress`, `previewLoad`;
`InspectorModel.swift` `previewRestart`; `ScreenController.swift` `screenStart`, `screenLease`,
`screenClosed`, `screenCloseCode`) and shows it through `HeldProblemCard`, a `ProblemCard` that
keeps the Problem the person saw (`FileTabViews.swift`, `ChangesTabView.swift`,
`PreviewTabView.swift`, `InspectorTabs.swift`, `ArtifactViews.swift`). `RFBClient`'s reasons are
localized. A failed screen status is logged, and the connect that follows says why.
`insp.referenceUnreadable` and `insp.processStop` are unchanged.

## 11. Plugins

The app's own plugins, the Plugin hub's catalog, connected apps and accounts, MCP servers, plugins
in Apps & Tools, and built-in toolsets ([plugins.md](plugins.md), [connections.md](connections.md)).
Five problems cut across the family:

- "Not connected" is thrown as `HermesError.invalidResponse("\(gateway) isn't connected.")`, so
  people read "Hermes sent a response this app doesn't understand (… isn't connected.)." It should
  be `HermesError.botModeOff` and show the §7.2 short cause with Set Up Bot Mode.
- `plugins.manage` answers with `ok: false` are ignored for install, toggle, remove and settings,
  because `ok` defaults to true when it's missing. Only update shows `result.error`.
- List errors (apps, servers, plugins, toolsets) show only when the list is empty. Over a stale list
  the failure is invisible, and the list looks current.
- In Apps & Tools a plain message becomes the alert title, with no body and only OK. Raw
  `localizedDescription` text lands there for most transport errors.
- Install failures are sorted by matching Hermes's words. Socket drops and timeouts fall to
  `.other`, "Hermes didn't install it.", which blames Hermes for a connection problem.

### 11.1 The app's plugins and the catalog

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `plugin.unreachable` | `PluginInstallFailure.swift:40-53`, matched at 62-101 | The gateway can't download from GitHub | `FailureCard` under "Couldn't install on \(gateway)" (`AppPluginReviewView.swift:344-452`); `PluginsAskView.swift:313-449`; `CatalogPluginReviewView.swift:142`, `:392`; `PluginProfilesView.swift:49-59` (words only) | "\(gateway) couldn't download it from GitHub. Check that it's online, then try again." + raw detail | Try Again; Terminal steps | No, but matched by string | **Done.** On the shared card (`PluginProblemCard`) with Check Again and Copy details; the matched words are the cause. Still to do: Same, plus the check: "\(gateway) answered, but it couldn't reach github.com." Copy details |
| `plugin.revisionGone` | as above | The pinned commit is gone | as above | "This version of the plugin is no longer on GitHub. Update the app or Hermes to get the current one." | Try Again; Terminal | No | **Partly done** on the shared card. Check for Updates: **Done.** On the Mac the card offers Check for Updates… (the app's own update check) before Try Again, in builds that update themselves; iOS keeps Try Again, and the words say to update the app. Unchanged + Check for Updates (Mac) or the App Store link (iOS) |
| `plugin.pulled` | as above, fallback at 77 | Pulled from the catalog | as above | "This plugin was pulled from the catalog: \(why)" ("no reason given") | Same | No | **Done.** On the shared card. Unchanged |
| `plugin.platform` | as above | The gateway's OS isn't supported | as above | "It runs on \(supported), not on \(gateway)." | Same | No | **Done.** On the shared card. Unchanged, without Try Again |
| `plugin.hermesVersion` | as above | Hermes is too old | as above | "It needs Hermes \(spec) on \(gateway). Update Hermes there, then try again." | Same | No | **Done.** The shared card offers Update, which updates Hermes through Bot Mode as Setup does and shows its progress on the card. Adds Update Hermes where Bot Mode can (§14 `setup.hermesTooOld`) |
| `plugin.missingApp` | as above | A host app is missing | as above | "It needs \(app) on \(gateway)." | Same | No | **Done** on the shared card with Check Again. Adds how to install it and Check Again |
| `plugin.dependencies` | as above | Python packages are missing or clash | as above | "It needs Python packages Hermes didn't install." / "Its Python packages clash with the ones Hermes uses, so Hermes left it off." | Same | No | **Done.** On the shared card; the pip output is in Copy details. Unchanged + Copy details with the pip output |
| `plugin.securityScan` | as above | Hermes's scan blocked it | as above | "Hermes's security scan stopped it." | Same | No | **Done** on the shared card. Adds the scan's finding when Hermes sends one; no Try Again |
| `plugin.installOther` | as above; `AppPluginsModel.swift:232`, `:240` | Anything unmatched: `ok: false` with no words, a thrown error, a socket drop, a timeout | as above | "Hermes didn't install it." + raw detail | Same | **Yes**: a connection failure reads as Hermes refusing | **Done.** `PluginFailure` sorts a refusal (`refused`), an `ok` that is missing (`unconfirmed`), a lost connection (`lostTouch`) and an unread profile (`unread`); only a refusal reads "Hermes didn't install it". Transport errors become the §5 row ("Lost touch with \(gateway) while installing; nothing changed") with its checks; only a real refusal keeps "Hermes didn't install it." |
| `plugin.updateFailed` | `AppPluginsModel.swift:282`, `:284` | An update is refused or throws | Review page, profiles page | "Hermes didn't change it." / raw text | Same | **Yes**: raw | **Done.** As `plugin.installOther`, verb "update". As `plugin.installOther`, with "update" |
| `plugin.gapFailed` | `AppPlugins.swift:189-207`; `AppPluginStatus.of` 342-358; `SetupCenter.swift:311-312` | The `plugins` survey of a profile can't be read | Status line `.failed(raw)` (`AppPluginsModel.swift:350-362`); Profiles page shows it as "Hermes didn't install it."; Setup shows Ready | raw text | None | **Yes**: a read error looks like an install error, or like Ready | **Done.** The Profiles page shows "Couldn't check plugins in \(profile)" with the cause and Check Again, never "not installed"; Setup reads Partly set up with "Couldn't check plugins in \(profile)" (`SetupCenter.pluginGap`; `AppPluginStatus.of` says it for a refused read too, never Hermes's raw words), never Ready. "Couldn't check plugins in \(profile)" with the §7.2 short cause and Check Again; Setup shows Partly set up, never Ready |
| `plugin.status` | `AppPluginsModel.swift:350-362` | Status lines | Settings and Setup rows | "Needs Bot Mode", "Offline", "Checking…", "Missing in X", "Needs an update in X", "Turned off in X", "Restart the gateway to finish" | Per card | No | **Partly done.** A check that has no answer after 20 s reads "Couldn't check the app's plugins" with the §7.2 short cause, or "\(gateway) didn't answer in 20 seconds.", on the Plugin hub's row. Setup's row: **Done.** A failed check reads Partly set up with its cause, never Ready. Unchanged; "Checking…" gives up after 20 s with the §7.2 short cause |
| `plugin.needsBotMode` | `PluginProfilesView.swift:23`; `PluginHubModel.swift:188` | No Bot Mode roster | Page; hub row | "The app installs and checks its plugins through Bot Mode. Link Bot Mode for \(gateway) first." / "Needs Bot Mode" | Link Bot Mode (page only) | No | **Partly done.** The Profiles page shows "\(gateway) isn't connected" (`plugin.notConnected`) with Set Up Bot Mode and Check Again; the hub shows the same card with Set Up Bot Mode. The hub row gets the same Set Up Bot Mode |
| `plugin.restartFailed` | `AppPluginsModel.swift:295-309`; `AppPluginReviewView.swift:308-337` | Restarting the gateway throws | `RestartNote` | "Couldn't restart: \(error)" | Restart Gateway | **Yes**: raw | **Done.** `RestartNote` shows it on the shared card; the page's bar restarts again. "Couldn't restart \(gateway)" + the §7.2 short cause + `hermes gateway restart` to run there |
| `plugin.terminalSteps` | `AppPluginReviewView.swift:344-418`; `PluginsAskView.swift:348` | Install failed, or Terminal is offered | Sheet | "Set it up in Terminal on \(gateway)" … "Nothing was changed on \(gateway)." / "Couldn't Set Up \(gateway)" / "Not Set Up Everywhere" | Try Again; the commands | Only the first failure shows | **Done.** The page lists every profile that failed, each on its own card with its cause, and Try Again on its bar; catalog installs too. Lists every profile that failed, each with its own cause |
| `plugin.consent` | `AppPluginConsentCard.swift`; `PluginViews.swift:60-72` | An update asks for more access | Card | "This update asks for more access" / "\(title) v\(version) can also:" / "It stays at v\(current ?? "") until you allow it…" | Allow and Update | Can read "v" with no version | **Done.** Leaves the version out when unknown: "It stays at the version it has until you allow it." |
| `plugin.socketWait` | `AppPluginsModel.swift:385` | Bot Mode doesn't connect | Install error | `GatewaySocket.Failure.notConnected` text after 180 s | Try Again | No, but 180 s with no feedback | **Done** for the app's own plugins: from 10 s the install bar reads "Waiting for Bot Mode on \(gateway)…", and from 30 s adds the §7.2 short cause. Catalog installs too. A line after 10 s, "Waiting for Bot Mode on \(gateway)…", and the §7.2 short cause at 30 s |
| `plugin.catalogUnread` | `PluginHubModel.swift:66-67`; `PluginCatalogViews.swift:105-107` | The catalog feed fails or isn't 200 | Catalog footer | "The catalog couldn't be read just now. Check Again later; links to a plugin still open its install." | Words; no button | **Yes**: the HTTP status is folded into `.badServerResponse` | **Done.** The footer says why (offline, the address didn't resolve, no answer in time, "The catalog answered \(status).", or an answer it can't read) and has Check Again, which fetches even within the minute. Adds a Check Again button and the cause: offline, DNS, or "the catalog answered \(status)" |
| `plugin.notInCatalog` | `CatalogPluginReviewView.swift:37-39`, `:256-257`; `AppsAndToolsView.swift:158`; `MacAppsAndToolsPane.swift:110` | A name isn't in the catalog, or the catalog is unread | Unavailable view; capability line | "Not in the Catalog" / "\(name) isn't in Hermes's catalog as this device last read it." / "What it can do isn't listed here…" | None | No | **Partly done.** A link Apps & Tools can't find says "\(name) isn't in the Hermes catalog" with Check Again; so does the review page. A lookup that didn't answer says "Couldn't look up \(name)" with the cause and Check Again (`plugin.lookupFailed`), never "isn't in the catalog". Adds Check Again when the catalog is older than a day |
| `plugin.notConnectedWrap` | `PluginHubModel.swift:295`; `AppsAndToolsModel.swift:350`; `BuiltInViews.swift:237`, `:261` | No backend client for the profile | `FailureCard`; `ToolsetKeySheet` | "Hermes sent a response this app doesn't understand (\(gateway) isn't connected.)." then "Hermes didn't install it." | Try Again | **Yes**: garbled | **Done.** `PluginFailure.notConnected` is thrown as its own sentence, never wrapped; the page shows `plugin.notConnected` with Set Up Bot Mode and Check Again. `HermesError.botModeOff`: "\(gateway) isn't connected" with the §7.2 short cause and Set Up Bot Mode or Check Again |
| `plugin.catalogRefused` | `PluginHubModel.swift:300`, `:303`; `CatalogPluginReviewView.swift:157`, `:390-392` | Catalog install refused, throws, or fails in some profiles | `FailureCard`; Done page cards | `result.error ?? "Hermes didn't install it."` (sorted as above) / raw / "Couldn't install in \(profile)" | Try Again; Terminal | Partly | **Done.** As `plugin.installOther`; each failed profile's card says why. As `plugin.installOther`; each failed profile shows its cause |
| `plugin.appAbsent` | `CatalogPluginReviewView.swift:245-249` | A required app isn't running | Capability line | "Uses \(title) on \(gateway). It isn't running now" / "Needs \(title) on \(gateway)" | None | No | **Done.** The capability lines keep their words, with Check Again below them, which asks \(gateway) again. Unchanged + Check Again |

### 11.2 Connected apps, accounts and MCP servers

The `ConnectorErrorReason` lines (`ConnectorModels.swift:337-361`) are good and stay. What changes
is where they land: as an alert body under a title that names the change, never as the title.

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `conn.appReason` | `ConnectorModels.swift:337-361`; `AppsAndToolsModel.swift:268`, `:411`, `:515`; `AppsAndToolsView.swift:333-354` | Hermes refuses with a known reason (invalid request, another device owns the chat, wrong runtime, service down, rate limit, scope, org, policy conflict, alias taken…) | Alert title with no body; `appsError` only when the list is empty | The reason's line, for example "The app service didn't answer. Try again." | OK; words for some | No, but the wrong place | **Done.** The alert's title names the change and the reason's line is its body, with Try Again where the line asks for it (`Problem.appsStep`). Title names the change ("Couldn't connect \(app)"), the line is the body; Try Again where the line says to |
| `conn.appUnknown` | `ConnectorModels.swift:365-368` | A reason the app doesn't know | as above | `errorDescription ?? localizedDescription` | OK | **Yes**: raw | **Done.** Hermes's first line is the body under the change's title; the reason code is in Copy details. "Hermes didn't connect \(app)" + Copy details with the reason code |
| `conn.needsNous` | `AppsViews.swift:121-204` | No Nous sign-in | Card | "Sign in to Nous to connect apps" / "GitHub, Gmail, Linear and other apps connect through your Nous account…" | Sign In to Nous | No | Unchanged |
| `conn.appsOff` | as above | Connected apps are off in Hermes's settings | Card | "Apps are turned off on \(gatewayName)" + `hermes config set tools.connectors.enabled true` | Turn On | No | Unchanged |
| `conn.notInPlan` | as above | The Nous plan lacks apps | Card | "Apps aren't in your Nous plan yet" … | Docs link | No | Unchanged |
| `conn.blockUnread` | `AppsAndToolsModel.swift:274-284` | The apps block can't be read (`try?`) | Falls through to the Sign In card | The sign-in copy | Sign In to Nous | **Yes**: an unknown answer looks like signed out | **Done.** "Couldn't check \(gateway)'s apps" with the cause and Check Again, never the sign-in card. "Couldn't check \(gateway)'s apps" with the §7.2 short cause and Check Again |
| `conn.turnOnFailed` | `AppsAndToolsModel.swift:294` | Turn On fails | Alert title | raw text | OK | **Yes** | **Done.** With the cause, Try Again and the command to copy. "Couldn't turn on apps" + the cause + `hermes config set …` to run there |
| `conn.nousSignIn` | `AppsAndToolsModel.swift:439-446` | The Nous sign-in doesn't finish or throws | Alert title; silent when the browser closed for over 6 s or there's no roster | "The Nous sign-in didn't finish. Try again." / raw | OK | Partly | **Done.** A closed browser says "Sign-in was cancelled"; a refusal keeps Nous's words; a failure gets the cause. Title "Couldn't sign in to Nous"; the cause as body; a closed browser says "Sign-in was cancelled" |
| `conn.oauthFailed` | `ConnectionsClient.swift:58`, `:165`, `:174`; `AppsAndToolsModel.swift:511-512` | No sign-in started, the provider refused, or an operation failed | Alert title | "Hermes started no sign-in" / `error_message ?? "Sign-in failed"` / raw target detail; silent with no detail | OK | Partly | **Done.** Names the app, with the provider's words or "It didn't say why."; a closed browser says so; never silent. Names the app: "\(app) didn't finish signing in" + the provider's words; never silent |
| `conn.accountExpired` | `AppsViews.swift:81`, `:466-489`, `:502`, `:555-559` | An account expired, was revoked or failed | `ExpiredCard`; row tag; status tag | "\(app.name) signed Hermes out" … / tag "Sign-in expired" (also for failed) / "Expired" (also for revoked) | Sign In Again | **Yes**: failed and revoked read as expired | **Done.** Each status has its own tag and card title. Tags tell them apart: "Signed out", "Access removed", "Sign-in failed" |
| `conn.refusedChange` | `AppsAndToolsModel.swift:392`, `:476`, `:546-564`, `:580`, `:614` | Allow, turn off, rename, remove or disconnect is refused | Alert, title + line + " It's back as it was." | "Couldn't allow \(tool)" / "Couldn't turn off \(tool)" (`:476`) / "Couldn't rename \(account)" (`:546`) / "Couldn't remove \(account)" (`:556`) / "Couldn't disconnect \(app)" (`:564`) / "Couldn't turn on \(server)" / "Couldn't turn off \(server)" (`:580`) / "Couldn't remove \(server)" (`:614`) | OK | Only the newest refusal shows | **Done.** Every refusal queues as its own alert, shown in turn. Unchanged copy; refusals queue so each one shows |
| `conn.offlineNote` | `AppsAndToolsView.swift:114-116`, `:302-329` | Offline or no Bot Mode | Note; the list dimmed | "Turn on Bot Mode for \(gatewayName)" / "\(gatewayName) is offline" / "Showing what it had last. Changes wait until it's back." | Link Bot Mode | No | **Done.** The §7.2 short cause shows under "is offline" when Bot Mode says why. Adds the §7.2 short cause under "is offline" |
| `conn.notConnected` | `AppsAndToolsModel.swift:359`, `:384`, `:403`, `:494`, `:668` | No backend | Alert title | "\(gatewayName) isn't connected." | OK | No | **Done.** "\(gateway) isn't connected" with Set Up Bot Mode and Check Again. As `plugin.notConnectedWrap`'s target |
| `mcp.listFailed` | `AppsAndToolsModel.swift:305`; `ServerViews.swift:13-14` | The server list can't be read | Only when the list is empty | raw text | None | **Yes**: raw, hidden over a stale list | **Done.** The card shows over a stale list too. A note above the list, "Couldn't refresh MCP servers" + the cause + Check Again, also over a stale list |
| `mcp.failed` | `ServerViews.swift:118-145`, `:220-250`; `ConnectionsComponents.swift:116-127` | A server's status or test failed | `AttentionCard`; `TestResultRow`; row subtitle | "Couldn't connect" + raw error "(last tried \(relative))" / "Couldn't connect · tap to fix" | Test Again; Sign In; Update API Key | No, but raw | **Done.** A short cause from the error, with the raw text below it and in Copy details. A short cause from the error (refused, timed out, 401, bad command), raw text under Copy details |
| `mcp.okMissing` | `ToolModels.swift:146` | A test answer has no `ok` | `TestResultRow` | "Couldn't connect" | n/a | **Yes**: a missing field reads as a failure | **Done.** Shown as Unknown with Test Again, never as a failure. Treat a missing `ok` as "Hermes didn't say", shown as Unknown with Test Again |
| `mcp.oauth` | `AppsAndToolsModel.swift:626-660` | A server sign-in fails | Alert title; silent when the browser closed for over 4 s | Reason line or raw text | OK | Partly | **Done.** As `conn.oauthFailed`, naming the server. As `conn.nousSignIn` |
| `mcp.addFailed` | `AppsAndToolsModel.swift:684`; `ServerViews.swift:541` | Adding a server fails | Alert on the parent, hidden under `AddServerSheet` | raw text | OK | **Yes**: likely unseen | **Done.** Shown inside the sheet, which stays open with what was typed. Shown inside the sheet, which stays open with what was typed |

### 11.3 Plugins in Apps & Tools and built-in toolsets

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `plugin.listFailed` | `AppsAndToolsModel.swift:330`, `:339`; `PluginsHubViews.swift:183-185`; `BuiltInViews.swift:78-80` | The plugin or toolset list can't be read | Only when the list is empty | raw text | None | **Yes**: raw, hidden over a stale list | **Done** for plugins and toolsets: the card shows over a stale list too ("This is what it had last."). MCP servers too. As `mcp.listFailed` |
| `plugin.rowProblem` | `PluginViews.swift:31-32`, `:152-155`; `ToolModels.swift:273` | A plugin's MCP server has a problem | Row warning; detail label | The first problem server's sentence (raw) | None | Only the first server | **Done.** The detail lists every server with a problem, each with its sentence and Test Again; the row says how many. Every problem server, each with Test Again |
| `plugin.manageIgnored` | `AppsAndToolsModel.swift:713-771`; `ToolModels.swift:361`; `PluginViews.swift:398-438` | Hermes answers `ok: false` to install, toggle, remove or settings, or install from Git fails | Nothing unless install notes exist; the Git sheet stays open | (none) | None | **Yes**: `ok` defaults to true | **Done.** `PluginActionResult.ok` is true only for `ok: true`; a refusal throws "Hermes didn't \(verb) \(plugin)" with Hermes's words; a missing `ok` reloads the list rather than claiming either. A missing `ok` is unknown, `ok: false` is a refusal: "Hermes didn't \(verb) \(plugin)" + `result.error` in the alert body; the Git sheet shows it inline |
| `plugin.manageUpdate` | `AppsAndToolsModel.swift:743-755` | An update is refused | Alert title | `result.error` | OK | No, but the wrong place | **Done.** Title "Couldn't update \(plugin)", the error as body |
| `plugin.manageThrows` | `AppsAndToolsModel.swift:713`, `:759`, `:771` | Toggle, remove or settings throws | `RefusedChange` alert | "Couldn't turn on \(plugin)" / "Couldn't remove \(plugin)" / "Couldn't change \(plugin)'s settings" | OK | No | **Done.** A transport error gets the §5 short cause and Try Again, never "It's back as it was." Unchanged; transport errors use the §5 short cause, not "It's back as it was." |
| `plugin.pulledInstalled` | `PluginViews.swift:135-138` | An installed plugin was pulled | Card | "Pulled from the catalog" + reason + " Pulled on \(date)." | Remove \(plugin)… | No | Unchanged |
| `plugin.notes` | `PluginViews.swift:448-498` | A plugin still needs keys or a restart | `PluginNotesSheet` | "It still needs" / "Warnings" / "Known issues" / "Restart the gateway to finish" + `hermes gateway restart` | None | No | **Done.** Restart Gateway when Bot Mode is connected; the command otherwise. Adds Restart Gateway where Bot Mode can |
| `plugin.secretSave` | `AppsAndToolsModel.swift:780`, `:787` | Saving a plugin secret fails | Alert title; silent with no roster | raw text | OK | **Yes** | **Done** for the title and cause. "Couldn't save \(key)" + the cause; no roster shows Set Up Bot Mode |
| `tool.needsKey` | `BuiltInViews.swift:88-93`, `:158`, `:206`; `AppsAndToolsModel.swift:343` | A toolset lacks a key, or can't take one from the app | Row; footer; sheet | "Needs a key on \(gatewayName)" / "Hermes leaves out the tools of a toolset that needs a key until it has one." / "\(title) has no provider that takes a key from here. On \(gatewayName), run:" | Docs link; words | The key read is `try?` | **Done.** A key read that failed says "Couldn't check keys" with Check Again. Unchanged; a failed key read says "Couldn't check keys" instead of showing none needed |
| `tool.keySave` | `AppsAndToolsModel.swift:359`, `:367-370` | Saving a toolset key fails | `RefusedChange` alert + VoiceOver announcement | "Couldn't save the key for \(name)" / line + " Add it again." | OK | No | **Done.** On the shared alert: the cause, then "Add it again." Unchanged |
| `tool.toggle` | `AppsAndToolsModel.swift:804` | A toolset change is refused | `RefusedChange` alert | "Couldn't turn on \(toolset)" / "Couldn't turn off \(toolset)" | OK | No | **Done.** On the shared alert, with the cause. Unchanged |

## 12. Device permissions

What the device lets Hermes use: the microphone, camera, Photos, notifications, Face ID or Touch
ID, iCloud and the local network ([setup.md](setup.md) "On This Device"). The app asks for no
speech-recognition, Screen Recording, contacts, calendar or location access. Four problems cut
across the family:

- A restricted permission (Screen Time or a device profile) gets no explanation in Setup and no
  fix, while the composer and the pairing scanner offer Open Settings for it, where it can't help.
- Each surface words the same denial its own way: "Camera is off for Hermes", "Camera access is
  off", "You can't scan pairing codes…". One headline per permission, everywhere.
- Local Network is checked only when a chat connects, uses the iOS path on the Mac, and has no
  Setup row.
- The system prompts are asked with `try?`, so a denial at the prompt gives no feedback.

The target headline for every denial is "\(Permission) is off for Hermes", followed by what
can't happen, what still works, the exact path for the platform, then Open Settings and Check
Again. A restricted permission says "\(Permission) is blocked on this \(device) by Screen Time or
a profile" with no Open Settings.

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `perm.microphone` | `DeviceSetup.swift:78-95`, paths 175-187; `ComposerView.swift:215-220`; `TalkView.swift:605-611` | The microphone is denied | Setup row; composer alert; Talk (§9 `voice.noMicrophone`); "Hey Hermes" shows nothing (§9 `voice.wakeFailed`) | "Dictation, voice messages and Talk can't hear you." / "You can still type." / "Microphone is off for Hermes" + the path | Open Settings | No, except "Hey Hermes" | **Partly done.** Setup uses the common headline and both paths; the composer and Talk: **Done.** The composer alert uses the common headline and this device's path (`PermissionOffAlert`); Talk says "Microphone is off for Hermes" with the path. The common headline everywhere, "Hey Hermes" included; iOS "In Settings → Apps → Hermes, turn on Microphone."; Mac "In System Settings → Privacy & Security → Microphone, turn on Hermes." |
| `perm.microphoneAsk` | `DeviceSetup.swift:93` | Never asked | Setup row | "Hermes asks the first time you dictate or talk." | None | n/a | Unchanged |
| `perm.camera` | `DeviceSetup.swift:97-114`; `ComposerView.swift:222-227`, `:1074-1075`; `PairingScanner.swift:93-100` | The camera is denied or restricted (iOS) | Setup row; composer alert; pairing scanner | "You can't scan pairing codes or take photos for a chat." / "Camera is off for Hermes" / "Camera access is off" / "Allow Hermes to use the camera in Settings, or scan the code with the Camera app." | Open Settings: Setup only when denied; composer and scanner also when restricted | Restricted isn't told apart | **Partly done.** Setup tells restricted (Screen Time or a profile, no Open Settings) from denied; the composer and the scanner: **Done.** Both use the common words (`DeviceSetup.offWords`) and offer Open Settings only when denied; restricted says who can allow it; the scanner adds "Meanwhile you can scan the code with the Camera app." Denied and restricted told apart on every surface; the scanner keeps "or scan the code with the Camera app" |
| `perm.photos` | `DeviceSetup.swift:117-134`; `MediaViewerChrome.swift:283-290` | Photos is denied or restricted (iOS) | Setup row; Save to Photos alert | "You can't save pictures from a chat to Photos." / "You can still share them." / "In Settings → Apps → Hermes → Photos, choose Add Photos Only." / "Photos is off for Hermes" | Open Settings only when denied | Restricted gets no words | **Partly done.** Setup as `perm.camera`; the Save to Photos alert: **Done.** Same words as Setup, Open Settings only when denied. As `perm.camera`; a failed save that isn't a denial is §10 `media.photoFailed` |
| `perm.notifications` | `NotificationSettingsView.swift:32-33`, `:172-218`; `SetupCenter.swift:177-193` | Notifications are denied | Settings card (every section disabled); Setup row | "Notifications are off" / "Hermes can't reach you when it needs an answer. Turn them on in \(systemSettingsName)." | Open \(systemSettingsName) | No | Not done: residue node (needs `NotificationSettingsView.swift`, `SetupCenter.swift`). Unchanged; the Mac path names Notifications → Hermes |
| `perm.notificationsAsk` | `NotificationSettingsView.swift:35-43`; `SetupCenter.swift:188-193` | Never asked | Section footer; Setup row | "Hermes asks when it first needs you…" / "Hermes can't notify you yet." | Turn On Notifications | No | Unchanged |
| `perm.notificationsPrime` | `PushCenter.swift:278-287`, `:300-303`; `PushSheets.swift:38-44` | The person denies at the system prompt, or the request throws | The prime sheet closes | (none) | None | **Yes**: `try?` | **Done.** The sheet stays and shows `perm.notifications` (`Problem.notificationsOff`: the path and Open Settings); a thrown error shows "Couldn't ask for notifications" with Try Again and Copy Details (`Problem.notificationsAskFailed`) |
| `perm.faceID` | `DeviceSetup.swift:138-158` | No passcode, or Face ID or Touch ID is off for Hermes | Setup row | "Approvals in widgets need Face ID, Touch ID or a passcode on this device, and none is set up." / "\(title) is off for Hermes." / "Approvals in widgets ask for your passcode instead." | Open Settings (biometry off only); steps | No | **Done.** Unchanged; the Mac path reads "In System Settings → Touch ID & Password, set up Touch ID." |
| `perm.iCloud` | `PluginAnswers.swift:397-419` | iCloud is off or signed out | Setup row (hidden suggestions) | "iCloud is off or signed out on this device." / "Plugins you hide stay hidden on this device only." / the path | None | No | **Done.** Open Settings on iOS opens Hermes's page in Settings, which has no iCloud link, so the path stays; the Mac shows the path. Adds Open Settings on iOS |
| `perm.localNetwork` | `HermesError.swift:56`, recovery `:123`; `RouteWatcher.swift:80-105`; `BotWorkspace.swift:1189-1199`; `ChatScreen.swift:966-970` | \(host) is on the local network and Local Network is off for Hermes | Chat `ConnectionBanner` only; pairing, the editor, the Mac welcome, the roster and Setup show "Can't reach" (§5) | "Hermes isn't allowed on your local network." + "\(host) is on your local network. Turn on Local Network for Hermes in Settings → Privacy & Security → Local Network." | Open Settings, which always opens the Local Network pane, also for Wi-Fi off and Mobile Data off | **Yes** off the chat screen; the Mac gets the iOS path | **Partly done.** The chat banner's button opens the pane for the cause it shows (Local Network, or this app's page for Wi-Fi or Mobile Data). Pairing, the gateway editor, the Mac welcome and the roster: **Done.** A failure to reach a local address asks the system whether Local Network is off (`LocalNetworkAccess.explaining`) and shows `conn.localNetwork` with Open Settings and Check Again. The Setup row "Local network": deferred by ruling to its own follow-up, because it needs a design first. The §5 `conn.localNetwork` target on every surface; a Setup row "Local network" (ready, off, not asked) whenever a saved gateway has a local address; Open Settings opens the pane for the cause it shows |

## 13. Notifications and widgets

Push registration through the app's push plugin, the system permission, Live Activities, the
notification extensions, answers from a notification or the Lock Screen, and widgets that agents
send ([notifications.md](notifications.md), [widgets.md](widgets.md)). Five problems cut across
the family:

- Every check failure that isn't a known state becomes `.failed(localizedDescription)`: Apple's
  wording or the plugin's raw text, on the row and in Setup's "Can't check".
- `PushSetupSheet` closes by itself when the check ends offline, unregistered or failed, so the
  reason is only on the row behind it, and its poll spins forever when the plugin never answers.
- A failed answer from a notification is reported as "Already answered" when it was never sent,
  and as "Couldn't reach \(name)" when Hermes was reached and refused.
- Survey and toolset reads use `try?`, so a read failure shows as "doesn't have the plugin" or as
  Ready.
- Widget validation failures are shown in raw, unlocalized developer English.

### 13.1 Push registration and the system

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `push.notInstalled` | `AppPushClient.swift:11-25`, mapped at `:72` from 4018 and 4001; `PushCenter.swift:503-506`; `SetupCenter.swift:207-218`, `:257-258` | The `app-push` command is missing | `GatewayPushRow` (`NotificationSettingsView.swift:342-374`); Setup Notifications (iOS; the Mac always shows Ready) | Row (iOS) "Needs the Hermes app plugin to send notifications."; Setup "\(gateway) needs the Hermes app plugin to reach this iPhone when the app is closed." + install and restart steps | Set Up…; steps | No, but the Mac hides it | Unchanged on iOS; on the Mac, Setup reads the plugin state too, since the plugin also reaches the person's iPhone and iPad |
| `push.refused` | `AppPushClient.swift:80`; `PushCenter.swift:507-510`; `SetupCenter.swift:250-251` | The plugin answers with an error | Row detail; Setup "Can't check"; the setup sheet closes | Raw plugin text, or the bare word "refused" | Check Again (row) | **Yes**: raw | "The app's push plugin on \(gateway) refused: \(words)" with Copy details; with no words, "The app's push plugin refused without saying why." |
| `push.malformed` | `AppPushClient.swift:11-25`, `:125` | Unreadable answer, or no gateway id | as above | "The Hermes app plugin answered in a way this app doesn't understand." | Check Again | Partly: a missing gateway id reads as malformed | Adds the plugin version and Update Plugin when it's older than `AppPlugin.minimumVersion` |
| `push.checkFailed` | `PushCenter.swift:507-510` | A socket, timeout or URL error during the check | Row detail; Setup "Can't check" | `localizedDescription` | Check Again | **Yes** | The §7.2 short cause (Bot Mode) or the §5 short cause, never Apple's text |
| `push.needsBackend` | `PushCenter.swift:425-432`; `SetupCenter.swift:219-235`; `PushSheets.swift:249-265` | No Bot Mode link, or its sign-in was refused | Row; Setup; sheet | "Needs Bot Mode, so Hermes can reach the plugin." / "Needs Bot Mode, which needs you to sign in again." | Set Up…; Link Bot Mode…; Edit Sign-In… | No | Unchanged |
| `push.offline` | `PushCenter.swift:440`; `SetupCenter.swift:252-253` | The gateway is offline | Row; Setup | "Offline" / "Can't reach \(gateway) to ask." | Check Again | **Yes** | The §5 short cause under "Offline" |
| `push.notRegistered` | `PushCenter.swift:370-380`, `:486`; `SetupCenter.swift:236-241` | No APNs token, or notifications are off | Row; Setup | "Notifications aren't on for Hermes yet: turn them on above." / "Apple didn't give this device a push address: \(tokenError)" / "Waiting for Apple to give this device a push address." | Check Again (row only) | **Yes**: `tokenError` is raw | "Apple didn't give this device a push address" + a short cause (no network, no iCloud account, a simulator) and Copy details; a wait over a minute says so |
| `push.relay` | `PushCenter.swift:472`, `:484`; `AppPushClient.swift:128`; `SetupCenter.swift:198-203` | The plugin says the relay is failing | Row; detail page; Setup limited | "Push on · the relay isn't answering: \(relay)" / "On · relay problem: \(relay)" | None | **Yes**: raw, and a missing field defaults to "ok" | A missing field is unknown, not ok; the relay's words go under Copy details; the row says notifications arrive only while the app is open |
| `push.testFailed` | `NotificationSettingsView.swift:412-461` | Send a Test fails | Inline result | `.failed(localizedDescription)`; silent with no roster | Send a Test again | **Yes** | "The test didn't arrive" + the short cause; no roster shows Set Up Bot Mode |
| `push.sheetClosed` | `PushSheets.swift:175-190`, `:269-294` | The setup check ends offline, unregistered or failed, or the plugin never answers | The sheet closes silently, or spins forever | (none) / spinner | None | **Yes** | The sheet stays and shows the row's state with its fix; the poll gives up after 60 s with "\(gateway) didn't answer" and Check Again |
| `push.noBuild` | `SetupCenter.swift:261` | A build without push | Setup row | "This build has no notifications." | None | No | Unchanged (Debug only) |
| `push.timeSensitive` | `NotificationSettingsView.swift:57`, `:478` | Time Sensitive or a delivery style is off | Settings notice; row trailing text | "Hermes is paused until someone answers these. Time Sensitive is off for Hermes in \(settings), so a Focus holds them back." / "Off in \(settings)" | Words | No | Adds Open Settings |
| `push.liveActivities` | `NotificationSettingsView.swift:104-110`; `PushCenter.swift:1113-1115`; `TurnActivityController.swift:165-166` | Live Activities are off, or the last one didn't start (iOS) | Section footer | "Live Activities are off for Hermes in iOS Settings, so none show." / "The last Live Activity didn't start: \(error)" | Notification Settings link | **Yes**: raw error | A short cause for `ActivityAuthorizationError` (off, too many, in the background) and Copy details |
| `push.activityEnded` | `PushCenter+Conversations.swift:39` | A turn ended badly while a Live Activity showed it | Live Activity | "Didn't finish" | None | **Yes**: reason dropped | "Didn't finish: \(short cause)" from §8 |

Where these render now: `push.checkFailed` keeps the plugin's own failure and turns any other
error into the §5 or §7.2 short cause (`Problem.changeCause`), never Apple's text.
`push.notRegistered` reads "Apple didn't give this device a push address." with a short cause
from `Problem.pushAddressFailed` (a simulator, a build not signed for push, no network, or "Apple
didn't say why."), and Copy Details on the row and in Settings. `push.liveActivities` says why
the last one didn't start (`Problem.liveActivityFailed`: off, too many showing, Hermes in the
background) with Copy Details. `push.testFailed` reads "The test didn't arrive." with the
plugin's words or the short cause; with no Bot Mode it says the test goes through Bot Mode and
offers Link Bot Mode. Tested in `ProblemAreasTests`.

`push.sheetClosed`: the setup sheet stays open on a `HeldProblemCard`. A check that ends offline or
unregistered says "Notifications aren't on for \(gateway) yet" with the row's reason
(`Problem.pushSetupEnded`); a plugin that doesn't answer for 60 s says "\(gateway) didn't finish
turning on notifications" (`Problem.pushSetupNoAnswer`). Both offer Check Again, which runs the
check again with a new 60 s wait; Try Again would read as resending a request that never failed.
`push.relay`: `AppPushClient.RelayHealth` reads a missing `relay` or `relay_error` field as unknown,
never ok. Unknown is "Couldn't check the push relay" with Check Again; failing is "The push relay
isn't answering" with a cause sorted from the plugin's words (timed out, unreachable, rate limited,
refused, the relay's server, or an error the app doesn't recognize) and only the HTTP status under Copy Details. Both say that until then
what the gateway needs shows only while Hermes is open, in Settings → Notifications and on Setup
(unknown, or Partly set up while failing). `push.malformed` names the plugin's version and adds
Update when it's older than `AppPlugin.push.minimumVersion` (`Problem.pushMalformed`).
`push.timeSensitive`: the Needs you footer in Settings → Notifications and Setup's Partly set up row
both offer Open Settings. `push.activityEnded` ends the Live Activity on "Didn't finish: \(short
cause)", the §8 headline cut at 80 characters, or "Didn't finish: it was stopped". Tested in
`NotificationProblemTests` and `PushSetupFlowTests`. Not changed: `push.refused` and `push.offline`
on the row.

### 13.2 Notices and answers from a notification

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `push.undecryptable` | `NotificationService.swift:40-63`; `PushEnvelope.swift:30-33`; `PushShared.swift:629-642` | No envelope, no known key opens it, or the fill runs out of time | The relay's alert | "Open Hermes to answer." / "Open Hermes to see it." | None | **Yes**: `try?`; the version is lost | Unchanged copy (the relay never sees content); the error kind and envelope version are logged, and the app shows "A notice couldn't be read on this device" in Notifications with Check Again (re-registers keys) |
| `push.fallbackTitle` | `NoticePresentation.swift:40-105`; `PushCenter.swift:1110` | The Bot or title is missing | Notification title | "Hermes needs your OK", "\(who) needs you", "New Chat"… | n/a | Bot name missing | Unchanged |
| `push.taskFailed` | `NoticePresentation.swift:70-71`; `NotificationCatalog.swift:69`, `:83` | A scheduled task failed | Notification | "Failed" / "A task failed on \(gateway)" | Open | The reason only if the plugin sends it | The task's short cause in the body when the plugin sends one (§14 `task.failed`) |
| `push.expired` | `NoticePresentation.swift:190`; `NotificationViewController.swift:157` | The request expired | Body; content extension | "This request has expired." / "This question has expired." | None | No | Unchanged |
| `push.notSent` | `PushResponder.swift:141`, `:236`, `:363-365` | An answer was never sent, or Hermes no longer has the request pending | Local notification | "Already answered" / "That request on \(name) was answered elsewhere or timed out." | Open | **Yes**: a send that never went out reads as answered | `.notSent` reads "Your answer didn't go out" / "\(name) didn't get it. Open Hermes to answer." Only `.expired` and `.notPending` keep "Already answered" |
| `push.answerInApp` | `PushResponder.swift:68-71`, `:366-371` | A card fill or a flagged command; a stale turn | Local notification; Allow opens the chat | "Answer in Hermes" / "Hermes stopped waiting" / "The turn on \(name) ended before your answer got there." | Open | No | Unchanged |
| `push.answerFailed` | `PushResponder.swift:361`, `:372-377`, `:384`, `:389-417` | Hermes refused the answer, or the gateway is unknown, has no backend, is offline or needs sign-in | Local notification; silent for a Live Activity with no gateway; silent when posting fails | "Couldn't reach \(name)" + Hermes's words, or "Open Hermes to answer." | Open | **Yes**: a refusal reads as unreachable; every other cause is flattened; the name falls back to "Hermes" | Refused: "\(name) didn't take your answer" + its words. Otherwise the §5 or §7.2 short cause in the body ("\(name) is offline", "Bot Mode needs you to sign in again"). The Live Activity path reports too; a failed post is logged |

Where these render now: `PushResponder.reportFailure` posts the row's headline and explanation
from `Problem+Areas.swift`: `pushAnswerNotSent`, `answerRefused` with Hermes's words, `answerFailed`
with the §5 or §7.2 short cause, `answerUnknownGateway` (also for a Live Activity whose gateway is
gone) and `answerNoBotMode`. Only `.expired` and `.notPending` keep "Already answered". A post that
fails is logged as domain and code. Tested in `ProblemAreasTests`.

`push.undecryptable`: the Notification Service still shows the relay's kind-only text, and now
counts each notice it couldn't open in the app group with its reason (no key, a newer format,
damaged, out of time) and envelope version (`PushShared.noteUnreadable`). Settings →
Notifications shows "A notification couldn't be read on this device" (or the count) with the
reason's fix, Check Again (forgets the count and sends this device's keys to every gateway) and
Copy Details. Tested in `NotificationProblemTests`.

### 13.3 Widgets

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `widget.readFailed` | `SetupCenter.swift:272-282`; `WidgetStore.swift:155`, `:162` | The widgets toolset read fails, or the plugin is missing | Setup row and page | "\(bot) doesn't have the Hermes app's widgets plugin." + install step / "Can't reach \(bot) to ask." | Install… (Bot Mode only) | **Yes**: a read failure reads as missing | A read failure is "Couldn't check widgets on \(bot)" with the §7.2 short cause and Check Again; only a real absence offers Install… |
| `widget.pluginGap` | `SetupCenter.swift:292-312` | The plugin needs a restart, is missing, older or off in some Bots, or its survey failed | Setup Notifications and Widgets | "Restart the gateway to finish" / "Missing in X" … / on `.failed`: Ready | Steps | **Yes** for `.failed` | As §11 `plugin.gapFailed` |
| `widget.announce` | `AppWidgetsClient.swift:10-14`, `:47-104`; `ClientApp.swift:111-120`; `WidgetStore.swift:337-341` | Announcing the app to the plugin fails | Log only | (none) | None | **Yes** | A `LocalizedError`; the Setup Widgets row shows Partly set up with the cause |
| `widget.signer` | `WidgetSigner.swift:53-81`; `WidgetStore.swift:228-252`; `WidgetView.swift:1079-1095` | No passcode, Face ID failed, or the signing key can't sign | Alert "Not sent"; the unsigned fallback is silent | "This needs Face ID, Touch ID or a passcode, and this device has none set up…" + the path / "Couldn't confirm it's you, so nothing was sent." | Open Settings | **Yes**: the `LAError` is dropped; an unsigned answer goes out silently | A short cause per `LAError` (locked out, not enrolled, passcode not set); an unsigned answer says "Sent without Face ID: this device's signing key is broken" in Setup |
| `widget.cantSend` | `WidgetView.swift:616-650` | Any reason the answer can't go out | Status line | "Not sent: you're offline" | None | **Yes**: every reason reads as offline | "Not sent. \(short cause)" from the send failure, with Try Again |
| `widget.status` | `WidgetView.swift:250`, `:264-284`, `:616-650` | No answer yet, queued, expired, stale, replied in the chat, replaced | Status line; banner; footer | "No answer from \(producer) yet" / "Queued · sends after the current turn" / "Expired at \(time) · nothing happened" / "Data from \(time), \(age). Refresh for the latest." | Try Again where offered | No | Unchanged |
| `widget.resolution` | `WidgetView.swift:670-720` | The action failed or was rejected | Resolution line | `resolution.message` or "Failed" / "Rejected · nothing happened" | Retry; Undo | Raw producer text | Unchanged; "Failed" alone becomes "Failed: \(producer) gave no reason" |
| `widget.missing` | `WidgetView.swift:932-963` | The payload can't load | Card | "Couldn't load this widget" / "\(alt) · Not available on this device" | Try Again | **Yes** | Adds why: not downloaded, offline, the gateway answered \(status) |
| `widget.unknownType` | `WidgetReader.swift:91`, `:94`; `WidgetView.swift:967-992` | The type is unknown or its version newer | Text fallback | "Shown as text" / "Update Hermes to see this widget"; with no text or title, "A widget this app can't show." (`WidgetView.swift:972`) | Copy as Text | Ambiguous: the app or Hermes | "Update the Hermes app to see this widget" with the App Store or Check for Updates |
| `widget.invalid` | `WidgetReader.swift:83-132`; `JSONSchemaValidator.swift:45`, `:96-235` | Validation fails | Reason section | "Shown as text: \(why)", where `why` is raw validator or JSON Schema wording, first failure only | Copy as Text | Developer wording shown to people | "\(producer) sent a widget this app can't draw, so it's shown as text." The validator's failures, all of them, go under Copy details |
| `widget.unreadable` | `ReplyBody.swift:60-69` | A widget payload is cut off, isn't JSON or has no words | Text fallback in the reply | "Couldn't show this card." + reason "its payload couldn't be read" | None | No: the raw payload is hidden on purpose | Unchanged; Copy details carries the payload's size and first bytes |
| `widget.irreversible` | `AskingWidgets.swift:756-765` | An asking widget's action can't be undone, or only until a time | Consequence line | "Can't be undone" / "Cancel until \(time), then it's final" | n/a | No | Unchanged |

Where `widget.readFailed` renders now: `WidgetStore.checkFailure` holds `Problem.widgetCheckFailed`
when neither tool list answered, and Setup's Widgets row says "Couldn't check widgets on \(bot)"
with the cause instead of calling the plugin missing. Only a list that answered without the tool
offers Install….

`widget.cantSend` reads "Not sent. \(short cause)" from why the answer couldn't go (Bot Mode
down or signed out, the gateway offline; `Problem.widgetNotSent`), in a chat and a group chat,
and Try Again sends the same answer again. Tested in `ProblemAreasTests`.

`widget.signer`: the "Not sent" alert reads "Couldn't confirm it's you, so nothing was sent"
with a cause per `LAError` (no passcode, nothing enrolled, biometry off or unavailable, locked
out, not recognized), its fix, Open Settings where Settings has the switch, and "You can answer it
on another device." A signing key that can't sign still sends the answer after Face ID or Touch
ID, and Setup → Widgets shows Partly set up: "Answers go without this device's signature"
(`Problem.widgetUnsigned`). `widget.missing` says why: the widget isn't in the chat anymore, or
the §5 or §7.2 short cause with Try Again and Copy Details. `widget.unknownType` reads "Update the
Hermes app to see this widget" with the App Store or Check for Updates path, shown as text until
then. Tested in `NotificationProblemTests`. Not changed: `widget.announce`, `widget.resolution`
and `widget.invalid`.

## 14. Setup, Settings and other areas

Settings → Setup and its fixes, Mac updates, Settings itself, and the areas around chats: skills,
What Hermes Learned, tasks and routines, projects, the Board, checkpoints, memory, passwords and
the browser, and the inbox ([setup.md](setup.md) and each area's doc). Four problems cut across
the family:

- Setup reads every status with `try?` and a 20 s cutoff, so a refusal, a timeout, a sign-in
  problem and a missing method all read "Can't reach X to ask." or "Hermes didn't answer about …".
- The Setup overview row shows only one line, so a status's fallback (what still works) and its
  cause are seen only on the feature page.
- `RefusedChange` adds " It's back as it was." to every failure, transport errors included, where
  the change may never have reached Hermes. It's true, but it hides why.
- Many areas show `localizedDescription` raw, or a sentence with no cause ("Couldn't read
  Passwords from \(gateway).").

### 14.1 Setup statuses

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `setup.flattened` | `SetupCenter.swift:399-459`, `:471-483` | Any Setup read fails or takes over 20 s | Every gateway status shows unknown | "Can't reach X to ask." / "Hermes didn't send its settings." / "Hermes didn't answer about …" | Check Again (page; ⌘R on the Mac) | **Yes**: every error and timeout | Reads keep their error: offline gives the §5 short cause, a Bot Mode problem the §7.2 one, a missing method "Needs a newer Hermes Agent", a timeout "\(gateway) took over 20 s to answer". Copy details on the page |
| `setup.row` | `SetupViews.swift:296-410`; `SetupStatus.swift:135-143` | Any status | Overview row; Settings count | `line` only / "N things to set up" | n/a | The fallback and cause are on the page only | The row adds the short cause as its second line |
| `setup.access` | `GatewaySetup.swift:162-197` | The access gateway needs sign-in, refused a token or certificate, or doesn't answer | Setup row and page | The §6 rows' details + steps / "\(summary). Can't check until \(gatewayName) answers." | Sign In…; Edit Access… | No | Unchanged; the §6 rows are the reference |
| `setup.botMode` | `GatewaySetup.swift:228-277`; `SetupCenter.swift:111`, `:119` | Bot Mode isn't linked, needs sign-in, was refused, is the wrong server, or the socket failed | Setup row and page | "Bots, projects, the Board… need Bot Mode. Chats work without it." + steps / "Sign-in refused, so Bot Mode stopped trying." / raw reason | Link Bot Mode…; Sign In…; Edit Sign-In…; Edit Backend…; Edit Gateway… | **Yes**: refused drops the address; unreachable is raw | The §7.2 short cause and checks; refused names the address it tried |
| `setup.hermesTooOld` | `GatewaySetup.swift:279-300` | Hermes Agent is too old for the app | Setup row and page | "This gateway's Hermes Agent is too old for the app." + `hermes update`, `hermes gateway restart` | Steps only | No | Adds Update Hermes… where Bot Mode can, and names the version needed |
| `setup.hermesUpdate` | `GatewaySetup.swift:300-362`; `HermesUpdate.swift:27`; `SetupCenter.swift:805` | An update owes steps, stopped, lost touch, was refused, or didn't start | Setup row and page; job card | "Updated, but Hermes still has steps to finish: …" / "The update stopped before it finished (exit \(code))." / "\(gatewayName) stopped answering while Hermes updated…" / "Hermes doesn't update itself on this gateway." | Update Again…; Try Again…; Check Again | **Yes**: "didn't start" falls to `break` and leaves the status; the refusal is hidden on rows | "Couldn't start the update" stays in the status with its short cause until Check Again |
| `setup.priority` | `GatewayPriority.swift:139-176`; `SetupCenter.swift:508-511`; `PriorityNoticeViews.swift` | The push plugin is missing or too old, the `host` read failed, or the Mac runs Hermes as a background job | Setup row and page; Mac notice | "…once the Hermes app plugin is installed." / "Hermes on \(name) didn't say how its Mac runs it." / "…too old to say how its Mac runs Hermes." / "macOS runs Hermes on \(host) as a background job…" | Run at Full Priority… (this Mac only); steps | **Yes**: the read error is dropped; "too old" is matched by "unknown command" | The read error's short cause; "too old" decided from the plugin version, not the words |
| `setup.models` | `GatewaySetup.swift:366-381`; `ProviderProblem.swift:63-96` | No model provider, or it can't be read | Setup row; chat `SetupMessage` (§8) | "Hermes on \(gatewayName) has no model provider, so chats get no answers." / "Can't reach \(gatewayName) to ask." | Choose a Provider… (Bot Mode only) | Unknown is flattened | As `setup.flattened` |
| `setup.memory` | `GatewaySetup.swift:383-399` | Memory status unread, or the provider isn't set up | Setup row and page | "Hermes didn't say which memory it uses." / "\(provider) isn't set up on \(gatewayName)." + `hermes memory setup <name>` | Steps | Unknown is flattened | As `setup.flattened` |
| `setup.web` | `WebSetup.swift:21-101` | Passwords or the in-app browser need a newer Hermes, a key, a sign-in, or were refused | Setup rows and pages | "Needs a newer Hermes Agent on \(gatewayName)." / "Hermes didn't say where it finds logins." / "\(gatewayName) didn't accept this app's key for its browser." / "Hermes didn't let this app be its browser: \(message)" | Steps | The last browser case is raw; unknown is flattened | The raw case becomes "Hermes refused" + Copy details |
| `setup.search` | `GatewaySetup.swift:430-452` | The index is rebuilding, or there's no Bot Mode | Setup row | "Hermes is rebuilding its search index." / "Searching what was said needs Bot Mode." | Set Up Bot Mode | No | Unchanged |
| `setup.checkpoints` | `GatewaySetup.swift:401-428` | Checkpoints are off, unread, or the backend takes none | Setup row | "Hermes doesn't save a chat's folder before it edits files, so there's nothing to undo." / "Hermes runs commands in \(backend), where it takes no checkpoints." | Turn On | Unknown is flattened | As `setup.flattened` |
| `setup.tasks` | `GatewaySetup.swift:530-573` | The gateway is stopped, results didn't arrive, or the last run failed | Setup row and page | "Tasks don't run while the gateway on X is stopped." / "\(name)'s results didn't arrive: \(problem ?? "")" / "\(name)'s last run didn't work: \(problem ?? "")" | Steps | Ends in ": " when there's no problem text | Leaves the colon out when there's no cause; Restart Gateway where Bot Mode can |
| `setup.board` | `GatewaySetup.swift:454-499` | The Board is off or missing, its dispatcher isn't running, projects are missing | Setup row | "The Board is turned off on X." / "Cards wait in Ready: the gateway that hands them to Hermes isn't running." / "This version of Hermes has no projects." | Turn On (Board off) | No | Unchanged |
| `setup.groups` | `GatewaySetup.swift:575-605`; `BotRepliesSetup.swift:17-28` | Turn isolation is on, groups aren't running, only one Bot, or Hermes loses replies between Bots | Setup row | "Bots can't reply in group chats while turn isolation is on: their turns wait forever." / "On this Hermes, a Bot's reply to another Bot can be lost…" | Turn Off Turn Isolation; Update Hermes… | No | Unchanged |
| `setup.botScreen` | `BotScreenSetup.swift:10-54` | The gateway isn't Linux, lacks TigerVNC and Xfce, or the screen isn't running | Setup row; Bot Screen tab (§10) | "\(gatewayName) isn't a Linux computer…" / "…needs TigerVNC and the Xfce core…" / raw blocker | Start Screen | The blocker is raw | The blocker's short cause + Copy details |
| `setup.learned` | `GatewaySetup.swift:501-528` | Tidying is unread, off or paused | Setup row | "Hermes didn't answer about tidying." / "Tidying is turned off on X." / "Tidying is paused." | Turn On; Resume | Unknown is flattened | As `setup.flattened` |
| `setup.needsBotMode` | `GatewaySetup.swift:610-632` | A feature needs Bot Mode and it isn't online | Setup rows | "Bot Mode on X isn't answering." (also for the wrong server) / "Needs Bot Mode, which needs you to sign in again." / "Needs Bot Mode, which isn't linked for X." | Sign In…; Link Bot Mode… | **Yes**: the wrong server reads as not answering | The wrong server says "The Bot Mode address is the gateway, not its backend" with Edit Backend… |

### 14.2 Setup fixes, updates and restarts

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `setup.fixFailed` | `SetupCenter.swift:918-928`; `SetupOverviewView.swift:102-105`, `:308-311`; `VoiceSettingsView.swift:466` | Turn On, Turn Off or another fix fails | Alert "Couldn't Change It" | raw text | OK | **Yes**: raw | "Couldn't \(fix title)" + the short cause; a refusal shows Hermes's words |
| `setup.fixNoBotMode` | `SetupCenter.swift:718-719`, `:920`; `SetupOverviewView.swift:376` | A fix, update or restart without Bot Mode | Same alert | "Bot Mode isn't connected, so the app can't change this setting." / "…can't update Hermes." / "…can't restart the gateway." | OK | No | Adds Set Up Bot Mode and the command to run on the gateway instead |
| `setup.priorityPartial` | `SetupCenter.swift:669`, `:694-697` | launchd didn't reload, or restoring priority after an update failed (Mac) | Alert; restore is log only | "launchd didn't start \(names) again. Check Again in a minute, or use the steps on this page in Terminal." | Words | Restore is silent | Restore failures show on the priority row |
| `setup.updateJob` | `GatewayJob.swift:71-95`; `SetupCenter.swift:805` | `/update` or Update Hermes… stops, loses touch, is refused or doesn't start | `GatewayJobView` card | "The update stopped (exit \(code))" / "\(gatewayName) stopped answering while Hermes updated" / "Hermes doesn't update itself here" / "The update didn't start" + raw text | None | **Yes** for "didn't start" | "The update didn't start" + the short cause; exit codes keep "To see why, update on \(gateway):" with the command |
| `setup.restartJob` | `GatewayJob.swift:106-121`; `SetupCenter.swift:868` | `/restart` stops, loses touch or doesn't start | `GatewayJobView` card | "The restart stopped (exit \(code))" / "…stopped answering during the restart" / "The restart didn't start" + raw text | None | **Yes** for "didn't start" | As `setup.updateJob` |

### 14.3 Mac updates and Settings

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `mac.sparkle` | `Updater.swift:27` (no delegates) | The feed, download, signature or install fails (Mac) | Sparkle's own alerts | Sparkle's wording | Sparkle's | **Yes**: the app never sees or logs them | An updater delegate logs the error as domain and code; a feed failure shows the §5 short cause; a signature failure says "This update isn't signed by Caffeinated Code, so it wasn't installed." |
| `mac.noUpdater` | `MacSettingsView.swift:221-225`; `HermesApp.swift:128-129` | A Debug build or no feed; a check already running | Settings toggle disabled; menu item greyed | "This build doesn't update itself." / (none) | None | No reason for the greyed item | The menu item reads "Checking for Updates…" while a check runs |
| `settings.removeBot` | `MacSettingsView.swift:363-384`; `AppModel.swift:429-435` | Saving the gateway list fails, or its key isn't removed (Mac) | Alert "Couldn't Remove" | raw text | OK | **Yes**: raw; key removal is `try?` | "Couldn't remove \(name)" + the Keychain short cause (§6) |
| `settings.noGateway` | `MacSettingsView.swift:185`; `MacAppsAndToolsPane.swift:16` | No gateways (Mac) | Unavailable view | "No Gateway" / "Add a gateway to see what it has set up." | None | n/a | Adds Add Gateway… |

### 14.4 Skills, What Hermes Learned, tasks and routines

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `skill.list` | `Problem+Areas.swift:99`; `BotWorkspace.swift:463`; `SkillsView.swift:347` | Neither list could be read, or the Bot is offline | `HeldProblemCard` | "Couldn't list skills" + the §7.2 short cause; a missing method is the version gap | Try Again; Edit Gateway where the cause names it | No | Done |
| `skill.listOld` | `Problem+Areas.swift:107` | No Bot Mode, and `/v1/skills` answers 500 (Hermes older than 0.23.6) | `HeldProblemCard` | "Couldn't list skills" / "\(gateway) runs a Hermes older than 0.23.6, which can't list skills on its own. Link Bot Mode, or update Hermes and try again." | Link Bot Mode…, Try Again; update steps | No | Done |
| `skill.toggle` | `Problem+Areas.swift:116`; `BotWorkspace.swift:488`; `SkillsView.swift:704` | `PUT /api/skills/toggle` fails; the switch goes back | Banner over the foot of Skills | "Couldn't turn on \(skill)" / "Couldn't turn off \(skill)" + the §7.2 short cause + "It's still off." / "It's still on." | Try Again | No | Done |
| `learned.load` | `LearnedModel.swift:93`, `:110`, `:413` | No Bot Mode, or the graph read fails | Page; error only when no graph is shown | "What Hermes learned is part of Bot Mode." / the description | Retry | Silent over a shown graph | A note above the graph, "Couldn't refresh" + the cause, also over a shown graph |
| `learned.change` | `LearnedModel.swift:242`, `:283` | Archive fails, or the skill changed under the editor | Alert; editor | "Couldn't archive \(label). \(describe)" / "Hermes changed this skill since you opened it. Copy your text, close and open it again." | Words | No | Unchanged; the conflict adds Copy Text and Reopen |
| `task.load` | `TasksModel.swift:65`; `TasksView.swift:114-121` | The task list fails | `StateMessage` | "Couldn't load tasks" + `errorDescription` | Try Again | **Yes**: the recovery line is dropped; other errors wrapped in `invalidResponse` | The short cause and the recovery line |
| `routine.load` | `RoutinesModel.swift:57`; `RoutinesView.swift:102-108` | The routine list fails while it's empty | `StateMessage` | "Couldn't load routines" + the error's message | Try Again | Raw text | The §7.2 short cause |
| `routine.runsLoad` | `RoutineRunsView.swift:44-50`, `:122-138` | A routine's past runs can't be read | `StateMessage` | "Couldn't load past runs" + "Past runs need Bot Mode connected." (only while Bot Mode is down) | Try Again | **Yes** while Bot Mode is up: no cause | The §7.2 short cause in every case |
| `task.change` | `TasksModel.swift:75-170`; `RoutinesModel.swift:85-134`; `TasksView.swift:83-96` | Add, edit, pause, resume, run now or delete fails | Alert | "Couldn't add “x”" / "The gateway isn't connected. Edit it and try again." (Edit Task, Discard) / "Couldn't pause “\(name)”" / "Couldn't resume “\(name)”" (`TasksModel.swift:102`, `RoutinesModel.swift:104`) / "Couldn't delete “\(name)”" (`TasksModel.swift:155`, `RoutinesModel.swift:119`) / "Couldn't run “\(name)”" (`TasksModel.swift:129`, `RoutinesModel.swift:134`) + reason + " It's back as it was." | Edit Task (add and edit only) | No | Unchanged copy; transport failures use the short cause |
| `task.failed` | `GatewaySetup.swift:530-573`; `NoticePresentation.swift:70-71`; `RoutinesView.swift:286-288` | A task's last run failed or its results didn't arrive | Setup; notification; the task's runs | "\(name)'s last run didn't work: \(problem ?? "")" / "\(n) tasks' last runs didn't work." / "Failed"; a routine's row "Last run failed" | Steps | The reason only if Hermes sends it | The run's error first line everywhere it's shown, Open Runs on the notification |
| `task.delivery` | `TasksView.swift:572-576` | The task ran but its result couldn't be delivered, or it missed its time | Task footer | "The task ran, but Hermes couldn't send its result to \(destination). Set that up on the gateway, or have the task deliver somewhere else." / "Hermes couldn't start the task when it was due. It tries again at the next run." | Words | The delivery error isn't shown | Adds Hermes's delivery error when it sends one |

Where these render now: Tasks, routines, a routine's past runs, Skills and What Hermes Learned show
`tasksLoad`, `routinesLoad`, `routineRunsLoad`, `skillsList` and `learnedLoad` in a
`HeldProblemCard` with Try Again and, where the cause names it, Edit Gateway. `TasksModel` keeps the
error as it came, so it is no longer wrapped as `invalidResponse`. A refresh that fails over a
graph already shown stays quiet for now.

A task change that fails (`task.change`: add, pause, resume, run now, delete) and an archive or
edit in What Hermes Learned (`learned.change`) give Hermes's words when it refused and otherwise
the short cause (`Problem.changeCause`), never a system error's text. Routines' changes keep the
error's own description for now.

### 14.5 Projects, the Board, checkpoints and memory

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `project.change` | `ProjectsModel.swift:293`, `:298`, `:366`, `:533` | Create, edit or move fails; the gateway has no projects (-32601) | `lastError`, `failure`; -32601 is silent | raw text / (none) | None | **Yes** | "Couldn't \(verb) \(project)" + the short cause; -32601 shows `setup.board`'s "This version of Hermes has no projects." with Update Hermes… |
| `project.addFolder` | `AllProjectsView.swift:30-34` | Adding a folder as a project fails | Alert "Couldn't add the folder" | The error's raw text | OK | Raw text | "Couldn't add \(folder)" + the short cause; Try Again |
| `board.change` | `BoardModel.swift:455`, `:513-689` | A card change fails or is refused | `RefusedChange` alert; one path is silent (`catch {}`) | "Couldn't move it to \(title)." (`:513`) / "Couldn't move them to \(title)." (`:523`) / "Couldn't reopen it." (`:558`) / "Couldn't send the reply." (`:572`) / "Couldn't add the comment." (`:583`) / "Couldn't stop it." (`:592`) / "Couldn't give it to \(Bot)." (`:599`) / "Couldn't give them to \(Bot)." (`:606`) / "Couldn't raise its priority." (`:613`) / "Couldn't save the card." (`:620`) / "Couldn't archive it." (`:630`) / "Couldn't archive them." (`:639`) / "Couldn't delete it." (`:646`) / "Couldn't split it." (`:659`) / "Couldn't write it up." (`:668`) / "Couldn't start it." (`:677`) / "Couldn't add the card." (`:689`), each + reason + " It's back as it was."; refusals "Hermes couldn't split it: \(refusal)" (`:661`) / "Hermes couldn't write it up: \(refusal)" (`:670`) | None | Silent at 455 | Unchanged copy; Try Again for transport failures; 455 shows the same alert |
| `board.load` | `BoardCopy.swift:190-192`; `BotCardsViews.swift:124`, `:143`, `:173`, `:311`, `:432`, `:444`; `BotCardsModel.swift:171` | The Board's cards can't be read | Cards strip, pill and list | "Couldn't load cards" / "Couldn't load cards from \(board)" + Try Again, in ink, never red | Try Again | **Yes**: no cause | Adds the §7.2 short cause under Copy details; the pill stays short |
| `board.markDone` | `BotCardsModel.swift:364-370` | Marking a card done from a Bot's cards fails | The card's refusal line; VoiceOver | "Couldn't mark it done. \(BoardCopy.message(for: error))" | None | No | Unchanged; Try Again for transport failures |
| `board.prChecks` | `BoardParts.swift:252-258`; `BoardCopy.swift:85-94` | A card's PR has failing checks, or its checks can't be read | Checks card title; the card's badge | Badge "\(PR) · 1 check failed" / "\(PR) · \(n) checks failed" / "\(PR) · checks unread"; title "\(PR) · 1 required check failed" / "\(PR) · \(n) required checks failed" / "\(PR) · checks couldn't be read" | The PR link | **Yes**: why the checks couldn't be read | Unchanged for failures; the unread case adds the reason from `pr_acceptance` when it has one |
| `ckpt.load` | `CheckpointsModel.swift:245`, `:262`, `:426` | The list, a diff or the config read fails | `loadFailure`, `diffFailures`; config is silent | `CheckpointFailure` sentence or raw | Partly | Raw fallback; silent config | The short cause; a failed config read shows as `setup.flattened` |
| `ckpt.busy` | `CheckpointsModel.swift:277` | A turn is running | Note | "Hermes is still working. You can undo when it stops." | Words | No | Unchanged |
| `ckpt.turnOn` | `CheckpointParts.swift:195-199` | Turning checkpoints on from the app fails | Footnote + command | "Hermes couldn't change the setting from here. On \(gateway), run:" + the command | Steps; Copy | **Yes**: why it failed | Adds Hermes's reason above the command |
| `ckpt.restore` | `CheckpointsModel.swift:328`, `:357`, `:374-384`, `:465-471` | Restoring all, a file, or deleting fails | Alert | "Hermes couldn't put the files back." / "Hermes couldn't restore \(file)." / "Couldn't delete \(list)." / "1 earlier turn stayed in the chat: Hermes couldn't remove it." / "\(n) earlier turns stayed in the chat: Hermes couldn't remove them." / raw | None | **Yes** | Adds Hermes's words or the short cause, and Try Again |
| `memory.load` | `MemoryModel.swift:183`, `:234`; `MemoryView.swift:413-422`; `MacMemoryPane.swift:56` | No Bot Mode, the gateway is offline, or the read or an item change fails | `MemoryNotice`; item state | "Turn on Bot Mode for \(gateway)" + "Memory is read and edited over Bot Mode's connection." / "\(gateway) is offline" + "Memory shows when it's back." / "Couldn't read memory" + the raw error | Set Up Bot Mode; Retry | **Yes**: raw | "Couldn't read memory" + the short cause |
| `memory.change` | `MemoryModel.swift:290`, `:293`, `:328`, `:354-463`; `MacMemoryPane.swift:286-292` | Forget, save, discard or a setting change is refused | `RefusedChange` alert; VoiceOver | "\(gateway) is offline. Your text is still here." (`:290`) / "An entry can't be empty. Use Forget This to remove it." (`:293`) / "Couldn't forget this" (`:354`) / "Couldn't save this" (`:373`, `:378`) / "Couldn't discard this" (`:393`) / "Couldn't change this setting" (`:432`) / "Couldn't change where memory lives" (`:446`) / "Couldn't reset memory" (`:463`), each + reason + " It's back as it was."; VoiceOver "Couldn't save the change. \(refusal)" (`:328`); Mac "Couldn't save the change" + refusal + the draft when the item is gone | None | No | Unchanged |

Where these render now: the Board, a Bot's cards, memory (iPhone, iPad and the Mac pane),
checkpoints and All Projects show `boardLoad`, `memoryLoad`, `checkpointsLoad` and `projectsLoad`
in a `HeldProblemCard`. All Projects shows its card even when the first read fails, before
Hermes has said whether it has projects; only a -32601 answer shows the setup message. A Bot's
board that didn't load keeps its short pill, with the cause in its
help and Copy details. A project change or a folder add that fails shows `projectChange` or
`projectAddFolder` in its alert.

A restore that fails (`ckpt.restore`) says what didn't happen, then Hermes's words or the short
cause, and offers Try Again when it didn't reach Hermes or Hermes gave no reason. Memory's saves,
forgets and setting changes (`memory.change`) give the short cause in place of a system error's
text.

In these areas, and in Passwords and the test notification, a change Bot Mode's socket dropped
under names the drop ("The connection to \(name) dropped. Reconnecting…"), or that Bot Mode
wasn't connected yet, never "Reconnecting…" alone (`Problem.areaCause`).

### 14.6 Passwords, the browser and the inbox

| ID | Source | When | Surfaces | Current copy | Fix shown | Cause lost | Target |
|---|---|---|---|---|---|---|---|
| `pw.failed` | `PasswordsModel.swift:114`, `:134`, `:159`, `:186` | Reading, locking, a source change or removing fails | Page error | "Couldn't read Passwords from \(gatewayName)." / "Couldn't lock the password managers on \(gatewayName)." / "\(source) didn't change: \(localizedDescription)" / "Couldn't remove \(item) from Hermes's vault." | None | **Yes**: no cause, or raw | Each adds the short cause and Try Again; the password manager's own words when it refused |
| `pw.unlock` | `VaultClient.swift:84-102`; `PasswordsModel.swift:146` | Unlocking a password manager fails | Page error | "Couldn't reach \(gateway). Try again." / "\(manager) isn't signed in on \(gateway) yet. Sign in once there, then unlock it here." / "\(manager) took too long to answer on \(gateway). Try again." / "\(manager) was locked while it unlocked. Try again." / "\(manager) is off or isn't on \(gateway)." / "That password didn't unlock \(manager)." | Words | Partly: an unknown refusal reads as a wrong password | An unknown refusal says "Hermes didn't unlock \(manager): \(first line)"; transport failures use the short cause |
| `pw.save` | `VaultClient.swift:105-127`; `PasswordsModel.swift:174` | Saving a login to Hermes's vault fails | Page error | "\(gateway) didn't answer in time. It may have saved it: check the list before adding it again." / "The connection to \(gateway) dropped. It may have saved it: …" / "Couldn't reach \(gateway). Nothing was saved." / "Hermes's vault on \(gateway) can't be read, so nothing was saved." / "Hermes didn't save it: \(message)" | Words | No | Unchanged; the first two add Check the List |
| `web.fillStep` | `WebSteps.swift:135-168`; `AssistantTurnView.swift:1323` | Hermes's fill or sign-in step in a chat fails or is declined | Tool step row | "Not filled." / "No code entered." / "Kept locked." / "Didn't sign in" + "\(manager) is locked." / "Finish signing in on your device." / "You're in control of the browser; Hermes is waiting." / "Passwords can't fill a page in this app's browser. It's your turn to sign in." / "The page changed before Hermes could fill it. Nothing was written." / "It has no site saved with it, so Hermes can't fill it anywhere." / other "Couldn't fill it." | Words | **Yes** for other: Hermes's `error` is dropped | Other adds the first line of Hermes's `error` |
| `browser.failed` | `BrowserSettingsModel.swift:61`, `:109`, `:259-263` | Reading settings, opening a window or a change fails | Page error | "Couldn't read the browser settings from \(gatewayName)." / "Hermes couldn't open a window on \(gatewayName)." / 5031 "Hermes couldn't reach a browser window on \(gateway)." / "Hermes didn't change it" with the refusal in plain words (§2.1): after a colon, or as its own sentence when it is one / "Couldn't reach \(gateway). Nothing changed." | None | Partly | The first two add the short cause; the rest stay |
| `inbox.sync` | `UnreadStore.swift:410-418`, `:605`, `:673-679` | Sharing a read mark, marking unread or reading a last line fails | None | (none) | Retries itself (read marks only) | **Yes**: silent | Mark Unread that fails puts the row back and says "Couldn't mark it unread" + the cause; read-mark sync failures stay silent with a log |

Where these render now: Passwords (iPhone, iPad and the Mac pane) and the browser settings show
`passwordsLoad` and `browserSettingsLoad` in a `HeldProblemCard`. An unlock that didn't reach the
manager (`pw.unlock`) says "\(manager) didn't unlock." with the short cause; a refusal the app
doesn't know reads "Hermes didn't unlock \(manager): \(first line)", never a wrong password. A
source change that fails (`pw.failed`) gives the short cause.

`inbox.sync`: a Mark Unread that fails puts the row back and shows "Couldn't mark it unread" with
the short cause (`UnreadStore.refusal`, a `RefusedChange` alert). An older gateway with no read
marks and no Bot Mode has nowhere to send it: there the dot stays on this device only, as before,
and the refusal is logged. Reading and sharing read marks
stay quiet: the gateway's own card already shows when it's down, the next recheck asks again,
and each failure is logged as domain and code.

## 15. Failures that show nothing

Places where a failure is caught and dropped: a `try?`, an empty `catch {}`, a log line only, or
a default that reads as success. Some are right to stay quiet (a background refresh that runs
again in a minute); the rest leave the person with a screen that looks fine and isn't. The rule:

- A failure of something the person did (a tap, a send, a save, a toggle) is shown where they
  did it, with its cause.
- A failure of a read that decides what the screen says ("Ready", "not installed", "Connected")
  never reads as the happy answer. It reads as "couldn't check", with Check Again.
- A background read that retries itself may stay quiet, but it's logged as domain and code, and
  after it has failed for a while the screen says how old its data is.

Line numbers are as in the family sections. Rows that a family table already covers cite it.

### 15.1 Connection, keys and Bot Mode

| Where | What happens | Target |
|---|---|---|
| `BotWorkspace.isStillOnline` (`BotWorkspace.swift:1677-1717`, `try?` at `:1689`) | A failed liveness read, and an `.unreachable` that doesn't keep checking, both return "still online", so a 401 or 404 on `/health` keeps "Connected" | Liveness failures go through the §3.1 ladder and set the status (§5 `conn.liveness`) |
| `BotStore.accessCredentials` (`BotConfiguration.swift:580-585`) | A Keychain failure sends no access credentials, which reads as an access refusal | The `chk.keychain` cause (§6) |
| `BotStore` `try?` (`BotConfiguration.swift:406`, `:457`, `:533-535`, `:603`, `:683-690`, `:745-746`); `AppModel.swift:241`, `:434-435`, `:853`, `:874` | Writing a key back, releasing a certificate, removing a key and updating a Bot fail quietly | A failed save says so where it was made; a failed removal says the key is still on this device (§14 `settings.removeBot`) |
| `GatewayAccess.swift:47`, `:52` | An unknown access method or certificate is dropped while decoding | Kept as "unknown", shown in Edit Access as "This gateway asks for a sign-in the app doesn't know" |
| `PairingScanner.swift:303`; `MacWelcome.swift:64`, `:70`, `:113`; `SetupFlow` `:152`, `:170`, `:204` | The scanner doesn't start, the local health read and the `.env` key read fail, setup's roster reads fail | The scanner says the camera didn't start; the welcome tells "not running" from "didn't answer" (§5); setup steps show their cause |
| `BackendClient.answersAsAPIServer` (`:184`), `readSessionTokenAgain` (`:695`), `setUnread` (`:355`) | A failed probe reads as "not the gateway"; a failed token read as "no token" | Each returns "couldn't tell", which the roster shows as the §7.2 short cause |
| `GatewaySocket.sendRaw` (`GatewaySocket.swift:418`) | A send error becomes `false` with no reason | The reason goes to the caller and the log |
| `BotRoster` `try?` (`:603`, `:658-660`, `:667-676`, `:1608-1610`, `:2132`, `:2197`, `:2372`); `refresh` (`:1695`, `:1704-1711`); `updateBot` (`:2396-2398`); `interruptPrompt` (`:1472-1486`) | Checks before connecting, the version read, photos and the runtime check fail quietly; once the list has loaded, a refresh failure is swallowed; a refused role change isn't checked; a failed interrupt is logged only | Refresh failures after the first set the §7.2 status with the data's age; `profiles.configure` `ok: false` shows Hermes's words in the editor; a failed Stop says "Couldn't stop \(bot)" (§8 `run.stopFailed`) |
| `BotActions` default `onError` (`ChatScreen.swift:784`, `BotChatViews.swift:587`) | Pin and Hide fail from the chat's More menu and the Bots grid with no word; the pin flips back | The same alert the Bots list shows (§7.3) |
| `BotEditorView.readBackend` (`BotEditorView.swift:508-518`) | A failed read leaves the editor's fields blank | "Couldn't read \(bot)'s settings" + the cause, and Try Again |
| `GroupChats.swift:64`, `:70`, `:90`, `:122`, `:158`, `:538`, `:549`, `:689`, `:699`, `:715` | Group capabilities, the list, the config, unread counts, marks, Stop, Approve and Retry fail quietly; a failed approve clears the pending approval | Stop, Approve and Retry say what failed and keep the approval card; a failed list says so above the rooms (§7.4) |

### 15.2 Chat, runs and helpers

| Where | What happens | Target |
|---|---|---|
| CM `try?` `roster.request` (`:2610`, `:2639`, `:2661`, `:2846`, `:5852`, `:5866`, `:5915`, `:6202-6203`, `:6530`, `:6728`, `:7268`, `:7447`, `:7662-7677`); `:6379`, `:6400`, `:6413` | Bot chat requests (paths, processes, connections, wakes and others) fail with no word | **Done** for requests the person started (answers, allow-all, connections, Stop, goal, model switch); background reads stay quiet on screen and log their domain and code |
| CM `:3917-3928`, `:4183`, `:4193`, `:4905-4939`, `:5292-5294` | Watching a queued run, the run's status after a stream drop, the Stop loop and attaching a gateway chat fail quietly | A run the app lost track of says so on the turn (§8 `run.lostUnreachable`); a failed Stop says so (§8) |
| CM `:3305-3379`, `:3385` | A message held for the next turn moves quietly; detaching an image on take-back fails quietly | **Done.** The held message shows in Up Next with why (§8.5 `follow.holdSilent`); detaching an image stays quiet |
| CM `:2405-2475` | An invalid `/reasoning` value is ignored | **Done.** (§8.6) |
| CM `:5178` | A Bot chat that loads while offline returns empty | The chat's offline status (§5.3) above its cached messages |
| CM `:5651-5688`, `:5702-5740`, `:5724-5726` | Transcribing an attached recording and attaching a PDF fail with a log line or a silent fallback | §10 `file.pdfAttach` and §9 `voice.transcribeFailed` |
| `BotWorkspace.swift:1203-1259` | Refreshes after the first fetch fail quietly | The data's age shows after a failed refresh |
| `HelperStore.swift:195-199`, `:202`, `:233`, `:267`, `:281`, `:309`, `:327`, `:354` | Helper reconciles fail; a failed steer becomes "missed" | **Done** for steers: "Your note didn't reach helper \(number)" + the short cause and Try Again (§8.5); reconciles stay quiet |
| `BackgroundProcess.swift:255-259`, `:274` | A stop failure and the completion reason are never shown | **Done.** (§8.5) |
| `ChatSearch.swift:222` | One Bot's search fails and its results are left out | **Done.** |

### 15.3 Voice, files and media

| Where | What happens | Target |
|---|---|---|
| `HeyHermes.swift:153`, `:157`, `:183`, `:208`, `:221` | Every failed state is set, and no view reads it | Done: §9 `voice.wakeFailed`, under the Settings switch and in Setup |
| `AudioCoordinator.swift:159`, `:192`, `:216`; `AudioGraph.swift:97-98`; `HermesVoiceEngine.swift:111`, `:114`, `:356`, `:376`; `GatewayAudio.swift:160` | Audio session and engine changes fail with a log line or `try?` | A failure that stops listening or speaking ends the mode with "Couldn't start the microphone" or "Couldn't play the reply" (§9) |
| `SpeechInput.swift:169`, `:204`, `:234`, `:269`, `:302` | A language the device can't recognize falls back to en-US quietly | "Dictation uses English: \(language) isn't on this device" once per language (§9) |
| `RealtimeTalk.swift:342-346`; `TalkSession.swift:485-489`, `:507`, `:532`, `:551-557`, `:574`, `:955-962` | Realtime error events and Talk's causes are logged only; a Face ID check that throws reads as "no"; a 5 s wait shows nothing | Talk shows the cause in its panel (§9.1); a waiting Talk shows its own words after 1 s |
| `SpokenPlayer.swift:161`, `:284`, `:320`; `ListenPlayer.swift:257` | Playback and the device fallback fail quietly | §9.2: "Couldn't play the reply" + Try Again |
| `GatewayTranscriber.swift:229`, `:285-291` | A failed transcription returns empty text, and the words are lost | Done: the turn's audio is kept and offered again (§9.3 `voice.transcribeLost`) |
| `VoiceRecorder.swift:230`, `:323-325`, `:338-340`, `:398-400`, `:529-532` | Starting the transcriber, preparing speech, joining and encoding fail with a log line | The recording is kept; the composer says what failed (§9.3). Done for encoding (`voice.messageEncode`); the transcriber's start still logs only |
| `VoiceSetup.swift:187`, `:189`, `:211`, `:217`; `BotVoiceModel.swift:118`, `:126`, `:145` | Voice setup and a Bot's voice reads fail quietly | Read as `setup.flattened` (§14); a failed save says so. Done for the gateway's voice and the wake-word reads (`voice.voiceUnknown`, `voice.wakeUnknown`); `BotVoiceModel` still drops its errors |
| `ComposerView.swift:150`, `:156`, `:178`, `:886`, `:901-905`, `:1597-1617`; `ChatScreen.swift:259-264` | Image loads and decodes fail, the picker's cap drops extras, and a refused drop shows nothing | "\(count) files weren't added" with each reason (§10.1) |
| `MarkdownView.swift:43-49`; `TurnExtras` `:347`, `:396`; `BoardParts` `:264`, `:319`; `MemoryEditViews` `:371` | A link `WebLink` refuses is dropped with no word | A refused link opens nothing and says "Hermes doesn't open \(scheme) links" (§10 `link.blocked`). Done in `MarkdownView`; the others still drop it |
| `BrowserController.swift:368`, `:731` | A browser load error and a cancel are swallowed | The browser shows the page's error (§10.2) |
| `MediaViewerChrome.swift:272`, `:292-296`, `:327-329` | A failed save to Photos, and the Mac export's result, are dropped | §10 `media.photoFailed`. Done: `photoSave` and `export` in an alert |
| `FileModels.swift:49-59`, `:62-66`; `ChangesModel.swift:116-118`, `:127`, `:152`; `InspectorModel.swift:876`; `ScreenController.swift:74-78`; `ReferenceContext.swift:274`, `:293` | A subfolder that doesn't list, the git status, a diff, a preview restart and the screen status fail quietly; an empty diff reads as "no changes" | The Inspector marks what didn't load (§10.3); a diff that failed never reads as "no changes". Done: a subfolder, a diff, a preview restart and a reply's gateway picture say why; the screen status is logged. The git letters and a missing roster stay quiet |

### 15.4 Plugins, connections and setup

| Where | What happens | Target |
|---|---|---|
| `AppPluginsModel.swift:160`, `:173`; `SetupCenter.swift:311-312` | A failed plugin survey is logged only, and the gap check ignores `.failed`, so the status shows Ready | **Partly done.** The plugin pages show "Couldn't check plugins in \(profile)" with Check Again; Setup: **Done.** Partly set up with the cause, never Ready. §11 `plugin.status`: "Couldn't check the app's plugins" with Check Again |
| `PluginHubModel.swift:114`, `:259`, `:271`, `:323` | The system, lookup, presence and environment reloads fail quietly | **Done.** "Couldn't check \(gateway)'s system" and "Couldn't check \(name) on \(gateway)" (`plugin.hubUnread`) say what isn't shown meanwhile; a lookup says `plugin.lookupFailed`; keys saved but not reloaded say "Keys saved, but not loaded yet" with Try Again (`plugin.envReload`). §11.1: the hub shows "couldn't check" for that plugin |
| `ConnectionsClient.swift:128`; `AppsAndToolsModel.swift:238-245`, `:274-284`, `:302`, `:312-315`, `:343`, `:372`, `:584`, `:607` | Catalog, accounts, policy, tools, MCP and plugin reads keep stale data with no word | **Done.** Plugins, toolsets, MCP servers and the apps block say why they didn't refresh over what they had; so do the apps' catalog entries, accounts, tool switches and tool counts, the suggested MCP servers, the plugin catalog and what each plugin adds, each keeping what it had last. §11 `plugin.listFailed`: the list says how old it is and why it didn't refresh |
| `AppsAndToolsModel.swift:442`, `:473`, `:506`, `:511-512`, `:618`, `:627`, `:642-648`, `:692`, `:699`, `:726`, `:780` | Connect, OAuth, remove, test, install and secret saves fail without detail | **Done.** Each shows its cause in the alert body (§11.2); so does Cancel after Add and Test when it couldn't remove the server again ("Couldn't remove \(name)", Try Again) |
| `AppsAndToolsModel.swift:534-540` | Turning off destructive tools is all `try?`, so they may stay on | **Done.** "Couldn't turn off \(app)'s destructive tools" with Try Again, also when the app's tools or the policy couldn't be read; the tools list shows them still on |
| `AppsAndToolsModel.swift:713-771` | `plugins.manage` `ok: false` is ignored for install, toggle, remove and settings | **Done.** §11 `plugin.manageIgnored` |
| `PluginViews.swift:398-438`; `ServerViews.swift:541` | Install from Git and Add and Test fail and leave the sheet open with no message | **Done.** The sheet shows the cause above its fields (`plugin.installOther`, `mcp.addFailed`) |

### 15.5 Notifications, widgets and the rest

| Where | What happens | Target |
|---|---|---|
| `PushCenter.swift:278-287`; `PushSheets.swift:42-43` | A denial at the system prompt closes the prime sheet with no word | §12 `perm.notificationsPrime`: the sheet says notifications are off and how to turn them on |
| `PushCenter.swift:456`, `:465`, `:646-649`, `:686`, `:725`, `:778`, `:820`, `:854`, `:872`, `:943-944`, `:1148-1149`; `PushCenter+Reading.swift:162-168` | Registering, keeping off, leaving, preferences, presence, badges, read sync and faces fail quietly | Registration and preference failures show on the Notifications card (§13.1); presence, badges and read sync stay quiet and log |
| `AppPushClient.swift:128`, `:235` | A missing relay answer defaults to "ok" | Missing reads as "couldn't check" (§13 `push.relay`) |
| `TurnActivityController.swift:178`, `:195` | The Live Activity token isn't registered, so remote updates stop | §13 `push.liveActivities`: the activity says it updates when the app is open |
| `NotificationService.swift:61-63`, `:101`, `:164`; `PushShared.swift:621-642` | A notice that can't be decrypted shows the fallback title only | §13 `push.undecryptable` |
| `PushResponder.swift:384`, `:393` | Posting the failure notice, and an answer with no gateway, fail quietly | §13 `push.answerFailed` |
| `WidgetSigner.swift:45`, `:69-81`, `:102`, `:120`; `WidgetStore.swift:155`, `:162`, `:215`, `:223`, `:287`, `:337-341`, `:404` | An answer is sent unsigned; a failed toolset read decides "plugin missing"; key registration, announce and offline batches fail quietly | §13.3 `widget.signer`, `widget.pluginGap` and `widget.announce` |
| `SetupCenter.swift:399-459`, `:510-511`, `:696`, `:804`, `:867`; `GatewaySetup` `couldNotStart` | Setup's reads, the host read, restoring priority and starting an update or restart fail quietly or log only | §14 `setup.flattened`, `setup.priority`, `setup.priorityPartial` and `setup.hermesUpdate` |
| `ProjectsModel.swift:293`, `:305`, `:344`, `:428`, `:433`, `:438`, `:546`, `:576`; `BoardModel.swift:324-326`, `:365`, `:455`, `:463`, `:472`, `:549`, `:704`, `:719` | Project and Board reads and one card change fail quietly | §14 `project.change` and `board.change` |
| `CheckpointsModel.swift:396`, `:426`; `MemoryModel.swift:185-186`, `:200`, `:221`, `:227-228`, `:242`, `:244`, `:279`, `:434`, `:448`; `LearnedModel.swift:103`, `:110`, `:112-113`, `:120`, `:200`, `:331`, `:348`, `:365`, `:383` | Checkpoint config, memory and Learned reads fail quietly; Learned is silent over a shown graph | §14 `ckpt.load`, `memory.load` and `learned.load` |
| `PasswordsModel.swift:145`, `:173`; `BrowserSettingsModel.swift:63` | Two catches whose bodies drop the error, and a browser settings read | §14 `pw.failed` and `browser.failed` |
| `UnreadStore.swift:410-418`, `:605`, `:673-679`, `:798`, `:808` | Read marks, Mark Unread and last lines fail quietly | §14 `inbox.sync` |
| `Updater.swift:27` | Sparkle's errors never reach the app | §14 `mac.sparkle` |

Of these, the answer from a notification, the widgets tool read, the Board's per-board reads,
tasks, routines, Learned, memory, checkpoints, Passwords and the browser settings now keep their
error and show it (§13.2, §13.3, §14.4 to §14.6). The rest of the list stays as it is.

The push and widget rows show their state as §12, §13.1 to §13.3 and §14.6 describe: the prime
sheet's denial, the relay's missing answer, decryption, the signer and Mark Unread. What stays
quiet is logged as domain and code, with a comment at each site saying why nothing shows:
keeping push off, leaving, preferences, presence, badges, the Live Activity token and its end
(each heals at the next check, registration or turn), read marks and counts (the gateway's card
already shows an outage), and the local caches an older build may have written in another shape.

## 16. Platform differences

One app runs on iPhone, iPad and Mac, and most errors read the same on all three. These are the
places they don't, today and in the target. Each family's "Platforms" column or row text has the
detail; this section is the list to check before calling an error done on every platform.

### 16.1 Settings paths

A fix that sends the person to a device setting names the exact path for the platform it shows on,
and Open Settings opens the closest page the system allows. iOS opens the app's own page
(`UIApplication.openSettingsURLString`); the Mac opens the Privacy & Security pane for the
permission. No copy says "Settings" on the Mac or "System Settings" on iPhone, and no copy says
"this Mac" on an iPhone (§2.4).

| Setting | iPhone and iPad | Mac | Rows |
|---|---|---|---|
| Local Network | "In Settings → Apps → Hermes, turn on Local Network." | "In System Settings → Privacy & Security → Local Network, turn on Hermes." | §5 `conn.localNetwork`, §12 `perm.localNetwork` |
| Mobile Data | "In Settings → Apps → Hermes, turn on Mobile Data, or join Wi-Fi." | n/a | §5 `conn.mobileData` |
| Wi-Fi off for the app | "In Settings → Apps → Hermes, turn on Wireless Data." (iPhones sold in China) | n/a | §5 `conn.wifi` |
| Microphone | "In Settings → Apps → Hermes, turn on Microphone." | "In System Settings → Privacy & Security → Microphone, turn on Hermes." | §12 `perm.microphone` |
| Camera | "In Settings → Apps → Hermes, turn on Camera." | n/a (the Mac doesn't scan or take photos) | §12 `perm.camera` |
| Photos | "In Settings → Apps → Hermes → Photos, choose Add Photos Only." | n/a (the Mac saves through a file panel) | §12 `perm.photos` |
| Notifications | "In Settings → Apps → Hermes → Notifications, turn on Allow Notifications." | "In System Settings → Notifications → Hermes, turn on Allow Notifications." | §12 `perm.notifications` |
| Time Sensitive and Live Activities | "In Settings → Apps → Hermes → Notifications, turn on Time Sensitive Notifications." / "…turn on Live Activities." | n/a | §13 `push.timeSensitive`, `push.liveActivities` |
| Face ID or Touch ID | "In Settings → Face ID & Passcode, turn on Hermes under Other Apps." | Touch ID: "In System Settings → Touch ID & Password, check that a fingerprint is added." | §12 `perm.faceID` |
| iCloud | "In Settings → \(name) → iCloud, turn on Hermes." | "In System Settings → \(name) → iCloud, turn on Hermes." | §12 `perm.iCloud` |

### 16.2 What differs

| Area | iPhone | iPad | Mac | Target |
|---|---|---|---|---|
| Local Network checks | Chat connect only | Chat connect only | Chat connect only, with the iOS path in its copy | Every connect path on all three, each with its own path (§5 `conn.localNetwork`) |
| Mobile Data | Checked on chat connect | Cellular iPads only | n/a | Every connect path (§5 `conn.mobileData`) |
| Local gateway on this device | n/a | n/a | The welcome window looks for Hermes Agent on 127.0.0.1 and reads its `.env` | The welcome tells "not running", "restarting", "no key" and "another app on the port" apart (§5 `conn.welcomeMissing`) |
| Pairing | Scans a code with the camera | Scans a code with the camera | Shows the code (Pair a Device) and can't scan | A loopback address explains why another device can't reach it (§6 `pair.loopback`) |
| Talk | Full screen with every notice | Full screen in portrait; `TalkPanel` in landscape, which drops three notices | `TalkPanel`, which drops three notices | The panel shows every notice the full screen does (§9.1) |
| Models | The picker's footer explains a missing key | Same as iPhone | No header or explanation | The Mac picker says why a provider can't be picked (§8.6 `model.needsKey`) |
| Saving media | Save to Photos (asks for Photos) | Same as iPhone | A file panel; its result is dropped | A failed export says so (§10 `media.exportFailed`) |
| Notifications in Setup | Ready only when the plugin and relay are | Same as iPhone | Always Ready once permitted, so plugin problems never show (`SetupCenter.swift:257-258`) | The same checks on the Mac (§13.1) |
| Live Activities and the Dynamic Island | Yes | Live Activities without the Dynamic Island | n/a | "On hold" and "Didn't finish" carry the short cause (§9, §13) |
| Lock Screen answers | From a notification | Same as iPhone | From a notification banner; no Lock Screen | Flagged commands answered in the app only, everywhere (§13.2) |
| Running at full priority | Steps only | Steps only | Run at Full Priority… for a gateway on this Mac | The fix names the Mac it runs on (§14 `setup.priority`) |
| App updates | App Store and TestFlight | Same as iPhone | Sparkle, whose errors the app never sees | §14 `mac.sparkle` |
| Keyboard | Hardware keyboard shortcuts where shown | Same, plus the menu bar on iPadOS | Menus and shortcuts; Check Again is ⌘R on Setup | Every Check Again and Try Again has ⌘R where a menu can hold it |
| Keychain | Device locked reads as "no key" (-25308) | Same as iPhone | A Debug build without the entitlement keeps keys in memory | §6 `key.keychainRead`: "Unlock this \(device)" for -25308 |

## 17. Checking the work

### 17.1 Seeing each error against the mocks

Every row here can be seen without a real gateway or a paid model. The mocks and launch flags are
in [development.md](development.md); this is the short map. Never point a check at a real gateway
or at `~/.hermes`.

| To see | How |
|---|---|
| A name that doesn't resolve (`conn.dns`) | Edit Gateway to `http://hermes-mock.invalid:18642`. `.invalid` never resolves, so this stands in for a Tailscale name MagicDNS can't find. |
| A tailnet address with no route (`conn.unreachableHost`, `conn.timeout`) | `http://100.64.0.1:18642` on a device not on a tailnet: it times out. |
| Nothing listening (`conn.refused`) | The mock's address with a port nothing uses, or stop the mock. |
| Offline (`conn.offline`) | Turn off the Mac's network, or use the simulator's Network Link Conditioner profile "100% Loss". |
| Local Network off (`conn.localNetwork`) | On a device, turn Local Network off for Hermes Dev and use the Mac's LAN address for the mock. A simulator never asks. |
| A key Hermes refuses (`key.rejected`) | Start `server.py` with one `--key`, pair with another. |
| An access gateway (`access.*`) | `Tools/mock-hermes/access_gateway.py` in front of the mock; `mtls_proxy.py` for a client certificate. |
| Bot Mode sign-in, refusals and the wrong server (§7) | `backend.py` with `HERMES_MOCK_BACKEND_PASSWORD` or the session-token flags (development.md); point Bot Mode at the gateway's port for `bot.wrongServer`. |
| Refusals, proxy pages, slow answers and socket closes (§5, §7) | `POST /api/mock/fail` on `server.py` or `backend.py`: a status with or without a reason (401, 403, 404, 502, 503), an HTML page (`conn.notHermes`, `bot.notHermes`), `slow` seconds, and `close` 4401 or 4403 for `bot.close4401` and `bot.close4403` (development.md). |
| Socket drops, stalls and stuck turns (§7, §8) | `POST /api/mock/drop-sockets`, `freeze-sockets`, `stall`, `starve`, `runs-down`, `restart-gateway` and `-HERMES_STUCK_TURN` (development.md). |
| A failed turn, a slow one, approvals (§8) | Words in the message: "fail", "slow", "approve", "batch", "helpers" (development.md). |
| A note that never reached a helper (§8.5 `helper.steerMissed`) | In a "helpers" turn, Steer a helper with a note that says "drop". |
| A process that didn't start or was lost (§8.5 `process.failed`) | In a "processes" turn, `POST /api/mock/processes/exit` on `backend.py` with `reason` `failed_start` or `lost` (development.md). |
| A refused attachment (§10) | A file whose name has `refuseupload`, attached with `-HERMES_ATTACH`. |
| A picture or video that won't open (§10.2) | In a Bot chat, "widget media refused" (gone, too large, private, not a video, another host) and "widget missing image" (development.md). |
| An inline picture that fails and an Inspector file Hermes keeps private (§10.2 `media.inlineUnavailable`, §10.3 `insp.fileOpen`) | In a Bot Mode chat in the Hermes Site project, "unreadable": its picture is a 404, and its `config.yaml` link opens in the Inspector and gets Hermes's 403. |
| The Inspector's Screen, Preview and Changes failures (§10.3) | `POST /api/mock/inspector/screen` (`evict`, `stop`, `uninstall`), `…/dev {running: false}` and `…/gh` on `backend.py` (development.md). |
| Plugins missing, old or refused (§11, §13) | `Tools/mock-hermes/app_plugins.py`, `plugin_hub.py`, `push.py` and `widgets.py` scenarios (development.md). |
| Setup states (§14) | `POST /api/mock/onboarding` and `-HERMES_SETUP` (development.md); `setup.py` answers each setup read. |

### 17.2 Adding or changing an error

A new error, or a change to one, is done when:

1. It has a row in the right family with a new ID, and the code that throws or shows it cites
   `docs/errors.md §n <id>` in a comment.
2. Its type keeps the cause: a `HermesError` case (or `Problem`, §2.1) with the parts from §2.1,
   never a sentence wrapped in `invalidResponse`, and never a `try?` where the person did
   something (§15).
3. It shows on the surfaces in §2.3 with its headline, its short cause where space is tight, and
   its fix and actions where there's room. Copy Details includes the domain and code, never a
   key, a token or a URL with credentials.
4. The checks it needs from §3 run on every path that can show it.
5. The mock can produce it, in the same change (AGENTS.md), shaped like the real Hermes answer.
6. It has a test in `Packages/HermesKit/Tests` for its mapping (error in, row out), and it has
   been seen on iPhone, iPad and Mac against the mock, in light and dark, with VoiceOver reading
   the headline and the fix.
7. This doc is updated: its row moves from "Today" to the target, and §4 and §15 drop it when
   it's fixed.
