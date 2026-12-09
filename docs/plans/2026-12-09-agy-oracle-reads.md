# Antigravity Oracle: let it read, and never take a cut-off run as an answer

## Goal

The Oracle on Antigravity must return an answer or a critique, not "unanswered", when a check makes
it read a repository's git files; and a run agy cut short must never count as an answer.

## Evidence

The Oracle on Antigravity (agy 1.5.27) returned "The Oracle gave no critique (exit 0)" for the
answer_worker checks at 2026-12-08 22:23Z and 22:59Z. (The ask_oracle call at 22:34Z was answered:
the activity log has "Overall **agree** …" at 22:35:55Z.)

**Cause (proven): #3, the settings make agy stop without a final reply. The parser is not at fault.**

- agy's own log for both failed runs: `Print mode: soft-denying tool confirmation "ReadFile" at step 8`,
  then `CancelCascadeInvocation`. In each run the model read a worktree's `.git` file and then the
  main repo's `.git/HEAD`. agy asks for confirmation before that read, print mode can't ask anyone,
  so it denies the read and cancels the whole run. Our deny rules are not involved: the transcript
  says "*user* denied permission for read_file".
- I reproduced it with the exact invocation. The prompt asked agy to read `<repo>/.git/HEAD`, and it
  exited 0 with this stdout:
  `{"conversation_id":"…","status":"SUCCESS","response":"", …,"denied_actions":[{"action":"read_file","display_name":"ReadFile"}]}`
  stderr: `no output produced — a tool required the "read_file" permission that headless mode cannot
  prompt for, so it was auto-denied. Add an allow-rule under permissions.allow …`
- The stdout format is what `headlessAnswer` already expects: one JSON object, `status`, `response`.
  The empty `response` becomes nil through `.said`, which is correct.
- Same run with `"allow":["read_file(*)"]` added: `"response":"agreed\n"`. With the allow in place, a
  command is still denied, because the deny rule beats the allow (the model replied "denied").
- A second fault in the same settings line: every run logs
  `ignoring invalid deny entry "url(*)": unknown action "url"`. The agy binary lists the action as
  `execute_url`, and `execute_url(*)` loads without a warning.
- Real error shape (an unknown model): exit 1,
  `{"conversation_id":"","status":"ERROR","response":"","error":"invalid model selection …","finished_reason":"error",…}`.

Claude's Oracle may Read any path (`--allowedTools Read`) and Codex's read-only sandbox reads
anywhere, so `read_file(*)` gives agy the same reach.

## Approach

1. **Invocation**: add `"allow": ["read_file(*)"]` to the Oracle's per-run `--settings`, and rename
   the dead `url(*)` deny rule to `execute_url(*)`. The deny rules still beat the allow. No
   `--dangerously-skip-permissions`: anything else that asks for confirmation stays denied.
2. **headlessAnswer, stricter**: also return nil when `denied_actions` is non-empty. agy cancels a
   run as soon as it denies an action, so any `response` text from that run is cut off, and a
   cut-off "YES, let me check one more file" must never count as agreement. Keep the existing
   checks: status nil or `SUCCESS`, otherwise nil; empty or whitespace-only text is nil through
   `.said`. Only the fields seen in real output are used; no new shapes are invented.
3. **Compat contract**: re-record `compat/launch.json` with `AITERM_RECORD_COMPAT=1`, as
   `docs/testing.md` asks for a deliberate launch change. That leaves the agy compat capture stale.
   I won't run `scripts/compat-check.sh` (it updates CLIs, opens iTerm2 and spends quota) unless you
   ask.

Branch: `fix/agy-oracle-reads`, cut from `main` (this worktree is on `feat/operator`, whose extra
commit is the step-7 plan, which belongs to another branch). Switching this worktree to the new
branch leaves `feat/operator` itself untouched. Commits: the plan, then `fix: …`. No push, no
merge request.

## Files

- modify `app/Sources/AiTermCore/Harnesses/AgyHarness.swift`: the read allow and `execute_url` in
  `readOnlyHeadless`'s settings, and the `denied_actions` check in `headlessAnswer`. Update the
  `agyReadOnlyDenials` doc comment, which says the rules stop fetching a URL.
- modify `compat/launch.json`: re-recorded, not hand-edited.
- modify `app/Tests/AiTermCoreTests/AgentCommandTests.swift`: `agyOracleRunsReadOnlyThroughItsDenyRules`
  expects the new settings JSON.
