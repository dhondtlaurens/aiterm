# daemon/tests/test_iterm_bridge.py
"""Unit tests for ItermBridge against the real `iterm2` module's classes with
their I/O-touching entry points monkeypatched, rather than a live iTerm2."""
from __future__ import annotations
import asyncio
import contextlib
import json
import os
import plistlib
import signal
import subprocess
import sys
import types
from collections.abc import Awaitable, Set as AbstractSet
from typing import TypeVar

import iterm2
import pytest
from aitermd.iterm_port import TargetNotOwned, TerminalOwner
import websockets
from websockets.datastructures import Headers
from websockets.http11 import Response

from aitermd import iterm_bridge, process_agents
from aitermd.iterm_bridge import ItermAuthFailed, ItermBridge, ItermUnavailable, VARIABLES, request_cookie
from aitermd.iterm_port import SessionNotFound
from aitermd.models import Frame
from aitermd.process_agents import read_processes
from aitermd.sessions import SessionRegistry
from tests import captured_screens

T = TypeVar("T")


@pytest.fixture(autouse=True)
def isolated_process_table(monkeypatch):
    monkeypatch.setattr(process_agents, "read_processes", lambda: [])


class _FakeSocket:
    def __init__(self):
        self._closed = asyncio.Event()

    async def wait_closed(self):
        await self._closed.wait()

    async def close(self):
        self._closed.set()

    @property
    def closed(self) -> bool:
        return self._closed.is_set()


class _FakeConn:
    def __init__(self):
        self.websocket = _FakeSocket()


def _patch_everywhere(monkeypatch, home, name: str, value) -> None:
    """Replaces `home.name` and every binding of it an iterm2 module imported by name: the library's
    App and notifications call `async_list_sessions` and the rest as their own globals."""
    original = getattr(home, name)
    for module in list(sys.modules.values()):
        if getattr(module, "__name__", "").startswith("iterm2") and getattr(module, name, None) is original:
            monkeypatch.setattr(module, name, value)


def _bundle(tmp_path, info: dict) -> str:
    contents = tmp_path / "iTerm.app" / "Contents"
    contents.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    return str(tmp_path / "iTerm.app")


def _patch_connection(monkeypatch, tmp_path) -> list[_FakeConn]:
    conns: list[_FakeConn] = []
    # The real cookie request runs osascript, and the bundle lookup can run mdfind.
    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: None)
    bundle = _bundle(tmp_path, {"CFBundleShortVersionString": "3.7.2"})
    monkeypatch.setattr(iterm_bridge, "_locate_iterm", lambda: bundle)

    async def fake_create():
        conn = _FakeConn()
        conns.append(conn)
        return conn

    async def fake_subscribe(_conn, _cb):
        return None

    monkeypatch.setattr(iterm2.Connection, "async_create", staticmethod(fake_create))
    for name in ("new_session", "terminate_session", "focus_change", "keystroke"):
        monkeypatch.setattr(iterm2.notifications, f"async_subscribe_to_{name}_notification", fake_subscribe)
    return conns


@pytest.fixture
def patched_connect(monkeypatch, tmp_path):
    conns = _patch_connection(monkeypatch, tmp_path)

    async def fake_get_app(_conn, **_kw):
        class FakeApp:
            async def async_get_variable(self, _name):
                return None  # iTerm2 has no app-scope `version` variable
        return FakeApp()

    monkeypatch.setattr(iterm2, "async_get_app", fake_get_app)
    return conns


@pytest.fixture
def real_app_singleton(monkeypatch, tmp_path):
    """The library's own `async_get_app`, with only `App.async_construct` stubbed: the singleton
    it keeps is bound to the connection that built it, and refreshing it talks over that
    connection -- which fails once that socket is gone."""
    conns = _patch_connection(monkeypatch, tmp_path)

    class BoundApp:
        def __init__(self, connection):
            self.connection = connection

        async def async_refresh(self):
            if self.connection.websocket.closed:
                raise ConnectionError("refresh over a closed connection")

        async def async_get_variable(self, _name):
            return None

    async def construct(connection):
        return BoundApp(connection)

    monkeypatch.setattr(iterm2.app.App, "async_construct", staticmethod(construct))
    monkeypatch.setattr(iterm2.app.App, "instance", None)
    return conns


async def test_connect_reports_the_version_from_iterms_bundle(patched_connect):
    assert await ItermBridge().connect() == "3.7.2"


async def test_connect_reports_no_version_when_iterms_bundle_cannot_be_found(patched_connect, monkeypatch):
    monkeypatch.setattr(iterm_bridge, "_locate_iterm", lambda: None)
    assert await ItermBridge().connect() is None


def test_a_bundle_without_a_version_reports_none(tmp_path, monkeypatch):
    bundle = _bundle(tmp_path, {"CFBundleIdentifier": "com.googlecode.iterm2"})
    monkeypatch.setattr(iterm_bridge, "_locate_iterm", lambda: bundle)
    assert iterm_bridge.installed_version() is None


def test_an_unreadable_bundle_reports_none(tmp_path, monkeypatch):
    monkeypatch.setattr(iterm_bridge, "_locate_iterm", lambda: str(tmp_path / "Missing.app"))
    assert iterm_bridge.installed_version() is None


@pytest.fixture
def bundle_lookup(monkeypatch, tmp_path):
    """The real `_locate_iterm` over a fake filesystem and process runner: `bundles` stands in for
    /Applications, and `spotlight` is what `mdfind` prints. Every command run is recorded."""
    class Lookup:
        def __init__(self):
            self.bundles: list[str] = []
            self.spotlight = ""
            self.commands: list[list[str]] = []

    lookup = Lookup()
    monkeypatch.setattr(iterm_bridge, "_located_bundle", None)
    monkeypatch.setattr(iterm_bridge, "_ITERM_BUNDLES", lookup.bundles)

    def run(argv, **_kw):
        lookup.commands.append(argv)
        if argv[0] != "mdfind":
            raise AssertionError(f"the version lookup ran {argv[0]}")
        return subprocess.CompletedProcess(argv, 0, lookup.spotlight, "")

    monkeypatch.setattr(iterm_bridge.subprocess, "run", run)
    return lookup


def test_iterm_in_applications_is_found_without_running_anything(bundle_lookup, tmp_path):
    bundle = _bundle(tmp_path, {"CFBundleShortVersionString": "3.7.2"})
    bundle_lookup.bundles += [str(tmp_path / "Nowhere.app"), bundle]
    assert iterm_bridge.installed_version() == "3.7.2"
    assert bundle_lookup.commands == []


def test_iterm_elsewhere_is_found_through_spotlight_not_osascript(bundle_lookup, tmp_path):
    bundle = _bundle(tmp_path, {"CFBundleShortVersionString": "3.7.3"})
    bundle_lookup.spotlight = f"{bundle}\n/Volumes/Backup/iTerm.app\n"
    assert iterm_bridge.installed_version() == "3.7.3"
    assert bundle_lookup.commands == [["mdfind", "kMDItemCFBundleIdentifier == 'com.googlecode.iterm2'"]]


def test_the_bundle_is_located_once_per_process(bundle_lookup, tmp_path):
    bundle_lookup.spotlight = _bundle(tmp_path, {"CFBundleShortVersionString": "3.7.3"})
    iterm_bridge.installed_version()
    iterm_bridge.installed_version()
    assert len(bundle_lookup.commands) == 1


def test_no_iterm_anywhere_reports_no_version(bundle_lookup):
    assert iterm_bridge.installed_version() is None


async def test_watch_task_is_kept_alive_and_cancelled_on_reconnect(patched_connect):
    bridge = ItermBridge()
    await bridge.connect()
    first_watch = bridge._watch_task
    assert first_watch is not None and not first_watch.done()

    await bridge.connect()
    second_watch = bridge._watch_task
    assert second_watch is not None and second_watch is not first_watch

    await asyncio.sleep(0)  # let the cancellation propagate through _watch
    assert first_watch.cancelled() or first_watch.done()


async def test_closing_stops_watching_before_it_closes_the_socket(patched_connect):
    bridge = ItermBridge()
    disconnects: list[int] = []

    async def disconnected():
        disconnects.append(1)

    bridge.on_disconnect(disconnected)
    await bridge.connect()
    watch = bridge._watch_task
    await bridge.close()
    await asyncio.sleep(0)
    assert watch is not None and watch.cancelled()
    assert patched_connect[0].websocket.closed and not bridge.is_connected()
    assert disconnects == [], "a close on shutdown is not a disconnect to reconnect from"


async def test_reconnect_after_the_socket_closes_binds_the_app_to_the_new_connection(real_app_singleton):
    conns = real_app_singleton
    bridge = ItermBridge()
    await bridge.connect()
    await conns[0].websocket.close()
    for _ in range(3):
        await asyncio.sleep(0)  # let _watch observe the close
    assert not bridge.is_connected()

    assert await bridge.connect() == "3.7.2"
    assert (await bridge._app()).connection is conns[1]


async def test_a_second_connect_does_not_reuse_the_first_connections_app(real_app_singleton):
    conns = real_app_singleton
    bridge = ItermBridge()
    await bridge.connect()
    await bridge.connect()
    assert (await bridge._app()).connection is conns[1]


async def test_a_refresh_during_setup_waits_for_the_app_setup_builds(real_app_singleton, monkeypatch):
    """A new-session handler can ask for the app while setup is still building it; two refreshes
    at once would each build one, and the library keeps whichever finishes last."""
    built: list[object] = []
    gate = asyncio.Event()
    construct = iterm2.app.App.async_construct

    async def slow_construct(connection):
        built.append(connection)
        await gate.wait()
        return await construct(connection)

    monkeypatch.setattr(iterm2.app.App, "async_construct", staticmethod(slow_construct))
    bridge = ItermBridge()
    connecting = asyncio.create_task(bridge.connect())
    while not built:
        await asyncio.sleep(0)
    handler = asyncio.create_task(bridge._app())
    for _ in range(3):
        await asyncio.sleep(0)
    gate.set()
    await asyncio.gather(connecting, handler)
    assert len(built) == 1


async def test_a_notification_during_setup_finds_the_connection(patched_connect, monkeypatch):
    """iTerm2 can deliver a new-session notification (a Cmd+T) while the version fetch is still in
    flight; its handler asks the bridge for the connection, which must already be there."""
    bridge = ItermBridge()
    seen: list[bool] = []
    original = iterm2.notifications.async_subscribe_to_focus_change_notification

    async def subscribe(conn, cb):
        seen.append(bridge.is_connected() and bridge._require() is conn)
        return await original(conn, cb)

    monkeypatch.setattr(iterm2.notifications, "async_subscribe_to_focus_change_notification", subscribe)
    await bridge.connect()
    assert seen == [True]


async def test_a_failed_setup_leaves_the_bridge_disconnected_and_closes_the_socket(patched_connect, monkeypatch):
    async def refused(_conn, _cb):
        raise RuntimeError("subscription refused")

    monkeypatch.setattr(iterm2.notifications, "async_subscribe_to_focus_change_notification", refused)
    bridge = ItermBridge()
    with pytest.raises(ItermUnavailable):
        await bridge.connect()
    assert not bridge.is_connected()
    assert patched_connect[0].websocket.closed


class _CountingApp:
    """Stands in for `iterm2.async_get_app`, which refreshes the whole hierarchy on every call."""
    def __init__(self, sessions):
        self.sessions, self.fetches = sessions, 0

    async def get(self, _conn):
        self.fetches += 1
        return self

    def get_session_by_id(self, session_id):
        return self.sessions.get(session_id)

    def get_window_and_tab_for_session(self, session):
        """A session that names its `window` is in it; the rest are in none this fake knows."""
        return getattr(session, "window", None), None


class _TitledTab:
    def __init__(self):
        self.variables, self.formats = [], []

    async def async_set_variable(self, name, value):
        self.variables.append((name, value))

    async def async_set_title(self, value):
        self.formats.append(value)


class _TitledSession:
    def __init__(self):
        self.tab = _TitledTab()


