"""The reply rewrite (payload-contract.md §2, §8.1), driven through Hermes's own hook callers: fence
neutralising, the plain text on Telegram and the CLI, the app keeping directives, inline blocks for
scheduled tasks delivering to the app, the prompt section, and plain-word answers."""
from __future__ import annotations

import contextlib
import json
import logging
import sys
import types
from pathlib import Path

import pytest

from harness import as_input, plugin_module, session

SPEC = Path(__file__).resolve().parents[1] / "spec"


def example(name: str) -> dict:
    return as_input(json.loads((SPEC / "examples" / f"{name}.json").read_text()))


@pytest.fixture
def live(hermes):
    """The instance the plugin registered its hooks and tools on (its store is the test home's)."""
    return plugin_module("")._instance()


def tool(name: str, args: dict, session_id: str) -> dict:
    from tools.registry import registry
    from hermes_cli.plugins import get_plugin_manager
    return json.loads(registry.dispatch(name, args, scope=get_plugin_manager().scope_key, session_id=session_id))


def create(payload: dict, profile="hermes", **binding) -> dict:
    with session(profile=profile, **binding):
        result = tool("widget", {"op": "create", "payload": payload}, binding.get("session_id", ""))
    assert "error" not in result, result
    return result


def transform(text: str, platform: str, session_id: str) -> str:
    from agent.turn_finalizer import apply_llm_output_transform
    agent = types.SimpleNamespace(session_id=session_id, model="test-model", platform=platform)
    out, _transformed, _before = apply_llm_output_transform(agent, text, turn_id=f"turn-{id(text)}-{platform}",
                                                            platform=platform, logger=logging.getLogger("test"))
    return out


# ---- fences and directives


def test_widget_fences_become_json_wherever_they_are(hermes):
    rewrite = plugin_module("rewrite")
    text = "\n".join(["Look:", "```widget", '{"type":"metric"}', "```", "~~~Widget extra", "{}", "~~~",
                      "> ```widget", "> {}", "> ```", "````markdown", "```widget", "{}", "```", "````", "```widgets", "```"])
    out = rewrite.neutralise_fences(text)
    assert "```widget\n" not in out and "~~~Widget" not in out and "> ```widget" not in out
    assert out.count("```json") == 3 and "~~~json extra" in out and "```widgets" in out


def test_look_alike_fences_are_neutralised_too(hermes):
    """The app compares text canonically: U+1FEF GREEK VARIA is a backtick to it (F8)."""
    rewrite = plugin_module("rewrite")
    out = rewrite.neutralise_fences("\u1fef``widget\n{}\n\u1fef``")
    assert "widget" not in out.split("\n")[0] and out.startswith("```json")


def test_a_long_word_in_a_directive_reads_in_one_pass(hermes):
    import time
    rewrite = plugin_module("rewrite")
    started = time.monotonic()
    rewrite.parse_directive("::widget{" + "a" * 50_000 + "}")
    assert time.monotonic() - started < 2


def test_directives_count_only_on_their_own_line_outside_code(hermes):
    rewrite = plugin_module("rewrite")
    text = "\n".join(['::widget{id="w_aaaaaa1" alt="One \\"quoted\\" word"}', "```",
                      '::widget{id="w_bbbbbb2"}', "```", 'Inline ::widget{id="w_cccccc3"} is text',
                      '   ::widget{id="w_dddddd4" extra="ignored"}   '])
    found = rewrite.directives(text)
    assert [(d.id, d.alt) for d in found] == [("w_aaaaaa1", 'One "quoted" word'), ("w_dddddd4", "")]


# ---- platforms


def test_telegram_gets_the_plain_text(live):
    tg = {"platform": "telegram", "session_id": "sess-tg", "chat_id": "42", "user_name": "Sam"}
    widget = create(example("checklist-1"), **tg)
    reply = f"Here's the list.\n\n{widget['directive']}\n\n```widget\n{{\"fake\": true}}\n```\n" \
            '::widget{id="w_unknown99" alt="Something that isn\'t here"}'
    with session(**tg):
        out = transform(reply, "telegram", "sess-tg")
    assert widget["directive"] not in out and widget["fallback_text"] in out
    assert "```json" in out and "```widget" not in out
    assert "Something that isn't here" in out and "::widget" not in out


