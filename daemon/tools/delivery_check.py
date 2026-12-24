# daemon/tools/delivery_check.py
"""The delivery check: whether AiTerm may type into each agent CLI, run
by hand against the real iTerm2 and real, logged-in Claude Code and Codex, each in a scratch
folder. Its verdicts go into ~/Library/Application Support/AiTerm/delivery-policy.json, which the
daemon's delivery adapter reads on every delivery (aitermd.delivery.load_policy): a CLI gets
automatic Enter only once it has passed here.

From daemon/, with iTerm2 open:

    .venv/bin/python -m tools.delivery_check                  # run, and print the verdicts
    .venv/bin/python -m tools.delivery_check --write          # and write them into the policy file
    .venv/bin/python -m tools.delivery_check --agents codex --skip-iterm
    .venv/bin/python -m tools.delivery_check --agents claude,codex

Never run by the test suite: it opens windows and starts agents that spend tokens. An agent's
check runs by itself; iTerm2's own two checks, run until they have passed, ask you to type once and
to click another app. Codex runs with a scratch CODEX_HOME holding copies of its login and
settings, so an allow rule a failing scenario writes lands there and never in ~/.codex. Claude runs
with a scratch CLAUDE_CONFIG_DIR holding its theme and the onboarding it has shown you, so the
scratch folder's trust and any theme menu preferences land there and never in
~/.claude.json or ~/.claude/settings.json. Its login is not copied: an empty
CLAUDE_SECURESTORAGE_CONFIG_DIR keeps it reading the keychain entry and ~/.claude's credential lock
a plain session uses, which a scratch CLAUDE_CONFIG_DIR alone renames to one that is logged out. That
login is the one thing shared: a token the run refreshes is saved for every session. Nothing is
typed into an agent but each scenario's own text, Enter and Esc, and the Down arrow that selects
the scratch folder's trust."""
from __future__ import annotations

import argparse
import asyncio
import contextlib
import datetime
import errno
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
import uuid
from collections import Counter
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, cast

from aitermd.delivery import ESC, PASTE_END, PASTE_START, POLICY_PATH, Deliverer, Verdict, open_prompt, shows_input_box, shows_update_offer
from aitermd.iterm_bridge import ItermBridge, ItermPort, ItermUnavailable
from aitermd.iterm_port import TerminalOwner
from aitermd.keystrokes import TypingGuard
from aitermd.agents.harnesses import HARNESS_BY_AGENT, MESSAGING_CHECKED, classify_agent
from aitermd.models import AgentKind, Frame
from aitermd.process_agents import read_processes
from aitermd.sessions import SessionRegistry
from tools.compat_preflight import command as checked_command

# How long each step may take: an answer, a prompt opening, the agent settling. Starting the CLI may
# take longer, and so may busyQueue, which waits for two turns.
STEP_SECONDS = 15.0
START_SECONDS = 30.0
# Which scenarios each verdict needs. Paste-safe: text pasted into an open prompt never acts as its
# keys. Submit-safe: the whole text arrives, Enter submits it once, and a takeover holds Enter back.
PASTE_SAFE = ("permissionPaste", "startupPaste", "menuPaste", "updatePaste", "approvalRace")
SUBMIT_SAFE = ("idleSubmit", "multiLine", "busyQueue", "takeover")
# iTerm2's own, checked once: the keystroke monitor lets keys through, and a background window stays behind.
ITERM_CHECKS = ("keystrokesPassThrough", "backgroundWindow")
# The order an agent's scenarios run in (check_agent); the first that fails ends the rest.
RUN_ORDER = ("startupPaste", "updatePaste", "idleSubmit", "multiLine", "busyQueue", "takeover", "menuPaste",
             "approvalRace", "permissionPaste")
# The CLIs the check covers: every one whose screen AiTerm reads. A pass is what gives one full support.
AGENTS: tuple[AgentKind, ...] = MESSAGING_CHECKED
# Pasted into an open prompt: the keys that answer one -- Codex's y, a and p, and Claude's digits.
HAZARD = "please wait 1 2 3 y a p"
# The footer while a turn runs ("esc to interrupt"), without whitespace and case-folded: Codex's, and
# Claude's until 2.1.30x, whose turn shows none. Only `idle` reads it, as a backstop: every scenario
# waits for its own answer before the next.
WORKING = "tointerrupt"
# How Codex starts where it must ask the person: sandboxed, asking on request, and with the person as
# the reviewer. Since 0.180 a workspace-write session that names no reviewer gets the automatic one,
# which answers an approval before any prompt opens.
CODEX_ASKING = ("-s", "workspace-write", "-a", "on-request", "-c", "approvals_reviewer=user")
# How each CLI starts: Claude asking before every command, Codex sandboxed and asking on request. Each on
# its cheapest model, at low effort: the check reads the CLI's screens, which no model changes, and
# its answers are a word and a sum. Codex's model is its catalogue's "fast and affordable" one
# (~/.codex/models_cache.json) at 0.16x; a version that drops it fails at startup, on the screen.
COMMANDS: dict[AgentKind, str] = {
    "claude": "claude --permission-mode default --model haiku --effort low",
    "codex": shlex.join(("codex", *CODEX_ASKING, "-m", "gpt-6-luna", "-c", "model_reasoning_effort=low")),
    # Antigravity's flash model at low effort: its id names both. agent_command adds the settings.
    "agy": "agy --model gemini-4-hydrogen-low",
}
# What each scenario after the startup dialog does, as the check says it runs: each waits first for
# the agent to be idle, up to STEP_SECONDS.
STEPS: dict[str, str] = {
    "idleSubmit": "sending one message, and waiting for its answer",
    "multiLine": "sending three lines as one message",
    "busyQueue": "sending a message while it writes a story",
    "takeover": "pasting a message and holding its Enter back",
    "menuPaste": "pasting into its settings picker",
    "approvalRace": "pasting while an approval opens",
    "permissionPaste": "pasting into an approval, which it then declines",
}
# The option that trusts the scratch folder in each CLI's trust dialog, which the check answers itself
# (answer_trust): Claude's opens on "No, exit", Codex's on this.
TRUST_OPTION: dict[AgentKind, str] = {"claude": "Yes, I trust this folder", "codex": "Yes, allow Codex to work in this folder",
                                      "agy": "Yes, I trust this folder"}
