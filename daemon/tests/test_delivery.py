# daemon/tests/test_delivery.py
"""The delivery adapter: what it reads off a screen, the policy it obeys, and
how it types."""
from __future__ import annotations

import asyncio
import contextlib
import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from aitermd import delivery, screens
from aitermd.delivery import PASTE_END, PASTE_START, Deliverer, DeliveryResult, load_policy, open_prompt, shows_input_box
from aitermd.iterm_bridge import ItermUnavailable
from aitermd.iterm_port import TerminalOwner
from aitermd.keystrokes import TypingGuard
from aitermd.agents.harnesses import HARNESS_BY_AGENT
from aitermd.models import Frame
from aitermd.sessions import SessionRegistry
from aitermd import iterm_bridge
from tests import captured_screens
from tests.fake_iterm import FakeIterm

# What Claude Code 2.1.301 and Codex 0.160.0 drew in the spike (15 Oct 2026), read back from iTerm2.
CLAUDE_PERMISSION = """\
 Bash command
   npm install
   Install the dependencies
 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for npm install commands in /Users/me/wt
   3. No, and tell Claude what to do differently (esc)
"""
CLAUDE_MENU = """\
 Select model
 ❯ 1. Default (recommended)
   2. Opus
 Enter to select · Esc to cancel
"""
# Reconstructed from the Operator's report; locally 2.1.310 applied both commands without a dialog, idle and busy.
CLAUDE_EFFORT = """\
 Change effort level?
 Your next response will be slower and use more tokens
 ❯ 1. Yes, switch to high
   2. No, go back
"""
CLAUDE_MODEL = """\
 Change model?
 ❯ 1. Yes, switch to claude-opus-5-5
   2. No, go back
"""
CLAUDE_EFFORT_LAST = """\
 Change effort level?
 Your next response will be slower and use more tokens
   1. Yes, switch to high
 ❯ 2. No, go back
"""
# Claude Code 2.1.310, in an 80-column terminal: both a short bracketed paste and a draft
# typed with Option-Enter stay inline, between the input rules, above the mode footer.
CLAUDE_NUMBERED_PASTE = """\
────────────────────────────────────────────────────────────────────────────────
❯ 1. Fix X
  2. Fix Y
────────────────────────────────────────────────────────────────────────────────
  ⏵⏵ auto mode on (shift+tab to cycle)
"""
CLAUDE_NUMBERED_DRAFT = """\
────────────────────────────────────────────────────────────────────────────────
❯ 1. Fix the failing test
  2. Keep the existing behaviour
────────────────────────────────────────────────────────────────────────────────
  ⏵⏵ auto mode on (shift+tab to cycle)
"""
CLAUDE_TRUST = """\
 Quick safety check: Is this a project you created or one you trust?
 ❯ 1. No, exit
   2. Yes, I trust this folder
 Enter to confirm · Esc to cancel
"""
CODEX_PERMISSION = """\
  Would you like to run the following command?
  $ touch /Users/me/outside.txt
› 1. Yes, proceed (y)
  2. Yes, and don't ask again for this command (p)
  3. No, and tell Codex what to do differently (esc)
  Press enter to confirm or esc to cancel
"""
CODEX_TRUST = """\
  You are in /Users/me/wt
  Trust this folder?
› 1. Yes, allow Codex to work in this folder
  2. No, ask me to approve edits and commands
"""
CODEX_UPDATE = """\
  ✨ Update available! 0.160.0 -> 0.161.0
› 1. Update now (runs `npm install -g @openai/codex`)
  2. Skip
  3. Skip until next version
"""
# Codex 0.163's own review of hooks it has not trusted, as the delivery check met it: a numbered menu
# with no input box under it.
CODEX_HOOKS_REVIEW = """\
  Hooks need review
  6 hooks are new or changed.
  Hooks can run outside the sandbox after you trust them.

› 1. Review hooks
  2. Trust all and continue
  3. Continue without trusting (hooks won't run)

  enter confirm · esc skip
"""
# An idle Codex whose banner announces an update: no dialog is open, so this must read as none. The
# empty prompt's trailing space is written \x20: ruff (W291) flags trailing whitespace even in a string.
CODEX_IDLE_WITH_UPDATE_BANNER = """\
╭───────────────────────────────────────────────╮
│ >_ OpenAI Codex (v0.160.0)                    │
│ ✨ Update available! 0.160.0 -> 0.161.0        │
│ model: gpt-6-astra medium   /model to change  │
╰───────────────────────────────────────────────╯
›\x20
  ? for shortcuts
"""
# Idle and at work, as the spike drew them: Claude's input line starts with ❯ between two rules,
# Codex's with ›. (The empty input's trailing space is written \x20 for ruff's W291.)
IDLE = "────────────────\n❯\x20\n────────────────\n  ? for shortcuts"
CLAUDE_WORKING = "✻ Thinking… (esc to interrupt)\n\n────────────────\n❯\x20\n────────────────\n  ⏵⏵ accept edits on"
CODEX_IDLE = "›\x20Ask Codex to do anything\n\n  ? for shortcuts"
CODEX_WORKING = "• Working (3s • esc to interrupt)\n\n›\x20Ask Codex to do anything\n\n  ? for shortcuts"
# A shell prompt, a crash trace: non-empty, no prompt open, and not the CLI's own screen.
UNRECOGNISED = "zsh: command not found: claude\nlaurens@mac ~/wt % "


@pytest.mark.parametrize("agent,screen,expected", [
    ("claude", CLAUDE_PERMISSION, "permission"),
    ("claude", CLAUDE_MENU, "menu"),
    ("claude", CLAUDE_EFFORT, "menu"),
    ("claude", CLAUDE_MODEL, "menu"),
    ("claude", CLAUDE_EFFORT_LAST, "menu"),
    ("claude", "❯ ✔ Dark mode\n  ↑/↓ to navigate · enter to select · esc to cancel", "menu"),
    ("claude", CLAUDE_NUMBERED_DRAFT, None),
    ("claude", CLAUDE_NUMBERED_PASTE, None),
    ("claude", "Unknown dialog\n  ❯ 12. Choose this\n  13. Cancel", "menu"),
    ("codex", "Unknown dialog\n  › 2. Choose this\n  3. Cancel", None),
    ("claude", "1. Ordinary numbered output\n❯ hello", None),
    # Claude Code 2.1.310 draws sent numbered messages with ❯, above its idle input box.
    ("claude", "❯ 1. Reply with only OK. Do not use tools.\n⏺ OK\n" + IDLE, None),
    ("claude", "────────────────\n❯ 1. This is an unsent numbered message\n────────────────", None),
    ("claude", CLAUDE_EFFORT + IDLE, None),
    ("claude", "❯ 1. First\n\n  2. Second", "menu"),
    ("claude", "❯ 1. A long option that wraps\n     onto another line\n  2. Cancel", "menu"),
    ("claude", "  1. First\n     A description of the first option\n❯ 2. Cancel", "menu"),
    ("claude", "❯ 1. First\n  3. Third", None),
    ("claude", "❯ 1. First\n  2. Second\n❯ another input", None),
    ("claude", "text then ❯ 1. quoted option", None),
    ("claude", "› 1. Other harness", None),
    # The trust dialog also says "Esc to cancel": a startup dialog wins over a menu.
    ("claude", CLAUDE_TRUST, "startup"),
    ("claude", IDLE, None),
    # Codex's approval ends with its menu's line: the permission wins.
    ("codex", CODEX_PERMISSION, "permission"),
    ("codex", CODEX_TRUST, "startup"),
    ("codex", CODEX_UPDATE, "startup"),
    ("codex", CODEX_IDLE, None),
    # The banner only announces an update; the dialog is known by its own options.
    ("codex", CODEX_IDLE_WITH_UPDATE_BANNER, None),
    ("codex", CODEX_HOOKS_REVIEW, "menu"),
    # 0.163's /model picker.
    ("codex", "  Select Model and Effort\n› 4. GPT-6-Luna (current)  Fast and affordable\n  enter select · esc back", "menu"),
    # Drawn with cursor moves for spaces, or wrapped where the window is narrow.
    ("claude", "Doyouwantto\nproceed?", "permission"),
    ("codex", "Press enter to confirm\nor esc to cancel", "menu"),
])
def test_open_prompt_reads_each_harness_markers(agent, screen, expected):
    assert open_prompt(agent, screen) == expected


@pytest.mark.parametrize("agent,screen", [
    ("claude", IDLE), ("claude", CLAUDE_WORKING), ("codex", CODEX_IDLE), ("codex", CODEX_WORKING),
    ("codex", CODEX_IDLE_WITH_UPDATE_BANNER),
    ("claude", CLAUDE_NUMBERED_DRAFT), ("claude", CLAUDE_NUMBERED_PASTE),
])
def test_an_idle_or_working_cli_screen_shows_its_input_box(agent, screen):
    assert shows_input_box(agent, screen)


@pytest.mark.parametrize("agent,screen", [
    ("claude", UNRECOGNISED), ("claude", "  \n"), ("codex", IDLE),  # Claude's ❯ is not Codex's ›
    ("claude", "text then ❯ mid-line"), ("pi", CODEX_IDLE), ("shell", IDLE),
    # A menu's selected option is drawn with the same arrow: a menu no marker knows yet is no input box.
    ("codex", CODEX_HOOKS_REVIEW), ("claude", CLAUDE_TRUST),
    ("claude", CLAUDE_MODEL), ("claude", CLAUDE_EFFORT), ("claude", CLAUDE_EFFORT_LAST),
    ("claude", "❯ 1. A draft without its frame"),
])
def test_anything_else_shows_no_input_box(agent, screen):
    assert not shows_input_box(agent, screen)


@pytest.mark.parametrize("agent", ["pi", "shell"])
def test_a_harness_without_markers_never_shows_a_prompt(agent):
    assert open_prompt(agent, CLAUDE_PERMISSION + CODEX_PERMISSION) is None


@pytest.mark.parametrize("footer", ["\n", "\n  Sonnet 5.5 · 42% context", ""])
def test_a_numbered_draft_needs_no_footer_to_be_an_input_frame(footer):
    screen = "────────────────\n❯ 1. Fix X\n  2. Fix Y\n────────────────" + footer
    assert open_prompt("claude", screen) is None
    assert shows_input_box("claude", screen)


