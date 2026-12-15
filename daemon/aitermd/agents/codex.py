"""What the daemon knows of Codex: its hook payloads, the spinner in its tab's title, its rollout files
(turn boundaries, context fill, version, account rate limits), and which thread each tab runs. The
rollout reader does blocking file I/O: the service runs it on a worker thread."""
from __future__ import annotations

import contextlib
import json
import logging
import os
import re
import time
from collections.abc import Callable, Iterator
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, Literal, NamedTuple

from .. import corroboration
from ..events import HookEvent
from .hook_payloads import SIMPLE_EVENTS, session_start, simple_event, subagent_event
from ..iterm_port import ItermPort
from ..job_runs import JobRuns
from ..jsonl import JsonlCursor, records_newest_first
from .adapter import Adapter, AdapterContext, McpHook, TickPhase, TickRead, UsageCheck
from ..models import ITERM_SESSION_FIELD, BackgroundJob, JobRun, JobState, RawSession, SessionInfo, Usage
from .harnesses import HARNESS_BY_AGENT
from ..sessions import SessionRegistry
from ..status import Evidence, EvidenceRules, StatusEngine
from ..process_agents import read_process_start
from ..text import iso_seconds, nonempty_string
from ..usage import clamped_percent, finite_number, usage_window

log = logging.getLogger(__name__)

# How long, in minutes, Codex says its five-hour and weekly rate-limit windows are.
FIVE_HOUR_MINS, WEEK_MINS = 300, 10080


# -- hooks ---------------------------------------------------------------------------------------
def parse_codex_hook(p: dict[str, Any]) -> HookEvent | None:
    if not isinstance(p, dict):
        return None
    name = nonempty_string(p.get("hook_event_name"))
    sid, cwd = (nonempty_string(p.get(key)) for key in ("session_id", "cwd"))
    iterm_session_id = nonempty_string(p.get(ITERM_SESSION_FIELD))
    if name == "SessionStart":
        kind, reason = session_start(p)
        return HookEvent("codex", kind, sid, cwd, iterm_session_id=iterm_session_id, reason=reason)
    if name in {"SubagentStart", "SubagentStop"}:
        child = subagent_event(name, p)
        return HookEvent("codex", child[0], sid, cwd, subagent_id=child[1], iterm_session_id=iterm_session_id,
                         subagent_label=nonempty_string(p.get("agent_type"))) if child else None
    if name in SIMPLE_EVENTS:
        fields = simple_event(name, p)
        return HookEvent("codex", fields.pop("kind"), sid, cwd, iterm_session_id=iterm_session_id, **fields)
    return None


# -- the tab title -------------------------------------------------------------------------------
# Codex draws its spinner a moment after UserPromptSubmit: its absence before then does not end a turn.
TITLE_RULES = EvidenceRules(seen_working_first=True)
# A rollout's task boundaries are explicit, like a hook's.
ROLLOUT_RULES = EvidenceRules(boundary=True)


def has_spinner(title: str) -> bool:
    """Whether the title starts with the braille spinner Codex draws while its turn runs."""
    return bool(title) and "⠀" <= title[0] <= "⣿"


def title_evidence(title: str, at: float) -> Evidence:
    """What the tab's title, read at `at`, says of the turn: a spinner, working -- also the reliable
    resume signal after a permission or elicitation answer, which emits no UserPromptSubmit -- and
    none, done."""
    return Evidence("working" if has_spinner(title) else "done", at, TITLE_RULES)


# -- rollout files -------------------------------------------------------------------------------
# How often the whole sessions tree is listed again. In between, only the rollouts last seen to be
# the newest, the tracked threads' own and today's directory are looked at: a new session writes
# under today's date, and a resumed one appends to a rollout already known.
LIST_SECONDS = 30.0
RECENT_KEPT = 8
# What every `token_count` record contains, so a line without it can be skipped unparsed.
_TOKEN_COUNT = b'"token_count"'
# The same for a `session_meta` record, the one that names the Codex version.
_SESSION_META = b'"session_meta"'


# Account usage and thread corroboration share this off-loop name: their reader caches
# are not locked, so an outstanding read must hold back both kinds of work.
CODEX_READ = "the Codex rollout read"
READ_BYTES = 8 * 1024 * 1024
MAX_CHILD_LABELS = 4096
# A turn boundary a rollout records: a task started, or one completed.
Boundary = Literal["working", "done"]


class CodexTerminal(NamedTuple):
    """A background terminal the thread's rollout shows running, and when the rollout first showed it (epoch
    seconds): what the tab's work card lists, once the read proves it began in the tab's current Codex process."""
    job: BackgroundJob
    started_at: float


class CodexReading(NamedTuple):
    context: int | None
    version: str | None
    turn: tuple[Boundary, float] | None
    child_labels: tuple[tuple[str, str], ...] = ()
    # The thread's running background terminals; None when the rollout could not be read.
    terminals: tuple[CodexTerminal, ...] | None = None
    # The same terminals as runs, ended ones included; None on the same terms.
    runs: tuple[JobRun, ...] | None = None
    # When the tab's Codex process started (epoch seconds), read beside the rollout only when it shows terminals;
    # None when unknown or not read.
    process_started: float | None = None
    # The time of the first record read, when a large rollout was read from its tail: a run that started before it may be
    # missing from `runs`. None when the whole rollout was read.
    runs_from: float | None = None


