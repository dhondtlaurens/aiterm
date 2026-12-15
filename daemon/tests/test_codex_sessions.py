import json
import os
import time
from datetime import datetime
from types import SimpleNamespace

import pytest

from aitermd import jsonl
from aitermd.agents import codex
from aitermd.agents.codex import LIST_SECONDS, CodexSessionFiles, rollout_evidence, title_evidence
from aitermd.status import Evidence


from tests.builders import (
    codex_at,
    codex_cell,
    codex_cell_output,
    codex_command_done,
    codex_command_sessions,
    codex_direct_output,
    codex_exited,
    codex_function_call,
    codex_running,
    codex_wait_output,
    write_rollout,
    token_count,
    codex_meta as meta,
    rate_limited,
    limits,
    codex_versioned as versioned,
)


def context_percent(files: CodexSessionFiles, thread: str):
    return files.reading(thread).context


def cli_version(files: CodexSessionFiles, thread: str):
    return files.reading(thread).version


def turn_state(files: CodexSessionFiles, thread: str):
    return files.reading(thread).turn


def test_only_the_supervised_profile_supplies_rollouts(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    default = tmp_path / ".codex" / "sessions"
    selected = tmp_path / "My Profile" / "sessions"
    write_rollout(default, "same", [versioned("same", "0.160.0")])
    write_rollout(selected, "same", [versioned("same", "0.170.0")])
    monkeypatch.setenv("AITERM_CODEX_SESSIONS", str(selected))
    assert cli_version(CodexSessionFiles(), "same") == "0.170.0"
    assert cli_version(CodexSessionFiles(default), "same") == "0.160.0"
    monkeypatch.setenv("AITERM_CODEX_SESSIONS", "")  # unresolved login shell
    assert cli_version(CodexSessionFiles(), "same") is None
    monkeypatch.delenv("AITERM_CODEX_SESSIONS")  # standalone
    assert cli_version(CodexSessionFiles(), "same") == "0.160.0"


def test_native_child_path_is_available_incrementally_before_completion(tmp_path):
    path = write_rollout(tmp_path, "parent", [versioned("parent", "0.169.0")])
    files = CodexSessionFiles(tmp_path)
    assert files.reading("parent").child_labels == ()
    activity = {"type": "event_msg", "payload": {"type": "item_completed", "item": {
        "type": "SubAgentActivity", "kind": "started", "agent_thread_id": "child",
        "agent_path": "/root/inspect_fixture"}}}
    with path.open("a") as stream:
        stream.write(json.dumps(activity) + "\n")
    result = files.reading("parent")
    assert result.child_labels == (("child", "Inspect fixture"),)
    assert result.turn is None
    assert files.reading("parent") == result
    # A rewrite must not carry metadata from the previous file.
    path.write_text(json.dumps(versioned("parent", "0.169.0")) + "\n")
    assert files.reading("parent").child_labels == ()


@pytest.mark.parametrize("change", [
    {"kind": "completed"}, {"agent_thread_id": None}, {"agent_path": "/root/"},
    {"agent_path": None}, {"type": "unknown"},
])
def test_unknown_child_metadata_does_not_invent_a_description(tmp_path, change):
    item = {"type": "SubAgentActivity", "kind": "started", "agent_thread_id": "child", "agent_path": "/root/inspect"} | change
    write_rollout(tmp_path, "parent", [{"type": "event_msg", "payload": {"type": "item_completed", "item": item}}])
    assert CodexSessionFiles(tmp_path).reading("parent").child_labels == ()


def test_child_metadata_is_bounded_and_partial_records_wait_for_newline(tmp_path, monkeypatch):
    monkeypatch.setattr(codex, "MAX_CHILD_LABELS", 2)
    records = [{"type": "event_msg", "payload": {"type": "item_completed", "item": {
        "type": "SubAgentActivity", "kind": "started", "agent_thread_id": str(i), "agent_path": f"/root/task_{i}"}}}
        for i in range(3)]
    path = write_rollout(tmp_path, "parent", records[:2])
    with path.open("a") as stream:
        stream.write(json.dumps(records[2]))
    files = CodexSessionFiles(tmp_path)
    assert files.reading("parent").child_labels == (("0", "Task 0"), ("1", "Task 1"))
    with path.open("a") as stream:
        stream.write("\n")
    assert files.reading("parent").child_labels == (("1", "Task 1"), ("2", "Task 2"))


def test_an_unparsable_line_is_skipped_and_logged_once(tmp_path, caplog):
    write_rollout(tmp_path, "t", [versioned("t", "0.160.0"),
        '{"type":"event_msg","payload":{"type":"token_count",broken}}',
        token_count(50, 100),
        {"type": "event_msg", "timestamp": "1970-01-01T00:01:41Z", "payload": {"type": "task_complete"}}])
    files = CodexSessionFiles(tmp_path)

    assert files.reading("t")[:4] == (50, "0.160.0", ("done", 101.0), ())
    assert files.reading("t")[:4] == (50, "0.160.0", ("done", 101.0), ())
    warnings = [record for record in caplog.records if record.levelname == "WARNING"]
    assert len(warnings) == 1
    assert "thread t" in warnings[0].getMessage()


def test_reads_latest_valid_context_for_the_exact_codex_session(tmp_path):
    root = tmp_path / "sessions"
    write_rollout(root, "other-thread", [token_count(99, 100)])
    write_rollout(root, "thread-1", [
        token_count(10, 100),
        token_count(42_600, 100_000),
        "{unfinished",
    ])

    assert context_percent(CodexSessionFiles(root), "thread-1") == 43


def test_rejects_unusable_codex_context_numbers_and_clamps_overflow(tmp_path):
    root = tmp_path / "sessions"
    write_rollout(root, "zero-window", [token_count(42, 0)])
    write_rollout(root, "boolean", [token_count(True, 100)])
    write_rollout(root, "overflow", [token_count(140, 100)])

    files = CodexSessionFiles(root)
    assert context_percent(files, "missing") is None
    assert context_percent(files, "zero-window") is None
    assert context_percent(files, "boolean") is None
    assert context_percent(files, "overflow") == 100


def test_rate_limits_come_from_the_newest_record_of_the_newest_rollout(tmp_path):
    # Account-wide, so whichever session wrote last is the truth -- not the one AiTerm happens to
    # track. The record's own timestamp is the age of the number, not when we read it.
    root = tmp_path / "sessions"
    older = write_rollout(root, "older", [rate_limited({"used_percent": 10.0, "window_minutes": 10080, "resets_at": 1},
                                                       timestamp="2026-09-22T10:00:00.000Z")])
    newer = write_rollout(root, "newer", [
        rate_limited({"used_percent": 20.0, "window_minutes": 10080, "resets_at": 2}, timestamp="2026-09-22T12:00:00.000Z"),
        token_count(5, 1000),  # a later token_count without rate limits does not erase them
        rate_limited({"used_percent": 52.0, "window_minutes": 10080, "resets_at": 1790582049}, timestamp="2026-09-22T14:31:09.229Z"),
        "{unfinished",
    ])
    os.utime(older, ns=(1, 1))
    os.utime(newer, ns=(2, 2))

    limits, at = CodexSessionFiles(root).rate_limits()
    assert limits["primary"] == {"used_percent": 52.0, "window_minutes": 10080, "resets_at": 1790582049}
    assert limits["plan_type"] == "team"
    assert at == 1790087469  # 2026-09-22T14:31:09Z


def test_rate_limits_are_none_without_a_usable_record(tmp_path):
    root = tmp_path / "sessions"
    assert CodexSessionFiles(root).rate_limits() is None  # no sessions dir at all
    write_rollout(root, "tokens-only", [token_count(1, 10)])
    write_rollout(root, "not-a-dict", [{"type": "event_msg", "timestamp": "2026-09-22T14:31:09Z",
                                        "payload": {"type": "token_count", "rate_limits": ["nope"]}}])
    assert CodexSessionFiles(root).rate_limits() is None


def test_rate_limits_whose_time_has_no_zone_age_from_utc(tmp_path, away_from_utc):
    root = tmp_path / "sessions"
    write_rollout(root, "t", [rate_limited({"used_percent": 3.0, "window_minutes": 300, "resets_at": None},
                                           timestamp="2026-09-22T14:31:09.229")])
    assert CodexSessionFiles(root).rate_limits()[1] == 1790087469


def test_rate_limits_without_a_timestamp_still_count_and_age_as_unknown(tmp_path):
    root = tmp_path / "sessions"
    record = rate_limited({"used_percent": 3.0, "window_minutes": 300, "resets_at": None})
    del record["timestamp"]
    write_rollout(root, "t", [record])
    limits, at = CodexSessionFiles(root).rate_limits()
    assert limits["primary"]["used_percent"] == 3.0 and at is None


def test_rate_limits_are_not_reread_until_a_rollout_changes(tmp_path, monkeypatch):
    # The tick asks every two seconds; a rollout nobody has written to is not read again.
    root = tmp_path / "sessions"
    path = write_rollout(root, "t", [rate_limited({"used_percent": 52.0, "window_minutes": 10080, "resets_at": 1})])
    files = CodexSessionFiles(root)
    reads = []
    real = jsonl._lines_reverse
    monkeypatch.setattr(jsonl, "_lines_reverse", lambda p, *a: reads.append(p) or real(p, *a))

    first = files.rate_limits()
    assert files.rate_limits() == first and reads == [path]

    with path.open("a") as stream:
        stream.write(json.dumps(rate_limited({"used_percent": 53.0, "window_minutes": 10080, "resets_at": 1})) + "\n")
    os.utime(path, ns=(path.stat().st_mtime_ns + 1, path.stat().st_mtime_ns + 1))
    limits, _ = files.rate_limits()
    assert limits["primary"]["used_percent"] == 53.0 and reads == [path, path]


def test_rejects_non_finite_codex_context_numbers(tmp_path):
    root = tmp_path / "sessions"
    write_rollout(root, "inf-window", [token_count(42, float("inf"))])
    write_rollout(root, "nan-total", [token_count(float("nan"), 100)])
    files = CodexSessionFiles(root)
    assert context_percent(files, "inf-window") is None
    assert context_percent(files, "nan-total") is None


class Clock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now


def test_the_tree_is_relisted_at_most_every_list_interval(tmp_path):
    root, clock = tmp_path / "sessions", Clock()
    first = write_rollout(root, "first", [limits(10.0)])
    os.utime(first, ns=(1, 1))
    files = CodexSessionFiles(root, clock=clock)
    assert files.rate_limits()[0]["primary"]["used_percent"] == 10.0

    # A newer rollout in an old day's directory waits for the next full listing...
    old_day = write_rollout(root, "old-day", [limits(20.0)], day="2001/01/01")
    os.utime(old_day, ns=(2, 2))
    assert files.rate_limits()[0]["primary"]["used_percent"] == 10.0
    clock.now += LIST_SECONDS
    assert files.rate_limits()[0]["primary"]["used_percent"] == 20.0

    # ...while one written under today's date, where a new Codex session writes, is seen at once.
    today = write_rollout(root, "today", [limits(30.0)], day=datetime.now().strftime("%Y/%m/%d"))
    os.utime(today, ns=(3, 3))
    assert files.rate_limits()[0]["primary"]["used_percent"] == 30.0


def test_context_is_not_reparsed_until_its_rollout_changes(tmp_path, monkeypatch):
    root = tmp_path / "sessions"
    path = write_rollout(root, "t", [token_count(10, 100)])
    files = CodexSessionFiles(root)
    reads = []
    real = type(path).open

    def opened(candidate, *args, **kwargs):
        if candidate == path and args == ("rb",):
            reads.append(candidate)
        return real(candidate, *args, **kwargs)

    monkeypatch.setattr(type(path), "open", opened)
    assert context_percent(files, "t") == 10
    assert context_percent(files, "t") == 10 and reads == [path]
    with path.open("a") as stream:
        stream.write(json.dumps(token_count(20, 100)) + "\n")
    assert context_percent(files, "t") == 20 and reads == [path, path]


def test_a_thread_without_a_rollout_is_not_searched_for_across_the_tree_every_tick(tmp_path):
    root, clock = tmp_path / "sessions", Clock()
    files = CodexSessionFiles(root, clock=clock)
    write_rollout(root, "other", [token_count(1, 100)])
    assert context_percent(files, "late") is None

    write_rollout(root, "late", [token_count(40, 100)], day="2001/01/01")
    assert context_percent(files, "late") is None
    clock.now += LIST_SECONDS
    assert context_percent(files, "late") == 40

    # A brand-new thread's rollout appears under today's date and is found without waiting.
    assert context_percent(files, "new") is None
    write_rollout(root, "new", [token_count(7, 100)], day=datetime.now().strftime("%Y/%m/%d"))
    assert context_percent(files, "new") == 7


def test_a_rollout_is_scanned_for_token_counts_without_parsing_every_line(tmp_path, monkeypatch):
    """Most rollout lines are messages and tool output: only a line naming a relevant record
    is parsed while following the file."""
    root = tmp_path / "sessions"
    chatter = {"type": "response_item", "payload": {"type": "message", "content": "hello"}}
    write_rollout(root, "thread-1", [token_count(42, 100), *[chatter] * 50])
    parsed = []

    def counting_loads(line, *args, **kwargs):
        parsed.append(line)
        return json.loads(line, *args, **kwargs)

    # The module's own name for json, not the json module every other caller shares.
    monkeypatch.setattr(codex, "json", SimpleNamespace(loads=counting_loads))

    assert context_percent(CodexSessionFiles(root), "thread-1") == 42
    assert len(parsed) == 1


def test_a_line_that_mentions_token_count_without_being_one_is_still_skipped(tmp_path):
    root = tmp_path / "sessions"
    quoting = {"type": "response_item", "payload": {"type": "message", "content": 'grep "token_count" rollout.jsonl'}}
    write_rollout(root, "thread-1", [token_count(42, 100), quoting])

    assert context_percent(CodexSessionFiles(root), "thread-1") == 42


@pytest.mark.parametrize("block_size", [1, 2, 3, 7, 16, 64, 4096])
def test_matching_lines_are_found_whichever_block_they_straddle(tmp_path, block_size):
    lines = [b"plain one", b'{"a": "token_count", "n": 1}', b"", b"x" * 40, b'"token_count"', b"tail", b'{"token_count": 2}']
    for ending in (b"\n", b""):
        path = tmp_path / f"rollout-{block_size}-{len(ending)}.jsonl"
        path.write_bytes(b"\n".join(lines) + ending)

        found = list(jsonl._lines_reverse(path, b'"token_count"', block_size))

        assert found == [lines[6], lines[4], lines[1]]


def test_the_cli_version_is_the_newest_the_threads_rollout_names(tmp_path):
    root = tmp_path / "sessions"
    path = write_rollout(root, "thread-1", [versioned("thread-1", "0.160.0"), token_count(5, 100)])
    files = CodexSessionFiles(root)
    assert cli_version(files, "thread-1") == "0.160.0"
    with path.open("a") as stream:  # resumed under a newer Codex
        stream.write(json.dumps(versioned("thread-1", "0.161.0")) + "\n")
    assert cli_version(files, "thread-1") == "0.161.0"
    assert cli_version(files, "thread-404") is None


def test_another_threads_session_meta_is_not_its_version(tmp_path):
    root = tmp_path / "sessions"
    write_rollout(root, "thread-2", [versioned("thread-1", "0.150.0"), meta("thread-2"), token_count(5, 100)])
    assert cli_version(CodexSessionFiles(root), "thread-2") is None


def test_a_session_meta_half_written_is_read_once_it_is_complete(tmp_path):
    root = tmp_path / "sessions"
    path = write_rollout(root, "thread-3", [token_count(5, 100)])
    line = json.dumps(versioned("thread-3", "0.160.0"))
    files = CodexSessionFiles(root)
    with path.open("a") as stream:
        stream.write(line[:40])
    assert cli_version(files, "thread-3") is None
    with path.open("a") as stream:
        stream.write(line[40:] + "\n")
    assert cli_version(files, "thread-3") == "0.160.0"


def test_a_rewritten_rollout_is_read_again_from_its_start(tmp_path):
    root = tmp_path / "sessions"
    path = write_rollout(root, "thread-4", [versioned("thread-4", "0.161.0"), token_count(5, 100)])
    files = CodexSessionFiles(root)
    assert cli_version(files, "thread-4") == "0.161.0"
    path.write_text(json.dumps(versioned("thread-4", "0.160.0")) + "\n")
    assert cli_version(files, "thread-4") == "0.160.0"
    files.retain(set())
    path.write_text(json.dumps(versioned("thread-4", "0.159.0")) + "\n")
    assert cli_version(files, "thread-4") == "0.159.0"


@pytest.mark.parametrize("reading", ["context", "limits"])
def test_unreadable_rollout_is_retried_without_a_file_change(tmp_path, monkeypatch, reading):
    root = tmp_path / "sessions"
    path = write_rollout(root, "t1", [meta("t1"), limits(30)])
    files = CodexSessionFiles(root)
    read = {"context": lambda: context_percent(files, "t1"),
            "limits": files.rate_limits}[reading]
    original = type(path).open

    def unreadable(candidate, *args, **kwargs):
        if candidate == path:
            raise OSError("temporarily unavailable")
        return original(candidate, *args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(type(path), "open", unreadable)
        if reading == "limits":
            with pytest.raises(OSError, match="temporarily unavailable"):
                read()
        else:
            assert read() is None
    expected = {"context": 10,
                "limits": ({"limit_id": "codex", "primary": {"used_percent": 30, "window_minutes": 10080, "resets_at": 1},
                            "secondary": None, "plan_type": "team"}, 1790087469)}[reading]
    assert read() == expected


def test_usage_and_multiple_threads_share_one_tree_listing(tmp_path, monkeypatch):
    write_rollout(tmp_path, "one", [token_count(10, 100)])
    write_rollout(tmp_path, "two", [token_count(20, 100)])
    scans = []
    original = type(tmp_path).rglob

    def counted(path, pattern):
        scans.append(path)
        return original(path, pattern)

    monkeypatch.setattr(type(tmp_path), "rglob", counted)
    files = CodexSessionFiles(tmp_path)
    files.begin_tick()
    files.rate_limits()
    assert context_percent(files, "one") == 10
    assert context_percent(files, "two") == 20
    assert scans == [tmp_path]


def test_structured_turn_state_tracks_completion_and_later_start(tmp_path):
    files = CodexSessionFiles(tmp_path)
    path = write_rollout(tmp_path, "turn-thread", [
        {"type": "event_msg", "timestamp": "1970-01-01T00:01:41.250Z", "payload": {"type": "task_complete"}},
    ])
    assert turn_state(files, "turn-thread") == ("done", 101.25)
    with path.open("a") as stream:
        stream.write(json.dumps({"type": "event_msg", "timestamp": "1970-01-01T00:01:42.500Z",
                                 "payload": {"type": "task_started"}}) + "\n")
    assert turn_state(files, "turn-thread") == ("working", 102.5)


@pytest.mark.parametrize("kind,state", [("task_started", "working"), ("task_complete", "done")])
def test_a_rollout_boundary_is_evidence_of_its_state_at_the_records_time(tmp_path, kind, state):
    write_rollout(tmp_path, "turn-thread", [
        {"type": "event_msg", "timestamp": "1970-01-01T00:01:41.250Z", "payload": {"type": kind}},
    ])
    boundary = CodexSessionFiles(tmp_path).reading("turn-thread").turn
    assert rollout_evidence(boundary) == Evidence(state, 101.25, codex.ROLLOUT_RULES)


@pytest.mark.parametrize("title,state", [
    ("⠋ acme-web", "working"), ("⣿ acme-web", "working"),
    ("acme-web", "done"), ("Codex", "done"), ("", "done"),
])
def test_a_codex_title_is_working_evidence_while_it_spins_and_done_evidence_otherwise(title, state):
    assert title_evidence(title, 50.0) == Evidence(state, 50.0, codex.TITLE_RULES)


def test_plain_assistant_text_is_not_a_completed_turn(tmp_path):
    write_rollout(tmp_path, "turn-thread", [{"type": "response_item", "timestamp": "1970-01-01T00:01:41Z",
        "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "Done."}]}}])
    assert turn_state(CodexSessionFiles(tmp_path), "turn-thread") is None


@pytest.mark.parametrize("later", [{"type": "task_started"}, {"type": "turn_aborted"}])
def test_later_unstamped_turn_boundary_invalidates_previous_completion(tmp_path, later):
    write_rollout(tmp_path, "thread", [
        {"type": "event_msg", "timestamp": "1970-01-01T00:01:41Z", "payload": {"type": "task_complete"}},
        {"type": "event_msg", "payload": later},
    ])
    assert turn_state(CodexSessionFiles(tmp_path), "thread") is None


def test_rate_limit_permission_failure_is_distinct_from_no_report(tmp_path, monkeypatch):
    files = CodexSessionFiles(tmp_path)
    rollout = tmp_path / "rollout-test.jsonl"
    rollout.write_text("{}\n")
    monkeypatch.setattr(files, "_newest_rollouts", lambda count: ((rollout, 1),))

    def denied(paths):
        raise PermissionError("rollout is unreadable")

    monkeypatch.setattr(files, "_read_rate_limits", denied)
    with pytest.raises(PermissionError, match="unreadable"):
        files.rate_limits()


# Each case places metadata or a turn boundary in a rollout larger than 8 MiB.
@pytest.mark.parametrize("case,expected", [
    ("inside", ("0.161.0", ("done", 101.0))),
    ("boundary_head", ("0.161.0", None)),
    ("meta_head", ("0.160.0", ("done", 101.0))),
    ("resume_middle", ("0.160.0", ("done", 101.0))),
    ("abort_head", ("0.161.0", None)),
    ("edge_partial", ("0.160.0", None)),
    ("edge_complete", ("0.160.0", ("done", 101.0))),
    ("rewrite", ("0.161.0", ("done", 101.0))),
])
def test_large_rollouts_report_the_expected_version_and_turn(tmp_path, case, expected):
    boundary = {"type": "event_msg", "timestamp": "1970-01-01T00:01:41Z", "payload": {"type": "task_complete"}}
    chatter = json.dumps({"type": "response_item", "payload": {"text": "x" * 1024}}) + "\n"
    padding = chatter * 8192
    def encode(value):
        return json.dumps(value) + "\n"
    head = encode(versioned("t", "0.160.0"))
    tail = encode(versioned("t", "0.161.0")) + encode(boundary)
    if case == "boundary_head":
        head += encode(boundary)
        tail = encode(versioned("t", "0.161.0"))
    elif case == "meta_head":
        tail = encode(boundary)
    elif case == "resume_middle":
        padding = chatter * 4096 + encode(versioned("t", "0.161.0")) + chatter * 8192
        tail = encode(boundary)
    elif case == "abort_head":
        head += encode(boundary) + encode({"type": "event_msg", "payload": {"type": "turn_aborted"}})
        tail = encode(versioned("t", "0.161.0"))
    elif case == "edge_complete":
        resumed = versioned("t", "0.161.0")
        resumed["payload"]["padding"] = "x" * (8 * 1024 * 1024 + 100)
        padding = encode(resumed)
        tail = encode(boundary) + chatter
    elif case == "edge_partial":
        head += encode(boundary)
        padding = '{"type":"response_item","text":"' + "x" * (8 * 1024 * 1024 + 100)
        tail = ""
    path = write_rollout(tmp_path, "t", [])
    files = CodexSessionFiles(tmp_path)
    if case == "rewrite":
        path.write_text(encode(versioned("t", "9.999.0")))
        assert cli_version(files, "t") == "9.999.0"
        path.unlink()  # A replaced inode must discard its old cursor.
    path.write_text(head + padding + tail)
    if case == "resume_middle":
        assert (head + padding + tail).index(encode(versioned("t", "0.161.0"))) < path.stat().st_size - 8 * 1024 * 1024
    if case == "edge_complete":
        start = path.stat().st_size - 8 * 1024 * 1024
        assert len(head) < start < len(head + padding) < path.stat().st_size
    assert (cli_version(files, "t"), turn_state(files, "t")) == expected
    if case == "edge_partial":
        with path.open("a") as stream:
            stream.write('"}\n' + encode(versioned("t", "0.162.0")))
        assert cli_version(files, "t") == "0.162.0"
        assert turn_state(files, "t") == expected[1]


@pytest.mark.parametrize("meta_first", [False, True])
def test_large_rollout_first_sight_read_budget(tmp_path, monkeypatch, meta_first):
    from aitermd.agents.codex import READ_BYTES

    chatter = json.dumps({"type": "response_item", "payload": {"text": "x" * 1024}}) + "\n"
    boundary = {"type": "event_msg", "timestamp": "1970-01-01T00:01:41Z", "payload": {"type": "task_complete"}}
    path = write_rollout(tmp_path, "t", [])
    meta_line = json.dumps(versioned("t", "0.160.0")) + "\n"
    path.write_text((meta_line if meta_first else "") + chatter * 8192
                    + ("" if meta_first else meta_line) + json.dumps(boundary) + "\n")
    opened, read_bytes = [], []
    original = type(path).open

    class Counted:
        def __init__(self, stream):
            self.stream = stream

        def __enter__(self):
            self.stream.__enter__()
            return self

        def __exit__(self, *args):
            return self.stream.__exit__(*args)

        def read(self, *args):
            value = self.stream.read(*args)
            read_bytes.append(len(value))
            return value

        def __getattr__(self, name):
            return getattr(self.stream, name)

    def counted(candidate, *args, **kwargs):
        stream = original(candidate, *args, **kwargs)
        if candidate == path:
            opened.append(candidate)
            return Counted(stream)
        return stream

    files = CodexSessionFiles(tmp_path)
    monkeypatch.setattr(type(path), "open", counted)
    reading = files.reading("t")
    assert reading[:4] == (None, "0.160.0", ("done", 101.0), ())
    # The first line uses readline; all other facts share the bounded tail read.
    assert len(opened) <= 2
    assert sum(read_bytes) <= READ_BYTES
    assert READ_BYTES == 8 * 1024 * 1024


def test_one_thread_read_looks_up_its_path_once(tmp_path, monkeypatch):
    path = write_rollout(tmp_path, "t", [versioned("t", "0.160.0"), token_count(30, 100)])
    files, checked = CodexSessionFiles(tmp_path), []
    assert files.reading("t")[:4] == (30, "0.160.0", None, ())
    original = type(path).is_file

    def is_file(candidate):
        if candidate == path:
            checked.append(candidate)
        return original(candidate)

    monkeypatch.setattr(type(path), "is_file", is_file)
    assert files.reading("t")[:4] == (30, "0.160.0", None, ())
    assert checked == [path]  # Before: three known-path checks, one for each field.


def test_a_failed_combined_cursor_read_retries_without_a_file_change(tmp_path, monkeypatch):
    path = write_rollout(tmp_path, "t", [versioned("t", "0.160.0")])
    files = CodexSessionFiles(tmp_path)
    original = type(path).open

    def unavailable(candidate, *args, **kwargs):
        if candidate == path:
            raise OSError("unavailable")
        return original(candidate, *args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(type(path), "open", unavailable)
        assert cli_version(files, "t") is None
    assert cli_version(files, "t") == "0.160.0"


def test_history_refresh_still_stamps_every_candidate_before_picking_three(tmp_path, monkeypatch):
    for index in range(100):
        write_rollout(tmp_path, f"t{index}", [{"type": "response_item"}])
    clock, stamped = Clock(), []
    original = type(tmp_path).stat

    def stat(path, *args, **kwargs):
        if path.name.startswith("rollout-"):
            stamped.append(path)
        return original(path, *args, **kwargs)

    monkeypatch.setattr(type(tmp_path), "stat", stat)
    files = CodexSessionFiles(tmp_path, clock=clock)
    assert files.rate_limits() is None
    assert len(stamped) == 100
    stamped.clear()
    clock.now += LIST_SECONDS
    assert files.rate_limits() is None
    assert len(stamped) == 100  # Left out: newest-first discovery still traverses all history.


def test_a_rollout_created_after_the_tick_listing_reports_context_in_the_same_tick(tmp_path):
    files = CodexSessionFiles(tmp_path, clock=lambda: 0)
    files.begin_tick()
    assert files.rate_limits() is None
    write_rollout(tmp_path, "late", [versioned("late", "0.160.0"), token_count(50, 100),
        {"type": "event_msg", "timestamp": "1970-01-01T00:01:41Z", "payload": {"type": "task_started"}}],
        day=datetime.now().strftime("%Y/%m/%d"))
    assert files.reading("late")[:4] == (50, "0.160.0", ("working", 101.0), ())
    files.begin_tick()
    assert files.reading("late")[:4] == (50, "0.160.0", ("working", 101.0), ())


def test_a_version_stat_failure_after_the_path_check_returns_no_version(tmp_path, monkeypatch):
    path = write_rollout(tmp_path, "t", [versioned("t", "0.160.0")])
    files = CodexSessionFiles(tmp_path)
    assert cli_version(files, "t") == "0.160.0"
    original = type(path).stat
    is_file = type(path).is_file
    monkeypatch.setattr(type(path), "is_file", lambda candidate: True if candidate == path else is_file(candidate))

    def stat(candidate, *args, **kwargs):
        if candidate == path:
            raise PermissionError("stat unavailable after successful file check")
        return original(candidate, *args, **kwargs)

    monkeypatch.setattr(type(path), "stat", stat)
    assert cli_version(files, "t") is None


# -- background terminals ------------------------------------------------------------------------
def terminals(files: CodexSessionFiles, thread: str = "t"):
    """The thread's running terminals as the card would list them: (text, display label, started at)."""
    found = files.reading(thread).terminals
    return None if found is None else [(t.job.text, t.job.display_label, t.started_at) for t in found]


def started(second):
    return datetime.fromisoformat(codex_at(second).replace("Z", "+00:00")).timestamp()


ONE = 'const r = await tools.exec_command({cmd:"npm run test -- --watch=false",yield_time_ms:1000});text(r);'
GENERIC = "Background terminal"


def test_a_single_command_cell_shows_its_command_until_its_completion(tmp_path):
    path = write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", codex_running(4242), at=1)])
    files = CodexSessionFiles(tmp_path)
    assert terminals(files) == [("npm run test -- --watch=false", None, started(1))]
    with path.open("a") as stream:
        stream.write(json.dumps(codex_command_done(4242, at=5)) + "\n")
    assert terminals(files) == []


@pytest.mark.parametrize(("source", "command"), [
    ('text(await tools.exec_command({cmd:"echo \\"hi\\""}));', 'echo "hi"'),
    ('text(await tools.exec_command("ls -la"));', "ls -la"),
    ("text(await tools.exec_command({cmd:`python3 - <<'PY'\nprint($HOME)\nPY`,yield_time_ms:1000}));",
     "python3 - <<'PY'\nprint($HOME)\nPY"),
    ('text(await tools.exec_command({workdir:"/w",cmd:"npm test",yield_time_ms:1000}));', "npm test"),
    ('text(await tools.exec_command({"workdir":"/w","cmd":"npm test"}));', "npm test"),
])
def test_a_command_written_as_one_plain_literal_is_the_line(tmp_path, source, command):
    write_rollout(tmp_path, "t", [codex_cell("c1", source), codex_cell_output("c1", codex_running(4242))])
    assert terminals(CodexSessionFiles(tmp_path)) == [(command, None, started(1))]


@pytest.mark.parametrize("source", [
    'text(await tools.exec_command({env:{cmd:"x"},cmd:c}));',
    'const script = "test"; text(await tools.exec_command({cmd:"npm run " + script}));',
    'text(await tools.exec_command({cmd:"npm run test".trim()}));',
    'text(await tools.exec_command({cmd:`echo ${dir}`}));',
    'const rs = await Promise.allSettled([tools.exec_command({cmd:"a"}), tools.exec_command({cmd:"b"})]);text(rs);',
    'text(await tools.exec_command({cmd:"a"}));text(await tools.write_stdin({session_id:7,chars:""}));',
    'const c = "a"; text(await tools.exec_command({cmd:c}));',
])
def test_a_cell_whose_command_cannot_be_told_shows_a_generic_line(tmp_path, source):
    write_rollout(tmp_path, "t", [codex_cell("c1", source), codex_cell_output("c1", codex_running(4242))])
    # A polled id the rollout never showed ended is inferred running too, by the call's time.
    polled = [(GENERIC, GENERIC, started(0))] if "write_stdin" in source else []
    assert terminals(CodexSessionFiles(tmp_path)) == polled + [(GENERIC, GENERIC, started(1))]


def test_a_terminal_and_its_run_share_their_id_so_now_shows_its_start_and_port(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", codex_running(4242), at=1)])
    reading = CodexSessionFiles(tmp_path).reading("t")
    assert [t.job.task_id for t in reading.terminals] == [run.id for run in reading.runs] == ["4242"]


def test_a_rollout_read_from_its_tail_says_since_when_its_runs_are_known(tmp_path, monkeypatch):
    from aitermd.agents import codex

    early = [codex_cell("c1", ONE, at=0), codex_cell_output("c1", codex_running(4242), at=1)]
    path = write_rollout(tmp_path, "t", early)
    assert CodexSessionFiles(tmp_path).reading("t").runs_from is None
    late = [{"type": "event_msg", "timestamp": codex_at(second), "payload": {"type": "task_started"}} for second in (50, 51, 52)]
    with path.open("a") as stream:
        stream.write("".join(json.dumps(line) + "\n" for line in late))
    monkeypatch.setattr(codex, "READ_BYTES", 2 * len(json.dumps(late[0]) + "\n") + 5)
    files = CodexSessionFiles(tmp_path)
    reading = files.reading("t")
    assert (reading.runs, reading.runs_from) == ((), started(51))
    assert files.reading("t").runs_from == started(51)  # an unchanged file is still known only from there
    known = codex.runs_known_from
    assert known(reading) == started(51) and known(reading._replace(process_started=started(0))) == started(51)
    assert known(reading._replace(process_started=started(51))) is None  # an earlier process's runs ended with it


def test_a_finished_command_and_unrelated_session_ids_are_no_terminals(tmp_path):
    mcp = json.dumps({"session_id": 99, "status": "open"})
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE), codex_cell_output("c1", codex_exited(0), mcp)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_a_completion_recorded_before_the_open_cell_delivers_its_result_hides_it(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_command_done(4242, at=1),
                                  codex_cell_output("c1", codex_running(4242), at=2)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_a_reused_id_is_a_new_terminal(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", codex_running(4242), at=1),
                                  codex_command_done(4242, at=2),
                                  codex_cell("c2", 'text(await tools.exec_command({cmd:"make serve"}));', at=3),
                                  codex_cell_output("c2", codex_running(4242), at=4)])
    files = CodexSessionFiles(tmp_path)
    assert terminals(files) == [("make serve", None, started(4))]


def test_a_final_poll_after_the_completion_does_not_revive_the_terminal(tmp_path):
    poll = 'text(await tools.write_stdin({session_id:4242,chars:"",yield_time_ms:1000}));'
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", codex_running(4242), at=1),
                                  codex_command_done(4242, at=2),
                                  codex_cell("c2", poll, at=3), codex_cell_output("c2", codex_exited(0), at=4)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


@pytest.mark.parametrize("poll", [
    'text((await tools.write_stdin({session_id:4242,chars:""})).output);',
    'text((await tools.write_stdin({"session_id":4242,"chars":""})).output);',
])
def test_a_poll_of_a_terminal_whose_launch_printed_nothing_infers_it(tmp_path, poll):
    write_rollout(tmp_path, "t", [codex_cell("c1", 'text((await tools.exec_command({cmd:"sleep 30"})).output);', at=0),
                                  codex_cell_output("c1", "", at=1), codex_cell("c2", poll, at=3)])
    assert terminals(CodexSessionFiles(tmp_path)) == [(GENERIC, GENERIC, started(3))]


def test_a_yielded_cell_delivers_its_terminal_through_a_wait(tmp_path):
    path = write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", at=1, cell_id="76"),
                                         codex_function_call("w1", "wait", {"cell_id": "76", "yield_time_ms": 1000}, at=2),
                                         codex_wait_output("w1", codex_running(4242), at=3)])
    files = CodexSessionFiles(tmp_path)
    assert terminals(files) == [("npm run test -- --watch=false", None, started(3))]
    with path.open("a") as stream:
        stream.write(json.dumps(codex_command_done(4242, at=9)) + "\n")
    assert terminals(files) == []


def test_a_completion_between_a_yield_and_its_wait_hides_the_buffered_result(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", at=1, cell_id="76"),
                                  codex_command_done(4242, at=2),
                                  codex_function_call("w1", "wait", {"cell_id": "76"}, at=3),
                                  codex_wait_output("w1", codex_running(4242), at=4)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_a_direct_exec_command_shows_its_command(tmp_path):
    path = write_rollout(tmp_path, "t", [codex_function_call("d1", "exec_command", {"cmd": "cargo build"}, at=0),
                                         codex_direct_output("d1", session_id=31, at=1)])
    files = CodexSessionFiles(tmp_path)
    assert terminals(files) == [("cargo build", None, started(1))]
    with path.open("a") as stream:
        stream.write(json.dumps(codex_command_done(31, at=4)) + "\n")
    assert terminals(files) == []


# A cell that prints only the started process's id, as Codex 0.174's model writes one: no result object, no "Process
# running" line. Codex's own command_sessions says it runs.
BARE = 'const r=await tools.exec_command({cmd:"sleep 15; echo FOXTROT",yield_time_ms:1000});text(r.output);text(r.session_id);'


def test_codexs_command_sessions_show_a_terminal_whose_cell_printed_only_its_id(tmp_path):
    path = write_rollout(tmp_path, "t", [codex_cell("c1", BARE, at=0), codex_cell_output("c1", "", "70411", at=1),
                                         codex_command_sessions({70411: "Running"}, at=2)])
    files = CodexSessionFiles(tmp_path)
    assert terminals(files) == [("sleep 15; echo FOXTROT", None, started(2))]
    with path.open("a") as stream:
        stream.write(json.dumps(codex_command_sessions({70411: "Exited"}, at=9)) + "\n")
    assert terminals(files) == []


def test_a_running_command_session_no_cell_named_is_a_generic_terminal(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", "", at=1),
                                  codex_command_sessions({515: "Running"}, at=2)])
    assert terminals(CodexSessionFiles(tmp_path)) == [(GENERIC, GENERIC, started(2))]


def test_command_sessions_never_revive_a_terminal_that_ended(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", BARE, at=0), codex_cell_output("c1", "", "70411", at=1),
                                  codex_command_done(70411, at=2), codex_command_sessions({70411: "Running"}, at=3)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_command_sessions_show_a_reused_id_a_later_cell_printed(tmp_path):
    """Ids are freed on exit: a cell opened after the old process ended prints the same id for a new one."""
    write_rollout(tmp_path, "t", [codex_cell("c1", BARE, at=0), codex_cell_output("c1", "", "70411", at=1),
                                  codex_command_sessions({70411: "Running"}, at=2), codex_command_sessions({70411: "Exited"}, at=3),
                                  codex_cell("c2", BARE, at=4), codex_cell_output("c2", "", "70411", at=5),
                                  codex_command_sessions({70411: "Running"}, at=6)])
    assert terminals(CodexSessionFiles(tmp_path)) == [("sleep 15; echo FOXTROT", None, started(6))]


def test_an_id_printed_with_its_newline_still_names_its_command(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", BARE, at=0), codex_cell_output("c1", "", "70411\n", at=1),
                                  codex_command_sessions({70411: "Running"}, at=2)])
    assert terminals(CodexSessionFiles(tmp_path)) == [("sleep 15; echo FOXTROT", None, started(2))]


def test_command_sessions_end_a_terminal_a_result_object_reported(tmp_path):
    write_rollout(tmp_path, "t", [codex_cell("c1", ONE, at=0), codex_cell_output("c1", codex_running(4242), at=1),
                                  codex_command_sessions({4242: "Exited"}, at=3)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_a_direct_command_that_exited_is_no_terminal(tmp_path):
    write_rollout(tmp_path, "t", [codex_function_call("d1", "exec_command", {"cmd": "ls"}),
                                  codex_direct_output("d1", exit_code=0)])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_a_rewritten_rollout_forgets_its_terminals_and_an_unreadable_one_knows_none(tmp_path, monkeypatch):
    path = write_rollout(tmp_path, "t", [codex_cell("c1", ONE), codex_cell_output("c1", codex_running(4242))])
    files = CodexSessionFiles(tmp_path)
    assert len(terminals(files)) == 1
    path.write_text(json.dumps(versioned("t", "0.173.0")) + "\n")
    assert terminals(files) == []
    with path.open("a") as stream:
        stream.write(json.dumps(token_count(5, 100)) + "\n")
    original = type(path).open
    monkeypatch.setattr(type(path), "open", lambda candidate, *args, **kwargs: (
        (_ for _ in ()).throw(OSError("gone")) if candidate == path else original(candidate, *args, **kwargs)))
    assert terminals(files) is None


def test_terminal_tracking_is_bounded(tmp_path, monkeypatch):
    monkeypatch.setattr(codex, "MAX_TERMINALS", 2)
    monkeypatch.setattr(codex, "MAX_CELLS", 2)
    records = []
    for i in range(4):
        records += [codex_cell(f"c{i}", f'text(await tools.exec_command({{cmd:"job {i}"}}));', at=i),
                    codex_cell_output(f"c{i}", codex_running(1000 + i), at=i)]
    write_rollout(tmp_path, "t", records)
    assert [text for text, _, _ in terminals(CodexSessionFiles(tmp_path))] == ["job 2", "job 3"]


def test_a_process_start_is_read_from_ps_and_an_unknown_process_has_none():
    started = codex.read_process_start(os.getpid())
    assert started is not None and started <= time.time() and time.time() - started < 24 * 3600
    assert codex.read_process_start(-1) is None


def test_a_process_start_is_asked_once_per_pid_and_forgotten_with_its_tab(tmp_path):
    asked = []
    files = CodexSessionFiles(tmp_path, process_start=lambda pid: asked.append(pid) or (None if pid == 2 else 50.0))
    assert [files.process_started(1), files.process_started(1), files.process_started(2), files.process_started(2)] == [
        50.0, 50.0, None, None]
    files.retain_processes(set())
    files.process_started(1)
    assert asked == [1, 2, 2, 1]


@pytest.mark.parametrize("source", [
    'text(await tools.apply_patch("+ text(await tools.write_stdin({session_id:4242,chars:\\"\\"}));"));',
    "// text(await tools.write_stdin({session_id:4242}));\ntext('done');",
    "/* tools.write_stdin({session_id:4242}) */ text(`tools.write_stdin({session_id:4242})`);",
])
def test_a_poll_written_inside_a_string_or_comment_is_no_poll(tmp_path, source):
    write_rollout(tmp_path, "t", [codex_cell("c1", source), codex_cell_output("c1", "")])
    assert terminals(CodexSessionFiles(tmp_path)) == []


def test_a_command_named_inside_a_string_does_not_count_as_another_launch(tmp_path):
    source = ('const note = "rerun tools.exec_command({cmd:\\"x\\"}) later";'
              'text(await tools.exec_command({cmd:"npm test"}));')
    write_rollout(tmp_path, "t", [codex_cell("c1", source), codex_cell_output("c1", codex_running(4242))])
    assert terminals(CodexSessionFiles(tmp_path)) == [("npm test", None, started(1))]