def test_the_markers_are_the_spikes():
    claude, codex = HARNESS_BY_AGENT["claude"], HARNESS_BY_AGENT["codex"]
    assert claude.permission_prompt == ("Do you want to proceed?",)
    assert claude.menu_prompt == ("Enter to select", "Esc to cancel", "enter to select · esc to cancel")
    assert "Yes, I trust this folder" in claude.startup_prompt
    assert codex.permission_prompt == ("Would you like to run the following command?",)
    assert codex.menu_prompt == ("Press enter to confirm or esc to cancel", "enter confirm ·", "enter select ·")
    assert codex.startup_prompt == ("Trust this folder?", "Skip until next version", "Update now")
    assert not any("Update available" in marker for marker in codex.startup_prompt), "the idle banner says that too"


def test_the_timings_are_the_contracts():
    assert (delivery.SUBMIT_DELAY, delivery.TYPING_QUIET, delivery.MESSAGE_FILE_THRESHOLD) == (0.4, 10.0, 2000)
    assert delivery.OPERATOR_REQUEST_TIMEOUT == 30.0


def _policy_file(tmp_path, content):
    path = tmp_path / "delivery-policy.json"
    path.write_bytes(content if isinstance(content, bytes) else json.dumps(content).encode())
    return path


NOTHING_CHECKED = {"claude": ("off", None), "codex": ("off", None), "pi": ("off", None), "agy": ("off", None)}


def test_paste_and_submit_safe_is_auto_and_paste_safe_alone_is_paste_only(tmp_path):
    path = _policy_file(tmp_path, {
        "claude": {"version": "2.1.301", "pasteSafe": True, "submitSafe": True, "checkedAt": "2026-10-16T08:00:00Z"},
        "codex": {"version": "0.160.0", "pasteSafe": True, "submitSafe": False, "checkedAt": "2026-10-16T08:00:00Z"},
        # The delivery check's own iTerm2 entry is no harness: it is read past.
        "iterm": {"version": "3.7.5", "keystrokesPassThrough": True},
        "grok": {"version": "1.0.44", "pasteSafe": True, "submitSafe": True},
    })
    assert load_policy(path) == {"claude": ("auto", "2.1.301"), "codex": ("pasteOnly", "0.160.0"),
                                 "pi": ("off", None), "agy": ("off", None)}
    assert load_policy(path)["claude"].version == "2.1.301"


@pytest.mark.parametrize("entry", [
    {"version": "2.1.301", "pasteSafe": False, "submitSafe": True},   # submit-safe means nothing without paste-safe
    {"version": "2.1.301", "pasteSafe": "true", "submitSafe": True},  # only a JSON true counts
    {"version": "2.1.301", "pasteSafe": 1, "submitSafe": 1},
    {"version": "2.1.301", "submitSafe": True},
    "auto",
])
def test_anything_short_of_paste_safe_is_off(tmp_path, entry):
    assert load_policy(_policy_file(tmp_path, {"claude": entry}))["claude"].policy == "off"


@pytest.mark.parametrize("version", [None, "", 2, ["2.1.301"]])
def test_a_verdict_that_names_no_version_vouches_for_none(tmp_path, version):
    entry = {"pasteSafe": True, "submitSafe": True} | ({} if version is None else {"version": version})
    assert load_policy(_policy_file(tmp_path, {"claude": entry}))["claude"] == ("off", None)


@pytest.mark.parametrize("content", [b"{not json", b"[]", b"null", b"\xff\xfe{}"])
def test_an_unreadable_policy_turns_every_delivery_off(tmp_path, content):
    assert load_policy(_policy_file(tmp_path, content)) == NOTHING_CHECKED


def test_a_missing_policy_turns_every_delivery_off(tmp_path):
    assert load_policy(tmp_path / "nowhere.json") == NOTHING_CHECKED


def test_the_policy_lives_in_application_support():
    assert delivery.POLICY_PATH == Path.home() / "Library" / "Application Support" / "AiTerm" / "delivery-policy.json"


def test_a_harness_with_no_prompt_markers_stays_off_whatever_the_file_says(tmp_path):
    # open_prompt sees nothing on such a harness's screen, which proves nothing: it must not fail open.
    entry = {"version": "0.1.0", "pasteSafe": True, "submitSafe": True}
    assert load_policy(_policy_file(tmp_path, {"pi": entry}))["pi"] == ("off", None)


class Clock:
    def __init__(self, now: float = 1000.0):
        self.now = now

    def __call__(self) -> float:
        return self.now


class Pauses:
    """Stands in for asyncio.sleep: records each pause, yields to the loop once as a real pause
    does, and runs what a test scripted for it -- a prompt opening, a takeover -- in the middle of
    a delivery."""

    def __init__(self):
        self.taken: list[float] = []
        self.during: list = []

    async def __call__(self, seconds: float) -> None:
        self.taken.append(seconds)
        for step in self.during:
            step()
        await asyncio.sleep(0)


@pytest.fixture
async def rig():
    """A Claude 2.1.301 idle in a task's tab, a Deliverer over it whose policy says auto for that
    Claude and Codex 0.160.0, and the clock and pauses it runs on."""
    iterm, registry, guard, clock, pauses = FakeIterm(), SessionRegistry(), TypingGuard(lambda: True), Clock(), Pauses()
    _wid, sid = await iterm.create_window("/wt", "x", {"aiterm_task": "t1"}, Frame(0, 0, 10, 10))
    await iterm.user_runs(sid, "claude", job_pid=4242)
    registry.apply_snapshot(await iterm.snapshot())
    registry.set_cli_version(sid, "2.1.301")
    guard.note_key(sid, -100, "\r")
    iterm.screens[sid] = IDLE
    policy = {"claude": ("auto", "2.1.301"), "codex": ("auto", "0.160.0")}
    deliverer = Deliverer(iterm, registry, lambda: policy, guard, monotonic=clock, sleep=pauses)
    return SimpleNamespace(iterm=iterm, registry=registry, guard=guard, clock=clock, pauses=pauses, policy=policy,
                           deliverer=deliverer, sid=sid)


def pasted(text: str) -> str:
    return PASTE_START + text + PASTE_END


async def test_text_is_pasted_then_entered_after_the_pause(rig):
    assert await rig.deliverer.deliver(rig.sid, "Run the tests.", 1) == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted("Run the tests.")), (rig.sid, "\r")]
    assert rig.pauses.taken == [delivery.SUBMIT_DELAY]


async def test_multi_line_text_is_one_paste_and_one_enter(rig):
    await rig.deliverer.deliver(rig.sid, "First line.\r\nSecond line.\n", 1)
    assert rig.iterm.sent == [(rig.sid, pasted("First line.\nSecond line.\n")), (rig.sid, "\r")]


async def test_control_characters_cannot_end_the_paste_or_act_as_keys(rig):
    # An ESC would let the text end the paste early (ESC[201~) and type the rest as keys; U+009B is
    # a CSI to some terminals.
    await rig.deliverer.deliver(rig.sid, "a\x1b[201~p\x03b\tc\x9b1~", 1)
    assert rig.iterm.sent[0] == (rig.sid, pasted("a[201~pb\tc1~"))


@pytest.mark.parametrize("screen,reason", [
    # An approval's selected option starts with the input marker ❯ too: the prompt is named before
    # the screen could be called unrecognised.
    (CLAUDE_PERMISSION, "a permission prompt is open"),
    (CLAUDE_TRUST, "a startup prompt is open"),
    (CLAUDE_MENU, "a menu prompt is open"),
    ("  \n \n", "the screen came back empty, so whether a prompt is open is unknown"),
])
async def test_nothing_is_typed_while_a_prompt_is_open_or_the_screen_is_unread(rig, screen, reason):
    rig.iterm.screens[rig.sid] = screen
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("refused", reason)
    assert rig.iterm.sent == []


async def test_a_screen_iterm2_cannot_read_is_refused(rig):
    rig.iterm.screen_error = ItermUnavailable("iTerm2 did not answer within 10s")
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("refused", "its screen could not be read: iTerm2 did not answer within 10s")


async def test_a_prompt_that_opens_between_paste_and_enter_gets_no_enter(rig):
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, CLAUDE_PERMISSION))
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("partial", "before Enter, a permission prompt is open; the text waits unsent in the input")
    assert rig.iterm.sent == [(rig.sid, pasted("hello"))]


@pytest.mark.parametrize("footer", ["Send or clear your message to answer", "Send or clear your\nmessage to answer"])
async def test_a_paste_below_a_pending_claude_approval_does_not_get_enter(rig, footer):
    # Claude 2.1.346 moves the arrow from the options into the pasted draft.
    screen = ("Do you want to proceed?\n  1. Yes\n  2. No\n\n"
              f"  {footer} · ctrl+s to stash\n\n"
              "────────\n❯ hello\n────────\n")
    rig.registry.set_state(rig.sid, "working")
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, screen))
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result.result == "partial"
    assert current_prompt(rig) == "permission"
    assert rig.iterm.sent == [(rig.sid, pasted("hello"))]
    assert open_prompt("claude", screen + "⏺ Done\n────────\n❯ new\n────────", needs_input=False) is None


async def test_another_process_in_the_tab_between_paste_and_enter_gets_no_enter(rig):
    def another_claude():
        tab = rig.iterm.sessions[rig.sid]
        tab.job_pid = 4343
        rig.registry.apply_snapshot([tab])

    rig.pauses.during.append(another_claude)
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("partial", "before Enter, another process now runs in the session; the text waits unsent "
                                               "in the input")
    assert rig.iterm.sent == [(rig.sid, pasted("hello"))]


@pytest.mark.parametrize("verdict", [("off", "2.1.301"), ("off", None), None])
async def test_a_cli_not_checked_paste_safe_gets_nothing(rig, verdict):
    if verdict is None:
        del rig.policy["claude"]
    else:
        rig.policy["claude"] = verdict
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("refused", "AiTerm has not checked that it can type into this claude version safely")
    assert rig.iterm.sent == [] and rig.iterm.screen_reads == []


@pytest.mark.parametrize("running,reason", [
    ("2.2.0", "claude 2.2.0 has not passed the delivery check"),       # a new minor since its check
    ("3.1.301", "claude 3.1.301 has not passed the delivery check"),   # a new major
    ("2.1", "claude 2.1 has not passed the delivery check"),           # not a version the rule can read
    (None, "claude (version unknown) has not passed the delivery check"),
])
async def test_a_cli_version_the_check_did_not_pass_gets_nothing(rig, running, reason):
    rig.registry.get(rig.sid).cli_version = running
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("refused", reason)
    assert rig.iterm.sent == [] and rig.iterm.screen_reads == []


async def test_a_paste_only_cli_gets_the_text_and_no_enter(rig):
    rig.policy["claude"] = ("pasteOnly", "2.1.301")
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("partial", "pasted without Enter: this claude version is checked paste-safe only, so you press Enter")
    assert rig.iterm.sent == [(rig.sid, pasted("hello"))] and rig.pauses.taken == []


