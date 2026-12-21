"""The widgets scenario: the hermes-app-widgets plugin, played by the mock (docs/widgets.md §13).

The plugin's engine needs ``jsonschema`` and the mocks are stdlib only, so this mirrors its results
instead of running it (Tools/hermes-app-widgets/core.py): ``widget`` create, update, resolve, claim
and get with the same JSON, ids and messages, and ``/app-widgets`` session, client, get,
keys.register, keys.remove, keys.list and status. Signed answers are checked for real (P-256 in pure Python below).

Turns run over the API server's runs (server.py: the stored tool row has the whole result, the
``tool.completed`` event a 500-character preview) and over the socket (chats.py: ``tool.complete``
carries the result, as with tool progress on; Bot Chats too, through backend.py's ``run_turn``, their
widgets the Bot's), so both of the app's paths get payloads the real way.
Examples come from the app's bundled spec, moved to now (``as_of`` and every time in them).

Words in a message:
  weather ("Weather today?")   what an agent told about widgets does (plugin 1.3.0): looks the forecast
                               up, reads widget_examples("weather"), answers one sentence and the card
  widgets / widgets 2 …        every example, three per reply, page by page
  widget <type>                that type's examples ("widget checklist", "widget stack"…)
  widget <name> <name>…        those examples by name, in that order ("widget route-1 chart-1")
  widget publish               an approval that needs no Face ID (a reversible post)
  widget lunch                 an approval that needs Face ID and a signature (it costs money)
  widget expiring              the publish approval, expiring 60 s from now
  widget silent                the publish approval; its first answer gets no update (Try Again)
  widget private               a private widget (health): never in a notification or a preview
  widget gateway image         pictures a Bot keeps on its gateway (hermes-file:, inspector.py `PICTURES`):
                               a media widget, a guide step and a flashcard card with one, then a
                               Markdown image naming the first file
  widget private image         the same widgets, private: the pictures never reach the disk
  widget missing image         a media widget whose gateway picture isn't there (404)
  widget media                 a gateway video with its poster and a grid of twelve screenshots, each with an
                               Open action naming a file: every item opens full screen (inspector.py `MEDIA`)
  widget media refused         a grid of what doesn't open: gone, a picture over 50 MB, not allowed, not a video, and a
                               video on another host (asks first)
  widget media web <port>      a video on an https site that isn't the gateway (media_site.py on that port):
                               it asks first, then streams with Range reads
  widget links                 a metric whose note has an https address (a link, asks first) and an http one (text)
  widget fence                 an agent-typed ```widget fence in a normal reply (it must stay code)
  widget routine               in a Bot Chat: the Bot runs its Daily plan routine now, and its report arrives a
                               moment later with the widget as an inline block (a private stack with a recipe)
  widget routine json          the routine's agent typed the payload as a ```json block, which plugin 1.4.0
                               makes into a widget: the same delivery
  widget routine json old      the same, as plugin 1.3.0 left it: a ```json block, which the app shows as its words
  widget routine broken        the agent stopped halfway through the payload: a cut-off ```json block between
                               the report's words, which no plugin can make into a widget
  widget routine directive     the stored widget's directive repeated in the Bot's own reply
  widget routine missing       the routine's create was refused; the Bot's reply names a widget never stored
  widget refused               the widget call refused, and the reply naming it anyway with a comma between
                               the directive's attributes: its alt shows in its place
  widget refused inline        the same reply written in one message with the call, and the turn ending there
  widget unknown               a widget of a type this app doesn't know (a newer plugin)
  widget invalid               a payload missing a required field (shown as text, with why)
  widget suggestions           a reply ending in suggested follow-ups
  widget wide                  everything long in one reply: a long inline code path and name, a wide code block,
                               details with long labels, values and a long state tag, a snippet and output with
                               200-character lines (nothing may widen the reply, docs/chat.md §3)
  widget wide table            a table with long headings, text and mono values and a long state tag
  [widget <id> rev <n>] …      an answer: claim it (first answer wins, a repeated mid replays), then act

Over the socket, a chat the app hasn't marked (``/app-widgets session``) gets each directive's
``fallback_text`` instead, as the plugin's ``transform_llm_output`` does: that's how an unmarked chat
reads on a real gateway.

In a Bot group chat the app marked (``/app-widgets room``), "widget …" makes Ops answer with the
widget as an inline block, the way the plugin writes it for rooms; answers there are claimed alike.

``POST /api/mock/widget-answer {"id"?, "action", "values"?, "device"?, "hold"?}`` (backend) answers
the newest revision from "another device" (the newest widget without an id): a message in the
widget's chat, as a phone would send it; ``hold`` keeps the agent that many seconds between its
claim and its update, so the lock shows.
``/app-widgets client`` files the app's turn markers as plugin 1.7.0, the pin, does (the same checks and
refusals, at most 8 per chat for 10 minutes, kept in memory). The mock runs no model: each socket
``prompt.submit`` takes the oldest marker whose hash matches its text, as the plugin's pre_llm_call
does, and logs whether one did.
1.7.0's ``client`` takes the rich-media render names and drops names it doesn't know.
``--widgets-version 1.6.1`` (or ``1.6.0``) plays the plugin before it, which refuses the whole command for any
name but its five. ``--widgets-version 1.5.0`` plays one without ``client``: an unknown command, and status says 1.5.0.
``--no-widgets`` leaves the plugin out: no ``widgets`` toolset, no scenario, ``/app-widgets`` is 4018.
"""
from __future__ import annotations

import base64
import copy
import hashlib
import json
import pathlib
import re
import secrets
import threading
import time
import uuid
from datetime import date, datetime, timedelta

HERE = pathlib.Path(__file__).resolve().parent
EXAMPLES = HERE.parent.parent / "Packages/HermesKit/Sources/HermesKit/Widgets/Spec/examples"
VERSION = "1.7.0"
PLUGIN = {"version": VERSION}  # the installed plugin's version: "1.5.0" plays one without `client`
# `/app-widgets client` (docs/widgets.md §11), as the plugin's core.py checks it.
CLIENT_OS = ("iOS", "iPadOS", "macOS")
CLIENT_DEVICES = ("iphone", "ipad", "mac")
CLIENT_RENDERS = ("widgets", "gateway-file-images", "markdown", "code", "tables")
# 1.7.0's whole list, and the short names it accepts and drops when it doesn't know them.
RICH_RENDERS = CLIENT_RENDERS + ("gateway-file-videos", "gateway-files", "documents", "math", "mermaid", "svg",
                                 "preview", "link-cards")
CLIENT_RENDER = r"[a-z][a-z0-9-]{0,39}"
MAX_CLIENT_RENDERS = 32
CLIENT_FIELDS = {"id": r"hermes-app", "version": r"[0-9][0-9A-Za-z.+-]{0,19}", "build": r"[0-9A-Za-z.]{1,20}",
                 "os": "|".join(CLIENT_OS), "os_version": r"[0-9]{1,3}(\.[0-9]{1,3}){0,2}",
                 "device": "|".join(CLIENT_DEVICES)}
CLIENT_MARKERS = 8
CLIENT_TTL = 600
ID_ALPHABET = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
RESOLUTIONS = ("done", "failed", "rejected", "cancelled", "expired", "elsewhere")
BUILT_IN = {"choice": {"answer"}, "form": {"submit", "cancel"}, "checklist": {"check"}, "control": {"set"},
            "approval": {"approve", "edit", "reject"}, "receipt": {"undo"}, "flashcard": {"rate"},
            "alert": {"acknowledge"}, "compare": {"answer"}}
PRODUCER = {"name": "Hermes", "bot": "hermes"}
TOOLSET = {"name": "widgets", "label": "Widgets", "description": "Widgets in the Hermes app", "enabled": True,
           "configured": True, "tools": ["widget", "widget_examples"]}

ENABLED = {"on": True}
LOCK = threading.RLock()
WIDGETS = {}  # id -> record: {"revisions", "claims", "answered", "children", "parent", "session"}
KEYS = {}     # device_id -> {"public_key", "name", "fingerprint", "registered_at"}
MARKED = {}   # session id -> time marked
ROOMS = {}    # room id -> time marked
CLIENTS = {}  # session id -> pending turn markers, oldest first: {"sha", "client", "at"}
SILENT = set()
HOLD = {}     # mid -> seconds the agent waits after claiming, before it acts (the lock shows)
C = None      # chats.py, when the backend runs
B = None      # backend.py's globals
PUSH = None   # push.py, when it runs: answers withdraw a widget's notice


def now():
    return datetime.now().astimezone().replace(microsecond=0)


def rfc3339(moment):
    return moment.isoformat()


def parse_time(value):
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None


def dump(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def new_id():
    return "w_" + "".join(secrets.choice(ID_ALPHABET) for _ in range(10))


# ---------------------------------------------------------------- examples


def examples(kind=None):
    """The bundled examples by name ("approval-1"), in catalogue order, as the agent's input: no id,
    rev or producer, a stack's children with a ``ref`` instead of an id."""
    def order(path):
        base, _, number = path.stem.rpartition("-")
        return base, int(number)
    rows = []
    for path in sorted(EXAMPLES.glob("*.json"), key=order):
        if kind is None or path.stem.rpartition("-")[0] == kind:
            rows.append((path.stem, as_input(json.loads(path.read_text()))))
    return rows


def as_input(payload):
    payload = moved_to_now(payload)
    for key in ("id", "rev", "producer"):
        payload.pop(key, None)
    # A Bot's own face as the icon: the example is that Bot's, as the plugin would stamp it.
    icons = [payload.get("icon")] + [c.get("icon") for c in payload.get("children") or []]
    bot = next((i[4:] for i in icons if isinstance(i, str) and i.startswith("bot:")), None)
    if bot:
        payload["__producer"] = {"name": bot.replace("-", " ").title(), "bot": bot}
    for n, child in enumerate(payload.get("children") or []):
        child["ref"] = child.pop("id", None) or f"part{n + 1}"
        child.pop("rev", None)
        child.pop("producer", None)
    return payload


DATE_TIME = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[+-]\d\d:\d\d)$")
DATE = re.compile(r"^\d{4}-\d\d-\d\d$")


