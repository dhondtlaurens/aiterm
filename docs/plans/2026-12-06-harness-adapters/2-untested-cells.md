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
  FOXTROT` with a short yield, and the session stays open for about 25 s. New
  `test_codex_rollout_shows_its_background_terminal_start_and_end`, which replays the rollout.
- **claude, `state.needs-input` (session file).** Open the asking session with `claude_sessions`
  and poll `look()` through the hold. `capture_claude` merges `asking.session_files` with the main
  session's, so `sessions/waiting.json` is written. The session-file test then requires it, read
  as needsInput.
- **claude, `state.session-start` (`/clear`).** A `clear` turn: `/clear`, then a prompt. Extend
  `test_claude_session_start_reads_as_a_new_conversation` with `source == "clear"`, a new session
  id, and a prompt after it.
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
- **claude and codex, `state.interrupted`.** A new `interrupt` turn starts `sleep 20` and presses
  Esc once the turn is working. New `test_claude_reads_an_interrupted_turn` (its interruption
  reader on the transcript) and `test_codex_rollout_reads_turn_aborted`.
- **claude, `identity.process-start`.** The session-file test also asserts `startedAt`, which
  AiTerm compares to tell a new process in the same tab.
- **claude, `identity.post-origin`.** The hook test asserts that each captured post carries
  `hook_event_name` on its own route and no camelCase `hookEventName`, which is what
  `parse_claude_hook` rejects as a foreign post.
- **pi, `identity.post-origin`.** Pi's extension filters on `ctx.hasUI` before posting, so the post
  carries no flag to check. The capture's headless `pi -p` run (`challenge`), which already runs
  with the extension loaded while the listener is up, records in `capture.json` how many posts it
  made. New `test_pi_headless_run_posts_nothing` requires zero.
- **claude, `catalogue.models` (`claude-state.json`).** New Swift
  `claudesStateAddsItsExtraModelOptions`.
- **pi, `state.nested-prompt`.**
  - A scratch extension, kept as a constant inside `compat_capture.py` and not in `compat/drivers/`,
    calls `ctx.ui.confirm` on a `bash` call whose command contains `GOLF`. It is modelled on Pi's
    bundled `permission-gate.ts`.
  - The turn waits for `ui_prompt_start`, then sends Enter.
  - New `test_pi_ui_prompt_reads_as_needs_input_and_its_end`.
- **Declared untested, with a reason in the manifest:**
  - Claude `state.error` (`StopFailure` cannot be provoked cheaply);
  - `children.teammates`;
  - `usage.resets`;
  - launches beyond the `--help` flag check (`launch.resume`, `launch.review`, `launch.worker`,
    `launch.operator`): only their flags are checked, as notes on `launch.task`;
  - `identity.process-start` for Codex, agy and Pi: AiTerm reads it from the process table, not
    from the CLI;
  - `driver.probe`: an app self-test run from Settings, covered by unit tests; the driver template
    tests cover what it checks;
  - Pi `driver.install`: the extension loads through `-e` and has no merge template to compare;
    its posts test shows it loaded, as a note;
  - Claude `operator.tools` and `operator.gate`: the Operator capture is step 7's;
  - `state.program-status`: slice 3 adds its test and removes this reason;
  - Claude and Codex `catalogue.skills` discovery from disk: the skill-file contract covers the
    files the capture plants, not a person's own skill folders, which a scratch home cannot hold.

  The proof checks this list against the manifest: every supported cell left without a test is in
  it, with its reason.

## Files

| File | Change |
|---|---|
| `daemon/tools/compat_capture.py` | modify: the new turns and sessions, the merged Claude session files, the process records, the agy transcript copy, the Pi gate extension |
| `daemon/tests/test_compat_captures.py` | modify: new and extended tests |
| `app/Tests/AiTermTests/CompatTranscriptTests.swift`, `app/Tests/AiTermCoreTests/CompatContractTests.swift` | modify: the agy transcript test, the Claude state test |
| `compat/capabilities.json` | modify: untested reasons |
| `daemon/tests/fixtures/compat/*` | written by the capture run |

## Proof

- Each new test fails on a hand-edited capture: drop a field or an event, then restore it.
- `compat-check.sh` shows those cells `pass`, and the untested list is exactly the declared
  reasons.
- No permanent agy allow rule is added; checksums of the real config folders are unchanged.
- `scripts/test.sh`.

## To-dos

- [ ] agy usage assertion.
- [ ] agy asking session, approval test, and the own-conversation grouping.
- [ ] agy worker transcript copy and the Swift test.
- [ ] Codex background terminal turn and its test.
- [ ] Claude `waiting` and `/clear`; the 7-day test; the context-token assertion; the state-models
      test.
- [ ] Process records and the classification test.
- [ ] The interrupt turn and its two tests; `startedAt`; the Claude origin assertion; the Pi
      headless post count and its test.
- [ ] Pi UI prompt extension, turn and test.
- [ ] Manifest reasons; a capture run; matrix review.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
