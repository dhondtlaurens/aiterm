# Per-session adapter bundles: hook injection, trust and composition

Research, 2026-12-08, on `feat/step-6` (`3babcf3c`). Installed CLIs: Claude Code `2.1.339`,
Codex `0.174.0`, Antigravity (`agy`) `1.5.26`, Pi `1.8.0`.

## Question

For migration step 6 of [the harness adapters plan](../plans/2026-12-06-harness-adapters.md)
(per-session bundles so AiTerm-launched tasks need no global config edit):

1. **Codex (`0.174.0`):** Are `-c hooks.<Event>=[...]` and `-c mcp_servers.aiterm_hooks={...}`
   honoured without `--dangerously-bypass-hook-trust`, how does hook trust behave across launches
   and worktrees, and do `-c` hooks compose with or clobber a user's own `[[hooks.*]]` in
   `~/.codex/config.toml`?
2. **Antigravity (`1.5.26`):** Do `--add-dir <bundle>` (`.agents/hooks.json`) and `--settings`
   (`statusLine`) deliver all hooks and status-line telemetry per session without mutating
   `~/.gemini/antigravity-cli/settings.json` or `~/.gemini/config/hooks.json`, and how do multiple
   `--add-dir` and `--settings` flags compose?
3. **Claude (`2.1.339`) and Pi (`1.8.0`):** Do `--plugin-dir` + `--settings` (Claude) and `-e`
   (Pi) compose cleanly with existing `WorkerGuardLaunch` flags, user hooks/status lines, and
   already-installed global drivers?
4. **Step 3 (`OSC 7501` shadow):** Has enough shadow data arrived to retire bespoke state sources
   and drop optional global driver installs for hand-started tabs?

This feeds the detailed plan in `docs/plans/2026-12-06-harness-adapters/6-per-session-bundles.md`.

## What was tried, in order

1. **Read-only inspection of prior work and local artifacts:**
   - `docs/plans/2026-12-06-harness-adapters.md`, `3-program-status-shadow.md`,
     `4-daemon-adapter-contract.md`, `5-app-adapter.md`;
   - `docs/research/2026-12-05-harness-touchpoints.md` and `extension-channels.md`;
   - `~/Library/Application Support/AiTerm/program-status-shadow.jsonl` (summary of episode counts
     and disagreement pairs);
   - CLI `--help` outputs (`claude --help`, `codex --help`, `codex resume --help`, `agy --help`,
     `pi --help`) and `codex app-server generate-json-schema --experimental` in a scratch dir.
