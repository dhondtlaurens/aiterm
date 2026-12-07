"""Management authority belongs to an authenticated connection, never just a local socket."""
import asyncio
import copy
import json
import os
import sys

import pytest

from aitermd.rpc_server import RpcServer
from aitermd.rpc_auth import AUTHENTICATE, HELPERS, LaunchAuthority, read_bootstrap
from tests.conftest import TEST_AUTHORITY, app_connection, call, wait_until
from aitermd.models import Frame


async def request(reader, writer, method, params=None, id_=1):
    writer.write((json.dumps({"id": id_, "method": method, "params": params}) + "\n").encode())
    await writer.drain()
    return json.loads(await asyncio.wait_for(reader.readline(), 2))


async def test_an_ordinary_local_client_cannot_invoke_a_management_handler(sock_dir):
    effects = []
    server = RpcServer(sock_dir + "/auth.sock")

    async def mutate(params):
        effects.append(params)
        return {}

    server.register("window.close", mutate)
    await server.start()
    try:
        reader, writer = await asyncio.open_unix_connection(server.path)
        try:
            reply = await request(reader, writer, "window.close", {"windowId": "unrelated"})
            assert reply.get("error", {}).get("code") == "unauthorized"
            assert effects == []
        finally:
            writer.close()
            await writer.wait_closed()
    finally:
        await server.stop()


async def test_authentication_is_per_connection_and_diagnostics_do_not_receive_events(sock_dir):
    server = RpcServer(sock_dir + "/auth.sock", authority=TEST_AUTHORITY)
    effects = []

    async def mutate(params):
        effects.append(params)
        return {}

    async def status(_params):
        return {"connected": True}

    server.register("future.management", mutate)
    server.register("iterm.status", status)
    await server.start()
    try:
        app_r, app_w = await app_connection(server.path)
        diag_r, diag_w = await asyncio.open_unix_connection(server.path)
        try:
            assert server.client_count == 1
            assert (await request(app_r, app_w, "future.management", "app"))["result"] == {}
            assert (await request(diag_r, diag_w, "future.management", "diagnostic"))["error"]["code"] == "unauthorized"
            await server.broadcast("operator.request", {"private": "only the app"})
            assert (json.loads(await asyncio.wait_for(app_r.readline(), 2)))["event"] == "operator.request"
            assert await request(diag_r, diag_w, "iterm.status") == {"id": 1, "result": {"connected": True}}
            assert effects == ["app"]
            app_w.close()
            await app_w.wait_closed()
            await wait_until(lambda: server.client_count == 0)
            assert not diag_w.is_closing()
        finally:
            app_w.close()
            diag_w.close()
            await diag_w.wait_closed()
    finally:
        await server.stop()


@pytest.mark.parametrize("credential", [None, "b" * 64, "é" * 64])
async def test_bad_credentials_fail_closed_without_echoing_them(sock_dir, credential, caplog):
    server = RpcServer(sock_dir + "/auth.sock", authority=TEST_AUTHORITY)
    await server.start()
    try:
        reader, writer = await asyncio.open_unix_connection(server.path)
        reply = await request(reader, writer, AUTHENTICATE, {"credential": credential})
        assert reply["error"]["code"] == "unauthorized"
        assert server.client_count == 0
        assert await asyncio.wait_for(reader.read(), 2) == b""
        assert "b" * 64 not in json.dumps(reply) + caplog.text
        writer.close()
        await writer.wait_closed()
    finally:
        await server.stop()


async def test_a_request_received_before_authentication_cannot_be_promoted_by_a_later_handshake(sock_dir):
    server = RpcServer(sock_dir + "/auth.sock", authority=TEST_AUTHORITY)
    effects = []

    async def mutate(params):
        effects.append(params)
        return {}

    server.register("mutate", mutate)
    await server.start()
    try:
        reader, writer = await asyncio.open_unix_connection(server.path)
        writer.write((json.dumps({"id": 1, "method": "mutate"}) + "\n" +
                      json.dumps({"id": 2, "method": AUTHENTICATE,
                                  "params": {"credential": TEST_AUTHORITY.credential}}) + "\n").encode())
        await writer.drain()
        replies = [json.loads(await asyncio.wait_for(reader.readline(), 2)) for _ in range(2)]
        by_id = {reply["id"]: reply for reply in replies}
        assert by_id[1]["error"]["code"] == "unauthorized"
        assert by_id[2]["result"] == {}
        assert effects == []
        assert (await request(reader, writer, "mutate", "after", id_=3))["result"] == {}
        assert effects == ["after"]
        writer.close()
        await writer.wait_closed()
    finally:
        await server.stop()


