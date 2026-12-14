# daemon/tests/fake_iterm.py
from __future__ import annotations
import asyncio
import contextlib
import itertools
from collections.abc import AsyncIterator, Awaitable, Callable
from typing import Any

from aitermd.iterm_port import ItermAuthFailed, ItermNotRunning, ItermPort, ItermUnavailable, KeystrokeCallback, TypedScreen
from aitermd.iterm_port import SessionNotFound, TargetNotOwned, TerminalOwner
from aitermd.models import Frame, RawSession


class FakeIterm:
    """A scripted iTerm2. What the daemon does to it is announced the way the library announces it:
    each notification for a window or tab the daemon created, and for a window it closed, is its own
    task, started while the call that caused it is still awaiting and before that call returns.
    The `user_*` helpers deliver inline instead, so a test can assert on the handler's effect right
    after awaiting them. A tab is a `tab_index` shared by its panes, and closing one renumbers the
    tabs after it, as iTerm2 does."""

    def __init__(self, connected: bool = True, notify_on_create: bool = True):
        self._connected = connected
        # Whether create_window / create_tab / close_window announce themselves. Off for a test that
        # wants the daemon to hear nothing of its own work.
        self.notify_on_create = notify_on_create
        # Set to make connect() fail the way a refused cookie request does, iTerm2 running.
        self.auth_error: str | None = None
        # Set to make the next connect() fail the way a running iTerm2 that does not answer does.
        self.connect_error: ItermUnavailable | None = None
        # window_id -> {"frame": Frame, "sessions": [session_id], "active": bool, "background": bool}
        self.windows: dict[str, dict] = {}
        self.sessions: dict[str, RawSession] = {}
        self.sent: list[tuple[str, str]] = []
        self.titles: dict[str, str] = {}
        self.title_calls = 0
        # Each set_aiterm_look: its sessions, whether the look is on, and the scale.
        self.look_requests: list[tuple[list[str], bool, float]] = []
        # What each session's screen shows, the sessions whose screen was read, and an error to fail
        # every read with.
        self.screens: dict[str, str] = {}
        # A screen's typed view (typed_screen): the screen with its ghost text blanked. Unset, the screen itself, as
        # a screen with no ghost text reads.
        self.typed_screens: dict[str, str] = {}
        self.screen_reads: list[str] = []
        self.screen_error: Exception | None = None
        # Set to make every snapshot, or every send_text, fail as iTerm2 can mid-call.
        self.snapshot_error: Exception | None = None
        self.send_error: Exception | None = None
        self._ids = itertools.count(1)
        self._new_cbs: list[Callable[[str], Awaitable[None]]] = []
        self._closed_cbs: list[Callable[[str], Awaitable[None]]] = []
        self._activated_cbs: list[Callable[[str], Awaitable[None]]] = []
        self._keystroke_cbs: list[KeystrokeCallback] = []
        self._disc_cbs: list[Callable[[], Awaitable[None]]] = []
        self._notifications: set[asyncio.Future[None]] = set()
        # The bridge's mutation lock (ItermBridge._mutation), which send_text takes as the bridge's
        # does: re-entrant for the task holding it, so `exclusive` can hold it across a check and the
        # send that depends on it. `mutation_waiting` counts the calls waiting for it, so a test can
        # see a delivery parked behind another task's mutation.
        self._mutation_lock = asyncio.Lock()
        self._mutation_owner: asyncio.Task[Any] | None = None
        self.mutation_waiting = 0

    @contextlib.asynccontextmanager
    async def exclusive(self) -> AsyncIterator[None]:
        task = asyncio.current_task()
        if self._mutation_owner is task:
            yield
            return
        self.mutation_waiting += 1
        try:
            await self._mutation_lock.acquire()
        finally:
            self.mutation_waiting -= 1
        self._mutation_owner = task
        try:
            yield
        finally:
            self._mutation_owner = None
            self._mutation_lock.release()

    def _session(self, session_id: str) -> RawSession:
        if (session := self.sessions.get(session_id)) is None:
            raise SessionNotFound(session_id)
        return session

    def _window(self, window_id: str) -> dict:
        if (window := self.windows.get(window_id)) is None:
            raise SessionNotFound(window_id)
        return window

    async def connect(self) -> str | None:
        if self.auth_error is not None:
            raise ItermAuthFailed(self.auth_error)
        if (error := self.connect_error) is not None:
            self.connect_error = None
            raise error
        if not self._connected:
            raise ItermNotRunning("iTerm2 not running")
        return "3.7.2"

    def keystroke_epoch(self):
        return self if self._connected else None

    def is_connected(self) -> bool:
        return self._connected

    async def close(self) -> None:
        self._connected = False

    async def create_window(self, cwd: str, title: str, tags: dict[str, str], frame: Frame,
                            background: bool = False) -> tuple[str, str]:
        wid = f"w{next(self._ids)}"
        # A background window is placed but never activated, as a task an operator starts.
        self.windows[wid] = {"frame": frame, "sessions": [], "active": not background, "current": None, "background": background}
        sid = await self._add_session(wid, cwd, tags, command_line="-zsh", title=title)
        await self._announce_new(sid)
        return wid, sid

    async def create_tab(self, window_id: str, tags: dict[str, str], cwd: str | None = None,
                         background: bool = False) -> str:
        if cwd is None:
            cwd = self.sessions[self._window(window_id)["sessions"][0]].cwd
        current = self._window(window_id)["current"]
        sid = await self._add_session(window_id, cwd, tags, command_line="-zsh", title="zsh")
        if background:
            # Not selected: the window keeps the tab it had current.
            self._window(window_id)["current"] = current
        await self._announce_new(sid)
        return sid

    async def _add_session(self, wid, cwd, tags, command_line, title, tab_index: int | None = None):
        """A new tab, or with `tab_index` a pane in that tab."""
        sid = f"s{next(self._ids)}"
        if tab_index is None:
            tab_index = 1 + max((self.sessions[s].tab_index for s in self.windows[wid]["sessions"]), default=-1)
        self.sessions[sid] = RawSession(sid, wid, tab_index, command_line, 1000 + len(self.sessions), title, cwd, dict(tags))
        self.windows[wid]["sessions"].append(sid)
        self.windows[wid]["current"] = sid  # iTerm2 makes a new tab the current one
        return sid

    async def activate_window(self, window_id: str) -> None:
        for w in self.windows.values():
            w["active"] = False
        self._window(window_id)["active"] = True

    async def activate_session(self, session_id: str) -> None:
        """Selects its tab, which becomes its window's current session, and brings that window forward."""
        window_id = self._session(session_id).window_id
        self._window(window_id)["current"] = session_id
        await self.activate_window(window_id)

    async def set_frame(self, window_id: str, frame: Frame) -> None:
        self._window(window_id)["frame"] = frame

    async def close_window(self, window_id: str) -> None:
        self._window(window_id)
        closed = self.windows.pop(window_id)["sessions"]
        for sid in closed:
            self.sessions.pop(sid, None)
        for sid in closed:
            await self._announce_closed(sid)

    async def close_windows(self, window_ids: list[str], owner: TerminalOwner,
                            revalidate: Callable[[list[tuple[str, int | None, str | None]]], None] | None = None) -> None:
        if self.snapshot_error is not None:
            raise self.snapshot_error
        live = [wid for wid in window_ids if wid in self.windows]
        for wid in live:
            sessions = self.windows[wid]["sessions"]
            if not sessions or not owner.owns_window([self.sessions[sid].user_vars for sid in sessions]):
                raise TargetNotOwned("The window contains unowned or other work. Move it to its own window or close it first.")
        if live and revalidate is not None:
            revalidate([
                (sid,
                 s.iterm_job_pid if s.iterm_job_pid is not None else s.job_pid,
                 s.iterm_command_line if s.iterm_command_line is not None else s.command_line)
                for wid in live for sid in self.windows[wid]["sessions"]
                for s in (self.sessions[sid],)
            ])
        # A fake batch, like the transaction: every member is removed before notifications run.
        closed = [sid for wid in live for sid in self.windows.pop(wid)["sessions"]]
        for sid in closed:
            self.sessions.pop(sid, None)
        for sid in closed:
            await self._announce_closed(sid)

    async def close_session(self, session_id: str, owner: TerminalOwner,
                            revalidate: Callable[[int | None, str | None], None] | None = None) -> None:
        session = self._session(session_id)
        if self.snapshot_error is not None:
            raise self.snapshot_error
        if not owner.matches(session.user_vars):
            raise TargetNotOwned("The session no longer belongs to the expected worker.")
        if revalidate is not None:
            live_pid = session.iterm_job_pid if session.iterm_job_pid is not None else session.job_pid
            live_cmd = session.iterm_command_line if session.iterm_command_line is not None else session.command_line
            revalidate(live_pid, live_cmd)
        window = self._window(session.window_id)
        window["sessions"].remove(session_id)
        self.sessions.pop(session_id)
        if not window["sessions"]:
            self.windows.pop(session.window_id)
        await self._announce_closed(session_id)

    async def send_text(self, session_id: str, text: str) -> None:
        async with self.exclusive():
            if self.send_error is not None:
                raise self.send_error
            self._session(session_id)
            self.sent.append((session_id, text))

    async def set_session_tags(self, session_id: str, tags: dict[str, str]) -> None:
        self._session(session_id).user_vars.update(tags)

    async def set_session_titles(self, titles: dict[str, str]) -> list[str]:
        applied = [sid for sid in titles if sid in self.sessions]
        self.title_calls += len(applied)
        self.titles.update({sid: titles[sid] for sid in applied})
        return applied

    async def set_aiterm_look(self, session_ids: list[str], enabled: bool, scale: float = 1) -> None:
        self.look_requests.append((list(session_ids), enabled, scale))

    @property
    def background_requests(self) -> list[tuple[list[str], bool]]:
        """The look requests without their scale, for the tests about which sessions get the look."""
        return [(ids, enabled) for ids, enabled, _ in self.look_requests]

    async def screen_text(self, session_id: str) -> str | None:
        self.screen_reads.append(session_id)
        if self.screen_error is not None:
            raise self.screen_error
        return self.screens.get(session_id, "") if session_id in self.sessions else None

    async def typed_screen(self, session_id: str) -> TypedScreen | None:
        if (text := await self.screen_text(session_id)) is None:
            return None
        return TypedScreen(text, self.typed_screens.get(session_id, text))

    async def snapshot(self) -> list[RawSession]:
        if self.snapshot_error is not None:
            raise self.snapshot_error
        return [self._raw(s) for s in self.sessions.values()]

    async def session_info(self, session_id: str) -> RawSession | None:
        return self._raw(self._session(session_id)) if session_id in self.sessions else None

    def _raw(self, s: RawSession) -> RawSession:
        r = RawSession(**vars(s))
        r.active = self.windows.get(r.window_id, {}).get("current") == r.session_id
        return r

    def on_new_session(self, cb: Callable[[str], Awaitable[None]]) -> None:
        self._new_cbs.append(cb)

    def on_session_closed(self, cb: Callable[[str], Awaitable[None]]) -> None:
        self._closed_cbs.append(cb)

    def on_window_activated(self, cb: Callable[[str], Awaitable[None]]) -> None:
        self._activated_cbs.append(cb)

    def on_keystroke(self, cb: KeystrokeCallback) -> None:
        self._keystroke_cbs.append(cb)

    def on_disconnect(self, cb: Callable[[], Awaitable[None]]) -> None:
        self._disc_cbs.append(cb)

    # -- notifications ---------------------------------------------------
    async def _announce_new(self, session_id: str) -> None:
        if self.notify_on_create:
            await self._dispatch(self._new_cbs, session_id)

    async def _announce_closed(self, session_id: str) -> None:
        if self.notify_on_create:
            await self._dispatch(self._closed_cbs, session_id)

    async def _dispatch(self, callbacks: list[Callable[[str], Awaitable[None]]], session_id: str) -> None:
        """Starts each callback as a task of its own, as the library does, and yields once so they
        have begun by the time the caller carries on."""
        for cb in callbacks:
            task = asyncio.ensure_future(cb(session_id))
            self._notifications.add(task)
            task.add_done_callback(self._notifications.discard)
        await asyncio.sleep(0)

    async def settle(self) -> None:
        """Waits for every notification dispatched so far, and any those start, to finish."""
        while self._notifications:
            await asyncio.gather(*self._notifications)

    # -- test helpers ----------------------------------------------------
    async def user_opens_tab(self, window_id: str, cwd: str = "/Users/me") -> str:
        """Simulates Cmd+T: a Default-profile session in $HOME, untagged."""
        sid = await self._add_session(window_id, cwd, {}, command_line="-zsh", title="zsh")
        for cb in self._new_cbs:
            await cb(sid)
        return sid

    async def add_pane(self, window_id: str, tab_index: int, cwd: str = "/Users/me") -> str:
        """Simulates splitting a tab: a second, untagged session sharing its `tab_index`."""
        sid = await self._add_session(window_id, cwd, {}, command_line="-zsh", title="zsh", tab_index=tab_index)
        for cb in self._new_cbs:
            await cb(sid)
        return sid

    def user_selects_tab(self, session_id: str) -> None:
        """Simulates clicking a tab: it becomes the window's current session."""
        self.windows[self._session(session_id).window_id]["current"] = session_id

    async def user_activates_window(self, window_id: str) -> None:
        """Simulates iTerm2 receiving focus, such as after clicking an agent notification."""
        await self.activate_window(window_id)
        for cb in self._activated_cbs:
            await cb(window_id)

    async def user_types(self, session_id: str, characters: str = "a", modifiers: frozenset[str] = frozenset()) -> None:
        """Simulates a key pressed in a session: the keystroke monitor reports it, and lets it through."""
        for cb in self._keystroke_cbs:
            await cb(session_id, characters, modifiers)

    async def user_runs(self, session_id: str, command_line: str, job_pid: int, title: str = ""):
        s = self._session(session_id)
        s.command_line, s.job_pid, s.title = command_line, job_pid, title or s.title

    def user_sets_status(self, session_id: str, value: str | None, detail: str | None = None) -> None:
        """The CLI in the session reports its program status (OSC 7501), as iTerm2's `status` variable shows it."""
        self._session(session_id).program_status = value
        self._session(session_id).status_detail = detail

    async def user_closes_session(self, session_id: str):
        s = self.sessions.pop(session_id)
        window = self.windows[s.window_id]
        window["sessions"].remove(session_id)
        self._renumber_tabs(s.window_id)
        for cb in self._closed_cbs:
            await cb(session_id)

    def _renumber_tabs(self, window_id: str) -> None:
        """Closing a tab shifts every later one down to close the gap; closing a pane of a tab that
        has others leaves the numbers alone."""
        sessions = [self.sessions[sid] for sid in self._window(window_id)["sessions"]]
        numbering = {old: new for new, old in enumerate(sorted({s.tab_index for s in sessions}))}
        for s in sessions:
            s.tab_index = numbering[s.tab_index]

    async def disconnect(self):
        self._connected = False
        for cb in self._disc_cbs:
            await cb()

    async def reconnect(self) -> None:
        """Simulates iTerm2 coming back up, for the daemon's own reconnect
        loop (which calls `connect()`, not this) to pick up on its next
        retry."""
        self._connected = True


# Checked by mypy: a FakeIterm that drifts from the port the service is written against fails the
# lint step, rather than letting the service's tests pass against a bridge that no longer exists.
_: ItermPort = FakeIterm()
