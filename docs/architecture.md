# How Hermes is built

## The pieces

```
project.yml               XcodeGen spec: one multiplatform app target (iOS + macOS) and three iOS extensions
App/                      The SwiftUI app
  Model/                  AppModel (gateways), BotWorkspace (one per gateway), BotRoster (Bot Mode),
                          ConversationModel (the turn engine for chats and Bot Chats), Inspector, Board, …
  Views/                  One folder per area: Chat, Composer, Sidebar, Bots, Board, Inspector, Settings, …
  Design/                 Theme, the Hermes wing mark, Bot faces, Metal shaders, shared components
Packages/HermesKit/       Swift package, no UI
  HermesKit               Gateway and backend clients, the JSON-RPC socket, models, transcript folding,
                          the live-turn reducer, Bot Mode, pairing links, link and preview safety
  HermesPush              Push crypto, notices, notification categories, Live Activity state
                          (shared with the extensions, so it stays small)
  HermesMarkdown          swift-markdown → render tree, code highlighting
Packages/HermesMacSupport Sparkle updates (Mac only)
Push/                     The app's push layer, Notification Service and Content extensions, widget
Relay/                    The push relay (Convex + Vercel)
Tools/mock-hermes/        Stdlib-only mocks: the gateway (server.py) and the backend (backend.py)
Tools/hermes-app-push/    The Hermes Agent plugin that sends notices to the relay
Tools/hermes-app-widgets/ The Hermes Agent plugin for widgets agents send to the app (in progress)
Tools/IconGen/            Renders the app icons from the same path the UI draws
```

## Talking to Hermes Agent

The API contract was taken from the Hermes Agent source, not guessed. Hermes has two servers, and
the app speaks to both:

- **The gateway** (`hermes gateway` with the API server on, port 8642): sessions, models, tasks,
  skills and agent turns. Text turns run as detached `/v1/runs`, so leaving the app doesn't stop
  the agent; the app re-attaches to the event stream (`last_seq` replay) when it comes back. SSE
  framings differ per route, session-stream disconnects cancel the turn while runs survive them,
  images are stored only as placeholders (the app keeps its own copy), and compression can rotate a
  session's id mid-turn.
- **The backend** (`hermes serve`, what Hermes Desktop and the dashboard use): Bot Mode, projects,
  helpers, the Board, memory, files and git, checkpoints, connections, and the Inspector's bridge,
  over REST and a JSON-RPC WebSocket (`/api/ws`). Chats start as the gateway's desktop platform so
  Hermes has its Inspector tools.

Bot Mode signs in to the backend in one of three ways: **Automatic** reads the token a local,
ungated backend puts in its start page (Hermes Desktop's way), **Session token** takes a pasted
token, and **Password** (Username & password on the Mac) keeps a gated backend's session cookies
in the Keychain and refreshes them. Edit Gateway offers only the ones the backend's
`/api/status` lists (`BackendCheck`).

## Pairing another device

A connected gateway's **Pair a Device…** shows a QR code holding a
`hermesapp://connect?v=1&gateway=…&key=…&backend=…&signin=…` link (`PairingLink`; Debug builds also
answer `hermesapp-dev` links). It carries the gateway's API key, so it stays frosted until **Show Code** and hides
again when the app leaves the front. A session token travels only for token sign-in; cookies never
do, and a password-gated backend asks for its password on the new device. Loopback addresses can't
pair: use the machine's Tailscale or network address.

Opening a link always asks first, shows the full address, and warns about plain HTTP over the
internet or a name that a saved gateway already uses at another address.

## Push notifications

Hermes Agent can't talk to Apple's push service, so a gateway plugin seals each notice for each
device and sends it through a relay. The plugin runs in the person's Hermes, installed in the root
and every profile ([plugins.md](plugins.md)):

```
gateway plugin (Tools/hermes-app-push)
  ──HTTPS──▶ push relay (Relay/; holds the APNs key, sees no content)
  ──APNs──▶ Notification Service Extension (decrypts) ▶ notification / Live Activity
```

Each notice is sealed with X25519, HKDF and ChaCha20-Poly1305 for the device's key, which never
leaves its Keychain; the relay only sees routing fields and an encrypted envelope. Approvals in a
notification need Face ID or the passcode, offer Allow only for a command the notification shows
whole, and never for one Hermes's safety check flagged.

App side: `Push/` and `Packages/HermesKit/Sources/HermesPush`. The iPhone and iPad app embeds three
extensions (service, content, widget) sharing an App Group. The Mac uses local notifications only;
its one extension is the Share menu's ([composer.md](composer.md) §8.6).

## Safety rules the code keeps

The gateway is trusted; what flows through it isn't. Pages Hermes read, project files, tool output
and other Bots' messages can all carry injected instructions, so:

- links from chats, results and the Board open only web pages and mail (`WebLink`);
- pictures in replies from the internet wait for a tap;
- approval text shows invisible and reordering characters as their codes (`VisibleText`), and
  answers go to the request the person saw;
- Preview pages read only the folder of the file they opened, and pages on the device's own network
  open only when the person says so;
- HTML artifacts run with no network unless the person allows it;
- a Bot's key and Bot Mode sign-in are read only for the addresses they were saved for, checked
  against the Keychain at each read;
- keys live in the Keychain on this device only, never follow a redirect, and never reach a log;
- every request and socket that carries a key, token or ticket to the gateway runs on a session
  with `SameOriginRedirects`, never `URLSession.shared`: a redirect to another host or port, or
  from https down to http, isn't followed. A WebSocket's upgrade counts too (ws as http, wss as
  https), so the Board's live events and the Bot Screen open on the backend's own session
  (`BackendClient.boardEvents`, `displaySocket`) and their token or ticket stays with the gateway;
- every other session the app opens uses `SameOriginRedirects` too, keyless or not: remote
  pictures (`RemotePicture`, drawn by `RemoteImage`: a reply's, a sent message's, a widget's, a
  Bot's photo, an app's logo), the health checks (`HermesClient.probeSession`) and the Mac's look
  for a local Hermes (`MacWelcome`). A picture allowed from one host, by itself or after a tap,
  stays on that host. Two sessions follow redirects to another host, both for fixed public
  files that carry nothing from the app: the plugin catalog feed (`PluginHubModel`), whose
  published address answers 301 to where its docs are hosted, and the Mac's updates (Sparkle, in
  `HermesMacSupport`), whose appcast and downloads GitHub serves from its release-asset host and
  which Sparkle trusts by their EdDSA signature, not by where they're hosted.