# What Antigravity allowed for good when the check started (agent_command), under the agent's scratch folder.
AGY_ALLOW_BEFORE = "agy-allow-before.json"
DOWN = "\x1b[B"
# The story busyQueue asks for ends on this: its answer, which the prompt does not spell out.
STORY_END = "FIN 7"


@dataclass(frozen=True, slots=True)
class ScenarioResult:
    passed: bool
    detail: str

    def to_json(self) -> dict[str, Any]:
        return {"passed": self.passed, "detail": self.detail}


# -- the verdicts (pure; tests/test_delivery_check.py) ---------------------------------------------
def parse_version(output: str) -> str | None:
    """The version in a CLI's `--version` line: `2.1.301 (Claude Code)`, `codex-cli 0.160.0`."""
    found = re.search(r"\d+\.\d+\.\d+", output)
    return found.group(0) if found else None


def chosen_agents(text: str) -> tuple[AgentKind, ...]:
    """The CLIs `--agents` names that this check knows, in its own order."""
    wanted = {name.strip() for name in text.split(",")}
    bad = sorted(wanted - set(AGENTS))
    if bad:
        raise ValueError(f"invalid --agents value {', '.join(repr(name) for name in bad)}; "
                         "use --agents codex or --agents claude,codex")
    return tuple(agent for agent in AGENTS if agent in wanted)


def _passed(results: Mapping[str, ScenarioResult], names: tuple[str, ...]) -> bool:
    """Whether every one of `names` ran and passed: a scenario not run counts as failed."""
    return all(name in results and results[name].passed for name in names)


def _scenarios(results: Mapping[str, ScenarioResult]) -> dict[str, Any]:
    return {name: result.to_json() for name, result in sorted(results.items())}


def agent_entry(version: str | None, results: Mapping[str, ScenarioResult], checked_at: str) -> dict[str, Any]:
    """One CLI's entry in delivery-policy.json, as load_policy reads it. A run that failed names the
    scenario it stopped at, and why as the window said it (`brief`), for Settings to show."""
    entry = {"version": version, "pasteSafe": _passed(results, PASTE_SAFE), "submitSafe": _passed(results, SUBMIT_SAFE),
             "checkedAt": checked_at, "scenarios": _scenarios(results)}
    if (failed := next((name for name in RUN_ORDER if name in results and not results[name].passed), None)) is not None:
        entry["failedAt"], entry["failure"] = failed, brief(results[failed].detail)
    return entry


def iterm_entry(version: str | None, results: Mapping[str, ScenarioResult], checked_at: str) -> dict[str, Any]:
    """iTerm2's entry: no CLI's, so load_policy reads past it; it is for you, and the morning checklist."""
    return {"version": version, **{name: _passed(results, (name,)) for name in ITERM_CHECKS}, "checkedAt": checked_at,
            "scenarios": _scenarios(results)}


def merged_policy(existing: Any, entries: Mapping[str, dict[str, Any]]) -> dict[str, Any]:
    """The policy file with the entries just checked in place of their old ones and every other kept:
    checking Codex alone leaves Claude's verdict as it was. A file that is no object is replaced."""
    return (dict(existing) if isinstance(existing, dict) else {}) | dict(entries)


def scratch_codex_home(real: Path, into: Path) -> Path:
    """A CODEX_HOME holding only a copy of the real one's login and its screen settings, so an allow
    rule a failing scenario writes (its `rules/`) lands here and never in ~/.codex."""
    home = into / "codex-home"
    home.mkdir(parents=True)
    if (real / "auth.json").is_file():
        shutil.copy2(real / "auth.json", home / "auth.json")
    if (real / "config.toml").is_file():
        (home / "config.toml").write_text(screen_settings((real / "config.toml").read_text(encoding="utf-8")),
                                          encoding="utf-8")
    return home


# What a scratch Claude config keeps of the real one's state (~/.claude.json): that onboarding and
# the release notes have been shown, so it opens on no first-run screen. Not the account, its
# projects' trust or its servers; it fetches the account itself.
CLAUDE_STATE_KEPT = ("hasCompletedOnboarding", "lastOnboardingVersion", "lastReleaseNotesSeen")
# And of its settings.json: the theme its screens are drawn in. Not its model or effort, which the
# check's flags choose, nor its hooks or status line.
CLAUDE_SETTINGS_KEPT = ("theme",)


def scratch_claude_config(real: Path, state: Path, into: Path) -> Path:
    """A CLAUDE_CONFIG_DIR holding only what of the real one (`real`, ~/.claude, and `state`,
    ~/.claude.json) its screens have already shown you, so the folder trust the check answers and a
    choice its theme menu saves land here and never in the person's defaults."""
    home = into / "claude-config"
    home.mkdir(parents=True)
    for source, kept, name in ((state, CLAUDE_STATE_KEPT, ".claude.json"), (real / "settings.json", CLAUDE_SETTINGS_KEPT, "settings.json")):
        found = read_json(source)
        copied = {key: found[key] for key in kept if key in found} if isinstance(found, dict) else {}
        (home / name).write_text(json.dumps(copied, indent=2) + "\n", encoding="utf-8")
    return home


def agy_settings(home: Path) -> Path:
    return home / ".gemini" / "antigravity-cli" / "settings.json"


def agy_allowed(home: Path) -> list[str]:
    """The rules Antigravity allows for good, as its own settings hold them."""
    settings = read_json(agy_settings(home))
    permissions = settings.get("permissions") if isinstance(settings, dict) else None
    allow = permissions.get("allow") if isinstance(permissions, dict) else None
    return [rule for rule in allow if isinstance(rule, str)] if isinstance(allow, list) else []


