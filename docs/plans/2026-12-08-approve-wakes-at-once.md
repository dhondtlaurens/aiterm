# Approve Once wakes the Operator at once

## Goal

Clicking **Approve Once** (or **Decline**) in **Review Decisions…** should reach the Operator straight
away. Before this change the click saved the receipt and queued a `question_waiting` wake, but `OperatorWaker`
typed a wake into the Operator's chat only inside `SignalOperatorController.reconcile()`, which the
`PollLoop` runs every `OperatorTiming.reconcileInterval` (60 s). The person could wait up to a minute
before the Operator even sees the approval, and another minute when the Operator was mid-turn at the
time of the click.

## Approach

A wake is delivered as soon as the Operator's chat can take it, rather than on the next minute
tick. Two triggers, both landing on the existing `OperatorWaker.deliver()`, whose guards stay as
they are: the chat is open, not paused, the tab's turn has ended, the daemon is attached, and the
`.pending → .delivering` step keeps a second call from typing twice.

1. **On a wake.** Every `wake(_:id:)` call that leaves the waker `.pending` calls a `deliverSoon`
   hook. That includes a call that finds a wake already pending: an earlier one refused because the
   person was typing, or one a prompt held back. Otherwise an approval would still wait for the tick
   when an earlier wake was stuck. `wake` runs only on discrete events, so this cannot spin.
2. **On the Operator's turn end.** The controller subscribes to `live.onSessionsChanged` and keeps
   whether the Operator tab (`chat.operatorTab()`) has ended its turn. The flag starts from the tab
   as `init` finds it and is updated on every event, whatever the waker's state. On the not-ended →
   ended edge, with a wake pending, it calls the same hook. Session events arrive several a second,
   and acting only on that edge means a refused wake is not retried in a hot loop. The minute tick
   keeps retrying it, as today.

The hook is **one delivery attempt, and only where the tick would make one**:

- It requires `!isStopped` and `tabsKnown`, the guard `reconcile()` puts before its own
  `waker.deliver()`. Without it, after an iTerm2 disconnect or a helper reattach, stale tabs in
  `LiveSessions` would get a wake typed at them and log a spurious `.wake` failure.
- It is left to the running reconcile when one is under way. A wake raised after that pass's
  delivery step is remembered and gets one scheduled attempt when the reconcile ends.
- **Its failures do not count.** `deliver(counting:)` takes a flag. The hook's attempt passes
  `false`, so a refused or failed send keeps the wake pending, and saves a `maybeUnsent` paste as
  today, but records no `.wake` failure toward `attemptsBeforeAttention`. Only the tick's attempts
  count, as today. A wake raised just before a reconcile (the `onTurn` in
  `SignalOperatorIssueTests`, a snapshot's `userDecisions.refresh()`, `poller.onPass`, an answered
  request) can then get an extra attempt without turning a transient failure into **needs you**
  sooner than three ticks. A success still records `log.succeed(.wake)`, which clears the issue as
  any delivered wake does. An attempt before that reconcile's other steps is harmless: `wake`
  already requires `operatorHasWork`, `deliver` checks the chat itself, and the woken Operator
  reads the current `run_status`.

The tick stays the fallback for everything else: a closed chat that `chat.ensure()` must reopen, a
paused Operator, a refused or failed delivery, and a wake restored after restart.

**Only the person's side wakes the Operator about decisions and questions.** Before this change,
`questions.changed` and `userDecisions.changed` were one closure that both redrew and woke, and it
fired on the Operator's own calls: `ask_you`, `resolve_question`, withdrawing a question, a
referral saved by `answer_worker`, `finish_stage` or the shell gate, its consumption by the retry,
`recordAnswer` and decision `withdraw`. The tool's reply already told the Operator all of it, so the
wake only costs an extra Operator turn. With the turn-end trigger, that turn would land right when
the person goes to click Approve Once. The change splits the two jobs:

