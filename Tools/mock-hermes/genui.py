"""Boards from Hermes Desktop (`docs/chat.md` §3): the community hermes-genui plugin's dashboard
routes, shaped like its `dashboard/plugin_api.py` (0.4.0), mounted as Hermes mounts a plugin's
routes, under `/api/plugins/hermes-genui/`:

  - GET /blocks/{id}[?version=N] → {blocks, stored, version, updated_at}; an unknown id answers 404
    {"error": "not found"}, a version that isn't a number 1 or up 400 {"error": "version must be a
    number 1 or up"}, one with no archive 404 {"error": "no version N of this board"}.
  - GET /blocks/{id}/markdown[?version=N] → {"markdown": "…"}, the board as the plugin's text writer
    reads it, uncapped; the same refusals, and 500 {"error": "text writer unavailable"} when the
    writer won't load.
  - GET /blocks/{id}/versions → {"versions": [...]} newest first, the live one `current`; a board
    that was never updated lists [].
  - GET /blocks/{id}/state → {"state": {...}} once saved, {} before. PUT {"state": {...}} → {"ok":
    true}; 413 {"error": "state too big"} over 20 KB (the plugin also refuses a body over 32 KB
    with it, which the app's state never comes near), 400 {"error": "body must be {\"state\":
    {...}}"} for anything else.

Hermes itself answers before the plugin does: a plugin that is off (or whose access is withheld)
gets 404 {"detail": "Plugin not found"}, one that isn't installed FastAPI's 404 {"detail": "Not
Found"}, and a missing session token 401 (backend.py's `authorized`).

The plugin writes `::blocks{id="…"}` on a line of its own into replies in Hermes Desktop and the
dashboard, and plain text everywhere else. "desktop board" in a message replies as a Desktop
session does, with the Lisbon board's tag; "desktop board gone" names a board that isn't stored.
Both play on the gateway's runs, socket chats and Bot Chats. The Lisbon board's live version is an
envelope with every block kind the app draws, one it shows as text, a linked Porto board and
follow-ups; its first version is a plain list.

Mock-only: POST /api/mock/genui {"plugin": "installed" | "disabled" | "absent", "writer": bool}
switches what answers; POST /api/mock/genui/reset puts the board and the plugin back.
`--genui disabled|absent` starts that way.
"""

import copy
import json
import re
import threading
import time

B = None
C = None
LOCK = threading.RLock()
PREFIX = "/api/plugins/hermes-genui"
STATE_LIMIT = 20 * 1024

BOARD_ID = "670759fe"
GONE_ID = "0badc0de"

PORTO_ID = "4f0a7c21"

# The live Lisbon board is stored as an envelope, as Desktop's agent writes a rich one: tabs of
# blocks (stats, bars, badges, a link, a button, a calculator, a pickable table, a form, a checklist,
# actions, a folded section), a board it links to and follow-ups under it (`docs/chat.md` §3).
DAYS = [["Mon", "Alfama walk, fado at night", 310], ["Tue", "Sintra day trip", 420],
        ["Wed", "Belém and the river", 285], ["Thu", "Cascais by train", 360],
        ["Fri", "Markets, then the airport", None]]
