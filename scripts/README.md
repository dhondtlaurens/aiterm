# Repository scripts

Run commands from the repository root in a Git worktree. All Swift operations use `swift.sh` and
`.swift-version` (Swift 6.4). The test queue admits one `scripts/test.sh` at a time across
worktrees; builds outside it (`make-app.sh`, `snapshots.sh`, `run-dev.sh`) are not queued. Start long
checks in the background and follow their own logs.

## Build and inspect

```sh
scripts/make-app.sh
scripts/test-app-bundle.sh build/AiTerm.app
```

`make-app.sh` produces `build/AiTerm.app` without launching it: release executable, Info.plist,
icon, license, daemon package and delivery-check tool, pinned Python dependencies, the verified CLI
versions, `compat/capabilities.json`, status-line shims and PI extension. Integration code comes from this checkout. Bundled `PYTHONPATH` keeps
runtime packages out of the user's Python installation.

`build-app.sh [debug|release]` shares Swift build/log handling; it builds only product AiTerm.
Full logs stay in `build/swift-build-<configuration>.log`, with diagnostics printed on failure.
`test-app-bundle.sh` checks resources against source, pinned dependency versions and the strict code
signature without running the app. Both signing and verification must succeed.

| Override | Meaning |
| --- | --- |
| `SWIFT` | Complete Swift 6.4 toolchain executable; default `~/.swiftly/bin/swift`. A different major/minor is refused. |
| `PYTHON` | Python 3.11+ interpreter for vendoring/test setup, default `python3`. |
| `SIGN_IDENTITY` | Signing identity: `AiTerm Release` when available, otherwise ad-hoc (`-`). |
| `AITERM_RELEASE=1` | Release bundle. Otherwise Info.plist marks a DEV build and disables self-update. |

## Switch the running build

```sh
scripts/run-dev.sh
```

This builds a DEV app, normally quits the current AiTerm and opens the new bundle; a helper a
crash left behind is ended by the new app, which starts its own. Installed/development copies share
their identifier, workspace and per-user RPC/hook sockets. This is a live switch; do not use it while
another run must remain undisturbed. A stable signing identity preserves automation/Keychain grants
across rebuilds.

## Test

```sh
scripts/test.sh
scripts/test.sh all
scripts/test.sh daemon
scripts/test.sh swift -- --filter DesignRulesTests -j 2
```

The default selects affected tests since this branch left `main`, including commits and local/new
files. `test-select.sh` and `test-routes.tsv` explain the selection. Docs-only changes select none;
unknown paths or an unavailable base select everything. `AITERM_TEST_PATHS` supplies a
newline-separated override for routing checks. Arguments after `--` replace the selected Swift
filter, even when no Swift suite was selected; daemon does not accept Swift arguments.

`test-queue.py` provides machine-wide FIFO admission (`/tmp/aiterm-test.lock`, override
`AITERM_TEST_LOCK`). Kernel locks survive a killed supervisor in its live children; crashed waiters
release tickets. A queued run selects again after admission. Per-run metadata records the run's
own queue/result state; a missing completion never becomes success. Leave other runs alone.

Completed runs retain suite timings, failing test names, the tested commit and clean-tree state for
seven days in `<lock>.history.jsonl` (normally `/tmp/aiterm-test.lock.history.jsonl`). Gate duration
excludes queue wait. This runner-owned file is beside the activity records; their schema and
retention are unchanged. The supervisor inherits stdout and stderr directly; history reads the
Swift logs and a pytest finish report after the command exits. History I/O failures only warn and
never change the command's verdict or activity record. Release still requires a recorded full pass.

`test-history.py` writes that history, and `release.sh` asks it (`require-full`) for the full pass.
`test-queue.sh` is the sourced shim into `test-queue.py`. `test-swift-toolchain.sh` proves the pin and
runs the queue guard (`test-test-queue.sh`), the history guard (`test-test-history.sh`) and the build
and bundle checks in `scripts/fixtures/`.
`test-test-select.sh` guards fixture
readers and routing. `test.sh` creates `daemon/.venv` with the `dev` extra when needed, runs pytest,
then its own venv's mypy/ruff over implementation, tests and tools. `PYTEST` can override the pytest
executable; lint still uses the repository venv.

Swift Testing case parallelism defaults to four, honoring an explicit
`SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`. `-j` independently limits compiler jobs. A pass
requires completed host results and at least one matching test for a filter. Failed logs are kept;
`AITERM_TEST_LOGS_KEEP=0` discards them. New AiTerm preference domains fail the run; tests use
`ScratchDefaults`. The test-only window hook makes ordered windows transparent and click-through.
See [testing](../docs/testing.md) for coverage ownership and opt-in live boundaries.

## Agent compatibility

```sh
scripts/compat-check.sh               # claude,codex,agy,pi
scripts/compat-check.sh codex
scripts/compat-check.sh --redo claude # check Claude Code again, whatever passed before
scripts/compat-check.sh --fresh       # check every CLI again
scripts/compat-check.sh --judge-only  # judge the captures on disk: no update, capture or delivery check
```

