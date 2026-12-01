"""Reading an RPC request's parameters, and the failures every handler answers the same way."""
from __future__ import annotations
from collections.abc import Awaitable
from typing import Any, TypeVar

from . import protocol
from .iterm_port import ItermPort, ItermUnavailable, TargetNotOwned, TerminalOwner
from .iterm_port import SessionNotFound
from .models import Frame
from .rpc_server import RpcError

T = TypeVar("T")


def optional_param(p: Any, name: str, kind: type[T]) -> T | None:
    """An RPC parameter of one JSON type, or None when absent. A malformed request is the
    caller's error, `bad_params`, rather than a KeyError the server reports as `internal`."""
    if not isinstance(p, dict):
        raise RpcError(protocol.BAD_PARAMS, "params must be an object")
    value = p.get(name)
    if value is None:
        return None
    if not isinstance(value, kind) or (isinstance(value, bool) and kind is not bool):
        raise RpcError(protocol.BAD_PARAMS, f"{name} must be a {kind.__name__}")
    return value


def param(p: Any, name: str, kind: type[T]) -> T:
    if (value := optional_param(p, name, kind)) is None:
        raise RpcError(protocol.BAD_PARAMS, f"missing parameter: {name}")
    return value


def frame_param(p: Any) -> Frame:
    try:
        return Frame.from_json(param(p, "frame", dict))
    except (KeyError, TypeError, ValueError) as exc:
        raise RpcError(protocol.BAD_PARAMS, f"frame must have numeric x, y, w and h: {exc}") from exc


def require_iterm(iterm: ItermPort) -> None:
    if not iterm.is_connected():
        raise RpcError(protocol.ITERM_UNAVAILABLE, "iTerm2 is not connected")


def owner_param(p: Any) -> TerminalOwner:
    owner = param(p, "owner", dict)
    if set(owner) == {"taskId"} and isinstance(owner["taskId"], str) and owner["taskId"]:
        return TerminalOwner(task_id=owner["taskId"])
    if (set(owner) == {"projectId", "terminalId"}
            and all(isinstance(value, str) and value for value in owner.values())):
        return TerminalOwner(project_id=owner["projectId"], terminal_id=owner["terminalId"])
    raise RpcError(protocol.BAD_PARAMS, "owner must name one task or one project terminal")


def window_ids_param(p: Any) -> list[str]:
    one, many = optional_param(p, "windowId", str), optional_param(p, "windowIds", list)
    if one is not None and "windowIds" not in p and one:
        return [one]
    if ("windowId" not in p and many and all(isinstance(value, str) and value for value in many)
            and len(set(many)) == len(many)):
        return many
    raise RpcError(protocol.BAD_PARAMS, "name windowId or a nonempty distinct windowIds list")


async def guard(coro: Awaitable[T]) -> T:
    """An iTerm2 call's result, with an unknown window or session answered as `not_found` and a
    lost connection as `iterm_unavailable`."""
    try:
        return await coro
    except SessionNotFound as exc:
        raise RpcError(protocol.NOT_FOUND, f"no such window or session: {exc.args[0]}") from exc
    except TargetNotOwned as exc:
        raise RpcError(protocol.NOT_OWNED, str(exc)) from exc
    except ItermUnavailable as exc:
        raise RpcError(protocol.ITERM_UNAVAILABLE, str(exc)) from exc
