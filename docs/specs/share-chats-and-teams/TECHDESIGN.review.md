# Review: docs/specs/share-chats-and-teams/TECHDESIGN.md

Standard: `~/.claude/plugins/cache/omni-core/core/9.0.0/skills/core-tech-design/references/standard.md` · Depth: Full · Round: 3 · Date: 2026-12-14

Status: accepted

Accepted by the user after round 3 (2026-12-14). Every finding from rounds 1 to 3 is fixed in the document. The round-3 edits (the `listIsComplete` rule, test note 13's decode step, the Cleanup and Goals wording) have not been re-checked by a reviewer.

## Reviewers

| Lens | Round | Status | Findings |
| --- | --- | --- | --- |
| newcomer | 1 | completed (`ast-l`, codex gpt-6.3-astra:low) | 4 |
| developer | 1 | completed (`ast-m`, codex gpt-6.3-astra:medium) | 14 |
| auditor | 1 | completed (`ast-m`, same seat as developer) | 13 |
| newcomer | 2 | completed (`ast-l`, retried once: the first run could not read the file under a "run nothing" packet) | 6 |
| developer | 2 | completed (`ast-m`) | 4 |
| auditor | 2 | completed (`ast-m`, same seat as developer) | 2 |
| newcomer | 3 | completed (`ast-l`) | 2 |
| developer | 3 | completed (`ast-m`) | 2 |
| auditor | 3 | completed (`ast-m`, same seat as developer) | 1 |

Merged duplicates: developer-1-1 + auditor-1-1, developer-1-2 + auditor-1-4, developer-1-3 + auditor-1-11, developer-1-4 + auditor-1-5, developer-1-6 + auditor-1-12, developer-1-10 + auditor-1-8. 25 distinct findings, all ruled `fix`. Every edit below was applied on 2026-12-14 (user: "Apply all").

## Escalations

None.

## Findings

### developer-1-2 + auditor-1-4 · High · Proposed design, `match`; change list `ShareViewController.swift`

- Finding: a team's own donation never matches the team. `intentHint` passes the first non-me recipient's `customIdentifier` (a member Bot's id), and `match` returns on that scoped custom-id lookup before it reads the conversation id, so the sheet picks the member Bot.
- Evidence: `Share/ShareViewController.swift` `intentHint` (65–72); `ShareCatalog.match` checks the custom id first.
- Ruling: fix. Checked in code.
- Edit: `intentHint` treats an intent with `speakableGroupName` as a group: it passes only `conversationIdentifier`, no custom id and no handle. Add this to the `ShareViewController.swift` row and to Proposed design's matching row. Test note 7 adds an intent-shaped case: a member's custom id plus a team's conversation id selects the team.

### developer-1-1 + auditor-1-1 · High · Goals, Problem, Delivery (New chat)

- Finding: "opens an empty draft" is false. `startNewChat()` reuses the current draft when its transcript is empty, so unsent composer text, attachments and project stay, and `receiveShared` appends the share to them.
- Evidence: `App/Model/BotWorkspace.swift` `startNewChat` (965–978); `ConversationModel.isEmpty` (1325) counts only items, pending user and live turn; `receiveShared` (2274–2290) appends.
- Ruling: fix. This matches ⌘N's behaviour; the design keeps it and states it.
- Edit: Goals and Delivery say "a new chat (or the unsent draft New Chat would reuse), with the share added to its composer, unsent". Problem's "opens an empty draft" becomes "opens a new draft, reusing an unsent one". Test note 10 starts from an empty composer.

### developer-1-3 + auditor-1-11 · High · Test notes 7 and 14

- Finding: "opens with the team picked. A photo share dims it" can't both hold: an ineligible destination can't stay selected, and the model recomputes the default.
- Evidence: `ShareSheetModel.selected`, `strip`, `canOpen`, `finishLoading` (`Share/ShareViewController.swift` 205–224).
- Ruling: fix.
- Edit: Test note 14: with a link, the team is picked; with a photo, the team row is dimmed with "Text and links only" and the default follows the usual order.

### developer-1-4 + auditor-1-5 · High · Goals, Cleanup

- Finding: `groups.list` asks for at most 100 rooms with no paging, so "every room" overstates it, and a room past the first 100 would be read as disbanded and deleted.
- Evidence: `App/Model/GroupChats.swift` `GroupRooms.refresh` (82–92, `limit: 100`); `docs/bots-groups-skills.md:342`.
- Ruling: fix.
- Edit: Goals say "every room Hermes lists (the first 100)". Cleanup treats the list as complete only when it holds fewer than 100 rooms; otherwise it keeps every room key the ledger holds on that gateway.

### auditor-1-2 · High · Problem

- Finding: "nothing donates them" contradicts `NotificationService.communicate`, which donates each room message it shows; "each room message" also overstates it, since notices with hidden details aren't donated.
- Evidence: `Push/NotificationService/NotificationService.swift` `communicate` (160–197), `fill` (114–118).
- Ruling: fix.
- Edit: "Nothing donates a team when the person sends to it. A room notification shown with its details is donated as an incoming group conversation with id `room:<id>`…"

### auditor-1-3 · High · Problem; Alternatives

- Finding: "opens the Hermes sheet with nothing picked" is wrong: `intentHint` extracts the member, and `match`/`defaultDestination` select that Bot or fall back to the usual default.
- Evidence: `Share/ShareViewController.swift` `intentHint` (65–72); `ShareCatalog.match`, `defaultDestination`.
- Ruling: fix.
- Edit: "Tapping it opens the Hermes sheet on the member Bot who wrote, or on the usual default, never on the team." Same wording in the Alternatives row.

### auditor-1-6 · High · Cleanup

- Finding: turning Bot Mode off doesn't delete every key: `reconcileSuggestions` keeps the gateway's own handle there; only `removeBot` deletes unconditionally.
- Evidence: `App/Model/ShareInbox.swift` `reconcileSuggestions`; `App/Model/AppModel.swift:456` `removeBot`.
- Ruling: fix.
- Edit: "Turning Bot Mode off deletes every key on it except the gateway's own handle; removing the gateway deletes them all."

### auditor-1-7 · High · Reuse checked; Delivery

- Finding: a room notification's tap doesn't use `GroupRooms.chat(for:)`; `PushCenter.go(to:)` only sets sidebar mode and selection.
- Evidence: `Push/App/PushCenter.swift` `go(to:_:in:)` (1338–1346); `GroupRooms.chat(for:)` (`App/Model/GroupChats.swift` 249–255).
- Ruling: fix.
- Edit: "Room open: `sidebarMode = .bots` and `selection = .group(id)`, as a room notification's tap does. Room lookup: `GroupRooms.chat(for:)`, a separate call."

### developer-1-10 + auditor-1-8 · High · Change list `GroupChats.swift`

- Finding: "inside their existing guards" can't supply a non-optional `BotRoster`: `roster` is weak optional, `send()` checks only `roster != nil`, `sendSpoken` checks only text.
- Evidence: `App/Model/GroupChats.swift` (406, 697–715).
- Ruling: fix.
- Edit: both paths call `if let roster { ShareSuggestions.sent(toRoom: room, in: roster) }` after `post(text)`.

### auditor-1-9 · High · Test notes 10 and 11

- Finding: the mock gateway's name is "Hermes" unless `HERMES_BOOTSTRAP_NAME` is set, not "Mock Gateway".
- Evidence: `App/Model/AppModel.swift` `bootstrapFromEnvironment` (945–947).
- Ruling: fix.
- Edit: expected copy reads "Hermes" ("Starts a new chat on Hermes.", "Goes to the Launch crew group chat on Hermes.").

### auditor-1-10 · High · Test note 12

- Finding: launching without the backend flag doesn't turn Bot Mode off after note 10's setup; only `-HERMES_BOOTSTRAP_BACKEND none` unlinks, and the URL adds a gateway only when none exists.
- Evidence: `App/Model/AppModel.swift` `bootstrapFromEnvironment` (893–897, 913–923).
- Ruling: fix.
- Edit: note 12 launches with `-HERMES_BOOTSTRAP_BACKEND none` (or after `xcrun simctl uninstall`).

### developer-1-6 + auditor-1-12 · High · Risks; donation

- Finding: a peer (`isPeer`) whose profile matches a local Bot resolves to that Bot's face file, so "peers have no face" isn't guaranteed, and the peer would take the local Bot's suggestion id.
- Evidence: `PushShared.faceURL` (`PushShared.swift` 557–561) keys by gateway and Bot only; `GroupRoom.Member` carries `isPeer` separately.
- Ruling: fix.
- Edit: a peer member's `INPerson` has no image and no `customIdentifier`; only local members get both.

### auditor-1-13 · High · A team's notification

- Finding: setting the sender's `customIdentifier` to the Bot id can't make a member "the same person" in both places: the notice's `handle` prefers `memberID` over `profile`, while the donation uses `profile`.
- Evidence: `NotificationService.communicate` (162); `GroupRoom.members` parses id and profile separately.
- Ruling: fix. With the group-intent fix (developer-1-2) the sender's custom id no longer steers matching, so the change has no purpose.
- Edit: drop the sender `customIdentifier` change for room notices; the notice keeps today's sender identity and changes only the conversation and group ids.

### developer-1-9 · High · Change list `ShareSuggestions.swift`

- Finding: `GroupRoom` lives in `HermesKit`, and the Mac build needs the new `Intents` code behind `#if os(iOS)`; neither is stated.
- Evidence: `App/Model/ShareSuggestions.swift` imports; `GroupRoom` in `Packages/HermesKit/Sources/HermesKit/BotMode/GroupRooms.swift`.
- Ruling: fix.
- Edit: name `import HermesKit` and place `sent(toRoom:in:)`'s body and the shared helper inside the file's existing `#if os(iOS)` block, with the Mac build a no-op.

### newcomer-1-1 · Medium · Proposed design, ids

- Finding: `roster.botID`, `workspace.id` and `gateway.appID` look like three ids for what must be one gateway UUID.
- Evidence: Proposed design, donation and notification sections.
- Ruling: fix.
- Edit: one sentence: all three are the gateway's `BotConfiguration.id`.

### newcomer-1-2 · Medium · Donation

- Finding: a member's `handle` vs `profile` is undefined.
- Evidence: the recipients bullet.
- Ruling: fix.
- Edit: "`profile` is the Bot's identity on the gateway (the key of its chat and face); `handle` is its @mention tag in the room."

### newcomer-1-3 · Medium · Cleanup

- Finding: "whose roster counts (live list, any Bot)" is unclear.
- Evidence: Cleanup paragraph.
- Ruling: fix.
- Edit: "whose roster came from a live list with at least one profile, hidden ones included".

### developer-1-5 · Medium · Matching

- Finding: a legacy `room:<id>` with the same id on two gateways has no rule.
- Evidence: Proposed design matching row; Test note 7.
- Ruling: fix.
- Edit: the first match in `rooms()` order wins (newest active first); Test note 7 states it.

### developer-1-7 · Medium · Change list `ShareSuggestions.swift`

- Finding: the stated order (record, face reads, donate) and the helper signature taking a finished `INInteraction` disagree.
- Evidence: change list row.
- Ruling: fix.
- Edit: the helper becomes `donate(gateway:key:build: @escaping () async -> INInteraction)`; inside the queue it records, awaits `build` (which reads faces), donates and logs.

### developer-1-8 · Medium · Test note 14; Steps phase 3

- Finding: no pass rule if iOS doesn't surface the team.
- Evidence: Risks row on iOS ranking.
- Ruling: fix.
- Edit: phase 3's gate is note 13; note 14 is a device check whose outcome is reported, not a gate.

### developer-1-11 · Medium · Matching

- Finding: rooms could match through `match`'s title fallback or an unscoped handle.
- Evidence: `ShareCatalog.match` title fallback (~303).
- Ruling: fix.
- Edit: rooms match only by the scoped id or a legacy `room:<id>`; the title and unscoped-handle fallbacks skip `.room`.

### developer-1-12 · Medium · Room order

- Finding: design ("newest first, then by title") and change list ("newest, nil last, preferred gateway, title") disagree.
- Evidence: Proposed design "What the sheet reads"; change list `rooms(for:)`.
- Ruling: fix.
- Edit: the design uses the change list's order.

### developer-1-13 · Medium · Change list `ShareInbox.reconcileSuggestions`

- Finding: a room donation recorded after the pre-list snapshot but before queued cleanup runs would be deleted.
- Evidence: change list cleanup row.
- Ruling: fix.
- Edit: `forgetMissing(gateway:present:keepingRooms:)` gains a flag; when set, it keeps every `room/` key it finds in the ledger inside the queue, at run time.

### developer-1-14 · Medium · Delivery

- Finding: a staged room share with attachments would lose them, since the room path reads only text.
- Evidence: change list `runDelivery` row.
- Ruling: fix.
- Edit: a room share carrying attachments goes to a new chat on that gateway instead, like a gone room.

### newcomer-1-4 · Nit · Donation

- Finding: "widget answers" is undefined.
- Evidence: Proposed design, "It is called from".
- Ruling: fix.
- Edit: "a widget answer (`sendWidgetAnswer`, a tap on a card's button)".

## Round 2 findings

Merged: developer-2-2 + auditor-2-2 + newcomer-2-1 (a disbanded team on a full page). 10 distinct findings, all ruled `fix` and applied on 2026-12-14. Each claim was checked in code: `GroupRoomsAvailability.rooms(shown:listed:)` returns `[]` when the driver is off while `hasListed` stays true; `GroupRooms.disband` and `create` change `rooms` locally; `ShareCatalog.match` accepts a Bot's session id as a `:<id>` suffix.

### developer-2-1 · High · Cleanup

- Finding: after a successful list, a room driver that goes away empties `rooms` while `hasListed` stays true, so cleanup would delete every team.
- Evidence: `GroupRoomsAvailability.rooms(shown:listed:)` (`driver == false ? []`); `GroupRooms.refresh`.
- Ruling: fix.
- Edit: room keys are deleted only when the list is known complete: `hasListed && isAvailable && listIsComplete`.

### developer-2-2 + auditor-2-2 + newcomer-2-1 · High · Cleanup, >100 rooms

- Finding: completeness was read from the local count, which `disband` lowers (101 → 99 deletes an unseen team), and "deleted at the next sync" was false on a full page.
- Evidence: `GroupRooms.disband` (`App/Model/GroupChats.swift` 278–281); `refresh` (`limit: 100`).
- Ruling: fix.
- Edit: new `GroupRooms.listIsComplete`, set only by `refresh` from the answer's count (< 100). The Cleanup text says a disbanded team on a full-page gateway keeps its entry until an answer holds fewer than 100 rooms or the gateway is removed, and a share to it falls back to a new chat.

### developer-2-3 · High · Steps, phase 2

- Finding: phase 2 calls `forgetMissing(…keepingRooms:)`, which phase 3 introduces.
- Evidence: Steps.
- Ruling: fix.
- Edit: phase 2 takes `keepingRooms` and `GroupRooms.listIsComplete`; phase 3 takes the rest of `ShareSuggestions.swift`.

### auditor-2-1 · High · Goals, Risks (>100 rooms)

- Finding: "only those (first 100) are destinations" isn't guaranteed: `create` inserts locally without a cap, and the mock ignores `limit`.
- Evidence: `GroupRooms.create` (`GroupChats.swift:258–267`); `Tools/mock-hermes/chats.py` `groups_list`.
- Ruling: fix.
- Edit: Goals say destinations are the rooms in the app's list (what `groups.list` returned, asked for 100, plus rooms made since); the Risks row says rooms past 100 may be missing and keep their entries.

### developer-2-4 · Medium · Matching

- Finding: a legacy `room:<id>` could match a Bot whose session id is `<id>`, because Bots are searched first and the session switch accepts a `:<id>` suffix.
- Evidence: `ShareCatalog.match` conversation switch (`hasSuffix(":\(sessionID)")`).
- Ruling: fix.
- Edit: a `room:`-prefixed conversation is looked up among rooms only, before the session switch; Test note 7 pins it.

### newcomer-2-2 · Medium · Test note 13

- Finding: note 12 turns Bot Mode off and note 13 never turns it back on.
- Evidence: notes 12–13; `AppModel.bootstrapFromEnvironment` relinks a backend when the first gateway has none and the flag isn't `none`.
- Ruling: fix.
- Edit: note 13 starts by relaunching with note 10's flags.

### newcomer-2-3 · Medium · Test note 13

- Finding: no instructions for reading the `share` log or the App Group's `share.suggestions`.
- Evidence: note 13.
- Ruling: fix.
- Edit: the `log config` / `log show` commands and the `simctl get_app_container` + `plutil -p` steps.

### newcomer-2-4 · Medium · Test note 14

- Finding: "the team shows" reads as guaranteed, with no path when iOS doesn't surface it.
- Evidence: note 14 vs the Risks row on iOS ranking.
- Ruling: fix.
- Edit: if the team doesn't appear, record "not surfaced" and skip the tap checks.

### newcomer-2-5 · Nit · Goals

- Finding: "the strip's Bot run" is undefined.
- Ruling: fix.
- Edit: "the strip (the row of tiles at the top of the Hermes sheet, `docs/composer.md` §8.2)".

### newcomer-2-6 · Nit · Test note 7

- Finding: `intentCustomIdentifier: …B…` is ambiguous.
- Ruling: fix.
- Edit: uses `conversationIdentifier: ShareSuggestionID.room(gateway: B, …)`.

## Round 3 findings

Scope: round-2 edits only (user chose one more round at the cap). 5 findings, all checked in code, ruled `fix` and applied on 2026-12-14.

### developer-3-1 · High · Cleanup, `GroupChats.swift` "Complete list"

- Finding: `listIsComplete` stayed true after the driver went off (rooms emptied) and a later list read failed, so cleanup could delete every team.
- Evidence: `GroupRoomsAvailability.rooms(shown:listed:)` (`driver == false ? []`, failed read keeps `shown`); `GroupRooms.refresh`.
- Ruling: fix.
- Edit: every `refresh` sets `listIsComplete`; it is true only when that refresh's `groups.list` read succeeded with fewer than 100 raw rows, false otherwise.

### developer-3-2 · High · `GroupChats.swift` "Complete list"

- Finding: counting the filtered list makes a 100-row answer with one disbanded or unparseable room look complete.
- Evidence: `GroupRooms.refresh` (`rows.compactMap(GroupRoom.parse).filter { $0.disbandedAt == nil }`).
- Ruling: fix.
- Edit: completeness uses the raw `rooms` array count.

### auditor-3-1 · High · Test note 13

- Finding: `plutil -p` shows `share.suggestions` as opaque data; the ledger is JSON-encoded `Data`.
- Evidence: `PushShared.encode` (`JSONEncoder().encode`).
- Ruling: fix.
- Edit: a `python3 -I` one-liner that loads the plist and decodes the JSON value.

### newcomer-3-1 · Medium · Cleanup

- Finding: "a share to it falls back to a new chat" is wrong for a disbanded team still offered by iOS: the room has left the catalog, so the tap gets the usual default.
- Evidence: Proposed design, `defaultDestination` row; Delivery's fallback needs a staged room share.
- Ruling: fix.
- Edit: "the room is no longer in the catalog, so tapping it opens the Hermes sheet on the usual default."

### newcomer-3-2 · Nit · Goals

- Finding: "deleted when it is disbanded" omits the full-page exception.
- Ruling: fix.
- Edit: "deleted when its gateway is removed, or when it is disbanded and the gateway's room list is complete (under 100 rooms; see Cleanup)."

## Observations

Newcomer paraphrase, round 1:

> Hermes will let people share into a fresh chat or an existing Bot team on any gateway with Bot Mode enabled. Shares arrive as unsent drafts, and teams accept only text and links. Hermes will also tell iOS about team conversations so people can select them directly from the system share sheet.
>
> On a Bot Mode gateway, people can share into a Bot's continuous conversation or one of 25 recent chats. Starting a fresh chat requires opening Hermes separately. Team notifications can already cause iOS to suggest a team, but Hermes cannot match that suggestion to a destination. Gateways without Bot Mode already start a fresh chat when selected.

The paraphrase matches the document's intent; its "cannot match" claim is the document's own error (auditor-1-3).

## Settled

| Id | Ruling | Reason |
| --- | --- | --- |
| — | — | Nothing contested or declined in round 1. |
