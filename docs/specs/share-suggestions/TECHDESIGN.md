# Bots as share-sheet suggestions

Ticket: none · Author: mokson · Status: Approved · Depth: Full (changes the stored `ShareCatalog` schema in the App Group and adds a component)

Sources: `Share/ShareViewController.swift`, `Share/Info.plist`, `Packages/HermesKit/Sources/HermesPush/ShareCatalog.swift`, `Packages/HermesKit/Sources/HermesPush/PushShared.swift`, `App/Model/ShareInbox.swift`, `App/Model/ConversationModel.swift`, `App/Model/BotRoster.swift`, `App/Model/BotWorkspace.swift`, `App/Model/AppModel.swift`, `Push/App/PushResponder.swift`, `Push/App/PushCenter.swift`, `Push/NotificationService/NotificationService.swift`, `Tools/hermes-app-push/notices.py`, `docs/composer.md` §8, `AGENTS.md`; all at commit `05f1c3a`. Apple: "Supporting suggestions in your app's share extension", WWDC21 10231, Tech Talk 210.

Deviations from the source: none (no ticket). Review round 1 (`TECHDESIGN.review.md`) moved removal from `BotRoster.apply` to `ShareInbox.syncCatalog`, added the `holdForNextTurn` and notification-reply seams, and brought the `NotificationService` id alignment into scope (the user's decision).

## Design

### Problem

The Share Extension already accepts a tapped suggestion. `Share/Info.plist` declares `IntentsSupported: INSendMessageIntent`. `ShareViewController.intentHint()` reads the recipient's (or else the sender's) handle, `customIdentifier` and `conversationIdentifier`. `ShareCatalog.match` turns these into a pre-selected Bot.

Nothing feeds this path for someone who doesn't get push. The only donation is in `NotificationService.communicate`. It is incoming, and it runs only for room messages and Bot replies. Apple builds the people row from donations of messages the person sends or receives, and outgoing donations come from sends. So someone without push, or who rarely gets Bot pushes, never sees a Bot in that row.

A gateway without Bot Mode has no Bot in the catalog. A workspace has a `BotRoster` only when `BotConfiguration.backend` is set (`BotWorkspace` init and `updateBackend`). Someone who connects one gateway per Hermes profile (`/p/<name>`, `BotConfiguration.profileName`) therefore has no per-Bot destination for a suggestion to name.

Push donations name a Bot reply's conversation by its chat session (`notices.py` `reply()`: `thread=session_id`). Any new outgoing id would make the same Bot show up twice.

### Goals

- **A message the person sends donates.** Every message the person sends to a Bot donates one outgoing interaction, so that Bot can appear in the share sheet's people row. A Bot Mode Bot shows its face. A gateway without Bot Mode counts as one Bot and shows initials, because `PushCenter.renderFaces` draws faces only for roster profiles.
- **A tapped suggestion pre-selects its Bot.** Tapping a suggestion opens the Share Extension with that Bot selected. A gateway without Bot Mode stages the share in a new chat on that gateway.
- **One suggestion per Bot.** A Bot stays one suggestion whether its donation came from a send or a Bot reply notification.
- **Suggestions go when their Bot goes.** A suggestion stops being offered when its gateway is removed, when its Bot leaves the visible roster (deleted or hidden), when the gateway's profile changes, and when Bot Mode is turned on or off.
- **No message text.** Outgoing donations carry no message text.

### Non-goals

- **Pinning every Bot, or showing a Bot without a send.** iOS ranks the row, and donating interactions that didn't happen goes against Apple's guidance (the user chose to follow it).
- **Group rooms as suggestions.** The catalog has no room destination. Room-message donations keep their own conversation.
- **Gateway chats in a Bot Mode workspace.** These are chats, not Bots.
- **The text in incoming push donations.** `communicate` still passes the notice body; that is unchanged.
- **macOS.**

### Proposed design

