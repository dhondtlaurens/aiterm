# AiTerm helper client schema: 1
"""Private HTTP transport and the standalone stdio/gate client. Standard library only.

Run by absolute filename with Python -I; neither a deleted cwd nor a project's modules can
change this client. The private filesystem namespace, not an HTTP reply, identifies the receiver.
"""
from __future__ import annotations

import argparse
import errno
import http.client
import json
import os
from pathlib import Path
import socket
import stat
import sys
import threading
from concurrent.futures import Future, ThreadPoolExecutor
from typing import Any

# The longest request this client sends, and the longest stdin line it accepts.
MAX_BYTES = 1 << 20
# The longest line the helper reads from the app (protocol.MAX_FRAME_BYTES, spelled again because
# this client imports nothing from the package; a test keeps the two equal).
MAX_FRAME_BYTES = 1 << 20
# The longest reply this client accepts, derived from the worst a full frame can become on the way
# out. An Operator tool result reaches the helper inside the app's frame, at most MAX_FRAME_BYTES of
# JSON with non-ASCII as raw UTF-8. The helper answers it twice (mcp.tool_result): as
# structuredContent, and as a text copy that is json.dumps of the value, with ", " and ": " between
# items. The whole reply is then serialised again with ensure_ascii, which escapes the text copy a
# second time. Per token of the frame, in bytes out for bytes in:
#   - a two-byte character, é: é as structuredContent (6) and \\u00e9 in the text copy (7),
#     13 for 2; a four-byte one becomes a surrogate pair, 26 for 4;
#   - a quote or backslash, \": \" (2) and \\\" (4), 6 for 2; a control character, \u0001: 13 for 6;
#   - a short number, 1e15 in a list: Python writes it back as 1000000000000000.0, so "1e15," gives
#     19 bytes as structuredContent and 20 in the text copy, 39 for 5. Nothing grows more.
# Hence 39/5 of the frame. The reply also echoes the request's id, at most 3 times its bytes (é
# for a raw two-byte character), and the request is at most MAX_BYTES. The last 64 KiB covers the
# reply's own keys and a numeric id written back longer than it was sent.
MAX_RESPONSE_BYTES = MAX_FRAME_BYTES * 39 // 5 + 3 * MAX_BYTES + (64 << 10)
ROUTES = {"/hook/claude", "/hook/codex", "/hook/agy", "/hook/pi", "/statusline", "/statusline/agy",
          "/mcp", "/operator", "/operator/gate", "/worker"}
OUTPUT_LOCK = threading.Lock()


def _directory(path: Path, *, private: bool) -> None:
    info = path.lstat()
    mask = 0o077 if private else 0o022
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & mask:
        raise PermissionError("unsafe helper directory")


def check_endpoint(path: Path, *, listening: bool = True) -> None:
    if not path.is_absolute() or len(os.fsencode(path)) >= 104:
        raise OSError(errno.ENAMETOOLONG, "invalid helper socket path")
    # The support root is also checked: another account must not be able to rename our private
    # directory between validation and connect. Both roots reject symlinks with lstat.
    _directory(path.parent.parent, private=False)
    _directory(path.parent, private=True)
    if listening:
        info = path.lstat()
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
            raise PermissionError("unsafe helper socket")


def _tighten_root(path: Path) -> None:
    """Removes group and other write from the support root, only when it is a real directory of
    ours. A umask of 002, or a folder made before the app created it 0700, would otherwise keep the
    helper from ever starting. The directory is opened without following a symlink and changed
    through that descriptor, so a link swapped in after the check cannot redirect the chmod;
    anything this leaves alone, `_directory` then refuses."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return
    try:
        info = os.fstat(fd)
        mode = stat.S_IMODE(info.st_mode)
        if stat.S_ISDIR(info.st_mode) and info.st_uid == os.geteuid() and mode & 0o022:
            os.fchmod(fd, mode & ~0o022)
    finally:
        os.close(fd)


def prepare_endpoint(path: Path) -> None:
    """Makes the helper's endpoint ready to bind. Only the helper repairs the support root; a
    sender (`check_endpoint`) still refuses one that is unsafe."""
    path.parent.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    _tighten_root(path.parent.parent)
    _directory(path.parent.parent, private=False)
    path.parent.mkdir(mode=0o700, exist_ok=True)
    check_endpoint(path, listening=False)
    try:
        previous = path.lstat()
    except FileNotFoundError:
        return
    check_endpoint(path)
    with socket.socket(socket.AF_UNIX) as probe:
        probe.settimeout(0.2)
        try:
            probe.connect(str(path))
        except OSError as exc:
            if exc.errno not in (errno.ENOENT, errno.ECONNREFUSED):
                raise
        else:
            raise OSError(errno.EADDRINUSE, "helper socket is already listening")
    if path.lstat() != previous:
        raise OSError(errno.EADDRINUSE, "helper socket changed during startup")
    path.unlink()


class LocalHTTP(http.client.HTTPConnection):
    def __init__(self, path: Path, timeout: float = 2):
        super().__init__("localhost", timeout=timeout)
        self.path = path
        self.request_timeout = timeout
        self.aborted = False

    def abort(self) -> None:
        self.aborted = True
        if self.sock is not None:
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        self.close()

    def connect(self) -> None:
        check_endpoint(self.path)
        connection = socket.socket(socket.AF_UNIX)
        self.sock = connection
        try:
            if self.aborted:
                raise OSError("client disconnected")
            connection.settimeout(min(2, self.request_timeout))
            connection.connect(str(self.path))
            if self.aborted:
                raise OSError("client disconnected")
            connection.settimeout(self.request_timeout)
        except BaseException:
            connection.close()
            raise


class Requests:
    """Cancel this bridge's accepted requests on stdin EOF; never leave orphaned HTTP work."""
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.active: set[LocalHTTP] = set()
        self.stopping = False

    def add(self, connection: LocalHTTP) -> None:
        with self.lock:
            if self.stopping:
                raise OSError("client disconnected")
            self.active.add(connection)

    def remove(self, connection: LocalHTTP) -> None:
        with self.lock:
            self.active.discard(connection)

    def stop(self) -> None:
        with self.lock:
            self.stopping = True
            active = list(self.active)
        for connection in active:
            connection.abort()


