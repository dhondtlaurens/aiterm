"""Typed boundary for iTerm2. This module does not import the SDK or patch its authentication."""
from __future__ import annotations

from collections.abc import Awaitable, Callable, Mapping, Sequence
from contextlib import AbstractAsyncContextManager
from typing import NamedTuple, Protocol
from dataclasses import dataclass

from .models import Frame, RawSession, TASK_TAG, PROJECT_TAG, TERMINAL_TAG


class TargetNotOwned(Exception):
    """The complete destructive target did not match the caller's expected row owner."""


@dataclass(frozen=True)
class TerminalOwner:
    task_id: str | None = None
    project_id: str | None = None
    terminal_id: str | None = None

    def matches(self, tags: Mapping[str, str], *, untagged_terminal: bool = False) -> bool:
        """Whether one session is this owner's. `untagged_terminal` lets a session with the project's
        tag and no terminal tag pass for the terminal owner: only `owns_window` may grant it, having
        seen the whole window."""
        if self.task_id:
            return (tags.get(TASK_TAG) == self.task_id and not tags.get(PROJECT_TAG) and not tags.get(TERMINAL_TAG))
        if not self.project_id or not self.terminal_id or tags.get(TASK_TAG) or tags.get(PROJECT_TAG) != self.project_id:
            return False
        terminal = tags.get(TERMINAL_TAG)
        return terminal == self.terminal_id or (untagged_terminal and not terminal)

    def owns_window(self, sessions: Sequence[Mapping[str, str]]) -> bool:
        """Whether every session of one window, as `sessions` holds their tags, is this owner's. A
        terminal window opened before 2026-10-11 carries the project tag alone: it passes for the
        project's terminal owner while no session there carries a terminal tag. Once one does, the window
        was opened since, and a session without the tag is a tab someone else put there."""
        untagged = not any(tags.get(TERMINAL_TAG) for tags in sessions)
        return bool(sessions) and all(self.matches(tags, untagged_terminal=untagged) for tags in sessions)


class SessionNotFound(KeyError):
    """A window or session was explicitly absent, preserving KeyError's identifier formatting."""


class ItermUnavailable(Exception):
    pass


class ItermAuthFailed(ItermUnavailable):
    """iTerm2 is running but would not let the daemon in: the cookie request was refused, or the
    cookie presented was rejected. Retrying at the normal rate cannot fix it -- a person has to --
    so the service backs off and tells the app, instead of treating it as iTerm2 still starting."""


class ItermApiIncompatible(ItermUnavailable):
    """iTerm2 refused the Python API version. Like a cookie refusal, this needs a person to fix
    it, so the supervisor reports the reason to the app and backs off between attempts."""


class ItermNotRunning(ItermUnavailable):
    """iTerm2 is not running at all, as opposed to running but not answering: only a launch made
    after this one opens iTerm2's startup window rather than bringing an open one forward."""


# A key pressed in a session (ItermPort.on_keystroke): the session, the key's characters and the
# modifiers held, of control, option, command and shift.
KeystrokeCallback = Callable[[str, str, frozenset[str]], Awaitable[None]]


class TypedScreen(NamedTuple):
    """One read of a session's screen (ItermPort.typed_screen): `text` as `screen_text` reads it, and `typed`
    the same lines, cell for cell, with ghost text blanked (`typed_line`), so a line's positions match in both."""
    text: str
    typed: str


class ItermPort(Protocol):
    async def connect(self) -> str | None: ...
    def is_connected(self) -> bool: ...
    def keystroke_epoch(self) -> object | None: ...
    async def close(self) -> None: ...
    async def create_window(self, cwd: str, title: str, tags: dict[str, str], frame: Frame,
                            background: bool = False) -> tuple[str, str]: ...
    async def create_tab(self, window_id: str, tags: dict[str, str], cwd: str | None = None,
                         background: bool = False) -> str: ...
    async def activate_window(self, window_id: str) -> None: ...
    async def activate_session(self, session_id: str) -> None: ...
    async def set_frame(self, window_id: str, frame: Frame) -> None: ...
    async def close_windows(self, window_ids: list[str], owner: TerminalOwner,
                            revalidate: Callable[[list[tuple[str, int | None, str | None]]], None] | None = None) -> None: ...
    async def close_session(self, session_id: str, owner: TerminalOwner,
                            revalidate: Callable[[int | None, str | None], None] | None = None) -> None: ...
    async def send_text(self, session_id: str, text: str) -> None: ...
    # The bridge's mutation lock, held across a check and the send that depends on it: no other task's
    # mutation runs inside, and the wait for one comes before the check rather than after it. Re-entrant
    # for the task holding it, so send_text inside does not wait on itself. ItermUnavailable when the
    # lock is not free within a call's deadline.
    def exclusive(self) -> AbstractAsyncContextManager[None]: ...
    async def set_session_tags(self, session_id: str, tags: dict[str, str]) -> None: ...
    async def set_session_titles(self, titles: dict[str, str]) -> list[str]: ...
    async def set_aiterm_look(self, session_ids: list[str], enabled: bool, scale: float = 1) -> None: ...
    async def screen_text(self, session_id: str) -> str | None: ...
    async def typed_screen(self, session_id: str) -> TypedScreen | None: ...
    async def snapshot(self) -> list[RawSession]: ...
    async def session_info(self, session_id: str) -> RawSession | None: ...
    def on_new_session(self, cb: Callable[[str], Awaitable[None]]) -> None: ...
    def on_session_closed(self, cb: Callable[[str], Awaitable[None]]) -> None: ...
    def on_window_activated(self, cb: Callable[[str], Awaitable[None]]) -> None: ...
    def on_keystroke(self, cb: KeystrokeCallback) -> None: ...
    def on_disconnect(self, cb: Callable[[], Awaitable[None]]) -> None: ...