async def test_a_batch_of_titles_fetches_the_app_once(monkeypatch):
    app = _CountingApp({f"s{i}": _TitledSession() for i in range(3)})
    monkeypatch.setattr(iterm2, "async_get_app", app.get)
    bridge = ItermBridge()
    bridge._conn = object()

    applied = await bridge.set_session_titles({"s0": "a", "s1": "b", "gone": "c", "s2": "d"})

    assert applied == ["s0", "s1", "s2"]
    assert app.fetches == 1
    assert app.sessions["s1"].tab.variables == [("user.aiterm_title", "b")]


class _Handle:
    """A window or session that records what it was asked."""
    def __init__(self):
        self.calls: list[tuple[str, object]] = []

    async def async_activate(self, **options):
        # A window takes no options; a session is told whether to select its tab and raise its window.
        self.calls.append(("activate", options or None))

    async def async_set_frame(self, frame):
        self.calls.append(("frame", frame))

    async def async_close(self, force=False):
        self.calls.append(("close", force))

    async def async_send_text(self, text):
        self.calls.append(("text", text))

    async def async_set_variable(self, name, value):
        self.calls.append(("variable", (name, value)))


class _Tree(_CountingApp):
    """A hierarchy that changes as iTerm2's does: `appearing` is what the next fetch finds."""
    def __init__(self, windows=(), sessions=()):
        super().__init__({name: _Handle() for name in sessions})
        self.windows = {name: _Handle() for name in windows}
        self.appearing: dict[str, _Handle] = {}

    async def get(self, _conn):
        self.fetches += 1
        for name, handle in self.appearing.items():
            (self.windows if name.startswith("w") else self.sessions)[name] = handle
        self.appearing = {}
        return self

    def get_window_by_id(self, window_id):
        return self.windows.get(window_id)


async def _tree_bridge(monkeypatch, tree: _Tree) -> ItermBridge:
    """A bridge that has fetched `tree` once, the way its connection setup does."""
    monkeypatch.setattr(iterm2, "async_get_app", tree.get)
    bridge = ItermBridge()
    bridge._conn = object()  # type: ignore[assignment]
    await bridge._app()
    assert tree.fetches == 1
    return bridge


async def test_commands_on_a_known_window_or_session_do_not_fetch_the_hierarchy_again(monkeypatch):
    """Each fetch is three round trips: re-tiling K windows paid 3K of them before its own K."""
    tree = _Tree(windows=["w1", "w2"], sessions=["s1"])
    bridge = await _tree_bridge(monkeypatch, tree)

    await bridge.activate_window("w1")
    await bridge.set_frame("w1", Frame(1, 2, 3, 4))
    await bridge.set_frame("w2", Frame(1, 2, 3, 4))
    await bridge.send_text("s1", "ls\n")
    await bridge.set_session_tags("s1", {"aiterm_task": "t"})
    await bridge.set_aiterm_look(["s1"], False)

    assert tree.fetches == 1
    assert [call for call, _ in tree.windows["w1"].calls] == ["activate", "frame"]
    assert tree.sessions["s1"].calls == [("text", "ls\n"), ("variable", ("user.aiterm_task", "t"))]


async def test_a_window_or_session_the_cached_hierarchy_lacks_is_looked_for_again_once(monkeypatch):
    """Cmd+T and a new window are announced after the command that needs them can already arrive."""
    tree = _Tree(windows=["w1"])
    bridge = await _tree_bridge(monkeypatch, tree)
    tree.appearing = {"w2": _Handle(), "s9": _Handle()}

    await bridge.activate_window("w2")
    await bridge.send_text("s9", "pwd\n")

    assert tree.fetches == 2, "one refresh for the miss, none once the hierarchy has both"
    assert tree.windows["w2"].calls == [("activate", None)]
    assert tree.sessions["s9"].calls == [("text", "pwd\n")]


class _FirstTab:
    """A tab whose current session is in `path`."""
    def __init__(self, path):
        self.current_session, self.path = self, path

    async def async_get_variable(self, _name):
        return self.path


class _WindowOf(_Handle):
    def __init__(self, first_tab_path):
        super().__init__()
        self.tabs = [_FirstTab(first_tab_path)]


async def test_a_tab_without_an_anchor_opens_where_the_windows_first_tab_is_now(monkeypatch):
    """The cached hierarchy can be a tick old: its first tab may have closed, or been dragged away, since."""
    tree = _Tree(sessions=["s9"])
    tree.sessions["s9"].session_id = "s9"
    tree.windows["w1"] = _WindowOf("/closed-since")
    bridge = await _tree_bridge(monkeypatch, tree)
    tree.appearing = {"w1": _WindowOf("/first-now")}
    made: list[dict] = []

    async def create_tab(_conn, window=None, profile_customizations=None, **_kw):
        made.append(profile_customizations)
        reply = iterm2.api_pb2.ServerOriginatedMessage()
        reply.create_tab_response.status = iterm2.api_pb2.CreateTabResponse.Status.Value("OK")
        reply.create_tab_response.window_id, reply.create_tab_response.session_id = window, "s9"
        return reply

    monkeypatch.setattr(iterm2.rpc, "async_create_tab", create_tab)

    assert await bridge.create_tab("w1", {}) == "s9"
    assert made[0]["Working Directory"] == json.dumps("/first-now")


async def test_activating_a_session_selects_its_tab_and_raises_its_window(monkeypatch):
    """One worker tab among its task's, brought forward on its own: its tab selected, its window in front."""
    tree = _Tree(sessions=["s1"])
    bridge = await _tree_bridge(monkeypatch, tree)
    tree.appearing = {"s9": _Handle()}

    await bridge.activate_session("s1")
    await bridge.activate_session("s9")

    assert tree.sessions["s1"].calls == [("activate", {"select_tab": True, "order_window_front": True})]
    assert tree.sessions["s9"].calls == [("activate", {"select_tab": True, "order_window_front": True})]
    assert tree.fetches == 2, "a known session asks for no hierarchy; one it lacks is looked for again once"
    with pytest.raises(KeyError):
        await bridge.activate_session("gone")


async def test_a_window_nowhere_in_iterm_is_not_found_after_one_refresh(monkeypatch):
    tree = _Tree(windows=["w1"])
    bridge = await _tree_bridge(monkeypatch, tree)

    with pytest.raises(KeyError):
        await bridge.activate_window("gone")

    assert tree.fetches == 2


async def test_a_background_for_several_missing_sessions_refreshes_once(monkeypatch):
    tree = _Tree(sessions=["s1"])
    bridge = await _tree_bridge(monkeypatch, tree)

    await bridge.set_aiterm_look(["gone1", "s1", "gone2", "gone3"], False)

    assert tree.fetches == 2


async def test_a_snapshot_or_session_info_still_fetches_the_hierarchy_every_time(monkeypatch):
    tree = _Tree()
    bridge = await _tree_bridge(monkeypatch, tree)
    tree.terminal_windows = []

    await bridge.snapshot()
    await bridge.snapshot()
    await bridge.session_info("s1")

    assert tree.fetches == 4


async def test_a_new_connection_does_not_reuse_the_old_hierarchy(monkeypatch):
    tree = _Tree(windows=["w1"])
    bridge = await _tree_bridge(monkeypatch, tree)
    bridge._forget_app()

    await bridge.activate_window("w1")

    assert tree.fetches == 2


async def test_aiterm_background_is_session_scoped_and_restorable(monkeypatch):
    bridge = ItermBridge()
    bridge._conn = object()

    class FakeSession:
        def __init__(self):
            self.original_profile = object()
            self.changes = []
            self.restored = None

        async def async_get_profile(self):
            return self.original_profile

        async def async_set_profile_properties(self, change):
            self.changes.append(change.values)

        async def async_set_profile(self, profile):
            self.restored = profile

    session = FakeSession()
    app = _CountingApp({"s1": session, "s2": FakeSession()})
    monkeypatch.setattr(iterm2, "async_get_app", app.get)
    await bridge.set_aiterm_look(["s1", "s2", "gone"], True)
    assert app.fetches == 1
    color = json.loads(session.changes[0]["Background Color"])
    # The sidebar's ground, #17181B: the terminal and the sidebar are one surface.
    assert (color["Red Component"], color["Green Component"], color["Blue Component"]) == (0x17 / 255, 0x18 / 255, 0x1B / 255)
    assert "Background Color (Light)" in session.changes[0]
    assert "Background Color (Dark)" in session.changes[0]

    await bridge.set_aiterm_look(["s1"], False)
    assert session.restored is session.original_profile


class _Profile:
    """A session's profile as `async_get_profile` reads it."""
    def __init__(self, normal_font, non_ascii_font=None, guid="session-guid", original_guid="stored-guid"):
        self.normal_font, self.non_ascii_font = normal_font, non_ascii_font
        self.guid, self.original_guid = guid, original_guid


class _GrowingWindow:
    """iTerm2 keeps the grid when the font changes and resizes the window around it, before the call returns."""
    def __init__(self, window_id, frame):
        self.window_id, self.frame, self.frames_set = window_id, frame, []

    async def async_get_frame(self):
        return self.frame

    async def async_set_frame(self, frame):
        self.frames_set.append(frame)
        self.frame = frame


class _StyledSession:
    def __init__(self, window, profile):
        self.window, self.profile, self.changes, self.restored = window, profile, [], None

    async def async_get_profile(self):
        return self.profile

    async def async_set_profile_properties(self, change):
        self.changes.append(change.values)
        if "Normal Font" in change.values:
            self.window.frame = iterm2.Frame(iterm2.Point(400, 54), iterm2.Size(1120, 746))

    async def async_set_profile(self, profile):
        self.restored = profile
        self.window.frame = iterm2.Frame(iterm2.Point(400, 333), iterm2.Size(722, 467))


TILE = iterm2.Frame(iterm2.Point(400, 200), iterm2.Size(900, 600))


async def _look_bridge(monkeypatch, sessions, stored):
    """A bridge over `sessions`, whose stored profiles hold `stored`: guid -> (normal, non-ASCII) font."""
    bridge = ItermBridge()
    bridge._conn = object()
    queries = []

    async def query(_conn, guids=None, properties=None):
        queries.append(list(guids))
        return [types.SimpleNamespace(guid=g, normal_font=stored[g][0], non_ascii_font=stored[g][1])
                for g in guids if g in stored]

    monkeypatch.setattr(iterm2, "async_get_app", _CountingApp(sessions).get)
    monkeypatch.setattr(iterm2.PartialProfile, "async_query", staticmethod(query))
    return bridge, queries


@pytest.mark.parametrize(("font", "scale", "expected"), [
    ("MesloLGS-NF-Regular 13", 1.15, "MesloLGS-NF-Regular 14.9"),
    ("MesloLGS-NF-Regular 13", 1.3, "MesloLGS-NF-Regular 16.9"),
    ("Monaco 12", 1.15, "Monaco 13.8"),
    ("Fira Code Retina 12.5", 1, "Fira Code Retina 12.5"),
    ("Monaco", 1.3, None),
    ("12", 1.3, None),
    ("Monaco 0", 1.3, None),
])
def test_a_font_setting_is_scaled_to_one_decimal(font, scale, expected):
    assert iterm_bridge.scaled_font(font, scale) == expected


async def test_the_look_scales_the_stored_profile_font_and_keeps_the_window_where_it_was(monkeypatch):
    """The session shows 21 pt after iTerm2's own ⌘+; the look scales the profile's 13 pt, not that."""
    window = _GrowingWindow("w1", TILE)
    session = _StyledSession(window, _Profile("MesloLGS-NF-Regular 21", "Monaco 19"))
    bridge, queries = await _look_bridge(monkeypatch, {"s1": session},
                                         {"stored-guid": ("MesloLGS-NF-Regular 13", "Monaco 12")})

    await bridge.set_aiterm_look(["s1"], True, 1.3)

    assert queries == [["stored-guid"]]
    assert session.changes[-1]["Normal Font"] == json.dumps("MesloLGS-NF-Regular 16.9")
    assert session.changes[-1]["Non Ascii Font"] == json.dumps("Monaco 15.6")
    assert "Background Color" in session.changes[-1]
    assert window.frame is TILE and window.frames_set == [TILE]

    await bridge.set_aiterm_look(["s1"], True, 1)
    assert session.changes[-1]["Normal Font"] == json.dumps("MesloLGS-NF-Regular 13")
    assert window.frame is TILE

    await bridge.set_aiterm_look(["s1"], False, 1)
    assert session.restored is session.profile
    # The profile's own font after the snapshot: a daemon that started while the look was on took
    # the scaled session as its snapshot.
    assert session.changes[-1] == {"Normal Font": json.dumps("MesloLGS-NF-Regular 13"),
                                   "Non Ascii Font": json.dumps("Monaco 12")}
    assert window.frame is TILE


