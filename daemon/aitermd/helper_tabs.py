"""Background helper tabs a task's own process opens without management authority.

A workflow running in one of a task's tabs (the psg review script) opens each reviewer in a background
tab of that same task, so the row shows the work as background rather than as a turn, and reports the
account usage its headless reviewers print, which no status line carries. The socket is otherwise the
app's alone (H03), so these are the only things such a process may do, and the request names
nothing it could aim elsewhere: the kernel says which process is asking, its parent processes say which
tab it runs in, and that tab's task is the only one it can reach. The app says where each task's
worktree is (`tasks.setWorktrees`); a tab's live directory says nothing, since a person can `cd` anywhere.
No secret exists to leak or rotate, a helper restart rebuilds nothing, and the capability ends with the
tab: a closed session's processes have no tab left to descend from.
"""
from __future__ import annotations
import asyncio
import logging
import os
from uuid import uuid4
from collections.abc import Awaitable, Callable
from typing import Any

from . import protocol
from .iterm_port import ItermPort, TerminalOwner
from .models import SessionInfo
from .offload import run_detached
from .agents.registry import REPORTED_USAGE_PARSERS
from .process_agents import Process, read_processes
from .rpc_auth import Caller
from .rpc_params import guard, param, require_iterm
from .rpc_server import RpcError
from .sessions import SessionRegistry

log = logging.getLogger(__name__)

HELPER_PREFIX = "psg-review-"
# The Operator's extra worker tabs (WorkerTab.daemonKey): a worker may open helpers like a main tab.
WORKER_PREFIX = "worker:"
# A review opens one tab per reviewer, three at most today: the cap only stops a loop.
MAX_HELPER_TABS = 8
# Parent links followed from the caller before giving up: deeper than any shell, agent and tool nesting.
MAX_ANCESTORS = 64


def is_helper(session: SessionInfo) -> bool:
    return bool(session.tab_key and session.tab_key.startswith(HELPER_PREFIX))


def _unauthorized(reason: str) -> RpcError:
    return RpcError(protocol.UNAUTHORIZED, reason)


def _only(p: Any, allowed: set[str]) -> dict[str, Any]:
    """The params as a dict holding no name but `allowed`: a caller cannot pick a window, key or
    foreground, and a misspelled name is refused rather than ignored."""
    if p is None:
        p = {}
    if not isinstance(p, dict):
        raise RpcError(protocol.BAD_PARAMS, "params must be an object")
    if extra := sorted(set(p) - allowed):
        raise RpcError(protocol.BAD_PARAMS, f"unexpected parameters: {', '.join(extra)}")
    return p


