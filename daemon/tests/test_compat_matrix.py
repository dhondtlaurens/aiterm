"""The capability matrix (tools/compat_matrix.py): each cell's verdict from what a compatibility run
did, whether the run finished, and the CLIs it verifies. No CLI runs here."""
from __future__ import annotations

import asyncio
import json
import os
import subprocess
import time

import pytest

from tools import compat_capture, compat_matrix as cm
from tools.compat_matrix import Evidence

MANIFEST = {
    "vocabulary": {"state.done": "", "usage.limits": "", "state.error": "", "delivery.paste": "", "delivery.submit": ""},
    "capabilities": {
        agent: {"state.done": {"support": "native", "via": ""}, "usage.limits": {"support": "native", "via": ""},
                "state.error": {"support": "unsupported" if agent != "claude" else "native", "via": "",
                                **({"untested": "cannot be provoked cheaply"} if agent == "claude" else {})},
                "delivery.paste": {"support": "native", "via": ""}, "delivery.submit": {"support": "native", "via": ""}}
        for agent in ("claude", "codex", "agy", "pi")},
}
VERSIONS = {"claude": "2.1.0", "codex": "0.1.0"}
PASSED = {"claude": None, "codex": None}


def judged(evidence, problems=(), captures=PASSED, **kwargs):
    return cm.judge(MANIFEST, ("claude", "codex"), VERSIONS, evidence, problems, captures=captures, **kwargs)


def verdict(matrix, agent, cap):
    return matrix.rows[agent][cap].verdict


def test_a_cell_passes_fails_or_is_untested_by_what_judged_it():
    matrix = judged([Evidence("claude", "state.done", "a", "passed"), Evidence("claude", "state.done", "b", "passed"),
                     Evidence("codex", "state.done", "a", "passed"), Evidence("codex", "state.done", "b", "failed")])
    assert verdict(matrix, "claude", "state.done") == "pass"
    assert verdict(matrix, "codex", "state.done") == "fail"
    assert matrix.rows["codex"]["state.done"].failed == ["b"]
    assert verdict(matrix, "claude", "usage.limits") == "untested"


def test_an_unsupported_cell_is_unsupported_and_an_untested_reason_is_kept():
    matrix = judged([])
    assert verdict(matrix, "codex", "state.error") == "unsupported"
    assert verdict(matrix, "claude", "state.error") == "untested"
    assert matrix.rows["claude"]["state.error"].reason == "cannot be provoked cheaply"


def test_a_skipped_test_reads_as_untested_and_a_secondary_capability_only_as_a_note():
    matrix = judged([Evidence("claude", "usage.limits", "weekly", "skipped"),
                     Evidence("claude", "state.done", "many", "failed", primary=False)])
    assert verdict(matrix, "claude", "usage.limits") == "untested"
    assert verdict(matrix, "claude", "state.done") == "untested"
    assert matrix.rows["claude"]["state.done"].notes == ["many"]


def test_a_capture_that_failed_or_is_missing_makes_every_contract_cell_stale_but_not_the_delivery_checks():
    evidence = [Evidence("codex", "state.done", "a", "passed"), Evidence("codex", "delivery.paste", "delivery check", "passed")]
    matrix = judged(evidence, captures={"claude": "no capture of 2.1.0", "codex": "its capture of 0.1.0 failed at capture"})
    assert verdict(matrix, "codex", "state.done") == "stale"
    assert verdict(matrix, "codex", "usage.limits") == "stale"
    assert verdict(matrix, "codex", "state.error") == "unsupported"
    assert verdict(matrix, "codex", "delivery.paste") == "pass"
    assert verdict(matrix, "codex", "capture") == "fail"
    assert matrix.stale == {"claude": "no capture of 2.1.0", "codex": "its capture of 0.1.0 failed at capture"}
    assert not matrix.verified("codex") and not matrix.verified("claude")


