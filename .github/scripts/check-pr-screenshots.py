"""The PR Screenshots check (.github/workflows/pr-check.yml, CONTRIBUTING.md).

A pull request that changes what the app looks like shows it: at least two screenshots or videos in
its description (before and after), or "Non-visual change" ticked when the files changed but nothing
visible did. The description is read from PR_BODY and the changed files from stdin, one per line; it
is never passed through a shell.

    git diff --name-only HEAD^1 HEAD | PR_BODY="$body" python3 -I check-pr-screenshots.py
"""
import os
import re
import sys

# The app's views, its design, the push layer and extensions, and the share extension's sheet.
UI_PREFIXES = ("App/Views/", "App/Design/", "Push/", "Share/")
NON_VISUAL = re.compile(r"\[[xX]\] Non-visual change")
MARKDOWN_IMAGE = re.compile(r"!\[[^\]]*\]\([^)\s]+[^)]*\)")
HTML_MEDIA = re.compile(r"<(img|video)\b[^>]*>", re.IGNORECASE)
ATTACHMENT = re.compile(r"https://github\.com/user-attachments/assets/[0-9A-Za-z-]+")
HOME_PATH = re.compile(r"/Users/[^/\s]+")
COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
HEADING = re.compile(r"^#{1,6}\s+(.*)$", re.MULTILINE)


def ui_files(paths):
    return [p for p in paths if p.startswith(UI_PREFIXES) or ".xcassets/" in p]


def media_count(body):
    """Markdown images, <img> and <video> tags, and attachment links pasted on their own."""
    count = len(MARKDOWN_IMAGE.findall(body)) + len(HTML_MEDIA.findall(body))
    rest = HTML_MEDIA.sub(" ", MARKDOWN_IMAGE.sub(" ", body))
    return count + len(ATTACHMENT.findall(rest))


def sections(body):
    """{heading in lower case: its text} for each Markdown heading."""
    found = {}
    marks = list(HEADING.finditer(body))
    for i, mark in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(body)
        found[mark.group(1).strip().lower()] = body[mark.end():end]
    return found


def placeholders(body, non_visual):
    """The template's sections that still hold its <!-- --> hint."""
    left = []
    for heading, text in sections(body).items():
        summary = heading.startswith(("what changes", "summary"))
        screenshots = heading.startswith("screenshots") and not non_visual
        if (summary or screenshots) and COMMENT.search(text):
            left.append(heading)
    return left


def check(body, paths):
    """(passed, message)"""
    changed = ui_files(paths)
    if not changed:
        return True, "No files that change what the app looks like; no screenshots needed."
    body = (body or "").replace("\r\n", "\n")
    non_visual = bool(NON_VISUAL.search(body))
    problems = []
    if not non_visual and media_count(body) < 2:
        problems.append(
            "Add before and after screenshots or a screen recording to the Screenshots section "
            "(drag them into the description), at least two. If nothing visible changed, tick "
            "\"Non-visual change\" instead.")
    if HOME_PATH.search(body):
        problems.append(
            "The description names a path in a home folder (/Users/…). Drag the image into the "
            "description so GitHub hosts it, and leave local paths out.")
    for heading in placeholders(body, non_visual):
        problems.append(f"Replace the <!-- hint --> in \"{heading}\" with your own words.")
    shown = ", ".join(changed[:5]) + (f" and {len(changed) - 5} more" if len(changed) > 5 else "")
    if problems:
        return False, f"This pull request changes UI files ({shown}).\n" + "\n".join(f"- {p}" for p in problems)
    if non_visual:
        return True, f"UI files changed ({shown}); marked as a non-visual change."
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
