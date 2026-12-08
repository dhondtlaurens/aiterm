# 5. App adapter

## Goal

- Every app-side harness touchpoint goes behind `Harness`, with one adapter file per harness under
  `app/Sources/AiTermCore/Harnesses/` (`ClaudeHarness.swift`, `CodexHarness.swift`,
  `AgyHarness.swift`, `PiHarness.swift`), replacing the single `Harness+Agents.swift` table.
- All 7 agent `switch` statements outside `Harnesses/` (6 into adapters; `VendorMark.swift` kept on
  the allowlist as the one UI brand-mark switch across the `AiTermCore`/`AiTermUI` boundary) and the
  agent literals outside `Harnesses/` move into the adapters or neutral accessors.
- Usage on the wire and in the app becomes one list of vendor readings instead of a struct field per
  vendor (`usage.changed`, `usage.get`, `workspace.snapshot`, `UsageSnapshot`, `UsageCache`,
  `LiveSessions`, `SidebarModel`).
- The app reads `compat/capabilities.json` at runtime for support facts. The daemon's
  `models.HARNESSES` rows and trust-prompt constants move out of `models.py` into `agents/`,
  shrinking the daemon boundary guard's allowlist.
- A structural refactor beyond the deliberate usage wire shape: no visual change, no snapshot
  change, no workspace-format change, no copy change, and no capability gap filled. The one user-visible
  exception is a one-time `usage.json` cache reset on the first launch after upgrading from `v3.11.0`
  (old per-vendor cache fails to decode, logs once, starts empty, and rewrites in the new `readings`
  format on the next usage update).

## Approach

### Decided while grilling

- **Usage wire shape and compatibility.** `usage.changed` payload, `usage.get` result, and
  `workspace.snapshot`'s `usage` field all carry the same JSON object: a `readings` list of
  `{vendor, usage}` entries (each `usage` keeping its existing `fiveHour`, `sevenDay`, `spend`,
  `updatedAt`, and `retrievalFailure` fields), in `HARNESSES` order (`claude`, `codex`, `agy`), with
  absent vendors omitted (so a refused or empty snapshot carries an empty `readings` list).
  - Daemon and app change together in one slice (`5d`). No legacy reader for an older daemon or app:
    the app kills any incumbent helper and talks only to the helper it bundles.
  - `protocolVersion` stays `1`, matching every prior wire change in `daemon/tests/wire/PROVENANCE.md`,
    so `manifest.json` stays byte-equal and only the 4 usage-bearing wire goldens change
    (`event.usage.changed.json`, `reply.usage.get.json`, `reply.workspace.snapshot.json`,
    `reply.workspace.snapshot.refused.json`).
  - `VendorUsage.vendor` decodes as a `String` (resolved to `AgentKind(rawValue:)`) so an unknown
    vendor from a newer helper is ignored rather than failing snapshot decoding.
- **Saved workspace and usage cache.** Audited `AppState` (`Models.swift`), `TaskItem`, `Signal`,
  `SignalTask`, `OperatorSession`, `ArchivedTask`, `Project`, `TerminalItem`, and the
  `operator-signals/state.json` contract fixture: no saved workspace field carries per-vendor usage
  or per-vendor state (only generic `AgentKind` raw values). The workspace format (`3.7.0`) does not
  change and no update script is added. `usage.json` (`UsageCache`) encodes `UsageSnapshot` directly;
  by `UsageCache`'s existing contract it is a disposable cache whose unreadable prior bytes are
  logged and replaced on the next save with no migration script.
- **Runtime manifest (`compat/capabilities.json`) and daemon `HARNESSES` move.**
  - `compat/capabilities.json` is copied into `AiTerm.app/Contents/Resources/compat/capabilities.json`
    beside `verified.json` (`scripts/make-app.sh`) and checked byte-equal against the repo copy
    (`scripts/test-app-bundle.sh`, `scripts/fixtures/check-bundle-verifier.sh`, and
    `scripts/fixtures/check-build-scripts.sh`). The file's schema, capability ids, and contents stay
    untouched.
  - Runtime facts derived from the manifest:
    - `support`: `.full` iff `launch.worker`, `worker.reply`, `delivery.paste`, and `delivery.submit`
      are all supported (`!= "unsupported"`), else `.basic`;
    - `messagingChecked`: `delivery.paste` and `delivery.submit` both supported;
    - `supportsOperator`: `launch.operator` supported;
    - `supportsUsageResets`: `usage.resets` supported;
    - `supportsWorkerReply`: `worker.reply` supported;
    - `supportsErrorState`: `state.error` supported.
  - `reportsOwnUsage` (having a footer vendor row: Claude, Codex, Antigravity) stays an adapter
    property rather than reading `usage.limits`, because PI's `usage.limits` cell is `native` solely
    for relaying Codex's limits.
  - Missing or malformed manifest policy: fails closed (logs an error; every capability reads as
    unsupported, yielding `.basic` and `messagingChecked == false`) whenever the file is malformed
    or missing inside a `.app` bundle. Only in unbundled runs (`swift test` / `swift run`, where
    `Bundle.main.bundleURL.pathExtension != "app"`) does it fall back to compiled-in defaults, which
    `SupportTierTests.swift` pins equal to the repo's `compat/capabilities.json`. Loaded once into an
    immutable `Sendable` `CapabilitiesManifest.active` value (no mutable global state under Swift 6
    strict concurrency).
  - Settings › Agents keeps its exact current layout and copy (no capability cells shown).
  - `SupportTierTests.swift` stops text-scraping `daemon/aitermd/models.py` and validates against
    `compat/capabilities.json`. `daemon/tests/test_compat_manifest.py` asserts parity between the
    daemon's `HARNESSES` (`FULL_SUPPORT`, `MESSAGING_CHECKED`—derived from `input_box`—and harness
    keys) and `compat/capabilities.json`, preserving the current cross-language `input_box` ↔
    `DeliveryCheck.agents` guarantee transitively through the manifest.
  - To move the daemon's `HARNESSES` table into `agents/` without introducing a circular import on
    `agents/__init__.py` (which today eagerly imports `.agy`, `.claude`, `.codex`, and `.pi`, while
    those modules import `..usage`, `..status`, `..screens`, and `..sessions`):
    - `daemon/aitermd/agents/harnesses.py` holds `HARNESSES`, `*_TRUST_PROMPT`, `HARNESS_BY_AGENT`,
      `AGENT_BINARIES`, `USAGE_VENDORS`, `FULL_SUPPORT`, `MESSAGING_CHECKED`, and `classify_agent`,
      importing only `Harness` and `AgentKind` from `..models`;
    - eager adapter registration (`ADAPTER_TYPES`, `adapter_type`, `build_adapters`, `HOOK_PARSERS`,
      `STATUSLINE_PARSERS`, `USAGE_PARSERS`, `REPORTED_USAGE_PARSERS`, `TAB_VARIABLES`, `MCP_HOOKS`)
      moves from `daemon/aitermd/agents/__init__.py` into `daemon/aitermd/agents/registry.py`,
      leaving `agents/__init__.py` with its module docstring only (zero eager imports);
    - daemon modules that read harness metadata (`usage.py`, `screens.py`, `sessions.py`,
      `process_agents.py`, `resolver.py`, `delivery.py`, `service.py`, `tools/delivery_check.py`,
      `tools/compat_capture.py`, and `scripts/compat-check.sh:79`) import from `agents.harnesses`,
      and modules that use the adapter registries (`service.py`, `hook_router.py`,
      `hooks_server.py`, `helper_tabs.py`, `iterm_bridge.py`, `status.py`) import from
      `agents.registry`.
    - `daemon/tests/test_agent_boundary.py`'s `models.py` allowlist shrinks from 14 entries to just
      the 4 `AgentKind` literal strings.
