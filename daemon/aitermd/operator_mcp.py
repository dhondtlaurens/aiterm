"""The Operator's MCP server: the session token that opens it, the tools it
serves, and the `/operator` route that forwards every tool call to the app."""
from __future__ import annotations

import asyncio
import itertools
import uuid
import json
import logging
from collections.abc import Awaitable, Callable
from pathlib import Path
from typing import Any

from . import delivery, mcp, protocol
from .models import support_dir
from .operator_session import OperatorSessionTokens
from .rpc_params import optional_param, param
from .rpc_server import RpcError

log = logging.getLogger(__name__)
# What the operator is told when its call cannot reach the app: its brief says to wait.
NOT_OPEN = "AiTerm isn't open"
NOT_ANSWERING = "AiTerm isn't answering"
# The Operator's folder outside the projects: brief.md, mcp.json and `token`.
SINGLE_ROOT = support_dir() / "operators" / "operator"
# A Operator's token: the app's 32 random bytes, as hex.
SIGNAL_TOOLS: tuple[dict[str, Any], ...] = tuple(json.loads(Path(__file__).with_name("signal_tools.json").read_text()))
SIGNAL_TOOL_NAMES = frozenset(tool["name"] for tool in SIGNAL_TOOLS)


def _gate_denied(why: str) -> str:
    return json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                              "permissionDecisionReason": why}})


class ToolError(Exception):
    """A tool call that failed, with what the operator is told: answered as a tool result with
    isError, as MCP has a tool's own failures, never as a protocol error."""


