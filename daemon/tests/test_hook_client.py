"""Synthetic receivers only: no installed helper, personal hooks or credentials."""
import asyncio
import json
import os
from pathlib import Path
import socket
import stat
import sys
import tomllib

import pytest

from aitermd.hooks_server import HookServer


@pytest.fixture
def endpoint(sock_dir):
    return Path(sock_dir) / "private" / "hooks.sock"


async def test_private_receiver_permissions_and_stale_recovery(endpoint):
    server = HookServer(socket_path=endpoint)
    await server.start()
    try:
        assert stat.S_IMODE(endpoint.parent.stat().st_mode) == 0o700
        assert stat.S_IMODE(endpoint.stat().st_mode) == 0o600
        other = HookServer(socket_path=endpoint)
        with pytest.raises(OSError):
            await other.start()
        assert endpoint.exists()
        await other.stop()
        assert endpoint.exists()
    finally:
        await server.stop()
    assert not endpoint.exists()
    stale = socket.socket(socket.AF_UNIX)
    stale.bind(str(endpoint))
    stale.close()
    endpoint.chmod(0o600)
    await server.start()
    await server.stop()
    assert not endpoint.exists()


async def test_partial_listener_startup_rolls_back_its_socket(endpoint, monkeypatch):
    async def fail(*args, **kwargs):
        raise OSError("synthetic startup failure")

    monkeypatch.setattr(asyncio, "start_unix_server", fail)
    server = HookServer(socket_path=endpoint)
    with pytest.raises(OSError):
        await server.start()
    assert not endpoint.exists()
    await server.stop()


@pytest.mark.parametrize("kind", ["file", "link", "public-directory"])
async def test_refuses_unsafe_endpoint_without_removing_it(endpoint, kind):
    endpoint.parent.mkdir(mode=0o700)
    if kind == "file":
        endpoint.write_text("keep me")
    elif kind == "link":
        endpoint.symlink_to(endpoint.parent / "elsewhere")
    else:
        endpoint.parent.chmod(0o755)
    server = HookServer(socket_path=endpoint)
    with pytest.raises(OSError):
        await server.start()
    await server.stop()
    if kind == "file":
        assert endpoint.read_text() == "keep me"
    if kind == "link":
        assert endpoint.is_symlink()


async def test_bridge_survives_restart_deleted_cwd_and_tcp_decoy(endpoint):
    from tools.compat_capture import driver_template
    template = (Path(__file__).parents[2] / "compat/drivers/codex-hooks.toml").read_text()
    config = tomllib.loads(driver_template(template, str(endpoint)))["mcp_servers"]["aiterm_hooks"]
    received = []
    decoy_bytes = []

    async def decoy(reader, writer):
        decoy_bytes.append(await reader.read())
        writer.close()

    blocker = await asyncio.start_server(decoy, "127.0.0.1", 0)
    server = HookServer(socket_path=endpoint, on_post=lambda path, body: collect(received, path, body))
    await server.start()
    cwd = endpoint.parent / "cwd"
    cwd.mkdir()
    bridge = await asyncio.create_subprocess_exec(
        config["command"], *config["args"], cwd=cwd,
        # Model the stdio allow-list, rather than accidentally inheriting the placement metadata.
        env={key: {"ITERM_SESSION_ID": "w0t0p0:synthetic"}[key] for key in config["env_vars"]},
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        cwd.rmdir()
        assert bridge.stdin and bridge.stdout

        async def call(i, method, params=None):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params or {}}).encode() + b"\n")
            await bridge.stdin.drain()
            return json.loads(await asyncio.wait_for(bridge.stdout.readline(), 5))

        assert (await call(1, "initialize"))["id"] == 1
        await server.stop()
        assert "error" in await call(2, "ping")
        await server.start()
        assert (await call(3, "tools/list"))["result"]["tools"][0]["name"] == "post_codex_hook"
        assert "result" in await call(4, "tools/call", {"name": "post_codex_hook", "arguments": {
            "hook_event_name": "Stop", "last_assistant_message": "synthetic private prompt"}})
        for _ in range(100):
            if received:
                break
            await asyncio.sleep(0.005)
        assert received == [("/hook/codex", {"hook_event_name": "Stop", "last_assistant_message": "synthetic private prompt",
                                             "_aiterm_iterm_session_id": "w0t0p0:synthetic"})]
        assert decoy_bytes == []
    finally:
        if bridge.stdin:
            bridge.stdin.close()
        await asyncio.wait_for(bridge.wait(), 5)
        await server.stop()
        blocker.close()
        await blocker.wait_closed()


