"""The extension installed into PI, run under Node against a fake PI (`pi_extension_driver.mjs`).

A session another extension runs inside PI's process loads every extension too, with the tab's
`ITERM_SESSION_ID` but no UI: only the session the user drives reports.
"""
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
EXTENSION = HERE.parents[1] / "hooks" / "pi-aiterm-status.ts"
PLACEHOLDER = "__AITERM_HOOK_SOCKET__"
SESSION_BUNDLE_PLACEHOLDER = "__AITERM_SESSION_BUNDLE__"
NODE = shutil.which("node")


def _strips_types(node: str) -> bool:
    # Node runs a `.ts` file without flags from 23.6.
    version = subprocess.run([node, "--version"], capture_output=True, text=True).stdout
    match = re.match(r"v(\d+)\.(\d+)", version)
    return match is not None and (int(match[1]), int(match[2])) >= (23, 6)


pytestmark = pytest.mark.skipif(not NODE or not _strips_types(NODE), reason="needs Node 23.6+")


@pytest.fixture(scope="module")
def phases(tmp_path_factory):
    # What PiDriver installs: the bundled file with its private socket in place of the placeholder.
    folder = tmp_path_factory.mktemp("pi")
    installed = folder / "aiterm-status.ts"
    session_installed = folder / "aiterm-status-session.ts"
    source = EXTENSION.read_text()
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="pi") as root:
        endpoint = str(Path(root) / "private/hooks.sock")
        installed.write_text(
            source.replace(PLACEHOLDER, json.dumps(endpoint)).replace(SESSION_BUNDLE_PLACEHOLDER, "false")
        )
        session_installed.write_text(
            source.replace(PLACEHOLDER, json.dumps(endpoint)).replace(SESSION_BUNDLE_PLACEHOLDER, "true")
        )
        out = subprocess.run([NODE, str(HERE / "pi_extension_driver.mjs"), str(installed), endpoint, str(session_installed)],
                             capture_output=True, text=True, timeout=25, check=True)
    return json.loads(out.stdout)


def _events(posts):
    return [(p["hook_event_name"], p["session_id"], p.get("agent_id")) for p in posts]


def test_a_child_session_reports_nothing(phases):
    assert _events(phases["startup"]) == [("session_start", "root", None), ("agent_start", "root", None)]


def test_every_working_post_names_its_run_and_what_started_it(phases):
    started, turned, settled, extension = phases["runs"]
    assert (started["run_by"], started["prompt"]) == ("prompt", "Fix the total")
    assert (turned["run_id"], turned["run_by"]) == (started["run_id"], "prompt") and "run_id" not in settled
    assert (extension["run_by"], extension["prompt"]) == ("extension", None) and extension["run_id"] != started["run_id"]


def test_a_subagent_packages_bus_announcements_are_not_relayed(phases):
    assert phases["bus"] == []


def test_a_post_carries_the_sessions_metadata(phases):
    first = phases["startup"][0]
    assert (first["cwd"], first["model"], first["reasoning"], first["context_percent"]) == (
        "/wt", "openai/model-x", "high", 12)


def test_the_codex_providers_rate_limits_are_relayed_for_codex_and_nothing_else_of_the_stream(phases):
    assert [(p["hook_event_name"], p["vendor"], p["rate_limits"]["primary"]["used_percent"]) for p in phases["stream"]] == [
        ("rate_limits", "codex", 12)]


def test_turn_end_refreshes_the_roots_context_without_reporting_children(phases):
    assert _events(phases["turn_end"]) == [("turn_end", "root", None)]
    assert phases["turn_end"][0]["context_percent"] == 37


def test_posts_leave_in_the_order_pi_raised_them_however_slow_one_is(phases):
    # Sent at once, the settle would reach the daemon first and leave the row spinning.
    assert _events(phases["in_order"]) == [("turn_start", "root", None), ("agent_settled", "root", None)]


def test_session_start_forwards_why_the_session_started(phases):
    assert phases["startup"][0]["reason"] == "startup"
    assert all("reason" not in post for post in phases["startup"][1:])


def test_a_stale_context_is_dropped_rather_than_thrown(phases):
    assert phases["stale"] == []


def test_every_report_goes_to_the_private_receiver(phases):
    paths = {post["_path"] for phase in ("startup", "turn_end", "stream") for post in phases[phase]}
    assert paths == {"/hook/pi"}


def test_a_loaded_extension_reconnects_and_refuses_unsafe_receivers(phases):
    assert _events(phases["restarted"]) == [("agent_start", "root", None)]
    assert _events(phases["restored"]) == [("agent_start", "root", None)]
    for name in ("missing", "unsafe_directory", "unsafe_socket", "unsafe_link", "stolen"):
        assert phases[name] == []


def test_the_bundled_extension_names_the_socket_only_as_the_placeholder():
    assert EXTENSION.read_text().count(PLACEHOLDER) == 1
    assert EXTENSION.read_text().count(SESSION_BUNDLE_PLACEHOLDER) == 1
    assert "47821" not in EXTENSION.read_text()


def test_global_extension_yields_under_session_bundle_while_session_extension_survives_reload(phases):
    assert phases["global_suppressed"] == []
    assert _events(phases["session_bundle"]) == [("agent_start", "root", None)]
    assert _events(phases["session_reload"]) == [("agent_start", "root", None)]


def test_handlers_do_not_hand_pi_the_network_promise(phases):
    # Against a daemon that never answers, each of the eleven handlers returned at once.
    assert phases["returned"] == ["nothing"] * 11


def test_the_driver_test_still_gets_the_promise_it_waits_on(phases):
    assert phases["returned_under_test"] == ["pending"]
