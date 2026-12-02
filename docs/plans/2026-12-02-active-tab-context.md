# The footer's ctx follows the active tab


## Goal

The sidebar footer's `ctx` shows the selected row's **active tab's** own context. Today it shows the
row's last-changed value per provider: in the luifel M5 task a busy Codex tab behind the active one
keeps overwriting it (89 %), and a new tab that hasn't reported shows the other tab's number
instead of "No context yet".

## Approach

Two layers merge context per task, and both have to stop:

1. **Daemon**: `StatusEngine.apply_metadata` (`daemon/aitermd/status.py:298`) copies every reading to
   all same-agent, unkeyed tabs of the task. So a tab's `contextPercent` on the wire is the task's
   last value, not its own. Make it set only the reporting tab, as keyed tabs already do. The wire
   shape is unchanged; only the value becomes truthful per tab.
2. **App**: `SessionContexts` stops treating context as row telemetry. On every change to the tab
   list it records, per row, the **shown tab's** own value: the active tab, or the lowest tab index
   until the daemon names one, with a task's helpers left out, exactly as the footer picks the tab.
   A nil from the shown tab clears the value, so the footer says "No context yet". A row with no
   live tab (its window closed) keeps its last value, which the footer shows under the task's own
   agent as today. The shown-tab rule moves out of `SidebarModel.usageRow` into one shared function
   so the footer and the store can't disagree.

A tab's value only goes nil when the daemon knows nothing: a new process in the tab, or a helper
restart until the next status-line post. "No context yet" is then the truth.

Performance stays as it is: the footer still reads only `LiveSessions.contexts` per row, which
changes only when a shown tab's value moves. The rows keep reading the stripped `rowSessions`. A
background tab's fill no longer redraws the footer at all.

## Files

- **modify** `daemon/aitermd/status.py`: `apply_metadata` sets context on the reporting tab only;
  update the comment.
- **modify** `daemon/tests/test_status.py`: rewrite
  `test_context_signal_replaces_the_tasks_value_when_a_tab_rereports_the_same_number` so that each
  unkeyed tab keeps its own reading.
- **modify** `app/Sources/AiTermCore/Sidebar/SessionContexts.swift`: replace `seed` and `remember`
  with one `update(from:in:)` that derives each row's shown-tab value; keep `prune`, `percents` and
  `row(for:)`; rewrite the doc comments.
- **modify** `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: extract the shown-tab rule from
  `usageRow` into a shared static; `usageRow` uses it.
- **modify** `app/Sources/AiTerm/LiveSessions.swift`: `sessions.didSet` calls `update`; `handle`
  drops its separate `remember` call. `pruneContexts` becomes `refreshContexts`, which updates and
  prunes. The store is derived from the tabs *and* the workspace: a snapshot is handled before
  `RowWindows` hands a row its window, so a re-derivation on every workspace change is what makes a
  reassociated row's context appear.
- **modify** `app/Sources/AiTerm/AppController.swift`: the `workspace.onChange` hook calls
  `refreshContexts`.
- **modify** `app/Tests/AiTermCoreTests/SessionContextsTests.swift`: the repro test
  `theFooterShowsTheActiveTabsContext` (already written, failing) passes. Rewrite
  `aTasksContextFollowsWhatItsTabsReport` to the new rules: a tab change switches the value, the
  shown tab's nil clears it, and a row without tabs keeps its value. `withNoActiveTabTheFullestSeeds`
  becomes "the first tab stands in". The Operator and terminal tests are adapted to `update`.
- **modify** `app/Tests/AiTermTests/AppControllerTests.swift`: rewrite
  `providerContextsSurviveTabChangesAndHideOutsideTasks` through the controller with the same
  rules, and add a regression test: after a snapshot whose tabs sit in a window the row adopts only
  afterwards (a reconnect), the footer shows that window's active tab's context with no further
  session event.
- **modify** `app/Tests/AiTermTests/SidebarProjectionTests.swift`: keep
  `theContextRowRedrawsForAFillAlone`; add that a fill on a background tab does not redraw the
  footer.
- **modify** `docs/architecture.md:245`: the context-fill row now says that each tab keeps its own
  fill and the footer shows the selected row's active tab.
- **modify** the field's declared semantics, which describe sharing across siblings:
  `daemon/aitermd/models.py` (`context_percent`), `app/Sources/AiTermCore/Daemon/DaemonTypes.swift`
  (`contextPercent`) and `daemon/aitermd/agents/claude.py` (`_context_percent` docstring).

The Operator digest (`OperatorDigest.WorkerLine.contextPercent`) automatically becomes each worker
tab's own value. Signal contract goldens are not regenerated. If one changes, stop and look: that
means a fixture had unkeyed sibling tabs.

## Proof

- The repro test fails before and passes after; the daemon test fails before the `status.py`
  change.
- `scripts/test.sh swift -- --filter SessionContextsTests`, `(cd daemon && .venv/bin/pytest -k context)`,
  then the gate `scripts/test.sh`.
- No visual change, so no snapshots are needed. Live check for the maintainer (agents don't run the
  app): run `scripts/run-dev.sh`, open a second agent tab in a task, and switch between tabs. The
  footer's `ctx` follows the active tab, and a new tab shows "No context yet" until its first turn.

## To-dos

- [ ] Daemon: per-tab context in `apply_metadata`, with its test rewritten (fails first).
- [ ] App: shared shown-tab rule; `SessionContexts.update` replaces `seed` and `remember`;
  `LiveSessions` wired, with a re-derivation on every workspace change; Core and controller tests
  rewritten, the reconnect regression added; repro passes.
- [ ] Footer redraw test for a background tab's fill.
- [ ] Docs: `architecture.md`, the field declarations and the doc comments.
- [ ] The gate is green.