class HelperTabs:
    def __init__(self, iterm: ItermPort, registry: SessionRegistry, tick: Callable[[], Awaitable[None]],
                 create_tab: Callable[[str, str, str, str, str], Awaitable[dict[str, Any]]],
                 processes: Callable[[], list[Process]] = read_processes,
                 report_usage: Callable[[str, dict[str, Any]], Awaitable[None]] | None = None):
        self.iterm, self.registry, self.tick = iterm, registry, tick
        # HookRouter.report_usage: (vendor, reading), stored as a reading of that vendor's account.
        self._report_usage = report_usage
        # WindowManager.create_helper_tab: (window, task, cwd, key, command) -> its reply.
        self._create_tab = create_tab
        self.processes = processes
        # taskId -> its worktree, as the app last sent them; None until the app has sent any.
        self.worktrees: dict[str, str] | None = None
        # Counting a task's helpers and opening one more are one step, so two requests cannot both pass the cap.
        self._opening = asyncio.Lock()

    async def set_worktrees(self, p: Any) -> dict[str, Any]:
        """tasks.setWorktrees, the app's: every task with a checkout and its worktree, replacing the last."""
        given = param(_only(p, {"worktrees"}), "worktrees", dict)
        worktrees: dict[str, str] = {}
        for task_id, path in given.items():
            if not isinstance(path, str) or not os.path.isabs(path):
                raise RpcError(protocol.BAD_PARAMS, f"the worktree of task {task_id} must be an absolute path")
            worktrees[task_id] = path
        self.worktrees = worktrees
        return {}

    async def open_tab(self, p: Any, caller: Caller) -> dict[str, Any]:
        """helper.openTab: a background tab in the caller's own task window, running `command` then exiting."""
        p = _only(p, {"command", "cwd"})
        command = param(p, "command", str)
        if not command.strip():
            raise RpcError(protocol.BAD_PARAMS, "command must not be empty")
        cwd = p.get("cwd")
        if cwd is not None and (not isinstance(cwd, str) or not os.path.isabs(cwd)):
            raise RpcError(protocol.BAD_PARAMS, "cwd must be an absolute path")
        require_iterm(self.iterm)
        await guard(self.tick())
        owner, task, worktree = await self._owner(caller)
        directory = worktree if cwd is None else cwd
        if not _inside(directory, worktree):
            raise _unauthorized("cwd is outside the task's worktree")
        async with self._opening:
            open_now = [s for s in self.registry.for_task(task) if is_helper(s)]
            if len(open_now) >= MAX_HELPER_TABS:
                raise RpcError(protocol.BAD_PARAMS, f"this task already has {MAX_HELPER_TABS} helper tabs open")
            key = HELPER_PREFIX + str(uuid4())
            # `; exit` closes the tab when its command ends, so a helper never stays behind as a free shell.
            reply = await self._create_tab(owner.window_id, task, os.path.realpath(directory), key, f"{command}; exit")
        session_id = reply["sessionId"]
        if (failure := reply.get("tagError") or reply.get("commandError")) is not None:
            # The tab opened, but unmarked as this task's helper (nothing was typed), or its command may not
            # have reached it. It is never typed again: the text may have arrived. The tab is closed when it
            # carries the task's tag (the close is refused otherwise), and the caller runs the work itself.
            try:
                await self.iterm.close_session(session_id, TerminalOwner(task_id=task))
            except Exception:  # left for the person; the answer is the same
                log.exception("closing helper tab %s after it could not be set up", session_id)
            raise RpcError(protocol.ITERM_UNAVAILABLE, f"the helper tab could not be set up: {failure}")
        return {"sessionId": session_id, "tabKey": key}

    async def tab_exists(self, p: Any, caller: Caller) -> dict[str, Any]:
        """helper.tabExists: whether a helper tab of the caller's own task is still open. Any other id is
        answered false, so the answer says nothing about other tasks' tabs."""
        session_id = param(_only(p, {"sessionId"}), "sessionId", str)
        try:
            await self.tick()
        except Exception:  # answered from the last known registry
            log.exception("tick failed")
        _, task, _ = await self._owner(caller)
        session = self.registry.get(session_id)
        return {"exists": bool(session and session.task_id == task and is_helper(session))}

    async def report_usage(self, p: Any, caller: Caller) -> dict[str, Any]:
        """helper.reportUsage: a headless reviewer's account usage, in the vendor CLI's own JSON. Usage is the
        account's, not the task's: the caller's task only says who may write it. The review script runs in a
        helper tab, so one may report. No tick: the registry's last view places a review that has been running."""
        p = _only(p, {"vendor", "reading"})
        vendor = param(p, "vendor", str)
        if vendor not in REPORTED_USAGE_PARSERS:
            raise RpcError(protocol.BAD_PARAMS, f"no usage is reported for {vendor}")
        reading = param(p, "reading", dict)
        await self._owner(caller, from_helper_tab=True)
        if self._report_usage is not None:
            await self._report_usage(vendor, reading)
        return {}

    async def _owner(self, caller: Caller, *, from_helper_tab: bool = False) -> tuple[SessionInfo, str, str]:
        """The task tab the caller runs in, its task and that task's worktree, or `unauthorized`. A tab is
        known by its job and by the runner iTerm2 named: for a piped review, `resolve_agents` makes the
        reviewer CLI the job, and the script that asks is that CLI's parent."""
        if caller.uid != os.geteuid():
            raise _unauthorized("the caller runs as another user")
        if self.worktrees is None:
            raise _unauthorized("AiTerm has not named its tasks' worktrees yet")
        try:
            processes = await run_detached(self.processes)
        except Exception as exc:
            raise _unauthorized("the caller's processes could not be read") from exc
        parents = {process.pid: process.parent for process in processes}
        by_job = {pid: s for s in self.registry.all() for pid in (s.iterm_job_pid, s.job_pid) if pid}
        pid, hops = caller.pid, 0
        while pid > 1 and hops < MAX_ANCESTORS:
            # The nearest tab decides: a helper's own reviewer asking is refused, not passed up to its task.
            if (session := by_job.get(pid)) is not None:
                return self._allowed(session, from_helper_tab)
            pid, hops = parents.get(pid, 0), hops + 1
        raise _unauthorized("the caller does not run in an AiTerm task tab")

    def _allowed(self, session: SessionInfo, from_helper_tab: bool) -> tuple[SessionInfo, str, str]:
        assert self.worktrees is not None
        key = session.tab_key
        if key is not None and not key.startswith(WORKER_PREFIX) and not from_helper_tab:
            raise _unauthorized("a helper tab cannot open helper tabs")
        if session.project_id or session.terminal_id:
            raise _unauthorized("a terminal is not a task")
        task = session.task_id
        worktree = self.worktrees.get(task) if task else None
        if task is None or worktree is None:
            raise _unauthorized("the caller's tab is not a task with a checkout")
        return session, task, worktree


def _inside(path: str, root: str) -> bool:
    """Whether `path` is `root` or below it once both are resolved: neither a symlink nor `..` leaves it."""
    resolved, base = os.path.realpath(path), os.path.realpath(root)
    try:
        return os.path.commonpath([resolved, base]) == base
    except ValueError:
        return False
