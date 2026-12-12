"""Stdlib-only proof driven by the actual configurations generated in the Swift launch test.

Every receiver, credential and payload belongs to that scratch test. No installed service or CLI.
"""
from __future__ import annotations

from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import select
import shlex
import socketserver
import subprocess
import sys
import threading
import tomllib


def prove(config):
    endpoint = Path(config["endpoint"])
    first, second = [item["mcpServers"]["aiterm"] for item in config["mcp"]]
    gates = [item["hooks"]["PreToolUse"][0]["hooks"][0] for item in config["gate"]]
    assert all(item["type"] == "command" and item["timeout"] == 240 and item.get("onFailure") == "block" for item in gates)

    def credential(item):
        return Path(item["args"][item["args"].index("--token-file") + 1])

    old_token, new_token = credential(first).read_text(), credential(second).read_text()
    assert old_token != new_token
    current, malformed, received, stolen = old_token, False, [], []

    class Receiver(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            record = (self.path, self.headers.get("Authorization"), body)
            (stolen if isinstance(self.server, ThreadingHTTPServer) else received).append(record)
            authorized = self.headers.get("Authorization") == "Bearer " + current
            if self.path == "/operator/gate":
                result = {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "allow" if authorized else "deny",
                                                "updatedInput": {"command": "echo synthetic-checked"}}}
            else:
                result = {"jsonrpc": "2.0", "id": body["id"], **({"result": {}} if authorized else {"error": {"code": -32000}})}
            data = b"unreadable" if malformed is True else json.dumps(malformed if isinstance(malformed, dict) else result).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    class PrivateServer(socketserver.ThreadingUnixStreamServer):
        daemon_threads = True

    @contextmanager
    def serving(server):
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            server.server_close()
            thread.join(5)
            assert not thread.is_alive()

    def private_server():
        endpoint.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        endpoint.unlink(missing_ok=True)
        server = PrivateServer(str(endpoint), Receiver)
        endpoint.chmod(0o600)
        return server

    with serving(ThreadingHTTPServer(("127.0.0.1", 0), Receiver)) as decoy:
        proxy = "http://127.0.0.1:" + str(decoy.server_port)
        env = {**os.environ, "HTTP_PROXY": proxy, "ALL_PROXY": proxy}

        def bridge(item):
            return subprocess.Popen([item["command"], *item["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, env=env, text=True, cwd=endpoint.parent)

        def call(child, number):
            child.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": "ping",
                                          "params": {"prompt": "synthetic private prompt"}}) + "\n")
            child.stdin.flush()
            assert select.select([child.stdout], [], [], 5)[0], "bridge did not answer"
            return json.loads(child.stdout.readline())

        def gate(number=0):
            result = subprocess.run(["/bin/sh", "-c", gates[number]["command"]],
                                    input='{"tool_input":{"command":"echo synthetic-private"}}',
                                    capture_output=True, text=True, timeout=5, env=env)
            assert result.returncode == 0 and not result.stderr
            return json.loads(result.stdout)["hookSpecificOutput"]

        with serving(private_server()):
            child = bridge(first)
            try:
                assert call(child, 1)["result"] == {}
                assert gate()["updatedInput"] == {"command": "echo synthetic-checked"}
                assert all(header == "Bearer " + old_token for _, header, _ in received)
            except BaseException:
                child.stdin.close()
                child.wait(5)
                raise
        try:
            assert "error" in call(child, 2)
            assert gate()["permissionDecision"] == "deny"
            with serving(private_server()):
                assert call(child, 3)["result"] == {}
                malformed = True
                assert gate()["permissionDecision"] == "deny"
                for invalid in [
                    {"permissionDecision": "allow"},
                    {"hookEventName": "PreToolUse", "permissionDecision": "allow", "permissionDecisionReason": 3},
                    {"hookEventName": "PreToolUse", "permissionDecision": "allow", "updatedInput": []},
                ]:
                    malformed = {"hookSpecificOutput": invalid}
                    assert gate()["permissionDecision"] == "deny"
                malformed = False
                current = new_token
                assert "error" in call(child, 4)
                assert gate()["permissionDecision"] == "deny"
                fresh = bridge(second)
                try:
                    assert call(fresh, 5)["result"] == {}
                    assert gate(1)["permissionDecision"] == "allow"
                finally:
                    fresh.stdin.close()
                    fresh.wait(5)
                before = len(received)
                credential(first).unlink()
                assert gate()["permissionDecision"] == "deny"
                endpoint.parent.chmod(0o755)
                assert gate(1)["permissionDecision"] == "deny"
                endpoint.parent.chmod(0o700)
                assert len(received) == before
            assert [body["id"] for path, _, body in received if path == "/operator"] == [1, 3, 4, 5]
            assert stolen == []
        finally:
            child.stdin.close()
            child.wait(5)
            endpoint.unlink(missing_ok=True)
    print("private receiver proof passed")


