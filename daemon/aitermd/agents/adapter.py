"""The adapter protocol: what AiTerm asks of each agent CLI it drives. One adapter per harness, in its module under
`agents/`, holds everything AiTerm knows about that CLI -- its payloads, files, screens and rules -- and turns them into
AiTerm events, which the status engine, the hook router and the service take without knowing which agent sent them.

Every hook defaults to doing nothing, so an adapter implements only what its harness has. A new harness is one more
module with its adapter, its registration in `agents/registry.py`, and its row in `agents/harnesses.py`.

What an adapter knows of its CLI without any state -- its parsers, its tab variables, its MCP hooks, its rules -- lives
on the class, so the hook server, the bridge and the engine read it without an instance. What it keeps (files it
reads, threads it remembers) lives on the instance `Service` builds, one per harness (`Adapters`).
"""
from __future__ import annotations

from collections.abc import Callable, Iterator, Mapping
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, ClassVar, Generic, Literal, NamedTuple, TypeVar

from ..events import HookEvent, StatusLine, TickState
from ..models import AgentKind, BackgroundJob, Harness, RawSession, SessionInfo, State, Usage

if TYPE_CHECKING:
    from ..corroboration import ReadPlan
    from ..iterm_port import ItermPort
    from ..sessions import SessionRegistry
    from ..status import Evidence, StatusEngine, Turn


@dataclass(frozen=True, slots=True)
class AdapterContext:
    """What an adapter is built with: the service's registry, status engine, iTerm2 port and wall clock."""
    registry: SessionRegistry
    status: StatusEngine
    iterm: ItermPort
    clock: Callable[[], float]


T = TypeVar("T")
# The tick's reads by phase, each phase's in `agents.harnesses.HARNESSES` order, in the order the service runs them: turn
# boundaries, children, shells and stops before the test-activity read, transcript work after it.
TickPhase = Literal["turn boundaries", "children", "shells", "stops", "transcript work"]
PHASES_BEFORE_TESTS: tuple[TickPhase, ...] = ("turn boundaries", "children", "shells", "stops")
PHASES_AFTER_TESTS: tuple[TickPhase, ...] = ("transcript work",)


class TickRead(NamedTuple):
    """One of an adapter's reads in a tick phase: what its step is called when it fails, and its plan, built when its
    turn comes so that it sees what the reads before it applied."""
    label: str
    plan: Callable[[], ReadPlan[Any]]


@dataclass(frozen=True, slots=True)
class UsageCheck(Generic[T]):
    """An account-wide usage read: its check's name (`Service.run_check`), the read, run on a worker thread (None when
    nothing is written), and the usage what it read says."""
    name: str
    read: Callable[[], T | None]
    usage: Callable[[T], Usage]


# A hook post's place on the tab it was placed on: the tab's own conversation's, a child's of its turn, or a foreign
# process's (a nested headless run) that the tab ignores.
PostRole = Literal["own", "subagent", "foreign"]


@dataclass(frozen=True, slots=True)
class StatuslinePrep:
    """What an adapter read before a status line from the tab itself is applied: `dropped` when the tab changed under
    the read and the post goes nowhere; `native`, what the adapter keeps for its `statusline_state`."""
    dropped: bool = False
    native: Any = None


@dataclass(frozen=True, slots=True)
class McpHook:
    """A hook the CLI delivers as an MCP tool call to the hook server's `/mcp` route rather than as a post: the tool's
    name and description, and the hook route its arguments are delivered to as a post's body."""
    name: str
    description: str
    route: str


class TurnState:
    """The part of an adapter the status engine holds: what it keeps of each tab beside the engine's turn, and its say
    at each point the engine applies something to a tab. The engine builds one per harness (`Adapter.turn_state`),
    and asks the one of the event's or the tab's agent; the lifecycle hooks go to every one. A hook says nothing by
    default."""

    def __init__(self, engine: StatusEngine) -> None:
        self.engine = engine

    # -- events --------------------------------------------------------------------------------------
    def admits_session_start(self, session_id: str, ev: HookEvent) -> bool:
        """Whether a session start begins the tab's conversation, or is dropped."""
        return True

    def event_landing(self, session_id: str, ev: HookEvent, turn: Turn) -> bool:
        """A working, needs-input or done event, once the engine stamped the turn and set what stopped it: whether the
        engine applies it, or drops it here."""
        return True

    def work_noted(self, session_id: str, ev: HookEvent, turn: Turn, work: tuple[BackgroundJob, ...] | None) -> None:
        """The work the event leaves the tab waiting on (its subagents' that the engine counts), None when it says
        none."""

    def state_landed(self, session_id: str) -> bool:
        """The engine landed a state on the tab -- a done, a child's end, a settled reading: bring what the adapter
        keeps of the tab's work in line. Says whether the tab changed."""
        return False

    # -- evidence ------------------------------------------------------------------------------------
    def status_working(self, session_id: str, turn: Turn) -> None:
        """The tab's status line said working, and the engine believed it."""

    def settle_ready(self, session_id: str, held: Evidence, turn: Turn | None) -> bool:
        """Whether a held status-line reading may settle now, when the tick requires its reads to have caught up."""
        return True

    def settled_state(self, session_id: str, state: State) -> State:
        """The state a held reading settles to."""
        return state

    # -- the process ---------------------------------------------------------------------------------
    def process_refusal(self, session_id: str) -> str | None:
        """Why text may not yet be typed into, or the tab closed under, the tab's process, which the adapter has not
        confirmed as the CLI's own; None once it may."""
        return None

    def exited(self, session_id: str) -> None:
        """The tab's agent exited, and the tab is a shell again."""

    def forget(self, session_id: str) -> None:
        """The tab closed."""


