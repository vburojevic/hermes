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


if __name__ == "__main__":
    unittest.main()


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
        self.assertRefused("gateway_inaccessible:runtime_exited")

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

    def test_status_counts_running_replies(self):
        self.assertEqual(self.call("GET", "/api/status")[1]["active_agents"], 2)
        answer = self.call("POST", "/api/mock/active-agents", {"count": None})[1]
        self.assertEqual(answer["active_agents"], 0)
        self.assertEqual(self.call("GET", "/api/status")[1]["active_agents"], 0)


class RelayFlagsNeedTheRelay(unittest.TestCase):
    def test_relay_state_without_session_relay_is_an_error(self):
        backend = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "backend.py")
        done = subprocess.run([sys.executable, "-I", backend, "--relay-state", "unavailable"],
                              capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 2)
        self.assertIn("need --session-relay", done.stderr)
