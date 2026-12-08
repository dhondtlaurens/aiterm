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
import shlex
from collections.abc import Iterator
from functools import cache
from pathlib import Path
from typing import Any

import pytest

from aitermd.agents.claude import (
    FILE_STATUS, INTERRUPTED, BackgroundTranscripts, ClaudeSessionFiles, SubagentTranscripts, parse_claude_hook, parse_claude_statusline,
)
from aitermd.agents.codex import CodexSessionFiles, has_spinner, parse_codex_hook, parse_codex_rate_limits
from aitermd.agents.agy import AgyTranscripts, is_subagent_post, parse_agy_hook, parse_agy_statusline
from aitermd.agents.pi import parse_pi_hook, parse_pi_usage
from aitermd.agents.harnesses import classify_agent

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


@compat(None, "identity.process")
@pytest.mark.parametrize("agent", AGENTS)
def test_each_cli_process_classifies_as_its_agent(agent):
    """The foreground commands the capture's tabs ran, as iTerm2 reported them (cut to what classify_agent reads):
    the CLI's own reads as its agent, and none as another's."""
    path = CAPTURES / agent / "processes.json"
    assert path.is_file(), f"the {agent} capture recorded no processes: run scripts/compat-check.sh --redo {agent}"
    kinds = {classify_agent(shlex.join(words)) for words in json.loads(path.read_text(encoding="utf-8"))}
    assert agent in kinds and kinds <= {agent, "shell"}, kinds


# The CLIs whose pty turn runs an approval (tools/compat_capture.py, `programStatus`): PI asks none.
ASKS_APPROVAL = ("claude", "codex", "agy")


def osc7501(agent: str) -> list[dict[str, Any]]:
    note(agent)
    path = CAPTURES / agent / "osc7501.json"
    if not path.is_file():
        pytest.fail(f"the {agent} capture recorded no OSC 7501 turn: run scripts/compat-check.sh --redo {agent}")
    records: list[dict[str, Any]] = json.loads(path.read_text(encoding="utf-8"))
    return records


@compat(None, "state.program-status")
@pytest.mark.parametrize("agent", AGENTS)
def test_each_cli_reports_program_status_over_osc_7501(agent):
    """What the CLI reported over OSC 7501 in a pty from the prompt on, as iTerm2's `status` variable takes it: working,
    then the turn's end -- `done`, or for Codex `idle` -- and, where the turn ran an approval, `blocked` for a permission
    between the two."""
    records = osc7501(agent)
    prompt = next(i for i, record in enumerate(records) if record.get("sent") == "prompt")
    states = [record for record in records[prompt:] if "state" in record]
    assert [record["state"] for record in states[:1]] == ["working"], states
    assert states[-1]["state"] == "done" or (agent == "codex" and states[-1]["state"] == "idle"), states
    blocked = [record for record in states[1:-1] if record["state"] == "blocked"]
    if agent in ASKS_APPROVAL:
        assert any(record.get("kind") == "permission" for record in blocked), states
        assert any(record.get("sent") == "approve" for record in records[prompt:]), "the approval was answered"
    else:
        assert not blocked, states


# The parser of each route a capture's posts arrive on: a hook or a status line.
def _parsed(route: str, body: dict[str, Any]) -> Any:
    parsers = {"/hook/claude": parse_claude_hook, "/hook/codex": parse_codex_hook, "/hook/agy": parse_agy_hook,
               "/hook/pi": parse_pi_hook, "/statusline": lambda b: parse_claude_statusline(b, 0),
               "/statusline/agy": lambda b: parse_agy_statusline(b, 0)}
    return parsers[route](body)


@compat(None, "identity.placement")
@pytest.mark.parametrize("agent", ["codex", "agy", "pi"])
def test_each_post_names_the_tab_it_came_from(agent):
    """Each post carries the iTerm2 session its driver ran in, and its parser keeps it: one conversation's posts
    all name one tab. Codex's rate-limit relay through PI is no hook event and is placed the same way, as is an agy
    status line drawn before its conversation began."""
    tabs: dict[str, set[str]] = {}
    for route, body in posts(agent):
        if body.get("hook_event_name") == "rate_limits":
            assert body.get("_aiterm_iterm_session_id"), body
            continue
        parsed = _parsed(route, body)
        assert parsed is not None and parsed.iterm_session_id, f"a post lost its tab: {body}"
        if parsed.session_id is not None:
            tabs.setdefault(parsed.session_id, set()).add(parsed.iterm_session_id)
    assert tabs and all(len(found) == 1 for found in tabs.values()), tabs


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