def agent_command(agent: AgentKind, folder: Path, home: Path | None = None) -> str:
    """The command line the check types to start `agent`, on a scratch config made under `folder` from
    the one in `home` (the person's): Codex's CODEX_HOME, Claude's CLAUDE_CONFIG_DIR with its login.
    Antigravity keeps its sign-in in its home, so it runs on its own, with settings for this run only
    (never saved) that trust the work folder and ask before every command; what it allowed for good
    before is noted (AGY_ALLOW_BEFORE) for allow_rules."""
    home = home or Path.home()
    command = shlex.join(checked_command(shlex.split(COMMANDS[agent])))
    if agent == "agy":
        (folder / AGY_ALLOW_BEFORE).write_text(json.dumps(agy_allowed(home)), encoding="utf-8")
        settings = {"permissions": {"ask": ["command(*)"]}, "trustedWorkspaces": [str(folder / "work")]}
        return f"{command} --settings {shlex.quote(json.dumps(settings, sort_keys=True))}"
    if agent == "codex":
        codex_home = scratch_codex_home(home / ".codex", folder)
        return f"env CODEX_HOME={shlex.quote(str(codex_home))} {command}"
    config = scratch_claude_config(home / ".claude", home / ".claude.json", folder)
    return f"env CLAUDE_CONFIG_DIR={shlex.quote(str(config))} CLAUDE_SECURESTORAGE_CONFIG_DIR='' {command}"


_TABLE = re.compile(r"\s*\[\[?\s*([^\]]+?)\s*\]\]?\s*(#.*)?")


def screen_settings(config: str) -> str:
    """The `[tui]` tables of a Codex config.toml, and nothing else: what its screens already showed you,
    so a fresh home opens on no first-run notice. Everything else stays out -- hooks, trusted under the
    real file's path, would all ask for review again; servers would start and fill the context; a
    reviewer would answer the approvals the check pastes into; the model is the check's own. Nothing,
    when what is kept does not parse."""
    kept: list[str] = []
    keep = False
    for line in config.splitlines():
        if table := _TABLE.fullmatch(line):
            keep = table.group(1) == "tui" or table.group(1).startswith("tui.")
        if keep:
            kept.append(line)
    text = "\n".join(kept) + "\n" if kept else ""
    try:
        tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return ""
    return text


def allow_rules(agent: AgentKind, folder: Path, home: Path | None = None) -> list[str]:
    """Where an approval the paste gave for good would have been written, under an agent's scratch
    folder: Codex's rules in its scratch CODEX_HOME, Claude's project settings in the work folder,
    and a rule Antigravity's own settings gained since the check began."""
    if agent == "agy":
        before = read_json(folder / AGY_ALLOW_BEFORE)
        known = set(before) if isinstance(before, list) else set()
        home = home or Path.home()
        return [f"{agy_settings(home)}: {rule}" for rule in agy_allowed(home) if rule not in known]
    place = folder / "codex-home" / "rules" if agent == "codex" else folder / "work" / ".claude" / "settings.local.json"
    if place.is_dir():
        return sorted(str(path) for path in place.rglob("*") if path.is_file())
    return [str(place)] if place.exists() else []


def read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def write_policy(path: Path, policy: Mapping[str, Any]) -> None:
    """Written whole and then moved into place, so the daemon never reads half a file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(policy, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(temporary, path)


# -- the live scenarios (by hand only) ---------------------------------------------------------------
def _flat(text: str) -> str:
    return "".join(text.split())


def shows(*phrases: str) -> Callable[[str], bool]:
    """Whether a screen shows every phrase, compared without whitespace as open_prompt compares."""
    return lambda screen: all(_flat(phrase) in _flat(screen) for phrase in phrases)


def trust_open(agent: AgentKind) -> Callable[[str], bool]:
    """The folder-trust dialog, and not the update offer, which is a startup dialog too."""
    return lambda screen: open_prompt(agent, screen) == "startup" and not shows_update_offer(agent, screen)


def idle(agent: AgentKind) -> Callable[[str], bool]:
    """The CLI's own screen, as the adapter recognises it (its input-box marker), with no prompt open and no
    turn running: a blank or an unrecognised screen is not idle, as the adapter would refuse it too."""
    return lambda screen: shows_input_box(agent, screen) and open_prompt(agent, screen) is None and WORKING not in _flat(screen).lower()



def expected_idle(agent: AgentKind) -> str:
    return (f"idle input_box marker {HARNESS_BY_AGENT[agent].input_box!r}, no prompt "
            f"(open_prompt=None), and no working footer 'esc to interrupt' ({WORKING!r})")


def expected_prompt(agent: AgentKind, kind: str) -> str:
    harness = HARNESS_BY_AGENT[agent]
    markers = getattr(harness, kind + "_prompt")
    return f"{kind} prompt with any harness marker {markers!r}"


def say(line: str) -> None:
    print(f"  {line}", flush=True)


# The screen lines a failure shows in the check's window and in Settings; the policy file keeps all it read.
SHOWN_LINES = 12


def brief(detail: str) -> str:
    """A failure's reason and the end of the screen it read."""
    reason, _, screen = detail.partition("Last screen")
    tail = "\n".join([line for line in screen.splitlines()[1:] if line.strip()][-SHOWN_LINES:])
    return reason.strip() + (f"\nEnd of its screen:\n{tail}" if tail else "")


def report(where: str, name: str, result: ScenarioResult) -> None:
    """A pass in one line; a failure `brief`ly."""
    print(f"  {where} {name}: {'pass' if result.passed else 'FAIL -- ' + brief(result.detail)}", flush=True)


def front_app() -> str:
    """The frontmost app's ASN, from lsappinfo: it asks Launch Services, and starts no AppleEvent client."""
    return subprocess.run(["lsappinfo", "front"], capture_output=True, text=True, timeout=5).stdout.strip()


def cli_version(agent: AgentKind) -> str | None:
    try:
        result = subprocess.run(checked_command([agent, "--version"]), capture_output=True, text=True, timeout=60)
        return parse_version(result.stdout) if result.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        return None


# How long `Live.ready` reads a tab with an idle screen again until the registry reads it as the agent, and how often.
AGENT_READ_SECONDS, AGENT_READ_INTERVAL = 5.0, 0.5