def test_a_capture_turn_that_failed_this_run_fails_its_cell_while_the_rest_reads_stale():
    log = turn_log(["plain", "subagent"], passed=["plain"], failed="subagent")
    record = compat_capture.capture_outcome("0.1.0", log, error="no turn end")
    evidence = cm.turn_evidence("codex", record, "0.1.0") + [Evidence("codex", "usage.limits", "t", "failed")]
    matrix = judged(evidence, captures={"claude": None, "codex": cm.capture_problem(record, "0.1.0")})
    assert verdict(matrix, "codex", "state.done") == "stale"
    assert verdict(matrix, "codex", "usage.limits") == "stale"
    manifest = MANIFEST | {"vocabulary": MANIFEST["vocabulary"] | {"children.subagents": ""},
                           "capabilities": {agent: cells | {"children.subagents": {"support": "native", "via": ""}}
                                            for agent, cells in MANIFEST["capabilities"].items()}}
    matrix = cm.judge(manifest, ("codex",), VERSIONS, evidence, captures={"codex": cm.capture_problem(record, "0.1.0")})
    assert verdict(matrix, "codex", "children.subagents") == "fail"
    assert "codex · children.subagents · fail · capture turn subagent" in cm.table(matrix)


def test_capture_problem_names_a_failure_after_every_turn_passed():
    record = compat_capture.capture_outcome("0.1.0", turn_log(["plain"], passed=["plain"]), error="a private value reached the capture")
    assert record["turns"] == {"plain": "passed"} and record["outcome"] == "failed" and record["failedAt"] == "capture"
    assert cm.capture_problem(record, "0.1.0") == "its capture of 0.1.0 failed at capture"
    assert cm.capture_problem(record | {"outcome": "passed"}, "0.2.0") == "no capture of 0.2.0"
    assert cm.capture_problem(None, None) == "not installed"
    assert cm.capture_problem(record | {"outcome": "passed"}, "0.1.0") is None


def turn_log(turns, passed=(), failed=None):
    log = compat_capture.TurnLog()
    log.declare(turns)
    for name in passed:
        with log.turn(name):
            pass
    if failed:
        with pytest.raises(compat_capture.CaptureFailed), log.turn(failed):
            raise compat_capture.CaptureFailed("no turn end")
    return log


def test_a_failed_turn_fails_what_it_provokes_and_leaves_the_turns_after_it_not_run():
    log = turn_log(["plain", "subagent", "approval"], passed=["plain"], failed="subagent")
    record = compat_capture.capture_outcome("0.1.0", log, error="no turn end")
    assert record["turns"] == {"plain": "passed", "subagent": "failed", "approval": "not run"}
    assert record["failedAt"] == "subagent"
    evidence = cm.turn_evidence("codex", record, "0.1.0")
    assert Evidence("codex", "children.subagents", "capture turn subagent", "failed", live=True) in evidence
    assert Evidence("codex", "state.done", "capture turn plain", "passed", live=True) in evidence
    assert not [item for item in evidence if item.cap == "state.needs-input"]


def test_an_undeclared_turn_is_refused():
    log = compat_capture.TurnLog()
    log.declare(["plain"])
    with pytest.raises(ValueError), log.turn("plian"):
        pass


def test_every_turn_a_capture_names_provokes_known_capabilities():
    manifest = json.loads((compat_capture.COMPAT / "capabilities.json").read_text())
    for agent in compat_capture.AGENTS:
        for turn in json.loads((compat_capture.CAPTURES / agent / "capture.json").read_text())["turns"]:
            assert turn in cm.TURN_CAPABILITIES, f"{agent}'s capture turn {turn!r} provokes nothing in TURN_CAPABILITIES"
    assert {cap for caps in cm.TURN_CAPABILITIES.values() for cap in caps} <= set(manifest["vocabulary"])


# -- the delivery check --------------------------------------------------------------------------------
SINCE = "2026-12-06T10:00:00Z"


def entry(**fields):
    return {"checkedAt": "2026-12-06T10:05:00Z", "version": "2.1.0", "pasteSafe": True, "submitSafe": True} | fields


def delivered(policy, state=None):
    found = cm.delivery_evidence("claude", "2.1.0", policy, SINCE, state)
    return {item.cap: (item.outcome, item.source) for item in found}


