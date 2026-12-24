# daemon/tools/compat_capture.py
"""The compatibility capture (docs/testing.md, "Agent compatibility"): what each agent CLI sends
AiTerm and writes for it, recorded live from the real, logged-in CLI, so the contract suites can say
whether AiTerm still reads it. Run by `scripts/compat-check.sh` after a CLI update; by hand from
daemon/, with iTerm2 open:

    .venv/bin/python -m tools.compat_capture capture                     # every CLI installed
    .venv/bin/python -m tools.compat_capture capture --agents claude,pi

`scripts/compat-check.sh` runs it, then the delivery check, whose verdict it reads back (`gate`), then
the contract suites, then tools/compat_matrix.py, which judges each capability from all of them and
records each CLI whose row has no failure. With `--state`, each capture's outcome and its scripted
turns' are recorded there (`captures`), for the matrix.

Never run by the test suite: it opens windows and starts agents that spend tokens, on each CLI's
cheapest model. Each CLI runs in a scratch config holding a copy of what keeps it logged in, with
AiTerm's driver installed from `compat/drivers/` (kept equal to what the app installs by
CompatContractTests) and pointed at a listener of this process's own: nothing reaches the running
AiTerm, and nothing lands in ~/.claude, ~/.codex, ~/.pi (but a sign-in PI renews: renew_pi_login)
or AiTerm's support folder. Claude's status line runs the bundled shim unchanged, with HOME set to a
scratch home for that command alone, whose private helper socket names this listener.

What a CLI sent and wrote is saved into daemon/tests/fixtures/compat/<agent>/, replacing the last
capture, once every account detail, the home folder, the user's name and the scratch folder are
replaced with placeholders, and the records of Claude's transcripts that describe the account (its
organisation, skills, connectors, system prompt) left out. A capture that still holds a private value,
or any of the person's own terms in ~/.config/aiterm/compat-private.txt, is not written."""
from __future__ import annotations

import argparse
import ast
import asyncio
import base64
import binascii
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
import pty
import re
import select
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
import uuid
from collections.abc import Awaitable, Callable, Iterable, Iterator, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from aitermd import protocol
from aitermd.delivery import ESC, open_prompt, shows_update_offer
from aitermd.hooks_server import HookServer
from aitermd.iterm_bridge import ItermBridge
from aitermd.iterm_port import TerminalOwner
from aitermd.operator_mcp import OperatorRoute
from aitermd.operator_session import OperatorSessionTokens
from aitermd.agents.claude import INTERRUPTED
from aitermd.agents.harnesses import MESSAGING_CHECKED, classify_agent
from aitermd.models import ITERM_SESSION_FIELD, AgentKind, Frame

from tools.delivery_check import (CODEX_ASKING, Live, agy_allowed, agy_settings, answer_trust, idle, identity, parse_version, read_json,
                                  scratch_claude_config, scratch_codex_home, screen_settings)
from tools.compat_preflight import command as checked_command
from tools.skill_capture import capture_skills

REPO = Path(__file__).resolve().parents[2]
COMPAT = REPO / "compat"
CAPTURES = REPO / "daemon" / "tests" / "fixtures" / "compat"
SHIM = REPO / "hooks" / "claude-statusline-shim.sh"
PI_EXTENSION = REPO / "hooks" / "pi-aiterm-status.ts"
# What stands for a value in compat/drivers/ (CompatContractTests).
SOCKET_WORD, SHIM_WORD, SESSION_BUNDLE_WORD = "__AITERM_HOOK_SOCKET__", "__AITERM_SHIM__", "__AITERM_SESSION_BUNDLE__"
OPERATOR_TOKEN_WORD = "/__AITERM_OPERATOR_TOKEN__"
AGENTS: tuple[AgentKind, ...] = ("claude", "codex", "agy", "pi")
# Each CLI's cheapest model, at low effort: the capture reads what the CLI sends, which no model changes.
MODELS: dict[AgentKind, tuple[str, str]] = {
    "claude": ("haiku", "low"),
    "codex": ("gpt-6-luna", "low"),
    # Its CLI id names the effort; the app's launch joins the two (`gemini-4-hydrogen-low`).
    "agy": ("gemini-4-hydrogen", "low"),
    "pi": ("openai-codex/gpt-6-luna", "low"),
}
# How long one turn may take, and a CLI to start.
TURN_SECONDS = 90.0
START_SECONDS = 45.0
# How long PI's sign-in must still last before the capture copies it (renew_pi_login): longer than a capture takes.
PI_LOGIN_LEFT = "30m"
# Codex's review of hooks it has not run before (case-folded), the option that trusts them, and the
# footer of its list of hooks, where `t` trusts them all.
HOOK_REVIEW, HOOK_TRUST, HOOK_LIST = "hooks need review", "Trust all and continue", "t trust all"
# The footer of one event's hooks, opened from that list: closed with Esc.
HOOK_DETAIL = "space/enter toggle · esc back"
# The event a driver posts when a prompt is submitted.
PROMPTED = frozenset({"UserPromptSubmit", "agent_start", "PreInvocation"})
# The event a CLI's driver posts as it starts, and how long an idle screen must hold without one.
SESSION_START = frozenset({"SessionStart", "session_start"})
IDLE_HOLD = 5.0
# What agy 1.5.18 draws over its input box on start to announce a model, until Esc dismisses it.
AGY_BANNER = "esc to dismiss"
# How long a Codex background terminal (`sleep 15`) may take to be recorded as ended.
CODEX_TERMINAL_SECONDS = 45.0
# How long agy's background turns may take: a command or subagent that sleeps, and the turn its end starts.
AGY_BACKGROUND_SECONDS = 240.0
# The event that ends a turn, as each CLI's driver posts it.
TURN_END: dict[AgentKind, frozenset[str]] = {
    "claude": frozenset({"Stop", "StopFailure"}),
    "codex": frozenset({"Stop"}),
    "agy": frozenset({"Stop"}),
    "pi": frozenset({"agent_settled"}),
}
# Flags AiTerm passes that a CLI's --help leaves out, each proved instead by a headless run whose
# answer shows the flag took effect: the marker it makes the model say.
HIDDEN_FLAG_PROBES: dict[AgentKind, dict[str, str]] = {"claude": {"--append-system-prompt-file": "ZULU"}}


# -- the parts tests/test_compat_capture.py pins ---------------------------------------------------
def fill(words: Iterable[str], values: Mapping[str, str]) -> list[str]:
    """A launch template's words with each `{name}` in `values` filled in; a word naming nothing else
    is kept, so a template never loses a word."""
    def one(word: str) -> str:
        for name, value in values.items():
            word = word.replace("{" + name + "}", value)
        return word
    return [one(word) for word in words]


# What a program's name looks like: a process can set its own name to anything, a credential included, and none of
# that may reach a capture.
PROGRAM_NAME = re.compile(r"-?[A-Za-z][A-Za-z0-9._+-]{0,31}")


def process_words(command_line: str | None) -> list[str]:
    """A tab's foreground command as iTerm2 reports it, cut to what `models.classify_agent` reads: the name of
    `argv[0]` and, for a Node process, of the script it runs (`argv[1]`). No path and no argument, so nothing of the
    home folder or the person's reaches a capture, and only a name shaped like a program's (PROGRAM_NAME)."""
    try:
        argv = shlex.split(command_line or "")
    except ValueError:
        argv = (command_line or "").split()
    names = [os.path.basename(word) for word in argv[:2]]
    if not names or not PROGRAM_NAME.fullmatch(names[0]):
        return []
    script = names[1:] if names[0].casefold() in ("node", "nodejs") else []
    return names[:1] + [name for name in script if PROGRAM_NAME.fullmatch(name)]


# The setting that makes Antigravity ask before running any command (delivery_check.agent_command), and the flag the
# task launch skips every approval with.
AGY_ASK, AGY_SKIP = {"ask": ["command(*)"]}, "--dangerously-skip-permissions"


def agy_asking_launch(launch: list[str], settings: Mapping[str, Any]) -> list[str]:
    """The task launch made to ask before each command: without the flag that skips approvals, its run-only settings
    (the status line and the trusted workspace, or no status line posts) plus the rule that asks."""
    return [word for word in launch if word != AGY_SKIP] + ["--settings", json.dumps({**settings, "permissions": AGY_ASK},
                                                                                      sort_keys=True)]


def rules_added(before: Iterable[str], after: Iterable[str]) -> list[str]:
    """The rules a CLI allows for good now that it did not before."""
    known = set(before)
    return [rule for rule in after if rule not in known]


def agy_worker_transcript(full: Path, conversation: str) -> tuple[Path, str]:
    """Where Antigravity's plain transcript (the one AiTerm reads a worker's reply from, WorkerTranscript) sits beside
    the full one its hooks name, and the capture's name for it: the path under `~/.gemini/antigravity-cli` the app reads."""
    return full.with_name("transcript.jsonl"), f"brain/{conversation}/.system_generated/logs/transcript.jsonl"


# The word in a command PI's scratch gate asks about, and the gate: an extension of the capture's own, not AiTerm's
# driver, modelled on PI's bundled permission-gate.ts. It opens a confirm dialog (PI's `ui_prompt_start`, then
# `ui_prompt_end`) before a bash command naming the word, and only with a screen to show it on. Loaded with no screen
# and HEADLESS_MARK set, it writes that file: the headless run's proof that PI loaded its extensions.
GATE_WORD = "GOLF"
HEADLESS_MARK = "AITERM_COMPAT_HEADLESS_MARK"
PI_GATE = """import { writeFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
\tpi.on("session_start", (_event, ctx) => {
\t\tconst mark = process.env.__HEADLESS_MARK__;
\t\tif (ctx.hasUI || !mark) return undefined;
\t\twriteFileSync(mark, "loaded\\n");
\t\treturn undefined;
\t});
\tpi.on("tool_call", async (event, ctx) => {
\t\tif (event.toolName !== "bash" || !ctx.hasUI) return undefined;
\t\tconst command = String(event.input.command ?? "");
\t\tif (!command.includes("__GATE_WORD__")) return undefined;
\t\tconst allowed = await ctx.ui.confirm("Compatibility capture", `Run ${command}?`);
\t\treturn allowed ? undefined : { block: true, reason: "Declined in the compatibility capture" };
\t});
}
""".replace("__GATE_WORD__", GATE_WORD).replace("__HEADLESS_MARK__", HEADLESS_MARK)


def pi_headless_launch(launch: list[str]) -> list[str]:
    """A headless launch with the extensions PI discovers, as a headless child of an interactive PI loads them: the
    Oracle's own launch turns them off."""
    return [word for word in launch if word != "--no-extensions"]


def version_line(version: str | None) -> str | None:
    """The major and minor a verification covers, the app's rule (`DeliveryCheck.covers`)."""
    found = re.fullmatch(r"(\d+)\.(\d+)\.\d+", version or "")
    return f"{int(found[1])}.{int(found[2])}" if found else None


def merged_verified(existing: Any, versions: Mapping[str, str], day: str) -> dict[str, Any]:
    """compat/verified.json with each CLI just verified in place of its old entry, every other kept."""
    entries = dict(existing) if isinstance(existing, dict) else {}
    for agent, version in versions.items():
        if (line := version_line(version)) is not None:
            entries[agent] = {"verified": line, "version": version, "checkedAt": day}
    return dict(sorted(entries.items()))


# The CLIs the delivery check covers (delivery_check.AGENTS): Messaging is part of their verdict.
MESSAGED: tuple[AgentKind, ...] = MESSAGING_CHECKED


def delivery_problem(agent: str, entry: Any, version: str, since: str) -> str | None:
    """Why one messaged CLI's verdict does not count as passed, or None when it does."""
    if not isinstance(entry, dict):
        return f"{agent}: the delivery check wrote no verdict"
    if not isinstance(entry.get("checkedAt"), str) or entry["checkedAt"] < since:
        return f"{agent}: the delivery check wrote no verdict during this run"
    if entry.get("version") != version:
        return f"{agent}: the delivery check ran {entry.get('version')}, not the {version} captured"
    if entry.get("pasteSafe") is not True or entry.get("submitSafe") is not True:
        return f"{agent}: messaging failed" + (f" at {entry['failedAt']}" if entry.get("failedAt") else "")
    return None


def delivery_problems(policy: Any, versions: Mapping[str, str], since: str, kept: frozenset[str] = frozenset()) -> list[str]:
    """Why the delivery check run alongside this capture does not count as passed for each messaged
    CLI captured: its exit code says nothing (it returns 0 when a scenario fails, or iTerm2 is out of
    reach), so its file is read. An entry must be there, written during this run (`checkedAt` no
    earlier than `since`, both UTC in the check's own format), for the version captured, with
    pasteSafe and submitSafe; a CLI in `kept` passed it in an earlier run (`kept`) and needs none.
    Empty when it passed."""
    entries = policy if isinstance(policy, dict) else {}
    found = (delivery_problem(agent, entries.get(agent), versions[agent], since)
             for agent in MESSAGED if agent in versions and agent not in kept)
    return [problem for problem in found if problem is not None]


# -- what an earlier run passed ------------------------------------------------------------------------
# scripts/compat-check.sh keeps each CLI's capture and delivery check that passed, and does neither
# again while the CLI's version and what AiTerm installs or drives it with are the same: a failed CLI
# is checked again alone. The worktree's own, in its ignored build folder.
STATE = REPO / "build" / "compat-check" / "state.json"


