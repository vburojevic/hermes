"""Files Hermes sends in a reply (docs/chat.md §2, docs/inspector.md §2.8 and §2.9), for the
combined mock, on top of inspector.py's project ("hermes-site").

- The files, in the project's `out/` folder, listed by `/api/fs/list` and read by
  `/api/fs/download` with their real types: a picture drawn here (`chart.png`), the mock's short
  clip (`walkthrough.mp4`), a one-page PDF (`brief.pdf`), a Word document (`launch-plan.docx`),
  an OpenDocument text (`notes.odt`, which Quick Look doesn't draw) and an 18 MB PDF
  (`scan.pdf`, over read-data-url's limit). All of them are made here, stdlib only.
- `POST /api/files/ticket {route: download|stream, path, profile?, session_id?}` -> `{"ticket"}`
  with `Cache-Control: no-store`, as Hermes mints one (hermes_cli/web_routers/files.py). A
  download ticket admits three requests of `/api/fs/download` with exactly that query (plus
  `ticket`) within 60 s, with no session token; a stream ticket admits `/api/files/stream` for an
  hour. Any other route is FastAPI's 422; a missing file is 404 `File not found` and a private
  one 403, as download answers.
- `GET /api/fs/read-data-url?path=&profile=` -> `{"dataUrl": "data:<type>;base64,…"}`; 413 `File
  too large` over 16 MB (`WEBAPP_ATTACHMENT_MAX_BYTES`), and download's 400, 403 and 404.

Scripted chat turn (on top of chats.py and inspector.py) by message content:
  "attachments" -> a reply whose `MEDIA:` lines send each of those files, with a fenced code
                   block that shows a `MEDIA:` line as written (it stays code, never a file)
  "the chart"   -> a reply that ends with the picture alone, so the chat list and notifications
                   show a sent file as the reply's last line
  "preview /<path>" -> opens that gateway file in the Preview (`preview.open`), as inspector.py's
                   "preview http://…" opens a page
"""

import base64
import io
import pathlib
import secrets
import threading
import time
import zipfile

B = None   # backend.py's globals
C = None   # chats.py
I = None   # inspector.py

LOCK = threading.RLock()

DATA_URL_MAX_BYTES = 16 * 1024 * 1024
DOWNLOAD_TTL = 60
DOWNLOAD_USES = 3
STREAM_TTL = 60 * 60
ROUTES = {"download": "/api/fs/download", "stream": "/api/files/stream"}
TICKETS = {}   # ticket -> {"scope": (route path, sorted query), "expires": monotonic, "uses": int | None}

TYPES = {
    "png": "image/png",
    "mp4": "video/mp4",
    "pdf": "application/pdf",
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "odt": "application/vnd.oasis.opendocument.text",
}


def install(backend_globals, chats_module, inspector_module):
    global B, C, I
    B, C, I = backend_globals, chats_module, inspector_module
    for key in FILES:
        I.MEDIA[key] = FILES[key]   # listed beside the project's other media; read through `download` below
    raw = B["RAW_ROUTES"]
    download = raw[("GET", "/api/fs/download")]
    raw[("GET", "/api/fs/download")] = lambda query: fs_download(query, download)
    B["HTTP_ROUTES"][("POST", "/api/files/ticket")] = files_ticket
    B["HTTP_ROUTES"][("GET", "/api/fs/read-data-url")] = read_data_url
    B["FILE_TICKET"] = redeem
    original = C.run_chat_turn

    def run_chat_turn(sid, text):
        lower = text.lower()
        if "attachments" in lower:
            return run_attachments_turn(sid, text, attachments_answer())
        if "the chart" in lower:
            return run_attachments_turn(sid, text, chart_answer())
        if lower.startswith("preview /"):
            return I.run_open_turn(sid, text)
        return original(sid, text)

    C.run_chat_turn = run_chat_turn


# ---------------------------------------------------------------- the files


