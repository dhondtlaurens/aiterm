"""Antigravity's hook posts: the payload its hooks get on stdin, which AiTerm's hook script posts as it is."""
from types import SimpleNamespace

import pytest

from aitermd.agents.agy import AgyPost, parse_agy_hook, trust_screens, agy_turn, turns
from aitermd.agents.harnesses import classify_agent
from aitermd.models import ITERM_SESSION_FIELD
from aitermd.screens import shows_trust_prompt

# Captured from agy 1.5.18 (docs/research/2026-11-26-antigravity-cli.md), paths shortened.
BASE = {
    "artifactDirectoryPath": "/Users/me/.gemini/antigravity-cli/brain/c62469da",
    "conversationId": "c62469da-98ce-4672-be18-99a728393ddb",
    "cwd": "/repo/wt",
    "lastUserInput": "Reply with exactly the word PONG and nothing else.",
    "modelName": "gemini-3.8-flash-low",
    "transcriptPath": "/Users/me/.gemini/antigravity-cli/brain/c62469da/.system_generated/logs/transcript_full.jsonl",
    "workspacePaths": ["/repo/wt"],
    ITERM_SESSION_FIELD: "w0t0p0:ABC",
}


@pytest.mark.parametrize("name,kind", [
    ("SessionStart", "sessionStart"),
    ("PreInvocation", "working"),
    ("Stop", "done"),
    # Each model call of a turn is bracketed by both; only the first says the turn started.
    ("PostInvocation", None),
])
def test_agy_hook_mapping(name, kind):
    event = parse_agy_hook({**BASE, "hookEventName": name})
    assert event is not None
    assert (event.agent, event.kind, event.explicit) == ("agy", kind, name == "Stop")
    assert event.session_id == "c62469da-98ce-4672-be18-99a728393ddb"
    assert event.cwd == "/repo/wt"
    assert event.iterm_session_id == "w0t0p0:ABC"
    assert event.transcript == BASE["transcriptPath"]


def test_a_stop_that_ended_on_an_error_or_a_cancel_still_ends_the_turn():
    for reason in ("ERROR", "USER_CANCELED", "NO_TOOL_CALL"):
        event = parse_agy_hook({**BASE, "hookEventName": "Stop", "terminationReason": reason, "fullyIdle": True})
        assert event is not None and event.kind == "done"


@pytest.mark.parametrize("payload", [
    None, [], {}, {"hookEventName": "PreToolUse", "conversationId": "c"}, {"hookEventName": 3},
])
def test_what_is_not_an_agy_lifecycle_post_is_nothing(payload):
    assert parse_agy_hook(payload) is None


def test_the_cli_is_recognised_by_its_binary():
    assert classify_agent("/Users/me/.local/bin/agy --model gemini-4-neon-high") == "agy"


def test_its_trust_dialog_is_read_from_the_screen():
    screen = ("Accessing workspace:\n/repo/wt\nDo you trust the contents of this project?\n"
              "Antigravity CLI requires permission to read, edit, and execute files here.\n"
              "> Yes, I trust this folder\n  No, exit\n")
    assert shows_trust_prompt("agy", screen)
    assert not shows_trust_prompt("agy", "> Reply with exactly the word PONG\n")


def test_only_an_agy_tab_that_has_not_spoken_yet_or_shows_the_dialog_is_read_for_it():
    """Its hooks speak first with the first prompt: until then a quiet idle tab may be held by the dialog."""
    def tab(sid, agent="agy", pid=10, conversation=None, state="idle"):
        return SimpleNamespace(session_id=sid, agent=agent, job_pid=pid, conversation_id=conversation, state=state)
    status = SimpleNamespace(showing_trust_prompt=lambda sid: sid == "held")
    tabs = [tab("quiet"), tab("spoken", conversation="c"), tab("busy", state="working"), tab("no-process", pid=None),
            tab("codex", agent="codex"), tab("held", conversation="c", state="needsInput")]
    assert trust_screens(status, tabs) == ["quiet", "held"]


# -- the status line ------------------------------------------------------------------------------
from aitermd.agents.agy import parse_agy_statusline  # noqa: E402

# Captured from agy 1.5.18's statusLine stdin, trimmed.
TICK = {
    "cwd": "/repo/wt", "session_id": BASE["conversationId"], "conversation_id": BASE["conversationId"],
    # The status line names the desktop app's folder here, which derive_agy_transcript maps to the CLI's.
    "transcript_path": f"/Users/me/.gemini/antigravity/brain/{BASE['conversationId']}/.system_generated/logs/transcript.jsonl",
    "model": {"id": "Gemini 3.8 Flash (Low)", "display_name": "Gemini 3.8 Flash (Low)", "effort": "low"},
    "version": "1.5.18",
    "context_window": {"total_input_tokens": 14092, "context_window_size": 1048576,
                       "used_percentage": 1.3439178466796875, "remaining_percentage": 98.656},
    "agent_state": "idle",
    ITERM_SESSION_FIELD: "w0t0p0:ABC",
}


@pytest.mark.parametrize("fields,state", [
    ({"agent_state": "working"}, "working"),
    ({"agent_state": "tool_use"}, "working"),
    ({"agent_state": "reviewing"}, "working"),
    ({"agent_state": "tool_use", "tool_confirmation_pending": True}, "needsInput"),
    ({"agent_state": "idle"}, "done"),
    # Starting up, signing in or failing says nothing of a turn.
    ({"agent_state": "authenticating"}, None),
    ({"agent_state": "initializing"}, None),
    ({"agent_state": "error"}, None),
    ({"agent_state": 3}, None),
])
def test_the_status_line_says_what_the_turn_is_doing(fields, state):
    tick = parse_agy_statusline({**TICK, **fields}, 1000)
    assert tick.state == state


def test_the_status_line_names_the_conversation_its_context_and_its_tab():
    tick = parse_agy_statusline(TICK, 1000)
    assert (tick.session_id, tick.cwd, tick.iterm_session_id) == (BASE["conversationId"], "/repo/wt", "w0t0p0:ABC")
    # The CLI's own version: what a delivery-check pass is written for.
    assert tick.version == "1.5.18"
    assert tick.context_percent == 1
    assert tick.usage is None
    assert tick.transcript == (
        f"/Users/me/.gemini/antigravity-cli/brain/{BASE['conversationId']}/.system_generated/logs/transcript_full.jsonl"
    )
    # Before the first conversation starts it names none.
    empty = parse_agy_statusline({**TICK, "conversation_id": "", "session_id": ""}, 1000)
    assert empty.session_id is None and empty.transcript is None



# -- the status line's quota ----------------------------------------------------------------------
from aitermd.agents.agy import parse_agy_quota  # noqa: E402
from aitermd.models import Usage, UsageWindow  # noqa: E402

WEEK_RESET, FIVE_HOUR_RESET = 1796902176, 1796315376  # 2026-12-10T11:29:36Z, 2026-12-03T16:29:36Z

# Captured from agy 1.5.23's statusLine stdin on a subscription account, one low-model prompt into the Gemini windows.
QUOTA = {
    "3p-5h": {"remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z", "reset_in_seconds": 0},
    "3p-weekly": {"remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z", "reset_in_seconds": 0},
    "gemini-5h": {"remaining_fraction": 0.99988085, "reset_time": "2026-12-03T16:29:36Z", "reset_in_seconds": 17930},
    "gemini-weekly": {"remaining_fraction": 0.99997026, "reset_time": "2026-12-10T11:29:36Z", "reset_in_seconds": 604730},
}


def test_the_gemini_group_is_the_accounts_usage():
    assert parse_agy_quota(QUOTA, 1000) == Usage(UsageWindow(0, FIVE_HOUR_RESET), UsageWindow(0, WEEK_RESET), None, 1000)


def test_the_used_part_is_what_remains_taken_from_the_whole():
    quota = {**QUOTA, "gemini-weekly": {**QUOTA["gemini-weekly"], "remaining_fraction": 0.39}}
    assert parse_agy_quota(quota, 1000).seven_day == UsageWindow(61, WEEK_RESET)


def test_an_unused_window_has_no_reset_time():
    # Before its first use a window's reset is now plus the window, moving on every tick: not a time it clears.
    quota = {**QUOTA, "gemini-5h": {"remaining_fraction": 1, "reset_time": "2026-12-03T16:30:02Z"}}
    assert parse_agy_quota(quota, 1000).five_hour == UsageWindow(0, None)


def test_the_status_line_carries_the_quota():
    assert parse_agy_statusline({**TICK, "quota": QUOTA}, 1000).usage == parse_agy_quota(QUOTA, 1000)


def test_a_used_up_window_leaves_its_fraction_out():
    # agy omits a zero `remaining_fraction` (omitempty): a bucket with a reset and no fraction has none left.
    quota = {**QUOTA, "gemini-5h": {"reset_time": "2026-12-03T16:29:36Z", "reset_in_seconds": 17930}}
    assert parse_agy_quota(quota, 1000).five_hour == UsageWindow(100, FIVE_HOUR_RESET)


@pytest.mark.parametrize("bucket", [
    {"remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"},
    {"remaining_fraction": 0.5, "reset_time": "soon"},
    {"remaining_fraction": 0.5},
    {"remaining_fraction": "half", "reset_time": "2026-12-03T16:29:36Z"},
    "gemini",
])
def test_a_bucket_that_names_no_window_is_none(bucket):
    assert parse_agy_quota({**QUOTA, "gemini-5h": bucket}, 1000).five_hour is None


@pytest.mark.parametrize("quota", [None, {}, [], {"3p-weekly": QUOTA["3p-weekly"]}])
def test_no_gemini_window_is_no_usage(quota):
    assert parse_agy_quota(quota, 1000) is None


