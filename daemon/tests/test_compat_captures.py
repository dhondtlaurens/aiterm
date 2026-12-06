"""The daemon's half of the compatibility check: each agent CLI's newest capture
(`fixtures/compat/<agent>/`, written live by tools/compat_capture.py), read by the daemon's own
parsers, gives what AiTerm needs. A failure here after a new capture means the CLI changed something
AiTerm reads; the capture's diff shows what. Never regenerate a capture to make this pass: fix the
reader, or decide the change on purpose (docs/testing.md, "Agent compatibility").

Each test judges one agent's capabilities in the capability matrix (`compat`, compat/capabilities.json):
its `caps` alone; its `secondary` ones are notes. `capture` is the capture itself, whole and true to its CLI."""
from __future__ import annotations

import json
import re
from functools import cache
from pathlib import Path
from typing import Any

import pytest

from aitermd.agents.claude import (
    FILE_STATUS, BackgroundTranscripts, ClaudeSessionFiles, SubagentTranscripts, parse_claude_hook, parse_claude_statusline,
)
from aitermd.agents.codex import CodexSessionFiles, has_spinner, parse_codex_hook, parse_codex_rate_limits
from aitermd.agents.agy import AgyTranscripts, is_subagent_post, parse_agy_hook, parse_agy_statusline
from aitermd.agents.pi import parse_pi_hook, parse_pi_usage

CAPTURES = Path(__file__).parent / "fixtures" / "compat"
# Where each CLI's scratch config sat in the capture's own paths (tools/compat_capture.py), and so
# where a path a CLI named is found in its capture.
CONFIG_ROOTS = {"claude": "/SCRATCH/claude-config/", "codex": "/SCRATCH/codex-home/"}


@cache
def note(agent: str) -> dict[str, Any]:
    path = CAPTURES / agent / "capture.json"
    if not path.is_file():
        pytest.fail(f"no {agent} capture in {path.parent}: run scripts/compat-check.sh --agents {agent}")
    found: dict[str, Any] = json.loads(path.read_text(encoding="utf-8"))
    return found


@cache
def posts(agent: str) -> tuple[tuple[str, dict[str, Any]], ...]:
    note(agent)
    lines = (CAPTURES / agent / "posts.jsonl").read_text(encoding="utf-8").splitlines()
    return tuple((post["route"], post["body"]) for post in map(json.loads, lines))


def hooks(agent: str) -> list[dict[str, Any]]:
    return [body for route, body in posts(agent) if route == f"/hook/{agent}"]


def named(agent: str, event: str) -> list[dict[str, Any]]:
    return [body for body in hooks(agent) if body.get("hook_event_name") == event]


def local(agent: str, path: str) -> Path:
    """The capture's copy of a file the CLI named by its scratch path."""
    root = CONFIG_ROOTS[agent]
    assert path.startswith(root), f"{path!r} is not under the scratch config {root!r}"
    return CAPTURES / agent / path.removeprefix(root)


def compat(agent: str | None, *caps: str, secondary: tuple[str, ...] = ()) -> pytest.MarkDecorator:
    """The agent (None: the test's `agent` parameter) and capabilities a test judges."""
    return pytest.mark.compat(agent=agent, caps=caps, secondary=secondary)


AGENTS = ["claude", "codex", "agy", "pi"]


def first_prompt() -> str:
    return "Reply with only the word ALPHA followed by the result of 6 times 7."


@compat(None, "capture")
@pytest.mark.parametrize("agent", AGENTS)
def test_each_capture_names_the_version_it_was_taken_from(agent):
    assert (CAPTURES / agent / "version.txt").read_text().strip() == note(agent)["version"]


# -- Claude Code -------------------------------------------------------------------------------------
@compat("claude", "driver.transport")
def test_claude_posts_every_event_the_capture_raised():
    raised = {body.get("hook_event_name") for body in hooks("claude")}
    missing = {"SessionStart", "UserPromptSubmit", "PermissionRequest", "Notification", "SubagentStart", "SubagentStop", "Stop"} - raised
    assert not missing, f"Claude Code no longer posts {sorted(missing)} to AiTerm's hooks"