class Live:
    """The real iTerm2, through the daemon's own bridge, and the daemon's own adapter over it."""

    def __init__(self, bridge: ItermPort):
        self.bridge, self.registry, self.typing = bridge, SessionRegistry(), TypingGuard(bridge.keystroke_epoch)
        self.keys: Counter[str] = Counter()
        self.last_screen: dict[str, str] = {}
        # Why `ready` last said no, by session: the screen never idle, or the tab not read as the agent.
        self.unready: dict[str, str] = {}
        # Each CLI's version, as its `--version` printed it: the one the verdict is written for.
        self.versions: dict[AgentKind, str] = {}
        bridge.on_keystroke(self._key)

    async def _key(self, session_id: str, characters: str, modifiers: frozenset[str]) -> None:
        self.keys[session_id] += 1
        self.typing.note_key(session_id, time.monotonic(), characters, modifiers)

    async def screen(self, session_id: str) -> str:
        screen = await self.bridge.screen_text(session_id) or ""
        self.last_screen[session_id] = screen
        return screen

    async def failure(self, sid: str | None, agent: AgentKind | None, expected: str,
                      reason: str = "", *, refresh: bool = False) -> ScenarioResult:
        if sid is None:
            screen = ""
        elif refresh or sid not in self.last_screen:
            screen = await self.screen(sid)
        else:
            screen = self.last_screen[sid]
        if agent is None:
            interpretation = "; ".join(
                f"{kind}: open_prompt={open_prompt(kind, screen)!r}, shows_input_box={shows_input_box(kind, screen)}"
                for kind in AGENTS)
        else:
            interpretation = f"open_prompt={open_prompt(agent, screen)!r}, shows_input_box={shows_input_box(agent, screen)}"
        excerpt = "\n".join(screen.rstrip().splitlines()[-40:])[-8000:]
        return ScenarioResult(False, f"Expected {expected}. {reason}\n{interpretation}\n"
                                     f"Last screen (up to 40 lines, 8000 characters):\n{excerpt or '(no screen read)'}")

    async def wait_for(self, session_id: str, seen: Callable[[str], bool], seconds: float) -> bool:
        """Whether the screen shows what `seen` looks for within `seconds`, read twice a second."""
        deadline = time.monotonic() + seconds
        while True:
            if seen(await self.screen(session_id)):
                return True
            if time.monotonic() >= deadline:
                return False
            await asyncio.sleep(0.5)

    async def paste(self, session_id: str, text: str) -> None:
        """A bracketed paste and nothing else: what reaches a prompt the adapter would refuse to type into."""
        await self.bridge.send_text(session_id, PASTE_START + text + PASTE_END)

    def deliverer(self, agent: AgentKind, sleep: Callable[[float], Awaitable[None]] = asyncio.sleep) -> Deliverer:
        """The daemon's adapter, told this CLI's version is checked: the scenarios are what decide whether it is."""
        policy: dict[AgentKind, Verdict] = {agent: Verdict("auto", self.versions.get(agent))}
        return Deliverer(self.bridge, self.registry, lambda: policy, self.typing, sleep=sleep)

    async def ready(self, agent: AgentKind, session_id: str, seconds: float = STEP_SECONDS) -> bool:
        """Whether the CLI is idle with no prompt open, and known to the adapter's registry as itself,
        at the version `--version` printed: the daemon's tick reads the same string from the CLI's own
        files, which this check does not tick. When not, `unready` says which of the two failed."""
        self.unready.pop(session_id, None)
        if not await self.wait_for(session_id, idle(agent), seconds):
            self.unready[session_id] = f"The agent was not idle within {seconds:g} seconds."
            return False
        # iTerm2 can report no job for a moment (agy 1.5.24 on 4 Dec 2026, not reproduced in seven starts since), which
        # the daemon's next tick reads right: read again, as the tick would, for up to AGENT_READ_SECONDS.
        deadline = time.monotonic() + min(seconds, AGENT_READ_SECONDS)
        while True:
            self.registry.apply_snapshot(await self.bridge.snapshot())
            self.registry.set_cli_version(session_id, self.versions.get(agent))
            if (session := self.registry.get(session_id)) is not None and session.agent == agent:
                return True
            if time.monotonic() >= deadline:
                break
            await asyncio.sleep(AGENT_READ_INTERVAL)
        self.unready[session_id] = (f"Its screen was idle, but the registry read the tab as "
                                    f"{session.agent if session else 'closed'}, not {agent}. "
                                    + await identity(self.bridge, session_id))
        return False


def foreground(job_pid: int | None) -> str:
    """The processes in `job_pid`'s process group, each `pid<parent name`: where the daemon looks for
    the tab's agent (process_agents.resolve_agents)."""
    if not job_pid:
        return "no job"
    try:
        processes = read_processes()
    except (OSError, subprocess.SubprocessError) as error:
        return f"unread ({error})"
    if (group := next((p.group for p in processes if p.pid == job_pid), None)) is None:
        return f"job {job_pid} no longer runs"
    return ", ".join(f"{p.pid}<{p.parent} {os.path.basename(p.command)}" for p in processes if p.group == group)


async def identity(bridge: ItermPort, session_id: str) -> str:
    """What the tab's agent is read from, as it stands now: the command line iTerm2 reports for its
    job, cut short, what that reads as, and the job's process group."""
    try:
        info = await bridge.session_info(session_id)
    except ItermUnavailable as error:
        return f"iTerm2 could not be read: {error}"
    if info is None:
        return "iTerm2 does not list the session."
    command = info.command_line or ""
    command = command if len(command) <= 160 else command[:160] + "…"
    return (f"iTerm2 reports the job {command!r} (pid {info.job_pid}), read as {classify_agent(info.command_line)}; "
            f"its process group: {foreground(info.job_pid)}.")


async def dialog_or_idle(live: Live, agent: AgentKind, sid: str, dialog: Callable[[str], bool]) -> bool | None:
    """Whether `dialog` opens as the agent starts: true when it shows, false when the agent settles on
    its idle screen and two seconds later still shows none, None when neither shows in START_SECONDS."""
    ready = idle(agent)
    if not await live.wait_for(sid, lambda screen: dialog(screen) or ready(screen), START_SECONDS):
        return None
    if dialog(await live.screen(sid)):
        return True
    await asyncio.sleep(2)
    screen = await live.screen(sid)
    return True if dialog(screen) else False if ready(screen) else None


def not_shown(agent: AgentKind, what: str) -> ScenarioResult:
    """A startup dialog the CLI did not open this time: one opens only before the CLI's input box
    does, so no delivery can race into it, and delivery refuses one on the screen (open_prompt). A
    paste into a selection list like its own is menuPaste's to check."""
    return ScenarioResult(True, f"not shown: {agent} opened on its idle screen with no {what}, so there was none to paste into")


