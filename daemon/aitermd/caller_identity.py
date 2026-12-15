"""Shared kernel peer-PID + ancestor-walk caller identity for task-scoped endpoints.

Used by both `HelperTabs` (RPC helper methods) and `WorkerMcpRoute` (`/worker` MCP reporting):
the kernel identifies the peer process (`Caller`), and walking parent processes up to the nearest
iTerm2 tab job identifies which task tab the request came from without trusting any caller-supplied
task or tab ID.
"""
from __future__ import annotations

import os
from collections.abc import Callable

from .models import SessionInfo
from .offload import run_detached
from .process_agents import Process, read_processes
from .rpc_auth import Caller
from .sessions import SessionRegistry

HELPER_PREFIX = "psg-review-"
# The Operator's extra worker tabs (WorkerTab.daemonKey): a worker tab may act like a task's main tab.
WORKER_PREFIX = "worker:"
# Parent links followed from the caller before giving up: deeper than any shell, agent and tool nesting.
MAX_ANCESTORS = 64


class CallerIdentityError(Exception):
    """The peer process could not be matched to an authorized AiTerm task tab."""


def is_helper(session: SessionInfo) -> bool:
    return bool(session.tab_key and session.tab_key.startswith(HELPER_PREFIX))


async def resolve_tab_caller(
    caller: Caller,
    registry: SessionRegistry,
    processes: Callable[[], list[Process]] = read_processes,
    *,
    from_helper_tab: bool = False,
) -> tuple[SessionInfo, str]:
    """`locate_tab_caller` without the caller's shell."""
    session, task, _ = await locate_tab_caller(caller, registry, processes, from_helper_tab=from_helper_tab)
    return session, task


async def locate_tab_caller(
    caller: Caller,
    registry: SessionRegistry,
    processes: Callable[[], list[Process]] = read_processes,
    *,
    from_helper_tab: bool = False,
) -> tuple[SessionInfo, str, int | None]:
    """Return `(session, task_id, shell)` for the nearest AiTerm task tab enclosing `caller`, or raise
    `CallerIdentityError`.

    A tab is known by both `iterm_job_pid` and `job_pid`: when a foreground CLI runs under a shell
    or wrapper, walking parents from `caller.pid` hits the nearest registered tab first, so a helper
    tab's own process is refused rather than climbing past its tab to the parent task. `shell` is the caller's
    ancestor just below the tab's job, the shell its agent runs it in; None when the caller is that job.
    """
    if caller.uid != os.geteuid():
        raise CallerIdentityError("the caller runs as another user")
    if caller.pid <= 1:
        raise CallerIdentityError("the caller does not run in an AiTerm task tab")
    try:
        proc_list = await run_detached(processes)
    except Exception as exc:
        raise CallerIdentityError("the caller's processes could not be read") from exc
    parents = {process.pid: process.parent for process in proc_list}
    by_job = {pid: session for session in registry.all() for pid in (session.iterm_job_pid, session.job_pid) if pid}
    pid, hops, below = caller.pid, 0, None
    while pid > 1 and hops < MAX_ANCESTORS:
        # The nearest tab decides: a helper's own process is refused, not passed up to its task.
        if (session := by_job.get(pid)) is not None:
            key = session.tab_key
            if key is not None and not key.startswith(WORKER_PREFIX) and not from_helper_tab:
                raise CallerIdentityError("a helper tab is not authorized")
            if session.project_id or session.terminal_id:
                raise CallerIdentityError("a terminal is not a task")
            if not session.task_id:
                raise CallerIdentityError("the caller's tab is not a task")
            return session, session.task_id, below
        pid, hops, below = parents.get(pid, 0), hops + 1, pid
    raise CallerIdentityError("the caller does not run in an AiTerm task tab")
