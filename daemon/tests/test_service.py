from tests.conftest import app_connection
# daemon/tests/test_service.py
import asyncio
import gc
import json
import os
import subprocess
import sys
import textwrap
import threading
import time
from dataclasses import replace as dc_replace
from datetime import datetime
from pathlib import Path

import pytest

from aitermd import service
from aitermd.agents.codex import CodexSessionFiles, parse_codex_hook
from aitermd.hooks_server import HookServer
from aitermd.iterm_bridge import ItermUnavailable
from aitermd.models import BackgroundJob, Frame
from aitermd.events import HookEvent
from tests.conftest import FRAME, call, http, post_hook, task_tab, wait_until, settle
from tests.fake_iterm import FakeIterm

from tests.builders import (
    append_transcript as _append,
    codex_at,
    codex_cell,
    codex_cell_output,
    codex_command_done,
    codex_meta,
    codex_running,
    write_rollout,
    shell_completed,
    shell_launch,
    without_runs,
    write_claude_session,
)


@pytest.fixture
async def stack(make_service):
    """A started service with an app attached: the service, its FakeIterm, its Claude session
    files, and the app's end of the RPC socket."""
    svc = make_service()
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    yield svc, svc.iterm, svc.adapters["claude"].files, r, w
    w.close()


async def next_event(r, name):
    while True:
        msg = json.loads(await asyncio.wait_for(r.readline(), 2))
        if msg.get("event") == name:
            return msg["payload"]


async def drain_events(r) -> list[dict]:
    """Every message already on its way to the app."""
    messages: list[dict] = []
    while True:
        try:
            line = await asyncio.wait_for(r.readline(), 0.2)
        except TimeoutError:
            return messages
        messages.append(json.loads(line))


async def test_status_and_create_task_window(stack):
    svc, it, files, r, w = stack
    assert (await call(r, w, "iterm.status"))["result"] == {"connected": True, "version": "3.7.2", "authError": None}
    res = await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/repo/.worktrees/x", "title": "x",
                                                 "agentCommand": "claude --model opus", "frame": FRAME})
    wid = res["result"]["windowId"]
    assert it.windows[wid]["frame"].w == 1104 and it.windows[wid]["active"]
    assert it.sent == [(it.windows[wid]["sessions"][0], " claude --model opus\n")]
    await svc.tick()
    sessions = (await call(r, w, "sessions.list", id_=2))["result"]
    assert sessions[0]["taskId"] == "t1" and sessions[0]["state"] == "idle"


async def test_sessions_list_includes_a_tab_opened_since_the_last_tick(make_service):
    svc = make_service()
    it = svc.iterm
    window = await svc.windows.create_task({"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME})
    sid = await it.user_opens_tab(window["windowId"])
    assert all(s.session_id != sid for s in svc.registry.all())
    sessions = await svc._h_sessions_list(None)
    assert sid in {s["sessionId"] for s in sessions}


async def test_an_operators_command_is_typed_as_the_app_quoted_it(stack):
    """The Operator's command, quoted by the app, is typed as it is: nothing stripped or escaped
    again. Its first message stays in the Operator's folder's file, read by the shell, never typed."""
    svc, it, files, r, w = stack
    folder = "/Users/me/Library/Application Support/AiTerm/operators/runs/R"
    cmd = ("claude --model 'claude-fable-5-1[1m]' --effort high --append-system-prompt-file"
           f" '{folder}/brief.md' --tools Read,Grep,Glob --add-dir '/code/it'\\''s a \"shop\" → é · 🚀'"
           f" --mcp-config '{folder}/mcp.json' --allowedTools 'mcp__aiterm__*' --strict-mcp-config"
           ' "$(command cat first-message.md)"')
    res = await call(r, w, "window.createTask", {"taskId": "R", "cwd": folder, "title": "Sprint", "agentCommand": cmd,
                                                 "frame": FRAME})
    wid = res["result"]["windowId"]
    assert it.sent == [(it.windows[wid]["sessions"][0], " " + cmd + "\n")]


async def test_user_tab_is_tagged_and_redirected(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    sid = await it.user_opens_tab(wid, cwd="/Users/me")
    assert (sid, " cd /wt && clear\n") in it.sent
    assert it.sessions[sid].user_vars == {"aiterm_task": "t1"}
    await svc.tick()
    assert [s["taskId"] for s in (await call(r, w, "sessions.list", id_=3))["result"]] == ["t1", "t1"]


def gated_snapshots(it, fail_on: int | None = None):
    """Holds the first snapshot until `gate` is set, raises on call number `fail_on`, counts all."""
    gate, count, snapshot = asyncio.Event(), [0], it.snapshot

    async def gated():
        count[0] += 1
        if count[0] == 1:
            await gate.wait()
        if count[0] == fail_on:
            raise ItermUnavailable("iTerm2 did not answer within 10s")
        return await snapshot()

    it.snapshot = gated
    return gate, count


@pytest.mark.parametrize("session_count", [0, 18, 150])
async def test_tick_registry_read_budget(make_service, monkeypatch, session_count):
    """One tick must not sort the same session set for every observation consumer."""
    svc = make_service()
    for index in range(session_count):
        await svc.iterm.create_window("/wt", str(index), {"aiterm_task": f"t{index // 3}"}, Frame(0, 0, 10, 10))
    await svc.tick()
    reads = 0
    read = svc.registry.all

    def counted():
        nonlocal reads
        reads += 1
        return read()

    monkeypatch.setattr(svc.registry, "all", counted)
    await svc.tick()
    assert len(read()) == session_count
    assert reads <= 6, f"one tick sorted {session_count} sessions {reads} times"


async def background_session(make_service, tmp_path):
    svc = make_service(clock=lambda: 100)
    _, sid = await svc.iterm.create_window("/wt", "background", {"aiterm_task": "task"}, Frame(0, 0, 10, 10))
    await svc.iterm.user_runs(sid, "claude", job_pid=400)
    await svc.tick()
    path = tmp_path / "parent.jsonl"
    svc.status.apply_metadata(sid, conversation="conversation", transcript=str(path))
    svc.status.apply_event(sid, HookEvent("claude", "sessionStart", "conversation", "/wt"))
    svc.status.apply_event(sid, HookEvent("claude", "working", "conversation", "/wt"))
    return svc, sid, path


@pytest.fixture
async def adopted_claude(make_service, tmp_path):
    now = [100]
    svc = make_service(clock=lambda: now[0])
    _, sid = await svc.iterm.create_window("/wt", "background", {"aiterm_task": "task"}, Frame(0, 0, 10, 10))
    await svc.iterm.user_runs(sid, "claude", job_pid=400)
    now[0] = 104
    await svc.tick()
    # The PID file places the following posts directly. Older files can omit startedAt.
    svc.adapters["claude"].files.root.mkdir()
    write_claude_session(svc.adapters["claude"].files.root, 400, cwd="/wt")
    path = tmp_path / "sid-400.jsonl"
    base = {"session_id": "sid-400", "cwd": "/wt", "transcript_path": str(path)}

    async def post(name, **fields):
        await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": name, **fields})

    # Exercise the RPC and its tick without a competing poll between the hooks in these tests.
    await svc.rpc.start()
    r, w = await app_connection(svc.rpc.path)

    async def listed():
        [row] = (await call(r, w, "sessions.list"))["result"]
        return row["state"], without_runs(row["work"])

    try:
        yield svc, sid, now, path, post, listed
    finally:
        w.close()
        await w.wait_closed()


ACTIVE_SHELL = {"kind": "shell", "text": "npm run test", "holdsTurn": False, "idle": False}


async def test_adopted_claude_shows_a_shell_during_its_working_turn(adopted_claude):
    svc, sid, now, path, post, listed = adopted_claude
    await post("UserPromptSubmit")
    _append(path, *shell_launch(at=105))
    assert await listed() == ("working", [ACTIVE_SHELL])
    _append(path, shell_completed())
    assert await listed() == ("working", [])


async def test_adopted_claude_recovers_a_shell_listed_before_the_current_prompt(adopted_claude):
    svc, sid, now, path, post, listed = adopted_claude
    # Both launches follow daemon startup and precede the first hook. The Stop confirms only job1.
    _append(path, *shell_launch(at=101), *shell_launch("omitted", "c2", at=104, command="other"))
    now[0] = 107
    await post("Stop", background_tasks=[{"type": "shell", "id": "job1", "status": "running", "command": "npm run test"}])
    assert [job.task_id for job in svc.registry.get(sid).stop_work] == ["job1"]
    now[0] = 108
    await post("UserPromptSubmit")
    assert svc.registry.get(sid).stop_work == ()
    assert await listed() == ("working", [ACTIVE_SHELL])


async def test_adopted_claude_refines_the_boundary_after_its_status_line_names_the_transcript(adopted_claude):
    svc, sid, now, path, _, listed = adopted_claude
    _append(path, *shell_launch("previous", "c0", at=85, command="previous process"), *shell_launch(at=95))
    await svc.hook_router.handle_hook("/statusline", {"session_id": "sid-400", "transcript_path": str(path),
                                                      "context_window": {"used_percentage": 10}})
    assert svc.registry.get(sid).transcript == str(path)
    assert svc.registry.get(sid).conversation_id == "sid-400"
    assert await listed() == ("working", [])
    # A stale session file or an impossible timestamp cannot widen the boundary.
    for fields in ({"sessionId": "different", "startedAt": 80_000}, {"startedAt": 120_000}):
        write_claude_session(svc.adapters["claude"].files.root, 400, **fields)
        assert await listed() == ("working", [])
    # The filename matches the tab, but the record belongs to a different process.
    write_claude_session(svc.adapters["claude"].files.root, 401, sessionId="sid-400", startedAt=80_000)
    (svc.adapters["claude"].files.root / "401.json").replace(svc.adapters["claude"].files.root / "400.json")
    assert await listed() == ("working", [])
    write_claude_session(svc.adapters["claude"].files.root, 400, startedAt=90_000)
    assert await listed() == ("working", [ACTIVE_SHELL])


async def test_a_resumed_claude_status_line_cannot_lend_its_shells_to_the_previous_conversation(adopted_claude):
    svc, sid, now, original, post, listed = adopted_claude
    await post("UserPromptSubmit")
    _append(original, *shell_launch(at=101))
    assert await listed() == ("working", [ACTIVE_SHELL])
    resumed = original.with_name("resumed.jsonl")
    _append(resumed, *shell_launch("earlier", "c1", at=101, command="past run"))
    write_claude_session(svc.adapters["claude"].files.root, 400, sessionId="resumed")
    await svc.hook_router.handle_hook("/statusline", {"session_id": "resumed", "transcript_path": str(resumed),
                                                      "context_window": {"used_percentage": 10}})
    assert svc.registry.get(sid).conversation_id == "sid-400"
    assert await listed() == ("working", [ACTIVE_SHELL])
    now[0] = 110
    await post("SessionStart", source="resume", session_id="resumed", transcript_path=str(resumed))
    await post("UserPromptSubmit", session_id="resumed", transcript_path=str(resumed))
    _append(resumed, *shell_launch("new", "c2", at=111, command="new run"))
    assert await listed() == ("working", [{**ACTIVE_SHELL, "text": "new run"}])


async def test_adopted_claude_keeps_an_unresolved_stop_inventory_unavailable_until_completion(adopted_claude):
    _, _, now, path, post, listed = adopted_claude
    _append(path, *shell_launch("older", "c0", at=95))
    await post("Stop", background_tasks=[{"type": "shell", "id": "older", "status": "running", "command": "npm run test"}])
    now[0] = 106
    await post("UserPromptSubmit")
    _append(path, *shell_launch(at=107))
    assert await listed() == ("working", [])
    _append(path, shell_completed("older", at=110))
    assert await listed() == ("working", [ACTIVE_SHELL])


@pytest.mark.parametrize("new_pid", [401, 400], ids=["new-pid", "same-pid-shell-exec"])
async def test_a_replacement_claude_process_gets_its_own_fallback(adopted_claude, new_pid):
    svc, sid, now, path, post, listed = adopted_claude
    await post("UserPromptSubmit")
    _append(path, *shell_launch("old", "c0", at=101, command="old process"))
    assert (await listed())[1][0]["text"] == "old process"
    now[0] = 110
    if new_pid == 400:
        await svc.iterm.user_runs(sid, "zsh", job_pid=400)
        await svc.tick()
    await svc.iterm.user_runs(sid, "claude", job_pid=new_pid)
    (svc.adapters["claude"].files.root / "400.json").unlink()
    write_claude_session(svc.adapters["claude"].files.root, new_pid, sessionId="sid-400", cwd="/wt")
    await svc.tick()
    await post("UserPromptSubmit")
    _append(path, *shell_launch(at=111))
    assert await listed() == ("working", [ACTIVE_SHELL])


async def test_background_shell_lifecycle_is_published_without_changing_state(make_service, tmp_path, monkeypatch):
    from tests.builders import (
        shell_completed as completed,
        shell_launch as launch,
        write_transcript as write,
    )
    svc, sid, path = await background_session(make_service, tmp_path)
    events = []

    async def broadcast(event, payload):
        events.append((event, payload))

    monkeypatch.setattr(svc.publisher, "broadcast", broadcast)
    write(path, launch())
    await svc.tick()
    assert svc.registry.get(sid).state == "working" and svc.registry.get(sid).stop_work == ()
    assert without_runs(events[-1][1]["work"]) == [{"kind": "shell", "text": "npm run test", "holdsTurn": False, "idle": False}]
    with path.open("a") as f:
        f.write(json.dumps(completed()) + "\n")
    await svc.tick()
    assert events[-1][1]["work"] == []
    assert svc.registry.get(sid).state == "working"


async def test_native_descriptions_are_published_for_existing_children_and_shells(make_service, tmp_path, monkeypatch):
    from tests.builders import child_launch, shell_launch, write_transcript
    svc, sid, path = await background_session(make_service, tmp_path)
    svc.status.apply_event(sid, HookEvent("claude", "subagentStart", None, None,
                                        subagent_id="child", subagent_label="general-purpose"))
    published = []

    async def broadcast(event, payload):
        published.append(payload)

    monkeypatch.setattr(svc.publisher, "broadcast", broadcast)
    write_transcript(path, child_launch() + shell_launch(at=104, description="Run validation"))
    await svc.tick()
    assert without_runs(published[-1]["work"]) == [
        {"kind": "subagent", "text": "general-purpose", "holdsTurn": False, "idle": False, "displayLabel": "Review checkout"},
        {"kind": "shell", "text": "npm run test", "holdsTurn": False, "idle": False, "displayLabel": "Run validation"}]
    svc.status.apply_event(sid, HookEvent("claude", "subagentStop", None, None, subagent_id="child"))
    await svc.tick()
    assert all(item["kind"] != "subagent" for item in svc.registry.get(sid).to_json()["work"])
    assert svc.registry.get(sid).state == "working"


@pytest.mark.parametrize("replacement", ["process", "conversation", "sessionStart", "closed"])
async def test_background_read_cannot_attach_to_replaced_identity(make_service, tmp_path, monkeypatch, replacement):
    from aitermd.events import ShellReading, ShellTask
    svc, sid, path = await background_session(make_service, tmp_path)

    async def replace_during_read(name, work, nothing):
        reading = {sid: ShellReading((ShellTask(BackgroundJob("shell", "old", task_id="old"), 101),), frozenset())}
        if replacement == "process":
            await svc.iterm.user_runs(sid, "claude", job_pid=401)
            svc.registry.apply_snapshot(await svc.iterm.snapshot())
        elif replacement == "conversation":
            svc.status.apply_metadata(sid, conversation="other")
        elif replacement == "sessionStart":
            monkeypatch.setattr(svc.status, "_clock", lambda: 102)
            svc.status.apply_event(sid, HookEvent("claude", "sessionStart", "conversation", "/wt"))
        else:
            svc.registry.apply_snapshot([])
        return reading

    monkeypatch.setattr(svc, "run_check", replace_during_read)
    assert await svc.observe(svc.adapters["claude"].background_plan(svc.registry.all())) == []
    session = svc.registry.get(sid)
    assert session is None or session.shown_shells is None


@pytest.mark.parametrize("replacement", ["agent", "process", "conversation", "closed"])
async def test_a_session_read_applies_only_the_sessions_still_current(make_service, monkeypatch, replacement):
    from aitermd.corroboration import ReadPlan, SessionKey
    from aitermd.models import RawSession

    svc = make_service()
    rows = [RawSession(sid, "w", index, "claude", 400 + index, "", "/wt")
            for index, sid in enumerate(("replaced", "current"))]
    svc.registry.apply_snapshot(rows)
    applied = {}

    def apply(readings):
        applied.update(readings)
        return list(readings)

    plan = ReadPlan("session read", lambda: {"replaced": "old", "current": "fresh"}, {}, apply,
                    keys={s.session_id: SessionKey.capture(s) for s in svc.registry.all()})

    async def replace_during_read(name, work, nothing):
        reading = work()
        if replacement == "agent":
            rows[0].command_line = "codex"
        elif replacement == "process":
            rows[0].job_pid = 999
        elif replacement == "conversation":
            svc.status.apply_metadata("replaced", conversation="new")
        else:
            rows.pop(0)
        svc.registry.apply_snapshot(rows)
        return reading

    monkeypatch.setattr(svc, "run_check", replace_during_read)
    assert await svc.observe(plan) == ["current"]
    assert applied == {"current": "fresh"}


async def test_ticks_queued_behind_one_are_served_by_a_single_next_tick(make_service):
    svc = make_service()
    it = svc.iterm
    gate, snapshots = gated_snapshots(it)
    first = asyncio.create_task(svc.tick())
    await wait_until(lambda: snapshots[0] == 1)
    # A change the running tick has already missed, so the queued ones still need a tick of their own.
    wid, sid = await it.create_window("/wt", "x", {"aiterm_task": "t1"}, Frame(0, 0, 10, 10))
    queued = [asyncio.create_task(svc.tick()) for _ in range(3)]
    await asyncio.sleep(0)
    gate.set()
    await asyncio.gather(first, *queued)
    assert snapshots[0] == 2, "one tick, started after all three asked, serves them all"
    assert svc.registry.get(sid) is not None


async def test_a_failed_tick_serves_nobody_queued_behind_it(make_service):
    # Exercise the queued callers alone; a started service adds a two-second poll caller.
    svc = make_service()
    it = svc.iterm
    gate, snapshots = gated_snapshots(it, fail_on=2)
    first = asyncio.create_task(svc.tick())
    await wait_until(lambda: snapshots[0] == 1)
    queued = [asyncio.create_task(svc.tick()) for _ in range(2)]
    await asyncio.sleep(0)
    gate.set()
    results = await asyncio.gather(first, *queued, return_exceptions=True)
    assert isinstance(results[1], ItermUnavailable) and results[2] is None
    assert snapshots[0] == 3, "the second waiter ran its own tick"


async def test_a_new_tab_reads_iterm2_once_for_itself_and_once_for_its_tick(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    snapshots = 0
    snapshot = it.snapshot

    async def counted():
        nonlocal snapshots
        snapshots += 1
        return await snapshot()

    it.snapshot = counted
    sid = await it.user_opens_tab(wid)
    assert it.sessions[sid].user_vars == {"aiterm_task": "t1"}
    assert snapshots == 1, "the new session is looked up on its own, not through a second snapshot"


async def test_a_new_session_missing_from_the_snapshot_still_refreshes_the_registry(stack):
    """The bridge's hierarchy can lag a new-session notification. Its session is then not tagged,
    but the tick must still run, so the registry does not miss what did change."""
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    other = await it._add_session(wid, "/wt", {}, command_line="-zsh", title="zsh")  # no notification
    await svc.windows.on_new_session("not-yet-listed")
    assert svc.registry.get(other) is not None


async def test_a_task_window_can_open_in_the_background(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME,
                                                  "background": True}))["result"]["windowId"]
    assert it.windows[wid]["background"] and not it.windows[wid]["active"]
    assert it.windows[wid]["frame"].w == 1104, "snapped beside the sidebar all the same"


async def test_a_terminal_window_opens_in_the_background_only_when_asked(stack):
    svc, it, files, r, w = stack
    terminal = {"projectId": "p1", "terminalId": "T1", "cwd": "/repo", "frame": FRAME}
    behind = (await call(r, w, "window.createTerminal", terminal | {"background": True}))["result"]["windowId"]
    assert it.windows[behind]["background"] and not it.windows[behind]["active"]
    front = (await call(r, w, "window.createTerminal", terminal | {"terminalId": "T2"}, id_=2))["result"]["windowId"]
    assert not it.windows[front]["background"] and it.windows[front]["active"]


async def test_a_task_window_comes_forward_unless_asked_not_to(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    assert not it.windows[wid]["background"] and it.windows[wid]["active"]


async def test_background_must_be_a_bool(stack):
    svc, it, files, r, w = stack
    reply = await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "frame": FRAME, "background": "yes"})
    assert reply["error"]["code"] == "bad_params" and it.windows == {}


async def test_a_window_created_before_its_tick_fails_is_still_returned(stack, caplog):
    """The window exists whatever the tick after it finds. An error would make the app retry, and
    a terminal without a terminalId has no retry identity."""
    svc, it, files, r, w = stack
    create_window = it.create_window

    async def created_then_unreadable(*args, **kwargs):
        created = await create_window(*args, **kwargs)
        it.snapshot_error = ItermUnavailable("iTerm2 did not answer within 10s")
        return created

    it.create_window = created_then_unreadable
    with caplog.at_level("ERROR", logger="aitermd.windows"):
        res = await call(r, w, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME})
    assert res["result"]["windowId"] in it.windows
    assert len(it.windows) == 1
    assert "tick after creating a window or tab failed" in caplog.text