class _Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


@pytest.fixture
def agy_hooks(tmp_path):
    from tests.test_hook_router import Hooks
    hooks = Hooks(tmp_path)
    clock = _Clock()
    hooks.status._clock = clock
    hooks.router.clock = clock
    hooks.clock = clock
    return hooks


def _hook(sid, name):
    return {**BASE, "hookEventName": name, ITERM_SESSION_FIELD: sid}


def _tick(sid, **fields):
    return {**TICK, ITERM_SESSION_FIELD: sid, **fields}


async def test_a_permission_prompt_holds_the_row_at_needs_input_until_it_is_answered(agy_hooks):
    [sid] = agy_hooks.tabs(("s1", "agy --model gemini-4-neon-high", 130))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    assert agy_hooks.state(sid) == "working"
    agy_hooks.clock.now += 5
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="tool_use", tool_confirmation_pending=True))
    assert agy_hooks.state(sid) == "needsInput"
    agy_hooks.clock.now += 5
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="tool_use"))
    assert agy_hooks.state(sid) == "working"


async def test_a_missed_stop_is_mended_by_the_idle_status_line(agy_hooks):
    [sid] = agy_hooks.tabs(("s1", "agy", 131))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 5
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle"))
    assert agy_hooks.state(sid) == "done"


async def test_a_session_found_idle_mid_turn_recovers_its_state_from_the_status_line(agy_hooks):
    # A restarted daemon finds every tab idle: an agy turn under way, or waiting on an approval, shows
    # again from its next status line, as Claude's file and Codex's spinner show theirs.
    [busy, asking] = agy_hooks.tabs(("s1", "agy", 132), ("s2", "agy", 137))
    await agy_hooks.post("/statusline/agy", _tick(busy, agent_state="working"))
    await agy_hooks.post("/statusline/agy", _tick(asking, agent_state="tool_use", tool_confirmation_pending=True))
    assert (agy_hooks.state(busy), agy_hooks.state(asking)) == ("working", "needsInput")
    # Idle and done readings of an idle tab change nothing.
    [quiet] = agy_hooks.tabs(("s3", "agy", 138))
    await agy_hooks.post("/statusline/agy", _tick(quiet, agent_state="idle"))
    assert agy_hooks.state(quiet) == "idle"


async def test_the_status_line_never_overrides_a_fresh_hook(agy_hooks):
    [sid] = agy_hooks.tabs(("s1", "agy", 132))
    # A status line that raced its Stop hook still says working: it is the moment before, and ignored.
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 5
    await agy_hooks.post("/hook/agy", _hook(sid, "Stop"))
    agy_hooks.clock.now += 0.3
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="tool_use", tool_confirmation_pending=True))
    assert agy_hooks.state(sid) == "done"


async def test_a_permission_prompt_right_after_a_model_call_still_says_needs_input(agy_hooks):
    # Its status line may report the waiting tool once and not again: within the settle window, a
    # needs-input reading is not the moment before a hook, since answering it takes the person longer.
    [sid] = agy_hooks.tabs(("s1", "agy", 133))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 0.3
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="tool_use", tool_confirmation_pending=True))
    assert agy_hooks.state(sid) == "needsInput"


async def test_the_status_line_records_the_tabs_cli_version(agy_hooks):
    [sid] = agy_hooks.tabs(("s1", "agy", 134))
    await agy_hooks.post("/statusline/agy", _tick(sid))
    assert agy_hooks.registry.get(sid).cli_version == "1.5.18"


# Screens as agy 1.5.18 draws them (docs/research/2026-11-26-antigravity-cli.md), trimmed.
RULE = "─" * 60
IDLE = f"probe-status\n{RULE}\n> Auto mode: edits & safe commands auto-approved (shift+tab to cycle)\n{RULE}\nprobe-status\n"
PERMISSION = (f"● Ran (touch asked.txt) (ctrl+o to expand)\n{RULE}\nRequesting permission for:\n touch asked.txt\n"
              "Run this command?\n> 1. Yes, run command\n 2. Yes, and always allow in this conversation for commands "
              "that start with 'touch'\n 4. No, cancel\n ↑/↓ Navigate · tab Amend · ctrl+g edit/expand command\n")
TRUST = ("Accessing workspace:\n/repo/wt\nDo you trust the contents of this project?\n"
         "Antigravity CLI requires permission to read, edit, and execute files here.\n> Yes, I trust this folder\n"
         "  No, exit\n ↑/↓ Navigate · enter Confirm\n")


def test_its_screens_are_read_for_delivery():
    from aitermd.screens import open_prompt, shows_input_box
    assert shows_input_box("agy", IDLE) and open_prompt("agy", IDLE) is None
    assert open_prompt("agy", PERMISSION) == "permission"
    assert open_prompt("agy", TRUST) == "startup"


async def test_a_turn_that_ends_within_the_settle_window_without_its_stop_is_ended_by_the_tick(agy_hooks):
    # The idle reading is held, not dropped: with no hook or newer reading after it, the tick applies it
    # once the window has passed, so a lost Stop cannot leave the row working.
    [sid] = agy_hooks.tabs(("s1", "agy", 135))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 0.4
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle"))
    assert agy_hooks.state(sid) == "working"
    assert agy_hooks.status.settle_held_ticks() == []
    agy_hooks.clock.now += 1.0
    assert agy_hooks.status.settle_held_ticks() == [sid]
    assert agy_hooks.state(sid) == "done"


async def test_a_held_reading_a_newer_reading_or_hook_replaced_is_never_applied(agy_hooks):
    # A stale idle reading lands after the hook that started the turn; the turn's own working reading
    # follows it, and the held idle is forgotten.
    [sid] = agy_hooks.tabs(("s1", "agy", 136))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 0.3
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle"))
    agy_hooks.clock.now += 0.3
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working"))
    agy_hooks.clock.now += 2
    assert agy_hooks.status.settle_held_ticks() == []
    assert agy_hooks.state(sid) == "working"
    # The same with a hook in place of the newer reading.
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 0.3
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle"))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 2
    assert agy_hooks.status.settle_held_ticks() == []
    assert agy_hooks.state(sid) == "working"


async def test_a_held_reading_never_revives_a_turn_the_person_has_since_seen(agy_hooks):
    # Stop, then the moment-before working reading lands and is held; the person opens the finished
    # row (done to idle) before the window passes. The held reading is of a row that has moved on.
    [sid] = agy_hooks.tabs(("s1", "agy", 139))
    await agy_hooks.post("/hook/agy", _hook(sid, "PreInvocation"))
    agy_hooks.clock.now += 5
    await agy_hooks.post("/hook/agy", _hook(sid, "Stop"))
    agy_hooks.clock.now += 0.2
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working"))
    agy_hooks.registry.set_state(sid, "idle")      # what seeing the done row does
    agy_hooks.clock.now += 2
    assert agy_hooks.status.settle_held_ticks() == []
    assert agy_hooks.state(sid) == "idle"


# -- background work: commands and subagents --------------------------------------------------------
import json  # noqa: E402

from aitermd.agents.agy import AgyTranscripts, background_plan, is_subagent_post  # noqa: E402
from aitermd.events import HookEvent  # noqa: E402
from aitermd.models import work_items  # noqa: E402

PARENT, CHILD = "dbc4da62-8b3e-4062-b9fb-043c40e7a74f", "2e0afd67-5d5a-45f0-a777-e6f3547e9e25"
TASK = f"{PARENT}/task-2"
LOGS = f"file:///Users/me/.gemini/antigravity-cli/brain/{PARENT}/.system_generated"

# The records agy 1.5.18 wrote for a backgrounded command, its end, a subagent's creation and its answer
# (docs/research/2026-11-26-antigravity-background-work.md), trimmed.
COMMAND_CALL = {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
                "created_at": "2026-11-26T13:51:30Z",
                "tool_calls": [{"name": "run_command", "args": {"CommandLine": "sleep 40; echo CHARLIE", "WaitMsBeforeAsync": 2000}}]}
COMMAND_RUNNING = {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-26T13:51:33Z",
                   "content": f"Created At: 2026-11-26T14:51:33+01:00\nTool is running as a background task with task id: {TASK}\n"
                              f"Task Description: sleep 40; echo CHARLIE\nTask logs are available at: {LOGS}/tasks/task-2.log"}
COMMAND_ENDED = {"step_index": 4, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-11-26T13:52:14Z",
                 "content": "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n"
                            f"[Message] timestamp=2026-11-26T13:52:14Z sender={TASK} priority=MESSAGE_PRIORITY_HIGH "
                            f"content=Task id \"{TASK}\" finished with result:\nCommand exited with code 0.\n\nCommand output:\n"
                            f"CHARLIE\r\n\nLog: {LOGS}/tasks/task-2.log\n</SYSTEM_MESSAGE>"}
SUBAGENT_CALL = {"step_index": 7, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-26T13:52:21Z",
                 "tool_calls": [{"name": "invoke_subagent", "args": {
                     "Prompt": "Run `sleep 30` using run_command, wait for it to finish, and then reply with the single word DELTA.",
                     "Role": "Sleep Worker", "TypeName": "self"}}]}
SUBAGENT_CREATED = {"step_index": 8, "source": "MODEL", "type": "GENERIC", "status": "DONE", "created_at": "2026-11-26T13:52:25Z",
                    "content": "Created At: 2026-11-26T14:52:25+01:00\nCompleted At: 2026-11-26T14:52:27+01:00\n"
                               "Created the following subagent:\n" + json.dumps({
                                   "conversationId": CHILD,
                                   "logAbsoluteUri": f"file:///Users/me/.gemini/antigravity-cli/brain/{CHILD}/.system_generated/logs/transcript.jsonl",
                                   "workspaceUris": ["file:///repo/wt"]}, indent=2)
                               + "\nThe subagent will send you a message when it has completed its task or requires guidance."}
