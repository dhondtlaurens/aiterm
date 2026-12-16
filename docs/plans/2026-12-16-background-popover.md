# Background work across prompts

## Goal

See what each prompt left running without expanding it. Fit Now, History and Timeline to their
contents while keeping the tabs under the pointer. Show the work a Claude watcher leaves behind
between its runs, even after another question arrives.

## Approach

Selected on the local design page on 16 Dec 2026, 1A, 2B and 3A. This revises the grow-only
and tallest-tab sizing rules in the 15 Dec plan. The twelve-row limit stays.

### 1A. Count the work behind a folded prompt

For each stop, count individual running jobs after applying updates and before joining agents
into one line. Include running shells (also servers), agents and open helper entries. Count each
run once, even after a label update. Exclude the turn itself, idle teammates, questions, waits,
answers and finished work. Keep the stop's own mark and time. Replace the folded +N chip with
the dashed background ring and “N running” when that count is positive. Otherwise keep +N for
hidden lines. An open stop still shows its details. Preserve the latest-stop default and manual
folds. The row's VoiceOver history gives the same count even for mixed groups.

### 2B. Keep the menu on top and size the selected tab

Use the existing card metrics and whole-row calculation. Choose the top at opening, starting at
the row's top. Lift it as needed for the opening tab, normally only until the shortest card's
bottom meets the ring's centre. Always leave room below the menu for at least two rows when
the viewport permits, even if the opening tab has just one. This minimum wins over ring alignment
on a partially visible bottom row. It reserves space in the viewport, never empty space in the
panel. A one-row tab draws just one row.

In that bottom strip the shortest card can end up to one row pitch above the ring. Keep the
card open across the short diagonal crossing from the ring to its nearest corner. Extend hover
tracking over this gap only while crossing, without enlarging the panel or intercepting clicks.
If the entire viewport cannot hold two rows, keep the existing insufficient-room behaviour for
multi-row tabs. Three rows in the example represent the space left there, never a separate cap.

Keep the menu's screen position through tab changes, folds and live updates. Size to the chosen
tab every time, up or down, to at most twelve whole rows below the menu and rule. Remove the
remembered maximum height. Preserve the selected tab, panel identity, hover and click routing.
Retain pinned headings, History's initial scroll to the latest stop and existing dismissal on
leaving the card and ring. Follow the row on sidebar scroll, resize or scale changes, reclamping
to the viewport. Keep terminal and signal cards as they are.

### 3A. Show a watcher's own background command

A local replay reproduced the gap. A child appears in Now, starts a shell and stops. The
child disappears correctly, but its shell exists only in the child's transcript. A terminal
notice can later wake the same agent under the same id. Its new run can have only a generic
label. The parent's reader intentionally ignores sidechain records.

- Follow direct Claude children observed in this conversation. Retain the transcript reference
  and run identity independently of the active-child set from start, including when a child
  stops before the next background read. Use the existing path resolution, off-loop reads,
  bounded incremental cursors, and process, conversation and generation checks. Keep reading
  after the stop until caught up and the child's tracked work has ended. Bound the total read
  per tick and retire finished cursors. Reset on process or conversation change.
- Read child records in their own scope. Match their session and agent, pair the tool call with
  the native result confirming the background task id, and reuse shell lifecycle parsing. Accept
  a matching terminal notice from either transcript or a successful TaskStop tool result
  confirming the same shell task id and local_bash type. A parent Stop that omits a child
  shell cannot end it. Handle delayed and duplicate notices. A stopped agent, a newer prompt,
  a partial read and a missing file prove
  nothing about a shell ending. Keep the last confirmed state across temporary read failures.
  Never scan unrelated transcripts, parse output as events or change parent shell validation.
- Retiring a cursor stops polling that file. Keep a bounded conversation record of the
  child's file identity and consumed offset, completed shell identities and times, and the
  pending wake's shell, agent run and assignment. Resume from that offset for the same file.
  Reconcile a replacement or reread against terminal evidence from both files before publishing.
  If a checkpoint has been evicted, require fresh launch evidence from the new run before
  showing a shell. Never replay an old launch as new. Consume a matched wake once. Discard
  these records on conversation or process replacement.
- Publish a confirmed live shell once, with its owner and description, e.g. “Watch release ·
  Wait for next check”. Send the owner label separately on the work item, nullable when
  unknown. Keep the raw command in text for matching and help and the native description in
  displayLabel. Without a description, use the owner as the leading label in Now and keep
  the untouched command in the existing mono chip. Truncate long labels before the time.
  In History use the owner and description or “Shell” with the command in help. Deduplicate
  parent and child evidence by identity, never command text. Keep the parent's existing
  holding semantics if it already lists the job. Additional display entries hold no turn.
  Show an agent only while its run is active. Restore its assignment on a resume only when
  tied to the same watcher's shell notification in the same conversation. A reused id alone
  retains today's safe fallback.
