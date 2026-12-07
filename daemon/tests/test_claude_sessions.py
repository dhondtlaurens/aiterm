import os

import pytest

from aitermd.agents.claude import FILE_STATUS, SESSION_FILE_RULES, ClaudeSessionFiles, file_evidence
from aitermd.status import Evidence

from tests.builders import (
    write_claude_session as write,
)


def test_read_existing_and_missing(tmp_path):
    write(tmp_path, 42, status="thinking")
    files = ClaudeSessionFiles(tmp_path)
    f = files.read(42)
    assert (f.pid, f.session_id, f.cwd, f.status) == (42, "sid-42", "/w", "thinking")
    assert files.read(43) is None


def test_read_reports_when_claude_last_wrote_the_file(tmp_path):
    write(tmp_path, 42)
    os.utime(tmp_path / "42.json", (1_700_000_000.25, 1_700_000_000.25))
    assert ClaudeSessionFiles(tmp_path).read(42).written_at == 1_700_000_000.25


@pytest.mark.parametrize("value,expected", [(1_795_464_427_545, 1_795_464_427.545), (None, None), (True, None),
                                            ("yesterday", None), (-1, None), (10**400, None)])
def test_optional_process_start_is_in_epoch_milliseconds(tmp_path, value, expected):
    write(tmp_path, 42, startedAt=value)
    assert ClaudeSessionFiles(tmp_path).read(42).started_at == expected


def test_read_parses_a_file_again_only_once_it_changes(tmp_path, monkeypatch):
    write(tmp_path, 42, status="busy")
    files = ClaudeSessionFiles(tmp_path)
    parsed = []
    real = ClaudeSessionFiles._parse
    monkeypatch.setattr(ClaudeSessionFiles, "_parse", staticmethod(lambda p, t: parsed.append(p.name) or real(p, t)))

    assert files.read(42).status == "busy"
    assert files.read(42).status == "busy"
    assert files.pid_for_session("sid-42") == 42
    assert parsed == ["42.json"]

    write(tmp_path, 42, status="waiting for you")
    assert files.read(42).status == "waiting for you"
    assert parsed == ["42.json", "42.json"]
    (tmp_path / "42.json").unlink()
    assert files.read(42) is None


def test_malformed_file_is_none(tmp_path):
    (tmp_path / "7.json").write_text("{not json")
    assert ClaudeSessionFiles(tmp_path).read(7) is None


@pytest.mark.parametrize("content", [
    # json.loads accepts `Infinity`, and int() of it raises OverflowError. pid_for_session parses
    # every file in the directory, so one such file would otherwise fail every Claude hook.
    '{"pid": Infinity, "sessionId": "bad"}',
    "[]",
], ids=["pid-not-a-finite-number", "not-an-object"])
def test_a_file_that_cannot_be_read_as_a_session_is_none_and_does_not_fail_the_scan(tmp_path, content):
    (tmp_path / "7.json").write_text(content)
    write(tmp_path, 8)
    files = ClaudeSessionFiles(tmp_path)
    assert files.read(7) is None
    assert files.pid_for_session("sid-8") == 8


def test_pid_for_session_scans_directory(tmp_path):
    write(tmp_path, 1)
    write(tmp_path, 2)
    files = ClaudeSessionFiles(tmp_path)
    assert files.pid_for_session("sid-2") == 2
    assert files.pid_for_session("nope") is None


def test_missing_root_is_fine(tmp_path):
    files = ClaudeSessionFiles(tmp_path / "does-not-exist")
    assert files.read(1) is None and files.pid_for_session("x") is None


def test_pid_lookup_parses_a_file_again_only_once_it_changes(tmp_path, monkeypatch):
    write(tmp_path, 1)
    write(tmp_path, 2)
    files = ClaudeSessionFiles(tmp_path)
    parsed = []
    real = ClaudeSessionFiles._parse
    monkeypatch.setattr(ClaudeSessionFiles, "_parse", staticmethod(lambda p, t: parsed.append(p.name) or real(p, t)))

    assert files.pid_for_session("sid-2") == 2
    assert files.pid_for_session("sid-1") == 1
    assert sorted(parsed) == ["1.json", "2.json"]

    write(tmp_path, 2, sessionId="renamed", cwd="/somewhere/longer")
    assert files.pid_for_session("renamed") == 2
    assert sorted(parsed) == ["1.json", "2.json", "2.json"]

    (tmp_path / "1.json").unlink()
    assert files.pid_for_session("sid-1") is None


def test_read_names_the_version_claude_wrote_into_its_file(tmp_path):
    write(tmp_path, 42, version="2.1.301")
    write(tmp_path, 43)
    write(tmp_path, 44, version=7)
    write(tmp_path, 45, version="")
    files = ClaudeSessionFiles(tmp_path)
    assert [files.read(pid).version for pid in (42, 43, 44, 45)] == ["2.1.301", None, None, None]


def test_unreadable_session_file_is_retried_without_a_file_change(tmp_path, monkeypatch):
    write(tmp_path, 42)
    files = ClaudeSessionFiles(tmp_path)

    def unreadable(path, *args, **kwargs):
        raise OSError("temporarily unavailable")

    with monkeypatch.context() as patch:
        patch.setattr(type(tmp_path), "read_text", unreadable)
        assert files.read(42) is None
    assert files.read(42).session_id == "sid-42"


def test_known_session_lookup_stats_only_its_file(tmp_path, monkeypatch):
    write(tmp_path, 1)
    write(tmp_path, 2)
    files = ClaudeSessionFiles(tmp_path)
    assert files.pid_for_session("sid-2") == 2
    inspected = []
    stat = type(tmp_path).stat

    def counted(path, *args, **kwargs):
        inspected.append(path.name)
        return stat(path, *args, **kwargs)

    monkeypatch.setattr(type(tmp_path), "stat", counted)
    assert files.pid_for_session("sid-2") == 2
    assert inspected == ["2.json"]


@pytest.mark.parametrize("status,state", [
    ("busy", "working"), ("thinking", "working"), ("running", "working"),
    ("waiting", "needsInput"),
    ("idle", "done"), ("shell", "done"),
])
def test_each_session_file_status_is_evidence_of_its_state_at_the_files_write(status, state):
    assert file_evidence(status, 1234.5) == Evidence(state, 1234.5, SESSION_FILE_RULES)


@pytest.mark.parametrize("status", ["compacting", "", "Busy"])
def test_a_session_file_status_claude_has_not_been_seen_to_write_is_no_evidence(status):
    assert status not in FILE_STATUS
    assert file_evidence(status, 1234.5) is None
