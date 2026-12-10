# Keep Claude's usage gauge from going back to an old window

## Context

The Claude 5h gauge in the sidebar footer disappeared for a while, then came back at a different
percentage (47% before, 33% now). Each Claude Code process keeps its own copy of the account's
rate limits, taken from its last API reply. Every status-line redraw posts that copy. The daemon
dates a reading by when it arrives (`hook_router.py:86`, `updated_at` = daemon clock), and
`UsageStore.set` (`daemon/aitermd/usage.py`) replaces the whole stored reading with it. So an idle
session's copy from an earlier 5h window replaces the current one. Its reset time has passed, and
the footer hides an expired window (`SidebarModel.swift:679`), so the gauge is gone until a fresh
session posts. The same mechanism moves the weekly gauge back and forth between a stale and a fresh
percentage.

A probe through the real `UsageStore` + `parse_claude_rate_limits` (fresh 33%/resets 02:00, then a
stale 47%/already reset, 30 s later) showed the stale reading accepted and its expired 5h stored.

## Approach

Compare Claude readings window by window in `UsageStore.set`, instead of replacing the reading whole:

1. **An expired incoming window never replaces a stored one.** If the incoming window's
   `resets_at` ≤ the reading's `updated_at` and a window of that kind is stored, keep the stored
   one. Windows of one kind don't overlap: once a newer window exists, every older one has expired.
   So this rule alone covers stale copies from earlier windows. (With nothing stored, the window is
   taken as now: the footer already hides it, and existing fixtures post `resets_at: 99` at clock
   1000.)
2. **Same window, higher percentage wins.** If incoming and stored windows have the same
   `resets_at`, keep the higher `used_percent`. Within one window usage only goes up, so a lower
   number is an older copy.
3. Otherwise the incoming window wins, as today. A window without a reset time (spend may have
   none) is never compared: it is taken as today.

Accepted risk: if Claude ever lowers a percentage within one window without moving its reset time,
the higher number stays until a higher reading or the next window. Nothing in the captures shows
Claude doing that.

This applies to `five_hour`, `seven_day` and `spend` alike, before the existing "is this news?"
check. `fill` (reviewer reports) goes through `set`, so it gets the same rules.

**The app applies the same two rules when it merges a helper reading** (`LiveSessions.receiveUsage`).
A restarted daemon (every AiTerm update restarts it, as tonight's did at 21:13) starts with no
reading. A stale copy is then its first reading, stamped with the current time, and the app
currently takes any reading with a newer `updatedAt` whole and saves it to `usage.json`. Each holder
of a reading enforces the rules against its own stored windows: the daemon against its store, the
app against its kept and cached reading. The merge is a pure function on `Usage` in AiTermCore,
called from `receiveUsage` for vendors with the matching app flag.

Decided while planning:
- **Claude only.** It is the only vendor whose readings are per-process copies dated on arrival.
  Codex readings are already dated by their rollout record's timestamp, and its usage resets can
  legitimately lower a window's percentage, which rule 2 would block. Antigravity leaves an unused
  bucket without a reset time. The rule is turned on by a new `Harness` field for Claude in
  `agents/harnesses.py`, read by `UsageStore` (it already imports from there), so `hook_router.py`
  stays unchanged.
- **Dropped from the first proposal: "an incoming window that resets earlier than the stored one
  loses."** Rule 1 already covers it. It would also keep the old account's weekly window for up to
  seven days after switching Claude accounts.
- App change too (adversarial review, round 1): the daemon alone cannot protect a reading the app
  kept across a daemon restart. The app gets a flag next to `reportsOwnUsage` in its `Harness`,
  set for Claude, mirroring the daemon's. No wire or contract-golden change: the payload shape is
  the same.

## Files

- modify `daemon/aitermd/models.py`: a `Harness` field (default off) saying usage readings are
  per-process copies dated on arrival, with a comment explaining why.
- modify `daemon/aitermd/agents/harnesses.py`: set it for Claude.
- modify `daemon/aitermd/usage.py`: the per-window merge in `UsageStore.set` for vendors with that
  field. Update the `set`/`fill` docstrings.
- modify `daemon/tests/test_usage.py`: store-level regression tests.
- modify `daemon/tests/test_hook_router.py`: an end-to-end test through `/statusline`.
- modify `app/Sources/AiTermCore/Daemon/DaemonTypes.swift`: the per-window merge as a function
  on `Usage`, the same two rules.
- modify `app/Sources/AiTermCore/Harnesses/Harness.swift`: the matching flag, default off.
- modify `app/Sources/AiTermCore/Harnesses/ClaudeHarness.swift`: set it where Claude's harness is
  built.
- modify `app/Sources/AiTerm/LiveSessions.swift`: `receiveUsage` merges with it for flagged vendors
  instead of taking the newer reading whole.
- modify `app/Tests/AiTermCoreTests/` (the `Usage` merge) and
  `app/Tests/AiTermTests/LiveSessionsUsageTests.swift` (the restart case).
- modify `docs/architecture.md`: the "Claude usage" row (line 289) says a stale session's copy
  can't move a window back, and the "last usage readings across a restart" row (line 292) says the
  kept reading follows the same rules.
- modify `docs/workflow/verify.md` (added during implementation, on the maintainer's yes): a
  pitfall. Running the gate from a tab AiTerm launched inherits `AITERM_SESSION_BUNDLE=1`, which
  fails 17 daemon tests.

## Proof

- New tests in `test_usage.py`, failing on `main` before the change:
  - a stored open 5h window survives a later Claude reading whose 5h has already reset (the
    reported bug), while that reading's still-open weekly window is taken;
  - same `resets_at`, lower percentage → the stored higher one stays; higher → taken;
  - a reading from a newer window (later `resets_at`) replaces the stored one;
  - an expired window with nothing stored is still taken (keeps today's first-reading behaviour);
  - Codex is untouched: a lower percentage in the same window still replaces (usage resets).
- `test_hook_router.py`: a fresh `/statusline` post, then a stale one from another session whose
  5h reset time is before the router's clock, leaves the snapshot's 5h at the fresh reading.
- App: a `Usage` merge test per rule in AiTermCoreTests, and in `LiveSessionsUsageTests` the
  restart case: a kept reading with an open 5h window, then a helper snapshot whose only Claude
  reading is newer but has an expired 5h. The 5h gauge stays, and `usage.json` still holds the
  open window.
- Iterate with `.venv/bin/pytest -k usage` from `daemon/` and
  `scripts/test.sh swift -- --filter LiveSessionsUsage` (and the Core suite) from the root. Finish with the gate,
  `scripts/test.sh` from the worktree root, in the background.
- Live: agents never run the app. The maintainer can check later that the 5h gauge stays put when
  an idle Claude tab from an earlier window is redrawn.

## To-dos

- [ ] Write the failing store tests in `test_usage.py` and the router test; run them and see them fail.
- [ ] Add the `Harness` field and set it for Claude.
- [ ] Add the per-window merge in `UsageStore.set`; the new tests pass, the existing ones still pass.
- [ ] Write the failing app tests (Core `Usage` merge, `LiveSessionsUsageTests` restart case).
- [ ] Add the app flag and the `Usage` merge; call it from `receiveUsage`; the app tests pass.
- [ ] Update the two `docs/architecture.md` usage rows.
- [ ] Run the gate (`scripts/test.sh`) green.
