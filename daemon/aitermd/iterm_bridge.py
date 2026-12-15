# daemon/aitermd/iterm_bridge.py
"""Adapter over the official iterm2 library. Only this module imports iterm2."""
from __future__ import annotations
import asyncio
import contextlib
import functools
import json
import logging
import os
import plistlib
import subprocess
import unicodedata
from collections.abc import AsyncIterator, Awaitable, Callable, Coroutine, Iterable
from typing import Any, ParamSpec, TypeVar, cast

import iterm2
from websockets.legacy.exceptions import InvalidStatusCode

from .iterm_port import (ItermApiIncompatible as ItermApiIncompatible, ItermAuthFailed as ItermAuthFailed,
                         ItermNotRunning as ItermNotRunning, ItermPort as ItermPort,
                         ItermUnavailable as ItermUnavailable, KeystrokeCallback, TypedScreen as TypedScreen)
from .screens import screen_string as screen_string, typed_line as typed_line
from .iterm_port import SessionNotFound, TargetNotOwned, TerminalOwner
from .agents.registry import TAB_VARIABLES
from .models import PARENT_TAG, PROJECT_TAG, TAB_TAG, TASK_TAG, TERMINAL_TAG, TITLE_TAG, Frame, RawSession
from .offload import run_detached
from .process_agents import resolve_agents

log = logging.getLogger(__name__)
# The modifiers a key's effect on a CLI's input depends on: a Return held with one types a newline.
_MODIFIER_NAMES = {iterm2.api_pb2.Modifiers.CONTROL: "control", iterm2.api_pb2.Modifiers.OPTION: "option",
                   iterm2.api_pb2.Modifiers.COMMAND: "command", iterm2.api_pb2.Modifiers.SHIFT: "shift"}
# The adapters' own tab variables (`agents.TAB_VARIABLES`) after AiTerm's, and the status fields last, so positional reads
# (`_owner_tags_and_process`) stay where they are.
VARIABLES = ("commandLine", "jobPid", "autoName", "path", f"user.{TASK_TAG}", f"user.{PROJECT_TAG}", f"user.{TERMINAL_TAG}",
             f"user.{TAB_TAG}", *(f"user.{name}" for name in TAB_VARIABLES), f"user.{PARENT_TAG}", "status", "statusDetail")
# How long one bridge call may wait on iTerm2. The library resolves a request only when its reply
# arrives, and pings nothing, so an iTerm2 that hangs would hold the caller -- and a tick holds
# the service's tick lock -- for good.
ITERM_CALL_SECONDS = 10.0
# What "Use dark terminal background" paints AiTerm's windows, as 8-bit RGB: #17181B, the app's
# sidebar ground (`Palette.sidebar`), so the terminal and the sidebar read as one surface.
AITERM_BACKGROUND = (0x17, 0x18, 0x1B)
_NOT_OWNED = "The window contains unowned or other work. Move it to its own window or close it first."
P = ParamSpec("P")
T = TypeVar("T")


class _SessionGone(iterm2.rpc.RPCException):
    """iTerm2 answered SESSION_NOT_FOUND: the session closed after the hierarchy listed it. The
    only read failure that means a tab is gone rather than that reading it failed."""


def _status_detail(value: object) -> str | None:
    """One bounded, literal line from a terminal program. Preserve spaces between words across line breaks."""
    if not isinstance(value, str):
        return None
    line = " ".join("".join(c for c in value if c.isspace() or unicodedata.category(c) not in {"Cc", "Cf", "Cs"}).split())
    return line[:239] + "…" if len(line) > 240 else line or None


def _variable_values(response) -> list[Any]:
    """The decoded values of a variable response, the way `Session.async_get_variable` decodes one."""
    status = response.variable_response.status
    if status != iterm2.api_pb2.VariableResponse.Status.Value("OK"):
        name = iterm2.api_pb2.VariableResponse.Status.Name(status)
        raise (_SessionGone if name == "SESSION_NOT_FOUND" else iterm2.rpc.RPCException)(name)
    return [json.loads(value) for value in response.variable_response.values]


def _no_cookie_request(launch_if_needed: bool = False, myname: str | None = None) -> bool:
    """Stands in for the cookie request `iterm2.Connection` makes itself, and says no cookie was
    fetched. Since iterm2 2.30, `Connection.async_create` answers a 401 by asking iTerm2 for a new
    cookie through osascript, on the event loop: it could wait there on iTerm2's permission dialog,
    holding every hook ack, and it swallows the reason for a refusal. `request_cookie` asks off the
    loop and keeps the reason; told no cookie came, the library raises the 401, which `connect`
    reports as `ItermAuthFailed`. `_auth_authenticate` is private: verified against iterm2 2.30
    (pinned)."""
    return False


def request_cookie(runner_class: type | None = None) -> None:
    """Puts an API cookie in the environment for `iterm2.Connection`, the way
    `iterm2.auth.authenticate` does, but keeps the reason when iTerm2 refuses. The library swallows
    its `AuthenticationException`, and with it osascript's error, which is the only record of why.

    Built from the library's own pieces rather than a patch to them: `request_cookie_and_key`
    takes the runner class, so a factory that remembers its last runner is enough to read the
    error back afterwards."""
    if iterm2.auth.applescript_auth_disabled() or os.environ.get("ITERM2_COOKIE"):
        return
    base = runner_class or iterm2.auth.CommandLineApplescriptRunner
    runners: list = []

    def runner(script: str):
        runners.append(base(script))
        return runners[-1]

    try:
        reply = iterm2.auth.request_cookie_and_key(False, None, runner)
    except iterm2.auth.AuthenticationException as exc:
        if str(exc) == "iTerm2 not running":
            raise ItermNotRunning(str(exc)) from exc
        raise ItermAuthFailed(_applescript_error(runners[-1]) or str(exc)) from exc
    except Exception as exc:  # the library's own error parsing raises on stderr it cannot match
        raise ItermAuthFailed((_applescript_error(runners[-1]) if runners else None) or f"cookie request failed: {exc}") from exc
    cookie, _, key = reply.partition(" ")
    if not cookie or not key:
        # Never echo the reply: half of a cookie is still a credential.
        raise ItermAuthFailed("iTerm2 answered the cookie request with something other than a cookie and key")
    use_cookie(cookie, key)


