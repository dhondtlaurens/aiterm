# Operator MCP, fail-closed gates, and parent-PID caller identity

Research, 2026-12-09, on `feat/step-7` (`4e040ffc`). Installed CLIs: Claude Code `2.1.340`, Codex
`0.174.0`, Antigravity (`agy`) `1.5.26`, Pi `1.8.0`.

## Question

For migration step 7 of [the harness adapters plan](../plans/2026-12-06-harness-adapters.md)
(AiTerm MCP for every harness):

1. **Non-Claude Operator gate & MCP injection:** Can Codex (`0.174.0`), Antigravity (`1.5.26`), and
   Pi (`1.8.0`) each load a per-session generation-scoped stdio MCP server, inject the Operator
   brief, restrict file edits and foreign tools, and enforce a **fail-closed** `PreToolUse` shell
   gate with parity to Claude Code's `onFailure: "block"`?
2. **Parent-PID caller identity for worker MCP reporting:** When `claude`, `codex`, and `agy` spawn
   a stdio MCP server (`hook_client.py`), does the spawned server consistently descend from the
   tab's agent CLI process (including through wrapper scripts and Codex's default TUI daemon mode)
   so `aitermd` can authorize calls via kernel peer PID (`LOCAL_PEERPID` / `SO_PEERCRED`) walking
   parent processes to the tagged iTerm2 tab?

This feeds the detailed plan in `docs/plans/2026-12-06-harness-adapters/7-aiterm-mcp.md`.

## What was tried, in order

1. **Read-only code, schema, and bundled-doc inspection:**
   - Audited `OperatorLaunch.swift`, `OperatorProfile.swift`, `OperatorProfileStore.swift`,
     `OperatorSession.swift`, `OperatorChat.swift`, `OperatorSettingsPane.swift`,
     `SignalShellGate.swift`, `SignalOperatorToolHandler.swift`, `hook_client.py`, `hooks_server.py`,
     `operator_mcp.py`, `operator_session.py`, `helper_tabs.py`, `rpc_auth.py`, and
     `compat/capabilities.json`.
   - Generated Codex `0.174.0` JSON schemas (`codex app-server generate-json-schema --experimental`)
     in a scratch directory and queried `codex app-server` `config/read` and `hooks/list` on a
     scratch `CODEX_HOME`.
   - Read Antigravity's bundled customization docs (`hooks.md`, `mcp_servers.md`, `plugins.md`,
     `rules.md`) and Pi `1.8.0`'s bundled `docs/mcp.md`.
2. **Claude (`2.1.340`) scratch probe (no iTerm2, scratch `CLAUDE_CONFIG_DIR`, `haiku`):**
   - Launched `claude -p` via a `/bin/sh` `exec claude` wrapper (modeling `WorkerGuardLaunch`'s
     `launch-claude.sh`) with `--mcp-config`, `--strict-mcp-config`, `--allowedTools mcp__probe__*`,
     and recorded the spawned stdio MCP server's PID, PPID, full `ps` ancestor chain, and env vars.
3. **Codex (`0.174.0`) scratch probes (no iTerm2, scratch `CODEX_HOME` and `HOME`, `gpt-6-luna` `low`):**
   - Tested `-c hooks.PreToolUse` with both `on_failure="block"` (snake_case) and
     `onFailure="block"` (camelCase), `command` vs `mcp_tool` handlers, missing/crashing hooks,
     `deny`, `allow` + `updatedInput` command rewrite, and `apply_patch` interception.
   - Tested `-c mcp_servers.aiterm={...}` tool auto-approval under `-c approval_policy="never"`,
     `-c developer_instructions=...` on fresh and `resume` runs, and
     `-c shell_environment_policy.exclude=["AITERM_OPERATOR_TOKEN_FILE"]` with a stable `command`
     hook reading `AITERM_OPERATOR_TOKEN_FILE`.
   - Ran interactive `codex` TUI in a scratch pty (0 model tokens, `--disable mcp_lazy_stdio_startup`)
     in both default mode and `--no-daemon` mode to inspect the spawned stdio MCP server's PPID.
