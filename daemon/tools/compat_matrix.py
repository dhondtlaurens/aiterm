# daemon/tools/compat_matrix.py
"""The capability matrix (docs/testing.md, "The capability matrix"): one verdict per harness and
capability of compat/capabilities.json, from everything a compatibility run did, and the CLIs it
verifies. `scripts/compat-check.sh` runs it after the contract suites:

    .venv/bin/python -m tools.compat_matrix matrix --agents claude,codex --versions installed.json ...
    .venv/bin/python -m tools.compat_matrix verified --matrix build/compat-check/matrix.json

A cell's verdict, from the tests, capture turns and delivery check that judge it:

- `fail`: one failed, or a test mapped to it did not run;
- `pass`: at least one passed and none failed;
- `untested`: the harness supports it but nothing judged it, or every test was skipped;
- `unsupported`: the harness has no such thing (the manifest says so);
- `stale`: this version's capture failed or is missing, so the contract suites read an older
  capture: every cell but the delivery check's, and but one a capture turn of this run failed,
  which fails;
- `not judged`: a `--judge-only` run's delivery cells, which it does not run, and its capture cell
  unless a test of the capture on disk failed.

A CLI is verified when its row holds no `fail` or `stale`, in a run whose test runners finished:
a results file missing, older than the run or short of what its runner collected, or a runner that
failed with no failing test, leaves every CLI unverified. The `capture` column is the capture
itself: whole, of the installed version, and true to its CLI."""
from __future__ import annotations

import argparse
import calendar
import json
import re
import sys
import time
import xml.etree.ElementTree as ElementTree
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from tools.compat_capture import (AGENTS, CAPTURES, COMPAT, DELIVERY_INPUTS, MESSAGED, REPO, chosen_agents, inputs_digest, kept,
                                  merged_verified, now_day)
from tools.delivery_check import read_json

MANIFEST = COMPAT / "capabilities.json"
OUT = REPO / "build" / "compat-check" / "matrix.json"
# The capture itself, judged by the run and by the tests marked with it; every row has it.
CAPTURE = "capture"
DELIVERY = ("delivery.paste", "delivery.submit")
SUPPORT = ("native", "derived", "unsupported")
# What each scripted capture turn provokes (tools/compat_capture.py): a turn that failed fails these.
TURN_CAPABILITIES: dict[str, tuple[str, ...]] = {
    "plain": ("state.done",),
    "shellCommand": ("state.done",),
    "subagent": ("children.subagents",),
    "backgroundShell": ("work.background",),
    "backgroundCommand": ("work.background",),
    "approval": ("state.needs-input",),
    "clear": ("state.session-start",),
    "backgroundTerminal": ("work.background",),
    "interrupt": ("state.interrupted",),
    "uiPrompt": ("state.nested-prompt", "state.needs-input"),
    "programStatus": ("state.program-status",),
    "operatorTools": ("operator.tools", "launch.operator"),
    "operatorGate": ("operator.gate", "launch.operator"),
}
# The order failures and rows are told in.
ORDER = ("fail", "stale", "untested", "not judged", "pass", "unsupported")


@dataclass
class Cell:
    verdict: str = "untested"
    failed: list[str] = field(default_factory=list)
    passed: list[str] = field(default_factory=list)
    skipped: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    reason: str | None = None

    def json(self) -> dict[str, Any]:
        found: dict[str, Any] = {"verdict": self.verdict}
        for key in ("failed", "passed", "skipped", "notes"):
            if value := getattr(self, key):
                found[key] = value
        return found | ({"reason": self.reason} if self.reason else {})


@dataclass(frozen=True)
class Evidence:
    """One thing that judged one cell: a test, a capture turn or the delivery check."""
    agent: str
    cap: str
    source: str
    outcome: str  # passed, failed, skipped
    primary: bool = True
    # Seen live in this run (a capture turn), not read from a capture: a stale capture does not hide it.
    live: bool = False


