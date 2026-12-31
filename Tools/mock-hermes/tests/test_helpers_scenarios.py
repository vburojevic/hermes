"""The helper snapshot and saved child thread survive a socket reconnect."""

import time

from test_sending import MockCase, Socket, TOKEN


class HelperScenarios(MockCase):
    def test_unknown_today_has_dispatch_but_no_snapshot_outcome(self):
        ws, _, _ = self.open_chat()
        sid = self.rpc(ws, "session.resume", {"session_id": "api_helpers_unknown"})["result"]["session_id"]
        snapshot = self.rpc(ws, "subagent.list", {"session_id": sid})["result"]
        self.assertEqual(snapshot, {"subagents": [], "delegations": [], "outcomes": []})
        status, body = self.call("GET", "/api/sessions/api_helpers_unknown/messages", port=self.gateway)
        self.assertEqual(status, 200)
        self.assertTrue(any(row.get("tool_name") == "delegate_task" for row in body["data"]))
        self.assertTrue(any(row.get("display_kind") == "async_delegation_complete" for row in body["data"]))

    def test_history_refusal_recovers_and_keeps_failure_snapshot(self):
        ws, sid, _ = self.open_chat()
        self.submit(ws, sid, "fail helper")
        child = self.until_event(ws, "subagent.start")["child_session_id"]
        self.until_event(ws, "subagent.complete", seconds=15)
        self.assertEqual(self.call("POST", "/api/mock/history-down", {"seconds": 1})[0], 200)
        self.assertEqual(self.call("GET", f"/api/sessions/{child}/messages"), (502, {"detail": "Bad Gateway"}))
        self.assertEqual(self.rpc(ws, "subagent.list", {"session_id": sid})["result"]["outcomes"][0]["status"], "failed")
        time.sleep(1.1)
        self.assertEqual(self.call("GET", f"/api/sessions/{child}/messages")[0], 200)

    def test_approve_in_a_helper_message_raises_an_approval_and_helpers_finish(self):
        """A helper message with "approve" raises one approval 35 s later, while helpers run; the answer
        takes the same route, and the helpers keep running and finish (regular chat and Bot chat)."""
        for title in (None, "Bot Chat"):
            with self.subTest(title=title):
                ws, sid, _stored = self.open_chat(**({"title": title} if title else {}))
                self.assertTrue(self.rpc(ws, "client.capabilities", {"server_requests": True})["result"]["server_requests"])
                self.submit(ws, sid, "many helpers approve")
                asked = self.until_request(ws, "approval", seconds=45)
                self.assertTrue(self.rpc(ws, "subagent.list", {"session_id": sid})["result"]["subagents"],
                                "no helper was running when the approval came")
                ws.send({"jsonrpc": "2.0", "id": asked["id"], "result": {"choice": "once"}})
                self.assertEqual(self.until_event(ws, "message.complete")["status"], "complete")
                self.assertTrue(self.rpc(ws, "subagent.list", {"session_id": sid})["result"]["subagents"],
                                "no helper kept running after the answer")
                deadline = time.time() + 40
                while time.time() < deadline:
                    snapshot = self.rpc(ws, "subagent.list", {"session_id": sid})["result"]
                    if len(snapshot["outcomes"]) == 6:
                        break
                    time.sleep(1)
                self.assertEqual(len(snapshot["outcomes"]), 6)
                self.assertTrue(all(row["status"] == "completed" for row in snapshot["outcomes"]))

    def test_forty_helpers_finish(self):
        ws, sid, _ = self.open_chat()
        self.submit(ws, sid, "forty helpers")
        self.until_event(ws, "subagent.start")
        deadline = time.time() + 30
        while time.time() < deadline:
            snapshot = self.rpc(ws, "subagent.list", {"session_id": sid})["result"]
            if len(snapshot["outcomes"]) == 40:
                break
            time.sleep(1)
        self.assertEqual(len(snapshot["outcomes"]), 40)
        self.assertTrue(all(row["status"] == "completed" for row in snapshot["outcomes"]))

    def test_controls_refused_after_reconnect_while_helper_is_visible(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "refuse helper slowly")
        child = self.until_event(ws, "subagent.start")["subagent_id"]
        ws.close()
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(20)
        sid = self.rpc(ws, "session.resume", {"session_id": stored})["result"]["session_id"]
        self.assertEqual(self.rpc(ws, "subagent.list", {"session_id": sid})["result"]["subagents"][0]["subagent_id"], child)
        self.assertEqual(self.rpc(ws, "subagent.interrupt", {"session_id": sid, "subagent_id": child})["result"],
                         {"found": False, "subagent_id": child})
        self.assertEqual(self.rpc(ws, "subagent.steer", {"session_id": sid, "subagent_id": child, "text": "Please check"})["result"],
                         {"status": "rejected", "subagent_id": child, "text": "Please check"})

    def test_delivered_notes_waiting_together_are_saved_as_one_steer_row(self):
        ws, sid, _stored = self.open_chat()
        self.submit(ws, sid, "one helper")
        started = self.until_event(ws, "subagent.start")
        child = started["child_session_id"]
        for text in ("Check the tests", "Also the docs"):
            self.assertEqual(self.rpc(ws, "subagent.steer", {"session_id": sid, "subagent_id": started["subagent_id"],
                                                             "text": text})["result"]["status"], "queued")
        rows = []
        deadline = time.time() + 20
        while time.time() < deadline:
            status, body = self.call("GET", f"/api/sessions/{child}/messages")
            self.assertEqual(status, 200)
            rows = body.get("messages") or body.get("data") or []
            if any(row.get("display_kind") == "steer" for row in rows):
                break
            time.sleep(0.5)
        steer = [row for row in rows if row.get("display_kind") == "steer"]
        self.assertEqual(len(steer), 1)
        self.assertEqual(steer[0]["role"], "user")
        self.assertEqual(steer[0]["display_content"], "Check the tests\nAlso the docs")

    def test_failure_while_disconnected_in_chat_and_bot_chat(self):
        for title in (None, "Bot Chat"):
            with self.subTest(title=title):
                ws, sid, stored = self.open_chat(**({"title": title} if title else {}))
                self.events.clear()
                self.submit(ws, sid, "fail helpers")
                self.until_event(ws, "subagent.start")
                rows = self.rpc(ws, "subagent.list", {"session_id": sid})["result"]["subagents"]
                self.assertTrue(rows)
                child = rows[0]["child_session_id"]
                ws.close()
                time.sleep(11)
                ws = Socket(self.port, f"/api/ws?token={TOKEN}")
                self.addCleanup(ws.close)
                ws.sock.settimeout(20)
                resumed = self.rpc(ws, "session.resume", {"session_id": stored})["result"]["session_id"]
                snapshot = self.rpc(ws, "subagent.list", {"session_id": resumed})["result"]
                self.assertEqual(snapshot["outcomes"][0]["status"], "failed")
                self.assertNotIn("subagent_id", snapshot["outcomes"][0])
                self.assertEqual(snapshot["delegations"][0]["status"], "failed")
                status, body = self.call("GET", f"/api/sessions/{child}/messages")
                self.assertEqual(status, 200)
                self.assertTrue(body["messages"])
