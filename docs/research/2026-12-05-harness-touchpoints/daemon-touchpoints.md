# AiTerm daemon and hooks: harness touchpoint catalog

Scope: `daemon/aitermd/**` and `hooks/**` at `feat/compatibility` (74d09971). The Swift side is in scope only
where the daemon depends on it: the event lists the app installs (section 1) and a short list of pointers
(section 5). Paths are relative to the repository root; `d/` means `daemon/aitermd/`.

Harnesses: **CC** Claude Code, **CX** Codex, **AG** Antigravity (`agy`), **PI** Pi.

---

## 1. The event mapping (seed of a neutral schema)

### 1.1 The AiTerm-internal vocabulary today

`d/models.py:14` `Transition` is what a hook says happened to a turn:

| Internal kind | Meaning |
|---|---|
| `sessionStart` | A new conversation. Resets the turn, children, `stop_work`, `stopped_on` (`d/status.py:188-198`) |
| `working` | A turn runs. Sets `hook_at`, clears `stopped_on` and `stop_work`, clears `deferred_done` |
| `needsInput` | Blocked on the person |
| `done` | Turn ended. Deferred while children run (`d/status.py:317-325`) |
| `subagentStart` / `subagentStop` | Child counted / released, by `subagent_id` |
| `promptStart` / `promptEnd` | Nested input prompt, which restores the state it interrupted (PI only today) |
| `None` | Metadata only: context, cwd, conversation, transcript (applied by `apply_metadata`) |

Tick evidence is a second, smaller vocabulary, `d/status.py:25-29`: `EvidenceState` = `working | needsInput | done`,
with `EvidenceSource` = `claude_file | codex_title | codex_rollout | agy_statusline`. Each source has its own
precedence rule inside `_apply_state` (`d/status.py:262-336`).

The `HookEvent` side fields (`d/hook_events.py:15-56`) say more than the kind:

| Field | Filled by | Read by |
|---|---|---|
| `session_id` (conversation) | all | resolver, router, status |
| `cwd` | all | resolver `_by_cwd`, `apply_metadata(cwd=)` |
| `iterm_session_id` | CX, AG, PI (header). CC's posts carry the header but the parser ignores it | resolver header placement |
| `context_percent` | PI hook. CC and AG get it from the status line | `apply_metadata` |
| `context_tokens` | CC status line only | `apply_metadata` |
| `subagent_id`, `subagent_label` | CC and CX `SubagentStart/Stop` (`agent_id`, `agent_type`) | `subagent_started` |
| `subagent_transcript` | CC `SubagentStart` | `release_dead_subagents` |
| `running_subagents` | CC `Stop.background_tasks` | `_apply_event` drops unlisted children |
| `background_work` | CC `Stop.background_tasks`. AG Stop, filled in by the router from the transcript | `stop_work` |
| `display_shells` | CC `Stop.background_tasks` | `shell_snapshot` |
| `prompt` | CC and CX `UserPromptSubmit.prompt` | `your_prompt` |
| `event_name` | all: the **raw harness event name** | status.py, hook_router.py and CodexThreads branch on it (a leak) |
| `transcript` | CC `transcript_path` (not from a child post), AG `transcriptPath` | readers |
| `stop_error` | CC `StopFailure.error` | `StoppedOn` |
| `fully_idle` | AG `Stop.fullyIdle` | AG reconciliation |
| `user_input` | AG `lastUserInput` | `classify_agy_post` |

### 1.2 Events subscribed and how each maps

Installed by the app: `app/Sources/AiTermCore/Harnesses/ClaudeSettings.swift:9-10`,
`app/Sources/AiTermCore/Hooks/CodexHookConfig.swift:8`, `app/Sources/AiTermCore/Harnesses/AgyDriver.swift:17`, and
for PI `hooks/pi-aiterm-status.ts:101-124`. Parsed in `d/agents/{claude,codex,agy,pi}.py`.

**Claude Code** (`/hook/claude`, command hooks via `aiterm-hook.sh`, `async: true`, except `SubagentStop`, which CC waits on: `ClaudeSettings.swift:42-48`)

| CC event | Fields read | Internal | Notes |
|---|---|---|---|
| `SessionStart` | `session_id`, `cwd`, `source`, `transcript_path` | `sessionStart`. `source=="compact"` gives `None` | `source=="clear"` also read raw in the router (`d/hook_router.py:292`) |
| `UserPromptSubmit` | `prompt` | `working` | `your_prompt` attribution |
| `Stop` | `background_tasks[]` (`type`, `status`, `id`, `command`, `description`, `server`) | `done` + `running_subagents` + `background_work` + `display_shells` | `d/agents/claude.py:155-158` |
| `StopFailure` | `error` (default `"unknown"`) | `done` + `stop_error` | `d/agents/claude.py:159-161` |
| `PermissionRequest` | — | `needsInput` | via `SIMPLE_EVENTS` |
| `Notification` | `notification_type` ∈ {`permission_prompt`,`agent_needs_input`,`elicitation_dialog`,`elicitation_url_dialog`} | `needsInput` | `d/agents/claude.py:26,164-167` |
| `Notification` | `notification_type == "agent_completed"` | `done` | any other type is dropped |
| `SubagentStart` | `agent_id` (required), `agent_type`, `transcript_path`, `agent_transcript_path` | `subagentStart` + `subagent_transcript` | |
| `SubagentStop` | `agent_id`, `agent_type` | `subagentStop` | release waits for the transcript tail |
| (any) | `agent_id` present | the post's `transcript` is dropped | a subagent's post never names the parent transcript (`d/agents/claude.py:140`) |
| (any) | `hookEventName` present | post rejected | another CLI that runs `~/.claude/settings.json` hooks (Grok Build) (`d/agents/claude.py:135-138`) |

**Codex** (`/hook/codex`. Command hooks via `aiterm-hook.sh` with `async = true`. `Stop` is an `mcp_tool` hook on the `aiterm_hooks` server, tool `post_codex_hook`, delivered to `/mcp` and then `/hook/codex`)

| CX event | Fields read | Internal |
|---|---|---|
| `SessionStart` | `session_id` (thread), `cwd`, `source` | `sessionStart`. `compact` gives `None` |
| `UserPromptSubmit` | `prompt` | `working` |
| `Stop` (MCP) | `session_id`, `cwd`, `hook_event_name`. Also sent and never read: `model`, `turn_id`, `stop_hook_active`, `last_assistant_message` (`CodexHookConfig.swift:22`) | `done`. No work list |
| `PermissionRequest` | — | `needsInput` |
| `SubagentStart` / `SubagentStop` | `agent_id`, `agent_type` | `subagentStart` / `subagentStop` |
| (`Notification`, `StopFailure`) | not subscribed, not parsed | — |

**Antigravity** (`/hook/agy`. One named `aiterm` command hook in `~/.gemini/config/hooks.json` that answers `{}`, runs in the foreground and has `timeout: 5`. The payload uses camelCase)

