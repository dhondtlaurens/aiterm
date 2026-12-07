import asyncio
from http.client import HTTPConnection
import json
import os
import sys
import tempfile
from pathlib import Path
import socketserver
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest

from aitermd import connection
from aitermd.agents.claude import ClaudeSessionFiles
from aitermd.agents.codex import CodexSessionFiles
from aitermd.connection import ItermSupervisor
from aitermd.hooks_server import HookServer
from aitermd.rpc_server import RpcServer
from aitermd.rpc_auth import AUTHENTICATE, LaunchAuthority
from aitermd.service import Service
from aitermd.test_activity import TestActivityReader
from tests.fake_iterm import FakeIterm

TEST_AUTHORITY = LaunchAuthority(os.getpid(), "a" * 64)


async def app_connection(path):
    """An explicit app handshake on a disposable test socket; ordinary clients use asyncio directly."""
    reader, writer = await asyncio.open_unix_connection(path)
    writer.write((json.dumps({"id": 0, "method": AUTHENTICATE,
                            "params": {"credential": TEST_AUTHORITY.credential}}) + "\n").encode())
    await writer.drain()
    reply = json.loads(await asyncio.wait_for(reader.readline(), 2))
    assert reply == {"id": 0, "result": {}}, reply
    return reader, writer


class LiveRecordsGuard:
    """Reject live-queue access before the operating system can open or list it."""

    def __init__(self):
        self.attempts: list[tuple[str, str]] = []
        sys.addaudithook(self.check)

    def check(self, event, args):
        if event not in ("open", "os.scandir", "os.listdir") or not args:
            return
        if not isinstance(args[0], (str, bytes)):
            return
        path = os.path.abspath(os.fsdecode(args[0]))
        roots = ("/tmp/aiterm-test.lock.runs", "/private/tmp/aiterm-test.lock.runs")
        if any(path == root or path.startswith(root + "/") for root in roots):
            self.attempts.append((event, path))
            raise PermissionError(f"test blocked from live queue records: {event} {path}")


LIVE_RECORDS = LiveRecordsGuard()


@pytest.fixture(autouse=True)
def no_live_queue_records():
    before = len(LIVE_RECORDS.attempts)
    yield
    assert not LIVE_RECORDS.attempts[before:], f"test attempted live queue access: {LIVE_RECORDS.attempts[before:]}"


def pytest_sessionfinish(session, exitstatus):
    # A late worker may try after its fixture teardown. Access is still blocked and fails the run.
    if LIVE_RECORDS.attempts:
        session.exitstatus = 1
    COMPAT_RESULTS.write(session)


class CompatResults:
    """With AITERM_COMPAT_RESULTS=<file> (scripts/compat-check.sh), each test's `compat` marker and
    outcome, for the capability matrix (tools/compat_matrix.py): {nodeid, name, agent, caps,
    secondary, outcome}, with how many tests were collected and the session's exit status, so a run
    that stopped short reads as incomplete. A test's agent is its marker's, or its `agent` parameter."""

    def __init__(self):
        self.path = os.environ.get("AITERM_COMPAT_RESULTS")
        self.tests: dict[str, dict] = {}
        self.outcomes: dict[str, str] = {}

    def collected(self, items):
        for item in items:
            marker = item.get_closest_marker("compat")
            params = getattr(getattr(item, "callspec", None), "params", {})
            found = marker.kwargs if marker else {}
            self.tests[item.nodeid] = {
                "nodeid": item.nodeid, "name": item.name, "agent": found.get("agent") or params.get("agent"),
                "caps": list(found.get("caps", ())), "secondary": list(found.get("secondary", ()))}

    def report(self, report):
        # A failed setup or teardown fails the test; a skip anywhere is a skip.
        if report.failed:
            self.outcomes[report.nodeid] = "failed"
        elif report.skipped and self.outcomes.get(report.nodeid) != "failed":
            self.outcomes[report.nodeid] = "skipped"
        elif report.when == "call" and report.nodeid not in self.outcomes:
            self.outcomes[report.nodeid] = "passed"

    def write(self, session):
        if not self.path:
            return
        results = [test | {"outcome": self.outcomes[nodeid]} for nodeid, test in self.tests.items() if nodeid in self.outcomes]
        Path(self.path).write_text(json.dumps({"collected": len(self.tests), "exitstatus": int(session.exitstatus),
                                               "results": results}, indent=2) + "\n", encoding="utf-8")


COMPAT_RESULTS = CompatResults()


def pytest_collection_modifyitems(config, items):
    if COMPAT_RESULTS.path:
        COMPAT_RESULTS.collected(items)


def pytest_runtest_logreport(report):
    if COMPAT_RESULTS.path:
        COMPAT_RESULTS.report(report)


