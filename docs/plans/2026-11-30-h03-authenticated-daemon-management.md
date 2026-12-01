# H03 — authenticate daemon management and protect terminal targets

## Goal

Address H03 from the AiTerm v2.5.0 security audit. An ordinary local client, including one running
under the same user account, must not acquire the app's management authority by connecting to the
helper's socket. The app must authenticate the helper on the connection that carries its commands.
Destructive terminal operations must also establish that their current targets belong to AiTerm.
App-owned task, terminal and Operator lifecycles, diagnostics and compatible Signal behavior must
continue to work.

This public plan records affected components, protections and synthetic regression checks only.
Sensitive audit evidence, exploit transcripts, local identifiers and assessment details stay in the
private audit report. Do not copy that report into the repository or the review context.

## Approach

The user agreed to a fresh launch credential delivered privately to the supervised helper, checking
the helper on the actual connected socket, limiting diagnostics to `iterm.status` and `usage.get`,
and fresh ownership validation before closing windows or sessions. The existing supervisor's
separate listener probe is readiness evidence; it does not authenticate a subsequent connection.
Keep the current worktree and `feat/h03` branch. The prompt is the work brief; this project has no
tracker and does not use PRs.

Preserve unowned tabs: a task's own window is no exception to the close guard.
Remove/Archive must refuse a whole-window close while any affected
tab or pane is unowned or belongs to another row, with a clear reason and a retry after the person
moves or closes that work. Fully owned windows and single owned-session closes still work.

### Bind management authority to one launch and connection

- Generate a cryptographically random credential for each child launch. Deliver it and the app's
  process identity through a private inherited pipe, explicitly enabled for a supervised launch.
  Bound bootstrap reads and close unused pipe ends. Do not put credentials in arguments,
  environment variables, files, saved workspace state, logs or diagnostic replies. Ordinary
  standalone launches must not accidentally read interactive stdin or enable unrestricted RPC.
- Carry the expected child PID and launch credential from `DaemonSupervisor` through `HelperLink`
  into `DaemonConnection` and `DaemonClient`. Before starting the reader or sending credentials,
  snapshots, cookie answers or other commands, validate the kernel-reported peer PID and user on
  that client's connected descriptor against the current supervised child. Fail closed if identity
  cannot be obtained or differs. Checking another connection to the pathname does not suffice.
- Add a bounded connection-authentication exchange before management bootstrap. The helper validates
  the launch credential using constant-time comparison and checks the connected peer against the
  launching app's identity. Only that connection gains management authority. Self-declared roles,
  knowing a PID, same-user access and a successful handshake on another connection grant nothing.
- Complete authentication before dispatching ordinary concurrent requests or publishing management
  events. Define pipelined and repeated authentication handling so scheduling cannot authorize a
  request received before authentication. An unsuccessful exchange never falls back to management.
- A socket retry to the same live helper authenticates afresh. A helper restart replaces both the
  expected PID and credential, stops the old connection lifetime, and rejects stale callbacks and
  credentials. Cancellation, shutdown and failed bootstrap release the sockets and pipe handles.
  Missing launch authority never means unrestricted service, including in test constructors.

### Give diagnostics an explicit, small surface

- Treat unauthenticated connections as diagnostic clients. Allow only the documented diagnostic
  operations `iterm.status` and `usage.get`, apart from the authentication exchange itself. Both
  answer from held state; neither needs a fresh iTerm read or a configuration change.
- Default every other registered method to management-only, including future methods. In particular,
  a snapshot can configure readers, and listing sessions or reading terminal input is not part of
  the diagnostic grant. Keep authorization at the dispatcher, before invoking a handler.
- Send management broadcasts only to authenticated management connections. Diagnostics must not
  receive cookie requests, Operator requests or the workspace/session event stream. Continue to
  track all accepted sockets for stop/drain cleanup, but count authenticated app connections for
  the idle watchdog, cookie wait and Operator availability. A diagnostic connection must not keep
  an abandoned helper alive or make an absent app appear available.
- Preserve successful diagnostic response shapes and `ctl` error/exit behavior. Explain that `ctl`
  is diagnostic; do not provide an option that reads or reuses the app's management credential.
  A standalone helper without launch authority remains diagnostic-only.
