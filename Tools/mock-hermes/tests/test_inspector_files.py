"""`GET /api/fs/list` for the Inspector's Files and File tabs (docs/inspector.md): the project's
folders, the folders above it (each holding only the way down, so a file a reply names opens with
its folders expanded) and the refusal for anything else.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_inspector_files.py
"""

import unittest
import urllib.parse

from test_sending import MockCase

HOME = "/Users/studio"
ROOT = f"{HOME}/Code/hermes-site"
REFUSED = {"entries": [], "error": "Not a folder Hermes can read."}


class InspectorFiles(MockCase):
    def listing(self, path):
        status, body = self.call("GET", "/api/fs/list?" + urllib.parse.urlencode({"path": path, "profile": "default"}))
        self.assertEqual(status, 200)
        return body

    def test_folders_above_the_project_hold_the_way_down(self):
        for path, child in [("/", "/Users"), ("/Users", HOME), ("/Users/", HOME), (f"{HOME}/Code", ROOT),
                            ("~/Code", ROOT), (f"{HOME}/Code/", ROOT)]:
            with self.subTest(path=path):
                name = child.rsplit("/", 1)[-1]
                self.assertEqual(self.listing(path), {"entries": [{"name": name, "path": child, "isDirectory": True}]})

    def test_the_home_still_lists_code(self):
        names = [entry["name"] for entry in self.listing(HOME)["entries"]]
        self.assertIn("Code", names)

    def test_other_folders_are_refused(self):
        for path in ["", "/etc", "/Users/other", f"{HOME}/Documents", f"{HOME}/Code/other-site",
                     f"{HOME}/Code/hermes-site-old", "/Use", "~/Documents"]:
            with self.subTest(path=path):
                self.assertEqual(self.listing(path), REFUSED)

    def test_the_project_lists_as_before(self):
        entries = self.listing(ROOT)["entries"]
        self.assertTrue(entries)
        self.assertTrue(all(entry["path"] == f"{ROOT}/{entry['name']}" for entry in entries))
        folders = [entry["name"] for entry in entries if entry["isDirectory"]]
        self.assertIn("out", folders)
        self.assertIn("src", folders)
        self.assertNotIn("config.yaml", [entry["name"] for entry in entries])   # sensitive files stay out
        out = {entry["name"]: entry for entry in self.listing(f"{ROOT}/out")["entries"]}
        self.assertEqual(out["brief.pdf"], {"name": "brief.pdf", "path": f"{ROOT}/out/brief.pdf", "isDirectory": False})


if __name__ == "__main__":
    unittest.main()
