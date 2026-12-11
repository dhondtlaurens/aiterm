# AiTerm end-to-end marketing & feature showcase video

## Goal

Create a ~2:18 (138 s), 16:9 (1920×1080 @ 60 fps, with 4K export) marketing and end-to-end product
showcase video for AiTerm inside the `feat/promo-video` worktree. The video must look launch-grade
while explaining every AiTerm capability cleanly in a logical end-to-end order, using Apple/Linear-style
kinetic typography, animated native-fidelity AiTerm and iTerm2 UI, and a tempo-locked dark minimal
electronic soundtrack with crisp tactile UI sound effects—with no voiceover, so it works equally well
muted or with sound.

## Approach

Grilling settled five decisions:

- **Engine**: Remotion (React + TypeScript on headless Chromium) recreating AiTerm's exact dark UI and
  iTerm2 windows at 60 fps. HyperFrames (Apache 2.0, plain HTML/GSAP) and Motion Canvas (MIT, Canvas 2D)
  were evaluated and skipped because Remotion's React component architecture best reuses complex,
  stateful macOS UI components across 8 acts without duplicating markup or approximating native chrome.
  Remotion's commercial license tiers (free for individuals and teams of ≤3) will be documented in
  `video/README.md` since `aiterm` is public GPL-3.0.
- **Narration & audio**: No voiceover. Kinetic titles, concise feature callouts, and `Kbd` shortcut
  badges carry the explanation, paired with an original 112 BPM dark minimal electronic score and
  frame-accurate tactile UI sound effects synthesized deterministically in Python and mastered with
  FFmpeg to `-14 LUFS`, plus a `--music <file>` drop-in slot to swap in a custom track anytime.
- **Length & format**: ~2:18 (258 beats at 112 BPM ≈ 138.2 s = 8,293 frames @ 60 fps), 16:9 1920×1080 default with a `--4k`
  export flag.
- **Repo placement**: Source and audio scripts committed under `video/` in the `feat/promo-video`
  worktree; rendered `.mp4` masters and preview stills written to gitignored `build/video/`.
- **Public-repo hygiene**: Every workspace fixture in the video uses public-safe fictional names
  (`aiterm`, `acme`, `ML-412`, `WEB-221`, `!87`) per `AGENTS.md`.

### Visual & technical architecture

- **Complete fidelity sync from Swift**: `video/scripts/sync-tokens.mjs` syncs the entire visual spec
  from Swift into generated TypeScript modules under `video/src/design/`:
  - From `app/Sources/AiTermUI/Palette.swift`: literal hex values, dark-mode `contrast(...)` sRGB inks
    and hairlines, token aliases (`codeBackground`, `statusLine`, `done`, `idleRing`, etc.), explicit
    opacity washes (`selected`, `rowHover`, `operatorRow`, `statusChip*`), exact sRGB-composited solid
    colours (`selectedSolid`, `rowHoverSolid`, `operatorRowSolid`, `selectedOnSheetSolid`, etc.), and
    the macOS `.darkAqua` AppKit semantic system colours (`.controlAccentColor`, `.systemGreen`,
    `.systemOrange`, `.systemRed`, `.linkColor`, `.placeholderTextColor`) resolved via a one-shot
    Swift/AppKit probe on macOS so every semantic ring, selection, diff, and focus halo matches real
    macOS Dark Aqua.
  - From `app/Sources/AiTermUI/Metrics.swift` and `RingGeometry.swift`: spacing, radii, sizes,
    typography scales, ring stroke proportions (`15%`), glow radius, and motion timings.
  - From `app/Sources/AiTermUI/Logos.swift`: both the 24×24 single-colour brand path strings (`claude`,
    `openai`, `jira`, `gitlab`, `github`, `vscode`) AND the full multi-element SVG documents
    (`gitlabFourColourSVG` 24×24, `piBadgeSVG` 560×560, and `antigravitySVG` 180×180 with its alpha
    mask and Gaussian blur filters, with per-instance SVG ID scoping so multiple Antigravity icons
    on screen never collide).
  - From `app/Sources/AiTerm/Views/VendorMark.swift`: `LogoFit` scale and `(dx, dy)` optical offsets
    (`standard`, `pi`, `agy`, `jira`, `iterm`), disc backgrounds (`markPaper`/`markInk`/brand colour),
    and `ShellPrompt` (`$▌` proportions and iTerm2 green colours).