4. **Antigravity (`agy` `1.5.26`) scratch probes (no iTerm2, read-only real `$HOME` with SHA-256
   before/after verification on `~/.gemini/antigravity-cli/settings.json` and
   `~/.gemini/config/{hooks,mcp_config,config}.json`, `gemini-4-hydrogen-low`):**
   - Loaded a per-session plugin via `--add-dir <bundle>` containing
     `.agents/plugins/aiterm-probe/{plugin.json, mcp_config.json, hooks.json, rules/AGENTS.md}`
     alongside `--settings` (`trustedWorkspaces`, `permissions`).
   - Recorded the spawned stdio MCP server's PID/PPID/ancestry and tested `PreToolUse` `allow` +
     `overwrite`, `deny`, and hook crash (`exit 1`) across default mode, `permissions.ask: ["command(*)"]`
     (with `allow`, `auto_approve`, and `permissionOverrides: ["command(*)"]`), and invalid
     `--settings` preset keys.

## Evidence

### 1. Codex `0.174.0` — Full Operator support with fail-closed gate parity

- **Fail-closed `PreToolUse` requires camelCase `onFailure="block"`:**
  - `on_failure="block"` (snake_case) is silently ignored and **fails open** (`CRASHME_FILE` and
    `TOUCH_on_failure` were created when the hook exited 1 or pointed at a missing binary).
  - `onFailure="block"` (camelCase) is strictly **fail-closed**: a missing binary or failed hook
    logs `Command blocked by PreToolUse hook: PreToolUse hook failed. This hook is configured to
    block continuation on failure.` and blocks execution (`TOUCH_onFailure` was **not** created).
- **`PreToolUse` `command` wire format matches Claude's:**
  - Stdin carries `tool_name` (`"Bash"`, `"apply_patch"`, `"mcp__aiterm__<tool>"`, etc.),
    `tool_input` (`{"command": "..."}` for `Bash`), and `cwd`.
  - Stdout accepts Claude's exact `hookSpecificOutput` JSON:
    - `permissionDecision: "deny"` blocks `Bash` (`DENYME_FILE` not created) and blocks
      `apply_patch` (`PATCH.txt` not created).
    - `permissionDecision: "allow"` with `updatedInput: {"command": "..."}` rewrites and executes
      the rewritten shell command (`GATE_REWRITTEN_OK`).
  - Note: `type="mcp_tool"` on `PreToolUse` intercepted calls and failed closed on error, but
    blocked even on `allow` responses; `type="command"` worked cleanly for `allow`, `updatedInput`
    rewrite, `deny`, and `onFailure="block"`.
- **Stable hook hash across generation rotations + isolated credential env:**
  - `hooks/list` hashes the `-c hooks.PreToolUse` command string under
    `/<session-flags>/config.toml:pre_tool_use:0:0`.
  - Keeping the `command` string constant (pointing to `hook_client.py` reading the generation's
    credential file path from `AITERM_OPERATOR_TOKEN_FILE`) keeps the hook hash constant across
    Operator generations so the user trusts the hook once rather than on every renewal.
  - `-c shell_environment_policy.exclude=["AITERM_OPERATOR_TOKEN_FILE"]` strips
    `AITERM_OPERATOR_TOKEN_FILE` from the model's `Bash` environment (`REWRITTEN_ENV=STRIPPED`)
    while the `PreToolUse` command hook still receives it (`tok_env_present: true`).
- **Tool isolation & write blocking without `--ignore-user-config`:**
  - `--ignore-user-config` exists only on `codex exec`, not the interactive TUI.
  - With `matcher=""` on `hooks.PreToolUse` (`onFailure="block"`), the gate intercepts **every**
    tool call: allows `mcp__aiterm__*`, routes `Bash` to `/operator/gate`, and hard-denies
    `apply_patch` and every other tool (including any foreign user MCP server tools), giving parity
    with Claude's `--tools Read,Grep,Glob,Bash` + `--strict-mcp-config`.
