# A failed tunnel's hover chip shows whole

## Goal

A project heading's failed SSH tunnel raises its reason in a `HoverChip`, and the sidebar cuts that chip in
half. The chip rises from 12 pt above the heading's 28 pt pill to 4 pt below its top, while each native list row
draws only 4 pt past its pill: the `NSTableRowView` clips (`StatusLineSeamTests`). It happens on every heading
with a failed tunnel, whatever row sits above it.

## Approach

Option A of the design-system proposal (picked 9 Dec 2026): the chip moves onto the badge's own line. It covers the
quiet badge's hover wash exactly: its leading edge `Space.tight` before the badge's, where the wash starts, centred
on the badge vertically, `Size.chip` tall like the badge. Its words stay `Prd · reason`, so they start where the
ring was and read as the badge opening up to say why. It is still cut at the heading's trailing edge (the cap grows
by `Space.tight`, since it starts that much earlier), passes over the Jira badge and the + while shown, and takes no
clicks. Every other hover chip keeps rising above its target.

The chip has to paint over the heading's later parts: the tunnels after it, the Jira badge and the + are later
siblings in nested `HStack`s, which draw over an overlay on the badge. So on its line the badge does not overlay its
chip itself. It hands the chip and its bounds up through an anchor preference, and the heading draws it in one
overlay over all its content (`overlayPreferenceValue`). The tunnel badges sit on the name's baseline, not the pill's
centre (`HeadingRowBadgeTests`), so the chip is centred on the badge, not on the row.

Rejected: lifting the row view's clip (AppKit decides which row view draws over which, and the status line relies on
the clip), a floating window for the chip (more machinery for one chip), and option B, beside the badge (less room,
reads as a second badge).

A test reaches the hover through the debug-only `SeededHover` environment the sidebar snapshots already use. Since
`Badge`'s hover is its own `@State` in AiTermUI, a debug-only AiTermUI environment value marks a badge hovered, and
`ConnectionChip` sets it on its badge when `SeededHover` names its tunnel.

## Files

- `app/Sources/AiTermUI/HoverChip.swift` (modify): a second placement beside raised: on the target's line, its
  leading edge a given outset before the target's, centred on the target. Raised stays an overlay on the target; on
  the line the target publishes the chip and its anchor in a preference, and a container modifier draws it over the
  container's whole content. Doc comments say when each is used.
- `app/Sources/AiTermUI/Badge.swift` (modify): a hover-chip placement parameter on the mark initialiser; on the line,
  a quiet badge's outset is its wash's `Space.tight`. The debug-only seeded-hover environment value, read with the
  pointer's hover.
- `app/Sources/AiTerm/Views/SidebarHeadings.swift` (modify): `ConnectionChip` asks for the on-the-line placement,
  widens its cap by `Space.tight`, and seeds its badge's hover from `SeededHover.tunnel`; `HeadingRow` draws the
  published chip over its whole content. `ConnectionChip` and `HeadingRow` doc comments.
- `app/Sources/AiTerm/Views/SidebarRows.swift` (modify): `SeededHover.tunnel`.
- `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` (modify): `sidebar-ssh-connections.png` seeds the hover on
  its open heading's failed `acc`, the one failed tunnel a fixture shows (the narrow fixture's sits behind `+4`), with
  a reason long enough to be cut at the heading's edge and pass over the Jira badge and +.
- `app/Tests/AiTermTests/` (create): a hosted sidebar pixel test for the chip.
- `app/Tests/AiTermUITests/HoverChipTests.swift` (modify): the new placement.
- `app/Sources/AiTermUI/README.md`, `docs/design/design-system.html` (modify): the `HoverChip`, `Badge` and
  `HeadingRow` entries describe the placement; the proposal comes off the Proposals tab and `No open proposals.`
  returns.

## Proof

- **Regression, hosted.** A pixel test on the real `SidebarView` in a hosted `List` (as `StatusLineSeamTests` and
  `SidebarRowGeometryTests` build theirs): a project with a failed tunnel under a divider, at all three interface
  sizes, captured with and without its tunnel's hover seeded. In a column where only the chip paints (seeded differs,
  unseeded is ground through the whole row band), the chip's painted extent is `Size.chip` tall, inside the heading's
  pill, and centred on the badge (the failed ring's amber in the unseeded capture gives the badge's centre). A second
  column, over the Jira badge, shows the chip's ground there and not the Jira mark: the chip paints over the later
  parts. On `main` the chip paints about half its height, above the pill: the test fails first.
- **Unit.** `HoverChipTests`: on the line, the view keeps its own size, the chip's vertical centre is the target's,
  its leading edge is the outset before the target's, and it paints over a later sibling of the target inside the
  drawing container, at every scale; raised placement unchanged.
- **Visible.** `scripts/snapshots.sh build/snapshots-before` on the base and `build/snapshots-after` on the branch,
  plus `AITERM_SNAPSHOT_HOSTED=1` captures of both, read and compared by the agent.
- **Gate.** `scripts/test.sh`, then the full-suite proof before merging (`docs/workflow/project.md`).

## To-dos

- [ ] `SeededHover.tunnel`, the badge's debug-only seeded hover, and the hosted test, failing
- [ ] The on-the-line placement (preference and container overlay) in `HoverChip.swift` and `Badge`, with
  `HoverChipTests`
- [ ] `ConnectionChip` uses it with the wider cap and `HeadingRow` draws it; the hosted test passes
- [ ] The snapshot fixture seeds the hover; before and after read, plain and hosted
- [ ] README and design-system Components synced, proposal removed; gate green