async def wait_until(predicate, timeout=2.0):
    """Polls `predicate` until it holds, failing the test once `timeout` seconds pass without it."""
    deadline = asyncio.get_running_loop().time() + timeout
    while not predicate():
        assert asyncio.get_running_loop().time() < deadline, "timed out"
        await asyncio.sleep(0.005)


class LaunchRecorder:
    """A launch_iterm that opens nothing, and counts how often it was asked to."""

    def __init__(self):
        self.calls = 0

    async def __call__(self) -> None:
        self.calls += 1


@pytest.fixture(autouse=True)
def no_real_iterm_launch(monkeypatch):
    """Stands in for `open -a iTerm` in every test, and fails the one that reaches it: a supervisor
    built without a launch_iterm of its own would otherwise open the real iTerm2. It records rather
    than raises, because the reconnect loop logs and swallows whatever a launch raises."""
    reached = []

    async def refuse() -> None:
        reached.append(1)

    monkeypatch.setattr(connection, "_launch_iterm", refuse)
    yield
    assert not reached, "a test reached the real `open -a iTerm`: give its ItermSupervisor a launch_iterm"


@pytest.fixture
def away_from_utc():
    """The wall clock half an hour off any whole-hour zone, so a timestamp read as local time reads wrong wherever the
    suite runs."""
    before = os.environ.get("TZ")
    os.environ["TZ"] = "Asia/Kolkata"
    time.tzset()
    yield
    if before is None:
        os.environ.pop("TZ", None)
    else:
        os.environ["TZ"] = before
    time.tzset()


@pytest.fixture
def sock_dir():
    """A directory for Unix sockets. pytest's tmp_path is longer than the 104 bytes macOS allows
    a socket path."""
    with tempfile.TemporaryDirectory(prefix="t", dir="/tmp") as path:
        yield path


@pytest.fixture
async def make_service(tmp_path, sock_dir):
    """Builds Services, unstarted, and stops every one after the test. Each gets a FakeIterm, its
    own RPC socket, a hook server on a private scratch socket, Claude session files under tmp_path, a clock
    stopped at 1000, unless overridden: any Service argument can be, and `supervisor` can also be a
    dict of ItermSupervisor arguments, built over that service's iTerm2 and RPC server. A supervisor
    the factory builds opens iTerm2 through a LaunchRecorder, unless told otherwise. Operator run tokens
    are read from `tmp_path / "operator-runs"`, and the program status shadow written to `tmp_path`, never the real
    Application Support folder."""
    built: list[Service] = []

    def make(*, supervisor=None, **overrides) -> Service:
        iterm = overrides.pop("iterm", None) or FakeIterm()
        rpc = overrides.pop("rpc", None) or RpcServer(os.path.join(sock_dir, f"s{len(built)}.sock"), authority=TEST_AUTHORITY)
        if supervisor is None or isinstance(supervisor, dict):
            options = {"launch_iterm": LaunchRecorder(), **(supervisor or {})}
            supervisor = ItermSupervisor(iterm, rpc.broadcast, lambda: rpc.client_count, **options)
        # The adapters read Claude's session files and Codex's rollouts under tmp_path, unless a test gives its own.
        files = {"claude": {"files": overrides.pop("claude_files", None) or ClaudeSessionFiles(tmp_path / "claude-sessions")},
                 "codex": {"files": overrides.pop("codex_files", None) or CodexSessionFiles(tmp_path / "codex-sessions")}}
        arguments = {"hooks": HookServer(on_post=None, socket_path=Path(sock_dir) / f"h{len(built)}/hooks.sock"),
                     "clock": lambda: 1000, "adapter_options": files,
                     "operator_folder": tmp_path / "operator-runs",
                     "program_status_path": tmp_path / "program-status-shadow.jsonl", **overrides}
        arguments.setdefault("test_activity", TestActivityReader(tmp_path / "test-runs", clock=arguments["clock"]))
        built.append(Service(iterm=iterm, rpc=rpc, supervisor=supervisor, **arguments))
        return built[-1]

    yield make
    for svc in built:
        await svc.stop()


class _Collector(BaseHTTPRequestHandler):
    def do_POST(self):  # BaseHTTPRequestHandler's naming
        body = self.rfile.read(int(self.headers.get("content-length", 0) or 0))
        self.server.received.append((self.path, dict(self.headers), json.loads(body or b"{}")))
        self.send_response(200)
        self.send_header("content-length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *_):
        pass


@pytest.fixture
def daemon():
    """A stand-in for the daemon's hook port that records every POST in `.received` as (path,
    headers, body). It polls for shutdown every 10 ms: `serve_forever` defaults to 0.5 s, which
    `shutdown()` waits out and which was half the suite's wall time."""
    server = HTTPServer(("127.0.0.1", 0), _Collector)
    server.received = []
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True)
    thread.start()
    yield server
    server.shutdown()
    server.server_close()
    thread.join()


