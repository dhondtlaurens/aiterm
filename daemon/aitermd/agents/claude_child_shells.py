"""Background commands delegated to a direct Claude child. The child's own Stop ends its
turn, not its commands. This reader lives on the same worker as the parent's shell reader."""
from __future__ import annotations

from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import TYPE_CHECKING

from ..job_runs import MAX_ENDED
from ..jsonl import JsonlCursor
from ..models import JobRun, JobState

if TYPE_CHECKING:
    from .claude import SubagentTranscripts, _Transcript

# The shell notice is written just before the hook for the turn it wakes.
WAKE_SLACK = 5.0
# Keep checkpoints for parked children, but never poll their files until a new start.
MAX_PARKED = 64
Owner = tuple[str, float]
Wake = tuple[str, float, Owner, str]


@dataclass(frozen=True)
class ChildSources:
    identity: object
    conversation: str
    runs: tuple[JobRun, ...]
    paths: dict[str, str]
    originals: frozenset[tuple[str, float | None]] | None = None


@dataclass(frozen=True)
class ChildReading:
    shells: tuple[JobRun, ...] = ()
    wakes: tuple[Wake, ...] = ()


@dataclass
class _Child:
    path: str
    first: float
    latest: float
    label: str
    records: _Transcript
    parked: bool = False
    # Stable once matched. Use the root run even across several consecutive wakes.
    owners: dict[float, float] = field(default_factory=dict)
    launches: dict[str, float] = field(default_factory=dict)
    matched: dict[str, float] = field(default_factory=dict)

    def assignment(self, start: float) -> str:
        return self.label if start == self.first else "Subagent"

    def advance(self, files: SubagentTranscripts, budget: int, now: float) -> None:
        from .claude import READ_BYTES
        if self.parked:
            return
        # A previous tick reaching EOF says nothing about a stopped child's final batch.
        records = self.records
        records.caught_up = False
        if budget <= 0:
            return
        found = files.locate(self.path)
        if found is None:
            return
        path, stat = found
        if records.cursor.rewritten(stat.st_ino, stat.st_size):
            # Keep completed ids, including those ended only in the parent's file.
            records.cursor = JsonlCursor(stat.st_ino)
            records.calls.clear()
        cursor = records.cursor
        try:
            lines = cursor.read_lines(Path(path), min(stat.st_size, cursor.offset + budget))
        except OSError:
            return
        for line in lines:
            records.consume(line, now)
        if len(cursor.partial) > READ_BYTES:
            cursor.partial = b""
        records.caught_up = cursor.offset == stat.st_size and not cursor.partial

    def attribute(self, agent: str, runs: list[JobRun], terminals: dict[str, tuple[JobState, float]]) -> list[JobRun]:
        """Resolve by launch time, so a delayed result still belongs to the turn that requested it."""
        for task in list(self.records.tasks.values()):
            key = task.job.task_id
            if key and (end := terminals.get(key)) and end[1] >= task.started_at:
                self.records.finish(key, *end)
        result = []
        known = {s.id: s for s in self.records.runs.all() if s.kind == "shell"}
        self.launches = {key: at for key, at in self.launches.items() if key in known}
        self.matched = {key: at for key, at in self.matched.items() if key in known}
        for shell in known.values():
            if shell.id not in self.launches:
                if not self.records.caught_up and shell.live:
                    continue
                self.launches[shell.id] = next((r.started_at for r in reversed(runs) if r.started_at <= shell.started_at), self.first)
            start = self.launches[shell.id]
            root = self.owners.get(start, start)
            result.append(replace(shell, owner=(agent, root), owner_label=self.assignment(root)))
            if shell.live:
                continue
            ended = shell.changes[-1][1]
            # Require delivery to this child. A parent-only completion ends the command but
            # cannot name an unrelated reuse of the same agent id.
            delivered = self.records.notices.get(shell.id)
            if delivered is None or shell.state == "stopped":
                continue
            # A different message or a sibling command may have woken the agent
            # in between. Match this notice once to the nearest eligible start.
            wake = self.matched.get(shell.id)
            if wake is None:
                candidates = (r.started_at for r in runs if r.started_at > start
                              and (r.live or r.changes[-1][1] >= delivered)
                              and abs(r.started_at - delivered) <= WAKE_SLACK and ended <= r.started_at + WAKE_SLACK)
                wake = min(candidates, key=lambda at: abs(at - delivered), default=None)
                if wake is None:
                    continue
                self.matched[shell.id] = wake
            self.owners[wake] = root
        keep = set(self.launches.values()) | {r.started_at for r in runs}
        self.owners = {start: root for start, root in self.owners.items() if start in keep}
        return result


class ChildShells:
    def __init__(self, identity: object) -> None:
        from .claude import SubagentTranscripts
        self.identity = identity
        self.files = SubagentTranscripts()
        self.children: dict[str, _Child] = {}

    def read(self, source: ChildSources, parent: _Transcript | None, budget: int, now: float) -> ChildReading:
        from .claude import _Transcript
        by_agent: dict[str, list[JobRun]] = {}
        for run in source.runs:
            if run.kind == "subagent" and run.id in source.paths:
                by_agent.setdefault(run.id, []).append(run)
        for agent, runs in by_agent.items():
            first, last = runs[0], runs[-1]
            child = self.children.get(agent)
            path = source.paths[agent]
            if child is None:
                records = _Transcript(path, first.started_at, JsonlCursor(0), child=(source.conversation, agent))
                child = self.children[agent] = _Child(path, first.started_at, last.started_at, first.label or first.text, records)
            if last.started_at != child.latest:
                child.path, child.latest, child.parked = path, last.started_at, False
            original = source.originals is None or (agent, child.first) in source.originals
            if original and parent and (label := parent.child_labels.get(agent)):
                child.label = label
        shells: list[JobRun] = []
        wakes: list[Wake] = []
        share = budget // max(1, sum(not child.parked for child in self.children.values()))
        for agent, child in list(self.children.items()):
            runs = by_agent.get(agent, [])
            child.advance(self.files, share, now)
            shells.extend(child.attribute(agent, runs, parent.terminals if parent else {}))
            for run in runs:
                if (root := child.owners.get(run.started_at)) is not None:
                    wakes.append((agent, run.started_at, (agent, root), child.assignment(root)))
            if not (runs and runs[-1].live) and child.records.caught_up and not child.records.tasks:
                child.parked = True
            if not runs and not child.records.tasks and not child.parked:
                del self.children[agent]
        parked = [agent for agent, child in self.children.items() if child.parked]
        for agent in parked[:-MAX_PARKED]:
            del self.children[agent]
        recent = sorted((s for s in shells if not s.live), key=lambda s: s.changes[-1][1])[-MAX_ENDED:]
        return ChildReading(tuple([s for s in shells if s.live] + recent), tuple(wakes))
