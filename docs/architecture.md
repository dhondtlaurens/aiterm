# Architecture

AiTerm is a native macOS sidebar over real iTerm2. The Swift app owns the workspace and user intent;
the Python daemon owns iTerm2 access and agent telemetry. The Unix socket joins them. iTerm2 owns the
terminal windows and running agents, which keep running when AiTerm quits.

## Package boundaries

| Target | Responsibility |
| --- | --- |
| `AiTermCore` | Domain values, pure decisions, Git/HTTP/process/persistence adapters. No UI dependency. |
| `AiTermUI` | Palette, metrics, appearance-aware surfaces and reusable controls. No Core or app imports. |
| `AiTerm` | Main-actor runtime owners, view models, AppKit integration and SwiftUI compositions. |
| `aitermd` | asyncio composition of iTerm2, session registry, hooks, delivery, RPC and Operator MCP. |

Use concrete owners for stable behavior and protocols for real I/O seams. A new feature should use an
existing operation before adding a parallel service. Blocking work never runs on the cooperative
executor; putting it in an actor would still block that executor. Work that ends within a deadline
(git, a file read, a process with a timeout) runs through `BackgroundWork`, on the shared pool or on
a repository's lane. Jobs that block for seconds run on a `SerialThread`; one such call runs on
`ThreadWork`. `FolderCheck` asks whether a folder exists on a thread of its own. `AgentProcess`
separately owns long-running cancellable process groups.

Commit ids, remote URLs, real paths and file stamps each have one Core home: `WorkerGuard`'s name
rules beside the worker guard (`isFullCommit`, `sameLocation`, `shortBranch`, `folded`), `RemoteURL`
(the provider's reading, and `location(of:)`, the same-location key, which compares percent-decoded
paths), `CanonicalPath` and `FileStamps.Stamp`. Process and git output take an optional limit and
report truncation.

## Workspace and observation

