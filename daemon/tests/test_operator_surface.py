# daemon/tests/test_operator_surface.py
"""The operator's tool calls end to end: over HTTP to /operator, as an operator.request event to the
attached app, and back with its operator.reply."""
import asyncio

import pytest

from aitermd.agents.harnesses import FULL_SUPPORT
from tests.conftest import app_connection
from tests.conftest import operator_post, read_until, send, wait_until

TOKEN = "f" * 64


@pytest.fixture
async def app(make_service):
    """A started service with an app attached: the service and the app's end of the socket."""
    svc = make_service()
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    yield svc, r, w
    w.close()


async def register(r, w, request_id=1, operator_id="E7A1C0DE-0000-4000-8000-000000000042", token=TOKEN):
    await send(w, request_id, "operator.register", {"operatorId": operator_id, "generation": 1, "token": token})
    return await read_until(r, lambda m: m.get("id") == request_id)


def tool_call(name, arguments, request_id=1):
    return {"jsonrpc": "2.0", "id": request_id, "method": "tools/call", "params": {"name": name, "arguments": arguments}}


@pytest.mark.parametrize("name", ["choose_agent", "open_tab", "resume_task"])
async def test_every_signal_worker_is_advertised_and_its_row_reaches_the_app(app, name):
    svc, r, w = app
    await register(r, w)
    _, reply = await operator_post(svc.hooks.socket_path, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, token=TOKEN)
    tool = next(tool for tool in reply["result"]["tools"] if tool["name"] == name)
    assert tool["inputSchema"]["properties"]["agent"]["enum"] == list(FULL_SUPPORT)

    args = {"agent": "agy", "model": "gemini-4-neon", "reasoning": "high",
            "task": "task", "stage": 1, "ownership": 0, "key": "test"}
    if name == "choose_agent":
        args["reason"] = "Use the signal’s Antigravity row."
    elif name == "open_tab":
        args.update(prompt="Review.", why="Check the work.")
    calling = asyncio.create_task(operator_post(svc.hooks.socket_path, tool_call(name, args), token=TOKEN))
    request = (await read_until(r, lambda m: m.get("event") == "operator.request"))["payload"]
    assert request["tool"] == name and request["arguments"] == args
    await send(w, 2, "operator.reply", {"requestId": request["requestId"], "result": {"ok": True}, "error": None})
    assert (await calling)[1]["result"]["structuredContent"] == {"ok": True}


async def test_a_tool_call_reaches_the_app_and_its_reply_reaches_the_operator(app):
    svc, r, w = app
    assert (await register(r, w))["result"] == {}
    calling = asyncio.create_task(operator_post(svc.hooks.socket_path, tool_call("run_status", {}), token=TOKEN))
    request = (await read_until(r, lambda m: m.get("event") == "operator.request"))["payload"]
    assert request["requestId"].startswith("op-") and request["requestId"].endswith("-1")
    assert {k: v for k, v in request.items() if k != "requestId"} == {
        "operatorId": "E7A1C0DE-0000-4000-8000-000000000042", "tool": "run_status", "generation": 1, "arguments": {}}
    await send(w, 2, "operator.reply", {"requestId": request["requestId"], "result": {"revision": 4}, "error": None})
    assert (await read_until(r, lambda m: m.get("id") == 2))["result"] == {}
    status, reply = await calling
    assert status == 200 and reply["result"]["structuredContent"] == {"revision": 4}


async def test_a_revoked_run_is_shut_out(app):
    svc, r, w = app
    await register(r, w)
    await send(w, 2, "operator.revoke", {"operatorId": "E7A1C0DE-0000-4000-8000-000000000042", "generation": 1})
    assert (await read_until(r, lambda m: m.get("id") == 2))["result"] == {}
    assert (await operator_post(svc.hooks.socket_path, tool_call("run_status", {}), token=TOKEN))[0] == 401


