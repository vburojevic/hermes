"""Skills on the backend (`docs/bots-groups-skills.md` §3), shaped like Hermes Agent's
`hermes_cli/web_routers/skills.py`:

  - GET /api/skills?profile= → a bare list, sorted by category then name, of every installed skill,
    the ones that are off included: {name, description, category, locked, enabled, usage, provenance}.
  - PUT /api/skills/toggle?profile= {name, enabled, profile?} → {ok, name, enabled}. Like Hermes it
    only edits the profile's disabled list, so an unknown name answers ok too; a body without a
    string name or a boolean enabled answers FastAPI's 422.

Each profile keeps its own disabled list, seeded like `screens/iphone/skills.elyx` (blogwatcher and
excalidraw off). With the gateway alongside, its `/v1/skills` lists the default profile's skills
that are on, as Hermes's gateway does; `/api/skills` lists every skill with its `enabled` flag.

`--skills-empty` (backend.py) starts with no skills installed: `/api/skills` answers `[]` for every
profile and the gateway's `/v1/skills` `{"object": "list", "data": []}`, so the app shows its empty
state.

Mock-only: POST /api/mock/skills/reset puts the seeded skills back (and lets toggles save again);
POST /api/mock/skills/toggle-fails {"on": true} makes each toggle answer 500, as Hermes does when it
can't write the profile's config, so the app's switch goes back. POST /api/mock/skills/empty
{"on": true} empties both lists while the mock runs, and {"on": false} brings the skills back.
"""

import threading

B = None
G = None
LOCK = threading.RLock()

LIBRARY = [
    # (name, description, category, provenance, locked, usage)
    ("github-pr-workflow", "Open, review and land pull requests with the gh CLI.", "development", "bundled", False, 14),
    ("test-driven-development", "Write the failing test first, then the fix.", "development", "hub", False, 6),
    ("xcode-build-fix", "Read an Xcode build log and fix the errors.", "development", "agent", False, 3),
    ("arxiv", "Search and summarize arXiv papers.", "research", "bundled", False, 9),
    ("blogwatcher", "Follow blogs and newsletters.", "research", "hub", False, 0),
    ("deep-research", "Many sources, one cited report.", "research", "bundled", True, 11),
    ("synology", "Manage a Synology NAS over SSH.", "home-lab", "external", False, 5),
    ("excalidraw", "Sketch diagrams as Excalidraw files.", "home-lab", "hub", False, 1),
    ("home-assistant", "Lights, sensors and scenes.", "home-lab", "agent", False, 7),
]
SEEDED_OFF = ("blogwatcher", "excalidraw")
DISABLED = {}  # profile -> set of names that are off
TOGGLE_FAILS = {"on": False}
EMPTY = {"on": False}  # --skills-empty: no skills installed, in any profile


def profile_of(query, body=None):
    name = ((body or {}).get("profile") or (query.get("profile") or [""])[0] or "default").strip()
    return name or "default"


def disabled(profile):
    with LOCK:
        return DISABLED.setdefault(profile, set(SEEDED_OFF))


def listing(profile):
    if EMPTY["on"]:
        return []
    off = disabled(profile)
    rows = [{"name": name, "description": description, "category": category, "locked": locked,
             "enabled": name not in off, "usage": usage, "provenance": provenance}
            for name, description, category, provenance, locked, usage in LIBRARY]
    return sorted(rows, key=lambda row: (row["category"] or "", row["name"]))


def list_skills(query, body):
    return 200, listing(profile_of(query))


def toggle(query, body):
    body = body if isinstance(body, dict) else {}
    problems = []
    if not isinstance(body.get("name"), str):
        problems.append({"type": "string_type", "loc": ["body", "name"], "msg": "Input should be a valid string"})
    if not isinstance(body.get("enabled"), bool):
        problems.append({"type": "bool_type", "loc": ["body", "enabled"], "msg": "Input should be a valid boolean"})
    if problems:
        return 422, {"detail": problems}
    if TOGGLE_FAILS["on"]:
        return 500, {"detail": "Internal Server Error"}
    profile = profile_of(query, body)
    name, enabled = body["name"], body["enabled"]
    with LOCK:
        off = disabled(profile)
        if enabled:
            off.discard(name)
        else:
            off.add(name)
    print(f"[backend] skill {name} {'on' if enabled else 'off'} ({profile})", flush=True)
    return 200, {"ok": True, "name": name, "enabled": enabled}


def reset(query, body):
    with LOCK:
        DISABLED.clear()
        TOGGLE_FAILS["on"] = False
        EMPTY["on"] = False
    return 200, {"ok": True}


def toggle_fails(query, body):
    TOGGLE_FAILS["on"] = bool((body or {}).get("on", True))
    return 200, {"ok": True, "on": TOGGLE_FAILS["on"]}


def empty(query, body):
    EMPTY["on"] = bool((body or {}).get("on", True))
    return 200, {"ok": True, "on": EMPTY["on"]}


def gateway_skills():
    """The gateway's `/v1/skills`: the default profile's skills that are on, without the backend's fields."""
    return [{"name": row["name"], "description": row["description"], "category": row["category"]}
            for row in listing("default") if row["enabled"]]


def install(backend_globals, gateway_module=None):
    global B, G
    B, G = backend_globals, gateway_module
    routes = B["HTTP_ROUTES"]
    routes[("GET", "/api/skills")] = list_skills
    routes[("PUT", "/api/skills/toggle")] = toggle
    routes[("POST", "/api/mock/skills/reset")] = reset
    routes[("POST", "/api/mock/skills/toggle-fails")] = toggle_fails
    routes[("POST", "/api/mock/skills/empty")] = empty
    if G is not None:
        G.SKILLS_SOURCE[:] = [gateway_skills]
