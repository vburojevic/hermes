"""Roster sections (docs/bots-groups-skills.md §1.2a): with `--roster-sections` the Bots carry the
`sectionId` and `sectionName` Hermes Desktop stamps in their `hermes-bots` ui_meta
(apps/desktop/src/plugins/hermes-bots/user-sections.ts); without it no Bot has a section.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_roster_sections.py
"""

import re

from test_sending import MockCase, Socket, TOKEN


class RosterCase(MockCase):
    def profiles(self):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        rows = self.rpc(ws, "profiles.list", {"include_sessions": False})["result"]["profiles"]
        return {row["name"]: (row.get("ui_meta") or {}).get("hermes-bots", {}) for row in rows}


class Sectioned(RosterCase):
    flags = ("--roster-sections",)

    def test_bots_carry_desktops_section_beside_their_other_meta(self):
        meta = self.profiles()
        self.assertEqual({name: meta[name].get("sectionName") for name in ("default", "writer", "ops", "researcher")},
                         {"default": "Home", "writer": "Work", "ops": "Work", "researcher": "Research"})
        self.assertEqual(meta["writer"]["sectionId"], meta["ops"]["sectionId"])
        for name in ("default", "writer", "researcher"):
            self.assertRegex(meta[name]["sectionId"], re.compile(r"^sec-[a-z0-9]+-[a-z0-9]{5}$"))
        self.assertEqual(meta["researcher"]["title"], "Research Buddy")

    def test_scout_shows_with_no_section(self):
        scout = self.profiles()["scout"]
        self.assertNotIn("sectionId", scout)
        self.assertFalse(scout.get("hidden", False))


class Flat(RosterCase):
    def test_no_bot_has_a_section(self):
        meta = self.profiles()
        self.assertTrue(all("sectionId" not in m and "sectionName" not in m for m in meta.values()))
        self.assertTrue(meta["scout"]["hidden"])


if __name__ == "__main__":
    import unittest
    unittest.main()
