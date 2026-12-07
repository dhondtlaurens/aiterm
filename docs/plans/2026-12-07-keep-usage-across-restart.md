# Keep the last usage readings across a restart

## Goal
After AiTerm restarts (an update, a new build, a relaunch), the footer's Antigravity row says "No usage data yet" until an
agy tab changes state, which for an idle tab can take a long time. Claude's row has the same gap. AiTerm should show the
last reading it had instead.

## Context (found while grilling)
- The daemon (`UsageStore`, `daemon/aitermd/usage.py`) and the app (`LiveSessions.receiveUsage`,
  `app/Sources/AiTerm/LiveSessions.swift`) already keep the last reading when a feed goes quiet or the helper reconnects.
  Neither saves it anywhere, so both start empty after a restart.
- Codex never has the gap: the daemon re-reads the `rate_limits` Codex writes into its rollout files on every tick.
  Claude and agy report only through their status line, so they start empty after a restart.
- The user confirmed that the empty row appears **after AiTerm restarts**, not while it keeps running. Decided: keep
  **every vendor's** last reading on disk, and add no `agy usage` poll.

## Approach
The app saves its merged `UsageSnapshot` to `usage.json` in AiTerm's support folder whenever a daemon event changes it,
and loads it when `LiveSessions` is created. A restored reading keeps its original `updatedAt`, so the existing merge
rule settles everything else. A newer reading from the daemon replaces it. An older one (a Codex rollout written before
the restart) does not. A window whose `resetsAt` has passed is dropped by the rules `usageVendorRows` and `weeklyUsage`
already have. No visual change: a restored reading is drawn like any quiet one, and the reset clock already says how
old a window is.

The app owns this, not the daemon, because the app's merge already covers a daemon restart and the app is what
restarts. `retrievalFailure` is not saved: a failure is about the current run.

The file is a cache, not the saved workspace. An unreadable, undecodable or missing file loads as empty, is logged, and
is overwritten by the next save. It needs no update script, and `docs/architecture.md` says so in one line. Writes are
atomic. Only `receiveUsage` saves, never a direct assignment to `usage`, so snapshots and tests that set `usage` write
nothing.

## Files
- modify `app/Sources/AiTermCore/AiTermPaths.swift`: add `usageCacheURL` (`usage.json`).
- create `app/Sources/AiTermCore/Usage/UsageCache.swift`: load and save a `UsageSnapshot` at a URL (without
  `retrievalFailure`, atomic write, anything unreadable loads as `.empty`), plus a `.none` that reads and writes nothing.
- modify `app/Sources/AiTerm/LiveSessions.swift`: `init(workspace:usageCache:)` seeds `usage` from the cache;
  `receiveUsage` saves when the merged snapshot differs. Update the type's doc comment ("Nothing here is saved").
- modify `app/Sources/AiTerm/AppPorts.swift` and `AppController.swift`: a `usageCache` port, passed to `LiveSessions`.
  `live()` takes a `usageCache` argument whose default is the file.
- modify `app/Tests/AiTermTests/ScratchController.swift`: the scratch ports use `.none`.
- modify the two direct callers of `AppController.live()` outside the app, which bypass the scratch ports, so that
  each passes `usageCache: .none`. These are `app/Sources/AiTerm/Snapshots/Fixture.swift` (`emptyController`) and
  `app/Tests/AiTermTests/AppControllerTests.swift` (`theLiveOperatorsReadTheAppsClaudeFolder`). Without this they
  would read the person's real `usage.json` (`docs/testing.md`, Isolation).
- modify `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: in `usageVendorRows`'s comment, say that a quiet vendor
  keeps its last numbers across a restart too.
- modify `docs/architecture.md`: one line under the usage rows on where the last readings are kept, and that the file
  is a cache.

No daemon, wire, Signal-contract or saved-workspace change.

## Proof
- New `app/Tests/AiTermCoreTests/UsageCacheTests.swift`: a snapshot survives a save and a load; `retrievalFailure` is
  not saved; a corrupt file, a missing file and a snapshot with an unknown key all load as empty or decode safely.
- `app/Tests/AiTermTests/LiveSessionsUsageTests.swift`:
  - a reading received by one `LiveSessions` is there in a second one built on the same cache, which is the restart;
  - a newer daemon reading replaces a restored one, and an older one does not;
  - a direct assignment to `usage` does not save.
- `SidebarModelTests`: a restored reading whose windows have expired draws "No usage data reported", the existing rule
  (add the case only if it is not already covered).
- Gate: `scripts/test.sh` in the background, then `require-full` or `scripts/test.sh all` before the merge.
- Live check, for the maintainer: with an agy tab having reported, quit and relaunch AiTerm. The Antigravity and Claude
  rows show their last numbers right away, and `~/Library/Application Support/AiTerm/usage.json` holds them.

## To-dos
- [ ] `UsageCache` + `AiTermPaths.usageCacheURL`, with `UsageCacheTests`.
- [ ] `LiveSessions` loads at init and saves in `receiveUsage`; `AppPorts`/`AppController` wiring, with `.none` in the
      scratch ports, `Fixture.emptyController` and the direct `live()` test; `LiveSessionsUsageTests` restart cases.
- [ ] Docs: `docs/architecture.md` line, the `LiveSessions` and `usageVendorRows` comments.
- [ ] Gate green; live check handed to the maintainer.
