import asyncio

import pytest

from aitermd.agents.claude import ClaudeSessionFiles
from aitermd.agents.codex import CodexThreads
from aitermd.hook_router import HookRouter
from aitermd.models import RawSession
from aitermd.publisher import Publisher
from aitermd.resolver import SessionResolver
from aitermd.sessions import SessionRegistry
from aitermd.status import StatusEngine
from aitermd.usage import UsageStore
from tests.builders import adapters_for


class Hooks:
    """A HookRouter over a registry the test fills directly: no sockets, no iTerm2. Every event it
    publishes is recorded in `events`."""

    def __init__(self, tmp_path):
        self.ticks = 0
        self.on_tick = None
        self.registry, self.usage = SessionRegistry(), UsageStore()
        self.status = StatusEngine(self.registry, lambda: 1000.0)
        self.codex_threads = CodexThreads(self.registry, None)
        self.adapters = adapters_for(self.registry, status=self.status, claude_files=ClaudeSessionFiles(tmp_path / "claude-sessions"),
                                     codex_threads=self.codex_threads)
        self.resolver = SessionResolver(self.registry, self.adapters)
        self.events: list[tuple[str, dict]] = []
        self.router = HookRouter(self.resolver, self.adapters, self.status, self.usage, lambda: 1000.0,
                                 Publisher(self._record, self.registry, self.usage), tick=self._tick,
                                 retick_seconds=0.02)

    async def _tick(self):
        """The service's tick, as far as the router can tell: counted, and running `on_tick` if a test set one."""
        self.ticks += 1
        if self.on_tick is not None:
            await self.on_tick()

    async def _record(self, name, payload):
        self.events.append((name, payload))

    def tabs(self, *tabs: tuple[str, str, int]) -> list[str]:
        """Task t1's window, one tab per (session id, command line, job pid), all in /wt."""
        raw = [RawSession(sid, "w1", index, command, pid, "", "/wt", {"aiterm_task": "t1"})
               for index, (sid, command, pid) in enumerate(tabs)]
        self.registry.apply_snapshot(raw)
        self.codex_threads.restore(raw)
        return [sid for sid, _, _ in tabs]

    async def post(self, path, body):
        return await self.router.handle_hook(path, body)

    def state(self, sid):
        return self.registry.get(sid).state


@pytest.fixture
def hooks(tmp_path):
    return Hooks(tmp_path)


async def test_a_hook_publishes_one_change_for_its_session(hooks):
    [sid] = hooks.tabs(("s1", "codex", 101))
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/wt",
                                     "model": "gpt-5.6", "_aiterm_iterm_session_id": sid})
    assert [(name, payload["sessionId"], payload["state"]) for name, payload in hooks.events] == [
        ("session.changed", sid, "working")]


def _usage_of(snapshot: dict, vendor: str) -> dict | None:
    return next((entry["usage"] for entry in snapshot["readings"] if entry["vendor"] == vendor), None)


async def test_statusline_updates_usage_and_publishes_it(hooks):
    await hooks.post("/statusline", {"session_id": "abc", "model": {"id": "claude-opus-5"},
                                     "rate_limits": {"five_hour": {"used_percentage": 23, "resets_at": 99}}})
    [(name, payload)] = hooks.events
    assert name == "usage.changed" and _usage_of(payload, "claude")["fiveHour"] == {"usedPercent": 23, "resetsAt": 99}
    assert _usage_of(hooks.usage.snapshot(), "claude")["fiveHour"]["usedPercent"] == 23


async def test_an_idle_claude_tabs_copy_from_a_reset_window_leaves_the_open_5h_window(hooks):
    # Each Claude Code process posts the limits of its own last API reply; an idle tab's are from a window that
    # has reset by the clock's 1000.
    await hooks.post("/statusline", {"session_id": "fresh", "model": {"id": "claude-opus-5"},
                                     "rate_limits": {"five_hour": {"used_percentage": 33, "resets_at": 5000},
                                                     "seven_day": {"used_percentage": 62, "resets_at": 90000}}})
    await hooks.post("/statusline", {"session_id": "idle", "model": {"id": "claude-opus-5"},
                                     "rate_limits": {"five_hour": {"used_percentage": 47, "resets_at": 900},
                                                     "seven_day": {"used_percentage": 58, "resets_at": 90000}}})
    assert _usage_of(hooks.usage.snapshot(), "claude")["fiveHour"] == {"usedPercent": 33, "resetsAt": 5000}
    assert _usage_of(hooks.usage.snapshot(), "claude")["sevenDay"] == {"usedPercent": 62, "resetsAt": 90000}


