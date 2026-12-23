"""Audio for the combined mock (`docs/voice.md` §10): the /api/audio/* routes, the speak-stream and
transcribe-stream sockets, /api/files/stream, and the voice fields of prompt.submit.

Shaped like `hermes serve` (hermes_cli/web_routers/audio.py, tools/voice_live.py,
tools/voice_client_config.py, tools/tts_streaming.py):
  - /api/audio/voice-live/*: live voice calls on every engine, as Hermes v1.0.4 (below), or
    v1.0.2's GPT-Live only with the "legacy" switch. The GPT-Live voice and model default to
    the profile's voice.gpt_live ones (cedar and gpt-live-1.1; marin and gpt-live-1 in legacy mode).
  - GET /api/audio/voice-config: Hermes's verdict for the profile's providers
    (tools/voice_client_config.py): relay with its reason ("local provider", "no credentials",
    "provider 'edge' has no client wire", "xai oauth (server-managed) or no credentials"), or
    direct for a provider with a key and a wire, pointing at this mock with a fake key
    ("mock-key-not-real"), never a real one. "direct" acts as if OpenAI, ElevenLabs and DeepInfra
    had their keys, with OpenAI the provider for replies until a Bot saves another. Every direct
    side carries the voice, model and speed the profile saved, as Hermes resolves them.
  - WS /api/audio/speak-stream: {"text"}/{"done"}/{"stop"} in; {"type":"start","sample_rate":24000,
    "channels":1}, little-endian int16 PCM frames (not sample-aligned, like real providers'
    chunks) and {"type":"end"} out; {"type":"fallback"} when switched to fallback.
    The audio is speech-like (syllables of a voiced tone), about 65 ms per character.
  - POST /api/audio/speak {text} → {ok, data_url: data:audio/wav;base64,…, mime_type, provider};
    400 with Hermes's words when the provider has no credentials ("TTS chunk 1 failed (xai): TTS
    configuration error (xai): No xAI credentials found. …"), and speak-stream answers
    {"type":"fallback"} then.
  - POST /api/audio/tts-lease, /api/audio/stt-lease {lease, active}.
  - POST /api/audio/transcribe {data_url}: the transcript set with the switch (Talk's fallback for
    a turn the live socket lost, and a voice message the device heard no words in), after
    "transcribe_delay" seconds; "" is no speech heard, as Hermes answers it. "transcribe_refusal"
    answers 400 with those words instead, and a provider without credentials gets Hermes's own
    "No STT provider available. …".
  - WS /api/audio/transcribe-stream, as Hermes's transcription_streaming: {"sample_rate": N} first
    (else it closes without a word), then int16 mono PCM, {"partial", text} with everything heard
    so far, and {"eos": true} → {"final", transcript, provider} and a close. Live only with the
    "stt_streaming" switch, or stt.streaming on with OpenAI, xAI or ElevenLabs and its key (PUT
    /api/env), like Hermes; otherwise {"error", "no live STT for the configured provider"}.
    {"stt_live_fail": "…"} answers eos with that error instead (a provider that dropped).
  - GET /api/audio/elevenlabs/voices: {available, voices: [{voice_id, name, label}]}.
  - GET|HEAD /api/files/stream?path=&profile=: files attached with file.attach (voice messages),
    the seeded Bot audio and the project's pictures and videos (inspector.py `MEDIA`: mp4 as
    video/mp4, mov as video/quicktime), with Range. Hermes's refusals in its order: 404 for an
    unknown profile, 400 for a relative path or "..", 404 "File not found", 403 "Access to
    sensitive files is not allowed", then 415 "Unsupported media type" for other extensions.
  - prompt.submit keeps voice_turn, surface, voice_context, interrupted and voice_aside, and
    answers user_row_id. GET /api/mock/audio/turns lists them, and what speak-stream was asked to
    say.

Live voice calls (hermes_cli/web_routers/audio.py, tools/voice_live*.py in v1.0.4):
  - GET /api/audio/voice-live/status?profile=: {ok, selected, mode, available, reason, model,
    voice, greeting, engines: {gpt-live, grok-live, gemini-live, elevenlabs-live: {available,
    reason, model, voice, auth (GPT-Live and Grok)}}}. "auto" takes the first ready engine of
    GPT-Live (an OpenAI key), Grok (XAI_API_KEY or xAI sign-in) and Gemini (GEMINI_API_KEY), and
    is chained with "no realtime voice credential (…)" when none is; it never picks ElevenLabs.
  - POST /api/audio/voice-live/session {engine, sdp, history, voice, model, resume_handle}:
    GPT-Live answers an SDP offer (400 without one, 502 "failed to unmarshal SDP: EOF" for an
    offer without its last CRLF) with {ok, session, transport: {type: webrtc, sdp}, engine,
    greeting} plus protocol "frameless_bidi", release_id and auth_fallback when switched on. Grok
    and ElevenLabs answer {token, expires_at, url, model, voice, session_update}, Gemini {token,
    ws_url, model, voice, expires_at, resumed}; the url points at this mock's vendor socket.
    Errors as Hermes words them: 400 unknown engine, 503 no credential, 502 a rejected key
    ({kind: api_key_rejected, key, message}) or a failed vendor call.
  - POST /api/audio/voice-live/release {engine, release_id}: {ok, outcome, usage}; a GPT-Live id
    this mock handed out is settled once ("confirmed" or the switched outcome), then
    "unconfirmed"; the other engines answer "unknown".
  - GET /api/audio/voice-live/gemini/models: {ok, available, models, default}, 502 when switched
    to fail.
  - WS /api/mock/voice-vendor/{grok,elevenlabs,gemini}: the vendors' realtime sockets, checked
    against the token the session handed out (Grok's xai-client-secret.<token> subprotocol or a
    Bearer header, ElevenLabs's realtime + openai-insecure-api-key.<token>, Gemini's
    ?access_token=). OpenAI-style events for Grok and ElevenLabs, BidiGenerateContent for Gemini
    (setup first, else close 1007). After 1.5 s of audio the model "hears" the switch's words
    (`heard`, or a list of utterances, each 5 s of audio after the last; `heard_pace` seconds
    between words); a user text item is heard as said. Grok sends its guess at the utterance so
    far (`input_audio_transcription.updated`), the others each new word. What it hears calls ask_hermes, steer_hermes ("steer",
    "instead") or cancel_hermes ("cancel"); a tool output then response.create says "On it.".
    Grok says a force_message item at once, the others say `<system>Say this…</system>` on
    response.create, a truncate cuts the reply off, and Gemini says "[Task result]" turns.
    "hang up" closes 1000, "drop the call" cuts the socket, "time limit" sends session_expired
    then closes, and "go away" sends Gemini's goAway with a resumption handle.
  - prompt.submit, session.redirect and session.steer check voice_aside ({spoken: bool, mode:
    live | chained}, error 4002 with Hermes's words) and keep it; config.set accepts only
    voice.voice_chat_mode among voice.* keys and refuses every other voice.* key with 4001
    invalid_params (matching Hermes's gateway/session_tui_config.py), while PUT /api/config
    keeps all voice.* settings per profile, and GET /api/config shows them over defaults.
  - Switches: POST /api/mock/voice-live {legacy, mode, engines: {<engine>: {available, auth,
    reason}}, greeting, protocol, auth_fallback: {reason, from, to}, release_id: true | str,
    release_outcome, session_error: {<engine>: missing | rejected | failed}, status_fail,
    gemini_models: "fail" | "empty", heard: str | [str], heard_pace, session_delay, vendor_close,
    close_after}; GET shows them with the releases, the vendor calls and the voice asides. A
    switch overrides a saved setting. backend.py's --voice-live <mode> and --voice-live-legacy set
    what a reset goes back to.

Listen to the brief: POST /api/mock/audio/brief delivers Research Buddy's "Morning brief" routine
into its Bot Chat now, its output a stack (the stack-1 example) as the widgets plugin writes it
in: an inline ```widget block.

Hey Hermes (`docs/voice.md` §4.6), as Hermes's tui_gateway/methods_voice.py: wake.status,
wake.start {surface, client_capture, persist}, wake.stop, wake.pause, wake.resume and wake.feed
{pcm (base64 16 kHz int16), sample_rate}; refusals are results ({started: false, reason}), bad feeds
error 4001. The engine "hears" the wake word after `detect_after` seconds of fed audio and
broadcasts wake.detected {phrase, profile, start_new_session}, then waits for wake.resume. Switches:
POST /api/mock/wake {available, hint, enabled, capture: "client"|"local", other_owner, surface,
detect_after, profile}; GET /api/mock/wake shows the state and counts.

Scenario: ask a Bot for something "as audio" (or a "voice note") and it answers with a voice
message from text_to_speech: `[[audio_as_voice]]`, then `MEDIA:<path>`, then the words.

Setup (`docs/voice.md` §6.1): GET /api/env lists the voice keys (is_set, a redacted preview);
{"env_refusal": "…"} makes PUT /api/env refuse with that 400, as Hermes does for a pinned key.
{"xai_oauth": true} signs the gateway in to xAI Grok (GET /api/providers/oauth lists `xai-oauth`
logged in): xAI then speaks and transcribes whole recordings with no XAI_API_KEY, as Hermes's
resolve_xai_http_credentials does, but never transcribes as you speak (API key only).

Switches: POST /api/mock/audio {"realtime": bool (GPT-Live instead of chained), "key": bool,
"tts": "stream" | "fallback" | "broken" | "slow" | "fail-nth" | "stall" | "error" | "empty"
| "pcm-before-start" | "close-no-end" | "ogg-speak", "n": int, "direct": bool, "elevenlabs": bool,
"stt_streaming": bool, "transcript": str, "transcribe_delay": seconds,
"transcribe_refusal": str | null, "xai_oauth": bool}; POST /api/mock/audio/reset.

The speech failure modes (`docs/voice.md` §11), each per sentence socket of
/api/audio/speak-stream, counted from the last "tts" switch: "fail-nth" answers `fallback` on
socket n ("n", default 2) and speaks the others; "stall" says `start` and then nothing, socket kept
open; "error" sends an error frame and closes (Hermes 0.23 sends none, a proxy or a later Hermes
may); "empty" says `start` and `end` with no audio; "pcm-before-start" sends the first chunk before
`start`; "close-no-end" speaks and closes with 1011 instead of `end`; "ogg-speak" answers
`fallback` and makes /api/audio/speak return Ogg the app can't decode.

Voices: GET/PUT /api/config keep each Bot's `tts` and `voice` sections. With "direct" on (or a
provider's key set with PUT /api/env), voice-config points the client at this mock's
/mock-provider/openai/v1 (elevenlabs/v1 or deepinfra/v1/openai when that's the Bot's provider),
which answers previews with a WAV and lists them in GET /api/mock/audio/turns ("previews"):
nothing reaches a real provider. GET /api/mock/audio/turns also lists "speaks", the provider,
voice and speed each POST /api/audio/speak used, and each "spoken" sentence carries the voice too,
so a test sees a new voice take effect.
"""

import base64
import hashlib
import io
import json
import math
import random
import re
import struct
import threading
import time
import uuid
import wave

B = None  # backend.py's module globals
G = None  # server.py
C = None  # chats.py

LOCK = threading.RLock()
STATE = {}
FILES = {}       # path -> bytes: what file.attach staged
TURNS = []       # the voice fields of each prompt.submit
LIVE = []        # each transcribe-stream turn: sample_rate, bytes, and how it ended
WHOLE = []       # each POST /api/audio/transcribe
SPOKEN = []      # what speak-stream was asked to say, in order, with the voice it used
SPEAKS = []      # each POST /api/audio/speak: the profile, provider, voice and speed it used
LEASES = {}      # lease -> active
PROFILE_CONFIG = {}  # profile -> {"tts": {...}, "voice": {...}}: what PUT /api/config saved
PREVIEWS = []    # voice previews asked of the mock provider
ENV_SET = {}     # profile -> voice keys PUT /api/env set (values stay in connections.py)
RATE = 24000
MEDIA_EXTENSIONS = (".avi", ".flac", ".m4a", ".mkv", ".mov", ".mp3", ".mp4", ".ogg", ".opus", ".wav", ".webm")
GPT_LIVE_VOICES = ["marin", "cedar", "quartz", "ripple", "vesper", "willow", "stone", "gleam",
                   "meridian", "bossa", "tempo", "beacon", "delta", "cinder"]


def reset():
    with LOCK:
        STATE.clear()
        STATE.update({"realtime": False, "key": True, "tts": "stream", "n": 2, "tts_streams": 0, "direct": False, "elevenlabs": True, "xai_oauth": False,
                      "codex_oauth": False, "oauth_prefill": True,
                      "stt_streaming": False, "transcript": "", "env_refusal": None, "stt_live_fail": None,
                      "transcribe_delay": 0.0, "transcribe_refusal": None})
        TURNS.clear()
        LIVE.clear()
        WHOLE.clear()
        SPOKEN.clear()
        SPEAKS.clear()
        LEASES.clear()
        PROFILE_CONFIG.clear()
        PREVIEWS.clear()
        FILES.clear()
        ENV_SET.clear()
    # Defined further down: at import they start on their own.
    if "reset_wake" in globals():
        reset_wake()
    if "reset_call" in globals():
        reset_call()


reset()


# ---------------------------------------------------------------- speech-like audio