async def test_a_session_closing_mid_batch_leaves_the_rest_styled_and_their_windows_in_place(monkeypatch):
    window = _GrowingWindow("w1", TILE)
    first, last = (_StyledSession(window, _Profile("Monaco 12")) for _ in range(2))
    closing = _StyledSession(_GrowingWindow("w2", TILE), _Profile("Monaco 12"))

    async def closed(_change):
        raise iterm2.rpc.RPCException("SESSION_NOT_FOUND")  # as the pinned SDK answers a closed session

    closing.async_set_profile_properties = closed
    bridge, _ = await _look_bridge(monkeypatch, {"s1": first, "s2": closing, "s3": last},
                                   {"stored-guid": ("Monaco 12", None)})

    await bridge.set_aiterm_look(["s1", "s2", "s3"], True, 1.3)

    assert first.changes and last.changes and window.frame is TILE
    assert "s2" not in bridge._background_restore_profiles


async def test_a_session_closing_before_its_snapshot_is_read_leaves_the_rest_styled(monkeypatch):
    window = _GrowingWindow("w1", TILE)
    first, last = (_StyledSession(window, _Profile("Monaco 12")) for _ in range(2))
    closing = _StyledSession(_GrowingWindow("w2", TILE), _Profile("Monaco 12"))

    async def closed():
        raise iterm2.rpc.RPCException("SESSION_NOT_FOUND")

    closing.async_get_profile = closed
    bridge, _ = await _look_bridge(monkeypatch, {"s1": first, "s2": closing, "s3": last},
                                   {"stored-guid": ("Monaco 12", None)})

    await bridge.set_aiterm_look(["s1", "s2", "s3"], True, 1.3)

    assert first.changes and last.changes and not closing.changes and window.frame is TILE
    assert "s2" not in bridge._background_restore_profiles


async def test_a_look_iterm2_stops_answering_gives_up_at_the_deadline_without_framing_windows(monkeypatch):
    """Past `_call`'s deadline nothing bounds a frame request, and the caller holds the placement lock."""
    window = _GrowingWindow("w1", TILE)
    session = _StyledSession(window, _Profile("Monaco 12"))
    hung = asyncio.Event()

    async def silent(_change):
        await hung.wait()

    reads = []

    async def answered_once():
        reads.append(1)
        if len(reads) > 1:  # the frame read after the deadline: iTerm2 has gone quiet
            await hung.wait()
        return TILE

    session.async_set_profile_properties = silent
    window.async_get_frame = answered_once
    bridge, _ = await _look_bridge(monkeypatch, {"s1": session}, {"stored-guid": ("Monaco 12", None)})
    monkeypatch.setattr(iterm_bridge, "ITERM_CALL_SECONDS", 0.05)

    with pytest.raises(ItermUnavailable):
        await asyncio.wait_for(bridge.set_aiterm_look(["s1"], True, 1.3), 2)

    assert window.frames_set == []


async def test_any_other_refusal_still_puts_the_resized_windows_back(monkeypatch):
    window = _GrowingWindow("w1", TILE)
    first = _StyledSession(window, _Profile("Monaco 12"))
    refusing = _StyledSession(_GrowingWindow("w2", TILE), _Profile("Monaco 12"))

    async def refused(_change):
        raise iterm2.rpc.RPCException("REQUEST_MALFORMED")

    refusing.async_set_profile_properties = refused
    bridge, _ = await _look_bridge(monkeypatch, {"s1": first, "s2": refusing}, {"stored-guid": ("Monaco 12", None)})

    with pytest.raises(iterm2.rpc.RPCException):
        await bridge.set_aiterm_look(["s1", "s2"], True, 1.3)

    assert first.changes and window.frame is TILE


async def test_a_window_the_look_does_not_resize_is_not_framed_again(monkeypatch):
    window = _GrowingWindow("w1", TILE)
    session = _StyledSession(window, _Profile(None, guid=None, original_guid=None))
    bridge, queries = await _look_bridge(monkeypatch, {"s1": session}, {})

    await bridge.set_aiterm_look(["s1"], True, 1.3)

    assert queries == [] and "Normal Font" not in session.changes[-1]
    assert window.frames_set == []


async def test_a_profile_that_is_gone_scales_the_sessions_own_font_from_before_the_look(monkeypatch):
    window = _GrowingWindow("w1", TILE)
    session = _StyledSession(window, _Profile("Monaco 12"))
    bridge, _ = await _look_bridge(monkeypatch, {"s1": session}, {})

    await bridge.set_aiterm_look(["s1"], True, 1.15)

    assert session.changes[-1]["Normal Font"] == json.dumps("Monaco 13.8")


async def test_two_sessions_in_one_window_put_it_back_once(monkeypatch):
    window = _GrowingWindow("w1", TILE)
    sessions = {sid: _StyledSession(window, _Profile("Monaco 12")) for sid in ("s1", "s2")}
    bridge, queries = await _look_bridge(monkeypatch, sessions, {"stored-guid": ("Monaco 12", None)})

    await bridge.set_aiterm_look(["s1", "s2"], True, 1.3)

    assert queries == [["stored-guid"]]
    assert window.frames_set == [TILE]


async def test_a_closed_sessions_restore_profile_is_dropped():
    bridge = ItermBridge()
    bridge._background_restore_profiles["s1"] = object()

    class Closed:
        session_id = "s1"

    await bridge._on_closed(None, Closed())
    assert bridge._background_restore_profiles == {}


async def test_session_title_is_a_literal_tab_override_not_a_session_name(monkeypatch):
    app = _CountingApp({"s1": _TitledSession()})
    monkeypatch.setattr(iterm2, "async_get_app", app.get)
    bridge = ItermBridge()
    bridge._conn = object()

    await bridge.set_session_titles({"s1": "feat/title-(safe)"})

    tab = app.sessions["s1"].tab
    assert tab.variables == [("user.aiterm_title", "feat/title-(safe)")]
    assert tab.formats == [r"\(user.aiterm_title)"]


async def test_focus_notification_reports_a_window_that_becomes_current():
    bridge = ItermBridge()
    activated: list[str] = []

    async def record(window_id: str) -> None:
        activated.append(window_id)

    bridge.on_window_activated(record)
    notification = iterm2.api_pb2.FocusChangedNotification()
    notification.window.window_id = "w1"
    notification.window.window_status = notification.window.TERMINAL_WINDOW_BECAME_KEY

    await bridge._on_focus(None, notification)

    assert activated == ["w1"]


async def test_focus_notification_ignores_a_window_that_resigned_key_status():
    bridge = ItermBridge()
    activated: list[str] = []

    async def record(window_id: str) -> None:
        activated.append(window_id)

    bridge.on_window_activated(record)
    notification = iterm2.api_pb2.FocusChangedNotification()
    notification.window.window_id = "w1"
    notification.window.window_status = notification.window.TERMINAL_WINDOW_RESIGNED_KEY

    await bridge._on_focus(None, notification)

    assert activated == []


class _Osascript(iterm2.auth.CommandLineApplescriptRunner):
    """The library's own osascript runner, parsing a scripted result instead of spawning one.
    `replies` maps a substring of the AppleScript to (returncode, stdout, stderr)."""
    replies: dict[str, tuple[int, str, str]] = {}
    scripts: list[str] = []

    def execute(self):
        script = self._script.decode()
        type(self).scripts.append(script)
        key = next(k for k in type(self).replies if k in script)
        self._returncode, self._output, self._error = type(self).replies[key]


@pytest.fixture
def osascript(monkeypatch):
    monkeypatch.delenv("ITERM2_COOKIE", raising=False)
    monkeypatch.delenv("ITERM2_KEY", raising=False)
    monkeypatch.setattr(iterm2.auth, "applescript_auth_disabled", lambda: False)
    _Osascript.scripts = []
    _Osascript.replies = {"is running": (0, "yes", "")}
    return _Osascript


def test_a_refused_cookie_request_raises_auth_failed_with_the_osascript_error(osascript):
    osascript.replies["request cookie"] = (
        1, "", "0:61: execution error: Not authorized to send Apple events to iTerm2. (-1743)")

    with pytest.raises(ItermAuthFailed) as err:
        request_cookie(runner_class=osascript)

    assert str(err.value) == "execution error: Not authorized to send Apple events to iTerm2. (-1743)"
    assert "ITERM2_COOKIE" not in iterm2.auth.os.environ


def test_an_unparseable_osascript_error_is_reported_verbatim(osascript):
    osascript.replies["request cookie"] = (1, "", "osascript: something odd happened")

    with pytest.raises(ItermAuthFailed) as err:
        request_cookie(runner_class=osascript)

    assert str(err.value) == "osascript: something odd happened"


def test_a_cookie_request_while_iterm_is_not_running_is_plain_unavailability(osascript):
    osascript.replies["is running"] = (0, "no", "")

    with pytest.raises(ItermUnavailable) as err:
        request_cookie(runner_class=osascript)

    assert not isinstance(err.value, ItermAuthFailed)
    assert not any("request cookie" in s for s in osascript.scripts)


def test_a_granted_cookie_request_exports_the_cookie_for_the_library(osascript, monkeypatch):
    osascript.replies["request cookie"] = (0, "c00kie k3y", "")

    request_cookie(runner_class=osascript)

    assert (iterm2.auth.os.environ["ITERM2_COOKIE"], iterm2.auth.os.environ["ITERM2_KEY"]) == ("c00kie", "k3y")


def test_an_existing_cookie_is_used_without_asking_again(osascript, monkeypatch):
    monkeypatch.setenv("ITERM2_COOKIE", "given")

    request_cookie(runner_class=osascript)

    assert osascript.scripts == []


async def test_a_401_is_an_auth_failure_and_forgets_the_rejected_cookie(monkeypatch):
    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: None)
    monkeypatch.setenv("ITERM2_COOKIE", "stale")
    monkeypatch.setenv("ITERM2_KEY", "stale")

    async def rejected():
        raise websockets.exceptions.InvalidStatus(Response(401, "Unauthorized", Headers()))

    monkeypatch.setattr(iterm2.Connection, "async_create", staticmethod(rejected))

    with pytest.raises(ItermAuthFailed) as err:
        await ItermBridge().connect()

    assert "401" in str(err.value)
    # A stale cookie left behind would be presented again on every connect.
    assert "ITERM2_COOKIE" not in iterm2.auth.os.environ and "ITERM2_KEY" not in iterm2.auth.os.environ


async def test_a_401_never_makes_the_library_ask_for_a_cookie_on_the_event_loop(monkeypatch):
    """Since iterm2 2.30 the library's own `async_create` answers a 401 by asking iTerm2 for a new
    cookie, through a blocking osascript on the event loop, which could wait on iTerm2's permission
    dialog while every hook ack waits too. `request_cookie` asks off the loop and keeps the reason."""
    from websockets.legacy.exceptions import InvalidStatusCode

    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: None)
    monkeypatch.setenv("ITERM2_COOKIE", "stale")
    monkeypatch.setenv("ITERM2_KEY", "stale")
    asked: list[object] = []

    def ask(*args, **_kw):
        asked.append(args)
        return "fresh fresh"

    monkeypatch.setattr(iterm2.auth, "request_cookie_and_key", ask)
    monkeypatch.setattr(iterm2.auth, "gAppKitAvailable", False)

    async def rejected(_self):
        raise InvalidStatusCode(401, Headers())

    monkeypatch.setattr(iterm2.Connection, "_get_connect_coro", rejected)

    with pytest.raises(ItermAuthFailed):
        await ItermBridge().connect()
    assert asked == []


