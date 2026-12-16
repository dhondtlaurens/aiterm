from __future__ import annotations

from dataclasses import dataclass, field, fields

from .agents.harnesses import classify_agent
from .program_status import program_status_class
from .models import (PARENT_TAG, PROJECT_TAG, TAB_TAG, TASK_TAG, TERMINAL_TAG, AgentKind, BackgroundJob, JobRun,
                     ParentJob, RawSession, TurnInfo, SessionInfo, State, StoppedOn, TranscriptWork)


_PROCESS_FIELDS = tuple(f.name for f in fields(SessionInfo) if f.metadata.get("process"))


@dataclass(slots=True)
class SnapshotDiff:
    """Session ids by what a snapshot did to them. `replaced` are sessions still open whose
    foreground process id changed: another conversation, whatever the agent."""
    opened: list[str] = field(default_factory=list)
    changed: list[str] = field(default_factory=list)
    closed: list[str] = field(default_factory=list)
    replaced: list[str] = field(default_factory=list)


@dataclass(slots=True)
class _Wait:
    """A poll may straddle a hook. A terminal may keep showing the previous wait after its process exits."""
    generation: int = 0
    observed: str | None = None
    stale: bool = False

    def invalidate(self) -> None:
        self.generation += 1
        self.stale = self.observed is not None