def speechlike(text, rate=RATE):
    """int16 little-endian mono: a voiced tone shaped into syllables, about 65 ms a character."""
    rng = random.Random(len(text))
    seconds = max(0.6, 0.065 * len(text))
    count = int(seconds * rate)
    out = bytearray()
    base = 125 + rng.random() * 40
    syllable = 0.0
    for i in range(count):
        t = i / rate
        # Syllables at about 5 a second, a short gap after each word's worth.
        phase = (t * 5.2) % 1.0
        envelope = math.sin(math.pi * phase) ** 2 if phase < 0.82 else 0.0
        if int(t * 1.6) % 4 == 3 and (t * 1.6) % 1 > 0.7:
            envelope = 0.0
        f = base * (1 + 0.06 * math.sin(2 * math.pi * 0.7 * t))
        syllable += 2 * math.pi * f / rate
        sample = (0.55 * math.sin(syllable) + 0.25 * math.sin(2 * syllable) + 0.12 * math.sin(3 * syllable)
                  + 0.04 * (rng.random() - 0.5))
        out += struct.pack("<h", int(max(-1, min(1, sample * envelope * 0.6)) * 32767))
    return bytes(out)


def wav_bytes(pcm, rate=RATE):
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm)
    return buffer.getvalue()


# ---------------------------------------------------------------- REST


def profile_or_404(query, body=None):
    """None when the profile is fine, else the 404 Hermes answers for an unknown one."""
    named = (body or {}).get("profile") if isinstance(body, dict) else None
    named = named or (query or {}).get("profile", [None])[0]
    if not named or named == "current":
        return None
    if named not in B["PROFILES"]:
        return 404, {"detail": f"Profile '{named}' does not exist."}
    return None


def legacy_status(query, body):
    """GET /api/audio/voice-live/status as Hermes v1.0.2 answers it: GPT-Live only, no engines."""
    refusal = profile_or_404(query)
    if refusal:
        return refusal
    with LOCK:
        live = STATE["realtime"]
        key = STATE["key"]
        gpt_live = saved_config(profile_name(query))["voice"].get("gpt_live") or {}
    # tools/voice_live.py resolve_gpt_live_status: the saved voice and model, else its defaults.
    model = str(gpt_live.get("model") or "gpt-live-1")
    voice = str(gpt_live.get("voice") or "marin")
    if not live:
        return 200, {"ok": True, "mode": "chained", "available": True, "reason": None, "model": model, "voice": voice}
    return 200, {"ok": True, "mode": "gpt-live", "available": key,
                 "reason": None if key else "no OpenAI API key (set OPENAI_API_KEY or voice.gpt_live.api_key)",
                 "model": model, "voice": voice}


LIVE_STT_KEYS = {"openai": ("OPENAI_API_KEY", "VOICE_TOOLS_OPENAI_KEY"), "xai": ("XAI_API_KEY",),
                 "elevenlabs": ("ELEVENLABS_API_KEY",)}


def live_stt(profile):
    """Whether transcribe-stream works for the profile, as Hermes decides it (call with LOCK held)."""
    if STATE["stt_streaming"]:
        return True
    stt = (PROFILE_CONFIG.get(profile, {}).get("stt") or {})
    keys = LIVE_STT_KEYS.get(stt.get("provider", "local"), ())
    return bool(stt.get("streaming")) and any(key in ENV_SET.get(profile, set()) for key in keys)


# The keys each provider takes (tools/tts_tool.py, tools/transcription_tools.py), and the ones
# voice-config can hand out (its client wires).
TTS_KEYS = {"openai": ("OPENAI_API_KEY", "VOICE_TOOLS_OPENAI_KEY"), "elevenlabs": ("ELEVENLABS_API_KEY",),
            "gemini": ("GEMINI_API_KEY", "GOOGLE_API_KEY"), "xai": ("XAI_API_KEY",),
            "minimax": ("MINIMAX_API_KEY", "MINIMAX_CN_API_KEY"), "mistral": ("MISTRAL_API_KEY",),
            "deepinfra": ("DEEPINFRA_API_KEY",)}
STT_KEYS = {"openai": ("OPENAI_API_KEY", "VOICE_TOOLS_OPENAI_KEY"), "groq": ("GROQ_API_KEY",),
            "mistral": ("MISTRAL_API_KEY",), "xai": ("XAI_API_KEY",), "elevenlabs": ("ELEVENLABS_API_KEY",),
            "deepinfra": ("DEEPINFRA_API_KEY",)}
TTS_WIRES = {"openai": "openai-speech", "elevenlabs": "elevenlabs-tts", "deepinfra": "openai-speech"}
STT_WIRES = {"openai": "openai-multipart", "groq": "openai-multipart", "mistral": "openai-multipart",
             "xai": "xai-stt", "elevenlabs": "elevenlabs-stt", "deepinfra": "openai-multipart"}


def default_tts_provider():
    """Edge, Hermes's default; OpenAI while "direct" is on (call with LOCK held)."""
    return "openai" if STATE["direct"] else "edge"


def saved_config(profile):
    """The profile's `tts`, `stt` and `voice` sections as GET /api/config shows them: Hermes's
    defaults with what PUT /api/config saved merged in (call with LOCK held)."""
    saved = json.loads(json.dumps(PROFILE_CONFIG.get(profile, {})))
    tts = {"provider": default_tts_provider(), "speed": 1.0, "edge": {"voice": "en-US-AriaNeural"}}
    merge(tts, saved.get("tts") or {})
    stt = {"enabled": True, "provider": "local", "streaming": False}
    merge(stt, saved.get("stt") or {})
    voice = live_config(profile)
    merge(voice, saved.get("voice") or {})
    return {"tts": tts, "stt": stt, "voice": voice}


# Each provider's voice field and default voice (tools/tts_tool*.py), and where its speed comes
# from: its own section then tts.speed, its own only, or nowhere (the provider ignores speed).
TTS_VOICE_FIELDS = {"openai": "voice", "edge": "voice", "gemini": "voice", "deepinfra": "voice",
                    "kittentts": "voice", "piper": "voice", "elevenlabs": "voice_id", "xai": "voice_id",
                    "minimax": "voice_id", "mistral": "voice_id"}
TTS_DEFAULT_VOICES = {"openai": "alloy", "edge": "en-US-AriaNeural", "elevenlabs": "pNInz6obpgDQGcFmaJgB",
                      "deepinfra": "af_bella"}
# The providers that read their voice with `.get(key, DEFAULT)`, so a saved "" reaches the
# provider as a voice and synthesis fails.
TTS_EMPTY_VOICE_FAILS = ("edge", "openai", "elevenlabs", "minimax", "kittentts", "deepinfra")
TTS_SHARED_SPEED = ("openai", "deepinfra", "edge", "xai")
TTS_OWN_SPEED = ("minimax", "kittentts")


def tts_voice(profile):
    """(provider, voice, speed) the profile speaks with, as Hermes resolves them (call with LOCK held)."""
    tts = saved_config(profile)["tts"]
    provider = str(tts.get("provider") or "edge").strip().lower()
    section = tts.get(provider) if isinstance(tts.get(provider), dict) else {}
    field = TTS_VOICE_FIELDS.get(provider)
    # A key that's there wins even when it's "", as in Hermes; only a missing one is the default.
    voice = section.get(field, TTS_DEFAULT_VOICES.get(provider)) if field else None
    if provider in TTS_SHARED_SPEED:
        speed = float(section.get("speed", tts.get("speed", 1.0)))
    elif provider in TTS_OWN_SPEED:
        speed = float(section.get("speed", 1.0))
    else:
        speed = None
    return provider, voice, speed


def providers(profile):
    """The profile's (tts, stt) providers, as GET /api/config shows them (call with LOCK held)."""
    saved = PROFILE_CONFIG.get(profile, {})
    return ((saved.get("tts") or {}).get("provider", default_tts_provider()),
            (saved.get("stt") or {}).get("provider", "local"))


def has_key(profile, keys):
    """Whether PUT /api/env set one of the keys; "direct" stands in for the keys of the providers
    voice-config can hand out (call with LOCK held)."""
    if STATE["direct"] and any(keys == TTS_KEYS.get(provider) for provider in TTS_WIRES):
        return True
    return any(key in ENV_SET.get(profile, set()) for key in keys)


def can_speak(profile):
    """Whether text_to_speech has credentials: xAI takes the xAI Grok sign-in in place of its key
    (resolve_xai_http_credentials). Call with LOCK held."""
    provider, _ = providers(profile)
    keys = TTS_KEYS.get(provider)
    return not keys or has_key(profile, keys) or (provider == "xai" and STATE["xai_oauth"])


def can_transcribe(profile):
    """Whether transcribe_recording has a provider: the same sign-in rule (_has_xai_stt_credentials)."""
    _, provider = providers(profile)
    keys = STT_KEYS.get(provider)
    return not keys or has_key(profile, keys) or (provider == "xai" and STATE["xai_oauth"])


# Each provider's ValueError for a missing credential: tools/tts_tool_openai.py
# (_resolve_openai_audio_client_config with tts.provider written, so selection_error in
# tools/tool_backend_helpers.py; _generate_deepinfra_tts) and tools/tts_tool_providers.py
# (_require_key, _generate_xai_tts, _resolve_minimax_tts_runtime with no region set, _generate_gemini_tts).
SPEECH_KEY_ERRORS = {
    "openai": ("tts is configured to use openai (set via hermes tools), but neither tts.openai.api_key in config "
               "nor VOICE_TOOLS_OPENAI_KEY/OPENAI_API_KEY is set. Run 'hermes tools' to change it."),
    "elevenlabs": "ELEVENLABS_API_KEY not set. Get one at https://elevenlabs.io/",
    "gemini": "GEMINI_API_KEY not set. Get one at https://aistudio.google.com/app/apikey",
    "xai": "No xAI credentials found. Configure xAI OAuth in `hermes model` or set XAI_API_KEY.",
    "minimax": "MINIMAX_API_KEY not set for MiniMax TTS region 'global'",
    "mistral": "MISTRAL_API_KEY not set. Get one at https://console.mistral.ai/",
    "deepinfra": "DEEPINFRA_API_KEY not set. Run `hermes setup` to configure, or set the env var directly.",
}


def speech_refusal(profile):
    """POST /api/audio/speak's detail for a provider without credentials (call with LOCK held):
    text_to_speech_tool's error, which wraps the provider's ValueError twice, as "TTS configuration
    error" (tools/tts_tool.py `_tool_failure`) and then as the failed chunk (`_synthesize_chunks`)."""
    provider, _ = providers(profile)
    return f"TTS chunk 1 failed ({provider}): TTS configuration error ({provider}): {SPEECH_KEY_ERRORS[provider]}"


NO_STT = ("No STT provider available. Install faster-whisper for free local transcription, configure "
          "HERMES_LOCAL_STT_COMMAND or install a local whisper CLI, set GROQ_API_KEY for free Groq Whisper, set "
          "MISTRAL_API_KEY for Mistral Voxtral Transcribe, configure xAI OAuth or set XAI_API_KEY for xAI Grok STT, "
          "set ELEVENLABS_API_KEY for ElevenLabs Scribe, or set VOICE_TOOLS_OPENAI_KEY or OPENAI_API_KEY for the "
          "OpenAI Whisper API.")


def resolved_verdicts(profile, base):
    """voice-config as Hermes resolves it with voice.client_direct on, its default (call with LOCK
    held): direct only for a provider with its own key and a wire the client speaks."""
    tts_provider, stt_provider = providers(profile)
    if tts_provider not in TTS_WIRES:
        tts = {"mode": "relay", "reason": f"provider {tts_provider!r} has no client wire"}
    elif not has_key(profile, TTS_KEYS[tts_provider]):
        tts = ({"mode": "relay", "reason": "openai resolution failed: no OpenAI API key or managed gateway"}
               if tts_provider == "openai" else {"mode": "relay", "reason": "no credentials"})
    else:
        tts = direct_tts(profile, tts_provider, base)
    if stt_provider in ("local", "local_command"):
        stt = {"mode": "relay", "reason": "local provider"}
    elif stt_provider not in STT_WIRES:
        stt = {"mode": "relay", "reason": "command/plugin provider"}
    elif not has_key(profile, STT_KEYS[stt_provider]):
        # xAI: API key only, so a sign-in reads the same as nothing at all.
        reason = {"xai": "xai oauth (server-managed) or no credentials",
                  "openai": "openai resolution failed: no OpenAI API key or managed gateway"}.get(stt_provider, "no credentials")
        stt = {"mode": "relay", "reason": reason}
    else:
        stt = {"mode": "direct", "wire": STT_WIRES[stt_provider], "provider": stt_provider,
               "base_url": f"{base}/{stt_provider}/v1", "api_key": "mock-key-not-real", "model": "mock-transcribe"}
    return stt, tts