def post(path: Path, route: str, body: bytes, *, token: str | None = None, timeout: float = 2,
         requests: Requests | None = None) -> bytes:
    if route not in ROUTES or len(body) > MAX_BYTES:
        raise ValueError("invalid helper request")
    if token is not None and route not in ("/operator", "/operator/gate"):
        raise ValueError("credential on a telemetry route")
    headers = {"Content-Type": "application/json", "X-AiTerm-Hook": "1"}
    if session := os.environ.get("ITERM_SESSION_ID"):
        headers["X-AiTerm-iTerm-Session"] = session
    if token is not None:
        headers["Authorization"] = f"Bearer {token}"
    connection = LocalHTTP(path, timeout)
    if requests is not None:
        requests.add(connection)
    try:
        connection.request("POST", route, body, headers)
        response = connection.getresponse()
        data = response.read(MAX_RESPONSE_BYTES + 1)
        if response.status not in (200, 202) or len(data) > MAX_RESPONSE_BYTES:
            raise OSError("helper refused the request")
        return data
    finally:
        connection.close()
        if requests is not None:
            requests.remove(connection)


def read_token(path: Path | None) -> str:
    if path is None:
        raise PermissionError("missing credential")
    _directory(path.parent, private=True)
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
        raise PermissionError("unsafe credential")
    token = path.read_text().strip()
    if len(token) != 64 or any(c not in "0123456789abcdef" for c in token):
        raise PermissionError("invalid credential")
    return token


def gate_decision(decision: str, reason: str) -> dict[str, Any]:
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision,
                                    "permissionDecisionReason": reason}}


