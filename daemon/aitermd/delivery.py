"""Pasting text into an agent's session and submitting it when safe, and
reading off its screen whether a prompt is open that typed text could answer."""
from __future__ import annotations

import asyncio
import functools
import json
import os
import re
import time
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, Any, Literal, NamedTuple

from .iterm_port import ItermPort, ItermUnavailable, TargetNotOwned, TerminalOwner
from .iterm_port import SessionNotFound
from .agents.harnesses import HARNESS_BY_AGENT
from .models import AgentKind, SessionInfo, support_dir, work_items
from .offload import run_detached
from .screens import (PromptKind as PromptKind, _session_prompt,
                      input_text as input_text, open_prompt as open_prompt,
                      shows_input_box as shows_input_box, shows_update_offer as shows_update_offer,
                      strip_invisible)
from .sessions import SessionRegistry

if TYPE_CHECKING:  # keystrokes imports this module's TYPING_QUIET
    from .keystrokes import TypingGuard

# The Operators timings, the same in the app's `OperatorTiming`. Seconds, unless named otherwise.
# Between a bracketed paste and its Enter: sent together, the CLI takes the Enter as part of the
# paste, and it does not submit.
SUBMIT_DELAY = 0.4
# No wake line goes into the operator's session within this of your last key there.
TYPING_QUIET = 10.0
# A message longer than this, in characters, is left in a message file, and the session is sent
# one fixed line telling it to read it.
MESSAGE_FILE_THRESHOLD = 2000
# The gate's deadline, including forwarding: an unanswered shell check denies this invocation.
GATE_TIMEOUT = 200.0
# A second opinion waits for the Oracle (180 s), plus time to forward and save the result.
ASK_ORACLE_TIMEOUT = 200.0
# How long /operator waits for the app to answer other forwarded tool calls.
OPERATOR_REQUEST_TIMEOUT = 30.0

# How AiTerm may type into one CLI, from the delivery check it last passed (tools/delivery_check.py):
# `auto` pastes and presses Enter; `pasteOnly` pastes and leaves the Enter to you; `off` types nothing.
DeliveryPolicy = Literal["auto", "pasteOnly", "off"]
# Written by the delivery check; read on every delivery, so a new check needs no daemon restart.
POLICY_PATH = support_dir() / "delivery-policy.json"


class Verdict(NamedTuple):
    """What the delivery check found for one CLI: the policy, and the version it was checked against.
    It vouches for that version's patch releases alone (`verdict_covers`): the Deliverer types into a
    session only while the CLI there reports one of them (SessionInfo.cli_version), so a new minor or
    major version the CLI installed since gets nothing until it is checked again."""
    policy: DeliveryPolicy
    version: str | None


_RELEASE = re.compile(r"(\d+)\.(\d+)\.(\d+)")


def verdict_covers(checked: str | None, installed: str | None) -> bool:
    """Whether a verdict written for version `checked` holds for the `installed` one. Both must be
    plain `major.minor.patch` numbers, as the delivery check writes them (`2.1.301`); a verdict for
    X.Y.Z then holds for every X.Y.W, a later patch or an earlier one, since a patch release does not
    redraw the screens the check read. Another major or minor version gets nothing until it is
    checked again, and so does a version missing on either side or written any other way
    (`2.1`, `2.1.301-beta`, `v2.1.301`). The app's Settings holds a CLI's version to the same rule."""
    if checked is None or installed is None:
        return False
    a, b = _RELEASE.fullmatch(checked), _RELEASE.fullmatch(installed)
    return a is not None and b is not None and (int(a[1]), int(a[2])) == (int(b[1]), int(b[2]))


# A CLI the delivery check has not passed, or passed for no version it named.
NOT_CHECKED = Verdict("off", None)


def _screen_is_readable(agent: AgentKind) -> bool:
    # Prompt markers to refuse on and an input box to recognise the screen by: delivery needs both.
    harness = HARNESS_BY_AGENT[agent]
    return bool(harness.permission_prompt or harness.startup_prompt or harness.menu_prompt) and bool(harness.input_box)