- **Needs-input kind (left from step 4).** Stays carried on daemon events, off the wire, and out of
  sidebar rows in step 5. Any row indicator is deferred to a separate design-system proposal so step 5
  keeps all snapshots unchanged.
- **Slices by touchpoint area.** Like step 4, each slice moves one touchpoint area across all four
  harnesses at once so consumers never run old per-agent branches beside new adapter hooks, and the
  guard's allowlist shrinks with every slice.

### Defaults chosen without asking

- **No behaviour gap is closed.**
  - `SidebarModel.weeklyUsage` and `ModelChoice.weeklySwitchPair` stay Claude and Codex (via an
    adapter property `participatesInWeeklySwitch`), rather than silently adding Antigravity to
    Operator weekly-usage switching.
  - `SignalSheet`'s prompt step and `SignalTriggerStep`'s editors keep their current completion/sigil
    behaviour (routed through `AgentKind.operatorAgent`, which is `.claude`, not changing Codex's
    sigil behaviour here).
  - Dead/test-only paths (`readOnlyLaunchArguments`, `reviewClaudeDenials`, `AgentCommand.resumeWorker`)
    stay intact inside the adapters and tests.
- **User-facing strings stay byte-identical.** Where non-allowlisted Operator, QueryWriter,
  AgentsStep, and StoppedOn copy names `"Claude Code"`, `"Claude"`, or `"Claude and Codex"`, it
  interpolates `AgentKind.operatorAgent.displayName`, `AgentKind.operatorAgent.harness.shortName`,
  `AgentKind.weeklySwitchAgents.map(\.harness.shortName).joined(separator: " and ")`, and
  `agent.displayName` (defaulting to `AgentKind.errorReportingDefault`, i.e. `.claude`). Every
  rendered string stays byte-identical to today.
- **Observable order preserved.**
  - `UsageSnapshot.readings` is emitted in `HARNESSES` order (`claude`, `codex`, `agy`).
  - `WorkerGuardLaunch.launchScript` emits `AITERM_REAL_<EXEC>` lines in `AgentKind.allCases` order
    (`claude`, `codex`, `agy`, `pi`), identical to today's order.
  - `AgentIntegrations` probes status-line feeds for harnesses with `hasStatusLineFeed` (`claude`,
    `agy`) in `AgentKind.allCases` order.
  - `UsageResetsMonitor` polls harnesses whose adapter supplies a resets reader (Codex only today).
- **Test expectations stay unchanged.** One-to-one rewrites (e.g. adapting assertions from
  `snap.claude` to `snap[.claude]`, `isUncorroboratedAgy` to `isUncorroborated`,
  `claudeStatusLineInstalled` to `statusLineInstalled[.claude]`, `claudeDefault` to
  `operatorDefault`) are logged in `build/step-5/rewrites.md` and in each slice's commit message. No
  behaviour expectation changes; if one would have to, stop and report it.
- **Keep this slice file true as implementation proceeds.** Any renamed hook, adjusted order, or
  changed test-setup shape updates this file in the same slice so no plan drift reaches review.

### The app adapter (`AiTermCore/Harnesses/`)

`Harness+Agents.swift` splits into four per-harness files (`ClaudeHarness.swift`, `CodexHarness.swift`,
`AgyHarness.swift`, `PiHarness.swift`), each owning one harness's `Harness` definition and its
adapter-local helpers. Claude's `ClaudeConfig.swift`, Codex's `CodexHookConfig.swift`, and Codex's
`CodexAppServer.swift` (along with the `UsageResets.codex(rateLimitsRead:readAt:)` parser from
`UsageResets.swift`) move into `AiTermCore/Harnesses/` so every agent-specific file lives under one
directory. `HarnessConfig` wraps per-harness runtime configuration (today `claude: ClaudeConfig`) so
non-adapter plumbing (`AppPorts`, `AppController`, `AgentIntegrations`, `CreationModel`,
`SheetCoordinator`, `OperatorPorts`, `SignalWorkerIO`, `SkillCatalog`, `NativeSkills`,
`ModelCatalogue`, `HarnessService`, `TranscriptLocator`) stays neutral, and `HelperLink` and
`OperatorLaunch.prepare` take `HarnessConfig` and extract `.claude` internally so their callers
(`AppController`, `OperatorChat`) carry no `claudeConfig` label.