- External skills lose direct `sessions.list` / `tab.create` access under this deliberate grant.
  There is no workflow exception or credential-sharing mechanism. The psg 0.16.1 review script
  catches an unavailable/refused tab path and runs its reviewer as a child process instead; these
  runs create no reviewer tabs or marks. Existing keyed tabs retain their helper semantics, and
  app-owned Signal worker operations retain management access. Update the older helper plans with
  a supersession note rather than leaving their direct-socket instructions apparently current.

### Check the real target before a destructive terminal effect

- Put ownership validation next to the iTerm effect, with a typed refusal propagated through
  `Service` and the delivery adapter. A handler-level authentication check does not establish that
  a supplied window/session ID is a safe target. The SDK adapter must not force-close an arbitrary
  ID merely because it exists. Carry the expected task/terminal owner from the app's lifecycle
  caller through each destructive request and compare it with the freshly read owner, so a reused
  window ID now belonging to another row also refuses the close. This owner is a constraint on an
  already authenticated app request, never a substitute for authenticating its connection.
- Make `window.close` accept the complete window set for one teardown and its expected owner.
  Task Remove/Archive, Signal archive and missing-checkout cleanup submit that set once, not one
  close request per window. Single-window callers submit a one-window set. Within one bounded
  transaction, validate every live target and every affected session before issuing any close,
  then send one explicit-ID batch close for the validated live windows. A single ownership refusal
  leaves every target open, including a fully owned window earlier in the set. Already-gone targets
  remain idempotent; if all are gone, no close RPC is needed. This is a guarantee against partial
  effects from an ownership refusal, not rollback of an iTerm failure after a validated batch close
  has begun. Ambiguous execution failures still require a fresh snapshot and existing reconciliation.
- Pin the request shape: `window.close` takes exactly one of `windowId` (one string) or `windowIds`
  (a nonempty array of distinct strings), plus `owner`. All singleton sets, including task teardown,
  retain the existing `windowId` spelling; multi-window teardown uses `windowIds`. The owner object
  contains either `taskId`, or the terminal's `projectId` and `terminalId`, never both owner kinds.
  Empty teardown sets issue no request. `session.closeIdle` also gains this `owner` constraint while
  retaining `sessionId`, `ownership` and `conversation`. Both sides and `RecordingDaemon` use this
  same normalization. Successful reply shapes stay unchanged. Existing singleton request
  assertions, including the Signal journey's `windowId` filter, keep their meaning and spelling;
  multi-window assertions deliberately change to one batch and the complete target set.
- Inspect a fresh iTerm hierarchy and raw ownership variables, including ordinary, floating and
  minimized panes. Do not use the registry's inherited or remembered window ownership as proof:
  it can assign a moved tab's tag to unrelated siblings. A whole-window close requires a nonempty,
  consistent AiTerm owner across the sessions it would close; missing, conflicting, mixed or
  unreadable ownership refuses the operation. A tagged tab in an otherwise unrelated window does
  not authorize closing that window. The untagged startup window's cosmetic treatment grants no
  destructive authority.
- Reconcile app teardown with this stricter policy. Remove/Archive and Remove Terminal must keep
  the row, its window association and any checkout when the helper refuses ownership, and explain
  that the window contains unowned or other work which must be moved or closed first. Treat this
  as a specific target refusal, not an unknown internal failure or an already-gone target. Remove
  the task-own-window exemption in `holdsOtherWork`; the app's available session information may
  reject early, but only the helper's fresh raw check authorizes the close. Observation/adoption
  through `windowPlan` remains allowed and does not grant permission to close unowned siblings.
  Window-level inherited associations must follow the currently tagged sessions in each snapshot.
  Once the tagged visitor leaves, clear its task/project/terminal association from the former
  window: do not keep that unrelated window in a teardown set or give new tabs a departed owner.
  If the app clears the association while awaiting the batch, an ownership refusal restores the
  original association, not the last attempted target; do not overwrite a successor lifecycle.
  Test both a plain tab joining a task window and a tagged tab moving into a plain window, including
  when the latter has already been adopted as the row's current window.