@compat("claude", "identity.post-origin")
def test_claude_hook_posts_carry_the_name_a_foreign_post_lacks():
    """Claude names its event `hook_event_name`; a post with camelCase `hookEventName` is another CLI running
    Claude's hooks, and AiTerm rejects it. Every captured post must read as Claude's, and stop reading once it
    carries the foreign name."""
    for body in hooks("claude"):
        assert isinstance(body.get("hook_event_name"), str) and "hookEventName" not in body, body
        assert parse_claude_hook(body | {"hookEventName": body["hook_event_name"]}) is None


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
    # /clear starts a new conversation in the same process, with a new id, and the next prompt goes to it.
    cleared = [body for body in starts if body.get("source") == "clear"]
    assert cleared, f"no SessionStart from /clear: {[body.get('source') for body in starts]}"
    assert parse_claude_hook(cleared[0]).kind == "sessionStart" and cleared[0]["session_id"] != first_session("claude")
    assert any(body["session_id"] == cleared[0]["session_id"] for body in named("claude", "UserPromptSubmit")), \
        "the prompt after /clear did not go to the new conversation"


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


@compat("claude", "usage.limits")
def test_claude_status_line_gives_its_weekly_limit():
    if not any("seven_day" in (body.get("rate_limits") or {}) for route, body in posts("claude") if route == "/statusline"):
        # The 5-hour test judges the cell; an account whose plan has no weekly limit only notes it.
        pytest.skip("the captured account's plan has no weekly limit")
    assert claude_ticks()[-1].usage.seven_day is not None, "the status line's weekly limit no longer reads"


@compat("claude", "usage.tokens")
def test_claude_status_line_gives_its_context_tokens():
    assert claude_ticks()[-1].context_tokens, "the status line no longer gives its context in tokens"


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


@compat("claude", "state.needs-input")
def test_claude_session_file_reads_a_held_approval_as_needs_input():
    path = CAPTURES / "claude" / "sessions" / "waiting.json"
    assert path.is_file(), "no session file read `waiting` while the approval was held"
    parsed = ClaudeSessionFiles._parse(path, 0.0)
    assert parsed is not None and FILE_STATUS.get(parsed.status) == "needsInput", parsed


@compat("claude", "identity.placement")
def test_claude_session_file_names_its_process_and_conversation():
    """AiTerm places a Claude conversation by the process id its session file names: the tab whose job it is."""
    conversations = {body["session_id"] for body in hooks("claude")}
    assert all(parsed.pid > 0 and parsed.session_id in conversations for parsed in claude_session_files())


@compat("claude", "identity.process-start")
def test_claude_session_file_names_its_process_start():
    """`startedAt` tells a new Claude process in the same tab from the one before it."""
    assert all(parsed.started_at for parsed in claude_session_files()), "the session file no longer names startedAt"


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


@compat("claude", "state.interrupted")
def test_claude_reads_an_interrupted_turn(tmp_path):
    """Esc writes Claude's interruption into the transcript, and its transcript reader takes that record as the end of
    the run: not before it, and from it on."""
    found = [(path, lines, index) for path in sorted((CAPTURES / "claude" / "projects").rglob("*.jsonl"))
             for lines in [path.read_text(encoding="utf-8").splitlines(keepends=True)]
             for index, line in enumerate(lines) if INTERRUPTED in line and '"type":"user"' in line.replace(" ", "")]
    assert found, "no transcript records the interrupted turn"
    _, lines, index = found[0]
    before, upto = tmp_path / "before.jsonl", tmp_path / "upto.jsonl"
    before.write_text("".join(lines[:index]), encoding="utf-8")
    upto.write_text("".join(lines[:index + 1]), encoding="utf-8")
    assert SubagentTranscripts().read(str(before)).ended_at is None
    assert SubagentTranscripts().read(str(upto)).ended_at is not None, "the interruption no longer reads as the run's end"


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


@compat("codex", "identity.transcript")
def test_codex_rollout_is_found_by_its_thread():
    """Codex never names its rollout: AiTerm finds it by the thread its hooks post, under sessions/<date>/."""
    for thread in {body["session_id"] for body in named("codex", "SessionStart")}:
        path = CodexSessionFiles(CAPTURES / "codex" / "sessions")._path_for(thread)
        assert path is not None, f"no rollout found for thread {thread}"
        meta = json.loads(path.read_text(encoding="utf-8").splitlines()[0])
        assert meta["type"] == "session_meta" and meta["payload"]["id"] == thread, meta


