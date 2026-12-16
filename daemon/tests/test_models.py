import subprocess
import sys

import pytest
from aitermd.agents.harnesses import (
    AGENT_BINARIES, FULL_SUPPORT, HARNESS_BY_AGENT, MESSAGING_CHECKED, USAGE_VENDORS, classify_agent,
)
from aitermd.models import Frame, SessionInfo, StoppedOn, Usage, UsageWindow


def test_the_harness_table_derives_what_each_agent_is():
    assert AGENT_BINARIES == {"claude", "codex", "pi", "agy"}
    # Claude's posts are placed by the agent's pid, everyone else's by the tab the header names.
    assert {a: h.placement for a, h in HARNESS_BY_AGENT.items()} == {
        "claude": "pid_file", "codex": "header", "agy": "header", "pi": "header"}
    assert USAGE_VENDORS == ("claude", "codex", "agy")


def test_the_full_tier_is_claude_and_codex_and_what_derives_from_it_follows():
    from tools.compat_capture import MESSAGED
    from tools.delivery_check import AGENTS
    assert {a: h.support for a, h in HARNESS_BY_AGENT.items()} == {
        "claude": "full", "codex": "full", "agy": "full", "pi": "basic"}
    assert FULL_SUPPORT == ("claude", "codex", "agy")
    # The delivery check drives every CLI whose screen it can read, Antigravity's before it is full:
    # a pass is what makes it full. The compat check gates exactly those on it.
    assert MESSAGING_CHECKED == ("claude", "codex", "agy")
    assert set(FULL_SUPPORT) <= set(MESSAGING_CHECKED)
    assert AGENTS == MESSAGING_CHECKED
    assert MESSAGED == MESSAGING_CHECKED


def test_frame_from_json():
    f = Frame.from_json({"x": 324, "y": 36.5, "w": 1104, "h": 852})
    assert (f.x, f.y, f.w, f.h) == (324, 36.5, 1104, 852)


@pytest.mark.parametrize("field,bad", [
    # Stricter than float(), deliberately: the app always encodes a frame's coordinates as numbers.
    ("x", "324"),
    ("w", float("inf")), ("w", float("-inf")), ("w", float("nan")), ("w", True), ("w", False), ("w", None),
    ("x", 10**1000),
], ids=["numeric-string", "inf", "-inf", "nan", "True", "False", "None", "too-large-an-integer"])
def test_frame_rejects_what_is_not_a_finite_number(field, bad):
    with pytest.raises(ValueError):
        Frame.from_json({"x": 324, "y": 36, "w": 1104, "h": 852} | {field: bad})


def test_classify_agent_uses_basename_of_first_token():
    assert classify_agent("claude") == "claude"
    assert classify_agent("/Users/x/.local/bin/claude --model opus") == "claude"
    assert classify_agent("codex -m gpt-5.6") == "codex"
    assert classify_agent("-zsh") == "shell"
    assert classify_agent("node /opt/homebrew/bin/pi") == "pi"
    assert classify_agent("node /opt/homebrew/bin/not-pi") == "shell"
    assert classify_agent(None) == "shell"
    assert classify_agent("") == "shell"


def test_classify_agent_ignores_case_of_the_process_name():
    # Claude Code sets its own process title and, depending on how the session was
    # started, argv[0] is "Claude" rather than "claude" (verified live with `ps`:
    # two concurrent sessions, one of each). A case-sensitive match left those
    # sessions classified as a plain shell, so the sidebar kept the terminal avatar.
    assert classify_agent("Claude") == "claude"
    assert classify_agent("/Users/x/.local/bin/Claude --model opus") == "claude"
    assert classify_agent("Codex") == "codex"


def test_classify_pi_including_its_node_shebang_process():
    assert classify_agent("pi --model openai/gpt") == "pi"
    assert classify_agent("/opt/homebrew/bin/PI") == "pi"
    assert classify_agent("/opt/homebrew/bin/node /opt/homebrew/bin/pi --model openai/gpt") == "pi"
    assert classify_agent("node worker.js") == "shell"