# -- the inputs -----------------------------------------------------------------------------------------
def utc(stamp: str) -> float:
    """Seconds since the epoch of a UTC `%Y-%m-%dT%H:%M:%SZ`, as compat-check.sh writes its start."""
    return float(calendar.timegm(time.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ")))


def fresh(path: Path | None, since: float | None) -> bool:
    # A file's time has a whole second to spare: the run's start is written in whole seconds.
    return path is not None and path.is_file() and (since is None or path.stat().st_mtime >= since - 1)


def python_evidence(doc: Any, exit_code: int | None) -> tuple[list[Evidence], list[str]]:
    """The daemon contract suite's results (tests/conftest.py, CompatResults) as evidence, and why the
    run is incomplete, if it is."""
    if not isinstance(doc, dict) or not isinstance(doc.get("results"), list):
        return [], ["the daemon contract suite wrote no results"]
    problems: list[str] = []
    results = [result for result in doc["results"] if isinstance(result, dict)]
    if doc.get("collected") != len(results):
        problems.append(f"the daemon contract suite reported {len(results)} of the {doc.get('collected')} tests it collected")
    failed = any(result.get("outcome") == "failed" for result in results)
    status = doc.get("exitstatus")
    if status not in (0, 1) or (status == 1 and not failed) or (exit_code not in (None, 0) and not failed):
        problems.append(f"the daemon contract suite stopped short (pytest exit {exit_code if exit_code is not None else status})")
    evidence = []
    for result in results:
        agent, name, outcome = result.get("agent"), str(result.get("name") or result.get("nodeid")), str(result.get("outcome"))
        if not isinstance(agent, str):
            continue
        evidence += [Evidence(agent, cap, name, outcome) for cap in result.get("caps") or ()]
        evidence += [Evidence(agent, cap, name, outcome, primary=False) for cap in result.get("secondary") or ()]
    return evidence, problems


def xunit_cases(path: Path) -> dict[str, str]:
    """`Suite.function` → passed, failed or skipped, from a swift-testing xUnit file. A parametrised test
    is one case, whatever its arguments."""
    cases: dict[str, str] = {}
    for case in ElementTree.parse(path).getroot().iter("testcase"):
        suite = (case.get("classname") or "").rpartition(".")[2]
        name = re.sub(r"\(.*\)$", "", case.get("name") or "")
        outcome = ("failed" if case.find("failure") is not None or case.find("error") is not None
                   else "skipped" if case.find("skipped") is not None else "passed")
        key = f"{suite}.{name}"
        if cases.get(key) != "failed":
            cases[key] = outcome
    return cases


def judged_agents(entry: Mapping[str, Any]) -> tuple[str, ...]:
    """The agents a Swift test judges: its own, the ones it is parametrised over, or all."""
    agent = entry.get("agent")
    return (agent,) if isinstance(agent, str) else tuple(agent) if isinstance(agent, list) else AGENTS


def swift_evidence(mapping: Mapping[str, Any], agents: Iterable[str], files: Mapping[str, Path],
                   exits: Mapping[str, int], since: float | None) -> tuple[list[Evidence], list[str]]:
    """Each agent's Swift run (compat-check.sh runs the suites once per agent, AITERM_COMPAT_AGENT) as
    evidence: a mapped test of that agent missing from its run did not run, and fails its cells."""
    evidence: list[Evidence] = []
    problems: list[str] = []
    for agent in agents:
        path = files.get(agent)
        if not fresh(path, since):
            problems.append(f"the {agent} Swift contract run wrote no results this run")
            continue
        assert path is not None
        try:
            cases = xunit_cases(path)
        except (ElementTree.ParseError, OSError) as error:
            problems.append(f"the {agent} Swift contract results do not read: {error}")
            continue
        missing: list[str] = []
        for test, entry in mapping.items():
            if agent not in judged_agents(entry):
                continue
            outcome = cases.get(test)
            if outcome is None:
                missing.append(test)
                outcome, test = "failed", f"{test} (did not run)"
            evidence += [Evidence(agent, cap, test, outcome) for cap in entry.get("caps") or ()]
            evidence += [Evidence(agent, cap, test, outcome, primary=False) for cap in entry.get("secondary") or ()]
        # A mapped test missing from the run is a host that stopped short, whatever the exit code: a run
        # narrowed with `--` passes once one host finished green (scripts/test.sh), and the manifest guard
        # keeps every mapped name real. Only a test that failed explains a failed exit.
        if missing:
            problems.append(f"the {agent} Swift contract run stopped short: {', '.join(missing)} did not run")
        elif exits.get(agent, 0) != 0 and not any(outcome == "failed" for outcome in cases.values()):
            problems.append(f"the {agent} Swift contract run stopped short (swift test exit {exits[agent]})")
    return evidence, problems


def capture_record(state: Any, agent: str) -> dict[str, Any] | None:
    captures = state.get("captures") if isinstance(state, dict) else None
    record = captures.get(agent) if isinstance(captures, dict) else None
    return record if isinstance(record, dict) else None


def capture_problem(record: Mapping[str, Any] | None, version: str | None) -> str | None:
    """Why this run has no good capture of `version`, or None when it has."""
    if version is None:
        return "not installed"
    if record is None or record.get("version") != version:
        return f"no capture of {version}"
    if record.get("outcome") != "passed":
        return f"its capture of {version} failed" + (f" at {record['failedAt']}" if record.get("failedAt") else "")
    return None


def turn_evidence(agent: str, record: Mapping[str, Any] | None, version: str | None) -> list[Evidence]:
    if record is None or record.get("version") != version or not isinstance(record.get("turns"), dict):
        return []
    return [Evidence(agent, cap, f"capture turn {turn}", outcome, live=True)
            for turn, outcome in record["turns"].items() if outcome in ("passed", "failed")
            for cap in TURN_CAPABILITIES.get(turn, ())]


def delivery_evidence(agent: str, version: str, policy: Any, since: str, state: Any) -> list[Evidence]:
    """The delivery check's verdict on `agent` (delivery_check.py, the policy file it writes): a pass this
    run or a kept one (compat_capture gate records both) passes both cells; an entry of this run and
    version judges paste by `pasteSafe` and submission by `submitSafe`; anything else fails both."""
    if kept(state, "delivery", agent, version, inputs_digest(DELIVERY_INPUTS, REPO)):
        return [Evidence(agent, cap, "delivery check", "passed") for cap in DELIVERY]
    entries = policy if isinstance(policy, dict) else {}
    entry = entries.get(agent)
    if not isinstance(entry, dict):
        why = "the delivery check wrote no verdict"
    elif not isinstance(entry.get("checkedAt"), str) or entry["checkedAt"] < since:
        why = "the delivery check wrote no verdict this run"
    elif entry.get("version") != version:
        why = f"the delivery check ran {entry.get('version')}, not {version}"
    else:
        at = f" (failed at {entry['failedAt']})" if entry.get("failedAt") else ""
        return [Evidence(agent, "delivery.paste", "delivery check" + ("" if entry.get("pasteSafe") is True else at),
                         "passed" if entry.get("pasteSafe") is True else "failed"),
                Evidence(agent, "delivery.submit", "delivery check" + ("" if entry.get("submitSafe") is True else at),
                         "passed" if entry.get("submitSafe") is True else "failed")]
    return [Evidence(agent, cap, why, "failed") for cap in DELIVERY]


# -- the verdicts ---------------------------------------------------------------------------------------
@dataclass
class Matrix:
    agents: tuple[str, ...]
    versions: dict[str, str | None]
    rows: dict[str, dict[str, Cell]]
    problems: list[str]
    judge_only: bool
    stale: dict[str, str]

    @property
    def complete(self) -> bool:
        return not self.problems

    def verified(self, agent: str) -> bool:
        return (self.complete and not self.judge_only and self.versions.get(agent) is not None
                and all(cell.verdict not in ("fail", "stale") for cell in self.rows[agent].values()))

    def blocking(self, agent: str) -> list[str]:
        return [cap for cap, cell in self.rows[agent].items() if cell.verdict in ("fail", "stale")]

    def json(self) -> dict[str, Any]:
        return {"judgeOnly": self.judge_only, "complete": self.complete, "problems": self.problems,
                "agents": {agent: {"version": self.versions.get(agent), "verified": self.verified(agent),
                                   **({"stale": self.stale[agent]} if agent in self.stale else {}),
                                   "cells": {cap: cell.json() for cap, cell in self.rows[agent].items()}}
                           for agent in self.agents}}


def judge(manifest: Mapping[str, Any], agents: Iterable[str], versions: Mapping[str, str | None], evidence: Iterable[Evidence],
          problems: Iterable[str] = (), *, captures: Mapping[str, str | None] | None = None, judge_only: bool = False) -> Matrix:
    """Every cell's verdict. `captures`: each agent's capture problem (`capture_problem`), None when its
    capture of this version passed; a `--judge-only` run passes none, and judges neither the capture nor
    the delivery check."""
    agents = tuple(agents)
    support = manifest.get("capabilities", {})
    found: dict[tuple[str, str], list[Evidence]] = {}
    for item in evidence:
        found.setdefault((item.agent, item.cap), []).append(item)
    rows: dict[str, dict[str, Cell]] = {}
    stale: dict[str, str] = {}
    for agent in agents:
        row: dict[str, Cell] = {}
        why = None if judge_only else (captures or {}).get(agent, "no capture record")
        for cap in (CAPTURE, *manifest.get("vocabulary", {})):
            entry = support.get(agent, {}).get(cap, {}) if cap != CAPTURE else {"support": "native"}
            cell = Cell(reason=entry.get("untested"))
            items = found.get((agent, cap), [])
            cell.notes = sorted({item.source for item in items if not item.primary})
            primary = [item for item in items if item.primary]
            if cap == CAPTURE and not judge_only:
                primary.append(Evidence(agent, cap, why or f"capture of {versions.get(agent)}", "failed" if why else "passed"))
            cell.failed = [item.source for item in primary if item.outcome == "failed"]
            cell.passed = [item.source for item in primary if item.outcome == "passed"]
            cell.skipped = [item.source for item in primary if item.outcome == "skipped"]
            if entry.get("support") == "unsupported":
                cell.verdict = "unsupported"
            elif judge_only and cap in DELIVERY:
                cell.verdict = "not judged"
            elif cell.failed:
                cell.verdict = "fail"
            elif cell.passed:
                cell.verdict = "pass"
            else:
                cell.verdict = "untested"
            if why and cap not in (CAPTURE, *DELIVERY) and cell.verdict != "unsupported":
                cell.verdict = "fail" if any(item.live and item.outcome == "failed" for item in primary) else "stale"
            if judge_only and cap == CAPTURE and cell.verdict != "fail":
                cell.verdict = "not judged"
            row[cap] = cell
        if why:
            stale[agent] = why
        rows[agent] = row
    return Matrix(agents, {agent: versions.get(agent) for agent in agents}, rows, list(problems), judge_only, stale)


# -- what a person reads ----------------------------------------------------------------------------------
def table(matrix: Matrix) -> str:
    lines = []
    shown = " · ".join(f"{agent} {matrix.versions.get(agent) or '(not installed)'}" for agent in matrix.agents)
    lines.append(f"Capability matrix{' (judging the fixtures on disk)' if matrix.judge_only else ''}: {shown}")
    for problem in matrix.problems:
        lines.append(f"  Incomplete: {problem}")
    failures = []
    for agent in matrix.agents:
        if agent in matrix.stale:
            failures.append(f"  {agent} · stale · {matrix.stale[agent]}: its contract cells read an older capture")
        for cap, cell in matrix.rows[agent].items():
            if cell.verdict == "fail":
                failures.append(f"  {agent} · {cap} · fail · {', '.join(cell.failed)}")
    if failures:
        lines += ["Failures:", *failures]
    width = max(len(cap) for row in matrix.rows.values() for cap in row) + 2 if matrix.rows else 12
    caps = list(next(iter(matrix.rows.values()))) if matrix.rows else []
    lines.append("".join(["capability".ljust(width), *(agent.ljust(12) for agent in matrix.agents)]).rstrip())
    for cap in caps:
        lines.append("".join([cap.ljust(width), *(matrix.rows[agent][cap].verdict.ljust(12) for agent in matrix.agents)]).rstrip())
    untested = {agent: [cap + (f" ({cell.reason})" if cell.reason else "") for cap, cell in matrix.rows[agent].items()
                        if cell.verdict == "untested"] for agent in matrix.agents}
    if any(untested.values()):
        lines.append("Untested (supported, nothing judged them):")
        lines += [f"  {agent}: {', '.join(caps)}" for agent, caps in untested.items() if caps]
    return "\n".join(lines)


def summary(matrix: Matrix) -> str:
    done = [agent for agent in matrix.agents if matrix.verified(agent)]
    not_done = [f"{agent} ({'stale' if agent in matrix.stale else ', '.join(matrix.blocking(agent)) or 'incomplete run'})"
                for agent in matrix.agents if agent not in done]
    return (f"Verified: {', '.join(done) or 'none'}" + (f" · Not verified: {', '.join(not_done)}" if not_done else "")
            + ("" if matrix.complete else " · the run was incomplete"))


def load(path: Path) -> Matrix:
    """A matrix written by `matrix`, for `verified`."""
    doc = json.loads(path.read_text(encoding="utf-8"))
    rows = {agent: {cap: Cell(verdict=cell["verdict"], failed=cell.get("failed", []), passed=cell.get("passed", []),
                              skipped=cell.get("skipped", []), notes=cell.get("notes", []), reason=cell.get("reason"))
                    for cap, cell in entry["cells"].items()} for agent, entry in doc["agents"].items()}
    return Matrix(tuple(doc["agents"]), {agent: entry.get("version") for agent, entry in doc["agents"].items()}, rows,
                  list(doc.get("problems", [])), bool(doc.get("judgeOnly")),
                  {agent: entry["stale"] for agent, entry in doc["agents"].items() if "stale" in entry})


def record_verified(matrix: Matrix, file: Path, day: str) -> list[str]:
    """compat/verified.json with each CLI the matrix verifies; the CLIs written."""
    done = {agent: version for agent in matrix.agents if matrix.verified(agent) and (version := matrix.versions.get(agent))}
    if done:
        file.write_text(json.dumps(merged_verified(read_json(file), done, day), indent=2) + "\n", encoding="utf-8")
    return sorted(done)


def pairs(values: Iterable[str]) -> dict[str, str]:
    """`<agent>=<value>` arguments, by agent."""
    return dict(value.split("=", 1) for value in values)


def fixture_versions(agents: Iterable[str], into: Path = CAPTURES) -> dict[str, str | None]:
    """The versions the captures on disk were taken from: a `--judge-only` run's."""
    found: dict[str, str | None] = {}
    for agent in agents:
        path = into / agent / "version.txt"
        found[agent] = path.read_text(encoding="utf-8").strip() if path.is_file() else None
    return found


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="compat_matrix", description="The capability matrix of a compatibility run.")
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("matrix", help="judge every cell, print the table and write it as JSON")
    build.add_argument("--agents", default=",".join(AGENTS))
    build.add_argument("--versions", type=Path, help="the installed versions, from compat_preflight --versions")
    build.add_argument("--judge-only", action="store_true", help="judge the fixtures on disk: no capture or delivery check ran")
    build.add_argument("--since", required=True, help="when the run started, UTC, as %%Y-%%m-%%dT%%H:%%M:%%SZ")
    build.add_argument("--state", type=Path, help="the run's state (compat_capture capture --state)")
    build.add_argument("--policy", type=Path, help="the delivery check's verdicts")
    build.add_argument("--python", type=Path, required=True, help="the daemon contract suite's results (AITERM_COMPAT_RESULTS)")
    build.add_argument("--python-exit", type=int)
    build.add_argument("--swift", action="append", default=[], help="<agent>=<xUnit file> of that agent's Swift run")
    build.add_argument("--swift-exit", action="append", default=[], help="<agent>=<exit code> of that agent's Swift run")
    build.add_argument("--manifest", type=Path, default=MANIFEST)
    build.add_argument("--out", type=Path, default=OUT)
    verify = commands.add_parser("verified", help="record each CLI the matrix verifies in compat/verified.json")
    verify.add_argument("--matrix", type=Path, default=OUT)
    verify.add_argument("--file", type=Path, default=COMPAT / "verified.json")
    ns = parser.parse_args(argv)
    if ns.command == "verified":
        matrix = load(ns.matrix)
        if matrix.judge_only:
            print("A --judge-only matrix verifies nothing: compat/verified.json is unchanged.", flush=True)
            return 1
        written = record_verified(matrix, ns.file, now_day())
        print(f"{len(written)}/{len(matrix.agents)} {summary(matrix)}", flush=True)
        return 0 if len(written) == len(matrix.agents) else 1
    try:
        agents = chosen_agents(ns.agents)
    except ValueError as error:
        parser.error(str(error))
    if not ns.judge_only and (ns.versions is None or ns.state is None):
        parser.error("a full run needs --versions and --state")
    manifest = read_json(ns.manifest) or {}
    since = utc(ns.since)
    versions: dict[str, str | None] = (fixture_versions(agents) if ns.judge_only
                                       else {agent: (read_json(ns.versions) or {}).get(agent) for agent in agents})
    state = read_json(ns.state) if ns.state else None
    python, problems = python_evidence(read_json(ns.python) if fresh(ns.python, since) else None, ns.python_exit)
    swift, swift_problems = swift_evidence(manifest.get("swiftTests", {}), agents, {a: Path(p) for a, p in pairs(ns.swift).items()},
                                           {a: int(code) for a, code in pairs(ns.swift_exit).items()}, since)
    evidence = python + swift
    captures: dict[str, str | None] = {}
    if not ns.judge_only:
        policy = read_json(ns.policy) if ns.policy else None
        for agent in agents:
            version, record = versions.get(agent), capture_record(state, agent)
            captures[agent] = capture_problem(record, version)
            evidence += turn_evidence(agent, record, version)
            if agent in MESSAGED and version is not None:
                evidence += delivery_evidence(agent, version, policy, ns.since, state)
    matrix = judge(manifest, agents, versions, evidence, problems + swift_problems, captures=captures, judge_only=ns.judge_only)
    ns.out.parent.mkdir(parents=True, exist_ok=True)
    ns.out.write_text(json.dumps(matrix.json(), indent=2) + "\n", encoding="utf-8")
    print(table(matrix), flush=True)
    return 0 if matrix.complete and all(not matrix.blocking(agent) for agent in agents) else 1


if __name__ == "__main__":
    sys.exit(main())
