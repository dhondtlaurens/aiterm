"""What the daemon knows of Antigravity (`agy`): the payload its `hooks.json` hooks get on stdin,
which AiTerm's hook script posts unchanged, with the tab in X-AiTerm-iTerm-Session.

Its hooks speak first with the first prompt -- SessionStart and PreInvocation arrive together -- so a
tab started without one says nothing until then, and its folder-trust dialog, which comes before any
hook loads, is read from the screen as PI's is."""
from __future__ import annotations

import asyncio
import json
import logging
import os
import re
import threading
import time
from collections.abc import Callable, Collection
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import TYPE_CHECKING, Any, Literal

from .. import corroboration
from ..events import HookEvent, StatusLine, TickState, TurnStart
from .adapter import Adapter, AdapterContext, PostRole, StatuslinePrep, TickPhase, TickRead, TurnState
from ..job_runs import JobRuns
from ..models import (ITERM_SESSION_FIELD, AgentKind, BackgroundJob, JobRun, JobState, SessionInfo, State, Transition,
                      Usage, UsageWindow)
from .harnesses import HARNESS_BY_AGENT
from ..text import iso_seconds, nonempty_string
from ..offload import run_detached
from ..status import STATUSLINE_SETTLE_SECONDS, Evidence, EvidenceRules, EvidenceState
from ..usage import clamped_percent, finite_number

if TYPE_CHECKING:
    from ..status import StatusEngine, Turn

log = logging.getLogger(__name__)
# How long an Antigravity Stop waits for its transcript to say what still runs, read off the event loop.
AGY_READ_SECONDS = 1.0

# The events AiTerm's driver registers, and what each says of the turn. PreInvocation runs before
# every model call of a turn; the turn's first one starts it, and the rest repeat working. A Stop
# ends the turn however it ended (`terminationReason`): finished, cancelled or failed.
AGY_EVENTS: dict[str, Transition | None] = {
    "SessionStart": "sessionStart",
    "PreInvocation": "working",
    "PostInvocation": None,
    "Stop": "done",
}


def parse_agy_hook(p: dict[str, Any]) -> HookEvent | None:
    if not isinstance(p, dict):
        return None
    name = nonempty_string(p.get("hookEventName"))
    if name is None or name not in AGY_EVENTS:
        return None
    said = p.get("lastUserInput")
    kind = AGY_EVENTS[name]
    stop = name == "Stop"
    return HookEvent(
        "agy", kind,
        nonempty_string(p.get("conversationId")),
        nonempty_string(p.get("cwd")),
        iterm_session_id=nonempty_string(p.get(ITERM_SESSION_FIELD)),
        transcript=nonempty_string(p.get("transcriptPath")),
        reason="new" if kind == "sessionStart" else None,
        outcome="done" if stop else None,
        explicit=stop,
        # `fullyIdle: false`: a background command or subagent still runs, which the Stop does not list.
        more_work=(not fully) if isinstance(fully := p.get("fullyIdle"), bool) else None,
        native=AgyPost(said if isinstance(said, str) else None),
    )


@dataclass(frozen=True, slots=True)
class AgyPost:
    """What only the agy adapter reads of a hook post (HookEvent.native): its `lastUserInput`, empty for a subagent's
    conversation (is_subagent_post)."""
    user_input: str | None


def _user_input(ev: HookEvent) -> str | None:
    return ev.native.user_input if isinstance(ev.native, AgyPost) else None


AgyPostRole = Literal["own", "subagent", "foreign"]


def classify_agy_post(ev: HookEvent, tab_conversation: str | None, *,
                      statusline_conversation: str | None = None,
                      tab_busy: bool = False,
                      known_children: Collection[str] = ()) -> AgyPostRole:
    """Whether an agy hook post placed on a tab belongs to the tab's own conversation (`own`), one of its
    subagents (`subagent`), or a foreign nested `agy -p` / `run_workflow` child (`foreign`).

    Only the interactive agy TUI posts `/statusline/agy`; headless `agy -p`, `invoke_subagent` children, and
    `run_workflow` child agents never do. When the status line names the tab's conversation, any non-subagent post
    for another conversation is foreign. Without a status line yet, an unbound tab accepts any prompted post as own
    (preserving restart sequences where a child speaks before its parent), while an already-bound tab only accepts a
    new conversation's `SessionStart` when it is quiet (`not tab_busy`)."""
    if ev.agent != "agy" or ev.session_id is None:
        return "own"
    if ev.session_id == tab_conversation:
        return "own"
    if (said := _user_input(ev)) == "" or ev.session_id in known_children:
        return "subagent"
    if statusline_conversation is not None:
        return "own" if ev.session_id == statusline_conversation else "foreign"
    if tab_conversation is None:
        return "own"
    if ev.kind == "sessionStart" and said and not tab_busy:
        return "own"
    return "foreign"


def is_subagent_post(ev: HookEvent, tab_conversation: str | None) -> bool:
    """Whether an agy post placed on a tab is one of that tab's subagents speaking, not the tab's own conversation.
    agy runs a subagent (`invoke_subagent`) as a conversation of its own in the same process, whose hooks fire from
    the parent's tab: they name the child's conversation. The tab's own new conversation (its first, or one after
    `/clear`) always starts with the prompt that started it, since agy's hooks speak with the first prompt; a
    subagent's starts from its parent's message, with an empty `lastUserInput`. So any post naming a conversation
    other than the tab's is a subagent's, except a SessionStart that carries a prompt."""
    if ev.agent != "agy" or ev.session_id is None or ev.session_id == tab_conversation:
        return False
    # Every post of the tab's own conversation carries the prompt it last took, model calls and the turns a
    # finished command or subagent starts included: one without is a subagent's, even in a tab whose conversation a
    # restarted daemon does not know yet.
    if (said := _user_input(ev)) == "":
        return True
    return tab_conversation is not None and not (ev.kind == "sessionStart" and said)


def derive_agy_transcript(conversation_id: str | None, reported_path: str | None = None) -> str | None:
    """Derives the CLI's `transcript_full.jsonl` path for `conversation_id`. Antigravity's status line sends the
    desktop app's path (`.../antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`), which preserves the
    `HOME`/base directory when mapped to `antigravity-cli` and `transcript_full.jsonl`; otherwise falls back to
    `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl`."""
    if not conversation_id or "/" in conversation_id or "\\" in conversation_id or ".." in conversation_id or "\x00" in conversation_id:
        return None
    suffix_logs = f"/brain/{conversation_id}/.system_generated/logs/"
    if isinstance(reported_path, str):
        for prefix in ("/antigravity", "/antigravity-cli"):
            marker = prefix + suffix_logs
            if marker in reported_path:
                base, _, tail = reported_path.partition(marker)
                if tail in ("transcript.jsonl", "transcript_full.jsonl"):
                    return f"{base}/antigravity-cli{suffix_logs}transcript_full.jsonl"
    return str(Path.home() / ".gemini" / "antigravity-cli" / "brain" / conversation_id
               / ".system_generated" / "logs" / "transcript_full.jsonl")