**Identity contract.** `ShareSuggestionID.conversation(gateway:handle:)` returns `"<GATEWAY-UUID>/<handle, lowercased>"`. It is used as the recipient's (or incoming sender's) `customIdentifier`, the intent's `conversationIdentifier` and the interaction's `groupIdentifier`. The gateway is `BotConfiguration.id`, which every gateway has. The push installation id is stored only after the push plugin answers (`PushCenter.check`), so it is missing on gateways without the plugin.

The handle is the profile name (`BotProfile.name`). On a gateway without Bot Mode it is `profileName ?? "default"`. The id is app-local: it names a random gateway UUID and a profile name, and nothing that was written.

**Donor (`ShareSuggestions`, app; `#if os(iOS)` inside).** The app calls `sent(toBot:in:)` when the Bot is in `visibleBots`, and `sent(toGateway:)` when `backend == nil`. Each builds an `INSendMessageIntent` with these fields:

- `recipients`: one `INPerson`, with the face PNG from `PushShared.faceURL` when it exists, read off the main thread
- `content`: nil
- `direction`: `.outgoing`
- `groupIdentifier`: the id

`forget(gateway:)`, `forgetGateways(notIn:)` and `forgetMissing(gateway:present:)` call `INInteraction.delete(with: group)`. Every donation and deletion runs on one chained `Task` in the order asked, so a deletion never races a donation of the same Bot, and a send never waits on either.

**Ledger (`ShareSuggestionLedger`, HermesPush, pure value).** A Codable `[gatewayUUID: Set<handle>]` in `UserDefaults` key `share.suggestions.ledger`. A Bot is recorded before it is donated, and forgotten only after its deletion succeeds, so a failed deletion is retried at the next sync. An unreadable ledger reads as empty. The ledger is needed because deletion is by group, and a gateway removed while its roster never loaded (offline, never connected this launch) leaves no other record of which Bots it donated.

**Catalog contract change.** `ShareDestination.Kind` gains `case gateway`, with id `"<uuid>/gateway"`, `isBot == true` and the handle in `botHandle`. `ShareCatalog.match` reads a `<prefix>/<handle>` from `customIdentifier`, then from `conversationIdentifier`:

- **Known gateway:** if the catalog knows the prefix as a `gatewayID` (case-insensitive) or an `installationID`, the match is scoped to that gateway and returns nil rather than another gateway's Bot.
- **Unknown prefix:** a custom id with a prefix no gateway here has still falls back to handle, as older push donations need. A conversation id with an unknown prefix goes on to the session match.

The app and the extension ship in one bundle, so the new case never meets an older reader.

**Push alignment.** In `NotificationService.communicate`, a `.reply` notice with a known gateway sets the sender's `customIdentifier`, the intent's `conversationIdentifier` and `groupIdentifier` to the Bot's id. The notification's `threadIdentifier` is untouched. Room messages keep their ids.

**Data flow.**

    ConversationModel.start / holdForNextTurn / PushResponder.reply  (not "/…", not kickoff)
        -> ShareSuggestions.sent(toBot:|toGateway:) -> queue: ledger.record, INInteraction.donate
    NotificationService (Bot reply) -> incoming donation, same id and group
    iOS share sheet --tap--> HermesShare intentHint() -> ShareCatalog.match -> pre-selected Bot
        -> Open in Hermes -> ShareInbox.runDelivery: .gateway -> startNewChat() -> draft composer
    ShareInbox.syncCatalog (activation, push refresh) -> reconcileSuggestions
        -> forgetGateways(notIn: workspaces) ; per workspace forgetMissing(present)
    AppModel.removeBot -> ShareSuggestions.forget(gateway:)

**Reconciliation rule.** `present` is:

- for a gateway without Bot Mode, its one handle
- for Bot Mode, the visible names, but only when `roster.hasLiveList` is true and the list is non-empty. Otherwise the gateway is skipped.

