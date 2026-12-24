"""The session authority's own calls over the socket: `session.mutate`, `session.detach` and the fences
`session.resume` carries (docs/development.md).

Installed with `--session-authority` (Hermes 0.23.4's authority) and `--session-relay` (Hermes 1.0.0, where
every chat runs on it). There the old one-call methods are gone
(`session.branch`, `session.undo`, `session.close`, `session.workspace.move`, `session.compress` answer
-32601), and a change to a stored chat is one `session.mutate` that names its operation and carries the chat's fences
(gateway/session_controls.py@v1.0.0:1007-1028, gateway/session_mutations.py:150-160):

- the fields are `session_id`, `request_id`, `expected_revision`, `operation` and `payload`, plus an
  `expected_generation` (the socket strips `profile` first). Two layers require the generation, each
  refusing `invalid_params` without it: the socket for the policy operations (`model`, `reasoning`,
  `workspace`, `editor_mcp`, `edit_policy`; gateway/session_mutations.py@v1.0.3:176 `_POLICY`), then the
  store for `delete`, `rewind`, `reset`, `branch`, `model` and `compress`
  (persistence/authority/runtime.py@v1.0.3 `_GENERATION_REQUIRED`, enforced in
  persistence/sqlite/authority/_mutation.py:56). Other operations (`sidebar`, `import`…) may leave it out;
- a stale revision or generation is refused `revision_conflict` / `stale_generation` (4001) with the fresh
  `revision` and `execution_generation` in `error.data`, so a client retries once without a re-read;
- a running turn refuses with `session_busy`;
- the same `request_id` answers the first result again, so a retry is applied at most once;
- `compress` takes `focus`, `preview`, `partial` and `keep_last` (an int, only with `partial`, at least 1),
  stores the handoff summary and the messages it keeps (under new ids, so a chat's ids no longer ascend:
  backend.py `compact_rows`) and moves the generation on, in place: `target_session_id` is the chat itself
  (gateway/session_mutation_compress.py, persistence/sqlite/authority/_mutation_publish.py). A chat too
  short to shrink answers `status: "noop"` and `preview` answers its report; neither is a change.

`session.resume` adds `subscription_id`, `revision` and `stored_session_id` and leaves out `inflight` and
`turn_started_at` (session_controls.py:822-835): a re-attached running turn has no start time there.
`session.detach` takes exactly `session_id` and `subscription_id` (plus an optional `end_reason`) and
answers `{session_id, subscription_id, detached}` (session_controls.py:845-870).

`mock.mutate.conflict` with `{"count": n}` makes the next n mutations lose a race, to show the retry.
"""

import time
import uuid

B = G = C = P = None

FIELDS = {"session_id", "request_id", "expected_revision", "operation", "payload"}
# Operations that change how the next turn runs; the socket refuses them without the generation
# (session_mutations.py `_POLICY`).
POLICY = {"model", "reasoning", "workspace", "editor_mcp", "edit_policy"}
# Operations the store refuses without the generation (runtime.py `_GENERATION_REQUIRED`).
GENERATION_REQUIRED = {"delete", "rewind", "reset", "branch", "model", "compress"}
COMPRESS_FIELDS = {"focus": str, "preview": bool, "partial": bool, "keep_last": int}
RETIRED = ("session.branch", "session.undo", "session.close", "session.workspace.move", "session.compress")
STATE = {"revision": {}, "results": {}, "conflicts": 0, "subscriptions": {}, "log": []}


def install(backend_globals, gateway_module, chats_module, projects_module):
    global B, G, C, P
    B, G, C, P = backend_globals, gateway_module, chats_module, projects_module
    methods = B["METHODS"]
    for name in RETIRED:
        methods.pop(name, None)
        B["AUTHORITY_UNKNOWN"].add(name)
    methods["session.mutate"] = session_mutate
    methods["session.detach"] = session_detach
    methods["mock.mutate.conflict"] = mock_conflict
    methods["mock.mutate.log"] = lambda params: {"calls": list(STATE["log"])}
    original_config_set = methods.get("config.set")

    def authority_config_set(params):
        key = str((params or {}).get("key") or "")
        if key == "model":
            # Hermes 1.0 (`gateway/session_busy_controls.py`) refuses `config.set model`: use `session.mutate`.
            raise refuse("use_session_mutation_model")
        if key == "yolo" and "scope" in (params or {}) and params.get("scope") != "global":
            # `gateway/session_tui_config.py`: passing `scope: "session"` to yolo is refused with 4001.
            raise refuse("invalid_params")
        return original_config_set(params) if original_config_set else {"key": key, "value": params.get("value")}

    methods["config.set"] = authority_config_set
    original_resume = methods["session.resume"]

    def resume(params):
        # On the authority a chat's live id and stored id are one id (gateway/session_active_list.py),
        # so a client resumes by the id a resume reported. The mock keeps two, so it maps one back.
        live = B["RUNTIME"].get(params.get("session_id") or "")
        if live is not None and not live.get("dead"):
            params = {**params, "session_id": live["stored"]}
        result = original_resume(params)
        sid = result.get("session_id") or ""
        stored = result.get("session_key") or result.get("resumed") or sid
        subscription = STATE["subscriptions"].get(sid) or f"sub_{uuid.uuid4().hex[:12]}"
        STATE["subscriptions"][sid] = subscription
        result.pop("inflight", None)
        result.pop("turn_started_at", None)
        runtime = B["RUNTIME"].get(sid) or {}
        result.update({"stored_session_id": stored, "subscription_id": subscription,
                       "revision": STATE["revision"].get(stored, 0),
                       "execution_generation": runtime.get("generation", 0)})
        return result

    methods["session.resume"] = resume