- `changed` redraws and notifies, as now, but no longer wakes.
- A new `OperatorUserDecisions.decided` hook wakes with `question_waiting`. It fires only on the
  person's **Approve Once** or **Decline** in `respond`, and in `refresh()` when AiTerm withdraws or
  invalidates a decision itself (the worker asked something new, or its authority changed).
  `invalidate()` on a settings save already wakes with `settings_changed`. Its own `changed()` keeps
  only redrawing, and it holds the `refreshing` guard across its loop. Without that, its first
  `replace` would run `refresh()` through `workspace.onChange` mid-loop, invalidate the other
  decisions there and wake with `question_waiting` ahead of `settings_changed`.
- `QuestionRounds.changed` no longer wakes: all three of its callers are Operator tool calls.
- The Operator's own decision `withdraw` saves the record as reported. Its reply tells the
  Operator, and an unreported record would keep `operatorHasWork` true with no wake left to read it.
- A wake raised inside a tick before that tick's delivery step is left to that step. Only one
  raised after it gets an attempt when the tick ends.

Decided with the maintainer:

- **Wake immediately, not act on approve.** The native callback still performs no action. The
  Operator retries, and that matching request consumes the approval. The security model in
  `docs/operators.md` is unchanged. The remaining wait is one Operator turn.
- **Deliver on the Operator's turn end too.** This speeds up every pending wake. Together with the
  trigger on a wake, the rule is "a wake is typed as soon as the chat can take it".
- **Stop self-wakes**: the Operator's own question and decision calls no longer wake it.
- Dismissal (**Not Now**) still sends no wake.
- The saved workspace does not change, and neither does any Signal contract or golden: the wake
  events and line, `run_status` and the brief all stay as they are. The brief already tells the
  Operator to wait for the `question_waiting` that follows the person's decision, which still
  comes.
- `waker.restore()` (start or relaunch) keeps its pending wake for the start's reconcile.

## Files

- **modify** `app/Sources/AiTerm/Operators/OperatorWaker.swift`: add a `deliverSoon` hook (no-op by
  default), called from `wake(_:id:)` whenever the state is `.pending` after the call. Give
  `deliver` a `counting` flag (default `true`): when it is `false`, a failure records no `.wake`
  failure. Update the type's doc comment: wakes go out as soon as the chat can take them, and the
  tick retries and counts failures.
- **modify** `app/Sources/AiTerm/Operators/SignalOperatorController.swift`:
  - wire `waker.deliverSoon` to a guarded, scheduled `waker.deliver(counting: false)`: not stopped, `tabsKnown`,
    not inside a reconcile, with a remembered "deliver when this reconcile ends" when the wake comes
    after that pass's delivery step;
  - subscribe to `live.onSessionsChanged` with the turn-end edge;
  - point `questions.changed` and `userDecisions.changed` at `changed()` only, and wire
    `userDecisions.decided` to the `question_waiting` wake plus `changed()`.
- **modify** `app/Sources/AiTerm/Operators/OperatorUserDecisions.swift`: add `decided`, called by
  `respond` on approve or decline and by `refresh()` when it withdraws or invalidates. `check`,
  `recordAnswer`, `withdraw`, `invalidate` and `acknowledge` keep calling `changed` only.
  `invalidate` holds `refreshing` across its loop. `withdraw` saves the record as reported.
- **modify** `app/Tests/AiTermTests/Operators/OperatorUserDecisionJourneyTests.swift`:
  - `nativeDecisionsReachAnIdleOperatorAndAuthorizeOneMatchingEffect`: the busy Operator's turn end
    delivers the wake with `ports.work.settled()` and no `reconcile()`. Assert that the proposal and
    the claim-only retry queue no wake (`!root.waker.unread`) before the person decides.
  - `retryingOrDismissingAReferralDoesNotPretendThePersonDecided`: its first `deliveries > 0`
    leaned on the self-wakes from `check` and `resolve_question`. Rework it to keep its intent:
    dismissing or reopening the panel sends no wake, and the person's later approve or decline
    sends exactly one.
- **create** `app/Tests/AiTermTests/Operators/OperatorWakeDeliveryTests.swift`: the controller-level
  cases from Proof (idle, busy, stuck-pending, no hot loop, tabs unknown, uncounted, no self-wake,
  own withdrawal, a wake raised inside a tick) in
  one suite with its own rig, rather than more arguments on the journey test.
- **modify** `app/Tests/AiTermTests/Operators/OperatorActivityTests.swift`: `deliverSoon` fires on
  every wake that leaves it pending, including one that finds a wake already pending.