LISBON = {
    "align": "left",
    "links": [{"id": PORTO_ID, "note": "To compare with"}],
    "follow_ups": [{"label": "Find a cheaper day in Sintra", "run": "Find a cheaper day in Sintra"},
                   {"label": "Plan a rainy day", "run": "Plan a rainy day in Lisbon"},
                   {"label": "Compare with Porto", "run": "Compare this budget with the Porto one"}],
    "blocks": [
        {"type": "heading", "text": "Lisbon trip budget"},
        {"type": "tabs", "tabs": [
            {"label": "Budget", "children": [
                {"type": "kpis", "items": [{"label": "Total", "value": 1840, "unit": "€", "previous": 1520,
                                            "invert_tone": True},
                                           {"label": "Per day", "value": 368, "unit": "€"},
                                           {"label": "Spent", "value": 42, "unit": "%"}]},
                {"type": "heading", "text": "Where the money goes"},
                {"type": "text", "text": "Sintra is the dearest day because of the palace tickets and the train."},
                {"type": "row", "children": [{"type": "stat", "label": "Stays", "value": 960, "unit": "€"},
                                             {"type": "stat", "label": "Food", "value": 410, "unit": "€"}]},
                {"type": "bar", "label": "Transport", "value": 180, "max": 250, "unit": "€"},
                {"type": "bar", "label": "Gifts", "value": None, "max": 100, "unit": "€"},
                {"type": "row", "children": [{"type": "badge", "text": "Booked", "tone": "good"},
                                             {"type": "badge", "text": "Cash only"}]},
                {"type": "divider"},
                {"type": "link", "text": "Sintra palace tickets", "url": "https://www.parquesdesintra.pt/en/"},
                {"type": "image", "url": "https://www.parquesdesintra.pt/en/", "caption": "Pena Palace from the gardens"},
                {"type": "button", "label": "Find a cheaper hotel", "ask": "Find a cheaper hotel in Alfama"},
                {"type": "calculator", "title": "What if",
                 "inputs": [{"id": "nights", "label": "Nights", "min": 2, "max": 10, "step": 1, "value": 5},
                            {"id": "per_day", "label": "Spend per day", "min": 100, "max": 600, "step": 1,
                             "value": 368, "unit": "€"}],
                 "outputs": [{"label": "Trip total", "formula": "nights * per_day", "unit": "€"},
                             {"label": "Left of 2,000 €", "formula": "2000 - nights * per_day", "unit": "€"}]},
            ]},
            {"label": "Days", "badge": 5, "children": [
                {"type": "table", "caption": "By day", "interactive": True,
                 "columns": [{"id": "day", "label": "Day"}, {"id": "plan", "label": "Plan"},
                             {"id": "cost", "label": "Cost", "kind": "currency"}],
                 "rows": [{"day": d, "plan": p, "cost": f"{c} €" if c else None} for d, p, c in DAYS]},
                {"type": "form", "title": "Sintra day", "id": "sintra-day", "submit": "Send",
                 "fields": [{"id": "who", "kind": "text", "label": "Who's coming", "required": True,
                             "value": "2 adults"},
                            {"id": "day", "kind": "select", "label": "Day", "required": True,
                             "options": ["Mon 14 Dec", "Tue 15 Dec", "Wed 16 Dec"], "value": "Tue 15 Dec"},
                            {"id": "pace", "kind": "select", "label": "Pace", "required": True,
                             "options": ["Relaxed", "Full day"], "value": "Relaxed"},
                            {"id": "notes", "kind": "textarea", "label": "Anything else",
                             "placeholder": "Skip the palace queues"}]},
            ]},
            {"label": "Before you go", "badge": 2, "children": [
                {"type": "checklist", "title": "Before you go",
                 "items": [{"text": "Book the Sintra train"}, {"text": "Reserve the fado dinner", "done": True},
                           {"text": "Buy a Viva Viagem card"}]},
            ]},
            {"label": "Notes", "children": [
                {"type": "actions", "items": [{"label": "Cut 10%", "run": "Cut the budget by 10%"},
                                              {"label": "Add a rain day", "run": "Add a rain day to the plan"},
                                              {"label": "Book it", "ask": "Book the Sintra train for Tuesday"}]},
                {"type": "simulate", "title": "Saving for the next trip", "unit": "€",
                 "t": {"name": "months", "to": 12, "step": 1, "unit": "months"},
                 "inputs": [{"name": "per_month", "label": "Each month", "min": 50, "max": 300, "value": 150,
                             "unit": "€"}],
                 "values": {"start": 200},
                 "view": {"kind": "chart", "piles": [{"name": "Saved", "formula": "start + per_month * months"}]}},
                {"type": "section", "title": "Packing", "collapsed": True, "children": [
                    {"type": "list", "items": ["Rain jacket", "Walking shoes", "Power adapter"]}]},
                {"type": "timeline", "title": "Daily spend",
                 "items": [{"label": "Mon", "value": "310 € of 368 €"},
                           {"label": "Tue", "value": "420 € of 368 €"}]},
            ]},
        ]},
    ],
}
LISBON_TEXT = ("**Lisbon trip budget**\n\nTotal: 1,840 €\nPer day: 368 €\nSpent: 42%\n\n"
               "**Where the money goes**\n\nSintra is the dearest day because of the palace tickets and the "
               "train.\n\n**By day**\n| Day | Plan | Cost |\n| --- | --- | --- |\n"
               "| Mon | Alfama walk, fado at night | 310 € |\n| Tue | Sintra day trip | 420 € |\n"
               "| Wed | Belém and the river | 285 € |\n| Thu | Cascais by train | 360 € |\n"
               "| Fri | Markets, then the airport | – |\n\n"
               "**Before you go**\n- [ ] Book the Sintra train\n- [x] Reserve the fado dinner\n"
               "- [ ] Buy a Viva Viagem card")