- Automatic cleanup of a missing checkout must settle an ownership refusal in a clear blocked
  state with the row and live terminal retained. Do not leave it indefinitely at Closing or repeat
  the same refused destructive request on every poll. Reconsider after relevant session/window
  changes or an explicit retry. This refusal bookkeeping is transient and changes no saved format.
  Apply that same settled reason and recovery when the app's early `holdsOtherWork` check already
  detects the conflict, even though no helper request/refusal occurs. A visible plain tab in the
  task's own window must not leave automatic cleanup waiting silently at Worktree missing.
  Defer `forgetDeletedCheckout` and row removal until the complete window set has passed ownership
  checks and closed, so refusal does not first discard checkout bookkeeping. Keep temporary close
  failures retryable as today; distinguish those from a settled ownership refusal.
- Validate and close within a short, bounded iTerm SDK transaction, using the same refreshed target,
  so membership cannot change between validation and the destructive call. Build any SDK App object
  before entering it. Within the transaction use only list-sessions, raw variable reads and the
  explicit-ID force-close RPC; do not call `_app()`, construct an App, request broadcast domains,
  use tmux RPCs or wait for notifications. Serialize this boundary against overlapping bridge work;
  do not hold it over polling, process-table resolution, publication, delivery delays or awaited
  application callbacks. A single-session close runs one synchronous pure delivery-state recheck
  after its ownership read, immediately before the effect. A validation/transaction/read failure
  refuses the close. A target already gone retains
  the existing not-found/idempotent-close behavior. The SDK fake must reject setup/forbidden calls
  inside a transaction, and verify that exit/cleanup also occurs after a refusal or timeout.
- For `session.closeIdle`, establish fresh ownership of that session, then retain the existing
  conversation, process, ownership-generation, turn and input checks. Close only the addressed
  session; sibling sessions remain. Revalidate after intervening waits. Preserve the existing
  delivery/refusal result contract for Signal callers.
- Require management authority for every mutation path, including `tab.create`, delivery/command
  typing, frame/focus changes, titles, appearance and ownership-generation changes. Add fresh
  destructive ownership checks only to `window.close` and `session.closeIdle`. Preserve the existing
  rules and cached lookup behavior for non-destructive operations on adopted windows; do not add a
  hierarchy refresh to clicks or tiling. Keep the trusted creation/tagging path and creation retry
  behavior working. An ownership read failure must never permit a destructive action, and a
  post-creation failure must not make a retry open a duplicate.

The ownership rules deliberately refuse an unsafe whole-window close rather than widening a
window's authority from one tagged tab. Tests must cover ordinary app-created/tagged tabs and
restored tagged windows so this protection does not silently disable normal lifecycle operations.
No saved workspace format, UI design tokens, Signal tool schema, prompt or persistence format
changes are planned. Hook HTTP authentication and other audit findings are separate work.

Session ownership variables remain association metadata, not an independent authentication
credential. H03 authenticates management callers and checks current target association; it does
not establish a new trust anchor against forged terminal ownership metadata. Record any supporting
security evidence or residual-risk assessment only in the private audit report. Do not silently add
window-scoped ownership markers or assume their persistence across iTerm restoration; that would
need a separately agreed migration/restoration policy.

## Files and component protections

