import json
import pytest

from aitermd.agents.claude import BackgroundTranscripts

from tests.builders import (
    claude_record as record,
    shell_launch as launch,
    shell_completed as completed,
    write_transcript as write,
    child_launch,
)


def test_descriptions_join_native_ids_without_turning_agents_into_shells(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch(description="Run validation") + child_launch())
    reading = BackgroundTranscripts().read_with_labels({"session": (str(path), 100)})["session"]
    assert reading.child_labels == (("child", "Review checkout"),)
    assert [(t.job.task_id, t.job.text, t.job.display_label) for t in reading.shells.tasks] == [
        ("job1", "npm run test", "Run validation")]


def test_child_description_survives_uncertain_shell_and_metadata_overflow(tmp_path, monkeypatch):
    from aitermd.agents import claude
    monkeypatch.setattr(claude, "MAX_LABELS", 2)
    path = tmp_path / "parent.jsonl"
    write(path, launch() + child_launch() + [completed(status="unknown")])
    reader = BackgroundTranscripts()
    result = reader.read_with_labels({"session": (str(path), 100)})["session"]
    assert result.shells is None
    assert result.child_labels == (("child", "Review checkout"),)
    # Independent descriptor bounds must never clear the shell tracker's state.
    write(path, launch() + sum((child_launch(str(i), str(i), at=103 + i * 2) for i in range(5)), []))
    result = BackgroundTranscripts().read_with_labels({"session": (str(path), 100)})["session"]
    assert result.shells.tasks[0].job.task_id == "job1"
    assert len(result.child_labels) <= 2


def read(reader, path, since=100):
    return reader.read_all({"session": (str(path), since)})["session"]


def test_only_native_confirmed_background_results_establish_jobs(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch())
    reader = BackgroundTranscripts()
    result = read(reader, path)
    assert [(task.job.task_id, task.job.text) for task in result.tasks] == [("job1", "npm run test")]
    write(path, launch()[:1])
    assert read(reader, path).tasks == ()  # A flag requesting background execution is not a successful launch.


def test_completion_is_seen_without_a_tool_poll_and_never_replayed_as_running(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch())
    reader = BackgroundTranscripts()
    assert len(read(reader, path).tasks) == 1
    with path.open("a") as f:
        f.write(json.dumps(completed()) + "\n")
    result = read(reader, path)
    assert result.tasks == () and result.ended == frozenset({"job1"})
    assert read(reader, path) == result


@pytest.mark.parametrize("carrier", ["user", "attachment", "enqueue"])
@pytest.mark.parametrize("status", ["completed", "failed", "killed", "stopped"])
def test_native_mid_turn_terminal_notices_retire_only_the_named_shell(tmp_path, carrier, status):
    path = tmp_path / "parent.jsonl"
    notice = completed("a", status=status)
    text = notice["message"]["content"][0]["text"]
    if carrier == "attachment":
        notice = {"type": "attachment", "timestamp": notice["timestamp"],
                  "attachment": {"type": "queued_command", "commandMode": "task-notification", "prompt": text}}
    elif carrier == "enqueue":
        notice = {"type": "queue-operation", "operation": "enqueue", "timestamp": notice["timestamp"], "content": text}
    write(path, launch("a", "ca") + launch("b", "cb", at=104) + [notice])
    result = read(BackgroundTranscripts(), path)
    assert result is not None
    assert [task.job.task_id for task in result.tasks] == ["b"]
    assert "a" in result.ended  # Terminal display evidence says nothing about success or turn completion.


@pytest.mark.parametrize("carrier", ["user", "attachment", "enqueue"])
@pytest.mark.parametrize("body", [
    '<task-id>monitor</task-id><summary>Monitor event: "Wait for test process to end"</summary><event>ready</event>',
    '<summary>Artifact watch started</summary>',
    '<task-id>other-task</task-id><status>unverified-status</status>',
])
def test_unrelated_native_notices_leave_verified_shells_available(tmp_path, carrier, body):
    path = tmp_path / "parent.jsonl"
    write(path, launch())
    reader = BackgroundTranscripts()
    before = read(reader, path)
    text = f"<task-notification>\n{body}\n</task-notification>"
    notice = record("user", [{"type": "text", "text": text}], 110)
    if carrier == "attachment":
        notice = {"type": "attachment", "timestamp": notice["timestamp"],
                  "attachment": {"type": "queued_command", "commandMode": "task-notification", "prompt": text}}
    elif carrier == "enqueue":
        notice = {"type": "queue-operation", "operation": "enqueue", "timestamp": notice["timestamp"], "content": text}
    with path.open("a") as f:
        f.write(json.dumps(notice) + "\n")
    assert read(reader, path) == before