- **Single source of truth for timing & SFX**: `video/src/timeline.ts` defines the 112 BPM beat grid,
  exact frame ranges for all 8 acts, callout dwell budgets, and named SFX cue timestamps. Both Remotion
  scenes and the Python audio generator consume this manifest (exported to JSON) so every visual beat,
  transition, and sound effect is locked to the exact frame.
- **Cinematography**: A 2.5D virtual camera stage (`CameraStage`) provides spring-damped pan, zoom,
  subtle perspective depth, dark graphite ambient lighting, and native macOS window shadows, smoothly
  guiding attention from macro details (glowing beckon rings, marching status-line dots, floating cards)
  back to the full workspace desktop without obscuring focal UI with titles.

### 8-Act end-to-end storyboard (138 s @ 60 fps)

1. **Act 0 — Chaos to Calm (0:00–0:14)**: Overlapping generic terminals, buried prompts, and branch
   conflicts snap away into darkness as AiTerm's `#17181B` sidebar glides in beside a dark-matched
   iTerm2 window. Brand lockup: native macOS sidebar for real iTerm2 driving Claude Code, Codex,
   Antigravity, and PI.
2. **Act 1 — Organise Your Workspace (0:14–0:28)**: GitHub, GitLab, local repositories, and plain
   folders grouped under named dividers with Jira badges and collapsible project headings; one-click
   **SSH tunnel chips** transitioning from off → connecting dashed ring → green connected ring with
   hover chip; instant plain **New Terminal (`⌘T`)** without creating a worktree.
3. **Act 2 — Isolated Tasks & Multi-Agent Power (0:28–0:50)**: **New Task (`⌘N`)** stepped creation
   sheet (Jira/GitLab ticket picker, isolated Git worktree + `.worktreeinclude` copying `.env`,
   Agent/Model/Reasoning selection with per-session hooks, Prompt editor with live `/` skill and `@`
   file completions). Real iTerm2 window opens in its worktree streaming live agent output while the
   sidebar tracks live git diff (`+96 −31`). **`⌘T`** adds a second agent tab in the same worktree
   stacking multiple agent avatars (Claude Code + Codex + Antigravity + PI), followed by **background
   helper tabs** (`helper.openTab`) spawning trailing reviewer avatars silently.
4. **Act 3 — Attention Without Noise (0:50–1:05)**: Macro tour of **Status Marks** (idle ring, working
   arc, rotating 8-dash background ring, glowing amber needs-input ring, glowing unread-done ring,
   settled green check disc); keyboard-first navigation (`↑`/`↓` peeking windows without stealing focus,
   `↩` jumping in to type); **Focus View (`⌘F`)** collapsing quiet projects into status-count chips and
   **List View (`⌘L`)** unfolding everything cleanly.
5. **Act 4 — Reviews & Clean Lifecycle (1:05–1:19)**: **New Review (`⌘R`)** from a GitLab/GitHub MR/PR
   (reusing an existing task worktree or opening a review worktree), live review approval and
   thread-resolution corner checks (amber while open threads remain → green once resolved → merged
   joined-branches glyph); archiving a finished task from its **task menu → Archive** (removing its
   disk worktree while preserving its branch and conversations), then pressing **`⌘A`** outside text
   fields to open the searchable **Archive sheet** and **`⌘↩`** to restore the task and resume its
   conversations.