# -- background terminals in a rollout -----------------------------------------------------------
# A command Codex left running past its yield is a background terminal. The rollout never records its start as such:
# what shows it is an exec result that names its `session_id` and no `exit_code` (a code-mode cell's printed result
# object, or a direct call's "Process running with session ID N"), a later `write_stdin` naming the id, or, from 0.174,
# Codex's own list of the thread's command sessions (a `world_state` record's `command_sessions`, `Running`), which
# also shows a process whose cell printed nothing but its id. Its end is the `CommandExecution` item Codex records once
# the process exits, by the same id as `process_id`, or that list's `Exited`. Ids are random in 1,000-99,999 and freed
# on exit, so they are reused.
MAX_TERMINALS = 256
MAX_CELLS = 256
MAX_ENDED = 4096
GENERIC_TERMINAL = "Background terminal"
# Lines that can carry any of it, so every other line stays unparsed: a cell's source or a direct call naming the exec
# tools, a `wait` call, an output naming a running process or a yielded cell, a command's completion.
_TERMINAL_MARKERS = (b"exec_command", b"write_stdin", b'"wait"', b'session_id\\"', b"Script running",
                     b"Process running", b'"CommandExecution"', b'"command_sessions"')
# An output text that is a process id alone, which a cell printed for Codex's command sessions to name (`named`).
_BARE_ID = re.compile(rb'"text":\s*"(?:\s|\\[nrt])*\d{1,9}(?:\s|\\[nrt])*"')
# A printed exec result whose process still runs: Codex serialises `chunk_id`, `wall_time_seconds`, then `exit_code`
# for a process that exited or `session_id` for one that runs.
_RUNNING_RESULT = re.compile(r'\{"chunk_id":\s*"[^"]*",\s*"wall_time_seconds":\s*[-+0-9.eE]+,\s*"session_id":\s*(\d+)\b')
_PROCESS_RUNNING = re.compile(r"^Process running with session ID (\d+)\s*$", re.M)
_CELL_RUNNING = re.compile(r"^Script running with cell ID (\S+)")
_WRITE_STDIN = re.compile(r"write_stdin\(\s*\{[^}]*?\bsession_id[\"']?\s*:\s*(\d+)")
# A call's opening, found in the blanked source, so it is never one written inside a literal.
_CELL_COMMAND = re.compile(r"\bexec_command\s*\(")
_CMD_KEY = re.compile(r"""(?:cmd|"cmd"|'cmd')\s*:""")


@dataclass(slots=True)
class _Cell:
    """A call that can report terminals: a code-mode cell, or a direct `exec_command`/`write_stdin`. `label` is the
    command it launched when that is known exactly; `opened` the completion count when it began."""
    label: str | None
    opened: int
    direct: bool = False


def _literal_spans(source: str) -> list[tuple[int, int]]:
    """Where a cell's source holds string literals and comments, as [start, end) spans: text there is data, never a
    call. A template literal is one span, substitutions included; a regex literal is not told from a division."""
    spans: list[tuple[int, int]] = []
    i, n = 0, len(source)
    while i < n:
        char = source[i]
        if char in "\"'`":
            j = i + 1
            while j < n and source[j] != char and (char == "`" or source[j] != "\n"):
                j += 2 if source[j] == "\\" else 1
            end = min(j + 1, n)
        elif source.startswith("//", i):
            end = n if (j := source.find("\n", i)) < 0 else j
        elif source.startswith("/*", i):
            end = n if (j := source.find("*/", i + 2)) < 0 else j + 2
        else:
            i += 1
            continue
        spans.append((i, end))
        i = end
    return spans


def _code(source: str, spans: list[tuple[int, int]]) -> str:
    """The source with every literal and comment blanked, at the same offsets, except a quoted property key (`"cmd":`,
    `"session_id":`): a key is part of the call, not data."""
    parts, last = [], 0
    for start, end in spans:
        key = source[start] in "\"'" and source[end:].lstrip().startswith(":")
        parts += [source[last:start], source[start:end] if key else " " * (end - start)]
        last = end
    return "".join(parts) + source[last:]


def _skip_space(text: str, at: int) -> int:
    while at < len(text) and text[at].isspace():
        at += 1
    return at


def _cmd_value(code: str, opened: int) -> int | None:
    """Where the `cmd` property's value starts in the object literal opening at `opened`, when it names `cmd` once at
    its own level; None otherwise."""
    depth, found, at = 0, [], opened
    while at < len(code):
        char = code[at]
        if char in "{[(":
            depth += 1
        elif char in "}])":
            depth -= 1
            if depth == 0:
                break
        elif depth == 1 and (key := _CMD_KEY.match(code, at)) is not None and not (
                code[at - 1].isalnum() or code[at - 1] in "_$"):
            found.append(key.end())
            at = key.end()
            continue
        at += 1
    return found[0] if len(found) == 1 else None


def _cell_label(source: str) -> str | None:
    """The command a cell launched, only when it launched exactly one, by one plain string that is the whole `cmd` (a
    double-quoted string, or a template literal with no substitution and no escape), and polled nothing."""
    spans = _literal_spans(source)
    code = _code(source, spans)
    calls = list(_CELL_COMMAND.finditer(code))
    if len(calls) != 1 or "write_stdin" in code:
        return None
    at = _skip_space(source, calls[0].end())
    if source.startswith("{", at):
        if (value := _cmd_value(code, at)) is None:
            return None
        at, closers = _skip_space(source, value), ",}"
    else:
        closers = ")"
    literal = next((source[start:end] for start, end in spans if start == at), None)
    if literal is None or len(literal) < 2 or literal[0] not in "\"`" or literal[-1] != literal[0]:
        return None
    after = code[at + len(literal):].lstrip()
    if not after or after[0] not in closers:
        return None
    if literal[0] == "`":
        command: Any = None if "\\" in literal or "${" in literal else literal[1:-1]
    else:
        try:
            command = json.loads(literal)
        except ValueError:
            return None
    return command if isinstance(command, str) and command.strip() else None


