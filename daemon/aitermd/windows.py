"""The windows and tabs AiTerm opens in iTerm2, and the user's tabs that join them."""
from __future__ import annotations
import asyncio
import logging
import shlex
from collections import Counter
from collections.abc import Awaitable, Callable
from typing import Any

from . import protocol
from .iterm_port import ItermPort, ItermUnavailable
from .models import PARENT_TAG, PROJECT_TAG, TAB_TAG, TASK_TAG, TERMINAL_TAG, SessionInfo
from .rpc_params import frame_param, guard, optional_param, param, require_iterm
from .rpc_server import RpcError
from .sessions import SessionRegistry

log = logging.getLogger(__name__)

# The sidebar's sizes are ×1, ×1.15 and ×1.3; anything outside this is not a size the app sends.
INTERFACE_SCALE_RANGE = (0.5, 3.0)


def interface_scale_param(p: Any) -> float:
    """`interfaceScale`, the factor the sidebar is drawn at: 1 when absent, as an app from before the
    look scaled text sends it."""
    value = p.get("interfaceScale") if isinstance(p, dict) else None
    if value is None:
        return 1
    low, high = INTERFACE_SCALE_RANGE
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not low <= value <= high:
        raise RpcError(protocol.BAD_PARAMS, f"interfaceScale must be a number from {low:g} to {high:g}")
    return float(value)


