"""Each background job as one run: when it started, what it did since and how it ended, for the app's task history."""
import json

from aitermd.agents.agy import AgyTranscripts
from aitermd.agents.claude import BackgroundTranscripts, parse_claude_hook
from aitermd.agents.codex import CodexSessionFiles
from aitermd.events import HookEvent
from aitermd.job_runs import MAX_ENDED, JobRuns
from aitermd.models import JobRun, RawSession, work_items
from aitermd.sessions import SessionRegistry
from aitermd.status import StatusEngine
from tests.builders import (codex_at, codex_cell, codex_cell_output, codex_command_done, codex_running, idle_notice,
                            send_message, shell_completed, shell_launch, teammate_spawn, teammate_terminated,
                            write_rollout, write_transcript)
from tests.test_agy import COMMAND_CALL, COMMAND_ENDED, COMMAND_RUNNING, TASK
from aitermd.text import iso_seconds

AGENT = "askin-a-0123456789abcdef"


def claude_runs(path, reader=None):
    return (reader or BackgroundTranscripts()).read_with_labels({"s": (str(path), 100)})["s"].runs


# -- the tracker ---------------------------------------------------------------------------------------------------
def test_a_reused_id_is_another_run_and_keeps_the_first_ones_outcome():
    runs = JobRuns()
    runs.start("7", "shell", "make serve", 1)
    runs.change("7", "failed", 2)
    runs.start("7", "shell", "make test", 3)
    assert runs.all() == (JobRun("7", "shell", "make serve", 1, changes=(("failed", 2),)),
                          JobRun("7", "shell", "make test", 3))


def test_a_run_that_ended_says_nothing_more_and_a_repeated_state_is_no_change():
    runs = JobRuns()
    runs.start("a", "subagent", "Build", 1)
    runs.change("a", "running", 2)
    runs.change("a", "idle", 3)
    runs.change("a", "idle", 4)
    runs.change("a", "stopped", 5)
    runs.change("a", "done", 6)
    assert runs.all()[0].changes == (("idle", 3), ("stopped", 5))


def test_only_the_last_ended_runs_are_kept_and_every_live_one():
    runs = JobRuns()
    runs.start("live", "shell", "serve", 0)
    for n in range(MAX_ENDED + 5):
        runs.start(str(n), "shell", "x", n)
        runs.change(str(n), "done", n)
    kept = runs.all()
    assert [run.id for run in kept if run.live] == ["live"]
    assert [run.id for run in kept if not run.live] == [str(n) for n in range(5, MAX_ENDED + 5)]


# -- what each agent's record says -----------------------------------------------------------------------------------
def test_a_claude_shell_keeps_its_start_and_how_it_ended(tmp_path):
    path = tmp_path / "lead.jsonl"
    for said, state in (("completed", "done"), ("failed", "failed"), ("killed", "stopped")):
        write_transcript(path, shell_launch(description="Run the tests") + [shell_completed(status=said)])
        assert claude_runs(path) == (JobRun("job1", "shell", "npm run test", 102, label="Run the tests",
                                            changes=((state, 110),)),)


def test_a_teammate_that_wakes_and_idles_within_one_reading_keeps_both(tmp_path):
    path = tmp_path / "lead.jsonl"
    write_transcript(path, teammate_spawn() + [idle_notice(at=105)] + send_message(at=112)
                     + [idle_notice(at=116), teammate_terminated("skin-a", at=118)])
    assert claude_runs(path) == (JobRun(AGENT, "subagent", "Build skin A", 101, changes=(
        ("idle", 105), ("running", 112), ("idle", 116), ("stopped", 118))),)


def test_a_claude_transcript_with_a_gap_gives_no_runs(tmp_path):
    path = tmp_path / "lead.jsonl"
    write_transcript(path, shell_launch())
    with path.open("a") as f:
        f.write("not json\n")
    assert claude_runs(path) is None


def test_a_codex_terminal_keeps_its_exit_and_a_reused_id_is_another_run(tmp_path):
    failed = codex_command_done(4242, at=2)
    failed["payload"]["item"] |= {"status": "failed", "exit_code": 1}
    write_rollout(tmp_path, "t", [
        codex_cell("c1", 'text(await tools.exec_command({cmd:"make test"}));', at=0),
        codex_cell_output("c1", codex_running(4242), at=1), failed,
        codex_cell("c2", 'text(await tools.exec_command({cmd:"make serve"}));', at=3),
        codex_cell_output("c2", codex_running(4242), at=4)])

    def t(second):
        return iso_seconds(codex_at(second))

    assert CodexSessionFiles(tmp_path).reading("t").runs == (
        JobRun("4242", "shell", "make test", t(1), changes=(("failed", t(2)),)),
        JobRun("4242", "shell", "make serve", t(4)))


def test_an_antigravity_task_keeps_the_times_its_transcript_gives(tmp_path):
    path = tmp_path / "t.jsonl"
    path.write_text("".join(json.dumps(r) + "\n" for r in (COMMAND_CALL, COMMAND_RUNNING, COMMAND_ENDED)))
    assert AgyTranscripts(clock=lambda: 9e9).read(str(path)).runs == (
        JobRun(TASK, "shell", "sleep 40; echo CHARLIE", iso_seconds("2026-11-26T13:51:33Z"),
               changes=(("done", iso_seconds("2026-11-26T13:52:14Z")),)),)


# -- on the session ------------------------------------------------------------------------------------------------
def engine():
    registry = SessionRegistry()
    registry.apply_snapshot([RawSession("s1", "w1", 0, "claude", 100, "", "/w")])
    clock = {"now": 100.0}
    status = StatusEngine(registry, clock=lambda: clock["now"])
    status.apply_event("s1", HookEvent("claude", "sessionStart", "c1", "/w", reason="new"))
    return status, registry, clock


