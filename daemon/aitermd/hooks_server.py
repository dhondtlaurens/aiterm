"""HTTP/1.1 receiver for agent hooks, Codex hook MCP and the Operator routes."""
from __future__ import annotations
import asyncio
import json
import logging
from pathlib import Path
import socket
import struct
from http.client import responses
from collections.abc import Awaitable, Callable
from typing import Any, Protocol

from . import mcp
from .agents.registry import HOOK_PARSERS, MCP_HOOKS, STATUSLINE_PARSERS
from .models import ITERM_SESSION_FIELD
from .hook_client import prepare_endpoint
from .rpc_auth import Caller, peer_identity

log = logging.getLogger(__name__)
ROUTES = {*HOOK_PARSERS, *STATUSLINE_PARSERS, "/mcp"}
MAX_BODY = 1 << 20
# The most header lines, and bytes in the request line and headers together, a request may send.
# The stream caps each line at 64 KiB; without these, any local process could send distinct headers
# for the whole read timeout, before the X-AiTerm-Hook check turns it away. A hook sends about six.
MAX_HEADER_LINES = 100
MAX_HEAD_BYTES = 32 << 10
# How long a client may take to send its whole request before the connection is dropped.
READ_TIMEOUT_SECONDS = 5.0
# The operator's MCP server (operator_mcp.OperatorRoute): apart from the hook routes and the Codex
# hook MCP, and opened by the Operator's token rather than by anything a hook may send.
OPERATOR_ROUTE = "/operator"
# The operator's PreToolUse hook on its Bash calls (OperatorRoute.gate): answered in Claude's hook
# JSON, after the app has decided, so it waits as long as GATE_TIMEOUT.
OPERATOR_GATE_ROUTE = "/operator/gate"
# The worker's tokenless, parent-PID-authenticated MCP server (worker_mcp.WorkerMcpRoute).
WORKER_ROUTE = "/worker"


class Route(Protocol):
    """A route that answers its own requests: method, headers (names lower-cased) and raw body in,
    status and JSON body out."""
    async def serve(self, method: str, headers: dict[str, str], body: bytes) -> tuple[int, str]: ...
    async def gate(self, method: str, headers: dict[str, str], body: bytes) -> tuple[int, str]: ...


class WorkerRoute(Protocol):
    """A tokenless MCP route authorized by the kernel peer identity on the accepted socket."""
    async def serve(self, method: str, headers: dict[str, str], body: bytes,
                    caller: Caller | None = None) -> tuple[int, str]: ...


class _HeadTooLarge(Exception):
    pass