async def test_terminal_reopen_retries_share_one_window_until_it_closes(stack):
    svc, it, files, r, w = stack
    terminal = {"projectId": "p1", "terminalId": "T1", "cwd": "/repo", "frame": FRAME}
    # The first caller timed out before it learned its window id. Both requests can still run.
    await send(w, 2, "window.createTerminal", terminal)
    await send(w, 3, "window.createTerminal", terminal)
    got = await replies(r, {2, 3})
    wid = got[2]["result"]["windowId"]
    assert got[3]["result"]["windowId"] == wid and list(it.windows) == [wid]
    again = await call(r, w, "window.createTerminal", terminal, id_=4)
    assert again["result"]["windowId"] == wid
    await it.close_window(wid)
    reopened = (await call(r, w, "window.createTerminal", terminal, id_=5))["result"]["windowId"]
    assert reopened != wid and list(it.windows) == [reopened]


async def test_terminal_creation_requires_both_ids_to_match_for_reuse(stack):
    svc, it, files, r, w = stack
    base = {"projectId": "p1", "cwd": "/repo", "frame": FRAME}
    for index, tags in enumerate([{}, {}, {"terminalId": "T1"}, {"terminalId": "T2"},
                                  {"terminalId": "T1", "projectId": "p2"}], start=2):
        result = await call(r, w, "window.createTerminal", base | tags, id_=index)
        assert result["result"]["windowId"] in it.windows
    assert len(it.windows) == 5


async def test_create_terminal_tags_the_window_with_its_terminal_id(stack):
    # The id a terminal row is adopted by, as a task's is: iTerm2 renumbers a window it restores.
    svc, it, files, r, w = stack
    terminal = {"projectId": "p1", "terminalId": "T1", "cwd": "/repo", "frame": FRAME}
    wid = (await call(r, w, "window.createTerminal", terminal))["result"]["windowId"]
    assert it.sessions[it.windows[wid]["sessions"][0]].user_vars == {"aiterm_project": "p1", "aiterm_terminal": "T1"}
    sid = (await call(r, w, "tab.create", {"windowId": wid}, id_=2))["result"]["sessionId"]
    assert it.sessions[sid].user_vars == {"aiterm_project": "p1", "aiterm_terminal": "T1"}
    listed = (await call(r, w, "sessions.list", id_=3))["result"]
    assert {s["terminalId"] for s in listed} == {"T1"}


async def test_a_tab_created_before_its_tick_fails_is_still_returned(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME}))["result"]["windowId"]
    it.snapshot_error = ItermUnavailable("iTerm2 did not answer within 10s")
    res = await call(r, w, "tab.create", {"windowId": wid}, id_=2)
    assert res["result"]["sessionId"] in it.sessions


async def test_a_closed_window_is_answered_ok_when_the_tick_after_fails(stack, caplog, monkeypatch):
    """The window is gone whatever the tick after finds; the app removing a task must not read a
    failure into it."""
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTerminal", {
        "projectId": "p1", "terminalId": "terminal", "cwd": "/repo", "frame": FRAME}))["result"]["windowId"]
    async def failed_tick():
        raise ItermUnavailable("iTerm2 did not answer within 10s")
    monkeypatch.setattr(svc, "tick", failed_tick)
    with caplog.at_level("ERROR", logger="aitermd.service"):
        res = await call(r, w, "window.close", {"windowId": wid, "owner": {"projectId": "p1", "terminalId": "terminal"}}, id_=2)
    assert res["result"] == {} and wid not in it.windows
    assert "tick after closing a window failed" in caplog.text


@pytest.mark.parametrize("method,params", [
    ("window.createTask", {"taskId": "t1", "cwd": "/wt", "frame": FRAME}),
    ("interface.setMatchItermBackground", {"matchItermBackground": True}),
])
async def test_a_tick_that_fails_before_a_change_is_answered_iterm_unavailable(stack, method, params):
    """Not `internal`: nothing was changed, and the app handles an unavailable iTerm2 already."""
    svc, it, files, r, w = stack
    it.snapshot_error = ItermUnavailable("iTerm2 did not answer within 10s")
    assert (await call(r, w, method, params))["error"]["code"] == "iterm_unavailable"
    assert not it.windows and not it.background_requests


async def test_an_agent_command_iterm_would_not_take_still_returns_the_window(stack, caplog):
    """The window exists: an error would make the app retry, and a retry opens a second one."""
    svc, it, files, r, w = stack
    it.send_error = ItermUnavailable("iTerm2 did not answer within 10s")
    with caplog.at_level("ERROR", logger="aitermd.windows"):
        res = await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "agentCommand": "claude", "frame": FRAME})
        wid = res["result"]["windowId"]
        res = await call(r, w, "tab.create", {"windowId": wid, "agentCommand": "claude"}, id_=2)
    assert res["result"]["sessionId"] in it.sessions
    assert list(it.windows) == [wid]
    assert "sending the agent command after creating a window or tab failed" in caplog.text


async def test_an_agent_command_iterm_would_not_take_is_said_in_the_reply(stack):
    """The window is returned, and so is why its agent command could not be typed: the app's launch of an
    Operator's worker reads it, and says the launch failed."""
    svc, it, files, r, w = stack
    it.send_error = ItermUnavailable("iTerm2 did not answer within 10s")
    res = await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "agentCommand": "claude", "frame": FRAME,
                                                 "background": True})
    wid = res["result"]["windowId"]
    assert res["result"] == {"windowId": wid, "commandError": "iTerm2 did not answer within 10s"}
    res = await call(r, w, "tab.create", {"windowId": wid, "agentCommand": "claude", "background": True}, id_=2)
    assert res["result"]["commandError"] == "iTerm2 did not answer within 10s"
    it.send_error = None
    res = await call(r, w, "tab.create", {"windowId": wid, "agentCommand": "claude"}, id_=3)
    assert set(res["result"]) == {"sessionId"}, "typed: the reply is as it always was"
    res = await call(r, w, "window.createTask", {"taskId": "t2", "cwd": "/wt", "frame": FRAME}, id_=4)
    assert set(res["result"]) == {"windowId"}, "no command: nothing to report"


async def test_keys_that_landed_in_t3s_new_shell_are_cleared_before_its_agent_command(stack, monkeypatch):
    """T3's snag: keys you typed went into its new window while AiTerm typed the agent command, and no agent
    started. A key seen in a background window's new session before the command goes is cleared with ⌃U first."""
    svc, it, files, r, w = stack
    created = it.create_window

    async def typed_into_while_made(*args, **kwargs):
        wid, sid = await created(*args, **kwargs)
        await it.user_types(sid, "l")
        return wid, sid

    monkeypatch.setattr(it, "create_window", typed_into_while_made)
    res = await call(r, w, "window.createTask", {"taskId": "t3", "cwd": "/wt", "agentCommand": "claude", "frame": FRAME,
                                                 "background": True})
    sid = it.windows[res["result"]["windowId"]]["sessions"][0]
    assert it.sent == [(sid, "\x15 claude\n")]


async def test_a_background_window_nobody_typed_into_gets_its_command_as_ever(stack):
    svc, it, files, r, w = stack
    res = await call(r, w, "window.createTask", {"taskId": "t3", "cwd": "/wt", "agentCommand": "claude", "frame": FRAME,
                                                 "background": True})
    sid = it.windows[res["result"]["windowId"]]["sessions"][0]
    assert it.sent == [(sid, " claude\n")]


async def test_a_foreground_window_typed_into_is_left_as_you_typed(stack, monkeypatch):
    """A window you asked for is yours to type in: nothing is cleared."""
    svc, it, files, r, w = stack
    created = it.create_window

    async def typed_into_while_made(*args, **kwargs):
        wid, sid = await created(*args, **kwargs)
        await it.user_types(sid, "l")
        return wid, sid

    monkeypatch.setattr(it, "create_window", typed_into_while_made)
    res = await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "agentCommand": "claude", "frame": FRAME})
    sid = it.windows[res["result"]["windowId"]]["sessions"][0]
    assert it.sent == [(sid, " claude\n")]


async def test_interface_background_only_changes_aiterm_sessions_and_future_tabs(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    result = await call(r, w, "interface.setMatchItermBackground", {"matchItermBackground": True}, id_=2)
    assert result["result"] == {}
    assert it.background_requests[-1] == ([sid], True)
    new_sid = await it.user_opens_tab(wid)
    assert it.background_requests[-1] == ([new_sid], True)
    await call(r, w, "interface.setMatchItermBackground", {"matchItermBackground": False}, id_=3)
    assert it.background_requests[-1] == ([sid, new_sid], False)


async def test_claude_hook_updates_status_via_pid_mapping(stack, tmp_path):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=555, title="✳ Claude Code")
    files.root.mkdir(parents=True)
    (files.root / "555.json").write_text(json.dumps({"pid": 555, "sessionId": "abc", "cwd": "/wt", "status": "idle", "updatedAt": 1}))
    await svc.tick()
    # This tick's snapshot diff legitimately emits its own session.changed (the
    # title now reads "✳ Claude Code" per user_runs) before the hook-driven one
    # below; drain it so the assertions match the event the hook itself causes.
    await next_event(r, "session.changed")
    await svc.hook_router.handle_hook("/hook/claude", {"hook_event_name": "PermissionRequest", "session_id": "abc", "cwd": "/wt",
                                                       "tool_name": "Bash"})
    payload = await next_event(r, "session.changed")
    assert payload["sessionId"] == sid and payload["state"] == "needsInput"
    assert (await call(r, w, "sessions.markSeen", {"taskId": "t1"}, id_=4))["result"] == {"changed": 0}


async def test_hook_over_http_updates_session(stack, tmp_path):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=888, title="✳ Claude Code")
    files.root.mkdir(parents=True)
    (files.root / "888.json").write_text(json.dumps({"pid": 888, "sessionId": "http-abc", "cwd": "/wt", "status": "idle", "updatedAt": 1}))
    await svc.tick()
    await next_event(r, "session.changed")  # the tick's own title-change event, per test_claude_hook_updates_status_via_pid_mapping

    status = await post_hook(svc.hooks.socket_path, "/hook/claude",
                              {"hook_event_name": "PermissionRequest", "session_id": "http-abc", "cwd": "/wt", "tool_name": "Bash"})
    assert status == 200
    payload = await next_event(r, "session.changed")
    assert payload["sessionId"] == sid and payload["state"] == "needsInput"


@pytest.mark.parametrize("agent", ["claude", "codex"])
async def test_stop_and_cleanup_commands_never_schedule_task_deletion(stack, tmp_path, agent):
    svc, it, files, r, w = stack
    worktree = tmp_path / "keep-alive"
    worktree.mkdir()
    wid = (await call(r, w, "window.createTask", {
        "taskId": "task-alive", "cwd": str(worktree), "title": "x", "frame": FRAME,
    }))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, agent, job_pid=891, title=agent)
    await svc.tick()
    events = []
    async def record(name, payload):
        events.append(name)
    svc.publisher.broadcast = record
    base = {"session_id": "agent-session", "cwd": str(worktree),
            "_aiterm_iterm_session_id": sid}
    for command in ['git ' + 'worktree remove "$WORKTREE_PATH"',
                    'echo git ' + 'worktree remove; git status',
                    'git ' + 'branch -d feat/done']:
        response = await svc.hook_router.handle_hook(f"/hook/{agent}", {**base,
            "hook_event_name": "PreToolUse", "tool_name": "Bash",
            "tool_input": {"command": command}})
        assert response is None, "ambiguous shell text must never be replaced"
    await svc.hook_router.handle_hook(f"/hook/{agent}", {**base, "hook_event_name": "Stop"})
    worktree.rmdir()
    await svc.hook_router.handle_hook(f"/hook/{agent}", {**base, "hook_event_name": "Stop"})
    assert not any(name.startswith("task.") for name in events)
    assert wid in it.windows, "even an externally removed checkout retains its window"


async def test_tick_reads_codex_context_after_a_hook_identifies_the_thread(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=104, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "SessionStart", "session_id": "thread-context", "cwd": "/wt",
        "model": "gpt-5.6", "_aiterm_iterm_session_id": sid,
    })

    rollout = svc.adapters["codex"].files.root / "2026" / "09" / "22" / "rollout-2026-09-22T09-26-25-thread-context.jsonl"
    rollout.parent.mkdir(parents=True)
    rollout.write_text("\n".join(json.dumps(record) for record in [
        {"type": "session_meta", "payload": {"id": "thread-context", "session_id": "thread-context"}},
        {"type": "event_msg", "payload": {"type": "token_count", "info": {
            "last_token_usage": {"total_tokens": 66_020}, "model_context_window": 258_400,
        }}},
    ]) + "\n")
    await svc.tick()

    assert svc.registry.get(sid).context_percent == 26


async def test_a_codex_hook_placed_only_by_directory_cannot_supply_a_saved_thread(stack):
    svc, it, files, r, w = stack
    _, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=104, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "SessionStart", "session_id": "headless-thread", "cwd": "/wt"})
    await svc.tick()
    assert svc.adapters["codex"].threads.thread(sid) is None
    assert svc.registry.get(sid).conversation_id is None


async def test_new_codex_process_cannot_reuse_the_previous_threads_context(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=106, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "SessionStart", "session_id": "old-thread", "cwd": "/wt",
        "model": "gpt-5.6", "_aiterm_iterm_session_id": sid,
    })
    rollout = svc.adapters["codex"].files.root / "2026" / "09" / "22" / "rollout-old-thread.jsonl"
    rollout.parent.mkdir(parents=True)
    rollout.write_text(json.dumps({
        "type": "event_msg", "payload": {"type": "token_count", "info": {
            "last_token_usage": {"total_tokens": 50}, "model_context_window": 100,
        }},
    }) + "\n")
    await svc.tick()
    assert svc.registry.get(sid).context_percent == 50
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "Stop", "session_id": "old-thread", "cwd": "/wt",
        "_aiterm_iterm_session_id": sid,
    })

    # The shell transition can happen entirely between daemon polls. The new process id is
    # what distinguishes this as a different Codex conversation before its first hook arrives.
    await it.user_runs(sid, "-zsh", job_pid=107, title="zsh")
    await it.user_runs(sid, "codex", job_pid=108, title="Codex")
    await svc.tick()

    assert svc.adapters["codex"].threads.thread(sid) is None
    assert svc.registry.get(sid).context_percent is None


async def codex_tab(svc, r, w, thread, pid=104):
    """A task tab whose Codex process `pid` runs `thread`, mid-turn."""
    _, sid = await task_tab(svc, r, w)
    await svc.iterm.user_runs(sid, "codex", job_pid=pid, title="⠋ Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "SessionStart", "session_id": thread, "cwd": "/wt", "_aiterm_iterm_session_id": sid})
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "UserPromptSubmit", "session_id": thread, "cwd": "/wt", "prompt": "go",
        "_aiterm_iterm_session_id": sid})
    return sid


def rollout_at(second):
    return datetime.fromisoformat(codex_at(second).replace("Z", "+00:00")).timestamp()


async def test_a_codex_background_terminal_is_on_the_tabs_work_while_it_runs(stack):
    svc, it, files, r, w = stack
    sid = await codex_tab(svc, r, w, "thread-term")
    asked = []
    svc.adapters["codex"].files.process_start = lambda pid: asked.append(pid) or rollout_at(0) - 60
    path = write_rollout(svc.adapters["codex"].files.root, "thread-term", [codex_meta("thread-term")], day="2026/09/22")
    await svc.tick()
    state = svc.registry.get(sid).state
    assert (svc.registry.get(sid).to_json()["work"], asked) == ([], [])

    with path.open("a") as stream:
        for record in (codex_cell("c1", 'text(await tools.exec_command({cmd:"npm test"}));', at=1),
                       codex_cell_output("c1", codex_running(4242), at=2)):
            stream.write(json.dumps(record) + "\n")
    await svc.tick()
    session = svc.registry.get(sid)
    assert without_runs(session.to_json()["work"]) == [{"kind": "shell", "text": "npm test", "holdsTurn": False, "idle": False}]
    assert session.state == state and asked == [104]

    with path.open("a") as stream:
        stream.write(json.dumps(codex_command_done(4242, at=9)) + "\n")
    await svc.tick()
    assert svc.registry.get(sid).to_json()["work"] == []


@pytest.mark.parametrize(("process_started", "shown"), [
    (rollout_at(5), ["make serve"]),
    (None, []),
])
async def test_a_resumed_thread_shows_only_the_terminals_its_current_process_started(stack, process_started, shown):
    svc, it, files, r, w = stack
    sid = await codex_tab(svc, r, w, "thread-resumed")
    svc.adapters["codex"].files.process_start = lambda pid: process_started
    # The earlier process died with "npm test" running: Codex never recorded its completion.
    write_rollout(svc.adapters["codex"].files.root, "thread-resumed", [
        codex_meta("thread-resumed"),
        codex_cell("c1", 'text(await tools.exec_command({cmd:"npm test"}));', at=1),
        codex_cell_output("c1", codex_running(4242), at=2),
        codex_cell("c2", 'text(await tools.exec_command({cmd:"make serve"}));', at=7),
        codex_cell_output("c2", codex_running(5151), at=8),
    ], day="2026/09/22")
    await svc.tick()
    assert [item["text"] for item in svc.registry.get(sid).to_json()["work"]] == shown


async def test_new_codex_hook_before_snapshot_binds_to_the_replacement_process(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=109, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "UserPromptSubmit", "session_id": "old-thread", "cwd": "/wt",
        "_aiterm_iterm_session_id": sid,
    })
    await svc.tick()

    # The replacement process and its first hook both arrive before the next iTerm snapshot.
    await it.user_runs(sid, "-zsh", job_pid=110, title="zsh")
    await it.user_runs(sid, "codex", job_pid=111, title="Codex")
    await svc.hook_router.handle_hook("/hook/codex", {
        "hook_event_name": "UserPromptSubmit", "session_id": "new-thread", "cwd": "/wt",
        "_aiterm_iterm_session_id": sid,
    })
    await svc.tick()

    assert svc.adapters["codex"].threads.thread(sid) == "new-thread"


async def test_tick_uses_claude_file_status_and_agent_exit(stack):
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 777, "z")
    await svc.tick()
    assert svc.registry.get(sid).state == "working"
    (files.root / "777.json").write_text(json.dumps({"pid": 777, "sessionId": "z", "cwd": "/wt", "status": "idle", "updatedAt": 2}))
    await svc.tick()
    assert svc.registry.get(sid).state == "done"
    assert (await call(r, w, "sessions.markSeen", {"taskId": "t1"}, id_=5))["result"] == {"changed": 1}
    await it.user_runs(sid, "-zsh", job_pid=1)
    svc.registry.set_state(sid, "working")
    await svc.tick()
    assert svc.registry.get(sid).state == "idle"


