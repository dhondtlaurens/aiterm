# 6. Per-session bundles

Input: [per-session bundles research](../../research/2026-12-08-per-session-bundles.md) (adopted
with this plan, force-added past the `docs/research/` ignore rule).

## Goal

- Every AiTerm-launched task, review, tab, resume, and guarded worker carries its harness's adapter
  per session — Claude `--plugin-dir` + `--settings`, Antigravity `--add-dir` + one merged
  `--settings`, Codex `-c hooks.*` + `-c mcp_servers.aiterm_hooks`, Pi `-e` — so launching from
  AiTerm needs no global CLI config edit.
- Global driver installation stays in Settings › Agents as an opt-in fallback for hand-started tabs
  (step 3's `OSC 7501` shadow has ~22 hours of Claude/Antigravity data so far and has not retired
  any source yet).
- Launches compose cleanly with a user's own hooks, plugins, and status line without clobbering
  them, compose with `WorkerGuardLaunch`'s existing shims, and keep single-delivery reporting when
  a global driver is also installed (including `.current` global Codex drivers and legacy schema-8
  Pi installs).
- `SignalReadiness`, `SignalWorkerIO`, `TaskLauncher.openUnattended`, and the usage footer no longer
  warn or block on a missing global driver when per-session bundles are available, while enforcing
  Codex's live session-hook trust before every unattended Codex launch (both Operator workers and
  project-signal pickups) whenever session hooks are injected. Settings › Agents UI, copy,
  `HarnessDiagnostics`, `upgradeNotice`, and all snapshots remain unchanged.
- `compat_capture.py` switches to launch-injected per-session bundles while keeping optional global
  driver templates tested alongside the new per-session templates.

## Approach

### Decided while grilling

- **Consolidate around one `SessionBundle` mechanism across all four harnesses, with clean upgrade
  coexistence.** Every interactive launch goes through one neutral `SessionBundleProvider` and one
  shared `AITERM_SESSION_BUNDLE=1` duplicate-suppression contract:
  - Claude, Antigravity, and schema-9 Pi always inject their per-session bundle and export
    `AITERM_SESSION_BUNDLE=1`.
  - **Codex coexistence with a `.current` global driver:** because Codex is the only harness that
    gates caller-supplied `-c` hooks on interactive hash trust, when `~/.codex/config.toml` already
    has a `.current` global Codex driver (`CodexDriver.probe().state == .current`), `CodexHarness`
    skips injecting redundant `-c` hooks so existing Codex users and enabled signals upgrade with
    zero surprise trust prompt, zero first-session double-firing, and no launch-time
    `codex app-server` spawn. Whenever the global Codex driver is missing or outdated, `CodexHarness`
    injects its stable per-session wrapper (`sessions/codex-launch.sh`) with
    `AITERM_SESSION_BUNDLE=1`.
  - **Pi legacy schema-8 coexistence:** because `PiDriver` copies the extension into
    `~/.pi/agent/extensions/aiterm-status.ts`, an un-repaired schema-8 global copy on disk does not
    check `AITERM_SESSION_BUNDLE`. At launch preparation, `PiHarness` inspects that file read-only:
    if it is a legacy owned copy (schema < 9) already targeting the current `HookEndpoint`,
    `PiHarness` skips injecting `-e` so the existing global extension preserves single-queue
    ordering without double-posting. Bumping `PiDriver.schemaVersion` from `8` to `9` surfaces the
    existing `upgradeNotice` banner once; once repaired (or absent), launches inject `-e` and the
    schema-9 global copy yields cleanly via `AITERM_SESSION_BUNDLE=1`.
