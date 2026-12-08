"""The capability schema (compat/capabilities.json) holds together: every harness has a cell for every
capability, every row of the research's touchpoint catalog is a capability, and every compatibility
contract test, Python or Swift, names the agent and the capabilities it judges, none of them all
unsupported for its agent. The supported cells nothing tests are printed: the matrix's untested list."""
from __future__ import annotations

import ast
import json
import re
import types
from pathlib import Path
from typing import Any

import pytest

from tests import test_compat_captures
from tools.compat_capture import CAPTURES, MESSAGED
from tools.compat_matrix import CAPTURE, SUPPORT, TURN_CAPABILITIES, judged_agents

REPO = Path(__file__).resolve().parents[2]
MANIFEST: dict[str, Any] = json.loads((REPO / "compat" / "capabilities.json").read_text(encoding="utf-8"))
AGENTS = ("claude", "codex", "agy", "pi")
SWIFT = (REPO / "app/Tests/AiTermCoreTests/CompatContractTests.swift", REPO / "app/Tests/AiTermTests/CompatTranscriptTests.swift")
RESEARCH = REPO / "docs/research/2026-12-05-harness-touchpoints.md"


def support(manifest: dict[str, Any], agent: str, cap: str) -> str:
    return "native" if cap == CAPTURE else str(manifest["capabilities"][agent][cap]["support"])


def judging_problems(manifest: dict[str, Any], test: str, agents: tuple[str, ...], caps: tuple[str, ...],
                     secondary: tuple[str, ...]) -> list[str]:
    known = set(manifest["vocabulary"]) | {CAPTURE}
    if not caps:
        return [f"{test} judges no capability"]
    if unknown := sorted(set(caps + secondary) - known):
        return [f"{test} names unknown capabilities {unknown}"]
    return [f"{test} judges only unsupported cells of {agent}" for agent in agents
            if all(support(manifest, agent, cap) == "unsupported" for cap in caps)]


Judged = tuple[str, tuple[str, ...], tuple[str, ...]]


def python_problems(manifest: dict[str, Any], module: types.ModuleType) -> tuple[list[str], list[Judged]]:
    """What is wrong with the contract tests' `compat` markers, and each test's agents and capabilities."""
    problems, found = [], []
    for name, test in vars(module).items():
        if not name.startswith("test_") or not callable(test):
            continue
        marks = getattr(test, "pytestmark", [])
        compat = [mark.kwargs for mark in marks if mark.name == "compat"]
        if len(compat) != 1:
            problems.append(f"{name} has no compat marker: mark the agent and capabilities it judges")
            continue
        params = [mark.args[1] for mark in marks if mark.name == "parametrize" and mark.args[0] == "agent"]
        agents = (compat[0]["agent"],) if compat[0].get("agent") else tuple(params[0]) if params else ()
        if not agents or not set(agents) <= set(AGENTS):
            problems.append(f"{name}: the agent is neither its marker's nor an `agent` parameter")
            continue
        caps = tuple(compat[0].get("caps", ()))
        problems += judging_problems(manifest, name, agents, caps, tuple(compat[0].get("secondary", ())))
        found.append((name, agents, caps))
    return problems, found


def swift_tests(texts: list[str]) -> set[str]:
    """`Suite.function` of every @Test in the Swift contract suites' sources."""
    found = set()
    for text in texts:
        suite = re.search(r"@Suite struct (\w+)", text)
        assert suite, "a Swift contract suite no longer reads"
        found |= {f"{suite[1]}.{name}" for name in re.findall(r"@Test\b[^\n]*\n?\s*func (\w+)", text)}
    return found


def swift_problems(manifest: dict[str, Any], found: set[str]) -> list[str]:
    mapping = manifest["swiftTests"]
    problems = [f"{test} is not in swiftTests" for test in sorted(found - set(mapping))]
    problems += [f"{test} is mapped but is no test" for test in sorted(set(mapping) - found)]
    for test, entry in mapping.items():
        agents = judged_agents(entry)
        if not set(agents) <= set(AGENTS):
            problems.append(f"{test} names unknown agents {agents}")
            continue
        problems += judging_problems(manifest, test, agents, tuple(entry.get("caps", ())), tuple(entry.get("secondary", ())))
    return problems