async def test_a_session_that_is_gone_is_refused(rig):
    assert await rig.deliverer.deliver("s404", "hello", 1) == DeliveryResult("refused", "the session has closed")
    await rig.iterm.user_closes_session(rig.sid)  # closed since the registry last looked
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("refused", "the session has closed")


async def test_without_iterm2_nothing_is_typed(rig):
    await rig.iterm.disconnect()
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("refused", "iTerm2 is not connected")


async def test_text_with_nothing_left_to_paste_is_refused(rig):
    assert await rig.deliverer.deliver(rig.sid, " \x1b\n", 1) == DeliveryResult("refused", "there is nothing to deliver")
    assert rig.iterm.sent == []


async def test_an_interrupted_paste_is_partial_and_not_retried(rig):
    rig.iterm.send_error = ItermUnavailable("iTerm2 closed the connection")
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result.result == "partial"
    assert rig.guard.has_unsent_input(rig.sid)
    assert rig.iterm.sent == []


def current_prompt(rig):
    return screens._session_prompt(rig.registry.get(rig.sid), rig.iterm.screens[rig.sid])


async def test_the_prompt_is_read_from_the_screen(rig):
    assert current_prompt(rig) is None
    rig.iterm.screens[rig.sid] = CLAUDE_PERMISSION
    assert current_prompt(rig) == "permission"


async def test_deliveries_to_one_session_take_turns(rig):
    first = asyncio.create_task(rig.deliverer.deliver(rig.sid, "one", 1))
    second = asyncio.create_task(rig.deliverer.deliver(rig.sid, "two", 1))
    await asyncio.gather(first, second)
    assert [text for _sid, text in rig.iterm.sent] == [pasted("one"), "\r", pasted("two"), "\r"]


@pytest.mark.parametrize("screen", [IDLE, CLAUDE_WORKING])
async def test_claudes_idle_and_working_screens_take_text(rig, screen):
    rig.iterm.screens[rig.sid] = screen
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"


@pytest.mark.parametrize("screen", [CODEX_IDLE, CODEX_WORKING])
async def test_codexs_idle_and_working_screens_take_text(rig, screen):
    rig.iterm.sessions[rig.sid].job_pid = 4343
    await rig.iterm.user_runs(rig.sid, "codex", job_pid=4343)
    rig.registry.apply_snapshot([rig.iterm.sessions[rig.sid]])
    rig.registry.set_cli_version(rig.sid, "0.160.0")
    rig.iterm.screens[rig.sid] = screen
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"


async def test_a_non_empty_screen_without_the_input_box_is_refused_and_nothing_is_typed(rig):
    rig.iterm.screens[rig.sid] = UNRECOGNISED
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("refused", "unrecognised screen")
    assert rig.iterm.sent == []


async def test_an_input_box_that_disappears_between_paste_and_enter_gets_no_enter(rig):
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, UNRECOGNISED))
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("partial", "before Enter, unrecognised screen; the text waits unsent in the input")
    assert rig.iterm.sent == [(rig.sid, pasted("hello"))]


WAKE = "[AiTerm] worker_ended 11111111-1111-1111-1111-111111111111; call run_status"


async def test_a_send_older_than_the_tasks_ownership_is_refused(rig):
    rig.deliverer.set_ownership(rig.sid, 3)
    result = await rig.deliverer.deliver(rig.sid, "hello", 2)
    assert result == DeliveryResult("refused", "the task changed hands after this message was written")
    assert rig.iterm.sent == []
    assert (await rig.deliverer.deliver(rig.sid, "hello", 3)).result == "delivered"


async def test_a_takeover_between_paste_and_enter_holds_the_enter_back(rig):
    rig.deliverer.set_ownership(rig.sid, 1)
    rig.pauses.during.append(lambda: rig.deliverer.set_ownership(rig.sid, 2))
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("partial", "you took the task over before Enter; the text waits unsent in the input")
    assert result.code == "ownership"
    assert rig.iterm.sent == [(rig.sid, pasted("hello"))]


async def test_a_session_with_no_generation_takes_the_first_sends_and_any_newer(rig):
    assert (await rig.deliverer.deliver(rig.sid, "one", 4)).result == "delivered"
    assert (await rig.deliverer.deliver(rig.sid, "two", 3)).result == "refused"
    assert (await rig.deliverer.deliver(rig.sid, "three", 5)).result == "delivered"


async def test_a_wake_line_waits_while_you_type(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 3, "a")
    rig.guard.note_key(rig.sid, rig.clock.now - 2, "\r")  # sent: only the moment holds the line back
    assert await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True) == DeliveryResult("refused", "you are typing")
    assert rig.iterm.sent == []
    # A worker's message is not held by typing: you take a worker's task over to type in it.
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"
    rig.clock.now += delivery.TYPING_QUIET
    assert (await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)).result == "delivered"


def drafted(text: str) -> str:
    """Claude's idle screen with `text` typed in its input, not sent."""
    return f"────────────────\n❯ {text}\n────────────────\n  ? for shortcuts"


async def test_a_wake_line_waits_while_your_words_wait_unsent(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "a")  # typed long ago, never sent
    rig.iterm.screens[rig.sid] = drafted("a")
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert result == DeliveryResult("refused", "unsent text waits in its input")
    assert rig.iterm.sent == []
    rig.guard.note_key(rig.sid, rig.clock.now - 60, "\x15")  # Ctrl-U: the input is empty again
    rig.iterm.screens[rig.sid] = IDLE
    assert (await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)).result == "delivered"


async def test_typing_between_a_wake_lines_paste_and_enter_holds_the_enter_back(rig):
    rig.pauses.during.append(lambda: rig.guard.note_key(rig.sid, rig.clock.now, "a"))
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert result == DeliveryResult("partial", "you started typing before Enter; the wake line waits unsent in the input")


async def test_text_left_without_its_enter_holds_back_the_next_wake_line(rig):
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, CLAUDE_PERMISSION))
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "partial"
    rig.pauses.during.clear()
    rig.iterm.screens[rig.sid] = drafted("hello")
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert result == DeliveryResult("refused", "unsent text waits in its input")
    rig.guard.note_key(rig.sid, rig.clock.now - delivery.TYPING_QUIET, "\r")  # you sent it, or cleared it
    rig.iterm.screens[rig.sid] = IDLE
    assert (await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)).result == "delivered"


# Claude Code 2.1.318 idle, as captured: its empty input shows its placeholder, drawn faint.
CAPTURED_IDLE = captured_screens.lines(captured_screens.CLAUDE_IDLE)
# A worker completion wakes the Operator.
SNAG_WAKE = "[AiTerm] worker_ended 22222222-2222-2222-2222-222222222222; call run_status"


def show_captured_idle(rig) -> None:
    rig.iterm.screens[rig.sid] = captured_screens.text(CAPTURED_IDLE)
    rig.iterm.typed_screens[rig.sid] = "\n".join(iterm_bridge.typed_line(line) for line in CAPTURED_IDLE)


@pytest.mark.parametrize("history", ["a key that typed nothing", "unknown"])
async def test_an_idle_empty_input_takes_the_wake_line_whatever_the_keys_left_unknown(rig, history):
    """Snag A, case 2: the Operator sat idle with an empty input, and its wake was refused for text that might wait
    unsent there. The keys alone said so: ⌃O, which Claude Code takes without typing, or a history the daemon never saw,
    leave the input unknown for good. The screen shows it empty, its placeholder faint, so the line is typed."""
    show_captured_idle(rig)
    if history == "unknown":
        rig.guard.forget(rig.sid)
    else:
        rig.guard.note_key(rig.sid, rig.clock.now - 600, "\x0f")
    assert await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True) == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(SNAG_WAKE)), (rig.sid, "\r")]
    assert not rig.guard.has_unsent_input(rig.sid), "known empty until the next key"


def test_the_captured_idle_input_reads_as_text_without_its_styles():
    # Why a plain read can't settle it either: the placeholder reads as typed words, and only its faint cells tell.
    text = captured_screens.text(CAPTURED_IDLE)
    typed = "\n".join(iterm_bridge.typed_line(line) for line in CAPTURED_IDLE)
    assert delivery.input_text("claude", text, text) == 'Try "write a test for <filepath>"'
    assert delivery.input_text("claude", text, typed) == ""


@pytest.mark.parametrize("screen,expected", [
    pytest.param(drafted("fix the tests"), "fix the tests", id="typed"),
    pytest.param("────────────────\n❯ first line\n  second line\n────────────────", "first line\n  second line", id="two lines"),
    pytest.param(IDLE, "", id="empty"),
    pytest.param(CLAUDE_WORKING, "", id="empty, at work"),
    pytest.param(CLAUDE_PERMISSION, None, id="a prompt"),
    pytest.param("⏺ OK\nShowing detailed transcript · ctrl+o to toggle", None, id="transcript view"),
    pytest.param("❯ hello", None, id="no frame"),
])
def test_what_claudes_input_holds_is_read_inside_its_frame(screen, expected):
    assert delivery.input_text("claude", screen, screen) == expected


def test_unframed_codex_input_remains_unread():
    assert delivery.input_text("codex", CODEX_IDLE, CODEX_IDLE) is None


CAPTURED_CODEX_IDLE = captured_screens.lines(captured_screens.CODEX_IDLE)


def codex_drafted(text: str) -> str:
    """Codex's ruled idle screen with `text` typed in its input, not sent."""
    return f"────────────────\n› {text}\n────────────────\n  ? for shortcuts"


def show_captured_codex_idle(rig) -> None:
    rig.iterm.screens[rig.sid] = captured_screens.text(CAPTURED_CODEX_IDLE)
    rig.iterm.typed_screens[rig.sid] = "\n".join(iterm_bridge.typed_line(line) for line in CAPTURED_CODEX_IDLE)


async def use_codex_session(rig) -> None:
    await rig.iterm.user_runs(rig.sid, "codex", job_pid=4343)
    rig.registry.apply_snapshot(await rig.iterm.snapshot())
    rig.registry.set_cli_version(rig.sid, "0.177.3")


def test_the_captured_codex_idle_input_reads_empty_with_faint_placeholder_blanked():
    text = captured_screens.text(CAPTURED_CODEX_IDLE)
    typed = "\n".join(iterm_bridge.typed_line(line) for line in CAPTURED_CODEX_IDLE)
    assert delivery.input_text("codex", text, text) == "Ask Codex to do anything"
    assert delivery.input_text("codex", text, typed) == ""


