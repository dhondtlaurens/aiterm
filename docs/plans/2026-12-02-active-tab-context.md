# The footer's ctx follows the active tab

## Goal

The sidebar footer's `ctx` shows the selected row's **active tab's** own context. Before this change it
showed the row's last-changed value per provider: in the luifel M5 task a busy Codex tab behind the
active one kept overwriting it (89 %), and a new tab that hadn't reported showed the other tab's
number instead of "No context yet".

## Approach

Two layers merged context per task, and both stop:

1. **Daemon**: `StatusEngine.apply_metadata` (`daemon/aitermd/status.py`) copied every reading to
   all same-agent, unkeyed tabs of the task, so a tab's `contextPercent` on the wire was the task's
   last value, not its own. It now sets only the reporting tab, as keyed tabs already did. A tab
   whose conversation changes (`/clear`, `/new`) drops the previous conversation's fill until the
   new one reports. The engine remembers which conversation a reading named, so a resumed Claude's
   status line, which can arrive before its `SessionStart`, is not dropped as the old one's. The wire shape is unchanged; only the value is truthful per tab.
2. **App**: `SessionContexts` stops treating context as row telemetry. On every change to the tab
   list and the workspace it records, per row, the **shown tab** and its own value under its
   provider. The shown tab is the row's first active tab (a task's helpers left out); with none
   active it stays the tab shown before while that tab is still there. Otherwise, with a helper in
   front (its window still names an active tab), it is the row's first tab, as the footer's mark has
   it; with nothing active at all, a window closing tab by tab, nothing changes, so the tab left last
   cannot replace what was shown. The footer takes its mark from the same stored tab, so the mark
   and `ctx` always speak for one tab. A nil from the shown tab clears the value, so the footer says
   "No context yet". A row whose window closed keeps its last value, which the footer shows under the
   task's own agent as before.

A tab's value only goes nil when the daemon knows nothing: a new process or conversation in the tab,
or a helper restart until the next status-line post. "No context yet" is then the truth.

Performance stays as it was: the footer still reads `LiveSessions.contexts` per row, which changes
only when the shown tab or its value moves, so a background tab's percentage alone no longer redraws it.
A background Claude reading also moves `contextTokens`, which `rowSessions` keeps, and that redraws
the rows and the footer as it did before this change.

## Files

- **modify** `daemon/aitermd/status.py`: `apply_metadata` sets context on the reporting tab only, and
  clears it when the tab's conversation changes, unless the reading already named the new one
  (`context_conversation`); update the comment.
- **modify** `daemon/aitermd/hook_router.py` and `daemon/aitermd/agents/codex.py`: pass the
  conversation each reading came from (the post's, the rollout's thread).
- **modify** `daemon/tests/test_status.py`: rewrite
  `test_context_signal_replaces_the_tasks_value_when_a_tab_rereports_the_same_number` so that each
  unkeyed tab keeps its own reading; add that a new conversation drops the previous one's fill, and
  that a reading naming the new conversation survives its start.
- **modify** `app/Sources/AiTermCore/Sidebar/SessionContexts.swift`: replace `seed` and `remember`
  with one `update(from:in:)` that derives each row's shown tab and its value; add
  `shownTab(forRow:)`; keep `prune`, `percents` and `row(for:)`; rewrite the doc comments.
- **modify** `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: `usageTaskRow` and
  `usageTerminalRow` take the stored shown tab, which stands in while none of the row's own is active.
- **modify** `app/Sources/AiTerm/SidebarProjection.swift`: `usageRow(for:)` passes
  `live.shownTab(for:)`.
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
  active tab's nil clears it, and a row without tabs keeps its value. `withNoActiveTabTheFullestSeeds`
  becomes `aClosingWindowKeepsWhatItsActiveTabShowed`: tabs closing one by one, the active first.
  Add `theFooterAndItsContextSpeakForTheSameTab`: a helper in front, and two windows each naming an
  active tab.
  The Operator and terminal tests are adapted to `update`.
- **modify** `app/Tests/AiTermTests/AppControllerTests.swift`: rewrite
  `providerContextsSurviveTabChangesAndHideOutsideTasks` through the controller with the same
  rules, and add a regression test: after a snapshot whose tabs sit in a window the row adopts only
  afterwards (a reconnect), the footer shows that window's active tab's context with no further
  session event.
- **modify** `app/Tests/AiTermTests/SidebarProjectionTests.swift`: keep
  `theContextRowRedrawsForAFillAlone`; add that a background tab's percentage alone does not
  redraw the footer.
- **modify** `docs/architecture.md:245`: the context-fill row now says that each tab keeps its own
  fill and the footer shows the selected row's active tab.
- **modify** the field's declared semantics, which describe sharing across siblings:
  `daemon/aitermd/models.py` (`context_percent`), `app/Sources/AiTermCore/Daemon/DaemonTypes.swift`
  (`contextPercent`) and `daemon/aitermd/agents/claude.py` (`_context_percent` docstring).

The Operator digest (`OperatorDigest.WorkerLine.contextPercent`) automatically becomes each worker
tab's own value. Signal contract goldens are not regenerated. If one changes, stop and look: that
means a fixture had unkeyed sibling tabs.

A task tab dragged out into another window leaves the task with an active tab in each: the footer
shows the first listed, mark and `ctx` alike, as its mark already did. It does not prefer the
row's own window.

## Proof

- The repro test fails before and passes after; the daemon test fails before the `status.py`
  change.
- `scripts/test.sh swift -- --filter SessionContextsTests`, `(cd daemon && .venv/bin/pytest -k context)`,
  then the gate `scripts/test.sh`.
- No visual change, so no snapshots are needed. Live check for the maintainer (agents don't run the
  app): run `scripts/run-dev.sh`, open a second agent tab in a task, and switch between tabs. The
  footer's `ctx` follows the active tab, and a new tab shows "No context yet" until its first turn.

## To-dos

- [x] Daemon: per-tab context in `apply_metadata`, with its test rewritten (fails first).
- [x] App: `SessionContexts.update` (the shown tab) replaces `seed` and `remember`;
  `LiveSessions` wired, with a re-derivation on every workspace change; Core and controller tests
  rewritten, the reconnect regression added; repro passes.
- [x] Footer redraw test for a background tab's fill.
- [x] Daemon: a new conversation drops the previous one's fill (review round 1), unless the
  reading named the new one (round 2).
- [x] App: the footer's mark and `ctx` read the same stored shown tab (review rounds 2 and 3).
- [x] Docs: `architecture.md`, the field declarations and the doc comments.
- [x] The gate is green.
