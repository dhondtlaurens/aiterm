# AiTerm Swift ↔ harness touchpoint catalog

Scope: `app/Sources/**` only (the daemon's own touchpoints, such as status reading, rollout parsing and delivery typing, are out of scope and are noted only where the app consumes them).
Paths are relative to `app/Sources/`. `H+A` = `AiTermCore/Harnesses/Harness+Agents.swift`. "—" = the harness lacks the touchpoint (a gap). Lines are as of commit 74d09971.

Harness keys: **Claude** = Claude Code `claude`; **Codex** = `codex`; **Agy** = Antigravity `agy`; **Pi** = `pi`.

## 1. Catalog

### launch

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| L1 | CLI executable name (PATH lookup via login shell) | `claude` | `codex` | `agy` | `pi` | H+A:35,77,124,173; LoginShellLocator.swift:40; AgentAvailability.swift:16; AgentVersions.swift:33; HarnessService.swift:72 |
| L2 | Interactive launch args (task/review tab) | `--model M [--effort E]` | `--dangerously-bypass-approvals-and-sandbox -m M [-c model_reasoning_effort=E]` | `--dangerously-skip-permissions --model <M-E>` | `--model M [--thinking E]` | H+A:42-45,86-91,134-137,180-183; Harness.swift:66-68; AgentCommand.swift:22-27 |
| L3 | Prompt placement | bare positional | bare positional | `-i <prompt>` (else lands unsent in input) | bare positional | H+A:41,85,133,179; Harness.swift:35-37; AgentCommand.swift:96 |
| L4 | Long / control-char prompt read from file (assumes CLI takes prompt as one argv word; 1000-byte MAX_CANON limit) | `"$(command cat .aiterm/<file>)"` | same | same, after `-i` | same | AgentCommand.swift:8,92-121 |
| L5 | Model-id shell quoting (zsh glob in `claude-fable-5-1[1m]`, `=` first char) | needed (`[1m]` ids) | generic | generic | `provider/model` ids | AgentCommand.swift:12-18 |
| L6 | Read-only review-tab launch args | — (nil; relies on `reviewClaudeDenials`) | `--sandbox read-only --ask-for-approval never -m …` | `--dangerously-skip-permissions --settings {"permissions":{"deny":["write_file(*)","command(git commit)",… checkout/switch/reset/rebase/merge/stash/add]}}` | — (nil) | H+A:18-21,46,92-94,139-142,184; Harness.swift:42-43,70-73; AgentCommand.swift:64. **Never reached: no caller passes `readOnly: true`** |
| L7 | New Review launch = ordinary launch (same flags as New Task) | L2 | L2 | L2 | L2 | Tasks/TaskWorkflow.swift:102-108 |
| L8 | Operator worker launch words (`workerWords`) | L2 + `--disallowedTools <workerClaudeDenials \| publishingClaudeDenials> [+reviewClaudeDenials] --permission-mode auto` (multi-value flag never last) | L2 (or L6 if readOnly) + `-c tools.experimental_request_user_input.enabled=false` | L2 (or L6) | not a worker (basic tier) | AgentCommand.swift:29-68; `workerCommand` always passes `publishing: true` (WorkerGuardLaunch.swift:19-25) |

### resume

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| R1 | Resume args | `--resume <id>` | `resume <id>` (subcommand; options after id) | `--conversation <id>` | `--session <id\|file>` | H+A:60,104,158,193; Harness.swift:49-51,83-87; AgentCommand.swift:26,73-86 |
| R2 | Resume re-appends launch args (model/effort **and** bypass flags) only when the conversation's agent is the task's agent; a hand-started other agent resumes on CLI defaults (no `--dangerously-*`) | `claude --resume id --model M --effort E` | `codex resume id --dangerously-bypass… -m M -c …` | `agy --conversation id --dangerously-skip-permissions --model M-E` | `pi --session id --model M --thinking E` | Daemon/AppState+Conversations.swift:38-48; Harness.swift:85-87 |
| R3 | Conversation id source & validity: daemon `SessionInfo.conversationId` (from each agent's hooks), must be non-empty and not start with `-` | session_id | session_id / thread | conversation id | session id | Models.swift:164; Daemon/AppState+Conversations.swift:15-34; Daemon/DaemonTypes.swift:24 |
| R4 | Resume with a prompt (reopen task with prompt): resume args + launch args + promptFlag + prompt | ✓ | ✓ | ✓ (`-i`) | ✓ | AiTerm/TaskLauncher.swift:333-334; Tasks/TaskWorkflow.swift:112-118 |
| R5 | Operator worker resume under guard (worker words, not blanket bypass) | ✓ | ✓ | ✓ | n/a | AiTerm/TaskLauncher.swift:569-582; AiTerm/Operators/SignalWorkerIO.swift:322-331; AgentCommand.swift:70-77 (`resumeWorker` has test-only callers) |
| R6 | Operator resume | `--resume id … --system-prompt-snapshot off` | — | — | — | Operators/Signals/OperatorLaunch.swift:50-58 |

### headless

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| H1 | Read-only headless args | `-p P --permission-mode dontAsk --tools Read,Grep,Glob --allowedTools Read Grep Glob --disallowedTools Bash Edit Write NotebookEdit WebFetch WebSearch --output-format json --strict-mcp-config --settings {"disableAllHooks":true,"sandbox":{"enabled":true,"allowUnsandboxedCommands":false,"network":{"allowedDomains":[]}}} --setting-sources user [--add-dir …] [--model M --effort E]` | `exec --sandbox read-only --skip-git-repo-check --json -C <folder> -o <answerFile> --ignore-user-config --disable hooks [-m M -c model_reasoning_effort=E] P` | `-p P --output-format json --settings {"trustedWorkspaces":[folder,…],"permissions":{"deny":["command(*)","write_file(*)","mcp(*)","url(*)","unsandboxed(*)"]}} [--add-dir …] [--model M-E]` | `-p --no-session --no-extensions --no-mcp --no-skills --no-prompt-templates --no-approve --offline --tools read,grep,find,ls [--model M --thinking E] -- P` | H+A:3-28,47-54,95-98,143-150,185-190; Harness.swift:44-46,75-81 |
| H2 | Headless answer parsing | stdout JSON `.result` | answer file `-o` (≤1 MB, `RegularFile.read`) | stdout JSON `{status: nil\|"SUCCESS", response}` | raw stdout | H+A:55-59,99-103,151-157,191-192; Operators/OracleLaunch.swift:102-106 |
| H3 | Extra readable folders | `--add-dir` | — (ignored; `-C folder` only) | `--add-dir` + `trustedWorkspaces` | — (no sandbox; reads any path) | H+A:52,95,146-148,185 |
| H4 | Headless effort sanitising | — | — | — | reasoning dropped unless in fallback list | H+A:186 |
| H5 | Headless process env: strip `ITERM_SESSION_ID`, `TERM_SESSION_ID`, `ITERM_PROFILE` (a hook would report the tab); CLI bin on PATH | all | all | all | all | Process/AgentProcess.swift:19-26; AiTerm/Operators/HeadlessRun.swift:33-43 |
| H6 | Oracle (any agent per `OracleSetting.agent`) | ✓ | ✓ (default: `gpt-6-astra` medium) | ✓ | ✓ | Operators/OracleLaunch.swift:96-106; AiTerm/Operators/OracleRunner.swift:20-33; Operators/OperatorProfile.swift:15 |
| H7 | Query writer (headless, hard-coded Claude) | ✓ (`answerFile` unused) | — | — | — | Operators/Signals/Queries/QueryWriter.swift:118-125; AiTerm/Operators/QueryWriterRunner.swift:65-68 |

### models

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| M1 | Listing kind | files | files | launch | launch | H+A:61,105,159-160,194-195; Harness.swift:138-172 |
| M2 | Catalogue source & format | newest `<cfg>/cache/model-catalog/*-cc.json` by mtime: `catalog.config.models[]{id,name,description,thinking{type:"effort"\|"none",effort_options[{id,badge.message:"Default"\|"Recommended"}]}}`; + `<cfg>/settings.json` `availableModels[]`; + `.claude.json` `additionalModelOptionsCache[{value,label,description}]` (`[1m]` variants inherit base efforts) | `~/.codex/models_cache.json` `models[]{slug,display_name,description,visibility!="hide",supported_reasoning_levels[{effort}],default_reasoning_level}` | `agy models` (15 s), stdout TSV `id<TAB>Label (Effort)`; rows folded into model+efforts; stderr last line on failure; "Fetching…" on stderr | `pi --offline --list-models`, env `PI_OFFLINE=1` (5 s); header `provider model context max-out thinking images`; `No models available…` = empty; id `provider/model` | Harnesses/ModelFiles.swift:12-130; Harnesses/AgyModelCatalog.swift:17-82; Harnesses/PiModelCatalog.swift:35-77 |
| M3 | Fallback when list empty | aliases `opus sonnet fable haiku` | `gpt-5.6` | none (message) | none (message) | ModelFiles.swift:8,22-24,119 |
| M4 | Cache-invalidation sources (stamped) | `<cfg>/cache/model-catalog` dir + each `*-cc.json` + `settings.json` + `.claude.json` | `~/.codex/models_cache.json` | `.gemini/antigravity-cli/settings.json`, `.gemini/google_accounts.json`, `.gemini/settings.json` + CLI path + symlink target | `.pi/agent`, `auth.json`, `models.json`, `settings.json` + CLI path + target | ModelFiles.swift:55-61,128-130; AgyModelCatalog.swift:63-66; PiModelCatalog.swift:60-63; Harness.swift:154-160; Harnesses/ModelCatalogue.swift:55-77 |
| M5 | No-models explanation text | "No models are available." | same | "…Run agy to sign in." | "…Run /login in PI." | H+A:38,80,129,176; used AiTerm/Views/HarnessSettingsPane.swift:146, Views/Steps/AgentStep.swift:51, Views/OperatorSettingsPane.swift:74,133, Operators/SignalContext.swift:20 |
| M6 | Legacy saved model id with effort suffix mapped to model+effort | — | — | `gemini-4-neon-high` → `gemini-4-neon`@high (generic code, agy-motivated) | — | Agents/ModelSettings.swift:59-67 |
| M7 | Operator default model fallback | `opus` / `high` | — | — | — | Operators/OperatorProfileStore.swift:34-45 |

### efforts

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| E1 | Fallback efforts / default | `low medium high` / `high` | `minimal low medium high xhigh` / `medium` | `[]` / `""` | `off minimal low medium high xhigh max` / `medium` | H+A:37,79,128,175; Harness.swift:89-99 |
| E2 | Effort flag spelling | `--effort E` | `-c model_reasoning_effort=E` | suffix on model id `M-E` (`AgyModelCatalog.cliModel`) | `--thinking E` | H+A:44,90,137,182; AgyModelCatalog.swift:53-57 |
| E3 | Per-model effort source | catalogue `effort_options`; `thinking.type=="none"` ⇒ `[]` (no flag); default badge else `high` else first | `supported_reasoning_levels`, `default_reasoning_level` | label `(Level)` ∈ `minimal low medium high xhigh max`; default `medium` else first | `thinking` column yes ⇒ fallback list | ModelFiles.swift:63-85,106-116; AgyModelCatalog.swift:15,43-51; PiModelCatalog.swift:49-55 |

### skills

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| S1 | Skill/command roots (first name wins) | `<cfg>/skills` (hide `user-invocable: false`), `<cfg>/commands`, `<cfg>/plugins`; project `.claude/skills`, `.claude/commands` | `~/.codex/skills` (incl. `.system`), `~/.agents/skills`, `~/.codex/prompts` (ns `prompts`), `~/.codex/plugins`; project `.agents/skills` | `~/.gemini/config/skills`; project `.agents/skills` | `~/.pi/agent/skills` (ns `skill`), `~/.agents/skills`, `~/.pi/agent/prompts`; project `.pi/skills`, `.agents/skills`, `.pi/prompts` | H+A:62-73,106-120,161-169,196-208; Prompt/SkillCatalog.swift:76-91 |
| S2 | Skill sigil in prompt (commands always `/`) | `/name` | `$name` (`/prompts:<name>` for prompts) | `/name` | `/skill:name` | H+A:39,83,130,177; Prompt/SkillCatalog.swift:328-336; AiTerm/Views/PromptEditor.swift:195 |
| S3 | Native skill listing subprocess | — | — | `agy plugin list --json` env `HOME`, 5 s → `[{name,enabled,path,skills[]}]`, enabled only; description from `<path>/skills/<leaf>/SKILL.md` | `pi --offline --mode rpc --no-session --no-extensions --no-mcp`, stdin `{"type":"get_commands","id":"aiterm-skills"}`, env `HOME`,`PI_OFFLINE=1`, cwd project → reply `type:"response",command:"get_commands",data.commands[] source=="skill", name "skill:*", sourceInfo.scope user\|project` | H+A:130,177; Prompt/NativeSkills.swift:16-89 |
| S4 | Plugin tree walk `plugins/{cache,synced}/<mkt>/<plugin>/<ver>` (newest numeric version), skills+commands namespaced by plugin | ✓ (enablement not checked) | ✓ (enablement not checked) | via S3 (enablement checked) | — | Prompt/SkillCatalog.swift:99-140 |
| S5 | SKILL.md frontmatter (`description`, `user-invocable`); skip hidden dirs except `.system`; `.trash` skipped | ✓ | ✓ (`.system`) | ✓ | ✓ | Prompt/SkillCatalog.swift:141-160,200-210,237-285 |
| S6 | Skill cache key includes Claude config dir | ✓ | — | — | — | Prompt/SkillCatalog.swift:51 |
| S7 | Signal prompt completions list all full-support agents' skills, but the editors are fixed to `agent: .claude`, so a picked skill is always written `/name` | ✓ | wrong sigil (`/` not `$`) | ✓ | n/a | AiTerm/Operators/OperatorSkills.swift:4-17; AiTerm/Views/Operators/SignalSheet.swift:69; SignalTriggerStep.swift:72,88,100 |

### driver-install

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| D1 | Config file(s) written | `<CLAUDE_CONFIG_DIR\|~/.claude>/settings.json` | `~/.codex/config.toml` | `~/.gemini/config/hooks.json` + `~/.gemini/antigravity-cli/settings.json` | `~/.pi/agent/extensions/aiterm-status.ts` | ClaudeDriver.swift:12; CodexDriver.swift:6-11; AgyDriver.swift:14,60,129-130; PiDriver.swift:6,20 |
| D2 | Hook events registered | `SessionStart UserPromptSubmit SubagentStart SubagentStop Stop StopFailure Notification PermissionRequest` | `SessionStart UserPromptSubmit SubagentStart SubagentStop Stop PermissionRequest` | `SessionStart PreInvocation Stop` (never `PreToolUse`: `{}` would deny) | extension (events inside bundled TS) | ClaudeSettings.swift:9-10; Hooks/CodexHookConfig.swift:8; AgyDriver.swift:7-17 |
| D3 | Hook entry shape | `{matcher:"", hooks:[{type:"command", command:'<aiterm-hook.sh>' '<sock>' '/hook/claude' '2', timeout:3, async:true, _aiterm:true}]}`; `SubagentStop` waited-on: `… >/dev/null 2>&1; printf '{}'` | marker block `# >>> aiterm hooks >>>`…`<<<`; `[mcp_servers.aiterm_hooks] command=<python> args=[-I script mcp --socket … --route /mcp] env_vars=["ITERM_SESSION_ID"] enabled=true required=false enabled_tools=["post_codex_hook"]`; `[[hooks.E]] matcher="" [[hooks.E.hooks]] type="command" command=… timeout=5 async=true`; `Stop` is `type="mcp_tool" server="aiterm_hooks" tool="post_codex_hook" input={session_id="${session_id}",cwd,hook_event_name,model,turn_id,stop_hook_active,last_assistant_message}` | named hook `aiterm`: `{E:[{type:"command", command:"<post> … '1' >/dev/null 2>&1; printf '{}'", timeout:5}]}` | bundled source with `__AITERM_HOOK_SOCKET__` replaced by JSON-encoded socket path; first line `// AiTerm PI extension schema: 8` | ClaudeSettings.swift:37-53,107-160; Hooks/CodexHookConfig.swift:9-29,99-135; AgyDriver.swift:19-27,46-50; PiDriver.swift:6-18,52-65 |
| D4 | Ownership recognition / legacy forms | `_aiterm` marker, or old `http` hook with `X-AiTerm-Hook: 1` and `http://127.0.0.1:…/hook/claude`, or `curl … -H 'X-AiTerm-Hook: 1'`, or `aiterm-hook.sh' … '/hook/claude'`; drops events no longer managed (`PostModelSwitch`) | marker comments / `mcp_servers.aiterm_hooks` table; refuses `hooks.Stop = […]`, `[hooks.Stop]`, inline/dotted forms | whole `aiterm` key | schema marker; other-endpoint regex ⇒ outdated | ClaudeSettings.swift:14-35,73-104,130-140; CodexHookConfig.swift:37-79; AgyDriver.swift:41-44; PiDriver.swift:22-50 |
| D5 | Status-line shim install | `statusLine {type:"command", command:<bundle>/hooks/claude-statusline-shim.sh, padding:0}`; user's original → `AiTerm/statusline-original.cmd` | — (usage from rollout via daemon) | `statusLine {type:"command", command:<agy-statusline-shim.sh>}`, `enabled` removed, `stack_with_default:true` if none; original → `statusline-original-agy.cmd` | — (extension posts) | ClaudeSettings.swift:142-158; ClaudeDriver.swift:43-57; AgyDriver.swift:53-121,184-185; Hooks/StatusLineOriginal.swift:24-37; AiTermPaths.swift:20-26 |
| D6 | Bundled resource | `.script("claude-statusline-shim.sh")` | none | `.script("agy-statusline-shim.sh")` | `.source("pi-aiterm-status.ts")` | H+A:40,84,131,178; Harness.swift:195-211; Harnesses/HarnessDiagnostics.swift:143-183 |
| D7 | Daemon hook route | `/hook/claude` | `/hook/codex` (also hard-coded in CodexHookConfig) + `/mcp` | `/hook/agy` (1 s timeout) | `/hook/pi` | H+A:39,83,130,177; CodexHookConfig.swift:16,25; AgyDriver.swift:131 |
| D8 | User-file safety: follow symlinks, refuse dangling, one-time `.aiterm-backup`, keep permissions (agy writes 0600) | ✓ | ✓ | ✓ | ✓ (no backup; foreign file refused) | Harnesses/UserConfigFile.swift:22-124 |
| D9 | Upgrade notice: outdated/invalidOwned drivers among installed agents | ✓ | ✓ | ✓ | ✓ | HarnessDiagnostics.swift:160-167; AiTerm/AgentIntegrations.swift:172-194 |
| D10 | Require Python hook client runtime | ✓ | ✓ | ✓ | — (socket only) | ClaudeDriver.swift:33; CodexDriver.swift:24; AgyDriver.swift:169 |

### driver-probe

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| P1 | Driver probe | Stop entry's command → `installedCommand`; every event exactly one owned entry with `matcher:""` + runnable shim | `merge(text)==text` with runtime parsed back from `[mcp_servers.aiterm_hooks]` | `aiterm` entry == expected (suffix stripped) + status line runs shim + runtime usable | marker/schema/content | ClaudeDriver.swift:14-30; ClaudeSettings.swift:197-219; CodexDriver.swift:13-21; AgyDriver.swift:133-166; PiDriver.swift:33-41 |
| P2 | CLI presence probe (login shell `whence`, executable bit) | ✓ | ✓ | ✓ | ✓ | HarnessService.swift:70-78; LoginShellLocator.swift:40-90 |
| P3 | Footer usage-feed health (status line still runs shim) | ✓ | — | ✓ | — | ClaudeSettings.swift:166-185; AgyDriver.swift:87-93; AiTerm/AgentIntegrations.swift:144-170; Sidebar/SidebarModel.swift:643 |

### driver-test

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| T1 | Test via hook client post (`{_aiterm_daemon_test_id}` then `{_aiterm_test_id}` to route, `[socket, route, "2"]`, 3 s) | ✓ | ✓ | ✓ | — | HarnessTestClient.swift:11-52,88-101; ClaudeDriver.swift:60; CodexDriver.swift:34; AgyDriver.swift:196 |
| T2 | Test by launching CLI with extension | — | — | — | `pi --offline --mode rpc --no-session --no-extensions --extension <path>`, env `PI_OFFLINE=1 AITERM_INTEGRATION_TEST=<id>`, 5 s; stderr line `AITERM_INTEGRATION_TEST_OK=<id>` | HarnessTestClient.swift:54-86; PiDriver.swift:67-69 |

### usage

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| U1 | Account usage feed (from daemon snapshot, per-vendor struct fields) | `usage.claude` (status-line shim) | `usage.codex` (rollout, daemon) | `usage.agy` (status-line `quota`) | — | Daemon/DaemonTypes.swift:182-185; AiTerm/LiveSessions.swift:77-95; Sidebar/SidebarModel.swift:634-649 |
| U2 | Usage-limit resets | — (not read) | `codex app-server` stdin JSON-RPC: `initialize{clientInfo{name:"aiterm",version:"1"}}`, `initialized`, `account/rateLimits/read` → `result.rateLimitResetCredits`; 10 s, SIGTERM→SIGKILL; every 15 min | — | — | Usage/CodexAppServer.swift:7-122; Usage/UsageResets.swift:48-70; AiTerm/UsageResetsMonitor.swift:13-18 |
| U3 | Vendor usage page URL | `https://claude.ai/settings/usage` | `https://chatgpt.com/settings/usage` | falls to chatgpt URL | falls to chatgpt URL | Sidebar/SidebarModel.swift:304-308 |
| U4 | Weekly usage for Operator (switch pair, Oracle agent-choice data) | ✓ | ✓ | — (has a weekly feed but omitted) | — | Sidebar/SidebarModel.swift:689-695; Operators/Signals/AgentChoice.swift:148-168 |
| U5 | Context fill / tokens (daemon `contextPercent`, `contextTokens`) | ✓ | ✓ | ✓ | ✓ | Daemon/DaemonTypes.swift:18-20; Operators/Signals/OperatorSession.swift:180-185 (Operator restarts ≥150k tokens) |
| U6 | Operator chat usage row hard-coded Claude | ✓ | — | — | — | AiTerm/SidebarProjection.swift:443-445 |
| U7 | Short vendor caption | "Claude" | "Codex" | "Antigravity" | "PI" | Sidebar/SidebarModel.swift:766-774 |

### transcript-read

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| X1 | Transcript location by conversation id | `<cfg>/projects/*/<id>.jsonl` | walk `~/.codex/sessions/**/rollout-*-<id>.jsonl` | `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl` | — | AiTerm/Operators/WorkerTranscript.swift:6-40,111-138 |
| X2 | Last reply record (tail 512 KB, newest first) | `type:"assistant"`, `message.content[type:"text"].text` | `type:"event_msg"` + `payload.type:"agent_message"` → `payload.message`; or `type:"response_item"` + `payload{type:"message",role:"assistant",content[type:"output_text"].text}` | `type:"PLANNER_RESPONSE"`, `source:"MODEL"`, `content` | — | WorkerTranscript.swift:42-108 |
| X3 | Uncorroborated-Agy heuristic: an `agy` tab with no `conversationId` and no `contextPercent` counts as still working / not yet readable | — | — | ✓ | — | Daemon/DaemonTypes.swift:55-57; consumers Operators/WorkerTabs.swift:42; AiTerm/TaskTeardown.swift:691; Operators/SignalWorkerIO.swift:67,86,145,161; Operators/ProjectSignals.swift:586,714; Operators/SignalPauseSignaller.swift:25,46 |

### worker-guard

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| G1 | PATH shim for the agent CLI itself (`bin/<tool>` → `exec "$AITERM_REAL_X" <opts> "$@"`) | `--plugin-dir <workers/…/claude-guard>` | `-c allow_login_shell=false` (exec_command login shell resets PATH) | `--add-dir <workers/…/agy-policy>` | no options | Operators/WorkerGuard/WorkerGuardLaunch.swift:81-104 |
| G2 | Tool-level shell hook | Claude plugin: `.claude-plugin/plugin.json {"name":"aiterm-worker-guard"}` + `hooks/hooks.json {hooks:{PreToolUse:[{matcher:"Bash", hooks:[{type:"command", command:"<exe> --worker-guard hook <scope.json>", timeout:30}]}]}}` | — (git/gh/glab PATH shims only) | — (git/gh/glab PATH shims only; commands inherit PATH) | — | WorkerGuardLaunch.swift:53-75 |
| G3 | Hook decision output schema | `{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"allow"\|"deny", permissionDecisionReason}}` | n/a | n/a | n/a | Operators/WorkerGuard/WorkerGuardCLI.swift:76-83 |
| G4 | Real-binary resolution & env | `AITERM_REAL_CLAUDE=$(which claude)` | `AITERM_REAL_CODEX` | `AITERM_REAL_AGY` | `AITERM_REAL_PI` | WorkerGuardLaunch.swift:135-169; AiTerm/Operators/WorkerGuardEntry.swift:15 |
| G5 | Wrapper script per agent `workers/<task>/<slot>/launch-<agent>.sh` (`/bin/sh` + `core.hooksPath` via `GIT_CONFIG_*`) | ✓ | ✓ | ✓ | ✓ | WorkerGuardLaunch.swift:27-38,135-169 |

### operator

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| O1 | Operator chat launch (Claude only) | `claude --model M [--effort E] [--resume id --system-prompt-snapshot off] --append-system-prompt-file brief.md --tools Read,Grep,Glob,Bash --settings <gate.json> --disallowedTools <shellDenials> --mcp-config <mcp.json> --allowedTools mcp__aiterm__* Bash Read Grep Glob --strict-mcp-config "$(command cat first-message.md)"`; >1000 bytes ⇒ `eval "$(command cat launch.sh)"` | — | — | — | Operators/Signals/OperatorLaunch.swift:45-72,192-205,343-398 |
| O2 | Operator gate settings file | `{idleCompaction:false, env:{BASH_MAX_OUTPUT_LENGTH:"16000"}, hooks:{PreToolUse:[{matcher:"Bash", hooks:[{type:"command", command:"<python> … gate … \|\| exit 1", timeout:240, onFailure:"block"}]}]}}` | — | — | — | OperatorLaunch.swift:85-96 |
| O3 | Operator MCP config | `{mcpServers:{aiterm:{type:"stdio", command:<python>, args:[-I script mcp --socket … --route /operator --token-file …]}}}` | — | — | — | OperatorLaunch.swift:74-83 |
| O4 | Folder trust write into Claude global state | `.claude.json` (`$CLAUDE_CONFIG_DIR/.claude.json` when set) `projects[<realpath>].hasTrustDialogAccepted=true`, under Claude's `<file>.lock` mkdir lock, backup, 0600 atomic | — | — | — | OperatorLaunch.swift:139-190 |
| O5 | Claude permission-rule syntax for denials (`Bash(git push:*)`, `Bash(git -C * …:*)`, `AskUserQuestion`, `Edit/Write/NotebookEdit`) | worker, publishing, review and Operator shell denials | — | agy uses its own `command(git …)`/`write_file(*)` rules (L6, H1) | — | AgentCommand.swift:32-44; OperatorLaunch.swift:29-43 |
| O6 | Question-tool suppression for workers | `--disallowedTools AskUserQuestion` | `-c tools.experimental_request_user_input.enabled=false` (Codex ≥0.171) | `.agents/hooks.json` named `aiterm-worker` PreToolUse `matcher:"^ask_question$"` → `{"decision":"deny","reason":"End your turn with a Question: paragraph."}` via `--add-dir` | — | AgentCommand.swift:34,39,65-66; WorkerGuardLaunch.swift:76-80 |
| O7 | Worker reply convention: end turn with a `Question:` paragraph, read from transcript | ✓ | ✓ | ✓ | n/a | AiTerm/Operators/WorkerPrompt.swift:11-12; Operators/WorkerTurn.swift:14; AiTerm/Operators/SignalWorkerIO.swift:56,74 |
| O8 | Operator worker set = full support tier | ✓ | ✓ | ✓ | — (basic) | H+A:35,77,124,173; Harness.swift:116-122; AgentCommand.swift:30; AiTerm/Operators/OperatorSkills.swift:6 |
| O9 | Messaging gate before typing into a worker: daemon `delivery.policy` verdict `auto` and same major.minor as installed `--version` | ✓ | ✓ | ✓ | — | AiTerm/Operators/SignalWorkerIO.swift:333-341; Daemon/DaemonClient.swift:592-596; Agents/DeliveryCheck.swift:92-124 |
| O10 | Operator requires Claude installed / finds its window by `agent == .claude` | ✓ | — | — | — | AiTerm/Operators/SignalReadiness.swift:23; OperatorChat.swift:42,56,71,130,196,215; AiTerm/SignalSidebar.swift:100 |
| O11 | Oracle default and auto-enable | — | default Oracle `codex gpt-6-astra medium`; Oracle on iff Codex installed | — | — | Operators/OperatorProfile.swift:15; Operators/OperatorProfileStore.swift:17-21; AiTerm/Operators/SignalOperatorController.swift:70 |
| O12 | Operator context renewal threshold (daemon contextTokens) | 150 000 | — | — | — | Operators/Signals/OperatorSession.swift:180-185 |
| O13 | Operator Claude-only settings UI (model fields, prompt editors) | ✓ | — | — | — | AiTerm/Operators/OperatorSettingsModel.swift:119,197-198; AiTerm/Views/OperatorSettingsPane.swift:31,100 |

### installer

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| I1 | Vendor installer run via `/bin/zsh -lic "set -o pipefail; <cmd>"`, env `CODEX_NON_INTERACTIVE=1`, 600 s, then forget located paths | `curl -fsSL https://claude.ai/install.sh \| bash` | `curl -fsSL https://chatgpt.com/codex/install.sh \| sh` | `curl -fsSL https://antigravity.google/cli/install.sh \| bash` | `curl -fsSL https://pi.dev/install.sh \| sh` (may need Node) | H+A:36,78,125,174; Harnesses/CLIInstaller.swift:24-57; HarnessService.swift:133-140; AiTerm/Views/HarnessSettingsPane.swift:139 |

### version

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| V1 | Installed version: login shell `<path> --version 2>/dev/null \| head -n 1`, first `\d+\.\d+\.\d+` | `2.1.301 (Claude Code)` | `codex-cli 0.160.0` | ✓ | ✓ | Agents/AgentVersions.swift:31-59 |
| V2 | Compat-verified line (`Resources/compat/verified.json` `{agent:{verified:"M.m"}}`) | ✓ | ✓ | ✓ | ✓ | Harnesses/CompatVerified.swift; AiTerm/Views/HarnessSettingsPane.swift:108-111 |
| V3 | Delivery check file & Run check (`delivery-policy.json` keyed by raw value; `pasteSafe`,`submitSafe`; `python -m tools.delivery_check --agents <agent> --write [--skip-iterm]`) | ✓ | ✓ | ✓ | — (`messagingChecked:false`) | Agents/DeliveryCheck.swift:1-158; AiTermPaths.swift:14-18; AiTerm/MessagingChecks.swift |
| V4 | Operator min version | ≥ 2.1.295 (user-decision gate / `onFailure:block`) | — | — | — | OperatorLaunch.swift:21-25; AiTerm/Operators/OperatorChat.swift:100-116; AiTerm/Operators/OperatorPorts.swift:55-56 |
| V5 | Support tier / messaging flag | full / true | full / true | full / true | basic / false | H+A:35,77,124,173; Harness.swift:102-122 |

### other

| ID | Touchpoint | Claude | Codex | Agy | Pi | Refs |
|---|---|---|---|---|---|---|
| N1 | Config-dir env var | `CLAUDE_CONFIG_DIR` read from login shell; moves `settings.json`, `.claude.json`, skills, projects, model cache; echoed to daemon snapshot `claudeConfigDirectory`; shown on card | (`CODEX_HOME` only mentioned in a comment; never read) | — | — | ClaudeConfig.swift; LoginShellLocator.swift:49-57; Daemon/DaemonClient.swift:514-525; AiTerm/Views/HarnessSettingsPane.swift:112 |
| N2 | Child env for node-run CLIs: CLI's bin + symlink-target bin + login PATH first | ✓ | ✓ | ✓ | ✓ (`#!/usr/bin/env node`) | ProcessRunner.swift:60-74; Harnesses/HarnessProcess.swift:45-54 |
| N3 | SessionAgent ↔ AgentKind raw values from daemon (`claude codex agy pi`, unknown → `shell`) | ✓ | ✓ | ✓ | ✓ | Models.swift:12-41 |
| N4 | Display names | "Claude Code" | "Codex" | "Antigravity" | "PI" | H+A:35,77,124,173 |
| N5 | Brand mark (switch over SessionAgent) | Claude logo | OpenAI logo | Antigravity icon | π badge | AiTerm/Views/VendorMark.swift:12-29 |
| N6 | Default agent when none remembered / unnamed | `.claude` | — | — | — | AiTerm/SheetCoordinator.swift:241; AiTerm/ProjectActions.swift:164; AiTerm/Operators/ItemRouter.swift:242,260,281; AiTerm/Views/BackgroundCard.swift:83 |
| N7 | Workspace update script hard-codes agent raw values | `claude` | `codex` | — | `pi` | Updates/Scripts/Update2_0_0.swift:46,65 |
| N8 | Status-line original file naming special-case | `statusline-original.cmd` | n/a | `statusline-original-agy.cmd` | n/a | AiTermPaths.swift:20-26 |

## 2. AgentKind switches / hard-coded agent checks outside `Harness+Agents.swift`

### 2a. `switch` statements (7, plus the sanctioned dispatcher)

| # | Where | Switches on | What it decides |
|---|---|---|---|
| — | Harnesses/Harness.swift:124-131 | AgentKind | the table dispatcher (intended); plus `self == .claude` at :133 for `ClaudeConfig` |
| 1 | Agents/AgentCommand.swift:58-67 | AgentKind (`.claude` / default) + `agent == .codex` | worker denials, `--permission-mode auto`, Codex `request_user_input` off |
| 2 | Prompt/NativeSkills.swift:49-60 | AgentKind (`.agy`, `.pi`, default) | native skill merging; also `agent == .pi` stdin :22, `.agy` :29, `.pi` :55 |
| 3 | AiTerm/Operators/WorkerTranscript.swift:20-39 | AgentKind | transcript path |
| 4 | AiTerm/Operators/WorkerTranscript.swift:77-82 | AgentKind | reply record parser |
| 5 | Sidebar/SidebarModel.swift:768-773 | AgentKind | short caption names |
| 6 | AiTerm/Views/VendorMark.swift:12-29 | SessionAgent | brand logos |
| 7 | Operators/WorkerGuard/WorkerGuardLaunch.swift:97-102 | CLI name String (+ literal lists :81, :93, :140-147) | per-CLI shim options |

### 2b. Hard-coded agent comparisons / literals (≈74 sites in ≈37 files, Snapshots/ fixtures excluded)

| Group | Sites |
|---|---|
| Claude-config special cases | Harness.swift:133; SkillCatalog.swift:51; AiTermPaths.swift:23,25; StatusLineOriginal.swift:24; HarnessSettingsPane.swift:112 |
| Operator is Claude | OperatorLaunch.swift:52; QueryWriter.swift:120,125; QueryWriterRunner.swift:68 (text); OperatorChat.swift:42,56,71,102,130,196,215; OperatorPorts.swift:55,56; SignalReadiness.swift:23; SignalSidebar.swift:100; SidebarProjection.swift:445; OperatorProfileStore.swift:39; OperatorSettingsModel.swift:119,197,198; OperatorSettingsPane.swift:31,100; AgentIntegrations.swift:48 |
| Oracle defaults Codex | OperatorProfile.swift:15; OperatorProfileStore.swift:20; SignalOperatorController.swift:70 |
| Prompt editors fixed to Claude | SignalSheet.swift:69; SignalTriggerStep.swift:72,88,100; SignalRows.swift:22 (avatar) |
| Usage per vendor | DaemonTypes.swift:182-185 (struct fields); LiveSessions.swift:91-93; SidebarModel.swift:307,643,644,692; AgentChoice.swift:150; UsageResetsMonitor.swift:18; CodexAppServer.swift:111 (`"codex"` literal, not `Harness.codex.executable`); AgentIntegrations.swift:102-104,217 (Claude/Agy shims) |
| Agy status heuristic | DaemonTypes.swift:57 and 10 consumer sites (see X3) |
| Hook route literal | CodexHookConfig.swift:25 (`"/hook/codex"` instead of `Harness.codex.hookEndpoint`) |
| Codex in worker words | AgentCommand.swift:66 |
| Default agent `.claude` | SheetCoordinator.swift:241; ProjectActions.swift:164; ItemRouter.swift:242,260,281; BackgroundCard.swift:83 |
| Agy legacy ids (implicit) | ModelSettings.swift:59-67 |
| Migration | Update2_0_0.swift:46,65 |
| Preview fixture (not a leak) | AiTerm/HarnessSettingsModel.swift:217-222 |

Inside `Harnesses/` but outside the table (acceptable driver-local): AgyDriver.swift:185 (`agent: .agy`); ModelListError `.agy/.pi` in AgyModelCatalog/PiModelCatalog; HarnessTestClient.testPi (Pi-only test path, uses `Harness.pi.*`); ModelFiles/PiModelCatalog reading `Harness.claude/codex/pi.fallbackEfforts`.

## 3. Gaps and oddities

1. **Pi** lacks: transcript (X1/X2 → nil), usage feed, resets, read-only tab, headless sandbox (tool allow-list only), worker role, worker-guard shim options, delivery check, question-tool suppression, and the HTTP driver test (has its own T2).
2. **Codex** lacks: a status-line feed (usage comes from the rollout via the daemon; no feed-health check, P3), headless `--add-dir` equivalent (readable folders ignored, H3), native skill listing, tool-level worker-guard hook (PATH shims + `allow_login_shell=false` only), plugin enablement check (S4).
3. **Claude** lacks: read-only review-tab args (nil; review denials exist but are unreachable), reset reading (deliberate), native skill listing / plugin enablement (`enabledPlugins` not read; cache dirs walked).
4. **Agy**: efforts are not a flag but a model-id suffix and its fallback efforts are empty; weekly usage is fed to the footer but omitted from `weeklyUsage` / `weeklySwitchPair` (U4); usage-page URL would fall to chatgpt.com (U3; unreachable today because only Codex has resets); its "uncorroborated" heuristic leaks into 10 call sites (X3).
5. **Dead or test-only paths:** `readOnly: true` is never passed in `app/Sources`, so `Harness.readOnlyLaunchArguments` (Codex/Agy), `readOnlyLaunchWords` and `reviewClaudeDenials` never run in the app; `WorkerGuardLaunch.workerCommand` always passes `publishing: true`, so `workerClaudeDenials` runs only via `AgentCommand.resumeWorker`, whose callers are tests only.
6. **Wrong skill sigil in signal prompts (S7):** the editors are fixed to `.claude`, so a Codex-only skill is written `/name` where Codex runs `$name`.
7. **Not present in Swift:** `FixerLaunch`, `ChallengeLaunch` and `OperatorCommand` have no definition or reference in `app/Sources` (grep returned nothing). Oracle and query-writer are the only headless launches.
8. **Resume drops bypass flags** for a conversation whose agent differs from the task's (R2): such a Codex/Agy tab resumes without `--dangerously-*`.
9. Stale doc comment: HarnessDiagnostics.swift:26 says Messaging is added to "Claude Code's and Codex's cards", but Agy is also `messagingChecked`.
10. `CODEX_HOME` is named in a comment (H+A:9) but no Swift code resolves it: every Codex path is `~/.codex/...` (CodexDriver, ModelFiles, WorkerTranscript, skill roots). By contrast Claude honours `CLAUDE_CONFIG_DIR` everywhere.
11. Agy and Pi config paths (`~/.gemini/...`, `~/.pi/agent/...`) are hard-coded with no override env.

## 4. Docs cross-check (named touchpoints confirmed against code)

- docs/configuration.md:25-56. The support tiers (V5), Codex/Agy bypass flags (L2), `agy models` (M2), PI `/login` (M5), the Agy `aiterm` hook and status line (D1–D5) and the Agy Oracle denials (H1) all match the code.
- docs/architecture.md:156. The Claude ≥2.1.295 `onFailure: "block"` matches O2/V4. Lines 176-182 (Harness table, Operator trust write) match O4. Line 253 (Claude usage via statusLine shim) matches D5/U1. Line 256 (Codex resets via `app-server`, app-side, 15 min, 2 h keep) matches U2. Line 265 (skills: Agy plugin list, Pi offline RPC) matches S3. Line 274 (driver paths) matches D1.
- docs/architecture.md:249-264 (status dot, Codex rollout usage, context fill, conversation ids, StopFailure) are daemon-side. The app only consumes the results (U1, U5, R3).
- docs/status-model.md is daemon/status semantics. No additional app-side harness touchpoint was found there beyond X3 (Agy uncorroborated) and R3.

## 5. How completeness was checked

- Read every file in `AiTermCore/Harnesses/` in full, plus AgentCommand, AgentVersions, AgentAvailability, DeliveryCheck, ModelSettings, ClaudeConfig, AiTermPaths, StatusLineOriginal, CodexHookConfig, HookEndpoint (grep), NativeSkills, SkillCatalog (relevant ranges), OracleLaunch, OperatorLaunch, WorkerGuardLaunch, WorkerGuardCLI (hook output), WorkerTranscript, CodexAppServer, AgentIntegrations, and relevant ranges of TaskWorkflow, TaskLauncher, SignalWorkerIO, SidebarModel, LiveSessions, UsageResetsMonitor, QueryWriter, HeadlessRun, OracleRunner, OperatorProfile(Store), AgentChoice, ProcessRunner, AgentProcess and LoginShellLocator.
- Greps over `app/Sources` (Swift files):
  - `case \.(claude|codex|agy|pi)\b|[!=]= \.(claude|codex|agy|pi)\b|\.(claude|codex|agy|pi)\s*[:,\)]|\[\.(claude|codex|agy|pi)` returned 162 hits, each triaged; Snapshots/ were treated as fixtures.
  - `switch (self|agent|vendor|kind|harness|.*\.agent)\b`: every hit was opened to check whether it switches on an agent.
  - `Harness\.(claude|codex|agy|pi)` outside `Harnesses/`: no hits.
  - `harness\.(support|messagingChecked|displayName|executable|installCommand|noModelsExplanation|skillSigil|promptFlag|hookEndpoint)` and `isUncorroboratedAgy`: consumers.
  - `readOnlyHeadless|headlessAnswer|HeadlessInvocation|OracleLaunch\.(invocation|critique)`: headless callers.
  - `AgentCommand\.(build|resume|resumeWorker|invocation|workerWords)|isResumable|WorkerGuardLaunch\.`: launch and resume call sites. `readOnly` was used to confirm dead paths.
  - `jsonl|transcript|rollout|\.claude\b|\.codex|\.gemini|\.pi/|antigravity-cli|models_cache|claude\.json`: file touchpoints.
  - `"(claude|codex|agy|pi)"|claude-|codex-|agy-|pi-aiterm`: literals.
  - Env vars: `CLAUDE_|CODEX_|PI_|GEMINI|ANTIGRAVITY|AGY_|ITERM|AITERM|PATH|HOME`.
  - `FixerLaunch|ChallengeLaunch|OperatorCommand` (none); `enabledPlugins|installed_plugins|marketplace`; `supportsUserDecisionGate|operatorVersion`; `/hook/|statusline/`.
  - In the docs: `harness|claude|codex|antigravity|agy|pi|transcript|statusline` over configuration.md and architecture.md, and `Swift|the app` over status-model.md.
- Not exhaustively read: the large view files and the Snapshots/ fixtures. These were covered only by the greps above, so a harness fact expressed without any of the grepped tokens could be missed there.
