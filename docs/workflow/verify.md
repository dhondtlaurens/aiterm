# Running and proving a change

## Setup

A new worktree needs nothing copied. `scripts/swift.sh` and `scripts/test.sh` use swiftly's Swift
6.4 from `.swift-version` (`~/.swiftly/bin/swift`; a different major or minor is refused), and the
first `scripts/test.sh` that tests the daemon creates `daemon/.venv` with the `dev` extra. Never call
`swift` directly. After a daemon dependency pin changes, an existing venv keeps the old library until
`daemon/.venv/bin/pip install -e 'daemon[dev]'` runs in it.

## Run

Agents never run the app. `scripts/run-dev.sh` quits the maintainer's installed AiTerm and opens
the development build in its place; the two share `state.json` and the helper's per-user RPC/hook sockets, so two never
run at once. A live check belongs to the maintainer: say what
to look at, and leave the switch to them.

Building without launching is fine: `scripts/make-app.sh` writes `build/AiTerm.app`, and
`scripts/test-app-bundle.sh build/AiTerm.app` checks its resources, pinned versions and signature.

## Prove locally

- **Behaviour**: a test that fails without the change. Iterate with
  `scripts/test.sh swift -- --filter <Suite>`, or `daemon/.venv/bin/pytest -k <expr>` from
  `daemon/`; finish with the gate. What belongs in which suite is in `docs/testing.md`.
- **Anything visible**: `scripts/snapshots.sh build/snapshots-before` on the base, the same into
  `build/snapshots-after` on the branch, then read both sets of PNGs yourself and compare. A visual
  check is never handed to the maintainer. Native AppKit materials need
  `AITERM_SNAPSHOT_HOSTED=1 AITERM_SNAPSHOT_NATIVE_CAPTURE=1` and screen-recording permission.
- **Anything drawn across list rows** (the Operator's status line, say): only hosted captures
  (`AITERM_SNAPSHOT_HOSTED=1`) and pixel tests in a hosted `List` prove it. The stacked snapshots draw
  rows without the list's 8 pt gaps, so a line can look whole there and break between real rows.
- **Packaging** (bundle, daemon vendoring, signing): `scripts/make-app.sh` then
  `scripts/test-app-bundle.sh build/AiTerm.app`.
- **Live boundaries** stay opt-in and out of the gate, run only when asked: `AITERMD_LIVE=1`
  (iTerm2 integration, needs iTerm2's Python API enabled), `AITERM_LIVE_OPERATOR=1` (spends quota),
  `AITERM_LIVE_ORACLE=1` (one Antigravity Oracle check through `OracleRunner`, signed in, spends quota), and `scripts/compat-check.sh`
  (updates the agent CLIs, opens iTerm2 windows, spends quota).

## Pitfalls

- agy's print mode cannot ask: a read it gates (a repository's `.git` files under the home folder,
  not under the temporary folder) is denied and the whole run cancelled, still exit 0 and status
  SUCCESS with `denied_actions`. A live agy test needs its repo outside the temporary folder.
- A visible test window is a bug: test windows are transparent and click-through. A new AiTerm
  preference domain fails the run; tests use `ScratchDefaults`.
- Wall-clock tests flake under load. Check `uptime` and rerun the test alone before blaming the
  change.
  The GitLab artwork in `marks.png` and the signal sheets comes out in two exact variants across
  captures of one commit; capture again before calling that a regression.
- Never block on `DispatchQueue.global()` or inside async tests: it starves the cooperative pool.
  Use a `Thread` and mark blocking suites `.blocking`. `DispatchQueue.main.async` never runs inside
  a main-actor test; use `RunLoop.main.perform`.
- Run `scripts/test.sh swift` and `scripts/compat-check.sh` from the repository root. From
  `daemon/`, the toolchain self-check (`scripts/fixtures/check-bundle-verifier.sh`) imports the
  real `aitermd` instead of its stub and fails, so no Swift test runs: the capability matrix reports
  `Incomplete: the <agent> Swift contract run wrote no results` and leaves its Swift cells `untested`.
- `#require` nested inside `#require` fails the whole test target's build.
- Plain `scripts/snapshots.sh` captures draw every text field as a yellow stand-in: a field's value,
  placeholder or disabled state is judged only in `AITERM_SNAPSHOT_HOSTED=1` captures.
- Pixel diffs compare RGB, not RGBA: `getbbox()` on RGBA checks alpha only.
- An `@Observable` write of an equal value does not notify. ⌘A cannot be a View-menu key, and an
  `NSAlert` modal inside a key handler is not allowed.
- A CLI driven in a pty of your own (the capture's `programStatus` turn) needs `PWD` set to the
  folder as it was opened (`/var`, not `/private/var`), and its pty read until it has exited: a
  TUI's exit output, unread, holds its exit for good.
- Antigravity keeps a trust prompt's answer in the person's own `settings.json`
  (`trustedWorkspaces`). A capture trusts its folder through the run's `--settings` alone and never
  answers one; check the real settings before and after a live run.
- Probing Claude Code: launch flags (`--model`, `--effort`), or a scratch `CLAUDE_CONFIG_DIR` with
  an empty `CLAUDE_SECURESTORAGE_CONFIG_DIR=` to keep the login, as
  `daemon/tools/delivery_check.py` does. `codex exec` waits on stdin forever: add `< /dev/null`.
- An agent in a tab AiTerm launched inherits `AITERM_SESSION_BUNDLE=1`, under which the hook client
  and the PI extension stand down: 17 daemon tests (`test_helper_receiver_trust.py`,
  `test_pi_extension.py`) then see no posts. Run `env -u AITERM_SESSION_BUNDLE scripts/test.sh`.
- An agent shell in a non-foreground tty process group can stop `StatusLineShimTests`'s `zsh -f`
  background subshell with `SIGTTOU` until its 5 s timeout kills it; start `scripts/test.sh` with
  `start_new_session=True` when running from such a shell.
