"""Exercise the bundled shell clients, with isolated intended and unrelated receivers."""
import json
from pathlib import Path
import subprocess
import os
import tomllib

import pytest


@pytest.mark.parametrize("script", ["claude-statusline-shim.sh", "agy-statusline-shim.sh"])
def test_statusline_preserves_original_with_no_private_receiver(sock_dir, script, daemon):
    home = Path(sock_dir)
    support = home / "Library/Application Support/AiTerm"
    support.mkdir(parents=True)
    # A legacy record must never select the unrelated TCP receiver.
    (support / "hook-port").write_text(str(daemon.server_port))
    suffix = "-agy" if script.startswith("agy") else ""
    (support / f"statusline-original{suffix}.cmd").write_text("cat >/dev/null; printf 'original'")
    result = subprocess.run([str(Path(__file__).parents[2] / "hooks" / script)], input=json.dumps({"prompt": "synthetic private"}),
                            capture_output=True, text=True, env={"HOME": str(home), "PATH": "/usr/bin:/bin"}, timeout=5)
    assert (result.returncode, result.stdout, result.stderr) == (0, "original", "")
    # Wait for the shell's background stdout/stderr pipeline by observing the collector barrier.
    from tests.conftest import posted_before_a_last_post
    assert posted_before_a_last_post(daemon) == []


def test_shell_sender_ignores_proxies_and_curl_configuration(private_daemon, daemon):
    endpoint = private_daemon.socket_path
    decoy = f"http://127.0.0.1:{daemon.server_port}"
    (private_daemon.home / ".curlrc").write_text(f'url = "{decoy}/stolen"\nlocation\n')
    payload = {"hook_event_name": "UserPromptSubmit", "prompt": "synthetic private prompt"}
    script = Path(__file__).parents[2] / "hooks/aiterm-hook.sh"
    result = subprocess.run([str(script), str(endpoint), "/hook/claude", "2"], input=json.dumps(payload),
                            capture_output=True, text=True, timeout=5,
                            env={"HOME": str(private_daemon.home), "PATH": "/usr/bin:/bin", "http_proxy": decoy,
                                 "HTTP_PROXY": decoy, "ALL_PROXY": decoy})
    assert result.returncode == 0 and result.stderr == ""
    assert [body for _, _, body in private_daemon.received] == [payload]
    from tests.conftest import posted_before_a_last_post
    assert posted_before_a_last_post(daemon) == []


@pytest.mark.parametrize("agent,event,route", [
    ("claude", "UserPromptSubmit", "/hook/claude"),
    ("claude", "Stop", "/hook/claude"),
    ("claude", "StopFailure", "/hook/claude"),
    ("claude", "SubagentStop", "/hook/claude"),
    ("codex", "UserPromptSubmit", "/hook/codex"),
    ("agy", "PreInvocation", "/hook/agy"),
    ("agy", "Stop", "/hook/agy"),
])
def test_generated_agent_commands_reach_only_the_private_receiver(private_daemon, daemon, agent, event, route):
    from tools.compat_capture import driver_template
    root = Path(__file__).parents[2]
    name = {"claude": "claude-settings.json", "codex": "codex-hooks.toml", "agy": "agy-hooks.json"}[agent]
    template = driver_template((root / "compat/drivers" / name).read_text(), str(private_daemon.socket_path))
    if agent == "codex":
        command = tomllib.loads(template)["hooks"][event][0]["hooks"][0]["command"]
    elif agent == "agy":
        command = json.loads(template)["aiterm"][event][0]["command"]
    else:
        command = json.loads(template)["hooks"][event][0]["hooks"][0]["command"]
    removed = private_daemon.home / "removed-project"
    removed.mkdir()
    removed.rmdir()
    payload = {"hook_event_name": event, "cwd": str(removed), "prompt": "synthetic private prompt"}
    decoy = f"http://127.0.0.1:{daemon.server_port}"
    result = subprocess.run(["/bin/sh", "-c", command], input=json.dumps(payload), capture_output=True, text=True, timeout=5,
                            cwd=private_daemon.home,  # supported Claude fallback, not a live vendor claim
                            env={**os.environ, "ITERM_SESSION_ID": "w0t0p0:synthetic", "http_proxy": decoy, "ALL_PROXY": decoy})
    assert result.returncode == 0 and result.stderr == ""
    [(path, headers, body)] = private_daemon.received
    assert (path, body) == (route, payload)
    assert headers["X-AiTerm-iTerm-Session"] == "w0t0p0:synthetic"
    if agent == "agy":
        assert result.stdout == "{}"
    from tests.conftest import posted_before_a_last_post
    assert posted_before_a_last_post(daemon) == []


def test_antigravity_always_answers_empty_json_even_if_its_adapter_cannot_start(private_daemon):
    from tools.compat_capture import driver_template
    root = Path(__file__).parents[2]
    template = driver_template((root / "compat/drivers/agy-hooks.json").read_text(), str(private_daemon.socket_path))
    command = json.loads(template)["aiterm"]["Stop"][0]["command"]
    command = command.replace(str(root / "hooks/aiterm-hook.sh"), "/missing/aiterm-hook.sh")
    result = subprocess.run(["/bin/sh", "-c", command], input='{"prompt":"synthetic private"}',
                            capture_output=True, text=True, timeout=5)
    assert (result.returncode, result.stdout, result.stderr) == (0, "{}", "")
    assert private_daemon.received == []


def test_global_hook_script_yields_under_session_bundle_while_session_hook_still_posts(private_daemon):
    endpoint = private_daemon.socket_path
    script = Path(__file__).parents[2] / "hooks/aiterm-hook.sh"
    payload = {"hook_event_name": "Stop", "prompt": "synthetic private"}
    env = {"HOME": str(private_daemon.home), "PATH": "/usr/bin:/bin", "AITERM_SESSION_BUNDLE": "1"}

    suppressed = subprocess.run([str(script), str(endpoint), "/hook/claude", "2"], input=json.dumps(payload),
                                capture_output=True, text=True, timeout=5, env=env)
    assert (suppressed.returncode, suppressed.stderr) == (0, "")
    assert private_daemon.received == []

    session = subprocess.run([str(script), str(endpoint), "/hook/claude", "2", "session"], input=json.dumps(payload),
                             capture_output=True, text=True, timeout=5, env=env)
    assert (session.returncode, session.stderr) == (0, "")
    assert [body for _, _, body in private_daemon.received] == [payload]
