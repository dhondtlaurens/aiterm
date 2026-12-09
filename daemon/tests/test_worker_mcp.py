"""Parent-PID-authenticated `/worker` MCP reporting: authorization, schema, identity, and stdio bridge."""
from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import sys

import pytest

from aitermd import hooks_server, protocol
from aitermd.models import PROJECT_TAG, TAB_TAG, TASK_TAG, TERMINAL_TAG, Frame
from aitermd.process_agents import Process
from aitermd.rpc_auth import Caller
from aitermd.worker_mcp import MAX_CHOICES, MAX_TEXT_BYTES
from tests.conftest import app_connection, http_request

FRAME = Frame(0, 0, 10, 10)
ME = os.geteuid()
TASK_ID = "2F9C4B7E-5A1D-4C3B-9E8F-0A1B2C3D4E5F"


def chain(*links: tuple[int, int]):
    return lambda: [Process(pid, parent, pid, "python3") for pid, parent in links]


async def worker_post(socket_path: Path, body: dict, *, token: str | None = None) -> tuple[int, dict]:
    status, parsed = await http_request(socket_path, "/worker", body, token=token)
    return status, parsed if isinstance(parsed, dict) else {}


async def read_event(reader: asyncio.StreamReader, name: str) -> dict:
    while True:
        line = await asyncio.wait_for(reader.readline(), 2)
        assert line, "app socket closed before event arrived"
        msg = json.loads(line)
        if msg.get("event") == name:
            return msg


async def test_worker_mcp_accepts_main_tab_and_broadcasts_worker_report(make_service):
    svc = make_service()
    await svc.start()
    try:
        window, main = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        await svc.iterm.user_runs(main, "claude", job_pid=5100)
        await svc.tick()
        svc.registry.set_conversation(main, "conv-main")
        svc.workers.processes = chain((os.getpid(), 5200), (5200, 5100), (5100, 1))
        reader, writer = await app_connection(svc.rpc.path)
        try:
            status, listed = await worker_post(
                svc.hooks.socket_path, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
            )
            assert status == 200
            tools = listed["result"]["tools"]
            assert [tool["name"] for tool in tools] == ["worker_report"]
            assert tools[0]["inputSchema"]["additionalProperties"] is False

            status, reply = await worker_post(
                svc.hooks.socket_path,
                {
                    "jsonrpc": "2.0",
                    "id": 2,
                    "method": "tools/call",
                    "params": {
                        "name": "worker_report",
                        "arguments": {
                            "kind": "question",
                            "text": "  Which API version should we target?  ",
                            "choices": ["v1", " v2 "],
                        },
                    },
                },
            )
            assert status == 200
            assert reply["result"]["structuredContent"] == {"ok": True, "recorded": True}
            assert reply["result"]["isError"] is False

            event = await read_event(reader, protocol.WORKER_REPORT)
            payload = event["payload"]
            assert payload["reportId"].startswith("wr-")
            assert payload["sessionId"] == main
            assert payload["taskId"] == TASK_ID
            assert payload["tabKey"] is None
            assert payload["conversationId"] == "conv-main"
            assert payload["kind"] == "question"
            assert payload["text"] == "Which API version should we target?"
            assert payload["choices"] == ["v1", "v2"]
            assert len(payload["fingerprint"]) == 64
        finally:
            writer.close()
            await writer.wait_closed()
    finally:
        await svc.stop()


async def test_worker_mcp_accepts_extra_worker_tab_and_summary(make_service):
    svc = make_service()
    await svc.start()
    try:
        window, _ = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        extra = await svc.iterm.create_tab(window, {TASK_TAG: TASK_ID, TAB_TAG: "worker:review"})
        await svc.iterm.user_runs(extra, "codex", job_pid=5300)
        await svc.tick()
        svc.workers.processes = chain((os.getpid(), 5300), (5300, 1))
        reader, writer = await app_connection(svc.rpc.path)
        try:
            status, reply = await worker_post(
                svc.hooks.socket_path,
                {
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "tools/call",
                    "params": {
                        "name": "worker_report",
                        "arguments": {"kind": "summary", "text": "Implemented the fix and verified tests."},
                    },
                },
            )
            assert status == 200
            assert reply["result"]["structuredContent"] == {"ok": True, "recorded": True}
            event = await read_event(reader, protocol.WORKER_REPORT)
            assert event["payload"]["sessionId"] == extra
            assert event["payload"]["tabKey"] == "worker:review"
            assert event["payload"]["kind"] == "summary"
            assert event["payload"]["choices"] is None
        finally:
            writer.close()
            await writer.wait_closed()
    finally:
        await svc.stop()


