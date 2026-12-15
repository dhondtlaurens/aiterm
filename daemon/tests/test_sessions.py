from aitermd.sessions import SessionRegistry

from tests.builders import (
    raw_session as raw,
)


def test_first_snapshot_opens_sessions_with_agent_and_tag():
    reg = SessionRegistry()
    assert reg.apply_snapshot([raw(cmd="claude", aiterm_task="t1")]).opened == ["s1"]
    assert reg.get("s1").to_json() == ({
        "sessionId": "s1", "windowId": "w1", "tabIndex": 0, "taskId": "t1", "projectId": None,
        "agent": "claude", "state": "idle", "cwd": "/home",
        "agentCwd": None, "active": False, "contextPercent": None, "contextTokens": None, "conversationId": None, "terminalId": None,
        "tabKey": None, "work": [], "turn": None, "parentJob": None, "jobs": None, "jobsFrom": None, "yourPrompt": None, "stoppedOn": None,
        "testActivity": None, "statusDetail": None})


def test_untagged_session_in_tagged_window_inherits_task():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", aiterm_task="t1")])
    assert reg.apply_snapshot([raw(sid="s1", aiterm_task="t1"), raw(sid="s2", tab=1)]).opened == ["s2"]
    assert reg.get("s2").task_id == "t1"


def test_changed_and_closed_events_and_state_preserved():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", cmd="-zsh")])
    assert reg.set_state("s1", "working") is True
    assert reg.set_state("s1", "working") is False
    diff = reg.apply_snapshot([raw(sid="s1", cmd="codex -m gpt-5.6", title="◆ repo")])
    assert (diff.opened, diff.changed, diff.closed, diff.replaced) == ([], ["s1"], [], [])
    assert reg.get("s1").agent == "codex" and reg.get("s1").state == "working"
    assert reg.apply_snapshot([]).closed == ["s1"]
    assert reg.get("s1") is None


def test_lookups():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x", aiterm_task="t1"),
                        raw(sid="b", win="w2", cmd="claude", pid=2, cwd="/x")])
    assert reg.by_job_pid(2).session_id == "b"
    assert [s.session_id for s in reg.by_cwd_and_agent("/x", "claude")] == ["a", "b"]
    assert [s.session_id for s in reg.for_task("t1")] == ["a"]


def test_most_recent_uses_first_seen_order():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="b", win="w2", cmd="claude", cwd="/x")])
    # "a" is only discovered in this later snapshot, in a window ("w1") that
    # sorts before "w2" -- by_cwd_and_agent's (window_id, tab_index) order
    # would put "a" first, but most_recent must still prefer it because it
    # was *seen* later, not because of how it sorts.
    reg.apply_snapshot([raw(sid="b", win="w2", cmd="claude", cwd="/x"), raw(sid="a", win="w1", cmd="claude", cwd="/x")])
    candidates = reg.by_cwd_and_agent("/x", "claude")
    assert [s.session_id for s in candidates] == ["a", "b"]
    assert reg.most_recent(candidates).session_id == "a"
    assert reg.most_recent([]) is None


def test_window_tags_are_evicted_when_window_closes():
    reg = SessionRegistry()
    # Create sessions with task and project tags in different windows
    reg.apply_snapshot([raw(sid="s1", win="w1", aiterm_task="t1"), raw(sid="s2", win="w3", aiterm_project="p1")])
    assert reg.task_for_window("w1") == "t1"
    assert reg._window_project.get("w3") == "p1"
    # Close all windows - both tag dicts should be cleaned up
    reg.apply_snapshot([])
    assert reg.task_for_window("w1") is None
    assert reg._window_project == {}


def test_project_for_window_answers_alongside_task_for_window():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", win="w1", aiterm_task="t1"), raw(sid="s2", win="w3", aiterm_project="p1")])
    assert reg.project_for_window("w3") == "p1"
    assert reg.project_for_window("w1") is None
    reg.apply_snapshot([])
    assert reg.project_for_window("w3") is None