def test_every_harness_has_a_cell_for_every_capability():
    vocabulary = set(MANIFEST["vocabulary"])
    assert set(MANIFEST["capabilities"]) == set(AGENTS)
    for agent, cells in MANIFEST["capabilities"].items():
        assert set(cells) == vocabulary, (agent, set(cells) ^ vocabulary)
        for cap, cell in cells.items():
            assert cell["support"] in SUPPORT and isinstance(cell["via"], str), (agent, cap, cell)
            assert "untested" not in cell or cell["support"] != "unsupported", f"{agent} {cap}: unsupported needs no reason"


def test_daemon_harnesses_agree_with_the_capability_manifest():
    from aitermd.agents.harnesses import FULL_SUPPORT, HARNESSES, MESSAGING_CHECKED

    def supported(agent: str, cap: str) -> bool:
        return MANIFEST["capabilities"][agent][cap]["support"] != "unsupported"

    assert tuple(h.agent for h in HARNESSES) == AGENTS
    manifest_full = tuple(a for a in AGENTS if all(
        supported(a, cap) for cap in ("launch.worker", "worker.reply", "delivery.paste", "delivery.submit")))
    manifest_messaging = tuple(a for a in AGENTS if supported(a, "delivery.paste") and supported(a, "delivery.submit"))
    assert FULL_SUPPORT == manifest_full
    assert MESSAGING_CHECKED == manifest_messaging


def test_every_row_of_the_touchpoint_catalog_is_a_capability():
    rows = re.findall(r"^\| (\d+\.\d+) \|", RESEARCH.read_text(encoding="utf-8"), re.MULTILINE)
    assert rows, "the research's catalog rows no longer read"
    assert set(MANIFEST["catalog"]) == set(rows), set(MANIFEST["catalog"]) ^ set(rows)
    for row, caps in MANIFEST["catalog"].items():
        assert caps and set(caps) <= set(MANIFEST["vocabulary"]), (row, caps)


def test_every_python_contract_test_judges_known_capabilities_of_its_agent():
    problems, found = python_problems(MANIFEST, test_compat_captures)
    assert not problems
    assert found


def test_every_swift_contract_test_is_mapped_and_every_mapping_is_a_test():
    found = swift_tests([path.read_text(encoding="utf-8") for path in SWIFT])
    assert found, "the Swift contract suites' tests no longer read"
    assert not swift_problems(MANIFEST, found)


def test_every_capture_turn_provokes_known_capabilities():
    assert {cap for caps in TURN_CAPABILITIES.values() for cap in caps} <= set(MANIFEST["vocabulary"])


