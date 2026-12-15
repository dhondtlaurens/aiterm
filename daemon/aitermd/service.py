# daemon/aitermd/service.py
from __future__ import annotations
import asyncio
import logging
import time
from functools import partial
from collections.abc import Awaitable, Callable, Mapping
from pathlib import Path
from typing import Any, TypeVar, cast

from . import protocol
from .agents.harnesses import HARNESS_BY_AGENT
from .agents.registry import adapter_type, build_adapters
from .agents.adapter import PHASES_AFTER_TESTS, PHASES_BEFORE_TESTS, AdapterContext, TickPhase, UsageCheck
from .connection import ItermSupervisor
from .corroboration import CorroboratingReaders, ReadPlan, logged as _logged
from .delivery import NOT_CHECKED, Deliverer, Verdict, read_policy
from .helper_tabs import HelperTabs
from .hook_router import HookRouter
from .hooks_server import HookServer
from .iterm_port import ItermPort
from .keystrokes import YOUR_PROMPT_SECONDS, TypingGuard
from .offload import run_detached
from .operator_mcp import OperatorRoute
from .operator_session import OperatorSessionTokens
from .program_status import ProgramStatusShadow, ShadowFile
from .publisher import Publisher
from .resolver import SessionResolver
from .rpc_params import frame_param, guard, optional_param, param, require_iterm, owner_param, window_ids_param
from .rpc_server import RpcServer
from .models import AgentKind, RawSession, SessionInfo, work_items
from .sessions import SessionRegistry, SnapshotDiff
from .shell_processes import ShellProcesses
from .status import StatusEngine
from .test_activity import TestActivityReader
from .usage import UsageReadFailure, UsageStore
from .windows import WindowManager
from .worker_mcp import WorkerMcpRoute

log = logging.getLogger(__name__)


POLL_SECONDS = 2.0
# How long a tick waits for a check it runs on a worker thread: the subagent transcripts, the Codex
# rollouts.
OFF_LOOP_CHECK_SECONDS = 1.0

T = TypeVar("T")