@compat("claude", "identity.conversation", "identity.cwd")
def test_claude_hook_posts_read_with_their_session_and_folder():
    for body in hooks("claude"):
        event = parse_claude_hook(body)
        name = body["hook_event_name"]
        if name == "Notification":
            # One AiTerm does not act on (an idle reminder) reads as nothing; each still says its type.
            assert isinstance(body.get("notification_type"), str), body
            continue
        assert event is not None, f"{name} no longer reads: {body}"
        assert event.session_id and event.cwd, f"{name} lost its session or folder: {body}"


@compat("claude", "state.needs-input")
def test_claude_permission_request_reads_as_needs_input():
    assert named("claude", "PermissionRequest")
    assert all(parse_claude_hook(body).kind == "needsInput" for body in named("claude", "PermissionRequest"))


@compat("claude", "state.your-prompt")
def test_claude_prompt_submit_reads_as_the_persons_prompt():
    prompts = [parse_claude_hook(body).prompt for body in named("claude", "UserPromptSubmit")]
    assert first_prompt() in prompts


@compat("claude", "state.done")
def test_claude_stop_reads_as_done():
    assert named("claude", "Stop")
    assert all(parse_claude_hook(body).kind == "done" for body in named("claude", "Stop"))


@compat("claude", "state.session-start")
def test_claude_session_start_reads_as_a_new_conversation():
    starts = named("claude", "SessionStart")
    assert starts, "Claude Code posted no SessionStart to AiTerm's hook"
    assert parse_claude_hook(starts[0]).kind == "sessionStart"


@compat("claude", "children.subagents")
def test_claude_names_each_subagent_and_where_it_writes_and_that_transcript_ends():
    start = parse_claude_hook(named("claude", "SubagentStart")[0])
    assert start.kind == "subagentStart" and start.subagent_id and start.subagent_transcript
    stop = parse_claude_hook(next(body for body in named("claude", "SubagentStop") if body.get("agent_id") == start.subagent_id))
    assert stop.kind == "subagentStop"
    tail = SubagentTranscripts().read(str(local("claude", start.subagent_transcript)))
    assert tail is not None and tail.ended_at is not None, "the subagent's transcript no longer shows its end"


@compat("claude", "work.background")
def test_claude_stop_names_the_shell_it_left_running():
    work = [job for body in named("claude", "Stop") for job in (parse_claude_hook(body).background_work or ())]
    assert any(job.kind == "shell" and "DELTA-DONE" in job.text for job in work), named("claude", "Stop")


def claude_ticks() -> list[Any]:
    ticks = [parse_claude_statusline(body, 0) for route, body in posts("claude") if route == "/statusline"]
    assert ticks, "the status line never reached AiTerm"
    return ticks


@compat("claude", "usage.limits")
def test_claude_status_line_gives_its_rate_limits():
    last = claude_ticks()[-1]
    assert last.usage is not None and last.usage.five_hour is not None, "the status line lost its rate limits"


@compat("claude", "usage.context")
def test_claude_status_line_gives_its_context_fill():
    ticks = claude_ticks()
    assert ticks[-1].context_percent is not None
    assert any(tick.context_percent is not None for tick in ticks), "the status line lost its context fill"


@compat("claude", "identity.transcript")
def test_claude_status_line_names_its_session_and_transcript():
    last = claude_ticks()[-1]
    assert last.transcript, "the status line no longer names its transcript"
    assert last.session_id in {body["session_id"] for body in hooks("claude")}


def claude_session_files() -> list[Any]:
    files = sorted((CAPTURES / "claude" / "sessions").glob("*.json"))
    assert files, "no session file was seen"
    parsed = [(path, ClaudeSessionFiles._parse(path, 0.0)) for path in files]
    assert all(found is not None for _, found in parsed), [path.name for path, found in parsed if found is None]
    return [found for _, found in parsed]


@compat("claude", "identity.version")
def test_claude_session_file_names_its_version():
    assert all(parsed.version == note("claude")["version"] for parsed in claude_session_files())


