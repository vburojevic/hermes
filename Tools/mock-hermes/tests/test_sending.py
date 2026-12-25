"""Every way a message reaches the mock gateway, shaped like Hermes's own (`docs/chat.md` §4b,
§4c): what `prompt.submit` answers, every 4090 reason with Hermes's words, the gateway owner's
queue and its forwarded prompts, the chat limit, a slow or lost answer, photos staged for a refused
prompt, steer accepted and refused, Stop emptying the queue, Stop while a card waits (the turn ends
interrupted, nothing stored after it), a turn whose save Hermes held back, the API server's run
FIFO, Idempotency-Key and steer, the approval a chat's own stream asks for, and the push plugin's
open requests, which end with their wait however it ends (a restart included). And photos on Hermes
Agent 0.23.4's session authority.

Starts its own backend and gateway on free ports, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import json
import os
import subprocess
import sys
import time
import unittest
import urllib.error
import urllib.request

from test_audio import Socket, backend_owns, free_port, start_owned

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.join(os.path.dirname(HERE), "backend.py")
TOKEN = "sending-test-token"
KEY = "dev-key-0123456789abcdef"


class MockCase(unittest.TestCase):
    """A backend and gateway of its own; `relay` is the push plugin's (`none`: no plugin), `flags` any others."""
    relay = "none"
    flags = ()

    @classmethod
    def setUpClass(cls):
        def launch():
            cls.port, cls.gateway = free_port(), free_port()
            process = subprocess.Popen(
                [sys.executable, "-I", BACKEND, "--port", str(cls.port), "--gateway-port", str(cls.gateway),
                 "--token", TOKEN, "--quiet-world", "--push-relay", cls.relay, "--gateway-key", KEY, *cls.flags],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return process, backend_owns(cls.port, process)
        # The backend binds the gateway's port before its own, so its own answering with its pid
        # means both ports are this run's.
        cls.server = start_owned(launch)

    @classmethod
    def tearDownClass(cls):
        cls.server.terminate()
        cls.server.wait(timeout=10)

    # ------------------------------------------------------------ helpers

    def call(self, method, path, body=None, port=None, headers=None):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(f"http://127.0.0.1:{port or self.port}{path}", data=data, method=method)
        request.add_header("Content-Type", "application/json")
        request.add_header("X-Hermes-Session-Token", TOKEN)
        request.add_header("Authorization", f"Bearer {KEY}")
        for name, value in (headers or {}).items():
            request.add_header(name, value)
        try:
            with urllib.request.urlopen(request, timeout=40) as response:
                return response.status, json.loads(response.read() or b"null")
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read() or b"null")

    def open_chat(self, **create):
        """A socket and a new chat on it (a Bot Chat with `title="Bot Chat"`): (socket, runtime id, stored id)."""
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        created = self.rpc(ws, "session.create", {"profile": "default", **create})["result"]
        return ws, created["session_id"], created["stored_session_id"]

    def rpc(self, ws, method, params):
        """One call: its answer (result or error); events seen meanwhile are kept in `self.events`."""
        self.next_id += 1
        rid = self.next_id
        ws.send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
        while (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("id") == rid and "method" not in message:
                return message
            if isinstance(message, dict) and message.get("method") == "event":
                self.events.append(message["params"])
            elif isinstance(message, dict) and "method" in message:
                self.requests.append(message)
        self.fail(f"{method}: the socket closed without an answer")

    def until_request(self, ws, method, seconds=20):
        """Reads until the gateway asks this socket something (`approval`, `clarify`…); returns the frame."""
        for frame in self.requests:
            if frame["method"] == method:
                self.requests.remove(frame)
                return frame
        deadline = time.time() + seconds
        while time.time() < deadline:
            message = ws.recv()
            if message is None:
                break
            if isinstance(message, dict) and message.get("method") == "event":
                self.events.append(message["params"])
            elif isinstance(message, dict) and message.get("method") == method:
                return message
        self.fail(f"no {method} request")

    def until_event(self, ws, kind, seconds=20, where=lambda p: True):
        """Reads events until one of `kind` (matching `where`) comes; returns its payload."""
        for params in self.events:
            if params.get("type") == kind and where(params.get("payload") or {}):
                self.events.remove(params)
                return params.get("payload") or {}
        deadline = time.time() + seconds
        while time.time() < deadline:
            message = ws.recv()
            if message is None:
                break
            if isinstance(message, dict) and message.get("method") == "event":
                params = message["params"]
                if params.get("type") == kind and where(params.get("payload") or {}):
                    return params.get("payload") or {}
        self.fail(f"no {kind} event")

    def setUp(self):
        self.events = []
        self.requests = []

    def submit(self, ws, sid, text, **extra):
        return self.rpc(ws, "prompt.submit", {"session_id": sid, "text": text, **extra})

    def own(self, stored, mode, seconds=2, ack=0):
        status, _ = self.call("POST", "/api/mock/owner", {"session_id": stored, "mode": mode, "seconds": seconds, "ack": ack})
        self.assertEqual(status, 200)
        self.addCleanup(self.call, "POST", "/api/mock/owner", {"session_id": stored, "mode": "off"})

    def refusal(self, answer):
        error = answer.get("error") or {}
        return error.get("code"), (error.get("data") or {}).get("reason"), error.get("message", "")



class Sending(MockCase):
    # ------------------------------------------------------------ prompt.submit's answers

    def test_an_idle_chat_streams_and_a_typed_stop_phrase_starts_nothing(self):
        ws, sid, _ = self.open_chat()
        self.assertEqual(self.submit(ws, sid, "stop talking")["result"], {"voice_stopped": True})
        self.assertEqual(self.submit(ws, sid, "hello")["result"]["status"], "streaming")

    def test_a_busy_chat_queues_a_queued_message_and_resume_shows_it(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please")
        self.until_event(ws, "message.start")
        time.sleep(0.6)
        self.assertEqual(self.submit(ws, sid, "after that", queued=True)["result"]["status"], "queued")
        resumed = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
        self.assertEqual(resumed["queued"], {"user": "after that"})

    # ------------------------------------------------------------ the gateway's own queue

    def test_the_gateway_owner_forwards_a_message_and_relays_only_its_start_and_end(self):
        ws, sid, stored = self.open_chat()
        self.own(stored, "forward", seconds=1.5)
        answer = self.submit(ws, sid, "for the owner")["result"]
        self.assertEqual((answer["status"], answer["forwarded"]), ("queued", True))
        self.assertTrue(answer["admission_id"])
        waiting = self.until_event(ws, "session.info", where=lambda p: p.get("pending_submissions"))
        self.assertEqual(waiting["pending_submissions"][0]["user"], "for the owner")
        self.until_event(ws, "session.info", where=lambda p: p.get("pending_submissions") == [])
        self.until_event(ws, "message.start")
        self.assertIn("for the owner", self.until_event(ws, "message.complete")["text"])

    def test_a_photo_cant_join_the_owners_queue_and_hermes_takes_it_off(self):
        ws, sid, stored = self.open_chat()
        self.own(stored, "forward", seconds=5)
        path = self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": "AAAA"})["result"]["path"]
        code, reason, message = self.refusal(self.submit(ws, sid, "with a photo"))
        self.assertEqual((code, reason), (4090, "SESSION_OWNER_BUSY"))
        self.assertIn("an image cannot join its queue, so it was removed from this message", message)
        self.assertFalse(self.rpc(ws, "image.detach", {"session_id": sid, "path": path})["result"]["detached"])

    def test_an_unconfirmed_message_may_still_run(self):
        ws, sid, stored = self.open_chat()
        self.own(stored, "unconfirmed", seconds=1)
        code, reason, message = self.refusal(self.submit(ws, sid, "maybe queued"))
        self.assertEqual((code, reason), (4090, "SESSION_OWNER_UNCONFIRMED"))
        self.assertIn("check the chat before sending it again", message)
        self.until_event(ws, "message.start")  # it was queued after all: never send it twice

    def test_a_slow_owner_answers_late(self):
        ws, sid, stored = self.open_chat()
        self.own(stored, "forward", seconds=1, ack=1.2)
        started = time.time()
        self.assertTrue(self.submit(ws, sid, "slowly")["result"]["forwarded"])
        self.assertGreaterEqual(time.time() - started, 1.1)

    def test_every_other_refusal_in_hermes_words_and_photos_stay_staged(self):
        cases = {
            "busy": ("SESSION_OWNER_BUSY", "Nothing was sent. Send it again when the current turn ends."),
            "ledger-unknown": ("SESSION_NOT_OWNED", "outcome-unknown work in the gateway's durable queue"),
            "coordination": ("SESSION_COORDINATION_UNAVAILABLE", "could not read the active-session registry"),
            "no-reason": (None, "Hermes could not safely reserve this session. Try again."),
            "unknown-reason": ("SESSION_PAUSED_FOR_MAINTENANCE", "Try again in a few minutes."),
        }
        for mode, (wanted, words) in cases.items():
            with self.subTest(mode=mode):
                ws, sid, stored = self.open_chat()
                self.own(stored, mode, seconds=5)
                code, reason, message = self.refusal(self.submit(ws, sid, "hello"))
                self.assertEqual((code, reason), (4090, wanted))
                self.assertIn(words, message)
        # A refusal before the owner's queue leaves photos staged for the next prompt: the app takes them back.
        ws, sid, stored = self.open_chat()
        self.own(stored, "no-reason", seconds=5)
        path = self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": "AAAA"})["result"]["path"]
        self.submit(ws, sid, "with a photo")
        self.assertTrue(self.rpc(ws, "image.detach", {"session_id": sid, "path": path})["result"]["detached"])

    def test_the_chat_limit_names_its_counts_and_lets_go(self):
        ws, sid, _ = self.open_chat()
        self.call("POST", "/api/mock/limit", {"seconds": 1, "active": 3, "limit": 3})
        code, reason, message = self.refusal(self.submit(ws, sid, "hello"))
        self.assertEqual((code, reason), (4090, "MAX_CONCURRENT_SESSIONS"))
        self.assertIn("(3/3)", message)
        time.sleep(1.1)
        self.assertEqual(self.submit(ws, sid, "hello")["result"]["status"], "streaming")

    def test_a_lost_answer_still_ran(self):
        ws, sid, stored = self.open_chat()
        self.call("POST", "/api/mock/lose-answer", {"method": "prompt.submit", "taken": True})
        ws.send({"jsonrpc": "2.0", "id": 99, "method": "prompt.submit", "params": {"session_id": sid, "text": "hello"}})
        while ws.recv() is not None:
            pass  # the socket is cut instead of answering
        again = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(again.close)
        again.sock.settimeout(20)
        deadline = time.time() + 15
        while time.time() < deadline:
            resumed = self.rpc(again, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
            if resumed["running"] or resumed["message_count"] > 0:
                return  # its turn runs, or ran: sending it again would run it twice
            time.sleep(0.3)
        self.fail("the message whose answer was lost never ran")

    def test_a_refused_call_answers_with_the_bare_code_until_cleared(self):
        ws, _, _ = self.open_chat()
        self.call("POST", "/api/mock/refuse-call", {"method": "groups.create", "code": 5118, "message": "invalid_params"})
        code, _, message = self.refusal(self.rpc(ws, "groups.create", {"name": "Launch", "profiles": ["ops"]}))
        self.assertEqual((code, message), (5118, "invalid_params"))
        self.assertIn("result", self.rpc(ws, "groups.list", {}))
        self.call("POST", "/api/mock/refuse-call", {"method": "groups.create"})
        answer = self.rpc(ws, "groups.create", {"name": "Launch", "profiles": ["ops"]})
        self.assertNotEqual((answer.get("error") or {}).get("message"), "invalid_params")

    # ------------------------------------------------------------ steer and Stop

    def test_steer_is_refused_while_the_agent_is_built_then_accepted_then_rejected_when_idle(self):
        ws, sid, _ = self.open_chat()
        self.assertEqual(self.rpc(ws, "session.steer", {"session_id": sid, "text": "early"})["result"]["status"], "rejected")
        self.submit(ws, sid, "slow please")
        code, _, message = self.refusal(self.rpc(ws, "session.steer", {"session_id": sid, "text": "too early"}))
        self.assertEqual((code, message), (4010, "agent does not support steer"))
        time.sleep(0.6)
        self.assertEqual(self.rpc(ws, "session.steer", {"session_id": sid, "text": "now"})["result"]["status"], "queued")

    def test_a_cold_start_refuses_a_steer_while_its_agent_is_built(self):
        ws, sid, _ = self.open_chat()
        self.submit(ws, sid, "slow please, cold start")
        time.sleep(1.5)
        code, _, message = self.refusal(self.rpc(ws, "session.steer", {"session_id": sid, "text": "too early"}))
        self.assertEqual((code, message), (4010, "agent does not support steer"))
        self.rpc(ws, "session.interrupt", {"session_id": sid})

    def test_a_steer_while_hermes_compacts_waits_for_the_next_turn(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "clean up old snapshots and compact")
        self.until_event(ws, "status.update", where=lambda p: p.get("kind") == "compacting")
        self.assertEqual(self.rpc(ws, "session.steer", {"session_id": sid, "text": "only this week"})["result"]["status"], "queued")
        resumed = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
        self.assertEqual((resumed["queued"] or {}).get("user"), "only this week")
        self.rpc(ws, "session.interrupt", {"session_id": sid})

    def test_stop_empties_the_queue(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please")
        time.sleep(0.6)
        self.assertEqual(self.submit(ws, sid, "next", queued=True)["result"]["status"], "queued")
        self.rpc(ws, "session.interrupt", {"session_id": sid})
        resumed = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
        self.assertIsNone(resumed["queued"])

    def stop_while_a_card_waits(self, text, method, **create):
        """Sends `text`, answers nothing and stops the turn once its `method` card is up: returns the
        stored rows from the message on, after the interrupted end."""
        ws, sid, stored = self.open_chat(**create)
        self.assertTrue(self.rpc(ws, "client.capabilities", {"server_requests": True})["result"]["server_requests"])
        self.submit(ws, sid, text)
        asked = self.until_request(ws, method)
        self.assertEqual(self.rpc(ws, "session.interrupt", {"session_id": sid})["result"], {"status": "interrupted"})
        # The card is withdrawn under its own method, as Hermes's `server_requests.cancel` does.
        cancel = self.until_event(ws, "request.cancel", where=lambda p: p.get("id") == asked["id"])
        self.assertEqual((cancel["method"], cancel["reason"]), (method, "interrupted"))
        complete = self.until_event(ws, "message.complete")
        self.assertEqual((complete["status"], complete["text"]), ("interrupted", ""))
        self.until_event(ws, "session.info", where=lambda p: p.get("running") is False)
        time.sleep(0.5)
        if create.get("title") == "Bot Chat":
            status, body = self.call("GET", f"/api/sessions/{stored}/messages")  # a Bot Chat lives on the backend
            self.assertEqual(status, 200)
            rows = body["messages"]
        else:
            rows = self.stored_rows(stored)
        start = max(i for i, r in enumerate(rows) if r["role"] == "user" and r["content"] == text)
        return rows[start:]

    def test_stop_while_an_approval_waits_ends_the_turn_interrupted_with_no_reply(self):
        rows = self.stop_while_a_card_waits("approve this cleanup", "approval")
        self.assertEqual([r["role"] for r in rows], ["user"])

    def test_stop_while_a_bot_chats_approval_waits_ends_the_turn_interrupted_with_no_reply(self):
        rows = self.stop_while_a_card_waits("approve this cleanup", "approval", title="Bot Chat")
        self.assertEqual([r["role"] for r in rows], ["user"])

    def test_stop_while_a_question_waits_ends_the_turn_interrupted_with_no_reply(self):
        # The question's call and its interrupted result are stored, so the question stays in the
        # chat after a reload (`clarify_step`, docs/quick-actions.md §1); no reply follows them.
        for create in ({}, {"title": "Bot Chat"}):
            with self.subTest(**create):
                rows = self.stop_while_a_card_waits("clarify pair", "clarify", **create)
                self.assertEqual([r["role"] for r in rows], ["user", "assistant", "tool"])
                self.assertIn('"outcome": "cancelled"', rows[2]["content"])

    def test_a_held_save_ends_the_turn_before_any_of_it_is_stored_then_writes_it_whole(self):
        ws, sid, stored = self.open_chat(title="Bot Chat")
        self.assertTrue(self.rpc(ws, "client.capabilities", {"server_requests": True})["result"]["server_requests"])
        text = "clarify pair held save"
        self.submit(ws, sid, text)
        self.until_request(ws, "clarify")
        status, _ = self.call("POST", "/api/mock/answer-elsewhere", {"method": "clarify"})
        self.assertEqual(status, 200)
        complete = self.until_event(ws, "message.complete")
        self.assertEqual(complete["status"], "complete")
        self.assertNotIn("persisted_turn", complete)  # no row of the turn is committed

        def rows():
            status, body = self.call("GET", f"/api/sessions/{stored}/messages")
            self.assertEqual(status, 200)
            return body["messages"]
        self.assertFalse(any(r["role"] == "user" and r["content"] == text for r in rows()))
        time.sleep(11)  # backend.py HELD_SAVE_SECONDS, then the write
        whole = rows()
        start = max(i for i, r in enumerate(whole) if r["role"] == "user" and r["content"] == text)
        turn = whole[start:]
        self.assertEqual([r["role"] for r in turn], ["user", "assistant", "tool", "assistant"])
        self.assertEqual(turn[1]["tool_calls"][0]["function"]["name"], "clarify")
        self.assertEqual([r["id"] for r in turn], sorted(r["id"] for r in turn))
        # The next turn in the chat is stored as it goes again.
        self.submit(ws, sid, "hello")
        self.assertIn("persisted_turn", self.until_event(ws, "message.complete"))

    def stored_rows(self, stored):
        status, body = self.call("GET", f"/api/sessions/{stored}/messages", port=self.gateway)
        self.assertEqual(status, 200)
        return body["data"]

    def test_words_join_the_head_and_photo_messages_stay_their_own_turns(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please")
        time.sleep(0.6)
        self.submit(ws, sid, "first", queued=True)
        self.submit(ws, sid, "second", queued=True)
        resumed = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
        self.assertEqual(resumed["queued"], {"user": "first\n\nsecond"})
        self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": "AAAA"})
        self.assertEqual(self.submit(ws, sid, "a photo", queued=True)["result"]["status"], "queued")
        self.submit(ws, sid, "after the photo", queued=True)
        queued = [r for r in self.stored_rows(stored) if (r.get("display_metadata") or "").find("_queued_prompt") >= 0]
        self.assertEqual([r["content"] for r in queued], ["first\n\nsecond", "a photo", "after the photo"])

    def test_stop_leaves_the_rows_of_messages_it_cleared_marked_and_a_drain_swaps_them(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please")
        time.sleep(0.6)
        self.submit(ws, sid, "cleared by stop", queued=True)
        self.rpc(ws, "session.interrupt", {"session_id": sid})
        marked = [r for r in self.stored_rows(stored) if r["content"] == "cleared by stop"]
        self.assertEqual(len(marked), 1)
        self.assertIn("_queued_prompt", marked[0].get("display_metadata") or "")
        # A queued message that runs: its accept-time row goes, and the turn stores its own.
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please")
        time.sleep(0.6)
        self.assertEqual(self.submit(ws, sid, "then this", queued=True)["result"]["status"], "queued")
        deadline = time.time() + 60
        while time.time() < deadline:
            rows = [r for r in self.stored_rows(stored) if r["content"] == "then this"]
            if any(r.get("display_kind") is None and not r.get("display_metadata") for r in rows):
                break
            time.sleep(0.3)
        self.assertEqual([r.get("display_kind") for r in rows], ["hidden", None])

    def test_a_chat_hermes_let_go_comes_back_holding_nothing_and_its_waiting_rows_are_retired(self):
        for create in ({}, {"title": "Bot Chat"}):
            ws, sid, stored = self.open_chat(**create)
            self.submit(ws, sid, "slow please")
            time.sleep(0.6)
            self.assertEqual(self.submit(ws, sid, "never ran", queued=True)["result"]["status"], "queued")
            self.call("POST", "/api/mock/drop-sockets", {"reap": 0.2})
            time.sleep(0.6)
            ws = Socket(self.port, f"/api/ws?token={TOKEN}")
            self.addCleanup(ws.close)
            ws.sock.settimeout(40)
            resumed = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
            self.assertFalse(resumed.get("queued"))
            if create:
                # A Bot's chat is stored by the backend, as `hermes serve` keeps it.
                status, body = self.call("GET", f"/api/sessions/{stored}/messages")
                self.assertEqual(status, 200)
                stored_rows = body["messages"]
            else:
                stored_rows = self.stored_rows(stored)
            rows = [r for r in stored_rows if r["content"] == "never ran"]
            self.assertEqual([(r.get("display_kind"), r.get("display_metadata")) for r in rows], [("hidden", None)])

    # ------------------------------------------------------------ the API server

    def test_a_run_behind_another_answers_started_but_waits_queued(self):
        sid = f"api_fifo_{int(time.time() * 1000)}"
        status, first = self.call("POST", "/v1/runs", {"session_id": sid, "input": "slow first"}, port=self.gateway)
        self.assertEqual(status, 202)
        status, second = self.call("POST", "/v1/runs", {"session_id": sid, "input": "second"}, port=self.gateway)
        self.assertEqual((status, second["status"]), (202, "started"))
        _, polled = self.call("GET", f"/v1/runs/{second['run_id']}", port=self.gateway)
        self.assertEqual(polled["status"], "queued")
        status, body = self.call("POST", f"/v1/runs/{second['run_id']}/steer", {"input": "hurry"}, port=self.gateway)
        self.assertEqual((status, body["error"]["code"]), (409, "run_not_accepting_steer"))
        time.sleep(0.5)
        status, body = self.call("POST", f"/v1/runs/{first['run_id']}/steer", {"input": "hurry"}, port=self.gateway)
        self.assertEqual((status, body.get("accepted")), (200, True))
        # Stop on the queued run cancels only it.
        self.call("POST", f"/v1/runs/{second['run_id']}/stop", port=self.gateway)
        time.sleep(0.3)
        _, polled = self.call("GET", f"/v1/runs/{second['run_id']}", port=self.gateway)
        self.assertEqual(polled["status"], "cancelled")
        _, polled = self.call("GET", f"/v1/runs/{first['run_id']}", port=self.gateway)
        self.assertIn(polled["status"], ("running", "completed"))

    def test_a_run_stopped_while_its_approval_waits_is_cancelled_with_no_reply(self):
        """As Hermes (tools/approval.py, api_server_runs.py): the wait ends interrupted and fails closed,
        the step and its blocked result are stored, and the run ends cancelled without a reply."""
        sid = f"api_stop_approval_{int(time.time() * 1000)}"
        status, run = self.call("POST", "/v1/runs", {"session_id": sid, "input": "approve the cleanup"}, port=self.gateway)
        self.assertEqual(status, 202)
        deadline = time.time() + 10
        while self.call("GET", f"/v1/runs/{run['run_id']}", port=self.gateway)[1]["status"] != "waiting_for_approval":
            self.assertLess(time.time(), deadline, "the approval never came")
            time.sleep(0.2)
        status, body = self.call("POST", f"/v1/runs/{run['run_id']}/stop", port=self.gateway)
        self.assertEqual((status, body["status"]), (200, "stopping"))
        deadline = time.time() + 10
        while (polled := self.call("GET", f"/v1/runs/{run['run_id']}", port=self.gateway)[1])["status"] not in ("cancelled", "completed"):
            self.assertLess(time.time(), deadline, "the run never ended")
            time.sleep(0.2)
        self.assertEqual(polled["status"], "cancelled")
        time.sleep(0.5)
        rows = self.stored_rows(sid)
        self.assertEqual([r["role"] for r in rows[-3:]], ["user", "assistant", "tool"])
        self.assertEqual(rows[-2]["finish_reason"], "tool_calls")
        self.assertTrue(rows[-1]["content"].startswith("BLOCKED: Command approval was withdrawn"))

    def test_the_same_key_replays_the_run_and_another_body_conflicts(self):
        sid = f"api_key_{int(time.time() * 1000)}"
        headers = {"Idempotency-Key": f"key-{sid}"}
        _, first = self.call("POST", "/v1/runs", {"session_id": sid, "input": "once"}, port=self.gateway, headers=headers)
        status, again = self.call("POST", "/v1/runs", {"session_id": sid, "input": "once"}, port=self.gateway, headers=headers)
        self.assertEqual((status, again["run_id"], again["replayed"]), (202, first["run_id"], True))
        status, body = self.call("POST", "/v1/runs", {"session_id": sid, "input": "other"}, port=self.gateway, headers=headers)
        self.assertEqual((status, body["error"]["code"]), (409, "idempotency_key_conflict"))

    def test_the_api_servers_caps_refuse_in_hermes_words(self):
        sid = f"api_caps_{int(time.time() * 1000)}"
        self.addCleanup(self.call, "POST", "/api/mock/run-caps", {"max_runs": 10, "queue_max": 32}, port=self.gateway)
        status, caps = self.call("POST", "/api/mock/run-caps", {"queue_max": 1}, port=self.gateway)
        self.assertEqual((status, caps["queue_max"]), (200, 1))
        self.call("POST", "/v1/runs", {"session_id": sid, "input": "slow first"}, port=self.gateway)
        status, second = self.call("POST", "/v1/runs", {"session_id": sid, "input": "second"}, port=self.gateway)
        self.assertEqual(status, 202)
        time.sleep(0.3)
        # The store's refusal: 409, its message the bare reason.
        status, body = self.call("POST", "/v1/runs", {"session_id": sid, "input": "third"}, port=self.gateway)
        self.assertEqual((status, body["error"]["code"], body["error"]["message"]), (409, "queue_full", "queue_full"))
        # Two runs of this chat are live, so a cap of 2 is reached for any chat.
        self.call("POST", "/api/mock/run-caps", {"max_runs": 2, "queue_max": 32}, port=self.gateway)
        status, body = self.call("POST", "/v1/runs", {"session_id": f"{sid}_b", "input": "another chat"}, port=self.gateway)
        self.assertEqual((status, body["error"]["code"], body["error"]["type"]), (429, "rate_limit_exceeded", "rate_limit_error"))
        self.assertRegex(body["error"]["message"], r"^Too many concurrent runs \(max \d+\)$")
        self.call("POST", f"/v1/runs/{second['run_id']}/stop", port=self.gateway)

    def post_run(self, body, headers=None):
        """`POST /v1/runs` on the gateway: (status, Retry-After, body)."""
        request = urllib.request.Request(f"http://127.0.0.1:{self.gateway}/v1/runs", data=json.dumps(body).encode(), method="POST")
        request.add_header("Content-Type", "application/json")
        request.add_header("Authorization", f"Bearer {KEY}")
        for name, value in (headers or {}).items():
            request.add_header(name, value)
        try:
            with urllib.request.urlopen(request, timeout=40) as response:
                return response.status, response.headers.get("Retry-After"), json.loads(response.read() or b"null")
        except urllib.error.HTTPError as error:
            return error.code, error.headers.get("Retry-After"), json.loads(error.read() or b"null")

    def test_a_store_refusal_word_answers_every_try_as_hermes_store_does(self):
        for reason in ("storage_unavailable", "runtime_draining", "chain_moved"):
            with self.subTest(reason=reason):
                sid = f"api_{reason}_{int(time.time() * 1000)}"
                body = {"session_id": sid, "input": f"hello {reason}"}
                headers = {"Idempotency-Key": f"key-{sid}"}
                # store_error_response: 503, the bare reason as message and code, Retry-After: 1. The
                # app asks again under the same key, and each try is refused the same way.
                for _ in range(3):
                    status, retry_after, answer = self.post_run(body, headers)
                    self.assertEqual((status, retry_after), (503, "1"))
                    self.assertEqual(answer, {"error": {"message": reason, "type": "invalid_request_error",
                                                        "param": None, "code": reason}})
        # Without the word the same chat's message runs.
        status, _, answer = self.post_run({"session_id": sid, "input": "hello"})
        self.assertEqual((status, answer["status"]), (202, "started"))

    def test_the_failure_switch_answers_a_store_refusal_with_its_retry_after(self):
        self.addCleanup(self.call, "POST", "/api/mock/fail", {}, port=self.gateway)
        self.call("POST", "/api/mock/fail", {"status": 503, "reason": "chain_moved", "path": "/v1/runs"}, port=self.gateway)
        status, retry_after, answer = self.post_run({"session_id": "api_switch", "input": "hello"})
        self.assertEqual((status, retry_after, answer["error"]["code"], answer["error"]["message"]),
                         (503, "1", "chain_moved", "chain_moved"))

    def test_a_gateway_restart_keeps_a_keyed_runs_status_as_interrupted(self):
        """As Hermes (api_server_runs.py `_durable_run_status`): a run started under an Idempotency-Key
        reads `interrupted` after a restart cut it off, one without is gone, and neither stores more."""
        sid = f"api_restart_{int(time.time() * 1000)}"
        _, keyed = self.call("POST", "/v1/runs", {"session_id": sid, "input": "slow one"}, port=self.gateway,
                             headers={"Idempotency-Key": f"key-{sid}"})
        _, plain = self.call("POST", "/v1/runs", {"session_id": f"{sid}_b", "input": "slow two"}, port=self.gateway)
        time.sleep(1.5)
        status, body = self.call("POST", "/api/mock/restart-gateway", {}, port=self.gateway)
        self.assertEqual(status, 200)
        _, rows = self.call("GET", f"/api/sessions/{sid}/messages", port=self.gateway)
        status, run = self.call("GET", f"/v1/runs/{keyed['run_id']}", port=self.gateway)
        self.assertEqual((status, run["status"], run["error"]), (200, "interrupted", "The gateway restarted before this run settled."))
        status, events = self.call("GET", f"/v1/runs/{keyed['run_id']}/events", port=self.gateway)
        self.assertEqual((status, events["error"]["code"]), (404, "run_not_found"))
        status, gone = self.call("GET", f"/v1/runs/{plain['run_id']}", port=self.gateway)
        self.assertEqual((status, gone["error"]["code"]), (404, "run_not_found"))
        time.sleep(4.5)
        _, later = self.call("GET", f"/api/sessions/{sid}/messages", port=self.gateway)
        self.assertEqual(len(later["data"]), len(rows["data"]))
        self.assertNotEqual(later["data"][-1]["role"], "user")
        # An older Hermes kept no status over a restart.
        self.call("POST", "/api/mock/restart-gateway", {"forget": True}, port=self.gateway)
        status, _ = self.call("GET", f"/v1/runs/{keyed['run_id']}", port=self.gateway)
        self.assertEqual(status, 404)



class AuthorityPhotos(MockCase):
    """Photos on Hermes Agent 0.23.4's session authority (`docs/development.md`): staged in the Bot's
    image cache, so they outlive the runtime that staged them, and admitted only by a prompt that names them."""
    flags = ("--hermes-version", "0.23.4", "--session-authority")
    PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    def submit_photos(self, ws, sid, text, attachments, key):
        return self.submit(ws, sid, text, submission_id=key, attachments=attachments)

    def test_a_photo_staged_before_a_resume_still_sends_with_its_prompt(self):
        ws, sid, stored = self.open_chat(title="Bot Chat")
        staged = self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": self.PNG})["result"]
        self.assertEqual(staged["mime"], "image/png")
        self.call("POST", "/api/mock/drop-sockets", {"reap": 0.2})
        time.sleep(0.6)
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        resumed = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
        self.assertNotEqual(resumed["session_id"], sid)
        photo = [{"path": staged["path"], "mime": staged["mime"]}]
        answer = self.submit_photos(ws, resumed["session_id"], "describe", photo, "resumed-photo")
        self.assertEqual(answer["result"]["status"], "queued")

    def test_a_photo_nobody_staged_or_with_another_type_is_refused(self):
        ws, sid, _stored = self.open_chat(title="Bot Chat")
        staged = self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": self.PNG})["result"]
        for index, attachments in enumerate(([{"path": staged["path"].replace("upload_", "other_"), "mime": "image/png"}],
                                             [{"path": staged["path"], "mime": "image/tiff"}],
                                             [{"path": staged["path"], "mime": "image/png"}] * 11, [])):
            answer = self.submit_photos(ws, sid, "describe", attachments, f"refused-{index}")
            self.assertEqual(self.refusal(answer)[:2], (4001, "invalid_params"))

    def test_refuse_photos_refuses_the_next_ones_as_hermes_refuses_one(self):
        ws, sid, _stored = self.open_chat(title="Bot Chat")
        self.assertEqual(self.call("POST", "/api/mock/refuse-photos", {"count": 1})[0], 200)
        answer = self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": self.PNG})
        self.assertEqual(self.refusal(answer)[:2], (4001, "invalid_params"))
        self.assertTrue(self.rpc(ws, "image.attach_bytes", {"session_id": sid, "content_base64": self.PNG})["result"]["attached"])


class SessionStreamApproval(MockCase):
    """A turn on the chat's own stream (`POST /api/sessions/{id}/chat/stream`, a message with photos) asks for
    approval with Hermes 1.0.0's lean prompt, answered on its run (docs/development.md)."""
    PNG = "data:image/png;base64,iVBORw0KGgo="

    def stream(self, text):
        """Sends `text` with a photo on a new chat's stream; yields each event as (name, data)."""
        status, made = self.call("POST", "/api/sessions", {}, port=self.gateway)
        self.assertEqual(status, 201)
        body = {"message": [{"type": "text", "text": text}, {"type": "image_url", "image_url": {"url": self.PNG}}]}
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.gateway}/api/sessions/{made['session']['id']}/chat/stream",
            data=json.dumps(body).encode(), method="POST",
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {KEY}"})
        response = urllib.request.urlopen(request, timeout=40)
        self.addCleanup(response.close)
        name = None
        for line in response:
            field, _, value = line.decode().rstrip("\n").partition(": ")
            if field == "event":
                name = value
            elif field == "data":
                yield name, json.loads(value)

    def until(self, events, name):
        """Reads the stream until `name` comes; returns its data."""
        for kind, data in events:
            if kind == name:
                return data
        self.fail(f"the stream ended without {name}")

    def answer(self, prompt, choice):
        return self.call("POST", f"/v1/runs/{prompt['run_id']}/approval",
                         {"choice": choice, "request_id": prompt["request_id"]}, port=self.gateway)

    def test_a_flagged_approval_on_the_chats_stream_offers_once_and_deny_only(self):
        """"approve flagged" with a photo: the lean prompt says `smart_denied` with once and deny only, and the
        turn goes on after either answer (docs/notifications.md §3)."""
        for choice, ending in (("deny", "tool.failed"), ("once", "tool.completed")):
            with self.subTest(choice=choice):
                events = self.stream("approve flagged cleanup")
                prompt = self.until(events, "approval.request")
                self.assertEqual((prompt["smart_denied"], prompt["choices"]), (True, ["once", "deny"]))
                self.assertEqual((prompt["allow_session"], prompt["allow_permanent"]), (False, False))
                self.assertIn("sudo bash", prompt["command"])
                self.assertNotIn("execution_generation", prompt)
                status, run = self.call("GET", f"/v1/runs/{prompt['run_id']}", port=self.gateway)
                self.assertEqual((status, run["status"]), (200, "waiting_for_approval"))
                status, answered = self.answer(prompt, choice)
                self.assertEqual((status, answered["choice"], answered["resolved"]), (200, choice, 1))
                self.assertEqual(self.until(events, "tool.started")["args"]["command"], prompt["command"])
                kind, _ = next(events)
                self.assertEqual(kind, ending)
                self.until(events, "run.completed")
                status, refused = self.answer(prompt, choice)
                self.assertEqual((status, refused["error"]["code"]), (409, "approval_not_active"))

    def test_an_unflagged_approval_on_the_chats_stream_keeps_every_choice(self):
        events = self.stream("approve the cleanup")
        prompt = self.until(events, "approval.request")
        self.assertNotIn("smart_denied", prompt)
        self.assertEqual(prompt["choices"], ["once", "session", "always", "deny"])
        self.assertEqual(self.answer(prompt, "deny")[0], 200)
        self.until(events, "run.completed")


class OpenRequests(MockCase):
    """The push plugin's open requests, which every device's badge counts (#86). Its notices go to the simulator
    that registered: none does here, so nothing is sent."""
    relay = "simctl"


    def open_requests(self):
        status, state = self.call("GET", "/api/mock/push-state")
        self.assertEqual(status, 200)
        return state["open"]

    def until_open(self, count, seconds=10):
        deadline = time.time() + seconds
        while (now := self.open_requests()) != count and time.time() < deadline:
            time.sleep(0.2)
        self.assertEqual(now, count)

    def waiting_run(self, text):
        sid = f"api_open_{int(time.time() * 1000)}"
        status, run = self.call("POST", "/v1/runs", {"session_id": sid, "input": text}, port=self.gateway)
        self.assertEqual(status, 202)
        deadline = time.time() + 10
        while (polled := self.call("GET", f"/v1/runs/{run['run_id']}", port=self.gateway)[1])["status"] != "waiting_for_approval":
            self.assertLess(time.time(), deadline, "the approval never came")
            time.sleep(0.2)
        return run, polled

    def test_an_api_runs_approval_leaves_the_open_count_however_it_ends(self):
        """As the plugin hears Hermes's `post_approval_response` (an answer, Stop, a timeout): the request goes
        with the wait. It once stayed open after every API server approval, so the badge read 1 (#86)."""
        before = self.open_requests()
        run, polled = self.waiting_run("approve the cleanup")
        self.until_open(before + 1)
        prompt = polled["pending_controls"][0]
        status, _ = self.call("POST", f"/v1/runs/{run['run_id']}/approval",
                              {"request_id": prompt["prompt_id"], "execution_generation": prompt["execution_generation"],
                               "choice": "deny"}, port=self.gateway)
        self.assertEqual(status, 200)
        self.until_open(before)
        run, _ = self.waiting_run("approve the cleanup")
        self.until_open(before + 1)
        self.call("POST", f"/v1/runs/{run['run_id']}/stop", port=self.gateway)
        self.until_open(before)

    def test_a_flagged_runs_approval_offers_once_and_deny_only(self):
        """"approve flagged": Hermes's safety check flagged the command, so its prompt is `smart_denied`
        with once and deny only, and an answer for the session is refused (docs/notifications.md §3)."""
        before = self.open_requests()
        run, polled = self.waiting_run("approve flagged cleanup")
        self.until_open(before + 1)
        prompt = polled["pending_controls"][0]
        self.assertEqual((prompt["smart_denied"], prompt["choices"]), (True, ["once", "deny"]))
        self.assertIn("sudo bash", prompt["command"])
        answer = {"request_id": prompt["prompt_id"], "execution_generation": prompt["execution_generation"]}
        status, _ = self.call("POST", f"/v1/runs/{run['run_id']}/approval", {**answer, "choice": "session"},
                              port=self.gateway)
        self.assertEqual(status, 400)
        status, _ = self.call("POST", f"/v1/runs/{run['run_id']}/approval", {**answer, "choice": "deny"},
                              port=self.gateway)
        self.assertEqual(status, 200)
        self.until_open(before)

    def test_a_restart_under_a_waiting_card_takes_it_off_the_open_count(self):
        """A restart ends the wait with no hook: plugin 1.4.8 drops a request whose process is gone (#86)."""
        before = self.open_requests()
        ws, sid, stored = self.open_chat()
        self.assertTrue(self.rpc(ws, "client.capabilities", {"server_requests": True})["result"]["server_requests"])
        self.submit(ws, sid, "approve this cleanup")
        self.until_request(ws, "approval")
        self.until_open(before + 1)
        status, _ = self.call("POST", "/api/mock/restart-gateway", {})
        self.assertEqual(status, 200)
        self.until_open(before)
        self.waiting_run("approve the cleanup")
        self.until_open(before + 1)
        status, _ = self.call("POST", "/api/mock/restart-gateway", {}, port=self.gateway)
        self.assertEqual(status, 200)
        self.until_open(before)


if __name__ == "__main__":
    unittest.main()
