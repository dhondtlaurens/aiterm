# 3. `OSC 7501` program status in shadow

## Goal

- Each CLI's own `OSC 7501` reports are captured and contract-tested.
- The daemon reads iTerm2's `status` variable for every agent tab and records, without acting on
  it, where it disagrees with the state AiTerm derives today.
- The disagreement record is what later decides which bespoke sources can be retired.

## Approach

- **3a, the capture.** New `pty_status_turn` in `compat_capture.py`, ported from
  `docs/research/2026-12-05-harness-touchpoints/osc_probe.py`.
  - It runs each CLI in a pty, without iTerm2, on its scratch config: a declared turn
    `programStatus` (`compat_matrix.TURN_CAPABILITIES`: `state.program-status`), last in each
    `capture_<agent>`, after its iTerm2 turns (so the folder trust and Codex's hook review are
    already answered) and after `posts.jsonl` and the transcripts are collected (so its own posts
    and transcripts change no other fixture).
  - It runs on `asyncio.to_thread`, so the listener's loop keeps taking the CLI's hook posts. The
    CLI starts through `Popen` on a pty, via a helper that takes the pty as its controlling terminal,
    rather than `pty.fork`, which would fork a threaded process.
  - It answers `ESC]7501;?`, DA1 and a cursor-position query the way iTerm2 does.
  - It scripts the trust prompt and one approval turn where the harness has approvals, in the
    capture's asking launch: Claude `--permission-mode default`, Codex `-a on-request` with a path
    outside its sandbox, agy's asking launch with the same allowed-rules check. Pi runs one plain
    turn.
  - It writes `osc7501.json`: each `OSC 7501` record as its fields (`state`, `kind`, `id`, `app`,
    `msg`), with the time and what the script sent (`prompt`, `approve`, `trust`). Each record's
    base64 `msg=` is **replaced** by its decoded text in the stored value, before `scrub()` and
    `leaks()` run, so private text inside the base64 is caught and no encoded copy is kept.
    `OSC 21337` is not recorded.
  - New parametrised `test_each_cli_reports_program_status_over_osc_7501`, marked
    `state.program-status`. Per CLI it asserts the sequence `working` → `done`, accepting `idle`
    after `working` for Codex, and `blocked:kind=permission` where an approval runs.
  - Antigravity keeps a trust prompt's answer in the person's own settings, so its turn answers none
    (`trust=False`: a prompt fails the turn), and checks its trusted folders beside its allowed rules.
    The CLI gets `PWD` as a terminal's shell sets it, so it names its folder as its run's settings
    trust it (`/var`, not `/private/var`). Found live: without it, agy asked, and the trust landed in
    the person's settings.
  - **Added scope:** agy 1.5.25 can send the parent's last `Stop` after the child's subagent turn
    reads `completed`. Step 2's `test_agy_captured_subagent_turn_recovers_when_child_final_stop_is_dropped`
    replayed only to that line; it now replays through the parent's `Stop` as well, wherever it falls.