def _running_subagents(entries: Any) -> tuple[str, ...]:
    if not isinstance(entries, list):
        return ()
    labels: list[str] = []
    for entry in entries:
        if isinstance(entry, dict) and entry.get("status") == "running":
            label = nonempty_string(entry.get("role")) or nonempty_string(entry.get("name")) or "Subagent"
            labels.append(" ".join(label.split()))
    return tuple(labels)


# What the status line's `agent_state` says of the turn. Starting up, signing in or failing says
# nothing: a failed turn ends with its Stop hook.
_TICK_STATES: dict[str, TickState] = {"working": "working", "tool_use": "working", "reviewing": "working", "idle": "done"}


def parse_agy_statusline(p: dict[str, Any], now: int) -> StatusLine:
    """A post of AiTerm's status-line shim: the payload Antigravity gives its status line on every change
    of state. It names the conversation, the context used and what the turn is doing: a tool waiting for
    the person's approval (`tool_confirmation_pending`) is the one sign of needs-input agy gives. Its
    `transcript_path` names the desktop app's folder, not the CLI's, so the hooks' is the one kept. On a
    subscription its `quota` is the account's usage (``parse_agy_quota``)."""
    agent_state = p.get("agent_state")
    state = _TICK_STATES.get(agent_state) if isinstance(agent_state, str) else None
    if state is not None and p.get("tool_confirmation_pending") is True:
        state = "needsInput"
    window = p.get("context_window")
    tasks = p.get("task_count")
    conversation = nonempty_string(p.get("conversation_id")) or nonempty_string(p.get("session_id"))
    return StatusLine(
        parse_agy_quota(p.get("quota"), now),
        conversation,
        nonempty_string(p.get("cwd")),
        nonempty_string(p.get(ITERM_SESSION_FIELD)),
        clamped_percent(window.get("used_percentage")) if isinstance(window, dict) else None,
        transcript=derive_agy_transcript(conversation, p.get("transcript_path")), transcript_is_tabs=False,
        state=state,
        version=nonempty_string(p.get("version")),
        # agy leaves the count out when it is zero.
        task_count=tasks if isinstance(tasks, int) and not isinstance(tasks, bool) and tasks > 0 else 0,
        running_subagents=_running_subagents(p.get("subagents")),
        reports_context="context_window" in p,
    )


# The quota buckets of the Gemini models, the group a subscription is sold on: its `3p-*` buckets (Claude and GPT
# models) are not the account's usage AiTerm draws.
_GEMINI_WEEKLY, _GEMINI_FIVE_HOUR = "gemini-weekly", "gemini-5h"


def parse_agy_quota(quota: Any, updated_at: int) -> Usage | None:
    """The status line's `quota` (agy 1.5.22 on a subscription): each bucket's `remaining_fraction` and the RFC 3339
    `reset_time` it clears at, keyed by bucket id. The Gemini group's weekly and five-hour buckets are the account's
    usage; None when neither names a window."""
    if not isinstance(quota, dict):
        return None
    five_hour, seven_day = (_quota_window(quota.get(key)) for key in (_GEMINI_FIVE_HOUR, _GEMINI_WEEKLY))
    return Usage(five_hour, seven_day, None, updated_at) if five_hour or seven_day else None


def parse_agy_usage_command(doc: Any, updated_at: int) -> Usage | None:
    """What `agy usage --json` prints (agy 1.5.25), as the psg review script reports it after a headless review, whose
    stream carries no quota: the status line's buckets, grouped under `command.data.groups[].buckets[]` and named by
    their `id`. Read as the status line's `quota` is; None when it names no Gemini window."""
    command = doc.get("command") if isinstance(doc, dict) else None
    data = command.get("data") if isinstance(command, dict) else None
    groups = data.get("groups") if isinstance(data, dict) else None
    if not isinstance(groups, list):
        return None
    quota = {bucket["id"]: bucket
             for group in groups if isinstance(group, dict) and isinstance(group.get("buckets"), list)
             for bucket in group["buckets"] if isinstance(bucket, dict) and isinstance(bucket.get("id"), str)}
    return parse_agy_quota(quota, updated_at)


def _quota_window(bucket: Any) -> UsageWindow | None:
    """One bucket as a window. A reset at the epoch is a window never opened. agy leaves a zero fraction out, so a
    bucket with a reset and no fraction has nothing left. An unused bucket's reset is now plus the window, moving on
    every tick: no time it clears, so none is kept."""
    if not isinstance(bucket, dict) or not (resets := iso_seconds(bucket.get("reset_time"))) or resets <= 0:
        return None
    raw = bucket.get("remaining_fraction", 0)
    if (remaining := finite_number(raw)) is None:
        return None
    used = clamped_percent((1 - remaining) * 100)
    return UsageWindow(used, None if remaining >= 1 else int(resets)) if used is not None else None


AgyTaskKind = Literal["shell", "task", "agent"]


@dataclass(frozen=True, slots=True)
class AgyTask:
    """A task agy moved to the background: its task id (`<conversation>/task-N`), its command/description, when this
    daemon first read its record, its work kind (`shell` for `run_command`, `task` for `schedule`, `agent` for
    `run_workflow`), whether it was launched with `IsDaemon: true`, and whether it is a one-shot timer (which ends on
    its first `SYSTEM_MESSAGE` prompt without saying 'finished')."""
    task_id: str
    command: str
    seen_at: float
    kind: AgyTaskKind = "shell"
    is_daemon: bool = False
    one_shot_timer: bool = False


@dataclass(frozen=True, slots=True)
class AgySubagent:
    """A subagent the conversation created: its own conversation id, the prompt it was given, and its role."""
    conversation: str
    prompt: str
    role: str | None


@dataclass(frozen=True, slots=True)
class AgyReading:
    """What a conversation's transcript says runs beside it: the background tasks it started and has not seen
    end, every subagent it created, and whether an `ask_question` tool call is currently awaiting a reply.
    Whether a subagent still runs is its own hooks' to say."""
    tasks: tuple[AgyTask, ...] = ()
    subagents: tuple[AgySubagent, ...] = ()
    asking: bool = False
    # The tasks as runs, ended ones included, by the times the transcript gives.
    runs: tuple[JobRun, ...] = field(default=(), compare=False)
    # When the person's last prompt and its last record were written, in whole seconds.
    prompted_at: float = field(default=float("-inf"), compare=False)
    written_at: float = field(default=float("-inf"), compare=False)