async def collect(received, path, body):
    received.append((path, body))


async def test_operator_clients_keep_their_generation_and_never_send_to_tcp(endpoint):
    from aitermd.operator_session import OperatorSessionTokens
    from aitermd.operator_mcp import OperatorRoute
    from tests.test_operator_mcp import App, ID, TOKEN, OTHER
    tokens = OperatorSessionTokens()
    tokens.register(ID, 1, TOKEN)
    app = App(attached=False)
    route = OperatorRoute(app.broadcast, app.client_count, tokens)
    received = []

    class Recorder:
        async def serve(self, method, headers, body):
            received.append((headers.get("authorization"), json.loads(body)))
            return await route.serve(method, headers, body)

        async def gate(self, method, headers, body):
            received.append((headers.get("authorization"), json.loads(body)))
            return await route.gate(method, headers, body)

    server = HookServer(socket_path=endpoint)
    server.operator_route = Recorder()
    await server.start()
    private = endpoint.parent.parent / "generation-1"
    private.mkdir(mode=0o700)
    credential = private / "token"
    credential.write_text(TOKEN)
    credential.chmod(0o600)
    script = str(Path(__file__).parents[1] / "aitermd/hook_client.py")
    decoy_data = []

    async def decoy(reader, writer):
        decoy_data.append(await reader.read())
        writer.close()

    decoy_server = await asyncio.start_server(decoy, "127.0.0.1", 0)
    env = {**os.environ, "HTTP_PROXY": f"http://127.0.0.1:{decoy_server.sockets[0].getsockname()[1]}"}
    words = [sys.executable, "-I", script, "mcp", "--socket", str(endpoint), "--route", "/operator",
             "--token-file", str(credential)]
    bridge = await asyncio.create_subprocess_exec(*words, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                                                 stderr=asyncio.subprocess.PIPE, env=env)
    assert bridge.stdin and bridge.stdout

    async def call(i):
        bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": "ping",
                                       "params": {"prompt": "synthetic private prompt"}}).encode() + b"\n")
        await bridge.stdin.drain()
        return json.loads(await asyncio.wait_for(bridge.stdout.readline(), 5))

    async def gate():
        child = await asyncio.create_subprocess_exec(*[sys.executable, "-I", script, "gate", "--socket", str(endpoint),
                                                      "--route", "/operator/gate", "--token-file", str(credential)],
                                                     stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                                                     stderr=asyncio.subprocess.PIPE, env=env)
        out, err = await asyncio.wait_for(child.communicate(b'{"tool_input":{"command":"echo synthetic-private"},"cwd":"/tmp"}'), 5)
        assert child.returncode == 0 and err == b""
        return json.loads(out)["hookSpecificOutput"]["permissionDecision"]

    try:
        assert (await call(1))["result"] == {}
        assert await gate() == "deny"  # H05 denies when no app is attached
        await server.stop()
        assert "error" in await call(2)
        assert await gate() == "deny"  # outage cannot bypass H05 through the new adapter
        await server.start()
        assert (await call(3))["result"] == {}
        tokens.register(ID, 2, OTHER)
        # A successor's current token does not change this generation's captured file reference.
        current = endpoint.parent.parent / "token"
        current.write_text(OTHER)
        assert "error" in await call(4)
        assert await gate() == "deny"
        credential.unlink()
        before = len(received)
        assert await gate() == "deny"
        assert len(received) == before
        assert all(header == f"Bearer {TOKEN}" for header, _ in received)
        assert received[0][1]["params"]["prompt"] == "synthetic private prompt"
        assert decoy_data == []
    finally:
        bridge.stdin.close()
        await asyncio.wait_for(bridge.wait(), 5)
        await server.stop()
        decoy_server.close()
        await decoy_server.wait_closed()