@compat("claude", "state.working", secondary=("state.done", "state.needs-input"))
def test_claude_session_file_status_is_one_aiterm_knows():
    statuses = [parsed.status for parsed in claude_session_files()]
    assert all(status in FILE_STATUS for status in statuses), f"unknown status in {statuses}"


def first_session(agent: str) -> str:
    """The conversation the capture's first prompt went to: its main session, which the scripted
    turns ran in (an approval runs in a session of its own)."""
    submitted = [body for body in named(agent, "UserPromptSubmit") if body.get("prompt") == first_prompt()]
    assert submitted, "the first prompt never reached AiTerm's hook"
    session: str = submitted[0]["session_id"]
    return session


def _main_transcript() -> Path:
    main = first_session("claude")
    paths = {event.transcript for body in named("claude", "Stop")
             if body.get("session_id") == main and (event := parse_claude_hook(body)) is not None}
    assert len(paths) == 1, paths
    path = paths.pop()
    assert path is not None, "the Stop no longer names its transcript"
    return local("claude", path)


@compat("claude", "work.background")
def test_claude_transcript_shows_the_background_shell_start_and_end(tmp_path):
    transcript = _main_transcript()
    # The shell the Stop named, by its task id.
    named_shells = {job.task_id for body in named("claude", "Stop") for job in (parse_claude_hook(body).background_work or ())
                    if job.kind == "shell" and "DELTA-DONE" in job.text}
    assert len(named_shells) == 1, named_shells
    shell = named_shells.pop()
    # Up to the notice queued for that shell, it runs; with the notice, it has ended. The system
    # prompt quotes the tag too, and a subagent's end is a notice of its own.
    lines = transcript.read_text(encoding="utf-8").splitlines(keepends=True)
    cut = next(index for index, line in enumerate(lines)
               if re.search(r'"(content|prompt)":"<task-notification>', line) and f"<task-id>{shell}</task-id>" in line)
    before = tmp_path / "before.jsonl"
    before.write_text("".join(lines[:cut]), encoding="utf-8")
    running = BackgroundTranscripts().read_all({"tab": (str(before), 0.0)})["tab"]
    assert running is not None, "the transcript no longer reads for background shells"
    assert shell in {task.job.task_id for task in running.tasks}, "the background shell's start is not seen"
    ended = BackgroundTranscripts().read_all({"tab": (str(transcript), 0.0)})["tab"]
    assert ended is not None and shell in ended.ended, "the background shell's end is not seen"


@compat("claude", "children.subagent-labels")
def test_claude_transcript_labels_its_subagent_by_its_hook_id():
    claude_start = named("claude", "SubagentStart")[0]
    labels = BackgroundTranscripts().read_with_labels({"tab": (str(_main_transcript()), 0)})["tab"].child_labels
    assert dict(labels)[claude_start["agent_id"]] == "Reply with CHARLIE"


@compat("codex", "children.subagent-labels")
def test_codex_rollout_labels_its_subagent_by_its_hook_id():
    codex_start = named("codex", "SubagentStart")[0]
    reading = CodexSessionFiles(CAPTURES / "codex" / "sessions").reading(codex_start["session_id"])
    assert dict(reading.child_labels)[codex_start["agent_id"]] == "Charlie"


# -- Codex ---------------------------------------------------------------------------------------------
@compat("codex", "driver.transport")
def test_codex_posts_every_event_the_capture_raised():
    raised = {body.get("hook_event_name") for body in hooks("codex")}
    missing = {"SessionStart", "UserPromptSubmit", "PermissionRequest", "SubagentStart", "SubagentStop", "Stop"} - raised
    assert not missing, f"Codex no longer posts {sorted(missing)} to AiTerm's hooks"


@compat("codex", "identity.conversation", "identity.cwd")
def test_codex_hook_posts_read_with_their_session_and_folder():
    for body in hooks("codex"):
        event = parse_codex_hook(body)
        assert event is not None, f"{body.get('hook_event_name')} no longer reads: {body}"
        assert event.session_id and event.cwd


@compat("codex", "state.session-start")
def test_codex_session_start_reads_as_a_new_conversation():
    assert parse_codex_hook(named("codex", "SessionStart")[0]).kind == "sessionStart"