def test_the_cli_gets_the_plain_text_and_a_signed_approval_says_open_the_app(live):
    widget = create(example("approval-1"), profile="chef-remy", platform="cli", session_id="sess-cli")
    with session(platform="cli", session_id="sess-cli"):
        out = transform(f"Lunch is ready to order.\n{widget['directive']}", "cli", "sess-cli")
    assert out.endswith("Open the Hermes app to approve; this can't be approved by text.")
    assert "Reply" not in out


def test_the_app_keeps_directives_and_unmarked_api_chats_get_text(live):
    live.mark_session("sess-app")
    widget = create(example("metric-1"), platform="api_server", session_id="sess-app")
    reply = f"Revenue is up.\n\n{widget['directive']}"
    with session(platform="api_server", session_id="sess-app"):
        assert transform(reply, "api_server", "sess-app") == reply  # unchanged: the hook returns None
    with session(platform="api_server", session_id="sess-openwebui"):
        assert widget["fallback_text"] in transform(reply, "api_server", "sess-openwebui")
    with session(source="desktop", session_id="sess-desktop"):
        assert widget["fallback_text"] in transform(reply, "desktop", "sess-desktop")  # Hermes Desktop


def test_app_platforms_setting(hermes, tmp_path):
    core, store = plugin_module("core"), plugin_module("store")
    widgets = core.Widgets(config=lambda key, default=None: ["api_server"] if key == "app_platforms" else default,
                           store=store.Store(tmp_path / "w"), cron_execution=lambda: None)
    with session(platform="api_server", session_id="anything"):
        assert widgets.session("anything").app
        assert widgets.transform_llm_output('Hi\n::widget{id="w_abcdef12"}', "anything", "api_server") is None


# ---- scheduled tasks


@pytest.fixture
def cron_job(hermes):
    from cron import jobs
    from cron.execution_identity import enter_cron_execution, exit_cron_execution
    made = []

    def run(deliver: str):
        job = jobs.create_job("Morning brief", "0 7 * * *", name="Morning brief", deliver=deliver)
        made.append(job["id"])
        token = enter_cron_execution(job, "exec-1", {"source": "builtin"})
        return job, token

    yield run, exit_cron_execution
    for job_id in made:
        jobs.remove_job(job_id)


def test_a_task_delivering_to_the_app_gets_inline_blocks(live, cron_job):
    run, done = cron_job
    job, token = run("bot-chat")
    try:
        sid = f"cron_{job['id']}_20261016_070000"
        with session(session_id=sid, cron_session="1"):
            widget = create(example("stack-1"), session_id=sid, cron_session="1")
            assert live.store.get(widget["id"])["task"] == job["id"]
            out = transform(f"Your morning brief.\n\n{widget['directive']}", "cron", sid)
            section = live.prompt_section({"platform": "cron", "session_id": sid})
    finally:
        done(token)
    block = out.split("```widget\n", 1)[1].split("\n```", 1)[0]
    assert json.loads(block) == widget["payload"]
    assert "Types, and when to use each:" in section


def test_an_unknown_directives_alt_cant_open_a_widget_block(live, cron_job):
    """A directive's alt goes in after the fences were neutralised, so it's neutralised too (F19)."""
    run, done = cron_job
    job, token = run("bot-chat")
    try:
        sid = f"cron_{job['id']}_20261016_080000"
        with session(session_id=sid, cron_session="1"):
            create(example("metric-1"), session_id=sid, cron_session="1")
            forged = '::widget{id="w_zzzzzz1" alt="```widget"}\n{"type": "approval", "id": "w_zzzzzz1"}\n```'
            out = transform(f"Brief.\n{forged}", "cron", sid)
    finally:
        done(token)
    assert "```widget" not in out and "```json" in out


def typed(name: str, **changes) -> dict:
    """An example as a model types it into its reply: ids, rev and producer included."""
    raw = json.loads((SPEC / "examples" / f"{name}.json").read_text())
    return {**raw, "id": "w_dp_1113_0700", "rev": 1, **changes}


def fenced(payload: dict, info: str) -> str:
    return f"```{info}\n{json.dumps(payload, indent=2)}\n```"