def _job(process: str, label: str | None) -> BackgroundJob:
    """Background terminal `process` as a job, under the id its run has, so the two find each other (`work_items`)."""
    return (BackgroundJob("shell", label, task_id=process) if label is not None
            else BackgroundJob("shell", GENERIC_TERMINAL, task_id=process, display_label=GENERIC_TERMINAL))


def _texts(output: Any) -> list[str]:
    """A tool output's text: one string, or a list of `input_text` items."""
    if isinstance(output, str):
        return [output]
    if isinstance(output, list):
        return [item["text"] for item in output if isinstance(item, dict) and isinstance(item.get("text"), str)]
    return []


@dataclass(slots=True)
class _Terminals:
    """The running background terminals a rollout shows, followed record by record.

    An end cancels only a running report from a cell that was already open when the end was recorded: Codex can record
    a completion just before the cell (or the `wait` that continues it) delivers a result it buffered while the process
    ran. A running report from a cell opened since is a new process under a reused id. A `write_stdin` naming an id
    the rollout has not shown ended infers it still runs; a poll never revives an id that ended. Codex's own command
    sessions say a process runs or exited as they are, so a `Running` one shows, under the command of the cell that
    printed its id when one did (`named`), and an `Exited` one ends. A `Running` id that ended shows again only when a
    cell opened since printed it: a new process under a reused id, as for a running report."""
    running: dict[str, CodexTerminal] = field(default_factory=dict)
    ended: dict[str, int] = field(default_factory=dict)
    cells: dict[str, _Cell] = field(default_factory=dict)
    cell_ids: dict[str, str] = field(default_factory=dict)
    waits: dict[str, str] = field(default_factory=dict)
    completions: int = 0
    # A process id a cell's output printed alone: that cell's command when it is known exactly, and when it opened.
    named: dict[str, tuple[str | None, int]] = field(default_factory=dict)
    runs: JobRuns = field(default_factory=JobRuns)

    def copy(self) -> _Terminals:
        return _Terminals(dict(self.running), dict(self.ended), dict(self.cells), dict(self.cell_ids), dict(self.waits),
                          self.completions, dict(self.named), self.runs.copy())

    def take(self, record: dict[str, Any], payload: dict[str, Any]) -> None:
        at = iso_seconds(record.get("timestamp"))
        kind = payload.get("type")
        call = nonempty_string(payload.get("call_id"))
        if record.get("type") == "world_state":
            self.command_sessions(payload, at)
        elif kind == "item_completed":
            item = payload.get("item")
            if isinstance(item, dict) and item.get("type") == "CommandExecution":
                if (process := _process_id(item.get("process_id"))) is not None:
                    self.end(process, at, _outcome(item))
        elif call is None:
            return
        elif kind == "custom_tool_call" and payload.get("name") == "exec" and isinstance(source := payload.get("input"), str):
            self.cells[call] = _Cell(_cell_label(source), self.completions)
            for poll in _WRITE_STDIN.finditer(_code(source, _literal_spans(source))):
                self.infer(poll.group(1), at)
        elif kind == "function_call":
            self.function_call(call, payload, at)
        elif kind == "custom_tool_call_output":
            self.cell_output(call, self.cells.get(call), _texts(payload.get("output")), at)
        elif kind == "function_call_output":
            if (cell_call := self.waits.pop(call, None)) is not None:
                self.cell_output(cell_call, self.cells.get(cell_call), _texts(payload.get("output")), at)
            elif (cell := self.cells.get(call)) is not None and cell.direct:
                self.cells.pop(call)
                header = "".join(_texts(payload.get("output"))).split("\nOutput:", 1)[0]
                if (match := _PROCESS_RUNNING.search(header)) is not None:
                    self.report(match.group(1), cell, at)
        self.trim()

    def run(self, process: str, label: str | None, at: float) -> None:
        self.running[process] = CodexTerminal(job := _job(process, label), at)
        self.runs.start(process, job.kind, job.text, at)

    def end(self, process: str, at: float | None, outcome: JobState) -> None:
        if at is not None:
            self.runs.change(process, outcome, at)
        self.completions += 1
        self.ended[process] = self.completions
        self.ended[process] = self.ended.pop(process)
        self.running.pop(process, None)

    def command_sessions(self, payload: dict[str, Any], at: float | None) -> None:
        """Codex's own command sessions that changed (`world_state.state.command_sessions.sessions`, by id)."""
        state = payload.get("state")
        listed = state.get("command_sessions") if isinstance(state, dict) else None
        sessions = listed.get("sessions") if isinstance(listed, dict) else None
        for key, entry in sessions.items() if isinstance(sessions, dict) else ():
            if (process := _process_id(key)) is None or not isinstance(entry, dict):
                continue
            status = entry.get("status")
            if status == "Exited":
                # The list gives no exit code; the completion that does can come after it, too late to say more.
                self.end(process, at, "ended")
            elif status == "Running" and at is not None and process not in self.running:
                label, opened = self.named.get(process, (None, None))
                ended = self.ended.get(process)
                if ended is None or (opened is not None and ended <= opened):
                    self.run(process, label, at)

    def function_call(self, call: str, payload: dict[str, Any], at: float | None) -> None:
        name = payload.get("name")
        if name not in ("wait", "exec_command", "write_stdin"):
            return
        try:
            arguments = json.loads(payload.get("arguments") or "")
        except (TypeError, ValueError):
            return
        if not isinstance(arguments, dict):
            return
        if name == "wait":
            if (cell := self.cell_ids.get(str(arguments.get("cell_id")))) is not None:
                self.waits[call] = cell
        elif name == "exec_command":
            command = arguments.get("cmd")
            self.cells[call] = _Cell(command if isinstance(command, str) and command.strip() else None,
                                     self.completions, direct=True)
        else:
            if (process := _process_id(arguments.get("session_id"))) is not None:
                self.infer(process, at)
            self.cells[call] = _Cell(None, self.completions, direct=True)

    def cell_output(self, call: str, cell: _Cell | None, texts: list[str], at: float | None) -> None:
        """A cell's output, or a `wait`'s for it: every running result in it, then the cell closes unless it yielded. An
        id printed alone names the cell's command for Codex's command sessions (`named`)."""
        for text in texts:
            for match in _RUNNING_RESULT.finditer(text):
                self.report(match.group(1), cell, at)
            if cell is not None and (process := _process_id(text.strip())) is not None:
                self.named[process] = (cell.label, cell.opened)
        if texts and (yielded := _CELL_RUNNING.match(texts[0])) is not None:
            self.cell_ids[yielded.group(1)] = call
            self.cell_ids[yielded.group(1)] = self.cell_ids.pop(yielded.group(1))
        else:
            self.cells.pop(call, None)

    def report(self, process: str, cell: _Cell | None, at: float | None) -> None:
        """A result that says `process` runs, from `cell` (None when its cell is unknown)."""
        if at is None or process in self.running:
            return
        ended = self.ended.get(process)
        if ended is not None and (cell is None or ended > cell.opened):
            return
        self.run(process, cell.label if cell is not None else None, at)

    def infer(self, process: str, at: float | None) -> None:
        if at is not None and process not in self.running and process not in self.ended:
            self.run(process, None, at)

    def trim(self) -> None:
        for cache, bound in ((self.running, MAX_TERMINALS), (self.ended, MAX_ENDED), (self.cells, MAX_CELLS),
                             (self.cell_ids, MAX_CELLS), (self.waits, MAX_CELLS), (self.named, MAX_CELLS)):
            while len(cache) > bound:
                del cache[next(iter(cache))]


