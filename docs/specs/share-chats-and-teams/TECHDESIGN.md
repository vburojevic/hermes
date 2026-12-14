# Share to a new chat and to Bot teams

Ticket: none · Author: mokson · Status: Approved · Depth: Full (adds cases to the stored `ShareCatalog` schema in the App Group and new share-suggestion donations, as `docs/specs/share-suggestions/TECHDESIGN.md` did)

Sources: `Packages/HermesKit/Sources/HermesPush/ShareCatalog.swift`, `Packages/HermesKit/Sources/HermesPush/ShareSuggestionID.swift`, `Packages/HermesKit/Sources/HermesPush/ShareStore.swift`, `Packages/HermesKit/Sources/HermesKit/BotMode/GroupRooms.swift`, `Share/ShareViewController.swift`, `Share/ShareSheetView.swift`, `App/Model/ShareInbox.swift`, `App/Model/ShareSuggestions.swift`, `App/Model/GroupChats.swift` (`GroupRooms`, `GroupChatModel`), `App/Model/BotWorkspace.swift` (`startNewChat`), `Push/App/PushResponder.swift` (`reply`), `Push/App/PushCenter.swift` (`go(to:)`), `Push/NotificationService/NotificationService.swift` (`communicate`), `Packages/HermesKit/Tests/HermesKitTests/ShareSheetTests.swift`, `Packages/HermesKit/Tests/HermesKitTests/ShareSuggestionTests.swift`, `docs/composer.md` §8.2 and §8.6, `docs/bots-groups-skills.md` §1.1 and §2, `docs/sessions-and-models.md` (New Chat), `docs/specs/share-suggestions/TECHDESIGN.md`; the working tree of branch `spec/share-suggestions` on base `05f1c3a`. The user's requests: "Besides sharing to Bot I want to be able to share to a new chat", "skip new chat on bot", "Should be able to share to bot teams as well", with teams in the Hermes sheet and in the system share sheet's people row.

Deviations from the source: `docs/specs/share-suggestions/TECHDESIGN.md` kept a room's notification "a conversation of its own" (`room:<id>`). This design gives room notifications the team's gateway-scoped id instead, so a team is one entry in the people row; the user chose people-row teams.

## Design

### Problem

