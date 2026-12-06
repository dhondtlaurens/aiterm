# Harness touchpoints and the integration architecture

Research, 2026-12-05, on `feat/compatibility` (74d09971). CLIs on this Mac: Claude Code 2.1.337,
Codex 0.174.0, Antigravity (`agy`) 1.5.25, Pi 1.8.0; iTerm2 3.7.9.

Appendices in [`2026-12-05-harness-touchpoints/`](2026-12-05-harness-touchpoints/):
`app-touchpoints.md` (96 Swift touchpoints, ids L/R/H/M/E/S/D/P/T/U/X/G/O/I/V/N),
`daemon-touchpoints.md` (90 daemon and hook touchpoints, ids T1–T90, and the full per-harness
event mapping), `compat-coverage.md` (every compatibility test by harness and feature, and the
gaps), `extension-channels.md` (each harness's MCP, hooks, plugins, status line, OTEL, RPC and ACP,
with a source tag per claim), and the two throwaway probes kept for reproduction.

## Question

Which architecture should AiTerm's harness integration move to, so that:

1. every touchpoint between AiTerm and a harness is defined once, in AiTerm's own terms;
2. each harness supplies one adapter that implements those touchpoints;
3. the compatibility check reports pass, fail, unsupported or untested per harness and per feature,
   rather than one verdict for the whole run;
4. a shared channel (MCP, a terminal standard, a common plugin shape) replaces bespoke code wherever
   it is cheaper.

It feeds a plan (`/psg:plan`) for the refactor and the compatibility-check rework.

## What was tried, in order

1. Prior work. `docs/plans/2026-11-13-agent-compat-check.md` and `2026-12-04-compat-2-1-336.md`
   (the capture-then-contract check). The greenfield refactor's
   [6f](../plans/2026-11-16-greenfield-refactor/6f-telemetry-by-agent.md) moved daemon telemetry
   into `daemon/aitermd/agents/` and decided **"three modules, no registry, no protocol per agent"**.
   [8i](../plans/2026-11-16-greenfield-refactor/8i-agent-table.md) built the Swift `Harness` table.
   No earlier research on shared channels.
2. Four read-only inventories, run in parallel: the app's touchpoints, the daemon's and hooks'
   touchpoints, what the compatibility check covers and how it reports, and each harness's
   extension channels (help text, local docs and schemas, vendor docs).
3. Live probes, each on a scratch config with the cheapest model, nothing written to `~/.claude`,
   `~/.codex`, `~/.gemini` or `~/.pi`:
   - Claude `-p` and `codex exec`, each with a probe stdio MCP server and OTLP export to a local
     receiver;
   - the Codex TUI in a pty on a scratch `CODEX_HOME`, to see whether it attaches to the shared
     app-server daemon;
   - all four TUIs in a pty, recording every `OSC 7501` / `OSC 21337` sequence through a trust
     prompt, a turn and a tool approval;
   - one iTerm2 window printing those sequences, read back through iTerm2's Python API.
4. Web sources for `OSC 7501` and `OSC 21337`, after the Codex TUI was seen writing them.

## Evidence

### E1. The census: 186 touchpoints, most of them leaking out of the tables

- **App** (`app-touchpoints.md`): 96 touchpoints, broken down as:

  | Category | Count |
  |---|---|
  | launch | 8 |
  | resume | 6 |
  | headless | 7 |
  | models | 7 |
  | efforts | 3 |
  | skills | 7 |
  | driver install | 10 |
  | driver probe | 3 |
  | driver test | 2 |
  | usage | 7 |
  | transcript | 3 |
  | worker guard | 5 |
  | Operator | 13 |
  | installer | 1 |
  | version | 5 |
  | other | 8 |

  `Harness+Agents.swift` is the intended single switch. Outside it there are 7 more `switch`
  statements over the agent and about 74 hard-coded agent checks or literals in about 37 files:
  - the Operator assumes Claude in about 20 places;
  - usage has one struct field per vendor;
  - an Antigravity "uncorroborated" heuristic is checked at 10 call sites;
  - `.claude` is the default agent in 6 places.