def _outcome(item: dict[str, Any]) -> JobState:
    """How a command Codex recorded as completed ended: by its exit code, when it gives one."""
    code = item.get("exit_code")
    if not isinstance(code, int) or isinstance(code, bool):
        return "failed" if item.get("status") == "failed" else "ended"
    return "done" if code == 0 else "failed"


def _process_id(value: Any) -> str | None:
    text = str(value) if isinstance(value, int) and not isinstance(value, bool) else value
    return text if isinstance(text, str) and text.isdecimal() else None


def _written(line: bytes) -> float | None:
    try:
        record = json.loads(line)
    except ValueError:
        return None
    return iso_seconds(record.get("timestamp")) if isinstance(record, dict) else None


@dataclass(slots=True)
class _RolloutCursor(JsonlCursor):
    version: str | None = None
    turn: tuple[Boundary, float] | None = None
    context: int | None = None
    child_labels: dict[str, str] = field(default_factory=dict)
    terminals: _Terminals = field(default_factory=_Terminals)
    # Whether the first clipped tail line still needs dropping once it is complete.
    clipped: bool = False
    # When the first record of such a tail was written (CodexReading.runs_from).
    read_from: float | None = None

    def running(self) -> tuple[CodexTerminal, ...]:
        return tuple(self.terminals.running.values())

    def consume(self, lines: list[bytes], thread_id: str) -> None:
        for line in lines:
            terminal = any(marker in line for marker in _TERMINAL_MARKERS) or _BARE_ID.search(line) is not None
            if not terminal and not any(marker in line for marker in (
                    _SESSION_META, b'"task_started"', b'"task_complete"', b'"turn_aborted"', b'"SubAgentActivity"',
                    _TOKEN_COUNT)):
                continue
            try:
                record = json.loads(line)
            except ValueError:
                logging.getLogger(__name__).warning("skipping an unparsable Codex rollout line for thread %s", thread_id)
                continue
            if not isinstance(record, dict) or not isinstance(payload := record.get("payload"), dict):
                continue
            if terminal:
                self.terminals.take(record, payload)
            if record.get("type") == "session_meta" and payload.get("id") == thread_id:
                if (version := nonempty_string(payload.get("cli_version"))) is not None:
                    self.version = version
            if record.get("type") != "event_msg":
                continue
            kind = payload.get("type")
            if kind in ("turn_aborted", "task_started", "task_complete"):
                at = iso_seconds(record.get("timestamp"))
                self.turn = (("working" if kind == "task_started" else "done", at)
                             if kind != "turn_aborted" and at is not None else None)
            elif kind == "token_count":
                info = payload.get("info")
                last = info.get("last_token_usage") if isinstance(info, dict) else None
                total = finite_number(last.get("total_tokens")) if isinstance(last, dict) else None
                window = finite_number(info.get("model_context_window")) if isinstance(info, dict) else None
                if total is not None and window is not None and window > 0:
                    if (percent := clamped_percent(total / window * 100)) is not None:
                        self.context = percent
            elif kind == "item_completed" and isinstance(item := payload.get("item"), dict):
                if (item.get("type") == "SubAgentActivity" and item.get("kind") == "started"
                        and (child := nonempty_string(item.get("agent_thread_id")))
                        and (path := nonempty_string(item.get("agent_path")))):
                    label = " ".join(path.rsplit("/", 1)[-1].replace("_", " ").replace("-", " ").split())
                    if label:
                        self.child_labels[child] = label[0].upper() + label[1:]
                        while len(self.child_labels) > MAX_CHILD_LABELS:
                            del self.child_labels[next(iter(self.child_labels))]