async def test_a_pi_relay_of_codex_limits_fills_codexs_footer_and_touches_no_row(hooks):
    [sid] = hooks.tabs(("s1", "pi", 100))
    limits = {"primary": {"used_percent": 12, "window_minutes": 10080, "reset_at": 99}, "secondary": None}
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "rate_limits", "vendor": "codex", "rate_limits": limits})
    [(name, payload)] = hooks.events
    assert name == "usage.changed" and _usage_of(payload, "codex")["sevenDay"] == {"usedPercent": 12, "resetsAt": 99}
    assert hooks.state(sid) == "idle" and hooks.ticks == 0


async def test_a_statusline_with_type_confused_fields_changes_nothing(hooks):
    [sid] = hooks.tabs(("s1", "claude", 100))
    # A dict session id cannot key a pin.
    await hooks.post("/statusline", {"session_id": {"x": 1}, "cwd": ["/wt"], "model": {"id": {"not": "a string"}}})
    await hooks.post("/statusline", {"session_id": "abc", "cwd": "/wt", "model": {"id": {"not": "a string"}},
                                     "context_window": {"used_percentage": 12}})
    assert [payload["contextPercent"] for _, payload in hooks.events] == [12]


async def test_only_a_post_placed_by_evidence_says_what_a_tab_runs(hooks, monkeypatch):
    # Another Claude in the same worktree -- an agent review run headless there -- is placed by the directory alone.
    [sid] = hooks.tabs(("s1", "claude", 101))
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session",
                        lambda session: 101 if session == "conversation" else None)
    await hooks.post("/statusline", {"session_id": "conversation", "cwd": "/wt", "model": {"id": "claude-opus-5-5"},
                                     "transcript_path": "/p/conversation.jsonl",
                                     "context_window": {"used_percentage": 40}})
    assert hooks.registry.get(sid).transcript == "/p/conversation.jsonl", "a status line names the transcript too"
    review = {"session_id": "review", "cwd": "/wt", "transcript_path": "/p/review.jsonl"}
    await hooks.post("/hook/claude", {**review, "hook_event_name": "SessionStart", "source": "startup", "model": "claude-haiku-5-5"})
    await hooks.post("/statusline", {**review, "model": {"id": "claude-haiku-5-5"}, "effort": {"level": "low"}})
    session = hooks.registry.get(sid)
    assert session.transcript == "/p/conversation.jsonl"


async def test_codex_subagent_hook_uses_its_iterm_session_when_tabs_share_a_cwd(hooks):
    first, second = hooks.tabs(("s1", "codex", 101), ("s2", "codex", 102))
    await hooks.post("/hook/codex", {"hook_event_name": "SessionStart", "session_id": "thread-1", "cwd": "/wt",
                                     "model": "gpt-5.6", "_aiterm_iterm_session_id": first})
    await hooks.post("/hook/codex", {"hook_event_name": "SubagentStart", "session_id": "thread-2", "cwd": "/wt",
                                     "agent_id": "child-1", "_aiterm_iterm_session_id": second})
    assert hooks.state(first) == "idle"
    assert hooks.state(second) == "working"
    await hooks.post("/hook/codex", {"hook_event_name": "Stop", "session_id": "thread-2", "cwd": "/wt",
                                     "_aiterm_iterm_session_id": second})
    await hooks.post("/hook/codex", {"hook_event_name": "SubagentStop", "session_id": "thread-2", "cwd": "/wt",
                                     "agent_id": "child-1", "_aiterm_iterm_session_id": second})
    assert hooks.state(second) == "done"


