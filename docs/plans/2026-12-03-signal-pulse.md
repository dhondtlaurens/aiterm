# A glow on the rings that wait on you

## Goal

The sidebar is getting busy: spinning arcs, turning dashes and grey idle rings share the trailing column
with the two marks that actually wait on you, amber *needs input* and blue *done*
(`TaskStatus.needsAttention`). Give those two a pulse so the eye finds them, and nothing else.

## Approach

Picked on the design page's Proposals tab (3 Dec 2026, "A pulse on the rings that wait on you"):
**C · Glow**, **A · One clock**, **A · Task and terminal rows**.

- A needs-input or done ring keeps its solid stroke; a soft glow in the ring's own ink (no new colour)
  swells and fades, period `Motion.beckon` (2 s), peak blur `RingGeometry.glowRadius(diameter)` (30 % of
  the mark's diameter, 3 pt at 10, so it scales with the interface as the stroke does).
- Amber and blue share the period and all glows beat in step: the glow is a Core Animation animation
  whose `beginTime` sits on media time's clock, the way `SpinningArcView`'s turn does. No `body` or main
  thread work per frame. The clock alignment is shared with the spinner rather than copied.
- Opt-in per call site: `StatusMark` gains `beckons` (default `false`), passed through
  `TaskRowMarkView`. Only the sidebar's task row, terminal row and the Operator's workload row
  (`SignalOperatorRow`) pass `true`. Count chips, the signal card, the Backpack checklist (whose done ring
  means "joined") and the signal trigger step stay still.
- The ring is drawn by the layer that carries the glow (a transparent stroke casts no shadow), so a
  beckoning mark in motion is an AppKit view like the spinner; outside motion it stays SwiftUI.
- Reduce Motion: the plain ring, no glow. Snapshots: the ring with the glow posed at its peak as a
  SwiftUI shadow (`ImageRenderer` cannot draw the AppKit view), as the spinner poses its arc, so captures
  show the glow and the hosted ones show whether a row clips it.
- A selected row keeps the glow, as it keeps every mark's colour. Rows never sit on the accent.

## Files

- **Modify** `app/Sources/AiTermUI/Metrics.swift`: `Motion.beckon` (the period, seconds). The existing
  `Motion.pulse` is the status line's wake and keeps its name.
- **Modify** `app/Sources/AiTermUI/RingGeometry.swift`: `glowRadius(_ diameter:)`.
- **Modify** `app/Sources/AiTerm/Views/StatusMark.swift`: `beckons`; the glowing ring view (layer-hosting,
  click-through, ring stroke inset by half a stroke like `strokeBorder`, shadow in the ring's ink,
  `shadowOpacity` animated on the media clock); the snapshot pose; the shared clock alignment.
- **Modify** `app/Sources/AiTerm/Views/SidebarRows.swift`: the terminal row's `StatusMark` and the task
  row's `TaskRowMarkView` beckon; `TaskRowMarkView` takes `beckons` (default `false`) for `.status` only.
- **Modify** `app/Sources/AiTerm/Views/Operators/SignalRows.swift`: the Operator workload row beckons.
- **Modify** `app/Tests/AiTermTests/StatusMarkTests.swift`: the mark's tests below.
- **Create** `app/Tests/AiTermTests/BeckoningRowTests.swift`: the placement and clipping tests below, in a hosted
  sidebar (added while building: they need a sidebar fixture of their own, not the mark's suite).
- **Modify** `app/Sources/AiTermUI/README.md`: the `StatusMark` paragraph (the glow, where it runs,
  Reduce Motion) and the Motion tokens.
- **Modify** `docs/design/design-system.html`: once shipped, delete the proposal and its `sp-` CSS
  (keep the generic `#proposals .option` card rules as kit), restore "No open proposals.", sync
  Foundations' Motion (`beckon`) and the `StatusMark` component line. Local only; publishing is a
  separate yes.

## Proof

- New tests in `StatusMarkTests`, failing before the change:
  - a beckoning needs-input or done mark in a window carries the glow animation, period `Motion.beckon`,
    on the media clock; two started apart are in phase;
  - its view is not updated per frame while it glows (a DEBUG counter, as `arcUpdates`);
  - idle, working, background and waiting never glow, beckoning or not; a mark not beckoning never glows;
  - done → working removes the glow, working → done adds it;
  - under Reduce Motion a beckoning mark is the plain ring with no glow view;
  - `isARingNotADisc` stays as it is, on a mark that does not beckon: at the test's 40 pt the posed
    glow (12 pt) spills inward past its quarter-diameter sample, so it is not asked to hold for one
    that does. A separate test on a beckoning mark in snapshot mode: the band is still the ring's ink
    all the way round, a pixel just outside the band carries the ink's tint (the glow is there), and
    the centre is darker than the band.
- The native glow is not clipped: snapshots swap it for the SwiftUI pose, so they cannot show this.
  A test hosts a task row in a window list, takes the native glow layer, removes its animation and
  sets its model `shadowOpacity` to the peak (captures draw model values, not animated ones, as
  `StatusMarkTests.drawnDirection` notes; the timing is the animation tests' job), then checks the
  pixels just outside the ring carry its tint. The view's capture does draw Core Animation shadows (with
  the opacity at 0 the test fails), so the structural fallback planned for the case it could not was not
  needed.
- A placement test hosting the sidebar: a task row's done mark and a terminal row's needs-input mark
  glow; a folded project's count chip does not. The signal card, the Backpack checklist and the signal
  trigger step pass no `beckons`, and the mark's suite proves a mark without it never glows.
- The glow's motion is read as its spread over most of a beat, not as two samples: the beat reverses,
  so two samples either side of its turn are equal. The hosted row suite is skipped on a Mac with the
  system's Reduce Motion on, which SwiftUI does not let a test override; the mark's suite covers it.
- Gate: `scripts/test.sh` before each commit; before merging, `test-history.py require-full` or a plain
  `scripts/test.sh all` on a clean tree.
- Visual: `scripts/snapshots.sh` into `build/snapshots-before` on `main` and `build/snapshots-after` on
  the branch, plain and `AITERM_SNAPSHOT_HOSTED=1`. Only captures drawing a needs-input or done row
  change; the posed glow is whole, not cut at the row's or the list's edge (this proves the list's
  clipping around the SwiftUI pose; the native view's own is the test above).
- Live: the motion itself is the maintainer's to look at in the running app (agents never run it).

## To-dos

- [x] `Motion.beckon`, `RingGeometry.glowRadius`, the glowing ring in `StatusMark` behind `beckons`, with
  the `StatusMarkTests` above; gate green.
- [x] Task, terminal and Operator rows beckon; the placement test; gate green.
- [x] Snapshots before/after compared, plain and hosted; only the expected captures differ, glow unclipped.
- [x] README and the design page synced locally; proposal removed.