- **Per-session MCP, folder trust & brief injection:**
  - `-c mcp_servers.aiterm={command=..., args=[..., "--token-file", "<gen>/token"], enabled=true, required=true}`
    with `-c approval_policy="never"` auto-approves `mcp__aiterm__*` calls with no user prompt.
  - `-c projects={"<physical-path>"={trust_level="trusted"}}` (inline TOML table syntax; dotted key
    with quotes leaves literal quotes in the key name) trusts `operators/operator` per session via
    `config/read` with zero edits to `~/.codex/config.toml`.
  - `-c developer_instructions="..."` injects the Operator brief on fresh sessions (`MARKER_V1`).
    `codex exec resume` preserves the saved thread's original instructions (`MARKER_V1`), which
    matches AiTerm's existing contract where `run_status.standingInstructions` carries live rule
    updates and brief/policy upgrades renew the Operator session.

### 2. Antigravity (`agy` `1.5.26`) — Per-session MCP works, but NO fail-closed shell gate

- **Zero global mutation:** SHA-256 of `~/.gemini/antigravity-cli/settings.json` and
  `~/.gemini/config/{hooks,mcp_config,config}.json` remained byte-identical across every run.
- **Per-session MCP & brief via `--add-dir` plugin:**
  - `--add-dir <bundle>` containing `.agents/plugins/<name>/{plugin.json, mcp_config.json, hooks.json, rules/AGENTS.md}`
    loaded the stdio MCP server, `PreToolUse` hook, and `AGENTS.md` instructions (`GIRAFFE77`) per
    session with zero global config edits.
  - `permissions.allow: ["mcp(*)"]` auto-approved the plugin MCP server; `permissions.deny: ["write_file(*)"]`
    blocks file writes.
- **No fail-closed `PreToolUse` shell gate in `agy 1.5.26`:**
  - Bundled `hooks.md` documents that user and workspace `PreToolUse` hooks **fail open** on
    non-zero exit, missing binary, timeout, or invalid JSON (only organization-required hooks and
    MCP/SDK policy hooks are fail-closed).
  - Verified live:
    - In default mode (no `permissions.ask`), `PreToolUse` `allow` + `overwrite` (`AGY_REWRITTEN_OK`)
      and `deny` (`DENYME_FILE` not created) worked, **but** a hook crash (`exit 1`) failed open and
      executed `touch CRASHME_FILE` (`CRASHME_FILE_EXISTS: True`).
    - Adding `permissions.ask: ["command(*)"]` caught the crashed hook (`CRASHME_FILE_EXISTS: False`),
      **but** `permissions.ask` also overrode `PreToolUse` `decision: "allow"`,
      `decision: "auto_approve"`, and `permissionOverrides: ["command(*)"]` — blocking every gated
      command from running automatically.
    - Session `--settings` rejected `agentControls` and `permissionPreset` as unknown settings.
  - Consequently, `agy 1.5.26` cannot provide fail-closed `operator.gate` parity with Claude and
    Codex. The only fail-closed Operator mode on `agy 1.5.26` would hard-deny all shell commands
    (`permissions.deny: ["command(*)", "write_file(*)", "unsandboxed(*)", "url(*)"]`), leaving
    read-only file tools + MCP only (no gated shell).

### 3. Pi (`1.8.0`)

- `support == .basic`: `delivery.paste`, `delivery.submit`, `launch.worker`, and `worker.reply` are
  all unsupported (no readable input box for `OperatorWaker` or `closeIdle`).
- Pi supports MCP via `pi.registerMcpServer()` in `-e` extensions, so worker/task MCP is technically
  possible, but Pi has no Operator chat or Operator worker role today and keeps its per-session `-e`
  telemetry extension.