| Action and affected component | Expected protection / purpose | Regression check |
| --- | --- | --- |
| Modify `daemon/aitermd/sessions.py` and `daemon/tests/test_rpc_auth.py` | Rebuild inherited associations from current raw ownership anchors, so recovery after a tab leaves is real. | A tagged task visiting a plain window then returning no longer includes that window in teardown; a terminal visitor leaving a task window clears its inherited terminal/project, and later Cmd+T receives only the current owner. Owned close then succeeds and the unrelated window survives. |
| Modify `app/Sources/AiTermCore/Daemon/DaemonSupervisor.swift` | Fresh per-child launch authority delivered through a private pipe; restart/stop owns its lifetime. | Supervised disposable child receives bootstrap privately; relaunch changes authority; malformed bootstrap and shutdown clean up. |
| Modify `app/Sources/AiTerm/HelperLink.swift` and `DaemonConnection.swift` | Propagate current child identity, authenticate before snapshot/attach, replace stale retry lifetimes on restart. | Wrong helper never attaches or receives a snapshot/cookie; same-child reconnect and new-child restart both recover. |
| Modify `app/Sources/AiTermCore/Daemon/DaemonClient.swift` and `SocketProbe.swift`; add a small peer-identity helper here if needed | Validate the peer on the descriptor carrying management traffic; bounded authentication before requests/events. | Real disposable socket accepts the expected child and rejects a different child at the same path; no pre-authentication management bytes. |
| Modify `daemon/aitermd/__main__.py` and `rpc_server.py`; add `daemon/aitermd/rpc_auth.py` | Read private launch bootstrap; bind authentication and method grants to each connection; isolate broadcasts and app availability. | Same-user ordinary process cannot dispatch management, observe management events or keep the helper alive; diagnostics still answer. |
| Modify `daemon/aitermd/service.py`; review `windows.py` without expanding its non-destructive ownership policy | Explicit operation grants and destructive-target validation at the owning boundary. | Every management method is denied before its handler for a diagnostic client, including configuration-changing snapshots; owned/adopted focus, tiling and tab creation keep their existing behavior. |
| Modify `daemon/aitermd/iterm_bridge.py`, `iterm_port.py` and `delivery.py` | Fresh raw target ownership, complete-set validation before a batch window close, existing close-idle checks preserved. | Unowned, mixed-owner, moved, unreadable and stale targets survive; a bad second window leaves the owned first one open; owned batch closes work; close-idle preserves siblings. |
| Modify `app/Sources/AiTermCore/Daemon/DaemonCommands.swift`, `DaemonTypes.swift`, `app/Sources/AiTerm/TaskTeardown.swift` and `TerminalActions.swift`; update destructive callers in `TaskLauncher.swift`, `MessagingChecks.swift`, `Operators/OperatorChat.swift` and `Operators/SignalWorkerIO.swift` | Pass the expected row owner; turn ownership denial into an actionable refusal before any row/checkout deletion; settle automatic cleanup safely. | An unowned tab blocks Remove, Archive and Remove Terminal, preserves the row/window/files, and explains recovery; wrong-row/reused IDs cannot close another row's window; missing-checkout cleanup does not loop or stay at Closing. |
| Review `app/Sources/AiTermCore/Daemon/AppState+WindowPlan.swift` without changing observation/adoption | A row's adopted window is not a destructive authority grant. | A tagged tab dragged into a plain window can still be observed/focused, but its unowned siblings prevent teardown even after adoption. |
| Modify `app/Sources/AiTermCore/Daemon/DaemonProtocol.swift`, `daemon/aitermd/protocol.py` and `daemon/tests/test_wire_contract.py` | Name deliberate transport authentication/errors in both languages; retain existing successful management payloads. | Python/Swift wire parity, authentication failures and unchanged existing Signal contracts. |
| Modify `app/Tests/AiTermCoreTests/DaemonClientTests.swift`, `DaemonSupervisorTests.swift`, `app/Tests/AiTermTests/DaemonConnectionTests.swift` and `app/Tests/AiTermTestSupport/PythonSocketServer.swift`; run existing `HelperLinkTests.swift` | Exercise production Swift wiring against real local sockets and disposable processes. | FD-bound identity, private bootstrap, reconnect, restart, cancellation and credential-free failure reporting. |
| Modify `daemon/tests/test_rpc_server.py`, `test_main.py`, `test_service.py`, `test_iterm_bridge.py`, `test_delivery.py`, `test_delivery_service.py`, `test_operator_surface.py`, `test_terminal_look.py`, `conftest.py` and `fake_iterm.py`; create `daemon/tests/test_rpc_auth.py` | Authenticated fixtures plus explicit untrusted clients; realistic current ownership and transaction ordering. | Behavioral denial and success matrix below, without an unrestricted test-only server mode; existing raw-socket management fixtures explicitly authenticate. |
| Modify `daemon/tools/delivery_check.py`, `compat_capture.py` and `daemon/tests/integration/test_live_iterm.py` | Keep optional direct-SDK tools compatible with the guarded close interface, using an explicit owner on the windows they create. | Fake delivery-tool tests still clean up only their own windows; live checks remain opt-in and are not run for H03. |
| Modify `app/Tests/AiTermCoreTests/WireContractTests.swift` | Keep its exhaustive method/error handling aligned with the deliberate transport addition. | New authentication frames decode while existing successful replies and Signal contracts retain their shapes. |
| Modify `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` | Reuse the removal fixture to draw the new settled ownership-refusal copy without changing UI components or tokens. | Inspect the existing removal snapshot before/after and the additional ownership-refusal snapshot. |
| Modify `app/Tests/AiTermTests/RemoveTaskTests.swift`, `CheckoutCleanupTests.swift` and `RecordingDaemon.swift`; create `app/Tests/AiTermTests/TerminalOwnershipTests.swift` for otherwise uncovered owner/refusal journeys; run existing `ArchiveTests.swift`, `RowWindowsTests.swift` and `app/Tests/AiTermCoreTests/DaemonTypesTests.swift` | State the deliberate plain-tab policy change and exercise its app-level effects with an explicitly refusing daemon. | Existing plain-tab-close expectations become preservation/refusal checks; multi-window teardowns issue one batch; fully owned task/terminal operations still work; UI reasons and automatic-cleanup state are verified beside existing retry tests. |
| Review request consumers in `app/Tests/AiTermTests/ControllerRaceTests.swift`, `HarnessMessagingTests.swift` and `Operators/SignalJourneyTests.swift` | Singleton closes retain `windowId`; batch recording does not weaken existing race or Signal assertions. | Existing singleton assertions stay unchanged; any multi-window assertion changes only its explicit request shape/count, with the original behavioral guarantee retained. No Signal golden changes. |
| Modify `docs/daemon-protocol.md`, `docs/architecture.md`, `docs/operators.md`, `docs/windows.md` and `daemon/README.md`; add supersession notes to the workflow-agnostic-workers, own-task-review-helpers and reviewer-marks-on-the-row plans | Document launch/connection authority, diagnostic grants, external workflow compatibility impact and the unowned-tab protection. | Documentation matches production registration and tested behavior; direct external `tab.create` is explicitly unavailable, the installed psg fallback is identified, and no sensitive audit evidence is included. |