async def test_shutdown_cannot_unlink_a_replacement_receiver(endpoint):
    first, replacement = HookServer(socket_path=endpoint), HookServer(socket_path=endpoint)
    await first.start()
    endpoint.unlink()
    await replacement.start()
    try:
        await first.stop()
        assert endpoint.is_socket()
        reader, writer = await asyncio.open_unix_connection(str(endpoint))
        writer.close()
        await writer.wait_closed()
    finally:
        await first.stop()
        await replacement.stop()


def test_a_socket_owned_by_another_user_is_refused_before_connect(endpoint, monkeypatch):
    from aitermd.hook_client import check_endpoint
    endpoint.parent.mkdir(mode=0o700)
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(str(endpoint))
    endpoint.chmod(0o600)
    try:
        monkeypatch.setattr(os, "getuid", lambda: endpoint.stat().st_uid + 1)
        with pytest.raises(PermissionError):
            check_endpoint(endpoint)
    finally:
        listener.close()


async def test_a_waiting_tool_does_not_block_an_independent_mcp_request(endpoint):
    arrived, release = asyncio.Event(), asyncio.Event()

    class WaitingRoute:
        async def serve(self, method, headers, body):
            request = json.loads(body)
            if request["id"] == 1:
                arrived.set()
                await release.wait()
            return 200, json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {}})

        async def gate(self, method, headers, body):
            return 200, "{}"

    server = HookServer(socket_path=endpoint)
    server.operator_route = WaitingRoute()
    await server.start()
    credential = endpoint.parent / "token"
    credential.write_text("ab" * 32)
    credential.chmod(0o600)
    bridge = await asyncio.create_subprocess_exec(
        sys.executable, "-I", str(Path(__file__).parents[1] / "aitermd/hook_client.py"), "mcp", "--socket", str(endpoint),
        "--route", "/operator", "--token-file", str(credential), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    assert bridge.stdin and bridge.stdout
    try:
        bridge.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"ping"}\n')
        await bridge.stdin.drain()
        await asyncio.wait_for(arrived.wait(), 2)
        bridge.stdin.write(b'{"jsonrpc":"2.0","id":2,"method":"ping"}\n')
        await bridge.stdin.drain()
        assert json.loads(await asyncio.wait_for(bridge.stdout.readline(), 2))["id"] == 2
        release.set()
        assert json.loads(await asyncio.wait_for(bridge.stdout.readline(), 2))["id"] == 1
    finally:
        release.set()
        bridge.stdin.close()
        await asyncio.wait_for(bridge.wait(), 5)
        await server.stop()


async def test_stdio_eof_cancels_pending_http_work(endpoint):
    arrived = asyncio.Event()

    class WaitingRoute:
        async def serve(self, method, headers, body):
            arrived.set()
            await asyncio.Event().wait()
            return 200, "{}"

        async def gate(self, method, headers, body):
            return 200, "{}"

    server = HookServer(socket_path=endpoint)
    server.operator_route = WaitingRoute()
    await server.start()
    credential = endpoint.parent / "token"
    credential.write_text("ab" * 32)
    credential.chmod(0o600)
    child = await asyncio.create_subprocess_exec(
        sys.executable, "-I", str(Path(__file__).parents[1] / "aitermd/hook_client.py"), "mcp", "--socket", str(endpoint),
        "--route", "/operator", "--token-file", str(credential), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        assert child.stdin
        child.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"ping"}\n')
        await child.stdin.drain()
        await asyncio.wait_for(arrived.wait(), 2)
        child.stdin.close()
        await asyncio.wait_for(child.wait(), 5)
        assert child.returncode == 0
    finally:
        if child.returncode is None:
            child.terminate()
            await child.wait()
        await server.stop()


def test_operator_bridge_outwaits_a_second_opinion_without_retrying_on_timeout(endpoint, monkeypatch):
    import threading
    from unittest.mock import Mock

    from aitermd import delivery, hook_client

    # Keep stdin open until the bridge reports the failure. EOF cancels outstanding requests.
    reported = threading.Event()
    request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "ask_oracle"}}
    def lines():
        yield json.dumps(request).encode() + b"\n"
        assert reported.wait(2)
        yield b""

    stdin = Mock()
    stdin.buffer.readline.side_effect = lines()
    monkeypatch.setattr(sys, "stdin", stdin)
    monkeypatch.setattr(hook_client, "read_token", lambda _: "ab" * 32)
    monkeypatch.setattr(hook_client, "_write", lambda _: reported.set())
    post = Mock(side_effect=TimeoutError)
    monkeypatch.setattr(hook_client, "post", post)
    assert hook_client.main(["mcp", "--socket", str(endpoint), "--route", "/operator"]) == 0
    post.assert_called_once()
    assert delivery.ASK_ORACLE_TIMEOUT < post.call_args.kwargs["timeout"] == 230


