"""Deterministic deep-return mock fixtures (`--deep-return`, `/api/mock/deep-return/*`):
linked Board card, unlinked turn with same-title Board decoy, deleted Board card 404 preserving
Turn 4 diff access, cross-profile refusal, backend unavailable (Board 503, checkpoint socket closed
1011) with readable transcript + Retry, and checkpoint diff/restore (including busy 4009 refusal, pre-rollback snapshot, and created files
staying on disk).

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_deep_return.py
"""

import json
import unittest

from test_sending import MockCase, Socket, TOKEN


class DeepReturnMockTests(MockCase):
    flags = ("--deep-return",)

    def setUp(self):
        self.events = []
        self.requests = []
        status, body = self.call("POST", "/api/mock/deep-return/reset", {})
        self.assertEqual(status, 200, body)
        self.fixtures = body

    def socket(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(20)
        self.next_id = 0
        return ws

    def test_linked_turn_board_card_and_checkpoint_are_seeded(self):
        status, fixtures = self.call("GET", "/api/mock/deep-return/fixtures")
        self.assertEqual(status, 200)
        self.assertTrue(fixtures["seeded"])
        self.assertEqual(fixtures["scenario"], "linked")

        linked = fixtures["linked"]
        board = fixtures["board_slug"]

        # Board card resolves by explicit ID with PR #142 checks 3/3 passed.
        status, card_body = self.call("GET", f"/api/plugins/kanban/tasks/{linked['board_card_id']}?board={board}")
        self.assertEqual(status, 200, card_body)
        self.assertEqual(card_body["task"]["id"], linked["board_card_id"])
        self.assertEqual(card_body["task"]["session_id"], linked["session_id"])
        self.assertEqual(card_body["task"]["status"], "review")
        acceptance = [ev for ev in card_body["events"] if ev["kind"] == "pr_acceptance"]
        self.assertTrue(acceptance)
        self.assertTrue(acceptance[-1]["payload"]["ok"])

        # Gateway transcript holds Turn 4 edits and explicit kanban_create task_id.
        status, messages_body = self.call("GET", f"/api/sessions/{linked['session_id']}/messages", port=self.gateway)
        self.assertEqual(status, 200, messages_body)
        rows = messages_body.get("messages") or messages_body.get("data") or []
        kanban_results = [json.loads(row["content"]) for row in rows
                          if row.get("role") == "tool" and row.get("tool_name") == "kanban_create"]
        self.assertEqual(len(kanban_results), 1)
        self.assertEqual(kanban_results[0]["task_id"], linked["board_card_id"])

    def first_reply_row_id(self, session_id, asked):
        """The ID the app folds the turn that answers `asked` under: "t" + its first assistant row's
        ID (HermesKit `Transcript`), read from the gateway's own transcript."""
        status, body = self.call("GET", f"/api/sessions/{session_id}/messages", port=self.gateway)
        self.assertEqual(status, 200, body)
        rows = body.get("messages") or body.get("data") or []
        start = next(i for i, row in enumerate(rows) if row.get("role") == "user" and row.get("content") == asked)
        reply = next(row for row in rows[start + 1:] if row.get("role") == "assistant")
        return f"tm{reply['id']}"

    def test_turn_ids_match_the_transcript_rows_the_app_folds(self):
        linked = self.fixtures["linked"]
        no_link = self.fixtures["no_link"]
        linked_turn = self.first_reply_row_id(linked["session_id"], "Fix wake reconnect backoff and add tests.")
        self.assertEqual(linked["turn_id"], linked_turn)
        self.assertEqual(self.fixtures["deleted_card"]["turn_id"], linked_turn)
        self.assertEqual(no_link["turn_id"], self.first_reply_row_id(no_link["session_id"], "Tighten backoff jitter"))

        # Reseeding moves the rows, and the fixtures follow them.
        status, body = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "linked"})
        self.assertEqual(status, 200, body)
        self.assertEqual(body["linked"]["turn_id"],
                         self.first_reply_row_id(linked["session_id"], "Fix wake reconnect backoff and add tests."))

    def test_no_link_turn_has_same_title_board_decoy_without_explicit_id(self):
        no_link = self.fixtures["no_link"]
        board = self.fixtures["board_slug"]

        status, decoy = self.call("GET", f"/api/plugins/kanban/tasks/{no_link['title_decoy_card_id']}?board={board}")
        self.assertEqual(status, 200, decoy)
        self.assertEqual(decoy["task"]["title"], no_link["title"])
        self.assertIsNone(decoy["task"]["session_id"])

        status, messages_body = self.call("GET", f"/api/sessions/{no_link['session_id']}/messages", port=self.gateway)
        self.assertEqual(status, 200, messages_body)
        rows = messages_body.get("messages") or messages_body.get("data") or []
        kanban_calls = [row for row in rows if row.get("tool_name") == "kanban_create"]
        self.assertEqual(kanban_calls, [])

    def test_deleted_board_card_returns_404_while_preserving_turn_and_checkpoint(self):
        board = self.fixtures["board_slug"]
        deleted_id = self.fixtures["deleted_card"]["board_card_id"]
        linked = self.fixtures["linked"]

        # Permanently missing card ID always returns kanban 404 (not a route miss).
        status, body = self.call("GET", f"/api/plugins/kanban/tasks/{deleted_id}?board={board}")
        self.assertEqual(status, 404, body)
        self.assertEqual(body, {"detail": f"task {deleted_id} not found"})

        # Switching to deleted_card scenario deletes the linked card while keeping Turn 4 & checkpoint.
        status, body = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "deleted_card"})
        self.assertEqual(status, 200, body)
        status, missing = self.call("GET", f"/api/plugins/kanban/tasks/{linked['board_card_id']}?board={board}")
        self.assertEqual(status, 404, missing)
        self.assertEqual(missing, {"detail": f"task {linked['board_card_id']} not found"})

        status, transcript = self.call("GET", f"/api/sessions/{linked['session_id']}/messages", port=self.gateway)
        self.assertEqual(status, 200, transcript)
        rows = transcript.get("messages") or transcript.get("data") or []
        self.assertTrue(any(row.get("tool_name") == "patch" for row in rows))

        ws = self.socket()
        resumed = self.rpc(ws, "session.resume", {"session_id": linked["session_id"]})["result"]
        cp_list = self.rpc(ws, "rollback.list", {"session_id": resumed["session_id"]})["result"]
        self.assertTrue(cp_list["enabled"])
        self.assertIn(linked["checkpoint_hash"], [c["hash"] for c in cp_list["checkpoints"]])

    def test_mismatched_profile_is_refused_without_switching(self):
        mismatch = self.fixtures["profile_mismatch"]
        ws = self.socket()

        # Requesting @ops session under @researcher profile is refused.
        refused = self.rpc(ws, "session.resume", {
            "session_id": mismatch["ops_session_id"],
            "profile": mismatch["active_profile"],
        })
        self.assertIn("error", refused)
        self.assertEqual(refused["error"]["code"], 4007)

        status, _ = self.call("GET", f"/api/sessions/{mismatch['ops_session_id']}/messages?profile={mismatch['active_profile']}")
        self.assertEqual(status, 404)

        # Explicit switch to @ops succeeds.
        allowed = self.rpc(ws, "session.resume", {
            "session_id": mismatch["ops_session_id"],
            "profile": mismatch["requested_profile"],
        })
        self.assertIn("result", allowed)
        self.assertEqual(allowed["result"]["resumed"], mismatch["ops_session_id"])

    def test_backend_unavailable_returns_503_while_gateway_transcript_stays_readable_and_recovers(self):
        linked = self.fixtures["linked"]
        board = self.fixtures["board_slug"]

        status, body = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "backend_unavailable"})
        self.assertEqual(status, 200, body)

        # Backend Board verification fails with 503.
        status, err = self.call("GET", f"/api/plugins/kanban/tasks/{linked['board_card_id']}?board={board}")
        self.assertEqual(status, 503, err)

        # Checkpoint verification fails too: the socket that carries rollback.list closes 1011.
        down = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(down.close)
        down.sock.settimeout(20)
        self.assertIsNone(down.recv())
        self.assertEqual(down.close_code, 1011)

        # Gateway transcript for Turn 4 stays readable.
        status, transcript = self.call("GET", f"/api/sessions/{linked['session_id']}/messages", port=self.gateway)
        self.assertEqual(status, 200, transcript)
        rows = transcript.get("messages") or transcript.get("data") or []
        self.assertTrue(rows)

        # Retry after recovery succeeds.
        status, _ = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "linked"})
        self.assertEqual(status, 200)
        status, card = self.call("GET", f"/api/plugins/kanban/tasks/{linked['board_card_id']}?board={board}")
        self.assertEqual(status, 200, card)
        ws = self.socket()
        resumed = self.rpc(ws, "session.resume", {"session_id": linked["session_id"]})["result"]
        cp_list = self.rpc(ws, "rollback.list", {"session_id": resumed["session_id"]})["result"]
        self.assertIn(linked["checkpoint_hash"], [c["hash"] for c in cp_list["checkpoints"]])

    def test_restoring_files_one_by_one_pushes_the_oldest_checkpoint_out(self):
        linked = self.fixtures["linked"]
        ws = self.socket()
        runtime_id = self.rpc(ws, "session.resume", {"session_id": linked["session_id"]})["result"]["session_id"]

        def listed():
            return self.rpc(ws, "rollback.list", {"session_id": runtime_id})["result"]["checkpoints"]

        def restore(ref):
            return self.rpc(ws, "rollback.restore", {
                "session_id": runtime_id, "hash": ref, "file_path": "Sources/Sync/Reconnect.swift",
            })["result"]

        def at(entry):
            return next((c["hash"] for c in listed() if (c["timestamp"], c["message"]) == entry), None)

        target = next(c for c in listed() if c["hash"] == linked["checkpoint_hash"])
        entry = (target["timestamp"], target["message"])

        # Each restore saves the files as they were first, so going back and forth fills the list.
        self.assertTrue(restore(target["hash"])["success"])
        newest = listed()[0]
        other = (newest["timestamp"], newest["message"])
        for turn in range(40):
            ref = at(other if turn % 2 == 0 else entry)
            if ref is None:
                break
            before = listed()
            self.assertTrue(restore(ref)["success"])
            after = listed()
            self.assertLessEqual(len(after), 20)
            if len(before) < 20:
                self.assertTrue({c["hash"] for c in before} <= {c["hash"] for c in after})
            else:
                # A full list drops its oldest, and what stays is known by its time and message only.
                self.assertFalse({c["hash"] for c in before} & {c["hash"] for c in after})

        self.assertIsNone(at(entry), "the checkpoint was pushed out")
        gone = restore(linked["checkpoint_hash"])
        self.assertFalse(gone["success"])
        self.assertIn("not found", gone["error"])

    def test_checkpoint_restore_busy_refusal_and_confirmed_restore(self):
        linked = self.fixtures["linked"]
        ws = self.socket()
        resumed = self.rpc(ws, "session.resume", {"session_id": linked["session_id"]})["result"]
        runtime_id = resumed["session_id"]

        # Diff lists all three Turn 4 files.
        diff = self.rpc(ws, "rollback.diff", {
            "session_id": runtime_id,
            "hash": linked["checkpoint_hash"],
        })["result"]
        self.assertIn("Sources/Sync/Reconnect.swift", diff["diff"])
        self.assertIn("Sources/Sync/Sync.swift", diff["diff"])
        self.assertIn("Tests/Sync/WakeTests.swift", diff["diff"])

        # While busy (turn running), whole-folder restore is refused with 4009.
        status, _ = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "checkpoint_busy"})
        self.assertEqual(status, 200)
        busy = self.rpc(ws, "rollback.restore", {
            "session_id": runtime_id,
            "hash": linked["checkpoint_hash"],
        })
        self.assertIn("error", busy)
        self.assertEqual(busy["error"]["code"], 4009)

        # Once idle, restore overwrites modified files, saves a pre-rollback snapshot, and leaves created files.
        status, _ = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "checkpoint_restore"})
        self.assertEqual(status, 200)
        restored = self.rpc(ws, "rollback.restore", {
            "session_id": runtime_id,
            "hash": linked["checkpoint_hash"],
        })["result"]
        self.assertTrue(restored["success"])
        self.assertEqual(restored["restored_to"], linked["checkpoint_hash"][:8])

        # Pre-rollback snapshot is recorded at the head of rollback.list.
        after_list = self.rpc(ws, "rollback.list", {"session_id": runtime_id})["result"]
        self.assertTrue(after_list["checkpoints"][0]["message"].startswith("pre-rollback snapshot"))

        # Files created after the checkpoint (Tests/Sync/WakeTests.swift) stay on disk.
        after_diff = self.rpc(ws, "rollback.diff", {
            "session_id": runtime_id,
            "hash": linked["checkpoint_hash"],
        })["result"]
        self.assertNotIn("Sources/Sync/Reconnect.swift", after_diff["diff"])
        self.assertNotIn("Sources/Sync/Sync.swift", after_diff["diff"])
        self.assertIn("Tests/Sync/WakeTests.swift", after_diff["diff"])

    def test_unknown_scenario_is_rejected_with_400(self):
        status, body = self.call("POST", "/api/mock/deep-return/scenario", {"scenario": "bogus"})
        self.assertEqual(status, 400, body)


if __name__ == "__main__":
    unittest.main()