def turn_problems(source: str) -> list[str]:
    """What is wrong with the scripted turns of a capture module: in each function, every turn it declares
    (`log.declare([...])`) runs under `log.turn(...)` and judges capabilities (TURN_CAPABILITIES), and every turn it
    runs is declared."""
    problems: list[str] = []
    for function in ast.walk(ast.parse(source)):
        if not isinstance(function, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        declared: list[str] = []
        run: set[str] = set()
        for node in ast.walk(function):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.args:
                if node.func.attr == "declare" and isinstance(node.args[0], ast.List):
                    declared += [item.value for item in node.args[0].elts if isinstance(item, ast.Constant) and isinstance(item.value, str)]
                elif node.func.attr == "turn" and isinstance(node.func.value, ast.Name) and node.func.value.id == "log" \
                        and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
                    run.add(node.args[0].value)
        name = function.name
        problems += [f"{name}: turn {turn!r} is not in TURN_CAPABILITIES" for turn in declared if turn not in TURN_CAPABILITIES]
        problems += [f"{name}: turn {turn!r} is declared but never runs under log.turn" for turn in declared if turn not in run]
        problems += [f"{name}: turn {turn!r} runs but is not declared" for turn in sorted(run - set(declared))]
    return problems


def test_every_declared_capture_turn_runs_and_judges_capabilities():
    assert turn_problems((REPO / "daemon/tools/compat_capture.py").read_text(encoding="utf-8")) == []


def test_the_turn_guard_catches_an_unmapped_an_unrun_and_an_undeclared_turn():
    source = """
async def capture_x(log):
    log.declare(["plain", "mystery", "idle"])
    with log.turn("plain"):
        pass
    with log.turn("mystery"):
        pass
    with log.turn("stray"):
        pass
"""
    assert turn_problems(source) == ["capture_x: turn 'mystery' is not in TURN_CAPABILITIES",
                                     "capture_x: turn 'idle' is not in TURN_CAPABILITIES",
                                     "capture_x: turn 'idle' is declared but never runs under log.turn",
                                     "capture_x: turn 'stray' runs but is not declared"]


# -- the guard catches what it is for ------------------------------------------------------------------
def module(**tests: Any) -> types.ModuleType:
    found = types.ModuleType("fake_compat_tests")
    for name, test in tests.items():
        setattr(found, name, test)
    return found


def marked(*marks: pytest.MarkDecorator) -> Any:
    """A new test function with `marks` (a mark takes a named function, never a lambda)."""
    def test() -> None:
        pass
    found: Any = test
    for mark in marks:
        found = mark(found)
    return found


def test_the_guard_catches_an_unmarked_test_an_unknown_capability_and_one_only_on_unsupported_cells():
    problems, _ = python_problems(MANIFEST, module(
        test_unmarked=marked(),
        test_unknown=marked(pytest.mark.compat(agent="claude", caps=("state.dreaming",))),
        test_unsupported=marked(pytest.mark.compat(agent="pi", caps=("operator.tools",))),
        test_fine=marked(pytest.mark.compat(agent=None, caps=("state.done",)), pytest.mark.parametrize("agent", ["claude", "pi"])),
    ))
    assert problems == ["test_unmarked has no compat marker: mark the agent and capabilities it judges",
                        "test_unknown names unknown capabilities ['state.dreaming']",
                        "test_unsupported judges only unsupported cells of pi"]


def test_the_guard_catches_an_unmapped_swift_test_and_a_mapping_without_its_test():
    found = swift_tests(["@Suite struct S {\n    @Test func mapped() {}\n    @Test(arguments: [1])\n    func unmapped(_ n: Int) {}\n}"])
    assert found == {"S.mapped", "S.unmapped"}
    manifest = MANIFEST | {"swiftTests": {"S.mapped": {"agent": "claude", "caps": ["state.done"]},
                                          "S.gone": {"agent": None, "caps": ["state.done"]}}}
    assert swift_problems(manifest, found) == ["S.unmapped is not in swiftTests", "S.gone is mapped but is no test"]


def test_the_supported_cells_nothing_tests_are_listed(capsys: pytest.CaptureFixture[str]):
    _, found = python_problems(MANIFEST, test_compat_captures)
    judged = {(agent, cap) for _, agents, caps in found for agent in agents for cap in caps}
    judged |= {(agent, cap) for entry in MANIFEST["swiftTests"].values() for agent in judged_agents(entry) for cap in entry["caps"]}
    turns = {agent: json.loads((CAPTURES / agent / "capture.json").read_text(encoding="utf-8"))["turns"] for agent in AGENTS}
    judged |= {(agent, cap) for agent in AGENTS for turn in turns[agent] for cap in TURN_CAPABILITIES.get(turn, ())}
    judged |= {(agent, cap) for agent in MESSAGED for cap in ("delivery.paste", "delivery.submit")}
    untested = {agent: sorted(cap for cap, cell in cells.items() if cell["support"] != "unsupported"
                              and (agent, cap) not in judged and "untested" not in cell)
                for agent, cells in MANIFEST["capabilities"].items()}
    with capsys.disabled():
        print("\nSupported, with no test and no reason (compat/capabilities.json):")
        for agent, caps in untested.items():
            print(f"  {agent}: {', '.join(caps) or 'none'}")
