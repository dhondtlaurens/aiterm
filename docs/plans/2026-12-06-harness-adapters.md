# Harness adapters: a capability matrix, closed gaps, and terminal-reported state

Input: `docs/research/2026-12-05-harness-touchpoints.md` (committed with the plan, force-added past the
`docs/research/` ignore rule like the two research files already tracked).

## Goal

AiTerm drives Claude Code, Codex, Antigravity and Pi through 186 harness touchpoints, about 45
capabilities in the research catalog. Two problems:

- **The touchpoints leak.** Outside `Harness+Agents.swift` there are 7 agent `switch` statements and
  about 74 agent literals. The daemon's engine and router still branch per harness, despite
  `agents/`.
- **The compatibility check gives one bit per run.** One red test leaves all four CLIs unverified,
  and nothing says which feature broke.

The research also found that all four CLIs already report their own state over `OSC 7501`, and that
iTerm2 exposes it as the session variable `status`. That could replace several bespoke
state sources.

This plan delivers the recommendations in order:

- **Steps 1–3 in full:** the capability matrix, closing the untested cells, and `OSC 7501` in
  shadow mode.
- **Steps 4–7 as a roadmap.** Each is re-planned in detail when its turn comes, because it depends
  on step 3's findings and on open probes.

Each step ships as its own branch and merge. Step 1 is built on `feat/compatibility`; later steps
each get their own worktree.

## Approach

Three layers, as the research recommends: `OSC 7501` program status as the shared base, one AiTerm MCP server for agent requests, one adapter per harness for the rest, with `compat/capabilities.json` as the schema the code and the compatibility check share.

### Decisions taken while grilling

- **Plan shape:** a roadmap of all seven steps, with full slice files for steps 1–3.
- **Verification is per CLI.** A CLI's major.minor is written to `compat/verified.json` when its
  matrix row has no failed cell. Untested cells don't block, but they are listed. Other CLIs'
  results never block it.
- **Defaults chosen without asking**, as the obvious picks:
  - the shadow reads `status` in the existing per-tick variable batch (pull, no extra request);
    push through a `VariableMonitor` is decided at retirement;
  - shadow disagreements go to a capped JSONL file, because `aitermd.log` is truncated at every app
    start;
  - the app's Settings line is unchanged in step 1;
  - capability ids are stable slugs.

### Capability vocabulary (the schema)

`compat/capabilities.json` maps harness → capability → `{support, via, untested?}`:

- `support` is `native` (the harness says it), `derived` (AiTerm infers it) or `unsupported`.
- `via` is a short description of the mechanism.
- `untested`, when present, is the reason a supported cell has no test.

Rows follow the research catalog; every catalog row maps to one capability (step 1 records the
mapping in the manifest):