@compat("codex", "state.your-prompt")
def test_codex_prompt_submit_reads_as_the_persons_prompt():
    assert first_prompt() in [parse_codex_hook(body).prompt for body in named("codex", "UserPromptSubmit")]


@compat("codex", "state.needs-input")
def test_codex_permission_request_reads_as_needs_input():
    assert parse_codex_hook(named("codex", "PermissionRequest")[0]).kind == "needsInput"


@compat("codex", "state.done")
def test_codex_stop_reads_as_done():
    assert named("codex", "Stop")
    assert all(parse_codex_hook(body).kind == "done" for body in named("codex", "Stop"))


@compat("codex", "children.subagents")
def test_codex_subagent_start_names_its_subagent():
    children = [parse_codex_hook(body) for body in named("codex", "SubagentStart")]
    assert children and all(child.subagent_id for child in children)


def codex_reading() -> Any:
    start = parse_codex_hook(named("codex", "SessionStart")[0])
    assert start is not None and start.session_id
    return CodexSessionFiles(CAPTURES / "codex" / "sessions").reading(start.session_id)


@compat("codex", "identity.version")
def test_codex_rollout_names_its_version():
    assert codex_reading().version == note("codex")["version"], "the rollout no longer names its CLI version"


@compat("codex", "usage.context")
def test_codex_rollout_gives_its_context_fill():
    assert codex_reading().context is not None, "the rollout no longer gives the context fill"


@compat("codex", "state.done")
def test_codex_rollout_ends_its_turn():
    turn = codex_reading().turn
    assert turn is not None and turn[0] == "done", turn


@compat("codex", "usage.limits")
def test_codex_rollout_gives_its_rate_limits():
    limits = CodexSessionFiles(CAPTURES / "codex" / "sessions").rate_limits()
    assert limits is not None, "no rollout carries rate limits"
    usage = parse_codex_rate_limits(limits[0], 0)
    assert usage.five_hour is not None or usage.seven_day is not None


@compat("codex", "state.working")
def test_codex_tab_title_spins_while_it_works():
    titles = json.loads((CAPTURES / "codex" / "titles.json").read_text())
    assert any(has_spinner(title) for title in titles), titles


# -- PI ------------------------------------------------------------------------------------------------
@compat("pi", "driver.transport")
def test_pi_extension_posts_every_event_the_capture_raised():
    raised = {body.get("hook_event_name") for body in hooks("pi")}
    missing = {"session_start", "agent_start", "turn_start", "turn_end", "agent_settled"} - raised
    assert not missing, f"PI no longer posts {sorted(missing)} to AiTerm's extension"


def pi_events() -> list[Any]:
    # Codex's rate limits come through the same route as usage, not as a hook event (their own test).
    events = [parse_pi_hook(body) for body in hooks("pi") if body.get("hook_event_name") != "rate_limits"]
    assert events and all(event is not None for event in events), hooks("pi")
    return events


@compat("pi", "identity.conversation", "identity.cwd")
def test_pi_extension_posts_read_with_their_session_and_folder():
    assert all(event.session_id and event.cwd for event in pi_events()), hooks("pi")


@compat("pi", "state.session-start")
def test_pi_extension_starts_with_its_session_start():
    assert pi_events()[0].kind == "sessionStart"


@compat("pi", "usage.context")
def test_pi_extension_reports_its_context_fill():
    assert any(event.context_percent is not None for event in pi_events()), "PI no longer reports its context"


@compat("pi", "usage.limits")
def test_pi_extension_posts_codex_rate_limits_that_read_as_its_usage():
    # The capture runs PI on its Codex provider, which reports the account's limits with each response.
    posts = named("pi", "rate_limits")
    assert posts, "PI no longer reports Codex's rate limits"
    assert all((usage := parse_pi_usage(body, 0)) is not None and usage[0] == "codex" for body in posts), posts