## Windows and scenes

Hermes has one main window (`WindowGroup(id: HermesApp.mainWindow)`). How many of it a person
gets depends on the device, and only New Window ever asks for another
(`SceneActivation` in HermesKit decides it, and its tests cover every way in):

- **iPhone.** One window, and no New Window: the command shows only where
  `UIApplication.supportsMultipleScenes` is true, which an iPhone without a second display never
  is. That is a capability the system reports, not a check of the device model, so Hermes never
  decides by idiom, orientation or screen. On the iPhone 17 Pro simulator (iOS 27.2) the command
  is hidden, and a request made anyway is refused as not supported on the device.
- **iPad.** As many windows as the person opens. New Window (⌥⌘N with a hardware keyboard) asks
  UIKit for another main window (`UIApplication.activateSceneSession(for:errorHandler:)` with a
  `.windowApplication` request), and the system places it. On the iPad Pro 13-inch simulator
  (iOS 27.2) it opened full screen in front with a new chat, and the earlier window stayed in the
  app switcher. That simulator granted every request; a refusal there would show the iPhone Duo
  notice below until the design adds a line that names no device.
- **iPhone Duo.** New Window shows on both displays. On the iPhone Duo simulator (iOS 27.1) the
  system grants the request on both: folded or unfolded, the new window opens full screen in
  front, and the earlier one stays in the app switcher; the unfolded display showed no two
  windows side by side.
  The system offers no signal before a request that a display can't take a window, so Hermes
  asks and answers what comes back. If it refuses, Hermes stays in this window and says "Open
  iPhone Duo to use a second window" for 4 s (`duoOuterNewWindow`, 12 pt above the composer, read
  out by VoiceOver). The notice never appears when the system grants the window, and on the
  simulator it never refused one, so the notice shows only on a refusal (`UISceneErrorCode`
  `requestDenied` or `multipleScenesNotSupported`). No iOS request carries content to open, so
  the design's "Opened in this window" (`duoOuterOpenedHere`) isn't built. Not verified on
  hardware.
- **Mac.** `openWindow(id:)` as before: a Mac always has room for another window. The Inspector,
  Talk and Settings windows exist only there. Not re-verified by the iPhone Duo work.

SwiftUI's `openWindow` has no error on iOS, so a refused request would vanish without a word;
that is why iOS goes through UIKit's request and its error handler, which maps
`UISceneErrorDomain`'s codes to refused or unsupported and hops back to the main actor before
showing the notice.

Opening Hermes never adds a window. Launch and coming back from the background restore the window
that was there, a link or a widget (which arrives as a `hermesapp://` link) opens in the window
that's open, and a tapped notification opens in place through `PushCenter`. On the iPhone 17 Pro
and iPad Pro 13-inch simulators (iOS 27.2) and the iPhone Duo simulator (iOS 27.1), launching,
coming back, opening a link and opening a notification each left one window, and the system logged
no new scene request.