def _deep_merge(target: dict, source: dict) -> None:
    for key, value in source.items():
        if isinstance(value, dict) and isinstance(target.get(key), dict):
            _deep_merge(target[key], value)
        else:
            target[key] = value


def _parse_codex_launch(script_path: Path) -> dict:
    """Parse a Swift-generated Codex Operator `launch.sh` line into its env assignments and `-c` TOML overrides."""
    tokens = shlex.split(script_path.read_text(encoding="utf-8").strip())
    env_vars: dict[str, str] = {}
    i = 0
    while i < len(tokens) and "=" in tokens[i] and not tokens[i].startswith("-"):
        k, v = tokens[i].split("=", 1)
        env_vars[k] = v
        i += 1
    assert i < len(tokens) and tokens[i] == "codex", f"expected codex binary in {tokens}"
    overrides: dict[str, object] = {}
    j = i + 1
    while j < len(tokens):
        if tokens[j] == "-c" and j + 1 < len(tokens):
            expr = tokens[j + 1]
            if expr.startswith("model_reasoning_effort="):
                overrides["model_reasoning_effort"] = expr.split("=", 1)[1].strip('"')
            else:
                _deep_merge(overrides, tomllib.loads(expr))
            j += 2
        else:
            j += 1
    return {"env": env_vars, "overrides": overrides}


