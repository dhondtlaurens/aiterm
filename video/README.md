# AiTerm on film

The [80-second README tour](https://raw.githubusercontent.com/dhondtlaurens/aiterm/main/docs/tour.mp4)
follows a small astronomy project called `orbit`.
It opens on New Task. The project, conversations, usage readings and pull request are fixtures.

## Make a copy

Use a logged-in macOS 26 or newer desktop with Metal, the [pinned Swift toolchain](../.swift-version),
Python 3.11 or newer with NumPy, and FFmpeg with libx264 and ffprobe.

The film uses the Mac’s accent colour. The checked-in version uses blue. As in AiTerm, task rows show
the editor badge and line counts only when VS Code is installed. The terminal uses MesloLGS NF when
available and the system monospace font otherwise.

The `--github` export also needs FFmpeg’s animated AVIF muxer and Pillow with AVIF and WebP support.
The checked-in assets were rendered with FFmpeg 8.1.2 and Pillow 12.3.

From the repository root, an isolated Python environment can live under `build/`.

```sh
python3 -m venv build/video-env
export PYTHON="$PWD/build/video-env/bin/python"
"$PYTHON" -m pip install numpy 'pillow>=12'
scripts/render-video.sh --preview
```

| Command | Result |
| --- | --- |
| `scripts/render-video.sh` | `build/video/aiterm-showcase.mp4`, 1920 × 1080 at 60 fps |
| `scripts/render-video.sh --4k` | `build/video/aiterm-showcase-4k.mp4`, 3840 × 2160 at 60 fps |
| `scripts/render-video.sh --preview` | `build/video/aiterm-showcase-preview.mp4`, 960 × 540 |
| `scripts/render-video.sh --stills` | Selected frames in `build/video/stills/` |
| `scripts/render-video.sh --stills 0 337 2040` | Only those frames, numbered from zero |
| `scripts/render-video.sh --act 3` | `build/video/act-3.mp4`, with the corresponding audio |
| `scripts/render-video.sh --audio` | `music.wav`, `effects.wav` and `master.wav` in `build/video/audio/` |
| `scripts/render-video.sh --github` | HD master, compact `docs/tour.mp4`, `docs/tour.avif` and `docs/tour-still.webp` |

Add `--music path/to/track.wav` to replace the original score with a local track. The mixer keeps the
action sounds and trims or pads the track to picture length. Use material cleared for the intended release.

The project test suite doesn’t build the film. After changing the app’s views or the edit, run
`scripts/render-video.sh --stills` and check that the pointer, focus rings and lifted cards still line up
with their controls. Use `--act N` to check a transition in motion.

## Find a shot

| Act | Starts at | Subject |
| --- | ---: | --- |
| 0 | 0:00 | New Task and the branch name |
| 1 | 0:03.5 | Agent picker and prompt |
| 2 | 0:13.73 | Worktree and the agent in iTerm2 |
| 3 | 0:16 | A second task and two agents in separate tabs |
| 4 | 0:26.75 | Now, History and Timeline |
| 5 | 0:38 | A phase selection and the ASCII Moon |
| 6 | 0:46.25 | GitHub Signal and the matching pull request |
| 7 | 0:58.5 | Operator, a decision and both hemispheres |
| 8 | 1:13 | The two windows fold into the app icon |

## How it works

The build script stages this Swift package in `build/video/package/` with links to the checkout.
It uses [scripts/swift.sh](../scripts/swift.sh) to compile the app’s modules with their snapshot fixtures,
excluding the app entry point. The camera uses a private, temporary workspace. It needs no running
AiTerm, iTerm2, agent, account or remote checkout.

- [Artwork.swift](Sources/Artwork.swift) draws actual SwiftUI views at high resolution. For sheets with AppKit
  editors or menus, an invisible window renders the whole view at the camera’s pixel density.
- [Edit.swift](Sources/Edit.swift) sets the cuts, typing, pointer events and sounds. It exports the
  timing to `build/video/timeline.json`. Frame ranges include the first frame and exclude the end.
- [Stage.swift](Sources/Stage.swift) projects the layers. [The shaders](Shaders/) light the glass,
  set the Moon in individual letters and turn the two windows into physical sheets. The ending uses
  the [icon drawing](../docs/plans/2026-12-24-logo/icon.mjs) and lands on the app’s own icon.
- [Cover.swift](Sources/Cover.swift) makes a separate 18-second loop at 30 fps. The question in the
  Timeline becomes the prompt in the terminal. The two windows fold into the opening stack at the seam.
- [The score](audio/score.py) and [the effects](audio/effects.py) are generated at 48 kHz. Each
  source frame lasts 800 samples. The mix targets −15 LUFS with headroom for AAC.
- [render.py](render.py) checks the edit and pipes raw frames into FFmpeg. It verifies the streams,
  duration and chapters before replacing a movie. [publish.py](publish.py) prepares local files only.

## GitHub

The preview and text link use the raw file URL. GitHub can intercept relative `?raw=true` links and
show a file viewer error when someone clicks them in the README.
Browsers that support animated AVIF show a 1152 × 648 loop.
The fallback is a double-resolution still of the Timeline, also shown when the viewer prefers reduced motion.
The 1440 × 810 H.264 export runs at 30 fps and carries the same sRGB transfer curve as the app artwork.
Two-pass encoding keeps it within the [GitHub attachment limit](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/attaching-files).
To use GitHub’s inline video player, drag `docs/tour.mp4` into the GitHub Markdown editor and put the
returned attachment URL on a line of its own. The local renderer never posts or uploads a file.