def test_an_extra_worker_tabs_key_is_its_own_never_its_windows():
    # The task tag goes to every tab of its window; the key an Operator's extra worker tab carries
    # tells that one tab apart, so a tab beside it inherits none.
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", aiterm_task="t1"), raw(sid="s2", tab=1, aiterm_task="t1", aiterm_tab="review"),
                        raw(sid="s3", tab=2)])
    assert [(reg.get(sid).task_id, reg.get(sid).tab_key) for sid in ("s1", "s2", "s3")] == [
        ("t1", None), ("t1", "review"), ("t1", None)]
    assert reg.get("s2").to_json()["tabKey"] == "review"


def test_a_terminal_tag_is_inherited_by_a_tab_without_it_and_evicted_with_its_window():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", win="w3", aiterm_project="p1", aiterm_terminal="T1"), raw(sid="s2", win="w3", tab=1)])
    assert reg.terminal_for_window("w3") == "T1"
    assert [reg.get(sid).terminal_id for sid in ("s1", "s2")] == ["T1", "T1"]
    assert reg.terminal_for_window("w1") is None
    reg.apply_snapshot([])
    assert reg.terminal_for_window("w3") is None and reg._window_terminal == {}


def test_agent_cwd_survives_a_snapshot_and_is_published():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(cmd="claude", pid=4242, cwd="/repo")])
    assert reg.set_agent_cwd("s1", "/repo/.worktrees/feat") is True
    assert reg.set_agent_cwd("s1", "/repo/.worktrees/feat") is False  # idempotent
    assert reg.set_agent_cwd("s1", None) is False                     # nothing to learn
    reg.apply_snapshot([raw(cmd="claude", pid=4242, cwd="/repo", title="busy")])
    assert reg.get("s1").agent_cwd == "/repo/.worktrees/feat"
    assert reg.get("s1").to_json()["agentCwd"] == "/repo/.worktrees/feat"


def test_a_moved_or_closed_tab_cannot_supply_the_old_windows_directory():
    reg = SessionRegistry()
    stay = raw(sid="stay", win="one")
    moved = raw(sid="move", win="two", active=True)
    reg.apply_snapshot([stay, raw(sid="move", win="one", tab=1, active=True)])
    reg.apply_snapshot([stay, moved])
    assert reg.active_for_window("one") is None
    assert reg.active_for_window("two") == "move"
    reg.apply_snapshot([stay, raw(sid="new", win="two")])
    assert reg.active_for_window("two") is None


def test_ordered_reads_keep_pane_ties_and_resolve_current_objects():
    reg = SessionRegistry()
    b = raw(sid="b", win="one", pid=1, aiterm_task="t")
    a = raw(sid="a", win="one", pid=2, aiterm_task="t")
    reg.apply_snapshot([b, a])
    reg.apply_snapshot([a, raw(sid="b", win="one", pid=3, aiterm_task="t")])
    assert [s.session_id for s in reg.all()] == ["b", "a"]
    assert reg.all()[0] is reg.get("b") is reg.for_task("t")[0]
    assert reg.all()[0].job_pid == 3
    reg.all().clear()
    assert len(reg.all()) == 2


def test_active_session_is_remembered_per_window():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", tab=0, cmd="claude"), raw(sid="s2", tab=1, active=True)])
    assert reg.active_for_window("w1") == "s2"
    assert reg.get("s2").to_json()["active"] is True
    assert reg.get("s1").to_json()["active"] is False
    # A snapshot that marks nothing active (iTerm2 not frontmost) keeps the last answer.
    reg.apply_snapshot([raw(sid="s1", tab=0, cmd="claude"), raw(sid="s2", tab=1)])
    assert reg.active_for_window("w1") == "s2"
    # A window that goes away takes its answer with it.
    reg.apply_snapshot([])
    assert reg.active_for_window("w1") is None


def test_set_context_reports_only_real_changes():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x")])
    assert reg.get("a").context_percent is None
    assert reg.set_context("a", 42) is True and reg.get("a").context_percent == 42
    # Unchanged: the statusline ticks constantly and must not broadcast a no-op.
    assert reg.set_context("a", 42) is False
    assert reg.set_context("a", 43) is True
    assert reg.set_context("missing", 10) is False