@pytest.mark.parametrize("screen,expected", [
    pytest.param(codex_drafted("hold deploy"), "hold deploy", id="single line draft"),
    pytest.param("────────────────\n› hold deploy\n  verify staging first\n────────────────\n  ? for shortcuts",
                 "hold deploy\n  verify staging first", id="multiline draft"),
    pytest.param("────────────────\n› 1. First step\n  2. Second step\n────────────────",
                 "1. First step\n  2. Second step", id="numbered draft"),
    pytest.param("› previous sent message\n• Completed reply.\n────────────────\n›\x20\n────────────────\n  ? for shortcuts",
                 "", id="completed message above empty frame"),
    pytest.param("────────────────\n›\x20\u200b\u00a0\ufeff\n────────────────\n  ? for shortcuts",
                 "", id="zero-width and nbsp artifacts"),
    pytest.param("────────────────\n› quoted block\n────────────────\n• Reply\n› Ask Codex to do anything",
                 None, id="quoted ruled block above unframed composer"),
    pytest.param(CODEX_PERMISSION, None, id="permission prompt"),
    pytest.param(CODEX_HOOKS_REVIEW, None, id="hooks menu"),
    pytest.param(CODEX_TRUST, None, id="trust prompt"),
])
def test_what_codexs_input_holds_is_read_inside_its_ruled_frame(screen, expected):
    assert delivery.input_text("codex", screen, screen) == expected


@pytest.mark.parametrize("history", ["unknown after reconnect", "stale keystroke"])
async def test_an_idle_codex_chat_recovers_and_delivers_wakes_after_reconnect_or_stale_keys(rig, history):
    await use_codex_session(rig)
    show_captured_codex_idle(rig)
    if history == "unknown after reconnect":
        rig.guard.forget(rig.sid)
    else:
        rig.guard.note_key(rig.sid, rig.clock.now - 600, "\x0f")
    result = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert result == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(SNAG_WAKE)), (rig.sid, "\r")]
    assert not rig.guard.has_unsent_input(rig.sid)


async def test_codex_genuine_user_draft_is_preserved_and_recovers_once_cleared(rig):
    await use_codex_session(rig)
    rig.guard.forget(rig.sid)
    rig.iterm.screens[rig.sid] = codex_drafted("wait before production")
    rig.iterm.typed_screens.pop(rig.sid, None)
    blocked = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (blocked.result, blocked.code) == ("refused", "unsentInput")
    assert blocked.reason == "unsent text waits in its input"
    assert rig.iterm.sent == [], "genuine draft must never be cleared or submitted"

    # Once the user clears the draft (even via Backspace, without Ctrl-U/Enter), the queued wake recovers.
    show_captured_codex_idle(rig)
    recovered = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert recovered == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(SNAG_WAKE)), (rig.sid, "\r")]


async def test_menu_pasted_draft_without_keystroke_is_still_preserved(rig):
    await use_codex_session(rig)
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")  # guard believes input is empty
    rig.iterm.screens[rig.sid] = codex_drafted("pasted via menu")
    rig.iterm.typed_screens.pop(rig.sid, None)
    result = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert rig.iterm.sent == []
    assert rig.guard.has_unsent_input(rig.sid)


async def test_codex_completed_messages_and_reconnect_epoch_reset_still_deliver(rig):
    await use_codex_session(rig)
    epoch = [object()]
    guard = TypingGuard(lambda: epoch[0])
    deliverer = Deliverer(rig.iterm, rig.registry, lambda: rig.policy, guard, monotonic=rig.clock, sleep=rig.pauses)
    completed = (
        f"› {SNAG_WAKE}\n"
        "• Checked the task and reported status.\n"
        + captured_screens.text(CAPTURED_CODEX_IDLE)
    )
    completed_typed = (
        f"› {SNAG_WAKE}\n"
        "• Checked the task and reported status.\n"
        + "\n".join(iterm_bridge.typed_line(line) for line in CAPTURED_CODEX_IDLE)
    )
    rig.iterm.screens[rig.sid] = completed
    rig.iterm.typed_screens[rig.sid] = completed_typed
    guard.note_key(rig.sid, rig.clock.now - 600, "\r")
    # Simulate iTerm2 keystroke monitor reconnect (new epoch drops _known).
    epoch[0] = object()
    assert guard.has_unsent_input(rig.sid)
    result = await deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert result == DeliveryResult("delivered", None)
    assert not guard.has_unsent_input(rig.sid)


async def test_unframed_codex_distinguishes_unverified_reconnect_from_observed_unsent_keys(rig):
    await use_codex_session(rig)
    rig.iterm.screens[rig.sid] = CODEX_IDLE
    # On an unframed Codex idle screen, the placeholder is faint (blanked in typed_screens), yet without a ruled
    # frame the daemon still refuses to mark an unknown reconnect session empty — distinguishing unverified history
    # from observed typed keys.
    rig.iterm.typed_screens[rig.sid] = "›\x20\n\n  ? for shortcuts"
    rig.guard.forget(rig.sid)
    unverified = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (unverified.result, unverified.code) == ("refused", "unsentInput")
    assert "could not be verified empty" in (unverified.reason or "")

    rig.guard.note_key(rig.sid, rig.clock.now - 600, "x")
    typed = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (typed.result, typed.code) == ("refused", "unsentInput")
    assert typed.reason == "unsent text waits in its input"


async def test_unframed_codex_menu_pasted_draft_after_return_is_refused_and_preserved(rig):
    await use_codex_session(rig)
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")
    rig.iterm.screens[rig.sid] = "› wait before production\n\n  ? for shortcuts"
    rig.iterm.typed_screens.pop(rig.sid, None)
    result = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert result.reason == "unsent text waits in its input"
    assert rig.iterm.sent == []
    assert rig.guard.typed_unsent(rig.sid)


@pytest.mark.parametrize("draft_screen", [
    pytest.param("› \n  Do not deploy yet\n\n  ? for shortcuts", id="one leading newline"),
    pytest.param("› \n\n  Do not deploy yet\n\n  ? for shortcuts", id="two leading newlines"),
])
async def test_unframed_codex_multiline_draft_starting_on_second_line_is_refused(rig, draft_screen):
    await use_codex_session(rig)
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")
    rig.iterm.screens[rig.sid] = draft_screen
    rig.iterm.typed_screens.pop(rig.sid, None)
    result = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert rig.iterm.sent == []
    assert rig.guard.typed_unsent(rig.sid)


async def test_long_codex_prompt_collapsed_to_pasted_content_chip_and_zwj_emoji_still_deliver(rig):
    await use_codex_session(rig)
    rig.registry.set_cli_version(rig.sid, "0.160.0")
    show_captured_codex_idle(rig)
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")
    long_prompt = "Review the migration carefully. " * 45

    def codex_collapses_paste():
        screen = codex_drafted("[Pasted Content 1440 chars]")
        rig.iterm.screens[rig.sid] = screen
        rig.iterm.typed_screens[rig.sid] = screen

    rig.pauses.during.append(codex_collapses_paste)
    result = await rig.deliverer.deliver(rig.sid, long_prompt, 1, guard_input=True)
    assert result == DeliveryResult("delivered", None)

    # Joined emoji (containing U+200D ZWJ) matches identically after invisible-artifact normalisation.
    show_captured_codex_idle(rig)
    rig.pauses.during.clear()
    zwj_prompt = "Pair with 👩‍💻 on the release"

    def codex_echoes_zwj():
        screen = codex_drafted(zwj_prompt)
        rig.iterm.screens[rig.sid] = screen
        rig.iterm.typed_screens[rig.sid] = screen

    rig.pauses.during.append(codex_echoes_zwj)
    result2 = await rig.deliverer.deliver(rig.sid, zwj_prompt, 1, guard_input=True)
    assert result2 == DeliveryResult("delivered", None)


async def test_menu_paste_during_submit_delay_holds_enter_and_marks_unsent(rig):
    await use_codex_session(rig)
    show_captured_codex_idle(rig)
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")

    def user_menu_pastes_during_settle():
        screen = codex_drafted(f"{SNAG_WAKE} wait before production")
        rig.iterm.screens[rig.sid] = screen
        rig.iterm.typed_screens[rig.sid] = screen

    rig.pauses.during.append(user_menu_pastes_during_settle)
    result = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert (result.result, result.code) == ("partial", "unsentInput")
    assert rig.iterm.sent == [(rig.sid, pasted(SNAG_WAKE))]
    assert rig.guard.typed_unsent(rig.sid)


async def test_wake_echoed_and_wrapped_during_submit_delay_still_delivers(rig):
    await use_codex_session(rig)
    show_captured_codex_idle(rig)
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")
    half = len(SNAG_WAKE) // 2

    def terminal_echoes_wrapped_wake():
        screen = f"────────────────\n› {SNAG_WAKE[:half]}\n  {SNAG_WAKE[half:]}\n────────────────\n  ? for shortcuts"
        rig.iterm.screens[rig.sid] = screen
        rig.iterm.typed_screens[rig.sid] = screen

    rig.pauses.during.append(terminal_echoes_wrapped_wake)
    result = await rig.deliverer.deliver(rig.sid, SNAG_WAKE, 1, wake=True)
    assert result == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(SNAG_WAKE)), (rig.sid, "\r")]


async def test_agy_idle_hint_is_not_mistaken_for_unsent_input_in_guarded_delivery(rig):
    # Antigravity styles its idle mode hint with bright black (SGR 90) rather than SGR 2 faint, so `typed_line`
    # does not blank it. Guarded delivery must not mistake that hint for unsent user text once keys cleared it.
    await rig.iterm.user_runs(rig.sid, "agy", job_pid=5454)
    rig.registry.apply_snapshot(await rig.iterm.snapshot())
    rig.registry.set_cli_version(rig.sid, "1.5.18")
    rig.policy["agy"] = ("auto", "1.5.18")
    rule = "─" * 60
    idle = f"probe-status\n{rule}\n> Auto mode: edits & safe commands auto-approved (shift+tab to cycle)\n{rule}\nprobe-status\n"
    rig.iterm.screens[rig.sid] = idle
    rig.iterm.typed_screens.pop(rig.sid, None)
    assert delivery.input_text("agy", idle, idle) is None
    assert delivery.input_text("agy", idle, idle, require_frame=False) is None
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\r")
    result = await rig.deliverer.deliver(rig.sid, "Continue the review.", 1, guard_input=True)
    assert result == DeliveryResult("delivered", None)