async def test_an_uncertain_tool_call_is_not_replayed_after_restart(endpoint):
    arrived = asyncio.Event()
    ids = []

    class InterruptedRoute:
        async def serve(self, method, headers, body):
            request = json.loads(body)
            ids.append(request["id"])
            if request["id"] == 1:
                arrived.set()
                await asyncio.Event().wait()
            return 200, json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {}})

        async def gate(self, method, headers, body):
            return 200, "{}"

    server = HookServer(socket_path=endpoint)
    server.operator_route = InterruptedRoute()
    await server.start()
    credential = endpoint.parent / "token"
    credential.write_text("ab" * 32)
    credential.chmod(0o600)
    child = await asyncio.create_subprocess_exec(
        sys.executable, "-I", str(Path(__file__).parents[1] / "aitermd/hook_client.py"), "mcp", "--socket", str(endpoint),
        "--route", "/operator", "--token-file", str(credential), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        assert child.stdin and child.stdout
        child.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"tools/call"}\n')
        await child.stdin.drain()
        await asyncio.wait_for(arrived.wait(), 2)
        await server.stop()  # It accepted the call; its result is now uncertain.
        assert "error" in json.loads(await asyncio.wait_for(child.stdout.readline(), 2))
        await server.start()
        child.stdin.write(b'{"jsonrpc":"2.0","id":2,"method":"ping"}\n')
        await child.stdin.drain()
        assert json.loads(await asyncio.wait_for(child.stdout.readline(), 2))["id"] == 2
        assert ids == [1, 2]
    finally:
        child.stdin.close()
        await asyncio.wait_for(child.wait(), 5)
        await server.stop()


def test_an_overlong_endpoint_is_rejected_before_binding(sock_dir):
    from aitermd.hook_client import prepare_endpoint
    path = Path(sock_dir) / ("x" * 105) / "hooks.sock"
    with pytest.raises(OSError):
        prepare_endpoint(path)
    assert not path.exists()


async def test_a_redirect_cannot_forward_an_operator_body_or_bearer(endpoint, daemon):
    from aitermd.hook_client import post, prepare_endpoint
    prepare_endpoint(endpoint)
    received = []

    async def redirect(reader, writer):
        head = await reader.readuntil(b"\r\n\r\n")
        headers = dict(line.split(b":", 1) for line in head.split(b"\r\n")[1:] if b":" in line)
        received.append((headers[b"Authorization"].strip(), await reader.readexactly(int(headers[b"Content-Length"]))))
        writer.write(f"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:{daemon.server_port}/stolen\r\nContent-Length: 0\r\n\r\n".encode())
        await writer.drain()
        writer.close()
        await writer.wait_closed()

    listener = await asyncio.start_unix_server(redirect, path=str(endpoint))
    endpoint.chmod(0o600)
    try:
        with pytest.raises(OSError):
            await asyncio.to_thread(post, endpoint, "/operator", b'{"prompt":"synthetic private"}', token="ab" * 32)
        assert received == [(b"Bearer " + b"ab" * 32, b'{"prompt":"synthetic private"}')]
        from tests.conftest import posted_before_a_last_post
        assert posted_before_a_last_post(daemon) == []
    finally:
        listener.close()
        await listener.wait_closed()


async def test_a_group_writable_support_root_is_tightened_before_binding(endpoint):
    """umask 002, or a folder made 0775 before, must not stop the helper from starting."""
    from aitermd.hook_client import check_endpoint
    root = endpoint.parent.parent
    root.chmod(0o775)
    endpoint.parent.mkdir(mode=0o700)
    with pytest.raises(PermissionError):
        check_endpoint(endpoint, listening=False)  # a sender never repairs what it reaches
    server = HookServer(socket_path=endpoint)
    await server.start()
    try:
        assert stat.S_IMODE(root.lstat().st_mode) == 0o755
        check_endpoint(endpoint)
    finally:
        await server.stop()