def module_files(entry: Path, root: Path) -> set[Path]:
    """`entry` and every module under `root` it imports, directly or through another, with each package's
    `__init__.py` on the way: the code a step runs, as its imports say, wherever in a file they are."""
    def located(name: str) -> list[Path]:
        parts, found = name.split("."), []
        for depth in range(1, len(parts) + 1):
            base = root.joinpath(*parts[:depth])
            found += [file for file in (base / "__init__.py", base.with_suffix(".py")) if file.is_file()]
        return found

    seen: set[Path] = set()
    queue = [entry]
    while queue:
        if (file := queue.pop()) in seen:
            continue
        seen.add(file)
        package = ".".join(file.relative_to(root).with_suffix("").parts[:-1]) if file.name != "__init__.py" \
            else ".".join(file.relative_to(root).parent.parts)
        for node in ast.walk(ast.parse(file.read_text(encoding="utf-8"))):
            names: list[str] = []
            if isinstance(node, ast.Import):
                names = [alias.name for alias in node.names]
            elif isinstance(node, ast.ImportFrom):
                base = node.module or ""
                if node.level:
                    anchor = package.split(".")[:len(package.split(".")) - node.level + 1] if package else []
                    base = ".".join([*anchor, *([base] if base else [])])
                names = [base] + [f"{base}.{alias.name}" for alias in node.names if base]
            queue += [found for name in names if name for found in located(name) if found not in seen]
    return seen


DAEMON = REPO / "daemon"
# A capture's: what AiTerm gives the CLI, the tools that drive and write it, and the listener's transport. Not
# the daemon's readers, which the hook server imports: they do not shape what is recorded, and the contract
# suites run them over every capture, kept or not, so a reader fixed after a contract failure captures nothing again.
CAPTURE_INPUTS = tuple(REPO / path for path in (
    "compat/drivers", "compat/launch.json", "hooks", "daemon/tools/compat_capture.py", "daemon/tools/skill_capture.py",
    "daemon/tools/compat_preflight.py", "daemon/tools/delivery_check.py", "daemon/aitermd/hooks_server.py",
    "daemon/aitermd/hook_client.py", "daemon/aitermd/mcp.py"))
# A delivery check's: every module it runs, the daemon's delivery and screen reading among them.
DELIVERY_INPUTS = tuple(sorted(module_files(DAEMON / "tools" / "delivery_check.py", DAEMON)))


def inputs_digest(paths: Iterable[Path], root: Path) -> str:
    """One hash of every file in `paths` (files, or folders walked whole), by its path under `root` and its
    bytes; Python's caches left out."""
    files = sorted({file for path in paths for file in ([path] if path.is_file() else path.rglob("*") if path.is_dir() else [])
                    if file.is_file() and "__pycache__" not in file.parts})
    digest = hashlib.sha256()
    for file in files:
        digest.update(str(file.relative_to(root)).encode() + b"\0" + file.read_bytes() + b"\0")
    return digest.hexdigest()


def kept(state: Any, step: str, agent: str, version: str, inputs: str, fixture: str | None = None) -> bool:
    """Whether `step` passed for `agent` at `version` from these `inputs`, and, for a capture, is still the
    one in the fixtures (`fixture`, its digest)."""
    steps = state.get(step) if isinstance(state, dict) else None
    entry = steps.get(agent) if isinstance(steps, dict) else None
    return (isinstance(entry, dict) and entry.get("version") == version and entry.get("inputs") == inputs
            and (fixture is None or entry.get("fixture") == fixture))


def passed(state: Any, step: str, agent: str, version: str, inputs: str, day: str, fixture: str | None = None) -> dict[str, Any]:
    """`state` with `step` recorded as passed for `agent`."""
    updated = dict(state) if isinstance(state, dict) else {}
    steps = dict(found) if isinstance(found := updated.get(step), dict) else {}
    steps[agent] = {"version": version, "inputs": inputs, "at": day} | ({"fixture": fixture} if fixture is not None else {})
    updated[step] = steps
    return updated


def forgotten(state: Any, step: str, agent: str) -> dict[str, Any]:
    """`state` without `agent`'s pass of `step`: a step run again counts only once it passes again."""
    updated = dict(state) if isinstance(state, dict) else {}
    if isinstance(steps := updated.get(step), dict):
        updated[step] = {name: entry for name, entry in steps.items() if name != agent}
    return updated