async def test_a_refused_connection_is_plain_unavailability(monkeypatch):
    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: None)

    async def refused():
        raise ConnectionRefusedError(61, "Connection refused")

    monkeypatch.setattr(iterm2.Connection, "async_create", staticmethod(refused))

    with pytest.raises(ItermUnavailable) as err:
        await ItermBridge().connect()

    assert not isinstance(err.value, ItermAuthFailed)


async def test_a_406_exit_is_unavailability_and_the_event_loop_keeps_running(monkeypatch):
    from websockets.legacy.exceptions import InvalidStatusCode

    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: None)

    async def rejected(_self):
        raise InvalidStatusCode(406, Headers())

    # Keep async_create real: it raises SystemExit(1) while handling this handshake failure.
    monkeypatch.setattr(iterm2.Connection, "_get_connect_coro", rejected)
    bridge = ItermBridge()
    with pytest.raises(ItermUnavailable) as err:
        await bridge.connect()

    reason = str(err.value)
    assert "406" in reason and "Python API library" in reason
    assert "Update AiTerm and iTerm2" in reason
    assert not bridge.is_connected()
    # Another attempt on the same loop still gets an ordinary, recoverable failure.
    await asyncio.sleep(0)
    with pytest.raises(ItermUnavailable, match="406"):
        await bridge.connect()


@pytest.mark.parametrize("failure,status", [
    (SystemExit(1), None),
    (SystemExit(1), 401),
    (SystemExit(2), 406),
    (KeyboardInterrupt(), 406),
])
async def test_connect_does_not_swallow_unrelated_exits_or_interrupts(monkeypatch, failure, status):
    from websockets.legacy.exceptions import InvalidStatusCode

    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: None)

    async def interrupted():
        if status is None:
            raise failure
        try:
            raise InvalidStatusCode(status, Headers())
        except InvalidStatusCode:
            raise failure from None

    monkeypatch.setattr(iterm2.Connection, "async_create", staticmethod(interrupted))
    with pytest.raises(type(failure)) as err:
        await ItermBridge().connect()
    assert err.value is failure


async def test_the_cookie_request_runs_off_the_event_loop(patched_connect, monkeypatch):
    # osascript can take seconds (or wait on a permission dialog); the loop must keep serving.
    import threading
    threads: list[threading.Thread] = []
    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: threads.append(threading.current_thread()))

    await ItermBridge().connect()

    assert threads and threads[0] is not threading.current_thread()


async def test_connect_asks_for_a_cookie_before_opening_the_socket(patched_connect, monkeypatch):
    order: list[str] = []
    monkeypatch.setattr(iterm_bridge, "request_cookie", lambda: order.append("cookie"))
    create = iterm2.Connection.async_create

    async def recording_create():
        order.append("socket")
        return await create()

    monkeypatch.setattr(iterm2.Connection, "async_create", staticmethod(recording_create))

    await ItermBridge().connect()

    assert order == ["cookie", "socket"]


class _DyingSocket:
    """A websocket iTerm2 never answers on, and which dies on `die()` the way it does when iTerm2
    quits: `recv()` raises in the library's reader, and `wait_closed()` returns."""
    def __init__(self):
        self.sent: list[bytes] = []
        self._dead = asyncio.Event()

    async def send(self, data):
        self.sent.append(data)

    async def recv(self):
        await self._dead.wait()
        raise websockets.exceptions.ConnectionClosedError(None, None)

    async def wait_closed(self):
        await self._dead.wait()

    async def close(self):
        self._dead.set()

    def die(self):
        self._dead.set()


def _dying_connection() -> tuple[iterm2.Connection, _DyingSocket, asyncio.Future]:
    """A real `iterm2.Connection` over a `_DyingSocket`, with the library's own reader running, as
    `Connection.async_create()` leaves it (without its cookie request)."""
    conn, socket = iterm2.Connection(), _DyingSocket()
    conn.websocket = socket  # type: ignore[assignment]  # the part of a websocket the library uses
    reader = asyncio.ensure_future(conn._async_dispatch_forever(conn, asyncio.get_running_loop()))
    return conn, socket, reader


async def test_iterm_quitting_mid_snapshot_fails_the_tick_and_frees_its_lock(make_service, monkeypatch, capsys):
    monkeypatch.setattr(iterm2.app.App, "instance", None)
    conn, socket, reader = _dying_connection()
    bridge = ItermBridge()
    bridge._conn = conn
    bridge._watch_task = asyncio.get_running_loop().create_task(bridge._watch(conn))
    svc = make_service(iterm=bridge)

    tick = asyncio.create_task(svc.tick())
    for _ in range(50):
        if socket.sent:
            break
        await asyncio.sleep(0)
    assert socket.sent, "the snapshot asked iTerm2 for its sessions"
    socket.die()

    # The library resolves a call only with its reply; a reply that never comes must not leave the
    # tick -- and with it every later tick -- waiting on the lock forever.
    with pytest.raises(ItermUnavailable):
        await asyncio.wait_for(tick, 2)
    assert not svc._tick_lock.locked()
    assert not bridge.is_connected()
    with contextlib.suppress(websockets.exceptions.ConnectionClosed):
        await reader  # the library's reader ends on the dead socket, printing why
    capsys.readouterr()


async def test_a_call_iterm_never_answers_times_out(monkeypatch):
    monkeypatch.setattr(iterm2.app.App, "instance", None)
    monkeypatch.setattr(iterm_bridge, "ITERM_CALL_SECONDS", 0.05)
    conn, socket, reader = _dying_connection()
    bridge = ItermBridge()
    bridge._conn = conn

    with pytest.raises(ItermUnavailable, match="did not answer"):
        await asyncio.wait_for(bridge.snapshot(), 2)
    reader.cancel()


@pytest.fixture
def real_registration(monkeypatch, tmp_path):
    """The library's own subscriptions and App, over `_FakeConn`s, with only the RPCs faked: each
    answers OK over a live connection and raises over a closed one, as it would against iTerm2.
    The library's handler lists are process-wide, so each test starts from empty ones."""
    subscribe = {name: getattr(iterm2.notifications, f"async_subscribe_to_{name}_notification")
                 for name in ("new_session", "terminate_session", "focus_change", "keystroke")}
    conns = _patch_connection(monkeypatch, tmp_path)
    for name, real in subscribe.items():
        monkeypatch.setattr(iterm2.notifications, f"async_subscribe_to_{name}_notification", real)
    monkeypatch.setattr(iterm2.notifications, "_handlers", {})
    monkeypatch.setattr(iterm2.app.App, "instance", None)
    for cls in (iterm2.session.Session, iterm2.tab.Tab, iterm2.window.Window):
        monkeypatch.setattr(cls, "delegate", getattr(cls, "delegate", None), raising=False)
    requests: list[object] = []

    async def rpc(connection, *_args, **_kw):
        if connection.websocket.closed:
            raise websockets.exceptions.ConnectionClosedError(None, None)
        requests.append(connection)
        return iterm2.api_pb2.ServerOriginatedMessage()

    for name in ("async_notification_request", "async_list_sessions", "async_get_focus_info", "async_get_broadcast_domains"):
        _patch_everywhere(monkeypatch, iterm2.rpc, name, rpc)
    return conns, requests


async def _reconnected(conns) -> ItermBridge:
    bridge = ItermBridge()
    await bridge.connect()
    await conns[0].websocket.close()
    for _ in range(3):
        await asyncio.sleep(0)  # let _watch observe the close
    assert not bridge.is_connected()
    await bridge.connect()
    return bridge


async def test_a_reconnect_leaves_one_handler_per_notification(real_registration):
    conns, requests = real_registration
    bridge = await _reconnected(conns)
    handlers = iterm2.notifications._handlers

    assert handlers[(None, iterm2.api_pb2.NOTIFY_ON_NEW_SESSION)] == [bridge._on_new]
    assert handlers[(None, iterm2.api_pb2.NOTIFY_ON_TERMINATE_SESSION)] == [bridge._on_closed]
    assert handlers[(None, iterm2.api_pb2.NOTIFY_ON_FOCUS_CHANGE)] == [bridge._on_focus]
    assert handlers[(None, iterm2.api_pb2.NOTIFY_ON_KEYSTROKE)] == [bridge._on_keystroke]
    # The live App keeps the handler that updates its tree from the notification itself.
    assert [h.__self__ for h in handlers[(None, iterm2.api_pb2.NOTIFY_ON_LAYOUT_CHANGE)]] == [iterm2.app.App.instance]


async def test_after_a_reconnect_a_notification_reaches_the_bridge_once_and_the_live_app(real_registration):
    conns, requests = real_registration
    bridge = await _reconnected(conns)
    activated: list[str] = []
    opened: list[str] = []

    async def record_activated(window_id):
        activated.append(window_id)

    async def record_opened(session_id):
        opened.append(session_id)

    bridge.on_window_activated(record_activated)
    bridge.on_new_session(record_opened)

    focus = iterm2.api_pb2.ServerOriginatedMessage()
    focus.notification.focus_changed_notification.window.window_id = "w1"
    await iterm2.notifications._async_dispatch_helper(conns[1], focus)
    assert activated == ["w1"]

    new = iterm2.api_pb2.ServerOriginatedMessage()
    new.notification.new_session_notification.session_id = "s9"
    await iterm2.notifications._async_dispatch_helper(conns[1], new)
    assert opened == ["s9"]

    requests.clear()
    layout = iterm2.api_pb2.ServerOriginatedMessage()
    layout.notification.layout_changed_notification.list_sessions_response.SetInParent()
    # A dead App's handler would ask over its closed socket and abort the rest of the list.
    await iterm2.notifications._async_dispatch_helper(conns[1], layout)
    assert requests and all(conn is conns[1] for conn in requests), "the live App asked over the live connection"


@pytest.mark.parametrize("notification,field,value", [
    ("new_session_notification", "session_id", "s9"),
    ("terminate_session_notification", "session_id", "s9"),
    # A Cmd+T's focus change can be dispatched before its new-session notification.
    ("focus_changed_notification", "selected_tab", "tab-not-listed-yet"),
    ("focus_changed_notification", "session", "session-not-listed-yet"),
])
async def test_only_the_bridge_refreshes_the_hierarchy_when_iterm2_announces_a_change(real_registration, notification, field, value):
    """`App.async_refresh` returns at once while another is in flight: a refresh the App started
    itself, outside `_refresh_lock`, would hand the bridge's own the tree from before the change."""
    conns, requests = real_registration
    await ItermBridge().connect()
    requests.clear()
    message = iterm2.api_pb2.ServerOriginatedMessage()
    setattr(getattr(message.notification, notification), field, value)

    await iterm2.notifications._async_dispatch_helper(conns[0], message)

    assert requests == []


async def test_a_failed_setup_leaves_no_handler_behind(real_registration, monkeypatch):
    conns, requests = real_registration

    async def refused(*_args, **_kw):
        raise ConnectionError("iTerm2 went away during setup")

    _patch_everywhere(monkeypatch, iterm2.rpc, "async_get_focus_info", refused)
    with pytest.raises(ItermUnavailable):
        await ItermBridge().connect()
    assert not any(iterm2.notifications._handlers.values())


async def test_a_cookie_is_forgotten_once_a_connection_has_spent_it(patched_connect, monkeypatch):
    # Cookies are single-use: presented again on the next connect it would be refused with a 401,
    # reported as a refusal, and back the retries off, for an iTerm2 that had merely restarted.
    monkeypatch.setenv("ITERM2_COOKIE", "c00kie")
    monkeypatch.setenv("ITERM2_KEY", "k3y")

    await ItermBridge().connect()

    assert "ITERM2_COOKIE" not in iterm2.auth.os.environ and "ITERM2_KEY" not in iterm2.auth.os.environ


