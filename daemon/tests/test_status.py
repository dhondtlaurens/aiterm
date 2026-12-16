import pytest
from aitermd import status
from aitermd.agents import claude, codex
from aitermd.agents.claude import parse_claude_hook
from aitermd.events import ShellReading, ShellTask, TranscriptTail
from aitermd.events import HookEvent
from aitermd.models import BackgroundJob, RawSession, StoppedOn
from aitermd.sessions import SessionRegistry
from aitermd.status import Evidence, StatusEngine
from tests.builders import without_runs


class Clock:
    def __init__(self) -> None:
        self.now = 100.0

    def __call__(self) -> float:
        return self.now


def test_child_description_only_enriches_current_counted_generation(eng):
    engine, registry = eng
    labels = (("child", "Inspect fixture"),)
    assert engine.apply_child_labels("s2", labels, {}) == []
    engine.apply_event("s2", hook("subagentStart", "child", subagent_label="default"))
    generations = engine.child_generations("s2")
    assert engine.apply_child_labels("s2", labels, generations) == ["s2"]
    assert work(registry, "s2") == [{"kind": "subagent", "text": "default", "holdsTurn": False, "idle": False,
                                    "displayLabel": "Inspect fixture"}]
    assert registry.get("s2").state == "working"
    engine.apply_event("s2", hook("subagentStop", "child"))
    assert engine.apply_child_labels("s2", labels, generations) == []
    assert work(registry, "s2") == []
    engine.apply_event("s2", hook("subagentStart", "child", subagent_label="default"))
    assert engine.apply_child_labels("s2", labels, generations) == []
    assert engine.apply_child_labels("s2", labels, engine.child_generations("s2")) == []
    assert work(registry, "s2") == [{"kind": "subagent", "text": "default", "holdsTurn": False, "idle": False}]


# When a session file was written, for a test about what it says rather than about its age: after
# any hook the engine's clock has stamped.
FRESH = 1000.0


def hook(kind, subagent_id=None, **fields):
    """A hook that reports `kind`: the engine reads only what it says of the turn, not whose it is."""
    return HookEvent("claude", kind, None, None, subagent_id=subagent_id, **fields)


def claude_file(engine, session_id, file_status, written_at):
    """A Claude session file written at `written_at` with `file_status`, as the tick maps it: a status
    Claude's mapping does not know applies nothing."""
    evidence = claude.file_evidence(file_status, written_at)
    return [] if evidence is None else engine.apply_evidence(session_id, evidence)


def codex_title(engine, session_id, title):
    """A Codex tab's title, read by the tick now."""
    return engine.apply_evidence(session_id, codex.title_evidence(title, engine._clock()))


def codex_rollout(engine, session_id, state, at):
    """A turn boundary a Codex rollout recorded at `at`."""
    return engine.apply_evidence(session_id, codex.rollout_evidence((state, at)))


@pytest.fixture
def clock():
    return Clock()


@pytest.fixture
def eng(clock):
    reg = SessionRegistry()
    reg.apply_snapshot([RawSession("s1", "w1", 0, "claude", 1, "", "/x", {"aiterm_task": "t1"}),
                        RawSession("s2", "w1", 1, "codex", 2, "", "/x", {})])
    return StatusEngine(reg, clock), reg


@pytest.mark.parametrize("sequence,expected", [
    (["working"], "working"),
    (["working", "needsInput"], "needsInput"),
    (["working", "needsInput", "working"], "working"),
    (["working", "done"], "done"),
    (["working", "needsInput", "done"], "done"),
])
def test_hook_signal_transitions(eng, sequence, expected):
    engine, reg = eng
    for kind in sequence:
        engine.apply_event("s1", hook(kind))
    assert reg.get("s1").state == expected


def work(reg, session_id="s1"):
    return without_runs(reg.get(session_id).to_json()["work"])


def item(kind, text, holds_turn):
    return {"kind": kind, "text": text, "holdsTurn": holds_turn, "idle": False}


def stop(*tasks):
    return parse_claude_hook({"hook_event_name": "Stop", "session_id": "conversation", "background_tasks": list(tasks)})


@pytest.mark.parametrize("state", ["working", "needsInput"])
def test_counted_children_are_shown_without_holding_the_turn(eng, state):
    engine, reg = eng
    engine.apply_event("s1", hook(state))
    assert engine.apply_event("s1", hook("subagentStart", "child-1")) == ["s1"]
    assert reg.get("s1").state == state
    assert reg.get("s1").stop_work == ()
    assert work(reg) == [item("subagent", "Subagent", False)]
    assert engine.apply_event("s1", hook("subagentStop", "child-1")) == ["s1"]
    assert reg.get("s1").state == state
    assert work(reg) == []


def test_a_new_conversation_does_not_show_old_counted_children(eng):
    engine, reg = eng
    engine.apply_metadata("s1", conversation="first")
    engine.apply_event("s1", hook("subagentStart", "old"))
    engine.apply_metadata("s1", conversation="second")
    engine.release_dead_subagents({})
    assert work(reg) == []
    engine.apply_event("s1", hook("subagentStart", "current", subagent_label="explorer"))
    assert work(reg) == [item("subagent", "explorer", False)]
    assert reg.get("s1").state == "working"  # What is shown does not rewrite the status engine's decisions.


def test_first_claude_conversation_binding_hides_work_from_an_unidentified_parent(eng):
    engine, reg = eng
    engine.observe_process("s1", 90)
    engine.apply_metadata("s1", transcript="/parent.jsonl")
    engine.apply_event("s1", hook("subagentStart", "unplaced"))
    assert work(reg) == [item("subagent", "Subagent", False)]
    engine.apply_metadata("s1", conversation="first")
    assert work(reg) == []
    assert engine.turn("s1").work_since == 90