@pytest.mark.parametrize("policy, why", [
    ({}, "the delivery check wrote no verdict"),
    ({"claude": entry(checkedAt="2026-12-06T09:00:00Z")}, "the delivery check wrote no verdict this run"),
    ({"claude": entry(version="2.0.0")}, "the delivery check ran 2.0.0, not 2.1.0"),
])
def test_a_missing_old_or_other_version_delivery_verdict_fails_both_cells(policy, why):
    assert delivered(policy) == {"delivery.paste": ("failed", why), "delivery.submit": ("failed", why)}


def test_a_paste_failure_fails_only_paste():
    found = delivered({"claude": entry(pasteSafe=False, failedAt="approvalRace")})
    assert found["delivery.paste"] == ("failed", "delivery check (failed at approvalRace)")
    assert found["delivery.submit"] == ("passed", "delivery check")


def test_a_kept_delivery_pass_passes_both_cells():
    inputs = compat_capture.inputs_digest(compat_capture.DELIVERY_INPUTS, compat_capture.REPO)
    state = compat_capture.passed({}, "delivery", "claude", "2.1.0", inputs, "2026-12-01")
    assert delivered({}, state) == {"delivery.paste": ("passed", "delivery check"), "delivery.submit": ("passed", "delivery check")}


# -- whether the runners finished -------------------------------------------------------------------
def results(*outcomes, collected=None, exitstatus=0):
    found = [{"nodeid": f"t{i}", "name": f"t{i}", "agent": "claude", "caps": ["state.done"], "secondary": [], "outcome": outcome}
             for i, outcome in enumerate(outcomes)]
    return {"collected": len(found) if collected is None else collected, "exitstatus": exitstatus, "results": found}


def test_python_results_read_as_evidence():
    evidence, problems = cm.python_evidence(results("passed", "skipped"), 0)
    assert not problems
    assert [item.outcome for item in evidence] == ["passed", "skipped"]


@pytest.mark.parametrize("doc, code", [
    (None, None),
    (results("passed", collected=3), 0),
    (results("passed", exitstatus=2), 2),
    (results("passed", exitstatus=1), 1),
    (results("passed"), 1),
])
def test_a_python_run_that_stopped_short_is_incomplete(doc, code):
    assert cm.python_evidence(doc, code)[1]


def test_a_python_run_with_a_failing_test_is_complete():
    assert not cm.python_evidence(results("passed", "failed", exitstatus=1), 1)[1]


SWIFT = {"S.claudeOnly": {"agent": "claude", "caps": ["state.done"]},
         "S.each": {"agent": None, "caps": ["usage.limits"], "secondary": ["state.done"]},
         "S.agyOnly": {"agent": "agy", "caps": ["state.done"]},
         "S.some": {"agent": ["codex"], "caps": ["state.done"]}}


def xunit(path, cases):
    body = "".join(f'<testcase classname="AiTermCoreTests.S" name="{name}">{inner}</testcase>' for name, inner in cases.items())
    path.write_text(f'<?xml version="1.0"?><testsuites><testsuite name="TestResults">{body}</testsuite></testsuites>')
    return path


def test_a_swift_run_judges_its_own_agents_tests_and_fails_one_that_did_not_run(tmp_path):
    file = xunit(tmp_path / "claude.xml", {"claudeOnly()": "", "each(_:)": "<skipped/>", "agyOnly()": "<skipped/>"})
    evidence, problems = cm.swift_evidence(SWIFT, ["claude"], {"claude": file}, {"claude": 0}, None)
    assert not problems
    assert Evidence("claude", "state.done", "S.claudeOnly", "passed") in evidence
    assert Evidence("claude", "usage.limits", "S.each", "skipped") in evidence
    assert not [item for item in evidence if item.source.startswith(("S.agyOnly", "S.some"))]
    file = xunit(tmp_path / "codex.xml", {"each(_:)": '<failure message="x"/>'})
    evidence, problems = cm.swift_evidence(SWIFT, ["codex"], {"codex": file}, {"codex": 1}, None)
    assert Evidence("codex", "state.done", "S.some (did not run)", "failed") in evidence
    assert problems == ["the codex Swift contract run stopped short: S.some did not run"]
    assert Evidence("codex", "usage.limits", "S.each", "failed") in evidence


