# Brief, round three: C4's composition in your glass

The app icon of AiTerm is nearly chosen. The person picked the composition of **C4** (`refs/c4-large.png`, `refs/c4-rest.png`, source in `c4/`) and now asks you to apply **your glass style**, the one of your **A3** (`refs/a3-large.png`, `refs/a3-rest.png`, source in `a3/header.mjs`), to it. They will choose between C4 as it is and yours.

**Keep from C4, so the two can be compared on their glass alone:**
- The sunk composition: the pane large and in the middle of the tile (at 1024 it spans about x 324 to 708, y 244 to 732), standing on a top sheet that is whole at large sizes, the lower sheets cut by the tile's bottom edge, the air between the sheets.
- **The pane stands wholly on its sheet.** The person rejected an earlier version because the pane's front corner hung over the sheet's front right edge. Its whole foot, thickness included, lies inside the sheet at every size, with a visible strip of sheet in front of it. Check this at 1024, 256, 128 and 64; in your A3 the corner touches the edge, so don't take its placing over.
- The angle, the pane's proportions, where `>` and `_` stand on it, and roughly their size.
- **The cursor lit in the terminal's green** (`--green`, `--prompt`, `--cursor`), here as green glass, with its light falling on the sheet behind the pane.
- The movement, and the simplification per size: two sheets and no thin lines at 64 and 128, flat drawings at 32 and 16 with the sheet's edge along the bottom.

**Bring from A3:** the material. Clear, see-through smoked glass with real thickness, bright crisp rims and far edges, the milky `>` with its soft inner light and thin walls, its evenly weighted arms that point cleanly to the right, the light on the sheets, the contrast that holds at 64 px on both Docks. Make it at least as fine as A3; you may refine it further.

## Deliver `sunk.mjs`

Same shape as before: `{ name, idea, moves, motion, defs, draw(u, px = 1024), small(px) }`; `idea` and `moves` one plain, short sentence each, not in the first person. Import only `./frame.mjs`. `draw` is pure and continuous in `u` from 0 to 1.15, for every `px` from 64 to 1024.

The canvas is 1024 × 1024, the tile 100 to 924 (`SHAPE`), no shadow outside it. The app draws an orange DEV pill over y 780 to 985, x 225 to 800, and a red count on the top right corner: keep `>_` clear of both.
Elements: `g path circle ellipse line polyline polygon rect linearGradient radialGradient stop clipPath filter feGaussianBlur`, `style="mix-blend-mode:…"`. No masks, text, images, links. Colours: `var(--…)` from `VARS` in `frame.mjs`.

```
node tool.mjs sunk          rest-sunk.png: every size, both Docks, pill and count, beside today's icon
node tool.mjs sunk large    large-sunk.png: 1024
node tool.mjs sunk film     film-sunk.png: twelve moments
```

Look at the pictures after every change, the 64 and 128 px sizes first, then beside both references. Work only in this folder, use no network, start no other agents, don't change `frame.mjs` or `tool.mjs`.
Finish with a short note: what you brought over, and the weakest point.