async def test_a_claude_trust_prompt_needs_input_until_it_is_answered(stack):
    """Claude asks whether to trust a new folder before it writes its session file or loads its
    hooks, so the screen is all that shows it."""
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=779)
    it.screens[sid] = " ❯ 1. No, exit\n   2. Yes, I trust this folder\n Enter to confirm · Esc to cancel"
    await svc.tick()
    assert svc.registry.get(sid).state == "needsInput"
    # Trusted: Claude writes its file, and the row was never in a turn.
    it.screens[sid] = " > "
    files.root.mkdir(parents=True)
    write_claude_file(files, 779, "idle", 1001)
    await svc.tick()
    assert svc.registry.get(sid).state == "idle"
    assert it.screen_reads == [sid], "a tab with a session file is past the dialog: its screen is not read"


async def test_a_claude_trust_prompt_dismissed_without_a_file_goes_back_to_idle(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=780)
    it.screens[sid] = "Do you trust the files in this folder?"
    await svc.tick()
    assert svc.registry.get(sid).state == "needsInput"
    it.screens[sid] = ""
    await svc.tick()
    assert svc.registry.get(sid).state == "idle"


async def test_a_pi_trust_prompt_needs_input_until_its_session_starts(stack):
    """PI asks whether to trust a folder with project resources before its extension's first post,
    so the screen is all that shows it -- read only until that post names the conversation."""
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "pi", job_pid=790)
    it.screens[sid] = ("Trust project folder?\n/repo/.worktrees/x\n\nThis allows pi to load .pi settings and "
                       "resources, install missing project packages, and execute project extensions.\n"
                       "→ Trust\n  Trust for this session\n  Do not trust")
    await svc.tick()
    assert svc.registry.get(sid).state == "needsInput"
    # Trusted: PI starts its session, and the row was never in a turn.
    it.screens[sid] = ""
    await svc.hook_router.handle_hook("/hook/pi", {"hook_event_name": "session_start", "reason": "startup",
                                                   "session_id": "p1", "cwd": "/wt", "_aiterm_iterm_session_id": sid})
    assert svc.registry.get(sid).state == "idle"
    reads = len(it.screen_reads)
    await svc.tick()
    assert len(it.screen_reads) == reads, "a PI tab that posted its session is past the dialog: its screen is not read"


async def test_a_pi_trust_prompt_dismissed_before_any_post_goes_back_to_idle(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "pi", job_pid=791)
    it.screens[sid] = "Trust project folder?"
    await svc.tick()
    assert svc.registry.get(sid).state == "needsInput"
    it.screens[sid] = ""
    await svc.tick()
    assert svc.registry.get(sid).state == "idle"


async def test_a_screen_that_cannot_be_read_leaves_the_row_alone(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=781)
    it.screens[sid] = "Yes, I trust this folder"
    await svc.tick()
    it.screen_error = RuntimeError("iTerm2 refused")
    await svc.tick()
    assert svc.registry.get(sid).state == "needsInput"


def write_claude_file(files, pid, status, written_at):
    path = files.root / f"{pid}.json"
    write_claude_session(files.root, pid, sessionId=f"c{pid}", cwd="/wt", status=status)
    os.utime(path, (written_at, written_at))


async def test_a_session_file_older_than_the_last_hook_does_not_override_it(stack):
    """The stack's clock stamps every hook at 1000."""
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=778)
    files.root.mkdir(parents=True)
    write_claude_file(files, 778, "idle", 900)
    await svc.tick()
    base = {"session_id": "c778", "cwd": "/wt"}

    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.tick()
    assert svc.registry.get(sid).state == "working", "the previous turn's idle file must not end this one"

    write_claude_file(files, 778, "busy", 999)
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "PermissionRequest"})
    await svc.tick()
    assert svc.registry.get(sid).state == "needsInput"

    # Answered: Claude rewrites its file, and no hook reports the resume.
    write_claude_file(files, 778, "busy", 1001)
    await svc.tick()
    assert svc.registry.get(sid).state == "working"


def _usage_of(snapshot: dict, vendor: str) -> dict | None:
    return next((entry["usage"] for entry in snapshot["readings"] if entry["vendor"] == vendor), None)


async def test_statusline_updates_usage_and_broadcasts(stack):
    svc, it, files, r, w = stack
    await svc.hook_router.handle_hook("/statusline", {"session_id": "abc", "model": {"id": "claude-opus-5"},
                                                      "rate_limits": {"five_hour": {"used_percentage": 23, "resets_at": 99}}})
    payload = await next_event(r, "usage.changed")
    assert _usage_of(payload, "claude")["fiveHour"] == {"usedPercent": 23, "resetsAt": 99}
    assert _usage_of((await call(r, w, "usage.get", id_=6))["result"], "claude")["fiveHour"]["usedPercent"] == 23


async def test_statusline_hangs_the_context_fill_on_the_session(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=666, title="✳ Claude Code")
    files.root.mkdir(parents=True)
    (files.root / "666.json").write_text(json.dumps({"pid": 666, "sessionId": "ctx-abc", "cwd": "/wt", "status": "idle", "updatedAt": 1}))
    await svc.tick()
    await next_event(r, "session.changed")  # the tick's own title change, per the tests above

    # No rate limits at all: the context fill alone must still reach the session, because
    # `context_window` and `rate_limits` arrive independently on the same payload.
    await svc.hook_router.handle_hook("/statusline", {"session_id": "ctx-abc", "cwd": "/wt",
                                          "context_window": {"used_percentage": 42}})
    payload = await next_event(r, "session.changed")
    assert payload["sessionId"] == sid and payload["contextPercent"] == 42


async def test_statusline_hangs_the_context_fill_on_a_terminal_session(stack):
    # A terminal's tab carries no task tag. Claude started in it still resolves by pid, and the
    # fill stays on that session alone for the app to match to the terminal by window.
    svc, it, files, r, w = stack
    terminal = {"projectId": "p1", "cwd": "/repo", "title": "Terminal", "frame": FRAME}
    wid = (await call(r, w, "window.createTerminal", terminal))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "claude", job_pid=777, title="✳ Claude Code")
    files.root.mkdir(parents=True)
    (files.root / "777.json").write_text(json.dumps({"pid": 777, "sessionId": "ctx-term", "cwd": "/repo", "status": "idle",
                                                     "updatedAt": 1}))
    await svc.tick()
    await next_event(r, "session.changed")

    await svc.hook_router.handle_hook("/statusline", {"session_id": "ctx-term", "cwd": "/repo",
                                          "context_window": {"used_percentage": 23}})
    payload = await next_event(r, "session.changed")
    assert payload["sessionId"] == sid and payload["windowId"] == wid
    assert payload["taskId"] is None and payload["contextPercent"] == 23


async def test_errors(stack):
    svc, it, files, r, w = stack
    assert (await call(r, w, "window.activate", {"windowId": "nope"}))["error"]["code"] == "not_found"
    # Retry quickly, so the loop makes several attempts while iTerm2 is away.
    svc.supervisor.reconnect_seconds = 0.001
    await it.disconnect()
    created = await call(r, w, "window.createTask", {"taskId": "t", "cwd": "/", "title": "t", "frame": FRAME}, id_=2)
    assert created["error"]["code"] == "iterm_unavailable"
    # The reconnect loop never opens iTerm2 after a disconnect: it connects once the person starts it.
    await asyncio.sleep(0.05)
    await it.reconnect()
    await wait_until(lambda: svc.supervisor.version is not None)
    assert svc.supervisor.launch_iterm.calls == 0


async def test_window_closed_event_when_last_session_goes(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await it.close_window(wid)
    await svc.tick()
    payload = await next_event(r, "window.closed")
    assert payload["windowId"] == wid


async def test_activating_a_session_selects_its_tab_and_raises_its_window(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    terminal = {"projectId": "p1", "cwd": "/", "title": "y", "frame": FRAME}
    other = (await call(r, w, "window.createTerminal", terminal, id_=2))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    docs = (await call(r, w, "tab.create", {"windowId": wid, "tabKey": "docs"}, id_=3))["result"]["sessionId"]
    assert it.windows[wid]["current"] == docs and it.windows[other]["active"]

    assert (await call(r, w, "session.activate", {"sessionId": first}, id_=4)) == {"id": 4, "result": {}}
    assert it.windows[wid]["current"] == first and it.windows[wid]["active"] and not it.windows[other]["active"]
    assert (await call(r, w, "session.activate", {"sessionId": "nope"}, id_=5))["error"]["code"] == "not_found"
    assert (await call(r, w, "session.activate", {}, id_=6))["error"]["code"] == "bad_params"


async def test_externally_activated_window_is_broadcast_to_the_app(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await it.user_activates_window(wid)
    assert await next_event(r, "window.activated") == {"windowId": wid}


async def test_concurrent_ticks_emit_window_closed_once(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await it.close_window(wid)
    await asyncio.gather(svc.tick(), svc.tick())
    closed = []
    while True:
        try:
            msg = json.loads(await asyncio.wait_for(r.readline(), 0.2))
        except TimeoutError:
            break
        if msg.get("event") == "window.closed":
            closed.append(msg["payload"])
    assert closed == [{"windowId": wid}]


async def test_user_tab_in_a_terminal_window_is_tagged_and_redirected(stack):
    # Cmd+T in a terminal window inherits its project's directory and tags.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME}))["result"]["windowId"]
    sid = await it.user_opens_tab(wid, cwd="/Users/me")
    assert (sid, " cd /repo && clear\n") in it.sent
    assert it.sessions[sid].user_vars == {"aiterm_project": "p1"}
    await svc.tick()
    assert [s["projectId"] for s in (await call(r, w, "sessions.list", id_=3))["result"]] == ["p1", "p1"]


async def test_daemon_created_tab_in_a_terminal_window_carries_the_project_tag(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME}))["result"]["windowId"]
    sid = (await call(r, w, "tab.create", {"windowId": wid}, id_=2))["result"]["sessionId"]
    assert it.sessions[sid].user_vars == {"aiterm_project": "p1"}


async def test_create_terminal_titles_the_window_with_the_given_name(stack):
    svc, it, files, r, w = stack
    terminal = {"projectId": "p1", "cwd": "/repo", "title": "Logs", "frame": FRAME}
    wid = (await call(r, w, "window.createTerminal", terminal))["result"]["windowId"]
    assert it.sessions[it.windows[wid]["sessions"][0]].title == "Logs"


async def test_branch_titles_only_change_aiterm_managed_tabs(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "old", "frame": FRAME}))["result"]["windowId"]
    managed = it.windows[wid]["sessions"][0]
    _, unmanaged = await it.create_window("/other", "Other", {}, it.windows[wid]["frame"])
    await svc.tick()

    result = await call(r, w, "sessions.setTitles", {"titles": [
        {"sessionId": managed, "title": "feat/live-branch"},
        {"sessionId": unmanaged, "title": "must-not-change"},
        {"sessionId": "already-closed", "title": "stale"},
    ]}, id_=2)

    assert result["result"] == {"changed": 1}
    assert it.titles == {managed: "feat/live-branch"}


async def test_unchanged_branch_titles_are_not_reapplied(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "old", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    titles = {"titles": [{"sessionId": sid, "title": "main"}]}

    assert (await call(r, w, "sessions.setTitles", titles, id_=2))["result"] == {"changed": 1}
    # The app re-sends every title every couple of seconds; iTerm2 already shows this one.
    assert (await call(r, w, "sessions.setTitles", titles, id_=3))["result"] == {"changed": 0}
    assert it.title_calls == 1
    assert (await call(r, w, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "feat/x"}]}, id_=4))["result"] == {"changed": 1}

    # A reconnect may be a restarted iTerm2, which has forgotten every title.
    await it.disconnect()
    await it.reconnect()
    await wait_until(lambda: svc.supervisor.version is not None)
    assert (await call(r, w, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "feat/x"}]}, id_=5))["result"] == {"changed": 1}


async def test_a_closed_sessions_applied_title_is_forgotten(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "old", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await call(r, w, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "main"}]}, id_=2)
    await it.close_window(wid)
    await svc.tick()
    assert sid not in svc.windows._applied_titles