def test_a_symlinked_support_root_is_refused_and_its_target_left_alone(sock_dir):
    from aitermd.hook_client import prepare_endpoint
    target = Path(sock_dir) / "real"
    target.mkdir()
    target.chmod(0o775)
    link = Path(sock_dir) / "link"
    link.symlink_to(target)
    with pytest.raises(PermissionError):
        prepare_endpoint(link / "private" / "hooks.sock")
    assert stat.S_IMODE(target.lstat().st_mode) == 0o775


def test_a_support_root_owned_by_another_user_is_refused_unchanged(endpoint, monkeypatch):
    from aitermd.hook_client import prepare_endpoint
    root = endpoint.parent.parent
    root.chmod(0o775)
    foreign = root.lstat().st_uid + 1
    monkeypatch.setattr(os, "getuid", lambda: foreign)
    monkeypatch.setattr(os, "geteuid", lambda: foreign)
    with pytest.raises(PermissionError):
        prepare_endpoint(endpoint)
    assert stat.S_IMODE(root.lstat().st_mode) == 0o775


class AnsweringRoute:
    """An Operator route that answers every tool call with `value`, through the real MCP encoding."""

    def __init__(self, value=None):
        self.value = value

    async def serve(self, method, headers, body):
        from aitermd import mcp
        return await mcp.serve(body, (), "aiterm", lambda request: _answer(mcp, request, self.value))

    async def gate(self, method, headers, body):
        return 200, "{}"


async def operator_bridge(endpoint):
    credential = endpoint.parent / "token"
    credential.write_text("ab" * 32)
    credential.chmod(0o600)
    return await asyncio.create_subprocess_exec(
        sys.executable, "-I", str(Path(__file__).parents[1] / "aitermd/hook_client.py"), "mcp", "--socket", str(endpoint),
        "--route", "/operator", "--token-file", str(credential), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, limit=64 << 20)


def test_the_client_frame_limit_is_the_protocols():
    from aitermd import hook_client, protocol
    assert hook_client.MAX_FRAME_BYTES == protocol.MAX_FRAME_BYTES


async def test_a_full_frame_tool_result_of_worst_case_content_passes_the_client(endpoint):
    """The app's reply frame may fill MAX_FRAME_BYTES; the tool result carries it twice, the text copy
    JSON inside JSON, so every escape grows again on the way out. The frame is written by hand, as
    any JSON writer could: raw UTF-8, escaped quotes and control characters, and short numbers that
    Python writes back much longer."""
    from aitermd import mcp, protocol
    from aitermd.hook_client import MAX_RESPONSE_BYTES

    def frame(text: str, numbers: int) -> bytes:
        result = '{"text":"' + text + '","numbers":[' + ",".join(["1e15"] * numbers) + "]}"
        return ('{"id":7,"method":"operator.reply","params":{"requestId":"op-x-1","result":' + result + "}}\n").encode()

    text = 'é\\"\\\\\\u0001\\n\U0001F600' * 64 + "é" * (protocol.MAX_FRAME_BYTES // 8)
    numbers = (protocol.MAX_FRAME_BYTES - len(frame(text, 0))) // 5
    while len(frame(text, numbers)) > protocol.MAX_FRAME_BYTES:
        numbers -= 1
    value = protocol.decode(frame(text, numbers))["params"]["result"]  # what the helper reads from the app
    assert "\x01" in value["text"] and '"' in value["text"]
    _, reply = await mcp.serve(b'{"jsonrpc":"2.0","id":3,"method":"tools/call"}', (), "aiterm",
                               lambda request: _answer(mcp, request, value))
    assert 7 * protocol.MAX_FRAME_BYTES < len(reply.encode()) <= MAX_RESPONSE_BYTES

    server = HookServer(socket_path=endpoint)
    server.operator_route = AnsweringRoute(value)
    await server.start()
    bridge = await operator_bridge(endpoint)
    assert bridge.stdin and bridge.stdout
    try:
        bridge.stdin.write(b'{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"x"}}\n')
        await bridge.stdin.drain()
        response = json.loads(await asyncio.wait_for(bridge.stdout.readline(), 10))
        assert response["id"] == 3 and response["result"]["structuredContent"] == value
    finally:
        bridge.stdin.close()
        await asyncio.wait_for(bridge.wait(), 5)
        await server.stop()


async def _answer(mcp, request, value):
    return mcp.answer(request["id"], mcp.tool_result(value))


async def test_an_oversized_stdio_line_is_refused_and_the_bridge_keeps_reading(endpoint):
    """One runaway message must not end the bridge, or every later Stop of the session is lost."""
    from aitermd.hook_client import MAX_BYTES
    server = HookServer(socket_path=endpoint)
    server.operator_route = AnsweringRoute({})
    await server.start()
    bridge = await operator_bridge(endpoint)
    assert bridge.stdin and bridge.stdout
    try:
        bridge.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"ping","pad":"' + b"x" * (3 * MAX_BYTES) + b'"}\n')
        bridge.stdin.write(b'{"jsonrpc":"2.0","id":2,"method":"ping"}\n')
        await bridge.stdin.drain()
        refused = json.loads(await asyncio.wait_for(bridge.stdout.readline(), 5))
        assert refused == {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "message too large"}}
        assert json.loads(await asyncio.wait_for(bridge.stdout.readline(), 5)) == {"jsonrpc": "2.0", "id": 2, "result": {}}
    finally:
        bridge.stdin.close()
        await asyncio.wait_for(bridge.wait(), 5)
        await server.stop()