- create `app/Tests/AiTermCoreTests/Operators/Fixtures/agy-headless/{answered,denied,error}.json`:
  the real stdouts captured today. The conversation ids become a fixed placeholder UUID; the long
  model list in the error text becomes `…`. They contain no paths or personal data.
- modify `app/Tests/AiTermCoreTests/AgyDriverTests.swift`: `headlessAnswer` over the three fixtures.
  answered → "agreed"; denied (SUCCESS, empty response, denied_actions) → nil; error → nil. Also
  denied_actions with non-empty text → nil, and whitespace-only `response` → nil through
  `OracleLaunch.critique`.
- modify `app/Tests/AiTermTests/Operators/OracleRunnerTests.swift`: an agy run whose stdout is the
  denied fixture returns `.unanswered("The Oracle gave no critique (exit 0).")`; the answered fixture
  returns `.critique("agreed")`. The argv is checked so `--settings` carries the read allow.
- create `app/Tests/AiTermTests/Operators/OracleLiveTests.swift`: opt-in with
  `AITERM_LIVE_ORACLE=1`, outside the gate. `OracleRunner.ask` on agy (`gemini-4-neon`, `high`) in a
  scratch folder, with `run` wrapping `HeadlessRun.live.run` so the test keeps the raw stdout. The
  scratch folder is in the checkout's ignored `build/` (found through `#filePath`), not the temporary
  folder: agy reads `.git` files under the temporary folder without asking, so a repo there passed
  on the unfixed code, while the same read under the home folder was denied. The
  project is a disposable git repo whose main checkout is on a branch named by a random token, plus
  a worktree on another branch. The prompt is a `workerAnswer` check whose proposal names the main
  checkout's branch wrongly, and the token appears nowhere in the prompt, so only reading the
  worktree's `.git` file and the main repo's `.git/HEAD` can find it. It expects `.critique`
  containing the token, and stdout without `denied_actions`. On the base, the same test shows
  `.unanswered` and `denied_actions: read_file` in stdout.
- modify `docs/workflow/verify.md`: add `AITERM_LIVE_ORACLE=1` to the "Live boundaries" line.
- modify `scripts/test-routes.tsv`: `AgyDriverTests` on the `# reads only its own target:` line; a row
  sending `app/Tests/AiTermCoreTests/Operators/Fixtures/agy-headless/*` to
  `suite:AiTermTests.OracleRunnerTests` too, since that suite reads the fixtures across targets;
  `OracleLiveTests` on the `# opt-in, reads outside its target:` line, since it finds `build/` by `#filePath`.
  `scripts/test-test-select.sh` checks the routing.

## Proof

- Red first: the new fixture tests and the updated argv test fail on the current code; the
  denied-with-text case passes wrongly today.
- `scripts/test.sh swift -- --filter 'AgyDriverTests|OracleRunnerTests|AgentCommandTests|CompatContractTests'`
  while iterating, then the gate `scripts/test.sh` and the commit; then `scripts/test.sh all` (plain)
  on the committed, clean tree, and `test-history.py require-full`, which refuses a run started dirty.
- End to end (step 6): `AITERM_LIVE_ORACLE=1 scripts/test.sh swift -- --filter OracleLiveTests`.
  First on the code before the settings change, where it should return `.unanswered` with
  `denied_actions` in stdout (the bug), then after the change, where it should return a `.critique`
  that names the random branch token, which proves the git read happened. I'll report both outputs. Agents never run
  the app (`verify.md`), so this goes through the real `OracleRunner.live` and real agy, not the app.

## To-dos

- [x] 1. Branch `fix/agy-oracle-reads` from `main`; commit this plan as
      `docs/plans/2026-12-09-agy-oracle-reads.md`.
- [x] 2. Live test first; run it on the base to show `.unanswered`.
- [x] 3. Fixtures and the `headlessAnswer` tests (red); the `denied_actions` check (green).
- [x] 4. Settings: read allow and `execute_url`; argv test; re-record `compat/launch.json`; doc comment.
- [x] 5. OracleRunner tests over the fixtures.
- [x] 6. Live test green; `verify.md` line; test routes; gate `scripts/test.sh`; commit `fix: …`;
      then `scripts/test.sh all` on the clean tree and `scripts/test-history.py require-full`.
- [ ] 7. Report: test outputs, the live before/after, and that the agy compat capture is stale until
      `scripts/compat-check.sh` runs (your call).
