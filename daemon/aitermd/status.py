from __future__ import annotations

import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field, replace
from typing import TYPE_CHECKING, Any, Literal

from .events import HookEvent, ShellReading, TranscriptTail, TurnStart
from .job_runs import JobRuns
from .models import AgentKind, BackgroundJob, JobRun, State, StoppedOn, TranscriptWork, TurnInfo, TurnOrigin
from .screens import shows_trust_prompt as shows_trust_prompt
from .sessions import SessionRegistry
from .text import first_line

if TYPE_CHECKING:
    from .agents.adapter import Adapter, TurnState
# The states a tick's evidence can claim of a turn.
EvidenceState = Literal["working", "needsInput", "done"]
# How long after a hook evidence with a settle window is not believed to say working or done: its
# source runs on the same change of state, and its report can land after the hook's while still
# describing the moment before. Needs input is believed at once: it may be reported once only, and no
# hook follows it faster than a person answers.
STATUSLINE_SETTLE_SECONDS = 1.0


@dataclass(frozen=True, slots=True)
class EvidenceRules:
    """How evidence from one source ranks against the hooks. Each agent module under `agents/` attaches
    its source's rules to the evidence it emits; the engine applies the rules, never the source's name.

    - `after_hook`: believed only when newer than the last hook.
    - `ends_only_active_turn`: done changes only a turn under way, or one a child holds open.
    - `children_keep_working`: with children running, done becomes working (deferring the turn's end),
      it cannot cover a request for input, and busy proves no recovery of the parent.
    - `boundary`: an explicit turn boundary, believed only when newer than the last hook and the last
      boundary; like a hook, it supersedes the state a prompt interrupted.
    - `seen_working_first`: its saying done ends a turn only once it said working since the last hook.
    - `settle_window`: working or done within `STATUSLINE_SETTLE_SECONDS` of a hook is held, not
      dropped, and lands once the window passes; needs input is believed at once; it moves only
      between needs input and working or idle, and to done only from a turn under way."""
    after_hook: bool = False
    ends_only_active_turn: bool = False
    children_keep_working: bool = False
    boundary: bool = False
    seen_working_first: bool = False
    settle_window: bool = False


@dataclass(frozen=True, slots=True)
class Evidence:
    """What a corroborating source read on the tick says of a session's turn: the state it claims,
    the wall-clock time it speaks for, and its source's rules, which decide how it ranks against the
    hooks."""
    state: EvidenceState
    at: float
    rules: EvidenceRules


@dataclass(slots=True)
class _Child:
    """A running subagent. `transcript` is where a Claude child writes (None for the other
    harnesses), `started_at` the wall clock at its latest SubagentStart. `stopped_at` is when
    its latest SubagentStop came, on the monotonic clock, None while none has: the transcript
    says whether it ended the child."""
    transcript: str | None
    started_at: float
    stopped_at: float | None = None
    label: str = "Subagent"
    conversation: str | None = None
    generation: int = 0
    accepts_labels: bool = True
    display_label: str | None = None


@dataclass(slots=True)
class Turn:
    """What the engine remembers of one session's turn, beside the state the registry holds. Made on
    the first event that needs it, and forgotten whole when the conversation ends (`reset_turn`)."""
    # When a hook last said what the turn is doing. The tick's corroborating signals lag the hooks:
    # a session file written before then speaks for an earlier moment.
    hook_at: float = float("-inf")
    # Whether evidence that must be seen working first has said working since the last hook said so: a
    # source that shows a turn a moment after the hook (a spinner) does not end it by not showing it yet.
    seen_working: bool = False
    # The last turn boundary applied, or the session's start; an unchanged boundary never restores
    # stale state.
    boundary_at: float = float("-inf")
    # The subagents running, by id.
    children: dict[str, _Child] = field(default_factory=dict)
    # A repeated child id may still have cached metadata for its previous run: use its
    # native type/Stop fallback rather than guessing which assignment a label belongs to.
    child_history: dict[str, float] = field(default_factory=dict)
    child_generation: int = 0
    # A hook, title or session file said the foreground turn ended while a child still runs: the
    # last child to stop finishes the change.
    deferred_done: bool = False
    # The state an open PI prompt interrupted: closing the last prompt puts it back. PI can open a
    # prompt over another, so how many are open is counted.
    before_prompt: State | None = None
    prompts_open: int = 0
    # Earliest transcript evidence belonging to this run, from SessionStart or process adoption.
    work_since: float | None = None
    shell_snapshot: tuple[BackgroundJob, ...] | None = None
    shell_snapshot_at: float = float("-inf")
    shell_snapshot_valid: bool = True
    # The conversation's jobs as runs: what its agent's record says, None until read, and the counted subagents.
    read_runs: tuple[JobRun, ...] | None = None
    child_runs: JobRuns = field(default_factory=JobRuns)
    # A short run can end before the background reader sees its transcript.
    child_identity: object = field(default_factory=object, compare=False)
    child_files: dict[str, str] = field(default_factory=dict)
    # Since when `read_runs` is complete (SessionInfo.jobs_from).
    read_from: float | None = None
    # The port each run's processes listen on, by its id and start: no agent's record knows it.
    ports: dict[tuple[str, float], int] = field(default_factory=dict)
    # What the tab's adapter keeps of this turn beside the engine's (`TurnState`), forgotten with it.
    adapter: Any = None