def moved_to_now(payload):
    """Every time in an example moved by as much as its ``as_of`` is behind now (dates by whole days),
    so a request isn't expired and a figure isn't stale when it arrives."""
    as_of = parse_time(payload.get("as_of") or "")
    if as_of is None:
        return copy.deepcopy(payload)
    shift = now() - as_of
    days = timedelta(days=shift.days)

    def move(value):
        if isinstance(value, dict):
            return {k: move(v) for k, v in value.items()}
        if isinstance(value, list):
            return [move(v) for v in value]
        if isinstance(value, str) and DATE_TIME.match(value):
            moment = parse_time(value)
            return rfc3339((moment + shift).replace(microsecond=0)) if moment else value
        if isinstance(value, str) and DATE.match(value):
            try:
                return (date.fromisoformat(value) + days).isoformat()
            except ValueError:
                return value
        return value
    return move(payload)


def publish_approval(expires_in=1800):
    """An approval that needs no Face ID: a post that can be taken down, at no cost."""
    moment = now()
    return {"type": "approval", "v": 1, "title": "Publish the changelog?", "as_of": rfc3339(moment),
            "expires_at": rfc3339(moment + timedelta(seconds=expires_in)), "icon": "megaphone",
            "subject": {"kind": "post", "verb": "Publish", "summary": "Release notes for 2.4 on the blog",
                        "message": {"to": {"name": "The Hermes blog"}, "channel": "Blog",
                                    "text": "Hermes 2.4 brings widgets to your chats."}},
            "consequences": {"affects": ["Anyone reading the blog"], "reversible": "yes",
                             "undo_note": "You can take the post down again"},
            "fallback_text": "Publish the changelog? Release notes for 2.4 on the blog. Reply approve or reject."}


# ---------------------------------------------------------------- the widget tool


def alt(payload):
    """The directive's alt (the plugin's ``_alt``): the summary, else the plain text's start; a
    private widget's is only its title."""
    text = payload.get("title") if payload.get("sensitivity") == "private" else payload.get("summary") or ""
    if not text:
        for part in re.split(r"(?<=[.!?])\s+", " ".join(str(payload.get("fallback_text") or "").split())):
            if text and len(text) + len(part) > 140:
                break
            text = f"{text} {part}".strip()
    text = " ".join((text or payload.get("title") or "").split())
    if len(text) > 140:
        text = text[:139].rsplit(" ", 1)[0].rstrip(" ,;:") + "…"
    return text.replace("\\", "\\\\").replace('"', '\\"')


def directive(payload):
    return f'::widget{{id="{payload["id"]}" alt="{alt(payload)}"}}'


def result(payload, refs=None):
    return {"id": payload["id"], "rev": payload["rev"], "directive": directive(payload),
            "fallback_text": payload.get("fallback_text") or "", "children": refs or {}, "payload": payload}


def order(payload):
    head = ("type", "v", "id", "rev", "title", "subtitle", "icon", "state", "state_label", "as_of", "stale_after",
            "expires_at", "refresh", "producer")
    first = {k: payload[k] for k in head if k in payload}
    return {**first, **{k: v for k, v in payload.items() if k not in first}}


def unused_id():
    while True:
        candidate = new_id()
        if candidate not in WIDGETS:
            return candidate


def prepare(raw, existing=None):
    payload = copy.deepcopy(raw)
    producer = payload.pop("__producer", None) or (existing or {}).get("producer") or PRODUCER
    refs = {}
    if payload.get("type") == "stack":
        known = dict((existing or {}).get("children") or {})
        for child in payload.get("children") or []:
            ref = child.pop("ref", None)
            child["id"] = known.get(ref) if ref and ref in known else unused_id()
            if ref:
                refs[ref] = child["id"]
            child.setdefault("as_of", payload.get("as_of"))
            child["producer"] = dict(producer)
            child["rev"] = 1
        for section in payload.get("sections") or []:
            section["children"] = [refs.get(name, name) for name in section.get("children") or []]
        if any(c.get("sensitivity") == "private" for c in payload.get("children") or []):
            payload["sensitivity"] = "private"
    payload["producer"] = dict(producer)
    payload.setdefault("fallback_text", payload.get("title") or "")
    return payload, refs


def op_create(raw, session=""):
    with LOCK:
        payload, refs = prepare(raw)
        payload["rev"] = 1
        payload["id"] = unused_id()
        payload = order(payload)
        WIDGETS[payload["id"]] = {"revisions": [payload], "claims": {}, "answered": {}, "children": refs, "session": session,
                                  "producer": payload["producer"]}
        for child in payload.get("children") or []:
            WIDGETS[child["id"]] = {"revisions": [child], "claims": {}, "answered": {}, "children": {},
                                    "parent": payload["id"], "session": session}
        return result(payload, refs)


def op_update(widget_id, raw):
    with LOCK:
        record = WIDGETS[widget_id]
        payload, refs = prepare(raw, existing=record)
        payload["id"] = widget_id
        payload["rev"] = record["revisions"][-1]["rev"] + 1
        payload = order(payload)
        record["revisions"].append(payload)
        record["children"] = {**record.get("children", {}), **refs}
        for child in payload.get("children") or []:
            put_child(child, widget_id)
        replace_in_parent(record, payload)
        return result(payload, refs)


def put_child(child, parent):
    entry = WIDGETS.get(child["id"])
    if entry is None:
        WIDGETS[child["id"]] = {"revisions": [child], "claims": {}, "answered": {}, "children": {}, "parent": parent}
    elif entry["revisions"][-1] != child:
        entry["revisions"].append(child)


def replace_in_parent(record, payload):
    parent = WIDGETS.get(record.get("parent") or "")
    if parent is None:
        return
    latest = copy.deepcopy(parent["revisions"][-1])
    latest["children"] = [payload if c.get("id") == payload["id"] else c for c in latest.get("children") or []]
    latest["rev"] += 1
    parent["revisions"].append(latest)


def op_resolve(widget_id, state, message=None, action=None, **extra):
    """The plugin's resolve: a resolution, the state from it, rev + 1, the plain text rewritten."""
    with LOCK:
        record = WIDGETS[widget_id]
        latest = copy.deepcopy(record["revisions"][-1])
        answer = record["answered"].get(str(latest["rev"])) or {}
        resolution = {"state": state, "at": rfc3339(now())}
        if action or answer.get("action"):
            resolution["action"] = action or answer["action"]
        if answer.get("by"):
            resolution["by"] = answer["by"][:40]
        if message:
            resolution["message"] = message
        if extra.get("undo") is not None:
            resolution["undo"] = extra["undo"]
        latest["resolution"] = resolution
        for key in ("answer", "submitted", "undone"):
            if extra.get(key) is not None:
                latest[key] = extra[key]
        if extra.get("undone") is not None:
            latest.pop("undo", None)
        latest["state"] = {"done": "ok", "failed": "critical"}.get(state, "info")
        latest.pop("state_label", None)
        latest["rev"] += 1
        words = {"done": "Done", "failed": "Failed", "rejected": "Rejected", "cancelled": "Cancelled",
                 "expired": "Expired", "elsewhere": "Answered elsewhere"}
        latest["fallback_text"] = f"{latest.get('title')}: {message or words[state]}."
        record["revisions"].append(latest)
        replace_in_parent(record, latest)
        return result(latest)


def actions_of(payload):
    """The answers a widget takes: its type's built-ins and every reply action in it."""
    allowed = set(BUILT_IN.get(payload.get("type"), set()))
    if (payload.get("refresh") or {}).get("mode") == "agent":
        allowed.add("refresh")

    def walk(value):
        if isinstance(value, dict):
            if isinstance(value.get("id"), str) and isinstance(value.get("label"), str) and value.get("kind") in ("reply", None) \
                    and ("kind" in value or "url" not in value):
                allowed.add(value["id"])
            for child in value.values():
                walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)
    walk({k: v for k, v in payload.items() if k not in ("resolution", "children")})
    resolution = payload.get("resolution") or {}
    if resolution.get("state") == "failed":
        allowed.add("retry")
    if (resolution.get("undo") or {}).get("action"):
        allowed.add(resolution["undo"]["action"])
    if payload.get("type") == "receipt" and (not payload.get("undo") or payload.get("undone")):
        allowed.discard("undo")
    return allowed


def requires_signature(payload):
    """The plugin's ``fallback.requires_signature``: approvals that cost money, can't be undone, need
    authentication or are transfers."""
    if payload.get("type") != "approval":
        return False
    subject = payload.get("subject") or {}
    consequences = payload.get("consequences") or {}
    kind = subject.get("kind")
    known = {"purchase", "message", "post", "release", "spend", "delete", "booking", "transfer", "other"}
    if kind not in known or kind in ("transfer", "purchase", "spend"):
        return True
    if payload.get("authentication") == "required" or consequences.get("reversible") not in ("yes", "until"):
        return True
    cost = ((consequences.get("cost") or {}).get("amount") or {}).get("value")
    amount = (subject.get("amount") or {}).get("value")
    return any(isinstance(v, (int, float)) and v != 0 for v in (cost, amount))


def needs_signature(payload, action):
    if action == "approve" and requires_signature(payload):
        return True
    found = []

    def walk(value):
        if isinstance(value, dict):
            if value.get("id") == action and value.get("requires") == "authentication":
                found.append(value)
            for child in value.values():
                walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)
    walk(payload)
    return bool(found)