async def test_worker_mcp_assigns_distinct_identity_to_repeated_identical_questions(make_service):
    svc = make_service()
    await svc.start()
    try:
        _, main = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        await svc.iterm.user_runs(main, "claude", job_pid=5400)
        await svc.tick()
        svc.workers.processes = chain((os.getpid(), 5400), (5400, 1))
        reader, writer = await app_connection(svc.rpc.path)
        try:
            call = {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": "worker_report", "arguments": {"kind": "question", "text": "Proceed with migration?"}},
            }
            assert (await worker_post(svc.hooks.socket_path, call))[0] == 200
            first = (await read_event(reader, protocol.WORKER_REPORT))["payload"]
            assert (await worker_post(svc.hooks.socket_path, {**call, "id": 2}))[0] == 200
            second = (await read_event(reader, protocol.WORKER_REPORT))["payload"]
            assert first["reportId"] != second["reportId"]
            assert first["fingerprint"] != second["fingerprint"]
        finally:
            writer.close()
            await writer.wait_closed()
    finally:
        await svc.stop()


async def test_worker_mcp_refuses_helper_tabs_terminals_foreign_processes_credentials_and_peer_errors(
    make_service, monkeypatch
):
    svc = make_service()
    await svc.start()
    try:
        window, main = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        helper = await svc.iterm.create_tab(window, {TASK_TAG: TASK_ID, TAB_TAG: "psg-review-abc"})
        _, term = await svc.iterm.create_window(
            "/repo", "Logs", {PROJECT_TAG: "proj-1", TERMINAL_TAG: "term-1"}, FRAME
        )
        await svc.iterm.user_runs(main, "claude", job_pid=6100)
        await svc.iterm.user_runs(helper, "codex", job_pid=6200)
        await svc.iterm.user_runs(term, "zsh", job_pid=6300)
        await svc.tick()

        body = {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {"name": "worker_report", "arguments": {"kind": "summary", "text": "Nope"}},
        }

        # Helper tab is refused even though it shares the task window.
        svc.workers.processes = chain((os.getpid(), 6200), (6200, 1))
        status, _ = await worker_post(svc.hooks.socket_path, body)
        assert status == 403

        # Terminal / project tab is refused.
        svc.workers.processes = chain((os.getpid(), 6300), (6300, 1))
        status, _ = await worker_post(svc.hooks.socket_path, body)
        assert status == 403

        # Unrelated process outside any AiTerm tab is refused.
        svc.workers.processes = chain((os.getpid(), 9999), (9999, 1))
        status, _ = await worker_post(svc.hooks.socket_path, body)
        assert status == 403

        # Valid tab, but sending an Authorization header is refused.
        svc.workers.processes = chain((os.getpid(), 6100), (6100, 1))
        status, _ = await worker_post(svc.hooks.socket_path, body, token="ab" * 32)
        assert status == 403

        # Foreign UID is refused directly on the route.
        status, _ = await svc.workers.serve("POST", {}, json.dumps(body).encode(), caller=Caller(os.getpid(), ME + 1))
        assert status == 403

        # Failed kernel peer identity fails closed with 403.
        def broken_peer(_sock):
            raise OSError("no peer cred")

        monkeypatch.setattr(hooks_server, "peer_identity", broken_peer)
        status, _ = await worker_post(svc.hooks.socket_path, body)
        assert status == 403
    finally:
        await svc.stop()