def _applescript_error(runner) -> str | None:
    """`execution error: Not authorized to send Apple events to iTerm2. (-1743)`, or osascript's raw
    stderr when the library's parser cannot split it into a message and a code."""
    try:
        reason, code = runner.get_error_reason(), runner.get_error()
    except Exception:  # noqa: BLE001 - the library's regexes return None on unexpected output
        reason = code = None
    if reason:
        return f"{reason} ({code})"
    return (getattr(runner, "_error", "") or "").strip() or None


ITERM_BUNDLE_ID = "com.googlecode.iterm2"
# Where iTerm2 is installed, short of asking Spotlight: its own download and Homebrew use the first.
_ITERM_BUNDLES = ("/Applications/iTerm.app", "~/Applications/iTerm.app")
# Found once per process. Only the location is kept: an update replaces the bundle in place, so its
# version is read again on every connect.
_located_bundle: str | None = None


def _locate_iterm() -> str | None:
    """iTerm2's bundle, where it is usually installed, else wherever Spotlight has it. Nothing here
    may start an AppleEvent client: macOS counts every process AiTerm starts as AiTerm, and an
    osascript -- even a Standard Additions lookup -- checked in with a Dock icon of its own on every
    connect. `mdfind` only queries the Spotlight index."""
    global _located_bundle
    if _located_bundle is not None and os.path.isdir(_located_bundle):
        return _located_bundle
    _located_bundle = next((path for path in map(os.path.expanduser, _ITERM_BUNDLES) if os.path.isdir(path)), None)
    if _located_bundle is None:
        try:
            out = subprocess.run(["mdfind", f"kMDItemCFBundleIdentifier == '{ITERM_BUNDLE_ID}'"],
                                 capture_output=True, text=True, timeout=5, check=True).stdout
        except (OSError, subprocess.SubprocessError):
            return None
        _located_bundle = next((line.strip() for line in out.splitlines() if line.strip()), None)
    return _located_bundle


def installed_version() -> str | None:
    """iTerm2's marketing version, e.g. `3.7.2`, from its bundle. The API has no app-scope variable
    for it: asking for `version` answers None."""
    bundle = _locate_iterm()
    if bundle is None:
        return None
    try:
        with open(os.path.join(bundle, "Contents", "Info.plist"), "rb") as f:
            version = plistlib.load(f).get("CFBundleShortVersionString")
    except (OSError, plistlib.InvalidFileException):
        return None
    return str(version) if version else None


async def _call(coro: Awaitable[T]) -> T:
    try:
        async with asyncio.timeout(ITERM_CALL_SECONDS):
            return await coro
    except TimeoutError as exc:
        raise ItermUnavailable(f"iTerm2 did not answer within {ITERM_CALL_SECONDS:g}s") from exc


def _bounded(method: Callable[P, Awaitable[T]]) -> Callable[P, Coroutine[Any, Any, T]]:
    """A port method under `_call`'s deadline, however many requests it makes."""
    @functools.wraps(method)
    async def bounded(*args: P.args, **kwargs: P.kwargs) -> T:
        return await _call(method(*args, **kwargs))
    return bounded


def _mutating(method: Callable[P, Awaitable[T]]) -> Callable[P, Coroutine[Any, Any, T]]:
    """Keep another task's mutation out of an ownership-check/close transaction."""
    @functools.wraps(method)
    async def serialized(*args: P.args, **kwargs: P.kwargs) -> T:
        bridge = cast(ItermBridge, args[0])
        async with bridge._mutation():
            return await method(*args, **kwargs)
    return serialized


def _fail_pending_requests(conn: iterm2.Connection) -> None:
    """Fails the requests still waiting on a closed connection. The library parks each one in
    `Connection.__receivers` until a reply matches it, and its reader stops when the socket dies
    without failing them, so each would otherwise wait out `ITERM_CALL_SECONDS`. That list is
    private: verified against iterm2 2.30 (pinned), and left alone if it has moved."""
    with contextlib.suppress(AttributeError, TypeError, ValueError):
        receivers = conn._Connection__receivers  # type: ignore[attr-defined]
        for _match, future in receivers:
            if not future.done():
                future.set_exception(ItermUnavailable("iTerm2 closed the connection"))
        receivers.clear()


def _drop_notification_handlers(bridge: object) -> None:
    """Removes every notification handler bound to `bridge` or to an iterm2 App, locally.

    The library keeps its handlers in process-wide lists that outlive the connection they were
    subscribed on: each connect added the bridge's three again and a new App's five, so a window
    focus was reported once per connection so far, and a dead App's handler, refreshing over its
    closed socket, raised and cut short the rest of its list. `async_unsubscribe` would ask iTerm2
    over that dead socket; iTerm2 forgets a closed connection's subscriptions by itself. Matched by
    owner rather than by the subscribe tokens, which miss what a failed setup leaves: the library
    registers a handler before its request and keeps it if the request raises, and an App whose
    construction failed is never returned at all. `_handlers` is private: verified against
    iterm2 2.30 (pinned)."""
    def ours(handler: object) -> bool:
        owner = getattr(handler, "__self__", None)
        return owner is bridge or isinstance(owner, iterm2.app.App)

    with contextlib.suppress(AttributeError):
        _drop_handlers(ours)


def _drop_app_refresh_handlers(app: iterm2.App) -> None:
    """Removes the App's own handlers that refresh the hierarchy, so only the bridge refreshes it,
    under `_refresh_lock`: the App refreshes itself on every new and terminated session, and when
    focus moves to a tab or session it does not know yet. `App.async_refresh` returns at once, the
    tree untouched, while another is in flight, so a Cmd+T whose focus change is dispatched before
    its new-session notification would hand `session_info` the tree from before the tab, and the tab
    would never be tagged. Each also cost three requests. What keeps the cached hierarchy `_found`
    reads current is then the bridge's own refreshes, each under the lock: the `session_info` and
    tick a new session prompts, the tick a terminated one prompts, the service's poll, and `_found`'s
    own refresh on a miss. The layout-change handler stays, as it costs no request: it edits the tree
    from the notification itself. The focus the App tracks between refreshes goes stale, and nothing
    here reads it: `_placed` reads the focus a refresh has just fetched. `_handlers` and
    `_async_focus_change` are private: verified against iterm2 2.30 (pinned), and nothing is removed
    if either has moved."""
    with contextlib.suppress(AttributeError):
        refreshing = {app.async_refresh, app._async_focus_change}
        _drop_handlers(refreshing.__contains__)