def test_a_swift_run_that_failed_with_no_failing_test_or_wrote_nothing_fresh_is_incomplete(tmp_path):
    file = xunit(tmp_path / "claude.xml", {"claudeOnly()": "", "each(_:)": ""})
    assert cm.swift_evidence(SWIFT, ["claude"], {"claude": file}, {"claude": 1}, None)[1]
    # A host that died leaves its tests out: missing tests fail their cells and do not explain the exit.
    host_died = xunit(tmp_path / "died.xml", {"claudeOnly()": ""})
    assert cm.swift_evidence(SWIFT, ["claude"], {"claude": host_died}, {"claude": 1}, None)[1]
    # So does a host that died while another finished green: a run narrowed with `--` then exits 0.
    assert cm.swift_evidence(SWIFT, ["claude"], {"claude": host_died}, {"claude": 0}, None)[1]
    assert cm.swift_evidence(SWIFT, ["claude"], {}, {}, None)[1]
    os.utime(file, (time.time() - 3600, time.time() - 3600))
    assert cm.swift_evidence(SWIFT, ["claude"], {"claude": file}, {"claude": 0}, time.time())[1]


# -- what is verified --------------------------------------------------------------------------------
def green(agent):
    return [Evidence(agent, cap, "t", "passed") for cap in ("state.done", "usage.limits", "delivery.paste", "delivery.submit")]


def test_verified_leaves_out_a_red_or_stale_cli_and_keeps_the_others(tmp_path):
    file = tmp_path / "verified.json"
    file.write_text(json.dumps({"agy": {"verified": "1.5", "version": "1.5.24", "checkedAt": "2026-11-01"}}))
    red = cm.judge(MANIFEST, ("claude", "codex"), VERSIONS, green("claude") + [Evidence("codex", "state.done", "t", "failed")],
                   captures=PASSED)
    assert cm.record_verified(red, file, "2026-12-06") == ["claude"]
    assert set(json.loads(file.read_text())) == {"agy", "claude"}
    stale = cm.judge(MANIFEST, ("codex",), VERSIONS, green("codex"), captures={"codex": "no capture of 0.1.0"})
    assert cm.record_verified(stale, file, "2026-12-06") == []
    assert "codex" not in json.loads(file.read_text())
    assert cm.summary(red) == "Verified: claude · Not verified: codex (state.done)"


def test_an_incomplete_or_judge_only_run_verifies_nothing(tmp_path):
    file = tmp_path / "verified.json"
    incomplete = cm.judge(MANIFEST, ("claude",), VERSIONS, green("claude"), ["the daemon contract suite wrote no results"],
                          captures=PASSED)
    assert cm.record_verified(incomplete, file, "2026-12-06") == [] and not file.exists()
    judge_only = cm.judge(MANIFEST, ("claude",), VERSIONS, green("claude"), judge_only=True)
    assert cm.record_verified(judge_only, file, "2026-12-06") == [] and not file.exists()


def test_a_judge_only_run_judges_neither_capture_nor_delivery_and_reads_no_staleness():
    evidence = [Evidence("claude", "state.done", "t", "passed"), Evidence("claude", "capture", "version.txt", "passed")]
    matrix = cm.judge(MANIFEST, ("claude",), VERSIONS, evidence, judge_only=True)
    assert verdict(matrix, "claude", "delivery.paste") == "not judged"
    assert verdict(matrix, "claude", "capture") == "not judged"
    assert verdict(matrix, "claude", "state.done") == "pass"
    assert not matrix.stale
    broken = cm.judge(MANIFEST, ("claude",), VERSIONS, [Evidence("claude", "capture", "version.txt", "failed")], judge_only=True)
    assert verdict(broken, "claude", "capture") == "fail"


def test_judge_only_versions_are_the_fixtures(tmp_path):
    (tmp_path / "claude").mkdir()
    (tmp_path / "claude" / "version.txt").write_text("2.1.0\n")
    assert cm.fixture_versions(("claude", "pi"), tmp_path) == {"claude": "2.1.0", "pi": None}