def op_claim(widget_id, rev, action, mid, values, sig=None, device=None):
    """The plugin's claim, message for message: the gate before acting on an answer."""
    with LOCK:
        record = WIDGETS.get(widget_id)
        if record is None:
            return {"error": f'no widget "{widget_id}" on this gateway', "stored": False}
        moment = now()
        base = {"id": widget_id, "rev": rev, "action": action, "mid": mid}
        first = record["claims"].get(mid)
        latest = record["revisions"][-1]
        if first is not None:
            replay = {**first, "replay": True}
            if latest.get("resolution"):
                replay["resolution"] = latest["resolution"].get("state")
            replay["message"] = ("This answer was claimed before" + (f" ({first['result']})" if first["result"] != "ok" else "")
                                 + ". Check whether you already acted on it before doing anything"
                                 + ("; the widget is resolved, so don't act again." if latest.get("resolution") else "."))
            return replay
        target = next((r for r in record["revisions"] if r["rev"] == rev), None)

        def keep(outcome):
            record["claims"][mid] = {k: v for k, v in outcome.items() if k != "message"}
            return outcome

        answered = record["answered"].get(str(rev))
        if answered:
            return keep({**base, "result": "already_answered", "action": answered["action"], "mid": answered["mid"],
                         "by": answered.get("by"), "at": answered.get("at"),
                         "message": f"Already answered ({answered['action']}) by {answered.get('by') or 'someone'} "
                                    f"at {answered.get('at')}. Don't act on this one."})
        if target is None or rev < latest["rev"]:
            resolution = latest.get("resolution") or {}
            if target is not None and resolution and resolution.get("state") != "expired":
                return keep({**base, "result": "already_answered", "by": resolution.get("by"), "at": resolution.get("at"),
                             "action": resolution.get("action") or action,
                             "message": "This request was already answered and resolved. Don't act on it."})
            return keep({**base, "result": "stale_rev", "current_rev": latest["rev"],
                         "message": f"The person answered revision {rev}; the widget is at revision {latest['rev']}. "
                                    "For an approval, show the current terms and ask again; otherwise re-check "
                                    "and say what changed."})
        if target.get("resolution"):
            resolution = target["resolution"]
            return keep({**base, "result": "already_answered", "by": resolution.get("by"), "at": resolution.get("at"),
                         "action": resolution.get("action") or action,
                         "message": "This request is already resolved. Don't act on it."})
        expires = parse_time(target.get("expires_at") or "")
        if action == "undo" and target.get("type") == "receipt":
            expires = parse_time((target.get("undo") or {}).get("until") or "") or expires
        if expires is not None and moment >= expires:
            return keep({**base, "result": "expired", "expires_at": rfc3339(expires), "now": rfc3339(moment),
                         "message": f"The answer came after the request expired ({rfc3339(expires)}). Don't act; "
                                    "tell the person and ask again if it still matters."})
        allowed = actions_of(target)
        if action not in allowed:
            return {"error": f"{widget_id} has no action \"{action}\"; its actions are {', '.join(sorted(allowed)) or 'none'}",
                    "stored": False}
        signature, by = None, None
        if needs_signature(target, action):
            outcome = check_signature(widget_id, rev, action, values, mid, sig)
            if outcome["result"] != "ok":
                return {**base, **outcome}
            signature, by = outcome.get("signature"), outcome.get("by")
        by = by or (str(device)[:40] if device else None) or "Hermes app"
        at = rfc3339(moment)
        record["answered"][str(rev)] = {"mid": mid, "action": action, "by": by, "at": at, "values": canonical(values)[:2000]}
        outcome = {**base, "result": "ok", "at": at, "by": by,
                   "message": "Claimed: act on it now, then resolve the widget with what happened."}
        if signature:
            outcome["signature"] = signature
        return keep(outcome)


# ---------------------------------------------------------------- signed answers (contract §6.3)