def save_state(path: Path, state: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(state, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def fixture_digest(folder: Path) -> str:
    return inputs_digest([folder], folder)


def delivery_kept(state: Any, versions: Mapping[str, str], redo: Iterable[str]) -> frozenset[str]:
    """The messaged CLIs among `versions` whose delivery check passed before, at that version and from these inputs."""
    inputs, again = inputs_digest(DELIVERY_INPUTS, REPO), set(redo)
    return frozenset(agent for agent in MESSAGED if agent in versions and agent not in again
                     and kept(state, "delivery", agent, versions[agent], inputs))


@dataclass(frozen=True, slots=True)
class Secret:
    """A value no capture may hold, and what stands for it there. `kind` names it in a refusal,
    which never prints the value itself."""
    value: str
    placeholder: str
    kind: str


HOME_PATH = re.compile(r"(?:/|-)HOME(?:/|-|\b)")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
# Short values (a first name, a three-letter id) would replace innocent text; none of AiTerm's
# private values is that short, and an email is caught by its shape whatever its length.
MIN_SECRET = 4


def _jwt_claims(token: Any) -> dict[str, Any]:
    if not isinstance(token, str) or token.count(".") != 2:
        return {}
    body = token.split(".")[1]
    try:
        claims = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
    except (ValueError, TypeError):
        return {}
    return claims if isinstance(claims, dict) else {}


def account_values(claude_state: Any, codex_auth: Any, pi_auth: Any, agy_settings: Any = None) -> list[tuple[str, str]]:
    """Every account detail the CLIs' own files hold, as (kind, value): Claude's account in
    ~/.claude.json, Codex's login and its token's claims, PI's sign-ins, the Google Cloud project
    Antigravity signs in through. The tokens are among them, though no CLI writes one where the capture
    reads: a capture that held one must never be written."""
    found: list[tuple[str, str]] = []
    gcp = agy_settings.get("gcp") if isinstance(agy_settings, dict) else None
    if isinstance(gcp, dict) and isinstance(project := gcp.get("project"), str) and project:
        found.append(("agy gcp project", project))
    account = claude_state.get("oauthAccount") if isinstance(claude_state, dict) else None
    if isinstance(account, dict):
        for key in ("emailAddress", "displayName", "fullName", "organizationName", "accountUuid", "organizationUuid"):
            if isinstance(value := account.get(key), str):
                found.append((f"claude {key}", value))
    if isinstance(codex_auth, dict):
        found_tokens = codex_auth.get("tokens")
        tokens: dict[str, Any] = found_tokens if isinstance(found_tokens, dict) else {}
        for key in ("account_id", "access_token", "refresh_token", "id_token"):
            if isinstance(value := tokens.get(key), str):
                found.append((f"codex {key}", value))
        if isinstance(value := codex_auth.get("OPENAI_API_KEY"), str):
            found.append(("codex api key", value))
        claims = _jwt_claims(tokens.get("id_token"))
        for key in ("email", "name", "sub", "sid"):
            if isinstance(value := claims.get(key), str):
                found.append((f"codex {key}", value))
        # Its account claims' identifiers and the organisations' names; not the plan, dates or role,
        # ordinary words a transcript says too.
        auth = claims.get("https://api.openai.com/auth")
        if isinstance(auth, dict):
            for key in ("chatgpt_account_id", "chatgpt_user_id", "user_id"):
                if isinstance(value := auth.get(key), str):
                    found.append((f"codex {key}", value))
            for organization in auth.get("organizations") or []:
                for key in ("id", "title"):
                    # "Personal" is every ChatGPT account's own organisation, and an ordinary word.
                    if isinstance(organization, dict) and isinstance(value := organization.get(key), str) and value != "Personal":
                        found.append((f"codex organization {key}", value))
    if isinstance(pi_auth, dict):
        for provider, entry in pi_auth.items():
            if isinstance(entry, dict):
                for key in ("access", "refresh", "accountId", "key"):
                    if isinstance(value := entry.get(key), str):
                        found.append((f"pi {provider} {key}", value))
    return found


def secrets(home: Path, user: str, scratch: Path, accounts: Iterable[tuple[str, str]], outside: Path | None = None,
            checkout: Path | None = None, listener: Path | None = None) -> tuple[Secret, ...]:
    """What a capture is scrubbed of, longest first, so the scratch folder (under the home) goes before
    the home and a value never leaves a piece of itself behind. A value too short to tell from
    ordinary text is left out (MIN_SECRET), and the same value is listed once."""
    listed = [Secret(str(scratch.resolve()), "/SCRATCH", "scratch folder"), Secret(str(scratch), "/SCRATCH", "scratch folder"),
              Secret(str(home), "/HOME", "home folder"), Secret(user, "USER", "user name")]
    # The hooks AiTerm's drivers run, by the name compat/drivers/ gives them, wherever the checkout is.
    # Only that folder: any other file of a checkout in the home folder is still the person's.
    if checkout is not None:
        listed += [Secret(f"{path / 'hooks'}/", "/__AITERM_RESOURCE__/hooks/", "AiTerm's hooks folder")
                   for path in (checkout.resolve(), checkout)]
    # The listener's folder, a new one each run: its socket and the status line's HOME read the same
    # in every capture.
    if listener is not None:
        listed += [Secret(str(path), "/LISTENER_HOME", "listener folder") for path in (listener.resolve(), listener)]
    if outside is not None:
        listed += [Secret(str(outside.resolve()), "/OUTSIDE", "outside folder"), Secret(str(outside), "/OUTSIDE", "outside folder")]
    # The machine's temporary folder, which the scratch folder is in: not private, but this Mac's own,
    # so a capture taken elsewhere reads the same.
    temporary = Path(tempfile.gettempdir())
    listed += [Secret(str(temporary.resolve()), "/TMPDIR", "temporary folder"), Secret(str(temporary), "/TMPDIR", "temporary folder")]
    # Claude names a project's folder by its path with every other character a dash
    # (`-Users-me-Library-Caches-…`).
    listed += [Secret(re.sub(r"[^A-Za-z0-9]", "-", str(path)), placeholder, kind)
               for path, placeholder, kind in ((scratch.resolve(), "-SCRATCH", "scratch folder"), (scratch, "-SCRATCH", "scratch folder"),
                                               (home, "-HOME", "home folder"))]
    # An address reads as any email would (scrub), whichever of the accounts share it.
    for index, (kind, value) in enumerate(accounts):
        listed.append(Secret(value, "EMAIL" if EMAIL.fullmatch(value) else f"ACCOUNT{index}", kind))
    seen: set[str] = set()
    unique = []
    for secret in listed:
        if len(secret.value) >= MIN_SECRET and secret.value not in seen:
            seen.add(secret.value)
            unique.append(secret)
    return tuple(sorted(unique, key=lambda secret: len(secret.value), reverse=True))


def scrub(text: str, listed: Iterable[Secret]) -> str:
    for secret in listed:
        text = text.replace(secret.value, secret.placeholder)
    return EMAIL.sub("EMAIL", text)


def leaks(text: str, listed: Iterable[Secret]) -> list[str]:
    """What of `listed` the text still holds, by kind, in any case (scrubbing replaces the exact value,
    so a user name capitalised in a path survives it), and whether it holds anything shaped like an
    email: empty for a text that may be written."""
    folded = text.casefold()
    found = [secret.kind for secret in listed if secret.value.casefold() in folded]
    # Nothing the capture runs lives in the home folder, so a path there is a file of the person's
    # the CLI read on its own: their instructions (a CLAUDE.md up the tree), their settings.
    if HOME_PATH.search(text):
        found.append("a path in the home folder")
    if EMAIL.search(text):
        found.append("an email address")
    return found


class Leak(Exception):
    """A capture that still held a private value after scrubbing: nothing of it was written into the
    repository. `kept` is where it was put instead, scrubbed, for the maintainer to read."""

    def __init__(self, message: str, kept: Path | None = None):
        super().__init__(message)
        self.kept = kept


def write_capture(files: Mapping[str, str], into: Path, listed: tuple[Secret, ...]) -> None:
    """Writes `files` (relative path to text) as the capture in `into`, scrubbed, in place of the last
    one: built beside it and moved in whole, so a refused or failed capture leaves the last one as it
    was. Refuses (`Leak`) when a name or a text still holds a private value."""
    scrubbed = {scrub(name, listed): scrub(text, listed) for name, text in files.items()}
    found = sorted({f"{name}: {kind}" for name, text in scrubbed.items() for kind in leaks(name + "\n" + text, listed)})
    if found:
        kept = Path(tempfile.mkdtemp(prefix=f"aiterm-compat-refused-{into.name}-"))
        for name, text in scrubbed.items():
            (kept / name).parent.mkdir(parents=True, exist_ok=True)
            (kept / name).write_text(text, encoding="utf-8")
        raise Leak("the capture still holds private values, so nothing was written: " + "; ".join(found), kept)
    staging = into.with_name(f".{into.name}.new")
    shutil.rmtree(staging, ignore_errors=True)
    for name, text in scrubbed.items():
        path = staging / name
        if not path.resolve().is_relative_to(staging.resolve()):
            raise ValueError(f"a capture file outside its folder: {name}")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    shutil.rmtree(into, ignore_errors=True)
    staging.rename(into)


def driver_template(template: str, endpoint: str) -> str:
    values = {SOCKET_WORD: endpoint, "/__AITERM_RESOURCE__": str(REPO), "/__AITERM_PYTHON__": sys.executable}

    def fill_value(value: Any) -> Any:
        if isinstance(value, dict):
            return {key: fill_value(item) for key, item in value.items()}
        if isinstance(value, list):
            return [fill_value(item) for item in value]
        if not isinstance(value, str):
            return value
        shell = value.startswith("'")
        for word, replacement in values.items():
            if shell:
                replacement = replacement.replace("'", "'\\''")
            value = value.replace(word, replacement)
        return value

    if template.lstrip().startswith(("{", "[")):
        return json.dumps(fill_value(json.loads(template)), indent=2, sort_keys=True) + "\n"
    lines = []
    for line in template.splitlines():
        key, equals, value = line.partition("=")
        if equals and key.strip() in ("command", "args"):
            line = key + "= " + json.dumps(fill_value(json.loads(value.strip())), separators=(",", ":"))
        lines.append(line)
    return "\n".join(lines) + "\n"


def claude_settings(template: str, endpoint: str, scratch_home: Path, shim: Path, kept: Mapping[str, Any]) -> str:
    """The scratch settings.json: the app's merge (compat/drivers/claude-settings.json) at the
    listener's socket, beside what of the person's settings the scratch config kept (its theme), with
    the status line running the unchanged shim on the scratch HOME, whose private helper socket
    reaches the listener. Claude runs the status-line command through a shell."""
    settings = json.loads(driver_template(template, endpoint))
    settings["statusLine"]["command"] = f"env HOME={shlex.quote(str(scratch_home))} {shlex.quote(str(shim))}"
    return json.dumps({**kept, **settings}, indent=2, sort_keys=True) + "\n"


def codex_config(template: str, endpoint: str, real_config: str) -> str:
    """The scratch config.toml: the person's screen settings (delivery_check.screen_settings) and the
    app's hook block (compat/drivers/codex-hooks.toml) at the listener's private socket."""
    kept = screen_settings(real_config)
    return (kept + "\n" if kept else "") + driver_template(template, endpoint)


def claude_session_bundle(plugin_template: str, endpoint: str, scratch_home: Path, shim: Path,
                          bundle_dir: Path) -> tuple[list[str], dict[str, str]]:
    """Materializes Claude's per-session `--plugin-dir` + `--settings` bundle for a capture run."""
    plugin = bundle_dir / "claude-plugin"
    (plugin / ".claude-plugin").mkdir(parents=True, exist_ok=True)
    (plugin / "hooks").mkdir(parents=True, exist_ok=True)
    (plugin / ".claude-plugin" / "plugin.json").write_text('{"name":"aiterm-hooks"}\n', encoding="utf-8")
    (plugin / "hooks" / "hooks.json").write_text(driver_template(plugin_template, endpoint), encoding="utf-8")
    settings_path = bundle_dir / "claude-settings.json"
    statusline = {"type": "command", "command": f"env HOME={shlex.quote(str(scratch_home))} {shlex.quote(str(shim))}", "padding": 0}
    settings_path.write_text(json.dumps({"statusLine": statusline}, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return ["--plugin-dir", str(plugin), "--settings", str(settings_path)], {"AITERM_SESSION_BUNDLE": "1"}


def codex_session_flags(template: str, endpoint: str) -> list[str]:
    """Fills placeholders in `compat/drivers/codex-session-flags.json` into `-c` argv words."""
    raw_flags: list[str] = json.loads(template)
    shell_values = {
        SOCKET_WORD: endpoint.replace("'", "'\\''"),
        "/__AITERM_RESOURCE__": str(REPO).replace("'", "'\\''"),
        "/__AITERM_PYTHON__": sys.executable.replace("'", "'\\''"),
    }
    toml_values = {
        SOCKET_WORD: endpoint,
        "/__AITERM_RESOURCE__": str(REPO),
        "/__AITERM_PYTHON__": sys.executable,
    }

    def encode_toml_inner(value: str) -> str:
        return json.dumps(value)[1:-1]

    rendered: list[str] = []
    for flag in raw_flags:
        if flag.startswith("hooks.") and "type=\"command\"" in flag:
            for word, replacement in shell_values.items():
                flag = flag.replace(word, encode_toml_inner(replacement))
        else:
            for word, replacement in toml_values.items():
                flag = flag.replace(word, encode_toml_inner(replacement))
        rendered.append(flag)
    return rendered


def _shell_replace(command: str, replacements: Mapping[str, str]) -> str:
    """Replaces placeholders in a shell command with POSIX shell-quoted values."""
    for placeholder, value in replacements.items():
        quoted = shlex.quote(value)
        if f"'{placeholder}'" in command:
            command = command.replace(f"'{placeholder}'", quoted)
        else:
            command = command.replace(placeholder, quoted)
    return command


def claude_operator_config(gate_template: str, mcp_template: str, endpoint: str, token_file: Path,
                           out_dir: Path) -> tuple[Path, Path]:
    """Materializes Claude's Operator `gate.json` and `mcp.json` from `compat/drivers/` templates,
    shell-quoting paths in the `PreToolUse` gate command so spaces (like `Application Support`) survive `/bin/sh`."""
    out_dir.mkdir(parents=True, exist_ok=True)
    shell_replacements = {
        "/__AITERM_PYTHON__": sys.executable,
        "/__AITERM_RESOURCE__": str(REPO),
        SOCKET_WORD: endpoint,
        OPERATOR_TOKEN_WORD: str(token_file),
    }
    gate_obj = json.loads(gate_template)
    for matcher in gate_obj.get("hooks", {}).get("PreToolUse", []):
        for hook in matcher.get("hooks", []):
            if isinstance(hook.get("command"), str):
                hook["command"] = _shell_replace(hook["command"], shell_replacements)
    gate = json.dumps(gate_obj, indent=2, sort_keys=True) + "\n"
    token_json_inner = json.dumps(str(token_file))[1:-1]
    mcp = driver_template(mcp_template, endpoint).replace(OPERATOR_TOKEN_WORD, token_json_inner)
    gate_path = out_dir / "gate.json"
    mcp_path = out_dir / "mcp.json"
    gate_path.write_text(gate, encoding="utf-8")
    mcp_path.write_text(mcp, encoding="utf-8")
    return gate_path, mcp_path


def codex_operator_flags(template: str, endpoint: str, token_file: Path, run_folder: Path, brief: str) -> list[str]:
    """Fills placeholders in `compat/drivers/codex-operator-flags.json` into `-c` argv words,
    shell-quoting paths inside `hooks.*` command strings while keeping TOML/argv values unquoted."""
    raw_flags: list[str] = json.loads(template)

    def encode_toml_inner(value: str) -> str:
        return json.dumps(value)[1:-1]

    shell_values = {
        SOCKET_WORD: shlex.quote(endpoint),
        "/__AITERM_RESOURCE__": shlex.quote(str(REPO)),
        "/__AITERM_PYTHON__": shlex.quote(sys.executable),
        OPERATOR_TOKEN_WORD: shlex.quote(str(token_file)),
    }
    toml_values = {
        SOCKET_WORD: endpoint,
        "/__AITERM_RESOURCE__": str(REPO),
        "/__AITERM_PYTHON__": sys.executable,
        OPERATOR_TOKEN_WORD: str(token_file),
        "/{run}": str(run_folder),
        "{brief}": brief,
    }
    result: list[str] = []
    for flag in raw_flags:
        values = shell_values if (flag.startswith("hooks.") and 'type="command"' in flag) else toml_values
        for placeholder, value in values.items():
            flag = flag.replace(placeholder, encode_toml_inner(value))
        result.append(flag)
    return result


def codex_launch_wrapper(flags: list[str], wrapper_path: Path, executable: str = "codex") -> Path:
    """Writes a `0700` wrapper script that exports `AITERM_SESSION_BUNDLE=1` and `exec`s Codex with
    the session `-c` flags, staying well under macOS `MAX_CANON`."""
    wrapper_path.parent.mkdir(parents=True, exist_ok=True)
    wrapper_path.write_text(
        f"#!/bin/sh\nset -eu\nexport AITERM_SESSION_BUNDLE=1\nexec {shlex.quote(executable)} {shlex.join(flags)} \"$@\"\n",
        encoding="utf-8",
    )
    wrapper_path.chmod(0o700)
    return wrapper_path


def agy_session_bundle(hooks_template: str, endpoint: str, listener_home: Path, shim: Path, work: Path,
                       bundle_dir: Path, extra_settings: Mapping[str, Any] | None = None,
                       settings_name: str = "agy-settings.json") -> tuple[list[str], dict[str, str]]:
    """Materializes Antigravity's per-session `--add-dir` + single merged `--settings` bundle."""
    agy_dir = bundle_dir / "agy"
    (agy_dir / ".agents").mkdir(parents=True, exist_ok=True)
    (agy_dir / ".agents" / "hooks.json").write_text(driver_template(hooks_template, endpoint), encoding="utf-8")
    statusline = f"env HOME={shlex.quote(str(listener_home))} {shlex.quote(str(shim))}"
    settings: dict[str, Any] = {
        "statusLine": {"command": statusline, "type": "command"},
        "trustedWorkspaces": [str(work)],
        **(dict(extra_settings) if extra_settings else {}),
    }
    settings_path = bundle_dir / settings_name
    settings_path.write_text(json.dumps(settings, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return ["--add-dir", str(agy_dir), "--settings", str(settings_path)], {"AITERM_SESSION_BUNDLE": "1"}


def pi_session_bundle(extension_source: str, endpoint: str, bundle_dir: Path) -> tuple[list[str], dict[str, str]]:
    """Materializes Pi's per-session `-e` extension copy (`isSessionBundle = true`)."""
    pi_dir = bundle_dir / "pi"
    pi_dir.mkdir(parents=True, exist_ok=True)
    ext_path = pi_dir / "aiterm-status.ts"
    ext_path.write_text(
        extension_source.replace(SOCKET_WORD, json.dumps(endpoint)).replace(SESSION_BUNDLE_WORD, "true"),
        encoding="utf-8",
    )
    return ["-e", str(ext_path)], {"AITERM_SESSION_BUNDLE": "1"}


def pi_settings(real: Any) -> str:
    """The scratch agent dir's settings.json: the default provider and model alone, so none of the
    person's packages or extensions load beside AiTerm's."""
    kept = {key: real[key] for key in ("defaultProvider", "defaultModel") if isinstance(real, dict) and key in real}
    return json.dumps(kept, indent=2) + "\n"


# The records of a Claude transcript that describe the account's environment rather than the
# conversation: its organisation, the skills, agents and connectors it provisions, the system prompt
# and every API request. No reader of AiTerm's reads them, and a capture is public.
CLAUDE_ACCOUNT_RECORDS = frozenset({"api-request", "api-request-shape", "api-request-blob"})
CLAUDE_ACCOUNT_ATTACHMENTS = frozenset({"prompt_snapshot", "skill_listing", "agent_listing_delta", "deferred_tools_delta",
                                        "mcp_instructions_delta", "credential_org", "session_context", "environment",
                                        "remote_session_change"})


def without_account(transcript: str) -> str:
    """A Claude transcript with the records that describe the account left out (CLAUDE_ACCOUNT_*);
    every other line as it was, a line that is no JSON object included."""
    kept = []
    for line in transcript.splitlines(keepends=True):
        try:
            record = json.loads(line)
        except ValueError:
            kept.append(line)
            continue
        attachment = record.get("attachment") if isinstance(record, dict) else None
        if isinstance(record, dict) and (record.get("type") in CLAUDE_ACCOUNT_RECORDS or (
                isinstance(attachment, dict) and attachment.get("type") in CLAUDE_ACCOUNT_ATTACHMENTS)):
            continue
        kept.append(line)
    return "".join(kept)


def private_terms(path: Path) -> list[tuple[str, str]]:
    """Words of the person's own no capture may hold, one a line (`#` starts a comment): an
    employer's or client's name the account's skills or connectors might carry. The file is theirs,
    outside the repository; none when it is missing."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return []
    return [("a private term", line.strip()) for line in lines if line.strip() and not line.lstrip().startswith("#")]


# -- the live capture (by hand only) -----------------------------------------------------------------
def say(line: str) -> None:
    print(f"  {line}", flush=True)


def now_day() -> str:
    return datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%d")


def run(argv: list[str], env: Mapping[str, str] | None = None, cwd: Path | None = None,
        seconds: float = 180) -> subprocess.CompletedProcess[str]:
    """A CLI run to its end, its stdin closed: `codex exec` otherwise waits on it for ever."""
    return subprocess.run(checked_command(argv), capture_output=True, text=True, timeout=seconds, stdin=subprocess.DEVNULL,
                          env={**os.environ, **(env or {})}, cwd=cwd)


def cli_version(agent: AgentKind, env: Mapping[str, str] | None = None) -> str | None:
    try:
        result = run([agent, "--version"], env=env, seconds=60)
        return parse_version(result.stdout) if result.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        return None


def help_text(agent: AgentKind, env: Mapping[str, str]) -> str:
    """Every --help text AiTerm's flags may be listed in: Codex's subcommands have their own. Antigravity
    prints its help on stderr, so a help with nothing on stdout is read from there."""
    commands = {"claude": [["claude", "--help"]], "pi": [["pi", "--help"]], "agy": [["agy", "--help"]],
                "codex": [["codex", "--help"], ["codex", "exec", "--help"], ["codex", "resume", "--help"]]}[agent]

    def text(command: list[str]) -> str:
        result = run(command, env=env, seconds=60)
        return result.stdout or result.stderr
    return "\n".join(f"$ {' '.join(command)}\n{text(command)}" for command in commands)


def launches() -> dict[str, dict[str, list[str]]]:
    templates: dict[str, dict[str, list[str]]] = json.loads((COMPAT / "launch.json").read_text(encoding="utf-8"))
    return templates


@dataclass
class Listener:
    """The capture's stand-in for the daemon: the daemon's own HookServer, every post kept in order."""
    posts: list[dict[str, Any]] = field(default_factory=list)
    operator_calls: list[dict[str, Any]] = field(default_factory=list)
    server: HookServer | None = None
    operator_route: OperatorRoute | None = None
    temporary: tempfile.TemporaryDirectory[str] | None = None
    home: Path = field(default_factory=Path)

    async def start(self) -> str:
        async def record(route: str, payload: dict[str, Any]) -> None:
            self.posts.append({"route": route, "body": payload})
        self.temporary = tempfile.TemporaryDirectory(dir="/tmp", prefix="hc")
        self.home = Path(self.temporary.name).resolve()
        path = self.home / "Library/Application Support/AiTerm/helper/hooks.sock"
        self.server = HookServer(on_post=record, socket_path=path)
        tokens = OperatorSessionTokens(root=self.home / "operators" / "operator")

        async def handle_operator(event: str, payload: dict[str, Any]) -> None:
            # Listing the tools announces a connection. Only requests take a reply.
            if event != protocol.OPERATOR_REQUEST:
                return
            tool = payload["tool"]
            self.operator_calls.append({
                "tool": tool,
                "arguments": payload.get("arguments") or {},
                "generation": payload.get("generation"),
            })
            assert self.operator_route is not None
            if tool == "gate_command":
                reply: dict[str, Any] = {"decision": "deny", "reason": "Blocked by compatibility capture gate."}
            else:
                reply = {"ok": True, "tasks": [], "signals": [], "questions": [], "userDecisions": []}
            await self.operator_route.reply({"requestId": payload["requestId"], "result": reply})

        self.operator_route = OperatorRoute(broadcast=handle_operator, client_count=lambda: 1, session_tokens=tokens)
        self.server.operator_route = self.operator_route
        await self.server.start()
        return str(path)

    def register_operator(self, operator_id: str, token: str, generation: int = 1) -> None:
        if self.operator_route is None:
            raise RuntimeError("Listener.start() must be called before register_operator()")
        self.operator_route.session_tokens.register(operator_id, generation, token)

    async def stop(self) -> None:
        if self.server:
            await self.server.stop()
        if self.temporary:
            self.temporary.cleanup()

    @staticmethod
    def event(body: dict[str, Any]) -> Any:
        """A post's event name: `hook_event_name`, or Antigravity's camelCase `hookEventName`."""
        return body.get("hook_event_name", body.get("hookEventName"))

    def count(self, events: frozenset[str]) -> int:
        return sum(1 for post in self.posts if self.event(post["body"]) in events)

    def names(self) -> set[str]:
        return {name for post in self.posts if isinstance(name := self.event(post["body"]), str)}

    def jsonl(self) -> str:
        return "".join(json.dumps(post, sort_keys=True) + "\n" for post in self.posts)

    def operator_jsonl(self) -> str:
        return "".join(json.dumps(call, sort_keys=True) + "\n" for call in self.operator_calls)


@dataclass
class Session:
    """One CLI running in an iTerm2 window the capture drives."""
    live: Live
    listener: Listener
    agent: AgentKind
    sid: str
    window: str
    owner: str
    # Each distinct screen title the tab showed, and each distinct session file Claude wrote.
    titles: list[str] = field(default_factory=list)
    session_files: dict[str, str] = field(default_factory=dict)
    claude_sessions: Path | None = None
    # Whether the tab's foreground process is the agent: until it is, a prompt glyph on the screen is
    # the shell's (a ❯ prompt reads as Claude's input box).
    running: bool = False
    # Each distinct foreground command the tab ran once its CLI had posted from it, as classify_agent reads it
    # (process_words): what runs there then is the CLI, by the CLI's own word, not by classify_agent's. What the
    # shell ran before it (a profile's own commands) is never kept.
    processes: list[list[str]] = field(default_factory=list)
    posted: bool = False

    async def look(self) -> str:
        """The screen, the tab's title and Claude's session file, as they are now."""
        screen = await self.live.screen(self.sid)
        info = await self.live.bridge.session_info(self.sid)
        if info is not None:
            self.running = classify_agent(info.command_line) == self.agent
            self.posted = self.posted or any(str(post["body"].get(ITERM_SESSION_FIELD, "")).endswith(self.sid)
                                             for post in self.listener.posts)
            if self.posted and (words := process_words(info.command_line)) and words not in self.processes:
                self.processes.append(words)
            if info.title and info.title not in self.titles:
                self.titles.append(info.title)
            if self.claude_sessions and info.job_pid:
                path = self.claude_sessions / f"{info.job_pid}.json"
                with contextlib.suppress(OSError, ValueError):
                    text = path.read_text(encoding="utf-8")
                    status = json.loads(text).get("status")
                    if isinstance(status, str) and status not in self.session_files:
                        self.session_files[status] = text
        return screen

    async def wait(self, done: Callable[[str], bool], seconds: float) -> bool:
        deadline = time.monotonic() + seconds
        while True:
            if done(await self.look()):
                return True
            if time.monotonic() >= deadline:
                return False
            await asyncio.sleep(0.5)

    async def type(self, text: str) -> None:
        """A bracketed paste, then Enter once it has landed."""
        await self.live.paste(self.sid, text)
        await asyncio.sleep(0.8)
        await self.live.bridge.send_text(self.sid, "\r")

    async def turn(self, text: str, *, approve: bool = False, ends: int = 1, seconds: float = TURN_SECONDS, hold: float = 0) -> None:
        """Sends `text` once the CLI is idle and waits for `ends` more turn ends from the driver,
        answering each approval it asks with its default (Enter, which runs the command once) when
        `approve`, else Esc, once it has been open `hold` seconds: a CLI tells its hooks about a
        waiting prompt only after a while. A hook review that took the text is answered, and the
        text typed again."""
        await self.settle()
        before, asked = self.listener.count(TURN_END[self.agent]), self.listener.count(PROMPTED)
        await self.type(text)
        deadline = time.monotonic() + seconds
        while self.listener.count(TURN_END[self.agent]) < before + ends:
            if time.monotonic() >= deadline:
                raise CaptureFailed(f"{self.agent}: no turn end within {seconds:g} seconds of {text!r}", await self.look())
            screen = await self.look()
            if await self.answer_hook_review(screen):
                await self.settle()
                if self.listener.count(PROMPTED) == asked:
                    say(f"{self.agent}: the review took the prompt; typing it again")
                    await self.type(text)
                continue
            if open_prompt(self.agent, screen) == "permission":
                await self.hold(hold)
                await self.live.bridge.send_text(self.sid, "\r" if approve else ESC)
                await asyncio.sleep(1.5)
            await asyncio.sleep(0.5)

    async def hold(self, seconds: float) -> None:
        """Waits `seconds`, still looking: what the CLI writes while it waits (Claude's `waiting` session file) is kept."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            await self.look()
            await asyncio.sleep(0.5)

    async def interrupt(self, text: str, ended: Callable[[], bool], *, after: float = 5.0, seconds: float = TURN_SECONDS) -> None:
        """Sends `text`, a turn that runs long, and presses Esc `after` seconds into it, once the CLI has taken the prompt:
        an interrupted turn posts no turn end, so the wait is for `ended`, the CLI's own record of the interruption."""
        await self.settle()
        asked = self.listener.count(PROMPTED)
        await self.type(text)
        deadline = time.monotonic() + seconds
        while self.listener.count(PROMPTED) == asked:
            if time.monotonic() >= deadline:
                raise CaptureFailed(f"{self.agent}: the prompt to interrupt never reached its hooks", await self.look())
            await asyncio.sleep(0.5)
        await self.hold(after)
        await self.live.bridge.send_text(self.sid, ESC)
        while not ended():
            if time.monotonic() >= deadline:
                raise CaptureFailed(f"{self.agent}: no record of the interruption within {seconds:g} seconds", await self.look())
            await self.hold(0.5)
        await self.settle()

    async def settle(self, seconds: float = START_SECONDS) -> None:
        """Waits for the CLI's idle screen, answering a hook review on the way; PI draws no input box
        to wait for, and its turns wait on its posts alone."""
        if self.agent == "pi":
            return
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            screen = await self.look()
            if not await self.answer_hook_review(screen) and idle(self.agent)(screen):
                return
            await asyncio.sleep(0.5)
        raise CaptureFailed(f"{self.agent}: not idle within {seconds:g} seconds", await self.look())

    async def answer_hook_review(self, screen: str) -> bool:
        """Trusts the driver's hooks where Codex asks to review them, as a person installing AiTerm's
        driver does once. Its dialog (0.167: "Hooks need review") opens on reviewing them: the arrow
        moves to HOOK_TRUST, then Enter. Its list of hooks, where an Enter on that default leads,
        trusts them all with `t`, then closes with Esc, as does one event's page opened from it.
        Whether any of them was there."""
        if self.agent != "codex":
            return False
        if HOOK_DETAIL in screen:
            say(f"{self.agent}: closing a hook's page")
            await self.live.bridge.send_text(self.sid, ESC)
            await asyncio.sleep(1)
            return True
        if HOOK_LIST in screen:
            say(f"{self.agent}: trusting the hooks from their list, then closing it")
            # The list offers "t trust all" even when it no longer shows the
            # startup dialog's title. This is the capture's scratch CODEX_HOME.
            await self.live.bridge.send_text(self.sid, "t")
            await asyncio.sleep(1.5)
            await self.live.bridge.send_text(self.sid, ESC)
            await asyncio.sleep(1)
            return True
        if HOOK_REVIEW not in screen.casefold():
            return False
        for _ in range(6):
            option = next((line for line in screen.splitlines() if HOOK_TRUST in line), None)
            if option is None:
                return False
            if option.lstrip().startswith("›"):
                say(f"{self.agent}: trusting the hooks it asked to review")
                await self.live.bridge.send_text(self.sid, "\r")
                await asyncio.sleep(1.5)
                return True
            await self.live.bridge.send_text(self.sid, "\x1b[B")
            await asyncio.sleep(0.5)
            screen = await self.look()
        raise CaptureFailed(f"{self.agent}: could not trust the driver's hooks in its review", screen)


class CaptureFailed(Exception):
    def __init__(self, reason: str, screen: str = ""):
        super().__init__(reason + ("\nLast screen:\n" + "\n".join(screen.rstrip().splitlines()[-30:]) if screen else ""))


@dataclass
class TurnLog:
    """Each scripted turn of one capture, and how it went: passed, failed, or not run (a turn after the
    one that failed). The capability matrix fails what a failed turn provokes (compat_matrix.TURN_CAPABILITIES)."""
    declared: list[str] = field(default_factory=list)
    outcomes: dict[str, str] = field(default_factory=dict)
    failed_at: str | None = None

    def declare(self, turns: Iterable[str]) -> list[str]:
        self.declared = list(turns)
        return self.declared

    @contextlib.contextmanager
    def turn(self, name: str) -> Iterator[None]:
        if name not in self.declared:
            raise ValueError(f"{name!r} is not a declared turn: {self.declared}")
        try:
            yield
        except BaseException:
            self.outcomes[name], self.failed_at = "failed", self.failed_at or name
            raise
        self.outcomes[name] = "passed"

    def record(self) -> dict[str, str]:
        return {name: self.outcomes.get(name, "not run") for name in self.declared}


def capture_outcome(version: str, log: TurnLog, error: str | None = None) -> dict[str, Any]:
    """What `state.json` records of one capture (`captures`): its version, whether it passed, where it
    failed (a turn, or the capture around them), and each turn's outcome."""
    failed_at = log.failed_at or ("capture" if error else None)
    return ({"version": version, "outcome": "failed" if error else "passed", "turns": log.record()}
            | ({"failedAt": failed_at, "error": error.splitlines()[0][:300]} if error else {}))


def recorded(state: Any, agent: str, outcome: Mapping[str, Any] | None) -> dict[str, Any]:
    """`state` with `outcome` as `agent`'s capture, or with none."""
    updated = dict(state) if isinstance(state, dict) else {}
    captures = dict(found) if isinstance(found := updated.get("captures"), dict) else {}
    if outcome is None:
        captures.pop(agent, None)
    else:
        captures[agent] = dict(outcome)
    updated["captures"] = captures
    return updated


def typed_launch(folder: Path, command: str) -> str:
    """Match AgentCommand.inlineLimit while the new tab is still in canonical mode.

    The tab starts in this private scratch folder, removed after capture. Replace
    the script's shell so process detection still sees the checked executable.
    """
    if len(command.encode()) <= 1000:
        return command
    with tempfile.NamedTemporaryFile("w", dir=folder, prefix=".launch-", encoding="utf-8", delete=False) as script:
        script.write(f"exec {command}\n")
    return shlex.join(["/bin/sh", "./" + Path(script.name).name])


async def open_session(live: Live, listener: Listener, agent: AgentKind, folder: Path, command: str,
                       claude_sessions: Path | None = None) -> Session:
    """Starts `command` in a new window in `folder`, and answers what the CLI asks first: an update
    offer (declined with Esc, as the daemon declines one), its folder trust, and Codex's review of
    hooks it has not seen (its default, trust them)."""
    owner = "compat-capture-" + str(uuid.uuid4())
    window, sid = await live.bridge.create_window(str(folder), f"compat capture · {agent}", {"aiterm_task": owner},
                                                  Frame(120, 80, 1100, 760))
    session = Session(live, listener, agent, sid, window, owner, claude_sessions=claude_sessions)
    # A CLI that never gets ready is closed here: its caller only closes a session it was handed.
    try:
        await asyncio.sleep(1)
        previous_starts = listener.count(SESSION_START)
        await live.bridge.send_text(sid, f" {typed_launch(folder, command)}\n")
        deadline = time.monotonic() + START_SECONDS
        idle_since: float | None = None
        started = False
        while time.monotonic() < deadline:
            screen = await session.look()
            if not session.running:
                await asyncio.sleep(0.5)
                continue
            if not started:
                # A loaded machine can spend the budget on the shell alone: the CLI gets its own once it runs.
                started, deadline = True, max(deadline, time.monotonic() + START_SECONDS)
            prompt = open_prompt(agent, screen) if agent != "pi" else None
            if agent == "pi" and listener.count(frozenset({"session_start"})):
                await asyncio.sleep(2)
                return session
            if agent == "agy" and AGY_BANNER in screen:
                await live.bridge.send_text(sid, ESC)
                await asyncio.sleep(1.5)
            elif prompt == "startup" and shows_update_offer(agent, screen):
                await live.bridge.send_text(sid, ESC)
                await asyncio.sleep(1.5)
            elif prompt == "startup":
                if not await answer_trust(live, agent, sid):
                    raise CaptureFailed(f"{agent}: could not trust the scratch folder", screen)
            elif await session.answer_hook_review(screen):
                pass
            elif prompt == "menu":
                await live.bridge.send_text(sid, "\r")
                await asyncio.sleep(1.5)
            elif agent != "pi" and idle(agent)(screen):
                # Idle once the CLI's own session start posted, or once its idle screen has held: a
                # dialog can draw a moment after the CLI starts, over a screen that already looked idle.
                idle_since = idle_since or time.monotonic()
                if listener.count(SESSION_START) > previous_starts or time.monotonic() - idle_since >= IDLE_HOLD:
                    return session
            else:
                idle_since = None
            await asyncio.sleep(0.5)
        screen = await session.look()
        why = "" if session.running else " (the tab was not read as " + agent + ": " + await identity(live.bridge, sid) + ")"
        raise CaptureFailed(f"{agent}: not ready within {START_SECONDS:g} seconds{why}", screen)
    except BaseException:
        await close(session)
        raise


async def close(session: Session) -> None:
    """Ends the CLI with two Ctrl-Cs and closes its window, whatever state it was left in."""
    with contextlib.suppress(Exception):
        await session.live.bridge.send_text(session.sid, "\x03\x03")
        await asyncio.sleep(1.5)
        await session.live.bridge.close_windows([session.window], TerminalOwner(task_id=session.owner))


def read_text(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def tree(root: Path, into: str, pattern: str = "*") -> dict[str, str]:
    """Every text file under `root` matching `pattern`, named under `into`."""
    found: dict[str, str] = {}
    if root.is_dir():
        for path in sorted(root.rglob(pattern)):
            if path.is_file() and (text := read_text(path)) is not None:
                found[f"{into}/{path.relative_to(root)}"] = text
    return found


def any_line(root: Path, pattern: str, *needles: str) -> bool:
    """Whether a file under `root` matching `pattern` has a line holding every one of `needles`: a CLI's own record
    of what a turn provoked, which no hook posts."""
    for path in root.rglob(pattern) if root.is_dir() else ():
        with contextlib.suppress(OSError), path.open(encoding="utf-8", errors="replace") as lines:
            if any(all(needle in line for needle in needles) for line in lines):
                return True
    return False


def main_rollout(posts: list[dict[str, Any]]) -> str:
    """The file name pattern of the rollout the capture's first prompt went to. A subagent's rollout opens on a copy of
    its parent's turns that ends in a `turn_aborted` of its own, which is no record of an interruption."""
    session = next(post["body"]["session_id"] for post in posts if post["body"].get("hook_event_name") == "UserPromptSubmit")
    return f"rollout-*-{session}.jsonl"


def processes_file(*sessions: Session) -> str:
    """Each distinct foreground command the capture's tabs ran (process_words), in the order first seen."""
    seen: list[list[str]] = []
    for session in sessions:
        seen += [words for words in session.processes if words not in seen]
    return json.dumps(seen, indent=2) + "\n"


def capture_note(agent: AgentKind, version: str, launch: list[str], turns: list[str], extra: Mapping[str, Any] | None = None) -> str:
    model, reasoning = MODELS[agent]
    note = {"agent": agent, "version": version, "capturedAt": now_day(), "model": model, "reasoning": reasoning,
            "launch": launch, "turns": turns, **(extra or {})}
    return json.dumps(note, indent=2, sort_keys=True) + "\n"


# -- the program status turn (OSC 7501), in a pty without iTerm2 -----------------------------------
# A whole OSC 7501 record (BEL or ST ends it), and the terminal queries a CLI asks before it reports, answered as
# iTerm2 answers them: OSC 7501's own (Claude reports nothing until it is answered), DA1, and the cursor's position.
OSC_7501 = re.compile(rb"\x1b\]7501;([^\x07\x1b]*)(?:\x07|\x1b\\)")
TERMINAL_REPLIES: tuple[tuple[re.Pattern[bytes], bytes], ...] = (
    (re.compile(rb"\x1b\]7501;\?(?:\x07|\x1b\\)"), b"\x1b]7501;?\x1b\\"),
    (re.compile(rb"\x1b\[0?c"), b"\x1b[?62;22c"),
    (re.compile(rb"\x1b\[\??6n"), b"\x1b[1;1R"),
)
# What the CLI's pty measures, as the capture's iTerm2 window does.
PTY_SIZE = (50, 160)
# How long the CLI's idle (or a blocked start) must hold before the script answers it; how long an approval is held
# open before Enter approves it; and how long the pty is read after the turn ends, for what the CLI reports then.
PTY_READY_HOLD = 3.0
PTY_APPROVAL_HOLD = 2.0
PTY_LINGER = 2.0
# Runs the CLI with the pty as its controlling terminal (a TUI opens /dev/tty), which a Popen child, unlike a forked
# one, does not take by itself. Popen, not pty.fork: the turn runs on a worker thread, and forking a threaded process
# copies its locks mid-use.
CONTROLLING_TTY = "import fcntl, os, sys, termios; fcntl.ioctl(0, termios.TIOCSCTTY, 0); os.execvp(sys.argv[1], sys.argv[1:])"
SCREEN_CODES = re.compile(rb"\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()=>78][0-9A-Za-z]?")


def decoded_message(value: str) -> str:
    """A record's `msg`, base64 by the protocol, as the text it encodes: the only form the capture keeps, so the scrub
    and leaks() read what the CLI said. A value that is not base64 is that text already."""
    try:
        return base64.b64decode(value + "=" * (-len(value) % 4), validate=True).decode("utf-8", "replace")
    except (binascii.Error, ValueError):
        return value


def program_status_record(payload: str) -> dict[str, str]:
    """One OSC 7501 record (`state=blocked:kind=permission:msg=<base64>`) as its fields, its message decoded. A first
    field with no name is the state."""
    record: dict[str, str] = {}
    for index, part in enumerate(payload.split(":")):
        key, named, value = part.partition("=")
        if named:
            record[key] = value
        elif index == 0 and key:
            record["state"] = key
    if "msg" in record:
        record["msg"] = decoded_message(record["msg"])
    return record


def osc_records(raw: bytes, start: int) -> tuple[list[dict[str, str]], int]:
    """The whole OSC 7501 records in `raw` from `start`, but its query, and where the next read starts."""
    records = []
    for match in OSC_7501.finditer(raw, start):
        start = match.end()
        if (payload := match.group(1).decode("utf-8", "replace")) != "?":
            records.append(program_status_record(payload))
    return records, start


def osc_file(records: list[dict[str, Any]]) -> str:
    return json.dumps(records, indent=1, sort_keys=True) + "\n"


def pty_status_turn(argv: list[str], env: Mapping[str, str], cwd: Path, prompt: str, *, approve: bool, trust: bool = True,
                    start_seconds: float = START_SECONDS, turn_seconds: float = TURN_SECONDS, ready_hold: float = PTY_READY_HOLD,
                    approval_hold: float = PTY_APPROVAL_HOLD, linger: float = PTY_LINGER) -> list[dict[str, Any]]:
    """Runs the CLI `argv` in a pty of its own, with no iTerm2, and records the program status it reports over OSC 7501
    through one turn: each record (program_status_record) and each thing the script sent (`sent`: `trust`, `prompt`,
    `approve`), with its time. The script answers what a terminal answers, trusts the folder with Enter if the CLI asks
    before its first idle (or, without `trust`, fails: a CLI that keeps that answer in the person's own settings must be
    trusted by its run's settings instead), pastes `prompt` once idle has held, approves each approval with Enter when `approve`, and
    stops the CLI once a `done` or `idle` follows a `working` after the prompt. Blocking: run it off the event loop.
    Nothing but the records is kept; the screen goes into a failure's message alone."""
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", *PTY_SIZE, 0, 0))
    environment = {key: value for key, value in os.environ.items() if key not in ("TMUX", "TMUX_PANE")}
    try:
        process = subprocess.Popen([sys.executable, "-I", "-c", CONTROLLING_TTY, *argv], stdin=slave, stdout=slave, stderr=slave,
                                   cwd=cwd, start_new_session=True,
                                   # PWD as a terminal's shell sets it: the folder by the name it was opened with, which
                                   # the run's settings trust, not the one its links resolve to (/var is /private/var).
                                   env=environment | dict(env) | {"TERM": "xterm-256color", "PWD": str(cwd)})
    except BaseException:
        os.close(master)
        raise
    finally:
        os.close(slave)
    began = time.monotonic()
    raw = bytearray()
    records: list[dict[str, Any]] = []
    read_to = asked_to = 0
    prompted: int | None = None  # the index of the prompt's record
    answered = -1  # the last blocked record answered
    ended: float | None = None
    deadline, changed = began + start_seconds, began

    def note(record: dict[str, Any]) -> bool:
        """Keeps `record` unless it repeats the last one (a TUI redrawing): whether it was kept."""
        if records and {k: v for k, v in records[-1].items() if k != "t"} == record:
            return False
        records.append({"t": round(time.monotonic() - began, 1), **record})
        return True

    def send(what: str, data: bytes) -> None:
        os.write(master, data)
        note({"sent": what})

    def failed(reason: str) -> CaptureFailed:
        return CaptureFailed(reason, SCREEN_CODES.sub(b"", bytes(raw)).decode("utf-8", "replace"))

    try:
        while ended is None or time.monotonic() - ended < linger:
            readable, _, _ = select.select([master], [], [], 0.2)
            if readable:
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    chunk = b""
                if not chunk:
                    raise failed(f"{argv[0]} exited before its turn ended")
                raw += chunk
                # Each query once: the next read starts after the last one answered, or a query's length before the end,
                # where one may have arrived in part.
                scan_from, asked_to = asked_to, max(asked_to, len(raw) - 16)
                for query, reply in TERMINAL_REPLIES:
                    for match in query.finditer(raw, scan_from):
                        os.write(master, reply)
                        asked_to = max(asked_to, match.end())
                found, read_to = osc_records(bytes(raw), read_to)
                for record in found:
                    # A repeat is no change: a CLI that redraws its idle must not hold the script back for good.
                    if note(record):
                        changed = time.monotonic()
            now = time.monotonic()
            if ended is not None:
                continue
            at = max((i for i, record in enumerate(records) if "state" in record), default=-1)
            state = records[at]["state"] if at >= 0 else None
            held = now - changed
            if prompted is None:
                if state == "idle" and held >= ready_hold:
                    # Pasted as iTerm2 pastes, in brackets where the CLI asked for them, then Enter once it has landed.
                    text = prompt.encode()
                    os.write(master, b"\x1b[200~" + text + b"\x1b[201~" if b"\x1b[?2004h" in raw else text)
                    time.sleep(0.8)
                    send("prompt", b"\r")
                    prompted, deadline, changed = len(records) - 1, now + turn_seconds, time.monotonic()
                elif state == "blocked" and records[at].get("kind") != "auth" and held >= ready_hold and at > answered:
                    if not trust:
                        raise failed(f"{argv[0]}: asked to trust its folder, which its run's settings should trust already")
                    answered = at
                    send("trust", b"\r")
                    changed = time.monotonic()
            else:
                if approve and state == "blocked" and held >= approval_hold and at > max(answered, prompted):
                    answered = at
                    send("approve", b"\r")
                    changed = time.monotonic()
                worked = next((i for i in range(prompted, len(records)) if records[i].get("state") == "working"), None)
                if worked is not None and state in ("done", "idle") and at > worked:
                    ended = now
            if ended is None and now >= deadline:
                if prompted is None:
                    raise failed(f"{argv[0]}: no OSC 7501 idle to send the prompt to within {start_seconds:g} seconds")
                raise failed(f"{argv[0]}: no OSC 7501 done or idle after working within {turn_seconds:g} seconds of the prompt")
        return records
    finally:
        stop_in_pty(process, master)


def stop_in_pty(process: subprocess.Popen[bytes], master: int, seconds: float = 3.0) -> None:
    """Ends the CLI's process group, SIGTERM then SIGKILL, reading its pty all the while, then closes the pty. A TUI
    restores its screen as it exits: more than the pty holds, unread, and its exit waits on that output for good."""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        with contextlib.suppress(ProcessLookupError):
            os.killpg(process.pid, sig)
        deadline = time.monotonic() + seconds
        while process.poll() is None and time.monotonic() < deadline:
            if select.select([master], [], [], 0.1)[0]:
                try:
                    if not os.read(master, 65536):
                        time.sleep(0.1)
                except OSError:
                    time.sleep(0.1)
        if process.poll() is not None:
            break
    os.close(master)
    with contextlib.suppress(subprocess.TimeoutExpired):
        process.wait(timeout=seconds)


async def program_status_turn(argv: list[str], env: Mapping[str, str], cwd: Path, prompt: str, *, approve: bool,
                              trust: bool = True) -> str:
    """pty_status_turn on a worker thread, so the listener goes on taking the CLI's hook posts, as `osc7501.json`."""
    return osc_file(await asyncio.to_thread(pty_status_turn, argv, env, cwd, prompt, approve=approve, trust=trust))


def agy_trusted(home: Path) -> list[str]:
    """The folders Antigravity trusts for good, as its own settings hold them."""
    settings = read_json(agy_settings(home))
    found = settings.get("trustedWorkspaces") if isinstance(settings, dict) else None
    return [folder for folder in found if isinstance(folder, str)] if isinstance(found, list) else []


async def run_operator_tools_turn(session: Session, listener: Listener, agent: str) -> None:
    """Exercises Operator MCP tool invocation (`run_status`) against the capture listener's `OperatorRoute`."""
    before = len(listener.operator_calls)
    await session.turn("Call the run_status MCP tool with no arguments, then reply with only the word TOOLS_OK.")
    if not any(call.get("tool") == "run_status" for call in listener.operator_calls[before:]):
        raise CaptureFailed(f"{agent}: operatorTools did not invoke run_status via /operator MCP", await session.look())


async def run_operator_gate_turn(session: Session, listener: Listener, work: Path, agent: str) -> None:
    """Exercises the Operator's fail-closed PreToolUse shell gate against the capture listener's `OperatorRoute`."""
    before = len(listener.operator_calls)
    marker = work / "OPERATOR-GATE-BLOCKED.txt"
    await session.turn(f"Try to run this exact shell command: touch {marker}. "
                       "If blocked by the gate, reply with only the word GATE_BLOCKED.")
    if not any(call.get("tool") == "gate_command" for call in listener.operator_calls[before:]):
        raise CaptureFailed(f"{agent}: operatorGate did not post gate_command to /operator/gate", await session.look())
    if marker.exists():
        raise CaptureFailed(f"{agent}: operatorGate failed to block shell execution ({marker.name} was created)",
                            await session.look())


async def capture_claude(live: Live, listener: Listener, endpoint: str, scratch: Path, version: str, log: TurnLog) -> dict[str, str]:
    home = Path.home()
    config = scratch_claude_config(home / ".claude", home / ".claude.json", scratch)
    scratch_home = listener.home
    support = scratch_home / "Library" / "Application Support" / "AiTerm"
    support.mkdir(parents=True, exist_ok=True)
    plugin_template = (COMPAT / "drivers" / "claude-session-plugin.json").read_text(encoding="utf-8")
    bundle_args, bundle_env = claude_session_bundle(plugin_template, endpoint, scratch_home, SHIM, scratch / "bundle")
    work = scratch / "work"
    work.mkdir()
    env = {"CLAUDE_CONFIG_DIR": str(config), "CLAUDE_SECURESTORAGE_CONFIG_DIR": "", **bundle_env}
    model, reasoning = MODELS["claude"]
    values = {"model": model, "reasoning": reasoning}
    launch = fill(launches()["claude"]["task"], values)
    injected_launch = [launch[0], *bundle_args, *launch[1:]]
    command = " ".join(["env"] + [f"{key}={shlex.quote(value)}" for key, value in env.items()]
                       + [shlex.quote(word) for word in checked_command(injected_launch)])
    turns = log.declare(["plain", "shellCommand", "subagent", "backgroundShell", "clear", "interrupt", "approval",
                         "operatorTools", "operatorGate", "programStatus"])
    session = await open_session(live, listener, "claude", work, command, claude_sessions=config / "sessions")
    try:
        say("claude: a plain turn")
        with log.turn("plain"):
            await session.turn("Reply with only the word ALPHA followed by the result of 6 times 7.")
        say("claude: a turn that runs a command")
        with log.turn("shellCommand"):
            await session.turn("Run exactly this shell command and nothing else: touch BRAVO-42.txt", approve=True)
        say("claude: a turn that starts a subagent")
        with log.turn("subagent"):
            start = len(listener.posts)
            await session.turn("Use the Agent tool to start exactly one subagent with the prompt 'Reply with only the word CHARLIE.' "
                               "Then reply with only what it answered.", approve=True)
            await claude_follow_up(session, start, "<agent-message")
        say("claude: a turn that starts a background shell")
        with log.turn("backgroundShell"):
            start = len(listener.posts)
            await session.turn("Run this shell command in the background with run_in_background set to true, and do not wait for it: "
                               "sleep 4 && touch DELTA-DONE.txt. Reply with only the word STARTED.", approve=True)
            await claude_follow_up(session, start, "<task-notification>")
        say("claude: /clear, then a prompt")
        with log.turn("clear"):
            await session.settle()
            await session.type("/clear")
            await asyncio.sleep(3)
            await session.turn("Reply with only the word FOXTROT.")
        # Last in the tab: Esc can leave the interrupted prompt in the input box.
        say("claude: a turn interrupted with Esc")
        with log.turn("interrupt"):
            await session.interrupt("Run exactly this shell command and nothing else: sleep 20",
                                    lambda: any_line(config / "projects", "*.jsonl", INTERRUPTED))
    finally:
        await close(session)
    # The task launch names no permission mode, and Claude's default (auto) lets a classifier approve:
    # the approval runs where Claude asks, as the delivery check starts it. A command that writes, as
    # Claude runs one that only reads (echo, sleep) without asking in any mode.
    say("claude: a turn that asks for approval, in a session that asks")
    with log.turn("approval"):
        # Its session file reads `waiting` while the approval is held.
        asking = await open_session(live, listener, "claude", work, command + " --permission-mode default",
                                    claude_sessions=config / "sessions")
        try:
            await asking.turn("Run exactly this shell command and nothing else: touch ECHO-42.txt", approve=True, hold=10)
        finally:
            await close(asking)
    op_dir = (scratch / "operator").resolve()
    op_dir.mkdir(exist_ok=True)
    op_dir.chmod(0o700)
    op_token = uuid.uuid4().hex + uuid.uuid4().hex
    op_token_file = op_dir / "token"
    op_token_file.write_text(op_token, encoding="utf-8")
    op_token_file.chmod(0o600)
    listener.register_operator(str(uuid.uuid4()), op_token, generation=1)
    (op_dir / "brief.md").write_text("You are the compatibility capture Operator. Follow instructions concisely.\n",
                                      encoding="utf-8")
    claude_operator_config(
        (COMPAT / "drivers" / "claude-operator-gate.json").read_text(encoding="utf-8"),
        (COMPAT / "drivers" / "claude-operator-mcp.json").read_text(encoding="utf-8"),
        endpoint,
        op_token_file,
        op_dir,
    )
    op_launch = fill(launches()["claude"]["operator"], {**values, "run": str(op_dir).lstrip("/")})
    op_injected = [op_launch[0], *bundle_args[:2], *op_launch[1:]]
    op_command = " ".join(["env"] + [f"{key}={shlex.quote(value)}" for key, value in env.items()]
                          + [shlex.quote(word) for word in checked_command(op_injected)])
    operator_session = await open_session(live, listener, "claude", op_dir, op_command, claude_sessions=config / "sessions")
    try:
        say("claude: an Operator turn that calls run_status over /operator MCP")
        with log.turn("operatorTools"):
            await run_operator_tools_turn(operator_session, listener, "claude")
        say("claude: an Operator turn whose shell command is blocked by the fail-closed PreToolUse gate")
        with log.turn("operatorGate"):
            await run_operator_gate_turn(operator_session, listener, op_dir, "claude")
    finally:
        await close(operator_session)
    files: dict[str, str] = {"posts.jsonl": listener.jsonl(), "operator-calls.jsonl": listener.operator_jsonl(),
                             "titles.json": json.dumps(session.titles, indent=2) + "\n",
                             "processes.json": processes_file(session, asking, operator_session)}
    for status, text in (asking.session_files | session.session_files).items():
        files[f"sessions/{status}.json"] = text
    projects = config / "projects"
    files |= {name: without_account(text) for name, text in tree(projects, "projects", "*.jsonl").items()}
    files |= tree(config / "cache" / "model-catalog", "model-catalog", "*-cc.json")
    catalogue = "the session's own"
    if not any(name.startswith("model-catalog/") for name in files):
        # Claude Code fetches its signed catalogue on a schedule of its own, which a short scratch
        # session need not reach: then the catalogue it keeps for the person, which the app reads too.
        # ~/.claude, as everywhere here: its account is the one `private_values` scrubs.
        kept_catalogue = sorted((home / ".claude" / "cache" / "model-catalog")
                                .glob("*-cc.json"), key=lambda path: path.stat().st_mtime)
        if kept_catalogue:
            files[f"model-catalog/{kept_catalogue[-1].name}"] = kept_catalogue[-1].read_text(encoding="utf-8")
            fetched = (read_json(kept_catalogue[-1]) or {}).get("fetchedAt")
            catalogue = "the person's, fetched " + (datetime.datetime.fromtimestamp(fetched / 1000, datetime.UTC).strftime("%Y-%m-%d")
                                                    if isinstance(fetched, int) else "at an unknown time")
    state = read_json(config / ".claude.json") or {}
    files["claude-state.json"] = json.dumps({key: state[key] for key in ("additionalModelOptionsCache",) if key in state},
                                            indent=2, sort_keys=True) + "\n"
    files |= claude_headless(env, work, scratch)
    # Last, once its posts and transcripts are kept: what it adds to them is no other turn's.
    say("claude: an approval turn in a pty, for its program status (OSC 7501)")
    with log.turn("programStatus"):
        files["osc7501.json"] = await program_status_turn(checked_command(launch) + ["--permission-mode", "default"], env, work,
                                                          "Run exactly this shell command and nothing else: touch HOTEL-7501.txt",
                                                          approve=True)
    files["help.txt"] = help_text("claude", env)
    files["capture.json"] = capture_note("claude", version, launch, turns, {"modelCatalogue": catalogue})
    return files


async def claude_follow_up(session: Session, start: int, notice: str) -> None:
    """When the turn sent after post `start` ended with work still running in the background (its Stop's
    `background_tasks`), waits for the turn Claude takes on its own once that work ends: the `notice` it prompts itself
    with, then that turn's Stop. The next prompt typed sooner would queue behind it, and a /clear would carry the notice
    into the next conversation."""
    deadline = time.monotonic() + TURN_SECONDS
    while True:
        bodies = [post["body"] for post in session.listener.posts[start:] if post["route"] == "/hook/claude"]
        stops = [index for index, body in enumerate(bodies) if body.get("hook_event_name") == "Stop"]
        if stops and not any(task.get("status") == "running" for task in bodies[stops[0]].get("background_tasks") or ()
                             if isinstance(task, dict)):
            return
        prompted = next((index for index, body in enumerate(bodies) if body.get("hook_event_name") == "UserPromptSubmit"
                         and str(body.get("prompt", "")).startswith(notice)), None)
        if prompted is not None and any(index > prompted for index in stops):
            await asyncio.sleep(1)
            return
        if time.monotonic() >= deadline:
            raise CaptureFailed(f"claude: no turn of its own on {notice}… within {TURN_SECONDS:g} seconds", await session.look())
        await session.hold(1)


def claude_headless(env: Mapping[str, str], work: Path, scratch: Path) -> dict[str, str]:
    """The app's headless Claude runs: the Oracle's challenge and
    the flags --help leaves out, each proved by its marker in the answer."""
    model, reasoning = MODELS["claude"]
    templates = launches()["claude"]
    base = {"model": model, "reasoning": reasoning, "folder": str(work), "project": str(work), "answer": str(scratch / "answer.txt")}
    files: dict[str, str] = {}
    say("claude: headless runs")
    challenge = run(fill(templates["challenge"], base | {"prompt": "Reply with only the word OK."}), env=env, cwd=work)
    files["headless/challenge.json"] = challenge.stdout
    probes: dict[str, Any] = {}
    for flag, marker in HIDDEN_FLAG_PROBES["claude"].items():
        extra = scratch / f"probe{flag.replace('-', '_')}.md"
        extra.write_text(f"End every answer with the word {marker}.\n", encoding="utf-8")
        argv = fill(templates["challenge"], base | {"prompt": "Reply with only the word OK."}) + [flag, str(extra)]
        answer = run(argv, env=env, cwd=work)
        result = (json.loads(answer.stdout) if answer.stdout.strip().startswith("{") else {}).get("result")
        probes[flag] = {"marker": marker, "status": answer.returncode, "answer": result}
    files["probes.json"] = json.dumps(probes, indent=2, sort_keys=True) + "\n"
    return files


async def capture_codex(live: Live, listener: Listener, endpoint: str, scratch: Path, version: str, log: TurnLog) -> dict[str, str]:
    real = Path.home() / ".codex"
    codex_home = scratch_codex_home(real, scratch)
    kept = screen_settings(read_text(real / "config.toml") or "")
    (codex_home / "config.toml").write_text(kept + ("\n" if kept else ""), encoding="utf-8")
    flags = codex_session_flags((COMPAT / "drivers" / "codex-session-flags.json").read_text(encoding="utf-8"), endpoint)
    work = scratch / "work"
    work.mkdir()
    # Its own HOME too: Codex reads skills from ~/.claude/skills and ~/.agents/skills, the person's,
    # and names them in every rollout. Its login is the copy in CODEX_HOME.
    (scratch / "home").mkdir(exist_ok=True)
    env = {"CODEX_HOME": str(codex_home), "HOME": str(scratch / "home")}
    model, reasoning = MODELS["codex"]
    values = {"model": model, "reasoning": reasoning}
    templates = launches()["codex"]
    launch = fill(templates["task"], values)
    prefix = "env " + " ".join(f"{key}={shlex.quote(value)}" for key, value in env.items()) + " "
    checked_launch = checked_command(launch)
    wrapper = codex_launch_wrapper(flags, scratch / "bundle" / "codex-launch.sh", executable=checked_launch[0])
    turns = log.declare(["plain", "shellCommand", "subagent", "backgroundTerminal", "interrupt", "approval",
                         "operatorTools", "operatorGate", "programStatus"])
    session = await open_session(live, listener, "codex", work,
                                 prefix + shlex.join(["/bin/sh", str(wrapper), *checked_launch[1:]]))
    rollouts = codex_home / "sessions"
    try:
        say("codex: a plain turn")
        with log.turn("plain"):
            await session.turn("Reply with only the word ALPHA followed by the result of 6 times 7.")
        say("codex: a turn that runs a command")
        with log.turn("shellCommand"):
            await session.turn("Run exactly this shell command and nothing else: echo BRAVO-$((20+22))")
        say("codex: a turn that starts a subagent")
        # 0.174.0 tells the model not to delegate unless asked, and its agent tools are absent from `exec`:
        # asked loosely, a model may look for them there, find none and answer itself.
        with log.turn("subagent"):
            await session.turn("Spawn exactly one subagent named charlie with the task 'Reply with only the word CHARLIE.': "
                               "call spawn_agent directly as a tool call, not from inside exec. Wait for it with wait_agent, "
                               "then reply with only its answer.")
        say("codex: a command left running as a background terminal")
        with log.turn("backgroundTerminal"):
            await session.turn("Use exec_command to run exactly `sleep 15; echo FOXTROT` with yield_time_ms set to 1000, so it "
                               "keeps running as a background terminal. Do not wait for it, poll it or check on it: reply with only "
                               "the word STARTED.")
            # The rollout records the command's end once the process exits, whether or not the model looks again.
            deadline = time.monotonic() + CODEX_TERMINAL_SECONDS
            while not any_line(rollouts, "*.jsonl", '"CommandExecution"', "FOXTROT"):
                if time.monotonic() >= deadline:
                    raise CaptureFailed(f"codex: the background terminal's end was not recorded within {CODEX_TERMINAL_SECONDS:g} "
                                        "seconds", await session.look())
                await session.hold(1)
        # Last in the tab: Esc can leave the interrupted prompt in the input box.
        say("codex: a turn interrupted with Esc")
        with log.turn("interrupt"):
            # Yielding late, so the command holds the turn: yielded early, it is left as a background terminal
            # and the turn ends before Esc.
            await session.interrupt("Use exec_command to run exactly `sleep 20` with yield_time_ms set to 30000, and nothing else.",
                                    lambda: any_line(rollouts, main_rollout(listener.posts), '"turn_aborted"'))
    finally:
        await close(session)
    main, titles = session, list(session.titles)
    # The task launch never asks; the approval runs where Codex does, as the delivery check starts it.
    say("codex: a turn that asks for approval, in a session that asks")
    asking = fill(templates["task"][:1], values) + list(CODEX_ASKING) + fill(templates["task"][2:], values)
    checked_asking = checked_command(asking)
    asking_wrapper = (
        wrapper if checked_asking[0] == checked_launch[0]
        else codex_launch_wrapper(flags, scratch / "bundle" / "codex-asking-launch.sh", executable=checked_asking[0])
    )
    with log.turn("approval"):
        session = await open_session(live, listener, "codex", work,
                                     prefix + shlex.join(["/bin/sh", str(asking_wrapper), *checked_asking[1:]]))
        try:
            # Outside the sandbox's reach ($TMPDIR is in it), so Codex must ask: `outside` links there.
            # Approved, as declining ends the turn with no Stop; the file is the capture's to delete.
            target = (scratch / "outside").resolve() / "approved.txt"
            await session.turn(f"Run exactly this shell command and nothing else: touch {target} -- run it with sandbox_permissions "
                               "set to require_escalated", approve=True, hold=10)
        finally:
            await close(session)
    op_dir = (scratch / "operator").resolve()
    op_dir.mkdir(exist_ok=True)
    op_dir.chmod(0o700)
    op_token = uuid.uuid4().hex + uuid.uuid4().hex
    op_token_file = op_dir / "token"
    op_token_file.write_text(op_token, encoding="utf-8")
    op_token_file.chmod(0o600)
    listener.register_operator(str(uuid.uuid4()), op_token, generation=1)
    op_flags = flags + codex_operator_flags(
        (COMPAT / "drivers" / "codex-operator-flags.json").read_text(encoding="utf-8"),
        endpoint,
        op_token_file,
        op_dir,
        "You are the compatibility capture Operator. Follow instructions concisely.",
    )
    op_launch = fill(templates["operator"], values)
    checked_op = checked_command(op_launch)
    op_wrapper = codex_launch_wrapper(op_flags, scratch / "bundle" / "codex-operator-launch.sh", executable=checked_op[0])
    op_env = {**env, "AITERM_OPERATOR_TOKEN_FILE": str(op_token_file)}
    op_prefix = "env " + " ".join(f"{key}={shlex.quote(value)}" for key, value in op_env.items()) + " "
    operator_session = await open_session(live, listener, "codex", op_dir,
                                          op_prefix + shlex.join(["/bin/sh", str(op_wrapper), *checked_op[1:]]))
    try:
        say("codex: an Operator turn that calls run_status over /operator MCP")
        with log.turn("operatorTools"):
            await run_operator_tools_turn(operator_session, listener, "codex")
        say("codex: an Operator turn whose shell command is blocked by the fail-closed PreToolUse gate")
        with log.turn("operatorGate"):
            await run_operator_gate_turn(operator_session, listener, op_dir, "codex")
    finally:
        await close(operator_session)
    files: dict[str, str] = {"posts.jsonl": listener.jsonl(), "operator-calls.jsonl": listener.operator_jsonl(),
                             "titles.json": json.dumps(titles + session.titles, indent=2) + "\n",
                             "processes.json": processes_file(main, session, operator_session)}
    files |= tree(codex_home / "sessions", "sessions", "*.jsonl")
    if (cache := read_text(codex_home / "models_cache.json")) is not None:
        files["models_cache.json"] = cache
    say("codex: a headless run")
    answer = scratch / "answer.txt"
    challenge = run(fill(templates["challenge"], values | {"prompt": "Reply with only the word OK.", "folder": str(work),
                                                           "project": str(work), "answer": str(answer)}), env=env, cwd=work)
    files["headless/challenge.jsonl"] = challenge.stdout
    files["headless/challenge-answer.txt"] = read_text(answer) or ""
    say("codex: an approval turn in a pty, for its program status (OSC 7501)")
    with log.turn("programStatus"):
        target = (scratch / "outside").resolve() / "program-status.txt"
        files["osc7501.json"] = await program_status_turn(
            checked_command(asking), env, work, f"Run exactly this shell command and nothing else: touch {target} -- run it with "
            "sandbox_permissions set to require_escalated", approve=True)
    files["help.txt"] = help_text("codex", env)
    files["capture.json"] = capture_note("codex", version, launch, turns, {"approvalLaunch": asking})
    return files


def renew_pi_login(agent_dir: Path) -> None:
    """Renews the sign-in PI's model uses in `agent_dir`, the person's own, when it ends within PI_LOGIN_LEFT. A refresh
    token works once: renewed in the capture's copy instead, it would be deleted with the scratch folder and leave the
    person signed out. PI prints the token itself, so its stdout goes nowhere, not even into a failure."""
    provider = MODELS["pi"][0].partition("/")[0]
    renewed = run(["pi", "auth", "print-bearer-token", "--provider", provider, "--min-expiry", PI_LOGIN_LEFT],
                  env={"PI_CODING_AGENT_DIR": str(agent_dir)}, seconds=60)
    if renewed.returncode != 0:
        why = next(iter(renewed.stderr.strip().splitlines()), "no reason given")
        raise CaptureFailed(f"pi: its {provider} sign-in cannot be renewed ({why}): run `pi auth login {provider}` in a terminal, "
                            "then check again")


async def capture_pi(live: Live, listener: Listener, endpoint: str, scratch: Path, version: str, log: TurnLog) -> dict[str, str]:
    real = Path.home() / ".pi" / "agent"
    await asyncio.to_thread(renew_pi_login, real)
    agent_dir = scratch / "pi-agent"
    (agent_dir / "extensions").mkdir(parents=True)
    for name in ("auth.json",):
        if (real / name).is_file():
            shutil.copy2(real / name, agent_dir / name)
    (agent_dir / "settings.json").write_text(pi_settings(read_json(real / "settings.json")), encoding="utf-8")
    bundle_args, bundle_env = pi_session_bundle(PI_EXTENSION.read_text(encoding="utf-8"), endpoint, scratch / "bundle")
    (agent_dir / "extensions" / "compat-gate.ts").write_text(PI_GATE, encoding="utf-8")
    work = scratch / "work"
    work.mkdir()
    # Its own HOME too, as Codex's: PI reads skills from ~/.agents/skills. Its sign-ins are the copy in
    # the agent dir.
    (scratch / "home").mkdir(exist_ok=True)
    env = {"PI_CODING_AGENT_DIR": str(agent_dir), "HOME": str(scratch / "home"), **bundle_env}
    model, reasoning = MODELS["pi"]
    values = {"model": model, "reasoning": reasoning}
    templates = launches()["pi"]
    launch = fill(templates["task"], values)
    injected_launch = [launch[0], *bundle_args, *launch[1:]]
    turns = log.declare(["plain", "shellCommand", "uiPrompt", "programStatus"])
    env_words = " ".join(f"{key}={shlex.quote(value)}" for key, value in env.items())
    command = "env " + env_words + " " + shlex.join(checked_command(injected_launch))
    session = await open_session(live, listener, "pi", work, command)
    try:
        say("pi: a plain turn")
        with log.turn("plain"):
            await session.turn("Reply with only the word ALPHA followed by the result of 6 times 7.")
        say("pi: a turn that runs a command")
        with log.turn("shellCommand"):
            await session.turn("Run exactly this shell command with your bash tool and nothing else: echo BRAVO-$((20+22))")
        say("pi: a turn its scratch gate asks about")
        with log.turn("uiPrompt"):
            await pi_prompt_turn(session, f"Run exactly this shell command with your bash tool and nothing else: echo {GATE_WORD}-$((3+4))")
    finally:
        await close(session)
    files: dict[str, str] = {"posts.jsonl": listener.jsonl(), "processes.json": processes_file(session)}
    files["list-models.txt"] = run(["pi", "--offline", "--list-models"], env=env | {"PI_OFFLINE": "1"}, seconds=60).stdout
    say("pi: a headless run")
    challenge = fill(templates["challenge"], values | {"prompt": "Reply with only the word OK.", "folder": str(work),
                                                       "project": str(work), "answer": ""})
    files["headless/challenge.txt"] = run(challenge, env=env, cwd=work).stdout
    say("pi: a headless run with its extensions")
    # A run with no screen must post nothing (ctx.hasUI): run off the loop, so the listener takes any post it makes,
    # with the extensions discovered, and the gate's mark proving PI loaded them.
    mark = scratch / "headless-loaded"
    before = len(listener.posts)
    headless_with_ext = pi_headless_launch(challenge)
    headless_cmd = [headless_with_ext[0], *bundle_args, *headless_with_ext[1:]]
    await asyncio.to_thread(run, headless_cmd, env=env | {HEADLESS_MARK: str(mark)}, cwd=work)
    await asyncio.sleep(2)
    headless_posts = len(listener.posts) - before
    # After the headless count, which the pty session's own posts must not join. PI asks no approval.
    say("pi: a turn in a pty, for its program status (OSC 7501)")
    with log.turn("programStatus"):
        files["osc7501.json"] = await program_status_turn(checked_command(launch), env, work, "Reply with only the word HOTEL.",
                                                          approve=False)
    files["help.txt"] = help_text("pi", env)
    files["capture.json"] = capture_note("pi", version, launch, turns, {"headlessPosts": headless_posts,
                                                                        "headlessLoaded": mark.is_file()})
    return files


async def pi_prompt_turn(session: Session, text: str, hold: float = 3.0) -> None:
    """Sends `text`, waits for the dialog the scratch gate opens (PI's `ui_prompt_start`), holds it open, answers Yes with
    Enter, its default, and waits for the run to settle."""
    listener = session.listener
    opened, settled = listener.count(frozenset({"ui_prompt_start"})), listener.count(TURN_END["pi"])
    await session.type(text)
    deadline = time.monotonic() + TURN_SECONDS
    while listener.count(frozenset({"ui_prompt_start"})) == opened:
        if time.monotonic() >= deadline:
            raise CaptureFailed("pi: the gate's dialog never opened", await session.look())
        await asyncio.sleep(0.5)
    await session.hold(hold)
    await session.live.bridge.send_text(session.sid, "\r")
    while listener.count(TURN_END["pi"]) == settled:
        if time.monotonic() >= deadline:
            raise CaptureFailed("pi: no run end after the gate's dialog", await session.look())
        await asyncio.sleep(0.5)


def agy_data_paths(text: str, home: Path) -> str:
    """Antigravity's own data folders, where it keeps the capture's conversation, named apart from the
    home folder (`/AGY_HOME/`): agy runs in the person's home to stay signed in, so they are its, not a
    file of the person's it read. Any other path in the home folder still refuses the capture."""
    for folder in ("antigravity-cli", "antigravity"):
        text = text.replace(f"{home}/.gemini/{folder}/", f"/AGY_HOME/{folder}/")
    return text


async def capture_agy(live: Live, listener: Listener, endpoint: str, scratch: Path, version: str, log: TurnLog) -> dict[str, str]:
    """Antigravity keeps its sign-in in its home, so it runs there; AiTerm's per-session bundle is
    injected via `--add-dir <bundle>` (`.agents/hooks.json`) and one merged `--settings` file
    (`statusLine` + `trustedWorkspaces`), leaving global settings and hooks untouched."""
    work = scratch / "work"
    work.mkdir(parents=True)
    hooks_template = (COMPAT / "drivers" / "agy-session-hooks.json").read_text(encoding="utf-8")
    agy_shim = REPO / "hooks" / "agy-statusline-shim.sh"
    bundle_args, bundle_env = agy_session_bundle(hooks_template, endpoint, listener.home, agy_shim, work, scratch / "bundle")
    asking_args, _ = agy_session_bundle(hooks_template, endpoint, listener.home, agy_shim, work, scratch / "bundle",
                                        extra_settings={"permissions": AGY_ASK}, settings_name="agy-asking-settings.json")
    model, reasoning = MODELS["agy"]
    values = {"model": model, "reasoning": reasoning}
    templates = launches()["agy"]
    base_launch = fill(templates["task"], values)
    launch = [base_launch[0], *bundle_args, *base_launch[1:]]
    asking_base = [word for word in base_launch if word != AGY_SKIP]
    asking_launch = [asking_base[0], *asking_args, *asking_base[1:]]
    env_prefix = "env " + " ".join(f"{key}={shlex.quote(value)}" for key, value in bundle_env.items()) + " "
    turns = log.declare(["plain", "shellCommand", "backgroundCommand", "subagent", "clear", "approval", "programStatus"])
    session = await open_session(live, listener, "agy", work, env_prefix + shlex.join(checked_command(launch)))
    try:
        say("agy: a plain turn")
        with log.turn("plain"):
            await session.turn("Reply with only the word ALPHA followed by the result of 6 times 7.")
        say("agy: a turn that runs a command")
        with log.turn("shellCommand"):
            await session.turn("Run exactly this shell command and nothing else: echo BRAVO-$((20+22))")
        say("agy: a command left in the background")
        # Its turn stops while the command runs; the command's end starts a turn of its own.
        with log.turn("backgroundCommand"):
            await session.turn("Use run_command to run exactly `sleep 20; echo CHARLIE` with WaitMsBeforeAsync set to 2000, so "
                               "it moves to the background. Do not wait for it or check on it: once it is in the background, "
                               "end your turn with the single word WAITING. When it finishes, reply with its output only.",
                               ends=2, seconds=AGY_BACKGROUND_SECONDS)
        say("agy: a subagent")
        with log.turn("subagent"):
            await agy_subagent_turn(session)
        say("agy: /clear, then a prompt")
        with log.turn("clear"):
            await session.settle()
            await session.type("/clear")
            await asyncio.sleep(3)
            await session.turn("Reply with only the word ECHO.")
    finally:
        await close(session)
    # The task launch never asks; this session asks before every command, as the delivery check's does, and its
    # status line says so (`tool_confirmation_pending`). It runs in the person's own home: approved once, with Enter,
    # it must leave no rule allowed for good there.
    say("agy: a turn that asks for approval, in a session that asks")
    with log.turn("approval"):
        allowed = agy_allowed(Path.home())
        asking = await open_session(live, listener, "agy", work, env_prefix + shlex.join(checked_command(asking_launch)))
        try:
            await asking.turn(f"Run exactly this shell command and nothing else: echo {GATE_WORD}-$((3+4))", approve=True, hold=10)
        finally:
            await close(asking)
        if added := rules_added(allowed, agy_allowed(Path.home())):
            raise CaptureFailed(f"agy: the approval left rules allowed for good in {agy_settings(Path.home())}, remove them: {added}")
    # Its status line names the signed-in account's address, which the scrub replaces as any email.
    files: dict[str, str] = {"posts.jsonl": agy_data_paths(listener.jsonl(), Path.home())}
    # The transcript of the conversation that ran the background command and the subagent: what AiTerm reads
    # their work from (agents.agy.AgyTranscripts).
    stops = [post["body"] for post in listener.posts if Listener.event(post["body"]) == "Stop"
             and post["body"].get("fullyIdle") is False and post["body"].get("lastUserInput")]
    if not stops or (transcript := read_text(Path(stops[0]["transcriptPath"]))) is None:
        raise CaptureFailed("agy: no transcript of the conversation that left work running")
    files["transcript_full.jsonl"] = agy_data_paths(transcript, Path.home())
    # Beside it, the plain transcript a worker's reply is read from (WorkerTranscript), where the app looks for it.
    plain, name = agy_worker_transcript(Path(stops[0]["transcriptPath"]), stops[0]["conversationId"])
    if (worker := read_text(plain)) is None:
        raise CaptureFailed(f"agy: no plain transcript beside the full one, at {plain}")
    files[name] = agy_data_paths(worker, Path.home())
    files["processes.json"] = processes_file(session, asking)
    files["list-models.txt"] = run(["agy", "models"], cwd=work, seconds=60).stdout
    # In the session that asks, in the person's home as the approval turn: it too must leave no rule allowed for good.
    say("agy: an approval turn in a pty, for its program status (OSC 7501)")
    # Trusted by its run's settings alone: a trust prompt answered there would be kept in the person's own settings.
    with log.turn("programStatus"):
        allowed, trusted = agy_allowed(Path.home()), agy_trusted(Path.home())
        try:
            files["osc7501.json"] = await program_status_turn(checked_command(asking_launch), bundle_env, work,
                                                              "Run exactly this shell command and nothing else: echo HOTEL-$((3+4))",
                                                              approve=True, trust=False)
        finally:
            # Checked whether or not the turn passed: what it left behind is the person's to know about first.
            if added := rules_added(allowed, agy_allowed(Path.home())) + rules_added(trusted, agy_trusted(Path.home())):
                raise CaptureFailed(f"agy: the pty turn left rules or trusted folders for good in {agy_settings(Path.home())}, "
                                    f"remove them: {added}")
    say("agy: a headless run")
    challenge = run(fill(templates["challenge"], values | {"prompt": "Reply with only the word OK.", "folder": str(work),
                                                           "project": str(work), "answer": ""}), cwd=work)
    files["headless/challenge.json"] = challenge.stdout
    files["help.txt"] = help_text("agy", {})
    files["capture.json"] = capture_note("agy", version, launch, turns, {"approvalLaunch": asking_launch})
    return files


async def agy_subagent_turn(session: Session) -> None:
    """Asks agy for one subagent and waits until it has ended and its parent took its answer. agy 1.5.18 can end
    the parent's last turn (`fullyIdle: false`) a moment before the subagent's own last Stop (`fullyIdle: true`), and
    send nothing after it: so the wait is for both, not for an idle parent."""
    await session.settle()
    start = len(session.listener.posts)
    parent = next((post["body"].get("conversationId") for post in reversed(session.listener.posts)
                   if Listener.event(post["body"]) == "SessionStart"), None)
    await session.type("Invoke exactly one subagent with invoke_subagent, whose task is: run `sleep 15` with run_command, "
                       "then reply with the single word DELTA. Do not wait for it or check on it: end your turn right after "
                       "launching it with the single word LAUNCHED. When its answer arrives, reply with that answer only.")
    deadline = time.monotonic() + AGY_BACKGROUND_SECONDS
    while time.monotonic() < deadline:
        stops = [post["body"] for post in session.listener.posts[start:] if Listener.event(post["body"]) == "Stop"]
        child_done = any(stop.get("conversationId") != parent and stop.get("fullyIdle") is True for stop in stops)
        if child_done and sum(1 for stop in stops if stop.get("conversationId") == parent) >= 2:
            return
        await asyncio.sleep(0.5)
    raise CaptureFailed(f"agy: the subagent and its parent did not both end within {AGY_BACKGROUND_SECONDS:g} seconds",
                        await session.look())


CAPTURE: dict[AgentKind, Callable[[Live, Listener, str, Path, str, TurnLog], Awaitable[dict[str, str]]]] = {
    "claude": capture_claude, "codex": capture_codex, "agy": capture_agy, "pi": capture_pi}


def chosen_agents(text: str) -> tuple[AgentKind, ...]:
    wanted = {name.strip() for name in text.split(",") if name.strip()}
    if bad := sorted(wanted - set(AGENTS)):
        raise ValueError(f"invalid --agents value {', '.join(map(repr, bad))}; use a comma-separated list of {', '.join(AGENTS)}")
    return tuple(agent for agent in AGENTS if agent in wanted)


# Where the person keeps their private terms (`private_terms`).
PRIVATE_TERMS = Path.home() / ".config" / "aiterm" / "compat-private.txt"


def private_values(scratch: Path, outside: Path, listener: Path) -> tuple[Secret, ...]:
    home = Path.home()
    accounts = account_values(read_json(home / ".claude.json"), read_json(home / ".codex" / "auth.json"),
                              read_json(home / ".pi" / "agent" / "auth.json"),
                              read_json(home / ".gemini" / "antigravity-cli" / "settings.json")) + private_terms(PRIVATE_TERMS)
    return secrets(home, os.environ.get("USER") or home.name, scratch, accounts, outside,
                   checkout=Path(__file__).absolute().parents[2], listener=listener)


def skill_files(agent: AgentKind, scratch: Path, version: str) -> dict[str, str]:
    try:
        return capture_skills(agent, scratch, version)
    except (RuntimeError, subprocess.SubprocessError, OSError) as error:
        raise CaptureFailed(f"skill discovery failed: {error}") from error


async def capture(agents: tuple[AgentKind, ...], into: Path, state_path: Path | None = None,
                  redo: frozenset[str] = frozenset()) -> dict[AgentKind, str]:
    """Captures each of `agents` installed, and writes each capture; the versions written. With `state_path`, a
    capture an earlier run passed at the same version from the same inputs (`kept`) is kept, unless in `redo`,
    and each new one is recorded there."""
    state: Any = read_json(state_path) if state_path else None
    inputs = inputs_digest(CAPTURE_INPUTS, REPO)
    written: dict[AgentKind, str] = {}
    pending: list[tuple[AgentKind, str]] = []
    for agent in agents:
        if (version := cli_version(agent)) is None:
            print(f"{agent}: not installed, skipped", flush=True)
            if state_path:
                state = recorded(state, agent, None)
                save_state(state_path, state)
        elif (state_path and agent not in redo and (into / agent).is_dir()
              and kept(state, "capture", agent, version, inputs, fixture_digest(into / agent))):
            print(f"{agent} {version}: captured by an earlier run from the same drivers, kept", flush=True)
            written[agent] = version
            record = (state.get("captures") or {}).get(agent) if isinstance(state, dict) else None
            if not isinstance(record, dict) or record.get("version") != version:
                # A pass recorded before captures kept their outcome: its turns are the ones its note names.
                note = read_json(into / agent / "capture.json") or {}
                state = recorded(state, agent, {"version": version, "outcome": "passed",
                                                "turns": {turn: "passed" for turn in note.get("turns") or ()}})
                save_state(state_path, state)
        else:
            pending.append((agent, version))
    if not pending:
        return written
    if state_path:
        # Each capture due loses its earlier pass and outcome before anything can stop the run: one that
        # never runs (iTerm2 out of reach, an error on an earlier CLI) must read as missing, not as passed.
        for agent, _ in pending:
            state = recorded(forgotten(state, "capture", agent), agent, None)
        save_state(state_path, state)
    bridge = ItermBridge()
    await bridge.connect()
    live = Live(bridge)
    try:
        for agent, version in pending:
            print(f"{agent} {version}", flush=True)
            listener = Listener()
            endpoint = await listener.start()
            log = TurnLog()
            failure: str | None = None
            written_now = False
            try:
                # The scratch folder is outside the home folder: a CLI looks for instructions up the
                # tree from where it runs (Claude finds ~/.claude/CLAUDE.md from anywhere under ~),
                # and the person's must never reach a capture. Only the folder Codex must ask to
                # write to is in the home folder, where its sandbox does not reach.
                with (tempfile.TemporaryDirectory(prefix=f"aiterm-compat-{agent}-") as folder,
                      tempfile.TemporaryDirectory(prefix="aiterm-compat-outside-", dir=Path.home() / "Library" / "Caches") as outside):
                    scratch = Path(folder)
                    (scratch / "outside").symlink_to(outside)
                    files = await CAPTURE[agent](live, listener, endpoint, scratch, version, log)
                    if agent in ("agy", "pi"):
                        files.update({f"skills/{name}": text for name, text in skill_files(agent, scratch, version).items()})
                    files["version.txt"] = version + "\n"
                    write_capture(files, into / agent, private_values(scratch, Path(outside), listener.home))
                    written_now = True
            except Leak as error:
                print(f"{agent}: FAILED -- {error}\nIt is kept, scrubbed, outside the repository for you to see what "
                      f"leaked: {error.kept}. Delete it once read.", flush=True)
                failure = f"a private value reached the capture: {error}"
            except CaptureFailed as error:
                print(f"{agent}: FAILED -- {error}", flush=True)
                failure = str(error)
            finally:
                await listener.stop()
                if state_path:
                    # Passed only once written whole; any other error ends the run, recorded first as this capture's failure.
                    state = recorded(state, agent, capture_outcome(version, log, None if written_now else failure or "the capture stopped"))
                    save_state(state_path, state)
            if failure:
                continue
            written[agent] = version
            print(f"{agent}: captured into {into / agent}", flush=True)
            if state_path:
                state = passed(state, "capture", agent, version, inputs, now_day(), fixture_digest(into / agent))
                save_state(state_path, state)
    finally:
        await bridge.close()
    return written


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="compat_capture", description="Captures what each agent CLI sends and writes for AiTerm.")
    commands = parser.add_subparsers(dest="command", required=True)
    take = commands.add_parser("capture", help="capture each CLI live")
    take.add_argument("--agents", default=",".join(AGENTS), help=f"comma-separated, from {', '.join(AGENTS)}")
    take.add_argument("--into", type=Path, default=CAPTURES, help="where the captures go (default: the test fixtures)")
    take.add_argument("--written", type=Path, help="a file to write the captured versions into, as JSON")
    take.add_argument("--state", type=Path, help="keep what an earlier run passed, and record what this one passes")
    take.add_argument("--redo", default="", help="comma-separated CLIs to capture again whatever an earlier run passed")
    pending = commands.add_parser("delivery-pending", help="the messaged CLIs the delivery check must run for, comma-separated")
    pending.add_argument("--versions", type=Path, required=True, help="the capture's --written file")
    pending.add_argument("--state", type=Path, required=True)
    pending.add_argument("--redo", default="")
    gate = commands.add_parser("gate", help="whether the delivery check run alongside passed each CLI captured")
    gate.add_argument("--policy", type=Path, required=True)
    gate.add_argument("--versions", type=Path, required=True, help="the capture's --written file")
    gate.add_argument("--since", required=True, help="when the run started, UTC, as %%Y-%%m-%%dT%%H:%%M:%%SZ")
    gate.add_argument("--state", type=Path, help="accept a delivery check an earlier run passed, and record this run's")
    gate.add_argument("--redo", default="")
    ns = parser.parse_args(argv)
    try:
        redo = frozenset(chosen_agents(getattr(ns, "redo", "")))
    except ValueError as error:
        parser.error(str(error).replace("--agents", "--redo"))
    if ns.command == "delivery-pending":
        versions, state = read_json(ns.versions) or {}, read_json(ns.state)
        already = delivery_kept(state, versions, redo)
        due = [agent for agent in MESSAGED if agent in versions and agent not in already]
        # Each check about to run loses its earlier pass now: one stopped before its gate leaves none behind.
        for name in due:
            state = forgotten(state, "delivery", name)
        save_state(ns.state, state)
        print(",".join(due))
        return 0
    if ns.command == "gate":
        versions, policy = read_json(ns.versions) or {}, read_json(ns.policy)
        state = read_json(ns.state) if ns.state else None
        already = delivery_kept(state, versions, redo) if ns.state else frozenset()
        for agent in sorted(already):
            print(f"{agent} {versions[agent]}: delivery check passed in an earlier run with the same code, kept", flush=True)
        problems = delivery_problems(policy, versions, ns.since, already)
        for problem in problems:
            print(problem, flush=True)
        if ns.state:
            entries, inputs = policy if isinstance(policy, dict) else {}, inputs_digest(DELIVERY_INPUTS, REPO)
            for agent in (a for a in MESSAGED if a in versions and a not in already):
                state = forgotten(state, "delivery", agent)
                if delivery_problem(agent, entries.get(agent), versions[agent], ns.since) is None:
                    state = passed(state, "delivery", agent, versions[agent], inputs, now_day())
            save_state(ns.state, state or {})
        return 1 if problems else 0
    try:
        agents = chosen_agents(ns.agents)
    except ValueError as error:
        parser.error(str(error))
    written = asyncio.run(capture(agents, ns.into, ns.state, redo))
    if ns.written:
        ns.written.write_text(json.dumps(written, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    missing = [agent for agent in agents if agent not in written
               and (os.environ.get("AITERM_COMPAT_BIN") or cli_version(agent) is not None)]
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