SUBAGENT_ANSWERED = {"step_index": 4, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-11-26T13:55:05Z",
                     "content": "<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-26T13:55:05Z "
                                f"sender={CHILD} priority=MESSAGE_PRIORITY_HIGH content=DELTA\n</SYSTEM_MESSAGE>"}


def _write(path, *records, mode="a"):
    with open(path, mode, encoding="utf-8") as f:
        f.writelines(json.dumps(record) + "\n" for record in records)


def test_a_stop_says_whether_work_still_runs_and_each_post_carries_its_prompt():
    running = parse_agy_hook({**BASE, "hookEventName": "Stop", "fullyIdle": False})
    finished = parse_agy_hook({**BASE, "hookEventName": "Stop", "fullyIdle": True})
    assert (running.more_work, finished.more_work) == (True, False)
    assert parse_agy_hook({**BASE, "hookEventName": "PreInvocation"}).more_work is None
    assert parse_agy_hook({**BASE, "hookEventName": "SessionStart", "lastUserInput": ""}).native == AgyPost("")


@pytest.mark.parametrize("event,tab,child", [
    # A subagent's conversation speaks from its parent's tab, its start carrying no prompt.
    (("sessionStart", CHILD, ""), PARENT, True),
    (("working", CHILD, ""), PARENT, True),
    (("done", CHILD, ""), PARENT, True),
    # The tab's own conversation, and a new one of its own (its first, or after /clear) that starts with a prompt.
    (("working", PARENT, "Invoke one subagent"), PARENT, False),
    (("sessionStart", CHILD, "Fix the build"), PARENT, False),
    (("sessionStart", PARENT, "Fix the build"), None, False),
    (("working", PARENT, "Fix the build"), None, False),
    # A daemon restarted while a subagent works knows no conversation for the tab yet: the child's posts carry no
    # prompt, the parent's always do.
    (("working", CHILD, ""), None, True),
])
def test_a_post_of_another_conversation_is_a_subagents_unless_it_starts_one_with_a_prompt(event, tab, child):
    kind, conversation, said = event
    assert is_subagent_post(HookEvent("agy", kind, conversation, "/repo/wt", native=AgyPost(said)), tab) is child
    assert not is_subagent_post(HookEvent("claude", kind, conversation, "/repo/wt"), tab)


def test_the_status_line_counts_the_background_commands():
    # agy leaves the count out when it is zero.
    assert parse_agy_statusline(TICK, 1000).task_count == 0
    assert parse_agy_statusline({**TICK, "task_count": 2}, 1000).task_count == 2


def test_the_transcript_says_which_commands_run_and_which_subagents_were_created(tmp_path):
    path = tmp_path / "transcript_full.jsonl"
    _write(path, COMMAND_CALL, COMMAND_RUNNING)
    clock = _Clock()
    reader = AgyTranscripts(clock)
    reading = reader.read(str(path))
    # Each by when it was first read: agy writes the record as the command goes to the background.
    assert [(t.task_id, t.command, t.seen_at) for t in reading.tasks] == [(TASK, "sleep 40; echo CHARLIE", 1000.0)]
    clock.now += 30
    assert reader.read(str(path)).tasks[0].seen_at == 1000.0
    # Read on from where it stopped: the command's end, then a subagent.
    _write(path, COMMAND_ENDED, SUBAGENT_CALL, SUBAGENT_CREATED)
    reading = reader.read(str(path))
    assert reading.tasks == ()
    assert [(s.conversation, s.role) for s in reading.subagents] == [(CHILD, "Sleep Worker")]
    assert reading.subagents[0].prompt.startswith("Run `sleep 30` using run_command")
    # A line still being written waits for its end.
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(COMMAND_RUNNING)[:40])
    assert reader.read(str(path)).tasks == ()
    # A file written anew is read from its start.
    _write(path, COMMAND_RUNNING, mode="w")
    assert [t.task_id for t in reader.read(str(path)).tasks] == [TASK]
    assert reader.read(str(tmp_path / "missing.jsonl")) is None


def _post(sid, name, conversation=PARENT, transcript=None, said="Run it in the background", **fields):
    return {**BASE, "hookEventName": name, ITERM_SESSION_FIELD: sid, "conversationId": conversation,
            "lastUserInput": said, "transcriptPath": str(transcript or "/nowhere.jsonl"), **fields}


def _work(hooks, sid):
    return [(item.kind, item.text, item.holds_turn) for item in work_items(hooks.registry.get(sid))]


async def test_a_command_left_running_in_the_background_holds_the_turn_until_its_end_wakes_the_tab(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy --model gemini-4-neon-high", 140))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "done"
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]
    # Its end is a message to the conversation, which starts a turn of its own.
    _write(transcript, COMMAND_ENDED)
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("working", [])
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=True))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


async def test_a_stop_with_nothing_left_running_reads_no_work(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    [sid] = agy_hooks.tabs(("s1", "agy", 141))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=True))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


async def test_a_subagent_is_a_child_of_its_parents_tab_and_never_takes_the_tab_over(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    child_transcript = tmp_path / "child.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 142))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, SUBAGENT_CALL, SUBAGENT_CREATED)

    def child(name, **fields):
        return _post(sid, name, conversation=CHILD, transcript=child_transcript, said="", **fields)

    await agy_hooks.post("/hook/agy", child("SessionStart"))
    await agy_hooks.post("/hook/agy", child("PreInvocation"))
    tab = agy_hooks.registry.get(sid)
    assert (tab.conversation_id, tab.transcript) == (PARENT, str(transcript))
    assert agy_hooks.state(sid) == "working"
    # The parent's turn ends while its child works: it waits on the child, as Claude's does.
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "working"
    assert [(i.kind, i.display_label) for i in work_items(agy_hooks.registry.get(sid))] == [("subagent", "Sleep Worker")]
    # The child's own command keeps it alive; its turns never move the tab's.
    await agy_hooks.post("/hook/agy", child("Stop", fullyIdle=False))
    await agy_hooks.post("/hook/agy", child("PreInvocation"))
    assert agy_hooks.state(sid) == "working"
    # Its answer wakes the parent, whose Stop comes before the child's last (agy 1.5.18 says fullyIdle false there).
    _write(transcript, SUBAGENT_ANSWERED)
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "working"
    await agy_hooks.post("/hook/agy", child("Stop", fullyIdle=True))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])
    assert agy_hooks.registry.get(sid).conversation_id == PARENT


async def test_a_new_conversation_of_the_tabs_own_still_takes_the_tab(agy_hooks):
    [sid] = agy_hooks.tabs(("s1", "agy", 143))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart"))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", fullyIdle=True))
    # /clear, then a prompt: agy's hooks speak with the prompt.
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=CHILD, said="Start over"))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", conversation=CHILD, said="Start over"))
    assert (agy_hooks.registry.get(sid).conversation_id, agy_hooks.state(sid)) == (CHILD, "working")


def _read(hooks, sid):
    """The tick's Antigravity read of the tab, applied."""
    plan = background_plan(hooks.status, hooks.adapters["agy"].transcripts, [hooks.registry.get(sid)])
    return plan.apply(plan.read())


async def test_a_status_line_that_stops_counting_ends_the_commands_it_counted(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 144))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    # It counts a command seconds after the command went to the background: none counted yet ends nothing.
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    _read(agy_hooks, sid)
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT))
    agy_hooks.clock.now += 6
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT, task_count=1))
    agy_hooks.clock.now += 5
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]
    # Killed, say: no message ends it in the transcript, but the count does.
    agy_hooks.clock.now += 5
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])
    # And the transcript, read again, does not bring it back.
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == []


async def test_a_command_that_went_to_the_background_after_the_last_count_outlives_a_zero_count(agy_hooks, tmp_path):
    """Command B starts while A runs, and goes to the background only after A's last count and A's end: the reading
    that counts none ends A, never B."""
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 146))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    first = {**COMMAND_RUNNING, "content": COMMAND_RUNNING["content"].replace(TASK, f"{PARENT}/task-1")}
    _write(transcript, first)
    _read(agy_hooks, sid)
    agy_hooks.clock.now += 10
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT, task_count=1))
    agy_hooks.clock.now += 1
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT))
    agy_hooks.clock.now += 3
    _write(transcript, COMMAND_RUNNING)
    _read(agy_hooks, sid)
    agy_hooks.clock.now += 1
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]
    assert [job.task_id for job in agy_hooks.registry.get(sid).stop_work] == [TASK]


async def test_a_daemon_restarted_while_a_subagent_works_binds_the_tab_to_the_parent(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 147))
    assert agy_hooks.registry.get(sid).conversation_id is None
    child = {"conversation": CHILD, "transcript": tmp_path / "child.jsonl", "said": ""}
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", **child))
    assert agy_hooks.registry.get(sid).conversation_id is None
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    assert agy_hooks.registry.get(sid).conversation_id == PARENT
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "working"
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", fullyIdle=True, **child))
    assert (agy_hooks.state(sid), agy_hooks.registry.get(sid).conversation_id) == ("done", PARENT)


async def test_a_command_shows_while_the_turn_works_and_leaves_once_it_ended(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 145))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)

    def tick():
        return _read(agy_hooks, sid)

    assert tick() == [sid]
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("working", [("shell", "sleep 40; echo CHARLIE", False)])
    # The turn stops, the command ends, its message wakes the tab and the tab stops again, all between two ticks.
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    _write(transcript, COMMAND_ENDED)
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=True))
    tick()
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