`Harness` gains the hooks needed to absorb every non-allowlisted switch and literal:

- **Identity & metadata:** `shortName` (`"Claude"`, `"Codex"`, `"Antigravity"`, `"PI"` — replaces
  `SidebarModel.agentName`), `usagePageURL` (replaces `UsageResetsSummary.usagePage`),
  `configDirectory` (optional closure returning the resolved config folder for display on Settings
  cards and `SkillCatalog` cache keys), `statusLineOriginalFilename` (replaces `AiTermPaths`'s
  `agent == .claude` special case).
- **Support & capability facts (from `CapabilitiesManifest`):** `support`, `messagingChecked`,
  `supportsOperator`, `supportsUsageResets`, `supportsWorkerReply`, `supportsErrorState`; plus
  adapter-owned flags `reportsOwnUsage` (Claude, Codex, Agy), `participatesInWeeklySwitch` (Claude,
  Codex), `hasStatusLineFeed` (Claude, Agy), and `isStatusLineInstalled` probe closure.
- **Neutral accessors on `AgentKind`:** `fullSupport`, `messagingChecked`, `usageVendors`,
  `weeklySwitchAgents`, `operatorAgent` (first agent with `supportsOperator`, falling back to
  `defaultAgent`), `errorReportingDefault` (first agent with `supportsErrorState`, falling back to
  `defaultAgent`), and `defaultAgent` (`allCases.first!`).
