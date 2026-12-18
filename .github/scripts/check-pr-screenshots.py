"""The PR Screenshots check (.github/workflows/pr-check.yml, CONTRIBUTING.md).

A pull request that changes what the app looks like shows it in its description:
- Real before and after screenshots (or new-screen screenshots / a recording) hosted on GitHub in
  every row of the Screenshots table.
- No placeholder upload markers (such as "Awaiting upload" or "Pending upload") anywhere in the
  description, even when only non-view files changed user-facing copy.
- When "Non-visual change" is ticked on a PR that touches UI paths, the Screenshots table must be
  deleted and an explanation of why nothing visible changed must appear inline or in Review notes.

The description is read from PR_BODY and the changed files from stdin, one per line; it is never
passed through a shell.

    git diff --name-only HEAD^1 HEAD | PR_BODY="$body" python3 -I check-pr-screenshots.py
"""
import os
import re
import sys

# The app's views, its design, resources, entry point, push layer and extensions, and share sheet.
UI_PREFIXES = ("App/Views/", "App/Design/", "App/Resources/", "Push/", "Share/")
UI_EXACT = {"App/HermesApp.swift"}
UI_SUFFIXES = (".strings", ".xcstrings", ".storyboard", ".xib")

NON_VISUAL = re.compile(r"\[[xX]\]\s*Non-visual change(?:\s*\([^)]*\))?(?P<reason>.*)")
MARKDOWN_IMAGE = re.compile(r"!\[[^\]]*\]\([^)\s]+[^)]*\)")
HTML_MEDIA = re.compile(r"<(img|video)\b[^>]*>", re.IGNORECASE)
ATTACHMENT = re.compile(r"https://github\.com/user-attachments/assets/[0-9A-Za-z-]+")
VIDEO_LINK = re.compile(
    r"<video\b|https://github\.com/user-attachments/assets/[0-9A-Za-z-]+|\.(?:mp4|mov|webm)\b",
    re.IGNORECASE,
)
HOME_PATH = re.compile(r"/Users/[^/\s]+")
COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
HEADING = re.compile(r"^#{1,6}\s+(.*)$", re.MULTILINE)
PENDING_UPLOAD = re.compile(
    r"(?:^|[^A-Za-z0-9])(?:awaiting|pending)\b[^\n|]*\bupload(?:[^A-Za-z0-9]|$)|"
    r"(?:^|[^A-Za-z0-9])upload\s+(?:pending|tbd|todo)(?:[^A-Za-z0-9]|$)",
    re.IGNORECASE,
)
SECTION_TODO = re.compile(r"\b(?:todo|tbd)\b", re.IGNORECASE)
TABLE_SEP_CELL = re.compile(r"^:?-{3,}:?$")


def ui_files(paths):
    return [
        p
        for p in paths
        if p.startswith(UI_PREFIXES)
        or p in UI_EXACT
        or ".xcassets/" in p
        or p.endswith(UI_SUFFIXES)
    ]


def media_count(text):
    """Markdown images, <img> and <video> tags, and bare GitHub attachment links."""
    count = len(MARKDOWN_IMAGE.findall(text)) + len(HTML_MEDIA.findall(text))
    rest = HTML_MEDIA.sub(" ", MARKDOWN_IMAGE.sub(" ", text))
    return count + len(ATTACHMENT.findall(rest))


def has_video(text):
    """True when the Screenshots section embeds a <video> tag or a direct video/asset recording."""
    if re.search(r"<video\b", text, re.IGNORECASE):
        return True
    if re.search(r"\.(?:mp4|mov|webm)\b", text, re.IGNORECASE):
        return True
    # GitHub renders bare user-attachments/assets/<uuid> links on their own line as video players.
    stripped = HTML_MEDIA.sub(" ", MARKDOWN_IMAGE.sub(" ", text))
    return any(ATTACHMENT.fullmatch(line.strip()) for line in stripped.splitlines() if line.strip())


def sections(body):
    """{heading in lower case: its text} for each Markdown heading."""
    found = {}
    marks = list(HEADING.finditer(body))
    for i, mark in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(body)
        found[mark.group(1).strip().lower()] = body[mark.end():end]
    return found


def screenshot_section(found):
    for heading, text in found.items():
        if heading.startswith("screenshots"):
            return heading, text
    return None, ""


def review_notes_text(found):
    for heading, text in found.items():
        if heading.startswith("review notes"):
            cleaned = COMMENT.sub("", text).strip()
            return cleaned
    return ""


def placeholders(found, non_visual):
    """The template's sections that still hold its <!-- --> hint."""
    left = []
    for heading, text in found.items():
        summary = heading.startswith(("what changes", "summary"))
        screenshots = heading.startswith("screenshots") and not non_visual
        if (summary or screenshots) and COMMENT.search(text):
            left.append(heading)
    return left


def parse_table_rows(text):
    """Return list of (headers, data_rows) for Markdown tables inside `text`."""
    tables = []
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i].strip()
        if line.startswith("|") and i + 1 < len(lines):
            sep = lines[i + 1].strip()
            if sep.startswith("|"):
                sep_cells = [c.strip() for c in sep.strip("|").split("|")]
                if sep_cells and all(TABLE_SEP_CELL.match(c) for c in sep_cells):
                    headers = [c.strip().lower() for c in line.strip("|").split("|")]
                    rows = []
                    i += 2
                    while i < len(lines) and lines[i].strip().startswith("|"):
                        cells = [c.strip() for c in lines[i].strip().strip("|").split("|")]
                        rows.append(cells)
                        i += 1
                    tables.append((headers, rows))
                    continue
        i += 1
    return tables


