"""The mock's audio routes (audio.py, `docs/voice.md` §10), shaped like `hermes serve`'s: the REST
calls, the speak-stream and transcribe-stream sockets, the voice fields of prompt.submit and the
wake word's JSON-RPC methods, refusals included.

Starts its own backend on a free port, stdlib only:
    python3 -I -m unittest discover -s Tools/mock-hermes/tests
"""

import base64
import hashlib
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


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


class Socket:
    """A minimal WebSocket client: text and binary frames, masked as a client's must be."""

    def __init__(self, port, path):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                           f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.sock.recv(1)
            if not chunk:
                raise ConnectionError("closed during the upgrade")
            head += chunk
        self.status = int(head.split(b" ")[1])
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


class AudioRoutes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.port = free_port()
        # The audio routes come with the gateway, as on a real Hermes.
        cls.server = subprocess.Popen(
            [sys.executable, "-I", BACKEND, "--port", str(cls.port), "--gateway-port", str(free_port()), "--token", TOKEN,
             "--quiet-world", "--push-relay", "none"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 20
        while time.time() < deadline:
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{cls.port}/", timeout=1)
                return
            except (urllib.error.URLError, ConnectionError, OSError):
                time.sleep(0.2)
        cls.server.kill()
        raise RuntimeError("the mock didn't start")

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
        status, body = self.call("POST", "/api/audio/voice-live/session", {"sdp": "v=0", "history": []})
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
        self.assertEqual((body["voice"], body["model"]), ("marin", "gpt-live-1"))
        self.call("PUT", "/api/config?profile=researcher", {"config": {"voice": {"gpt_live": {"voice": "cedar"}}}})
        for realtime in (False, True):
            with self.subTest(realtime=realtime):
                self.switch(realtime=realtime)
                _, body = self.call("GET", "/api/audio/voice-live/status?profile=researcher")
                self.assertEqual(body["voice"], "cedar")
        _, body = self.call("GET", "/api/audio/voice-live/status")
        self.assertEqual(body["voice"], "marin", "another profile keeps its own voice")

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


if __name__ == "__main__":
    unittest.main()