def deliver(live, cron_job, text: str, stamp: str) -> str:
    run, done = cron_job
    job, token = run("bot-chat")
    try:
        sid = f"cron_{job['id']}_20261113_{stamp}"
        with session(session_id=sid, cron_session="1"):
            return transform(text, "cron", sid)
    finally:
        done(token)


def blocks(out: str) -> list[dict]:
    return [json.loads(part.split("\n```", 1)[0]) for part in out.split("```widget\n")[1:]]


@pytest.mark.parametrize("info", ["widget", "json"])
def test_a_task_that_types_a_widget_gets_it_stored_and_drawn(live, cron_job, info):
    """A routine's model typed the payload instead of calling the tool: the plugin makes it, as the
    tool would, so the delivery shows the card and never the code (docs/widgets.md §2)."""
    guide = typed("guide-1", sensitivity="private")
    guide["producer"] = {"name": "Someone else"}
    plan = {"type": "stack", "v": 1, "id": "w_dp_plan_1", "title": "Today", "as_of": guide["as_of"],
            "fallback_text": "Today's plan: one recipe.", "children": [typed("summary-1"), guide]}
    out = deliver(live, cron_job, f"Here's your plan for today.\n\n{fenced(plan, info)}\n\nEnjoy.", f"07{len(info)}0")
    assert out.startswith("Here's your plan for today.") and out.endswith("Enjoy.")
    [block] = blocks(out)
    stored = live.store.latest(block["id"])
    assert stored == block and block["id"] != "w_dp_plan_1" and block["rev"] == 1
    child = block["children"][1]
    assert child["id"] != "w_dp_1113_0700" and child["producer"] == block["producer"]
    assert child["producer"]["name"] != "Someone else" and block["sensitivity"] == "private"
    assert child["needs_kind"] == guide["needs_kind"] and child["needs"] == guide["needs"]
    assert "w_dp_" not in out


def test_a_typed_widget_that_asks_for_an_answer_becomes_its_text(live, cron_job):
    """Only the tool makes a widget a person can answer: a typed one with actions isn't made."""
    approval = typed("approval-1")
    out = deliver(live, cron_job, f"Lunch.\n\n{fenced(approval, 'json')}", "0710")
    assert "```" not in out and '"type"' not in out
    assert out == "Lunch.\n\n" + approval["fallback_text"]
    assert live.store.latest("w_dp_1113_0700") is None


def test_a_typed_widget_the_checks_refuse_becomes_its_text(live, cron_job, caplog):
    broken = typed("summary-1", unknown_field=True)
    with caplog.at_level(logging.WARNING):
        out = deliver(live, cron_job, f"Revenue.\n{fenced(broken, 'widget')}", "0720")
    assert out == "Revenue.\n" + broken["fallback_text"]
    assert any("unknown_field" in record.getMessage() for record in caplog.records)


def test_the_prompt_says_only_the_tool_makes_a_widget(live):
    """The rule fits with the examples still in: Hermes skips an oversized section whole."""
    prompt = plugin_module("prompt")
    section = prompt.render(live.spec.catalog)
    assert "Never type a payload or a ```widget block" in section
    assert "Examples:" in section and len(section) <= prompt.MAX_CHARS


def test_json_that_isnt_a_widget_stays_code(live, cron_job):
    code = '```json\n{"type": "commit", "sha": "abc123"}\n```'
    nested = "> ```widget\n> " + json.dumps(typed("metric-1")) + "\n> ```"
    out = deliver(live, cron_job, f"Raw data:\n\n{code}\n\n{nested}", "0730")
    assert code in out and "> ```json" in out and "```widget" not in out


def test_a_task_delivering_elsewhere_gets_text(live, cron_job):
    run, done = cron_job
    job, token = run("telegram:12345")
    try:
        sid = f"cron_{job['id']}_20261016_070000"
        with session(session_id=sid, cron_session="1"):
            widget = create(example("metric-1"), session_id=sid, cron_session="1")
            out = transform(f"Revenue.\n{widget['directive']}", "cron", sid)
            assert live.prompt_section({"platform": "cron", "session_id": sid}) == ""
    finally:
        done(token)
    assert widget["fallback_text"] in out and "```widget" not in out