async def test_daemon_created_tab_is_not_redirected(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    res = await call(r, w, "tab.create", {"windowId": wid, "agentCommand": "claude"}, id_=2)
    sid = res["result"]["sessionId"]
    await svc.windows.on_new_session(sid)
    sent_for_sid = [text for (s, text) in it.sent if s == sid]
    assert " claude\n" in sent_for_sid
    assert not any(text.startswith(" cd ") for text in sent_for_sid)


async def test_tab_create_opens_in_the_directory_it_is_given(stack):
    # A review opened in its task's window must start in the task's worktree: its command may read
    # its prompt from `.aiterm/first-prompt.md` there. The active tab can be anywhere by then.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    it.sessions[first].cwd = "/elsewhere"
    await svc.tick()
    sid = (await call(r, w, "tab.create", {"windowId": wid, "cwd": "/wt", "agentCommand": "claude"}, id_=2))["result"]["sessionId"]
    assert it.sessions[sid].cwd == "/wt"
    assert it.sessions[sid].user_vars == {"aiterm_task": "t1"}
    assert (sid, " claude\n") in it.sent


async def test_an_extra_worker_tab_carries_its_task_and_its_own_key(stack):
    # An Operator's extra worker tab (open_tab) is its task's, and told apart from the task's first
    # worker and from its other extra tabs by its key; a tab you open beside it inherits no key.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    review = (await call(r, w, "tab.create", {"windowId": wid, "cwd": "/wt", "tabKey": "review"}, id_=2))["result"]["sessionId"]
    docs = (await call(r, w, "tab.create", {"windowId": wid, "cwd": "/wt", "tabKey": "docs"}, id_=3))["result"]["sessionId"]
    assert it.sessions[review].user_vars == {"aiterm_task": "t1", "aiterm_tab": "review"}
    yours = await it.user_opens_tab(wid)
    await it.settle()
    listed = {s["sessionId"]: s for s in (await call(r, w, "sessions.list", id_=4))["result"]}
    assert {sid: (s["taskId"], s["tabKey"]) for sid, s in listed.items()} == {
        first: ("t1", None), review: ("t1", "review"), docs: ("t1", "docs"), yours: ("t1", None)}


async def test_an_extra_worker_tab_asked_for_again_is_the_one_already_open(stack):
    # A request whose answer was lost is asked again: the tab tagged with its task and key is the
    # answer, never a second tab beside it.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    params = {"windowId": wid, "cwd": "/wt", "tabKey": "review", "agentCommand": "claude"}
    sid = (await call(r, w, "tab.create", params, id_=2))["result"]["sessionId"]
    assert (await call(r, w, "tab.create", params, id_=3))["result"]["sessionId"] == sid
    assert len(it.windows[wid]["sessions"]) == 2
    assert [text for (s, text) in it.sent if s == sid] == [" claude\n"]
    other = (await call(r, w, "tab.create", params | {"tabKey": "docs"}, id_=4))["result"]["sessionId"]
    assert other != sid and len(it.windows[wid]["sessions"]) == 3


async def test_a_background_tab_leaves_its_window_on_the_tab_you_were_on(stack):
    # An Operator's worker opens behind your work: its window keeps the tab it had current, and
    # iTerm2 is not brought forward (the bridge asks iTerm2 not to select the new tab).
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    background = {"windowId": wid, "cwd": "/wt", "tabKey": "review", "background": True}
    sid = (await call(r, w, "tab.create", background, id_=2))["result"]["sessionId"]
    assert sid in it.sessions and it.windows[wid]["current"] == first
    front = (await call(r, w, "tab.create", {"windowId": wid, "cwd": "/wt"}, id_=3))["result"]["sessionId"]
    assert it.windows[wid]["current"] == front


async def test_tab_create_race_with_notification_during_create_is_not_redirected(stack):
    # I1: the real ItermBridge.create_tab() creates the tab (which fires the
    # new-session notification) and only *then* tags the session - so the
    # notification for a daemon-created tab's own session can arrive
    # untagged, during create_tab()'s await, before _h_tab_create gets to
    # record the session in _self_created. Reproduce that exact ordering
    # (FakeIterm normally tags atomically at creation, which would hide this
    # race) and assert the redirect - which would otherwise race the
    # agentCommand send right below it - is still skipped.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]

    async def racing_create_tab(window_id, tags, cwd=None, background=False):
        cwd = cwd or it.sessions[it.windows[window_id]["sessions"][0]].cwd
        sid = await it._add_session(window_id, cwd, {}, command_line="-zsh", title="zsh")  # untagged, like the real bridge
        for cb in it._new_cbs:
            await cb(sid)  # notification fires before the tag is applied
        it.sessions[sid].user_vars.update(tags)
        return sid

    it.create_tab = racing_create_tab

    res = await call(r, w, "tab.create", {"windowId": wid, "agentCommand": "claude"}, id_=2)
    sid = res["result"]["sessionId"]
    sent_for_sid = [text for (s, text) in it.sent if s == sid]
    assert " claude\n" in sent_for_sid
    assert not any(text.startswith(" cd ") for text in sent_for_sid)


@pytest.mark.parametrize("kind", ["helper", "tab"])
async def test_notification_resuming_after_create_tab_returns_is_not_redirected(stack, kind):
    # I1 concurrent race: on_new_session starts before create_tab returns (passing the initial
    # _self_created check), reads the still-untagged session_info, and resumes after create_tab
    # has cleared _creating_in[wid] and _set_up_created has recorded sid in _self_created.
    # Without re-checking _self_created after awaiting session_info, on_new_session types a
    # `cd <anchor_cwd> && clear` redirect into the newly created tab before its own command runs.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    main_sid = it.windows[wid]["sessions"][0]
    svc.registry.set_agent_cwd(main_sid, "/other/non-git-dir")

    read_before_tag = asyncio.Event()
    resume_after_create = asyncio.Event()
    real_session_info = it.session_info

    async def slow_session_info(sid):
        info = await real_session_info(sid)
        assert info is not None
        # Real ItermBridge builds a fresh user_vars dict per read; snapshot it before _tag runs.
        info = dc_replace(info, user_vars=dict(info.user_vars))
        read_before_tag.set()
        await resume_after_create.wait()
        return info

    it.session_info = slow_session_info

    notification_tasks: list[asyncio.Task[None]] = []

    async def racing_create_tab(window_id, tags, cwd=None, background=False):
        cwd = cwd or it.sessions[it.windows[window_id]["sessions"][0]].cwd
        sid = await it._add_session(window_id, cwd, {}, command_line="-zsh", title="zsh")
        notification_tasks.extend(asyncio.create_task(cb(sid)) for cb in it._new_cbs)
        await read_before_tag.wait()
        it.sessions[sid].user_vars.update(tags)
        return sid

    it.create_tab = racing_create_tab

    # Resume on_new_session once _create_tab has cleared _creating_in and entered _set_up_created's tick.
    real_tick = svc.windows.tick

    async def release_on_tick():
        resume_after_create.set()
        await asyncio.sleep(0)
        return await real_tick()

    svc.windows.tick = release_on_tick

    if kind == "helper":
        reply = await svc.windows.create_helper_tab(wid, "t1", "/wt", "psg-review-123", "node review.mjs --here; exit")
        sid, expected = reply["sessionId"], " node review.mjs --here; exit\n"
    else:
        res = await call(r, w, "tab.create", {"windowId": wid, "cwd": "/wt", "agentCommand": "claude"}, id_=2)
        sid, expected = res["result"]["sessionId"], " claude\n"

    await asyncio.gather(*notification_tasks)
    sent_for_sid = [text for (s, text) in it.sent if s == sid]
    assert sent_for_sid == [expected]
    assert sid not in svc.windows._self_created


async def test_daemon_created_tab_is_not_redirected_when_iterm_announces_it_by_default(stack):
    # The same race as above, with nothing hand-built: FakeIterm announces a tab the daemon creates
    # while the create is still awaiting, as the library does, so an agent command is never raced
    # by a `cd` redirect on the default path.
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    sid = (await call(r, w, "tab.create", {"windowId": wid, "agentCommand": "claude"}, id_=2))["result"]["sessionId"]
    await it.settle()
    assert [text for (s, text) in it.sent if s == sid] == [" claude\n"]
    assert it.sessions[sid].user_vars == {"aiterm_task": "t1"}


async def test_a_window_the_daemon_created_is_in_the_registry_once_its_announcement_is_handled(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await it.settle()
    assert {s.window_id for s in svc.registry.all()} == {wid}
    assert not it.sent


async def test_a_window_closed_in_iterm_is_announced_and_leaves_the_registry(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await it.settle()
    await it.close_window(wid)
    await it.settle()
    assert not svc.registry.all()
    assert (await next_event(r, "window.closed"))["windowId"] == wid


async def test_a_tab_renumbered_by_a_close_gets_its_title_applied_again(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    second = (await call(r, w, "tab.create", {"windowId": wid}, id_=2))["result"]["sessionId"]
    await it.settle()
    titles = {"titles": [{"sessionId": first, "title": "a"}, {"sessionId": second, "title": "b"}]}
    assert (await call(r, w, "sessions.setTitles", titles, id_=3))["result"] == {"changed": 2}
    await it.user_closes_session(first)
    await svc.tick()
    only_second = {"titles": [{"sessionId": second, "title": "b"}]}
    assert (await call(r, w, "sessions.setTitles", only_second, id_=4))["result"] == {"changed": 1}


async def test_closing_a_pane_leaves_the_other_tabs_titles_alone(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    second = (await call(r, w, "tab.create", {"windowId": wid}, id_=2))["result"]["sessionId"]
    pane = await it.add_pane(wid, tab_index=0)
    await it.settle()
    titles = {"titles": [{"sessionId": first, "title": "a"}, {"sessionId": second, "title": "b"}]}
    assert (await call(r, w, "sessions.setTitles", titles, id_=3))["result"] == {"changed": 2}
    await it.user_closes_session(pane)
    await svc.tick()
    assert (await call(r, w, "sessions.setTitles", titles, id_=4))["result"] == {"changed": 0}


async def test_user_tab_in_other_window_is_redirected_during_unrelated_create(stack):
    # The global _PENDING_WINDOW gate this replaced blocked the tag+redirect
    # for *every* window while any window.createTask/createTerminal call was
    # in flight, not just the one being created. Reproduce a user opening a
    # tab in an already-tagged window while a second, unrelated window is
    # still being created, and assert the first window's tab is still
    # tagged+redirected (the per-window `_creating_in` gate that remains only
    # covers the window actually being created).
    svc, it, files, r, w = stack
    wid1 = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt1", "title": "x", "frame": FRAME}))["result"]["windowId"]

    real_create_window = it.create_window
    captured: dict[str, str] = {}

    async def create_window_with_race(cwd, title, tags, frame, background=False):
        # Fire the race before the second window exists at all, i.e. well
        # before its (still-unknown) window id could ever be recorded.
        captured["sid"] = await it.user_opens_tab(wid1, cwd="/Users/me")
        return await real_create_window(cwd, title, tags, frame, background=background)

    it.create_window = create_window_with_race

    await call(r, w, "window.createTask", {"taskId": "t2", "cwd": "/wt2", "title": "y", "frame": FRAME}, id_=2)

    other_sid = captured["sid"]
    assert (other_sid, " cd /wt1 && clear\n") in it.sent
    assert it.sessions[other_sid].user_vars == {"aiterm_task": "t1"}


async def test_codex_usage_is_read_from_the_rollout_file_on_tick(tmp_path, make_service):
    # Codex writes its account rate limits into every `token_count` record of its rollout
    # file. That is the whole feed: no subprocess, and the number's age is the record's own
    # timestamp rather than the moment the daemon looked.
    from tests.builders import (
        rate_limited,
        write_rollout,
    )
    root = tmp_path / "codex-sessions"
    path = write_rollout(root, "thread-1", [rate_limited({"used_percent": 52.0, "window_minutes": 10080, "resets_at": 1790582049},
                                                         plan="self_serve_business_prolite")])
    svc = make_service(codex_files=CodexSessionFiles(root))
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    await svc.tick()
    assert _usage_of((await call(r, w, "usage.get"))["result"], "codex") == {
        "fiveHour": None, "sevenDay": {"usedPercent": 52, "resetsAt": 1790582049},
        "spend": None, "updatedAt": 1790087469, "retrievalFailure": None}
    # Codex's next turn appends a record; the next tick announces it.
    with path.open("a") as stream:
        stream.write(json.dumps(rate_limited({"used_percent": 53.0, "window_minutes": 10080, "resets_at": 1790582049},
                                             timestamp="2026-09-22T14:31:59.215Z")) + "\n")
    await svc.tick()
    payload = await asyncio.wait_for(next_event(r, "usage.changed"), 3)
    assert _usage_of(payload, "codex")["sevenDay"] == {"usedPercent": 53, "resetsAt": 1790582049}
    assert _usage_of(payload, "codex")["updatedAt"] == 1790087519
    w.close()


async def test_tick_publishes_the_claude_session_files_cwd(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "claude", job_pid=4242)
    files.root.mkdir(parents=True)
    (files.root / "4242.json").write_text(json.dumps(
        {"pid": 4242, "sessionId": "abc", "cwd": "/repo/.worktrees/feat", "status": "idle", "updatedAt": 1}))
    await svc.tick()
    # iTerm2 still reports the shell's directory; the agent's own is what moved.
    assert svc.registry.get(sid).cwd == "/repo"
    assert svc.registry.get(sid).agent_cwd == "/repo/.worktrees/feat"
    assert svc.registry.get(sid).to_json()["agentCwd"] == "/repo/.worktrees/feat"


async def test_a_hook_cwd_change_during_a_claude_file_read_is_not_overwritten(make_service, monkeypatch):
    svc = make_service()
    it, files = svc.iterm, svc.adapters["claude"].files
    _, sid = await it.create_window("/wt", "x", {"aiterm_task": "t1"}, Frame(0, 0, 10, 10))
    await it.user_runs(sid, "claude", job_pid=4242)
    files.root.mkdir(parents=True)
    (files.root / "4242.json").write_text(json.dumps(
        {"pid": 4242, "sessionId": "abc", "cwd": "/wt", "status": "busy"}))
    await svc.tick()
    hook = {"hook_event_name": "UserPromptSubmit", "session_id": "abc", "cwd": "/wt"}
    await svc.hook_router.handle_hook("/hook/claude", hook)
    session = svc.registry.get(sid)
    identity = session.agent, session.job_pid, session.conversation_id
    read, reading, release = files.read, asyncio.Event(), threading.Event()
    loop, loop_thread = asyncio.get_running_loop(), threading.get_ident()

    def held(pid):
        result = read(pid)
        # Hook placement also checks the indexed file on the loop; hold only the tick's worker.
        if threading.get_ident() != loop_thread:
            loop.call_soon_threadsafe(reading.set)
            assert release.wait(5), "the hook must release the captured file reading"
        return result

    monkeypatch.setattr(files, "read", held)
    tick = asyncio.create_task(svc.tick())
    try:
        await asyncio.wait_for(reading.wait(), 5)
        await svc.hook_router.handle_hook("/hook/claude", {**hook, "cwd": "/wt/.worktrees/new"})
        assert (session.agent, session.job_pid, session.conversation_id) == identity
        assert session.agent_cwd == "/wt/.worktrees/new"
    finally:
        release.set()
        await tick
    assert svc.registry.get(sid).agent_cwd == "/wt/.worktrees/new"


async def test_a_codex_permission_hook_during_a_claude_file_read_survives_the_snapshot_title(make_service, monkeypatch):
    svc = make_service()
    it, files = svc.iterm, svc.adapters["claude"].files
    _, claude = await it.create_window("/wt", "Claude", {"aiterm_task": "t1"}, Frame(0, 0, 10, 10))
    _, codex = await it.create_window("/wt2", "Codex", {"aiterm_task": "t2"}, Frame(0, 0, 10, 10))
    await it.user_runs(claude, "claude", job_pid=4242)
    await it.user_runs(codex, "codex", job_pid=4243, title="⠋ Codex")
    files.root.mkdir(parents=True)
    (files.root / "4242.json").write_text(json.dumps(
        {"pid": 4242, "sessionId": "abc", "cwd": "/wt", "status": "busy"}))
    await svc.tick()
    assert svc.registry.get(codex).state == "working"
    read, reading, release = files.read, asyncio.Event(), threading.Event()
    loop = asyncio.get_running_loop()

    def held(pid):
        result = read(pid)
        loop.call_soon_threadsafe(reading.set)
        assert release.wait(5), "the permission hook must release the captured file reading"
        return result

    monkeypatch.setattr(files, "read", held)
    tick = asyncio.create_task(svc.tick())
    try:
        await asyncio.wait_for(reading.wait(), 5)
        await svc.hook_router.handle_hook("/hook/codex", {
            "hook_event_name": "PermissionRequest", "session_id": "thread", "cwd": "/wt2",
            "_aiterm_iterm_session_id": codex,
        })
        assert svc.registry.get(codex).state == "needsInput"
    finally:
        release.set()
        await tick
    assert svc.registry.get(codex).state == "needsInput"
    await it.user_runs(codex, "codex", job_pid=4243, title="Codex")
    await svc.tick()
    assert svc.registry.get(codex).state == "needsInput"


async def test_cmd_t_inherits_the_active_tabs_agent_directory(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "claude", job_pid=4242)
    files.root.mkdir(parents=True)
    (files.root / "4242.json").write_text(json.dumps(
        {"pid": 4242, "sessionId": "abc", "cwd": "/repo/.worktrees/feat", "status": "idle", "updatedAt": 1}))
    await svc.tick()  # learns the agent's directory, and that this tab is the current one
    new_sid = await it.user_opens_tab(wid)  # Cmd+T, which lands in $HOME
    sent = [text for target, text in it.sent if target == new_sid]
    assert sent and "/repo/.worktrees/feat" in sent[0]


async def test_cmd_t_follows_the_tab_the_user_switched_to(stack):
    svc, it, files, r, w = stack
    task = {"taskId": "t1", "cwd": "/repo/.worktrees/feat", "title": "x", "frame": FRAME}
    wid = (await call(r, w, "window.createTask", task))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    second = await it.user_opens_tab(wid)
    it.sessions[second].cwd = "/repo"  # the user cd'd this tab back to the repo root
    await svc.tick()
    it.user_selects_tab(second)
    await svc.tick()
    third = await it.user_opens_tab(wid)
    sent = [text for target, text in it.sent if target == third]
    # Not the first tab's worktree, which is what the old "window's first session" rule gave.
    assert sent == [" cd /repo && clear\n"]
    assert it.sessions[first].cwd == "/repo/.worktrees/feat"


async def test_task_window_retry_and_reconnect_never_replay_prompt(stack, make_service):
    svc, it, files, r, w = stack
    params = {"taskId": "stable-task", "cwd": "/wt", "title": "x", "frame": FRAME,
              "agentCommand": "agent original-prompt"}
    first = await svc.windows.create_task(params)
    replies = await asyncio.gather(*(svc.windows.create_task(params) for _ in range(6)))
    assert all(reply == first for reply in replies)
    assert len(it.windows) == 1
    assert sum(text == " agent original-prompt\n" for _, text in it.sent) == 1
    # A second daemon over the same iTerm2 is a restart: it starts with an empty registry, and the
    # window's tagged session is all it needs to find the window again.
    restarted = make_service(iterm=it)
    assert restarted.registry.all() == []
    assert await restarted.windows.create_task(params) == first
    assert len(it.windows) == 1
    assert sum(text == " agent original-prompt\n" for _, text in it.sent) == 1


async def test_bootstrap_snapshot_contains_live_tags_and_protocol(stack):
    svc, it, files, r, w = stack
    await svc.windows.create_task({"taskId": "stable-task", "cwd": "/wt", "title": "x", "frame": FRAME})
    result = (await call(r, w, "workspace.snapshot"))["result"]
    assert result["protocolVersion"] == 1 and result["connected"]
    # Settings names the iTerm2 it is connected to, and every snapshot event would otherwise drop it.
    assert result["itermVersion"] == "3.7.2"
    assert result["sessions"][0]["taskId"] == "stable-task"
    assert "usage" in result


async def test_a_failing_codex_usage_read_does_not_stop_session_polling(stack):
    svc, it, files, r, w = stack

    class Broken(CodexSessionFiles):
        def rate_limits(self):
            raise OverflowError("cannot convert float infinity to integer")

    svc.adapters["codex"].files = Broken(files.root.parent / "codex-sessions")
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await it.close_window(wid)
    await svc.tick()
    assert svc.registry.all() == []
    assert "infinity" in _usage_of(svc.usage.snapshot(), "codex")["retrievalFailure"]["message"]


@pytest.mark.parametrize("method", ["workspace.snapshot", "sessions.list"])
async def test_session_queries_survive_a_failing_tick(stack, caplog, method):
    svc, it, files, r, w = stack
    await svc.windows.create_task({"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME})

    async def broken_snapshot():
        raise RuntimeError("iterm2 library bug")

    it.snapshot = broken_snapshot
    with caplog.at_level("ERROR", logger="aitermd.service"):
        result = (await call(r, w, method))["result"]
    sessions = result["sessions"] if method == "workspace.snapshot" else result
    assert sessions[0]["taskId"] == "t1"
    assert any("tick failed" in rec.getMessage() for rec in caplog.records)


async def test_a_new_claude_process_in_the_tab_is_not_held_working_by_the_old_ones_subagent(stack):
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 901, "old")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/claude", {"hook_event_name": "SubagentStart", "session_id": "old", "cwd": "/wt",
                                                       "agent_id": "lost"})

    # The process is killed with its child: no SubagentStop ever arrives.
    await it.user_runs(sid, "claude", job_pid=902)
    (files.root / "902.json").write_text(json.dumps({"pid": 902, "sessionId": "new", "cwd": "/wt", "status": "busy", "updatedAt": 2}))
    await svc.tick()
    (files.root / "902.json").write_text(json.dumps({"pid": 902, "sessionId": "new", "cwd": "/wt", "status": "idle", "updatedAt": 3}))
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


@pytest.mark.parametrize("method,params", [
    ("window.activate", None),
    ("window.activate", {}),
    ("window.activate", {"windowId": 7}),
    ("window.setFrame", {"windowId": "w1", "frame": {"x": 1}}),
    ("window.setFrame", {"windowId": "w1", "frame": "wide"}),
    ("window.setFrame", {"windowId": "w1", "frame": {**FRAME, "w": float("nan")}}),
    ("window.setFrame", {"windowId": "w1", "frame": {**FRAME, "h": True}}),
    ("window.createTask", {"taskId": "t", "cwd": "/", "frame": {"x": "a", "y": 0, "w": 0, "h": 0}}),
    ("window.createTerminal", {"cwd": "/", "frame": FRAME}),
    ("tab.create", {"windowId": "w1", "agentCommand": 5}),
    ("tab.create", {"windowId": "w1", "cwd": 5}),
    ("sessions.markSeen", {"taskId": None}),
    ("sessions.setTitles", {"titles": "main"}),
])
async def test_malformed_params_are_bad_params_not_internal_errors(stack, method, params):
    svc, it, files, r, w = stack
    assert (await call(r, w, method, params))["error"]["code"] == "bad_params"


async def test_set_titles_skips_malformed_items(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    result = await call(r, w, "sessions.setTitles", {"titles": ["junk", None, {"sessionId": sid, "title": "main"}]}, id_=2)
    assert result["result"] == {"changed": 1}


async def test_a_failing_window_activated_broadcast_is_contained(stack, caplog):
    svc, it, files, r, w = stack

    async def broken(*_):
        raise RuntimeError("broadcast failed")

    svc.rpc.broadcast = broken
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await svc._on_window_activated("w1")  # must not raise into the iTerm2 library's dispatch
    assert any("w1" in rec.getMessage() for rec in caplog.records)


async def test_closed_sessions_leave_nothing_behind(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=301, title="Codex")
    await svc.tick()
    for event in ("SessionStart", "SubagentStart"):
        await svc.hook_router.handle_hook("/hook/codex", {"hook_event_name": event, "session_id": "thread-z", "cwd": "/wt",
                                              "agent_id": "child", "_aiterm_iterm_session_id": sid})
    await call(r, w, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "main"}]}, id_=2)
    await svc.tick()

    await it.close_window(wid)
    await svc.tick()
    assert sid not in svc.windows._self_created and sid not in svc.windows._applied_titles
    assert svc.status.turn(sid) is None
    assert not svc.resolver._pins and not svc.adapters["codex"].threads._bindings and not svc.adapters["codex"].threads._written
    assert not svc.adapters["codex"].files._paths and not svc.adapters["codex"].files._missed and not svc.adapters["codex"].files._rollouts


async def test_a_hook_socket_in_use_leaves_no_rpc_socket_behind(make_service, sock_dir):
    from pathlib import Path
    from aitermd.hook_client import prepare_endpoint
    path = Path(sock_dir) / "private/hooks.sock"
    prepare_endpoint(path)
    blocker = await asyncio.start_unix_server(lambda r, w: w.close(), path=str(path))
    path.chmod(0o600)
    try:
        svc = make_service(hooks=HookServer(on_post=None, socket_path=path))
        with pytest.raises(OSError):
            await svc.start()
        assert not os.path.exists(svc.rpc.path)
        assert path.exists()
    finally:
        blocker.close()
        await blocker.wait_closed()


async def test_a_compaction_mid_turn_keeps_the_turn_open_for_its_subagents(stack):
    """Claude reports SessionStart with `source: compact` in the middle of a turn. Its background
    children are still running, so the foreground Stop must stay deferred until the last one ends."""
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 911, "c1")
    await svc.tick()
    base = {"session_id": "c1", "cwd": "/wt"}
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStart", "agent_id": "child"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SessionStart", "source": "compact"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop"})
    assert svc.registry.get(sid).state == "working"
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStop", "agent_id": "child"})
    assert svc.registry.get(sid).state == "done"


async def test_a_subagent_killed_without_subagent_stop_no_longer_holds_its_row(stack, tmp_path):
    """Claude's stream watchdog kills a stalled background child: its transcript ends in an
    interruption and no SubagentStop is ever sent. The tick finds that and lands the deferred done."""
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 931, "c1")
    await svc.tick()
    base = {"session_id": "c1", "cwd": "/wt", "transcript_path": str(tmp_path / "c1.jsonl")}
    child = tmp_path / "c1" / "subagents" / "agent-a1.jsonl"
    child.parent.mkdir(parents=True)
    child.write_text(json.dumps({"type": "user", "message": {"content": "Fix it"}}) + "\n")
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStart", "agent_id": "a1"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop"})
    await svc.tick()
    assert svc.registry.get(sid).state == "working", "the child is alive: its transcript is still open"
    with child.open("a") as f:
        f.write(json.dumps({"type": "user", "message": {"content": [{"type": "text", "text": "[Request interrupted by user]"}]}}) + "\n")
    # The file's mtime must be later than the daemon's clock at SubagentStart (1000 in these tests).
    os.utime(child, (2000, 2000))
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


# A background child's records as Claude Code 2.1.308 writes them to its transcript (a run of 22 Oct 2026).
CHILD_REPORT = {"type": "assistant", "isSidechain": True, "agentId": "a1",
                "message": {"role": "assistant", "content": [{"type": "text", "text": "### Spec Compliance"}]}}
CHILD_REMINDED = {"type": "user", "isSidechain": True, "agentId": "a1", "isMeta": True, "message": {"role": "user", "content": (
    "[handback-send-enforce] Your report has not been delivered. Call SubagentHandback({message: <your full report>}) now; "
    "the call ends your run.")}}
CHILD_STOPPED = {"type": "attachment", "isSidechain": True, "agentId": "a1", "attachment": {
    "type": "hook_success", "hookName": "SubagentStop", "hookEvent": "SubagentStop", "exitCode": 200}}
CHILD_REQUEST = {"type": "api-request", "agentId": "a1", "querySource": "agent:builtin:general-purpose"}
CHILD_HANDS_BACK = {"type": "assistant", "isSidechain": True, "agentId": "a1", "message": {"role": "assistant", "content": [
    {"type": "tool_use", "id": "toolu_1", "name": "SubagentHandback", "input": {"message": "### Spec Compliance"}}]}}
CHILD_HANDED_BACK = {"type": "user", "isSidechain": True, "agentId": "a1", "message": {"role": "user", "content": [
    {"tool_use_id": "toolu_1", "type": "tool_result",
     "content": [{"type": "text", "text": '{"success":true,"message":"Report delivered to your caller."}'}]}]}}


