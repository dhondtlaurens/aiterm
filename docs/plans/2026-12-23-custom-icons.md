# Glass signs on the stack

## Goal

The stack in a pane's header carries signs made for it, picked on 23 Dec 2026 from four rounds of drawings:

- every sign, agent and service is a small object of glass that lies flat while its sheet waits and assembles itself
  upwards as the sheet reaches the top;
- the header is taller and the stack larger, its lowest sheet sinking behind the header's rule ("Sunk").

The drawing is the reference for anything visual this plan does not spell out: `2026-12-23-custom-icons/round-4/`, whose
`sets/now.mjs` holds the 22 marks and `engine.mjs` the sheets. `build.py <file.html>` writes a page to look at.

## Approach

### The marks

- **Panes.** A mark is two to five panes of glass, back to front: flat outlines with a thickness, hinged on their foot.
  Smoked glass says where, milky glass says what, and a logo sits in a clear dark pane its colour tints.
- **One number.** A mark is a pure function of its turn: 0 lying one sheet down, 1 standing on top, up to 2 leaving. Panes
  swing up one after another, then the details finish: hands run round, ticks are drawn, dots swell, eyes open. For a mark Back is
  Continue reversed, and a move cut short carries on.
- **Agents** are heads. The Agents sign is three in different sizes; a chosen agent is its maker's pane with one head low
  before it. **Services** (Jira, GitLab, GitHub) drop into a dock, and light in their colour runs out over the sheet.
- **One centre, measured.** Position and size are worked out from the outlines, never placed by eye, so all marks share
  one centre and near enough one size.
- **The sheets are glass too**, so the next mark is seen lying under the top one.
- **Glass is a material of the design system.** `GlassMaterial` in `AiTermUI` holds its recipes: smoked, milky, clear and the sheet,
  each a face, rim, lip, back and shine, whose gradient stops are `Palette` tokens at a share. Views name a recipe and never
  derive a colour. `DesignRulesTests` names `GlassMaterial.swift` as the one home of derived colours, as it names `Palette.swift` for
  literal ones, and the README says why a material's stops live there.
- **A logo tints its pane**: Claude, Jira and GitLab with their `Brand` colour, Codex, PI and GitHub with `text`, since their
  logos are monochrome on a dark ground, and Antigravity with its blue, a new `Palette` token since its artwork has no `Brand`.

### Movement

- The sheets keep `Motion.turn`. The marks follow a slower spring of their own (`Motion.assemble`, response 0.92, damping
  0.76), so a mark is still finishing when its sheet has landed. Two springs on one step need two animated values, one
  inside the other; `StackGeometry` keeps placing sheets from the first.
- **One movement, no stop.** Every part reaches upright at the same turn, 1, while still moving, and passes it at that same
  speed: the spring's overshoot is the end of the rise. (The first drawing came to rest upright for up to 0.2 s and then
  swayed, which read as two movements.)
- A pane that opens shows its mark standing.
- A mark swapped while the step stays (another agent or source picked) cross-fades, as today and by the same means: a mark is a
  view of its own on its sheet, with its identity and an opacity transition on `Motion.settle`. SwiftUI then carries a swap
  during a swap on from what is seen. The turn is the sheet's, not the mark's, so a swap half way up carries on from there.
- Reduce Motion: sheets and marks are simply in their new places, a swap included. Nothing moves at rest.

### Drawing

- The views keep their order (ground, then each sheet with its mark, faded as one), but a sheet and a mark are each one
  `Canvas` drawn at the real size, instead of shapes drawn large and scaled down. Up to four marks of about fifteen paths
  change on every frame of a move; a sheet out of sight is not drawn, and nothing is drawn between moves.
- **A canvas clips at its edges**, which the views before did not. So the stack's views are as tall as the header and the drawing starts
  14 pt down in them: marks taller than the drawing's box, and a sheet leaving upwards, are cut only by the header itself. A sheet's own canvas
  is as tall as the drawing, whose dashed lines reach past the header and rise into it as the sheet leaves.
- Logos are the app's own (`VendorLogo`, `Icon`) through the mark's canvas's symbols, so Antigravity keeps its full colours and no
  logo is described twice. iTerm2's prompt works the same way should a shell ever stand there.

### The header

- One height for every pane, `Pane.header` 156. `headerLong` goes: with the taller header, what was picked in a form of many
  steps has its line anyway. A line that wraps still makes the header grow.
- The stack is 232 wide, 14 from the header's top, and the header clips what reaches past its rule.
- **Where it does not fit.** Only the steps of a form with more than three can reach it. Such a form has the large stack from
  the pane width at which New Signal's steps clear it (a named width in `Pane`, like `labelsBeside`, measured on its
  snapshot, not `columns`), and below that 132, the size every stack had before, which ends above the line of steps and so cannot touch them.
  The 92 goes. The title keeps clear of the stack that is drawn, not always of the large one.
