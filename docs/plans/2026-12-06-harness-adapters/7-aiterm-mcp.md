# 7. AiTerm MCP for every harness

Input: [Operator MCP, fail-closed gates, and parent-PID caller identity](../../research/2026-12-09-operator-mcp-gates.md)
(adopted with this plan, force-added past the `docs/research/` ignore rule).

## Goal

- **Multi-harness Operator with fail-closed parity (Claude + Codex):** Move Claude-specific Operator
  launch, gate, folder-trust, version-check, and client-file logic behind `Harness`, and add full
  Codex Operator support (`launch.operator`, `operator.tools`, `operator.gate`) with per-session
  MCP injection, generation-scoped immutable credentials, fail-closed `PreToolUse` gating
  (`onFailure: "block"`), write/foreign-tool blocking, and an Operator Agent picker in
  **Settings › Operator** (designed on `docs/design/design-system.html`'s Proposals tab before Swift
  UI changes). Keep Antigravity and Pi `unsupported` for Operator in step 7.
- **Parent-PID worker MCP reporting (`/worker`):** Expose one tokenless, kernel-peer-PID-authenticated
  AiTerm MCP endpoint (`/worker`) with a `worker_report` tool injected per session on Claude, Codex,
  and Antigravity Operator worker launches, letting workers report structured questions or turn
  summaries directly to their owning task/tab while keeping existing hooks, `helper_tabs` RPCs, and
  `WorkerTranscript` / `Question:` reading as automatic fallback.
- **Shrink the boundary guard:** Remove `OperatorLaunch.swift` from
  `app/Tests/AiTermTests/AgentBoundaryTests.swift`'s allowlist (11 → 10 files) while keeping
  `daemon/tests/test_agent_boundary.py`'s allowlist unchanged (zero growth).