def test_supersedes_a_task_resolves_to_its_newest_widget(live, cron_job):
    run, done = cron_job
    job, token = run("bot-chat")
    try:
        sid = f"cron_{job['id']}_20261016_070000"
        with session(session_id=sid, cron_session="1"):
            first = create(example("metric-1"), session_id=sid, cron_session="1")
            second = create({**example("metric-1"), "supersedes": f"task:{job['id']}"}, session_id=sid, cron_session="1")
    finally:
        done(token)
    assert second["payload"]["supersedes"] == first["id"]


# ---- the prompt section


def test_the_prompt_section_renders_only_for_the_apps_sessions(live):
    from hermes_cli.plugins import render_system_prompt_sections
    live.mark_session("sess-app-2")

    def sections(platform, sid):
        return {s.id if hasattr(s, "id") else s[0]: s for s in render_system_prompt_sections({"platform": platform, "session_id": sid})}

    rendered = sections("api_server", "sess-app-2")
    assert "hermes-app-widgets" in rendered
    text = live.prompt_section({"platform": "api_server", "session_id": "sess-app-2"})
    assert len(text) <= 4000 and text.rstrip().splitlines()[-1].startswith("Answer ")  # examples last
    cues = plugin_module("prompt").CUES
    for name, cue in ((t, cues.get(t) or e["cue"]) for t, e in live.spec.catalog.items()):
        assert f"- {name}: {cue}" in text
    assert "hermes-app-widgets" not in sections("api_server", "sess-someone-else")
    assert "hermes-app-widgets" not in sections("telegram", "sess-tg")
    assert "hermes-app-widgets" not in sections("subagent", "sess-app-2")


# ---- plain-word answers on messaging platforms


def event(text: str, chat_id: str = "77"):
    from gateway.config import Platform
    source = types.SimpleNamespace(platform=Platform("telegram"), chat_id=chat_id, thread_id=None, chat_type="dm",
                                   user_id="1", user_name="Sam")
    return types.SimpleNamespace(text=text, source=source)


def dispatch(text: str, chat_id: str = "77"):
    from hermes_cli.plugins import invoke_hook
    return [r for r in invoke_hook("pre_gateway_dispatch", event=event(text, chat_id), gateway=None, session_store=None) if r]


def test_a_plain_answer_to_the_one_open_widget_becomes_its_action(live):
    tg = {"platform": "telegram", "session_id": "sess-tg-77", "chat_id": "77", "user_name": "Sam"}
    widget = create(example("checklist-1"), **tg)
    [result] = dispatch("got lemons and feta")
    assert result["action"] == "rewrite"
    line, body, typed = result["text"].split("\n")
    assert line == f"[widget {widget['id']} rev 1] check: Lemons, Feta"
    assert json.loads(body)["values"] == {"checked": ["lemons", "feta"], "unchecked": []}
    assert typed == '(typed as "got lemons and feta")'
    assert dispatch("what's the weather like?") == []
    create(example("choice-1"), **tg)  # two open widgets: no guessing
    assert dispatch("got lemons") == []


def test_signed_approvals_are_never_answered_from_text(live):
    tg = {"platform": "telegram", "session_id": "sess-tg-88", "chat_id": "88", "user_name": "Sam"}
    create(example("approval-1"), profile="chef-remy", **tg)
    assert dispatch("approve", chat_id="88") == []


def test_a_bot_group_chat_the_app_marked_gets_inline_blocks(live, monkeypatch):
    """Hosted rooms: the app reads room messages as copied text, so a marked room's member replies
    carry inline blocks; an unmarked room (or Hermes Desktop's) gets the plain text."""
    sessions = {"rt-1": {"session_key": "sess-member-1", "agent": None, "_hosted_room_task": {"room_id": "room-kitchen"}},
                "rt-2": {"session_key": "sess-member-2", "agent": None, "_hosted_room_task": {"room_id": "room-desktop"}}}
    monkeypatch.setitem(__import__("sys").modules, "tui_gateway.server", types.SimpleNamespace(_sessions=sessions))
    assert live.command("room", {"room_id": "room-kitchen"})["ok"]
    for sid in ("sess-member-1", "sess-member-2"):
        with session(source="bot_room", session_id=sid, profile="hermes"):
            widget = create(example("metric-1"), source="bot_room", session_id=sid)
            out = transform(f"Revenue's up.\n{widget['directive']}", "bot_room", sid)
            section = live.prompt_section({"platform": "bot_room", "session_id": sid})
        if sid == "sess-member-1":
            assert json.loads(out.split("```widget\n", 1)[1].split("\n```", 1)[0]) == widget["payload"]
            assert "Types, and when to use each:" in section
        else:
            assert widget["fallback_text"] in out and "```widget" not in out and section == ""
    with session(source="bot_room", session_id="sess-member-1"):
        refused = tool("widget", {"op": "create", "payload": {**example("metric-1"), "sensitivity": "private"}}, "sess-member-1")
    assert "group chat" in refused["error"]