- Carry an optional reference to the original agent run (id and start within the tab) on a
  nested shell's history run and a confirmed continuation. Keep each run's own identity and time.
  Resolve the owner's stop before joining lines. A new prompt, stage, later label amendment or
  asynchronous read must not steal older work. Preserve ownership through replay and trimming
  when the stop is retained. Use “Already running” when the originating stop is unavailable.
  Existing histories require no backfill. Timeline continues to show actual run intervals.
- No changes to agent readiness, task status, Operator wake or teardown, Signal contracts,
  saved workspace format, other harnesses or production data. Keep proposals local.

## Files

Modify unless marked create.

- `daemon/aitermd/agents/claude.py` and `agents/claude_child_shells.py` (create alongside it)
  for scoped child reads, shell evidence and correlation. `daemon/aitermd/status.py` and
  `job_runs.py` for ownership, the watcher's lifecycle and merging runs. `models.py` and
  `sessions.py` for live display and optional owner metadata.
- `app/Sources/AiTermCore/Daemon/DaemonTypes.swift` for decoding. In `AiTermCore/History/`,
  `TaskEvent.swift`, `TaskHistoryRecorder.swift`, `TaskHistoryFile.swift` and `TaskTimeline.swift`
  for recording and replaying ownership, retaining it at trim and computing running counts.
- `app/Sources/AiTerm/Views/TaskHistoryView.swift` for the chip and spoken summary,
  `BackgroundCard.swift` and `BackgroundCardPresenter.swift` for measuring, placement and hover.
  Reuse the existing ring, chip, Palette and Metrics. `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift`
  for synthetic examples.
- `daemon/tests/test_claude_background.py`, `test_claude_subagents.py`, `test_status.py`,
  `test_service.py`, `test_job_runs.py`, `test_models.py` and `builders.py` for the replay
  and isolation cases below. `daemon/tests/wire/reply.workspace.snapshot.json` and
  `wire/PROVENANCE.md` for the deliberate nullable work item owner label.
  `app/Tests/AiTermCoreTests/` suites for DaemonTypes, TaskHistoryRecorder, TaskHistoryFile
  and TaskTimeline, plus `app/Tests/AiTermTests/BackgroundCardTests.swift` and
  `BackgroundCardPresentationTests.swift` for the card and its native host.
- `docs/status-model.md`, `docs/daemon-protocol.md`, `app/Sources/AiTermUI/README.md` and
  `docs/design/design-system.html` for behaviour, optional job fields and examples. Remove the
  proposals when shipped and sync the local reference.

## Proof

- Start with failing regressions. Replay a synthetic watcher via hooks and transcript reads
  through a service tick, the published session, the card and history. Check a shell surviving
  the child, a new prompt, completion in either file, resume and another shell. Include a short
  run between reads, a parent Stop omitting the shell, a late label, stale reads, missing or partial records, duplicate evidence,
  separate children running identical commands, id reuse and conversation replacement.
  Verify unchanged turn ownership, status, parent work and Signal and Operator behaviour.
- End a shell in the parent alone, retire the cursor for a tick and then resume the child.
  Check no revived shell, correct assignment and prompt, including after reopening the file.
  Test a command without a description, a long owner, raw command fidelity, help and VoiceOver.
  Run the synthetic wire producer and WireContractTests with strict field parity. Check only
  the intended snapshot field changes. Test decoding the absent field and populated job
  ownership separately. Leave all Signal and Operator fixtures untouched.
- Check multiple folded prompts, mixed joined agents, a server, helper entries, idle and waking
  teammates, waits and last-job completion. Cover replay, trim, missing owner and stage boundaries.
  Assert visual and spoken counts and that expanding and folding preserve identity.
- Replace tests that enforce growing only or reserving the tallest tab. In a hosted sidebar,
  switch short → tall → short on high and low rows. Verify exact panel heights, stable tab hit
  targets and hover past the close delay, no row activation, unfolding, live completion, scrolling,
  resizing, and all interface sizes. Include one row, room for more than three, twelve and overflow.
  Place a ring less than one row pitch above the viewport bottom. Cross to a one-row History
  card, switch to a multi-row tab and back, and add a job live without moving the menu,
  dismissing the card or leaving only a heading visible.
- Compare base and branch snapshots at standard and extra large, including narrow cards, active
  and finished folds and both watcher states. Run focused daemon tests, Swift suites via
  `scripts/test.sh swift`, then `scripts/test.sh`. Keep fixtures synthetic and Signal goldens intact.

## To-dos

- [x] Show the folded running count and spoken summary with grouping tests.
- [x] Fit each tab dynamically and prove hover, click and scroll behaviour in a hosted panel.
- [x] Track child shells across stops and resumes and prove their visibility in Now.
- [x] Preserve the initiating prompt through new turns, recording and replay.
- [x] Compare snapshots, sync local documentation and run the gate.