# How agy 1.5.18-1.5.24 writes a task that went to the background, its cancellation/completion, and subagent creation.
_TASK_STARTED = re.compile(r"running as a background task with task id: (\S+)")
_TASK_COMMAND = re.compile(r"^Task Description: (.*)$", re.M)
_TASK_DESC_FULL = re.compile(r"^Task Description: (.*?)(?=\n(?:Task logs are available at:|Log output:)|\Z)", re.M | re.S)
_TASK_CANCELLED = re.compile(r'^Task "(\S+)" cancelled\.$', re.M)
_MESSAGE_SENDER = re.compile(r"\[Message\][^\n]*?\bsender=(\S+)[^\n]*?\bcontent=([^\n]*)")
_TASK_MESSAGE_DONE = re.compile(r'^Task id "([^"]+)" (?:finished|was cancell?ed)\b')
_EXIT_CODE = re.compile(r"^Command exited with code (-?\d+)", re.M)
_SUBAGENT_CREATED = "Created the following subagent:"


@dataclass(frozen=True, slots=True)
class _Launched:
    kind: AgyTaskKind
    match_text: str
    is_daemon: bool


@dataclass(slots=True)
class _Cursor:
    inode: int
    offset: int = 0
    rest: bytes = b""
    tasks: dict[str, AgyTask] = field(default_factory=dict)
    subagents: dict[str, AgySubagent] = field(default_factory=dict)
    # The `invoke_subagent` calls not yet matched to their "Created the following subagent" records, in order.
    asked: list[tuple[str, str | None]] = field(default_factory=list)
    # Background-capable tool calls from the latest PLANNER_RESPONSE, matched to GENERIC RUNNING records.
    launched: list[_Launched] = field(default_factory=list)
    # True while the latest PLANNER_RESPONSE called `ask_question` and its GENERIC result has not arrived yet.
    asking: bool = False
    asking_remaining: int = 0
    runs: JobRuns = field(default_factory=JobRuns)
    prompted_at: float = float("-inf")
    written_at: float = float("-inf")


class AgyTranscripts:
    """Reads agy conversation transcripts (the hooks' `transcriptPath`) as they grow, from where the last read
    stopped. Called off the event loop, by the tick and by a Stop, so it locks. A file that cannot be read gives
    None, never an empty reading."""

    def __init__(self, clock: Callable[[], float] = time.time) -> None:
        self._lock = threading.Lock()
        self._cursors: dict[str, _Cursor] = {}
        # The wall clock the status engine shares, which a task's `seen_at` is read on.
        self._clock = clock

    def read(self, path: str) -> AgyReading | None:
        with self._lock:
            try:
                with open(path, "rb") as f:
                    stat = os.fstat(f.fileno())
                    cursor = self._cursors.get(path)
                    if cursor is None or cursor.inode != stat.st_ino or stat.st_size < cursor.offset:
                        cursor = self._cursors[path] = _Cursor(stat.st_ino)
                    f.seek(cursor.offset)
                    data = f.read()
            except OSError:
                self._cursors.pop(path, None)
                return None
            cursor.offset += len(data)
            *lines, cursor.rest = (cursor.rest + data).split(b"\n")
            now = self._clock()
            for line in lines:
                _take(cursor, line, now)
            return AgyReading(tuple(cursor.tasks.values()), tuple(cursor.subagents.values()), asking=cursor.asking,
                              runs=cursor.runs.all(), prompted_at=cursor.prompted_at, written_at=cursor.written_at)

    def read_all(self, paths: set[str]) -> dict[str, AgyReading | None]:
        self._cursors = {path: cursor for path, cursor in self._cursors.items() if path in paths}
        return {path: self.read(path) for path in paths}


def _match_launched(launched: list[_Launched], command: str) -> tuple[AgyTaskKind, bool, bool]:
    """Pairs a `GENERIC RUNNING` Task Description with its launching tool call to determine kind, `is_daemon`, and
    whether it is a one-shot timer."""
    if command.startswith("Timer:"):
        for i, entry in enumerate(launched):
            if entry.kind == "task" and (not entry.match_text or entry.match_text in command):
                launched.pop(i)
                return "task", entry.is_daemon, True
        return "task", False, True
    if command.startswith("Cron:"):
        for i, entry in enumerate(launched):
            if entry.kind == "task" and (not entry.match_text or entry.match_text in command):
                launched.pop(i)
                return "task", entry.is_daemon, False
        for i, entry in enumerate(launched):
            if entry.kind == "task":
                launched.pop(i)
                return "task", entry.is_daemon, False
        return "task", False, False
    for i, entry in enumerate(launched):
        if entry.kind == "agent" and entry.match_text and entry.match_text == command:
            launched.pop(i)
            return "agent", False, False
    exact = [i for i, e in enumerate(launched) if e.kind == "shell" and e.match_text and command == e.match_text]
    if exact:
        is_daemon = all(launched[i].is_daemon for i in exact)
        launched.pop(exact[0])
        return "shell", is_daemon, False
    prefix = [i for i, e in enumerate(launched) if e.kind == "shell" and e.match_text and (
        e.match_text.startswith(command) or command.startswith(e.match_text)
    )]
    if prefix:
        # If multiple pending launches share the same prefix/first line and disagree on IsDaemon, fail safe.
        is_daemon = all(launched[i].is_daemon for i in prefix)
        launched.pop(prefix[0])
        return "shell", is_daemon, False
    return "shell", False, False