def _session_root() -> Path | None:
    # The supervisor resolves the login shell once. An empty value means
    # unknown, while a standalone daemon retains its usual default.
    configured = os.environ.get("AITERM_CODEX_SESSIONS")
    if configured is None:
        return Path.home() / ".codex" / "sessions"
    path = Path(configured)
    return path if path.is_absolute() else None


class CodexSessionFiles:
    def __init__(self, root: Path | None = None, clock: Callable[[], float] = time.monotonic,
                 process_start: Callable[[int], float | None] = read_process_start):
        self.root = root or _session_root()
        self._clock = clock
        # How the start of a tab's Codex process is read (`read_process_start`), and what it said, by pid.
        self.process_start = process_start
        self._process_starts: dict[int, float] = {}
        self._paths: dict[str, Path] = {}
        # Thread id -> when a full listing last failed to find its rollout.
        self._missed: dict[str, float] = {}
        self._listed_at: float | None = None
        self._batch_listing = False
        self._tree: list[Path] | None = None
        self._recent: list[Path] = []
        # Rollout -> the version, turn and context followed from its last read.
        self._rollouts: dict[Path, _RolloutCursor] = {}
        # The rollouts `rate_limits()` last consulted, by (path, mtime), and what they said: the
        # tick asks every two seconds, and a file nobody has written to has nothing new to say.
        self._limits_seen: tuple[tuple[Path, int], ...] | None = None
        self._limits_answer: tuple[dict[str, Any], int | None] | None = None

    def begin_tick(self) -> None:
        """Share any full tree discovery across usage and thread reads in this tick."""
        self._batch_listing, self._tree = True, None

    def retain(self, session_ids: set[str]) -> None:
        """Drops what is cached for threads no tab is running any more."""
        for cache in (self._paths, self._missed):
            for session_id in cache.keys() - session_ids:
                del cache[session_id]
        for path in self._rollouts.keys() - set(self._paths.values()):
            del self._rollouts[path]

    def process_started(self, pid: int) -> float | None:
        """When the Codex process `pid` started, read once for as long as a tab runs it; an unknown start is asked
        again next time."""
        if (known := self._process_starts.get(pid)) is not None:
            return known
        started = self.process_start(pid)
        if started is not None:
            self._process_starts[pid] = started
        return started

    def retain_processes(self, pids: set[int]) -> None:
        """Forgets the starts of processes no tab runs any more: a pid can come back as another process."""
        for pid in self._process_starts.keys() - pids:
            del self._process_starts[pid]

    def reading(self, thread_id: str) -> CodexReading:
        """Follow one rollout for the thread's version, last turn boundary and context fill."""
        try:
            if (path := self._path_for(thread_id)) is None:
                return CodexReading(None, None, None)
            stat = path.stat()
            old = self._rollouts.get(path)
            first = b""
            if old is None or old.rewritten(stat.st_ino, stat.st_size):
                cursor = _RolloutCursor(stat.st_ino)
                if stat.st_size > READ_BYTES:
                    with path.open("rb") as stream:
                        first = stream.readline(READ_BYTES)
                    cursor.offset = stat.st_size - READ_BYTES
                    cursor.clipped = True
            else:
                if old.offset == stat.st_size:
                    return CodexReading(old.context, old.version, old.turn, tuple(old.child_labels.items()), old.running(),
                                        old.terminals.runs.all(), runs_from=old.read_from)
                cursor = replace(old, child_labels=dict(old.child_labels), terminals=old.terminals.copy())
            lines = cursor.read_lines(path, stat.st_size)
        except OSError:
            return CodexReading(None, None, None)
        if first.endswith(b"\n"):
            cursor.consume([first], thread_id)
        if cursor.clipped and lines:
            lines = lines[1:]
            cursor.clipped = False
            cursor.read_from = next((at for line in lines if (at := _written(line)) is not None), None)
        cursor.consume(lines, thread_id)
        self._rollouts[path] = cursor
        return CodexReading(cursor.context, cursor.version, cursor.turn, tuple(cursor.child_labels.items()), cursor.running(),
                            cursor.terminals.runs.all(), runs_from=cursor.read_from)

    def rate_limits(self) -> tuple[dict[str, Any], int | None] | None:
        """The newest `rate_limits` block any Codex session has written, with the record's own
        timestamp (epoch seconds, None if unreadable) as the number's age. Rate limits are
        account-wide, so the most recently written rollout is the truth whichever session AiTerm
        happens to track -- and a Codex run outside AiTerm counts just the same. Only the few
        newest rollouts are consulted: a file without a single such record is read in full, and
        a hundred of them on every tick would not be."""
        newest = self._newest_rollouts(3)
        if newest == self._limits_seen:
            return self._limits_answer
        try:
            answer = self._read_rate_limits([path for path, _ in newest])
        except FileNotFoundError:
            return None
        self._limits_seen, self._limits_answer = newest, answer
        return self._limits_answer

    def _read_rate_limits(self, paths: list[Path]) -> tuple[dict[str, Any], int | None] | None:
        for path in paths:
            for record, payload in self._token_counts(path):
                limits = payload.get("rate_limits")
                if isinstance(limits, dict):
                    return limits, _epoch(record.get("timestamp"))
        return None

    def _newest_rollouts(self, count: int) -> tuple[tuple[Path, int], ...]:
        """The `count` most recently written rollouts with their mtimes, newest first."""
        if self._listed_at is None or self._clock() - self._listed_at >= LIST_SECONDS:
            self._listed_at = self._clock()
            candidates = set(self._list_all())
        else:
            candidates = {*self._recent, *self._paths.values(), *self._list_today()}
        stamped = [(path, mtime) for path in candidates if (mtime := _mtime(path)) is not None]
        stamped.sort(key=lambda item: item[1], reverse=True)
        self._recent = [path for path, _ in stamped[:RECENT_KEPT]]
        return tuple(stamped[:count])

    def _path_for(self, session_id: str) -> Path | None:
        cached = self._paths.get(session_id)
        if cached is not None and cached.is_file():
            return cached
        # A thread whose rollout is nowhere is looked for across the whole tree once per
        # LIST_SECONDS; in between only under today's date, where a new thread's rollout appears.
        missed = self._missed.get(session_id)
        full = missed is None or self._clock() - missed >= LIST_SECONDS
        suffix = f"-{session_id}.jsonl"
        shared_tree = full and self._tree is not None
        matches = [path for path in (self._list_all() if full else self._list_today()) if path.name.endswith(suffix)]
        path = max(matches, key=lambda item: _mtime(item) or -1, default=None)
        if path is None and shared_tree:
            # The shared tree is a snapshot. A new rollout may already exist under today's
            # date, even when the tree was listed earlier in this tick.
            today = [candidate for candidate in self._list_today() if candidate.name.endswith(suffix)]
            path = max(today, key=lambda item: _mtime(item) or -1, default=None)
        if path is None:
            if full:
                self._missed[session_id] = self._clock()
            return None
        self._missed.pop(session_id, None)
        self._paths[session_id] = path
        return path

    def _list_all(self) -> list[Path]:
        if self.root is None:
            return []
        if self._tree is not None:
            return self._tree
        try:
            paths = list(self.root.rglob("rollout-*.jsonl"))
            if self._batch_listing:
                self._tree = paths
            return paths
        except OSError:
            return []

    def _list_today(self) -> list[Path]:
        if self.root is None:
            return []
        days = {datetime.now().strftime("%Y/%m/%d"), datetime.now(UTC).strftime("%Y/%m/%d")}
        found: list[Path] = []
        for day in days:
            with contextlib.suppress(OSError):
                found += (self.root / day).glob("rollout-*.jsonl")
        return found

    @classmethod
    def _token_counts(cls, path: Path) -> Iterator[tuple[dict[str, Any], dict[str, Any]]]:
        """Every `token_count` event of a rollout, newest first, with the record that carries it."""
        # Most of a rollout is messages and tool output: parsing them to find that they are not
        # token counts made a rollout with none cost tens of milliseconds a megabyte.
        for record in records_newest_first(path, None, containing=_TOKEN_COUNT):
            if not isinstance(record, dict) or record.get("type") != "event_msg":
                continue
            payload = record.get("payload")
            if isinstance(payload, dict) and payload.get("type") == "token_count":
                yield record, payload