# -- Antigravity ---------------------------------------------------------------------------------------
@compat("agy", "driver.transport")
def test_agy_hooks_post_every_event_the_capture_raised():
    raised = {body.get("hookEventName") for body in hooks("agy")}
    missing = {"SessionStart", "PreInvocation", "Stop"} - raised
    assert not missing, f"Antigravity no longer runs AiTerm's hook for {sorted(missing)}"


def agy_conversations() -> tuple[list[str], set[str]]:
    """The tab's own conversations, in the order they took it, and its subagents', as the daemon tells them apart
    (agents.agy.is_subagent_post): each post either is a subagent's or names the tab's conversation, a new one
    taking the tab only with a SessionStart."""
    own: list[str] = []
    children: set[str] = set()
    for body in hooks("agy"):
        event = parse_agy_hook(body)
        assert event is not None and event.session_id, body
        if is_subagent_post(event, own[-1] if own else None):
            children.add(event.session_id)
        elif not own or event.session_id != own[-1]:
            assert event.kind == "sessionStart", f"a conversation took the tab without its SessionStart: {body}"
            own.append(event.session_id)
    return own, children


def agy_events() -> list[Any]:
    events = [parse_agy_hook(body) for body in hooks("agy")]
    assert events and all(event is not None for event in events), hooks("agy")
    return events


def agy_kinds() -> list[str]:
    return [event.kind for event in agy_events() if event.kind]


@compat("agy", "identity.conversation", "identity.cwd")
def test_agy_hook_posts_read_with_their_conversation_and_folder():
    assert all(event.session_id and event.cwd for event in agy_events()), hooks("agy")


@compat("agy", "identity.transcript")
def test_agy_hook_posts_name_their_transcript():
    assert all(event.transcript for event in agy_events()), hooks("agy")


@compat("agy", "state.session-start")
def test_agy_hook_posts_start_with_a_session_start():
    assert agy_kinds()[0] == "sessionStart", agy_kinds()


@compat("agy", "state.working")
def test_agy_hook_posts_read_as_working():
    assert "working" in agy_kinds(), agy_kinds()


@compat("agy", "state.done")
def test_agy_hook_posts_end_as_done():
    assert agy_kinds()[-1] == "done", agy_kinds()


@compat("agy", "identity.post-origin", secondary=("state.session-start",))
def test_agy_tells_a_subagents_posts_from_a_conversation_of_the_tabs_own():
    """A subagent's hooks fire from its parent's tab with its own conversation and no prompt; the tab's own new
    conversation, after /clear, starts with the prompt that started it."""
    own, children = agy_conversations()
    assert len(own) == 2, f"expected the first conversation and the one after /clear, got {own}"
    assert children and not children & set(own), (own, children)


def agy_stops() -> list[Any]:
    stops = [parse_agy_hook(body) for body in hooks("agy") if body.get("hookEventName") == "Stop"]
    assert stops and all(stop is not None and stop.fully_idle is not None for stop in stops), stops
    return stops


@compat("agy", "work.background")
def test_agy_stop_says_work_is_left_running():
    own, _ = agy_conversations()
    assert any(stop.session_id == own[0] and stop.fully_idle is False for stop in agy_stops()), "no Stop left work running"


@compat("agy", "children.subagents")
def test_agy_stop_says_a_subagent_ended():
    _, children = agy_conversations()
    assert any(stop.session_id in children and stop.fully_idle is True for stop in agy_stops()), "no subagent ended"


def agy_transcript_read(folder: Path) -> tuple[Any, set[str]]:
    """The transcript read line by line as it was written: its last reading, and every command seen running."""
    path, reader, seen = folder / "transcript.jsonl", AgyTranscripts(), set()
    reading = None
    for line in (CAPTURES / "agy" / "transcript.jsonl").read_text(encoding="utf-8").splitlines(keepends=True):
        with open(path, "a", encoding="utf-8") as f:
            f.write(line)
        reading = reader.read(str(path))
        assert reading is not None
        seen |= {task.command for task in reading.tasks}
    return reading, seen


@compat("agy", "work.background")
def test_agy_transcript_names_its_background_command_and_its_end(tmp_path):
    """The backgrounded command shows, then its end takes it off."""
    reading, seen = agy_transcript_read(tmp_path)
    assert any("sleep 20" in command for command in seen), seen
    assert reading.tasks == (), "the command's end no longer reads as its end"