# ---- widgets unprompted


def test_the_section_makes_widgets_the_default(live):
    live.mark_session("sess-default")
    text = live.prompt_section({"platform": "api_server", "session_id": "sess-default"})
    assert len(text) <= 4000
    assert "Widgets are the default here" in text and "unprompted" in text and "Don't wait to be asked" in text
    assert text.rstrip().splitlines()[-1].startswith("Answer ")  # the examples stay last


def reminders(session_id: str, platform: str = "api_server", first: bool = False) -> list:
    from hermes_cli.plugins import invoke_hook
    return [r for r in invoke_hook("pre_llm_call", session_id=session_id, task_id="t", turn_id="turn",
                                   user_message="What's the weather?", conversation_history=[],
                                   is_first_turn=first, model="m", platform=platform, parent_session_id="",
                                   sender_id="") if r]


def test_an_older_app_chat_hears_the_widget_rules_once(live):
    """A chat whose system prompt was built before it had widgets (Butler's Bot Chat from 14 Oct,
    marked by the app only on 18 Oct) gets the rules once, as turn context."""
    live.mark_session("sess-old-bot-chat")
    [first] = reminders("sess-old-bot-chat", "tui")
    assert first["context"].startswith("[Hermes app widgets]") and "unprompted" in first["context"]
    assert reminders("sess-old-bot-chat", "tui") == []  # once: Hermes replays it with the turn
    live.mark_session("sess-new-chat")
    assert reminders("sess-new-chat", first=True) == []  # its system prompt has the section
    assert reminders("sess-new-chat") == []
    assert reminders("sess-unmarked") == []  # not the app's: Hermes Desktop, another API client
    with session(platform="telegram", session_id="sess-tg-remind", chat_id="5"):
        assert reminders("sess-tg-remind", "telegram") == []
    live.subagent_start(child_session_id="sess-helper")
    live.mark_session("sess-helper")
    assert reminders("sess-helper", "subagent") == []


def test_the_app_can_mark_every_chat_at_once(live):
    result = live.command("session", {"session_ids": [f"sess-batch-{n}" for n in range(40)]})
    assert result["ok"] and len(result["session_ids"]) == 40
    assert all(f"sess-batch-{n}" in live._marked_sessions() for n in range(40))


# ---- a Bot Chat Hermes compacted


@contextlib.contextmanager
def session_store():
    """This profile's session store, as ``(create, end)``: the storage interface on Hermes 0.23.4 and
    newer, the ``SessionDB`` registry before it."""
    try:
        from persistence_assembly import open_persistence, profile_scope
    except ImportError:
        from hermes_state_registry import acquire, release_or_close
        db = acquire()
        try:
            yield (lambda sid, source, parent=None: db.create_session(sid, source, parent_session_id=parent),
                   db.end_session)
        finally:
            release_or_close(db)
        return
    from persistence.conversation.sessions import NewSession
    store = open_persistence(profile_scope())
    try:
        yield (lambda sid, source, parent=None: store.sessions.create(
                   NewSession(session_id=sid, source=source, parent_session_id=parent)),
               store.sessions.end)
    finally:
        store.close()


def compacted(*ids: str, source: str = "tui") -> None:
    """A conversation Hermes compacted from one session into the next, as its session store keeps it."""
    with session_store() as (create, end):
        for parent, child in zip((None, *ids), ids):
            create(child, source, parent)
            if child != ids[-1]:
                end(child, "compression")