def refuse(reason, **data):
    return B["RPCError"](4001, reason, {"reason": reason, **data})


def resolve(session_id):
    """The runtime and stored id a `session_id` names: the authority takes either."""
    runtime = B["RUNTIME"].get(session_id)
    if runtime is not None:
        return session_id, runtime, runtime["stored"]
    for sid, candidate in B["RUNTIME"].items():
        if candidate["stored"] == session_id and not candidate.get("dead"):
            return sid, candidate, session_id
    if session_id in G.SESSIONS or session_id in B["STORED"]:
        return None, None, session_id
    raise refuse("not_found")


def rows_of(stored):
    """The chat's stored rows, a gateway chat's or a Bot's."""
    if stored in G.MESSAGES:
        return G.MESSAGES[stored]
    session = B["STORED"].get(stored)
    return session["messages"] if session else []


def session_mutate(params):
    STATE["log"].append({key: params.get(key) for key in ("operation", "expected_revision", "expected_generation",
                                                          "request_id")})
    if set(params) - {"profile", "expected_generation"} != FIELDS or not isinstance(params.get("payload"), dict):
        raise refuse("invalid_params")
    if params["operation"] in POLICY | GENERATION_REQUIRED and params.get("expected_generation") is None:
        raise refuse("invalid_params")
    sid, runtime, stored = resolve(params.get("session_id") or "")
    key = (stored, params["request_id"])
    if key in STATE["results"]:
        return STATE["results"][key]
    revision = STATE["revision"].get(stored, 0)
    generation = (runtime or {}).get("generation", 0)
    if STATE["conflicts"] > 0:
        STATE["conflicts"] -= 1
        STATE["revision"][stored] = revision = revision + 1
        raise refuse("revision_conflict", revision=revision, execution_generation=generation)
    if params["expected_revision"] != revision:
        raise refuse("revision_conflict", revision=revision, execution_generation=generation)
    if params.get("expected_generation") is not None and params["expected_generation"] != generation:
        raise refuse("stale_generation", revision=revision, execution_generation=generation)
    if runtime is not None and runtime.get("running"):
        raise refuse("session_busy")
    operation, payload = params["operation"], params["payload"]
    if operation == "branch":
        result = branch(stored, payload)
    elif operation == "rewind":
        result = rewind(stored, payload)
        if runtime is not None:
            runtime["generation"] = generation + 1
    elif operation == "workspace":
        result = workspace(stored, payload, generation)
    elif operation == "model":
        result = mutate_model(sid, stored, payload, revision)
        if result.get("status") == "confirmation_required":
            return result
    elif operation == "compress":
        result = compress(sid, stored, payload, revision, generation)
        if result.get("status") in {"noop", "preview"}:
            # Read-only reports: no receipt and no new revision (session_mutations.py `prepared`).
            return result
        if runtime is not None:
            runtime["generation"] = generation + 1
    else:
        raise refuse("invalid_params", field="operation")
    STATE["revision"][stored] = revision + 1
    STATE["results"][key] = result
    return result


def branch(stored, payload):
    through = payload.get("through_message_id")
    rows = [dict(row) for row in rows_of(stored) if row.get("display_kind") != "hidden"]
    if through is not None:
        if not any(row.get("id") == through for row in rows):
            raise refuse("invalid_params", field="through_message_id")
        rows = [row for row in rows if (row.get("id") or 0) <= through]
    if not rows:
        raise refuse("invalid_params", field="through_message_id", detail="nothing to branch")
    title = (G.SESSIONS.get(stored) or B["STORED"].get(stored) or {}).get("title") or "branch"
    child = f"{time.strftime('%Y%m%d_%H%M%S')}_{uuid.uuid4().hex[:6]}"
    now = time.time()
    with G.LOCK:
        G.session_row(child, payload.get("title") or f"{title} #2", "hermes_app", now, now, "")
    for row in rows:
        G.add_message(child, row["role"], row.get("content") or "")
    return {"branched_session_id": child, "copied_messages": len(rows)}