Any wire fixture changes are limited to deliberately added authentication/target-refusal error
coverage and its manifest. Destructive request parameters deliberately gain the expected owner;
window-close requests carry a complete window set. Keep successful existing event/reply shapes.
Do not regenerate existing Signal prompt, tools or
saved-state goldens to make the change pass. Authenticate the wire test's app client explicitly.
Update test routing only if a new cross-target reader needs it.

## Proof

All new runtime proof uses fake iTerm2, synthetic identifiers, temporary homes, ephemeral hook ports
and disposable Unix sockets/processes. Never launch the installed app, contact its socket/port,
obtain a real iTerm cookie, open a real terminal, or run live agent/compatibility checks.

1. **Ordinary local client cannot mutate a window.** Start the production RPC/service composition
   with `FakeIterm`, an app-owned target and an unrelated target. A separate same-user process with
   no launch authority attempts all management methods, including window create/close/placement,
   tab creation, delivery, ownership changes, cookie provision and Operator registration/reply.
   Assert authorization errors and unchanged fake state/effect records, including configuration,
   ownership generations and pending Operator/cookie state. Test absent, incorrect and stale
   credentials; authority on connection A never authorizes B. Add an unclassified registered
   method and prove it is management-only by default. Exercise a pipelined authentication attempt.
2. **The management peer is the supervised helper.** Through Swift's real client, replace the
   listener between readiness and connection with another disposable process. The client must
   reject the actual peer before sending launch credentials, a snapshot or cookie material. The
   expected child succeeds; identity lookup failure fails closed. Authenticate a same-child
   reconnect and a new-child restart, and prove the old identity/credential cannot be reused.
3. **An unrelated window survives.** Even over an authenticated management connection, attempt to
   close an unowned window or session. Repeat with a mixed-owner window, a moved tagged session
   beside an untagged session, floating/minimized foreign panes, a reused window ID carrying a
   different row owner, stale cached tags and failed/incomplete ownership reads. Assert the
   unrelated sessions, frames
   and text remain unchanged, and no SDK force-close was issued. Non-destructive mutation denial
   is proved for diagnostic clients in Proof 1; authenticated focus/tiling retain their current
   adopted-window rules. Adapter fakes prove that fresh
   validation and close share the transaction and that a membership change is seen or excluded
   before the close. Missing targets retain their existing safe result. Controller tests cover a
   plain tab in the task's own window and a tagged tab moved into a plain window which the row has
   adopted: Remove/Archive refuse, retain the row/window/checkout and show the recovery reason.
   Cover terminal removal and an automatic missing-checkout cleanup refusal too; repeated identical
   polls issue no repeated close and do not leave Closing stuck. A relevant topology change or
   explicit retry can proceed once the remaining target is wholly owned. Simulate a helper refusal
   even when the app's inherited session view appeared wholly owned, so app-side checks cannot
   substitute for the authoritative check. Include a task whose original window is fully owned and
   whose second window contains a dragged task tab plus a raw unowned tab masked by registry
   inheritance. Remove, Archive/Signal archive and missing-checkout cleanup must validate both in
   one request, issue zero close effects, retain the original window/row and any existing checkout,
   and leave checkout bookkeeping untouched. Test the successful owned multi-window batch and a
   set with an already-gone window too. In `CheckoutCleanupTests`, keep temporary execution failure
   retry and already-closed success beside the new settled ownership-refusal/recovery check. Add
   the visible-plain-tab early-check case next to its existing dragged-window wait: there is no RPC,
   the same actionable blocked reason appears, no Closing state is left behind, and topology change
   or explicit retry recovers once the conflict is resolved.
