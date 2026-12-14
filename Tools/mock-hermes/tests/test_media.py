"""The mock's files a reply sends (media.py, `docs/chat.md` §2): the `attachments` turn, the files
it names with their real types, file tickets and read-data-url, refusals included, shaped like
`hermes serve`'s.

Starts its own backend on a free port, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import base64
import io
import json
import os
import subprocess
import sys
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
import zipfile

from test_audio import Socket, free_port

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.join(os.path.dirname(HERE), "backend.py")
TOKEN = "media-test-token"
ROOT = "/Users/studio/Code/hermes-site"


class MediaRoutes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.port = free_port()
        cls.server = subprocess.Popen(
            [sys.executable, "-I", BACKEND, "--port", str(cls.port), "--gateway-port", str(free_port()), "--token", TOKEN,
             "--quiet-world", "--push-relay", "none"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 20
        while time.time() < deadline:
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{cls.port}/", timeout=1)
                return
            except OSError:
                time.sleep(0.2)
        cls.server.terminate()
        raise RuntimeError("the backend didn't start")

    @classmethod
    def tearDownClass(cls):
        cls.server.terminate()
        cls.server.wait(timeout=10)

    # ------------------------------------------------------------ helpers

    def call(self, method, path, body=None, token=TOKEN):
        """(status, headers, JSON body)."""
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method=method)
        request.add_header("Content-Type", "application/json")
        if token:
            request.add_header("X-Hermes-Session-Token", token)
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return response.status, response.headers, json.loads(response.read() or b"null")
        except urllib.error.HTTPError as error:
            return error.code, error.headers, json.loads(error.read() or b"null")

    def download(self, query, token=TOKEN, method="GET"):
        """(status, Content-Type, bytes) of `/api/fs/download?<query>`."""
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}/api/fs/download?{urllib.parse.urlencode(query)}",
                                         method=method)
        if token:
            request.add_header("X-Hermes-Session-Token", token)
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return response.status, response.headers["Content-Type"], response.read()
        except urllib.error.HTTPError as error:
            return error.code, error.headers["Content-Type"], error.read()

    def ticket(self, route, path, **fields):
        status, headers, body = self.call("POST", "/api/files/ticket", {"route": route, "path": path, **fields})
        self.assertEqual(status, 200, body)
        self.assertEqual(headers["Cache-Control"], "no-store")
        return body["ticket"]

    # ------------------------------------------------------------ the turn

    def turn(self, text):
        """The events of one turn in a new chat, up to its `message.complete`, and the reply."""
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(20)
        ws.send({"jsonrpc": "2.0", "id": 1, "method": "session.create", "params": {}})
        session = None
        while session is None and (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("id") == 1:
                session = message["result"]["session_id"]
        ws.send({"jsonrpc": "2.0", "id": 2, "method": "prompt.submit", "params": {"session_id": session, "text": text}})
        events, reply = [], None
        while reply is None and (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("method") == "event":
                events.append(message["params"])
                if message["params"]["type"] == "message.complete":
                    reply = message["params"]["payload"]["text"]
        self.assertIsNotNone(reply)
        return events, reply

    def test_the_attachments_turn_sends_each_file_and_keeps_the_fenced_line(self):
        _events, reply = self.turn("Send me the attachments from the brief.")
        sent = [line[len("MEDIA:"):] for line in reply.splitlines() if line.startswith("MEDIA:")]
        fenced = reply.split("```text\n", 1)[1].split("```", 1)[0]
        self.assertEqual(fenced, "MEDIA:/path/to/file.png\n")
        self.assertEqual(sent[:-1], [f"{ROOT}/out/{name}" for name in
                                ("chart.png", "walkthrough.mp4", "brief.pdf", "launch-plan.docx", "notes.odt",
                                 "budget.xlsx", "site-export.zip", "old-draft.pdf")])
        for path in sent[:-2]:
            status, _type, data = self.download({"path": path})
            self.assertEqual(status, 200, path)
            self.assertGreater(len(data), 100, path)
        # The last one is gone, so its card says so.
        status, _type, _data = self.download({"path": sent[-2]})
        self.assertEqual(status, 404)

    def test_the_chart_turn_ends_with_the_picture(self):
        _events, reply = self.turn("Send me the chart.")
        self.assertEqual(reply.splitlines()[-1], f"MEDIA:{ROOT}/out/chart.png")

    def test_preview_of_a_path_opens_that_gateway_file(self):
        path = f"{ROOT}/public/beta.html"
        events, _reply = self.turn(f"preview {path}")
        opened = [event["payload"]["url"] for event in events if event["type"] == "preview.open"]
        self.assertEqual(opened, [path])

    def test_the_math_turn_sends_display_formulas_and_leaves_prices_alone(self):
        _events, reply = self.turn("Show me some math.")
        self.assertIn("$$\n\\int_{-\\infty}^{\\infty} e^{-x^2}\\,dx = \\sqrt{\\pi}\n$$", reply)
        self.assertIn("\\[ x = \\frac{-b", reply)
        self.assertIn("$$\n\\frac{1}{\n$$", reply)
        self.assertIn("$5 and $10", reply)

    def test_the_mermaid_turn_sends_a_flowchart_and_a_kind_the_app_shows_as_source(self):
        _events, reply = self.turn("Draw the mermaid chart.")
        fences = reply.split("```mermaid\n")[1:]
        self.assertEqual([fence.split("\n", 1)[0] for fence in fences], ["flowchart LR", "gantt"])

    def test_the_svg_turn_sends_a_script_to_strip_and_a_broken_one(self):
        _events, reply = self.turn("Make the badge as an svg.")
        fences = [fence.split("```", 1)[0] for fence in reply.split("```svg\n")[1:]]
        self.assertEqual(len(fences), 2)
        self.assertIn("<script>", fences[0])
        self.assertIn('onclick="', fences[0])
        self.assertNotIn("</svg>", fences[1])

    def test_the_links_turn_puts_each_service_alone_in_its_paragraph(self):
        _events, reply = self.turn("Send me the links from the launch.")
        alone = [part for part in reply.split("\n\n") if part.startswith("https://")]
        hosts = [urllib.parse.urlsplit(part).hostname for part in alone]
        self.assertEqual(hosts, ["www.youtube.com", "vimeo.com", "open.spotify.com", "soundcloud.com", "github.com",
                                 "www.bilibili.com"])
        self.assertIn("as a plain link: https://example.com/notes", reply)

    def test_widget_links_still_sends_the_widget(self):
        _events, reply = self.turn("Show the widget links.")
        # The widget's words reach the chat; the links reply never does.
        self.assertIn("Sales:", reply)
        self.assertNotIn("youtube", reply)

    def test_the_preview_turn_names_the_beta_page_inline(self):
        _events, reply = self.turn("Show me a preview of the beta page.")
        self.assertIn(f'::preview{{file="{ROOT}/public/beta.html" title="Hermes Site beta"}}', reply)
        status, content_type, _data = self.download({"path": f"{ROOT}/public/beta.html"})
        self.assertEqual((status, content_type.split(";")[0]), (200, "text/html"))

    # ------------------------------------------------------------ the files

    def test_each_file_reads_with_its_type(self):
        expected = {
            "out/chart.png": ("image/png", b"\x89PNG\r\n\x1a\n"),
            "out/walkthrough.mp4": ("video/mp4", None),
            "out/brief.pdf": ("application/pdf", b"%PDF-1.4"),
            "out/launch-plan.docx": ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", b"PK"),
            "out/notes.odt": ("application/vnd.oasis.opendocument.text", b"PK"),
            "out/budget.xlsx": ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", b"PK"),
            "out/site-export.zip": ("application/zip", b"PK"),
        }
        for key, (content_type, magic) in expected.items():
            status, got, data = self.download({"path": f"{ROOT}/{key}"})
            self.assertEqual((status, got), (200, content_type), key)
            if magic:
                self.assertTrue(data.startswith(magic), key)

    def test_the_documents_are_well_formed(self):
        _status, _type, pdf = self.download({"path": f"{ROOT}/out/brief.pdf"})
        # The cross-reference table points at each object it lists.
        xref = int(pdf.rsplit(b"startxref\n", 1)[1].split(b"\n", 1)[0])
        self.assertTrue(pdf[xref:].startswith(b"xref\n"))
        rows = pdf[xref:].split(b"\n")[3:8]
        for number, row in enumerate(rows, start=1):
            self.assertTrue(pdf[int(row[:10]):].startswith(b"%d 0 obj" % number))
        _status, _type, docx = self.download({"path": f"{ROOT}/out/launch-plan.docx"})
        with zipfile.ZipFile(io.BytesIO(docx)) as archive:
            self.assertIn("word/document.xml", archive.namelist())
            self.assertIn("Launch plan", archive.read("word/document.xml").decode())
        _status, _type, odt = self.download({"path": f"{ROOT}/out/notes.odt"})
        with zipfile.ZipFile(io.BytesIO(odt)) as archive:
            first = archive.infolist()[0]
            self.assertEqual((first.filename, first.compress_type), ("mimetype", zipfile.ZIP_STORED))
            self.assertEqual(archive.read("mimetype"), b"application/vnd.oasis.opendocument.text")

    def test_the_files_are_listed_in_the_project(self):
        status, _headers, body = self.call("GET", f"/api/fs/list?path={urllib.parse.quote(ROOT + '/out')}")
        self.assertEqual(status, 200)
        names = {entry["name"] for entry in body["entries"]}
        self.assertTrue({"chart.png", "walkthrough.mp4", "brief.pdf", "launch-plan.docx", "notes.odt", "scan.pdf"} <= names)

    def test_head_gives_the_size_without_the_body(self):
        _status, _type, data = self.download({"path": f"{ROOT}/out/brief.pdf"})
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}/api/fs/download?path={ROOT}/out/brief.pdf", method="HEAD")
        request.add_header("X-Hermes-Session-Token", TOKEN)
        with urllib.request.urlopen(request, timeout=10) as response:
            self.assertEqual(int(response.headers["Content-Length"]), len(data))
            self.assertEqual(response.read(), b"")

    def test_head_of_a_missing_file_is_not_found(self):
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}/api/fs/download?path={ROOT}/out/old-draft.pdf",
                                         method="HEAD")
        request.add_header("X-Hermes-Session-Token", TOKEN)
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(request, timeout=10)
        self.assertEqual(caught.exception.code, 404)

    def test_other_project_files_still_download(self):
        status, content_type, _data = self.download({"path": f"{ROOT}/media/walkthrough.mp4"})
        self.assertEqual((status, content_type), (200, "video/mp4"))

    # ------------------------------------------------------------ file tickets

    def test_a_download_ticket_admits_three_reads_of_that_file_without_a_token(self):
        path = f"{ROOT}/out/brief.pdf"
        ticket = self.ticket("download", path)
        for _ in range(3):
            status, content_type, data = self.download({"path": path, "ticket": ticket}, token=None)
            self.assertEqual((status, content_type), (200, "application/pdf"))
            self.assertTrue(data.startswith(b"%PDF"))
        status, _type, _data = self.download({"path": path, "ticket": ticket}, token=None)
        self.assertEqual(status, 401)

    def test_a_ticket_admits_only_the_query_it_was_minted_for(self):
        ticket = self.ticket("download", f"{ROOT}/out/brief.pdf")
        status, _type, _data = self.download({"path": f"{ROOT}/out/launch-plan.docx", "ticket": ticket}, token=None)
        self.assertEqual(status, 401)
        status, _type, _data = self.download({"path": f"{ROOT}/out/brief.pdf", "profile": "researcher", "ticket": ticket}, token=None)
        self.assertEqual(status, 401)
        status, _type, _data = self.download({"path": f"{ROOT}/out/brief.pdf", "ticket": "made-up"}, token=None)
        self.assertEqual(status, 401)

    def test_a_ticket_minted_with_a_profile_names_it_in_its_query(self):
        path = f"{ROOT}/out/chart.png"
        ticket = self.ticket("download", path, profile="default")
        status, content_type, _data = self.download({"path": path, "profile": "default", "ticket": ticket}, token=None)
        self.assertEqual((status, content_type), (200, "image/png"))

    def test_a_stream_ticket_admits_the_stream_route_only(self):
        path = f"{ROOT}/out/walkthrough.mp4"
        ticket = self.ticket("stream", path)
        status, _type, _data = self.download({"path": path, "ticket": ticket}, token=None)
        self.assertEqual(status, 401)
        query = urllib.parse.urlencode({"path": path, "ticket": ticket})
        for _ in range(4):
            with urllib.request.urlopen(f"http://127.0.0.1:{self.port}/api/files/stream?{query}", timeout=10) as response:
                self.assertEqual(response.status, 200)
                self.assertGreater(len(response.read()), 100)

    def test_tickets_refuse_what_download_refuses(self):
        status, _headers, body = self.call("POST", "/api/files/ticket", {"route": "upload", "path": f"{ROOT}/out/brief.pdf"})
        self.assertEqual((status, body["detail"][0]["loc"]), (422, ["body", "route"]))
        status, _headers, body = self.call("POST", "/api/files/ticket", {"route": "download"})
        self.assertEqual((status, body["detail"][0]["loc"]), (422, ["body", "path"]))
        status, _headers, body = self.call("POST", "/api/files/ticket", {"route": "download", "path": f"{ROOT}/.env"})
        self.assertEqual((status, body), (403, {"detail": "Access to sensitive files is not allowed"}))
        status, _headers, body = self.call("POST", "/api/files/ticket", {"route": "download", "path": "/etc/hosts"})
        self.assertEqual((status, body), (403, {"detail": "Path is outside the managed read boundary"}))
        status, _headers, body = self.call("POST", "/api/files/ticket", {"route": "download", "path": f"{ROOT}/out/gone.pdf"})
        self.assertEqual((status, body), (404, {"detail": "File not found"}))
        status, _headers, _body = self.call("POST", "/api/files/ticket", {"route": "download", "path": f"{ROOT}/out/brief.pdf"}, token=None)
        self.assertEqual(status, 401)

    # ------------------------------------------------------------ read-data-url

    def test_read_data_url_gives_the_file_inline(self):
        status, _headers, body = self.call("GET", f"/api/fs/read-data-url?path={ROOT}/out/chart.png")
        self.assertEqual(status, 200)
        head, data = body["dataUrl"].split(",", 1)
        self.assertEqual(head, "data:image/png;base64")
        self.assertTrue(base64.b64decode(data).startswith(b"\x89PNG"))

    def test_read_data_url_refuses_a_big_file_and_what_download_refuses(self):
        status, _headers, body = self.call("GET", f"/api/fs/read-data-url?path={ROOT}/out/scan.pdf")
        self.assertEqual((status, body), (413, {"detail": "File too large"}))
        status, _headers, body = self.call("GET", "/api/fs/read-data-url")
        self.assertEqual((status, body), (400, {"detail": "Path is required"}))
        status, _headers, body = self.call("GET", f"/api/fs/read-data-url?path={ROOT}/out/missing.png")
        self.assertEqual((status, body), (404, {"detail": "File not found"}))
        status, _headers, _body = self.call("GET", f"/api/fs/read-data-url?path={ROOT}/out/chart.png", token=None)
        self.assertEqual(status, 401)


if __name__ == "__main__":
    unittest.main()