### 4. Parent-PID caller identity — Works across all three full-support harnesses

Every tested harness spawned its stdio MCP server (`python3`) as a **direct child** of the agent
CLI process:

| Harness | Launch mode | MCP child → parent | Ancestor chain reaches iTerm2 tab? |
|---|---|---|---|
| Claude `2.1.340` | `/bin/sh launch-claude.sh` (`exec claude`) | `python3 (1294) → claude (1279)` | Yes (`exec` keeps `claude` as tab job PID) |
| Codex `0.174.0` | `codex exec`, default TUI, and `--no-daemon` TUI | `python3 (2522) → codex (2513)` (default TUI); `python3 (2563) → codex (2540)` (`--no-daemon`) | Yes (both TUI modes spawn MCP directly under the TUI PID, not a detached daemon) |
| Antigravity `1.5.26` | `agy` with `--add-dir` plugin `mcp_config.json` | `python3 (1024) → agy (998)` | Yes (direct child of `agy`) |

`daemon/aitermd/rpc_auth.py` (`peer_identity` via `LOCAL_PEERPID` + `getpeereid` on macOS,
`SO_PEERCRED` on Linux) and `helper_tabs.py` (`_owner` walking `parents` up to 64 hops against
`SessionInfo.job_pid` / `iterm_job_pid`) therefore resolve the owning task/tab reliably across
Claude, Codex, and Antigravity.

## Recommendation

1. **Operator support in step 7: Claude + Codex (full parity: `launch.operator`, `operator.tools`,
   `operator.gate`).** Codex `0.174.0` achieves full fail-closed parity via a single stable
   `-c hooks.PreToolUse` command hook (`matcher=""`, `onFailure="block"`) reading
   `AITERM_OPERATOR_TOKEN_FILE` (excluded from model `Bash` via `shell_environment_policy.exclude`),
   denying `apply_patch` and foreign tools, allowing `mcp__aiterm__*`, and routing `Bash` through
   `/operator/gate`, alongside `-c mcp_servers.aiterm` with generation-scoped `--token-file` and
   `-c developer_instructions`.
2. **Antigravity (`agy` `1.5.26`):** Keep `operator.gate` unsupported until `agy` adds fail-closed
   user/workspace `PreToolUse` hooks; decide during grilling whether `agy` stays out of Operator
   support altogether in step 7 or gains a shell-disabled (`command(*)` denied) Operator mode.
3. **Pi (`1.8.0`):** Keep `support == .basic` (`launch.operator`, `operator.tools`, `operator.gate`
   unsupported).
4. **Parent-PID worker MCP:** Authorize `/worker` (or `/mcp`) worker-reporting tool calls in
   `hooks_server.py` using kernel `peer_identity(sock)` + `helper_tabs.py`'s ancestor walk to the
   tab's `SessionInfo` (`job_pid` / `iterm_job_pid`), reusing the exact trust model already proven
   for `helper.openTab` and `helper.reportUsage`.

## Open points

- **Codex interactive TUI folder trust on `operators/operator`:** Verified `codex exec` and pty
  startup; interactive Codex Operator launch should either write trust for `operators/operator`
  (as Claude's `trustRunFolder` does) or confirm `--cd` / config trust entry (`[projects."..."]
  trust_level = "trusted"`) so the Operator chat never stops on a folder-trust prompt.
- **Exact Codex minimum version for `PreToolUse` `onFailure="block"`:** Confirmed working on
  `0.174.0`; gate minimum version check for Codex Operator at `0.174.0` (analogous to Claude's
  `2.1.295`).
- **Agy `mcp(...)` per-server allow rule target name** (only relevant if `agy` gains shell-disabled
  Operator mode): plugin-scoped server naming (`mcp(<plugin>_<server>/*)` vs `mcp(<server>/*)`)
  needs one check so foreign user MCP servers can be denied while allowing `aiterm`.