On a gateway with Bot Mode on, the Hermes share sheet can only send a share to a Bot or to a recent chat. `ShareInbox.syncCatalog` builds its destinations from each roster Bot (`Kind.bot`, opened as that Bot's one continuous Bot Chat, `docs/bots-groups-skills.md` §1.1) and up to 25 recent gateway chats (`Kind.chat`). Two things are missing:

- **No new chat.** A share always lands in an ongoing conversation, whose context then colours the reply. The sheet's empty-search copy admits it: "New chats start in Hermes" (`SharePickerPage`). The app can start one: `BotWorkspace.startNewChat()` opens a new draft, as New Chat (⌘N) does (`docs/sessions-and-models.md`). It reuses the current draft when that has no transcript yet, so unsent composer text stays.
- **No Bot teams.** A team is a group chat ("room") the gateway hosts: two to six Bots who take turns on the person's message (`docs/bots-groups-skills.md` §2). Rooms are never in the catalog, and nothing donates a team when the person sends to it, so teams are missing from the Hermes sheet and rarely reach the system share sheet's people row. With notifications on, `NotificationService.communicate` donates each room message it shows with its details as an incoming group conversation with id `room:<id>`, so iOS may already suggest a team. Tapping it opens the Hermes sheet on the member Bot who wrote (from the recipient's custom id) or on the usual default, never on the team, because the catalog has no room to match.

On a gateway without Bot Mode, the share-suggestions change already offers a new chat: its `Kind.gateway` destination is that gateway's one Bot and starts a new chat when picked (`docs/composer.md` §8.2). Such a gateway has no rooms, since rooms run over Bot Mode.

### Goals

- **New chat:** every Bot Mode gateway offers "New chat" in the Hermes share sheet. Picking it does what New Chat (⌘N) does on that gateway, a new chat or the unsent draft ⌘N would reuse, and adds the share to its composer, unsent. It is a chat, not a Bot: no face among the Bots in the strip (the row of tiles at the top of the Hermes sheet, `docs/composer.md` §8.2), no share-suggestion match, no donation.
- **Teams in the sheet:** every room in the app's list for a Bot Mode gateway is a destination: the rooms `groups.list` returned (the app asks for 100) plus any the person made since. Picking it opens that room with the shared text and links in its composer, unsent. Rooms carry text only, so a share with photos or files shows them dimmed, saying why.
- **Teams in the people row:** each message the person sends to a team donates that team as an outgoing group conversation (its name and its members), so it shows in the system share sheet's people row like a Telegram group. Tapping it opens the Hermes sheet with that team picked. A team's notification names it the same way, so each team is one entry. A team's entry is deleted when its gateway is removed, or when it is disbanded and the gateway's room list is complete (under 100 rooms; see Cleanup).
- The sheet remembers New chat and teams like any other pick. Every existing destination, ordering and default keeps its current behaviour.

### Non-goals

- A new chat with one particular Bot: a Bot Chat is the Bot's one continuous chat, and `/new` in it compacts instead (`docs/bots-groups-skills.md` §1.1). The user ruled it out ("skip new chat on bot").
- A second "New chat" row on gateways without Bot Mode: their `Kind.gateway` row already starts a new chat.
- Photos or files to a team: `groups.send` carries text only (`GroupChatModel.sendSpoken`, "group chats carry text").
- Creating a team, or a new chat with a project, model or profile, from the sheet.
- Recent one-to-one gateway chats in the people row.

### Proposed design

**Two new catalog kinds.** `ShareDestination.Kind` gains two cases:

```swift
public enum Kind: Codable, Sendable, Hashable {
    case bot(profile: String, sessionID: String?)
    case chat(sessionKey: String)
    case gateway
    /// A new chat on a gateway with Bot Mode on (§8.2): no Bot, no handle.
    case newChat
    /// A Bot team: a group chat (room) the gateway hosts (§8.2). Text and links only.
    case room(roomID: String)
}
```

| Kind | `id` | `title` | `botHandle` | `isBot` | `updatedAt` | Accepts |
| --- | --- | --- | --- | --- | --- | --- |
| `newChat` | `<gateway-uuid>/new` | "New chat" | nil | false | nil | the gateway's `supportsImages` and `supportsBinaryFiles`, as its recent chats |
| `room` | `<gateway-uuid>/room/<roomID>` | the room's name | nil | false | the room's newest message time (`GroupRooms.lines[id]?.at`), else `GroupRoom.updatedAt` | text and links only: `accepts` refuses any image, binary file or text file |

A room's refusal has its own reason, `ShareUnavailableReason.textOnly`, worded "Text and links only". Text files are refused too, because a room's composer has no attachments to carry them.

**Who writes them.** For each workspace with Bot Mode on, `ShareInbox.syncCatalog` appends one `newChat` destination, whatever the roster's state, since starting a chat needs no roster. It also appends a `room` destination for each room in `roster.groupRooms.rooms`, while `groupRooms.isAvailable` holds. Disbanded rooms are already left out of that list.

**What the sheet reads.** `ShareCatalog` gains `newChats(for:)`: the preferred gateway first, then by gateway name. It also gains `rooms(for:)`: newest first (no time last), then the preferred gateway, then by title. Each consumer uses them as follows.

| Consumer | Today | With New chat and teams |
| --- | --- | --- |
| `pickerSections(matching:)` | `(bots, chats)` | `(bots, rooms, chats)`, where `chats` is `newChats()` + `recentChats()`, all narrowed by the search. The picker's sections are "Bots", "Group chats" and "Chats" (was "Recent chats"). |
| `suggestion(...)` | Matches among Bots + recent chats | Matches among Bots + rooms + recent chats |
| `strip(...)` | The suggestion (Bots or chats), every Bot, then the last-picked recent chat | The suggestion (Bots, rooms or chats), every Bot, then the last pick if it is a recent chat, a room or a New chat |
| `defaultDestination(...)` | Suggestion; last pick (Bots + recent chats); first Bot; first recent chat; else none | Last pick also looks in rooms and New chats. The fallbacks stay first Bot, then first recent chat, then (only where today has none) the first New chat. A team is never a fallback: it is the default only when suggested or picked last. |
| `match(...)` | Bots by `<gateway>/<handle>` or handle; chats by session key | Also teams. `<gateway-uuid>/room/<id>` matches that room on that gateway (the gateway-scoped rule from the share-suggestions change). A conversation id `room:<id>`, from older notifications, matches only rooms (never a Bot or chat by session suffix), the room with that id; with that id on two gateways, the first in `rooms()` order wins (newest active). Rooms match only by these ids: the title and unscoped-handle fallbacks skip them. `newChat` matches nothing. |

**Group intents go by conversation.** A team's intent lists its members as recipients, and `ShareViewController.intentHint` today passes the first member's `customIdentifier`, which `match` reads before the conversation id, so the sheet would pick that member Bot. `intentHint` therefore treats an intent with a `speakableGroupName` as a group and passes only its `conversationIdentifier`, no custom id and no handle. One-to-one intents are unchanged.

`ShareSheetModel.strip` needs no change, since a non-Bot selection already joins the strip. `chooseFirstMatch` reads all three sections.

**How the sheet draws them.**

| Surface | New chat | Team |
| --- | --- | --- |
| Avatar | `ShareGlyphCircle(systemName: "square.and.pencil")` | `ShareGlyphCircle(systemName: "person.3")` |
| Row subtitle | the gateway's name | "Group chat · <gateway>" |
| VoiceOver (row and tile) | "New chat on <gateway>" | "<name>, group chat on <gateway>" |
| Where it goes | "Starts a new chat on <gateway>." | "Goes to the <name> group chat on <gateway>." |

The empty-search hint becomes "Try a different word." and drops "New chats start in Hermes.", which is no longer true.

**Delivery.** `ShareInbox.runDelivery` handles each new kind as follows.

- **New chat:** handled like `.gateway`: `sidebarMode = .chats`, then `startNewChat()`, then the share is staged in `currentConversation`. That is the new draft, or the unsent draft `startNewChat()` reuses, in which case the share is added after the text already there, as any share to a chat is.
- **Team:** `sidebarMode = .bots`. The wait loop also waits for `groupRooms.hasListed`, at most the same 5 s. Then:
  - When `groupRooms.chat(for: id)` exists, set `selection = .group(id)` (what a room notification's tap sets, `PushCenter.go(to:)`) and call that chat's new `GroupChatModel.receiveShared(text:)`. It appends the text to `draft` the way `ConversationModel.receiveShared` does.
  - When the room is gone (disbanded since the catalog was written), or the staged share carries attachments (the sheet refuses them, so only a stale or hand-built share would), the share starts a new chat on that gateway instead, so nothing is lost.

**Share-suggestion ids for teams.** `ShareSuggestionID` gains one function: `room(gateway:roomID:)` returns `"<GATEWAY-UUID>/room/<roomID, lowercased>"`, which is `conversation(gateway:handle:)` with the handle `"room/<roomID, lowercased>"`. The ledger needs no new type, because `parse` already splits at the first "/". A team's ledger key is `room/<id>`, beside the Bots' handles under the same gateway, and `record`, `groups(gateway:)` and `remove(groups:)` work unchanged. It gains one reader, `keys(gateway:) -> Set<String>`.

**One gateway id.** `workspace.id`, `roster.botID` and the App Group's `PushShared.Gateway.appID` are the same UUID, the gateway's `BotConfiguration.id`; the app uses the first two and the Notification Service the third.

**Donating a team.** The person sending to a team calls `ShareSuggestions.sent(toRoom: GroupRoom, in: BotRoster)`. It follows the Bot donation's order:
1. Record the key synchronously.
2. Queue the donation.
3. In the queue, record again, read the faces, then donate.

The donation is one outgoing `INSendMessageIntent` with:
- `recipients`: one `INPerson` per member. A member's `profile` is the Bot's identity on the gateway (the key of its Bot Chat and its face file); its `handle` is its @mention tag in the room. Each person carries the member's `name` and `handle`. A local member also carries its face from `PushShared.faceURL(gateway:bot: member.profile)` when the file exists, and `customIdentifier = ShareSuggestionID.conversation(gateway:handle: member.profile)`. A member on another computer (`isPeer`) gets neither, since its profile name may equal a local Bot's.
- `speakableGroupName`: the room's name.
- `conversationIdentifier` and the interaction's `groupIdentifier`: `ShareSuggestionID.room(...)`.
- `content`: nil, so the message itself is never donated.

It is called from:
- `GroupChatModel.send()` and `sendSpoken(_:)`, the person's own messages, when the model's roster is still there. A widget answer (`sendWidgetAnswer`, a tap on a card's button) isn't a message the person wrote to the team, so it doesn't donate.
- `PushResponder.reply` on a room notice, when `roster.groupRooms.room(id)` is known.

**A team's notification.** `NotificationService.communicate`, for a `.message` notice with a `roomID` and a known gateway:
- uses `ShareSuggestionID.room(gateway: appID, roomID:)` as the intent's `conversationIdentifier` and the interaction's `groupIdentifier`, recording the key in `PushShared.shareSuggestions` before donating.

`threadIdentifier`, `speakableGroupName` and the recipients (me and the sender, with the sender's identity as today) are unchanged. The sender's custom id no longer steers matching, because a group intent goes by its conversation id.

**Cleanup.** `ShareInbox.reconcileSuggestions`, on a Bot Mode gateway whose roster came from a live list with at least one profile (hidden ones included), deletes the ledger keys outside a present set. That set is the visible Bots' names plus the room keys:
- when the room list is known complete, the room keys are those of the rooms in the list. Complete means `groupRooms.hasListed`, `groupRooms.isAvailable`, and the latest refresh read `groups.list` successfully with fewer than 100 raw rows (a new `GroupRooms.listIsComplete`, set by every `refresh` and false after a failed or skipped read, so neither a local create or disband nor a stale list changes the answer);
- otherwise (not listed yet, group chats unavailable, or the last answer a full page of 100 that may hide more rooms), every room key the ledger holds on that gateway is kept. The check runs inside the queue against the ledger as it is then, so a team donated after the sync started is kept too.

A disbanded room leaves the list, so its entry is deleted at the next sync while the list is complete. On a gateway whose last answer was a full page, a disbanded team's entry stays until an answer holds fewer than 100 rooms or the gateway is removed; iOS may keep offering it meanwhile; the room is no longer in the catalog, so tapping it opens the Hermes sheet on the usual default. Removing the gateway deletes every key on it; turning Bot Mode off deletes every key except the gateway's own handle, through the existing paths.

```
Send to a team (GroupChatModel.send / sendSpoken, PushResponder.reply)
    └─▶ ShareSuggestions.sent(toRoom:) ─▶ ledger key room/<id> ─▶ INInteraction (outgoing group, groupIdentifier <gw>/room/<id>)
Team notification (NotificationService) ─▶ same id, incoming ─▶ one people-row entry per team
ShareInbox.syncCatalog ─▶ ShareDestination(.newChat), ShareDestination(.room) ─▶ App Group catalog
Share sheet: people-row tap ─▶ match <gw>/room/<id> ─▶ team picked │ picker ─▶ New chat or team
StagedShare ─▶ runDelivery ─▶ startNewChat() + receiveShared │ selection .group(id) + GroupChatModel.receiveShared(text:)
```

**A team's picture.** (Amended after hands-on QA, at the user's request.) A team shows the picture the app gives it, `GroupAvatar` (`App/Views/Groups/GroupParts.swift`): two member faces overlapping, the front one cut out along its outline. At rest its order matches the inbox's (`InboxRows` `faces(room:working:roster:)` with no one working): the first known member in front, the second behind.
- **Drawn:** `PushCenter.renderFaces(for:)` already saves each Bot's face where the extensions read it. It also saves each listed team's picture to `PushShared.roomFaceURL(gateway:room:)`, `Faces/<gateway-uuid>/rooms/<safe room id>-<hash>.png` (the hash is the first 8 hex digits of the raw id's SHA-256, so ids that sanitize alike never share a file): `GroupAvatar` at 40 pt, rendered at 3×. A team is drawn again when its picture's members (the two shown, by profile and appearance) change, kept in a `faces.rooms.<gateway-uuid>` signature map in the App Group's defaults, and otherwise whenever its file is missing. This part is checked on every pass of the existing loop, since a team appears long after its gateway's first pass. It touches the disk only when the rooms or their members changed in memory, or 10 min after its last disk pass; a member whose photo isn't cached yet holds its team back to a later pass. While the room list is complete (the Cleanup rule), files of teams no longer listed are deleted.
- **A team with one known member** shows that member's face alone. **With none** (every member a peer or unknown), no file is written and the glyph stays.
- **Given to iOS:** the outgoing team donation and the team's notification each set the picture on the intent's group name: `intent.setImage(INImage(imageData:), forParameterNamed: \.speakableGroupName)`, read off the main actor like the Bot faces. Without a file, neither sets one and iOS draws the members as today.
- **In the Hermes sheet:** the team's row and tile draw that file the way a Bot's face is drawn (`ShareSheetModel.face(for:)` also reads `roomFaceURL` for `.room`), and fall back to the `person.3` glyph without one.

**Reuse checked.**
- Room open: `sidebarMode = .bots` and `selection = .group(id)`, what a room notification's tap sets (`PushCenter.go(to:)`). Room lookup: `GroupRooms.chat(for:)`, a separate call. The room's newest message time comes from `GroupRooms.lines`.
- New chat: `startNewChat()`, as ⌘N.
- Ids and cleanup: the existing `ShareSuggestionID.conversation`, `ShareSuggestionLedger` and `ShareSuggestions` queue.
- Drawing: `ShareGlyphCircle` for avatars; `GroupAvatar`, `ImageRenderer` and the `Faces/` folder of `renderFaces` for a team's picture.
- Searched and not found: no existing group-conversation donation for outgoing messages, and no text-only reason in `ShareUnavailableReason`.

### Alternatives considered

| Option | Rejected because |
| --- | --- |
| New chat as `Kind.gateway` on every gateway, a Bot only when it carries a handle | It ties a chat to Bot-ness through data (`botHandle`) rather than the kind; the user asked for new chat apart from Bots ("skip new chat on bot"). |
| New chat as a picker action outside the catalog | The sheet's memory (`ShareStore.lastPickedDestinationID`), default and strip all work on catalog ids, so it couldn't be remembered as the person's usual target. |
| New chat inside `recentChats(for:)` | `defaultDestination`'s last fallback would turn into New chat when no Bot is eligible, silently changing today's default. |
| Teams in the Hermes sheet only | The user chose the people row too. Without donations, the people row's team entries (from notifications) would still open the sheet on a member Bot or the default, never the team. |
| Keep a team's notification id `room:<id>` and donate outgoing with the same id | `room:<id>` names no gateway, so two gateways' rooms with one id would collide. Its group would also be unknown to the ledger, so it couldn't be deleted with the gateway. |
| A separate ledger for teams | `parse` already splits at the first "/", so `room/<id>` keys fit the Bots' ledger and its record, queue and delete paths unchanged; a second store would duplicate them. |
| Inline text files into a team's message | Changes what the person shares into something else (file contents in a chat line); refusing with "Text and links only" is plainer. |

### Risks and mitigations

| Risk | Mitigation |
| --- | --- |
| A catalog written by this build is read by an older Share Extension, which can't decode the new kinds | The app and its extensions ship in one bundle. A failed decode reads as an empty catalog (`ShareStore.catalog()`), and the app writes a new one at its next sync. |
| A team share loses its photos or files | The sheet dims every team for such a share ("Text and links only"), and Open in Hermes needs an eligible pick; a staged team share that still carries attachments goes to a new chat instead. |
| A gateway has more than 100 rooms | The app asks `groups.list` for 100, so rooms past those may be missing from the sheet. Cleanup deletes room keys only while the last answer held fewer than 100 rooms and group chats are available, so an unlisted team keeps its entry. |
| The room was disbanded between sync and delivery | Delivery starts a new chat on the gateway with the text instead. |
| The rooms aren't listed yet when the share arrives (cold launch) | Delivery waits for `groupRooms.hasListed` up to 5 s, as it waits for the roster. A room still unknown after that takes the disbanded path. |
| Changing a team notification's `conversationIdentifier` changes how its notifications group | `threadIdentifier` stays `room:<id>`, the system's notification grouping key, and `speakableGroupName` stays the room's name; checked on a device with push (Test notes). |
| Cleanup deletes a team before the room list arrives, or while group chats are unavailable | Until the list is known complete (`hasListed`, `isAvailable`, `listIsComplete`), every room key the ledger holds on that gateway is kept. |
| A member on another computer (`isPeer`) shares a profile name with a local Bot | A peer's `INPerson` gets no image and no custom id; iOS draws initials. |
| Two Bot Mode gateways show two "New chat" rows | Their subtitle, VoiceOver label and "Where it goes" name the gateway. |
| A share suggestion picks New chat | `match` finds `newChat` by neither handle, key nor session; a test pins it. |
| The people row shows a team only after iOS decides to | iOS ranks the row; checked on a device after a few sends (Test notes). The Simulator never shows the row. |

## Implementation plan

### Change list

| Path | Action | What changes and why |
| --- | --- | --- |
| `Packages/HermesKit/Sources/HermesPush/ShareCatalog.swift` | Modify | **Kinds:** `Kind` gains `newChat` and `room(roomID: String)`, with the doc comments in Proposed design. `init` sets `id` to `"\(gatewayID.uuidString)/new"` and `"\(gatewayID.uuidString)/room/\(roomID)"`. `isBot` returns false for both. **Refusals:** `ShareUnavailableReason` gains `textOnly`. `accepts` returns false for a `.room` when `requirements.hasImages \|\| hasBinaryFiles \|\| hasTextFiles`. `unavailableReason` returns `.textOnly` for such a room before the existing checks. **New lists:** `public func newChats(for requirements: ShareContentRequirements = .init()) -> [ShareDestination]` returns eligible `.newChat`s, preferred gateway first, then `gatewayName` by `localizedStandardCompare`. `public func rooms(for requirements: ShareContentRequirements = .init()) -> [ShareDestination]` returns eligible `.room`s, `updatedAt` newest first (nil last), then preferred gateway, then `title` by `localizedStandardCompare`. **Consumers:** `pickerSections(matching:)` returns `(bots: [ShareDestination], rooms: [ShareDestination], chats: [ShareDestination])` with `chats = newChats() + recentChats()`, each filtered by `matches`. `suggestion` matches in `bots + rooms + recentChats`. `strip` looks the suggestion up in `bots + rooms + chats`, and the last pick in `eligibleChats + rooms + newChats` (each `for: requirements`). `defaultDestination` looks the last pick up in `eligibleBots + eligibleChats + rooms + newChats`, and returns `eligibleBots.first ?? eligibleChats.first ?? newChats(for: requirements).first`. **Matching:** `matchesHandle` also returns true for `.room(let id)` when `"room/" + id.lowercased() == handle`. In `match`'s conversation step, a conversation with the prefix `room:` is looked up among rooms only, before the session switch: `.room(let id)` matches `conversation == "room:\(id)"`. In the session switch, `.room` and `.newChat` return false. The room candidates are searched in `rooms(for:)` order, so a legacy id on two gateways takes the newest active room. The title fallback and the unscoped-handle fallback skip `.room` destinations. **Docs:** update the doc comments of `defaultDestination`, `strip` and `pickerSections`. |
| `Packages/HermesKit/Sources/HermesPush/ShareSuggestionID.swift` | Modify | `ShareSuggestionID` gains `public static func roomKey(_ roomID: String) -> String` (`"room/" + roomID.lowercased()`) and `public static func room(gateway: UUID, roomID: String) -> String` (`conversation(gateway: gateway, handle: roomKey(roomID))`). `ShareSuggestionLedger` gains `public func keys(gateway: UUID) -> Set<String>` (the stored keys, empty when none). |
| `App/Model/ShareSuggestions.swift` | Modify | **Imports:** add `import HermesKit` (for `GroupRoom`). **New entry point:** `static func sent(toRoom room: GroupRoom, in roster: BotRoster)`. It builds `id = ShareSuggestionID.room(gateway: roster.botID, roomID: room.id)` and the members' `(name, handle, profile, isPeer, faceURL)` on the main actor (`faceURL` and `profile` only for non-peers). It records `roomKey(room.id)` synchronously, then hands the shared helper a builder. **The intent:** recipients are one `INPerson` per member: `personHandle` the member's `handle` (`.unknown`), `displayName` its `name`; a non-peer also gets `image` (its face, when the file exists) and `customIdentifier` `ShareSuggestionID.conversation(gateway:handle: member.profile)`, a peer gets neither. `speakableGroupName` is `INSpeakableString(spokenPhrase: room.name)`, `conversationIdentifier` is `id`, `content` is nil; `direction` is outgoing and `groupIdentifier` is `id`. **Logging:** the same messages as the Bot donation. **Refactor:** the shared queue work moves into a private `donate(gateway: UUID, key: String, build: @escaping @MainActor () async -> INInteraction)` used by both entry points. Inside the queue it records the key again, awaits `build` (which reads faces with `Task.detached`), donates and logs. As today, every `Intents` use sits in each function's own `#if os(iOS)` block, so the Mac build compiles the entry points as no-ops. **Cleanup:** `forgetMissing(gateway:present:)` gains `keepingRooms: Bool = false`. When true, the groups to delete are computed inside the queue and leave out every `room/` key the ledger holds at that moment. **Team picture:** the builder reads `PushShared.current.roomFaceURL(gateway:room:)` off the main actor with the member faces and, when the file exists, calls `intent.setImage(INImage(imageData:), forParameterNamed: \.speakableGroupName)`. The class doc comment names teams. |
| `App/Model/GroupChats.swift` | Modify | **Receiving a share:** `GroupChatModel` gains `func receiveShared(text: String)`, which trims `text` and, when it isn't empty, sets `draft` to it or to `"\(existing)\n\n\(text)"`, as `ConversationModel.receiveShared` does. **Complete list:** `GroupRooms` gains `private(set) var listIsComplete = false`. Every `refresh` that reaches the list step sets it: true only when this refresh's `groups.list` read succeeded and its raw `rooms` array (before parsing and the disbanded filter) held fewer than 100 rows; false when the read failed, wasn't made, or the driver is off. So a stale or emptied list never counts as complete. `create` and `disband` leave it alone. **Donating:** `send()` and `sendSpoken(_:)` add `if let roster { ShareSuggestions.sent(toRoom: room, in: roster) }` after `post(text)`; `roster` is the model's weak optional, so a closed workspace donates nothing. |
| `App/Model/ShareInbox.swift` | Modify | **`syncCatalog`:** the `if workspace.bot.backend == nil { …kind: .gateway… }` block gains an `else` branch (comment "A Bot Mode gateway offers a new chat and its teams besides its Bots (§8.2)"). It appends `ShareDestination(gatewayID: workspace.id, gatewayName: gatewayName, installationID: installationID, kind: .newChat, title: "New chat", botHandle: nil, updatedAt: nil, supportsImages: supportsImages, supportsBinaryFiles: supportsBinaryFiles, isPrimaryBot: false)`. When `let rooms = workspace.roster?.groupRooms, rooms.isAvailable`, it also appends, for each `room in rooms.rooms`, `ShareDestination(gatewayID:…, gatewayName:…, installationID:…, kind: .room(roomID: room.id), title: room.name, botHandle: nil, updatedAt: rooms.lines[room.id]?.at ?? room.updatedAt, supportsImages: false, supportsBinaryFiles: false, isPrimaryBot: false)`. **`reconcileSuggestions`:** in the Bot Mode branch, `present` becomes the visible Bots' names plus, when `rooms.hasListed && rooms.isAvailable && rooms.listIsComplete` (with `rooms = roster.groupRooms`), `Set(rooms.rooms.map { ShareSuggestionID.roomKey($0.id) })`. Otherwise it passes `keepingRooms: true` to `forgetMissing`, so every room key the ledger holds when the queued cleanup runs is kept. **`runDelivery`:** the wait loop's `loading` also counts `share.destination.kind` being `.room` while `workspace.roster?.groupRooms.hasListed != true`. `case .gateway:` becomes `case .gateway, .newChat:`. A new `case .room(let roomID):` sets `sidebarMode = .bots`. If the share has no attachments and `workspace.roster?.groupRooms.chat(for: roomID)` exists, it sets `selection = .group(roomID)` and keeps that chat for staging. Otherwise (room gone, or attachments present) it falls back to `sidebarMode = .chats` and `startNewChat()`. **Staging:** the tail calls `roomChat.receiveShared(text: share.composedText)` when a room chat was kept, else `workspace.currentConversation.receiveShared(...)` as today. Attachments are loaded only in the second case. |
| `Push/App/PushResponder.swift` | Modify | `reply`: after the room's `groups.send` succeeds, if `workspace.roster` exists and `roster.groupRooms.room(room)` returns a room, call `ShareSuggestions.sent(toRoom:in:)` with them (comment: "A reply is a message the person sent the team (§8.6)."). |
| `Push/NotificationService/NotificationService.swift` | Modify | `communicate`: `suggestionID` becomes `ShareSuggestionID.conversation(gateway:handle:)` for `.reply` (as now), or `ShareSuggestionID.room(gateway:roomID:)` for a `.message` with `notice.roomID`, both only with a known `gateway`. A room message's sender keeps its existing `customIdentifier` and `personHandle`. Recording before donating writes `handle` for a reply and `ShareSuggestionID.roomKey(roomID)` for a room message. Update the comment that says a room's message "stays a conversation of its own". **Team picture:** for a room message with a known gateway, when `shared.roomFaceURL(gateway: gateway.appID, room: roomID)` has a file, `intent.setImage(INImage(imageData:), forParameterNamed: \.speakableGroupName)` before donating. |
| `Share/ShareSheetView.swift` | Modify | **Copy:** `goesToLine` gets `case .gateway, .newChat:` ("Starts a new chat on \(gatewayName)") and `case .room:` ("Goes to the \(title) group chat on \(gatewayName)"). `ShareRowCopy.subtitle` gets `.newChat`: `gatewayName`; `.room`: `"Group chat · \(gatewayName)"`. `ShareRowCopy.spokenLabel` gets `.newChat`: `"New chat on \(gatewayName)"`; `.room`: `"\(title), group chat on \(gatewayName)"`. `ShareRowCopy.reasonText` gets `.textOnly`: "Text and links only". **Strip tile:** its `spokenLabel:` argument becomes `ShareRowCopy.spokenLabel(destination, reason: nil)`. **Avatar:** `ShareAvatar`'s last branch draws `ShareGlyphCircle` with `"square.and.pencil"` for `.newChat`, `"person.3"` for `.room`, else `"bubble.left"`. **Picker:** `SharePickerPage` shows sections "Bots", "Group chats" (when `sections.rooms` isn't empty) and "Chats" (was "Recent chats"). Its no-match state checks all three, and its hint becomes "Try a different word.". |
| `Share/ShareViewController.swift` | Modify | **Team picture:** `face(for:)` returns the image at `PushShared.current.roomFaceURL(gateway:room:)` for a `.room` destination (cached like a Bot's), else as today. **Group intents:** `intentHint` returns `ShareIntentHint(conversationIdentifier: intent.conversationIdentifier)` alone when `intent.speakableGroupName != nil`, so a team's member never outranks the team (comment: "A group intent names its conversation; its recipients are members (§8.6)."). One-to-one intents are unchanged. **Picker:** `chooseFirstMatch` picks from `sections.bots + sections.rooms + sections.chats`. |
| `Packages/HermesKit/Tests/HermesKitTests/ShareSheetTests.swift` | Modify | Tests for Test notes 1 to 7, under `// MARK: - New chat and teams`. Update `pickerSectionsKeepEveryDestinationAndSearchIgnoresCaseAndAccents` for the three-part tuple, keeping its expectations. |
| `Packages/HermesKit/Tests/HermesKitTests/ShareSuggestionTests.swift` | Modify | Tests for Test notes 8 and 9. |
| `docs/composer.md` | Modify | **§8.2:** bullets after the `Kind.gateway` one. "A gateway with Bot Mode on also offers New chat (`Kind.newChat`): not a Bot, no face and no suggestion; a share to it starts a new chat there, as New Chat (⌘N) does." "Each of its Bot teams (`Kind.room`) is a destination: text and links only (photos and files read "Text and links only"); a share opens the team with the text in its composer, or a new chat if the team was disbanded." **The picker:** "Bots, then Group chats, then Chats (New chat on each Bot Mode gateway, then recent chats)". **The default:** append "; a team only when suggested or picked last; New chat only when picked last or when nothing else can take it". Add the two new where-it-goes lines. **§8.6:** "What donates" adds sends to a team (`GroupChatModel.send`, `sendSpoken`, Reply… on a room notice) as an outgoing group conversation with the members and the team's name, and that a room notice names the team the same way (`<gateway-uuid>/room/<id>`). "Removal" adds disbanded teams, kept until the room list is read and while it is a full page of 100. §8.2 also notes that a group intent (a team) is matched by its conversation id alone. **Phase 4:** §8.2 says a team's row shows its picture (`GroupAvatar`, as in the inbox), and §8.6 that the donation and the notice carry it. |
| `Packages/HermesKit/Sources/HermesPush/PushShared.swift` | Modify | **Team pictures:** `public func roomFaceURL(gateway appID: UUID, room roomID: String) -> URL?`, beside `faceURL`: `Faces/<appID>/rooms/<safe>-<hash>.png`, where `<safe>` is the lowercased room id filtered as `faceURL` filters a Bot's name (`x` when empty) and `<hash>` the first 8 hex digits of the raw id's SHA-256. `public func roomFaceSignatures(gateway:) -> [String: String]` and `setRoomFaceSignatures(_:gateway:)` under the key `faces.rooms.<appID>`. |
| `Push/App/PushCenter.swift` | Modify | **Team pictures:** a new `renderRoomFaces(for workspace: BotWorkspace)` (iOS only), called on every pass of the loop that calls `renderFaces` for an online gateway, outside its 10-min gate. For each room in `roster.groupRooms.rooms` while `isAvailable`, it picks the front and back members as the Proposed design says, with appearances from `roster.bot(named:)` and `roster.appearance(for:)`, peers skipped. Its signature joins, for front then back, `"\(appearance.id):\(String(describing: appearance.look)):\(appearance.imageURL.map { String($0.suffix(64)) } ?? "")"` with `|` (stable across launches, unlike `hashValue`). It renders when the signature differs from the stored one or the file is missing: `ImageRenderer(content: GroupAvatar(front:back:size: 40))` at scale 3, PNG, atomic write, `logQuiet` on failure as `renderFaces` does. When the list is complete (`hasListed && isAvailable && listIsComplete`) it deletes `rooms/` files and signatures of rooms no longer listed. |
| `docs/bots-groups-skills.md` | Modify | §2: one line after the rooms table: "A team is a share destination and, once messaged, a group contact in the system share sheet ([composer.md](composer.md) §8.2, §8.6)." |
| `docs/specs/share-chats-and-teams/TECHDESIGN.md` | Modify | Status set to Approved after review. |

### Steps

1. **Phase 1, catalog and its readers:**
   - The changes: the `ShareCatalog.swift` and `ShareSuggestionID.swift` changes, the `ShareSheetView.swift` and `ShareViewController.swift` changes, and the `runDelivery` arms in `ShareInbox.swift`. `GroupChatModel.receiveShared` is included because `runDelivery` needs it. Plus the tests.
   - Nothing writes the new kinds yet, so the app behaves as before.
   - At the end, `(cd Packages/HermesKit && swift test)` passes, and the iPhone and Mac builds succeed with zero warnings (`AGENTS.md`, Build and test).
2. **Phase 2, the app offers them:** the `syncCatalog` and `reconcileSuggestions` changes, with what `reconcileSuggestions` needs: `forgetMissing`'s `keepingRooms` in `ShareSuggestions.swift` and `GroupRooms.listIsComplete` in `GroupChats.swift`. At the end, the same three checks pass, and Test notes 10 to 12 pass against the mocks.
3. **Phase 3, teams in the people row:**
   - The changes: the rest of `ShareSuggestions.swift`, `GroupChats.swift` (donation), `PushResponder.swift` and `NotificationService.swift` changes, and the `docs/composer.md` and `docs/bots-groups-skills.md` edits.
   - At the end, the same three checks pass and Test note 13 passes on the simulator. Test note 14 runs on a device and its outcome is reported, not a gate, because iOS decides when the people row shows a team.

4. **Phase 4, a team's picture** (amendment): the `PushShared.swift` and `PushCenter.swift` rows, the team-picture parts of the `ShareSuggestions.swift`, `NotificationService.swift`, `ShareViewController.swift` and `docs/composer.md` rows. At the end the same three checks pass and Test note 15 passes on the simulator.

### Test notes

1. **New chat shape:** `ShareDestination(gatewayID: A, gatewayName: "Home", kind: .newChat, title: "New chat")` has id `"<A>/new"` and `isBot == false`. It is returned by `newChats()` only, never by `bots()`, `rooms()` or `recentChats()`. It round-trips through `JSONEncoder` and `JSONDecoder` unchanged.
2. **Team shape:** `kind: .room(roomID: "launch-crew-a1b2c3")`, title "Launch Crew", on gateway A, has id `"<A>/room/launch-crew-a1b2c3"` and `isBot == false`.
   - It is returned by `rooms()` only, and round-trips.
   - `accepts` is true for `.init()` and false for `hasImages`, `hasBinaryFiles` and `hasTextFiles`.
   - `unavailableReason` is `.textOnly` for each of those three.
3. **Order:** New chats on "Work" (A) and "Home" (B) with `preferredGatewayID: A` come A first. With no preferred gateway, "Home" comes first. Rooms with `updatedAt` t2 > t1 come t2 first, and a room with nil `updatedAt` comes last.
4. **Picker:** `pickerSections()` returns rooms in `rooms` and chats as `[New chat, recent chats…]`. `pickerSections(matching: "launch")` keeps the room only; `matching: "new"` keeps New chat; `matching: "zzz"` returns all three empty.
5. **Strip and default:** with Bots, a recent chat, a room and a New chat:
   - `strip()` has no room and no New chat;
   - `strip(lastPickedID: <room id>)` ends with the room, and `strip(lastPickedID: <new chat id>)` ends with New chat;
   - `defaultDestination(lastPickedID: <room id>)` returns the room;
   - `defaultDestination()` returns the first Bot.

   With only a room and a New chat, `defaultDestination()` returns New chat, never the room. With requirements `hasImages` and a last pick of the room, `defaultDestination` skips the room.
6. **New chat never matches:** with only a New chat on A, `suggestion(intentHandle: "new")`, `suggestion(intentCustomIdentifier: "<A>/new")` and `suggestion(conversationIdentifier: "<A>/new")` all return nil.
7. **Team matching:** with the room on A and a room with the same id on B:
   - `suggestion(conversationIdentifier: ShareSuggestionID.room(gateway: A, roomID: "Launch-Crew-A1B2C3"))` returns A's room (case-insensitive);
   - `suggestion(conversationIdentifier: ShareSuggestionID.room(gateway: B, roomID: "launch-crew-a1b2c3"))` returns B's;
   - with a Bot on A whose `sessionID` is `"launch-crew-a1b2c3"`, `suggestion(conversationIdentifier: "room:launch-crew-a1b2c3")` still returns a room, never that Bot;
   - `suggestion(conversationIdentifier: "room:launch-crew-a1b2c3")` returns the room with the newer `updatedAt` of the two;
   - `suggestion(intentHandle: "Launch Crew")` returns nil (no title fallback for rooms);
   - `suggestion(for: .init(hasImages: true), conversationIdentifier: <A's id>)` returns nil.

   The `intentHint` group rule is pinned in the Share Extension, outside the package: an intent with `speakableGroupName`, a member recipient whose custom id is A's Bot `ada`, and A's room id as conversation yields a hint with the conversation id only, so the sheet picks the team (checked by Test note 14 on a device).
8. **Team ids:** `ShareSuggestionID.roomKey("Launch-Crew")` is `"room/launch-crew"`. `ShareSuggestionID.room(gateway: A, roomID: "Launch-Crew")` is `"<A>/room/launch-crew"`, and `parse` of it gives `(A, "room/launch-crew")`.
9. **Ledger with teams:** after `record(A, "ada")` and `record(A, "room/launch-crew")`:
   - `keys(gateway: A)` is both;
   - `missing(gateway: A, present: ["ada"])` is `["<A>/room/launch-crew"]`, and `missing(gateway: A, present: ["ada", "room/launch-crew"])` is empty;
   - `remove(groups: ["<A>/room/launch-crew"])` leaves `keys(gateway: A) == ["ada"]`.
10. **Mock, New chat:**
    - Run `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`, and launch with `-HERMES_BOOTSTRAP_URL http://127.0.0.1:18642 -HERMES_BOOTSTRAP_KEY dev-key-0123456789abcdef -HERMES_BOOTSTRAP_BACKEND http://127.0.0.1:19119`.
    - In Safari, share a page to Hermes and tap More. The picker shows Bots, then Group chats (the mock's rooms), then Chats with "New chat" (subtitle "Hermes", the bootstrap's default gateway name) on top.
    - Pick New chat: the line reads "Starts a new chat on Hermes.".
    - With the app's composer empty, tap Open in Hermes: Hermes shows a new, empty chat with the link in the composer, unsent. Share again: New chat is preselected and is in the strip with the pencil glyph.
11. **Mock, team:**
    - Same setup. Pick the mock's "Launch crew" (room id `launch-crew`, `Tools/mock-hermes/chats.py`).
    - The line reads "Goes to the Launch crew group chat on Hermes.". Open in Hermes: the room opens with the link in its composer, unsent.
    - Share a photo from Photos: every team row is dimmed with "Text and links only".
12. **Gateway without Bot Mode:** relaunch with `-HERMES_BOOTSTRAP_BACKEND none` (or `xcrun simctl uninstall` the app first, then launch without a backend flag), against the same mock gateway. The sheet has no "New chat" row and no Group chats. The gateway's own row still reads "New chat · <gateway>".
13. **Team donation, simulator:**
    - Relaunch with note 10's flags, which links Bot Mode again after note 12. Send a message in "Launch crew".
    - The log reads "donated a share suggestion": `xcrun simctl spawn booted log show --last 5m --info --debug --predicate 'subsystem == "co.caffeinatedcode.hermes" AND category == "share"'` (debug logging on first: `xcrun simctl spawn booted log config --subsystem co.caffeinatedcode.hermes --mode "level:debug,persist:debug"`).
    - The ledger holds `room/launch-crew` under the gateway: open the App Group container (`xcrun simctl get_app_container booted <app bundle id> <HermesAppGroup from the app's Info.plist>`) and decode the `share.suggestions` value in `Library/Preferences/<HermesAppGroup>.plist`, which is JSON stored as data: `python3 -I -c 'import plistlib,json,sys; print(json.dumps(json.loads(plistlib.load(open(sys.argv[1],"rb"))["share.suggestions"]), indent=1))' <plist path>`.
    - Disband the room in Group Settings (Delete Group). After the next sync, that key is gone (the mock's list is under 100 rooms).
14. **Device (signed with your own team and App Group):**
    - Send to a team twice, then share a link. Look for the team in the people row as a group, with the members' faces. iOS decides when it appears: if it doesn't, record "not surfaced", and skip the two tap checks below.
    - Tap it: the Hermes sheet opens with the team picked, not a member Bot.
    - Share a photo and tap the team: the team row is dimmed with "Text and links only", and the selection is the usual default.
    - With push on, a room notification still groups with that room's earlier notifications.
    - The team's entry and its notifications show the team's picture (two member faces), as in the app's inbox.
15. **Team picture, simulator:**
    - After launch with note 10's flags, `Faces/<gateway-uuid>/rooms/launch-crew-bf54c50c.png` exists in the App Group container. Open it: two member faces overlapping, the same pair the inbox row for "Launch crew" shows.
    - Share a link and tap More: the "Launch crew" row shows that picture, not the `person.3` glyph.
    - Disband the room (as in note 13) and relaunch: the file is gone.

### Out of scope

- A New chat that picks a Bot, profile, model or project; creating a team from the sheet.
- Photos or files to a team, and inlining text files into a team's message.
- Donating recent one-to-one chats to the people row.
- Renaming or reordering the Bots section, or changing the 25-chat cap in `syncCatalog`.
- The Mac: it has no Share Extension.