- **modify** `app/Tests/AiTermTests/Operators/OperatorUserDecisionsTests.swift`: `decided` fires
  only on the person's side and on AiTerm's own invalidation, and not from `invalidate()`.
- **check, unchanged in intent** `app/Tests/AiTermTests/Operators/SignalOperatorIssueTests.swift`:
  `aWakeThatKeepsFailingNeedsYou…` must still see two failures over two passes, and **needs you**
  only on the third. That proves the hook's extra attempt counts nothing.
- **modify** `docs/operators.md`: in the native decision paragraph, say that Approve Once and
  Decline wake the Operator at once, or as soon as its turn ends. Where wakes are described, say
  that the Operator's own question and decision calls do not wake it.
- **modify** `docs/architecture.md`: in the `OperatorChat`, `OperatorWaker`, `ActivityWriter` row, add
  that wake delivery also runs at once on a wake and on the Operator's turn end, uncounted, with the
  reconcile tick as the counted retry. In the `OperatorUserDecisions` row, add that `decided` is the
  decision wake.

## Proof

- **New and changed tests** (all with `automatic: false`, so no `PollLoop` runs). Each fails on
  `main`:
  - Idle Operator: Approve Once → `ports.work.settled()` → exactly one `session.deliver` with
    `wake: true` and `question_waiting`, and no `reconcile()` call.
  - Busy Operator: Approve Once → no delivery. Set the Operator session's state to `.done` →
    `settled()` → the wake is delivered with no `reconcile()`.
  - Stuck pending: an earlier wake is refused with `typing`, then Approve Once with the tab idle
    gets a delivery attempt with no `reconcile()`.
  - No hot loop: after a `typing` refusal, further session events with the tab still turn-ended
    attempt nothing more. A fresh working → done edge attempts once.
  - Not while disconnected: with `tabsKnown == false`, a wake attempts no delivery.
  - Uncounted: a hook attempt that times out leaves the wake pending and records no `.wake`
    failure. A later successful hook attempt clears an existing issue.
  - `invalidate()` with two pending decisions calls no `decided`, so the controller's
    `settings_changed` stays the wake (unit level, `OperatorUserDecisionsTests`).
  - The Operator withdrawing its own referral leaves no work (`operatorHasWork` false).
  - A wake raised inside a tick before its delivery step gets that step's attempt only.
  - No self-wake: `ask_you`, `resolve_question` and a referral from `answer_worker`, `finish_stage`
    or the gate leave `waker.unread` false.
  - Waker unit test for `deliverSoon`.
- **Existing tests stay green unchanged in intent**: `SignalOperatorIssueTests` (the
  failure-count thresholds), `OperatorUserDecisionsTests`, `SignalQuestionRoundsTests`,
  `SignalOperatorDoneTests` and the Signal contract tests. No goldens are regenerated.
- **Iterate**: `scripts/test.sh swift -- --filter OperatorUserDecisionJourneyTests`, then
  `SignalOperatorIssueTests` and the waker suite.
- **Gate**: `scripts/test.sh`, started in the background, ending green.
- **Live check, for the maintainer** (`scripts/run-dev.sh`): get a native decision (a gated shell
  command the Oracle refers to you is quickest). The Operator ends its turn telling you to review,
  and no `[AiTerm] question_waiting` line follows it. Click Approve Once with the chat idle: the
  line appears within a second or two, and the Operator retries. Repeat with the Operator mid-turn:
  the line appears right after its turn ends.

## To-dos

- [x] `OperatorUserDecisions.decided` and the split of redraw from wake in the controller; no
      self-wake on the Operator's own calls, with tests
- [x] `OperatorWaker.deliverSoon` on every wake left pending, with a unit test
- [x] Controller delivers through the guarded hook (stopped, `tabsKnown`, reconcile in progress);
      journey tests for idle, stuck-pending and disconnected; `SignalOperatorIssueTests` green
- [x] Turn-end edge from `live.onSessionsChanged`, seeded in `init`; journey tests for the busy
      case and no hot loop
- [x] Update `docs/operators.md` and `docs/architecture.md`
- [x] Gate `scripts/test.sh` green
