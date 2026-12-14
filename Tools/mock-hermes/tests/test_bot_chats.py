"""A Bot's other chats (docs/bots-groups-skills.md §1.2b): with `--bot-chats` Research Buddy keeps
six chats beside its Bot Chat, one working now, listed by Hermes' cross-profile session list
(hermes_cli/web_routers/profiles.py) and archived or deleted over the socket
(tui_gateway/methods_session.py). `--older-hermes-chats` is a Hermes without the list.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_bot_chats.py
"""

from test_sending import MockCase, Socket, TOKEN

# What the app leaves out of a Bot's chats: its workers and routines (BotChats.excludedSources).
WORKERS = {"acp", "cron", "kanban", "oneshot", "subagent", "tool"}


class ChatsCase(MockCase):
    def socket(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        return ws

    def chats(self, profile="researcher", **query):
        query = {"profile": profile, "order": "recent", "exclude_sources": ",".join(sorted(WORKERS)), **query}
        params = "&".join(f"{key}={value}" for key, value in query.items())
        status, body = self.call("GET", f"/api/profiles/sessions?{params}")
        self.assertEqual(status, 200, body)
        return body


class BotChats(ChatsCase):
    flags = ("--bot-chats",)

    def test_lists_the_bots_titled_chats_newest_first_without_its_bot_chat(self):
        body = self.chats()
        rows = body["sessions"]
        self.assertEqual(len(rows), 6)
        self.assertEqual(rows[0]["title"], "KV cache papers")
        self.assertTrue(all(row["profile"] == "researcher" for row in rows))
        self.assertNotIn("Bot Chat", [row["title"] for row in rows])
        self.assertIn(None, [row["title"] for row in rows])
        times = [row["last_active"] for row in rows]
        self.assertEqual(times, sorted(times, reverse=True))
        self.assertEqual(body["total"], 6)
        self.assertEqual(body["profile_totals"], {"researcher": 6})
        for key in ("id", "source", "started_at", "message_count", "preview", "archived", "pinned"):
            self.assertIn(key, rows[0])

    def test_one_chat_works_in_parallel_with_the_bot_chat(self):
        listed = {row["title"]: row["id"] for row in self.chats()["sessions"]}
        ws = self.socket()
        active = self.rpc(ws, "session.active_list", {})["result"]["sessions"]
        working = [row for row in active if row["status"] == "working"]
        self.assertEqual([row["session_key"] for row in working], [listed["KV cache papers"]])
        self.assertEqual(working[0]["preview"], "Reading the 4-bit KV cache paper")

    def test_exclude_sources_leaves_the_routines_out(self):
        everything = self.chats(exclude_sources="")["sessions"]
        self.assertIn("cron", {row["source"] for row in everything})
        self.assertNotIn("cron", {row["source"] for row in self.chats()["sessions"]})

    def test_refuses_an_unknown_order_or_archived_as_hermes_does(self):
        status, body = self.call("GET", "/api/profiles/sessions?order=oldest")
        self.assertEqual((status, body["detail"]), (400, "order must be one of: created, recent"))
        status, body = self.call("GET", "/api/profiles/sessions?archived=maybe")
        self.assertEqual((status, body["detail"]), (400, "archived must be one of: exclude, only, include"))



class BotChatEdits(ChatsCase):
    """Archive and delete change the list, so they get a backend of their own."""
    flags = ("--bot-chats",)

    def test_archive_hides_a_chat_and_only_lists_it_among_the_archived(self):
        chat = next(row for row in self.chats()["sessions"] if row["title"] == "Citation check")
        ws = self.socket()
        answer = self.rpc(ws, "session.archive", {"session_id": chat["id"], "profile": "researcher"})["result"]
        self.assertEqual(answer, {"archived": True, "session_key": chat["id"]})
        self.assertNotIn(chat["id"], [row["id"] for row in self.chats()["sessions"]])
        self.assertIn(chat["id"], [row["id"] for row in self.chats(archived="only")["sessions"]])
        self.assertEqual(self.rpc(ws, "session.archive", {})["error"]["code"], 4006)
        self.assertEqual(self.rpc(ws, "session.archive", {"session_id": "nope"})["error"]["code"], 4001)

    def test_delete_refuses_a_live_chat_until_it_closes(self):
        rows = {row["title"]: row["id"] for row in self.chats()["sessions"]}
        ws = self.socket()
        refused = self.rpc(ws, "session.delete", {"session_id": rows["KV cache papers"], "profile": "researcher"})["error"]
        self.assertEqual((refused["code"], refused["message"]), (4023, "cannot delete an active session"))
        answer = self.rpc(ws, "session.delete", {"session_id": rows["Grant reading list"], "profile": "researcher"})["result"]
        self.assertEqual(answer, {"deleted": rows["Grant reading list"]})
        self.assertNotIn(rows["Grant reading list"], [row["id"] for row in self.chats()["sessions"]])
        self.assertEqual(self.rpc(ws, "session.delete", {"session_id": rows["Grant reading list"]})["error"]["code"], 4007)

    def test_a_new_chat_lists_once_it_has_a_message(self):
        ws = self.socket()
        created = self.rpc(ws, "session.create", {"profile": "writer"})["result"]
        self.assertNotIn(created["stored_session_id"], [row["id"] for row in self.chats("writer")["sessions"]])
        self.assertIn("Launch post draft", [row["title"] for row in self.chats("writer")["sessions"]])


class UnderTheSessionAuthority(ChatsCase):
    """Hermes Agent 0.23.3 and newer: the authority has no `session.title`, so the app renames a
    chat through its stored row, and a new chat's create carries `request_id`."""
    flags = ("--bot-chats", "--hermes-version", "0.23.4", "--session-authority")

    def test_renames_through_the_stored_row_not_session_title(self):
        chat = next(row for row in self.chats()["sessions"] if row["title"] is None)
        ws = self.socket()
        runtime = self.rpc(ws, "session.resume", {"session_id": chat["id"], "profile": "researcher"})["result"]["session_id"]
        refused = self.rpc(ws, "session.title", {"session_id": runtime, "title": "Nope"})["error"]
        self.assertEqual(refused["code"], -32601)
        status, snapshot = self.call("GET", f"/api/sessions/{chat['id']}/mutation-snapshot?profile=researcher")
        self.assertEqual(status, 200)
        status, answer = self.call("PATCH", f"/api/sessions/{chat['id']}", {
            "title": "Speculative decoding intro", "profile": "researcher", "request_id": "rename-1",
            "expected_revision": snapshot["runtime_revision"], "expected_generation": snapshot["runtime_generation"]})
        self.assertEqual((status, answer["title"]), (200, "Speculative decoding intro"))
        titles = {row["id"]: row["title"] for row in self.chats()["sessions"]}
        self.assertEqual(titles[chat["id"]], "Speculative decoding intro")

    def test_a_retried_create_gets_the_same_chat_back(self):
        ws = self.socket()
        first = self.rpc(ws, "session.create", {"profile": "researcher", "follow_profile_config": True,
                                                 "request_id": "new-chat-1"})["result"]
        again = self.rpc(ws, "session.create", {"profile": "researcher", "follow_profile_config": True,
                                                 "request_id": "new-chat-1"})["result"]
        self.assertEqual(again["stored_session_id"], first["stored_session_id"])
        other = self.rpc(ws, "session.create", {"profile": "researcher", "follow_profile_config": True,
                                                 "request_id": "new-chat-2"})["result"]
        self.assertNotEqual(other["stored_session_id"], first["stored_session_id"])


class OneChat(ChatsCase):
    def test_without_the_flag_research_buddy_has_only_its_bot_chat(self):
        self.assertEqual(self.chats()["sessions"], [])


class OlderHermes(ChatsCase):
    flags = ("--bot-chats", "--older-hermes-chats")

    def test_the_list_is_an_unrouted_path(self):
        status, body = self.call("GET", "/api/profiles/sessions?profile=researcher")
        self.assertEqual(status, 404)
        self.assertIn("No such API endpoint", body["detail"])


if __name__ == "__main__":
    import unittest
    unittest.main()
