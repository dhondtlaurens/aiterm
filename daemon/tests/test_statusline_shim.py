"""The shim installed as Claude Code's `statusLine` command.

The callback forwards usage silently unless the user already has a custom status line.
These tests run the real script and capture both its output and the daemon payload. The shim
posts to the port ClaudeDriver records in `hook-port`, which here is the test server's, so nothing
reaches a daemon that happens to be running on the app's own.
"""
import json
import os
import subprocess
import time
from pathlib import Path

import pytest

from tests.conftest import posted_before_a_last_post

SHIM = Path(__file__).resolve().parents[2] / "hooks" / "claude-statusline-shim.sh"
PAYLOAD = {
    "model": {"id": "claude-opus-5", "display_name": "Opus 5"},
    "rate_limits": {"five_hour": {"used_percentage": 23.4, "resets_at": 1790000000}},
}


@pytest.fixture
def home(private_daemon):
    return private_daemon.home


def environment(home):
    return {"HOME": str(home), "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"}


def run_shim(home, payload=PAYLOAD):
    return subprocess.run([str(SHIM)], input=json.dumps(payload), capture_output=True, text=True, env=environment(home))


def run_shim_to_the_end(home):
    """run_shim, then waits for what the shim left running too: the post it fires into the
    background, had it started one. The shim runs in a process group of its own, which a
    background job without job control stays in, so the group is gone once the post has ended."""
    shim = subprocess.Popen([str(SHIM)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, env=environment(home), start_new_session=True)
    stdout, stderr = shim.communicate(json.dumps(PAYLOAD), timeout=10)
    deadline = time.monotonic() + 10
    while True:
        try:
            os.killpg(shim.pid, 0)
        except ProcessLookupError:
            break
        assert time.monotonic() < deadline, "the shim's background job never ended"
        time.sleep(0.005)
    return subprocess.CompletedProcess(shim.args, shim.returncode, stdout, stderr)


def forwarded(private_daemon, timeout=3.0):
    """The POST is fired into the background so the status line is never held up; wait for it."""
    deadline = time.time() + timeout
    while time.time() < deadline and not private_daemon.received:
        time.sleep(0.02)
    return private_daemon.received


def support_of(home):
    return home / "Library" / "Application Support" / "AiTerm"


def test_forwards_the_payload_to_the_daemon(home, private_daemon):
    run_shim(home)
    received = forwarded(private_daemon)
    assert len(received) == 1
    path, headers, body = received[0]
    assert path == "/statusline"
    assert headers.get("X-AiTerm-Hook") == "1"
    assert body["rate_limits"]["five_hour"]["used_percentage"] == 23.4


def test_without_a_custom_statusline_is_silent_and_still_forwards(home, private_daemon):
    result = run_shim(home)
    assert result.returncode == 0
    assert result.stdout == ""
    assert result.stderr == ""
    assert forwarded(private_daemon)


def test_preserves_custom_statusline_and_forwards_the_same_payload(home, private_daemon):
    original = home / "mine.sh"
    original.write_text("#!/bin/sh\ncat > \"$HOME/original-input.json\"\necho 'my own status line'\n")
    original.chmod(0o755)
    (support_of(home) / "statusline-original.cmd").write_text(str(original))
    result = run_shim(home)
    assert result.returncode == 0
    assert result.stdout.strip() == "my own status line"
    assert json.loads((home / "original-input.json").read_text()) == PAYLOAD
    assert forwarded(private_daemon)[0][2] == PAYLOAD


def test_posts_to_whatever_port_the_file_names_and_to_no_other(home, private_daemon):
    # The file is the only place the shim learns the port: one with no port in it posts nowhere,
    # and still shows the user's own status line.
    private_daemon.socket_path.unlink()
    original = home / "mine.sh"
    original.write_text("#!/bin/sh\ncat >/dev/null\necho 'my own status line'\n")
    original.chmod(0o755)
    (support_of(home) / "statusline-original.cmd").write_text(str(original))
    result = run_shim_to_the_end(home)
    assert (result.returncode, result.stdout.strip(), result.stderr) == (0, "my own status line", "")
    assert posted_before_a_last_post(private_daemon) == []


def test_an_unreadable_port_file_is_silent(home, private_daemon):
    private_daemon.socket_path.chmod(0o666)
    result = run_shim_to_the_end(home)
    assert (result.returncode, result.stdout, result.stderr) == (0, "", "")
    assert posted_before_a_last_post(private_daemon) == []


def test_runs_the_original_command_through_sh_without_reading_zshenv(home, private_daemon):
    # `#!/bin/zsh -f` and `sh -c`: the user's ~/.zshenv is never sourced on a tick, by the shim or
    # by the command it runs.
    (home / ".zshenv").write_text("echo zshenv-ran >&2\n")
    (support_of(home) / "statusline-original.cmd").write_text("cat >/dev/null; printf 'mine'")
    result = run_shim(home)
    assert (result.stdout, result.stderr) == ("mine", "")
    assert forwarded(private_daemon)


def test_unreadable_original_is_silent_and_still_delivers(home, private_daemon):
    original = support_of(home) / "statusline-original.cmd"
    original.write_text("echo should-not-run")
    original.chmod(0o000)
    result = run_shim(home)
    assert (result.returncode, result.stdout, result.stderr) == (0, "", "")
    assert forwarded(private_daemon)


@pytest.mark.parametrize("part", ["root", "runtime", "socket"])
def test_symlinked_trust_boundary_sends_nothing(home, private_daemon, part):
    path = {"root": support_of(home), "runtime": private_daemon.socket_path.parent,
            "socket": private_daemon.socket_path}[part]
    moved = path.with_name(path.name + "-original")
    path.rename(moved)
    path.symlink_to(moved)
    try:
        result = run_shim_to_the_end(home)
        assert (result.returncode, result.stdout, result.stderr) == (0, "", "")
        assert private_daemon.received == []
    finally:
        path.unlink()
        moved.rename(path)


@pytest.mark.parametrize("mode", [0o755, 0o777])
def test_unsafe_runtime_posts_nothing_and_still_runs_the_original(home, private_daemon, mode):
    private_daemon.socket_path.parent.chmod(mode)
    (support_of(home) / "statusline-original.cmd").write_text("cat >/dev/null; printf 'mine'")
    result = run_shim_to_the_end(home)
    assert (result.returncode, result.stdout.strip(), result.stderr) == (0, "mine", "")
    assert posted_before_a_last_post(private_daemon) == []