def test_a_statusless_notice_about_a_tracked_shell_is_unavailable_until_verified(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch() + [record("user", [{"type": "text", "text":
          '<task-notification><task-id>job1</task-id><summary>Unknown event</summary></task-notification>'}], 110)])
    reader = BackgroundTranscripts()
    assert read(reader, path) is None
    with path.open("a") as f:
        f.write(json.dumps(completed(at=112)) + "\n")
    assert read(reader, path).tasks == ()


def test_replay_waits_for_its_captured_end_and_handles_partial_records(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch() + [completed()])
    reader = BackgroundTranscripts(read_bytes=100)
    result = read(reader, path)
    assert result is None
    for _ in range(20):
        result = read(reader, path)
        if result is not None:
            break
    assert result is not None and result.tasks == ()
    write(path, launch())
    with path.open("a") as f:
        f.write(json.dumps(completed())[:-3])
    reader = BackgroundTranscripts()
    assert read(reader, path) is None  # Incomplete trailing evidence is not a current inventory.
    with path.open("a") as f:
        f.write(json.dumps(completed())[-3:] + "\n")
    assert read(reader, path).tasks == ()


def test_identity_cutoff_rewrite_and_unavailable_file(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch())
    reader = BackgroundTranscripts()
    assert len(read(reader, path).tasks) == 1
    assert read(reader, path, since=105).tasks == ()
    path.unlink()
    assert read(reader, path, since=105) is None
    write(path, launch("new", "new-call", at=106))
    assert read(reader, path, since=105).tasks[0].job.task_id == "new"
    reader.read_all({})
    assert not reader._read


def test_task_ids_not_command_strings_define_identity(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch("a", "ca") + launch("b", "cb", at=104) + [completed("a")])
    result = read(BackgroundTranscripts(), path)
    assert [task.job.task_id for task in result.tasks] == ["b"]


def test_foreground_quoted_and_child_records_do_not_create_or_finish_parent_work(tmp_path):
    path = tmp_path / "parent.jsonl"
    ordinary = launch("not-bg", "fg")
    ordinary[1]["toolUseResult"] = {"stdout": "backgroundTaskId", "stderr": ""}
    quoted = completed()
    quoted["type"] = "assistant"
    child = completed()
    child["isSidechain"] = True
    write(path, ordinary + launch() + [quoted, child])
    assert [task.job.task_id for task in read(BackgroundTranscripts(), path).tasks] == ["job1"]


def test_successful_native_task_stop_and_unknown_status(tmp_path):
    path = tmp_path / "parent.jsonl"
    stop = [record("assistant", [{"type": "tool_use", "id": "stop", "name": "TaskStop", "input": {"task_id": "job1"}}], 108),
            record("user", [{"type": "tool_result", "tool_use_id": "stop", "content": "stopped"}], 109,
                   toolUseResult={"task_id": "job1", "task_type": "local_bash", "message": "stopped", "command": "npm run test"})]
    write(path, launch() + stop)
    assert read(BackgroundTranscripts(), path).tasks == ()
    write(path, launch() + [completed(status="unverified-status")])
    assert read(BackgroundTranscripts(), path) is None


def test_unverifiable_task_stop_does_not_retain_a_running_claim(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch() + [
        record("assistant", [{"type": "tool_use", "id": "stop", "name": "TaskStop", "input": {"task_id": "job1"}}], 108),
        record("user", [{"type": "tool_result", "tool_use_id": "stop", "content": "unverified result"}], 109)])
    assert read(BackgroundTranscripts(), path) is None


def test_unchanged_transcript_does_not_reopen_the_file(tmp_path, monkeypatch):
    path = tmp_path / "parent.jsonl"
    write(path, launch())
    reader = BackgroundTranscripts()
    expected = read(reader, path)

    def unexpected_open(*args, **kwargs):
        raise AssertionError("unchanged transcript was reopened")

    monkeypatch.setattr(type(path), "open", unexpected_open)
    assert read(reader, path) == expected


def test_an_unknown_outcome_recovers_when_completion_later_arrives(tmp_path):
    path = tmp_path / "parent.jsonl"
    write(path, launch() + [completed(status="unverified-status")])
    reader = BackgroundTranscripts()
    assert read(reader, path) is None
    with path.open("a") as f:
        f.write(json.dumps(completed(at=112)) + "\n")
        for r in launch("new", "new-call", at=113):
            f.write(json.dumps(r) + "\n")
    assert [task.job.task_id for task in read(reader, path).tasks] == ["new"]


def test_a_later_complete_stop_recovers_from_a_gap_without_replaying_the_file(tmp_path):
    path = tmp_path / "parent.jsonl"
    path.write_text('{"a truncated historical record\n')
    with path.open("a") as f:
        for r in launch():
            f.write(json.dumps(r) + "\n")
    reader = BackgroundTranscripts(clock=lambda: 110)
    assert read(reader, path) is None
    # A complete Stop after the gap observation can establish the current set again. The
    # status engine still checks its native IDs and filters tasks not listed by that Stop.
    recovered = reader.read_all({"session": (str(path), 100)}, {"session": 111})["session"]
    assert recovered is not None and recovered.tasks[0].job.task_id == "job1"


