# 4. Daemon adapter contract

## Goal

- The status engine, the hook router and the service take only AiTerm events. Everything AiTerm
  knows about one agent CLI (its payloads, files, screens and rules) lives in that agent's adapter
  under `daemon/aitermd/agents/`.
- The AiTerm events:
  - session started, with a reason;
  - working, with the prompt when the person submitted one;
  - needs input, with a kind;
  - turn ended: done, error or interrupted;
  - subagent started or stopped;
  - nested prompt opened or closed;
  - work list, usage, context and identity;
  - tick evidence: a state, the time it speaks for, and its rules.
- This deliberately reverses 6f's "no registry, no protocol per agent"
  (`docs/plans/2026-11-16-greenfield-refactor/6f-telemetry-by-agent.md`). `docs/architecture.md`
  says so and why.
- A pure refactor. No behaviour, wire, app, matrix or capability change: the daemon makes the same
  decisions from the same posts and files.

## Approach

### Decided while grilling

- **3c does not block step 4.** The contract names no state source. Each piece of tick evidence
  carries neutral rules, and each source declares its rules in its own agent module. So all four 3c
  candidates move now, like every other leak. A 3c retirement then deletes code inside `agents/`
  only, and the engine stays as it is (see "Where the 3c candidates live after step 4"). The cost:
  about 60 engine lines are refactored that 3c may later delete. In return, agy's code is not split
  down the middle, and step 4 closes without waiting for shadow data.
- **Slices by leak area.** Each slice makes one part of the contract neutral for all four agents at
  once, so the engine never runs an old and a new path side by side.
- **The guard scans strings, names and imports** outside `agents/`. Its allowlist starts as today's
  hits and shrinks with every slice. Its final contents are stated below.

### Defaults chosen without asking

- **No gap is closed**, because each would change behaviour, a matrix cell or a golden. The
  contract makes room for the gaps; no adapter fills them yet:
  - agy's `terminationReason`, which would give `error` or `interrupted`;
  - Claude's interrupt;
  - "your prompt" for agy and PI;
  - PI behind a runner;
  - Codex trust-prompt recognition.
  Each is listed in the research (§4) for a later branch.
- **Needs-input kind is carried, not stored.** The kind travels on the event, and nothing stores it
  or puts it on the wire. Evidence carries none: no evidence source says which kind. Step 5 decides
  whether a row shows it.
