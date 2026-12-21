"""How the tests start their mocks (test_audio.py `start_owned`): the backend names its pid at
`GET /api/mock/pid`, and a harness whose port another run took first, so the other run's mock
answers there, stops its own and starts again on new ports instead of testing against the other's.

Starts its own backends on free ports, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_owned_start.py
"""

import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.request

from test_audio import STARTS, backend_owns, free_port, printed, start_owned, stop

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.join(os.path.dirname(HERE), "backend.py")
TOKEN = "owned-start-test-token"


def backend(port):
    return subprocess.Popen(
        [sys.executable, "-I", BACKEND, "--port", str(port), "--token", TOKEN, "--quiet-world", "--push-relay", "none"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def pid_on(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/mock/pid", timeout=5) as response:
        return response.status, json.load(response)


class Answering(http.server.BaseHTTPRequestHandler):
    """Another server on the port: `answer` is (status, body)."""

    answer = (200, b"{}")

    def log_message(self, *args):
        pass

    def do_GET(self):
        status, body = self.answer
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class OwnedStart(unittest.TestCase):
    def start_backend(self, first_port=None):
        """A backend through `start_owned`, its first attempt on `first_port`; (process, port, launches)."""
        ports = []

        def launch():
            ports.append(first_port if first_port and not ports else free_port())
            process = backend(ports[-1])
            launched.append(process)
            return process, backend_owns(ports[-1], process)
        launched = []
        process = start_owned(launch)
        self.addCleanup(stop, process)
        return process, ports, launched

    def foreign_server(self, status, body):
        handler = type("Foreign", (Answering,), {"answer": (status, body)})
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server.server_address[1]

    def test_the_backend_names_its_pid_without_a_token(self):
        process, ports, _ = self.start_backend()
        self.assertEqual(pid_on(ports[-1]), (200, {"pid": process.pid}))

    def test_a_port_another_runs_backend_holds_is_given_up_for_a_fresh_one(self):
        other, other_ports, _ = self.start_backend()  # the other run's backend is up first
        taken = other_ports[-1]

        process, ports, launched = self.start_backend(first_port=taken)

        self.assertEqual(len(launched), 2)
        self.assertEqual(ports[0], taken)
        self.assertNotEqual(ports[1], taken)
        self.assertIsNotNone(launched[0].poll(), "the backend that lost its port was left running")
        self.assertEqual(pid_on(ports[1]), (200, {"pid": process.pid}))
        # The other run's backend is left alone and still answers on its port.
        self.assertIsNone(other.poll())
        self.assertEqual(pid_on(taken), (200, {"pid": other.pid}))

    def test_another_server_on_the_port_is_never_taken_for_this_backend(self):
        alive = subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(30)"])
        self.addCleanup(stop, alive)
        for status, body in ((200, json.dumps({"pid": alive.pid + 1}).encode()),  # another backend
                             (401, b'{"detail": "Unauthorized"}'),  # a backend from before the route
                             (404, b'{"detail": "Not Found"}'),
                             (200, b"<html></html>"),
                             (200, b"[]"),  # JSON, but not an object
                             (200, b"null")):
            with self.subTest(status=status, body=body):
                self.assertIs(backend_owns(self.foreign_server(status, body), alive)(), False)
        self.assertIsNone(backend_owns(free_port(), alive)(), "nothing answering yet isn't a verdict")

    def test_a_mock_that_keeps_exiting_is_tried_on_fresh_ports_then_given_up(self):
        launched = []

        def launch():
            launched.append(subprocess.Popen([sys.executable, "-I", "-c", "raise SystemExit(1)"]))
            return launched[-1], lambda: None
        with self.assertRaisesRegex(RuntimeError, "ports of its own"):
            start_owned(launch)
        self.assertEqual(len(launched), STARTS)
        self.assertTrue(all(process.poll() is not None for process in launched))

    def test_a_mock_that_never_answers_fails_at_once_and_is_stopped(self):
        launched = []

        def launch():
            launched.append(subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(30)"]))
            return launched[-1], lambda: None
        with self.assertRaisesRegex(RuntimeError, "in time"):
            start_owned(launch, timeout=0.5)
        self.assertEqual(len(launched), 1)
        self.assertIsNotNone(launched[0].poll())

    def test_a_check_that_raises_still_stops_the_mock(self):
        launched = []

        def launch():
            launched.append(subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(30)"]))
            return launched[-1], lambda: {}["pid"]
        with self.assertRaises(KeyError):
            start_owned(launch)
        self.assertEqual(len(launched), 1)
        self.assertIsNotNone(launched[0].poll(), "the mock was left running")

    def test_a_proxy_owns_its_port_once_it_prints_it(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "stderr")
            with open(path, "w") as log:
                log.write("certificates made in a folder\n")
            owned = printed(path, "TLS proxy on 127.0.0.1:4100 ->")
            self.assertIsNone(owned())
            with open(path, "a") as log:
                log.write("TLS proxy on 127.0.0.1:4100 -> 127.0.0.1:4200, asks for a client certificate\n")
            self.assertIs(owned(), True)


if __name__ == "__main__":
    unittest.main()
