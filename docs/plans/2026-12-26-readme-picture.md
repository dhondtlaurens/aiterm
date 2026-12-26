# README picture on a glass tray over a wallpaper

**Reviewers**: codex, agy

**Goal**: the README's first picture shows AiTerm and iTerm2 in a frosted glass tray, on original artwork in the mood of the macOS Sequoia wallpaper, with rounded corners and a fine light edge. The artwork is a fan of folded light, violet and blue with a mint source above the top edge, right of the middle; `backdrop.py` is the picked drawing itself.

## Approach
- The background, tray, edges and extra window shadow never change, so they are drawn once and committed as one backdrop image. No Apple artwork is in it.
- `ReadmeDesktop` lays the real sidebar and the drawn iTerm2 window over that backdrop. Releases keep redrawing the windows from the code, as now.
- The result stays `docs/desktop.png`, about 1.6 MB against 565 KB before; releases need no new tool.

### Decided

- Ruled out: the wallpaper itself (Apple's artwork, in a public repository) and drawing the artwork in Swift at every release (it never changes).
- Ruled out for the file: AVIF, as macOS writes only tiled ones and Firefox shows those as a broken image (157 tried;
  bugzilla.mozilla.org 1696090), with no fallback inside `<picture>` either; and WebP, a fifth of the size, as every release would need `cwebp`.

## Files
- Create `docs/design/readme-backdrop/backdrop.py`: draws the backdrop (NumPy and Pillow, only needed to change the art).
- Create `docs/design/readme-backdrop/backdrop.webp`: its output, lossless, about 430 KB, committed once.
- Modify `app/Sources/AiTerm/Snapshots/ReadmeDesktop.swift`: backdrop behind the windows, new margins (118 × 108 pt); found next to the source file (`#filePath`), whatever folder the script is run from; stops with an error on stderr if it is missing or the wrong size. `gap` and `titleBar`, which the tour reads, stay as they are.
- Modify `docs/desktop.png`: drawn again by `scripts/readme-picture.sh`.
- Modify `scripts/readme-picture.sh` (its header comment) and `scripts/README.md`: name the backdrop.

## Proof
- `scripts/readme-picture.sh`, then `--check` passes; a missing backdrop makes it fail.
- Compare the result with the chosen example, at full size and at README width on GitHub's light and dark colours.
- The tour still compiles and draws a still (`scripts/render-video.sh --stills`): the gate never builds `video/`.
- The gate (`scripts/test.sh`) is green.

## To-dos
- [x] Add the backdrop script and its image
- [x] In one step: draw the windows over it in `ReadmeDesktop`, redraw `docs/desktop.png`
- [x] Prove it and run the gate
