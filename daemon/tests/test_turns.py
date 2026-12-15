"""What began each turn (SessionInfo.turn), for the app's task history: a prompt, or the harness carrying on."""
import json
from datetime import UTC, datetime

import pytest

from aitermd.agents.agy import AgyTranscripts, background_plan, turns
from aitermd.agents.claude import parse_claude_hook
from aitermd.agents.codex import parse_codex_hook
from aitermd.agents.pi import parse_pi_hook
from aitermd.events import TurnStart
from tests.test_hook_router import Hooks

PARSERS = {"claude": parse_claude_hook, "codex": parse_codex_hook}


@pytest.fixture
def hooks(tmp_path):
    return Hooks(tmp_path)


def turn(hooks, sid="s1"):
    info = hooks.registry.get(sid).turn
    return None if info is None else (info.by, info.text)


@pytest.mark.parametrize("agent", ["claude", "codex"])
@pytest.mark.parametrize("prompt, start", [
    ("Fix the total", TurnStart("prompt", "Fix the total")),
    ("<task-notification>\n<task-id>b1</task-id>", TurnStart("continued")),
    ('<agent-message from="a0">\nreport', TurnStart("continued")),
    ('\n<teammate-message teammate_id="b">hi</teammate-message>', TurnStart("continued")),
    ("<agent> is no notice", TurnStart("prompt", "<agent> is no notice")),
    (None, TurnStart("prompt")),
])
def test_a_prompt_hook_says_whether_the_harness_wrote_it(agent, prompt, start):
    body = {"hook_event_name": "UserPromptSubmit", "session_id": "c", "cwd": "/wt", "prompt": prompt}
    assert PARSERS[agent](body).turn == start
    assert PARSERS[agent](body | {"hook_event_name": "Stop"}).turn is None


async def codex(hooks, event, sid="s1", **body):
    await hooks.post("/hook/codex", {"hook_event_name": event, "session_id": "c-" + sid, "cwd": "/wt",
                                     "_aiterm_iterm_session_id": "w0t0p0:" + sid, **body})


async def test_each_prompt_is_a_turn_of_its_own_and_a_new_conversation_has_none(hooks):
    hooks.tabs(("s1", "codex", 1))
    await codex(hooks, "SessionStart", source="startup")
    assert turn(hooks) is None
    await codex(hooks, "UserPromptSubmit", prompt="\n  Fix the total\nand its test")
    first = hooks.registry.get("s1").turn
    assert (first.by, first.text, first.at) == ("prompt", "Fix the total", 1000.0)
    await codex(hooks, "Stop")
    assert hooks.registry.get("s1").turn == first, "a turn that ended is still the last one"
    await codex(hooks, "UserPromptSubmit", prompt="Fix the total")
    assert turn(hooks) == ("prompt", "Fix the total") and hooks.registry.get("s1").turn.id != first.id
    await codex(hooks, "UserPromptSubmit", prompt="<task-notification>done</task-notification>")
    assert turn(hooks) == ("continued", None)
    await codex(hooks, "SessionStart", source="clear")
    assert turn(hooks) is None


async def test_a_sibling_placed_by_its_directory_begins_no_turn_of_the_tabs(hooks):
    hooks.tabs(("s1", "codex", 1))
    await hooks.post("/hook/codex", {"hook_event_name": "UserPromptSubmit", "session_id": "other", "cwd": "/wt", "prompt": "Hi"})
    assert hooks.state("s1") == "working" and turn(hooks) is None


def test_pi_names_its_run_on_every_post_and_an_older_extension_names_none():
    run = {"run_id": "7", "run_by": "prompt", "prompt": "Fix it"}
    for event in ("agent_start", "turn_start"):
        assert parse_pi_hook({"hook_event_name": event, **run}).turn == TurnStart("prompt", "Fix it", "7")
    assert parse_pi_hook({"hook_event_name": "agent_start", "run_id": "8", "run_by": "extension", "prompt": None}).turn == TurnStart(
        "continued", key="8")
    assert parse_pi_hook({"hook_event_name": "agent_start"}).turn is None
    assert parse_pi_hook({"hook_event_name": "turn_end", **run}).turn is None