class WindowManager:
    """Creates task and terminal windows and their tabs, tags a tab the user opens in one and
    moves it to where its window works, and keeps the tab titles and the look the app asks for: the
    sidebar's background, and text at the sidebar's scale. `tick` refreshes the registry from iTerm2
    after each change."""

    def __init__(self, iterm: ItermPort, registry: SessionRegistry, tick: Callable[[], Awaitable[None]],
                 typed_in: Callable[[str], bool] = lambda _session_id: False,
                 placement_lock: asyncio.Lock | None = None):
        self.iterm, self.registry, self.tick = iterm, registry, tick
        # The service's lock for frame and focus changes. A look puts each window it resized back on
        # the frame it had, and must not do so around a newer frame the app sent meanwhile.
        self._placement_lock = placement_lock or asyncio.Lock()
        # Whether the keystroke monitor saw a key in a session (TypingGuard.typed_in).
        self.typed_in = typed_in
        self._creation_lock = asyncio.Lock()
        # Sessions the daemon created and has not yet seen iTerm2 announce, and how many tab.creates
        # are still opening a tab in each window: neither is a user's tab to tag and redirect.
        self._self_created: set[str] = set()
        self._creating_in: Counter[str] = Counter()
        # iTerm2 session id -> the tab title last applied to it, so an unchanged one is not re-sent.
        self._applied_titles: dict[str, str] = {}
        # The sessions whose titles iTerm2 is applying now, less any forgotten meanwhile: a move
        # seen during the request left the title on the tab the session was leaving.
        self._titles_in_flight: set[str] = set()
        self.match_iterm_background = False
        # The factor the sidebar is drawn at, which the look scales each terminal's font by.
        self.interface_scale: float = 1
        # Sessions a snapshot found had joined or left AiTerm's windows without being opened (a tab
        # dragged in or out, or a window that inherited a dragged tab's tags), and the task that
        # gives them the look or takes it back. Not done in the snapshot itself: a toggle holds the
        # background lock while its own tick runs, and that tick may be the one that finds them.
        self._look_pending: set[str] = set()
        self._look_pending_task: asyncio.Task[None] | None = None
        # Background-only ownership: the untagged startup window is not a project or task.
        # Window ids admit new tabs; session ids let a moved tab restore its original background
        # without adopting the unrelated window it moved into.
        self._startup_windows: set[str] = set()
        self._startup_sessions: set[str] = set()
        # Requests are answered concurrently, and each of these two sets a state the next one
        # replaces: held in turn, in the order they came, so the last one sent is the one that stays.
        # A new window or tab reads the background under its lock too: a toggle holding it has
        # already listed the sessions it paints, so one made meanwhile must wait for its setting.
        self._titles_lock = asyncio.Lock()
        self._background_lock = asyncio.Lock()

    def forget_session(self, session_id: str) -> None:
        """A closed session's title and creation mark."""
        self.forget_title(session_id)
        self._self_created.discard(session_id)
        self._startup_sessions.discard(session_id)

    def forget_window(self, window_id: str) -> None:
        self._startup_windows.discard(window_id)

    async def capture_startup_window(self) -> None:
        """Called only after AiTerm launches iTerm2, before announcing the connection.

        A single window is the default startup case. Several may be a restored workspace:
        do not guess which is ours, nor adopt a later unrelated window if startup made none.
        iTerm2 was not running before this launch, so the last one's windows and sessions are
        gone: forgotten here, even those that closed before a poll saw them.
        """
        async with self._background_lock:
            self._startup_windows.clear()
            self._startup_sessions.clear()
            sessions = await self.iterm.snapshot()
            if len({s.window_id for s in sessions}) != 1:
                return
            self._startup_windows.update(s.window_id for s in sessions)
            self._startup_sessions.update(s.session_id for s in sessions)
            if self.match_iterm_background:
                await self._apply_look([s.session_id for s in sessions], True)

    def forget_title(self, session_id: str) -> None:
        """A session that moved keeps its id but not its tab's title, so it is applied again."""
        self._applied_titles.pop(session_id, None)
        self._titles_in_flight.discard(session_id)

    def forget_titles(self) -> None:
        """After a reconnect: it may be a restarted iTerm2, which has none of the titles applied before."""
        self._applied_titles.clear()
        self._titles_in_flight.clear()

    async def _create(self, p: dict[str, Any], tags: dict[str, str], title: str, background: bool = False) -> dict[str, Any]:
        frame, cwd, cmd = frame_param(p), param(p, "cwd", str), optional_param(p, "agentCommand", str)
        require_iterm(self.iterm)
        wid, sid = await guard(self.iterm.create_window(cwd, title, tags, frame, background=background))
        return {"windowId": wid} | await self._set_up_created(sid, cmd, background=background)

    async def create_task(self, p: Any) -> dict[str, Any]:
        task_id, title = param(p, "taskId", str), optional_param(p, "title", str)
        # A task an operator starts opens behind your current work.
        background = bool(optional_param(p, "background", bool))
        frame_param(p)  # rejected before a retry could return an existing window for it
        async with self._creation_lock:
            require_iterm(self.iterm)
            await guard(self.tick())
            existing = next((s for s in self.registry.all() if s.task_id == task_id), None)
            if existing:
                return {"windowId": existing.window_id}
            return await self._create(p, {TASK_TAG: task_id}, title or task_id, background=background)

    async def create_terminal(self, p: Any) -> dict[str, Any]:
        project_id, title = param(p, "projectId", str), optional_param(p, "title", str)
        terminal_id = optional_param(p, "terminalId", str)
        # A new terminal opens behind, as a task does; AiTerm raises it once it is there.
        background = bool(optional_param(p, "background", bool))
        tags = {PROJECT_TAG: project_id} | ({TERMINAL_TAG: terminal_id} if terminal_id else {})
        if not terminal_id:
            return await self._create(p, tags, title or "terminal", background=background)
        # A timed-out reopen can still be creating its window when the row retries.
        # Match both tags on one live session, without inheriting a sibling's project.
        frame_param(p)
        param(p, "cwd", str)
        optional_param(p, "agentCommand", str)
        async with self._creation_lock:
            require_iterm(self.iterm)
            for session in await guard(self.iterm.snapshot()):
                if session.user_vars.get(TERMINAL_TAG) == terminal_id and session.user_vars.get(PROJECT_TAG) == project_id:
                    return {"windowId": session.window_id}
            return await self._create(p, tags, title or "terminal", background=background)

    async def create_tab(self, p: Any) -> dict[str, Any]:
        wid, cmd = param(p, "windowId", str), optional_param(p, "agentCommand", str)
        # A caller that knows where the tab belongs says so; otherwise it inherits, as Cmd+T does.
        cwd = optional_param(p, "cwd", str)
        # An Operator's extra worker tab (open_tab): tagged with its key beside its task's tag, and
        # opened behind your work when `background` asks for it.
        tab_key = optional_param(p, "tabKey", str)
        background = bool(optional_param(p, "background", bool))
        require_iterm(self.iterm)
        if not tab_key:
            return await self._create_tab(wid, cmd, cwd, self._window_tags(wid), background)
        # A request whose answer was lost is asked again: the tab already tagged with this key in its
        # task, or in this window when the window has no task, is the answer, never a second one.
        async with self._creation_lock:
            await guard(self.tick())
            task = self.registry.task_for_window(wid)
            existing = next((s for s in self.registry.all()
                             if s.tab_key == tab_key and (s.task_id == task if task else s.window_id == wid)), None)
            if existing:
                return {"sessionId": existing.session_id}
            return await self._create_tab(wid, cmd, cwd, self._window_tags(wid) | {TAB_TAG: tab_key}, background)

    async def create_helper_tab(self, wid: str, task: str, cwd: str, key: str, cmd: str,
                                parent: str | None = None) -> dict[str, Any]:
        """A task's helper tab (helper_tabs): always in the background, keyed as the helper chose. The key
        is new each time, so there is no earlier tab to dedupe against. Tagged with the caller's task, not
        the window's: a tab dragged into another task's window keeps its own task, and so do its helpers.
        The command is typed only once both tags are read back: the bridge keeps a tab whose tagging failed,
        and a command running there would be a helper nothing can see. Such a tab answers `tagError` instead."""
        tags = {TASK_TAG: task, TAB_TAG: key} | ({PARENT_TAG: parent} if parent else {})
        reply = await self._create_tab(wid, None, cwd, tags, True)  # ticks once made
        sid = reply["sessionId"]
        made = self.registry.get(sid)
        if made is None or made.task_id != task or made.tab_key != key:
            return {"sessionId": sid, "tagError": "iTerm2 did not keep the helper tab's tags"}
        # As for any background tab (_set_up_created): ⌃U first clears keys that landed in its shell.
        clear = "\x15" if self.typed_in(sid) else ""
        failure = await self._after_create("sending the helper command", self.iterm.send_text(sid, clear + " " + cmd + "\n"))
        await self._after_create("tick", self.tick())
        return {"sessionId": sid} | ({"commandError": failure} if failure else {})

    async def _create_tab(self, wid: str, cmd: str | None, cwd: str | None, tags: dict[str, str], background: bool) -> dict[str, Any]:
        # The iTerm2 new-session notification for this tab's session can fire
        # during create_tab's await, before we learn its session id, so gate
        # on the (already-known) window id instead.
        self._creating_in[wid] += 1
        try:
            sid = await guard(self.iterm.create_tab(wid, tags, cwd or self._anchor_cwd(wid), background=background))
        finally:
            # Counted, not a set: another tab.create into this window may still be under way.
            self._creating_in[wid] -= 1
            if not self._creating_in[wid]:
                del self._creating_in[wid]
        if wid in self._startup_windows:
            self._startup_sessions.add(sid)
        return {"sessionId": sid} | await self._set_up_created(sid, cmd)

    async def _set_up_created(self, sid: str, cmd: str | None, background: bool = False) -> dict[str, str]:
        """The background, the agent command and the tick for a window or tab iTerm2 has made.
        Each failure is logged, not answered as an error: the window exists, an error would make the app
        retry, and a retry opens a second one -- window.createTerminal has no dedupe at all. An agent
        command that could not be typed is said in the reply, as `commandError`, for the app's launch of
        an Operator's worker to say the launch failed and why; the reply is otherwise as it always was."""
        self._self_created.add(sid)
        async with self._background_lock:
            if self.match_iterm_background:
                await self._after_create("matching the look", self._apply_look([sid], True))
        if cmd:
            # Typed while the shell may still be starting, where a one-key prompt can take the first
            # key: Oh My Zsh's "update? [Y/n]" once ran `laude`. A leading space is the key to lose
            # -- there it answers "remind me later" -- and the shell's lexer skips leading blanks, so
            # the command runs as typed. A prompt that reads a whole line is not helped. Under zsh's
            # HIST_IGNORE_SPACE (Oh My Zsh sets it; bash's is HISTCONTROL=ignorespace) the command
            # also stays out of the history, as a redirect's `cd` does, though up-arrow recalls it
            # until the next command.
            # A background window was asked for unselected; keys that landed in its new shell anyway, meant for
            # the window you were in, would garble the command (T3's launch): ⌃U clears the line first.
            clear = "\x15" if background and self.typed_in(sid) else ""
            failure = await self._after_create("sending the agent command", self.iterm.send_text(sid, clear + " " + cmd + "\n"))
        else:
            failure = None
        await self._after_create("tick", self.tick())
        return {"commandError": failure} if failure else {}

    @staticmethod
    async def _after_create(step: str, coro: Awaitable[Any]) -> str | None:
        """Runs `step`; its failure, logged, is returned as a sentence (the exception's own words), else None."""
        try:
            await coro
        except Exception as exc:  # the window exists either way
            log.exception("%s after creating a window or tab failed", step)
            return str(exc) or type(exc).__name__
        return None

    async def set_match_iterm_background(self, p: Any) -> dict[str, Any]:
        """The look's switch and the sidebar's scale, applied to every AiTerm session. The app sends it on
        a change of either and on each connection to iTerm2."""
        enabled = bool(optional_param(p, "matchItermBackground", bool))
        scale = interface_scale_param(p)
        async with self._background_lock:
            require_iterm(self.iterm)
            # Refresh first: an iTerm2 tab created just before this request belongs to its tagged
            # window even if the regular two-second poll has not observed it yet.
            await guard(self.tick())
            session_ids = [s.session_id for s in self.registry.all() if self.owns(s)]
            await guard(self._apply_look(session_ids, enabled, scale))
            self.match_iterm_background, self.interface_scale = enabled, scale
        return {}

    def owns(self, session: SessionInfo) -> bool:
        """Whether a session has AiTerm's look when it is on: a task's or project's, or a tab of the window
        AiTerm's launch opened."""
        return bool(session.task_id or session.project_id or session.session_id in self._startup_sessions)

    async def _apply_look(self, session_ids: list[str], enabled: bool, scale: float | None = None) -> None:
        """Under the placement lock, which the look's frame restore needs (see `_placement_lock`). Callers
        hold the background lock first; nothing holds the placement lock and waits for the background one."""
        async with self._placement_lock:
            await self.iterm.set_aiterm_look(session_ids, enabled, self.interface_scale if scale is None else scale)

    def ownership_changed(self, session_ids: list[str]) -> None:
        """Called from a snapshot: these sessions joined or left AiTerm's windows. They get the look, or
        lose it, in a task of their own, once the background lock is free."""
        self._look_pending.update(session_ids)
        if self._look_pending_task is None or self._look_pending_task.done():
            self._look_pending_task = asyncio.get_running_loop().create_task(self._apply_pending_look())

    async def _apply_pending_look(self) -> None:
        # Until nothing is pending: a move noted while a pass awaits iTerm2 finds this task still running.
        while self._look_pending:
            await self._apply_pending_once()

    async def _apply_pending_once(self) -> None:
        async with self._background_lock:
            pending, self._look_pending = self._look_pending, set()
            if not self.iterm.is_connected():
                return
            owned = {s.session_id for s in self.registry.all() if s.session_id in pending and self.owns(s)}
            try:
                if owned and self.match_iterm_background:
                    await self._apply_look(sorted(owned), True)
                # Whatever the switch: one that left and still has the look keeps it otherwise, since a
                # toggle turning it off restores only the sessions that are AiTerm's when it runs.
                if left := sorted(pending - owned):
                    await self._apply_look(left, False)
            except Exception:  # a session that closed meanwhile, or iTerm2 gone: the next toggle or connect re-applies
                log.exception("giving moved sessions the look failed")

    def _anchor_cwd(self, window_id: str, exclude: str | None = None) -> str | None:
        """The directory a new tab in this window should inherit.

        The tab that was active when it was opened, and *that tab's agent's* directory when
        it has one — pressing Cmd+T next to a Claude that has moved into a worktree means
        "give me a shell where it is". Uses the window's first session when no active tab is available."""
        sid = self.registry.active_for_window(window_id)
        anchor = self.registry.get(sid) if sid and sid != exclude else None
        if anchor is None:
            anchor = next((s for s in self.registry.all() if s.window_id == window_id and s.session_id != exclude), None)
        if anchor is None:
            return None
        return anchor.agent_cwd or anchor.cwd or None

    def _window_tags(self, window_id: str) -> dict[str, str]:
        """The AiTerm tags a window is known by: `aiterm_task` for a task
        window, `aiterm_project` and `aiterm_terminal` for one opened by
        window.createTerminal. Empty means the window is not ours."""
        tags: dict[str, str] = {}
        if task := self.registry.task_for_window(window_id):
            tags[TASK_TAG] = task
        if project := self.registry.project_for_window(window_id):
            tags[PROJECT_TAG] = project
        if terminal := self.registry.terminal_for_window(window_id):
            tags[TERMINAL_TAG] = terminal
        return tags

    async def set_titles(self, p: Any) -> dict[str, Any]:
        """Apply branch titles only to sessions belonging to an AiTerm-managed window.

        The app resolves git branches because it already owns the same cache used by the sidebar.
        A session can disappear between that resolution and this request, so stale ids are skipped
        instead of failing the rest of the batch.
        """
        items = optional_param(p, "titles", list) or []
        async with self._titles_lock:
            return await self._set_titles(items)

    async def _set_titles(self, items: list[Any]) -> dict[str, Any]:
        require_iterm(self.iterm)
        wanted: dict[str, str] = {}
        for item in items:
            if not isinstance(item, dict):
                continue
            session_id, title = item.get("sessionId"), item.get("title")
            if not isinstance(session_id, str) or not isinstance(title, str) or not title:
                continue
            session = self.registry.get(session_id)
            if session is None or not (session.task_id or session.project_id):
                continue
            # Each title requires iTerm2 calls; one already on its tab is not applied again.
            if self._applied_titles.get(session_id) != title:
                wanted[session_id] = title
        if not wanted:
            return {"changed": 0}
        # One request at a time holds `_titles_lock`, so one set serves.
        self._titles_in_flight = set(wanted)
        try:
            applied = await self.iterm.set_session_titles(wanted)
        except ItermUnavailable as exc:
            raise RpcError(protocol.ITERM_UNAVAILABLE, str(exc)) from exc
        finally:
            in_flight, self._titles_in_flight = self._titles_in_flight, set()
        self._applied_titles.update({session_id: wanted[session_id] for session_id in applied if session_id in in_flight})
        return {"changed": len(applied)}

    async def on_new_session(self, session_id: str) -> None:
        try:
            # Sessions the daemon itself just created (window.createTask/
            # createTerminal, tab.create) already got their agent command (if
            # any) sent directly to their known session id in _create/
            # create_tab. Tagging and cd-redirecting here as well would
            # race that command, so skip it for those.
            if session_id in self._self_created:
                self._self_created.discard(session_id)
                await self.tick()
                return
            new = await self.iterm.session_info(session_id)
            # The daemon's own create call may have returned while `session_info`
            # was awaiting, clearing `_creating_in` and recording `session_id` in
            # `_self_created` after the check above already passed.
            if session_id in self._self_created:
                self._self_created.discard(session_id)
                await self.tick()
                return
            if new is None:
                # Not in iTerm2's answer yet, or closed already: nothing to tag, but whatever
                # else changed still reaches the registry.
                await self.tick()
                return
            if new.window_id in self._creating_in:
                # A daemon-issued tab.create is still in flight for this
                # window; its own caller already sent (or will send) the
                # agent command directly, so skip the tag+redirect to avoid
                # racing it.
                await self.tick()
                return
            # Redirect tabs in every window AiTerm owns, whether it is a
            # task window (`aiterm_task`) or a terminal window
            # (`aiterm_project`): Cmd+T inherits neither the tag nor the cwd.
            tags = {k: v for k, v in self._window_tags(new.window_id).items() if not new.user_vars.get(k)}
            if tags:
                cwd = self._anchor_cwd(new.window_id, exclude=session_id)
                await self.iterm.set_session_tags(session_id, tags)
            async with self._background_lock:
                startup = new.window_id in self._startup_windows
                if startup:
                    self._startup_sessions.add(session_id)
                if (tags or startup) and self.match_iterm_background:
                    await self._apply_look([session_id], True)
            if tags and cwd:
                await self.iterm.send_text(session_id, f" cd {shlex.quote(cwd)} && clear\n")
            await self.tick()
        except Exception:  # must not escape into the iTerm2 library's dispatch
            log.exception("on_new_session failed for %s", session_id)