async def test_a_child_run_on_after_its_subagent_stop_keeps_its_task_working(stack, tmp_path):
    """Claude Code 2.1.308 fires a background child's SubagentStop when its turn ends without handing back its
    report, then reminds it and runs it on: the stop after the hand-back is its end. On 22 Oct 2026 its task read
    done, ready for acceptance, for the 11 s between the two."""
    svc, it, files, r, w = stack
    sid, base, child = await _claude_child_in_background(svc, r, w, tmp_path, 941)
    stop = {**base, "hook_event_name": "SubagentStop", "agent_id": "a1"}
    await svc.hook_router.handle_hook("/hook/claude", stop)
    assert svc.registry.get(sid).state == "working"
    _append(child, CHILD_REPORT, CHILD_REMINDED, CHILD_STOPPED)
    await svc.tick()
    assert svc.registry.get(sid).state == "working", "reminded to hand its report back, the child runs on"
    _append(child, CHILD_REQUEST, CHILD_HANDS_BACK, CHILD_HANDED_BACK)
    await svc.tick()
    assert svc.registry.get(sid).state == "working"
    await svc.hook_router.handle_hook("/hook/claude", stop)
    _append(child, CHILD_STOPPED)
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


async def test_a_child_that_ends_at_its_subagent_stop_ends_its_task_at_the_next_tick(stack, tmp_path):
    svc, it, files, r, w = stack
    sid, base, child = await _claude_child_in_background(svc, r, w, tmp_path, 942)
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStop", "agent_id": "a1"})
    _append(child, CHILD_HANDS_BACK, CHILD_HANDED_BACK, CHILD_STOPPED)
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


async def test_a_turn_that_ended_on_its_subagent_says_what_it_waits_on(stack, tmp_path):
    """A worker ended its turn while a background subagent and a shell ran (26 Oct 2026, 08:41): its session lists
    both, the subagent by its description, for as long as the child
    runs. Its end takes it off the list and lands the turn's done."""
    svc, it, files, r, w = stack
    gate = {"id": "b1", "type": "shell", "status": "running", "description": "the gate", "command": "scripts/test.sh"}
    sid, base, child = await _claude_child_in_background(svc, r, w, tmp_path, 945, gate)
    assert [job.to_json() for job in svc.registry.get(sid).stop_work] == [
        {"kind": "subagent", "text": "Review the docs"},
        {"kind": "shell", "text": "scripts/test.sh", "displayLabel": "the gate"}]
    _append(child, CHILD_REPORT)
    os.utime(child, (3000, 3000))
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStop", "agent_id": "a1"})
    _append(child, CHILD_HANDS_BACK, CHILD_HANDED_BACK, CHILD_STOPPED)
    await svc.tick()
    session = svc.registry.get(sid)
    assert (session.state, [job.to_json() for job in session.stop_work]) == (
        "done", [{"kind": "shell", "text": "scripts/test.sh", "displayLabel": "the gate"}])


async def test_a_child_whose_transcript_is_nowhere_ends_at_the_tick_after_its_subagent_stop(stack, tmp_path):
    svc, it, files, r, w = stack
    sid, base, child = await _claude_child_in_background(svc, r, w, tmp_path, 943)
    child.unlink()
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStop", "agent_id": "a1"})
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


async def test_a_stopped_child_waits_out_a_transcript_read_that_hangs(stack, tmp_path, monkeypatch):
    """A read that does not answer in time says nothing of the child: its SubagentStop may be the reminder's."""
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.05)
    svc, it, files, r, w = stack
    sid, base, child = await _claude_child_in_background(svc, r, w, tmp_path, 944)
    read, release = svc.adapters["claude"].subagent_transcripts.read_all, threading.Event()

    def slow(paths):
        release.wait(5)
        return read(paths)

    monkeypatch.setattr(svc.adapters["claude"].subagent_transcripts, "read_all", slow)
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStop", "agent_id": "a1"})
    _append(child, CHILD_HANDS_BACK, CHILD_HANDED_BACK, CHILD_STOPPED)
    try:
        for _ in range(2):
            await asyncio.wait_for(svc.tick(), 1)
        assert svc.registry.get(sid).state == "working"
    finally:
        release.set()
    await settle(svc)
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


async def test_a_transcript_read_begun_before_the_stop_cannot_say_the_stop_stands(stack, tmp_path, monkeypatch):
    """The stop comes while the tick reads the transcripts: their read cannot say whether the child's transcript was
    there after it. The next read can."""
    svc, it, files, r, w = stack
    sid, base, child = await _claude_child_in_background(svc, r, w, tmp_path, 946)
    child.unlink()
    read, reading, release = svc.adapters["claude"].subagent_transcripts.read_all, threading.Event(), threading.Event()

    def held(paths):
        reading.set()
        release.wait(5)
        return read(paths)

    monkeypatch.setattr(svc.adapters["claude"].subagent_transcripts, "read_all", held)
    tick = asyncio.ensure_future(svc.tick())
    try:
        await wait_until(reading.is_set)
        await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStop", "agent_id": "a1"})
    finally:
        release.set()
    await tick
    assert svc.registry.get(sid).state == "working"
    await svc.tick()
    assert svc.registry.get(sid).state == "done"


async def test_a_stop_listing_no_running_subagent_ends_the_turn(stack, tmp_path):
    """A Stop's `background_tasks` lists what is still in flight. A counted child it leaves out is gone,
    whatever its transcript says -- here there is none to read."""
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 934, "c4")
    await svc.tick()
    base = {"session_id": "c4", "cwd": "/wt", "transcript_path": str(tmp_path / "c4.jsonl")}
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStart", "agent_id": "a1"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop", "background_tasks": [
        {"id": "a1", "type": "subagent", "status": "running", "description": "Fix it"}]})
    assert svc.registry.get(sid).state == "working"
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop", "background_tasks": [
        {"id": "b7", "type": "shell", "status": "running", "description": "dev server", "command": "npm run dev"}]})
    assert svc.registry.get(sid).state == "done"


async def test_a_turn_that_ends_with_background_work_says_what_still_runs(stack, tmp_path):
    """A Claude turn that ends while a background shell runs is paused, not done: the session says what still runs,
    until its next turn starts, and the next Stop says what runs then."""
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 935, "c5")
    await svc.tick()
    base = {"session_id": "c5", "cwd": "/wt", "transcript_path": str(tmp_path / "c5.jsonl")}
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop", "background_tasks": [
        {"id": "b1", "type": "shell", "status": "running", "description": "the gate", "command": "npm run test:run"}]})
    session = svc.registry.get(sid)
    assert (session.state, session.stop_work) == (
        "done", (BackgroundJob("shell", "npm run test:run", task_id="b1", display_label="the gate"),))
    assert without_runs(session.to_json()["work"]) == [{"kind": "shell", "text": "npm run test:run", "holdsTurn": True, "idle": False,
                                          "displayLabel": "the gate"}]
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    assert svc.registry.get(sid).stop_work == ()
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop", "background_tasks": []})
    assert (svc.registry.get(sid).state, svc.registry.get(sid).stop_work) == ("done", ())


async def test_a_prompt_you_type_into_a_worker_is_yours_until_its_turn_ends(make_service, tmp_path):
    """A prompt submitted right after you pressed Return in that tab is yours, by its first line, until the turn it
    started ends. The conversation's first prompt is AiTerm's launch prompt, even right after a Return (the folder-trust
    dialog's), and so is one AiTerm just delivered."""
    now = [500.0]
    svc = make_service(monotonic=lambda: now[0])
    await svc.start()
    it, files = svc.iterm, svc.adapters["claude"].files
    r, w = await app_connection(svc.rpc.path)
    try:
        wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
        sid = it.windows[wid]["sessions"][0]
        await it.user_runs(sid, "claude", job_pid=936)
        files.root.mkdir(parents=True)
        (files.root / "936.json").write_text(json.dumps({"pid": 936, "sessionId": "c6", "cwd": "/wt", "status": "busy", "updatedAt": 1}))
        await svc.tick()
        base = {"session_id": "c6", "cwd": "/wt", "transcript_path": str(tmp_path / "c6.jsonl")}

        async def prompt(text):
            await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": text})
            return svc.registry.get(sid).your_prompt

        async def stop():
            await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop", "background_tasks": []})

        await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SessionStart", "source": "startup"})
        await it.user_types(sid, "\r")
        assert await prompt("Ticket FE-1784: Dependency updates, minor group.") is None, "the launch prompt"
        await stop()

        now[0] += 60
        await it.user_types(sid, "\r")
        assert await prompt("Fix the language switch inline here\n(keep it minimal)") == "Fix the language switch inline here"
        assert svc.registry.get(sid).to_json()["yourPrompt"] == "Fix the language switch inline here"
        await stop()
        assert svc.registry.get(sid).your_prompt is None, "the turn it started ended"

        now[0] += 60
        await it.user_types(sid, "\r")
        now[0] += 30
        assert await prompt("Commit, then stop.") is None, "a Return long before is not this prompt"
        await stop()
    finally:
        w.close()


async def test_a_turn_under_way_keeps_its_child_after_reading_its_transcript(stack, tmp_path):
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 932, "c2")
    await svc.tick()
    base = {"session_id": "c2", "cwd": "/wt", "transcript_path": str(tmp_path / "c2.jsonl")}
    child = tmp_path / "c2" / "subagents" / "agent-a1.jsonl"
    child.parent.mkdir(parents=True)
    _append(child, {"type": "user", "message": {"content": "Fix it"}})
    os.utime(child, (2000, 2000))
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStart", "agent_id": "a1"})
    await svc.tick()
    assert svc.registry.get(sid).state == "working" and svc.status.turn(sid).children


async def test_a_transcript_read_that_hangs_releases_nothing(stack, tmp_path, monkeypatch):
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.05)
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 933, "c3")
    await svc.tick()
    base = {"session_id": "c3", "cwd": "/wt", "transcript_path": str(tmp_path / "c3.jsonl")}
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStart", "agent_id": "a1"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop"})
    release, calls = threading.Event(), []

    def hung(paths):
        calls.append(paths)
        release.wait(5)
        return {}

    monkeypatch.setattr(svc.adapters["claude"].subagent_transcripts, "read_all", hung)
    try:
        for _ in range(3):
            await asyncio.wait_for(svc.tick(), 1)
        assert svc.registry.get(sid).state == "working"
        assert len(calls) == 1, "no second read is started beside one still stuck"
    finally:
        release.set()


async def test_a_session_start_matched_only_by_directory_resets_no_tab(stack):
    """A SessionStart the daemon can only place by its directory, or by a pin that may be stale,
    must not wipe the subagents of whichever tab it lands on."""
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 921, "live")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/claude", {"hook_event_name": "SubagentStart", "session_id": "live", "cwd": "/wt",
                                                       "agent_id": "child"})
    # Another conversation starting in the same directory, before its own session file exists.
    await svc.hook_router.handle_hook("/hook/claude", {"hook_event_name": "SessionStart", "source": "resume", "session_id": "other",
                                                       "cwd": "/wt"})
    assert (turn := svc.status.turn(sid)) is not None and turn.children


async def test_a_moved_session_gets_its_title_applied_again(stack):
    """A tab dragged to another position keeps its session id but not its tab's title override."""
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "old", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    titles = {"titles": [{"sessionId": sid, "title": "main"}]}
    assert (await call(r, w, "sessions.setTitles", titles, id_=2))["result"] == {"changed": 1}
    it.sessions[sid].tab_index += 1
    await svc.tick()
    assert (await call(r, w, "sessions.setTitles", titles, id_=3))["result"] == {"changed": 1}


async def test_a_session_moved_while_its_title_is_applied_gets_it_applied_again(stack):
    """The move is seen while iTerm2 applies the title, to the tab the session is leaving: what
    was applied must not be recorded against the tab it lands in."""
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "old", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    set_session_titles = it.set_session_titles

    async def moved_meanwhile(titles):
        applied = await set_session_titles(titles)
        it.sessions[sid].tab_index += 1
        await svc.tick()
        return applied

    it.set_session_titles = moved_meanwhile
    titles = {"titles": [{"sessionId": sid, "title": "main"}]}
    assert (await call(r, w, "sessions.setTitles", titles, id_=2))["result"] == {"changed": 1}
    it.set_session_titles = set_session_titles
    assert (await call(r, w, "sessions.setTitles", titles, id_=3))["result"] == {"changed": 1}


REFUSED = "execution error: Not authorized to send Apple events to iTerm2. (-1743)"


async def test_the_snapshot_carries_why_iterm2_refused_the_daemon(make_service):
    it = FakeIterm(connected=False)
    it.auth_error = REFUSED

    async def no_wait(_seconds):
        await asyncio.sleep(0.001)

    svc = make_service(iterm=it, supervisor={"reconnect_sleep": no_wait})
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    assert (await call(r, w, "iterm.status"))["result"] == {"connected": False, "version": None, "authError": REFUSED}
    refusing = (await call(r, w, "workspace.snapshot", id_=2))["result"]
    assert refusing["connected"] is False and refusing["itermAuthError"] == REFUSED and refusing["itermVersion"] is None
    w.close()


async def test_a_cookie_request_made_before_the_app_attached_is_in_the_snapshot_and_its_answer_connects(make_service):
    used = []
    svc = make_service(supervisor={"cookies_from_app": True, "apply_cookie": lambda cookie, key: used.append((cookie, key))})
    await svc.start()
    await wait_until(lambda: svc.supervisor._cookie_request is not None)
    r, w = await app_connection(svc.rpc.path)
    snapshot = (await call(r, w, "workspace.snapshot"))["result"]
    assert snapshot["itermCookieRequest"] == 1
    answer = await call(r, w, "iterm.provideCookie", {"requestId": 1, "cookie": "c00kie", "key": "k3y"}, id_=2)
    assert answer["result"] == {"accepted": True}
    assert await asyncio.wait_for(next_event(r, "iterm.connected"), 2) == {"version": "3.7.2"}
    assert used == [("c00kie", "k3y")]
    snapshot = (await call(r, w, "workspace.snapshot", id_=3))["result"]
    assert snapshot["itermCookieRequest"] is None and snapshot["itermVersion"] == "3.7.2"
    w.close()


async def test_a_malformed_cookie_answer_is_bad_params(stack):
    svc, it, files, r, w = stack
    assert (await call(r, w, "iterm.provideCookie", {"requestId": 1, "cookie": "c"}))["error"]["code"] == "bad_params"


def gate_first_call(it, name):
    """Holds the first call to FakeIterm's `name` until the returned event is set; counts all."""
    gate, calls, real = asyncio.Event(), [0], getattr(it, name)

    async def gated(*args):
        calls[0] += 1
        if calls[0] == 1:
            await gate.wait()
        return await real(*args)

    setattr(it, name, gated)
    return gate, calls


async def send(w, id_, method, params):
    w.write((json.dumps({"id": id_, "method": method, "params": params}) + "\n").encode())
    await w.drain()


async def replies(r, ids):
    got = {}
    while set(got) != set(ids):
        msg = json.loads(await asyncio.wait_for(r.readline(), 2))
        if msg.get("id") in ids:
            got[msg["id"]] = msg
    return got


async def test_background_changes_take_effect_in_the_order_they_were_sent(stack):
    """Requests are answered concurrently, but a later toggle must not be overtaken by an earlier one."""
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    gate, calls = gate_first_call(it, "set_aiterm_look")
    await send(w, 2, "interface.setMatchItermBackground", {"matchItermBackground": True})
    await wait_until(lambda: calls[0] == 1)
    await send(w, 3, "interface.setMatchItermBackground", {"matchItermBackground": False})
    await asyncio.sleep(0.05)  # time for the second to overtake the first, were it allowed to
    gate.set()
    await replies(r, {2, 3})
    assert it.background_requests == [([sid], True), ([sid], False)]
    assert svc.windows.match_iterm_background is False


async def test_titles_take_effect_in_the_order_they_were_sent(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    gate, calls = gate_first_call(it, "set_session_titles")
    await send(w, 2, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "main"}]})
    await wait_until(lambda: calls[0] == 1)
    await send(w, 3, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "feat/next"}]})
    await asyncio.sleep(0.05)
    gate.set()
    await replies(r, {2, 3})
    assert it.titles == {sid: "feat/next"} and svc.windows._applied_titles == {sid: "feat/next"}


async def test_a_window_created_while_the_background_is_being_turned_on_gets_it(stack):
    """The toggle has already listed the sessions to paint when the window appears; the window
    must then read the setting the toggle is about to store, not the one it is replacing."""
    svc, it, files, r, w = stack
    gate, calls = gate_first_call(it, "set_aiterm_look")
    await send(w, 2, "interface.setMatchItermBackground", {"matchItermBackground": True})
    await wait_until(lambda: calls[0] == 1)
    await send(w, 3, "window.createTerminal", {"projectId": "p1", "cwd": "/repo", "frame": FRAME})
    await wait_until(lambda: len(it.windows) == 1)
    await asyncio.sleep(0.05)  # time for the new window to read the setting, were it allowed to
    gate.set()
    got = await replies(r, {2, 3})
    sid = it.windows[got[3]["result"]["windowId"]]["sessions"][0]
    assert ([sid], True) in it.background_requests


async def test_a_tab_the_user_opens_while_the_background_is_being_turned_on_gets_it(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    gate, calls = gate_first_call(it, "set_aiterm_look")
    await send(w, 2, "interface.setMatchItermBackground", {"matchItermBackground": True})
    await wait_until(lambda: calls[0] == 1)
    opened = asyncio.create_task(it.user_opens_tab(wid))  # its notification waits on the toggle
    await asyncio.sleep(0.05)
    gate.set()
    await replies(r, {2})
    sid = await asyncio.wait_for(opened, 2)
    assert ([sid], True) in it.background_requests


async def test_two_tabs_created_in_one_window_at_once_are_both_left_alone(stack):
    """The first tab.create to finish must not un-gate the window while the second is still
    opening its tab: that tab's own notification would then be taken for a user's Cmd+T."""
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first_may_finish, first_done = asyncio.Event(), asyncio.Event()
    created: list[str] = []

    async def create_tab(window_id, tags, cwd=None, background=False):
        if not created:
            created.append("first")
            await first_may_finish.wait()
            sid = await it._add_session(window_id, "/wt", dict(tags), command_line="-zsh", title="zsh")
            first_done.set()
            return sid
        created.append("second")
        await first_done.wait()
        await asyncio.sleep(0.05)  # the first tab.create has returned and cleaned up by now
        # As the real bridge does: the notification comes before the tag is set.
        sid = await it._add_session(window_id, "/wt", {}, command_line="-zsh", title="zsh")
        for cb in it._new_cbs:
            await cb(sid)
        it.sessions[sid].user_vars.update(tags)
        return sid

    it.create_tab = create_tab
    await send(w, 2, "tab.create", {"windowId": wid, "agentCommand": "claude"})
    await wait_until(lambda: created == ["first"])
    await send(w, 3, "tab.create", {"windowId": wid, "agentCommand": "claude"})
    await wait_until(lambda: created == ["first", "second"])  # both in flight
    first_may_finish.set()
    got = await replies(r, {2, 3})
    second = got[3]["result"]["sessionId"]
    assert not any(text.startswith(" cd ") for target, text in it.sent if target == second)


async def test_the_frame_set_last_is_the_one_that_stays(stack):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    gate, calls = gate_first_call(it, "set_frame")
    await send(w, 2, "window.setFrame", {"windowId": wid, "frame": {"x": 1, "y": 1, "w": 10, "h": 10}})
    await wait_until(lambda: calls[0] == 1)
    await send(w, 3, "window.setFrame", {"windowId": wid, "frame": {"x": 2, "y": 2, "w": 20, "h": 20}})
    await asyncio.sleep(0.05)  # time for the second to overtake the first, were it allowed to
    gate.set()
    await replies(r, {2, 3})
    assert it.windows[wid]["frame"] == Frame(2, 2, 20, 20)


async def test_the_window_activated_last_is_the_one_left_active(stack):
    svc, it, files, r, w = stack
    first = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    task = {"taskId": "t2", "cwd": "/wt2", "title": "y", "frame": FRAME}
    second = (await call(r, w, "window.createTask", task, id_=2))["result"]["windowId"]
    gate, calls = gate_first_call(it, "activate_window")
    await send(w, 3, "window.activate", {"windowId": first})
    await wait_until(lambda: calls[0] == 1)
    await send(w, 4, "window.activate", {"windowId": second})
    await asyncio.sleep(0.05)
    gate.set()
    await replies(r, {3, 4})
    assert it.windows[second]["active"] and not it.windows[first]["active"]


async def _pi_tab_working_in(svc, r, w, cwd):
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": cwd, "title": "x", "frame": FRAME}))["result"]["windowId"]
    sid = svc.iterm.windows[wid]["sessions"][0]
    await svc.iterm.user_runs(sid, "pi", job_pid=41)
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/pi", {"hook_event_name": "agent_start", "session_id": "p-1",
                                                   "cwd": cwd, "_aiterm_iterm_session_id": sid})
    assert svc.registry.get(sid).state == "working"
    return sid


