# Codex background terminals on the work card

## Context

Hovering a row's status mark opens the background-work card (`BackgroundCard`). It works for any
status, including the working spinner. Claude Code and Antigravity already fill it with their
background shells while the turn runs: Claude's transcript reader (`agents/claude.py`, confirmed
`backgroundTaskId`) and agy's transcript reader (`status.apply_agy_reading`) set
`SessionInfo.shown_shells`. Codex only reports its subagents, so a Codex row running
`npm test` in a background terminal shows a spinner with nothing behind it.

The 31 Oct research (`docs/research/2026-10-31-live-background-work.md`) deferred Codex terminals.
New evidence from Codex 0.172–0.173 rollouts (last three weeks on this machine):

- A running terminal shows up as an exec result carrying `session_id` and no `exit_code`, either in
  a printed tool output or as `write_stdin({session_id:N})` in a later cell's input.
- Its end is always an `item_completed` `CommandExecution` whose `process_id` is N, with the full
  command. This record sometimes comes *before* the printed start, and that ordering accounts for
  every apparent orphan, including those after `turn_aborted`.
- 1,969 of 1,982 commands that ran 11 s or longer (99.3%) were seen running before they ended.
- The start record doesn't carry the command. The launching cell's source does: in about 55% of
  cases the cell ran exactly one `exec_command`.

**Decided with Laurens:** show the command when the launching cell ran exactly one `exec_command`
with a plain string `cmd`, and "Background terminal" otherwise. Lines are display-only: they never
hold the turn, so the row's status, its spinner and the Operator stay as they are. Claude and agy
need no change.

## Approach

Extend the incremental Codex rollout cursor (`_RolloutCursor.consume` in
`daemon/aitermd/agents/codex.py`) to keep a bounded table of the thread's running terminals:

- **Started:** an exec result that says the process still runs, in either shape Codex 0.173
  writes:
  - code mode: a printed result object (`chunk_id` + integer `session_id`, no `exit_code`) in a
    `custom_tool_call_output`;
  - a direct `exec_command`/`write_stdin` `function_call_output`: its text
    `Process running with session ID N`.

  A running result is live proof whatever produced it, a launch or a poll: a finished process's
  poll returns its `exit_code`, never a running `session_id`. A `write_stdin` naming the id in a
  call's input is weaker evidence, for a cell that printed only the output. It infers a start only
  for an id with no completion on record since that id's last start. **A poll never revives a
  finished terminal:** Codex records the completion, then the final `write_stdin` collects the
  exit. Each start records its rollout timestamp.
- **Ended:** a `CommandExecution` `item_completed` with that `process_id`.
  - **Ids are reused:** Codex allocates them at random from 1,000–99,999 and frees each one on
    exit. So an end only cancels a running report from a cell that was still open when the end was
    recorded: the race where the completion lands just before the cell's output delivers its
    buffered "running" result.
    - Each cell remembers how many completions were on record when it opened, so a yielded cell
      keeps that across the `wait`s that continue it.
    - A running report is dropped only when its id's last completion came after its cell opened,
      or when its cell is unknown.
    - A later start under the same id, from a cell opened since, is a new terminal and shows.
- **Yielded cells:** an `exec` cell can yield before its nested command returns. Real rollouts
  (Codex 0.166 onwards; the committed compat captures hold none) then show:
  - the cell's output `Script running with cell ID N`;
  - a `wait` function call with `{"cell_id": "N"}`;
  - its results in the `wait`'s `function_call_output`.
  - A wait output belongs to the cell it continues, by the cell id the wait names.
  - Running results in it are starts, labelled from that cell's source.
  - The rule is shape-based in every tool output, so a wait is no special case beyond mapping it
    to its cell.
- **Process boundary:** a resumed thread replays an earlier process's starts. If that process died
  before recording completions, those starts would show forever. So terminals that started before
  the tab's Codex process did are dropped. This also holds across a daemon restart. An unknown
  process start shows nothing rather than guessing.
- **Label:** pending call inputs are kept by `call_id` (bounded) until their output arrives.
  - A code-mode `exec` cell containing exactly one `exec_command`, and no `write_stdin`, whose `cmd`
    is one string literal (double-quoted, or a template literal with no `${…}` and no escape): that
    string, exactly as written.
  - The literal must be the whole `cmd` expression: `"npm run " + x` stays generic.
  - `cmd` may stand anywhere in the call's object, once, at its own level.
  - Calls and polls are found only outside string literals and comments, so a `write_stdin` inside
    a patch or a note is no poll. Quoted property keys (`"session_id":`) still count.
  - A direct `exec_command` function call: its JSON `cmd`.
  - Anything else, or a first sighting through `write_stdin`/`wait`:
    `BackgroundJob("shell", "Background terminal", display_label="Background terminal")`, so the
    card draws a description line, not a fake command chip.