class StatusEngine:
    def __init__(self, registry: SessionRegistry, clock: Callable[[], float],
                 monotonic: Callable[[], float] = time.monotonic):
        self.reg = registry
        # `clock` is the wall clock, which a hook's stamp must share with a session file's mtime;
        # `monotonic` orders SubagentStop against the transcript read's start.
        self._clock, self._monotonic = clock, monotonic
        self._turns: dict[str, Turn] = {}
        self._turns_begun = 0
        # First observation of a process whose adapter adopts the work it started before naming its conversation
        # (`Adapter.adopts_work`), while still eligible. A SessionStart or a switch away from its initial conversation
        # retires this fallback.
        self._observed_at: dict[str, float] = {}
        # The conversation each tab's context fill was read from, where the reading named one: a change
        # of conversation clears a fill only when it was another conversation's.
        self._context_of: dict[str, str] = {}
        # When the subagents' transcripts were last asked for (subagent_transcripts), on the monotonic clock: the read
        # that answers began then, and cannot say a SubagentStop that came after it stands.
        self._asked_at = float("-inf")
        # The sessions whose row a folder-trust dialog holds at needs input. Not a turn's: the dialog
        # belongs to the tab until it closes, and comes before any conversation.
        self._trust_prompts: set[str] = set()
        # Each tab's latest Antigravity status-line reading the settle window held back
        # (STATUSLINE_SETTLE_SECONDS), with the row's state then: a hook or a newer reading replaces it,
        # and the tick applies it once the window has passed (settle_held_ticks), so a lost Stop cannot
        # leave a row working -- unless the row has moved on since, as a done row the person opened.
        self._held_ticks: dict[str, tuple[Evidence, State]] = {}
        # What each harness's adapter keeps beside the engine's turns, and its say as the engine applies things.
        self._turn_states, self._no_turn_state = _turn_states(self)

    def now(self) -> float:
        """Current wall-clock time on the engine's clock."""
        return self._clock()

    def turn(self, session_id: str) -> Turn | None:
        """What the engine remembers of the session's turn, if anything: a view for inspection, by a
        test or a diagnosis, and not to be changed through. The engine's own methods change it, and an
        adapter's turn state (`turn_state`) through `ensure_turn`."""
        return self._turns.get(session_id)

    def _turn(self, session_id: str) -> Turn:
        if (turn := self._turns.get(session_id)) is None:
            turn = self._turns[session_id] = Turn()
        return turn

    def ensure_turn(self, session_id: str) -> Turn:
        """The session's turn, made if it has none: for an adapter's turn state, which keeps its own beside it."""
        return self._turn(session_id)

    def turn_state(self, agent: AgentKind) -> TurnState:
        """What the agent's adapter keeps beside the engine's turns (`Adapter.turn_state`)."""
        return self._turn_states.get(agent, self._no_turn_state)

    def held(self, session_id: str) -> bool:
        """Whether a status-line reading the settle window held back waits for the session."""
        return session_id in self._held_ticks

    def drop_held(self, session_id: str) -> None:
        """Forgets the session's held status-line reading: something newer said what the turn does."""
        self._held_ticks.pop(session_id, None)

    def observe_process(self, session_id: str, since: float) -> None:
        """Remember the fallback boundary of a process that adopts its work, until it names its own transcript."""
        self._observed_at[session_id] = since

    def confirm_process_start(self, session_id: str, started_at: float) -> list[str]:
        """Use the start the process's own file gives once, while the initial conversation still owns the fallback."""
        if session_id not in self._observed_at or started_at > self._clock():
            return []
        del self._observed_at[session_id]
        turn = self._turn(session_id)
        if turn.work_since == started_at:
            return []
        turn.work_since, turn.read_runs = started_at, None
        return [session_id] if self._hide_work(session_id) else []

    def apply_event(self, session_id: str, ev: HookEvent) -> list[str]:
        if ev.kind is None:
            return []
        # The agent loads its hooks once its folder is trusted, so any hook says the dialog is over.
        return list(dict.fromkeys(self.apply_trust_prompt(session_id, False) + self._apply_event(session_id, ev)))

    def _apply_event(self, session_id: str, ev: HookEvent) -> list[str]:
        """What a hook says happened to the session's turn (`ev.kind`; its metadata is
        `apply_metadata`'s). `ev.subagent_transcript` is where a starting Claude child writes;
        `ev.running_subagents`, on a Claude Stop, the children still running."""
        if (kind := ev.kind) is None or self.reg.get(session_id) is None:
            return []
        # A hook is newer than any status-line reading held back before it.
        self._held_ticks.pop(session_id, None)
        turn = self._turn(session_id)
        if kind == "sessionStart":
            if not self.turn_state(ev.agent).admits_session_start(session_id, ev):
                return []
            self.reset_turn(session_id)
            self._turn(session_id).work_since = self._clock()
            self._turn(session_id).boundary_at = self._clock()
            # Another conversation: what stopped the last one's turn is not this one's.
            cleared = self.reg.set_stopped_on(session_id, None)
            return [session_id] if self._show_children(session_id) or cleared else []
        if kind == "subagentStart":
            return self.subagent_started(session_id, ev.subagent_id, ev.subagent_transcript, ev.subagent_label)
        if kind == "subagentStop":
            return self.subagent_stopped(session_id, ev.subagent_id)
        if kind == "promptStart":
            return self._prompt_started(session_id)
        if kind == "promptEnd":
            return self._prompt_ended(session_id)
        turn.hook_at = self._clock()
        released: list[str] = []
        # A new turn, or one its Stop ended cleanly, is past whatever stopped the last; a StopFailure says what stopped this one.
        if kind == "working" or ev.explicit:
            stopped = StoppedOn(ev.error, at=turn.hook_at) if ev.error else None
            released += [session_id] if self.reg.set_stopped_on(session_id, stopped) else []
        hooks = self.turn_state(ev.agent)
        if not hooks.event_landing(session_id, ev, turn):
            return []
        # What the session waits on once its turn ends, said by the Stop; a new turn waits on nothing yet. A subagent
        # this engine does not count holds nothing up.
        if (work := ev.background_work if kind == "done" else () if kind == "working" else None) is not None:
            work = tuple(job for job in work if job.agent_id is None or job.agent_id in turn.children)
        hooks.work_noted(session_id, ev, turn, work)
        if work is not None:
            released += [session_id] if self.reg.set_stop_work(session_id, work) else []
        if kind == "done" and ev.background_work is not None:
            self._note_listed(turn, ev.background_work)
        if kind == "done" and (running_subagents := ev.running_subagents) is not None:
            # A child the Stop no longer lists is gone, SubagentStop or not; the last one lands a
            # completion an earlier turn deferred, before this one lands its own.
            for child_id in [c for c in turn.children if c not in running_subagents]:
                released += self._subagent_ended(session_id, child_id)
        if (ev.explicit and ev.outcome != "error") or ev.display_shells is not None:
            turn.shell_snapshot, turn.shell_snapshot_at = ev.display_shells, self._clock()
            turn.shell_snapshot_valid = ev.display_shells is not None
        changed = released + self._apply_state(session_id, kind, turn.hook_at, rules=None)
        if kind == "done" and hooks.state_landed(session_id):
            changed.append(session_id)
        return list(dict.fromkeys(changed + ([session_id] if self._show_children(session_id) else [])))

    def _note_listed(self, turn: Turn, work: tuple[BackgroundJob, ...]) -> None:
        """The jobs only a Stop names, such as a monitor, as runs: from the first Stop that lists one to the first that does
        not, since a Stop lists everything that runs. Shells and agents have records of their own."""
        listed = {job.task_id: job for job in work
                  if job.task_id is not None and job.kind not in ("shell", "subagent") and not job.teammate}
        for job_id, job in listed.items():
            turn.child_runs.start(job_id, job.kind, job.text, self._clock(), job.display_label)
        for run in turn.child_runs.all():
            if run.live and run.kind not in ("shell", "subagent") and run.id not in listed:
                turn.child_runs.change(run.id, "ended", self._clock())

    def begin_turn(self, session_id: str, start: TurnStart) -> list[str]:
        """A turn its agent's own post says began (SessionInfo.turn). A post naming the turn already under way by the
        agent's id changes nothing."""
        s = self.reg.get(session_id)
        if s is None or (start.key is not None and s.turn is not None and s.turn.id == start.key):
            return []
        at = self._clock()
        self._turns_begun += 1
        # The time keeps it apart from the turns an earlier run of the helper named, the count from one at the same time.
        self.reg.set_turn(session_id, TurnInfo(start.key or f"{int(at * 1000)}-{self._turns_begun}", at, start.by,
                                               first_line(start.text) if start.by == "prompt" else None))
        return [session_id]

    def settle_turn(self, session_id: str, by: TurnOrigin, text: str | None) -> bool:
        """What began the tab's turn, read after a post that could not tell. A turn already known stays as it is."""
        s = self.reg.get(session_id)
        if s is None or s.turn is None or s.turn.by is not None:
            return False
        return self.reg.set_turn(session_id, replace(s.turn, by=by, text=first_line(text) if by == "prompt" else None))

    def apply_evidence(self, session_id: str, evidence: Evidence) -> list[str]:
        """What a corroborating source read on the tick says of the session's turn (Evidence), so a
        missed hook cannot strand its row."""
        return self._apply_state(session_id, evidence.state, evidence.at, rules=evidence.rules)

    def _apply_state(self, session_id: str, target: State, at: float, *, rules: EvidenceRules | None) -> list[str]:
        """Land a turn signal: a hook's when `rules` is None, otherwise evidence ranked by its rules.
        Corroborating evidence does not start another turn or discard a deferred Stop."""
        s = self.reg.get(session_id)
        if s is None:
            return []
        if rules is not None and rules.seen_working_first:
            if target == "working":
                # Only once the source has shown the turn can its not showing it end the turn.
                self._turn(session_id).seen_working = True
            elif s.state != "working" or (current := self._turns.get(session_id)) is None or not current.seen_working:
                return []
        turn = self._turns.get(session_id)
        if rules is not None and rules.settle_window:
            # Needs-input at a tool's approval and working again once it is answered, which no hook
            # reports; done when a Stop was missed. An idle tab -- one a restarted daemon found mid-turn
            # -- takes working or needs-input from it, as from other evidence; a stale working reading
            # after a Stop finds the row done, not idle. Done only ends a turn under way. A newer
            # reading replaces a held one; one inside the window is held, not believed yet.
            self._held_ticks.pop(session_id, None)
            if target != "needsInput" and turn is not None and at - turn.hook_at < STATUSLINE_SETTLE_SECONDS:
                if target != "idle":  # tick evidence never says idle
                    self._held_ticks[session_id] = (Evidence(target, at, rules), s.state)
                return []
            allowed = {"needsInput": ("working", "idle"), "working": ("needsInput", "idle"), "done": ("working", "needsInput")}
            if s.state not in allowed[target]:
                return []
            if target in ("working", "needsInput"):
                turn = self._turn(session_id)
                if target == "working":
                    self.turn_state(s.agent).status_working(session_id, turn)
        # Evidence no newer than the last hook is ignored where its source rewrites it after the hook
        # fires: until then it still describes the moment before -- busy under a fresh permission prompt.
        if rules is not None and rules.after_hook and turn is not None and at <= turn.hook_at:
            return []
        # Evidence that the turn ended changes only a turn under way, or one a child holds open.
        if (rules is not None and rules.ends_only_active_turn and target == "done"
                and s.state not in ("working", "needsInput") and not (turn is not None and turn.children)):
            return []
        boundary = rules is not None and rules.boundary
        if boundary:
            turn = self._turn(session_id)
            if at <= max(turn.hook_at, turn.boundary_at):
                return []
            turn.boundary_at = at
        # Evidence that stays busy while children run past their parent's StopFailure: only the
        # parent's transcript can corroborate recovery then; a busy child proves none.
        child_busy = rules is not None and rules.children_keep_working and turn is not None and bool(turn.children)
        active = target in ("working", "needsInput") and not (child_busy and target == "working")
        changed = self.reg.set_stopped_on(session_id, None) if active else False
        if target == "done" and turn is not None and turn.children:
            keeps_working = rules is not None and rules.children_keep_working
            # Such evidence cannot cover an input request, or even defer its completion.
            if keeps_working and s.state == "needsInput":
                return []
            self._defer_done(turn)
            # Only it also corroborates that the children are still working.
            if not keeps_working:
                return []
            target = "working"
        if rules is None or boundary:
            turn = self._turn(session_id)
            # An explicit boundary supersedes the state a prompt interrupted.
            turn.before_prompt, turn.prompts_open = None, 0
            if target == "working":
                turn.deferred_done = False
                if rules is None or s.state != "working":
                    turn.seen_working = False
                if boundary:
                    changed = self.reg.set_stop_work(session_id, ()) or changed
        return [session_id] if self.reg.set_state(session_id, target, preserve_stop=child_busy) or changed else []

    def apply_metadata(self, session_id: str, *, context: int | None = None, cwd: str | None = None,
                       context_tokens: int | None = None, clear_context_tokens: bool = False,
                       conversation: str | None = None, transcript: str | None = None,
                       context_conversation: str | None = None) -> list[str]:
        """What an agent reports beside its state: each value present replaces the session's, and
        an absent one leaves it be, unless clear_context_tokens explicitly clears the token count.
        `context_conversation` names the conversation `context` was read from, when the reading says.
        Returns the sessions that changed; the transcript is not sent."""
        s = self.reg.get(session_id)
        if s is None:
            return []
        self.reg.set_transcript(session_id, transcript)
        previous_conversation = s.conversation_id
        changed: list[str] = []
        if self.reg.set_agent_cwd(session_id, cwd):
            changed.append(session_id)
        if self.reg.set_conversation(session_id, conversation):
            if previous_conversation is not None and self._context_of.get(session_id) != conversation:
                # The fill was the last conversation's: the new one has none until it reports. A
                # resumed Claude's status line can come before its SessionStart, already the new one's.
                self.reg.set_context(session_id, None)
                self._context_of.pop(session_id, None)
            if not _adapter(s.agent).adopts_work or previous_conversation is not None:
                self._observed_at.pop(session_id, None)
                if (turn := self._turns.get(session_id)) is not None:
                    turn.work_since, turn.shell_snapshot = None, None
                    turn.read_runs, turn.child_runs = None, JobRuns()
                    turn.child_identity = object()
                    turn.child_files.clear()
                    turn.child_history.clear()
            self._hide_work(session_id)
            changed.append(session_id)
        if transcript and (since := self._observed_at.get(session_id)) is not None:
            self._turn(session_id).work_since = since
        if (context_tokens is not None or clear_context_tokens) and self.reg.set_context_tokens(session_id, context_tokens):
            changed.append(session_id)
        if context is not None:
            if context_conversation is None:
                self._context_of.pop(session_id, None)
            else:
                self._context_of[session_id] = context_conversation
            if self.reg.set_context(session_id, context):
                # Each tab runs its own conversation, so its fill is its own: the app shows the active tab's.
                changed.append(session_id)
        return changed

    def showing_trust_prompt(self, session_id: str) -> bool:
        return session_id in self._trust_prompts

    def apply_trust_prompt(self, session_id: str, shown: bool) -> list[str]:
        """Whether the tab's screen shows its agent's folder-trust dialog (shows_trust_prompt). It
        holds an idle row at needs input, and closing it puts the row back to idle: no turn ran. A row
        in any other state is left alone, and so is one a hook has moved since the dialog was seen."""
        s = self.reg.get(session_id)
        if s is None:
            return []
        if shown:
            if s.state != "idle" or session_id in self._trust_prompts:
                return []
            self._trust_prompts.add(session_id)
            return [session_id] if self.reg.set_state(session_id, "needsInput") else []
        if session_id not in self._trust_prompts:
            return []
        self._trust_prompts.discard(session_id)
        return [session_id] if s.state == "needsInput" and self.reg.set_state(session_id, "idle") else []

    def forget_session(self, session_id: str) -> None:
        """Drops everything the engine keeps of a closed tab."""
        self.reset_turn(session_id)
        self._trust_prompts.discard(session_id)
        self._held_ticks.pop(session_id, None)
        self._context_of.pop(session_id, None)
        for state in self._turn_states.values():
            state.forget(session_id)

    def process_refusal(self, session_id: str) -> str | None:
        """Why text may not yet be typed into, or the tab closed under, the tab's process, as its adapter says
        (`TurnState.process_refusal`); None once it may."""
        session = self.reg.get(session_id)
        return self.turn_state(session.agent).process_refusal(session_id) if session is not None else None

    def settle_held_ticks(self, *, require_read: bool = False) -> list[str]:
        """Applies each held status-line reading whose settle window has passed with no hook or newer
        reading after it: it is then the tab's latest word on its turn. Run on every tick. When
        `require_read` is true (service ticks), the tab's adapter may hold a reading back until its own
        read of what the tab runs has caught up with it (`TurnState.settle_ready`)."""
        now, changed = self._clock(), []
        for session_id, (held, state_then) in list(self._held_ticks.items()):
            turn = self._turns.get(session_id)
            if turn is None or now - turn.hook_at >= STATUSLINE_SETTLE_SECONDS:
                s = self.reg.get(session_id)
                if require_read and s is not None and not self.turn_state(s.agent).settle_ready(session_id, held, turn):
                    continue
                del self._held_ticks[session_id]
                if s is not None and s.state == state_then:
                    hooks = self.turn_state(s.agent)
                    changed += self._apply_state(session_id, hooks.settled_state(session_id, held.state), now,
                                                 rules=held.rules)
                    if hooks.state_landed(session_id):
                        changed.append(session_id)
        return list(dict.fromkeys(changed))

    def reset_turn(self, session_id: str) -> None:
        """Forgets the subagents and deferred completion of a conversation that has ended: a new
        session started, or another process took over the tab. A child whose SubagentStop was lost
        would otherwise hold the row at working for good."""
        self._turns.pop(session_id, None)
        self._observed_at.pop(session_id, None)
        self.reg.set_turn(session_id, None)
        self._hide_work(session_id)

    def _hide_work(self, session_id: str) -> bool:
        """Marks the live sources of the session's work unavailable; says whether that changed it."""
        hidden = self.reg.set_shown_subagents(session_id, None)
        hidden = self.reg.set_child_shells(session_id, ()) or hidden
        hidden = self.reg.set_jobs(session_id, None) or hidden
        hidden = self.reg.set_transcript_work(session_id, None) or hidden
        return self.reg.set_shown_shells(session_id, None) or hidden

    def _prompt_started(self, session_id: str) -> list[str]:
        s = self.reg.get(session_id)
        if s is None:
            return []
        turn = self._turn(session_id)
        # A prompt opened over another keeps the state the first one interrupted.
        if turn.before_prompt is None:
            turn.before_prompt = s.state
        turn.prompts_open += 1
        return [session_id] if self.reg.set_state(session_id, "needsInput") else []

    def _prompt_ended(self, session_id: str) -> list[str]:
        """Once the last open prompt closes, puts back the state the first interrupted -- which
        is working only if a turn was running. The deferred completion is left alone: a background
        child still owes it. What changed underneath the prompt was written into the remembered
        state (`_behind_input`)."""
        if (turn := self._turns.get(session_id)) is None:
            return []
        turn.prompts_open -= 1
        if turn.prompts_open > 0:
            return []
        before, turn.before_prompt, turn.prompts_open = turn.before_prompt, None, 0
        if before is None:
            return []
        return [session_id] if self.reg.set_state(session_id, before) else []

    @staticmethod
    def _behind_input(turn: Turn, state: State) -> None:
        """A change an input request keeps off the row. Under an open PI prompt it lands in the state
        the prompt will restore, so closing the prompt shows it; PI has no tick to correct it later."""
        if turn.before_prompt is not None:
            turn.before_prompt = state

    def subagent_started(self, session_id: str, subagent_id: str | None, transcript: str | None = None,
                         label: str | None = None) -> list[str]:
        s = self.reg.get(session_id)
        if s is None or not subagent_id:
            return []
        turn = self._turn(session_id)
        turn.child_generation += 1
        accepts_labels = subagent_id not in turn.child_history and len(turn.child_history) < 4096
        # A resumed child starts again under the same id with fresh completion evidence.
        turn.children[subagent_id] = _Child(transcript, self._clock(),
                                          label=label or "Subagent", conversation=s.conversation_id,
                                          generation=turn.child_generation, accepts_labels=accepts_labels)
        started = turn.children[subagent_id].started_at
        if accepts_labels:
            turn.child_history[subagent_id] = started
        turn.child_runs.start(subagent_id, "subagent", label or "Subagent", started)
        if transcript:
            turn.child_files[subagent_id] = transcript
            keep = {run.id for run in turn.child_runs.all()}
            turn.child_files = {key: path for key, path in turn.child_files.items() if key in keep}
        shown = self._show_children(session_id)
        # An input request must stay visible; every other state means the
        # task is actively progressing while this child is alive.
        if s.state == "needsInput":
            self._behind_input(turn, "working")
            return [session_id] if shown else []
        return [session_id] if self.reg.set_state(session_id, "working") or shown else []

    def subagent_stopped(self, session_id: str, subagent_id: str | None) -> list[str]:
        """A child's SubagentStop. A Claude child's need not end its run: Claude Code fires it each time the
        child's turn ends, then can run the child on -- to hand back a report it has not handed back yet. One
        with a transcript stays counted until a tick reads there that the run is over (`release_dead_subagents`)."""
        turn = self._turns.get(session_id)
        if turn is not None and subagent_id and (child := turn.children.get(subagent_id)) and child.transcript:
            child.stopped_at = self._monotonic()
            return []
        return self._subagent_ended(session_id, subagent_id)

    def _defer_done(self, turn: Turn) -> None:
        """The turn ended while its children work: the last to stop lands its done."""
        turn.deferred_done = True

    def _subagent_ended(self, session_id: str, subagent_id: str | None) -> list[str]:
        s = self.reg.get(session_id)
        if s is None or not subagent_id:
            return []
        turn = self._turns.get(session_id)
        if turn is None or turn.children.pop(subagent_id, None) is None:
            return []
        # What ended it is not known here: a SubagentStop, an interruption and a Stop that leaves it out all do.
        turn.child_runs.change(subagent_id, "ended", self._clock())
        shown = self._show_children(session_id)
        if turn.children or not turn.deferred_done:
            return [session_id] if shown else []
        turn.deferred_done = False
        if s.state == "needsInput":
            self._behind_input(turn, "done")
            return [session_id] if shown else []
        landed = self.reg.set_state(session_id, "done")
        reconciled = self.turn_state(s.agent).state_landed(session_id)
        return [session_id] if landed or reconciled or shown else []

    def end_subagent(self, session_id: str, subagent_id: str | None) -> list[str]:
        """A child of the session's turn ended, whatever said so; the last lands a completion the turn deferred."""
        return self._subagent_ended(session_id, subagent_id)

    def show_children(self, session_id: str) -> bool:
        """Puts the children counted now on the session (`_show_children`); says whether that changed it."""
        return self._show_children(session_id)

    def _show_children(self, session_id: str) -> bool:
        """Puts the children counted now on the session, and says whether that changed it: the subagents its Stop
        listed among its work, and those of its current conversation as shown. A child no longer counted leaves both."""
        if (s := self.reg.get(session_id)) is None:
            return False
        children = turn.children if (turn := self._turns.get(session_id)) is not None else {}
        work = tuple(job for job in s.stop_work if job.agent_id is None or job.agent_id in children)
        changed = self.reg.set_stop_work(session_id, work)
        descriptions = {job.agent_id: job.text for job in work if job.agent_id is not None}
        for child_id, child in children.items():
            if child_id in descriptions:
                child.label = descriptions[child_id]
        shown = tuple(BackgroundJob("subagent", child.label, agent_id=child_id, display_label=child.display_label)
                      for child_id, child in children.items() if child.conversation == s.conversation_id)
        if turn is not None:
            for child_id, child in children.items():
                turn.child_runs.rename(child_id, child.label, child.display_label)
        changed = self._show_jobs(session_id) or changed
        return self.reg.set_shown_subagents(session_id, shown) or changed

    def _show_jobs(self, session_id: str) -> bool:
        """Puts the conversation's runs on the session once its agent's record has been read. A teammate is in both,
        and its record knows more of it than its hooks do."""
        turn = self._turns.get(session_id)
        session = self.reg.get(session_id)
        if turn is None or turn.read_runs is None or session is None:
            return False
        read = {run.id for run in turn.read_runs}
        # A teammate's published start is the transcript's, even if its hook arrived later.
        teammates = {run.id: run.started_at for run in turn.read_runs if run.kind == "subagent"}
        nested = {}
        for run in session.child_shells:
            if run.owner and run.owner[0] in teammates:
                run = replace(run, owner=(run.owner[0], teammates[run.owner[0]]))
            nested[run.id] = run
        # Only the child's record knows who requested a shell. Its terminal evidence
        # includes notices in the parent, including when both files report the launch.
        runs = (*(run for run in turn.read_runs if run.id not in nested),
                *(run for run in turn.child_runs.all() if run.id not in read), *nested.values())
        runs = tuple(replace(run, port=turn.ports.get((run.id, run.started_at))) for run in runs)
        return self.reg.set_jobs(session_id, tuple(sorted(runs, key=lambda run: run.started_at)), turn.read_from)

    def apply_child_shells(self, session_id: str, shells: tuple[JobRun, ...],
                           wakes: tuple[tuple[str, float, tuple[str, float], str], ...]) -> list[str]:
        turn = self._turns.get(session_id)
        if turn is None:
            return []
        changed = self.reg.set_child_shells(session_id, shells)
        for agent, started, owner, label in wakes:
            turn.child_runs.attribute(agent, started, owner, label)
            child = turn.children.get(agent)
            if child is not None and child.started_at == started:
                child.display_label = label
        return [session_id] if self._show_children(session_id) or changed else []

    def apply_port(self, session_id: str, job: str, started_at: float, port: int) -> list[str]:
        """A run's processes listen on `port`: it is a server, and stays one once it has ended."""
        if (turn := self._turns.get(session_id)) is None:
            return []
        turn.ports[job, started_at] = port
        return [session_id] if self._show_jobs(session_id) else []

    def apply_job_runs(self, session_id: str, runs: tuple[JobRun, ...] | None, since: float | None = None) -> list[str]:
        """The runs the agent's record holds, without those from before `since` when it was read from there.
        None, a record that cannot be read now, ends nothing and leaves the last reading standing. Neither the turn's
        state nor the Operator reads them."""
        if runs is None or self.reg.get(session_id) is None or (turn := self._turns.get(session_id)) is None:
            return []
        turn.read_runs, turn.read_from = runs, since
        return [session_id] if self._show_jobs(session_id) else []

    def child_generations(self, session_id: str) -> dict[str, int]:
        turn = self._turns.get(session_id)
        return {key: child.generation for key, child in turn.children.items()} if turn else {}

    def apply_child_labels(self, session_id: str, labels: tuple[tuple[str, str], ...],
                           captured: Mapping[str, int]) -> list[str]:
        session, turn = self.reg.get(session_id), self._turns.get(session_id)
        if session is None or turn is None:
            return []
        for key, label in labels:
            child = turn.children.get(key)
            if (child is not None and child.accepts_labels and child.conversation == session.conversation_id
                    and captured.get(key, child.generation) == child.generation):
                child.display_label = label
        return [session_id] if self._show_children(session_id) else []

    def subagent_transcripts(self) -> set[str]:
        """The transcripts release_dead_subagents needs: those of every child counted, its turn under
        way or ended. Only a Claude child has one. The caller reads them, off the event loop, and
        passes them in; the read begins now."""
        self._asked_at = self._monotonic()
        return {c.transcript for turn in self._turns.values() for c in turn.children.values() if c.transcript}

    def apply_shell_reading(self, session_id: str, reading: ShellReading | None) -> list[str]:
        """Refreshes the shells the reader lists (SessionInfo.shown_shells), None while the reading cannot be trusted.
        The Stop's work and the turn's state stay untouched."""
        session, turn = self.reg.get(session_id), self._turns.get(session_id)
        if session is None or turn is None:
            return []
        changed = self._show_children(session_id)
        shells: tuple[BackgroundJob, ...] | None = None
        if reading is not None and turn.work_since is not None and turn.shell_snapshot_valid:
            known = reading.ended | {task.job.task_id for task in reading.tasks}
            expected = {job.task_id for job in turn.shell_snapshot or ()}
            if expected <= known:
                shells = tuple(task.job for task in reading.tasks
                               if turn.shell_snapshot is None or task.started_at > turn.shell_snapshot_at
                               or task.job.task_id in expected)
        changed = self.reg.set_shown_shells(session_id, shells) or changed
        return [session_id] if changed else []

    def apply_shown_shells(self, session_id: str, shells: tuple[BackgroundJob, ...] | None) -> list[str]:
        """Shows the background shells a reading has running (SessionInfo.shown_shells), None while it cannot be
        read. They hold nothing: neither the turn's state nor the Operator reads them."""
        if self.reg.get(session_id) is None:
            return []
        return [session_id] if self.reg.set_shown_shells(session_id, shells) else []

    def child_ids(self, session_id: str) -> frozenset[str]:
        """The subagents counted now for the session's turn."""
        turn = self._turns.get(session_id)
        return frozenset(turn.children) if turn is not None else frozenset()

    def apply_transcript_work(self, session_id: str, work: TranscriptWork | None) -> list[str]:
        """Refreshes what the transcript says of the Stop's work (SessionInfo.transcript_work), None while the reading
        cannot be trusted. Neither the turn's state nor its Stop's work changes: work_items reads it to tell an idle
        teammate from a running one, and to leave out what ended."""
        if self.reg.get(session_id) is None or self._turns.get(session_id) is None:
            return []
        return [session_id] if self.reg.set_transcript_work(session_id, work) else []

    def release_dead_subagents(self, tails: Mapping[str, TranscriptTail | None]) -> list[str]:
        """Drops each child whose transcript ends in an interruption or a SubagentStop that left
        it nothing to answer, written since its latest SubagentStart.
        `tails` is what the read asked for last (subagent_transcripts) found of each transcript: None
        for one not there yet, which proves nothing, except that a SubagentStop that came before the
        read began stands. A transcript it holds nothing for -- not asked for, or the read did not
        answer -- proves nothing."""
        changed = []
        for sid, turn in list(self._turns.items()):
            for child_id, child in list(turn.children.items()):
                if child.transcript is None or child.transcript not in tails:
                    continue
                if (tail := tails[child.transcript]) is None:
                    stood = child.stopped_at is not None and child.stopped_at <= self._asked_at
                    changed += self._subagent_ended(sid, child_id) if stood else []
                    continue
                # An ending from before a resume belongs to the earlier turn. Claude can write
                # it to the file after the resume's SubagentStart, so use the record's time.
                ended = tail.ended_at is not None and tail.ended_at > child.started_at
                if ended:
                    changed += self._subagent_ended(sid, child_id)
            changed += [sid] if self._show_children(sid) else []
        return list(dict.fromkeys(changed))

    def apply_progress(self, session_id: str, at: float) -> list[str]:
        """The session's agent carried on at `at`: a parent prompt or successful response newer than
        its failure and the last hook clears what stopped its turn. A child's file activity cannot do
        this; the reader checks only the parent's transcript."""
        session, turn = self.reg.get(session_id), self._turns.get(session_id)
        if (session is None or session.stopped_on is None
                or at <= max(session.stopped_on.at, turn.hook_at if turn is not None else float("-inf"))):
            return []
        if turn is not None:
            turn.deferred_done = False
        return [session_id] if self.reg.set_stopped_on(session_id, None) else []

    def agent_exited(self, session_id: str) -> list[str]:
        displayed = (session := self.reg.get(session_id)) is not None and (
            session.shown_subagents is not None or session.shown_shells is not None)
        self.reset_turn(session_id)
        for state in self._turn_states.values():
            state.exited(session_id)
        self._trust_prompts.discard(session_id)
        cleared = self.reg.set_stop_work(session_id, ())
        cleared = self.reg.set_stopped_on(session_id, None) or cleared
        return [session_id] if self.reg.set_state(session_id, "idle") or cleared or displayed else []

    def mark_seen(self, task_id: str) -> list[str]:
        sessions = self.reg.for_task(task_id)
        for s in sessions:
            # A completion seen while a prompt covers it must not come back unseen when it closes.
            if (turn := self._turns.get(s.session_id)) is not None and turn.before_prompt == "done":
                turn.before_prompt = "idle"
        return [s.session_id for s in sessions if s.state == "done" and self.reg.set_state(s.session_id, "idle")]


def _adapter(agent: AgentKind) -> type[Adapter]:
    """The agent's adapter class, for what it knows without state. Imported here: the adapters import the engine."""
    from .agents.registry import adapter_type
    return adapter_type(agent)


def _turn_states(engine: StatusEngine) -> tuple[dict[AgentKind, TurnState], TurnState]:
    """Each harness's turn state for `engine`, and the one a tab that runs no agent has, which says nothing."""
    from .agents.registry import ADAPTER_TYPES
    from .agents.adapter import TurnState
    return {t.harness.agent: t.turn_state(engine) for t in ADAPTER_TYPES}, TurnState(engine)