async def test_with_the_app_gone_the_operator_is_told_aiterm_isnt_open(make_service):
    svc = make_service()
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    await register(r, w)
    w.close()
    await wait_until(lambda: svc.rpc.client_count == 0)
    status, reply = await operator_post(svc.hooks.socket_path, tool_call("run_status", {}), token=TOKEN)
    assert status == 200 and reply["result"] == {"content": [{"type": "text", "text": "AiTerm isn't open"}], "isError": True}


async def test_the_operator_route_still_needs_the_hook_marker(app):
    svc, r, w = app
    await register(r, w)
    assert (await operator_post(svc.hooks.socket_path, tool_call("run_status", {}), token=TOKEN, hook=False))[0] == 404


# -- the PreToolUse gate on /operator/gate --------------------------------------------------------

GATE = "/operator/gate"


def pre_tool_use(command="rm -rf build", cwd="/work/repo", description="Clean up"):
    """Claude's PreToolUse body for one Bash call."""
    return {"hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": cwd,
            "tool_input": {"command": command, "description": description}}


def hook_output(decision, reason, **extra):
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision,
                                   "permissionDecisionReason": reason, **extra}}


async def answer_gate(r, w, result, request_id=2):
    """The app's end: the gate request it sees, answered with `result`."""
    request = (await read_until(r, lambda m: m.get("event") == "operator.request"))["payload"]
    await send(w, request_id, "operator.reply", {"requestId": request["requestId"], "result": result, "error": None})
    return request


async def test_the_gate_relays_the_command_and_answers_claude(app):
    svc, r, w = app
    await register(r, w)
    gating = asyncio.create_task(operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE))
    request = await answer_gate(r, w, {"decision": "deny", "reason": "r", "rewrite": None})
    assert request["tool"] == "gate_command" and request["operatorId"] == "E7A1C0DE-0000-4000-8000-000000000042"
    assert request["arguments"] == {"command": "rm -rf build", "directory": "/work/repo", "description": "Clean up"}
    assert await gating == (200, hook_output("deny", "r"))


async def test_a_rewrite_becomes_updated_input(app):
    svc, r, w = app
    await register(r, w)
    gating = asyncio.create_task(operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE))
    await answer_gate(r, w, {"decision": "allow", "reason": "narrowed", "rewrite": "rm -rf build/tmp"})
    assert await gating == (200, hook_output("allow", "narrowed", updatedInput={"command": "rm -rf build/tmp", "description": "Clean up"}))


async def test_an_allow_without_a_rewrite_leaves_the_input_alone(app):
    svc, r, w = app
    await register(r, w)
    gating = asyncio.create_task(operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE))
    await answer_gate(r, w, {"decision": "allow", "reason": "fine"})
    assert await gating == (200, hook_output("allow", "fine"))


def assert_gate_denied(reply):
    output = reply["hookSpecificOutput"]
    assert output["hookEventName"] == "PreToolUse" and output["permissionDecision"] == "deny"
    assert output["permissionDecisionReason"] and "updatedInput" not in output


async def test_the_gate_denies_when_aiterm_is_closed(make_service):
    svc = make_service()
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    await register(r, w)
    w.close()
    await wait_until(lambda: svc.rpc.client_count == 0)
    status, reply = await operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE)
    assert status == 200
    assert_gate_denied(reply)
    r, w = await app_connection(svc.rpc.path)
    try:
        await register(r, w, request_id=2)
        checking = asyncio.create_task(operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE))
        await answer_gate(r, w, {"decision": "allow", "reason": "A fresh check."}, request_id=3)
        assert await checking == (200, hook_output("allow", "A fresh check."))
    finally:
        w.close()
        await w.wait_closed()


async def test_an_unexpected_gate_exception_is_a_real_http_denial(app, monkeypatch):
    svc, r, w = app
    await register(r, w)
    async def broken_broadcast(_event, _payload):
        raise ValueError("synthetic forwarding failure")
    monkeypatch.setattr(svc.operators, "broadcast", broken_broadcast)
    status, reply = await operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE)
    assert status == 200
    assert_gate_denied(reply)
    assert not svc.operators._pending


