"""The daemon's half of the wire contract with the app: a golden frame of every event, every reply
and every error code, as a running daemon sends them to an attached app, and a manifest of the
protocol's names, written to tests/wire/. The app's WireContractTests decodes each frame with its
production decoders and checks its own names against the manifest, so a change to a model, an
event or a method that the other side was not changed for fails one suite or the other.

The fixtures are checked in, and this test fails while they differ from what the daemon emits. To
regenerate them after a deliberate change to the wire, run (from daemon/)

    AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py

then run the app's WireContractTests against them before committing both.

They live here rather than in app/Tests: they are the daemon's output, written by its suite; they
sit outside every SwiftPM target, so no target has to declare them as resources; and they are
outside the `aitermd` package, so nothing ships them in the app bundle."""
from __future__ import annotations
import asyncio
import json
import os
from dataclasses import replace
from collections.abc import Callable
from pathlib import Path
from typing import Any, get_args

from aitermd import delivery, protocol, service
from aitermd.process_agents import Process
from aitermd.rpc_auth import HELPERS
from uuid import UUID
from aitermd.models import AgentKind, State, StoppedOn
from tests.conftest import FRAME, http_request, operator_post, TEST_AUTHORITY
from aitermd.iterm_bridge import ItermUnavailable
from tests.fake_iterm import FakeIterm

WIRE = Path(__file__).parent / "wire"
UPDATE = "AITERM_UPDATE_WIRE_FIXTURES"
TASK_ID = "2F9C4B7E-5A1D-4C3B-9E8F-0A1B2C3D4E5F"
PROJECT_ID = "7D6E5F4A-3B2C-4D1E-8F9A-0B1C2D3E4F5A"
WORKTREE = "/repo/.worktrees/feat-wire"
REFUSAL = "execution error: Not authorized to send Apple events to iTerm2. (-1743)"
OPERATOR_ID = "5B8A2C1D-9E7F-4A6B-8C3D-2E1F0A9B8C7D"
OPERATOR_TOKEN = "3f9a" * 16
OTHER_TASK_ID = "8E1D2C3B-4A5F-4E6D-9C8B-7A6F5E4D3C2B"
# A reply's variants beside its plain fixture: `<method>.<variant>`.
VARIANTS = (".refused", ".commandError", ".deferred")


def _method(name: str) -> str:
    """The method a reply fixture's name is of, its variant suffix dropped."""
    return next((name.removesuffix(v) for v in VARIANTS if name.endswith(v)), name)


class App:
    """The app's end of the daemon's socket: every line it is sent, in the order sent."""

    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
        self.writer = writer
        self.lines: list[dict[str, Any]] = []
        self._next_id = 0
        self._arrived = asyncio.Event()
        self._reading = asyncio.get_running_loop().create_task(self._read(reader))

    async def _read(self, reader: asyncio.StreamReader) -> None:
        while line := await reader.readline():
            self.lines.append(json.loads(line))
            self._arrived.set()

    async def first(self, after: int, matches: Callable[[dict[str, Any]], bool]) -> dict[str, Any]:
        """The first line sent after `after` (a `mark()`) that `matches`."""
        async def found() -> dict[str, Any]:
            while True:
                if line := next((m for m in self.lines[after:] if matches(m)), None):
                    return line
                self._arrived.clear()
                await self._arrived.wait()
        return await asyncio.wait_for(found(), 2)

    async def call(self, method: str, params: Any = None) -> dict[str, Any]:
        """The reply to one request, sent as the app sends it."""
        self._next_id += 1
        request_id = self._next_id
        await self.send(json.dumps({"id": request_id, "method": method, "params": params}))
        return await self.first(0, lambda m: "event" not in m and m.get("id") == request_id)

    async def send(self, line: str) -> None:
        self.writer.write(line.encode() + b"\n")
        await self.writer.drain()

    def mark(self) -> int:
        return len(self.lines)

    async def event(self, name: str, after: int = 0) -> dict[str, Any]:
        """The first `name` event sent after `after` (a `mark()`)."""
        return await self.first(after, lambda m: m.get("event") == name)

    async def close(self) -> None:
        self.writer.close()
        self._reading.cancel()
        await asyncio.gather(self._reading, return_exceptions=True)