- **Daemon and hooks** (`daemon-touchpoints.md`): 90 touchpoints. The agent modules exist, but the
  engine and the router still branch per harness (table in §3 of that file):
  - `status.py` has 11 `agy_*` fields on `Turn`, evidence sources named after harnesses
    (`claude_file`, `codex_title`, `codex_rollout`, `agy_statusline`), and raw event names
    (`"Stop"`, `"StopFailure"`);
  - `hook_router.py` has about 60 lines of `ev.agent == "agy"`;
  - `service.py` hard-wires each harness's tick plans;
  - the route lists are hard-coded twice, in `hook_client.py:42` and `hook-transport.sh:9`.
- **A neutral vocabulary already half exists.** `models.Transition` has `sessionStart`, `working`,
  `needsInput`, `done`, `subagentStart`, `subagentStop`, `promptStart` and `promptEnd`, plus a
  metadata-only `None`. But `HookEvent` carries single-harness fields (`stop_error`, `fully_idle`,
  `user_input`), and the engine still reads `event_name`.

### E2. The compatibility check gives one bit per run

From `compat-coverage.md` §3:

- `compat-check.sh` collects step names only and prints `4/4 Not verified: <steps> failed`. One red
  test anywhere leaves every CLI unverified, and the contract suites always judge all four captures.
- A capture turn that fails writes nothing, so the contract suites go on judging the old fixture.
- No test carries a feature tag. Three tests cover several harnesses at once.

Untested touchpoints include:

- Antigravity:
  - usage, although 60 of the 64 captured status-line posts carry `quota`;
  - needs-input (no approval turn);
  - the worker-reply reader (`transcript.jsonl` is read, `transcript_full.jsonl` is captured).
- Codex: background terminals.
- Claude:
  - the session file's `waiting` status;
  - `StopFailure`;
  - `/clear`;
  - teammates;
  - the 7-day window.
- Pi: needs-input.
- Every harness:
  - resume, worker, review and Operator launches, checked only as flags in `--help`;
  - the screen markers.

### E3. All four CLIs report their own state over `OSC 7501`, and iTerm2 hands it to the API