def test_context_percent_is_published_on_the_session():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x")])
    reg.set_context("a", 42)
    assert reg.get("a").to_json()["contextPercent"] == 42


def test_context_survives_the_next_iterm_snapshot():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x")])
    reg.set_context("a", 42)

    assert reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/y")]).changed == ["a"]

    assert reg.get("a").context_percent == 42
    assert reg.get("a").to_json()["contextPercent"] == 42


def test_a_claudes_transcript_goes_with_its_process():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x")])
    reg.set_transcript("a", "/p/c.jsonl")
    assert not reg.set_transcript("a", None), "no transcript named leaves the last one standing"

    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x", title="busy")])
    assert reg.get("a").transcript == "/p/c.jsonl"

    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=2, cwd="/x")])
    assert reg.get("a").transcript is None


def test_context_does_not_cross_providers_when_a_tab_starts_another_agent():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=1, cwd="/x")])
    reg.set_context("a", 42)

    diff = reg.apply_snapshot([raw(sid="a", cmd="codex", pid=2, cwd="/x")])

    assert reg.get("a").agent == "codex"
    assert reg.get("a").context_percent is None
    assert (diff.changed, diff.replaced) == (["a"], ["a"])


def test_a_shell_tab_drops_the_exited_agents_metadata():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=100, cwd="/repo")])
    reg.set_agent_cwd("a", "/repo/.worktrees/feat")
    reg.set_state("a", "done")

    reg.apply_snapshot([raw(sid="a", cmd="-zsh", pid=200, cwd="/repo")])

    s = reg.get("a")
    assert (s.agent, s.agent_cwd) == ("shell", None)
    # The state is the status engine's to settle: an unseen `done` stays until then -- which, for a
    # tab back at its shell, is the same tick (StatusEngine.agent_exited).
    assert s.state == "done"


def test_the_same_agent_under_a_new_process_starts_without_the_old_metadata():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=100, cwd="/repo")])
    reg.set_agent_cwd("a", "/repo/.worktrees/feat")

    reg.apply_snapshot([raw(sid="a", cmd="claude", pid=300, cwd="/repo")])
    assert reg.get("a").agent_cwd is None


def test_a_title_only_change_is_no_change_but_the_registry_keeps_the_new_title():
    """A Codex spinner turns on almost every poll. Clients do not read the title, so announcing
    each turn only has them decode and discard it; the status engine, which does, reads it from
    the registry."""
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", cmd="codex", title="⠋ repo")])

    diff = reg.apply_snapshot([raw(sid="s1", cmd="codex", title="⠙ repo")])

    assert (diff.opened, diff.changed, diff.closed, diff.replaced) == ([], [], [], [])
    assert reg.get("s1").title == "⠙ repo"


def test_a_title_change_alongside_another_change_keeps_the_internal_title():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="s1", cmd="codex", title="⠋ repo", cwd="/a")])

    diff = reg.apply_snapshot([raw(sid="s1", cmd="codex", title="⠙ repo", cwd="/b")])

    assert diff.changed == ["s1"]
    assert reg.get("s1").title == "⠙ repo"


def test_a_conversation_survives_a_snapshot_and_goes_with_its_process():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(cmd="claude", pid=4242)])
    assert reg.set_conversation("s1", "c-1") is True
    assert reg.set_conversation("s1", "c-1") is False   # idempotent
    assert reg.set_conversation("s1", None) is False    # nothing to learn
    reg.apply_snapshot([raw(cmd="claude", pid=4242, title="busy")])
    assert reg.get("s1").to_json()["conversationId"] == "c-1"
    # Another process in the tab is another conversation.
    diff = reg.apply_snapshot([raw(cmd="claude", pid=5151)])
    assert diff.replaced == ["s1"] and reg.get("s1").conversation_id is None