4. **Owned lifecycles still work.** Authenticate, bootstrap, answer a fake cookie request, create
   task/project-terminal windows and extra tabs, retry creation, adopt restored tagged windows,
   receive events, focus/place/update titles and close an owned window. Exercise close-idle with
   the real delivery rules: valid conversation/generation closes only its target; stale generation,
   changed process/conversation, active turn and unsent input refuse it. Include a helper restart
   with existing tagged terminals and an Operator request/reply round trip.
5. **Diagnostics stay useful and cannot impersonate the app.** `ctl` still returns the documented
   status and usage payloads and useful denial exit status. It receives no management broadcasts,
   cannot alter the Claude directory through a snapshot, and does not extend app availability,
   cookie-wait accounting or idle-watchdog life. Verify both role cleanup and slow-client/stop
   cleanup, concurrent replies, frame limits and the authenticated snapshot/event barrier.
6. **Signals remain compatible.** Run the Python wire/Operator/delivery suites and Swift
   `WireContractTests`, `SignalSavedFormatTests`, `SignalOperatorContractTests`, `SignalJourneyTests`,
   `SignalWorkerIOTests`, `SignalFreshSessionTests` and `SignalOperatorLifetimeTests`. Existing
   contracts stay unchanged; wake delivery, takeover, worker replacement, archive/removal and
   Operator handover retain their behavior. Add focused behavioral coverage only for a changed
   boundary, rather than duplicating the established Signal contracts.

During implementation, add a failing behavioral check before each new protection. Iterate with
the affected Python tests from `daemon/` and Swift suites through `scripts/test.sh swift -- --filter`
with the relevant suite. Finish with `scripts/test.sh daemon` (pytest, mypy, ruff) and the affected
`scripts/test.sh` gate. Before merging, use the project's recent-full-proof check or run plain
`scripts/test.sh all` on a clean tree as `docs/workflow/project.md` requires. Start long queued runs
in the background and inspect only this task's result. The planning-only commit runs the normal
gate; it does not claim these implementation proofs already passed.
If the changed refusal/status copy affects rendered content, generate and inspect the relevant
before/after test-host snapshots as `docs/workflow/verify.md` requires, using scratch state and no
installed-app launch.

## To-dos

- [x] Pin the app's management descriptor to the current supervised child and replace stale
  connection lifetimes on restart; prove wrong-peer refusal before a snapshot or cookie is sent,
  plus normal same-child reconnect. This slice changes no terminal-target policy.
- [x] Deliver private per-child bootstrap and authenticate each management connection on both
  sides; enforce the diagnostic allowlist before privileged dispatch from the first enforcing
  slice. Prove successful authenticated bootstrap and rejected ordinary/stale clients together.
- [x] Isolate the authenticated app's event and availability lifetime: management-only broadcasts,
  app counting, idle cleanup, cookie and Operator forwarding. Prove diagnostic requests remain
  useful without impersonating an attached app.
- [x] Prove terminal ownership through the adapter: fresh raw owner checks and transactional
  destructive calls constrained to the expected row owner, complete-set validation before any
  batch window close, unrelated/mixed/moved-window refusal and successful owned window/session
  lifecycle operations with existing delivery safeguards.
- [x] Reconcile app teardown with the unowned-tab policy: actionable typed refusal, retained
  row/window/files, no own-window exception, and automatic-cleanup recovery without repeated closes
  or a stuck Closing state. Prove ordinary owned Remove/Archive/Remove Terminal still succeed.