def _take(cursor: _Cursor, line: bytes, now: float) -> None:
    try:
        record = json.loads(line)
    except ValueError:
        return
    if not isinstance(record, dict):
        return
    # A model response's calls are answered before the next response: what an earlier one asked and never created (a
    # launch that failed) is never a later subagent's or task's.
    kind = record.get("type")
    if (written := iso_seconds(record.get("created_at"))) is not None:
        cursor.written_at = max(cursor.written_at, written)
        if kind == "USER_INPUT":
            cursor.prompted_at = written
    if kind == "PLANNER_RESPONSE":
        cursor.asked = []
        cursor.launched = []
        cursor.asking = False
        cursor.asking_remaining = 0
    elif kind == "USER_INPUT":
        cursor.asking = False
        cursor.asking_remaining = 0
    calls = [call for call in (record.get("tool_calls") or ()) if isinstance(call, dict)]
    if kind == "PLANNER_RESPONSE" and any(call.get("name") == "ask_question" for call in calls):
        cursor.asking = True
        cursor.asking_remaining = len(calls)
    for call in calls:
        if not isinstance(args := call.get("args"), dict):
            continue
        name = call.get("name")
        if name == "invoke_subagent":
            entries = args.get("Subagents")
            for entry in entries if isinstance(entries, list) else [args]:
                if isinstance(entry, dict):
                    prompt = nonempty_string(entry.get("Prompt")) or "Subagent"
                    cursor.asked.append((" ".join(prompt.split()), nonempty_string(entry.get("Role"))))
        elif name == "run_command":
            cmd = nonempty_string(args.get("CommandLine")) or ""
            cursor.launched.append(_Launched("shell", cmd.strip(), args.get("IsDaemon") is True))
        elif name == "schedule":
            hint = nonempty_string(args.get("CronExpression")) or nonempty_string(args.get("Prompt")) or ""
            cursor.launched.append(_Launched("task", hint, args.get("IsDaemon") is True))
        elif name == "run_workflow":
            desc = nonempty_string(args.get("Description")) or ""
            cursor.launched.append(_Launched("agent", desc, False))
    content = record.get("content")
    at = iso_seconds(record.get("created_at")) or now
    if kind == "GENERIC" and cursor.asking:
        cursor.asking_remaining -= 1
        answered = isinstance(content, str) and (content.startswith("A1:") or "\nA1:" in content)
        if cursor.asking_remaining <= 0 or record.get("status") == "CANCELED" or answered:
            cursor.asking = False
            cursor.asking_remaining = 0
    if not isinstance(content, str):
        return
    if kind == "GENERIC" and (started := _TASK_STARTED.search(content)):
        command_match = _TASK_COMMAND.search(content)
        command = command_match[1].strip() if command_match else started[1]
        full_match = _TASK_DESC_FULL.search(content)
        match_desc = full_match[1].strip() if full_match else command
        task_kind, is_daemon, one_shot_timer = _match_launched(cursor.launched, match_desc)
        cursor.tasks[started[1]] = AgyTask(started[1], command, now, kind=task_kind, is_daemon=is_daemon,
                                           one_shot_timer=one_shot_timer)
        cursor.runs.start(started[1], task_kind, command, at)
    elif kind == "GENERIC" and _SUBAGENT_CREATED in content:
        try:
            created = json.loads(content[content.index("{", content.index(_SUBAGENT_CREATED)):content.rindex("}") + 1])
        except ValueError:
            return
        conversation = nonempty_string(created.get("conversationId")) if isinstance(created, dict) else None
        if conversation is not None:
            prompt, role = cursor.asked.pop(0) if cursor.asked else ("Subagent", None)
            cursor.subagents[conversation] = AgySubagent(conversation, prompt, role)
    elif kind == "GENERIC" and record.get("status") == "DONE":
        for cancelled in _TASK_CANCELLED.findall(content):
            cursor.tasks.pop(cancelled, None)
            cursor.runs.change(cancelled, "stopped", at)
    elif kind == "SYSTEM_MESSAGE":
        for sender, said in _MESSAGE_SENDER.findall(content):
            if (task := cursor.tasks.get(sender)) is not None and (
                task.one_shot_timer
                or ((done := _TASK_MESSAGE_DONE.match(said)) is not None and done[1] == sender)
            ):
                del cursor.tasks[sender]
                cursor.runs.change(sender, _outcome(said, content), at)


def _outcome(said: str, content: str) -> JobState:
    """How a task its message ends came out: by the command's exit code, when the message gives one."""
    if re.match(r'^Task id "[^"]+" was cancell?ed\b', said):
        return "stopped"
    code = _EXIT_CODE.search(content)
    return "failed" if code is not None and int(code[1]) != 0 else "done"


# -- the turn state the engine holds ---------------------------------------------------------------------
# How long Antigravity's status line can take to count a command after it went to the background: agy 1.5.18 took
# about two seconds (docs/research/2026-11-26-antigravity-background-work.md).
AGY_COUNT_LAG_SECONDS = 5.0
# How long before a turn's first model call its prompt can have been written, when nothing says when the last turn ended.
AGY_PROMPT_LAG_SECONDS = 5.0
# Antigravity's status line runs on the same change of state as its hooks and can land after them.
STATUSLINE_RULES = EvidenceRules(settle_window=True)
# Sentinel task_ids for status-line / Stop(fullyIdle=False) fallback jobs that hold the turn when the transcript has
# not yet named the task or subagent.
AGY_FALLBACK_TASK = "__agy_background__"
AGY_STATUSLINE_SUBAGENT_PREFIX = "__agy_subagent__:"


@dataclass(slots=True)
class AgyTurn:
    """What AiTerm keeps of an Antigravity turn beside the engine's (`Turn.adapter`), forgotten with it.

    Antigravity's status line counts background tasks (`task_count`) and lists running subagents, while the
    transcript names each task (and whether it is `IsDaemon: true`). `ended_before` is the watermark before
    which a zero count ended every task seen; `stop_fully_idle` and `stop_at` record the latest explicit
    Stop's verdict; `stop_awaiting_work` is True only while an explicit Stop(fullyIdle=False) (or unreadable
    missed-Stop read) is still waiting for its first non-daemon task to appear in the transcript."""
    tasks: tuple[AgyTask, ...] = ()
    ended_before: float = float("-inf")
    task_count: int = 0
    statusline_subagents: tuple[str, ...] = ()
    stop_fully_idle: bool | None = None
    stop_at: float = float("-inf")
    stop_awaiting_work: bool = False
    read_failed: bool = False
    asking: bool = False
    transcript_read: bool = False
    read_started_at: float = float("-inf")
    # The prompt its posts last named, and when the turn before the current one ended: a post repeats the last prompt on a
    # turn a finished command started, so a repeated one is told apart by the transcript (`begun`, `settle_origin`).
    said: str | None = None
    turn_after: float | None = None


def agy_turn(turn: Turn) -> AgyTurn:
    """What AiTerm keeps of the turn for Antigravity, made with the turn's first use of it."""
    if not isinstance(turn.adapter, AgyTurn):
        turn.adapter = AgyTurn()
    return turn.adapter


def _live_tasks(agy: AgyTurn) -> tuple[list[AgyTask], list[AgyTask]]:
    """Live transcript tasks partitioned into (non_daemon, daemon)."""
    live = [t for t in agy.tasks if t.seen_at > agy.ended_before]
    return [t for t in live if not t.is_daemon], [t for t in live if t.is_daemon]