# Each board: its versions, oldest first, the last live. Markdown is what the plugin's text writer
# says for the blocks: a heading in bold, kpis as `Label: value unit` lines, a table under its bold
# caption, a checklist as task items, pieces apart by a blank line.
SEED = {
    BOARD_ID: [
        {"version": 1, "saved_at": "2026-12-08T09:12:40Z", "updated_at": "2026-12-08T09:12:40Z",
         "blocks": [
             {"type": "heading", "text": "Lisbon trip budget"},
             {"type": "kpis", "items": [{"label": "Total", "value": 1520, "unit": "€"}]},
         ],
         "markdown": "**Lisbon trip budget**\n\nTotal: 1,520 €"},
        {"version": 2, "saved_at": None, "updated_at": "2026-12-09T18:40:02Z",
         "blocks": LISBON},
    ],
    PORTO_ID: [
        {"version": 1, "saved_at": None, "updated_at": "2026-12-07T11:05:00Z",
         "blocks": [
             {"type": "heading", "text": "Porto trip budget"},
             {"type": "kpis", "items": [{"label": "Total", "value": 1460, "unit": "€"},
                                        {"label": "Per day", "value": 292, "unit": "€"}]},
         ],
         "markdown": "**Porto trip budget**\n\nTotal: 1,460 €\nPer day: 292 €"},
    ],
}
SEED[BOARD_ID][1]["markdown"] = LISBON_TEXT
BOARDS = {}
STATES = {}
SWITCH = {"plugin": "installed", "writer": True}
START = {"plugin": "installed"}

WORD = re.compile(r"\bdesktop board(?: (gone))?\b")


def reset_store():
    with LOCK:
        BOARDS.clear()
        BOARDS.update(copy.deepcopy(SEED))
        STATES.clear()
        SWITCH.update(plugin=START["plugin"], writer=True)


def refusal():
    """Hermes's own answer before the plugin's routes run, or None when the plugin answers."""
    if SWITCH["plugin"] == "disabled":
        return 404, {"detail": "Plugin not found"}
    if SWITCH["plugin"] == "absent":
        return 404, {"detail": "Not Found"}
    return None


def resolve(block_id, query):
    """(version entry, None) or (None, error answer), as the plugin's `_resolve_board`."""
    versions = BOARDS.get(block_id)
    if not versions:
        return None, (404, {"error": "not found"})
    live = versions[-1]
    wanted = (query.get("version") or [None])[0]
    if wanted is None:
        return live, None
    if not wanted.isdigit() or int(wanted) < 1:
        return None, (400, {"error": "version must be a number 1 or up"})
    entry = next((v for v in versions if v["version"] == int(wanted)), None)
    if entry is None:
        return None, (404, {"error": f"no version {int(wanted)} of this board"})
    return entry, None


def board(match, query, body):
    with LOCK:
        if (refused := refusal()) is not None:
            return refused
        entry, error = resolve(match.group(1), query)
        if error:
            return error
        stored = {"blocks": entry["blocks"], "version": entry["version"], "updated_at": entry["updated_at"]}
        return 200, {"blocks": copy.deepcopy(entry["blocks"]), "stored": copy.deepcopy(stored),
                     "version": entry["version"], "updated_at": entry["updated_at"]}


def markdown(match, query, body):
    with LOCK:
        if (refused := refusal()) is not None:
            return refused
        entry, error = resolve(match.group(1), query)
        if error:
            return error
        if not SWITCH["writer"]:
            return 500, {"error": "text writer unavailable"}
        return 200, {"markdown": entry["markdown"]}


def versions(match, query, body):
    with LOCK:
        if (refused := refusal()) is not None:
            return refused
        rows = BOARDS.get(match.group(1))
        if not rows:
            return 404, {"error": "not found"}
        live = rows[-1]
        listed = [{"version": live["version"], "updated_at": live["updated_at"], "saved_at": None, "current": True}]
        listed += [{"version": v["version"], "updated_at": None, "saved_at": v["saved_at"], "current": False}
                   for v in reversed(rows[:-1])]
        return 200, {"versions": listed if len(listed) > 1 else []}


def get_state(match, query, body):
    with LOCK:
        if (refused := refusal()) is not None:
            return refused
        if match.group(1) not in BOARDS:
            return 404, {"error": "not found"}
        state = STATES.get(match.group(1))
        return 200, ({"state": copy.deepcopy(state)} if state else {})


def put_state(match, query, body):
    with LOCK:
        if (refused := refusal()) is not None:
            return refused
        if match.group(1) not in BOARDS:
            return 404, {"error": "not found"}
        state = body.get("state") if isinstance(body, dict) else None
        if not isinstance(state, dict):
            return 400, {"error": "body must be {\"state\": {...}}"}
        if len(json.dumps(state).encode()) > STATE_LIMIT:
            return 413, {"error": "state too big"}
        STATES[match.group(1)] = copy.deepcopy(state)
        return 200, {"ok": True}


