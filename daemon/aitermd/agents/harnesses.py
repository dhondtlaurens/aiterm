"""Declarative harness metadata (`HARNESSES`), derived sets, and foreground-command classification.

Kept as a leaf module inside `agents/` (importing only `AgentKind` and `Harness` from `..models`) while
`agents/__init__.py` stays empty of eager imports, so `usage`, `screens`, `sessions`, and `process_agents`
can import this table without pulling in the adapter modules (`agents.registry`).
"""
from __future__ import annotations

import os
import shlex

from ..models import AgentKind, Harness

CLAUDE_TRUST_PROMPT = ("Yes, I trust this folder", "Do you trust the files in this folder?")
# PI 1.6's project-trust select (core/project-trust.js, formatProjectTrustPrompt): its title, and the
# line under the folder that says what trusting allows.
PI_TRUST_PROMPT = ("Trust project folder?", "This allows pi to load .pi settings and resources")
# Antigravity CLI 1.5.18's folder-trust select: its question, and the line under it.
AGY_TRUST_PROMPT = ("Do you trust the contents of this project?",
                    "Antigravity CLI requires permission to read, edit, and execute files here.")

HARNESSES: tuple[Harness, ...] = (
    # HTTP hooks and a session file.
    Harness("claude", "/hook/claude", placement="pid_file", support="full",
            statusline_route="/statusline", reports_usage=True, usage_from_process_copies=True,
            # 2.1.299's option, and the dialog's question before it.
            trust_prompt=CLAUDE_TRUST_PROMPT,
            permission_prompt=("Do you want to proceed?",),
            menu_prompt=("Enter to select", "Esc to cancel", "enter to select · esc to cancel"),
            pending_answer=("Send or clear your message to answer",),
            # The trust dialog, by the same words as `trust_prompt`.
            startup_prompt=CLAUDE_TRUST_PROMPT,
            input_box=("❯",), faint_placeholder=True, numbered_menus=True,
            transcript_view=("Showing detailed transcript · ctrl+o to toggle",)),
    # `Stop` over MCP; the other hooks are spawned curl.
    Harness("codex", "/hook/codex", support="full", reports_usage=True,
            permission_prompt=("Would you like to run the following command?",),
            # 0.163's dialogs end on "enter confirm · esc skip" (its review of untrusted hooks) or
            # "enter select · esc back" (its /model picker).
            menu_prompt=("Press enter to confirm or esc to cancel", "enter confirm ·", "enter select ·"),
            # The update dialog by its own options: the idle banner also says "Update available".
            startup_prompt=("Trust this folder?", "Skip until next version", "Update now"),
            update_prompt=("Update now", "Skip until next version"),
            input_box=("›",), faint_placeholder=True),
    # Command hooks in its hooks.json, and a status-line shim whose `agent_state` checks them. Its
    # folder-trust dialog comes before any hook loads, as PI's does.
    Harness("agy", "/hook/agy", support="full", statusline_route="/statusline/agy", reports_usage=True,
            trust_prompt=AGY_TRUST_PROMPT,
            # 1.5.18's approval, its trust dialog, and the footer every one of its selection lists draws.
            permission_prompt=("Requesting permission for:", "Run this command?"),
            startup_prompt=AGY_TRUST_PROMPT, menu_prompt=("↑/↓ Navigate",),
            # Its input sits in a ruled frame and its lists number their options under the same arrow, as Claude's do.
            input_box=(">",), numbered_menus=True),
    # An in-process extension. Its folder-trust dialog comes before the extension's first post, so
    # the screen is the only sign of it, as for Claude. Its npm and Homebrew executable is a Node script.
    Harness("pi", "/hook/pi", trust_prompt=PI_TRUST_PROMPT, runs_under=("node", "nodejs")),
)

HARNESS_BY_AGENT: dict[AgentKind, Harness] = {h.agent: h for h in HARNESSES}
AGENT_BINARIES: frozenset[AgentKind] = frozenset(HARNESS_BY_AGENT)
USAGE_VENDORS: tuple[AgentKind, ...] = tuple(h.agent for h in HARNESSES if h.reports_usage)
# The vendors whose processes each report their own copy of the account's limits (`Harness.usage_from_process_copies`).
PROCESS_COPY_USAGE_VENDORS: frozenset[AgentKind] = frozenset(h.agent for h in HARNESSES if h.usage_from_process_copies)
# The agents with full support: AiTerm types into them and the Operator gives them tasks.
FULL_SUPPORT: tuple[AgentKind, ...] = tuple(h.agent for h in HARNESSES if h.support == "full")
# The CLIs whose screen AiTerm can read (an input-box marker): the delivery check drives these, the
# compat check gates them on it, and a pass is what an agent needs before it can have full support.
MESSAGING_CHECKED: tuple[AgentKind, ...] = tuple(h.agent for h in HARNESSES if h.input_box)


def classify_agent(command_line: str | None) -> AgentKind:
    if not command_line:
        return "shell"
    try:
        argv = shlex.split(command_line)
    except (ValueError, IndexError):
        argv = command_line.split()
    first = argv[0] if argv else ""
    # Case-folded: an agent CLI owns its process title, and Claude Code's argv[0] is
    # "Claude" as often as "claude" (both observed live, side by side, on 2.1.274). A
    # case-sensitive match classified half of the real Claude sessions as a plain shell.
    name = os.path.basename(first).casefold()
    if name in AGENT_BINARIES:
        return name
    # A CLI whose executable is a script: after its shebang (`#!/usr/bin/env node`) is resolved, iTerm
    # reports the real foreground command as `.../node .../<agent>`, not as `<agent>`. Match that exact
    # script basename only; an arbitrary interpreter process remains a shell session.
    script = os.path.basename(argv[1]).casefold() if len(argv) > 1 else None
    for harness in HARNESSES:
        if name in harness.runs_under and script == harness.agent:
            return harness.agent
    return "shell"