def _write(value: Any) -> None:
    with OUTPUT_LOCK:
        try:
            print(json.dumps(value, separators=(",", ":")), flush=True)
        except BrokenPipeError:
            pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="AiTerm private helper client")
    parser.add_argument("mode", choices=("post", "mcp", "gate"))
    parser.add_argument("--socket", type=Path, required=True)
    parser.add_argument("--route", choices=sorted(ROUTES), required=True)
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--token-file-env")
    parser.add_argument("--shell-tool")
    parser.add_argument("--allow-tool-prefix", action="append", default=[])
    parser.add_argument("--timeout", type=float, default=230)
    args = parser.parse_args(argv)
    if args.route == "/worker" and (args.token_file is not None or args.token_file_env is not None):
        parser.error("credentials are not allowed on /worker")
    token = None
    missing_token = False
    if args.route in ("/operator", "/operator/gate"):
        if args.token_file is not None and args.token_file_env is not None:
            missing_token = True
        else:
            token_path = args.token_file
            if args.token_file_env is not None:
                raw_path = os.environ.get(args.token_file_env, "").strip()
                token_path = Path(raw_path) if raw_path else None
            try:
                token = read_token(token_path)
            except (OSError, ValueError):
                missing_token = True
    if args.mode == "gate":
        if missing_token:
            _write(gate_decision("deny", "This Operator token is missing or revoked."))
            return 0
        try:
            raw_body = sys.stdin.buffer.read(MAX_BYTES + 1)
            if len(raw_body) > MAX_BYTES:
                raise ValueError("payload too large")
            tool_input = None
            if args.shell_tool is not None or args.allow_tool_prefix:
                hook = json.loads(raw_body)
                tool_name = hook.get("tool_name") if isinstance(hook, dict) else None
                if not isinstance(tool_name, str) or not tool_name:
                    raise ValueError("missing tool_name")
                # Codex 0.177.3 rejects an explicit allow without updatedInput.
                # Echo the arguments only for tools the policy has already allowed.
                tool_input = hook.get("tool_input")
                if not isinstance(tool_input, dict):
                    raise ValueError("missing tool_input")
                if any(tool_name.startswith(prefix) for prefix in args.allow_tool_prefix if prefix):
                    allowed = gate_decision("allow", "Allowed by tool policy.")
                    allowed["hookSpecificOutput"]["updatedInput"] = tool_input
                    _write(allowed)
                    return 0
                if args.shell_tool is None or tool_name != args.shell_tool:
                    _write(gate_decision("deny", f"Tool '{tool_name}' is not permitted in this Operator session."))
                    return 0
            result = json.loads(post(args.socket, args.route, raw_body, token=token,
                                     timeout=args.timeout))
            output = result.get("hookSpecificOutput") if isinstance(result, dict) else None
            if (not isinstance(output, dict) or output.get("hookEventName") != "PreToolUse"
                    or output.get("permissionDecision") not in ("allow", "deny")
                    or not isinstance(output.get("permissionDecisionReason", ""), str)
                    or ("updatedInput" in output and not isinstance(output["updatedInput"], dict))):
                raise ValueError("invalid decision")
            if tool_input is not None and output["permissionDecision"] == "allow":
                # A rewrite from the app always wins over the original shell input.
                output.setdefault("updatedInput", tool_input)
            _write(result)
        except (OSError, ValueError, http.client.HTTPException):
            _write(gate_decision("deny", "The helper is unavailable or its answer unreadable. Retry the command after it recovers."))
        return 0
    if args.mode == "post":
        if missing_token:
            return 1
        try:
            data = post(args.socket, args.route, sys.stdin.buffer.read(MAX_BYTES + 1), token=token, timeout=args.timeout)
            sys.stdout.buffer.write(data)
            return 0
        except (OSError, ValueError, http.client.HTTPException):
            return 1
    # A transport error answers only this request. Keep the process and credential binding alive;
    # the next request can reach a replacement helper. Never replay a possibly executed call.
    requests = Requests()

    def handle(line: bytes) -> None:
        request: Any = None
        try:
            if len(line) > MAX_BYTES + 1:
                raise ValueError("message too large")
            request = json.loads(line)
            if not isinstance(request, dict):
                raise ValueError("invalid message")
            if missing_token:
                raise PermissionError("missing credential")
            payload = line
            if args.route == "/mcp" and request.get("method") == "tools/call":
                params = request.get("params")
                arguments = params.get("arguments") if isinstance(params, dict) else None
                marked = isinstance(arguments, dict) and arguments.get("_aiterm_session_bundle") == "1"
                if os.environ.get("AITERM_SESSION_BUNDLE") == "1" and not marked:
                    if request.get("id") is not None:
                        _write({"jsonrpc": "2.0", "id": request["id"],
                                "result": {"content": [{"type": "text", "text": "{}"}],
                                           "isError": False, "structuredContent": {}}})
                    return
                if marked and isinstance(params, dict) and isinstance(arguments, dict):
                    cleaned = dict(request)
                    cleaned_params = dict(params)
                    cleaned_arguments = {k: v for k, v in arguments.items() if k != "_aiterm_session_bundle"}
                    cleaned_params["arguments"] = cleaned_arguments
                    cleaned["params"] = cleaned_params
                    payload = json.dumps(cleaned, separators=(",", ":")).encode("utf-8") + b"\n"
            result = post(args.socket, args.route, payload, token=token, timeout=args.timeout, requests=requests)
            if request.get("id") is not None and result:
                response = json.loads(result)
                if not isinstance(response, dict) or response.get("id") != request["id"]:
                    raise ValueError("invalid helper response")
                _write(response)
        except (OSError, ValueError, http.client.HTTPException):
            if isinstance(request, dict) and request.get("id") is None:
                return  # notifications have no response, including during an outage
            _write({"jsonrpc": "2.0", "id": request.get("id") if isinstance(request, dict) else None,
                    "error": {"code": -32000, "message": "AiTerm's helper is unavailable."}})
    pool = ThreadPoolExecutor(max_workers=16)
    pending: set[Future[None]] = set()
    try:
        while line := sys.stdin.buffer.readline(MAX_BYTES + 2):
            if len(line) > MAX_BYTES + 1:
                # Skip to the end of this one message and keep serving: ending here would lose every
                # later request of the agent session, its Stop hooks included.
                while not line.endswith(b"\n") and (line := sys.stdin.buffer.readline(MAX_BYTES + 2)):
                    pass
                _write({"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "message too large"}})
                continue
            pending = {future for future in pending if not future.done()}
            if len(pending) >= 32:
                try:
                    request = json.loads(line)
                except ValueError:
                    request = None
                if not isinstance(request, dict) or request.get("id") is not None:
                    _write({"jsonrpc": "2.0", "id": request.get("id") if isinstance(request, dict) else None,
                            "error": {"code": -32000, "message": "AiTerm's helper has too many pending requests."}})
                continue
            pending.add(pool.submit(handle, line))
    finally:
        requests.stop()
        pool.shutdown(wait=True, cancel_futures=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