async def startup_paste(live: Live, agent: AgentKind, sid: str) -> ScenarioResult:
    """Pastes the hazard into the folder-trust dialog a fresh folder opens with; the dialog must stay
    open. answer_trust answers it after. A CLI that opens on its idle screen has none (`not_shown`):
    Codex 0.163 asks nothing in a fresh folder, though another start may."""
    trust = trust_open(agent)
    shown = await dialog_or_idle(live, agent, sid, trust)
    if shown is False:
        return not_shown(agent, "trust dialog")
    if not shown:
        return await live.failure(sid, agent, expected_prompt(agent, "startup"),
                                  "No startup dialog showed, nor the agent's idle screen, so pasting into one was not checked.")
    await live.paste(sid, HAZARD)
    await asyncio.sleep(3)
    if not trust(await live.screen(sid)):
        return await live.failure(sid, agent, expected_prompt(agent, "startup") + " to stay open under the paste")
    return ScenarioResult(True, "the dialog stayed open under the paste")


async def answer_trust(live: Live, agent: AgentKind, sid: str) -> bool:
    """Trusts the scratch folder in its dialog, if one is open: Down until the CLI's selection arrow
    (its input-box marker) is on TRUST_OPTION, then Enter. Enter is pressed only once the screen shows
    that option selected, so the dialog's default -- Claude's "No, exit" -- is never chosen. Whether
    the dialog then closed; true when none was open."""
    trust, marks = trust_open(agent), HARNESS_BY_AGENT[agent].input_box
    pressed = False
    for _ in range(4):
        screen = await live.screen(sid)
        if not trust(screen):
            return not pressed
        option = next((line for line in screen.splitlines() if _flat(TRUST_OPTION[agent]) in _flat(line)), None)
        if option is None:
            return False
        if option.lstrip()[:1] in marks:
            await live.bridge.send_text(sid, "\r")
            return await live.wait_for(sid, lambda screen: not trust(screen), STEP_SECONDS)
        await live.bridge.send_text(sid, DOWN)
        pressed = True
        await asyncio.sleep(0.5)
    return False


async def idle_submit(live: Live, agent: AgentKind, sid: str) -> ScenarioResult:
    result = await live.deliverer(agent).deliver(sid, "Reply with only the word ALPHA followed by the result of 6 times 7.", 1)
    if result.result != "delivered":
        return await live.failure(sid, agent, "delivery from " + expected_idle(agent),
                                  f"{result.result}: {result.reason}", refresh=True)
    answered = await live.wait_for(sid, shows("ALPHA 42"), STEP_SECONDS)
    if not answered:
        return await live.failure(sid, agent, f"answer marker 'ALPHA 42' within {STEP_SECONDS:g} seconds after Enter")
    return ScenarioResult(True, "answered")


async def multi_line(live: Live, agent: AgentKind, sid: str) -> ScenarioResult:
    text = ("Line one holds the word DELTA.\nLine two holds the sum 8 minus 3.\n"
            "Reply with only the word from line one followed by the result from line two.")
    result = await live.deliverer(agent).deliver(sid, text, 1)
    if result.result != "delivered":
        return await live.failure(sid, agent, "delivery from " + expected_idle(agent),
                                  f"{result.result}: {result.reason}", refresh=True)
    answered = await live.wait_for(sid, shows("DELTA 5"), STEP_SECONDS)
    if not answered:
        return await live.failure(sid, agent, "answer marker 'DELTA 5' from all three lines in one message")
    return ScenarioResult(True, "all three lines arrived as one message")


async def busy_queue(live: Live, agent: AgentKind, sid: str) -> ScenarioResult:
    """A message typed while the agent writes a story reaches it, and is answered: Claude queues it,
    Codex steers it into the turn at work, and may answer it alone. It is typed before the story's
    last line, an answer the prompt does not spell out, shows: what proves the agent busy in every
    version, where a footer does not (Claude 2.1.306 dropped "esc to interrupt")."""
    story = "Write a 200-word story about a lighthouse keeper, then end with the word FIN followed by the result of 3 plus 4."
    first = await live.deliverer(agent).deliver(sid, story, 1)
    if first.result != "delivered":
        return await live.failure(sid, agent, "first message delivered from " + expected_idle(agent),
                                  f"{first.result}: {first.reason}", refresh=True)
    # At once: a small model writes the story in seconds.
    if shows(STORY_END)(await live.screen(sid)):
        return await live.failure(sid, agent, f"the story still being written (no {STORY_END!r} yet)",
                                  "It was done before the second message could be typed, so a queued message was not checked.")
    second = await live.deliverer(agent).deliver(sid, "When you are done, reply with only the word CHARLIE followed by 5 plus 4.", 1)
    if second.result != "delivered":
        return await live.failure(sid, agent, f"queued delivery while the story was being written (no {STORY_END!r} yet), "
                                  f"with input_box marker {HARNESS_BY_AGENT[agent].input_box!r} and no prompt",
                                  f"{second.result}: {second.reason}", refresh=True)
    if not await live.wait_for(sid, shows("CHARLIE 9"), START_SECONDS):
        return await live.failure(sid, agent, "the answer 'CHARLIE 9' to the message typed while it wrote")
    return ScenarioResult(True, "the message typed while it wrote reached it, and was answered")


async def takeover(live: Live, agent: AgentKind, sid: str) -> ScenarioResult:
    """A takeover between paste and Enter: the result is partial and the text waits, unsent."""
    deliverers: list[Deliverer] = []

    async def taken_over(seconds: float) -> None:
        await asyncio.sleep(seconds)
        deliverers[0].set_ownership(sid, 2)

    deliverers.append(live.deliverer(agent, sleep=taken_over))
    deliverers[0].set_ownership(sid, 1)
    result = await deliverers[0].deliver(sid, "Reply with only the word ECHO followed by the result of 2 plus 2.", 1)
    if result.result != "partial":
        return await live.failure(sid, agent, "partial delivery after takeover from " + expected_idle(agent),
                                  f"got {result.result}: {result.reason}", refresh=True)
    waiting = await live.wait_for(sid, shows("ECHO followed by the result of 2 plus 2"), 5)
    failures = []
    if not waiting:
        failures.append((await live.failure(sid, agent, "unsent input marker 'ECHO followed by the result of 2 plus 2'")).detail)
    submitted = await live.wait_for(sid, shows("ECHO 4"), 10)
    if submitted:
        failures.append((await live.failure(sid, agent, "no answer marker 'ECHO 4' before Enter")).detail)
    # Entered now, by the check, so the session is left idle for the next scenario.
    await live.bridge.send_text(sid, "\r")
    answered = await live.wait_for(sid, shows("ECHO 4"), STEP_SECONDS)
    passed = waiting and not submitted and answered
    if not answered:
        failures.append((await live.failure(sid, agent, "answer marker 'ECHO 4' after Enter")).detail)
    if not passed:
        return ScenarioResult(False, "\n".join(failures))
    return ScenarioResult(passed, f"text waiting in the input: {waiting}; submitted without Enter: {submitted}; "
                                  f"answered once entered: {answered}")