class Adapter:
    """One agent CLI, as AiTerm drives it. `harness` is its row in `agents.harnesses.HARNESSES`."""
    harness: ClassVar[Harness]
    # Whether work the process started before AiTerm saw its conversation is the conversation's: the engine keeps the
    # time it first observed the process (`StatusEngine.observe_process`) until the CLI names its conversation, and
    # takes that time as the turn's work boundary.
    adopts_work: ClassVar[bool] = False
    # The tab's user variables the adapter keeps its own state in, read with every snapshot (`RawSession.user_vars`).
    tab_variables: ClassVar[tuple[str, ...]] = ()
    # The hooks the CLI delivers over MCP.
    mcp_hooks: ClassVar[tuple[McpHook, ...]] = ()
    # What the status engine holds for it.
    turn_state: ClassVar[type[TurnState]] = TurnState
    # Whether a tab that turns into this agent, or out of it, on the same process (a shell's exec) starts a new turn,
    # as a new process does.
    resets_on_reclassification: ClassVar[bool] = False

    def __init__(self, context: AdapterContext) -> None:
        self.context = context

    # -- parse -----------------------------------------------------------------------------------------
    @staticmethod
    def parse_hook(body: dict[str, Any]) -> HookEvent | None:
        """A post to the harness's hook route, as an AiTerm event; None when it says nothing AiTerm reads."""
        return None

    @staticmethod
    def parse_statusline(body: dict[str, Any], now: int) -> StatusLine:
        """A post to its status-line route (`Harness.statusline_route`), stamped `now`: a harness with that route
        implements it."""
        raise NotImplementedError("this harness has no status line")

    @staticmethod
    def parse_usage(body: dict[str, Any], now: int) -> tuple[str, Usage] | None:
        """Account usage a hook post carries, as the vendor whose footer it fills and its usage; None when the post
        carries none, and it is then read as a hook."""
        return None

    @staticmethod
    def parse_reported_usage(reading: Any, now: int) -> Usage | None:
        """The vendor's account usage as a task's own process reports it (`helper.reportUsage`), in the form the
        harness's headless CLI prints it, which draws no status line; None when it names no window. A harness that
        implements it accepts such reports."""
        return None

    # -- place -----------------------------------------------------------------------------------------
    def known_pid(self, conversation: str) -> int | None:
        """For a `pid_file` harness: the process id already known to run `conversation`, without file I/O."""
        return None

    def find_pid(self, conversation: str) -> int | None:
        """For a `pid_file` harness: the process id that runs `conversation`, read from the CLI's files. Blocking:
        the resolver runs it on a worker thread."""
        return None

    def placed_by_evidence(self, session_id: str, conversation: str, ev: HookEvent) -> None:
        """A post of `conversation` was placed on the tab by evidence (its process id, the tab id it carries)."""

    # -- post ------------------------------------------------------------------------------------------
    # The hook router asks these of the post's agent's adapter once the post is placed, in this order.
    def post_role(self, session_id: str, tab: SessionInfo | None, ev: HookEvent) -> PostRole:
        """A hook post's role on the tab it was placed on."""
        return "own"

    async def apply_child_post(self, session_id: str, ev: HookEvent) -> list[str]:
        """A hook post whose role is `subagent`, as a child of the tab's turn. Returns the tabs it changed."""
        return []

    async def prepare_statusline(self, session_id: str, tab: SessionInfo | None, ev: HookEvent,
                                 tick_state: TickState | None) -> StatuslinePrep:
        """Before a status line from the tab itself is applied: what must be read first, off the event loop, so that
        nothing that runs during the read sees the line half applied."""
        return StatuslinePrep()

    def statusline_identity(self, session_id: str, ev: HookEvent, tick_state: TickState | None) -> list[str]:
        """The conversation a status line from the tab itself names, where the adapter keeps it."""
        return []

    def awaits_statusline(self, session_id: str, tab: SessionInfo | None) -> bool:
        """Whether a hook post may not yet name the tab's conversation or transcript: the tab's process has not
        reported its status line yet."""
        return False

    def statusline_context(self, session_id: str, tab: SessionInfo | None, own: bool, tick_state: TickState | None,
                           context_percent: int | None) -> int | None:
        """The context fill a status line gives the tab; `own` when it came from the tab itself."""
        return context_percent

    def statusline_state(self, session_id: str, tab: SessionInfo | None, tick_state: TickState,
                         prep: StatuslinePrep, task_count: int | None) -> tuple[list[str], Evidence | None]:
        """What the turn state a status line from the tab itself reports says: the tabs that changed while it was
        read, and the evidence the engine weighs."""
        return [], None

    def statusline_work(self, session_id: str, task_count: int | None,
                        running_subagents: tuple[str, ...] | None) -> list[str]:
        """The background commands and subagents a status line from the tab itself counts."""
        return []

    async def before_event(self, session_id: str, ev: HookEvent) -> HookEvent:
        """A post from the tab itself, before the engine applies it: what the post leaves unsaid, read where the CLI
        writes it."""
        return ev

    # -- lifecycle -------------------------------------------------------------------------------------
    def process_changed(self, session_id: str, old: AgentKind | None, new: AgentKind, new_process: bool,
                        since: float) -> None:
        """The tab's process started or was replaced (`new_process`), or the tab turned from agent `old` into `new`
        on the same one, after the engine reset its turn. Goes to every adapter, the tab's agent already `new`.
        `since` is the earliest its work can have begun."""

    def forget(self, session_id: str) -> None:
        """The tab closed: drop what the adapter keeps for it."""

    # -- tick ------------------------------------------------------------------------------------------
    def tick_started(self) -> None:
        """A tick begins, before its usage reads and the iTerm2 check."""

    def usage_check(self) -> UsageCheck[Any] | None:
        """The account's usage, read once per tick before the iTerm2 check: it does not depend on the terminal."""
        return None

    def snapshot_evidence(self, session: SessionInfo, at: float) -> Evidence | None:
        """What the tab's snapshot itself, taken at `at`, says of its turn (its title), weighed with the other
        corroborating evidence."""
        return None

    def snapshot_read(self, sessions: list[SessionInfo]) -> None:
        """The tick's snapshot is in the registry and announced: note what this tick's reads go by."""

    def identity_plan(self, sessions: list[SessionInfo], screens: list[str]) -> ReadPlan[Any] | None:
        """The read of the files that say which conversation each tab runs. A tab whose file says it may show the
        CLI's folder-trust dialog is added to `screens`."""
        return None

    def trust_screens(self, sessions: list[SessionInfo]) -> list[str]:
        """The tabs whose screen may show the CLI's folder-trust dialog, where the screen is the only sign of it."""
        return []

    def tick_reads(self, phase: TickPhase, sessions: list[SessionInfo]) -> tuple[TickRead, ...]:
        """The adapter's reads in `phase`."""
        return ()

    def restore(self, raw: list[RawSession]) -> list[str]:
        """After every registry snapshot, before opened tabs are announced: take back what the adapter kept on the
        tabs' variables. Returns the tabs whose row that changed."""
        return []

    async def after_tick(self, sessions: list[SessionInfo]) -> None:
        """Once the tick has read and settled every tab: keep on the tabs' variables what `restore` takes back."""

    # -- transport -------------------------------------------------------------------------------------
    def configure(self, params: Mapping[str, Any]) -> None:
        """Takes the adapter's own `workspace.snapshot` params, before the snapshot's tick; raises `RpcError` on a bad
        one."""

    def snapshot_fields(self) -> dict[str, Any]:
        """The adapter's own fields of the `workspace.snapshot` reply."""
        return {}


class Adapters:
    """The service's adapters, one per harness, in `agents.harnesses.HARNESSES` order. A tab's agent without one (a shell) finds
    the base adapter, which does nothing."""

    def __init__(self, adapters: tuple[Adapter, ...], fallback: Adapter):
        self._all, self._fallback = adapters, fallback
        self._by_agent: dict[AgentKind, Adapter] = {a.harness.agent: a for a in adapters}

    def __iter__(self) -> Iterator[Adapter]:
        return iter(self._all)

    def __getitem__(self, agent: AgentKind) -> Adapter:
        return self._by_agent.get(agent, self._fallback)

    def for_session(self, registry: SessionRegistry, session_id: str) -> Adapter:
        """The adapter of the tab's current agent."""
        session = registry.get(session_id)
        return self[session.agent] if session is not None else self._fallback

    def configure(self, params: Mapping[str, Any]) -> None:
        for adapter in self._all:
            adapter.configure(params)

    def snapshot_fields(self) -> dict[str, Any]:
        return {key: value for adapter in self._all for key, value in adapter.snapshot_fields().items()}
