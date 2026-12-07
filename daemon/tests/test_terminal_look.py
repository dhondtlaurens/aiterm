"""The look the app asks for (the sidebar's background and text at the sidebar's scale) reaches every
AiTerm session, keeps out of the user's own, and never puts a window back over a newer frame."""
import asyncio
import json

import pytest

from aitermd.models import Frame
from tests.conftest import app_connection
from tests.conftest import FRAME, call, send, task_tab, wait_until
from tests.fake_iterm import FakeIterm


@pytest.fixture
async def stack(make_service):
    """A started service with an app attached, as test_service's."""
    svc = make_service()
    await svc.start()
    r, w = await app_connection(svc.rpc.path)
    yield svc, svc.iterm, svc.adapters["claude"].files, r, w
    w.close()


async def replies(r, ids):
    got = {}
    while set(got) != set(ids):
        msg = json.loads(await asyncio.wait_for(r.readline(), 2))
        if msg.get("id") in ids:
            got[msg["id"]] = msg
    return got


def move(it: FakeIterm, session_id: str, window_id: str) -> None:
    """Drags a tab into another window, as iTerm2 reports it: same session, new window, last tab."""
    session = it.sessions[session_id]
    it.windows[session.window_id]["sessions"].remove(session_id)
    target = it.windows[window_id]["sessions"]
    session.tab_index = 1 + max((it.sessions[s].tab_index for s in target), default=-1)
    session.window_id = window_id
    target.append(session_id)


async def look(r, w, enabled=True, scale=None, id_=2):
    params = {"matchItermBackground": enabled} | ({"interfaceScale": scale} if scale is not None else {})
    return await call(r, w, "interface.setMatchItermBackground", params, id_=id_)


async def test_the_scale_reaches_existing_and_later_sessions(stack):
    svc, it, _files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    assert (await look(r, w, scale=1.3))["result"] == {}
    assert it.look_requests[-1] == ([sid], True, 1.3)
    tab = await it.user_opens_tab(wid)
    assert it.look_requests[-1] == ([tab], True, 1.3)
    created = (await call(r, w, "tab.create", {"windowId": wid}, id_=3))["result"]["sessionId"]
    assert it.look_requests[-1] == ([created], True, 1.3)
    await look(r, w, scale=1.15, id_=4)
    assert it.look_requests[-1] == ([sid, tab, created], True, 1.15)


async def test_an_app_that_sends_no_scale_gets_actual_size(stack):
    svc, it, _files, r, w = stack
    _, sid = await task_tab(svc, r, w)
    await look(r, w)
    assert it.look_requests[-1] == ([sid], True, 1)


async def test_a_scale_that_is_no_size_is_refused(stack):
    svc, it, _files, r, w = stack
    await task_tab(svc, r, w)
    for bad, id_ in (("large", 2), (True, 3), (12, 4), (0, 5)):
        reply = await look(r, w, scale=bad, id_=id_)
        assert reply["error"]["code"] == "bad_params", bad
    assert it.look_requests == []


async def test_a_frame_sent_while_a_look_resizes_windows_lands_after_it(stack):
    """The look puts each window it resized back on the frame it had. A tile the app sends meanwhile must
    come after that restore, or the restore would put the window back where it was before the tile."""
    svc, it, _files, r, w = stack
    wid, _ = await task_tab(svc, r, w)
    order: list[str] = []
    gate, real_look, real_frame = asyncio.Event(), it.set_aiterm_look, it.set_frame

    async def slow_look(ids, enabled, scale=1):
        order.append("look begins")
        await gate.wait()
        await real_look(ids, enabled, scale)
        order.append("look ends")

    async def frame(window_id, f):
        order.append("frame")
        await real_frame(window_id, f)

    it.set_aiterm_look, it.set_frame = slow_look, frame
    await send(w, 2, "interface.setMatchItermBackground", {"matchItermBackground": True, "interfaceScale": 1.3})
    await wait_until(lambda: order == ["look begins"])
    newer = Frame(360, 0, 1080, 900)
    await send(w, 3, "window.setFrame", {"windowId": wid, "frame": {"x": 360, "y": 0, "w": 1080, "h": 900}})
    await asyncio.sleep(0.05)  # time for the frame to overtake the look, were it allowed to
    assert order == ["look begins"]
    gate.set()
    got = await replies(r, {2, 3})
    assert all("result" in reply for reply in got.values())
    assert order == ["look begins", "look ends", "frame"]
    assert it.windows[wid]["frame"] == newer


