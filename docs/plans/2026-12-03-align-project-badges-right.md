# A project heading's Jira badge beside its "+"

## Goal

A project heading draws its Jira badge (`ProjectJiraBadgeView`) right after the name today, so its
place follows the name's length and the badges zig-zag down the list. Move it to the right of the
row, next to the "+", in one column whatever the names. A project heading in the Operator's section
draws no Jira badge today; it gets the same badge in the same column.

## Approach

**Decided with Laurens** on the design system's Proposals tab (3 Dec 2026, Proposal · Project
heading badges): Decision 1 **A**, Decision 2 **A**.

- **Order (1A):** name, spacer, folded counts, badge, "+". The badge holds its place when the
  project folds; the counts appear to its left. Spacing stays `Space.base` throughout (the row's
  existing `HStack`), so the badge ends `Space.base` before the "+" slot.
- **Operator (2A):** `HeadingRow` draws the badge for `.operatorProject` too, in the same place
  before its trailing slot (which carries the status line and has the "+"'s width), so a project's
  badge lands at the same x in both sections. Same menu as under Projects: each linked Jira
  project, then Edit Project…, disabled while the workspace is locked.

`HeadingRow.titleArea` loses the badge and becomes the title alone for both kinds. The badge moves
into the folding `HStack` after `StatusCountChips`, so it sits where the counts sit today: inside
the `FoldOnTap` and `RowCommandActions` group, as it is now inside the title area. A click on the
badge still opens its menu, not the fold. The name still gives way first: the badge and the counts
keep their intrinsic width.

`ProjectJiraBadge` (the model) and `Badge` don't change. No saved-workspace format change.

## Files

- **Modify** `app/Sources/AiTerm/Views/SidebarHeadings.swift`: `HeadingRow` draws its trailing
  group from one ordered list of parts, `HeadingRow.trailingParts` (folded counts, the Jira badge,
  then the "+" under Projects or the status-line slot in the Operator's section), each part present
  only when it has something to draw; the badge reads the kind's `Project` for both kinds.
  `titleArea` collapses to `HeaderTitle`; the type's doc comment says where the badge sits.
- **Create** `app/Tests/AiTermTests/HeadingRowBadgeTests.swift`: unit tests on
  `HeadingRow.trailingParts`, no hosting:
  - a Jira-linked project under Projects: badge then "+"; folded: counts, badge, "+";
  - the same project in the Operator's section: badge then the slot; folded: counts, badge, slot;
  - an unlinked project: no badge in either section; open with no counts: the "+" or slot alone.

  Not through `AccessibilityTree`: `FoldOnTap` combines the row's children into one element, so
  neither the counts nor the badge has a frame of its own to measure. Where the parts land in
  points is the snapshots' proof.
- **Modify** `app/Sources/AiTermUI/README.md` (the `HeadingRow` inventory line) and
  `docs/design/ui-patterns.md` (Sidebar: the Operator's project heading now carries the Jira badge
  and its menu, though no "+" and no row menu).
- **Modify** `docs/design/design-system.html`: delete the proposal and its `ppr-` CSS, restore "No
  open proposals."; sync Components (`HeadingRow` row, the Operator section's text) and replace the
  embedded Operator-section captures that show a project heading with fresh ones. Local only;
  publishing is a separate yes.

## Proof

- New `HeadingRowBadgeTests` (above) pass; they cannot compile before the change, since
  `trailingParts` is new. Existing
  `LockedSidebarTests` heading clicks (at x 30, on the provider mark) keep passing: the fold region
  is unchanged.
- Gate: `scripts/test.sh` before each commit; before merging, `test-history.py require-full` or a
  plain `scripts/test.sh all` on a clean tree (`docs/workflow/project.md`).
- Visual: `scripts/snapshots.sh` after the change against today's captures (taken during planning
  into the scratchpad; retake from `main` if gone). Expect a change in every capture that draws a
  Jira-linked project heading, and in no other: the badge moves under Projects (`sidebar.png`,
  `sidebar-brand-colours.png`, `sidebar-collapsed.png`, the `sidebar-header-selected*`,
  `-large` and `-extra-large` captures, and any other `sidebar-*` built on the Jira-linked
  `Fixture`) and appears on the Operator's project heading (`signals-line-*.png` and the other
  Operator-section captures whose project links Jira). Sheets, settings and footer-only captures
  stay byte-identical, apart from the GitLab-artwork variance `docs/testing.md` notes.

## To-dos

- [x] `HeadingRow.trailingParts` and `HeadingRowBadgeTests`; the view draws from it, badge moved for both kinds; tests and gate green.
- [x] Snapshots before/after compared; only the expected captures differ.
- [x] README inventory line and `ui-patterns.md` updated.
- [x] Design system page synced locally: proposal removed, Components and Operator captures updated.
  Ten Operator captures were swapped for the same crop of their new capture. The divider figure
  ("Each project under the divider it has in Projects") stays as it was: no current capture draws
  that view (the hosted `signals-by-project-divider` now scrolls), so it has no badge on its heading.