def test_restore_background_transcript_read_budget(tmp_path, monkeypatch):
    """Restore has no historical byte checkpoint; keep the measured cost explicit when dropped."""
    path = tmp_path / "restored.jsonl"
    history = [record("assistant", [{"type": "text", "text": "old output"}], at=90)] * 1000
    write(path, history + launch())
    from aitermd.agents import claude
    from types import SimpleNamespace

    parsed = []
    original = json.loads
    monkeypatch.setattr(claude, "json", SimpleNamespace(loads=lambda line: parsed.append(line) or original(line)))
    result = read(BackgroundTranscripts(), path)
    assert result.tasks[0].job.task_id == "job1"
    assert len(parsed) == 1002
    assert sum(len(line) + 1 for line in parsed) == path.stat().st_size == 129_462


def test_child_readers_bound_partial_reads_and_isolate_sessions_agents_and_task_ids(tmp_path):
    from aitermd.agents.claude_child_shells import ChildSources
    from aitermd.models import JobRun
    files = {key: tmp_path / key for key in ("a", "b")}
    runs = tuple(JobRun(key, "subagent", key, 100) for key in files)
    source = ChildSources(object(), "here", runs, {key: str(path) for key, path in files.items()})
    for key, path in files.items():
        write(path, launch("parent") + [
            dict(r, sessionId=session, agentId=agent, isSidechain=True)
            for session, agent, job in [("elsewhere", key, "wrong"), ("here", "other", "other"), ("here", key, key + "1")]
            for r in launch(job)])
    reader = BackgroundTranscripts(read_bytes=256)
    assert reader.child_readings({"s": source})["s"].shells == ()
    for _ in range(25):
        result = reader.child_readings({"s": source})["s"]
    assert [(s.id, s.text, s.owner) for s in result.shells] == [
        ("a1", "npm run test", ("a", 100)), ("b1", "npm run test", ("b", 100))]
    files["a"].unlink()
    files["b"].unlink()
    assert reader.child_readings({"s": source})["s"] == result
    assert reader.child_readings({"s": ChildSources(object(), "new", runs, source.paths)})["s"].shells == ()


def test_parent_stop_survives_file_replacement_and_reuse_without_a_delivered_notice(tmp_path):
    from aitermd.agents.claude_child_shells import ChildSources
    from aitermd.models import JobRun
    child, parent = tmp_path / "child", tmp_path / "parent"
    first = JobRun("a", "subagent", "Watch", 100, changes=(("ended", 105),))
    source = ChildSources(object(), "here", (first,), {"a": str(child)})

    def replace_child(records):
        new = tmp_path / "new"
        write(new, [dict(r, sessionId="here", agentId="a", isSidechain=True) for r in records])
        new.replace(child)

    replace_child(launch())
    write(parent, [record("assistant", [{"type": "tool_use", "name": "TaskStop", "id": "stop",
                                         "input": {"task_id": "job1"}}], 109),
                   record("user", [{"type": "tool_result", "tool_use_id": "stop"}], 110,
                          toolUseResult={"task_id": "job1", "task_type": "local_bash"})])
    reader = BackgroundTranscripts()
    read(reader, parent)
    assert reader.child_readings({"session": source})["session"].shells[0].state == "stopped"
    replace_child(launch() + launch("new", at=112))
    assert len(reader.child_readings({"session": source})["session"].shells) == 1
    second = JobRun("a", "subagent", "Subagent", 111)
    next_source = ChildSources(source.identity, "here", (first, second), source.paths)
    result = reader.child_readings({"session": next_source})["session"]
    assert not result.wakes
    assert [(s.id, s.state, s.owner_label) for s in result.shells] == [
        ("new", "running", "Subagent"), ("job1", "stopped", "Watch")]


def test_a_missing_transcript_at_stop_is_not_a_final_read(tmp_path):
    from dataclasses import replace
    from aitermd.agents.claude_child_shells import ChildSources
    from aitermd.models import JobRun
    child = tmp_path / "child"
    child.touch()
    run = JobRun("a", "subagent", "Watch", 100)
    source = ChildSources(object(), "here", (run,), {"a": str(child)})
    reader = BackgroundTranscripts()
    assert not reader.child_readings({"s": source})["s"].shells
    child.unlink()
    stopped = replace(source, runs=(replace(run, changes=(("ended", 109),)),))
    assert not reader.child_readings({"s": stopped})["s"].shells
    write(child, [dict(r, sessionId="here", agentId="a", isSidechain=True) for r in launch()])
    [shell] = reader.child_readings({"s": stopped})["s"].shells
    assert shell.live and shell.owner == ("a", 100)
