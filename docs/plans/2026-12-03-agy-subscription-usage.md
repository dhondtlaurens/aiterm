# Antigravity usage in the sidebar footer

## Goal
The Antigravity CLI account moved from pay-as-you-go to a subscription (Google AI Ultra). Check whether AiTerm needs
changes for that, and show agy's account usage in the footer's Usage group the way Claude's and Codex's is shown.

## Findings (probed 3 Dec 2026, agy 1.5.23)
- **The subscription itself needs no change to AiTerm.** AiTerm sets no API key and reads no billing setting. agy
  signs in as `authMethod=consumer` with no quota project. The `gcp` project/location still in
  `~/.gemini/antigravity-cli/settings.json` belongs to agy, and AiTerm never reads it. The model list still parses.
  It now includes Claude Opus/Sonnet 5.5 rows, which fold into models with efforts the same way.
  Trying `claude-sonnet-5-5-low` through agy returned `NOT_FOUND (404)`. That comes from agy and Google's account
  side, not from AiTerm.
- **agy now reports quota.** The status-line payload (the shim AiTerm already installs) carries
  `quota: {gemini-weekly, gemini-5h, 3p-weekly, 3p-5h: {remaining_fraction, reset_time, reset_in_seconds}}` and
  `plan_tier`. `agy usage --json` (added in 1.5.22) returns the same buckets on demand.
  `remaining_fraction` dropped from 1 to 0.99988 after one low-model prompt. A window with no use yet gives
  `reset_time` = now + window, which moves on every read. A group that was never used gives `1970-01-01T00:00:00Z`.
  The binary's struct tag is `remaining_fraction,omitempty`, so a bucket that is fully used up probably leaves the
  field out. This is not verified.
- The payload also carries `email`. The parser ignores it, so the daemon never keeps it.

## Approach (decided while grilling)
- **Gemini group only**: one Antigravity row with `wk` from `gemini-weekly` and `5h` from `gemini-5h`.
  The `3p-*` buckets are not drawn.
- **Status line only**: the same path as Claude. The daemon's agy status-line parser fills `StatusLine.usage`, which
  `HookRouter` already stores and publishes. No subprocess, no `agy usage` polling. Until an agy tab ticks, the row
  says "No usage data yet".
- **Parsing** (in `agy.py`, reusing `text.iso_seconds` and `usage.finite_number`): used % =
  `round((1 − remaining_fraction) × 100)`, clamped to 0–100. `resets_at` comes from `reset_time`. An epoch-0 or
  unparsable `reset_time` means there is no window. A bucket that is still unused (`remaining_fraction` ≥ 1) reads
  as 0% with **no** `resets_at`: its `reset_time` moves forward on every tick, so keeping it would show a false reset
  time and make every tick look new to `UsageStore.set`, which would defeat its 60 s heartbeat. A bucket with a valid
  `reset_time` and no `remaining_fraction` reads as 100% used (omitempty). No Gemini bucket at all means no usage.
  `spend` stays nil.
- **The footer shows a vendor row only when its CLI is installed**, using the same answer Settings uses
  (`AgentIntegrations.availableAgents`). This applies to Claude and Codex too, as the user asked.
  `availableAgents` already starts as every agent and stays that way when the login shell fails, so the footer
  takes the set as it is; an empty set really means no CLI. A vendor that is not installed is still shown when its
  row has a *live* reading (an unexpired window) or resets, so a detection miss never hides real data. An old
  Codex rollout whose windows have all expired does not count. Rows are drawn in the order Claude, Codex,
  Antigravity. When no row is left (no CLIs installed, or PI only), the Usage heading and the rule above it are
  dropped too, so the footer never draws an empty group.
- **"Usage disconnected" for agy**, as for Claude: `AgentIntegrations` keeps whether AiTerm's agy status-line shim is
  installed, from the agy driver's probe (`AgyStatusLine.isInstalled`, read at launch and after a repair, beside
  `claudeStatusLineInstalled`). An installed agy without the shim gets the amber note, not "No usage data yet".
- agy stays out of `ModelChoice.weeklySwitchPair` (the Claude↔Codex 80% switch) and out of `weeklyUsage`.
- The wire's usage snapshot gains `agy`. This is a deliberate contract change, so its goldens are updated for it.
  `protocol.VERSION` stays as it is: the new key is optional on both sides.
- The visual change (a third vendor row, rows hidden for missing CLIs) goes on the design system's Proposals tab
  (the `design-system` skill) as the agreed option, before any Swift is written.

