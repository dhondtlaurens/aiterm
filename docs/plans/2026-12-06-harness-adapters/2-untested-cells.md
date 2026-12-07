# 2. Close the untested cells

## Goal

Every supported cell that a capture can provoke has a passing test. The cells it cannot
provoke are named in the manifest with the reason.

## Approach

Runners in `compat_capture.py`, tests in the existing suites, each marked or mapped to its
capability.

- **agy, `usage.limits`.** No capture change, because the existing posts carry `quota`. New
  `test_agy_status_line_quota_reads_as_its_usage`.
- **agy, `state.needs-input`.**
  - Add a second, asking session after the main one. Launch it without
    `--dangerously-skip-permissions`, with `"permissions":{"ask":["command(*)"]}` added to its
    `--settings`, as `delivery_check.agent_command` does. The settings keep `statusLine` and
    `trustedWorkspaces`, or no status-line posts arrive.
  - The turn runs `echo GOLF-…` and is approved with Enter after a hold.
  - Compare `delivery_check.agy_allowed(home)` before and after: the capture must leave no
    permanent rule in the real home.
  - `agy_conversations()` groups by tab, so the own-conversation count in
    `test_agy_tells_a_subagents_posts…` stays right.
  - New `test_agy_status_line_reads_a_pending_approval_as_needs_input`.
- **agy, `worker.reply`.**
  - Also save the plain `transcript.jsonl` that sits beside `transcript_full.jsonl`, at the path
    `WorkerTranscript` reads. Rename the current file to `transcript_full.jsonl`, and update the
    agy transcript test.
  - New Swift `antigravitysTranscriptGivesItsLastReply`, with an agy branch in the test's
    `conversation(_:)`.
- **codex, `work.background`.** New `backgroundTerminal` turn: `exec_command` runs `sleep 15; echo
  FOXTROT` with a short yield, and the session stays open until the rollout records its end. New
  `test_codex_rollout_shows_its_background_terminal_start_and_end`, which replays the rollout.
  - **Reader fix, found by this test.** A model may start the command from a code-mode cell that
    prints only `r.output` and `r.session_id`: no result object, no "Process running" line, so
    `_Terminals` never saw it, and AiTerm missed a real background terminal. Codex 0.174 records its
    own command sessions (`world_state.command_sessions`, `Running` then `Exited`). `_Terminals`
    now reads them: a `Running` id shows, labelled by the cell whose output printed that id alone,
    and an `Exited` one ends. A `Running` id that ended shows again only when a cell opened since
    printed it (ids are reused), the rule a running report already follows. Unit tests in
    `test_codex_sessions.py`; `daemon/aitermd/agents/codex.py` joins the Files table.
- **claude, `state.needs-input` (session file).** Open the asking session with `claude_sessions`
  and poll `look()` through the hold. `capture_claude` merges `asking.session_files` with the main
  session's, so `sessions/waiting.json` is written. The session-file test then requires it, read
  as needsInput.
- **claude, `state.session-start` (`/clear`).** A `clear` turn: `/clear`, then a prompt. Extend
  `test_claude_session_start_reads_as_a_new_conversation` with `source == "clear"`, a new session
  id, and a prompt after it.
  - The `subagent` and `backgroundShell` turns now wait for the turn Claude takes on its own once the
    work ends (`<agent-message`, `<task-notification>`, then its Stop). Typed sooner, the next prompt
    queued behind it, and `/clear` carried the shell's end notice into the next conversation.
- **claude, `usage.limits` (7-day).** A separate
  `test_claude_status_line_gives_its_weekly_limit` asserts `seven_day`. It skips when the
  account's plan has no weekly limit; the skip only notes the cell, because the 5-hour test
  already judges it.
- **claude, `usage.tokens`** (research row 4.4, context tokens). New
  `test_claude_status_line_gives_its_context_tokens`: `_context_tokens` gives a count.