def direct_tts(profile, provider, base):
    """A direct TTS side as tools/voice_client_config.py builds it: the provider's saved model and
    voice, else its defaults; only OpenAI's carries a speed (call with LOCK held)."""
    section = saved_config(profile)["tts"].get(provider) or {}
    _, voice, speed = tts_voice(profile)
    if provider == "elevenlabs":
        return {"mode": "direct", "wire": "elevenlabs-tts", "provider": "elevenlabs", "base_url": f"{base}/elevenlabs/v1",
                "api_key": "mock-key-not-real", "model": section.get("model_id") or "eleven_multilingual_v2",
                "voice": voice, "speed": None}
    if provider == "deepinfra":
        return {"mode": "direct", "wire": "openai-speech", "provider": "deepinfra", "base_url": f"{base}/deepinfra/v1/openai",
                "api_key": "mock-key-not-real", "model": section.get("model") or "hexgrad/Kokoro-82M",
                "voice": voice, "speed": None}
    return {"mode": "direct", "wire": "openai-speech", "provider": "openai", "base_url": f"{base}/openai/v1",
            "api_key": "mock-key-not-real", "model": section.get("model") or "gpt-4o-mini-tts",
            "voice": voice, "speed": speed}


def voice_config(query, body):
    refusal = profile_or_404(query)
    if refusal:
        return refusal
    # The "provider" is this mock (/mock-provider/…): previews never reach a real one.
    base = f"http://127.0.0.1:{B['CONFIG']['port']}/mock-provider"
    profile = profile_name(query)
    with LOCK:
        direct = STATE["direct"]
        streaming = live_stt(profile)
        stt, tts = resolved_verdicts(profile, base)
    if not direct:
        return 200, {"ok": True, "stt": dict(stt, streaming=streaming), "tts": tts}
    return 200, {"ok": True,
                 "stt": {"mode": "direct", "wire": "openai-multipart", "provider": "openai", "base_url": f"{base}/openai/v1",
                         "api_key": "mock-key-not-real", "model": "gpt-4o-mini-transcribe", "streaming": streaming},
                 "tts": tts}


def legacy_session(query, body):
    """POST /api/audio/voice-live/session as Hermes v1.0.2 answers it: an SDP offer, GPT-Live only."""
    refusal = profile_or_404(query, body)
    if refusal:
        return refusal
    if not str((body or {}).get("sdp") or "").strip():
        return 400, {"detail": "An SDP offer is required"}
    with LOCK:
        key = STATE["key"]
    if not key:
        return 503, {"detail": "GPT-Live needs an OpenAI API key (OPENAI_API_KEY or voice.gpt_live.api_key)"}
    return 200, {"ok": True, "session": {"id": f"sess_mock_{uuid.uuid4().hex[:8]}"},
                 "transport": {"type": "webrtc", "sdp": SDP_ANSWER}}


SDP_ANSWER = ("v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0 1\r\n"
              "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:0\r\na=recvonly\r\n"
              "a=ice-ufrag:mock\r\na=ice-pwd:mockmockmockmockmockmock\r\n"
              "a=fingerprint:sha-256 00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00\r\n"
              "a=setup:active\r\na=rtpmap:111 opus/48000/2\r\n"
              "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\na=mid:1\r\na=sctp-port:5000\r\n")


def speak(query, body):
    refusal = profile_or_404(query, body)
    if refusal:
        return refusal
    text = str((body or {}).get("text") or "").strip()
    if not text:
        return 400, {"detail": "Text is required"}
    profile = profile_name(query, body)
    with LOCK:
        broken = STATE["tts"] == "broken"
        ogg = STATE["tts"] == "ogg-speak"
        refusal = None if can_speak(profile) else speech_refusal(profile)
        provider, voice, speed = tts_voice(profile)
        if not refusal and voice == "" and provider in TTS_EMPTY_VOICE_FAILS:
            # text_to_speech_tool's failure envelope, which speak answers with 400.
            refusal = f"TTS generation failed ({provider}): no voice named ''"
        if not broken and not refusal:
            SPEAKS.append({"profile": profile, "provider": provider, "voice": voice, "speed": speed, "text": text})
    if broken:
        return 500, {"detail": "Speech synthesis failed"}
    if refusal:
        return 400, {"detail": refusal}
    if ogg:
        # An Ogg page header and then nothing a decoder can read.
        data = b"OggS" + bytes(60)
        return 200, {"ok": True, "data_url": "data:audio/ogg;base64," + base64.b64encode(data).decode(),
                     "mime_type": "audio/ogg", "provider": provider}
    data = wav_bytes(speechlike(text))
    return 200, {"ok": True, "data_url": "data:audio/wav;base64," + base64.b64encode(data).decode(),
                 "mime_type": "audio/wav", "provider": provider}


def lease(kind):
    def route(query, body):
        name = str((body or {}).get("lease") or "").strip()
        if not name:
            return 400, {"detail": "lease is required"}
        active = bool((body or {}).get("active"))
        with LOCK:
            if active:
                LEASES[f"{kind}:{name}"] = True
            else:
                LEASES.pop(f"{kind}:{name}", None)
            count = len([k for k in LEASES if k.startswith(kind + ":")])
        result = {"ok": True, "lease": name, "active": active, "leases": count, "action": "loaded" if active else "noop", "provider": "edge"}
        if kind == "stt":
            result["warmed"] = active
        return 200, result
    return route


def transcribe(query, body):
    url = str((body or {}).get("data_url") or "")
    if not url.startswith("data:"):
        return 400, {"detail": "Invalid audio payload"}
    profile = profile_name(query, body)
    with LOCK:
        transcript = STATE["transcript"]
        delay = STATE["transcribe_delay"]
        refusal = STATE["transcribe_refusal"] or (None if can_transcribe(profile) else NO_STT)
        _, provider = providers(profile)
        WHOLE.append({"mime_type": url[5:url.find(";")] if ";" in url else "", "transcript": transcript})
    if delay:
        time.sleep(delay)
    if refusal:
        return 400, {"detail": refusal}
    return 200, {"ok": True, "transcript": transcript, "provider": provider}


def elevenlabs_voices(query, body):
    with LOCK:
        available = STATE["elevenlabs"]
    if not available:
        return 200, {"available": False, "voices": []}
    voices = [("pNInz6obpgDQGcFmaJgB", "Adam", "premade"), ("21m00Tcm4TlvDq8ikWAM", "Rachel", "premade"),
              ("EXAVITQu4vr4xnSDxMaL", "Bella", "premade"), ("ErXwobaYiN019PkySvjV", "Antoni", "premade")]
    rows = [{"voice_id": v, "name": n, "label": f"{n} ({c})"} for v, n, c in voices]
    return 200, {"available": True, "voices": sorted(rows, key=lambda r: r["label"])}


TTS_MODES = ("stream", "fallback", "broken", "slow", "fail-nth", "stall", "error", "empty", "pcm-before-start",
             "close-no-end", "ogg-speak")


def mock_switch(query, body):
    with LOCK:
        for key in ("realtime", "key", "direct", "elevenlabs", "stt_streaming", "xai_oauth"):
            if key in (body or {}):
                STATE[key] = bool(body[key])
        if "realtime" in (body or {}):
            # Realtime picks GPT-Live or Hermes Voice: a mode saved before it gives way.
            forget_saved("voice_chat_mode")
        if (body or {}).get("tts") in TTS_MODES:
            STATE["tts"] = body["tts"]
            STATE["tts_streams"] = 0
        if "n" in (body or {}):
            STATE["n"] = max(1, int(body["n"] or 1))
        if "transcript" in (body or {}):
            STATE["transcript"] = str(body["transcript"])
        if "env_refusal" in (body or {}):
            STATE["env_refusal"] = body["env_refusal"] or None
        if "stt_live_fail" in (body or {}):
            STATE["stt_live_fail"] = body["stt_live_fail"] or None
        if "transcribe_delay" in (body or {}):
            STATE["transcribe_delay"] = max(0.0, float(body["transcribe_delay"] or 0))
        if "transcribe_refusal" in (body or {}):
            STATE["transcribe_refusal"] = body["transcribe_refusal"] or None
        return 200, dict(STATE)


def deliver_brief(query, body):
    """A scheduled report arrives: the routine's output is a stack in an inline block."""
    widgets = B.get("MOCK_WIDGETS")
    if widgets is None:
        return 404, {"detail": "the mock runs without a gateway"}
    _, raw = widgets.examples("stack")[0]
    payload, _ = widgets.prepare(raw)
    payload["id"] = widgets.unused_id()
    payload["rev"] = 1
    payload = widgets.order(payload)
    output = "Here's your morning.\n\n" + widgets.inline_block(payload)
    B["deliver_routine"]("researcher", "Morning brief", output, "Your **morning brief** is in: a light day, two meetings.")
    return 200, {"ok": True, "id": payload["id"]}


# ---------------------------------------------------------------- wake word

WAKE = {}


def reset_wake():
    WAKE.clear()
    WAKE.update({"available": True, "hint": None, "enabled": False, "capture": "client", "other_owner": None,
                 "surface": "auto", "detect_after": None, "profile": None, "owner": None, "paused": False,
                 "fed_bytes": 0, "feeds": 0, "detections": 0, "resumes": 0, "persisted": []})


reset_wake()


def wake_status(params):
    with LOCK:
        owner = WAKE["owner"] or WAKE["other_owner"]
        return {"listening": owner is not None, "owned_by_caller": WAKE["owner"] == "gui", "owner_surface": owner,
                "phrase": "hey hermes", "provider": "openwakeword", "configured_surface": WAKE["surface"],
                "available": WAKE["available"], "hint": WAKE["hint"], "enabled": WAKE["enabled"], "audio_silent": False,
                "capture": WAKE["capture"], "local_input_available": WAKE["capture"] == "local",
                "input_device": {"selector": None, "name": None, "error": None}, "sample_rate": 16000, "frame_length": 1280}


def wake_start(params):
    with LOCK:
        if not WAKE["available"]:
            return {"started": False, "reason": "unavailable", "hint": WAKE["hint"], "capture": WAKE["capture"]}
        if params.get("persist"):
            WAKE["enabled"] = True
            WAKE["persisted"].append(True)
        if not WAKE["enabled"]:
            return {"started": False, "reason": "disabled", "enabled_persisted": False}
        if WAKE["surface"] not in ("auto", "gui", "desktop"):
            return {"started": False, "reason": "disabled_for_surface"}
        if WAKE["other_owner"]:
            return {"started": False, "reason": "owned", "owner_surface": WAKE["other_owner"]}
        WAKE["owner"], WAKE["paused"], WAKE["fed_bytes"] = "gui", False, 0
        return {"started": True, "phrase": "hey hermes", "provider": "openwakeword", "owner_surface": "gui",
                "enabled_persisted": bool(params.get("persist")), "capture": WAKE["capture"],
                "sample_rate": 16000, "frame_length": 1280}


def wake_stop(params):
    with LOCK:
        mine = WAKE["owner"] == "gui"
        WAKE["owner"] = None
        if params.get("persist"):
            WAKE["enabled"] = False
            WAKE["persisted"].append(False)
        return {"stopped": mine, "disabled_persisted": bool(params.get("persist")), "reason": None if mine else "not_owner"}


def wake_pause(params):
    with LOCK:
        WAKE["paused"] = True
        return {"paused": True, "reason": None}


def wake_resume(params):
    with LOCK:
        WAKE["paused"], WAKE["fed_bytes"] = False, 0
        WAKE["resumes"] += 1
        return {"resumed": True, "reason": None}


def wake_feed(params):
    raw = params.get("pcm") or params.get("pcm_b64")
    if not isinstance(raw, str) or not raw:
        raise B["RPCError"](4001, "wake.feed requires base64 pcm")
    try:
        pcm = base64.b64decode(raw, validate=True)
    except ValueError as error:
        raise B["RPCError"](4001, f"invalid base64 pcm: {error}")
    if len(pcm) > 64000:
        raise B["RPCError"](4001, "pcm frame too large")
    if params.get("sample_rate") not in (None, 0, 16000):
        raise B["RPCError"](4001, "wake.feed only accepts 16 kHz PCM")
    detection = None
    with LOCK:
        if WAKE["owner"] != "gui" or WAKE["capture"] == "local":
            return {"fed": False, "reason": "not_owner"}
        if not pcm:
            return {"fed": False, "reason": "empty"}
        WAKE["feeds"] += 1
        if WAKE["paused"]:
            return {"fed": True, "reason": None}
        WAKE["fed_bytes"] += len(pcm)
        after = WAKE["detect_after"]
        if after is not None and WAKE["fed_bytes"] >= after * 32000:
            # Hermes pauses the detector before it says so, until wake.resume.
            WAKE["paused"], WAKE["fed_bytes"] = True, 0
            WAKE["detections"] += 1
            detection = {"phrase": "hey hermes", "profile": WAKE["profile"], "start_new_session": True}
    if detection:
        frame = {"jsonrpc": "2.0", "method": "event", "params": {"type": "wake.detected", "session_id": "", "payload": detection}}
        with B["LOCK"]:
            peers = list(B["CLIENTS"])
        for peer in peers:
            try:
                peer.send(frame)
            except OSError:
                pass
    return {"fed": True, "reason": None}


def wake_switch(query, body):
    with LOCK:
        for key in ("available", "enabled"):
            if key in (body or {}):
                WAKE[key] = bool(body[key])
        for key in ("hint", "other_owner", "profile"):
            if key in (body or {}):
                WAKE[key] = body[key] or None
        if (body or {}).get("capture") in ("client", "local"):
            WAKE["capture"] = body["capture"]
        if "surface" in (body or {}):
            WAKE["surface"] = body["surface"] or "auto"
        if "detect_after" in (body or {}):
            WAKE["detect_after"] = None if body["detect_after"] is None else float(body["detect_after"])
        return 200, dict(WAKE)


