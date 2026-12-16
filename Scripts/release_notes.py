#!/usr/bin/env python3
"""Release notes from commit subjects (docs/releasing.md §Public release).

    python3 -I Scripts/release_notes.py notes <version> <build> <tag> [<previous tag>]
        prints the GitHub release notes for the commits since <previous tag>
    python3 -I Scripts/release_notes.py changelog <version> <build> [<previous tag>]
        adds the same changes to CHANGELOG.md, as the newest build under the version's heading
    python3 -I Scripts/release_notes.py testflight <version> <build> [<previous tag>]
        prints TestFlight's What to Test for the public beta: plain text, under 4,000 characters

Subjects read "Area: what changed for the person" (AGENTS.md), so they are the notes. Areas
that don't change the app for the person using it (docs, tests, mocks, release tooling) are left
out, and so are commits that change no files or only the repository's agent setup (agent skills
and instructions), whatever their subject. A merge main took directly counts as a commit of its own,
by what it changed on main, when its subject names an area; other merges make no line, as their
commits are read on their own. The rest are grouped by area, each line listed once.
"""

import datetime
import re
import subprocess
import sys

SOURCE_REPO = "vburojevic/hermes"
RELEASES_REPO = "vburojevic/hermes-releases"
TESTFLIGHT = "https://testflight.apple.com/join/CVhbq8Ur"
WEBSITE = "https://hermesapp.dev"
# Areas whose commits aren't release notes.
SKIP_AREAS = {
    "AGENTS", "Build", "CI", "Changelog", "Contributing", "Debug", "Design", "Docs", "docs", "Mock",
    "Mocks", "README", "Release", "Repo", "Scripts", "Tests",
}
# Files that only set up the agents working in the repository. A commit that changes nothing else
# is left out whatever its subject says: "Skills" is also an app area.
AGENT_SETUP = (".claude/", ".agents/", "skills-lock.json", ".worktreeinclude", ".gitignore", "AGENTS.md",
               "CLAUDE.md")
SUBJECT = re.compile(r"([^:]{1,40}):\s*(.+)")
# A subject that reached main in the wrong words, corrected here instead of rewriting public
# history: one "<commit> <subject>" per line, the commit as a full or short hash. A commit on
# several lines gets a note for each, for one that landed several changes under one subject, and
# "<commit> -" gives a commit no note at all. A correction stands whatever files the commit changed.
CORRECTIONS = "Scripts/release-note-corrections.txt"
NO_NOTE = "-"


def corrections():
    """(commit prefix, subject) per line, in file order; the subject is None for a commit with no note."""
    try:
        with open(CORRECTIONS, encoding="utf-8") as file:
            lines = [line.strip() for line in file]
    except FileNotFoundError:
        return []
    fixed = []
    for line in lines:
        if not line or line.startswith("#"):
            continue
        sha, _, subject = line.partition(" ")
        subject = subject.strip()
        if not subject:
            raise SystemExit(f"{CORRECTIONS}: '{line}' needs a subject, or {NO_NOTE} for no note")
        fixed.append((sha, None if subject == NO_NOTE else subject))
    return fixed


def corrected(sha, fixed):
    """The corrected subjects for a commit, from every line whose hash it starts with (short or full);
    None when no line names it."""
    lines = [subject for prefix, subject in fixed if sha.startswith(prefix)]
    return [subject for subject in lines if subject is not None] if lines else None


def agent_setup_only(files):
    """True when every file is agent setup: a folder in AGENT_SETUP (ending in "/") or one of its files."""
    def setup(path):
        return any(path.startswith(entry) if entry.endswith("/") else path == entry for entry in AGENT_SETUP)
    return bool(files) and all(setup(path) for path in files)


def git(*args):
    return subprocess.run(["git", "-c", "core.quotePath=false", *args],
                          check=True, capture_output=True, text=True).stdout


def changes(previous_tag):
    """(area, text) for each commit since previous_tag (the whole history when there's none).

    A change that reached main as a merge commit carrying its subject (a merge whose branch was
    itself merged, say) has no other commit with that subject on main, so the merges main took
    directly (its first parents) count too, by the files they changed against main. Every other
    merge, and any merge in git's own words ("Merge main at …", "Merge pull request …"), only
    brings in commits that are read on their own; a correction still gives any of them a note."""
    rev = f"{previous_tag}..HEAD" if previous_tag else "HEAD"
    landed = set(git("rev-list", "--first-parent", "--merges", rev).split())
    log = git("log", "--reverse", "--diff-merges=first-parent", "--name-only", "--format=%x1e%H%x1f%P%x1f%s", rev)
    fixed = corrections()
    rows = []
    for entry in log.split("\x1e")[1:]:
        line, *files = [text for text in entry.splitlines() if text]
        sha, parents, subject = line.split("\x1f", 2)
        subjects = corrected(sha, fixed)
        merge = len(parents.split()) > 1
        if subjects is None and merge and (sha not in landed or subject.startswith("Merge ")):
            continue
        if subjects is None:
            # An empty commit names work kept elsewhere (the design project) or repeats the subject
            # of the commit below it; agent setup isn't the app, whatever the subject says.
            if not files or agent_setup_only(files):
                continue
            subjects = [subject]
        for subject in subjects:
            match = SUBJECT.match(subject)
            if not match:
                continue  # the first public commit ("Hermes 1.0 beta") and anything without an area
            area, text = match.groups()
            # A change landed twice (its own commit and a repeat on top) is one line.
            if area not in SKIP_AREAS and (area, text) not in rows:
                rows.append((area, text))
    return rows