async def test_same_user_other_process_cannot_authenticate_even_with_a_copied_test_credential(sock_dir):
    server = RpcServer(sock_dir + "/auth.sock", authority=TEST_AUTHORITY)
    await server.start()
    child = None
    try:
        child = await asyncio.create_subprocess_exec(sys.executable, "-c", """
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.sendall((json.dumps({'id': 1, 'method': 'connection.authenticate',
                     'params': {'credential': sys.stdin.readline().strip()}}) + '\\n').encode())
with s.makefile('rb') as f: print(f.readline().decode().strip())
s.close()
""", server.path, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        stdout, stderr = await asyncio.wait_for(child.communicate((TEST_AUTHORITY.credential + "\n").encode()), 5)
        assert child.returncode == 0, stderr
        assert json.loads(stdout)["error"]["code"] == "unauthorized"
        assert server.client_count == 0
    finally:
        if child is not None and child.returncode is None:
            child.kill()
            await child.wait()
        await server.stop()


async def test_the_real_service_denies_every_management_method_before_effects(make_service):
    svc = make_service()
    owned, owned_sid = await svc.iterm.create_window("/synthetic", "owned", {"aiterm_task": "task"}, Frame(0, 0, 10, 10))
    unrelated, _ = await svc.iterm.create_window("/unrelated", "plain", {}, Frame(20, 20, 30, 30))
    before = copy.deepcopy((svc.iterm.windows, svc.iterm.sessions))
    await svc.rpc.start()
    # Helper methods answer for the caller's own task tab; this process runs in none (test_helper_tabs).
    methods = sorted(set(svc.rpc.methods) - {AUTHENTICATE, "iterm.status", "usage.get", *HELPERS})
    specific = {
        "window.close": {"windowId": owned, "owner": {"taskId": "task"}},
        "window.activate": {"windowId": unrelated},
        "window.setFrame": {"windowId": unrelated, "frame": {"x": 1, "y": 1, "w": 20, "h": 20}},
        "tab.create": {"windowId": owned, "taskId": "task"},
        "session.activate": {"sessionId": owned_sid},
        "session.deliver": {"sessionId": owned_sid, "ownership": 0, "text": "synthetic text"},
        "session.setOwnership": {"sessionId": owned_sid, "ownership": 1},
        "sessions.setTitles": {"titles": [{"sessionId": owned_sid, "title": "changed"}]},
        "workspace.snapshot": {"claudeConfigDirectory": "/synthetic/config"},
    }
    child = None
    reader, writer = await asyncio.open_unix_connection(svc.rpc.path)
    try:
        # A separate ordinary same-user process has real target IDs and well-formed mutations,
        # but no app launch authority. Every registered management method must stop at dispatch.
        child = await asyncio.create_subprocess_exec(sys.executable, "-c", """
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(5)
s.connect(sys.argv[1])
with s.makefile('rb') as replies:
    for request in json.load(sys.stdin):
        s.sendall((json.dumps(request) + '\\n').encode())
        print(replies.readline().decode().strip())
s.close()
""", svc.rpc.path, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        requests = [{"id": index, "method": method, "params": specific.get(method, {})}
                    for index, method in enumerate(methods)]
        stdout, stderr = await asyncio.wait_for(child.communicate(json.dumps(requests).encode()), 10)
        assert child.returncode == 0, stderr
        replies = [json.loads(line) for line in stdout.splitlines()]
        assert len(replies) == len(methods)
        for method, reply in zip(methods, replies, strict=True):
            assert reply["error"]["code"] == "unauthorized", method
        assert (svc.iterm.windows, svc.iterm.sessions) == before
        assert svc.iterm.sent == [] and svc.iterm.titles == {} and svc.iterm.look_requests == []
        assert svc.adapters["claude"]._directory is None
        assert svc.deliverer._ownership == {}
        assert svc.rpc.client_count == 0
        assert "result" in await request(reader, writer, "iterm.status")
        assert "result" in await request(reader, writer, "usage.get")
        app_r, app_w = await app_connection(svc.rpc.path)
        try:
            result = await call(app_r, app_w, "workspace.snapshot")
            assert result["result"]["protocolVersion"] == 1
        finally:
            app_w.close()
            await app_w.wait_closed()
    finally:
        if child is not None and child.returncode is None:
            child.kill()
            await child.wait()
        writer.close()
        await writer.wait_closed()


@pytest.mark.parametrize("body", [b"", b"not json\n", b"{}\n", b"x" * 4097, b'{"appPID":true,"credential":"x"}\n'])
def test_invalid_private_bootstrap_never_becomes_launch_authority(body):
    reader, writer = os.pipe()
    try:
        os.write(writer, body)
        os.close(writer)
        writer = -1
        with pytest.raises(RuntimeError, match="invalid management bootstrap"):
            read_bootstrap(reader)
    finally:
        os.close(reader)
        if writer >= 0:
            os.close(writer)


def test_bootstrap_is_private_bounded_and_not_repr_visible():
    reader, writer = os.pipe()
    try:
        with pytest.raises(RuntimeError, match="timed out"):
            read_bootstrap(reader, timeout=0.01)
        os.write(writer, (json.dumps({"appPID": os.getpid(), "credential": "a" * 64}) + "\n").encode())
        authority = read_bootstrap(reader)
        assert authority == LaunchAuthority(os.getpid(), "a" * 64)
        assert authority.credential not in repr(authority)
    finally:
        os.close(reader)
        os.close(writer)


async def test_an_authenticated_app_cannot_close_a_plain_window(make_service):
    svc = make_service()
    wid, sid = await svc.iterm.create_window("/unrelated", "plain", {}, Frame(0, 0, 10, 10))
    await svc.rpc.start()
    reader, writer = await app_connection(svc.rpc.path)
    try:
        reply = await call(reader, writer, "window.close", {"windowId": wid, "owner": {"taskId": "task"}})
        assert reply.get("error", {}).get("code") == "not_owned"
        assert wid in svc.iterm.windows and sid in svc.iterm.sessions
    finally:
        writer.close()
        await writer.wait_closed()


async def test_an_owned_batch_refuses_masked_plain_tabs_and_preserves_an_unrelated_window(make_service):
    svc = make_service()
    iterm = svc.iterm
    first, _ = await iterm.create_window('/synthetic', 'first', {'aiterm_task': 'task'}, Frame(0, 0, 10, 10))
    second, _ = await iterm.create_window('/synthetic', 'second', {'aiterm_task': 'task'}, Frame(0, 0, 10, 10))
    plain = await iterm.create_tab(second, {})
    unrelated, unrelated_sid = await iterm.create_window('/unrelated', 'plain', {}, Frame(20, 20, 30, 30))
    await svc.tick()
    assert svc.registry.get(plain).task_id == 'task', 'registry inheritance cannot prove destructive ownership'
    await svc.rpc.start()
    reader, writer = await app_connection(svc.rpc.path)
    params = {'windowIds': [first, second, 'already-gone'], 'owner': {'taskId': 'task'}}
    try:
        reply = await call(reader, writer, 'window.close', params)
        assert reply['error']['code'] == 'not_owned'
        assert all(wid in iterm.windows for wid in (first, second, unrelated))
        assert plain in iterm.sessions and unrelated_sid in iterm.sessions
        # The person closes the plain tab. The same wholly owned target set can now close.
        iterm.windows[second]['sessions'].remove(plain)
        iterm.sessions.pop(plain)
        assert (await call(reader, writer, 'window.close', params))['result'] == {}
        assert first not in iterm.windows and second not in iterm.windows
        assert unrelated in iterm.windows and unrelated_sid in iterm.sessions
        assert iterm.windows[unrelated]['frame'] == Frame(20, 20, 30, 30) and iterm.sent == []
    finally:
        writer.close()
        await writer.wait_closed()


def move_tab(iterm, sid, target):
    session = iterm.sessions[sid]
    previous = iterm.windows[session.window_id]
    previous['sessions'].remove(sid)
    previous['current'] = next(iter(previous['sessions']), None)
    session.window_id = target
    session.tab_index = len(iterm.windows[target]['sessions'])
    iterm.windows[target]['sessions'].append(sid)
    iterm.windows[target]['current'] = sid


async def test_a_task_tab_returning_home_releases_the_plain_windows_inherited_owner(make_service):
    svc = make_service()
    iterm = svc.iterm
    own, sid = await iterm.create_window('/synthetic', 'task', {'aiterm_task': 'task'}, Frame(0, 0, 10, 10))
    await iterm.create_tab(own, {'aiterm_task': 'task'})
    unrelated, plain = await iterm.create_window('/unrelated', 'plain', {}, Frame(20, 20, 30, 30))
    await svc.tick()
    move_tab(iterm, sid, unrelated)
    await svc.tick()
    assert svc.registry.get(plain).task_id == 'task'
    move_tab(iterm, sid, own)
    await svc.tick()
    assert svc.registry.get(plain).task_id is None
    targets = sorted({session.window_id for session in svc.registry.for_task('task')})
    assert targets == [own]
    await svc.rpc.start()
    reader, writer = await app_connection(svc.rpc.path)
    try:
        assert (await call(reader, writer, 'window.close', {'windowId': targets[0], 'owner': {'taskId': 'task'}}))['result'] == {}
        assert own not in iterm.windows and unrelated in iterm.windows and plain in iterm.sessions
    finally:
        writer.close()
        await writer.wait_closed()


async def test_a_terminal_tab_leaving_a_task_window_releases_its_inherited_terminal_owner(make_service):
    svc = make_service()
    iterm = svc.iterm
    own, sid = await iterm.create_window('/synthetic', 'task', {'aiterm_task': 'task'}, Frame(0, 0, 10, 10))
    other, visiting = await iterm.create_window('/unrelated', 'terminal',
        {'aiterm_project': 'project', 'aiterm_terminal': 'terminal'}, Frame(20, 20, 30, 30))
    await iterm.create_tab(other, {})
    await svc.tick()
    move_tab(iterm, visiting, own)
    await svc.tick()
    assert svc.registry.get(sid).terminal_id == 'terminal'
    move_tab(iterm, visiting, other)
    await svc.tick()
    assert svc.registry.get(sid).terminal_id is None and svc.registry.get(sid).project_id is None
    # Cmd+T after the visitor leaves must inherit only the task's current association.
    new = await iterm.user_opens_tab(own, cwd='/synthetic')
    await svc.windows.on_new_session(new)
    assert iterm.sessions[new].user_vars == {'aiterm_task': 'task'}
    await svc.rpc.start()
    reader, writer = await app_connection(svc.rpc.path)
    try:
        assert (await call(reader, writer, 'window.close', {'windowId': own, 'owner': {'taskId': 'task'}}))['result'] == {}
        assert own not in iterm.windows and other in iterm.windows and visiting in iterm.sessions
    finally:
        writer.close()
        await writer.wait_closed()


@pytest.mark.parametrize('params', [
    {'windowId': 'w', 'windowIds': None, 'owner': {'taskId': 'task'}},
    {'windowIds': [], 'owner': {'taskId': 'task'}},
    {'windowIds': ['w', 'w'], 'owner': {'taskId': 'task'}},
    {'windowIds': [['w']], 'owner': {'taskId': 'task'}},
    {'windowId': 'w', 'owner': {'taskId': 'task', 'projectId': 'project'}},
    {'windowId': 'w', 'owner': {'taskId': ''}},
])
async def test_ambiguous_destructive_constraints_are_rejected(make_service, params):
    svc = make_service()
    await svc.rpc.start()
    reader, writer = await app_connection(svc.rpc.path)
    try:
        assert (await call(reader, writer, 'window.close', params))['error']['code'] == 'bad_params'
        assert svc.iterm.windows == {}
    finally:
        writer.close()
        await writer.wait_closed()


@pytest.mark.parametrize("lookup_fails", [False, True])
async def test_stale_authority_and_failed_peer_lookup_cannot_authenticate(sock_dir, monkeypatch, lookup_fails):
    if lookup_fails:
        def unavailable(_sock):
            raise OSError("synthetic peer lookup failure")
        monkeypatch.setattr("aitermd.rpc_auth.peer_identity", unavailable)
    authority = TEST_AUTHORITY if lookup_fails else LaunchAuthority(os.getpid(), "b" * 64)
    server = RpcServer(sock_dir + "/auth.sock", authority=authority)
    await server.start()
    try:
        reader, writer = await asyncio.open_unix_connection(server.path)
        reply = await request(reader, writer, AUTHENTICATE, {"credential": TEST_AUTHORITY.credential})
        assert reply["error"]["code"] == "unauthorized" and server.client_count == 0
        writer.close()
        await writer.wait_closed()
    finally:
        await server.stop()


async def test_a_diagnostic_client_does_not_prevent_the_idle_watchdog(sock_dir):
    from aitermd.__main__ import IdleWatchdog
    server = RpcServer(sock_dir + "/auth.sock", authority=TEST_AUTHORITY)
    await server.start()
    now, idled = [0.0], asyncio.Event()
    watch = asyncio.create_task(IdleWatchdog(lambda: server.client_count, 10, idled.set,
                                            check_seconds=0.005, monotonic=lambda: now[0]).run())
    reader, writer = await asyncio.open_unix_connection(server.path)
    try:
        await asyncio.sleep(0)  # watchdog has captured the launch time
        now[0] = 11
        await asyncio.wait_for(idled.wait(), 2)
        assert server.client_count == 0 and not writer.is_closing()
    finally:
        watch.cancel()
        await asyncio.gather(watch, return_exceptions=True)
        writer.close()
        await writer.wait_closed()
        await server.stop()
