"""The parts of reading a hook post that Claude Code and Codex share: both name their events alike
(`hook_event_name`) and send the same fields for the events both have."""
from __future__ import annotations

from typing import Any

from ..events import NeedsInputKind, SessionReason, TurnStart
from ..models import Transition
from ..text import nonempty_string

SIMPLE_EVENTS: dict[str, Transition] = {"UserPromptSubmit": "working", "Stop": "done", "PermissionRequest": "needsInput"}
# What a needs-input event waits on.
NEEDS: dict[str, NeedsInputKind] = {"PermissionRequest": "permission"}
# A SessionStart's `source`, as the reason AiTerm gives it: anything else starts a new conversation.
_REASONS: dict[str, SessionReason] = {"resume": "resume", "clear": "clear", "compact": "compact"}


def subagent_event(name: str, p: dict[str, Any]) -> tuple[Transition, str] | None:
    """A Claude or Codex SubagentStart or SubagentStop, with the child's agent id; None without one."""
    child = nonempty_string(p.get("agent_id"))
    return ("subagentStart" if name == "SubagentStart" else "subagentStop", child) if child else None


def session_start(p: dict[str, Any]) -> tuple[Transition | None, SessionReason]:
    """A Claude or Codex SessionStart begins a new conversation -- except after a compaction,
    which each reports as `source: "compact"` in the middle of a turn whose background subagents may
    still be running. That one carries only metadata: resetting the turn there would end it early."""
    source = p.get("source")
    reason = _REASONS.get(source, "new") if isinstance(source, str) else "new"
    return (None if reason == "compact" else "sessionStart"), reason


def submitted_prompt(name: str, p: dict[str, Any]) -> str | None:
    """The prompt a UserPromptSubmit submitted; None for any other event."""
    return nonempty_string(p.get("prompt")) if name == "UserPromptSubmit" else None


# How a prompt the harness submits itself begins: a background job's or a teammate's notice, a subagent's hand-back.
_NOTICES = ("<task-notification>", "<agent-message", "<teammate-message", "<subagent_notification>")


def turn_start(prompt: str | None) -> TurnStart:
    """What a UserPromptSubmit says began its turn."""
    if prompt is not None and prompt.lstrip().startswith(_NOTICES):
        return TurnStart("continued")
    return TurnStart("prompt", prompt)


def simple_event(name: str, p: dict[str, Any]) -> dict[str, Any]:
    """A SIMPLE_EVENTS event as the AiTerm event's fields: its kind, and what it says beside: a UserPromptSubmit
    submitted a prompt, a PermissionRequest waits on a permission, a Stop is the agent's own end of its turn."""
    kind = SIMPLE_EVENTS[name]
    return {"kind": kind, "prompt": submitted_prompt(name, p), "submitted": name == "UserPromptSubmit",
            "turn": turn_start(submitted_prompt(name, p)) if name == "UserPromptSubmit" else None,
            "needs": NEEDS.get(name), "outcome": "done" if kind == "done" else None, "explicit": kind == "done"}