@pytest.mark.parametrize("source", ["clear", "resume"])
def test_claude_adoption_only_applies_to_the_initial_conversation(eng, clock, source):
    engine, reg = eng
    engine.observe_process("s1", 90)
    engine.apply_metadata("s1", conversation="first", transcript="/parent.jsonl")
    reader = claude.BackgroundTranscripts()
    pending = claude.background_plan(engine, reader, reg.all())
    engine.confirm_process_start("s1", 80)
    # A background read that began with the fallback can no longer publish its result.
    assert pending.current_key(reg.get("s1")) != pending.keys["s1"]
    engine.apply_event("s1", parse_claude_hook({"hook_event_name": "SessionStart", "source": "compact"}))
    engine.apply_metadata("s1", conversation="first", transcript="/parent.jsonl")
    engine.confirm_process_start("s1", 70)
    assert engine.turn("s1").work_since == 80
    engine.apply_metadata("s1", conversation="second", transcript="/second.jsonl")
    engine.apply_event("s1", hook("working"))
    engine.apply_metadata("s1", transcript="/second.jsonl")
    engine.confirm_process_start("s1", 80)
    assert engine.turn("s1").work_since is None
    clock.now = 110
    engine.apply_event("s1", parse_claude_hook({"hook_event_name": "SessionStart", "source": source}))
    engine.confirm_process_start("s1", 80)
    assert engine.turn("s1").work_since == 110


def test_a_reader_shell_is_shown_and_the_stop_listing_it_holds_the_turn(eng, clock):
    engine, reg = eng
    engine.apply_event("s1", hook("sessionStart"))
    engine.apply_event("s1", hook("working"))
    shell = BackgroundJob("shell", "npm test", task_id="job1")
    reading = ShellReading((ShellTask(shell, 101),), frozenset())
    assert engine.apply_shell_reading("s1", reading) == ["s1"]
    assert reg.get("s1").stop_work == () and reg.get("s1").state == "working"
    assert work(reg) == [item("shell", "npm test", False)]
    clock.now = 103
    engine.apply_event("s1", hook("done", background_work=(shell,), display_shells=(shell,)))
    assert work(reg) == [item("shell", "npm test", True)]
    engine.apply_shell_reading("s1", None)
    assert reg.get("s1").shown_shells is None
    assert work(reg) == [item("shell", "npm test", True)]
    assert reg.get("s1").stop_work == (shell,) and reg.get("s1").state == "done"