- The cost is 32 pt of the form's height (16 for a long form). A pane takes the screen's height, so this only
  matters on a small screen, where the fields scroll as they do now.

### Ruled out

- SVG or image assets: they cannot assemble, and would hold the palette's colours a second time.
- Separate springs per pane: the stagger is inside one function of the turn, so Back stays exact.
- 196 pt of header with the whole stack in sight: the same marks for 40 pt more.

## Files

- `app/Sources/AiTerm/Views/StackGlass.swift` (create): outlines, a pane's pose at a turn, the measured placing, and drawing a mark.
- `app/Sources/AiTerm/Views/StackMarks.swift` (create): the 22 marks as data.
- `app/Sources/AiTerm/Views/PaneStack.swift` (modify): `StackSign` loses its line drawings, `StackGeometry` its mark opacity;
  the sheets become glass; canvases and two springs.
- `app/Sources/AiTerm/Views/PaneLayout.swift` (modify): the header's one height, the stack's place and size.
- `app/Sources/AiTermUI/GlassMaterial.swift` (create): the glass recipes.
- `app/Sources/AiTerm/Views/VendorMark.swift` (modify): each agent's light and logo size in glass, in the one switch that tells agents apart.
- `app/Sources/AiTermUI/Palette.swift` (modify): Antigravity's blue. `app/Tests/AiTermUITests/PaletteDistinctionTests.swift` (modify): its line.
- `app/Tests/AiTermUITests/DesignRulesTests.swift` (modify): the home of derived colours.
- `app/Sources/AiTermUI/Metrics.swift` (modify): `Pane.header`, `stack`, `stackSmall`, the stack's top and the width it needs beside
  many steps; `headerLong` goes; `Motion.assemble`.
- `app/Sources/AiTerm/Snapshots/` (modify): a sheet of all marks at rest at both sizes, and one of a mark's way up.
- `app/Tests/AiTermTests/StackGlassTests.swift` (create), `PaneStackTests.swift`, `PaneLayoutTests.swift` (modify).
- `app/Sources/AiTermUI/README.md`, `docs/design/ui-patterns.md` (modify): the header's sizes, what the stack draws, glass as a material.
- `docs/design/design-system.html` (modify): the proposal goes, "No open proposals." returns, header and stack entries synced.

- `app/Tests/AiTermTests/AgentBoundaryTests.swift` (modify): Antigravity's blue, once, in `VendorMark.swift`.
- `docs/plans/2026-12-23-custom-icons/round-1` to `round-4` (create): the drawings of each round with the page that showed them, kept as the
  record of what was compared. `round-4/sets/now.mjs` is the picked one; the others are not built from.

## Proof

- Tests that fail without the change:
  - every mark has panes, and its measured centre is the shared one, within half a point, standing;
  - every mark at rest and at its furthest lean stays inside the header, its 14 pt of headroom included; lying it stays on its sheet;
  - over the whole turn nothing jumps: outlines keep their number of points and move by small steps;
  - played on its spring, no part stands still or speeds up again between its fastest moment and passing upright;
  - past 1 the sway dies out, and a leaving mark keeps its shape;
  - every agent and service has the tint above; Reduce Motion gives neither spring nor cross-fade;
  - New Signal's steps and the stack never overlap, from 608 pt up, on both sides of the width where the large one starts;
  - the header is one height for three and for five steps, and still grows for a wrapping line.
- Snapshots before and after: each form's header, wide and at 608 pt, the marks sheet and the way up, read beside the drawing.
- Smoothness: time drawing the heaviest move (New Signal, a service leaving for agents, four sheets in sight, at 2x) over its frames; the budget is 4 ms a
  frame, half of one at 120 Hz. Over it, the blurs are the first to go.
- The gate, `scripts/test.sh`, green. How it feels in the running app is the maintainer's to see.

## To-dos

- [x] Before snapshots from the base.
- [x] Glass: the recipes, Antigravity's blue, the rules' tests.
- [x] Geometry: outlines, a pane's pose, the one movement, the measured centre, each with its test.
- [x] The marks as data, with a snapshot of all of them read beside the drawing.
- [x] The stack: glass sheets and marks on two springs, in the taller header with its headroom, in one step; the line signs go.
- [x] Forms with many steps: the width where the large stack starts, measured and tested.
- [x] Frame time measured; two quick swaps run.
- [x] After snapshots compared; README, patterns and the design page synced, the proposal removed.
- [x] The gate green.
