"""Agent hook posts, turned into status and usage changes."""
from __future__ import annotations
import asyncio
import logging
import os
from collections.abc import Awaitable, Callable
from dataclasses import replace
from typing import Any

from .agents import HOOK_PARSERS, REPORTED_USAGE_PARSERS, STATUSLINE_PARSERS, USAGE_PARSERS
from .agents.agy import AgyReading, AgyTranscripts, classify_agy_post
from .agents.codex import CodexThreads
from .hook_events import HookEvent, TickState
from .models import AgentKind
from .offload import run_detached
from .publisher import Publisher
from .resolver import SessionResolver
from .status import STATUSLINE_SETTLE_SECONDS, Evidence, StatusEngine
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
# How long an Antigravity Stop waits for its transcript to say what still runs, read off the event loop.
AGY_READ_SECONDS = 1.0


def _first_line(prompt: str | None) -> str:
    """A prompt as run_status names it: its first line with text, cut to 200 characters."""
    line = next((line.strip() for line in (prompt or "").splitlines() if line.strip()), "")
    return line[:200] or "a prompt you typed"


class HookRouter:
    """Places each post on a tab through the resolver, binds a Codex tab's thread, applies the post
    to the status engine or the usage store, and publishes what changed. Knows nothing of HTTP or of
    iTerm2."""

    def __init__(self, resolver: SessionResolver, codex_threads: CodexThreads, status: StatusEngine, usage: UsageStore,
                 clock: Callable[[], float], publisher: Publisher,
                 tick: Callable[[], Awaitable[None]] | None = None, retick_seconds: float = RETICK_SECONDS,
                 place_seconds: float = PLACE_SECONDS, agy_transcripts: AgyTranscripts | None = None):
        self.resolver, self.codex_threads = resolver, codex_threads
        # Shared with the tick's reading, which carries on from where a Stop's read stopped.
        self.agy_transcripts = agy_transcripts or AgyTranscripts(lambda: self.clock())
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
            if (tick.context_percent is not None or "context_window" in body or tick.state is not None or tick.version
                    or tick.task_count is not None or tick.running_subagents is not None):
                async with self._in_order:
                    post = HookEvent(agent, None, tick.session_id, tick.cwd,
                                     iterm_session_id=tick.iterm_session_id,
                                     context_percent=tick.context_percent, context_tokens=tick.context_tokens, transcript=tick.transcript)
                    ticked = await self._place_and_apply(post, body, statusline=True, tick_state=tick.state,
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
            changed = await self._place_in_order(ev, body)
        finally:
            done.set_result(None)
            if source and self._sources.get(source) is done:
                del self._sources[source]
        if changed is None:
            log.debug("hook for unknown session: %s %s", ev.agent, ev.cwd)
            return None
        await self.publisher.session_changed(changed)
        return None

    async def _place_in_order(self, ev: HookEvent, body: dict[str, Any]) -> list[str] | None:
        """Places and applies `ev`. An unplaced post waits for a tick without holding up other sources'
        posts, then tries once more; one from a tab still read as a shell keeps trying for
        `place_seconds`, while iTerm2 names its job."""
        async with self._in_order:
            changed = await self._place_and_apply(ev, body)
        loop = asyncio.get_running_loop()
        deadline = loop.time() + (self._place_seconds if self._from_unnamed_tab(ev) else 0.0)
        while changed is None and await self._tick_for_unplaced():
            async with self._in_order:
                changed = await self._place_and_apply(ev, body)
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

    async def _place_and_apply(self, ev: HookEvent, body: dict[str, Any], *, statusline: bool = False,
                               tick_state: TickState | None = None, cli_version: str | None = None,
                               task_count: int | None = None,
                               running_subagents: tuple[str, ...] | None = None) -> list[str] | None:
        """The sessions `ev` changed, once placed on its tab; None when it places on none."""
        sid, direct = await self._resolve_post(ev.agent, ev.session_id, ev.cwd, ev.iterm_session_id, ev.event_name)
        if sid is None:
            return None
        tab = self.status.reg.get(sid)
        if not statusline and ev.agent == "agy":
            role = classify_agy_post(
                ev,
                tab.conversation_id if tab is not None else None,
                statusline_conversation=self.status.agy_statusline_conversation(sid),
                tab_busy=self.status.agy_tab_busy(sid),
                known_children=self.status.child_ids(sid),
            )
            if role == "subagent":
                return await self._apply_agy_subagent(sid, ev)
            if role == "foreign":
                return []
        # Placed by evidence -- the agent's pid, or the tab id its hook carries -- rather than by a pin or
        # the directory, either of which can name a sibling tab.
        # The post came from the agent itself, so its cwd is the agent's — the only source
        # there is for a Codex or PI session, neither of which has a polled session file. What it
        # runs, its conversation and where that is written are the tab's only when the post was placed
        # by evidence: another agent in the same worktree, a headless review there, is placed by the
        # directory alone.
        own = sid == direct
        changed: list[str] = []
        # Before a direct (non-held) missed-Stop transition from working/needsInput to done — or on the first
        # corroborated status line of an adopted/restarted agy tab — read the transcript off-loop BEFORE
        # marking the process corroborated or applying its metadata/state, so a concurrent `window.close`
        # or snapshot during the await never observes an idle corroborated tab while an unanswered
        # `ask_question` or background task is still being checked.
        agy_reading: AgyReading | None = None
        agy_read_attempted = False
        agy_read_path: str | None = None
        if statusline and own and ev.agent == "agy" and tick_state == "done" and tab is not None:
            was_known = self.status.agy_state_known(sid)
            same_or_first = (tab.conversation_id is None or ev.session_id is None
                             or tab.conversation_id == ev.session_id)
            read_path = tab.transcript if (same_or_first and tab.transcript is not None) else ev.transcript
            turn = self.status.turn(sid)
            outside_settle = turn is None or self.clock() - turn.hook_at >= STATUSLINE_SETTLE_SECONDS
            needs_fresh_read = (
                same_or_first and read_path is not None and (
                    (tab.state in ("working", "needsInput") and outside_settle)
                    or (not was_known and (turn is None or not turn.agy_transcript_read))
                )
            )
            if needs_fresh_read and read_path is not None:
                pre_pid = tab.job_pid
                agy_read_attempted = True
                agy_read_path = read_path
                agy_reading = await self._read_agy(read_path)
                tab = self.status.reg.get(sid)
                if tab is None or tab.agent != "agy" or tab.job_pid != pre_pid:
                    return []
        if statusline and own and ev.agent == "agy" and (tick_state is not None or self.status.agy_state_known(sid)):
            changed += self.status.apply_agy_statusline_identity(sid, ev.session_id, ev.transcript)
        awaiting_agy_statusline = (
            not statusline and ev.agent == "agy"
            and tab is not None and tab.conversation_id is None
            and self.status.agy_awaiting_statusline(sid)
        )
        conversation = ev.conversation_id if own and not statusline and not awaiting_agy_statusline else None
        transcript = ev.transcript if own and not (statusline and ev.agent == "agy") and not awaiting_agy_statusline else None
        if statusline and transcript and ev.agent == "claude" and tab is not None and tab.agent == "claude":
            # The PID-placed status line can name the first parent. Across a resume it can arrive
            # before the parent's hook, so never pair its path with a different known conversation.
            if tab.conversation_id is None:
                conversation = ev.session_id
            elif tab.conversation_id != ev.session_id:
                transcript = None
        context_percent = ev.context_percent
        if statusline and ev.agent == "agy":
            if not self.status.agy_state_known(sid) and (not own or tick_state is None):
                # Startup packets (such as `agent_state: "authenticating"`) or indirect cwd-matched sibling
                # packets report `used_percentage: 0` before this tab's own TUI has reported a usable turn
                # state. Leave `context_percent` unset until corroborated so Swift's `isUncorroboratedAgy`
                # does not treat the tab as ready prematurely.
                context_percent = None
            elif own and tick_state is not None and context_percent is None and tab is not None and tab.context_percent is None:
                # A healthy agy TUI at its initial blank prompt sends used_percentage=0 with empty conversation_id;
                # keep context_percent populated on any corroborated status-line post so Swift distinguishes a quiet
                # initial agy tab from an uncorroborated restarted process.
                context_percent = 0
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
            if statusline and ev.agent == "agy":
                changed += self.status.mark_agy_state_known(sid)
            effective_state = tick_state
            if ev.agent == "agy" and tick_state == "done":
                if agy_read_attempted:
                    if agy_reading is not None:
                        changed += self.status.apply_agy_reading(sid, agy_reading)
                    elif ((tab is not None and tab.state in ("working", "needsInput"))
                          or (task_count or 0) > 0
                          or (agy_read_path is not None and os.path.exists(agy_read_path))):
                        # Missed-Stop transition, positive task count, or timed-out/unreadable existing transcript
                        # on adoption: hold a fallback until a subsequent tick succeeds. A non-existent transcript
                        # on an adopted post-/clear idle tab with task_count == 0 has no transcript to wait on.
                        self.status.mark_agy_missed_stop_unreadable(sid)
                if self.status.agy_asking(sid):
                    effective_state = "needsInput"
            changed += self.status.apply_evidence(sid, Evidence(effective_state, self.clock(), "agy_statusline"))
        if (task_count is not None or running_subagents is not None) and own:
            changed += self.status.apply_agy_statusline_work(sid, task_count, running_subagents)
        # An Antigravity Stop names no work; its transcript says what still runs when the Stop says something does.
        if (ev.agent == "agy" and ev.event_name == "Stop" and ev.fully_idle is False
                and own and ev.transcript and not awaiting_agy_statusline):
            if (reading := await self._read_agy(ev.transcript)) is not None:
                ev = replace(ev, background_work=self.status.agy_stop_work(sid, reading))
        # A new session forgets the tab's subagents and deferred completion — only for a tab the post
        # provably came from. A stale pin or a shared directory could otherwise wipe another tab's turn.
        starts_elsewhere = ev.kind == "sessionStart" and sid != direct
        if not starts_elsewhere:
            changed += self.status.apply_event(sid, ev)
            if ev.kind == "sessionStart" and body.get("source") != "clear":
                self._prompted.discard(sid)
        if ev.event_name == "UserPromptSubmit":
            changed += self._note_prompt(sid, ev.prompt)
        return changed

    async def _apply_agy_subagent(self, sid: str, ev: HookEvent) -> list[str]:
        """An Antigravity subagent's post, from its parent's tab (agents.agy.is_subagent_post): a child of the tab's
        turn, never the tab's own conversation or state. It counts from its start or any model call, and ends with a
        Stop that leaves nothing of its own running; one that does (`fullyIdle: false`) keeps it counted."""
        child = ev.session_id
        if ev.kind in ("sessionStart", "working"):
            return [] if child in self.status.child_ids(sid) else self.status.subagent_started(sid, child)
        if ev.event_name == "Stop" and ev.fully_idle is True:
            changed: list[str] = []
            turn = self.status.turn(sid)
            tab = self.status.reg.get(sid)
            if (tab is not None and tab.transcript is not None and turn is not None
                    and turn.deferred_done and child in turn.children and len(turn.children) == 1):
                if (reading := await self._read_agy(tab.transcript)) is not None:
                    changed += self.status.apply_agy_reading(sid, reading)
                else:
                    self.status.mark_agy_missed_stop_unreadable(sid)
            changed += self.status.subagent_stopped(sid, child)
            return list(dict.fromkeys(changed))
        return []

    async def _read_agy(self, path: str) -> AgyReading | None:
        """An Antigravity transcript, read off the event loop; None if it cannot be read in AGY_READ_SECONDS."""
        reading = run_detached(lambda: self.agy_transcripts.read(path))
        # A read that outlives the wait still settles; its failure is retrieved here, not reported as unretrieved.
        reading.add_done_callback(lambda done: done.cancelled() or done.exception())
        done, _ = await asyncio.wait({reading}, timeout=AGY_READ_SECONDS)
        if not done or reading.exception() is not None:
            log.warning("reading the Antigravity transcript %s failed or took over %.0f s", path, AGY_READ_SECONDS)
            return None
        return reading.result()

    def forget_session(self, sid: str) -> None:
        self._prompted.discard(sid)

    def _note_prompt(self, sid: str, prompt: str | None) -> list[str]:
        """Records whether the prompt that started the tab's turn is yours (SessionInfo.your_prompt): never the first
        of its conversation, which AiTerm launched it with, even right after a Return (a folder-trust dialog's)."""
        first = sid not in self._prompted
        self._prompted.add(sid)
        yours = None if first or not self.typed_by_you(sid) else _first_line(prompt)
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

    async def _resolve_post(self, agent: AgentKind, session_id: str | None, cwd: str | None,
                      iterm_session_id: str | None = None, hook_event: str | None = None) -> tuple[str | None, str | None]:
        sid, direct = await self.resolver.resolve_with_evidence(agent, session_id, cwd, iterm_session_id)
        if sid is not None:
            self.resolver.bind(sid, agent, session_id)
            # Only a post placed by evidence says which thread the tab runs: a pin or the directory can name a sibling.
            if agent == "codex" and session_id and sid == direct:
                self.codex_threads.bind(sid, session_id, hook_event)
        return sid, direct