6. **Act 5 — Autonomous Scale: Signals, Operator & Oracle (1:19–1:54)**: **New Signal (`⌘S`)**
   contrasting **Project Signals** (starts a normal task for you) and **Operator Signals** (autonomous
   end-to-end execution); natural-language **Describe it → Write query** for Jira, GitLab, GitHub, and
   Cron schedules with live match preview and zero-token polling; enabling the optional **"Merge it
   when it's ready"** toggle alongside the **Done** trigger. Sidebar switches to the **Operator**
   section showing the Operator row with live decoding caption, autonomous agent selection balancing
   weekly usage with **Oracle** critique, the animated vertical **Status Line** (marching white dots on
   Operator act, upward wake pulse, amber question stretch) and corner **Signals disc / Signal Card**
   popover, and worker publishing guards (workers never merge directly). Next, a crisp **human control
   & intervention** beat shows how you stay in command: clicking the Operator row opens the **Operator
   chat** to answer an escalated question or steer work directly; the Operator heading menu offers
   **Pause Operator / Resume Operator** (`Operator · paused`, letting workers finish their turn and
   wait while project signals keep running); a driven task's menu offers **Take Over**, moving that
   task back under **Projects** as your own ordinary task while preserving its worktree, branch,
   conversations, and signals disc; and **`⇧⌘D`** opens the native **Review Decisions** panel (`Not
   Now`, `Decline`, explicit `Approve Once`) for gated Operator decisions. Finally, show the true
   merge-and-finish lifecycle: once the host confirms approvals, green checks, resolved threads, and
   pushed head and the **Oracle** gives explicit approval, AiTerm merges the request independently of
   the Done query, hands the stage back to the worker (`AiTerm merged !87 at …; carry on.`) for
   post-merge follow-up, and settles the task with a green finished disc once the **Done** trigger
   matches after that turn.
7. **Act 6 — Built for Real Workdays (1:54–2:08)**: **Sidebar Footer** telemetry (`#131416`) showing
   active tab context %, Mac CPU/RAM/Battery rings, and multi-agent weekly & 5h usage gauges plus the
   interactive **Usage Resets card**; **Backpack Mode (`⌘B`)** keeping agents working with the MacBook
   lid closed on a phone hotspot (10% battery cutoff and stop-when-done); safe **Quit (`⌘Q`)** leaving
   real iTerm2 windows and agents running untouched.
8. **Act 7 — Outro (2:08–2:18)**: Hero pull-back to the full AiTerm + iTerm2 desktop, vendor and code-host
   strip, open-source GPL-3.0 note, and `github.com/dhondtlaurens/aiterm` CTA.

### Repo hygiene

`scripts/test-routes.tsv` defaults unrouted paths to `everything`, so `video/*` and
`scripts/render-video.sh` must be routed to `none` and pinned in `scripts/test-test-select.sh` so
`scripts/test.sh` does not trigger full Swift/daemon rebuilds for video-only edits.

## Files

- `video/package.json`, `video/tsconfig.json`, `video/remotion.config.ts`, `video/README.md` (create):
  Remotion 4 TypeScript workspace, render/verify scripts, local Studio workflow, and Remotion licensing
  and custom-music notes.
- `video/scripts/sync-tokens.mjs` (create): Extracts literal hex, `contrast(...)` dark-mode sRGB,
  aliases, opacity washes, sRGB-composited solids, and `.darkAqua` AppKit semantic colours from
  `Palette.swift`; spacing, radii, typography, and ring metrics from `Metrics.swift` and
  `RingGeometry.swift`; both 24×24 path strings and full multi-element SVGs (`piBadgeSVG`,
  `antigravitySVG`, `gitlabFourColourSVG`) from `Logos.swift`; and `LogoFit` / `ShellPrompt` placement
  rules from `app/Sources/AiTerm/Views/VendorMark.swift`, failing loudly if any expected token drifts.