class AgyTurns(TurnState):
    """What the status engine holds for Antigravity: each tab's process corroboration, and each turn's work."""

    def __init__(self, engine: StatusEngine) -> None:
        super().__init__(engine)
        # The tab's own conversation as last reported by its interactive `/statusline/agy` TUI. Cleared only on
        # process exit/replace or close (never on a conversation switch, which updates it).
        self._statusline_conv: dict[str, str] = {}
        # Antigravity tabs whose live process has been corroborated by a direct `/statusline/agy` state reading
        # (never by a hook alone, since nested `agy -p` / workflow child hooks share the parent's tab id).
        self._state_known: set[str] = set()
        # Antigravity tabs whose newly observed/restarted process has not yet sent `/statusline/agy`.
        self._awaiting_statusline: set[str] = set()

    # -- the engine's hooks ----------------------------------------------------------------------------
    def admits_session_start(self, session_id: str, ev: HookEvent) -> bool:
        return not self.awaiting_statusline(session_id)

    def event_landing(self, session_id: str, ev: HookEvent, turn: Turn) -> bool:
        agy = agy_turn(turn)
        if ev.kind == "working":
            agy.stop_fully_idle = None
            agy.stop_at = float("-inf")
            agy.stop_awaiting_work = False
            agy.read_failed = False
            agy.asking = False
        elif ev.explicit:
            if self.awaiting_statusline(session_id):
                s = self.engine.reg.get(session_id)
                if turn.children or s is None or s.state != "working":
                    return False
            else:
                agy.stop_fully_idle = None if ev.more_work is None else not ev.more_work
                agy.stop_at = turn.hook_at
                agy.stop_awaiting_work = False
                agy.asking = False
                if ev.more_work is False:
                    agy.read_failed = False
        return True

    def work_noted(self, session_id: str, ev: HookEvent, turn: Turn, work: tuple[BackgroundJob, ...] | None) -> None:
        if (not self.awaiting_statusline(session_id) and ev.explicit and ev.more_work is True
                and not work and not turn.children):
            agy_turn(turn).stop_awaiting_work = True

    def state_landed(self, session_id: str) -> bool:
        return self.reconcile_stop_work(session_id)

    def status_working(self, session_id: str, turn: Turn) -> None:
        agy = agy_turn(turn)
        agy.stop_fully_idle = None
        agy.stop_awaiting_work = False
        agy.read_failed = False
        agy.asking = False

    def settle_ready(self, session_id: str, held: Evidence, turn: Turn | None) -> bool:
        # A held idle reading of a tab with a transcript waits until a transcript read started at or after the
        # packet arrived.
        s = self.engine.reg.get(session_id)
        return not (s is not None and held.state == "done" and s.transcript is not None
                    and (turn is None or agy_turn(turn).read_started_at < held.at))

    def settled_state(self, session_id: str, state: State) -> State:
        return "needsInput" if state == "done" and self.asking(session_id) else state

    def process_refusal(self, session_id: str) -> str | None:
        # Nested `agy -p` and workflow children post hooks with their parent's tab id: only the tab's own status line
        # says its process is the TUI that will read what is typed.
        return None if self.state_known(session_id) else "Antigravity has not yet reported its status line"

    def exited(self, session_id: str) -> None:
        self._forget_process(session_id)

    def forget(self, session_id: str) -> None:
        self._forget_process(session_id)

    def _forget_process(self, session_id: str) -> None:
        self._statusline_conv.pop(session_id, None)
        self._state_known.discard(session_id)
        self._awaiting_statusline.discard(session_id)

    # -- the process -----------------------------------------------------------------------------------
    def process_changed(self, session_id: str) -> None:
        """Forgets per-process Antigravity identity and corroboration when a tab's process starts or is replaced."""
        self._statusline_conv.pop(session_id, None)
        self._state_known.discard(session_id)
        if (s := self.engine.reg.get(session_id)) is not None and s.agent == "agy":
            self._awaiting_statusline.add(session_id)
        else:
            self._awaiting_statusline.discard(session_id)

    def mark_state_known(self, session_id: str) -> list[str]:
        """Marks an Antigravity process corroborated by a direct `/statusline/agy` state reading.
        If the newly observed/replacement process inherited a stale `done` from the previous process in the tab,
        resets it to `idle` so the new process's `working`/`needsInput` reading is accepted."""
        reg = self.engine.reg
        was_awaiting = session_id in self._awaiting_statusline
        self._state_known.add(session_id)
        self._awaiting_statusline.discard(session_id)
        if was_awaiting:
            if (turn := self.engine.turn(session_id)) is not None:
                # A hook from before corroboration (e.g. a nested child's) must not hold the parent's first status line.
                turn.hook_at = float("-inf")
            if (s := reg.get(session_id)) is not None and s.state == "done":
                return [session_id] if reg.set_state(session_id, "idle") else []
        return []

    def state_known(self, session_id: str) -> bool:
        """Whether this Antigravity process has supplied direct `/statusline/agy` state evidence."""
        return session_id in self._state_known

    def awaiting_statusline(self, session_id: str) -> bool:
        """Whether a newly observed Antigravity process has not yet supplied its own `/statusline/agy` reading."""
        return session_id in self._awaiting_statusline

    def asking(self, session_id: str) -> bool:
        """Whether the tab's Antigravity transcript currently has an unanswered `ask_question` call."""
        turn = self.engine.turn(session_id)
        return turn is not None and agy_turn(turn).asking and agy_turn(turn).stop_fully_idle is None

    def statusline_conversation(self, session_id: str) -> str | None:
        return self._statusline_conv.get(session_id)

    def tab_busy(self, session_id: str) -> bool:
        """Whether an agy tab currently has active foreground or background work."""
        s = self.engine.reg.get(session_id)
        if s is None:
            return False
        if s.state in ("working", "needsInput") or bool(s.stop_work):
            return True
        turn = self.engine.turn(session_id)
        if turn is None:
            return False
        agy = agy_turn(turn)
        return bool(turn.children) or any(
            t.seen_at > agy.ended_before and not t.is_daemon for t in agy.tasks
        )

    def apply_statusline_identity(self, session_id: str, conversation: str | None,
                                  transcript: str | None) -> list[str]:
        """Applies the interactive `/statusline/agy` TUI's authoritative `conversation_id` and derived CLI transcript.
        Switching away from a previously bound conversation (/clear, /resume) resets the turn, clears old stop_work
        and stopped_on, and replaces the transcript unconditionally so a tick before SessionStart never reads the old
        transcript. First bind on an unbound tab preserves any counted children."""
        engine, reg = self.engine, self.engine.reg
        s = reg.get(session_id)
        if s is None or not conversation:
            return []
        self._statusline_conv[session_id] = conversation
        changed: list[str] = []
        previous = s.conversation_id
        if previous != conversation:
            if previous is not None:
                engine.reset_turn(session_id)
                if reg.set_stop_work(session_id, ()):
                    changed.append(session_id)
                if reg.set_stopped_on(session_id, None):
                    changed.append(session_id)
                if reg.set_state(session_id, "idle"):
                    changed.append(session_id)
                reg.set_transcript(session_id, transcript, replace=True)
            else:
                if s.transcript is None and transcript is not None:
                    reg.set_transcript(session_id, transcript)
                if (turn := engine.turn(session_id)) is not None:
                    for child in turn.children.values():
                        if child.conversation is None:
                            child.conversation = conversation
            changed += engine.apply_metadata(session_id, conversation=conversation)
            if previous is None and engine.show_children(session_id):
                changed.append(session_id)
        elif s.transcript is None and transcript is not None:
            reg.set_transcript(session_id, transcript)
        if s.transcript is not None:
            engine.ensure_turn(session_id)
        return list(dict.fromkeys(changed))

    # -- what began the turn ---------------------------------------------------------------------------
    def begun(self, session_id: str, said: str | None) -> TurnStart | None:
        """The turn a model call begins, read before the call is applied: None within a turn already under way. A prompt
        other than the last one began it; the same one, or the first seen of a conversation already going, may not have."""
        s = self.engine.reg.get(session_id)
        if s is None or not said:
            return None
        agy = agy_turn(self.engine.ensure_turn(session_id))
        last, agy.said = agy.said, said
        if said == last and s.turn is not None and s.state in ("working", "needsInput"):
            return None
        agy.turn_after = agy.stop_at if agy.stop_at > float("-inf") else None
        return TurnStart("prompt", said) if last is not None and said != last else TurnStart(None)

    def settle_origin(self, session_id: str, agy: AgyTurn, reading: AgyReading) -> bool:
        """Says what began a turn its posts could not tell, once the transcript reaches it: a prompt written since the
        turn before it ended, or none. The transcript's times are whole seconds, rounded down."""
        s = self.engine.reg.get(session_id)
        if s is None or s.turn is None or s.turn.by is not None:
            return False
        after = agy.turn_after if agy.turn_after is not None else s.turn.at - AGY_PROMPT_LAG_SECONDS
        if reading.prompted_at + 1 > after:
            return self.engine.settle_turn(session_id, "prompt", agy.said)
        return reading.written_at + 1 > s.turn.at and self.engine.settle_turn(session_id, "continued", None)

    # -- the turn's work -------------------------------------------------------------------------------
    def mark_missed_stop_unreadable(self, session_id: str) -> None:
        """Records that a direct missed-Stop status-line transition could not read the transcript in time, so
        ended-turn reconciliation holds a fallback until a later tick reads it."""
        if self.engine.reg.get(session_id) is None:
            return
        agy_turn(self.engine.ensure_turn(session_id)).read_failed = True

    def reconcile_stop_work(self, session_id: str) -> bool:
        """Unifies `stop_work` for an ended Antigravity turn across `Stop(fullyIdle=False)`, tick transcript reads,
        status-line adoption, and missed `Stop` transitions. Returns whether `stop_work` changed."""
        reg = self.engine.reg
        s, turn = reg.get(session_id), self.engine.turn(session_id)
        if s is None or s.agent != "agy" or turn is None or s.state not in ("idle", "done"):
            return False
        agy = agy_turn(turn)
        if agy.stop_fully_idle is True:
            return reg.set_stop_work(session_id, ())
        non_daemon, daemons = _live_tasks(agy)
        counted_subagents = [job for job in s.stop_work if job.agent_id is not None and job.agent_id in turn.children]
        jobs: list[BackgroundJob] = [BackgroundJob(t.kind, t.command, task_id=t.task_id) for t in non_daemon] + counted_subagents
        if non_daemon or turn.children:
            agy.stop_awaiting_work = False
        if not non_daemon:
            if agy.stop_fully_idle is False:
                if (agy.stop_awaiting_work and not turn.children) or agy.task_count > len(daemons):
                    jobs.append(BackgroundJob("task", "Background task", task_id=AGY_FALLBACK_TASK))
            else:
                # Adoption or missed-Stop floor (`stop_fully_idle is None`).
                if agy.task_count > len(daemons) or (agy.read_failed and not agy.statusline_subagents):
                    jobs.append(BackgroundJob("task", "Background task", task_id=AGY_FALLBACK_TASK))
        if not turn.children and agy.statusline_subagents:
            jobs += [BackgroundJob("subagent", label, task_id=f"{AGY_STATUSLINE_SUBAGENT_PREFIX}{i}")
                     for i, label in enumerate(agy.statusline_subagents)]
        return reg.set_stop_work(session_id, tuple(jobs))

    def apply_task_count(self, session_id: str, count: int) -> list[str]:
        """Backward-compatible wrapper for status-line task counts without subagent lists."""
        return self.apply_statusline_work(session_id, count, None)

    def apply_statusline_work(self, session_id: str, count: int | None,
                              running_subagents: tuple[str, ...] | None) -> list[str]:
        """Applies Antigravity status-line background work (`task_count` and running `subagents`).
        Creates a turn on adoption when work is reported, updates the zero-count watermark, releases post-lag
        fallback holds, and reconciles ended-turn `stop_work`."""
        engine = self.engine
        s = engine.reg.get(session_id)
        if s is None or (count is None and running_subagents is None):
            return []
        turn = engine.turn(session_id)
        if turn is None:
            if not (count and count > 0) and not running_subagents:
                return []
            turn = engine.ensure_turn(session_id)
        agy = agy_turn(turn)
        now = engine.now()
        if count is not None:
            agy.task_count = count
            if count == 0:
                agy.ended_before = max(agy.ended_before, now - AGY_COUNT_LAG_SECONDS)
        if running_subagents is not None:
            agy.statusline_subagents = running_subagents
        released_children: list[str] = []
        if running_subagents == () and s.agent == "agy" and turn.children:
            for child_id, child in list(turn.children.items()):
                if now - child.started_at > AGY_COUNT_LAG_SECONDS:
                    released_children += engine.end_subagent(session_id, child_id)
        _, daemons = _live_tasks(agy)
        if (agy.stop_awaiting_work and agy.task_count <= len(daemons)
                and not agy.statusline_subagents and now - agy.stop_at > AGY_COUNT_LAG_SECONDS):
            agy.stop_awaiting_work = False
        changed = self._prune_ended_shells(session_id)
        changed = self.reconcile_stop_work(session_id) or changed
        return list(dict.fromkeys(released_children + ([session_id] if changed else [])))

    def _prune_ended_shells(self, session_id: str) -> bool:
        """Drops Antigravity tasks whose `seen_at` fell behind `ended_before` from `shown_shells`."""
        reg = self.engine.reg
        s, turn = reg.get(session_id), self.engine.turn(session_id)
        if s is None or turn is None or not s.shown_shells:
            return False
        agy = agy_turn(turn)
        running = {task.task_id for task in agy.tasks if task.seen_at > agy.ended_before}
        return reg.set_shown_shells(session_id, tuple(job for job in s.shown_shells if job.task_id in running))

    def running_commands(self, session_id: str, reading: AgyReading) -> tuple[BackgroundJob, ...]:
        """All live background tasks an Antigravity transcript reading lists (for `shown_shells`), including
        display-only `IsDaemon: true` tasks."""
        agy = agy_turn(self.engine.ensure_turn(session_id))
        agy.tasks = reading.tasks
        agy.transcript_read = True
        return tuple(BackgroundJob(task.kind, task.command, task_id=task.task_id)
                     for task in reading.tasks if task.seen_at > agy.ended_before)

    @staticmethod
    def known_runs(agy: AgyTurn, reading: AgyReading) -> tuple[JobRun, ...]:
        """The transcript's runs, with those a later count of none ended, which it never recorded."""
        gone = {task.task_id for task in reading.tasks if task.seen_at <= agy.ended_before}
        return tuple(replace(run, changes=(*run.changes, ("ended", max(agy.ended_before, run.started_at))))
                     if run.live and run.id in gone else run for run in reading.runs)

    def stop_work(self, session_id: str, reading: AgyReading) -> tuple[BackgroundJob, ...]:
        """What an Antigravity Stop that says work still runs (`fullyIdle: false`) waits on: the transcript's
        non-daemon running tasks, then its subagents, each by the prompt it was given and its role. Only a subagent
        the engine still counts holds anything (StatusEngine._apply_event)."""
        agy = agy_turn(self.engine.ensure_turn(session_id))
        agy.tasks = reading.tasks
        agy.transcript_read = True
        non_daemon, _ = _live_tasks(agy)
        return tuple(BackgroundJob(task.kind, task.command, task_id=task.task_id) for task in non_daemon) + tuple(
            BackgroundJob("subagent", child.prompt, child.conversation, display_label=child.role)
            for child in reading.subagents)

    def apply_reading(self, session_id: str, reading: AgyReading | None, *,
                      read_at: float | None = None) -> list[str]:
        """Refreshes an Antigravity tab's shown tasks from its transcript, reconciles ended-turn `stop_work`
        (promoting newly flushed non-daemon tasks and dropping ended ones), surfaces unanswered `ask_question`
        prompts as `needsInput`, and names counted subagents by role."""
        engine, reg = self.engine, self.engine.reg
        session = reg.get(session_id)
        if session is None or session.agent != "agy":
            return []
        turn = engine.ensure_turn(session_id)
        agy = agy_turn(turn)
        agy.read_started_at = max(agy.read_started_at, engine.now() if read_at is None else read_at)
        if reading is None:
            if session.state in ("working", "needsInput") or engine.held(session_id):
                agy.read_failed = True
            changed = reg.set_shown_shells(session_id, None)
            changed = self.reconcile_stop_work(session_id) or changed
            return [session_id] if engine.show_children(session_id) or changed else []
        agy.read_failed = False
        agy.asking = reading.asking
        shells = self.running_commands(session_id, reading)
        changed = reg.set_shown_shells(session_id, shells)
        changed = bool(engine.apply_job_runs(session_id, self.known_runs(agy, reading))) or changed
        changed = self.settle_origin(session_id, agy, reading) or changed
        if reading.asking and agy.stop_fully_idle is None:
            engine.drop_held(session_id)
            changed = reg.set_state(session_id, "needsInput") or changed
        changed = self.reconcile_stop_work(session_id) or changed
        for child in reading.subagents:
            if (counted := turn.children.get(child.conversation)) is not None and child.role:
                counted.display_label = child.role
        return [session_id] if engine.show_children(session_id) or changed else []