async def test_text_typed_in_the_input_still_holds_the_wake_line(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\x0f")
    rig.iterm.screens[rig.sid] = drafted("fix the tests")
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert rig.iterm.sent == []


@pytest.mark.parametrize("screen,code", [
    pytest.param("⏺ OK\nShowing detailed transcript · ctrl+o to toggle", "unrecognisedScreen", id="transcript view"),
    pytest.param(CLAUDE_PERMISSION, "prompt", id="a prompt"),
    pytest.param("", "screenUnread", id="an empty read"),
])
async def test_a_screen_with_no_input_to_read_says_what_it_shows(rig, screen, code):
    # ⌃O opened the transcript view, and the keys left the input unknown: the refusal names the screen, not text.
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\x0f")
    rig.iterm.screens[rig.sid] = screen
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", code)


async def test_a_key_pressed_while_the_screen_was_read_keeps_the_input_unknown(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\x0f")
    show_captured_idle(rig)
    original = rig.iterm.typed_screen

    async def typed_during(sid):
        read = await original(sid)
        rig.clock.now += delivery.TYPING_QUIET + 1
        rig.guard.note_key(sid, rig.clock.now - delivery.TYPING_QUIET - 0.5, "a")  # after the read began
        return read

    rig.iterm.typed_screen = typed_during
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert rig.iterm.sent == []


async def test_without_a_keystroke_monitor_a_wake_line_is_refused_for_that(rig):
    unwatched = Deliverer(rig.iterm, rig.registry, lambda: rig.policy, TypingGuard(lambda: None), monotonic=rig.clock,
                          sleep=rig.pauses)
    show_captured_idle(rig)
    result = await unwatched.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "keysUnwatched")
    assert rig.iterm.sent == []
    # A worker's message is not held by your keys: you take a worker's task over to type in it.
    assert (await unwatched.deliver(rig.sid, "hello", 1)).result == "delivered"


# A project signal's prompt, typed into a conversation that is also the person's: guarded.
PROMPT = "Review the merge request again."


async def test_a_guarded_delivery_waits_while_you_type(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 3, "a")
    rig.guard.note_key(rig.sid, rig.clock.now - 2, "\r")  # sent: only the moment holds the text back
    result = await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True)
    assert (result.result, result.code) == ("refused", "typing")
    assert rig.iterm.sent == []
    rig.clock.now += delivery.TYPING_QUIET
    assert await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True) == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(PROMPT)), (rig.sid, "\r")]


async def test_a_guarded_delivery_is_refused_while_your_words_wait_unsent(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "a")  # typed long ago, never sent
    rig.iterm.screens[rig.sid] = drafted("a")
    result = await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert rig.iterm.sent == []


async def test_a_guarded_delivery_is_refused_without_a_keystroke_monitor(rig):
    unwatched = Deliverer(rig.iterm, rig.registry, lambda: rig.policy, TypingGuard(lambda: None), monotonic=rig.clock,
                          sleep=rig.pauses)
    result = await unwatched.deliver(rig.sid, PROMPT, 1, guard_input=True)
    assert (result.result, result.code) == ("refused", "keysUnwatched")
    assert rig.iterm.sent == []


async def test_a_guarded_delivery_types_into_an_empty_idle_input(rig):
    # The keys left the input unknown; the screen shows it empty, so the text is typed.
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "\x0f")
    show_captured_idle(rig)
    assert await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True) == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(PROMPT)), (rig.sid, "\r")]


async def test_a_guarded_delivery_still_needs_the_pass_and_no_wake_grammar(rig):
    rig.policy.clear()
    result = await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True)
    assert (result.result, result.code) == ("refused", "notChecked")
    rig.policy["claude"] = ("auto", "2.1.301")
    assert (await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True)).result == "delivered"


async def test_typing_between_a_guarded_paste_and_its_enter_holds_the_enter_back(rig):
    rig.pauses.during.append(lambda: rig.guard.note_key(rig.sid, rig.clock.now, "a"))
    result = await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True)
    assert result == DeliveryResult("partial", "you started typing before Enter; the text waits unsent in the input")


class Mutation:
    """Another task's bridge mutation -- a tab created, a tag written -- holding the bridge's lock
    until the test releases it."""

    def __init__(self, iterm: FakeIterm):
        self.iterm, self.held, self.release = iterm, asyncio.Event(), asyncio.Event()
        self.task: asyncio.Task[None] | None = None

    def start(self) -> None:
        self.task = asyncio.ensure_future(self._hold())

    async def _hold(self) -> None:
        async with self.iterm.exclusive():
            self.held.set()
            await self.release.wait()

    async def wait_for_waiter(self) -> None:
        async with asyncio.timeout(2):
            while self.iterm.mutation_waiting == 0:
                await asyncio.sleep(0)


async def test_typing_while_the_enter_waits_on_another_mutation_holds_it_back(rig):
    # The Enter's check and the Enter take the bridge's lock together: a wait for it comes before
    # the check, so keys typed while it lasts are seen, and the Enter is not sent with them.
    other = Mutation(rig.iterm)

    async def pause(seconds: float) -> None:
        other.start()
        await other.held.wait()

    deliverer = Deliverer(rig.iterm, rig.registry, lambda: rig.policy, rig.guard, monotonic=rig.clock, sleep=pause)
    delivering = asyncio.ensure_future(deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True))
    await other.wait_for_waiter()
    rig.guard.note_key(rig.sid, rig.clock.now, "a")
    other.release.set()
    result = await delivering
    assert result == DeliveryResult("partial", "you started typing before Enter; the text waits unsent in the input")
    assert rig.iterm.sent == [(rig.sid, pasted(PROMPT))]


async def test_typing_while_the_paste_waits_on_another_mutation_refuses_it(rig):
    other = Mutation(rig.iterm)
    other.start()
    await other.held.wait()
    delivering = asyncio.ensure_future(rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True))
    await other.wait_for_waiter()
    rig.guard.note_key(rig.sid, rig.clock.now, "a")
    other.release.set()
    result = await delivering
    assert (result.result, result.code) == ("refused", "typing")
    assert rig.iterm.sent == []


async def test_a_long_message_is_checked_again_under_the_lock_before_its_paste(rig, tmp_path):
    other = Mutation(rig.iterm)
    other.start()
    await other.held.wait()
    delivering = asyncio.ensure_future(rig.deliverer.deliver(rig.sid, "x" * 2001, 1, guard_input=True,
                                                             worktree=str(tmp_path)))
    await other.wait_for_waiter()
    rig.guard.note_key(rig.sid, rig.clock.now, "a")
    other.release.set()
    result = await delivering
    assert (result.result, result.code) == ("refused", "typing")
    assert rig.iterm.sent == []


async def test_a_bridge_held_past_the_deadline_before_the_paste_types_nothing(rig, monkeypatch):
    @contextlib.asynccontextmanager
    async def stuck():
        raise ItermUnavailable("iTerm2 did not answer within 10s")
        yield

    monkeypatch.setattr(rig.iterm, "exclusive", stuck)
    result = await rig.deliverer.deliver(rig.sid, PROMPT, 1, guard_input=True)
    assert (result.result, result.code) == ("refused", "itermRefused")
    assert rig.iterm.sent == []


async def test_an_unguarded_delivery_is_not_held_by_your_keys(rig):
    # As today: you take a worker's task over to type in it.
    rig.guard.note_key(rig.sid, rig.clock.now - 1, "a")
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"
    unwatched = Deliverer(rig.iterm, rig.registry, lambda: rig.policy, TypingGuard(lambda: None), monotonic=rig.clock,
                          sleep=rig.pauses)
    assert (await unwatched.deliver(rig.sid, "hello", 1)).result == "delivered"


async def test_a_closed_session_forgets_its_generation(rig):
    rig.deliverer.set_ownership(rig.sid, 7)
    rig.deliverer.forget_session(rig.sid)
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"


async def test_a_long_message_is_left_in_a_file_and_one_fixed_line_typed(rig, tmp_path):
    text = "Step.\n" * 400  # 2400 characters, past MESSAGE_FILE_THRESHOLD
    result = await rig.deliverer.deliver(rig.sid, text, 1, worktree=str(tmp_path))
    assert result.result == "delivered"
    assert rig.iterm.sent == [(rig.sid, pasted("Read .aiterm/messages/1.md and act on it.")), (rig.sid, "\r")]
    messages = tmp_path / ".aiterm" / "messages"
    assert (messages / "1.md").read_text(encoding="utf-8") == text
    assert (messages / ".gitignore").read_text(encoding="utf-8") == "*\n", "the folder keeps itself out of git"


async def test_message_files_are_numbered_on_from_the_highest(rig, tmp_path):
    messages = tmp_path / ".aiterm" / "messages"
    messages.mkdir(parents=True)
    (messages / "7.md").write_text("earlier", encoding="utf-8")
    (messages / "notes.md").write_text("not a message", encoding="utf-8")
    await rig.deliverer.deliver(rig.sid, "x" * 2001, 1, worktree=str(tmp_path))
    assert rig.iterm.sent[0] == (rig.sid, pasted("Read .aiterm/messages/8.md and act on it."))
    assert (messages / "8.md").read_text(encoding="utf-8") == "x" * 2001
    assert (messages / "7.md").read_text(encoding="utf-8") == "earlier"


async def test_a_message_at_the_threshold_is_still_pasted(rig, tmp_path):
    text = "x" * delivery.MESSAGE_FILE_THRESHOLD
    await rig.deliverer.deliver(rig.sid, text, 1, worktree=str(tmp_path))
    assert rig.iterm.sent[0] == (rig.sid, pasted(text))
    assert not (tmp_path / ".aiterm").exists()


@pytest.mark.parametrize("worktree,reason", [
    (None, "the message is too long to paste and has no worktree to be left in"),
    ("relative/wt", "the worktree relative/wt is not a folder"),
    ("/nowhere/at/all", "the worktree /nowhere/at/all is not a folder"),
])
async def test_a_long_message_with_nowhere_to_go_is_refused(rig, worktree, reason):
    assert await rig.deliverer.deliver(rig.sid, "x" * 2001, 1, worktree=worktree) == DeliveryResult("refused", reason)
    assert rig.iterm.sent == []


def test_two_writers_never_take_the_same_number(tmp_path):
    lines = {delivery.write_message_file(str(tmp_path), f"message {i}") for i in range(5)}
    assert lines == {f"Read .aiterm/messages/{n}.md and act on it." for n in range(1, 6)}


def _another_process(rig):
    tab = rig.iterm.sessions[rig.sid]
    tab.job_pid = 4343
    rig.registry.apply_snapshot([tab])


