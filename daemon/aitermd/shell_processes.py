"""Which process each background shell of an agent runs as, for what no transcript says: the port a server listens on,
and whether the shell a reviewer tab was opened from still lives.

An agent runs a background command in a shell that is its direct child and names the command in its arguments. A run is
matched to that shell by its command and start, once; two that fit equally match neither. Command lines stay here: they
are compared and dropped, never sent, kept or logged."""
from __future__ import annotations

import os
import subprocess
import time
from collections.abc import Callable
from dataclasses import dataclass

from .corroboration import ReadPlan
from .models import JobRun, ParentJob, SessionInfo
from .sessions import SessionRegistry
from .status import StatusEngine

# How often the process table is read while something waits on it.
PROBE_SECONDS = 5.0
# A run's start is when the agent recorded it, a moment after its shell began; `ps` gives whole seconds.
START_SLACK = 5.0
# Both commands answer at once on an idle machine; on a busy one a read that gives up is tried again.
READ_TIMEOUT = 5.0


@dataclass(frozen=True, slots=True)
class ShellProcess:
    pid: int
    parent: int
    started: float
    command: str


@dataclass(frozen=True, slots=True)
class ProcessReading:
    table: dict[int, ShellProcess]
    # The process of each run matched now, by session, id and start.
    matched: dict[tuple[str, str, float], ShellProcess]
    ports: dict[tuple[str, str, float], int]


def read_table() -> list[ShellProcess]:
    """This user's processes with their start and arguments. Blocking: read off the event loop."""
    result = subprocess.run(["/bin/ps", "-xww", "-o", "pid=,ppid=,lstart=,command="], capture_output=True, text=True,
                            errors="replace", env=os.environ | {"LC_ALL": "C"}, check=True, timeout=READ_TIMEOUT)
    table = []
    for line in result.stdout.splitlines():
        fields = line.split(maxsplit=7)
        if len(fields) != 8 or not (fields[0].isdecimal() and fields[1].isdecimal()):
            continue
        try:
            started = time.mktime(time.strptime(" ".join(fields[2:7]), "%a %b %d %H:%M:%S %Y"))
        except (ValueError, OverflowError):
            continue
        table.append(ShellProcess(int(fields[0]), int(fields[1]), started, fields[7]))
    return table


def read_listening(pids: set[int]) -> dict[int, int]:
    """The lowest TCP port each of `pids` listens on. Blocking: read off the event loop."""
    # lsof exits 1 when one of the processes has no such socket, which says nothing of the others.
    result = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-p", ",".join(map(str, sorted(pids))),
                             "-Fpn"], capture_output=True, text=True, errors="replace", check=False, timeout=READ_TIMEOUT)
    ports: dict[int, int] = {}
    pid = None
    for line in result.stdout.splitlines():
        if line.startswith("p") and line[1:].isdecimal():
            pid = int(line[1:])
        elif line.startswith("n") and pid is not None and (port := line.rpartition(":")[2]).isdecimal():
            ports[pid] = min(int(port), ports.get(pid, 65536))
    return ports


def _bare(command: str) -> str:
    """A command without what quoting it for another shell changes."""
    return "".join(c for c in command if not c.isspace() and c not in "'\"\\")


def _parent(tag: str | None) -> tuple[int, float] | None:
    pid, _, started = (tag or "").partition("@")
    return (int(pid), float(started)) if pid.isdecimal() and started.isdecimal() else None


