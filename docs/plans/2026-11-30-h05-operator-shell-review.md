# H05: require a shell decision when the Oracle is unavailable

## Goal

Fix H05 from the AiTerm v2.5.0 security audit in the Operator shell authorization path:
`SignalShellGate` in the app, `OperatorRoute.gate` in `daemon/aitermd/operator_mcp.py`, and the
private HTTP hook configuration produced by `OperatorLaunch`.
When a configured reviewer cannot judge a command, the pending command must remain blocked or
await an explicit user decision. Loss of the reviewer, malformed data and elapsed time are never
permission. Preserve verified ordinary reads, hard denials and revocation.

This public plan records the affected component, expected protection and regression checks only.
Sensitive evidence, reproduction records and audit details stay in the private audit report.

## Approach

The person agreed to preserve the explicit Oracle-off choice: while the Operator remains current
and running, switching the Oracle off in Settings continues to allow otherwise eligible commands
with the existing `unchecked: the Oracle is off` reason. An unexpected outage does not select this
policy. Existing unanswered gate questions still block, and hard denials still take precedence.
Saving Settings while the Oracle toggle visibly shows Off counts as this choice, including when
the person changed only their model or standing instructions and left that toggle as shown. State
this in the Operator documentation and cover it in the explicit-off regression check. The never-saved default that disables
the Oracle when Codex is absent, or an unreadable saved profile that falls back to that default,
does not: those shell calls defer until a reviewer is configured or the person saves the off
choice. Determine this locally from `OperatorProfileStore.saved`, without changing the saved
profile or workspace format, and leave the other Oracle uses' default behavior intact.

Keep the current allow/deny gate reply shape and the existing user-question flow. Deferring means
returning a real denial for this invocation, explaining that the check could not finish and that a
fresh check is needed after recovery. It does not enqueue or execute a command automatically.
Failure and unclear review results do not create approval records or consume a user's answer.
The Oracle's request for the person continues to create an exact-command-and-directory question,
whose affirmative answer can allow that command once after it is saved.

### App decisions

1. Validate the Operator session, generation, pause/cancellation state and workspace availability
   before any route can allow. Reject malformed or empty command/directory arguments.
2. Keep hard denials ahead of all approvals, followed by verified reads and their existing rewrites.
   Keep the read classifier and hard-denial policy unchanged.
3. Preserve exact, persisted, one-use user decisions, unresolved questions and withdrawal behavior.
   A question awaiting the person is not bypassed by turning the Oracle off or losing the reviewer.
4. Consult the Oracle for the remaining commands. Revalidate authority after the await. A current
   agreement allows, a worker critique redirects, and a call for the person uses the existing
   question flow. Failed, timed-out, empty or unclear reviews defer with denial. A discarded review
   due to settings or lifecycle changes also denies and asks for a fresh check.
5. Apply the saved-off distinction in the shell consult's controller wiring. Treat a missing
   controller as retry, and rely on validation before and after the consult to deny stopped,
   paused, revoked or cancelled shell requests. Keep `OracleConsult`'s shared stopped/off behavior
   and its other callers unchanged; no new shared outcome is needed.

### Daemon decisions and recovery

The daemon relays a valid app decision, including read rewrites and the explicitly off policy. It
does not infer Oracle settings or grant permission when the app cannot answer. Missing app,
forwarding failure, app error, gate timeout, invalid JSON/body or an unreadable app answer each
return HTTP 200 with a valid PreToolUse `deny` decision and an actionable reason. They never return
an unchecked allow or an input rewrite. Validate the body and reply before using their fields,
including nonempty command and directory, decision membership, and reason/rewrite types.
At the private gate boundary also convert unexpected ordinary exceptions from forwarding,
validation or reply construction into a generic denial; log diagnostics privately. Do not let a
route exception escape into the HTTP server's generic 500 response. Do not alter the ordinary MCP
tool route's error contract or swallow process cancellation/shutdown as an approval.

Missing or revoked tokens deny before forwarding. Recheck the token's owner/generation after
waiting, including error and timeout paths, so an approval from an old session cannot escape
revocation. Keep pending request cleanup and unique request IDs: a timed-out request's late reply
is dropped, even while a fresh request is waiting. Recovery requires a fresh request, current
authority and a new valid app decision; it does not replay a failed check as permission or clear a
question awaiting the person.

Keep the existing deadlines: Oracle 180 seconds, daemon gate 200 seconds, Claude HTTP hook
240 seconds. The inner review normally finishes before the daemon must return a decision and the
daemon normally answers before the hook expires. Update the comments that currently describe
unchecked execution on timeout. Do not lengthen deadlines as a substitute for denial.

