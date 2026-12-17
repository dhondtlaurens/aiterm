# Scrub the Timeline, centre its bottom line and end the History rail

## Goal

Three tweaks to the background card, chosen on the local design proposals “Scrubbing the Timeline” and
“The History rail, drawn like the Operator's line” on 17 Dec 2026:

1. **Scrub the Timeline.** While the pointer is over the bars, a line follows it through every row and the axis
   shows the time under it. Hovering a name, bar or gap still updates the bottom line as today.
2. **Centre the bottom line (1A).** It sits 2 pt under its divider and 8 pt above the card's edge; centre it, and
   start its dotted symbol at the row names' edge instead of 4 pt in.
3. **End the History rail (3B), drawn like the Operator's line.** When the latest stop is open, the rail runs past
   it and ends beside an item with no mark. Branch into every line under an open stop, middle or last, and draw
   the rail as the Operator's status line is drawn, including its march.

## Approach

### 1. Scrub

`TaskLanes.Projection` gains the inverse of `position`: a plot x maps to a moment in a worked stretch, or to the
quiet stretch whose squeezed band holds it, clamped to the axis at both ends. `TimelinePlot` resolves a scrub
only over the lanes (`leading ≤ x`, `0 ≤ y < height`), so the row names and the axis row never show a line; in a
gap band it snaps to the band's centre, where the dotted line is. The existing `TimelineTrackingView` reports
both today's `Hit` and the scrub from one pointer location, so hit routing, pass-through clicks, help and the
`activeAlways` tracking stay as they are.

The view draws a `Hairline.thickness` line in `Palette.text` over the lanes' height at the scrub's x. On the axis
row it shows the time under the line in `Palette.text`, centred on it and kept inside the plot. So that time is
always in view, the axis row no longer scrolls: when the chart is taller than the card, only the lanes scroll, and
the axis, the divider and the bottom line stay under them (today the axis scrolls with the lanes and is out of
view whenever an upper lane is). Its text follows
the start label's day rules (time only within a day, weekday across days, `d MMM` from seven days); at the live
end it reads the end label (“now”, “Thu · now”) whenever the moment falls in the end's last half minute, so the plot's
last points reach it; in a gap it reads the gap's `HH:mm–HH:mm`, as the gap's detail
does. The start or end label hides while it would come within `Space.base` of the time, measured with the
scaled tabular help face the axis is drawn in (`Typography.help.tabular`). A gap under the line turns solid as it does on hover today.
The bottom line keeps showing today's details for the name, bar or gap under the pointer; between bars it keeps
the key. The scrub clears with the hover detail: on exit, scroll, data change, scale change, resize, tab switch
and dismissal. The fixed snapshot clock and the frozen end of a finished task are unchanged.

### 2. Bottom line (1A)

The divider sits `Space.tight` under the axis row with `Space.base` between it and the bottom line, matching the
card's `Space.base` padding under it. The key's dotted symbol drops its leading inset and keeps `Space.tight`
after it, so the key starts where a hover detail starts. That adds a fixed footer to the Timeline tab:
`Hairline.thickness + Space.base` (9 pt at the standard scale) beyond the row model. It is added the way
`tabsHeight` is, in `BackgroundCardView.height(card:tab:…)` and in the room `visibleRows` counts for the Timeline.

From three rows the Timeline draws as above: lanes scrolling, then the pinned axis, divider, bottom line and
footer. When only two rows fit (near the bottom of the sidebar, where the placement floor allows exactly two), it
keeps today's two-row layout and height: lanes and axis scroll together over the bottom line, with no footer, so
every hover detail stays and the placement floor, the crossing gap between ring and card and
`tabsHoldTheirTopWithoutKeepingEmptyRows` are unchanged. There the axis can be out of view, so the scrub's time
goes to the bottom line's trailing time whenever the pointer is over the lanes and no detail shows a time of its
own (between bars). The chrome's own sizing for a card without a presenter-given height (snapshots) and
`height(card:tab:…)` share one footer calculation.

The single-line empty state (“Nothing has run yet.”) has no divider and no footer.

### 3. History rail (3B)

A pure geometry step turns the drawn `TaskHistoryRow`s into strokes:

- The rail runs at the marks' column (`Size.vendorMark / 2`) from stop to stop, stopping `Space.hairline` clear of
  each mark: its own radius plus `Space.hairline` from its centre (`Size.statusStop / 2` for a moment's dot,
  `Size.statusMark / 2` for a ring or disc), plus half the stroke for its round end.
- Every item under an open stop gets a horizontal branch from the rail to `Space.hairline` short of its mark,
  which sits `Space.section` further in. Under a middle open stop the rail carries on to the next stop; under the
  latest open stop it ends in a `Radius.chip` elbow into its last item. A folded stop has no branches; the rail
  never runs past the last mark.
- Strokes take the Operator's line: `RingGeometry.strokeWidth(Size.trailingGlyph)`, round ends, `Palette.statusLine`
  at rest. The stretch from a stop down to a running item, along its branch, is dotted in `Palette.text`
  (`Space.hairline` on, `Space.tight` off) and marches down at `Motion.march`; to a waiting item it is
  `Palette.amber`, solid and still. The rail is split so every piece has one ink: a piece of the rail takes the
  strongest ink of the items it leads to, in the Operator's order (marching over amber over rest), so a dotted stretch never lies over grey.
- When the drawn rows begin with items (a snapshot draws only the last visible rows), the rail starts at the top
  edge.