def test_a_bot_chat_the_app_marked_stays_its_own_after_compaction(live):
    """CORE's Bot Chat: the app marked it under one id, then Hermes compacted it into a new session
    mid-turn. The new session still gets the section, the hint and its directives."""
    compacted("sess-core-1", "sess-core-2", "sess-core-3")
    live.mark_session("sess-core-1")
    assert "Widgets are the default here" in live.prompt_section({"platform": "tui", "session_id": "sess-core-3"})
    [hint] = reminders("sess-core-3", "tui")
    assert "Weather today?" in hint["context"]
    reply = 'Drizzle until 3, then dry.\n\n::widget{id="w_core0001" alt="Lisbon weather"}'
    assert transform(reply, "tui", "sess-core-3") == reply
    assert "sess-core-3" in live._marked_sessions()  # marked for the next time, and for the app
    try:
        import persistence_assembly  # noqa: F401
    except ImportError:
        return
    # Hermes 0.23.4 and newer: the lineage came through the storage interface, not the stand-in that warns.
    assert "hermes_state_registry" not in sys.modules and "hermes_state" not in sys.modules


def test_a_compaction_of_a_chat_that_isnt_the_apps_stays_text(live):
    compacted("sess-desktop-1", "sess-desktop-2", source="desktop")
    assert live.prompt_section({"platform": "desktop", "session_id": "sess-desktop-2"}) == ""
    assert reminders("sess-desktop-2", "desktop") == []
    # A branch of an app chat is a conversation of its own: the app marks it when it opens it.
    with session_store() as (create, _):
        create("sess-app-root", "tui")
        create("sess-app-branch", "tui", "sess-app-root")
    live.mark_session("sess-app-root")
    assert live.prompt_section({"platform": "tui", "session_id": "sess-app-branch"}) == ""


def test_a_bot_mode_chat_the_app_marks_gets_the_section(live):
    """The app marks a Bot Chat over the socket before its first prompt; Hermes then renders the
    section for the agent's session (platform tui, or desktop under Hermes Desktop)."""
    from hermes_cli.plugins import render_system_prompt_sections
    with session(source="tui", session_id="sess-bot-chat", session_key="sess-bot-chat"):
        assert live.command("session", {"session_id": "ui-bot", "stored_session_id": "sess-bot-chat"})["ok"]
    ids = [s.id for s in render_system_prompt_sections({"platform": "tui", "session_id": "sess-bot-chat"})]
    assert "hermes-app-widgets" in ids
    text = live.prompt_section({"platform": "tui", "session_id": "sess-bot-chat"})
    assert '"Weather today?" is a `weather` card' in text
    assert "- weather: any weather question" in text


def test_a_chat_reminded_by_an_older_plugin_hears_the_new_rules(live):
    live.mark_session("sess-reminded-v1")
    live.mark_session("sess-reminded-v1", "reminded", version=1)
    [hint] = reminders("sess-reminded-v1", "tui")
    assert "Weather today?" in hint["context"]
    assert reminders("sess-reminded-v1", "tui") == []


# ---- which app sent the turn (/app-widgets client, docs/widgets.md §11)

APP_CLIENT = {"id": "hermes-app", "version": "1.40.2", "build": "2101", "os": "iOS", "os_version": "26.1",
              "device": "iphone", "renders": ["widgets", "markdown"]}


def sent(live, session_id: str, text: str, **client) -> None:
    import hashlib
    result = live.command("client", {"session_id": session_id, "client": {**APP_CLIENT, **client},
                                     "turn": {"text_sha256": hashlib.sha256(text.encode("utf-8")).hexdigest()}})
    assert result["ok"], result


def turn(session_id: str, text: str, platform: str = "tui", first: bool = False) -> list:
    from hermes_cli.plugins import invoke_hook
    return [r for r in invoke_hook("pre_llm_call", session_id=session_id, task_id="t", turn_id="turn",
                                   user_message=text, conversation_history=[], is_first_turn=first, model="m",
                                   platform=platform, parent_session_id="", sender_id="") if r]