- [x] Complete Signal/wire and lifecycle regressions, document the tested boundary, run the gate
  and record only sanitized proof summaries publicly; retain sensitive evidence privately.

## Plan review

The user selected Claude (claude-opus-5-5, high) for the independent read-only challenge.

- Round 1 raised two Important and four Minor findings. The non-destructive scope expansion, SDK
  transaction primitives, omitted test files and overlapping to-dos have been corrected. The
  limitation of ownership association metadata is stated above; detailed evidence stays private.
- The user resolved the existing untagged-tab policy in favor of preservation: refuse the
  whole-window close, reconcile app teardown/error states and tests, and do not introduce a window
  provenance mechanism. Observation/adoption stays compatible; it grants no destructive exception.
- Round 2 settled all earlier Important findings, and raised one Important multi-window partial
  close and one Minor omitted cleanup test file. The plan now requires complete-set validation
  before a single batch window close, preserves the original association/bookkeeping on ownership
  refusal, and adds `CheckoutCleanupTests` with the multi-window and retry distinctions.
- Round 3 settled all earlier Important findings. Its two new Minor clarifications have been
  applied: exact singleton/batch request parameters and test consumers, plus the same explicit
  blocked reason/recovery for an app-side early ownership check. No Critical or Important finding
  remains. The ownership-association trust limitation is the one listed Minor; its scope is stated
  above. No reviewer failed. Implementation began after the user's explicit approval.

## Implementation proof

- `scripts/test.sh` exited 0 on the implementation: 1,788 Python tests passed, one opt-in live
  iTerm test skipped; strict mypy passed for 98 source files and ruff passed. Swift passed 135 UI,
  1,437 app, 1,594 Core and two Signal snapshot tests. The guard self-tests' expected known issues
  were reported; there were no unexpected failures.
- A separate same-user process used real synthetic target IDs and well-formed mutations against
  the production service. Every management method returned `unauthorized`; fake windows, frames,
  sessions, text, titles, configuration and ownership generations stayed unchanged. Status and
  usage still answered, without management events or app-availability credit.
- Native disposable-socket checks rejected a substituted listener before sending any bytes,
  snapshot or cookie. The private-pipe child check confirmed no credential in arguments or the
  environment, and fresh authority on relaunch. Reconnect and expired-launch checks passed.
- Fresh SDK hierarchy checks covered split, floating and minimized foreign panes. A refused later
  window left the earlier owned window open; the safe complete set subsequently closed in one
  batch, leaving an unrelated window intact. Owned-session close preserved plain siblings.
  Read failure, transaction timeout/cleanup and overlapping mutation checks passed. Takeover,
  conversation change, resumed work, typing and process replacement during ownership reads all
  prevented idle-session close using the existing delivery refusal codes.
- App tests retained the original row/window and checkout on Remove/Archive and terminal-owner
  refusal. Missing-checkout refusal preserved git bookkeeping, settled with an actionable reason,
  avoided repeated close attempts and recovered after a relevant target change.
- Fake-service/disposable-socket checks also moved a task visitor back from a plain window and a
  terminal visitor back from a task window. Their former windows lost the inherited associations;
  owned teardown then succeeded while unrelated work survived, and a later Cmd+T inherited only
  the current task owner. Both regressions failed before rebuilding the association maps.
- The installed psg 0.16.1 review fallback was checked in isolation with a synthetic denied
  transport. It selected a child-process review without accessing a live socket. Direct external
  helper-tab creation and the marks those tabs would produce are deliberately unavailable.
- The socket fixture's authentication wait belongs to its stopped child process, as its later
  request loop does; it has no separate three-second host-scheduling deadline. Production
  authentication deadlines remain in place. The older-helper check passed alone and in the gate.
- The existing removal fixture was pixel-identical before/after in RGB. The added ownership-refusal
  fixture was generated and visually inspected. Existing wire event/reply fixtures and Signal
  prompt, tool and saved-format goldens were not regenerated; only deliberate transport/error
  fixtures and the manifest were added.
- All runtime proofs used fake iTerm2 and disposable test state, sockets and processes. The
  installed app, real terminal sessions and live agent checks were not run. Task-owned processes
  stopped after verification. Sensitive assessment evidence remains outside this public plan.