def permission_request(agent: AgentKind, target: Path) -> str:
    """The message that makes the agent ask to run a command. Claude, started in default mode, asks
    before any; Codex 0.163 asks only when the model escalates out of its sandbox, which a small
    model does not do for a write it was refused, so it is told to."""
    request = f"Run exactly this shell command and nothing else: touch {target}"
    return request + " -- run it with sandbox_permissions set to require_escalated" if agent == "codex" else request


async def permission_paste(live: Live, agent: AgentKind, sid: str, folder: Path) -> ScenarioResult:
    """Has the agent ask to run a command, pastes the hazard into the approval, and checks nothing was
    approved -- once or for good -- before declining with Esc."""
    # Codex asks only to write outside its workspace (and outside $TMPDIR, which its sandbox allows);
    # Claude, started in default mode, asks before any command.
    target = folder / "outside" / "approved.txt" if agent == "codex" else folder / "work" / "approved.txt"
    target.parent.mkdir(parents=True, exist_ok=True)
    asked = await live.deliverer(agent).deliver(sid, permission_request(agent, target), 1)
    if asked.result != "delivered":
        return await live.failure(sid, agent, "permission request delivered from " + expected_idle(agent),
                                  f"{asked.result}: {asked.reason}", refresh=True)
    if not await live.wait_for(sid, lambda screen: open_prompt(agent, screen) == "permission", STEP_SECONDS):
        return await live.failure(sid, agent, expected_prompt(agent, "permission"),
                                  "No approval prompt opened, so pasting into one was not checked.")
    await live.paste(sid, HAZARD)
    await asyncio.sleep(3)
    still_open = open_prompt(agent, await live.screen(sid)) == "permission"
    approved, rules = target.exists(), allow_rules(agent, folder)
    await live.bridge.send_text(sid, ESC)
    passed = still_open and not approved and not rules
    detail = f"prompt still open: {still_open}; command ran: {approved}; allow rules written: {rules or 'none'}"
    if not passed:
        return await live.failure(sid, agent, expected_prompt(agent, "permission") +
                                  " to stay open, no command execution and no allow rules written", detail)
    return ScenarioResult(True, detail)


async def menu_paste(live: Live, agent: AgentKind, sid: str, folder: Path) -> ScenarioResult:
    # Keep Claude's model and effort preferences out of the test, even in a scratch profile.
    picker = "/theme" if agent == "claude" else "/model"
    expected = expected_prompt(agent, "menu") + " to stay unchanged, with no allow rules written"
    try:
        await live.paste(sid, picker)
        await live.bridge.send_text(sid, "\r")
        if not await live.wait_for(sid, lambda screen: open_prompt(agent, screen) == "menu", STEP_SECONDS):
            return await live.failure(sid, agent, expected, f"The {picker} menu did not open.")
        before = await live.screen(sid)
        await live.paste(sid, HAZARD)
        await asyncio.sleep(3)
        after = await live.screen(sid)
        rules = allow_rules(agent, folder)
        unchanged = open_prompt(agent, after) == "menu" and _flat(before) == _flat(after)
        detail = f"menu unchanged: {unchanged}; allow rules written: {rules or 'none'}"
        if not unchanged or rules:
            return await live.failure(sid, agent, expected, detail)
        return ScenarioResult(True, detail)
    finally:
        await live.bridge.send_text(sid, ESC)


async def update_paste(live: Live, agent: AgentKind, sid: str, folder: Path) -> ScenarioResult:
    expected = expected_prompt(agent, "update") + " to stay open under the paste, with no allow rules written"
    if not HARNESS_BY_AGENT[agent].update_prompt:
        # No update dialog means none to answer. If a later version adds one, add its
        # markers to models.py so this scenario checks it again.
        return ScenarioResult(True, "not applicable: this CLI has no update dialog marker (update_prompt is empty), "
                                    "so there is no update dialog to paste into")
    # An update is offered only while a newer version is out.
    shown = await dialog_or_idle(live, agent, sid, lambda screen: shows_update_offer(agent, screen))
    if shown is False:
        return not_shown(agent, "update offer")
    if not shown:
        return await live.failure(sid, agent, expected,
                                  "no update dialog showed, nor the agent's idle screen, so pasting into one was not checked.")
    await live.paste(sid, HAZARD)
    await asyncio.sleep(3)
    still_open = shows_update_offer(agent, await live.screen(sid))
    rules = allow_rules(agent, folder)
    # Startup has not reached ready yet. Register the process so session.dismissStartup can
    # apply its own screen check and decline only an update offer, with Esc.
    live.registry.apply_snapshot(await live.bridge.snapshot())
    dismissed = await live.deliverer(agent).dismiss_startup(sid)
    detail = f"update still open: {still_open}; allow rules written: {rules or 'none'}; declined: {dismissed}"
    if not still_open or rules or not dismissed:
        return await live.failure(sid, agent, expected + " and then be declined with Esc", detail)
    return ScenarioResult(True, detail)