| AG event | Fields read | Internal (parser) | Router reclassification (`d/hook_router.py:174-185, 298-317`) |
|---|---|---|---|
| `SessionStart` | `hookEventName`, `conversationId`, `cwd`, `transcriptPath`, `lastUserInput` | `sessionStart` | own: `sessionStart`. Subagent: `subagent_started(child=conversationId)`. Foreign: dropped |
| `PreInvocation` | same | `working` | subagent: `subagent_started` (first time) |
| `Stop` | + `fullyIdle` (bool). `terminationReason` is **not** read | `done` (+`fully_idle`) | subagent with `fullyIdle: true` gives `subagent_stopped`. Own with `fullyIdle: false` reads the transcript into `background_work` |
| `PostInvocation` | — | `None` in `AGY_EVENTS` but **not subscribed** (dead mapping) | — |
| (`PreToolUse`) | deliberately not subscribed: a `{}` answer denies the tool (`AgyDriver.swift:7-9`) | — | — |

**PI** (`/hook/pi`. In-process extension, schema 8. Field names are AiTerm's own, built by the extension)

| PI extension event | Body | Internal |
|---|---|---|
| `session_start` | `reason` | `sessionStart` when `reason` ∈ {`startup`,`new`,`resume`,`fork`}, else `None` (`reload` and no reason are treated like a compaction) |
| `agent_start` | — | `working` |
| `turn_start` | — | `working` (mends a lost `agent_start`) |
| `turn_end` | — | `None` (context refresh) |
| `agent_settled` | — | `done` |
| `ui_prompt_start` / `ui_prompt_end` | — | `promptStart` / `promptEnd` |
| `thinking_level_select` | `reasoning` (unread) | `None` |
| `model_select` | `model` (unread) | **dropped**: not in `PI_EVENTS` (`d/agents/pi.py:17-31`) |
| `provider_stream_event` (`provider=="openai-codex"`, `data.type=="codex.rate_limits"`) | posted as `hook_event_name: "rate_limits"` + `vendor:"codex"` + `rate_limits` | usage for vendor **codex**, not a HookEvent (`USAGE_PARSERS`) |
| every post | `session_id` (`ctx.sessionManager.getSessionId()`), `cwd`, `model`, `reasoning`, `context_percent` (`ctx.getContextUsage().percent`) | `model` and `reasoning` are never read by the daemon |

**Status lines** (not hooks. `/statusline` for CC, `/statusline/agy` for AG. CX and PI have none)

| Route | Kind | Evidence |
|---|---|---|
| CC `/statusline` | `None` (metadata + usage) | none: CC's turn evidence comes from its session file |
| AG `/statusline/agy` | `None` + tick `Evidence(source="agy_statusline")` from `agent_state` | `working`/`tool_use`/`reviewing` give working, `idle` gives done, and `tool_confirmation_pending: true` turns either into needsInput. `authenticating` and failure states say nothing (`d/agents/agy.py:137-149`) |

---

## 2. Touchpoint catalog

Format: **T# name** [category]. One line per harness. **Gap**: harnesses that lack it. **Where**: file:line.

### transport

**T1 Hook command transport** [transport]
- CC: hook command `aiterm-hook.sh <sock> /hook/claude 2`, stdin piped to curl over the unix socket.
- CX: the same with `/hook/codex`, for every event except `Stop`.
- AG: the same with `/hook/agy`, then `; printf '{}'`, in the foreground.
- PI: n/a, the extension posts itself (T4).
- All: headers `X-AiTerm-Hook: 1` and `X-AiTerm-iTerm-Session: $ITERM_SESSION_ID`. Owner and mode checks on the support root, runtime dir and socket.
- **Leak**: the route allow-list is hard-coded per harness in shell.
- Where: `hooks/aiterm-hook.sh:1-4`; `hooks/hook-transport.sh:3-22` (allow-list at `:8-11`).

**T2 Claude status-line shim** [transport/status-line]
- CC: posts to `/statusline` **in the background** with a 0.3 s budget, then runs the person's original command from `statusline-original.cmd`.
- Where: `hooks/claude-statusline-shim.sh:8-15`.

**T3 Antigravity status-line shim** [transport/status-line]
- AG: posts to `/statusline/agy` **in the foreground**, because AG can stop the process group. The original command is `statusline-original-agy.cmd`.
- **Gap**: CX and PI have no status line.
- Where: `hooks/agy-statusline-shim.sh:8-15`.

**T4 PI in-process extension transport** [transport]
- PI: Node `http.request` over `socketPath` (`__AITERM_HOOK_SOCKET__`) to `/hook/pi` with a 1.5 s timeout.
- Posts are serialised through one promise queue to keep their order, and the same endpoint checks run in TS.
- Only `ctx.hasUI` sessions post, so child sessions are muted.
- **Gap**: no other harness has in-process delivery.
- Where: `hooks/pi-aiterm-status.ts:9-99`.

**T5 Codex Stop over MCP** [transport]
- CX: `[mcp_servers.aiterm_hooks]` runs `python -I hook_client.py mcp --route /mcp` with `env_vars=["ITERM_SESSION_ID"]`.
- The Stop hook is `type="mcp_tool"`, `tool="post_codex_hook"`, with a templated `input`.
- The daemon's `/mcp` serves server `aiterm-hooks`, adds the iTerm field and re-delivers the post as `/hook/codex`.
- Why: a command hook cannot spawn once the agent deletes its cwd.
- **Gap**: CC, AG and PI have no transport that survives cwd removal. For CC see the oddities.
- Where: `d/hooks_server.py:256-285`; `d/hook_client.py:224-310`; `CodexHookConfig.swift:14-24`.

**T6 Hook server routing and trust** [transport]
- `ROUTES` is derived from `HARNESSES` plus `/mcp`. A post without `X-AiTerm-Hook: 1` gets a 404.
- The tab id rides only in the header and is moved into `_aiterm_iterm_session_id`. A body's own copy is discarded.
- The ack goes back before the post is applied.
- Where: `d/hooks_server.py:18, 180-210, 247-254`; `d/models.py:113`.

**T7 hook_client ROUTES hard-coded** [transport, **leak**]
- Lists `/hook/claude|codex|agy|pi`, `/statusline`, `/statusline/agy`, `/mcp`, `/operator`, `/operator/gate`, not derived from `HARNESSES` (the client imports nothing).
- Where: `d/hook_client.py:42-43`.

**T8 Harness probes** [transport/other]
- `_aiterm_daemon_test_id` and `_aiterm_test_id` are echoed and never delivered.
- PI sends `_aiterm_test_id` from `AITERM_INTEGRATION_TEST` and prints `AITERM_INTEGRATION_TEST_OK=<id>`.
- Where: `d/hooks_server.py:214-224`; `hooks/pi-aiterm-status.ts:24, 40-48, 89-95`.

**T9 Route-to-parser registry** [transport]
- `HOOK_PARSERS` (per harness), `STATUSLINE_PARSERS` (CC, AG) and `USAGE_PARSERS` (only `/hook/pi`, a literal).
- Where: `d/agents/__init__.py:11-26`; `d/models.py:68-101`.

### event-ingest

**T10 Claude hook parser** [event-ingest]
- See section 1.2.
- Where: `d/agents/claude.py:134-170`.

**T11 Codex hook parser** [event-ingest]
- Where: `d/agents/codex.py:36-51`.

**T12 Antigravity hook parser** [event-ingest]
- Where: `d/agents/agy.py:31-55`.

**T13 PI hook parser** [event-ingest]
- Where: `d/agents/pi.py:17-57`.

**T14 Shared CC/CX payload helpers** [event-ingest]
- `SIMPLE_EVENTS` = {`UserPromptSubmit`: working, `Stop`: done, `PermissionRequest`: needsInput}.
- `subagent_event` (needs `agent_id`), `session_start` (`source=="compact"`), `submitted_prompt` (`prompt`).
- These are harness payload names, held in the shared module.
- Where: `d/hook_events.py:12, 59-74`.

**T15 Foreign-CLI rejection** [event-ingest]
- CC: drops any post carrying camelCase `hookEventName`.
- **Gap**: no other parser checks its post's origin.
- Where: `d/agents/claude.py:135-138`.

**T16 Per-source ordering and unplaced retry** [event-ingest, neutral]
- A post's source is its tab, else its conversation.
- An unplaced post shares a paced tick. A post naming a tab still classified as a shell retries for 5 s, which exists for PI's launch `agent_start`.
- Where: `d/hook_router.py:110-163, 341-369`.

**T17 "Your prompt" attribution** [event-ingest, **leak**]
- Only `event_name == "UserPromptSubmit"` sets `your_prompt`, so CC and CX have it.
- **Gap**: AG (`PreInvocation` with `lastUserInput`) and PI (`agent_start`) never fill it.
- Where: `d/hook_router.py:294-295, 333-339`; `d/service.py:291-296`; `d/keystrokes.py:10`.

**T18 Raw-body reads in the router** [event-ingest, **leak**]
- `body.get("source") != "clear"` (CC/CX `SessionStart`), and `"context_window" in body` (CC/AG status line).
- Where: `d/hook_router.py:92, 292`.

### status-line

**T19 Claude status-line parser** [status-line]
- CC: `session_id`, `cwd`, `transcript_path`, `context_window.used_percentage`.
- Tokens are `context_window.current_usage.{input_tokens, cache_creation_input_tokens, cache_read_input_tokens}`, else `used_percentage × context_window_size`.
- Also `rate_limits` (T57) and the iTerm field.
- Where: `d/agents/claude.py:173-213`.

**T20 Antigravity status-line parser** [status-line]
- AG: `agent_state`, `tool_confirmation_pending`, `conversation_id` (falling back to `session_id`), `cwd`, `context_window.used_percentage`, `version`, `task_count` (absent means 0), `subagents[]` (`status=="running"`, label from `role`, else `name`, else "Subagent"), `quota`.
- `transcript_path` is the desktop app's path. It is mapped to the CLI's `transcript_full.jsonl`, falling back to `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl`.
- Where: `d/agents/agy.py:105-165`.

**T21 Status-line application in the router** [status-line, **leak**]
- A generic gate (usage, then metadata when any field is present), then about 60 lines of `ev.agent == "agy"` handling:
  - pre-read the transcript on a missed Stop;
  - apply identity;
  - hold context at `None` or force it to 0 until the tab is corroborated;
  - turn `tick_state` into `Evidence` and override it to needsInput while `ask_question` is open;
  - apply the status line's work counts.
- Where: `d/hook_router.py:86-103, 203-281`.

**T22 Antigravity corroboration gate** [status-line/identity, **leak** across modules]
- The tab's process counts as live only once its own `/statusline/agy` sends `agent_state`.
- Until then hooks may not bind the conversation or transcript, and these refuse: delivery `require_idle`, `close_idle`, and `window.close(requireIdle)`.
- **Gap**: no such concept for the others. CC uses its pid file, CX its thread tag.
- Where: `d/status.py:135-142, 410-448`; `d/hook_router.py:224-231`; `d/delivery.py:262-265, 329, 347, 516`; `d/service.py:92, 222`.

**T23 Claude status-line conversation pairing** [status-line/identity, **leak**]
- A status line placed by pid may name the conversation only when the tab has none. A mismatch drops its transcript.
- Where: `d/hook_router.py:233-239`.

### identity

**T24 Placement** [identity]
- CC: `placement="pid_file"`. `session_id` is looked up in the session files (T25) to get a pid, then `registry.by_job_pid`. This runs off-loop with a 1 s deadline.
- CC's hook posts do carry `X-AiTerm-iTerm-Session` (T1), but `parse_claude_hook` never reads it.
- CX, AG, PI: `placement="header"`. `$ITERM_SESSION_ID` is split on `:` to get the uuid, and the tab must already be classified as that agent.
- Fallbacks for all: a pin on (agent, session_id), then the most recent tab with the same cwd or agent cwd that runs no other conversation.
- Where: `d/resolver.py:29-96`; `d/models.py:24-27`.

**T25 Claude session file** [identity/status-evidence]
- CC: `~/.claude/sessions/<pid>.json` (root set by `workspace.snapshot.claudeConfigDirectory`).
- Fields: `pid`, `sessionId`, `cwd`, `status`, `version`, `startedAt` (ms), and mtime.
- The tick reads it by the tab's pid. Placement scans `*.json`.
- **Gap**: CX, AG and PI have no pid-keyed session file.
- Where: `d/agents/claude.py:224-318, 832-875`; `d/service.py:178-195`.

**T26 Codex thread binding** [identity]
- CX: the hook's `session_id` is the thread.
- It binds only when the post was placed by evidence. `SubagentStart/Stop` never bind. `Stop` pins it to the current pid. `SessionStart` or a new thread waits for the next snapshot to learn the pid.
- The binding persists to the iTerm user var `aiterm_codex_thread` = `{"pid", "thread"}` and is restored when the pid matches.
- **Gap**: only CX persists identity across a daemon restart this way. CC re-reads its pid file. AG and PI lose identity until their next post.
- Where: `d/agents/codex.py:646-757`; `d/models.py:124`; `d/iterm_bridge.py:31-32, 980-986`; `d/hook_router.py:377-378`; `d/service.py:387-388, 424`.

**T27 Antigravity conversation identity and post classification** [identity/subagents]
- AG: each post is `own`, `subagent` or `foreign`:
  - same conversation as the tab: own;
  - empty `lastUserInput`, or an already-counted child: subagent;
  - with the status line's conversation known, a match is own and anything else is foreign;
  - an unbound tab: own;
  - a `SessionStart` with a prompt on a quiet tab: own;
  - else foreign (a nested `agy -p` or a `run_workflow` child that inherits `ITERM_SESSION_ID`).
- `is_subagent_post` is dead in production code (used only in tests).
- Where: `d/agents/agy.py:58-102`; `d/hook_router.py:174-185`.

**T28 PI identity** [identity]
- PI: `session_id` = `ctx.sessionManager.getSessionId()`. Placed by header.
- Where: `hooks/pi-aiterm-status.ts:41-50`; `d/agents/pi.py:49-57`.

**T29 Conversation id excludes subagent events** [identity]
- `HookEvent.conversation_id` is `None` for `subagentStart` and `subagentStop`.
- Where: `d/hook_events.py:51-56`.

**T30 Pins and cwd fallback** [identity, neutral]
- Where: `d/resolver.py:38-42, 77-96`; `d/sessions.py:198-202`.

**T31 Agent cwd source** [identity]
- CC: hook `cwd` and session file `cwd`.
- CX, AG, PI: hook `cwd`.
- A status line's `cwd` is never applied (`cwd=ev.cwd if not statusline`).
- Where: `d/hook_router.py:253`; `d/agents/claude.py:864`.

**T32 CLI version** [identity/delivery]
- CC: session file `version`.
- CX: the rollout's `session_meta.payload.cli_version` when `payload.id == thread`.
- AG: the status line's `version`.
- PI: **none**, so a delivery verdict can never cover a PI tab.
- Where: `d/agents/claude.py:870`; `d/agents/codex.py:402-404, 805`; `d/agents/agy.py:161`; `d/hook_router.py:259-260`.

**T33 Transcript location** [identity]
- CC: `transcript_path` from hooks and the status line.
- AG: `transcriptPath` from hooks, or derived from the status line (T20).
- CX: the rollout, found by thread under `~/.codex/sessions/**/rollout-*-<thread>.jsonl`.
- PI: **none**.
- Where: `d/agents/claude.py:140`; `d/agents/agy.py:52, 105-121`; `d/agents/codex.py:548-590`.

### status-evidence (tick corroboration)

**T34 Claude session-file status** [status-evidence]
- CC: `busy`, `thinking` and `running` give working; `waiting` gives needsInput; `idle` and `shell` give done.
- Believed only when the file's mtime is newer than the last hook. A done ends only a turn that is under way.
- A busy file with children holds the turn at working.
- Where: `d/agents/claude.py:321-334`; `d/status.py:298-325`.

**T35 Codex title spinner** [status-evidence]
- CX: a first character of the tab's `autoName` in U+2800–U+28FF means working, and none means done, but only after a spinner has been seen (`spun`).
- This is the only resume signal after a permission answer.
- Titles are set through `user.aiterm_title` so that `autoName` is never touched.
- Where: `d/agents/codex.py:54-64`; `d/corroboration.py:66-74` (**leak**); `d/status.py:269-275`; `d/iterm_bridge.py:31, 829-843`.

**T36 Codex rollout turn boundaries** [status-evidence]
- CX: `event_msg.payload.type` `task_started` gives working, `task_complete` gives done, and `turn_aborted` clears the boundary. Each is stamped with the record's `timestamp` and believed only when newer than `max(hook_at, rollout_at)`.
- `sessionStart` sets `rollout_at` (`d/status.py:194-195`, **leak**).
- Where: `d/agents/codex.py:405-411, 618-622, 769-814`; `d/status.py:307-311, 334-335`.

**T37 Antigravity status-line evidence** [status-evidence]
- AG: T20's states. A working or done reading within 1 s of a hook is held, then applied by `settle_held_ticks`, but only after a transcript read that started after the packet arrived.
- Where: `d/status.py:277-297, 502-521`; `d/hook_router.py:262-279`.

**T38 Process start and the work boundary** [status-evidence/background-work]
- CC: the session file's `startedAt` is used once (`confirm_claude_start`). The fallback is the first snapshot or the time the daemon first saw the process.
- CX: `ps -o lstart=` (T79).
- AG, PI: none.
- Where: `d/status.py:118-120, 158-171, 366-367`; `d/service.py:360-375`; `d/agents/claude.py:868-869`.

**T39 Process replacement and agent exit** [status-evidence]
- Neutral: a new pid or a shell tab gets `reset_turn` and `agent_exited`.
- **Leak**: reclassification only to or from `claude` or `agy` on the same pid also resets the turn, and only `agy` gets `agy_process_changed`.
- Where: `d/service.py:362-375`; `d/status.py:410-417, 871-881`; `d/sessions.py:55-65`; `d/corroboration.py:70-72`.

**T40 Nested prompts** [status-evidence]
- PI: `promptStart` and `promptEnd` with a `before_prompt` and `prompts_open` counter. A change under a prompt lands in the state the prompt will restore (`_behind_input`).
- **Gap**: CC, CX and AG never emit these.
- Where: `d/status.py:83-86, 537-568`.

### stop-failure

**T41 Claude StopFailure** [stop-failure]
- CC: `error` (`rate_limit`, `billing_error`, `authentication_failed`, `unknown`…) becomes `StoppedOn(error, resets_at, at)`.
- It clears on `working`, a clean `Stop`, `sessionStart`, active evidence or agent exit.
- **Gap**: CX, AG and PI never fill `stopped_on`. AG's `Stop` has `terminationReason` (finished, cancelled, failed), which is not read (`d/agents/agy.py:28-30`).
- Where: `d/agents/claude.py:159-161`; `d/status.py:209-212, 315-316`; `d/models.py:321-334`.

**T42 Claude stopped-transcript reader** [stop-failure/usage]
- CC: scans the last 64 KiB of the parent transcript, newest record first, skipping `isSidechain`.
- `isApiErrorMessage` gives `apiErrorParams.rate_limit_info.resetsAt`. It is read within 30 s of the failure and only for `rate_limit`.
- A user or assistant record counts as progress, except: empty text, `isMeta` without `origin.kind=="auto-continuation"`, text containing `<task-notification>`, `<local-command-` or `<command-name>`, or content that is a `tool_result`.
- Where: `d/agents/claude.py:757-828, 920-950`; `d/status.py:859-869`.

**T43 Antigravity Stop termination reason** [stop-failure, gap]
- See T41.

### subagents

**T44 Claude subagent hooks** [subagents]
- CC: `agent_id` and `agent_type` label. The child transcript is `agent_transcript_path` if present, else `<session>/subagents/agent-<id>.jsonl`.
- Where: `d/agents/claude.py:32-42, 149-154`; `d/status.py:570-600`.

**T45 Claude subagent transcript tail** [subagents]
- CC: reads the last 64 KiB, also under `*/` and `*/*/` below `subagents/`.
- The child has ended when the last record is a user message starting `[Request interrupted by user`, or an attachment with `attachment.hookEvent=="SubagentStop"` that no unanswered prompt precedes (the hand-back reminder). The record's `timestamp` must be after the child's start.
- This relies on `SubagentStop` being **waited on**, so CC writes its attachment.
- **Gap**: other harnesses' children end at their own stop event.
- Where: `d/agents/claude.py:337-461, 878-883`; `d/status.py:656-661, 835-857`; `ClaudeSettings.swift:36-48`.

**T46 Claude Stop's subagent list** [subagents]
- CC: `background_tasks` entries with `type=="subagent"` and `status` ∈ {running, pending} give the running ids. An unknown type (anything outside `subagent`, `shell`, `monitor`, `MCP task`) means `None`, which proves nothing.
- Unlisted children are released.
- Where: `d/agents/claude.py:45-48, 116-131`; `d/status.py:244-248`.

**T47 Codex subagents** [subagents]
- CX: hooks carry `agent_id` and `agent_type`.
- Labels come from the rollout's `item_completed` with `item.type=="SubAgentActivity"`, `kind=="started"`, `agent_thread_id` and `agent_path`: the path's last segment, humanised.
- Where: `d/agents/codex.py:44-47, 420-428, 809`.

**T48 Antigravity subagents** [subagents]
- AG: no subagent hooks. Children are found by classifying posts (T27). A child counts from its `SessionStart` or `PreInvocation` and ends at a `Stop` with `fullyIdle: true`.
- The status line's `subagents[]` adopt children after a restart. An empty list releases children started more than 5 s ago.
- The transcript's `invoke_subagent` call (`Subagents[]`, `Prompt`, `Role`) and the GENERIC record "Created the following subagent:" with its JSON `conversationId` give each child its prompt and role.
- Where: `d/hook_router.py:298-317`; `d/agents/agy.py:124-132, 213-218, 365-370, 397-405`; `d/status.py:745-748, 810-812`.

**T49 Claude child labels from the transcript** [subagents]
- CC: an `Agent` tool_use `input.description`, paired with a `toolUseResult` that has `isAsync==true`, `status=="async_launched"` and `agentId`.
- Where: `d/agents/claude.py:564-583`; `d/status.py:644-654`.

**T50 Claude teammates** [subagents]
- CC: a `background_tasks` `type=="teammate"`.
- From the transcript:
  - `Agent` with `name`, then `toolUseResult.status=="teammate_spawned"` (`name`, `agent_id`);
  - `SendMessage` `to` with `success`;
  - `<teammate-message teammate_id="…">` carrying `{"type":"idle_notification", "timestamp"}`, or `teammate_terminated` "NAME has shut down.";
  - `TaskStop` `task_type=="in_process_teammate"`.
- **Gap**: CC only.
- Where: `d/agents/claude.py:49-51, 470-477, 621-687`; `d/models.py:236-318`.

**T51 PI subagents** [subagents, gap]
- PI: none. The extension mutes non-UI sessions, and posts from schema 7 and earlier are ignored.
- Where: `hooks/pi-aiterm-status.ts:35-37`; `docs/status-model.md:54-56`.

### background-work

**T52 Claude Stop work list** [background-work]
- CC: `background_tasks` `{type, status ∈ running|pending, id, command|description}`.
- `shell` becomes shell; `monitor` becomes monitor; `workflow`, `cloud session` and `dream` become agent; `teammate` becomes a task with `teammate=True`; anything else becomes a task.
- A monitor with no `server` whose description starts "live updates for artifact " is excluded (artifact watch).
- Where: `d/agents/claude.py:45-113`; `d/status.py:235-243`.

**T53 Claude background-shell reader** [background-work]
- CC: follows the parent transcript from `work_since`, up to 8 MiB a read.
- Records: `Bash` tool_use `command` and `description`; `toolUseResult.backgroundTaskId`; `interrupted`; `TaskStop` `task_id` with `task_type=="local_bash"`.
- `<task-notification><task-id>…<status>…`, from user text, from `attachment.type=="queued_command"` with `commandMode=="task-notification"`, or from `queue-operation` `enqueue`. Terminal statuses are completed, failed, killed and stopped.
- Where: `d/agents/claude.py:464-754, 886-917`; `d/status.py:663-679`.

**T54 Codex background terminals** [background-work]
- CX: rollout `custom_tool_call` `exec` (JS source), `function_call` `exec_command`/`write_stdin`/`wait`, their `*_output`, and `item_completed` `CommandExecution.process_id`.
- Regexes: `{"chunk_id"…"session_id": N`, "Process running with session ID N", "Script running with cell ID X", `write_stdin({session_id: N`.
- Shown only when started after the process start from `ps`. Display only.
- Where: `d/agents/codex.py:107-371, 760-766, 811`; `d/status.py:815-820`.

**T55 Antigravity background work** [background-work]
- AG: `Stop.fullyIdle`, the status line's `task_count`, and the transcript.
- Transcript records:
  - `PLANNER_RESPONSE.tool_calls[]`: `run_command` (`CommandLine`, `IsDaemon`), `schedule` (`CronExpression`/`Prompt`, `IsDaemon`), `run_workflow` (`Description`);
  - GENERIC "running as a background task with task id: X" with "Task Description: …" (prefixes `Timer:` and `Cron:`);
  - GENERIC `status=="DONE"` with `Task "X" cancelled.`;
  - `SYSTEM_MESSAGE` `[Message] sender=X content=Task id "X" finished|was cancel(l)ed`.
- A sentinel fallback task `__agy_background__` and adopted subagents `__agy_subagent__:<i>` fill gaps. A count lags up to 5 s.
- Where: `d/agents/agy.py:196-415, 425-443`; `d/status.py:17-23, 92-107, 682-813`; `d/hook_router.py:203-223, 268-286`.

**T56 Antigravity ask_question needs-input** [background-work/status-evidence]
- AG: a `PLANNER_RESPONSE` calls `ask_question` and the turn is open until a GENERIC answer (`A1:`), `CANCELED`, `USER_INPUT` or a new planner response.
- While open, a done reading becomes needsInput, because AG fires no hook and its status line says `idle`.
- **Gap**: AG only. Workers get a `PreToolUse` deny on `^ask_question$` (T89).
- Where: `d/agents/agy.py:259-261, 349-386`; `d/status.py:442-445, 803-808`; `d/hook_router.py:277-278`.

### usage

**T57 Claude rate limits** [usage]
- CC: the status line's `rate_limits.{five_hour, seven_day, spend_limit}.{used_percentage, resets_at}`.
- Where: `d/agents/claude.py:216-221`.

**T58 Codex rate limits** [usage]
- CX: the newest 3 rollouts. In each, the newest `event_msg` of type `token_count` with `payload.rate_limits.{primary, secondary}.{used_percent, window_minutes (300→5h, 10080→wk), resets_at}`, aged by the record's `timestamp`.
- Read account-wide on every tick before the iTerm check.
- **Leak**: the `"codex"` vendor literal in service.
- Where: `d/agents/codex.py:511-602, 625-643`; `d/service.py:330-334, 484-506`.

**T59 Antigravity quota** [usage]
- AG: the status line's `quota["gemini-5h" | "gemini-weekly"].{remaining_fraction, reset_time}`, with used = (1 − fraction) × 100. `3p-*` buckets are ignored.
- Where: `d/agents/agy.py:168-193`.

**T60 PI relays Codex limits** [usage]
- PI: `provider_stream_event` from `openai-codex` with `codex.rate_limits` is posted as `rate_limits`, `vendor: "codex"`. `reset_at` becomes `resets_at`, then it goes through Codex's parser.
- **Gap**: PI reports no usage of its own (`reports_usage=False`).
- Where: `hooks/pi-aiterm-status.ts:112-118`; `d/agents/pi.py:60-76`; `d/agents/__init__.py:24-26`.

**T61 Context fill and tokens** [usage/identity]
- CC: status-line percent and tokens (T19).
- CX: rollout `token_count.info.last_token_usage.total_tokens / info.model_context_window`.
- AG: status-line `context_window.used_percentage`, forced to `None` or 0 around corroboration.
- PI: the hook's `context_percent`.
- **Gap**: tokens are CC only.
- Where: `d/agents/claude.py:173-203`; `d/agents/codex.py:412-419, 806`; `d/agents/agy.py:158`; `d/agents/pi.py:55`; `d/hook_router.py:240-257`; `d/status.py:338-378`.

**T62 Usage vendors table** [usage]
- `USAGE_VENDORS` = harnesses with `reports_usage` = CC, CX, AG.
- Where: `d/models.py:32-34, 105`; `d/usage.py:20-58`.

### screen-recognition

**T63 Folder-trust dialog** [screen-recognition]
- CC: "Yes, I trust this folder" / "Do you trust the files in this folder?". Read while there is no session file and the row is idle or the dialog is showing.
- PI: "Trust project folder?" / "This allows pi to load .pi settings and resources". Read while there is no conversation.
- AG: "Do you trust the contents of this project?" / "Antigravity CLI requires permission to read, edit, and execute files here.". Read while there is no conversation.
- **Gap**: CX has no `trust_prompt`. Its "Trust this folder?" is only a `startup_prompt` that refuses delivery, so a CX trust dialog never shows needsInput.
- Where: `d/models.py:37-39, 60-66, 73, 92, 100`; `d/screens.py:193-198`; `d/agents/claude.py:871-872`; `d/agents/pi.py:79-83`; `d/agents/agy.py:418-422`; `d/corroboration.py:76-84`; `d/service.py:405-410`.

**T64 Open-prompt markers** [screen-recognition]
- CC: permission "Do you want to proceed?"; menu "Enter to select", "Esc to cancel"; startup = the trust markers; numbered menus; transcript view "Showing detailed transcript · ctrl+o to toggle".
- CX: permission "Would you like to run the following command?"; menu "Press enter to confirm or esc to cancel", "enter confirm ·", "enter select ·"; startup "Trust this folder?", "Skip until next version", "Update now".
- AG: permission "Requesting permission for:", "Run this command?"; menu "↑/↓ Navigate"; startup = the trust markers; numbered menus.
- PI: **none**, so delivery is off.
- All matches ignore whitespace. Markers above the last input arrow count only under a needs-input state.
- Where: `d/models.py:40-50, 70-100`; `d/screens.py:54-136`; `d/text.py:10-13`.

**T65 Input-box marker** [screen-recognition]
- CC `❯`, CX `›`, AG `>`, PI none.
- A numbered line counts only inside the ruled frame.
- Where: `d/models.py:55-57, 77, 88, 97`; `d/screens.py:111-148`.

**T66 Ruled input frame and ghost text** [screen-recognition]
- The frame is `─{4,}` rules above and below the arrow line. Ghost text is a faint (SGR 2) cell, or an inverse cell just before a faint one.
- `input_text` reads what is typed. It is gated on `numbered_menus`, so it applies to CC **and AG**. The docstring says "only Claude draws it".
- **Gap**: for CX and PI, `input_state` falls back to key history.
- Where: `d/screens.py:26-44, 129-167`; `d/iterm_bridge.py:999-1010`; `d/delivery.py:292-314, 460-485`.

**T67 Update offer and Esc** [screen-recognition/delivery]
- CX: `update_prompt` = ("Update now", "Skip until next version"), all of them required. `dismiss_startup` sends `ESC` only when the tab is not working.
- **Gap**: CX only.
- Where: `d/models.py:51-54, 87`; `d/screens.py:179-190`; `d/delivery.py:125-126, 581-597`.

**T68 NUL cells read as spaces** [screen-recognition]
- CC draws its dialogs with cursor moves, which come back as NUL.
- Where: `d/screens.py:47-51`; `d/iterm_bridge.py:997`.

### delivery

**T69 Paste and submit** [delivery, neutral]
- `ESC[200~` + text + `ESC[201~`, then 0.4 s, re-check, then `\r`.
- C0 controls (except tab and newline), DEL and C1 are stripped. CR and CRLF become `\n`.
- Where: `d/delivery.py:28-31, 121-135, 382-445`.

**T70 Delivery verdict per harness and version** [delivery]
- `delivery-policy.json` `{agent: {pasteSafe, submitSafe, version}}` gives `auto`, `pasteOnly` or `off`. It is valid only for the same `major.minor` as the tab's `cli_version` (T32).
- Wake lines skip the verdict but still need a readable screen.
- Where: `d/delivery.py:42-118, 487-531`; `d/service.py:271-279`.

**T71 Readable-screen gate** [delivery]
- `_screen_is_readable` needs at least one prompt marker and an `input_box`. In models, `MESSAGING_CHECKED` lists harnesses with an `input_box` and `FULL_SUPPORT` those with `support == "full"`.
- **Gap**: PI's verdict is forced to off.
- Where: `d/delivery.py:78-81, 102`; `d/models.py:105-110`.

**T72 Message-file fallback** [delivery, neutral]
- Over 2000 characters the text goes to `<worktree>/.aiterm/messages/<n>.md`, and the fixed line "Read .aiterm/messages/<n>.md and act on it." is typed.
- Where: `d/delivery.py:34-36, 138-160, 393-409`.

**T73 Wake-line grammar** [delivery/operator]
- `[AiTerm] <event> <uuid>; call run_status`. Events: `worker_ended`, `task_blocked`, `agent_choice`, `question_waiting`, `reconnected`, `signal_failed`, `settings_changed`, `session_recovered`.
- Where: `d/delivery.py:231-244`.

**T74 Keystroke model** [delivery]
- Return without a modifier submits; with Shift, Option, Control or Command it types a newline. Ctrl-C (also keypad Enter) and Ctrl-U empty the input. Esc and bare modifiers type nothing. Any other key may leave text.
- These are assumptions about every CLI's line editor, applied to all four.
- Where: `d/keystrokes.py:12-20, 43-55`; `d/iterm_bridge.py:28-30, 463-474`.

**T75 Launch command typing** [delivery, neutral]
- Optional `⌃U`, then `" " + agentCommand + "\n"`. The command itself is built by the app.
- Where: `d/windows.py:120, 145, 207-222`.

**T76 Idle-only actions** [delivery]
- `close_idle`, `deliver(require_idle)` and `window.close(requireIdle)` need: state idle or done, no `holds_turn`, no running tests, and, for AG, `agy_state_known`.
- Where: `d/delivery.py:198-201, 316-362, 515-521`; `d/service.py:204-233`.

### process-detection

**T77 Command-line classification** [process-detection]
- `basename(argv[0]).casefold()` ∈ {claude, codex, agy, pi}. CC's argv[0] can be "Claude".
- PI only: `node` or `nodejs` with `basename(argv[1]) == "pi"`. **Leak** in models.
- Where: `d/models.py:135-155`; `d/sessions.py:102`.

**T78 Agents behind a runner** [process-detection]
- `ps -xww -o pid=,ppid=,pgid=,comm=`, then a walk of the same process group for a `basename(comm).casefold()` in `AGENT_BINARIES`.
- **Gap**: there is no node→pi rule here, so PI behind a runner is never found.
- Where: `d/process_agents.py:20-73`; `d/iterm_bridge.py:1018-1039`.

**T79 Process start time** [process-detection]
- CX: `ps -o lstart= -p <pid>` with `LC_ALL=C`, cached per pid. CC uses the session file's `startedAt` instead (T38).
- Where: `d/agents/codex.py:357-370, 465-478`.

### operator-mcp

**T80 Operator MCP server** [operator-mcp]
- `/operator`: Streamable-HTTP JSON-RPC, one POST per message. Opened by `Authorization: Bearer <64-hex>` (`OperatorSessionTokens`).
- Tools come from `signal_tools.json`: `run_status`, `read_task`, `message_task`, `open_tab`, `ask_you`, `resolve_question`, `jira_search`, `resume_task`, `choose_agent`, `finish_stage`, `note`, `answer_worker`, `ask_oracle`. Each call is forwarded to the app as `operator.request`.
- How harnesses connect: **CC only**, via `--mcp-config <file> --strict-mcp-config --allowedTools mcp__aiterm__* …`, with the stdio bridge (T83) running `--route /operator --token-file`.
- **Gap**: CX, AG and PI cannot be the Operator.
- Where: `d/operator_mcp.py:24-112, 166-203`; `d/mcp.py:8-67`; `d/hooks_server.py:184-189`; `OperatorLaunch.swift:9-62`.

**T81 Operator shell gate** [operator-mcp]
- CC `PreToolUse` with matcher `Bash`, a command hook with `onFailure: "block"` and `timeout: 240`, runs `hook_client.py gate --route /operator/gate`.
- The daemon reads `tool_input.command`, `tool_input.description` and `cwd`, asks the app (`gate_command`), and answers CC's `{"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision", "permissionDecisionReason", "updatedInput"}}`.
- **Gap**: CC only.
- Where: `d/operator_mcp.py:31-33, 114-163`; `d/hook_client.py:132-136, 238-255`; `OperatorLaunch.swift:87-92`.

**T82 Operator authority files** [operator-mcp, neutral]
- `operators/operator/{token, session.json(tokenHash, id, generation), authority.lock, credentials/<id>/<gen>/}`.
- Where: `d/operator_session.py`.

**T83 stdio helper client** [operator-mcp/transport]
- `python -I hook_client.py {post|mcp|gate} --socket --route [--token-file]`. It adds `X-AiTerm-iTerm-Session` from the environment, and a bearer token only on the operator routes.
- Used by the CX Stop MCP (T5) and the CC Operator (T80, T81).
- Where: `d/hook_client.py:145-310`.

### other

**T84 Helper tabs** [other, neutral]
- `helper.openTab` and `helper.tabExists`, with the caller found by its pid ancestry. Keys use the prefixes `psg-review-` and `worker:`. No harness branch.
- Where: `d/helper_tabs.py`.

**T85 Test activity** [other, neutral]
- `/tmp/aiterm-test.lock.runs/*.json` and `.lock`, matched by `agent_cwd or cwd`. Skipped only for `agent == "shell"`.
- Where: `d/test_activity.py:66-196`.

**T86 Offload** [other, neutral]
- Daemon threads for blocking reads.
- Where: `d/offload.py`; `d/service.py:445-472`.

**T87 Tab title tag** [other]
- `user.aiterm_title`, chosen so CX's spinner in `autoName` survives (T35).
- Where: `d/iterm_bridge.py:829-843`; `d/models.py:125-126`.

**T88 HARNESSES table** [other]
- Per row: `agent`, `hook_route`, `placement`, `support` (CC, CX and AG are `full`; PI is `basic`), `reports_usage`, `statusline_route`, `trust_prompt`, `permission_prompt`, `startup_prompt`, `menu_prompt`, `numbered_menus`, `transcript_view`, `update_prompt`, `input_box`.
- Derived sets: `HARNESS_BY_AGENT`, `AGENT_BINARIES`, `USAGE_VENDORS`, `FULL_SUPPORT`, `MESSAGING_CHECKED`.
- Where: `d/models.py:17-110`.

**T89 Antigravity worker ask_question deny** [other, app-installed]
- A `PreToolUse` hook with matcher `^ask_question$` that answers `{"decision":"deny", "reason":"End your turn with a Question: paragraph."}`. Not a daemon route.
- Where: `compat/drivers/agy-worker-hooks.json`.

**T90 Payload sent but never read** [other]
- PI: `model`, `reasoning`, and the whole `model_select` event.
- CX `Stop`: `model`, `turn_id`, `stop_hook_active`, `last_assistant_message`.
- `d/models.py:11` claims model and reasoning "ride along" as metadata, but nothing parses them.
- Where: `hooks/pi-aiterm-status.ts:45-46, 119-124`; `CodexHookConfig.swift:22`.

---

## 3. Leaks: agent-specific branches outside `agents/`

| File:line | Branch |
|---|---|
| `d/status.py:17-23` | `AGY_COUNT_LAG_SECONDS`, `AGY_FALLBACK_TASK`, `AGY_STATUSLINE_SUBAGENT_PREFIX` |
| `d/status.py:29` | `EvidenceSource` literal names harnesses (`claude_file`, `codex_title`, `codex_rollout`, `agy_statusline`), and `_apply_state` branches on each (`:269-311`) |
| `d/status.py:92-107` | 11 `agy_*` fields on `Turn` |
| `d/status.py:118-120, 158-171, 360` | `_claude_observed_at`, `observe_claude_process`, `confirm_claude_start`, `s.agent != "claude"` |
| `d/status.py:135-142, 189-190, 215-243, 253, 406-500, 512-520, 619-622, 682-813, 875-877` | agy corroboration, Stop `fullyIdle`, reconciliation, status-line work, readings |
| `d/status.py:194-195` | `session.agent == "codex"`: `rollout_at` on sessionStart |
| `d/status.py:210, 223, 237, 249` | raw event names `"Stop"` and `"StopFailure"` in the engine |
| `d/status.py:815-820` | `apply_codex_terminals` |
| `d/hook_router.py:11-12, 45-51` | imports `AgyReading`, `AgyTranscripts`, `classify_agy_post`, `CodexThreads` |
| `d/hook_router.py:92` | `"context_window" in body` |
| `d/hook_router.py:174-185, 203-252, 262-286, 298-328` | `ev.agent == "agy"` (classification, transcript reads, context forcing, ask override, Stop read, subagent path) |
| `d/hook_router.py:233` | `ev.agent == "claude"` status-line pairing |
| `d/hook_router.py:292, 294` | `body.get("source") != "clear"`, `ev.event_name == "UserPromptSubmit"` |
| `d/hook_router.py:377` | `agent == "codex"`: thread bind |
| `d/corroboration.py:13, 73-74` | `session.agent == "codex"` title evidence |
| `d/delivery.py:262-265, 329, 347, 516` | `session.agent == "agy"` and `_agy_state_known` |
| `d/service.py:11-13, 52-73` | constructed per harness: `ClaudeSessionFiles`, `CodexSessionFiles`, `CodexThreads`, Claude/Codex/agy readers |
| `d/service.py:178-195` | RPC param `claudeConfigDirectory` |
| `d/service.py:222` | `session.agent == "agy"` close revalidation |
| `d/service.py:366-375` | `"claude"`/`"agy"` reclassification, `agy_process_changed`, `observe_claude_process` |
| `d/service.py:404-424` | hard-wired tick plan list: `codex.tab_threads`, `claude.session_file_plan`, `pi.trust_screens` + `agy.trust_screens`, codex rollouts, claude subagents, background and stop plans, agy background plan |
| `d/service.py:484-506` | Codex usage read with the `"codex"` vendor literal |
| `d/resolver.py:7, 18, 50-68` | `pid_file` placement implemented only by `ClaudeSessionFiles` |
| `d/models.py:60-66, 68-101` | per-harness marker constants (data, expected) |
| `d/models.py:124` | `CODEX_THREAD_TAG` |
| `d/models.py:153-154` | `node`/`nodejs` + `pi` special case |
| `d/models.py:202-334` | `BackgroundJob`, `Teammate`, `TranscriptWork`, `StoppedOn`, `teammate_fate`, `work_items`: written around Claude's teammate model |
| `d/iterm_bridge.py:31-32, 980-986` | variable `user.aiterm_codex_thread` |
| `d/hook_events.py:12, 59-74` | CC/CX event names (`SIMPLE_EVENTS`, `source=="compact"`, `agent_id`, `prompt`) in the shared module. `HookEvent` fields `fully_idle`, `user_input`, `stop_error` are single-harness |
| `d/hooks_server.py:256-285` | `/mcp` with `post_codex_hook`, re-delivered to the literal `"/hook/codex"` |
| `d/hook_client.py:42` | hard-coded harness routes |
| `hooks/hook-transport.sh:9` | hard-coded harness routes |
| `d/agents/pi.py:12, 62, 75` | PI imports `codex.parse_codex_rate_limits` and maps to vendor `"codex"`. Inside `agents/`, but a cross-harness dependency |
| `d/screens.py:129-167` | `numbered_menus` doubles as "has the CC ruled input frame" |

Neutral modules (no harness branch found): `connection.py`, `iterm_port.py`, `rpc_server.py`, `rpc_auth.py`, `rpc_params.py`,
`publisher.py`, `protocol.py`, `jsonl.py`, `text.py` (a comment only), `offload.py`, `helper_tabs.py`, `keystrokes.py`,
`test_activity.py` (only `!= "shell"`), `operator_session.py`, `windows.py` (it types the app's `agentCommand` verbatim),
`sessions.py` (comments only).

---

## 4. Gaps and oddities

1. **CX has no trust-prompt recognition.** `trust_prompt=()`, so a Codex folder-trust dialog never shows needsInput. Its words only refuse delivery (T63).
2. **CX resume after a permission answer depends on screen scraping.** There is no hook for it, so the tab-title braille spinner stands in (T35). The rollout covers a `Stop` lost inside a 2 s turn.
3. **AG has no needs-input hook.** Its status line's `tool_confirmation_pending` and a transcript scan for an unanswered `ask_question` stand in (T37, T56). For workers, the app denies `ask_question` outright (T89).
4. **AG has no subagent hooks.** Children are inferred from the `lastUserInput == ""` heuristic and conversation mismatch, plus a 5 s release timer (T27, T48). `is_subagent_post` is dead in production code.
5. **AG background work is reconstructed by regex** over undocumented transcript prose (`Task Description:`, `Timer:`/`Cron:`, `[Message] sender=`), plus sentinel fallback jobs (T55).
6. **AG `Stop.terminationReason` is ignored**, so a failed AG turn reads as a clean done (T41).
7. **PI has no screen markers, no `input_box` and no version**, so delivery is permanently off. PI is `basic`. Its trust dialog is the only screen read (T63–T71, T32).
8. **PI behind a runner is never resolved**: `process_agents` lacks the `node`→`pi` rule that `classify_agent` has (T77, T78).
9. **`your_prompt` exists only for `UserPromptSubmit`** (CC, CX). AG has `lastUserInput` but it is unused for this (T17).
10. **CC hook posts carry the tab header but are placed by pid-file scan**, which needs a Claude-only file index and a 1 s off-loop scan (T24).
11. **Stale transport claims.** `models.py:25-26, 69` and `docs/status-model.md:396-401` say CC hooks "travel over HTTP". The installed hooks are command hooks via `aiterm-hook.sh` (`ClaudeSettings.swift:44-47`, `compat/drivers/claude-settings.json`); HTTP is recognised only as a legacy form. So the "turn that removes its own checkout" argument (Codex `Stop` moved to MCP because command hooks die with a deleted cwd) may now apply to CC's `Stop` too. Unverified.
12. **Dead or unused mappings:** AG `PostInvocation` in `AGY_EVENTS` (not subscribed); PI `model_select` (posted, dropped); PI and CX model, reasoning and turn fields (T90); `StatusEngine.apply_task_count` (a compatibility wrapper).
13. **`input_text` docstring** says only Claude draws the ruled frame, but AG's `numbered_menus=True` enables it for AG too (T66).
14. **Usage cross-wiring:** PI's usage fills the **Codex** footer, through Codex's parser (T60).
15. **Raw `event_name` leaks into the engine**: `"Stop"`, `"StopFailure"`, `"UserPromptSubmit"`, `"SessionStart"`, `"SubagentStart"`/`"SubagentStop"` (CodexThreads.bind). A neutral schema needs explicit flags such as "explicit turn end", "user-submitted prompt" and "binds identity" in place of these names.
16. **Teammate and work model types in `models.py`** are Claude-shaped. AG reuses `BackgroundJob` with synthetic `task_id` sentinels.

---

## 5. Pointers outside daemon/hooks (not catalogued in depth)

- Harness launch, resume, headless and model arguments: `app/Sources/AiTermCore/Harnesses/Harness+Agents.swift` (CC `--resume`, CX resume, AG `--conversation`, PI `--session`) and `compat/launch.json`.
- Hook and status-line installers: `ClaudeSettings.swift`, `CodexHookConfig.swift`, `AgyDriver.swift`, `PiDriver` (via `Harness+Agents.swift:178`), and the original status-line paths in `AiTermPaths.swift:25`.
- Verified versions: `compat/verified.json` (CC 2.1.337, CX 0.174.0, AG 1.5.24, PI 1.8.0).
- Worker push and merge guard for CC, CX and AG (`docs/operators.md:443-449`), and `SignalWorkerIO`'s `Question:` paragraph reading: app-side.

---

## 6. How completeness was checked

1. Read in full: every file in `daemon/aitermd/agents/`, plus `models.py`, `hook_events.py`, `hook_router.py`, `hooks_server.py`, `status.py`, `corroboration.py`, `resolver.py`, `delivery.py`, `keystrokes.py`, `screens.py`, `process_agents.py`, `usage.py`, `offload.py`, `mcp.py`, `operator_mcp.py`, `operator_session.py`, `helper_tabs.py`, `test_activity.py` and `service.py`, and every file in `hooks/`.
2. Read selectively: `hook_client.py` (routes, post, main), `iterm_bridge.py` (variables, screen, title, snapshot), `sessions.py`, `windows.py` (launch), `protocol.py` and `text.py`.
3. Grepped every daemon module outside `agents/` for `"claude"|"codex"|"agy"|"pi"`, `agent ==`/`!=`, `.agent in`, `AgentKind`, `if agent`, `agy_`/`codex_`/`claude_` and the harness names in prose. Each hit is either listed in section 3 or is a comment.
4. Grepped `iterm_port`, `connection`, `rpc_*`, `publisher`, `jsonl` and `windows` and found no harness branches.
5. Cross-checked the app's installed event lists (`ClaudeSettings.events`, `CodexHookConfig.events`, `AgyHooks.events`) and the PI extension's `pi.on(...)` calls against each parser's accepted names. That is how the AG `PostInvocation` and PI `model_select` mismatches were found.
6. Cross-checked every row of the hook tables in `docs/status-model.md`, plus the `requireIdle`/`agy` notes in `docs/daemon-protocol.md`, against code. The transport claim in item 11 did not match.
7. From `docs/operators.md`, confirmed the Operator, MCP and gate are Claude-only.
8. Grepped for unread payload fields (`model`, `reasoning`, `turn_id`, `last_assistant_message`).
9. Not done: an exhaustive read of `iterm_bridge.py`'s window and look code, and of `windows.py` beyond launch and anchor (both grep-clean). No Swift beyond the installers, `OperatorLaunch` and `Harness+Agents` headers. No test files except to confirm `is_subagent_post` and `apply_task_count` are test-only.