P256_P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
P256_N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
P256_A = P256_P - 3
P256_B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
P256_G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
          0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def canonical(values):
    return json.dumps(values if values is not None else {}, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def signing_input(widget_id, rev, action, values, mid):
    digest = hashlib.sha256(canonical(values).encode()).hexdigest()
    return f"hermes-widgets-v1|{widget_id}|{int(rev)}|{action}|{digest}|{mid}".encode()


def b64(text):
    text = (text or "").strip()
    alt_chars = b"-_" if ("-" in text or "_" in text) else None
    return base64.b64decode(text + "=" * (-len(text) % 4), altchars=alt_chars)


def point_add(a, b):
    if a is None:
        return b
    if b is None:
        return a
    if a[0] == b[0] and (a[1] + b[1]) % P256_P == 0:
        return None
    if a == b:
        slope = (3 * a[0] * a[0] + P256_A) * pow(2 * a[1], -1, P256_P) % P256_P
    else:
        slope = (b[1] - a[1]) * pow(b[0] - a[0], -1, P256_P) % P256_P
    x = (slope * slope - a[0] - b[0]) % P256_P
    return x, (slope * (a[0] - x) - a[1]) % P256_P


def point_mul(k, point):
    out = None
    while k:
        if k & 1:
            out = point_add(out, point)
        point = point_add(point, point)
        k >>= 1
    return out


def public_point(encoded):
    """Base64 of the X9.63 point (65 bytes) or of the SubjectPublicKeyInfo DER (its last 65 bytes)."""
    raw = b64(encoded)
    if len(raw) != 65:
        raw = raw[-65:]
    if len(raw) != 65 or raw[0] != 4:
        raise ValueError("not a P-256 key")
    point = (int.from_bytes(raw[1:33], "big"), int.from_bytes(raw[33:], "big"))
    if (point[1] ** 2 - point[0] ** 3 - P256_A * point[0] - P256_B) % P256_P:
        raise ValueError("not on the curve")
    return point


def der_signature(raw):
    if len(raw) == 64:
        return int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big")
    if raw[0] != 0x30:
        raise ValueError("not DER")

    def integer(at):
        if raw[at] != 0x02:
            raise ValueError("not DER")
        length = raw[at + 1]
        return int.from_bytes(raw[at + 2:at + 2 + length], "big"), at + 2 + length
    r, at = integer(2)
    s, _ = integer(at)
    return r, s


def verify(public_key, signature, message):
    try:
        point = public_point(public_key)
        r, s = der_signature(b64(signature))
        if not (1 <= r < P256_N and 1 <= s < P256_N):
            return False
        e = int.from_bytes(hashlib.sha256(message).digest(), "big")
        w = pow(s, -1, P256_N)
        total = point_add(point_mul(e * w % P256_N, P256_G), point_mul(r * w % P256_N, point))
        return total is not None and total[0] % P256_N == r
    except (ValueError, IndexError, TypeError):
        return False


def fingerprint(public_key):
    return hashlib.sha256(b64(public_key)).hexdigest()[:16]


def check_signature(widget_id, rev, action, values, mid, sig):
    if not KEYS:
        # No device registered a key yet: the app's Face ID check is the only gate.
        return {"result": "ok", "signature": "unavailable"}
    if not sig:
        return {"result": "unsigned", "reason": "missing",
                "message": "This approval needs the app's signature and the answer has none. Don't act; ask the "
                           "person to approve it in the Hermes app."}
    message = signing_input(widget_id, rev, action, values, mid)
    for device_id, entry in KEYS.items():
        if verify(entry.get("public_key", ""), str(sig), message):
            return {"result": "ok", "signature": "verified", "by": entry.get("name") or device_id}
    return {"result": "unsigned", "reason": "invalid", "message": "The signature doesn't match this answer. Don't act."}


# ---------------------------------------------------------------- /app-widgets


def command(raw):
    """``/app-widgets <command> <json>`` → one line of JSON, never raising (the plugin's handle_command)."""
    name, _, body = (raw or "").strip().partition(" ")
    known = ("session", "room", "get", "keys.register", "keys.remove", "keys.list", "status")
    if name not in known + (("client",) if PLUGIN["version"] != "1.5.0" else ()):
        print(f"[mock-widgets] {name or '(none)'}: unknown command to plugin {PLUGIN['version']}", flush=True)
        return dump({"ok": False, "error": f"unknown command {name!r}"})
    try:
        args = json.loads(body) if body.strip() else {}
        if not isinstance(args, dict):
            raise ValueError("arguments must be a JSON object")
    except ValueError as exc:
        return dump({"ok": False, "error": str(exc)})
    with LOCK:
        if name == "session":
            # One chat by both ids, or every chat the app knows (`session_ids`, up to 500), as 1.1.1 takes them.
            many = args.get("session_ids") if isinstance(args.get("session_ids"), list) else []
            ids = [str(v) for v in (args.get("session_id"), args.get("stored_session_id"), *many[:500]) if v]
            ids = [i for i in dict.fromkeys(ids) if re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", i)]
            if not ids:
                return dump({"ok": False, "error": "session_id is required"})
            for session_id in ids:
                MARKED[session_id] = time.time()
            print(f"[mock-widgets] marked {len(ids)} chat(s) as the app's", flush=True)
            return dump({"ok": True, "session_ids": ids})
        if name == "client":
            checked = client_args(args)
            if isinstance(checked, str):
                # Logged so the app's fallback to the older render names shows in the mock's output.
                print(f"[mock-widgets] client refused: {checked}", flush=True)
                return dump({"ok": False, "error": checked})
            ids, client, sha = checked
            now = time.time()
            for session_id in ids:
                live = [m for m in CLIENTS.get(session_id, []) if now - m["at"] <= CLIENT_TTL]
                CLIENTS[session_id] = (live + [{"sha": sha, "client": client, "at": now}])[-CLIENT_MARKERS:]
            print(f"[mock-widgets] client: {client['device']} app {client['version']} ({client['build']}) sent a turn "
                  f"in {', '.join(ids)}: text_sha256 {sha}, renders {', '.join(client['renders']) or 'none'}", flush=True)
            return dump({"ok": True, "session_ids": ids, "pending": len(CLIENTS[ids[0]])})
        if name == "room":
            room_id = str(args.get("room_id") or "")
            if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", room_id):
                return dump({"ok": False, "error": "room_id is required"})
            ROOMS[room_id] = time.time()
            return dump({"ok": True, "room_id": room_id})
        if name == "get":
            record = WIDGETS.get(str(args.get("id") or ""))
            if record is None:
                return dump({"ok": False, "error": "unknown widget"})
            latest = record["revisions"][-1]
            if args.get("rev") is not None:
                latest = next((r for r in record["revisions"] if r.get("rev") == args["rev"]), None)
                if latest is None:
                    return dump({"ok": False, "error": "unknown revision"})
            return dump({"ok": True, "id": args["id"], "rev": latest["rev"], "payload": latest})
        if name == "keys.register":
            device_id = str(args.get("device_id") or "")
            if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,80}", device_id):
                return dump({"ok": False, "error": "device_id is required"})
            public_key = str(args.get("public_key") or "")
            try:
                public_point(public_key)
            except Exception:
                return dump({"ok": False, "error": "public_key must be a base64 P-256 key (x963 or DER)"})
            KEYS[device_id] = {"public_key": public_key, "name": str(args.get("name") or "")[:40],
                               "fingerprint": fingerprint(public_key), "registered_at": time.time()}
            return dump({"ok": True, "device_id": device_id, "fingerprint": fingerprint(public_key), "devices": len(KEYS)})
        if name == "keys.remove":
            return dump({"ok": True, "removed": KEYS.pop(str(args.get("device_id") or ""), None) is not None})
        if name == "keys.list":
            return dump({"ok": True, "devices": [{"device_id": k, "name": v.get("name"), "fingerprint": v.get("fingerprint"),
                                                  "registered_at": v.get("registered_at")} for k, v in KEYS.items()]})
        return dump({"ok": True, "version": PLUGIN["version"], "spec": "1.0", "widgets": len(WIDGETS), "keys": len(KEYS),
                     "validator": True, "app_platforms": [], "store_media": False, "text_answers": True})


def client_args(args):
    """``client``'s arguments, checked as the plugin's ``_client_args``: (ids, client, hash) or what is wrong."""
    extra = set(args) - {"session_id", "stored_session_id", "client", "turn"}
    if extra:
        return f"unknown argument {sorted(extra)[0]!r}"
    ids = []
    for key in ("session_id", "stored_session_id"):
        value = args.get(key)
        if value is None:
            continue
        if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", value):
            return f"{key} must be a session id"
        ids.append(value)
    if not ids:
        return "session_id is required"
    client = args.get("client")
    if not isinstance(client, dict):
        return "client is required"
    extra = set(client) - {*CLIENT_FIELDS, "renders"}
    if extra:
        return f"unknown client field {sorted(extra)[0]!r}"
    checked = {}
    for key, pattern in CLIENT_FIELDS.items():
        value = client.get(key)
        if not isinstance(value, str) or not re.fullmatch(pattern, value):
            return f"client.{key} is missing or not allowed"
        checked[key] = value
    renders = client.get("renders")
    if PLUGIN["version"] in ("1.6.0", "1.6.1"):
        if (not isinstance(renders, list) or not all(isinstance(r, str) and r in CLIENT_RENDERS for r in renders)
                or len(set(renders)) != len(renders)):
            return f"client.renders must list distinct values from {', '.join(CLIENT_RENDERS)}"
        checked["renders"] = list(renders)
    else:
        if (not isinstance(renders, list) or len(renders) > MAX_CLIENT_RENDERS
                or not all(isinstance(r, str) and re.fullmatch(CLIENT_RENDER, r) for r in renders)
                or len(set(renders)) != len(renders)):
            return f"client.renders must list at most {MAX_CLIENT_RENDERS} distinct short names"
        checked["renders"] = [r for r in renders if r in RICH_RENDERS]
    turn = args.get("turn")
    if not isinstance(turn, dict) or set(turn) != {"text_sha256"}:
        return "turn must be {\"text_sha256\": ...}"
    sha = turn["text_sha256"]
    if not isinstance(sha, str) or not re.fullmatch(r"[0-9a-f]{64}", sha):
        return "turn.text_sha256 must be 64 lowercase hex characters"
    return list(dict.fromkeys(ids)), checked, sha


# ---------------------------------------------------------------- scripts


WEATHER = re.compile(r"\b(weather|forecast)\b")


def matches(text):
    lower = text.lower()
    return ENABLED["on"] and (text.lstrip().startswith("[widget ") or re.search(r"\bwidgets?\b", lower) is not None
                              or WEATHER.search(lower) is not None)


def examples_result(kind):
    """``widget_examples(type)``: the type's catalogue entry and its examples as tool input."""
    catalog = json.loads((EXAMPLES.parent / "catalog.json").read_text())
    entry = next((t for t in catalog["types"] if t["type"] == kind), {})
    return dump({"type": kind, "summary": entry.get("summary"), "use": entry.get("use"), "avoid": entry.get("avoid"),
                 "limits": entry.get("limits"), "fallback": entry.get("fallback"),
                 "examples": [raw for _, raw in examples(kind)[:1]],
                 "note": "Examples are tool input: no id, rev or producer; fallback_text is optional."})


def script(text, session="", producer=None):
    """A turn as steps: ("tool", args, result JSON[, tool name]) and ("text", words). ``producer`` is
    the Bot whose turn it is (a Bot Chat), as the plugin stamps it from the profile."""
    stripped = text.strip()
    if stripped.startswith("[widget "):
        return answer_script(stripped)
    lower = stripped.lower()
    steps = []

    def create(raw):
        if producer and "__producer" not in raw:
            raw = {**raw, "__producer": producer}
        outcome = op_create(raw, session)
        shown = {k: v for k, v in raw.items() if k != "__producer"}
        steps.append(("tool", {"op": "create", "payload": shown}, dump(outcome)))
        return outcome["payload"]

    def stored(raw):
        """A payload this plugin wouldn't make (a newer type, a broken one), stored as a newer plugin would."""
        with LOCK:
            payload = {**copy.deepcopy(raw), "id": unused_id(), "rev": 1, "producer": dict(PRODUCER)}
            WIDGETS[payload["id"]] = {"revisions": [payload], "claims": {}, "answered": {}, "children": {}, "session": session}
        steps.append(("tool", {"op": "create", "payload": raw}, dump(result(payload))))
        return payload

    if WEATHER.search(lower) and re.search(r"\bwidgets?\b", lower) is None:
        # "Weather today?": the forecast looked up, the type's examples read before its first use, then
        # one sentence that says what matters and the card (the plugin's prompt section, 1.3.0).
        _, raw = examples("weather")[0]
        # Today, not the example's day (its times are already moved to now).
        weekday = now().strftime("%A")
        raw["fallback_text"] = (raw.get("fallback_text") or "").replace(raw.get("subtitle") or "\0", weekday)
        raw["subtitle"] = weekday
        place = (raw.get("place") or {}).get("name") or raw.get("title")
        steps.append(("tool", {"query": f"{place} weather today hourly"},
                      f"{place} today: {raw['now']['temp']}°, partly cloudy, rain likely this afternoon.", "web_search"))
        steps.append(("tool", {"type": "weather"}, examples_result("weather"), "widget_examples"))
        payload = create(raw)
        return steps + [("text", "Mild for now, with rain likely later today, so take an umbrella.\n\n" + directive(payload))]
    if "fence" in lower:
        _, raw = examples("metric")[0]
        block = json.dumps({**raw, "id": "w_fence00001", "rev": 1}, indent=2, ensure_ascii=False)
        return [("text", f"Here's the payload I'd send, as JSON:\n\n```widget\n{block}\n```")]
    if re.search(r"\bwidget refused\b", lower):
        # The widget call refused (a field the type doesn't have), and the reply naming a widget anyway,
        # its attributes split by a comma: the id was never stored (docs/widgets.md §2).
        raw = {"type": "checklist", "v": 1, "title": "Today", "fallback_text": "Today: stretch, then water the plants.",
               "items": [{"id": "stretch", "label": "Stretch", "done": False}]}
        steps.append(("tool", {"op": "create", "payload": raw},
                      dump({"error": 'unknown field "items[0].done"', "stored": False})))
        reply = ("Here's today's list.\n\n"
                 '::widget{id="w_today01", alt="Today: stretch, then water the plants."}\n\n'
                 "Tick them off as you go.")
        if re.search(r"\bwidget refused inline\b", lower):
            # The reply written in the same message as the call, and nothing after it: the turn ends
            # on the refusal.
            return [("said", reply, {"op": "create", "payload": raw}, steps[-1][2]), ("text", "")]
        return steps + [("text", reply)]
    if "unknown" in lower:
        _, raw = examples("metric")[0]
        payload = stored({**raw, "type": "hologram", "fallback_text": "Revenue today: €1,240, up 12% on last Monday."})
        return steps + [("text", "This one comes from a newer Hermes.\n\n" + directive(payload))]
    if "invalid" in lower:
        _, raw = examples("approval")[0]
        raw["consequences"].pop("cost", None)
        raw["subject"].pop("verb", None)
        payload = stored(raw)
        return steps + [("text", "Chef Remy wants your OK for lunch.\n\n" + directive(payload))]
    if "expiring" in lower or "silent" in lower or "publish" in lower:
        payload = create(publish_approval(60 if "expiring" in lower else 1800))
        if "silent" in lower:
            SILENT.add(payload["id"])
        return steps + [("text", "The release notes are ready.\n\n" + directive(payload))]
    if "lunch" in lower:
        _, raw = examples("approval")[0]
        payload = create(raw)
        return steps + [("text", "Chef Remy can bring lunch at 12:30.\n\n" + directive(payload))]
    if "links" in lower:
        # Addresses in a widget's words: the https one is a link that asks first, the http one stays text.
        _, raw = examples("metric")[0]
        raw["items"][0]["note"] = "Details at https://example.com/revenue (the old page was http://example.com/old)."
        payload = create(raw)
        return steps + [("text", "Revenue, with where it comes from.\n\n" + directive(payload))]
    web = re.search(r"\bwidget media web (\d{2,5})\b", lower)
    if web:
        payload = create(web_video_widget(int(web.group(1))))
        return steps + [("text", "Here is the launch video from the press site.\n\n" + directive(payload))]
    if re.search(r"\bwidget media refused\b", lower):
        payload = create(refused_media_widget())
        return steps + [("text", "Here is what I could find of the old recordings.\n\n" + directive(payload))]
    if re.search(r"\bwidget media\b", lower):
        payloads = [create(raw) for raw in media_widgets()]
        return steps + [("text", "\n\n".join(["Here is the walkthrough and the screenshots."] + [directive(p) for p in payloads]))]
    if re.search(r"\bwidget missing image\b", lower):
        payload = create(missing_image_widget())
        return steps + [("text", "Here is the chart I meant to save.\n\n" + directive(payload))]
    if re.search(r"\bwidget (gateway|private) image\b", lower):
        private = "private" in lower
        payloads = [create(raw) for raw in gateway_image_widgets(private)]
        lead = "Here are the private pictures." if private else "Here are the pictures from the project."
        # A reply's own image that names a file on the gateway (docs/chat.md §3).
        reply = [] if private else ["The diagram itself:\n\n![The launch flow diagram](~/Code/hermes-site/diagrams/launch-flow.png)"]
        return steps + [("text", "\n\n".join([lead] + [directive(p) for p in payloads] + reply))]
    if re.search(r"\bwidget private publish\b", lower):
        payload = create({**publish_approval(), "sensitivity": "private"})
        return steps + [("text", "Ready to publish this private changelog.\n\n" + directive(payload))]
    if "private" in lower:
        _, raw = examples("chart")[0]
        payload = create({**raw, "sensitivity": "private"})
        return steps + [("text", "Here is this week's pulse.\n\n" + directive(payload))]
    if "suggestions" in lower:
        _, raw = examples("metric")[0]
        first = create(raw)
        follow = create({"type": "choice", "v": 1, "title": "Ask next", "as_of": rfc3339(now()), "style": "suggestions",
                         "fallback_text": "Ask next: compare with last week, or break it down by product.",
                         "options": [{"id": "week", "label": "Compare with last week"},
                                     {"id": "products", "label": "Break it down by product"},
                                     {"id": "month", "label": "What will this month end at?"}]})
        return steps + [("text", "Revenue is up today.\n\n" + directive(first) + "\n\n" + directive(follow))]
    if re.search(r"\bwidget chart bare\b", lower):
        named = dict(examples())
        chart = create(named["chart-2"])
        agenda = create(named["agenda-1"])
        # Two directives with no prose and no alt attribute (`AssistantTurn.landing == .reply`).
        return steps + [("text", f'::widget{{id="{chart["id"]}"}}\n\n::widget{{id="{agenda["id"]}"}}')]
    if re.search(r"\bwidget chart delayed\b", lower):
        named = dict(examples())
        chart = create(named["chart-2"])
        approval = create(publish_approval())
        # Stream all three directives before agenda-1's tool result arrives so the approval card
        # below is interactive before the chart+agenda pair resolves.
        agenda_raw = named["agenda-1"]
        agenda_outcome = op_create({**agenda_raw, "__producer": producer} if producer else agenda_raw, session)
        agenda = agenda_outcome["payload"]
        return steps + [
            ("text", directive(chart) + "\n\n" + directive(agenda) + "\n\n" + directive(approval)),
            ("sleep", 6.0),
            ("tool", {"op": "create", "payload": agenda_raw}, dump(agenda_outcome)),
        ]
    if re.search(r"\bwidget chart (?:pair|agenda)\b", lower):
        named = dict(examples())
        chart = create(named["chart-2"])
        agenda = create(named["agenda-1"])
        return steps + [("text", "Here is this week's installs beside today's schedule.\n\n" + directive(chart) + "\n\n" + directive(agenda))]
    if re.search(r"\bwidget wide table\b", lower):
        return steps + [("text", wide_table_reply(create))]
    if re.search(r"\bwidget wide\b", lower):
        return steps + [("text", wide_reply(create))]
    if re.search(r"\bwidget revise\b", lower):
        # The chat's newest chart, one revision on: a pin of it says Updated (docs/widgets.md §4.1).
        with LOCK:
            charts = [wid for wid, record in WIDGETS.items() if record.get("session") == session and "parent" not in record
                      and record["revisions"][-1].get("type") == "chart"]
            latest = copy.deepcopy(WIDGETS[charts[-1]]["revisions"][-1]) if charts else None
        if latest is None:
            return [("text", "There's no chart in this chat to update yet.")]
        raw = {k: v for k, v in latest.items() if k not in ("id", "rev", "producer", "resolution")}
        raw["as_of"] = rfc3339(now())
        raw["subtitle"] = "Updated with today's numbers"
        outcome = op_update(charts[-1], raw)
        steps.append(("tool", {"op": "update", "id": charts[-1], "payload": raw}, dump(outcome)))
        return steps + [("text", "I've updated the chart with today's numbers.")]
    named = dict(examples())
    picked = re.findall(r"\b([a-z]+-\d+)\b", lower) if lower.startswith("widget ") else []
    kinds = {name.rpartition("-")[0] for name in named}
    kind = next((k for k in sorted(kinds) if re.search(rf"\bwidget {re.escape(k)}\b(?!-)", lower)), None)
    if picked and all(name in named for name in picked):
        chosen = [(name, named[name]) for name in picked]
        lead = "Here are " + ", ".join(picked) + "."
    elif kind:
        chosen = examples(kind)
        lead = f"Here are the {kind} widgets."
    else:
        found = re.search(r"widgets\s+(\d+)", lower)
        page = int(found.group(1)) if found else 1
        everything = examples()
        chosen = everything[(page - 1) * 3:page * 3]
        pages = (len(everything) + 2) // 3
        lead = f"Widgets, page {page} of {pages}." if chosen else f"There are {pages} pages of widgets."
    parts = [f"{name}\n\n" + directive(create(raw)) for name, raw in chosen]
    return steps + [("text", "\n\n".join([lead] + parts))]


def gateway_image_widgets(private):
    """"widget gateway image": the media, guide and flashcard examples with their pictures moved to
    files in the project (`hermes-file:`, relative to the chat's folder, which is the home folder
    here). "widget private image" marks them all private. Three, as many as a reply shows
    (docs/widgets.md §2)."""
    extra = {"sensitivity": "private"} if private else {}
    _, media = examples("media")[0]
    media.pop("source", None)
    media["items"][0]["media"] = {"src": "hermes-file:Code/hermes-site/diagrams/launch-flow.png", "width": 960, "height": 640,
                                  "alt": "A diagram of the launch flow: three white steps joined left to right on a violet to blue background"}
    media["items"][0]["caption"] = "The launch flow, from the project's diagrams."
    media["items"][0].pop("credit", None)
    media["title"] = "Launch flow"
    media.pop("actions", None)
    media["fallback_text"] = "The launch flow diagram (diagrams/launch-flow.png): three steps, left to right."
    _, guide = examples("guide")[0]
    # On the step the guide opens at, so it shows without paging.
    opening = next(s for s in guide["steps"] if s["id"] == guide.get("start_at", guide["steps"][0]["id"]))
    opening["image"] = {"src": "hermes-file:Code/hermes-site/diagrams/hinge-step.png", "width": 800, "height": 500,
                                  "alt": "Three white bars of different lengths on a green background"}
    _, card = examples("flashcard")[1]
    card["cards"][0]["media"] = {"src": "hermes-file:Code/hermes-site/diagrams/orbit-card.png",
                                 "alt": "A white square in the middle of an orange to pink square, with two small squares at its corners"}
    return [{**raw, **extra} for raw in (media, guide, card)]


def media_widgets():
    """"widget media" (docs/widgets.md §9.1): a video the Bot keeps on its gateway, with its poster
    and an Open action naming the file, and a grid of twelve screenshots with an Open action naming
    the first one. Each opens full screen; the files are inspector.py's `MEDIA` and `SHOTS`
    (published as `MEDIA_SHOTS`)."""
    site = "hermes-file:Code/hermes-site/"
    video = {
        "type": "media", "v": 1, "title": "Site walkthrough", "as_of": rfc3339(now()), "layout": "single",
        "items": [{"id": "walkthrough", "caption": "A six-second pass over the new homepage.",
                   "media": {"src": site + "media/walkthrough.mp4", "kind": "video", "width": 480, "height": 270,
                             "duration": 6, "thumb": site + "photos/home-hero.png",
                             "alt": "A screen recording that scrolls down the new homepage"}}],
        "actions": [{"id": "open-video", "label": "Open Video", "kind": "open", "url": site + "media/walkthrough.mp4"}],
        "fallback_text": "The site walkthrough (Code/hermes-site/media/walkthrough.mp4), six seconds.",
    }
    shots = (B or {}).get("MEDIA_SHOTS") or []
    if not shots:
        return [video]   # gateway only: the screenshots live in the mock backend's project
    grid = {
        "type": "media", "v": 1, "title": "Site screenshots", "as_of": rfc3339(now()), "layout": "grid",
        "items": [{"id": f"shot-{index + 1}", "caption": alt + ".",
                   "media": {"src": site + path, "width": 640, "height": 480, "alt": alt}}
                  for index, (path, alt) in enumerate(shots)],
        "actions": [{"id": "open-first", "label": "Open Original", "kind": "open", "url": site + shots[0][0]}],
        "fallback_text": "Twelve screenshots of the site (Code/hermes-site/photos/).",
    }
    return [video, grid]


def refused_media_widget():
    """"widget media refused": a grid of every way a picture or video doesn't open (docs/widgets.md
    §9.1): gone (404), a picture over 50 MB (videos have no cap), not allowed (Hermes's
    sensitive-file 403), a file that isn't a video and a video on another host (asks first). Plain http can't be sent: the widget schema
    takes only https and `hermes-file:` addresses."""
    site = "hermes-file:Code/hermes-site/"

    def item(ident, src, alt, kind="image", **extra):
        return {"id": ident, "caption": alt + ".", "media": {"src": src, "alt": alt, "kind": kind, **extra}}

    return {
        "type": "media", "v": 1, "title": "Old recordings", "as_of": rfc3339(now()), "layout": "grid",
        "items": [
            item("gone-video", site + "media/old-demo.mp4", "The first demo, since deleted", "video", duration=42),
            item("private-video", site + "pairing/screen.mp4", "The pairing screen recording", "video", duration=12),
            item("broken-video", site + "media/broken.mp4", "A recording that didn't finish saving", "video", duration=8),
            item("gone-picture", site + "photos/old-hero.png", "The old homepage hero, since deleted"),
            item("big-picture", site + "photos/print-scan.png", "The print scan, 60 MB"),
            item("private-picture", site + "pairing/code.png", "The pairing code"),
            item("web-video", "https://media.example.com/clips/launch.mp4", "The launch video on the press site", "video", duration=30),
        ],
        "fallback_text": "Old recordings: seven files, most of them gone, private or too big to open.",
    }


def web_video_widget(port):
    """"widget media web <port>": a video on an https site that isn't the gateway (media_site.py
    on that port), which the card asks before loading and the app streams with Range reads
    (docs/widgets.md §9.3)."""
    return {
        "type": "media", "v": 1, "title": "Launch video", "as_of": rfc3339(now()), "layout": "single",
        "items": [{"id": "launch", "caption": "The launch video, from the press site.",
                   "media": {"src": f"https://localhost:{port}/clips/launch.mp4", "kind": "video",
                             "width": 640, "height": 360, "alt": "The launch video on the press site"}}],
        "fallback_text": f"The launch video: https://localhost:{port}/clips/launch.mp4",
    }


def missing_image_widget():
    """"widget missing image": a media widget whose `hermes-file:` picture isn't on the gateway (404)."""
    _, media = examples("media")[0]
    media.pop("source", None)
    media.pop("actions", None)
    media["items"][0]["media"] = {"src": "hermes-file:Code/hermes-site/diagrams/missing-chart.png",
                                  "alt": "A chart of sign-ups by week that the Bot meant to save"}
    media["items"][0]["caption"] = "Sign-ups by week."
    media["items"][0].pop("credit", None)
    media["title"] = "Sign-ups"
    media["fallback_text"] = "Sign-ups by week (Code/hermes-site/diagrams/missing-chart.png)."
    return media


WIDE_PATH = "~/projects/hermes-app/Packages/HermesKit/Sources/HermesKit/Transcript/LiveTurnReducer+FoldingHelpers.swift"
WIDE_LINE = ("xcodebuild -project Hermes.xcodeproj -scheme Hermes -configuration Debug -destination 'generic/platform=iOS Simulator' "
             "-derivedDataPath build/DerivedData -resultBundlePath build/Results/transcript-folding.xcresult build | tee build/ios.log")


def wide_reply(create):
    """"widget wide": a reply whose every part is longer than an iPhone is wide (#46). Each must wrap, or
    scroll inside its own block, and never widen the reply."""
    stamp = rfc3339(now())
    details = create({
        "type": "details", "v": 1, "title": "Transcript folding build", "subtitle": "Studio Mac, Debug, iOS Simulator",
        "icon": "hammer.fill", "as_of": stamp,
        "sections": [{"fields": [
            {"label": "Working copy on the build machine", "value": WIDE_PATH, "mono": True, "copy": True},
            {"label": "Last result", "value": "Failed: LiveTurnReducerFoldingTests.helperStepsFinishingOutOfOrderFoldIntoTheirParent (exit 65)",
             "state": "critical"},
            {"label": "Branch", "value": "feature/transcript-folding-helpers-that-finish-out-of-order", "mono": True},
            {"label": "Why it failed, in the test log's words", "value": "The second helper's steps were folded under the first "
             "helper because both finished in the same tick, so the parent lost track of which steps were its own.",
             "detail": "Seen 3 times in the last 10 runs"},
            {"label": "Status", "value": "Needs a look", "state": "warning"},
            {"label": "Duration", "value": {"value": 41.2, "format": "duration"}},
        ]}],
        "fallback_text": "Transcript folding build on Studio Mac failed (exit 65): helper steps finishing out of order "
                         "fold into the wrong parent.",
    })
    snippet = create({
        "type": "code", "v": 1, "title": "The failing assertion", "subtitle": "LiveTurnReducerFoldingTests.swift",
        "as_of": stamp, "kind": "snippet", "language": "swift",
        "text": "@Test func helperStepsFinishingOutOfOrderFoldIntoTheirParent() async throws {\n"
                "    #expect(folded.groups.map(\\.parentID) == [first.id, second.id], \"each helper's steps fold under the helper that "
                "started them, even when both finish in the same tick of the reducer's clock\")\n}",
        "fallback_text": "The failing assertion: each helper's steps fold under the helper that started them.",
    })
    output = create({
        "type": "code", "v": 1, "title": "What the build printed", "as_of": stamp, "kind": "output", "language": "shell",
        "command": WIDE_LINE,
        "text": "Test Suite 'LiveTurnReducerFoldingTests' started.\n"
                "LiveTurnReducerFoldingTests.swift:42: error: Expectation failed: (folded.groups.map(\\.parentID) → "
                "[\"h_8f2c1a\", \"h_8f2c1a\"]) == ([first.id, second.id] → [\"h_8f2c1a\", \"h_3d9e7b\"])\n"
                "** TEST FAILED ** (exit 65)",
        "result": {"state": "critical", "label": "Failed in 41.2 s", "exit_code": 65, "duration": 41.2,
                   "output": "1 of 214 tests failed: LiveTurnReducerFoldingTests.helperStepsFinishingOutOfOrderFoldIntoTheirParent"},
        "fallback_text": "The build printed a failed expectation in LiveTurnReducerFoldingTests (exit 65).",
    })
    return "\n\n".join([
        f"The reducer lives in `{WIDE_PATH}`, and the test that fails is "
        "`LiveTurnReducerFoldingTests.helperStepsFinishingOutOfOrderFoldIntoTheirParent_whenBothFinishInTheSameTick`.",
        "To build it the way the check does:",
        f"```shell\n{WIDE_LINE}\n```",
        directive(details),
        directive(snippet),
        "And what it printed:",
        directive(output),
    ])


def wide_table_reply(create):
    """"widget wide table": a table whose every column is longer than an iPhone is wide (#46): long
    headings, text and mono values, and a cell drawn as a long state tag. It reflows, and wraps."""
    table = create({
        "type": "table", "v": 1, "title": "Flaky tests this week", "subtitle": "Transcript folding, Debug, iOS Simulator",
        "icon": "exclamationmark.triangle.fill", "as_of": rfc3339(now()), "noun": "tests",
        "columns": [
            {"key": "test", "label": "Test that failed"},
            {"key": "branch", "label": "Branch it failed on", "mono": True},
            {"key": "result", "label": "Last result", "format": "text"},
            {"key": "failures", "label": "Failures this week", "format": "integer"},
        ],
        "rows": [
            {"test": "LiveTurnReducerFoldingTests.helperStepsFinishingOutOfOrderFoldIntoTheirParent",
             "branch": "feature/transcript-folding-helpers-that-finish-out-of-order",
             "result": {"value": "Failed: helper steps folded under the wrong parent (exit 65)", "state": "critical"},
             "failures": 3},
            {"test": "TranscriptFoldingSnapshotTests.aLongReplyWithThreeWidgetsKeepsItsHeightWhileStreaming",
             "branch": "feature/transcript-folding-reserved-heights-for-widgets-in-replies",
             "result": {"value": "Passed after a retry on the second run of the suite", "state": "warning"},
             "failures": 1},
        ],
        "fallback_text": "Flaky tests this week: helper steps finishing out of order failed 3 times (exit 65); "
                         "reserved heights while streaming failed once and passed on a retry.",
    })
    return "Two tests failed this week, one of them three times.\n\n" + directive(table)


def answer_script(text):
    """An answer arrives as the person's message: claim it, then act and resolve."""
    heading, _, details = text.partition("\n")
    match = re.match(r"\[widget (w_[A-Za-z0-9]+) rev (\d+)\] ([A-Za-z0-9_.-]+)", heading)
    if not match:
        return [("text", "I couldn't read that answer.")]
    widget_id, rev, action = match.group(1), int(match.group(2)), match.group(3)
    try:
        line = json.loads(details.strip().split("\n", 1)[0]) if details.strip() else {}
    except ValueError:
        line = {}
    mid, values = str(line.get("mid") or uuid.uuid4().hex), line.get("values") or {}
    claim_args = {"op": "claim", "id": widget_id, "rev": rev, "action": action, "mid": mid, "values": values}
    for key in ("sig", "device"):
        if line.get(key):
            claim_args[key] = line[key]
    verdict = op_claim(widget_id, rev, action, mid, values, sig=line.get("sig"), device=line.get("device"))
    steps = [("tool", claim_args, dump(verdict))]
    if PUSH is not None:
        PUSH.withdraw([widget_id])  # the push plugin's pre_tool_call on a claim
    if HOLD.get(mid):
        steps.append(("sleep", HOLD.pop(mid)))
    outcome = verdict.get("result")
    if "error" in verdict:
        return steps + [("text", "I couldn't take that answer: " + verdict["error"])]
    if outcome == "already_answered":
        return steps + [("text", f"That was already answered ({verdict.get('action')}) by {verdict.get('by') or 'another device'}, so I left it.")]
    if outcome == "expired":
        resolved = op_resolve(widget_id, "expired", "Expired · nothing happened", action=action)
        steps.append(("tool", {"op": "resolve", "id": widget_id, "state": "expired"}, dump(resolved)))
        return steps + [("text", "That request had expired, so I didn't do anything.")]
    if outcome == "stale_rev":
        return steps + [("text", "That was an older version; the terms have changed since. Have a look at the new one.")]
    if outcome == "unsigned":
        return steps + [("text", "I can only act on that approval from the Hermes app, with Face ID.")]
    if outcome != "ok":
        return steps + [("text", "I couldn't take that answer.")]
    if verdict.get("replay") and verdict.get("resolution"):
        return steps + [("text", "I've already done that.")]
    if widget_id in SILENT:
        SILENT.discard(widget_id)
        return steps + [("text", "On it.")]
    op, resolved, sentence = act(widget_id, action, values)
    if resolved is not None:
        steps.append(("tool", op, dump(resolved)))
    return steps + [("text", sentence)]


def act(widget_id, action, values):
    """What the agent does with a claimed answer, and the update or resolve it makes."""
    with LOCK:
        payload = copy.deepcopy(WIDGETS[widget_id]["revisions"][-1])
    kind = payload.get("type")

    def resolve(state, message, **extra):
        return ({"op": "resolve", "id": widget_id, "state": state, "message": message, **extra},
                op_resolve(widget_id, state, message, action=action, **extra))

    def update(changed):
        raw = {k: v for k, v in changed.items() if k not in ("id", "rev", "producer", "resolution")}
        return {"op": "update", "id": widget_id, "payload": raw}, op_update(widget_id, raw)

    if kind == "checklist" and action == "check":
        for item in payload.get("items") or []:
            if item["id"] in (values.get("checked") or []):
                item["checked"] = True
            if item["id"] in (values.get("unchecked") or []):
                item["checked"] = False
        done = sum(1 for i in payload.get("items") or [] if i.get("checked"))
        return (*update(payload), f"Ticked. {done} of {len(payload.get('items') or [])} done.")
    if kind == "control" and action == "set":
        for control in payload.get("controls") or []:
            if control.get("id") == values.get("control"):
                control["value"] = values.get("value")
        return (*update(payload), "Done; it reports the new setting.")
    if kind == "approval" and action == "approve":
        verb = (payload.get("subject") or {}).get("verb") or "Done"
        return (*resolve("done", f"{verb} · done"), f"{verb}: done.")
    if kind == "approval" and action == "reject":
        return (*resolve("rejected", "Not done · you said no"), "Okay, I didn't do it.")
    if kind == "approval" and action == "edit":
        subject = payload.get("subject") or {}
        if subject.get("message") and values.get("text"):
            subject["message"]["text"] = values["text"]
        return (*update(payload), "I changed it. Have a look at the new version.")
    if kind == "choice" and action == "answer":
        labels = [o["label"] for o in payload.get("options") or [] if o["id"] in (values.get("selected") or [])]
        if values.get("other"):
            labels.append(str(values["other"]))
        message = ", ".join(labels) or "None of these"
        answer = {k: v for k, v in values.items() if k in ("selected", "other")}
        return (*resolve("done", message[:120], answer=answer), f"Got it: {message}.")
    if kind == "form" and action == "submit":
        return (*resolve("done", "Sent · Hermes is on it", submitted=values), "Thanks, that's everything I need.")
    if action == "cancel":
        return (*resolve("cancelled", "Cancelled · nothing was sent"), "Cancelled.")
    if kind == "flashcard" and action == "rate":
        count = len(values.get("ratings") or [])
        return (*resolve("done", f"{count} cards rated · next review tomorrow"), f"Saved {count} ratings.")
    if kind == "receipt" and action == "undo":
        return (*resolve("done", "Undone · nothing was charged", undone={"at": rfc3339(now()), "message": "Order cancelled"}),
                "Cancelled the order.")
    if kind == "alert" and action == "acknowledge":
        return (*resolve("done", "You're on it"), "Noted: you're on it.")
    if kind == "compare" and action == "answer":
        name = next((o.get("name") or o.get("title") for o in payload.get("options") or [] if o.get("id") == values.get("option")), "that one")
        return (*resolve("done", f"Going with {name}"[:120]), f"Going with {name}.")
    if action == "refresh":
        payload["as_of"] = rfc3339(now())
        return (*update(payload), "Here's the latest.")
    label = action.replace("_", " ")
    return (*resolve("done", f"Done: {label}"[:120]), f"Done: {label}.")


# ---------------------------------------------------------------- the two transports


def play_run(run, gateway):
    """Over the API server: the tool row is stored before ``tool.completed``, whose preview is cut at 500."""
    sid = run.session_id
    run.status = "running"
    gateway.add_message(sid, "user", run.text)
    session = gateway.SESSIONS.get(sid)
    if session is not None and not session.get("title"):
        session["title"] = run.text.strip().split("\n")[0][:48]
    for kind, *rest in script(run.text, sid):
        if run.stop.is_set():
            break
        if kind == "sleep":
            time.sleep(rest[0])
        elif kind == "tool":
            args, outcome, *named = rest
            name = named[0] if named else "widget"
            call = f"call_{uuid.uuid4().hex[:8]}"
            gateway.add_message(sid, "assistant", "", finish_reason="tool_calls",
                                tool_calls=[{"id": call, "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}])
            run.emit("tool.started", tool=name, preview=args.get("op") or args.get("type") or args.get("query"))
            time.sleep(0.3)
            gateway.add_message(sid, "tool", outcome, tool_call_id=call, tool_name=name)
            run.emit("tool.completed", tool=name, duration=0.3, error=False, preview=outcome[:500])
        else:
            out, _ = gateway.stream_text(run, rest[0], chunk=8, delay=0.015)
            gateway.add_message(sid, "assistant", out, finish_reason="stop")
            run.output = out
    if run.stop.is_set():
        run.status = "cancelled"
        run.emit("run.cancelled", completed=False, partial=True, interrupted=True)
    else:
        run.status = "completed"
        run.emit("run.completed", completed=True, partial=False, interrupted=False, output=run.output,
                 usage={"input_tokens": 920, "output_tokens": 140, "total_tokens": 1060})


def play_socket(sid, text):
    """Over the socket: ``tool.complete`` carries the parsed result, as Hermes sends it with tool progress on."""
    stored = B["RUNTIME"][sid]["stored"]
    C.G.add_message(stored, "user", text)
    C.emit(sid, "session.info", {"running": True})
    C.emit(sid, "message.start", {})
    time.sleep(0.25)
    answer = ""
    for kind, *rest in script(text, stored):
        if kind == "sleep":
            time.sleep(rest[0])
        elif kind == "tool":
            args, outcome, *named = rest
            name = named[0] if named else "widget"
            if not C.tool(sid, stored, name, args, 0.3, context=args.get("op") or args.get("type") or args.get("query"),
                          result=outcome):
                return C.finish(sid, stored, answer, status="interrupted")
        else:
            answer = rest[0] if marked(sid, stored) else as_text(rest[0])
            if not C.stream(sid, answer):
                return C.finish(sid, stored, answer, status="interrupted")
    return C.finish(sid, stored, answer)


def marked(*ids):
    with LOCK:
        return any(i in MARKED for i in ids if i)


def as_text(words):
    """The plugin's ``transform_llm_output`` for a chat that isn't the app's: each directive becomes
    its widget's plain text."""
    def text(match):
        payload = newest_payload(match.group(1))
        return (payload or {}).get("fallback_text") or (match.group(2) or "").replace("\\\"", "\"")
    return re.sub(r'^::widget\{id="(w_[A-Za-z0-9]+)"(?: alt="((?:[^"\\]|\\.)*)")?[^\n]*\}$', text, words, flags=re.M)


def play_bot_chat(sid, text):
    """A Bot Chat (backend.py's ``run_turn``): the same turn in the Bot's own chat, its widgets the Bot's."""
    runtime = B["RUNTIME"][sid]
    stored = B["ensure_row"](sid)
    profile = runtime["profile"]
    B["begin_turn"](sid, stored, text, B["add_message"])
    time.sleep(0.25)
    answer = ""
    producer = {"name": B["bot_title"](profile)[:40], "bot": "hermes" if B["PROFILES"][profile]["is_default"] else profile}
    for kind, *rest in script(text, stored, producer):
        if kind == "sleep":
            time.sleep(rest[0])
        elif kind == "tool":
            args, outcome, *named = rest
            B["tool"](sid, stored, named[0] if named else "widget", args, outcome, 0.3,
                      args.get("op") or args.get("type") or args.get("query"))
        elif kind == "said":
            said_with_call(sid, stored, *rest)
        else:
            answer = rest[0] if marked(sid, stored) else as_text(rest[0])
            if not answer:
                continue
            if B["stream"](sid, answer) is False:
                return B["finish"](sid, stored, answer, status="interrupted")
    return B["finish"](sid, stored, answer)


def said_with_call(sid, stored, text, args, outcome):
    """Text and a widget call in one assistant message, as a model writes them when it says the
    reply first and calls the tool after it."""
    B["stream"](sid, text)
    call = f"call_{secrets.token_hex(4)}"
    B["add_message"](stored, "assistant", text, finish_reason="tool_calls",
                     tool_calls=[{"id": call, "type": "function", "function": {"name": "widget", "arguments": json.dumps(args)}}])
    B["emit"](sid, "tool.start", {"tool_id": call, "name": "widget", "context": args.get("op"), "args": args})
    time.sleep(0.3)
    B["add_message"](stored, "tool", outcome, tool_call_id=call, tool_name="widget")
    B["emit"](sid, "tool.complete", {"tool_id": call, "name": "widget", "args": args, "duration_s": 0.3,
                                     **B["tool_complete_fields"]("widget", outcome, 0.3)})


def inline_block(payload):
    """A widget as the plugin writes it into a reply for a marked room: an inline block."""
    return "```widget\n" + dump(payload) + "\n```"


# ---------------------------------------------------------------- a Bot's daily routine

ROUTINE = re.compile(r"\bwidget routine(?: (json old|json|directive|missing|broken))?\b")


def routine_plan(producer):
    """The routine's widget as the agent sends it: a private stack whose second part is a recipe
    (a guide with what it needs and how much), today's date in its subtitle."""
    moment = now()
    _, guide = examples("guide")[0]
    guide.pop("__producer", None)
    guide.pop("source", None)
    guide = {**guide, "ref": "lunch", "title": "Lunch: " + guide["title"].lower(), "sensitivity": "private",
             "as_of": rfc3339(moment)}
    return {
        "type": "stack", "v": 1, "title": "Daily plan", "subtitle": "Daily at 7 AM · " + moment.strftime("%A"),
        "icon": "fork.knife", "as_of": rfc3339(moment), "sensitivity": "private",
        "schedule": {"label": "Daily at 7 AM", "task": "daily-plan"}, "tag": "Scheduled",
        "children": [
            {"ref": "today", "type": "summary", "v": 1, "title": "Today", "icon": "sun.horizon.fill",
             "as_of": rfc3339(moment), "sensitivity": "private", "kind": "brief",
             "tldr": "A light day: lunch at home, a walk after 5 and nothing to buy.",
             "points": [{"text": "Lunch is the satay bowl, 25 minutes", "emphasis": "satay bowl"},
                        {"text": "Everything for it is in the kitchen", "state": "ok"}],
             "fallback_text": "Today: lunch at home, a walk after 5 and nothing to buy."},
            guide,
        ],
        "fallback_text": "Daily plan. Today: lunch at home, a walk after 5 and nothing to buy. Lunch: chicken satay bowl, 25 minutes.",
        "__producer": producer,
    }


def typed_payload(raw):
    """The payload as an agent types it out when it writes the widget instead of calling the tool:
    ids of its own making (with underscores, which the tool never uses), rev and producer copied
    from blocks it has seen, and its parts without a producer."""
    payload = copy.deepcopy(raw)
    producer = payload.pop("__producer")
    payload = {**payload, "id": "w_dp_" + now().strftime("%a%H%M").lower(), "rev": 1, "producer": producer}
    for child in payload["children"]:
        child["id"] = payload["id"] + "_" + child.pop("ref")[0]
    return order(payload)


def routine_turn(sid, text):
    """"widget routine …" in a Bot Chat: the Bot runs its Daily plan routine now and the routine's
    output arrives the way the plugin delivers it (cron to the app). ``json`` is a routine whose
    agent typed the payload as a json block, which plugin 1.4.0 stores and delivers as a widget
    (``json old``: 1.3.0 left it as code; ``broken``: cut off halfway, so no plugin can read it);
    ``directive`` and ``missing`` have the Bot repeat the
    widget's directive in its own reply, for a stored widget and for one whose create was refused."""
    runtime = B["RUNTIME"][sid]
    stored = B["ensure_row"](sid)
    profile = runtime["profile"]
    B["begin_turn"](sid, stored, text, B["add_message"])
    variant = ROUTINE.search(text.lower()).group(1) or "block"
    producer = {"name": B["bot_title"](profile)[:40], "bot": "hermes" if B["PROFILES"][profile]["is_default"] else profile}
    raw = routine_plan(producer)
    title = "Daily plan"
    reply = "Your **daily plan** is in: a light day, and lunch is the satay bowl."
    if variant == "json old":
        output = "Here's your plan for today.\n\n```json\n" + json.dumps(typed_payload(raw), indent=2, ensure_ascii=False) + "\n```"
    elif variant == "broken":
        # A smaller model stops halfway through the payload: the block holds half of it, so
        # neither plugin nor app can read it, and the words after it still arrive.
        typed = json.dumps(typed_payload(raw), indent=2, ensure_ascii=False)
        output = ("Here's your plan for today.\n\n```json\n" + typed[:len(typed) // 2] + "\n```"
                  + "\n\nLunch is the satay bowl, and the rest of the day is clear.")
    elif variant == "missing":
        # The routine's create was refused ("stored": false), so the plugin wrote the directive's alt
        # in its place; the Bot's reply repeats the directive, which no widget answers.
        typed = typed_payload(raw)
        output = "Here's your plan for today.\n\nDaily plan: lunch is the satay bowl"
        reply = ("Your **daily plan** is in.\n\n" + f'::widget{{id="w_{typed["id"][5:]}Lost" alt="Daily plan: lunch is the satay bowl"}}'
                 + "\n\nLunch is the satay bowl, and the rest of the day is clear.")
    else:
        # For ``json``, plugin 1.4.0 creates what the agent typed (its ids, rev and producer set by the
        # tool), so the delivery is the same block the tool's widget would have made.
        payload, refs = prepare(raw)
        with LOCK:
            payload["id"], payload["rev"] = unused_id(), 1
            payload = order(payload)
            WIDGETS[payload["id"]] = {"revisions": [payload], "claims": {}, "answered": {}, "children": refs, "session": ""}
        output = "Here's your plan for today.\n\n" + inline_block(payload)
        if variant == "directive":
            reply = "Your **daily plan** is in.\n\n" + directive(payload) + "\n\nLunch is the satay bowl, and the rest of the day is clear."
    answer = "Running Daily plan now."
    B["stream"](sid, answer)
    threading.Timer(1.5, B["deliver_routine"], args=(profile, title, output, reply)).start()
    return B["finish"](sid, stored, answer)


def room_turn(room, text):
    """A marked room (``/app-widgets room``): Ops answers with a widget for the person as an inline
    block, and acts on answers. The app reads updates with ``/app-widgets get``: a room shows no
    tool rows."""
    C.room_event(room, "message.user", {"kind": "user", "id": "app"}, {"text": text, "thread_id": "main"})
    room["working"] = True
    fields = {"discussion_event_id": "dw", "member_id": "ops", "member_index": 0, "round_index": 0, "task_id": "taskw",
              "thread_id": "main", "turn_id": f"turnw{len(room['events'])}"}
    C.room_event(room, "turn.started", {"kind": "gateway", "id": "mock"}, fields)
    time.sleep(1.0)
    words = ""
    for kind, *rest in script(text, room["room_id"]):
        if kind == "text":
            words = rest[0]
        elif kind == "sleep":
            time.sleep(rest[0])
    if not text.strip().startswith("[widget "):
        # The plugin turns each directive into its payload, inline, for a marked room.
        def block(match):
            payload = newest_payload(match.group(1))
            return inline_block(payload) if payload else match.group(0)
        words = re.sub(r'^::widget\{id="(w_[A-Za-z0-9]+)"[^\n]*\}$', block, words, flags=re.M)
    message = C.room_event(room, "message.member", {"kind": "member", "id": "ops", "profile": "ops"}, {**fields, "text": words})
    C.room_event(room, "turn.settled", {"kind": "gateway", "id": "mock"},
                 {**fields, "message_event_id": message["event_id"], "passed": False, "seen_through_seq": message["seq"]})
    C.room_event(room, "room.activity", {"kind": "gateway", "id": "mock"},
                 {"status": "settled", "reason_code": "silent_round", "thread_id": "main", "discussion_event_id": "dw"})
    room["working"] = False


def newest_payload(widget_id):
    with LOCK:
        record = WIDGETS.get(widget_id)
        return copy.deepcopy(record["revisions"][-1]) if record else None


def install_gateway(gateway):
    """server.py: the toolset in ``/v1/toolsets`` and the scenario in runs."""
    if not ENABLED["on"]:
        return
    if not any(t["name"] == "widgets" for t in gateway.TOOLSETS):
        gateway.TOOLSETS.append(dict(TOOLSET))
    original = gateway.agent_turn

    def agent_turn(run):
        if not matches(run.text):
            return original(run)
        try:
            play_run(run, gateway)
        finally:
            run.finish()

    gateway.agent_turn = agent_turn


def install_backend(backend_globals, chats, push=None):
    """backend.py: the plugin in ``tools.list``, ``/app-widgets``, the scenario in socket chats, and
    another device's answer. With the push mock (push.py), a reply that asks with a widget notifies,
    reading this store as the push plugin reads the real one, and an answer withdraws it."""
    global B, C, PUSH
    B, C = backend_globals, chats
    if not ENABLED["on"]:
        return
    if push is not None and getattr(push, "notices", None) is not None:
        PUSH = push
        push.notices._stored_widget = newest_payload
    methods = backend_globals["METHODS"]
    original_tools, original_dispatch = methods.get("tools.list"), methods.get("command.dispatch")

    def tools_list(params):
        listing = dict(original_tools(params) if original_tools else {"toolsets": []})
        listing["toolsets"] = [r for r in listing.get("toolsets", []) if r.get("name") != "widgets"] + [
            {"name": "widgets", "description": TOOLSET["description"], "tool_count": 2, "enabled": True, "tools": TOOLSET["tools"]}]
        return listing

    def dispatch(params):
        if str(params.get("name") or "").lstrip("/") == "app-widgets":
            return {"type": "plugin", "output": command(params.get("arg") or "")}
        if original_dispatch:
            return original_dispatch(params)
        raise backend_globals["RPCError"](4018, f"not a quick/plugin/bundle/skill command: {params.get('name')}")

    def another_device(query, body):
        # Mock-only: someone answers from another device, as a message in the widget's chat.
        with LOCK:
            # No id: the newest widget a reply made (not a stack's part).
            widget_id = body.get("id") or next((k for k in reversed(list(WIDGETS)) if not WIDGETS[k].get("parent")), "")
            record = WIDGETS.get(widget_id)
            if record is None:
                return 404, {"detail": "No such widget"}
            payload = record["revisions"][-1]
            stored = record.get("session") or ""
        with backend_globals["LOCK"]:
            sid = next((k for k, r in backend_globals["RUNTIME"].items() if r.get("stored") == stored), None)
        if sid is None:
            return 404, {"detail": "That chat isn't open on the socket."}
        line = {"mid": uuid.uuid4().hex, "values": body.get("values") or {}, "device": body.get("device") or "Mac"}
        if body.get("hold"):
            HOLD[line["mid"]] = float(body["hold"])
        text = f"[widget {payload['id']} rev {payload['rev']}] {body.get('action') or 'approve'}\n{dump(line)}"
        runner = chats.run_chat_turn if backend_globals["RUNTIME"][sid].get("kind") == "chat" else backend_globals["run_turn"]
        backend_globals["start_turn"](sid, text, runner)
        return 200, {"ok": True, "session_id": sid, "rev": payload["rev"]}

    original_submit = methods.get("prompt.submit")

    def submit(params):
        # Before the turn runs, as the plugin's pre_llm_call reads it: the oldest marker for the
        # same text in this chat (by runtime or stored id) is used up.
        sid = str(params.get("session_id") or "")
        stored = (backend_globals["RUNTIME"].get(sid) or {}).get("stored") or ""
        sha = hashlib.sha256(str(params.get("text") or "").encode("utf-8")).hexdigest()
        now = time.time()
        taken = None
        with LOCK:
            # One marker is filed under each of the chat's ids: the turn uses up its copy in each.
            for session_id in dict.fromkeys(i for i in (sid, stored) if i in CLIENTS):
                markers = [m for m in CLIENTS[session_id] if now - m["at"] <= CLIENT_TTL]
                match = next((m for m in markers if m["sha"] == sha), None)
                if match:
                    markers.remove(match)
                    taken = taken or match
                CLIENTS[session_id] = markers
        found = f"matches the {taken['client']['device']} app's client marker" if taken else "has no client marker"
        # A message sent while the chat's turn runs is held for the next one (`queued`).
        busy = (backend_globals["RUNTIME"].get(sid) or {}).get("running")
        held = " (held for the next turn)" if busy and params.get("queued") else ""
        print(f"[mock-widgets] prompt.submit{held} in {stored or sid}: text_sha256 {sha} {found}", flush=True)
        return original_submit(params)

    methods["tools.list"] = tools_list
    methods["command.dispatch"] = dispatch
    if original_submit:
        methods["prompt.submit"] = submit
    backend_globals["HTTP_ROUTES"][("POST", "/api/mock/widget-answer")] = another_device
    original_turn = chats.run_chat_turn

    def run_chat_turn(sid, text):
        if matches(text):
            return play_socket(sid, text)
        return original_turn(sid, text)

    # Bot Chats run through backend.py's own run_turn (prompt.submit looks it up at each turn).
    original_bot_turn = backend_globals["run_turn"]

    def run_turn(sid, text):
        if matches(text) and ROUTINE.search(text.lower()):
            return routine_turn(sid, text)
        if matches(text):
            return play_bot_chat(sid, text)
        return original_bot_turn(sid, text)

    backend_globals["run_turn"] = run_turn

    chats.run_chat_turn = run_chat_turn
    original_discussion = chats.run_discussion

    def run_discussion(room, text, wait=True, approve=False, **more):
        if room["room_id"] in ROOMS and matches(text):
            return room_turn(room, text)
        return original_discussion(room, text, wait=wait, approve=approve, **more)

    chats.run_discussion = run_discussion