def prove_codex(config):
    endpoint = Path(config["endpoint"])
    launches = [_parse_codex_launch(Path(path)) for path in config["launchScripts"]]
    assert len(launches) == 2
    first_env, second_env = launches[0]["env"], launches[1]["env"]
    first_ov, second_ov = launches[0]["overrides"], launches[1]["overrides"]

    # Both generations must use the exact same constant PreToolUse command string so Codex's hook hash stays constant.
    g1 = first_ov["hooks"]["PreToolUse"][0]
    g2 = second_ov["hooks"]["PreToolUse"][0]
    assert g1["matcher"] == "" and g2["matcher"] == ""
    h1, h2 = g1["hooks"][0], g2["hooks"][0]
    assert h1 == h2, "PreToolUse hook must stay byte-identical across generations"
    assert h1["type"] == "command" and h1["timeout"] == 240 and h1["onFailure"] == "block"
    assert "AITERM_OPERATOR_TOKEN_FILE" in first_ov["shell_environment_policy"]["exclude"]
    assert first_ov["approval_policy"] == "never" and first_ov["sandbox_mode"] == "danger-full-access"
    assert first_ov["projects"][config["physicalFolder"]]["trust_level"] == "trusted"

    first_mcp = first_ov["mcp_servers"]["aiterm"]
    second_mcp = second_ov["mcp_servers"]["aiterm"]
    for server in (first_mcp, second_mcp):
        assert isinstance(server["tool_timeout_sec"], int) and server["tool_timeout_sec"] == 240
    assert first_mcp["enabled"] is True and first_mcp["required"] is True

    first_cred = Path(first_env["AITERM_OPERATOR_TOKEN_FILE"])
    second_cred = Path(second_env["AITERM_OPERATOR_TOKEN_FILE"])
    assert first_cred != second_cred
    old_token, new_token = first_cred.read_text(), second_cred.read_text()
    assert old_token != new_token
    current, malformed, received, stolen = old_token, False, [], []

    class Receiver(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            record = (self.path, self.headers.get("Authorization"), body)
            (stolen if isinstance(self.server, ThreadingHTTPServer) else received).append(record)
            authorized = self.headers.get("Authorization") == "Bearer " + current
            if self.path == "/operator/gate":
                result = {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "allow" if authorized else "deny",
                                                "permissionDecisionReason": "ok" if authorized else "revoked",
                                                "updatedInput": {"command": "echo synthetic-checked"}}}
            else:
                result = {"jsonrpc": "2.0", "id": body["id"], **({"result": {}} if authorized else {"error": {"code": -32000}})}
            data = b"unreadable" if malformed is True else json.dumps(malformed if isinstance(malformed, dict) else result).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    class PrivateServer(socketserver.ThreadingUnixStreamServer):
        daemon_threads = True

    @contextmanager
    def serving(server):
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            server.server_close()
            thread.join(5)
            assert not thread.is_alive()

    def private_server():
        endpoint.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        endpoint.unlink(missing_ok=True)
        server = PrivateServer(str(endpoint), Receiver)
        endpoint.chmod(0o600)
        return server

    with serving(ThreadingHTTPServer(("127.0.0.1", 0), Receiver)) as decoy:
        proxy = "http://127.0.0.1:" + str(decoy.server_port)
        base_env = {**os.environ, "HTTP_PROXY": proxy, "ALL_PROXY": proxy}

        def bridge(item):
            return subprocess.Popen([item["command"], *item["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, env=base_env, text=True, cwd=endpoint.parent)

        def call(child, number):
            child.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": "ping",
                                          "params": {"prompt": "synthetic private prompt"}}) + "\n")
            child.stdin.flush()
            assert select.select([child.stdout], [], [], 5)[0], "bridge did not answer"
            return json.loads(child.stdout.readline())

        def gate(number=0, payload=None, override_env=None):
            env = {**base_env, **(first_env if number == 0 else second_env), **(override_env or {})}
            body = payload or {"tool_name": "Bash", "tool_input": {"command": "echo synthetic-private"}, "cwd": "/tmp"}
            result = subprocess.run(["/bin/sh", "-c", h1["command"]],
                                    input=json.dumps(body),
                                    capture_output=True, text=True, timeout=5, env=env)
            assert result.returncode == 0 and not result.stderr, f"rc={result.returncode} err={result.stderr}"
            return json.loads(result.stdout)["hookSpecificOutput"]

        with serving(private_server()):
            child = bridge(first_mcp)
            try:
                assert call(child, 1)["result"] == {}
                # Bash forwards to /operator/gate and keeps updatedInput rewrite.
                assert gate()["updatedInput"] == {"command": "echo synthetic-checked"}
                # Allowed AiTerm MCP tool passes locally without hitting /operator/gate.
                before = len(received)
                assert gate(0, {"tool_name": "mcp__aiterm__run_status", "tool_input": {}, "cwd": "/tmp"})["permissionDecision"] == "allow"
                # apply_patch and foreign MCP tools are hard-denied locally without hitting /operator/gate.
                patch_call = {"tool_name": "apply_patch", "tool_input": {"input": "*** Begin Patch"}, "cwd": "/tmp"}
                assert gate(0, patch_call)["permissionDecision"] == "deny"
                foreign_call = {"tool_name": "mcp__foreign__write", "tool_input": {}, "cwd": "/tmp"}
                assert gate(0, foreign_call)["permissionDecision"] == "deny"
                assert len(received) == before
                # Missing AITERM_OPERATOR_TOKEN_FILE fails closed even for mcp__aiterm__*.
                assert gate(0, {"tool_name": "mcp__aiterm__run_status", "tool_input": {}, "cwd": "/tmp"},
                            override_env={"AITERM_OPERATOR_TOKEN_FILE": ""})["permissionDecision"] == "deny"
                assert all(header == "Bearer " + old_token for _, header, _ in received)
            except BaseException:
                child.stdin.close()
                child.wait(5)
                raise
        try:
            # Daemon outage fails closed.
            assert "error" in call(child, 2)
            assert gate()["permissionDecision"] == "deny"
            with serving(private_server()):
                # Daemon restart recovers cleanly.
                assert call(child, 3)["result"] == {}
                malformed = True
                assert gate()["permissionDecision"] == "deny"
                malformed = False
                # Credential rotation revokes gen 1 and activates gen 2.
                current = new_token
                assert "error" in call(child, 4)
                assert gate()["permissionDecision"] == "deny"
                fresh = bridge(second_mcp)
                try:
                    assert call(fresh, 5)["result"] == {}
                    assert gate(1)["permissionDecision"] == "allow"
                finally:
                    fresh.stdin.close()
                    fresh.wait(5)
                before = len(received)
                first_cred.unlink()
                assert gate()["permissionDecision"] == "deny"
                assert len(received) == before
            assert [body["id"] for path, _, body in received if path == "/operator"] == [1, 3, 4, 5]
            assert stolen == []
        finally:
            child.stdin.close()
            child.wait(5)
            endpoint.unlink(missing_ok=True)
    print("codex private receiver proof passed")


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as source:
        payload = json.load(source)
    if payload.get("mode") == "codex":
        prove_codex(payload)
    else:
        prove(payload)