def wake_state(query, body):
    with LOCK:
        return 200, dict(WAKE)


def mock_turns(query, body):
    with LOCK:
        return 200, {"turns": list(TURNS), "spoken": list(SPOKEN), "speaks": list(SPEAKS), "previews": list(PREVIEWS),
                     "files": sorted(FILES), "live": list(LIVE), "whole": list(WHOLE)}


# ---------------------------------------------------------------- files


def files_stream(handler, query, head=False):
    """As Hermes's stream_managed_file: the profile, the path, the file, the read guard, then the
    suffix (media only), with Range. A project's pictures and videos (inspector.py `MEDIA`) are
    served alongside the attached files."""
    refusal = profile_or_404(query)
    if refusal:
        return handler.send_json(*refusal)
    path = (query.get("path") or [""])[0]
    # Hermes expands a home path first (`Path.expanduser`).
    if path == "~" or path.startswith("~/"):
        path = "/Users/studio" + path[1:]
    if not path.startswith("/"):
        return handler.send_json(400, {"detail": "Path must be absolute"})
    if ".." in path.split("/"):
        return handler.send_json(400, {"detail": "Path cannot contain '..'"})
    with LOCK:
        data = FILES.get(path)
    if data is None and B.get("PROJECT_MEDIA"):
        data = B["PROJECT_MEDIA"](path)
    if data is None:
        return handler.send_json(404, {"detail": "File not found"})
    if B.get("SENSITIVE_PATH") and B["SENSITIVE_PATH"](path):
        return handler.send_json(403, {"detail": "Access to sensitive files is not allowed"})
    if not path.lower().endswith(MEDIA_EXTENSIONS):
        return handler.send_json(415, {"detail": "Unsupported media type"})
    content_type = {"m4a": "audio/mp4", "mp3": "audio/mpeg", "wav": "audio/wav", "ogg": "audio/ogg",
                    "mp4": "video/mp4", "mov": "video/quicktime"}.get(path.rsplit(".", 1)[-1].lower(), "application/octet-stream")
    start, end, status = 0, len(data) - 1, 200
    ranged = handler.headers.get("Range") or ""
    if ranged.startswith("bytes="):
        first, _, last = ranged[6:].partition("-")
        start = int(first) if first else max(0, len(data) - int(last or 0))
        end = min(len(data) - 1, int(last)) if first and last else len(data) - 1
        if start >= len(data):
            handler.send_response(416)
            handler.send_header("Content-Range", f"bytes */{len(data)}")
            handler.send_header("Content-Length", "0")
            handler.end_headers()
            return
        status = 206
    chunk = data[start:end + 1]
    handler.send_response(status)
    handler.send_header("Content-Type", content_type)
    handler.send_header("Accept-Ranges", "bytes")
    handler.send_header("Content-Disposition", "inline")
    handler.send_header("X-Content-Type-Options", "nosniff")
    if status == 206:
        handler.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
    handler.send_header("Content-Length", str(len(chunk)))
    handler.end_headers()
    if not head:
        handler.wfile.write(chunk)


def add_file(path, data):
    with LOCK:
        FILES[path] = data


# ---------------------------------------------------------------- sockets


def send_binary(peer, data):
    header = bytearray([0x82])
    if len(data) < 126:
        header.append(len(data))
    elif len(data) < 65536:
        header += bytes([126]) + struct.pack(">H", len(data))
    else:
        header += bytes([127]) + struct.pack(">Q", len(data))
    with peer.write_lock:
        if not peer.alive:
            return
        try:
            peer.handler.wfile.write(bytes(header) + data)
            peer.handler.wfile.flush()
        except (OSError, ValueError):
            peer.alive = False