async def test_an_agent_that_exits_leaves_the_row_idle_even_with_an_unseen_done(make_service):
    # docs/status-model.md: the tick that finds the tab back at its shell ends whatever its turn was.
    svc = make_service()
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    try:
        sid = await _pi_tab_working_in(svc, r, w, "/wt")
        await svc.hook_router.handle_hook("/hook/pi", {"hook_event_name": "agent_settled", "session_id": "p-1", "cwd": "/wt",
                                                       "_aiterm_iterm_session_id": sid})
        assert svc.registry.get(sid).state == "done"
        await svc.iterm.user_runs(sid, "-zsh", job_pid=42)
        await svc.tick()
        assert svc.registry.get(sid).state == "idle"
    finally:
        w.close()


async def test_the_first_hooks_of_an_agent_launched_after_the_last_poll_are_not_lost(stack):
    # window.createTask ticks right after sending the command, while the tab still reads as a shell;
    # the agent's first prompt then arrives before the next poll has seen it start.
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await svc.tick()
    assert svc.registry.get(sid).agent == "shell"
    await it.user_runs(sid, "codex", job_pid=77)
    assert svc.registry.get(sid).agent == "shell", "the registry has not yet seen the agent start"
    # Its tab id in the header, as Codex's hook sends it: what places the post by evidence once the tick sees Codex.
    assert await http(svc.hooks.socket_path, "POST", "/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1",
                                                              "cwd": "/wt", "model": "gpt-5.6"},
                      iterm_session_id=f"w0t0p0:{sid}") == 200
    await wait_until(lambda: svc.registry.get(sid).state == "working")
    assert svc.registry.get(sid).agent == "codex"


async def _claude_tab_busy(svc, r, w, pid, session, user_tab_of=None):
    """A Claude tab whose session file says `busy`, found by a tick: its row is working."""
    if user_tab_of is None:
        wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
        sid = svc.iterm.windows[wid]["sessions"][0]
    else:
        sid = await svc.iterm.user_opens_tab(user_tab_of)
    await svc.iterm.user_runs(sid, "claude", job_pid=pid)
    svc.adapters["claude"].files.root.mkdir(parents=True, exist_ok=True)
    (svc.adapters["claude"].files.root / f"{pid}.json").write_text(json.dumps(
        {"pid": pid, "sessionId": session, "cwd": "/wt", "status": "busy", "updatedAt": 1}))
    return sid


async def _claude_child_in_background(svc, r, w, tmp_path, pid, *work):
    """A Claude tab whose turn ended while background child `a1` runs, which the turn's Stop lists beside `work`, more
    of its `background_tasks`: its row works on. Its session file says `busy` from before that Stop, as Claude leaves it
    while a background child runs past the end of a turn, so the tick finds nothing newer there. Returns the tab, its
    hook posts' base, and the child's transcript, which holds the child's task."""
    session = f"c{pid}"
    sid = await _claude_tab_busy(svc, r, w, pid, session)
    await svc.tick()
    # Older than the hooks below, stamped with the daemon's clock (1000 in these tests).
    os.utime(svc.adapters["claude"].files.root / f"{pid}.json", (900, 900))
    base = {"session_id": session, "cwd": "/wt", "transcript_path": str(tmp_path / f"{session}.jsonl")}
    child = tmp_path / session / "subagents" / "agent-a1.jsonl"
    child.parent.mkdir(parents=True)
    _append(child, {"type": "user", "isSidechain": True, "agentId": "a1", "message": {"role": "user", "content": "Review the docs"}})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "SubagentStart", "agent_id": "a1"})
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop", "background_tasks": [
        {"id": "a1", "type": "subagent", "status": "running", "description": "Review the docs"}, *work]})
    assert svc.registry.get(sid).state == "working"
    return sid, base, child


async def _published_until(r, matches):
    while True:
        payload = await next_event(r, "session.changed")
        if matches(payload):
            return payload


async def test_a_tick_that_raises_after_the_snapshot_still_publishes_what_the_snapshot_changed(stack, monkeypatch):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await svc.tick()
    await it.user_runs(sid, "claude", job_pid=5)

    class Abort(BaseException):
        """Not an Exception, so no step's guard swallows it, as with a cancelled tick."""

    def broken(_raw):
        raise Abort

    monkeypatch.setattr(svc.adapters["codex"].threads, "restore", broken)
    with pytest.raises(Abort):
        await svc.tick()
    # The registry already holds the new agent, so the next tick would diff nothing: the app must hear of it now.
    payload = await asyncio.wait_for(_published_until(r, lambda p: p["sessionId"] == sid and p["agent"] == "claude"), 2)
    assert payload["state"] == "idle"


async def test_one_announcement_failing_does_not_cost_the_rest(stack, monkeypatch, caplog):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    other = (await call(r, w, "window.createTask", {"taskId": "t2", "cwd": "/wt2", "title": "y", "frame": FRAME}))["result"]["windowId"]
    await it.create_tab(other, {"aiterm_task": "t2"})
    await it.settle()
    await svc.tick()
    # Two sessions open in one window while two close and a whole window goes, all seen by one tick.
    it.notify_on_create = False
    first = await it._add_session(wid, "/x", {}, "-zsh", "zsh")
    second = await it._add_session(wid, "/x", {}, "-zsh", "zsh")
    gone = list(it.windows[other]["sessions"])
    await it.close_window(other)
    delivered: list[tuple[str, str]] = []
    failed: set[str] = set()
    real = svc.rpc.broadcast

    async def broadcast(event, payload):
        if event in ("session.opened", "session.closed") and event not in failed:
            failed.add(event)
            raise ConnectionError("a client that went away mid-write")
        delivered.append((event, payload.get("sessionId") or payload.get("windowId")))
        await real(event, payload)

    monkeypatch.setattr(svc.rpc, "broadcast", broadcast)
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await svc.tick()
    assert failed == {"session.opened", "session.closed"}
    assert len([e for e in delivered if e[0] == "session.opened"]) == 1
    assert len([e for e in delivered if e[0] == "session.closed"]) == len(gone) - 1
    assert ("window.closed", other) in delivered
    assert {first, second} <= {s.session_id for s in svc.registry.all()}
    # Each failure is logged as its own step's, and only the two that failed are.
    logged = [rec.getMessage() for rec in caplog.records if rec.name == "aitermd.service"]
    assert len(logged) == 2
    assert any(m.startswith("announcing opened session") for m in logged)
    assert any(m.startswith("announcing closed session") for m in logged)


async def test_a_step_before_the_announcements_failing_does_not_cost_them(stack, monkeypatch, caplog):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    first = it.windows[wid]["sessions"][0]
    moved = await it.create_tab(wid, {"aiterm_task": "t1"})
    await it.settle()
    await svc.tick()
    it.notify_on_create = False
    opened = await it._add_session(wid, "/x", {}, "-zsh", "zsh")
    # The second tab dragged in front of the first: both keep their ids, but not their tabs' titles.
    it.sessions[first].tab_index, it.sessions[moved].tab_index = 1, 0
    forgotten: list[str] = []

    def broken(*args):
        forgotten.extend(args)
        raise RuntimeError("a store that could not keep up")

    def unrestorable(_raw):
        raise RuntimeError("a store that could not keep up")

    monkeypatch.setattr(svc.adapters["codex"].threads, "restore", unrestorable)
    monkeypatch.setattr(svc.windows, "forget_title", broken)
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await svc.tick()
    while (await next_event(r, "session.opened"))["sessionId"] != opened:
        pass
    assert sorted(forgotten) == sorted([first, moved]), "the second moved session is forgotten though the first raised"
    logged = [rec.getMessage() for rec in caplog.records if rec.name == "aitermd.service"]
    assert any("codex tab state after the snapshot" in m for m in logged)
    assert all(any(f"moved session {sid}" in m for m in logged) for sid in (first, moved))


async def test_a_session_that_cannot_be_forgotten_is_still_announced_closed(stack, monkeypatch, caplog):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    second = (await call(r, w, "tab.create", {"windowId": wid}, id_=2))["result"]["sessionId"]
    await it.settle()

    def broken(session_id):
        raise RuntimeError("a store that could not forget")

    monkeypatch.setattr(svc.status, "reset_turn", broken)
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await it.user_closes_session(second)  # the tick its notification starts
    assert (await next_event(r, "session.closed"))["sessionId"] == second


@pytest.mark.parametrize("part,method", [("windows", "forget_session"), ("status", "reset_turn"), ("resolver", "forget"),
                                         ("codex_threads", "forget")])
async def test_a_part_that_cannot_forget_a_closed_session_does_not_keep_the_others_from_it(stack, monkeypatch, caplog, part, method):
    svc, it, files, r, w = stack
    what = {"windows": "window state", "status": "turn", "resolver": "pins", "codex_threads": "codex state"}[part]
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=301, title="Codex")
    await svc.tick()
    for event in ("SessionStart", "SubagentStart"):
        await svc.hook_router.handle_hook("/hook/codex", {"hook_event_name": event, "session_id": "thread-z", "cwd": "/wt",
                                                          "agent_id": "child", "_aiterm_iterm_session_id": sid})
    await call(r, w, "sessions.setTitles", {"titles": [{"sessionId": sid, "title": "main"}]}, id_=2)
    assert svc.status.turn(sid) and svc.resolver._pins and svc.adapters["codex"].threads._bindings and sid in svc.windows._applied_titles

    def broken(session_id):
        raise RuntimeError("a store that could not forget")

    monkeypatch.setattr(svc.adapters["codex"].threads if part == "codex_threads" else getattr(svc, part), method, broken)
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await it.close_window(wid)
        await svc.tick()
    assert part == "windows" or sid not in svc.windows._applied_titles
    assert part == "status" or svc.status.turn(sid) is None
    assert part == "resolver" or not svc.resolver._pins
    assert part == "codex_threads" or not svc.adapters["codex"].threads._bindings
    assert f"forgetting the {what} of closed session {sid} failed" in [rec.getMessage() for rec in caplog.records]


async def test_the_tick_asks_the_adapters_phase_by_phase_in_a_fixed_order(stack, monkeypatch):
    """A tick asks every adapter at each step, in the adapters' order, and runs the neutral reads between them: usage
    before iTerm2 is read, then the snapshot's evidence, identity files, trust screens, the trust-prompt read, turn
    boundaries, children, shells, stops, the test-activity read, transcript work, the settle step, the program status
    shadow, and after the tick. A read's plan is built when its turn comes, after the reads before it applied."""
    svc, it, files, r, w = stack
    await task_tab(svc, r, w)
    steps: list[tuple[str, ...]] = []

    def record(target, name, step):
        original = getattr(target, name)

        def recorded(*args, **kwargs):
            steps.append(step)
            return original(*args, **kwargs)
        monkeypatch.setattr(target, name, recorded)

    def record_async(target, name, step):
        original = getattr(target, name)

        async def recorded(*args, **kwargs):
            steps.append(step)
            return await original(*args, **kwargs)
        monkeypatch.setattr(target, name, recorded)

    for adapter in svc.adapters:
        agent = adapter.harness.agent
        for hook in ("tick_started", "usage_check", "snapshot_read", "identity_plan", "trust_screens"):
            record(adapter, hook, (hook, agent))
        record_async(adapter, "after_tick", ("after_tick", agent))
        reads = adapter.tick_reads

        def built(phase, sessions, reads=reads, agent=agent):
            return tuple(read._replace(plan=lambda read=read: (steps.append((phase, agent)), read.plan())[1])
                         for read in reads(phase, sessions))
        monkeypatch.setattr(adapter, "tick_reads", built)
    record_async(svc.readers, "trust_prompts", ("trust prompts",))
    record(svc.readers, "tests", ("test activity",))
    record(svc.status, "settle_held_ticks", ("settle",))
    record(svc.program_status, "observe", ("program status",))
    await svc.tick()

    agents = [adapter.harness.agent for adapter in svc.adapters]
    assert agents == ["claude", "codex", "agy", "pi"]
    each = lambda hook: [(hook, agent) for agent in agents]  # noqa: E731
    assert steps == [*each("tick_started"), *each("usage_check"), *each("snapshot_read"), *each("identity_plan"),
                     *each("trust_screens"), ("trust prompts",), ("turn boundaries", "codex"), ("children", "claude"),
                     ("shells", "claude"), ("stops", "claude"), ("test activity",), ("transcript work", "agy"),
                     ("settle",), ("program status",), *each("after_tick")]


async def test_a_failing_step_of_the_status_pass_does_not_cost_the_others(stack, monkeypatch, caplog):
    svc, it, files, r, w = stack
    sid = await _claude_tab_busy(svc, r, w, 951, "c1")

    def broken(paths):
        raise RuntimeError("transcript layout nobody expected")

    monkeypatch.setattr(svc.status, "release_dead_subagents", lambda tails: broken(tails))
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await svc.tick()
    assert svc.registry.get(sid).state == "working"
    await asyncio.wait_for(_published_until(r, lambda p: p["sessionId"] == sid and p["state"] == "working"), 2)
    assert any("subagent" in rec.getMessage() for rec in caplog.records)


async def test_one_sessions_failing_corroboration_does_not_stop_the_others(stack, monkeypatch, caplog):
    svc, it, files, r, w = stack
    first = await _claude_tab_busy(svc, r, w, 952, "c1")
    wid = svc.registry.get(first).window_id
    second = await _claude_tab_busy(svc, r, w, 953, "c2", user_tab_of=wid)
    real = svc.status.apply_evidence

    def apply(session_id, *args):
        if session_id == first:
            raise OverflowError("cannot convert float infinity to integer")
        return real(session_id, *args)

    monkeypatch.setattr(svc.status, "apply_evidence", apply)
    with caplog.at_level("ERROR", logger="aitermd.service"):
        await svc.tick()
    assert svc.registry.get(second).state == "working"
    assert any(first in rec.getMessage() for rec in caplog.records)


async def test_an_off_loop_check_that_raises_answers_what_it_was_given_for_nothing(make_service, caplog):
    svc = make_service()

    def broken():
        raise ValueError("boom")

    with caplog.at_level("ERROR", logger="aitermd.service"):
        assert await svc.run_check("a check", broken, "nothing") == "nothing"
    assert any("a check" in rec.getMessage() for rec in caplog.records)


async def test_an_off_loop_check_that_fails_after_the_tick_gave_up_on_it_is_not_left_unretrieved(make_service, monkeypatch, caplog):
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.05)
    svc = make_service()
    release, handled = threading.Event(), []
    asyncio.get_running_loop().set_exception_handler(lambda loop, context: handled.append(context))

    def late_failure():
        release.wait(5)
        raise ValueError("too late for anyone")

    with caplog.at_level("WARNING", logger="aitermd.service"):
        assert await svc.run_check("a check", late_failure, "nothing") == "nothing"
        release.set()
        await settle(svc)
        await asyncio.sleep(0.01)
    gc.collect()
    await asyncio.sleep(0.01)
    assert handled == [], "Future exception was never retrieved"
    assert any("too late for anyone" in str(rec.exc_info[1]) for rec in caplog.records if rec.exc_info)


async def test_an_off_loop_check_that_hangs_does_not_hold_the_process_open(make_service, monkeypatch):
    # asyncio.run joins the default executor on exit, and a stat stuck on a dead mount never returns.
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.05)
    svc = make_service()
    release, threads = threading.Event(), []

    def hung():
        threads.append(threading.current_thread())
        release.wait(5)

    try:
        await svc.run_check("a check", hung, None)
        assert threads[0].daemon, "a non-daemon worker is joined when the interpreter exits"
    finally:
        release.set()


def test_a_daemon_with_a_stuck_worker_thread_still_exits():
    # The package this checkout is testing, not whichever one the interpreter finds first: the
    # venv's install can point at an app bundle, and a bare `-c` imports from the current directory.
    daemon_dir = Path(__file__).resolve().parents[1]
    script = textwrap.dedent("""
        import asyncio, threading
        import aitermd
        from aitermd.offload import run_detached

        async def main():
            stuck = threading.Event()
            run_detached(lambda: stuck.wait())
            await asyncio.sleep(0.1)

        asyncio.run(main())
        print(aitermd.__file__)
    """)
    done = subprocess.run([sys.executable, "-c", script], timeout=20, capture_output=True, text=True, cwd=daemon_dir,
                          env={**os.environ, "PYTHONPATH": str(daemon_dir)})
    assert done.returncode == 0, done.stderr
    assert Path(done.stdout.strip()).is_relative_to(daemon_dir)


async def test_a_title_only_change_is_not_broadcast_yet_still_drives_a_codex_turn(stack):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=401, title="Codex")
    await svc.tick()
    assert svc.registry.get(sid).state == "idle"
    await drain_events(r)

    await it.user_runs(sid, "codex", job_pid=401, title="⠋ Codex")
    await svc.tick()
    await it.user_runs(sid, "codex", job_pid=401, title="⠙ Codex")
    await svc.tick()

    assert svc.registry.get(sid).title == "⠙ Codex"
    assert svc.registry.get(sid).state == "working", "the spinner is read from the registry"
    changes = [e["payload"] for e in await drain_events(r) if e.get("event") == "session.changed"]
    assert [c["state"] for c in changes] == ["working"], "the state change is announced once; the later glyph is not"


async def test_codex_rollouts_are_read_off_the_event_loop(stack):
    svc, it, files, r, w = stack
    reader: dict[str, set[int]] = {}

    class Recording(CodexSessionFiles):
        def _note(self, what):
            reader.setdefault(what, set()).add(threading.get_ident())

        def reading(self, session_id):
            self._note("context")
            return super().reading(session_id)

        def rate_limits(self):
            self._note("limits")
            return super().rate_limits()

        def retain(self, session_ids):
            self._note("retain")
            super().retain(session_ids)

    svc.adapters["codex"].files = Recording(files.root.parent / "codex-sessions")
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=402, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {"hook_event_name": "SessionStart", "session_id": "thread-off",
                                                      "cwd": "/wt", "_aiterm_iterm_session_id": sid})
    rollout = svc.adapters["codex"].files.root / "2026" / "09" / "22" / "rollout-2026-09-22T09-26-25-thread-off.jsonl"
    rollout.parent.mkdir(parents=True)
    rollout.write_text(json.dumps({"type": "event_msg", "payload": {"type": "token_count", "info": {
        "last_token_usage": {"total_tokens": 50}, "model_context_window": 100}}}) + "\n")

    await svc.tick()

    assert svc.registry.get(sid).context_percent == 50
    assert set(reader) == {"context", "limits", "retain"}
    assert threading.get_ident() not in set().union(*reader.values())


async def test_a_codex_context_read_that_timed_out_holds_back_both_reads_until_it_returns(stack, monkeypatch):
    svc, it, files, r, w = stack
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.05)
    release = threading.Event()
    calls = {"context": 0, "limits": 0}

    class FirstReadHangs(CodexSessionFiles):
        def reading(self, session_id):
            calls["context"] += 1
            if calls["context"] == 1:
                release.wait(5)
            return super().reading(session_id)

        def rate_limits(self):
            calls["limits"] += 1
            return super().rate_limits()

    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=403, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {"hook_event_name": "SessionStart", "session_id": "thread-slow",
                                                      "cwd": "/wt", "_aiterm_iterm_session_id": sid})
    svc.adapters["codex"].files = FirstReadHangs(files.root.parent / "codex-sessions")
    rollout = svc.adapters["codex"].files.root / "2026" / "09" / "22" / "rollout-2026-09-22T09-26-25-thread-slow.jsonl"
    rollout.parent.mkdir(parents=True)
    rollout.write_text(json.dumps({"type": "event_msg", "payload": {"type": "token_count", "info": {
        "last_token_usage": {"total_tokens": 50}, "model_context_window": 100}}}) + "\n")
    try:
        await svc.tick()                   # the context read gives up at its deadline
        assert svc.registry.get(sid).context_percent is None
        await svc.tick()                   # still stuck: neither read starts beside it
        assert calls == {"context": 1, "limits": 1}
    finally:
        release.set()
    await asyncio.wait_for(settle(svc), 2)

    await svc.tick()

    assert svc.registry.get(sid).context_percent == 50
    assert calls == {"context": 2, "limits": 2}