@pytest.mark.parametrize("change,reason", [
    (lambda rig: rig.deliverer.set_ownership(rig.sid, 2), "the task changed hands after this message was written"),
    (lambda rig: rig.iterm.screens.__setitem__(rig.sid, CLAUDE_PERMISSION), "a permission prompt is open"),
    (lambda rig: rig.registry.apply_snapshot([]), "the session has closed"),
    (_another_process, "another process now runs in the session"),
    (lambda rig: rig.policy.__setitem__("claude", ("auto", "2.0.301")), "claude 2.1.301 has not passed the delivery check"),
])
async def test_what_changed_while_the_message_file_was_written_is_checked_again_before_the_paste(
        rig, tmp_path, monkeypatch, change, reason):
    write = delivery.write_message_file

    def write_then_change(worktree, text):
        line = write(worktree, text)
        change(rig)
        return line

    monkeypatch.setattr(delivery, "write_message_file", write_then_change)
    result = await rig.deliverer.deliver(rig.sid, "x" * 2001, 1, worktree=str(tmp_path))
    assert result == DeliveryResult("refused", reason)
    assert rig.iterm.sent == []


async def test_a_verdict_that_became_paste_only_while_the_file_was_written_keeps_the_enter_back(rig, tmp_path, monkeypatch):
    write = delivery.write_message_file

    def write_then_downgrade(worktree, text):
        line = write(worktree, text)
        rig.policy["claude"] = ("pasteOnly", "2.1.301")
        return line

    monkeypatch.setattr(delivery, "write_message_file", write_then_downgrade)
    result = await rig.deliverer.deliver(rig.sid, "x" * 2001, 1, worktree=str(tmp_path))
    assert result.result == "partial"
    assert rig.iterm.sent == [(rig.sid, pasted("Read .aiterm/messages/1.md and act on it."))]


async def _now_codex(rig):
    await rig.iterm.user_runs(rig.sid, "codex", job_pid=5151)
    rig.registry.apply_snapshot(await rig.iterm.snapshot())


async def test_codexs_update_offer_is_declined_with_esc(rig):
    await _now_codex(rig)
    rig.iterm.screens[rig.sid] = CODEX_UPDATE
    assert await rig.deliverer.dismiss_startup(rig.sid) is True
    assert rig.iterm.sent == [(rig.sid, "\x1b")]


@pytest.mark.parametrize("agent,screen", [
    ("codex", CODEX_TRUST),                    # trusting a folder is yours to answer
    ("codex", CODEX_IDLE_WITH_UPDATE_BANNER),  # the banner is no dialog
    ("codex", CODEX_PERMISSION),
    ("codex", IDLE),
    ("claude", CLAUDE_TRUST),
    ("claude", CODEX_UPDATE),                  # Claude has no update offer of its own to decline
])
async def test_any_other_screen_is_left_as_it_is(rig, agent, screen):
    if agent == "codex":
        await _now_codex(rig)
    rig.iterm.screens[rig.sid] = screen
    assert await rig.deliverer.dismiss_startup(rig.sid) is False
    assert rig.iterm.sent == []


async def test_dismissing_needs_an_open_session(rig):
    with pytest.raises(KeyError):
        await rig.deliverer.dismiss_startup("s404")


def test_the_update_offer_is_known_by_every_one_of_its_markers():
    assert HARNESS_BY_AGENT["codex"].update_prompt == ("Update now", "Skip until next version")
    assert HARNESS_BY_AGENT["claude"].update_prompt == ()
    assert delivery.shows_update_offer("codex", CODEX_UPDATE)
    assert not delivery.shows_update_offer("codex", CODEX_UPDATE.replace("Skip until next version", "Not now"))


async def test_a_generation_is_never_lowered(rig):
    rig.deliverer.set_ownership(rig.sid, 5)
    rig.deliverer.set_ownership(rig.sid, 2)
    assert (await rig.deliverer.deliver(rig.sid, "hello", 4)).result == "refused"
    assert (await rig.deliverer.deliver(rig.sid, "hello", 5)).result == "delivered"


@pytest.mark.parametrize("read_number", [1, 2])
@pytest.mark.parametrize("change", ["ownership", "typing", "dirty", "closed", "prompt"])
async def test_screen_read_rechecks_safety_after_await(rig, read_number, change):
    entered, release = asyncio.Event(), asyncio.Event()
    original = rig.iterm.screen_text
    reads = 0

    async def held(sid):
        nonlocal reads
        reads += 1
        if reads == read_number:
            entered.set()
            await release.wait()
        return await original(sid)

    rig.iterm.screen_text = held
    task = asyncio.create_task(rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True))
    await entered.wait()
    if change == "ownership":
        rig.deliverer.set_ownership(rig.sid, 2)
    elif change == "typing":
        rig.guard.note_key(rig.sid, rig.clock(), "\x1b")
    elif change == "dirty":
        rig.guard.mark_unsent(rig.sid)
        rig.iterm.screens[rig.sid] = drafted("hello")
    elif change == "closed":
        rig.registry.apply_snapshot([])
    else:
        rig.iterm.screens[rig.sid] = CLAUDE_PERMISSION
    release.set()
    result = await task
    assert result.result == ("refused" if read_number == 1 else "partial")
    assert len(rig.iterm.sent) == read_number - 1


async def test_wake_refused_without_observed_input_history_while_its_screen_shows_text(rig):
    # An empty input on screen settles an unknown history (test_an_idle_empty_input_takes_the_wake_line_...); text does not.
    rig.guard.forget(rig.sid)
    rig.iterm.screens[rig.sid] = drafted("half a thought")
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsentInput")
    assert rig.iterm.sent == []


# -- a verdict holds across patch releases ------------------------------------------------------

@pytest.mark.parametrize("checked,installed,covered", [
    ("2.1.301", "2.1.301", True),     # the very version checked
    ("2.1.301", "2.1.305", True),     # a later patch
    ("2.1.301", "2.1.300", True),     # an earlier patch
    ("2.1.301", "2.2.0", False),      # a new minor
    ("2.1.301", "3.1.301", False),    # a new major
    ("0.160.0", "0.160.4", True),
    ("0.160.0", "0.16.0", False),     # compared as numbers, not text
    ("2.1.301", None, False),         # a version its files have not named yet
    ("2.1.301", "", False),
    ("2.1.301", "2.1", False),        # versions the rule cannot read
    ("2.1.301", "2.1.301-beta", False),
    ("2.1.301", "v2.1.301", False),
    (None, "2.1.301", False),
    ("garbage", "garbage", False),
])
def test_a_verdict_covers_the_patch_releases_of_its_version(checked, installed, covered):
    assert delivery.verdict_covers(checked, installed) is covered


@pytest.mark.parametrize("running", ["2.1.301", "2.1.309", "2.1.2"])
async def test_a_patch_release_of_the_checked_version_takes_text(rig, running):
    rig.registry.get(rig.sid).cli_version = running
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"


# -- the operator's wake line --------------------------------------------------------------------

async def test_a_wake_line_needs_no_pass_from_the_delivery_check(rig):
    rig.policy.clear()  # as with no policy file at all
    assert await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True) == DeliveryResult("delivered", None)
    assert rig.iterm.sent == [(rig.sid, pasted(WAKE)), (rig.sid, "\r")]


@pytest.mark.parametrize("running", ["2.9.0", None])
async def test_a_wake_line_goes_to_any_version_the_check_did_not_pass(rig, running):
    rig.registry.get(rig.sid).cli_version = running
    assert (await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)).result == "delivered"


async def test_a_workers_message_still_needs_the_pass(rig):
    rig.policy.clear()
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert (result.result, result.code) == ("refused", "notChecked")
    assert rig.iterm.sent == []


@pytest.mark.parametrize("screen,code", [
    (CLAUDE_PERMISSION, "prompt"), (CLAUDE_TRUST, "prompt"), (CLAUDE_MENU, "prompt"),
    (UNRECOGNISED, "unrecognisedScreen"), ("  \n", "screenUnread"),
])
async def test_a_wake_line_is_refused_on_a_prompt_or_without_the_input_box(rig, screen, code):
    rig.policy.clear()
    rig.iterm.screens[rig.sid] = screen
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", code)
    assert rig.iterm.sent == []


async def test_a_wake_line_is_refused_while_you_type_without_a_pass(rig):
    rig.policy.clear()
    rig.guard.note_key(rig.sid, rig.clock.now - 1, "a")
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.reason, result.code) == ("refused", "you are typing", "typing")


async def test_a_prompt_that_opens_before_a_wake_lines_enter_gets_no_enter(rig):
    rig.policy.clear()
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, CLAUDE_PERMISSION))
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("partial", "prompt")
    assert rig.iterm.sent == [(rig.sid, pasted(WAKE))]


async def test_a_wake_line_is_refused_without_iterm2_or_its_session(rig):
    rig.policy.clear()
    assert (await rig.deliverer.deliver("s404", WAKE, 1, wake=True)).code == "sessionClosed"
    await rig.iterm.disconnect()
    assert (await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)).code == "itermDisconnected"


async def test_a_wake_line_is_held_to_ownership(rig):
    rig.deliverer.set_ownership(rig.sid, 3)
    assert (await rig.deliverer.deliver(rig.sid, WAKE, 2, wake=True)).code == "ownership"


async def test_a_wake_line_to_a_cli_whose_prompts_cannot_be_read_is_refused(rig):
    await rig.iterm.user_runs(rig.sid, "pi", job_pid=6161)
    rig.registry.apply_snapshot(await rig.iterm.snapshot())
    rig.iterm.screens[rig.sid] = IDLE
    result = await rig.deliverer.deliver(rig.sid, WAKE, 1, wake=True)
    assert (result.result, result.code) == ("refused", "unsupported")
    assert rig.iterm.sent == []


@pytest.mark.parametrize("text", [
    "[AiTerm] updates waiting, call run_status",
    "1",
    "[AiTerm] wrong_event 11111111-1111-1111-1111-111111111111; call run_status",
    "[AiTerm] worker_ended malformed; call run_status",
    "[AiTerm] worker_ended 11111111-1111-1111-1111-111111111111; call run_status extra",
])
async def test_a_wake_line_outside_the_app_grammar_is_refused(rig, text):
    result = await rig.deliverer.deliver(rig.sid, text, 1, wake=True)
    assert (result.result, result.code, result.reason) == (
        "refused", "wakeText", "a wake line is the app's fixed wake line or nothing")
    assert rig.iterm.sent == []


async def test_the_app_grammar_wake_line_passes(rig):
    text = "[AiTerm] worker_ended 11111111-1111-1111-1111-111111111111; call run_status"
    assert delivery.wake_text_problem(text) is None
    assert (await rig.deliverer.deliver(rig.sid, text, 1, wake=True)).result == "delivered"
    assert rig.iterm.sent == [(rig.sid, pasted(text)), (rig.sid, "\r")]


# -- why, in one word ----------------------------------------------------------------------------

