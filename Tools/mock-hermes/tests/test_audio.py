"""The mock's audio routes (audio.py, `docs/voice.md` §10), shaped like `hermes serve`'s: the REST
calls, the speak-stream and transcribe-stream sockets, the voice fields of prompt.submit and the
wake word's JSON-RPC methods, refusals included.

Starts its own backend on a free port, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import base64
import hashlib
import http.client
import io
import json
import os
import socket
import struct
import subprocess
import sys
import time
import unittest
import urllib.error
import urllib.request
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.join(os.path.dirname(HERE), "backend.py")
TOKEN = "audio-test-token"


STARTS = 5  # attempts at starting a mock on ports of its own


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def stop(process):
    """Stops a mock this run started: politely, then for sure."""
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=10)


def start_owned(launch, timeout=20):
    """Starts a mock with `launch()`, which draws fresh ports and returns the Popen with its `owned`
    check, and returns the process once `owned()` proves the ports answer from it.

    free_port() lets its port go before the mock binds it, so another run of these tests on the same
    Mac (another worktree or agent) can take it first. The mock then exits with "Address already in
    use" while the other run's mock answers on the port, and the two runs' chats and counts would mix.
    `owned()` answers True (the port answers from this process), False (from another one) or None
    (nothing answers yet). A mock that exits or finds its port taken is stopped and the next attempt
    draws new ports; one that never answers is a real failure and isn't retried.
    """
    for _ in range(STARTS):
        process, owned = launch()
        deadline = time.monotonic() + timeout
        try:
            while process.poll() is None:
                answer = owned()
                if answer:
                    return process
                if answer is False:
                    break
                if time.monotonic() > deadline:
                    raise RuntimeError("the mock didn't start in time")
                time.sleep(0.1)
        except BaseException:
            stop(process)  # a check that fails, or Ctrl-C, still stops the mock it was waiting on
            raise
        stop(process)
    raise RuntimeError(f"the mock didn't get ports of its own in {STARTS} tries")


def backend_owns(port, process):
    """`owned` for backend.py: its `GET /api/mock/pid` on `port` names `process`."""
    def owned():
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/mock/pid", timeout=1) as response:
                answer = json.load(response)
        except urllib.error.HTTPError:
            return False  # something else answers there: an older backend, or another server
        except ValueError:
            return False  # not JSON, so not this backend
        except (urllib.error.URLError, ConnectionError, OSError):
            return None
        except http.client.HTTPException:
            return False  # something that doesn't speak HTTP holds the port
        return isinstance(answer, dict) and answer.get("pid") == process.pid
    return owned


def printed(path, text):
    """`owned` for a mock that names its port on stderr once it's bound it (the proxies): the line in
    the file its stderr goes to says the port was free when that process took it."""
    def owned():
        with open(path, encoding="utf-8", errors="replace") as log:
            return text in log.read() or None
    return owned


class Socket:
    """A minimal WebSocket client: text and binary frames, masked as a client's must be."""

    def __init__(self, port, path, headers=()):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        key = base64.b64encode(os.urandom(16)).decode()
        extra = "".join(f"{name}: {value}\r\n" for name, value in headers)
        self.sock.sendall((f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                           f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n{extra}\r\n").encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.sock.recv(1)
            if not chunk:
                raise ConnectionError("closed during the upgrade")
            head += chunk
        self.status = int(head.split(b" ")[1])
        self.head = head.decode(errors="replace")
        expected = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        assert self.status != 101 or expected in head, "wrong Sec-WebSocket-Accept"
        self.close_code = None
        self.close_reason = None

    def _frame(self, opcode, payload):
        mask = os.urandom(4)
        header = bytearray([0x80 | opcode])
        if len(payload) < 126:
            header.append(0x80 | len(payload))
        elif len(payload) < 65536:
            header += bytes([0x80 | 126]) + struct.pack(">H", len(payload))
        else:
            header += bytes([0x80 | 127]) + struct.pack(">Q", len(payload))
        self.sock.sendall(bytes(header) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def send(self, obj):
        self._frame(0x1, json.dumps(obj).encode())

    def send_text(self, text):
        self._frame(0x1, text.encode())

    def send_binary(self, data):
        self._frame(0x2, data)

    def _exact(self, count):
        data = b""
        while len(data) < count:
            chunk = self.sock.recv(count - len(data))
            if not chunk:
                raise ConnectionError("closed")
            data += chunk
        return data

    def recv(self):
        """The next message: a dict (JSON text), bytes (binary), or None once closed."""
        try:
            first, second = self._exact(2)
        except (ConnectionError, OSError):
            return None
        opcode, length = first & 0x0F, second & 0x7F
        if length == 126:
            length = struct.unpack(">H", self._exact(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self._exact(8))[0]
        payload = self._exact(length)
        if opcode == 0x8:
            self.close_code = struct.unpack(">H", payload[:2])[0] if len(payload) >= 2 else None
            self.close_reason = payload[2:].decode(errors="replace")
            return None
        if opcode == 0x2:
            return payload
        if opcode == 0x9:
            return self.recv()
        return json.loads(payload.decode())

    def messages(self, timeout=20):
        """Every message until the socket closes."""
        self.sock.settimeout(timeout)
        out = []
        while (message := self.recv()) is not None:
            out.append(message)
        return out

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class Backend(unittest.TestCase):
    """A backend of its own on a free port, started with ARGS, and the helpers that talk to it."""

    ARGS = ()

    @classmethod
    def setUpClass(cls):
        def launch():
            cls.port = free_port()
            # The audio routes come with the gateway, as on a real Hermes.
            process = subprocess.Popen(
                [sys.executable, "-I", BACKEND, "--port", str(cls.port), "--gateway-port", str(free_port()),
                 "--token", TOKEN, "--quiet-world", "--push-relay", "none", *cls.ARGS],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return process, backend_owns(cls.port, process)
        cls.server = start_owned(launch)

    @classmethod
    def tearDownClass(cls):
        cls.server.terminate()
        cls.server.wait(timeout=10)

    def setUp(self):
        self.call("POST", "/api/mock/audio/reset", {})

    # ------------------------------------------------------------ helpers

    def call(self, method, path, body=None, token=TOKEN):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method=method)
        request.add_header("Content-Type", "application/json")
        if token:
            request.add_header("X-Hermes-Session-Token", token)
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                return response.status, json.loads(response.read() or b"null")
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read() or b"null")

    def switch(self, **settings):
        status, state = self.call("POST", "/api/mock/audio", settings)
        self.assertEqual(status, 200)
        return state

    def socket(self, path, token=TOKEN):
        joiner = "&" if "?" in path else "?"
        opened = Socket(self.port, f"{path}{joiner}token={token}" if token else path)
        self.addCleanup(opened.close)
        return opened

    def rpc(self, method, params=None):
        """One JSON-RPC call on the backend's socket: its result, or its error."""
        ws = self.socket("/api/ws")
        ws.sock.settimeout(10)
        ws.send({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})
        while (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("id") == 1:
                return message
        self.fail(f"{method}: the socket closed without an answer")

    def live(self, **settings):
        status, state = self.call("POST", "/api/mock/voice-live", settings)
        self.assertEqual(status, 200, state)
        return state

    def status(self):
        status, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertEqual(status, 200, body)
        return body


class AudioRoutes(Backend):
    # ------------------------------------------------------------ REST

    def test_realtime_status_is_chained_until_switched_on(self):
        status, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertEqual((status, body["mode"], body["available"]), (200, "chained", True))
        self.switch(realtime=True, key=False)
        _, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertEqual((body["mode"], body["available"]), ("gpt-live", False))
        self.assertIn("no OpenAI API key", body["reason"])
        self.switch(key=True)
        _, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertTrue(body["available"])
        self.assertIsNone(body["reason"])

    def test_an_unknown_profile_is_refused_as_hermes_does(self):
        status, body = self.call("GET", "/api/audio/voice-live/status?profile=nobody")
        self.assertEqual((status, body["detail"]), (404, "Profile 'nobody' does not exist."))
        status, _ = self.call("POST", "/api/audio/speak", {"text": "Hi.", "profile": "nobody"})
        self.assertEqual(status, 404)

    def test_realtime_session_needs_an_offer_and_a_key(self):
        status, body = self.call("POST", "/api/audio/voice-live/session", {"sdp": "  "})
        self.assertEqual((status, body["detail"]), (400, "An SDP offer is required"))
        self.switch(key=False)
        status, body = self.call("POST", "/api/audio/voice-live/session", {"sdp": "v=0", "history": []})
        self.assertEqual(status, 503)
        self.assertIn("OpenAI API key", body["detail"])
        self.switch(key=True)
        status, body = self.call("POST", "/api/audio/voice-live/session", {"sdp": "v=0\r\n", "history": []})
        self.assertEqual((status, body["transport"]["type"]), (200, "webrtc"))
        self.assertTrue(body["transport"]["sdp"].startswith("v=0"))

    def test_speak_answers_a_wav_and_fails_like_a_broken_provider(self):
        status, body = self.call("POST", "/api/audio/speak", {"text": " "})
        self.assertEqual((status, body["detail"]), (400, "Text is required"))
        status, body = self.call("POST", "/api/audio/speak", {"text": "The backups finished."})
        self.assertEqual((status, body["mime_type"]), (200, "audio/wav"))
        prefix = "data:audio/wav;base64,"
        self.assertTrue(body["data_url"].startswith(prefix))
        with wave.open(io.BytesIO(base64.b64decode(body["data_url"][len(prefix):]))) as clip:
            self.assertEqual((clip.getnchannels(), clip.getsampwidth(), clip.getframerate()), (1, 2, 24000))
            self.assertGreater(clip.getnframes() / 24000, 1.0)
        self.switch(tts="broken")
        status, body = self.call("POST", "/api/audio/speak", {"text": "Hi."})
        self.assertEqual((status, body["detail"]), (500, "Speech synthesis failed"))

    def test_leases_count_and_need_a_name(self):
        status, body = self.call("POST", "/api/audio/tts-lease", {"active": True})
        self.assertEqual((status, body["detail"]), (400, "lease is required"))
        _, body = self.call("POST", "/api/audio/tts-lease", {"lease": "app:talk", "active": True})
        self.assertEqual((body["leases"], body["action"]), (1, "loaded"))
        _, body = self.call("POST", "/api/audio/tts-lease", {"lease": "app:listen", "active": True})
        self.assertEqual(body["leases"], 2)
        _, body = self.call("POST", "/api/audio/tts-lease", {"lease": "app:talk", "active": False})
        self.assertEqual((body["leases"], body["action"]), (1, "noop"))
        _, body = self.call("POST", "/api/audio/stt-lease", {"lease": "app:talk", "active": True})
        self.assertTrue(body["warmed"])

    def test_transcribe_answers_the_switched_transcript_and_lists_it(self):
        status, body = self.call("POST", "/api/audio/transcribe", {"data_url": "audio"})
        self.assertEqual((status, body["detail"]), (400, "Invalid audio payload"))
        self.switch(transcript="Allow once.")
        status, body = self.call("POST", "/api/audio/transcribe", {"data_url": "data:audio/wav;base64,AAAA"})
        self.assertEqual((status, body["transcript"]), (200, "Allow once."))
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual(turns["whole"], [{"mime_type": "audio/wav", "transcript": "Allow once."}])

    def test_transcribe_takes_its_time_and_refuses_as_hermes_does(self):
        self.switch(transcript="", transcribe_delay=0.3)
        started = time.monotonic()
        status, body = self.call("POST", "/api/audio/transcribe", {"data_url": "data:audio/mp4;base64,AAAA"})
        self.assertEqual((status, body["transcript"]), (200, ""))
        self.assertGreaterEqual(time.monotonic() - started, 0.3)
        self.switch(transcribe_delay=0, transcribe_refusal="No STT provider available. Install faster-whisper …")
        status, body = self.call("POST", "/api/audio/transcribe", {"data_url": "data:audio/mp4;base64,AAAA"})
        self.assertEqual((status, body["detail"]), (400, "No STT provider available. Install faster-whisper …"))
        self.switch(transcribe_refusal=None)
        status, _ = self.call("POST", "/api/audio/transcribe", {"data_url": "data:audio/mp4;base64,AAAA"})
        self.assertEqual(status, 200)

    def test_voice_config_relays_until_direct_hands_out_a_fake_key(self):
        _, body = self.call("GET", "/api/audio/voice-config")
        self.assertEqual((body["stt"]["mode"], body["tts"]["mode"], body["stt"]["streaming"]), ("relay", "relay", False))
        self.assertNotIn("api_key", json.dumps(body))
        self.switch(direct=True, stt_streaming=True)
        _, body = self.call("GET", "/api/audio/voice-config")
        self.assertEqual((body["tts"]["mode"], body["tts"]["wire"]), ("direct", "openai-speech"))
        self.assertEqual(body["tts"]["api_key"], "mock-key-not-real")
        self.assertTrue(body["tts"]["base_url"].startswith(f"http://127.0.0.1:{self.port}/mock-provider/"))
        self.assertTrue(body["stt"]["streaming"])

    def test_live_transcription_follows_the_config_and_the_key_as_hermes_does(self):
        self.call("PUT", "/api/config?profile=researcher", {"config": {"stt": {"provider": "openai", "streaming": True}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertFalse(body["stt"]["streaming"], "streaming without the provider's key")
        status, _ = self.call("PUT", "/api/env?profile=researcher", {"key": "OPENAI_API_KEY", "value": "sk-test-not-real"})
        self.assertEqual(status, 200)
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertTrue(body["stt"]["streaming"])

    def test_xai_through_the_sign_in_relays_speaks_and_transcribes_but_not_live(self):
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"provider": "xai"},
                                                                       "stt": {"provider": "xai", "streaming": True}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual(body["stt"], {"mode": "relay", "reason": "xai oauth (server-managed) or no credentials", "streaming": False})
        self.assertEqual(body["tts"], {"mode": "relay", "reason": "provider 'xai' has no client wire"})
        # Not signed in: Hermes's own refusals.
        status, refused = self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
        self.assertEqual(status, 400)
        self.assertEqual(refused["detail"], "TTS chunk 1 failed (xai): TTS configuration error (xai): No xAI credentials "
                                            "found. Configure xAI OAuth in `hermes model` or set XAI_API_KEY.")
        status, refused = self.call("POST", "/api/audio/transcribe?profile=researcher", {"data_url": "data:audio/mp4;base64,AAAA"})
        self.assertEqual(status, 400)
        self.assertTrue(refused["detail"].startswith("No STT provider available."))
        ws = self.socket("/api/audio/speak-stream?profile=researcher")
        ws.send({"text": "Hi."})
        self.assertEqual(ws.messages(), [{"type": "fallback"}])

        self.switch(xai_oauth=True, transcript="Hello there.")
        _, oauth = self.call("GET", "/api/providers/oauth?profile=researcher")
        xai = next(row for row in oauth["providers"] if row["id"] == "xai-oauth")
        self.assertTrue(xai["status"]["logged_in"])
        self.assertNotIn("api_key", json.dumps(oauth))
        # The verdict reads the same: only the sign-in tells them apart.
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual(body["stt"]["reason"], "xai oauth (server-managed) or no credentials")
        status, spoken = self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
        self.assertEqual((status, spoken["provider"]), (200, "xai"))
        status, heard = self.call("POST", "/api/audio/transcribe?profile=researcher", {"data_url": "data:audio/mp4;base64,AAAA"})
        self.assertEqual((status, heard["transcript"], heard["provider"]), (200, "Hello there.", "xai"))
        ws = self.socket("/api/audio/speak-stream?profile=researcher")
        ws.send({"text": "Hi."})
        ws.send({"done": True})
        self.assertEqual(ws.messages()[-1], {"type": "end"})
        # Live transcription is API key only.
        ws = self.socket("/api/audio/transcribe-stream?profile=researcher")
        self.assertEqual(ws.messages(), [{"type": "error", "message": "no live STT for the configured provider"}])

    def test_a_provider_with_its_key_is_handed_out_direct(self):
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"provider": "elevenlabs"}, "stt": {"provider": "groq"}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual((body["tts"]["mode"], body["tts"]["reason"]), ("relay", "no credentials"))
        self.assertEqual((body["stt"]["mode"], body["stt"]["reason"]), ("relay", "no credentials"))
        self.call("PUT", "/api/env?profile=researcher", {"key": "ELEVENLABS_API_KEY", "value": "sk-test-not-real"})
        self.call("PUT", "/api/env?profile=researcher", {"key": "GROQ_API_KEY", "value": "gsk-test-not-real"})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual((body["tts"]["mode"], body["tts"]["wire"], body["tts"]["api_key"]), ("direct", "elevenlabs-tts", "mock-key-not-real"))
        self.assertEqual((body["stt"]["mode"], body["stt"]["provider"]), ("direct", "groq"))

    def test_realtime_status_names_the_voice_the_profile_saved(self):
        _, body = self.call("GET", "/api/audio/voice-live/status?profile=researcher")
        self.assertEqual((body["voice"], body["model"]), ("cedar", "gpt-live-1.1"))
        self.call("PUT", "/api/config?profile=researcher", {"config": {"voice": {"gpt_live": {"voice": "marin"}}}})
        for realtime in (False, True):
            with self.subTest(realtime=realtime):
                self.switch(realtime=realtime)
                _, body = self.call("GET", "/api/audio/voice-live/status?profile=researcher")
                self.assertEqual(body["voice"], "marin")
        _, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertEqual(body["voice"], "cedar", "another profile keeps its own voice")

    def test_direct_sides_carry_the_voice_model_and_speed_the_profile_saved(self):
        self.switch(direct=True)
        _, config = self.call("GET", "/api/config?profile=researcher")
        self.assertEqual(config["tts"]["provider"], "openai", "the config agrees with the direct side")
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual((body["tts"]["provider"], body["tts"]["voice"], body["tts"]["speed"]), ("openai", "alloy", 1.0))
        # OpenAI reads its own speed, then tts.speed.
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"speed": 1.5, "openai": {"voice": "nova"}}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual((body["tts"]["voice"], body["tts"]["speed"]), ("nova", 1.5))
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"openai": {"speed": 1.25}}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        self.assertEqual(body["tts"]["speed"], 1.25)

        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {
            "provider": "elevenlabs", "elevenlabs": {"voice_id": "voice-a", "model_id": "eleven_flash_v2_5"}}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        tts = body["tts"]
        self.assertEqual((tts["provider"], tts["wire"], tts["voice"], tts["model"], tts["speed"]),
                         ("elevenlabs", "elevenlabs-tts", "voice-a", "eleven_flash_v2_5", None))
        self.assertTrue(tts["base_url"].endswith("/mock-provider/elevenlabs/v1"))

        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"provider": "deepinfra", "deepinfra": {"voice": "am_adam"}}}})
        _, body = self.call("GET", "/api/audio/voice-config?profile=researcher")
        tts = body["tts"]
        self.assertEqual((tts["provider"], tts["wire"], tts["voice"], tts["model"], tts["speed"]),
                         ("deepinfra", "openai-speech", "am_adam", "hexgrad/Kokoro-82M", None))
        self.assertTrue(tts["base_url"].endswith("/mock-provider/deepinfra/v1/openai"))
        _, body = self.call("GET", "/api/audio/voice-config")
        self.assertEqual(body["tts"]["voice"], "alloy", "another profile keeps its own voice")

    def test_a_new_voice_takes_effect_on_the_next_speech(self):
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"edge": {"voice": "en-GB-RyanNeural"}}}})
        status, _ = self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
        self.assertEqual(status, 200)
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"speed": 1.2, "edge": {"voice": "en-US-GuyNeural"}}}})
        self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi again."})
        ws = self.socket("/api/audio/speak-stream?profile=researcher")
        ws.send({"text": "Hello."})
        ws.send({"done": True})
        self.assertEqual(ws.messages()[-1], {"type": "end"})
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual([(said["provider"], said["voice"], said["speed"]) for said in turns["speaks"]],
                         [("edge", "en-GB-RyanNeural", 1.0), ("edge", "en-US-GuyNeural", 1.2)])
        self.assertEqual(turns["spoken"][-1]["voice"], "en-US-GuyNeural")
        # A provider that ignores speed records none.
        self.call("PUT", "/api/env?profile=researcher", {"key": "GEMINI_API_KEY", "value": "test-not-real"})
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"provider": "gemini", "gemini": {"voice": "Kore"}}}})
        self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual(turns["speaks"][-1], {"profile": "researcher", "provider": "gemini", "voice": "Kore", "speed": None, "text": "Hi."})

    def test_an_empty_saved_voice_fails_speech_like_hermes(self):
        # Edge reads its voice with `.get("voice", DEFAULT)`, so a saved "" is no voice at all.
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"provider": "edge", "edge": {"voice": ""}}}})
        status, body = self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
        self.assertEqual(status, 400)
        self.assertEqual(body["detail"], "TTS generation failed (edge): no voice named ''")
        # The provider's default voice, written out, speaks.
        self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"edge": {"voice": "en-US-AriaNeural"}}}})
        status, _ = self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
        self.assertEqual(status, 200)
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual(turns["speaks"][-1]["voice"], "en-US-AriaNeural")

    def test_the_mock_provider_answers_previews_with_what_they_asked_for(self):
        base = f"http://127.0.0.1:{self.port}/mock-provider"

        def preview(path, body, headers):
            request = urllib.request.Request(base + path, data=json.dumps(body).encode(), method="POST")
            request.add_header("Content-Type", "application/json")
            for name, value in headers.items():
                request.add_header(name, value)
            try:
                with urllib.request.urlopen(request, timeout=10) as response:
                    return response.status, response.headers.get("Content-Type"), response.read()
            except urllib.error.HTTPError as error:
                return error.code, error.headers.get("Content-Type"), error.read()

        status, kind, data = preview("/deepinfra/v1/openai/audio/speech",
                                     {"model": "hexgrad/Kokoro-82M", "voice": "am_adam", "input": "Hi.", "response_format": "wav"},
                                     {"Authorization": "Bearer mock-key-not-real"})
        self.assertEqual((status, kind, data[:4]), (200, "audio/wav", b"RIFF"))
        status, _, _ = preview("/elevenlabs/v1/text-to-speech/voice-a", {"text": "Hi.", "model_id": "eleven_flash_v2_5"},
                               {"xi-api-key": "mock-key-not-real"})
        self.assertEqual(status, 200)
        status, _, data = preview("/openai/v1/audio/speech", {"voice": "nova", "input": "Hi."}, {"Authorization": "Bearer sk-wrong"})
        self.assertEqual((status, json.loads(data)["error"]["message"]), (401, "Incorrect API key provided"))
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual([(seen["voice"], seen["model"]) for seen in turns["previews"]],
                         [("am_adam", "hexgrad/Kokoro-82M"), ("voice-a", "eleven_flash_v2_5")])

    def test_speech_without_a_key_is_refused_in_hermes_words_for_every_provider(self):
        # text_to_speech_tool's error, as Hermes's own source gives it with no credentials at all.
        words = {
            "openai": "tts is configured to use openai (set via hermes tools), but neither tts.openai.api_key in config "
                      "nor VOICE_TOOLS_OPENAI_KEY/OPENAI_API_KEY is set. Run 'hermes tools' to change it.",
            "elevenlabs": "ELEVENLABS_API_KEY not set. Get one at https://elevenlabs.io/",
            "gemini": "GEMINI_API_KEY not set. Get one at https://aistudio.google.com/app/apikey",
            "xai": "No xAI credentials found. Configure xAI OAuth in `hermes model` or set XAI_API_KEY.",
            "minimax": "MINIMAX_API_KEY not set for MiniMax TTS region 'global'",
            "mistral": "MISTRAL_API_KEY not set. Get one at https://console.mistral.ai/",
            "deepinfra": "DEEPINFRA_API_KEY not set. Run `hermes setup` to configure, or set the env var directly.",
        }
        for provider, failure in words.items():
            with self.subTest(provider=provider):
                self.call("PUT", "/api/config?profile=researcher", {"config": {"tts": {"provider": provider}}})
                status, refused = self.call("POST", "/api/audio/speak?profile=researcher", {"text": "Hi."})
                self.assertEqual((status, refused["detail"]),
                                 (400, f"TTS chunk 1 failed ({provider}): TTS configuration error ({provider}): {failure}"))

    def test_saving_a_key_answers_and_refuses_as_hermes_does(self):
        status, body = self.call("PUT", "/api/env?profile=researcher", {"key": "ELEVENLABS_API_KEY", "value": "sk-test-not-real"})
        self.assertEqual((status, body), (200, {"ok": True, "key": "ELEVENLABS_API_KEY", "config_updates": []}))
        status, body = self.call("PUT", "/api/env", {"key": "HASS_TOKEN"})
        self.assertEqual(status, 422)
        self.assertEqual([(e["type"], e["loc"], e["msg"]) for e in body["detail"]],
                         [("missing", ["body", "value"], "Field required")])
        status, body = self.call("PUT", "/api/env", {"key": "HASS_TOKEN", "value": 5})
        self.assertEqual((status, body["detail"][0]["type"], body["detail"][0]["loc"]), (422, "string_type", ["body", "value"]))
        for preview in ("***", "sk-a...wxyz", "«redacted:sk-…»"):
            status, body = self.call("PUT", "/api/env", {"key": "HASS_TOKEN", "value": preview})
            self.assertEqual((status, body["detail"]), (400, "Refusing to save a redacted credential preview; "
                                                              "re-enter the full secret to replace it."))
        status, body = self.call("PUT", "/api/env", {"key": "1HASS", "value": "token"})
        self.assertEqual((status, body["detail"]), (400, "Invalid environment variable name: '1HASS'"))
        for name in ("PATH", "DYLD_ANYTHING", "GIT_CONFIG_COUNT"):
            status, body = self.call("PUT", "/api/env", {"key": name, "value": "x"})
            self.assertEqual(status, 400)
            self.assertTrue(body["detail"].startswith(f"Environment variable '{name}' is on the writer denylist."))
        status, body = self.call("PUT", "/api/env?profile=nobody", {"key": "HASS_TOKEN", "value": "token"})
        self.assertEqual((status, body["detail"]), (404, "Profile 'nobody' does not exist."))
        # Hermes checks the body and redacted previews before the profile and the env lock.
        status, _ = self.call("PUT", "/api/env?profile=nobody", {"key": "HASS_TOKEN"})
        self.assertEqual(status, 422)
        self.switch(env_refusal="Managed installs keep their keys elsewhere.")
        status, body = self.call("PUT", "/api/env?profile=nobody", {"key": "HASS_TOKEN", "value": "***"})
        self.assertEqual((status, body["detail"]), (400, "Refusing to save a redacted credential preview; "
                                                          "re-enter the full secret to replace it."))
        status, body = self.call("PUT", "/api/env", {"key": "HASS_TOKEN", "value": "token"})
        self.assertEqual((status, body["detail"]), (400, "Managed installs keep their keys elsewhere."))
        self.switch(env_refusal=None)
        # A refused voice key isn't counted as set.
        self.call("PUT", "/api/env?profile=researcher", {"key": "GROQ_API_KEY", "value": "***"})
        _, listed = self.call("GET", "/api/env?profile=researcher")
        self.assertFalse(listed["GROQ_API_KEY"]["is_set"])
        self.assertTrue(listed["ELEVENLABS_API_KEY"]["is_set"])

    def test_elevenlabs_voices_are_listed_by_label(self):
        _, body = self.call("GET", "/api/audio/elevenlabs/voices")
        labels = [voice["label"] for voice in body["voices"]]
        self.assertTrue(body["available"])
        self.assertEqual(labels, sorted(labels))
        self.switch(elevenlabs=False)
        _, body = self.call("GET", "/api/audio/elevenlabs/voices")
        self.assertEqual(body, {"available": False, "voices": []})

    def test_files_stream_refuses_relative_paths_and_non_media(self):
        status, body = self.call("GET", "/api/files/stream?path=notes/a.m4a")
        self.assertEqual((status, body["detail"]), (400, "Path must be absolute"))
        # Hermes reads the file before its suffix (`_managed_readable_file`, then the media check in
        # `_managed_file_response`), so only a file that exists is refused as not media.
        status, body = self.call("GET", "/api/files/stream?path=/home/me/notes.txt")
        self.assertEqual((status, body["detail"]), (404, "File not found"))
        ws = self.socket("/api/ws")
        ws.sock.settimeout(10)
        ws.send({"jsonrpc": "2.0", "id": 1, "method": "session.create", "params": {}})
        session = None
        while session is None and (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("id") == 1:
                session = message["result"]["session_id"]
        text = base64.b64encode(b"Shopping: milk, eggs.").decode()
        ws.send({"jsonrpc": "2.0", "id": 2, "method": "file.attach",
                 "params": {"session_id": session, "name": "notes.txt", "data_url": f"data:text/plain;base64,{text}"}})
        attached = None
        while attached is None and (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("id") == 2:
                attached = message["result"]["path"]
        status, body = self.call("GET", f"/api/files/stream?path={attached}")
        self.assertEqual((status, body["detail"]), (415, "Unsupported media type"))
        status, body = self.call("GET", "/api/files/stream?path=/home/me/missing.m4a")
        self.assertEqual((status, body["detail"]), (404, "File not found"))

    # ------------------------------------------------------------ speak-stream

    def test_speak_stream_reads_each_sentence_as_pcm(self):
        ws = self.socket("/api/audio/speak-stream?profile=researcher")
        self.assertEqual(ws.status, 101)
        ws.send({"text": "The backups finished at three."})
        ws.send({"done": True})
        messages = ws.messages()
        self.assertEqual(messages[0], {"type": "start", "sample_rate": 24000, "channels": 1})
        self.assertEqual(messages[-1], {"type": "end"})
        pcm = b"".join(m for m in messages if isinstance(m, bytes))
        # About 65 ms a character, int16 at 24 kHz.
        self.assertAlmostEqual(len(pcm) / 2 / 24000, 0.065 * len("The backups finished at three."), delta=0.1)
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual([(s["text"], s["profile"]) for s in turns["spoken"]], [("The backups finished at three.", "researcher")])

    def test_speak_stream_stops_on_stop(self):
        ws = self.socket("/api/audio/speak-stream")
        ws.send({"text": "A long sentence that takes a few seconds to say out loud, at least four of them."})
        ws.sock.settimeout(10)
        self.assertEqual(ws.recv()["type"], "start")
        ws.send({"stop": True})
        started = time.time()
        rest = ws.messages()
        self.assertLess(time.time() - started, 2, "it carried on after stop")
        self.assertNotIn({"type": "end"}, rest)

    def test_speak_stream_says_fallback_when_the_voice_cant(self):
        self.switch(tts="fallback")
        ws = self.socket("/api/audio/speak-stream")
        ws.send({"text": "Hi."})
        self.assertEqual(ws.messages(), [{"type": "fallback"}])

    def say(self, text="Hi there."):
        ws = self.socket("/api/audio/speak-stream")
        ws.send({"text": text})
        ws.send({"done": True})
        return ws

    def test_fail_nth_falls_back_on_that_sentence_only(self):
        state = self.switch(tts="fail-nth", n=2)
        self.assertEqual((state["n"], state["tts_streams"]), (2, 0))
        kinds = []
        for _ in range(3):
            messages = self.say().messages()
            kinds.append([m["type"] for m in messages if isinstance(m, dict)])
        self.assertEqual(kinds, [["start", "end"], ["fallback"], ["start", "end"]])

    def test_stall_says_start_and_then_nothing_until_the_app_leaves(self):
        self.switch(tts="stall")
        ws = self.say()
        ws.sock.settimeout(10)
        self.assertEqual(ws.recv()["type"], "start")
        ws.sock.settimeout(1.5)
        waited = time.time()
        # Nothing more while it holds the socket open: the read times out, no close frame.
        self.assertIsNone(ws.recv())
        self.assertGreater(time.time() - waited, 1.4)
        self.assertIsNone(getattr(ws, "close_code", None))

    def test_error_sends_an_error_frame_and_closes(self):
        self.switch(tts="error")
        ws = self.say()
        self.assertEqual(ws.messages(), [{"type": "error", "message": "Speech synthesis failed"}])
        self.assertEqual(ws.close_code, 1011)

    def test_empty_says_start_and_end_with_no_audio(self):
        self.switch(tts="empty")
        messages = self.say("The backups finished at three.").messages()
        self.assertEqual(messages, [{"type": "start", "sample_rate": 24000, "channels": 1}, {"type": "end"}])

    def test_pcm_before_start_sends_audio_first_and_loses_none(self):
        self.switch(tts="pcm-before-start")
        messages = self.say("The backups finished at three.").messages()
        self.assertIsInstance(messages[0], bytes)
        self.assertEqual(messages[1]["type"], "start")
        self.assertEqual(messages[-1], {"type": "end"})
        pcm = b"".join(m for m in messages if isinstance(m, bytes))
        self.assertAlmostEqual(len(pcm) / 2 / 24000, 0.065 * len("The backups finished at three."), delta=0.1)

    def test_close_no_end_speaks_then_closes_without_end(self):
        self.switch(tts="close-no-end")
        ws = self.say()
        messages = ws.messages()
        self.assertEqual(messages[0]["type"], "start")
        self.assertTrue(any(isinstance(m, bytes) for m in messages))
        self.assertNotIn({"type": "end"}, messages)
        self.assertEqual(ws.close_code, 1011)

    def test_ogg_speak_falls_back_and_answers_ogg_that_does_not_decode(self):
        self.switch(tts="ogg-speak")
        self.assertEqual(self.say().messages(), [{"type": "fallback"}])
        status, body = self.call("POST", "/api/audio/speak", {"text": "Hi."})
        self.assertEqual((status, body["mime_type"]), (200, "audio/ogg"))
        self.assertTrue(body["data_url"].startswith("data:audio/ogg;base64,"))

    def test_an_unknown_tts_mode_is_ignored(self):
        self.assertEqual(self.switch(tts="nonsense")["tts"], "stream")

    def test_sockets_without_the_token_are_closed(self):
        ws = self.socket("/api/audio/speak-stream", token=None)
        self.assertEqual(ws.messages(), [])
        self.assertEqual(ws.close_code, 1008)

    # ------------------------------------------------------------ transcribe-stream

    def test_transcribe_stream_refuses_without_live_stt(self):
        ws = self.socket("/api/audio/transcribe-stream")
        self.assertEqual(ws.messages(), [{"type": "error", "message": "no live STT for the configured provider"}])

    def test_transcribe_stream_hears_partials_then_the_final(self):
        self.switch(stt_streaming=True, transcript="What's on my calendar today?")
        ws = self.socket("/api/audio/transcribe-stream")
        ws.send({"sample_rate": 16000})
        # Two seconds of silence in 100 ms chunks.
        for _ in range(20):
            ws.send_binary(bytes(3200))
        ws.send({"eos": True})
        messages = ws.messages()
        partials = [m["text"] for m in messages if m.get("type") == "partial"]
        self.assertGreaterEqual(len(partials), 3)
        self.assertTrue(all(b.startswith(a) for a, b in zip(partials, partials[1:])), "each partial carries everything so far")
        self.assertEqual(messages[-1], {"type": "final", "transcript": "What's on my calendar today?", "provider": "openai"})
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual(turns["live"], [{"sample_rate": 16000, "bytes": 64000, "ended": "final"}])

    def test_transcribe_stream_reports_a_dropped_provider_after_eos(self):
        self.switch(stt_streaming=True, transcript="Allow once.", stt_live_fail="live transcription failed: connection reset")
        ws = self.socket("/api/audio/transcribe-stream")
        ws.send({"sample_rate": 16000})
        ws.send_binary(bytes(3200))
        ws.send({"eos": True})
        messages = ws.messages()
        self.assertEqual(messages[-1], {"type": "error", "message": "live transcription failed: connection reset"})
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual(turns["live"][0]["ended"], "failed")

    def test_transcribe_stream_closes_without_a_word_when_the_rate_is_missing(self):
        self.switch(stt_streaming=True, transcript="Hi.")
        ws = self.socket("/api/audio/transcribe-stream")
        ws.send_binary(bytes(3200))
        self.assertEqual(ws.messages(), [])
        ws = self.socket("/api/audio/transcribe-stream")
        ws.send({"sample_rate": 4000})
        self.assertEqual(ws.messages(), [])

    # ------------------------------------------------------------ JSON-RPC

    def test_prompt_submit_keeps_the_voice_fields(self):
        created = self.rpc("session.create", {})
        self.assertIn("result", created, created)
        session = created["result"]["session_id"]
        answer = self.rpc("prompt.submit", {"session_id": session, "text": "Check the NAS.", "voice_turn": True,
                                            "surface": "voice-live", "voice_context": "User: hi", "interrupted": True})
        self.assertIn("user_row_id", answer["result"], answer)
        _, turns = self.call("GET", "/api/mock/audio/turns")
        turn = turns["turns"][-1]
        self.assertEqual((turn["text"], turn["voice_turn"], turn["surface"], turn["voice_context"], turn["interrupted"]),
                         ("Check the NAS.", True, "voice-live", "User: hi", True))

    def test_an_audio_digest_is_a_long_voice_message(self):
        ws = self.socket("/api/ws")
        ws.sock.settimeout(20)
        ws.send({"jsonrpc": "2.0", "id": 1, "method": "session.create", "params": {"profile": "researcher"}})
        session = None
        while session is None and (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("id") == 1:
                session = message["result"]["session_id"]
        ws.send({"jsonrpc": "2.0", "id": 2, "method": "prompt.submit",
                 "params": {"session_id": session, "text": "Send me the roundup as an audio digest."}})
        reply = None
        while reply is None and (message := ws.recv()) is not None:
            if isinstance(message, dict) and message.get("method") == "event" and message["params"]["type"] == "message.complete":
                reply = message["params"]["payload"]["text"]
        self.assertTrue(reply and reply.startswith("[[audio_as_voice]]\nMEDIA:"), reply)
        path = reply.split("\n")[1][len("MEDIA:"):]
        self.assertTrue(path.endswith(".wav"), path)
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}/api/files/stream?path={path}")
        request.add_header("X-Hermes-Session-Token", TOKEN)
        with urllib.request.urlopen(request, timeout=10) as response:
            self.assertEqual(response.headers["Content-Type"], "audio/wav")
            with wave.open(io.BytesIO(response.read())) as clip:
                self.assertGreater(clip.getnframes() / clip.getframerate(), 15)

    def test_the_wake_word_refuses_until_enabled_and_checks_feeds(self):
        started = self.rpc("wake.start", {"surface": "gui", "client_capture": True})["result"]
        self.assertEqual((started["started"], started["reason"]), (False, "disabled"))
        started = self.rpc("wake.start", {"surface": "gui", "client_capture": True, "persist": True})["result"]
        self.assertTrue(started["started"])
        self.assertEqual(self.rpc("wake.status")["result"]["owned_by_caller"], True)
        bad = self.rpc("wake.feed", {"pcm": base64.b64encode(bytes(2560)).decode(), "sample_rate": 48000})
        self.assertEqual(bad["error"]["code"], 4001)
        fed = self.rpc("wake.feed", {"pcm": base64.b64encode(bytes(2560)).decode(), "sample_rate": 16000})
        self.assertIn("result", fed, fed)
        self.assertTrue(self.rpc("wake.stop")["result"]["stopped"])


ENGINES = ("gpt-live", "grok-live", "gemini-live", "elevenlabs-live")
OFFER = "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n"
GREETING = "Hey, what can I do?"
NO_ENGINE = "no realtime voice credential (OpenAI, xAI or Gemini)"
REASONS = {
    "gpt-live": "no OpenAI API key (set OPENAI_API_KEY or voice.gpt_live.api_key)",
    "grok-live": "Sign in with your xAI account (SuperGrok / X Premium+) or add an xAI API key",
    "gemini-live": "no Gemini API key (set GEMINI_API_KEY, GOOGLE_API_KEY, or voice.gemini_live.api_key)",
    "elevenlabs-live": "no ElevenLabs API key (set ELEVENLABS_API_KEY or voice.elevenlabs_live.api_key)",
}
ASIDE_SHAPE = "voice_aside must be {spoken: bool, mode: 'live' | 'chained'}"
ASIDE_MODE = "voice_aside.mode must be 'live' or 'chained'"
VENDOR_NAMES = {"grok-live": "grok", "elevenlabs-live": "elevenlabs", "gemini-live": "gemini"}


class LiveVoice(Backend):
    """Live voice calls as Hermes v1.0.4 answers them, and the vendors' sockets on the mock."""

    # ------------------------------------------------------------ helpers

    def session(self, engine, **body):
        status, answer = self.call("POST", "/api/audio/voice-live/session", dict(body, engine=engine))
        self.assertEqual(status, 200, answer)
        return answer

    def vendor(self, engine, token, protocols=None):
        path = f"/api/mock/voice-vendor/{VENDOR_NAMES[engine]}"
        if protocols is None:
            protocols = {"grok-live": [f"xai-client-secret.{token}"],
                         "elevenlabs-live": ["realtime", f"openai-insecure-api-key.{token}"],
                         "gemini-live": []}[engine]
        if engine == "gemini-live" and token:
            path += f"?access_token={token}"
        headers = [("Sec-WebSocket-Protocol", ", ".join(protocols))] if protocols else []
        opened = Socket(self.port, path, headers)
        self.addCleanup(opened.close)
        opened.sock.settimeout(10)
        return opened

    def until(self, ws, match, limit=400):
        """Messages up to and including the first that matches."""
        seen = []
        for _ in range(limit):
            message = ws.recv()
            if message is None:
                self.fail(f"the socket closed first; last messages: {seen[-4:]}")
            seen.append(message)
            if match(message):
                return seen
        self.fail(f"no match in {limit} messages")

    def say(self, ws, text):
        """What the person says, as a user text item: the mock hears it like speech."""
        ws.send({"type": "conversation.item.create",
                 "item": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": text}]}})

    def vendor_records(self):
        _, state = self.call("GET", "/api/mock/voice-live")
        return state["vendor"]

    # ------------------------------------------------------------ status

    def test_status_lists_every_engine_and_auto_takes_the_first_ready(self):
        body = self.status()
        self.assertEqual((body["ok"], body["selected"], body["mode"], body["available"], body["reason"], body["greeting"]),
                         (True, "chained", "chained", True, None, True))
        self.assertEqual(sorted(body["engines"]), sorted(ENGINES))
        self.assertEqual(body["engines"]["gpt-live"], {"available": True, "reason": None, "model": "gpt-live-1.1",
                                                       "voice": "cedar", "auth": "auto",
                                                       "credentials": {"subscription": False, "api_key": True, "nous": False},
                                                       "source": "OpenAI API key"})
        self.assertEqual(body["engines"]["grok-live"], {"available": False, "reason": REASONS["grok-live"],
                                                        "model": "grok-voice-latest", "voice": "ara", "auth": "auto",
                                                        "credentials": {"subscription": False, "api_key": False},
                                                        "source": None})
        self.assertEqual(body["engines"]["gemini-live"], {"available": False, "reason": REASONS["gemini-live"],
                                                          "model": "gemini-3.8-live", "voice": "Kore",
                                                          "credentials": {"subscription": False, "api_key": False},
                                                          "source": None})
        self.assertEqual(body["engines"]["elevenlabs-live"], {"available": False, "reason": REASONS["elevenlabs-live"],
                                                              "model": "eleven_realtime_v1_mini", "voice": "brian",
                                                              "credentials": {"subscription": False, "api_key": False},
                                                              "source": None})
        self.live(mode="auto")
        body = self.status()
        self.assertEqual((body["selected"], body["mode"], body["available"], body["model"], body["voice"]),
                         ("auto", "gpt-live", True, "gpt-live-1.1", "cedar"))
        self.switch(key=False)
        body = self.status()
        self.assertEqual((body["mode"], body["available"], body["reason"]), ("chained", False, NO_ENGINE))
        self.assertEqual(body["engines"]["gpt-live"]["reason"], REASONS["gpt-live"])
        status, _ = self.call("PUT", "/api/env", {"key": "GEMINI_API_KEY", "value": "gm-test-not-real"})
        self.assertEqual(status, 200)
        body = self.status()
        self.assertEqual((body["mode"], body["available"], body["model"], body["voice"]),
                         ("gemini-live", True, "gemini-3.8-live", "Kore"))
        # Grok comes before Gemini; signing in to xAI is enough.
        self.switch(xai_oauth=True)
        self.assertEqual(self.status()["mode"], "grok-live")
        # Auto never picks ElevenLabs, as upstream.
        self.live(engines={"grok-live": {"available": False}, "gemini-live": {"available": False},
                           "elevenlabs-live": {"available": True}})
        body = self.status()
        self.assertEqual((body["mode"], body["available"], body["reason"]), ("chained", False, NO_ENGINE))
        self.live(mode="elevenlabs-live")
        body = self.status()
        self.assertEqual((body["selected"], body["mode"], body["available"], body["voice"]),
                         ("elevenlabs-live", "elevenlabs-live", True, "brian"))

    def test_status_switches_set_auth_reasons_greeting_and_failure(self):
        self.live(mode="grok-live", greeting=False,
                  engines={"grok-live": {"auth": "subscription", "reason": "Your SuperGrok plan has no voice minutes left"}})
        body = self.status()
        self.assertEqual((body["selected"], body["mode"], body["available"], body["reason"], body["greeting"]),
                         ("grok-live", "grok-live", False, "Your SuperGrok plan has no voice minutes left", False))
        self.assertEqual(body["engines"]["grok-live"]["auth"], "subscription")
        self.live(engines={"grok-live": {"available": True}})
        body = self.status()
        self.assertEqual((body["available"], body["reason"]), (True, None))
        self.live(status_fail=True)
        status, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertEqual((status, body), (500, {"detail": "Voice live status failed"}))
        for settings in ({"engines": {"siri-live": {}}}, {"release_outcome": "maybe"}, {"vendor_close": "explode"}):
            status, _ = self.call("POST", "/api/mock/voice-live", settings)
            self.assertEqual(status, 400, settings)
        _, state = self.call("GET", "/api/mock/voice-live")
        self.assertEqual((state["mode"], state["status_fail"], state["greeting"]), ("grok-live", True, False))
        # A missing profile is refused before anything else, as upstream.
        status, body = self.call("GET", "/api/audio/voice-live/status?profile=nobody")
        self.assertEqual((status, body["detail"]), (404, "Profile 'nobody' does not exist."))
        self.call("POST", "/api/mock/audio/reset", {})
        self.assertEqual(self.status()["selected"], "chained")

    # ------------------------------------------------------------ session

    def test_gpt_live_answers_an_offer_with_greeting_protocol_release_and_fallback(self):
        status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": "gpt-live", "sdp": OFFER.rstrip()})
        self.assertEqual((status, body["detail"]), (502, "failed to unmarshal SDP: EOF"))
        status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": "gpt-live"})
        self.assertEqual((status, body["detail"]), (400, "An SDP offer is required"))
        answer = self.session("gpt-live", sdp=OFFER, history=[])
        self.assertEqual(sorted(answer), ["engine", "greeting", "ok", "session", "transport"])
        self.assertEqual((answer["engine"], answer["greeting"], answer["transport"]["type"]), ("gpt-live", GREETING, "webrtc"))
        self.assertTrue(answer["session"]["id"].startswith("sess_mock_"))
        self.assertTrue(answer["transport"]["sdp"].startswith("v=0\r\n") and answer["transport"]["sdp"].endswith("\r\n"))
        self.live(protocol="frameless_bidi", release_id=True, greeting=False,
                  auth_fallback={"reason": "quota", "from": "subscription", "to": "api_key"})
        answer = self.session("gpt-live", sdp=OFFER)
        self.assertEqual((answer["protocol"], answer["greeting"]), ("frameless_bidi", ""))
        self.assertTrue(answer["release_id"].startswith("rel_mock_"))
        self.assertEqual(answer["auth_fallback"], {"reason": "quota", "status": 429, "detail": "voice allowance used up",
                                                   "from": "subscription", "to": "api_key"})
        self.live(release_id="rel_fixed", protocol=None, auth_fallback=None)
        answer = self.session("gpt-live", sdp=OFFER)
        self.assertEqual(answer["release_id"], "rel_fixed")
        self.assertNotIn("protocol", answer)
        self.assertNotIn("auth_fallback", answer)
        # gpt-live is the engine when none is named, as in Hermes's request model.
        status, answer = self.call("POST", "/api/audio/voice-live/session", {"sdp": OFFER})
        self.assertEqual((status, answer["engine"]), (200, "gpt-live"))

    def test_session_errors_come_in_hermes_shapes_for_every_engine(self):
        missing = {
            "gpt-live": "GPT-Live needs an OpenAI API key (OPENAI_API_KEY or voice.gpt_live.api_key)",
            "grok-live": "Grok Voice needs an xAI credential: " + REASONS["grok-live"],
            "gemini-live": "Gemini Live needs a Gemini API key (set GEMINI_API_KEY, GOOGLE_API_KEY, or "
                           "voice.gemini_live.api_key)",
            "elevenlabs-live": "ElevenLabs needs an API key: " + REASONS["elevenlabs-live"],
        }
        rejected = {"gpt-live": ("GPT-Live", "OpenAI", "OPENAI_API_KEY"), "grok-live": ("Grok Voice", "xAI", "XAI_API_KEY"),
                    "gemini-live": ("Gemini Live", "Gemini", "GEMINI_API_KEY"),
                    "elevenlabs-live": ("ElevenLabs", "ElevenLabs", "ELEVENLABS_API_KEY")}
        failed = {
            "gpt-live": "GPT-Live: could not reach OpenAI (timed out). Check your connection and try again.",
            "grok-live": "xAI returned no realtime client secret",
            "gemini-live": "Gemini did not return an ephemeral session token.",
            "elevenlabs-live": "ElevenLabs refused the realtime session (429): too many concurrent sessions",
        }
        self.switch(key=False)
        for engine in ENGINES:
            status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": engine, "sdp": OFFER})
            self.assertEqual((status, body["detail"]), (503, missing[engine]), engine)
        self.live(engines={engine: {"available": True} for engine in ENGINES})
        for engine in ENGINES:
            self.live(session_error={engine: "rejected"})
            status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": engine, "sdp": OFFER})
            name, vendor, key = rejected[engine]
            self.assertEqual((status, body["detail"]["kind"], body["detail"]["key"]), (502, "api_key_rejected", key))
            self.assertEqual(body["detail"]["message"], f"{name}: {vendor} rejected the API key (401: invalid key). "
                                                        f"Replace {key} in Settings → Providers → API keys.")
            self.live(session_error={engine: "failed"})
            status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": engine, "sdp": OFFER})
            self.assertEqual((status, body["detail"]), (502, failed[engine]), engine)
            self.live(session_error={engine: "missing"})
            status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": engine, "sdp": OFFER})
            self.assertEqual((status, body["detail"]), (503, missing[engine]), engine)
        self.live(session_error={})
        status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": "siri-live"})
        self.assertEqual((status, body["detail"]), (400, "unknown live voice engine: 'siri-live'"))
        status, body = self.call("POST", "/api/audio/voice-live/session", {"engine": "grok-live", "profile": "nobody"})
        self.assertEqual((status, body["detail"]), (404, "Profile 'nobody' does not exist."))

    def test_socket_engines_get_a_token_and_the_vendor_address(self):
        self.live(engines={engine: {"available": True} for engine in ENGINES},
                  auth_fallback={"reason": "refused", "from": "subscription", "to": "api_key"})
        now = time.time()
        grok = self.session("grok-live", voice="rex", history=[])
        self.assertEqual(sorted(grok), sorted(["token", "expires_at", "url", "model", "voice", "session_update",
                                               "auth_fallback", "engine", "greeting"]))
        self.assertEqual(grok["url"], f"ws://127.0.0.1:{self.port}/api/mock/voice-vendor/grok?model=grok-voice-latest")
        self.assertEqual((grok["engine"], grok["voice"], grok["greeting"]), ("grok-live", "rex", GREETING))
        self.assertTrue(now + 290 <= grok["expires_at"] <= now + 310)
        update = grok["session_update"]
        self.assertEqual((update["type"], update["session"]["voice"]), ("session.update", "rex"))
        self.assertEqual([tool["name"] for tool in update["session"]["tools"]], ["ask_hermes", "steer_hermes", "cancel_hermes"])
        self.assertEqual(update["session"]["audio"]["input"]["format"]["rate"], 16000)
        self.assertEqual(update["session"]["turn_detection"], {"type": "server_vad", "silence_duration_ms": 700})
        self.assertEqual((grok["auth_fallback"]["reason"], grok["auth_fallback"]["status"]), ("refused", 403))
        eleven = self.session("elevenlabs-live")
        self.assertEqual(sorted(eleven), sorted(["token", "expires_at", "url", "model", "voice", "session_update",
                                                 "engine", "greeting"]))
        self.assertEqual(eleven["url"], f"ws://127.0.0.1:{self.port}/api/mock/voice-vendor/elevenlabs")
        self.assertEqual(eleven["session_update"]["session"]["audio"]["output"]["format"]["rate"], 24000)
        self.assertEqual(eleven["session_update"]["session"]["turn_detection"], {"type": "semantic_vad"})
        gemini = self.session("gemini-live", model="gemini-2.5-flash-native-audio-latest", resume_handle="mock-resume-unknown")
        self.assertEqual(sorted(gemini), sorted(["token", "ws_url", "model", "voice", "expires_at", "resumed", "engine",
                                                 "greeting"]))
        self.assertEqual((gemini["ws_url"], gemini["model"], gemini["voice"], gemini["resumed"]),
                         (f"ws://127.0.0.1:{self.port}/api/mock/voice-vendor/gemini",
                          "gemini-2.5-flash-native-audio-latest", "Kore", False))
        self.assertTrue(now + 1790 <= gemini["expires_at"] <= now + 1810)

    # ------------------------------------------------------------ release and Gemini models

    def test_release_reports_how_the_call_was_settled(self):
        self.live(release_id=True)
        first = self.session("gpt-live", sdp=OFFER)["release_id"]
        status, body = self.call("POST", "/api/audio/voice-live/release", {"engine": "gpt-live", "release_id": first})
        self.assertEqual((status, body), (200, {"ok": True, "outcome": "confirmed", "usage": {"seconds": 42, "credits": 0.035}}))
        _, body = self.call("POST", "/api/audio/voice-live/release", {"engine": "gpt-live", "release_id": first})
        self.assertEqual((body["outcome"], body["usage"]), ("unconfirmed", None))
        self.live(release_outcome="handed_off")
        second = self.session("gpt-live", sdp=OFFER)["release_id"]
        _, body = self.call("POST", "/api/audio/voice-live/release", {"engine": "gpt-live", "release_id": second})
        self.assertEqual(body["outcome"], "handed_off")
        self.assertIsNotNone(body["usage"])
        _, body = self.call("POST", "/api/audio/voice-live/release", {"engine": "grok-live", "release_id": "anything"})
        self.assertEqual(body, {"ok": True, "outcome": "unknown", "usage": None})
        status, body = self.call("POST", "/api/audio/voice-live/release", {"engine": "siri-live", "release_id": "x"})
        self.assertEqual((status, body["detail"]), (400, "unknown live voice engine: 'siri-live'"))
        _, state = self.call("GET", "/api/mock/voice-live")
        self.assertEqual([(r["engine"], r["release_id"], r["outcome"]) for r in state["releases"]],
                         [("gpt-live", first, "confirmed"), ("gpt-live", first, "unconfirmed"),
                          ("gpt-live", second, "handed_off"), ("grok-live", "anything", "unknown")])

    def test_gemini_models_need_a_key_and_can_fail(self):
        status, body = self.call("GET", "/api/audio/voice-live/gemini/models")
        self.assertEqual((status, body), (200, {"ok": True, "available": False, "models": [], "default": "gemini-3.8-live"}))
        self.call("PUT", "/api/env", {"key": "GEMINI_API_KEY", "value": "gm-test-not-real"})
        _, body = self.call("GET", "/api/audio/voice-live/gemini/models")
        self.assertEqual((body["available"], [row["id"] for row in body["models"]], body["default"]),
                         (True, ["gemini-3.8-live", "gemini-2.5-flash-native-audio-latest"], "gemini-3.8-live"))
        self.assertEqual(set(body["models"][0]), {"id", "label", "description", "conversational"})
        self.live(gemini_models="empty")
        _, body = self.call("GET", "/api/audio/voice-live/gemini/models")
        self.assertEqual((body["available"], body["models"]), (True, []))
        self.live(gemini_models="fail")
        status, body = self.call("GET", "/api/audio/voice-live/gemini/models")
        self.assertEqual(status, 502)
        self.assertIn("Gemini", body["detail"])
        status, _ = self.call("GET", "/api/audio/voice-live/gemini/models?profile=nobody")
        self.assertEqual(status, 404)

    def test_legacy_hermes_answers_gpt_live_only(self):
        self.live(legacy=True)
        body = self.status()
        self.assertEqual(sorted(body), ["available", "mode", "model", "ok", "reason", "voice"])
        self.assertEqual((body["mode"], body["model"], body["voice"]), ("chained", "gpt-live-1", "marin"))
        status, answer = self.call("POST", "/api/audio/voice-live/session", {"sdp": "v=0", "engine": "grok-live"})
        self.assertEqual((status, answer["transport"]["type"]), (200, "webrtc"))
        self.assertNotIn("engine", answer)
        for method, path in (("POST", "/api/audio/voice-live/release"), ("GET", "/api/audio/voice-live/gemini/models")):
            status, body = self.call(method, path, {"engine": "gpt-live", "release_id": "x"} if method == "POST" else None)
            self.assertEqual((status, body), (404, {"detail": "Not Found"}), path)
        _, config = self.call("GET", "/api/config")
        self.assertEqual(config["voice"], {"gpt_live": {"voice": "marin"}})

    # ------------------------------------------------------------ the vendors' sockets

    def test_vendor_sockets_refuse_a_token_they_did_not_mint(self):
        self.live(engines={engine: {"available": True} for engine in ENGINES})
        grok = self.session("grok-live")["token"]
        eleven = self.session("elevenlabs-live")["token"]
        self.assertEqual(self.vendor("grok-live", "mock-grok-nope").status, 401)
        self.assertEqual(self.vendor("elevenlabs-live", grok).status, 401)
        # ElevenLabs reads its token only next to the realtime subprotocol.
        self.assertEqual(self.vendor("elevenlabs-live", eleven, [f"openai-insecure-api-key.{eleven}"]).status, 401)
        self.assertEqual(self.vendor("gemini-live", "").status, 401)
        bearer = Socket(self.port, "/api/mock/voice-vendor/grok", [("Authorization", f"Bearer {grok}")])
        self.addCleanup(bearer.close)
        self.assertEqual(bearer.status, 101)
        self.assertNotIn("Sec-WebSocket-Protocol", bearer.head)

    def test_grok_hears_speech_asks_hermes_and_says_what_it_is_told(self):
        self.switch(xai_oauth=True)
        answer = self.session("grok-live")
        ws = self.vendor("grok-live", answer["token"])
        self.assertEqual(ws.status, 101)
        self.assertIn(f"Sec-WebSocket-Protocol: xai-client-secret.{answer['token']}\r\n", ws.head)
        self.assertEqual(ws.recv()["type"], "session.created")
        ws.send(answer["session_update"])
        self.assertEqual(ws.recv()["type"], "session.updated")
        silence = base64.b64encode(bytes(3200)).decode()  # 100 ms at 16 kHz
        for _ in range(15):
            ws.send({"type": "input_audio_buffer.append", "audio": silence})
        seen = self.until(ws, lambda m: m["type"] == "response.function_call_arguments.done")
        types = [m["type"] for m in seen]
        self.assertEqual(types[:3], ["input_audio_buffer.speech_started", "input_audio_buffer.speech_stopped",
                                     "input_audio_buffer.committed"])
        # Grok's guesses each hold the whole utterance so far.
        guesses = [m["transcript"] for m in seen if m["type"] == "conversation.item.input_audio_transcription.updated"]
        self.assertEqual(guesses, ["What's", "What's on", "What's on my", "What's on my calendar",
                                   "What's on my calendar today?"])
        heard = next(m["transcript"] for m in seen if m["type"] == "conversation.item.input_audio_transcription.completed")
        self.assertEqual(heard, guesses[-1])
        call = seen[-1]
        self.assertEqual((call["name"], json.loads(call["arguments"])), ("ask_hermes", {"request": heard}))
        self.assertEqual(ws.recv()["type"], "response.done")
        ws.send({"type": "conversation.item.create",
                 "item": {"type": "function_call_output", "call_id": call["call_id"], "output": "{\"status\": \"working\"}"}})
        ws.send({"type": "response.create"})
        seen = self.until(ws, lambda m: m["type"] == "response.done")
        self.assertEqual("".join(m["delta"] for m in seen if m["type"] == "response.output_audio_transcript.delta"), "On it.")
        frames = [base64.b64decode(m["delta"]) for m in seen if m["type"] == "response.output_audio.delta"]
        self.assertTrue(frames and all(len(frame) == 3200 for frame in frames))
        self.assertTrue(any(b"".join(frames)), "the voice speaks without a sound")
        self.assertEqual(seen[-1]["response"]["status"], "completed")
        # Grok says a force_message item at once.
        ws.send({"type": "conversation.item.create", "item": {"type": "force_message", "role": "assistant",
                                                              "content": [{"type": "output_text", "text": "Your 3 pm moved to 4."}]}})
        seen = self.until(ws, lambda m: m["type"] == "response.done")
        self.assertEqual("".join(m["delta"] for m in seen if m["type"] == "response.output_audio_transcript.delta"),
                         "Your 3 pm moved to 4.")
        record = self.vendor_records()[-1]
        self.assertEqual((record["engine"], record["audio_bytes"]), ("grok-live", 48000))
        kinds = [event["type"] for event in record["events"]]
        for kind in ("session.update", "tool_call", "function_call_output", "response.create", "force_message"):
            self.assertIn(kind, kinds)

    def test_a_preview_hears_the_voice_it_asked_for_on_every_socket_engine(self):
        """A voice preview (docs/voice.md §6): the voice it asks for, one sentence with sound, and a
        session the app ends itself, with the profile's own voice left as it was."""
        self.live(engines={engine: {"available": True} for engine in ENGINES})
        words = "Hi, this is how I sound."
        say = f"<system>Say this to the user now, word for word, then stop: {words}</system>"
        frames = {
            "grok-live": ("rex", {"type": "session.update", "session": {"voice": "rex"}}, [
                {"type": "conversation.item.create", "item": {"type": "force_message", "role": "assistant", "content": [
                    {"type": "output_text", "text": words}]}}]),
            "elevenlabs-live": ("voice-a", {"type": "session.update",
                                            "session": {"audio": {"output": {"voice": "voice-a"}}}}, [
                {"type": "conversation.item.create", "item": {"type": "message", "role": "user", "content": [
                    {"type": "input_text", "text": say}]}},
                {"type": "response.create"}]),
            "gemini-live": ("Puck", {"setup": {"model": "models/gemini-3.8-live", "generationConfig": {
                "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": "Puck"}}}}}}, [
                {"clientContent": {"turns": [{"role": "user", "parts": [
                    {"text": f"Read this out loud exactly as written, then stop: {words}"}]}], "turnComplete": True}}]),
        }
        before = self.status()["engines"]
        for engine, (voice, opening, sentence) in frames.items():
            ws = self.vendor(engine, self.session(engine, voice=voice, no_search=True)["token"])
            if engine != "gemini-live":
                self.assertEqual(ws.recv()["type"], "session.created")
            ws.send(opening)
            confirmed = ws.recv()
            self.assertTrue(confirmed.get("type") == "session.updated" or "setupComplete" in confirmed, confirmed)
            for frame in sentence:
                ws.send(frame)
            seen = self.until(ws, lambda m: m.get("type") == "response.done"
                              or m.get("serverContent", {}).get("turnComplete"))
            sound = b"".join(
                base64.b64decode(m["delta"]) for m in seen if m.get("type") == "response.output_audio.delta") + b"".join(
                base64.b64decode(m["serverContent"]["modelTurn"]["parts"][0]["inlineData"]["data"])
                for m in seen if "modelTurn" in m.get("serverContent", {}))
            self.assertTrue(any(sound), f"{engine} said the sentence without a sound")
            ws.close()
            record = None
            for _ in range(50):
                record = self.vendor_records()[-1]
                if record["closed"]:
                    break
                time.sleep(0.05)
            self.assertEqual((record["engine"], record["closed"]), (engine, "client"))
            self.assertEqual(record["events"][0]["voice"], voice)
            self.assertIn({"type": "reply", "text": words}, record["events"])
        self.assertEqual({engine: row["voice"] for engine, row in self.status()["engines"].items()},
                         {engine: row["voice"] for engine, row in before.items()})

    def test_a_session_can_take_its_time(self):
        self.live(engines={"grok-live": {"available": True}}, session_delay=0.4)
        started = time.monotonic()
        self.session("grok-live")
        self.assertGreaterEqual(time.monotonic() - started, 0.4)

    def test_a_list_of_utterances_is_heard_one_after_another(self):
        self.live(engines={"elevenlabs-live": {"available": True}}, heard=["Good morning.", "How are you?"])
        answer = self.session("elevenlabs-live")
        ws = self.vendor("elevenlabs-live", answer["token"])
        ws.recv()
        second = base64.b64encode(bytes(48000)).decode()  # 1 s at 24 kHz
        completed = "conversation.item.input_audio_transcription.completed"
        for count, words in ((2, "Good morning."), (5, "How are you?")):
            for _ in range(count):
                ws.send({"type": "input_audio_buffer.append", "audio": second})
            seen = self.until(ws, lambda m: m["type"] == completed)
            self.assertEqual(seen[-1]["transcript"], words)
            self.assertEqual("".join(m["delta"] for m in seen
                                     if m["type"] == "conversation.item.input_audio_transcription.delta"), words)

    def test_elevenlabs_says_hermes_words_and_stops_when_cut_off(self):
        self.live(engines={"elevenlabs-live": {"available": True}})
        answer = self.session("elevenlabs-live")
        ws = self.vendor("elevenlabs-live", answer["token"])
        self.assertIn("Sec-WebSocket-Protocol: realtime\r\n", ws.head)
        self.assertEqual(ws.recv()["type"], "session.created")
        self.say(ws, "Steer it to the blue one instead")
        seen = self.until(ws, lambda m: m["type"] == "response.done")
        call = next(m for m in seen if m["type"] == "response.function_call_arguments.done")
        self.assertEqual((call["name"], json.loads(call["arguments"])),
                         ("steer_hermes", {"instruction": "Steer it to the blue one instead"}))
        self.say(ws, "Actually cancel that")
        seen = self.until(ws, lambda m: m["type"] == "response.done")
        self.assertEqual(next(m for m in seen if m["type"] == "response.function_call_arguments.done")["name"],
                         "cancel_hermes")
        words = "The blue one is booked for Friday at noon, and I added it to your calendar with a reminder."
        ws.send({"type": "conversation.item.create", "item": {"type": "message", "role": "user", "content": [
            {"type": "input_text", "text": f"<system>Say this to the user now, word for word, then stop: {words}</system>"}]}})
        ws.send({"type": "response.create"})
        seen = self.until(ws, lambda m: m["type"] == "response.output_audio.delta")
        self.assertEqual(len(base64.b64decode(seen[-1]["delta"])), 4800)  # 100 ms at 24 kHz
        item = seen[-1]["item_id"]
        ws.send({"type": "conversation.item.truncate", "item_id": item, "content_index": 0, "audio_end_ms": 100})
        seen = self.until(ws, lambda m: m["type"] == "response.done")
        truncated = next(m for m in seen if m["type"] == "conversation.item.truncated")
        self.assertEqual((truncated["item_id"], truncated["audio_end_ms"]), (item, 100))
        self.assertEqual(seen[-1]["response"]["status"], "cancelled")
        said = "".join(m["delta"] for m in seen if m["type"] == "response.output_audio_transcript.delta")
        self.assertTrue(words.startswith(said.strip()) and len(said) < len(words), said)
        events = self.vendor_records()[-1]["events"]
        self.assertIn({"type": "say", "text": words}, events)

    def test_gemini_sets_up_calls_tools_hears_results_and_resumes_after_go_away(self):
        self.live(engines={"gemini-live": {"available": True}})
        answer = self.session("gemini-live")
        ws = self.vendor("gemini-live", answer["token"])
        ws.send({"realtimeInput": {"text": "hello"}})
        self.assertEqual(ws.messages(timeout=5), [])
        self.assertEqual(ws.close_code, 1007)
        ws = self.vendor("gemini-live", answer["token"])
        ws.send({"setup": {"model": "models/gemini-3.8-live", "sessionResumption": {}}})
        self.assertEqual(ws.recv(), {"setupComplete": {}})
        self.assertTrue(ws.recv()["sessionResumptionUpdate"]["newHandle"].startswith("mock-resume-"))
        ws.send({"realtimeInput": {"text": "Find my notes from Monday"}})
        seen = self.until(ws, lambda m: "toolCall" in m)
        heard = "".join(m["serverContent"]["inputTranscription"]["text"] for m in seen
                        if "inputTranscription" in m.get("serverContent", {}))
        self.assertEqual(heard, "Find my notes from Monday")
        call = seen[-1]["toolCall"]["functionCalls"][0]
        self.assertEqual((call["name"], call["args"]), ("ask_hermes", {"request": "Find my notes from Monday"}))
        ws.send({"toolResponse": {"functionResponses": [{"id": call["id"], "name": "ask_hermes",
                                                         "response": {"status": "working"}, "scheduling": "SILENT"}]}})
        ws.send({"clientContent": {"turns": [{"role": "user", "parts": [{"text": "[Task result] Your notes are in Drafts."}]}],
                                   "turnComplete": True}})
        seen = self.until(ws, lambda m: m.get("serverContent", {}).get("turnComplete"))
        said = "".join(m["serverContent"]["outputTranscription"]["text"] for m in seen
                       if "outputTranscription" in m.get("serverContent", {}))
        self.assertEqual(said, "Your notes are in Drafts.")
        parts = [m["serverContent"]["modelTurn"]["parts"][0]["inlineData"] for m in seen if "modelTurn" in m.get("serverContent", {})]
        self.assertTrue(parts and all(p["mimeType"] == "audio/pcm;rate=24000" for p in parts))
        ws.send({"realtimeInput": {"text": "Go away for now"}})
        seen = self.until(ws, lambda m: "goAway" in m)
        handle = ws.recv()["sessionResumptionUpdate"]["newHandle"]
        self.assertEqual(ws.messages(timeout=5), [])
        self.assertEqual(ws.close_code, 1000)
        self.assertTrue(self.session("gemini-live", resume_handle=handle)["resumed"])
        events = self.vendor_records()[-1]["events"]
        self.assertIn({"type": "toolResponse", "id": call["id"], "name": "ask_hermes", "scheduling": "SILENT"}, events)
        self.assertEqual(self.vendor_records()[-1]["closed"], "go_away")

    def test_quiet_finished_notes_do_not_interrupt_spoken_results(self):
        self.live(engines={engine: {"available": True} for engine in ENGINES})
        # Grok: force_message immediately followed by a quiet <system> finished note.
        grok_ws = self.vendor("grok-live", self.session("grok-live")["token"])
        self.assertEqual(grok_ws.recv()["type"], "session.created")
        grok_ws.send({"type": "conversation.item.create", "item": {
            "type": "force_message", "role": "assistant",
            "content": [{"type": "output_text", "text": "Your backups finished cleanly."}]}})
        grok_ws.send({"type": "conversation.item.create", "item": {
            "type": "message", "role": "user",
            "content": [{"type": "input_text", "text": "<system>Hermes finished the task.</system>"}]}})
        seen = self.until(grok_ws, lambda m: m["type"] == "response.done")
        self.assertEqual(seen[-1]["response"]["status"], "completed")
        self.assertEqual("".join(m["delta"] for m in seen if m["type"] == "response.output_audio_transcript.delta"),
                         "Your backups finished cleanly.")
        self.assertFalse(any(m["type"] == "input_audio_buffer.speech_started" for m in seen))
        self.assertIn({"type": "system_note", "text": "Hermes finished the task."}, self.vendor_records()[-1]["events"])

        # ElevenLabs: <system>Say this...</system> + response.create immediately followed by quiet <system> note.
        el_ws = self.vendor("elevenlabs-live", self.session("elevenlabs-live")["token"])
        self.assertEqual(el_ws.recv()["type"], "session.created")
        el_ws.send({"type": "conversation.item.create", "item": {
            "type": "message", "role": "user",
            "content": [{"type": "input_text",
                         "text": "<system>Say this to the user now, word for word, then stop: Backup size is 12 GB.</system>"}]}})
        el_ws.send({"type": "response.create"})
        el_ws.send({"type": "conversation.item.create", "item": {
            "type": "message", "role": "user",
            "content": [{"type": "input_text", "text": "<system>Hermes finished checking backups.</system>"}]}})
        seen = self.until(el_ws, lambda m: m["type"] == "response.done")
        self.assertEqual(seen[-1]["response"]["status"], "completed")
        self.assertEqual("".join(m["delta"] for m in seen if m["type"] == "response.output_audio_transcript.delta"),
                         "Backup size is 12 GB.")
        self.assertFalse(any(m["type"] == "input_audio_buffer.speech_started" for m in seen))
        self.assertIn({"type": "system_note", "text": "Hermes finished checking backups."},
                      self.vendor_records()[-1]["events"])

        # Resumed Gemini: [Task result] (turnComplete: true) immediately followed by [Task status] (turnComplete: false).
        g1 = self.vendor("gemini-live", self.session("gemini-live")["token"])
        g1.send({"setup": {"model": "models/gemini-3.8-live", "sessionResumption": {}}})
        self.assertEqual(g1.recv(), {"setupComplete": {}})
        g1.recv()  # initial handle
        g1.send({"realtimeInput": {"text": "Go away for now"}})
        self.until(g1, lambda m: "goAway" in m)
        handle = g1.recv()["sessionResumptionUpdate"]["newHandle"]
        g1.messages(timeout=5)
        resumed = self.session("gemini-live", resume_handle=handle)
        self.assertTrue(resumed["resumed"])
        g2 = self.vendor("gemini-live", resumed["token"])
        g2.send({"setup": {"model": "models/gemini-3.8-live", "sessionResumption": {"handle": handle}}})
        self.assertEqual(g2.recv(), {"setupComplete": {}})
        g2.recv()  # refreshed handle
        g2.send({"clientContent": {"turns": [{"role": "user", "parts": [{"text": "[Task result] All four drives are healthy."}]}],
                                   "turnComplete": True}})
        g2.send({"clientContent": {"turns": [{"role": "user", "parts": [{"text": "[Task status] Hermes finished the check."}]}],
                                   "turnComplete": False}})
        seen = self.until(g2, lambda m: m.get("serverContent", {}).get("turnComplete"))
        self.assertFalse(any(m.get("serverContent", {}).get("interrupted") for m in seen))
        self.assertFalse(any("inputTranscription" in m.get("serverContent", {}) for m in seen))
        said = "".join(m["serverContent"]["outputTranscription"]["text"] for m in seen
                       if "outputTranscription" in m.get("serverContent", {}))
        self.assertEqual(said, "All four drives are healthy.")
        self.assertIn({"type": "clientContent", "text": "[Task status] Hermes finished the check.", "turn_complete": False},
                      self.vendor_records()[-1]["events"])

    def test_vendor_sockets_end_calls_the_way_vendors_do(self):
        self.switch(xai_oauth=True)
        for words, code, how in (("Okay, hang up", 1000, "closed"), ("Drop the call", None, "drop"),
                                 ("We hit the time limit", 1000, "session_limit")):
            ws = self.vendor("grok-live", self.session("grok-live")["token"])
            ws.recv()
            self.say(ws, words)
            rest = ws.messages(timeout=5)
            self.assertEqual(ws.close_code, code, words)
            errors = [m for m in rest if m["type"] == "error"]
            if how == "session_limit":
                self.assertEqual(errors[0]["error"]["code"], "session_expired")
            else:
                self.assertEqual(errors, [])
            self.assertEqual(self.vendor_records()[-1]["closed"], how)
        self.live(vendor_close="closed", close_after=0.3)
        ws = self.vendor("grok-live", self.session("grok-live")["token"])
        started = time.time()
        self.assertEqual([m["type"] for m in ws.messages(timeout=5)], ["session.created"])
        self.assertEqual(ws.close_code, 1000)
        self.assertLess(time.time() - started, 3)

    # ------------------------------------------------------------ JSON-RPC

    def test_voice_asides_are_checked_and_kept(self):
        session = self.rpc("session.create", {})["result"]["session_id"]
        for aside, message in (({"spoken": "yes", "mode": "live"}, ASIDE_SHAPE), ("live", ASIDE_SHAPE),
                               ({"mode": "live"}, ASIDE_SHAPE), ({"spoken": True, "mode": "push"}, ASIDE_MODE),
                               ({"spoken": True}, ASIDE_MODE)):
            for method in ("prompt.submit", "session.redirect", "session.steer"):
                answer = self.rpc(method, {"session_id": session, "text": "Also check the garage.", "voice_aside": aside})
                self.assertEqual((answer.get("error") or {}).get("code"), 4002, (method, aside, answer))
                self.assertEqual(answer["error"]["message"], message)
        answer = self.rpc("prompt.submit", {"session_id": session, "text": "Also check the garage.", "surface": "voice-live",
                                            "voice_aside": {"spoken": True, "mode": "live"}})
        self.assertIn("result", answer, answer)
        _, turns = self.call("GET", "/api/mock/audio/turns")
        self.assertEqual(turns["turns"][-1]["voice_aside"], {"spoken": True, "mode": "live"})
        self.rpc("session.steer", {"session_id": session, "text": "Make it quick.",
                                   "voice_aside": {"spoken": False, "mode": "chained"}})
        self.rpc("session.redirect", {"session_id": session, "text": "Skip the garage.", "voice_aside": None})
        _, state = self.call("GET", "/api/mock/voice-live")
        self.assertEqual([(a["method"], a["voice_aside"]) for a in state["asides"]],
                         [("prompt.submit", {"spoken": True, "mode": "live"}),
                          ("session.steer", {"spoken": False, "mode": "chained"})])

    def test_put_config_keeps_voice_settings_and_config_set_refuses_other_voice_keys(self):
        # Hermes Agent's `config.set` accepts only `voice.voice_chat_mode` among `voice.*` keys
        # and refuses every other `voice.*` path with 4001 `invalid_params`.
        answer = self.rpc("config.set", {"key": "voice.voice_chat_mode", "value": "grok-live"})
        self.assertEqual(answer["result"]["key"], "voice.voice_chat_mode", answer)
        for rejected in ("voice.grok_live.auth", "voice.grok_live.voice", "voice.gpt_live.voice",
                         "voice.gemini_live.model", "voice.gemini_live.turn_detection",
                         "voice.gemini_live.google_search", "voice.greeting", "voice.gpt_live.api_key"):
            err = self.rpc("config.set", {"key": rejected, "value": "x"})
            self.assertEqual(err["error"]["code"], 4001, (rejected, err))
            self.assertEqual(err["error"]["data"]["reason"], "invalid_params", (rejected, err))
        # PUT /api/config deep-merges all `voice.*` settings and dedicated `voice.<engine>.api_key`.
        for patch in (
            {"voice": {"grok_live": {"auth": "api_key"}}},
            {"voice": {"grok_live": {"voice": "eve"}}},
            {"voice": {"gpt_live": {"voice": "marin"}}},
            {"voice": {"gemini_live": {"model": "gemini-2.5-flash-native-audio-latest"}}},
            {"voice": {"gemini_live": {"turn_detection": "snappy"}}},
            {"voice": {"gemini_live": {"google_search": True}}},
            {"voice": {"greeting": False}},
        ):
            status, res = self.call("PUT", "/api/config", {"config": patch})
            self.assertEqual((status, res.get("ok")), (200, True), (patch, res))
        body = self.status()
        self.assertEqual((body["selected"], body["mode"], body["available"], body["reason"], body["greeting"]),
                         ("grok-live", "grok-live", False, REASONS["grok-live"], False))
        self.assertEqual((body["engines"]["grok-live"]["auth"], body["engines"]["grok-live"]["voice"]), ("api_key", "eve"))
        self.assertEqual(body["engines"]["gpt-live"]["voice"], "marin")
        _, config = self.call("GET", "/api/config")
        voice = config["voice"]
        self.assertEqual((voice["voice_chat_mode"], voice["greeting"]), ("grok-live", False))
        self.assertEqual(voice["gemini_live"], {"model": "gemini-2.5-flash-native-audio-latest", "voice": "Kore",
                                                "google_search": True, "turn_detection": "snappy"})
        self.assertEqual(voice["elevenlabs_live"], {"model": "eleven_realtime_v1_mini", "voice": "brian"})
        self.assertEqual(voice["grok_live"]["auth"], "api_key")
        self.switch(xai_oauth=True)
        answer = self.session("grok-live")
        self.assertEqual((answer["voice"], answer["greeting"]), ("eve", ""))
        # Dedicated per-engine api_key via PUT /api/config marks the engine ready.
        status, _ = self.call("PUT", "/api/config", {"config": {"voice": {"elevenlabs_live": {"api_key": "xi-test"}}}})
        self.assertEqual(status, 200)
        self.assertTrue(self.status()["engines"]["elevenlabs-live"]["available"])
        # A switch written after the saved value wins.
        self.live(mode="auto", greeting=True)
        body = self.status()
        self.assertEqual((body["selected"], body["mode"], body["greeting"]), ("auto", "gpt-live", True))
        # Another profile keeps its own settings via PUT /api/config.
        status, _ = self.call("PUT", "/api/config?profile=researcher",
                              {"profile": "researcher", "config": {"voice": {"voice_chat_mode": "chained"}}})
        self.assertEqual(status, 200)
        self.assertEqual(self.status()["selected"], "auto")
        status, body = self.call("GET", "/api/audio/voice-live/status?profile=researcher")
        self.assertEqual((status, body["selected"]), (200, "chained"))

    def test_gemini_accepts_google_api_key_and_close_after_validates(self):
        self.call("PUT", "/api/env", {"key": "GOOGLE_API_KEY", "value": "test-google-key"})
        body = self.status()
        self.assertTrue(body["engines"]["gemini-live"]["available"])
        status, models = self.call("GET", "/api/audio/voice-live/gemini/models")
        self.assertEqual((status, models["available"]), (200, True))
        for bad in ("not-a-number", [], {}):
            status, err = self.call("POST", "/api/mock/voice-live", {"close_after": bad})
            self.assertEqual(status, 400, (bad, err))
            self.assertIn("close_after", err["detail"])


class LiveVoiceFlags(Backend):
    """--voice-live-legacy and --voice-live set what the gateway starts with, and a reset goes back to it."""

    ARGS = ("--voice-live-legacy", "--voice-live", "grok-live")

    def test_the_flags_start_on_v1_0_2_and_the_named_mode(self):
        body = self.status()
        self.assertNotIn("engines", body)
        status, _ = self.call("POST", "/api/audio/voice-live/release", {"engine": "gpt-live", "release_id": "x"})
        self.assertEqual(status, 404)
        self.live(legacy=False)
        body = self.status()
        self.assertEqual((body["selected"], body["mode"]), ("grok-live", "grok-live"))
        self.call("POST", "/api/mock/audio/reset", {})
        self.assertNotIn("engines", self.status())

    def test_oauth_device_code_for_codex_and_xai_updates_live_readiness(self):
        self.switch(key=False, xai_oauth=False)
        self.live(legacy=False, mode="auto", oauth_prefill=False)
        before = self.status()
        self.assertFalse(before["engines"]["gpt-live"]["available"])
        self.assertFalse(before["engines"]["grok-live"]["available"])

        status, started = self.call("POST", "/api/providers/oauth/xai-oauth/start", {})
        self.assertEqual(status, 200)
        self.assertEqual(started["user_code"], "XAI-4R9K")
        self.assertNotIn("code=", started["verification_url"])
        _, first_poll = self.call("GET", f"/api/providers/oauth/xai-oauth/poll/{started['session_id']}")
        self.assertEqual(first_poll["status"], "pending")
        _, second_poll = self.call("GET", f"/api/providers/oauth/xai-oauth/poll/{started['session_id']}")
        self.assertEqual(second_poll["status"], "approved")
        grok_after = self.status()["engines"]["grok-live"]
        self.assertTrue(grok_after["available"])
        self.assertEqual(grok_after["credentials"], {"subscription": True, "api_key": False})
        self.assertEqual(grok_after["source"], "xAI sign-in")

        status, codex = self.call("POST", "/api/providers/oauth/openai-codex/start", {})
        self.assertEqual(status, 200)
        self.assertEqual(codex["user_code"], "CDX-7Q2M")
        self.assertNotIn("code=", codex["verification_url"])
        self.call("GET", f"/api/providers/oauth/openai-codex/poll/{codex['session_id']}")
        _, codex_done = self.call("GET", f"/api/providers/oauth/openai-codex/poll/{codex['session_id']}")
        self.assertEqual(codex_done["status"], "approved")
        gpt_after = self.status()["engines"]["gpt-live"]
        self.assertTrue(gpt_after["available"])
        self.assertEqual(gpt_after["credentials"], {"subscription": True, "api_key": False, "nous": False})
        self.assertEqual(gpt_after["source"], "ChatGPT sign-in")

    def test_startup_window_redirects_join_consecutive_text_envelopes(self):
        # Mirror real Hermes `methods_session_interrupt.py` + `session_auto_continue.py`:
        # two text-only redirects queued during agent build join into one head envelope.
        import importlib.util
        import time
        from pathlib import Path

        spec = importlib.util.spec_from_file_location(
            "mock_backend_unit",
            Path(__file__).resolve().parents[1] / "backend.py",
        )
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        sid = "startup-join-test"
        with mod.LOCK:
            mod.RUNTIME[sid] = {
                "profile": "default",
                "running": True,
                "turn_started": time.time(),
                "agent_build_s": 5.0,
                "queue": [],
                "steers": [],
            }
        try:
            r1 = mod.method_session_redirect({"session_id": sid, "text": "Check disk"})
            r2 = mod.method_session_redirect({"session_id": sid, "text": "Check memory"})
            self.assertEqual(r1["status"], "queued")
            self.assertEqual(r2["status"], "queued")
            with mod.LOCK:
                queue = list(mod.RUNTIME[sid]["queue"])
            self.assertEqual(len(queue), 1)
            self.assertEqual(queue[0]["text"], "Check disk\n\nCheck memory")
        finally:
            with mod.LOCK:
                mod.RUNTIME.pop(sid, None)


if __name__ == "__main__":
    unittest.main()