@pytest.mark.parametrize(
    "params",
    [
        {"name": "unknown_tool", "arguments": {}},
        {"name": "worker_report", "arguments": {"kind": "summary", "text": "ok", "taskId": TASK_ID}},
        {"name": "worker_report", "arguments": {"kind": "other", "text": "ok"}},
        {"name": "worker_report", "arguments": {"kind": "summary", "text": "   "}},
        {"name": "worker_report", "arguments": {"kind": "summary", "text": "x" * (MAX_TEXT_BYTES + 1)}},
        {"name": "worker_report", "arguments": {"kind": "summary", "text": "ok", "choices": ["a"]}},
        {"name": "worker_report", "arguments": {"kind": "question", "text": "ok", "choices": [""]}},
        {"name": "worker_report", "arguments": {"kind": "question", "text": "ok", "choices": [f"c{i}" for i in range(MAX_CHOICES + 1)]}},
    ],
)
async def test_worker_mcp_rejects_invalid_arguments(make_service, params):
    svc = make_service()
    await svc.start()
    try:
        _, main = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        await svc.iterm.user_runs(main, "claude", job_pid=6400)
        await svc.tick()
        svc.workers.processes = chain((os.getpid(), 6400), (6400, 1))
        status, reply = await worker_post(
            svc.hooks.socket_path, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params}
        )
        assert status == 200
        assert reply["error"]["code"] == -32602
    finally:
        await svc.stop()


async def test_worker_mcp_returns_tool_error_when_app_not_attached(make_service):
    svc = make_service()
    await svc.start()
    try:
        _, main = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        await svc.iterm.user_runs(main, "claude", job_pid=6500)
        await svc.tick()
        svc.workers.processes = chain((os.getpid(), 6500), (6500, 1))
        status, reply = await worker_post(
            svc.hooks.socket_path,
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": "worker_report", "arguments": {"kind": "summary", "text": "Ready."}},
            },
        )
        assert status == 200
        assert reply["result"]["isError"] is True
    finally:
        await svc.stop()


async def test_worker_mcp_end_to_end_via_hook_client_stdio_bridge(make_service):
    svc = make_service()
    await svc.start()
    decoy_bytes: list[bytes] = []

    async def decoy(reader, writer):
        decoy_bytes.append(await reader.read())
        writer.close()

    blocker = await asyncio.start_server(decoy, "127.0.0.1", 0)
    try:
        _, main = await svc.iterm.create_window("/repo/wt", "task", {TASK_TAG: TASK_ID}, FRAME)
        await svc.iterm.user_runs(main, "codex", job_pid=6600)
        await svc.tick()
        reader, writer = await app_connection(svc.rpc.path)
        script = str(Path(__file__).parents[1] / "aitermd/hook_client.py")
        env = {**os.environ, "HTTP_PROXY": f"http://127.0.0.1:{blocker.sockets[0].getsockname()[1]}"}
        bridge = await asyncio.create_subprocess_exec(
            sys.executable,
            "-I",
            script,
            "mcp",
            "--socket",
            str(svc.hooks.socket_path),
            "--route",
            "/worker",
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env=env,
        )
        assert bridge.stdin and bridge.stdout
        try:
            # Place the real bridge subprocess under the tab's CLI job PID.
            svc.workers.processes = chain((bridge.pid, 6600), (6600, 1))

            async def call(req_id: int, method: str, params: dict | None = None) -> dict:
                bridge.stdin.write(
                    json.dumps({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params or {}}).encode() + b"\n"
                )
                await bridge.stdin.drain()
                return json.loads(await asyncio.wait_for(bridge.stdout.readline(), 5))

            init = await call(1, "initialize")
            assert init["result"]["serverInfo"]["name"] == "aiterm-worker"
            listed = await call(2, "tools/list")
            assert [tool["name"] for tool in listed["result"]["tools"]] == ["worker_report"]
            called = await call(
                3,
                "tools/call",
                {"name": "worker_report", "arguments": {"kind": "question", "text": "Use Redis or in-memory cache?"}},
            )
            assert called["result"]["structuredContent"] == {"ok": True, "recorded": True}
            event = await read_event(reader, protocol.WORKER_REPORT)
            assert event["payload"]["sessionId"] == main
            assert event["payload"]["text"] == "Use Redis or in-memory cache?"
            assert decoy_bytes == []
        finally:
            bridge.stdin.close()
            await asyncio.wait_for(bridge.wait(), 5)
            writer.close()
            await writer.wait_closed()
    finally:
        await svc.stop()
        blocker.close()
        await blocker.wait_closed()