def codex_replay(tmp_path: Path, thread: str) -> Iterator[tuple[str, Any]]:
    """The thread's rollout read as it was written, line by line: each line, and the reading after it."""
    source = CodexSessionFiles(CAPTURES / "codex" / "sessions")._path_for(thread)
    assert source is not None, f"no rollout for thread {thread}"
    copy = tmp_path / source.relative_to(CAPTURES / "codex")
    copy.parent.mkdir(parents=True)
    files = CodexSessionFiles(tmp_path / "sessions")
    for line in source.read_text(encoding="utf-8").splitlines(keepends=True):
        with open(copy, "a", encoding="utf-8") as f:
            f.write(line)
        yield line, files.reading(thread)


@compat("codex", "work.background")
def test_codex_rollout_shows_its_background_terminal_start_and_end(tmp_path):
    """The command left running past its yield reads as a running background terminal, until its end is recorded."""
    seen, last = [], None
    for _, reading in codex_replay(tmp_path, first_session("codex")):
        seen += [terminal.job.text for terminal in reading.terminals or ()]
        last = reading
    assert any("FOXTROT" in text for text in seen), f"the background terminal was never seen running: {seen}"
    assert last is not None and not any("FOXTROT" in terminal.job.text for terminal in last.terminals or ()), \
        "the background terminal's end no longer reads"


@compat("codex", "state.interrupted")
def test_codex_rollout_reads_turn_aborted(tmp_path):
    """Esc aborts the turn: the rollout's turn_aborted takes it out of working."""
    before = None
    for line, reading in codex_replay(tmp_path, first_session("codex")):
        if '"turn_aborted"' in line:
            assert before is not None and before.turn is not None and before.turn[0] == "working", before
            assert reading.turn is None, f"turn_aborted no longer ends the turn: {reading.turn}"
            return
        before = reading
    pytest.fail("the rollout records no turn_aborted")


@compat("codex", "identity.version")
def test_codex_rollout_names_its_version():
    assert codex_reading().version == note("codex")["version"], "the rollout no longer names its CLI version"


@compat("codex", "usage.context")
def test_codex_rollout_gives_its_context_fill():
    assert codex_reading().context is not None, "the rollout no longer gives the context fill"


@compat("codex", "state.done")
def test_codex_rollout_ends_its_turn(tmp_path):
    """Each turn's task_complete reads as its end. Read as the rollout was written: the capture's last turn is the one it
    interrupts (test_codex_rollout_reads_turn_aborted)."""
    ends = [reading.turn for line, reading in codex_replay(tmp_path, first_session("codex")) if '"task_complete"' in line]
    assert ends and all(turn is not None and turn[0] == "done" for turn in ends), ends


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


@compat("pi", "state.working")
def test_pi_agent_start_reads_as_working():
    starts = [parse_pi_hook(body) for body in named("pi", "agent_start")]
    assert starts and all(event.kind == "working" for event in starts), starts


@compat("pi", "state.done")
def test_pi_agent_settled_reads_as_done():
    settled = [parse_pi_hook(body) for body in named("pi", "agent_settled")]
    assert settled and all(event.kind == "done" for event in settled), settled
    assert pi_events()[-1].kind == "done", "PI's last post no longer ends its run"


@compat("pi", "identity.post-origin")
def test_pi_headless_run_posts_nothing():
    """A PI run with no screen (`pi -p`, a headless child's) loads the extension too, which posts nothing without one
    (`ctx.hasUI`): the capture's headless run, with the listener up, counted its posts, and the scratch gate marked
    that PI loaded its extensions."""
    assert note("pi").get("headlessLoaded") is True, "the headless run loaded no extension, so its post count says nothing"
    assert note("pi").get("headlessPosts") == 0, note("pi").get("headlessPosts", "not counted")


@compat("pi", "state.needs-input", "state.nested-prompt")
async def test_pi_ui_prompt_reads_as_needs_input_and_its_end(tmp_path):
    """The capture's scratch gate opens a dialog inside a running turn: replayed through the daemon, the tab needs input
    while it is open, and is working again once it closes."""
    from tests.test_hook_router import Hooks

    captured = [(route, body) for route, body in posts("pi")]
    names = [body.get("hook_event_name") for _, body in captured]
    assert "ui_prompt_start" in names and "ui_prompt_end" in names[names.index("ui_prompt_start"):], names
    sid = captured[0][1]["_aiterm_iterm_session_id"].rpartition(":")[2]
    hooks = Hooks(tmp_path)
    hooks.tabs((sid, "pi", 190))
    states = {}
    for route, body in captured:
        await hooks.post(route, body)
        if (name := body.get("hook_event_name")) in ("ui_prompt_start", "ui_prompt_end"):
            states.setdefault(name, hooks.state(sid))
    assert states == {"ui_prompt_start": "needsInput", "ui_prompt_end": "working"}, states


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