def check_screenshot_tables(section_text):
    """Validate that every data row in a Screenshots table actually carries real media."""
    problems = []
    tables = parse_table_rows(section_text)
    if not tables:
        return problems, False
    for headers, rows in tables:
        if not rows:
            problems.append("The Screenshots table has no rows with images.")
            continue
        before_idx = next((idx for idx, h in enumerate(headers) if "before" in h), None)
        after_idx = next((idx for idx, h in enumerate(headers) if "after" in h), None)
        if before_idx is not None and after_idx is not None:
            for r_idx, cells in enumerate(rows, start=1):
                surface = cells[0] if cells else f"row {r_idx}"
                b_cell = cells[before_idx] if before_idx < len(cells) else ""
                a_cell = cells[after_idx] if after_idx < len(cells) else ""
                if media_count(b_cell) == 0:
                    problems.append(
                        f"Screenshots row \"{surface}\" is missing a Before image or recording."
                    )
                if media_count(a_cell) == 0:
                    problems.append(
                        f"Screenshots row \"{surface}\" is missing an After image or recording."
                    )
        else:
            # New-screen or single-column showcase table (e.g. | Surface | Screenshot |).
            for r_idx, cells in enumerate(rows, start=1):
                surface = cells[0] if cells else f"row {r_idx}"
                media_cells = cells[1:] if len(cells) > 1 else cells
                if not any(media_count(c) > 0 for c in media_cells):
                    problems.append(
                        f"Screenshots row \"{surface}\" is missing a screenshot or recording."
                    )
    return problems, True


def check(body, paths):
    """(passed, message)"""
    body = (body or "").replace("\r\n", "\n")
    found = sections(body)
    _, shots_text = screenshot_section(found)
    changed = ui_files(paths)
    non_visual_match = NON_VISUAL.search(body)
    non_visual = bool(non_visual_match)

    problems = []

    # Catch leftover local paths or pending upload placeholders on ANY PR, even non-view copy PRs.
    if HOME_PATH.search(body):
        problems.append(
            "The description names a path in a home folder (/Users/…). Upload the image to "
            "GitHub so GitHub hosts it, and leave local paths out."
        )
    table_lines = "\n".join(line for line in body.splitlines() if line.lstrip().startswith("|"))
    shots_cleaned = COMMENT.sub("", shots_text) if shots_text else ""
    if (
        (shots_cleaned and (PENDING_UPLOAD.search(shots_cleaned) or SECTION_TODO.search(shots_cleaned)))
        or (table_lines and PENDING_UPLOAD.search(table_lines))
    ):
        problems.append(
            "The description still contains an unuploaded screenshot placeholder "
            "(for example \"Awaiting upload\" or \"Pending upload\"). Upload real screenshots "
            "hosted on GitHub before this PR can pass."
        )

    # Even if no UI_PREFIXES paths changed (e.g. user-facing copy in HermesKit), if the PR includes
    # a Screenshots table without ticking Non-visual change, validate that its rows contain media.
    has_table = bool(shots_text and parse_table_rows(shots_text))
    if shots_text and not non_visual:
        table_problems, _ = check_screenshot_tables(shots_text)
        problems.extend(table_problems)

    if not changed:
        if problems:
            return False, "Screenshots check failed:\n" + "\n".join(f"- {p}" for p in problems)
        return True, "No files that change what the app looks like; no screenshots needed."

    for heading in placeholders(found, non_visual):
        problems.append(f"Replace the <!-- hint --> in \"{heading}\" with your own words.")

    if non_visual:
        if has_table:
            problems.append(
                "Delete the Screenshots table when ticking \"Non-visual change\"."
            )
        inline_reason = (non_visual_match.group("reason") or "").strip(" -—:()[]")
        notes = review_notes_text(found)
        if not inline_reason and not notes:
            problems.append(
                "When ticking \"Non-visual change\" on a PR that touches UI files, explain why "
                "nothing visible changed (in Review notes or on the Non-visual change line)."
            )
    else:
        shot_media = media_count(shots_text) if shots_text else media_count(body)
        if not has_video(shots_text or body) and shot_media < 2:
            problems.append(
                "Add before and after screenshots (or new-screen screenshots / a recording) to the "
                "Screenshots section hosted on GitHub, at least two images. If nothing visible "
                "changed, delete the table, tick \"Non-visual change\", and state why in Review notes."
            )

    shown = ", ".join(changed[:5]) + (f" and {len(changed) - 5} more" if len(changed) > 5 else "")
    if problems:
        return False, f"This pull request changes UI files ({shown}).\n" + "\n".join(
            f"- {p}" for p in problems
        )
    if non_visual:
        return True, f"UI files changed ({shown}); marked as a justified non-visual change."
    return True, f"UI files changed ({shown}); the description shows them."


def main():
    paths = [line.strip() for line in sys.stdin if line.strip()]
    passed, message = check(os.environ.get("PR_BODY", ""), paths)
    print(message)
    if not passed:
        print("::error title=PR Screenshots::" + message.replace("\n", "%0A"))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