class HookServer:
    def __init__(self, on_post: Callable[[str, dict[str, Any]], Awaitable[None]] | None = None,
                 *, socket_path: Path, read_timeout: float = READ_TIMEOUT_SECONDS):
        self.on_post = on_post
        self.socket_path = socket_path
        self._socket_identity: tuple[int, int] | None = None
        self.read_timeout = read_timeout
        self._server: asyncio.AbstractServer | None = None
        self._connections: dict[asyncio.Task[None], asyncio.StreamWriter] = {}
        self._stopping = False
        # Set by the service to the operator's MCP server; /operator is a 404 without it.
        self.operator_route: Route | None = None
        # Set by the service to the worker's parent-PID MCP server; /worker is a 404 without it.
        self.worker_route: WorkerRoute | None = None

    async def start(self) -> None:
        self._stopping = False
        prepare_endpoint(self.socket_path)
        listener = socket.socket(socket.AF_UNIX)
        try:
            listener.bind(str(self.socket_path))
            self.socket_path.chmod(0o600)
            info = self.socket_path.lstat()
            self._socket_identity = (info.st_dev, info.st_ino)
            self._server = await asyncio.start_unix_server(self._accept, sock=listener)
        except BaseException:
            listener.close()
            self._unlink_owned_socket()
            raise

    async def stop(self) -> None:
        self._stopping = True
        if self._server:
            self._server.close()
        # Close sockets before waiting for the listener: Python 3.12+ wait_closed also
        # waits for accepted transports. Request tasks may be reading or delivering.
        current = asyncio.current_task()
        pending = [task for task in self._connections if task is not current]
        for task, writer in tuple(self._connections.items()):
            writer.close()
            # close() flushes buffered output; a peer that stops reading must not
            # hold shutdown open through the listener's transport wait.
            writer.transport.abort()
            if task is not current:
                task.cancel()
        await asyncio.gather(*pending, return_exceptions=True)
        if self._server:
            await self._server.wait_closed()
        self._unlink_owned_socket()

    def _unlink_owned_socket(self) -> None:
        if self.socket_path is not None and self._socket_identity is not None:
            try:
                info = self.socket_path.lstat()
                if (info.st_dev, info.st_ino) == self._socket_identity:
                    self.socket_path.unlink()
            except FileNotFoundError:
                pass
        self._socket_identity = None

    def _accept(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        # Register synchronously, before a stop can run between acceptance and task startup.
        if self._stopping:
            writer.close()
            return
        task = asyncio.create_task(self._connection(reader, writer))
        self._connections[task] = writer

        def finished(done: asyncio.Task[None]) -> None:
            self._connections.pop(done, None)
            if not done.cancelled() and done.exception() is not None:
                log.error("hook request failed", exc_info=done.exception())

        task.add_done_callback(finished)

    async def _connection(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            await self._serve(reader, writer)
        finally:
            writer.close()
            try:
                # drain() can finish below its watermark with output still buffered.
                # Keep this writer owned until its transport really closes; stop() can
                # then abort it even after request handling has completed.
                await writer.wait_closed()
            except ConnectionError:
                pass

    async def _serve(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            # Read the request line and headers only; the body (and the
            # 100-continue interim reply, if requested) is handled after,
            # since curl won't send the body until it sees 100 Continue.
            async def _read_head() -> tuple[str, str, dict[str, str]]:
                raw = await reader.readline()
                request_line, size, lines = raw.decode("latin-1").strip(), len(raw), 0
                headers: dict[str, str] = {}
                while (line := (raw := await reader.readline()).decode("latin-1").strip()):
                    size, lines = size + len(raw), lines + 1
                    if lines > MAX_HEADER_LINES or size > MAX_HEAD_BYTES:
                        raise _HeadTooLarge
                    k, _, v = line.partition(":")
                    headers[k.strip().lower()] = v.strip()
                parts = request_line.split()
                method, path = (parts + ["", ""])[:2]
                return method, path, headers

            async def _read_request() -> tuple[str, str, dict[str, str], int, bytes]:
                method, path, headers = await _read_head()
                raw_length = headers.get("content-length", "0") or "0"
                # -1 marks a length that is not a plain decimal: `int()` alone accepts "-5" and "+3".
                content_length = int(raw_length) if raw_length.isascii() and raw_length.isdigit() else -1
                if content_length < 0 or content_length > MAX_BODY:
                    return method, path, headers, content_length, b""
                if headers.get("expect", "").lower() == "100-continue":
                    writer.write(b"HTTP/1.1 100 Continue\r\n\r\n")
                    await writer.drain()
                body = await reader.readexactly(content_length) if content_length else b""
                return method, path, headers, content_length, body

            try:
                method, path, headers, content_length, body = await asyncio.wait_for(_read_request(), self.read_timeout)
            except _HeadTooLarge:
                await self._reply(writer, 431, "request header fields too large")
                return

            if content_length < 0:
                await self._reply(writer, 400, "bad content-length")
                return
            if content_length > MAX_BODY:
                await self._reply(writer, 413, "payload too large")
                return

            # Never reveal that a route exists to a caller that doesn't send
            # our marker header - any local process or a browser page (CORS
            # simple POST) can otherwise reach these routes.
            if headers.get("x-aiterm-hook") != "1":
                await self._reply(writer, 404, "not found")
                return

            if path == OPERATOR_ROUTE and (route := self.operator_route) is not None:
                await self._serve_route(writer, route.serve, method, headers, body)
                return
            if path == OPERATOR_GATE_ROUTE and (route := self.operator_route) is not None:
                await self._serve_route(writer, route.gate, method, headers, body)
                return
            if path == WORKER_ROUTE and (worker := self.worker_route) is not None:
                caller = self._caller(writer)
                await self._serve_route(writer, lambda m, h, b: worker.serve(m, h, b, caller=caller), method, headers, body)
                return

            if method != "POST" or path not in ROUTES:
                await self._reply(writer, 404, "not found")
                return
            try:
                payload = json.loads(body or b"{}")
                if not isinstance(payload, dict):
                    raise ValueError("body must be an object")
            except (ValueError, RecursionError) as exc:  # RecursionError: nested past the parser's limit
                await self._reply(writer, 400, str(exc))
                return
            if path == "/mcp":
                await self._handle_mcp(writer, payload, headers)
                return

            if (probe := self._probe_reply(payload)) is not None:
                await self._reply(writer, 200, probe)
                return
            self._add_iterm_session(payload, headers)
            await self._reply(writer, 200, "{}")
            await self._deliver(path, payload)
        except (TimeoutError, asyncio.IncompleteReadError, ConnectionError, ValueError):
            pass

    @staticmethod
    def _probe_reply(payload: dict[str, Any]) -> str | None:
        """The answer to a Harness Test probe, which is never delivered: it echoes its id, and so it
        cannot change state on any route, a status line's included. `_aiterm_daemon_test_id` asks
        whether the daemon answers at all, so the app can tell a dead daemon from a route that does
        not reach it; `_aiterm_test_id` asks whether a post on this route reaches it, and the PI
        extension sends it on a real event's body, which it leaves inert."""
        for field, key in (("_aiterm_daemon_test_id", "daemonTestId"), ("_aiterm_test_id", "testId")):
            if isinstance(test_id := payload.get(field), str) and test_id:
                return json.dumps({"ok": True, key: test_id}, separators=(",", ":"))
        return None

    @staticmethod
    def _caller(writer: asyncio.StreamWriter) -> Caller | None:
        """Read kernel peer credentials from the accepted Unix socket, failing closed as None."""
        sock = writer.get_extra_info("socket")
        if sock is None:
            return None
        try:
            pid, uid = peer_identity(sock)
        except (OSError, ValueError, struct.error):
            return None
        return Caller(pid, uid)

    async def _serve_route(self, writer: asyncio.StreamWriter, handler: Callable[[str, dict[str, str], bytes], Awaitable[tuple[int, str]]],
                           method: str, headers: dict[str, str], body: bytes) -> None:
        """A route's own answer. One that raises is a 500, so its client sees a failed request rather
        than a connection dropped without a word."""
        try:
            status, text = await handler(method, headers, body)
        except Exception:  # answered, not left to end the connection
            log.exception("the operator route failed")
            status, text = 500, json.dumps({"error": "internal"})
        await self._reply(writer, status, text)

    async def _deliver(self, path: str, payload: dict[str, Any]) -> None:
        if self.on_post is None:
            return None
        try:
            await self.on_post(path, payload)
        except Exception:  # telemetry must never break the agent hook
            log.exception("hook handler failed for %s", path)
            return None

    @staticmethod
    def _add_iterm_session(payload: dict[str, Any], headers: dict[str, str]) -> None:
        # Codex and PI payloads identify their own session but not the terminal tab. Their
        # hook process inherits iTerm's session ID, so carry it through as a trusted private field
        # -- which only the header may set.
        if iterm_session := headers.get("x-aiterm-iterm-session"):
            payload[ITERM_SESSION_FIELD] = iterm_session
        else:
            payload.pop(ITERM_SESSION_FIELD, None)

    async def _handle_mcp(self, writer: asyncio.StreamWriter, message: dict[str, Any], headers: dict[str, str]) -> None:
        """Small stateless Streamable HTTP MCP server for the hooks an agent delivers as tool calls (`agents.MCP_HOOKS`).

        A CLI spawns its command hooks in the session's folder. Once a finished worktree is removed, even an
        absolute curl command cannot start there. The MCP connection is established while the worktree still
        exists, so its tool call remains available for the final event.
        """
        tools = [{"name": hook.name, "description": hook.description,
                  "inputSchema": {"type": "object", "additionalProperties": True}} for hook in MCP_HOOKS.values()]

        pending: tuple[str, dict[str, Any]] | None = None

        async def call(request: dict[str, Any]) -> dict[str, Any]:
            nonlocal pending
            request_id, params = request.get("id"), request.get("params")
            name = params.get("name") if isinstance(params, dict) else None
            arguments = params.get("arguments") if isinstance(params, dict) else None
            if not isinstance(name, str) or (hook := MCP_HOOKS.get(name)) is None or not isinstance(arguments, dict):
                return mcp.error(request_id, -32602, "invalid tool call")
            payload = dict(arguments)
            self._add_iterm_session(payload, headers)
            pending = hook.route, payload
            return mcp.answer(request_id, mcp.tool_result({}))

        await self._reply(writer, *await mcp.serve(message, tools, "aiterm-hooks", call))
        if pending is not None:
            await self._deliver(*pending)

    @staticmethod
    async def _reply(writer: asyncio.StreamWriter, status: int, text: str) -> None:
        reason = responses.get(status, "Unknown")
        body = text.encode()
        head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n"
        writer.write(head.encode() + body)
        await writer.drain()