- **Behaviour expectations do not change** (6f's rule). Calls, imports and test setup may change.
  An assertion on a field the contract removes becomes the one-to-one assertion on its neutral
  replacement, and nothing else changes in that test. Examples:
  - `event_name == "Stop"` becomes `explicit` with outcome `done`;
  - `fully_idle is False` becomes `more_work is True`.

  This covers the contract tests too (`test_compat_captures.py:676-689`), which keep their capability
  marks, so the matrix is judged on the same evidence. Each slice's commit message lists the
  assertions it rewrote. If a behaviour expectation would have to change, stop and report it: the
  expectation wins.
- **The contract module.** `hook_events.py` is replaced by a neutral `events.py`. The helpers that
  Claude and Codex share for their payloads move to `agents/hook_payloads.py`.

### The adapter

- **The `HARNESSES` table stays in `models.py`.** The reason is a Swift test:
  - `SupportTierTests.swift` reads that file as text, looking for
    `HARNESSES: tuple[Harness, ...] = (`, its rows' `support=` and `input_box=`;
  - `scripts/test-routes.tsv` routes every `models.py` change to that suite;
  - `app/` is out of bounds until step 5.

  So the table and the strings in its rows stay as declarative data, on the final allowlist:
  `AgentKind`, the rows, and the trust-prompt constants they use. Step 5 moves them when the app
  reads support facts from the manifest. Everything else in `models.py` that names an agent leaves:
  - a new `Harness` field, `runs_under` (PI: `node`, `nodejs`), turns `classify_agent`'s PI special
    case into data;
  - `CODEX_THREAD_TAG` moves to the Codex adapter.

  The new field leaves the strings `SupportTierTests` reads unchanged.
- **`agents/adapter.py` holds the protocol:** a base class where every hook defaults to doing
  nothing, so each adapter implements only what its harness has. The hooks, by group:
  - **parse:** a hook post, a status-line post, a usage post;
  - **place:** the process id for a conversation (Claude's `pid_file`); after a post is placed
    (Codex binds its thread); a post's role on its tab: own, child or foreign (agy);
  - **lifecycle:**
    - process started or replaced on a tab, and whether a reclassification on the same process
      resets the turn (today Claude and agy);
    - agent exited, tab forgotten.

    These go to **every** adapter (or its turn state), never only to the tab's current agent's. A turn
    reset calls none: an adapter's per-turn state lives on the neutral `Turn.adapter` slot, which the
    reset drops with the turn, and what an adapter keeps per tab outlived a reset before as well. When they fire, the
    tab's `agent` already names its successor:
    - `agent_exited` runs once the tab reads `shell` (`corroboration.py:70-72`);
    - `_forget_session` runs once the registry has dropped the tab;
    - a replacement or reclassification runs once `s.agent` is the new agent (`service.py:368-381`).

    Broadcasting is about who hears an event, not what each adapter clears. At each event, an
    adapter does exactly what today's code does at that point, and nothing more:
    - agy drops its tab state on turn reset, exit, replacement and forget, as it did while that
      state lived on `Turn`;
    - Codex's threads keep a pending binding across a turn reset and a replacement. A replacement
      Codex can post before iTerm2 reports its new process id, and `CodexThreads.restore` carries
      that binding to the new id (`agents/codex.py:765-774`, pinned by `test_service.py:825-845`).
      They forget a tab only in `_forget_session`;
    - Claude's first-observed time is dropped at a turn reset, as `reset_turn` does today
      (`status.py:528`).

    Adapters ignore tabs they keep nothing for;
  - **tick:**
    - read plans by phase (below);
    - evidence the snapshot itself shows (Codex's title);
    - an account-wide usage read before the iTerm2 check (Codex's rollouts);
    - after the tick (Codex remembers its threads);
  - **turn,** for state the adapter keeps beside the engine's (agy):
    - before an event is applied: apply it, or drop it. agy drops a session start, and a `Stop`
      that finds children or a row not working, while its process awaits its first status line
      (`status.py:189-190, 224-227`). A headless `agy -p` tab still lands working then done
      (`test_agy.py`'s restarted-tab and headless-review tests pin both);
    - after an event applied, a state landed, a child ended;
    - whether held evidence is ready to settle, and the state it settles to;
    - whether the tab's process is confirmed, and if not, the refusal reason. agy gives today's
      text, "Antigravity has not yet reported its status line", which `session.deliver` and the
      idle close return over the wire;
  - **transport:**
    - hooks delivered over MCP (Codex's `post_codex_hook`);
    - the tab variables to read and persist, in their position in iTerm2's variable request;
    - the `workspace.snapshot` params to take and the fields to echo (Claude's
      `claudeConfigDirectory`).
- **`agents/__init__.py`** (as today) builds one adapter per harness, in `HARNESSES` order (claude,
  codex, agy, pi), beside the route tables it already holds (`HOOK_PARSERS`, `STATUSLINE_PARSERS`,
  `USAGE_PARSERS`).
  `Service` builds them with an `AdapterContext` (registry, engine, iTerm2 port, clock) and optional
  per-agent `adapter_options`. `__main__` passes none, so each adapter builds its files from the
  defaults; the test `make_service` passes `ClaudeSessionFiles` and `CodexSessionFiles` objects in
  place of `claude_files` and `codex_files`.
- **Dispatch is neutral:** the engine and the router find a session's or a post's adapter by its
  `agent`.
- **Status-line policies travel as fields of the parsed status line**, set by the parser, never as
  branches in the router. Examples:
  - "may name the conversation only while the tab has none" (Claude);
  - "the transcript it names is not the tab's" (agy);
  - "reports context" (replaces `"context_window" in body`).

### The events (`events.py`)

| Event | Carries | Replaces |
|---|---|---|
| session started | `reason`: `new`, `resume`, `fork`, `clear`, or `compact` (metadata only, which also covers PI's `reload` and a missing reason) | `kind == "sessionStart"`, `kind None` for a compaction, `body.get("source") != "clear"` (`hook_router.py:292`) |
| working | `submitted`, and the `prompt` when there is one | `ev.event_name == "UserPromptSubmit"` (`hook_router.py:294`) |
| needs input | `kind`: `permission`, `question`, `elicitation` or `other` | `needsInput` |
| turn ended | `outcome` (`done`, `error`, `interrupted`), `error`, `explicit` (the CLI's own end hook, not an inferred done), `more_work` (agy's `fullyIdle: false`), the work list | `ev.event_name in ("Stop", "StopFailure")` and `== "Stop"` (`status.py:210, 223, 237, 241, 249`), `stop_error`, `fully_idle` |
| subagent started or stopped | id, label, transcript | unchanged |
| prompt opened or closed | — | unchanged (`promptStart`, `promptEnd`) |
| work list | running subagents, background work, display shells | unchanged fields |
| context, identity | percent, tokens, conversation, transcript, cwd, CLI version, tab id | unchanged fields |
| usage | vendor, usage | unchanged |
| evidence | state, time, kind, rules (below) | `EvidenceSource` (`status.py:29`) |

- An event keeps one opaque field for facts only its adapter reads, such as agy's `lastUserInput`
  for post classification. The engine and the router never read it.
- **Reasons, exactly as today:**
  - `clear` resets the turn but keeps the tab's "already prompted" mark;
  - `compact` changes metadata only, and Codex's thread binding still treats it as a session start;
  - `new`, `resume` and `fork` reset the turn and clear the mark.
- **Turn end, exactly as today:**
  - `explicit` is true for Claude's `Stop` and `StopFailure`, Codex's `Stop` and agy's `Stop`;
  - it is false for Claude's `agent_completed` notification and PI's `agent_settled`;
  - an explicit end clears what stopped the last turn;
  - an explicit end that is not an error takes the shell snapshot.

### Evidence rules (slice 4g)

Each source attaches its rules to the evidence it emits. The engine applies the rules and never
the source's name:

| Rule | Meaning | Source today |
|---|---|---|
| after hook | believed only when newer than the last hook | Claude's file |
| ends only an active turn | `done` changes only a turn under way, or one a child holds open | Claude's file |
| children keep it working | with children running, `done` becomes working, and busy proves no parent recovery | Claude's file |
| boundary | believed only when newer than the last hook and the last boundary; supersedes a nested prompt's restore | Codex's rollout |
| seen working first | its absence ends a turn only after it showed working since the last hook (today `Turn.spun`) | Codex's title |
| settle window | working or done within `STATUSLINE_SETTLE_SECONDS` of a hook is held, not dropped; needs input is believed at once; allowed transitions as today | agy's status line |

- The boundary watermark (`Turn.rollout_at`, renamed `boundary_at`) is set at every session start,
  not only Codex's (`status.py:194`). This changes no behaviour, because only boundary evidence
  reads it.
- `settle_held_ticks(require_agy_read=True)` becomes a neutral settle step. It asks the session's
  adapter whether held evidence is ready (agy: a transcript read started after the packet) and what
  it settles to (agy: needs input while `ask_question` is open).

### Slices

Each slice leaves the daemon working: `scripts/test.sh` is green, the goldens are byte-equal, and
the allowlist has shrunk. Line references are today's (`06cb6862`).

- **4a. Baseline, guard, protocol.**
  - Before any code change:
    - run `scripts/compat-check.sh --judge-only` from the repository root;
    - save its stdout and `build/compat-check/matrix.json` to `build/step-4/judge-before.txt` and
      `.json` (`build/` is ignored).
  - The guard test `daemon/tests/test_agent_boundary.py` (rules under Proof). Its allowlist is
    today's scan, as data.
  - `agents/adapter.py`, and the adapters built in `agents/__init__.py`.
  - Each agent module gains its adapter class, which wraps today's functions. Nothing calls the
    adapters yet, except the route tables built from them.
  - The `architecture.md` paragraph on the reversal lands here, with the protocol.
- **4b. Turn events.**
  - Parsers emit `events.py` events.
  - `HookEvent.event_name`, `stop_error` and `fully_idle` go, and so does `body` from the router's
    internals. These no longer read raw names or bodies:
    - `status.py:210, 223, 237, 241, 249`;
    - `hook_router.py:92, 292, 294`.
  - `CodexThreads.bind` derives its rule from the event (`hook_router.py:377` passes the event, not
    its name).
  - `SIMPLE_EVENTS`, `subagent_event`, `session_start` and `submitted_prompt` move to
    `agents/hook_payloads.py`. `hook_events.py` is deleted.
  - The judge-only run is repeated after this slice, because the contract tests call the parsers.
- **4c. Identity and placement.**
  - The resolver asks the adapter for a conversation's process id (`resolver.py:7, 18-19, 50-59`).
    Its log line "the Claude pid scan failed" (`resolver.py:27`) names the adapter's agent
    instead.
  - Codex's thread binds, restores, remembers and forgets through the adapter's place, lifecycle
    and tick hooks (`hook_router.py:377`, `service.py:394, 434`, `_forget_session`). Its tab
    variable comes from the adapter at the same position in the bridge's request
    (`iterm_bridge.py:23, 33, 985`).
  - Claude's status-line pairing becomes a status-line policy (`hook_router.py:233-239`).
  - Claude's work boundary at adoption becomes neutral: the engine keeps the time a process was
    first observed, for an adapter that adopts work. This covers `_claude_observed_at`,
    `observe_claude_process`, `confirm_claude_start` and `s.agent != "claude"`
    (`status.py:118-120, 158-171, 360-366, 528`).
  - The engine's neutral `process_refusal(sid)` asks the session's turn state
    (`TurnState.process_refusal`). agy answers with today's gate and today's refusal text. Delivery and the idle close call it, and return the
    reason the adapter gives (`delivery.py:262-265, 329-330, 347-348, 516-517`,
    `service.py:97, 228`).
  - `claudeConfigDirectory` becomes the Claude adapter's snapshot param and field. The reply's key
    order is kept: protocol version, supervisor fields, adapter fields, sessions, usage
    (`service.py:184-201`).
  - The Codex hook over MCP becomes the Codex adapter's declaration (`hooks_server.py:256-285`).
- **4d. Lifecycle and tick.**
  - Reclassification resets and process changes become lifecycle hooks (`service.py:366-381`).
  - `classify_agent`'s PI case becomes `runs_under`.
  - Codex's account usage read moves into the adapter: same check name, still before the iTerm2
    check (`service.py:336-341, 499-522`).
  - The tick's plans come from the adapters by phase, in exactly today's order (`service.py:404-434`):
    1. snapshot evidence and the tab threads (Codex);
    2. identity files (Claude's session files, which collect trust screens);
    3. trust screens (agy, PI: adapter order; they are read together, so only the order of ids in
       one tick's changed list moved);
    4. the neutral trust-prompt read;
    5. turn boundaries (Codex's rollouts);
    6. children (Claude's subagents);
    7. shells (Claude's background);
    8. stops (Claude's stop plan);
    9. the neutral test-activity read;
    10. transcript work (agy's background);
    11. the settle step;
    12. the program status shadow;
    13. after the tick (Codex remembers its threads).

    The check names (`run_check` keys) stay as they are, so a stuck read still blocks its own name
    only.
  - `Service` imports no agent module (`service.py:11-13, 52-73`), and neither does `__main__`
    (`__main__.py:91-92, 110`).
- **4e. agy posts.**
  - The router's agy code moves into the agy adapter:
    - post classification and the child path (`hook_router.py:11, 174-185, 298-322`);
    - the status-line block: the missed-Stop transcript read, identity, context held at none or 0
      until the tab is confirmed, and status-line work (`hook_router.py:200-281`);
    - the `Stop` transcript read (`hook_router.py:282-286`);
    - `AGY_READ_SECONDS`.
  - The adapter still calls the engine's `agy_*` methods here; 4f moves them.
- **4f. agy turn state.**
  - The engine's agy state moves into an agy-owned per-tab state in `agents/agy.py`, behind the
    turn hooks:
    - the eleven `Turn.agy_*` fields and `AGY_*` constants (`status.py:17-23, 92-107`);
    - the corroboration sets (`status.py:135-142`);
    - reconciliation, status-line work, readings and pruning (`status.py:406-500, 682-813`);
    - the agy branches in `_apply_event` (the pre-event gate for a process that awaits its first
      status line, and the `Stop` bookkeeping), `_subagent_ended`, `reset_turn`, `agent_exited`
      and `forget_session`, through hooks that go to every adapter (see the adapter's lifecycle
      hooks).
  - `status.py`'s imports of the agy and Claude reading types go: the engine takes neutral inputs
    (`status.py:13-15`).
  - `apply_codex_terminals` becomes the neutral `apply_shown_shells` (`status.py:815-820`).
- **4g. Evidence rules.**
  - `EvidenceSource` becomes the rules above. Each agent module attaches its rules to its evidence.
  - `_apply_state` and the held-evidence settle step become neutral (`status.py:262-336, 502-521`).
  - The Codex title read leaves `corroboration.py:13, 73-74` for the Codex adapter's snapshot
    evidence, at the same point in the tick.
  - The judge-only run is repeated.
- **4h. Docs and proofs.**
  - The docs (Files).
  - The guard's final allowlist.
  - The after run of judge-only and its diff.
  - The goldens' and the app's byte-equality against `06cb6862`.
  - The full suite.

### Kept as it is

- **The snapshot hook order:** the observations, then the settle step (settle_held_ticks today),
  then the program status shadow, then the after-tick hooks (Codex's thread memory). The shadow
  still reads the state after held agy transitions settle.
- **Secrets.** Moving parsing code never moves a payload's text past where it is cut or dropped
  today. The prompt is still cut to its first line, 200 characters, before it reaches the registry.
  No moved code logs a payload, a prompt, a command or a transcript path that it did not log before.
  `tools/` changes nothing but imports, if any: `compat_capture.py`'s decode-before-scrub order is
  untouched, and its unit test still holds it.
- **Reads:** off-loop reads and their deadlines, `SessionKey` checks, and the tick budgets
  (`test_tick_budgets.py` ceilings unchanged).
- **Untouched:** the wire, the app and the Swift code, `compat/` (`capabilities.json`, `launch.json`,
  `verified.json`, the drivers), the contract fixtures and the Signal goldens.
- **Outside the guard:** `hooks/hook-transport.sh`'s route list (T1) is shell, not Python, and stays
  for step 6.

### Where the 3c candidates live after step 4

| Candidate | Today | After step 4 | A retirement deletes |
|---|---|---|---|
| Codex title spinner | `agents/codex.py:60`, `corroboration.py:73-74`, `status.py:269-275, 333`, `Turn.spun` | the Codex adapter's snapshot evidence, with the rule "seen working first" | that hook; then the rule, if nothing else uses it |
| Claude session-file status | `agents/claude.py:330`, `status.py:298-323` | `file_evidence` in the Claude session-file plan, with the rules "after hook", "ends only an active turn" and "children keep it working" | the evidence from the plan; the plan stays for version, cwd, start and trust screens |
| agy status-line state | `agents/agy.py` status-line parser, `hook_router.py:200-281`, `status.py:277-297, 502-521` | the agy adapter's status-line handling, with the rule "settle window" | the evidence; the corroboration gate then needs another source of "process confirmed", such as the program status having reported |
| agy `ask_question` inference | `agents/agy.py:349-386`, `status.py:442-445, 517, 803`, `hook_router.py:277-278` | the agy reader and the adapter's settle target | the reader's `asking` and the adapter's override |

## Files

| File | Change |
|---|---|
| `daemon/aitermd/agents/adapter.py` | create: the adapter protocol, every hook a no-op by default |
| `daemon/aitermd/agents/hook_payloads.py` | create: Claude's and Codex's shared payload helpers, from `hook_events.py` |
| `daemon/aitermd/agents/__init__.py` | modify: builds the adapters in `HARNESSES` order, beside the route tables |
| `daemon/aitermd/agents/claude.py`, `codex.py`, `agy.py`, `pi.py` | modify: each gains its adapter; agy gains its turn state and the router's agy code; each attaches evidence rules |
| `daemon/aitermd/events.py` | create: the AiTerm events, evidence and its rules |
| `daemon/aitermd/hook_events.py` | delete (4b) |
| `daemon/aitermd/status.py` | modify: neutral events, evidence rules, settle step, `process_refusal`, turn hooks; no agent state |
| `daemon/aitermd/hook_router.py` | modify: no raw body or event name, adapter placement and classification, no agy code |
| `daemon/aitermd/service.py` | modify: adapters by phase, lifecycle hooks, snapshot params through adapters, no agent imports |
| `daemon/aitermd/delivery.py`, `resolver.py`, `corroboration.py`, `hooks_server.py`, `iterm_bridge.py` | modify: `process_refusal`, adapter placement, snapshot evidence hook, MCP hook declaration, adapter tab variables |
| `daemon/aitermd/models.py` | modify: `runs_under` on `Harness` and PI's row, `classify_agent` reads it; `CODEX_THREAD_TAG` leaves. The `HARNESSES` table's header and row strings stay as `SupportTierTests.swift` reads them |
| `daemon/aitermd/__main__.py`, `daemon/tests/conftest.py` | modify: `__main__` passes no agent files; `make_service` passes the file objects as `adapter_options` |
| `daemon/tests/test_agent_boundary.py` | create: the guard |
| `daemon/tests/test_service.py` | modify: a test that a tick runs its observations in the phase order above, if none holds it today |
| other `daemon/tests/*.py` | modify: imports, calls and setup; an assertion on a removed field becomes its one-to-one neutral assertion, never a behaviour change |
| `docs/architecture.md` | modify: the Daemon section's adapters; the 6f reversal and why |
| `docs/status-model.md` | modify: per-source rules as evidence rules declared by agents; the shadow section names where each 3c candidate lives |
| `docs/testing.md` | modify: the guard and its allowlist |
| `daemon/README.md` | modify: where agent knowledge lives; adding a harness is one adapter |
| `docs/operators.md` | check only: the Operator is untouched |
| `docs/plans/2026-12-06-harness-adapters.md` | modify: link this slice; step 4's to-do |

The architecture paragraph says, in short:

- 6f grouped each agent's reading in its own module, but kept a dict of parsers and the service's
  named calls.
- That left the engine, the router, the service, delivery and the resolver branching per agent:
  the research counted them in §3.
- Steps 5 to 7 need one place per harness: the app adapter reads the same shape, launch bundles
  inject per harness, and the MCP serves every harness.
- With a protocol whose hooks default to nothing, a new harness is one module. The engine takes
  only AiTerm events, and a 3c retirement stays inside one agent's module.

## Proof

- **Goldens.** At the end of every slice, `git diff --exit-code 06cb6862 --` over
  `daemon/tests/wire`, `daemon/tests/fixtures/compat`,
  `app/Tests/AiTermCoreTests/Operators/Fixtures` and `compat/` is empty. Never regenerated. At the
  end, the same holds for `app/` as a whole.
- **Judge-only.**
  - Runs: before 4a, after 4b and 4g, and at 4h, always from the repository root.
  - Each "after" saves `build/step-4/judge-after.txt` and `.json`.
  - The proof is two diffs:
    - the cells as `(agent, capability, verdict)` from both `matrix.json` files, read with `jq`;
    - the printed matrix.
  - Both are empty. A timestamp line is the only allowed difference in the printed one, and it is
    named if present.
- **The guard, `test_agent_boundary.py`.** An AST scan of every module under `daemon/aitermd/`
  outside `agents/`. It flags:
  - string constants (docstrings excluded) that hold an agent name as a word (`"/hook/claude"`,
    `"agy"`), or that equal an event name from its list:
    - Claude and Codex: `SessionStart`, `UserPromptSubmit`, `Stop`, `StopFailure`,
      `PermissionRequest`, `Notification`, `SubagentStart`, `SubagentStop`, `PreToolUse`;
    - agy: `PreInvocation`, `PostInvocation`;
    - PI: `session_start`, `agent_start`, `turn_start`, `turn_end`, `agent_settled`,
      `ui_prompt_start`, `ui_prompt_end`, `thinking_level_select`, `model_select`, `rate_limits`;
  - identifiers (names, attributes, function, class and field names) with an agent name as a
    `_` or camel-case segment (`agy_tasks`, `CodexThreads`, `PI_TRUST_PROMPT`; not `pid` or
    `api`).

  The agent names, case-folded, are `claude`, `codex`, `agy`, `antigravity` and `pi`;
  - imports of `agents.claude`, `agents.codex`, `agents.agy` or `agents.pi`.

  It also checks that its event list covers every event name in the compat fixtures' posts:
  `hook_event_name`, and agy's camel-case `hookEventName`. The
  allowlist is `{file: {token: count}}`. The test fails when a token is new, when a count goes over
  its entry, and when an entry is higher than what the scan finds, so each slice must shrink it.
- **The guard's final allowlist** (4h):
  - `models.py`: `AgentKind`'s values, the `HARNESSES` rows (agents, routes, prompt texts) and
    their trust-prompt constants. This is declarative data that `SupportTierTests.swift` reads as
    text; step 5 moves it.
  - `hook_client.py`:
    - its `ROUTES` (`/hook/claude`, `/hook/codex`, `/hook/agy`, `/hook/pi`, `/statusline/agy`);
    - its gate's `PreToolUse`, twice.

    It runs as `python -I` in the CLI's environment and imports nothing from the package, by
    design. `test_hooks_server.py`'s route test gains a check that these agent routes equal the
    hook server's agent routes, so the copy cannot drift.
  - `operator_mcp.py`: Claude Code's `PreToolUse` answer for the Operator gate, twice. The Operator
    is Claude-only until step 7.

  Nothing else.
- **Tests.** No behaviour expectation changes (see the rule under Defaults).
  - `test_tick_budgets.py`'s ceilings hold.
  - `test_iterm_bridge.py` still asserts one variable request per session per tick, with the same
    variable list.
  - `test_program_status.py` still shows the engine untouched by the shadow.
  - New tests: the tick's phase order, the route parity, and one per evidence rule only where no
    test today pins it.
- **Gate.**
  - `scripts/test.sh` green after every slice, from the repository root.
  - Before the merge, `python3 scripts/test-history.py require-full` exits 0, or `scripts/test.sh
    all` runs plain on a clean tree.
- **No live compat run.** If one turns out to be needed, ask first.
- **The maintainer's dev-build check** (optional, after 4h):
  - In the dev build, run a Claude, a Codex, an agy and a PI tab through a turn with an approval,
    plus a Claude subagent, an agy background command and a Claude `/clear`.
  - Expected:
    - rows go working, then needs input, then done;
    - the background cards and the "your prompt" line look as before;
    - `aitermd.log` has no `failed` lines from the tick's steps;
    - `program-status-shadow.jsonl` shows no (agent, pair) that it lacked before the build.

## To-dos

- [x] 4a. Judge-only "before" saved; the guard with today's allowlist; `adapter.py`; each agent's
      adapter, built in `agents/__init__.py`; the architecture reversal paragraph.
- [x] 4b. Turn events: `events.py`, parsers emit them, no event name or raw body outside
      `agents/`, `hook_payloads.py`, `hook_events.py` deleted; judge-only again.
- [x] 4c. Identity and placement: process-id placement, Codex threads, Claude status-line pairing
      and work boundary, `process_refusal`, snapshot params, the MCP hook.
- [x] 4d. Lifecycle and tick: reclassification, `runs_under`, Codex account usage, plans by phase
      in today's order, no agent imports in `service.py` or `__main__.py`.
- [x] 4e. agy posts: classification, the child path, the status-line block, the `Stop` read into
      the agy adapter.
- [x] 4f. agy turn state into `agents/agy.py`; neutral reading inputs; `apply_shown_shells`.
- [x] 4g. Evidence rules; neutral `_apply_state` and settle step; the Codex title as snapshot
      evidence; judge-only again.
- [ ] 4h. Docs; the final allowlist; judge-only after, with its diff; goldens and `app/` byte-equal;
      the full suite.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