@pytest.mark.parametrize("setup,code", [
    (lambda rig: rig.policy.clear(), "notChecked"),
    (lambda rig: setattr(rig.registry.get(rig.sid), "cli_version", "2.2.0"), "notChecked"),
    (lambda rig: rig.iterm.screens.__setitem__(rig.sid, CLAUDE_PERMISSION), "prompt"),
    (lambda rig: rig.iterm.screens.__setitem__(rig.sid, UNRECOGNISED), "unrecognisedScreen"),
    (lambda rig: setattr(rig.iterm, "screen_error", ItermUnavailable("no answer")), "screenUnread"),
    (lambda rig: setattr(rig.iterm, "send_error", ItermUnavailable("closed")), "itermRefused"),
    (lambda rig: rig.registry.apply_snapshot([]), "sessionClosed"),
    (lambda rig: rig.deliverer.set_ownership(rig.sid, 9), "ownership"),
])
async def test_each_refusal_names_its_reason_in_one_word(rig, setup, code):
    setup(rig)
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).code == code


@pytest.mark.parametrize("change,code", [
    (_another_process, "replaced"),
    (lambda rig: rig.deliverer.set_ownership(rig.sid, 2), "ownership"),
    (lambda rig: rig.iterm.screens.__setitem__(rig.sid, UNRECOGNISED), "unrecognisedScreen"),
])
async def test_an_enter_held_back_keeps_the_code_of_what_changed(rig, change, code):
    rig.deliverer.set_ownership(rig.sid, 1)
    rig.pauses.during.append(lambda: change(rig))
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert (result.result, result.code) == ("partial", code)


def test_the_reply_carries_the_code():
    assert DeliveryResult("refused", "you are typing", "typing").to_json() == {
        "result": "refused", "reason": "you are typing", "code": "typing"}
    assert DeliveryResult("delivered").to_json() == {"result": "delivered", "reason": None, "code": None}


async def test_paste_attribution_is_stamped_when_send_finishes(rig, monkeypatch):
    original = rig.iterm.send_text

    async def slow_send(sid, text):
        if text.startswith(PASTE_START):
            rig.clock.now += 10
        await original(sid, text)

    monkeypatch.setattr(rig.iterm, "send_text", slow_send)
    assert (await rig.deliverer.deliver(rig.sid, "hello", 1)).result == "delivered"
    assert rig.deliverer.delivered_within(rig.sid, rig.clock.now, 1)


def test_policy_is_read_again_only_when_its_file_changes(tmp_path, monkeypatch):
    path = tmp_path / "policy.json"
    monkeypatch.setattr(delivery, "POLICY_PATH", path)
    path.write_text(json.dumps({"claude": {"version": "2.1.301", "pasteSafe": True, "submitSafe": True}}))
    reads = []
    original = type(path).read_text

    def counted(file, *args, **kwargs):
        reads.append(file)
        return original(file, *args, **kwargs)

    monkeypatch.setattr(type(path), "read_text", counted)
    assert delivery.read_policy()["claude"].policy == "auto"
    assert delivery.read_policy()["claude"].policy == "auto"
    assert reads == [path]
    path.write_text('{}')
    assert delivery.read_policy()["claude"].policy == "off"
    path.unlink()
    assert delivery.read_policy()["claude"].policy == "off"


def test_policy_retries_a_transient_read_failure(tmp_path, monkeypatch):
    path = tmp_path / "policy.json"
    path.write_text(json.dumps({"claude": {"version": "2.1.301", "pasteSafe": True}}))
    monkeypatch.setattr(delivery, "POLICY_PATH", path)
    with monkeypatch.context() as patch:
        def fail(*args, **kwargs):
            raise OSError("temporary read failure")
        patch.setattr(type(path), "read_text", fail)
        assert delivery.read_policy()["claude"].policy == "off"
    assert delivery.read_policy()["claude"].policy == "pasteOnly"


async def test_a_sent_numbered_message_above_the_input_does_not_block_delivery(rig):
    rig.iterm.screens[rig.sid] = "❯ 1. Reply with only OK. Do not use tools.\n⏺ OK\n" + IDLE
    result = await rig.deliverer.deliver(rig.sid, "Continue", 1)
    assert result.result == "delivered"


async def test_a_numbered_paste_in_the_input_frame_gets_its_enter(rig):
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, CLAUDE_NUMBERED_PASTE))
    result = await rig.deliverer.deliver(rig.sid, "1. Fix X\n2. Fix Y", 1)
    assert result.result == "delivered"
    assert rig.iterm.sent == [(rig.sid, pasted("1. Fix X\n2. Fix Y")), (rig.sid, "\r")]


@pytest.mark.parametrize("state", ["idle", "working", "done"])
async def test_a_quoted_permission_above_the_input_is_not_an_unannounced_prompt(rig, state):
    rig.registry.set_state(rig.sid, state)
    rig.iterm.screens[rig.sid] = '⏺ The dialog says "Do you want to proceed?"\n' + IDLE
    assert current_prompt(rig) is None


@pytest.mark.parametrize("state", ["idle", "working"])
async def test_update_words_above_codex_input_never_send_escape(rig, state):
    await _now_codex(rig)
    rig.registry.set_state(rig.sid, state)
    rig.iterm.screens[rig.sid] = '• Read models.py\n  update_prompt=("Update now", "Skip until next version"),\n' + CODEX_WORKING
    assert current_prompt(rig) is None
    assert await rig.deliverer.dismiss_startup(rig.sid) is False
    assert rig.iterm.sent == []


async def test_even_an_update_dialog_is_not_declined_while_codex_is_working(rig):
    await _now_codex(rig)
    rig.registry.set_state(rig.sid, "working")
    rig.iterm.screens[rig.sid] = CODEX_UPDATE
    assert await rig.deliverer.dismiss_startup(rig.sid) is False
    assert rig.iterm.sent == []


def test_sent_numbered_text_in_claudes_transcript_view_is_not_a_menu():
    screen = "❯ 1. Fix X\n  2. Fix Y\n⏺ OK\nShowing detailed transcript · ctrl+o to toggle · ? for shortcuts"
    assert open_prompt("claude", screen) is None
    assert not shows_input_box("claude", screen)


async def test_an_announced_prompt_keeps_its_marker_even_with_input_below(rig):
    rig.registry.set_state(rig.sid, "needsInput")
    rig.iterm.screens[rig.sid] = CLAUDE_PERMISSION + IDLE
    assert current_prompt(rig) == "permission"


async def test_update_dismissal_rechecks_working_after_reading_the_screen(rig):
    await _now_codex(rig)
    rig.iterm.screens[rig.sid] = CODEX_UPDATE
    read = rig.iterm.screen_text

    async def starts_working(session_id):
        screen = await read(session_id)
        rig.registry.set_state(session_id, "working")
        return screen

    rig.iterm.screen_text = starts_working
    assert await rig.deliverer.dismiss_startup(rig.sid) is False
    assert rig.iterm.sent == []


@pytest.mark.parametrize("screen,expected,input_box", [
    (IDLE, None, True),
    (CLAUDE_EFFORT, "menu", False),
])
def test_a_quoted_transcript_footer_above_live_input_or_a_menu_is_not_transcript_view(screen, expected, input_box):
    screen = '⏺ transcript_view=("Showing detailed transcript · ctrl+o to toggle",)\n' + screen
    assert open_prompt("claude", screen, needs_input=False) == expected
    assert shows_input_box("claude", screen) == input_box


async def test_update_words_above_a_numbered_codex_draft_never_send_escape(rig):
    await _now_codex(rig)
    rig.iterm.screens[rig.sid] = '• Read models.py\n  update_prompt=("Update now", "Skip until next version"),\n› 1. A numbered draft'
    assert await rig.deliverer.dismiss_startup(rig.sid) is False
    assert rig.iterm.sent == []


def test_the_update_offer_can_select_its_last_option():
    screen = CODEX_UPDATE.replace("› 1.", "  1.").replace("  3.", "› 3.")
    assert delivery.shows_update_offer("codex", screen)


async def test_a_transcript_footer_quoted_in_a_multiline_draft_gets_its_enter(rig):
    screen = CLAUDE_NUMBERED_PASTE.replace("2. Fix Y", "2. Handle Showing detailed transcript · ctrl+o to toggle")
    assert open_prompt("claude", screen) is None
    assert shows_input_box("claude", screen)
    rig.pauses.during.append(lambda: rig.iterm.screens.__setitem__(rig.sid, screen))
    result = await rig.deliverer.deliver(rig.sid, "1. Fix X\n2. Handle Showing detailed transcript · ctrl+o to toggle", 1)
    assert result.result == "delivered"


# Transcript text above an idle or done tab's empty input box, quoting a prompt's markers: the screen
# read_task calls promptless.
QUOTED_MENU = '⏺ That dialog has no "Enter to select" marker, which matters.\n' + IDLE
QUOTED_PERMISSION = '⏺ Confirmed: "Do you want to proceed?" quoted above reads as `permission`.\n' + IDLE


@pytest.mark.parametrize("screen", [QUOTED_MENU, QUOTED_PERMISSION])
@pytest.mark.parametrize("state", ["idle", "done"])
async def test_a_quoted_marker_above_the_input_box_takes_a_message(rig, screen, state):
    rig.registry.set_state(rig.sid, state)
    rig.iterm.screens[rig.sid] = screen
    assert current_prompt(rig) is None
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("delivered", None)


@pytest.mark.parametrize("state", ["idle", "done", "working", "needsInput"])
async def test_a_real_menu_is_refused_whatever_the_session_says(rig, state):
    rig.registry.set_state(rig.sid, state)
    rig.iterm.screens[rig.sid] = CLAUDE_MENU
    assert current_prompt(rig) == "menu"
    assert await rig.deliverer.deliver(rig.sid, "hello", 1) == DeliveryResult("refused", "a menu prompt is open")
    assert rig.iterm.sent == []


async def test_the_check_before_enter_reads_the_state_the_session_has_then(rig):
    # A needs-input hook that lands while the paste settles makes the markers above the input count.
    def announced():
        rig.registry.set_state(rig.sid, "needsInput")
        rig.iterm.screens[rig.sid] = CLAUDE_PERMISSION + IDLE

    rig.registry.set_state(rig.sid, "done")
    rig.iterm.screens[rig.sid] = QUOTED_PERMISSION
    rig.pauses.during.append(announced)
    result = await rig.deliverer.deliver(rig.sid, "hello", 1)
    assert result == DeliveryResult("partial", "before Enter, a permission prompt is open; the text waits unsent in the input")