- **Cost:** keep the existing byte-marker prefilter and add only markers specific to these records,
  so ordinary lines stay unparsed. A rewrite or clipped first read resets the table, as the other
  cursor fields do.

The data path carries both timestamps:

- `CodexReading` gains `terminals: tuple[CodexTerminal, ...] | None`, where
  `CodexTerminal(job: BackgroundJob, started_at: float)` uses the start record's rollout timestamp.
  The value is None when the rollout can't be read.
- `rollout_plan.read()` also reads each captured tab's Codex process start, off the loop, with
  `ps -o lstart= -p <job_pid>` cached per pid, and returns it beside the reading.
- `rollout_plan.apply` filters per tab: `started_at >= process start`, or nothing when the start
  is unknown. It then hands the remaining `BackgroundJob`s to a new
  `StatusEngine.apply_codex_terminals(sid, jobs)`, which sets `shown_shells` the way
  `apply_agy_reading` does.

The existing corroboration keys guard against a thread or process change between read and
apply. `work_items` already emits reader shells with
`holdsTurn: false`. Nothing changes on the wire and no Swift changes: the card already draws
`kind: shell` lines, each with the terminal's mark (`BackgroundCard.mark`). `reset_turn`/`agent_exited` already clear `shown_shells`
when the conversation or process goes away.

Out of scope: terminals of Codex subagent threads (separate rollouts), and terminals launched before
a clipped first read of a rollout over 8 MB.

## Files

- `daemon/aitermd/agents/codex.py` — modify: the cursor's terminal table, label extraction,
  `CodexReading.terminals` and the hand-off in `rollout_plan.apply`.
- `daemon/aitermd/status.py` — modify: `apply_codex_terminals`, which sets the shells it is
  given. The process boundary is applied before it, by `codex.current_terminals` in
  `rollout_plan.apply`.
- `daemon/aitermd/models.py` — modify: the `shown_shells`/`BackgroundJob` comments now name Codex.
- `daemon/tests/builders.py` — modify: builders for an exec cell, its output, a `write_stdin` cell
  and a `CommandExecution` completion.
- `daemon/tests/test_codex_sessions.py` — modify: reader tests.
- `daemon/tests/test_service.py` — modify: through a real tick (rollout read → apply → engine),
  Codex terminals reach `work` without holding the turn or changing state, and resume filtering
  by the process start.
- `docs/status-model.md` — modify: the Codex work paragraph ("Codex and PI send no Stop list…").
- `docs/research/2026-10-31-live-background-work.md` — modify: a short dated addendum with the
  0.173 evidence above, which supersedes "Codex terminal detail stays deferred".

## Proof

Tests (written first, failing before the change):

- Single-command cell → line with that command; ends on its `CommandExecution`.
- Multi-command cell, or first seen through `write_stdin` → "Background terminal".
- End recorded before the printed start of the same pending call → never shown.
- A terminal reusing an id that ended earlier → shown, then ended by its own completion.
- Yielded cell: its running result delivered by a later `wait` → shown, labelled from the cell.
  A completion recorded between the yield and that `wait` → not shown.
- Completion, then a final `write_stdin` poll of that id (input, and output with `exit_code`) →
  stays gone.
- Direct `exec_command` with `Process running with session ID N` → line with its `cmd`.
- Resume, through `rollout_plan` read → apply with a stubbed process start: a start written
  before the process began, with no completion → not shown; one after → shown. An unknown process
  start → nothing shown.
- A result with `exit_code` (a foreground command) → never shown.
- A `session_id` inside unrelated output text, such as an MCP result → not a terminal.
- A rewritten rollout drops the table; an unreadable one yields `None`.
- The table and pending inputs stay bounded.
- Status: the session stays `working`/`done` as before, and `work` lists the shell with
  `holdsTurn: false`.

Gate: `scripts/test.sh`. Wire goldens must stay untouched.

Live check (maintainer, via `scripts/run-dev.sh`):

1. In a Codex task, ask it to run `sleep 60; echo done` in a background terminal and keep working.
   Hover the spinner: the card shows `Shell  sleep 60; echo done`. It goes once the command ends.
2. Do the same in a Claude tab (`run_in_background`) and an agy tab, to confirm their existing
   behaviour.

## To-dos

- [ ] Reader: started/ended table from printed results and `CommandExecution`, generic label, with
      tests.
- [ ] Labels: single-command cell and direct `exec_command`, with tests.
- [ ] Engine: `CodexReading.terminals` → `apply_codex_terminals` → `shown_shells`, with the status
      test.
- [ ] Docs: `status-model.md` paragraph and the research addendum.
- [ ] Gate green; hand the live check to the maintainer.