def test_session_info_json_is_camel_case_and_drops_job_pid():
    # Neither the process id nor the transcript's path is sent.
    s = SessionInfo("s1", "w1", 0, "t1", None, "claude", "working", "✳ Claude Code", "/repo", 4242,
                    agent_cwd="/repo/.worktrees/x", transcript="/p/c.jsonl",
                    stopped_on=StoppedOn("rate_limit", 1793017200, at=1002.0))
    assert s.to_json() == {
        "sessionId": "s1", "windowId": "w1", "tabIndex": 0, "taskId": "t1", "projectId": None,
        "agent": "claude",
        "state": "working", "statusDetail": None, "cwd": "/repo",
        "agentCwd": "/repo/.worktrees/x", "active": False, "contextPercent": None, "contextTokens": None,
        "conversationId": None, "terminalId": None, "tabKey": None, "work": [],
        "turn": None, "parentJob": None, "jobs": None, "jobsFrom": None, "yourPrompt": None,
        "stoppedOn": {"error": "rate_limit", "resetsAt": 1793017200},
        "testActivity": None,
    }


def test_session_json_omits_unused_metadata():
    session = SessionInfo("s1", "w1", 0, None, None, "claude", "idle", "Claude", "/wt", 1)
    assert not {"model", "reasoning", "title", "subagentsWrittenAt", "slashCommands"} & session.to_json().keys()


def test_usage_json():
    u = Usage(UsageWindow(23, 1790172996), None, None, 1789568196)
    assert u.to_json() == {"fiveHour": {"usedPercent": 23, "resetsAt": 1790172996}, "sevenDay": None, "spend": None,
                           "updatedAt": 1789568196, "retrievalFailure": None}


def test_display_labels_do_not_replace_raw_work_or_its_readiness():
    from aitermd.models import BackgroundJob, work_items
    from tests.builders import without_runs
    session = SessionInfo("s", "w", 0, None, None, "claude", "done", "", "/wt", 1)
    session.stop_work = (BackgroundJob("shell", "scripts/test.sh", task_id="gate", display_label="Run the gate"),)
    session.shown_shells = (BackgroundJob("shell", "scripts/test.sh", task_id="gate"),)
    session.shown_subagents = (BackgroundJob("subagent", "default", agent_id="child", display_label="Review checkout"),)
    assert without_runs(item.to_json() for item in work_items(session)) == [
        {"kind": "shell", "text": "scripts/test.sh", "holdsTurn": True, "idle": False, "displayLabel": "Run the gate"},
        {"kind": "subagent", "text": "default", "holdsTurn": False, "idle": False, "displayLabel": "Review checkout"},
    ]
    session.stop_work = ()
    assert work_items(session)[0].text == "default"
    assert not work_items(session)[0].holds_turn


@pytest.mark.parametrize("module", [
    "aitermd.usage", "aitermd.screens", "aitermd.status", "aitermd.sessions", "aitermd.connection",
])
def test_leaf_daemon_modules_import_cleanly_as_first_import(module: str):
    """Importing `agents.harnesses` must never eagerly import adapter modules and form a cycle."""
    result = subprocess.run([sys.executable, "-c", f"import {module}"], capture_output=True, text=True)
    assert result.returncode == 0, result.stderr


def test_a_parent_listing_keeps_its_hold_and_the_child_command_is_shown_only_once():
    from aitermd.models import BackgroundJob, JobRun, work_items
    session = SessionInfo("s", "w", 0, None, None, "claude", "done", "", "/wt", 1)
    session.stop_work = (BackgroundJob("shell", "sleep 60", task_id="a"),)
    session.jobs = tuple(JobRun(key, "shell", "sleep 60", 5, label="Wait", owner=("agent", 1),
                                owner_label="Watch") for key in ("a", "b"))
    assert [(i.id, i.holds_turn, i.owner_label, i.display_label) for i in work_items(session)] == [
        ("a", True, "Watch", "Wait"), ("b", False, "Watch", "Wait")]


def test_completion_in_the_child_also_retires_a_duplicate_display_only_parent_shell():
    from aitermd.models import BackgroundJob, JobRun, work_items
    session = SessionInfo("s", "w", 0, None, None, "claude", "working", "", "/wt", 1)
    session.shown_shells = tuple(BackgroundJob("shell", "sleep 60", task_id=key) for key in ("a", "b"))
    session.jobs = session.child_shells = (JobRun("a", "shell", "sleep 60", 110, owner=("x", 109),
                                                 changes=(("done", 120),)),)
    [remaining] = work_items(session)
    assert remaining.text == "sleep 60"