`OSC 7501` is the "Program Status" protocol (rev 0.4, Mitchell Hashimoto, October 2026; spec
mirrored at <https://docs.otty.sh/vt/osc/osc-7501>):

- form: `OSC 7501 ; state=<idle|working|blocked|done|error|clear> [: kind=<permission|question|auth>] [: app=…] [: id=…] [: msg=<base64>] ST`;
- `working` and `blocked` are dropped at the next prompt (`OSC 133;A`) or when the program exits.

`OSC 21337` is iTerm2's own session-status sequence (<https://iterm2.com/documentation-session-status.html>).

Each TUI ran in a pty with a scratch config and one prompt that needs a shell command. The probe
answered `OSC 7501;?` the way iTerm2 does. Sequences recorded:

| CLI | Start | Trust prompt | Turn | Tool approval | Turn end |
|---|---|---|---|---|---|
| Claude 2.1.337 | queries `7501;?`, then `idle` | `blocked:kind=permission:msg=` "trust this folder" | `working` (msg = a summary of the step) | auto-allowed on this account, not seen | `done` |
| Codex 0.174.0 | `idle` | `blocked:kind=permission:id=startup/trust` | `working` | `blocked:kind=permission` | `idle` (no `done`) |
| Antigravity 1.5.25 | queries `7501;?`, a brief `blocked:kind=auth`, then `idle` | not shown (trusted by `--settings`) | `working` | `blocked:kind=permission:msg=` "Approve Bash: echo hi > probe.txt" | Esc gave `idle` |
| Pi 1.8.0 | queries `7501;?`, then `idle` | not shown | `working` | n/a (no approvals) | `done` |

Codex also writes `OSC 21337;status=Working|Waiting|Idle;indicator=#…;detail=…` alongside each
`7501`, and its `detail` names what it is doing ("Starting MCP servers (1/2)").

iTerm2 3.7.9, probed through the daemon's own `ItermBridge` connection (`iterm_status_probe.py`):

- The session variable **`status`** follows `OSC 7501`: `working` reads "working", `blocked`
  reads "waiting" and `done` reads "done".
- A `VariableMonitor` on `status` pushed every change: `working → waiting → Waiting → done`.
- `OSC 21337` writes the same variable with its display text ("Waiting"), so case and wording
  differ by emitter.
- The app-scope variables `workingSessionCount` and `waitingSessionCount` count across all
  sessions.
- **Not exposed** in any variable tried: the `blocked` kind, `msg` and `app`. The names tried were
  `status`, `statusText`, `statusDetail`, `programStatus`, `agentState` and a few more; whether
  iTerm2 publishes them under another name is an open point.

Caveats:

- Claude emits only after the terminal answers the `7501;?` query, which iTerm2 does.
- Per the sources:
  - Claude does not emit inside tmux;
  - `CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1` turns it off;
  - iTerm2 turns `done`/`error` into idle when a key is pressed;
  - terminals rank records differently.

### E4. MCP is common to all four, as a pull channel with a usable identity

From `extension-channels.md` §1 and the two live probes:

- **Every harness is an MCP client** over stdio and streamable HTTP:
  - Claude: `--mcp-config` plus `--strict-mcp-config`, per session (probed);
  - Codex: `[mcp_servers.*]` in `config.toml`; `-c` should work per session but was not tried;
  - Pi: an extension calling `pi.registerMcpServer()` per run (documented);
  - Antigravity: `agy mcp add`, or a plugin; no per-session path was found.
- **What the server learns:**
  - Claude 2.1.337 spawned the probe server with:
    - `CLAUDE_CODE_SESSION_ID`, matching the session's `session.id`;
    - `CLAUDE_PROJECT_DIR`;
    - an inherited `ITERM_SESSION_ID`;
    - a `CLAUDE_CODE_MESSAGING_SOCKET`.
  - Its `tools/call` `_meta` carries `claudecode/toolUseId` and a `progressToken`.
  - **`CLAUDE_PID` in that environment is not the session's pid**: it was inherited from the shell
    that launched the probe (pid 97478, the calling session).
  - Codex 0.174.0 spawned the server with **no** harness or iTerm variables: the env is filtered,
    and only `env_vars` passes names through, as AiTerm's Codex Stop server already does with
    `ITERM_SESSION_ID`.
  - The one identity that works for every harness is the server's **parent pid**, the harness
    process, which the daemon already maps to a tab.
- **Client capabilities** seen at `initialize`: both offered elicitation (form and url) and the
  2026-07-28 `server/discover`; Claude also offered `roots` and the tasks extension.
- **Push into a running session over MCP: only Claude, and not usable here.**
  - Claude "channels" (`notifications/claude/channel`) need `--channels` with an allowlisted plugin,
    or `--dangerously-load-development-channels`. That flag asks for confirmation at every start
    and is ignored with `-p`.
  - On Team and Enterprise organisations it stays blocked until an Owner enables it
    (`extension-channels.md` §2.1).
- Non-MCP push paths exist but are bespoke:
  - Codex: `codex queue --thread … --message`, or app-server `turn/steer` / `thread/queue/add`;
  - Pi: an extension's `pi.sendUserMessage(…, {deliverAs:"steer"|"followUp"})`;
  - Antigravity: a hook's `injectSteps`, only at the next model call.
- In `codex exec` the probe's tool call was refused, because exec mode cannot ask for an
  approval. A Codex MCP server that AiTerm owns needs its tools pre-approved; that is a touchpoint
  of its own.

### E5. OTEL is a cost and token ledger, not a state channel

- **Claude**, with `CLAUDE_CODE_ENABLE_TELEMETRY=1` and OTLP over http/json to a local receiver,
  sent:
  - `user_prompt`, `tool_decision`, `tool_result`, `api_request` (model, effort, tokens,
    `cost_usd`), `assistant_response`, `mcp_server_connection` and `plugin_loaded`;
  - `session.id` on every event;
  - metrics `token.usage`, `cost.usage` and `active_time.total`.
- **Codex** (`[otel]`) sent `conversation_starts` (model, effort, approval policy, MCP servers),
  `user_prompt`, `sse_event` (tokens), `tool_decision`, `tool_result` and `turn_ttft`, keyed by
  `conversation.id`.
- Neither sent rate limits, a needs-input state or an explicit turn end.
- Both put the account email and ids on every record.
- Antigravity has no documented exporter, and Pi has none.

### E6. Each harness can carry one AiTerm bundle

From `extension-channels.md` §2:

- **Claude**: a plugin (hooks, including `http` handlers, MCP, skills, monitors), loadable per
  session with `--plugin-dir`. Its status line is not a plugin part, but `--settings` is per
  session.
- **Codex**: plugins (`hooks/hooks.json`, MCP, skills), with no per-session plugin flag. Hooks can
  come from `sessionFlags` (`-c`), but non-managed hooks need hash trust or
  `--dangerously-bypass-hook-trust`. Hook handlers include `mcpTool`.
- **Antigravity**: plugins in the open Agent Plugins shape (skills, MCP, hooks, `bin/`), with no
  per-session flag; `--settings` is per session but does not load hooks.
- **Pi**: a package or extension, loaded per run with `-e`.

### E7. Codex's shared app-server daemon: promising, but not settled

- Codex 0.174 starts a background app-server daemon (`--no-daemon` opts out) whose unix socket
  speaks JSON-RPC over WebSocket, with no authentication (`extension-channels.md` §2.2).
- Its schema has `thread/status/changed` (`idle | systemError | active{waitingOnApproval |
  waitingOnUserInput}`), token usage with the context window, rate limits, subagent lineage,
  background terminals, steer and queue.
- A TUI on a scratch `CODEX_HOME` ran its whole session **without** opening a daemon socket in
  that home. A second client never saw a TUI thread, so attaching to the person's real daemon is
  unproved.

## The touchpoint catalog

Each row is a capability: one thing AiTerm needs from a harness, named in AiTerm's terms. This is
the schema an adapter would implement. "Today" gives each harness's mechanism. Ids point into the
appendices: `A:` is `app-touchpoints.md`, `D:` is `daemon-touchpoints.md`. The coverage column
says whether a compatibility test guards it: ✓ covered, ~ partly, ✗ none, n/a unsupported.
CC = Claude Code, CX = Codex, AG = Antigravity, PI = Pi.

### 1. Lifecycle and state (the status dot)

| # | Capability | CC today | CX today | AG today | PI today | Covered | Shared channel |
|---|---|---|---|---|---|---|---|
| 1.1 | Session started / new conversation (`/clear`, resume, compaction kept apart) | hook `SessionStart.source` | hook `SessionStart.source` | hook `SessionStart` + post classification | ext `session_start.reason` | ~ (only AG tests `/clear`) | — (needs the harness) |
| 1.2 | Turn working | hook `UserPromptSubmit`, session file `busy` | hook `UserPromptSubmit`, rollout `task_started`, title spinner | hook `PreInvocation`, status line `agent_state` | ext `agent_start`/`turn_start` | ✓ | **OSC 7501 `working`** (all four, E3) |
| 1.3 | Needs input, and why (permission, question, auth, trust) | hooks `PermissionRequest`, `Notification` types, session file `waiting`, trust screen | hook `PermissionRequest`; no trust recognition (D:T63) | status line `tool_confirmation_pending`, transcript `ask_question`, trust screen | ext `ui_prompt_start/end`, trust screen | ~ (AG and PI untested) | **OSC 7501 `blocked`** + `kind`; kind not yet readable from iTerm2 |
| 1.4 | Turn ended: done | hook `Stop`, session file `idle` | MCP-tool `Stop`, rollout `task_complete`, title | hook `Stop` (`fullyIdle`) | ext `agent_settled` | ✓ | **OSC 7501 `done`** (CX reports `idle`) |
| 1.5 | Turn ended: error, with reason and reset time | hook `StopFailure.error` + transcript `resetsAt` | ✗ | `Stop.terminationReason` ignored (D:T41) | ✗ | ✗ | OSC 7501 `error` (not seen yet) |
| 1.6 | Turn ended: interrupted | transcript `[Request interrupted` | rollout `turn_aborted` | ✗ | ✗ | ✗ | — |
| 1.7 | Nested prompt restores the prior state | — | — | — | ext `ui_prompt_*` | ✗ | OSC 7501 `blocked` → previous state |
| 1.8 | The person's own prompt ("your prompt") | `UserPromptSubmit.prompt` | `UserPromptSubmit.prompt` | ✗ (`lastUserInput` unused) | ✗ | ~ | — |

### 2. Identity and placement

| # | Capability | CC | CX | AG | PI | Covered | Shared channel |
|---|---|---|---|---|---|---|---|
| 2.1 | Which tab a post belongs to | pid via session-file scan (header sent, ignored: D:T24) | header `X-AiTerm-iTerm-Session` | header + corroboration gate (D:T22) | header | ~ | header for all; MCP: parent pid |
| 2.2 | Process is this agent | argv[0] | argv[0] | argv[0] | `node` + argv[1] `pi`; not behind a runner (D:T78) | ✗ | — (process table) |
| 2.3 | Conversation id | hook `session_id` | hook `session_id` (thread), kept in `user.aiterm_codex_thread` | `conversationId` | `getSessionId()` | ✓ | — |
| 2.4 | Transcript location | `transcript_path` | rollout by thread glob | `transcriptPath` or derived | ✗ | ~ | — |
| 2.5 | CLI version of the running tab | session file `version` | rollout `cli_version` | status line `version` | ✗ | ~ | — |
| 2.6 | Agent cwd | hook + session file | hook | hook | hook | ✓ | MCP `roots`, parent pid's cwd |
| 2.7 | Process start (the work boundary) | session file `startedAt` | `ps -o lstart` | ✗ | ✗ | ✗ | process table, for all |
| 2.8 | Foreign or nested CLI posts rejected | `hookEventName` check | ✗ | post classification | `ctx.hasUI` only | ~ | — |

### 3. Children and background work

| # | Capability | CC | CX | AG | PI | Covered | Shared channel |
|---|---|---|---|---|---|---|---|
| 3.1 | Subagent started / ended | hooks `SubagentStart/Stop` + child transcript tail (SubagentStop waited on) | hooks `SubagentStart/Stop` | inferred: empty `lastUserInput`, `Stop.fullyIdle`, status line `subagents[]` | n/a | ~ (CX end parse only) | — |
| 3.2 | Subagent label | transcript `Agent` call | rollout `SubAgentActivity` | transcript `invoke_subagent` | n/a | ~ | — |
| 3.3 | Teammates | transcript + `background_tasks` | n/a | n/a | n/a | ✗ | — |
| 3.4 | Background shells and tasks | `Stop.background_tasks` + transcript task notifications | rollout `exec_command` session ids (display only) | transcript prose regex + status line `task_count` | n/a | ~ (CX ✗) | — |
| 3.5 | Question waiting inside a turn | Notification `elicitation_*` | — | transcript `ask_question` | — | ✗ | OSC 7501 `blocked:kind=question` |

### 4. Usage and context

| # | Capability | CC | CX | AG | PI | Covered | Shared channel |
|---|---|---|---|---|---|---|---|
| 4.1 | Account limit windows (5h, week, spend) | status line `rate_limits` | rollout `token_count.rate_limits` | status line `quota` | relays Codex's limits | ~ (AG ✗, CC 5h only) | — (OTEL has none) |
| 4.2 | Limit resets | not read | `codex app-server account/rateLimits/read` | ✗ | ✗ | ✗ | — |
| 4.3 | Context fill % | status line | rollout `token_count.info` | status line | ext `getContextUsage()` | ✓ | — |
| 4.4 | Context tokens | status line | ✗ | ✗ | ✗ | ✗ | OTEL `api_request` tokens (CC, CX) |
| 4.5 | Usage page link and caption | URL | URL | falls back to the Codex URL | falls back to the Codex URL | ✗ | — |

### 5. Launch and control

| # | Capability | CC | CX | AG | PI | Covered |
|---|---|---|---|---|---|---|
| 5.1 | Task launch: model, effort, bypass (A:L2, E2) | `--model --effort` | `--dangerously-bypass… -m -c model_reasoning_effort=` | `--dangerously-skip-permissions --model M-E` | `--model --thinking` | ~ (flags in `--help`) |
| 5.2 | Prompt placement and long prompts (A:L3, L4) | positional | positional | `-i` | positional | ~ |
| 5.3 | Resume a conversation (A:R1–R5) | `--resume` | `resume <id>` | `--conversation` | `--session` | ~ (flags only) |
| 5.4 | Read-only review tab (A:L6) | denials, never reached | `--sandbox read-only …` | deny settings | ✗ | ✗ (no caller) |
| 5.5 | Headless read-only answer (A:H1–H3) | `-p --output-format json` | `exec -o file` | `-p --output-format json` | `-p` | ✓ |
| 5.6 | Worker launch under the guard (A:L8, G1–G5, O6) | `--plugin-dir` guard hook, `--disallowedTools` | PATH shims, `allow_login_shell=false` | `--add-dir` policy, `ask_question` deny | n/a | ✗ (probes opt-in) |
| 5.7 | Operator launch (A:O1–O4) | `--mcp-config`, gate hook, `--append-system-prompt-file`, trust write | n/a | n/a | n/a | ~ (flags) |
| 5.8 | Install CLI, read version (A:I1, V1) | installer URL, `--version` | same | same | same | ✗ |

### 6. Catalogue

| # | Capability | CC | CX | AG | PI | Covered |
|---|---|---|---|---|---|---|
| 6.1 | Models and per-model efforts (A:M2, E3) | `cache/model-catalog/*.json` + `.claude.json` | `models_cache.json` | `agy models` | `pi --list-models` | ✓ (CC extras ✗) |
| 6.2 | Skills and commands, sigil (A:S1–S7) | folders + plugin cache walk | folders + plugin cache, `$` | `agy plugin list --json` | `pi --mode rpc get_commands` | ~ (CC, CX ✗) |

### 7. Delivery (typing into a running session)

| # | Capability | CC | CX | AG | PI | Covered | Shared channel |
|---|---|---|---|---|---|---|---|
| 7.1 | Screen readable: input box, prompt markers (D:T64–T66) | `❯`, menus, ruled frame | `›`, menus | `>`, menus | ✗, so delivery is off | ~ (delivery check) | OSC 7501 says idle/blocked without the screen |
| 7.2 | Paste and submit, verdict per version (D:T69–T71) | bracketed paste, `\r` | same | same | off | ✓ (delivery check) | Codex `queue`/`steer`, Pi `sendUserMessage` (bespoke) |
| 7.3 | Startup and update offers (D:T67) | trust screen | update prompt, Esc | trust screen | — | ~ | OSC 7501 `blocked:id=startup/trust` (CX) |

### 8. Driver (what AiTerm installs)

| # | Capability | CC | CX | AG | PI | Covered |
|---|---|---|---|---|---|---|
| 8.1 | Install, repair, ownership (A:D1–D10) | `settings.json` hooks + status line | `config.toml` block + MCP Stop server | `hooks.json` + `settings.json` status line | `extensions/aiterm-status.ts` | ~ (AG status line ✗) |
| 8.2 | Probe and test (A:P1–P3, T1–T2) | file probe, test post | same | same | `pi --mode rpc` test | ✗ live |
| 8.3 | Transport (D:T1–T9) | `aiterm-hook.sh` command hooks | command hooks + MCP-tool Stop | command hook answering `{}` | Node `http` over the socket | ✓ |

### 9. Operator and workers

| # | Capability | CC | CX | AG | PI | Covered | Shared channel |
|---|---|---|---|---|---|---|---|
| 9.1 | Operator tools (D:T80) | MCP `/operator` | n/a | n/a | n/a | ✗ | **MCP**, open to all four |
| 9.2 | Operator shell gate (D:T81) | `PreToolUse` hook `onFailure:block` | n/a | n/a | n/a | ✗ | per-harness hooks (CX `mcpTool` handler) |
| 9.3 | Worker's last reply (A:X1–X2) | transcript `assistant` | rollout `agent_message` | transcript `PLANNER_RESPONSE` | n/a | ~ (AG ✗) | an MCP `report` tool, or OSC 7501 `msg` |
| 9.4 | Suppress the worker's question tool (A:O6) | `--disallowedTools AskUserQuestion` | `-c tools.experimental_request_user_input.enabled=false` | `PreToolUse` deny | n/a | ~ | — |

The appendices hold the per-field detail behind each row: event fields, regexes, paths and file:line.

## Recommendation

**Use a layered design with one adapter per harness and a shared base layer underneath, and let a
capability manifest drive both the code and the compatibility check.**

1. **Layer 0, universal and nothing to install: state from `OSC 7501` through iTerm2's `status`
   variable.**
   - All four CLIs already report `working`, `blocked` and `done`/`idle` (E3).
   - The daemon would subscribe with a `VariableMonitor` per tab and treat the variable as
     first-class evidence. It answers the status dot for any agent, including a hand-started one or
     a fifth harness.
   - Hooks then only add what the terminal cannot carry: the conversation, subagents, background
     work, usage, stop errors.
   - This is what lets the engine lose `claude_file`, `codex_title`, `agy_statusline` and most of the
     Antigravity heuristics. Each goes only once a shadow run shows the new source agrees with it.
2. **Layer 1, shared and light to install: one AiTerm MCP server for requests from an agent.**
   - Uses: the Operator's tools (Operator on any harness, not only Claude), worker reports, helper
     tabs.
   - Identity is the parent pid.
   - MCP stays a pull channel: it cannot report state, because the model decides when to call it.
     Push into a session stays keystrokes, behind the per-version delivery verdict.
3. **Layer 2, per harness: an adapter.** For each harness, one Swift `Harness` value and one daemon
   `agents/<name>.py`, implementing a declared contract:
   - **Ingest**: turn native posts into AiTerm events only, with no raw `event_name` reaching the
     engine. The events are session started (with a reason), turn working, needs input (with a kind),
     turn ended (done, error with code and reset, or interrupted), subagent started or ended, work
     list, usage windows, context, and identity (conversation, transcript, version, model, effort).
   - **Launch, resume, headless, catalogue and skills**, as the `Harness` table does today, with the
     7 switches and about 74 literals moved behind it.
   - **Ship as one bundle where the harness allows**: a Claude plugin directory, a Pi extension, the
     Codex hook block and MCP entry, an Antigravity plugin.
   - This reverses 6f's "no protocol per agent" on purpose. The leak census (E1) shows that a
     convention without a contract did not hold.
4. **A capability manifest, `compat/capabilities.json`**:
   - shape: harness × capability → `native` (and by which mechanism), `derived`, or `unsupported`;
   - its rows are the catalog above;
   - the app and the daemon read it in place of today's scattered `support`, `reports_usage`,
     `input_box` and `statusline_route` flags.
5. **Conformance tests are written once against the schema and run per harness.**
   - Every compatibility test is parametrised by harness and tagged with the capability it proves.
     The same "a plain turn reads as started → working → done" test runs over each capture through
     the real router and engine, not per-harness parsers in isolation.
   - A guard test fails when a `native` or `derived` cell has no test.
   - `compat-check.sh` prints the matrix (pass, fail, unsupported, untested) and verifies each CLI
     on its own row.
   - The `OSC 7501` recording from `osc_probe.py` becomes one more capture turn. It needs no iTerm2
     and no AiTerm driver, so it is the cheapest check of the base layer.

**Do not build on these:**
- Claude channels, for push: development flag, a dialog at every start, blocked by organisation
  policy.
- OTEL, for state: no state, no limits, and it carries the account's email.
- ACP: it hosts its own sessions and cannot attach to a TUI in iTerm2.
- Codex's app-server daemon as a status bus: only one harness, and attaching is unproved (E7).
  Keep it as an open point: Codex is where it would save the most.

### Migration order

Each step stands alone and ships on its own.

1. **Manifest and matrix.**
   - Add `compat/capabilities.json` from this catalog.
   - Tag and parametrise the existing contract tests and split the three multi-harness ones.
   - Record capture turns one by one and print the matrix with per-CLI verification.
   - No behaviour change, and it gives the "which feature broke" report first.
2. **Close the untested cells the matrix shows.** Examples: Antigravity usage and approval,
   Antigravity worker reply, Codex background terminals, Claude `waiting`, `/clear`, a Pi prompt.
3. **`OSC 7501` as evidence, in shadow.** The daemon reads `status` beside today's sources and
   logs where they disagree. Then retire the Codex title spinner, the Claude session-file status,
   Antigravity's status-line state and its `ask_question` inference, each with its own capture
   proof. This also closes the Codex trust-prompt gap (D:T63).
4. **Daemon adapter contract.** Move the leaks out of `status.py`, `hook_router.py`, `service.py`,
   `delivery.py` and `resolver.py` into the agent modules behind the event schema. Contract and wire
   goldens stay byte-equal.
5. **App adapter.** Move the 7 switches and about 74 literals behind `Harness`; one usage list in
   place of one struct field per vendor.
6. **Per-session bundles**, after a probe of Codex hook trust and Antigravity per-session hooks:
   launch-time `--plugin-dir`, `--settings`, `-c` and `-e`, so a task launch needs no global config
   edit. Global install stays for hand-started sessions, if the shadow run shows `OSC 7501` alone is
   not enough for them.
7. **MCP for every harness**: the Operator on any agent, and an MCP-tool route for worker reports.

## Incidental findings

These were found while cataloguing. Each needs its own check before anything acts on it.

- **Verified here:** Claude's hooks are command hooks (`compat/drivers/claude-settings.json`: every
  `"type": "command"`), while `daemon/aitermd/models.py:25,69` and `docs/status-model.md` still say
  they travel over HTTP. Whether Claude's `Stop` can now die with a deleted worktree, as Codex's did,
  is unverified.
