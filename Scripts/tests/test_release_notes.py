"""Release notes from commit subjects (Scripts/release_notes.py, docs/releasing.md §Public release):
which commits make a line, the corrections file, and a change listed once however often it landed.

Each test builds a throwaway git repository, so nothing reads this one. Standard library only:
    python3 -I -m unittest discover -s Scripts/tests
"""

import importlib.util
import os
import pathlib
import subprocess
import tempfile
import unittest
from unittest import mock

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "release_notes.py"
spec = importlib.util.spec_from_file_location("release_notes", SCRIPT)
release_notes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release_notes)


class ReleaseNotesTests(unittest.TestCase):
    def setUp(self):
        self.repo = tempfile.TemporaryDirectory()
        self.addCleanup(self.repo.cleanup)
        # Git reads nothing of the machine's own setup (signing, hooks, templates).
        env = mock.patch.dict(os.environ, {
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "", "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "",
        })
        env.start()
        self.addCleanup(env.stop)
        cwd = os.getcwd()
        os.chdir(self.repo.name)
        self.addCleanup(os.chdir, cwd)
        self.git("init", "-q", "-b", "main")
        self.commit("Hermes 1.0 beta", {"README.md": "Hermes"})
        self.git("tag", "start")

    def git(self, *args):
        return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, subject, files=None):
        """Commits files (path: text) under subject, or an empty commit; returns its full hash."""
        for path, text in (files or {}).items():
            pathlib.Path(path).parent.mkdir(parents=True, exist_ok=True)
            pathlib.Path(path).write_text(text, encoding="utf-8")
            self.git("add", path)
        self.git("commit", "-q", "--allow-empty", "-m", subject)
        return self.git("rev-parse", "HEAD")

    def correct(self, *lines):
        path = pathlib.Path(release_notes.CORRECTIONS)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("# corrections\n\n" + "".join(f"{line}\n" for line in lines), encoding="utf-8")

    def test_an_empty_commit_makes_no_line(self):
        self.commit("Chat: replies stream in", {"App/Chat.swift": "1"})
        self.commit("Design: the chat screen, in design commit abc1234")
        self.commit("Bots: the roster folds")
        self.assertEqual(release_notes.changes("start"), [("Chat", "replies stream in")])

    def test_a_change_repeated_by_an_empty_commit_is_listed_once(self):
        subject = "Connecting: chats, Bots, group chats and slash commands work fully on Hermes Agent 1.0"
        self.commit(subject, {"App/Connect.swift": "1"})
        self.commit(subject)
        self.assertEqual(release_notes.changes("start"),
                         [("Connecting", "chats, Bots, group chats and slash commands work fully on Hermes Agent 1.0")])

    def test_the_same_line_twice_is_listed_once_where_it_first_appeared(self):
        self.commit("Chat: replies stream in", {"App/Chat.swift": "1"})
        self.commit("Talk: calls end on goodbye", {"App/Talk.swift": "1"})
        self.commit("Chat: replies stream in", {"App/Chat.swift": "2"})
        self.commit("Chat: replies stream in faster", {"App/Chat.swift": "3"})
        self.assertEqual(release_notes.changes("start"), [
            ("Chat", "replies stream in"), ("Talk", "calls end on goodbye"), ("Chat", "replies stream in faster"),
        ])
        self.assertEqual(release_notes.grouped(release_notes.changes("start")), [
            "- **Chat:** replies stream in", "- **Chat:** replies stream in faster", "- **Talk:** calls end on goodbye",
        ])

    def test_agent_setup_only_commits_make_no_line_and_real_changes_do(self):
        self.commit("Skills: agents read the charter first", {".claude/skills/a/SKILL.md": "1", "AGENTS.md": "1"})
        self.commit("Skills: see skills that are off", {"App/Skills.swift": "1", "AGENTS.md": "2"})
        self.assertEqual(release_notes.changes("start"), [("Skills", "see skills that are off")])
        self.assertTrue(release_notes.agent_setup_only([".claude/settings.json", "CLAUDE.md"]))
        self.assertFalse(release_notes.agent_setup_only([".claude/settings.json", "App/Skills.swift"]))
        self.assertFalse(release_notes.agent_setup_only(["AGENTS.md.bak"]))

    def test_skipped_areas_make_no_line(self):
        self.commit("Docs: the chat spec", {"docs/chat.md": "1"})
        self.commit("Tests: the chat reducer", {"Tests/Chat.swift": "1"})
        self.assertEqual(release_notes.changes("start"), [])

    def test_a_correction_can_name_several_changes(self):
        sha = self.commit("Chat: misc", {"App/Chat.swift": "1"})
        self.correct(f"{sha[:7]} Chat: replies stream in", f"{sha[:7]} Talk: calls end on goodbye")
        self.assertEqual(release_notes.changes("start"), [("Chat", "replies stream in"), ("Talk", "calls end on goodbye")])

    def test_a_correction_under_a_short_and_a_full_hash_keeps_both_lines(self):
        sha = self.commit("Chat: misc", {"App/Chat.swift": "1"})
        self.correct(f"{sha[:7]} Chat: replies stream in", f"{sha} Talk: calls end on goodbye")
        self.assertEqual(release_notes.changes("start"), [("Chat", "replies stream in"), ("Talk", "calls end on goodbye")])

    def test_a_dash_correction_leaves_a_commit_out(self):
        sha = self.commit("Chat: replies stream in", {"App/Chat.swift": "1"})
        self.commit("Talk: calls end on goodbye", {"App/Talk.swift": "1"})
        self.correct(f"{sha[:9]} -")
        self.assertEqual(release_notes.changes("start"), [("Talk", "calls end on goodbye")])

    def test_a_correction_gives_an_empty_commit_its_line(self):
        sha = self.commit("Chat: replies stream in")
        self.correct(f"{sha[:7]} Chat: replies stream in as they arrive")
        self.assertEqual(release_notes.changes("start"), [("Chat", "replies stream in as they arrive")])

    def test_a_correction_without_a_subject_is_refused(self):
        sha = self.commit("Chat: replies stream in", {"App/Chat.swift": "1"})
        self.correct(sha[:7])
        with self.assertRaises(SystemExit):
            release_notes.changes("start")


if __name__ == "__main__":
    unittest.main()
