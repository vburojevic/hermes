"""Hermes 1.0's slash catalog and a group chat's fenced Retry in the mock, against 0.23.4's shapes:
`commands.catalog` serves `/reload` with its subcommands and the `retired` notices
(hermes_cli/commands.py@v1.0.0 RETIRED_COMMANDS), a retired name runs nothing, and `groups.retry`
takes only the exact attempt (gateway/session_hosted_controls.py@v1.0.0 `_control_task`), and so do
steer and redirect (gateway/session_busy_controls.py@v1.0.0 `correct`).

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_v1_commands_rooms.py
"""

import os
import subprocess
import sys
import time
import unittest

from test_sending import MockCase, Socket, TOKEN


class RoomCase(MockCase):
    def socket(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        return ws

    def stuck_room(self, ws, room_id):
        members = [{"member_id": "ops", "profile": "ops", "handle": "ops", "display_name": "Ops"}]
        self.rpc(ws, "groups.create", {"room_id": room_id, "name": "Release", "members": members})
        self.rpc(ws, "groups.send", {"room_id": room_id, "event_id": f"e-{room_id}", "payload": {"text": "stuck again"}})
        for _ in range(50):
            pending = self.rpc(ws, "groups.state", {"room_id": room_id})["result"]["driver_status"]["pending_actions"]
            if pending:
                return pending[0]
            time.sleep(0.1)
        self.fail("no Retry was offered")

    def room(self, ws, room_id, profiles=("writer", "ops")):
        names = {"default": "Hermes", "researcher": "Research Buddy", "writer": "Ada", "ops": "Ops", "scout": "Scout"}
        members = [self.member(p, names[p]) for p in profiles]
        return self.rpc(ws, "groups.create", {"room_id": room_id, "name": "Release", "members": members})["result"]["room"]

    @staticmethod
    def member(profile, name):
        return {"member_id": profile, "profile": profile, "handle": profile, "display_name": name,
                "target": {"kind": "local", "profile": profile}}

    def pending(self, ws, room_id, kinds):
        for _ in range(50):
            pending = self.rpc(ws, "groups.state", {"room_id": room_id})["result"]["driver_status"]["pending_actions"]
            if pending:
                self.assertEqual([a["kind"] for a in pending], kinds)
                return pending
            time.sleep(0.1)
        self.fail("nothing was offered")



class V1(RoomCase):
    flags = ("--session-relay",)

    def test_catalog_serves_reload_and_retired_notices(self):
        ws = self.socket()
        catalog = self.rpc(ws, "commands.catalog", {})["result"]
        names = [pair[0] for pair in catalog["pairs"]]
        self.assertIn("/reload", names)
        self.assertNotIn("/reload-mcp", names)
        self.assertEqual(catalog["sub"]["/reload"], ["mcp", "skills"])
        self.assertEqual(catalog["retired"]["/reload-mcp"], "`/reload-mcp` is now `/reload mcp`.")

    def test_a_retired_name_answers_its_notice(self):
        ws = self.socket()
        answer = self.rpc(ws, "slash.exec", {"command": "/reload-mcp"})["result"]
        self.assertEqual(answer["output"], "`/reload-mcp` is now `/reload mcp`.")
        reloaded = self.rpc(ws, "slash.exec", {"command": "/reload mcp"})["result"]["output"]
        self.assertTrue(reloaded.startswith("🔄 **MCP Servers Reloaded**"))

    def test_retry_fences_on_the_exact_attempt(self):
        ws = self.socket()
        action = self.stuck_room(ws, "room-v1")
        self.assertEqual(action["kind"], "retry")
        task = {"room_id": "room-v1", "task_id": action["task_id"]}
        self.assertEqual(self.rpc(ws, "groups.retry", task)["error"]["message"], "invalid_params")
        stale = self.rpc(ws, "groups.retry", {**task, "member_id": "ops", "execution_generation": 1})["error"]
        self.assertEqual((stale["code"], stale["message"]), (5118, "stale_generation"))
        exact = {**task, "member_id": action["member_id"], "execution_generation": action["execution_generation"]}
        result = self.rpc(ws, "groups.retry", exact)["result"]
        self.assertTrue(result["retried"])
        self.assertEqual(result["task"]["execution_generation"], action["execution_generation"] + 1)

    def test_capabilities_list_members_and_discard_and_who_can_join(self):
        ws = self.socket()
        capabilities = self.rpc(ws, "groups.capabilities", {})["result"]
        self.assertIn("groups.members.update", capabilities["methods"])
        self.assertIn("groups.discard", capabilities["methods"])
        self.assertIn("writer", capabilities["seatable_profiles"])
        self.assertNotIn("scout", capabilities["seatable_profiles"])

    def test_members_update_replaces_the_roster_at_its_revision(self):
        ws = self.socket()
        room = self.room(ws, "room-members")
        members = room["members"] + [self.member("researcher", "Research Buddy")]
        edit = {"room_id": "room-members", "event_id": "edit-1", "expected_revision": room["revision"], "members": members}
        changed = self.rpc(ws, "groups.members.update", edit)["result"]["room"]
        self.assertEqual((changed["revision"], len(changed["members"])), (room["revision"] + 1, 3))
        again = self.rpc(ws, "groups.members.update", edit)["result"]["room"]
        self.assertTrue(again["idempotent"])
        other = self.rpc(ws, "groups.members.update", {**edit, "members": room["members"]})["error"]
        self.assertEqual((other["code"], other["message"]),
                         (5127, "event_id already exists with different immutable content"))
        log = self.rpc(ws, "groups.log", {"room_id": "room-members", "since_seq": 0})["result"]["events"]
        event = next(e for e in log if e["kind"] == "room.members_changed")
        self.assertEqual([m["profile"] for m in event["payload"]["previous_members"]], ["writer", "ops"])
        self.assertEqual([m["profile"] for m in event["payload"]["members"]], ["writer", "ops", "researcher"])
        self.assertEqual(event["payload"]["expected_revision"], room["revision"])

    def test_members_update_refusals(self):
        ws = self.socket()
        room = self.room(ws, "room-refused")
        edit = {"room_id": "room-refused", "event_id": "edit-2", "expected_revision": room["revision"]}
        stale = self.rpc(ws, "groups.members.update", {**edit, "expected_revision": 9, "members": room["members"]})["error"]
        self.assertEqual((stale["code"], stale["data"]["reason"]), (4129, "room_membership_conflict"))
        self.assertEqual(stale["message"], "This Group Chat changed. Reopen Manage members and try again.")
        alone = self.rpc(ws, "groups.members.update", {**edit, "members": room["members"][:1]})["error"]
        self.assertEqual((alone["code"], alone["message"]), (5127, "members must contain between 2 and 6 entries"))
        scout = self.rpc(ws, "groups.members.update", {**edit, "members": room["members"] + [self.member("scout", "Scout")]})
        self.assertEqual((scout["error"]["code"], scout["error"]["message"]), (5127, "A new Bot must be eligible on this gateway."))
        self.stuck_room(ws, "room-busy")
        busy_room = self.rpc(ws, "groups.state", {"room_id": "room-busy"})["result"]["room"]
        busy = self.rpc(ws, "groups.members.update", {"room_id": "room-busy", "event_id": "edit-3",
                                                      "expected_revision": busy_room["revision"],
                                                      "members": busy_room["members"] + [self.member("writer", "Ada")]})["error"]
        self.assertEqual((busy["code"], busy["data"]["reason"]), (4129, "room_membership_busy"))
        self.rpc(ws, "groups.stop", {"room_id": "room-busy"})

    def test_discard_fences_on_the_exact_attempt(self):
        ws = self.socket()
        self.room(ws, "room-lost")
        self.rpc(ws, "groups.send", {"room_id": "room-lost", "event_id": "e-lost", "payload": {"text": "lost again"}})
        action = self.pending(ws, "room-lost", ["discard"])[0]
        task = {"room_id": "room-lost", "task_id": action["task_id"]}
        self.assertEqual(self.rpc(ws, "groups.discard", task)["error"]["message"], "invalid_params")
        stale = self.rpc(ws, "groups.discard", {**task, "member_id": action["member_id"], "execution_generation": 1})["error"]
        self.assertEqual((stale["code"], stale["message"]), (5125, "stale_generation"))
        exact = {**task, "member_id": action["member_id"], "execution_generation": action["execution_generation"]}
        result = self.rpc(ws, "groups.discard", exact)["result"]
        self.assertEqual((result["discarded"], result["task"]["status"]), (True, "discarded"))
        self.assertEqual(self.rpc(ws, "groups.discard", exact)["error"]["message"], "stale_generation")
        self.rpc(ws, "groups.stop", {"room_id": "room-lost"})

    def test_a_turn_on_another_gateway_offers_retry_and_discard(self):
        ws = self.socket()
        self.room(ws, "room-elsewhere")
        self.rpc(ws, "groups.send", {"room_id": "room-elsewhere", "event_id": "e-else", "payload": {"text": "elsewhere"}})
        retry, discard = self.pending(ws, "room-elsewhere", ["retry", "discard"])
        self.assertEqual(retry["task_id"], discard["task_id"])
        self.rpc(ws, "groups.stop", {"room_id": "room-elsewhere"})

    def test_discard_of_a_room_this_gateway_doesnt_own_is_refused(self):
        ws = self.socket()
        self.room(ws, "room-theirs")
        self.rpc(ws, "groups.send", {"room_id": "room-theirs", "event_id": "e-theirs", "payload": {"text": "not ours"}})
        action = self.pending(ws, "room-theirs", ["retry", "discard"])[1]
        refused = self.rpc(ws, "groups.discard", {"room_id": "room-theirs", "task_id": action["task_id"],
                                                  "member_id": action["member_id"],
                                                  "execution_generation": action["execution_generation"]})["error"]
        self.assertEqual((refused["code"], refused["message"]),
                         (4127, "Only the Hermes gateway that owns this Group Chat can discard its work."))
        # Retrying settles the attempt, so its Discard goes with it.
        self.rpc(ws, "groups.retry", {"room_id": "room-theirs", "task_id": action["task_id"],
                                      "member_id": action["member_id"],
                                      "execution_generation": action["execution_generation"]})
        pending = self.rpc(ws, "groups.state", {"room_id": "room-theirs"})["result"]["driver_status"]["pending_actions"]
        self.assertFalse([a for a in pending if a["task_id"] == action["task_id"]])
        self.rpc(ws, "groups.stop", {"room_id": "room-theirs"})

    def test_bot_delivery_list_shows_who_a_bot_is_waiting_on(self):
        ws = self.socket()
        self.room(ws, "room-team", ("writer", "ops", "researcher"))
        self.assertEqual(self.rpc(ws, "bot_delivery.list", {"profile": "writer"})["result"],
                         {"sender": "writer", "deliveries": []})
        self.rpc(ws, "groups.send", {"room_id": "room-team", "event_id": "e-team", "payload": {"text": "ask your teammates"}})
        for _ in range(50):
            deliveries = self.rpc(ws, "bot_delivery.list", {"profile": "writer"})["result"]["deliveries"]
            if deliveries:
                break
            time.sleep(0.1)
        self.assertEqual([(d["target"], d["state"]) for d in deliveries], [("ops", "working"), ("researcher", "queued")])
        unknown = self.rpc(ws, "bot_delivery.list", {"profile": "nobody"})["error"]
        self.assertEqual((unknown["code"], unknown["message"], unknown["data"]["reason"]),
                         (4092, "no profile 'nobody' on this gateway", "unknown_profile"))
        self.rpc(ws, "groups.stop", {"room_id": "room-team"})

    def test_a_reply_lists_the_tools_it_used(self):
        ws = self.socket()
        self.room(ws, "room-tools")
        self.rpc(ws, "groups.send", {"room_id": "room-tools", "event_id": "e-tools", "payload": {"text": "which tools"}})
        for _ in range(150):
            log = self.rpc(ws, "groups.log", {"room_id": "room-tools", "since_seq": 0})["result"]["events"]
            record = next((e for e in log if e["kind"] == "turn.tools"), None)
            if record:
                break
            time.sleep(0.1)
        else:
            self.fail("no turn.tools")
        reply = next(e for e in log if e["event_id"] == record["payload"]["message_event_id"])
        self.assertEqual(reply["payload"]["round_index"], 1)
        self.assertEqual(record["payload"]["member_id"], "writer")
        self.assertEqual([t["status"] for t in record["payload"]["tools"]], ["ok", "ok", "error"])
        self.assertEqual(record["payload"]["omitted"], 4)


class ColdStart(MockCase):
    """A cold 1.0 backend (web_server_session_relay.py@v1.0.0): `/api/status.session_relay` says `starting`
    and a new socket waits for the gateway before `gateway.ready`; then `ready`."""
    flags = ("--session-relay", "--cold-start", "3")

    def test_status_says_starting_until_the_socket_is_ready(self):
        status, body = self.call("GET", "/api/status")
        self.assertEqual(status, 200)
        self.assertEqual(body["session_relay"]["state"], "starting")
        self.assertNotIn("detail", body["session_relay"])
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(10)
        ready = ws.recv()
        self.assertEqual(ready["params"]["type"], "gateway.ready")
        self.assertEqual(self.call("GET", "/api/status")[1]["session_relay"]["state"], "ready")


class OlderStatus(MockCase):
    flags = ("--hermes-version", "0.23.4", "--session-authority")

    def test_status_has_no_session_relay(self):
        self.assertNotIn("session_relay", self.call("GET", "/api/status")[1])


class Corrections(MockCase):
    flags = ("--session-relay",)

    def running_generation(self, ws, stored):
        for _ in range(50):
            snapshot = self.rpc(ws, "session.resume", {"session_id": stored, "omit_messages": True})["result"]
            if snapshot.get("running"):
                return snapshot["execution_generation"]
            time.sleep(0.1)
        self.fail("the turn never ran")

    def test_steer_and_redirect_name_the_running_turn(self):
        ws, sid, stored = self.open_chat()
        self.submit(ws, sid, "slow please")
        generation = self.running_generation(ws, stored)
        code, reason, _ = self.refusal(self.rpc(ws, "session.steer", {"session_id": sid, "text": "now"}))
        self.assertEqual((code, reason), (4001, "invalid_params"))
        stale = self.rpc(ws, "session.steer", {"session_id": sid, "text": "now", "execution_generation": generation + 1})
        self.assertEqual(self.refusal(stale)[1], "stale_generation")
        time.sleep(0.6)
        steer = self.rpc(ws, "session.steer", {"session_id": sid, "text": "now", "execution_generation": generation})["result"]
        self.assertEqual((steer["status"], steer["execution_generation"]), ("queued", generation))
        redirect = self.rpc(ws, "session.redirect", {"session_id": sid, "text": "other way",
                                                     "execution_generation": generation})["result"]
        self.assertEqual(redirect["status"], "redirected")
        self.rpc(ws, "session.interrupt", {"session_id": sid, "execution_generation": generation})


class Older(RoomCase):
    def test_catalog_keeps_reload_mcp_without_retired(self):
        ws = self.socket()
        catalog = self.rpc(ws, "commands.catalog", {})["result"]
        self.assertIn("/reload-mcp", [pair[0] for pair in catalog["pairs"]])
        self.assertNotIn("retired", catalog)

    def test_reload_mcp_runs(self):
        ws = self.socket()
        reloaded = self.rpc(ws, "slash.exec", {"command": "/reload-mcp"})["result"]["output"]
        self.assertTrue(reloaded.startswith("🔄 **MCP Servers Reloaded**"))

    def test_retry_takes_the_task_alone(self):
        ws = self.socket()
        action = self.stuck_room(ws, "room-old")
        result = self.rpc(ws, "groups.retry", {"room_id": "room-old", "task_id": action["task_id"]})["result"]
        self.assertTrue(result["retried"])

    def test_hermes_1_methods_are_unknown(self):
        ws = self.socket()
        for method in ("groups.members.update", "groups.discard", "bot_delivery.list"):
            error = self.rpc(ws, method, {"room_id": "room-old"})["error"]
            self.assertEqual((error["code"], error["message"]), (-32601, f"unknown method: {method}"))
        capabilities = self.rpc(ws, "groups.capabilities", {})["result"]
        self.assertNotIn("groups.members.update", capabilities["methods"])
        self.assertNotIn("groups.discard", capabilities["methods"])
        self.assertNotIn("seatable_profiles", capabilities)


class RelayStates(MockCase):
    """The relayed gateway's states (web_server_session_relay.py@v1.0.0): `unavailable` and a
    `gateway_starting:` reason refuse a new socket with 4513 and `gateway_unavailable: <reason>`,
    `local` runs it in the backend, and `/api/status` carries `active_agents` for the restart warning."""
    flags = ("--session-relay", "--relay-state", "unavailable", "--active-agents", "2")

    def tearDown(self):
        self.call("POST", "/api/mock/relay", {"state": "unavailable"})
        self.call("POST", "/api/mock/active-agents", {"count": 2})

    def socket(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(10)
        return ws

    def relay_status(self):
        status, body = self.call("GET", "/api/status")
        self.assertEqual(status, 200)
        return body["session_relay"]

    def assertRefused(self, reason):
        ws = self.socket()
        self.assertIsNone(ws.recv())
        self.assertEqual((ws.close_code, ws.close_reason), (4513, f"gateway_unavailable: {reason}"))

    def test_a_stopped_gateway_refuses_sockets(self):
        relay = self.relay_status()
        self.assertEqual((relay["mode"], relay["state"], relay["reason"]),
                         ("gateway", "unavailable", "gateway_inaccessible:runtime_exited"))
        self.assertFalse(self.call("GET", "/api/status")[1]["gateway_running"])
        self.assertRefused("gateway_inaccessible:runtime_exited")

    def test_a_stall_stays_on_status_until_a_socket_gets_through(self):
        self.call("POST", "/api/mock/relay", {})
        ws = self.socket()
        self.assertEqual(ws.recv()["params"]["type"], "gateway.ready")
        status, body = self.call("POST", "/api/mock/relay", {"state": "unavailable", "stalled": 3, "close": True})
        self.assertEqual(status, 200)
        while ws.recv() is not None:
            pass
        self.assertEqual((ws.close_code, ws.close_reason), (4513, "gateway_unavailable: gateway_starting:deadline"))
        self.assertRefused("gateway_starting:deadline")  # still stalled
        time.sleep(3.2)
        # Hermes keeps the failed dial's verdict while its gateway runs again.
        status = self.call("GET", "/api/status")[1]
        self.assertEqual((status["session_relay"]["state"], status["session_relay"]["reason"]),
                         ("unavailable", "gateway_starting:deadline"))
        self.assertTrue(status["gateway_running"])
        self.assertEqual(self.socket().recv()["params"]["type"], "gateway.ready")
        relay = self.relay_status()
        self.assertEqual((relay["state"], relay["reason"]), ("ready", None))

    def test_gateway_running_follows_the_reason(self):
        for reason, running in [("gateway_absent:stopped", False), ("gateway_inaccessible:runtime_start_failed", False),
                                ("protocol_mismatch", True), ("dial_refused", True), ("gateway_draining:update_paused", True)]:
            self.call("POST", "/api/mock/relay", {"state": "unavailable", "reason": reason})
            self.assertEqual(self.call("GET", "/api/status")[1]["gateway_running"], running, reason)
        self.call("POST", "/api/mock/relay", {"state": "local"})
        self.assertFalse(self.call("GET", "/api/status")[1]["gateway_running"])

    def test_only_an_unavailable_relay_stalls(self):
        status, body = self.call("POST", "/api/mock/relay", {"state": "starting", "stalled": 5})
        self.assertEqual(status, 400)
        self.assertIn("stalled", body["detail"])
        status, body = self.call("POST", "/api/mock/relay", {"state": "unavailable", "stalled": "long"})
        self.assertEqual(status, 400)
        self.assertIn("seconds", body["detail"])

    def test_starting_is_unavailable_with_a_starting_reason(self):
        self.assertEqual(self.call("POST", "/api/mock/relay", {"state": "starting"})[0], 200)
        relay = self.relay_status()
        self.assertEqual((relay["state"], relay["reason"]), ("unavailable", "gateway_starting:not_ready"))
        self.assertRefused("gateway_starting:not_ready")

    def test_a_reason_of_its_own(self):
        self.call("POST", "/api/mock/relay", {"state": "unavailable", "reason": "gateway_absent:stopped"})
        self.assertEqual(self.relay_status()["reason"], "gateway_absent:stopped")
        self.assertRefused("gateway_absent:stopped")

    def test_local_runs_sockets_in_the_backend(self):
        self.call("POST", "/api/mock/relay", {"state": "local"})
        relay = self.relay_status()
        self.assertEqual((relay["mode"], relay["state"]), ("local", "ready"))
        self.assertEqual(self.socket().recv()["params"]["type"], "gateway.ready")

    def test_ready_again_takes_sockets(self):
        self.call("POST", "/api/mock/relay", {})
        relay = self.relay_status()
        self.assertEqual((relay["mode"], relay["state"], relay["reason"]), ("gateway", "ready", None))
        self.assertEqual(self.socket().recv()["params"]["type"], "gateway.ready")

    def test_close_ends_open_sockets_with_4513(self):
        self.call("POST", "/api/mock/relay", {})
        ws = self.socket()
        self.assertEqual(ws.recv()["params"]["type"], "gateway.ready")
        status, body = self.call("POST", "/api/mock/relay", {"state": "unavailable", "close": True})
        self.assertEqual((status, body["session_relay"]["state"]), (200, "unavailable"))
        while ws.recv() is not None:
            pass
        self.assertEqual(ws.close_code, 4513)
        self.assertEqual(ws.close_reason, "gateway_unavailable: gateway_inaccessible:runtime_exited")

    def test_a_state_it_does_not_know_is_refused(self):
        status, body = self.call("POST", "/api/mock/relay", {"state": "sleeping"})
        self.assertEqual(status, 400)
        self.assertIn("unavailable", body["detail"])

    def active_agents(self):
        return self.call("GET", "/api/status")[1]["active_agents"]

    def test_status_counts_running_replies(self):
        self.assertEqual(self.active_agents(), 2)
        answer = self.call("POST", "/api/mock/active-agents", {"count": None})[1]
        self.assertEqual(answer["active_agents"], 0)
        self.assertEqual(self.active_agents(), 0)
        # A reply waiting on its approval card is running until the card is answered. The relay asks
        # this socket as an older client, so the answer is the response to its request.
        self.call("POST", "/api/mock/relay", {"state": "local"})
        ws, sid, _ = self.open_chat()
        self.assertEqual(self.active_agents(), 0)
        self.assertIn("result", self.submit(ws, sid, "approve this cleanup"))
        asked = self.until_request(ws, "approval")
        self.assertEqual(self.active_agents(), 1)
        ws.send({"jsonrpc": "2.0", "id": asked["id"], "result": {"choice": "deny"}})
        self.until_event(ws, "session.info", where=lambda p: p.get("running") is False)
        self.assertEqual(self.active_agents(), 0)
        # Nothing of the mock's own starts later and counts: the projects demo turn, a second after
        # start, stays off under --quiet-world.
        time.sleep(1.5)
        self.assertEqual(self.active_agents(), 0)


class RelayFlagsNeedTheRelay(unittest.TestCase):
    def test_relay_state_without_session_relay_is_an_error(self):
        backend = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "backend.py")
        done = subprocess.run([sys.executable, "-I", backend, "--relay-state", "unavailable"],
                              capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 2)
        self.assertIn("need --session-relay", done.stderr)


if __name__ == "__main__":
    unittest.main()
