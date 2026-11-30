# The shell mark becomes iTerm2's own

## Goal

The shell mark, `VendorMark(agent: .shell)`, is a white `>_` on a black disc. Every other mark in
the family is its vendor's own artwork, and `SettingsCard.swift` claims this one already is
iTerm2's, but iTerm2's icon is a green `$` beside a block cursor. Replace it with iTerm2's `$▌`,
drawn as close to the original as code allows, everywhere the shell mark is drawn: a shell-only
task's avatar, a shell job's line in the background card, the sidebar footer's fallback row and the
iTerm2 card in Settings (proposal "The shell mark becomes iTerm2's own", option B and "everywhere",
picked 30 Nov 2026).

## Approach

`VendorMark`'s `.shell` case draws the `$` and the cursor in SwiftUI on the family's black disc,
`Palette.markInk`. No artwork file and no traced outline: the person rejected a hand-traced SVG.

- **The `$`** is Menlo Bold's own glyph. Laid over iTerm2's 512 px `AppIcon.png`, Menlo Bold's `$`
  covers the original almost exactly (ink width ÷ height 0.50 against the original's 0.52), so it
  is the face the icon was drawn in. Menlo ships with macOS. The glyph is drawn from its outline
  (Core Text's glyph path) rather than as `Text`, so the mark is placed by its ink bounds, not by
  the font's line metrics. If the font cannot be created, the system monospaced bold `$` is used
  instead.
- **The cursor** is a rectangle as tall as the `$`'s ink, 0.18 × that height wide, 0.2 × that height
  to its right. Those are the icon's proportions: `$` 180 px tall, cursor 33 px wide and 36 px
  away.
- **Colours** come from `Palette`, as the design system requires. Two mark colours join `markInk`
  and `markPaper`, both sampled from the icon: the `$` `#1AC528`, the cursor `#0A7A13`. They are
  flat, with no bevel or gradient. The disc stays `markInk`; the icon's own ground, `#0B000C`, is
  indistinguishable from it at mark sizes.
- **Fit**: a new `LogoFit.iterm`. The `$▌` group sits in a square box that starts at 0.57 × the disc,
  centred. That is then measured on `marks.png` the way `LogoFit`'s comment describes: the family's
  roughly 18 % ink, centroid on the disc's centre, no pixel outside the disc. Containment wins over
  the ink target.
- `IntegrationMark(.iterm)` keeps drawing `VendorMark(agent: .shell)`. Its comment, which claimed
  the old glyph was iTerm2's icon, is now true and gets reworded.

## Files

- `app/Sources/AiTermUI/Palette.swift` (modify): the two iTerm2 greens under "vendor marks", each
  doc-commented as a brand mark colour, not a UI colour. `markPaper`'s comment stops listing the
  shell's logo among the white ones; `markInk`'s keeps the shell disc.
- `app/Sources/AiTerm/Views/VendorMark.swift` (modify): the new `.shell` case; a small private
  shape that draws Menlo Bold's `$` outline into a rect; `LogoFit.iterm` with its measured values in
  the comment; drop `promptGap` and `underscoreWeight`.
- `app/Sources/AiTerm/Views/SettingsCard.swift` (modify): reword the `.iterm` comment.
- `app/Tests/AiTermUITests/PaletteDistinctionTests.swift` (modify): add both greens to `colors`;
  `everyPaletteColourIsInTheManifest` fails on a member missing from it.
- `app/Tests/AiTermUITests/DesignRulesTests.swift` (modify): remove the chevron's `.font` exception
  for `VendorMark.swift`, which fails as stale once the chevron is gone. The new drawing needs none:
  it reads the glyph's outline at a fixed 1000 pt and scales it by its ink bounds, and the cursor's
  fractions are private static lets.
- `app/Tests/AiTermTests/ShellVendorMarkTests.swift` (create): a pixel test like
  `PiVendorMarkTests`. At 40 pt: inside the `$`'s stroke is bright green, inside the cursor is the
  darker green, and a point on the disc beside them is black.
- `docs/design/design-system.html` (modify): delete the proposal (its CSS and its section) and put
  back "No open proposals."; add the two greens to the Palette swatches; update `markPaper`'s and
  `markInk`'s usage lines and the `VendorMark` and `IntegrationMark` descriptions; re-crop its
  embedded native renders that show the shell mark from `AITERM_SNAPSHOT_HOSTED=1` captures; publish
  with the `design-system` skill.
- `app/Sources/AiTermUI/README.md` (modify): its colour rules name `itermPrompt`/`itermCursor`
  beside `markPaper`/`markInk` as the shell mark's colours.

## Proof

- `scripts/test.sh` passes, including the new pixel test. Before merging, a full run covers the
  branch as `docs/workflow/project.md` requires.
- `scripts/snapshots.sh build/snapshots-before` on `main` and `build/snapshots-after` on the branch.
  Compare `marks.png`, a sidebar with a shell-only task, the background card with a shell job and
  the Settings iTerm2 card by eye. Measure ink and centroid on `marks.png` and write the numbers
  into `LogoFit.iterm`'s comment.

## To-dos

- [x] The two greens in `Palette` and in `PaletteDistinctionTests`; the `VendorMark` shell case with
      the Menlo outline and cursor at 0.57, with the pixel test; `DesignRulesTests` exceptions
      removed; tests pass
- [x] Measure `LogoFit.iterm` on `marks.png` and adjust; comment fixes in `SettingsCard` and
      `Palette`
- [x] Snapshot before/after comparison
- [x] Design-system sync: remove the proposal, sync the page and README, publish