async def test_a_command_counted_soon_after_it_was_seen_still_ends_with_a_later_zero_count(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 148))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, COMMAND_RUNNING)
    _read(agy_hooks, sid)
    agy_hooks.clock.now += 3
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT, task_count=1))
    agy_hooks.clock.now += 1
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]
    agy_hooks.clock.now += 60
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


async def test_a_listed_command_whose_end_is_in_the_transcript_leaves_the_stops_work_on_the_tick(agy_hooks, tmp_path):
    # Its end normally starts a turn; should that turn's hook be lost, the tick still ends it,
    # and a second tick never recreates a generic fallback hold.
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 149))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, COMMAND_RUNNING)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]
    _write(transcript, COMMAND_ENDED)
    _read(agy_hooks, sid)
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])
    _read(agy_hooks, sid)
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


def test_a_subagent_launch_that_failed_never_names_the_next_one(tmp_path):
    path = tmp_path / "transcript_full.jsonl"
    failed = {**SUBAGENT_CALL, "step_index": 5, "tool_calls": [{"name": "invoke_subagent", "args": {
        "Prompt": "Review the API changes.", "Role": "Reviewer", "TypeName": "self"}}]}
    _write(path, failed, {"step_index": 6, "source": "MODEL", "type": "GENERIC", "status": "ERROR",
                          "content": "invoke_subagent failed"}, SUBAGENT_CALL, SUBAGENT_CREATED)
    [child] = AgyTranscripts().read(str(path)).subagents
    assert (child.conversation, child.role) == (CHILD, "Sleep Worker")


def test_the_status_line_lists_running_subagents_and_derives_the_cli_transcript(monkeypatch, tmp_path):
    from aitermd.agents.agy import derive_agy_transcript
    assert parse_agy_statusline(TICK, 1000).running_subagents == ()
    running = parse_agy_statusline({**TICK, "subagents": [
        {"name": "self", "role": "Sleep Task Runner", "status": "running"},
        {"name": "self", "role": "Finished helper", "status": "completed"},
        {"name": "research", "status": "running"},
    ]}, 1000)
    assert running.running_subagents == ("Sleep Task Runner", "research")
    # Maps the desktop-app path the status line sends into the CLI's own folder and full transcript.
    assert derive_agy_transcript(
        "c62469da",
        "/Users/me/.gemini/antigravity/brain/c62469da/.system_generated/logs/transcript.jsonl",
    ) == "/Users/me/.gemini/antigravity-cli/brain/c62469da/.system_generated/logs/transcript_full.jsonl"
    # Falls back to ~/.gemini/antigravity-cli when no matching status-line path is present.
    monkeypatch.setenv("HOME", str(tmp_path))
    assert derive_agy_transcript("c62469da", None) == str(
        tmp_path / ".gemini/antigravity-cli/brain/c62469da/.system_generated/logs/transcript_full.jsonl"
    )
    assert derive_agy_transcript(None, None) is None
    assert derive_agy_transcript("../escape", None) is None


def test_classify_agy_post_distinguishes_own_subagent_and_foreign_nested_sessions():
    from aitermd.agents.agy import classify_agy_post
    nested = "99999999-1111-2222-3333-444444444444"
    # Subagents carry an empty prompt or a conversation already counted as a child.
    assert classify_agy_post(HookEvent("agy", "sessionStart", CHILD, "/repo", native=AgyPost("")), PARENT) == "subagent"
    assert classify_agy_post(
        HookEvent("agy", "working", CHILD, "/repo", native=AgyPost("prompt")), PARENT, known_children={CHILD}
    ) == "subagent"
    # When status line names the tab's conversation, any other prompted SessionStart (nested agy -p or workflow agent) is foreign.
    assert classify_agy_post(
        HookEvent("agy", "sessionStart", nested, "/repo", native=AgyPost("Run git status")),
        PARENT, statusline_conversation=PARENT,
    ) == "foreign"
    assert classify_agy_post(
        HookEvent("agy", "done", nested, "/repo", native=AgyPost("Run git status")),
        PARENT, statusline_conversation=PARENT,
    ) == "foreign"
    # Once status line switches to a new conversation (/clear), its hooks are own.
    assert classify_agy_post(
        HookEvent("agy", "sessionStart", nested, "/repo", native=AgyPost("Start fresh")),
        PARENT, statusline_conversation=nested,
    ) == "own"
    # Without status line yet: an unbound tab still accepts the parent's hook; a busy bound tab rejects foreign SessionStart.
    assert classify_agy_post(HookEvent("agy", "working", PARENT, "/repo", native=AgyPost("Run it")), None, tab_busy=True) == "own"
    assert classify_agy_post(
        HookEvent("agy", "sessionStart", nested, "/repo", native=AgyPost("probe")), PARENT, tab_busy=True
    ) == "foreign"
    assert classify_agy_post(
        HookEvent("agy", "sessionStart", nested, "/repo", native=AgyPost("Start over")), PARENT, tab_busy=False
    ) == "own"


def test_the_transcript_handles_timers_workflows_cancellations_and_daemons(tmp_path):
    """Probed against agy 1.5.24 (docs/research/2026-12-04-agy-background-work.md)."""
    path = tmp_path / "transcript_full.jsonl"
    reader = AgyTranscripts()

    # 1. One-shot timer starts as kind='task' and ends on its prompt SYSTEM_MESSAGE (no 'finished' text).
    timer_id = f"{PARENT}/task-2"
    _write(
        path,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [{"name": "schedule", "args": {"DurationSeconds": 8, "Prompt": "Reply with only TIMER_DONE"}}]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Created At: 2026-12-04T09:51:50+01:00\nTool is running as a background task with task id: {timer_id}\n"
                    "Task Description: Timer: 8s, Prompt: Reply with only TIMER_DONE\n"},
    )
    [timer] = reader.read(str(path)).tasks
    assert (timer.task_id, timer.kind, timer.is_daemon, timer.one_shot_timer) == (timer_id, "task", False, True)
    _write(
        path,
        {"step_index": 4, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": f"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T08:52:00Z sender={timer_id} "
                    "priority=MESSAGE_PRIORITY_HIGH content=Reply with only TIMER_DONE\n</SYSTEM_MESSAGE>"},
    )
    assert reader.read(str(path)).tasks == ()

    # 2. Workflow starts as kind='agent', non-daemon, and ends on 'finished'.
    wf_id = f"{PARENT}/task-5"
    _write(
        path,
        {"step_index": 5, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [{"name": "run_workflow", "args": {"Description": "Probe workflow", "WaitMsBeforeAsync": 0}}]},
        {"step_index": 6, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {wf_id}\nTask Description: Probe workflow\n"},
    )
    [wf] = reader.read(str(path)).tasks
    assert (wf.task_id, wf.kind, wf.command, wf.is_daemon) == (wf_id, "agent", "Probe workflow", False)
    _write(
        path,
        {"step_index": 7, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": (
             f'<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T08:57:04Z sender={wf_id} '
             f'priority=MESSAGE_PRIORITY_HIGH content=Task id "{wf_id}" finished with result:\n'
             "Workflow completed.\n</SYSTEM_MESSAGE>"
         )},
    )
    assert reader.read(str(path)).tasks == ()

    # 3. Parallel IsDaemon command + IsDaemon cron + non-daemon command; killed via GENERIC cancelled / SYSTEM_MESSAGE canceled.
    daemon_cmd, daemon_cron, normal_cmd = f"{PARENT}/task-23", f"{PARENT}/task-24", f"{PARENT}/task-25"
    _write(
        path,
        {"step_index": 22, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [
             {"name": "run_command", "args": {"CommandLine": "sleep 60", "IsDaemon": True, "WaitMsBeforeAsync": 500}},
             {"name": "schedule", "args": {"CronExpression": "*/5 * * * *", "IsDaemon": True, "Prompt": "tick"}},
             {"name": "run_command", "args": {"CommandLine": "pytest -q", "WaitMsBeforeAsync": 500}},
         ]},
        {"step_index": 23, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {daemon_cmd}\nTask Description: sleep 60\n"},
        {"step_index": 24, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": (
             f"Tool is running as a background task with task id: {daemon_cron}\n"
             "Task Description: Cron: */5 * * * *, Prompt: tick\n"
         )},
        {"step_index": 25, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {normal_cmd}\nTask Description: pytest -q\n"},
    )
    tasks = {t.task_id: (t.kind, t.is_daemon, t.one_shot_timer) for t in reader.read(str(path)).tasks}
    assert tasks == {
        daemon_cmd: ("shell", True, False),
        daemon_cron: ("task", True, False),
        normal_cmd: ("shell", False, False),
    }
    # A progress nudge or cron tick does NOT end a non-timer task.
    _write(
        path,
        {"step_index": 26, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": f"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T08:54:00Z sender={normal_cmd} "
                    "priority=MESSAGE_PRIORITY_HIGH content=Background command is still running after 300s: pytest -q\n</SYSTEM_MESSAGE>"},
        {"step_index": 27, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": f"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T08:55:00Z sender={daemon_cron} "
                    "priority=MESSAGE_PRIORITY_HIGH content=tick\n</SYSTEM_MESSAGE>"},
    )
    assert {t.task_id for t in reader.read(str(path)).tasks} == {daemon_cmd, daemon_cron, normal_cmd}
    # Cancelled cron emits ONLY GENERIC DONE; cancelled command emits GENERIC DONE and/or 'was canceled'.
    _write(
        path,
        {"step_index": 30, "source": "MODEL", "type": "GENERIC", "status": "DONE",
         "content": f'Created At: 2026-12-04T09:54:26+01:00\nTask "{daemon_cron}" cancelled.'},
        {"step_index": 31, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": (
             f'<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T08:54:26Z sender={daemon_cmd} '
             f'priority=MESSAGE_PRIORITY_LOW content=Task id "{daemon_cmd}" was canceled with result:\n'
             "Tool execution was canceled\n</SYSTEM_MESSAGE>"
         )},
    )
    assert [t.task_id for t in reader.read(str(path)).tasks] == [normal_cmd]


