# Background work: Now, History and Timeline

## Goal

Resting on a task's status ring says what runs now and what happened before, on your own tasks and on
those the Operator runs. The case that prompted it: a two-day task whose card held 25 lines in a
five-line window. Eight were servers left from a test, the one job waited on was line nine, four
reviewers all read "Background task" (two of a round already stopped), twelve teammates had finished.

## Approach

Picked on the design page's Proposals tab, 15 Dec 2026: 1A (Now, grouped), 2A (tabs in the same card),
3A (History as a rail, one stop per turn) and 3C (lanes over time) as a third tab, Timeline.

The helper describes prompts and jobs better; the app turns session updates into events, one file per
task; the card draws them.

**What is recorded**

- Task opened, tab opened and closed, prompt, turn ended, input asked and the wait over, job started,
  idle, resumed and ended (done, failed, stopped, or ended without a known outcome). Driven tasks add
  stages, the worker's confirmed questions, answers that were delivered and by whom, and each decision
  asked of you: when it was asked, and whether you approved, declined or it was withdrawn.
- **History starts at the update.** A task's file opens with the moment recording began. Nothing that
  ended before it is recorded, though the helper's readers still see it. Time while AiTerm was closed is
  a gap: quitting writes until when unfinished work was seen, and what the next launch finds over ended then.
- **The Operator's journal is not read.** It notes a question on each consultation and an answer before
  delivery, and holds activity from before the update. The same moments are recorded where they are
  confirmed instead. The journal and the Signal contracts stay as they are.
- **A wait that ends is not an answer.** A cancelled question looks the same, so History says the wait
  is over. Only a delivered Operator reply or an approval is called an answer.
- **A worker's question counts only when it is new.** A relaunch confirms an old question again, and a
  reply carries no time. In a conversation already going when recording began or resumed, the first
  reply read is the baseline and only a later, different one counts. A conversation seen starting needs
  none. This can miss a question and never invents one.

**Where the facts come from**

- **A stop is a prompt**, from a new history-only field describing the current turn: an id, its time,
  the prompt's first line, and whether a prompt began it, the harness continued it, or that is not known
  yet. Only the helper decides this. Claude and Codex say it in their prompt hook, where a finished
  job's or a subagent's notice is a continuation. PI says it through its extension. Antigravity's hook
  repeats the last prompt on a continuation, so a changed text is a prompt at once and a repeated one
  stays unknown until its transcript is read. A later reading amends the same turn and never opens
  another. A turn that ends still unknown is a stop named "New turn". `yourPrompt` guards teardown and
  Signals and is not touched.
- On a driven task a stage is a stop. A delivered answer reaches the worker as a prompt, and folds into
  that answer. Any other message AiTerm typed into a worker is said as the Operator's, never as your prompt.
- **A job ends only on evidence**: its agent's own record says so, or the agent's process is gone.
  Leaving `work` is not evidence, since a new turn clears what the last Stop listed. The helper keeps a
  separate, bounded list of job changes for this, each with its time, so a job that wakes and goes idle
  within one reading keeps both. A job is one run, known by its id and start: agents reuse ids, and a
  resumed subagent is a new run. A teammate going idle and waking is the same run. A large Codex rollout is first
  read from its end; `jobsFrom` then says since when its runs are known, and an older one is not called over.
- **Nothing is compared without a real reading.** A snapshot lists no tabs while iTerm2 is away, and can
  say connected after its first read failed. The snapshot says whether the tabs have been read since it
  connected, and the app asks for it again until they have. Recording pauses until then, then reconciles
  by id: no second start, no invented close. Jobs wait until their reader has read. A tab that closes
  and returns under the same id, as one moved between windows does, has not closed.
- **History has its own feed** from the live sessions. It hears waiting text, which arrives after the
  wait itself and today reaches no hook. Changes only History needs neither redraw rows nor reach the
  Operator.
