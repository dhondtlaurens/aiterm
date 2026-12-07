# daemon/aitermd/program_status.py
"""The program status shadow (docs/status-model.md, "The program status shadow"). Each agent CLI reports its own turn
over OSC 7501, which iTerm2 keeps as the session's `status` variable, read with the other variables of every tick. Here it
is compared with the state AiTerm derives, and where the two disagree the disagreement is recorded, never acted on: the
record is what decides which of AiTerm's own sources the terminal's word can later replace."""
from __future__ import annotations

import asyncio
import datetime
import functools
import json
import logging
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal

from .models import RawSession, SessionInfo, State
from .offload import run_detached

log = logging.getLogger("aitermd.status.shadow")

# The file in the support folder the daemon records into (`__main__`).
SHADOW_FILE = "program-status-shadow.jsonl"
# The file's cap: past it, its oldest half goes.
CAP_BYTES = 1_000_000
# How many ticks in a row the two must disagree before it is recorded: one is the lag between the terminal and a hook.
APART_TICKS = 2

Class = Literal["busy", "waiting", "rest"]
# What iTerm2 shows for each OSC 7501 state (`working`, `waiting` for `blocked`, `done`, `idle`), and OSC 21337's display
# text for the same ("Waiting"): any case.
_TERMINAL: dict[str, Class] = {"working": "busy", "waiting": "waiting", "done": "rest", "idle": "rest"}
# The engine's states, classed alike. Done and idle are one class: AiTerm turns a `done` the person has seen into idle
# (`sessions.markSeen`), which the terminal cannot know, and it keeps saying `done`.
_ENGINE: dict[State, Class] = {"working": "busy", "needsInput": "waiting", "done": "rest", "idle": "rest"}


def program_status_class(value: str | None) -> Class | None:
    """The class of a `status` value, or None for no value and one this does not know."""
    return _TERMINAL.get((value or "").strip().casefold())


def _time(at: float) -> str:
    return datetime.datetime.fromtimestamp(at, datetime.UTC).isoformat(timespec="seconds")


class ShadowFile:
    """The shadow's records, one JSON line each, appended to `path` (None: logged only) by one writer task off the
    loop, in the order put, and each also logged at INFO. The task starts with the first record, so a service that was
    never started still writes; `close` writes what is queued and ends it."""

    def __init__(self, path: Path | None, cap: int = CAP_BYTES):
        self.path, self.cap = path, cap
        self._queue: asyncio.Queue[str] = asyncio.Queue()
        self._task: asyncio.Task[None] | None = None

    def put(self, record: dict[str, Any]) -> None:
        line = json.dumps(record, sort_keys=True)
        log.info("%s", line)
        if self.path is None:
            return
        self._queue.put_nowait(line)
        if self._task is None or self._task.done():
            self._task = asyncio.get_running_loop().create_task(self._run())

    async def flush(self) -> None:
        """Waits until every record put so far is written."""
        if self._task is not None and not self._task.done():
            await self._queue.join()

    async def close(self) -> None:
        await self.flush()
        if (task := self._task) is not None:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
            self._task = None

    async def _run(self) -> None:
        path = self.path
        assert path is not None
        while True:
            lines = [await self._queue.get()]
            while not self._queue.empty():
                lines.append(self._queue.get_nowait())
            try:
                await run_detached(functools.partial(_append, path, lines, self.cap))
            except Exception:  # a record lost must not stop the next
                log.exception("writing the program status shadow failed")
            finally:
                for _ in lines:
                    self._queue.task_done()


def _append(path: Path, lines: list[str], cap: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as file:
        file.writelines(line + "\n" for line in lines)
    if path.stat().st_size > cap:
        kept = path.read_text(encoding="utf-8").splitlines(keepends=True)
        newer = path.with_name(path.name + ".new")
        newer.write_text("".join(kept[len(kept) // 2:]), encoding="utf-8")
        newer.replace(path)


@dataclass(slots=True)
class _Tab:
    """One agent tab's comparison: the process it is about, and the current disagreement."""
    agent: str
    job_pid: int | None
    apart: int = 0
    since: float | None = None
    recorded: bool = False


class ProgramStatusShadow:
    """Compares, on each tick, iTerm2's `status` for each agent tab with the state the engine settled, and records a
    disagreement once per episode: when it has held APART_TICKS ticks, and again only after the two agreed in between or
    the terminal said nothing comparable.
    A tab's episode starts over with a new process in it (the job pid the snapshot diff compares) or another agent, and
    is forgotten with the tab. A value it does not know is recorded once, and never compared."""

    def __init__(self, clock: Callable[[], float], writer: ShadowFile):
        self._clock, self.writer = clock, writer
        self._tabs: dict[str, _Tab] = {}
        self._unknown: set[str] = set()

    def tabs(self) -> set[str]:
        return set(self._tabs)

    def forget(self, session_id: str) -> None:
        self._tabs.pop(session_id, None)

    async def flush(self) -> None:
        await self.writer.flush()

    def observe(self, raw: list[RawSession], sessions: list[SessionInfo], hook_at: Callable[[str], float | None]) -> None:
        """One tick: `raw` is the snapshot (the terminal's status), `sessions` the registry's view of it after the
        engine settled the tick; `hook_at` the moment of a session's last hook."""
        status = {r.session_id: r.program_status for r in raw}
        now = self._clock()
        for s in sessions:
            sid = s.session_id
            if s.agent == "shell":
                self.forget(sid)
                continue
            tab = self._tabs.get(sid)
            if tab is None or (tab.agent, tab.job_pid) != (s.agent, s.job_pid):
                tab = self._tabs[sid] = _Tab(s.agent, s.job_pid)
            value = status.get(sid)
            terminal = program_status_class(value)
            if terminal is None:
                # Nothing to compare (iTerm2 clears `status` at the next prompt): the episode ends with it, and the next
                # disagreement is a new one.
                tab.apart, tab.since, tab.recorded = 0, None, False
                if value and value not in self._unknown:
                    self._unknown.add(value)
                    self.writer.put({"session": sid, "agent": s.agent, "version": s.cli_version, "status": value, "unknown": True,
                                     "at": _time(now)})
                continue
            if terminal == _ENGINE[s.state]:
                tab.apart, tab.since, tab.recorded = 0, None, False
                continue
            tab.apart += 1
            tab.since = now if tab.since is None else tab.since
            if tab.apart >= APART_TICKS and not tab.recorded:
                tab.recorded = True
                last = hook_at(sid)
                self.writer.put({"session": sid, "agent": s.agent, "version": s.cli_version, "status": value, "engine": s.state,
                                 "since": _time(tab.since), "at": _time(now),
                                 "sinceHook": None if last is None else round(now - last, 1)})
        for sid in self._tabs.keys() - {s.session_id for s in sessions}:
            self.forget(sid)
