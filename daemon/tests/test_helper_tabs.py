"""A task's own process opens background helper tabs of that task, and nothing else, without management."""
import asyncio
import json
import os
import sys

import pytest

from aitermd.helper_tabs import HELPER_PREFIX, MAX_HELPER_TABS
from aitermd.models import TAB_TAG, TASK_TAG, Frame
from aitermd.process_agents import Process
from aitermd.rpc_auth import AUTHENTICATE, DIAGNOSTICS, HELPERS, Caller
from aitermd.rpc_server import RpcError
from tests.conftest import app_connection, call

FRAME = Frame(0, 0, 10, 10)
ME = os.geteuid()
# The caller's chain: a script (7001) run by a shell tool (7000) under the tab's agent, whose job pid
# the fake iTerm2 assigned.
SCRIPT, TOOL = 7001, 7000


def chain(*links: tuple[int, int]):
    """A process table of (pid, parent) links."""
    return lambda: [Process(pid, parent, pid, "node") for pid, parent in links]


async def task_window(svc, task="t1", cwd="/repo/.worktrees/t1"):
    window, sid = await svc.iterm.create_window(cwd, task, {TASK_TAG: task}, FRAME)
    await svc.tick()
    return window, sid


def job(svc, sid) -> int:
    return svc.iterm.sessions[sid].job_pid


@pytest.fixture
def worktree(tmp_path):
    path = tmp_path / "wt"
    (path / "sub").mkdir(parents=True)
    return str(path)


async def ready(svc, worktree, task="t1"):
    """A task window whose main tab's agent runs the caller's chain, and the app's worktree map."""
    window, sid = await task_window(svc, task, worktree)
    svc.helpers.processes = chain((SCRIPT, TOOL), (TOOL, job(svc, sid)), (job(svc, sid), 1))
    await svc.helpers.set_worktrees({"worktrees": {task: worktree}})
    return window, sid


async def refused(coro) -> str:
    with pytest.raises(RpcError) as caught:
        await coro
    return caught.value.code


def test_the_allowlist_is_exactly_the_two_helper_methods():
    assert HELPERS == {"helper.openTab", "helper.tabExists"}
    assert not HELPERS & DIAGNOSTICS


async def test_a_task_process_opens_a_background_helper_tab_in_its_own_task(make_service, worktree):
    svc = make_service()
    window, main = await ready(svc, worktree)

    reply = await svc.helpers.open_tab({"command": "node review.mjs --here", "cwd": worktree + "/sub"}, Caller(SCRIPT, ME))

    sid, key = reply["sessionId"], reply["tabKey"]
    assert key.startswith(HELPER_PREFIX) and len(key) == len(HELPER_PREFIX) + 36
    tab = svc.iterm.sessions[sid]
    assert tab.window_id == window and tab.user_vars == {TASK_TAG: "t1", TAB_TAG: key}
    assert tab.cwd == os.path.realpath(worktree + "/sub")
    assert svc.iterm.windows[window]["current"] == main  # opened behind, not selected
    assert (sid, " node review.mjs --here; exit\n") in svc.iterm.sent
    assert await svc.helpers.tab_exists({"sessionId": sid}, Caller(SCRIPT, ME)) == {"exists": True}

    await svc.iterm.user_closes_session(sid)
    assert await svc.helpers.tab_exists({"sessionId": sid}, Caller(SCRIPT, ME)) == {"exists": False}


async def test_the_cwd_defaults_to_the_mapped_worktree(make_service, worktree):
    svc = make_service()
    await ready(svc, worktree)
    reply = await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))
    assert svc.iterm.sessions[reply["sessionId"]].cwd == os.path.realpath(worktree)


async def test_an_operator_worker_tab_may_open_helpers(make_service, worktree):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    worker = await svc.iterm.create_tab(window, {TASK_TAG: "t1", TAB_TAG: "worker:review"})
    await svc.tick()
    svc.helpers.processes = chain((SCRIPT, job(svc, worker)))
    reply = await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))
    assert svc.iterm.sessions[reply["sessionId"]].window_id == window


@pytest.mark.parametrize("dragged_first", [False, True])
async def test_a_helper_belongs_to_the_callers_task_in_a_window_another_task_shares(make_service, worktree, dragged_first):
    """A task's tab dragged into another task's window: the window is known by one of the two, the
    helper by its caller's task, whichever that is."""
    svc = make_service()
    window, own = await ready(svc, worktree)
    other = await svc.iterm.create_tab(window, {TASK_TAG: "t2"})
    if dragged_first:
        await svc.iterm.user_closes_session(own)
        own = await svc.iterm.create_tab(window, {TASK_TAG: "t1"})
    await svc.tick()
    assert {svc.registry.get(own).task_id, svc.registry.get(other).task_id} == {"t1", "t2"}
    svc.helpers.processes = chain((SCRIPT, TOOL), (TOOL, job(svc, own)))

    reply = await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))

    tab = svc.iterm.sessions[reply["sessionId"]]
    assert tab.window_id == window and tab.user_vars == {TASK_TAG: "t1", TAB_TAG: reply["tabKey"]}
    assert await svc.helpers.tab_exists({"sessionId": reply["sessionId"]}, Caller(SCRIPT, ME)) == {"exists": True}