class Service:
    """The daemon's composition root: builds the registry, status engine and usage store, wires
    the supervisor, the hook router and the window manager to them, answers the RPC methods none
    of those own, and polls iTerm2 into the registry."""

    def __init__(self, iterm: ItermPort, rpc: RpcServer, hooks: HookServer, clock: Callable[[], float],
                 supervisor: ItermSupervisor | None = None, monotonic: Callable[[], float] = time.monotonic,
                 delivery_policy: Callable[[], Mapping[AgentKind, Verdict]] | None = None,
                 operator_folder: Path | None = None, test_activity: TestActivityReader | None = None,
                 program_status_path: Path | None = None,
                 adapter_options: Mapping[AgentKind, Mapping[str, Any]] | None = None):
        self.iterm, self.rpc, self.hooks = iterm, rpc, hooks
        # `clock` is the wall clock, in seconds. Fractional: the status engine stamps each hook with
        # it and compares the stamp with a session file's mtime, which a whole second would blur.
        self.clock = clock
        # An agent already present on the first successful snapshot may have launched work since daemon startup.
        self._initial_snapshot_since: float | None = clock()
        self.supervisor = supervisor or ItermSupervisor(iterm, rpc.broadcast, lambda: rpc.client_count)
        self.registry = SessionRegistry()
        self.status = StatusEngine(self.registry, clock, monotonic)
        # The terminal's own word on each agent's turn beside the engine's, recorded where they disagree and never acted
        # on (program_status.py); into `program_status_path`, or the log alone when None.
        self.program_status = ProgramStatusShadow(clock, ShadowFile(program_status_path))
        self.usage = UsageStore()
        # One adapter per harness: what AiTerm knows of each agent CLI, which the parts below ask by a tab's agent.
        # `adapter_options` are each one's own keyword arguments (where it reads its files); none, for the real ones.
        self.adapters = build_adapters(AdapterContext(self.registry, self.status, iterm, clock), adapter_options)
        self.resolver = SessionResolver(self.registry, self.adapters)
        self.publisher = Publisher(rpc.broadcast, self.registry, self.usage)
        self.hook_router = HookRouter(self.resolver, self.adapters, self.status, self.usage, clock, self.publisher, tick=self.tick)
        self.hooks.on_post = self.hook_router.handle_hook
        # window.setFrame, window.activate and session.activate each leave a state the next one replaces, and the app
        # sends them from separate tasks; requests are answered concurrently, so they take this in
        # turn, in the order they came, and the last one sent is the one that stays. The look takes it
        # too: it puts the windows it resized back on their frames.
        self._placement_lock = asyncio.Lock()
        self.windows = WindowManager(iterm, self.registry, self.tick, typed_in=lambda sid: self.typing.typed_in(sid),
                                     placement_lock=self._placement_lock)
        # Background tabs a task's own process opens for its helpers, with no management authority.
        self.helpers = HelperTabs(iterm, self.registry, self.tick, self.windows.create_helper_tab,
                                  report_usage=self.hook_router.report_usage)
        # Whether the tabs have been read since iTerm2 connected: until then an empty list says nothing of them.
        self._tabs_read = False
        self.supervisor.on_connected = self._connected
        self.supervisor.on_launched_connected = self.windows.capture_startup_window
        # The delivery adapter, and when you last typed in each session, which
        # holds back an operator's wake line. The policy is read on every delivery, so the
        # delivery check that writes it needs no restart.
        self._monotonic = monotonic
        self.typing = TypingGuard(self.iterm.keystroke_epoch)
        self.deliverer = Deliverer(iterm, self.registry, delivery_policy or read_policy, self.typing,
                                   monotonic=monotonic, process_refusal=self.status.process_refusal)
        self.hook_router.typed_by_you = self._typed_by_you
        self.shell_processes = ShellProcesses(self.registry, self.status, clock)
        self.readers = CorroboratingReaders(self.registry, self.status, iterm, clock)
        # The operator's MCP server, on the hook server's port: its tool calls
        # are forwarded to the attached app, which answers them over this socket.
        # `operator_folder` is where the app keeps the Operator's token file, which a restarted daemon loads;
        # None keeps tokens in memory only.
        self.operators = OperatorRoute(rpc.broadcast, lambda: rpc.client_count, OperatorSessionTokens(operator_folder))
        self.hooks.operator_route = self.operators
        # The worker's tokenless MCP server, authorized by kernel peer PID and task tab ancestry.
        self.workers = WorkerMcpRoute(self.registry, rpc.broadcast, lambda: rpc.client_count, tick=self.tick)
        self.hooks.worker_route = self.workers
        self._poll_task: asyncio.Task[None] | None = None
        self._tick_lock = asyncio.Lock()
        # Ticks started so far, and the number of the last to finish without raising: a tick whose
        # caller asked before another started and finished has nothing left to read.
        self._ticks_started = 0
        self._last_good_tick = 0
        self.test_activity = test_activity or TestActivityReader(clock=clock)
        # Each off-loop check's latest run, by name, while its worker thread may still be running: a
        # thread stuck on a hung mount cannot be cancelled, so no second one is started beside it.
        self._checks: dict[str, asyncio.Future[Any]] = {}
        self._register_handlers()

    # -- lifecycle ---------------------------------------------------------
    async def start(self) -> None:
        self.iterm.on_disconnect(self._clear_wait_details)
        self.iterm.on_new_session(self.windows.on_new_session)
        self.iterm.on_session_closed(self._on_session_closed)
        self.iterm.on_window_activated(self._on_window_activated)
        self.iterm.on_keystroke(self._on_keystroke)
        await self.rpc.start()
        try:
            await self.hooks.start()
        except BaseException:
            await self.rpc.stop()
            raise
        await self.supervisor.start()
        self._poll_task = asyncio.get_running_loop().create_task(self._poll_forever())

    async def stop(self) -> None:
        if (task := self._poll_task) is not None and task is not asyncio.current_task():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        await self.hooks.stop()
        await self.hook_router.stop()
        await self.supervisor.stop()
        await self.rpc.stop()
        await self.program_status.writer.close()

    def _connected(self) -> None:
        self._tabs_read = False
        self.windows.forget_titles()

    async def _poll_forever(self) -> None:
        while True:
            try:
                await self.tick()
            except Exception:
                log.exception("tick failed")
            await asyncio.sleep(POLL_SECONDS)

    # -- RPC ---------------------------------------------------------------
    def _register_handlers(self) -> None:
        r = self.rpc.register
        r("iterm.status", self.supervisor.status)
        r("iterm.provideCookie", self.supervisor.provide_cookie)
        r("workspace.snapshot", self._h_snapshot)
        r("window.createTask", self.windows.create_task)
        r("window.createTerminal", self.windows.create_terminal)
        r("window.activate", lambda p: self._place(self.iterm.activate_window, param(p, "windowId", str)))
        r("session.activate", lambda p: self._place(self.iterm.activate_session, param(p, "sessionId", str)))
        r("window.setFrame", lambda p: self._place(self.iterm.set_frame, param(p, "windowId", str), frame_param(p)))
        r("window.close", self._h_close)
        r("tab.create", self.windows.create_tab)
        r("sessions.list", self._h_sessions_list)
        r("sessions.setTitles", self.windows.set_titles)
        r("sessions.markSeen", self._h_mark_seen)
        r("session.deliver", self._h_deliver)
        r("session.closeIdle", self._h_close_idle)
        r("session.inputState", self._h_input_state)
        r("session.setOwnership", self._h_set_ownership)
        r("delivery.policy", self._h_delivery_policy)
        r("operator.register", self.operators.register)
        r("operator.revoke", self.operators.revoke)
        r("operator.reply", self.operators.reply)
        r("usage.get", self._h_usage_get)
        r("interface.setMatchItermBackground", self.windows.set_match_iterm_background)
        r("tasks.setWorktrees", self.helpers.set_worktrees)
        self.rpc.register_helper("helper.openTab", self.helpers.open_tab)
        self.rpc.register_helper("helper.tabExists", self.helpers.tab_exists)
        self.rpc.register_helper("helper.reportUsage", self.helpers.report_usage)

    async def _h_snapshot(self, _p: Any) -> dict[str, Any]:
        if isinstance(_p, dict):
            self.adapters.configure(_p)
        try:
            await self.tick()
        except Exception:  # the last known registry beats no bootstrap at all
            log.exception("tick failed")
        # No await between reading state and returning it. RpcServer writes the reply
        # before yielding, making it a barrier between earlier and later events.
        return {"protocolVersion": protocol.VERSION, **self.supervisor.snapshot_fields(), **self.adapters.snapshot_fields(),
                "tabsRead": self._tabs_read and self.iterm.is_connected(),
                "sessions": [s.to_json() for s in self.registry.all()],
                "usage": self.usage.snapshot()}

    async def _place(self, action: Callable[..., Awaitable[None]], *args: Any) -> dict[str, Any]:
        """Serialize changes to the selected tab, front window and its frame."""
        async with self._placement_lock:
            require_iterm(self.iterm)
            await guard(action(*args))
        return {}

    async def _h_close(self, p: Any) -> dict[str, Any]:
        window_ids, owner = window_ids_param(p), owner_param(p)
        require_idle = bool(optional_param(p, "requireIdle", bool))
        require_iterm(self.iterm)

        class _CloseDeferred(Exception):
            pass

        def revalidate(sessions: list[tuple[str, int | None, str | None]]) -> None:
            for sid, live_pid, live_cmd in sessions:
                session = self.registry.get(sid)
                if (session is None
                        or live_pid != session.iterm_job_pid
                        or live_cmd != session.iterm_command_line
                        or session.state not in ("idle", "done")
                        or session.your_prompt is not None
                        or any(item.holds_turn for item in work_items(session))
                        or (session.test_activity is not None and session.test_activity.state in ("queued", "running"))
                        or self.status.process_refusal(sid) is not None):
                    raise _CloseDeferred()

        try:
            await guard(self.iterm.close_windows(window_ids, owner, revalidate if require_idle else None))
        except _CloseDeferred:
            return {"deferred": True}
        try:
            await self.tick()
        except Exception:  # the window is closed either way; the next tick sees it
            log.exception("tick after closing a window failed")
        return {}

    async def _h_sessions_list(self, _p: Any) -> list[dict[str, Any]]:
        try:
            await self.tick()
        except Exception:  # answer with the last known registry when iTerm2 cannot be read
            log.exception("tick failed")
        return [s.to_json() for s in self.registry.all()]

    async def _h_mark_seen(self, p: Any) -> dict[str, Any]:
        changed = self.status.mark_seen(param(p, "taskId", str))
        await self.publisher.session_changed(changed)
        return {"changed": len(changed)}

    async def _h_usage_get(self, _p: Any) -> dict[str, Any]:
        return self.usage.snapshot()

    async def _h_deliver(self, p: Any) -> dict[str, Any]:
        session_id, text, ownership = param(p, "sessionId", str), param(p, "text", str), param(p, "ownership", int)
        wake, worktree = bool(optional_param(p, "wake", bool)), optional_param(p, "worktree", str)
        guard_input = bool(optional_param(p, "guardInput", bool))
        require_idle = bool(optional_param(p, "requireIdle", bool))
        result = await self.deliverer.deliver(session_id, text, ownership, wake=wake, guard_input=guard_input,
                                              worktree=worktree, require_idle=require_idle)
        return result.to_json()

    async def _h_close_idle(self, p: Any) -> dict[str, Any]:
        result = await self.deliverer.close_idle(param(p, "sessionId", str), param(p, "ownership", int),
                                                 param(p, "conversation", str), owner_param(p))
        return result.to_json()

    async def _h_input_state(self, p: Any) -> dict[str, Any]:
        return {"input": await self.deliverer.input_state(param(p, "sessionId", str))}

    async def _h_set_ownership(self, p: Any) -> dict[str, Any]:
        self.deliverer.set_ownership(param(p, "sessionId", str), param(p, "ownership", int))
        return {}

    async def _h_delivery_policy(self, _p: Any) -> dict[str, Any]:
        """Each harness's delivery verdict as the Deliverer reads it now (delivery.load_policy): what the
        app tells the Operator before it plans a task on that CLI, and checks against the version installed."""
        verdicts = self.deliverer.policy()
        agents: dict[str, Any] = {}
        for agent in HARNESS_BY_AGENT:
            policy, version = verdicts.get(agent, NOT_CHECKED)
            agents[agent] = {"policy": policy, "version": version}
        return {"agents": agents}

    # -- iTerm2 notifications ------------------------------------------------
    async def _on_window_activated(self, window_id: str) -> None:
        # A macOS notification can bring an iTerm2 window forward without an AiTerm row being
        # clicked. Tell the app which window received focus so it can keep its sidebar selection
        # in sync. The window id is enough: the app owns the task/terminal mapping.
        try:
            await self.rpc.broadcast(protocol.WINDOW_ACTIVATED, {"windowId": window_id})
        except Exception:  # must not escape into the iTerm2 library's dispatch
            log.exception("on_window_activated failed for %s", window_id)

    def _typed_by_you(self, session_id: str) -> bool:
        """Whether the prompt the session submits now is one you typed: you pressed Return there within
        YOUR_PROMPT_SECONDS, and AiTerm pasted nothing there within it."""
        now = self._monotonic()
        return (self.typing.submitted_within(session_id, now, YOUR_PROMPT_SECONDS)
                and not self.deliverer.delivered_within(session_id, now, YOUR_PROMPT_SECONDS))

    async def _on_keystroke(self, session_id: str, characters: str, modifiers: frozenset[str]) -> None:
        # Only the moment and the key's effect on the input are kept (keystrokes.TypingGuard), and
        # nothing here can raise into the library's dispatch.
        self.typing.note_key(session_id, self._monotonic(), characters, modifiers)

    async def _clear_wait_details(self) -> None:
        self._tabs_read = False
        await self.publisher.session_changed(self.registry.clear_wait_details())

    async def _on_session_closed(self, session_id: str) -> None:
        try:
            await self.tick()
        except Exception:  # must not escape into the iTerm2 library's dispatch
            log.exception("on_session_closed failed for %s", session_id)

    # -- polling -------------------------------------------------------------------
    async def tick(self) -> None:
        # The poll loop, iTerm2 notification callbacks, and RPC handlers can
        # all call tick() concurrently; serialize the whole body so a
        # `windows_before` snapshot taken by one call can't be diffed against
        # a `windows_after` produced by an interleaved call (which double-
        # broadcasts window.closed, among other races).
        #
        # Callers queued behind one tick share the next: it starts after all of them asked, so it
        # reads everything each would have. The running one does not count -- it may have read
        # iTerm2 before the change its caller is waiting to see -- and neither does a failed one.
        asked_after = self._ticks_started
        async with self._tick_lock:
            if self._last_good_tick > asked_after:
                return
            self._ticks_started += 1
            number = self._ticks_started
            await self._tick()
            self._last_good_tick = number

    async def _tick(self) -> None:
        for adapter in self.adapters:
            adapter.tick_started()
        for adapter in self.adapters:
            if (check := adapter.usage_check()) is not None:
                try:
                    await self._read_usage(adapter.harness.agent, check)
                except Exception:  # another process's file must not stop session polling
                    log.exception("reading %s usage failed", adapter.harness.agent)
        if not self.iterm.is_connected():
            return
        before = {s.session_id: s for s in self.registry.all()}
        generations = self.registry.wait_generations()
        # A session.changed from the snapshot diff is deliberately *not* broadcast as it is found:
        # the status pass can change the same session again in this very tick (its state, its
        # model, the agent's cwd), and two events for one tick make a client redraw twice and,
        # worse, make "the next session.changed" ambiguous. Held back and merged into `changed`, it
        # is re-rendered from the registry once, at the end -- in a `finally`: the registry already
        # holds the snapshot, so a tick that raised without publishing would leave the next one
        # diffing nothing, and the app stale for that session until something else moved it.
        changed: list[str] = []
        try:
            try:
                raw = await self.iterm.snapshot()
            except Exception:
                # The connection may still be up, and snapshot/list can return the last known registry.
                changed += self.registry.clear_wait_details()
                raise
            diff = self.registry.apply_snapshot(raw)
            self._tabs_read = True
            changed += diff.changed
            await self._after_snapshot(raw, diff, before, changed)
            changed += self.registry.update_wait_details(raw, generations)
        finally:
            await self.publisher.session_changed(changed)

    async def _after_snapshot(self, raw: list[RawSession], diff: SnapshotDiff, before: dict[str, SessionInfo],
                              changed: list[str]) -> None:
        """Announces what the snapshot opened and closed, then reads the corroborating signals, each
        step guarded so one that raises costs only its own changes. Appends to `changed` as it goes."""
        # Tick owns structural registry changes. Keep one ordered view for this pass;
        # hooks and status updates still mutate the same SessionInfo values.
        sessions = self.registry.all()
        since = self._initial_snapshot_since if self._initial_snapshot_since is not None else self.clock()
        self._initial_snapshot_since = None
        new_processes = set(diff.opened + diff.replaced)
        for s in sessions:
            old = before.get(s.session_id)
            # Reclassification can reveal an agent on the same PID (a shell exec): a new turn for one whose adapter
            # says so, turning into it or out of it.
            reclassified = (old is not None and old.agent != s.agent
                            and (adapter_type(old.agent).resets_on_reclassification
                                 or adapter_type(s.agent).resets_on_reclassification))
            if s.session_id in new_processes or reclassified:
                with _logged(f"observing the new process of session {s.session_id}"):
                    if old is not None:
                        self.status.reset_turn(s.session_id)
                    for adapter in self.adapters:
                        adapter.process_changed(s.session_id, old.agent if old is not None else None, s.agent,
                                                s.session_id in new_processes, since)
                    if self.adapters[s.agent].adopts_work:
                        self.status.observe_process(s.session_id, since)
            # A session moved to another tab or window keeps its id but not its tab's title.
            if old is not None and (old.window_id, old.tab_index) != (s.window_id, s.tab_index):
                with _logged(f"forgetting the title of moved session {s.session_id}"):
                    self.windows.forget_title(s.session_id)
        # A tab dragged into or out of AiTerm's windows, and every tab of a window that inherited a dragged
        # tab's tags, changes hands without opening: it takes the look, or gives it back, after this pass.
        if moved := [s.session_id for s in sessions
                     if (old := before.get(s.session_id)) is not None and self.windows.owns(old) != self.windows.owns(s)]:
            with _logged("noting sessions that joined or left AiTerm's windows"):
                self.windows.ownership_changed(moved)
        # Before opened sessions are announced, so that each one's first payload names its conversation.
        for adapter in self.adapters:
            with _logged(f"restoring the {adapter.harness.agent} tab state after the snapshot"):
                changed += adapter.restore(raw)
        for sid in diff.opened:
            with _logged(f"announcing opened session {sid}"):
                if opened := self.registry.get(sid):
                    await self.rpc.broadcast(protocol.SESSION_OPENED, opened.to_json())
        for sid in diff.closed:
            self._forget_session(sid)
            with _logged(f"announcing closed session {sid}"):
                await self.rpc.broadcast(protocol.SESSION_CLOSED, {"sessionId": sid})
        windows_after = {s.window_id for s in sessions}
        windows_before = {s.window_id for s in before.values()}
        for wid in windows_before - windows_after:
            self.windows.forget_window(wid)
            with _logged(f"announcing closed window {wid}"):
                await self.rpc.broadcast(protocol.WINDOW_CLOSED, {"windowId": wid})
        self.readers.snapshot(sessions, changed, lambda s, now: self.adapters[s.agent].snapshot_evidence(s, now))
        for adapter in self.adapters:
            adapter.snapshot_read(sessions)
        screens: list[str] = []
        for adapter in self.adapters:
            if (identity := adapter.identity_plan(sessions, screens)) is not None:
                changed += await self.observe(identity)
        for adapter in self.adapters:
            screens += adapter.trust_screens(sessions)
        # Fixed order: hooks arriving during a read supersede the request that reader captured.
        observations: list[tuple[str, Callable[[], Awaitable[list[str]]]]] = [
            ("reading the screens for trust prompts", lambda: self.readers.trust_prompts(screens)),
            *self._phase_reads(PHASES_BEFORE_TESTS, sessions),
            ("reading worktree test activity", lambda: self.observe(self.readers.tests(self.test_activity, sessions))),
            *self._phase_reads(PHASES_AFTER_TESTS, sessions),
        ]
        for name, observe in observations:
            with _logged(name):
                changed += await observe()
        # After the agents' records: a run is matched once its record has named it.
        if (plan := self.shell_processes.plan(sessions)) is not None:
            with _logged("reading the background shells' processes"):
                changed += await self.observe(plan)
        changed += self.status.settle_held_ticks(require_read=True)
        # Once the tick has settled the engine's state, held agy transitions included: it reads what the tick read, and
        # changes nothing.
        with _logged("comparing the program status shadow"):
            self.program_status.observe(raw, sessions, self._hook_at)
        for adapter in self.adapters:
            await adapter.after_tick(sessions)

    def _hook_at(self, session_id: str) -> float | None:
        turn = self.status.turn(session_id)
        return turn.hook_at if turn is not None and turn.hook_at != float("-inf") else None

    async def observe(self, plan: ReadPlan[T]) -> list[str]:
        reading = plan.nothing if plan.read is None else await self.run_check(plan.name, plan.read, plan.nothing)
        if plan.keys is not None:
            current = {sid for sid, key in plan.keys.items()
                       if (session := self.registry.get(sid)) is not None and plan.current_key(session) == key}
            if plan.whole:
                # Assignment spans the registry: a new sibling can change who owns an activity.
                if current != plan.keys.keys() or self.registry.session_ids() != current:
                    return []
            else:
                reading = cast(T, {sid: value for sid, value in cast(dict[str, object], reading).items() if sid in current})
        return plan.apply(reading)

    def _phase_reads(self, phases: tuple[TickPhase, ...],
                     sessions: list[SessionInfo]) -> list[tuple[str, Callable[[], Awaitable[list[str]]]]]:
        """The adapters' reads in `phases`, phase by phase, each phase's in the adapters' order."""
        return [(read.label, partial(self._observe_built, read.plan))
                for phase in phases for adapter in self.adapters for read in adapter.tick_reads(phase, sessions)]

    async def _observe_built(self, build: Callable[[], ReadPlan[Any]]) -> list[str]:
        """`observe`, on a plan built only now: from what the reads before it applied."""
        return await self.observe(build())

    async def run_check(self, name: str, work: Callable[[], T], nothing: T) -> T:
        """`work`, run on a worker thread. It answers `nothing` if it has not finished within
        OFF_LOOP_CHECK_SECONDS, if it raises, or if the run an earlier tick started is still stuck."""
        running = self._checks.get(name)
        if running is not None and not running.done():
            return nothing
        gave_up = False

        def consume(done: asyncio.Future[T]) -> None:
            # Retrieved here, so a run that fails after its tick stopped waiting is not reported by
            # asyncio as "exception was never retrieved" when the future is collected.
            if not done.cancelled() and (error := done.exception()) is not None and gave_up:
                log.warning("%s failed after its tick stopped waiting for it", name, exc_info=error)

        check = run_detached(work)
        check.add_done_callback(consume)
        self._checks[name] = check
        # Waited on, not awaited: a timeout must leave the worker's future pending until its thread returns.
        done, _ = await asyncio.wait({check}, timeout=OFF_LOOP_CHECK_SECONDS)
        if not done:
            gave_up = True
            log.warning("%s took over %.0f s", name, OFF_LOOP_CHECK_SECONDS)
            return nothing
        try:
            return check.result()
        except Exception:  # a check that cannot answer finds nothing, as documented
            log.exception("%s failed", name)
            return nothing

    def _forget_session(self, session_id: str) -> None:
        """Drops what each part keeps of a closed session, each on its own: one that raises keeps
        only its own state, not the others'."""
        for what, forget in (("window state", self.windows.forget_session), ("turn", self.status.forget_session),
                             ("pins", self.resolver.forget),
                             *((f"{adapter.harness.agent} state", adapter.forget) for adapter in self.adapters),
                             ("delivery state", self.deliverer.forget_session),
                             ("last key", self.typing.forget), ("prompt attribution", self.hook_router.forget_session),
                             ("program status shadow", self.program_status.forget)):
            with _logged(f"forgetting the {what} of closed session {session_id}"):
                forget(session_id)

    async def _read_usage(self, vendor: AgentKind, check: UsageCheck[Any]) -> None:
        # Account-wide, hence once per tick rather than per session, and before the iTerm2 check: the feed does not
        # depend on the terminal. On a worker thread, as the contexts are.
        def read() -> Any:
            try:
                return check.read()
            except Exception as error:  # noqa: BLE001 - distinguish a failed retrieval from absent telemetry
                return UsageReadFailure(str(error), int(self.clock()))

        found = await self.run_check(check.name, read, None)
        if isinstance(found, UsageReadFailure):
            if self.usage.failed(vendor, found.message, found.at):
                await self.publisher.usage_changed()
            return
        if found is None:
            return
        if self.usage.set(vendor, check.usage(found)):
            await self.publisher.usage_changed()