`forgetGateways` is skipped while the app has no workspaces, because launch hasn't loaded them yet. `removeBot` covers the last gateway being removed.

**Reuse searched.** The existing pieces covered parts of this but not the whole:

- `ShareCatalog.match` is extended, not duplicated.
- `NotificationService.communicate` is the only other donor, and it is aligned rather than copied.
- `PushShared` keys gateways by installation id and has no app-id ledger.
- `ShareStore` holds the App Group catalog. It isn't used for the ledger, because only the app reads the ledger.

### Alternatives considered

| Option | Rejected because |
| --- | --- |
| Donate every Bot on each catalog sync | Donates interactions that didn't happen, against Apple's guidance, and can crowd real contacts out of the row. |
| Seed one donation per Bot when it first appears | A single synthetic donation rarely ranks, and it is still a donation that didn't happen. |
| Donate after Hermes accepts the turn (`runGatewayTurn`, `runTurn`) | Two transport-specific seams, and a send waiting on an away gateway is still the person messaging that Bot. |
| Delete from `BotRoster.apply` | It misses a profile change and a Bot Mode toggle, both of which replace or drop the roster without removing the gateway. `syncCatalog` already runs on activation and push refresh and sees every workspace. |
| Delete by `INInteraction.identifier` | Needs every interaction's id stored, so the ledger grows per message. |
| Reuse `.bot(profile:)` for gateways without Bot Mode | `runDelivery` would select `.bot(profile)` on a workspace with no roster. |
| Prefix ids with the push installation id | Missing until the push plugin answers. |

### Risks and mitigations

| Risk | Mitigation |
| --- | --- |
| iOS may not surface a Bot after sends (opaque ranking). The Simulator has no suggestions row (forum reports). | `docs/composer.md` §8.6 says so. Donations and deletions log under category `share`, so the app's side is observable without the row. The row is checked on a device. |
| A partial or optimistic roster deletes a live suggestion. | Bot Mode reconciliation needs a live, non-empty list. A hide that later fails deletes the suggestion until the next send, which is accepted. |
| A deletion fails, or the app exits mid-queue. | The ledger keeps the Bot until its deletion succeeds, and the next sync retries. |
| A donation and a deletion of one Bot race. | One serial queue, in the order called. |
| A `.reply` notification's look changes with the new `conversationIdentifier`. | `threadIdentifier` (grouping) is untouched. Only the intent's id changes. Checked on a device with push (Test notes 9). |
| The same handle exists on two gateways. | The gateway prefix scopes the match. A known prefix never falls back across gateways. |

## Implementation plan

### Change list

| Path | Action | What changes and why |
| --- | --- | --- |
| `Packages/HermesKit/Sources/HermesPush/ShareSuggestionID.swift` | Create | `ShareSuggestionID` (`conversation`, `gatewayHandle`, `parse`) and `ShareSuggestionLedger` (`record`, `groups`, `missing`, `gateways(notIn:)`, `remove(groups:)`). |
| `Packages/HermesKit/Sources/HermesPush/ShareCatalog.swift` | Modify | `Kind.gateway`, its id, `isBot`, the scoped match over `customIdentifier` then `conversationIdentifier`, `isGateway`, and `.gateway` in the session switch. |
| `Packages/HermesKit/Tests/HermesKitTests/ShareSuggestionTests.swift` | Create | Test notes 1 to 6. |
| `Share/ShareSheetView.swift` | Modify | `.gateway` arms: "Starts a new chat on <gateway>", "New chat · <gateway>", spoken "<title>, new chat on <gateway>". |
| `App/Model/ShareSuggestions.swift` | Create | The donor, the deletions, the serial queue and ledger persistence. |
| `App/Model/ShareInbox.swift` | Modify | `.gateway` destination in `syncCatalog`, `reconcileSuggestions`, and `.gateway` in `runDelivery` (`startNewChat`). |
| `App/Model/ConversationModel.swift` | Modify | `donateSuggestion(for:)`, called from `start` and `holdForNextTurn`. |
| `App/Model/AppModel.swift` | Modify | `removeBot` calls `ShareSuggestions.forget(gateway:)`. |
| `Push/App/PushResponder.swift` | Modify | `reply` donates after a Bot Chat or gateway reply is sent. |
| `Push/NotificationService/NotificationService.swift` | Modify | `.reply` donations use the Bot's id and group. |
| `Hermes.xcodeproj/project.pbxproj` | Modify | `xcodegen generate` for the new app file. |
| `docs/composer.md` | Modify | A §8.2 bullet and the matching note; a new §8.6. |

