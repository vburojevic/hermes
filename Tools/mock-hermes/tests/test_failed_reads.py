"""`POST /api/mock/fail-reads {count, unread}` refuses the next read marks with 503 on the
gateway, as a busy gateway does (docs/inbox.md §4), and with `unread: true` Mark as Unread too
(docs/errors.md §14.6 `inbox.sync`).

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_failed_reads.py
"""

import unittest

from test_sending import MockCase


class FailedReads(MockCase):
    def chat(self):
        status, body = self.call("GET", "/api/sessions?limit=1", port=self.gateway)
        self.assertEqual(status, 200)
        return body["data"][0]["id"]

    def mark(self, chat, unread):
        status, _ = self.call("PATCH", f"/api/sessions/{chat}", {"unread": unread}, port=self.gateway)
        return status

    def test_read_marks_only_by_default(self):
        chat = self.chat()
        self.call("POST", "/api/mock/fail-reads", {"count": 1})
        self.assertEqual(self.mark(chat, True), 200)
        self.assertEqual(self.mark(chat, False), 503)
        self.assertEqual(self.mark(chat, False), 200)

    def test_unread_refuses_mark_as_unread_too(self):
        chat = self.chat()
        self.call("POST", "/api/mock/fail-reads", {"count": 1, "unread": True})
        self.assertEqual(self.mark(chat, True), 503)
        self.assertEqual(self.mark(chat, True), 200)


if __name__ == "__main__":
    unittest.main()
