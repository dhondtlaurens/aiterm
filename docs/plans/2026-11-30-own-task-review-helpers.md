# Review tabs on your own tasks show as background work

> Superseded transport assumption: [H03](2026-11-30-h03-authenticated-daemon-management.md)
> makes `sessions.list` and `tab.create` app-only. External skills can no longer create helper tabs
> directly over the socket. The psg 0.16.1 review script falls back to a child process, without a
> reviewer tab or mark. Existing keyed tabs retain their helper semantics, and app-owned Signal
> operations remain available. Historical direct-socket proof below describes the earlier boundary.
>
> Transport restored: [own-task helper tabs](2026-12-02-hardening-regressions.md) gives a task's own
> process `helper.openTab` and `helper.tabExists`, aimed by its kernel identity, so psg can again open
> reviewer tabs without management authority.

## Goal

The psg `adversarial-review` script opens each reviewer in a background tab of the current task
(`tab.create`, `background: true`, `tabKey: "psg-review-<uuid>"`). Its Claude Code tab waits on the
script as a background shell. On a task the Operator drives, such a keyed tab is a helper: it leaves
the row's status alone and shows on the work card as one "Background task". On a task of your own,
nothing is a helper, so on 30 Nov 2026 an Antigravity reviewer (`state: "working"`) turned the row
into the solid working arc instead of the dashed background ring. Make the helper rule hold on every
task.

## Approach

