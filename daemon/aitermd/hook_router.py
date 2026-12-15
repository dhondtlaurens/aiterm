"""Agent hook posts, turned into status and usage changes."""
from __future__ import annotations
import asyncio
import logging
from collections.abc import Awaitable, Callable
from typing import Any

from .agents.registry import HOOK_PARSERS, REPORTED_USAGE_PARSERS, STATUSLINE_PARSERS, USAGE_PARSERS
from .agents.adapter import Adapters, StatuslinePrep
from .events import HookEvent, TickState
from .publisher import Publisher
from .resolver import SessionResolver
from .status import StatusEngine
from .text import first_line
from .usage import UsageStore

log = logging.getLogger(__name__)
# The least time between two ticks that unplaced hooks ask for. A hook from an agent outside iTerm2
# (another terminal, an editor) never places however often it is retried, so without a floor each
# of its posts would cost a tick.
RETICK_SECONDS = 1.0
# How long a post that names its own tab keeps retrying against ticks while that tab is not yet
# classified as its agent. iTerm2 can take a few polls to name the job a launch typed: PI runs its
# launch prompt the moment it starts, and its `agent_start` would otherwise be lost for the turn.
PLACE_SECONDS = 5.0


class HookRouter:
    """Places each post on a tab through the resolver, tells the agent's adapter a post placed by evidence, applies the post
    to the status engine or the usage store, and publishes what changed. Knows nothing of HTTP or of
    iTerm2."""

    def __init__(self, resolver: SessionResolver, adapters: Adapters, status: StatusEngine, usage: UsageStore,
                 clock: Callable[[], float], publisher: Publisher,
                 tick: Callable[[], Awaitable[None]] | None = None, retick_seconds: float = RETICK_SECONDS,
                 place_seconds: float = PLACE_SECONDS):
        self.resolver, self.adapters = resolver, adapters
        self.status, self.usage, self.clock, self.publisher = status, usage, clock, publisher
        # `tick` re-reads iTerm2 into the registry: the service's own, which already shares one pass
        # between callers that ask together.
        self._tick, self._retick_seconds, self._place_seconds = tick, retick_seconds, place_seconds
        # The tick the next unplaced hook will wait for, until it starts reading; and when the last began.
        self._pending_tick: asyncio.Task[bool] | None = None
        self._last_tick_start = float("-inf")
        self._ticks: set[asyncio.Task[bool]] = set()
        self._stopped = False
        # Whether the prompt a tab submits now is one you typed there: you just pressed Return in it and AiTerm
        # pasted nothing into it meanwhile. The service sets it once its keystroke and delivery records exist.
        self.typed_by_you: Callable[[str], bool] = lambda _sid: False
        # The tabs whose conversation has submitted a prompt since it started: its first is AiTerm's launch prompt.
        self._prompted: set[str] = set()
        # Posts are placed and applied in the order they arrive: a launch's SessionStart before its first
        # prompt. Placing one can wait on a scan of Claude's session files, so each holds this, FIFO,
        # from placing to applying. Uncontended, taking it does not yield.
        self._in_order = asyncio.Lock()
        # Per source -- one agent's tab or conversation (`_source`) -- the last post to arrive, done once
        # it is placed or dropped. A post waits for the one before it from its source: one waiting for a
        # tick would otherwise let a newer post land first once the tick names the tab, and then land
        # over it -- a launch's agent_start over a quick Escape's settle.
        self._sources: dict[tuple[str, str], asyncio.Future[None]] = {}

    async def stop(self) -> None:
        """End shared retry ticks, including those shielded from a cancelled HTTP caller."""
        self._stopped = True
        pending = tuple(self._ticks)
        for task in pending:
            task.cancel()
        await asyncio.gather(*pending, return_exceptions=True)
        self._pending_tick = None

    async def report_usage(self, vendor: str, reading: dict[str, Any]) -> None:
        """A headless reviewer's account usage, as a task's own process reports it (`helper.reportUsage`): the
        windows it names, over the vendor's last reading. One that names none changes nothing."""
        if (usage := REPORTED_USAGE_PARSERS[vendor](reading, int(self.clock()))) is not None and self.usage.fill(vendor, usage):
            await self.publisher.usage_changed()

    async def handle_hook(self, path: str, body: dict[str, Any]) -> None:
        if (statusline := STATUSLINE_PARSERS.get(path)) is not None:
            agent, parse = statusline
            tick = parse(body, int(self.clock()))
            usage = tick.usage
            if usage and (usage.five_hour or usage.seven_day or usage.spend) and self.usage.set(agent, usage):
                await self.publisher.usage_changed()
            if (tick.context_percent is not None or tick.reports_context or tick.state is not None or tick.version
                    or tick.task_count is not None or tick.running_subagents is not None):
                async with self._in_order:
                    post = HookEvent(agent, None, tick.session_id, tick.cwd,
                                     iterm_session_id=tick.iterm_session_id,
                                     context_percent=tick.context_percent, context_tokens=tick.context_tokens, transcript=tick.transcript)
                    ticked = await self._place_and_apply(post, statusline=True, claims_conversation=tick.claims_conversation,
                                                         transcript_is_tabs=tick.transcript_is_tabs,
                                                         tick_state=tick.state,
                                                         cli_version=tick.version, task_count=tick.task_count,
                                                         running_subagents=tick.running_subagents)
                if ticked:
                    await self.publisher.session_changed(ticked)
            return None
        if (usage_parser := USAGE_PARSERS.get(path)) is not None and (reading := usage_parser(body, int(self.clock()))):
            vendor, usage = reading
            if self.usage.set(vendor, usage):
                await self.publisher.usage_changed()
            return None
        # Hooks report the agent's state; checkout removal belongs to the app.
        parser = HOOK_PARSERS.get(path)
        ev = parser(body) if parser else None
        if ev is None:
            return None
        loop = asyncio.get_running_loop()
        source, done = self._source(ev), loop.create_future()
        previous = self._sources.get(source) if source else None
        if source:
            self._sources[source] = done
        try:
            if previous is not None:
                await asyncio.shield(previous)
            changed = await self._place_in_order(ev)
        finally:
            done.set_result(None)
            if source and self._sources.get(source) is done:
                del self._sources[source]
        if changed is None:
            log.debug("hook for unknown session: %s %s", ev.agent, ev.cwd)
            return None
        await self.publisher.session_changed(changed)
        return None

    async def _place_in_order(self, ev: HookEvent) -> list[str] | None:
        """Places and applies `ev`. An unplaced post waits for a tick without holding up other sources'
        posts, then tries once more; one from a tab still read as a shell keeps trying for
        `place_seconds`, while iTerm2 names its job."""
        async with self._in_order:
            changed = await self._place_and_apply(ev)
        loop = asyncio.get_running_loop()
        deadline = loop.time() + (self._place_seconds if self._from_unnamed_tab(ev) else 0.0)
        while changed is None and await self._tick_for_unplaced():
            async with self._in_order:
                changed = await self._place_and_apply(ev)
            if loop.time() >= deadline:
                break
        return changed

    @staticmethod
    def _source(ev: HookEvent) -> tuple[str, str] | None:
        """Where a post comes from, as far as its order matters: the tab it names, else its agent's
        conversation. None when it names neither, and its order is the arrival order alone."""
        if ev.iterm_session_id:
            return ev.agent, "tab:" + ev.iterm_session_id.rpartition(":")[2]
        return (ev.agent, "conversation:" + ev.session_id) if ev.session_id else None

    def _from_unnamed_tab(self, ev: HookEvent) -> bool:
        """Whether the post carries the id of a tab the registry still reads as a plain shell: the agent
        runs there and only the tab's classification is behind. A tab that runs another agent is not
        waited on: an agent nested in it (a review a Claude runs) never becomes the tab's."""
        if ev.iterm_session_id is None:
            return False
        tab = self.status.reg.get(ev.iterm_session_id.rpartition(":")[2])
        return tab is not None and tab.agent == "shell"

    async def _place_and_apply(self, ev: HookEvent, *, statusline: bool = False, claims_conversation: bool = False,
                               transcript_is_tabs: bool = True,
                               tick_state: TickState | None = None, cli_version: str | None = None,
                               task_count: int | None = None,
                               running_subagents: tuple[str, ...] | None = None) -> list[str] | None:
        """The sessions `ev` changed, once placed on its tab; None when it places on none. `claims_conversation` and
        `transcript_is_tabs` are the status line's policies (`StatusLine`)."""
        sid, direct = await self._resolve_post(ev)
        if sid is None:
            return None
        adapter = self.adapters[ev.agent]
        tab = self.status.reg.get(sid)
        if not statusline:
            role = adapter.post_role(sid, tab, ev)
            if role == "subagent":
                return await adapter.apply_child_post(sid, ev)
            if role == "foreign":
                return []
        # Placed by evidence -- the agent's pid, or the tab id its hook carries -- rather than by a pin or
        # the directory, either of which can name a sibling tab.
        # The post came from the agent itself, so its cwd is the agent's — the only source
        # there is for an agent without a polled session file. What it runs, its conversation and where
        # that is written are the tab's only when the post was placed by evidence: another agent in the
        # same worktree, a headless review there, is placed by the directory alone.
        own = sid == direct
        changed: list[str] = []
        prep = StatuslinePrep()
        if statusline and own:
            prep = await adapter.prepare_statusline(sid, tab, ev, tick_state)
            if prep.dropped:
                return []
            tab = self.status.reg.get(sid)
            changed += adapter.statusline_identity(sid, ev, tick_state)
        # A hook post from a process that has not reported its status line yet names no conversation of the tab's.
        held = not statusline and adapter.awaits_statusline(sid, tab)
        conversation = ev.conversation_id if own and not statusline and not held else None
        transcript = ev.transcript if own and (not statusline or transcript_is_tabs) and not held else None
        if claims_conversation and transcript and tab is not None and tab.agent == ev.agent:
            # The PID-placed status line can name the first parent. Across a resume it can arrive
            # before the parent's hook, so never pair its path with a different known conversation.
            if tab.conversation_id is None:
                conversation = ev.session_id
            elif tab.conversation_id != ev.session_id:
                transcript = None
        context_percent = (adapter.statusline_context(sid, tab, own, tick_state, ev.context_percent) if statusline
                           else ev.context_percent)
        changed += self.status.apply_metadata(sid, context=context_percent, cwd=ev.cwd if not statusline else None,
                                              context_tokens=ev.context_tokens if own and statusline else None,
                                              clear_context_tokens=statusline and own,
                                              conversation=conversation, transcript=transcript,
                                              context_conversation=ev.conversation_id if own else None)
        # The version the CLI says it is, which delivery checks its verdict against, for its own tab only.
        if cli_version is not None and own:
            self.status.reg.set_cli_version(sid, cli_version)
        # What a status line says of the turn checks the hooks, for the tab it provably came from only.
        if tick_state is not None and own:
            read, evidence = adapter.statusline_state(sid, tab, tick_state, prep, task_count)
            changed += read
            if evidence is not None:
                changed += self.status.apply_evidence(sid, evidence)
        if (task_count is not None or running_subagents is not None) and own:
            changed += adapter.statusline_work(sid, task_count, running_subagents)
        if own and not held:
            ev = await adapter.before_event(sid, ev)
        # A new session forgets the tab's subagents and deferred completion — only for a tab the post
        # provably came from. A stale pin or a shared directory could otherwise wipe another tab's turn.
        starts_elsewhere = ev.kind == "sessionStart" and sid != direct
        if not starts_elsewhere:
            changed += self.status.apply_event(sid, ev)
            if ev.kind == "sessionStart" and ev.reason != "clear":
                self._prompted.discard(sid)
        if ev.submitted:
            changed += self._note_prompt(sid, ev.prompt)
        # Only the tab's own agent says what its turn answers: a sibling in the same directory has turns of its own.
        if own and not held and ev.turn is not None:
            changed += self.status.begin_turn(sid, ev.turn)
        return changed

    def forget_session(self, sid: str) -> None:
        self._prompted.discard(sid)

    def _note_prompt(self, sid: str, prompt: str | None) -> list[str]:
        """Records whether the prompt that started the tab's turn is yours (SessionInfo.your_prompt): never the first
        of its conversation, which AiTerm launched it with, even right after a Return (a folder-trust dialog's)."""
        first = sid not in self._prompted
        self._prompted.add(sid)
        yours = None if first or not self.typed_by_you(sid) else first_line(prompt) or "a prompt you typed"
        return [sid] if self.status.reg.set_your_prompt(sid, yours) else []

    async def _tick_for_unplaced(self) -> bool:
        """Waits for a tick that began after the caller's post arrived, so that a tab the registry
        still classifies as `shell` (an agent's first hooks come before the poll that sees it start)
        is read again. Every post that arrives before that tick starts shares it, and one that
        arrives while it runs shares the next, which waits out `retick_seconds` since this one began:
        at most one running and one waiting, however many posts come. False if there is no tick to
        wait for or it failed, and the post is then dropped as before."""
        if self._stopped or self._tick is None:
            return False
        if (task := self._pending_tick) is None:
            task = self._pending_tick = asyncio.get_running_loop().create_task(self._paced_tick(self._tick))
            self._ticks.add(task)
            task.add_done_callback(self._ticks.discard)
        return await asyncio.shield(task)

    async def _paced_tick(self, tick: Callable[[], Awaitable[None]]) -> bool:
        loop = asyncio.get_running_loop()
        try:
            if (wait := self._last_tick_start + self._retick_seconds - loop.time()) > 0:
                await asyncio.sleep(wait)
        finally:
            # From here a post that arrives is not covered by this tick, which has begun to read.
            self._pending_tick, self._last_tick_start = None, loop.time()
        try:
            await tick()
        except Exception:  # a failed tick must not break the hook; the poll retries itself
            log.warning("tick for an unplaced hook failed", exc_info=True)
            return False
        return True

    async def _resolve_post(self, ev: HookEvent) -> tuple[str | None, str | None]:
        agent, session_id = ev.agent, ev.session_id
        sid, direct = await self.resolver.resolve_with_evidence(agent, session_id, ev.cwd, ev.iterm_session_id)
        if sid is not None:
            self.resolver.bind(sid, agent, session_id)
            # Only a post placed by evidence says what the tab runs: a pin or the directory can name a sibling.
            if session_id and sid == direct:
                self.adapters[agent].placed_by_evidence(sid, session_id, ev)
        return sid, direct