async def test_a_refresh_overlapping_another_still_fetches_the_hierarchy(monkeypatch):
    """`App.async_refresh` returns at once, the tree untouched, while another refresh is in flight:
    a new-session handler overlapping a tick's snapshot would read a tree without its session."""
    listed = 0
    gate = asyncio.Event()

    async def list_sessions(_conn):
        nonlocal listed
        listed += 1
        await gate.wait()
        return iterm2.api_pb2.ServerOriginatedMessage()

    async def no_focus(_conn):
        return iterm2.api_pb2.ServerOriginatedMessage()

    _patch_everywhere(monkeypatch, iterm2.rpc, "async_list_sessions", list_sessions)
    _patch_everywhere(monkeypatch, iterm2.rpc, "async_get_focus_info", no_focus)
    conn = object()
    monkeypatch.setattr(iterm2.app.App, "instance", iterm2.app.App(conn, [], []))
    bridge = ItermBridge()
    bridge._conn = conn

    first = asyncio.create_task(bridge._app())
    await asyncio.sleep(0)
    second = asyncio.create_task(bridge._app())
    for _ in range(3):
        await asyncio.sleep(0)
    assert not second.done(), "the second refresh waits for the first instead of returning its stale tree"
    gate.set()
    await asyncio.gather(first, second)
    assert listed == 2


def _variables_bridge(monkeypatch, windows: dict[str, list[list[str]]], closed: AbstractSet[str] = frozenset(),
                      error: Exception | None = None, refused: dict[str, str] | None = None,
                      app: iterm2.App | None = None,
                      session_values: dict[str, dict] | None = None) -> tuple[ItermBridge, list[tuple[str, list[str]]]]:
    """A bridge over real `iterm2.Session`s, laid out as {window: [[session, ...] per tab]} or as
    `app` has them, with
    only the variable RPC faked. A session in `closed` answers SESSION_NOT_FOUND, as one closed
    mid-snapshot does; one in `refused` answers the status named there; `error` is raised by every read.
    Each request is recorded, and the most requests in flight at once is kept as
    `bridge.max_in_flight`."""
    requests: list[tuple[str, list[str]]] = []
    in_flight = [0, 0]  # now, most
    status_of = {sid: "SESSION_NOT_FOUND" for sid in closed} | (refused or {})

    async def variable(_conn, session_id=None, sets=None, gets=None, **_kw):
        requests.append((session_id, list(gets)))
        in_flight[0] += 1
        in_flight[1] = max(in_flight)
        await asyncio.sleep(0)  # yield, so reads that are concurrent overlap
        in_flight[0] -= 1
        if error is not None:
            raise error
        reply = iterm2.api_pb2.ServerOriginatedMessage()
        status = status_of.get(session_id, "OK")
        reply.variable_response.status = iterm2.api_pb2.VariableResponse.Status.Value(status)
        if status == "OK":
            values = {"commandLine": "-zsh", "jobPid": 123, "autoName": session_id, "path": "/x",
                      "user.aiterm_task": "t1", "user.aiterm_project": None, "user.aiterm_terminal": None,
                      "user.aiterm_tab": None, "user.aiterm_codex_thread": None,
                      "user.aiterm_parent": None, "status": None, "statusDetail": None}
            values.update((session_values or {}).get(session_id, {}))
            reply.variable_response.values.extend(json.dumps(values[name]) for name in gets)
        return reply

    monkeypatch.setattr(iterm2.rpc, "async_variable", variable)

    class Tab:
        def __init__(self, ids):
            self.sessions = [iterm2.session.Session(None, None, iterm2.api_pb2.SessionSummary(unique_identifier=i)) for i in ids]
            self.all_sessions = self.sessions
            self.current_session = self.sessions[0]

    class Window:
        def __init__(self, wid, tabs):
            self.window_id, self.tabs = wid, [Tab(ids) for ids in tabs]
            self.current_tab = self.tabs[0]

    class App:
        terminal_windows = [Window(wid, tabs) for wid, tabs in windows.items()]

    bridge = ItermBridge()
    bridge._conn = object()  # type: ignore[assignment]  # never read: the variable RPC is faked

    async def fetched():
        return app if app is not None else App()

    bridge._app = fetched  # type: ignore[method-assign]
    bridge.max_in_flight = lambda: in_flight[1]  # type: ignore[attr-defined]
    return bridge, requests


@pytest.mark.parametrize("agent", ["claude", "codex"])
async def test_a_piped_review_child_is_the_tabs_agent_until_it_exits(monkeypatch, tmp_path, agent):
    # A real wrapper with a piped child, as psg's Node review runner launches it. An inert native
    # executable reads stdin until EOF; this never starts an actual agent. Compile it because
    # macOS kills a renamed copy of a platform binary whose signature is restricted to its path.
    executable = tmp_path / "review tools" / agent
    monkeypatch.setattr(process_agents, "read_processes", read_processes)
    executable.parent.mkdir()
    subprocess.run(["/usr/bin/cc", "-x", "c", "-o", str(executable), "-"],
                   input="#include <unistd.h>\nint main(void) { char c; while (read(0, &c, 1) > 0) {} return 0; }\n",
                   text=True, capture_output=True, check=True, timeout=30)
    wrapper = await asyncio.create_subprocess_exec(
        sys.executable, "-c",
        "import subprocess,sys; child=subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE); "
        "print(child.pid, flush=True); sys.stdin.readline(); child.stdin.close(); child.wait(); "
        "print('exited', flush=True); sys.stdin.readline()",
        str(executable), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, start_new_session=True)
    try:
        child_pid = int(await asyncio.wait_for(wrapper.stdout.readline(), 5))
        values = {"s1": {"commandLine": sys.executable, "jobPid": wrapper.pid}}
        bridge, _ = _variables_bridge(monkeypatch, {"w1": [["s1"]]}, session_values=values)
        registry = SessionRegistry()
        registry.apply_snapshot(await bridge.snapshot())

        assert (registry.get("s1").agent, registry.get("s1").job_pid) == (agent, child_pid)
        assert (await bridge.session_info("s1")).job_pid == child_pid

        wrapper.stdin.write(b"exit child\n")
        await wrapper.stdin.drain()
        assert await asyncio.wait_for(wrapper.stdout.readline(), 5) == b"exited\n"
        diff = registry.apply_snapshot(await bridge.snapshot())
        assert diff.replaced == ["s1"]
        assert (registry.get("s1").agent, registry.get("s1").job_pid) == (
            "shell", wrapper.pid)
    finally:
        if wrapper.returncode is None:
            os.killpg(wrapper.pid, signal.SIGKILL)
        await wrapper.communicate()


def _listed_app(tabs: list[dict]) -> iterm2.App:
    """A real App over one window `w1`, built from a ListSessionsResponse as iTerm2 sends one, so the
    library decides what each tab holds. Each tab is a dict of `split`, `minimized` and `floating`
    session ids, and the `active` one."""
    response = iterm2.api_pb2.ListSessionsResponse()
    window = response.windows.add(window_id="w1", selected_tab_id="0")
    for index, layout in enumerate(tabs):
        tab = window.tabs.add(tab_id=str(index))
        for sid in layout.get("split", []):
            tab.root.links.add().session.unique_identifier = sid
        for sid in layout.get("minimized", []):
            tab.minimized_sessions.add(unique_identifier=sid)
        for sid in layout.get("floating", []):
            tab.floating_panes.add().session.unique_identifier = sid
        if active := layout.get("active"):
            tab.active_session_id = active
    conn = None  # never used: nothing here asks iTerm2
    return iterm2.app.App(conn, iterm2.app.App._windows_from_list_sessions_response(conn, response), [])  # type: ignore[arg-type]


async def test_snapshot_lists_a_tabs_floating_and_minimized_panes(monkeypatch):
    # Neither is among a tab's split panes: an agent in a floating pane, or beside a maximized one,
    # would have no row, and its hooks would place nowhere.
    app = _listed_app([{"split": ["s1"], "minimized": ["s2"], "floating": ["s3"], "active": "s3"}, {"split": ["s4"]}])
    bridge, _requests = _variables_bridge(monkeypatch, {}, app=app)

    out = {s.session_id: s for s in await bridge.snapshot()}

    assert sorted(out) == ["s1", "s2", "s3", "s4"]
    assert [out[sid].tab_index for sid in ("s1", "s2", "s3", "s4")] == [0, 0, 0, 1]
    assert [sid for sid, s in out.items() if s.active] == ["s3"], "a floating pane can be the window's current session"


async def test_a_new_floating_pane_is_reported(monkeypatch):
    app = _listed_app([{"split": ["s1"], "floating": ["s3"]}])
    bridge, _requests = _variables_bridge(monkeypatch, {}, app=app)

    info = await bridge.session_info("s3")

    assert info is not None and (info.window_id, info.tab_index) == ("w1", 0)


async def test_snapshot_reads_each_sessions_variables_in_one_request_all_at_once(monkeypatch):
    bridge, requests = _variables_bridge(monkeypatch, {"w1": [["s1", "s2"], ["s3"]]})
    out = await bridge.snapshot()

    assert [s.session_id for s in out] == ["s1", "s2", "s3"]
    assert [s.tab_index for s in out] == [0, 0, 1]
    assert [s.active for s in out] == [True, False, False], "the window's current session is marked active"
    assert requests == [(sid, list(VARIABLES)) for sid in ("s1", "s2", "s3")], "one request per session"
    assert bridge.max_in_flight() == 3, "every session's read is in flight at once"


async def test_a_session_closed_mid_snapshot_is_left_out_not_fatal(monkeypatch):
    bridge, _ = _variables_bridge(monkeypatch, {"w1": [["s1"], ["s2"], ["s3"]]}, closed={"s2"})
    out = await bridge.snapshot()
    assert [s.session_id for s in out] == ["s1", "s3"]
    assert out[0].user_vars == {"aiterm_task": "t1"} and out[0].job_pid == 123 and out[0].title == "s1"


async def test_a_snapshot_that_can_read_no_session_fails_rather_than_reporting_none(monkeypatch):
    # Every tab would read as closed, and the registry would broadcast them all as gone.
    bridge, _ = _variables_bridge(monkeypatch, {"w1": [["s1"], ["s2"]]}, closed={"s1", "s2"})
    with pytest.raises(iterm2.rpc.RPCException):
        await bridge.snapshot()


async def test_a_lost_connection_mid_snapshot_is_not_a_closed_session(monkeypatch):
    bridge, _ = _variables_bridge(monkeypatch, {"w1": [["s1"], ["s2"]]}, error=ItermUnavailable("iTerm2 closed the connection"))
    with pytest.raises(ItermUnavailable):
        await bridge.snapshot()


async def test_session_info_reads_one_session_where_it_is(monkeypatch):
    bridge, requests = _variables_bridge(monkeypatch, {"w1": [["s1"]], "w2": [["s2", "s3"], ["s4"]]}, closed={"s4"})

    info = await bridge.session_info("s3")

    assert (info.session_id, info.window_id, info.tab_index, info.active) == ("s3", "w2", 0, False)
    assert info.user_vars == {"aiterm_task": "t1"} and info.title == "s3"
    assert requests == [("s3", list(VARIABLES))], "only that session is read"
    assert await bridge.session_info("gone") is None
    assert await bridge.session_info("s4") is None, "closed between the hierarchy and its read"


async def test_a_snapshot_reads_the_program_status_in_the_same_request(monkeypatch):
    bridge, requests = _variables_bridge(monkeypatch, {"w1": [["s1"], ["s2"]]}, session_values={"s1": {"status": "working"},
                                                                                                "s2": {"status": ""}})
    out = await bridge.snapshot()
    assert [s.program_status for s in out] == ["working", None]
    assert requests == [(sid, list(VARIABLES)) for sid in ("s1", "s2")] and VARIABLES[-2:] == ("status", "statusDetail")