def child(kind, agent="child"):
    return HookEvent("claude", kind, "c1", "/w", subagent_id=agent, subagent_label="Map the code")


def test_jobs_are_unknown_until_their_reader_has_read_and_survive_a_failed_read():
    status, registry, _ = engine()
    assert registry.get("s1").to_json()["jobs"] is None
    run = JobRun("job1", "shell", "npm run test", 102)
    assert status.apply_job_runs("s1", (run,)) == ["s1"]
    assert status.apply_job_runs("s1", None) == []
    assert registry.get("s1").jobs == (run,)


def test_runs_read_from_a_tail_say_since_when_and_a_whole_reading_says_nothing():
    status, registry, _ = engine()
    assert status.apply_job_runs("s1", (), 140.0) == ["s1"]
    assert registry.get("s1").to_json()["jobsFrom"] == 140.0
    assert status.apply_job_runs("s1", ()) == ["s1"]
    assert registry.get("s1").to_json()["jobsFrom"] is None


def test_a_job_only_a_stop_names_is_a_run_until_a_stop_leaves_it_out():
    status, registry, clock = engine()
    status.apply_job_runs("s1", ())

    def stop(*tasks):
        status.apply_event("s1", parse_claude_hook({
            "hook_event_name": "Stop", "session_id": "c1", "cwd": "/w", "background_tasks": list(tasks)}))

    monitor = {"id": "m1", "type": "monitor", "status": "running", "description": "Watch CI"}
    stop(monitor, {"id": "b1", "type": "shell", "status": "running", "command": "make serve"},
         {"id": "t1", "type": "teammate", "status": "running", "description": "Map"})
    assert [(run.id, run.kind, run.text, run.live) for run in registry.get("s1").jobs] == [("m1", "monitor", "Watch CI", True)]
    status.apply_event("s1", HookEvent("claude", "working", "c1", "/w"))
    assert registry.get("s1").jobs[0].live  # a new turn clears the list and ends nothing
    clock["now"] = 150.0
    stop(monitor)
    stop()
    assert [(run.started_at, run.changes) for run in registry.get("s1").jobs] == [(100, (("ended", 150.0),))]


def test_a_new_turn_drops_what_the_stop_listed_and_keeps_its_runs():
    status, registry, _ = engine()
    run = JobRun("job1", "shell", "npm run test", 102)
    status.apply_event("s1", parse_claude_hook({
        "hook_event_name": "Stop", "session_id": "c1", "cwd": "/w",
        "background_tasks": [{"id": "job1", "type": "shell", "status": "running", "command": "npm run test"}]}))
    status.apply_job_runs("s1", (run,))
    [item] = work_items(registry.get("s1"))
    assert (item.id, item.started_at, item.holds_turn) == ("job1", 102, True)
    status.apply_event("s1", HookEvent("claude", "working", "c1", "/w"))
    assert work_items(registry.get("s1")) == ()
    assert registry.get("s1").jobs == (run,)


def test_a_subagent_is_a_run_from_its_start_to_its_stop_and_a_resumed_one_another():
    status, registry, clock = engine()
    status.apply_event("s1", HookEvent("claude", "working", "c1", "/w"))
    status.apply_job_runs("s1", ())
    status.apply_event("s1", child("subagentStart"))
    [item] = work_items(registry.get("s1"))
    assert (item.id, item.started_at) == ("child", 100)
    clock["now"] = 110.0
    status.end_subagent("s1", "child")
    clock["now"] = 120.0
    status.apply_event("s1", child("subagentStart"))
    assert [(run.started_at, run.changes) for run in registry.get("s1").jobs] == [(100, (("ended", 110),)), (120, ())]


def test_a_teammate_is_its_transcripts_run_and_not_a_second_one_for_its_hooks():
    status, registry, _ = engine()
    status.apply_event("s1", child("subagentStart", agent=AGENT))
    run = JobRun(AGENT, "subagent", "Build skin A", 101)
    status.apply_job_runs("s1", (run,))
    assert registry.get("s1").jobs == (run,)
    shell = JobRun("task", "shell", "sleep 10", 102, owner=(AGENT, 100), owner_label="Build skin A")
    status.apply_child_shells("s1", (shell,), ())
    teammate, command = registry.get("s1").jobs
    assert command.owner == (teammate.id, teammate.started_at)


def test_another_conversation_waits_for_its_own_reading_and_an_exited_agent_has_none():
    status, registry, _ = engine()
    status.apply_job_runs("s1", (JobRun("job1", "shell", "npm run test", 102),))
    status.apply_event("s1", HookEvent("claude", "sessionStart", "c2", "/w", reason="clear"))
    assert registry.get("s1").jobs is None
    registry.apply_snapshot([RawSession("s1", "w1", 0, "-zsh", 101, "", "/w")])
    assert registry.get("s1").to_json()["jobs"] == []


def test_a_run_on_the_wire_names_its_changes_and_bounds_its_text():
    run = JobRun("job1", "shell", "x" * 500, 102.5, label="Tests", changes=(("done", 110.0),))
    assert run.to_json() == {"id": "job1", "kind": "shell", "text": "x" * 200, "displayLabel": "Tests",
                             "startedAt": 102.5, "port": None, "changes": [{"state": "done", "at": 110.0}]}


def test_late_watcher_assignment_only_updates_the_exact_continuation():
    runs = JobRuns()
    for start in [10, 20, 30]:
        runs.start("a", "subagent", "Subagent", start)
        runs.change("a", "ended", start + 1)
    runs.attribute("a", 20, ("a", 10), "Watch")
    assert [r.owner for r in runs.all()] == [None, ("a", 10), None]
    assert [r.label for r in runs.all()] == [None, "Watch", None]