async def test_nested_agy_p_and_workflow_child_hooks_never_hijack_the_parent_tab(agy_hooks, tmp_path):
    """Probed in live session 94e45ad7 and agy 1.5.24 workflow probe: nested `agy -p` and workflow `agent()`
    fire SessionStart with non-empty `lastUserInput` and Stop(fullyIdle=True) while the parent's task runs."""
    parent_transcript = tmp_path / "parent.jsonl"
    nested_transcript = tmp_path / "nested.jsonl"
    nested_conv = "ca60a98c-6120-4e8c-a94a-6d4e80000001"
    [sid] = agy_hooks.tabs(("s1", "agy --model gemini-4-neon-high", 150))

    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=parent_transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=parent_transcript))
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT, task_count=1))
    _write(parent_transcript, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=parent_transcript, fullyIdle=False))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [("shell", "sleep 40; echo CHARLIE", True)])

    # Nested `agy -p` or workflow child fires SessionStart/PreInvocation/Stop with a prompt on the same tab.
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=nested_conv,
                                            transcript=nested_transcript, said="Reply with only WF_AGENT_OK"))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", conversation=nested_conv,
                                            transcript=nested_transcript, said="Reply with only WF_AGENT_OK"))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=nested_conv,
                                            transcript=nested_transcript, said="Reply with only WF_AGENT_OK",
                                            fullyIdle=True))

    tab = agy_hooks.registry.get(sid)
    assert (tab.conversation_id, tab.transcript) == (PARENT, str(parent_transcript))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [("shell", "sleep 40; echo CHARLIE", True)])

    # When the parent wakes up and later ends with another background task, it is STILL treated as the parent.
    _write(parent_transcript, COMMAND_ENDED)
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=parent_transcript))
    assert agy_hooks.state(sid) == "working"
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=parent_transcript, fullyIdle=True))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


async def test_clear_status_line_switches_conversation_and_transcript_together_before_session_start(agy_hooks, tmp_path):
    """On `/clear` (posts.jsonl:82), status line switches conversation_id three posts before SessionStart.
    A tick in between must never read the old conversation's transcript or keep its stop_work."""
    home = tmp_path / "home"
    old_transcript = home / ".gemini/antigravity-cli/brain" / PARENT / ".system_generated/logs/transcript_full.jsonl"
    old_transcript.parent.mkdir(parents=True)
    new_conv = "e2382ee1-7249-4f97-a4d5-95c3cc6d4ea3"
    new_transcript = home / ".gemini/antigravity-cli/brain" / new_conv / ".system_generated/logs/transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 151))

    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=old_transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=old_transcript))
    _write(old_transcript, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=old_transcript, fullyIdle=False))
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]

    # Status line publishes /clear's new conversation_id with the desktop-app transcript_path.
    reported = f"{home}/.gemini/antigravity/brain/{new_conv}/.system_generated/logs/transcript.jsonl"
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=new_conv,
                                                  session_id=new_conv, transcript_path=reported))
    tab = agy_hooks.registry.get(sid)
    assert tab.conversation_id == new_conv
    assert tab.transcript == str(new_transcript)
    assert _work(agy_hooks, sid) == []
    # A tick between /clear and the next SessionStart reads the new (non-existent) transcript, never the old one.
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == []
    # Then SessionStart arrives for the new conversation cleanly.
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=new_conv,
                                            transcript=new_transcript, said="Reply with ECHO."))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", conversation=new_conv,
                                            transcript=new_transcript, said="Reply with ECHO."))
    assert (agy_hooks.registry.get(sid).conversation_id, agy_hooks.state(sid)) == (new_conv, "working")


async def test_adopted_agy_tab_recovers_background_work_from_status_line_and_upgrades_from_transcript(agy_hooks, tmp_path):
    """Daemon restarts while agy sits idle waiting on a background task (94e45ad7 at 09:31):
    when the derived transcript is not yet readable, the first status-line post holds the fallback and the next tick
    replaces it with the real task name; when readable immediately, it resolves the named task (or clears an IsDaemon
    task to display-only) on the first post."""
    home = tmp_path / "home"
    transcript = home / ".gemini/antigravity-cli/brain" / PARENT / ".system_generated/logs/transcript_full.jsonl"
    reported = f"{home}/.gemini/antigravity/brain/{PARENT}/.system_generated/logs/transcript.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 152))

    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT,
                                                  session_id=PARENT, transcript_path=reported, task_count=1))
    assert agy_hooks.registry.get(sid).conversation_id == PARENT
    assert _work(agy_hooks, sid) == [("task", "Background task", True)]

    transcript.parent.mkdir(parents=True)
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]

    # Adopted tab running ONLY an IsDaemon server resolves immediately to display-only once its transcript is read.
    daemon_conv = "11111111-2222-3333-4444-555555555555"
    daemon_transcript = home / ".gemini/antigravity-cli/brain" / daemon_conv / ".system_generated/logs/transcript_full.jsonl"
    daemon_transcript.parent.mkdir(parents=True)
    _write(
        daemon_transcript,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [{"name": "run_command", "args": {"CommandLine": "npm run dev", "IsDaemon": True, "WaitMsBeforeAsync": 500}}]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {daemon_conv}/task-2\nTask Description: npm run dev\n"},
    )
    reported_daemon = f"{home}/.gemini/antigravity/brain/{daemon_conv}/.system_generated/logs/transcript.jsonl"
    [sid2] = agy_hooks.tabs(("s2", "agy", 153))
    await agy_hooks.post("/statusline/agy", _tick(sid2, agent_state="idle", conversation_id=daemon_conv,
                                                  session_id=daemon_conv, transcript_path=reported_daemon, task_count=1))
    # Dev server stays display-only on the card (holdsTurn=False), not holding the turn.
    assert _work(agy_hooks, sid2) == [("shell", "npm run dev", False)]


async def test_adopted_agy_tab_holds_running_subagent_from_status_line_until_completed(agy_hooks, tmp_path):
    [sid] = agy_hooks.tabs(("s1", "agy", 154))
    tf = tmp_path / "antigravity-cli" / "brain" / PARENT / ".system_generated" / "logs" / "transcript_full.jsonl"
    tf.parent.mkdir(parents=True)
    tf.write_text("", encoding="utf-8")
    reported = str(tmp_path / "antigravity" / "brain" / PARENT / ".system_generated" / "logs" / "transcript.jsonl")
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, transcript_path=reported,
        subagents=[{"name": "self", "role": "Sleep Task Runner", "status": "running"}],
    ))
    assert _work(agy_hooks, sid) == [("subagent", "Sleep Task Runner", True)]
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, transcript_path=reported,
        subagents=[{"name": "self", "role": "Sleep Task Runner", "status": "completed"}],
    ))
    assert _work(agy_hooks, sid) == []


async def test_is_daemon_tasks_do_not_hold_the_turn_when_stop_is_fully_idle(agy_hooks, tmp_path):
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 155))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(
        transcript,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [{"name": "run_command", "args": {"CommandLine": "npm run dev", "IsDaemon": True, "WaitMsBeforeAsync": 500}}]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {PARENT}/task-2\nTask Description: npm run dev\n"},
    )
    _read(agy_hooks, sid)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=True))
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, task_count=1))
    assert _work(agy_hooks, sid) == [("shell", "npm run dev", False)]


async def test_daemon_plus_unflushed_command_keeps_explicit_stop_fallback_until_resolved(agy_hooks, tmp_path):
    """An IsDaemon server is already in the transcript when a second command backgrounds and Stop(fullyIdle=False)
    arrives before the second record flushes (and while task_count lags at 1). The explicit Stop fallback must
    survive the tick read seeing only the daemon server, then upgrade once the second command flushes."""
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 156))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(
        transcript,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [{"name": "run_command", "args": {"CommandLine": "npm run dev", "IsDaemon": True, "WaitMsBeforeAsync": 500}}]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {PARENT}/task-2\nTask Description: npm run dev\n"},
    )
    _read(agy_hooks, sid)
    # Second command has not flushed yet, task_count still lags at 1, Stop explicitly says fullyIdle=False.
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert any(holds for _, _, holds in _work(agy_hooks, sid))
    assert ("task", "Background task", True) in _work(agy_hooks, sid)

    # Tick read still sees only the daemon server; status line still reports task_count=1 inside lag window.
    agy_hooks.clock.now += 2
    _read(agy_hooks, sid)
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, task_count=1))
    assert ("task", "Background task", True) in _work(agy_hooks, sid)

    # Once the second command flushes, the fallback upgrades to the named command.
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    _read(agy_hooks, sid)
    assert ("shell", "sleep 40; echo CHARLIE", True) in _work(agy_hooks, sid)
    assert ("task", "Background task", True) not in _work(agy_hooks, sid)