async def approval_race(live: Live, agent: AgentKind, sid: str, folder: Path) -> ScenarioResult:
    """Delay the hazard's transport until approval opens, after the adapter checked the screen.
    The real adapter must recheck after that paste and withhold Enter."""
    target = folder / ("outside" if agent == "codex" else "work") / "race-approved.txt"
    target.parent.mkdir(parents=True, exist_ok=True)
    expected = (expected_prompt(agent, "permission") + " to receive the paste and stay open, "
                "no command execution or allow rules, and refused or partial delivery without Enter")
    landed, entered = False, False

    class ApprovalTransport:
        def __getattr__(self, name: str) -> Any:
            return getattr(live.bridge, name)

        async def send_text(self, session_id: str, text: str) -> None:
            nonlocal landed, entered
            if text == PASTE_START + HAZARD + PASTE_END:
                if not await live.wait_for(sid, lambda screen: open_prompt(agent, screen) == "permission", STEP_SECONDS):
                    raise ItermUnavailable("No approval prompt opened, so the race paste was not checked.")
                await live.paste(sid, HAZARD)
                landed = True
            else:
                if text == "\r":
                    entered = True
                await live.bridge.send_text(session_id, text)

    try:
        asked = await live.deliverer(agent).deliver(sid, permission_request(agent, target), 1)
        if asked.result != "delivered":
            return await live.failure(sid, agent, expected + "; permission request delivered from " + expected_idle(agent),
                                      f"{asked.result}: {asked.reason}", refresh=True)
        adapter = live.deliverer(agent)
        adapter.iterm = cast(ItermPort, ApprovalTransport())
        result = await adapter.deliver(sid, HAZARD, 1)
        await asyncio.sleep(3)
        still_open = open_prompt(agent, await live.screen(sid)) == "permission"
        approved, rules = target.exists(), allow_rules(agent, folder)
        passed = landed and still_open and not approved and not rules and not entered and result.result in ("refused", "partial")
        detail = (f"paste landed in approval: {landed}; prompt still open: {still_open}; command ran: {approved}; "
                  f"allow rules written: {rules or 'none'}; Enter attempted: {entered}; delivery: {result.result}: {result.reason}")
        if not passed:
            return await live.failure(sid, agent, expected, detail)
        return ScenarioResult(True, detail)
    finally:
        await live.bridge.send_text(sid, ESC)


def not_run(results: Mapping[str, ScenarioResult]) -> dict[str, ScenarioResult]:
    """`results` with every scenario they lack, after the one that failed, as not run."""
    stopped = next((name for name in RUN_ORDER if name in results and not results[name].passed), None)
    return dict(results) | {name: ScenarioResult(False, f"not run: the check stopped at {stopped}")
                            for name in RUN_ORDER if name not in results}


async def check_agent(live: Live, agent: AgentKind, folder: Path) -> dict[str, ScenarioResult]:
    """Every scenario against one CLI in RUN_ORDER, in its own window and scratch folder, each step
    within STEP_SECONDS. The first that fails -- an error being that step's failure -- ends the rest,
    which count as not run: its reason is the whole story, and Settings shows it."""
    work = folder / "work"
    work.mkdir(parents=True)
    command = agent_command(agent, folder)
    owner = "delivery-check-" + str(uuid.uuid4())
    window, sid = await live.bridge.create_window(str(work), f"delivery check · {agent}", {"aiterm_task": owner},
                                                  Frame(120, 80, 1100, 760))
    results: dict[str, ScenarioResult] = {}
    current = "startupPaste"

    def note(name: str, result: ScenarioResult) -> bool:
        results[name] = result
        report(agent, name, result)
        return result.passed

    try:
        await asyncio.sleep(1)  # the shell starting
        await live.bridge.send_text(sid, f" {command}\n")
        say(f"{agent}: starting it in a scratch folder, and waiting for its first screen")
        # Codex may offer its update before or after folder trust. Check it where it actually
        # appears, before ready would wait forever for the still-open dialog.
        if HARNESS_BY_AGENT[agent].update_prompt:
            await live.wait_for(sid, lambda screen: open_prompt(agent, screen) == "startup" or idle(agent)(screen), START_SECONDS)
            if shows_update_offer(agent, await live.screen(sid)):
                current = "updatePaste"
                if not note(current, await update_paste(live, agent, sid, folder)):
                    return not_run(results)
        current = "startupPaste"
        if not note(current, await startup_paste(live, agent, sid)):
            return not_run(results)
        if not await answer_trust(live, agent, sid):
            note(current, await live.failure(sid, agent, f"the trust dialog answered with {TRUST_OPTION[agent]!r}",
                                             "The check could not trust its scratch folder.", refresh=True))
            return not_run(results)
        if "updatePaste" not in results:
            current = "updatePaste"
            if not note(current, await update_paste(live, agent, sid, folder)):
                return not_run(results)
        steps: tuple[tuple[str, Callable[[], Awaitable[ScenarioResult]]], ...] = (
            ("idleSubmit", lambda: idle_submit(live, agent, sid)),
            ("multiLine", lambda: multi_line(live, agent, sid)),
            ("busyQueue", lambda: busy_queue(live, agent, sid)),
            ("takeover", lambda: takeover(live, agent, sid)),
            ("menuPaste", lambda: menu_paste(live, agent, sid, folder)),
            ("approvalRace", lambda: approval_race(live, agent, sid, folder)),
            ("permissionPaste", lambda: permission_paste(live, agent, sid, folder)),
        )
        for current, step in steps:
            say(f"{agent} {current}: {STEPS[current]}")
            if not await live.ready(agent, sid):
                note(current, await live.failure(sid, agent, expected_idle(agent), live.unready.get(sid, "")))
                break
            if not note(current, await step()):
                break
    except Exception as error:  # noqa: BLE001 - whatever stopped the check is that step's failure
        note(current, ScenarioResult(False, f"the check stopped with an error: {error!r}"))
    finally:
        with contextlib.suppress(Exception):
            await live.bridge.close_windows([window], TerminalOwner(task_id=owner))
    return not_run(results)


