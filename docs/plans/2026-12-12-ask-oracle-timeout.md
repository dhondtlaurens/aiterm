# Let an Operator second opinion finish

## Goal

An `ask_oracle` consultation that takes over 30 seconds should deliver its opinion or explain
why it could not answer. If the connection drops, the Operator must be able to recover a
saved outcome using the original key and arguments without spending another consultation.
Keep existing tasks, active workers, review requirements and ownership checks intact.

## Approach

The helper currently stops waiting at 30 seconds while the app awaits `ports.consult` for
a runner with a 180-second budget. A timeout removes the helper's waiting request. It does
not cancel the app's work. The app checks authority after the await and saves an accepted
result before replying. An ownership change during that wait can leave only the original
`uncertain` entry. The app cannot recover an opinion it never accepted.

Give only `ask_oracle` a dedicated 200-second daemon deadline covering forwarding and
waiting. This allows 20 seconds for startup, cleanup, validation and saving around the
runner's budget. Retain the ordinary 30-second limit and the independent 200-second shell
gate. Preserve the timeout error for a genuinely unresponsive app, session revocation,
per-request correlation, cleanup and dropping replies with no waiter. Never resend on timeout.

The private stdio bridge already waits 230 seconds on `/operator`. The outer
[Codex MCP client](https://developers.openai.com/codex/mcp/) defaults to 60 seconds per
tool. Set its server-level `tool_timeout_sec` to 240 seconds on the Operator's private
`aiterm` server for fresh and resumed launches. This leaves room for the bridge to report
failure. The daemon still limits ordinary tools to 30 seconds. Leave startup, workers,
telemetry, global preferences and the shell gate alone. The
[Claude Code stdio defaults](https://code.claude.com/docs/en/env-vars) already cover the
wait. Respect custom environment limits. Existing processes retain their launch settings
until the next normal launch. Do not restart them or edit installed files.

Keep the current Swift consultation and ledger behavior. Within the current session and
retained ledger (seven days, at most 500 entries), a retry uses a fresh transport ID with
the same tool key and exact original arguments, including stage and ownership. It returns
`pending` during the call, then the saved opinion or `ask_you` if accepted. Changed
arguments are refused. A stale claim at completion must still fail and leave `uncertain`.
Inspect the task on uncertainty. Do not mint another key, transfer a prior opinion to a
new claim, or infer approval from a timeout, empty rounds or the absence of a journal entry.
No new retry loop, state format, tool schema, Signal golden, or change to other Oracle uses.

## Files

Create this plan. Modify the following files during implementation.

| File | Change |
| --- | --- |
| `daemon/aitermd/delivery.py` | Declare a named second-opinion deadline independent of the gate. |
| `daemon/aitermd/operator_mcp.py` | Select that deadline for the authenticated `ask_oracle` call through the existing forwarding path. |
| `app/Sources/AiTermCore/Operators/OperatorTiming.swift` | Mirror only the shared second-opinion deadline. Keep all identifiers here independent of the agent. |
| `app/Sources/AiTermCore/Harnesses/CodexHookConfig.swift` | Own the 240-second client limit here and emit it as a TOML integer in the Operator server's launch arguments. |
| `compat/drivers/codex-operator-flags.json` | Match that one intentional launch option in the compatibility driver. |
| `app/Tests/AiTermCoreTests/Operators/OperatorTimingTests.swift` | Pin the timings, compare Swift with Python and check their ordering. |
| `daemon/tests/test_operator_mcp.py` | Exercise slow consultations, concurrent ordinary tools, deadline expiry and late replies. |
| `daemon/tests/test_hook_client.py` | Check the actual stdio bridge wait for `/operator` and single forwarding after a transport failure. |
| `daemon/tests/operator_client_probe.py` | Check the parsed Codex server setting has integer type and value 240 on both generated launches. |
| `app/Tests/AiTermCoreTests/Operators/SignalOperatorLaunchTests.swift` | Cover fresh and resumed Operator launches with and without telemetry. |
| `app/Tests/AiTermTests/Operators/SignalToolHandlerTests.swift` | Hold a scripted consultation across retries and verify durable replay and stale ownership. |
| `docs/operators.md` | Explain the wait, exact-key recovery, limits of recovery and unchanged review obligations. |

## Proof

Use synthetic requests, scratch workspaces and scripted Oracles only. No live calls, real
request keys, app launches, compatibility captures, worker intervention or workspace edits.

1. Reproduce the premature timeout through the authenticated MCP route before the fix.
   Hold the fake app's reply with an event. Shorten the ordinary deadline in the test,
   keep a generous bounded Oracle wait and prove an ordinary call expires while the
   original Oracle call remains pending. Complete a separate `run_status` while it waits.
   Release the reply and verify the original caller gets it exactly once. Independently
   expire the Oracle deadline, deliver the late reply and verify it cannot answer another
   request. Check revocation and cleanup. Avoid production-length sleeps.
2. Verify the generated Codex flags, independent gate and bridge waits, and the existing
   compatibility template comparison. Run the existing private receiver probes for both
   Operators and `AgentBoundaryTests` with its allowlist unchanged. A fast route test
   alone cannot catch a shorter outer client limit.
3. Use a latch around a scripted Oracle through the real handler and `ports.consult`.
   Repeat the same key during the wait. Ignore the first transport result, reload the
   scratch workspace and repeat with a new request ID. Check one consultation, identical
   recovered opinion or timeout referral, refused argument changes and empty second-opinion
   rounds. Change ownership during a separate wait and verify refusal, durable uncertainty
   and no extra consultation. Keep native decision and worker review tests green.
4. Run the focused daemon tests and the Swift timing, launch, compatibility, handler and
   consultation suites via the repository wrappers. Run `env -u AITERM_SESSION_BUNDLE scripts/test.sh`
   from the root before each commit. Follow the project full-suite requirement before merge.

## To-dos

- [ ] Reproduce the 30-second failure at reduced deadlines, add the dedicated route budget
      and prove normal tools, gate checks and request cleanup retain their behavior.
- [ ] Protect the outer client wait on fresh and resumed Codex launches and prove the
      private client settings and compatibility driver agree.
- [ ] Lock down exact-key replay, timeout referrals and stale ownership in handler tests,
      document recovery, and run the affected suites and gate.