- `video/scripts/verify-timeline.mjs` (create): Validates act continuity (`0..8292`), beat alignment,
  SFX cue bounds, minimum readable on-screen dwell duration per kinetic title/callout, synced token
  completeness, and public-repo fixture hygiene (no forbidden strings).
- `video/src/timeline.ts` & `video/scripts/export-timeline.mjs` (create): Shared 112 BPM beat grid,
  8-act frame spans, callout timing table, and named SFX cue timestamps exported to JSON for the Python
  audio engine.
- `video/src/design/tokens.ts` & `video/src/design/logos.ts` (create, generated): Exact AiTerm design
  tokens, optical `LogoFit` placement rules, and complete vendor SVG artwork synced from Swift.
- `video/src/components/CameraStage.tsx`, `Cursor.tsx`, `MacWindow.tsx`, `Sidebar.tsx`, `SidebarRows.tsx`,
  `SidebarFooter.tsx`, `StatusMark.tsx`, `StatusLine.tsx`, `ITermWindow.tsx`, `SteppedSheet.tsx`,
  `DecisionPanel.tsx`, `FloatingCards.tsx`, `TitleOverlay.tsx`, `Kbd.tsx` (create): Reusable,
  pixel-accurate animated AiTerm and iTerm2 UI primitives, macOS cursor choreography, camera rig, and
  masked word-by-word kinetic title system (built incrementally as each act introduces them).
- `video/scripts/probe-targets.mjs` (create): Headless DOM bounding-box probe used to measure exact
  clickable button coordinates so cursor clicks align pixel-accurately.
- `video/src/scenes/Act0ChaosToCalm.tsx` … `Act7Outro.tsx`, `video/src/AiTermShowcase.tsx`,
  `video/src/Root.tsx` (create): The 8 choreographed E2E acts and master Remotion composition.
- `video/audio/generate.py` (create): Deterministic Python + FFmpeg synthesizer generating the 112 BPM
  dark minimal electronic score and frame-accurate UI SFX mix mastered to `-14 LUFS`, supporting an
  optional `--music <path>` override.
- `scripts/render-video.sh` (create): Single entry point supporting `--1080p` (default), `--4k`,
  `--preview`, `--stills`, `--act <n>` (single-act fast render during iteration), and `--music <file>`,
  outputting into gitignored `build/video/`.
- `.gitignore` (modify): Ignore `video/node_modules/` and temporary generated audio artifacts in
  `video/public/audio/`.
- `scripts/test-routes.tsv` & `scripts/test-test-select.sh` (modify): Route `video/*` and
  `scripts/render-video.sh` to `none` and add selector regression checks.
- `scripts/README.md` (modify): Document `scripts/render-video.sh`.

## Proof

- **Repo gate & routing tests**: `scripts/test.sh` passes from the worktree root (including
  `scripts/test-test-select.sh` verifying that `video/*` and `scripts/render-video.sh` select no
  Swift/daemon suites while leaving all existing routes intact), plus full-suite proof before merging
  per `docs/workflow/project.md`.
- **Token sync, TypeScript & timeline verification**: Running `npm run sync-tokens`, `npm run typecheck`,
  and `npm run verify` in `video/` exits 0, confirming generated tokens/SVGs/LogoFit rules match Swift,
  all act spans cover frames `0..8292` (258 beats at 112 BPM) with zero gaps or overlaps, every SFX cue lands within the
  composition, and every kinetic title/callout meets its minimum readable dwell duration.
- **Audio verification**: `ffprobe` on the generated audio track confirms stereo 48 kHz output matching
  the exact 138 s duration (±0.05 s), non-silent signal, and `-14 LUFS` target loudness (both default
  synthesized score and `--music` override path verified).