def switch(query, body):
    body = body if isinstance(body, dict) else {}
    with LOCK:
        if body.get("plugin") in ("installed", "disabled", "absent"):
            SWITCH["plugin"] = body["plugin"]
        if isinstance(body.get("writer"), bool):
            SWITCH["writer"] = body["writer"]
        print(f"[mock-genui] plugin {SWITCH['plugin']}, writer {'on' if SWITCH['writer'] else 'off'}", flush=True)
        return 200, {"ok": True, **SWITCH}


def reset(query, body):
    reset_store()
    return 200, {"ok": True}


# ---------------------------------------------------------------- the reply a Desktop session gets


def matches(text):
    return WORD.search(text.lower()) is not None


def reply(text):
    """What the agent says in a Hermes Desktop session: the plugin keeps the tag on its own line."""
    gone = (WORD.search(text.lower()) or [None, None])[1]
    if gone:
        return ("That board was in last month's plan. Here it is:\n\n"
                f"::blocks{{id=\"{GONE_ID}\"}}\n\nSay if you want a new one.")
    return ("I put the Lisbon budget on a board so the days and costs sit together.\n\n"
            f"::blocks{{id=\"{BOARD_ID}\"}}\n\nThe Sintra day is the most expensive. "
            "Want me to look for a cheaper train?")


def play_run(run, gateway):
    sid = run.session_id
    run.status = "running"
    gateway.add_message(sid, "user", run.text)
    session = gateway.SESSIONS.get(sid)
    if session is not None and not session.get("title"):
        session["title"] = run.text.strip().split("\n")[0][:48]
    time.sleep(0.3)
    out, _ = gateway.stream_text(run, reply(run.text), chunk=8, delay=0.015)
    gateway.add_message(sid, "assistant", out, finish_reason="stop")
    run.output = out
    if run.stop.is_set():
        run.status = "cancelled"
        run.emit("run.cancelled", completed=False, partial=True, interrupted=True)
    else:
        run.status = "completed"
        run.emit("run.completed", completed=True, partial=False, interrupted=False, output=run.output,
                 usage={"input_tokens": 640, "output_tokens": 90, "total_tokens": 730})


def play_socket(sid, text):
    stored = B["RUNTIME"][sid]["stored"]
    C.G.add_message(stored, "user", text)
    C.emit(sid, "session.info", {"running": True})
    C.emit(sid, "message.start", {})
    time.sleep(0.25)
    answer = reply(text)
    if not C.stream(sid, answer):
        return C.finish(sid, stored, answer, status="interrupted")
    return C.finish(sid, stored, answer)


def play_bot_chat(sid, text):
    stored = B["ensure_row"](sid)
    B["begin_turn"](sid, stored, text, B["add_message"])
    time.sleep(0.25)
    answer = reply(text)
    if B["stream"](sid, answer) is False:
        return B["finish"](sid, stored, answer, status="interrupted")
    return B["finish"](sid, stored, answer)


def install(backend_globals, gateway=None, chats=None, start="installed"):
    """backend.py: the routes always; the Desktop reply on the gateway's runs, socket chats and Bot
    Chats when the gateway runs alongside. Install it after the widgets plugin, so its word comes first."""
    global B, C
    B, C = backend_globals, chats
    START["plugin"] = start
    reset_store()
    patterns = B["PATTERN_ROUTES"]
    # Any id: the plugin's store answers one that isn't 8 lowercase hex as unknown, as the store does.
    for method, tail, route in (("GET", "", board), ("GET", "/markdown", markdown), ("GET", "/versions", versions),
                                ("GET", "/state", get_state), ("PUT", "/state", put_state)):
        patterns.append((method, re.compile(re.escape(PREFIX) + r"/blocks/([^/]+)" + re.escape(tail)), route))
    B["HTTP_ROUTES"][("POST", "/api/mock/genui")] = switch
    B["HTTP_ROUTES"][("POST", "/api/mock/genui/reset")] = reset
    if gateway is not None:
        original = gateway.agent_turn

        def agent_turn(run):
            if not matches(run.text):
                return original(run)
            try:
                play_run(run, gateway)
            finally:
                run.finish()

        gateway.agent_turn = agent_turn
    if chats is not None:
        original_chat = chats.run_chat_turn

        def run_chat_turn(sid, text):
            return play_socket(sid, text) if matches(text) else original_chat(sid, text)

        chats.run_chat_turn = run_chat_turn
        original_bot = B["run_turn"]

        def run_turn(sid, text):
            return play_bot_chat(sid, text) if matches(text) else original_bot(sid, text)

        B["run_turn"] = run_turn
