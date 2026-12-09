# Operator: the first message waits for its tools

## Goal

A fresh or resumed Operator chat often answers its first message with "the AiTerm tool server is
still connecting", and the person has to type "try run_status again". Claude Code 2.1.340 submits a
prompt given on its command line before any stdio MCP server has connected, and takes no new turn
when the server arrives; the tools appear only with the next typed message. Every fresh Operator chat
since 8 Dec 2026 started with `pendingMcpServers: ["aiterm"]`. Reproduced outside AiTerm with a
zero-delay stub server under a scratch `CLAUDE_CONFIG_DIR`. Not the cause: the per-generation
`mcp.json` paths (an identical config fails too). `CLAUDE_CODE_MCP_STARTUP_WAIT_MS` has no effect.
Goal: the Operator's first `run_status` works without the person's help.

## Approach

- **No prompt on the command line.** `OperatorLaunch` launches `claude …` without the first message;
  `first-message.md` and `firstMessage` go, and `prepare` removes a stale `first-message.md`.
- **The first message is a wake.** A new wake event, `chat_opened`. After AiTerm launches a fresh
  chat (no conversation to resume), it wakes the Operator with
  `[AiTerm] chat_opened <session id>; call run_status`. A wake already pending wins, as the first
  event always does, and is typed instead: it says "call run_status" too. Like every wake it stays
  unread until a global `run_status` reads it.
- **Wait for the tools.** The helper's `/operator` route broadcasts a new event,
  `operator.connected {operatorId, generation}`, each time a registered client lists its tools. Just
  before AiTerm opens any Operator window (fresh, renewed, or reopened and resumed), the waker notes
  that it waits for that generation's tools. While it waits, it types no wake; the event ends the wait
  and delivers at once. Resumed chats need this too: a wake that reopens a closed chat is typed into a
  just-launched Claude and hits the same race.
- **Fallback.** After 30 s without the event (Claude Code's own MCP startup
  timeout), the wait ends and the wake is typed anyway, so a lost event (a helper restart in those
  seconds) never strands the chat; at worst the Operator says "still connecting" as today. A one-shot
  delivery is scheduled for the deadline rather than waiting for the 60 s tick.
- **First line.** The fixed wake format, `[AiTerm] chat_opened <session id>; call run_status`, typed and
  read once like every other wake.
- **Behaviour notes.** A chat you open while the Operator is paused no longer starts a turn by itself:
  wakes are not typed while paused, so its first `run_status` comes when you resume, or when you type.
  If AiTerm quits between the launch and the first wake, that chat waits for its next wake; covering it
  would need a saved-workspace format change, not worth it.
- **Unchanged.** The brief: its sentence "The first message only asks for run_status" stays true, so
  the Signal contract goldens are untouched. `compat/launch.json` records the launch words without the
  message and does not change.

## Files

- Modify `app/Sources/AiTermCore/Operators/Signals/OperatorLaunch.swift`: `command` and `prepare`
  drop the first message; `prepare` deletes a stale `first-message.md`.
- Modify `app/Sources/AiTermCore/Operators/OperatorWakeEvent.swift`: `chatOpened = "chat_opened"`.
- Modify `app/Sources/AiTermCore/Operators/OperatorTiming.swift`: the 30 s tools-connect wait.
- Modify `daemon/aitermd/delivery.py` (`WAKE_EVENTS`) and `daemon/tests/wire/manifest.json`:
  `chat_opened`, a deliberate additive contract change.
- Modify `daemon/aitermd/protocol.py` and `daemon/aitermd/operator_mcp.py`: the `operator.connected`
  event, broadcast after a `tools/list` from a registered token.
- Modify `daemon/aitermd/mcp.py`: `serve` takes an optional `listed` callback, run once a tools/list is
  answered, so the route needs no second parse of the message.
- Create `daemon/tests/wire/event.operator.connected.json` and list it in the manifest.
- Modify `app/Sources/AiTermCore/Daemon/DaemonProtocol.swift`, `DaemonTypes.swift`,
  `DaemonClient.swift`: decode `operatorConnected`.
- Modify `app/Sources/AiTerm/Operators/OperatorWaker.swift`: the tools wait (launched, connected,
  deadline) and the delivery guard.
- Modify `app/Sources/AiTerm/Operators/OperatorChat.swift`: report each launch (generation, fresh or
  resumed) through its ports, before `createTaskWindow`.
- Modify `app/Sources/AiTerm/Operators/SignalOperatorController.swift`: wire the launch report into
  the waker, handle `.operatorConnected`, wake `chat_opened` after a fresh launch.
- Modify `app/Sources/AiTerm/RowWindows.swift`, `app/Sources/AiTerm/LiveSessions.swift`: their
  exhaustive `DaemonEvent` switches.
- Modify `docs/operators.md`: the paused and residual notes, and the first line.

## Proof

- Tests that fail before the change:
  - daemon: `tools/list` on `/operator` broadcasts `operator.connected` with the token's generation;
    an unregistered token broadcasts nothing;
  - wire parity: `test_wire_contract.py` and `WireContractTests` (event and `chat_opened`);
  - `SignalOperatorLaunchTests`, `SignalFreshSessionTests`: no message on the command line and no
    `first-message.md`;
  - a waker suite: no wake before the event; delivery on it; an event for another generation is
    ignored; delivery after the 30 s deadline; a resumed reopen waits too; a fresh launch leaves
    `chat_opened` pending unless another wake already is.
- Gate: `scripts/test.sh`.
- Live probe (agent, cheap): the stub-server probe with the message typed only after the stub sees
  `tools/list`; the first turn calls `run_status`. Confirms the Claude Code behaviour the fix relies on.
- Live check (maintainer, dev build): a fresh Operator chat opens, or one renews; its first line is
  `[AiTerm] chat_opened …`, followed by a `run_status` call, with no "still connecting". Its transcript's
  first wake turn shows no pending `aiterm` server.

## To-dos

- [x] Contract, both sides in one step so wire parity stays green: helper's `operator.connected` event,
  wire fixture and manifest, `chat_opened` in `WAKE_EVENTS`; the app decoding the event, `chatOpened`
  and the timing; daemon and wire parity tests.
- [x] Waker tools wait, wiring in the chat and controller, waker tests.
- [x] Launch without the command-line message, fresh-launch `chat_opened` wake, launch and fresh-session tests.
- [x] `docs/operators.md`; gate; live probe; live check handed to the maintainer.