class ShellProcesses:
    def __init__(self, registry: SessionRegistry, status: StatusEngine, clock: Callable[[], float],
                 table: Callable[[], list[ShellProcess]] = read_table,
                 listening: Callable[[set[int]], dict[int, int]] = read_listening) -> None:
        self.registry, self.status, self.clock = registry, status, clock
        self.table, self.listening = table, listening
        self._read_at = float("-inf")
        # The run each matched shell is, kept after it exits: a reviewer tab can outlive the job that opened it.
        self._jobs: dict[tuple[int, float], JobRun] = {}

    def plan(self, sessions: list[SessionInfo]) -> ReadPlan[ProcessReading | None] | None:
        """The read that live shells without a known port and tabs opened from a shell wait on; None when there are
        none, or the last one was a moment ago."""
        shells = {s.session_id: (s.job_pid, [run for run in s.jobs or () if run.kind == "shell" and run.live])
                  for s in sessions if s.agent != "shell" and s.job_pid is not None}
        shells = {sid: (pid, runs) for sid, (pid, runs) in shells.items() if runs}
        parents = {s.session_id: parent for s in sessions if (parent := _parent(s.parent_tag)) is not None
                   and (s.parent_job is None or s.parent_job.live)}
        if not parents and all(run.port is not None for _, runs in shells.values() for run in runs):
            return None
        if self.clock() - self._read_at < PROBE_SECONDS:
            return None
        self._read_at = self.clock()

        def read() -> ProcessReading | None:
            try:
                table = self.table()
            except (OSError, subprocess.SubprocessError):
                return None
            below: dict[int, list[ShellProcess]] = {}
            for process in table:
                below.setdefault(process.parent, []).append(process)
            matched = {(sid, run.id, run.started_at): process for sid, (pid, runs) in shells.items()
                       for run, process in _match(runs, below.get(pid, []))}
            wanted = {key: _tree(process.pid, below) for key, process in matched.items()
                      if any(run.port is None and (run.id, run.started_at) == key[1:] for run in shells[key[0]][1])}
            try:
                listening = self.listening(set().union(*wanted.values())) if wanted else {}
            except (OSError, subprocess.SubprocessError):
                listening = {}
            ports = {key: min(found) for key, pids in wanted.items() if (found := [listening[p] for p in pids if p in listening])}
            return ProcessReading({process.pid: process for process in table}, matched, ports)

        def apply(reading: ProcessReading | None) -> list[str]:
            if reading is None:
                return []
            changed: list[str] = []
            for (sid, job, started), port in reading.ports.items():
                changed += self.status.apply_port(sid, job, started, port)
            runs = {(sid, run.id, run.started_at): run for sid, (_, live) in shells.items() for run in live}
            for key, process in reading.matched.items():
                self._jobs[process.pid, process.started] = runs[key]
            for sid, (pid, started) in parents.items():
                shell = reading.table.get(pid)
                run = self._jobs.get((pid, started))
                parent = ParentJob(run.id if run else None, run.started_at if run else None,
                                   shell is not None and shell.started == started)
                changed += [sid] if self.registry.set_parent_job(sid, parent) else []
            open_parents = set(parents.values())
            self._jobs = {key: run for key, run in self._jobs.items() if key[0] in reading.table or key in open_parents}
            return list(dict.fromkeys(changed))

        return ReadPlan("the background shells' processes read", read, None, apply)


def _match(runs: list[JobRun], children: list[ShellProcess]) -> list[tuple[JobRun, ShellProcess]]:
    """Each run with the one child that can be it: a shell naming its command that began no later than the run did,
    and, among several, the only one that began with it. A child two runs claim is neither's."""
    bare = [(child, _bare(child.command)) for child in children]
    found: list[tuple[JobRun, ShellProcess]] = []
    for run in runs:
        wanted = _bare(run.text)
        fit = [child for child, command in bare if wanted and wanted in command and child.started <= run.started_at + START_SLACK]
        if len(fit) > 1:
            fit = [child for child in fit if run.started_at - child.started <= START_SLACK]
        if len(fit) == 1:
            found.append((run, fit[0]))
    claims = [child.pid for _, child in found]
    return [(run, child) for run, child in found if claims.count(child.pid) == 1]


def _tree(pid: int, below: dict[int, list[ShellProcess]]) -> set[int]:
    seen, pending = {pid}, [pid]
    while pending:
        for child in below.get(pending.pop(), []):
            if child.pid not in seen:
                seen.add(child.pid)
                pending.append(child.pid)
    return seen