@compat("agy", "children.subagents")
def test_agy_transcript_names_its_subagent(tmp_path):
    """The subagent it created is the conversation whose posts came from the tab."""
    _, children = agy_conversations()
    reading, _ = agy_transcript_read(tmp_path)
    assert {child.conversation for child in reading.subagents} == children


@compat("agy", "work.background")
def test_agy_status_line_counts_background_commands():
    counts = [parse_agy_statusline(body, 0).task_count for route, body in posts("agy") if route == "/statusline/agy"]
    assert any(counts), "Antigravity's status line no longer counts background commands"
    assert 0 in counts


def agy_ticks() -> list[Any]:
    ticks = [parse_agy_statusline(body, 0) for route, body in posts("agy") if route == "/statusline/agy"]
    assert ticks, "Antigravity's status line posted nothing"
    return ticks


@compat("agy", "state.working", secondary=("state.done",))
def test_agy_status_line_reads_its_state():
    assert {tick.state for tick in agy_ticks()} >= {"working", "done"}, [tick.state for tick in agy_ticks()]


@compat("agy", "usage.context")
def test_agy_status_line_reports_its_context_fill():
    assert any(tick.context_percent is not None for tick in agy_ticks()), "Antigravity no longer reports its context"


@compat("agy", "identity.version")
def test_agy_status_line_names_its_version():
    assert {tick.version for tick in agy_ticks()} == {note("agy")["version"]}


@compat("agy", "children.subagents")
def test_agy_status_line_reports_running_subagents():
    assert any(tick.running_subagents for tick in agy_ticks()), "Antigravity status line no longer reports running subagents"


@compat("agy", "identity.transcript")
def test_agy_status_line_names_its_transcript():
    assert any(tick.transcript and tick.transcript.endswith("/.system_generated/logs/transcript_full.jsonl") for tick in agy_ticks())


@compat("agy", "capture")
def test_agy_capture_holds_no_account_address():
    # The account's address its status line names never reaches a capture: the scrub replaces it.
    assert all(body.get("email") in (None, "EMAIL") for _, body in posts("agy"))


@compat("agy", "children.subagents")
async def test_agy_captured_subagent_turn_recovers_when_child_final_stop_is_dropped(tmp_path):
    """Replay the checked-in agy capture without the child's final Stop (post 77): once the status line
    reports `completed` past AGY_COUNT_LAG_SECONDS, the deferred parent completion lands."""
    from tests.test_hook_router import Hooks

    own, children = agy_conversations()
    parent, child = own[0], next(iter(children))
    captured = posts("agy")
    # Locate the subagent turn: from the child's SessionStart through the status line reporting `completed`.
    start = next(i for i, (r, b) in enumerate(captured)
                 if r == "/hook/agy" and b.get("hookEventName") == "SessionStart" and b.get("conversationId") == child)
    end = next(i for i in range(start, len(captured))
               if captured[i][0] == "/statusline/agy"
               and any(s.get("status") == "completed" for s in (captured[i][1].get("subagents") or [])))
    sid = captured[start][1]["_aiterm_iterm_session_id"].rpartition(":")[2]

    now = [1000.0]
    hooks = Hooks(tmp_path)
    hooks.status._clock = hooks.router.clock = lambda: now[0]
    hooks.tabs((sid, "agy", 190))

    # Replay the parent's initial SessionStart so the tab is bound to `parent`.
    first_hook = next((r, b) for r, b in captured if r == "/hook/agy" and b.get("conversationId") == parent)
    await hooks.post(*first_hook)
    for route, body in captured[start:end + 1]:
        # Drop the child's final Stop(fullyIdle=True).
        if (route == "/hook/agy" and body.get("conversationId") == child
                and body.get("hookEventName") == "Stop" and body.get("fullyIdle") is True):
            continue
        if route == "/statusline/agy" and any(s.get("status") == "completed" for s in (body.get("subagents") or [])):
            now[0] += 10.0
        await hooks.post(route, body)
    assert hooks.state(sid) == "done"