def test_an_unavailable_shell_source_falls_back_to_stop_shells_once_the_turn_ended(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    shell = BackgroundJob("shell", "npm test", task_id="job1")
    reading = ShellReading((ShellTask(shell, 101),), frozenset())
    engine.apply_shell_reading("s1", reading)
    assert reg.get("s1").shown_shells is None and work(reg) == []
    engine.apply_event("s1", hook("sessionStart"))
    unknown = BackgroundJob("shell", "other job", task_id="unknown")
    engine.apply_event("s1", hook("done", background_work=(unknown,), display_shells=(unknown,)))
    engine.apply_shell_reading("s1", reading)
    assert reg.get("s1").shown_shells is None
    assert work(reg) == [item("shell", "other job", True)]


def test_the_stop_order_comes_first_with_the_readers_texts_then_what_it_did_not_list(eng, clock):
    engine, reg = eng
    engine.apply_event("s1", hook("sessionStart"))
    engine.apply_event("s1", hook("subagentStart", "c1", subagent_label="explorer"))
    clock.now = 110
    engine.apply_event("s1", stop(
        {"type": "shell", "id": "a", "command": "npm test", "status": "running"},
        {"type": "subagent", "id": "c1", "description": "Review the fix", "status": "running"},
        {"type": "monitor", "id": "ci", "description": "Watch CI", "status": "running"},
        {"type": "shell", "id": "b", "command": "npm test", "status": "running"}))
    engine.apply_event("s1", hook("subagentStart", "c2", subagent_label="explorer"))
    engine.apply_shell_reading("s1", ShellReading((ShellTask(BackgroundJob("shell", "npm test -- b", task_id="b"), 105),
                                                  ShellTask(BackgroundJob("shell", "npm run lint", task_id="c"), 111),
                                                  ShellTask(BackgroundJob("shell", "npm test -- a", task_id="a"), 101)),
                                                 frozenset()))
    assert reg.get("s1").state == "working"  # Completion deferred to the children.
    # The parent works on: the monitor is left out until its turn ends.
    assert work(reg) == [item("shell", "npm test -- a", True), item("subagent", "Review the fix", True),
                         item("shell", "npm test -- b", True), item("subagent", "explorer", False),
                         item("shell", "npm run lint", False)]
    engine.apply_event("s1", parse_claude_hook({"hook_event_name": "Stop", "background_tasks": [
        {"type": "shell", "command": "unknown ID", "status": "running"}]}))
    engine.apply_shell_reading("s1", ShellReading((), frozenset()))
    assert reg.get("s1").state == "done" and reg.get("s1").shown_shells is None
    assert work(reg) == [item("shell", "unknown ID", True)]


def test_a_stop_holds_its_subagent_while_the_parent_works_and_all_its_work_once_the_turn_is_done(eng, clock):
    engine, reg = eng
    engine.apply_event("s1", hook("sessionStart"))
    engine.apply_event("s1", hook("subagentStart", "c1"))
    clock.now = 110
    engine.apply_event("s1", stop(
        {"type": "subagent", "id": "c1", "description": "Review the fix", "status": "running"},
        {"type": "shell", "id": "b1", "command": "npm run dev", "status": "running"},
        {"type": "monitor", "id": "m1", "description": "Watch CI", "status": "running"}))
    assert reg.get("s1").state == "working"
    assert work(reg) == [item("subagent", "Review the fix", True)]
    assert engine.apply_event("s1", hook("subagentStop", "c1")) == ["s1"]
    assert reg.get("s1").state == "done"
    # The child that ended leaves the Stop's list; the rest holds the turn in the Stop's order.
    assert work(reg) == [item("shell", "npm run dev", True), item("monitor", "Watch CI", True)]
    engine.apply_shell_reading("s1", ShellReading((ShellTask(BackgroundJob("shell", "npm run dev", task_id="b1"), 101),
                                                  ShellTask(BackgroundJob("shell", "npm test", task_id="b2"), 120)),
                                                 frozenset()))
    assert work(reg) == [item("shell", "npm run dev", True), item("monitor", "Watch CI", True),
                         item("shell", "npm test", False)]


def test_a_stop_shell_the_reader_saw_end_holds_the_turn_until_the_next_hook(eng, clock):
    engine, reg = eng
    engine.apply_event("s1", hook("sessionStart"))
    engine.apply_event("s1", hook("working"))
    clock.now = 110
    engine.apply_event("s1", stop({"type": "shell", "id": "b1", "command": "npm run dev", "status": "running"}))
    assert engine.apply_shell_reading("s1", ShellReading((), frozenset({"b1"}))) == ["s1"]
    assert reg.get("s1").shown_shells == () and reg.get("s1").state == "done"
    assert work(reg) == [item("shell", "npm run dev", True)]
    engine.apply_event("s1", hook("working"))
    assert work(reg) == []


def test_claude_file_status_mapping(eng):
    engine, reg = eng
    assert claude_file(engine, "s1", "idle", FRESH) == []          # idle at start: nothing
    claude_file(engine, "s1", "thinking", FRESH)
    assert reg.get("s1").state == "working"
    claude_file(engine, "s1", "waiting", FRESH)
    assert reg.get("s1").state == "needsInput"
    claude_file(engine, "s1", "busy", FRESH)
    claude_file(engine, "s1", "idle", FRESH)
    assert reg.get("s1").state == "done"


@pytest.mark.parametrize("start_state,file_status,expected", [
    ("needsInput", "busy", "working"),
    ("needsInput", "thinking", "working"),
    ("needsInput", "running", "working"),
    ("needsInput", "waiting", "needsInput"),
    ("needsInput", "idle", "done"),
    ("working", "idle", "done"),
])
def test_claude_file_status_tracks_resume_after_input(eng, start_state, file_status, expected):
    engine, reg = eng
    reg.set_state("s1", start_state)
    claude_file(engine, "s1", file_status, FRESH)
    assert reg.get("s1").state == expected


def test_codex_title_spinner(eng):
    engine, reg = eng
    codex_title(engine, "s2", "⠋ acme-web")
    assert reg.get("s2").state == "working"
    codex_title(engine, "s2", "acme-web")
    assert reg.get("s2").state == "done"
    assert codex_title(engine, "s2", "acme-web") == []


def test_codex_title_without_spinner_waits_for_background_subagent(eng):
    engine, reg = eng
    codex_title(engine, "s2", "⠋ acme-web")
    engine.apply_event("s2", hook("subagentStart", "child-1"))
    engine.apply_event("s2", hook("subagentStart", "child-2"))
    codex_title(engine, "s2", "acme-web")
    assert reg.get("s2").state == "working"
    engine.apply_event("s2", hook("subagentStop", "child-1"))
    assert reg.get("s2").state == "working"
    engine.apply_event("s2", hook("subagentStop", "child-2"))
    assert reg.get("s2").state == "done"


def test_claude_idle_file_waits_for_background_subagent(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    claude_file(engine, "s1", "idle", FRESH)
    assert reg.get("s1").state == "working"
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "done"


def test_a_new_prompt_is_not_completed_by_the_previous_turns_deferred_done(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("done"))  # deferred: the child is still running
    engine.apply_event("s1", hook("working"))  # the next prompt, before the child reports back
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "working"


def test_session_start_forgets_a_subagent_whose_stop_was_lost(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "lost"))
    engine.apply_event("s1", hook("sessionStart"))
    claude_file(engine, "s1", "idle", FRESH)
    assert reg.get("s1").state == "done"


def test_a_replaced_process_forgets_the_previous_turns_subagents(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "lost"))
    engine.apply_event("s1", hook("done"))
    engine.reset_turn("s1")
    engine.apply_event("s1", hook("working"))
    claude_file(engine, "s1", "idle", FRESH)
    assert reg.get("s1").state == "done"
    engine.apply_event("s1", hook("subagentStop", "lost"))
    assert reg.get("s1").state == "done"


@pytest.mark.parametrize("start_state", ["idle", "done"])
def test_a_claude_file_saying_done_changes_nothing_on_a_turn_not_under_way_without_children(eng, clock, start_state):
    engine, reg = eng
    reg.set_state("s1", start_state)
    reg.set_stopped_on("s1", StoppedOn("rate_limit", at=clock.now))
    assert engine.apply_evidence("s1", Evidence("done", FRESH, claude.SESSION_FILE_RULES)) == []
    assert (reg.get("s1").state, reg.get("s1").stopped_on) == (start_state, StoppedOn("rate_limit", at=clock.now))
    assert engine.turn("s1") is None


@pytest.mark.parametrize("start_state", ["working", "needsInput", "done"])
def test_an_unknown_claude_file_status_is_ignored(eng, start_state):
    engine, reg = eng
    reg.set_state("s1", start_state)
    assert claude_file(engine, "s1", "compacting", FRESH) == []
    assert reg.get("s1").state == start_state


def test_needs_input_wins_over_background_subagent_completion(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("needsInput"))
    engine.apply_event("s1", hook("done"))
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "needsInput"


def test_claude_idle_file_does_not_hide_needs_input_while_child_runs(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("needsInput"))
    claude_file(engine, "s1", "idle", FRESH)
    assert reg.get("s1").state == "needsInput"


def test_codex_spinner_restores_working_after_input(eng):
    engine, reg = eng
    engine.apply_event("s2", hook("needsInput"))
    codex_title(engine, "s2", "⠋ acme-web")
    assert reg.get("s2").state == "working"


def test_codex_title_without_spinner_keeps_needs_input(eng):
    engine, reg = eng
    engine.apply_event("s2", hook("needsInput"))
    codex_title(engine, "s2", "acme-web")
    assert reg.get("s2").state == "needsInput"


