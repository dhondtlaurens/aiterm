# AiTerm harness compatibility: coverage inventory (2026-12-05, branch feat/compatibility)

Read-only research. Sources: `scripts/compat-check.sh`, `daemon/tools/compat_capture.py`,
`daemon/tools/delivery_check.py`, `daemon/tools/worker_guard_check.py`,
`daemon/tests/test_compat_captures.py`, `app/Tests/AiTermCoreTests/CompatContractTests.swift`,
`app/Tests/AiTermTests/CompatTranscriptTests.swift`, the fixtures under
`daemon/tests/fixtures/compat/`, `daemon/aitermd/agents/*.py`, `daemon/aitermd/models.py`,
`app/Sources/AiTermCore/Harnesses/`, `app/Sources/AiTerm/Operators/WorkerTranscript.swift`,
`docs/architecture.md` ("Where the facts come from"), the two plans.
`pytest -q tests/test_compat_captures.py` run read-only: 28 passed in 0.17 s (the worktree has no
`daemon/.venv`; the main checkout's venv was used).

---

## 1. Every assertion, grouped by touchpoint and harness

Legend: **P** = `test_compat_captures.py` (pytest), **S** = `CompatContractTests` (Swift, Core),
**T** = `CompatTranscriptTests` (Swift, app), **D** = delivery check scenario (live, writes
`delivery-policy.json`), **G** = worker-guard probe (live, opt-in Swift test, NOT run by compat-check).

### Cross-harness / meta

| Test | Harnesses | What it asserts |
|---|---|---|
| P `test_each_capture_names_the_version_it_was_taken_from[claude/codex/agy/pi]` | all 4 | `version.txt` == `capture.json.version`. Both written by the same capture, so it is a self-consistency check, not "installed == captured". |
| S `theLaunchTemplatesAreWhatTheAppRuns` | all 4 | `compat/launch.json` == every command line the app builds (task, resume, challenge; worker/review for workerAgents; operator/operatorResume for Claude). Not capture-based. |
| S `everyFlagTheAppPassesIsOneTheCLIKnows(_:)` (parametrised x4) | all 4 | Every `-flag` in launch.json appears in the captured `help.txt`, or is proved by `probes.json` (only Claude's `--append-system-prompt-file`, marker ZULU). |
| S `eachHeadlessAnswerReadsAsTheAppReadsIt` | all 4 in ONE test | `OracleLaunch.critique` reads "OK" from each captured headless challenge (Claude `-p --output-format json`, Codex `exec -o` answer file, Pi `-p` stdout, agy `-p --output-format json`). One failing harness fails the whole test. |
| P `test_native_parent_captures_link_child_labels_to_hook_ids` | claude + codex in ONE test | Parent transcript/rollout maps the SubagentStart `agent_id` to its label ("Reply with CHARLIE" / "Charlie"). |

### Claude Code

| Touchpoint (feature) | Tests |
|---|---|
| Hook delivery: events arrive | P `test_claude_posts_every_event_the_capture_raised` (SessionStart, UserPromptSubmit, PermissionRequest, Notification, SubagentStart, SubagentStop, Stop) |
| Status dot from hooks | P `test_claude_hook_posts_read_as_the_events_aiterm_tracks` (every post parses with session_id+cwd; PermissionRequest -> needsInput; UserPromptSubmit carries the first prompt; Stop -> done; Notification only checked to carry a string `notification_type`) |
| Conversation start | P `test_claude_session_start_reads_as_a_new_conversation` |
| Subagents (start, transcript, end) | P `test_claude_names_each_subagent_and_where_it_writes_and_that_transcript_ends` (SubagentStart id+transcript; matching SubagentStop; `SubagentTranscripts` sees `ended_at`) |
| Subagent labels | P `test_native_parent_captures_link_child_labels_to_hook_ids` |
| Background work (Stop's list) | P `test_claude_stop_names_the_shell_it_left_running` (shell job with DELTA-DONE) |
| Background shell start/end from transcript | P `test_claude_transcript_shows_the_background_shell_start_and_end` (`BackgroundTranscripts` before/after the task-notification) |
| Usage + context (status line) | P `test_claude_status_line_gives_usage_context_and_transcript` (ticks arrive; last has context % + transcript; session id known; `usage.five_hour` present; some tick has context) |
| Session file corroboration | P `test_claude_session_file_names_its_process_version_and_a_known_status` (each captured session file parses, version matches, status in FILE_STATUS) |
| Model list | S `claudesCatalogueReadsAsItsOwnModelsAndEfforts` (ids+efforts equal the raw catalogue, not the alias fallback, include the captured model) |
| Driver install | S `theClaudeDriverTemplateIsWhatTheAppMerges` (template in step; the capture installs from it) |
| Headless/Oracle | S `eachHeadlessAnswerReadsAsTheAppReadsIt` |
| Launch flags | S `everyFlagTheAppPassesIsOneTheCLIKnows(.claude)` |
| Worker reply (Operator) | T `claudesConversationFileGivesItsLastReply` |
| Messaging (typing) | D startupPaste, updatePaste (n/a: no update marker), idleSubmit, multiLine, busyQueue, takeover, menuPaste, approvalRace, permissionPaste |

### Codex

| Touchpoint | Tests |
|---|---|
| Hook delivery | P `test_codex_posts_every_event_the_capture_raised` (SessionStart, UserPromptSubmit, PermissionRequest, SubagentStart, SubagentStop, Stop) |
| Status dot from hooks | P `test_codex_hook_posts_read_as_the_events_aiterm_tracks` (all parse; sessionStart; first prompt; PermissionRequest -> needsInput; Stop -> done; SubagentStart has subagent_id) |
| Rollout: version, context, turn end, usage | P `test_codex_rollout_gives_version_context_turn_and_rate_limits` (version == captured; context not None; turn == done; `rate_limits()` gives a 5h or 7d window) |
| Tab-title corroboration | P `test_codex_tab_title_spins_while_it_works` (some title has the braille spinner) |
| Subagent labels | P `test_native_parent_captures_link_child_labels_to_hook_ids` |
| Model list | S `codexsModelCacheReadsAsItsOwnModelsAndEfforts` |
| Driver install | S `theCodexDriverTemplateIsWhatTheAppMerges` |
| Headless/Oracle, flags | S `eachHeadlessAnswerReadsAsTheAppReadsIt`, `everyFlagTheAppPassesIsOneTheCLIKnows(.codex)` |
| Worker reply | T `codexsRolloutGivesItsLastReply` |
| Messaging | D same nine scenarios (updatePaste real: Codex has an update marker) |
| Worker guard | G `WorkerGuardCodexTests.realCodexRetainsTheGuardWhenItsSandboxIsBypassed(unsafe:)` (AITERM_CODEX_GUARD_PROBE=1; scripted local Responses server, no account) |

### Antigravity (agy)

| Touchpoint | Tests |
|---|---|
| Hook delivery | P `test_agy_hooks_post_every_event_the_capture_raised` (SessionStart, PreInvocation, Stop) |
| Status dot from hooks | P `test_agy_hook_posts_read_as_turns_on_its_conversation` (all parse with session, cwd, transcript; sessionStart first, working, done last) |
| Subagent vs own conversation (/clear) | P `test_agy_tells_a_subagents_posts_from_a_conversation_of_the_tabs_own` (two own conversations, children disjoint) |
| Stop's fullyIdle (work left running / subagent end) | P `test_agy_stop_says_whether_work_is_left_running` |
| Background command + subagent from transcript | P `test_agy_transcript_names_its_background_command_its_end_and_its_subagent` (`AgyTranscripts` line by line: `sleep 20` seen, then gone; subagents == hook children) |
| Status line: background count | P `test_agy_status_line_counts_background_commands` |
| Status line: state, context, version, running subagents, transcript path, email scrub | P `test_agy_status_line_reads_its_state_context_and_version` |
| Subagent end recovery (replay through the real router) | P `test_agy_captured_subagent_turn_recovers_when_child_final_stop_is_dropped` (the only contract test that drives `HookRouter`/status engine end to end) |
| Model list | S `antigravitysModelListReadsAsEveryRow` (every row read, ids unique, captured model present) |
| Skills/plugins | S `nativeSkillQueriesMatchTheCapturedTerminalCatalogues` (agy + pi in one test: probe args == `skillListArguments`, synthetic plugin read) |
| Driver install | S `theAntigravityDriverTemplateIsWhatTheAppMerges` (named hook); S `antigravityWorkersLaunchWithTheQuestionDenial` (worker hook template == `WorkerGuardLaunch` output; not capture-based) |
| Headless/Oracle, flags | S `eachHeadlessAnswerReadsAsTheAppReadsIt`, `everyFlagTheAppPassesIsOneTheCLIKnows(.agy)` |
| Messaging | D same nine scenarios (updatePaste n/a) |
| Worker guard | G `WorkerGuardAgyTests.realAntigravityRetainsTheGuardWhenItSkipsPermissions(unsafe:)` (AITERM_AGY_GUARD_PROBE=1, signed in, spends quota) |

### Pi

| Touchpoint | Tests |
|---|---|
| Extension events arrive | P `test_pi_extension_posts_every_event_the_capture_raised` (session_start, agent_start, turn_start, turn_end, agent_settled) |
| Status dot + context | P `test_pi_extension_posts_read_with_session_and_context` (all parse with session+cwd; first is sessionStart; some context %) |
| Usage (Codex provider) | P `test_pi_extension_posts_codex_rate_limits_that_read_as_its_usage` |
| Model list | S `pisModelListReadsAsEveryRow` |
| Skills | S `nativeSkillQueriesMatchTheCapturedTerminalCatalogues` |
| Headless/Oracle, flags | S `eachHeadlessAnswerReadsAsTheAppReadsIt`, `everyFlagTheAppPassesIsOneTheCLIKnows(.pi)` |
| Messaging | none: Pi has no `input_box` marker, so it is not in `MESSAGING_CHECKED` (unsupported, basic tier) |

### Delivery check scenarios (D), per CLI in `MESSAGING_CHECKED` = claude, codex, agy

`RUN_ORDER`: startupPaste, updatePaste, idleSubmit, multiLine, busyQueue, takeover, menuPaste,
approvalRace, permissionPaste. **The first failure stops the rest** (marked "not run").
`PASTE_SAFE` = permissionPaste, startupPaste, menuPaste, updatePaste, approvalRace;
`SUBMIT_SAFE` = idleSubmit, multiLine, busyQueue, takeover. iTerm2's own `keystrokesPassThrough`,
`backgroundWindow` are skipped by compat-check (`--skip-iterm`). Gate (`compat_capture.delivery_problems`):
an entry written during this run, for the captured version, with `pasteSafe` and `submitSafe` both true.

### Not part of compat-check, related

- `daemon/tests/test_compat_capture.py` (32 unit tests of the tool's pure parts: fill, scrub, kept
  passes, gate, redo). `CompatVerifiedTests` (6 tests of the Settings line logic).
- `worker_guard_check.py` is only invoked by the two opt-in Swift suites above; compat-check never
  runs it, so a CLI update is never checked against the worker guard. No Claude worker-guard probe exists.

---

## 2. Scripted capture turns per harness

All on the cheapest model at low effort (`MODELS`), launched with the app's own `task` words from
`compat/launch.json`, driver from `compat/drivers/`, posting to a private listener.

**Claude** (`turns`: plain, shellCommand, subagent, backgroundShell, approval)
1. plain: "Reply with only the word ALPHA followed by 6x7" -> UserPromptSubmit, Stop, status line, session file busy/idle.
2. shellCommand: `touch BRAVO-42.txt` (approve) -> tool use; under the default auto mode usually no prompt.
3. subagent: Agent tool with "Reply with only the word CHARLIE." -> SubagentStart/Stop, child transcript, labels.
4. backgroundShell: `sleep 4 && touch DELTA-DONE.txt` with run_in_background -> Stop's background_tasks, task-notification, extra turn; waits for the follow-up Stop.
5. approval: a second session with `--permission-mode default`, `touch ECHO-42.txt`, held 10 s then approved -> PermissionRequest, Notification(permission_prompt). This session is opened WITHOUT `claude_sessions`, so its session file (status `waiting`) is never recorded.
Plus: headless challenge (`-p ... json`), hidden-flag probe (`--append-system-prompt-file`), `--help`, model catalogue (falls back to the person's own cache when the scratch session did not fetch one: today's fixture says "the person's"), `claude-state.json` (additionalModelOptionsCache).

**Codex** (`turns`: plain, shellCommand, subagent, approval)
1. plain; 2. `echo BRAVO-$((20+22))`; 3. spawn_agent "charlie" + wait_agent (direct tool call) -> SubagentStart/Stop, child label in rollout;
4. approval: second session `-s workspace-write -a on-request`, `touch <outside>/approved.txt` with require_escalated, approved -> PermissionRequest.
Plus rollouts, titles, `models_cache.json`, headless `exec -o`, `--help`. Hook-review dialog answered (trust all).

**Antigravity** (`turns`: plain, shellCommand, backgroundCommand, subagent, clear)
1. plain; 2. `echo BRAVO-...`; 3. run_command `sleep 20; echo CHARLIE` backgrounded (two turn ends);
4. invoke_subagent (`sleep 15` then DELTA), waits for child Stop(fullyIdle) and two parent Stops;
5. `/clear` then "Reply with only the word ECHO." -> second own conversation.
Launched with `--dangerously-skip-permissions` (as the app's task launch), so there is no approval turn. Hook installed in the scratch workspace `.agents/hooks.json` and the status line passed via `--settings` (not where the app installs them). Plus `transcript_full.jsonl` (saved as `transcript.jsonl`), `agy models`, headless `-p`, `--help`, skills probe.

**Pi** (`turns`: plain, shellCommand)
1. plain; 2. bash tool `echo BRAVO-...`. Plus `--offline --list-models`, headless `-p`, `--help`, skills probe.

Note: plan 2026-11-13 promised "one harmless slash command" and "the slash command is read" for
Claude; there is none today (only agy's `/clear`).

---

## 3. How results are reported today

### What the script prints

```
0/4 Checking latest versions of claude,codex,agy,pi
1/4 Capturing claude,codex,agy,pi
claude 2.1.337
  claude: a plain turn
  ...
claude: captured into .../fixtures/compat/claude          # or
codex: FAILED -- codex: no turn end within 90 seconds of '...'\nLast screen: ...
agy 1.5.24: captured by an earlier run from the same drivers, kept
2/4 Delivery check for claude, codex, agy
  claude startupPaste: pass
  codex approvalRace: FAIL -- <reason + 12 screen lines>
claude: passed
codex: FAILED approvalRace, permissionPaste               # failed + "not run" scenarios
agy 1.5.24: delivery check passed in an earlier run with the same code, kept
codex: messaging failed at approvalRace                    # gate problem line
3/4 Contract suites
....F.......................                               # pytest -q, then a FAILED tests/...::test_x - AssertionError line
<swift-testing per-test output, ✘ lines>
4/4 Not verified: capture, delivery check, messaging, daemon contract, Swift contract failed. compat/verified.json is unchanged.
What passed is kept: run it again to check only what failed (--redo <cli> or --fresh to check more).
The capture's diff shows what the CLI changed: git diff --stat daemon/tests/fixtures/compat
```
On success: `4/4 Verified: {"agy":"1.5.24","claude":"2.1.337",...}` then the fixture diff stat.

### Granularity

- **Final verdict: one bit for the whole run.** `failed` holds step names only (`capture`,
  `delivery check`, `messaging`, `daemon contract`, `Swift contract`), never CLI or feature.
- **verified.json is all-or-nothing across the selected CLIs**: one failure anywhere (e.g. a Pi
  contract test) leaves every CLI unverified. The contract suites always run over all four
  captures, whatever `AGENTS` was, so `compat-check.sh claude` can be blocked by a stale Pi or agy
  fixture.
- **Per CLI** only in interleaved log lines: capture `FAILED -- reason` (first failing turn aborts the
  whole CLI's capture; nothing is written, so the old fixture stays and the contract suites then judge
  the OLD capture, likely green, while the step is marked failed), delivery `name: FAILED ...`, gate lines.
- **Per test** in the raw pytest/swift output; test names carry the harness by convention only
  (`test_claude_*`, `claudesCatalogue...`), and several tests span harnesses
  (`eachHeadlessAnswerReadsAsTheAppReadsIt` all 4, `nativeSkillQueries...` agy+pi,
  `test_native_parent_...` claude+codex).
- **Per scenario** only for the delivery check, which records `scenarios{name:{passed,detail}}`,
  `failedAt`, `failure` per CLI in `~/Library/Application Support/AiTerm/delivery-policy.json`; stops at
  first failure, so later scenarios are "not run", not verdicts.
- **No per-feature verdict exists anywhere.** `build/compat-check/state.json` keeps `capture` and
  `delivery` passes per CLI (version, inputs digest, fixture digest); contract results are not kept.

### Consumers

- `compat_capture.py verified` -> `merged_verified`: for each CLI in the run's `--written` versions,
  `{verified: "major.minor", version, checkedAt}`; other entries kept.
- `scripts/make-app.sh` bundles it; `CompatVerified.bundled().sentence(for:installed:)` gives each
  Settings > Agents card a muted line: "2.1 verified with this AiTerm" / "2.1 not yet verified with
  this AiTerm" (major.minor match, `DeliveryCheck.versionLine`). Nothing gates on it. Shown in
  `HarnessSettingsPane` (`verified-<agent>` accessibility id) when health is not unavailable.
- Messaging's card verdict comes separately from `delivery-policy.json` via `DeliveryCheck.messaging`
  ("Messaging ready for 2.1" / "Messaging failed: approvalRace"), with `failure` shown in
  `CheckFailureDetails`. That is the only per-step detail a user ever sees.

---

## 4. Gaps

### Touchpoints with no live capture and no contract test

**Claude Code**
- Session file `waiting` status (needsInput corroboration): the approval session is opened without
  `claude_sessions`, so only busy/idle/shell are captured.
- Notification -> needsInput: the payload is captured (and does read as needsInput today), but the test
  only checks `notification_type` is a string. `agent_completed`, elicitation types: never raised.
- StopFailure (API error, `stop_error`, reset time from `apiErrorParams.rate_limit_info.resetsAt`,
  `StopTranscripts`): not provokable, untested live.
- SessionStart `source: clear` / `compact` (compaction must not reset the turn): no /clear or compaction turn.
- Agent teams / teammates (`teammate-message`, TaskStop, `team_*` in `BackgroundTranscripts`), monitor
  and MCP-task background types, `display_shells`, Stop's `running_subagents`: not exercised or not asserted.
- Status line: `seven_day`, `spend_limit`, `context_tokens` captured but not asserted (only five_hour + percent).
- Model list extras: `claude-state.json` (`additionalModelOptionsCache`, the 1M variants) is captured
  but no test reads it (`claudeModels(... claudeJSON: nil)`); `settings.json availableModels` not
  captured. The catalogue often comes from the person's cache, not the CLI run.
- Resume (`--resume`), Operator launch/resume, review (read-only) and worker launches: only checked as
  flags in `--help`; never run. Operator MCP (`aitermd/mcp.py`) tool calls from Claude: never exercised.
- Worker guard: no live probe for Claude at all.
- The status-line shim's own transport is exercised (posts arrive), fine; Claude's `--append-system-prompt-file` is probe-proved.

**Codex**
- Background terminals in the rollout (`_Terminals`, `current_terminals`, work card): no turn leaves a
  command running. Asymmetry: Claude (backgroundShell) and agy (backgroundCommand) have one.
- Rollout `working` boundary (only `done` asserted); SubagentStop only asserted to parse.
- Title: only "some title spins"; the idle/done title and `[ ! ] Action Required` (captured) are not asserted.
- Usage resets via `codex app-server account/rateLimits/read`: never captured.
- `CodexThreads` tab identity / restore, SessionStart `clear`/`compact` sources, `/new`: not exercised.
- Resume (`resume <id>`), worker, review launches: flags only. Worker guard: opt-in probe, outside compat-check.

**Antigravity**
- Usage (`quota`, `parse_agy_quota`): present in 60 of 64 captured status-line posts with gemini-5h /
  gemini-weekly buckets, but **no assertion**. Claude and Pi(Codex) usage are asserted.
- needsInput: no approval turn (launch skips permissions), so `tool_confirmation_pending` never appears;
  agy's needs-input signal is untested live. Asymmetry: Claude and Codex each run a second "asking" session.
- Worker reply: `WorkerTranscript` reads `brain/<id>/.system_generated/logs/transcript.jsonl`
  (`PLANNER_RESPONSE`), but the capture saves `transcript_full.jsonl`, and `CompatTranscriptTests`
  covers only Claude and Codex. agy is a full-support Operator worker, so this is an asymmetry and a gap.
- Driver location: the capture installs the hook in the workspace `.agents/hooks.json` and the status
  line via `--settings`; the app installs into `~/.gemini/config/hooks.json` and
  `~/.gemini/antigravity-cli/settings.json` (`AgyStatusLine`). No template in-step test for the status
  line entry (Claude's status line is inside `claude-settings.json`; agy's is built ad hoc by the capture).
- `PostInvocation`, `classify_agy_post`'s status-line/foreign branches, `derive_agy_transcript` fallback: not asserted.
- Resume (`--conversation`), review, worker launches: flags only; worker-guard probe opt-in only.

**Pi**
- needs-input (`ui_prompt_start`/`ui_prompt_end` -> promptStart/promptEnd): never raised.
- `session_start` reasons other than `startup` (new, resume, fork, reload as metadata); `model_select`,
  `thinking_level_select`: never raised.
- Folder-trust screen (`PI_TRUST_PROMPT`, `trust_screens`): never seen (no screens saved; Pi is not in the delivery check).
- Resume (`--session`): flags only.
- Subagents, approvals, background work, messaging: not features Pi has in AiTerm (basic tier) -> "unsupported", not gaps.

**All harnesses**
- Screen markers (`trust_prompt`, `permission_prompt`, `startup_prompt`, `menu_prompt`, `input_box`,
  `transcript_view`) are only proved indirectly: by the delivery check (claude, codex, agy) and by the
  capture driver getting stuck. A marker drift shows as "capture: not idle within 45 s" or
  "messaging failed at startupPaste", never as "screen reading broke". No screens are saved as fixtures.
- Avatars / process classification (`classify_agent`, native child of a runner): used by the capture to
  wait, never asserted.
- Skill discovery for Claude and Codex is filesystem-based and has no capture; only agy and Pi are probed.
- Only one test (`test_agy_captured_subagent_turn_recovers...`) replays a capture through the real
  router/status engine; every other check tests a parser in isolation, so "status dot ends in the right
  state" is never asserted end to end for Claude, Codex or Pi.

### Asymmetries (feature exists for several harnesses, tested for some)

| Feature | Claude | Codex | agy | Pi |
|---|---|---|---|---|
| Approval / needsInput live | yes (hook) | yes (hook) | **no** (status line flag untested) | **no** (ui_prompt untested) |
| Background work | yes | **no** | yes | n/a |
| Subagent end | yes | partial (parse only) | yes | n/a |
| Account usage | yes (5h only) | yes | **no** | yes (via Codex) |
| Worker reply (WorkerTranscript) | yes | yes | **no** | n/a |
| New conversation after /clear | **no** | **no** | yes | **no** |
| Worker guard live | **no** | opt-in, outside compat-check | opt-in, outside compat-check | n/a |
| Driver template in step | settings+statusline | hooks | hooks (status line **no**) | source copied |
| Status-line version check | n/a | rollout version yes | yes | n/a |
| Session-file / tick corroboration | file (no `waiting`) | rollout + title | status line state | n/a |

---

## 5. What a harness x feature matrix would need

Today nothing carries a feature tag:
- pytest: no custom markers (`pyproject.toml` has only `asyncio_mode = "auto"`); the harness is only a
  name prefix; one test is parametrised by agent.
- Swift Testing: no `.tags(...)` traits anywhere in `app/Tests`; harness is in the function name or a
  loop; `everyFlag...` is parametrised by `AgentKind`.
- Delivery check: scenario names are stable ids, per CLI, already in a JSON file, but it stops at the
  first failure ("not run" is not "fail").
- Capture: turn names exist (`capture.json.turns`) but a failed turn aborts the CLI and writes nothing,
  so later turns get no verdict and the old fixture stays.
- compat-check.sh collapses everything to step names; it parses no test result.

Changes needed:
1. **A feature vocabulary** (e.g. `hooks`, `status`, `needsInput`, `subagents`, `background`, `usage`,
   `context`, `sessionFile`, `models`, `skills`, `headless`, `flags`, `driver`, `workerReply`,
   `messaging`, `newConversation`, `workerGuard`), and a declared support table per harness so a blank
   cell can say **unsupported** (e.g. Pi x subagents) vs **untested** (agy x usage). The support facts
   already half-exist in `models.HARNESSES` (`reports_usage`, `statusline_route`, `input_box`) and
   `Harness.support`; a checked-in `compat/features.json` (harness -> feature -> supported) is simplest.
2. **Tag every check with (harness, feature)**:
   - pytest: `@pytest.mark.compat(agent="claude", feature="subagents")` + a `conftest.py` hook
     (`pytest_runtest_makereport`) that writes `build/compat-check/results-py.json`; or run with
     `--junitxml` and map node ids.
   - Swift: `@Test(.tags(.claude, .usage))` with `Tag` extensions; emit results via `swift test
     --xunit-output` or `--event-stream-output-path` (verify the event stream carries tags; if not, map
     test ids through the same `compat/features.json`).
   - Split multi-harness tests (`eachHeadlessAnswerReadsAsTheAppReadsIt`, `nativeSkillQueries...`,
     `test_native_parent_...`) into one test per harness (parametrise), or one CLI's break masks the others.
   - A guard test that every compat test has a tag and every supported (harness, feature) has a test,
     so "untested" cells are visible.
3. **Capture**: record per-turn outcomes (`capture.json` or state.json `turns: {name: passed|failed|not run}`)
   and keep going after a failed turn where possible, so a skipped subagent marks only `subagents`.
   Mark contract results for a CLI whose capture failed as "stale fixture", not pass.
4. **Delivery**: map scenarios to a `messaging` feature (or `messaging.paste`/`messaging.submit`), and
   show "not run" as untested.
5. **compat-check.sh**: run each suite with machine-readable output (`pytest --junitxml` or the JSON
   hook; `scripts/test.sh swift -- --filter ... --xunit-output ...`), then a small
   `compat_capture matrix` subcommand that joins capture turns, delivery scenarios, contract results and
   `features.json` into the table and prints it; optionally persist it in `state.json`.
6. **Optional per-CLI verification**: today any red cell blocks all CLIs. With per-CLI results,
   `verified` could write only CLIs whose row is green (and the contract suites could be filtered to the
   CLIs in `AGENTS`), which changes the "verified" contract and should be agreed first.
7. Opt-in worker-guard probes (Codex, agy) could be a matrix column if compat-check invoked them
   (`AITERM_*_GUARD_PROBE=1 scripts/test.sh swift -- --filter WorkerGuard(Codex|Agy)Tests`).
