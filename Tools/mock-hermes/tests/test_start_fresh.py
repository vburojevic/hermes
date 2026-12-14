"""Archive and Start Fresh (docs/bots-groups-skills.md §1.5): Hermes Desktop's Archive on a Bot Chat, the
dashboard's fenced `PATCH /api/sessions/{id}` with `archived: true`, retires the chat's "Bot Chat" name
(hermes_state_titles.py `_retire_canonical_bot_chat_in_transaction`, #139779), so the Bot's next message
opens a new one. `--keeps-bot-chat-title` is a Hermes before that, which keeps the name.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_start_fresh.py
"""

import unittest

from test_sending import MockCase, Socket, TOKEN


class StartFresh(MockCase):
    def socket(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        return ws

    def bot_chat(self, ws, profile):
        """What the app reads: profiles.list's canonical chat, and session.list by title."""
        rows = self.rpc(ws, "profiles.list", {})["result"]["profiles"]
        canonical = next(row for row in rows if row["name"] == profile)["canonical_session"]
        listed = self.rpc(ws, "session.list", {"profile": profile, "title": "Bot Chat", "include_hidden": True})
        found = listed["result"]["sessions"]
        return (canonical or {}).get("id"), found[0]["id"] if found else None

    def archive(self, stored, profile, archived=True):
        status, snapshot = self.call("GET", f"/api/sessions/{stored}/mutation-snapshot?profile={profile}")
        self.assertEqual(status, 200)
        self.assertTrue(snapshot["exists"])
        return self.call("PATCH", f"/api/sessions/{stored}", {
            "archived": archived, "profile": profile, "request_id": f"archive-{stored}-{archived}",
            "expected_revision": snapshot["runtime_revision"], "expected_generation": snapshot["runtime_generation"]})

    def test_archiving_retires_the_name_and_keeps_the_messages(self):
        ws = self.socket()
        chat, by_title = self.bot_chat(ws, "researcher")
        self.assertIsNotNone(chat)
        self.assertEqual(chat, by_title)
        _, before = self.call("GET", f"/api/sessions/{chat}/messages?profile=researcher")
        status, answer = self.archive(chat, "researcher")
        self.assertEqual((status, answer["ok"], answer["archived"]), (200, True, True))
        status, row = self.call("GET", f"/api/sessions/{chat}?profile=researcher")
        self.assertEqual(status, 200)
        self.assertIsNone(row["title"])
        self.assertEqual((row["archived"], row["hidden"]), (1, 0))
        self.assertEqual(self.bot_chat(ws, "researcher"), (None, None))
        _, after = self.call("GET", f"/api/sessions/{chat}/messages?profile=researcher")
        self.assertEqual(len(after["messages"]), len(before["messages"]))

    def test_an_unfenced_archive_is_refused(self):
        ws = self.socket()
        chat, _ = self.bot_chat(ws, "writer")
        status, answer = self.call("PATCH", f"/api/sessions/{chat}", {"archived": True, "profile": "writer"})
        self.assertEqual((status, answer["detail"]), (409, "mutation_identity_required"))
        self.assertEqual(self.bot_chat(ws, "writer")[1], chat)

    def test_archiving_a_chat_hermes_lacks_says_not_found(self):
        status, snapshot = self.call("GET", "/api/sessions/nope/mutation-snapshot?profile=writer")
        self.assertEqual((status, snapshot["exists"]), (200, False))
        status, _ = self.call("PATCH", "/api/sessions/nope", {
            "archived": True, "profile": "writer", "request_id": "r", "expected_revision": 0})
        self.assertEqual(status, 404)

    def test_a_chat_the_provider_refuses_says_another_try_fails_the_same_way(self):
        # "no result": the failure the app answers with Archive and Start Fresh instead of Try Again.
        ws, sid, _ = self.open_chat(title="Bot Chat")
        self.assertIn("result", self.submit(ws, sid, "why is there no result"))
        complete = self.until_event(ws, "message.complete")
        self.assertEqual(complete["status"], "error")
        self.assertIn("has no result", complete["error"])
        self.assertEqual(complete["error_surface"]["retryable"], False)
        self.assertEqual(complete["error_surface"]["layer"], "provider")

    def test_the_archive_edit_can_fail_like_a_busy_database(self):
        self.addCleanup(self.call, "POST", "/api/mock/fail", {})
        ws = self.socket()
        chat, _ = self.bot_chat(ws, "ops")
        self.call("POST", "/api/mock/fail", {"status": 503, "message": "storage_unavailable",
                                             "path": f"/api/sessions/{chat}"})
        status, answer = self.call("PATCH", f"/api/sessions/{chat}", {
            "archived": True, "profile": "ops", "request_id": "r", "expected_revision": 0})
        self.assertEqual((status, answer["detail"]), (503, "storage_unavailable"))
        self.call("POST", "/api/mock/fail", {})
        self.assertEqual(self.bot_chat(ws, "ops")[1], chat)


class StartFreshOnAnOlderHermes(MockCase):
    flags = ("--keeps-bot-chat-title",)

    socket = StartFresh.socket
    bot_chat = StartFresh.bot_chat
    archive = StartFresh.archive

    def test_the_archived_chat_keeps_its_name_and_is_found_by_title(self):
        ws = self.socket()
        chat, _ = self.bot_chat(ws, "researcher")
        status, _ = self.archive(chat, "researcher")
        self.assertEqual(status, 200)
        _, row = self.call("GET", f"/api/sessions/{chat}?profile=researcher")
        self.assertEqual(row["title"], "Bot Chat")
        # profiles.list reports it absent, but a lookup by title still finds the archived chat.
        self.assertEqual(self.bot_chat(ws, "researcher"), (None, chat))
        status, _ = self.archive(chat, "researcher", archived=False)
        self.assertEqual(status, 200)
        self.assertEqual(self.bot_chat(ws, "researcher"), (chat, chat))


class StartFreshWithPush(StartFresh):
    """The same, with the push plugin loaded as the app's runs have it: its wrapper of `finish` passes the
    failure's `error_surface` through."""
    relay = "simctl"


if __name__ == "__main__":
    unittest.main()
