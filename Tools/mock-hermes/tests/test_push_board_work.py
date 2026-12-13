"""The push mock's Board work Live Activity and helper count (push.py, docs/notifications.md §1.2 and
§4.3, docs/helpers.md §5): `/app-push activity` takes a push-to-start token and a card's activity as
the plugin's 1.5.0 does, a card a Bot picks up push-starts once, its outcome ends it, and a chat's
helpers ride on its activity and hold its end. An older plugin it plays (`--push-version`) does none
of that.

Loads push.py directly, no server, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import importlib.util
import json
import os
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DEVICE = {"device_id": "dev-1", "token": "00", "topic": "co.example.hermes", "public_key": "pk"}
START = "ab" * 32
APP_ID = "6f1c2b9e-1d2a-4c3b-9e8f-0a1b2c3d4e5f"


def load():
    spec = importlib.util.spec_from_file_location("mock_push_board", os.path.join(os.path.dirname(HERE), "push.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class BoardWorkTests(unittest.TestCase):
    def setUp(self):
        self.push = load()
        self.push.notices = self.push._load_notices()
        self.sent = []
        kanban = types.SimpleNamespace(BOARDS={"launch": {"name": "Launch board", "project_id": "p_1"}},
                                       LOGS={}, latest_summary=lambda card: "")
        self.push.B.update({"MOCK_KANBAN": kanban, "bot_title": lambda profile: profile.title()})
        for target, value in ((self.push, "log"), (self.push, "relay"), (self.push.notices.crypto, "seal")):
            patcher = mock.patch.object(target, value)
            started = patcher.start()
            self.addCleanup(patcher.stop)
            if value == "relay":
                started.side_effect = lambda device, request: self.sent.append(request)
            if value == "seal":
                started.side_effect = lambda key, state: json.dumps(state)
        threads = mock.patch.object(self.push.threading, "Thread", side_effect=self.inline)
        threads.start()
        self.addCleanup(threads.stop)
        self.answer("register", DEVICE)

    @staticmethod
    def inline(target, args=(), daemon=None):
        return types.SimpleNamespace(start=lambda: target(*args))

    def answer(self, name, args):
        return json.loads(self.push.command(f"{name} {json.dumps(args)}"))

    def state(self, request):
        return json.loads(request["payload"]["aps"]["content-state"]["sealed"])

    def card(self, run=1):
        return {"id": "t_1", "title": "Rotate the staging keys", "assignee": "ada", "_board": "launch",
                "current_run_id": run, "started_at": 100}

    def test_activity_takes_a_start_token_and_refuses_a_bad_one(self):
        self.assertEqual(self.answer("activity", {"device_id": "dev-1", "start_token": START, "app_id": APP_ID}),
                         {"ok": True, "version": self.push.VERSION})
        self.assertEqual(self.push.STATE["start_tokens"]["dev-1"]["app_id"], APP_ID.upper())
        self.assertIn("start_token must be hex", self.answer("activity", {"device_id": "dev-1", "start_token": "zz"})["error"])
        self.assertIn("app_id", self.answer("activity", {"device_id": "dev-1", "start_token": START, "app_id": "x"})["error"])
        self.assertIn("card_id", self.answer("activity", {"device_id": "dev-1", "token": START, "card_id": "a b"})["error"])
        self.answer("activity", {"device_id": "dev-1", "start_token": ""})
        self.assertNotIn("dev-1", self.push.STATE["start_tokens"])

    def test_a_picked_up_card_starts_once_and_its_outcome_ends_it(self):
        self.answer("activity", {"device_id": "dev-1", "start_token": START, "app_id": APP_ID})
        self.push.card_notice("claimed", self.card(), {})
        self.push.card_notice("claimed", self.card(), {})  # the same run: no second start
        self.assertEqual(len(self.sent), 1)
        aps = self.sent[0]["payload"]["aps"]
        self.assertEqual(aps["event"], "start")
        self.assertEqual(aps["attributes"], {"gatewayID": APP_ID.upper(), "gatewayName": "", "sessionID": "",
                                             "chatTitle": "", "kind": "board", "cardID": "t_1", "projectID": "p_1"})
        self.assertEqual(aps["alert"]["title"], {"loc-key": "A Bot picked up a card"})
        state = self.state(self.sent[0])
        self.assertEqual((state["title"], state["board_name"], state["bot"]), ("Rotate the staging keys", "Launch board", "Ada"))

        # The app reports the activity the push started; the card's outcome reaches it.
        self.answer("activity", {"device_id": "dev-1", "token": "cd" * 32, "card_id": "t_1"})
        self.push.card_notice("blocked", self.card(), {"reason": "Which region first?", "kind": "needs_input"})
        needs = [r for r in self.sent if r["payload"]["aps"].get("event") == "update"][-1]
        self.assertEqual((self.state(needs)["phase"], self.state(needs)["question"]), ("needsYou", "Which region first?"))
        self.push.card_notice("completed", self.card(), {"summary": "Done"})
        end = [r for r in self.sent if r["payload"]["aps"].get("event") == "end"][-1]
        self.assertEqual((self.state(end)["phase"], self.state(end)["result"]), ("done", "moved to Done"))
        self.assertEqual(self.push.STATE["card_activities"]["dev-1"], {})

    def test_board_work_off_starts_nothing(self):
        self.answer("preferences", {"device_id": "dev-1", "preferences": {"board_work": False}})
        self.answer("activity", {"device_id": "dev-1", "start_token": START, "app_id": APP_ID})
        self.push.card_notice("claimed", self.card(), {})
        self.assertEqual(self.sent, [])

    def test_helpers_count_and_hold_the_chats_end(self):
        self.answer("activity", {"device_id": "dev-1", "token": "cd" * 32, "session_id": "s1"})
        self.push.activity("s1", {"phase": "working", "step": "Thinking", "title": "Chat"})
        self.push.helper_changed("s1", "h1", True)
        self.push.helper_changed("s1", "h2", True)
        self.assertEqual(self.state(self.sent[-1])["helpers"], 2)
        # The turn ended while helpers ran (backend's `finish` holds its end): the activity keeps working.
        self.push.STATE["held_end"]["s1"] = {"phase": "done", "result": "Checked both servers", "title": "Chat"}
        self.push.helper_changed("s1", "h1", False)
        self.assertEqual(self.state(self.sent[-1])["helpers"], 1)
        self.push.helper_changed("s1", "h2", False)
        end = self.sent[-1]
        self.assertEqual(end["payload"]["aps"]["event"], "end")
        self.assertEqual((self.state(end)["result"], self.state(end)["helpers"]), ("Checked both servers", 0))

    def test_an_older_plugin_has_no_board_work(self):
        self.push.VERSION = "1.4.11"
        self.answer("activity", {"device_id": "dev-1", "token": "cd" * 32, "session_id": "s1"})
        # 1.4.11 reads a start token's call as "the chat's activity ended".
        self.answer("activity", {"device_id": "dev-1", "start_token": START, "app_id": APP_ID})
        self.assertNotIn("dev-1", self.push.STATE["activities"])
        self.assertEqual(self.push.STATE["start_tokens"], {})
        self.push.card_notice("claimed", self.card(), {})
        self.assertEqual(self.sent, [])
        self.assertEqual(self.answer("status", {"device_id": "dev-1"})["version"], "1.4.11")


if __name__ == "__main__":
    unittest.main()