The live rail is a layer-hosting view: a `CAShapeLayer` per stroke, passing every click through. It reuses the
Operator's march, extracted from `StatusLineView.march` into a shared helper so both start from the same media
time; the Operator's line behaves exactly as before. Snapshots draw the strokes still with SwiftUI paths, as
`StillStatusLine` does. Reduce Motion holds the dots still: the card lives in its own panel and hosting view, which
does not inherit the sidebar's `motionStill`, so the rail reads `accessibilityReduceMotion` as well as
`motionStill` itself.

Unchanged: recording, the daemon, saved data, the History rows, folding and clicks, VoiceOver, the Now tab, the
Operator's status line and the Signal contracts. Only existing `Palette`, `Metrics`, `Hairline`, `RingGeometry`
and `Motion` values are used.

## Files

- **modify** `app/Sources/AiTermCore/History/TaskLanes.swift`: `Projection`'s inverse (x → moment or gap).
- **modify** `app/Sources/AiTerm/Views/TaskTimelineView.swift`: the scrub in `TimelinePlot` and the tracker, the
  axis time and its text in `TimelineChart`, the cursor line, the footer spacing and the symbol's inset.
- **modify** `app/Sources/AiTerm/Views/BackgroundCard.swift`: the Timeline footer from three rows in `height` and
  `visibleRows`; the snapshot pointer.
- **modify** `app/Sources/AiTerm/Views/TaskHistoryView.swift`: the rail geometry, its live and still renderers,
  replacing the `borderStrong` hairline.
- **modify** `app/Sources/AiTerm/Views/StatusLine.swift`: extract the march into a shared helper; no change in
  behaviour.
- **modify** `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift`: Timeline captures with a seeded pointer
  (between bars, over a bar, in a gap) and a History capture with an open middle stop and a running job, at
  standard and extra-large scale.
- **modify** `app/Tests/AiTermCoreTests/TaskLanesTests.swift`, `app/Tests/AiTermTests/BackgroundCardTests.swift`,
  `app/Tests/AiTermTests/BackgroundCardPresentationTests.swift`, `app/Tests/AiTermTests/StatusLineViewTests.swift`: the
  tests below.
- **modify** `app/Sources/AiTermUI/README.md`: the `TaskHistoryLines` and `TaskTimelineView` lines, and the
  `BackgroundCardView` line for the Timeline's pinned axis, footer and two-row form.
- **modify** `docs/design/design-system.html`, through the design-system skill: delete both proposals, sync the
  background card's Components text to the Swift and replace its native History and Timeline captures with the new
  ones.

## Proof

- `TaskLanesTests`: the inverse round-trips with `position` inside worked stretches, returns the quiet stretch
  anywhere in its band, clamps before the start and past the end, and handles an entirely quiet axis (the linear
  full-width case), spans that sum past the width by a rounding error, and zero-width worked stretches (a quiet stretch leading from a start moment or trailing to
  now, and a single-instant axis) without dividing by zero.
- `BackgroundCardTests`:
  - no scrub over the names or the axis row; a scrub in a gap band snaps to its centre;
  - the axis time text: same day, across midnight, from seven days, the live end and a gap's range;
  - the Timeline's height includes the footer from three rows, in `height(card:tab:…)` and in the chrome's own
    sizing alike; with room for two rows only it is today's two-row height with no footer; the empty state has
    none; `tabsHoldTheirTopWithoutKeepingEmptyRows` passes unchanged;
  - in the two-row form, a row name, a bar and a gap still give their details (the hosted test below), and between
    bars the bottom line carries the scrub's time (the `timeline-dense-two-rows` capture);
  - room for three rows but not their footer gives the two-row form;
  - the axis time at the plot's last point reads the live end label, with the snapshot clock's minute-aligned end;
  - the rail geometry: with the latest stop open nothing is drawn past the last mark and the rail ends in an
    elbow into the last item; a middle open stop branches while the rail carries on to the next stop; a running
    item's stretch is dotted and a waiting item's amber, with no rest piece under either; a folded stop has no
    branches; rows that begin with items start the rail at the top; a moment's dot gets its own clearance;
    both scales.
- `BackgroundCardPresentationTests.timelineTracksTheVisiblePlotWithoutTakingClicks`, hosted: its two-row panel
  keeps today's layout, the bottom line and its details; a three-row panel sized with the footer keeps the axis and bottom line in
  view while the lanes scroll; synthetic pointer moves between blank positions move
  the scrub while the hit stays nil; the scrub clears on exit, scroll, data change and tab switch (a line held over the lanes before it); clicks still pass
  through. `StatusLineViewTests`: the hosted rail marches its running stretch and holds it still with motion held still.
- Snapshots: `scripts/snapshots.sh build/snapshots-before` on `main` and `build/snapshots-after` on the branch,
  read side by side: the existing Timeline and History captures (bottom line, symbol, rail) and the new scrub and
  branch captures.
- The gate: `scripts/test.sh`, and before merging a recent green full suite (`docs/workflow/project.md`).
- Live, for the maintainer: hover across a running task's Timeline while iTerm2 has focus; open an earlier stop in
  History while a job runs and watch its branch march.

## To-dos

- [x] Inverse projection in `TaskLanes.Projection`, with its tests.
- [x] Scrub in `TimelinePlot` and the tracker, the cursor line and the axis time, with their tests and the seeded
      Timeline snapshots.
- [x] Centred bottom line, flush key symbol, pinned axis, the Timeline footer and its two-row form in sizing,
      with tests and the hosted Timeline test updated.
- [x] Extract the Operator's march into a shared helper; the status line's tests stay green.
- [x] History rail geometry, live and still renderers reading Reduce Motion themselves, with tests and the
      History branch snapshot.
- [x] Snapshots before and after, read side by side.
- [x] README inventory lines; design-system page synced with both proposals removed and its captures replaced.