- **Visual still inspection**: `scripts/render-video.sh --stills` renders key frames across all 8 acts
  into `build/video/stills/`; every still is inspected against `docs/desktop.png` for colour fidelity
  (including AppKit semantics, composited surfaces, and multi-element Antigravity/PI/GitLab marks),
  typography legibility, and zero clipping or title/UI collisions.
- **Full-motion & audio playback acceptance**: Play the rendered `build/video/aiterm-showcase.mp4`
  end-to-end twice—once **muted** (verifying every feature explanation is self-explanatory, readable at
  natural speed, and transitions smoothly) and once **with sound** (verifying musical arc, beat-locked
  cuts, and crisp non-fatiguing SFX balance)—followed by a dedicated pacing/comprehension polish pass
  and final `ffprobe` check (`1920x1080`, `60 fps`, H.264 `yuv420p`, AAC 48 kHz, ~138 s).

## To-dos

- [x] **Slice 1 — Repo hygiene**: update `.gitignore`, `scripts/test-routes.tsv`,
  `scripts/test-test-select.sh`, and `scripts/README.md`; verify `scripts/test.sh` is green.
- [x] **Slice 2 — Vertical steel thread (Act 0 playable MP4)**: scaffold `video/`, `sync-tokens.mjs`
  (Palette + AppKit semantics + Metrics + full Logos + `VendorMark` LogoFit), `timeline.ts`,
  `verify-timeline.mjs`, baseline `video/audio/generate.py`, `scripts/render-video.sh`, and the minimal
  components for Act 0 (`CameraStage`, `MacWindow`, `Sidebar`, `ITermWindow`, `TitleOverlay`, `Kbd`);
  render and inspect a playable Act 0 clip with audio through `scripts/render-video.sh --act 0`.
- [x] **Slice 3 — Act 1 & Act 2 (Workspace, SSH, Tasks, Multi-Agent & Helpers)**: add `SidebarRows`,
  SSH tunnel chips, `SteppedSheet` (New Task with `/` and `@` completions), multi-agent avatar stacks,
  and helper-tab avatars; choreograph Acts 1–2 and render/inspect stills and act clips.
- [x] **Slice 4 — Act 3 & Act 4 (Status Marks, Focus View, Reviews & Archive)**: add `StatusMark`
  (idle, arc, 8-dash rotation, glowing beckon rings, settled check), keyboard peek/Focus View, New
  Review sheet + review badges, and task-menu Archive + `⌘A` Archive sheet + `⌘↩` Restore; choreograph
  Acts 3–4 and render/inspect stills and act clips.
- [x] **Slice 5 — Act 5 (Signals, Operator, Oracle, Status Line, Human Controls & Review Decisions)**: add
  `StatusLine` (marching exchange dots, wake pulse, amber question stretch), `FloatingCards` (Signal
  Card), New Signal sheet (Project vs Operator signals, Describe → Write query, Match preview, opt-in
  "Merge it when it's ready"), Operator chat steering, Operator heading **Pause/Resume Operator**,
  task-menu **Take Over** back to Projects, and `DecisionPanel` (`⇧⌘D` Approve Once / Decline / Not
  Now), showing host readiness + Oracle approval → AiTerm merge → worker carry-on → Done completion;
  render/inspect stills and clip.
- [x] **Slice 6 — Act 6 & Act 7 (Telemetry, Resets, Backpack Mode, Safe Quit & Outro)**: add
  `SidebarFooter` (System & Usage gauges, Backpack Mode) and `UsageResetsCard`; choreograph Acts 6–7
  and render/inspect stills and clips.
- [x] **Slice 7 — Full audio mastering, E2E render & playback polish**: complete the full 8-act 112 BPM
  score and frame-locked SFX in `video/audio/generate.py` (verifying both default and `--music`
  override), render full 1080p @ 60 fps `build/video/aiterm-showcase.mp4` and all-act stills, review
  full-duration playback both muted and with sound (plus user sign-off on pacing/comprehension), apply
  any timing/polish pass, and run final `scripts/test.sh`.