### Steps

1. **Phase 1, catalog contract:** the HermesPush files, the `.gateway` arms in `ShareSheetView` and `runDelivery`, and the tests. Done when `swift test` passes.
2. **Phase 2, gateway Bots in the catalog:** the `syncCatalog` destination and the §8.2 doc change. Done when, against `Tools/mock-hermes/server.py`, the extension strip shows the gateway and Open in Hermes lands in a new chat.
3. **Phase 3, donations:** `ShareSuggestions`, `xcodegen generate`, the three send seams and `NotificationService`. Done when the iPhone and Mac builds succeed with zero new warnings.
4. **Phase 4, removal:** `reconcileSuggestions`, `removeBot` and §8.6. Done when the builds succeed and Test notes 7 to 9 pass on a device.

### Test notes

1. **Same handle on two gateways:** `.gateway` destinations on A and B, both "default". A lowercased `"<B>/default"` custom id resolves to B. A conversation id `"<B>/default"` resolves to B.
2. **No crossing gateways:** Home's Ada can't read photos and Work's Ada can. `"<A>/ada"` with photos returns nil. `"unknown-install/ada"` still finds an Ada.
3. **Existing matching (guard):** `"inst-b/zoe"` gives Zoe. `"chat-old"` and `"agent:main:chat-old"` give Old chat. `"inst-a/ada"` with files falls to Zoe as the default. `"inst-a/"` gives nil.
4. **Gateway destination shape:** id `"<uuid>/gateway"` and `isBot`. It is in `bots()`, not in `recentChats()`, and first in `strip` when newest. The catalog survives a JSON round trip.
5. **Ids:** `conversation(A, "Ada")` is `"<A>/ada"`. `gatewayHandle(nil)` and `gatewayHandle("")` are "default". `parse` rejects a non-UUID prefix and an empty handle.
6. **Ledger:**
   - Recording Ada twice gives one group.
   - `groups` doesn't forget, and `remove` does.
   - `gateways(notIn:)` lists the unknown gateways.
   - `missing(present: ["ADA"])` gives bob.
   - An empty gateway key is dropped.
   - The ledger survives a JSON round trip.
7. **Device, sends** (Bot Mode via `Tools/mock-hermes/backend.py`, AGENTS.md "Run it against the mocks"): send "hi" to a Bot. Console shows "donated a share suggestion". Share a photo from Photos, and the Bot is in the row. Tapping it opens the sheet with the Bot selected and "…the chat you picked in the share sheet." `/compact` and the first-run kickoff (`ConversationModel.kickoffText`, sent by a new Bot's welcome) log no donation.
8. **Device, removal:** removing the gateway in Settings logs a deletion for each of its Bots, and they leave the row. Hiding a Bot logs its deletion at the next activation. Turning Wi-Fi off and reactivating logs nothing.
9. **Device, push on:** a Bot reply notification still groups under its chat, and the Bot shows once in the row after a send and a reply.

### Out of scope

- Group-room suggestions.
- Donating from the Share Extension or `ShareInbox.deliver`, which stage and don't send. The send that follows donates.
- macOS.
- The Elyx design-project entry for the `.gateway` row. Its copy reuses the existing "New chat · <gateway>" pattern.
- `CHANGELOG.md`, which is written at release.