async def test_a_pi_run_is_one_turn_however_many_posts_name_it(hooks):
    hooks.tabs(("s1", "pi", 1))
    async def post(event, run):
        await hooks.post("/hook/pi", {"hook_event_name": event, "session_id": "c", "cwd": "/wt", "run_id": run, "run_by": "prompt",
                                      "prompt": "Fix it", "_aiterm_iterm_session_id": "w0t0p0:s1"})
    await post("agent_start", "1")
    first = hooks.registry.get("s1").turn
    await post("turn_start", "1")
    assert hooks.registry.get("s1").turn is first and first.id == "1"
    await post("turn_start", "2")
    assert hooks.registry.get("s1").turn.id == "2"


class Agy:
    """One Antigravity tab, its posts and its transcript, on a clock the test moves."""

    def __init__(self, hooks, path):
        self.hooks, self.path, self.now = hooks, path, 1000.0
        hooks.status._clock = lambda: self.now
        hooks.tabs(("s1", "agy", 1))
        turns(hooks.status).mark_state_known("s1")
        self.reader, self.lines = AgyTranscripts(lambda: self.now), []
        path.write_text("")

    async def post(self, event, said, at):
        self.now = at
        await self.hooks.post("/hook/agy", {"hookEventName": event, "conversationId": "c", "cwd": "/wt", "lastUserInput": said,
                                            "transcriptPath": str(self.path), "fullyIdle": True,
                                            "_aiterm_iterm_session_id": "w0t0p0:s1"})

    def tick(self, *records):
        with self.path.open("a") as f:
            for kind, at in records:
                f.write(json.dumps({"type": kind, "created_at": datetime.fromtimestamp(int(at), UTC).isoformat()}) + "\n")
        plan = background_plan(self.hooks.status, self.reader, self.hooks.registry.all())
        plan.apply(plan.read())
        return turn(self.hooks)


async def test_antigravity_repeats_its_last_prompt_on_a_turn_a_command_started(hooks, tmp_path):
    agy = Agy(hooks, tmp_path / "t.jsonl")
    await agy.post("SessionStart", "Run it", 1000.4)
    await agy.post("PreInvocation", "Run it", 1000.5)
    assert turn(hooks) == (None, None), "a first prompt is not known from its post: the helper may have just started"
    first = hooks.registry.get("s1").turn
    assert agy.tick(("USER_INPUT", 1000.5)) == ("prompt", "Run it")
    assert hooks.registry.get("s1").turn.id == first.id, "the same turn, amended"
    await agy.post("PreInvocation", "Run it", 1003)
    assert hooks.registry.get("s1").turn.id == first.id, "another model call of the turn"
    await agy.post("Stop", "Run it", 1005.5)
    await agy.post("PreInvocation", "Run it", 1020.2)
    assert agy.tick() == (None, None), "nothing written since"
    assert agy.tick(("SYSTEM_MESSAGE", 1020)) == ("continued", None)
    await agy.post("Stop", "Run it", 1022)
    await agy.post("PreInvocation", "Run it", 1030.2)
    await agy.post("Stop", "Run it", 1031)
    assert agy.tick(("USER_INPUT", 1030), ("PLANNER_RESPONSE", 1031)) == (
        "prompt", "Run it"), "the same words again, read once the turn is over"
    await agy.post("PreInvocation", "Now test it", 1040)
    assert turn(hooks) == ("prompt", "Now test it"), "other words are a prompt at once"


async def test_antigravity_found_mid_conversation_waits_for_its_transcript(hooks, tmp_path):
    agy = Agy(hooks, tmp_path / "t.jsonl")
    await agy.post("PreInvocation", "Run it", 2000)
    assert agy.tick(("USER_INPUT", 1500), ("SYSTEM_MESSAGE", 2000)) == ("continued", None)