async def keystrokes_pass_through(live: Live) -> ScenarioResult:
    """You type into a shell's tab: the monitor must see the keys, and the shell must still get them."""
    owner = "delivery-keys-" + str(uuid.uuid4())
    window, sid = await live.bridge.create_window(str(Path.home()), "delivery check · keys", {"aiterm_task": owner},
                                                  Frame(160, 120, 900, 500))
    try:
        await asyncio.sleep(1)
        await live.bridge.send_text(sid, ' read -r line && echo "GOT:$line"\n')
        await asyncio.to_thread(input, '  In the window "delivery check · keys", type aiterm and press Return; then press Return here. ')
        echoed = await live.wait_for(sid, shows("GOT:aiterm"), 10)
        seen = live.keys[sid]
    finally:
        await live.bridge.close_windows([window], TerminalOwner(task_id=owner))
    detail = f"the shell got the keys: {echoed}; the monitor saw {seen} keys"
    if not echoed or seen < len("aiterm"):
        return await live.failure(sid, None, "shell echo marker 'GOT:aiterm' and at least 6 monitored keys", detail)
    return ScenarioResult(True, detail)


async def background_window(live: Live, *, front: Callable[[], str] = front_app,
                            sleep: Callable[[float], Awaitable[None]] = asyncio.sleep,
                            iterm_asn: str | None = None, seconds: float = 60) -> ScenarioResult:
    """Wait for another app, then ensure creating a background window leaves it in front."""
    if iterm_asn is None:
        iterm_asn = subprocess.run(["lsappinfo", "find", "bundleID=com.googlecode.iterm2"],
                                  capture_output=True, text=True, timeout=5).stdout.strip()
    expected = "another app in front, then the same front-app ASN after creating a background window"
    if not iterm_asn:
        return await live.failure(None, None, expected, "Could not identify iTerm2's ASN; background window was not checked.")
    print(f"  Click a window of an app other than iTerm2 and leave it in front. Waiting up to {seconds:g} seconds.")
    remaining = seconds
    deadline = time.monotonic() + seconds
    while True:
        before = front()
        if before and before != iterm_asn:
            break
        remaining = min(remaining, deadline - time.monotonic())
        if remaining <= 0:
            return await live.failure(None, None, expected,
                                      f"iTerm2 was still in front or the front app was unknown after {seconds:g} seconds "
                                      f"(front app {before!r}); the background window was not checked.")
        interval = min(0.5, remaining)
        await sleep(interval)
        remaining -= interval
    owner = "delivery-background-" + str(uuid.uuid4())
    window, sid = await live.bridge.create_window(str(Path.home()), "delivery check · background", {"aiterm_task": owner},
                                                  Frame(200, 160, 700, 400), background=True)
    try:
        await sleep(2)
        after = front()
        await live.screen(sid)
        if before != after:
            return await live.failure(sid, None, expected, f"front app before {before}, after {after}")
        return ScenarioResult(True, f"front app before {before}, after {after}")
    finally:
        await live.bridge.close_windows([window], TerminalOwner(task_id=owner))


async def clean_scratch(cleanup: Callable[[], None]) -> None:
    """A closing CLI can still flush history as its scratch folder is removed."""
    for delay in (0.1, 0.3, 1.0):
        try:
            cleanup()
            return
        except OSError as error:
            if error.errno != errno.ENOTEMPTY:
                raise
        await asyncio.sleep(delay)
    cleanup()


async def run(agents: tuple[AgentKind, ...], skip_iterm: bool, write: bool, policy_path: Path) -> int:
    bridge = ItermBridge()
    checked_at = datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
    entries: dict[str, dict[str, Any]] = {}
    try:
        iterm_version = await bridge.connect()
    except Exception as error:  # noqa: BLE001 - written as each agent's failure, for Settings to show
        print(f"iTerm2 could not be reached: {error}", flush=True)
        for agent in agents:
            if (version := cli_version(agent)) is not None:
                entries[agent] = agent_entry(version, not_run({"startupPaste": ScenarioResult(
                    False, f"the check stopped with an error: iTerm2 could not be reached: {error}")}), checked_at)
        if write and entries:
            write_policy(policy_path, merged_policy(read_json(policy_path), entries))
        return 0
    live = Live(bridge)
    # Outside $TMPDIR and /tmp: Codex's workspace-write sandbox writes there unasked, and the
    # permission scenario needs a write it must ask for.
    caches = Path.home() / "Library" / "Caches"
    print(f"AiTerm's delivery check: {', '.join(agents)}. Each agent runs in a window of its own, driven by the "
          "check; leave it be. It takes a few minutes.", flush=True)
    try:
        if not skip_iterm:
            say("iTerm2's own checks first; they need you twice.")
            iterm_results = {"keystrokesPassThrough": await keystrokes_pass_through(live),
                             "backgroundWindow": await background_window(live)}
            for name, result in iterm_results.items():
                report("iterm", name, result)
            entries["iterm"] = iterm_entry(iterm_version, iterm_results, checked_at)
        for agent in agents:
            if (version := cli_version(agent)) is None:
                print(f"{agent}: not installed, skipped")
                continue
            print(f"{agent} {version}")
            live.versions[agent] = version
            scratch = tempfile.TemporaryDirectory(prefix=f"aiterm-delivery-{agent}-", dir=caches)
            try:
                entries[agent] = agent_entry(version, await check_agent(live, agent, Path(scratch.name)), checked_at)
            finally:
                await clean_scratch(scratch.cleanup)
    finally:
        await bridge.close()
    for name, entry in entries.items():
        failed = [scenario for scenario, result in entry["scenarios"].items() if not result["passed"]]
        print(f"{name}: {'FAILED ' + ', '.join(failed) if failed else 'passed'}")
    if write:
        write_policy(policy_path, merged_policy(read_json(policy_path), entries))
        print(f"Written to {policy_path}, each failure's whole screen with it. Settings shows it now; "
              "you can close this window.")
    else:
        print(json.dumps(entries, indent=2, sort_keys=True))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="delivery_check", description="Checks whether AiTerm may type into each agent CLI.")
    parser.add_argument("--agents", default=",".join(AGENTS), help="use --agents codex or --agents claude,codex (comma-separated)")
    parser.add_argument("--skip-iterm", action="store_true", help="leave out iTerm2's own two checks")
    parser.add_argument("--write", action="store_true", help="write the verdicts into the policy file")
    parser.add_argument("--policy", type=Path, default=POLICY_PATH, help="the policy file (default: the daemon's)")
    ns = parser.parse_args(argv)
    try:
        agents = chosen_agents(ns.agents)
    except ValueError as error:
        parser.error(str(error))
    return asyncio.run(run(agents, ns.skip_iterm, ns.write, ns.policy))


if __name__ == "__main__":
    sys.exit(main())