def load_policy(path: Path) -> dict[AgentKind, Verdict]:
    """Every harness's verdict from the delivery check's file: paste-safe and submit-safe is `auto`,
    paste-safe alone `pasteOnly`, and anything else -- a harness the file does not name, a value
    that is not a JSON true, an entry that names no version, a file missing or unreadable -- `off`.
    So is a harness with no prompt markers, whatever the file says: `open_prompt` reads none off its
    screen, and that must not pass for a screen with no prompt open. Delivery fails closed: a CLI
    whose pasted text might act as keys in one of its prompts gets none at all."""
    raw: Any
    try:
        st = path.stat()
        raw = _policy_at(path, (st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size))
    except (OSError, ValueError, RecursionError):  # ValueError: not JSON, or bytes that are not UTF-8
        raw = None
    entries = raw if isinstance(raw, dict) else {}
    verdicts: dict[AgentKind, Verdict] = {}
    for agent in HARNESS_BY_AGENT:
        entry = entries.get(agent)
        version = entry.get("version") if isinstance(entry, dict) else None
        if not isinstance(version, str) or not version or not _screen_is_readable(agent):
            verdicts[agent] = NOT_CHECKED
            continue
        paste = isinstance(entry, dict) and entry.get("pasteSafe") is True
        submit = isinstance(entry, dict) and entry.get("submitSafe") is True
        verdicts[agent] = Verdict("auto" if paste and submit else "pasteOnly" if paste else "off", version)
    return verdicts


@functools.lru_cache(maxsize=1)
def _policy_at(path: Path, stamp: tuple[int, int, int, int]) -> Any:
    # Cache successful reads only; a transient I/O failure must be retried even without a rewrite.
    return json.loads(path.read_text(encoding="utf-8"))


def read_policy() -> dict[AgentKind, Verdict]:
    return load_policy(POLICY_PATH)


# Bracketed paste: what a terminal wraps pasted text in, so the CLI reads it as text, not keys. A
# prompt that opens while it arrives receives a paste rather than shortcut keys.
PASTE_START, PASTE_END = "\x1b[200~", "\x1b[201~"
SUBMIT = "\r"
# Esc: the delivery check uses it to decline Codex's update offer.
ESC = "\x1b"
# What a paste may not carry: every C0 control but tab and newline -- ESC above all, which could end
# the paste early and type the rest as keys -- DEL, and the C1 controls, CSI among them.
_UNPASTEABLE = re.compile("[\x00-\x08\x0b-\x1f\x7f-\x9f]")


def pasteable(text: str) -> str:
    """`text` as it may be pasted: Windows and old Mac line endings as newlines -- a CR is Enter --
    and every control that could act as a key removed."""
    return _UNPASTEABLE.sub("", text.replace("\r\n", "\n").replace("\r", "\n"))


def write_message_file(worktree: str, text: str) -> str:
    """Leaves `text` in the worktree's next `.aiterm/messages/<n>.md` and returns the one line that
    tells the agent to read it: one known string, so the
    delivery check tests exactly what is typed. The folder keeps itself out of git with its own
    `.gitignore`, as `.aiterm/first-prompt.md` is kept out. Numbered on from the highest there, each
    made exclusively, so two tabs of one worktree cannot take the same number. ValueError for a
    worktree that is not a folder; OSError for one that cannot be written."""
    if not os.path.isabs(worktree) or not os.path.isdir(worktree):
        raise ValueError(f"the worktree {worktree} is not a folder")
    folder = Path(worktree) / ".aiterm" / "messages"
    folder.mkdir(parents=True, exist_ok=True)
    ignore = folder / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    number = max((int(path.stem) for path in folder.glob("*.md") if path.stem.isdigit()), default=0)
    while True:
        number += 1
        try:
            with open(folder / f"{number}.md", "x", encoding="utf-8") as f:
                f.write(text)
        except FileExistsError:
            continue
        return f"Read .aiterm/messages/{number}.md and act on it."


