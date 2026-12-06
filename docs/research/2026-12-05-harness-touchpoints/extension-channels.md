# Generic extension channels per harness (2026-12-05)

Installed: Claude Code 2.1.337, codex-cli 0.174.0, agy 1.5.25, pi 1.8.0.

Confidence tags:
- **[help]**: seen in the local CLI's `--help` or subcommand help.
- **[local]**: seen in local artefacts: generated schema, bundled docs, changelog, AiTerm fixtures, or a read-only probe.
- **[bin]**: found only as strings in the binary. Shows the code exists, not that it works.
- **[doc]**: official web docs fetched today.
- **[inf]**: inferred, not checked.

Nothing ran a model prompt. Nothing wrote to `~/.claude`, `~/.codex`, `~/.gemini` or `~/.pi`. Only two probes touched a running process: `codex app-server daemon version` and a read-only WebSocket `initialize` + `thread/loaded/list` against the Codex daemon socket.

---

## 1. Matrix

| Channel | Claude Code 2.1.337 | Codex 0.174.0 | agy 1.5.25 | pi 1.8.0 |
|---|---|---|---|---|
| **MCP transports** | stdio, HTTP, SSE (deprecated), WebSocket [help][doc] | stdio, streamable HTTP (`mcp add --url`) [help] | stdio, http (`mcp add --type`) [help] | stdio, streamable HTTP; SSE rejected [local docs/mcp.md] |
| **Add MCP for one session without global files** | `--mcp-config <json\|file>` + `--strict-mcp-config`; `--plugin-dir` [help] | `-c mcp_servers.<name>.command=...` (generic `-c` TOML override) [help][inf] | Not seen. `--settings` is session-only, but whether it takes MCP servers is unverified. Plugins can carry MCP. | `-e <extension>` that calls `pi.registerMcpServer()` [local]. `--no-mcp` turns MCP off [help]. |
| **MCP server→client features** | list_changed (tools, prompts, resources), elicitation, roots (local), resources as @-mentions [doc]. Sampling not documented [inf: no]. | Elicitation stable (`tool_call_mcp_elicitation`) [local features]. Tool list_changed is behind a flag that is off (`mcp_tool_list_changed`) [local]. Resources are exposed as tools [inf]. | Elicitation works, with a fix in 1.5.x [local changelog]. Others unknown. | Tools, resources, list_changed, roots (2026-07-28 servers), progress resets the timeout, logging goes to `mcp.log`. **No elicitation or sampling.** [local docs] |
| **MCP server pushes a message into the running session** | **Yes: Channels** (research preview). Capability `experimental['claude/channel']`, notification `notifications/claude/channel {content, meta}`. Also permission relay. [doc][bin] | No MCP push. Non-MCP push: `codex queue --thread --message [--resume]` [help]; app-server `turn/steer`, `thread/queue/add`, `thread/inject_items` [local schema] | No MCP push. Hooks can return `injectSteps` at SessionStart, PreInvocation and PostInvocation [doc]. ACP `session/prompt` works only in ACP-hosted sessions. | No MCP push. An extension can call `pi.sendUserMessage(text, {deliverAs:"steer"\|"followUp"})` or `pi.sendMessage(..., {triggerTurn})` [local docs] |
| **MCP server learns the session id or cwd** | `CLAUDE_PROJECT_DIR` env [doc]. `_meta["claudecode/sessionId"]` on tools/call, but behind a server-side gate (`tengu_tidy_lake`) [bin]. Not reliable today. | `CODEX_THREAD_ID` env exists. Seen next to exec-tool env setup; unclear whether MCP servers get it [bin][inf]. | Unknown | `cwd` config per server. The extension knows `ctx.sessionManager`, so it can pass the id itself. |
| **Hooks** | 33 events. Handlers: command, http, mcp_tool, prompt, agent. `async`, `asyncRewake` [doc] | 14 events. Handlers: command, mcp_tool (prompt/agent are parsed but skipped). `async: true`. Trust required. [doc][local schema] | 6 documented events (SessionStart, PreToolUse, PostToolUse, PreInvocation, PostInvocation, Stop) + UserPromptSubmit in portable plugin hooks. Command only. [doc][local] | No hooks file. TS extension events, a superset (see §2.4) [local] |
| **Hooks for one session** | `--settings '<json>'` (hooks, statusLine, env) [help] | Hook source `sessionFlags` exists [local schema]. Inline `[hooks]` via `-c` [inf]. `--dangerously-bypass-hook-trust` [help]. | Only `~/.gemini/config/hooks.json`, `.agents/hooks.json` or a plugin. Hooks under settings.json are not loaded [doc]. | `pi -e ./aiterm-ext.ts` (per run, no settings edit) [help] |
| **Status line** | `statusLine` command gets JSON (§6) [doc] | **New: MCP-based status-line provider.** It runs behind the experimental flag `tui_extensions_statusline`. The server advertises `_meta["openai/ui"].entrypoints=[{type:"statusline",resourceUri}]`. Codex calls `resources/read` with the thread snapshot in `_meta["com.openai/codex-statusline-state"]`. Config: `tui.status_line_provider` [bin] | `statusLine` command, Claude-compatible payload plus agy fields (§6) [local fixtures] | None. Extension `ctx.ui.setStatus/setFooter/setWidget` [local] |
| **Structured or programmatic mode** | `-p --output-format stream-json --input-format stream-json`, `--include-hook-events`, `--include-partial-messages`, `--replay-user-messages`, `--json-schema` [help]. Agent SDK. `claude agents --json` lists live sessions (pid, cwd, kind, sessionId, name, status) [help][local] | `exec --json` (JSONL) [help]. **app-server JSON-RPC** over stdio, unix or ws: 191 requests, 87 notifications [local schema]. Shared daemon on a unix socket (WebSocket framing) [local probe]. TUI `--remote unix://` [help]. | `-p --output-format stream-json --input-format stream-json`, `--json-schema` [help]. `agy usage --json`, `agy models` [help] | `--mode json` (event stream), `--mode rpc` (JSONL commands and events), SDK [help][local docs] |
| **ACP** | Adapter only (`claude-agent-acp`, Zed / ACP org) [doc registry] | Adapter only (`codex-acp`) [doc registry] | **Native**: `agy acp` (stdio JSON-RPC, `--process-per-session`) [help] | Adapter only (`pi-acp`, community) [doc registry] |
| **OpenTelemetry** | Yes and rich. Env `CLAUDE_CODE_ENABLE_TELEMETRY=1` + `OTEL_*`; metrics, logs and beta traces [doc] | Yes. `[otel]` in config.toml: otlp-http/otlp-grpc exporter, trace_exporter, metrics_exporter [doc][local schema] | **Code present, undocumented.** `ANTIGRAVITY_OTEL_ENABLED`, `ANTIGRAVITY_OTEL_{LOGS,TRACES}_EXPORTER`, `..._EXPORTER_OTLP_*`, GenAI semconv attributes [bin]. A third-party doc (SigNoz) says there is no built-in exporter (issue #366). | **None.** Only `pi-telemetry` in-process contracts (no exporter). An extension would have to bridge. [local] |
| **Plugin or package bundle** | Plugin: skills, commands, agents, hooks, MCP, LSP, output styles, monitors, themes, `bin/`, **channels**, userConfig. Load for one session with `--plugin-dir` / `--plugin-url` [help][doc] | `codex plugin add/list/remove/marketplace` [help]. Plugins carry skills, MCP and `hooks/hooks.json` [doc]. No per-session plugin flag seen. | `agy plugin install/import/validate` [help]. Bundles skills, MCP, subagents, rules, hooks, sidecars, context providers, `bin/`. Agent Plugins `$schema` (1.0 + 1.1 portable hooks) supported. `agy plugin import claude` converts Claude plugins. [local changelog] | `pi install npm:/git:/./path`. Package = extensions + skills + prompts + themes. `-e <pkg>` for one run [help][local] |

---

## 2. Details per harness

### 2.1 Claude Code 2.1.337

**MCP**
- `claude mcp add-json` lists stdio, SSE, HTTP and WebSocket [help].
- `--mcp-config` (files or JSON strings) and `--strict-mcp-config` [help].
- Spawned stdio servers get `CLAUDE_PROJECT_DIR` [doc].
- Each request carries the client capabilities at `params._meta["io.modelcontextprotocol/clientCapabilities"]` (v2 runtime) [doc].
- The binary adds `_meta["claudecode/sessionId"]` to `tools/call` only when the gate `tengu_tidy_lake` is on [bin]. Treat the session id as unavailable to MCP servers.

**Channels: the only real MCP push-into-session mechanism found** [doc: code.claude.com/docs/en/channels, /channels-reference; bin]
- The server declares `capabilities.experimental['claude/channel'] = {}` and emits `notifications/claude/channel` with `{content: string, meta: Record<identifier,string>}`.
- The model sees `<channel source="<server>" k="v">content</channel>`.
- Events queue and arrive in order. If the agent is busy they are batched onto the next turn. There is no acknowledgement, and an event is dropped silently if the session did not opt in.
- Stdio only. A server negotiating MCP revision 2026-07-28 is not registered as a channel.
- Two-way chat works through an ordinary reply tool.
- Permission relay:
  - The server declares `claude/channel/permission`.
  - Claude Code sends `notifications/claude/channel/permission_request {request_id, tool_name, description, input_preview}`.
  - The server answers `notifications/claude/channel/permission {request_id, behavior: allow|deny}`.
  - This could replace screen-scraping of approval prompts, but only for tool approvals. Trust and MCP-consent dialogs are not relayed.
- Gating:
  - The session must opt in with `--channels plugin:<p>@<mkt>` (allowlisted plugins only) or `--dangerously-load-development-channels server:<name>|plugin:...`.
  - The development flag shows an interactive confirmation dialog at every start, and it is ignored under `-p` or the SDK.
  - Neither flag appears in `--help`, but both are in the binary [bin].
  - Needs claude.ai or Console API-key auth; not available on Bedrock, Vertex or Foundry.
  - On claude.ai **Team/Enterprise orgs channels are blocked until an Owner sets `channelsEnabled`**.
  - A custom AiTerm channel is off the allowlist unless the org adds it to `allowedChannelPlugins`.
  - Research preview: the contract may change.

**Hooks** [doc: /hooks]
- Events (33): SessionStart, Setup, SessionEnd, UserPromptSubmit, UserPromptExpansion, Stop, StopFailure, PreToolUse, PermissionRequest, PermissionDenied, PostToolUse, PostToolUseFailure, PostToolBatch, PreSkillShellCommand, SubagentStart, SubagentStop, TaskCreated, TaskCompleted, TeammateIdle, PreCompact, PostCompact, PreModelSwitch, PostModelSwitch, Elicitation, ElicitationResult, InstructionsLoaded, ConfigChange, CwdChanged, DirectoryAdded, FileChanged, WorktreeCreate, WorktreeRemove, Notification, MessageDisplay.
- Handlers: `command`, **`http`** (POSTs the JSON to a URL, with the same output contract), `mcp_tool`, `prompt`, `agent`.
- `async`, and `asyncRewake` (exit 2 wakes the model with a system reminder).
- Returns:
  - `decision:block` + `reason`
  - `hookSpecificOutput.permissionDecision` (allow/deny/ask/defer), `updatedInput`, `additionalContext`
  - `continue:false` / `stopReason`, `systemMessage`, `terminalSequence`
- Common input: session_id, prompt_id, transcript_path, cwd, permission_mode, effort, hook_event_name, agent_id, agent_type.
- Defined in settings files, `--settings`, plugins, skill frontmatter or agent frontmatter.
- The **http handler** could replace AiTerm's `aiterm-hook.sh` + socket for Claude: hooks POST straight to the daemon.

**Programmatic surfaces**
- `-p` with stream-json in and out, `--include-hook-events` (hook lifecycle in the stream), `--forward-subagent-text`, `--json-schema`, `--max-budget-usd`, `--no-session-persistence`, `--session-id <uuid>`, `--fork-session`, `--bare`, `--restricted`, `--tools`, `--permission-prompts host|none` [help].
- Agent SDK (same engine).
- New in this build:
  - `--bg` background sessions with `claude attach|logs|stop|rm|respawn`.
  - `claude agents --json` prints active sessions, interactive ones included, with `pid, cwd, kind, startedAt, sessionId, name, status`. A live probe returned one `interactive` / `busy` row. This is a cheap poll for session id and busy state. The full status vocabulary is unverified.
- `--remote-control` [help].

**OpenTelemetry** [doc: /monitoring-usage]
- Env: `CLAUDE_CODE_ENABLE_TELEMETRY=1`, `OTEL_{METRICS,LOGS,TRACES}_EXPORTER`, `OTEL_EXPORTER_OTLP_{PROTOCOL,ENDPOINT,HEADERS}` (grpc, http/json, http/protobuf).
- Intervals: logs 5 s, metrics 60 s (configurable).
- Content gates: `OTEL_LOG_USER_PROMPTS`, `OTEL_LOG_ASSISTANT_RESPONSES`, `OTEL_LOG_TOOL_DETAILS`, `OTEL_LOG_TOOL_CONTENT`, `OTEL_LOG_RAW_API_BODIES`.
- Where the variables can be set: `--settings` or the launch env. **Project settings cannot enable exporters.**
- `OTEL_*` is not passed on to hooks, MCP or Bash.
- Metrics: `session.count`, `cost.usage`, `token.usage` (by type and model), `lines_of_code.count`, `commit.count`, `pull_request.count`, `code_edit_tool.decision`, `active_time.total`.
- Log events:
  - `user_prompt` (prompt.id, length, text if enabled)
  - `assistant_response`
  - `tool_result` (tool_name, success, duration_ms, decision_source …)
  - `tool_decision` (source config|hook|user_*)
  - `api_request` (model, cost_usd, input/output/cache tokens, duration)
  - `api_error` (status_code, attempt)
  - `api_refusal`
  - `mcp_server_connection`, `subagent_completed`, `plugin_loaded`, `safety_event`
- Standard attributes: `session.id`, `user.account_uuid`, `organization.id`, `terminal.type`, OTEL_RESOURCE_ATTRIBUTES. Event-only: `prompt.id`, `agent_id`, `parent_agent_id`, `workspace.host_paths`.
- Traces (beta, `CLAUDE_CODE_ENHANCED_TELEMETRY_BETA=1`): `claude_code.interaction` (one per prompt) → `llm_request`, `hook`, `tool` → `tool.blocked_on_user`, `tool.execution`, subagent spans.
- **Not in OTEL:** context-window fill %, account 5h/7d limits, a "waiting for input" state outside the beta `blocked_on_user` span, and the transcript.
- To bind OTEL data to an iTerm tab, add `OTEL_RESOURCE_ATTRIBUTES=aiterm.tab=<id>` per launch [inf].

**Plugins** [doc: /plugins-reference]
- One plugin can carry hooks (including http), MCP servers (stdio/http/ws or `.mcpb`), skills, agents, commands, monitors (persistent background command), output styles, themes, `bin/`, `channels`, userConfig.
- Load it for one session with `--plugin-dir <dir|zip>` or `--plugin-url`. Nothing is written to settings.
- **statusLine is not a plugin component**: it still needs `--settings`. Claude "mods" (plugin `types`) may cover footer UI; not investigated.

### 2.2 Codex 0.174.0

**MCP client**
- `codex mcp add <name> -- <cmd>` or `--url` (streamable HTTP; `--bearer-token-env-var`, OAuth flags) [help].
- Per session: `-c mcp_servers.<name>.command="..."` (generic TOML `-c`) [inf from help].
- Features [local `codex features list`]: `tool_call_mcp_elicitation` stable on, `mcp_tool_list_changed` under development (off), `mcp_lazy_stdio_startup` stable, `mcp_connection_sharing` stable, `enable_mcp_apps` off, `mcp_2026_07_28` off.
- The app-server also has `mcpServer/event/stream/start` and `mcpServer/event/stream/notification`: a *client* can subscribe to an MCP server's event stream per thread [local schema]. This is not a push into the model.
- Strings `agent_message_board_mcp` and `wake_on_agent_messages` exist as under-development flags (off) [local]. They suggest MCP-based inter-agent messaging may arrive later [inf].

**Push into a running session (non-MCP)**
- `codex queue --thread <uuid|name> --message <text> [--resume] [--remote <addr>]`: "Queue a message for an existing session" [help]. Not tried, since it would spend tokens.
- App-server [local schema]:
  - `turn/steer {threadId, expectedTurnId, input[]}` injects into the active turn.
  - `thread/queue/add|list|update|delete|reorder|start`.
  - `thread/inject_items` appends raw Responses items to history.
  - `turn/start`, `turn/interrupt`.

**App-server as a status bus**
- Since this release the TUI appears to run against a **shared background app-server daemon** by default [help][inf]:
  - `--no-daemon` reads "Run without the shared background server".
  - The `daemon_auto_start` feature is stable and on.
  - `tui_app_server` is marked removed/true.
- The daemon runs with its control socket at `~/.codex/app-server-control/app-server-control.sock`. It speaks **JSON-RPC over WebSocket over a UDS, with no auth** [local probe].
  - `initialize` returned `userAgent codex-tui/0.174.0`.
  - `thread/loaded/list` returned `[]`: no Codex session was open at the time.
- **Unverified:** whether a TUI session's thread shows in `thread/loaded/list`, and whether a second client receives its notifications. `thread/resume` "rejoins" a running thread, which suggests yes.
- Notifications that map onto AiTerm signals:
  - `thread/status/changed` with `notLoaded | idle | systemError | active{activeFlags: waitingOnApproval | waitingOnUserInput}`. That is working, needs input and errored in one field.
  - `turn/started`, `turn/completed`
  - `thread/tokenUsage/updated` (`ThreadTokenUsage{total,last,modelContextWindow}`) for context fill
  - `account/rateLimits/updated` (`RateLimitSnapshot{primary, secondary: {usedPercent, windowDurationMins, resetsAt}, planType, credits}`)
  - `hook/started`, `hook/completed`
  - `item/*` (commandExecution, mcpToolCall, agentMessage…)
  - `thread/started` with `Thread.agentNickname/agentRole` and `SessionSource.subAgent.thread_spawn.parent_thread_id` for subagents
  - `thread/settings/updated`, `model/rerouted`
- Requests: `thread/list` (cwd filter, ancestorThreadId), `thread/read`, `thread/backgroundTerminals/list|terminate` (background shells with pid, cpu and rss), `model/list`, `skills/list`, `hooks/list`, `account/rateLimits/read`, `account/usage/read`, `config/read`.
- `codex exec --json` gives JSONL events for one-shots. `--ephemeral`, `--ignore-user-config`, `--output-schema` and `-o` suit headless read-only prompts [help].

**Hooks**
- Events [local schema `HookEventName`, doc]: preModelRequest, postModelRequest, preToolUse, permissionRequest, postToolUse, preCompact, postCompact, sessionStart, sessionEnd, userPromptSubmit, subagentStart, subagentStop, stop, interrupt.
- Handlers: `command`, `mcpTool` (calls a tool on a connected MCP server); prompt and agent are parsed but skipped. No http.
- `async: true` (background, cannot block). `onFailure: continue|block`. Timeout. `additionalContextLimit`.
- Sources: system, user, project, mdm, **sessionFlags**, plugin, cloudRequirements… Non-managed hooks need hash trust; `--dangerously-bypass-hook-trust` [help].
- Input: session_id, turn_id, transcript_path, cwd, model, permission_mode, tool_*, agent_id/agent_type. PostModelRequest carries `token_usage`.
- Output: decision block, permissionDecision, updatedInput, additionalContext, systemMessage, continue:false.
- The `mcpTool` handler lets a hook land straight in AiTerm's MCP server (Operator) with no shell script [inf].

**Status line (new)**
- MCP statusline provider [bin: bundled system skill `create-statusline` + `statusline.d.ts`].
- Experimental feature `tui_extensions_statusline` (off). Turn on per session with `--enable tui_extensions_statusline`.
- Config: `tui.status_line_provider`.
- The provider is a stdio MCP server whose tool advertises `_meta["openai/ui"].entrypoints:[{type:"statusline",resourceUri}]`.
- Codex polls `resources/read` and passes `_meta["com.openai/codex-statusline-state"] = StatuslineState`:
  - `thread{id, name, agent.state: starting|ready|working|waiting|thinking, model{id, display_name, provider, reasoning_level}, workspace.cwd, usage{context{context_window_size, used_tokens, used_percentage}, total tokens, cost}, approval, permissions}`
  - `account{rate_limits[{limit_id, primary_limit, secondary_limit}]}`
  - `app{cli_version}`
- This is a Codex equivalent of Claude's status-line feed (id, state, model, context, limits), delivered over MCP. Experimental.
- Built-in `tui.status_line` items are also configurable. `notify = [...]` runs a program on `agent-turn-complete` [doc].

**OTEL** [doc: learn.chatgpt.com/docs/config-file/config-advanced; local schema `OtelRequirements`]
- Config: `[otel] exporter = {otlp-http={endpoint,protocol=binary|json,headers}} | {otlp-grpc=...}`, plus `trace_exporter`, `metrics_exporter`, `log_user_prompt`, `log_agent_responses`, `headers_helper`.
- Events: `codex.conversation_starts`, `codex.api_request`, `codex.sse_event` (tokens on response.completed), `codex.user_prompt`, `codex.agent_response`, `codex.tool_decision`, `codex.tool_result`, `codex.websocket_*`.
- Metrics [bin]: `codex.turn.token_usage.*`, `codex.turn.cost_microusd`, `codex.turn.e2e_duration_ms`, `codex.tool.call`.
- Metadata: conversation.id, model, app.version, session_source.
- Can be set per session with `-c otel...` [inf].
- No rate limits and no context-window fill seen.

**ACP**: none native. Zed adapter `codex-acp` (registry v1.4.0) [doc].

### 2.3 Antigravity CLI (agy 1.5.25)

**Programmatic**
- `-p` with `--output-format text|json|stream-json`. `--input-format stream-json` (NDJSON, one turn per line, needs stream-json output). `--json-schema`, `--print-timeout` [help].
- `agy usage --json|--output-format stream-json` (quota) and `agy models` [help].
- `agy conversations list` [help].
- `--settings '<json>'`: "Settings for this session only, never saved" [help]. AiTerm already uses it for `statusLine`.

**ACP native**
- `agy acp` is a stdio JSON-RPC server with `--process-per-session`, `--agent`, `--dangerously-skip-permissions` [help].
- 1.5.25 adds `agentCapabilities._meta.antigravity.autoReview` and autoReview metadata on `tool_call` and `session/request_permission` [local changelog].
- ACP hosts its *own* sessions and cannot attach to a TUI running in iTerm [inf].

**MCP**
- `agy mcp add [--type stdio|http] [-H header] [-e env]`, enable, disable [help]. Config file is `mcp_config.json` [local changelog].
- Elicitation is supported [local changelog].
- No per-session MCP flag seen. Unknown whether `--settings` accepts MCP servers.

**Hooks** [doc: antigravity.google/docs/hooks; local fixtures]
- Events: SessionStart, PreToolUse, PostToolUse, PreInvocation, PostInvocation, Stop. UserPromptSubmit appears in Agent Plugins 1.1 portable hooks [local changelog].
- Handler: `command` only. Timeout defaults to 30 s.
- Files: `~/.gemini/config/hooks.json`, `.agents/hooks.json`, plugin `hooks.json`. Not settings.json.
- Input (camelCase): conversationId, rootConversationId, workspacePaths, transcriptPath, artifactDirectoryPath, modelName, lastUserInput, hookEventName, cwd. Stop adds terminationReason, error, fullyIdle, continuationActive. Invocation events add invocationNum, initialNumSteps.
- Output:
  - PreToolUse: `decision` allow|auto_approve|deny|ask|force_ask|deny_unless_prior_grant, plus `overwrite` args.
  - PostToolUse: `overwriteResult`.
  - SessionStart, PreInvocation, PostInvocation: **`injectSteps`** (inject messages) and `terminationBehavior`.
  - Stop: `decision:"continue"` + reason.
- `injectSteps` on PreInvocation/PostInvocation is the closest thing agy has to a push. A hook that drains an AiTerm mailbox at each model invocation could deliver messages at the next boundary, though not into an idle session [inf].

**Status line** [local fixtures `daemon/tests/fixtures/compat/agy/posts.jsonl`]
- Payload: agent_state, conversation_id, session_id, cwd, workspace{current_dir, project_dir}, model{id, display_name, effort}, context_window{context_window_size, used_percentage, remaining_percentage, total_input/output_tokens, current_usage{input, output, cache_*}}, exceeds_200k_tokens, quota{gemini-5h, gemini-weekly, 3p-5h, 3p-weekly: {remaining_fraction, reset_in_seconds, reset_time}}, plan_tier, email, cycle_mode, subagents (with model), task_count, sandbox.enabled, transcript_path, version, terminal_width.
- Changelog additions: `conversation_title`, `cost` [local changelog].
- Quota refreshes during long turns [local changelog].

**OTEL** [bin]
- The binary contains `ANTIGRAVITY_OTEL_ENABLED`, `ANTIGRAVITY_OTEL_{LOGS,TRACES}_EXPORTER`, `ANTIGRAVITY_OTEL_EXPORTER_OTLP_{,LOGS_,TRACES_}{ENDPOINT,PROTOCOL,HEADERS,INSECURE,TIMEOUT,COMPRESSION}`, `ANTIGRAVITY_OTEL_SERVICE_NAME`, `ANTIGRAVITY_OTEL_RESOURCE_ATTRIBUTES`.
- Attributes: `gen_ai.conversation.id`, `gen_ai.request.model`, `gen_ai.usage.{input,output,cache_read,cache_creation}_tokens`, `gen_ai.tool.name`, `gen_ai.tool.call.id`, `antigravity.cost.usd`, `antigravity.step.index`, `antigravity.hook`, `antigravity.execution_id`.
- Not documented. A third-party doc (SigNoz) says agy has no built-in exporter (feature request antigravity-cli#366). Treat as **unverified / possibly internal**.
- `/config` "Enable Telemetry" is Google's own product telemetry.

**Plugins** [local changelog]
- `agy plugin install|import [gemini|claude]|validate|enable|disable`.
- Bundles skills, MCP (`mcp.json`), subagents, rules, hooks (`hooks/hooks.json`, `PLUGIN_ROOT`/`PLUGIN_DATA`), sidecars, context providers, `bin/`.
- Supports **Agent Plugins** `$schema` 1.0 and 1.1 (portable hooks). `agy plugin import claude` converts Claude plugin hooks (PreToolUse, PostToolUse, Stop, SessionStart).
- No per-session plugin flag seen.

**Push**
- `agy remote-control` (Google relay for web and mobile) [help].
- Internal "queued message files" deliver background-task completions [local changelog]. Undocumented and not a public API.

### 2.4 Pi 1.8.0 (docs under `~/.pi/agent/install/releases/1.8.0/node_modules/@earendil-works/pi-coding-agent/docs/`)

**MCP**
- Built in since 1.x: `pi mcp add|remove|list|login`. User file `~/.pi/agent/mcp.json`; project `.pi/mcp.json` only when the project is trusted.
- Same `mcpServers` JSON shape as Claude.
- Exposure modes: codemode (default), deferred, direct, hidden.
- Supports tools, resources (`list_mcp_resources`, `read_mcp_resource`), tool list_changed, roots for 2026-07-28 servers, progress (resets the timeout), and logging (`mcp.log`). **No elicitation and no sampling.**
- Extensions add servers per session with `pi.registerMcpServer()`.

**Extension events (pi's "hooks")** [local docs/extensions.md]
- project_trust, resources_discover, mcp_servers_change
- session_start, session_info_changed, session_before_switch/fork/compact/tree, session_compact(_failed), session_tree, session_shutdown
- before_agent_start, agent_start, agent_end, agent_before_settle, **agent_settled** (final "done"), **ui_prompt_start / ui_prompt_end** ("waiting for user")
- turn_start/end, message_start/update/end, tool_execution_start/update/end
- context, context_with_system, before_provider_headers, before_provider_request, after_provider_response, provider_stream_event, cache_warming_decision
- model_select, thinking_level_select, tool_call (can block), tool_result, user_bash, input
- The extension can inject with `pi.sendUserMessage` or `pi.sendMessage` (steer, followUp, nextTurn, triggerTurn), call `ctx.getContextUsage()`, `ctx.abort()`, `ctx.isIdle()`, and `pi.appendUsage`.

**Programmatic**
- `--mode json` is an event stream. `--mode rpc` is JSONL: prompt, steer, follow_up, abort, get_state, get_messages, set_model, get_available_models, set_thinking_level, compact, bash, get_session_stats, get_commands, fork, switch_session…
- Extension UI is forwarded over RPC. SDK and `RpcClient` exist.

**Status line**: none as a command. Extension footer, status or widget APIs only.

**OTEL**: none. `@earendil-works/pi-telemetry` is a vendor-neutral contract with no exporter. An AiTerm extension could subscribe to events and emit OTLP itself [inf].

**Packages**
- `pi install npm:|git:|./path`, written to settings. Or `pi -e <pkg|path>` for one run with no settings change.
- A package bundles extensions, skills, prompts and themes.

**ACP**: adapter `pi-acp` (community, svkozak/pi-acp, registry 0.0.34) [doc].

---

## 3. What is common to all four

- **MCP client, tools over stdio and streamable HTTP, is the only channel all four share** [help, all four]. Per-session injection without touching global files:
  - Claude: `--mcp-config`.
  - Codex: `-c mcp_servers.*` [inf].
  - pi: an `-e` extension.
  - agy: no per-session path found; it needs `agy mcp add` (global or workspace file) or a plugin.
- Resources are common too, except possibly agy (unverified). Elicitation works in Claude, Codex and agy, not pi. Sampling works nowhere confirmed.
- So a single Operator MCP server works everywhere for **pull** (agent calls AiTerm). It **cannot push into sessions** except on Claude via Channels.
- **Lifecycle hooks exist in all four but in three dialects:**
  - Claude: settings or plugin JSON, command or http.
  - Codex: config.toml or hooks.json, command or mcpTool.
  - agy: hooks.json, command only.
  - pi: TypeScript extension events.
- The **Agent Plugins** open spec (agent-plugins.org; 1.0 = skills + MCP, 1.1 draft = portable hooks) is supported by agy (`$schema`). Codex is reported compatible [web, unverified]. Claude Code and pi are not confirmed. It is not yet a single package for all four.
- **ACP**: native only in agy. Adapters exist for the other three. It is a host-drives-agent protocol that replaces the TUI, so it does not fit AiTerm's real-iTerm model. It could still unify headless one-shots.

## 4. Could an OTLP receiver replace hook and transcript parsing?

- **Claude:** partly. OTEL gives per-session tokens, cost, model, tool decisions, API errors (errored state), prompt boundaries (`prompt.id`) and subagent completion, with ≥5 s latency. It does not give context fill %, 5h/7d limits, or "needs input" (only the beta trace span `tool.blocked_on_user`). The status line and hooks still carry those.
- **Codex:** partly. Tokens, cost and tool decisions are there, with no limits and no state. The app-server daemon is a far better source.
- **agy:** unknown. The exporter env vars exist in the binary but are undocumented.
- **pi:** no.
- **Verdict:** OTEL is a usable **usage/cost ledger** for Claude and Codex. It is not a state or limits channel.

## 5. Per-harness programmatic control surfaces (summary)

- **Claude:**
  - Start: `-p` stream-json in/out plus the Agent SDK (headless).
  - Live sessions: `claude agents --json` (list), `--bg` plus attach.
  - Push: Channels MCP (gated preview), or `asyncRewake` hooks (wake the model from a background hook).
  - Per-session config: `--settings` (hooks, statusLine, env and OTEL), `--mcp-config`, `--plugin-dir`.
- **Codex:**
  - Daemon: the app-server JSON-RPC daemon (unix socket, WebSocket) offers thread status, token usage, rate limits, subagents, background terminals, steer, queue, interrupt, model and skill lists.
  - CLI: `codex queue`, `codex exec --json`.
  - Per-session config: `-c`, `--enable`.
  - This is the strongest structured surface of the four.
- **agy:**
  - `-p` stream-json in/out, `agy acp` (native ACP), `agy usage --json`, `agy models`.
  - `--settings` for one session (statusLine).
  - Hook `injectSteps` for boundary injection.
- **pi:**
  - `--mode rpc` / `--mode json`, SDK.
  - Extension API (events, `sendUserMessage` steer/followUp, `getContextUsage`), loaded per run with `-e`.

## 6. Status-line payloads (for reference)

- **Claude** [doc /statusline]:
  - session_id, session_name, prompt_id, transcript_path, version, cwd
  - workspace{current_dir, project_dir, added_dirs, git_worktree, repo{host, owner, name}}
  - model{id, display_name}, effort.level, thinking.enabled, fast_mode
  - cost{total_cost_usd, total_duration_ms, total_api_duration_ms, total_lines_added/removed}
  - context_window{total_input_tokens, total_output_tokens, context_window_size, used_percentage, remaining_percentage, current_usage}, exceeds_200k_tokens
  - rate_limits{five_hour, seven_day: {used_percentage, resets_at}, spend_limit{…}}
  - prompt_cache{…}, output_style.name, vim.mode, agent.name
  - pr{number, url, review_state, kind}, worktree{…}
  - Plus `refreshInterval`.
- **agy:** see §2.3. It is Claude-shaped, plus agent_state, quota{…}, subagents, task_count, plan_tier.
- **Codex:** see §2.2 (MCP provider `StatuslineState`, experimental).
- **pi:** none.

## 7. Could not verify

- Whether Codex TUI threads (daemon mode) appear in `thread/loaded/list` and send notifications to a second client. No Codex session was open; the probe returned `[]`.
- How `codex queue` behaves against a live TUI thread. It was not run because it would spend tokens.
- `-c mcp_servers.*` and `-c hooks.*` per-session overrides in Codex. Inferred from generic `-c` and from the `sessionFlags` hook source.
- Whether agy `--settings` accepts MCP servers or hooks. Docs say hooks in settings.json are not loaded.
- Whether agy's OTEL exporter works or is supported. Seen in the binary only.
- Whether Claude passes the session id to MCP servers. It is gated (`tengu_tidy_lake`), and the `CLAUDE_CODE_SESSION_ID` env reaching MCP servers is unconfirmed.
- Sampling support in Claude, Codex and agy (SDK method names are in the binaries, which is not proof). Prompts support in Codex, agy and pi.
- The `claude agents --json` status vocabulary beyond `busy`.
- The adopters of the Agent Plugins standard: the compatible-clients page did not render.
- The Codex `exec --json` event names (thread.started, turn.completed with usage, item.*) come from earlier docs and were not re-fetched today.
- Whether the Channels permission relay works with AiTerm's own server without the dev-flag confirmation dialog. Per the docs it does not: off the allowlist it always needs the dev flag and the dialog.

## Sources

- Local: `claude --help`, `claude mcp --help`, `claude plugin --help`, `claude agents --help`; `codex --help`, `codex mcp add -h`, `codex app-server --help` (+ daemon, proxy), `codex exec --help`, `codex queue --help`, `codex remote-control --help`, `codex features list`, `codex app-server generate-json-schema --experimental` (scratchpad `codex-schema/`); `agy --help`, `agy acp|mcp|plugin|usage|remote-control --help`, `agy changelog` (scratchpad `help/agy-changelog.txt`); `pi --help`, `pi mcp --help`, pi bundled docs (mcp.md, extensions.md, rpc.md, packages.md, CHANGELOG.md, pi-telemetry README); binary strings of claude, codex and agy; AiTerm fixtures `daemon/tests/fixtures/compat/{agy,pi}/posts.jsonl`.
- Web:
  - https://code.claude.com/docs/en/channels
  - https://code.claude.com/docs/en/channels-reference
  - https://code.claude.com/docs/en/hooks
  - https://code.claude.com/docs/en/statusline
  - https://code.claude.com/docs/en/monitoring-usage
  - https://code.claude.com/docs/en/mcp
  - https://code.claude.com/docs/en/plugins-reference
  - https://learn.chatgpt.com/docs/hooks
  - https://learn.chatgpt.com/docs/config-file/config-advanced
  - https://antigravity.google/docs/hooks.md
  - https://agentclientprotocol.com/get-started/agents.md
  - https://developers.googleblog.com/agent-plugins-package-your-skills-tools-and-more/
  - https://signoz.io/docs/antigravity-cli-monitoring/