def test_mark_seen_and_agent_exit(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("done"))
    assert engine.mark_seen("t1") == ["s1"] and reg.get("s1").state == "idle"
    engine.apply_event("s2", hook("needsInput"))
    assert engine.agent_exited("s2") == ["s2"] and reg.get("s2").state == "idle"


def test_unknown_session_is_ignored(eng):
    engine, _ = eng
    assert engine.apply_event("nope", hook("working")) == []


def test_context_signal_stays_with_its_provider_without_touching_state(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    assert engine.apply_metadata("s1", context=42) == ["s1"]
    assert reg.get("s1").context_percent == 42 and reg.get("s1").state == "working"
    assert reg.get("s2").context_percent is None and reg.get("s2").state == "idle"
    assert engine.apply_metadata("s1", context=42) == []


def test_each_tab_of_a_task_keeps_its_own_context_reading():
    reg = SessionRegistry()
    reg.apply_snapshot([
        RawSession("a", "w1", 0, "codex", 1, "", "/x", {"aiterm_task": "t1"}),
        RawSession("b", "w1", 1, "codex", 2, "", "/x", {}),
    ])
    engine = StatusEngine(reg, Clock())

    assert engine.apply_metadata("a", context=89) == ["a"]
    assert engine.apply_metadata("b", context=12) == ["b"]
    assert engine.apply_metadata("a", context=90) == ["a"]
    assert [session.context_percent for session in reg.for_task("t1")] == [90, 12]
    assert engine.apply_metadata("a", context=90) == []


def test_a_new_conversation_in_the_tab_drops_the_previous_ones_fill(eng):
    engine, reg = eng
    engine.apply_metadata("s2", conversation="thread-a", context=80)
    assert engine.apply_metadata("s2", conversation="thread-b") == ["s2"]
    assert reg.get("s2").context_percent is None
    engine.apply_metadata("s2", conversation="thread-b", context=3)
    assert reg.get("s2").context_percent == 3
    assert engine.apply_metadata("s2", conversation=None) == []
    assert reg.get("s2").context_percent == 3


def test_a_reading_that_names_the_new_conversation_survives_its_start(eng):
    # A resumed Claude's status line can arrive before its SessionStart: its reading is already the new one's.
    engine, reg = eng
    engine.apply_metadata("s1", conversation="old", context=80, context_conversation="old")
    engine.apply_metadata("s1", context=10, context_conversation="resumed")
    engine.apply_metadata("s1", conversation="resumed")
    assert reg.get("s1").conversation_id == "resumed" and reg.get("s1").context_percent == 10


def test_a_keyed_tabs_context_reading_stays_its_own():
    reg = SessionRegistry()
    reg.apply_snapshot([
        RawSession("worker", "w1", 0, "claude", 1, "", "/x", {"aiterm_task": "t1"}),
        RawSession("helper", "w1", 1, "claude", 2, "", "/x", {"aiterm_tab": "review"}),
    ])
    reg.set_context("worker", 30)
    engine = StatusEngine(reg, Clock())

    assert engine.apply_metadata("helper", context=87) == ["helper"]
    assert reg.get("worker").context_percent == 30
    assert engine.apply_metadata("worker", context=40) == ["worker"]
    assert reg.get("helper").context_percent == 87


@pytest.mark.parametrize("before", ["idle", "done", "working"])
def test_a_closed_prompt_restores_the_state_it_interrupted(eng, before):
    engine, reg = eng
    reg.set_state("s1", before)
    assert engine.apply_event("s1", hook("promptStart")) == ["s1"]
    assert reg.get("s1").state == "needsInput"
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == before


def test_a_closed_prompt_keeps_the_completion_a_background_child_holds(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("done"))  # deferred: the child is still running
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "working"
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "done"


def test_a_prompt_opened_over_another_restores_the_state_before_the_first(eng):
    engine, reg = eng
    reg.set_state("s1", "done")
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("promptEnd"))
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "done"


def test_a_nested_prompt_closing_leaves_the_outer_one_visible(eng):
    engine, reg = eng
    reg.set_state("s1", "working")
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("promptStart"))
    assert engine.apply_event("s1", hook("promptEnd")) == []
    assert reg.get("s1").state == "needsInput", "the first prompt is still open"
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "working"


def test_a_completion_deferred_during_a_prompt_ends_the_turn_the_prompt_restores(eng):
    """The done a child defers is not a hook that says what the turn is doing now: the turn is
    still working, so the prompt keeps what it interrupted and the last child completes it."""
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("done"))  # deferred: the child is still running
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "needsInput", "the open prompt stays visible"
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "done"


def test_a_prompt_closing_before_the_deferred_completion_lands_restores_working(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("done"))  # deferred: the child is still running
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "working"
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "done"


def test_a_prompt_end_without_its_start_changes_nothing(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("needsInput"))
    assert engine.apply_event("s1", hook("promptEnd")) == []
    assert reg.get("s1").state == "needsInput"


def test_a_hook_during_a_prompt_supersedes_the_state_it_interrupted(eng):
    engine, reg = eng
    reg.set_state("s1", "working")
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("done"))
    assert engine.apply_event("s1", hook("promptEnd")) == []
    assert reg.get("s1").state == "done"


@pytest.mark.parametrize("kind,file_status", [
    ("needsInput", "busy"),     # a permission prompt, over the file of the turn it interrupted
    ("working", "idle"),        # a new prompt, over the file of the turn before
    ("done", "busy"),           # the end of the turn, before Claude rewrites its file
])
def test_a_session_file_older_than_the_last_hook_does_not_override_it(eng, clock, kind, file_status):
    engine, reg = eng
    engine.apply_event("s1", hook(kind))
    assert claude_file(engine, "s1", file_status, clock.now - 0.5) == []
    assert claude_file(engine, "s1", file_status, clock.now) == []
    assert reg.get("s1").state == kind