- **Launch & worker guard:** `workerArguments(model:reasoning:readOnly:publishing:)` (replaces
  `AgentCommand.workerWords`'s switch and Codex check; Claude's denial lists—which have no external
  callers or tests outside `AgentCommand.swift`—move into `ClaudeHarness.swift`);
  `workerGuardSetup(folder:scopeFile:executable:)` and `workerGuardShimArguments(folder:)` (replace
  `WorkerGuardLaunch`'s switch and literal lists).
- **Skills & transcripts:** `nativeSkills` descriptor (arguments, optional stdin payload, environment
  overrides, parser, and merge rule for Agy plugins and Pi offline RPC — replaces `NativeSkills`'s
  switch and branches); `transcriptFile(conversation:home:)` and `parseTranscriptReply(record:)`
  (replace `WorkerTranscript`'s two switches).
- **Usage resets:** `makeUsageResetsReader` factory (gated on `supportsUsageResets`; Codex returns
  `LiveCodexResetsReader`, using `Harness.codex.executable` instead of literal `"codex"`), plus
  `Harness.defaultUsageResetsReaders()` so `AppController` constructs the map neutrally without
  naming `LiveCodexResetsReader`.
- **Corroboration:** `isUncorroborated(session:)` (default false; Agy checks
  `conversationId == nil && contextPercent == nil`), exposed neutrally as
  `SessionInfo.isUncorroborated`.

### Slices

Each slice leaves the daemon and app working, `scripts/test.sh` green, and the boundary guard's
allowlist strictly smaller. Line references are against `66a97a0d`.

- **5a. Baseline, guard, adapter layout.**
  - Run `scripts/compat-check.sh --judge-only` from the repository root; save stdout and
    `build/compat-check/matrix.json` to `build/step-5/judge-before.txt` and `.json`.
  - Add `app/Tests/AiTermTests/AgentBoundaryTests.swift` (rules under Proof) with today's exact
    allowlist, and register it in `scripts/test-routes.tsv`.
  - Split `Harness+Agents.swift` into `ClaudeHarness.swift`, `CodexHarness.swift`,
    `AgyHarness.swift`, and `PiHarness.swift` (delete `Harness+Agents.swift`).
  - Move `ClaudeConfig.swift`, `Hooks/CodexHookConfig.swift`, and `Usage/CodexAppServer.swift`
    (together with `UsageResets.codex(rateLimitsRead:readAt:)` from `Usage/UsageResets.swift`) into
    `AiTermCore/Harnesses/`; replace `"/hook/codex"` (`CodexHookConfig.swift:25`) and `"codex"`
    (`CodexAppServer.swift:111`) with `Harness.codex.hookEndpoint` and `AgentKind.codex.harness.executable`.
  - Add `HarnessConfig.swift` in `AiTermCore/Harnesses/` (plumbing lands in `5g`). Shrink the
    allowlist for the moved files and `UsageResets.swift`.
- **5b. Runtime manifest & bundle.**
  - Add `AiTermCore/Harnesses/CapabilitiesManifest.swift` decoding `compat/capabilities.json`
    (`decode(_:)`, `bundled(resourceURL:bundleURL:)`, fail-closed on malformed or missing in `.app`,
    test-pinned fallback only when unbundled, exposed via immutable `Sendable` `active`).
  - Copy `compat/capabilities.json` into `Contents/Resources/compat/` in `scripts/make-app.sh`,
    update `scripts/fixtures/check-build-scripts.sh` (which stages a fake repo for `make-app.sh`),
    and verify it byte-equal in `scripts/test-app-bundle.sh` and
    `scripts/fixtures/check-bundle-verifier.sh`.
  - Wire `Harness`'s `support`, `messagingChecked`, `supportsOperator`, `supportsUsageResets`,
    `supportsWorkerReply`, and `supportsErrorState` to `CapabilitiesManifest`.
  - Rewrite `SupportTierTests.swift` to validate against `compat/capabilities.json` (plus tests for
    valid, missing-in-app, malformed, and unbundled loading) instead of text-scraping
    `daemon/aitermd/models.py`. Update `scripts/test-routes.tsv` and `scripts/test-test-select.sh`.
- **5c. Daemon `HARNESSES` move (acyclic).**
  - Create `daemon/aitermd/agents/harnesses.py` holding `HARNESSES`, `*_TRUST_PROMPT`,
    `HARNESS_BY_AGENT`, `AGENT_BINARIES`, `USAGE_VENDORS`, `FULL_SUPPORT`, `MESSAGING_CHECKED`, and
    `classify_agent` (importing only `Harness` and `AgentKind` from `..models`).
  - Move eager adapter registration (`ADAPTER_TYPES`, `adapter_type`, `build_adapters`,
    `HOOK_PARSERS`, `STATUSLINE_PARSERS`, `USAGE_PARSERS`, `REPORTED_USAGE_PARSERS`,
    `TAB_VARIABLES`, `MCP_HOOKS`) from `daemon/aitermd/agents/__init__.py` into
    `daemon/aitermd/agents/registry.py`, leaving `agents/__init__.py` docstring-only so importing
    `agents.harnesses` never triggers eager adapter imports.
  - Update daemon, tool, script (`scripts/compat-check.sh:76,79`), and test imports; of the harness
    facts, only `Harness` and `AgentKind` remain in `models.py` (alongside its non-harness domain
    models `Frame`, `RawSession`, `SessionInfo`, `Usage`, tag constants, and `support_dir`).
  - Add manifest parity assertions in `daemon/tests/test_compat_manifest.py` (daemon `HARNESSES`
    keys, `FULL_SUPPORT`, and `MESSAGING_CHECKED`—derived from `input_box`—match
    `compat/capabilities.json`) and a subprocess import-order test in `daemon/tests/test_models.py`
    proving `aitermd.usage`, `aitermd.screens`, `aitermd.status`, `aitermd.sessions`, and
    `aitermd.connection` each import cleanly as the first module in a fresh process.
  - Shrink `daemon/tests/test_agent_boundary.py`'s `models.py` allowlist from 14 entries to the 4
    `AgentKind` literal strings.
- **5d. Usage wire change & app usage.**
  - Change `daemon/aitermd/usage.py` `UsageStore.snapshot()` to return
    `{"readings": [{"vendor": v, "usage": ...}, ...]}` omitting vendors with neither a reading nor a
    retrieval failure, in `HARNESSES` order; update daemon tests (`test_usage.py`, `test_service.py`,
    `test_hook_router.py`, `test_helper_tabs.py`, etc.).
  - Re-record the wire fixtures with `AITERM_UPDATE_WIRE_FIXTURES=1` and confirm only
    `event.usage.changed.json`, `reply.usage.get.json`, `reply.workspace.snapshot.json`, and
    `reply.workspace.snapshot.refused.json` changed. Add a dated note to
    `daemon/tests/wire/PROVENANCE.md`.
  - Update `DaemonTypes.swift`: `VendorUsage` (`vendor: String`, `usage: Usage`, `var agent: AgentKind?`)
    and `UsageSnapshot` (`readings: [VendorUsage]`, subscript `snap[agent]`, helper initialisers,
    `static let empty`). Verify `WireContractTests.swift` passes without weakening field parity.
  - Update `UsageCache.swift` (loop over `readings`), `LiveSessions.swift` (loop over
    `AgentKind.usageVendors`), `SidebarModel.swift` (`usageVendorRows` taking
    `statusLineInstalled: [AgentKind: Bool]` over `AgentKind.usageVendors`; `weeklyUsage` over
    `AgentKind.weeklySwitchAgents`; `agentName` via `Harness.shortName`; `UsageResetsSummary.usagePage`
    via `Harness.usagePageURL`), `AgentChoice.swift` (`ModelChoice.weeklySwitchPair` via
    `AgentKind.weeklySwitchAgents`), `UsageResetsMonitor.swift` (generalized to
    `[AgentKind: UsageResets]` over `[AgentKind: any UsageResetsReader]`), `AppController.swift:617`
    (using `Harness.defaultUsageResetsReaders()` instead of `LiveCodexResetsReader()`), and
    `AgentIntegrations.swift` (`statusLineInstalled: [AgentKind: Bool]` via `Harness` feed probes) +
    `Views/SidebarView.swift`.
  - Rewrite the usage JSON literals in BOTH `Snapshots/Fixture.swift` (`:117-121`) and
    `Snapshots/ReadmeDesktop.swift` (`:110-114`) to the new `{"readings": [...]}` shape (rendered
    pixels unchanged), make `Fixture.usage(_:)` fail loudly instead of silently returning `.empty` on
    decode failure, and update `Snapshots/SidebarSnapshots.swift` for the `statusLineInstalled`
    dictionary signature.
  - Shrink `AgentBoundaryTests.swift` allowlist.
- **5e. Launch & worker guard.**
  - Move `AgentCommand.workerWords`'s switch, Codex flag, and Claude denial constants
    (`AgentCommand.swift:34-44, 58-67`) into `Harness.workerArguments` and `ClaudeHarness.swift`.
  - Move `WorkerGuardLaunch`'s per-agent directory/hook setup, shim options switch, and CLI list
    (`WorkerGuardLaunch.swift:53-104, 140-147`) into `Harness.workerGuardSetup` and
    `Harness.workerGuardShimArguments`; iterate `AgentKind.allCases.map(\.harness)`.
  - Shrink allowlist. Repeat judge-only check since `CompatContractTests` exercises `workerWords`.
- **5f. Skills & transcripts.**
  - Move `NativeSkills`'s switch, stdin request, and per-agent query/parse/merge (`NativeSkills.swift:22, 29, 49-60`)
    into `Harness.skillListInput` and `Harness.nativeSkills` (Agy and Pi adapters).
  - Move `WorkerTranscript`'s two switches and per-agent file/reply functions
    (`WorkerTranscript.swift:20-39, 76-108`) into `Harness.transcriptFile` and
    `Harness.parseTranscriptReply` (Claude, Codex, Agy; Pi nil).
  - Shrink allowlist. Repeat judge-only check since `CompatTranscriptTests` exercises `WorkerTranscript`.
- **5g. Config paths & `HarnessConfig` plumbing.**
  - Move `AiTermPaths.statusLineOriginalURL`'s filename special case (`AiTermPaths.swift:23, 25`)
    into `Harness.statusLineOriginalFilename`; drop `StatusLineOriginal.record`'s default `.claude`
    parameter (`StatusLineOriginal.swift:24`) and pass the driver's agent explicitly.
  - Move `SkillCatalog.swift:51`, `HarnessSettingsPane.swift:112`, and `AgentIntegrations` config
    display path onto `Harness.configDirectory` and `AgentIntegrations.configPaths: [AgentKind: String]`
    (updating `Snapshots/SettingsSnapshots.swift` for `configPaths`).
  - Plumb `HarnessConfig` through `AppPorts`, `AppController`, `AppController+Signals`,
    `AgentIntegrations`, `CreationModel`, `SheetCoordinator`, `OperatorPorts`, `SignalWorkerIO`,
    `SkillCatalog`, `NativeSkills`, `ModelCatalogue`, `HarnessService`, `HarnessDiagnostics`, and
    `TranscriptLocator`; have `HelperLink` and `OperatorLaunch.prepare` accept `HarnessConfig` and
    extract `.claude` internally so `AppController` and `OperatorChat` carry no `claudeConfig` label.
  - Shrink allowlist.
- **5h. Corroboration, Operator/default routing & copy/identifier cleanup.**
  - Move `isUncorroboratedAgy` (`DaemonTypes.swift:57`) onto `Harness.isUncorroborated` and expose
    neutral `SessionInfo.isUncorroborated`; update all 10 consumer sites (`WorkerTabs`,
    `TaskTeardown`, `SignalWorkerIO`, `ProjectSignals`, `SignalPauseSignaller`).
  - Update `StoppedOnWords.swift` (`reason(now:calendar:agent:)`, defaulting to
    `AgentKind.errorReportingDefault`, passing `agent:` from `OperatorChat` and `SignalWorkerIO`) to
    interpolate `agent.displayName` (producing the byte-identical `"Claude Code"` sentence).
  - Rename `OperatorProfileStore.claudeDefault` (and its parameter/closure in `OperatorProfileStore`,
    `OperatorSettingsModel`, `AgentIntegrations`, `OperatorPorts`) to `operatorDefault`.
  - Route Operator-agent sites (`OperatorChat`, `OperatorPorts`, `SignalReadiness`, `SignalSidebar`,
    `SidebarProjection`, `SignalRows`, `OperatorSettingsPane`, `OperatorSettingsModel`,
    `OperatorProfileStore`, `AgentIntegrations`, `QueryWriter`, `QueryWriterRunner`,
    `SignalTriggerStep`, `SignalSheet`) through `AgentKind.operatorAgent`; route default-agent sites
    (`SheetCoordinator`, `ProjectActions`, `ItemRouter`, `BackgroundCard`, `SignalSheet`) through
    `AgentKind.defaultAgent`; route `OperatorProfileStore` and `SignalOperatorController` Oracle
    defaults through `OracleSetting.standard.agent`.
  - Interpolate `AgentKind.operatorAgent.displayName` / `.harness.shortName` in the byte-identical
    Operator and QueryWriter strings (`OperatorChat.swift`, `QueryWriterRunner.swift`,
    `SignalOperatorToolHandler.swift`, `SignalReadiness.swift`, `OperatorSettingsPane.swift`,
    `SignalTriggerStep.swift`) and `AgentKind.weeklySwitchAgents` short names in
    `AgentsStep.swift:28`.
  - Fix stale doc comment in `HarnessDiagnostics.swift:26`.
  - Shrink `AgentBoundaryTests.swift` allowlist to its final 11-file set (below).
- **5i. Docs, proofs & pre-review merge.**
  - Update `docs/architecture.md`, `docs/daemon-protocol.md`, `docs/testing.md`, `daemon/README.md`,
    `scripts/README.md`, and `docs/plans/2026-12-06-harness-adapters.md`.
  - Confirm `AgentBoundaryTests` and `daemon/tests/test_agent_boundary.py` both match their stated
    final allowlists exactly.
  - Run `scripts/compat-check.sh --judge-only` from the repository root, save to
    `build/step-5/judge-after.txt` and `.json`, and diff both `(agent, capability, verdict)` and
    the printed matrix against `5a`.
  - Verify byte-equality of every non-usage wire golden, `compat/*`,
    `app/Tests/AiTermCoreTests/Operators/Fixtures`, `daemon/tests/fixtures/compat`, and all snapshot
    tests against `66a97a0d`.
  - Run `scripts/make-app.sh` and `scripts/test-app-bundle.sh build/AiTerm.app`.
  - Merge `main` into `feat/step-5` before review (lesson from step 4) and re-run proofs if anything
    moved.
  - Run `scripts/test.sh all` plain on a clean tree with the Mac unlocked and idle (so AppKit's
    `UsageResetsCardPresenterTests` holds focus) and confirm `test-history.py require-full` exits 0.

### Kept as it is

- **Wire contract outside usage:** `protocolVersion` (`1`), `manifest.json`, `claudeConfigDirectory`
  on `workspace.snapshot`, every session field (no `needs-input` kind added), and every non-usage
  event/reply/error golden stay byte-equal.
- **Capability schema and compat captures:** `compat/capabilities.json`, `compat/launch.json`,
  `compat/drivers/*`, `compat/verified.json`, and `daemon/tests/fixtures/compat/*` stay byte-equal.
- **Operator contract goldens & saved workspace:** `app/Tests/AiTermCoreTests/Operators/Fixtures/`
  and workspace format `3.7.0` stay byte-equal.
- **Visuals, copy & snapshots:** no token, layout, or displayed copy change; snapshot tests are
  never re-recorded.
- **Operator Claude-only launch:** `OperatorLaunch.swift` stays Claude-only until step 7.
- **No live compat run:** if one turns out to be needed, stop and ask first.

## Files

| File | Change |
|---|---|
| `app/Sources/AiTermCore/Harnesses/ClaudeHarness.swift`, `CodexHarness.swift`, `AgyHarness.swift`, `PiHarness.swift` | create: one adapter file per harness (replaces `Harness+Agents.swift`) |
| `app/Sources/AiTermCore/Harnesses/Harness+Agents.swift` | delete (`5a`) |
| `app/Sources/AiTermCore/Harnesses/Harness.swift` | modify: new adapter hooks, manifest-backed support facts, neutral `AgentKind` accessors |
| `app/Sources/AiTermCore/Harnesses/CapabilitiesManifest.swift` | create: runtime loader/decoder for `compat/capabilities.json` with fail-closed `.app` and test-pinned unbundled policy |
| `app/Sources/AiTermCore/Harnesses/HarnessConfig.swift` | create: neutral wrapper around per-harness configuration (`ClaudeConfig`) |
| `app/Sources/AiTermCore/Harnesses/ClaudeConfig.swift`, `CodexHookConfig.swift`, `CodexAppServer.swift` | move from `AiTermCore/`, `Hooks/`, `Usage/` into `Harnesses/`; absorb `UsageResets.codex(rateLimitsRead:readAt:)`; use `Harness.codex.*` |
| `app/Sources/AiTermCore/Harnesses/HarnessDiagnostics.swift`, `HarnessService.swift`, `ModelCatalogue.swift` | modify: take `HarnessConfig`; fix stale doc comment |
| `app/Sources/AiTermCore/Daemon/DaemonTypes.swift`, `Usage/UsageCache.swift`, `Usage/UsageResets.swift`, `Sidebar/SidebarModel.swift`, `Sidebar/StoppedOnWords.swift`, `Operators/Signals/AgentChoice.swift` | modify: list-based `UsageSnapshot`/`VendorUsage`, neutral `UsageResets` (Codex parser moved), neutral `SessionInfo.isUncorroborated`, harness-driven usage rows, `shortName`, `usagePageURL`, `weeklySwitchAgents`, `StoppedOn.reason` agent display name |
| `app/Sources/AiTermCore/Agents/AgentCommand.swift`, `Operators/WorkerGuard/WorkerGuardLaunch.swift` | modify: delegate `workerWords` (denial constants moved to `ClaudeHarness.swift`) and worker-guard setup/shims to `Harness` |
| `app/Sources/AiTermCore/Prompt/NativeSkills.swift`, `Prompt/SkillCatalog.swift`, `AiTermPaths.swift`, `Hooks/StatusLineOriginal.swift` | modify: delegate native skills, config directory, and status-line original filename to `Harness` + `HarnessConfig` |
| `app/Sources/AiTermCore/Operators/OperatorProfileStore.swift`, `Operators/Signals/OperatorLaunch.swift`, `Operators/Signals/Queries/QueryWriter.swift`, `Operators/WorkerTabs.swift` | modify: rename `claudeDefault` → `operatorDefault`, neutral `operatorAgent`, `OracleSetting.standard.agent`, `SessionInfo.isUncorroborated`; `OperatorLaunch.prepare` takes `HarnessConfig` |
| `app/Sources/AiTerm/LiveSessions.swift`, `UsageResetsMonitor.swift`, `AgentIntegrations.swift`, `HelperLink.swift`, `Views/HarnessSettingsPane.swift`, `Views/SidebarView.swift`, `Views/UsageResetsCard.swift` | modify: list-based usage, multi-vendor resets monitor, dictionary `statusLineInstalled` & `configPaths`, optional `usagePage` handling, `HelperLink` accepts `HarnessConfig` |
| `app/Sources/AiTerm/Operators/WorkerTranscript.swift` | modify: delegate file location & reply parsing to `Harness` |
| `app/Sources/AiTerm/AppPorts.swift`, `AppController.swift`, `AppController+Signals.swift`, `CreationModel.swift`, `SheetCoordinator.swift`, `ProjectActions.swift`, `SidebarProjection.swift`, `SignalSidebar.swift`, `TaskTeardown.swift` | modify: `HarnessConfig`, `Harness.defaultUsageResetsReaders()`, `SessionInfo.isUncorroborated`, `operatorAgent`, `defaultAgent` |
| `app/Sources/AiTerm/Operators/*` (incl. `OperatorChat.swift`, `OperatorPorts.swift`, `OperatorSettingsModel.swift`, `QueryWriterRunner.swift`, `SignalOperatorController.swift`, `SignalOperatorToolHandler.swift`, `SignalReadiness.swift`, `SignalWorkerIO.swift`, `ProjectSignals.swift`, `SignalPauseSignaller.swift`, `ItemRouter.swift`) | modify: `SessionInfo.isUncorroborated`, `operatorAgent`, `defaultAgent`, `operatorDefault`, `OracleSetting.standard.agent`, `HarnessConfig`, byte-identical interpolated copy |
| `app/Sources/AiTerm/Views/Operators/*` (incl. `AgentsStep.swift`, `SignalRows.swift`, `SignalSheet.swift`, `SignalTriggerStep.swift`), `Views/OperatorSettingsPane.swift`, `Views/BackgroundCard.swift` | modify: `operatorAgent`, `defaultAgent`, `weeklySwitchAgents`, byte-identical interpolated copy |
| `app/Sources/AiTerm/Snapshots/Fixture.swift`, `Snapshots/ReadmeDesktop.swift`, `Snapshots/SidebarSnapshots.swift`, `Snapshots/SettingsSnapshots.swift` | modify: rewrite usage JSON literals to `{"readings": [...]}` (fail-loudly in `Fixture.usage`), update `statusLineInstalled` & `configPaths` signatures; rendered pixels unchanged |
| `daemon/aitermd/agents/harnesses.py` | create: `HARNESSES`, `*_TRUST_PROMPT`, derived sets, `classify_agent` (moved from `models.py`; imports only `Harness`, `AgentKind`) |
| `daemon/aitermd/agents/registry.py` | create: eager adapter registration (`ADAPTER_TYPES`, `build_adapters`, route/parser tables, moved from `agents/__init__.py`) |
| `daemon/aitermd/agents/__init__.py` | modify: docstring only (no eager imports, breaking the import cycle) |
| `daemon/aitermd/models.py`, `usage.py`, `agents/*.py`, `delivery.py`, `resolver.py`, `screens.py`, `service.py`, `sessions.py`, `process_agents.py`, `hook_router.py`, `hooks_server.py`, `helper_tabs.py`, `iterm_bridge.py`, `status.py`, `daemon/tools/delivery_check.py`, `daemon/tools/compat_capture.py`, `scripts/compat-check.sh` | modify: import harness table from `agents.harnesses` and registries from `agents.registry`; emit list-based `UsageStore.snapshot()` |
| `daemon/tests/wire/event.usage.changed.json`, `reply.usage.get.json`, `reply.workspace.snapshot.json`, `reply.workspace.snapshot.refused.json`, `PROVENANCE.md` | modify: deliberate usage wire re-recording + provenance note |
| `app/Tests/AiTermTests/AgentBoundaryTests.swift` | create: Swift boundary guard with exact shrink-as-you-go allowlist |
| `app/Tests/AiTermCoreTests/SupportTierTests.swift`, `daemon/tests/test_compat_manifest.py`, `daemon/tests/test_agent_boundary.py`, `daemon/tests/test_models.py` | modify: manifest-backed support-tier tests, daemon-vs-manifest parity, import-order test, shrunk daemon allowlist |
| other `app/Tests/**/*.swift`, `daemon/tests/*.py` | modify: one-to-one updates for list-based `UsageSnapshot`, `HarnessConfig`, `isUncorroborated`, `statusLineInstalled`, `configPaths`, `operatorDefault`, `agents.harnesses`/`agents.registry` imports (no behaviour expectation changed; logged in `build/step-5/rewrites.md`) |
| `scripts/make-app.sh`, `scripts/test-app-bundle.sh`, `scripts/fixtures/check-bundle-verifier.sh`, `scripts/fixtures/check-build-scripts.sh` | modify: bundle, stage, and verify `compat/capabilities.json` |
| `scripts/test-routes.tsv`, `scripts/test-test-select.sh` | modify: route `compat/capabilities.json` to `SupportTierTests`, drop `models.py` → `SupportTierTests`, account for `AgentBoundaryTests` |
| `docs/architecture.md`, `docs/daemon-protocol.md`, `docs/testing.md`, `daemon/README.md`, `scripts/README.md`, `docs/plans/2026-12-06-harness-adapters.md` | modify: document app adapters, runtime manifest, bundled `capabilities.json`, list-based usage wire, app boundary guard, and link this slice |

## Proof

- **Snapshots.** Zero snapshot image or snapshot-expectation changes (never re-recorded). Both
  `Fixture.swift` and `ReadmeDesktop.swift` decode their rewritten usage JSON cleanly (no silent
  `.empty` fallback).
- **Wire & contract goldens.**
  - Only `daemon/tests/wire/event.usage.changed.json`, `reply.usage.get.json`,
    `reply.workspace.snapshot.json`, `reply.workspace.snapshot.refused.json`, and `PROVENANCE.md`
    change under `daemon/tests/wire/`, with a provenance note and commit note. Every other file in
    `daemon/tests/wire/` (including `manifest.json`) stays byte-equal against `66a97a0d`.
  - `git diff --exit-code 66a97a0d -- compat/ daemon/tests/fixtures/compat/ app/Tests/AiTermCoreTests/Operators/Fixtures/`
    is empty.
- **Judge-only matrix.**
  - Run `scripts/compat-check.sh --judge-only` from the repository root before `5a`
    (`build/step-5/judge-before.{txt,json}`), after `5e` and `5f`, and at `5i`
    (`build/step-5/judge-after.{txt,json}`).
  - Diff `(agent, capability, verdict)` from both `matrix.json` files with `jq` and diff the printed
    matrices (allowing only a timestamp line if present): both diffs empty.
- **App boundary guard (`app/Tests/AiTermTests/AgentBoundaryTests.swift`).**
  - Scans every `.swift` file under `app/Sources/AiTermCore/` and `app/Sources/AiTerm/` outside
    `AiTermCore/Harnesses/` and `AiTerm/Snapshots/` (skipping `//` and `/* */` comments, and ignoring
    arithmetic `.pi` / `Double.pi` / `CGFloat.pi`).
  - Flags:
    - agent enum literals (`.claude`, `.codex`, `.agy`, `.pi`);
    - `switch` statements whose cases name an agent literal (enum or string);
    - string literals containing an agent word (`claude`, `codex`, `agy`, `antigravity`, `pi`,
      case-folded word boundary);
    - identifiers containing an agent word as a camelCase or `_` segment.
  - Exact `{file: {token: count}}` allowlist failing on any new token, higher count, or stale entry
    higher than observed. Includes self-tests proving each category catches real violations and
    ignores comments and `2 * .pi`.
  - **Final allowlist (11 files, 8 architectural reasons — verified against a full source scan of `66a97a0d`):**
    1. `AiTermCore/Models.swift` — `AgentKind` and `SessionAgent` enum case declarations.
    2. `AiTermCore/Updates/Scripts/Update2_0_0.swift` — frozen historical workspace migration
       (`"claude"`, `"codex"`, `"pi"`).
    3. `AiTermCore/Operators/OperatorProfile.swift` — product default Oracle (`OracleSetting.standard`
       uses `.codex`).
    4. `AiTermCore/Operators/Signals/OperatorLaunch.swift` — Claude-only Operator launch (MCP, gate,
       folder trust, shell denials; stays until step 7).
    5. `AiTermCore/LoginShellLocator.swift` — `CLAUDE_CONFIG_DIR` env probe and
       `claudeConfigDirectory` field.
    6. `AiTermCore/Daemon/DaemonTypes.swift`, `AiTermCore/Daemon/DaemonClient.swift`,
       `AiTerm/DaemonConnection.swift`, `AiTerm/HelperLink.swift` — `claudeConfigDirectory` wire
       parameter, echo, and refusal text (non-usage wire field unchanged).
    7. `AiTerm/Views/VendorMark.swift` — the one UI brand-mark switch (and `LogoFit.pi`/`agy`)
       joining `SessionAgent` to `AiTermUI.Palette`/`Icon` (`AiTermCore` and `AiTermUI` do not
       import each other).
    8. `AiTerm/HarnessSettingsModel.swift` — `#Preview` fixture data.
- **Daemon boundary guard (`daemon/tests/test_agent_boundary.py`).**
  - Stays green; its `models.py` allowlist shrinks from 14 entries to only the 4 `AgentKind`
    literal strings (`'str:agy': 1`, `'str:claude': 1`, `'str:codex': 1`, `'str:pi': 1`), alongside
    the unchanged `hook_client.py` and `operator_mcp.py` entries.
- **Import-order & bundle & gate.**
  - Fresh-process import tests (`daemon/tests/test_models.py`) prove `aitermd.usage`,
    `aitermd.screens`, `aitermd.status`, `aitermd.sessions`, and `aitermd.connection` each import
    cleanly as the first module without circular imports.
  - `scripts/test.sh` green from the repository root after every slice.
  - `scripts/make-app.sh && scripts/test-app-bundle.sh build/AiTerm.app` green (verifies bundled
    `compat/capabilities.json` byte-equal).
  - Before merging: merge `main` into `feat/step-5`, run `scripts/test.sh all` plain on a clean tree
    with the Mac unlocked and idle, and confirm `test-history.py require-full` exits 0.
- **No live compat run.** Ask first if one is ever needed.
- **Maintainer's dev-build check (optional, after `5i`, run by the maintainer only):**
  - Launch the dev build (`scripts/run-dev.sh`).
  - Verify the footer shows Claude, Codex, and Antigravity usage rows (and Codex resets badge/card if
    applicable) both live and after a restart (`usage.json` rewrites in the new format on the next
    usage update; the first launch after upgrading resets the cache once cleanly).
  - Open Settings › Agents: confirm all four cards, verified lines, Claude's Configuration path, and
    Messaging chips look identical to before.
  - Open a New Task sheet: confirm models, reasoning, and skill autocomplete work for each installed
    agent, and check `aitermd.log` has no unexpected errors.

## To-dos

- [x] 5a. Save judge-only "before"; add `AgentBoundaryTests.swift` with today's allowlist +
      `test-routes.tsv`; split `Harness+Agents.swift` into per-harness files; move `ClaudeConfig`,
      `CodexHookConfig`, `CodexAppServer`, and `UsageResets.codex` into `Harnesses/`; add
      `HarnessConfig`.
- [x] 5b. Add `CapabilitiesManifest`, bundle & verify `compat/capabilities.json`, wire `Harness`
      support facts, rewrite `SupportTierTests` + `test-routes.tsv` + `test-test-select.sh`.
- [x] 5c. Move daemon `HARNESSES` into `agents/harnesses.py` and eager registration into
      `agents/registry.py` (`agents/__init__.py` docstring-only); add manifest parity & import-order
      tests; shrink daemon guard allowlist (`models.py`: 14 → 4).
- [x] 5d. Switch usage wire (`usage.changed`, `usage.get`, `workspace.snapshot`) to
      `{"readings": [{"vendor", "usage"}]}`, re-record the 4 usage goldens + `PROVENANCE.md`, update
      `UsageSnapshot`, `UsageCache`, `LiveSessions`, `SidebarModel`, `AgentChoice`,
      `UsageResetsMonitor`, `AppController`, `AgentIntegrations`, `Fixture.swift`,
      `ReadmeDesktop.swift`, and `SidebarSnapshots.swift`.
- [x] 5e. Move `AgentCommand.workerWords` (and denial constants) and `WorkerGuardLaunch` per-agent
      setup/shims onto `Harness`; shrink allowlist; repeat judge-only check.
- [x] 5f. Move `NativeSkills` and `WorkerTranscript` switches/parsers onto `Harness`; shrink
      allowlist; repeat judge-only check.
- [x] 5g. Move `statusLineOriginalFilename` and config-dir checks onto `Harness`; plumb
      `HarnessConfig` (including `HelperLink` and `OperatorLaunch.prepare` accepting it); shrink
      allowlist.
- [x] 5h. Replace `SessionInfo.isUncorroboratedAgy` with `SessionInfo.isUncorroborated`; update
      `StoppedOnWords`, rename `claudeDefault` → `operatorDefault`, route Operator/default/Oracle
      sites and byte-identical copy neutrally; fix stale comment; shrink allowlist to final 11 files.
- [x] 5i. Update docs; verify final allowlists, judge-only diff, non-usage golden & snapshot
      byte-equality, and app bundle; merge `main`; pass `scripts/test.sh all` / `require-full`.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