`TaskItem.isHelper` drops its Operator condition. A tab tagged with the task whose `tabKey` is not a
worker key (`WorkerTab.key(fromDaemonKey:) == nil`) is a helper on any task. A `worker:` tab stays a
worker tab, and an unkeyed tab stays an own tab. Every existing reader then treats an own task's
review tab the way it treats a driven task's. That means `taskRow` (status, avatars, branch),
`displayJobs` ("Background task" with the helper's avatar), `usageTaskRow`, `SessionContexts.row` and
`rememberingConversations`. No reader needs its own change apart from the signature.

Decided while planning:

- **Helpers never hold the turn.** The script's background shell holds it, and Claude Code lists
  that shell again on the Stop that follows a new prompt. Known and accepted: if the main tab's shell
  is gone (killed, or Claude restarted) while the review tab keeps running, the row shows idle or
  done, with "Background task" still on its card. Dashed would promise a wake-up that won't come.
- **The parameter goes, the name stays.** `isHelper(_:underOperator:)` becomes `isHelper(_:)` on the
  session alone. `usageTaskRow` loses `underOperator` and its one caller stops passing it. Comments
  and docs that say "Operator tasks only" are reworded.

Why the old Operator-only rule existed, per call site (from `2026-11-30-post-2-3-cleanup.md`). Its
stated reason was keeping extra workers ordinary tabs after Take Over. The `worker:` prefix keeps
that intent on its own, so no call site depended on the rule:

| Call site | Deliberate Operator-only? | After the change |
|---|---|---|
| `taskRow` status, avatars, branch (`SidebarModel.swift:522`) | No, the fix built only what Operator tasks needed | Own task's review tab leaves status and avatars alone (the bug fix) |
| `displayJobs` card and tests list (`SidebarModel.swift:318-330`) | No | One "Background task" with the helper's agent |
| `usageTaskRow` (`SidebarModel.swift:616-619`) | Tested both ways (`testAnOperatorTasksHelperIsNotTheTaskRow`), but only mirroring the predicate | Footer follows the main tab, not a review tab you happen to focus |
| `SessionContexts.row` (`SessionContexts.swift:56-60`) | No | A reviewer's context no longer overwrites the task's footer fill |
| `rememberingConversations` (`AppState+Conversations.swift:15-22`) | No; today it's a latent bug on own tasks | A reopened task no longer resumes a reviewer's conversation, and a reviewer tab that names none (Codex with hooks off) no longer blocks remembering |
| `tabToBring` (`WorkerTabs.swift:135`) | Yes in effect: only `AppController.choose(task:)` reads it, for driven tasks | Unchanged: an own task's row click raises its window as it stands, a review tab you selected included |
| `OperatorDigest`, `SignalWorkerIO.hasLiveWork` / `recoverLaunches` | Yes, but they only ever see Operator tasks (`driven`, `SignalClaim`, `signalTask` guards) | Unchanged in effect |

Out of scope:

- A legacy unprefixed extra tab live across the 2.3 upgrade that is then taken over now reads as a
  helper until it closes. The cleanup plan already accepted that for driven tasks.
- Project-signal tasks (`ProjectSignalWatch`) count every tab as busy, helpers included. They don't
  use `isHelper` and are left alone, so they still wait for a review before merging or cleaning up.
- A review started from a plain terminal row has no task, so it still counts as working there.

Why Codex and Claude reviewers already looked right is answered by observation, not by a code
change. Codex is observed: during this plan's challenge round, on today's build, its reviewer tab
read `agent: codex`, `state: idle`, `conversationId: null`, and it never reached `working`. The script
runs `codex exec` with `features.hooks=false`, so no hook reaches that tab. The same reading shows the
reopen problem: an agent tab with no named conversation keeps `rememberingConversations` from
updating while the review runs. `agy -p` sends hooks that carry the tab id, so its tab really does
reach `working`. Claude is not explained yet. A `claude -p` run may write no pid file, but the
resolver also places by pin and by directory, so the manual check observes it rather than guess.

## Files

- **Modify** `app/Sources/AiTermCore/Operators/WorkerTabs.swift`: the static `isHelper` takes only
  the session and drops `underOperator &&`. The instance `isHelper` stops passing `isUnderOperator`.
  Doc comment reworded for every task.
- **Modify** `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: `usageTaskRow` drops
  `underOperator`. The `displayJobs` and `usageTaskRow` doc comments are reworded.
- **Modify** `app/Sources/AiTerm/SidebarProjection.swift`: the `usageTaskRow` call stops passing
  `underOperator:`. `operatorTasks` is removed if nothing else reads it.
- `app/Sources/AiTermCore/Sidebar/SessionContexts.swift` and
  `app/Sources/AiTermCore/Daemon/AppState+Conversations.swift`: unchanged. Their comments never said
  "Operator".
- **Modify** `docs/architecture.md` (line ~86), `docs/operators.md` (line ~386) and the `tab.create` row
  of `docs/daemon-protocol.md`: a keyed tab without `worker:` is a helper on any task. operators.md
  keeps its Operator wording but no longer implies Operator-only.
- **Modify** `app/Tests/AiTermCoreTests/TaskConversationsTests.swift`: Proof case 6.
- **Modify** `app/Tests/AiTermCoreTests/SidebarModelTests.swift`: new own-task row tests (below).
  `testAnOperatorTasksHelperIsNotTheTaskRow` becomes "a helper is never the task row", for both
  kinds of task.
- **Modify** `app/Tests/AiTermTests/Operators/SignalControllerTests.swift`:
  `takeOverRevokesTheStageAndWithdrawsItsQuestions` asserts that the `lint`-keyed tab is no helper
  after Take Over. A workflow's tab now stays a helper after Take Over, while the `worker:review`
  extra tab becomes an ordinary tab. The assertion and its comment change to that. The ownership
  revocation (`main 3`, `extra 3`, `helper 3`) and `workerTabs(...).count == 1` stay as they are.
- **Modify** `app/Tests/AiTermCoreTests/Operators/WorkerTabsTests.swift`: the predicate on an own
  task: a `psg-review-…` key is a helper, a `worker:` key isn't, an unkeyed tab isn't, and a tab of
  another task isn't.
- **Modify** `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift`: a new `backgroundWorkCards`
  image, appended after the existing ones. It shows an own task's `.background` row whose card has
  the review shell plus an Antigravity "Background task", built through `SidebarModel.taskRow` from
  fixture sessions rather than a hand-set `row.background`, so the image follows the logic.

## Proof

Unit tests (Swift Testing, through `scripts/test.sh`), each built through `SidebarModel.taskRow` on
an own task (`signalTask == nil`). `aggregate(tabs:)` takes no task, so the filtering under test is
`taskRow`'s:

1. Main Claude tab `idle` with a shell `WorkItem` that `holdsTurn`, plus a `psg-review-<uuid>` tab
   with agent `agy` in `working`. Expected: status `.background`, `background` is the shell then one
   "Background task" whose agent is `agy`, and avatars show only the main tab.
2. The same without the shell. Expected: `.idle`, or `.done` when the main tab is `done`, with the
   helper still listed as "Background task".
3. The helper finishes while the shell still runs. Expected: still `.background`.
4. A `worker:check` keyed tab in `working` on an own task. Expected: `.working`, and its work isn't
   collapsed into "Background task".
5. Driven task: `SignalWorkerIOTests.aHelperTabIsCardWorkAndCannotWakeTheOperator` passes unchanged.
   After Take Over, the `SignalControllerTests` case above holds: the extra tab is ordinary, the
   workflow tab is still a helper, and ownership is revoked on all three tabs.
6. `rememberingConversations` on an own task with a reviewer tab that names a conversation: only the
   main tab's conversation is remembered.

Snapshots: the new work-card image is rendered and looked at.

Gate: `scripts/test.sh` green before the commit. Before merging, `require-full`, or a plain
`scripts/test.sh all`.

Manual check, on a dev build in a task of your own, from its Claude Code tab:

- Run `node <adversarial-review.mjs> reviewers --self claude`, then start a `change` review with
  `--reviewer agy` as a background shell.
- While Antigravity reviews, the row shows the dashed ring and the card lists the shell plus
  "Background task" with the Antigravity mark.
- Repeat with `--reviewer codex`, and confirm it behaves the same.
- Repeat with a Claude reviewer (`--reviewer claude`, which the script labels "same vendor as the
  author"), and confirm it behaves the same.
- For each reviewer tab, record what `sessions.list` reports for `state`, `agent` and `tabKey` (JSON-RPC
  over `~/Library/Application Support/AiTerm/aitermd.sock`). These readings explain the Codex and
  Claude versus Antigravity difference in the merge message. For Claude, also record whether its
  tab names a `conversationId`. That shows whether its hooks were placed on the review tab.
- The "before" side for Codex was read during the challenge round (above).

## To-dos

- [x] Write the failing tests: the own-task row cases 1–4 and 6, the predicate cases in
      `WorkerTabsTests`, the reworked footer test and the Take Over assertion.
- [x] Drop the Operator condition and the `underOperator` parameter from `isHelper` and
      `usageTaskRow`, update the caller, and get the tests green.
- [x] Reword the comments and `docs/architecture.md` / `docs/operators.md`.
- [x] Add the own-task review work-card snapshot and look at it.
- [ ] Gate green. Run the manual check on a dev build and write down the `sessions.list` readings
      per reviewer.