async def test_a_helper_is_never_counted_from_or_reported_for_a_worker_tab(make_service, worktree):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    worker = await svc.iterm.create_tab(window, {TASK_TAG: "t1", TAB_TAG: "worker:review"})
    await svc.tick()
    assert await svc.helpers.tab_exists({"sessionId": worker}, Caller(SCRIPT, ME)) == {"exists": False}


@pytest.mark.parametrize("case", ["unrelated", "other user", "closed session", "no map yet", "unmapped task"])
async def test_callers_outside_a_mapped_task_tab_are_unauthorized(make_service, worktree, case):
    svc = make_service()
    window, sid = await ready(svc, worktree)
    caller = Caller(SCRIPT, ME)
    if case == "unrelated":
        svc.helpers.processes = chain((SCRIPT, 99), (99, 1))
    elif case == "other user":
        caller = Caller(SCRIPT, ME + 1)
    elif case == "closed session":
        await svc.iterm.user_closes_session(sid)  # its processes reparented to launchd
        svc.helpers.processes = chain((SCRIPT, TOOL), (TOOL, 1))
    elif case == "no map yet":
        svc.helpers.worktrees = None
    else:
        await svc.helpers.set_worktrees({"worktrees": {"another": worktree}})
    assert await refused(svc.helpers.open_tab({"command": "true"}, caller)) == "unauthorized"
    assert await refused(svc.helpers.tab_exists({"sessionId": sid}, caller)) == "unauthorized"
    assert len(svc.iterm.windows[window]["sessions"]) == (0 if case == "closed session" else 1)


async def test_a_helper_tab_project_terminal_and_the_operator_chat_cannot_open_helpers(make_service, worktree):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    helper = (await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME)))["sessionId"]
    await svc.tick()
    terminal_window, terminal = await svc.iterm.create_window(worktree, "t", {"aiterm_project": "p", "aiterm_terminal": "x"}, FRAME)
    operator_window, operator = await svc.iterm.create_window("/operator", "op", {TASK_TAG: "operator-session"}, FRAME)
    await svc.tick()
    for sid in (helper, terminal, operator):
        svc.helpers.processes = chain((SCRIPT, job(svc, sid)))
        assert await refused(svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))) == "unauthorized", sid
    assert len(svc.iterm.windows[window]["sessions"]) == 2
    assert len(svc.iterm.windows[terminal_window]["sessions"]) == 1
    assert len(svc.iterm.windows[operator_window]["sessions"]) == 1


@pytest.mark.parametrize("where", ["outside", "dotdot", "symlink"])
async def test_a_cwd_outside_the_mapped_worktree_is_unauthorized(make_service, worktree, tmp_path, where):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    elsewhere = tmp_path / "other-repo"
    elsewhere.mkdir()
    (tmp_path / "wt" / "escape").symlink_to(elsewhere)
    cwd = {"outside": str(elsewhere), "dotdot": worktree + "/../other-repo", "symlink": worktree + "/escape"}[where]
    assert await refused(svc.helpers.open_tab({"command": "true", "cwd": cwd}, Caller(SCRIPT, ME))) == "unauthorized"
    assert len(svc.iterm.windows[window]["sessions"]) == 1


async def test_the_worktree_is_the_apps_not_where_the_shell_has_gone(make_service, worktree, tmp_path):
    svc = make_service()
    window, sid = await ready(svc, worktree)
    other = tmp_path / "other-repo"
    other.mkdir()
    svc.iterm.sessions[sid].cwd = str(other)  # the person cd'd into another repository
    await svc.tick()
    assert await refused(svc.helpers.open_tab({"command": "true", "cwd": str(other)}, Caller(SCRIPT, ME))) == "unauthorized"


async def test_a_caller_in_another_task_reaches_only_its_own(make_service, worktree, tmp_path):
    svc = make_service()
    first, _ = await ready(svc, worktree)
    helper = (await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME)))["sessionId"]
    second_tree = tmp_path / "wt2"
    second_tree.mkdir()
    second, second_main = await task_window(svc, "t2", str(second_tree))
    await svc.helpers.set_worktrees({"worktrees": {"t1": worktree, "t2": str(second_tree)}})
    svc.helpers.processes = chain((SCRIPT, job(svc, second_main)))

    assert await svc.helpers.tab_exists({"sessionId": helper}, Caller(SCRIPT, ME)) == {"exists": False}
    reply = await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))
    assert svc.iterm.sessions[reply["sessionId"]].window_id == second
    assert await refused(svc.helpers.open_tab({"command": "true", "cwd": worktree}, Caller(SCRIPT, ME))) == "unauthorized"


@pytest.mark.parametrize("params", [{"command": "true", "windowId": "w1"}, {"command": "true", "tabKey": "mine"},
                                    {"command": "true", "background": False}, {"command": ""}, {},
                                    {"command": "true", "cwd": "relative"}])
