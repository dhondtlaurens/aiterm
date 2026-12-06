"""THROWAWAY probe: does iTerm2's Python API expose OSC 7501 / 21337 state as session variables?"""
import asyncio, json, iterm2
from aitermd.iterm_bridge import ItermBridge
SCRIPT = ("sleep 2; printf '\\033]7501;state=working:app=probe\\033\\\\'; sleep 3; "
          "printf '\\033]7501;state=blocked:app=probe:kind=permission:msg=QXBwcm92ZSBybQ==\\033\\\\'; sleep 3; "
          "printf '\\033]21337;status=Waiting;indicator=#5f87ff;detail=hello\\a'; sleep 3; "
          "printf '\\033]7501;state=done:app=probe\\033\\\\'; sleep 4")
NAMES = ["status", "statusText", "statusDetail", "programStatus", "programStatus.state", "agentState", "jobName",
         "autoName", "terminalIconName", "user.status", "badge", "presentationName"]
async def main():
    b = ItermBridge(); print("iterm", await b.connect()); conn = b._conn
    w = await iterm2.Window.async_create(conn, command=f"/bin/zsh -c \"{SCRIPT}\"")
    s = w.current_tab.current_session
    app = await iterm2.async_get_app(conn)
    changes = []
    async def watch(name):
        try:
            async with iterm2.VariableMonitor(conn, iterm2.VariableScopes.SESSION, name, s.session_id) as mon:
                while True: changes.append((name, await mon.async_get()))
        except Exception as e: changes.append((name, f"monitor error {e!r}"))
    tasks = [asyncio.create_task(watch(n)) for n in ("status", "statusText")]
    for i in range(7):
        await asyncio.sleep(2)
        vals = {}
        for n in NAMES:
            try: vals[n] = await s.async_get_variable(n)
            except Exception as e: vals[n] = f"err {type(e).__name__}"
        for n in ("workingSessionCount", "waitingSessionCount"):
            try: vals["app." + n] = await app.async_get_variable(n)
            except Exception as e: vals["app." + n] = f"err {type(e).__name__}"
        print(2 * (i + 1), json.dumps({k: v for k, v in vals.items() if v not in (None, "")}, default=str))
    for t in tasks: t.cancel()
    print("monitor:", changes)
    await w.async_close(force=True)
asyncio.run(main())