@pytest.fixture
def private_daemon(sock_dir):
    """The real shell clients' fixed per-home private endpoint, never the installed helper."""
    home = Path(sock_dir)
    support = home / "Library/Application Support/AiTerm"
    runtime = support / "helper"
    runtime.mkdir(mode=0o700, parents=True)
    path = runtime / "hooks.sock"
    server = socketserver.UnixStreamServer(str(path), _Collector)
    path.chmod(0o600)
    server.home, server.socket_path, server.received = home, path, []
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True)
    thread.start()
    try:
        yield server
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


def posted_before_a_last_post(server):
    """What the `daemon` fixture's `server` recorded before one more POST, the test's own, was
    answered: every POST made before that one. The server takes one connection at a time, in the
    order they were made, so a post started earlier has been read and recorded by the time this
    one is answered. A test that shows nothing was posted asks this instead of waiting out a window
    that a loaded machine could overrun, and that cost half a second a test."""
    if hasattr(server, "socket_path"):
        if not server.socket_path.exists():
            return list(server.received)
        connection = HTTPConnection("localhost", timeout=10)
        connection.sock = socket.socket(socket.AF_UNIX)
        connection.sock.settimeout(10)
        connection.sock.connect(str(server.socket_path))
    else:
        connection = HTTPConnection("127.0.0.1", server.server_port, timeout=10)
    try:
        connection.request("POST", "/last", body=b"{}", headers={"Content-Type": "application/json"})
        connection.getresponse().read()
    finally:
        connection.close()
    *before, last = server.received
    assert last[0] == "/last"
    return before


async def http_request(port, path, body, *, token=None, method="POST", hook=True, iterm_session_id=None):
    """One request to the daemon's /operator route, sent as the operator's Claude sends it: the
    status, and the body as JSON -- as text when it is not JSON, None when there is none."""
    r, w = await asyncio.open_unix_connection(str(port))
    data = json.dumps(body).encode() if body is not None else b""
    head = f"{method} {path} HTTP/1.1\r\nHost: x\r\n"
    if hook:
        head += "X-AiTerm-Hook: 1\r\n"
    if iterm_session_id:
        head += f"X-AiTerm-iTerm-Session: {iterm_session_id}\r\n"
    if token is not None:
        head += f"Authorization: Bearer {token}\r\n"
    w.write((head + f"Content-Type: application/json\r\nContent-Length: {len(data)}\r\n\r\n").encode() + data)
    await w.drain()
    status_and_headers = await asyncio.wait_for(r.readuntil(b"\r\n\r\n"), 5)
    headers = dict(line.decode().lower().split(":", 1) for line in status_and_headers.split(b"\r\n")[1:] if b":" in line)
    payload = await asyncio.wait_for(r.readexactly(int(headers.get("content-length", "0"))), 5)
    w.close()
    await w.wait_closed()
    try:
        parsed = json.loads(payload) if payload else None
    except ValueError:
        parsed = payload.decode()
    return int(status_and_headers.split()[1]), parsed


async def operator_post(port, body, token=None, *, method="POST", hook=True, path="/operator"):
    return await http_request(port, path, body, token=token, method=method, hook=hook)


async def http(port, method, path, body=None, header=True, iterm_session_id=None):
    return (await http_request(port, path, body, method=method, hook=header, iterm_session_id=iterm_session_id))[0]


async def mcp(port, body, iterm_session_id=None):
    return await http_request(port, "/mcp", body, iterm_session_id=iterm_session_id)


async def post_hook(port, path, body):
    return (await http_request(port, path, body))[0]


FRAME = {"x": 324, "y": 36, "w": 1104, "h": 852}


def write_token(root, run_id, token, mode=0o600):
    folder = root / run_id
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "token"
    path.write_text(token + "\n", encoding="utf-8")
    path.chmod(mode)
    return path


async def send(w, request_id, method, params):
    w.write((json.dumps({"id": request_id, "method": method, "params": params}) + "\n").encode())
    await w.drain()


async def read_until(r, matches):
    while True:
        line = json.loads(await asyncio.wait_for(r.readline(), 2))
        if matches(line):
            return line


async def call(r, w, method, params=None, id_=1):
    await send(w, id_, method, params)
    return await read_until(r, lambda message: message.get("id") == id_)


async def task_tab(svc, r, w):
    window = (await call(r, w, "window.createTask", {
        "taskId": "t1", "cwd": "/wt", "title": "x", "frame": FRAME}))["result"]["windowId"]
    return window, svc.iterm.windows[window]["sessions"][0]


async def settle(svc):
    """Drain this test service's outstanding reads and release their finished handles."""
    checks = dict(svc._checks)
    if checks:
        await asyncio.gather(*(asyncio.shield(check) for check in checks.values()), return_exceptions=True)
    for name, check in checks.items():
        if svc._checks.get(name) is check and check.done():
            del svc._checks[name]
