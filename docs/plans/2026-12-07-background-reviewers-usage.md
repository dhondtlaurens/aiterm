# Background reviewers report their account usage

## Goal
The psg review script runs its reviewers headless (`claude -p`, `codex exec`, `agy -p`) in background helper tabs. Those
spend the same accounts as your tabs, but only Codex's usage reaches AiTerm's footer, because Claude and Antigravity
report usage only through a status line, which headless runs never draw. The footer's Claude and Antigravity rows then
lag behind what a review just spent. Every background reviewer should report its usage, so the footer shows the
latest reading.

## Context (found while grilling)
- **Codex is covered already.** `codex exec` writes `rate_limits` into its rollout's `token_count` records (checked on
  7 Dec), and the daemon reads the newest rollout on every tick, whichever session wrote it
  (`CodexFiles.rate_limits`, `daemon/aitermd/agents/codex.py`).
- **Claude** writes no rate limits to its `-p` transcript. Its `--output-format stream-json` stdout does carry them:
  a `{"type":"rate_limit_event","rate_limit_info":{…,"unifiedWindows":{"five_hour":{"utilization":0.19,"resetsAt":…},
  "seven_day":{…}}}}` (claude 2.1.337; utilization 0.19 matched the 19–20 % the status line gave). Only the psg script
  reads that pipe.
- **Antigravity's** `-p` stream-json has token counts but no quota (agy 1.5.25). `agy usage --json` answers in ~3 s with
  `command.data.groups[].buckets[]` (`id`, `remaining_fraction`, `reset_time`): the same buckets as the status line's
  `quota`, by id (`gemini-5h`, `gemini-weekly`).
- Decided: **psg forwards both**: Claude's `rate_limit_event`s as they stream, and `agy usage --json` once an agy review
  ends. AiTerm only accepts and parses vendor-native readings. The plan covers **both repositories**: AiTerm first, then
  the psg script in the marketplace repository once AiTerm's side has merged.

## Approach
A new helper method, **`helper.reportUsage {vendor, reading}`**, on the socket psg already talks to (`helper.openTab`).
`reading` is the CLI's own JSON, unchanged: a whole Claude `rate_limit_event`, or the whole `agy usage --json` document.
AiTerm parses it with the parsers it already has, so psg knows nothing of AiTerm's model.

- **Authorisation**: the existing helper rule (`HelperTabs._owner`: the caller descends from a tab of a task named in
  `tasks.setWorktrees`, same user), except that the caller's own tab **may be a helper tab**, because the reviewer runs
  in one. The ancestor walk also matches a tab's `iterm_job_pid`: for a piped review, `resolve_agents` moves `job_pid`
  to the reviewer CLI, a child of the reporting `node`, so the runner iTerm2 named is the ancestor that places it. Usage is account-wide, so the task only gates who may write. No tick is run for the call: the registry's last
  view is enough. A report the registry cannot place yet is `unauthorized`, and the next one lands.
- **Parsing**: vendors `claude` and `agy` only; anything else is `bad_params`, and so is a `reading` that is not an
  object. `claude`: `rate_limit_info.unifiedWindows.{five_hour,seven_day}`, `utilization × 100` through
  `clamped_percent`, `resetsAt` epoch seconds. `agy`: flatten `command.data.groups[].buckets[]` by `id` and hand that to
  `parse_agy_quota`, so the Gemini-only rule and the moving reset of an unused bucket stay in one place. A reading that
  names no window is accepted and changes nothing. The reply is `{}`.
- **Merging**: the reading is stamped with the daemon's clock and stored through `UsageStore.set`, so ordering, the
  heartbeat and `usage.changed` work as for a status line. A report fills only the windows it names. The others,
  Claude's `spend` in particular, which no `rate_limit_event` carries, are kept from the vendor's last reading. The
  daemon starts empty after a restart, and the app replaces a vendor's whole reading (`LiveSessions.receiveUsage`).
  So when a reviewer's report is the first Claude reading after a restart, the spend row stays hidden until a Claude
  tab's status line ticks. This is accepted: only accounts with a spend limit see it, and only briefly. Merging window
  by window in the app would keep a spend limit you removed on screen.
- **App**: no change. `usage.changed` already reaches `LiveSessions.receiveUsage`, which merges and caches.
- **Wire**: an additive method. Protocol version unchanged, `externalMethods` grows by one, and it gets a reply fixture.
  This is an intended contract addition, not an incidental regeneration.

**psg** (`skills/adversarial-review/scripts/adversarial-review.mjs`), only when `ITERM_SESSION_ID` is set and AiTerm's
socket exists, as `runInTab` already checks:
- Claude: in `review()`'s stdout loop, each `rate_limit_event` whose `rate_limit_info` differs from the last one
  forwarded goes to `helper.reportUsage` with `vendor: 'claude'`, fire-and-forget.