async def test_a_tab_dragged_into_an_aiterm_window_takes_the_look(stack):
    svc, it, _files, r, w = stack
    wid, _ = await task_tab(svc, r, w)
    await look(r, w, scale=1.3)
    _, stray = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    assert all(stray not in ids for ids, _, _ in it.look_requests)
    move(it, stray, wid)
    await svc.tick()
    await wait_until(lambda: ([stray], True, 1.3) in it.look_requests)


async def test_a_window_that_inherits_a_dragged_aiterm_tab_takes_the_look_on_every_tab(stack):
    """Dragging an AiTerm tab into one of your windows makes that window AiTerm's: its own tabs, which did
    not move, change hands too."""
    svc, it, _files, r, w = stack
    _, sid = await task_tab(svc, r, w)
    await look(r, w, scale=1.15)
    theirs, own = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    move(it, sid, theirs)
    await svc.tick()
    await wait_until(lambda: ([own], True, 1.15) in it.look_requests)


async def test_a_session_that_leaves_aiterm_gives_the_look_back(stack):
    svc, it, _files, r, w = stack
    await task_tab(svc, r, w)
    await look(r, w, scale=1.3)
    _, stray = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    svc.windows.ownership_changed([stray])
    await wait_until(lambda: ([stray], False, 1.3) in it.look_requests)


async def test_a_tab_dragged_out_just_before_the_look_is_turned_off_gives_it_back(stack):
    """The toggle's own refresh finds the departure; the toggle restores only AiTerm's sessions, so the
    departed one is restored by the pending pass, with the look already off."""
    svc, it, _files, r, w = stack
    wid, _ = await task_tab(svc, r, w)
    await look(r, w, scale=1.3)
    home, stray = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    move(it, stray, wid)
    await svc.tick()
    await wait_until(lambda: ([stray], True, 1.3) in it.look_requests)
    move(it, stray, home)
    await look(r, w, enabled=False, scale=1.3, id_=3)
    await wait_until(lambda: it.look_requests[-1] == ([stray], False, 1.3))


async def test_a_move_noted_while_a_pending_pass_waits_on_iterm2_is_applied_too(stack):
    svc, it, _files, r, w = stack
    wid, _ = await task_tab(svc, r, w)
    await look(r, w, scale=1.3)
    _, first = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    _, second = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    gate, real = asyncio.Event(), it.set_aiterm_look

    async def slow(ids, enabled, scale=1):
        await gate.wait()
        await real(ids, enabled, scale)

    it.set_aiterm_look = slow
    move(it, first, wid)
    await svc.tick()
    await asyncio.sleep(0.05)  # the pending pass is now waiting on iTerm2
    move(it, second, wid)
    await svc.tick()
    gate.set()
    await wait_until(lambda: ([second], True, 1.3) in it.look_requests)
    assert ([first], True, 1.3) in it.look_requests


async def test_nothing_changes_hands_while_the_look_is_off(stack):
    svc, it, _files, r, w = stack
    wid, _ = await task_tab(svc, r, w)
    _, stray = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    move(it, stray, wid)
    await svc.tick()
    await asyncio.sleep(0.05)
    assert it.look_requests == []


async def test_a_move_first_seen_by_the_toggles_own_refresh_does_not_hang_it(stack):
    """The toggle holds the background lock while its tick runs; that tick finds the dragged tab. Styling
    it inside the tick would wait on the lock the toggle holds, and the toggle on the tick."""
    svc, it, _files, r, w = stack
    wid, sid = await task_tab(svc, r, w)
    _, stray = await it.create_window("/elsewhere", "zsh", {}, FRAME)
    await svc.tick()
    await look(r, w, scale=1.15)
    move(it, stray, wid)
    reply = await asyncio.wait_for(look(r, w, scale=1.3, id_=3), 2)
    assert reply["result"] == {}
    # The toggle's own pass already counts the dragged tab as AiTerm's.
    assert ([sid, stray], True, 1.3) in it.look_requests
    # The pending pass runs once the toggle lets go, at the scale now current, and polling goes on.
    await wait_until(lambda: it.look_requests[-1] == ([stray], True, 1.3))
    await asyncio.wait_for(svc.tick(), 2)