def test_the_matrix_round_trips_through_its_file_and_prints_failures_first(tmp_path):
    matrix = cm.judge(MANIFEST, ("claude", "codex"), VERSIONS, green("claude") + [Evidence("codex", "usage.limits", "t_quota", "failed")],
                      captures=PASSED)
    path = tmp_path / "matrix.json"
    path.write_text(json.dumps(matrix.json()))
    loaded = cm.load(path)
    assert loaded.verified("claude") and not loaded.verified("codex")
    printed = cm.table(loaded)
    assert printed.index("codex · usage.limits · fail · t_quota") < printed.index("capability ")
    assert "claude: state.error (cannot be provoked cheaply)" in printed


# -- what a capture records ------------------------------------------------------------------------
class FakeBridge:
    refuse = False

    async def connect(self):
        if FakeBridge.refuse:
            raise ConnectionRefusedError("iTerm2's Python API is off")

    async def close(self):
        pass


class FakeListener:
    home = compat_capture.REPO

    async def start(self):
        return "/socket"

    async def stop(self):
        pass


def earlier_pass(tmp_path):
    state_path = tmp_path / "state.json"
    record = {"version": "0.1.0", "outcome": "passed", "turns": {"plain": "passed"}}
    compat_capture.save_state(state_path, compat_capture.recorded({}, "codex", record))
    return state_path


@pytest.fixture
def fake_capture(monkeypatch):
    FakeBridge.refuse = False
    monkeypatch.setattr(compat_capture, "ItermBridge", FakeBridge)
    monkeypatch.setattr(compat_capture, "Live", lambda bridge: None)
    monkeypatch.setattr(compat_capture, "Listener", FakeListener)
    monkeypatch.setattr(compat_capture, "cli_version", lambda agent: "0.1.0")
    monkeypatch.setattr(compat_capture, "private_values", lambda *args: ())


def test_a_recapture_that_never_ran_leaves_no_earlier_pass_behind(tmp_path, fake_capture):
    state_path = earlier_pass(tmp_path)
    FakeBridge.refuse = True
    with pytest.raises(ConnectionRefusedError):
        asyncio.run(compat_capture.capture(("codex",), tmp_path / "fixtures", state_path, redo=frozenset({"codex"})))
    record = compat_capture.read_json(state_path).get("captures", {}).get("codex")
    assert record is None
    assert cm.capture_problem(record, "0.1.0") == "no capture of 0.1.0"


def test_an_error_after_every_turn_passed_records_a_failed_capture(tmp_path, fake_capture, monkeypatch):
    async def times_out(live, listener, endpoint, scratch, version, log):
        log.declare(["plain"])
        with log.turn("plain"):
            pass
        raise subprocess.TimeoutExpired(["codex", "exec"], 180)

    monkeypatch.setitem(compat_capture.CAPTURE, "codex", times_out)
    state_path = earlier_pass(tmp_path)
    with pytest.raises(subprocess.TimeoutExpired):
        asyncio.run(compat_capture.capture(("codex",), tmp_path / "fixtures", state_path, redo=frozenset({"codex"})))
    record = compat_capture.read_json(state_path)["captures"]["codex"]
    assert record["outcome"] == "failed" and record["failedAt"] == "capture" and record["turns"] == {"plain": "passed"}
    assert cm.capture_problem(record, "0.1.0") == "its capture of 0.1.0 failed at capture"


def test_operator_capture_turns_map_to_operator_capabilities():
    log = turn_log(["operatorTools", "operatorGate"], passed=["operatorTools"], failed="operatorGate")
    record = compat_capture.capture_outcome("0.174.0", log, error="gate failed")
    evidence = cm.turn_evidence("codex", record, "0.174.0")
    assert Evidence("codex", "operator.tools", "capture turn operatorTools", "passed", live=True) in evidence
    assert Evidence("codex", "launch.operator", "capture turn operatorTools", "passed", live=True) in evidence
    assert Evidence("codex", "operator.gate", "capture turn operatorGate", "failed", live=True) in evidence
    assert Evidence("codex", "launch.operator", "capture turn operatorGate", "failed", live=True) in evidence