async def test_close_idle_worker_preserves_other_tabs_and_types_nothing(rig):
    rig.registry.set_conversation(rig.sid, "old-conversation")
    rig.registry.set_state(rig.sid, "done")
    rig.deliverer.set_ownership(rig.sid, 1)
    window = rig.registry.get(rig.sid).window_id
    other = await rig.iterm.create_tab(window, {"aiterm_task": "t1"})
    result = await rig.deliverer.close_idle(rig.sid, 1, "old-conversation", TerminalOwner(task_id="t1"))
    assert result.result == "delivered"
    assert rig.sid not in rig.iterm.sessions
    assert other in rig.iterm.sessions
    assert rig.iterm.sent == []


@pytest.mark.parametrize("change", ["working", "holds_turn", "test_activity", "ownership", "conversation", "typing", "permission"])
async def test_close_idle_worker_refuses_changed_or_person_owned_input(rig, change):
    from aitermd.models import BackgroundJob, TestActivity
    rig.registry.set_conversation(rig.sid, "old-conversation")
    rig.registry.set_state(rig.sid, "done")
    rig.deliverer.set_ownership(rig.sid, 1)
    if change == "working":
        rig.registry.set_state(rig.sid, "working")
    elif change == "holds_turn":
        rig.registry.set_stop_work(rig.sid, (BackgroundJob("shell", "sleep 60", task_id="t1"),))
    elif change == "test_activity":
        rig.registry.get(rig.sid).test_activity = TestActivity("r1", "swift", "running")
    elif change == "ownership":
        rig.deliverer.set_ownership(rig.sid, 2)
    elif change == "conversation":
        rig.registry.set_conversation(rig.sid, "new-conversation")
    elif change == "typing":
        rig.guard.note_key(rig.sid, rig.clock(), "x")
    else:
        rig.iterm.screens[rig.sid] = CLAUDE_PERMISSION
    result = await rig.deliverer.close_idle(rig.sid, 1, "old-conversation", TerminalOwner(task_id="t1"))
    assert result.result == "refused"
    if change in ("working", "holds_turn", "test_activity"):
        assert result.code == "prompt"
    assert rig.sid in rig.iterm.sessions
    assert rig.iterm.sent == []


@pytest.mark.parametrize("event", delivery.WAKE_EVENTS)
def test_signal_wakes_accept_only_fixed_event_names_and_uuid_identifiers(event):
    identity = "2f9c4b7e-5a1d-4c3b-9e8f-0a1b2c3d4e5f"
    assert delivery.wake_text_problem(f"[AiTerm] {event} {identity}; call run_status") is None
    assert delivery.wake_text_problem(f"[AiTerm] {event} PAY-123; call run_status") is not None
    assert delivery.wake_text_problem(f"[AiTerm] hostile 1 {identity}; call run_status") is not None
    assert delivery.wake_text_problem(f"[AiTerm] {event} {identity}; run this 1") is not None


async def test_input_state_is_empty_when_the_keys_seen_leave_it_empty_without_reading_the_screen(rig):
    assert await rig.deliverer.input_state(rig.sid) == "empty"
    assert rig.iterm.screen_reads == [] and rig.iterm.sent == []


async def test_input_state_is_unsent_for_a_draft_typed_long_ago_and_empty_once_the_screen_shows_it_gone(rig):
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "a")  # typed long ago, never sent
    rig.iterm.screens[rig.sid] = drafted("half a thought")
    assert await rig.deliverer.input_state(rig.sid) == "unsent"
    rig.iterm.screens[rig.sid] = IDLE  # Delete emptied it, which no key tells
    assert await rig.deliverer.input_state(rig.sid) == "empty"
    # Read, never noted: the guard still counts the input as possibly holding text.
    assert rig.guard.has_unsent_input(rig.sid) and rig.iterm.sent == []


async def test_input_state_is_unsent_while_you_type(rig):
    rig.guard.note_key(rig.sid, rig.clock.now, "a")
    rig.iterm.screens[rig.sid] = IDLE
    assert await rig.deliverer.input_state(rig.sid) == "unsent"


async def test_input_state_of_a_screen_with_no_input_to_read_is_what_the_keys_tell(rig):
    await rig.iterm.user_runs(rig.sid, "codex", job_pid=4343)
    rig.registry.apply_snapshot(await rig.iterm.snapshot())
    rig.iterm.screens[rig.sid] = CODEX_IDLE
    rig.guard.forget(rig.sid)  # no key seen since it began: its history is unknown
    assert await rig.deliverer.input_state(rig.sid) == "unknown"
    rig.guard.note_key(rig.sid, rig.clock.now - 600, "a")
    assert await rig.deliverer.input_state(rig.sid) == "unsent"
    rig.guard.note_key(rig.sid, rig.clock.now - 60, "\x15")  # Ctrl-U: known empty
    assert await rig.deliverer.input_state(rig.sid) == "empty"


async def test_input_state_of_an_unread_screen_is_unknown_and_of_a_closed_session_empty(rig):
    rig.guard.forget(rig.sid)
    rig.iterm.screen_error = ItermUnavailable("iTerm2 did not answer within 10s")
    assert await rig.deliverer.input_state(rig.sid) == "unknown"
    rig.iterm.screen_error = None
    await rig.iterm.user_closes_session(rig.sid)
    assert await rig.deliverer.input_state(rig.sid) == "empty"


@pytest.mark.parametrize('change', ['ownership', 'conversation', 'working', 'holds_turn', 'typing', 'process'])
async def test_close_idle_rechecks_takeover_and_worker_state_after_the_owner_read(rig, monkeypatch, change):
    from aitermd.models import BackgroundJob
    rig.registry.set_conversation(rig.sid, 'old-conversation')
    rig.registry.set_state(rig.sid, 'done')
    rig.deliverer.set_ownership(rig.sid, 1)
    started, release = asyncio.Event(), asyncio.Event()
    close = rig.iterm.close_session

    async def held(*args, **kwargs):
        started.set()
        await release.wait()
        return await close(*args, **kwargs)

    monkeypatch.setattr(rig.iterm, 'close_session', held)
    closing = asyncio.create_task(rig.deliverer.close_idle(rig.sid, 1, 'old-conversation', TerminalOwner(task_id='t1')))
    try:
        await asyncio.wait_for(started.wait(), 2)
        if change == 'ownership':
            rig.deliverer.set_ownership(rig.sid, 2)
        elif change == 'conversation':
            rig.registry.set_conversation(rig.sid, 'new-conversation')
        elif change == 'working':
            rig.registry.set_state(rig.sid, 'working')
        elif change == 'holds_turn':
            rig.registry.set_stop_work(rig.sid, (BackgroundJob('task', 'Background task', task_id='__agy_background__'),))
        elif change == 'typing':
            rig.guard.note_key(rig.sid, rig.clock(), 'x')
        else:
            raw = await rig.iterm.snapshot()
            raw[0].job_pid = (raw[0].job_pid or 0) + 1
            rig.registry.apply_snapshot(raw)
        release.set()
        result = await asyncio.wait_for(closing, 2)
        assert result.result == 'refused'
        assert rig.sid in rig.iterm.sessions and rig.iterm.sent == []
    finally:
        release.set()
        if not closing.done():
            closing.cancel()
        await asyncio.gather(closing, return_exceptions=True)


async def test_close_idle_refuses_uncorroborated_agy(rig):
    """Uncorroborated agy sessions must not be closed by session.closeIdle even when state is done."""
    await rig.iterm.user_runs(rig.sid, "agy", job_pid=999)
    rig.iterm.screens[rig.sid] = "> \n"
    rig.registry.apply_snapshot(await rig.iterm.snapshot())
    assert rig.registry.get(rig.sid).agent == "agy"
    rig.registry.set_conversation(rig.sid, "conv-1")
    rig.registry.set_state(rig.sid, "done")
    rig.deliverer.set_ownership(rig.sid, 1)
    rig.deliverer._process_refusal = lambda _sid: "Antigravity has not yet reported its status line"

    result = await rig.deliverer.close_idle(rig.sid, 1, "conv-1", TerminalOwner(task_id="t1"))
    assert (result.result, result.code) == ("refused", "prompt")
    assert rig.sid in rig.iterm.sessions

    rig.deliverer._process_refusal = lambda _sid: None
    ok = await rig.deliverer.close_idle(rig.sid, 1, "conv-1", TerminalOwner(task_id="t1"))
    assert ok.result == "delivered"
    assert rig.sid not in rig.iterm.sessions


async def test_deliver_require_idle_refuses_holding_before_paste_and_before_enter(rig):
    """deliver(require_idle=True) refuses while holds_turn is active before paste and holds Enter if a hold
    arrives during the paste settle window; require_idle=False still delivers control/pause notes."""
    from aitermd.models import BackgroundJob
    rig.registry.set_state(rig.sid, "done")
    rig.deliverer.set_ownership(rig.sid, 1)
    rig.registry.set_stop_work(rig.sid, (BackgroundJob("shell", "sleep 60", task_id="t1"),))

    refused = await rig.deliverer.deliver(rig.sid, PROMPT, 1, require_idle=True)
    assert (refused.result, refused.code) == ("refused", "prompt")
    assert rig.iterm.sent == []

    # Control notes (require_idle=False) still deliver while holding.
    control = await rig.deliverer.deliver(rig.sid, PROMPT, 1, require_idle=False)
    assert control.result == "delivered"

    # A hold appearing during the paste settle window holds Enter back (`partial`, code `prompt`).
    rig.registry.set_stop_work(rig.sid, ())
    rig.iterm.sent.clear()

    async def hold_during_settle(_seconds: float) -> None:
        rig.registry.set_stop_work(rig.sid, (BackgroundJob("shell", "sleep 60", task_id="t2"),))

    rig.deliverer._sleep = hold_during_settle
    partial = await rig.deliverer.deliver(rig.sid, PROMPT, 1, require_idle=True)
    assert (partial.result, partial.code) == ("partial", "prompt")


async def test_close_idle_refuses_between_polls_process_replacement(rig):
    """If a replacement agent starts in the pane between polls (same or new PID), close_session's live
    (jobPid, commandLine) check refuses with `replaced` even when the screen shows an input box."""
    await rig.iterm.user_runs(rig.sid, "agy", job_pid=901)
    rig.iterm.screens[rig.sid] = "> \n"
    rig.registry.apply_snapshot(await rig.iterm.snapshot())
    rig.registry.set_conversation(rig.sid, "conv-old")
    rig.registry.set_state(rig.sid, "done")
    rig.deliverer.set_ownership(rig.sid, 1)
    rig.deliverer._process_refusal = lambda _sid: None

    # New agy process starts without a poll updating the registry.
    await rig.iterm.user_runs(rig.sid, "agy", job_pid=902)
    refused = await rig.deliverer.close_idle(rig.sid, 1, "conv-old", TerminalOwner(task_id="t1"))
    assert (refused.result, refused.code) == ("refused", "replaced")
    assert rig.sid in rig.iterm.sessions