- **Reported by the inventories, not checked here:**
  - Signal prompt editors are fixed to Claude, so a Codex skill would be written `/name` instead of
    `$name` (A:S7).
  - `readOnly: true` is never passed, so the read-only review arguments never run (A:L6).
  - Resume drops the bypass flags when the conversation's agent differs from the task's (A:R2).
  - `CODEX_HOME` is never resolved (A:N1).
  - Antigravity is left out of `weeklyUsage` (A:U4).
  - Pi behind a runner is not detected (D:T78).
  - Antigravity's `PostInvocation` and Pi's `model_select` are mapped but dead (D:T90).
  - Pi's limits fill the Codex footer (D:T60).

## Open points

- **Does iTerm2 expose `kind`, `msg` and `app` of an `OSC 7501` record?** Without `kind`,
  permission and question cannot be told apart from the variable alone.
  - To settle it: read iTerm2 3.7's variable list (Inspector › Variables, or the Python API source),
    or ask upstream.
  - Fallback: keep hooks for the kind.
- **Does every CLI emit `error`, and does Antigravity emit `blocked:kind=question` for
  `ask_question`?** To settle it: two capture turns, a forced API error and a question.
- **Claude's tool-approval `blocked`** was not seen, because this account auto-allows. To settle
  it: rerun `osc_probe.py` with `--permission-mode default` and a command that needs approval.
- **Codex reports `idle`, not `done`, at a turn's end.** The engine must read idle after working as
  done. Check whether a later Codex release changes this.
- **Codex's app-server daemon:** do TUI threads appear on the shared daemon, and can a second client
  subscribe? To settle it: a TUI on the real `CODEX_HOME` and a read-only `thread/loaded/list`.
  This touches the person's daemon, so ask first.
- **Per-session hooks:**
  - Codex: are `-c hooks…` honoured without `--dangerously-bypass-hook-trust`?
  - Antigravity: can hooks be loaded for one session at all?
  These decide migration step 6.
- **Does `OSC 7501` survive AiTerm's own launches?** iTerm2 profiles, `ssh`, and the worker guard's
  wrapper scripts. To settle it: the shadow run of step 3.
