# Reviewer marks beside the status mark

> Superseded transport assumption: [H03](2026-11-30-h03-authenticated-daemon-management.md)
> makes `sessions.list` and `tab.create` app-only. External skills can no longer create helper tabs
> directly over the socket. The psg 0.16.1 review script falls back to a child process, without a
> reviewer tab or mark. Existing keyed tabs retain their helper semantics, and app-owned Signal
> operations remain available. Historical direct-socket proof below describes the earlier boundary.
>
> Transport restored: [own-task helper tabs](2026-12-02-hardening-regressions.md) gives a task's own
> process `helper.openTab` and `helper.tabExists`, aimed by its kernel identity, so psg can again open
> reviewer tabs without management authority.

## Goal

The psg `adversarial-review` script opens each reviewer (Codex, Antigravity, Claude) in a background tab of the
task, keyed `psg-review-<uuid>`, and the tab closes itself when its review is written. Since
`2026-11-30-own-task-review-helpers.md` such a tab is a helper on every task: it leaves the row's status and avatars
alone and shows only on the background-work card, as one "Background task" with its mark. On 30 Nov a review with
Codex and Antigravity showed only Claude on the row until the ring was hovered. While reviewer tabs are open, the row
shows their marks just before its status mark, and resting on those marks opens the card as resting on the ring does.

## Approach

Picked on the design-system Proposals tab (`#p-review-tabs`, 30 Nov 2026):

- **1A.** Reviewers keep running in background tabs of the task, as today. Nothing changes in where they run.
- **2C·a.** The helpers' marks are an `AvatarGroupView` at `Size.vendorMark`, the card heading's group (two slots, the
  last becoming `+n`), ending `Space.tight` before the status slot. The ring keeps its place and look. The group, the
  gap and the slot are one hover target, so the card stays open across the gap.

How:

- `TaskRow` gains a second avatar group, the helpers' agents in tab order, built in `SidebarModel.taskRow` from the
  tabs `TaskItem.isHelper` picks out, through the existing `avatars(for:)` rule. The leading `avatars`, `status`,
  `branch` and `background` are computed as today.
- `TaskRowView`'s mark draws that group before `TaskRowMarkView` when it is not empty. The hover modifier that today
  frames the slot alone (`OpensBackgroundCard`) covers the group, the gap and the slot; the card keeps its anchor.
- The card is never empty while the group shows: `displayJobs` already lists each helper as "Background task".
- The card keeps its anchor: its trailing edge stays `Size.slot` + `Space.tight` from the row's
  (`BackgroundCardPresenter`), so an open card covers the group. Its heading draws the same agents, so nothing is lost
  while it is open.

Decided while planning:

- **Shown while the tab exists**, whatever its state: a Codex reviewer runs with hooks off and always reads `idle`, and
  the tab's closing is what ends the review.
- **Every task**, driven ones included, as the helper rule now holds on every task. A terminal row has no task, so it
  has no helpers.
- **Nothing else changes**: status, leading avatars, the card's lines, the footer (`usageTaskRow`) and remembered
  conversations stay as `2026-11-30-own-task-review-helpers.md` left them.
- The ⌘T glitch seen while reviews were open is out of scope.

## Files

- **Modify** `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: `TaskRow` gets the helpers' `AvatarGroup` (empty by
  default), set in `taskRow`.
- **Modify** `app/Sources/AiTerm/Views/SidebarRows.swift`: `TaskRowView`'s mark draws the group, `Space.tight`, then the
  status mark.
- **Modify** `app/Sources/AiTerm/Views/BackgroundCard.swift`: the hover target spans the group, the gap and the slot;
  the card's placement is unchanged.
- **Modify** `app/Sources/AiTerm/Views/AvatarGroupView.swift`: an alignment for its two-mark frame, leading by default
  (the avatar column and the card heading are unchanged), trailing for the row's trailing group, so one reviewer sits
  against the gap as the proposal draws it, not 11 pt off it. The doc comment names this third place.
- **Modify** `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift`: a closed-card image appended after the existing
  ones, built through `SidebarModel.taskRow` from fixture sessions: a row with Codex and Antigravity reviewers, one with
  a single reviewer, and a plain background row for alignment.
- **Modify** `app/Tests/AiTermCoreTests/SidebarModelTests.swift`: the cases under Proof.
- **Modify** `app/Sources/AiTermUI/README.md`: the row's trailing group in the inventory's `AvatarGroupView` line.
- **Modify** `docs/design/design-system.html`: delete the `#p-review-tabs` proposal and its `rt-` styles, put back
  "No open proposals.", and sync the task row and Background work components.

## Proof

Unit tests (`scripts/test.sh swift -- --filter SidebarModelTests`), each through `SidebarModel.taskRow`:

1. Own task: a Claude main tab with the review script's shell holding the turn, a Codex and an Antigravity
   `psg-review-…` tab. The helpers' group is `[codex, agy]`, the leading avatars are Claude alone, the status is
   `.background`.
2. A `worker:check` keyed tab stays in the leading avatars and not in the helpers' group.
3. No keyed tabs: the helpers' group is empty.
4. The main tab's shell is gone and a reviewer tab remains: the group still shows it, beside an idle or done status.
5. A driven task with a helper tab: the same group.
6. Three helpers: `[codex, +2]`, by `avatarMax`.

Snapshots: `scripts/snapshots.sh build/snapshots-before` on `main` and `build/snapshots-after` on the branch; read both
sets, and check that every existing image is unchanged and the new one shows the group before the ring at the plain
row's ring x, the single reviewer's mark `Space.tight` from its ring.

Gate: `scripts/test.sh` green before the commit; before merging, `require-full` or a plain `scripts/test.sh all`.

Manual check (maintainer, dev build): a `change` review with Codex and Antigravity from a task's Claude tab shows both
marks before the dashed ring; resting on them opens the card, and it stays open moving to the ring; the marks go as
each tab closes.

## To-dos

- [x] Tests 1–6 first, then `TaskRow`'s helpers' group in `taskRow`.
- [x] `TaskRowView` draws the group before the mark; the hover target spans group, gap and slot.
- [x] Snapshot appended; before/after compared.
- [x] `AvatarGroupView` comment and `AiTermUI/README.md`; design-system page synced, proposal removed.
- [x] Gate green.

## Plan review

One round, Codex · gpt-6.1-sol · high. One Minor: `AvatarGroupView` left-aligns its two-mark frame, so a single
reviewer would sit 11 pt off the ring. Fixed with a trailing alignment for the row's group and a snapshot check. No
findings remain open.
