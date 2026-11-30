# Trim the post-2.3 additions back to their intent

## Goal

Since v2.3.0, an agent implemented several asks more broadly than intended. The real intents were small:

- Antigravity becomes a psg reviewer that runs in a background tab like Claude and Codex.
- Antigravity and Pi complete installed skills.
- Operator workers end a turn with a `Question:` instead of blocking on their own question tool.
- Helper tabs don't disturb a worker.

An audit of the five merges (6fa796e6, adae7940, 63c44053, 42730139, 567fb696) found about 1,000 removable lines and four bugs. Keep what each intent needs, remove the rest, and fix the bugs. The Antigravity reviewer itself needs nothing in AiTerm: it works through the existing `tab.create` background path. The marketplace research of 30 November covers that side, in the separate repository.

## Approach

Agreed while grilling: strip back to the intent (option 1). The background-shell merge (6fa796e6) is proportionate and stays as it is.

**Worker/helper roles become an app-side test.**
- Remove `tabRole` and `task.setWorkerSessions` from the daemon and the wire, along with `_released_tasks`, the role keying in `windows.py`, `reconcileWorkerRoles`, the `worker:` parameter through `DaemonCommands`/`DaemonClient`/`TaskLauncher`/`SignalWorkerIO`, and the role exclusions in `resolver.py` and `status.py`.
- Disjoint key namespaces replace role keying: `SignalWorkerIO` creates an Operator extra tab with the daemon tab key `worker:<key>` (the saved `ExtraTab.key` stays the Operator's name; `workerTabs` matches on the prefixed key). The prefix never crosses the Operator's boundary: `OperatorDigest`'s `WorkerLine.tab`, `run_status` and every tool lookup use the unprefixed name, through one helper beside the predicate that adds and strips it. A workflow's own key never carries the prefix, so the daemon's existing per-window key deduplication keeps a helper and an extra worker of the same name apart, and each retry returns its own tab and runs its command once.
- In place of roles, one predicate on `TaskItem`: while the task is under the Operator, a session is a helper when it is tagged with the task and has a tab key without the `worker:` prefix. Without a `signalTask` (an ordinary task, or after Take Over) nothing is a helper, so formerly registered extra workers stay ordinary tabs. An extra tab live across the upgrade has an unprefixed key and reads as a helper until it closes; that is accepted.
- Take Over keeps revoking in-flight deliveries: instead of `task.setWorkerSessions`, it calls the existing `session.setOwnership` with the raised generation for each of the task's live sessions.
- Context isolation moves to a role-free rule in `status.py`: a keyed tab's context reading applies to that tab only, and is neither spread to nor taken from its same-agent siblings.
- Use the predicate where `isHelper` is read today:
  - the work card, the usage row and session contexts in `SidebarModel`/`SessionContexts`;
  - `WorkerTabs`, `OperatorDigest`, `AppState+Conversations` and `SignalWorkerIO`.
- Drop the six filters in `ProjectSignals`/`ProjectSignalWatch`: they are dead.
- A helper on the card reads "Background task", never its raw key.
- Reverting the resolver restores the directory and pin fallbacks for Claude workers. That fixes the placement regression.
- The wire goldens return to their pre-63c44053 shape. This is a deliberate protocol change, recorded in the wire `PROVENANCE.md`.

**Keep from 63c44053:**
- The question policy: Codex's `request_user_input` off, the Antigravity `ask_question` deny, and the worker `Question:` text.
- The Claude shim's `--plugin-dir` fix, and `pi` in the shim list.

**Remove from 63c44053:**
- `staged_command.py` and its `windows.py`/`service.py` wiring: no caller sends a long command.
- The `aiterm-headless-helper` `ITERM_SESSION_ID` and `AITERM_WORKER_ENTRY`, with their `hook_router.py` handling.
- The Claude PID-ownership shortcut.
- The fixture-only `test_worker_question_capture`.
- Restore the `tab.create` row in `docs/daemon-protocol.md`.

**Operator brief bug.** Restore "Never use AskUserQuestion." in the Operator's hard limits: its launch doesn't deny that tool, so the brief is its only guard. Keep the workflow-agnostic wording elsewhere. Update `brief.md` deliberately, with provenance.

**Skill autocomplete (adae7940): keep native discovery, drop the Pi re-implementation.**
- Keep `agy plugin list` and Pi `get_commands`.
- Remove:
  - `PiSkillSettings` and its trust, prospective-worktree and `enableSkillCommands` logic;
  - the `PI_CODING_AGENT_DIR` support and `Harness.piSkillRoots`;
  - the `OperatorSkills` shared-plugins overload;
  - the env-gated `installedSkillInvocations` test;
  - the PTY menu capture with its trust scenarios and `menus.json`;
  - the standalone `capture-skills` subcommand. The full capture keeps the skills hook.
- Pi's project skills come from disk, as Claude's and Codex's do. Pi's own RPC applies its trust rules.
- Fix two fragilities:
  - A Pi skill with an unknown `scope` is skipped instead of voiding the whole reply.
  - A reload for the same harness (the prompt step reappearing, a review checkout changing) keeps the suggestions already shown until the new list lands. A harness switch still clears them, so one harness's skill names never show in another's editor.

**New Review leftovers (42730139/567fb696), tests and docs only.**
- Restore the two weakened `ReviewInTaskTests` assertions and the `/code-review` snapshot prompt.
- Drop:
  - the unused `RaceFixture` parameter;
  - the `deliveryFails` parametrization;
  - the duplicate `checkoutPreparesTheBranchBeforeTheReview`;
  - `ReviewLaunchTests`, except its form-to-daemon regression guard;
  - the doubled exit-status case in `test_service.py`.
- Align the review error wording with "Opened a tab, but its agent didn't start: …".
- Fix the `docs/configuration.md` paragraph.

**Plans.**
- Mark `2026-11-27-read-only-manual-reviews.md` superseded.
- Cut the process log out of `2026-11-28-interactive-new-review.md`.
- Add a one-line pointer to this plan in `2026-11-27-workflow-agnostic-workers.md` and `2026-11-27-harness-skill-autocomplete.md`.

## Files

- **Modify (daemon)**: `models.py`, `sessions.py`, `iterm_bridge.py`, `windows.py`, `service.py`, `resolver.py`, `hook_router.py` and `status.py` in `daemon/aitermd`: remove roles, staging and the helper ID.
- **Remove**: `daemon/aitermd/staged_command.py`.
- **Modify (wire)**: `daemon/tests/wire/` goldens, `manifest.json` and `PROVENANCE.md`; `daemon/tests/test_wire_contract.py` (drop the `task.setWorkerSessions` call); `app/Tests/AiTermCoreTests/WireContractTests.swift`. Deliberate recapture.
- **Modify (role-asserting daemon tests)**: `daemon/tests/test_models.py`, `test_sessions.py`, `test_iterm_bridge.py`.
- **Modify (app daemon client)**: `DaemonTypes.swift`, `DaemonProtocol.swift`, `DaemonCommands.swift` and `DaemonClient.swift` in `app/Sources/AiTermCore/Daemon`, plus `app/Tests/AiTermTests/RecordingDaemon.swift`.
- **Modify (helper test)**: `WorkerTabs.swift` gains the predicate. Its call sites change in `SidebarModel.swift`, `SessionContexts.swift`, `OperatorDigest.swift`, `AppState+Conversations.swift`, `SignalWorkerIO.swift`, `ProjectSignals.swift`, `ProjectSignalWatch.swift`, `RowWindows.swift` and `TaskLauncher.swift`.
- **Modify (guard)**: `WorkerGuardLaunch.swift`: drop the helper ID and entry flag; `WorkerGuardLaunchTests.swift` loses its helper-ID assertions.
- **Modify (brief)**: `OperatorLaunch.swift`, plus `brief.md` and `PROVENANCE.md` in the operator-signals fixtures.
- **Modify (skills)**: `NativeSkills.swift`, `SkillCatalog.swift`, `Harness.swift`, `Harness+Agents.swift`, `LoginShellLocator.swift`, `OperatorSkills.swift`, `CreationModel.swift`, `AppController+Signals.swift`, `daemon/tools/skill_capture.py` and `daemon/tools/compat_capture.py`.
- **Remove (skills)**: `daemon/tests/fixtures/compat/pi/skills/menus.json`.
- **Modify (tests)**: `SkillCatalogTests`, `CompatContractTests`, `test_compat_capture.py`, `test_compat_captures.py`, `ReviewInTaskTests`, `ReviewLaunchTests`, `TaskWorkflowTests`, `ReviewCreationModelTests`, `RaceFixture`, `SheetSnapshots.swift`, `test_service.py`, `test_resolver.py`, `test_status.py` and the Swift worker/digest/card tests that assert roles.
- **Modify (docs)**: `docs/daemon-protocol.md`, `docs/configuration.md`, `docs/operators.md`, `docs/architecture.md` and `docs/testing.md`, plus the four plans above.
- **Create**: `docs/plans/2026-11-30-post-2-3-cleanup.md` (this plan).

## Proof

- **Helper test first:**
  - An Operator task with a main worker, one registered extra tab and one unregistered keyed tab running a headless agent.
  - The keyed tab is neither the first worker nor an extra tab, isn't in the digest, holds no turn, wakes nothing and isn't remembered for reopen.
  - It shows once on the card as "Background task".
  - The registered extra tab still counts.
  - Convert the existing role tests in `test_service.py`/`test_resolver.py` and the Swift worker/digest/card suites to this.
  - Keep `test_worker_and_helper_can_retry_the_same_tab_key` in substance: an Operator extra tab `review` and a workflow tab `review` in the same window, both creation orders, each retry returns its own session and runs its command once.
  - The digest lists an extra worker as `review`, and `message_task`/`answer_worker` addressed with that advertised name reach it.
  - Take Over with a live extra worker: afterwards it is an ordinary tab (not a helper), and a delivery paused between paste and Enter is refused with `ownership`.
  - A same-agent keyed tab's context reading leaves the worker's context unchanged (`test_status.py`).
- **Claude placement:** a resolver test where the PID scan finds nothing, and the worker's first hook still lands on its tab through the directory fallback.
- **Brief:** `SignalOperatorContractTests` with the restored sentence. Golden and provenance edited by hand, not regenerated.
- **Wire:** `WireContractTests` and `daemon/tests/test_wire_contract.py` green against the deliberately recaptured goldens.
- **Skills:**
  - `SkillCatalogTests` keeps the Antigravity qualified-name, collision and stale-result cases.
  - A new case: an unknown Pi scope keeps the other skills.
  - A new case: a reload for the same harness keeps the previous list until its own lands.
  - `CompatContractTests` against the trimmed fixtures. Native skill goldens are not regenerated beyond deleting `menus.json`.
- **New Review:** the form-to-daemon guard and the restored assertions. The `/code-review` snapshot prompt is restored in source; no capture draws prompt text, so all PNGs stay byte-identical (`scripts/snapshots.sh`, offscreen and hosted, compared with 63c44053).
- **Gate:** `scripts/test.sh` before each commit; the full suite (`scripts/test.sh all`) before merge.
- **Real app (maintainer):** run an Operator signal whose worker runs `/psg:adversarial-review` with Codex and Antigravity. Expect:
  - the review tabs show on the card as "Background task";
  - the worker's turn and the Operator's wakes are unaffected;
  - the tabs close when done.

## To-dos

- [x] Restore "Never use AskUserQuestion." in the Operator brief, with golden and provenance.
- [x] Prefix Operator extra-tab daemon keys with `worker:`; add the app-side helper predicate (Operator tasks only) with its tests; switch every `isHelper` reader to it; label the card "Background task".
- [x] Remove the roles from the daemon, the wire and the app client, plus `reconcileWorkerRoles`. Take Over revokes through `session.setOwnership`; keyed tabs keep their own context. Recapture the wire goldens deliberately, update the role-asserting daemon tests, and restore the resolver fallbacks, with the placement test.
- [x] Remove the staged commands, the helper `ITERM_SESSION_ID`/`AITERM_WORKER_ENTRY`, the Claude PID-ownership shortcut and the fixture-only capture test. Restore the `daemon-protocol.md` row.
- [x] Remove the Pi trust/settings/agent-dir logic, the shared-plugins overload, the env-gated test and the extra capture tooling. Fix the unknown-scope and suggestion-blanking cases.
- [x] Clean up the New Review test and doc leftovers, and align the error wording.
- [x] Mark or trim the superseded plans; run the full gate.

## Plan review

Three rounds with Codex · gpt-6.1-sol · high, chosen by the user. Round 1 raised four Important findings, all fixed in this plan:
- Take Over keeps revoking in-flight deliveries through `session.setOwnership`.
- The helper test applies only to tasks under the Operator.
- A keyed tab keeps its own context reading.
- The role-asserting tests are now listed.

Round 2 raised one Important finding: a helper and an extra worker could share a key. Fixed with the `worker:` key namespace and the both-orders retry test. Round 3 raised one Important finding, that the prefix must not leak into the Operator's names. Fixed with the stripping helper and an addressing test. Final verdict: ready with fixes, all applied. No findings remain open.