async def test_a_caller_cannot_choose_window_key_or_foreground(make_service, worktree, params):
    svc = make_service()
    await ready(svc, worktree)
    assert await refused(svc.helpers.open_tab(params, Caller(SCRIPT, ME))) == "bad_params"


async def test_a_task_holds_a_bounded_number_of_helper_tabs(make_service, worktree):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    worker = await svc.iterm.create_tab(window, {TASK_TAG: "t1", TAB_TAG: "worker:review"})
    await svc.tick()
    for _ in range(MAX_HELPER_TABS):
        await svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))
    assert await refused(svc.helpers.open_tab({"command": "true"}, Caller(SCRIPT, ME))) == "bad_params"
    assert worker in svc.iterm.windows[window]["sessions"]  # not counted


async def test_a_command_that_cannot_be_typed_closes_the_tab_and_is_never_retyped(make_service, worktree):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    svc.iterm.send_error = TimeoutError("iTerm2 did not answer")
    assert await refused(svc.helpers.open_tab({"command": "review"}, Caller(SCRIPT, ME))) == "iterm_unavailable"
    assert len(svc.iterm.windows[window]["sessions"]) == 1
    assert svc.iterm.sent == []


async def test_a_failed_close_after_a_failed_command_still_answers_unavailable(make_service, worktree):
    svc = make_service()
    window, _ = await ready(svc, worktree)
    svc.iterm.send_error = TimeoutError("iTerm2 did not answer")

    async def refuse(*_args):
        raise TimeoutError("still not answering")

    svc.iterm.close_session = refuse
    assert await refused(svc.helpers.open_tab({"command": "review"}, Caller(SCRIPT, ME))) == "iterm_unavailable"
    assert len(svc.iterm.windows[window]["sessions"]) == 2  # left for the person


@pytest.mark.parametrize("landed", [{}, {TASK_TAG: "t1"}])
async def test_a_tab_whose_tags_did_not_land_runs_nothing_and_answers_unavailable(make_service, worktree, landed):
    """The bridge keeps a tab whose tagging timed out: unmarked as the task's helper, its command would run
    where `helper.tabExists` and the cap cannot see it. Nothing is typed, and the tab is closed when the
    task's tag landed (the close is refused on any other tab)."""
    svc = make_service()
    window, _ = await ready(svc, worktree)
    create = svc.iterm.create_tab

    async def tagging_times_out(window_id, tags, cwd=None, background=False):
        return await create(window_id, landed, cwd, background)

    svc.iterm.create_tab = tagging_times_out
    assert await refused(svc.helpers.open_tab({"command": "review"}, Caller(SCRIPT, ME))) == "iterm_unavailable"
    assert svc.iterm.sent == []
    assert len(svc.iterm.windows[window]["sessions"]) == (1 if landed else 2)


@pytest.mark.parametrize("worktrees", [{"t1": "relative/path"}, {"t1": ""}, {"t1": 3}])
async def test_the_worktree_map_takes_only_absolute_paths(make_service, worktrees):
    svc = make_service()
    assert await refused(svc.helpers.set_worktrees({"worktrees": worktrees})) == "bad_params"
    assert svc.helpers.worktrees is None


async def test_over_the_socket_the_kernel_names_the_caller_and_management_stays_closed(make_service, worktree):
    """End to end: this test process is the peer the kernel reports. Its parent links lead to the task tab,
    so it may open a helper; every management method, the worktree map included, is still refused."""
    svc = make_service()
    window, sid = await task_window(svc, "t1", worktree)
    svc.helpers.processes = chain((os.getpid(), job(svc, sid)))
    await svc.rpc.start()
    app_r, app_w = await app_connection(svc.rpc.path)
    assert "result" in await call(app_r, app_w, "tasks.setWorktrees", {"worktrees": {"t1": worktree}})
    child = await asyncio.create_subprocess_exec(sys.executable, "-c", """
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(5)
s.connect(sys.argv[1])
with s.makefile('rb') as replies:
    for request in json.load(sys.stdin):
        s.sendall((json.dumps(request) + '\\n').encode())
        print(replies.readline().decode().strip())
""", svc.rpc.path, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    # The child is the peer now: its parent is this process, which leads to the tab.
    svc.helpers.processes = chain((child.pid, os.getpid()), (os.getpid(), job(svc, sid)))
    management = sorted(set(svc.rpc.methods) - {AUTHENTICATE, *DIAGNOSTICS, *HELPERS})
    requests = [{"id": 0, "method": "helper.openTab", "params": {"command": "true"}}]
    requests += [{"id": i + 1, "method": m, "params": {}} for i, m in enumerate(management)]
    stdout, stderr = await asyncio.wait_for(child.communicate(json.dumps(requests).encode()), 10)
    assert child.returncode == 0, stderr
    replies = [json.loads(line) for line in stdout.splitlines()]
    opened = replies[0]["result"]
    assert svc.iterm.sessions[opened["sessionId"]].window_id == window
    assert "tasks.setWorktrees" in management
    for method, reply in zip(management, replies[1:], strict=True):
        assert reply["error"]["code"] == "unauthorized", method
    app_w.close()