- **A shell's process is matched once**, by its start time and command, for two uses. A shell whose
  processes listen on a TCP port is a server. A reviewer tab keeps its caller's shell, as process id and
  start time, in an iTerm2 tab variable, which survives the reviewer starting and a helper restart. When
  that process is gone, the reviewers belong to a round that ended. No unique match means no port and no
  link. Probed on the live case: 7 of 8 servers found in 60 ms; Safari's driver listens from outside its
  process tree and stays under Working.

**How the card behaves**

- It opens on Now while anything runs in the background or asks, otherwise on History, whose last stop is the turn. History shows up to twelve lines, then
  scrolls, opens at the latest stop and folds earlier turns. Timeline squeezes quiet stretches, marked
  as breaks. Now shows up to twelve lines too.
- The card stays hidden from VoiceOver, as today. The row speaks Now as its value and the
  history as one custom-content entry, every stop latest first. Timeline redraws the same events and adds nothing to say.
- Its top edge never moves while open. With room below for the tallest tab it grows downward and does
  not shrink. Without, as on the sidebar's lower rows, it opens at the tallest tab's height at once.

**Left alone, on purpose**: status and `holdsTurn`, so a task with only servers left keeps the
background ring (changing it would change when the Operator wakes); the saved workspace format, so no
update script. Terminals get the new Now and no history.

## Files

Helper (`daemon/aitermd/`):

- `job_runs.py` (create): one conversation's jobs as runs, bounded.
- `models.py`, `sessions.py`, `status.py`, `events.py`, `text.py`, `process_agents.py` (modify): a work item's id, start time and port;
  the current turn; the job changes and whether their reader has read; a helper tab's parent.
- `agents/claude.py`, `codex.py`, `agy.py`, `pi.py`, `agents/hook_payloads.py`, `hook_router.py`
  (modify): what began each turn, and the ids, times and outcomes the readers see today and drop. An
  agent whose record has no outcome gives none.
- `shell_processes.py` (create): an agent's background shells matched to processes, their ports and
  whether a process still lives. Read off the event loop, only while such a shell or a linked reviewer
  tab runs. Command lines are compared here and never sent or stored.
- `helper_tabs.py`, `caller_identity.py`, `windows.py`, `iterm_bridge.py` (modify): the caller's shell
  found when a reviewer tab opens, and kept in its tab variable.
- `service.py` (modify): schedule that read, say in the snapshot whether the tabs have
  been read, forget a closed session. No new event.

PI's extension:

- `hooks/pi-aiterm-status.ts` (modify): report the prompt that starts a run, apart from a run an
  extension starts. Its schema goes to 10.
- `app/Sources/AiTermCore/Harnesses/PiDriver.swift` (modify): schema 10. The legacy check stays at
  "before 9", so an installed schema 9 copy still yields to the copy AiTerm passes per session.

App core (`app/Sources/AiTermCore/`):

- `Daemon/DaemonTypes.swift` (modify): the new fields, each optional.
- `History/TaskEvent.swift`, `TaskHistoryRecorder.swift` (create): the event, and the pure comparison.
- `History/TaskHistoryFile.swift` (create): appends through `JSONLines`, with its own reader that skips
  corrupt and unknown lines, and an atomic trim by whole stops. `JSONLines.read` keeps failing closed.
- `History/TaskTimeline.swift`, `TaskLanes.swift` (create): events as stops, and as lanes with squeezed gaps.
- `History/DrivenFacts.swift` (create): the Operator's side of a task at one moment, which the recorder compares as it
  compares the tabs.
- `AiTermPaths.swift` (modify): the history folder.
- `Sidebar/SidebarModel.swift` (modify): the grouped Now; `rowRelevant` drops the history-only fields;
  `backgroundJobs` unchanged.

App (`app/Sources/AiTerm/`):