def speak_stream(handler, query):
    peer = B["accept_socket"](handler, query)
    if peer is None:
        return
    refusal = profile_or_404(query)
    if refusal:
        return peer.close(4404, refusal[1]["detail"])
    stop = threading.Event()
    texts = []
    done = threading.Event()
    arrived = threading.Condition()

    def reader():
        while peer.alive:
            message = peer.recv()
            if message is None:
                stop.set()
                break
            try:
                frame = json.loads(message)
            except ValueError:
                stop.set()   # anything that isn't JSON counts as barge-in, as in Hermes
                break
            with arrived:
                if frame.get("stop"):
                    stop.set()
                if frame.get("text"):
                    texts.append(str(frame["text"]))
                if frame.get("done"):
                    done.set()
                arrived.notify_all()
            if stop.is_set():
                break
        with arrived:
            arrived.notify_all()

    threading.Thread(target=reader, daemon=True).start()
    with LOCK:
        mode = STATE["tts"]
        STATE["tts_streams"] += 1
        if mode == "fail-nth":
            mode = "fallback" if STATE["tts_streams"] == STATE["n"] else "stream"
        elif mode == "ogg-speak":
            mode = "fallback"
        # No credentials: Hermes's sentence synthesis fails and produced nothing.
        if not can_speak(profile_name(query)):
            mode = "fallback"
    started = False
    while peer.alive and not stop.is_set():
        with arrived:
            while not texts and not done.is_set() and not stop.is_set() and peer.alive:
                arrived.wait(0.5)
            pending = list(texts)
            texts.clear()
        if mode in ("fallback", "broken") and (pending or done.is_set()):
            peer.send({"type": "fallback"})
            break
        if mode == "error" and (pending or done.is_set()):
            peer.send({"type": "error", "message": "Speech synthesis failed"})
            return peer.close(1011, "")
        if mode == "stall" and (pending or done.is_set()):
            peer.send({"type": "start", "sample_rate": RATE, "channels": 1})
            while peer.alive and not stop.is_set():
                stop.wait(0.5)
            break
        if mode == "empty":
            pending = []   # the provider answered with no audio for words it should have said
        for text in pending:
            with LOCK:
                _, voice, _ = tts_voice(profile_name(query))
                SPOKEN.append({"text": text, "profile": (query.get("profile") or [None])[0], "voice": voice, "at": time.time()})
            pcm = speechlike(text)
            offset = 0
            if not started:
                time.sleep(0.25 if mode != "slow" else 2.5)   # time to first audio
                if mode == "pcm-before-start":
                    send_binary(peer, pcm[:4800])
                    offset = 4800
                peer.send({"type": "start", "sample_rate": RATE, "channels": 1})
                started = True
            # Provider-sized chunks, not sample-aligned.
            while offset < len(pcm) and not stop.is_set() and peer.alive:
                size = 4801 if (offset // 4801) % 3 == 0 else 4800
                send_binary(peer, pcm[offset:offset + size])
                offset += size
                time.sleep(0.02)
        if done.is_set() and not texts:
            if mode == "close-no-end":
                return peer.close(1011, "")
            if not started:
                peer.send({"type": "start", "sample_rate": RATE, "channels": 1})
            peer.send({"type": "end"})
            break
    peer.close(1000, "")


def transcribe_stream(handler, query):
    peer = B["accept_socket"](handler, query)
    if peer is None:
        return
    with LOCK:
        streaming = live_stt(profile_name(query))
        transcript = STATE["transcript"]
        failure = STATE["stt_live_fail"]
    if not streaming:
        peer.send({"type": "error", "message": "no live STT for the configured provider"})
        return peer.close(1000, "")
    # The first frame says the rate; anything else ends the session without a word, as Hermes.
    first = peer.recv()
    try:
        rate = int(json.loads(first).get("sample_rate"))
        if not 8000 <= rate <= 48000:
            raise ValueError
    except (TypeError, ValueError, AttributeError):
        return peer.close(1000, "")
    turn = {"sample_rate": rate, "bytes": 0, "ended": "cancelled"}
    with LOCK:
        LIVE.append(turn)
    words, shown = transcript.split(), ""
    while peer.alive:
        message = peer.recv(binary=True)
        if message is None:
            return
        if isinstance(message, (bytes, bytearray)):
            with LOCK:
                turn["bytes"] += len(message)
            # About one word per 0.4 s heard, all of them so far each time, only when it changes.
            heard = " ".join(words[:min(len(words), int(turn["bytes"] / (rate * 2) / 0.4) + 1)])
            if heard != shown:
                shown = heard
                peer.send({"type": "partial", "text": heard})
            continue
        try:
            frame = json.loads(message)
        except ValueError:
            return peer.close(1000, "")
        if isinstance(frame, dict) and frame.get("eos"):
            with LOCK:
                turn["ended"] = "failed" if failure else "final"
            if failure:
                peer.send({"type": "error", "message": failure})
            else:
                peer.send({"type": "final", "transcript": transcript, "provider": "openai"})
            return peer.close(1000, "")


# ---------------------------------------------------------------- live voice calls (docs/voice.md)
#
# Hermes v1.0.4 (speech/voice/live_engines.py, hermes_cli/web_routers/audio.py): four engines, Auto
# picks the first ready one in AUTO_ORDER, socket engines get a short-lived token for the vendor, and
# GPT-Live answers an SDP offer. The vendors here are local sockets on this mock: nothing reaches a
# real one.

ENGINES = ("gpt-live", "grok-live", "gemini-live", "elevenlabs-live")
AUTO_ORDER = ("gpt-live", "grok-live", "gemini-live")
MODES = ("auto", "chained") + ENGINES
SECTION = {engine: engine.replace("-", "_") for engine in ENGINES}
# The Grok model isn't in Hermes's config defaults; this name is the mock's own.
ENGINE_DEFAULTS = {
    "gpt-live": {"model": "gpt-live-1.1", "voice": "cedar", "auth": "auto"},
    "grok-live": {"model": "grok-voice-latest", "voice": "ara", "auth": "auto"},
    "gemini-live": {"model": "gemini-3.8-live", "voice": "Kore"},
    "elevenlabs-live": {"model": "eleven_realtime_v1_mini", "voice": "brian"},
}
GREETING = "Hey, what can I do?"
NO_ENGINE = "no realtime voice credential (OpenAI, xAI or Gemini)"
REASONS = {
    "gpt-live": "no OpenAI API key (set OPENAI_API_KEY or voice.gpt_live.api_key)",
    "grok-live": "Sign in with your xAI account (SuperGrok / X Premium+) or add an xAI API key",
    "gemini-live": "no Gemini API key (set GEMINI_API_KEY, GOOGLE_API_KEY, or voice.gemini_live.api_key)",
    "elevenlabs-live": "no ElevenLabs API key (set ELEVENLABS_API_KEY or voice.elevenlabs_live.api_key)",
}
# 503 for a missing credential (MissingLiveCredential's client_error).
MISSING = {
    "gpt-live": "GPT-Live needs an OpenAI API key (OPENAI_API_KEY or voice.gpt_live.api_key)",
    "grok-live": "Grok Voice needs an xAI credential: " + REASONS["grok-live"],
    "gemini-live": "Gemini Live needs a Gemini API key (set GEMINI_API_KEY, GOOGLE_API_KEY, or "
                   "voice.gemini_live.api_key)",
    "elevenlabs-live": "ElevenLabs needs an API key: " + REASONS["elevenlabs-live"],
}
# (engine name, vendor, key) for live_auth.py's "rejected the API key" refusal.
VENDORS = {"gpt-live": ("GPT-Live", "OpenAI", "OPENAI_API_KEY"), "grok-live": ("Grok Voice", "xAI", "XAI_API_KEY"),
           "gemini-live": ("Gemini Live", "Gemini", "GEMINI_API_KEY"),
           "elevenlabs-live": ("ElevenLabs", "ElevenLabs", "ELEVENLABS_API_KEY")}
# 502 with a string: the vendor answered something Hermes couldn't use.
FAILED = {
    "gpt-live": "GPT-Live: could not reach OpenAI (timed out). Check your connection and try again.",
    "grok-live": "xAI returned no realtime client secret",
    "gemini-live": "Gemini did not return an ephemeral session token.",
    "elevenlabs-live": "ElevenLabs refused the realtime session (429): too many concurrent sessions",
}
GEMINI_MODELS = [
    {"id": "gemini-3.8-live", "label": "Gemini 3.8 Live",
     "description": "Fast spoken conversation", "conversational": True},
    {"id": "gemini-2.5-flash-native-audio-latest", "label": "Gemini 2.5 Flash Native Audio",
     "description": "Natural speech with longer thinking", "conversational": True},
]
OUTCOMES = ("confirmed", "handed_off", "unconfirmed", "unknown")
CLOSES = ("closed", "drop", "session_limit", "go_away")
TOKEN_TTL = {"grok-live": 300, "elevenlabs-live": 300, "gemini-live": 1800}
VENDOR_PATH = {"grok-live": "grok", "elevenlabs-live": "elevenlabs", "gemini-live": "gemini"}
HEARD = "What's on my calendar today?"
TOOLS = [
    {"type": "function", "name": "ask_hermes", "description": "Hand a task or question to Hermes.",
     "parameters": {"type": "object", "properties": {"request": {"type": "string"}}, "required": ["request"]}},
    {"type": "function", "name": "steer_hermes", "description": "Change the task Hermes is working on.",
     "parameters": {"type": "object", "properties": {"instruction": {"type": "string"}},
                    "required": ["instruction"]}},
    {"type": "function", "name": "cancel_hermes", "description": "Stop the task Hermes is working on.",
     "parameters": {"type": "object", "properties": {}}},
]

LIVE_DEFAULTS = {"legacy": False, "mode": None}  # from --voice-live-legacy and --voice-live
CALL = {}        # the live-call switches (POST /api/mock/voice-live)
TOKENS = {}      # token -> {engine, profile, expires, model, voice}: what session minted
MINTED = {}      # release id -> engine: what GPT-Live sessions handed out
RELEASES = []    # each POST /api/audio/voice-live/release
VENDOR = []      # each vendor socket: engine, what the client sent, how it ended
ASIDES = []      # each voice_aside prompt.submit, session.redirect and session.steer carried
HANDLES = set()  # Gemini session resumption handles the mock issued


def reset_call():
    with LOCK:
        CALL.clear()
        CALL.update({"legacy": LIVE_DEFAULTS["legacy"], "mode": LIVE_DEFAULTS["mode"],
                     "engines": {engine: {} for engine in ENGINES}, "greeting": True, "protocol": None,
                     "auth_fallback": None, "release_id": None, "release_outcome": "confirmed",
                     "session_error": {}, "status_fail": False, "gemini_models": "ok", "heard": HEARD, "heard_pace": 0, "session_delay": 0.0,
                     "vendor_close": None, "close_after": 0.0})
        TOKENS.clear()
        MINTED.clear()
        RELEASES.clear()
        VENDOR.clear()
        ASIDES.clear()
        HANDLES.clear()


reset_call()


def saved_voice(profile):
    """The profile's saved `voice` section (call with LOCK held)."""
    return (PROFILE_CONFIG.get(profile) or {}).get("voice") or {}


def forget_saved(*path):
    """A switch wins over a value saved before it: drops voice.<path> from every profile (LOCK held)."""
    for config in PROFILE_CONFIG.values():
        section = config.get("voice")
        for key in path[:-1]:
            section = section.get(key) if isinstance(section, dict) else None
        if isinstance(section, dict):
            section.pop(path[-1], None)


def selected_mode(profile):
    """voice.voice_chat_mode, else the switch, else Hermes Voice until Realtime is on (LOCK held)."""
    mode = saved_voice(profile).get("voice_chat_mode")
    if mode is None:
        mode = CALL["mode"]
    if mode is None:
        mode = "gpt-live" if STATE["realtime"] else "chained"
    mode = str(mode).strip().lower()
    return mode if mode in MODES else "auto"


def greeting_on(profile):
    saved = saved_voice(profile).get("greeting")
    return CALL["greeting"] if saved is None else truthy(saved)


def truthy(value):
    if isinstance(value, str):
        return value.strip().lower() in ("1", "true", "yes", "on")
    return bool(value)


def engine_credentials(engine, profile):
    """Returns (has_sub, has_key, has_nous) for `engine` on `profile` (LOCK held)."""
    keys = ENV_SET.get(profile, set())
    section = saved_voice(profile).get(SECTION[engine]) or {}
    has_config_key = bool(section.get("api_key"))
    if engine == "gpt-live":
        return (bool(STATE["codex_oauth"]),
                bool(STATE["key"] or "OPENAI_API_KEY" in keys or has_config_key),
                bool(STATE.get("nous_oauth", False)))
    if engine == "grok-live":
        return (bool(STATE["xai_oauth"]),
                bool("XAI_API_KEY" in keys or has_config_key),
                None)
    if engine == "gemini-live":
        return (False,
                bool({"GEMINI_API_KEY", "GOOGLE_API_KEY", "GEMINI_LIVE_API_KEY"} & keys or has_config_key),
                None)
    return (False, bool("ELEVENLABS_API_KEY" in keys or has_config_key), None)


def engine_ready(engine, profile):
    """The switch when set, else the credential Hermes would look for (LOCK held)."""
    override = CALL["engines"][engine].get("available")
    if override is not None:
        return bool(override)
    has_sub, has_key, has_nous = engine_credentials(engine, profile)
    if engine == "gpt-live":
        return bool(has_sub or has_key or has_nous)
    if engine == "grok-live":
        return bool(has_sub or has_key)
    return has_key


def engine_row(engine, profile):
    section = saved_voice(profile).get(SECTION[engine]) or {}
    defaults = ENGINE_DEFAULTS[engine]
    switch = CALL["engines"][engine]
    has_sub, has_key, has_nous = engine_credentials(engine, profile)
    auth = section.get("auth") or switch.get("auth") or defaults.get("auth")
    ready = engine_ready(engine, profile)
    creds = {"subscription": has_sub, "api_key": has_key}
    if engine == "gpt-live":
        creds["nous"] = bool(has_nous)
    source = None
    if ready:
        if engine == "gpt-live":
            if auth == "subscription" or (auth == "auto" and has_sub):
                source = "ChatGPT sign-in" if has_sub else ("OpenAI API key" if has_key else None)
            elif auth == "api_key" or (auth == "auto" and has_key):
                source = "OpenAI API key" if has_key else None
            elif auth == "nous" or (auth == "auto" and has_nous):
                source = "Nous credits" if has_nous else None
        elif engine == "grok-live":
            if auth == "subscription" or (auth == "auto" and has_sub):
                source = "xAI sign-in" if has_sub else ("xAI API key" if has_key else None)
            elif has_key:
                source = "xAI API key"
        elif engine == "gemini-live":
            source = "Gemini API key"
        elif engine == "elevenlabs-live":
            source = "ElevenLabs API key"
    row = {"available": ready, "reason": None if ready else (switch.get("reason") or REASONS[engine]),
           "model": section.get("model") or defaults["model"], "voice": section.get("voice") or defaults["voice"],
           "credentials": creds, "source": source}
    if "auth" in defaults:
        row["auth"] = auth
    return row


def live_status(profile):
    """live_engines.py's status: the selected mode resolved to an engine, and every engine's row."""
    rows = {engine: engine_row(engine, profile) for engine in ENGINES}
    selected = selected_mode(profile)
    mode = selected
    if selected == "auto":
        mode = next((engine for engine in AUTO_ORDER if rows[engine]["available"]), None)
    plain = rows["gpt-live"]
    if mode is None:
        head = {"mode": "chained", "available": False, "reason": NO_ENGINE}
    elif mode == "chained":
        head = {"mode": "chained", "available": True, "reason": None}
    else:
        plain = rows[mode]
        head = {"mode": mode, "available": plain["available"], "reason": plain["reason"]}
    return {"ok": True, "selected": selected, **head, "model": plain["model"], "voice": plain["voice"],
            "greeting": greeting_on(profile), "engines": rows}


def voice_live_status(query, body):
    with LOCK:
        legacy, failing = CALL["legacy"], CALL["status_fail"]
    if legacy:
        return legacy_status(query, body)
    refusal = profile_or_404(query)
    if refusal:
        return refusal
    if failing:
        return 500, {"detail": "Voice live status failed"}
    with LOCK:
        return 200, live_status(profile_name(query))


def unknown_engine(body):
    named = str((body or {}).get("engine") or "gpt-live").strip()
    return (None, (400, {"detail": f"unknown live voice engine: {named!r}"})) if named not in ENGINES else (named, None)


def rejected(engine):
    name, vendor, key = VENDORS[engine]
    return {"kind": "api_key_rejected", "key": key,
            "message": f"{name}: {vendor} rejected the API key (401: invalid key). Replace {key} in "
                       "Settings → Providers → API keys."}


def auth_fallback():
    """The switched-on fallback, in live_auth.py's shape (LOCK held)."""
    fallback = CALL["auth_fallback"]
    if not fallback:
        return None
    reason = "refused" if fallback.get("reason") == "refused" else "quota"
    return {"reason": reason, "status": 403 if reason == "refused" else 429,
            "detail": fallback.get("detail") or ("voice allowance used up" if reason == "quota"
                                                 else "this account can't start live voice"),
            "from": fallback.get("from") or "subscription", "to": fallback.get("to") or "api_key"}


def session_update(engine, model, voice):
    """What the client sends the vendor first, verbatim (realtime-socket.ts)."""
    rate = 16000 if engine == "grok-live" else 24000
    turns = ({"type": "server_vad", "silence_duration_ms": 700} if engine == "grok-live"
             else {"type": "semantic_vad"})
    return {"type": "session.update", "session": {
        "model": model, "voice": voice, "instructions": "You are Hermes's voice. Hand real work to Hermes.",
        "turn_detection": turns, "input_audio_transcription": {"model": "mock-transcribe"},
        "audio": {"input": {"format": {"type": "audio/pcm", "rate": rate}},
                  "output": {"format": {"type": "audio/pcm", "rate": rate}}},
        "tools": TOOLS}}


def voice_live_session(query, body):
    with LOCK:
        legacy = CALL["legacy"]
    if legacy:
        return legacy_session(query, body)
    refusal = profile_or_404(query, body)
    if refusal:
        return refusal
    body = body if isinstance(body, dict) else {}
    engine, refusal = unknown_engine(body)
    if refusal:
        return refusal
    sdp = str(body.get("sdp") or "")
    if engine == "gpt-live" and not sdp.strip():
        return 400, {"detail": "An SDP offer is required"}
    profile = profile_name(query, body)
    with LOCK:
        injected = CALL["session_error"].get(engine)
        ready = engine_ready(engine, profile)
        row = engine_row(engine, profile)
        greeting = GREETING if greeting_on(profile) else ""
        fallback = auth_fallback() if engine in ("gpt-live", "grok-live") else None
        protocol = CALL["protocol"]
        release = CALL["release_id"]
        delay = CALL["session_delay"]
    if delay:
        time.sleep(delay)
    if injected == "missing" or (injected is None and not ready):
        return 503, {"detail": MISSING[engine]}
    if injected == "rejected":
        return 502, {"detail": rejected(engine)}
    if injected == "failed":
        return 502, {"detail": FAILED[engine]}
    model = str(body.get("model") or row["model"])
    voice = str(body.get("voice") or row["voice"])
    if engine == "gpt-live":
        # The vendor reads the offer byte for byte: without its last CRLF it can't parse it.
        if not sdp.endswith("\r\n"):
            return 502, {"detail": "failed to unmarshal SDP: EOF"}
        answer = {"ok": True, "session": {"id": f"sess_mock_{uuid.uuid4().hex[:8]}"},
                  "transport": {"type": "webrtc", "sdp": SDP_ANSWER}, "engine": engine, "greeting": greeting}
        if protocol:
            answer["protocol"] = protocol
        if release:
            release = release if isinstance(release, str) else f"rel_mock_{uuid.uuid4().hex[:8]}"
            with LOCK:
                MINTED[release] = engine
            answer["release_id"] = release
        if fallback:
            answer["auth_fallback"] = fallback
        return 200, answer
    token = f"mock-{VENDOR_PATH[engine]}-{uuid.uuid4().hex}"
    expires = int(time.time()) + TOKEN_TTL[engine]
    with LOCK:
        TOKENS[token] = {"engine": engine, "profile": profile, "expires": expires, "model": model, "voice": voice,
                         "no_search": bool(body.get("no_search"))}
    url = f"ws://127.0.0.1:{B['CONFIG']['port']}/api/mock/voice-vendor/{VENDOR_PATH[engine]}"
    if engine == "gemini-live":
        with LOCK:
            resumed = str(body.get("resume_handle") or "") in HANDLES
        return 200, {"token": token, "ws_url": url, "model": model, "voice": voice, "expires_at": expires,
                     "resumed": resumed, "engine": engine, "greeting": greeting}
    answer = {"token": token, "expires_at": expires, "url": f"{url}?model={model}" if engine == "grok-live" else url,
              "model": model, "voice": voice, "session_update": session_update(engine, model, voice),
              "engine": engine, "greeting": greeting}
    if fallback:
        answer["auth_fallback"] = fallback
    return 200, answer


def voice_live_release(query, body):
    with LOCK:
        legacy = CALL["legacy"]
    if legacy:
        return 404, {"detail": "Not Found"}
    engine, refusal = unknown_engine(body)
    if refusal:
        return refusal
    release = str((body or {}).get("release_id") or "")
    with LOCK:
        if engine != "gpt-live":
            outcome = "unknown"
        elif MINTED.pop(release, None):
            outcome = CALL["release_outcome"]
        else:
            outcome = "unconfirmed"
        # The usage figures are the mock's own: Hermes passes on what Nous reports.
        usage = {"seconds": 42, "credits": 0.035} if outcome in ("confirmed", "handed_off") else None
        RELEASES.append({"engine": engine, "release_id": release, "outcome": outcome, "at": time.time()})
    return 200, {"ok": True, "outcome": outcome, "usage": usage}


def gemini_models(query, body):
    with LOCK:
        legacy = CALL["legacy"]
    if legacy:
        return 404, {"detail": "Not Found"}
    refusal = profile_or_404(query)
    if refusal:
        return refusal
    default = ENGINE_DEFAULTS["gemini-live"]["model"]
    with LOCK:
        ready = engine_ready("gemini-live", profile_name(query))
        listing = CALL["gemini_models"]
    if not ready:
        return 200, {"ok": True, "available": False, "models": [], "default": default}
    if listing == "fail":
        return 502, {"detail": "Gemini model list failed (503): the service is unavailable"}
    return 200, {"ok": True, "available": True, "models": [] if listing == "empty" else [dict(row) for row in GEMINI_MODELS], "default": default}


def call_state():
    with LOCK:
        state = json.loads(json.dumps(CALL))
        state.update(releases=list(RELEASES), vendor=json.loads(json.dumps(VENDOR)), asides=list(ASIDES),
                     tokens=len(TOKENS))
    return state


def call_switch(query, body):
    body = body if isinstance(body, dict) else {}
    with LOCK:
        for engine in (body.get("engines") or {}):
            if engine not in ENGINES:
                return 400, {"detail": f"unknown live voice engine: {engine!r}"}
        if body.get("release_outcome", "confirmed") not in OUTCOMES:
            return 400, {"detail": f"release_outcome is one of {', '.join(OUTCOMES)}"}
        if body.get("vendor_close") not in CLOSES + (None,):
            return 400, {"detail": f"vendor_close is one of {', '.join(CLOSES)} or null"}
        close_after = None
        if "close_after" in body:
            raw = body["close_after"]
            if raw is None:
                close_after = 0.0
            else:
                try:
                    if isinstance(raw, bool):
                        raise TypeError
                    close_after = max(0.0, float(raw))
                except (ValueError, TypeError):
                    return 400, {"detail": "close_after must be a number"}
        if "legacy" in body:
            CALL["legacy"] = bool(body["legacy"])
        if "mode" in body:
            CALL["mode"] = None if body["mode"] is None else str(body["mode"])
            forget_saved("voice_chat_mode")
        for engine, settings in (body.get("engines") or {}).items():
            for key in ("available", "auth", "reason"):
                if key in (settings or {}):
                    CALL["engines"][engine][key] = settings[key]
            if "auth" in (settings or {}):
                forget_saved(SECTION[engine], "auth")
        if "greeting" in body:
            CALL["greeting"] = bool(body["greeting"])
            forget_saved("greeting")
        if "protocol" in body:
            CALL["protocol"] = "frameless_bidi" if body["protocol"] == "frameless_bidi" else None
        if "auth_fallback" in body:
            CALL["auth_fallback"] = dict(body["auth_fallback"]) if isinstance(body["auth_fallback"], dict) else None
        if "release_id" in body:
            value = body["release_id"]
            CALL["release_id"] = value if value is True or (isinstance(value, str) and value) else None
        if "release_outcome" in body:
            CALL["release_outcome"] = body["release_outcome"]
        if "session_error" in body:
            errors = body["session_error"] or {}
            CALL["session_error"] = {engine: kind for engine, kind in errors.items()
                                     if engine in ENGINES and kind in ("missing", "rejected", "failed")}
        for key in ("status_fail",):
            if key in body:
                CALL[key] = bool(body[key])
        if "gemini_models" in body:
            CALL["gemini_models"] = body["gemini_models"] if body["gemini_models"] in ("fail", "empty") else "ok"
        if "heard" in body:
            words = body["heard"] or HEARD
            CALL["heard"] = [str(line) for line in words] if isinstance(words, list) else str(words)
        if "heard_pace" in body:
            CALL["heard_pace"] = float(body["heard_pace"] or 0)
        if "session_delay" in body:
            CALL["session_delay"] = max(0.0, float(body["session_delay"] or 0))
        if "vendor_close" in body:
            CALL["vendor_close"] = body["vendor_close"]
        if "oauth_prefill" in body:
            STATE["oauth_prefill"] = bool(body["oauth_prefill"])
        if close_after is not None:
            CALL["close_after"] = close_after
    return 200, call_state()


# ---------------------------------------------------------------- the vendors' sockets


def vendor_route(engine):
    def route(handler, query):
        key = handler.headers.get("Sec-WebSocket-Key")
        if not key or (handler.headers.get("Upgrade") or "").lower() != "websocket":
            handler.send_json(400, {"detail": "Expected a WebSocket upgrade"})
            return
        offered = [p.strip() for p in (handler.headers.get("Sec-WebSocket-Protocol") or "").split(",") if p.strip()]
        token, chosen = None, None
        if engine == "grok-live":
            secret = next((p for p in offered if p.startswith("xai-client-secret.")), None)
            if secret:
                token, chosen = secret[len("xai-client-secret."):], secret
            elif (handler.headers.get("Authorization") or "").lower().startswith("bearer "):
                token = handler.headers["Authorization"][7:].strip()
        elif engine == "elevenlabs-live":
            secret = next((p for p in offered if p.startswith("openai-insecure-api-key.")), None)
            if secret and "realtime" in offered:
                token, chosen = secret[len("openai-insecure-api-key."):], "realtime"
        else:
            token = (query.get("access_token") or [None])[0]
        with LOCK:
            grant = TOKENS.get(token) if token else None
            if grant and (grant["engine"] != engine or grant["expires"] < time.time()):
                grant = None
            grant = dict(grant) if grant else None
        if grant is None:
            handler.send_json(401, {"error": {"code": 401, "message": "invalid or expired client secret"}})
            return
        accept = base64.b64encode(hashlib.sha1((key + B["WS_GUID"]).encode()).digest()).decode()
        lines = ["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
                 f"Sec-WebSocket-Accept: {accept}"]
        if chosen:
            lines.append(f"Sec-WebSocket-Protocol: {chosen}")
        handler.wfile.write(("\r\n".join(lines) + "\r\n\r\n").encode())
        handler.wfile.flush()
        handler.close_connection = True
        VendorCall(engine, B["Peer"](handler), grant).run()
    return route


CLOSE_WORDS = (("hang up", "closed"), ("drop the call", "drop"), ("time limit", "session_limit"),
               ("go away", "go_away"))
TOOL_WORDS = (("cancel_hermes", ("cancel",)), ("steer_hermes", ("steer", "instead")),
              ("ask_hermes", ("ask", "check", "calendar", "find", "look up", "remind")))


def tool_for(text):
    """The tool the live model would call for what it heard, by trigger word, or None for small talk."""
    lowered = f" {text.lower()} "
    for name, words in TOOL_WORDS:
        if any(re.search(rf"\b{re.escape(word)}\b", lowered) for word in words):
            if name == "ask_hermes":
                return name, {"request": text}
            if name == "steer_hermes":
                return name, {"instruction": text}
            return name, {}
    return None


def close_for(text):
    lowered = text.lower()
    return next((how for words, how in CLOSE_WORDS if words in lowered), None)


def word_chunks(text):
    words = text.split(" ")
    return [word + (" " if i < len(words) - 1 else "") for i, word in enumerate(words)]


class VendorCall:
    """One client on a vendor socket: OpenAI Realtime-style events for Grok and ElevenLabs, Gemini's
    BidiGenerateContent frames for Gemini. Hearing is scripted: about 1.5 s of audio (or a user text
    item) is heard as the switch's `heard` words, and a list of them is heard one after another."""

    def __init__(self, engine, peer, grant):
        self.engine, self.peer, self.grant = engine, peer, grant
        self.gemini = engine == "gemini-live"
        self.rate = 16000 if engine == "grok-live" else 24000
        self.input_rate = 16000 if engine in ("grok-live", "gemini-live") else 24000
        self.audio = 0
        self.reply = None          # threading.Event that stops the reply speaking now
        self.reply_id = None
        self.after_tool = False
        self.say_next = None
        self.lock = threading.Lock()
        self.record = {"engine": engine, "events": [], "audio_bytes": 0, "closed": None}
        with LOCK:
            VENDOR.append(self.record)
            self.close_after, self.scheduled = CALL["close_after"], CALL["vendor_close"]
            heard, self.pace = CALL["heard"], CALL["heard_pace"]
        # What it will hear, one utterance at a time, and the seconds of audio it hears each after.
        self.to_hear = list(heard) if isinstance(heard, list) else [heard]
        self.hears_at = 1.5

    def note(self, **event):
        with LOCK:
            self.record["events"].append(event)

    def send(self, frame):
        self.peer.send(frame)

    def run(self):
        if self.close_after and self.scheduled:
            timer = threading.Timer(self.close_after, self.end, (self.scheduled,))
            timer.daemon = True
            timer.start()
        if self.gemini:
            self.run_gemini()
        else:
            self.run_realtime()
        self.stop_reply()
        with LOCK:
            if self.record["closed"] is None:
                self.record["closed"] = "client"

    def end(self, how):
        """Ends the call the way a vendor does: a clean close, a dropped connection, the session cap, or
        Gemini's goAway with a handle to resume."""
        if not self.peer.alive:
            return
        with LOCK:
            self.record["closed"] = how
        self.stop_reply()
        if how == "drop":
            return self.peer.cut()
        if how == "session_limit":
            if self.gemini:
                self.send({"goAway": {"timeLeft": "0s"}})
            else:
                self.send({"type": "error", "event_id": f"event_{uuid.uuid4().hex[:8]}",
                           "error": {"type": "invalid_request_error", "code": "session_expired",
                                     "message": "Your session hit the maximum duration of 10 minutes."}})
            return self.peer.close(1000, "session limit")
        if how == "go_away" and self.gemini:
            self.send({"goAway": {"timeLeft": "1s"}})
            self.send({"sessionResumptionUpdate": {"newHandle": self.new_handle(), "resumable": True}})
        self.peer.close(1000, "")

    def new_handle(self):
        handle = f"mock-resume-{uuid.uuid4().hex[:12]}"
        with LOCK:
            HANDLES.add(handle)
        return handle

    # ------------------------------------------------ OpenAI Realtime style (Grok, ElevenLabs)

    def run_realtime(self):
        self.send({"type": "session.created", "event_id": f"event_{uuid.uuid4().hex[:8]}",
                   "session": {"id": f"sess_{uuid.uuid4().hex[:8]}", "model": self.grant["model"],
                               "voice": self.grant["voice"]}})
        while self.peer.alive:
            message = self.peer.recv()
            if message is None:
                break
            try:
                frame = json.loads(message)
            except ValueError:
                self.send({"type": "error", "error": {"type": "invalid_request_error", "code": "invalid_json",
                                                      "message": "The message isn't valid JSON."}})
                continue
            if isinstance(frame, dict):
                self.realtime_event(frame)

    def realtime_event(self, frame):
        kind = frame.get("type")
        if kind == "session.update":
            session = frame.get("session") or {}
            output = ((session.get("audio") or {}).get("output") or {}) if self.engine == "elevenlabs-live" else session
            self.note(type=kind, keys=sorted(session), voice=output.get("voice"))
            self.send({"type": "session.updated", "session": dict(session, model=self.grant["model"])})
        elif kind == "input_audio_buffer.append":
            try:
                size = len(base64.b64decode(str(frame.get("audio") or "")))
            except ValueError:
                size = 0
            self.audio += size
            with LOCK:
                self.record["audio_bytes"] += size
            self.hear_audio()
        elif kind == "input_audio_buffer.commit":
            self.note(type=kind)
            self.send({"type": "input_audio_buffer.committed", "item_id": f"item_{uuid.uuid4().hex[:8]}"})
        elif kind == "conversation.item.create":
            self.item_create(frame.get("item") or {})
        elif kind == "response.create":
            self.note(type=kind)
            text = self.say_next or ("On it." if self.after_tool else "Sure.")
            self.say_next, self.after_tool = None, False
            self.speak(text)
        elif kind == "response.cancel":
            self.note(type=kind)
            self.stop_reply()
        elif kind == "conversation.item.truncate":
            self.note(type=kind, item_id=frame.get("item_id"), audio_end_ms=frame.get("audio_end_ms"))
            self.stop_reply()
            self.send({"type": "conversation.item.truncated", "item_id": frame.get("item_id"),
                       "content_index": frame.get("content_index", 0), "audio_end_ms": frame.get("audio_end_ms", 0)})
        else:
            self.note(type=str(kind))

    def item_create(self, item):
        kind = item.get("type")
        if kind == "function_call_output":
            self.note(type="function_call_output", call_id=item.get("call_id"), output=item.get("output"))
            self.after_tool = True
            return
        text = item.get("text") or "".join(str(part.get("text") or part.get("transcript") or "")
                                           for part in (item.get("content") or []) if isinstance(part, dict))
        if kind == "force_message":
            # Grok says a force_message item straight away.
            self.note(type="force_message", text=text)
            return self.speak(text)
        said = re.match(r"\s*<system>\s*Say this to the user now, word for word, then stop:\s*(.*?)\s*</system>\s*$",
                        text, re.S)
        if said:
            # ElevenLabs: the words wait for the client's response.create.
            self.note(type="say", text=said.group(1))
            self.say_next = said.group(1)
            return
        system_note = re.match(r"\s*<system>(.*?)</system>\s*$", text, re.S)
        if system_note:
            # Quiet system context / finished note: record silently without stopping an in-flight
            # spoken result or synthesizing user speech.
            self.note(type="system_note", text=system_note.group(1).strip())
            return
        if item.get("role") == "user" and text:
            self.note(type="user_text", text=text)
            return self.hear(text)
        self.note(type="conversation.item.create", item_type=str(kind))

    def hear_audio(self):
        """Hears the next of the switch's utterances once enough audio has come: the first after
        1.5 s, each later one after 5 s more."""
        if self.to_hear and self.audio >= self.input_rate * 2 * self.hears_at:
            self.hears_at += 5
            self.hear(self.to_hear.pop(0))

    def hear(self, text):
        """The client spoke: barge-in on the reply, the transcript of what was heard, then the reply."""
        self.stop_reply()
        item = f"item_{uuid.uuid4().hex[:8]}"
        if self.gemini:
            for chunk in word_chunks(text):
                self.send({"serverContent": {"inputTranscription": {"text": chunk}}})
                time.sleep(self.pace)
        else:
            self.send({"type": "input_audio_buffer.speech_started", "item_id": item, "audio_start_ms": 0})
            self.send({"type": "input_audio_buffer.speech_stopped", "item_id": item, "audio_end_ms": 1500})
            self.send({"type": "input_audio_buffer.committed", "item_id": item})
            so_far = ""
            for chunk in word_chunks(text):
                so_far += chunk
                if self.engine == "grok-live":
                    # Grok sends its guess at the whole utterance so far; each one replaces the last.
                    self.send({"type": "conversation.item.input_audio_transcription.updated", "item_id": item,
                               "content_index": 0, "transcript": so_far.strip()})
                else:
                    self.send({"type": "conversation.item.input_audio_transcription.delta", "item_id": item,
                               "content_index": 0, "delta": chunk})
                time.sleep(self.pace)
            self.send({"type": "conversation.item.input_audio_transcription.completed", "item_id": item,
                       "content_index": 0, "transcript": text})
        how = close_for(text)
        if how:
            return self.end(how)
        tool = tool_for(text)
        if tool:
            return self.call_tool(*tool)
        self.speak("Sure, I heard you.")

    def call_tool(self, name, arguments):
        call = f"call_{uuid.uuid4().hex[:8]}"
        self.note(type="tool_call", name=name, arguments=arguments, call_id=call)
        if self.gemini:
            return self.send({"toolCall": {"functionCalls": [{"id": call, "name": name, "args": arguments}]}})
        response, item = f"resp_{uuid.uuid4().hex[:8]}", f"item_{uuid.uuid4().hex[:8]}"
        encoded = json.dumps(arguments)
        self.send({"type": "response.created", "response": {"id": response, "status": "in_progress"}})
        self.send({"type": "response.output_item.added", "response_id": response,
                   "item": {"id": item, "type": "function_call", "call_id": call, "name": name}})
        self.send({"type": "response.function_call_arguments.done", "response_id": response, "item_id": item,
                   "call_id": call, "name": name, "arguments": encoded})
        self.send({"type": "response.done", "response": {"id": response, "status": "completed", "output": [
            {"type": "function_call", "id": item, "call_id": call, "name": name, "arguments": encoded}]}})

    def speak(self, text):
        """A spoken reply: transcript deltas and speech-like PCM16 audio, 100 ms a frame, from a thread
        so the client can cut in."""
        self.stop_reply()
        stop = threading.Event()
        response, item = f"resp_{uuid.uuid4().hex[:8]}", f"item_{uuid.uuid4().hex[:8]}"
        with self.lock:
            self.reply, self.reply_id = stop, response
        self.note(type="reply", text=text)
        threading.Thread(target=self.speak_out, args=(text, stop, response, item), daemon=True).start()

    def speak_out(self, text, stop, response, item):
        size = int(self.rate * 0.1) * 2
        chunks = word_chunks(text)
        count = max(4, len(chunks))
        speech = speechlike(text, self.rate).ljust(size * count, b"\0")
        if not self.gemini:
            self.send({"type": "response.created", "response": {"id": response, "status": "in_progress"}})
            self.send({"type": "response.output_item.added", "response_id": response,
                       "item": {"id": item, "type": "message", "role": "assistant"}})
        for i in range(count):
            if stop.is_set() or not self.peer.alive:
                break
            chunk = chunks[i] if i < len(chunks) else ""
            audio = base64.b64encode(speech[i * size:(i + 1) * size]).decode()
            if self.gemini:
                content = {"modelTurn": {"parts": [{"inlineData": {"mimeType": f"audio/pcm;rate={self.rate}",
                                                                   "data": audio}}]}}
                if chunk:
                    content["outputTranscription"] = {"text": chunk}
                self.send({"serverContent": content})
            else:
                if chunk:
                    self.send({"type": "response.output_audio_transcript.delta", "response_id": response,
                               "item_id": item, "delta": chunk})
                self.send({"type": "response.output_audio.delta", "response_id": response, "item_id": item,
                           "delta": audio})
            time.sleep(0.05)
        cancelled = stop.is_set()
        with self.lock:
            if self.reply is stop:
                self.reply = None
        if not self.peer.alive:
            return
        if self.gemini:
            self.send({"serverContent": {"interrupted": True}} if cancelled
                      else {"serverContent": {"generationComplete": True}})
            if not cancelled:
                self.send({"serverContent": {"turnComplete": True}})
            return
        if not cancelled:
            self.send({"type": "response.output_audio.done", "response_id": response, "item_id": item})
            self.send({"type": "response.output_audio_transcript.done", "response_id": response, "item_id": item,
                       "transcript": text})
        self.send({"type": "response.done",
                   "response": {"id": response, "status": "cancelled" if cancelled else "completed"}})

    def stop_reply(self):
        with self.lock:
            stop, self.reply = self.reply, None
        if stop:
            stop.set()

    # ------------------------------------------------ Gemini (BidiGenerateContent)

    def run_gemini(self):
        first = self.peer.recv()
        try:
            setup = json.loads(first)["setup"] if first is not None else None
        except (ValueError, KeyError, TypeError):
            setup = None
        if not isinstance(setup, dict):
            with LOCK:
                self.record["closed"] = "no_setup"
            if first is not None:
                self.peer.close(1007, "setup must be the first message")
            return
        resumption = setup.get("sessionResumption")
        handle = (resumption or {}).get("handle") if isinstance(resumption, dict) else None
        with LOCK:
            resumed = bool(handle) and handle in HANDLES
        speech = (setup.get("generationConfig") or {}).get("speechConfig") or {}
        voice = ((speech.get("voiceConfig") or {}).get("prebuiltVoiceConfig") or {}).get("voiceName")
        self.note(type="setup", model=setup.get("model"), voice=voice, resumption=resumption is not None,
                  resumed=resumed)
        self.send({"setupComplete": {}})
        if resumption is not None:
            self.send({"sessionResumptionUpdate": {"newHandle": self.new_handle(), "resumable": True}})
        while self.peer.alive:
            message = self.peer.recv()
            if message is None:
                break
            try:
                frame = json.loads(message)
            except ValueError:
                self.peer.close(1007, "Request contains an invalid argument.")
                break
            if isinstance(frame, dict):
                self.gemini_event(frame)

    def gemini_event(self, frame):
        if "realtimeInput" in frame:
            realtime = frame["realtimeInput"] or {}
            audio = realtime.get("audio") or {}
            if isinstance(audio, dict) and audio.get("data"):
                try:
                    size = len(base64.b64decode(str(audio["data"])))
                except ValueError:
                    size = 0
                self.audio += size
                with LOCK:
                    self.record["audio_bytes"] += size
                self.hear_audio()
            if realtime.get("text"):
                self.note(type="realtimeInput.text", text=realtime["text"])
                self.hear(str(realtime["text"]))
        elif "clientContent" in frame:
            content = frame["clientContent"] or {}
            text = "".join(str(part.get("text") or "") for turn in (content.get("turns") or [])
                           for part in (turn.get("parts") or []) if isinstance(part, dict))
            turn_complete = content.get("turnComplete")
            if turn_complete is False:
                # Quiet [Task status] / finished note (`turnComplete: false`): record silently
                # without interrupting or speaking over an in-flight [Task result].
                self.note(type="clientContent", text=text, turn_complete=False)
                return
            self.note(type="clientContent", text=text)
            told = (re.match(r"\s*\[Task (?:result|status)\]\s*(.*)$", text, re.S)
                    # A voice preview asks for its sentence (docs/voice.md §6).
                    or re.match(r"\s*Read this out loud exactly as written, then stop:\s*(.*)$", text, re.S))
            if told:
                self.speak(told.group(1).strip() or "Done.")
            elif text:
                self.hear(text)
        elif "toolResponse" in frame:
            responses = (frame["toolResponse"] or {}).get("functionResponses") or []
            for response in responses:
                self.note(type="toolResponse", id=response.get("id"), name=response.get("name"),
                          scheduling=(response.get("scheduling") or (response.get("response") or {}).get("scheduling")))
        else:
            self.note(type=",".join(sorted(frame)))


# ---------------------------------------------------------------- voice_aside and config.set

ASIDE_SHAPE = "voice_aside must be {spoken: bool, mode: 'live' | 'chained'}"
ASIDE_MODE = "voice_aside.mode must be 'live' or 'chained'"


def take_aside(method, params):
    """Checks and records a voice_aside, as Hermes's contract does, and takes it out of the params the
    method below sees. Raises RPCError 4002 for a bad one."""
    if params.get("voice_aside") is None:
        params.pop("voice_aside", None)
        return None
    aside = params.pop("voice_aside")
    if not isinstance(aside, dict) or not isinstance(aside.get("spoken"), bool):
        raise B["RPCError"](4002, ASIDE_SHAPE)
    if aside.get("mode") not in ("live", "chained"):
        raise B["RPCError"](4002, ASIDE_MODE)
    aside = {"spoken": aside["spoken"], "mode": aside["mode"]}
    with LOCK:
        ASIDES.append({"method": method, "session_id": params.get("session_id"), "text": params.get("text") or "",
                       "voice_aside": aside, "at": time.time()})
    return aside


def install_live_methods():
    methods = B["METHODS"]
    for name in ("session.redirect", "session.steer"):
        original = methods.get(name)
        if original is None:
            continue

        def wrapped(params, name=name, original=original):
            params = dict(params or {})
            take_aside(name, params)
            return original(params)

        methods[name] = wrapped
    previous_set = methods.get("config.set")

    def config_set(params):
        key = str((params or {}).get("key") or "")
        if key.startswith("voice."):
            if key != "voice.voice_chat_mode":
                # Hermes Agent's session authority (`gateway/session_tui_config.py`) only allows
                # `voice.voice_chat_mode` via `config.set`; all other `voice.*` keys return 4001.
                raise B["RPCError"](4001, "invalid_params", {"reason": "invalid_params"})
            raw_mode = str(params.get("value") or "").strip().lower().replace("_", "-")
            if raw_mode not in MODES:
                raise B["RPCError"](4001, "invalid_params", {"reason": "invalid_params"})
            with LOCK:
                section = PROFILE_CONFIG.setdefault(params.get("profile") or "default", {}).setdefault("voice", {})
                section["voice_chat_mode"] = raw_mode
            return {"key": key, "value": raw_mode, "scope": "global"}
        return previous_set(params) if previous_set else {"key": key, "value": params.get("value"), "scope": "global"}

    methods["config.set"] = config_set


# ---------------------------------------------------------------- install


def install(backend_globals, gateway_module, chats_module, voice_live_legacy=False, voice_live_mode=None):
    global B, G, C
    B, G, C = backend_globals, gateway_module, chats_module
    LIVE_DEFAULTS.update(legacy=bool(voice_live_legacy), mode=voice_live_mode)
    reset_call()
    routes = B["HTTP_ROUTES"]
    routes[("GET", "/api/audio/voice-live/status")] = voice_live_status
    routes[("GET", "/api/audio/voice-config")] = voice_config
    routes[("POST", "/api/audio/voice-live/session")] = voice_live_session
    routes[("POST", "/api/audio/voice-live/release")] = voice_live_release
    routes[("GET", "/api/audio/voice-live/gemini/models")] = gemini_models
    routes[("POST", "/api/mock/voice-live")] = call_switch
    routes[("GET", "/api/mock/voice-live")] = lambda query, body: (200, call_state())
    for engine, name in VENDOR_PATH.items():
        B["WS_ROUTES"][f"/api/mock/voice-vendor/{name}"] = vendor_route(engine)
    routes[("POST", "/api/audio/speak")] = speak
    routes[("POST", "/api/audio/tts-lease")] = lease("tts")
    routes[("POST", "/api/audio/stt-lease")] = lease("stt")
    routes[("POST", "/api/audio/transcribe")] = transcribe
    routes[("GET", "/api/audio/elevenlabs/voices")] = elevenlabs_voices
    routes[("GET", "/api/mock/audio/turns")] = mock_turns
    routes[("POST", "/api/mock/audio/brief")] = deliver_brief
    routes[("POST", "/api/mock/wake")] = wake_switch
    routes[("GET", "/api/mock/wake")] = wake_state
    methods = B["METHODS"]
    for name, handler in (("wake.status", wake_status), ("wake.start", wake_start), ("wake.stop", wake_stop),
                          ("wake.pause", wake_pause), ("wake.resume", wake_resume), ("wake.feed", wake_feed)):
        methods[name] = handler
    routes[("POST", "/api/mock/audio")] = mock_switch
    routes[("POST", "/api/mock/audio/reset")] = lambda query, body: (reset(), (200, {"ok": True}))[1]
    B["WS_ROUTES"]["/api/audio/speak-stream"] = speak_stream
    B["WS_ROUTES"]["/api/audio/transcribe-stream"] = transcribe_stream
    B["FILE_STREAM"] = files_stream
    B["MOCK_PROVIDER"] = mock_provider
    install_scenario()
    install_config()
    install_env()
    install_sign_in()

    methods = B["METHODS"]
    submit = methods["prompt.submit"]

    def voice_submit(params):
        params = dict(params or {})
        aside = take_aside("prompt.submit", params)
        voice = {key: params.get(key) for key in ("voice_turn", "surface", "voice_context", "interrupted") if key in params}
        if aside:
            voice["voice_aside"] = aside
        if voice:
            with LOCK:
                TURNS.append(dict(voice, text=params.get("text") or "", at=time.time()))
        result = submit(params)
        if isinstance(result, dict) and result.get("status") in ("streaming", "queued"):
            result = dict(result, user_row_id=int(time.time() * 1000) % 10_000_000)
        return result

    methods["prompt.submit"] = voice_submit

    attach = methods.get("file.attach")

    def file_attach(params):
        result = attach(params) if attach else {}
        url = str(params.get("data_url") or "")
        if url.startswith("data:") and "," in url and isinstance(result, dict) and result.get("path"):
            try:
                add_file(result["path"], base64.b64decode(url.split(",", 1)[1]))
            except ValueError:
                pass
        return result

    methods["file.attach"] = file_attach
    install_live_methods()


# ---------------------------------------------------------------- voices in profiles

def profile_name(query, body=None):
    return ((query.get("profile") or [None])[0] or (body or {}).get("profile") or "default")


def merge(into, incoming):
    for key, value in incoming.items():
        if isinstance(value, dict) and isinstance(into.get(key), dict):
            merge(into[key], value)
        else:
            into[key] = value


def live_config(profile):
    """The `voice` section Hermes's defaults give, before what the profile saved (LOCK held)."""
    if CALL["legacy"]:
        return {"gpt_live": {"voice": "marin"}}
    voice = {"voice_chat_mode": selected_mode(profile), "greeting": greeting_on(profile)}
    for engine in ENGINES:
        section = {key: value for key, value in ENGINE_DEFAULTS[engine].items()}
        if engine in ("gpt-live", "grok-live"):
            section["auth"] = CALL["engines"][engine].get("auth") or section["auth"]
        if engine == "gemini-live":
            section.update(google_search=False, turn_detection="balanced")
        voice[SECTION[engine]] = section
    return voice


def install_config():
    """GET/PUT /api/config keep each Bot's `tts`, `stt` and `voice` sections (Hermes deep-merges a PUT)."""
    routes = B["HTTP_ROUTES"]
    previous_get = routes.get(("GET", "/api/config"))
    previous_put = routes.get(("PUT", "/api/config"))

    def get_config(query, body):
        status, payload = previous_get(query, body) if previous_get else (200, {})
        payload = dict(payload or {})
        with LOCK:
            payload.update(saved_config(profile_name(query, body)))
        return status, payload

    def put_config(query, body):
        config = (body or {}).get("config") or {}
        with LOCK:
            saved = PROFILE_CONFIG.setdefault(profile_name(query, body), {})
            for section in ("tts", "stt", "voice"):
                if isinstance(config.get(section), dict):
                    saved.setdefault(section, {})
                    merge(saved[section], config[section])
        return previous_put(query, body) if previous_put else (200, {"ok": True})

    routes[("GET", "/api/config")] = get_config
    routes[("PUT", "/api/config")] = put_config


VOICE_KEYS = {
    "ELEVENLABS_API_KEY": ("ElevenLabs API key (TTS, transcription)", "https://elevenlabs.io/app/settings/api-keys"),
    "OPENAI_API_KEY": ("OpenAI API key (TTS, transcription, Realtime)", "https://platform.openai.com/api-keys"),
    "VOICE_TOOLS_OPENAI_KEY": ("OpenAI key for voice tools only", "https://platform.openai.com/api-keys"),
    "GROQ_API_KEY": ("Groq API key (Whisper transcription)", "https://console.groq.com/keys"),
    "XAI_API_KEY": ("xAI API key (TTS, transcription)", "https://console.x.ai"),
    "GEMINI_API_KEY": ("Gemini API key (TTS, live voice)", "https://aistudio.google.com/apikey"),
    "GOOGLE_API_KEY": ("Google API key (Gemini TTS, live voice)", "https://aistudio.google.com/apikey"),
    "GEMINI_LIVE_API_KEY": ("Gemini Live API key (legacy)", "https://aistudio.google.com/apikey"),
}


def install_env():
    """GET /api/env lists the voice keys with is_set and a redacted preview (Hermes's shape), per
    profile; PUT /api/env records which are set once connections.py has accepted and stored the value."""
    routes = B["HTTP_ROUTES"]
    previous_get = routes.get(("GET", "/api/env"))
    previous_put = routes.get(("PUT", "/api/env"))

    def get_env(query, body):
        status, payload = previous_get(query, body) if previous_get else (200, {})
        payload = dict(payload or {})
        with LOCK:
            have = set(ENV_SET.get(profile_name(query), set()))
        for key, (description, url) in VOICE_KEYS.items():
            payload[key] = {"is_set": key in have, "redacted_value": "sk-…••••" if key in have else None,
                            "description": description, "url": url, "category": "tool", "is_password": True,
                            "tools": ["tts"], "advanced": False, "channel_managed": False, "provider": "",
                            "provider_label": "", "provider_profiles": [], "provider_primary": False, "custom": False}
        return status, payload

    def put_env(query, body):
        # Hermes checks the body and redacted previews before the profile and the env lock.
        early = B.get("ENV_REQUEST_REFUSAL")
        refusal = (early(body) if early else None) or profile_or_404(query, body)
        if refusal:
            return refusal
        with LOCK:
            refusal = STATE.get("env_refusal")
        if refusal:
            # Hermes's own refusal: a ValueError from the credential lifecycle is a 400 with its words.
            return 400, {"detail": refusal}
        status, payload = previous_put(query, body)
        key = (payload or {}).get("key") if status == 200 else None
        # Only a key Hermes accepted counts as set.
        if key in VOICE_KEYS:
            with LOCK:
                ENV_SET.setdefault(profile_name(query, body), set()).add(key)
        return status, payload

    routes[("GET", "/api/env")] = get_env
    routes[("PUT", "/api/env")] = put_env


def install_sign_in():
    """GET /api/providers/oauth lists the xAI Grok sign-in too (hermes_cli/web_routers/oauth.py,
    `get_xai_oauth_auth_status`), logged in with {"xai_oauth": true}, plus device-code start/poll
    for `xai-oauth` and live-readiness updates on `openai-codex` approval."""
    routes = B["HTTP_ROUTES"]
    previous = routes.get(("GET", "/api/providers/oauth"))
    previous_codex_start = routes.get(("POST", "/api/providers/oauth/openai-codex/start"))
    previous_codex_poll = routes.get(("GET", "/api/providers/oauth/openai-codex/poll/codex-mock"))
    xai_flow = {"polls": 0}

    def oauth_providers(query, body):
        status, payload = previous(query, body) if previous else (200, {"providers": []})
        with LOCK:
            signed_in = STATE["xai_oauth"]
            codex_in = STATE["codex_oauth"]
        rows = [row for row in (payload or {}).get("providers", []) if row.get("id") not in ("xai-oauth", "openai-codex")]
        rows.append({"id": "openai-codex", "name": "ChatGPT / OpenAI Codex", "flow": "device_code",
                     "cli_command": "hermes auth add openai-codex", "docs_url": "", "disconnect_hint": None,
                     "disconnect_command": None, "disconnectable": True,
                     "status": {"logged_in": codex_in, "source": "openai_codex", "source_label": "ChatGPT OAuth",
                                "token_preview": "…mock" if codex_in else None, "expires_at": None,
                                "has_refresh_token": True}})
        rows.append({"id": "xai-oauth", "name": "xAI Grok OAuth (SuperGrok Subscription)", "flow": "device_code",
                     "cli_command": "hermes auth add xai-oauth", "docs_url": "", "disconnect_hint": None,
                     "disconnect_command": None, "disconnectable": True,
                     "status": {"logged_in": signed_in, "source": "xai_oauth", "source_label": "xAI Grok OAuth",
                                "token_preview": "…mock" if signed_in else None, "expires_at": None,
                                "has_refresh_token": True}})
        return status, dict(payload or {}, providers=rows)

    def codex_start(query, body):
        status, payload = previous_codex_start(query, body) if previous_codex_start else (200, {
            "session_id": "codex-mock", "flow": "device_code", "user_code": "CDX-7Q2M",
            "verification_url": f"http://127.0.0.1:{B['CONFIG'].get('port', 19119)}/mock/nous?code=CDX-7Q2M", "expires_in": 600, "poll_interval": 1,
        })
        with LOCK:
            prefill = STATE["oauth_prefill"]
        if status == 200 and not prefill and isinstance(payload, dict):
            payload = dict(payload, verification_url=str(payload.get("verification_url", "")).split("?", 1)[0])
        return status, payload

    def codex_poll(query, body):
        status, payload = previous_codex_poll(query, body) if previous_codex_poll else (200, {"session_id": "codex-mock", "status": "approved"})
        if status == 200 and (payload or {}).get("status") == "approved":
            with LOCK:
                STATE["codex_oauth"] = True
        return status, payload

    def xai_start(query, body):
        with LOCK:
            xai_flow["polls"] = 0
            prefill = STATE["oauth_prefill"]
        url = f"http://127.0.0.1:{B['CONFIG'].get('port', 19119)}/mock/nous"
        if prefill:
            url += "?code=XAI-4R9K"
        return 200, {"session_id": "xai-mock", "flow": "device_code", "user_code": "XAI-4R9K",
                     "verification_url": url, "expires_in": 600, "poll_interval": 1}

    def xai_poll(query, body):
        with LOCK:
            xai_flow["polls"] += 1
            approved = xai_flow["polls"] >= 2
            if approved:
                STATE["xai_oauth"] = True
        return 200, {"session_id": "xai-mock", "status": "approved" if approved else "pending"}

    routes[("GET", "/api/providers/oauth")] = oauth_providers
    routes[("POST", "/api/providers/oauth/openai-codex/start")] = codex_start
    routes[("GET", "/api/providers/oauth/openai-codex/poll/codex-mock")] = codex_poll
    routes[("POST", "/api/providers/oauth/xai-oauth/start")] = xai_start
    routes[("GET", "/api/providers/oauth/xai-oauth/poll/xai-mock")] = xai_poll


def mock_provider(handler, path, body):
    """POST /mock-provider/openai/v1/audio/speech and /mock-provider/elevenlabs/v1/text-to-speech/<id>:
    a WAV of the text, for voice previews. 401 without the mock's key, like a provider."""
    auth = handler.headers.get("Authorization") or ""
    key = handler.headers.get("xi-api-key") or (auth[7:] if auth.startswith("Bearer ") else "")
    if key != "mock-key-not-real":
        return handler.send_json(401, {"error": {"message": "Incorrect API key provided"}})
    if not (path.endswith("/audio/speech") or "/text-to-speech/" in path):
        return handler.send_json(404, {"detail": "Not Found"})
    with LOCK:
        PREVIEWS.append({"path": path, "voice": body.get("voice") or path.rsplit("/", 1)[-1],
                         "model": body.get("model") or body.get("model_id"), "speed": body.get("speed"),
                         "text": body.get("input") or body.get("text") or ""})
    data = wav_bytes(speechlike(body.get("input") or body.get("text") or "Hello"))
    handler.send_response(200)
    handler.send_header("Content-Type", "audio/wav")
    handler.send_header("Content-Length", str(len(data)))
    handler.end_headers()
    handler.wfile.write(data)


# ---------------------------------------------------------------- scenario


def install_scenario():
    """Ask any Bot for something "as audio" (or "voice note"): it calls text_to_speech and answers
    with a voice message, `[[audio_as_voice]]` and a `MEDIA:` line, like Hermes's TTS tool. The file
    is a recorded clip, served by /api/files/stream; asked for an "audio digest", it's 20 s of
    speech-like WAV, long enough to skip through."""
    import pathlib
    clip = (pathlib.Path(__file__).resolve().parent / "voice" / "essay.m4a").read_bytes()
    original = B["run_turn"]

    def run_turn(sid, text):
        visible = text.split("\n\n[@mentions resolved", 1)[0].lower()
        if "as audio" not in visible and "audio digest" not in visible and "voice note" not in visible:
            return original(sid, text)
        stored = B["ensure_row"](sid)
        B["add_message"](stored, "user", text)
        B["emit"](sid, "session.info", {"running": True})
        B["emit"](sid, "message.start", {})
        if "audio digest" in visible:
            path = f"/Users/demo/.hermes/audio_cache/tts_{uuid.uuid4().hex[:8]}.wav"
            add_file(path, wav_bytes(speechlike("This week's roundup. " * 15)))
        else:
            path = f"/Users/demo/.hermes/audio_cache/tts_{uuid.uuid4().hex[:8]}.m4a"
            add_file(path, clip)
        B["tool"](sid, stored, "text_to_speech", {"text": "This week's roundup."},
                  json.dumps({"success": True, "file_path": path, "media_tag": f"[[audio_as_voice]]\nMEDIA:{path}"}),
                  0.8, "This week's roundup.")
        answer = (f"[[audio_as_voice]]\nMEDIA:{path}\n\nHere's the summary you asked for. Two papers this week are worth "
                  "your time; the second one reproduces the speedup on a single GPU.")
        B["stream"](sid, answer)
        return B["finish"](sid, stored, answer)

    B["run_turn"] = run_turn