def _mtime(path: Path) -> int | None:
    try:
        return path.stat().st_mtime_ns
    except OSError:
        return None


def _epoch(timestamp: Any) -> int | None:
    """Codex stamps records in RFC 3339 UTC (`2026-09-22T14:31:09.229Z`)."""
    seconds = iso_seconds(timestamp)
    return int(seconds) if seconds is not None else None


def rollout_evidence(boundary: tuple[Boundary, float]) -> Evidence:
    """What a rollout's last turn boundary says: working from its start, done from its end, at the
    time the record gives."""
    state, at = boundary
    return Evidence(state, at, ROLLOUT_RULES)


def parse_codex_rate_limits(rl: dict[str, Any], updated_at: int) -> Usage:
    """The `rate_limits` block Codex writes into every `token_count` record of its rollout file.
    `primary`/`secondary` are told apart by `window_minutes` (300 → 5h, 10080 → wk); a window of
    unknown length fills 5h first, then wk."""
    five_hour = seven_day = None
    for key in ("primary", "secondary"):
        w = usage_window(rl.get(key), "used_percent")
        if w is None:
            continue
        mins = rl[key].get("window_minutes")
        if mins == WEEK_MINS and not isinstance(mins, bool) and seven_day is None:
            seven_day = w
        elif mins == FIVE_HOUR_MINS and not isinstance(mins, bool) and five_hour is None:
            five_hour = w
        elif five_hour is None:
            five_hour = w
        elif seven_day is None:
            seven_day = w
    return Usage(five_hour, seven_day, None, updated_at)


# -- which thread each tab runs ------------------------------------------------------------------
# Learnt from hooks placed on the tab by evidence, valid only for the process that posted them, and
# kept on the tab's iTerm2 variable so a helper restart recovers it.
CODEX_THREAD_TAG = "aiterm_codex_thread"


@dataclass(slots=True)
class CodexBinding:
    """The Codex thread a tab runs, replaced by every Codex hook placed on the tab by evidence. A
    non-None `pending_generation` leaves the process open until a newer snapshot, because a
    replacement Codex can post before iTerm2 reports its new pid."""
    thread_id: str
    pid: int | None
    pending_generation: int | None


