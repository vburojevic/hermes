"""Boards from Hermes Desktop (`docs/chat.md` §3): the hermes-genui plugin's routes answer as its
`dashboard/plugin_api.py` does, refusals included, Hermes refuses for a plugin that is off or not
installed, and "desktop board" replies with the board's tag on the gateway, in socket chats and in
Bot Chats.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_genui.py
"""

import time
import unittest
import urllib.error
import urllib.request

from test_sending import TOKEN, MockCase

BASE = "/api/plugins/hermes-genui/blocks"
TAG = '::blocks{id="670759fe"}'


class GenuiRoutes(MockCase):
    def setUp(self):
        super().setUp()
        self.assertEqual(self.call("POST", "/api/mock/genui/reset", {})[0], 200)

    def test_markdown_is_the_boards_text(self):
        status, body = self.call("GET", f"{BASE}/670759fe/markdown")
        self.assertEqual(status, 200)
        self.assertEqual(set(body), {"markdown"})
        self.assertTrue(body["markdown"].startswith("**Lisbon trip budget**\n\nTotal: 1,840 €"))
        self.assertIn("| Day | Plan | Cost |\n| --- | --- | --- |", body["markdown"])
        self.assertIn("- [x] Reserve the fado dinner", body["markdown"])

    def test_profile_query_is_accepted(self):
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown?profile=ops")[0], 200)

    def test_versions_reach_back(self):
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown?version=1")[1],
                         {"markdown": "**Lisbon trip budget**\n\nTotal: 1,520 €"})
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown?version=0"),
                         (400, {"error": "version must be a number 1 or up"}))
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown?version=x"),
                         (400, {"error": "version must be a number 1 or up"}))
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown?version=7"),
                         (404, {"error": "no version 7 of this board"}))
        status, body = self.call("GET", f"{BASE}/670759fe/versions")
        self.assertEqual(status, 200)
        self.assertEqual([(row["version"], row["current"]) for row in body["versions"]], [(2, True), (1, False)])

    def test_board_answers_its_blocks(self):
        status, body = self.call("GET", f"{BASE}/670759fe")
        self.assertEqual(status, 200)
        self.assertEqual(body["version"], 2)
        self.assertEqual(body["blocks"][0], {"type": "heading", "text": "Lisbon trip budget"})
        self.assertIn("stored", body)

    def test_unknown_boards_answer_not_found(self):
        for path in ("", "/markdown", "/versions", "/state"):
            self.assertEqual(self.call("GET", f"{BASE}/0badc0de{path}"), (404, {"error": "not found"}), path)
        self.assertEqual(self.call("GET", f"{BASE}/not-an-id/markdown"), (404, {"error": "not found"}))
        self.assertEqual(self.call("PUT", f"{BASE}/0badc0de/state", {"state": {}}), (404, {"error": "not found"}))

    def test_state_saves_and_refuses(self):
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/state"), (200, {}))
        self.assertEqual(self.call("PUT", f"{BASE}/670759fe/state", {"state": {"3": [0]}}), (200, {"ok": True}))
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/state"), (200, {"state": {"3": [0]}}))
        self.assertEqual(self.call("PUT", f"{BASE}/670759fe/state", {"state": [1]}),
                         (400, {"error": "body must be {\"state\": {...}}"}))
        self.assertEqual(self.call("PUT", f"{BASE}/670759fe/state", {"state": {"big": "x" * 21000}}),
                         (413, {"error": "state too big"}))

    def test_writer_unavailable(self):
        self.call("POST", "/api/mock/genui", {"writer": False})
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown"), (500, {"error": "text writer unavailable"}))
        self.assertEqual(self.call("GET", f"{BASE}/670759fe")[0], 200)

    def test_hermes_refuses_a_plugin_that_is_off_or_missing(self):
        self.call("POST", "/api/mock/genui", {"plugin": "disabled"})
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown"), (404, {"detail": "Plugin not found"}))
        self.call("POST", "/api/mock/genui", {"plugin": "absent"})
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown"), (404, {"detail": "Not Found"}))
        self.call("POST", "/api/mock/genui/reset", {})
        self.assertEqual(self.call("GET", f"{BASE}/670759fe/markdown")[0], 200)

    def test_signed_out_answers_401(self):
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}{BASE}/670759fe/markdown")
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(request, timeout=10)
        self.assertEqual(caught.exception.code, 401)


class GenuiReplies(MockCase):
    def test_gateway_run_replies_with_the_tag(self):
        sid = f"api_genui_{int(time.time() * 1000)}"
        status, run = self.call("POST", "/v1/runs", {"session_id": sid, "input": "Show me the desktop board"},
                                port=self.gateway)
        self.assertEqual(status, 202)
        deadline = time.time() + 20
        while time.time() < deadline:
            status, body = self.call("GET", f"/v1/runs/{run['run_id']}", port=self.gateway)
            if body.get("status") == "completed":
                break
            time.sleep(0.2)
        self.assertEqual(body.get("status"), "completed")
        self.assertIn("\n" + TAG + "\n", body.get("output") or "")

    def test_socket_chat_replies_with_the_tag(self):
        self.assertIn("\n" + TAG + "\n", self.socket_reply({}, "desktop board"))

    def test_bot_chat_replies_with_the_tag(self):
        self.assertIn("\n" + TAG + "\n", self.socket_reply({"title": "Bot Chat"}, "desktop board"))

    def test_gone_names_a_board_that_is_not_stored(self):
        self.assertIn('::blocks{id="0badc0de"}', self.socket_reply({}, "desktop board gone"))

    def socket_reply(self, create, text):
        ws, sid, _ = self.open_chat(**create)
        self.submit(ws, sid, text)
        return self.until_event(ws, "message.complete")["text"]

if __name__ == "__main__":
    unittest.main()