async def test_codex_permission_hook_resolves_iterms_prefixed_session_id(hooks):
    [sid] = hooks.tabs(("s1", "codex", 103))
    hooks.registry.set_state(sid, "done")
    await hooks.post("/hook/codex", {
        "hook_event_name": "PermissionRequest", "session_id": "thread-3",
        "cwd": "/agent-cwd", "model": "gpt-5.6",
        "_aiterm_iterm_session_id": f"w1t0p0:{sid}",
    })
    assert hooks.state(sid) == "needsInput"


async def test_resuming_an_older_codex_thread_makes_it_current_for_the_tab(hooks):
    [sid] = hooks.tabs(("s1", "codex", 105))
    for thread_id in ("thread-a", "thread-b", "thread-a"):
        await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": thread_id,
                                         "cwd": "/wt", "_aiterm_iterm_session_id": sid})
    assert hooks.codex_threads.thread(sid) == "thread-a"


async def test_codex_hook_matches_after_the_agent_moved(hooks):
    hooks.registry.apply_snapshot([RawSession("s1", "w1", 0, "codex", 5151, "", "/repo", {"aiterm_project": "p1"})])
    # The first post comes from the repo root: it matches on the shell's cwd and teaches us the agent's.
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/repo"})
    assert hooks.registry.get("s1").agent_cwd == "/repo"
    # The agent moves into a worktree; iTerm2's path still says /repo.
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/repo/.worktrees/feat"})
    assert hooks.registry.get("s1").agent_cwd == "/repo/.worktrees/feat"
    # A later post from the new directory must still find the session.
    await hooks.post("/hook/codex", {"hook_event_name": "Stop", "session_id": "c1", "cwd": "/repo/.worktrees/feat"})
    assert hooks.state("s1") == "done"


async def test_pi_hook_resolves_prefixed_iterm_session_and_updates_all_metadata(hooks):
    [sid] = hooks.tabs(("s1", "pi --model openai/model-x", 120))
    payload = {
        "hook_event_name": "session_start", "session_id": "pi-thread", "cwd": "/agent-cwd",
        "model": "openai/model-x", "reasoning": "high", "context_percent": 43,
        "_aiterm_iterm_session_id": f"w1t0p0:{sid}",
    }
    await hooks.post("/hook/pi", payload)

    session = hooks.registry.get(sid)
    assert session.state == "idle", "session_start metadata must not change lifecycle state"
    assert session.agent_cwd == "/agent-cwd"
    assert session.context_percent == 43
    await hooks.post("/hook/pi", {**payload, "hook_event_name": "agent_start"})
    assert hooks.state(sid) == "working"


def pi_base(sid):
    return {"session_id": "pi-thread", "cwd": "/wt", "_aiterm_iterm_session_id": sid}


async def test_a_subagent_post_from_an_older_pi_extension_changes_nothing(hooks):
    # Schema 6 relayed a third-party package's subagents; AiTerm now follows PI's own events only.
    [sid] = hooks.tabs(("s1", "pi", 121))
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_start"})
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "subagent_start", "agent_id": "child-1"})
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_settled"})
    assert hooks.state(sid) == "done" and hooks.registry.get(sid).shown_subagents in (None, ())


async def test_a_pi_prompt_closed_between_turns_leaves_the_row_as_it_was(hooks):
    [sid] = hooks.tabs(("s1", "pi", 122))
    base = pi_base(sid)
    await hooks.post("/hook/pi", {**base, "hook_event_name": "ui_prompt_start"})
    assert hooks.state(sid) == "needsInput"
    await hooks.post("/hook/pi", {**base, "hook_event_name": "ui_prompt_end"})
    assert hooks.state(sid) == "idle", "no turn is running, so the row must not spin"


async def test_a_hook_from_an_agent_the_tick_has_not_yet_classified_is_retried_against_a_tick(hooks):
    # window.createTask sends the agent command and ticks at once, while the tab still reads `zsh`;
    # the agent's SessionStart and first prompt arrive before the next poll classifies it.
    [sid] = hooks.tabs(("s1", "-zsh", 100))

    async def classifies():
        hooks.tabs(("s1", "codex", 101))

    hooks.on_tick = classifies
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/wt",
                                     "model": "gpt-5.6", "_aiterm_iterm_session_id": sid})
    assert hooks.ticks == 1
    assert [(name, payload["state"]) for name, payload in hooks.events] == [
        ("session.changed", "working")]


