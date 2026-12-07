"""What the daemon knows of Antigravity (`agy`): the payload its `hooks.json` hooks get on stdin,
which AiTerm's hook script posts unchanged, with the tab in X-AiTerm-iTerm-Session.

Its hooks speak first with the first prompt -- SessionStart and PreInvocation arrive together -- so a
tab started without one says nothing until then, and its folder-trust dialog, which comes before any
hook loads, is read from the screen as PI's is."""
from __future__ import annotations

import json
import os
import re
import threading
import time
from collections.abc import Callable, Collection
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, Any, Literal

from .. import corroboration
from ..hook_events import HookEvent, StatusLine, TickState
from ..models import ITERM_SESSION_FIELD, SessionInfo, Transition, Usage, UsageWindow
from ..text import iso_seconds, nonempty_string
from ..usage import clamped_percent, finite_number

if TYPE_CHECKING:
    from ..status import StatusEngine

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
    return HookEvent(
        "agy", AGY_EVENTS[name],
        nonempty_string(p.get("conversationId")),
        nonempty_string(p.get("cwd")),
        iterm_session_id=nonempty_string(p.get(ITERM_SESSION_FIELD)),
        event_name=name,
        transcript=nonempty_string(p.get("transcriptPath")),
        fully_idle=fully if isinstance(fully := p.get("fullyIdle"), bool) else None,
        user_input=said if isinstance(said, str) else None,
    )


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
    if ev.user_input == "" or ev.session_id in known_children:
        return "subagent"
    if statusline_conversation is not None:
        return "own" if ev.session_id == statusline_conversation else "foreign"
    if tab_conversation is None:
        return "own"
    if ev.kind == "sessionStart" and ev.user_input and not tab_busy:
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
    if ev.user_input == "":
        return True
    return tab_conversation is not None and not (ev.kind == "sessionStart" and ev.user_input)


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
        transcript=derive_agy_transcript(conversation, p.get("transcript_path")),
        state=state,
        version=nonempty_string(p.get("version")),
        # agy leaves the count out when it is zero.
        task_count=tasks if isinstance(tasks, int) and not isinstance(tasks, bool) and tasks > 0 else 0,
        running_subagents=_running_subagents(p.get("subagents")),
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


# How agy 1.5.18-1.5.24 writes a task that went to the background, its cancellation/completion, and subagent creation.
_TASK_STARTED = re.compile(r"running as a background task with task id: (\S+)")
_TASK_COMMAND = re.compile(r"^Task Description: (.*)$", re.M)
_TASK_DESC_FULL = re.compile(r"^Task Description: (.*?)(?=\n(?:Task logs are available at:|Log output:)|\Z)", re.M | re.S)
_TASK_CANCELLED = re.compile(r'^Task "(\S+)" cancelled\.$', re.M)
_MESSAGE_SENDER = re.compile(r"\[Message\][^\n]*?\bsender=(\S+)[^\n]*?\bcontent=([^\n]*)")
_TASK_MESSAGE_DONE = re.compile(r'^Task id "([^"]+)" (?:finished|was cancell?ed)\b')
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
            return AgyReading(tuple(cursor.tasks.values()), tuple(cursor.subagents.values()), asking=cursor.asking)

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
    elif kind == "SYSTEM_MESSAGE":
        for sender, said in _MESSAGE_SENDER.findall(content):
            if (task := cursor.tasks.get(sender)) is not None and (
                task.one_shot_timer
                or ((done := _TASK_MESSAGE_DONE.match(said)) is not None and done[1] == sender)
            ):
                del cursor.tasks[sender]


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
                for changed in status.apply_agy_reading(sid, reading, read_at=started_at)]

    return corroboration.ReadPlan("the Antigravity background read", read, dict.fromkeys(paths), apply, keys,
                                  lambda s: corroboration.SessionKey.capture(s, s.transcript))
