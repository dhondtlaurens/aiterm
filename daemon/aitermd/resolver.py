"""Places each agent post on the iTerm2 session it belongs to."""
from __future__ import annotations

import asyncio
import logging
from functools import partial

from .agents.adapter import Adapters
from .offload import run_detached
from .agents.harnesses import HARNESS_BY_AGENT
from .models import AgentKind, SessionInfo
from .sessions import SessionRegistry


SCAN_SECONDS = 1.0
log = logging.getLogger(__name__)


class SessionResolver:
    def __init__(self, registry: SessionRegistry, adapters: Adapters):
        self.registry, self.adapters = registry, adapters
        # (agent, the agent's own session id) -> the iTerm2 session it was last resolved to.
        self._pins: dict[tuple[str, str], str] = {}
        self._scan: asyncio.Future[int | None] | None = None

    @staticmethod
    def _scan_finished(agent: AgentKind, done: asyncio.Future[int | None]) -> None:
        if not done.cancelled() and (error := done.exception()) is not None:
            log.error("the %s pid scan failed", agent, exc_info=error)

    async def resolve_with_evidence(self, agent: AgentKind, session_id: str | None, cwd: str | None,
                              iterm_session_id: str | None = None) -> tuple[str | None, str | None]:
        """The placed tab and the directly evidenced tab, from one lookup. Hooks use the
        latter to decide whether conversation resets can safely affect the placed tab. A post placed
        by inference -- a pin, the directory -- goes only to a tab that runs no other conversation: one
        from another Claude in the worktree (a review tab not listed yet, a headless review) stays
        unplaced until its own tab is, rather than move a sibling's turn."""
        if (direct := await self.resolve_directly(agent, session_id, iterm_session_id)) is not None:
            return direct, direct
        if session_id and (pinned := self._pins.get((agent, session_id))):
            s = self.registry.get(pinned)
            if s is not None and s.agent == agent and _may_run(s, session_id):
                return pinned, None
        return self._by_cwd(cwd, agent, session_id), None

    async def resolve_directly(self, agent: AgentKind, session_id: str | None,
                         iterm_session_id: str | None = None) -> str | None:
        """The tab a post came from, by evidence rather than inference: the pid the agent's own files name
        (`placement="pid_file"`) or the tab id the hook carries. A pin or a directory match can be stale."""
        if (harness := HARNESS_BY_AGENT.get(agent)) is None:
            return None
        if harness.placement == "pid_file":
            if session_id:
                # Even a known file can live on a dead mount. Keep all file I/O off the loop,
                # under one deadline, and never overlap a scan whose worker is still running.
                pid = None
                adapter = self.adapters[agent]
                if self._scan is not None and not self._scan.done():
                    pid = adapter.known_pid(session_id)
                else:
                    scan = self._scan = run_detached(lambda: adapter.find_pid(session_id))
                    scan.add_done_callback(partial(self._scan_finished, agent))
                    done, _ = await asyncio.wait({scan}, timeout=SCAN_SECONDS)
                    if done:
                        try:
                            pid = scan.result()
                        except Exception:  # noqa: BLE001 - the completion callback reports the failure
                            pass
                if pid and (s := self.registry.by_job_pid(pid)):
                    return s.session_id
        elif iterm_session_id:
            # $ITERM_SESSION_ID includes a pane prefix (`w1t0p0:<uuid>`), while iTerm2's Python API
            # reports only the suffix as the session id.
            s = self.registry.get(iterm_session_id.rpartition(":")[2])
            if s is not None and s.agent == agent:
                return s.session_id
        return None

    def bind(self, iterm_session_id: str, agent: AgentKind, session_id: str | None) -> None:
        """Pins the agent's conversation to the tab a post was placed on."""
        if session_id:
            self._pins[(agent, session_id)] = iterm_session_id

    def forget(self, iterm_session_id: str) -> None:
        for key in [key for key, pinned in self._pins.items() if pinned == iterm_session_id]:
            del self._pins[key]

    def _by_cwd(self, cwd: str | None, agent: AgentKind, session_id: str | None) -> str | None:
        if not cwd:
            return None
        s = self.registry.most_recent([s for s in self.registry.by_cwd_and_agent(cwd, agent) if _may_run(s, session_id)])
        return s.session_id if s else None


def _may_run(tab: SessionInfo, session_id: str | None) -> bool:
    """Whether a post of conversation `session_id`, placed without evidence, can be the tab's: it runs no
    conversation its own hooks named yet, or this one. A subagent's posts carry its parent's session id."""
    return session_id is None or tab.conversation_id is None or tab.conversation_id == session_id