- `LiveSessions.swift` (modify): the history feed, with connection state.
- `DaemonConnection.swift` (modify): ask for the snapshot again while its tabs are unread.
- `TaskHistory.swift` (create): the effect owner, writing off the main actor. At launch it deletes the
  files of tasks the loaded workspace no longer has, open or archived, which covers every way to remove
  one and no removal that failed to save. It never sweeps when the workspace did not load.
- `AppPorts.swift`, `AppController.swift` (modify): the history folder, injected so tests and snapshots
  never touch the real one, and the wiring.
- `Operators/QuestionRounds.swift`, `SignalWorkerIO.swift` (modify): say when a reply was delivered and when the
  workers' replies were read. Stages, questions and decisions are read from the saved record instead of reported, each
  with its identity so a retry records once. No change to what the Operator code decides or sends.
- `Views/BackgroundCard.swift`, `Views/BackgroundCardPresenter.swift`, `Views/SidebarRows.swift` (modify): tabs, groups, folds, placement, the ring
  opening with history alone.
- `Views/TaskHistoryView.swift`, `Views/TaskTimelineView.swift` (create): the rail and the lanes.
- `Snapshots/SidebarSnapshots.swift` (modify): every state below.

Docs: `docs/daemon-protocol.md`, `docs/status-model.md`, `docs/architecture.md`, `docs/operators.md`,
`app/Sources/AiTermUI/README.md`, `docs/design/design-system.html`.

## Proof

- `daemon/tests`: each agent's turns from the captured posts: the first of a conversation, a blank
  launch, a continuation, the same text twice, a turn over before its transcript is read; PI's
  extension; a failed first read of the tabs, then a good one; ids, times and outcomes; a teammate idle,
  absent during a turn and back, and one that wakes and idles within one reading; a reused id and a
  resumed subagent; a shell matched, ambiguous and gone; a reviewer's link through its CLI starting and
  a helper restart. The wire golden changes only by the added fields.
- `AiTermCoreTests`: the recorder over a turn, a late waiting text, a wait cancelled, a turn amended, a
  disconnected and an unread snapshot, a reader that has not read, a moved tab and a relaunch; work
  ended before the cutoff; a corrupt and an unknown line; a trim; stops, parallel jobs joined and
  squeezed gaps.
- `AiTermTests`: an existing driven task over two launches shows nothing from before the update, its
  standing question included, also when the next reply is read late; a decision asked and withdrawn;
  recording resumes when a first read failed and a later one succeeds; a failed delivery records no
  answer and a retry one; the launch sweep after a task and a project removal, with an archived task and
  an unloadable workspace; an installed schema 9 PI extension; the row's custom content; history-only
  changes redraw no row and reach no Operator hook; which tab opens, twelve lines, the latest stop,
  folds; the top edge across switches on a high and a low row; a click on a tab does not activate the
  row. Existing Operator wake and Signal tests stay unchanged.
- Snapshots before and after, read and compared: the 25-line case folded and unfolded, History for an
  own and a driven task, Timeline over two days, a history just begun, each at the smallest and largest
  interface size.
- The gate, `scripts/test.sh`. The live check is the maintainer's: rest on the ring of a task with a dev
  server, a review and finished teammates, switch tabs, then do the same on a low row.

## To-dos

- [x] The helper sends job ids, start times and job changes with outcomes; the app decodes them.
- [x] The helper matches shells to processes: ports, and reviewer tabs linked to their job.
- [x] Now is grouped, with times, ports, reviewers' marks and folds.
- [x] The helper says what began each turn, for every agent, PI's extension included.
- [x] The recorder turns the history feed into events, pure and tested.
- [x] Events are stored, reconciled after a launch or reconnect, and swept at launch.
- [x] History is the card's second tab, with the placement rule.
- [x] Driven tasks record stages, questions, delivered answers and your decisions.
- [x] Timeline is the third tab.
- [x] Docs and README are current, the proposal is removed and the design page synced.