def grouped(rows):
    order, by_area = [], {}
    for area, text in rows:
        if area not in by_area:
            order.append(area)
            by_area[area] = []
        by_area[area].append(text)
    return [f"- **{area}:** {text}" for area in order for text in by_area[area]]


def notes(version, build, tag, previous_tag):
    dmg = f"https://github.com/{RELEASES_REPO}/releases/download/{tag}/Hermes-{version}-{build}.dmg"
    lines = [
        f"Hermes {version} beta, build {build}. Hermes is in public beta: expect rough edges, and "
        f"please [report bugs](https://github.com/{SOURCE_REPO}/issues/new?template=bug_report.yml).",
        "",
        f"**Get it:** [TestFlight]({TESTFLIGHT}) for iPhone and iPad · [Mac DMG]({dmg}) "
        f"(installed copies update themselves) · [hermesapp.dev]({WEBSITE})",
        "",
        "## What's new",
        "",
    ]
    rows = changes(previous_tag)
    lines += grouped(rows) if rows else ["- Fixes and polish."]
    if previous_tag:
        lines += ["", f"**Every commit:** https://github.com/{SOURCE_REPO}/compare/{previous_tag}...{tag}"]
    return "\n".join(lines) + "\n"


# App Store Connect refuses What to Test with emoji, pictographic symbols (dingbats such as ✓),
# variation selectors or private-use characters. A few read as words; the rest are dropped.
SYMBOL_WORDS = {"✓": "a check mark", "✔": "a check mark", "✗": "a cross", "✘": "a cross", "★": "a star"}
REFUSED = [(0x2600, 0x27BF), (0x2B00, 0x2BFF), (0xE000, 0xF8FF), (0xFE00, 0xFE0F), (0x1F000, 0x1FAFF)]


def plain_for_testflight(text):
    for symbol, words in SYMBOL_WORDS.items():
        text = text.replace(symbol, words)
    return "".join(c for c in text if not any(low <= ord(c) <= high for low, high in REFUSED))


def testflight(version, build, previous_tag, limit=4000):
    """What to Test: TestFlight shows plain text, so no Markdown, and caps it at 4,000 characters."""
    head = (f"Hermes {version} beta, build {build}. It's a beta: expect rough edges. Send feedback with a "
            f"screenshot from TestFlight, or report bugs at github.com/{SOURCE_REPO}/issues. Leave keys "
            f"and addresses out of both.")
    rows = changes(previous_tag)
    lines = [plain_for_testflight(f"- {area}: {text}") for area, text in rows] or ["- Fixes and polish."]
    tail = f"Every change: github.com/{SOURCE_REPO}/releases"
    kept = []
    for i, line in enumerate(lines):
        rest = len(lines) - i
        more = f"- …and {rest} more" if rest > 1 else ""
        if len("\n".join([head, "", "What's new:", *kept, line, more, "", tail])) > limit:
            kept.append(f"- …and {rest} more")
            break
        kept.append(line)
    return "\n".join([head, "", "What's new:", *kept, "", tail]) + "\n"


def changelog(version, build, previous_tag, path="CHANGELOG.md"):
    """Insert this build's changes right under the version's heading (and its highlights)."""
    with open(path, encoding="utf-8") as file:
        text = file.read()
    heading = f"## {version} beta"
    if heading not in text:
        raise SystemExit(f"{path} has no '{heading}' section")
    if f"### Build {build}" in text:
        return  # a rerun adds nothing twice
    day = datetime.datetime.strptime(build[:6], "%y%m%d").strftime("%B %-d, %Y")
    rows = changes(previous_tag)
    body = "\n".join(grouped(rows) if rows else ["- Fixes and polish."])
    section = f"### Build {build} ({day})\n\n{body}\n\n"
    # Newest build first: before the previous build's section, or before the private beta's.
    start = text.index(heading)
    nxt = [i for i in (text.find("\n### Build ", start), text.find("\n### Private beta", start)) if i != -1]
    at = min(nxt) + 1 if nxt else len(text)
    with open(path, "w", encoding="utf-8") as file:
        file.write(text[:at] + section + text[at:])


if __name__ == "__main__":
    command, args = sys.argv[1], sys.argv[2:]
    if command == "notes":
        version, build, tag = args[:3]
        sys.stdout.write(notes(version, build, tag, args[3] if len(args) > 3 else ""))
    elif command == "testflight":
        version, build = args[:2]
        sys.stdout.write(testflight(version, build, args[2] if len(args) > 2 else ""))
    elif command == "changelog":
        version, build = args[:2]
        changelog(version, build, args[2] if len(args) > 2 else "")
    else:
        raise SystemExit(__doc__)