- **Compatibility coverage:** Add Claude + Codex Operator templates and capture turns (`launch.operator`,
  `operator.tools`, `operator.gate`), keeping `scripts/compat-check.sh --judge-only` green (any
  live capture runs only on the maintainer's explicit yes).

## Approach

### Decided while grilling

- **Operator harness scope: Claude + Codex (full parity), keeping Antigravity and Pi unsupported.**
  - Our 2026-12-09 probe proved Codex `0.174.0` achieves full fail-closed parity with Claude Code
    `2.1.295+` via camelCase `onFailure="block"` on `hooks.PreToolUse` (snake_case `on_failure`
    fails open), Claude-identical `PreToolUse` stdin/stdout JSON (`hookSpecificOutput` with
    `permissionDecision` and `updatedInput.command`), `apply_patch` and foreign-tool interception,
    and per-session `-c mcp_servers.aiterm` / `-c developer_instructions` / `-c projects`.
  - Antigravity `1.5.26` supports per-session plugin MCP via `--add-dir`, **but** user/workspace
    `PreToolUse` hooks fail open on crash/timeout (both documented in `hooks.md` and proved live),
    while `permissions.ask: ["command(*)"]` blocks `PreToolUse` `allow`, `auto_approve`, and
    `permissionOverrides`, and `--settings` rejects `permissionPreset`/`agentControls`. Antigravity
    therefore stays `unsupported` for Operator until it supports fail-closed user/workspace hooks.
  - Pi `1.8.0` stays `support == .basic` (no readable input box for `OperatorWaker`/`closeIdle` and
    no workers), so `launch.operator`, `operator.tools`, and `operator.gate` stay `unsupported`.
- **Codex Operator gate, trust, credential scoping, and tool isolation:**
  - **Minimum version:** Gate Codex Operator at `>= 0.174.0` (analogous to Claude's `>= 2.1.295`),
    dispatched neutrally through `Harness.operatorMinimumVersion` / `Harness.supportsOperatorVersion(_:)`.
  - **Per-session MCP server:** `-c mcp_servers.aiterm={command, args: ["-I", "<hook_client.py>", "mcp", "--socket", "<sock>", "--route", "/operator", "--token-file", "<credentials/<id>/<gen>/token>"], enabled=true, required=true}` with `-c approval_policy="never"` and `-c sandbox_mode="danger-full-access"` so `mcp__aiterm__*` and gate-approved `Bash` commands execute without interactive prompts while the fail-closed `PreToolUse` gate governs every tool call.
  - **Fail-closed `PreToolUse` gate with stable hook hash across generations:**
    - `-c hooks.PreToolUse=[{matcher="", hooks=[{type="command", command="<python> -I <hook_client.py> gate --socket <sock> --route /operator/gate --token-file-env AITERM_OPERATOR_TOKEN_FILE --shell-tool Bash --allow-tool-prefix mcp__aiterm__", timeout=240, onFailure="block"}]}]`.
    - Because the command string contains no generation UUID or counter, Codex's `[hooks.state]`
      SHA-256 hash under `/<session-flags>/config.toml:pre_tool_use:0:0` stays constant across every
      generation rotation, renewal, and restart (the user trusts it once, never again on renewal).
    - `AITERM_OPERATOR_TOKEN_FILE` points to the immutable `credentials/<id>/<gen>/token` file,
      scoped to the launch command inside `credentials/<id>/<gen>/launch.sh`, and stripped from the
      model's own `Bash` environment via `-c shell_environment_policy.exclude=["AITERM_OPERATOR_TOKEN_FILE"]`
      (proved live: the `PreToolUse` hook receives it while model `Bash` sees it unset).
    - Neutral tool-policy flags on `hook_client.py gate`: when `--shell-tool` / `--allow-tool-prefix`
      are supplied, `hook_client.py` allows tools matching an allowed prefix (`mcp__aiterm__*`),
      forwards only the shell tool (`Bash`) to `/operator/gate` (returning Claude-compatible
      `PreToolUse` allow/deny/`updatedInput` JSON, failing closed on missing/revoked token, daemon
      outage, or invalid response), and immediately denies every other tool (`apply_patch`, foreign
      user MCP tools, write tools) — achieving parity with Claude's `--tools Read,Grep,Glob,Bash`
      and `--strict-mcp-config` without touching `~/.codex/config.toml`.
  - **Per-session folder trust & brief:** `-c projects={"<physical operators/operator>"={trust_level="trusted"}}`
    avoids mutating `~/.codex/config.toml` and prevents a folder-trust prompt;
    `-c developer_instructions=<brief>` injects `configuredBrief(instructions:)` on fresh launches
    (live standing-instruction updates reach resumed chats through `run_status.standingInstructions`,
    matching Claude).
  - **Session telemetry composition:** When launching a Codex Operator without a `.current` global
    Codex driver, `CodexHarness` composes Codex's six session telemetry hooks and `aiterm_hooks`
    beside `hooks.PreToolUse` and `mcp_servers.aiterm` inside `credentials/<id>/<gen>/launch.sh`
    (sourced via `. '<relative-launch.sh>'` so shell aliases/functions are preserved and command
    length stays well under `MAX_CANON`). `CodexAppServer.sessionHooksTrusted` / `Harness.operatorUnreadyReason`
    checks Codex's Operator `PreToolUse` hook trust (plus session telemetry hooks when injected)
    off `@MainActor`, surfacing an actionable readiness note without blocking manual row-click
    first-time trust.
  - **Claude Operator composition:** `ClaudeHarness` owns Claude's existing `--mcp-config`,
    `--strict-mcp-config`, `--tools Read,Grep,Glob,Bash`, `--disallowedTools`, `--allowedTools`,
    `--settings <clientFolder>/gate.json` (merging session `statusLine` when a session bundle is
    available and composing `--plugin-dir sessions/claude-plugin` so Claude Operator also works
    without a global driver), `--append-system-prompt-file`, and `trustRunFolder`.
- **Parent-PID worker MCP reporting (`/worker`, `worker_report`) complementing transcript fallback:**
  - **Shared caller resolver:** Extract kernel peer-PID + ancestor-walk tab lookup
    (`resolve_tab_caller`, max 64 hops, UID check against `os.geteuid()`, nearest `SessionInfo`
    matching `iterm_job_pid` or `job_pid`) from `daemon/aitermd/helper_tabs.py` into a shared module
    (`daemon/aitermd/caller_identity.py`) used by both `HelperTabs` (RPC) and `WorkerMcpRoute`
    (`/worker`). Our 2026-12-09 probe confirmed Claude (via `launch-claude.sh`), Codex (`exec`,
    default TUI, and `--no-daemon` TUI), and Antigravity all spawn stdio MCP servers as direct
    children of the tab's CLI PID.
  - **Tokenless `/worker` MCP route:** Served on `HookServer` (`hooks_server.py`) via
    `daemon/aitermd/worker_mcp.py`. `HookServer` reads kernel peer credentials via
    `rpc_auth.peer_identity(writer.get_extra_info("socket"))` (failing closed when unavailable or
    wrong UID). The caller passes no task or tab ID and holds no token (`hook_client.py` refuses
    Bearer credentials on `/worker`). Only tagged non-helper task tabs (`task_id` present,
    `project_id`/`terminal_id` absent, `tab_key` either `None` or starting with `"worker:"`) are
    authorized; helper tabs (`psg-review-*`), terminals, and foreign processes are refused.
  - **Single `worker_report` tool with per-call turn identity:** Accepts `kind`
    (`"question" | "summary"`), `text` (non-empty, capped at 16 KiB), and optional `choices` (list
    of non-empty strings, capped, for `kind == "question"`), with `additionalProperties: false`.
    Each accepted call receives a unique daemon-assigned `reportId` (`<prefix>-<monotonic_seq>`,
    matching `OperatorRoute`'s per-lifetime prefix) and computes a SHA-256 `fingerprint` over
    `(reportId, session_id, conversation_id, kind, text, choices)` — matching `WorkerTranscript`'s
    per-record fingerprinting so repeating the exact same question text in a later turn always gets
    a distinct identity and never reuses an earlier question's `QuestionRounds` / Oracle / referral
    binding. Broadcasts additive daemon event `worker.report` (`protocol.WORKER_REPORT`, carrying
    `reportId`, `sessionId`, `taskId`, `tabKey`, `conversationId`, `kind`, `text`, `choices`,
    `fingerprint`) to authenticated app connections, and replies `{"ok": true, "recorded": true}`.
  - **Per-session worker injection:** `WorkerGuardLaunch` + `Harness` inject the `/worker` stdio MCP
    server (`python3 -I hook_client.py mcp --socket <sock> --route /worker`) on Operator worker
    launches only (zero extra MCP process or context cost on manual tasks):
    - Claude: writes `<guardFolder>/worker-mcp.json` and passes `--mcp-config <path>` +
      `--allowedTools mcp__aiterm_worker__worker_report` via `workerGuardShimArguments` (never
      `--strict-mcp-config`, so user MCP servers stay intact).
    - Codex: passes `-c mcp_servers.aiterm_worker={command, args, enabled=true, required=false}` via
      `workerGuardShimArguments`.
    - Antigravity: writes `<guardFolder>/agy-policy/.agents/plugins/aiterm-worker/{plugin.json, mcp_config.json}`
      under the existing `--add-dir <guardFolder>/agy-policy`.
  - **App handling, durable restart recovery, turn-scoped lifetime, read path, & fallback across turns:**
    - Active MCP reports are persisted on `SignalTask.workerReports: [String: SavedWorkerReport]?`
      (keyed by tab name, omitted when empty, carrying `reportId`, `sessionId`, `conversationId`,
      `text`, `fingerprint`, `settled: Bool`, `baselineTranscriptFingerprint`, and
      `transcriptFingerprint` in workspace format `3.12.0`) and mirrored in
      `SignalWorkerIO` so an accepted MCP question and its exact fingerprint survive both app and
      daemon restarts without losing `QuestionRounds` or `OperatorUserDecisions` bindings:
      - `SignalOperatorController` hands each `worker.report` event to `SignalWorkerIO.receiveReport(_:)`,
        which reads the conversation's current `lastReply.fingerprint` off `@MainActor` (falling back
        to `pendingReplies[tab]?.fingerprint`, then `""`), then delegates to
        `recordReport(_:baselineOverride:)` (which tests also call directly) after re-checking live
        session, task, tab, and `SignalClaim`. It formats `question` (canonical `Question:` + choices)
        or `summary` into `SavedWorkerReport` (`settled = session.state.turnEnded`,
        `baselineTranscriptFingerprint`), saves it onto `task.signalTask?.workerReports?[tab]`
        (clearing a matching `pendingReplies[tab]` when fingerprint differs and flushing the workspace
        before waking), populates `replies[taskId][tab]` and `read[taskId][tab] = conversation`, and
        fires `onTurn(taskId)` to wake the Operator. On the live turn-end edge
        (`handleLiveSessionsChanged()`), an unsettled report is marked `settled = true` synchronously
        before scheduling reconciliation so an immediate `.working` reply clears it even if reconcile
        is busy.
      - **Same-turn preservation & delayed transcript flushes:** `SavedWorkerReport` persists
        `baselineTranscriptFingerprint` (the transcript's `lastReply.fingerprint` before the report's
        closing line landed) and `transcriptFingerprint` (locked to the first transcript reply
        differing from `baselineTranscriptFingerprint` once the turn ends). While a report is not yet
        settled (or settled while the closing assistant line has not yet flushed to disk, as in
        Antigravity's derived `transcript.jsonl`), `refreshTurns()` marks it `settled = true` on turn
        end, locks `transcriptFingerprint` on the first closing-line change, and **never** overwrites
        `replies[taskId][tab]` with the turn's closing transcript record.
      - **Restart recovery:** On startup / first `refreshTurns()`, `SignalWorkerIO` holds each
        persisted **settled** `SavedWorkerReport` as unverified (`questionUnread == true`,
        `OperatorUserDecisions` `.unknown` so saved decisions stay preserved but not approvable on
        the initial `sessions.snapshot`) until `refreshTurns()` validates it against current
        stage/ownership (`SignalClaim`), live `sessionId`, `conversationId`, and transcript
        fingerprint (`anchored` matching `lastReply`, or unchanged from
        `baselineTranscriptFingerprint` if no closing line existed), waiting rather than clearing
        while an Antigravity tab is still uncorroborated after a daemon restart. Once validated,
        `question()`, `read()`, `answer_worker`, and pending `OperatorUserDecisions` resume with
        their exact binding; any stale or **unsettled** pre-quit report is dropped so offline turns
        never resurrect a stale report or expose an obsolete decision for approval.
      - **Explicit turn boundaries:** An active MCP report (in memory and persisted on `SignalTask`)
        is cleared when a new turn or stage begins: (a) `SignalWorkerIO` dispatches a new prompt
        (`launch`, `message`, `control(..., resuming: true)`, `openTab`), which clears both
        `replies[taskId][tab]` and `workerReports[tab]` after recording `pendingReplies` from the
        latest transcript baseline; (b) a `settled` report observes the same tab re-enter `.working`
        or start background work (immediately on live session events via
        `handleLiveSessionsChanged()` as well as on `refreshTurns()`, while waiting for uncorroborated
        daemon-restarted tabs); (c) a later turn changes `lastReply.fingerprint` past the report's
        locked `transcriptFingerprint` (catching fast unseen turns and offline turns across restarts
        in both `refreshTurns()` and `read(_:)`); (d) `sessionId` or `conversationId` changes, or an
        unsettled report is left over from a prior app launch; (e) a newer `worker_report` arrives;
        or (f) the stage advances, finishes, or is taken over. Once cleared, the next turn cleanly
        reads from `WorkerTranscript` if the worker does not call `worker_report`.
      - **Operator read path (`read_task` & completion review):** `SignalWorkerIO.read(_:)`
        captures each tab's validated active (or recovered) MCP report on `@MainActor` (matching
        `(sessionId, conversation)`) and prefers its text as `lastMessage`, falling back to
        `TranscriptLocator` only when no active MCP report stands for that tab — so `read_task` and
        completion review always see MCP-reported questions and summaries even when no transcript
        exists or the transcript ends with a closing line.
    - Existing hooks, Codex `/mcp`, and `helper_tabs` RPCs remain untouched.
- **Settings › Operator UI & saved workspace (`state.json` `3.7.0` → `3.12.0`):**
  - **UI change via Design System Proposals first:** Before changing `OperatorSettingsPane.swift` or
    re-recording `SignalSettingsSnapshots`, slice `7e` draws options for the Operator Agent picker
    (matching `OracleGroup`'s `Agent | Model | Reasoning` row and neutral/selected-agent copy) on
    `docs/design/design-system.html`'s **Proposals** tab using the `design-system` skill and waits
    for the maintainer's pick.
  - **`OperatorProfile` (`UserDefaults`):** Adds `agent: AgentKind` (defaulting to
    `AgentKind.operatorAgent` when absent in legacy saved UserDefaults JSON so existing Claude
    profiles migrate silently).
  - **`OperatorSession` (`state.json`):** Adds required `agent: AgentKind` so the persisted session
    records which harness owns its open window and conversation. Switching the Operator's agent in
    Settings › Operator triggers the existing safe lifecycle handover (`.closing(then: .renew)` using
    `session.agent` to match and close the running tab, revoking the old generation, then opening the
    new harness on `profile.agent` — never mis-adopting a Claude tab as Codex or crossing
    conversation IDs).
  - **Versioned update script (`3.12.0`):** Latest tag is `v3.11.0`, so `Update3_12_0.swift`
    backfills `operatorSession.agent` with `AgentKind.operatorAgent.rawValue` (using the `Harnesses/`
    helper rather than a raw `"claude"` literal, keeping `Update3_12_0.swift` out of
    `AgentBoundaryTests.swift`'s allowlist), paired with `docs/release-notes/2026-12-operator-mcp.md` per
    `docs/workflow/release.md` and a deliberate update to `Fixtures/operator-signals/state.json` +
    `PROVENANCE.md`.
- **Goldens & compatibility captures:**
  - `operator-signals/brief.md`, `operator-signals/tools.json`, and all existing `daemon/tests/wire/`
    goldens remain **byte-equal**.
  - Add one new additive wire golden for `worker.report` (`daemon/tests/wire/event.worker.report.json`
    + `manifest.json` event registration).
  - Add Claude + Codex Operator templates/launch entries in `compat/launch.json` and `compat/drivers/`,
    Operator capture turns in `daemon/tools/compat_capture.py`, and update `compat/capabilities.json`
    + `CapabilitiesManifest.fallback` so `codex` gains `native` on `launch.operator`, `operator.tools`,
    and `operator.gate` alongside `claude`. Verify with `scripts/compat-check.sh --judge-only`; any
    live `scripts/compat-check.sh` capture runs only after explicit maintainer approval.

### Defaults chosen without asking

- **All Operator preparation and readiness probes run off `@MainActor`:** `OperatorLaunch.prepare`
  (file writes, Claude trust lock, Codex launch script) and `Harness.operatorUnreadyReason`
  (`CodexAppServer.sessionHooksTrusted`) run inside `BackgroundWork.run`.
- **Preserve shell aliases & functions on Operator launches:** `OperatorLaunch.typed` sources
  `credentials/<id>/<gen>/launch.sh` via `. '<relative-path>'` (matching step 6's `codex-launch.sh`)
  or `eval "$(command cat ...)"`, never `env <cli>` or `/bin/sh` `exec <cli>`, keeping the CLI as
  the direct foreground child of the iTerm2 tab shell.
- **Query writer follows `OperatorProfile.agent`:** `QueryWriter`, `QueryWriterRunner`, and
  `SignalTriggerStep` run `profile.agent.harness.readOnlyHeadless` and display `profile.agent.shortName` /
  `displayName` rather than hardcoding `AgentKind.operatorAgent`.
- **Keep `OperatorLaunch.needsClientReload(home:)` harness-aware:** Check `session.json` + `token` +
  legacy top-level files and the active harness's expected client files (so a Codex Operator folder
  without Claude's `mcp.json`/`gate.json` never falsely triggers reload warnings).
- **Keep this slice file and code comments true as implementation proceeds**, and log any one-to-one
  test rewrites in `build/step-7/rewrites.md`.

### Slices

Each slice leaves the daemon and app working, `scripts/test.sh` green, and both boundary guards
green (never growing; shrinking `AgentBoundaryTests.swift` in `7b`).

- **7a. Baseline, shared parent-PID resolver, `/worker` MCP route, Swift wire decoding, and neutral `hook_client.py` extensions.**
  - Run `scripts/compat-check.sh --judge-only` and save stdout and `build/compat-check/matrix.json`
    to `build/step-7/judge-before.{txt,json}`.
  - Extract kernel peer-PID + ancestor-walk tab lookup from `daemon/aitermd/helper_tabs.py` into
    `daemon/aitermd/caller_identity.py` (`resolve_tab_caller`, reused by `HelperTabs`).
  - Add `daemon/aitermd/worker_mcp.py` (`WorkerMcpRoute` serving `/worker` with the single
    `worker_report` tool, validating kernel `Caller` UID + tagged non-helper task tab ancestry,
    assigning a unique monotonic `reportId` per call and computing a SHA-256 `fingerprint` over
    `(reportId, session_id, conversation_id, kind, text, choices)`, broadcasting
    `protocol.WORKER_REPORT`).
  - Wire `worker_route` into `daemon/aitermd/hooks_server.py` (reading `rpc_auth.peer_identity` on
    accepted socket, failing closed on lookup/UID error) and `daemon/aitermd/service.py`; add
    `WORKER_REPORT = "worker.report"` to `daemon/aitermd/protocol.py` and an additive wire contract
    golden under `daemon/tests/wire/` (all existing wire goldens byte-equal).
  - Add the matching additive Swift wire contract in the same slice so `WireContractTests.theAppNamesWhatTheDaemonNames`
    stays green after `7a`: `DaemonEventName.workerReport`, `WorkerReport`, `DaemonEvent.workerReport`,
    `DaemonClient.decodeEvent`, and `WireContractTests.swift` (ignored harmlessly in
    `AppController` / `SignalOperatorController` until `7d`).
  - Extend `daemon/aitermd/hook_client.py` neutrally:
    - add `/worker` to `ROUTES` (refusing `token` on `/worker`);
    - add `--token-file-env <VAR>` option (so a stable gate hook command resolves the generation's
      credential file from an environment variable while keeping existing `--token-file` unchanged);
    - add optional `--shell-tool <NAME>` and repeatable `--allow-tool-prefix <PREFIX>` on `gate`
      mode (allowing matching prefixes, forwarding only the shell tool to `/operator/gate`, denying
      all other tools locally with valid `PreToolUse` deny JSON, still failing closed on missing
      token / malformed stdin / daemon outage; zero new agent or event literals, keeping
      `test_agent_boundary.py` allowlist identical).
  - Add/update tests in `daemon/tests/test_worker_mcp.py`, `daemon/tests/test_hook_client.py`,
    `daemon/tests/test_helper_tabs.py`, `daemon/tests/test_hooks_server.py`,
    `daemon/tests/test_wire_contract.py`, and `app/Tests/AiTermCoreTests/WireContractTests.swift`.
- **7b. Harness Operator adapter seam, fail-closed profile resolution, & Codex Operator launch/gate (Core).**
  - Add `ClaudeConfig.Resolution` (`.resolved(String?)` / `.unavailable`) and `resolve()` in
    `ClaudeConfig.swift` (matching `CodexConfig.swift`) so profile-sensitive Operator preparation
    resolves `CLAUDE_CONFIG_DIR` and `CODEX_HOME` through `HarnessConfig.loginShell` and **fails
    closed** when the login shell is unavailable — never falling back to `~/.claude.json` or
    `~/.codex` on lookup failure.
  - Add neutral Operator adapter hooks on `Harness` (`app/Sources/AiTermCore/Harnesses/Harness.swift`):
    - `operatorMinimumVersion: ReleaseVersion?` and `supportsOperatorVersion(_ version: String?) -> Bool`;
    - `prepareOperatorLaunch(_ context: OperatorLaunchContext) throws -> OperatorLaunch.AdapterResult`;
    - `operatorExpectedClientFiles: [String]`;
    - `operatorUnreadyReason(home:endpoint:runtime:locate:) -> String?`.
  - Implement Claude's Operator adapter in `ClaudeHarness.swift` (moving `trustRunFolder` — now
    failing closed when `config.claude.resolve() == .unavailable` — `mcp.json`, `gate.json`,
    `shellDenials`, and launch words out of `OperatorLaunch.swift`, and composing session-bundle
    hooks/statusLine when provided).
  - Implement Codex's Operator adapter in `CodexHarness.swift` + `CodexHookConfig.swift`
    (minimum version `0.174.0`, failing closed when `config.codex.resolve() == .unavailable`,
    `-c mcp_servers.aiterm`, stable `-c hooks.PreToolUse` with `matcher=""`, `onFailure="block"`,
    `--token-file-env AITERM_OPERATOR_TOKEN_FILE`, `--shell-tool Bash --allow-tool-prefix mcp__aiterm__`,
    `-c shell_environment_policy.exclude=["AITERM_OPERATOR_TOKEN_FILE"]`,
    `-c projects={"<physical-folder>"={trust_level="trusted"}}`, `-c developer_instructions`,
    `-c approval_policy="never"`, `-c sandbox_mode="danger-full-access"`, composing session telemetry
    flags when no `.current` global Codex driver is installed, and `CodexAppServer.sessionHooksTrusted`
    checking the Operator `PreToolUse` hook hash for `operatorUnreadyReason`).
  - Refactor `OperatorLaunch.swift` to delegate all harness-specific steps through `Harness` and
    remove `OperatorLaunch.swift` from `app/Tests/AiTermTests/AgentBoundaryTests.swift` (11 → 10 files).
  - Extend `daemon/tests/operator_client_probe.py`, `app/Tests/AiTermCoreTests/ClaudeConfigTests.swift`,
    and `app/Tests/AiTermCoreTests/Operators/SignalOperatorLaunchTests.swift` to verify **both**
    Claude and Codex generated configs: generation-scoped credentials, credential rotation, daemon
    restart, fail-closed login-shell unavailability for both `CLAUDE_CONFIG_DIR` and `CODEX_HOME`,
    fail-closed gate denial on outage/malformed response/revoked token/missing script, write and
    foreign-tool denial on Codex (`apply_patch`, `mcp__foreign__tool`), `AITERM_OPERATOR_TOKEN_FILE`
    env resolution, and zero decoy bytes.
- **7c. `OperatorProfile.agent`, `OperatorSession.agent`, `Update3_12_0.swift`, and multi-harness Operator runtime (no UI changes).**
  - Add `agent: AgentKind` to `OperatorProfile` (`UserDefaults`, custom `init(from:)` defaulting
    missing `agent` in pre-existing saved defaults to `AgentKind.operatorAgent`). Update
    `OperatorProfileStore.operatorDefault(for:models:defaults:)` to resolve per agent.
  - Add required `agent: AgentKind` to `OperatorSession` and optional
    `workerReports: [String: SavedWorkerReport]?` (omitted when empty) to `SignalTask` (`state.json`
    format `3.12.0`):
    - add `app/Sources/AiTermCore/Updates/Scripts/Update3_12_0.swift` filling
      `operatorSession.agent` with `AgentKind.operatorAgent.rawValue` (zero raw agent literals);
    - register `.update3_12_0` in `UpdateScripts.all`;
    - write `docs/release-notes/2026-12-operator-mcp.md` per `docs/workflow/release.md`;
    - update `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/state.json` and
      `PROVENANCE.md` deliberately (keeping `brief.md` and `tools.json` byte-equal);
    - create `app/Tests/AiTermCoreTests/Updates/Update3_12_0Tests.swift` and update
      `app/Tests/AiTermCoreTests/Updates/WorkspaceUpdaterTests.swift` and
      `app/Tests/AiTermCoreTests/Operators/SignalSavedFormatTests.swift`.
  - Update `OperatorChat`, `OperatorSessionKeeper`, `SignalOperatorController`,
    `SignalOperatorToolHandler`, `OperatorPorts`, `SignalReadiness`, `QueryWriter`,
    `QueryWriterRunner`, `SignalTriggerStep`, `SignalSidebar`, `SidebarProjection`, and `SignalRows`
    to use `session.agent` (for live tab matching, closing, and sidebar row icon of a running chat)
    and `profile.agent` (for opening, version checking, readiness, and query writing):
    - when `profile.agent != session.agent` on an open chat, `OperatorChat.prepareSecurity()`
      transitions `session.lifecycle` to `.closing(then: .renew)`, closing and revoking the old
      harness cleanly before opening the replacement harness with `session.agent = profile.agent`;
    - `OperatorChat.checkedVersion` uses `profile.agent.harness.supportsOperatorVersion(_:)` and
      neutral version wording naming the selected harness and its minimum version;
    - `SignalReadiness` checks the selected Operator harness's installation and `operatorUnreadyReason`.
  - Keep `OperatorSettingsPane.swift` and all UI snapshots byte-unchanged in `7c`.
  - Add/update tests in `app/Tests/AiTermCoreTests/Operators/OperatorProfileStoreTests.swift`,
    `app/Tests/AiTermCoreTests/Operators/QueryWriterTests.swift`,
    `app/Tests/AiTermTests/Operators/SignalOperatorLifetimeTests.swift`,
    `app/Tests/AiTermTests/Operators/SignalSessionKeeperTests.swift`,
    `app/Tests/AiTermTests/Operators/SignalControllerTests.swift`,
    `app/Tests/AiTermTests/Operators/OperatorVersionRecheckTests.swift`,
    `app/Tests/AiTermTests/Operators/QueryWriterRunnerTests.swift`,
    `app/Tests/AiTermTests/SignalReadinessTests.swift`, and
    `app/Tests/AiTermTests/Operators/SignalJourneyTests.swift`.
- **7d. Per-session worker MCP injection and `worker.report` handling in App.**
  - Extend `Harness.workerGuardSetup` / `workerGuardShimArguments` and `WorkerGuardLaunch` to accept
    optional `(endpoint: HookEndpoint, runtime: HookClientRuntime)` (defaulting to `nil` in pure
    unit tests without runtime) and inject the `/worker` stdio MCP server on Claude, Codex, and
    Antigravity Operator worker launches.
  - Update `WorkerPrompt.swift` (`askLine`) so workers are told to call `worker_report` (when
    available) and also end with a `Question:` paragraph so a dropped report race still falls back to
    the transcript.
  - Wire `SignalOperatorController` → `SignalWorkerIO.receiveReport(_:)` (reading the conversation's
    pre-report transcript baseline off `@MainActor` before calling `recordReport(_:baselineOverride:)`),
    validating claim/session/tab, persisting `SavedWorkerReport` (`baselineTranscriptFingerprint` +
    `transcriptFingerprint`) onto `SignalTask.workerReports[tab]` with turn-scoped lifetime
    (`settled: false → true` synchronously on turn-end events as well as in `refreshTurns()`,
    preserved across same-turn closing transcript writes including delayed flushes, recovered on
    app/daemon restart while waiting on uncorroborated Antigravity tabs and holding decisions
    `.unknown` until validated, dropping unsettled pre-restart reports, and cleared on outgoing
    `launch`/`message`/`control(resuming:)`/`openTab`, `settled` → `.working` or background work,
    transcript advancement past `transcriptFingerprint`, session/conversation change, stage
    advance/takeover, or a newer report), clearing matching `pendingReplies`, and firing
    `onTurn(taskId)`.
  - Update `SignalWorkerIO.read(_:)` so `read_task` (and completion review via the same read path)
    prefers the validated active (or recovered) MCP report for each tab before falling back to
    `TranscriptLocator`.
  - Add/update tests in `app/Tests/AiTermCoreTests/Operators/WorkerGuardLaunchTests.swift`,
    `app/Tests/AiTermCoreTests/Operators/SignalSavedFormatTests.swift` (round-trip of
    `workerReports`), `app/Tests/AiTermTests/Operators/SignalWorkerIOTests.swift` (including
    restarting `SignalWorkerIO` while an MCP-only question with a closing transcript line awaits an
    answer, verifying preserved fingerprint, `answer_worker`, and `OperatorUserDecisions` binding),
    `app/Tests/AiTermTests/Operators/SignalToolHandlerTests.swift` (proving `read_task` returns an
    MCP-reported question/summary with no matching transcript or a different same-turn closing
    transcript line), `app/Tests/AiTermTests/Operators/SignalQuestionRoundsTests.swift` (proving
    same-turn closing transcript writes preserve the MCP question, repeated identical questions
    across turns get distinct fingerprints/bindings, and MCP ↔ transcript turn transitions work
    cleanly), and `app/Tests/AiTermTests/Operators/SignalJourneyTests.swift`.
- **7e. Settings › Operator Agent picker (Design System Proposal first → Swift UI + Snapshots).**
  - Read `.agents/skills/design-system/SKILL.md`, draw concrete options for the Operator Agent picker
    (`Agent | Model | Reasoning` row matching `OracleGroup`, plus updated Operator help copy and
    readiness/uninstalled states) on `docs/design/design-system.html`'s **Proposals** tab, and pause
    for the maintainer's approval before touching Swift UI or snapshots.
  - After approval, implement the chosen design in `OperatorSettingsPane.swift` and
    `OperatorSettingsModel.swift` (filtering `operatorAgentChoices` to harnesses where
    `harness.supportsOperator` is true — Claude and Codex — plus any currently saved agent; switching
    Operator agent adopts that agent's default model/reasoning and refreshes `/` completions).
  - Update `app/Tests/AiTermTests/OperatorSettingsPaneTests.swift` and `SignalSettingsSnapshots`,
    verify `DesignRulesTests`, remove the implemented proposal from
    `docs/design/design-system.html`, and sync the reference.
- **7f. Compat templates, `compat_capture.py` Operator turns, `compat/capabilities.json`, docs, and full proof.**
  - Update `compat/launch.json` (`codex.operator`, `codex.operatorResume`, updated `claude.operator`,
    worker MCP args) and add Operator templates under `compat/drivers/` (`claude-operator-gate.json`,
    `codex-operator-flags.json`, `worker-mcp.json` / `agy-worker-mcp.json`), pinning them in
    `CompatContractTests.swift`.
  - Update `compat/capabilities.json` and `CapabilitiesManifest.fallback` (`CapabilitiesManifest.swift`):
    - set `codex`'s `launch.operator`, `operator.tools`, and `operator.gate` to `native` with exact
      `via` descriptions;
    - keep honest `untested` reasons on `claude` and `codex` Operator cells (`operatorTools` and
      `operatorGate` capture turns and template checks are wired, awaiting the next live
      `compat-check.sh` capture) and map the template checks as `driver.install` primary /
      Operator `secondary` in `compat/capabilities.json` (`SupportTierTests`, `test_compat_manifest.py`).
  - Add Operator capture turns (`operatorTools`, `operatorGate`) for Claude and Codex in
    `daemon/tools/compat_capture.py` (with `Listener` serving live `OperatorRoute` MCP & gate
    denial) and `TURN_CAPABILITIES` in `daemon/tools/compat_matrix.py`, with unit tests in
    `daemon/tests/test_compat_capture.py` and `daemon/tests/test_compat_matrix.py`.
  - Update `docs/operators.md`, `docs/architecture.md`, `docs/configuration.md`, `docs/testing.md`,
    `docs/daemon-protocol.md`, `daemon/README.md`, `README.md`, and
    `docs/plans/2026-12-06-harness-adapters.md` (linking this slice and marking step 7 done on merge).
  - Save `scripts/compat-check.sh --judge-only` output to `build/step-7/judge-after.{txt,json}` and
    verify zero regressions vs `judge-before` (with Operator cells honestly marked `untested` until
    a live capture executes `operatorTools` and `operatorGate`).
  - Confirm `AgentBoundaryTests.swift` is ≤ 10 files (strictly shrunk from 11), `test_agent_boundary.py`
    is unchanged, and `brief.md`, `tools.json`, and all pre-existing `daemon/tests/wire/` goldens
    are byte-equal.
  - Run `scripts/make-app.sh && scripts/test-app-bundle.sh build/AiTerm.app`.
  - Merge `main` into `feat/step-7` before review; run clean-tree `scripts/test.sh all` (Mac
    unlocked and idle) and verify `python3 scripts/test-history.py require-full` exits 0.
  - Ask the maintainer before running any live `scripts/compat-check.sh` capture.

### Kept as it is

- **Antigravity & Pi Operator support:** Both stay `unsupported` for `launch.operator`,
  `operator.tools`, and `operator.gate` in step 7 (Antigravity lacks fail-closed user/workspace
  `PreToolUse` hooks; Pi is `.basic` without delivery).
- **Operator 13-tool contract & role brief:** `daemon/aitermd/signal_tools.json`,
  `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/tools.json`, and `brief.md` stay
  byte-equal.
- **Existing wire goldens & telemetry hooks:** All pre-existing files in `daemon/tests/wire/`,
  `daemon/tests/fixtures/compat/`, Codex's `/mcp` Stop hook, `helper_tabs.py` RPC methods, and Pi's
  `-e` extension stay intact.
- **No manual-task MCP overhead:** Worker MCP (`/worker`) injects only on Operator worker launches,
  never on ordinary manual tasks.
- **No live compat run without asking:** Live `scripts/compat-check.sh` runs only on explicit yes.

## Files

| File | Change |
|---|---|
| `daemon/aitermd/caller_identity.py` | create: shared kernel peer-PID (`Caller`) + ancestor-walk tab lookup extracted from `helper_tabs.py` |
| `daemon/aitermd/helper_tabs.py` | modify: delegate ancestor-walk tab lookup to `caller_identity.py` |
| `daemon/aitermd/worker_mcp.py` | create: tokenless `/worker` MCP server exposing `worker_report`, authorized solely via kernel peer PID + tagged non-helper task tab, broadcasting `worker.report` |
| `daemon/aitermd/hooks_server.py`, `service.py`, `protocol.py` | modify: wire `worker_route` on `/worker` with kernel `peer_identity(sock)` fail-closed check; add `WORKER_REPORT = "worker.report"` |
| `daemon/aitermd/hook_client.py` | modify: add `/worker` route (refusing tokens), `--token-file-env`, and neutral `--shell-tool` / `--allow-tool-prefix` tool-policy args on `gate` mode (zero new agent/event literals) |
| `app/Sources/AiTermCore/Harnesses/Harness.swift`, `CapabilitiesManifest.swift` | modify: add neutral Operator adapter hooks (`operatorMinimumVersion`, `supportsOperatorVersion`, `prepareOperatorLaunch`, `operatorExpectedClientFiles`, `operatorUnreadyReason`) and update `CapabilitiesManifest.fallback` for Codex Operator |
| `app/Sources/AiTermCore/Harnesses/ClaudeConfig.swift`, `ClaudeHarness.swift`, `CodexHarness.swift`, `CodexHookConfig.swift`, `CodexAppServer.swift`, `AgyHarness.swift` | modify: add fail-closed `ClaudeConfig.Resolution` / `resolve()` (matching `CodexConfig`); implement Claude & Codex Operator launch/gate/trust/readiness adapters (both failing closed on login-shell unavailability); add `/worker` MCP injection to Claude, Codex, and Antigravity worker guard setup |
| `app/Sources/AiTermCore/Operators/Signals/OperatorLaunch.swift` | modify: delegate all harness-specific launch, trust, gate, MCP, and client-file logic through `Harness` (removed from `AgentBoundaryTests.swift` allowlist) |
| `app/Sources/AiTermCore/Operators/OperatorProfile.swift`, `OperatorProfileStore.swift` | modify: add `agent: AgentKind` (backward-compatible UserDefaults decode) and per-agent default resolution |
| `app/Sources/AiTermCore/Operators/Signals/OperatorSession.swift`, `SignalTask.swift`, `Updates/UpdateScripts.swift`, `Updates/Scripts/Update3_12_0.swift`, `docs/release-notes/2026-12-operator-mcp.md` | create `Update3_12_0.swift` & `2026-12-operator-mcp.md`; modify `OperatorSession` to persist `agent: AgentKind` and `SignalTask` to persist optional `workerReports: [String: SavedWorkerReport]?` (format `3.12.0`) |
| `app/Sources/AiTermCore/Operators/WorkerGuard/WorkerGuardLaunch.swift`, `Queries/QueryWriter.swift`, `Daemon/DaemonProtocol.swift`, `Daemon/DaemonTypes.swift`, `Daemon/DaemonClient.swift` | modify: plumb optional `(endpoint, runtime)` into worker guard for `/worker` MCP injection; run `QueryWriter` on `profile.agent`; decode `worker.report` |
| `app/Sources/AiTerm/Operators/OperatorChat.swift`, `OperatorSessionKeeper.swift`, `SignalOperatorController.swift`, `SignalOperatorToolHandler.swift`, `OperatorPorts.swift`, `SignalReadiness.swift`, `QueryWriterRunner.swift`, `SignalWorkerIO.swift`, `WorkerPrompt.swift` | modify: multi-harness Operator lifecycle (clean close/revoke/renew on agent switch, per-harness version & readiness checks); consume `worker.report` in `SignalWorkerIO` with transcript fallback; mention `worker_report` in `WorkerPrompt` |
| `app/Sources/AiTerm/SignalSidebar.swift`, `SidebarProjection.swift`, `Views/Operators/SignalRows.swift`, `Views/Operators/SignalTriggerStep.swift`, `AgentIntegrations.swift` | modify: display and match the active/configured Operator agent (`session.agent` / `profile.agent`) instead of hardcoding `AgentKind.operatorAgent` |
| `docs/design/design-system.html`, `app/Sources/AiTerm/Views/OperatorSettingsPane.swift`, `app/Sources/AiTerm/Operators/OperatorSettingsModel.swift`, `app/Sources/AiTerm/Snapshots/SignalSettingsSnapshots.swift` | modify (in `7e`, proposal-first): propose Operator Agent picker on Proposals tab, then implement approved UI + snapshots and sync reference |
| `compat/capabilities.json`, `compat/launch.json`, `compat/drivers/*`, `daemon/tools/compat_capture.py`, `daemon/tools/compat_matrix.py` | create Operator/worker MCP templates; modify manifest, launch table, and capture/matrix turns for Claude & Codex Operator |
| `daemon/tests/wire/manifest.json`, `daemon/tests/wire/event.worker.report.json`, `daemon/tests/test_worker_mcp.py`, `test_hook_client.py`, `test_helper_tabs.py`, `test_hooks_server.py`, `test_wire_contract.py`, `test_compat_capture.py`, `test_compat_matrix.py`, `operator_client_probe.py` | create `test_worker_mcp.py` & `event.worker.report.json`; modify existing daemon suites and multi-harness `operator_client_probe.py` |
| `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/state.json`, `PROVENANCE.md`, `Operators/SignalOperatorLaunchTests.swift`, `Operators/SignalSavedFormatTests.swift`, `Operators/OperatorProfileStoreTests.swift`, `Operators/QueryWriterTests.swift`, `Operators/WorkerGuardLaunchTests.swift`, `Updates/Update3_12_0Tests.swift`, `Updates/WorkspaceUpdaterTests.swift`, `ClaudeConfigTests.swift`, `CompatContractTests.swift`, `WireContractTests.swift`, `SupportTierTests.swift` | create `Updates/Update3_12_0Tests.swift`; modify existing Core suites: deliberate `3.12.0` `state.json` golden + provenance, Claude + Codex Operator probe & fail-closed config tests, update script tests, worker MCP guard tests, wire decoding (`7a`), and compat contract pins |
| `app/Tests/AiTermTests/AgentBoundaryTests.swift`, `Operators/SignalOperatorLifetimeTests.swift`, `Operators/SignalSessionKeeperTests.swift`, `Operators/SignalControllerTests.swift`, `Operators/OperatorVersionRecheckTests.swift`, `Operators/QueryWriterRunnerTests.swift`, `Operators/SignalWorkerIOTests.swift`, `Operators/SignalToolHandlerTests.swift`, `Operators/SignalQuestionRoundsTests.swift`, `Operators/SignalJourneyTests.swift`, `SignalReadinessTests.swift`, `OperatorSettingsPaneTests.swift`, `scripts/test-routes.tsv` | modify: shrink `AgentBoundaryTests` allowlist (remove `OperatorLaunch.swift`: 11 → 10 files); add multi-harness Operator, agent-switch renewal, `worker.report` per-call identity + same-turn preservation + `read_task` MCP preference + MCP/transcript turn transitions + fallback, readiness, and Settings pane tests; register new test routes |
| `docs/research/2026-12-09-operator-mcp-gates.md`, `docs/operators.md`, `docs/architecture.md`, `docs/configuration.md`, `docs/testing.md`, `docs/daemon-protocol.md`, `daemon/README.md`, `README.md`, `docs/plans/2026-12-06-harness-adapters.md` | adopt research file; update docs and link this slice |

## Proof

- **Boundary guards:**
  - `app/Tests/AiTermTests/AgentBoundaryTests.swift` green with `OperatorLaunch.swift` removed (10 files, strictly < 11);
  - `daemon/tests/test_agent_boundary.py` green with zero allowlist growth.
- **Real client probes (Claude + Codex Operator):**
  - `SignalOperatorLaunchTests` driving `daemon/tests/operator_client_probe.py` against actual Swift-generated Claude and Codex Operator configs proves: generation-scoped credentials, credential rotation, daemon restart recovery, fail-closed gate denial (outage, timeout, invalid schema, missing binary/token, revoked generation), Codex `apply_patch` and foreign-tool denial, `AITERM_OPERATOR_TOKEN_FILE` env resolution, and zero decoy bytes across both harnesses.
  - `daemon/tests/test_hook_client.py` proves `--token-file-env`, neutral tool-policy gating, `/worker` token refusal, and zero decoy bytes.
- **Parent-PID worker MCP authorization & fallback:**
  - `daemon/tests/test_worker_mcp.py` proves kernel peer-PID + ancestor-walk authorization for `main` and `worker:*` task tabs, refusal of helper tabs (`psg-review-*`), terminals, foreign UIDs, and non-task processes, and unique per-call `reportId` + `fingerprint` on `worker.report` broadcasts.
  - `SignalWorkerIOTests`, `SignalToolHandlerTests`, `SignalQuestionRoundsTests`, and
    `SignalJourneyTests` prove `worker.report` delivers questions/summaries directly to the
    Operator, survives same-turn closing transcript writes AND app restarts (preserving exact
    fingerprint, `answer_worker`, and `OperatorUserDecisions` bindings), is returned by `read_task`
    (even without a matching transcript), gives repeated identical questions across turns distinct
    fingerprints/bindings, clears cleanly at turn boundaries (outgoing message/launch or new
    `.working` turn) for MCP ↔ transcript transitions, and falls back cleanly to
    `WorkerTranscript` / `Question:` when no MCP report is sent.
- **Fail-closed profile resolution:**
  - `ClaudeConfigTests` and `SignalOperatorLaunchTests` prove both `CLAUDE_CONFIG_DIR` and `CODEX_HOME` resolve through `HarnessConfig.loginShell` and fail closed (refusing preparation/trust write) when the login shell is unavailable.
- **Workspace update & contract goldens:**
  - `WorkspaceUpdaterTests` and `SignalSavedFormatTests` prove `3.7.0` → `3.12.0` migration backfills `operatorSession.agent` cleanly and round-trips `operator-signals/state.json`.
  - `brief.md`, `tools.json`, and all pre-existing `daemon/tests/wire/` goldens remain byte-equal.
  - `SignalSettingsSnapshots` stays unchanged through `7a`–`7d`, and updates in `7e` only after Design System Proposal approval.
- **Compatibility matrix, bundle, and full gate:**
  - `scripts/compat-check.sh --judge-only` green (`build/step-7/judge-after.{txt,json}`), with zero regressions vs `judge-before` and Claude/Codex Operator cells honestly `untested` (with template checks attached as secondary notes) until a live capture runs `operatorTools` and `operatorGate`.
  - `scripts/make-app.sh && scripts/test-app-bundle.sh build/AiTerm.app` green.
  - `scripts/test.sh` green after every slice; merge `main` into `feat/step-7` before review; clean-tree `scripts/test.sh all` green with `python3 scripts/test-history.py require-full` exiting 0.
  - Ask before running any live `scripts/compat-check.sh` capture.
- **Maintainer's dev-build check (run by the maintainer only, via `scripts/run-dev.sh`):**
  - In **Settings › Operator**, switch the Operator from Claude to Codex and verify any open Claude Operator chat closes cleanly before a fresh Codex Operator chat opens with its tools and fail-closed shell gate active (accepting Codex's one-time *"Trust all and continue"* hook prompt once, then confirming a renewal/second generation re-launches with zero trust prompt).
  - Run an Operator signal with a Claude, Codex, or Antigravity worker and verify a `worker_report` call wakes the Operator immediately and a worker that skips `worker_report` still falls back to `Question:` transcript reading.

## To-dos

- [x] **7a:** Baseline `--judge-only`; extract `caller_identity.py`; add `/worker` (`worker_mcp.py`, `worker.report` daemon + Swift wire decoding/contract tests) and neutral `hook_client.py` extensions (`--token-file-env`, tool-policy args, `/worker` route) with daemon and Swift wire tests.
- [x] **7b:** Add fail-closed `ClaudeConfig.Resolution` / `resolve()`, add `Harness` Operator adapter hooks (`ClaudeHarness`, `CodexHarness`), refactor `OperatorLaunch.swift` behind `Harness`, shrink `AgentBoundaryTests.swift` (11 → 10 files), and prove both Claude and Codex (including unavailable login-shell failure) through `operator_client_probe.py`.
- [x] **7c:** Add `OperatorProfile.agent`, `OperatorSession.agent`, `Update3_12_0.swift` + `docs/release-notes/2026-12-operator-mcp.md` + `state.json` golden update, and wire multi-harness Operator lifecycle, agent-switch renewal, readiness, and `QueryWriter` (zero UI/snapshot changes).
- [x] **7d:** Inject `/worker` MCP on Claude, Codex, and Antigravity worker launches (`WorkerGuardLaunch` + `Harness`), wire `SignalWorkerIO.receiveReport` / `recordReport` with durable `SignalTask.workerReports` persistence & restart recovery plus turn-scoped lifetime (preserved across same-turn closing transcript writes), prefer active/recovered MCP reports in `SignalWorkerIO.read` (`read_task`), and verify MCP ↔ transcript turn transitions and fallback.
- [x] **7e:** Propose Settings › Operator Agent picker on `docs/design/design-system.html` (Proposals tab); after approval, implement in `OperatorSettingsPane.swift` / `OperatorSettingsModel.swift`, update snapshots, and sync reference.
- [x] **7f:** Add Claude + Codex Operator compat templates, `compat_capture.py` turns, and `compat/capabilities.json` updates; update docs; verify `--judge-only`, bundle check, pre-review `main` merge, and clean-tree `scripts/test.sh all` (`require-full` exit 0); ask before any live capture.
