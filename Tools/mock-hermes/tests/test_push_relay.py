"""The push mock's relay health (push.py, docs/errors.md §13.1 `push.relay` and `push.malformed`):
`register` and `status` answer it as the plugin does, `missing` leaves the fields out, `malformed`
answers a line that isn't JSON, and anything else is refused.

Loads push.py directly, no server, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import importlib.util
import json
import os
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DEVICE = {"device_id": "dev-1", "token": "00", "topic": "co.example.hermes", "public_key": "pk"}


def load():
    spec = importlib.util.spec_from_file_location("mock_push_relay", os.path.join(os.path.dirname(HERE), "push.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class RelayHealthTests(unittest.TestCase):
    def setUp(self):
        self.push = load()
        patcher = mock.patch.object(self.push, "log")
        patcher.start()
        self.addCleanup(patcher.stop)

    def answer(self, name, args):
        return json.loads(self.push.command(f"{name} {json.dumps(args)}"))

    def test_ok_by_default(self):
        self.assertEqual(self.answer("register", DEVICE)["relay"], "ok")
        status = self.answer("status", {"device_id": "dev-1"})
        self.assertIn("relay_error", status)
        self.assertIsNone(status["relay_error"])

    def test_missing_leaves_both_fields_out(self):
        self.push.set_relay_health("missing")
        self.assertNotIn("relay", self.answer("register", DEVICE))
        self.assertNotIn("relay_error", self.answer("status", {"device_id": "dev-1"}))

    def test_failing_words_reach_both_answers(self):
        self.assertEqual(self.push.set_relay_health("error:  relay HTTP 503 "), "error: relay HTTP 503")
        self.assertEqual(self.answer("register", DEVICE)["relay"], "error: relay HTTP 503")
        self.assertEqual(self.answer("status", {"device_id": "dev-1"})["relay_error"], "relay HTTP 503")

    def test_malformed_answers_a_line_that_isnt_json(self):
        self.push.set_relay_health("malformed")
        output = self.push.command(f"register {json.dumps(DEVICE)}")
        self.assertFalse(any(line.startswith("{") for line in output.splitlines()))
        self.push.set_relay_health("ok")
        self.assertTrue(self.answer("status", {"device_id": "dev-1"})["ok"])

    def test_unknown_values_are_refused_and_change_nothing(self):
        for value in ("broken", "error:", "error:   ", None, 3):
            with self.assertRaises(ValueError):
                self.push.set_relay_health(value)
        self.assertEqual(self.push.RELAY["health"], "ok")


if __name__ == "__main__":
    unittest.main()
