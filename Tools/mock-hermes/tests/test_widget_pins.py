""""widget revise" as the mock plays it (widgets.py, docs/widgets.md §4.1 and §13): the chat's
newest chart one revision on, so a pin of it says Updated; nothing else in the chat moves.

Loads widgets.py directly, no server, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import importlib.util
import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load():
    spec = importlib.util.spec_from_file_location("mock_widget_pins", os.path.join(os.path.dirname(HERE), "widgets.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Revise(unittest.TestCase):
    def setUp(self):
        self.widgets = load()

    def created(self, steps):
        return [json.loads(step[2])["payload"] for step in steps if step[0] == "tool" and step[1].get("op") == "create"]

    def test_revises_the_chats_newest_chart(self):
        first = self.created(self.widgets.script("widget chart-2 agenda-1", session="s1"))
        chart = next(p for p in first if p["type"] == "chart")
        agenda = next(p for p in first if p["type"] == "agenda")
        steps = self.widgets.script("widget revise", session="s1")
        tool = next(step for step in steps if step[0] == "tool")
        self.assertEqual(tool[1]["op"], "update")
        self.assertEqual(tool[1]["id"], chart["id"])
        outcome = json.loads(tool[2])
        self.assertEqual(outcome["rev"], 2)
        self.assertEqual(self.widgets.WIDGETS[chart["id"]]["revisions"][-1]["rev"], 2)
        self.assertEqual(self.widgets.WIDGETS[agenda["id"]]["revisions"][-1]["rev"], 1)
        # The reply names no widget, so the card stays where it was pinned.
        self.assertNotIn("::widget", steps[-1][1])

    def test_another_chats_chart_is_left_alone(self):
        self.widgets.script("widget chart-2", session="other")
        steps = self.widgets.script("widget revise", session="s1")
        self.assertEqual(steps, [("text", "There's no chart in this chat to update yet.")])


if __name__ == "__main__":
    unittest.main()