def test_the_cli_version_goes_with_the_agents_process():
    reg = SessionRegistry()
    reg.apply_snapshot([raw(cmd="claude", pid=7)])
    assert reg.set_cli_version("s1", "2.1.301") is True
    assert reg.set_cli_version("s1", "2.1.301") is False
    assert reg.set_cli_version("s1", None) is False and reg.set_cli_version("s1", "") is False
    assert reg.apply_snapshot([raw(cmd="claude", pid=7)]).changed == [], "never compared, never announced"
    reg.apply_snapshot([raw(cmd="claude", pid=7, cwd="/elsewhere")])
    assert reg.get("s1").cli_version == "2.1.301", "the same process, its tab changed"
    assert "cliVersion" not in reg.get("s1").to_json() and "cli_version" not in reg.get("s1").to_json()
    reg.apply_snapshot([raw(cmd="claude", pid=8, cwd="/elsewhere")])
    assert reg.get("s1").cli_version is None, "another process reports its own"
    assert reg.set_cli_version("s404", "2.1.301") is False


def test_task_index_tracks_moves_retags_replacements_and_closures(monkeypatch):
    reg = SessionRegistry()
    reg.apply_snapshot([raw(sid="b", win="w2", tab=1, aiterm_task="t1"),
                        raw(sid="a", win="w1", aiterm_task="t1"), raw(sid="c", win="w2", tab=1, aiterm_task="t1")])

    def unexpected_sort():
        raise AssertionError("a task lookup sorted the whole registry")

    monkeypatch.setattr(reg, "all", unexpected_sort)
    assert [s.session_id for s in reg.for_task("t1")] == ["a", "b", "c"]
    reg.apply_snapshot([raw(sid="b", win="w0", tab=2, aiterm_task="t2"),
                        raw(sid="c", win="w1", aiterm_task="t1"), raw(sid="a", win="w1", pid=200, aiterm_task="t1")])
    assert [s.session_id for s in reg.for_task("t1")] == ["a", "c"]  # Stable pane ties use first-seen order.
    assert [s.session_id for s in reg.for_task("t2")] == ["b"]
    assert reg.for_task("t1")[0] is reg.get("a")
    reg.apply_snapshot([])
    assert reg.for_task("t1") == reg.for_task("t2") == []


def test_wait_reason_follows_the_wait_and_its_owner():
    reg = SessionRegistry()
    tab = raw(cmd="claude", aiterm_task="t1")
    tab.program_status, tab.status_detail = "Waiting", "Approve edit"
    reg.apply_snapshot([tab])

    def sample():
        generations = reg.wait_generations()
        reg.apply_snapshot([tab])
        reg.update_wait_details([tab], generations)
        return reg.get("s1").status_detail

    assert sample() is None  # The terminal alone cannot make the agent wait.
    reg.set_state("s1", "needsInput")
    assert sample() == "Approve edit"
    reg.set_conversation("s1", "first")
    assert sample() == "Approve edit"
    reg.set_conversation("s1", "next")
    assert reg.get("s1").status_detail is None and sample() is None
    tab.status_detail = "Choose a file"
    assert sample() == "Choose a file"
    reg.set_state("s1", "working")
    assert reg.get("s1").status_detail is None
    reg.set_state("s1", "needsInput")
    assert sample() is None
    tab.program_status = "working"
    assert sample() is None
    tab.program_status = "waiting"
    assert sample() == "Choose a file"
    tab.job_pid = 200
    assert sample() is None and sample() is None
    tab.status_detail = "Confirm"
    assert sample() == "Confirm"
    tab.user_vars.clear()
    assert sample() is None and sample() is None
    tab.user_vars["aiterm_project"] = "p"
    assert sample() is None and sample() is None
    tab.status_detail = "Sign in"
    assert sample() == "Sign in"
    tab.command_line = "-zsh"
    assert sample() is None and sample() is None
    reg.apply_snapshot([])
    assert reg.wait_generations() == {}


def test_wait_sample_cannot_cross_an_intervening_hook_even_if_the_state_returns():
    reg = SessionRegistry()
    tab = raw(cmd="codex", aiterm_task="t1")
    tab.program_status, tab.status_detail = "waiting", "Old"
    reg.apply_snapshot([tab])
    reg.set_state("s1", "needsInput")
    before = reg.wait_generations()
    reg.set_state("s1", "working")
    reg.set_state("s1", "needsInput")
    assert not reg.update_wait_details([tab], before)
    assert reg.get("s1").status_detail is None