| Group | Capabilities |
|---|---|
| state | `state.session-start`, `state.working`, `state.needs-input`, `state.done`, `state.error`, `state.interrupted`, `state.nested-prompt`, `state.your-prompt`, `state.program-status` (the new OSC 7501 one) |
| identity | `identity.placement`, `identity.process`, `identity.conversation`, `identity.transcript`, `identity.version`, `identity.cwd`, `identity.process-start` (a new process in the same tab), `identity.post-origin` (a post from a nested or foreign agent rejected) |
| children and work | `children.subagents`, `children.subagent-labels`, `children.teammates`, `work.background` |
| usage | `usage.limits`, `usage.resets`, `usage.context`, `usage.tokens` |
| launch | `launch.task`, `launch.resume`, `launch.review`, `launch.headless`, `launch.worker`, `launch.operator` |
| catalogue | `catalogue.models`, `catalogue.skills` |
| delivery | `delivery.paste`, `delivery.submit` |
| driver | `driver.install`, `driver.transport`, `driver.probe` (the driver's self-test and version probe) |
| Operator and workers | `worker.reply`, `operator.tools`, `operator.gate` |

The matrix gives each cell one verdict: `pass`, `fail`, `stale` (this version's capture failed, so
its contract result is about an old fixture), `untested` (supported, but no test ran) or
`unsupported`.

## Files

Per step, in its slice file:

- [1. Capability manifest, mapped tests, matrix, per-CLI verification](2026-12-06-harness-adapters/1-capability-matrix.md)
- [2. Close the untested cells](2026-12-06-harness-adapters/2-untested-cells.md)
- [3. `OSC 7501` program status in shadow](2026-12-06-harness-adapters/3-program-status-shadow.md)
- [4. Daemon adapter contract](2026-12-06-harness-adapters/4-daemon-adapter-contract.md)
- [5. App adapter](2026-12-06-harness-adapters/5-app-adapter.md)
- [6. Per-session bundles](2026-12-06-harness-adapters/6-per-session-bundles.md)
- [7. AiTerm MCP for every harness](2026-12-06-harness-adapters/7-aiterm-mcp.md)

## Steps 4–7: the roadmap

Each step is planned in detail (`/psg:plan`) when its entry criteria hold.

| Step | Goal | Entry criteria | Proof |
|---|---|---|---|
| 4. Daemon adapter contract | The engine takes only AiTerm events: session started with a reason, working, needs input with a kind, turn ended (done, error, interrupted), subagent, work list, usage, context, identity. The leaks in `status.py`, `hook_router.py`, `service.py`, `delivery.py` and `resolver.py` move into `agents/`. This deliberately reverses 6f's "no protocol per agent". | Step 3's retirement decisions known, so the contract has no evidence sources about to be removed | Contract and wire goldens byte-equal; matrix unchanged; a grep guard for agent literals outside `agents/` |
| 5. App adapter | The 7 switches and about 74 literals go behind `Harness`; usage becomes one list instead of a struct field per vendor; the manifest is read at runtime for support facts | Step 4 merged (usage on the wire becomes a deliberate wire change) | Snapshots unchanged; a grep guard; wire goldens re-recorded on purpose with a note |
| 6. Per-session bundles | Task launches carry the adapter: Claude `--plugin-dir`/`--settings`, Pi `-e`, Codex `-c`, agy `--settings`. Global config edits become optional | Probes settled: Codex hook trust without the bypass flag, agy per-session hooks; step 3 shows whether `OSC 7501` alone covers hand-started tabs | The capture installs via launch injection; the matrix stays green |
| 7. AiTerm MCP for every harness | The Operator can run on any harness, and workers report through an MCP tool, with identity by parent pid | Step 6 (MCP injected per session); a gate design for the non-Claude Operator | An Operator capture per harness; `operator.tools` and `operator.gate` cells pass |

## Proof

- Each step ends with `scripts/test.sh` green on the branch and `scripts/compat-check.sh` showing
  the matrix.
- The run that introduces the step's cells shows them `pass`.
- Before merging: the full suite (`test-history.py require-full`).

## To-dos

- [x] Step 1: capability matrix ([slice](2026-12-06-harness-adapters/1-capability-matrix.md)), on `feat/compatibility`.
- [x] Step 2: untested cells ([slice](2026-12-06-harness-adapters/2-untested-cells.md)), own branch.
- [ ] Step 3: `OSC 7501` shadow ([slice](2026-12-06-harness-adapters/3-program-status-shadow.md)), own branch; 3c retirement planned after a week of shadow data.
- [x] Step 4: daemon adapter contract ([slice](2026-12-06-harness-adapters/4-daemon-adapter-contract.md)), own branch; planned before 3c, because its evidence contract names no source and 3c's retirements then stay inside `agents/`.
- [x] Step 5: app adapter ([slice](2026-12-06-harness-adapters/5-app-adapter.md)), own branch (`feat/step-5`).
- [x] Step 6: per-session bundles ([slice](2026-12-06-harness-adapters/6-per-session-bundles.md)), own branch (`feat/step-6`).
- [x] Step 7: AiTerm MCP for every harness ([slice](2026-12-06-harness-adapters/7-aiterm-mcp.md)), own branch (`feat/step-7`).