def test_a_session_file_written_after_the_last_hook_still_moves_the_row(eng, clock):
    engine, reg = eng
    engine.apply_event("s1", hook("needsInput"))
    # The prompt was answered: Claude marks its file busy again and no hook says so.
    assert claude_file(engine, "s1", "busy", clock.now + 0.5) == ["s1"]
    assert reg.get("s1").state == "working"


def test_a_codex_prompt_is_not_ended_before_its_spinner_first_appears(eng):
    engine, reg = eng
    engine.apply_event("s2", hook("working"))
    assert codex_title(engine, "s2", "acme-web") == []
    assert reg.get("s2").state == "working"
    codex_title(engine, "s2", "⠋ acme-web")
    codex_title(engine, "s2", "acme-web")
    assert reg.get("s2").state == "done"


def test_the_previous_turns_spinner_does_not_end_the_next_prompt(eng):
    engine, reg = eng
    codex_title(engine, "s2", "⠋ acme-web")
    codex_title(engine, "s2", "acme-web")
    engine.apply_event("s2", hook("working"))
    codex_title(engine, "s2", "acme-web")
    assert reg.get("s2").state == "working"


def test_a_spinner_after_an_answered_prompt_lets_its_absence_end_the_turn(eng):
    engine, reg = eng
    engine.apply_event("s2", hook("working"))
    engine.apply_event("s2", hook("needsInput"))
    codex_title(engine, "s2", "⠋ acme-web")
    codex_title(engine, "s2", "acme-web")
    assert reg.get("s2").state == "done"


def test_a_child_finishing_during_a_prompt_completes_the_turn_the_prompt_restores(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("working"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    engine.apply_event("s1", hook("done"))  # deferred: the child is still running
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("subagentStop", "child-1"))
    assert reg.get("s1").state == "needsInput", "the open prompt stays visible"
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "done"


@pytest.mark.parametrize("before", ["idle", "done"])
def test_a_child_starting_during_a_prompt_leaves_the_turn_working_once_it_closes(eng, before):
    engine, reg = eng
    reg.set_state("s1", before)
    engine.apply_event("s1", hook("promptStart"))
    engine.apply_event("s1", hook("subagentStart", "child-1"))
    assert reg.get("s1").state == "needsInput", "the open prompt stays visible"
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "working"


def test_a_done_seen_during_a_prompt_is_not_restored_unseen(eng):
    engine, reg = eng
    engine.apply_event("s1", hook("done"))
    engine.apply_event("s1", hook("promptStart"))
    assert engine.mark_seen("t1") == [], "the prompt is still what the row shows"
    engine.apply_event("s1", hook("promptEnd"))
    assert reg.get("s1").state == "idle"


# -- a Claude subagent that died without SubagentStop -------------------------------------------

TRANSCRIPT = "/p/sess/subagents/agent-c1.jsonl"


def _claude_engine(monotonic):
    """A Claude tab whose turn ended while child `c1` runs in the background: its Stop is deferred.
    The child started at wall-clock 100; Stop and read ordering uses `monotonic`."""
    reg = SessionRegistry()
    reg.apply_snapshot([RawSession("s1", "w1", 0, "claude", 1, "", "/x", {"aiterm_task": "t1"})])
    wall = Clock()
    eng = StatusEngine(reg, wall, monotonic=monotonic)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c1", subagent_transcript=TRANSCRIPT))
    eng.apply_event("s1", hook("done"))
    assert reg.get("s1").state == "working"
    return eng, reg, wall


def _tail(ended=False, written_at=200.0, ended_at=None):
    """A transcript as read: its end, by default, written at `written_at`."""
    ended_at = ended_at if ended_at is not None else written_at if ended else None
    return TranscriptTail(written_at=written_at, ended_at=ended_at)


def test_every_counted_childs_transcript_is_read(clock):
    # Its turn deferred or under way, the child is still at work.
    eng, reg, _ = _claude_engine(clock)
    assert eng.subagent_transcripts() == {TRANSCRIPT}
    eng.apply_event("s1", hook("working"))
    assert eng.subagent_transcripts() == {TRANSCRIPT}
    eng.apply_event("s1", hook("subagentStart", "c2"))   # no transcript to read
    assert eng.subagent_transcripts() == {TRANSCRIPT}


def test_a_child_whose_transcript_ends_interrupted_releases_the_deferred_done(clock):
    eng, reg, _ = _claude_engine(clock)
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)}) == ["s1"]
    assert reg.get("s1").state == "done"
    assert eng.subagent_transcripts() == set()


def test_a_quiet_child_of_a_turn_under_way_is_left_to_the_turns_stop(clock):
    # Neither deferred nor stopped: the turn's Stop says whether it still runs.
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    eng.release_dead_subagents({TRANSCRIPT: _tail()})
    clock.now += 60 * 60
    assert eng.release_dead_subagents({TRANSCRIPT: _tail()}) == []
    assert eng.turn("s1").children and reg.get("s1").state == "working"


def test_a_missing_transcript_keeps_it_working(clock):
    eng, reg, _ = _claude_engine(clock)
    assert eng.release_dead_subagents({}) == []
    clock.now += 60 * 60
    assert eng.release_dead_subagents({}) == []
    assert reg.get("s1").state == "working"


def test_a_late_real_subagent_stop_after_the_backstop_is_harmless(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)})
    eng.mark_seen("t1")
    assert eng.apply_event("s1", hook("subagentStop", "c1")) == []
    assert reg.get("s1").state == "idle"


def test_a_resent_subagent_start_re_adds_the_child(clock):
    # A stalled child resumed later fires SubagentStart again under the same agent_id.
    eng, reg, wall = _claude_engine(clock)
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)})
    wall.now = 300.0
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c1", subagent_transcript=TRANSCRIPT))
    eng.apply_event("s1", hook("done"))
    assert reg.get("s1").state == "working"
    # Its transcript still ends in the interruption from before the resume: that verdict is stale.
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True, written_at=200.0)})
    assert reg.get("s1").state == "working"
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True, written_at=301.0)}) == ["s1"]