# Why a delivery was refused, or its Enter held back, in one word the app can tell apart and say in its
# own words (the Operator's wake Notice); the reason says it in the daemon's.
RefusalCode = Literal[
    "ownership",           # the task changed hands
    "itermDisconnected",   # iTerm2 is not connected
    "sessionClosed",       # the session has closed
    "replaced",            # another process now runs in the session
    "notChecked",          # the CLI's version has no pass from the delivery check
    "unsupported",         # prompts cannot be read off this CLI's screen
    "typing",              # you are typing (a wake line, or a guarded delivery)
    "unsentInput",         # unsent text waits in the input (a wake line, or a guarded delivery)
    "keysUnwatched",       # no keystroke monitor, so your typing cannot be seen (a wake line, or a guarded delivery)
    "screenUnread",        # the screen could not be read, or came back empty
    "prompt",              # a prompt is open: it waits on the person
    "unrecognisedScreen",  # the screen shows no input box
    "nothing",             # nothing left to paste
    "messageFile",         # too long to paste, and no message file could be left
    "wakeText",            # a wake line that is not plain enough to type
    "itermRefused",        # iTerm2 did not take the text, or the Enter
    "pasteOnly",           # pasted, the Enter left to the person
]


# What a session's input holds, read without typing (Deliverer.input_state): nothing, text not yet sent, or
# nothing tells.
InputState = Literal["empty", "unsent", "unknown"]


@dataclass(frozen=True, slots=True)
class Refusal:
    """Why a session cannot take text now, or why its Enter was held back."""
    code: RefusalCode
    reason: str


def _has_holds_turn(session: SessionInfo) -> bool:
    """Whether an ended session still holds its turn via background work or an active test run."""
    return (any(item.holds_turn for item in work_items(session))
            or (session.test_activity is not None and session.test_activity.state in ("queued", "running")))


# Collapsed bracketed-paste chips CLIs draw for large non-wake prompts:
# Claude Code: `[Pasted text #1 +5 lines]`; Codex: `[Pasted Content 1342 chars]`.
_PASTE_CHIP = re.compile(r"\[(?:Pasted text #\d+[^\]]*|Pasted Content \d+ chars)\]")


def _unexpected_input(held: str, *, expected_input: str | None, wake: bool) -> bool:
    """Whether `held` (non-empty text read from the input box) is genuine unsent text that does not belong to
    our in-flight paste. Before pasting (`expected_input is None`), any non-empty text is unexpected. Between
    paste and Enter, text contained in our paste (ignoring terminal soft-wraps, whitespace and zero-width
    artifacts) — or, for non-wake prompts, a single collapsed paste chip — belongs to our paste; anything else
    indicates a concurrent draft."""
    if expected_input is None:
        return True
    if "".join(held.split()) in "".join(strip_invisible(expected_input).split()):
        return False
    if not wake and _PASTE_CHIP.fullmatch(held):
        return False
    return True


class _CloseRefused(Exception):
    def __init__(self, refusal: Refusal):
        super().__init__(refusal.reason)
        self.refusal = refusal


@dataclass(frozen=True, slots=True)
class DeliveryResult:
    """`delivered`: pasted and entered. `partial`: pasted, and the Enter held back -- the text waits
    visibly in the input, and `reason` says why. `refused`: nothing was typed. Neither is retried.
    `code` names the reason (RefusalCode); tests compare the words, so it is left out of equality."""
    result: Literal["delivered", "partial", "refused"]
    reason: str | None = None
    code: RefusalCode | None = field(default=None, compare=False)

    def to_json(self) -> dict[str, Any]:
        return {"result": self.result, "reason": self.reason, "code": self.code}


def _refused(why: Refusal) -> DeliveryResult:
    return DeliveryResult("refused", why.reason, why.code)


def _partial(why: Refusal) -> DeliveryResult:
    return DeliveryResult("partial", why.reason, why.code)


# The events the app wakes the Operator with (`OperatorWakeEvent`): app-owned names, never host
# text. The wire manifest carries them, so app and daemon cannot drift apart again.
WAKE_EVENTS: tuple[str, ...] = (
    "worker_ended", "task_blocked", "agent_choice", "question_waiting", "reconnected", "signal_failed",
    "settings_changed", "session_recovered", "chat_opened",
)


def wake_text_problem(text: str) -> str | None:
    """Accept only the app's fixed event and UUID wake grammar."""
    identity = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
    if re.fullmatch(r"\[AiTerm\] (?:" + "|".join(WAKE_EVENTS) + ") " + identity + r"; call run_status", text):
        return None
    return "a wake line is the app's fixed wake line or nothing"