@pytest.mark.parametrize(("detail", "expected"), [
    (None, None), (42, None), ({"reason": "secret"}, None), ("  \r\n\x00\u202e ", None),
    ("\t Approve\n  <file>\x07 \u202e[link](here)\u2069 ", "Approve <file> [link](here)"),
    ("文" * 240, "文" * 240), ("文" * 241, "文" * 239 + "…"),
], ids=["absent", "number", "object", "blank", "literal", "limit", "long"])
async def test_status_detail_is_bounded_plain_text_in_the_same_batch(monkeypatch, detail, expected):
    bridge, requests = _variables_bridge(monkeypatch, {"w1": [["s1"]]}, session_values={
        "s1": {"status": "Waiting", "statusDetail": detail, "user.aiterm_codex_thread": "thread"}})
    [session] = await bridge.snapshot()
    assert requests == [("s1", list(VARIABLES))]
    assert session.program_status == "Waiting" and session.status_detail == expected
    assert session.user_vars == {"aiterm_task": "t1", "aiterm_codex_thread": "thread"}


async def test_a_snapshot_recovers_the_codex_thread_saved_on_its_process(monkeypatch):
    tag = json.dumps({"pid": 42, "thread": "worker-thread"})
    bridge, _ = _variables_bridge(monkeypatch, {"w1": [["s1"]]}, session_values={"s1": {
        "commandLine": "codex", "jobPid": 42, "user.aiterm_codex_thread": tag}})
    [session] = await bridge.snapshot()
    assert (session.job_pid, session.user_vars["aiterm_codex_thread"]) == (42, tag)


async def test_only_a_session_iterm_no_longer_has_is_left_out(monkeypatch):
    # Any other refusal is a failed read of a live session, which must not be reported closed.
    bridge, _ = _variables_bridge(monkeypatch, {"w1": [["s1"], ["s2"]]}, refused={"s2": "MISSING_SCOPE"})
    with pytest.raises(iterm2.rpc.RPCException, match="MISSING_SCOPE"):
        await bridge.snapshot()
    with pytest.raises(iterm2.rpc.RPCException, match="MISSING_SCOPE"):
        await bridge.session_info("s2")


class _CreatingApp:
    """iTerm2 making windows and tabs, behind the library's App singleton: `live` is iTerm2's
    hierarchy, `tree` what the last refresh read of it. As `App.async_refresh` does, a refresh
    while another is in flight returns at once, the tree untouched; one waits on `gate` while it
    is clear. `on_create` runs as iTerm2 makes each window or tab."""

    class Session:
        def __init__(self, session_id, hangs=False, fails=False):
            self.session_id, self.hangs, self.fails, self.variables = session_id, hangs, fails, {}

        async def async_set_variable(self, name, value):
            if self.hangs:
                await asyncio.Event().wait()  # iTerm2 stops answering
            if self.fails:
                raise iterm2.rpc.RPCException("SESSION_NOT_FOUND")
            self.variables[name] = value

        async def async_get_variable(self, _name):
            return "/first"

    class Tab:
        def __init__(self, session):
            self.current_session, self.sessions = session, [session]
            self.all_sessions = self.sessions

    class Window:
        def __init__(self, app, window_id):
            self.app, self.window_id, self.tabs, self.frames, self.activated = app, window_id, [], [], False

        @property
        def current_tab(self):
            return self.tabs[-1] if self.tabs else None

        async def async_set_frame(self, frame):
            self.frames.append(frame)

        async def async_activate(self):
            self.activated = True
            # Activating a window gives it keyboard focus and orders it front, as iTerm2 does.
            self.app.current_terminal_window_id = self.window_id
            self.app.order_front(self.window_id)

        async def async_create_tab(self, profile_customizations=None):
            # The library's own: the request, then the delegate's refresh to find the new tab.
            reply = await iterm2.rpc.async_create_tab(None, window=self.window_id, profile_customizations=profile_customizations)
            return await self.app.window_delegate_get_tab_with_session_id(reply.create_tab_response.session_id)

    def __init__(self, session_options=None):
        self.live: dict[str, _CreatingApp.Window] = {}
        # Each window's tabs as the last refresh read them.
        self.tree: dict[str, tuple[_CreatingApp.Window, list[_CreatingApp.Tab]]] = {}
        self.gate = asyncio.Event()
        self.gate.set()
        self.on_create = None
        self.session_options = session_options or {}
        self.created: list[tuple[str | None, dict]] = []
        # Each create request's `select`, and the focus iTerm2 reports: whether it is the active app, and which
        # window has keyboard focus. `raises_new_windows` makes a new window take focus whatever `select` says.
        self.selects: list[bool] = []
        self.app_active: bool | None = None
        self.current_terminal_window_id: str | None = None
        self.raises_new_windows = False
        # The windows' stacking order, front first. A brand-new window is always ordered front, as iterm2's docs say.
        self.order: list[str] = []
        self._refreshing = False
        self._ids = iter(range(1, 100))

    async def async_refresh(self):
        if self._refreshing:
            return
        self._refreshing = True
        try:
            await self.gate.wait()
            self.tree = {window_id: (window, list(window.tabs)) for window_id, window in self.live.items()}
        finally:
            self._refreshing = False

    async def get(self, _conn):
        await self.async_refresh()
        return self

    def get_window_by_id(self, window_id):
        return self.tree[window_id][0] if window_id in self.tree else None

    def _find(self, session_id):
        return next(((w, tab) for w, tabs in self.tree.values() for tab in tabs if tab.current_session.session_id == session_id),
                    (None, None))

    def get_session_by_id(self, session_id):
        _window, tab = self._find(session_id)
        return tab.current_session if tab else None

    # The library's `Window.delegate`, which is the App.
    async def window_delegate_get_window_with_session_id(self, session_id):
        await self.async_refresh()
        return self._find(session_id)[0]

    async def window_delegate_get_tab_with_session_id(self, session_id):
        await self.async_refresh()
        return self._find(session_id)[1]

    def add_window(self, window_id):
        self.live[window_id] = _CreatingApp.Window(self, window_id)
        self.order_front(window_id)
        return self.live[window_id]

    def order_front(self, window_id):
        self.order = [window_id] + [w for w in self.order if w != window_id]

    @property
    def frontmost(self):
        return self.order[0] if self.order else None

    async def create_tab_rpc(self, _conn, profile=None, window=None, index=None, command=None, profile_customizations=None,
                             select=True):
        self.created.append((window, profile_customizations))
        self.selects.append(select)
        win = self.live[window] if window else self.add_window(f"w{next(self._ids)}")
        if window is None and (select or self.raises_new_windows):
            self.current_terminal_window_id = win.window_id
        session_id = f"s{next(self._ids)}"
        win.tabs.append(_CreatingApp.Tab(_CreatingApp.Session(session_id, **self.session_options)))
        if self.on_create:
            await self.on_create()
        reply = iterm2.api_pb2.ServerOriginatedMessage()
        reply.create_tab_response.status = iterm2.api_pb2.CreateTabResponse.Status.Value("OK")
        reply.create_tab_response.window_id, reply.create_tab_response.session_id = win.window_id, session_id
        return reply


@pytest.fixture
def creating_app(monkeypatch):
    def make(**session_options) -> tuple[ItermBridge, _CreatingApp]:
        app = _CreatingApp(session_options)
        monkeypatch.setattr(iterm2, "async_get_app", app.get)
        monkeypatch.setattr(iterm2.rpc, "async_create_tab", app.create_tab_rpc)
        monkeypatch.setattr(iterm2.Window, "delegate", app, raising=False)
        bridge = ItermBridge()
        bridge._conn = object()  # type: ignore[assignment]  # never read: every request is faked
        return bridge, app
    return make


def _a_tick_refreshes_meanwhile(bridge: ItermBridge, app: _CreatingApp) -> list[asyncio.Task]:
    """Makes a tick's refresh start while iTerm2 makes the window or tab, and hold until `gate`."""
    ticks: list[asyncio.Task] = []

    async def refresh_starts():
        app.gate.clear()
        ticks.append(asyncio.create_task(bridge._app()))
        await asyncio.sleep(0)  # the tick is refreshing now

    app.on_create = refresh_starts
    return ticks


async def _once_the_tick_ends(app: _CreatingApp, ticks: list[asyncio.Task], creating: Awaitable[T]) -> T:
    task = asyncio.ensure_future(creating)
    for _ in range(5):
        await asyncio.sleep(0)
    app.gate.set()
    result = await asyncio.wait_for(task, 2)
    await asyncio.gather(*ticks)
    return result


async def test_a_window_made_while_a_refresh_is_in_flight_is_still_found(creating_app):
    """The refresh that finds the new window must not be the one that returns at once while a
    tick's is in flight: its stale tree lacks the window, and an error would make the app retry
    and open a second one, untagged, so no dedupe finds it."""
    bridge, app = creating_app()
    ticks = _a_tick_refreshes_meanwhile(bridge, app)
    frame = iterm_bridge.Frame(0, 0, 10, 10)

    assert await _once_the_tick_ends(app, ticks, bridge.create_window("/wt", "x", {"aiterm_task": "t1"}, frame)) == ("w1", "s2")
    assert len(app.created) == 1
    window = app.live["w1"]
    assert window.current_tab.current_session.variables == {"user.aiterm_task": "t1"}
    assert window.frames and window.activated


async def test_a_tab_made_while_a_refresh_is_in_flight_is_still_found(creating_app):
    bridge, app = creating_app()
    app.add_window("w0").tabs.append(_CreatingApp.Tab(_CreatingApp.Session("s0")))
    ticks = _a_tick_refreshes_meanwhile(bridge, app)

    assert await _once_the_tick_ends(app, ticks, bridge.create_tab("w0", {"aiterm_task": "t1"})) == "s1"
    assert [window for window, _profile in app.created] == ["w0"]
    assert app.created[0][1]["Working Directory"] == json.dumps("/first"), "no anchor given: the window's first tab's directory"
    assert app.live["w0"].current_tab.current_session.variables == {"user.aiterm_task": "t1"}


async def test_a_window_is_returned_even_if_setting_it_up_times_out(creating_app, monkeypatch):
    """Once iTerm2 has made the window, an error would make the app retry and open a second one."""
    monkeypatch.setattr(iterm_bridge, "ITERM_CALL_SECONDS", 0.05)
    bridge, _app = creating_app(hangs=True)
    frame = iterm_bridge.Frame(0, 0, 10, 10)
    assert await asyncio.wait_for(bridge.create_window("/wt", "x", {"aiterm_task": "t1"}, frame), 2) == ("w1", "s2")


async def test_a_background_window_is_placed_and_tagged_but_not_activated(creating_app):
    """A task an operator starts opens behind your work."""
    bridge, app = creating_app()
    frame = iterm_bridge.Frame(0, 0, 10, 10)
    assert await bridge.create_window("/wt", "x", {"aiterm_task": "t1"}, frame, background=True) == ("w1", "s2")
    window = app.live["w1"]
    assert window.frames and not window.activated
    assert window.current_tab.current_session.variables == {"user.aiterm_task": "t1"}


def _person_typing_in_w0(app: _CreatingApp) -> _CreatingApp.Window:
    """T3's snag: the person types in window w0, iTerm2 the active app, while submit_plan's start makes T3's window."""
    w0 = app.add_window("w0")
    w0.tabs.append(_CreatingApp.Tab(_CreatingApp.Session("s0")))
    app.app_active, app.current_terminal_window_id = True, "w0"
    return w0


async def test_t3s_background_window_is_asked_for_without_selecting_it(creating_app):
    """A task's new window opens behind your work, as open_tab's tabs do: iTerm2 is asked not to select it."""
    bridge, app = creating_app()
    _person_typing_in_w0(app)
    await bridge._app()  # the tick the daemon runs just before it creates a task window
    wid, _sid = await bridge.create_window("/wt", "T3", {"aiterm_task": "t3"}, iterm_bridge.Frame(0, 0, 10, 10), background=True)
    assert app.selects == [False]
    assert app.current_terminal_window_id == "w0" and not app.live[wid].activated