async def test_a_hook_that_the_tick_still_cannot_place_is_dropped_after_one_retry(hooks):
    hooks.tabs(("s1", "codex", 101))
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/elsewhere"})
    assert hooks.ticks == 1 and hooks.events == [] and hooks.state("s1") == "idle"


async def test_a_pi_launch_post_waits_out_the_ticks_until_its_tab_is_named(hooks):
    # PI runs its launch prompt the moment it starts; iTerm2 can take a few polls to name the job.
    [sid] = hooks.tabs(("s1", "-zsh", 100))

    async def classifies_on_the_third():
        if hooks.ticks == 3:
            hooks.tabs(("s1", "pi", 101))

    hooks.on_tick = classifies_on_the_third
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_start"})
    assert hooks.ticks == 3 and hooks.state(sid) == "working"


async def test_a_retried_post_does_not_overwrite_a_newer_one_that_landed_while_it_waited(hooks):
    # The tick that names the tab lets a newer post land at once -- a quick Escape's settle -- while the
    # launch's agent_start still waits for that tick to finish. Applied late, it would spin the row for good.
    [sid] = hooks.tabs(("s1", "-zsh", 100))
    later = []

    async def names_it_and_the_run_settles():
        hooks.tabs(("s1", "pi", 101))
        # Each post is its own request: the settle arrives while the agent_start still waits.
        later.append(asyncio.create_task(hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_settled"})))
        await asyncio.sleep(0)

    hooks.on_tick = names_it_and_the_run_settles
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_start"})
    await asyncio.gather(*later)
    assert hooks.state(sid) == "done"
    assert [payload["state"] for _, payload in hooks.events] == ["working", "done"]


async def test_a_prompt_that_opens_while_the_launch_waits_gives_back_the_turn_it_interrupted(hooks):
    # A tool's confirmation opens the moment the tab is named: closing it must put back working.
    [sid] = hooks.tabs(("s1", "-zsh", 100))
    later = []

    async def names_it_and_a_prompt_opens():
        hooks.tabs(("s1", "pi", 101))
        later.append(asyncio.create_task(hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "ui_prompt_start"})))
        await asyncio.sleep(0)

    hooks.on_tick = names_it_and_a_prompt_opens
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_start"})
    await asyncio.gather(*later)
    assert hooks.state(sid) == "needsInput"
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "ui_prompt_end"})
    assert hooks.state(sid) == "working"


async def test_a_post_naming_its_tab_is_dropped_once_the_tab_stays_a_shell_past_the_deadline(hooks):
    hooks.router._place_seconds = 0.05
    [sid] = hooks.tabs(("s1", "-zsh", 100))
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_start"})
    assert 1 < hooks.ticks < 10 and hooks.events == [] and hooks.state(sid) == "idle"


async def test_a_post_from_an_agent_nested_in_another_agents_tab_retries_once(hooks):
    # A Codex review a Claude runs carries the Claude tab's id; that tab never becomes Codex's.
    [sid] = hooks.tabs(("s1", "claude", 100))
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/elsewhere",
                                     "_aiterm_iterm_session_id": sid})
    assert hooks.ticks == 1 and hooks.state(sid) == "idle"


async def test_a_pi_turn_mends_a_run_whose_agent_start_was_lost(hooks):
    [sid] = hooks.tabs(("s1", "pi", 125))
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "session_start", "reason": "startup"})
    assert hooks.state(sid) == "idle"
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "turn_start"})
    assert hooks.state(sid) == "working"
    await hooks.post("/hook/pi", {**pi_base(sid), "hook_event_name": "agent_settled"})
    assert hooks.state(sid) == "done"


