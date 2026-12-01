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
import socketserver
import subprocess
import sys
import threading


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


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as source:
        prove(json.load(source))