async def test_a_background_window_that_kept_off_the_keyboard_still_goes_behind_your_window(creating_app):
    """iTerm2 orders a brand-new window front even unselected: without taking keyboard focus it still covers the
    window you were typing in, which is ordered front again before the agent command is typed."""
    bridge, app = creating_app()
    w0 = _person_typing_in_w0(app)
    await bridge._app()
    wid, _sid = await bridge.create_window("/wt", "T3", {"aiterm_task": "t3"}, iterm_bridge.Frame(0, 0, 10, 10), background=True)
    assert app.order == ["w0", wid] and app.current_terminal_window_id == "w0"
    assert w0.activated and not app.live[wid].activated


async def test_t3s_background_window_that_took_focus_anyway_gives_it_back(creating_app):
    """iTerm2 may still raise a brand-new window: keyboard focus goes back to the window you were typing in,
    before the agent command is typed, and the new window is never activated."""
    bridge, app = creating_app()
    w0 = _person_typing_in_w0(app)
    app.raises_new_windows = True
    await bridge._app()
    wid, _sid = await bridge.create_window("/wt", "T3", {"aiterm_task": "t3"}, iterm_bridge.Frame(0, 0, 10, 10), background=True)
    assert w0.activated and app.current_terminal_window_id == "w0" and app.frontmost == "w0"
    assert not app.live[wid].activated


async def test_a_background_window_gives_focus_back_when_iterm2_was_not_the_active_app(creating_app):
    """You were in another app: iTerm2 still made the new window its key one, so switching back would land your keys
    there. The window that had focus gets it back; activating a window does not activate iTerm2 (probed live: it
    stays behind the app you are in) and the new window is never activated."""
    bridge, app = creating_app()
    w0 = _person_typing_in_w0(app)
    app.app_active, app.raises_new_windows = False, True
    await bridge._app()
    wid, _sid = await bridge.create_window("/wt", "T3", {"aiterm_task": "t3"}, iterm_bridge.Frame(0, 0, 10, 10), background=True)
    assert w0.activated and app.current_terminal_window_id == "w0" and not app.app_active
    assert not app.live[wid].activated


async def test_a_foreground_window_is_selected_and_activated(creating_app):
    bridge, app = creating_app()
    w0 = _person_typing_in_w0(app)
    await bridge._app()
    wid, _sid = await bridge.create_window("/wt", "mine", {"aiterm_task": "t1"}, iterm_bridge.Frame(0, 0, 10, 10))
    assert app.selects == [True] and app.live[wid].activated and not w0.activated and app.frontmost == wid


async def test_a_background_tab_is_tagged_but_not_selected(creating_app, monkeypatch):
    """An Operator's extra worker tab opens behind your work: iTerm2 is asked not to select it,
    which also leaves its window where it is and keyboard focus where you had it."""
    bridge, app = creating_app()
    app.add_window("w0").tabs.append(_CreatingApp.Tab(_CreatingApp.Session("s0")))
    selected: list[bool] = []
    asked = app.create_tab_rpc

    async def create_tab_rpc(*args, select=True, **kwargs):
        selected.append(select)
        return await asked(*args, select=select, **kwargs)

    monkeypatch.setattr(iterm2.rpc, "async_create_tab", create_tab_rpc)
    tags = {"aiterm_task": "t1", "aiterm_tab": "review"}
    assert await bridge.create_tab("w0", tags, cwd="/wt", background=True) == "s1"
    assert await bridge.create_tab("w0", {"aiterm_task": "t1"}, cwd="/wt") == "s2"
    assert selected == [False, True]
    assert app.live["w0"].tabs[1].current_session.variables == {"user.aiterm_task": "t1", "user.aiterm_tab": "review"}


async def test_a_tab_is_returned_even_if_tagging_it_fails(creating_app):
    bridge, app = creating_app(fails=True)
    app.add_window("w0")
    assert await bridge.create_tab("w0", {"aiterm_task": "t1"}, cwd="/wt") == "s1"


async def test_a_key_pressed_in_any_session_is_reported_with_that_session(real_registration):
    """One monitor for every session: iTerm2 reports each key-down with the session it went to, and
    lets the key through (a monitor, not a filter). Its characters and modifiers come along, for
    what the key did to the input (keystrokes.TypingGuard)."""
    conns, _requests = real_registration
    bridge = ItermBridge()
    await bridge.connect()
    typed: list[tuple[str, str, frozenset[str]]] = []

    async def record(session_id: str, characters: str, modifiers: frozenset[str]) -> None:
        typed.append((session_id, characters, modifiers))

    bridge.on_keystroke(record)
    message = iterm2.api_pb2.ServerOriginatedMessage()
    message.notification.keystroke_notification.session = "s7"
    message.notification.keystroke_notification.characters = "a"
    await iterm2.notifications._async_dispatch_helper(conns[0], message)
    message = iterm2.api_pb2.ServerOriginatedMessage()
    message.notification.keystroke_notification.session = "s7"
    message.notification.keystroke_notification.characters = "\r"
    message.notification.keystroke_notification.modifiers.extend(
        [iterm2.api_pb2.Modifiers.SHIFT, iterm2.api_pb2.Modifiers.NUMPAD])
    await iterm2.notifications._async_dispatch_helper(conns[0], message)
    assert typed == [("s7", "a", frozenset()), ("s7", "\r", frozenset({"shift"}))]


async def test_a_refused_keystroke_monitor_does_not_fail_the_connection(patched_connect, monkeypatch, caplog):
    async def refused(_conn, _cb):
        raise iterm2.notifications.SubscriptionException("REQUEST_MALFORMED")

    monkeypatch.setattr(iterm2.notifications, "async_subscribe_to_keystroke_notification", refused)
    bridge = ItermBridge()
    assert await bridge.connect() == "3.7.2"
    assert bridge.is_connected()
    assert "keystroke monitor" in caplog.text
    assert bridge.keystroke_epoch() is None


async def test_monitor_epoch_exists_only_while_subscription_is_live(patched_connect):
    bridge = ItermBridge()
    assert bridge.keystroke_epoch() is None
    await bridge.connect()
    first = bridge.keystroke_epoch()
    assert first is not None
    await bridge.close()
    assert bridge.keystroke_epoch() is None
    await bridge.connect()
    assert bridge.keystroke_epoch() is not None and bridge.keystroke_epoch() is not first
    await bridge.close()


# Claude Code's folder-trust dialog as iTerm2 handed it back on 2026-10-21: the cells Claude skips
# with cursor moves come back as NUL, not as spaces.
_DRAWN_WITH_NULS = ["❯  claude --permission-mode default", "",
                    "\x00Quick\x00safety\x00check:\x00Is\x00this\x00a\x00project\x00you\x00created\x00or\x00one\x00you\x00trust?",
                    "\x00❯\x00No,\x00exit", "\x00\x00\x00Yes,\x00I\x00trust\x00this\x00folder", "",
                    "\x00Enter\x00to\x00confirm\x00·\x00Esc\x00to\x00cancel"]


def test_a_screen_reads_its_skipped_cells_as_spaces():
    screen = iterm_bridge.screen_string(_DRAWN_WITH_NULS)
    assert "\x00" not in screen
    assert screen.splitlines()[4] == "   Yes, I trust this folder"


def test_a_prompt_drawn_with_skipped_cells_is_still_seen():
    from aitermd.delivery import open_prompt
    from aitermd.status import shows_trust_prompt
    screen = iterm_bridge.screen_string(_DRAWN_WITH_NULS)
    assert open_prompt("claude", screen) == "startup"
    assert shows_trust_prompt("claude", screen)


async def test_closing_stops_the_librarys_reader_before_the_socket_closes():
    # The library's reader prints a traceback when the socket closes under it, and iTerm2 is slow to
    # answer the close: cancelled first, it stops quietly.
    conn = _FakeConn()
    under_the_reader = []

    async def reader():
        await conn.websocket.wait_closed()
        under_the_reader.append("closed")

    task = asyncio.ensure_future(reader())
    conn._Connection__dispatch_forever_future = task  # the name the library mangles its own to
    await asyncio.sleep(0)
    await iterm_bridge._close(conn)
    await asyncio.sleep(0)
    assert task.cancelled() and under_the_reader == [] and conn.websocket.closed


async def test_one_failed_disconnect_callback_does_not_skip_the_rest(patched_connect):
    bridge = ItermBridge()
    called = []

    async def broken():
        raise RuntimeError("callback failed")

    async def next_callback():
        called.append(True)

    bridge.on_disconnect(broken)
    bridge.on_disconnect(next_callback)
    await bridge.connect()
    watch = bridge._watch_task
    await patched_connect[0].websocket.close()
    await watch
    assert called == [True]


def test_ghost_text_is_blanked_in_the_typed_view_of_a_captured_screen():
    # Claude Code 2.1.318 draws its empty input's placeholder faint: it reads as text, but nobody typed it.
    screen = captured_screens.lines(captured_screens.CLAUDE_IDLE)
    line = next(line for line in screen if line.string.startswith("❯"))
    assert line.string == "❯\xa0Try \"write a test for <filepath>\""
    assert iterm_bridge.typed_line(line).rstrip() == "❯"
    assert len(iterm_bridge.typed_line(line)) == len(line.string), "cell for cell, so positions still match"


@pytest.mark.parametrize("text,faint,inverse,typed", [
    pytest.param("❯ hello", [], [], "❯ hello", id="typed text"),
    pytest.param("❯ Try it", [[3, 8]], [[2, 3]], "❯       ", id="the cursor on a placeholder's first character"),
    pytest.param("❯ hello", [], [[6, 7]], "❯ hello", id="the cursor on typed text"),
    pytest.param("❯ /mod", [[5, 6]], [], "❯ /mo ", id="typed text and a faint completion"),
])
def test_the_typed_view_keeps_typed_cells_and_blanks_ghost_ones(text, faint, inverse, typed):
    assert iterm_bridge.typed_line(captured_screens.Line(text, faint, inverse)) == typed


async def test_one_screen_read_gives_its_text_and_its_typed_view(monkeypatch):
    screen = captured_screens.lines(captured_screens.CLAUDE_IDLE)

    class Contents:
        number_of_lines = len(screen)

        def line(self, i):
            return screen[i]

    class Session:
        async def async_get_screen_contents(self):
            return Contents()

    bridge = ItermBridge()

    async def session(session_id, app=None):
        if session_id != "s1":
            raise SessionNotFound(session_id)
        return Session()

    monkeypatch.setattr(bridge, "_session", session)
    read = await bridge.typed_screen("s1")
    assert read is not None and read.text == captured_screens.text(screen)
    typed = read.typed.splitlines()
    arrow = next(i for i, line in enumerate(screen) if line.string.startswith("❯"))
    assert typed[arrow].rstrip() == "❯", "the placeholder is blanked"
    assert typed[arrow - 1] == screen[arrow - 1].string, "the rule above it is not faint, and is kept"
    assert await bridge.typed_screen("gone") is None


