"""Skills on the backend (`docs/bots-groups-skills.md` §3): `GET /api/skills` lists every skill with
whether it's on, `PUT /api/skills/toggle` turns one on or off per profile, the gateway's `/v1/skills`
lists the ones that are on, `--skills-500` fails it with Hermes's envelope, and `skills.manage`
answers an action it doesn't know with 4017.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_skills.py
"""

import json
import unittest
import urllib.error
import urllib.request

from test_audio import Socket
from test_sending import TOKEN, MockCase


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


if __name__ == "__main__":
    unittest.main()
