# Changelog

Hermes is in **public beta**. Every build is version 1.0, numbered by when it was built
(`yyMMddHHmm`, UTC: build 2610201548 was made on October 20, 2026 at 15:48). iPhone and iPad builds
arrive through [TestFlight](https://testflight.apple.com/join/CVhbq8Ur); Mac builds update
themselves and are listed on [hermes-releases](https://github.com/vburojevic/hermes-releases/releases).
Each build also has a [release here](https://github.com/vburojevic/hermes/releases), marked pre-release
while Hermes is in beta. More about Hermes at [hermesapp.dev](https://hermesapp.dev).

## 1.0 beta

The first public beta, for iPhone, iPad and Mac.

- **Chat with your own Hermes Agent**, with a live timeline of every search, command, file change
  and helper; steer it or queue a follow-up while it works. Turns keep running when you leave.
- **Approvals you can read**: every command shown exactly as it will run, answered in the app, from
  a notification, the Lock Screen or the Dynamic Island.
- **Bots** (Hermes profiles) with their own faces, memory, routines and one chat that never resets,
  plus group chats where they work together.
- **Projects, the Board and the Inspector**: chats by folder and branch, a kanban Hermes works
  through on its own, and a panel beside the chat with live previews, files, diffs, the terminal
  and the team of helpers. Undo any turn that changed files.
- **Widgets in replies**: cards for the day at a glance, forms, checklists and approvals, answered
  with a tap.
- **Voice**: Talk (hands-free calls in each Bot's own voice, "Hey Hermes", the Lock Screen), voice
  messages, dictation and Listen.
- **Memory and what Hermes learned**: edit what it remembers, and see the skills it wrote for itself.
- **Settings → Setup** shows every feature's state and fixes what it can, including installing the
  app's Hermes plugins and updating Hermes Agent.
- **Privacy and security**: no account and no tracking, keys in the Keychain, end-to-end encrypted
  notifications, pairing links only Hermes opens, and content that can't approve commands or reach
  your network.

### Build 2612211527 (December 21, 2026)

- **Bot Mode:** reload updated session tokens and verify Tailscale Webapp tokens when pairing (#426)

### Build 2612211344 (December 21, 2026)

- **Notifications:** a Live Activity link that leaves the window where it is no longer stops it from reopening where it was (#417)
- **Voice:** save live voice settings and per-engine keys via PUT /api/config instead of config.set (#418)
- **Chat:** use session.mutate for model switches and pass profile on reasoning and yolo settings (#419)

### Build 2612211116 (December 21, 2026)

- **Bot Mode:** Edit Gateway classifies WebSocket sign-in refusals like live connections
- **Bot Mode:** stop an early WebSocket rejection from hanging connection setup
- **Bots:** a window that reopens a deleted Bot's chat shows the list instead (#404)
- **Relay:** update vite to 8.4.4 in Relay/package-lock.json
- **Chat:** a reply page or SVG picture draws again after its network blocker fails to compile once
- **Chat:** an approval at the largest text sizes settles into the dock at once instead of redrawing the chat for half a minute (#415)
- **Chat:** keep the Mac chat smooth while a sent message glides to the top (#401)
- **Chat:** a busy or restarting Hermes asks you to try again, not to send again, when it refuses your answer to an approval or question (#343)
- **Chat:** copy individual quotes and list items with a quiet zero-reflow receipt (#367)
- **Chat:** surface file changes, failures, and steer messages clearly with a unified motion contract (#375)
- **Share:** Set Up in the Mac share sheet opens Settings when Hermes has a gateway (#414)
- **Voice:** previews play every voice they can, and picked or cleared voices take effect at once (#407)
- **Voice:** run live voice calls on GPT-Live, Grok, Gemini and ElevenLabs from Hermes (#370)
- **Talk:** on the Mac a call always shows in its window, the pill or the Dock (#410)
- **Widgets:** the Bot widget's reply line on the Lock Screen stays hidden until you unlock (#340)
- **Widgets:** scrub chart values in a fixed headline slot without layout shift (#365)
- **Widgets:** pin charts, agendas and results to their chat and jump back to the source turn (#413)
- **Composer:** unify bottom model and effort anchor and add skill tray arrival cue (#368)
- **Tasks:** separate failed delivery from job execution, show explicit timezones, and stage sanitized repair drafts (#377)
- **Onboarding:** show a one-time Bot arrival encore after pairing across iPhone, iPad, and Mac (#378)
- **Inspector:** Mac keyboard focus, ⌘K result actions and detachable result tabs (#408)

### Build 2612200650 (December 20, 2026)

- **Bot Mode:** reconnects by itself after the gateway stalls, instead of saying it isn't running until Retry (#391)

### Build 2612191706 (December 19, 2026)

- **Pairing:** Bot Mode pairs over Tailscale with its session token, and Edit Gateway finds the backend (#387)

### Build 2612191455 (December 19, 2026)

- **Settings:** gateway sheets open over Settings, and two sheets fit the largest text (#382)
- **Pairing:** Pair a Device finds a gateway shared with Tailscale Serve and says when Hermes isn't running (#384)

### Build 2612191042 (December 19, 2026)

- **Performance:** reuse Bot session mappings when preparing unread badge lists
- **Talk:** the Bot's voice plays for every reply, even when the gateway's voice stalls, sends nothing or fails
- **Perf:** measure real 60/120 Hz presentation hitching and DEBUG send-to-settled signposts
- **Pairing:** pair an iPhone over Tailscale, fix Pair a Device in Settings and the tour on iPhone Duo (#381)

### Build 2612172036 (December 17, 2026)

- **Share:** the Mac release puts Hermes in the Share menu
- **Chat:** long replies with lists, quotes, tables and math stream without slowing down
- **Chat:** a long reply and its thinking stream with fewer redraws, so the chat stays smooth while Hermes writes
- **Onboarding:** What's New opens once after each update, with the changes in every build since the last one you saw
- **Settings:** Version History lists every build, newest first, under About on iPhone and iPad and General on the Mac
- **Mac:** Hermes → What's New… opens Version History at the current build
- **Security:** update Sparkle to 2.11.0 for Mac updates
- **Inbox:** sidebar updates, typing, and chat switching stay fast without redrawing unchanged rows
- **Notifications:** Bot pushes, Live Activities, and reopening stay on Bots when a gateway has no key
- **Performance:** faster cold launch, batched Keychain reads, and off-main networking
- **Performance:** on iPad going back to the last chat is instant, and chats start less work
- **Performance:** Mac replies with pictures, code files, widgets and the Bot's screen use less work
- **Performance:** scrolling past math, diagrams, widget cards and inbox rows no longer redoes their work
- **Performance:** cut idle CPU wakeups, background polling churn, and hidden animation drain
- **Performance:** bound chat and cache memory, close WebKit and observer leaks, and isolate per-Bot sidebar updates
- **Performance:** index away badge deduplication instead of pairwise scanning
- **Markdown:** a link whose reference label wraps onto a second line shows as a link while the reply streams
- **Bot Mode:** recover macOS loopback sign-in after Hermes 1.0+ restarts and stop pre-accept socket loops

### Build 2612141507 (December 14, 2026)

- **Inbox:** chats you open in the app stay under This App
- **Inbox:** filter Bots and answer simple Needs You requests from the list, told only once Hermes has the answer
- **Inbox:** a chat left open while Hermes is away shows its news on its row, the counts and the badge, and the badge keeps news still being counted
- **Talk:** a quiet sound while Hermes works, and saying goodbye ends the call
- **Bots:** Compact Chat works in Bot Chats on Hermes 1.0
- **Bots:** the roster groups Bots into the sections set in Hermes Desktop, and each section folds
- **Bots:** a Bot's chat can be archived on Hermes and started fresh, from its menu or a reply that keeps failing
- **Bots:** a Bot keeps several chats, with New Chat and its other chats under it in the Bots list
- **Skills:** see skills that are off and turn them on or off
- **Up Next:** queued messages have Edit and Remove on their rows
- **Chat:** files Hermes sends show as pictures and links that open in the Inspector, with Save, Share and Quick Look
- **Chat:** boards from Hermes Desktop show as their text instead of a raw tag
- **Notifications:** a gateway row with push on always opens its page, and offers the Board work update only when there is one
- **Notifications:** a long-pressed card fill or memory save reads as words, and a cut command is labeled Preview
- **Share:** at the largest text sizes the file card stacks its name over the Too large tag
- **Share:** the Mac Share menu sends files, links and text to a Bot or chat in Hermes
- **Development:** a launch flag opens a group chat's notice, as a tap would
- **Widgets:** the app tells Hermes it draws formulas, diagrams, SVGs, pages, link cards, videos, documents and files
- **Widgets:** the app installs widgets plugin 1.7.0, so Hermes sends formulas, diagrams and link cards
- **Widgets:** a Bot widget for the Home Screen and the Lock Screen
- **Setup:** connection checks keep their answers whole in optimized builds
- **Access:** gateways send extra headers you add, like Hermes Desktop
- **Plugins:** the app installs push plugin 1.5.0 for Live Activity Board work and helper counts

### Build 2612120704 (December 12, 2026)

- **Push:** open incomplete approval previews in the app
- **Bots:** message a Bot from the Home Screen's quick actions
- **Setup:** show gateway relay status and warn before restarting active chats
- **Mac:** smoother panel transitions, lower streaming CPU, and bounded chat memory
- **Mac:** keep the Routines toolbar button stable when resizing a narrow window
- **Chat:** explain gateway storage, draining, and thread-move refusals in plain words
- **Group chats:** edit members mid-chat, view reply tools, track teammates, and discard stopped turns
- **Chats:** add subtle row separators and a running indicator rail

### Build 2612110204 (December 11, 2026)

- **Duo:** sheets open in the book's right half, the outer display's sheets use the side bar, VoiceOver reads times in full, and sidebar states and the footer stop covering rows
- **Duo:** a Bot's chat keeps its title bar, and the Inspector opens as a column beside the chat even with the sidebar showing
- **Setup:** Check Again tries a refused Bot Mode sign-in again
- **Chat:** answering an approval in a chat with pictures reaches Hermes, and says so when it can't
- **Bot Mode:** a failed reply says the provider's own words instead of "unknown"

### Build 2612101442 (December 10, 2026)

- **Errors:** every failure is diagnosed step by step and explained with its real cause and fix
- **Errors:** approvals, helpers, processes, models and commands say what went wrong, why and how to fix it
- **Inspector:** a localhost page that is offline, times out or can't be found says why instead of blaming the dev server
- **Voice:** a Talk turn Hermes couldn't transcribe gives Hermes's refusal, and later words let it go
- **Chat:** a failed reply says why once, and Hermes's refusal shows hidden characters in Up Next
- **Connections:** a gateway, pairing, setup or Bot Mode failure says what happened, why and the fix
- **Relay:** update ws to 8.23.1 through convex 1.51.2
- **Bot Mode:** a refused sign-in stops reconnecting until Check Again or a new sign-in
- **Connecting:** a key the Keychain can't read right now no longer shows as missing, and connects once it can
- **Plugins:** the app moves push to 1.4.10 and widgets to 1.6.1, which read chats through Hermes's storage interface
- **Talk:** saying stop interrupts a reply when the gateway transcribes

### Build 2612100354 (December 10, 2026)

- **Plugins:** push and widgets run on Hermes Agent 1.0.0 without the old session store

### Build 2612092311 (December 9, 2026)

- **iPhone and iPad:** Settings and the sidebar follow the window's size, and key hints a hardware keyboard
- **Windows:** New Window shows only where Hermes can have a second window, and says so when the system refuses one
- **iPhone Duo:** toolbars stand on the side in Back, pinned, then the rest order, with a symbol on every button
- **iPhone Duo:** Talk and the Inspector fit each pose, and full-screen views run under the side bar
- **Chat:** the composer and bottom bars stay clear of iPhone Duo's fold
- **Chat:** on iPhone Duo a short bar shows one More and the Inspector by name
- **Chat:** answering a Bot's question on Hermes v1 no longer comes back with not_found
- **Widgets:** grids stay even across iPhone Duo's fold
- **Groups:** group chats always show in the chat list, and an older Hermes says to update it
- **Connections:** a gateway whose name can't be found says so, with the fix for a tailnet name

### Build 2612031310 (December 3, 2026)

- **Bot Mode:** Messages reach the secondary Bot you selected
- **Bot Mode:** Photos arrive with the message you send
- **Bot Mode:** Stop interrupts the running turn without dropping queued messages
- **Bot Mode:** on Hermes 0.23 the app asks for the session token instead of showing Bots offline

### Build 2612020902 (December 2, 2026)

- **Sidebar:** switching between Chats and Bots on the Mac no longer rebuilds the whole list
- **Notifications:** Stop Notifications stays stopped on iPhone and iPad until you set them up again
- **Notifications:** the push plugin's checks work on Hermes Agent 0.23.3 and newer
- **Notifications:** tapping a Live Activity opens its chat
- **Notifications:** Stop Notifications on the Mac stays stopped until Set Up
- **Notifications:** Check Again on an offline gateway reconnects right away
- **Notifications:** answering from a notification works on Hermes Agent 0.23
- **Tooling:** CI checks, releases and the build recipes use at most half the Mac's cores
- **Bot Mode:** signing in works with a gateway Webapp
- **Bot Mode:** chats send again on Hermes Agent 0.23.3 and newer
- **Bot Mode:** a brief sign-in hiccup on an Automatic link no longer shows the refused banner
- **Chat:** your answers to Hermes's questions stay next to them after a reload
- **Chat:** the composer says where your words go while Hermes asks a question
- **Bots:** a Bot Chat's title says when the Bot needs you
- **Bots:** a Bot Chat shows the Bot's Board cards
- **Bot Chat:** command approvals work on Hermes Agent 0.23
- **Bot Chat:** a chat catches up after a reconnect on Hermes Agent 0.23

### Build 2611240800 (November 24, 2026)

- **Mac:** Hermes and Hermes Dev keep their own outbox, Up Next, waiting chats and caches
- **Setup:** the Bot Mode warning card shows its orange Not set up label again
- **Setup:** the update's card and page, the provider key sheet and Bot Mode's Checking line match the design
- **Setup:** ⌘R checks again on the Mac instead of reloading the chat behind
- **Setup:** ⌘R checks again on a feature's page too, not only the Setup list
- **Memory:** VoiceOver reads the Memory tab you touch, About You or Hermes's Notes
- **Board:** the Board reads clearly at every text size on iPhone, iPad and Mac
- **Tasks:** tasks read clearly at every text size on iPhone, iPad and Mac
- **Projects:** projects and their chats read clearly at every text size on iPhone, iPad and Mac
- **Projects:** on the Mac, the arrow keys move through a project's chats and Return opens one
- **Projects:** archiving, restoring, deleting a project and adding a folder say when they fail
- **Settings:** Voice & Audio and Notifications match the design in every state
- **Sidebar:** the Mac's priority notice and connection line grow with text size
- **Chat:** VoiceOver keeps reading upward when earlier messages come in
- **Chat:** VoiceOver lands on every reply, up to the first message, when earlier messages come in
- **Chat:** a reply can quote up to three passages, each removable, and sends them in order
- **Chat:** a reply sent while Hermes works keeps its quotes and clears the reply bar
- **Chat:** a queued message edited down to a picture keeps its quotes in the reply bar
- **Chat:** VoiceOver says which of several quotes each reply bar row and its remove button is
- **Chat:** VoiceOver reads every quote of a sent reply, in order
- **Chat:** VoiceOver reads a quoted queued message without a doubled period
- **Chat:** VoiceOver reads the quote limit note as one line, without an Info glyph
- **Chat:** on iPhone and iPad, words selected in a reply quote into the composer from Reply
- **Chat:** a quote set aside for an edit that finds the bar full shows the limit note
- **Chat:** on the Mac, switching between a chat and a Bot's chat no longer rebuilds the toolbar
- **Groups:** a group chat shows its messages as soon as it opens
- **Connections:** your own replies no longer make Hermes say the Mac is busy, and busy clears by itself
- **Listen:** the speed button changes a reply's speed at once and starts at your Settings speed
- **Badge:** on the Mac, the Dock badge counts unread chats again instead of dropping to 0
- **Inbox:** a chat's row decides its draft by the same rule as a Bot's row

### Build 2611190410 (November 19, 2026)

- **Chat:** each message tells Hermes which app and device sent it, so replies fit the screen
- **Chat:** a message sent with a photo shows only your words, not the notes Hermes adds for the model
- **Chat:** a chat started with a photo lists your words, however Hermes cut its preview
- **Chat:** a setting keeps the chat at the bottom when you send
- **Chat:** a reply always shows as a chat message, never inside the thinking section
- **Plugins:** the app updates the widgets plugin by itself, asking for no new access, so Hermes knows which app and device sent each turn
- **Notifications:** tapping a reply opens the chat it came from, not the Bot
- **Notifications:** replying to or opening a notice goes by its chat, never by the profile that ran it
- **Notifications:** a chat open in any window counts as seen
- **Mac:** words on question and approval cards can be selected and copied
- **Mac:** each window keeps its own gateway, so two windows can show two gateways
- **Mac:** one drag selects across a whole reply, and Cmd-A selects all of it
- **Mac:** the window can be made narrow, and the sidebar and inspector step aside when it is
- **Mac:** select words in a reply and Reply quotes them in one step
- **Mac:** the View menu has Chats, Bots, Tasks, Skills, Board and Filter again
- **Bot Mode:** Edit Gateway checks the address and offers only the sign-ins it accepts
- **Search:** the empty state names what the field shows, also after VoiceOver or Voice Control sets it on the Mac
- **Widgets:** pictures and videos in a card open full screen

### Build 2611170727 (November 17, 2026)

- **Bots:** a group chat's row shows its newest message and when it came
- **iPhone:** the chat list shows which gateway you're on and switches it in one tap
- **Sidebar:** the gateway menu's last row reads Edit Gateways… and fits on one line
- **Sidebar:** on iPhone the connection line under the gateway name reads in full at the largest text sizes
- **Projects:** on iPhone, a chat or the Board opened again after Back from a project stays open
- **Chat:** reading back on the Mac keeps the screen still while earlier messages come in
- **Chat:** code blocks and tables that fit the reply no longer scroll sideways, so scrolling back through a long chat is lighter
- **Launch:** Bot faces measure their outlines off the main thread while the app opens
- **Chats:** a streaming chat's row switches its newest words in place, so the Mac draws far less while a reply streams

### Build 2611160232 (November 16, 2026)

- **Widgets:** pictures a Bot keeps on its gateway show in the widget
- **Widgets:** a routine that types a widget into its report shows the card instead of code
- **Widgets:** a widget that can't show keeps its place and the reply around it stays
- **Widgets:** a widget that stops halfway shows "Couldn't show this card" in its place, never raw JSON
- **Widgets:** cards show where their data comes from, sliders their glyph, and counts and due dates read naturally
- **Chat:** the jump pill counts every new message and takes you to the first of them
- **Chat:** a finished background process's notice never shows as your message while Hermes answers it
- **Chat:** a reply that finished while you were away shows instead of an endless thinking timer
- **Chat:** a turn started elsewhere or a send whose answer never came ends from the stored chat when the socket goes quiet
- **Chat:** a long approval card you scrolled stays where you left it when the keyboard or composer changes its room
- **Chat:** an approval card no longer leaves the composer's bar blank on iOS 26
- **Chat:** a long approval card scrolls under the top bar so the composer stays on screen when the phone is turned
- **Chat:** a Reply swipe on a message follows your finger from where it touched down
- **Navigation:** on iPhone the chat list is the first screen and a chat opens on top of it; iPad and Mac use the system sidebar
- **Navigation:** on iPad the sidebar keeps its header, footer and the open chat's highlight
- **Navigation:** on iPhone, deleting or archiving the open chat goes back to the chat list
- **Navigation:** iPhone opens on the chat list when you left it there
- **Accessibility:** VoiceOver offers each chat row's actions once on iPhone and iPad
- **Chats:** the end of a filtered list keeps loading older chats while it stays on screen
- **Chats:** VoiceOver stays on the row you were reading when a reply arrives
- **Chats:** the list starts with this app's recent chats; other platforms and scheduled runs are a filter away
- **Chats:** scheduled runs stay out of the chat list, and empty runs show nowhere
- **Chats:** a chat you went back from on iPhone shows what came in since, group chats included
- **Bots:** a group chat's badge counts every new message, however long the chat has run
- **Bots:** a Bot's photo no longer goes blank after you move around
- **Plugins:** the app installs the widgets plugin that draws a routine's widget
- **Plugins:** a version of Hermes that can't sync hidden plugins no longer counts as something to set up
- **Plugins:** plugins you hide from Suggested stay hidden on all your devices
- **Plugins:** the app updates the widgets plugin so cards show where their data comes from and counts read naturally
- **Composer:** recording a second voice message no longer crashes as transcription starts
- **Composer:** files and PDFs attach and send again, and a refused file says why
- **Composer:** typing with Pinyin and other input methods keeps the word you're composing and your place
- **Board:** live updates no longer crash when the connection check answers twice
- **Skills:** opening a skill shows the skill instead of the list again
- **Talk:** the call summary collapses when you tap it
- **Memory:** setting up a provider no longer crashes on a repeated field
- **Connections:** reach a gateway behind an access gateway with a service token, and Hermes's key still on
- **Connections:** a preview leaves the access token behind when it leaves the gateway
- **Connections:** reach a gateway behind a proxy that asks for a client certificate
- **Connections:** a certificate from an issuing CA is sent with its chain, and checking another certificate asks the proxy again
- **Connections:** a certificate refusal keeps the connection checking, so a drop that looked like one reconnects
- **Connections:** sign in to a gateway's access gateway in the app, and a chat picks up where it left off after signing in again
- **Connections:** signing in again from Edit Gateway picks up a waiting chat, and Bot Mode waits for the sign-in instead of retrying
- **Connections:** a Bot chat and the Bots list offer Sign In when the access sign-in runs out
- **Connections:** Edit Gateway keeps a sign-in made on the Access page on iPhone and iPad
- **Connections:** a Bot chat no longer says Reconnecting while it waits for the access sign-in
- **Push:** the app installs plugin 1.4.9, which runs on a Windows gateway host
- **Projects:** a chat's menu in a project can archive it, with Undo, and mark it read, pin it or mute it
- **Projects:** swipe a project's chat to archive or mute it, as in the chat list
- **Projects:** a muted chat shows the slashed bell before its time in its lane, as in the chat list

### Build 2611080939 (November 8, 2026)

- **Chat:** bullets, code blocks and tables fade in at the stream's pace while a reply writes
- **Chat:** reply blocks stay visible when Reduce Motion is turned off mid-reply
- **Chat:** scrolling back through a long chat holds fewer rows, so it scrolls smoother and uses less memory
- **Tasks:** on iPad the sidebar button sits top left, as in a chat
- **Tasks:** the list fills in when the gateway connects after Tasks opened
- **Sidebar:** a cold launch opens on your chats instead of filling them in a moment later
- **Search:** a result opens its chat on the match about 0.6 s sooner
- **Composer:** buttons grow with the largest text sizes

### Build 2611071344 (November 7, 2026)

- **Settings:** the gateway row fits at every text size, and rows read in sentence case
- **Accessibility:** at the largest text sizes Bots, the sidebar, the Board and chat stack and scale instead of clipping
- **iPad and Mac:** portrait chats and Tasks run full width, and a plugin link opens the Mac Settings window
- **Chat:** very long replies stream without re-parsing their finished Markdown
- **Chat:** a streaming reply no longer lays out the whole chat again on every update

### Build 2611071010 (November 7, 2026)

- **Voice:** the microphone keeps working when headphones connect or the sound route changes
- **Listen:** reading a reply aloud no longer crashes on iOS 26 and macOS 26
- **Chat:** a message Hermes held comes back to Up Next when Hermes lets the chat go while you're away

### Build 2611070707 (November 7, 2026)

- **Chats:** another device switching a chat back to an earlier model is followed too

### Build 2611020545 (November 2, 2026)

- **Connections:** pictures, health checks and the plugin catalog never follow a redirect to another server
- **Bots:** a Bot made since the last launch isn't reported missing while the live list loads

### Build 2611020415 (November 2, 2026)

- **Skills:** add the App Store Connect CLI skills to the project (#92)
- **Skills:** add the Apple tool skills to the project (#93)
- **Skills:** keep machine-specific Claude Code config out of the repo (#95)
- **Connections:** Board live updates and the Bot Screen never follow a redirect to another server
- **Chat:** quoting a reply keeps the chat where it is
- **Talk:** a call started from outside the app shows it is waiting for Bot Mode
- **Composer:** + and Send stay on screen at the largest text sizes

### Build 2610292317 (October 29, 2026)

- **Composer:** the "/" menu with the keyboard up stays clear of the top bar, the jump pill included
- **Mac:** the selected Chats or Bots tab stays readable in Dark Mode with Increase Contrast
- **Mac:** status tags and red and orange text stay readable with Increase Contrast
- **Mac:** a selected sidebar row's status line stays readable in Dark Mode with Increase Contrast
- **Mac:** status tags on a selected task card stay readable with Increase Contrast
- **Mac:** information tags keep their usual tint with Increase Contrast in light, like the other status tags

### Build 2610292114 (October 29, 2026)

- **Chat:** a model fallback shows once per switch, and "Primary model restored" no longer starts every message

### Build 2610291901 (October 29, 2026)

- **Chat:** a question card's countdown follows Hermes's deadline once a late event brings it forward
- **Chat:** on the Mac, scrolling a reply sideways quotes it, as a swipe does on iPhone
- **Bots:** a Bot's key and sign-in are only read for the addresses they were saved for

### Build 2610281337 (October 28, 2026)

- **Notifications:** the badge reads 0 once every chat is read and nothing waits on you
- **Notifications:** Hermes App Push updates to 1.4.8, so the badge never counts a request nobody can answer

### Build 2610271627 (October 27, 2026)

- **Mac:** clicking a project, chat or Bot in search results that's already selected shows its screen again
- **Chat:** a question that reached the app late and timed out says Hermes stopped waiting
- **Notifications:** unread counts count messages, never a background process's heartbeats or the silence that answers them

### Build 2610271033 (October 27, 2026)

- **Chat:** an approval answered on another device or timed out comes off a reply's card at once
- **Chat:** stopping a reply takes its approval card down without saying another device answered
- **Mac:** a selected Bot or chat always shows under its row after a launch, and clicking the selected row shows it again
- **Search:** a result's time is its chat's last message, as on the chat's row
- **Projects:** a project's time and place are its chats' newest message, not Hermes' last activity

### Build 2610270830 (October 27, 2026)

- **Settings:** removing a gateway never crashes, and its Preview and browser data still go

### Build 2610270630 (October 27, 2026)

- **Bots:** a Bot stops showing as working the moment its chat settles the turn

### Build 2610270409 (October 27, 2026)

- **Chat:** a stopped reply stays stopped after a relaunch, and a chat over the API server finds out how its reply ended at once

### Build 2610262302 (October 26, 2026)

- **Notifications:** a chat Hermes never marked counts the same on every device, and a Mac behind other apps passes on its reads
- **Notifications:** a chat deleted or archived on another device comes off every badge
- **Notifications:** Hermes App Push updates to 1.4.7, asking first because it now hears when chats are deleted or archived
- **Bots:** a hidden Bot's news stays off the app badge and the Bots count, like a muted Bot's
- **Chat:** a question Hermes asks during a reply over the API server shows on its card and can be answered

### Build 2610261847 (October 26, 2026)

- **Chat:** a photo shows its thumbnail once Hermes has stored it, held for the next turn or sent while idle

### Build 2610261658 (October 26, 2026)

- **Chat:** a message waiting for an away gateway says "Waiting for" on the Mac and in its row, never "Thinking…"
- **Chat:** "Queued behind another turn" follows its run the same way the waiting line does

### Build 2610261454 (October 26, 2026)

- Fixes and polish.

### Build 2610261123 (October 26, 2026)

- **Group chats:** a message waiting for an away Mac is kept on the device and still goes after a relaunch
- **Chat:** every message keeps its true state: a steer the turn can't take goes next, Stop gives back what it cleared, and nothing jumps the line or goes twice
- **Chat:** over the API server a queued run says so, a refusal is never a bare code, and Stop never gives back a message Hermes may run
- **Chat:** Up Next says why each message is there and what it waits for, a queued run says so, and a refusal shows Hermes's words with Try Again
- **Chat:** a refusal sending again can't help has no Try Again, and a steer the running turn refused never reads as finished
- **Chat:** a steer Hermes carries into the next turn shows there, Up Next sends by itself once the chat is free, and a reply whose steps Hermes stopped keeping says it's still working
- **Composer:** Edit and Resend says the edit goes in a new chat and this one stays as it was
- **Up Next:** after a relaunch a chat's queue sends once it's opened, and a held message stays first while the rest go in order
- **Up Next:** a chat the app loads by itself after a relaunch keeps its queue until it's opened

### Build 2610261052 (October 26, 2026)

- **Notifications:** the app icon and Dock badge always show the true unread count
- **Notifications:** the app moves its push plugin to 1.4.6, so the badge's gateway-side fixes reach every device

### Build 2610260654 (October 26, 2026)

- **Chat:** a finished background process says what ran, how it went and how long it took, and several in a row are one line that opens to a row each

### Build 2610260628 (October 26, 2026)

- **Chat:** a message to another Bot shows what was sent, and a finished step never shows an empty box
- **Chat:** live words shimmer with a soft band of their own ink, in light and dark

### Build 2610260307 (October 26, 2026)

- **Chat:** Reload on a reply the app lost track of settles it as it ended
- **Chat:** a reply the app lost track of recovers by itself, and a message no longer vanishes from the chat after a gateway error at its end

### Build 2610252214 (October 25, 2026)

- **Chat:** Hermes refusing a message says why in its own words, and a busy gateway or a full chat limit makes it wait, never the "as many chats at once" banner
- **Chat:** a message the gateway didn't confirm is checked for in the chat, never sent a second time
- **Chat:** a message sent while Hermes is busy with a turn this device hasn't seen waits for it, and never shows as that turn or steers it

### Build 2610251952 (October 25, 2026)

- **Chat:** answering an approval over the API server reaches the gateway, so the reply goes on
- **Chat:** Send never greys out behind a turn, and a turn the app never heard end clears by itself

### Build 2610251725 (October 25, 2026)

- **Bot Chats:** Open Screen in a Bot's ··· menu opens its Screen, even in a chat with no Inspector tabs
- **Inspector:** Backspace deletes on the Bot Screen during Take Control, and keys reach it as typed
- **Voice:** a gateway signed in to xAI Grok reads replies and transcribes voice messages in its own voice, without asking for XAI_API_KEY
- **Talk:** on the loudspeaker the Bot's own words no longer come back as your turn
- **Talk:** talking over a reply never lets its next words play after it stopped
- **Talk:** every reply in a call is read aloud, not only the first
- **Chat:** a reply that re-attaches after a long drop shows every step it took while the socket was down
- **Chat:** a reply with a long code path or a wide card fits the screen

### Build 2610242018 (October 24, 2026)

- **Chats:** Mute and Archive behind a swiped row in the iPhone drawer answer a tap again
- **Chats:** on iOS 27 a muted chat's swipe offers Unmute, and a read or pinned one says so too
- **Notifications:** a push that updates the app in the background finishes on the main thread
- **Appearance:** the launch screen and the window behind Hermes follow Dark Mode explicitly
- **Bot Chats:** a Bot answers with the widget its answer calls for, so "Weather today?" gets the weather card
- **Bot Chats:** a message to another Bot says Replied, Waiting or Not delivered, with the speech bubbles
- **Bot Chats:** another Bot's message card has a smaller face and spans the chat, on a hairline only
- **Plugins:** the app installs widgets 1.3.0
- **Chat:** Show More and Show Step are ink, like every other text action in a chat
- **Chat:** a summarized chat says when Hermes summarized it, and its summary reads as plain text
- **Chat:** finished work shows a check or a warning beside each process, and its output stays readable
- **Chat:** the live header counts the running step's time, as it does thinking's
- **Chat:** a reply the app lost track of says so in its header, with Reload there
- **Changes:** "1 failed" leads the row's names line, so the row fits beside Undo on iPhone
- **Changes:** a file's row tags it New, Deleted, Renamed or Written whole
- **Changes:** Wrap Lines fills with ink when on, gaps lead with an ellipsis, and the sheet closes with ✓
- **Requests:** Deny and Allow sit beside the command in the dock, and a flagged one shows a shield
- **Mac:** the priority notice is 11 pt with Fix… in ink, and says Hermes is back at full priority after it

### Build 2610232348 (October 23, 2026)

- **Chat:** a compaction's summary is a quiet divider that opens to the summary, never a message from you
- **Chat:** what a routine, a webhook, a script or Hermes itself puts in a chat is never shown as your message
- **Chat:** a turn that used tools and wrote nothing says what it did, not a bare "Worked for 6s · 2 tools"
- **Chat:** a finished background process or helper says which and how it ended, and notices in a row are one line
- **Chat:** a turn's file edits are one Changes row, its files and full diffs a tap away
- **Bot Chats:** a message between Bots shows what was said and what came back, never an empty preview
- **Inspector:** a turn's changed files and diffs open beside the chat on the Mac and iPad

### Build 2610231809 (October 23, 2026)

- **Chats:** a row's time and place follow its last message, not an opened chat, a compaction or a Bot's routine run
- **Chats:** row times turn into Yesterday and a weekday at midnight, and older ones show their year
- **Chat:** while a question waits on its card, the line above it says "Waiting for your answer" and holds still
- **Chat:** a reply is one turn in one place: a late, lost or rejoined reply never leaves its live line behind or shows twice
- **Chat:** Hermes's self-review shows as a quiet note on the reply it reviewed, and narration stays the turn's progress
- **Requests:** a question shows whole, with its answers, while you type, and the keyboard steps aside for a new one

### Build 2610231106 (October 23, 2026)

- **Chat:** a new chat's first message waits on the device while the gateway is away, and goes when it's back
- **Voice messages:** a message without on-device words shows as audio at once, and its transcript fills in when the gateway's arrives
- **Tasks:** pause, resume, delete and a new task show at once, and settle when the gateway answers
- **Routines:** a new routine, its switch and Delete show at once, and settle when the gateway answers
- **Skills:** Keep As Is, Archive, Restore and a skill's edit show at once in What Hermes Learned
- **Apps and Tools:** switches, renames and removals show at once, and settle when the gateway answers
- **Memory:** edits, forgets, reviews and the provider show at once, and settle when the gateway answers

### Build 2610221951 (October 22, 2026)

- **Setup:** on the Mac, background priority is one line in the sidebar's footer, with Fix… and Not Now
- **Setup:** after the app's own update or restart on this Mac, Hermes goes back to full priority by itself

### Build 2610221551 (October 22, 2026)

- **Notifications:** the app icon never keeps a count you can't see
- **Plugins:** the app installs push 1.4.5
- **Talk:** noise in the room no longer cuts Hermes off; it yields as you start talking and stops on your words
- **Talk:** in a room as loud as you, the call says to tap to interrupt and offers Voice Isolation
- **Talk:** what you say after a phone call or AirPods connecting is still heard as yours
- **Talk:** an AirPods stem mute is the call's mute, and the call gets its sound back after an audio reset
- **Talk:** the Live Activity's Mute and last words keep up with the call
- **Talk:** a call gets ready without waiting on the gateway twice, and says how long it took
- **Talk:** with Realtime on iPhone and iPad, a TV or people across the room no longer cut the voice off
- **Talk:** Realtime shows Connecting until it can hear you, and a failed start lets go of its connection
- **Talk:** with a card on screen the face gets smaller, so the words have room and nothing slides under the status bar
- **Talk:** VoiceOver says each state of a call once, not at every pause in a reply
- **Talk:** a card in a call is as tall as what it shows, and a long one scrolls inside it
- **Talk:** a call the app didn't end no longer stays on the Lock Screen
- **Tools:** the Talk noise bench scores barge-in in noisy rooms on the Mac's own transcriber
- **Mac:** the window no longer lays out taller than itself while the priority notice shows

### Build 2610211907 (October 21, 2026)

- **Chat:** signing in says where your login came from, and a card fill needs your OK with Face ID
- **Chat:** a chat opened at launch shows its newest messages sooner, without waiting for the Bots' connection
- **Setup:** when an update or restart puts Hermes back at background priority, the app says so and offers to undo it
- **Notifications:** a card fill's notification only opens the chat, even before the app fills it in
- **Notifications:** older app builds can't allow a card fill from its notification either
- **Notifications:** Allow from a Live Activity or a banner answers only what this device showed
- **Plugins:** the app installs push 1.4.3
- **Plugins:** the app installs push 1.4.4
- **Appearance:** the app switcher shows Hermes in the appearance it opens in
- **Requests:** a question or approval answered on another device leaves this one too
- **Chats:** a row's last line follows its chat as a reply ends, and a launch shows every row's last message at once
- **Bot Chats:** a message sent while another Bot or a routine is using the chat waits in Up Next and says why
- **Browser:** Hermes can browse in this app, where you watch it, take over, and sign in yourself
- **Approvals:** an answer goes to the request its card showed, and Allow Everything never fills a card
- **Passwords:** secrets stay out of steps, helpers and the app switcher, and a card stays up until its answer goes
- **Preview:** a NAT64 address of a page on your network asks first too
- **Tools:** the secrets search fails closed and covers the Mac's own folders

### Build 2610211039 (October 21, 2026)

- **Passwords:** see where Hermes finds logins, unlock or lock your password managers, and add what it fills
- **Browser:** choose where Hermes browses for new chats, with your logins only after you say so
- **Chats:** an unread count beside a long activity line shows whole, never "…"
- **Notifications:** the push plugin counts only chats the app lists in a sleeping iPhone's badge
- **Unread:** the badge counts only what you can see, and reading follows what's on screen
- **Plugins:** the app installs push 1.4.2

### Build 2610210714 (October 21, 2026)

- **Mac:** a chat with a question card no longer crashes the app while its window is hidden

### Build 2610210539 (October 21, 2026)

- **Relay:** accepts badge-only pushes, so a gateway can set the app icon's count
- **Notifications:** the push plugin passes reads on to the person's other devices, with their badge
- **Notifications:** read chats leave nothing on the Lock Screen, and the badge counts unread chats
- **Notifications:** an approval with a long command in any script still reaches the phone
- **Plugins:** the app installs push 1.4.0, which passes reads on to the person's other devices
- **Plugins:** the app installs push 1.4.1
- **Questions:** a card of several questions fits the screen, a long earlier answer on one line
- **Chats:** the sidebar button and a Bot's name answer a tap again

### Build 2610202014 (October 20, 2026)

- Fixes and polish.

### Private beta

Everything that changed during the private beta, day by day.

<details>
<summary><b>October 20, 2026</b>: 26 changes</summary>

- **Board:** a hermesapp://board link opens only one of the gateway's own projects
- **Chat:** a routine delivered mid-turn no longer splits the turn in two
- **Chat:** a message whose answer was lost is never sent twice
- **Chat:** what Hermes or a Bot is doing is one line of words that shimmers, once per place
- **Chat:** a reply's pictures load by themselves only from the gateway itself
- **Chat:** replies built to be slow or deeply nested no longer freeze or stop the app
- **Commands:** the "/" menu lists what this Hermes offers, /update included, and says why one can't run
- **Composer:** menus above it stop under the top bar and scroll, keyboard up or down
- **Gateways:** a gateway's key goes only to the address the app saved it for
- **Inspector:** Preview pages can't reach this network or files outside their folder through a name or a symlink
- **Loading:** a spinner only for what you started, after half a second; lists that load show skeletons
- **Memory:** "Save to memory?" shows the whole entry; a marker in it can't hide the rest
- **Notifications:** Allow and Save show on a notification only beside the whole command or entry
- **Notifications:** a push is believed only as far as its sealed envelope says
- **Notifications:** each gateway seals to its own device key, so a notice can't pass for another
- **Pairing:** codes are hermesapp.dev universal links that only Hermes opens, details in the fragment
- **Plugins:** the app keeps push at 1.3.0, which tells Setup how the gateway's Mac runs Hermes
- **Plugins:** hermes-app-push 1.3.1 and hermes-app-widgets 1.2.1, with the security fixes
- **Plugins:** the app installs push 1.3.1 and widgets 1.2.1
- **Push plugin:** reply, room and cron text reads in one pass
- **Setup:** updating Hermes and restarting the gateway show their progress live, here and in a chat
- **Stability:** numbers and ranges from the gateway or a model no longer stop the app
- **Welcome:** on the Mac, Connect sends the .env key only to the Hermes process that recorded itself
- **Widgets:** a look-alike fence or a Bot's text can't plant a widget or swap one's terms
- **Widgets:** what you type into a card is kept on the device sealed
- **Widgets plugin:** look-alike fences, a directive's alt, names anyone can take and Discord threads

</details>

<details>
<summary><b>October 19, 2026</b>: 60 changes</summary>

- **Approvals:** an answer given while the gateway is away goes when it's back, to that request
- **Bot Chats:** a reply that repeats a routine's delivery shows only what it adds
- **Bots:** a Bot answering another Bot shows it's working, in its row, tile, face, chat and the jump pill
- **Bots:** a reconnect streams the open chat again first; a stalled socket says the Mac is busy
- **Bots:** Pin and Hide move the Bot at once
- **Chat:** a streaming reply redraws at most 15 times a second
- **Chat:** file cards from a running turn read Hermes's colored diffs
- **Chat:** files changed after a steer show after it when the turn folds
- **Chat:** a turn whose reply lands as the connection drops shows once
- **Chat:** a reply on its way never leaves an empty space under your message
- **Chat:** a flick that starts on a reply scrolls the chat; a swipe left still replies
- **Chat:** a page's zero-width spaces no longer read as "tried to give Hermes instructions"
- **Chat:** a message to a busy or away Mac shows at once and goes when it can
- **Chat list:** Archive's Undo and Mark All as Read don't wait for the gateway
- **Chats:** less main-thread work while any chat runs, and when a chat rebuilds
- **Chats:** a writing reply's line in the list drops Markdown's marks and reads only the reply's end
- **Chats:** reading far back keeps a few pages around the screen, so long chats scroll smoothly
- **Chats:** a chat of long replies opens with fewer rows and fills in by the room they take
- **Chats:** the chat list shows at once on launch, from what this device saw last
- **Connection:** a gateway too busy to answer its health check reads busy, not offline
- **Connection:** "busy" holds while the Mac is starved, and clears once it isn't
- **Group chats:** your message shows at once and goes when the Mac can take it
- **Listen:** a scheduled report reads as a brief, and every widget as its words
- **Memory:** on the Mac, a provider with a long name no longer squeezes Reset Memory… to "Re…"
- **Memory:** a provider that isn't installed installs from the app, after showing what Hermes will run
- **Models:** the model list and widget answers don't wait behind the chat list
- **Models:** the model picker opens on the list this device saw last
- **Motion:** a working Bot's dots and shimmer are played by Core Animation, not redrawn by the app
- **Notifications:** a Bot that chooses to say nothing ("[SILENT]") no longer notifies
- **Plugins:** one ask sets a gateway up for this app, and an update that needs more access waits for your Allow
- **Plugins:** the catalog, what's suggested, and what you answered, kept per gateway
- **Plugins:** Apps and Tools → Plugins is the hub: Suggested, Updates, Installed, the catalog and Hidden Suggestions
- **Plugins:** offered where they help: What's New, the checklist and Set Up Push
- **Plugins:** Turn On never skips an update that asks for more access, and the hub's pages go back where you were
- **Plugins:** hub rows with a wrapped tag meet without a pixel gap
- **Plugins:** the catalog's chips sit right under its search field
- **Plugins:** the ask's switches are switch green, not the text green
- **Plugins:** the "Missing in …" card keeps its background in dark
- **Plugins:** cards in their own Form row keep a background in dark and don't nest on the Mac
- **Plugins:** the catalog's chips run from the cards' edge to the screen's
- **Plugins:** a plugin's tag stays on its name's line when it fits
- **Push plugin:** the app installs 1.2.1, which sends no notice for a turn that says nothing
- **Search:** a result far back in a chat lands on its own message
- **Search:** chats whose title matches show at once while the gateway searches what was said
- **Settings:** on the Mac, a page opened inside a Settings tab keeps the highlight on that tab
- **Settings:** on the Mac every tab shows, whatever the pane, so the open tab is always the highlighted one
- **Setup:** Update Hermes and Turn Off ask from their own button, so on iPad the question points at it
- **Setup:** a gateway Mac that throttles Hermes says so, and the Mac app runs it at full priority
- **Setup:** the app notes whether this Hermes keeps a Bot's message to another Bot going when the sender's chat closes
- **Setup:** Bot-to-Bot Replies says when this Hermes can lose a Bot's reply to another Bot
- **Sidebar:** one chat's activity redraws only that chat's row
- **Talk:** can transcribe on the gateway, as you speak
- **Talk:** "Hey Hermes" starts a call, on the Mac and on a charging iPhone or iPad
- **Voice messages:** a vertical drag on a playing clip's waveform scrolls the chat
- **Widgets:** every chat you have gets widgets, not only the ones you open
- **Widgets:** https addresses in a widget's words can be tapped, and ask first like its links
- **Widgets:** stock quotes, flights, prices you watch and weather warnings draw as their own cards
- **Widgets:** the app installs widgets plugin 1.2.0, which knows the everyday cards
- **Widgets:** cards match their designs: full-width tables, one-line codes, the slider bar, date and menu fields
- **Widgets:** the slider takes arrow keys, and switches are switches at the row's end on the Mac

</details>

<details>
<summary><b>October 18, 2026</b>: 95 changes</summary>

- **Apps and Tools:** a built-in toolset that's on without its key says so
- **Apps and Tools:** a built-in toolset that needs a key takes one from the app
- **Apps and Tools:** apps that are turned off, or not in the Nous plan, say so instead of asking to sign in
- **Background:** the app is no longer ended for holding on to its background time
- **Board:** says when it's turned off and turns it back on, or that Hermes needs updating
- **Bot Mode:** a backend with a password asks you to sign in instead of reading as offline
- **Bot chats:** the typing bubble stays until the Bot's first words, not its first thought
- **Bots:** a Bot Mode client that's let go takes its connections with it
- **Bots:** a round of changes on Hermes gets one refresh, not five, and one running-chats request
- **Bots:** a face at rest is played by Core Animation, and the app does no work per frame for it
- **Chat:** a chat kept open stays as quick as when it opened: rows far above the end leave the window
- **Chat:** what live tool calls showed is kept within bounds for the life of a chat
- **Chat:** a chat on its way shows its shape, not a spinner
- **Chat:** opening a fold redraws its own reply, not every reply in the chat
- **Chat:** a message sent on another device shows at once, not when the reply ends
- **Chat:** a message sent before a chat's history came no longer leaves the chat empty
- **Chat:** a turn that failed on the model's key or sign-in says so, and takes a new key
- **Chat:** a provider sign-in that expired can be signed in again from the failure card
- **Chat:** web addresses written out in replies can be tapped
- **Chat:** a streamed word redraws only its own reply, and opening a chat no longer redraws every reply
- **Chats:** unread counts are worked out off the main thread, and not while a turn is still running
- **Chats:** coming back to the app shows what happened meanwhile without waiting for the socket
- **Chats:** kept current in the background, so they're up to date when you come back
- **Chats:** swipe buttons read in Dark Mode, and match the app's grays in both
- **Chats:** the drawer button's unread count stays whole while the button is pressed
- **Chats:** opening a chat no longer freezes the screen
- **Chats:** Select Text in a reply's menu on iPhone and iPad, and chats open a third lighter
- **Dictation:** words land at the cursor and typing carries on; group chats get the microphone
- **Drawer:** rows swipe like the system's again, and the list scrolls
- **Group chats:** say when turn isolation keeps Bots from replying, and turn it off
- **Group chats:** ask again whether rooms run each time Bot Mode connects
- **Learned:** says when tidying is turned off and turns it on, and shows the way to Bot Mode
- **Learned:** Tidy Up Now looks off while tidying is turned off or the gateway is away
- **Listen:** replies are read in the Bot's own voice, with the sentence lit up and a mini player
- **Listen:** the mini player floats 12 pt above the composer
- **Memory:** a provider in use that isn't set up says so, with the command that sets it up
- **Memory:** a provider that needs its settings is set up from the app
- **Models:** the picker shows providers that need a key, with Add Key…, and says why a list didn't load
- **Notifications:** a widget in a reply or a task reads as its text, a private one as "Hermes sent a widget"
- **Notifications:** a reply that asks with a widget notifies at once, Open only
- **Notifications:** a device that isn't on a gateway's list says why instead of "Push on"
- **Permissions:** a microphone, camera or local network that's off says how to turn it on
- **Plugins:** the app installs its Hermes plugins in Hermes and every Bot, and keeps them current
- **Plugins:** the app installs the widgets plugin too, pinned to 1.1.0
- **Plugins:** the push plugin 1.2.0 sends widget requests, and the app keeps gateways on it
- **Plugins:** a plugin turned off can be turned back on, and the restart it needs is remembered
- **Projects:** say what they need instead of an empty list or "Project not found"
- **Push plugin:** one board watcher per gateway, slower while the boards are quiet
- **Push plugin:** 1.1.0, with chats kept current while the app is away
- **Push plugin:** the app installs 1.1.0, which keeps chats current while the app is away
- **Search:** says why it searches titles only, and shows title matches when it fails
- **Settings:** Setup lists every feature that needs something configured, with its state and fix
- **Settings:** Setup's checks land one by one, and it counts tasks whose results didn't arrive
- **Settings:** Setup lists Talk, Listen and voice messages
- **Settings:** Setup shows the app's plugins missing, older or turned off in some Bots
- **Setup:** one way for every feature to say it isn't set up, and how to fix it
- **Setup:** Hermes Agent updates from the app, and the page follows the update until it's done
- **Setup:** a feature this gateway's Hermes doesn't have yet says it needs a newer Hermes Agent
- **Talk:** calls that keep going, in each Bot's own voice, with Realtime when the gateway offers it
- **Talk:** a reply is read to the end, "stop" stops it, and calls started from outside wait for Bot Mode
- **Talk:** noise heard as "." is no longer sent as a turn
- **Talk:** the ask to install the app's plugin waits for the call to end
- **Talk:** starting a call no longer freezes the app while the device's voices load
- **Talk:** the Live Activity's line starts on a whole word
- **Tasks:** a task whose results didn't arrive no longer reads as a success
- **Tasks:** results that didn't arrive say what to do, without pointing at runs iPhone doesn't show
- **Undo:** container chats say Hermes takes no checkpoints there; turning on says what it needs
- **Voice & Audio:** a settings page for Talk, voice messages, Listen and transcription, and each Bot's voice
- **Voice & Audio:** says what the gateway has for Talk, Listen and voice messages, and takes a missing key
- **Voice messages:** hold the microphone to send one, and Bots' audio plays in the chat
- **Voice messages:** a voice message never loses its first words
- **Voice mode:** keeps listening between turns, stops on a single "stop", and reads replies through the call's own engine
- **Widgets:** a gateway plugin that checks, stores and fills in the widgets agents send
- **Widgets:** answers are claimed once, and other platforms read each widget as text
- **Widgets:** a private widget's line in a reply carries only its title
- **Widgets:** the symbol allowlist takes the design's new voice symbols
- **Widgets:** a Bot Mode chat the app marks is known by the id its agent runs under
- **Widgets:** the plugin loads within Hermes's 10 s on a busy gateway
- **Widgets:** a Bot group chat the app marks gets its members' widgets as inline blocks
- **Widgets:** an alert can carry its Acknowledge button, as the design says
- **Widgets:** plugin 1.1.0, with Bot group chats and Acknowledge buttons
- **Widgets:** the app reads widget directives and payloads, failing closed
- **Widgets:** answers go as Send Next with readable words, and every device sees where a request stands
- **Widgets:** the shared card, and cards for numbers, collections and time
- **Widgets:** cards for things, statuses and questions
- **Widgets:** cards draw in replies and routine deliveries, with a gallery of every example
- **Widgets:** charts play as Audio Graphs in VoiceOver
- **Widgets:** a resolved approval no longer says when it expires
- **Widgets:** approvals that cost money ask for Face ID and are signed; private widgets stay private
- **Widgets:** Try Again shows your answer once, and a resolution says who answered
- **Widgets:** an approval you confirmed is never stuck on a key that won't sign; deleted chats drop their widget state
- **Widgets:** Bots send widgets unprompted whenever the content fits one
- **Widgets:** a card waiting on your answer says "Waiting", and the approval you tapped "Approving…"
- **Widgets:** cards closer to their designs, and the broken compare and status cards fixed
- **Widgets:** quotes, flights, watched prices and weather alerts read as text on every platform

</details>

<details>
<summary><b>October 17, 2026</b>: 43 changes</summary>

- **Bots:** coming back to the app reconnects at once on a busy Mac, and a relaunch opens on your Bots
- **Bots:** a frozen Hermes dashboard reads as busy, not offline, and the connection waits it out
- **Bots:** no reconnect attempts without a network; behind other apps every 60 s, and at once on coming back
- **Chat:** a sent message glides to the top in one smooth motion, without the stall and the lurch
- **Chat:** a reply's source chips no longer spill onto its actions
- **Chat:** no more scrolling into blank under a sent message while the keyboard is up
- **Chat:** a send that loses its answer no longer runs twice, and replies show without a reload
- **Chat:** background processes live in their turn, the composer and the Terminal, not piled under the chat
- **Chat:** an old chat's process steps say Ended once the gateway no longer lists them
- **Chat:** a Bot still answering another Bot shows it's working, with what it said so far
- **Chat:** a message sent while another Hermes process holds the chat waits and sends itself; busy 502s retry
- **Chat:** opens at the New Messages line, a jump pill says what's below, and replies can quote
- **Chat:** a chat opened at launch still finds its New Messages line, and the pill reads it at the end
- **Chat:** opening a notification shows its message at once, and chats catch up with a short page
- **Chat:** files a reply names open in the Inspector
- **Chat:** a file written twice in one turn shows one card, and the second write shows its change
- **Chat:** a load Hermes was too slow for retries quietly instead of a red "answered 502"
- **Chat:** folds stay as you left them, and nothing blinks or vanishes as replies settle and the chat reloads
- **Chat:** while a reply streams, the replies above it, the menu bar and the Inspector stay still
- **Chat list:** two-line rows with unread counts and what's happening, filters and swipes
- **Chats:** a sessions refresh that brings nothing new redraws nothing
- **Composer:** pasted pictures and files attach to the chat on screen, on iPhone, iPad and Mac
- **Connection:** leaving the app no longer drops the Bots' connection; it stays open while iOS lets the app run
- **Fixes from the docs review:** /goal and /plan send on a real Hermes, multi-select answers arrive as a list, withdrawn approvals don't strand the rest
- **Inbox:** the rules for what's new in a chat, where it starts and what's happening now
- **Inbox:** read marks, Mark as Unread and live previews from Hermes
- **Inbox:** one store per gateway for what's unread and what's running
- **Mac:** live dots, waving dots and shimmer stop when out of sight, so an idle window no longer pins a core
- **Mac:** behind other apps, Hermes asks the dashboard every 30 s and checks the gateway every 2 minutes
- **Mac:** a Bot chat in front idles at about 8% CPU instead of 44%: Bot faces share one clock
- **Mac:** the composer isn't measured again for every word of a streaming reply
- **Mac:** the Settings and Inspector windows hold their motion still when they aren't in front
- **Mac:** behind other apps, push, unread, project and Board timers slow down too
- **Notifications:** tapping a Bot's notification opens that Bot, including your primary Bot
- **Processes:** no false endings, steady polling, fewer redraws
- **Push:** a Bot's routine results and messages notify, however quick
- **Questions:** a long answer fits its row, and the card doesn't repeat who's asking
- **Security:** a flagged command is never allowed outside its card; Preview links to this device's network ask too
- **Tasks:** the default schedule and setup's morning briefing work on a real Hermes; small wording and link fixes
- **Terminal:** running rows show the pid; a Bot message cut before its hermes part reads short
- **Unread:** the drawer button, the app icon and muted notifications
- Bots read on the iPhone are read on the Mac again, within a moment
- Routine deliveries show in full, as designed

</details>

<details>
<summary><b>October 16, 2026</b>: 39 changes</summary>

- **Board:** a project's cards on iPhone, iPad and Mac
- **Board from a chat:** cards Hermes adds show under the reply, with Open Board
- **Board notifications:** a card needs you, ready for review, stopped, done
- **Board on iPad:** the board takes the sidebar's room; portrait shows two columns and opens cards as a sheet
- **Board on the Mac:** Move Card Right/Left (⌘→ ⌘←) in the View menu, off while typing in the card
- **Chat:** a tap on the chat puts the keyboard away; an opening chat says Reply from the start
- **Chat:** the jump arrow shows a reply still coming in below; bullets, code and tables fade in with streamed words
- **Chat:** sending glides your message to the top and the reply fills in below it, read from its start
- **Chat:** a reply that arrives whole fades in under your message
- **Concurrency:** nothing SwiftUI may run off the main thread trips a main-actor check; the microphone never stays on after stopping
- **Connection:** coming back to the app no longer drops it; a dead socket is replaced before anyone notices
- **Connection:** the network coming back reconnects at once; a setting in the way says which
- **Fix a crash opening a new chat:** the chips and the checklist no longer build rows on SwiftUI's render thread
- **Inspector:** a tabbed panel beside the chat (a two-height sheet on iPhone) that Hermes can open and drive
- **Inspector:** iPad and iPhone checked; fixes from them
- **Memory:** see, edit, forget and review what Hermes remembers
- **Memory edit:** refusals stay in view and show what the gateway has now
- **Memory in the chat:** notes after replies, the note sheet, Save to memory?
- **Memory on the Mac:** a Memory tab in Settings
- **Onboarding:** the welcome tour and Get Hermes Agent
- **Onboarding:** setup after pairing — a model, a little about you, places to start
- **Onboarding:** the first chat — greeting by name, the getting-started checklist, tips
- **Onboarding:** What's New, once per release that adds features
- **Onboarding:** the Mac welcome window finds Hermes Agent on this Mac
- **Onboarding:** setup's About You saves even when the gateway asks before saving
- **Performance:** lighter streaming, terminal output, roster polls, map layout; fewer leaks and idle wakeups
- **Performance:** long outputs, code blocks, the slash menu and tool rows draw cheaper; Mac and group polls slow down out of sight
- **Performance:** chats out of sight catch up when opened; previews let go two minutes after leaving the chat
- **Replies:** the newest words fade in along the line as they stream
- **Security:** links in chats only go to the web; previews read only their own folders; artifacts stay offline; keys never follow a redirect
- **Security:** approvals show what will really run, and only what's shown is answered
- **Security:** keys stay on this device, pairing shows where it really connects, the pairing code hides when you leave
- **What Hermes Learned:** the page, the map, a learned skill and Tidying, from Skills, Memory and chat notes
- **What Hermes Learned:** dates a skill was made, the Mac's title, labels that don't overlap
- **What Hermes Learned:** a quiet notification after a tidy that changed something, opening Tidying
- Opening a notification no longer crashes the app on iPhone
- Bot faces show whole, keep their shape and come alive on their own; Bot screens tidied
- A busy Mac reads as busy, not offline
- Bot faces in a window in the back no longer sit with their eyes shut

</details>

<details>
<summary><b>October 15, 2026</b>: 39 changes</summary>

- **Apps and Tools:** apps, MCP servers, plugins and built-in toolsets per gateway
- **Bots:** a busy Mac gets 30 s to answer; the Bots screen says when it can't connect
- **Chat stays put in long and busy chats:** no blank screens, no jumps
- **Chats open fast:** device cache, a smaller first page, older pages on scroll, no double loads
- **Checkpoints:** busy, off, container and file restore states; real line diffs in history
- **Checkpoints:** the Mac sheet's list sits in the sheet
- **Checkpoints:** the gateway's avatar by the folder, as designed
- **Dark mode and contrast pass:** readable default buttons, Skills cards on gray
- **Helpers:** live team card, Team page and inspector, helper detail, steer and stop
- **Mac:** sending no longer jitters the chat; layout stops re-measuring every row
- **Mac Voice panel:** a speaker control, and End that stays red
- **Mac polish:** toolbar buttons on the trailing side, white cards on the grouped background
- **Mac projects:** All Projects as a grid, a compact New Project sheet; windows restore what they showed
- **Notifications:** a Bot answering you notifies on the Mac; Bots' own processes find your devices
- **Projects:** fixes for a real Hermes, and Mac and iPad polish
- **Projects:** the Mac project home's menu sits top right
- **Projects (workspaces):** sidebar, project home, Run In, editing, moving chats
- **Question and approval cards:** long answers wrap; cards rise out of the composer and sink back
- **Questions wait for Send:** picking an answer selects it instead of sending it
- **Search:** chats found by what was said, in the drawer and sidebar
- **Search:** the Mac ⌘K palette, ⌥⌘F sidebar search and ⌘F find in chat
- **Skills:** a grid of cards on iPad and Mac; Tools and Apps replaces the toolset switches
- **Tasks on iPad and Mac:** the list beside the task, recent runs that open their chats
- **Undo and checkpoints:** the undo bar, Review, Undo, the timeline and the Mac sheet
- **Voice on iPad and Mac:** listening rings, the conversation beside it, a floating Mac panel
- **iPad:** Team as a sheet in portrait, ⌥Return mode menu, two-column Checkpoints and Apps and Tools
- **iPad polish:** Tasks, Skills, Voice, Checkpoints and Team match their renders
- **iPhone offers notifications too:** the ask waits for you to come back
- Chats open from the iPhone drawer without lag; heavy work leaves the main thread
- The app reconnects to Hermes by itself after a drop
- Helpers don't notify on their own; the results reply does
- Streaming, sent images and Quick Open stay off the main thread; Quick Open highlights again
- Routine deliveries fold when the Bot's reply follows
- Routine deliveries read as routines again; failed turns show their whole sentence
- Bots read on one device are read on the others
- Your message no longer leaves and comes back when a reply ends
- iPhone notifications show the reply, not "Reply ready on…"
- Bot faces match Hermes Bot Mode exactly, move like it, and react to what happens
- Search results flash when they land

</details>

<details>
<summary><b>October 14, 2026</b>: 16 changes</summary>

- **Chat holds still:** no blank screens, no jumps when sending or while Hermes works
- **Connection:** a network change no longer restarts connecting
- **Push:** extensions, app push layer (isolated), richer notices
- **Push:** settings, permission and setup sheets
- **Push:** requests on screen wait until you leave the chat
- **Push:** Bot profiles, faces, Live Activity start rules, answered-notice cleanup
- **Push:** a gateway page with a test notification, and Set Up Push from Settings
- **Push plugin:** published to its own public repository
- **Push plugin:** creates its folder only on first write
- **Sending while Hermes works:** Steer, Redirect, Send Next, Ask Aside, Run in Background
- **Steps as layers:** compact rows, runs, details on tap; smoother folds
- Bot Chats stay connected through drops, and the Try Again card no longer sticks
- Hermes warnings never become the live status; one-line header
- Approval card fits the screen; keyboard leaves with the chat; steadier sends
- Steered messages show; polished turn header; chats open without the drop
- Bot rows preview their Bot Chat, and Hermes' control frames read naturally

</details>
