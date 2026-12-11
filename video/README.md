# AiTerm Showcase Video

Programmatic 60 fps marketing and end-to-end feature showcase for AiTerm, built with Remotion
(React + TypeScript) and an original Python + FFmpeg audio synthesizer.

## Prerequisites

- **Node.js 20+** and `npm`
- **Python 3.11+** with **`numpy`** installed (`python3 -m pip install numpy`, or override `PYTHON=/path/to/python3`)
- **`ffmpeg`** on `PATH`

## Commands

Run from the repository root:

```sh
scripts/render-video.sh                     # Full 1080p @ 60 fps -> build/video/aiterm-showcase.mp4
scripts/render-video.sh --4k                # Full 4K @ 60 fps -> build/video/aiterm-showcase-4k.mp4
scripts/render-video.sh --preview           # Fast half-resolution draft
scripts/render-video.sh --act 0             # Render a single act clip -> build/video/act-0.mp4
scripts/render-video.sh --stills            # Key stills from all 8 acts -> build/video/stills/
scripts/render-video.sh --music track.wav   # Mix your own music bed with the frame-locked UI SFX
```

Interactive preview in Remotion Studio (from `video/`):

```sh
npm install
npm run sync-tokens
npm run export-timeline
npm run audio
npm run studio
```

## Design Fidelity

`scripts/sync-tokens.mjs` extracts literal hex colours, dark-mode `contrast(...)` sRGB inks,
aliases, opacity washes, sRGB composites, and macOS `.darkAqua` AppKit semantic colours from
`app/Sources/AiTermUI/Palette.swift`, metrics from `Metrics.swift` and `RingGeometry.swift`, all
brand path strings and multi-element SVGs (`piBadgeSVG`, `antigravitySVG`, `gitlabFourColourSVG`)
from `Logos.swift`, and optical `LogoFit` / `ShellPrompt` placement rules from
`app/Sources/AiTerm/Views/VendorMark.swift`.

## Licensing Note

AiTerm itself is licensed under GNU GPL v3.0. This standalone `video/` project depends on
**Remotion**, which is free for individuals and companies with up to 3 employees and requires a
commercial Remotion license for larger organizations (see Remotion's license). Rendered media in
`build/video/` is gitignored.
