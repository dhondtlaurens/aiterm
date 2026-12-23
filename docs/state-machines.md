# AiTerm state machines

This is a map of runtime decisions in the app, Core and the daemon. A machine owns
something whose history changes which event can happen next. A saved phase is
explicit. A pending task, an optional date, a lock, or a marker that survives a
crash can encode another machine. The tables group equivalent transitions.
Static configuration, parser results, derived labels and individual control
hover/focus flags are outside the inventory.

Read a row as **current state → event and guard → next state and effect**.
Guards apply at the point of the effect. Swift's main actor and Python's event
loop both allow other work at an await. A row ID identifies a row across many
operations, so the tables also name what identifies one attempt. A refused
event leaves the state alone unless the row describes a failure transition.

[Issues](#confirmed-issues-by-impact) · [Workspace](#workspace-rows-and-checkouts) ·
[Operator](#operator-session-and-wake) · [Signals](#signals-from-source-to-row) ·
[Stages](#operator-task-stages) · [Helper](#helper-rpc-and-iterm2) ·
[Tabs](#tab-turns-and-delivery) · [App controls](#application-controls-and-long-running-effects) ·
[Backpack Mode](#backpack-mode)

## Confirmed issues by impact

These are local issue groups. Each trace starts from a supported operation
on baseline `948756d4`. Priority 1 covers machine or checkout safety, 2 covers
interrupted automation, and 3 covers duplicate windows.
The tests use scratch state and injected I/O. The Git test uses an actual
temporary worktree. The daemon test sends overlapping RPCs to a fake iTerm2.

| Priority and status | Reachable failure before the fix | Corrected transition and regression evidence |
| --- | --- | --- |
| 1 · Fixed · Sleep recovery | Crash marker → restore fails at launch → no timer. Separately, failed turn-off → failed reconnect cleared the previous marker and allowed setup removal. Automatic cutoff with lid shut → restore fails → successful retry returned changed, skipping the sleep request. | [BackpackController](../app/Sources/AiTerm/BackpackController.swift) starts recovery polling, retains the closed-lid obligation through failure and checks the lid again. BackpackMode restores the previous marker on failed enable. [BackpackControllerTests](../app/Tests/AiTermTests/BackpackControllerTests.swift) covers failed startup, reconnect, removal and repeated ticks with the lid open and shut. |
| 1 · Fixed · Unattended removal | Remove passed preflight. While window.close waited, permission changed. [TaskTeardown.removeRefusing](../app/Sources/AiTerm/TaskTeardown.swift) still issued Git worktree removal before checking permission and attempting restoration. The test recorded a removal even though the row survived. | Recheck consent, cancellation, row, window set and idle state after close, before Git. [removeLosingAuthorityDuringCloseNeverStartsGitRemoval](../app/Tests/AiTermTests/Operators/SignalAutomaticCleanupTests.swift) also distinguishes this from the existing recovery test where Git already started. The test establishes unwanted removal. It makes no claim of permanent data loss. |
| 2 · Fixed · Lost observations | [SignalPoller](../app/Sources/AiTerm/Operators/SignalPoller.swift) completed A and waited on B. A configuration change replaced the pass. A's cursor advanced despite no publication. Separately, an Operator effect claimed a task during a Done read. [RequestWatch](../app/Sources/AiTerm/Operators/RequestWatch.swift) wrote true before StageRunner refused finish. A second true read then missed the edge. | Commit successful cursors with publication. Recheck the effect lock before changing the baseline. [SignalPollerTests](../app/Tests/AiTermTests/Operators/SignalPollerTests.swift) retries A from the last published cursor. [SignalWatchTests](../app/Tests/AiTermTests/Operators/SignalWatchTests.swift) holds the read, claims the task, releases it and finishes on the next read. |
| 2 · Fixed · Interrupted archive | TaskTeardown.archiving flushed the archive before Git returned. Pausing during Git made [ThenRunner](../app/Sources/AiTerm/Operators/ThenRunner.swift) skip completion. Restarting from the first save had the same result. AppState.operatorHasWork counted the archived Done task, but reconcile retried Then only on sidebar tasks. A project task also kept its unapplied archive action. | Record a successful archive against the same stage even after pause. On [startup](../app/Sources/AiTerm/Operators/SignalOperatorController.swift) settle completed archives before scheduling, without repeating Git. [SignalWatchTests](../app/Tests/AiTermTests/Operators/SignalWatchTests.swift) checks the saved row and remaining work in `pauseDuringArchiveCannotStrandACompletedStage` and `startupSettlesAnArchiveSavedBeforeTheGitReply`. |
| 2 · Fixed · Stale wake | Pause or global run_status during setOwnership still led to session.deliver and persisted an unread wake. | [OperatorWaker](../app/Sources/AiTerm/Operators/OperatorWaker.swift) binds each attempt to its own token and current open generation. Recheck pause and target before delivery. Acknowledgement invalidates the attempt. [OperatorActivityTests](../app/Tests/AiTermTests/Operators/OperatorActivityTests.swift) holds ownership and delivery replies, then checks suppression, acknowledgement and a single retry after resume. A separate test checks late partial replies after acknowledgement. |
| 2 · Fixed · Interrupted worker choice | Choose one of several rows → launch scheduled → another signal matches the same item. The reducer queued it, but [ItemRouter](../app/Sources/AiTerm/Operators/ItemRouter.swift) called prepareLaunch on the original stage again. It returned to choosing and launched no worker. | Prepare and schedule only on entry to a new stage. [anotherMatchDuringLaunchQueuesWithoutReopeningTheChoice](../app/Tests/AiTermTests/Operators/SignalAgentChoiceTests.swift) defers the first launch, routes a second match and verifies one chosen worker plus one queued stage. |
| 3 · Fixed · Duplicate terminal | A reopen can time out in DaemonClient while its helper request continues. Once RowWindows releases its opening slot, another choice can retry before adoption. Two requests for the same project and terminal returned different window IDs in the service test. | [WindowManager](../daemon/aitermd/windows.py) serializes tagged terminal creation and looks for live matching tags before opening. [test_service.py](../daemon/tests/test_service.py) checks concurrent and sequential retries, reopening after close, distinct keys and untagged calls. A brand new terminal with a different UUID is a different request. |

### Reproducing the traces

Run these from the repository root. The Swift suites control suspension with
held daemon replies, latches, delayed launch scheduling and a fake clock.
The daemon suite uses the real local request dispatcher. Run the daemon gate
once to create its test environment before selecting individual cases.

```sh
scripts/test.sh swift -- --filter 'BackpackControllerTests|SignalAutomaticCleanupTests|SignalAgentChoiceTests|SignalWatchTests|SignalPollerTests|OperatorActivityTests|SignalJourneyTests'
scripts/test.sh daemon
(cd daemon && .venv/bin/pytest -q tests/test_service.py -k 'terminal_reopen_retries or terminal_creation_requires')
```

The tests exercise the failure points directly. The archive restart test loads
the state produced by the first save. The terminal test overlaps two requests
for one ID without waiting for a real timeout. The polling test expects the
same cursor on both attempts and two published batches including the initial
read. The wake test expects zero deliveries after losing authority and one
after resuming from pause.

The counterexamples above were reproduced in isolation. Other table entries
come from inspecting the named owners and existing tests. The tables make no
claim of exhaustive interleaving coverage. In particular, a lost reply after
an external effect is different from a refusal before it. Reconcile against
the durable record or a live identity before deciding whether to repeat it.

## Workspace, rows and checkouts

| Machine and current state | Event and guard | Next state and invariant |
| --- | --- | --- |
| WorkspaceUpdater / StateStore, unread | Open absent, current, older or newer file | Empty, decoded, stepped through versioned scripts then decoded, or refused respectively. A bad record fails the whole load. Recovery preserves damaged bytes. |
| WorkspaceStore, unloaded | Load or restore succeeds | Adopt a new revision. Before adoption no save can overwrite the file. A missing file still needs its first write. |
| WorkspaceWriter, clean or waiting | Mutation changes the value | Increment revision, queue latest snapshot. Later changes share the first deadline. No change means no write. |
| Waiting or writing | Delay expires or flush runs | Serialize under the saved revision lock. Flush replaces waiting work. Skip revisions already on disk. Adoption discards older waiting work. |
| Loaded, writable or save failed | Write result | Failure locks commands, retry flushes even without edits. Success unlocks. Ignore results older than the last report and failures overtaken by same-revision success. |
| WorkInFlight, free | Begin project, task or terminal operation | Hold by subject and serial. Task and terminal each allow one. Project operations marked exclusive reject a repeat of that operation. Only the matching token ends it. GitLanes separately serializes writes by Git common directory. |
| Project, task or terminal operation held | Another request | Creating a task and changing a default branch each exclude their own repeat. Project window opens may overlap. Task opening, reopening, reviewing, archiving, removing, closing and restoring exclude one another. Terminal reopening and closing exclude one another. |
| CheckoutMonitor, idle | Periodic refresh or explicit refresh | Scanning → publish if inputs still match, otherwise rescan. A refresh during a scan can request a trailing pass. Retain the previous diff during removal. Coalesce title updates. |
| TaskLauncher, project available | Manual create or unattended pickup takes creation slot | Preparing checkout → saved task → window requested separately. Busy creation refuses. A reusable existing checkout can take a tab. An unattended review cannot take somebody else's checkout. |
| RowWindows / RowFocus, row without window | Choose, or receive tagged snapshot | Open by row kind or adopt by windowPlan. Focus an existing window. Closure clears association, leaving a restorable row. Association alone grants no permission to close. |
| TaskTeardown, active | Archive or Remove holds row | Preflight, decide unlisted folder and unsaved work, close all owned windows, then run Git. Interactive consent may ask again. Unattended consent refuses or waits. A deferred close restores the window ID. |
| Archiving | Head suitable and row still current | Move to archive and flush before worktree removal. Failure returns row to sidebar. Crash after flush may leave a checkout that restore adopts. Branch and conversations survive. |
| Archived | Restore or forget | Reuse or rebuild at reserved path and return to sidebar, or release branch according to kind and consent and forget. Failed restore leaves the archive available. |
| Removing | Checkout removal succeeds | Forget row. If new work arrived during unattended Git removal, attempt checkout restoration and keep row. After a suspended close, recheck consent, identity, cancellation, windows and idle state before starting unattended removal. |
| CheckoutMonitor / TaskTeardown, checkout disappears | No conflicting work, safe to close | Closing → forget Git record and row, or retain for retry. Ownership refusal waits 10 seconds, doubling to 300 for unchanged targets. Changed targets or explicit retry bypass the wait. |
| TerminalActions, saved terminal | Open, close or remove | Opening → associated → windowless on close. Forgetting the terminal is separate. A failed owned close must keep its row. |

## Operator session and wake

The persisted machine is `OperatorSession.Lifecycle`. `OperatorSessionKeeper`
runs one transition pass. Pause is independent of lifecycle. Pending work,
questions and unread wakes matter when deciding whether to retire.

| Current | Event and guard | Next and effect |
| --- | --- | --- |
| Absent or idle | Work needs a chat or person chooses it | Save opening intent and agent before launch. |
| Opening | Quiet window turn or explicit choice, current pass | Open or adopt, then save open with window and time. Deferred open waits. Retiring an interrupted open first looks for the existing window. |
| Open without window | Reopen requested | Recover window and keep unread wake. Open with a window needs no second open. |
| Open, idle check | No acts, unread wake, extra tab, active turn or stopped error | Idle permits retirement when workload ends. FreshStartPolicy renews an open, unpaused idle chat at 150,000 context tokens. |
| Open | Eligible fresh start or retirement | Persist closing with renew or retire. A deferred close returns to open. Retirement can supersede renewal. |
| Closing | Window absent or safely closed | Clear window and persist revoking with the same destination. Failed close cannot revoke. |
| Revoking | Revoke succeeds and pass still holds | Withdraw old gate questions, clear conversation, increment generation, then idle for retire or opening for renew. Failed revoke stays retryable. |
| OperatorWaker, none | Event with workload | Pending(event, subject). First event wins. A newly launched chat waits for tools or timeout. |
| Pending | Open, unpaused chat with ended turn and daemon | Delivering with a fresh attempt ID. After setting ownership, recheck the attempt, open generation, pause, tools and idle target. Save unread intent and flush before sending. |
| Delivering | Delivered, refused, partial or lost reply | Delivered clears runtime attempt and retains sent until read. Refusal retries and clears a new intent. Uncertain paste retains maybeUnsent. Recovery schedules a wake for unread persisted state. |
| Pending or delivering | Global run_status acknowledges | Invalidate outstanding replies and clear runtime and saved wake. With no remaining work a pending wake without a saved intent can also expire. |

## Signals from source to row

| Machine and current state | Event and guard | Next state and invariant |
| --- | --- | --- |
| SignalPoller, due key on idle host | Tick with eligible readers | One pass per host, sharing identical read keys. First Jira read and ten-minute sweeps are full. Other Jira reads use the last published cursor. |
| Reading | Complete result | Buffer until host publication. Recheck generation, eligibility and cancellation. Publish together and advance eligible keys to the next minute. Replacement discards buffered progress. An edited key requires a full read. |
| Reading | Error or incomplete read | No observation or cursor movement for that key. Back off 300 seconds. Network return makes keys due and defeats a late failure's backoff. SignalReadIssues marks the first failure, raises once at three, clears on success. |
| ScheduleDecision / SignalScheduler, waiting | Latest cron time after cursor and scheduledFrom is due | Start one run or skip for missing project or unfinished previous run. Both move the cursor. Ineligible signals do neither. Queued runs count as unfinished. |
| MatchDecision / ItemRouter, unseen, skipped or no longer matching | Complete positive match | Order project signals first, then Operator signals in configured order. Route to pickup, rematch, start, continuation or skip. A taken-over task stays personal. A scheduled run always starts separately. |
| SignalSeen, started and matching | Same signal and item again | Suppress. Absence in a full read clears matching, allowing a later new match. Absence in an incremental read proves nothing. |
| ProjectSignals, pickup queued | Project runner rechecks mapping, source, item and existing task | Create ordinary row with origin, started record and owed launch together. Busy retries. Failed item creation backs off. A scheduled creation gets three retries before a recorded skip. Pickup queues are volatile, scheduled cursors durable. |
| Owed launch | Baseline saved and user quiet or row chosen | Use shared window turn, open behind, clear debt and start turn. An existing agent or conversation can settle a lost launch reply. A failed baseline or open waits for retry. |
| Ordinary row or archived row | Same project signal matches again | Replace owed prompt with delivery, reset Done, Then and notification. Restore archived row first. Disabled waits, removed signal clears delivery. |
| Owed delivery | Eligible idle worker, no worker, or busy | Type guarded message, open behind, or wait respectively. Refused waits for tick. Delivered starts sent turn. Partial starts pasted turn awaiting work. Only the matching debt can be cleared. |
| ProjectSignals.watchTurns, turn tracked | Agent observed working after paste, then agents settle | Advance to sent, notify once on turn end. Row choice withdraws notification. Helpers do not stand in for owned workers. |
| ProjectSignalWatch, no debt | Complete Done read under same origin and trigger | Changed query establishes baseline. False → true, merge or close records doneAt. Failed or stale read has no effect. Project signals run through Operator pause. |
| doneAt with Then pending | Keep, Archive or Remove | Keep marks applied. Destructive actions wait for idle tabs and input checks. Transient ClosingWait retries. Lasting refusal saves thenNote and applied. Successful archive carries the mark. Startup can recover it from doneAt with no debt and a project signal still configured to archive. Removal leaves no row. |

## Operator task stages

[StageMachine.swift](../app/Sources/AiTermCore/Operators/Signals/StageMachine.swift)
owns the explicit edges. A stage is the matched configuration and item frozen
together. `SignalClaim` compares task, signal, stage and ownership. `allows`
also checks cancellation, writability, pause, signal enablement and validity.
`OperatorInFlight` separately excludes simultaneous effects. The main actor
does not hold that exclusion for an ordinary host read.

| From | Action and guard | To and invariant |
| --- | --- | --- |
| No Operator record | Start or adopt | Launching, stage 1. Prepare permitted row and project. Unavailable blocks. |
| Launching | needChoice | Choosing with permitted rows and possible projects. |
| Choosing | chosen | Launching with higher ownership, cleared candidates, recorded decision. |
| Launching | workerStarted | Working, release previous-stage snapshot. |
| Launching, or blocked with pending unopened launch | adopted with matching worker | Working, stamp opened, clear pending and reason. No prompt replay. |
| Launching | launchFailed | Blocked with reason. A deferred launch instead stays launching with workerPending cleared. |
| Launching or working | block | Blocked. Resume on a permitted row or choose another permitted row → launching, higher ownership, clear pending replies and reports. |
| Working, watching or done | workRequested | Working. Clear Then and block reason. |
| Working | watch while idle | Watching, or immediately start oldest pending stage. |
| Working, watching, done or archived | finish while idle | Done, or immediately start oldest pending stage. These are reducer inputs. The host watch reads only working and watching. |
| Any | matched | Idle watching, done or archived continues oldest first. Otherwise queue by signal without disturbing the current stage or preparing it again. |
| Watching, done or archived | advancePending while idle | Empty queue is unchanged. Otherwise start oldest. Each continuation saves the previous stage, increases stage and ownership and resets stage-local launch, choice, Done, merge, reports and Then. |
| Launching or choosing with previous stage and no launch | dropped | Restore previous watching or done state and its facts, then take next pending if present. Counters do not rewind. StageRunner checks staleness when launching against a full-read absence. |
| Done with empty queue | archive | Archived. Then only runs on a last done stage with no work and no previous application. |
| Under Operator | Take Over | Drop SignalTask, retain chain as signalOrigin and invalidate Operator claims. |

A launch or working phase needs worker reads. Choosing, blocked and watching
still keep the chat. Done keeps it through pending stages or unfinished Then.
Archived keeps it only for pending stages. An archive location and an archived
phase are separate during teardown and restoration.

| Implicit state and owner | Event and guard | Next state and invariant |
| --- | --- | --- |
| StageRunner, launching | Restore if archived, read Done baseline | Failed read holds this stage with reason until backoff. Success flushes baseline before launch intent. A stale continuation can drop even when baseline fails. |
| Intent persisted | Prepare checkout if absent and launch under claim | Reuse checkout on retry. Save pending reply before typing. SignalWorkerIO recovers an interrupted tagged launch by adoption or inspection. A missing worker past opening grace blocks. |
| SignalWorkerIO, pending per tab | New reply fingerprint or validated worker report | Clear matching debt. Old transcript cannot settle a new turn. Reports distinguish unsettled, settled and superseded. Main and keyed extra workers participate, helper tabs do not. |
| SignalPauseSignaller, working worker | Operator pauses or signal disabled | Persist paused worker by task, tab and ownership before control message. On resume retry carry-on until success, discard obsolete bindings. |
| RequestWatch, working or watching | Idle before and after read, same phase and claim, no competing effect | Update request and baseline. DoneCheck uses false → true or external merge/close. Unknown reads leave facts alone. A first match establishes a baseline. |
| Merge requested on non-review | Ready head, Oracle allows, verified same head and reference | Save merge intent before host write. Refused clears intent. Uncertain waits for host evidence. Accepted or same-head merged read identifies own merge. A merge requirement delays Done until merge or close. |
| Own merge with handBackOwed | Worker present or gone | Reset baseline to false. Send carry-on and return to working, or block and resume with the line. A subsequent matching Done read can finish. |
| ThenRunner, done with no pending | Claim, journal, recheck, apply configured effect | Keep, archive or remove. Retry transient close waits. Record lasting refusal. New queued work takes precedence and advances after release. After successful archive, save archived and thenApplied together for the same claim even if now paused. |
| AgentChoiceRounds / QuestionRounds | Proposal, critique or agreement | Bind rounds to current action and worker. Agreement can proceed. Agent choice falls back to first allowed row after three disagreements. An unresolved question can require a person. |
| OperatorUserDecisions, pending | Dismiss, decline, approve once, withdraw or lose authority | Dismissed remains reviewable. Declined refuses. Approval uses an in-memory receipt for matching action and authority, then consumed. Withdrawn or invalidated grants nothing. Unknown worker binding waits. |
| OperatorSession.Question, open | Answer or withdraw | Resolved, or answered awaiting worker delivery until deliveredAt. Withdrawal grants no consent. Gate consumption is single use. |
| SignalOperatorToolHandler, unseen key | Mutating request under current session and claim | Running duplicate returns pending. Effects such as openTab and messageTask persist uncertain before execution. Completed result replays for identical arguments. An uncertain key cannot repeat the effect. Changed arguments refuse. Ledger retention is bounded to 500 entries and seven days. |
| OracleConsult / OracleRound, bound proposal | Valid reply, critique or escalation | Save ready for a worker answer, delivered for a critique awaiting revision, unanswered for a referral. Revalidate binding before action. Off, failed, unclear and retry are distinct outcomes. |
| OperatorIssues, clear per source | Wake, reply, activity or session failure | Started → repeated or changed reason → attention at three attempts. Only that source's success recovers it. |
| SignalOperatorController, starting | Writable archive with a finished row awaiting Archive | Skip held tasks. For a done stage with no queue, apply the archive transition and mark Then. For project rows check origin and current signal. Flush changes before scheduling. A checkout left by interruption remains available to restore. |
| OperatorWork / SignalOperatorController, running | Tick or event | One reconcile pass at a time. Poll and schedule before tabs are known. With tabs known, reconcile workers, pause, launches, host watches and wakes. Stop cancels jobs and advances generations. Worker and project watches have separate in-flight slots. |
| OperatorActivityTracker, idle or already acting | Enter or finish nested operation | Track acts by identity. Completion removes that act and exposes remaining work. Worker wake pulse expires independently. |

## Helper, RPC and iTerm2

The app can have a running child without a listening socket, an attached helper
without iTerm2 and a connected iTerm2 before the first usable session snapshot.
Those facts gate different operations.

| Machine and current state | Event and guard | Next state and invariant |
| --- | --- | --- |
| DaemonSupervisor, stopped | Start | Starting → running(pid) on spawn → listening(pid) on verified bind. Missing helper or Python instead gives helperMissing or pythonMissing in HelperLink. |
| Running or listening | Exit, spawn failure or bind deadline | Failed(attempt, message) and scheduled retry. Repeated failure surfaces helperFailing. Stale-helper exit has its own replacement path. Stop invalidates scheduled actions, clears authority and ends children. |
| DaemonConnection, detached | Listening child | Verify current launch and peer, authenticate, request snapshot, attach. Skip buffered events before bootstrap. RPC management belongs to the authenticated connection. |
| Attached | Stream ends or cannot decode | Disconnect and back off. Status becomes helperUnreachable or helperMismatch. A sustained connection resets retry backoff. Stop cancels lifetime. |
| DaemonClient, pending request | Reply, timeout or disconnect | Complete once by request ID. Two unanswered timeouts trigger a liveness check. Failed check disconnects as unresponsive. Other endings are closedHere, closedByHelper and unreadable. A timeout does not undo a remote effect. |
| ItermSupervisor, disconnected | Startup or reconnect | Request a single-use cookie when configured. Snapshot can repeat a request. Swift deduplicates per connection. Only the matching outstanding ID can resolve it. After 120 attached seconds without answer, ask under a fresh ID. |
| Waiting for iTerm2 | Missing, unavailable, refused, or connected | itermNotRunning, waitingForIterm, refused(reason) or connected(version). Startup may launch once. Disconnect only reconnects. Ordinary delay is 3 seconds, repeated auth refusal doubles to 60. Stop cancels reconnect. |
| Service.tick, idle or in flight | Poll, callback or RPC | Serialize snapshots. Queued callers may share a later successful tick. Publish coalesced changes. SessionRegistry indexes current tags and active tabs, preserving process fields only for the same agent and PID. |
| WindowManager, absent or live | Create task, tagged terminal or keyed tab | Serialize lookup and creation. Reuse by task, by both project and terminal tags on one live session, or by tab key within task/window. Untagged terminal requests and unkeyed tabs create independently. Close allows a new creation. |
| New session | Daemon-created, user-created or moved | Suppress self notifications. A user tab can inherit tags and working directory. Rebuild inherited associations from current membership. Forget stale titles on moves. Serialize look and placement changes. |
| Closing windows | Owner and optional idle checks pass for whole set | Batch close, already gone counts as success. Mixed ownership refuses all. New activity defers an idle-only close. A failed refresh after successful close does not undo it. |
| HelperTabs, app worktree list loaded | A task process requests a helper | Serialize openings. Recheck task, tab, resolved checkout and capacity. Create in the owner's window with a fresh key. Tag or command failure attempts an owned close without retyping. The helper exits when its command ends. |
| OperatorSessionTokens / OperatorRoute | Register generation → call → reply, timeout or revoke | Route requests by generation and request ID. Late replies cannot satisfy another call. Retirement removes the old authority. WorkerMcpRoute separately resolves caller and worker tab before accepting reports. |

## Tab turns and delivery

[StatusEngine](../daemon/aitermd/status.py) tracks a turn per session.
A tab's visible state can hide a deferred completion or another prompt.
[SessionRegistry](../daemon/aitermd/sessions.py) holds what the app sees.

| Machine and current state | Event and guard | Next state and invariant |
| --- | --- | --- |
| LiveSessions, empty or populated | Snapshot or daemon event | Replace list on snapshot, upsert opens and changes, filter closes by session or window. Context and observation projections update separately. |
| StatusEngine, no turn | New session, accepted sessionStart or process replacement | Initialize or reset per-turn bookkeeping and children. A new process cannot inherit the last process's conversation metadata. Registry removal forgets turn state. |
| Idle, done or needsInput | Accepted working event | Working. New work clears previous stop details. Prompt state can mask underlying progress. |
| Idle | Folder trust prompt appears | needsInput while visible. Clear to idle only if the prompt still owns that state. |
| Any turn | Prompt starts | Remember the first interrupted state, increment depth and show needsInput. The last close restores the underlying state including changes while hidden. Explicit turn boundaries clear the stack. |
| Working or asking | Accepted end | Done, or defer completion while counted children hold it. New explicit work cancels the deferred end. Agent exit clears active work. |
| End deferred | Child ends or parent omits it from a complete list | Remove that child once. Last child releases completion, behind an open prompt if necessary. Mark seen clears visible and covered done to idle. |
| Corroboration pending | Adapter evidence arrives near a hook | Apply source-specific precedence. For sources with a settle window, hold working or done for the first second after the hook. Accept input requests immediately. A newer hook displaces a held tick. |
| AgyTurns, replaced process | Direct status line reports state | Confirm interactive process. Until then a nested hook alone cannot authorize delivery. Held done with a transcript waits for a read started at or after the report. An outstanding question changes settled done to needsInput. |
| ProgramStatusShadow, agreeing | Terminal and engine disagree on comparable values | Record once at two consecutive ticks. Agreement, missing comparison or process replacement resets the episode. Shadow readings never drive the turn. |
| TestActivityReader, no run | Observe queued or running record with live lock | Attach to one eligible agent in the deepest matching checkout. Record queue position or running. Active work takes priority over retained results. |
| Queued or running | Exit marker or lock loss | Completed with reported exit, or interrupted if the lock disappeared without completion. A surviving child can hold the lock. Avoid attributing a previous result to a replacement process or conversation. |
| SidebarModel, tabs change | Aggregate eligible tabs | needsInput outranks working, then background work on ended turns, done, idle. Operator presentation can add waiting. These row-only states never enter SessionState. |
| TypingGuard, unknown or empty | Key, submit, screen observation or monitor change | Track recent typing separately from unsent text. InputState is empty, unsent or unknown. A stale empty read cannot clear newer typing. |
| Delivery, idle | Acquire session turn, validate process, ownership, policy and requested guards | Refused before paste on failed checks. A large file write requires another check. Ownership is monotonic per session. |
| Pasted or possibly pasted | Paste-only policy, changed target, failed submit or success | Partial on uncertainty. After submit delay revalidate before Enter. Only successful submission returns delivered. An idle-session close also verifies conversation and live owner. |
| UsageStore / UsageCache / UsageResetsMonitor | Reading arrives or expires | Merge according to vendor and window. Resets read one pass at a time, coalesce refreshes for 30 seconds. Success replaces even with empty. Failure keeps prior reading up to two hours. |

## Application controls and long-running effects

| Machine and current state | Event and guard | Next state and invariant |
| --- | --- | --- |
| RowFocus, none or selected | Browse, peek or select | Browse changes selection. Peek raises without taking focus. Select can wait for opening and mark an existing task seen. New selection cancels old activation. Ignore self-raised echo and stale events. Removed row clears selection. |
| SidebarTiling, settled | Move or resize | Coalesce moves and snapping. A newer layout supersedes pending work. |
| SheetCoordinator, empty | Settings or New Terminal prepares asynchronously | Preparing → opened only while nothing else was asked for or chosen. Asking for another form cancels preparation. |
| `NameModel`, asked | Confirm, cancel, another row, or its target goes | Confirm → the pane closes on the row before it, then the name is carried out. Cancel → closes there. Another row or a target that went → closed, nothing carried out. |
| PaneCoordinator, a draft or list | Prepare, choose, discard, submit or its project or record goes | Prepared → draft with a row, shown only if nothing was chosen since it was asked for. Choosing another row hides the pane and keeps every draft. Discard asks when something was typed. Submitting holds the draft until success, which removes it, or an error, which it shows. An orphaned draft goes without asking. A list is one of each kind, without a row. Settings is one of them, opened once its saved connections are read: clean ↔ differs from what is saved. Differing gives it a row, makes Cancel and ⌘W ask and Escape leave it open; closed without Save, the sidebar’s size and the agents’ picks go back. Backpack Mode is another, kept while it connects behind another row: closed by hand it cancels a connect, unless the mode is on; the lid closing, or the mode ending, closes it. Review Decisions is not kept: left without an answer, whichever way, it is dismissed; answered, withdrawn or replaced, it closes and the answer stands. |
| CreationModel, editing | Valid step advances | Task or review details → agent → prompt → creating. Failure returns an editable error. Recovery can switch folder, rebase or initialize then resubmit under the same busy guard. |
| SignalModel, editing | Name → Start → agents → prompt → Done | Validate previous steps before advancing. Schedule skips query preview. Submission holds starting until success or error. QueryWriterRunner checks generated queries and can return a failed check for one revision. |
| LatestTask / DebouncedSearch / catalogues | New query or agent while waiting or loading | Supersede previous work. Only current results may populate matches, models or completions. A missing remembered model requires resolution. |
| IntegrationSettingsModel / IntegrationCredentialState | Read, edit or test settings | Missing, unavailable, invalid, legacy or mismatched credentials cannot supply a ready configuration. A test goes from running to connected or failed. Editing invalidates prior test results. |
| HarnessSettingsModel | Probe, install or test per agent | notChecked → missing, current, outdated, invalidOwned, foreign, unreadable or resourceUnavailable. Snapshot health is ready, warning or unavailable. Model selection and delivery readiness are distinct checks. |
| AgentProcess, spawned | Child runs, deadline expires or caller cancels | Reap and drain output. Termination targets its process group. Deadline and ordinary termination have different outcomes. |
| SSHTunnels / TunnelReading, off or failed | Start | Connecting waits for prior run to end and optional secret. Authentication → on. Start failure or unrequested exit → failed with reason. No automatic reconnect. |
| Connecting or on | Stop, remove or quit | Off immediately, previous process may still be stopping. Run identity rejects stale callbacks. Record live groups for verified cleanup after crash. |
| UpdateController, idle | Check and accept available version | Busy through checking, offering, downloading, staging and installing. Current, refusal or failure releases busy. Successful handoff stays busy even if quit is cancelled. Next launch consumes result. |

## Backpack Mode

`BackpackMode.state` alone cannot distinguish safe off from restoration
pending. The persisted `engaged` marker records the outstanding obligation.
`BackpackController` serializes blocking work and owns the retry timer.

| Current | Event and guard | Next and invariant |
| --- | --- | --- |
| Off, missing setup | Set Up | Check sleep rule then location. A configured hotspot is also required. Never remove the rule while engaged. |
| Off | Connect while free | Save hotspot and optional password. Keychain refusal → keychainRefused. Otherwise busy, turningOn, joining. Missing setup or low battery refuses. |
| Joining | Hotspot absent | notInRange → joining after 5, 10, 20, then repeated 30 seconds. Cancel or a closed window ends retries. A visible network that refuses joins gives failed. |
| Joined | keepingAwake | Write marker before disabling sleep. Success → safe and on. Failure restores prior marker. Quit closes the commit gate even during a join. |
| On | Check every five seconds | Track joined or disconnected. Rejoin using active password, backoff from end of failed attempts. Successful join resets it. |
| On | Manual off, battery at or below 10% on battery, or agentsStop idle for 120 seconds | Turn off. Open lid or work refreshes grace. Manual off returns to preferred Wi-Fi. Cancel undoes a network change attributable to the attempt. |
| Off, engaged | Restore failed or marker found at startup | Retry until sleep restoration succeeds, then clear marker. Failed startup restore starts polling. Failed reconnect cannot erase this obligation. |
| Automatic end with lid shut | Restore immediate or eventually successful | If still shut, ask for sleep once. If open, rejoin preferred network. A new successful connect supersedes the pending request. Shutdown cancels checks and attempts restoration. |
