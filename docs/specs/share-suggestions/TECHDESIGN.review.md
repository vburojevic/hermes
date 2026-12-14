# Review: docs/specs/share-suggestions/TECHDESIGN.md

Standard: `omni-core-skills/skills/core-tech-design/references/standard.md` · Depth: Full · Round: 1 · Date: 2026-12-13

Status: open (round 2 not run; the fixes were applied together with the build)

## Reviewers

| Lens | Round | Status | Findings |
| --- | --- | --- | --- |
| developer (gpt-6.3-astra, medium) | 1 | completed | 17 |
| auditor (gpt-6.3-astra, medium) | 1 | completed | 11 |
| newcomer (gpt-6.3-astra, medium) | 1 | completed | 4 |

## Findings

High

- **Handle fallback crosses gateways** (developer Q1, auditor). Fix, applied: a known gateway prefix scopes the match and returns nil (`ShareCatalog.match`, test 2).
- **Some sends bypass `start`** (`holdForNextTurn`, `PushResponder.reply`; developer Q2, auditor). Fix, applied: both donate.
- **Incoming suggestions can't be removed** (developer Q3). Fix, applied: Bot reply donations share the id and group (`NotificationService`).
- **Draft reuse on the gateway path** (developer Q4). Contest: the existing `.bot` path also appends to the composer (`ShareInbox.runDelivery` → `receiveShared`). Same semantics.
- **Donation and deletion ordering** (developer). Fix, applied: one serial queue.
- **Deletion failure recovery** (developer). Fix, applied: the ledger is changed only after a deletion succeeds.
- **The `BotRoster.swift:493` claim, partial roster reads, profile change and Bot Mode toggle** (auditor, developer). Fix, applied: removal moved to `ShareInbox.syncCatalog`, gated on a live, non-empty list.
- **The installation id exists without registration** (auditor). Fix, applied: the wording now says "missing until the push plugin answers".
- **`removeBot` still has the roster** (auditor). Fix, applied: the ledger is now justified by gateways never loaded and by retries.
- **"Never carry message text"** (auditor). Fix, applied: scoped to outgoing; incoming is a non-goal.
- **No face producer for gateways without Bot Mode** (auditor). Fix, applied: the goal says they show initials.
- **Wrong §8.2 reference** (auditor). Fix, applied: the doc points to §8.6.

Medium

- **Re-donating after relaunch (`sendWaiting`).** Decline: a re-donation is a real send.
- **Hidden Bot donates.** Fix, applied: it must be in `visibleBots`.
- **Opaque pass/fail.** Fix, applied: `share` category logs, plus device test notes.
- **Conversation-id-only match.** Fix, applied.
- **Corrupt ledger.** Fix, applied: it reads as empty, and encode failures are logged.
- **Weak `roster` or `workspace` is nil.** Fix, applied: guarded.
- **Selection changes during attachment load.** Contest, outside: the cause predates this change and applies to every kind.
- **Synchronous I/O on send.** Fix, applied: the face is read off main, and everything is queued.
- **Missing reuse searches.** Fix, applied.
- **Push thread format.** Fix, applied: cited from `notices.py`.
- **Newcomer: undefined "Bot Mode", `kickoffText`, "the plugin" and the `backend.py` path.** Fix, applied.

## Observations

The newcomer's paraphrases matched the intent: a message the person sends donates without its text, a gateway without Bot Mode is one Bot, and the ledger drives deletions.

## Settled

| Id | Ruling | Reason |
| --- | --- | --- |
| developer Q4 | contest | Same append semantics as the existing `.bot` path in `runDelivery` |
| developer selection during load | contest | Predates the change; applies to every kind |
| developer `sendWaiting` re-donation | decline | A re-donation is a real send |
