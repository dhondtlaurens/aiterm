# H04: authenticate decisions referred to the user

Status: implemented with the selected native picker and full-width action details (option A).
Independent implementation review is complete; findings are fixed or settled by verified
pushback. The change remains uncommitted. Detailed review and audit evidence stay private.

## Goal

Fix H04 from the AiTerm v2.5.0 security audit in the Operator's user-decision boundary:
`QuestionRounds`, `SignalShellGate`, and the `resolve_question` tool handler, including
`answer_worker` and Operator-decided `finish_stage(done)`.

An action referred to the user requires an independently authenticated user decision about
that exact pending action under current authority. An agent's statement that the user answered
is insufficient. A genuine approval authorizes at most one effect. Ordinary chat questions,
withdrawals, and tool retry results remain usable.

This public plan records affected components, expected protection, and synthetic regression
checks only. Sensitive evidence, reproduction details, and audit artifacts stay in the private
audit report; do not copy them into this repository or reviewer context.

## Approach

Use a dedicated native confirmation presentation behind the app-owned native presenter boundary
(`OperatorDecisionPanelPresenter`). The
user sees the exact action and proposed answer in AiTerm and explicitly confirms or declines
it. Only the native interaction can authenticate that decision; no MCP
argument, recorded answer, question key, model verdict about user intent, transcript quotation,
or persisted legacy answer can stand in for that interaction.

The protected boundary is between agent-supplied content/requests and the app's native user
interaction. As documented for AiTerm's cooperative guards, this is not an operating-system
sandbox against another same-user process with independently granted control of the desktop
or application files. Native confirmation does not establish physical-input provenance, and
the implementation must not claim that it does or invent event filtering to imply it. Such
desktop-control rights remain a separate trust boundary; this fix proves that agent-supplied
statements and tool requests alone cannot authenticate a decision.

`resolve_question` continues recording an answer or withdrawal for ordinary chat bookkeeping.
Recording an answer does not authenticate approval. The privileged consumers independently
require a decision for an app-owned pending action. Keep ordinary questions from being promoted
into permissions merely because their answer resembles an affirmative decision or their key
resembles another question's key.

Introduce one small owner for native user confirmation, pending-action binding, and one-use
consumption, shared by shell, worker-answer, and completion flows. Its trusted confirmation
result is created by the native callback, never decoded from an agent call. Coalesce or refuse
concurrent attempts for the same pending decision and preserve the existing task-effect claims.
An answer recorded in chat can be shown as a proposed decision, with its source described
honestly; the app must not claim it already verified who wrote that answer.

Do not wait for user input inside a daemon/tool request. Save the pending decision and return
promptly: a shell retry is denied while confirmation is outstanding, and worker/completion
calls return pending without an effect. The app-owned presentation runs separately; its
callback can make a one-use, in-memory confirmation available, but cannot execute the
action. A later request revalidates and consumes it before acting. Repeated pending calls
reuse the same decision and do not open duplicate presentations. Pending results must not
become terminal ledger entries that prevent a later legitimate retry, and an earlier
uncertain ledger entry must not hide a still-pending decision. Keep native decision waiting
visible even when an agent has recorded a candidate answer; ordinary answered questions
still close normally.

After either native approval or decline, enqueue the existing app-owned `question_waiting`
wake and let the normal idle-chat delivery and global `run_status` acknowledgement handle it.
Include outstanding native decisions and unconsumed confirmations in `operatorHasWork`, even
for a taskless shell question whose chat answer was already recorded. A declined/withdrawn
decision remains reportable until the Operator reads its outcome; it is not an endless source
of wakes. Global and task-specific status expose the decision identity, exact candidate action,
current state, and retry instructions without exposing a mintable approval token. Tool and
brief instructions explain pending, native decision availability, and the later matching retry.