## Files
Daemon
- modify `daemon/aitermd/agents/agy.py`: add `parse_agy_quota` and have `parse_agy_statusline` return its `Usage`.
  Replace the docstring that says "reports no account usage".
- modify `daemon/aitermd/models.py`: set `reports_usage=True` on agy's `Harness`, which adds it to `USAGE_VENDORS`.
- modify `daemon/tests/test_agy.py`: quota parsing cases (the live sample, unused window, epoch 0, missing fraction,
  malformed, no quota).
- modify `daemon/tests/test_models.py` (`USAGE_VENDORS` gains `agy`) and `daemon/tests/test_usage.py` (the snapshot
  has an `agy` key).
- modify `daemon/tests/test_wire_contract.py` plus its goldens under `daemon/tests/wire/`: every golden that carries
  usage gains `agy`. That means `reply.usage.get.json`, `event.usage.changed.json`, `reply.workspace.snapshot.json`
  and `reply.workspace.snapshot.refused.json`.

App
- modify `app/Sources/AiTermCore/Daemon/DaemonTypes.swift`: `UsageSnapshot` gains `agy`.
- modify `app/Sources/AiTerm/LiveSessions.swift`: `receiveUsage` keeps `agy` too, with a test (reconnect without a
  reading, an older reading arriving late).
- modify `app/Sources/AiTerm/AgentIntegrations.swift`: `agyStatusLineInstalled`, read with Claude's.
- modify `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: `usageVendorRows` adds agy and takes `installed`
  (the rule above). Update the doc comment, which says PI has no source.
- modify `app/Sources/AiTerm/Views/SidebarView.swift`: `SidebarFooterHost` passes `availableAgents` and the agy
  status-line state.
- modify `app/Sources/AiTerm/Views/SidebarFooter.swift`: with no vendor rows, drop the Usage group and its rule;
  update the doc comment (three vendors, rows follow installed CLIs).
- modify `app/Sources/AiTerm/Snapshots/ReadmeDesktop.swift`: give the README picture an agy reading (or leave agy out
  of its agents), so `docs/desktop.png` does not show "No usage data yet".
- modify `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` (+ fixture): footer with an agy row, and with one CLI
  missing.
- tests: `app/Tests/AiTermCoreTests/SidebarModelTests.swift` (agy row, installed filter, unknown availability shows
  all, a live reading overrides "not installed" but an expired one does not, the agy disconnected note);
  `WireContractTests.swift` (goldens); `app/Tests/AiTermTests/SidebarFooterGeometryTests.swift` (one, two and three
  rows; no rows drops the Usage group).

Docs
- modify `docs/architecture.md`: an "Antigravity usage" ownership row (status-line `quota`, Gemini group).
- modify `docs/configuration.md`: "Account usage shows for … Claude Code, Codex and Antigravity CLI".
- modify `docs/design/design-system.html` (local): proposal first, then sync the Sidebar footer section.

No Signal contract, saved-workspace (no update script) or Operator change.

## Proof
- `daemon/tests/test_agy.py`: the captured 1.5.23 payload gives `seven_day 0% resets 2026-12-10T11:29:36Z`,
  `five_hour 0%`. A fraction of 0.39 gives 61%. Unused, epoch 0 and missing-fraction cases as above.
- Wire contract tests, Python and Swift, agree on `agy` in the usage snapshot.
- `SidebarModelTests`, `SidebarFooterGeometryTests`; snapshots `scripts/snapshots.sh` before/after, read both.
- Gate: `scripts/test.sh` (background), then `require-full` or `scripts/test.sh all` before merge.
- Live check, for the maintainer (agents never run the app, `docs/workflow/verify.md`): run the dev build, start an
  agy tab on `gemini-4-hydrogen-low`, and check that the Antigravity row shows `wk`/`5h` matching `agy usage`.

## To-dos
- [ ] Proposal: the footer with three vendor rows and the installed rule, on the local Proposals tab; agreed.
- [ ] Daemon: `parse_agy_quota` and its tests, with `parse_agy_statusline` still returning no usage.
- [ ] Wire, in one slice: `reports_usage=True`, `test_models`/`test_usage`, every usage golden,
      `UsageSnapshot.agy`, `receiveUsage` and its test, `WireContractTests`.
- [ ] Footer: agy row, the installed rule, the agy disconnected note, no empty Usage group; model and geometry tests,
      snapshots, README picture.
- [ ] Docs: architecture row, `docs/configuration.md`, agy docstring, footer comment, design page synced, proposal
      removed.
- [ ] Gate green; snapshots compared; live check handed to the maintainer.