async def emitted(make_service, monkeypatch, tmp_path) -> dict[str, str]:
    """Every fixture file's name and content, from one scripted run of a real daemon over a
    FakeIterm: the app attaches while iTerm2 refuses the cookie it was given, connects with the
    next, opens a task window with a PI tab, an extra worker tab and a terminal, closes the terminal, and loses iTerm2.
    Each frame is taken as the app receives it. Ids are FakeIterm's counters and the request ids
    the script sends; the clock is make_service's, stopped at 1000. The Claude worker's transcripts are under
    `tmp_path`, which no frame names."""
    monkeypatch.setattr("aitermd.operator_mcp.uuid.uuid4", lambda: UUID(int=1))
    monkeypatch.setattr("aitermd.helper_tabs.uuid4", lambda: UUID(int=2))
    monkeypatch.setattr("aitermd.worker_mcp.uuid4", lambda: UUID(int=3))
    # Only this script ticks: a poll between its steps would make what each event carries depend
    # on timing.
    monkeypatch.setattr(service, "POLL_SECONDS", 3600)
    # A tick waits up to a minute, not a second, for each read it runs off the event loop: a frame must not depend on
    # how soon a worker thread answers (the review's transcript, below).
    monkeypatch.setattr(service, "OFF_LOOP_CHECK_SECONDS", 60)
    monkeypatch.setattr(delivery, "SUBMIT_DELAY", 0)

    async def no_pause(_seconds: float) -> None:
        await asyncio.sleep(0)

    iterm = FakeIterm(connected=False)
    # A Claude worker takes deliveries using its real screen markers.
    svc = make_service(iterm=iterm, supervisor={"cookies_from_app": True, "apply_cookie": lambda cookie, key: None,
                                                "reconnect_sleep": no_pause},
                       delivery_policy=lambda: {"claude": ("auto", "2.1.301")})
    await svc.start()
    app = App(*await asyncio.open_unix_connection(svc.rpc.path))
    await app.send(json.dumps({"id": 0, "method": "connection.authenticate",
                               "params": {"credential": TEST_AUTHORITY.credential}}))
    authentication = await app.first(0, lambda message: message.get("id") == 0)
    events: dict[str, dict[str, Any]] = {}
    replies: dict[str, dict[str, Any]] = {"connection.authenticate": authentication}
    errors: dict[str, dict[str, Any]] = {}
    try:
        # Refused. The first cookie request went out before the app attached, so it learns of it
        # from its snapshot, as the app does; the refusal of that cookie brings the next request.
        bootstrap = await app.call("workspace.snapshot", {"claudeConfigDirectory": "/repo/claude-profile"})
        assert bootstrap["result"]["itermCookieRequest"] == 1
        mark = app.mark()
        replies["iterm.provideCookie"] = await app.call("iterm.provideCookie", {"requestId": 1, "error": REFUSAL})
        events[protocol.ITERM_AUTH_FAILED] = await app.event(protocol.ITERM_AUTH_FAILED, mark)
        events[protocol.ITERM_COOKIE_REQUESTED] = await app.event(protocol.ITERM_COOKIE_REQUESTED, mark)
        replies["workspace.snapshot.refused"] = await app.call("workspace.snapshot")
        errors[protocol.ITERM_UNAVAILABLE] = await app.call("window.activate", {"windowId": "w1"})

        # Connected.
        await iterm.reconnect()
        mark = app.mark()
        await app.call("iterm.provideCookie", {"requestId": 2, "cookie": "cookie", "key": "key"})
        events[protocol.ITERM_CONNECTED] = await app.event(protocol.ITERM_CONNECTED, mark)
        replies["iterm.status"] = await app.call("iterm.status")

        mark = app.mark()
        replies["window.createTask"] = await app.call("window.createTask", {
            "taskId": TASK_ID, "cwd": WORKTREE, "title": "feat-wire", "agentCommand": "pi", "frame": FRAME})
        task_window = replies["window.createTask"]["result"]["windowId"]
        await iterm.settle()
        events[protocol.SESSION_OPENED] = await app.event(protocol.SESSION_OPENED, mark)
        # An Operator's extra worker tab: its key comes back on its session in sessions.list and the snapshot.
        replies["tab.create"] = await app.call("tab.create", {"windowId": task_window, "cwd": WORKTREE, "tabKey": "review",
                                                              "background": True})
        replies["window.createTerminal"] = await app.call("window.createTerminal", {
            "projectId": PROJECT_ID, "cwd": "/repo", "title": "Logs", "frame": FRAME})
        terminal_window = replies["window.createTerminal"]["result"]["windowId"]
        await iterm.settle()

        # PI starts a turn in the task's first tab, reporting everything a session can carry.
        pi = iterm.windows[task_window]["sessions"][0]
        await iterm.user_runs(pi, "pi", job_pid=4242, title="pi")
        await svc.tick()
        mark = app.mark()
        await svc.hook_router.handle_hook("/hook/pi", {
            "hook_event_name": "agent_start", "session_id": "pi-wire", "cwd": WORKTREE + "/app",
            "context_percent": 42,
            "_aiterm_iterm_session_id": pi})
        events[protocol.SESSION_CHANGED] = await app.event(protocol.SESSION_CHANGED, mark)

        mark = app.mark()
        await svc.hook_router.handle_hook("/statusline", {"rate_limits": {
            "five_hour": {"used_percentage": 23.4, "resets_at": 1_790_000_000},
            "seven_day": {"used_percentage": 61, "resets_at": 1_790_400_000},
            "spend_limit": {"used_percentage": 5}}})
        events[protocol.USAGE_CHANGED] = await app.event(protocol.USAGE_CHANGED, mark)
        # Antigravity's status line on a subscription: its Gemini group's buckets, one of them not yet used.
        await svc.hook_router.handle_hook("/statusline/agy", {"quota": {
            "gemini-weekly": {"remaining_fraction": 0.88, "reset_time": "2026-09-21T10:00:00Z"},
            "gemini-5h": {"remaining_fraction": 1, "reset_time": "2026-09-16T15:00:00Z"}}})

        mark = app.mark()
        await iterm.user_activates_window(terminal_window)
        events[protocol.WINDOW_ACTIVATED] = await app.event(protocol.WINDOW_ACTIVATED, mark)

        replies["window.activate"] = await app.call("window.activate", {"windowId": task_window})
        # One worker tab among its task's brought forward: its tab selected, its window raised.
        replies["session.activate"] = await app.call("session.activate", {"sessionId": pi})
        replies["window.setFrame"] = await app.call("window.setFrame", {"windowId": task_window, "frame": FRAME})
        replies["sessions.setTitles"] = await app.call("sessions.setTitles", {"titles": [{"sessionId": pi, "title": "feat/wire"}]})
        replies["sessions.markSeen"] = await app.call("sessions.markSeen", {"taskId": TASK_ID})
        worker = replies["tab.create"]["result"]["sessionId"]
        await iterm.user_runs(worker, "claude", job_pid=4243)
        await svc.tick()
        iterm.screens[worker] = "❯ "
        svc.registry.set_cli_version(worker, "2.1.301")
        replies["session.setOwnership"] = await app.call("session.setOwnership", {"sessionId": worker, "ownership": 1})
        replies["session.deliver"] = await app.call("session.deliver", {
            "sessionId": worker, "text": "Run the tests.", "ownership": 1, "wake": False, "worktree": None})
        # The additive single-Operator context field: current input on this conversation alone.
        svc.status.apply_metadata(worker, context_tokens=39239)
        # Fixed request IDs keep unrelated frames stable.
        app._next_id += 3
        replies["delivery.policy"] = await app.call("delivery.policy")

        # The operator asks for run_status over /operator; the app answers the request it is sent.
        replies["operator.register"] = await app.call("operator.register", {
            "operatorId": OPERATOR_ID, "generation": 1, "token": OPERATOR_TOKEN})
        # Its chat lists the tools once its MCP server connects: the app may type its first wake now.
        mark = app.mark()
        await operator_post(svc.hooks.socket_path, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, token=OPERATOR_TOKEN)
        events[protocol.OPERATOR_CONNECTED] = await app.event(protocol.OPERATOR_CONNECTED, mark)
        mark = app.mark()
        calling = asyncio.ensure_future(operator_post(svc.hooks.socket_path, {
            "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "run_status", "arguments": {}}}, token=OPERATOR_TOKEN))
        events[protocol.OPERATOR_REQUEST] = await app.event(protocol.OPERATOR_REQUEST, mark)
        replies["operator.reply"] = await app.call("operator.reply", {
            "requestId": events[protocol.OPERATOR_REQUEST]["payload"]["requestId"], "result": {"revision": 3}, "error": None})
        assert (await calling)[1]["result"]["structuredContent"] == {"revision": 3}
        replies["operator.revoke"] = await app.call("operator.revoke", {"operatorId": OPERATOR_ID, "generation": 1})
        replies["interface.setMatchItermBackground"] = await app.call("interface.setMatchItermBackground", {"matchItermBackground": True})
        # The Claude worker's turn ended on its usage limit, whose reset its transcript gave (the tick reads it there):
        # its session says so until it works again.
        await svc.hook_router.handle_hook("/hook/claude", {"session_id": "claude-wire", "cwd": WORKTREE,
                                                           "hook_event_name": "StopFailure", "error": "rate_limit"})
        svc.registry.set_stopped_on(worker, StoppedOn("rate_limit", 1_790_018_000))
        replies["sessions.list"] = await app.call("sessions.list")
        replies["usage.get"] = await app.call("usage.get")
        # The Claude worker, the one Claude in its worktree, ends its turn while a review it started in the background and
        # the gate run: the snapshot lists both on its session, the review by its description.
        review = tmp_path / "claude-wire" / "subagents" / "agent-review-1.jsonl"
        review.parent.mkdir(parents=True, exist_ok=True)
        review.write_text(json.dumps({"type": "user", "message": {"role": "user", "content": "Review the fix"}}) + "\n")
        claude = {"session_id": "claude-wire", "cwd": WORKTREE, "transcript_path": str(tmp_path / "claude-wire.jsonl")}
        await svc.hook_router.handle_hook("/hook/claude", {**claude, "hook_event_name": "SubagentStart", "agent_id": "review-1"})
        await svc.hook_router.handle_hook("/hook/claude", {**claude, "hook_event_name": "Stop", "background_tasks": [
            {"id": "review-1", "type": "subagent", "status": "running", "description": "Review the fix"},
            {"id": "b1", "type": "shell", "status": "running", "description": "the gate", "command": "scripts/test.sh"}]})
        await svc.tick()
        # Exercise the additive display-only wire field on an existing item, without changing
        # its raw text, position or turn obligation. Native-reader integration is tested separately.
        stopped = svc.registry.get(worker).stop_work
        svc.registry.set_stop_work(worker, (replace(stopped[0], display_label="Review checkout changes"), *stopped[1:]))
        replies["workspace.snapshot"] = await app.call("workspace.snapshot")

        mark = app.mark()
        # The original stream fixture predates row-terminal tags. Set the current ownership
        # constraint immediately before the close without rewriting any existing stream golden.
        for sid in iterm.windows[terminal_window]["sessions"]:
            await iterm.set_session_tags(sid, {"aiterm_terminal": "wire-terminal"})
        replies["window.close"] = await app.call("window.close", {
            "windowId": terminal_window, "owner": {"projectId": PROJECT_ID, "terminalId": "wire-terminal"}})
        events[protocol.SESSION_CLOSED] = await app.event(protocol.SESSION_CLOSED, mark)
        events[protocol.WINDOW_CLOSED] = await app.event(protocol.WINDOW_CLOSED, mark)

        errors[protocol.NOT_FOUND] = await app.call("window.activate", {"windowId": "w999"})
        errors[protocol.BAD_PARAMS] = await app.call("window.activate", {})
        errors[protocol.UNKNOWN_METHOD] = await app.call("window.minimize", {"windowId": task_window})

        async def broken(window_id: str, frame: Any) -> None:
            raise RuntimeError("iTerm2 sent a reply the daemon could not read")

        iterm.set_frame = broken  # type: ignore[method-assign]
        errors[protocol.INTERNAL] = await app.call("window.setFrame", {"windowId": task_window, "frame": FRAME})
        # A wake line PI cannot be sent: no prompt of its can be read off its screen. The refusal names why.
        replies["session.deliver.refused"] = await app.call("session.deliver", {
            "sessionId": pi,
            "text": "[AiTerm] worker_ended 11111111-1111-1111-1111-111111111111; call run_status",
            "ownership": 1, "wake": True, "worktree": None})
        # An Operator's worker window whose agent command iTerm2 would not take: the window, and why.
        iterm.send_error = ItermUnavailable("iTerm2 did not answer within 10s")
        replies["window.createTask.commandError"] = await app.call("window.createTask", {
            "taskId": OTHER_TASK_ID, "cwd": WORKTREE, "title": "feat-wire-2", "agentCommand": "pi", "frame": FRAME,
            "background": True})
        iterm.send_error = None
        mark = app.mark()
        await app.send("[]")
        errors[protocol.PROTOCOL] = await app.first(mark, lambda m: "error" in m and m.get("id") is None)

        # Additive signal-stage handover: the same checked delivery envelope, no sibling closes.
        replies["session.closeIdle"] = await app.call("session.closeIdle", {
            "sessionId": worker, "ownership": 1, "conversation": "c-wire", "owner": {"taskId": TASK_ID}})
        # Additive: what the worker's input holds, read without typing, before a project signal's Archive closes it.
        replies["session.inputState"] = await app.call("session.inputState", {"sessionId": worker})

        mark = app.mark()
        await app.send(json.dumps({"id": -1, "method": "window.close", "params": {
            "windowId": task_window, "owner": {"taskId": OTHER_TASK_ID}}}))
        errors[protocol.NOT_OWNED] = await app.first(mark, lambda message: message.get("id") == -1)
        from aitermd.__main__ import ctl_request
        errors[protocol.UNAUTHORIZED] = await ctl_request(svc.rpc.path, "window.close", {})
        # A task's own process opens a review tab in its task. The app names the task's worktree; this
        # test process, the peer the kernel reports, runs under the task's first tab.
        replies["tasks.setWorktrees"] = await app.call("tasks.setWorktrees", {"worktrees": {TASK_ID: WORKTREE}})
        main_tab = iterm.windows[task_window]["sessions"][0]
        svc.helpers.processes = lambda: [Process(os.getpid(), iterm.sessions[main_tab].job_pid or 0, 0, "python")]
        replies["helper.openTab"] = await app.call("helper.openTab", {"command": "codex review"})
        replies["helper.tabExists"] = await app.call(
            "helper.tabExists", {"sessionId": replies["helper.openTab"]["result"]["sessionId"]})
        # Additive: an unattended window.close(requireIdle=True) defers when a tab still holds its turn.
        replies["window.close.deferred"] = await app.call("window.close", {
            "windowId": task_window, "owner": {"taskId": TASK_ID}, "requireIdle": True})
        # A task's own process reporting a headless reviewer's usage: last, so no earlier reply's id moves.
        replies["helper.reportUsage"] = await app.call("helper.reportUsage", {"vendor": "claude", "reading": {
            "type": "rate_limit_event", "rate_limit_info": {"unifiedWindows": {
                "five_hour": {"utilization": 0.19, "resetsAt": 1796666400}}}}})
        # A task tab reporting a structured question over the parent-PID /worker MCP route.
        svc.workers.processes = lambda: [Process(os.getpid(), iterm.sessions[main_tab].job_pid or 0, 0, "python")]
        mark = app.mark()
        worker_status, worker_reply = await http_request(
            svc.hooks.socket_path,
            "/worker",
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {
                    "name": "worker_report",
                    "arguments": {
                        "kind": "question",
                        "text": "Should the export include archived items?",
                        "choices": ["All items", "Active only"],
                    },
                },
            },
        )
        assert worker_status == 200 and worker_reply["result"]["structuredContent"] == {"ok": True, "recorded": True}
        events[protocol.WORKER_REPORT] = await app.event(protocol.WORKER_REPORT, mark)
        mark = app.mark()
        await iterm.disconnect()
        events[protocol.ITERM_DISCONNECTED] = await app.event(protocol.ITERM_DISCONNECTED, mark)
        methods = svc.rpc.methods
    finally:
        await app.close()

    assert sorted(events) == sorted(protocol.EVENTS), "every event has a fixture"
    assert sorted(errors) == sorted(protocol.ERROR_CODES), "every error code has a fixture"
    assert {_method(name) for name in replies} == set(methods), "every method has a fixture"

    files = {f"event.{name}.json": frame for name, frame in events.items()}
    files |= {f"reply.{name}.json": frame for name, frame in replies.items()}
    files |= {f"error.{code}.json": frame for code, frame in errors.items()}
    files["manifest.json"] = {
        "protocolVersion": protocol.VERSION, "maxFrameBytes": protocol.MAX_FRAME_BYTES,
        "events": sorted(protocol.EVENTS), "errorCodes": sorted(protocol.ERROR_CODES),
        # The app's methods, which its `DaemonMethod` must be exactly, apart from those a task's own process
        # calls without management (rpc_auth.HELPERS), which the app never sends.
        "methods": [method for method in methods if method not in HELPERS], "externalMethods": sorted(HELPERS),
        # The raw values a session's `agent` and `state` can take: the app reads one it does not
        # know as a shell or as idle, so a new one would otherwise go unnoticed.
        "sessionAgents": sorted(get_args(AgentKind)), "sessionStates": sorted(get_args(State)),
        # The codes a refused delivery can name: the app reads one it does not know as unknown.
        "deliveryCodes": sorted(get_args(delivery.RefusalCode)),
        # The events a wake line may name: the app's `OperatorWakeEvent` must be exactly these.
        "wakeEvents": sorted(delivery.WAKE_EVENTS),
        # Which files show each name: a reply can have more than one, a snapshot both refused and connected.
        "fixtures": {
            "events": {name: f"event.{name}.json" for name in sorted(events)},
            "replies": {method: sorted(f"reply.{name}.json" for name in replies if _method(name) == method)
                        for method in methods},
            "errors": {code: f"error.{code}.json" for code in sorted(errors)},
        },
    }
    return {name: json.dumps(content, indent=2, sort_keys=True, ensure_ascii=False) + "\n" for name, content in sorted(files.items())}


async def test_the_checked_in_wire_fixtures_are_what_the_daemon_sends(make_service, monkeypatch, tmp_path):
    fixtures = await emitted(make_service, monkeypatch, tmp_path)
    if os.environ.get(UPDATE):
        WIRE.mkdir(exist_ok=True)
        for stale in WIRE.glob("*.json"):
            if stale.name not in fixtures:
                stale.unlink()
        for name, content in fixtures.items():
            (WIRE / name).write_text(content, encoding="utf-8")
        return
    on_disk = {path.name: path.read_text(encoding="utf-8") for path in WIRE.glob("*.json")}
    missing = sorted(set(fixtures) - set(on_disk))
    extra = sorted(set(on_disk) - set(fixtures))
    changed = sorted(name for name in set(fixtures) & set(on_disk) if fixtures[name] != on_disk[name])
    assert not (missing or extra or changed), (
        f"tests/wire/ is not what the daemon sends (missing {missing}, no longer sent {extra}, changed {changed}). "
        f"If the change is meant, run `{UPDATE}=1 .venv/bin/pytest tests/test_wire_contract.py` from daemon/, "
        "then the app's WireContractTests, and commit the fixtures with the change.")


async def test_the_fixtures_come_out_the_same_on_every_run(make_service, monkeypatch, tmp_path):
    """Nothing in them depends on timing or the machine, or the check above would fail at random."""
    assert await emitted(make_service, monkeypatch, tmp_path) == await emitted(make_service, monkeypatch, tmp_path)