def test_a_dead_child_waits_for_its_live_siblings(clock):
    eng, reg, _ = _claude_engine(clock)
    other = "/p/sess/subagents/agent-c2.jsonl"
    eng.apply_event("s1", hook("subagentStart", "c2", subagent_transcript=other))
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True), other: _tail()})
    assert reg.get("s1").state == "working" and eng.subagent_transcripts() == {other}
    eng.apply_event("s1", hook("subagentStop", "c2"))
    assert eng.release_dead_subagents({other: _tail(ended=True)}) == ["s1"]


def test_a_child_without_a_transcript_is_never_released(clock):
    # Codex and PI children, and a Claude hook without transcript_path: nothing to read.
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("subagentStart", "c2"))
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)})
    assert reg.get("s1").state == "working"


def test_a_stop_that_no_longer_lists_a_child_drops_it(clock):
    # Claude woke the parent to say the child failed; that turn's Stop lists no such task.
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    assert eng.apply_event("s1", hook("done", running_subagents=frozenset())) == ["s1"]
    assert reg.get("s1").state == "done"
    assert eng.apply_event("s1", hook("subagentStop", "c1")) == []


def test_a_stop_that_drops_the_last_child_lands_the_deferred_done(clock):
    # No UserPromptSubmit came between: the earlier deferred done is the one that lands.
    eng, reg, _ = _claude_engine(clock)
    assert eng.apply_event("s1", hook("done", running_subagents=frozenset({"b1"}))) == ["s1"]
    assert reg.get("s1").state == "done"


def test_a_stop_that_lists_the_child_keeps_the_turn_working(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    assert eng.apply_event("s1", hook("done", running_subagents=frozenset({"c1"}))) == []
    assert reg.get("s1").state == "working"
    assert eng.subagent_transcripts() == {TRANSCRIPT}


def test_a_stop_drops_only_the_children_it_does_not_list(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c2", subagent_transcript="/p/sess/subagents/agent-c2.jsonl"))
    eng.apply_event("s1", hook("done", running_subagents=frozenset({"c2"})))
    assert reg.get("s1").state == "working"
    assert eng.subagent_transcripts() == {"/p/sess/subagents/agent-c2.jsonl"}
    eng.apply_event("s1", hook("subagentStop", "c2"))
    assert eng.release_dead_subagents({"/p/sess/subagents/agent-c2.jsonl": _tail(ended=True)}) == ["s1"]


def test_a_stop_without_a_list_proves_nothing(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("done", running_subagents=None))
    assert reg.get("s1").state == "working"


def test_a_stop_after_needs_input_ends_the_turn_as_without_children(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("needsInput"))
    eng.apply_event("s1", hook("done", running_subagents=frozenset()))
    assert reg.get("s1").state == "done", "a Stop says what the turn is doing now, as without children"


# -- a Claude subagent's SubagentStop -------------------------------------------------------------
# Claude Code fires a background child's SubagentStop when its turn ends, and then may run it on: it reminds a child
# that has not handed back its report (2.1.283 to 2.1.308 at least). Only the child's transcript tells which stop ended it.


def test_a_claude_childs_subagent_stop_ends_it_at_the_tick_that_reads_the_stop(clock):
    eng, reg, _ = _claude_engine(clock)
    assert eng.apply_event("s1", hook("subagentStop", "c1")) == []
    # Claude writes the stop's record a moment after the hook: a tick before then reads the child's last message.
    eng.release_dead_subagents({TRANSCRIPT: _tail()})
    assert reg.get("s1").state == "working"
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)}) == ["s1"]
    assert reg.get("s1").state == "done"


def test_a_claude_child_run_on_after_its_subagent_stop_keeps_the_row_working(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("subagentStop", "c1"))
    # The reminder and the stop's record, then the child answering it: nothing that ends it.
    for _ in range(2):
        eng.release_dead_subagents({TRANSCRIPT: _tail()})
    assert reg.get("s1").state == "working"
    assert eng.apply_event("s1", hook("subagentStop", "c1")) == []
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)}) == ["s1"]
    assert reg.get("s1").state == "done"


def test_a_subagent_stop_stands_when_the_childs_transcript_cannot_be_found(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("subagentStop", "c1"))
    eng.subagent_transcripts()
    assert eng.release_dead_subagents({TRANSCRIPT: None}) == ["s1"]
    assert reg.get("s1").state == "done"


def test_a_stopped_child_waits_while_its_transcript_goes_unread(clock):
    # A read that did not answer in time says nothing of the child.
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("subagentStop", "c1"))
    eng.subagent_transcripts()
    assert eng.release_dead_subagents({}) == []
    assert reg.get("s1").state == "working"


def test_a_read_begun_before_the_stop_says_nothing_of_a_transcript_it_did_not_find(clock):
    # The stop came while the transcripts were read: what the child wrote before it may not have been there yet.
    eng, reg, _ = _claude_engine(clock)
    assert eng.subagent_transcripts() == {TRANSCRIPT}
    clock.now += 0.5
    eng.apply_event("s1", hook("subagentStop", "c1"))
    assert eng.release_dead_subagents({TRANSCRIPT: None}) == []
    assert reg.get("s1").state == "working"
    clock.now += 2
    eng.subagent_transcripts()
    assert eng.release_dead_subagents({TRANSCRIPT: None}) == ["s1"]
    assert reg.get("s1").state == "done"


def test_a_resumed_childs_earlier_stop_reaching_the_file_late_does_not_end_it(clock):
    # Claude writes in batches: the stop that ended the earlier run can land after the resume's SubagentStart.
    eng, reg, wall = _claude_engine(clock)
    eng.apply_event("s1", hook("subagentStop", "c1"))
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)})
    wall.now = 300.0
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c1", subagent_transcript=TRANSCRIPT))
    eng.apply_event("s1", hook("done"))
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True, ended_at=299.98, written_at=300.05)})
    assert reg.get("s1").state == "working"