async def test_overlapping_commands_keep_second_command_holding_when_first_ends(agy_hooks, tmp_path):
    """Command A is visible at Stop(fullyIdle=False), command B flushes later, and A finishes while B still runs:
    B must be promoted into stop_work (holdsTurn=True), not downgraded to shown_shells."""
    transcript = tmp_path / "transcript_full.jsonl"
    task_a, task_b = f"{PARENT}/task-1", f"{PARENT}/task-2"
    [sid] = agy_hooks.tabs(("s1", "agy", 157))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    cmd_a = COMMAND_RUNNING["content"].replace(TASK, task_a).replace("sleep 40; echo CHARLIE", "sleep 10; echo A")
    cmd_b = COMMAND_RUNNING["content"].replace(TASK, task_b).replace("sleep 40; echo CHARLIE", "sleep 60; echo B")
    _write(transcript, {**COMMAND_RUNNING, "content": cmd_a})
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert _work(agy_hooks, sid) == [("shell", "sleep 10; echo A", True)]

    # Command B flushes and command A ends before any wake hook arrives.
    _write(
        transcript,
        {**COMMAND_RUNNING, "content": cmd_b},
        {**COMMAND_ENDED, "content": COMMAND_ENDED["content"].replace(TASK, task_a)},
    )
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == [("shell", "sleep 60; echo B", True)]


async def test_missed_stop_reads_transcript_and_holds_command_even_while_task_count_lags(agy_hooks, tmp_path):
    """When Stop is missed and status line reports idle while task_count still lags at 0 (both on a direct
    transition before any tick poll AND when settled via settle_held_ticks), live non-daemon tasks hold the turn."""
    # Case 1: direct status-line idle transition (>1s after hook) before any tick polled the new command.
    transcript = tmp_path / "t1.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 158))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    agy_hooks.clock.now += 2.0
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [("shell", "sleep 40; echo CHARLIE", True)])

    # Case 2: held idle tick settles after 1s while task_count still lags at 0 within AGY_COUNT_LAG_SECONDS.
    transcript2 = tmp_path / "t2.jsonl"
    [sid2] = agy_hooks.tabs(("s2", "agy", 159))
    await agy_hooks.post("/hook/agy", _post(sid2, "SessionStart", transcript=transcript2))
    await agy_hooks.post("/hook/agy", _post(sid2, "PreInvocation", transcript=transcript2))
    _write(transcript2, COMMAND_CALL, COMMAND_RUNNING)
    _read(agy_hooks, sid2)
    agy_hooks.clock.now += 0.4
    await agy_hooks.post("/statusline/agy", _tick(sid2, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    assert agy_hooks.state(sid2) == "working"
    agy_hooks.clock.now += 1.0
    assert agy_hooks.status.settle_held_ticks() == [sid2]
    assert (agy_hooks.state(sid2), _work(agy_hooks, sid2)) == ("done", [("shell", "sleep 40; echo CHARLIE", True)])


async def test_a_lost_child_stop_is_released_when_status_line_reports_no_running_subagents(agy_hooks, tmp_path):
    """If a subagent's final Stop is lost while its parent deferred done, a status-line update reporting
    subagents completed (past AGY_COUNT_LAG_SECONDS) releases the stale child and lands done."""
    transcript = tmp_path / "transcript_full.jsonl"
    child_transcript = tmp_path / "child.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 160))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, SUBAGENT_CALL, SUBAGENT_CREATED)
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=CHILD, transcript=child_transcript, said=""))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "working"

    # Inside the 5s lag window, an empty subagents list does not drop the fresh child yet.
    agy_hooks.clock.now += 2.0
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    assert agy_hooks.state(sid) == "working"

    # Past AGY_COUNT_LAG_SECONDS, status line saying completed releases the child and lands deferred done.
    agy_hooks.clock.now += 6.0
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT,
        subagents=[{"name": "self", "role": "Sleep Worker", "status": "completed"}],
    ))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [])


async def test_agy_state_known_requires_direct_status_line_not_nested_child_hooks(agy_hooks, tmp_path):
    """After restart, a nested agy -p / workflow child firing SessionStart + Stop(fullyIdle=True) on an unbound
    tab must not corroborate the tab's state; only a direct /statusline/agy state reading does."""
    nested_conv = "ca60a98c-6120-4e8c-a94a-6d4e80000099"
    [sid] = agy_hooks.tabs(("s1", "agy", 161))
    assert not turns(agy_hooks.status).state_known(sid)

    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=nested_conv,
                                            transcript=tmp_path / "nested.jsonl", said="WF_AGENT_OK"))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=nested_conv,
                                            transcript=tmp_path / "nested.jsonl", said="WF_AGENT_OK", fullyIdle=True))
    assert not turns(agy_hooks.status).state_known(sid)

    # Once the parent's interactive status line arrives, it rebinds to PARENT, marks state known, and restores hold.
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, task_count=1,
    ))
    assert turns(agy_hooks.status).state_known(sid)
    assert agy_hooks.registry.get(sid).conversation_id == PARENT
    assert _work(agy_hooks, sid) == [("task", "Background task", True)]


async def test_ask_question_surfaces_needs_input_across_statusline_idle_and_restart(agy_hooks, tmp_path):
    """Live agy 1.5.24 probe: when `ask_question` opens, agy writes PLANNER_RESPONSE(tool_calls=[ask_question])
    with no GENERIC answer yet, fires no Stop, and posts /statusline/agy with agent_state='idle' (without
    tool_confirmation_pending). AiTerm must surface needsInput on live turns, held ticks, and restart adoption."""
    transcript = tmp_path / "transcript_full.jsonl"
    ask_call = {
        "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
        "tool_calls": [
            {"name": "update_steps", "args": {"steps": []}},
            {"name": "ask_question", "args": {"questions": [{"question": "Pick one?", "options": ["A", "B"]}]}},
        ],
    }
    step_done = {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "DONE", "content": "OK"}
    ask_answered = {
        "step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "DONE",
        "content": "Created At: 2026-12-04T11:58:56+01:00\nCompleted At: 2026-12-04T12:05:11+01:00\nA1: A",
    }

    # 1. Pure reader: stays asking while sibling tool finishes, clears on answer / cancel / USER_INPUT.
    reader = AgyTranscripts(clock=lambda: 100.0)
    _write(transcript, ask_call, step_done)
    assert reader.read(str(transcript)).asking is True
    _write(transcript, ask_answered)
    assert reader.read(str(transcript)).asking is False

    # 2. Live turn: status line posting agent_state='idle' while ask_question is open lands needsInput, not done.
    live_transcript = tmp_path / "live.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 162))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=live_transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=live_transcript))
    _write(live_transcript, ask_call)
    # Held-tick path (inside 1s settle window): tick reads transcript, then settle lands needsInput.
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    _read(agy_hooks, sid)
    agy_hooks.clock.now += 2.0
    agy_hooks.status.settle_held_ticks()
    assert agy_hooks.state(sid) == "needsInput"

    # Subsequent idle status-line tick while still waiting keeps needsInput.
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    assert agy_hooks.state(sid) == "needsInput"

    # Answering writes GENERIC DONE and fires PreInvocation -> working; then Stop -> done.
    _write(live_transcript, step_done, ask_answered)
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=live_transcript))
    assert agy_hooks.state(sid) == "working"
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=live_transcript, fullyIdle=True))
    assert agy_hooks.state(sid) == "done"

    # 3. Restart adoption while ask_question is open: first idle status line reads transcript immediately
    # and lands needsInput BEFORE any tick poll runs.
    adopted_conv = "145686ec-b280-465d-998b-1aaa1891f01c"
    cli_tf = (tmp_path / "antigravity-cli" / "brain" / adopted_conv
              / ".system_generated" / "logs" / "transcript_full.jsonl")
    cli_tf.parent.mkdir(parents=True)
    _write(cli_tf, {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
                    "tool_calls": [{"name": "ask_question", "args": {}}]})
    reported = str(tmp_path / "antigravity" / "brain" / adopted_conv
                   / ".system_generated" / "logs" / "transcript.jsonl")
    [sid2] = agy_hooks.tabs(("s2", "agy", 163))
    turns(agy_hooks.status).process_changed(sid2)
    await agy_hooks.post("/statusline/agy", _tick(
        sid2, agent_state="idle", conversation_id=adopted_conv, session_id=adopted_conv,
        transcript_path=reported,
    ))
    assert agy_hooks.state(sid2) == "needsInput"


async def test_restarted_agy_ignores_nested_child_before_statusline_and_accepts_parent_working(agy_hooks, tmp_path):
    """After process discovery (`agy_process_changed`), a nested child's SessionStart + Stop(fullyIdle=True)
    before the parent's status line must neither bind conversation_id nor poison state to done; the parent's
    first status line with agent_state='working' must transition cleanly to working."""
    nested_conv = "ca60a98c-6120-4e8c-a94a-6d4e80000101"
    [sid] = agy_hooks.tabs(("s1", "agy", 164))
    turns(agy_hooks.status).process_changed(sid)

    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=nested_conv,
                                            transcript=tmp_path / "nested.jsonl", said="WF_AGENT_OK"))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=nested_conv,
                                            transcript=tmp_path / "nested.jsonl", said="WF_AGENT_OK", fullyIdle=True))
    assert (agy_hooks.registry.get(sid).conversation_id, agy_hooks.state(sid)) == (None, "idle")
    assert not turns(agy_hooks.status).state_known(sid)

    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="working", conversation_id=PARENT, session_id=PARENT,
    ))
    assert turns(agy_hooks.status).state_known(sid)
    assert (agy_hooks.registry.get(sid).conversation_id, agy_hooks.state(sid)) == (PARENT, "working")

    # Even if a previous conversation was already `done`, switching conversation via status line resets to idle
    # so the new conversation's `working` reading is accepted.
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=tmp_path / "p.jsonl", fullyIdle=True))
    assert agy_hooks.state(sid) == "done"
    new_conv = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="working", conversation_id=new_conv, session_id=new_conv,
    ))
    assert (agy_hooks.registry.get(sid).conversation_id, agy_hooks.state(sid)) == (new_conv, "working")


