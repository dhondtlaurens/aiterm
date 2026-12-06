# 1. Capability manifest, mapped tests, matrix, per-CLI verification

## Goal

`scripts/compat-check.sh` ends with a harness × capability table and verifies each CLI on its own
row. A broken feature is named, for example `agy · usage.limits · fail ·
test_agy_status_line_quota_reads_as_its_usage`.

## Approach

- **Manifest.** `compat/capabilities.json` has two parts:
  - `capabilities`: harness → capability → `{support, via, untested?}`, from the vocabulary in the
    roadmap. Every row of the research catalog maps to one or more capabilities; the mapping is listed
    in the manifest's `catalog` key, research row id → capabilities, so nothing in the catalog is
    dropped. `capture` is the capture itself (whole, of this version, true to its CLI), a column every
    harness has.
    `untested` holds a reason when a supported cell has no test on purpose.
  - `swiftTests`: `"<Suite>.<function>"` → `{agent, caps, secondary}`, where `agent` names the
    harness of a single-agent test, the agents a parametrised test runs over, or `null` for every
    agent; a parametrised test's agent comes from its run's `AITERM_COMPAT_AGENT`. This is the Swift tests' only
    capability mapping. swift-testing tags are not used: xUnit output does not carry them, and the two Swift
    test targets cannot share a tag definition without new plumbing.

  Nothing in the app reads the manifest yet; that is step 4.
- **One capability per test, where the test can be split.** The tests that assert several features
  are split, so a failure names only its own cell. One example is
  `test_agy_status_line_reads_its_state_context_and_version`, which checks state, context,
  version, subagents and transcript. A test that cannot be split meaningfully keeps a primary
  capability and lists the others as secondary. Only its primary cell is judged by it; the
  secondaries are shown only as notes.
- **Python tests.**
  - Every test in `test_compat_captures.py` gets
    `@pytest.mark.compat(agent=…, caps=(…), secondary=(…))`; parametrised tests take the agent from
    the parameter.
  - `test_native_parent_captures_link_child_labels_to_hook_ids` is split per agent.
  - The marker is registered in `pyproject.toml`.
  - With `AITERM_COMPAT_RESULTS=<file>` set, `conftest.py` records each item's marker and
    `callspec` agent at collection, keyed by nodeid. `pytest_runtest_logreport` takes each phase's
    outcome (a failed setup or teardown fails the test), and the session end writes
    `{nodeid, agent, caps, secondary, outcome}` with the count collected and the exit status. A
    `skipped` outcome reads as `untested`.
