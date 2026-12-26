# README picture on a glass tray over a wallpaper

**Reviewers**: codex, agy

**Goal**: the README's first picture shows AiTerm and iTerm2 in a frosted glass tray, on original artwork in the mood of the macOS Sequoia wallpaper, with rounded corners and a fine light edge. The artwork is a fan of folded light, violet and blue with a mint source above the top edge, right of the middle; `backdrop.py` is the picked drawing itself.

## Approach
- The background, tray, edges and extra window shadow never change, so they are drawn once and committed as one backdrop image. No Apple artwork is in it.
- `ReadmeDesktop` lays the real sidebar and the drawn iTerm2 window over that backdrop. Releases keep redrawing the windows from the code, as now.
- The result becomes `docs/desktop.avif` instead of `docs/desktop.png`: 305 KB in the trial, against 565 KB today and about 1.5 MB as a PNG. Every release can commit a new one, so size adds up.
- macOS's own `sips` writes the AVIF, so a release needs no new tool. Two runs gave identical bytes, and text looked the same as in the PNG.

### Decided

- The maintainer picked "Glass" from five drawings, three by Opus 5.6 and two by Astra 6.3 (high): the others were the same artwork cropped as a desktop
  and inside a display bezel, and two of Astra's own backgrounds.
- Ruled out: the wallpaper itself (Apple's artwork, in a public repository), drawing the artwork in Swift at every release (it never changes),
  and a PNG (three times the size today's has).

## Files
- Create `docs/design/readme-backdrop/backdrop.py`: draws the backdrop (NumPy and Pillow, only needed to change the art).
- Create `docs/design/readme-backdrop/backdrop.webp`: its output, lossless, about 430 KB, committed once.
- Modify `app/Sources/AiTerm/Snapshots/ReadmeDesktop.swift`: backdrop behind the windows, new margins (118 × 108 pt); found next to the source file (`#filePath`), whatever folder the script is run from; stops with an error on stderr if it is missing or the wrong size. `gap` and `titleBar`, which the tour reads, stay as they are.
- Create `docs/desktop.avif`: the picture itself, drawn by `scripts/readme-picture.sh`.
- Modify `scripts/readme-picture.sh`: write and `--check` the AVIF.
- Modify `scripts/release.sh`: commit the new file name.
- Modify `README.md`: point to the AVIF; alt text and caption stay.
- Modify `scripts/test-test-history.sh`, `scripts/README.md`, `docs/testing.md`, `docs/workflow/release.md`: the new name.
- Delete `docs/desktop.png`; it stays in Git history.

## Proof
- `scripts/readme-picture.sh`, then `--check` passes; a missing backdrop makes it fail.
- Compare the result with the chosen example, at full size and at README width on GitHub's light and dark colours.
- The tour still compiles and draws a still (`scripts/render-video.sh --stills`): the gate never builds `video/`.
- The gate (`scripts/test.sh`) is green.

## To-dos
- [ ] Add the backdrop script and its image
- [ ] In one step: draw the windows over it in `ReadmeDesktop`, switch the scripts, README and docs to the AVIF, draw it, delete the PNG
- [ ] Prove it and run the gate