def chart_png():
    return I.png(800, 500, (36, 52, 92), (18, 24, 44),
                 [(0.08, 0.62, 0.10, 0.28), (0.24, 0.46, 0.10, 0.44), (0.40, 0.30, 0.10, 0.60),
                  (0.56, 0.38, 0.10, 0.52), (0.72, 0.18, 0.10, 0.72), (0.08, 0.08, 0.50, 0.08)])


def clip():
    return (pathlib.Path(__file__).parent / "media" / "sample-clip.mp4").read_bytes()


def pdf(lines, pad=0):
    """A one-page PDF with `lines` of Helvetica, its cross-reference table counted here. `pad`
    bytes of a comment stream make a big file without another page."""
    text = "BT /F1 18 Tf 72 720 Td 24 TL " + " ".join(f"({line}) '" for line in lines) + " ET"
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R "
        b"/Resources << /Font << /F1 5 0 R >> >> >>",
        b"<< /Length %d >>\nstream\n%s\nendstream" % (len(text), text.encode()),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    if pad:
        objects.append(b"<< /Length %d >>\nstream\n%s\nendstream" % (pad, b"%" * pad))
    out = io.BytesIO()
    out.write(b"%PDF-1.4\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(out.tell())
        out.write(b"%d 0 obj\n%s\nendobj\n" % (number, body))
    xref = out.tell()
    out.write(b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1))
    for offset in offsets:
        out.write(b"%010d 00000 n \n" % offset)
    out.write(b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref))
    return out.getvalue()


def docx(paragraphs):
    """The smallest Word document Word and Quick Look open: the package's types, its one
    relationship and the body."""
    body = "".join(f"<w:p><w:r><w:t>{text}</w:t></w:r></w:p>" for text in paragraphs)
    files = {
        "[Content_Types].xml":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/word/document.xml" '
            'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
            '</Types>',
        "_rels/.rels":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" '
            'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
            'Target="word/document.xml"/></Relationships>',
        "word/document.xml":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            f'<w:body>{body}</w:body></w:document>',
    }
    return zipped(files)


def odt(paragraphs):
    """An OpenDocument text: its `mimetype` first and stored, as the format asks."""
    body = "".join(f"<text:p>{text}</text:p>" for text in paragraphs)
    files = {
        "mimetype": TYPES["odt"],
        "META-INF/manifest.xml":
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">'
            f'<manifest:file-entry manifest:full-path="/" manifest:media-type="{TYPES["odt"]}"/>'
            '<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>'
            '</manifest:manifest>',
        "content.xml":
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
            'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2">'
            f'<office:body><office:text>{body}</office:text></office:body></office:document-content>',
    }
    return zipped(files)


def zipped(files):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as archive:
        for name, text in files.items():
            # A fixed date, so the same document has the same bytes every run.
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED if name == "mimetype" else zipfile.ZIP_DEFLATED
            archive.writestr(info, text)
    return out.getvalue()


FILES = {
    "out/chart.png": chart_png,
    "out/walkthrough.mp4": clip,
    "out/brief.pdf": lambda: pdf(["Hermes Site: beta brief", "", "Who it's for, what ships first,",
                                  "and how we measure it."]),
    "out/launch-plan.docx": lambda: docx(["Launch plan", "Week 1: invite the first hundred people.",
                                          "Week 2: open the waitlist."]),
    "out/notes.odt": lambda: odt(["Meeting notes", "The beta page goes live on Monday."]),
    "out/scan.pdf": lambda: pdf(["A scanned contract"], pad=18 * 1024 * 1024),
}

def file_bytes(key):
    return I.media_bytes(key)   # made once, and shared with `/api/files/stream` (audio.py)


def type_of(key):
    return TYPES.get(key.rsplit(".", 1)[-1].lower(), "application/octet-stream")


# ---------------------------------------------------------------- routes


def q(query, name):
    return (query.get(name) or [""])[0]


def refusal(path):
    """Download's refusals (inspector.py), as (status, detail); None when the path can be read."""
    if not path:
        return 400, "Path is required"
    if I.sensitive(path):
        return 403, "Access to sensitive files is not allowed"
    key = I.rel(path)
    if key is None and (path.startswith("/") or path.startswith("~")):
        return 403, "Path is outside the managed read boundary"
    return None