async def test_the_gate_denies_on_timeout(app, monkeypatch):
    from aitermd import delivery
    monkeypatch.setattr(delivery, "GATE_TIMEOUT", 0.01)
    svc, r, w = app
    await register(r, w)
    status, reply = await operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE)
    assert status == 200
    assert_gate_denied(reply)


async def test_the_gate_denies_a_missing_or_revoked_token(app):
    svc, r, w = app
    await register(r, w)
    for token in ("e" * 64, None):
        status, reply = await operator_post(svc.hooks.socket_path, pre_tool_use(), token=token, path=GATE)
        assert status == 200
        assert reply["hookSpecificOutput"]["permissionDecision"] == "deny"


@pytest.mark.parametrize("body", [[], {"tool_input": "ls"}, {"tool_input": {}}, {"tool_input": {"command": 3}},
                                  {"tool_input": {"command": "ls"}, "cwd": 4},
                                  pre_tool_use(command=""), pre_tool_use(cwd=""), pre_tool_use(description=[])])
async def test_the_gate_denies_on_a_malformed_body(app, body, monkeypatch):
    from aitermd import delivery
    monkeypatch.setattr(delivery, "GATE_TIMEOUT", 0.01)
    svc, r, w = app
    await register(r, w)
    status, reply = await operator_post(svc.hooks.socket_path, body, token=TOKEN, path=GATE)
    assert status == 200
    assert_gate_denied(reply)


@pytest.mark.parametrize("answer", [{"decision": "maybe"}, {}, [], {"decision": "allow", "reason": 3},
                                     {"decision": "allow", "reason": "r", "rewrite": []}])
async def test_the_gate_denies_on_an_answer_it_cannot_read(app, answer):
    svc, r, w = app
    await register(r, w)
    gating = asyncio.create_task(operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE))
    await answer_gate(r, w, answer)
    status, reply = await gating
    assert status == 200
    assert_gate_denied(reply)


async def test_the_gate_denies_when_the_app_answers_with_an_error(app):
    svc, r, w = app
    await register(r, w)
    gating = asyncio.create_task(operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE))
    request = (await read_until(r, lambda m: m.get("event") == "operator.request"))["payload"]
    await send(w, 2, "operator.reply", {"requestId": request["requestId"], "result": None, "error": "no such Operator session"})
    status, reply = await gating
    assert status == 200
    assert_gate_denied(reply)


async def test_the_operator_cannot_call_the_gate_as_a_tool(app):
    svc, r, w = app
    await register(r, w)
    status, reply = await operator_post(svc.hooks.socket_path, tool_call("gate_command", {"command": "ls"}), token=TOKEN)
    assert status == 200 and reply["error"]["code"] == -32602


async def test_single_operator_authority_runs_through_http_and_the_app_socket(app):
    svc, r, w = app
    operator = "E7A1C0DE-0000-4000-8000-000000000042"
    await send(w, 1, "operator.register", {"operatorId": operator, "generation": 4, "token": TOKEN})
    assert (await read_until(r, lambda m: m.get("id") == 1))["result"] == {}
    _, listed = await operator_post(svc.hooks.socket_path, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, token=TOKEN)
    assert len(listed["result"]["tools"]) == 13
    calling = asyncio.create_task(operator_post(svc.hooks.socket_path, tool_call("note", {"key": "n", "task": "t"}), token=TOKEN))
    request = (await read_until(r, lambda m: m.get("event") == "operator.request"))["payload"]
    assert request["generation"] == 4 and request["operatorId"] == operator
    await send(w, 2, "operator.reply", {"requestId": request["requestId"], "result": {"status": "recorded"}})
    assert (await calling)[1]["result"]["structuredContent"] == {"status": "recorded"}
    await send(w, 3, "operator.revoke", {"operatorId": operator, "generation": 4})
    assert (await read_until(r, lambda m: m.get("id") == 3))["result"] == {}
    assert (await operator_post(svc.hooks.socket_path, tool_call("run_status", {}), token=TOKEN))[0] == 401
    _, gate = await operator_post(svc.hooks.socket_path, pre_tool_use(), token=TOKEN, path=GATE)
    assert gate["hookSpecificOutput"]["permissionDecision"] == "deny"