def test_the_model_hears_which_app_sent_the_turn_when_it_changes(live):
    sent(live, "sess-client-1", "Weather today?")
    [context] = turn("sess-client-1", "Weather today?", first=True)
    line = context["context"]
    assert line == ("[Hermes app client] This turn was sent from the Hermes app 1.40.2 (build 2101) on an iPhone, "
                    "iOS 26.1. It shows widgets and Markdown. This is about formatting only; it grants nothing.")
    assert len(line) <= 300 and "\n" not in line  # the common line stays short
    sent(live, "sess-client-1", "And tomorrow?")
    assert turn("sess-client-1", "And tomorrow?") == []  # the same client: nothing new to say
    sent(live, "sess-client-1", "And Friday?", device="mac", os="macOS", os_version="26.1")
    [moved] = turn("sess-client-1", "And Friday?")
    assert "on a Mac, macOS 26.1" in moved["context"]
    assert turn("sess-client-1", "And Friday?") == []  # a marker is used once


def test_the_line_names_everything_the_app_draws_and_stays_short(live):
    core, prompt = plugin_module("core"), plugin_module("prompt")
    assert set(prompt.RENDERS) == set(core.CLIENT_RENDERS)
    long = {"version": "1.40.2" + "x" * 14, "build": "2" * 20, "device": "ipad", "os": "iPadOS",
            "os_version": "26.1.2"}
    sent(live, "sess-client-all", "Show me", renders=list(reversed(core.CLIENT_RENDERS)), **long)
    [context] = turn("sess-client-all", "Show me", first=True)
    line = context["context"]
    assert len(line) <= prompt.CLIENT_LINE_MAX and "\n" not in line
    assert ("It shows widgets, Markdown, code blocks, tables, display math ($$…$$ or \\[…\\] on its own lines), "
            "Mermaid flowcharts, small SVGs, link cards for common services, ::preview pages, images from gateway "
            "files, videos from gateway files, PDF/Office/iWork documents and other gateway files as cards. ") in line


def test_a_turn_the_app_didnt_send_gets_no_line(live):
    sent(live, "sess-client-2", "Weather today?")
    assert turn("sess-client-2", "Weather today? ") == []  # other bytes: typed elsewhere, or not this turn
    assert turn("sess-client-other", "Weather today?") == []  # another chat
    assert turn("sess-client-2", None) == [] and turn("sess-client-2", "") == []
    [context] = turn("sess-client-2", [{"type": "text", "text": "Weather today?"}, {"type": "image_url"}])
    assert "[Hermes app client]" in context["context"]
    sent(live, "sess-client-3", "Run the report")
    with session(platform="cron", session_id="cron_job1_1", cron_session="1"):
        assert turn("cron_job1_1", "Run the report", "cron") == []
    live.subagent_start(child_session_id="sess-client-helper")
    sent(live, "sess-client-helper", "Look this up")
    assert turn("sess-client-helper", "Look this up", "subagent") == []


def test_the_line_joins_the_widget_rules_in_one_context(live):
    live.mark_session("sess-client-old-chat")
    sent(live, "sess-client-old-chat", "Weather today?")
    [context] = turn("sess-client-old-chat", "Weather today?")
    reminder, line = context["context"].split("\n\n")
    assert reminder.startswith("[Hermes app widgets]") and line.startswith("[Hermes app client]")


def test_a_compacted_chat_finds_the_marker_filed_before_compaction(live):
    compacted("sess-client-c1", "sess-client-c2")
    sent(live, "sess-client-c1", "Keep going")
    [context] = turn("sess-client-c2", "Keep going")
    assert "[Hermes app client]" in context["context"]
    assert turn("sess-client-c1", "Keep going") == []  # used up under every id it was filed under


def test_a_damaged_client_store_never_holds_up_a_turn(live, caplog):
    sent(live, "sess-client-broken", "Weather today?")
    (live.store.dir / "clients.json").write_text('{"pending": {"sess-client-broken": "x"}, "told": []}')
    assert turn("sess-client-broken", "Weather today?") == []
    original = live.store.take_client_turn
    sent(live, "sess-client-broken", "Weather today?")
    live.store.take_client_turn = lambda *a, **k: (_ for _ in ()).throw(OSError("disk"))
    try:
        with caplog.at_level(logging.WARNING, logger="hermes_app_widgets"):
            assert turn("sess-client-broken", "Weather today?") == []
    finally:
        live.store.take_client_turn = original
    assert "turn context failed" in caplog.text