- **every CLI, `identity.process`.** The capture saves each session's `commandLine` as iTerm2
  reports it, reduced to what `models.classify_agent` reads: the basename of `argv[0]`, and for a
  `node` process the basename of `argv[1]`. No path is kept, so `leaks()` has nothing in the home
  folder to refuse. New parametrised `test_each_cli_process_classifies_as_its_agent`.
  - Only once the tab's CLI has posted from that tab: the CLI's own word that it runs there, not
    `classify_agent`'s. The shell profile's own commands are never kept.
  - Only a name shaped like a program's (`PROGRAM_NAME`). A process can name itself anything: the
    first capture recorded an npm auth string as a process name, base64, which `leaks()` cannot
    see.
- **claude and codex, `state.interrupted`.** A new `interrupt` turn starts `sleep 20` and presses
  Esc once the turn is working. New `test_claude_reads_an_interrupted_turn` (its interruption
  reader on the transcript) and `test_codex_rollout_reads_turn_aborted`.
  - It is the last turn of each main tab: Esc can leave the interrupted prompt in the input box.
  - So Codex's main rollout now ends on `turn_aborted`. `test_codex_rollout_ends_its_turn` replays
    the rollout and requires each `task_complete` to read as done, instead of reading the final
    state alone.
- **claude, `identity.process-start`.** New `test_claude_session_file_names_its_process_start`:
  `startedAt`, which AiTerm compares to tell a new process in the same tab.
- **claude, `identity.post-origin`.** New `test_claude_hook_posts_carry_the_name_a_foreign_post_lacks`:
  each captured post carries `hook_event_name` and no camelCase `hookEventName`, which is what
  `parse_claude_hook` rejects as a foreign post. Each cell has a test of its own, so each fails alone.
- **pi, `identity.post-origin`.** Pi's extension filters on `ctx.hasUI` before posting, so the post
  carries no flag to check. The Oracle's `challenge` launch turns extensions off, so after it the
  capture makes a second `pi -p` run without `--no-extensions` (`pi_headless_launch`), as a headless
  child of an interactive Pi loads them. It runs off the event loop so the listener answers any
  post, and the scratch gate extension writes a mark file when it loads with no UI.
  `capture.json` records the post count and the mark; new `test_pi_headless_run_posts_nothing`
  requires the mark and zero posts.
- **claude, `catalogue.models` (`claude-state.json`).** New Swift
  `claudesStateAddsItsExtraModelOptions`.
- **pi, `state.nested-prompt`.**
  - A scratch extension, kept as a constant inside `compat_capture.py` and not in `compat/drivers/`,
    calls `ctx.ui.confirm` on a `bash` call whose command contains `GOLF`. It is modelled on Pi's
    bundled `permission-gate.ts`.
  - The turn waits for `ui_prompt_start`, then sends Enter.
  - New `test_pi_ui_prompt_reads_as_needs_input_and_its_end`.
- **Cells the first list missed**, found by comparing it with `compat-check.sh --judge-only` and the
  manifest guard's untested list, each tested from the captures already taken (the Pi UI prompt
  excepted):
  - **pi, `state.working` and `state.done`.** `agent_start` reads as working and `agent_settled` as
    done; until now only the `plain` turn judged `state.done`.
  - **pi, `state.needs-input`.** The UI-prompt test also judges it: `ui_prompt_start` reads as
    needsInput.
  - **pi, `driver.install`.** Pi loads `~/.pi/agent/extensions/aiterm-status.ts`, the file the
    capture writes into its scratch agent dir, not a `-e` extension. New Swift
    `thePiDriverInstallsTheExtensionTheCaptureLoads`: `PiDriver.install` writes the bundled
    `hooks/pi-aiterm-status.ts` with only the socket filled in, which is what the capture loads.
  - **every CLI, `identity.placement`.** New `test_each_post_names_the_tab_it_came_from`, over Codex,
    agy and Pi: every post carries `_aiterm_iterm_session_id`, its parser keeps it, and one
    conversation's posts name one tab. Claude places by process id instead: new
    `test_claude_session_file_names_its_process_and_conversation`.
  - **codex, `identity.transcript`.** New `test_codex_rollout_is_found_by_its_thread`.
  - **agy, `children.subagent-labels`.** New `test_agy_transcript_labels_its_subagent_by_its_role`:
    the `role` its invoke_subagent call names, which AiTerm labels its row with.