async def test_a_codex_rollout_read_that_hangs_costs_the_tick_its_deadline_not_the_loop(stack, monkeypatch):
    svc, it, files, r, w = stack
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.05)
    release = threading.Event()

    class Hung(CodexSessionFiles):
        def rate_limits(self):
            release.wait(5)
            return None

    svc.adapters["codex"].files = Hung(files.root.parent / "codex-sessions")
    started = time.monotonic()
    try:
        await svc.tick()
        elapsed = time.monotonic() - started
    finally:
        release.set()
    assert elapsed < 1, "the tick gave up on the read at its deadline instead of waiting for it"


async def test_windows_iterm2_lost_while_away_are_announced_after_it_reconnects_and_before_the_snapshot(make_service):
    """What the app tells a person's close from iTerm2 going away by (ClosedWindowTriage): a quit or a
    crash drops the connection -- `iterm.disconnected` -- and no tick can see a window go while iTerm2
    is away. Those windows are announced closed by the first tick once it is back, which runs before
    the reply to the snapshot the app asks for on `iterm.connected`."""
    async def no_wait(_seconds):
        await asyncio.sleep(0.001)

    svc = make_service(supervisor={"reconnect_sleep": no_wait})
    await svc.start()
    it = svc.iterm
    r, w = await app_connection(svc.rpc.path)
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    await drain_events(r)

    await it.disconnect()
    await it.close_window(wid)
    events = [m.get("event") for m in await drain_events(r)]
    assert "iterm.disconnected" in events and "window.closed" not in events

    await it.reconnect()
    assert await next_event(r, "iterm.connected") == {"version": "3.7.2"}
    w.write((json.dumps({"id": 9, "method": "workspace.snapshot", "params": None}) + "\n").encode())
    await w.drain()
    before_reply: list[dict] = []
    while (msg := json.loads(await asyncio.wait_for(r.readline(), 2))).get("id") != 9:
        before_reply.append(msg)
    assert {"event": "window.closed", "payload": {"windowId": wid}} in before_reply
    assert msg["result"]["connected"] is True and msg["result"]["sessions"] == []
    w.close()


async def test_the_tick_reads_each_clis_version_from_its_own_files(stack):
    svc, it, files, r, w = stack
    first = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    second = (await call(r, w, "window.createTask", {"taskId": "t2", "cwd": "/wt2", "title": "y", "frame": FRAME},
                         id_=2))["result"]["windowId"]
    claude, codex = it.windows[first]["sessions"][0], it.windows[second]["sessions"][0]
    files.root.mkdir(parents=True)
    (files.root / "4242.json").write_text(json.dumps({"pid": 4242, "sessionId": "c1", "cwd": "/wt", "status": "idle",
                                                      "version": "2.1.301"}))
    await it.user_runs(claude, "claude", job_pid=4242)
    await it.user_runs(codex, "codex", job_pid=4343, title="Codex")
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/codex", {"hook_event_name": "SessionStart", "session_id": "thread-v",
                                                      "cwd": "/wt2", "_aiterm_iterm_session_id": codex})
    rollout = svc.adapters["codex"].files.root / "2026" / "09" / "22" / "rollout-2026-09-22T09-26-25-thread-v.jsonl"
    rollout.parent.mkdir(parents=True)
    rollout.write_text(json.dumps({"type": "session_meta", "payload": {"id": "thread-v", "session_id": "thread-v",
                                                                       "cli_version": "0.160.0"}}) + "\n")

    await svc.tick()

    assert svc.registry.get(claude).cli_version == "2.1.301"
    assert svc.registry.get(codex).cli_version == "0.160.0"
    await it.user_runs(claude, "claude", job_pid=4244)  # another Claude in the tab, its file not written yet
    await svc.tick()
    assert svc.registry.get(claude).cli_version is None


async def test_codex_rollout_cannot_change_a_replacement_thread(stack, monkeypatch):
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=500, title="Codex")
    await svc.tick()
    svc.adapters["codex"].threads.bind(sid, "old-thread", parse_codex_hook({"hook_event_name": "SessionStart", "session_id": "old-thread"}))

    async def replaced_during_read(name, work, nothing):
        from aitermd.agents.codex import CodexReading

        svc.adapters["codex"].threads.bind(sid, "new-thread",
                                           parse_codex_hook({"hook_event_name": "SessionStart", "session_id": "new-thread"}))
        return {sid: CodexReading(90, "old-version", None)}

    monkeypatch.setattr(svc, "run_check", replaced_during_read)
    assert await svc.observe(svc.adapters["codex"].rollout_plan({sid: "old-thread"})) == []
    session = svc.registry.get(sid)
    assert (session.context_percent, session.cli_version) == (None, None)


async def test_service_stop_drains_the_shared_tick_started_by_an_unplaced_hook(make_service):
    svc = make_service()
    await svc.start()
    entered, finished, release = asyncio.Event(), asyncio.Event(), asyncio.Event()

    async def gated_tick():
        entered.set()
        try:
            await release.wait()
        finally:
            finished.set()

    svc.hook_router._tick = gated_tick
    try:
        assert await post_hook(svc.hooks.socket_path, "/hook/codex", {
            "hook_event_name": "UserPromptSubmit", "session_id": "unplaced", "cwd": "/missing"}) == 200
        await asyncio.wait_for(entered.wait(), 1)
        await asyncio.wait_for(svc.stop(), 1)
        assert finished.is_set(), "the shielded tick must end before the service finishes stopping"
    finally:
        release.set()
        await asyncio.wait_for(finished.wait(), 1)


async def test_snapshot_uses_app_supplied_claude_directory(stack, tmp_path, monkeypatch):
    svc, _, _, r, w = stack
    profile = tmp_path / "Claude Profile"
    sessions = profile / "sessions"
    sessions.mkdir(parents=True)
    (sessions / "123.json").write_text(json.dumps({"pid": 123, "sessionId": "moved", "status": "idle"}))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "wrong"))
    response = await call(r, w, "workspace.snapshot", {"claudeConfigDirectory": str(profile)})
    assert response["result"]["claudeConfigDirectory"] == str(profile)
    assert svc.adapters["claude"].files.root == sessions
    assert svc.resolver.adapters["claude"].files.pid_for_session("moved") == 123
    other = tmp_path / "other"
    await call(r, w, "workspace.snapshot", {"claudeConfigDirectory": str(other)})
    assert svc.adapters["claude"].files.pid_for_session("moved") is None


async def test_snapshot_echoes_the_claude_directory_as_the_app_spelled_it(stack, tmp_path):
    svc, _, _, r, w = stack
    spelled = f"{tmp_path}/./Claude Profile"  # pathlib would spell it without the "./"
    response = await call(r, w, "workspace.snapshot", {"claudeConfigDirectory": spelled})
    assert response["result"]["claudeConfigDirectory"] == spelled
    assert svc.adapters["claude"].files.root == tmp_path / "Claude Profile" / "sessions"


@pytest.mark.parametrize("directory", ["", "relative/path", "~/claude"])
async def test_snapshot_rejects_nonabsolute_claude_directory(stack, directory):
    svc, _, _, r, w = stack
    root = svc.adapters["claude"].files.root
    response = await call(r, w, "workspace.snapshot", {"claudeConfigDirectory": directory})
    assert response["error"]["code"] == "bad_params"
    assert svc.adapters["claude"].files.root == root


async def test_closed_session_forgets_prompt_attribution(stack):
    svc, *_ = stack
    svc.hook_router.typed_by_you = lambda _: True
    svc.hook_router._note_prompt("reused", "first")
    svc._forget_session("reused")
    assert "reused" not in svc.hook_router._prompted


async def test_tick_recovers_codex_completion_without_stop_or_seen_spinner(stack):
    from datetime import UTC, datetime
    svc, it, files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "codex", job_pid=104, title="Codex")
    await svc.tick()
    base = {"session_id": "thread-turn", "cwd": "/wt", "_aiterm_iterm_session_id": sid}
    await svc.hook_router.handle_hook("/hook/codex", {**base, "hook_event_name": "SessionStart"})
    await svc.hook_router.handle_hook("/hook/codex", {**base, "hook_event_name": "UserPromptSubmit"})
    path = svc.adapters["codex"].files.root / "rollout-2026-10-28-thread-turn.jsonl"
    path.parent.mkdir(parents=True, exist_ok=True)
    def event(kind, delay):
        return json.dumps({"type": "event_msg", "timestamp": datetime.fromtimestamp(svc.clock() + delay, UTC).isoformat(),
                           "payload": {"type": kind}}) + "\n"
    path.write_text(event("task_complete", 1))
    await svc.tick()
    assert svc.registry.get(sid).state == "done"
    with path.open("a") as stream:
        stream.write(event("task_started", 2))
    await svc.tick()
    assert svc.registry.get(sid).state == "working"


async def _idle_claude_known_by_its_file(svc, r, w, pid, conversation):
    """A Claude tab in /wt whose turn ended before this daemon started: no hook of it since, only its session file."""
    wid = (await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    sid = svc.iterm.windows[wid]["sessions"][0]
    await svc.iterm.user_runs(sid, "claude", job_pid=pid)
    svc.adapters["claude"].files.root.mkdir(parents=True, exist_ok=True)
    (svc.adapters["claude"].files.root / f"{pid}.json").write_text(json.dumps(
        {"pid": pid, "sessionId": conversation, "cwd": "/wt", "status": "idle", "updatedAt": 1}))
    await svc.tick()
    return wid, sid


async def test_a_tab_known_only_by_its_session_file_takes_no_siblings_turn(stack):
    """After a restart, an idle review tab is known only by its session file. A new tab opened in the same worktree
    posts its first prompt before a tick has seen it run Claude: the post must wait for its own tab rather than land
    on the idle one by directory, which then read working for good (FE Sprint 84, fe-1801-review-3)."""
    svc, it, files, r, w = stack
    wid, idle = await _idle_claude_known_by_its_file(svc, r, w, 951, "review-3")
    assert svc.registry.get(idle).conversation_id == "review-3"
    new = (await call(r, w, "tab.create", {"windowId": wid, "cwd": "/wt"}, id_=2))["result"]["sessionId"]
    # The new Claude runs and has written its file, but no tick has classified its tab yet.
    await it.user_runs(new, "claude", job_pid=952)
    (files.root / "952.json").write_text(json.dumps(
        {"pid": 952, "sessionId": "review-4", "cwd": "/wt", "status": "busy", "updatedAt": 2}))
    base = {"session_id": "review-4", "cwd": "/wt"}
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": "review"})
    assert (svc.registry.get(idle).state, svc.registry.get(new).state) == ("idle", "working")
    await svc.hook_router.handle_hook("/hook/claude", {**base, "hook_event_name": "Stop"})
    (files.root / "952.json").write_text(json.dumps(
        {"pid": 952, "sessionId": "review-4", "cwd": "/wt", "status": "idle", "updatedAt": 3}))
    await svc.tick()
    assert (svc.registry.get(idle).state, svc.registry.get(new).state) == ("idle", "done")


async def test_a_conversation_a_hook_named_is_not_replaced_by_the_session_file(stack):
    """A `/clear` names the new conversation in its SessionStart before Claude rewrites its file: the file's older id
    must not take the tab back."""
    svc, it, files, r, w = stack
    _, sid = await _idle_claude_known_by_its_file(svc, r, w, 953, "before")
    svc.status.apply_metadata(sid, conversation="after")
    await svc.tick()
    assert svc.registry.get(sid).conversation_id == "after"


@pytest.mark.parametrize("reader", ["claude", "test_activity"])
async def test_tick_bounds_file_reads_and_does_not_overlap_a_stuck_reader(make_service, monkeypatch, reader):
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 0.02)
    svc = make_service()
    _, sid = await svc.iterm.create_window("/wt", "worker", {}, Frame(0, 0, 10, 10))
    await svc.iterm.user_runs(sid, "claude", job_pid=710)
    release, entered = threading.Event(), asyncio.Event()
    loop = asyncio.get_running_loop()
    calls = []

    def stuck(*args):
        calls.append(args)
        loop.call_soon_threadsafe(entered.set)
        release.wait(5)
        raise OSError("mount gone")

    target, method = (svc.adapters["claude"].files, "read") if reader == "claude" else (svc.test_activity, "read")
    monkeypatch.setattr(target, method, stuck)
    try:
        tick = asyncio.create_task(svc.tick())
        await asyncio.wait_for(entered.wait(), 2)
        await asyncio.wait_for(tick, 2)
        await asyncio.wait_for(svc.tick(), 2)
        assert len(calls) == 1
    finally:
        release.set()


def test_optional_hook_fields_are_keyword_only():
    with pytest.raises(TypeError):
        HookEvent("claude", "subagentStart", "conversation", "/wt", "child")
    assert HookEvent("claude", "subagentStart", "conversation", "/wt", subagent_id="child").subagent_id == "child"


@pytest.mark.parametrize("helper_first", [False, True])
async def test_worker_and_helper_can_retry_the_same_tab_key(stack, helper_first):
    """The app keys an Operator extra tab `worker:<key>`; a workflow's own key never carries that prefix."""
    svc, it, files, r, w = stack
    window = await call(r, w, "window.createTask", {"taskId": "one", "cwd": "/wt", "frame": FRAME})
    wid = window["result"]["windowId"]
    common = {"windowId": wid, "background": True, "agentCommand": "echo called"}
    worker, helper = common | {"tabKey": "worker:review"}, common | {"tabKey": "review"}
    params = [helper, worker] if helper_first else [worker, helper]
    sessions = [(await call(r, w, "tab.create", p))["result"]["sessionId"] for p in params]
    assert len(set(sessions)) == 2
    for p, sid in zip(params, sessions, strict=True):
        assert (await call(r, w, "tab.create", p))["result"]["sessionId"] == sid
        assert svc.registry.get(sid).tab_key == p["tabKey"]
        assert [cmd for session, cmd in it.sent if session == sid] == [" echo called\n"]


async def test_concurrent_helper_and_worker_retries_execute_once_per_key(stack):
    svc, it, _, reader, writer = stack
    window = await call(reader, writer, "window.createTask", {"taskId": "task", "cwd": "/wt", "frame": FRAME})
    common = {"windowId": window["result"]["windowId"], "agentCommand": "echo once"}
    replies = await asyncio.gather(*(svc.windows.create_tab(common | {"tabKey": key}) for key in ["review", "worker:review"] * 2))
    ids = [r["sessionId"] for r in replies]
    assert ids == ids[:2] * 2 and ids[0] != ids[1]
    assert [cmd for session, cmd in it.sent if session in ids] == [" echo once\n"] * 2


async def test_a_keyed_background_command_runs_in_its_shell_and_closes_it(stack, tmp_path):
    svc, it, files, r, w = stack
    window = await call(r, w, "window.createTask", {"taskId": "one", "cwd": "/wt", "frame": FRAME})
    import shlex
    result = tmp_path / "received"
    cmd = "printf '%s' review > " + shlex.quote(str(result)) + "; exit 23"
    tab = await call(r, w, "tab.create", {"windowId": window["result"]["windowId"], "tabKey": "review",
                                        "background": True, "agentCommand": cmd})
    typed = next(text for session, text in it.sent if session == tab["result"]["sessionId"])
    assert typed == " " + cmd + "\n"
    assert subprocess.run(["/bin/zsh", "-f", "-c", typed + "\nexit 99"]).returncode == 23
    assert result.read_text() == "review"


@pytest.mark.parametrize("agent", ["claude", "codex", "agy", "pi"])
async def test_helper_events_leave_the_working_conversation_alone(stack, agent):
    svc, it, files, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    worker = it.windows[wid]["sessions"][0]
    parent = "claude" if agent == "pi" else agent
    await it.user_runs(worker, parent, job_pid=101)
    if parent == "claude":
        files.root.mkdir(exist_ok=True)
        write_claude_session(files.root, 101, sessionId="outer", cwd="/wt", status="busy")
    await svc.tick()
    svc.registry.set_conversation(worker, "outer")
    svc.registry.set_state(worker, "working")
    sid = (await call(r, w, "tab.create", {"windowId": wid, "tabKey": "review", "background": True}))["result"]["sessionId"]
    await it.user_runs(sid, agent, job_pid=102)
    await svc.tick()
    if agent == "claude":
        write_claude_session(files.root, 102, sessionId="child", cwd="/wt", status="idle")
    body = {"session_id": "child", "cwd": "/wt", "_aiterm_iterm_session_id": sid}
    if agent == "agy":
        body.update({"hookEventName": "Stop", "conversationId": "child", "fullyIdle": True, "lastUserInput": "help"})
        await svc.hook_router.handle_hook("/statusline/agy", body | {"agent_state": "idle", "task_count": 9})
    else:
        body["hook_event_name"] = "agent_settled" if agent == "pi" else "Stop"
        if agent == "claude":
            body.pop("_aiterm_iterm_session_id")
            await svc.hook_router.handle_hook("/statusline", body | {"context_window": {"used_percentage": 87}})
    await svc.hook_router.handle_hook("/hook/" + agent, body)
    await svc.tick()
    outer = svc.registry.get(worker)
    assert (outer.agent, outer.state, outer.conversation_id, outer.job_pid) == (parent, "working", "outer", 101)
    assert outer.context_percent != 87
    await it.user_closes_session(sid)
    await svc.tick()
    await svc.hook_router.handle_hook("/hook/" + agent, body)
    assert svc.registry.get(worker).state == "working"
    # The positive control uses the installed driver’s own event and placement, including Claude’s PID.
    own = {"session_id": "outer", "cwd": "/wt", "_aiterm_iterm_session_id": worker, "hook_event_name": "Stop"}
    if parent == "agy":
        own.update({"hookEventName": "Stop", "conversationId": "outer", "fullyIdle": True, "lastUserInput": "task"})
    await svc.hook_router.handle_hook("/hook/" + parent, own)
    assert svc.registry.get(worker).state == "done"
    assert svc.registry.get(worker).conversation_id == "outer"


async def test_window_close_require_idle_defers_for_uncorroborated_or_holding_agy(stack, tmp_path):
    """Unattended window.close(requireIdle=True) fails closed for a rediscovered agy process (even after >5s
    with no post, or after a nested child's Stop(fullyIdle=True)), defers while holds_turn background work runs,
    and closes once corroborated idle with no holding work."""
    svc, it, _, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t-agy", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "agy", job_pid=201)
    await svc.tick()

    # 1. Immediately after discovery (and >5s later with no status-line post): defers.
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-agy"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows

    later = svc.clock() + 10.0
    svc.clock = lambda: later
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-agy"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows

    # 2. Nested child firing SessionStart + Stop(fullyIdle=True) before parent's status line leaves
    # conversation_id unset, defers window.close(requireIdle=True), and refuses session.closeIdle.
    nested = "ca60a98c-1111-2222-3333-444444444444"
    await svc.hook_router.handle_hook("/hook/agy", {
        "hookEventName": "SessionStart", "conversationId": nested, "cwd": "/wt",
        "lastUserInput": "WF_AGENT_OK", "_aiterm_iterm_session_id": sid,
    })
    await svc.hook_router.handle_hook("/hook/agy", {
        "hookEventName": "Stop", "conversationId": nested, "cwd": "/wt",
        "lastUserInput": "WF_AGENT_OK", "fullyIdle": True, "_aiterm_iterm_session_id": sid,
    })
    assert svc.registry.get(sid).conversation_id is None
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-agy"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    await call(r, w, "session.setOwnership", {"sessionId": sid, "ownership": 1})
    closed = await call(r, w, "session.closeIdle", {
        "sessionId": sid, "ownership": 1, "conversation": nested, "owner": {"taskId": "t-agy"},
    })
    assert closed["result"]["result"] == "refused"
    assert wid in it.windows

    # 3. Parent's first interactive status line arrives with agent_state='working' (task_count=0):
    # corroborates state AND moves tab to working -> still defers.
    parent = "dbc4da62-8b3e-4062-b9fb-043c40e7a74f"
    tf = tmp_path / "antigravity-cli" / "brain" / parent / ".system_generated" / "logs" / "transcript_full.jsonl"
    tf.parent.mkdir(parents=True)
    tf.write_text("", encoding="utf-8")
    reported = str(tmp_path / "antigravity" / "brain" / parent / ".system_generated" / "logs" / "transcript.jsonl")
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "working", "conversation_id": parent, "session_id": parent, "cwd": "/wt",
        "transcript_path": reported, "_aiterm_iterm_session_id": sid,
    })
    assert svc.registry.get(sid).state == "working"
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-agy"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows

    # 4. Parent's status line switches to idle with task_count=1: holds turn -> still defers.
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": parent, "session_id": parent, "cwd": "/wt",
        "transcript_path": reported, "task_count": 1, "_aiterm_iterm_session_id": sid,
    })
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-agy"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows

    # 5. Parent settles idle with task_count=0: closes cleanly with {}.
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": parent, "session_id": parent, "cwd": "/wt",
        "transcript_path": reported, "_aiterm_iterm_session_id": sid,
    })
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-agy"}, "requireIdle": True})
    assert reply["result"] == {}
    assert wid not in it.windows