- agy: once the agy child closes, whether or not the review succeeded, run `agy usage --json` (15 s limit) and forward
  the parsed document. It never changes the review's result or exit code.
- Every failure is ignored silently: an older AiTerm without the method, `unauthorized`, no socket, a timeout.

## Files
AiTerm
- modify `daemon/aitermd/rpc_auth.py`: `helper.reportUsage` in `HELPERS`.
- modify `daemon/aitermd/helper_tabs.py`: `_owner` takes a flag that admits a helper tab as the caller's own, and
  places a caller by `iterm_job_pid` as well as `job_pid`. Update the
  module docstring, which calls opening tabs "the one thing such a process may do".
- modify `daemon/aitermd/agents/claude.py`: `parse_claude_rate_limit_event(event, updated_at) -> Usage | None`.
- modify `daemon/aitermd/agents/agy.py`: `parse_agy_usage_command(doc, updated_at) -> Usage | None`, which builds the
  bucket map and reuses `parse_agy_quota`.
- modify `daemon/aitermd/agents/__init__.py`: `REPORTED_USAGE_PARSERS = {"claude": …, "agy": …}` beside
  `USAGE_PARSERS`.
- modify `daemon/aitermd/usage.py`: `UsageStore.fill(vendor, usage)`, `set` for a reading that names only some
  windows, keeping the others from the last reading.
- modify `daemon/aitermd/hook_router.py`: `report_usage(vendor, reading)` parses the reading, `usage.fill`s it and
  publishes `usage_changed()`, the same path a hook-borne reading takes.
- modify `daemon/aitermd/service.py`: register `helper.reportUsage`: caller check through `helpers`, then the router.
- modify `daemon/tests/wire/manifest.json` and add `reply.helper.reportUsage.json`; `test_wire_contract.py` gains the
  call, made last so no other fixture's reply id moves. `WireContractTests.swift` needs no edit: it reads the manifest.
- modify `docs/daemon-protocol.md`: the helper intro and table (the new row, the helper-tab exception) and the
  `usage.changed` row ("…or a task's process reported a reviewer's reading").
- modify `docs/architecture.md`: the Claude and Antigravity usage rows name the reviewer source; the Codex row notes
  that `codex exec` reviewers are covered by the rollouts.

psg (marketplace repository, after AiTerm merges)
- modify `skills/adversarial-review/scripts/adversarial-review.mjs` as above, plus its tests if the repository has
  them, and the plugin's version and changelog as that repository does them.

No Swift, saved-workspace, Signal or update-script change.

## Proof
- `daemon/tests/test_usage.py` (or the agents' own test files): the Claude parser on the probed event shape, with made-up
  ids (fraction to percent, `resetsAt`, a missing window, no `unifiedWindows`, NaN and strings ignored); the agy
  parser on the probed `agy usage --json` shape (Gemini buckets only, the `3p-*` group ignored, an epoch reset is no
  window, an unused bucket has no reset).
- `daemon/tests/test_helper_tabs.py`:
  - a process in a helper tab and one in a main task tab may report, including the piped-review arrangement: the caller
    is the runner (`iterm_job_pid`) whose reviewer child `resolve_agents` made the tab's `job_pid`;
  - a process outside any task, in a project terminal, or before `tasks.setWorktrees` is `unauthorized`;
  - an unknown vendor, a non-object reading or an extra parameter is `bad_params`;
  - a report publishes `usage.changed` with the reading;
  - a Claude report keeps the last `spend`, and an older or identical report publishes nothing (`UsageStore` rules);
  - update `test_the_allowlist_is_exactly_the_two_helper_methods` to name three.
- Wire contract: the new fixture and manifest entry; `WireContractTests` green.
- Gate: `scripts/test.sh` in the background, then `require-full` or `scripts/test.sh all` before the merge.
- Live (AiTerm side, before psg changes): in a task tab, a one-line `node` call to `helper.reportUsage` with a captured
  `rate_limit_event`, and one with `agy usage --json` output. Each footer row updates, and
  `python -m aitermd ctl usage.get` shows the readings.
- Live (end to end, after psg): in an AiTerm task, `/psg:adversarial-review` with the Claude and Antigravity reviewers.
  During the Claude review its row's `updatedAt` advances without any interactive Claude tab ticking, and the
  Antigravity row updates as the agy review ends.

## To-dos
- [x] Parsers: `parse_claude_rate_limit_event` and `parse_agy_usage_command`, with their tests.
- [x] `helper.reportUsage`: allowlist, the helper-tab exception in `_owner`, router merge and publish, service
      registration; `test_helper_tabs` cases; wire manifest and fixture.
- [x] Docs: `daemon-protocol.md`, `architecture.md`, the `helper_tabs.py` docstring.
- [ ] Gate green; live check with a manual `node` report; merge AiTerm.
- [ ] psg: forward Claude's `rate_limit_event`s and agy's `agy usage --json` from the review script, silently ignoring
      any failure; prove it end to end with a real review in an AiTerm task.