`WorkspaceStore` is the persisted workspace's single writer. It coalesces normal saves, serializes
them, and exposes `flush()` for boundaries that must be durable before proceeding. `StateStore`
atomically writes the file and maintains recovery copies. Invalid records fail at this boundary;
they are never silently discarded and then overwritten with a partial workspace. Recovery keeps
the unreadable bytes available. A backup must itself decode to be usable, or be in an older format.
The file is stamped with its format (`version`); `WorkspaceUpdater` runs the update scripts that
bring an older file forward before it is read, and a newer one is refused
([Workspace format and update scripts](workflow/release.md#workspace-format-and-update-scripts)).

`AppState` stores projects, tasks (each with an optional `signalTask`, the Operator's record, or
`signalOrigin`, the mark of the signal that started it), terminals, the archive, signals of both
kinds, seen items, the projects folded in the Operator's section (`operatorFolded`) and one Operator
session. Runtime jobs and sessions
stay separate. `LiveSessions`, `PerRow` and `SidebarProjection` scope observation to drawn facts;
a row's piece of the Operator's status line and an open signal card are cells of their own, so an
exchange redraws no row body. Project headings, in either section, compare `HeadingValue`; menus
resolve saved tasks at action time. Journals, reply markers and launch history
do not redraw rows. `CheckoutMonitor` samples Git off the main actor and coalesces title updates. No
leaf `body` performs I/O or reads the whole workspace.

`AppController` composes owners. It takes its outside dependencies as `AppPorts` (live or scratch)
and its waits as `AppTimings`, and `choose(_:)` owns what choosing a row does. Owners publish
changes through `HookList`, whose hooks return removal tokens; a hook with one slot says so in its
name. `PaneCoordinator` owns the drafts and the open lists, and `PaneWindow` the one window they stand in, with a
hosting view kept per draft; each form's model answers `PaneForm`, and `RowFocus` decides which one is shown.
`FormPreparation` reads what Settings and New Terminal need before they open and cancels stale
preparation: a draft that was still being prepared when anything else opened adds its row and takes no keyboard.
`NameModel` is New Terminal, Add Divider or Rename: it only says what was confirmed, and `PaneCoordinator` carries it out once the pane has closed on the row it came from.
`BackpackSheetModel` lives as long as Backpack Mode's pane is open, shown or not: it watches the lid and closes the pane once
nothing is left to show. `SettingsModel` holds everything entered in Settings until Save; its `differs`
is the one answer to whether anything is unsaved, for its row, its questions and the zoom. An account saved in Settings reaches the
open forms' searches through `PaneCoordinator.accountsChanged`. Settings and the signal form share one
`HarnessSettingsModel`, which keeps what is picked apart from what is saved: signals read only the saved defaults.
Creation models share `CreationModel` and `AgentPicker`, and the stepped forms one `SteppedPane` frame configured with
each form's `Step`s; provider lookup and missing-model policy remain with the caller. `LatestTask` replaces a prior request,
polling passes run from the Operator's tick, one per host and none while that host's last pass still
reads, and `DebouncedSearch` keeps the latest search after a pause for the pickers and the ticket
field. These lifetimes are deliberately different.

### Task histories

`TaskHistory` (`@MainActor`) owns what each open task's history says. Its feed is `LiveSessions.onReading`, which
also hears changes that redraw nothing, such as a waiting text that arrives after its wait. The pure
`TaskHistoryRecorder` compares a reading with the events already written, so a relaunch or a reconnect
carries on from the file and the same reading twice adds nothing. Nothing is compared until the tabs have
been read (`tabsRead`). Quitting writes until when an unfinished task was seen: what the next launch finds over
ended then, so the time away is never told as work. `DrivenFacts` is the Operator's side of it: the stage, the workers' replies and the
decisions, read from the saved record and never from the Signal journal. `TaskTimeline` folds the events into
stops and `TaskLanes` into lanes.

Nothing waits for a history and nothing rests on it: a failed write changes no task, Signal or teardown.
Histories start with the first build that keeps them, without a backfill. Launch deletes the files of tasks the
workspace no longer has, open or archived, and never when the workspace did not load.

## Task and window operations

Git work that changes a repository runs on that repository's lane (`GitLanes`), keyed by its git
common directory, so a project's folder and its worktrees share one and work on one repository never
waits for another's. Manual creation, worker checkout, restore, removal, pull, rebase,
and the merged-branch check run there through `TaskWorkflow` or the lanes directly; a
head or an unsaved-work question runs on the shared pool. `TaskCreator` owns branch/worktree
creation: a task's new branch, or an existing one checked out as a review's is (fetched,
fast-forwarded when behind, refused when diverged or checked out elsewhere) but locked as a task's.
An existing branch some task already has checked out is not checked out again: `TaskLauncher`
opens the new agent as a tab in that task, as it does a review of it. Worker retry reuses the existing worktree and its original baseline. Scheduling, focus,
claim validation and uncertainty belong to their callers.

`TaskLauncher` starts manual tasks, restores archived rows, makes a worker's checkout and opens a
task's window with what its owner resumes; the Operator reaches its restore and checkout through
ports the app sets. For a project signal it creates unattended (`createUnattended`: the checkout on
the repository's lane, then the row, its `signalOrigin` and the item's started record in one change,
selecting nothing and opening no window) and opens unattended (`openUnattended`: the window behind,
or a background tab, resuming the first conversation with the prompt; the caller holds the pause
and the window turn). Both kinds of create share one slot per project and throw `CreationBusy`
while it is taken; an unattended review never opens another row's checkout. `SignalWorkerIO` owns guarded CLI launch, extra tabs, delivery and conversation
recovery. A launch interrupted after its saved intent adopts a tagged tab running the planned agent,
without repeating its prompt, and otherwise blocks for inspection. Durable reply fingerprints
distinguish a newly sent turn from the previous transcript. An accepted launch with no worker
eventually blocks for inspection. Checkout work uses repository lanes while separate windows can
open concurrently. An extra tab's daemon key is `worker:<key>` (`WorkerTab.daemonKey`); a tab of a
task keyed without that prefix is a helper (`TaskItem.isHelper`), on a driven task and on one of your
own alike: every worker reader leaves it out, it leaves its row's status and avatars alone, and the
card shows its agent's mark on the job that opened it, or as "Background task" without one.
Creation over RPC belongs to the authenticated app. External skills cannot call `sessions.list`
or `tab.create`; a process running in a task's own tab may instead open a helper tab of that task
with `helper.openTab` (`helper_tabs.py`), which the kernel-reported caller, not the request, aims.
The app names each active task's worktree and project (`tasks.setWorktrees`, sent by `HelperLink` on
attach and when the mapping changes). A helper can run in another checkout in that project while
its tab stays with the calling task. App-owned Signal workers retain their management operations.

`RowWindows` clears a row's window when iTerm2 says it is gone, adopts tagged windows through the
pure `AppState.windowPlan(sessions:)`, and opens a chosen row's window through the opener for its
kind. `AppController.choose` decides what choosing a row does, and `RowFocus` raises.
`TaskTeardown` coordinates saved state, window closure and Git safety for Archive, Remove,
removing an archived row and the closing of a task whose worktree went: one prepare (one
`TaskWorkflow.preflight` listing, the unlisted-folder and unsaved-work decisions) and one run
(git's removal, asking again about work written while the window closed), each asking the person
or refusing for a signal's Then by its `Consent`. A failed removal retains a recoverable task.
`TaskLauncher.restore` restores. See [windows](windows.md).

## Operator ownership

Signals have one runtime and one Operator chat. The poller, scheduler and router serve both kinds;
`MatchDecision` ranks project signals first, and a project signal's match takes the ordinary route:
`ItemRouter` hands a pick-up to `ProjectSignals`, which creates an ordinary task through
`TaskLauncher` and launches it with the ordinary agent command, no worker guard and no Operator
chat, Oracle or stage. Its read failures stay in `SignalReadIssues`, never in the Operator's
session, activity log or wake. A saved `SignalTask` holds its current stage whole
(`SignalStage`: signal, item, the signal's configuration as it matched, prompt) and an ordered
pending-stage list. Take Over removes the record (`AppState.takeOver`) and keeps its chain in the task's `signalOrigin`:
the task is an ordinary one that no later match continues. Item identity joins tickets, requests and branches to existing tasks.
Associated enum kinds use inert unknown fallbacks rather than losing the workspace.

| Owner | Decisions/effects |
| --- | --- |
| `MatchDecision`, `SignalTransitions`, `DoneCheck`, `FreshStartPolicy` | Pure identity/routing, the stage machine (`SignalTransitions.apply` of a `SignalAction` to the phases launching, choosing, working, watching, blocked, done and archived), the done edge (the Done query starting to match, or a merge or close) and idle fresh-start decisions. Pending stages outrank Then. |
| `SignalPoller`, source readers | Shared complete reads, minute polling, ten-minute Jira sweeps and failure backoff. Partial reads cannot start tasks. |
| `ItemRouter` | Map matches to existing tasks/projects, persist skipped reasons, choose the higher signal in a shared pass, make a merge request a review task unless the account authored it or is an assignee; hand a project signal's new match to `ProjectSignals` as a pick-up (writing nothing for it) and write a re-match's owed prompt on its task. No clone or host writes. |
| `StageRunner` | Persist launch intent, prepare/restore the same task, store the Done baseline before launch, launch one worker, advance or block its stage; a stage with a row or project left to choose waits in `choosing` until a decided choice is applied. |
| `SignalWorkerIO` | Native guarded workers, delivery checks, reply intents, transcript questions and failed-launch detection. Watching tasks do not read transcripts. |
| `ProjectSignals` | A project signal's pick-ups: one queue and runner per project, the re-check before the create, the Done baseline before any prompt, the window in the person's pause and the shared window turn, guarded delivery of a re-match's prompt (restoring an archived task first), launch recovery and the first-turn notification. Nothing is saved for a pick-up until its task is. |
| `ProjectSignalWatch` | A project signal's Done edge and Then for the tasks it marked, each reconcile, whatever the Operator's pause: a `doneKey` that changed reads a new baseline; Archive goes through `TaskTeardown` refusing rather than asking; a refusal for good is kept in `thenNote`. |
| `SignalReadIssues` | Failed reads per signal, in memory: the section icon turns amber at the first, the banner rises once per streak at the third, a good read clears both. |
| `RequestWatch`, `SignalHostIO` | Find the branch's request, read the chosen condition from one `RequestStatus` read per pass and Core's pure `MergeReadiness`, recheck merge floors/head/authority around Oracle and host effects, require host merge confirmation, run ready merges concurrently after Phase-1 reads so a slow Oracle never starves other tasks, keep in-memory `MergeWaitStatus` (actual blocker, error, last attempt, bounded retry backoff) for `run_status` and the sidebar, and reset transient backoff on wake, network return or settings save. Cache only read-only details. |
| `ThenRunner`, `TaskTeardown` | Keep/archive/remove only with no pending work; preserve dirty worktrees. Exact merged-tip proof gates optional branch deletion. |
| `OperatorSessionKeeper` | Persist workload-driven chat lifetime as one saved lifecycle, `OperatorSession.Lifecycle` (idle, opening, open, closing and revoking before a renewal or a retirement): close/revoke/idle retirement, generation/token handover and context renewal. Close the old window before revoking its token; end shell referrals only after revocation, keeping current task referrals and declines. |
| `AgentChoiceRounds`, `OracleConsult` | Bind the Operator's agent-row (and project) proposal for a stage or work tab to its stage/ownership and run up to three Oracle rounds; the outcome never asks the person. `OracleConsult` runs every Oracle use (worker answers, agent choices, the merge veto, `ask_oracle` and the shell gate) with the prompts Core's `OracleLaunch` writes, discards a check whose settings changed while it ran, and saves only finished rounds. |
| `OperatorUserDecisions`, `DecisionsPane`, `OperatorDecisionText` | Persist app-owned referrals and exact action/authority snapshots using UTF-8 byte equality; show non-ASCII code and hidden/control or reordered text as marked, lossless escapes; only the native callback makes a volatile one-use receipt. Save consumption before an effect, revalidate across awaits, retain referrals independently of chat bookkeeping, and wake/status/retry without waiting on the user in a request. Only the person's side wakes the Operator (`decided`: Approve Once, Decline, or AiTerm withdrawing or invalidating a decision); the Operator's own referral, retry, answer and withdrawal only redraw. Nonmodal Review Decisions… exposes dismissal, decline and explicit reconsideration. |
| `QuestionRounds`, `SignalJournal` | Bind three-round answer discussions to the full worker question/conversation/stage/ownership; persist quoted answers/instructions and bounded state tails over append-only journals. |
| `SignalOperatorToolHandler`, `SignalShellGate` | Validate thirteen tools and current authority; replay a keyed call from the session's one ledger (seven days, five hundred entries); handle the private gated shell route separately. Missing/stale tokens deny. |
| `SignalOperatorController`, `OperatorWork`, `OperatorActivityTracker` | Compose the owners and wire them, route daemon events and Operator requests, schedule finite jobs, and run one ordered reconcile on the Operator's one-minute tick as well as uncounted reconciles on worker turn-end edges (debounced for batched transcript writes), settled worker reports and bounded flush retries; hold one in-flight set (`OperatorInFlight`) that every Operator effect on a task claims; publish runtime activity identities and each task's running act, cancel owned work on stop. Retention is pure Core: `AppState.pruneOperator(at:)` each minute and `AppState.withdrawObsoleteQuestions(at:)` each reconcile. |
| `OperatorChat`, `OperatorWaker`, `ActivityWriter` | The chat's window and session I/O (open, adopt, remember, close with its delivery-code classification) around `OperatorSessionKeeper`, and the session's own row issue; one pending fixed event/task wake line, typed only into an idle chat and acknowledged by a global `run_status`, attempted at once on every wake, on the Operator tab's turn-end edge, and on uncounted worker-edge/report reconciles, and retried by the minute tick, whose attempts alone count toward its issue; the activity log, written in order as recorded, and the per-source `OperatorIssues` it logs. |
| `SignalPauseSignaller`, `SignalQuestionNotification` | Save pause/carry-on obligations and route counted human questions to the one chat. Worker permission prompts keep normal task notifications. |

Every consequential effect asks its `SignalClaim` again after each suspension: `allows(in:)` checks
task, stage, ownership, pause, a switched-off signal, the stage's configuration and cancellation.
Host binding checks repository origin, request identity and branch. Merging additionally requires an
explicit per-stage opt-in, approvals, green checks, resolved threads, Oracle yes, unchanged local
and host heads and host confirmation, and never applies to a review task. Skills publish;
AiTerm guards worker pushes and owns automatic merges. The Oracle is read-only and never writes
workspace state. Current saved settings/instructions govern each new check; a check whose Oracle
setting or standing instructions changed while it ran is discarded and asked again, for every use.

State tails are bounded: twenty journal entries per task, fifty closed
questions, fifty superseded native-decision records and five hundred/seven days of idempotency.
Latest current referrals, unresolved questions and current undelivered answers survive. Native
receipts never persist; shutdown clears runtime capabilities without invalidating the saved pending action; reported chat answers never authenticate user approval. The workspace
update marks legacy launches for close/revoke/reopen, and a launch-policy revision records only
a generation actually created with the current hook and brief. A legacy close/revoke runs before replacement CLI checks, including while paused or without an
installed CLI; pause still prevents an automatic replacement launch. Version checks precede launch
or adoption. Launch attempts and explicit retries refresh an unavailable version; ordinary status
reads remain cached. Both daemon gate transport and the private command hook deny on failure (`onFailure: "block"`, Claude Code ≥2.1.295 or Codex ≥0.174.0). Harness-specific Operator launch, trust, gate and readiness details live behind `Harness`; `OperatorLaunch` stays agent-neutral. Operator workers on Claude, Codex and Antigravity receive a tokenless `/worker` MCP server (`worker_report`), authorized in `aitermd` by kernel peer-PID ancestry (`caller_identity.py`) and persisted durably on `SignalTask.workerReports` with `WorkerTranscript` fallback. Default status gives one journal entry per task; task-specific status gives the
full state tail and prompt. Descriptions arrive only as quoted data on demand. There is no task
concurrency cap. [Operator guide](operators.md); [contract protection](testing.md).

## Integration and platform owners

`HTTPJSON` and `HostAPI` share JSON transport and credential-safe redirects. GitHub, GitLab and Jira
retain their actual pagination and error semantics: a picker may show a bounded subset, while a read
the Operator decides on is whole or throws. A merge is AiTerm's only host write. Each GitHub and
GitLab client is bound to one repository when it is made (`HostRepository`); `CodeHosts.repository`
makes it from the project's remote and saved connections. A request's state is read once per watch
read (`RequestStatus`: one fetch of the request, its approvals, and the checks of the head that
fetch names), and merge readiness is a pure rule per host (`MergeReadiness.gitHub`,
`MergeReadiness.gitLab`). Review threads are read by each host's own `threads(of:)`;
`ReviewThreadsReader` picks the host from the request's address and asks only github.com or the
configured GitLab host and port, reading the request beside them for whether it merged. A task or review without a request has its branch's own looked up (`BranchRequestReader`, `BranchRequestWatcher`) with `request(forBranch:)` on the repository its project's remote names; an open or merged one is saved on the task, a closed one is not. Which of
the rows' Jira tickets sit in a Done lane is one `statusCategory = Done` search per pass
(`DoneTicketsReading`, `TicketDoneWatcher`); a GitLab issue is not asked. A token's user is kept per host and token until Settings saves
(`HostUserMemo`). Commands use typed arguments and hermetic Git configuration in tests.

`Harness` is the one agent table: each agent's launch, model, resume, per-session adapter bundle and
read-only headless arguments and its skill roots, with the `HarnessDriver` that installs and checks
its optional global hooks. `SessionBundleProvider` prepares private per-session bundles under
`sessions/` off the main actor (Claude `--plugin-dir`/`--settings`, Antigravity `--add-dir` + one
merged `--settings`, Codex `-c` overrides via `sessions/codex-launch.sh` skipped when a current
global Codex driver is installed, and Pi `-e`), reading any existing user `statusLine` read-only and
setting `AITERM_SESSION_BUNDLE=1` so global drivers do not double-fire. Unattended launches check
`Harness.sessionBundleUnreadyReason` off the main actor (for Codex, verifying `hooks/list` trust
through `CodexAppServer`, fail-closed).
`UserConfigFile` protects symlinks and foreign configuration, writes backups and limits repairs to
owned integration entries. Installation and credential changes are explicit user actions. Operator
startup also records trust for its own private Operator folder in the resolved Claude profile's
global JSON. It preserves unrelated state and a backup, uses Claude's config lock and an atomic
private write, and skips the write when that exact folder is already trusted.

`SSHTunnels` owns each project's SSH connections while AiTerm runs. A switched-on connection runs
`/usr/bin/ssh -N` for a `~/.ssh/config` alias (`TunnelCommand`) as a process group of its own, with
connection sharing and backgrounding overridden on the command line so the group holds every
forward; `TunnelReading` turns its stderr into connecting, on, off or failed. Every connection
starts off, nothing reconnects, and quitting ends every group. The running groups are recorded so
the launch after a crash ends any still running, after checking each still runs the ssh AiTerm
started. A password connection's password is handed to ssh through the bundled askpass helper and
ssh's environment, never its command line. Each project's states are a `PerRow` cell, so a change
redraws its heading alone.

`BackpackController` owns Backpack Mode permissions, network/lid-sleep transitions and cleanup.
`MachineMonitor` samples in-process platform readings. `UpdateController` owns release lookup,
validated download and replacement, and after an update that changed the icon of a pinned app has
the Dock drop its copy (`DockIcon`); development builds disable self-update. These platform owners
keep their existing focused seams rather than using a generic job/workflow framework.

## Daemon

`Service` composes the iTerm2 port, registry, status readers, delivery adapters, hook receiver,
window manager, RPC and Operator MCP. It talks to iTerm2 through `ItermPort` (`iterm_port.py`);
`ItermBridge` is the one SDK adapter and patches authentication when it connects. Screen recognition
is pure (`screens.py`). `ItermSupervisor` owns reconnect/cookie handling. A locked refresh serializes
snapshots and creation; tick consumers reuse that pass's session view, and task lookups use its
index. Each corroborating read is a `ReadPlan` captured on the loop, run off the loop under a
deadline and applied on the loop: the agent-neutral steps are in `corroboration.py`, each agent's
own reads in its module under `agents/` (`claude.py`, `codex.py`, `pi.py`, `agy.py`); `CodexThreads` keeps
each Codex tab's thread. `SessionNotFound` marks a session that is truly absent. A reading is applied
only while the session key it was captured with (`SessionKey`: agent, process, conversation) still
stands, so late telemetry never attaches to a replacement process.

The app-resolved Claude configuration directory travels in `workspace.snapshot` and is echoed as a
bootstrap compatibility check. A snapshot is a barrier before later events; overflow, malformed
frames or an unreadable known event disconnect and bootstrap again. The app talks only to a helper
it started: one a crash left holding the socket is ended, and the app starts its own.
The connected descriptor's kernel peer identity must match the supervised child before the app
sends its private launch credential. The helper also checks the app's peer identity; successful
authentication grants management only to that socket. Diagnostics have only status and usage
queries, receive no management broadcasts, and do not keep an abandoned helper alive.

Destructive targets carry an expected task or terminal owner. The bridge checks fresh raw tags for
the complete target set inside a bounded iTerm transaction before issuing one batch close; inherited
registry ownership cannot authorize closing unowned siblings. A single target-owner refusal closes
none of the windows. The app preserves the original row/window and checkout and reports recovery;
automatic missing-checkout cleanup tries again when the targets change, on an explicit retry, or
once a backoff passes (10 seconds, doubling to 5 minutes while the same targets are refused). Existing
conversation/generation/input guards still govern a single idle-session close. Session tags remain
association metadata rather than a new authentication credential.
Window associations are rebuilt from currently tagged sessions on each snapshot, so moving a
tagged visitor away also removes its inherited association from its former window.
[Protocol reference](daemon-protocol.md) and
[daemon development](../daemon/README.md).

Each agent CLI is one adapter on both sides of the wire:

- **Daemon (`daemon/aitermd/agents/`):** `agents/adapter.py` is the protocol AiTerm drives that harness through, with
  one module per agent holding its payloads, files, screens and rules and turning them into AiTerm events. Every hook
  of the protocol does nothing by default, so an adapter implements what its harness has, and a new harness is one
  adapter module, its registration in `agents/registry.py`, and its row in `agents/harnesses.py`. This deliberately
  reverses 6f's "no registry, no protocol per agent" (`docs/plans/2026-11-16-greenfield-refactor/6f-telemetry-by-agent.md`).
  6f grouped each agent's readings in its module but kept a dict of parsers and the service's calls by name, which left
  the status engine, the hook router, the service, delivery and the resolver branching on the agent
  (`docs/research/2026-12-05-harness-touchpoints/daemon-touchpoints.md`, §3). The engine takes only AiTerm events
  (`events.py`: session started with its reason, working, needs input with its kind, turn ended with its outcome,
  subagents, work, usage, context, identity) and `Evidence` whose source attaches its rules; a harness's own turn
  bookkeeping is its `TurnState`, which the engine consults at fixed points and stores on the neutral `Turn.adapter`
  slot. The service asks every adapter for its tick reads phase by phase, in a fixed order. A test
  (`daemon/tests/test_agent_boundary.py`) keeps agent names, event names and agent imports out of the modules outside
  `agents/`, beyond an exact allowlist: `models.py`'s `AgentKind` enum literals, `hook_client.py`'s route copy, and
  the Operator gate's `PreToolUse` answer.
- **App (`app/Sources/AiTermCore/Harnesses/`):** `Harness` is the Swift adapter struct, with one file per agent
  (`ClaudeHarness.swift`, `CodexHarness.swift`, `AgyHarness.swift`, `PiHarness.swift`) holding launch/worker arguments,
  worker-guard setup and shim arguments, native skill discovery, transcript location and reply parsing, usage/resets
  hooks, status-line probes, config directories, and corroboration. Support tiers and capability flags (`support`,
  `messagingChecked`, `supportsOperator`, `supportsUsageResets`, `supportsWorkerReply`, `supportsErrorState`) are
  derived at runtime from the bundled `compat/capabilities.json` (`CapabilitiesManifest`), failing closed inside `.app`
  bundles. A test (`app/Tests/AiTermTests/AgentBoundaryTests.swift`) keeps agent literals, names, and `switch`es out of
  app and Core sources outside `Harnesses/` and `Snapshots/` beyond an explicit 11-file allowlist.

Hook clients identify the receiver through the user's private filesystem namespace. The helper
refuses unsafe directories, links, non-sockets and live incumbents; shutdown removes only the
socket inode it bound. This boundary trusts the user's account and does not sandbox another process
that can change their private files. Claude and Antigravity use bundled command adapters, Pi uses
Node's Unix HTTP transport, and Codex Stop and Operator MCP use a persistent stdio bridge. The
bridge survives helper outages and reconnects on the next request without replaying uncertain calls.
Operator client settings and deferred launch scripts are generation-scoped beside their immutable
credential references; retirement removes the whole generation folder. Rereading old settings or
an old launch file cannot give that client a newer generation's authority.

## Where the facts come from

| Fact | Source |
|---|---|
| status dot | agent hooks, plus Claude's own session file, Codex's rollout turn boundaries and a Codex tab title's spinner glyph as corroboration |
| avatars | iTerm2's session list, plus a native agent child of an unrecognized foreground runner (such as a piped review). A single current-user process-table read per snapshot resolves children in the runner's process group, using the agent's own pid; background jobs and ambiguous parallel agents keep the terminal mark. One mark per tab, in tab order |
| branch | the *agent's* working directory, never iTerm2's: `session.path` is the shell's and never follows a Claude that entered a worktree |
| diff badge | `git diff --numstat` from the merge-base with the task's base, plus the untracked files' lines (at most 2,000 files and 20 MB; a file over 1 MB is skipped). Kept 5 s, inside the 2 s checkout pass; the merge-base is kept until a ref it joins moves. While the refs stand still an expiry costs two git processes per task — 40 at 20 tasks |
| Claude usage | the `statusLine` shim — an interactive Claude Code hands rate limits to that command and to nothing else. It posts with `curl` over the private per-user Unix socket, checking filesystem ownership with zsh builtins and starting no `python3`. A headless reviewer (`claude -p`) draws no status line and keeps no rate limits in its transcript; a review script that runs one may report the `rate_limit_event`s of its stream-json output through `helper.reportUsage` (psg's adversarial review is to forward them), which fill the windows they name and keep the spend limit, which they never carry. Each Claude process posts its own copy of the limits from its last API reply, dated on arrival, so the daemon and the app merge a Claude reading window by window: a window whose reset time has passed never replaces a kept one, and with the same reset time the higher percentage stays, so an idle tab's copy cannot hide the open 5h window or lower a number |
| Codex usage | the `rate_limits` block Codex writes into every `token_count` record of its rollout file under `~/.codex/sessions` — the same file the context fill comes from, no subprocess — and the same block PI's `openai-codex` provider receives, which AiTerm's PI extension posts; the newest wins. A headless reviewer (`codex exec`) writes its rollouts there too, so it needs no report |
| Antigravity usage | the `quota` block of Antigravity's status-line payload (agy 1.5.22 on a subscription), posted by the same kind of `statusLine` shim as Claude's: the Gemini group's `gemini-weekly` and `gemini-5h` buckets, used percent from `remaining_fraction`. An unused bucket's `reset_time` moves with the clock, so it is kept without one; the `3p-*` group (Claude and GPT models) is not drawn. A headless reviewer's stream carries no quota, so a review script may run `agy usage --json` once an agy review ends and report it through `helper.reportUsage` (psg's adversarial review is to), read with the same bucket rules |
| the last usage readings across a restart | the app's `usage.json` (`UsageCache`), saved whenever the helper's readings change it and loaded when the app starts, so Claude's and Antigravity's rows, whose readings come from a status line or a reviewer's report, are not empty until one arrives. A Claude reading from the restarted helper is merged over the kept one by the same window rules as the daemon's. A cache, not the saved workspace: a file the build cannot read is no reading and is replaced by the next save, with no update script. A retrieval failure is not kept |
| Codex usage resets | `codex app-server`'s `account/rateLimits/read` (`rateLimitResetCredits`), asked by the app, not the daemon: one short-lived server per read, Codex answering with its own sign-in so AiTerm holds no token, at launch, every 15 min and when the footer's card opens (at most once in 30 s). Its push notification carries no resets, so no server stays up. A failed read keeps the last good one until its listed expiries pass or 2 h go by without a good read; API-key sign-in, no CLI or any error says nothing. Claude's resets are not read: Claude Code fetches them from an undocumented endpoint with its OAuth token |
| context fill | the same `statusLine` payload's `context_window` (Codex: its rollout's `token_count`); each tab keeps its own, and the footer draws the selected row's active tab's, or a closed row's last |
| provider icon | the git remote URL, or the repo itself |
| tickets | Jira Cloud REST, credentials in the Keychain |
| review threads | GitLab REST (`/merge_requests/:iid/discussions`, a discussion with a resolvable note, resolved when all of them are) on the configured GitLab host and port only, and GitHub GraphQL (`reviewThreads { isResolved }`), with the tokens Settings saved; read-only, 100 a page until an empty page on GitLab or the last cursor on GitHub, at most 50 pages; a list that cannot be read whole leaves the last count in place |
| a task's own request | its branch's open request, else its newest if that merged, asked each minute of the host its project's remote names, only while the task has none; saved on the task and kept |
| models | each CLI's own catalogue cache, so the picker follows `/model` |
| conversation | each agent's own hooks — Claude's and Codex's `session_id`, PI's session id — kept only for a post placed on its tab by pid or by the tab id it carries, never by a pin or the directory; a subagent's start or stop names none, and it goes with the agent's process. Codex's proven thread and process ID are also kept on its iTerm tab (`CodexThreads`); a fresh helper recovers them only for that same Codex process, then reads the CLI version from its rollout before allowing delivery |
| a worker stopped on an API error | Claude Code's `StopFailure` hook, in place of `Stop`: its `error` (`rate_limit`, `billing_error`, `authentication_failed`...), and for a limit when it resets, read only from the transcript's own record of it (`apiErrorParams.rate_limit_info.resetsAt`) within 30 s of the hook. Cleared on a new prompt, a clean Stop, or parent transcript activity newer than the failure and last hook. While children run, a busy session file alone proves no parent recovery; the stopped marker stays until its parent carries on. A stopped worker's transcript tail is parsed again only once the file changes. the worker status reports the stopped reason; its task blocks with the usage-limit reason |
| skills & commands | the prompt step reads agent and project files, Antigravity's enabled plugin list, and the user and package skills Pi's offline RPC lists |

## What AiTerm writes, and where

| Data | Owner/location |
| --- | --- |
| Workspace, recovery and logs | `~/Library/Application Support/AiTerm/`; `StateStore`, `WorkspaceStore`, logging and daemon supervisor. |
| Task histories | `~/Library/Application Support/AiTerm/history/<task id>.jsonl` (`TaskHistoryFile`): prompts' first lines, jobs, questions and decisions, one event per line, appended by `TaskHistory` and trimmed by whole stops past 3,000 events. They never leave this Mac. |
| Credentials | Keychain service `com.laurensdhondt.aiterm`, account `secrets`: service credentials, hotspot password, and each password SSH connection's password under `ssh.password.<connection id>`, written on Edit Project's Save and deleted when the connection, its project or its password auth goes. JiraSettings and GitLabSettings store each token with its approved scheme, normalized host and effective port in one protected record; preferences cannot rebind it. Token-only, invalid and mismatched records yield no configured client. A token-only key becomes usable only through Settings: Use Saved Key… asks natively for the displayed origin, binds the approval to that origin and the stored bytes' fingerprint, rechecks both after the Keychain read, before each test and before Save, and Save writes the protected record. Settings prepares editing metadata off the main actor, clears tokens on origin changes, validates before sending or saving, and restores complete records/preferences after failed changes. Unavailable snapshot reads stop Save before writing. |
| Task worktrees | `<repo>/.worktrees/<slug>`; task operations reserve archived paths and check branch/worktree ownership before deletion. A folder git still lists counts as taken, and cleanup prunes git's record of a worktree deleted outside AiTerm. `.worktreeinclude` copies selected ignored files. |
| Agent drivers | Optional global installs in Claude's resolved config directory, `~/.codex/`, `~/.pi/agent/extensions/`, and Antigravity's `~/.gemini/config/hooks.json` (the `aiterm` named hook) and `~/.gemini/antigravity-cli/settings.json` (its status line); explicit Install/Repair keeps backups and foreign entries. Hook resources ship in the app bundle. |
| Per-session bundles | `~/Library/Application Support/AiTerm/sessions/` (0700): private per-session hook plugins, merged `statusLine` settings and original-command snapshots, Pi session extension copy, and Codex's stable `0700` `codex-launch.sh` wrapper prepared off `@MainActor` by `SessionBundleProvider`. |
| Codex tab identity | iTerm user variable `aiterm_codex_thread`, containing the proven thread and foreground process ID, owned by the daemon's `CodexThreads`. Written after corroboration and reused only for that process; subagent hooks and inferred directory matches cannot supply it. |
| Operator artifacts | One private `operators/operator` folder under application support: `session.json` binds the current token to the session's id and generation; `credentials/<id>/<generation>/` holds that generation's token, MCP/gate settings and deferred launch script. The shared folder holds `brief.md`, `activity.jsonl` and `journals/`. Large worker messages go under the task's `.aiterm/messages/`. |
| Preferences | Interface and integration choices, hotspot name and engagement marker. Tests use scratch defaults. |
| Lid sleep permission | `/etc/sudoers.d/aiterm`, installed/removed only through the Mac permission action. |
| SSH tunnels | `ssh-tunnels.json` in application support: the process group and alias of each running tunnel, removed once none runs, read and removed at the next launch. A project's connections (name, alias, auth) are saved in the workspace. |
| Local transports | Application-support RPC Unix socket; hook/Operator HTTP over `helper/hooks.sock` in a 0700 runtime directory, with a 0600 socket. Clients validate this account-owned namespace before sending. No TCP fallback. |

Archiving saves the record before removing the worktree and keeps its branch/conversations. Restoring
uses its reserved path and checks that the folder/branch can be used. Removing a project forgets
its rows; it does not recursively delete its repository.

## UI and verification

The app is dark-only. Palette and Metrics are the source of visual values; the
[UI README](../app/Sources/AiTermUI/README.md) defines component rules. The design-system HTML mirrors
the code and holds proposed visual changes separately. Refactors change no visual values.

[Testing](testing.md) describes the gate, current-format fixtures, real adapter proofs and opt-in
live checks. Debug snapshot entry occurs before live workspace setup/controller construction,
so fixture rendering does not connect to the running app's state or daemon.