def test_a_child_that_stops_mid_turn_is_gone_before_its_parents_stop(clock):
    # A foreground child stops while its parent's turn runs; a Stop without `background_tasks` cannot drop it.
    reg = SessionRegistry()
    reg.apply_snapshot([RawSession("s1", "w1", 0, "claude", 1, "", "/x", {"aiterm_task": "t1"})])
    eng = StatusEngine(reg, Clock(), monotonic=clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c1", subagent_transcript=TRANSCRIPT))
    eng.apply_event("s1", hook("subagentStop", "c1"))
    assert eng.subagent_transcripts() == {TRANSCRIPT}
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)}) == ["s1"]  # The displayed child leaves; status stays working.
    assert reg.get("s1").state == "working"
    assert eng.apply_event("s1", hook("done")) == ["s1"]
    assert reg.get("s1").state == "done"


def test_a_resumed_childs_stop_is_not_ended_by_its_earlier_runs_record(clock):
    # SendMessage resumes a child that ended: SubagentStart comes again under its id (Claude Code 2.1.308).
    eng, reg, wall = _claude_engine(clock)
    eng.apply_event("s1", hook("subagentStop", "c1"))
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)})
    wall.now = 300.0
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c1", subagent_transcript=TRANSCRIPT))
    eng.apply_event("s1", hook("done"))
    eng.apply_event("s1", hook("subagentStop", "c1"))
    # Read before the resumed run's records reach the file: the earlier run's end, written at 200.
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)})
    assert reg.get("s1").state == "working"
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True, written_at=301.0)}) == ["s1"]


# -- what a turn that ended on its subagents waits on ---------------------------------------------

OTHER = "/p/sess/subagents/agent-c2.jsonl"
SHELL = BackgroundJob("shell", "scripts/test.sh")
REVIEW = BackgroundJob("subagent", "Review the fix", agent_id="c1")


def test_a_stop_lists_the_children_the_turn_waits_on_beside_its_other_work(clock):
    # One the daemon does not count holds nothing up, so it is left out.
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    stranger = BackgroundJob("subagent", "Not counted", agent_id="x9")
    stop = hook("done", background_work=(REVIEW, stranger, SHELL), running_subagents=frozenset({"c1", "x9"}))
    assert eng.apply_event("s1", stop) == ["s1"]
    assert reg.get("s1").stop_work == (REVIEW, SHELL) and reg.get("s1").state == "working"


def test_a_childs_end_takes_it_off_what_the_turn_waits_on(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("done", background_work=(REVIEW, SHELL), running_subagents=frozenset({"c1"})))
    eng.apply_event("s1", hook("subagentStop", "c1"))
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True)}) == ["s1"]
    assert reg.get("s1").stop_work == (SHELL,) and reg.get("s1").state == "done"