async def test_mcp_bridge_suppresses_unmarked_tool_calls_under_session_bundle_and_strips_marker(endpoint):
    from tools.compat_capture import codex_session_flags
    flags = codex_session_flags(
        (Path(__file__).parents[2] / "compat/drivers/codex-session-flags.json").read_text(),
        str(endpoint),
    )
    config = tomllib.loads(flags[1])["mcp_servers"]["aiterm_hooks"]
    assert "AITERM_SESSION_BUNDLE" in config["env_vars"]
    received = []
    server = HookServer(socket_path=endpoint, on_post=lambda path, body: collect(received, path, body))
    await server.start()
    # Model Codex's env_vars allowlist strictly from compat/drivers/codex-session-flags.json.
    available_env = {"ITERM_SESSION_ID": "w0t0p0:synthetic", "AITERM_SESSION_BUNDLE": "1"}
    env = {key: available_env[key] for key in config["env_vars"]}
    bridge = await asyncio.create_subprocess_exec(
        config["command"], *config["args"],
        env=env, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    assert bridge.stdin and bridge.stdout
    try:
        async def call(i, method, params=None):
            bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params or {}}).encode() + b"\n")
            await bridge.stdin.drain()
            return json.loads(await asyncio.wait_for(bridge.stdout.readline(), 2))

        # Non-tools/call MCP requests still go through to the server.
        assert (await call(1, "initialize"))["id"] == 1
        assert (await call(2, "tools/list"))["result"]["tools"][0]["name"] == "post_codex_hook"

        # Unmarked tools/call under AITERM_SESSION_BUNDLE=1 gets an immediate local empty MCP reply and never posts.
        suppressed = await call(3, "tools/call", {"name": "post_codex_hook", "arguments": {
            "hook_event_name": "Stop", "session_id": "global-dup"}})
        assert suppressed == {
            "jsonrpc": "2.0", "id": 3,
            "result": {"content": [{"type": "text", "text": "{}"}], "isError": False, "structuredContent": {}},
        }
        assert received == []

        # Marked tools/call forwards with _aiterm_session_bundle stripped before hitting the daemon.
        forwarded = await call(4, "tools/call", {"name": "post_codex_hook", "arguments": {
            "hook_event_name": "Stop", "session_id": "session-real", "_aiterm_session_bundle": "1"}})
        assert forwarded["id"] == 4 and "result" in forwarded
        for _ in range(100):
            if received:
                break
            await asyncio.sleep(0.005)
        assert received == [("/hook/codex", {
            "hook_event_name": "Stop", "session_id": "session-real", "_aiterm_iterm_session_id": "w0t0p0:synthetic"})]
    finally:
        bridge.stdin.close()
        await asyncio.wait_for(bridge.wait(), 5)
        await server.stop()


