"""The AiTerm events: what a hook or status-line post says, whichever agent sent it. Each agent's adapter, in its
module under `agents/`, reads its own posts into these; the status engine, the hook router and the service take them
without knowing which agent sent one."""
from __future__ import annotations

from collections.abc import Callable
from dataclasses import KW_ONLY, dataclass
from typing import Any, Literal, NamedTuple

from .models import AgentKind, BackgroundJob, Transition, TurnOrigin, Usage

# Why a session started: a new conversation (`new`, `resume`, `fork`), one the person cleared to start again (`clear`),
# or the same conversation compacted or reloaded in the middle of a turn (`compact`), which carries metadata only.
SessionReason = Literal["new", "resume", "fork", "clear", "compact"]
# What a session waits on the person for.
NeedsInputKind = Literal["permission", "question", "elicitation", "other"]
# How a turn ended.
TurnOutcome = Literal["done", "error", "interrupted"]


@dataclass(frozen=True, slots=True)
class TurnStart:
    """A turn a hook post says began: by a prompt (`text` is it), by the harness carrying on (a finished job's notice, a
    subagent's hand-back), or None when the post cannot tell. `key` is the agent's own id for the turn, which several
    posts of it may name."""
    by: TurnOrigin | None
    text: str | None = None
    key: str | None = None


@dataclass(frozen=True, slots=True)
class HookEvent:
    agent: AgentKind
    kind: Transition | None
    session_id: str | None
    cwd: str | None
    _: KW_ONLY
    subagent_id: str | None = None
    iterm_session_id: str | None = None
    context_percent: int | None = None
    context_tokens: int | None = None
    # Where a Claude SubagentStart's child writes its transcript, or a directory or two below (SubagentTranscripts.read):
    # what the status engine reads on every tick, for whether the child's run is over and when it last wrote.
    subagent_transcript: str | None = None
    # The subagents a Claude Stop's `background_tasks` says are still running; None when it cannot say.
    running_subagents: frozenset[str] | None = None
    # The work a Claude Stop's `background_tasks` says is still in flight, which wakes the session again once it ends:
    # a shell by its command, anything else by its description, a subagent with its agent_id. None when it cannot say.
    background_work: tuple[BackgroundJob, ...] | None = None
    # The prompt a working post submitted, as the agent got it; None for every other post.
    prompt: str | None = None
    # Where a Claude session writes its conversation (`transcript_path`), from a post of its own.
    transcript: str | None = None
    subagent_label: str | None = None
    display_shells: tuple[BackgroundJob, ...] | None = None
    # A session start's reason (SessionReason), on every post that starts or compacts a session: a compaction's has
    # no kind, as it carries metadata only. None on every other post.
    reason: SessionReason | None = None
    # A working post that submitted a prompt (`prompt` is what it submitted, when the agent says).
    submitted: bool = False
    # The turn this post began, for the task's history alone.
    turn: TurnStart | None = None
    # What a needs-input post waits on. Carried, not stored.
    needs: NeedsInputKind | None = None
    # How the turn a done post ends ended, and for an error, the agent's name for it (`rate_limit`, `billing_error`,
    # `authentication_failed`...).
    outcome: TurnOutcome | None = None
    error: str | None = None
    # Whether a done post is the agent's own end-of-turn hook, rather than a done inferred from another event (a
    # notification, a settled run): only such an end clears what stopped the last turn and says which shells run.
    explicit: bool = False
    # Whether an explicit end says work it does not list still runs (True), or that nothing does (False); None when
    # it cannot say.
    more_work: bool | None = None
    # Facts only the adapter that parsed the post reads (Antigravity's `lastUserInput`). Never read elsewhere.
    native: object = None

    @property
    def conversation_id(self) -> str | None:
        """The conversation the post's tab runs, which a reopened window resumed: its session id,
        unless the post is a subagent's start or stop in any harness (a Codex child's carries its own
        thread id)."""
        return None if self.kind in ("subagentStart", "subagentStop") else self.session_id


# What a status line can say a turn is doing (StatusLine.state), as tick evidence states it.
TickState = Literal["working", "needsInput", "done"]


class StatusLine(NamedTuple):
    """Account usage and context metadata reported by one session's status line."""
    usage: Usage | None
    session_id: str | None
    cwd: str | None
    iterm_session_id: str | None
    context_percent: int | None
    # Where the session writes its conversation (`transcript_path`), as its hooks name it too.
    transcript: str | None = None
    context_tokens: int | None = None
    # What the status line says the turn is doing, for a harness whose status line knows (Antigravity's
    # `agent_state`): tick evidence (status.Evidence), which may only move a turn already under way.
    state: TickState | None = None
    # The CLI's own version, where its status line says it (Antigravity's): the tab's `cli_version`.
    version: str | None = None
    # How many background commands the status line says run (Antigravity's `task_count`, 0 when absent); None for a
    # status line that does not count them.
    task_count: int | None = None
    # Labels of running subagents the status line reports (Antigravity's `subagents` with status == "running", () when
    # none); None for a status line that does not report them.
    running_subagents: tuple[str, ...] | None = None
    # Whether the post reports the conversation's context window at all, even with no reading in it.
    reports_context: bool = False
    # Whether the status line names the tab's conversation while the tab has none, and else pairs its transcript only
    # with the conversation the tab already runs: one placed by its process id, which can arrive before the hooks of a
    # resumed conversation and still be the last one's.
    claims_conversation: bool = False
    # Whether the transcript it names is the tab's own conversation's, which the tab's metadata takes. Antigravity's
    # status line names its conversation's, which its adapter reads, and the tab does not take.
    transcript_is_tabs: bool = True


HookParser = Callable[[dict[str, Any]], HookEvent | None]
# A status-line parser also takes the time a rate-limit summary is stamped with.
StatusLineParser = Callable[[dict[str, Any], int], StatusLine]
# A usage parser also takes the time its windows are stamped with, and returns the vendor whose footer the post fills.
UsageParser = Callable[[dict[str, Any], int], tuple[str, Usage] | None]
# Account usage in the form a headless CLI prints it, as a task's own process reports it, stamped `now`.
ReportedUsageParser = Callable[[Any, int], Usage | None]


# -- what the tick's reads give the engine ------------------------------------------------------------
@dataclass(frozen=True, slots=True)
class TranscriptTail:
    """What the end of a subagent's transcript says; `written_at` is its wall-clock mtime."""
    written_at: float
    # When the last record ends the child's run -- an interruption, or a SubagentStop hook that ran with no prompt before
    # it for the child to answer -- the time that record gives, or `written_at` when it gives none. A CLI that writes in
    # batches can get a record to the file well after its time. None while the last record is no such end.
    ended_at: float | None


@dataclass(frozen=True, slots=True)
class ShellTask:
    """A background shell a transcript lists as running, and when it started."""
    job: BackgroundJob
    started_at: float


@dataclass(frozen=True, slots=True)
class ShellReading:
    """The background shells a transcript lists as running, and the ids of those it says ended."""
    tasks: tuple[ShellTask, ...]
    ended: frozenset[str]