- **3b, the daemon shadow.**
  - Append `"status"` to the end of `iterm_bridge.VARIABLES`, so the slices by position at
    `:797` stay correct, read it in `_raw_session` (which unpacks every value by position), and add
    `RawSession.program_status`. It stays off `SessionInfo`, so off the wire.
  - A neutral mapper `program_status_class(value)` in a new `daemon/aitermd/program_status.py`
    maps a raw value to one of three classes, case-insensitive (`OSC 21337` writes "Waiting"):
    - `working` → busy;
    - `waiting` → waiting;
    - `done` and `idle` → rest;
    - anything else → unknown, recorded once per value and never compared.
  - The engine's state is classed the same way: working → busy, needsInput → waiting, done and
    idle → rest. Done and idle are equivalent, because the terminal cannot know that AiTerm marked
    a finished row seen (`sessions.markSeen` turns done into idle while iTerm2 still says `done`).
  - A `ProgramStatusShadow` compares the two classes per agent tab, in `_after_snapshot` **after**
    `settle_held_ticks`, so held agy transitions are settled first. It reuses that tick's `raw`
    list (the terminal's status) and `sessions` list (the engine's state, agent and CLI version),
    and makes no registry or iTerm2 call of its own; the last hook's time is the status engine's
    `turn(sid).hook_at`.
  - It records a disagreement once per episode: when it has lasted two consecutive ticks, and again
    only after the classes have agreed in between, or the terminal said nothing comparable (no value,
    or an unknown one), which ends the episode. The line holds the tab (`session`, to tell two
    tabs' episodes apart), the agent, the CLI version, the raw value, the engine state, the
    episode's start and the time since the last hook.
  - Its per-tab state resets when the tab's process is replaced (`diff.replaced`), when the tab is
    reclassified as another agent or a shell, and in `_forget_session`. The first two it detects
    itself from the tick's `sessions`, by the job pid (what `diff.replaced` compares) and the agent
    its episode began under, so the tick makes no extra call for them.
  - Records go to a path injected into `Service` like its other support files:
    `__main__` passes `support_dir()/program-status-shadow.jsonl`, and the test conftest's
    `make_service` passes one under `tmp_path`. One writer task owns the file: the shadow puts
    lines on an `asyncio.Queue`, and the task appends them off-loop and drops the oldest half at
    1 MB. The task starts with the first record, so a service that was never started still writes,
    and `Service.stop()` drains the queue and awaits the task. Each record is also one INFO line on the `aitermd.status.shadow` logger.
  - The engine, the wire and the app are untouched, so the contract and wire goldens stay
    byte-equal.
  - `fake_iterm.py` gains `user_sets_status(sid, value)`.
- **3c, retirement (entry criteria only, planned later).**
  - At least a week of normal use with all four agents.
  - Disagreements reviewed by category, for each source to retire:
    - Codex's title spinner (`codex_title`);
    - Claude's session-file status (`claude_file`);
    - agy's status-line state, and its `ask_question` inference.
  - The iTerm2 open points settled: whether `kind` and `msg` are exposed, and whether `error` is
    emitted.
  - A decision on pull versus push (`VariableMonitor`).
  - Each retirement is its own branch with its own capture proof.

## Findings for 3c

From the first captures (Claude 2.1.337, Codex 0.174.0, agy 1.5.25, Pi 1.8.0, all in a pty):

- Every CLI ended its turn with `done`. Codex too, not the `idle` the research saw; the contract
  still accepts `idle` for Codex.
- Claude, Codex and agy reported their approval as `blocked:kind=permission`. Claude and agy name
  the command in `msg`; Codex sends no `msg`.
- agy opens with `blocked:kind=auth` ("Sign in required") before its first `idle`, even when
  signed in. Classed as waiting, it would show a moment of needs-input at every agy start, unless
  iTerm2 drops it; the shadow will tell.
- agy's `done` carries the turn's last answer in `msg`.
- To add from the dev-build run: the shadow file's disagreements, by agent and pair.

## Files

| File | Change |
|---|---|
| `daemon/tools/compat_capture.py` | modify: `pty_status_turn`, decode before scrubbing |
| `daemon/tools/compat_matrix.py` | modify: the `programStatus` turn in `TURN_CAPABILITIES` |
| `daemon/tests/fixtures/compat/<agent>/osc7501.json` | create: written by the live capture |
| `daemon/tests/test_compat_captures.py`, `daemon/tests/test_compat_capture.py` | modify: the OSC contract; the msg-decode scrub unit test; the pty turn's tests; the agy subagent replay's window |
| `daemon/aitermd/iterm_bridge.py`, `models.py` | modify: the `status` variable, `RawSession.program_status` |
| `daemon/aitermd/program_status.py` | create: mapper and shadow comparator |
| `daemon/aitermd/service.py` | modify: the injected shadow path and writer task; run the shadow after `settle_held_ticks`; forget a tab in `_forget_session` (the shadow detects replacement and reclassification itself) |
| `daemon/aitermd/__main__.py`, `daemon/tests/conftest.py` | modify: pass the shadow path (the real support folder, or `tmp_path` in tests) |
| `daemon/tests/fake_iterm.py`, `daemon/tests/test_program_status.py` (create) | modify or create: the fake variable; mapper, episode, reset, writer and engine-untouched tests |
| `daemon/tests/test_iterm_bridge.py` | modify: the variable fixtures gain `status`; assert still one variable request per session per tick |
| `compat/capabilities.json` | modify: `state.program-status` cells, their untested reason removed |
| `docs/status-model.md` | modify: the shadow source and how to read its file |
| `docs/workflow/verify.md` | modify, on the maintainer's yes: two pitfalls the live capture found (a pty CLI's `PWD` and exit; agy keeps a trust answer) |

## Proof

- Unit tests:
  - the mapper over every observed value: `working`, `waiting`, `Waiting`, `done`, `Idle`, `idle`,
    and an unknown value;
  - a seen row (engine idle, terminal `done`) recorded as agreement;
  - a disagreement recorded only after two ticks, and once per episode;
  - the per-tab state reset on process replacement and on reclassification;
  - the cap, and two ticks' records written in order by the one writer;
  - no record under the real support folder during the test run;
  - no change to engine state.
- `test_iterm_bridge.py` holds one variable request per session per tick, and `test_tick_budgets`
  is unchanged: the variable rides the existing batch.
- `scripts/test.sh`. `compat-check.sh` shows `state.program-status` passing for all four.
- A live run in the dev build:
  - a Claude, a Codex and an agy tab through a turn and an approval;
  - the shadow file read: agreement is expected, and every disagreement is explained or noted for
    3c.

## To-dos

- [x] `pty_status_turn`, decode-before-scrub with its unit test, the OSC contract test.
- [x] `status` variable in the batch with the bridge fixtures; the mapper with its tests.
- [x] Shadow comparator, its episodes and resets, the injected path and the writer task; the
      bridge-request and engine-untouched tests.
- [x] Docs; the capture's findings for 3c.
- [ ] A live dev-build run (the maintainer's), and its shadow findings for 3c.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