def test_a_child_that_ends_at_its_subagent_stop_is_taken_off_what_the_turn_waits_on_at_once(clock):
    # One with no transcript to read ends at its hook: the done it lands must not still list it.
    reg = SessionRegistry()
    reg.apply_snapshot([RawSession("s1", "w1", 0, "claude", 1, "", "/x", {"aiterm_task": "t1"})])
    eng = StatusEngine(reg, Clock(), monotonic=clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c2"))
    index = BackgroundJob("subagent", "Index the docs", agent_id="c2")
    eng.apply_event("s1", hook("done", background_work=(index, SHELL), running_subagents=frozenset({"c2"})))
    assert reg.get("s1").stop_work == (index, SHELL)
    assert eng.apply_event("s1", hook("subagentStop", "c2")) == ["s1"]
    assert (reg.get("s1").state, reg.get("s1").stop_work) == ("done", (SHELL,))


def test_a_new_conversation_takes_its_children_off_what_the_turn_waits_on(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("done", background_work=(REVIEW, SHELL), running_subagents=frozenset({"c1"})))
    assert eng.apply_event("s1", hook("sessionStart")) == ["s1"]
    assert reg.get("s1").stop_work == (SHELL,)


def test_counted_children_keep_working_until_their_transcripts_end(clock):
    # Counted children keep the turn working until their transcripts show they ended.
    reg = SessionRegistry()
    reg.apply_snapshot([RawSession("s1", "w1", 0, "claude", 1, "", "/x", {"aiterm_task": "t1"})])
    eng = StatusEngine(reg, Clock(), monotonic=clock)
    eng.apply_event("s1", hook("working"))
    eng.apply_event("s1", hook("subagentStart", "c1", subagent_transcript=TRANSCRIPT))
    eng.apply_event("s1", hook("subagentStart", "c2", subagent_transcript=OTHER))
    assert eng.release_dead_subagents({TRANSCRIPT: _tail(written_at=210.0), OTHER: _tail(written_at=230.0)}) == []
    assert reg.get("s1").state == "working"
    assert eng.release_dead_subagents({}) == [], "a read that did not answer changes nothing"
    eng.apply_event("s1", hook("subagentStop", "c2"))
    eng.release_dead_subagents({TRANSCRIPT: _tail(written_at=210.0), OTHER: _tail(ended=True, written_at=240.0)})
    eng.apply_event("s1", hook("subagentStop", "c1"))
    eng.release_dead_subagents({TRANSCRIPT: _tail(ended=True, written_at=250.0)})
    assert eng.subagent_transcripts() == set()


def test_a_new_conversation_forgets_its_children(clock):
    eng, reg, _ = _claude_engine(clock)
    eng.release_dead_subagents({TRANSCRIPT: _tail()})
    assert eng.apply_event("s1", hook("sessionStart")) == ["s1"]


# What Claude Code 2.1.299 draws in a folder it has not been told to trust, read back from iTerm2.
CLAUDE_TRUST_SCREEN = """\
 Accessing workspace:
 /Users/me/new-project
 Quick safety check: Is this a project you created or one you trust? (Like your
 own code, a well-known open source project, or work from your team). If not,
 take a moment to review what's in this folder first.
 ❯ 1. No, exit
   2. Yes, I trust this folder
 Enter to confirm · Esc to cancel
"""


@pytest.mark.parametrize("screen,expected", [
    (CLAUDE_TRUST_SCREEN, True),
    # Drawn with cursor moves for spaces, as a terminal without iTerm2's line model shows it.
    ("❯No,exit Yes,Itrustthisfolder Entertoconfirm·Esctocancel", True),
    # The older dialog's wording.
    (" Do you trust the files in this folder?\n ❯ 1. Yes, proceed\n   2. No, exit", True),
    ("> what does trust this folder mean?", False),
    ("", False),
])
def test_shows_trust_prompt(screen, expected):
    assert status.shows_trust_prompt("claude", screen) is expected


def test_shows_trust_prompt_knows_only_the_harnesses_that_have_one():
    assert not status.shows_trust_prompt("pi", CLAUDE_TRUST_SCREEN)


def test_a_trust_prompt_turns_an_idle_row_to_needs_input_and_back(eng):
    engine, reg = eng
    assert engine.apply_trust_prompt("s1", True) == ["s1"]
    assert reg.get("s1").state == "needsInput" and engine.showing_trust_prompt("s1")
    assert engine.apply_trust_prompt("s1", True) == []
    # Answered: the row was never in a turn, so it goes back to idle rather than done.
    assert engine.apply_trust_prompt("s1", False) == ["s1"]
    assert reg.get("s1").state == "idle" and not engine.showing_trust_prompt("s1")
    assert engine.apply_trust_prompt("s1", False) == []


@pytest.mark.parametrize("state", ["working", "done", "needsInput"])
def test_a_trust_prompt_is_only_read_into_an_idle_row(eng, state):
    engine, reg = eng
    reg.set_state("s1", state)
    assert engine.apply_trust_prompt("s1", True) == []
    assert reg.get("s1").state == state and not engine.showing_trust_prompt("s1")


def test_a_hook_ends_the_trust_prompt(eng):
    """Claude loads its hooks only once the folder is trusted, so any hook says the dialog is gone."""
    engine, reg = eng
    engine.apply_trust_prompt("s1", True)
    assert engine.apply_event("s1", hook("sessionStart")) == ["s1"]
    assert reg.get("s1").state == "idle" and not engine.showing_trust_prompt("s1")


def test_a_hook_after_the_trust_prompt_still_sets_its_own_state(eng):
    engine, reg = eng
    engine.apply_trust_prompt("s1", True)
    engine.apply_event("s1", hook("needsInput"))
    assert reg.get("s1").state == "needsInput" and not engine.showing_trust_prompt("s1")
    # So the tick that finds the dialog gone does not end the real input request.
    assert engine.apply_trust_prompt("s1", False) == []
    assert reg.get("s1").state == "needsInput"


def test_the_trust_prompt_outlives_a_new_process_in_the_tab_but_not_the_tab(eng):
    engine, reg = eng
    engine.apply_trust_prompt("s1", True)
    engine.reset_turn("s1")
    assert engine.showing_trust_prompt("s1")
    engine.forget_session("s1")
    assert not engine.showing_trust_prompt("s1")


def test_an_agent_exiting_from_its_trust_prompt_forgets_it(eng):
    engine, reg = eng
    engine.apply_trust_prompt("s1", True)
    engine.agent_exited("s1")
    assert reg.get("s1").state == "idle" and not engine.showing_trust_prompt("s1")


def test_codex_rollout_completion_recovers_missed_stop_and_spinner(eng, clock):
    engine, reg = eng
    engine.apply_event("s2", hook("working"))
    assert codex_title(engine, "s2", "Codex") == [], "no spinner was observed"
    assert codex_rollout(engine, "s2", "done", 101.25) == ["s2"]
    assert reg.get("s2").state == "done"
    assert codex_rollout(engine, "s2", "done", 101.25) == [], "one completion event"
    assert codex_rollout(engine, "s2", "working", 102.5) == ["s2"]
    assert reg.get("s2").state == "working"
    assert codex_rollout(engine, "s2", "done", 101.25) == [], "old completion cannot undo a later start"
    clock.now = 104.0
    engine.apply_event("s2", hook("needsInput"))
    assert codex_rollout(engine, "s2", "done", 103.0) == []
    assert reg.get("s2").state == "needsInput", "a newer hook wins"


def test_resumed_codex_ignores_completion_from_before_session_start(eng, clock):
    engine, reg = eng
    engine.apply_event("s2", hook("working"))
    clock.now = 110.0
    engine.apply_event("s2", hook("sessionStart"))
    assert codex_rollout(engine, "s2", "done", 105.0) == []
    assert reg.get("s2").state == "working"


def test_rollout_start_clears_the_previous_turns_deferred_completion(eng):
    engine, reg = eng
    engine.apply_event("s2", hook("working"))
    engine.apply_event("s2", hook("subagentStart", "child"))
    codex_rollout(engine, "s2", "done", 101.0)
    codex_rollout(engine, "s2", "working", 102.0)
    engine.apply_event("s2", hook("subagentStop", "child"))
    assert reg.get("s2").state == "working"


def test_child_shell_keeps_its_label_when_the_parent_is_unread_or_lists_the_same_job(eng):
    from aitermd.models import JobRun, work_items
    engine, registry = eng
    engine.apply_metadata("s1", conversation="initial")
    engine.apply_event("s1", hook("working"))
    shell = JobRun("task", "shell", "sleep 10", 120, owner=("watcher", 110), owner_label="Watch")
    engine.apply_child_shells("s1", (shell,), ())
    session = registry.get("s1")
    assert session.jobs is None
    assert [item.owner_label for item in work_items(session)] == ["Watch"]
    engine.apply_job_runs("s1", (JobRun("task", "shell", "sleep 10", 120),))
    assert session.jobs == (shell,)
    assert [item.owner_label for item in work_items(session)] == ["Watch"]
    engine.apply_metadata("s1", conversation="next")
    assert not work_items(session) and not session.jobs
