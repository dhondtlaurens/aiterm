# daemon/tests/integration/test_live_iterm.py
"""Runs only with AITERMD_LIVE=1 and a running iTerm2. Opens and closes one window."""
import asyncio
import os
import pytest
from aitermd.iterm_bridge import ItermBridge
from aitermd.models import Frame
from aitermd.iterm_port import TerminalOwner

pytestmark = pytest.mark.skipif(os.environ.get("AITERMD_LIVE") != "1", reason="needs live iTerm2")


async def _wait_until(predicate, timeout=5.0, interval=0.2):
    """Polls `predicate` (an async callable) until it returns a truthy value,
    returning that value. Raises AssertionError if it never does within `timeout`."""
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while True:
        result = await predicate()
        if result:
            return result
        if loop.time() >= deadline:
            raise AssertionError(f"condition not met within {timeout}s")
        await asyncio.sleep(interval)


async def test_window_roundtrip(tmp_path):
    bridge = ItermBridge()
    version = await bridge.connect()
    assert version
    opened = []
    bridge.on_new_session(lambda sid: _append(opened, sid))
    wid, first_sid = await bridge.create_window(str(tmp_path), "live-test", {"aiterm_task": "live"}, Frame(324, 36, 1104, 852))
    try:
        assert first_sid

        async def _first_session_ready():
            snap = [s for s in await bridge.snapshot() if s.window_id == wid]
            if snap and snap[0].cwd == str(tmp_path) and snap[0].user_vars == {"aiterm_task": "live"}:
                return snap
            return None

        snap = await _wait_until(_first_session_ready)
        assert snap and snap[0].cwd == str(tmp_path) and snap[0].user_vars == {"aiterm_task": "live"}
        sid = await bridge.create_tab(wid, {"aiterm_task": "live"})

        async def _second_session_ready():
            snap = [s for s in await bridge.snapshot() if s.window_id == wid]
            if len(snap) == 2 and snap[1].cwd == str(tmp_path) and sid in opened:
                return snap
            return None

        snap = await _wait_until(_second_session_ready)
        assert len(snap) == 2 and snap[1].cwd == str(tmp_path) and sid in opened
    finally:
        await bridge.close_windows([wid], TerminalOwner(task_id="live"))


async def _append(lst, sid):
    lst.append(sid)


async def test_a_process_started_in_a_tab_descends_from_its_job(tmp_path):
    """What helper.openTab relies on: a process run in a real tab, also as a background child of the
    foreground job (as Claude Code's shell tool runs a script), reaches that tab through its parents."""
    from aitermd.helper_tabs import HelperTabs
    from aitermd.rpc_auth import Caller
    from aitermd.sessions import SessionRegistry

    bridge = ItermBridge()
    assert await bridge.connect()
    wid, sid = await bridge.create_window(str(tmp_path), "live-helper", {"aiterm_task": "live"}, Frame(324, 36, 1104, 852))
    pid_file = tmp_path / "pid"
    try:
        script = f"import os, time; open({str(pid_file)!r}, 'w').write(str(os.getpid())); time.sleep(20)"
        await bridge.send_text(sid, f" sh -c \"python3 -c \\\"{script}\\\" & wait\"\n")

        async def _written():
            return pid_file.exists() and pid_file.read_text().strip().isdecimal()

        await _wait_until(_written, timeout=10)
        registry = SessionRegistry()

        async def _job_known():
            registry.apply_snapshot(await bridge.snapshot())
            session = registry.get(sid)
            # The foreground job is `sh` once the script has written its pid.
            return session is not None and bool(session.job_pid)

        await _wait_until(_job_known, timeout=10)

        async def _no_tick() -> None:
            return None

        async def _no_tab(*_args):
            raise AssertionError("not opened in this test")

        helpers = HelperTabs(bridge, registry, _no_tick, _no_tab)
        helpers.worktrees = {"live": str(tmp_path)}
        owner, _, worktree = await helpers._owner(Caller(int(pid_file.read_text()), os.geteuid()))
        assert owner.session_id == sid and worktree == str(tmp_path)
    finally:
        await bridge.close_windows([wid], TerminalOwner(task_id="live"))