- **Duplicate suppression per transport:**
  - `hooks/aiterm-hook.sh` accepts an optional fourth argument `session`; when
    `AITERM_SESSION_BUNDLE=1` and the fourth argument is not `session`, it exits 0 silently so any
    globally-installed command hook yields to the session-injected hook without editing global
    config.
  - **Older-bundle global hook coexistence (e.g. dev build beside an older installed release):**
    `ClaudeDriver` and `AgyDriver` accept a runnable `aiterm-hook.sh` from another installed bundle
    (`HookClientRuntime.installedCommand`). A shared check in `SessionBundle.swift` inspects the
    installed global hook script's header when a global driver is `.current`: if that script is from
    an older bundle that does not yet check `AITERM_SESSION_BUNDLE` (whereas this build's updated
    `aiterm-hook.sh` carries `# AiTerm hook command schema: 2` while `HookClientRuntime.isUsable`
    continues to accept schemas 1 and 2 so no Repair banner fires), the adapter skips injecting
    redundant session hooks (since the `.current` global driver already reports to the same
    `HookEndpoint`), preventing duplicate delivery across separate old/new bundles.
  - `daemon/aitermd/hook_client.py` (in `mcp` mode) inspects `tools/call` requests on `/mcp`
    neutrally (no agent or event names added to `hook_client.py`, keeping `test_agent_boundary.py`
    unchanged). Because Codex filters MCP server environments to names listed in `env_vars`
    (`docs/research/2026-12-05-harness-touchpoints.md:182-184`), Codex's session
    `-c mcp_servers.aiterm_hooks` override explicitly includes
    `env_vars = ["ITERM_SESSION_ID", "AITERM_SESSION_BUNDLE"]` (accepted cleanly by `config/read` in
    our 2026-12-08 probe, and pinned by `test_hook_client.py` reading `env_vars` from
    `codex-session-flags.json`):
    - When `AITERM_SESSION_BUNDLE=1` and `params.arguments` does **not** carry
      `"_aiterm_session_bundle": "1"`, `hook_client.py` does not forward the call to the daemon and
      **replies locally immediately** with a valid MCP `tools/call` success JSON-RPC result
      (`content: [{"type": "text", "text": "{}"}]`, `isError: false`), so Codex never stalls for its
      5-second hook timeout or reports a hook failure (e.g. when an outdated global `Stop` hook sits
      beside the session hooks).
    - When `params.arguments` carries `"_aiterm_session_bundle": "1"`, `hook_client.py` strips that
      marker and re-encodes **only** lines carrying the marker before forwarding, so the daemon
      receives an equivalent JSON payload after parse while non-marked lines stay forwarded raw.
    - Non-`tools/call` MCP traffic (`initialize`, `tools/list`, notifications) passes through
      untouched.
  - `hooks/pi-aiterm-status.ts` bumps its schema from `8` to `9` and adds a compile-time
    placeholder `__AITERM_SESSION_BUNDLE__` (`false` in `PiDriver`'s global install, `true` in
    `PiHarness`'s per-session copy): a schema-9 global copy returns without registering handlers
    when `process.env.AITERM_SESSION_BUNDLE === "1"` (and remains safe across in-process Pi
    `/reload` reloads), while the session copy always registers.
- **Codex hook trust without `--dangerously-bypass-hook-trust`.**
  - Our probe on Codex `0.174.0` confirmed that `-c hooks.<Event>=[...]` layers cleanly beside user
    `[[hooks.*]]` in `~/.codex/config.toml` (never clobbering them) under `/<session-flags>/config.toml`,
    `-c mcp_servers.aiterm_hooks={...}` cleanly replaces a global `[mcp_servers.aiterm_hooks]`
    table for the session, and trusting once (*"Hooks need review → 2. Trust all and continue"*)
    writes SHA-256 hashes under `[hooks.state."/<session-flags>/config.toml:<event>:0:0"]` that
    persist across every worktree and repository.
  - AiTerm never passes `--dangerously-bypass-hook-trust` (which would also bypass trust for
    untrusted project hooks in cloned repositories, including read-only review tabs).
  - Session-injected Codex hooks use stable bundled paths (never per-task random folders) so the
    hashes stay constant across launches and worktrees.
  - **Live trust verification via `CodexAppServer` (`hooks/list`), cached and fail-closed:**
    - Checking only key presence in `[hooks.state]` would miss stale hashes (dev build vs
      `/Applications/AiTerm.app`, moved bundle, or changed hook arguments). Instead,
      `CodexAppServer` gains `readHooksList` (reusing its short-lived stdio JSON-RPC pattern from
      `readRateLimits`, passing the exact generated `-c` flags to `codex app-server`) and checks
      that all six `source == "sessionFlags"` hooks report `trustStatus == "trusted"`.
    - Results are cached off the main actor by `(codexBinaryStamp, flagsDigest, config.toml Stamp)`
      so repeated checks cost zero subprocesses and automatically invalidate when Codex writes
      `[hooks.state]` into `~/.codex/config.toml` or when the `codex` binary updates in place.
    - When `CodexDriver.probe().state == .current`, Codex uses its already-current global driver
      and `sessionBundleUnreadyReason` returns `nil` without spawning `codex app-server`.
    - When Codex uses session hooks (global driver not `.current`), if any of the six session hooks
      is untrusted or `modified`, `sessionBundleUnreadyReason` returns `"Session hooks need review.
      Launch a Codex task once and choose “Trust all and continue”."`; if `readHooksList` fails or
      times out, it fails closed with `"Could not check session hook trust. Launch a Codex task once
      and choose “Trust all and continue”."`.
- **Settings › Agents, `SignalReadiness`, `SignalWorkerIO`, `upgradeNotice`, and footer.**
  - Settings › Agents UI, copy, `HarnessDiagnostics`, `upgradeNotice`, and every snapshot stay
    byte-identical in step 6 (any Settings card redesign waits for a design-system proposal after
    step 3c settles whether global drivers remain).
  - `AgentIntegrations.readStatusLine()` reports a status-line feed as available when either the
    global shim is installed OR the harness's bundled status-line shim is present and runnable
    (`resources.installationAllowed` and `HookClientRuntime.currentStatusLine`), so the usage footer
    stops showing amber `"Usage disconnected"` without a global install while still warning if a
    translocated or damaged bundle leaves no runnable shim.
  - **Readiness enforced in the Signal sheet AND before every unattended launch (Operator workers
    and project-signal pickups):**
    - `AppController.checkSignalReadiness()` runs each worker harness's `sessionBundleUnreadyReason`
      probe off the main actor alongside `harness.load(workers)` and `messaging.watch()`, publishing
      observable `sessionBundleIssues: [AgentKind: String]` on `AgentIntegrations` (refreshed
      whenever `checkSignalReadiness()` runs, including reopening the Signal sheet,
      `SignalSheet.swift:28`; zero main-actor I/O).
    - `SignalReadiness.of(...)` checks `sessionBundleIssues[agent]` for **every** installed worker
      agent (regardless of `integrationState`), surfaces any issue in Settings card voice
      (`"<Agent>: <reason>"`), and treats `integrationState == .missing` as ready when the session
      bundle has no issue. Outdated, invalid, unreadable, foreign, or resource-unavailable states
      still warn.
    - Both `SignalWorkerIO` (Operator workers, right beside `checkDelivery(for:agent:)`) and
      `TaskLauncher.openUnattended` (project-signal pickups) run the same
      `sessionBundleUnreadyReason` check off `@MainActor` before launching, throwing
      `ActionUnavailable` with that actionable sentence (which `ProjectSignals` already backs off on
      and reports at `ProjectSignals.swift:615-617`) so neither an existing Operator signal nor a
      project signal ever launches an unattended Codex session into *"Hooks need review"*. This
      guard lands in slice `6c` alongside unattended bundle injection.
  - `upgradeNotice` (`HarnessResources.requiringRepair`) already flags only `.outdated` and
    `.invalidOwned` (never `.missing`). Bumping Pi's schema from `8` to `9` in `6a` surfaces this
    banner once for Pi users with an existing global extension, inviting them to click Repair.
- **Compat templates, capture, and manifest.**
  - `compat/drivers/` keeps the four global driver templates (`claude-settings.json`,
    `codex-hooks.toml`, `agy-hooks.json`, `agy-worker-hooks.json`) and adds the per-session bundle
    templates (`claude-session-plugin.json`, `codex-session-flags.json`, `agy-session-hooks.json`),
    with `CompatContractTests` pinning both and verifying all new flags (`--plugin-dir`,
    `--settings`, `--add-dir`, `-c`, `-e`) against the captured `help.txt` files.
  - `daemon/tools/compat_capture.py` switches all four captures (`capture_claude`, `capture_codex`,
    `capture_agy`, `capture_pi`) to launch-injected per-session bundles.
  - `compat/capabilities.json` updates `via` descriptions on `launch.*` / `driver.*` and maps any
    new `CompatContractTests` tests in `swiftTests`, leaving every capability id and support tier
    unchanged.
  - Proof in this branch uses `--judge-only` plus unit/real-adapter tests; any live
    `scripts/compat-check.sh` capture is only run on the maintainer's explicit yes.

### Defaults chosen without asking

- **No saved workspace (`state.json`) change.** Audited `Models.swift` and `SignalSavedFormatTests`:
  per-session bundles are launch-time artifacts under Application Support, not saved workspace
  state. Workspace format `3.7.0` is untouched and no update script is added.
- **All bundle preparation runs off `@MainActor`.** Every file write under `sessions/` and every
  `CodexAppServer.readHooksList` call runs through `BackgroundWork.run` (`TaskWorkflow` on the
  repository lane, `TaskLauncher` for resumed conversations, `SignalWorkerIO` for workers, and
  `AppController.checkSignalReadiness()` for readiness). `TaskItem.resumeCommands` stays pure and
  synchronous with no I/O.
- **Per-session artifact layout (`AiTermPaths.sessionsDirectory(home:)`).** Private `0700`
  directories and `0600` files (`PrivateFile`) under `~/Library/Application Support/AiTerm/sessions/`:
  - `sessions/claude-plugin/` (`.claude-plugin/plugin.json`, `hooks/hooks.json`),
    `sessions/claude-settings.json`, `sessions/claude-statusline-original.cmd`;
  - `sessions/agy/.agents/hooks.json`, `sessions/agy-settings.json`,
    `sessions/agy-review-settings.json`, `sessions/agy-statusline-original.cmd`;
  - `sessions/pi/aiterm-status.ts`;
  - `sessions/codex-launch.sh`: one stable `0700` helper script
    (`AITERM_SESSION_BUNDLE=1 codex -c ... "$@"`) rather than per-launch `<uuid>.sh` files, so shell
    up-arrow history keeps working and no cleanup sweep is needed.
- **Inline launch for Claude, Antigravity, and Pi; stable sourced wrapper for Codex only.**
  - Claude, Antigravity, and Pi commands stay well under `AgentCommand.inlineLimit` (1,000 bytes;
    macOS `MAX_CANON` is 1,024 bytes), so they run inline as
    `AITERM_SESSION_BUNDLE=1 [AITERM_STATUSLINE_ORIGINAL_FILE=...] <cli> <session-flags> ...`,
    preserving shell aliases, functions, and direct CLI invocation in shell history (and relying on
    `AgentCommand.build`'s existing `.aiterm/<promptFile>` mechanism whenever a long prompt pushes
    past `inlineLimit`).
  - Codex's six `-c hooks.*` flags plus `-c mcp_servers.aiterm_hooks` exceed 1,000 bytes, so Codex
    runs via `. '<sessions/codex-launch.sh>' <args...>` (verified: `codex -c ... resume <id>`
    works for resumes as well as tasks and reviews). Sourcing the helper preserves interactive shell
    aliases and functions for `codex`, scopes `AITERM_SESSION_BUNDLE=1` strictly to that command,
    and keeps `codex` as the direct foreground child of the tab's shell.
  - Guarded worker launches (`WorkerGuardLaunch`) compose the session bundle's env and flags inside
    their existing `launch-<agent>.sh` without double-wrapping.
- **Shared read-only user `statusLine` helper for Claude and Antigravity.**
  - One shared helper in `SessionBundle.swift` handles reading the user's existing `statusLine`
    object read-only (Claude via `ClaudeConfig`, Antigravity via `~/.gemini/antigravity-cli/settings.json`),
    writing `sessions/<agent>-statusline-original.cmd`, and constructing the session `statusLine`
    settings dictionary:
    - Foreign `statusLine.command` (not AiTerm's shim): written to `sessions/<agent>-statusline-original.cmd`,
      `AITERM_STATUSLINE_ORIGINAL_FILE` exported, non-command keys (`padding`, `stack_with_default`,
      etc.) preserved.
    - No foreign `statusLine` (missing, empty, or disabled): empty file written and
      `AITERM_STATUSLINE_ORIGINAL_FILE` pointed to it so the shim never falls back to a stale global
      `$SUPPORT/statusline-original*.cmd` (for Antigravity, `stack_with_default: true` is set when
      unset, matching `AgyStatusLine.merge`).
    - Already points to AiTerm's global shim: `AITERM_STATUSLINE_ORIGINAL_FILE` left unset so the
      shim uses `$SUPPORT/statusline-original*.cmd` and never recurses onto itself.
  - Both status-line shims validate `AITERM_STATUSLINE_ORIGINAL_FILE` via `zstat -L` (must be an
    owner-matched regular file under `$SUPPORT/sessions/` with no symlinks and private directory
    permissions) before reading it.
- **Single merged `--settings` for Antigravity.** Because the probe confirmed Antigravity's
  `--settings` is last-wins (two flags do not merge), `AgyHarness` merges `statusLine` and
  (when `readOnly: true`, builder support matching `AgentCommand.workerWords(..., readOnly: true)`)
  review `permissions.deny` into a single `--settings` JSON file (`agy-settings.json` or
  `agy-review-settings.json`; ordinary **New Review…** launches use the same interactive launch
  permissions as **New Task…**).
- **Graceful fallback when bundled resources are unavailable.** `SessionBundleProvider` defaults to
  `.none` in pure Core unit tests (preserving existing bare-command assertions) and `.live(...)` in
  `AppController`. When resources or Python runtime are unavailable (e.g. a translocated bundle),
  launches degrade gracefully to the bare CLI command instead of failing task creation.
- **Close T1 (`hooks/hook-transport.sh` route parity, left from step 4).** Keep `hook-transport.sh`
  pure zsh with zero Python startup on ticks, and add a parity test in
  `daemon/tests/test_hooks_server.py` asserting its `case "$route"` allowlist equals
  `hooks_server.ROUTES - {"/mcp"}`.
- **Keep this slice file and code comments true as implementation proceeds**, and log any one-to-one
  test rewrites in `build/step-6/rewrites.md` (lesson from steps 4 & 5).

### Slices

Each slice leaves the daemon and app working, `scripts/test.sh` green, and both boundary guards
green without growing their allowlists.

- **6a. Baseline, duplicate suppression, status-line original override, Pi schema 9, and T1 parity.**
  - Run `scripts/compat-check.sh --judge-only` from the repository root and save stdout and
    `build/compat-check/matrix.json` to `build/step-6/judge-before.{txt,json}`.
  - Update `hooks/aiterm-hook.sh` (marker `# AiTerm hook command schema: 2`, with
    `HookClientRuntime.isUsable` accepting both schema 1 and schema 2 so older installed bundles stay
    usable without forcing Repair) to accept optional arg 4 `session` and exit 0 when
    `AITERM_SESSION_BUNDLE=1` and arg 4 != `session`.
  - Update `daemon/aitermd/hook_client.py` (`mcp` mode, route `/mcp`): when
    `AITERM_SESSION_BUNDLE=1` on a `tools/call` without `"_aiterm_session_bundle": "1"`, reply
    locally immediately with a valid empty MCP success result (no 5-second timeout, no error); when
    `"_aiterm_session_bundle": "1"` is present, strip it and re-encode only that line before
    forwarding so the daemon parses an equivalent payload. Verify `test_agent_boundary.py` allowlist
    is unchanged (zero new agent or event literals).
  - Update `hooks/claude-statusline-shim.sh` and `hooks/agy-statusline-shim.sh` to support
    `AITERM_STATUSLINE_ORIGINAL_FILE` (with `zstat -L` boundary validation under `$SUPPORT/sessions/`)
    while keeping fallback to `$SUPPORT/statusline-original*.cmd` when unset.
  - Update `hooks/pi-aiterm-status.ts` (schema `8` → `9`, `__AITERM_SESSION_BUNDLE__` placeholder so
    global installs yield when `AITERM_SESSION_BUNDLE=1` while session copies always register,
    including across `/reload`) together with `PiDriver.swift` (bump `schemaVersion` `8` → `9` and
    substitute `__AITERM_SESSION_BUNDLE__` → `false`), `CompatContractTests.swift`
    (`thePiDriverInstallsTheExtensionTheCaptureLoads`), `StatusLineShimTests.swift`,
    `daemon/tests/test_pi_extension.py`, and `daemon/tools/compat_capture.py` (substituting
    `__AITERM_SESSION_BUNDLE__` → `false` here, before `6e` switches `capture_pi` to `-e`), keeping
    `6a` completely green and self-contained.
  - Add tests in `daemon/tests/test_helper_receiver_trust.py`, `daemon/tests/test_hook_client.py`,
    `daemon/tests/test_statusline_shim.py`, `daemon/tests/test_agy_statusline_shim.py`,
    `daemon/tests/test_pi_extension.py` (global-vs-session suppression + reload), and
    `daemon/tests/test_hooks_server.py` (T1 route parity for `hooks/hook-transport.sh`).
- **6b. `SessionBundle` core and per-harness bundle builders.**
  - Add `AiTermPaths.sessionsDirectory(home:)` and `app/Sources/AiTermCore/Harnesses/SessionBundle.swift`
    defining `SessionBundle` (extra CLI arguments, env vars, optional stable wrapper script path),
    `SessionBundleContext` (home, endpoint, runtime, resources, harness config, readOnly),
    `SessionBundleProvider`, the shared read-only `statusLine` original-command helper used by
    Claude and Antigravity, and the shared older-bundle global-hook check (skipping redundant
    session hooks when a `.current` global driver points to a runnable schema-1 `aiterm-hook.sh` in
    another bundle).
  - Add neutral hooks on `Harness`: `prepareSessionBundle(_ context:)` and
    `sessionBundleUnreadyReason(home:endpoint:runtime:)` (default `nil`).
  - Extend `CodexAppServer.swift` with `readHooksList(executable:extraArguments:environment:timeout:)`
    and stamp-cached `sessionHooksTrusted(...)` keyed on `(codexBinaryStamp, flagsDigest,
    config.toml Stamp)`, checking all six `source == "sessionFlags"` hooks report
    `trustStatus == "trusted"` (failing closed on error or timeout).
  - Implement per-harness bundle builders:
    - `ClaudeHarness.swift` + `ClaudeSettings.swift`: writes `sessions/claude-plugin/` and
      `sessions/claude-settings.json`, extracts user `statusLine` via the shared helper, returns
      inline `--plugin-dir` + `--settings` + env (`AITERM_SESSION_BUNDLE=1` and optional
      `AITERM_STATUSLINE_ORIGINAL_FILE`).
    - `AgyHarness.swift` + `AgyDriver.swift`: writes `sessions/agy/.agents/hooks.json` and one
      merged `sessions/agy[-review]-settings.json` (combining `statusLine` and review denials when
      `readOnly` is true), extracts user `statusLine` via the shared helper, returns inline
      `--add-dir` + `--settings` + env.
    - `CodexHarness.swift` + `CodexHookConfig.swift`: when `CodexDriver.probe().state == .current`,
      returns `nil` (no redundant `-c` hooks over a current global driver, and
      `sessionBundleUnreadyReason` returns `nil`); otherwise writes stable `sessions/codex-launch.sh`
      exporting `AITERM_SESSION_BUNDLE=1` and running `exec codex -c mcp_servers.aiterm_hooks=...`
      (explicitly including `env_vars = ["ITERM_SESSION_ID", "AITERM_SESSION_BUNDLE"]`) plus the six
      `-c hooks.<Event>=...` overrides (command hooks passing arg 4 `session`; `Stop` MCP tool
      passing `_aiterm_session_bundle = "1"`, stable paths, no `--dangerously-bypass-hook-trust`),
      and implements `sessionBundleUnreadyReason` via `CodexAppServer.readHooksList`.
    - `PiHarness.swift` + `PiDriver.swift`: inspects `~/.pi/agent/extensions/aiterm-status.ts`
      read-only — if an un-repaired legacy owned copy (schema < 9) already targets `endpoint`,
      returns `nil` to preserve single delivery until Repair upgrades it to schema 9; otherwise
      materializes `sessions/pi/aiterm-status.ts` (`__AITERM_SESSION_BUNDLE__` → `true`) and returns
      inline `-e <path>` + env (`AITERM_SESSION_BUNDLE=1`).
  - Extend `AgentCommand.build` and `AgentCommand.resume` to accept an optional prepared
    `SessionBundle` (prepending inline `KEY=VALUE` shell assignments — preserving shell aliases and
    functions — and session flags inline for Claude/Agy/Pi, merging Agy's single `--settings` when
    `readOnly: true`, and sourcing `. '<wrapper>'` for Codex's stable wrapper script).
  - Add unit tests in `app/Tests/AiTermCoreTests/SessionBundleTests.swift` and extend
    `app/Tests/AiTermCoreTests/AgentCommandTests.swift` covering all four harnesses, permissions,
    user `statusLine` preservation (foreign, ours, missing, unreadable), Agy review+statusLine
    single-`--settings` merge, older-bundle global `aiterm-hook.sh` (separate old/global vs
    new/session resource directories), Codex `-c` stability + `env_vars` + `.current`-global skip +
    live/stubbed `hooks/list` trust + stale-hash & timeout fail-closed, Pi legacy schema-8
    coexistence, and `inlineLimit` / shell-history behavior.
- **6c. Wire per-session bundles and unattended trust guards into all interactive launch paths (off `@MainActor`).**
  - Plumb `SessionBundleProvider` (defaulting to `.none` in pure unit tests, `.live(...)` in
    `AppController`) into `TaskWorkflow`, `TaskLauncher`, `WorkerGuardLaunch`, and `SignalWorkerIO`.
  - Keep `TaskItem.resumeCommands` pure and synchronous; prepare session bundles for resumed
    conversations in `TaskLauncher.openCommands(for:)` and `TaskLauncher.openUnattended(...)` off
    `@MainActor` inside `BackgroundWork.run`.
  - Enforce `Harness.sessionBundleUnreadyReason` off `@MainActor` right alongside unattended bundle
    injection in BOTH `SignalWorkerIO` (beside `checkDelivery(for:agent:)`) and
    `TaskLauncher.openUnattended` (project-signal pickups), throwing `ActionUnavailable` with the
    exact actionable message whenever a harness's session hooks are untrusted/stale or the probe
    fails — so every slice leaves unattended launches safe.
  - Compose with `WorkerGuardLaunch`: `WorkerGuardLaunch.prepare` and `launchScript` export the
    bundle's env vars directly inside `launch-<agent>.sh` and pass session bundle args cleanly
    alongside `claude-guard`, `agy-policy`, and Codex's `allow_login_shell=false` (with Codex's
    `bin/codex` shim intercepting `exec codex` cleanly) without double-wrapping.
  - Add/update tests in `app/Tests/AiTermCoreTests/TaskWorkflowTests.swift`,
    `app/Tests/AiTermCoreTests/Operators/WorkerGuardLaunchTests.swift`,
    `app/Tests/AiTermTests/ResumingConversationsTests.swift`,
    `app/Tests/AiTermTests/ReviewInTaskTests.swift`,
    `app/Tests/AiTermTests/Operators/ProjectSignalsTests.swift` (proving a project-signal Codex
    pickup blocks cleanly via `openUnattended` when session hooks are untrusted), and
    `app/Tests/AiTermTests/Operators/SignalWorkerIOTests.swift` (regression proving an existing
    enabled Operator signal with missing global driver and untrusted/stale session hooks is blocked
    before launch without opening the Signal sheet, and passes once trusted or with a `.current`
    global driver).
- **6d. Non-blocking `SignalReadiness` and usage footer (`AgentIntegrations`).**
  - Update `AgentIntegrations.readStatusLine()` so `statusLineInstalled[agent]` is `true` when
    either the global shim is installed OR `resources.installationAllowed` and the harness's
    bundled session shim is runnable (`HookClientRuntime.currentStatusLine`).
  - Add observable `sessionBundleIssues: [AgentKind: String]` (plus loaded set) on
    `AgentIntegrations`, refreshed off `@MainActor` inside `AppController.checkSignalReadiness()`
    using each worker harness's `sessionBundleUnreadyReason`.
  - Update `SignalReadiness.of(...)` and `AppController+Operators.swift`:
    - Check `sessionBundleIssues[agent]` for **every** installed worker agent regardless of
      `integrationState`, formatting issues in Settings card voice (`"<Agent>: <reason>"`);
    - Treat `integrationState == .missing` as ready when the agent's session bundle has no issue;
    - Keep `.outdated`, `.invalidOwned`, `.unreadable`, `.foreign`, and `.resourceUnavailable`
      warning as before.
  - Keep Settings › Agents UI, copy, `HarnessDiagnostics`, `upgradeNotice`, and all snapshots
    unchanged.
  - Update/add tests in `app/Tests/AiTermTests/SignalReadinessTests.swift` and
    `app/Tests/AiTermTests/AgentIntegrationsTests.swift` (logging any one-to-one rewrites in
    `build/step-6/rewrites.md`).
- **6e. Compat templates, `compat_capture.py`, and `compat/capabilities.json`.**
  - Add per-session bundle templates under `compat/drivers/` (`claude-session-plugin.json`,
    `codex-session-flags.json` including `env_vars = ["ITERM_SESSION_ID", "AITERM_SESSION_BUNDLE"]`,
    `agy-session-hooks.json`) while keeping the four global templates intact; update
    `compat/launch.json` and `CompatContractTests.swift` so both per-session and global templates
    are pinned and all session flags (`--plugin-dir`, `--settings`, `--add-dir`, `-c`, `-e`) are
    checked against captured `help.txt`.
  - Extend `daemon/tests/test_hook_client.py` to build the MCP child environment strictly from
    `compat/drivers/codex-session-flags.json`'s `env_vars` (matching `test_hook_client.py:95`),
    proving `AITERM_SESSION_BUNDLE` reaches `hook_client.py` and suppresses unmarked calls locally
    without stalling.
  - Update `compat/capabilities.json` `via` strings for `launch.*` and `driver.*` and map new
    `CompatContractTests` methods in `swiftTests` (verifying `test_compat_manifest.py` and
    `SupportTierTests.swift` pass).
  - Switch `daemon/tools/compat_capture.py` (`capture_claude`, `capture_codex`, `capture_agy`,
    `capture_pi`) to launch-injected per-session bundles (Claude `--plugin-dir` + `--settings`,
    Codex `-c hooks.*` + `-c mcp_servers.aiterm_hooks`, Agy `--add-dir <bundle>` + merged
    `--settings`, Pi `-e` with `__AITERM_SESSION_BUNDLE__` → `true`), adding unit tests in
    `daemon/tests/test_compat_capture.py` pinning the launch-injection helpers.
  - Re-run `scripts/compat-check.sh --judge-only` to verify every supported cell stays green.
- **6f. Docs, proofs, pre-review merge, and verification.**
  - Update `README.md`, `docs/ai-install.md`, `docs/configuration.md` (add `sessions/` to Local
    data, explain that AiTerm launches need no global install, optional global install for
    hand-started tabs, and Codex's one-time *"Trust all and continue"* hook prompt),
    `docs/architecture.md`, `docs/testing.md`, `daemon/README.md`, and
    `docs/plans/2026-12-06-harness-adapters.md` (mark step 6 done when merged).
  - Confirm `AgentBoundaryTests.swift` stays <= 11 files (zero growth) and
    `daemon/tests/test_agent_boundary.py` matches its exact allowlist.
  - Save `scripts/compat-check.sh --judge-only` after output to `build/step-6/judge-after.{txt,json}`
    and diff `(agent, capability, verdict)` against `6a` (empty diff).
  - Confirm byte-equality of `daemon/tests/wire/`, `daemon/tests/fixtures/compat/`,
    `app/Tests/AiTermCoreTests/Operators/Fixtures/`, and all snapshot tests.
  - Run `scripts/make-app.sh && scripts/test-app-bundle.sh build/AiTerm.app`.
  - Merge `main` into `feat/step-6` before review; run clean-tree `scripts/test.sh all` (with the
    Mac unlocked and idle, using `start_new_session=True` if invoked from a non-foreground tty) and
    confirm `python3 scripts/test-history.py require-full` exits 0.
  - Ask the maintainer before running any live `scripts/compat-check.sh` capture.

### Kept as it is

- **Saved workspace (`state.json`):** format `3.7.0` unchanged; no update script.
- **Operator launch:** `OperatorLaunch.swift` stays Claude-only until step 7.
- **Headless read-only launches:** `OracleLaunch` / `QueryWriterRunner` (`readOnlyHeadless`) keep
  hooks/extensions disabled.
- **Wire contract & Operator goldens:** `daemon/tests/wire/`, `daemon/tests/fixtures/compat/`, and
  `app/Tests/AiTermCoreTests/Operators/Fixtures/` stay byte-equal.
- **Visuals, Settings › Agents UI/copy, and snapshots:** no token, layout, or displayed copy change;
  snapshot tests are never re-recorded.
- **No live compat run without asking:** live `scripts/compat-check.sh` runs only on explicit yes.

## Files

| File | Change |
|---|---|
| `hooks/aiterm-hook.sh`, `app/Sources/AiTermCore/Hooks/HookEndpoint.swift` | modify: bump `aiterm-hook.sh` marker to schema 2 with optional 4th arg `session` and `AITERM_SESSION_BUNDLE=1` suppression; allow `HookClientRuntime` to accept both schema 1 and schema 2 |
| `hooks/claude-statusline-shim.sh`, `hooks/agy-statusline-shim.sh` | modify: support `AITERM_STATUSLINE_ORIGINAL_FILE` (validated via `zstat -L` inside `$SUPPORT/sessions/`), falling back to `$SUPPORT/statusline-original*.cmd` when unset |
| `hooks/pi-aiterm-status.ts` | modify: schema `8` → `9`, `__AITERM_SESSION_BUNDLE__` placeholder so global installs yield when `AITERM_SESSION_BUNDLE=1` and session copies always register (including across `/reload`) |
| `daemon/aitermd/hook_client.py` | modify: on `/mcp` `tools/call` with `AITERM_SESSION_BUNDLE=1`, reply locally with an empty MCP success result when `_aiterm_session_bundle` is absent, and strip `_aiterm_session_bundle` (re-encoding only marked lines) when present; zero new agent/event literals |
| `app/Sources/AiTermCore/AiTermPaths.swift` | modify: add `sessionsDirectory(home:)` |
| `app/Sources/AiTermCore/Harnesses/SessionBundle.swift`, `PrivateFile.swift` | create `SessionBundle.swift` (`SessionBundle`, `SessionBundleContext`, `SessionBundleProvider`, shared read-only `statusLine` original-command helper); add optional `permissions` mode on `PrivateFile.writeAtomic` |
| `app/Sources/AiTermCore/Harnesses/Harness.swift`, `HarnessConfig.swift`, `LoginShellLocator.swift` | modify: add `prepareSessionBundle` and `sessionBundleUnreadyReason` hooks, carry `CodexConfig` alongside `ClaudeConfig`, and capture configured harness environment variables (`CODEX_HOME`) from the login shell |
| `app/Sources/AiTermCore/Harnesses/ClaudeHarness.swift`, `ClaudeDriver.swift`, `ClaudeSettings.swift` | modify: per-session `--plugin-dir` + `--settings` builder using shared read-only `statusLine` helper |
| `app/Sources/AiTermCore/Harnesses/AgyHarness.swift`, `AgyDriver.swift` | modify: per-session `--add-dir` + single merged `--settings` builder (review denials + `statusLine`) using shared read-only `statusLine` helper |
| `app/Sources/AiTermCore/Harnesses/CodexConfig.swift`, `CodexDriver.swift`, `CodexHarness.swift`, `CodexHookConfig.swift`, `CodexAppServer.swift` | create `CodexConfig.swift` (`CODEX_HOME` profile resolution); skip `-c` injection when global Codex driver is `.current`; otherwise write stable `sessions/codex-launch.sh` (`AITERM_SESSION_BUNDLE=1`, `-c mcp_servers.aiterm_hooks` with `env_vars = ["ITERM_SESSION_ID", "AITERM_SESSION_BUNDLE"]`, six `-c hooks.*` overrides, no trust bypass); `CodexAppServer.readHooksList` + stamp-cached live `trustStatus == "trusted"` check (fail-closed) for `sessionBundleUnreadyReason` |
| `app/Sources/AiTermCore/Harnesses/PiHarness.swift`, `PiDriver.swift` | modify: bump `schemaVersion` `8` → `9` and substitute `__AITERM_SESSION_BUNDLE__` → `false` in `6a`; per-session `-e` bundle materializer (`true`) with legacy schema-8 coexistence in `6b` |
| `app/Sources/AiTermCore/Agents/AgentCommand.swift` | modify: accept optional `SessionBundle` (inline env + flags for Claude/Agy/Pi, sourced `. '<wrapper>'` for Codex, single `--settings` merge for Agy `readOnly` review) |
| `app/Sources/AiTermCore/Tasks/TaskWorkflow.swift` | modify: plumb optional `SessionBundleProvider` for task, review, tab, and prompt commands (off `@MainActor`) |
| `app/Sources/AiTermCore/Operators/WorkerGuard/WorkerGuardLaunch.swift` | modify: compose optional `SessionBundle` env and flags inside `launch-<agent>.sh` without double-wrapping |
| `app/Sources/AiTermCore/Daemon/AppState+Conversations.swift` | modify: keep `TaskItem.resumeCommands` pure; add `resumeCommands(using:)` for off-main-actor callers |
| `app/Sources/AiTerm/AppController.swift`, `AppController+Operators.swift`, `AppPorts.swift`, `Operators/OperatorPorts.swift`, `TaskLauncher.swift`, `Operators/SignalWorkerIO.swift` | modify: wire live `SessionBundleProvider` off `@MainActor` (including `TaskLauncher` resumes via `BackgroundWork.run`); refresh session-bundle readiness off `@MainActor` in `checkSignalReadiness()`; enforce `sessionBundleUnreadyReason` in `SignalWorkerIO` and `TaskLauncher.openUnattended` before unattended launches |
| `app/Sources/AiTerm/AgentIntegrations.swift`, `Operators/SignalReadiness.swift` | modify: treat runnable bundled status-line shims as connected in `statusLineInstalled`; publish observable `sessionBundleIssues`; check session-bundle readiness for every worker agent and stop blocking on `integrationState == .missing` when ready |
| `compat/drivers/claude-session-plugin.json`, `codex-session-flags.json`, `agy-session-hooks.json` | create: per-session bundle templates pinned by `CompatContractTests` and consumed by `compat_capture.py` |
| `compat/launch.json`, `compat/capabilities.json` | modify: pin session-bundle launch flags; update `via` descriptions and `swiftTests` mapping |
| `daemon/tools/compat_capture.py` | modify: substitute `__AITERM_SESSION_BUNDLE__` → `false` in `6a`, then switch all four captures to launch-injected per-session bundles in `6e` |
| `app/Tests/AiTermCoreTests/SessionBundleTests.swift` | create: per-harness bundle, permissions, shared `statusLine` composition, Agy single-`--settings` merge, Codex `.current`-global skip + `env_vars` + live/stubbed `hooks/list` trust + stale-hash & fail-closed timeout, and Pi legacy schema-8 coexistence tests |
| `app/Tests/AiTermCoreTests/AgentCommandTests.swift`, `CompatContractTests.swift`, `HookEndpointTests.swift`, `StatusLineShimTests.swift`, `TaskWorkflowTests.swift`, `Operators/WorkerGuardLaunchTests.swift` | modify: pin inline/wrapper session-bundle commands, per-session templates/flags, schema 1/2 hook support, Pi schema 9 (`6a`), and worker/task launch composition |
| `app/Tests/AiTermTests/SignalReadinessTests.swift`, `AgentIntegrationsTests.swift`, `ResumingConversationsTests.swift`, `ReviewInTaskTests.swift`, `ScratchController.swift`, `Operators/SignalWorkerIOTests.swift`, `Operators/ProjectSignalsTests.swift` | modify: verify readiness across `.current` and `.missing` global drivers (including Codex stale-hash rejection and async refresh), unattended launch enforcement in both `SignalWorkerIO` and `TaskLauncher.openUnattended`, status-line availability, and off-main-actor resume/review/worker bundle injection (1-to-1 rewrites logged in `build/step-6/rewrites.md`) |
| `daemon/tests/test_hooks_server.py`, `test_hook_client.py`, `test_helper_receiver_trust.py`, `test_statusline_shim.py`, `test_agy_statusline_shim.py`, `test_pi_extension.py`, `pi_extension_driver.mjs`, `test_compat_capture.py`, `scripts/test-routes.tsv` | modify: T1 `hook-transport.sh` route parity, `AITERM_SESSION_BUNDLE=1` duplicate suppression (building MCP child env strictly from `codex-session-flags.json` `env_vars` and proving immediate local MCP reply without 5 s stall), `AITERM_STATUSLINE_ORIGINAL_FILE` validation, Pi schema-9 global/session suppression + reload, launch-injected capture helpers, and test-route registration |
| `docs/research/2026-12-08-per-session-bundles.md` | adopt (force-add with plan commit): empirical probe results for all four harnesses |
| `README.md`, `docs/ai-install.md`, `docs/configuration.md`, `docs/architecture.md`, `docs/testing.md`, `daemon/README.md`, `docs/plans/2026-12-06-harness-adapters.md` | modify: update user setup docs (no global install needed for AiTerm launches, optional for hand-started tabs, `sessions/` local data, Codex one-time hook trust), document per-session bundles and T1 parity guard, and link this slice |

## Proof

- **Boundary guards.** Both stay green with zero allowlist growth:
  - `app/Tests/AiTermTests/AgentBoundaryTests.swift` (still <= 11 files);
  - `daemon/tests/test_agent_boundary.py` (exact allowlist unchanged).
- **T1 route parity.** `daemon/tests/test_hooks_server.py` asserts `hooks/hook-transport.sh`'s
  route allowlist equals `hooks_server.ROUTES - {"/mcp"}`.
- **Duplicate suppression & status-line composition.**
  - Real shell/Python/Node tests prove `AITERM_SESSION_BUNDLE=1` suppresses global `aiterm-hook.sh`
    and — with the MCP child env constructed strictly from `codex-session-flags.json`'s `env_vars` —
    immediately answers unmarked `/mcp` `tools/call` locally with a valid empty MCP success result
    (no 5-second timeout), while session-marked hooks forward normally (with equivalent parsed JSON
    after stripping `_aiterm_session_bundle`);
  - Real shell tests prove `claude-statusline-shim.sh` and `agy-statusline-shim.sh` honour
    `AITERM_STATUSLINE_ORIGINAL_FILE` inside `$SUPPORT/sessions/`, reject paths outside it or via
    symlinks, and fall back to `$SUPPORT/statusline-original*.cmd` only when unset;
  - Real Node test proves a schema-9 global `pi-aiterm-status.ts` yields when
    `AITERM_SESSION_BUNDLE=1` while the session copy registers (including across reload), and Swift
    tests prove a legacy schema-8 global Pi extension coexists without double-loading until repaired.
- **Codex coexistence, live trust, stale-hash & unattended enforcement.**
  - Unit tests prove `CodexHarness` skips `-c` injection when `CodexDriver.probe().state == .current`
    (zero double-firing, zero launch-time `codex app-server` spawn, zero surprise trust prompt) and
    injects `sessions/codex-launch.sh` when missing or outdated;
  - Unit tests with stubbed `CodexAppServer` `hooks/list` JSON prove all-trusted passes, untrusted,
    `modified` (stale hash, e.g. dev build vs installed app), or timeout/failure fails closed in
    both `SignalReadiness` and `SignalWorkerIO.launch()` (regression covering an existing enabled
    signal without opening the Signal sheet), and `config.toml` or binary stamp changes invalidate
    the cache.
- **Snapshots & goldens.**
  - Zero snapshot changes (never re-recorded);
  - `daemon/tests/wire/`, `daemon/tests/fixtures/compat/`, and
    `app/Tests/AiTermCoreTests/Operators/Fixtures/` stay byte-equal.
- **Judge-only matrix.**
  - Run `scripts/compat-check.sh --judge-only` before `6a` (`build/step-6/judge-before.{txt,json}`),
    after `6e`, and at `6f` (`build/step-6/judge-after.{txt,json}`): every supported cell stays
    green and the `(agent, capability, verdict)` diff is empty.
- **Bundle & gate.**
  - `scripts/make-app.sh && scripts/test-app-bundle.sh build/AiTerm.app` green;
  - `scripts/test.sh` green after every slice;
  - Merge `main` into `feat/step-6` before review, run `scripts/test.sh all` plain on a clean
    committed tree (Mac unlocked and idle), and confirm `python3 scripts/test-history.py
    require-full` exits 0.
- **No live compat run without asking.** Ask before running `scripts/compat-check.sh` live.
- **Maintainer's dev-build check (run by the maintainer only, via `scripts/run-dev.sh`):**
  - On a harness with its global driver **not** installed (or temporarily removed), launch a task
    and confirm status dots (`working`, `needsInput`, `done`), context %, usage footer (no
    `"Usage disconnected"`), and any custom user `statusLine` all work without mutating global CLI
    config.
  - On a machine without a global Codex driver, launch a Codex task once, accept *"Trust all and
    continue"*, then launch a second Codex task in a different worktree and confirm no trust prompt
    appears, up-arrow in shell history still works via `sessions/codex-launch.sh`, and
    `SessionStart`/`UserPromptSubmit`/`Stop` work. On a machine WITH a `.current` global Codex
    driver, confirm launching a Codex task works seamlessly with zero trust prompt and zero double
    posts; with an **outdated** global Codex driver, confirm `aitermd.log` records a single `Stop`
    per turn.
  - On Claude/Antigravity with a global driver installed, launch a task and confirm `aitermd.log`
    shows single-delivery hooks (no double-firing) and a hand-started tab still reports normally.
    For a machine with an existing schema-8 global Pi extension, confirm the upgrade banner appears
    once, launches still report cleanly before Repair, and clicking Repair upgrades to schema 9.

## To-dos

- [x] 6a. Save judge-only baseline; add `AITERM_SESSION_BUNDLE=1` duplicate suppression
      (`aiterm-hook.sh`, `hook_client.py` with immediate local MCP success reply),
      `AITERM_STATUSLINE_ORIGINAL_FILE` in both status-line shims, atomic Pi schema 9
      `__AITERM_SESSION_BUNDLE__` migration (`pi-aiterm-status.ts`, `PiDriver`, `CompatContractTests`,
      `StatusLineShimTests`, `test_pi_extension.py`, `compat_capture.py`), and `hook-transport.sh`
      route parity test (T1).
- [x] 6b. Add `SessionBundle` (with shared read-only `statusLine` helper), `AiTermPaths.sessionsDirectory`,
      `CodexAppServer.readHooksList` (stamp-cached live trust check, fail-closed), per-harness
      bundle builders in `ClaudeHarness`, `AgyHarness`, `CodexHarness` (skip over `.current` global
      driver; otherwise stable `codex-launch.sh` with `env_vars` including `AITERM_SESSION_BUNDLE`),
      `PiHarness` (legacy schema-8 coexistence), `AgentCommand` integration, and
      `SessionBundleTests` + `AgentCommandTests`.
- [x] 6c. Wire `SessionBundleProvider` off `@MainActor` into `TaskWorkflow`, `TaskLauncher`
      (resumes via `BackgroundWork.run`), `WorkerGuardLaunch`, and `SignalWorkerIO` with graceful
      fallback when resources are absent, AND enforce `sessionBundleUnreadyReason` before every
      unattended launch in both `SignalWorkerIO` and `TaskLauncher.openUnattended` (with regression
      tests).
- [x] 6d. Update `AgentIntegrations.readStatusLine()` and `SignalReadiness` (async
      `sessionBundleIssues` refresh in `checkSignalReadiness()`, checked for every worker agent,
      non-blocking `integrationState == .missing` when ready), keeping Settings › Agents UI/copy and
      snapshots unchanged; log any 1-to-1 test rewrites in `build/step-6/rewrites.md`.
- [x] 6e. Add per-session templates in `compat/drivers/` (with `codex-session-flags.json` `env_vars`
      tested by `test_hook_client.py`), update `compat/launch.json`, `CompatContractTests`,
      `compat/capabilities.json` (`via` + `swiftTests`), and switch `daemon/tools/compat_capture.py`
      to launch-injected bundles (+ unit tests); verify `--judge-only`.
- [x] 6f. Update user and architecture docs; verify boundary guards, snapshots,
      wire/Operator goldens, `--judge-only` diff, `make-app.sh && test-app-bundle.sh`, and full
      `scripts/test.sh` (parent plan step 6 tick, `main` merge, and clean-tree `scripts/test.sh all`
      / `require-full` follow at review/ship time).

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
