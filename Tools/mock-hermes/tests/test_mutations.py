"""The session authority's `session.mutate` and `session.detach` (mutations.py), shaped like Hermes's own
(gateway/session_controls.py@v1.0.0:822-870, 1007-1028): the fences `session.resume` carries, exact
params, a lost race refused with the fresh fences, `session_busy` mid-turn, a retry applied once, compaction
(gateway/session_mutation_compress.py@v1.0.0), and the old one-call methods answering -32601, while a gateway
without the authority keeps `session.compress`.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_mutations.py
"""

import importlib.util
import pathlib
import time
import unittest

from test_sending import MockCase, TOKEN

MOCK = pathlib.Path(__file__).resolve().parent.parent


class Mutations(MockCase):
    flags = ("--session-relay",)

    def messages(self, stored):
        status, page = self.call("GET", f"/api/sessions/{stored}/messages", port=self.gateway)
        self.assertEqual(status, 200)
        return page["data"]

    def chat_with_a_turn(self, turns=1):
        ws, sid, stored = self.open_chat()
        for _ in range(turns):
            self.submit(ws, sid, "hello", submission_id=f"turn-{time.time()}")
            self.until_event(ws, "message.complete")
            time.sleep(0.3)
        return ws, sid, stored

    def fences(self, ws, stored):
        return self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]

    def mutate(self, ws, snapshot, operation, payload, request_id, **override):
        params = {"session_id": snapshot["session_id"], "request_id": request_id,
                  "expected_revision": snapshot["revision"], "expected_generation": snapshot["execution_generation"],
                  "operation": operation, "payload": payload, **override}
        return self.rpc(ws, "session.mutate", params)

    def test_resume_carries_fences_and_no_turn_start(self):
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        for key in ("subscription_id", "revision", "execution_generation", "stored_session_id"):
            self.assertIn(key, snapshot)
        self.assertEqual(snapshot["stored_session_id"], stored)
        self.assertNotIn("turn_started_at", snapshot)
        self.assertNotIn("inflight", snapshot)

    def test_a_chat_resumes_and_compacts_by_the_id_a_resume_reported(self):
        # The app reads the fences and mutates by the id `session.resume` answered, which on Hermes 1.0 is
        # the stored id itself (gateway/session_active_list.py).
        ws, _sid, stored = self.chat_with_a_turn(turns=3)
        reported = self.fences(ws, stored)["session_id"]
        snapshot = self.fences(ws, reported)
        self.assertEqual(snapshot["stored_session_id"], stored)
        result = self.mutate(ws, snapshot, "compress", {}, "compact-by-reported-id")["result"]
        self.assertEqual(result["target_session_id"], stored)

    def test_branch_copies_through_a_message_and_bumps_the_revision(self):
        ws, _sid, stored = self.chat_with_a_turn()
        rows = self.messages(stored)
        snapshot = self.fences(ws, stored)
        answer = self.mutate(ws, snapshot, "branch", {"through_message_id": rows[0]["id"]}, "branch-1")
        child = answer["result"]["branched_session_id"]
        self.assertEqual(answer["result"]["copied_messages"], 1)
        self.assertEqual([row["content"] for row in self.messages(child)], [rows[0]["content"]])
        self.assertEqual(self.fences(ws, stored)["revision"], snapshot["revision"] + 1)

    def test_the_same_request_id_is_applied_once(self):
        ws, _sid, stored = self.chat_with_a_turn()
        rows = self.messages(stored)
        snapshot = self.fences(ws, stored)
        first = self.mutate(ws, snapshot, "branch", {"through_message_id": rows[0]["id"]}, "once")
        again = self.mutate(ws, snapshot, "branch", {"through_message_id": rows[0]["id"]}, "once")
        self.assertEqual(first["result"], again["result"])

    def test_a_lost_race_is_refused_with_the_fresh_fences(self):
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        self.rpc(ws, "mock.mutate.conflict", {"count": 1})
        answer = self.mutate(ws, snapshot, "rewind", {"target_message_id": self.messages(stored)[0]["id"]}, "race")
        code, reason, _ = self.refusal(answer)
        self.assertEqual((code, reason), (4001, "revision_conflict"))
        data = answer["error"]["data"]
        retried = self.mutate(ws, snapshot, "rewind", {"target_message_id": self.messages(stored)[0]["id"]}, "race",
                              expected_revision=data["revision"], expected_generation=data["execution_generation"])
        self.assertGreaterEqual(retried["result"]["rewound_count"], 1)
        self.assertEqual(self.messages(stored), [])

    def test_a_stale_generation_and_extra_fields_are_refused(self):
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        stale = self.mutate(ws, snapshot, "branch", {}, "stale", expected_generation=snapshot["execution_generation"] + 5)
        self.assertEqual(self.refusal(stale)[:2], (4001, "stale_generation"))
        extra = self.mutate(ws, snapshot, "branch", {}, "extra", count=1)
        self.assertEqual(self.refusal(extra)[:2], (4001, "invalid_params"))

    def test_fenced_operations_must_name_the_generation(self):
        # The socket refuses _POLICY without it (gateway/session_mutations.py@v1.0.3:176), the store refuses
        # _GENERATION_REQUIRED (persistence/authority/runtime.py@v1.0.3:78, sqlite/authority/_mutation.py:56).
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        params = {"session_id": snapshot["session_id"], "expected_revision": snapshot["revision"], "payload": {}}
        for operation in ("model", "reasoning", "workspace", "editor_mcp", "edit_policy",
                          "delete", "rewind", "reset", "branch", "compress"):
            answer = self.rpc(ws, "session.mutate", {**params, "request_id": f"no-generation-{operation}",
                                                      "operation": operation})
            self.assertEqual(self.refusal(answer)[:2], (4001, "invalid_params"), operation)
            self.assertNotIn("field", answer["error"]["data"], operation)
        after = self.fences(ws, stored)
        self.assertEqual((after["revision"], after["execution_generation"]),
                         (snapshot["revision"], snapshot["execution_generation"]))

    def test_other_operations_may_leave_the_generation_out(self):
        # `sidebar` is in neither set, so it passes the fence; the mock then refuses it as an operation it
        # doesn't model, by field, which the fence refusal never names.
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        answer = self.rpc(ws, "session.mutate", {"session_id": snapshot["session_id"], "request_id": "sidebar",
                                                 "expected_revision": snapshot["revision"], "operation": "sidebar",
                                                 "payload": {"pinned": True}})
        self.assertEqual(self.refusal(answer)[:2], (4001, "invalid_params"))
        self.assertEqual(answer["error"]["data"]["field"], "operation")
        branched = self.mutate(ws, snapshot, "branch", {}, "with-generation")
        self.assertIn("branched_session_id", branched["result"])

    def test_a_running_turn_refuses_with_session_busy(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please", submission_id="slow-1")
        self.until_event(ws, "message.start")
        snapshot = self.fences(ws, stored)
        answer = self.mutate(ws, snapshot, "workspace", {"cwd": "~"}, "busy")
        self.assertEqual(self.refusal(answer)[:2], (4001, "session_busy"))
        self.rpc(ws, "session.interrupt", {"session_id": sid})

    def test_detach_takes_exactly_its_subscription(self):
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        loose = self.rpc(ws, "session.detach", {"session_id": snapshot["session_id"], "subscription_id": "sub_other"})
        self.assertFalse(loose["result"]["detached"])
        extra = self.rpc(ws, "session.detach", {"session_id": snapshot["session_id"],
                                                "subscription_id": snapshot["subscription_id"], "force": True})
        self.assertEqual(self.refusal(extra)[:2], (4001, "invalid_params"))
        answer = self.rpc(ws, "session.detach", {"session_id": snapshot["session_id"],
                                                 "subscription_id": snapshot["subscription_id"]})
        self.assertTrue(answer["result"]["detached"])

    def test_compress_compacts_in_place_and_moves_both_fences(self):
        ws, _sid, stored = self.chat_with_a_turn(turns=3)
        before = len(self.messages(stored))
        snapshot = self.fences(ws, stored)
        result = self.mutate(ws, snapshot, "compress", {}, "compact-1")["result"]
        self.assertEqual(result["operation"], "compress")
        self.assertEqual(result["target_session_id"], stored)
        self.assertEqual(result["revision"], snapshot["revision"] + 1)
        self.assertEqual(result["execution_generation"], snapshot["execution_generation"] + 1)
        self.assertTrue(result["summary"]["headline"].startswith(f"Compressed: {before} → "))
        self.assertEqual(len(self.messages(stored)), before + 1)
        after = self.fences(ws, stored)
        self.assertEqual((after["revision"], after["execution_generation"]),
                         (result["revision"], result["execution_generation"]))
        again = self.mutate(ws, snapshot, "compress", {}, "compact-1")["result"]
        self.assertEqual(again, result)
        self.assertEqual(len(self.messages(stored)), before + 1)

    def test_compress_gives_the_kept_messages_new_ids_in_their_old_places(self):
        # hermes_state_messages.py `_dedupe_display_generations`: a message shows under its newest id, in the
        # place of its first one, and the summary was stored between the first messages and the last.
        ws, sid, stored = self.chat_with_a_turn(turns=2)
        before = self.messages(stored)
        self.assertLessEqual(len(before), 23)  # short enough that every row is stored again
        self.mutate(ws, self.fences(ws, stored), "compress", {}, "compact-ids")
        after = self.messages(stored)
        self.assertEqual([row["content"] for row in after[:-1]], [row["content"] for row in before])
        self.assertEqual([row["timestamp"] for row in after[:-1]], [row["timestamp"] for row in before])
        self.assertIn("CONTEXT COMPACTION", after[-1]["content"])
        ids = [row["id"] for row in after]
        self.assertGreater(min(ids), max(row["id"] for row in before))
        self.assertEqual(ids[:3], sorted(ids[:3]))
        self.assertEqual(ids[3:-1], sorted(ids[3:-1]))
        self.assertTrue(ids[2] < ids[-1] < ids[3], ids)
        # What's stored next goes above all of them, and no id comes back.
        self.submit(ws, sid, "hello again", submission_id="after-compact")
        self.until_event(ws, "message.complete")
        time.sleep(0.3)
        later = [row["id"] for row in self.messages(stored)]
        self.assertEqual(later[:len(ids)], ids)
        self.assertGreater(min(later[len(ids):]), max(ids))
        self.assertEqual(len(set(later)), len(later))

    def test_compress_on_a_short_chat_and_a_preview_change_nothing(self):
        ws, _sid, stored = self.open_chat()
        snapshot = self.fences(ws, stored)
        noop = self.mutate(ws, snapshot, "compress", {}, "short")["result"]
        self.assertEqual(noop["status"], "noop")
        self.assertTrue(noop["summary"]["noop"])
        self.assertTrue(noop["summary"]["headline"].startswith("No changes from compression"))
        preview = self.mutate(ws, snapshot, "compress", {"preview": True}, "preview")["result"]
        self.assertEqual(preview["status"], "preview")
        self.assertTrue(preview["lines"])
        after = self.fences(ws, stored)
        self.assertEqual((after["revision"], after["execution_generation"]),
                         (snapshot["revision"], snapshot["execution_generation"]))

    def test_compress_must_name_the_generation_and_takes_only_its_payload(self):
        # persistence/authority/runtime.py@v1.0.0: `_GENERATION_REQUIRED` has compress; `_COMPRESS_FIELDS`.
        ws, _sid, stored = self.chat_with_a_turn()
        snapshot = self.fences(ws, stored)
        params = {"session_id": snapshot["session_id"], "request_id": "no-generation",
                  "expected_revision": snapshot["revision"], "operation": "compress", "payload": {}}
        self.assertEqual(self.refusal(self.rpc(ws, "session.mutate", params))[:2], (4001, "invalid_params"))
        for payload in ({"aggressive": True}, {"focus": 3}, {"keep_last": 2}, {"partial": True, "keep_last": 0}):
            answer = self.mutate(ws, snapshot, "compress", payload, f"bad-{payload}")
            self.assertEqual(self.refusal(answer)[:2], (4001, "invalid_params"), payload)

    def test_compress_mid_turn_refuses_with_session_busy(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please", submission_id="slow-compress")
        self.until_event(ws, "message.start")
        answer = self.mutate(ws, self.fences(ws, stored), "compress", {}, "busy-compress")
        self.assertEqual(self.refusal(answer)[:2], (4001, "session_busy"))
        self.rpc(ws, "session.interrupt", {"session_id": sid})

    def test_the_old_one_call_methods_are_unknown(self):
        ws, sid, _stored = self.open_chat()
        for method in ("session.branch", "session.undo", "session.close", "session.workspace.move",
                       "session.compress"):
            answer = self.rpc(ws, method, {"session_id": sid})
            self.assertEqual(answer["error"]["code"], -32601, method)

    def test_session_authority_model_mutation_and_config_set_refusals(self):
        ws, sid, stored = self.open_chat()
        # Session authority refuses `config.set model` and `config.set yolo` with `scope: "session"`.
        refused_model = self.rpc(ws, "config.set", {"session_id": sid, "key": "model", "value": "openai/gpt-5"})
        self.assertEqual(self.refusal(refused_model)[:2], (4001, "use_session_mutation_model"))
        refused_yolo = self.rpc(ws, "config.set", {"session_id": sid, "key": "yolo", "value": "on", "scope": "session"})
        self.assertEqual(self.refusal(refused_yolo)[:2], (4001, "invalid_params"))
        ok_yolo = self.rpc(ws, "config.set", {"session_id": sid, "key": "yolo", "value": "on"})
        self.assertEqual(ok_yolo["result"]["key"], "yolo")
        ok_reset_reasoning = self.rpc(ws, "config.set", {"session_id": sid, "key": "reasoning", "value": "reset"})
        self.assertEqual(ok_reset_reasoning["result"]["key"], "reasoning")

        # `session.mutate` `operation: "model"` switches, guards expensive models with a confirm token, and resets.
        switched = self.mutate(ws, self.fences(ws, stored), "model",
                               {"model": "openai/gpt-5", "provider": "openrouter"}, "model-1")
        self.assertEqual(switched["result"]["model"], "openai/gpt-5")
        guarded = self.mutate(ws, self.fences(ws, stored), "model",
                              {"model": "anthropic/claude-opus-4.6", "provider": "openrouter"}, "model-2")
        self.assertEqual(guarded["result"]["status"], "confirmation_required")
        token = guarded["result"]["confirm"]
        self.assertTrue(token)
        confirmed = self.mutate(ws, self.fences(ws, stored), "model",
                                {"model": "anthropic/claude-opus-4.6", "provider": "openrouter", "confirm": token},
                                "model-3")
        self.assertEqual(confirmed["result"]["model"], "anthropic/claude-opus-4.6")
        reset = self.mutate(ws, self.fences(ws, stored), "model", {"model": "reset"}, "model-4")
        self.assertEqual(reset["result"]["status"], "ok")


class CompactedRows(unittest.TestCase):
    """The rows of a long chat after `compact_rows`, id by id (docs/development.md)."""

    def test_ids_as_hermes_shows_them_after_one_and_two_compactions(self):
        spec = importlib.util.spec_from_file_location("mock_backend", MOCK / "backend.py")
        backend = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(backend)
        rows = []

        def store(content):
            rows.append({"id": max((row["id"] for row in rows), default=0) + 1, "content": content})
            return rows[-1]

        def compact():
            backend.compact_rows(rows, lambda: store(backend.COMPACTION_SUMMARY))

        for index in range(120):
            store(f"message {index + 1}")
        compact()
        store("message 121")
        self.assertEqual([row["id"] for row in rows],
                         [121, 122, 123, *range(4, 101), *range(125, 145), 124, 145])
        compact()
        # The first summary keeps its id and its place; the row after it is one of the last 20 now.
        self.assertEqual([row["id"] for row in rows],
                         [146, 147, 148, *range(4, 101), 125, *range(150, 169), 124, 169, 149])
        said = [row["content"] for row in rows if row["content"] != backend.COMPACTION_SUMMARY]
        self.assertEqual(said, [f"message {index + 1}" for index in range(121)])


class LegacyCompress(MockCase):
    """A gateway without the session authority keeps the one-call `session.compress`."""

    def test_session_compress_still_compacts(self):
        ws, sid, stored = self.open_chat(title="Bot Chat")
        self.submit(ws, sid, "hello")
        self.until_event(ws, "message.complete")
        time.sleep(0.3)
        path = f"/api/sessions/{stored}/messages?profile=default"
        before = self.call("GET", path)[1]["messages"]
        answer = self.rpc(ws, "session.compress", {"session_id": sid})
        self.assertEqual(answer["result"]["status"], "compressed")
        after = self.call("GET", path)[1]["messages"]
        self.assertEqual([row["content"] for row in after[:-1]], [row["content"] for row in before])
        self.assertGreater(min(row["id"] for row in after), max(row["id"] for row in before))
        self.assertTrue(answer["result"]["summary"]["headline"].startswith("Compressed: "))
        unknown = self.rpc(ws, "session.mutate", {"session_id": sid})
        self.assertEqual(unknown["error"]["code"], -32601)


if __name__ == "__main__":
    unittest.main()
