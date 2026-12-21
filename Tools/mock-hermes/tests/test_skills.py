"""Skills on the backend (`docs/bots-groups-skills.md` §3): `GET /api/skills` lists every skill with
whether it's on, `PUT /api/skills/toggle` turns one on or off per profile, the gateway's `/v1/skills`
lists the ones that are on, `--skills-500` fails it with Hermes's envelope, `--skills-empty` (on
backend.py and on server.py alone) and `POST /api/mock/skills/empty` list none, and `skills.manage`
answers an action it doesn't know with 4017.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_skills.py
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import urllib.request

from test_audio import Socket, free_port, printed, start_owned, stop
from test_sending import KEY, TOKEN, MockCase

SERVER = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "server.py")


class BackendSkills(MockCase):
    def setUp(self):
        super().setUp()
        self.assertEqual(self.call("POST", "/api/mock/skills/reset", {})[0], 200)

    def skills(self, profile=None):
        status, body = self.call("GET", "/api/skills" + (f"?profile={profile}" if profile else ""))
        self.assertEqual(status, 200)
        return body

    def toggle(self, name, enabled, profile=None):
        return self.call("PUT", "/api/skills/toggle" + (f"?profile={profile}" if profile else ""),
                         {"name": name, "enabled": enabled})

    def test_lists_skills_that_are_off_with_hermes_fields(self):
        skills = self.skills()
        self.assertIsInstance(skills, list)
        self.assertEqual({tuple(sorted(row)) for row in skills},
                         {("category", "description", "enabled", "locked", "name", "provenance", "usage")})
        state = {row["name"]: row["enabled"] for row in skills}
        self.assertFalse(state["blogwatcher"])
        self.assertTrue(state["arxiv"])
        self.assertEqual(skills, sorted(skills, key=lambda row: (row["category"], row["name"])))
        self.assertTrue(any(row["locked"] for row in skills))

    def test_toggle_persists_per_profile(self):
        self.assertEqual(self.toggle("arxiv", False), (200, {"ok": True, "name": "arxiv", "enabled": False}))
        self.assertFalse({row["name"]: row["enabled"] for row in self.skills()}["arxiv"])
        self.assertTrue({row["name"]: row["enabled"] for row in self.skills("ops")}["arxiv"])
        self.assertEqual(self.toggle("blogwatcher", True, profile="ops")[0], 200)
        self.assertTrue({row["name"]: row["enabled"] for row in self.skills("ops")}["blogwatcher"])
        self.assertFalse({row["name"]: row["enabled"] for row in self.skills()}["blogwatcher"])

    def test_gateway_lists_only_skills_that_are_on(self):
        status, body = self.call("GET", "/v1/skills", port=self.gateway)
        self.assertEqual(status, 200)
        names = {row["name"] for row in body["data"]}
        self.assertNotIn("blogwatcher", names)
        self.toggle("blogwatcher", True)
        names = {row["name"] for row in self.call("GET", "/v1/skills", port=self.gateway)[1]["data"]}
        self.assertIn("blogwatcher", names)

    def test_toggle_needs_a_name_and_a_boolean(self):
        status, body = self.call("PUT", "/api/skills/toggle", {"name": "arxiv", "enabled": "no"})
        self.assertEqual(status, 422)
        self.assertEqual(body["detail"][0]["loc"], ["body", "enabled"])

    def test_failing_toggles_keep_the_skill_as_it_was(self):
        self.assertEqual(self.call("POST", "/api/mock/skills/toggle-fails", {"on": True})[0], 200)
        self.addCleanup(self.call, "POST", "/api/mock/skills/reset", {})
        self.assertEqual(self.toggle("arxiv", False)[0], 500)
        self.assertTrue({row["name"]: row["enabled"] for row in self.skills()}["arxiv"])
        self.call("POST", "/api/mock/skills/reset", {})
        self.assertEqual(self.toggle("arxiv", False)[0], 200)

    def test_signed_out_answers_401(self):
        for method, path, body in (("GET", "/api/skills", None),
                                   ("PUT", "/api/skills/toggle", {"name": "arxiv", "enabled": False})):
            request = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", method=method,
                                             data=None if body is None else json.dumps(body).encode())
            request.add_header("Content-Type", "application/json")
            with self.assertRaises(urllib.error.HTTPError) as caught:
                urllib.request.urlopen(request, timeout=10)
            self.assertEqual(caught.exception.code, 401)
            self.assertEqual(json.loads(caught.exception.read()), {"detail": "Unauthorized"})

    def test_empty_switch_empties_both_lists_and_reset_brings_them_back(self):
        self.assertEqual(self.call("POST", "/api/mock/skills/empty", {"on": True}), (200, {"ok": True, "on": True}))
        self.addCleanup(self.call, "POST", "/api/mock/skills/reset", {})
        self.assertEqual(self.skills(), [])
        self.assertEqual(self.skills("ops"), [])
        self.assertEqual(self.call("GET", "/v1/skills", port=self.gateway), (200, {"object": "list", "data": []}))
        self.assertEqual(self.call("POST", "/api/mock/skills/reset", {})[0], 200)
        self.assertGreater(len(self.skills()), 0)
        self.assertGreater(len(self.call("GET", "/v1/skills", port=self.gateway)[1]["data"]), 0)

    def test_skills_manage_unknown_action_is_4017(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(20)
        self.next_id = 0
        listed = self.rpc(ws, "skills.manage", {"action": "list"})
        self.assertIn("skills", listed["result"])
        refused = self.rpc(ws, "skills.manage", {"action": "toggle"})
        self.assertEqual(refused["error"]["code"], 4017)
        self.assertEqual(refused["error"]["message"], "unknown skills action: toggle")


class GatewaySkills500(MockCase):
    flags = ("--skills-500",)

    def test_v1_skills_fails_with_the_gateway_envelope(self):
        status, body = self.call("GET", "/v1/skills", port=self.gateway)
        self.assertEqual(status, 500)
        self.assertEqual(body, {"error": {"message": "Failed to enumerate skills", "type": "server_error"}})

    def test_backend_still_lists_skills(self):
        status, body = self.call("GET", "/api/skills")
        self.assertEqual(status, 200)
        self.assertGreater(len(body), 0)


class BackendSkillsEmpty(MockCase):
    """`--skills-empty` with the gateway alongside: Bot Mode's list and the gateway's are both empty."""
    flags = ("--skills-empty",)

    def test_api_skills_is_an_empty_list_for_every_profile(self):
        for path in ("/api/skills", "/api/skills?profile=default", "/api/skills?profile=ops"):
            self.assertEqual(self.call("GET", path), (200, []), path)

    def test_v1_skills_is_an_empty_list_envelope(self):
        self.assertEqual(self.call("GET", "/v1/skills", port=self.gateway), (200, {"object": "list", "data": []}))

    def test_the_switch_brings_the_skills_back_while_it_runs(self):
        self.addCleanup(self.call, "POST", "/api/mock/skills/empty", {"on": True})
        self.assertEqual(self.call("POST", "/api/mock/skills/empty", {"on": False}), (200, {"ok": True, "on": False}))
        self.assertIn("arxiv", {row["name"] for row in self.call("GET", "/api/skills")[1]})
        self.assertIn("arxiv", {row["name"] for row in self.call("GET", "/v1/skills", port=self.gateway)[1]["data"]})


class GatewayOnlySkills(unittest.TestCase):
    """server.py on its own, as a gateway without Bot Mode: its built-in list, or none with `--skills-empty`."""

    def start(self, *flags):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        out = os.path.join(folder.name, "stdout")
        ports = []

        def launch():
            ports.append(free_port())
            with open(out, "w") as stdout:
                server = subprocess.Popen([sys.executable, "-I", SERVER, "--port", str(ports[-1]), "--key", KEY, *flags],
                                          stdout=stdout, stderr=subprocess.DEVNULL)
            return server, printed(out, f"listening on http://127.0.0.1:{ports[-1]} ")
        server = start_owned(launch)
        port = ports[-1]
        self.addCleanup(stop, server)
        request = urllib.request.Request(f"http://127.0.0.1:{port}/v1/skills")
        request.add_header("Authorization", f"Bearer {KEY}")
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status, json.loads(response.read())

    def test_lists_its_skills_by_default(self):
        status, body = self.start()
        self.assertEqual(status, 200)
        self.assertEqual(body["object"], "list")
        self.assertGreater(len(body["data"]), 0)

    def test_skills_empty_lists_none(self):
        self.assertEqual(self.start("--skills-empty"), (200, {"object": "list", "data": []}))


if __name__ == "__main__":
    unittest.main()