class Deliverer:
    """The delivery adapter pastes text into an agent's session and submits it when safe.
    It checks the session can take text -- iTerm2 connected, the session open, its CLI checked
    paste-safe for the version it runs (`load_policy`, `verdict_covers`, SessionInfo.cli_version), its
    screen read and no prompt open -- pastes the text bracketed, waits SUBMIT_DELAY, checks again, and
    only then presses Enter. Anything that changed in between holds the Enter back: the result is
    `partial`, and the text waits in the input for whoever looks next. An operator's wake line is held
    to every check but the delivery check's pass (`_ready`); a guarded delivery (`guard_input`), any other
    text, to the delivery check's pass and to the same checks of you. Deliveries to one session take turns, so
    two pastes never interleave with their Enters. Which Operator session and task a tab belongs to, and whether
    that Operator session is active, is the app's to check before it asks."""

    def __init__(self, iterm: ItermPort, registry: SessionRegistry, policy: Callable[[], Mapping[AgentKind, Verdict]],
                 typing: TypingGuard, *, monotonic: Callable[[], float] = time.monotonic,
                 sleep: Callable[[float], Awaitable[None]] = asyncio.sleep,
                 process_refusal: Callable[[str], str | None] = lambda _sid: None):
        self.iterm, self.registry, self.policy, self.typing = iterm, registry, policy, typing
        self._monotonic, self._sleep = monotonic, sleep
        # Why the session's process is not yet confirmed as its CLI's own (`StatusEngine.process_refusal`).
        self._process_refusal = process_refusal
        self._locks: dict[str, asyncio.Lock] = {}
        self._ownership: dict[str, int] = {}
        # When text was last pasted into each session: a prompt it submits soon after is AiTerm's, not yours.
        self._pasted: dict[str, float] = {}

    def forget_session(self, session_id: str) -> None:
        """What a closed session leaves behind: its turn lock, its ownership generation and its last paste."""
        self._locks.pop(session_id, None)
        self._ownership.pop(session_id, None)
        self._pasted.pop(session_id, None)

    def delivered_within(self, session_id: str, now: float, seconds: float) -> bool:
        """Whether AiTerm pasted text into the session within `seconds` of `now`."""
        at = self._pasted.get(session_id)
        return at is not None and 0 <= now - at <= seconds

    def set_ownership(self, session_id: str, ownership: int) -> None:
        """The task's ownership generation, which a takeover increments (session.setOwnership): a
        send begun under an older one is refused, and one in flight when it changes gets no Enter.
        Kept in memory only: after a daemon restart the app sets each again. Never lowered: a late or
        repeated call cannot turn an older send current again."""
        self._ownership[session_id] = max(ownership, self._ownership.get(session_id, ownership))

    def _turn(self, session_id: str) -> asyncio.Lock:
        return self._locks.setdefault(session_id, asyncio.Lock())

    async def input_state(self, session_id: str) -> InputState:
        """What the session's input holds, read and never typed into, nor noted (session.inputState): what an
        automatic close would lose. `unsent` while you type there, or when its screen shows typed text, or, on a
        screen with no input to read, when keys were seen typed there and not sent; `empty` when the keys seen leave
        it empty, its screen shows it empty, or it has closed; `unknown` otherwise -- a screen that could not be
        read, or no input to read and its key history unknown (no keystroke monitor, or none seen since it began)."""
        async with self._turn(session_id):
            if self.registry.get(session_id) is None:
                return "empty"
            if self.typing.is_typing(session_id, self._monotonic()):
                return "unsent"
            if not self.typing.has_unsent_input(session_id):
                return "empty"
            try:
                screen = await self.iterm.typed_screen(session_id)
            except ItermUnavailable:
                screen = None
            else:
                if screen is None or (session := self.registry.get(session_id)) is None:
                    return "empty"
                if (held := input_text(session.agent, screen.text, screen.typed)) is not None:
                    return "unsent" if held else "empty"
            return "unsent" if self.typing.typed_unsent(session_id) else "unknown"

    async def close_idle(self, session_id: str, ownership: int, conversation: str, owner: TerminalOwner) -> DeliveryResult:
        """Replace only an ended CLI, under the same ownership/input checks as a wake.

        Closing one session preserves the task's other tabs. A conversation must be named so a
        recycled terminal can never authorize closing the replacement process.
        """
        async with self._turn(session_id):
            ready = await self._check(session_id, ownership, True, True)
            if isinstance(ready, Refusal):
                return _refused(ready)
            session, _ = ready
            if not conversation or session.conversation_id != conversation:
                return _refused(Refusal("replaced", "another conversation now runs in the session"))
            if (unconfirmed := self._process_refusal(session_id)) is not None:
                return _refused(Refusal("prompt", unconfirmed))
            if session.state not in ("idle", "done"):
                return _refused(Refusal("prompt", "the worker has not ended its turn"))
            if _has_holds_turn(session):
                return _refused(Refusal("prompt", "the worker still has background work running"))

            def revalidate(live_pid: int | None, live_cmd: str | None) -> None:
                # Ownership reads add an await before the effect. Recheck only held state here:
                # no screen read, polling or app round trip may run inside the iTerm transaction.
                if live_pid != session.iterm_job_pid or live_cmd != session.iterm_command_line:
                    raise _CloseRefused(Refusal("replaced", "another process now runs in the session"))
                current = self._ready(session_id, ownership, True, True, process=session)
                if isinstance(current, Refusal):
                    raise _CloseRefused(current)
                latest, _policy = current
                if latest.conversation_id != conversation:
                    raise _CloseRefused(Refusal("replaced", "another conversation now runs in the session"))
                if (unconfirmed := self._process_refusal(session_id)) is not None:
                    raise _CloseRefused(Refusal("prompt", unconfirmed))
                if latest.state not in ("idle", "done"):
                    raise _CloseRefused(Refusal("prompt", "the worker has not ended its turn"))
                if _has_holds_turn(latest):
                    raise _CloseRefused(Refusal("prompt", "the worker still has background work running"))

            try:
                await self.iterm.close_session(session_id, owner, revalidate)
            except _CloseRefused as exc:
                return _refused(exc.refusal)
            except TargetNotOwned as exc:
                return _refused(Refusal("ownership", str(exc)))
            except (SessionNotFound, ItermUnavailable) as exc:
                return _refused(Refusal("itermRefused", str(exc)))
            return DeliveryResult("delivered")

    async def deliver(self, session_id: str, text: str, ownership: int, *, wake: bool = False,
                      guard_input: bool = False, worktree: str | None = None,
                      require_idle: bool = False) -> DeliveryResult:
        """Types `text` into the session. `ownership` is the task's generation as the caller knew it;
        `wake` marks an operator's wake line, which waits while you type and needs no pass from the
        delivery check; `guard_input` holds any other text to the same checks of you -- refused while
        you type there, while its input may hold text not yet sent, and without a keystroke monitor --
        with the delivery check's pass still needed and no wake grammar (a project signal's prompt,
        typed into a conversation that is the person's too); `require_idle` also refuses while the
        session is mid-turn, holding background work, or an uncorroborated Antigravity process;
        `worktree` is where a message too long to paste is left."""
        async with self._turn(session_id):
            result = await self._deliver(session_id, text, ownership, wake, wake or guard_input, worktree, require_idle)
            if result.result == "partial":
                # The text waits in the input: a wake line pasted after it would be sent with it.
                self.typing.mark_unsent(session_id)
            return result

    async def _deliver(self, session_id: str, text: str, ownership: int, wake: bool, guarded: bool,
                       worktree: str | None, require_idle: bool = False) -> DeliveryResult:
        # A session no generation was set for takes the first send's: until the app sets one, a
        # send is as current as anything known. A newer one becomes the session's.
        if ownership < self._ownership.setdefault(session_id, ownership):
            return _refused(Refusal("ownership", "the task changed hands after this message was written"))
        self._ownership[session_id] = ownership
        body = pasteable(text)
        # Each send runs in the bridge's exclusive section with the check it depends on, so a wait
        # behind another task's mutation comes before the check: keys typed meanwhile are seen.
        written: SessionInfo | None = None
        if len(body) > MESSAGE_FILE_THRESHOLD and body.strip():
            # Checked before the file is written, so a refused delivery leaves none behind; the
            # write takes a worker thread's while, too long to hold the bridge for.
            if isinstance(ready := await self._check(session_id, ownership, wake, guarded, require_idle=require_idle,
                                                     distinguish_unverified=wake), Refusal):
                return _refused(ready)
            if wake and (problem := wake_text_problem(body)) is not None:
                return _refused(Refusal("wakeText", problem))
            if worktree is None:
                return _refused(Refusal("messageFile", "the message is too long to paste and has no worktree to be left in"))
            try:
                # Another repository's disk: written on a worker thread, as the tick reads one.
                body = await run_detached(functools.partial(write_message_file, worktree, body))
            except ValueError as exc:
                return _refused(Refusal("messageFile", str(exc)))
            except OSError as exc:
                return _refused(Refusal("messageFile", f"the message file could not be written: {exc}"))
            written = ready[0]
        try:
            async with self.iterm.exclusive():
                # After a message file, everything checked before it is checked again here, `written`
                # the session as the first check found it. A refusal now leaves the file behind,
                # unread and out of git; a verdict that changed to paste-only keeps the Enter back.
                if isinstance(ready := await self._check(session_id, ownership, wake, guarded, process=written,
                                                         require_idle=require_idle, distinguish_unverified=wake), Refusal):
                    return _refused(ready)
                session, policy = ready
                if written is None and not body.strip():
                    return _refused(Refusal("nothing", "there is nothing to deliver"))
                if written is None and wake and (problem := wake_text_problem(body)) is not None:
                    return _refused(Refusal("wakeText", problem))
                try:
                    await self.iterm.send_text(session_id, PASTE_START + body + PASTE_END)
                except SessionNotFound:
                    return _refused(Refusal("sessionClosed", "the session has closed"))
                except ItermUnavailable as exc:
                    self._pasted[session_id] = self._monotonic()
                    return _partial(Refusal("itermRefused", f"iTerm2 may have taken the text before the connection failed: {exc}"))
                self._pasted[session_id] = self._monotonic()
        except ItermUnavailable as exc:
            # The section never opened: another mutation held the bridge past a call's deadline.
            return _refused(Refusal("itermRefused", f"iTerm2 did not take the text: {exc}"))
        if policy == "pasteOnly":
            return _partial(Refusal("pasteOnly", f"pasted without Enter: this {session.agent} version is checked paste-safe only, "
                                                 "so you press Enter"))
        await self._sleep(SUBMIT_DELAY)
        try:
            async with self.iterm.exclusive():
                if (why := await self._changed(session, ownership, wake, guarded, require_idle=require_idle,
                                               expected_input=body)) is not None:
                    return _partial(why)
                await self.iterm.send_text(session_id, SUBMIT)
        except (SessionNotFound, ItermUnavailable) as exc:
            return _partial(Refusal("itermRefused", f"the Enter could not be sent ({exc}); the text waits unsent in the input"))
        return DeliveryResult("delivered")

    async def _check(self, session_id: str, ownership: int, wake: bool, guarded: bool, *,
                     process: SessionInfo | None = None, require_idle: bool = False,
                     check_input: bool = True, expected_input: str | None = None,
                     distinguish_unverified: bool = False) -> tuple[SessionInfo, DeliveryPolicy] | Refusal:
        """Why the session cannot take text now -- or, when it can, the session and how its CLI may be
        typed into. Made before anything is typed, and again right before the paste when a message
        file was written in between, `process` then the session as the first check found it."""
        ready = await self._ready_reading_input(session_id, ownership, wake, guarded, process=process,
                                                require_idle=require_idle, distinguish_unverified=distinguish_unverified)
        if isinstance(ready, Refusal):
            return ready
        session, _policy = ready
        if (why := await self._ineligible(session_id, check_input=guarded and check_input,
                                          expected_input=expected_input, wake=wake)) is not None:
            return why
        return await self._ready_reading_input(session_id, ownership, wake, guarded, process=session,
                                               require_idle=require_idle, distinguish_unverified=distinguish_unverified)

    async def _ready_reading_input(self, session_id: str, ownership: int, wake: bool, guarded: bool, *,
                                   process: SessionInfo | None = None,
                                   require_idle: bool = False,
                                   distinguish_unverified: bool = False) -> tuple[SessionInfo, DeliveryPolicy] | Refusal:
        """`_ready`, with a wake line or a guarded delivery it refuses because the keys leave the input unknown
        (`unsentInput`) held to what the screen shows the input holds (`input_text`): typed text keeps the refusal; an
        input empty on screen is known empty from then (TypingGuard.note_empty) and the checks run again; a screen
        with no input to read refuses for what it shows instead -- a prompt, an unrecognised or unread screen -- or,
        showing none of those, distinguishes observed typed keys from unverified input history after reconnect for wakes.
        Before Enter the line just pasted is in the input, which the screen shows as text."""
        ready = self._ready(session_id, ownership, wake, guarded, process=process, require_idle=require_idle)
        if not (isinstance(ready, Refusal) and ready.code == "unsentInput"):
            return ready
        read_at = self._monotonic()
        try:
            screen = await self.iterm.typed_screen(session_id)
        except ItermUnavailable as exc:
            return Refusal("screenUnread", f"its screen could not be read: {exc}")
        if screen is None or (session := self.registry.get(session_id)) is None:
            return Refusal("sessionClosed", "the session has closed")
        held = input_text(session.agent, screen.text, screen.typed)
        if held is None:
            if (screen_why := self._screen_refusal(session, screen.text)) is not None:
                return screen_why
            # Even without a ruled frame, visible non-faint text after the live arrow is genuine unsent input.
            if input_text(session.agent, screen.text, screen.typed, require_frame=False):
                return ready
            # Note: `OperatorWaker` distinguishes this phrase from genuine unsent input while preserving the
            # wire-contract `unsentInput` code (`daemon/tests/wire/manifest.json`).
            if distinguish_unverified and not self.typing.typed_unsent(session_id):
                return Refusal("unsentInput", "its input could not be verified empty after reconnecting")
            return ready
        if held:
            return ready
        self.typing.note_empty(session_id, read_at)
        return self._ready(session_id, ownership, wake, guarded, process=process, require_idle=require_idle)

    def _ready(self, session_id: str, ownership: int, wake: bool, guarded: bool, *,
               process: SessionInfo | None = None, require_idle: bool = False) -> tuple[SessionInfo, DeliveryPolicy] | Refusal:
        if self._ownership.get(session_id) != ownership:
            return Refusal("ownership", "the task changed hands after this message was written")
        if not self.iterm.is_connected():
            return Refusal("itermDisconnected", "iTerm2 is not connected")
        if process is not None and (why := self._replaced(process)) is not None:
            return why
        if (session := self.registry.get(session_id)) is None:
            return Refusal("sessionClosed", "the session has closed")
        policy: DeliveryPolicy
        if wake:
            # The operator's own tab, which only the app's OperatorWaker types into, with a fixed plain
            # line (`wake_text_problem`): held to every check of its screen and of you, and not to the
            # delivery check's pass, so the operator is woken whatever version runs it. Its screen must
            # still be one whose prompts can be read: a harness without markers shows none.
            if session.agent not in HARNESS_BY_AGENT or not _screen_is_readable(session.agent):
                return Refusal("unsupported", f"AiTerm cannot read whether a prompt is open in {session.agent}")
            policy = "auto"
        else:
            policy, version = self.policy().get(session.agent, NOT_CHECKED)
            if policy == "off":
                return Refusal("notChecked", f"AiTerm has not checked that it can type into this {session.agent} version safely")
            if not verdict_covers(version, session.cli_version):
                # The check vouches for its version's patch releases: another minor or major version, or
                # one whose files have not named their version yet, gets nothing until it is checked.
                return Refusal("notChecked",
                               f"{session.agent} {session.cli_version or '(version unknown)'} has not passed the delivery check")
        if require_idle:
            if (unconfirmed := self._process_refusal(session_id)) is not None:
                return Refusal("prompt", unconfirmed)
            if session.state not in ("idle", "done"):
                return Refusal("prompt", "the worker has not ended its turn")
            if _has_holds_turn(session):
                return Refusal("prompt", "the worker still has background work running")
        if guarded and not self.typing.watching():
            # Without the keystroke monitor nothing shows that you are not typing there: the line is not typed.
            return Refusal("keysUnwatched", "iTerm2 gives AiTerm no keys to watch, so whether you are typing there is unknown")
        if guarded and self.typing.is_typing(session_id, self._monotonic()):
            # Not lost: the operator sees the news at its next run_status.
            return Refusal("typing", "you are typing")
        if guarded and self.typing.has_unsent_input(session_id):
            # Pasted after words not yet sent, the line's Enter would send them with it.
            return Refusal("unsentInput", "unsent text waits in its input")
        return session, policy

    def _replaced(self, session: SessionInfo) -> Refusal | None:
        """Why `session`, as a delivery began with it, is no longer the one open: closed, or another
        process -- another conversation, maybe another CLI -- in its tab."""
        if (now := self.registry.get(session.session_id)) is None:
            return Refusal("sessionClosed", "the session has closed")
        if now.job_pid != session.job_pid or now.agent != session.agent:
            return Refusal("replaced", "another process now runs in the session")
        return None

    async def _ineligible(self, session_id: str, *, check_input: bool = False,
                          expected_input: str | None = None, wake: bool = False) -> Refusal | None:
        """Why the session cannot take text now, as its screen shows it; None when it can. The prompt
        it refuses on is the one `prompt` reads, so a message is never held back by one nobody sees.
        With `check_input`, also refuses when the input holds genuine unsent text (for example text
        pasted via a menu without a keystroke). When `expected_input` is given (between paste and
        Enter), allows only text belonging to that paste (or, for non-wake prompts, a CLI paste chip)
        and refuses any foreign text pasted during the settle window."""
        try:
            if check_input:
                typed = await self.iterm.typed_screen(session_id)
                screen = typed.text if typed is not None else None
            else:
                typed = None
                screen = await self.iterm.screen_text(session_id)
        except ItermUnavailable as exc:
            return Refusal("screenUnread", f"its screen could not be read: {exc}")
        if screen is None or (session := self.registry.get(session_id)) is None:
            return Refusal("sessionClosed", "the session has closed")
        if (why := self._screen_refusal(session, screen)) is not None:
            return why
        if typed is not None:
            held = input_text(session.agent, typed.text, typed.typed, require_frame=False)
            if held and _unexpected_input(held, expected_input=expected_input, wake=wake):
                self.typing.mark_unsent(session_id)
                return Refusal("unsentInput", "unsent text waits in its input")
        return None

    @staticmethod
    def _screen_refusal(session: SessionInfo, screen: str) -> Refusal | None:
        """Why `screen`, read off `session`, cannot take text; None when it shows the CLI's input box and no prompt."""
        if not screen.strip():
            # The spike saw a read come back empty: nothing then shows that no prompt is open.
            return Refusal("screenUnread", "the screen came back empty, so whether a prompt is open is unknown")
        if (prompt := _session_prompt(session, screen)) is not None:
            return Refusal("prompt", f"a {prompt} prompt is open")
        if not shows_input_box(session.agent, screen):
            # Prompts are checked first: an approval's menu draws `❯` on its selected option too.
            return Refusal("unrecognisedScreen", "unrecognised screen")
        return None

    async def _changed(self, session: SessionInfo, ownership: int, wake: bool, guarded: bool, *,
                       require_idle: bool = False, expected_input: str | None = None) -> Refusal | None:
        """What holds the Enter back: anything that changed while the paste settled."""
        ready = await self._check(session.session_id, ownership, wake, guarded, process=session,
                                  require_idle=require_idle, check_input=expected_input is not None,
                                  expected_input=expected_input)
        if isinstance(ready, Refusal):
            if ready.code == "ownership":
                return Refusal("ownership", "you took the task over before Enter; the text waits unsent in the input")
            if ready.code == "typing":
                line = "the wake line" if wake else "the text"
                return Refusal("typing", f"you started typing before Enter; {line} waits unsent in the input")
            return Refusal(ready.code, f"before Enter, {ready.reason}; the text waits unsent in the input")
        if ready[1] != "auto":
            return Refusal("pasteOnly", "before Enter, automatic submission is no longer checked safe")
        return None

    async def dismiss_startup(self, session_id: str) -> bool:
        """The delivery check declines the CLI's update offer with Esc. Sent only while the screen,
        read within the session's turn, shows that offer below any input arrow and the tab is not
        working. It must bear every update marker: any other
        startup dialog -- a folder's trust above all -- is yours to answer, and is left open. True
        when Esc was sent. SessionNotFound for a session not open."""
        if self.registry.get(session_id) is None:
            raise SessionNotFound(session_id)
        async with self._turn(session_id):
            if (screen := await self.iterm.screen_text(session_id)) is None:
                raise SessionNotFound(session_id)
            if (current := self.registry.get(session_id)) is None:
                raise SessionNotFound(session_id)
            if current.state == "working" or not shows_update_offer(current.agent, screen):
                return False
            await self.iterm.send_text(session_id, ESC)
            return True