def turns(status: StatusEngine) -> AgyTurns:
    """What `status` holds for Antigravity."""
    state = status.turn_state("agy")
    assert isinstance(state, AgyTurns)
    return state


def trust_screens(status: StatusEngine, sessions: list[SessionInfo]) -> list[str]:
    """The Antigravity tabs whose screen may show its folder-trust dialog: a process that has not
    named its conversation yet, while its row is idle, and any tab the dialog holds now, to see it close."""
    return [s.session_id for s in sessions if s.agent == "agy" and s.job_pid and (
        (s.conversation_id is None and s.state == "idle") or status.showing_trust_prompt(s.session_id))]


def background_plan(status: StatusEngine, reader: AgyTranscripts,
                    sessions: list[SessionInfo]) -> corroboration.ReadPlan[dict[str, AgyReading | None]]:
    """Each Antigravity tab's background commands and subagents, from its own conversation's transcript, on every
    tick, its turn working or ended: a command shows while it runs, and leaves once its end is written there."""
    paths = {s.session_id: s.transcript for s in sessions
             if s.agent == "agy" and s.transcript and status.turn(s.session_id) is not None}
    keys = {sid: corroboration.SessionKey.capture(s, s.transcript) for s in sessions if (sid := s.session_id) in paths}
    started_at = status.now()

    def read() -> dict[str, AgyReading | None]:
        readings = reader.read_all(set(paths.values()))
        return {sid: readings.get(path) for sid, path in paths.items()}

    def apply(readings: dict[str, AgyReading | None]) -> list[str]:
        return [changed for sid, reading in readings.items()
                for changed in turns(status).apply_reading(sid, reading, read_at=started_at)]

    return corroboration.ReadPlan("the Antigravity background read", read, dict.fromkeys(paths), apply, keys,
                                  lambda s: corroboration.SessionKey.capture(s, s.transcript))