class SessionRegistry:
    def __init__(self) -> None:
        self._sessions: dict[str, SessionInfo] = {}
        self._waits: dict[str, _Wait] = {}
        self._ordered_ids: list[str] = []
        self._task_index: dict[str | None, list[str]] = {}
        self._window_task: dict[str, str] = {}
        self._window_project: dict[str, str] = {}
        self._window_terminal: dict[str, str] = {}
        self._window_active: dict[str, str] = {}

    # -- snapshot -------------------------------------------------------
    def apply_snapshot(self, raw: list[RawSession]) -> SnapshotDiff:
        diff = SnapshotDiff()
        # A window's association follows its current tagged sessions. A visitor that leaves
        # must not keep its old window in a teardown set or tag later tabs with a stale owner.
        self._window_task.clear()
        self._window_project.clear()
        self._window_terminal.clear()
        for r in raw:  # learn tags first so untagged siblings can inherit
            if t := r.user_vars.get(TASK_TAG):
                self._window_task[r.window_id] = t
            if p := r.user_vars.get(PROJECT_TAG):
                self._window_project[r.window_id] = p
            if term := r.user_vars.get(TERMINAL_TAG):
                self._window_terminal[r.window_id] = term
            if r.active:
                self._window_active[r.window_id] = r.session_id
        reindex = False
        seen: set[str] = set()
        for r in raw:
            seen.add(r.session_id)
            info = self._to_info(r)
            old = self._sessions.get(r.session_id)
            if old is None:
                self._sessions[r.session_id] = info
                self._waits[r.session_id] = _Wait()
                diff.opened.append(r.session_id)
                continue
            if info.job_pid != old.job_pid:
                diff.replaced.append(r.session_id)
            # The state is the status engine's to settle (an exited agent's `done` stays unseen).
            info.state = old.state
            info.parent_job = old.parent_job
            # Everything else the agent reported belongs to its conversation, not the iTerm tab.
            # A tab reused for another agent or another process must not keep the old one's model
            # or context, nor send Cmd+T into the worktree an exited Claude had entered.
            if info.agent == old.agent and info.job_pid == old.job_pid:
                for name in _PROCESS_FIELDS:
                    setattr(info, name, getattr(old, name))
            if (info.agent, info.job_pid, info.task_id, info.project_id, info.terminal_id, info.tab_key) == (
                    old.agent, old.job_pid, old.task_id, old.project_id, old.terminal_id, old.tab_key):
                info.status_detail = old.status_detail
            else:
                self._waits[r.session_id].invalidate()
            if info != old:
                if info.window_id != old.window_id or info.tab_index != old.tab_index or info.task_id != old.task_id:
                    reindex = True
                self._sessions[r.session_id] = info
                diff.changed.append(r.session_id)
            else:
                old.title = info.title  # not part of the comparison, but the status engine reads it
                old.iterm_job_pid = info.iterm_job_pid
                old.iterm_command_line = info.iterm_command_line
        for sid in list(self._sessions):
            if sid not in seen:
                del self._sessions[sid]
                del self._waits[sid]
                diff.closed.append(sid)
        # A window can survive the departure of its active tab. Remember it only
        # while it still belongs to this window, even if nobody is marked active.
        self._window_active = {wid: sid for wid, sid in self._window_active.items()
                               if sid in self._sessions and self._sessions[sid].window_id == wid}
        if reindex or diff.opened or diff.closed:
            self._index_sessions()
        return diff

    def _index_sessions(self) -> None:
        # Stable sorting preserves first-seen order for panes in the same tab.
        # Keep IDs so process changes can replace objects without reordering.
        ordered = sorted(self._sessions.values(), key=lambda s: (s.window_id, s.tab_index))
        self._ordered_ids = [s.session_id for s in ordered]
        self._task_index.clear()
        for session in ordered:
            self._task_index.setdefault(session.task_id, []).append(session.session_id)

    def _to_info(self, r: RawSession) -> SessionInfo:
        return SessionInfo(
            session_id=r.session_id, window_id=r.window_id, tab_index=r.tab_index,
            task_id=r.user_vars.get(TASK_TAG) or self._window_task.get(r.window_id),
            project_id=r.user_vars.get(PROJECT_TAG) or self._window_project.get(r.window_id),
            terminal_id=r.user_vars.get(TERMINAL_TAG) or self._window_terminal.get(r.window_id),
            # The tab's own: a tab beside an extra worker's is not that worker.
            tab_key=r.user_vars.get(TAB_TAG), parent_tag=r.user_vars.get(PARENT_TAG),
            agent=classify_agent(r.command_line), state="idle",
            title=r.title or "", cwd=r.cwd or "", job_pid=r.job_pid,
            iterm_job_pid=r.iterm_job_pid if r.iterm_job_pid is not None else r.job_pid,
            iterm_command_line=r.iterm_command_line if r.iterm_command_line is not None else r.command_line,
            # Read back from the map rather than from `r`, so a snapshot in which iTerm2
            # marks nothing current leaves the last known answer standing instead of
            # un-marking every tab (and broadcasting the churn).
            active=self._window_active.get(r.window_id) == r.session_id,
        )

    def wait_generations(self) -> dict[str, int]:
        """Capture before the terminal read so late samples cannot restore a previous wait."""
        return {sid: wait.generation for sid, wait in self._waits.items()}

    def update_wait_details(self, raw: list[RawSession], generations: dict[str, int]) -> list[str]:
        changed = []
        for sample in raw:
            sid = sample.session_id
            wait = self._waits.get(sid)
            if wait is None:
                continue
            session = self._sessions[sid]
            detail = sample.status_detail if program_status_class(sample.program_status) == "waiting" else None
            if generations.get(sid) != wait.generation:
                # Both sources can leave a wait on this very tick. Remember the gap so that a
                # later prompt can reuse the same wording, but never publish a crossed sample.
                if detail is None and session.state != "needsInput":
                    wait.observed, wait.stale = None, False
                continue
            if wait.observed != detail:
                wait.observed, wait.stale = detail, False
            if (wait.stale or session.state != "needsInput" or session.agent == "shell"
                    or not (session.task_id or session.project_id)):
                detail = None
            if self._set(sid, "status_detail", detail):
                changed.append(sid)
        return changed

    def clear_wait_details(self) -> list[str]:
        """A lost connection or failed read invalidates pending reads and displayed text. A fresh poll may restore it."""
        for wait in self._waits.values():
            wait.generation += 1
        return [sid for sid in self._waits if self._set(sid, "status_detail", None)]

    # -- mutation owned by the status engine -----------------------------
    def set_state(self, session_id: str, state: State, *, preserve_stop: bool = False) -> bool:
        s = self._sessions.get(session_id)
        if s is None or s.state == state:
            return False
        if s.state == "needsInput":
            s.status_detail = None
            self._waits[session_id].invalidate()
        elif state == "needsInput":
            # The terminal can ask before the first matching hook.
            self._waits[session_id].generation += 1
        s.state = state
        # A turn ended: the prompt you typed for it is spent.
        if state in ("done", "idle"):
            s.your_prompt = None
        # At work again, or asking: whatever stopped its last turn is over.
        if state in ("working", "needsInput") and not preserve_stop:
            s.stopped_on = None
        return True

    def _set(self, session_id: str, name: str, value: object, keep_last_if_empty: bool = False) -> bool:
        s = self._sessions.get(session_id)
        if s is None or (keep_last_if_empty and not value) or getattr(s, name) == value:
            return False
        setattr(s, name, value)
        return True

    def set_stopped_on(self, session_id: str, stopped: StoppedOn | None) -> bool:
        """Record each stop's timestamp, announcing only a changed wire value; None once it works again."""
        if (session := self._sessions.get(session_id)) is None:
            return False
        changed = session.stopped_on != stopped
        session.stopped_on = stopped
        return changed

    def set_your_prompt(self, session_id: str, prompt: str | None) -> bool:
        return self._set(session_id, "your_prompt", prompt)

    def set_agent_cwd(self, session_id: str, cwd: str | None) -> bool:
        return self._set(session_id, "agent_cwd", cwd, keep_last_if_empty=True)

    def set_conversation(self, session_id: str, conversation: str | None) -> bool:
        session = self._sessions.get(session_id)
        if session and session.conversation_id and conversation and session.conversation_id != conversation:
            session.status_detail = None
            self._waits[session_id].invalidate()
        return self._set(session_id, "conversation_id", conversation, keep_last_if_empty=True)

    def set_transcript(self, session_id: str, transcript: str | None, *, replace: bool = False) -> bool:
        """Where the tab's agent writes its conversation (SessionInfo.transcript). Unless `replace` is true (a
        conversation switch), None or empty leaves the last one standing. Not a change to announce: it is not sent."""
        return self._set(session_id, "transcript", transcript, keep_last_if_empty=not replace)

    def set_stop_work(self, session_id: str, work: tuple[BackgroundJob, ...]) -> bool:
        """What the last Stop listed that still stands (SessionInfo.stop_work)."""
        return self._set(session_id, "stop_work", work)

    def set_shown_subagents(self, session_id: str, subagents: tuple[BackgroundJob, ...] | None) -> bool:
        """The counted subagents of the tab's conversation (SessionInfo.shown_subagents); None while unavailable."""
        return self._set(session_id, "shown_subagents", subagents)

    def set_shown_shells(self, session_id: str, shells: tuple[BackgroundJob, ...] | None) -> bool:
        """The shells the background-shell reader lists (SessionInfo.shown_shells); None while unavailable."""
        return self._set(session_id, "shown_shells", shells)

    def set_transcript_work(self, session_id: str, work: TranscriptWork | None) -> bool:
        """What the tab's transcript says of its Stop's work (SessionInfo.transcript_work); None while unavailable."""
        return self._set(session_id, "transcript_work", work)

    def set_child_shells(self, session_id: str, shells: tuple[JobRun, ...]) -> bool:
        """A Claude child's commands can outlast the child and never appear in the parent's file."""
        return self._set(session_id, "child_shells", shells)

    def set_jobs(self, session_id: str, jobs: tuple[JobRun, ...] | None, since: float | None = None) -> bool:
        """The conversation's jobs as runs (SessionInfo.jobs), complete from `since` on when it is given (jobs_from);
        None until its agent's record has been read."""
        changed = self._set(session_id, "jobs_from", since)
        return self._set(session_id, "jobs", jobs) or changed

    def set_turn(self, session_id: str, turn: TurnInfo | None) -> bool:
        """The tab's turn and what began it (SessionInfo.turn)."""
        return self._set(session_id, "turn", turn)

    def set_parent_job(self, session_id: str, parent: ParentJob) -> bool:
        """What is known now of the shell a helper tab was opened from (SessionInfo.parent_job)."""
        return self._set(session_id, "parent_job", parent)

    def set_context(self, session_id: str, percent: int | None) -> bool:
        return self._set(session_id, "context_percent", percent)

    def set_context_tokens(self, session_id: str, tokens: int | None) -> bool:
        return self._set(session_id, "context_tokens", tokens)

    def set_cli_version(self, session_id: str, version: str | None) -> bool:
        """The version the tab's agent CLI reports (SessionInfo.cli_version). None or empty is no
        reading, which leaves the last one standing: a process's version does not change."""
        return self._set(session_id, "cli_version", version, keep_last_if_empty=True)

    # -- lookups ---------------------------------------------------------
    def get(self, session_id: str) -> SessionInfo | None:
        return self._sessions.get(session_id)

    def all(self) -> list[SessionInfo]:
        return [self._sessions[sid] for sid in self._ordered_ids]

    def session_ids(self) -> set[str]:
        return set(self._sessions)

    def for_task(self, task_id: str) -> list[SessionInfo]:
        return [self._sessions[sid] for sid in self._task_index.get(task_id, ())]

    def by_job_pid(self, pid: int) -> SessionInfo | None:
        return next((s for s in self._sessions.values() if s.job_pid == pid), None)

    def by_cwd_and_agent(self, cwd: str, agent: AgentKind) -> list[SessionInfo]:
        # Either directory counts: an agent that chdirs (Claude entering a worktree, Codex
        # told to work elsewhere) no longer shares the shell's cwd, which is all iTerm2
        # reports, and its own directory is what its hook posts carry.
        return [s for s in self.all() if s.agent == agent and cwd in (s.cwd, s.agent_cwd)]

    def task_for_window(self, window_id: str) -> str | None:
        return self._window_task.get(window_id)

    def project_for_window(self, window_id: str) -> str | None:
        return self._window_project.get(window_id)

    def terminal_for_window(self, window_id: str) -> str | None:
        return self._window_terminal.get(window_id)

    def active_for_window(self, window_id: str) -> str | None:
        """The session that was current in this window as of the last snapshot.

        Deliberately not refreshed when the new-session notification fires: a tab the user
        just opened with Cmd+T is already current by then, and what Cmd+T has to inherit is
        the tab it was pressed from."""
        return self._window_active.get(window_id)

    def most_recent(self, sessions: list[SessionInfo]) -> SessionInfo | None:
        """Of `sessions` (any subset of ours), return the one first seen most
        recently. `_sessions` is a dict keyed by session_id that preserves
        insertion order, i.e. first-seen order, since Python 3.7."""
        if not sessions:
            return None
        order = {sid: index for index, sid in enumerate(self._sessions)}
        return max(sessions, key=lambda s: order[s.session_id])