def _drop_handlers(drop: Callable[[object], bool]) -> None:
    """Removes every registered notification handler `drop` picks, and each list it empties.
    `_handlers` is private: its callers check it is still there."""
    handlers = iterm2.notifications._handlers
    for key, registered in list(handlers.items()):
        # A new list, not an edit in place: a dispatch may be iterating the old one.
        if kept := [handler for handler in registered if not drop(handler)]:
            handlers[key] = kept
        else:
            del handlers[key]


async def _get_app(conn: iterm2.Connection) -> iterm2.App:
    app = await iterm2.async_get_app(conn)
    if app is None:
        raise ItermUnavailable("iTerm2 returned no app")
    return app


def _iterm_frame(frame: Frame) -> iterm2.Frame:
    # Typed as int, but iTerm2 receives the frame as JSON: a fractional point is kept, not truncated.
    return iterm2.Frame(iterm2.Point(frame.x, frame.y), iterm2.Size(frame.w, frame.h))  # type: ignore[arg-type]


def scaled_font(font: str, scale: float) -> str | None:
    """iTerm2's font setting, `"<PostScript name> <size>"`, at `scale`: the size to one decimal, which
    iTerm2 takes as it is (probed: 13 × 1.15 sets 14.9). At 1 the setting as it was. None for a value
    that does not end in a size, which is left alone."""
    name, _, size = font.rpartition(" ")
    try:
        points = float(size)
    except ValueError:
        return None
    if not name or points <= 0:
        return None
    return font if scale == 1 else f"{name} {round(points * scale, 1):g}"


def _profile_guid(profile: Any) -> str | None:
    """The stored profile a session's profile came from: `original_guid` once the session has local
    changes (every window AiTerm opens has its directory set), else its own `guid`."""
    guid = getattr(profile, "original_guid", None) or getattr(profile, "guid", None)
    return guid if isinstance(guid, str) and guid else None


def _session_gone(exc: Exception) -> bool:
    """Whether a session call failed because the tab has closed: the bridge's own lookup, or the SDK
    answering a profile read or write with `RPCException("SESSION_NOT_FOUND")`."""
    return isinstance(exc, SessionNotFound) or (isinstance(exc, iterm2.rpc.RPCException)
                                                and exc.args[:1] == ("SESSION_NOT_FOUND",))


def _same_frame(a: iterm2.Frame, b: iterm2.Frame) -> bool:
    return (a.origin.x, a.origin.y, a.size.width, a.size.height) == (b.origin.x, b.origin.y, b.size.width, b.size.height)


def _in_directory(cwd: str) -> iterm2.LocalWriteOnlyProfile:
    """The profile a new window or tab opens with: its session starts in `cwd`."""
    prof = iterm2.LocalWriteOnlyProfile()
    prof.set_initial_directory_mode(iterm2.InitialWorkingDirectory.INITIAL_WORKING_DIRECTORY_CUSTOM)
    prof.set_custom_directory(cwd)
    return prof


async def _close(conn: iterm2.Connection) -> None:
    # The library's own reader (`async_create` starts it, under a private name) prints a traceback
    # when the socket closes under it, and iTerm2 is often slow to answer the close: cancelled
    # first, it stops quietly.
    if (reader := getattr(conn, "_Connection__dispatch_forever_future", None)) is not None:
        reader.cancel()
        await asyncio.gather(reader, return_exceptions=True)
    with contextlib.suppress(Exception):
        if conn.websocket is not None:
            await conn.websocket.close()


def use_cookie(cookie: str, key: str) -> None:
    """A cookie and key the app fetched from iTerm2, for the next `iterm2.Connection`. With one in
    the environment, `request_cookie` asks iTerm2 nothing itself, so no osascript runs."""
    os.environ["ITERM2_COOKIE"], os.environ["ITERM2_KEY"] = cookie, key


def _forget_cookie() -> None:
    os.environ.pop("ITERM2_COOKIE", None)
    os.environ.pop("ITERM2_KEY", None)


def _is_auth_rejection(exc: BaseException) -> bool:
    """HTTP 401 on the websocket upgrade. websockets 17 raises `InvalidStatus`, carrying a response;
    the legacy `InvalidStatusCode` carried the code directly."""
    response = getattr(exc, "response", None)
    return getattr(response, "status_code", getattr(exc, "status_code", None)) == 401


# A session where the hierarchy has it: its window, its tab's index, and whether it is that window's
# current session.
_Placement = tuple[iterm2.Session, str, int, bool]