### Installed hook boundary

Configure the Operator's existing HTTP PreToolUse hook with `onFailure: "block"`. Claude's
[hook reference](https://code.claude.com/docs/en/hooks#block-the-action-when-a-hook-fails)
documents blocking for connection failure, non-2xx HTTP status, timeout and invalid JSON/schema
output with this setting, from Claude Code 2.1.295. This covers daemon downtime and unexpected
HTTP failures outside the route's own denial response. Preserve the existing hook, token, endpoint,
read rewrite behavior and timeout, without adding a separate hook executable or widening tool
permissions. Update the launch comments that currently describe failed hooks as bypasses.

Use the existing `AgentVersions` reader through an isolated Operator launch port, and
`ReleaseVersion`'s major/minor/patch parsing and ordering, to refuse an Operator launch when Claude is older than
2.1.295 or its version cannot be established. Do not reuse `DeliveryCheck.covers`, which checks
only major/minor. Test the patch-level boundary;
the major/minor label in `compat/verified.json` alone is not sufficient. Read the version off the
main actor and preserve session authority checks around preparation. A failed capability check
must not register a new token or launch an unprotected chat. Leave worker and ordinary task
launches unchanged.

A failed `AgentVersions` lookup is currently cached until an executable changes. Give the
Operator launch check an explicit way to retry an unavailable result on its next normal launch
attempt, even with unchanged executable stamps. Keep successful caching and ordinary status /
Messaging Checks reads unchanged; do not make those hot paths spawn repeated login shells.
Report refusal through the existing session-issue path, distinguishing an unsupported version
(update Claude Code to 2.1.295 or later) from an unreadable version (the version could not be read;
retry opening the Operator). Prove an initial failed lookup followed by a successful retry can
open the chat without restarting AiTerm or replacing the CLI binary.

Fresh and resumed Operator launches must get the protected hook configuration. Keep existing
chat adoption, retirement and renewal behavior unchanged. **Activation limit:** a pre-change
Operator process that remains open across the update can retain its old hook. It remains exposed
to daemon-unreachable and hook-level failure until it is restarted or the existing normal renewal
or retirement path replaces it. The updated app/daemon decisions protect calls that reach them,
but do not remove that residual risk. Document that a pre-change Operator chat must be restarted
before relying on the complete H05 protection: close the Operator chat's iTerm window, then
choose its Operator row to reopen it (a later wake can also reopen it). Put these concrete steps
and the minimum CLI requirement in a release note for the version shipping this fix, as well as
the Operator documentation. Do not claim writing a new settings file proves
the old process loaded it, rely on hot reload, promise conversation preservation during renewal,
or add policy-driven chat-lifecycle machinery in this change.

No saved workspace format, tool catalogue, role prompt, Signal golden, visual component or live
application change is needed. Tests use synthetic commands and existing isolated fixtures.

## Files

| Action | File | Purpose |
| --- | --- | --- |
| Modify | `app/Sources/AiTerm/Operators/SignalShellGate.swift` | Defer failed/unclear review results while preserving the ordered read, denial and person-decision paths. |
| Modify | `app/Sources/AiTerm/Operators/SignalOperatorController.swift` | Distinguish saved explicit off from default/unreadable off in shell consult wiring; preserve real gate replies for missing, stopped or stale authority without changing shared Oracle outcomes. |
| Modify | `daemon/aitermd/operator_mcp.py` | Replace unavailable/invalid-input and invalid-reply permission fallbacks with explicit hook denials; retain token and reply isolation. |
| Modify | `app/Sources/AiTermCore/Operators/Signals/OperatorLaunch.swift` | Add failure blocking to the existing HTTP hook and update both the allowed-Bash policy comment and the shell-denial backstop comment. |
| Modify | `app/Sources/AiTermCore/Operators/ShellGate+Denials.swift` | Update the matching backstop comment: protection during failure is now provided by the installed hook; explicit-off still does not override hard denials. |
| Modify | `app/Sources/AiTerm/Operators/OperatorChat.swift` | Verify the required Claude capability before launching or registering new authority, through the launch-version retry port and `ReleaseVersion`. Leave chat lifecycle unchanged. |
| Modify | `app/Sources/AiTermCore/Agents/AgentVersions.swift`, `app/Sources/AiTerm/Operators/OperatorPorts.swift` | Provide an explicit retry of unavailable version reads for the launch guard while retaining normal caching and existing status/Messaging Checks behavior. |
| Modify | `app/Sources/AiTermCore/Operators/OperatorTiming.swift`, `daemon/aitermd/delivery.py` | Describe the unchanged gate timeout as a deadline that denies an unanswered invocation. |
| Modify | `app/Tests/AiTermTests/Operators/SignalShellGateTests.swift` | Prove app-side outage, pending-question, recovery and authority behavior. |
| Modify | `app/Tests/AiTermTests/Operators/SignalControllerTests.swift` | Cover saved explicit off versus default/unreadable off and prove the controller sends a real denial for unavailable/stopped/stale shell review. |
| Modify | `app/Tests/AiTermCoreTests/Operators/SignalOperatorLaunchTests.swift` | Check the emitted protected hook for fresh and resumed preparation, with capability/launch integration covered in the controller suite. Change only the deliberate generated-settings expectation, not Signal contract goldens. |
| Modify | `app/Tests/AiTermCoreTests/Operators/AgentVersionsTests.swift`, `app/Tests/AiTermTests/Operators/OperatorFakes.swift` | Prove retry after a failed read without changing executable stamps, preserve ordinary cache-count assertions, and supply isolated launch-version results. |
| Modify | `daemon/tests/test_operator_surface.py`, `daemon/tests/test_operator_mcp.py` | Replace the existing fail-open expectations and prove hook denial, late-reply isolation, revocation and recovery. |
| Modify | `docs/operators.md`, `docs/daemon-protocol.md` | Explain explicit off separately from default-off and failure, the protected hook/minimum CLI requirement, the restart requirement for pre-change chats, deferred invocation and retry after recovery. |
| Create | `docs/release-notes/2026-11-operator-shell-review.md` | Carry the concrete close-window / choose-row activation steps and minimum CLI requirement into the release that ships H05, without private evidence. |

Existing `ShellGateTests`, `OracleLaunchTests`, `OperatorTimingTests`,
`SignalOperatorLaunchTests`, `SignalToolHandlerTests`, `SignalAgentChoiceTests`,
`OracleConsultTests`, `OperatorProfileStoreTests`, `SignalQuestionRoundsTests` and
`SignalJourneyTests` provide adjacent checks. Add assertions to an existing owning suite only
where a distinct changed requirement lacks coverage. Do not regenerate contract goldens.

## Proof

| Affected component | Expected protection | Regression check |
| --- | --- | --- |
| `SignalShellGate` / `OracleConsult` | A configured reviewer that fails, times out or gives no valid verdict cannot approve a command. | Parameterize failed and unclear outcomes using `SignalHarness` and `ScriptedOracle`. Assert deny, no approval/consumed consent, then restore a valid review and require a fresh invocation to allow. Exercise actual shell reply parsing and a scripted unanswered runner rather than relying only on a fabricated gate outcome. |
| Explicit off / lifecycle | Only a running Operator with the saved off setting can use the existing unchecked-off path. | Compare saved explicit off (including a model/instructions-only Settings save while the visible toggle is Off), never-saved default with Codex absent, unreadable profile fallback, stopped-before-consult, missing shell consult owner, settings changed during review and stop/cancellation while review is held at a latch. The default/unreadable cases deny unknown commands until explicit save or reviewer configuration; reads still work. Check denial and no stale permission when authority changes during the await. |
| Ordinary reads and hard denials | Reviewer availability does not broaden or disable the verified read policy or unlock forbidden commands. | Retain classifier/denial suites. At the gate prove ordinary reads and a masked-environment rewrite bypass consult, while hard denials hold with Oracle off, during an outage and despite saved user consent. Revoked authority still denies even an ordinary read. |
| User questions | A question still awaiting an answer never turns into consent when review disappears. | Create a question through the existing person outcome, lose reviewer availability, retry the same command and assert it still denies with the same unresolved question. Repeat with explicit off and restored reviewer agreement. Prove a different command or directory cannot consume the answer, an exact affirmative answer permits one invocation, and withdrawal is not consent. |
| `OperatorRoute.gate` | Unavailable or unreadable app responses yield a parseable denial, without rewrites. | Replace existing fail-open HTTP tests for disconnected app, timeout, malformed body, invalid answer and app error. Include invalid raw JSON, empty command/directory, wrong field types, missing/unknown decisions, invalid reason/rewrite values and normalized array replies. Inject an unexpected broadcast/encoding exception and assert a 200 hook denial and pending cleanup. Retain valid allow, deny and rewritten-read cases. |
| Gate request lifetime / revocation | Expiry, recovery and token replacement cannot attach an old approval to a pending command. | Hold a gate request, let a patched short daemon deadline expire, assert deny, start a new request, deliver the old allow and prove the new request remains pending until its own reply. Cover revoke/re-register while waiting followed by allow, failure or timeout, and verify pending cleanup. Exercise app disconnect/reconnect without granting permission during the gap. |
| Installed HTTP hook | In an Operator process launched with the new configuration, failure outside the daemon route blocks instead of falling through the allowed Bash policy. | Update the existing generated-settings test to require `onFailure: "block"` on the Bash HTTP hook for fresh and resumed preparation. Cover 2.1.294 versus 2.1.295, newer, missing and malformed installed-version results through the controller/launch boundary, checking that an unsupported launch registers no new authority and opens no window. Retain existing lifecycle tests and explicitly document the pre-change open-chat activation limit rather than claiming automatic migration. These isolated checks establish the generated contract and launch eligibility; Claude's documented failure handling is the external contract, not a live CLI proof. |
| Version-check recovery | One failed login-shell lookup cannot permanently disable an otherwise supported Operator. | In `AgentVersionsTests`, fail once and then explicitly retry with unchanged executable stamps; require the supported version on retry and unchanged counts for ordinary cached reads. Through the controller boundary require a specific session issue on failed/unsupported lookup, no token/window while refused, and a successful launch after the unreadable-version retry recovers. |
| Timing and controller wiring | Failure behavior stays aligned across the app, daemon and installed hook configuration. | Retain `OperatorTimingTests` and `SignalOperatorLaunchTests` for 180/200/240-second contracts, and use the controller's recorded `operator.reply` to verify gate denials are structured decisions rather than generic tool errors. The installed-hook row covers failure blocking outside these time budgets. |

Use latches/events to control races, bounded waits to detect missing results and patched short
timeouts only where expiry is the behavior under test. Never wait for production deadlines or
launch a real reviewer, iTerm2, the installed app or a live integration to establish this proof.
Assert the permission decision and absence of permission effects, not merely a diagnostic string.
Write and demonstrate the outage, invalid-reply and gate-timeout tests failing before changing
their corresponding app/daemon behavior. Pending-question protection, post-await revocation and
late-reply isolation also guard existing behavior, so those checks need not fail the original.

During implementation, iterate with `scripts/test.sh swift -- --filter <OwningSuite>` and focused
pytest from `daemon/` using its isolated venv. Run `scripts/test.sh daemon` for daemon tests, mypy
and ruff; finish with `scripts/test.sh` from the worktree root. Start long gate runs in the
background, observe their own completion and respect the shared queue. These are planned proofs,
not checks already run in the planning phase.

## To-dos

- [ ] Add failing isolated app regressions, implement denial on unavailable/unclear review and
  distinguish saved explicit off from default/unreadable off in shell wiring. Add pending-question
  and stopped/post-await authority checks in this slice; keep adjacent Oracle uses green.
- [ ] Replace the daemon's fail-open regression expectations and return valid hook denials for
  unavailable, malformed, invalid-response and unexpected-exception paths. Include expiry,
  late-reply isolation, token replacement and recovery checks in this slice; preserve successful
  decisions and rewrites.
- [ ] Add failure blocking to the installed HTTP hook, require its supported Claude version and
  document that pre-change open chats require restart or normal renewal for complete protection.
  Prove fresh/resumed preparation, rejected capability and recovery from an unreadable version
  with isolated launch fixtures and cached-reader tests, leaving
  chat adoption, retirement and renewal behavior unchanged.
- [ ] Update user documentation, activation release note and timeout comments, run focused suites and the affected gate,
  and record only sanitized protection/check results in public artifacts.

## Plan agreement and challenge

The person approved the original approach and explicitly chose to preserve Oracle-off unchecked
execution. Claude's first challenge identified the outer HTTP hook boundary, default-off provenance,
unnecessary shared lifecycle changes, a missing protocol-doc update and unclear regression-test
ordering. The revised proposal covers the outer hook using Claude's documented failure setting,
defines the never-saved case, keeps lifecycle distinctions local to the shell gate, and addresses
the documentation and proof ordering. The second challenge exposed a gap in the proposed automatic
renewal of existing chats. The plan drops that machinery and records the pre-change chat restart
requirement and residual risk until activation; it also clarifies Settings-save consent, uses the
existing patch-version comparator, and updates both backstop comments. The person also approved
protecting the outer hook boundary. The third challenge found only Minor clarifications: retry an
unavailable cached version read with actionable errors, and publish concrete activation steps in
the user documentation and shipping release note. Both are incorporated with owning files and
regression checks. Claude (claude-opus-5-5, high) reviewed three rounds; all findings were triaged
and addressed, and no Critical or Important finding remains. The activation limit for pre-change
open chats is highlighted for the final handoff. No implementation is included in this planning
change.