def fs_download(query, original):
    key = I.rel(q(query, "path"))
    if key in FILES and refusal(q(query, "path")) is None:
        return 200, type_of(key), file_bytes(key)
    return original(query)


def read_data_url(query, body):
    path = q(query, "path")
    refused = refusal(path)
    if refused:
        return refused[0], {"detail": refused[1]}
    status, content_type, data = B["RAW_ROUTES"][("GET", "/api/fs/download")](query)
    if status != 200:
        return status, {"detail": "File not found"}
    if len(data) > DATA_URL_MAX_BYTES:
        return 413, {"detail": "File too large"}
    return 200, {"dataUrl": f"data:{content_type};base64,{base64.b64encode(data).decode('ascii')}"}


def files_ticket(query, body):
    body = body if isinstance(body, dict) else {}
    route, path = body.get("route"), body.get("path")
    if route not in ROUTES or not isinstance(path, str):
        # FastAPI's validation answer for a body that doesn't fit FileTicketRequest.
        field = "route" if route not in ROUTES else "path"
        return 422, {"detail": [{"type": "literal_error" if field == "route" else "string_type",
                                 "loc": ["body", field], "msg": "Input should be 'download' or 'stream'"
                                 if field == "route" else "Input should be a valid string", "input": body.get(field)}]}
    refused = refusal(path)
    if refused:
        return refused[0], {"detail": refused[1]}
    status, _type, _data = B["RAW_ROUTES"][("GET", "/api/fs/download")]({"path": [path]})
    if status != 200:
        return 404, {"detail": "File not found"}
    fields = {"path": path, "profile": body.get("profile"), "session_id": body.get("session_id")}
    scope = (ROUTES[route], tuple(sorted((k, v) for k, v in fields.items() if v is not None)))
    ticket = secrets.token_urlsafe(32)
    with LOCK:
        TICKETS[ticket] = {"scope": scope, "expires": time.monotonic() + (DOWNLOAD_TTL if route == "download" else STREAM_TTL),
                           "uses": DOWNLOAD_USES if route == "download" else None}
    return 200, {"ticket": ticket}, [("Cache-Control", "no-store")]


def redeem(method, path, query):
    """True when `?ticket=` admits this exact GET or HEAD (backend.py's `authorized`); spends one of
    a download ticket's uses."""
    ticket = q(query, "ticket")
    if not ticket or method not in ("GET", "HEAD"):
        return False
    scope = (path, tuple(sorted((k, v[0]) for k, v in query.items() if k != "ticket" and v)))
    with LOCK:
        entry = TICKETS.get(ticket)
        if entry is None or entry["scope"] != scope or entry["expires"] <= time.monotonic():
            return False
        if entry["uses"] is not None:
            entry["uses"] -= 1
            if entry["uses"] <= 0:
                del TICKETS[ticket]
    return True


# ---------------------------------------------------------------- the turn


def attachments_answer():
    root = I.ROOT
    return (
        "Here's everything from the beta brief.\n\n"
        f"MEDIA:{root}/out/chart.png\n"
        f"MEDIA:{root}/out/walkthrough.mp4\n"
        f"MEDIA:{root}/out/brief.pdf\n"
        f"MEDIA:{root}/out/launch-plan.docx\n"
        f"MEDIA:{root}/out/notes.odt\n\n"
        "To send a file yourself, put a line like this in a reply:\n\n"
        "```text\n"
        "MEDIA:/path/to/file.png\n"
        "```\n\n"
        "The PDF and the plan open beside the chat; the notes are an OpenDocument file, so save a copy to open them."
    )


def chart_answer():
    return f"Here's the chart from the brief.\n\nMEDIA:{I.ROOT}/out/chart.png"


def run_attachments_turn(sid, text, answer):
    stored = B["RUNTIME"][sid]["stored"]
    I.G.add_message(stored, "user", text)
    C.emit(sid, "session.info", {"running": True})
    C.emit(sid, "message.start", {})
    if not C.stream(sid, answer):
        return
    C.finish(sid, stored, answer)