def rewind(stored, payload):
    target = payload.get("target_message_id")
    with G.LOCK:
        rows = rows_of(stored)
        index = next((i for i, row in enumerate(rows) if row.get("id") == target and row["role"] == "user"), None)
        if index is None:
            raise refuse("invalid_params", field="target_message_id",
                         detail="target user message is no longer in session history")
        taken = rows[index]
        count = len(rows) - index
        del rows[index:]
        session = G.SESSIONS.get(stored)
        if session:
            session["message_count"] = len(rows)
    return {"rewound_count": count, "target_message": {"id": taken["id"], "role": "user",
                                                        "content": taken.get("content")},
            "new_head_id": rows[-1]["id"] if rows and "id" in rows[-1] else None, "replacement_message_id": None}


def workspace(stored, payload, generation):
    try:
        moved = P.session_workspace_move({"session_key": stored, "cwd": payload.get("cwd") or ""})
    except B["RPCError"] as error:
        raise refuse("invalid_params", field="cwd", detail=str(error)) from None
    return {"cwd": moved["cwd"], "branch": moved.get("branch") or None,
            "git_repo_root": moved.get("git_repo_root") or None, "execution_generation": generation}


def mutate_model(sid, stored, payload, revision):
    model = str(payload.get("model") or "").strip()
    provider = str(payload.get("provider") or "").strip()
    if not model:
        raise refuse("invalid_params", field="payload.model")
    if model.lower() == "reset":
        if sid:
            C.reset_model(sid)
        return {"session_id": stored, "operation": "model", "status": "ok", "revision": revision + 1}
    if any(word in model.lower() for word in ("opus", "expensive")):
        token = f"confirm:{stored}:{revision}:{model}:{provider}"
        if payload.get("confirm") != token:
            message = f"{model} costs about 5x more per token than your current model."
            return {"session_id": stored, "operation": "model", "status": "confirmation_required",
                    "confirm_required": True, "confirm": token, "target_model": model,
                    "target_provider": provider, "confirm_message": message}
    if sid:
        C.switch_model(sid, f"{model} --provider {provider}" if provider else model)
    return {"session_id": stored, "operation": "model", "model": model, "provider": provider,
            "revision": revision + 1}


def compress(sid, stored, payload, revision, generation):
    if (set(payload) - COMPRESS_FIELDS.keys()
            or any(type(value) is not COMPRESS_FIELDS[key] for key, value in payload.items())
            or ("keep_last" in payload and not (payload.get("partial") is True and payload["keep_last"] >= 1))):
        raise refuse("invalid_params", field="payload")
    count = len([row for row in rows_of(stored) if row.get("role") in {"user", "assistant", "tool"}])
    after = max(2, count // 3)
    if payload.get("preview"):
        return {"session_id": stored, "operation": "compress", "status": "preview", "message_count": count,
                "head_count": count, "tail_count": 0,
                "lines": [f"Compression preview: {count} messages", f"Would compress to about {after} messages"]}
    if after >= count:
        return {"session_id": stored, "operation": "compress", "status": "noop",
                "summary": summary(f"No changes from compression: {count} messages", "~4,410 → ~4,410")}
    if sid:
        B["emit"](sid, "status.update", {"kind": "compressing", "text": "Compacting context…"})
    time.sleep(1.2)
    # As the legacy call: the handoff summary is stored now, and the compaction moves the heartbeat.
    if stored in B["STORED"]:
        with B["LOCK"]:
            B["compact_rows"](rows_of(stored), lambda: B["add_message"](stored, "user", B["COMPACTION_SUMMARY"]))
    elif stored in G.MESSAGES:
        with G.LOCK:
            B["compact_rows"](rows_of(stored), lambda: G.add_message(stored, "user", B["COMPACTION_SUMMARY"]))
    if sid:
        B["emit"](sid, "status.update", {"kind": "ready", "text": ""})
    return {"session_id": stored, "revision": revision + 1, "execution_generation": generation + 1,
            "operation": "compress", "target_session_id": stored, "previous_target_session_id": stored,
            "message_count": after,
            "summary": summary(f"Compressed: {count} → {after} messages", "~18,240 → ~4,410")}


def summary(headline, tokens):
    """agent/manual_compression_feedback.py `summarize_manual_compression`'s shape."""
    return {"noop": headline.startswith("No changes"), "aborted": False, "blocked_by_data_policy": False,
            "refused_would_grow": False, "fallback_used": False, "headline": headline,
            "token_line": f"Approx request size: {tokens} tokens", "note": None}


def session_detach(params):
    if set(params) - {"profile", "end_reason"} != {"session_id", "subscription_id"}:
        raise refuse("invalid_params")
    sid, subscription = params["session_id"], params["subscription_id"]
    if not isinstance(sid, str) or not sid or not isinstance(subscription, str) or not subscription:
        raise refuse("invalid_params")
    detached = STATE["subscriptions"].get(sid) == subscription
    if detached:
        STATE["subscriptions"].pop(sid, None)
    return {"session_id": sid, "subscription_id": subscription, "detached": detached}


def mock_conflict(params):
    STATE["conflicts"] = int(params.get("count", 1))
    return {"ok": True, "conflicts": STATE["conflicts"]}