Checks each selected CLI against its public latest release and updates it if needed, then captures
each CLI in fresh windows using the checked executables. Missing CLIs, lookup or update failures and
version mismatches stop before capture. Runs the delivery check for Claude Code, Codex and Antigravity, then the
contract suites (the Swift ones once per CLI), and ends with the capability matrix: each CLI's verdict on every
capability in `compat/capabilities.json`, failures first (`build/compat-check/matrix.json`). Each CLI whose row has
no failure is recorded in `compat/verified.json`, whatever the others did. It takes several minutes, opens iTerm2 windows and spends a little quota on
each CLI's cheapest model; never part of the gate. A capture or delivery check that passed is kept
in `build/compat-check/state.json` and not run again while the CLI's version and what AiTerm installs
or drives it with are unchanged, so a rerun after a failure checks only what failed; the contract
suites always run. `--judge-only` runs only the suites and the matrix over the captures on disk, and never
writes `compat/verified.json`: how an edited capture or a fixed reader is judged. It commits nothing. See
[testing](../docs/testing.md#agent-compatibility).

## Snapshots and README picture

```sh
scripts/snapshots.sh                         # build/snapshots
scripts/snapshots.sh build/my-snapshots
scripts/readme-picture.sh --check           # fails when docs/desktop.png differs
scripts/readme-picture.sh                    # update docs/desktop.png (release.sh does this)
```

Debug snapshot entry precedes live controller/workspace setup. Rendering uses fixtures, a fixed
clock and stationary working arcs. `snapshots.sh` builds the app product, then replaces only
PNG files at the output folder's top level; failed builds preserve previous images.

The README renderer draws the actual sidebar beside a fixture terminal, on
`docs/design/readme-backdrop/backdrop.webp`. `backdrop.py` beside it draws that file again, and is needed
only when the artwork or the windows' size changes. The hosted capture
requires a Retina main display. When `docs/desktop.png` is out of date `--check` exits 1; the next
`release.sh` redraws it. To capture native AppKit/selection materials:

```sh
AITERM_SNAPSHOT_HOSTED=1 AITERM_SNAPSHOT_NATIVE_CAPTURE=1 scripts/snapshots.sh build/native-dark
```

WindowServer capture requires screen-recording permission; view capture is the fallback and can
render native selection material differently. Neither mode proves VoiceOver or multi-display
behavior. The app is always dark.

`compare-drawing.py` lays such a capture over a picture of the drawing it follows, at the same size and content, and
says what is more than 1 pt off (Pillow and numpy):

```sh
scripts/compare-drawing.py build/native-dark/sidebar-native.png drawing.png --out build/off.png
```

## README film

```sh
scripts/render-video.sh                     # 1080p at 60 fps → build/video/aiterm-showcase.mp4
scripts/render-video.sh --4k                # 2160p at 60 fps → build/video/aiterm-showcase-4k.mp4
scripts/render-video.sh --preview           # 540p draft
scripts/render-video.sh --act 0             # New task → build/video/act-0.mp4
scripts/render-video.sh --stills            # Chapter stills → build/video/stills/
scripts/render-video.sh --stills 0 337      # Specific frame numbers
scripts/render-video.sh --audio             # Stereo stems and mix → build/video/audio/
scripts/render-video.sh --music track.wav   # Replace the score and keep the effects
scripts/render-video.sh --github            # HD master and README media under docs/
```

The renderer compiles the app’s SwiftUI views with inert fixtures, animates them in Metal and pipes frames to
FFmpeg. It runs on macOS with the pinned Swift toolchain, Python with NumPy and FFmpeg with libx264.
The README loop also needs Pillow. See [the film notes](../video/README.md) for setup and the chapter list.

## Release

```sh
scripts/make-dmg.sh build/AiTerm.app build/AiTerm-<version>.dmg
scripts/release.sh <version>
```

`make-dmg.sh` uses pinned `dmgbuild` in `build/.dmg-venv`, then verifies the image, mounted app,
version, signature and Applications link. Layout is in `dmg-settings.py`.

`release.sh` publishes externally: it requires clean pushed `main`, the expected GitHub origin,
logged-in `gh`, a newer version, the release certificate and Python 3.11+. It requires a recorded
green `scripts/test.sh all` for the current clean test inputs in the last seven days before contacting
external services. Only a plain `scripts/test.sh all` counts, with no `SWIFT`, `PYTEST`,
`PYTEST_ADDOPTS` or `AITERM_TEST_PATHS` override; the tree must be clean and `HEAD` unchanged
throughout. Proof follows equivalent committed contents in the same repository: a new merge commit
or changes selecting no tests reuse it. Unknown paths, changes to routing and selector errors
invalidate reuse; the latest full attempt across equivalent contents decides, including failures.
Before running another full suite, use the [read-only proof check](../docs/testing.md).
It redraws the README picture and commits and pushes it to `main` when changed; that picture-only
commit reuses the existing full pass at the second proof check.
It refuses a version older than the workspace format the built bundle saves
(`AiTerm --workspace-format`), and one that brings a new update script under any version but that
script's. It stamps the built bundle, creates/pushes the version tag, uploads the DMG to a draft, then
publishes. The development bundle marker is refused. Choosing the version and finishing an
interrupted release are in
[releasing](../docs/workflow/release.md). A build/test command never implies permission to release.