- **Swift tests.**
  - `CompatContractTests` and `CompatTranscriptTests` are parametrised by `AgentKind` wherever a
    test covers several agents: `eachHeadlessAnswerReadsAsTheAppReadsIt`,
    `nativeSkillQueriesMatchTheCapturedTerminalCatalogues` and `theLaunchTemplatesAreWhatTheAppRuns`
    (which now compares one agent's part of `compat/launch.json`).
  - Swift 6.4's xUnit output names a parametrised test once, `everyFlagTheAppPassesIsOneTheCLIKnows(_:)`,
    without its argument (checked), and writes it beside the path given, as
    `<name>-swift-testing.xml`. So the suites run once per agent with `AITERM_COMPAT_AGENT=<agent>`
    (`scripts/test.sh swift -- --filter 'Compat(Contract|Transcript)Tests' --xunit-output
    "$ROOT/build/compat-check/swift-<agent>.xml"`, absolute because `test.sh` runs Swift from
    `app/`). `CompatAgent` in the shared `AiTermTestSupport` target narrows a parametrised test's
    arguments to that agent, and enables a single-agent test only in its own agent's run.
  - `everyFlagTheAppPassesIsOneTheCLIKnows` judges `launch.task` only. The other launch kinds it
    checks flags for (`launch.resume`, `launch.review`, `launch.worker`, `launch.operator`) are its
    secondaries, shown as notes, because a known flag does not prove that launch works.
- **Capture outcome per CLI and per turn.**
  - `compat_capture.py` writes
    `state.json.captures[agent] = {version, outcome: passed|failed, failedAt, error, turns: {name: passed|failed|not run}}`,
    each turn through a `TurnLog`. A capture kept from an earlier run that has no record yet gets
    one from its note's turns.
  - `outcome` is `failed` for any `CaptureFailed` or `Leak`, wherever it happens: opening the
    session, a turn, the skill or transcript reads, or `write_capture`. Only a failure inside a turn
    names a turn.
- **Mappings from steps to capabilities.**
  - Capture turns, through `TURN_CAPABILITIES` (for example `subagent` → `children.subagents`). A
    failed turn fails its capabilities.
  - Delivery, for a CLI in `MESSAGING_CHECKED`:
    - both `delivery.paste` and `delivery.submit` **fail** when its entry is missing, for another
      version, or older than this run (and not a kept pass from `state.json`, as today);
    - otherwise `delivery.paste` is judged by the entry's `pasteSafe` and `delivery.submit` by its
      `submitSafe`, so a failure in a paste scenario does not fail submission. A scenario that did
      not run leaves its set's flag false, so it fails too.

    Delivery is never `untested` for a messaged CLI in a full run, so verification cannot skip it.
- **New `daemon/tools/compat_matrix.py`, `matrix` subcommand.** It lives apart from
  `compat_capture.py`, which is a capture input (`CAPTURE_INPUTS`): a change to the matrix must not
  throw away every kept capture.
  - Arguments:
    - `--agents`: the run's selection;
    - `--versions`: the installed versions, written by `compat_preflight --versions <file>` (new;
      today `main()` drops what `prepare()` returns), not only the CLIs captured;
    - the state file;
    - the policy file;
    - the Python results file;
    - the Swift xUnit file;
    - each runner's exit code.
  - Cell verdicts:
    - `fail` if any test or turn judging the cell failed, or a mapped test is missing from the
      results (it did not run);
    - `pass` if at least one passed and none failed;
    - `untested` if no test is mapped to it, or every mapped test was skipped explicitly;
    - `unsupported` from the manifest.
  - **The runners must be complete.** A results file that is missing, older than this run, or has
    fewer results than the runner collected, or a runner that exited non-zero with no failing
    test (a build failure, a collection error, a crashed test host), or a Swift run missing a
    mapped test of its agent (a host that stopped short while another finished green exits 0),
    makes the whole run incomplete: the matrix says so, and no CLI is verified.
  - Every contract cell of a CLI whose capture `outcome` is `failed` for this version, or which has
    no capture for this version, is **`stale`**, except a cell whose capture turn failed in this
    run, which stays `fail`. A capture is recorded `passed` only once it is written; each capture
    due loses its earlier record before iTerm2 is reached, so one that never runs reads as missing.
  - It prints the table, failures first, and writes `build/compat-check/matrix.json`.
- **`compat_matrix verified` reads the matrix**, in place of `compat_capture verified`. It writes `compat/verified.json` for each selected CLI whose row
  has no `fail` or `stale`, in a complete run. `merged_verified` keeps the other CLIs' entries.
- **`compat-check.sh`:**
  - passes `--versions` to preflight;
  - no longer stops when nothing was captured: it goes on to the matrix, which shows those rows
    `stale`;
  - runs pytest with `AITERM_COMPAT_RESULTS`, Swift with the absolute `--xunit-output`, keeping
    each exit code, then `matrix`, then `verified`;
  - exits 1 when any selected CLI is left unverified;
  - prints `4/4 Verified: claude, codex · Not verified: agy (usage.limits)`.
- **`compat-check.sh --judge-only`** (new) judges the fixtures on disk, so hand-edited fixtures are
  not overwritten by a recapture. It skips preflight, capture and delivery; `matrix` takes the
  versions from the fixtures' `version.txt`, reads delivery cells, and the capture cell unless a
  capture test failed, as `not judged` rather than `stale` or `fail`, and the run never calls
  `verified`, so `compat/verified.json` is untouched. The delivery check and its verdict use the
  installed versions preflight wrote.
- **Guard test `test_compat_manifest.py`.**
  - The manifest parses, with known agents, support values and capabilities.
  - Every compat pytest has a `compat` marker naming known capabilities.
  - Every `@Test` function in the two Swift compat files appears in `swiftTests`; it reads the
    Swift sources as text.
  - No test's primary capabilities are all `unsupported` for its agent.
  - Every supported cell without a test either has an `untested` reason or is printed in the
    "untested" list.

## Files

| File | Change | Why |
|---|---|---|
| `compat/capabilities.json` | create | the schema, the support cells, the catalog mapping, the Swift test mapping |
| `app/Tests/AiTermTestSupport/CompatAgent.swift` | create | the agent a Swift compatibility run judges |
| `daemon/tools/compat_matrix.py`, `daemon/tests/test_compat_matrix.py` | create | the verdicts, the table, per-CLI `verified`; their unit tests |
| `daemon/tests/conftest.py`, `daemon/pyproject.toml` | modify | `compat` marker, results hook |
| `daemon/tests/test_compat_captures.py` | modify | markers; split the multi-capability and Claude/Codex tests |
| `daemon/tests/test_compat_manifest.py` | create | the manifest and mapping guard |
| `app/Tests/AiTermCoreTests/CompatContractTests.swift`, `app/Tests/AiTermTests/CompatTranscriptTests.swift` | modify | parametrise and split |
| `daemon/tools/compat_capture.py` | modify | the `TurnLog`, capture outcome and turns in state; its `verified` subcommand goes |
| `daemon/tools/compat_preflight.py` | modify | `--versions <file>`: write the installed versions it checked |
| `daemon/tests/test_compat_preflight.py` | modify | preflight's versions file; `--judge-only` never updates, captures or verifies |
| `scripts/compat-check.sh` | modify | preflight versions, result files and exit codes, matrix, `--judge-only`, per-CLI exit and summary |
| `scripts/test-routes.tsv`, `scripts/test-test-select.sh` | modify | route `compat/capabilities.json` and the Swift compat sources to the guard test; list the guard on the daemon readers line (it reads outside `daemon/`); teach the selector a reader of more than one path if needed |
| `scripts/README.md`, `docs/testing.md` | modify | the matrix, its verdicts, `--judge-only`, per-CLI verification |

## Proof

- Unit tests first:
  - every verdict: `pass`, `fail`, `stale`, `untested`, `unsupported`;
  - delivery: both cells failing on a missing, old or other-version entry; a paste failure failing
    only `delivery.paste`;
  - a mapped test missing from the results reading as `fail`; a short results file, a stale one
    and a runner that crashed with no failing test making the run incomplete;
  - `--judge-only` taking versions from `version.txt`, marking capture and delivery `not judged`,
    and never writing `verified.json`;
  - a capture that failed after its turns passed (a `Leak`) reading as `stale`;
  - a failed turn marking later turns not run;
  - a skipped test reading as `untested`;
  - per-CLI `verified` leaving a red or stale CLI out and keeping the others;
  - the guard catching an unmarked test, an unmapped Swift test, an unknown capability and a test
    only on `unsupported` cells.
- Drift proof, with `compat-check.sh --judge-only`:
  - Rename agy's `agent_state` in its capture. Only agy's `state.*` cell fails; the other three
    rows have no `fail`. Restore it.
  - Remove a flag from Codex's `help.txt`. Only Codex's `launch.task` fails. Restore it.
- Live run: `scripts/compat-check.sh` prints the full table. `scripts/test.sh` is green, including
  `test-test-select.sh`.

## To-dos

- [x] Confirm how the Swift 6.4 xUnit output names a parametrised case (it does not); choose the
      Swift result path (one run per agent).
- [x] Write the manifest (capabilities, catalog mapping, Swift mapping) and the guard test.
- [x] Python markers, the results hook, the split tests.
- [x] Swift parametrisation and splits; the Swift results file.
- [x] Capture outcome and turn records; `TURN_CAPABILITIES`; the delivery rule.
- [x] `matrix` join with its unit tests; per-CLI `verified`.
- [x] Preflight `--versions`; the completeness check.
- [x] `compat-check.sh` wiring, `--judge-only`, the summary; routing; drift proof; docs.
- [ ] Live run (`scripts/compat-check.sh`): updates the CLIs and spends quota, so only on request.

Part of [the harness adapters plan](../2026-12-06-harness-adapters.md).