@dataclass(frozen=True, slots=True)
class _StatuslineRead:
    """The transcript read before a status line that says done was applied (`AgyAdapter.prepare_statusline`): what it
    read, None when it could not, and from where."""
    reading: AgyReading | None
    path: str


class AgyAdapter(Adapter):
    """Antigravity, as AiTerm drives it."""
    harness = HARNESS_BY_AGENT["agy"]
    # A shell that execs Antigravity on its own process starts a new turn, and its process awaits its status line.
    resets_on_reclassification = True
    turn_state = AgyTurns

    def __init__(self, context: AdapterContext) -> None:
        super().__init__(context)
        # Shared by the hook router's Stop read and the tick's, which carries on from where a Stop's read stopped. On
        # the engine's wall clock, which a task's `seen_at` is read on.
        self.transcripts = AgyTranscripts(lambda: context.status.now())

    @staticmethod
    def parse_hook(body: dict[str, Any]) -> HookEvent | None:
        return parse_agy_hook(body)

    @staticmethod
    def parse_statusline(body: dict[str, Any], now: int) -> StatusLine:
        return parse_agy_statusline(body, now)

    @staticmethod
    def parse_reported_usage(reading: Any, now: int) -> Usage | None:
        return parse_agy_usage_command(reading, now)

    def process_changed(self, session_id: str, old: AgentKind | None, new: AgentKind, new_process: bool,
                        since: float) -> None:
        if new_process or (old is not None and old != new and self.harness.agent in (old, new)):
            turns(self.context.status).process_changed(session_id)

    def trust_screens(self, sessions: list[SessionInfo]) -> list[str]:
        return trust_screens(self.context.status, sessions)

    def tick_reads(self, phase: TickPhase, sessions: list[SessionInfo]) -> tuple[TickRead, ...]:
        if phase == "transcript work":
            return (TickRead("reading Antigravity background work",
                             lambda: background_plan(self.context.status, self.transcripts, sessions)),)
        return ()

    # -- posts -----------------------------------------------------------------------------------------
    def post_role(self, session_id: str, tab: SessionInfo | None, ev: HookEvent) -> PostRole:
        status = self.context.status
        return classify_agy_post(
            ev,
            tab.conversation_id if tab is not None else None,
            statusline_conversation=turns(status).statusline_conversation(session_id),
            tab_busy=turns(status).tab_busy(session_id),
            known_children=status.child_ids(session_id),
        )

    async def apply_child_post(self, session_id: str, ev: HookEvent) -> list[str]:
        """An Antigravity subagent's post, from its parent's tab (is_subagent_post): a child of the tab's turn, never
        the tab's own conversation or state. It counts from its start or any model call, and ends with a Stop that
        leaves nothing of its own running; one that does (`fullyIdle: false`) keeps it counted."""
        status = self.context.status
        child = ev.session_id
        if ev.kind in ("sessionStart", "working"):
            return [] if child in status.child_ids(session_id) else status.subagent_started(session_id, child)
        if ev.explicit and ev.more_work is False:
            changed: list[str] = []
            turn = status.turn(session_id)
            tab = status.reg.get(session_id)
            if (tab is not None and tab.transcript is not None and turn is not None
                    and turn.deferred_done and child in turn.children and len(turn.children) == 1):
                if (reading := await self.read_transcript(tab.transcript)) is not None:
                    changed += turns(status).apply_reading(session_id, reading)
                else:
                    turns(status).mark_missed_stop_unreadable(session_id)
            changed += status.subagent_stopped(session_id, child)
            return list(dict.fromkeys(changed))
        return []

    async def prepare_statusline(self, session_id: str, tab: SessionInfo | None, ev: HookEvent,
                                 tick_state: TickState | None) -> StatuslinePrep:
        # Before a direct (non-held) missed-Stop transition from working/needsInput to done -- or on the first
        # corroborated status line of an adopted/restarted agy tab -- read the transcript off-loop BEFORE
        # marking the process corroborated or applying its metadata/state, so a concurrent `window.close`
        # or snapshot during the await never observes an idle corroborated tab while an unanswered
        # `ask_question` or background task is still being checked.
        status = self.context.status
        if tick_state != "done" or tab is None:
            return StatuslinePrep()
        was_known = turns(status).state_known(session_id)
        same_or_first = (tab.conversation_id is None or ev.session_id is None
                         or tab.conversation_id == ev.session_id)
        read_path = tab.transcript if (same_or_first and tab.transcript is not None) else ev.transcript
        turn = status.turn(session_id)
        outside_settle = turn is None or status.now() - turn.hook_at >= STATUSLINE_SETTLE_SECONDS
        needs_fresh_read = (
            same_or_first and read_path is not None and (
                (tab.state in ("working", "needsInput") and outside_settle)
                or (not was_known and (turn is None or not agy_turn(turn).transcript_read))
            )
        )
        if not needs_fresh_read or read_path is None:
            return StatuslinePrep()
        pre_pid = tab.job_pid
        reading = await self.read_transcript(read_path)
        tab = status.reg.get(session_id)
        if tab is None or tab.agent != self.harness.agent or tab.job_pid != pre_pid:
            return StatuslinePrep(dropped=True)
        return StatuslinePrep(native=_StatuslineRead(reading, read_path))

    def statusline_identity(self, session_id: str, ev: HookEvent, tick_state: TickState | None) -> list[str]:
        status = self.context.status
        if tick_state is not None or turns(status).state_known(session_id):
            return turns(status).apply_statusline_identity(session_id, ev.session_id, ev.transcript)
        return []

    def awaits_statusline(self, session_id: str, tab: SessionInfo | None) -> bool:
        return tab is not None and tab.conversation_id is None and turns(self.context.status).awaiting_statusline(session_id)

    def statusline_context(self, session_id: str, tab: SessionInfo | None, own: bool, tick_state: TickState | None,
                           context_percent: int | None) -> int | None:
        if not turns(self.context.status).state_known(session_id) and (not own or tick_state is None):
            # Startup packets (such as `agent_state: "authenticating"`) or indirect cwd-matched sibling
            # packets report `used_percentage: 0` before this tab's own TUI has reported a usable turn
            # state. Leave `context_percent` unset until corroborated so Swift's `isUncorroboratedAgy`
            # does not treat the tab as ready prematurely.
            return None
        if own and tick_state is not None and context_percent is None and tab is not None and tab.context_percent is None:
            # A healthy agy TUI at its initial blank prompt sends used_percentage=0 with empty conversation_id;
            # keep context_percent populated on any corroborated status-line post so Swift distinguishes a quiet
            # initial agy tab from an uncorroborated restarted process.
            return 0
        return context_percent

    def statusline_state(self, session_id: str, tab: SessionInfo | None, tick_state: TickState,
                         prep: StatuslinePrep, task_count: int | None) -> tuple[list[str], Evidence | None]:
        status = self.context.status
        changed = list(turns(status).mark_state_known(session_id))
        effective: EvidenceState = tick_state
        if tick_state == "done":
            if isinstance(read := prep.native, _StatuslineRead):
                if read.reading is not None:
                    changed += turns(status).apply_reading(session_id, read.reading)
                elif ((tab is not None and tab.state in ("working", "needsInput"))
                      or (task_count or 0) > 0
                      or os.path.exists(read.path)):
                    # Missed-Stop transition, positive task count, or timed-out/unreadable existing transcript
                    # on adoption: hold a fallback until a subsequent tick succeeds. A non-existent transcript
                    # on an adopted post-/clear idle tab with task_count == 0 has no transcript to wait on.
                    turns(status).mark_missed_stop_unreadable(session_id)
            if turns(status).asking(session_id):
                effective = "needsInput"
        return changed, Evidence(effective, status.now(), STATUSLINE_RULES)

    def statusline_work(self, session_id: str, task_count: int | None,
                        running_subagents: tuple[str, ...] | None) -> list[str]:
        return turns(self.context.status).apply_statusline_work(session_id, task_count, running_subagents)

    async def before_event(self, session_id: str, ev: HookEvent) -> HookEvent:
        if ev.kind == "working":
            return replace(ev, turn=turns(self.context.status).begun(session_id, _user_input(ev)))
        # An Antigravity Stop names no work; its transcript says what still runs when the Stop says something does.
        if ev.explicit and ev.more_work is True and ev.transcript:
            if (reading := await self.read_transcript(ev.transcript)) is not None:
                return replace(ev, background_work=turns(self.context.status).stop_work(session_id, reading))
        return ev

    async def read_transcript(self, path: str) -> AgyReading | None:
        """An Antigravity transcript, read off the event loop; None if it cannot be read in AGY_READ_SECONDS."""
        reading = run_detached(lambda: self.transcripts.read(path))
        # A read that outlives the wait still settles; its failure is retrieved here, not reported as unretrieved.
        reading.add_done_callback(lambda done: done.cancelled() or done.exception())
        done, _ = await asyncio.wait({reading}, timeout=AGY_READ_SECONDS)
        if not done or reading.exception() is not None:
            log.warning("reading the Antigravity transcript %s failed or took over %.0f s", path, AGY_READ_SECONDS)
            return None
        return reading.result()

