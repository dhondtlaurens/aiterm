"""Tokenless, parent-PID-authenticated MCP route (`/worker`) for Operator workers.

A worker's stdio MCP client (`hook_client.py mcp --route /worker`) connects over the private hook
socket with no secret token and no caller-supplied task or tab identifier. `HookServer` reads kernel
peer credentials (`rpc_auth.peer_identity`) from the accepted Unix socket, and `WorkerMcpRoute`
validates the peer UID and walks parent processes (`caller_identity.resolve_tab_caller`) to the
owning non-helper task tab before accepting a `worker_report` call and broadcasting `worker.report`
to attached AiTerm app clients.
"""
from __future__ import annotations

import hashlib
import itertools
import json
import logging
import os
from uuid import uuid4
from collections.abc import Awaitable, Callable
from typing import Any

from . import mcp, protocol
from .caller_identity import CallerIdentityError, resolve_tab_caller
from .models import SessionInfo
from .process_agents import Process, read_processes
from .rpc_auth import Caller
from .sessions import SessionRegistry

log = logging.getLogger(__name__)

NOT_OPEN = "AiTerm isn't open"
MAX_TEXT_BYTES = 16 << 10
MAX_CHOICES = 12
MAX_CHOICE_BYTES = 256
REPORT_KINDS = frozenset(("question", "summary"))
ALLOWED_ARGUMENTS = frozenset(("kind", "text", "choices"))

WORKER_TOOLS: tuple[dict[str, Any], ...] = (
    {
        "name": "worker_report",
        "description": (
            "Report a structured question (when you need a decision before continuing) or a "
            "concise turn summary directly to AiTerm's Operator for your current task tab."
        ),
        "inputSchema": {
            "type": "object",
            "additionalProperties": False,
            "required": ["kind", "text"],
            "properties": {
                "kind": {
                    "type": "string",
                    "enum": ["question", "summary"],
                    "description": "Use 'question' when asking for a decision, or 'summary' for a turn update.",
                },
                "text": {
                    "type": "string",
                    "description": "Non-empty question or summary text (at most 16 KiB).",
                },
                "choices": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "Optional non-empty answer choices when kind is 'question'.",
                },
            },
        },
    },
)


def _validate_report(arguments: dict[str, Any]) -> tuple[str, str, list[str] | None]:
    if extra := sorted(set(arguments) - ALLOWED_ARGUMENTS):
        raise ValueError(f"unexpected arguments: {', '.join(extra)}")
    kind = arguments.get("kind")
    if not isinstance(kind, str) or kind not in REPORT_KINDS:
        raise ValueError("kind must be 'question' or 'summary'")
    raw_text = arguments.get("text")
    if not isinstance(raw_text, str):
        raise ValueError("text must be a string")
    text = raw_text.strip()
    if not text:
        raise ValueError("text must not be empty")
    if len(text.encode("utf-8")) > MAX_TEXT_BYTES:
        raise ValueError(f"text must be at most {MAX_TEXT_BYTES} bytes")
    raw_choices = arguments.get("choices")
    choices: list[str] | None = None
    if raw_choices is not None:
        if kind != "question":
            raise ValueError("choices is only allowed when kind is 'question'")
        if not isinstance(raw_choices, list):
            raise ValueError("choices must be an array of strings")
        if len(raw_choices) > MAX_CHOICES:
            raise ValueError(f"choices must have at most {MAX_CHOICES} items")
        cleaned: list[str] = []
        for item in raw_choices:
            if not isinstance(item, str):
                raise ValueError("every choice must be a string")
            trimmed = item.strip()
            if not trimmed:
                raise ValueError("choices must not contain empty strings")
            if len(trimmed.encode("utf-8")) > MAX_CHOICE_BYTES:
                raise ValueError(f"each choice must be at most {MAX_CHOICE_BYTES} bytes")
            cleaned.append(trimmed)
        choices = cleaned or None
    return kind, text, choices


def _fingerprint(report_id: str, session: SessionInfo, kind: str, text: str, choices: list[str] | None) -> str:
    canonical = json.dumps(
        [report_id, session.session_id, session.conversation_id or "", kind, text, choices or []],
        separators=(",", ":"),
        ensure_ascii=False,
    ).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


class WorkerMcpRoute:
    """Stateless Streamable HTTP MCP route on `/worker`, authorized solely via kernel peer PID."""

    def __init__(
        self,
        registry: SessionRegistry,
        broadcast: Callable[[str, Any], Awaitable[None]],
        client_count: Callable[[], int],
        *,
        tick: Callable[[], Awaitable[None]] | None = None,
        processes: Callable[[], list[Process]] = read_processes,
    ):
        self.registry = registry
        self.broadcast = broadcast
        self.client_count = client_count
        self.tick = tick
        self.processes = processes
        self._ids = itertools.count(1)
        self._prefix = uuid4().hex

    async def _resolve(self, caller: Caller) -> tuple[SessionInfo, str]:
        try:
            return await resolve_tab_caller(caller, self.registry, self.processes, from_helper_tab=False)
        except CallerIdentityError:
            if self.tick is None or caller.uid != os.geteuid() or caller.pid <= 1:
                raise
            try:
                await self.tick()
            except Exception:
                log.exception("tick failed while resolving /worker caller")
            return await resolve_tab_caller(caller, self.registry, self.processes, from_helper_tab=False)

    async def serve(
        self,
        method: str,
        headers: dict[str, str],
        body: bytes,
        caller: Caller | None = None,
    ) -> tuple[int, str]:
        if caller is None:
            return 403, json.dumps({"error": "caller identity is unavailable"})
        if headers.get("authorization"):
            return 403, json.dumps({"error": "the worker route does not accept credentials"})
        if method != "POST":
            return 405, ""
        try:
            session, task_id = await self._resolve(caller)
        except CallerIdentityError as exc:
            return 403, json.dumps({"error": str(exc)})

        async def call(request: dict[str, Any]) -> dict[str, Any]:
            return await self._call(session, task_id, request.get("id"), request.get("params"))

        return await mcp.serve(body, WORKER_TOOLS, "aiterm-worker", call)

    async def _call(self, session: SessionInfo, task_id: str, request_id: Any, params: Any) -> dict[str, Any]:
        tool = params.get("name") if isinstance(params, dict) else None
        arguments = params.get("arguments") if isinstance(params, dict) else None
        if arguments is None:
            arguments = {}
        if tool != "worker_report" or not isinstance(arguments, dict):
            return mcp.error(request_id, -32602, f"no such tool, or arguments that are not an object: {tool}")
        try:
            kind, text, choices = _validate_report(arguments)
        except ValueError as exc:
            return mcp.error(request_id, -32602, str(exc))
        if self.client_count() == 0:
            return mcp.answer(request_id, mcp.tool_result(NOT_OPEN, is_error=True))
        report_id = f"wr-{self._prefix}-{next(self._ids)}"
        payload: dict[str, Any] = {
            "reportId": report_id,
            "sessionId": session.session_id,
            "taskId": task_id,
            "tabKey": session.tab_key,
            "conversationId": session.conversation_id,
            "kind": kind,
            "text": text,
            "choices": choices,
            "fingerprint": _fingerprint(report_id, session, kind, text, choices),
        }
        await self.broadcast(protocol.WORKER_REPORT, payload)
        return mcp.answer(request_id, mcp.tool_result({"ok": True, "recorded": True}))
