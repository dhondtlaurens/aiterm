"""The background jobs of one conversation as runs, for the app's task history: each with its start, what it did since
and how it ended. `work` says what stands now and forgets a job once a new turn starts; a run stays until it has ended
and enough others have since. Only a record that says a job ended ends its run: a job no longer listed has not."""
from __future__ import annotations

from dataclasses import replace

from .models import JobKind, JobRun, JobState

# Ended runs kept, the latest: the app has taken them up long before, unless it was closed.
MAX_ENDED = 32


class JobRuns:
    """Runs in the order they started. An id names its latest run: agents reuse ids, and a resumed subagent keeps its own."""

    def __init__(self) -> None:
        self._latest: dict[str, JobRun] = {}
        self._past: list[JobRun] = []

    def copy(self) -> JobRuns:
        other = JobRuns()
        other._latest, other._past = dict(self._latest), list(self._past)
        return other

    def start(self, job: str, kind: JobKind, text: str, at: float, label: str | None = None) -> None:
        """A job started at `at`. One whose run is still live is the same run."""
        if (known := self._latest.get(job)) is not None:
            if known.live:
                return
            self._past.append(self._latest.pop(job))
        self._latest[job] = JobRun(job, kind, text, at, label=label)

    def change(self, job: str, state: JobState, at: float) -> None:
        """The job's run is in `state` since `at`. An ended run, or a state it is in already, changes nothing."""
        run = self._latest.get(job)
        if run is None or not run.live or run.state == state:
            return
        self._latest[job] = replace(run, changes=(*run.changes, (state, at)))
        if not self._latest[job].live:
            self._trim()

    def rename(self, job: str, text: str, label: str | None) -> None:
        if (run := self._latest.get(job)) is not None:
            self._latest[job] = replace(run, text=text, label=label)

    def attribute(self, job: str, started: float, owner: tuple[str, float], label: str) -> None:
        """A child resumed to answer its own shell. A delayed read may describe a previous run."""
        run = self._latest.get(job)
        if run and run.started_at == started:
            self._latest[job] = replace(run, owner=owner, label=label)
        else:
            for index, past in enumerate(self._past):
                if past.id == job and past.started_at == started:
                    self._past[index] = replace(past, owner=owner, label=label)
                    break

    def all(self) -> tuple[JobRun, ...]:
        return tuple(sorted((*self._past, *self._latest.values()), key=lambda run: run.started_at))

    def _trim(self) -> None:
        ended = [run for run in (*self._past, *self._latest.values()) if not run.live]
        for run in sorted(ended, key=lambda run: run.changes[-1][1])[:-MAX_ENDED]:
            if self._latest.get(run.id) == run:
                del self._latest[run.id]
            else:
                self._past.remove(run)