async def test_a_burst_of_unplaced_hooks_shares_a_few_ticks(hooks):
    hooks.tabs(("s1", "codex", 101))
    release = asyncio.Event()

    async def slow_tick():
        await release.wait()

    hooks.on_tick = slow_tick
    posts = [asyncio.ensure_future(hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit",
                                                              "session_id": f"c{i}", "cwd": "/elsewhere"}))
             for i in range(25)]
    await asyncio.sleep(0.1)
    release.set()
    await asyncio.wait_for(asyncio.gather(*posts), 2)
    assert hooks.ticks <= 2, "one tick running and one pending, however many posts wait on them"


async def test_a_retry_tick_that_raises_drops_the_hook_without_raising(hooks, caplog):
    hooks.tabs(("s1", "codex", 101))

    async def broken():
        raise RuntimeError("iterm2 library bug")

    hooks.on_tick = broken
    with caplog.at_level("WARNING", logger="aitermd.hook_router"):
        await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/elsewhere"})
    assert hooks.events == []
    assert any("tick" in rec.getMessage() for rec in caplog.records)


async def test_a_statusline_post_that_places_nowhere_does_not_trigger_a_tick(hooks):
    # Statuslines repeat on their own; only the one-off lifecycle hooks are worth a tick.
    hooks.tabs(("s1", "-zsh", 100))
    await hooks.post("/statusline", {"session_id": "abc", "model": {"id": "claude-opus-5"}, "cwd": "/nowhere"})
    assert hooks.ticks == 0


async def test_a_hook_that_already_places_triggers_no_tick(hooks):
    [sid] = hooks.tabs(("s1", "codex", 101))
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c1", "cwd": "/wt",
                                     "_aiterm_iterm_session_id": sid})
    assert hooks.ticks == 0


async def test_a_hook_placed_by_its_tab_id_names_the_tabs_conversation(hooks):
    [sid] = hooks.tabs(("s1", "codex", 101))
    await hooks.post("/hook/codex", {"hook_event_name": "SessionStart", "session_id": "thread-1", "cwd": "/wt",
                                     "_aiterm_iterm_session_id": sid})
    assert hooks.registry.get(sid).conversation_id == "thread-1"
    assert hooks.events[-1][1]["conversationId"] == "thread-1"


async def test_a_hook_placed_by_its_directory_names_no_conversation(tmp_path):
    # A directory can be shared by sibling tabs: the conversation could be another tab's.
    hooks = Hooks(tmp_path)
    [sid] = hooks.tabs(("tab-1", "codex", 41))
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "c-1", "cwd": "/wt"})
    assert hooks.state(sid) == "working"
    assert hooks.registry.get(sid).conversation_id is None


async def test_a_codex_subagents_start_and_stop_leave_the_tabs_conversation(hooks):
    # The child's post carries its own thread id and is placed by the tab id, which is direct evidence.
    [sid] = hooks.tabs(("s1", "codex", 101))
    base = {"cwd": "/wt", "_aiterm_iterm_session_id": sid}
    await hooks.post("/hook/codex", {**base, "hook_event_name": "SessionStart", "session_id": "thread-1"})
    for name in ("SubagentStart", "SubagentStop"):
        await hooks.post("/hook/codex", {**base, "hook_event_name": name, "session_id": "thread-2", "agent_id": "child-1"})
        assert hooks.registry.get(sid).conversation_id == "thread-1", name


async def test_cancelling_a_hook_wait_preserves_its_shared_tick(hooks):
    entered, finished, release = asyncio.Event(), asyncio.Event(), asyncio.Event()
    cancelled = []

    async def gated_tick():
        entered.set()
        try:
            await release.wait()
        except asyncio.CancelledError:
            cancelled.append(True)
            raise
        finally:
            finished.set()

    hooks.on_tick = gated_tick
    posting = asyncio.create_task(hooks.post("/hook/codex", {
        "hook_event_name": "UserPromptSubmit", "session_id": "unplaced", "cwd": "/missing"}))
    try:
        await asyncio.wait_for(entered.wait(), 1)
        posting.cancel()
        with pytest.raises(asyncio.CancelledError):
            await posting
        assert not finished.is_set()
    finally:
        release.set()
        await asyncio.wait_for(finished.wait(), 1)
    assert cancelled == []