@pytest.fixture
def closing_sdk(monkeypatch):
    """Real SDK hierarchy decoding, with only transaction/list/variable/close I/O faked."""
    state = types.SimpleNamespace(active=False, calls=[], tags={'s1': 'task', 's2': 'task'}, projects={}, terminals={},
                                  layouts={'w1': {'split': ['s1']}, 'w2': {'split': ['s2']}}, fail=None)
    bridge = ItermBridge()
    bridge._conn = object()

    class Transaction:
        def __init__(self, _connection):
            pass

        async def __aenter__(self):
            assert not state.active
            state.active = True
            state.calls.append(('begin',))

        async def __aexit__(self, *_args):
            state.calls.append(('end',))
            state.active = False

    async def forbidden(*_args, **_kwargs):
        raise AssertionError('App setup/refresh must not run inside ownership validation')

    async def listed(_connection):
        assert state.active
        state.calls.append(('list',))
        result = iterm2.api_pb2.ServerOriginatedMessage()
        for wid, layout in state.layouts.items():
            window = result.list_sessions_response.windows.add(window_id=wid)
            tab = window.tabs.add(tab_id=wid)
            for sid in layout.get('split', []):
                tab.root.links.add().session.unique_identifier = sid
            for sid in layout.get('floating', []):
                tab.floating_panes.add().session.unique_identifier = sid
            for sid in layout.get('minimized', []):
                tab.minimized_sessions.add(unique_identifier=sid)
        return result

    async def variables(_connection, sid, _sets, gets):
        assert state.active
        state.calls.append(('read', sid))
        if state.fail is not None:
            raise state.fail
        values = {'commandLine': '-zsh', 'jobPid': 123, 'autoName': sid, 'path': '/synthetic',
                  'user.aiterm_task': state.tags.get(sid), 'user.aiterm_project': state.projects.get(sid),
                  'user.aiterm_terminal': state.terminals.get(sid), 'user.aiterm_tab': None,
                  'user.aiterm_codex_thread': None, 'user.aiterm_parent': None,
                  'status': None, 'statusDetail': None}
        result = iterm2.api_pb2.ServerOriginatedMessage()
        result.variable_response.status = iterm2.api_pb2.VariableResponse.Status.Value('OK')
        result.variable_response.values.extend(json.dumps(values[key]) for key in gets)
        return result

    async def close(_connection, *, windows=None, sessions=None, force=False):
        assert state.active and force
        state.calls.append(('close', windows, sessions))
        result = iterm2.api_pb2.ServerOriginatedMessage()
        result.close_response.statuses.extend([iterm2.api_pb2.CloseResponse.Status.Value('OK')] * len(windows or sessions))
        return result

    monkeypatch.setattr(iterm2, 'Transaction', Transaction)
    monkeypatch.setattr(iterm2.rpc, 'async_list_sessions', listed)
    monkeypatch.setattr(iterm2.rpc, 'async_variable', variables)
    monkeypatch.setattr(iterm2.rpc, 'async_close', close)
    monkeypatch.setattr(bridge, '_app', forbidden)
    return bridge, state


@pytest.mark.parametrize('placement', ['split', 'floating', 'minimized'])
@pytest.mark.parametrize('tag', [None, 'another-task'])
async def test_a_bad_later_window_prevents_every_close_in_the_batch(closing_sdk, placement, tag):
    bridge, state = closing_sdk
    state.layouts['w2'] = {'split': ['s2'], placement: ['s2', 'foreign'] if placement == 'split' else ['foreign']}
    state.tags['foreign'] = tag
    with pytest.raises(TargetNotOwned):
        await bridge.close_windows(['w1', 'w2'], TerminalOwner(task_id='task'))
    assert not any(call[0] == 'close' for call in state.calls)
    assert state.calls[0] == ('begin',) and state.calls[-1] == ('end',)
    assert not state.active


async def test_owned_windows_are_validated_together_then_closed_once(closing_sdk):
    bridge, state = closing_sdk
    await bridge.close_windows(['w1', 'already-gone', 'w2'], TerminalOwner(task_id='task'))
    assert state.calls == [('begin',), ('list',), ('read', 's1'), ('read', 's2'),
                           ('close', ['w1', 'w2'], None), ('end',)]
    state.calls.clear()
    await bridge.close_windows(['already-gone'], TerminalOwner(task_id='task'))
    assert state.calls == [('begin',), ('list',), ('end',)]


def terminal_window(state, window_id, sessions):
    """`sessions` as one window's panes, each session's project and terminal tag as given."""
    state.layouts = {window_id: {'split': list(sessions)}}
    state.tags = {}
    for sid, (project, terminal) in sessions.items():
        state.projects[sid], state.terminals[sid] = project, terminal


TERMINAL = TerminalOwner(project_id='p1', terminal_id='term1')


async def test_a_terminal_window_opened_before_terminal_tags_closes(closing_sdk):
    # Opened before 2026-10-11: the project tag alone, on every session of the window.
    bridge, state = closing_sdk
    terminal_window(state, 'w1', {'s1': ('p1', None), 's2': ('p1', None)})
    await bridge.close_windows(['w1'], TERMINAL)
    assert ('close', ['w1'], None) in state.calls


@pytest.mark.parametrize('tagged', ['term1', 'term2'])
async def test_a_session_without_the_terminal_tag_beside_one_with_a_tag_is_refused(closing_sdk, tagged):
    bridge, state = closing_sdk
    terminal_window(state, 'w1', {'s1': ('p1', tagged), 's2': ('p1', None)})
    with pytest.raises(TargetNotOwned):
        await bridge.close_windows(['w1'], TERMINAL)
    assert not any(call[0] == 'close' for call in state.calls)


@pytest.mark.parametrize('sessions', [
    {'s1': ('p2', None)},              # another project's legacy terminal
    {'s1': ('p1', None), 's2': (None, None)},  # a Cmd+T tab in a legacy terminal
])
async def test_a_legacy_terminal_window_still_needs_every_session_to_be_the_projects(closing_sdk, sessions):
    bridge, state = closing_sdk
    terminal_window(state, 'w1', sessions)
    with pytest.raises(TargetNotOwned):
        await bridge.close_windows(['w1'], TERMINAL)


@pytest.mark.parametrize('tags,owned', [
    ([{'aiterm_task': 't1'}], True),
    ([{'aiterm_task': 't1'}, {'aiterm_task': 't1', 'aiterm_project': 'p1'}], False),
    ([{'aiterm_task': 't1', 'aiterm_terminal': 'term1'}], False),
    ([{'aiterm_task': 't1'}, {}], False),
    ([], False),
])
def test_a_task_owns_a_window_only_where_every_session_is_its_own(tags, owned):
    assert TerminalOwner(task_id='t1').owns_window(tags) is owned


@pytest.mark.parametrize('tags,owned', [
    ([{'aiterm_project': 'p1', 'aiterm_terminal': 'term1'}], True),
    ([{'aiterm_project': 'p1'}, {'aiterm_project': 'p1'}], True),
    ([{'aiterm_project': 'p1', 'aiterm_terminal': 'term1'}, {'aiterm_project': 'p1'}], False),
    ([{'aiterm_project': 'p1', 'aiterm_task': 't1'}], False),
    ([{'aiterm_project': 'p1'}, {}], False),
    ([], False),
])
def test_a_terminal_owns_a_window_tagged_for_it_or_by_its_project_alone(tags, owned):
    assert TERMINAL.owns_window(tags) is owned


async def test_a_legacy_terminal_session_alone_is_not_closed_by_session(closing_sdk):
    # Closing one session sees no window to judge the legacy rule by: it keeps needing both tags.
    bridge, state = closing_sdk
    terminal_window(state, 'w1', {'s1': ('p1', None)})
    with pytest.raises(TargetNotOwned):
        await bridge.close_session('s1', TERMINAL)


async def test_close_idle_session_preserves_unowned_siblings(closing_sdk):
    bridge, state = closing_sdk
    state.layouts['w1']['split'].append('plain')
    state.tags['plain'] = None
    await bridge.close_session('s1', TerminalOwner(task_id='task'))
    assert ('close', None, ['s1']) in state.calls
    assert ('read', 'plain') not in state.calls
    state.calls.clear()
    with pytest.raises(TargetNotOwned):
        await bridge.close_session('plain', TerminalOwner(task_id='task'))
    assert not any(call[0] == 'close' for call in state.calls)


async def test_unreadable_ownership_refuses_and_releases_the_transaction(closing_sdk):
    bridge, state = closing_sdk
    state.fail = ItermUnavailable('synthetic read failure')
    with pytest.raises(ItermUnavailable):
        await bridge.close_windows(['w1'], TerminalOwner(task_id='task'))
    assert not state.active and not bridge._mutation_lock.locked()
    assert not any(call[0] == 'close' for call in state.calls)
    state.fail = None
    await bridge.close_windows(['w1'], TerminalOwner(task_id='task'))
    assert ('close', ['w1'], None) in state.calls


async def test_a_read_timeout_cannot_hang_in_transaction_cleanup(closing_sdk, monkeypatch):
    bridge, state = closing_sdk
    monkeypatch.setattr('aitermd.iterm_bridge.ITERM_CALL_SECONDS', 0.01)
    transaction = iterm2.Transaction

    class StuckExit(transaction):
        async def __aexit__(self, *_args):
            await asyncio.Event().wait()

    async def stuck_read(*_args, **_kwargs):
        await asyncio.Event().wait()

    dropped = []

    async def close_connection(conn):
        dropped.append(conn)
        state.active = False

    monkeypatch.setattr(iterm2, 'Transaction', StuckExit)
    monkeypatch.setattr(iterm2.rpc, 'async_variable', stuck_read)
    monkeypatch.setattr('aitermd.iterm_bridge._close', close_connection)
    with pytest.raises(ItermUnavailable):
        await asyncio.wait_for(bridge.close_windows(['w1'], TerminalOwner(task_id='task')), 0.5)
    assert dropped and not bridge._mutation_lock.locked() and not bridge._refresh_lock.locked()
    assert not any(call[0] == 'close' for call in state.calls)


async def test_another_bridge_mutation_cannot_enter_the_validation_close_gap(closing_sdk, monkeypatch):
    bridge, state = closing_sdk
    checked, release = asyncio.Event(), asyncio.Event()
    read = iterm2.rpc.async_variable

    async def held_read(*args, **kwargs):
        answer = await read(*args, **kwargs)
        checked.set()
        await release.wait()
        return answer

    handle = _Handle()

    async def write_tag(name, value):
        state.calls.append(('tagWrite', name, value))

    handle.async_set_variable = write_tag
    tree = _Tree(sessions=['s1'])
    tree.sessions['s1'] = handle
    bridge._tree = tree
    monkeypatch.setattr(iterm2.rpc, 'async_variable', held_read)
    closing = asyncio.create_task(bridge.close_windows(['w1'], TerminalOwner(task_id='task')))
    mutating = None
    try:
        await asyncio.wait_for(checked.wait(), 2)
        mutating = asyncio.create_task(bridge.set_session_tags('s1', {'aiterm_task': 'another-task'}))
        await asyncio.sleep(0)  # let the competing public mutation reach its gate
        assert not any(call[0] == 'tagWrite' for call in state.calls)
        release.set()
        await asyncio.wait_for(closing, 2)
        await asyncio.wait_for(mutating, 2)
        kinds = [call[0] for call in state.calls]
        assert kinds.index('close') < kinds.index('end') < kinds.index('tagWrite')
    finally:
        release.set()
        for task in (closing, mutating):
            if task is not None and not task.done():
                task.cancel()
        await asyncio.gather(*(task for task in (closing, mutating) if task is not None), return_exceptions=True)


async def test_delivery_state_is_revalidated_after_owner_reads_before_the_sdk_close(closing_sdk):
    bridge, state = closing_sdk
    seen: list[tuple[int | None, str | None]] = []

    def changed(job_pid: int | None, command_line: str | None):
        seen.append((job_pid, command_line))
        state.calls.append(('deliveryRefused',))
        raise RuntimeError('synthetic worker changed')

    with pytest.raises(RuntimeError, match='synthetic worker changed'):
        await bridge.close_session('s1', TerminalOwner(task_id='task'), changed)
    assert seen == [(123, '-zsh')]
    assert state.calls == [('begin',), ('list',), ('read', 's1'), ('deliveryRefused',), ('end',)]
    assert not bridge._mutation_lock.locked() and not bridge._refresh_lock.locked()


async def test_window_close_revalidates_session_ids_inside_the_ownership_transaction(closing_sdk):
    bridge, state = closing_sdk
    seen: list[list[tuple[str, int | None, str | None]]] = []

    def busy(sessions: list[tuple[str, int | None, str | None]]) -> None:
        seen.append(sessions)
        state.calls.append(('windowDeferred',))
        raise RuntimeError('background work active')

    with pytest.raises(RuntimeError, match='background work active'):
        await bridge.close_windows(['w1'], TerminalOwner(task_id='task'), busy)
    assert seen == [[('s1', 123, '-zsh')]]
    assert state.calls == [('begin',), ('list',), ('read', 's1'), ('windowDeferred',), ('end',)]
    assert not bridge._mutation_lock.locked() and not bridge._refresh_lock.locked()