class ItermBridge:
    def __init__(self) -> None:
        self._conn: iterm2.Connection | None = None
        self._key_conn: iterm2.Connection | None = None
        self._new_cbs: list[Callable[[str], Awaitable[None]]] = []
        self._closed_cbs: list[Callable[[str], Awaitable[None]]] = []
        self._activated_cbs: list[Callable[[str], Awaitable[None]]] = []
        self._keystroke_cbs: list[KeystrokeCallback] = []
        self._disc_cbs: list[Callable[[], Awaitable[None]]] = []
        self._watch_task: asyncio.Task | None = None
        self._refresh_lock = asyncio.Lock()
        self._mutation_lock = asyncio.Lock()
        self._mutation_owner: asyncio.Task[Any] | None = None
        # The hierarchy as `_app` last fetched it, so a command that needs one window or session by
        # id looks there first. It is as fresh as the bridge's last refresh: a new or terminated
        # session prompts one, the service's poll makes one every two seconds, and `_found` makes
        # one when it misses (see `_drop_app_refresh_handlers`).
        self._tree: iterm2.App | None = None
        # The original profile is retained only for a live session. The Interface toggle changes
        # sessions, not a user-owned iTerm2 profile; holding the full pre-change profile is what
        # lets turning it off restore the terminal's own colours and font.
        self._background_restore_profiles: dict[str, iterm2.profile.Profile] = {}

    @contextlib.asynccontextmanager
    async def _mutation(self) -> AsyncIterator[None]:
        task = asyncio.current_task()
        if self._mutation_owner is task:
            yield
            return
        await _call(self._mutation_lock.acquire())
        self._mutation_owner = task
        try:
            yield
        finally:
            self._mutation_owner = None
            self._mutation_lock.release()

    def exclusive(self) -> contextlib.AbstractAsyncContextManager[None]:
        """The mutation lock for a caller's check-and-send (ItermPort.exclusive). Without it, a send
        that waits behind another task's mutation lands up to a deadline after the check it relied on."""
        return self._mutation()

    @contextlib.asynccontextmanager
    async def _ownership_transaction(self, conn: iterm2.Connection) -> AsyncIterator[None]:
        transaction = iterm2.Transaction(conn)

        async def abandon() -> None:
            # 2.30 clears this only after end_transaction answers. An uncertain transaction
            # requires a closed connection; it must not poison the next connection's setup.
            with contextlib.suppress(AttributeError):
                if iterm2.transaction.gCURRENT_TRANSACTION is transaction:
                    iterm2.transaction.gCURRENT_TRANSACTION = None
            await _close(conn)

        try:
            await transaction.__aenter__()
        except BaseException:
            await abandon()
            raise
        try:
            yield
        finally:
            try:
                # The body's timeout may already have fired. Cleanup needs a deadline of its
                # own, or cancellation could wait forever for iTerm2's end-transaction reply.
                await _call(transaction.__aexit__(None, None, None))
            except BaseException:
                await abandon()
                raise

    # -- connection -------------------------------------------------------
    async def connect(self) -> str | None:
        """Connect without letting the library's version refusal stop the daemon. In iterm2 2.30
        (pinned), `Connection.async_create` calls `sys.exit(1)` inside its `InvalidStatusCode`
        handler for HTTP 406. Python preserves that refusal as SystemExit's `__context__`, so
        checking both it and the exit code catches only this case, without patching process-wide
        `sys.exit` or swallowing unrelated exits and KeyboardInterrupt."""
        # Asked for here, not by the library, so a refusal comes back with its reason. With a
        # cookie already in the environment the library then makes no AppleScript request itself.
        # osascript can take seconds, or wait on a permission dialog: keep it off the event loop.
        iterm2.connection._auth_authenticate = _no_cookie_request
        await run_detached(request_cookie)
        try:
            conn = await iterm2.Connection.async_create()
        except SystemExit as exc:
            refusal = exc.__context__
            if exc.code != 1 or not isinstance(refusal, InvalidStatusCode) or refusal.status_code != 406:
                raise
            raise ItermApiIncompatible(
                "iTerm2 refused the connection (HTTP 406): AiTerm's Python API library is "
                "incompatible with this version of iTerm2. Update AiTerm and iTerm2, then try again."
            ) from exc
        except Exception as exc:  # the library raises several types here
            if _is_auth_rejection(exc):
                # The library drops a rejected cookie only on its own retry, which
                # `_no_cookie_request` turns down. Left in place, it would be presented forever.
                _forget_cookie()
                raise ItermAuthFailed(f"iTerm2 rejected the API cookie ({exc})") from exc
            raise ItermUnavailable(str(exc)) from exc
        # Spent: iTerm2 cookies are single-use, and one left in the environment would be presented
        # on the next connect, refused with a 401, and reported as a refusal.
        _forget_cookie()
        self._forget_app()
        # Published before subscribing: a notification can arrive during setup (a Cmd+T), and its
        # handler needs the connection. A failed setup takes it back, so the bridge is disconnected.
        self._conn = conn
        try:
            await _call(self._subscribe(conn))
        except Exception as exc:  # a half-open connection is no connection
            if self._conn is conn:
                self._conn = None
            self._forget_app()
            await _close(conn)
            raise ItermUnavailable(f"iTerm2 connection setup failed: {exc}") from exc
        # `async_create()` already runs the library's own reader task, and a second
        # `_async_dispatch_forever` would race it for `recv()` (verified live), so disconnection is
        # detected via `websocket.wait_closed()` instead. The watcher captures `conn` so an old
        # socket closing cannot clear a newer connection, and is strongly referenced so it cannot
        # be garbage-collected mid-await.
        if self._watch_task is not None:
            self._watch_task.cancel()
        self._watch_task = asyncio.get_running_loop().create_task(self._watch(conn))
        return await run_detached(installed_version)

    def _forget_app(self) -> None:
        self._tree = None
        # The library's App singleton is bound to the connection that built it, and only
        # `Connection.run()`'s disconnect callbacks reset it -- which this daemon never uses.
        iterm2.app.invalidate_app()
        _drop_notification_handlers(self)

    async def _subscribe(self, conn: iterm2.Connection) -> None:
        await iterm2.notifications.async_subscribe_to_new_session_notification(conn, self._on_new)
        await iterm2.notifications.async_subscribe_to_terminate_session_notification(conn, self._on_closed)
        await iterm2.notifications.async_subscribe_to_focus_change_notification(conn, self._on_focus)
        # Every session's key-downs, for when you last typed in one and whether its input may hold
        # unsent text (keystrokes.TypingGuard). A monitor reports a key and lets it through, unlike a
        # keystroke filter. A refused monitor leaves wake delivery disabled.
        self._key_conn = None
        try:
            await iterm2.notifications.async_subscribe_to_keystroke_notification(conn, self._on_keystroke)
        except iterm2.notifications.SubscriptionException as exc:
            log.warning("iTerm2 refused the keystroke monitor (%s): wake delivery is disabled", exc)
        else:
            self._key_conn = conn
        # Under the lock `_app` takes: a notification handler asking for the app meanwhile would
        # otherwise build a second one.
        async with self._refresh_lock:
            _drop_app_refresh_handlers(await _get_app(conn))

    def keystroke_epoch(self) -> object | None:
        return self._conn if self._conn is self._key_conn else None

    def is_connected(self) -> bool:
        return self._conn is not None

    async def close(self) -> None:
        """Stops watching the connection, then closes it: on shutdown the socket closing is no
        disconnect, and the reconnect loop one would start could launch iTerm2."""
        if (task := self._watch_task) is not None:
            self._watch_task = None
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        if (conn := self._conn) is not None:
            self._conn = None
            self._forget_app()
            await _close(conn)

    async def _watch(self, conn: iterm2.Connection) -> None:
        try:
            # A connection without a websocket is as good as a closed one.
            if conn.websocket is not None:
                await conn.websocket.wait_closed()
        except Exception:  # noqa: BLE001 - treat any failure here as a disconnect too
            pass
        _fail_pending_requests(conn)
        if self._conn is conn:
            self._conn = None
            self._forget_app()
            for cb in self._disc_cbs:
                try:
                    await cb()
                except Exception:  # every subscriber must learn the connection ended
                    log.exception("disconnect callback failed")

    async def _on_new(self, _conn, notif) -> None:
        for cb in self._new_cbs:
            await cb(notif.session_id)

    async def _on_closed(self, _conn, notif) -> None:
        self._background_restore_profiles.pop(notif.session_id, None)
        for cb in self._closed_cbs:
            await cb(notif.session_id)

    async def _on_focus(self, _conn, notif) -> None:
        # iTerm2 emits several focus changes (application, tab and pane as well as window).
        # A window event means it became key, or remains the current terminal while another iTerm2
        # panel has focus. Both should keep the matching sidebar row selected; a resigned-key event
        # deliberately does not clear it because the sidebar remains useful while another app is
        # frontmost.
        if not notif.HasField("window"):
            return
        resigned = iterm2.api_pb2.FocusChangedNotification.Window.TERMINAL_WINDOW_RESIGNED_KEY
        if notif.window.window_status == resigned:
            return
        for cb in self._activated_cbs:
            await cb(notif.window.window_id)

    async def _on_keystroke(self, _conn, notif) -> None:
        if not notif.session:
            return
        modifiers = frozenset(name for modifier in notif.modifiers if (name := _MODIFIER_NAMES.get(modifier)))
        for cb in self._keystroke_cbs:
            await cb(notif.session, notif.characters, modifiers)

    def on_new_session(self, cb): self._new_cbs.append(cb)
    def on_session_closed(self, cb): self._closed_cbs.append(cb)
    def on_window_activated(self, cb): self._activated_cbs.append(cb)
    def on_keystroke(self, cb): self._keystroke_cbs.append(cb)
    def on_disconnect(self, cb): self._disc_cbs.append(cb)

    # -- helpers ----------------------------------------------------------
    def _require(self) -> iterm2.Connection:
        if self._conn is None:
            raise ItermUnavailable("not connected")
        return self._conn

    async def _app(self) -> iterm2.App:
        # Every call refreshes the whole hierarchy over the socket (three requests): a batch fetches
        # it once, and a command that needs one object by id asks `_found` instead. One at
        # a time: `App.async_refresh` returns at once, the tree untouched, while another is in
        # flight, so a new-session handler overlapping a tick would read a tree without its session.
        async with self._refresh_lock:
            self._tree = await _get_app(self._require())
            return self._tree

    async def _found(self, find: Callable[[iterm2.App], T | None]) -> T | None:
        """What `find` gets from the hierarchy as last fetched, and only when it finds nothing there
        the hierarchy as it is now: the window or tab it wants may be one iTerm2 has not announced yet."""
        self._require()
        if (tree := self._tree) is not None and (found := find(tree)) is not None:
            return found
        return find(await self._app())

    async def _window(self, window_id: str, fresh: bool = False) -> iterm2.Window:
        """With `fresh`, the window as the hierarchy has it now rather than as last fetched."""
        if fresh:
            w = (await self._app()).get_window_by_id(window_id)
        else:
            w = await self._found(lambda app: app.get_window_by_id(window_id))
        if w is None:
            raise SessionNotFound(window_id)
        return w

    async def _sessions(self, ids: Iterable[str], *, fresh: bool = False) -> AsyncIterator[tuple[str, iterm2.Session | None]]:
        """Look up a batch in order, refreshing at most once; a missing session stays None.

        Title batches request a fresh tree because a closed or moved session's cached tab can be stale.
        Other commands reuse the cached hierarchy until their first miss.
        """
        app = await self._app() if fresh else self._tree
        for session_id in ids:
            session = app.get_session_by_id(session_id) if app is not None else None
            if session is None and not fresh:
                app, fresh = await self._app(), True
                session = app.get_session_by_id(session_id)
            yield session_id, session

    async def _session(self, session_id: str, app: iterm2.App | None = None) -> iterm2.Session:
        """With `app`, the session in that hierarchy: a batch has fetched it already."""
        if app is None:
            self._require()
            _, s = await anext(self._sessions([session_id]))
        else:
            s = app.get_session_by_id(session_id)
        if s is None:
            raise SessionNotFound(session_id)
        return s

    @staticmethod
    async def _tag(session: iterm2.Session, tags: dict[str, str]) -> None:
        for k, v in tags.items():
            await session.async_set_variable(f"user.{k}", v)

    # -- commands ---------------------------------------------------------
    # Making a window or tab and setting it up are bounded separately. Once iTerm2 has made it, its
    # ids are returned whatever the setup meets: an error would make the app retry, and a retry
    # opens a second one.
    @_mutating
    async def create_window(self, cwd: str, title: str, tags: dict[str, str], frame: Frame,
                            background: bool = False) -> tuple[str, str]:
        # The focus as the last refresh read it: the daemon ticks just before it creates a task window.
        before = self._focus()
        win, session = await _call(self._new_window(cwd, title, select=not background))
        try:
            await _call(self._set_up_window(win, session, tags, frame, background, before))
        except Exception:  # the window exists either way
            log.exception("iTerm2 made window %s but setting it up failed", win.window_id)
        return win.window_id, session.session_id

    async def _new_window(self, cwd: str, title: str, select: bool = True) -> tuple[iterm2.Window, iterm2.Session]:
        prof = _in_directory(cwd)
        prof.set_name(f"AiTerm · {title}")
        return await self._make(None, prof, select=select)

    def _focus(self) -> tuple[bool, str | None]:
        """Whether iTerm2 was the active app and which of its windows had keyboard focus, as the last
        refresh read them (`App.async_refresh` fetches the focus with the hierarchy)."""
        tree = self._tree
        if tree is None:
            return False, None
        return bool(getattr(tree, "app_active", False)), getattr(tree, "current_terminal_window_id", None)

    async def _set_up_window(self, win: iterm2.Window, session: iterm2.Session, tags: dict[str, str], frame: Frame,
                             background: bool, before: tuple[bool, str | None] = (False, None)) -> None:
        # A window opened in the background -- a task an operator starts, the Operator's chat -- was asked for
        # unselected, as an open_tab's tab is, and goes back behind your work before anything else is done to it.
        if background:
            await self._keep_behind(win, before)
        await self._tag(session, tags)
        await win.async_set_frame(_iterm_frame(frame))
        if not background:
            await win.async_activate()

    async def _keep_behind(self, win: iterm2.Window, before: tuple[bool, str | None]) -> None:
        """iTerm2 makes a brand-new window key and orders it front even unselected (`-[PseudoTerminal insertTab:]`
        with one tab): it lands on top of the window you were working in and takes its keys. The window that had
        keyboard focus, as the tick before the create read it, is activated again before the agent command is
        typed. Also with iTerm2 not the active app: the new window would otherwise be the one your keys land in
        when you switch back. Activating a window does not activate iTerm2: probed live, with another app in
        front iTerm2 stays behind it and its windows keep their order, and switching back finds your window key.
        Only that one window is ordered back: others the new window covers stay covered."""
        _active, previous = before
        tree = self._tree
        if previous is None or previous == win.window_id or tree is None:
            return
        if (back := tree.get_window_by_id(previous)) is not None:
            log.info("Window %s opened in the background; ordering window %s back in front of it", win.window_id, previous)
            await back.async_activate()

    @_mutating
    async def create_tab(self, window_id: str, tags: dict[str, str], cwd: str | None = None,
                         background: bool = False) -> str:
        session = await _call(self._new_tab(window_id, cwd, background))
        try:
            await _call(self._tag(session, tags))
        except Exception:  # the tab exists either way
            log.exception("iTerm2 made tab %s but tagging it failed", session.session_id)
        return session.session_id

    async def _new_tab(self, window_id: str, cwd: str | None, background: bool = False) -> iterm2.Session:
        # With no anchor known yet, the window's first tab gives the directory, so it is read from the
        # hierarchy as it is now: the cached one can be a tick old, its first tab closed or dragged away since.
        win = await self._window(window_id, fresh=cwd is None)
        if cwd is None and (first := win.tabs[0].current_session if win.tabs else None):
            cwd = await first.async_get_variable("path")
        return (await self._make(window_id, _in_directory(cwd or os.path.expanduser("~")), select=not background))[1]

    async def _make(self, window_id: str | None, prof: iterm2.LocalWriteOnlyProfile,
                    select: bool = True) -> tuple[iterm2.Window, iterm2.Session]:
        """A new tab in `window_id`, or a new window when None, and its session. The request the
        library's `Window.async_create` and `async_create_tab` make, but the new session is found
        through `_app`: theirs refresh outside `_refresh_lock`, and one that overlaps a tick's
        returns the tree from before the window or tab existed, which they report as none made.
        `select` False makes a tab in the background: its window is not ordered front, nor the tab
        selected -- a tab an operator's worker opens stays behind your work."""
        answer = await iterm2.rpc.async_create_tab(self._require(), window=window_id, profile_customizations=prof.values,
                                                   select=select)
        reply = answer.create_tab_response
        if reply.status != iterm2.api_pb2.CreateTabResponse.Status.Value("OK"):
            refused = iterm2.window.CreateWindowException if window_id is None else iterm2.window.CreateTabException
            raise refused(iterm2.api_pb2.CreateTabResponse.Status.Name(reply.status))
        app = await self._app()
        win, session = app.get_window_by_id(reply.window_id), app.get_session_by_id(reply.session_id)
        if win is None or session is None:
            # Its shell ended at once, or iTerm2 closed it already: there is nothing to set up.
            raise ItermUnavailable(f"iTerm2 created a {'window' if window_id is None else 'tab'} that closed at once")
        return win, session

    @_mutating
    @_bounded
    async def activate_window(self, window_id: str) -> None:
        await (await self._window(window_id)).async_activate()

    @_mutating
    @_bounded
    async def activate_session(self, session_id: str) -> None:
        """One tab brought forward: selected in its window, and that window ordered front with the keyboard.
        A task's worker tab among several, which `activate_window` alone would leave as its window last showed."""
        await (await self._session(session_id)).async_activate(select_tab=True, order_window_front=True)

    @_mutating
    @_bounded
    async def set_frame(self, window_id: str, frame: Frame) -> None:
        await (await self._window(window_id)).async_set_frame(_iterm_frame(frame))

    @_mutating
    @_bounded
    async def close_windows(self, window_ids: list[str], owner: TerminalOwner,
                            revalidate: Callable[[list[tuple[str, int | None, str | None]]], None] | None = None) -> None:
        conn = self._require()
        # Decode a fresh hierarchy with the SDK's pure protobuf-to-window constructor. No App
        # setup, notifications or broadcast-domain queries may start in this transaction.
        async with self._refresh_lock, self._ownership_transaction(conn):
            windows = await self._owned_hierarchy(conn)
            live = [wid for wid in window_ids if wid in windows]
            live_sessions: list[tuple[str, int | None, str | None]] = []
            for wid in live:
                sessions = windows[wid]
                if not sessions:
                    raise TargetNotOwned("The window has no verifiable AiTerm owner.")
                tags_list: list[dict[str, str]] = []
                for session in sessions:
                    tags, job_pid, command_line = await self._owner_tags_and_process(session)
                    tags_list.append(tags)
                    live_sessions.append((session.session_id, job_pid, command_line))
                # Judged across the window: a legacy terminal's sessions pass only together (owns_window).
                if not owner.owns_window(tags_list):
                    raise TargetNotOwned(_NOT_OWNED)
            if live and revalidate is not None:
                revalidate(live_sessions)
            if live:
                await self._close_ids(conn, windows=live)

    @_mutating
    @_bounded
    async def close_session(self, session_id: str, owner: TerminalOwner,
                            revalidate: Callable[[int | None, str | None], None] | None = None) -> None:
        conn = self._require()
        async with self._refresh_lock, self._ownership_transaction(conn):
            windows = await self._owned_hierarchy(conn)
            session = next((s for sessions in windows.values() for s in sessions if s.session_id == session_id), None)
            if session is None:
                raise SessionNotFound(session_id)
            tags, job_pid, command_line = await self._owner_tags_and_process(session)
            if not owner.matches(tags):
                raise TargetNotOwned(_NOT_OWNED)
            if revalidate is not None:
                revalidate(job_pid, command_line)
            await self._close_ids(conn, sessions=[session_id])

    @staticmethod
    async def _owned_hierarchy(conn: iterm2.Connection) -> dict[str, list[iterm2.Session]]:
        response = await iterm2.rpc.async_list_sessions(conn)
        windows: dict[str, list[iterm2.Session]] = {}
        for proto in response.list_sessions_response.windows:
            window = iterm2.Window.create_from_proto(conn, proto)
            if window is None:
                raise ItermUnavailable("Could not read the destructive target's current hierarchy")
            windows[window.window_id] = [s for tab in window.tabs for s in tab.all_sessions]
        return windows

    async def _require_owner(self, session: iterm2.Session, owner: TerminalOwner) -> None:
        if not owner.matches(await self._owner_tags(session)):
            raise TargetNotOwned(_NOT_OWNED)

    async def _owner_tags_and_process(self, session: iterm2.Session) -> tuple[dict[str, str], int | None, str | None]:
        """The session's owner tags and foreground (jobPid, commandLine) as iTerm2 holds them now; ItermUnavailable
        when they cannot be read whole."""
        try:
            values = await self._read_variables(session)
            if len(values) != len(VARIABLES):
                raise ValueError("incomplete ownership read")
            cmd = values[0] if isinstance(values[0], str) else None
            pid = int(values[1]) if values[1] else None
            tags = {key: value for key, value in zip((TASK_TAG, PROJECT_TAG, TERMINAL_TAG), values[4:7], strict=True) if value}
            return tags, pid, cmd
        except (iterm2.rpc.RPCException, ValueError, TypeError) as exc:
            raise ItermUnavailable("Could not verify the terminal's current owner") from exc

    async def _owner_tags(self, session: iterm2.Session) -> dict[str, str]:
        """The session's owner tags as iTerm2 holds them now; ItermUnavailable when they cannot be read whole."""
        tags, _, _ = await self._owner_tags_and_process(session)
        return tags

    @staticmethod
    async def _close_ids(conn: iterm2.Connection, *, windows: list[str] | None = None,
                         sessions: list[str] | None = None) -> None:
        response = await iterm2.rpc.async_close(conn, windows=windows, sessions=sessions, force=True)
        statuses = response.close_response.statuses
        if len(statuses) != len(windows or sessions or []):
            raise ItermUnavailable("iTerm2 did not confirm every requested close")
        if any(iterm2.api_pb2.CloseResponse.Status.Name(status) not in ("OK", "NOT_FOUND") for status in statuses):
            raise ItermUnavailable("iTerm2 could not close every owned target")

    @_mutating
    @_bounded
    async def send_text(self, session_id: str, text: str) -> None:
        await (await self._session(session_id)).async_send_text(text)

    @_mutating
    @_bounded
    async def set_session_tags(self, session_id: str, tags: dict[str, str]) -> None:
        await self._tag(await self._session(session_id), tags)

    @_mutating
    @_bounded
    async def set_session_titles(self, titles: dict[str, str]) -> list[str]:
        """Give tabs a literal title without disturbing the session's process title, and say which
        sessions got one; a session closed in the meantime is skipped.

        AiTerm reads ``autoName`` to infer Codex activity, so changing the session name would
        erase a useful signal. A tab override is independent, and iTerm2 also uses the active
        tab's title as the window title when the window has no separate override. Put the value in
        a variable first because ``async_set_title`` accepts an interpolated string.
        """
        applied: list[str] = []
        async for session_id, session in self._sessions(titles, fresh=True):
            if session is None or (tab := session.tab) is None:
                continue
            await tab.async_set_variable(f"user.{TITLE_TAG}", titles[session_id])
            await tab.async_set_title(f"\\(user.{TITLE_TAG})")
            applied.append(session_id)
        return applied

    @_mutating
    @_bounded
    async def set_aiterm_look(self, session_ids: list[str], enabled: bool, scale: float = 1) -> None:
        """Give the supplied AiTerm sessions the sidebar's look, or restore their own.

        The look is the sidebar's background and the session's stored profile font at `scale`, the
        factor the sidebar is drawn at. Session-local profile changes are deliberately used here.
        Updating an iTerm2 profile would also restyle terminals AiTerm does not own, and would
        persist after the preference was switched back off. The font is computed from the profile as
        iTerm2 stores it, never from the session's current, possibly already scaled one, so a tab
        enlarged with iTerm2's own ⌘+ is reset to it.

        iTerm2 keeps a session's grid when its font changes and resizes the window around it, before
        the call returns (probed). Each window the change touched is put back on the frame it had, so
        the tiling holds and the grid reflows instead. The caller serialises this against the frame
        changes it sends.
        """
        found = [(sid, s) async for sid, s in self._sessions(session_ids)]
        frames = await self._window_frames(s for _, s in found if s is not None)
        try:
            if enabled:
                for session_id, session in found:
                    if session is not None and session_id not in self._background_restore_profiles:
                        try:
                            self._background_restore_profiles[session_id] = await session.async_get_profile()
                        except (SessionNotFound, iterm2.rpc.RPCException) as exc:
                            if not _session_gone(exc):
                                raise
            stored = await self._stored_fonts(self._background_restore_profiles.get(sid) for sid, _ in found)
            for session_id, session in found:
                try:
                    if session is None:
                        raise SessionNotFound(session_id)
                    if enabled:
                        if (original := self._background_restore_profiles.get(session_id)) is None:
                            raise SessionNotFound(session_id)
                        await session.async_set_profile_properties(self._look(original, stored, scale))
                    elif original := self._background_restore_profiles.pop(session_id, None):
                        await session.async_set_profile(original)
                        # A daemon started while the look was already on (AiTerm relaunched, iTerm2 kept
                        # open) took the scaled session as its original: the stored font undoes that.
                        if (fonts := self._fonts(stored.get(_profile_guid(original) or ""), 1)).values:
                            await session.async_set_profile_properties(fonts)
                except (SessionNotFound, iterm2.rpc.RPCException) as exc:
                    # A tab can be closed between the registry snapshot and this request, also while the
                    # batch runs. It no longer needs a profile update, stale restore data should not
                    # accumulate, and the rest go on.
                    if not _session_gone(exc):
                        raise
                    self._background_restore_profiles.pop(session_id, None)
        except asyncio.CancelledError:
            # `_call`'s deadline, or the caller, gave up: iTerm2 is not answering, and a frame request now
            # would wait past the deadline with no other to stop it, holding the caller's locks.
            frames = {}
            raise
        finally:
            # Also when a session closed mid-batch: the windows already resized go back on their frames,
            # still under `_call`'s deadline.
            for window, frame in frames.values():
                with contextlib.suppress(Exception):  # a window closed meanwhile has no frame to keep
                    if not _same_frame(await window.async_get_frame(), frame):
                        await window.async_set_frame(frame)

    @classmethod
    def _look(cls, original: Any, stored: dict[str, tuple[str | None, str | None]], scale: float) -> iterm2.LocalWriteOnlyProfile:
        """The session-local change: the sidebar's background in every iTerm2 slot, so it stays fixed
        whatever iTerm2's own appearance settings, and the stored fonts at `scale`. Fonts fall back to
        the session's own from before AiTerm styled it when its profile is gone."""
        normal, non_ascii = stored.get(_profile_guid(original) or "", (None, None))
        change = cls._fonts((normal or getattr(original, "normal_font", None),
                             non_ascii or getattr(original, "non_ascii_font", None)), scale)
        color = iterm2.Color(*AITERM_BACKGROUND)
        change.set_background_color(color)
        change.set_background_color_light(color)
        change.set_background_color_dark(color)
        return change

    @staticmethod
    def _fonts(fonts: tuple[Any, Any] | None, scale: float) -> iterm2.LocalWriteOnlyProfile:
        """A change setting the normal and non-ASCII fonts at `scale`; empty for fonts not known."""
        change = iterm2.LocalWriteOnlyProfile()
        normal, non_ascii = fonts or (None, None)
        if isinstance(normal, str) and (font := scaled_font(normal, scale)):
            change.set_normal_font(font)
        if isinstance(non_ascii, str) and (font := scaled_font(non_ascii, scale)):
            change.set_non_ascii_font(font)
        return change

    async def _stored_fonts(self, originals: Iterable[Any]) -> dict[str, tuple[str | None, str | None]]:
        """Each profile's stored normal and non-ASCII font by guid, in one query. A failed query
        leaves every session on its own fonts from before AiTerm styled it."""
        guids = sorted({guid for original in originals if original is not None and (guid := _profile_guid(original))})
        if not guids:
            return {}
        try:
            found = await iterm2.PartialProfile.async_query(self._require(), guids=guids,
                                                            properties=["Guid", "Normal Font", "Non Ascii Font"])
        except Exception:
            log.warning("reading the stored fonts of profiles %s failed", guids, exc_info=True)
            return {}
        return {p.guid: (p.normal_font, p.non_ascii_font) for p in found if p.guid}

    async def _window_frames(self, sessions: Iterable[iterm2.Session]) -> dict[str, tuple[iterm2.Window, iterm2.Frame]]:
        """The windows holding `sessions`, each with its frame now, from the hierarchy they were found in."""
        frames: dict[str, tuple[iterm2.Window, iterm2.Frame]] = {}
        if (tree := self._tree) is None:
            return frames
        for session in sessions:
            window, _tab = tree.get_window_and_tab_for_session(session)
            if window is None or window.window_id in frames:
                continue
            with contextlib.suppress(Exception):  # a window closed meanwhile has no frame to keep
                frames[window.window_id] = (window, await window.async_get_frame())
        return frames

    async def _read_variables(self, session: iterm2.Session) -> list[Any]:
        """Read all session variables in one request, raising for a closed session or refusal."""
        response = await iterm2.rpc.async_variable(session.connection, session.session_id, [], list(VARIABLES))
        return _variable_values(response)

    @staticmethod
    def _placed(app: iterm2.App) -> list[_Placement]:
        placed: list[_Placement] = []
        for win in app.terminal_windows:
            current = win.current_tab.current_session if win.current_tab else None
            current_id = current.session_id if current else None
            for tab_index, tab in enumerate(win.tabs):
                # `all_sessions`, not `sessions`: the split panes leave out a floating pane and the
                # panes a maximized one hides, and an agent in either would have no row.
                placed.extend((s, win.window_id, tab_index, s.session_id == current_id) for s in tab.all_sessions)
        return placed

    @staticmethod
    def _raw_session(placement: _Placement, values: list[Any]) -> RawSession:
        s, window_id, tab_index, active = placement
        cmd, pid, title, path, task, project, terminal, tab, *adapter_vars, parent, status, detail = values
        user_vars = {k: v for k, v in ((TASK_TAG, task), (PROJECT_TAG, project), (TERMINAL_TAG, terminal), (TAB_TAG, tab),
                                     (PARENT_TAG, parent),
                                     *zip(TAB_VARIABLES, adapter_vars, strict=True)) if v}
        return RawSession(s.session_id, window_id, tab_index, cmd, int(pid) if pid else None, title or "", path or "", user_vars,
                          active=active, program_status=status if isinstance(status, str) and status else None,
                          status_detail=_status_detail(detail))

    @_bounded
    async def screen_text(self, session_id: str) -> str | None:
        """The lines a session's screen shows now, without its scrollback; None for a session that has
        closed."""
        try:
            session = await self._session(session_id)
        except SessionNotFound:
            return None
        contents = await session.async_get_screen_contents()
        return screen_string(contents.line(i).string for i in range(contents.number_of_lines))

    @_bounded
    async def typed_screen(self, session_id: str) -> TypedScreen | None:
        """One read of the session's screen, with and without its ghost text (TypedScreen); None for a session
        that has closed. iTerm2 sends the cells' styles with every screen read."""
        try:
            session = await self._session(session_id)
        except SessionNotFound:
            return None
        contents = await session.async_get_screen_contents()
        lines = [contents.line(i) for i in range(contents.number_of_lines)]
        return TypedScreen(screen_string(line.string for line in lines), screen_string(typed_line(line) for line in lines))

    @_bounded
    async def session_info(self, session_id: str) -> RawSession | None:
        """One session as `snapshot` would report it, for a new-session notification, which needs
        no other. None when iTerm2 does not have it: not listed yet, or closed already."""
        placement = next((p for p in self._placed(await self._app()) if p[0].session_id == session_id), None)
        if placement is None:
            return None
        try:
            raw = self._raw_session(placement, await self._read_variables(placement[0]))
            return (await run_detached(lambda: resolve_agents([raw])))[0]
        except _SessionGone:
            return None

    @_bounded
    async def snapshot(self) -> list[RawSession]:
        placed = self._placed(await self._app())
        # Every session's request at once, rather than one round trip after another.
        results = await asyncio.gather(*(self._read_variables(s) for s, *_ in placed), return_exceptions=True)
        # A session closed between the hierarchy and its reads is left out, and seen as closed.
        # Anything else -- another refusal, the connection lost -- fails the snapshot, and so does
        # one in which no session could be read, which would report every tab closed.
        failed = [r for r in results if isinstance(r, BaseException)]
        if fatal := next((e for e in failed if not isinstance(e, _SessionGone)), None):
            raise fatal
        if failed and len(failed) == len(placed):
            raise failed[0]
        raw = [self._raw_session(placement, values) for placement, values in zip(placed, results, strict=True)
               if not isinstance(values, BaseException)]
        return await run_detached(lambda: resolve_agents(raw))