class CodexThreads:
    def __init__(self, registry: SessionRegistry, iterm: ItermPort):
        self.registry, self.iterm = registry, iterm
        self._bindings: dict[str, CodexBinding] = {}
        self._generation = 0
        # The (pid, thread) last written to each tab's tag.
        self._written: dict[str, tuple[int, str]] = {}

    def restore(self, raw: list[RawSession]) -> list[str]:
        """Called after every registry snapshot. Validates every binding, including those of tabs
        no longer running Codex, then binds each Codex tab that has none to the thread its tag saved
        for its current process. Returns the tabs whose conversation the tag supplied."""
        self._generation += 1
        for sid in tuple(self._bindings):
            self._validate(sid)
        restored: list[str] = []
        for r in raw:
            session = self.registry.get(r.session_id)
            if (session is None or session.agent != "codex" or not session.job_pid
                    or r.session_id in self._bindings or (thread := _saved_thread(r, session.job_pid)) is None):
                continue
            self._bindings[r.session_id] = CodexBinding(thread, session.job_pid, None)
            self._written[r.session_id] = (session.job_pid, thread)
            if session.conversation_id is None and self.registry.set_conversation(r.session_id, thread):
                restored.append(r.session_id)
        return restored

    def bind(self, session_id: str, thread: str, ev: HookEvent) -> None:
        """Records the thread a Codex hook placed on the tab by evidence names."""
        if ev.kind in ("subagentStart", "subagentStop"):
            return
        session = self.registry.get(session_id)
        pid = session.job_pid if session else None
        current = self._bindings.get(session_id)
        if ev.explicit:
            # A final hook cannot authorize this thread to follow a future process id. Binding it
            # to the currently observed process makes replacement invalidate it.
            self._bindings[session_id] = CodexBinding(thread, pid, None)
        elif current is None or current.thread_id != thread or ev.reason is not None:
            # A different thread, or an explicit resume of the same thread, may belong to a
            # replacement process whose pid iTerm2 has not reported yet.
            self._bindings[session_id] = CodexBinding(thread, pid, self._generation)

    def thread(self, session_id: str) -> str | None:
        """The tab's thread as the last snapshot and the hooks since left it: pids change only at a
        snapshot, where `restore` validates every binding."""
        binding = self._bindings.get(session_id)
        return binding.thread_id if binding else None

    def forget(self, session_id: str) -> None:
        self._bindings.pop(session_id, None)
        self._written.pop(session_id, None)

    async def remember(self, sessions: list[SessionInfo]) -> None:
        """Keeps each tab's thread on its tag with the process it belongs to, writing only what changed."""
        for captured in sessions:
            if (session := self.registry.get(captured.session_id)) is None:
                continue
            sid, pid = session.session_id, session.job_pid
            if session.agent != "codex" or pid is None or (thread := self.thread(sid)) is None:
                continue
            identity = (pid, thread)
            if self._written.get(sid) == identity:
                continue
            try:
                await self.iterm.set_session_tags(sid, {CODEX_THREAD_TAG: json.dumps({"pid": pid, "thread": thread})})
            except Exception:  # one tab's write must not cost the others'
                log.exception("remembering the Codex thread of session %s failed", sid)
                continue
            self._written[sid] = identity

    def _validate(self, session_id: str) -> None:
        binding = self._bindings[session_id]
        session = self.registry.get(session_id)
        if session is None or session.agent != "codex":
            del self._bindings[session_id]
        elif binding.pending_generation is not None:
            if self._generation > binding.pending_generation:
                binding.pid, binding.pending_generation = session.job_pid, None
        elif session.job_pid != binding.pid:
            del self._bindings[session_id]


def _saved_thread(raw: RawSession, pid: int) -> str | None:
    """The thread the tab's tag saved for process `pid`, if it saved one for that process."""
    try:
        saved = json.loads(raw.user_vars.get(CODEX_THREAD_TAG, ""))
    except (ValueError, TypeError):
        return None
    if (isinstance(saved, dict) and type(saved.get("pid")) is int and saved["pid"] == pid
            and isinstance(thread := saved.get("thread"), str) and thread.strip()):
        return thread
    return None


# -- the tick's read plans -----------------------------------------------------------------------
def tab_threads(threads: CodexThreads, sessions: list[SessionInfo]) -> dict[str, str]:
    """The thread each Codex tab runs, as the snapshot left them: what the rollout plan reads."""
    return {s.session_id: thread for s in sessions if s.agent == "codex" and (thread := threads.thread(s.session_id))}


def current_terminals(reading: CodexReading) -> tuple[BackgroundJob, ...] | None:
    """The terminals a reading shows that the tab's current Codex process started: a resumed thread's rollout still
    holds an earlier process's starts, and a process that died never recorded their ends. An unknown start shows none."""
    if reading.terminals is None:
        return None
    started = reading.process_started
    return tuple(t.job for t in reading.terminals if started is not None and t.started_at >= started)


def current_runs(reading: CodexReading) -> tuple[JobRun, ...] | None:
    """The runs of the tab's current Codex process, as `current_terminals` tells them."""
    if not reading.runs or reading.process_started is None:
        return () if reading.runs == () else None
    return tuple(run for run in reading.runs if run.started_at >= reading.process_started)


def runs_known_from(reading: CodexReading) -> float | None:
    """Since when `current_runs` is complete, when it may not be: a rollout read from its tail does not show what the tab's
    current process started before that. An earlier process's runs ended with it, so a tail that holds all of this one's
    is complete."""
    started = reading.process_started
    return None if reading.runs_from is not None and started is not None and started >= reading.runs_from else reading.runs_from