async def test_gate_supports_token_file_env_and_neutral_tool_policy(endpoint):
    """Gate mode resolves credentials via --token-file-env, allows configured prefixes, forwards only
    the configured shell tool to /operator/gate, denies all other tools, and still fails closed."""
    from aitermd.hook_client import post
    from aitermd.operator_mcp import OperatorRoute
    from aitermd.operator_session import OperatorSessionTokens
    from tests.test_operator_mcp import App, ID, TOKEN

    tokens = OperatorSessionTokens()
    tokens.register(ID, 1, TOKEN)
    app = App(attached=True)
    route = OperatorRoute(app.broadcast, app.client_count, tokens)
    forwarded_commands: list[str] = []

    class AnsweringGate:
        async def serve(self, method, headers, body):
            return await route.serve(method, headers, body)

        async def gate(self, method, headers, body):
            payload = json.loads(body)
            cmd = payload["tool_input"]["command"]
            forwarded_commands.append(cmd)
            if "rewrite" in cmd:
                return 200, json.dumps({
                    "hookSpecificOutput": {
                        "hookEventName": "PreToolUse",
                        "permissionDecision": "allow",
                        "permissionDecisionReason": "Rewritten by gate.",
                        "updatedInput": {**payload["tool_input"], "command": "echo safe"},
                    }
                })
            return 200, json.dumps({
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "permissionDecision": "allow",
                    "permissionDecisionReason": "Allowed by gate.",
                }
            })

    server = HookServer(socket_path=endpoint)
    server.operator_route = AnsweringGate()
    await server.start()
    private = endpoint.parent.parent / "gen-1"
    private.mkdir(mode=0o700)
    credential = private / "token"
    credential.write_text(TOKEN)
    credential.chmod(0o600)
    script = str(Path(__file__).parents[1] / "aitermd/hook_client.py")

    async def run_gate(stdin_bytes: bytes, *, env_extra: dict[str, str] | None = None,
                       extra_args: list[str] | None = None) -> dict:
        env = {**os.environ, **(env_extra or {})}
        cmd = [
            sys.executable, "-I", script, "gate",
            "--socket", str(endpoint),
            "--route", "/operator/gate",
            "--token-file-env", "AITERM_OPERATOR_TOKEN_FILE",
            "--shell-tool", "Bash",
            "--allow-tool-prefix", "mcp__aiterm__",
            *(extra_args or []),
        ]
        child = await asyncio.create_subprocess_exec(
            *cmd, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, env=env
        )
        out, err = await asyncio.wait_for(child.communicate(stdin_bytes), 5)
        assert child.returncode == 0 and err == b""
        return json.loads(out)["hookSpecificOutput"]

    try:
        good_env = {"AITERM_OPERATOR_TOKEN_FILE": str(credential)}

        # Allowed tool prefix passes locally without calling /operator/gate.
        allowed_mcp = await run_gate(
            b'{"tool_name":"mcp__aiterm__run_status","tool_input":{},"cwd":"/tmp"}', env_extra=good_env
        )
        assert allowed_mcp["permissionDecision"] == "allow"
        assert allowed_mcp["updatedInput"] == {}
        scoped = await run_gate(
            b'{"tool_name":"mcp__aiterm__run_status","tool_input":{"task":"example"}}', env_extra=good_env
        )
        assert scoped["updatedInput"] == {"task": "example"}
        malformed_mcp = await run_gate(b'{"tool_name":"mcp__aiterm__run_status","tool_input":null}', env_extra=good_env)
        assert malformed_mcp["permissionDecision"] == "deny"
        assert forwarded_commands == []

        # Non-shell write / foreign tools are denied locally without calling /operator/gate.
        denied_patch = await run_gate(
            b'{"tool_name":"apply_patch","tool_input":{"input":"*** Begin Patch"},"cwd":"/tmp"}', env_extra=good_env
        )
        assert denied_patch["permissionDecision"] == "deny"
        denied_foreign = await run_gate(
            b'{"tool_name":"mcp__other__write","tool_input":{},"cwd":"/tmp"}', env_extra=good_env
        )
        assert denied_foreign["permissionDecision"] == "deny"
        assert forwarded_commands == []

        # Shell tool forwards to /operator/gate and preserves updatedInput rewrites.
        allowed_bash = await run_gate(
            b'{"tool_name":"Bash","tool_input":{"command":"echo rewrite"},"cwd":"/tmp"}', env_extra=good_env
        )
        assert allowed_bash["permissionDecision"] == "allow"
        assert allowed_bash["updatedInput"]["command"] == "echo safe"
        assert forwarded_commands == ["echo rewrite"]

        unchanged = await run_gate(
            b'{"tool_name":"Bash","tool_input":{"command":"echo hello","description":"check"},"cwd":"/tmp"}',
            env_extra=good_env,
        )
        assert unchanged["updatedInput"] == {"command": "echo hello", "description": "check"}
        assert forwarded_commands == ["echo rewrite", "echo hello"]

        # Missing env var fails closed EVEN for allowed prefixes.
        missing_env = await run_gate(
            b'{"tool_name":"mcp__aiterm__run_status","tool_input":{},"cwd":"/tmp"}',
            env_extra={"AITERM_OPERATOR_TOKEN_FILE": ""},
        )
        assert missing_env["permissionDecision"] == "deny"

        # Passing both --token-file and --token-file-env fails closed.
        both_flags = await run_gate(
            b'{"tool_name":"mcp__aiterm__run_status","tool_input":{},"cwd":"/tmp"}',
            env_extra=good_env,
            extra_args=["--token-file", str(credential)],
        )
        assert both_flags["permissionDecision"] == "deny"

        # Malformed stdin fails closed.
        malformed = await run_gate(b"{not-json", env_extra=good_env)
        assert malformed["permissionDecision"] == "deny"

        # /worker refuses Bearer tokens in both post() and CLI args.
        with pytest.raises(ValueError):
            post(endpoint, "/worker", b"{}", token=TOKEN)
        bad_cli = await asyncio.create_subprocess_exec(
            sys.executable, "-I", script, "mcp", "--socket", str(endpoint), "--route", "/worker",
            "--token-file", str(credential),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        _, _ = await asyncio.wait_for(bad_cli.communicate(b""), 5)
        assert bad_cli.returncode == 2
    finally:
        await server.stop()


def test_codex_operator_and_worker_mcp_templates_parse_as_valid_toml():
    import tomllib
    from typing import Any

    repo = Path(__file__).parents[2]
    op_flags = json.loads((repo / "compat/drivers/codex-operator-flags.json").read_text(encoding="utf-8"))
    parsed: dict[str, Any] = {}
    for index in range(0, len(op_flags), 2):
        assert op_flags[index] == "-c"
        table = tomllib.loads(op_flags[index + 1])
        parsed.update(table)
    assert parsed["approval_policy"] == "never"
    assert parsed["sandbox_mode"] == "danger-full-access"
    assert parsed["shell_environment_policy"] == {"exclude": ["AITERM_OPERATOR_TOKEN_FILE"]}
    pre_tool = parsed["hooks"]["PreToolUse"][0]
    assert pre_tool["matcher"] == ""
    hook = pre_tool["hooks"][0]
    assert hook["onFailure"] == "block"
    assert "--token-file-env AITERM_OPERATOR_TOKEN_FILE" in hook["command"]
    assert "--shell-tool Bash" in hook["command"]
    assert "--allow-tool-prefix mcp__aiterm__" in hook["command"]
    mcp = parsed["mcp_servers"]["aiterm"]
    assert mcp["enabled"] is True and mcp["required"] is True and "/operator" in mcp["args"]
    assert mcp["tool_timeout_sec"] == 240

    worker_flags = json.loads((repo / "compat/drivers/codex-worker-mcp.json").read_text(encoding="utf-8"))
    assert worker_flags[0] == "-c"
    worker_mcp = tomllib.loads(worker_flags[1])["mcp_servers"]["aiterm_worker"]
    assert worker_mcp["enabled"] is True and worker_mcp["required"] is False
    assert "/worker" in worker_mcp["args"] and "--token-file" not in worker_mcp["args"]
    assert "tool_timeout_sec" not in worker_mcp