There is no arbitrary wall-clock expiry while the same pending action and authority remain
valid: a queued wake or a busy Operator must not discard a real approval. A confirmation ends
on one-use consumption, withdrawal/decline, bound action or authority invalidation, or process
restart. Invalidation clears the available confirmation, reports that a fresh native decision
is needed, and never automatically reopens a declined presentation. Retain the actual pending
obligation through chat bookkeeping and retirement checks until it is settled or invalidated.

At the daemon's private shell-gate transport, inability to obtain a valid app decision denies:
timeouts, no app connection, malformed input or replies, and app errors never become an
unchecked allow. This deliberately tightens transport-failure behavior for the Operator's
gate so an outstanding referral stays protected even when the app or helper reconnects.
The integrated shell-review policy denies failed or unclear review. Only an explicitly saved
Oracle-off choice permits an unchecked non-referred action. Do not lengthen request deadlines
to accommodate user input.

Use the per-user private helper client for the Operator's command `PreToolUse` hook, with
immutable generation credentials and `onFailure: "block"`, so an unreachable or unverified
helper, a hook timeout, a non-success response or invalid output blocks the tool call. The official [Claude Code hooks reference](https://code.claude.com/docs/en/hooks#block-the-action-when-a-hook-fails)
documents this field for shell hooks from v2.1.295. Require that support for Operator startup;
an unsupported CLI cannot launch this gate with weaker semantics. Keep the existing hard
denials as an additional backstop. Verify emitted gate settings and launch compatibility,
including the helper-unreachable case, independently of the daemon's refusal policy.
Close and revoke a legacy generation before checking its replacement CLI; cleanup must work
with unknown/unsupported/missing CLI versions, while paused, or with no remaining work and an
obsolete unread wake. Never send new wakes to an unproven legacy generation. Pause still prevents automatic
reopening, and unrelated tabs or unsent input retain their existing safe-close protection.

Apply the support check in the app's `OperatorChat` launch/adoption path, using
`OperatorPorts.installedVersions` and its launch-only `operatorVersion` port backed by the
same `AgentVersions` reader, read off the main actor. An absent,
unparseable, or unsupported version refuses launch/adoption with an actionable session issue.
Give an explicit Operator retry/fresh launch a focused version-reader path that rechecks a
previously failed read even when the executable's file stamps have not changed. Ordinary
status polling keeps the existing cache; a transient login-shell failure must not make the
Operator unusable until the binary changes or the app restarts. Prove a failed read followed
by a successful explicit retry with identical executable stamps can launch safely.
Require evidence that an adopted live generation was launched with the current security
settings and brief; rewriting files or finding an existing window is insufficient evidence.
Record the launch-policy revision only for a newly launched generation with those settings.
The update script marks pre-fix generations for renewal. The first run of this build uses the
saved close/revoke/reopen lifecycle before considering the Operator ready; it must not adopt a
pre-upgrade window as a protected generation. If safe closure or revocation cannot complete,
refuse readiness and retain the renewal obligation. Keep outstanding task referrals, invalidate
old confirmations, and require a fresh native decision under the new authority. Prove ordinary
restarts may adopt a generation whose actual launch is known to satisfy the current policy,
while old or unknown-policy generations cannot skip renewal or the version check.

Bind confirmation to the question and pending-action identity, Operator id and generation,
current conversation/session, and relevant current configuration and standing instructions.
For a task, also bind its signal, stage, ownership, and applicable worker identity. Revalidate
after every suspension and immediately before consuming or acting. A pause, replacement,
withdrawal, changed proposal, changed configuration, or loss of authority invalidates the
confirmation. Cancellation, missing confirmation, and persistence failure grant nothing.
Use the existing settings revision and an equivalent invalidation revision for other relevant
authority changes, so changing and restoring a setting or pausing and resuming cannot revive
an in-flight confirmation merely because its final values compare equal.

Referral is app-owned state distinct from chat-question state and a proposed answer. For shell
commands it covers the exact command and directory under the current Operator authority;
for workers it covers the current task/stage/ownership and full worker-question binding;
for completion it covers the current task/stage/ownership and Operator-decided Done obligation.
Changing a proposed worker reply or completion evidence invalidates its confirmation but does
not return the same referred obligation to the Oracle. Within these scopes, an agent-recorded
decline, withdrawal, replacement `ask_you`, new tool key, or question pruning cannot clear the
referral or consult the Oracle again. A native decline closes the attempt; an agent retry
cannot reopen its presentation automatically. The user may explicitly reopen it in AiTerm.
Withdrawal closes the question and cancels its presentation/confirmation without consent;
a later attempt asks afresh within the existing referral rather than using the withdrawn
question or falling back to the Oracle. A genuine consumed decision settles only its bound
attempt; any subsequent attempt in the same scope needs a fresh native decision. A scope ends
when its real pending action/authority ceases, not when agent text claims it has ended. Authority
renewal invalidates old decisions; do not silently downgrade an unchanged outstanding task
obligation to an Oracle decision during renewal.

Persist one-use consumption before a consequential effect. A duplicate tool key may return its
previous result but cannot repeat the effect; a fresh key cannot reuse the same decision.
Recovery from an interrupted or ambiguous effect requires inspection and a fresh decision
rather than reusing the consumed one. Native confirmation results are not reusable across a
restart. An explicitly declined or withdrawn decision cannot become consent.

Reuse existing dark native controls in a dedicated nonmodal decision panel with a scrollable
complete action display, keeping Pause and withdrawal accessible. Do not overload the generic
short `AlertPrompt.detail` or use an app-blocking `runModal` for these decisions. Keep the safe
choice on Return and Escape and require an explicit affirmative action. Map that exact action
to approval; `AlertAnswer.confirmed` currently means the first/default button and cannot be
used to interpret a safe default as approval.

Add a user-only **Review Decisions…** command to the OPERATOR heading's existing context menu.
It opens the decision panel's list of current pending, dismissed, and explicitly declined
obligations, including taskless shell decisions. The list identifies each actual action and
lets the user select and reopen its current confirmation. It is not an Operator tool, and
adding it does not replace the ordinary row action that opens the chat. Keep it available
while paused for inspecting or dismissing decisions; approvals cannot be consumed while paused.

The safe default **Not Now**, Escape, and the panel close button dismiss the presentation
without an answer, approval, or withdrawal. The obligation remains pending and discoverable
through Review Decisions…; agent retries do not repeatedly reopen the panel. **Decline** is an
explicit separate user action that closes the attempt under the referral rules above.
**Approve Once** is the explicit affirmative action. On restart, restore the decision list
and waiting indication/notification for current pending obligations, with no available native
confirmation and no automatically reopened panel. The user reopens the panel and confirms
the revalidated current action. Preserve explicit decline until the user chooses to reconsider
or the bound obligation actually ends; a dismissal never turns into a decline or permission.

Display the full command and directory from the actual `GateRequest`; the worker's current
question from `ports.question` with its exact proposed reply; or the saved stage's configured
Done criteria with the exact pending completion evidence. Revalidate those sources against
the bound snapshot. Label agent-authored question text, evidence, and Oracle rationale as
source material rather than verified facts; agent framing cannot replace the actual action
or current worker question. Do not silently shorten the material being approved; refuse
confirmation if it cannot be presented faithfully. The design-system proposal must show
long scrollable content, the nonmodal behavior, source labels, and safe keyboard handling,
using synthetic examples only. It also shows the Review Decisions… entry, its decision list,
Not Now/Escape/close behavior, explicit decline/reconsideration, and restart recovery. Show its
options before changing visual Swift, as the UI spec requires.

The saved pending-action/consumption representation changes the workspace format. Add an update
script at the version of the release that ships this fix, register it, and document the update.
Convert legacy records conservatively: retain ordinary questions and history, preserve
withdrawals, and never turn a previously recorded answer into authenticated approval. Keep the
decoder limited to the new format; coordinate the script's exact release version with the
other work shipping in that release.

## Components, expected protection, and regression checks

| Component | Expected protection | Regression check |
| --- | --- | --- |
| `SignalOperatorToolHandler+Calls.swift`: `resolve_question` | Agent-supplied answer text records chat state without minting user approval; withdrawal stays idempotent and grants nothing. | Call the real handler with synthetic answer text and no native affirmative response. Subsequent protected actions have no effect. Resolve and withdraw ordinary questions successfully. |
| `SignalShellGate.swift` | A user-referred command needs confirmation for its exact command, directory, pending question, and current Operator authority. An existing user referral cannot fall through to a fresh Oracle/offline decision to bypass the pending user decision. | A recorded affirmative answer alone stays denied; independently confirmed approval allows the exact command once. A different command or directory, replay, withdrawal, hard denial, and changed generation cannot use it. |
| `QuestionRounds.swift`: worker answers | The human-answer path requires native confirmation of the exact reply for the current task/stage/ownership/session/conversation/tab/question fingerprint and consumes it once. | No delivery from answer text alone. A confirmed reply produces one delivery; changed reply or worker binding, a new key, concurrent calls, withdrawal, or restart cannot repeat it. |
| `QuestionRounds.swift` and `SignalOperatorToolHandler+Calls.swift`: stage completion | Completion approval binds the actual pending completion, its exact evidence and current Done configuration, plus task and Operator authority. A general resolved question cannot finish a stage. | No completion from an agent-recorded affirmative answer alone. A genuine decision finishes once; different evidence, unrelated questions, changed stage/ownership/configuration, decline, or replay cannot finish it. Merge-when-ready continues to require its existing independent checks. |
| Shared native confirmation owner and saved question/decision state | Only an explicit native affirmative response authenticates a decision, and consumption is durable before effects. | Hold confirmation open, then withdraw/pause/replace authority or change the action and release it: no effect. Inject save failure and interrupt after consumption: no replay. Inspect the native adapter's button wiring and full displayed action. Replacing the selected action or authority closes its actual panel; only explicit reopening can confirm the new content. |
| Native decision text and exact payload binding | Code fields escape every non-ASCII character; all other fields escape hidden/control or right-to-left text. Approval binds the original UTF-8 bytes. | Check readable ordinary text, visible escaped fields, reordered text on every line, original-byte delivery, and rejection of canonically equivalent but byte-different action or authority replacements. |
| `daemon/aitermd/operator_mcp.py`: private gate and forwarded requests | User waiting never occupies a daemon request; an invalid, missing, or timed-out gate decision denies. | Leave native confirmation open beyond both request deadlines: gate stays denied, worker delivery and completion stay pending, and no effect occurs from the native callback. Simulate disconnect, timeout, malformed response, and late reply; none grants gate permission. |
| Referral lifecycle across all three consumers | Agent-written declines, withdrawals, replacement questions, and changed evidence cannot reset a pending user-only decision to the Oracle. | For each consumer, record a decline or withdraw, then retry with a fresh key: no Oracle consult and no effect. Include native decline, question pruning, and authority renewal; only a fresh native decision or the actual end of the bound obligation changes the outcome. |
| Operator wake, status, and launch hook | A native decision reaches the Operator through a fixed app-owned wake and honest status; the CLI blocks if the helper cannot be reached. | For every consumer, run native decision → wake delivery → global status read → matching retry → exactly one effect. Include taskless shell questions with recorded chat answers, a busy chat, decline, restart/invalidation, dismissal after an acknowledged wake (including declined decisions), emitted `onFailure` settings, and refusal to start an unsupported CLI. |

Existing Oracle-approved flows, plain shell reads and shell hard denials retain their rules.
The integrated gate denies unavailable/unclear review and only treats a saved Oracle-off choice
as unchecked execution. The protection here
applies once the action has been referred to the user.

## Files

- Modify `docs/design/design-system.html`: the user selected local proposal A; after implementation,
  remove that proposal, retain the empty Proposals tab, and sync Components to inspected native captures.
- Create `app/Sources/AiTerm/Operators/OperatorDecisionText.swift` for lossless visible escaping,
  and `OperatorDecisionTextTests.swift` for readable text, controls, hidden characters and literal escapes.
- Create `app/Sources/AiTerm/Operators/OperatorUserDecisions.swift` for the shared native
  confirmation and consumption owner; keep decision rules separate from presentation.
- Modify `app/Sources/AiTerm/Operators/QuestionRounds.swift` for worker/completion pending
  actions, exact bindings, and authenticated one-use consumption.
- Modify `app/Sources/AiTerm/Operators/SignalShellGate.swift` for exact command confirmation,
  authority rechecks, and durable one-use handling.
- Modify `app/Sources/AiTerm/Operators/SignalOperatorToolHandler+Calls.swift` and, where needed,
  `SignalOperatorToolHandler.swift` for honest resolution semantics and guarded consumption;
  modify `ToolCall.swift` so refusal messages survive the gate's localized-error adapter.
- Modify `app/Sources/AiTerm/Operators/OperatorPorts.swift`, `SignalOperatorController.swift`,
  to wire the trusted native interaction and test seam;
  create `app/Sources/AiTerm/Views/OperatorDecisionPanel.swift` for the nonmodal, scrollable
  confirmation presentation, reusing existing controls.
- Modify `daemon/aitermd/operator_mcp.py` for gate transport refusal and extend
  `daemon/tests/test_operator_surface.py` and `test_operator_session.py`
  for request deadlines, late replies, disconnects, and token revocation. Keep protocol shapes
  stable; deliberately update the former gate-transport fail-open expectations without
  regenerating unrelated contract goldens. Update timeout/backstop comments in `daemon/aitermd/delivery.py`,
  `OperatorTiming.swift` and `ShellGate+Denials.swift` to match denial.
- Create `app/Sources/AiTermCore/Operators/Signals/OperatorUserDecision.swift` for saved referral state, without receipts.
- Modify `app/Sources/AiTermCore/Operators/Signals/OperatorSession.swift` and its question
  lifecycle helpers in `AppState+Signals.swift` for explicit pending decisions, consumption,
  withdrawal, retention, and invalidation on authority changes; adjust
  `app/Sources/AiTerm/Operators/OperatorSessionKeeper.swift` where generation changes invalidate
  pending decisions.
- Modify `app/Sources/AiTermCore/Operators/Signals/OperatorDigest.swift` and the existing question
  notification projection as needed so a candidate chat answer does not hide a native decision
  still waiting on the user; derive sidebar waiting state from the same lifecycle rule.
- Modify `app/Sources/AiTerm/Operators/OperatorWaker.swift` and controller callback wiring as
  needed to announce native decisions through the existing fixed `question_waiting` event;
  extend `AppState+Signals.swift` workload and retirement rules to keep taskless pending and
  available decisions alive. Add controller/journey tests for the full wake/status/retry cycle.
- Modify `app/Sources/AiTermCore/Operators/Signals/OperatorLaunch.swift` gate settings,
  launch-support checks, and brief; extend `SignalOperatorLaunchTests.swift` for fail-closed
  shell-hook settings and required CLI support. Retain protocol shapes and the wake-event set.
- Modify `app/Sources/AiTerm/Operators/OperatorChat.swift` and the existing keeper/controller
  wiring for actual CLI-version checks, launch-policy evidence, and mandatory renewal of
  pre-upgrade/unknown-policy generations. Use the existing
  `app/Sources/AiTermCore/Agents/AgentVersions.swift` reader through `OperatorPorts`; change the
  reader with a focused retry path for cached failures and extend `AgentVersionsTests.swift`. Extend
  fresh-session/lifetime tests for legacy-window refusal, unknown-version failure, and a
  successful explicit retry after a transient version-read failure.
- Modify `app/Sources/AiTerm/Views/SidebarHeadings.swift` and
  `app/Sources/AiTerm/AppController+Operators.swift` for the user-only Review Decisions… entry;
  wire it to the native decision list and add heading-command/controller tests. Keep ordinary
  chat opening behavior intact.
- Create `Update3_0_0.swift`, its update tests and `docs/release-notes/2026-12-authenticated-user-decisions.md`;
  modify `app/Sources/AiTermCore/Updates/UpdateScripts.swift` and current-format fixtures as
  required by the intentional format change. Deliberately record the current
  `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/state.json` with a pending
  decision, a consumed record, and current launch-policy state; document the intentional
  scenario/format change and exact recording command in its `PROVENANCE.md` alongside the
  separately updated tool/brief provenance. Do not regenerate unrelated fixtures.
- Extend `SignalShellGateTests.swift`, `SignalQuestionRoundsTests.swift`,
  `SignalToolHandlerTests.swift`, `SignalOperatorDoneTests.swift`, `SignalFreshSessionTests.swift`,
  `SignalSavedFormatTests.swift`, and `AlertPromptTests.swift`; create
  `OperatorUserDecisionsTests.swift` and `OperatorUserDecisionJourneyTests.swift`; extend `SignalSessionKeeperTests.swift` for shell-scope termination and task-decline retention; extend `RowAccessibilityTests.swift` for the actual heading command. Update shared fakes only where needed.
- Create `app/Sources/AiTerm/Snapshots/OperatorDecisionSnapshots.swift` and register its native captures in `Snapshots.swift`. Sync the implemented component inventory in `app/Sources/AiTermUI/README.md` and the local design reference; the selected local route does not publish remotely.
- Modify `docs/operators.md` and `docs/architecture.md` to explain the user confirmation boundary;
  modify `daemon/aitermd/signal_tools.json` descriptions to explain candidate answers, pending
  native confirmation, and the wake/status/retry flow. Deliberately edit the matching current
  `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/tools.json` and `brief.md` bytes
  with their sources and record this intentional behavior change in that folder's
  `PROVENANCE.md`. Preserve unchanged tool names/arguments, wire shapes, historical fixtures,
  and unrelated Signal goldens; never blanket-regenerate contracts to fit incidental changes.

## Proof

Start with failing synthetic regressions through the real tool handler and each consumer,
including spies for command permission, worker delivery, and stage transitions. Tests must
distinguish agent answer recording from the native user's explicit response: an unset or
unavailable confirmation port refuses by default. The positive tests use the shared native
adapter seam, rather than manufacturing an authenticated flag directly on a saved question.

Cover exact action/evidence binding, current authority before and after confirmation, explicit
decline, withdrawal during confirmation, duplicate and fresh keys, concurrent attempts, failed
save, and reload after consumption. Prove ordinary task and taskless chat questions still
resolve, retry, and withdraw; Oracle-approved paths still work without native confirmation.
Prove legacy saved answers gain no approval during migration and consumed decisions stay spent
after reloading the current format.

Use controlled clocks/deadlines rather than real-time waits for the daemon regressions. Keep
the native confirmation outstanding beyond the gate and forwarded-tool deadlines and show
that each request already returned a safe response, with no late effect. The native callback
alone grants no command permission, delivers no reply, and finishes no stage. Only a later
authorized request can consume its matching one-use confirmation. Also exercise the actual
gate timeout/error policy through the daemon route, including app absence and malformed or
late replies, rather than proving only the Swift consumer.

Exercise referral retention separately from approval parsing: declines, withdrawals, changed
completion evidence, replacement `ask_you`, and bounded question-history pruning cannot make
the Oracle available again for the same referred obligation. Verify pause/resume and settings
change/restore during confirmation invalidate it. Test long action content and misleading
agent question text against the actual action/worker/Done sources shown in the native panel.

For each consumer, drive the native callback through the real controller's wake path with
recorded daemon delivery, read global status, then issue the instructed matching retry and
observe exactly one protected effect. Include a taskless shell decision after its chat question
was resolved, an Operator that stays busy beyond a request deadline, user decline, and a
confirmation invalidated before the wake is consumed. Advance the clock without other changes
and prove the approval remains usable once. Assert the emitted hook has `onFailure: "block"`
and the startup check refuses a CLI without that feature; test hook transport failures against
the documented supported hook contract and daemon failures against the actual daemon route.
An optional real-CLI compatibility probe remains opt-in under the repository's live-test rules.

For each consumer, dismiss with Not Now, Escape, and the close button, reopen through the
actual heading command, and complete the native decision/wake/retry cycle once. Cover explicit
decline followed by user-only reconsideration and restart with a restored pending obligation
but no available approval. Agent retries may report pending or declined, and cannot reopen
the panel or make an effect. Prove the pre-upgrade live window is not reused, unknown or older
CLI versions refuse readiness, a failed close/revoke retains mandatory renewal, and a known
current-policy generation remains adoptable on a normal restart.

Run focused suites through `scripts/test.sh swift -- --filter <Suite>` while implementing,
then the repository gate `scripts/test.sh` before committing. Include Signal journey and
contract coverage selected by the gate. Build and inspect before/after native confirmation
captures without launching or replacing the maintainer's app; verify safe keyboard behavior
and faithful action display in `AlertPromptTests`. Any live check belongs to the maintainer and
is optional, not a substitute for the isolated regression checks.

## To-dos

- [x] Agree the native confirmation approach and challenge this plan independently; triage every finding.
- [x] Propose the nonmodal, scrollable native confirmation presentation using the established
  design-system workflow, including source labels, safe default behavior, the user-only reopen
  surface, and dismissal/decline/restart states. Local options A/B have been captured and
  inspected at 560 × 560 pt; the user selected A. The implemented native panel has been captured and inspected.
- [x] Add the shared decision owner, saved representation, migration, and native adapter with
  focused tests proving the source of authority and durable one-use consumption. Include
  Review Decisions…, dismissal/reopen/restart handling, the native-decision wake, status,
  and taskless workload retention in this foundation before any consumer depends on it;
  document the deliberate current-workspace fixture update and its provenance.
- [x] Wire shell decisions end to end; prove answer text alone cannot allow a referred command,
  a genuine approval permits the exact command once, and the daemon's transport failures deny
  without keeping a request open for user input. Include the CLI's fail-closed hook, version
  checks and retry of a failed version read, and mandatory renewal of pre-fix Operator windows
  in this slice. Prove native decision → wake/status → matching retry, dismissal/reopen,
  interrupted renewal, and exactly one effect before moving to the next consumer.
- [x] Wire worker answers end to end; prove exact reply/question binding, race invalidation,
  and one delivery across retries and recovery, including native decision/wake/status/retry
  and dismissal/reopen paths using the working shared foundation.
- [x] Wire stage completion end to end; prove exact evidence/current authority binding and
  one transition while retaining merge-when-ready checks, including the complete native
  decision/wake/status/retry and dismissal/reopen paths. Update the tool/brief instructions
  and deliberate current-contract provenance alongside each consumer's behavior change.
- [x] Exercise ordinary chat resolution, withdrawal, authority renewal, migration and restart;
  prove referral retention and nonblocking deadline behavior for every consumer; inspect native
  presentation, update public behavior docs, and run the gate.

## Independent challenge

Claude · claude-opus-5-5 · high completed four read-only rounds, with the fourth authorized by
the user after the skill's three-round checkpoint. All Critical and Important findings were
settled by the fourth pass, including request deadlines, referral lifetime, wake/retry
integration, upgrade-safe launch adoption, and user-only reopening/recovery. The app/desktop
trust boundary was clarified and the reviewer's request for physical-input authentication was
pushed back with repository evidence; Claude accepted that scope.

The fourth round's two Minor findings were fixed in this plan: explicit Operator retries
recheck a failed cached version read, and the shared wake/reopen foundation precedes consumer
wiring. These minor clarifications were triaged without another review round. No open findings
remain. Review output and per-finding triage stay outside the public repository. Implementation
proof is recorded below; this challenge concerned the agreed plan.


## Final behavior and proof

- `OperatorUserDecisions` owns all three native referrals independently of chat bookkeeping.
  Synthetic regressions exercise the real resolve-question handler, shell gate, worker answer
  and completion consumers. An agent-reported affirmative answer grants nothing. A native
  approval binds the original UTF-8 action bytes and current authority, and permits one effect.
  Consumption is saved before the effect; save failure, replay, changed proposal/authority,
  withdrawal, pause and restart cannot reuse it.
- Controller journeys cover shell, worker answer and completion with native approval and
  decline, a busy Operator, fixed wake delivery, global status and matching retry. Worker
  delivery retains the original payload bytes. Taskless pending decisions remain work after
  ordinary chat questions are answered. Native callbacks themselves perform no command,
  delivery or stage transition. Dismissal after an acknowledged wake sends no new wake and
  invalidates the old presentation callback; an existing unused receipt remains valid once.
- Declines remain closed through agent withdrawal and authority refresh for the same task
  obligation; only explicit native reconsideration may approve. Shell referrals end after
  their generation's token is successfully revoked, while current task referrals and declines
  survive renewal. Graceful shutdown drops volatile capabilities and restores usable pending
  decisions without approval. The actual-panel regression verifies that replacing its selected
  proposal or authority closes the panel, rejects the old callback, and requires user reopening
  before approving the new content.
- Code fields escape every non-ASCII character. Other fields escape hidden/control characters,
  unusual whitespace and text with right-to-left shaping, checked on every line with CoreText.
  Marked escaped fields are ASCII-only, preserve LF line breaks and double literal backslashes.
  Regressions cover six right-to-left scripts on first and later lines, readable ordinary
  Latin/CJK prose, literal escapes and exact original-byte delivery. Ordinary chat is unchanged.
- `Update3_0_0` is the saved-format update, with the dated release note for the required CLI
  upgrade under the major-release rule. Upgrade tests cover conservative legacy referral
  retention, closed legacy gate history, mandatory close/revoke/reopen, unknown/unsupported
  CLI refusal, known launch evidence and explicit retry after a transient version-read failure. Legacy close/revoke
  precedes replacement CLI validation, including missing/unsupported CLI and paused cases; a
  paused Operator remains paused and creates no replacement. Empty legacy chats retire despite
  obsolete unread wakes; unproven generations receive no new wakes. Refusals identify launch/version
  requirements rather than falsely reporting pause.
  Current state/tool/brief fixtures were deliberately updated with provenance; historical
  fixtures and unrelated contracts remain unchanged.
- Hosted native captures for command, long reply, completion, paused, declined, stale-decline,
  escaped text and a right-to-left label were inspected. The label's before/after captures in
  `build/snapshots-rtl-before/` and `build/snapshots-rtl-after/` show its original order through
  visible escapes; the details and safe footer fit. The ordinary command capture in
  `build/snapshots-round4-shell/` is RGB pixel-identical to the previous inspected ordinary
  capture. Native keyboard checks prove Return/Escape/close dismiss safely. The local design
  Components reference mirrors the implemented states; Proposals is empty.
- Repository gate: `scripts/test.sh` passed on 2026-12-01 with 1,841 daemon tests (one skipped),
  135 UI tests, 1,504 app tests, 1,616 Core tests and two hosted Signal snapshot checks. The
  existing known issues remain one in app and three in Core. No new failures were observed.
  No live AiTerm launch, iTerm integration or Operator CLI compatibility probe was run.