def rollout_plan(registry: SessionRegistry, status: StatusEngine, threads: CodexThreads, files: CodexSessionFiles,
                 tabs: dict[str, str]) -> corroboration.ReadPlan[dict[str, CodexReading | None]]:
    """Each tab's rollout, by the thread `tabs` names: its context fill, version, last turn boundary and running
    background terminals, and, when it shows terminals, when the tab's Codex process started."""
    captured = dict(tabs)
    pids = {sid: session.job_pid for sid in captured if (session := registry.get(sid)) is not None}
    generations = {sid: status.child_generations(sid) for sid in captured}

    def key(session: SessionInfo) -> corroboration.SessionKey:
        return corroboration.SessionKey.capture(session, threads.thread(session.session_id))

    keys = {sid: corroboration.SessionKey.capture(session, thread) for sid, thread in captured.items()
            if (session := registry.get(sid)) is not None}

    def read() -> dict[str, CodexReading | None]:
        readings: dict[str, CodexReading | None] = {}
        for thread in set(captured.values()):
            try:
                readings[thread] = files.reading(thread)
            except Exception:  # a different thread's file must still be read
                log.exception("reading the Codex rollout of thread %s failed", thread)
                readings[thread] = None
        files.retain(set(captured.values()))
        files.retain_processes({pid for pid in pids.values() if pid is not None})
        found: dict[str, CodexReading | None] = {}
        for sid, thread in captured.items():
            reading = readings[thread]
            if (reading is not None and (reading.terminals or reading.runs or reading.runs_from is not None)
                    and (pid := pids.get(sid)) is not None):
                reading = reading._replace(process_started=files.process_started(pid))
            found[sid] = reading
        return found

    def apply(readings: dict[str, CodexReading | None]) -> list[str]:
        changed: list[str] = []
        for sid, reading in readings.items():
            value = reading or CodexReading(None, None, None)
            registry.set_cli_version(sid, value.version)
            changed += status.apply_metadata(sid, context=value.context, context_conversation=captured[sid])
            if value.turn is not None:
                changed += status.apply_evidence(sid, rollout_evidence(value.turn))
            changed += status.apply_child_labels(sid, value.child_labels, generations[sid])
            if reading is not None:
                changed += status.apply_shown_shells(sid, current_terminals(value))
                changed += status.apply_job_runs(sid, current_runs(value), runs_known_from(value))
        return changed

    return corroboration.ReadPlan(CODEX_READ, read, dict.fromkeys(captured), apply, keys, key)


class CodexAdapter(Adapter):
    """Codex, as AiTerm drives it."""
    harness = HARNESS_BY_AGENT["codex"]
    tab_variables = (CODEX_THREAD_TAG,)
    # Its Stop hook: Codex spawns command hooks in the session's folder, which a finished worktree may have removed by
    # then, while the MCP connection it opened at startup still answers.
    mcp_hooks = (McpHook("post_codex_hook", "Deliver a Codex lifecycle event to the local AiTerm daemon.",
                         HARNESS_BY_AGENT["codex"].hook_route),)

    def __init__(self, context: AdapterContext, threads: CodexThreads | None = None,
                 files: CodexSessionFiles | None = None) -> None:
        super().__init__(context)
        self.threads = threads or CodexThreads(context.registry, context.iterm)
        self.files = files or CodexSessionFiles()
        # The thread each Codex tab runs, as this tick's snapshot left them: what its rollout read goes by.
        self._tabs: dict[str, str] = {}

    @staticmethod
    def parse_hook(body: dict[str, Any]) -> HookEvent | None:
        return parse_codex_hook(body)

    def placed_by_evidence(self, session_id: str, conversation: str, ev: HookEvent) -> None:
        # Only a post placed by evidence says which thread the tab runs: a pin or the directory can name a sibling.
        self.threads.bind(session_id, conversation, ev)

    def restore(self, raw: list[RawSession]) -> list[str]:
        return self.threads.restore(raw)

    def tick_started(self) -> None:
        self.files.begin_tick()

    def usage_check(self) -> UsageCheck[Any]:
        # Codex writes its account rate limits into every `token_count` record of its rollout file, so the number
        # arrives the way Claude's does -- as data the agent already emits -- with no subprocess to spawn, time out or
        # kill. Under the rollout read's own name: a rollout without a `token_count` is read to its start, and a stuck
        # read holds both.
        def usage(found: tuple[dict[str, Any], int | None]) -> Usage:
            limits, written_at = found
            return parse_codex_rate_limits(limits, written_at if written_at is not None else int(self.context.clock()))
        return UsageCheck(CODEX_READ, self.files.rate_limits, usage)

    def snapshot_evidence(self, session: SessionInfo, at: float) -> Evidence | None:
        return title_evidence(session.title, at)

    def snapshot_read(self, sessions: list[SessionInfo]) -> None:
        self._tabs = tab_threads(self.threads, sessions)

    def tick_reads(self, phase: TickPhase, sessions: list[SessionInfo]) -> tuple[TickRead, ...]:
        if phase == "turn boundaries":
            tabs = self._tabs
            return (TickRead("reading the Codex rollouts", lambda: self.rollout_plan(tabs)),)
        return ()

    def rollout_plan(self, tabs: dict[str, str]) -> corroboration.ReadPlan[dict[str, CodexReading | None]]:
        """The tick's read of the rollouts of the threads `tabs` names (`rollout_plan`)."""
        return rollout_plan(self.context.registry, self.context.status, self.threads, self.files, tabs)

    async def after_tick(self, sessions: list[SessionInfo]) -> None:
        await self.threads.remember(sessions)

    def forget(self, session_id: str) -> None:
        self.threads.forget(session_id)