- **Declared untested, with a reason in the manifest:**
  - Claude `state.error` (`StopFailure` cannot be provoked cheaply);
  - `children.teammates`;
  - `usage.resets`;
  - launches beyond the `--help` flag check (`launch.resume`, `launch.review`, `launch.worker`,
    `launch.operator`): only their flags are checked, as notes on `launch.task`;
  - Codex `identity.process-start`: AiTerm reads it from the process table, not from the CLI
    (agy and Pi do not support the cell);
  - `driver.probe`: an app self-test run from Settings, covered by unit tests; the driver template
    tests cover what it checks;
  - Claude `operator.tools` and `operator.gate`: the Operator capture is step 7's;
  - `state.program-status`: slice 3 adds its test and removes this reason;
  - Claude and Codex `catalogue.skills` discovery from disk: the skill-file contract covers the
    files the capture plants, not a person's own skill folders, which a scratch home cannot hold.

  The proof checks this list against the manifest: every supported cell left without a test is in
  it, with its reason.
- **Flakes seen in the capture runs, left for later hardening.** Codex once answered the subagent
  turn without starting a subagent, and one agy run had the parent resume before its child's last
  Stop, which `…_recovers_when_child_final_stop_is_dropped` read as an ordering failure. Both
  passed on a recapture; neither turn nor test changes here.

## Files

| File | Change |
|---|---|
| `daemon/tools/compat_capture.py` | modify: the new turns and sessions, the merged Claude session files, the process records, the agy transcript copy, the Pi gate extension and headless run |
| `daemon/tools/compat_matrix.py` | modify: the new turns in `TURN_CAPABILITIES` |
| `daemon/tests/test_compat_captures.py` | modify: new and extended tests |
| `daemon/tests/test_compat_capture.py` | modify: unit tests of the capture's new helpers |
| `daemon/tests/test_compat_manifest.py` | modify: a guard that each capture function's declared turns run under `log.turn` and are mapped |
| `daemon/aitermd/agents/codex.py`, `daemon/tests/test_codex_sessions.py`, `daemon/tests/builders.py` | modify: background terminals from Codex's command sessions |
| `app/Tests/AiTermTests/CompatTranscriptTests.swift`, `app/Tests/AiTermCoreTests/CompatContractTests.swift` | modify: the agy transcript test, the Claude state test, the Pi driver test |
| `compat/capabilities.json` | modify: untested reasons, Swift test mappings |
| `daemon/tests/fixtures/compat/*`, `compat/verified.json` | written by the capture run |
| `docs/testing.md` | modify: the turn guard and the untested reasons |
| `docs/workflow/verify.md` | modify: run the compatibility check and Swift tests from the repository root |

## Proof

- Each new test fails on a hand-edited capture: drop a field or an event, then restore it. The
  Pi driver test reads no capture, only the bundled extension, so no capture edit can fail it.
- `compat-check.sh` shows those cells `pass`, and the untested list is exactly the declared
  reasons.
- No permanent agy allow rule is added; checksums of the real config folders are unchanged.
- `scripts/test.sh`.

## To-dos

- [x] agy usage assertion.
- [x] agy asking session, approval test, and the own-conversation grouping.
- [x] agy worker transcript copy and the Swift test.
- [x] Codex background terminal turn and its test.
- [x] Claude `waiting` and `/clear`; the 7-day test; the context-token assertion; the state-models
      test.
- [x] Process records and the classification test.
- [x] The interrupt turn and its two tests; `startedAt`; the Claude origin assertion; the Pi
      headless post count and its test.
- [x] Pi UI prompt extension, turn and test.
- [x] The missed cells: Pi working, done and driver install; placement; Codex transcript; agy
      subagent labels.
- [x] Manifest reasons; a capture run; matrix review.
- [x] Review fixes: Codex reused ids and padded bare ids; the Pi headless run with its extensions
      loaded, recaptured.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