2. **Codex scratch probes (no iTerm2, scratch `CODEX_HOME`, scratch `HOME`):**
   - `codex app-server --listen stdio://` `hooks/list` and `config/read` with `-c hooks.SessionStart=...`
     and `-c mcp_servers.aiterm_hooks=...`, against both an empty `config.toml` and one holding a
     user `[[hooks.SessionStart]]`.
   - Pty TUI startup (`codex --no-daemon`) with `-c hooks.SessionStart` + `-c hooks.Stop` +
     `-c mcp_servers.aiterm_hooks` without `--dangerously-bypass-hook-trust`: accepted option 2
     ("Trust all and continue") in `work1`, inspected `config.toml` and `hooks/list`, then started
     a second session in a different folder `work2` with the same `-c` flags and no keypresses.
   - One cheap interactive turn (`gpt-6-luna`, `model_reasoning_effort=low`, "Reply with only the
     word OK.") with pre-trusted `[hooks.state]` and no `--dangerously-bypass-hook-trust` to
     confirm `SessionStart`, `UserPromptSubmit`, and `Stop` execute.
3. **Antigravity scratch probes (no iTerm2, scratch `work`/`bundle`/`policy` dirs, SHA-256
   before/after check on `~/.gemini/antigravity-cli/settings.json` and `~/.gemini/config/hooks.json`):**
   - Startup with two `--add-dir` flags (`bundle` + `policy`) and one `--settings`
     (`trustedWorkspaces: [work]` only, plus `statusLine`).
   - Startup with two separate `--settings` flags (`trustedWorkspaces` + `permissions.deny` in the
     first, `statusLine` in the second) to test merge vs last-wins.
   - One cheap interactive turn (`gemini-4-hydrogen-low`, `-i "Reply with only the word OK."`) with
     both `--add-dir` flags and one `--settings` to confirm `SessionStart`, `PreInvocation`,
     `Stop`, and `statusLine` all fire.
4. **Claude and Pi scratch probes (0 tokens, no iTerm2, scratch `CLAUDE_CONFIG_DIR` /
   `PI_CODING_AGENT_DIR`):**
   - Claude pty startup with two `--plugin-dir` flags (`bundle` + `guard`) and `--settings`
     (`statusLine`) alongside a user `settings.json` containing both a user `SessionStart` hook
     and a user `statusLine`.
   - Pi `--offline` pty startup with `-e <bundle-ext.ts>` alongside a global
     `extensions/aiterm-status.ts`.

## Evidence

### 1. Step 3 (`OSC 7501` shadow) status

- `program-status-shadow.jsonl` spans ~22 hours (`2026-12-07T15:13Z` to `2026-12-08T13:20Z`, 85
  episodes), covering only `claude` (47) and `agy` (39) — zero `codex` and zero `pi`:
  - `38 × (claude 2.1.337, terminal=working, engine=done)`
  - `38 × (agy 1.5.25, terminal=working, engine=done)`
  - `8 × (claude 2.1.337, terminal=working, engine=idle)`
  - `1 × (claude 2.1.337, terminal=idle, engine=working)`
  - `1 × (agy None, terminal=waiting, engine=working)`
- Step 3c requires at least a week across all four agents, so no source is retired yet. Hand-started
  tabs still need optional global driver installation for full telemetry.

### 2. Codex `0.174.0` (`-c hooks.*` and `-c mcp_servers.*`)

- **Parsing and schema:** `codex -c hooks.<Event>=[...]` and `-c mcp_servers.aiterm_hooks={...}`
  are accepted on launch and before `codex resume` (`codex -c ... resume` exits 0). `hooks/list`
  reports them with `source: "sessionFlags"`, `sourcePath: "/<session-flags>/config.toml"`, and
  key `/<session-flags>/config.toml:<event>:0:0` (`session_start`, `user_prompt_submit`,
  `subagent_start`, `subagent_stop`, `stop`, `permission_request`). Passing
  `-c mcp_servers.aiterm_hooks={...}` cleanly replaces a globally installed `[mcp_servers.aiterm_hooks]`
  table for the session, and `hooks.Stop` `mcp_tool` `input` accepts additional string keys such as
  `_aiterm_session_bundle = "1"` with zero warnings or errors.
- **Composition with user hooks:** With a user `[[hooks.SessionStart]]` in `config.toml`, passing
  `-c hooks.SessionStart=[...]` **does not clobber** the user hook. `hooks/list` returns both:
  `displayOrder: 0` (`source: "user"`) and `displayOrder: 1` (`source: "sessionFlags"`), and the
  session-flag key stays `/<session-flags>/config.toml:session_start:0:0` regardless of user hooks.
- **Hook trust without `--dangerously-bypass-hook-trust`:**
  - On first launch with an unseen `sessionFlags` hook, Codex shows the interactive `Hooks need
    review` menu (`1. Review hooks / 2. Trust all and continue / 3. Continue without trusting`).
  - Choosing `2` writes per-key SHA-256 trust records into `$CODEX_HOME/config.toml`:
    ```toml
    [hooks.state."/<session-flags>/config.toml:session_start:0:0"]
    trusted_hash = "sha256:..."
    ```
  - Because `sourcePath` is the virtual path `/<session-flags>/config.toml` (not tied to a
    worktree), a second launch in a **different directory (`work2`)** with the same `-c` flags
    reported `trustStatus: "trusted"`, showed **no** review prompt, and fired `SessionStart`,
    `UserPromptSubmit`, and `Stop` cleanly on a 1-turn run without `--dangerously-bypass-hook-trust`.
  - **Implication for hash stability:** Any changing path inside a `-c` hook command (a per-task
    folder or moving bundle) changes `currentHash` and re-triggers `Hooks need review`. Keeping the
    hook command string stable (e.g. a fixed per-user launcher or bundled `aiterm-hook.sh` path)
    keeps the hash stable across tasks and worktrees.
  - **Implication for unattended Operator workers:** On a fresh machine where the user has never
    approved Codex's `sessionFlags` hooks once, an unattended Codex worker would block on `Hooks
    need review` unless either (a) the user has already trusted them (or installed globally /
    approved once), or (b) Codex's `hooks.state` trust or delivery check covers it. Passing
    `--dangerously-bypass-hook-trust` would also bypass trust for untrusted project hooks in cloned
    repositories, so it should not be used unconditionally.
- **Command-line length:** All 6 Codex hook events plus `mcp_servers.aiterm_hooks` via `-c` exceed
  `AgentCommand.inlineLimit` (1,000 bytes; macOS canonical-mode `MAX_CANON` is 1,024 bytes). Any
  inline-typed launch command carrying Codex `-c` hooks must be executed through a small generated
  launch script (`/bin/sh '/path/to/launch.sh'`, as `WorkerGuardLaunch` and `OperatorLaunch`
  already do), never typed raw over 1 KB.

### 3. Antigravity `1.5.26` (`--add-dir` + `--settings`)

- **`--add-dir` hooks:** Passing `--add-dir <bundle>` (containing `.agents/hooks.json` with
  `SessionStart`, `PreInvocation`, `Stop`) loaded and fired all three hooks on a 1-turn interactive
  run — **without** adding `<bundle>` to `trustedWorkspaces` and **without** prompting to trust
  `<bundle>`.
- **Multiple `--add-dir` flags compose:** Passing `--add-dir <bundle> --add-dir <policy>` fired
  both `bundle`'s `PreInvocation` and `policy`'s `PreInvocation` (`WorkerGuardLaunch`'s
  `agy-policy` composes cleanly).
- **`--settings` status line:** `--settings '{"statusLine":...}'` fired the status-line command
  continuously throughout the session (`AGY_PROBE_SL` rendered).
- **Multiple `--settings` flags DO NOT merge (last wins):** Passing `--settings <S1> --settings
  <S2>` where `S1` had `trustedWorkspaces` and `S2` had `statusLine` dropped `S1` (`trust prompt
  seen: True`, `AGY_PROBE_SL: True`). Therefore, any launch combining `readOnlyLaunchArguments`
  (`permissions.deny`) with session `statusLine` must merge them into a **single** `--settings`
  JSON object (or file).
- **Zero global mutation:** SHA-256 of both `~/.gemini/antigravity-cli/settings.json` and
  `~/.gemini/config/hooks.json` was byte-identical before and after all `agy` probe runs.
- **Same-name hook alongside global install:** Even though `~/.gemini/config/hooks.json` already
  had a global `"aiterm"` hook, the bundle's `"aiterm"` hook in `<bundle>/.agents/hooks.json` still
  fired (`bundle-same-name-SessionStart` logged).

### 4. Claude `2.1.339` (`--plugin-dir` + `--settings`) and Pi `1.8.0` (`-e`)

- **Claude:** Running `claude --plugin-dir <bundle> --plugin-dir <guard> --settings
  '{"statusLine":...}'` with a user `settings.json` holding both a user `SessionStart` hook and a
  user `statusLine` fired all three `SessionStart` hooks (`user-session-start`,
  `guard-session-start`, `bundle-session-start`) and replaced only `statusLine` with the session's
  shim (`BUNDLE_SL` rendered, `USER_SL` not directly invoked by Claude).
  - **User status-line composition:** Because `--settings` overrides `statusLine`, AiTerm's
    `claude-statusline-shim.sh` (and `agy-statusline-shim.sh`) must read the user's original
    `statusLine.command` from their `settings.json` (read-only at launch time, when it is not
    already AiTerm's shim) and forward stdin to it — not rely solely on `$SUPPORT/statusline-original*.cmd`,
    which only exists after a global install.
- **Pi:** Running `pi --offline -e <bundle-ext.ts>` when `~/.pi/agent/extensions/aiterm-status.ts`
  is also installed loaded **both** extensions (`bundle:true` and `global:true`). A process-wide
  guard on `globalThis` (e.g. `Symbol.for("aiterm.pi.status")`) in `pi-aiterm-status.ts` prevents
  double registration when both copies are current.

## Recommendation

All four harnesses support per-session adapter injection without mutating global CLI config:

- **Claude:** `--plugin-dir <session-plugin>` (hooks) + `--settings <file-or-json>` (`statusLine`
  wrapping the user's existing `statusLine` read-only), composing with `WorkerGuardLaunch`'s second
  `--plugin-dir`.
- **Antigravity:** `--add-dir <session-dir>` (`.agents/hooks.json`) + one merged `--settings`
  (`statusLine` wrapping the user's existing `statusLine` read-only, plus any review denials),
  composing with `WorkerGuardLaunch`'s second `--add-dir`.
- **Codex:** `-c hooks.<Event>=[...]` + `-c mcp_servers.aiterm_hooks={...}` executed via a launch
  script (to stay well under `MAX_CANON`), with a stable hook command path so Codex's one-time
  hash-trust in `[hooks.state]` persists across all worktrees without `--dangerously-bypass-hook-trust`.
- **Pi:** `-e <session-extension.ts>` with a `globalThis` double-load guard.

Global driver installation stays as an optional path in Settings › Agents for hand-started tabs
(step 3c has not retired any source yet).

## Open points

- **Double-firing when a user has BOTH global driver installed AND launches a task from AiTerm:**
  Claude, Codex, and Antigravity will fire both the global hook and the session-injected hook
  unless either (a) the session bundle suppresses global/duplicate hooks (or skips injecting hooks
  when the global driver is already current), or (b) the daemon/transport handles duplicate posts
  harmlessly. Needs a design choice during step 6 grilling.
- **Codex first-run hook trust for unattended Operator workers:** Whether Codex workers rely on
  the user having trusted Codex session hooks once (e.g. during a manual run or delivery check),
  whether Settings / `SignalReadiness` checks Codex's `[hooks.state]` trust hashes, or whether
  global Codex install remains recommended/checked for unattended workers.
- **Exact `agy` global + `--add-dir` same-name precedence:** Our probe proved the bundle's
  `"aiterm"` hook fired alongside global `"aiterm"`, without separately logging whether the global
  `"aiterm"` hook was overridden or also ran.