def agy_tabs() -> list[str]:
    """The tabs the agy capture's hooks posted from, in the order each first posted: its main session, then the one that
    asks for approval."""
    tabs: list[str] = []
    for body in hooks("agy"):
        event = parse_agy_hook(body)
        assert event is not None and event.iterm_session_id, body
        if event.iterm_session_id not in tabs:
            tabs.append(event.iterm_session_id)
    return tabs


def agy_conversations(tab: int = 0) -> tuple[list[str], set[str]]:
    """One tab's own conversations (the main session's, by default), in the order they took it, and its subagents', as
    the daemon tells them apart (agents.agy.is_subagent_post): each post either is a subagent's or names the tab's
    conversation, a new one taking the tab only with a SessionStart. The daemon keeps each tab apart, so this does."""
    assert len(agy_tabs()) > tab, f"the agy capture posted from {len(agy_tabs())} tabs, not the {tab + 1} it opens"
    own: list[str] = []
    children: set[str] = set()
    for body in hooks("agy"):
        event = parse_agy_hook(body)
        assert event is not None and event.session_id, body
        if event.iterm_session_id != agy_tabs()[tab]:
            continue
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
    assert stops and all(stop is not None and stop.more_work is not None for stop in stops), stops
    return stops


@compat("agy", "work.background")
def test_agy_stop_says_work_is_left_running():
    own, _ = agy_conversations()
    assert any(stop.session_id == own[0] and stop.more_work is True for stop in agy_stops()), "no Stop left work running"


@compat("agy", "children.subagents")
def test_agy_stop_says_a_subagent_ended():
    _, children = agy_conversations()
    assert any(stop.session_id in children and stop.more_work is False for stop in agy_stops()), "no subagent ended"


def agy_transcript_read(folder: Path) -> tuple[Any, set[str]]:
    """The transcript read line by line as it was written: its last reading, and every command seen running."""
    path, reader, seen = folder / "transcript_full.jsonl", AgyTranscripts(), set()
    reading = None
    for line in (CAPTURES / "agy" / "transcript_full.jsonl").read_text(encoding="utf-8").splitlines(keepends=True):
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


@compat("agy", "children.subagent-labels")
def test_agy_transcript_labels_its_subagent_by_its_role(tmp_path):
    """The invoke_subagent call names the subagent's role, its row's label, and the task it was given, its text."""
    reading, _ = agy_transcript_read(tmp_path)
    labelled = [child for child in reading.subagents if child.role and "DELTA" in child.prompt]
    assert labelled, reading.subagents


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


@compat("agy", "usage.limits")
def test_agy_status_line_quota_reads_as_its_usage():
    """On a subscription the status line's `quota` names the Gemini group's five-hour and weekly buckets."""
    usages = [tick.usage for tick in agy_ticks() if tick.usage is not None]
    assert usages, "Antigravity's status line quota no longer reads as usage"
    assert usages[-1].five_hour is not None and usages[-1].seven_day is not None, usages[-1]


@compat("agy", "state.needs-input")
def test_agy_status_line_reads_a_pending_approval_as_needs_input():
    """The session that asks before each command posts `tool_confirmation_pending` while its approval waits."""
    asking, _ = agy_conversations(1)
    states = [tick.state for tick in agy_ticks() if tick.session_id in asking]
    assert "needsInput" in states, states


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
    """Replay the checked-in agy capture without the child's final Stop: once the status line reports `completed` past
    AGY_COUNT_LAG_SECONDS, the parent's completion lands, whether its last Stop came before that line (deferred until
    then) or after it (agy 1.5.25 sends it either way)."""
    from tests.test_hook_router import Hooks

    own, children = agy_conversations()
    parent, child = own[0], next(iter(children))
    captured = posts("agy")
    # Locate the subagent turn: from the child's SessionStart through the status line reporting `completed`, and through
    # the Stop that ends the parent's last run before that line, wherever it falls.
    start = next(i for i, (r, b) in enumerate(captured)
                 if r == "/hook/agy" and b.get("hookEventName") == "SessionStart" and b.get("conversationId") == child)
    completed = next(i for i in range(start, len(captured))
                     if captured[i][0] == "/statusline/agy"
                     and any(s.get("status") == "completed" for s in (captured[i][1].get("subagents") or [])))

    def parents(event: str, indices: range) -> list[int]:
        return [i for i in indices if captured[i][0] == "/hook/agy" and captured[i][1].get("conversationId") == parent
                and captured[i][1].get("hookEventName") == event]

    last_run = parents("PreInvocation", range(start, completed))[-1]
    end = max(completed, parents("Stop", range(last_run, len(captured)))[0])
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