async def test_claude_file_lookup_does_not_block_hook_event_loop(tmp_path, monkeypatch):
    import threading

    hooks = Hooks(tmp_path)
    hooks.tabs(("s1", "claude", 101))
    loop_thread = threading.get_ident()
    lookup_threads = []

    def lookup(session_id):
        lookup_threads.append(threading.get_ident())
        return 101

    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lookup)
    await hooks.post("/hook/claude", {"hook_event_name": "UserPromptSubmit", "session_id": "conversation", "cwd": "/wt"})
    assert hooks.state("s1") == "working"
    assert lookup_threads and loop_thread not in lookup_threads


async def test_a_conversation_already_indexed_is_placed_without_a_scan(tmp_path, monkeypatch):
    import json

    hooks = Hooks(tmp_path)
    [sid] = hooks.tabs(("s1", "claude", 101))
    files = hooks.resolver.adapters["claude"].files
    files.root.mkdir(parents=True)
    (files.root / "101.json").write_text(json.dumps({"pid": 101, "sessionId": "conversation", "cwd": "/wt"}))
    assert files.read(101) is not None

    def scan(_session_id):
        raise AssertionError("an indexed conversation needs no scan")

    monkeypatch.setattr(files, "pid_for_session", scan)
    await hooks.post("/hook/claude", {"hook_event_name": "UserPromptSubmit", "session_id": "conversation", "cwd": "/elsewhere"})
    assert hooks.state(sid) == "working"


async def test_posts_apply_in_arrival_order_when_the_first_resolves_slowly(hooks, monkeypatch):
    """A launch's SessionStart, then its UserPromptSubmit: the first one's pid lookup misses the index and scans
    off-loop, slowly. The launch prompt must still apply after the start, or the start forgets it and the person's
    next prompt is taken for AiTerm's launch prompt."""
    import threading

    [sid] = hooks.tabs(("s1", "claude", 101))
    hooks.router.typed_by_you = lambda _: True
    entered, release, calls = threading.Event(), threading.Event(), []

    def lookup(_session_id):
        calls.append(_session_id)
        if len(calls) == 1:
            entered.set()
            release.wait(5)
        return 101

    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lookup)
    base = {"session_id": "conversation", "cwd": "/wt"}
    start = asyncio.create_task(hooks.post("/hook/claude", {**base, "hook_event_name": "SessionStart", "source": "startup"}))
    await asyncio.to_thread(entered.wait, 5)
    launch = asyncio.create_task(hooks.post("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": "launch"}))
    await asyncio.sleep(0.05)
    release.set()
    await asyncio.wait_for(asyncio.gather(start, launch), 5)
    assert hooks.registry.get(sid).your_prompt is None
    await hooks.post("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": "mine"})
    assert hooks.registry.get(sid).your_prompt == "mine"


async def test_prompt_typed_after_clear_is_still_yours(hooks, monkeypatch):
    [sid] = hooks.tabs(("s1", "claude", 101))
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda _: 101)
    hooks.router.typed_by_you = lambda _: True
    base = {"session_id": "conversation", "cwd": "/wt"}
    await hooks.post("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": "launch prompt"})
    await hooks.post("/hook/claude", {**base, "hook_event_name": "SessionStart", "source": "clear"})
    await hooks.post("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": "my next prompt"})
    assert hooks.registry.get(sid).your_prompt == "my next prompt"


