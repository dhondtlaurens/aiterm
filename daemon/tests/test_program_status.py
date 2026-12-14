"""The program status shadow (aitermd/program_status.py): iTerm2's `status` variable, which each CLI sets over OSC 7501,
read beside the state AiTerm derives, and where the two disagree recorded, never acted on."""
from __future__ import annotations

import asyncio
import json
import logging
from pathlib import Path

import pytest

from aitermd.models import Frame, support_dir
from aitermd.program_status import SHADOW_FILE, ShadowFile, program_status_class
from aitermd.events import HookEvent


@pytest.mark.parametrize(("value", "expected"), [
    ("working", "busy"), ("waiting", "waiting"), ("Waiting", "waiting"), ("done", "rest"), ("Idle", "rest"), ("idle", "rest"),
    (" Working ", "busy"), ("error", None), ("Thinking", None), ("", None), (None, None),
])
def test_each_value_iterm2_shows_maps_to_its_class(value, expected):
    # OSC 7501 writes lower case; OSC 21337 writes its display text ("Waiting"). An unknown value is never compared.
    assert program_status_class(value) == expected


def records(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []


@pytest.fixture
def shadow(make_service, tmp_path):
    """A service whose clock the test moves, and one Claude tab in it."""
    path = tmp_path / "shadow" / "program-status-shadow.jsonl"
    now = [1000.0]
    svc = make_service(clock=lambda: now[0], program_status_path=path)

    async def tab(agent: str = "claude", job_pid: int = 400) -> str:
        _, sid = await svc.iterm.create_window("/wt", "t", {"aiterm_task": "task"}, Frame(0, 0, 10, 10))
        await svc.iterm.user_runs(sid, agent, job_pid=job_pid)
        await svc.tick()
        return sid

    async def tick(seconds: float = 2.0) -> list[dict]:
        now[0] += seconds
        await svc.tick()
        await svc.program_status.flush()
        return records(path)

    return svc, tab, tick, path


async def test_a_disagreement_is_recorded_after_two_ticks_and_once_per_episode(shadow):
    svc, tab, tick, _ = shadow
    sid = await tab()
    assert svc.registry.get(sid).state == "idle"
    svc.iterm.user_sets_status(sid, "working")
    assert await tick() == [], "one tick apart is a moment's lag, not a disagreement"
    [record] = await tick()
    assert record == {"session": sid, "agent": "claude", "version": None, "status": "working", "engine": "idle",
                      "since": "1970-01-01T00:16:42+00:00", "at": "1970-01-01T00:16:44+00:00", "sinceHook": None}
    assert len(await tick()) == 1, "the same episode is recorded once"
    svc.iterm.user_sets_status(sid, "idle")
    await tick()
    svc.iterm.user_sets_status(sid, "working")
    await tick()
    assert len(await tick()) == 2, "a new episode after the two agreed"


@pytest.mark.parametrize("between", [None, "Thinking"])
async def test_a_tick_with_nothing_to_compare_ends_the_episode(shadow, between):
    # OSC 7501 drops `working` at the next prompt, and iTerm2's `status` reads empty: two lags around it are no
    # disagreement, and a disagreement after it is a new episode, recorded again.
    svc, tab, tick, _ = shadow
    sid = await tab()
    svc.iterm.user_sets_status(sid, "working")
    await tick()
    svc.iterm.user_sets_status(sid, between)
    await tick()
    svc.iterm.user_sets_status(sid, "working")
    unknown = 1 if between else 0
    assert len(await tick()) == unknown, "one tick apart again, not the second of the first"
    assert len(await tick()) == unknown + 1
    svc.iterm.user_sets_status(sid, between)
    await tick()
    svc.iterm.user_sets_status(sid, "working")
    await tick()
    assert len(await tick()) == unknown + 2, "recorded again after the terminal said nothing comparable"


async def test_a_seen_row_agrees_with_the_terminals_done(shadow):
    # AiTerm turns a seen `done` into idle; iTerm2 keeps saying done until a key is pressed there.
    svc, tab, tick, _ = shadow
    sid = await tab()
    svc.status.apply_event(sid, HookEvent("claude", "sessionStart", "c1", "/wt"))
    svc.status.apply_event(sid, HookEvent("claude", "done", "c1", "/wt"))
    svc.iterm.user_sets_status(sid, "done")
    await tick()
    assert svc.registry.get(sid).state == "done"
    svc.status.mark_seen("task")
    assert svc.registry.get(sid).state == "idle"
    await tick()
    assert await tick() == []


async def test_a_disagreement_names_the_time_since_the_last_hook(shadow):
    svc, tab, tick, _ = shadow
    sid = await tab()
    svc.status.apply_event(sid, HookEvent("claude", "sessionStart", "c1", "/wt"))
    svc.status.apply_event(sid, HookEvent("claude", "working", "c1", "/wt"))
    svc.iterm.user_sets_status(sid, "waiting")
    await tick()
    [record] = await tick(3)
    assert (record["engine"], record["status"], record["sinceHook"]) == ("working", "waiting", 5.0)


async def test_an_unknown_value_is_recorded_once_and_never_compared(shadow):
    svc, tab, tick, _ = shadow
    sid = await tab()
    svc.iterm.user_sets_status(sid, "Thinking")
    await tick()
    found = await tick()
    assert found == [{"session": sid, "agent": "claude", "version": None, "status": "Thinking", "unknown": True,
                      "at": "1970-01-01T00:16:42+00:00"}]
    other = await tab(job_pid=401)
    svc.iterm.user_sets_status(other, "Thinking")
    assert await tick() == found, "recorded once per value, whichever tab shows it"


async def test_no_status_and_a_shell_are_never_compared(shadow):
    svc, tab, tick, _ = shadow
    await tab()
    shell = await tab("zsh", 500)
    svc.iterm.user_sets_status(shell, "working")
    await tick()
    assert await tick() == []


@pytest.mark.parametrize("change", ["process", "agent"])
async def test_a_new_process_or_agent_in_the_tab_starts_its_episode_over(shadow, change):
    svc, tab, tick, _ = shadow
    sid = await tab()
    svc.iterm.user_sets_status(sid, "working")
    await tick()
    if change == "process":
        await svc.iterm.user_runs(sid, "claude", job_pid=401)
    else:
        await svc.iterm.user_runs(sid, "codex", job_pid=400)  # a shell's exec keeps the pid
    assert await tick() == [], "the first tick of the new process is its first apart"
    [record] = await tick()
    assert record["agent"] == ("claude" if change == "process" else "codex")


async def test_a_closed_tab_is_forgotten(shadow):
    svc, tab, tick, _ = shadow
    sid = await tab()
    svc.iterm.user_sets_status(sid, "working")
    await tick()
    await svc.iterm.user_closes_session(sid)
    await tick()
    assert svc.program_status.tabs() == set()


async def test_the_shadow_changes_nothing_the_engine_or_the_app_sees(make_service, tmp_path, caplog):
    """The same tabs and hooks, with and without the terminal disagreeing: the same states and the same payloads."""
    async def run(status: str | None) -> list[dict]:
        svc = make_service(program_status_path=tmp_path / f"{status}.jsonl")
        _, sid = await svc.iterm.create_window("/wt", "t", {"aiterm_task": "task"}, Frame(0, 0, 10, 10))
        await svc.iterm.user_runs(sid, "claude", job_pid=400)
        svc.iterm.user_sets_status(sid, status, "Private waiting reason")
        for _ in range(3):
            await svc.tick()
        svc.status.apply_event(sid, HookEvent("claude", "sessionStart", "c1", "/wt"))
        svc.status.apply_event(sid, HookEvent("claude", "working", "c1", "/wt"))
        for _ in range(3):
            await svc.tick()
        await svc.program_status.flush()
        return [s.to_json() for s in svc.registry.all()]

    caplog.set_level(logging.INFO)
    assert await run("waiting") == await run(None)
    assert "Private waiting reason" not in caplog.text
    assert "Private waiting reason" not in (tmp_path / "waiting.jsonl").read_text()
    assert records(tmp_path / "waiting.jsonl"), "the disagreement was recorded"


async def test_one_writer_appends_the_ticks_in_order_and_halves_the_file_at_its_cap(tmp_path):
    path = tmp_path / "shadow.jsonl"
    writer = ShadowFile(path, cap=600)
    for tick in range(2):
        for n in range(3):
            writer.put({"tick": tick, "n": n, "pad": "x" * 40})
    await writer.flush()
    assert [(r["tick"], r["n"]) for r in records(path)] == [(t, n) for t in range(2) for n in range(3)]
    for n in range(10):
        writer.put({"tick": 2, "n": n, "pad": "x" * 40})
    await writer.close()
    kept = records(path)
    assert path.stat().st_size < 600 and kept, "the oldest half went, the rest stayed"
    assert kept[-1] == {"tick": 2, "n": 9, "pad": "x" * 40}
    assert [(r["tick"], r["n"]) for r in kept] == sorted((r["tick"], r["n"]) for r in kept), "still in order"


async def test_a_writer_that_was_never_started_still_writes_and_logs_each_record(tmp_path, caplog):
    path = tmp_path / "deep" / "shadow.jsonl"
    writer = ShadowFile(path)
    with caplog.at_level(logging.INFO, logger="aitermd.status.shadow"):
        writer.put({"a": 1})
        await writer.close()
    assert records(path) == [{"a": 1}]
    assert [r.getMessage() for r in caplog.records if r.name == "aitermd.status.shadow"] == ['{"a": 1}']


async def test_the_service_stop_drains_the_writer(make_service, tmp_path):
    path = tmp_path / "shadow.jsonl"
    svc = make_service(program_status_path=path)
    svc.program_status.writer.put({"last": True})
    await svc.stop()
    assert records(path) == [{"last": True}]


async def test_no_test_service_writes_the_real_support_folder(make_service, tmp_path):
    real = support_dir() / SHADOW_FILE
    before = real.stat().st_mtime_ns if real.exists() else None
    svc = make_service()
    assert svc.program_status.writer.path is not None and svc.program_status.writer.path.is_relative_to(tmp_path)
    svc.program_status.writer.put({"test": True})
    await svc.program_status.flush()
    await asyncio.sleep(0)
    assert (real.stat().st_mtime_ns if real.exists() else None) == before