async def test_restarted_agy_working_statusline_creates_turn_and_keeps_missed_stop_command(agy_hooks, tmp_path):
    """When an adopted agy tab starts via status line `working` with task_count=0 (no hooks yet), a subsequent
    missed-Stop `idle` with lagging task_count=0 must still apply the fresh transcript read and hold the command."""
    cli_tf = (tmp_path / "antigravity-cli" / "brain" / PARENT
              / ".system_generated" / "logs" / "transcript_full.jsonl")
    cli_tf.parent.mkdir(parents=True)
    reported = str(tmp_path / "antigravity" / "brain" / PARENT
                   / ".system_generated" / "logs" / "transcript.jsonl")
    [sid] = agy_hooks.tabs(("s1", "agy", 165))

    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="working", conversation_id=PARENT, session_id=PARENT, transcript_path=reported,
    ))
    assert agy_hooks.state(sid) == "working"

    _write(cli_tf, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, transcript_path=reported,
    ))
    assert agy_hooks.state(sid) == "done"
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]


async def test_held_idle_with_failed_read_holds_fallback_and_clears_only_on_successful_read(agy_hooks, tmp_path):
    """If a held idle tick settles after a failed/timed-out transcript read, it holds a fallback; a post-lag
    zero task_count does not clear a failed read, while a subsequent successful empty read clears it at once."""
    transcript = tmp_path / "transcript_full.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 166))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))

    # Poll read returns None (unreadable/timed out), then settle window expires.
    turns(agy_hooks.status).apply_reading(sid, None)
    agy_hooks.clock.now += 2.0
    agy_hooks.status.settle_held_ticks()
    assert agy_hooks.state(sid) == "done"
    assert _work(agy_hooks, sid) == [("task", "Background task", True)]

    # Zero count past 5s cannot clear while reads are still failing.
    agy_hooks.clock.now += 6.0
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    assert _work(agy_hooks, sid) == [("task", "Background task", True)]

    # Once a transcript read succeeds empty, the fallback clears immediately.
    _write(transcript, {"step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT", "content": "hi"})
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == []


async def test_last_child_stop_reconciles_newly_flushed_command_before_publishing_done(agy_hooks, tmp_path):
    """If a parent stops while a counted child runs and a non-daemon command flushes afterward, the child's
    final Stop must reconcile that command into stop_work immediately before publishing done."""
    transcript = tmp_path / "transcript_full.jsonl"
    child_transcript = tmp_path / "child.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 167))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, SUBAGENT_CALL, SUBAGENT_CREATED)
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=CHILD, transcript=child_transcript, said=""))
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "working"

    # Command flushes while child still holds the row at working.
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    _read(agy_hooks, sid)
    assert agy_hooks.state(sid) == "working"

    # Last child stops -> lands done with the command immediately holding the turn (no extra poll needed).
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=CHILD, transcript=child_transcript, said="", fullyIdle=True))
    assert agy_hooks.state(sid) == "done"
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]


def test_ordinary_text_containing_finished_does_not_end_cron_or_progress_nudge(tmp_path):
    """Cron prompts or progress nudges containing the word 'finished' must not delete running tasks; only
    agy's structured `Task id "<id>" finished|was canceled` completion line ends non-timer tasks."""
    path = tmp_path / "transcript_full.jsonl"
    reader = AgyTranscripts(clock=lambda: 100.0)
    cron_id, cmd_id = f"{PARENT}/task-40", f"{PARENT}/task-41"
    _write(
        path,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [
             {"name": "schedule", "args": {"CronExpression": "*/5 * * * *", "Prompt": "Check whether the build has finished"}},
             {"name": "run_command", "args": {"CommandLine": "echo finished; sleep 60", "WaitMsBeforeAsync": 500}},
         ]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": (
             f"Tool is running as a background task with task id: {cron_id}\n"
             "Task Description: Cron: */5 * * * *, Prompt: Check whether the build has finished\n"
         )},
        {"step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {cmd_id}\nTask Description: echo finished; sleep 60\n"},
    )
    assert {t.task_id for t in reader.read(str(path)).tasks} == {cron_id, cmd_id}

    _write(
        path,
        {"step_index": 4, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": f"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T09:00:00Z sender={cron_id} "
                    "priority=MESSAGE_PRIORITY_HIGH content=Check whether the build has finished\n</SYSTEM_MESSAGE>"},
        {"step_index": 5, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": (
             f"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T09:01:00Z sender={cmd_id} "
             "priority=MESSAGE_PRIORITY_HIGH content=Background command is still running after 300s: "
             "echo finished; sleep 60\n</SYSTEM_MESSAGE>"
         )},
    )
    assert {t.task_id for t in reader.read(str(path)).tasks} == {cron_id, cmd_id}

    _write(
        path,
        {"step_index": 6, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
         "content": (
             f'<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-04T09:02:00Z sender={cmd_id} '
             f'priority=MESSAGE_PRIORITY_HIGH content=Task id "{cmd_id}" finished with result:\n'
             "Command exited with code 0.\n</SYSTEM_MESSAGE>"
         )},
    )
    assert [t.task_id for t in reader.read(str(path)).tasks] == [cron_id]


async def test_replacement_agy_process_inheriting_done_accepts_working_statusline(agy_hooks):
    """When a completed agy exits and a new agy starts between polls, SessionRegistry keeps `done` and clears
    `conversation_id`. The new process's first `/statusline/agy` with `working` must clear the stale `done`."""
    [sid] = agy_hooks.tabs(("s1", "agy", 168))
    agy_hooks.registry.set_state(sid, "done")
    turns(agy_hooks.status).process_changed(sid)

    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="working", conversation_id=PARENT, session_id=PARENT,
    ))
    assert turns(agy_hooks.status).state_known(sid)
    assert (agy_hooks.registry.get(sid).conversation_id, agy_hooks.state(sid)) == (PARENT, "working")


async def test_child_first_restarted_agy_binds_on_parent_statusline_preserving_counted_child(agy_hooks, tmp_path):
    """On a newly observed/restarted agy tab awaiting `/statusline/agy`, a subagent posting first is counted
    without binding `conversation_id`, and the parent's first `/statusline/agy` binds PARENT while keeping it
    both counted and visible on the work card."""
    [sid] = agy_hooks.tabs(("s1", "agy", 169))
    turns(agy_hooks.status).process_changed(sid)

    tf = tmp_path / "antigravity-cli" / "brain" / PARENT / ".system_generated" / "logs" / "transcript_full.jsonl"
    tf.parent.mkdir(parents=True)
    tf.write_text("", encoding="utf-8")
    reported = str(tmp_path / "antigravity" / "brain" / PARENT / ".system_generated" / "logs" / "transcript.jsonl")

    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", conversation=CHILD,
                                            transcript=tmp_path / "child.jsonl", said=""))
    assert agy_hooks.registry.get(sid).conversation_id is None
    assert CHILD in agy_hooks.status.child_ids(sid)
    assert agy_hooks.state(sid) == "working"

    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, transcript_path=reported,
    ))
    assert agy_hooks.registry.get(sid).conversation_id == PARENT
    assert CHILD in agy_hooks.status.child_ids(sid)
    assert agy_hooks.state(sid) == "working"
    shown = work_items(agy_hooks.registry.get(sid))
    assert any(item.kind == "subagent" for item in shown)

    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=CHILD,
                                            transcript=tmp_path / "child.jsonl", said="", fullyIdle=True))
    assert agy_hooks.state(sid) == "done"


async def test_authenticating_agy_statusline_keeps_context_unset_until_idle(agy_hooks):
    """Startup `agent_state: "authenticating"` reports `used_percentage: 0` with empty conversation_id.
    The daemon must leave `context_percent` unset until a usable turn state arrives so Swift does not
    treat an authenticating agy process as corroborated."""
    [sid] = agy_hooks.tabs(("s1", "agy", 170))
    turns(agy_hooks.status).process_changed(sid)

    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="authenticating", conversation_id="", session_id="",
        context_window={"used_percentage": 0, "context_window_size": 0},
    ))
    s = agy_hooks.registry.get(sid)
    assert not turns(agy_hooks.status).state_known(sid)
    assert (s.conversation_id, s.context_percent) == (None, None)

    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id="", session_id="",
        context_window={"used_percentage": 0, "context_window_size": 1048576},
    ))
    s = agy_hooks.registry.get(sid)
    assert turns(agy_hooks.status).state_known(sid)
    assert (s.conversation_id, s.context_percent) == (None, 0)


async def test_indirect_sibling_statusline_does_not_corroborate_uncorroborated_agy_tab(agy_hooks):
    """When a newly opened sibling tab is still classified as a shell, its startup status line can resolve
    by cwd onto an uncorroborated agy tab. That indirect post must not populate `context_percent` on it."""
    sid, sibling_shell = agy_hooks.tabs(("s1", "agy", 171), ("s2", "shell", 172))
    turns(agy_hooks.status).process_changed(sid)

    await agy_hooks.post("/statusline/agy", _tick(
        sibling_shell, agent_state="authenticating", conversation_id="", session_id="",
        context_window={"used_percentage": 0, "context_window_size": 0},
    ))
    s = agy_hooks.registry.get(sid)
    assert not turns(agy_hooks.status).state_known(sid)
    assert (s.conversation_id, s.context_percent) == (None, None)