async def test_another_conversations_prompt_in_the_worktree_leaves_a_done_tab_done(hooks, monkeypatch):
    # A review tab whose pid the registry does not know yet, or a headless review, in the same worktree.
    [sid] = hooks.tabs(("s1", "claude", 101))
    pids = {"main": 101}
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda session: pids.get(session))
    main = {"session_id": "main", "cwd": "/wt"}
    await hooks.post("/hook/claude", {**main, "hook_event_name": "UserPromptSubmit", "prompt": "x"})
    await hooks.post("/hook/claude", {**main, "hook_event_name": "Stop"})
    hooks.events.clear()
    review = {"session_id": "review", "cwd": "/wt", "transcript_path": "/p/review.jsonl"}
    await hooks.post("/hook/claude", {**review, "hook_event_name": "UserPromptSubmit", "prompt": "review"})
    await hooks.post("/statusline", {**review, "context_window": {"used_percentage": 77}})
    session = hooks.registry.get(sid)
    assert (session.state, session.conversation_id, session.your_prompt, session.context_percent) == ("done", "main", None, None)
    assert hooks.events == [] and hooks.ticks == 1, "left unplaced, it waited for one tick"
    assert hooks.resolver._pins.get(("claude", "review")) is None, "a placement refused binds nothing"
    # Its tab appears: the same conversation's next post lands there, and the first tab stays done.
    pids["review"] = 202

    async def lists_it():
        hooks.tabs(("s1", "claude", 101), ("s2", "claude", 202))

    hooks.on_tick = lists_it
    await hooks.post("/hook/claude", {**review, "hook_event_name": "UserPromptSubmit", "prompt": "review"})
    assert (hooks.state("s1"), hooks.state("s2")) == ("done", "working")
    assert hooks.registry.get("s2").conversation_id == "review"


async def test_a_directory_placement_goes_to_a_tab_that_runs_no_other_conversation(hooks, monkeypatch):
    [first, second] = hooks.tabs(("s1", "claude", 101), ("s2", "claude", 102))
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda session: 102 if session == "two" else None)
    await hooks.post("/hook/claude", {"session_id": "two", "cwd": "/wt", "hook_event_name": "Stop"})
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda _session: None)
    # s2 is the most recent tab in /wt, but runs conversation `two`; s1 has none yet.
    await hooks.post("/hook/claude", {"session_id": "one", "cwd": "/wt", "hook_event_name": "UserPromptSubmit", "prompt": "go"})
    assert (hooks.state(first), hooks.state(second)) == ("working", "done")


async def test_a_conversations_own_posts_still_place_by_directory_on_its_tab(hooks, monkeypatch):
    # Its pid file not found (yet): the tab's own conversation, its subagents and its first startup still land.
    [sid] = hooks.tabs(("s1", "claude", 101))
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda _session: None)
    base = {"session_id": "main", "cwd": "/wt"}
    await hooks.post("/hook/claude", {**base, "hook_event_name": "SessionStart", "source": "startup"})
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda session: 101 if session == "main" else None)
    await hooks.post("/hook/claude", {**base, "hook_event_name": "UserPromptSubmit", "prompt": "x"})
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda _session: None)
    hooks.resolver._pins.clear()
    child = {**base, "agent_id": "child-1", "agent_type": "general-purpose"}
    await hooks.post("/hook/claude", {**child, "hook_event_name": "SubagentStart"})
    await hooks.post("/hook/claude", {**base, "hook_event_name": "Stop"})
    assert hooks.state(sid) == "working", "the subagent placed by directory keeps the turn going"
    await hooks.post("/hook/claude", {**child, "hook_event_name": "SubagentStop"})
    assert hooks.state(sid) == "done"


async def test_current_input_context_belongs_only_to_its_proven_conversation(hooks, monkeypatch):
    first, second = hooks.tabs(("s1", "claude", 101), ("s2", "claude", 102))
    monkeypatch.setattr(hooks.resolver.adapters["claude"].files, "pid_for_session", lambda _: 101)
    body = {"session_id": "operator", "cwd": "/wt", "_aiterm_iterm_session_id": first,
            "context_window": {"current_usage": {"input_tokens": 2, "cache_creation_input_tokens": 9227,
                                                   "cache_read_input_tokens": 30010, "output_tokens": 9000}}}
    await hooks.post("/statusline", body)
    assert hooks.registry.get(first).context_tokens == 39239
    assert hooks.registry.get(second).context_tokens is None
    assert hooks.events[-1][1]["contextTokens"] == 39239
    await hooks.post("/statusline", {**body, "context_window": {"current_usage": None}})
    assert hooks.registry.get(first).context_tokens is None
    hooks.tabs(("s1", "claude", 201), ("s2", "claude", 102))
    assert hooks.registry.get(first).context_tokens is None