async def test_window_close_require_idle_revalidates_hold_arriving_before_close(stack, monkeypatch, tmp_path):
    """If background work arrives after Swift's check (and even while close_windows awaits the transaction),
    in-transaction revalidation keeps the window open and returns deferred."""
    from aitermd.models import BackgroundJob
    svc, it, _, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t-race", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "agy", job_pid=202)
    await svc.tick()
    parent = "dbc4da62-8b3e-4062-b9fb-043c40e7a74f"
    tf = tmp_path / "antigravity-cli" / "brain" / parent / ".system_generated" / "logs" / "transcript_full.jsonl"
    tf.parent.mkdir(parents=True)
    tf.write_text("", encoding="utf-8")
    reported = str(tmp_path / "antigravity" / "brain" / parent / ".system_generated" / "logs" / "transcript.jsonl")
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": parent, "session_id": parent, "cwd": "/wt",
        "transcript_path": reported, "_aiterm_iterm_session_id": sid,
    })

    orig_close = it.close_windows

    async def inject_hold_then_close(window_ids, owner, revalidate=None):
        svc.registry.set_stop_work(sid, (BackgroundJob("shell", "sleep 60", task_id="t-1"),))
        return await orig_close(window_ids, owner, revalidate)

    monkeypatch.setattr(it, "close_windows", inject_hold_then_close)
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-race"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows


async def test_replacement_agy_pid_between_polls_and_restarted_ask_question_defer_close(stack, tmp_path):
    """Between-polls agy PID replacement inheriting stale `done` still transitions to `working` on its first
    status line (deferring close), and a restarted agy tab with an open `ask_question` lands `needsInput`
    immediately on its first idle status line (deferring close before any poll runs)."""
    import json
    svc, it, _, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t-repl", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "agy", job_pid=210)
    await svc.tick()
    old_conv = "11111111-1111-1111-1111-111111111111"
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "working", "conversation_id": old_conv, "session_id": old_conv, "cwd": "/wt",
        "_aiterm_iterm_session_id": sid,
    })
    await svc.hook_router.handle_hook("/hook/agy", {
        "hookEventName": "Stop", "conversationId": old_conv, "cwd": "/wt",
        "lastUserInput": "done", "fullyIdle": True, "_aiterm_iterm_session_id": sid,
    })
    assert svc.registry.get(sid).state == "done"

    # Old agy exits and a new agy starts between polls -> registry preserves `done` and clears conversation.
    await it.user_runs(sid, "-zsh", job_pid=211)
    await it.user_runs(sid, "agy", job_pid=212)
    await svc.tick()
    assert (svc.registry.get(sid).state, svc.registry.get(sid).conversation_id) == ("done", None)

    new_conv = "22222222-2222-2222-2222-222222222222"
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "working", "conversation_id": new_conv, "session_id": new_conv, "cwd": "/wt",
        "_aiterm_iterm_session_id": sid,
    })
    assert svc.registry.get(sid).state == "working"
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-repl"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows

    # Now simulate a restarted agy tab whose transcript ends in an unanswered ask_question.
    ask_conv = "33333333-3333-3333-3333-333333333333"
    tf = tmp_path / "antigravity-cli" / "brain" / ask_conv / ".system_generated" / "logs" / "transcript_full.jsonl"
    tf.parent.mkdir(parents=True)
    tf.write_text(json.dumps({
        "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
        "tool_calls": [{"name": "ask_question", "args": {"questions": [{"question": "Q?", "options": ["A", "B"]}]}}],
    }) + "\n", encoding="utf-8")
    reported = str(tmp_path / "antigravity" / "brain" / ask_conv / ".system_generated" / "logs" / "transcript.jsonl")

    wid2 = (await call(r, w, "window.createTask", {"taskId": "t-ask", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid2 = it.windows[wid2]["sessions"][0]
    await it.user_runs(sid2, "agy", job_pid=213)
    await svc.tick()
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": ask_conv, "session_id": ask_conv, "cwd": "/wt",
        "transcript_path": reported, "_aiterm_iterm_session_id": sid2,
    })
    assert svc.registry.get(sid2).state == "needsInput"
    reply2 = await call(r, w, "window.close", {"windowId": wid2, "owner": {"taskId": "t-ask"}, "requireIdle": True})
    assert reply2["result"] == {"deferred": True}
    assert wid2 in it.windows


async def test_first_adopted_agy_idle_defers_close_during_read_and_on_timeout(stack, monkeypatch, tmp_path):
    """On a restarted agy tab's first idle status line, window.close(requireIdle=True) must defer while the
    transcript read is in flight AND when that read fails/times out with task_count=0 (same shape as an
    unanswered ask_question), until a subsequent tick reads the transcript."""
    import asyncio
    import json
    svc, it, _, r, w = stack

    # 1. Close arriving WHILE the agy adapter's `read_transcript` is awaiting on the first idle status line must defer.
    ask_conv = "44444444-4444-4444-4444-444444444444"
    tf = tmp_path / "antigravity-cli" / "brain" / ask_conv / ".system_generated" / "logs" / "transcript_full.jsonl"
    tf.parent.mkdir(parents=True)
    tf.write_text(json.dumps({
        "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
        "tool_calls": [{"name": "ask_question", "args": {"questions": [{"question": "Q?", "options": ["A", "B"]}]}}],
    }) + "\n", encoding="utf-8")
    reported = str(tmp_path / "antigravity" / "brain" / ask_conv / ".system_generated" / "logs" / "transcript.jsonl")

    wid = (await call(r, w, "window.createTask", {"taskId": "t-await", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "agy", job_pid=220)
    await svc.tick()

    entered, release = asyncio.Event(), asyncio.Event()
    orig_read = svc.adapters["agy"].read_transcript

    async def slow_read(path):
        entered.set()
        await release.wait()
        return await orig_read(path)

    monkeypatch.setattr(svc.adapters["agy"], "read_transcript", slow_read)
    post_task = asyncio.create_task(svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": ask_conv, "session_id": ask_conv, "cwd": "/wt",
        "transcript_path": reported, "_aiterm_iterm_session_id": sid,
    }))
    await entered.wait()
    # Mid-read: not yet corroborated, so close defers instead of terminating the unanswered question.
    mid_reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-await"}, "requireIdle": True})
    assert mid_reply["result"] == {"deferred": True}
    assert wid in it.windows
    release.set()
    await post_task
    assert svc.registry.get(sid).state == "needsInput"
    after_reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-await"}, "requireIdle": True})
    assert after_reply["result"] == {"deferred": True}
    assert wid in it.windows

    # 2. Failed/timed-out read on an adopted idle tab with an EXISTING transcript and task_count=0 holds
    # a fallback until a subsequent tick succeeds.
    timeout_conv = "55555555-5555-5555-5555-555555555555"
    timeout_tf = (tmp_path / "antigravity-cli" / "brain" / timeout_conv
                  / ".system_generated" / "logs" / "transcript_full.jsonl")
    timeout_tf.parent.mkdir(parents=True)
    timeout_tf.write_text("", encoding="utf-8")
    timeout_reported = str(tmp_path / "antigravity" / "brain" / timeout_conv
                           / ".system_generated" / "logs" / "transcript.jsonl")

    wid2 = (await call(r, w, "window.createTask", {"taskId": "t-timeout", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid2 = it.windows[wid2]["sessions"][0]
    await it.user_runs(sid2, "agy", job_pid=221)
    await svc.tick()

    async def timed_out_read(_path):
        return None

    monkeypatch.setattr(svc.adapters["agy"], "read_transcript", timed_out_read)
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": timeout_conv, "session_id": timeout_conv, "cwd": "/wt",
        "transcript_path": timeout_reported, "_aiterm_iterm_session_id": sid2,
    })
    deferred = await call(r, w, "window.close", {"windowId": wid2, "owner": {"taskId": "t-timeout"}, "requireIdle": True})
    assert deferred["result"] == {"deferred": True}
    assert wid2 in it.windows

    # Once the transcript is read cleanly on a tick, the fallback clears and close succeeds.
    monkeypatch.setattr(svc.adapters["agy"], "read_transcript", orig_read)
    await svc.tick()
    closed = await call(r, w, "window.close", {"windowId": wid2, "owner": {"taskId": "t-timeout"}, "requireIdle": True})
    assert closed["result"] == {}
    assert wid2 not in it.windows

    # 3. Adopted post-/clear idle tab whose transcript file does NOT exist yet (task_count=0):
    # no phantom fallback hold, closes cleanly with {}.
    clear_conv = "66666666-6666-6666-6666-666666666666"
    clear_reported = str(tmp_path / "antigravity" / "brain" / clear_conv
                         / ".system_generated" / "logs" / "transcript.jsonl")
    wid3 = (await call(r, w, "window.createTask", {"taskId": "t-clear", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid3 = it.windows[wid3]["sessions"][0]
    await it.user_runs(sid3, "agy", job_pid=222)
    await svc.tick()
    await svc.hook_router.handle_hook("/statusline/agy", {
        "agent_state": "idle", "conversation_id": clear_conv, "session_id": clear_conv, "cwd": "/wt",
        "transcript_path": clear_reported, "_aiterm_iterm_session_id": sid3,
    })
    closed3 = await call(r, w, "window.close", {"windowId": wid3, "owner": {"taskId": "t-clear"}, "requireIdle": True})
    assert closed3["result"] == {}
    assert wid3 not in it.windows


async def test_window_close_require_idle_defers_when_process_replaces_between_polls(stack):
    """If a pane's foreground process changes between polls (new PID or same-PID `exec`), close_windows's
    in-transaction (jobPid, commandLine) check defers the close; conversely, an idle agent launched through
    a foreground runner (where `resolve_agents` stored the child PID in `job_pid` while iTerm2 keeps the
    runner PID in `iterm_job_pid`) still closes cleanly."""
    from dataclasses import replace as dc_replace
    svc, it, _, r, w = stack
    wid = (await call(r, w, "window.createTask", {"taskId": "t-pid", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid = it.windows[wid]["sessions"][0]
    await it.user_runs(sid, "-zsh", job_pid=301)
    await svc.tick()
    assert svc.registry.get(sid).job_pid == 301

    # 1. New PID replacement before the next poll runs -> defers.
    await it.user_runs(sid, "agy", job_pid=302)
    reply = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-pid"}, "requireIdle": True})
    assert reply["result"] == {"deferred": True}
    assert wid in it.windows

    # 2. Same-PID `exec agy` before the next poll runs -> commandLine changed -> defers.
    await it.user_runs(sid, "agy", job_pid=301)
    reply2 = await call(r, w, "window.close", {"windowId": wid, "owner": {"taskId": "t-pid"}, "requireIdle": True})
    assert reply2["result"] == {"deferred": True}
    assert wid in it.windows

    # 3. Runner-wrapped idle Claude worker (runner PID 400 -> resolved child PID 401): closes cleanly with {}.
    wid3 = (await call(r, w, "window.createTask", {"taskId": "t-runner", "cwd": "/wt", "frame": FRAME}))["result"]["windowId"]
    sid3 = it.windows[wid3]["sessions"][0]
    await it.user_runs(sid3, "aiterm-worker-guard -- claude", job_pid=400)
    # Simulate resolve_agents replacing job_pid/command_line with child Claude while preserving iterm_job_pid/command_line.
    raw = it.sessions[sid3]
    it.sessions[sid3] = dc_replace(
        raw, job_pid=401, command_line="claude",
        iterm_job_pid=400, iterm_command_line="aiterm-worker-guard -- claude",
    )
    await svc.tick()
    assert (svc.registry.get(sid3).job_pid, svc.registry.get(sid3).iterm_job_pid) == (401, 400)
    closed = await call(r, w, "window.close", {"windowId": wid3, "owner": {"taskId": "t-runner"}, "requireIdle": True})
    assert closed["result"] == {}
    assert wid3 not in it.windows


async def test_wait_detail_can_repeat_after_both_sources_clear_in_the_same_tick(stack, monkeypatch):
    svc, it, _, r, w = stack
    monkeypatch.setattr(service, "POLL_SECONDS", 3600)
    _, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=782)

    async def ask():
        it.screens[sid] = "Do you trust the files in this folder?"
        it.user_sets_status(sid, "waiting", "Trust this folder?")
        await svc.tick()
        await svc.tick()
        assert svc.registry.get(sid).status_detail == "Trust this folder?"

    await ask()
    it.screens[sid] = ""
    it.user_sets_status(sid, "idle")
    await svc.tick()
    assert svc.registry.get(sid).state == "idle"
    assert svc.registry.get(sid).status_detail is None
    await ask()


async def test_wait_detail_changes_and_clears_on_failed_read_while_connected(stack, monkeypatch):
    svc, it, _, r, w = stack
    monkeypatch.setattr(service, "POLL_SECONDS", 3600)
    _, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=782)
    it.screens[sid] = "Do you trust the files in this folder?"
    it.user_sets_status(sid, "waiting", "Trust this folder?")
    await svc.tick()
    await svc.tick()
    assert (await call(r, w, "sessions.list"))["result"][0]["statusDetail"] == "Trust this folder?"
    assert (await call(r, w, "workspace.snapshot"))["result"]["sessions"][0]["statusDetail"] == "Trust this folder?"
    it.user_sets_status(sid, "Waiting", "Allow access?")
    await svc.tick()
    assert (await next_event(r, "session.changed"))["statusDetail"] == "Allow access?"
    await svc.tick()
    it.snapshot_error = ItermUnavailable("timeout")
    with pytest.raises(ItermUnavailable):
        await svc.tick()
    cleared = await next_event(r, "session.changed")
    assert cleared["statusDetail"] is None and cleared["state"] == "needsInput"
    with pytest.raises(ItermUnavailable):
        await svc.tick()
    it.snapshot_error = None
    it.user_sets_status(sid, "waiting")
    await svc.tick()
    assert not [m for m in await drain_events(r) if m.get("event") == "session.changed"]
    it.user_sets_status(sid, "waiting", "Allow access?")
    await svc.tick()
    assert (await next_event(r, "session.changed"))["statusDetail"] == "Allow access?"
    await it.disconnect()
    assert (await next_event(r, "session.changed"))["statusDetail"] is None
    await it.reconnect()
    it.user_sets_status(sid, "waiting", "Sign in")
    await svc.tick()
    assert (await next_event(r, "session.changed"))["statusDetail"] == "Sign in"


async def test_wait_detail_cannot_drive_a_turn_or_outlive_its_hook(stack, monkeypatch):
    svc, it, files, r, w = stack
    monkeypatch.setattr(service, "POLL_SECONDS", 3600)
    _, sid = await task_tab(svc, r, w)
    await it.user_runs(sid, "claude", job_pid=778)
    files.root.mkdir(parents=True)
    write_claude_file(files, 778, "busy", 999)
    await svc.tick()
    await drain_events(r)
    for status, detail in [("working", "Reading"), ("working", "Editing"), ("Waiting", "Confirm")]:
        it.user_sets_status(sid, status, detail)
        await svc.tick()
    assert not [m for m in await drain_events(r) if m.get("event") == "session.changed"]
    assert svc.registry.get(sid).state == "working"

    async def hook(name):
        await svc.hook_router.handle_hook("/hook/claude", {"session_id": "c778", "cwd": "/wt", "hook_event_name": name})
        return await next_event(r, "session.changed")

    assert (await hook("PermissionRequest"))["statusDetail"] is None
    await svc.tick()
    assert (await next_event(r, "session.changed"))["statusDetail"] == "Confirm"
    resumed = await hook("UserPromptSubmit")
    assert resumed["state"] == "working" and resumed["statusDetail"] is None
    assert (await hook("PermissionRequest"))["statusDetail"] is None
    await svc.tick()
    assert svc.registry.get(sid).status_detail is None
    it.user_sets_status(sid, "waiting", "Approve changes")
    await svc.tick()
    assert (await next_event(r, "session.changed"))["statusDetail"] == "Approve changes"
    it.user_sets_status(sid, "working", "Checking")
    await svc.tick()
    mismatch = await next_event(r, "session.changed")
    assert mismatch["statusDetail"] is None and mismatch["state"] == "needsInput"


async def test_the_snapshot_says_whether_the_tabs_were_read_since_iterm2_connected(stack):
    """A first read that failed leaves the list as it was: the app waits for a good one before it compares tabs."""
    svc, it, files, r, w = stack
    await call(r, w, "window.createTask", {"taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME})
    assert (await call(r, w, "workspace.snapshot", id_=2))["result"]["tabsRead"] is True
    await it.disconnect()
    assert (await call(r, w, "workspace.snapshot", id_=3))["result"]["tabsRead"] is False
    it.snapshot_error = ItermUnavailable("iTerm2 did not answer within 10s")
    await it.reconnect()
    unread = (await call(r, w, "workspace.snapshot", id_=4))["result"]
    assert unread["connected"] is True and unread["tabsRead"] is False
    it.snapshot_error = None
    read = (await call(r, w, "workspace.snapshot", id_=5))["result"]
    assert read["tabsRead"] is True and len(read["sessions"]) == 1


@pytest.mark.parametrize("completion", ["child", "parent"])
async def test_watcher_shell_remains_visible_between_runs(adopted_claude, completion):
    from tests.builders import child_launch
    svc, sid, now, path, post, listed = adopted_claude
    child = path.with_suffix("") / "subagents" / "agent-a1.jsonl"
    child.parent.mkdir(parents=True)
    os.utime(svc.adapters["claude"].files.root / "400.json", (90, 90))
    await post("UserPromptSubmit")
    _append(path, *child_launch("a1", at=105, description="Watch release"))
    now[0] = 106
    await post("SubagentStart", agent_id="a1", agent_type="general-purpose")

    def nested(*records):
        _append(child, *(dict(r, sessionId=path.stem, isSidechain=True, agentId="a1") for r in records))

    nested(*shell_launch(at=107, description="Wait for next check"), CHILD_STOPPED | {"timestamp": "1970-01-01T00:01:49Z"})
    now[0] = 109
    await post("SubagentStop", agent_id="a1")
    if completion == "parent":
        await post("Stop", background_tasks=[])  # A whole child run between reads.
    state, _ = await listed()
    session = svc.registry.get(sid)
    assert state == ("done" if completion == "parent" else "working")
    [job] = session.to_json()["work"]
    assert job["ownerLabel"] == "Watch release" and job["displayLabel"] == "Wait for next check"
    assert job["text"] == "npm run test" and not job["holdsTurn"]
    assert [r["owner"] for r in session.to_json()["jobs"] if r["id"] == "job1"] == [{"id": "a1", "startedAt": 106}]
    await post("UserPromptSubmit")
    renamed = child.rename(child.with_suffix(".missing"))
    await listed()
    assert session.to_json()["work"] == [job]
    renamed.rename(child)
    if completion == "child":
        nested(shell_completed(at=110))
    else:
        _append(path, shell_completed(at=110))
    now[0] = 110
    assert (await listed())[1] == []
    await listed()
    now[0] = 111
    nested(shell_completed(at=110), *shell_launch("next", "call2", at=112))
    await post("SubagentStart", agent_id="a1", agent_type="general-purpose")
    await listed()
    agent, next_job = session.to_json()["work"]
    assert agent["displayLabel"] == "Watch release"
    assert next_job["id"] == "next" and next_job["ownerLabel"] == "Watch release"
    assert "displayLabel" not in next_job
    runs = session.to_json()["jobs"]
    assert [run["id"] for run in runs] == ["a1", "job1", "a1", "next"]
    assert all(r["owner"] == {"id": "a1", "startedAt": 106} for r in runs[1:])
    assert runs[1]["changes"] == [{"state": "done", "at": 110}]