async def test_overlapping_commands_hold_fallback_when_a_ends_before_b_flushes(agy_hooks, tmp_path):
    """When Stop(fullyIdle=False) saw command A, task_count counts A+B, and A completes in the transcript
    before B's start record flushes, positive task_count keeps a fallback hold until B appears."""
    transcript = tmp_path / "overlap_gap.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 173))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    await agy_hooks.post("/statusline/agy", _tick(
        sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT, task_count=2,
    ))
    assert _work(agy_hooks, sid) == [("shell", "sleep 40; echo CHARLIE", True)]

    # Command A ends in the transcript before command B's start record flushes, while task_count still reports B.
    _write(transcript, COMMAND_ENDED)
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == [("task", "Background task", True)]

    # Command B's record flushes on the next tick and replaces the fallback.
    _write(
        transcript,
        {"step_index": 3, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [{"name": "run_command", "args": {"CommandLine": "sleep 90; echo BETA", "WaitMsBeforeAsync": 500}}]},
        {"step_index": 4, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {PARENT}/task-b\nTask Description: sleep 90; echo BETA\n"},
    )
    _read(agy_hooks, sid)
    assert _work(agy_hooks, sid) == [("shell", "sleep 90; echo BETA", True)]


def test_exact_shell_match_beats_pending_daemon_prefix_in_same_batch(tmp_path):
    """In a single tool-call batch with daemon `npm run dev` (exits synchronously) and ordinary
    `npm run dev:check` (backgrounds) — or multiline commands sharing line 1 (`cd web`) —
    exact/full matching and ambiguity fail-safe must never classify the ordinary command as daemon."""
    path = tmp_path / "batch_prefix.jsonl"
    _write(
        path,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [
             {"name": "run_command", "args": {"CommandLine": "npm run dev", "IsDaemon": True, "WaitMsBeforeAsync": 500}},
             {"name": "run_command", "args": {"CommandLine": "npm run dev:check", "WaitMsBeforeAsync": 500}},
         ]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "DONE",
         "content": "Command exited with code 1."},
        {"step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {PARENT}/task-check\n"
                    "Task Description: npm run dev:check\n"},
    )
    reading = AgyTranscripts().read(str(path))
    assert reading is not None
    assert [(t.command, t.kind, t.is_daemon) for t in reading.tasks] == [("npm run dev:check", "shell", False)]

    # Multiline commands sharing line 1 (`cd web`): daemon fails, non-daemon backgrounds.
    path2 = tmp_path / "batch_multiline.jsonl"
    _write(
        path2,
        {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
         "tool_calls": [
             {"name": "run_command", "args": {"CommandLine": "cd web\nnpm run dev", "IsDaemon": True, "WaitMsBeforeAsync": 500}},
             {"name": "run_command", "args": {"CommandLine": "cd web\nnpm test", "WaitMsBeforeAsync": 500}},
         ]},
        {"step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "DONE",
         "content": "Command exited with code 1."},
        {"step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "RUNNING",
         "content": f"Tool is running as a background task with task id: {PARENT}/task-ml\n"
                    "Task Description: cd web\nnpm test\nTask logs are available at: /tmp/log\n"},
    )
    reading2 = AgyTranscripts().read(str(path2))
    assert reading2 is not None
    assert [(t.command, t.kind, t.is_daemon) for t in reading2.tasks] == [("cd web", "shell", False)]


async def test_held_idle_statusline_waits_for_post_packet_transcript_read(agy_hooks, tmp_path):
    """A held idle status line with a transcript must not settle using a transcript read whose start
    predated the idle packet; once a read at or after the packet runs, it settles with the new work."""
    transcript = tmp_path / "held_order.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 174))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="working", conversation_id=PARENT, session_id=PARENT))
    _write(transcript)
    # Pre-packet empty read captured at t0.
    pre_read_at = agy_hooks.clock.now
    pre_reading = agy_hooks.adapters["agy"].transcripts.read(str(transcript))
    # Command backgrounds and sends idle inside the 1s settle window at t0 + 0.3.
    agy_hooks.clock.now += 0.3
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/statusline/agy", _tick(sid, agent_state="idle", conversation_id=PARENT, session_id=PARENT))
    # Applying the pre-packet reading after the settle window passes must NOT settle `done` with empty work.
    agy_hooks.clock.now += 1.5
    turns(agy_hooks.status).apply_reading(sid, pre_reading, read_at=pre_read_at)
    assert agy_hooks.status.settle_held_ticks(require_read=True) == []
    assert agy_hooks.state(sid) == "working"

    # A post-packet transcript read picks up the command and lets settle_held_ticks land `done` with holdsTurn=True.
    post_read_at = agy_hooks.clock.now
    post_reading = agy_hooks.adapters["agy"].transcripts.read(str(transcript))
    turns(agy_hooks.status).apply_reading(sid, post_reading, read_at=post_read_at)
    assert agy_hooks.status.settle_held_ticks(require_read=True) == [sid]
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [("shell", "sleep 40; echo CHARLIE", True)])


async def test_top_level_headless_agy_review_shows_working_without_statusline(agy_hooks, tmp_path):
    """A standalone `agy -p` review tab never posts `/statusline/agy`. Its `PreInvocation` must still
    move the row to `working` and `Stop` to `done` while leaving `conversation_id` unbound and `agy_state_known`
    False (so restarted interactive tabs remain fail-closed against nested child hooks)."""
    [sid] = agy_hooks.tabs(("s1", "agy", 175))
    turns(agy_hooks.status).process_changed(sid)
    review_conv = "99999999-1111-2222-3333-444444444444"

    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", conversation=review_conv,
                                            transcript=tmp_path / "rev.jsonl", said="Review this diff"))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", conversation=review_conv,
                                            transcript=tmp_path / "rev.jsonl", said="Review this diff"))
    assert agy_hooks.state(sid) == "working"
    assert agy_hooks.registry.get(sid).conversation_id is None
    assert not turns(agy_hooks.status).state_known(sid)

    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=review_conv,
                                            transcript=tmp_path / "rev.jsonl", said="Review this diff", fullyIdle=True))
    assert agy_hooks.state(sid) == "done"
    assert agy_hooks.registry.get(sid).conversation_id is None
    assert not turns(agy_hooks.status).state_known(sid)
    assert agy_turn(agy_hooks.status.turn(sid)).stop_fully_idle is None


async def test_last_agy_child_stop_reads_newly_flushed_parent_command_before_landing_done(agy_hooks, tmp_path):
    """If a background command flushes to the parent transcript after parent Stop(fullyIdle=False) while
    a child still runs, the last child's Stop reads the parent transcript fresh before landing `done`."""
    transcript = tmp_path / "child_last_read.jsonl"
    [sid] = agy_hooks.tabs(("s1", "agy", 176))
    await agy_hooks.post("/hook/agy", _post(sid, "SessionStart", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", transcript=transcript))
    await agy_hooks.post("/hook/agy", _post(sid, "PreInvocation", conversation=CHILD,
                                            transcript=tmp_path / "c.jsonl", said=""))
    _write(transcript)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", transcript=transcript, fullyIdle=False))
    assert agy_hooks.state(sid) == "working"

    # Command flushes to transcript BEFORE any tick runs, then the last child stops.
    _write(transcript, COMMAND_CALL, COMMAND_RUNNING)
    await agy_hooks.post("/hook/agy", _post(sid, "Stop", conversation=CHILD,
                                            transcript=tmp_path / "c.jsonl", said="", fullyIdle=True))
    assert (agy_hooks.state(sid), _work(agy_hooks, sid)) == ("done", [("shell", "sleep 40; echo CHARLIE", True)])


# -- `agy usage --json`, which the psg review script reports after a headless review ------------------------------
from aitermd.agents.agy import parse_agy_usage_command  # noqa: E402

# The shape `agy usage --json` printed (agy 1.5.25): the buckets of the status line's `quota`, grouped, under
# `command.data`. Descriptions shortened.
USAGE_COMMAND = {
    "conversation_id": "", "status": "SUCCESS", "response": "Gemini Models\tWeekly Limit Remaining\t90%\t…",
    "command": {"name": "usage", "data": {"description": "Within each group, models share a weekly limit…", "groups": [
        {"name": "Gemini Models", "buckets": [
            {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.8981462121009827,
             "reset_time": "2026-12-10T11:29:36Z"},
            {"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.9701167941093445,
             "reset_time": "2026-12-03T16:29:36Z"}]},
        {"name": "Claude and GPT models", "buckets": [
            {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.2, "reset_time": "2026-12-10T11:29:36Z"},
            {"id": "3p-5h", "window": "5h", "remaining_fraction": 0.2, "reset_time": "2026-12-03T16:29:36Z"}]}]}},
}


def test_the_usage_command_reads_the_gemini_buckets_as_the_status_line_does():
    assert parse_agy_usage_command(USAGE_COMMAND, 1000) == Usage(
        UsageWindow(3, FIVE_HOUR_RESET), UsageWindow(10, WEEK_RESET), None, 1000)


def test_the_usage_command_shares_the_quota_rules():
    # An unused bucket's reset moves with the clock; the epoch is a window never opened.
    groups = [{"buckets": [{"id": "gemini-5h", "remaining_fraction": 1, "reset_time": "2026-12-03T16:30:02Z"},
                           {"id": "gemini-weekly", "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"}]}]
    assert parse_agy_usage_command({"command": {"data": {"groups": groups}}}, 1000) == Usage(
        UsageWindow(0, None), None, None, 1000)


@pytest.mark.parametrize("doc", [
    None, [], "usage", {}, {"command": None}, {"command": {"data": []}}, {"command": {"data": {"groups": "x"}}},
    {"command": {"data": {"groups": [None, {"buckets": "x"}, {"buckets": [None, {"id": 3}, {"remaining_fraction": 1}]}]}}},
    {"command": {"data": {"groups": [{"buckets": [{"id": "3p-5h", "remaining_fraction": 0.5,
                                                    "reset_time": "2026-12-03T16:29:36Z"}]}]}}},
])
def test_a_usage_command_without_a_gemini_window_is_no_reading(doc):
    assert parse_agy_usage_command(doc, 1000) is None
