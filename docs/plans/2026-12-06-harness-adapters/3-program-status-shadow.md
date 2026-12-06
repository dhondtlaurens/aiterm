# 3. `OSC 7501` program status in shadow

## Goal

- Each CLI's own `OSC 7501` reports are captured and contract-tested.
- The daemon reads iTerm2's `status` variable for every agent tab and records, without acting on
  it, where it disagrees with the state AiTerm derives today.
- The disagreement record is what later decides which bespoke sources can be retired.

## Approach

- **3a, the capture.** New `pty_status_turn` in `compat_capture.py`, ported from
  `docs/research/2026-12-05-harness-touchpoints/osc_probe.py`.
  - It runs each CLI in a pty, without iTerm2, on its scratch config.
  - It answers `ESC]7501;?` and DA1 the way iTerm2 does.
  - It scripts the trust prompt and one approval turn where the harness has approvals.
  - It writes `osc7501.json`. Each record's base64 `msg=` is **replaced** by its decoded text in
    the stored value, before `scrub()` and `leaks()` run, so private text inside the base64 is
    caught and no encoded copy is kept.
  - New parametrised `test_each_cli_reports_program_status_over_osc_7501`, marked
    `state.program-status`. Per CLI it asserts the sequence `working` → `done`, accepting `idle`
    after `working` for Codex, and `blocked:kind=permission` where an approval runs.
- **3b, the daemon shadow.**
  - Append `"status"` to the end of `iterm_bridge.VARIABLES`, so the slices by position at
    `:797` stay correct, and add `RawSession.program_status`.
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
    `settle_held_ticks`, so held agy transitions are settled first. It reuses that tick's
    `sessions` list and makes no registry or iTerm2 call of its own.
  - It records a disagreement once per episode: when it has lasted two consecutive ticks, and again
    only after the classes have agreed in between. The line holds the agent, the CLI version, the
    raw value, the engine state, the episode's start and the time since the last hook.
  - Its per-tab state resets when the tab's process is replaced (`diff.replaced`), when the tab is
    reclassified as another agent or a shell, and in `_forget_session`.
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

## Files

| File | Change |
|---|---|
| `daemon/tools/compat_capture.py` | modify: `pty_status_turn`, decode before scrubbing |
| `daemon/tests/test_compat_captures.py`, `daemon/tests/test_compat_capture.py` | modify: the OSC contract; the msg-decode scrub unit test |
| `daemon/aitermd/iterm_bridge.py`, `models.py` | modify: the `status` variable, `RawSession.program_status` |
| `daemon/aitermd/program_status.py` | create: mapper and shadow comparator |
| `daemon/aitermd/service.py` | modify: the injected shadow path and writer task; run the shadow after `settle_held_ticks`; reset it on replacement, reclassification and `_forget_session` |
| `daemon/aitermd/__main__.py`, `daemon/tests/conftest.py` | modify: pass the shadow path (the real support folder, or `tmp_path` in tests) |
| `daemon/tests/fake_iterm.py`, `daemon/tests/test_program_status.py` (create) | modify or create: the fake variable; mapper, episode, reset, writer and engine-untouched tests |
| `daemon/tests/test_iterm_bridge.py` | modify: the variable fixtures gain `status`; assert still one variable request per session per tick |
| `compat/capabilities.json` | modify: `state.program-status` cells, their untested reason removed |
| `docs/status-model.md` | modify: the shadow source and how to read its file |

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

- [ ] `pty_status_turn`, decode-before-scrub with its unit test, the OSC contract test.
- [ ] `status` variable in the batch with the bridge fixtures; the mapper with its tests.
- [ ] Shadow comparator, its episodes and resets, the injected path and the writer task; the
      bridge-request and engine-untouched tests.
- [ ] A live dev-build run; docs; the shadow note for 3c.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