class OperatorRoute:
    """The operator's MCP server, on the hook server's /operator route: MCP's streamable
    HTTP transport answered with plain JSON, one POST per message, as the Codex hook MCP is. A request
    opens only with a registered Operator's token, sent as `Authorization: Bearer <token>`, which names the
    session; anything else is a 401. Every tool call is forwarded to the app, the owner of the Operator
    session and tasks (`ask_app`). The app checks the arguments against the session named by the token."""

    def __init__(self, broadcast: Callable[[str, Any], Awaitable[None]], client_count: Callable[[], int],
                 session_tokens: OperatorSessionTokens | None = None):
        self.broadcast, self.client_count = broadcast, client_count
        self.session_tokens = session_tokens if session_tokens is not None else OperatorSessionTokens()
        # The tool calls waiting for the app's answer, by the request id the event carried. Ids are
        # unique across route lifetimes; an answer from before a restart finds nothing and is dropped.
        self._pending: dict[str, asyncio.Future[dict[str, Any]]] = {}
        self._ids = itertools.count(1)
        self._prefix = uuid.uuid4().hex

    async def serve(self, method: str, headers: dict[str, str], body: bytes) -> tuple[int, str]:
        token = mcp.bearer(headers.get("authorization", ""))
        owner = self.session_tokens.owner_for(token) if token else None
        if owner is None:
            return 401, json.dumps({"error": "a registered Operator token is required"})
        operator_id, generation = owner
        if method != "POST":
            # No stream from the server: each answer is the reply to its own POST.
            return 405, ""
        async def call(request: dict[str, Any]) -> dict[str, Any]:
            return await self._call(operator_id, request.get("id"), request.get("params"), generation=generation)

        async def listed() -> None:
            # Best effort: the app waits at most OperatorTiming.toolsConnectWait without it, and the list is answered anyway.
            try:
                await self.broadcast(protocol.OPERATOR_CONNECTED, {"operatorId": operator_id, "generation": generation})
            except Exception:
                log.exception("could not tell the app the Operator's tools connected")

        return await mcp.serve(body, SIGNAL_TOOLS, "aiterm", call, listed=listed)

    async def _call(self, operator_id: str, request_id: Any, params: Any, generation: int) -> dict[str, Any]:
        tool = params.get("name") if isinstance(params, dict) else None
        arguments = params.get("arguments") if isinstance(params, dict) else None
        if arguments is None:
            arguments = {}
        names = SIGNAL_TOOL_NAMES
        if not isinstance(tool, str) or tool not in names or not isinstance(arguments, dict):
            return mcp.error(request_id, -32602, f"no such tool, or arguments that are not an object: {tool}")
        try:
            timeout = delivery.ASK_ORACLE_TIMEOUT if tool == "ask_oracle" else None
            result = await self.ask_app(operator_id, tool, arguments, generation=generation, timeout=timeout)
        except ToolError as exc:
            return mcp.answer(request_id, mcp.tool_result(str(exc), is_error=True))
        return mcp.answer(request_id, mcp.tool_result(result))

    async def ask_app(self, operator_id: str, tool: str, arguments: dict[str, Any],
                      generation: int, timeout: float | None = None) -> dict[str, Any]:
        """The app's answer to one tool call: broadcast as `operator.request` and awaited until its
        `operator.reply`, for `timeout` at most (OPERATOR_REQUEST_TIMEOUT unless given). Raises ToolError with what the
        operator is told: the app's own error, NOT_OPEN with no app attached, NOT_ANSWERING after the
        timeout -- after which the app may still have acted, which every mutating tool's key makes
        safe to repeat."""
        if not self.session_tokens.owns(operator_id, generation):
            raise ToolError("This Operator session was revoked.")
        if self.client_count() == 0:
            raise ToolError(NOT_OPEN)
        request_id = f"op-{self._prefix}-{next(self._ids)}"
        answer: asyncio.Future[dict[str, Any]] = asyncio.get_running_loop().create_future()
        self._pending[request_id] = answer
        try:
            payload: dict[str, Any] = {"requestId": request_id, "operatorId": operator_id, "tool": tool, "arguments": arguments,
                                       "generation": generation}
            async with asyncio.timeout(delivery.OPERATOR_REQUEST_TIMEOUT if timeout is None else timeout):
                await self.broadcast(protocol.OPERATOR_REQUEST, payload)
                result = await answer
                if not self.session_tokens.owns(operator_id, generation):
                    raise ToolError("This Operator session was revoked.")
                return result
        except TimeoutError as exc:
            raise ToolError(NOT_ANSWERING) from exc
        finally:
            self._pending.pop(request_id, None)

    async def gate(self, method: str, headers: dict[str, str], body: bytes) -> tuple[int, str]:
        """The Operator's Claude Code `PreToolUse` hook on its Bash calls (/operator/gate): the command
        goes to the app as `gate_command` -- no MCP tool, so the Operator cannot call it -- and the
        app's allow or deny comes back as Claude's hook JSON, an allow with a rewrite carrying it as
        `updatedInput`. An unavailable or unreadable check denies this invocation; recovery needs
        a fresh check. Unexpected failures must also return a real denial rather than an HTTP error.
        Cancellation still propagates; the installed hook blocks transport failures and timeouts."""
        try:
            return await self._gate(method, headers, body)
        except Exception:
            log.exception("the Operator shell check failed")
            return 200, _gate_denied("The shell check failed. Retry this command after AiTerm recovers.")

    async def _gate(self, method: str, headers: dict[str, str], body: bytes) -> tuple[int, str]:
        token = mcp.bearer(headers.get("authorization", ""))
        owner = self.session_tokens.owner_for(token) if token else None
        def revoked() -> bool:
            return self.session_tokens.owner_for(token) != owner if token else True
        if owner is None:
            return 200, _gate_denied("This Operator token is missing or revoked.")
        operator_id, generation = owner
        try:
            hook = json.loads(body or b"{}")
        except (ValueError, RecursionError):
            return 200, _gate_denied("The shell check needs a JSON hook body.")
        if not isinstance(hook, dict) or not isinstance(tool_input := hook.get("tool_input"), dict):
            return 200, _gate_denied("The shell check needs its exact command and directory.")
        command, directory, description = tool_input.get("command"), hook.get("cwd", ""), tool_input.get("description", "")
        if (not isinstance(command, str) or not command.strip() or not isinstance(directory, str) or not directory.strip()
                or not isinstance(description, str)):
            return 200, _gate_denied("The shell check needs its exact command and directory, with a text description if given.")
        try:
            answer = await self.ask_app(operator_id, "gate_command", {"command": command, "directory": directory,
                                                                 "description": description},
                                        timeout=delivery.GATE_TIMEOUT, generation=generation)
        except ToolError as exc:
            return 200, _gate_denied("This Operator token was revoked." if revoked() else
                                     f"The shell check could not finish: {exc}. Retry this command after AiTerm recovers.")
        if revoked():
            return 200, _gate_denied("This Operator token was revoked.")
        if not isinstance(answer, dict):
            return 200, _gate_denied("The app's shell decision was unreadable. Check this command again.")
        decision, reason, rewrite = answer.get("decision"), answer.get("reason"), answer.get("rewrite")
        if decision not in ("allow", "deny") or not isinstance(reason, str) or not (rewrite is None or isinstance(rewrite, str)):
            return 200, _gate_denied("The app's shell decision was unreadable. Check this command again.")
        output: dict[str, Any] = {"hookEventName": "PreToolUse", "permissionDecision": decision,
                                  "permissionDecisionReason": reason}
        if decision == "allow" and rewrite:
            output["updatedInput"] = {**tool_input, "command": rewrite}
        return 200, json.dumps({"hookSpecificOutput": output})

    # -- the app's half, over the socket ----------------------------------
    async def register(self, p: Any) -> dict[str, Any]:
        """operator.register: opens /operator to the Operator's token, in memory. The app sends it when a
        session starts, beside the token file it writes, which is what a restarted daemon reads."""
        operator_id, token = param(p, "operatorId", str), param(p, "token", str)
        try:
            generation = param(p, "generation", int)
            self.session_tokens.register(operator_id, generation, token)
        except ValueError as exc:
            raise RpcError(protocol.BAD_PARAMS, str(exc)) from exc
        return {}

    async def revoke(self, p: Any) -> dict[str, Any]:
        """operator.revoke: closes /operator to the Operator's token and
        deletes its token file, so no restart brings it back."""
        operator_id = param(p, "operatorId", str)
        try:
            self.session_tokens.revoke(operator_id, generation=param(p, "generation", int))
        except ValueError as exc:
            raise RpcError(protocol.BAD_PARAMS, str(exc)) from exc
        return {}

    async def reply(self, p: Any) -> dict[str, Any]:
        """operator.reply: the app's answer to an operator.request, its result or the error the
        operator is told. One nobody waits for any more -- timed out, or answered already -- is dropped."""
        request_id = param(p, "requestId", str)
        result, error = p.get("result"), optional_param(p, "error", str)
        if result is not None and not isinstance(result, (dict, list)):
            raise RpcError(protocol.BAD_PARAMS, "result must be an object or array")
        result = mcp.normalize_result(result)
        answer = self._pending.get(request_id)
        if answer is None or answer.done():
            log.info("dropped the app's reply to %s: nothing waits for it", request_id)
            return {}
        if error is not None:
            answer.set_exception(ToolError(error))
        else:
            answer.set_result(result if result is not None else {})
        return {}
