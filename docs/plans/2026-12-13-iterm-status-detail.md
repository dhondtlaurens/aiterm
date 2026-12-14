# Show why an agent needs input

## Goal

Hovering over a task, review or terminal's amber status ring should explain what its
agent is waiting for when iTerm2 has a reason. VoiceOver should read the same reason.
Keep the current row height, click behaviour and background work. The agreed scope is
the waiting reason alone. Rich tabs, changes to iTerm2 profiles, dependency upgrades
and version-aware delivery checks are outside this plan.

## Approach

### A short, optional explanation

The [iTerm2 3.7.10 assessment](../research/2026-12-13-iterm2-3-7-10.md) found that
iTerm2 publishes the current tab status's detail as a session variable. It can be
the program's own words, a localized description of a permission request, question
or login, or absent. The pinned client can request it by name. The assessment used
the release source and simulated replies. The installed iTerm2 was 3.7.9.

Read `statusDetail` beside `status` in the same variable request per session. Keep
the ownership indexes and adapter variable slice correct. Accept a nonempty string,
collapse whitespace to one line, remove control and directional override characters,
and limit the result to 240 Unicode code points including an ellipsis. Use plain text
even for a command, link or markup. Ignore blank, non-string and unset values.
Do not parse the language, use terminal colours or require an iTerm2 version check.

Use the existing program-status classifier. Only an agent in a task or project
session with a current terminal status of waiting and an independent AiTerm state
of needs input may supply a reason. Keep the comparison log free of detail. Never
use this text to change state, authorize input, notify, change ownership, drive
the Operator or populate prompts, diagnostics or saved workspace data.

Carry the explanation as nullable `statusDetail` on every live session payload.
Send null when absent. Swift decodes an omitted key from an older helper as nil.
Existing clients can ignore the new key. Keep strict field parity between the
current producer and consumer. No protocol version change, workspace migration
or Signal fixture change.
Update a changed reason even when the status stays the same. A repeated value or
churning working text must produce no additional change event.

Have the registry own the current explanation. Keep the last terminal observation
separate from the published value. Before awaiting the terminal snapshot, capture
the current wait generation per session. Advance it on wait boundaries, owner,
agent or process changes, conversation replacement and disconnect. Learning
the first conversation ID for an unchanged process is initial discovery. Keep
the current wait and admit its unchanged detail. Only a different ID replacing
an already known ID counts as a conversation replacement. Reconcile against the
current generation after the status pass, merging affected IDs into the tick's
existing change publication. When identity or state changes during a read,
wait for the next consistent sample. Clear on leaving needs input,
including hook changes between polls, and on missing or conflicting terminal
evidence. Invalidate previous samples on conversation or process replacement,
loss of ownership, close and disconnect. Discard samples taken before an intervening
change of wait or identity. After a reused session changes identity, suppress an
unchanged old waiting message until the terminal clears, changes status or supplies
different detail. Prefer omitting an uncertain explanation. Without a terminal
turn ID a stale report indistinguishable from a fresh one cannot be proven current.
Clear published explanations on failed snapshot reads, too. A timeout can
leave iTerm2 connected and happens before the tick's current publication block.
Include the snapshot read in the protected region. On failure collect the IDs
whose visible detail was cleared and publish one `session.changed` per affected
session from the registry in the tick's finalization, then propagate the original
failure. The snapshot and list handlers can return the last known registry after
such a failure. Keep the rest of that fallback intact. Repeated failures with no
reason left should send nothing. Use the same clear-and-publish path on disconnect.
On the app side gate the ring card and spoken reason
on the helper's observed connection as well, since losing its socket can leave
the last sessions on screen without an iTerm2 disconnect event.

### One card on the existing ring

Before Swift changes, compare a separate waiting section with a compact combined
card in the local design-system Proposals tab and agree the presentation. Prefer
a distinct **Needs input** heading with an agent mark and one reason, followed by
the existing background section if it has jobs. The reason is separate from the
job list and its counts. Use existing palette, type and spacing tokens at all
three sidebar scales. Truncate long lines in the card, expose the bounded text in
help and VoiceOver, and keep the panel within the viewport with scrolling when
needed. Avoid covering the status ring. A reason alone can open the card.

Use each row's existing session membership. Ignore helper tabs for task status.
For personal tasks and terminals prefer the active asking agent, then the first
asking agent in tab order with stable pane ties. For Operator tasks use the asking
worker the existing row action would bring forward. Include the ordered keys of
non-failed extra worker tabs in `SidebarProjection.DrawnTask.Driven`, so changing
those keys alone refreshes the choice. Choose the agent before looking
for detail so a sibling's message cannot stand in. Preserve Operator questions,
blocked reasons, removal and missing-worktree messages. An Operator-only wait,
the Operator chat row or a shell cannot manufacture an agent reason.

Resolve the visible and spoken explanation from the same eligible row data.
Keep existing job labels, counts, order and accessibility text. Suppress stale
detail while disconnected, during teardown and when the row disappears. Refresh
an open panel in place as detail or jobs change. When the reason clears, keep the
jobs if present and otherwise dismiss. Retain the current hover delay, focus,
click-through to row activation, context menu and mutual exclusion with signal
cards. Without a reason the existing UI stays as it is. Use the same literal
text for accessibility and display. Keep the existing spoken job list intact
even if the terminal message happens to contain a job's name.

## Files

All paths below are modifications unless marked for creation.

| Area | Files and purpose |
|---|---|
| Design | `docs/design/design-system.html` for the proposal before Swift. Agree the local review or publishing route first. After implementation remove only this proposal, sync the Components entry and examples to the shipped card and update `docs/design/ui-patterns.md` for eligibility, layout, scrolling and accessibility. |
| Daemon read | `daemon/aitermd/iterm_bridge.py` and `models.py` for the batch, bounded raw value and optional session field. |
| Lifetime | `daemon/aitermd/sessions.py` and `service.py` for eligibility, invalidation and publication. Register the service's own disconnect callback on the existing port before supervisor startup. Reuse the classifier in `program_status.py`. |
| Core | `app/Sources/AiTermCore/Daemon/DaemonTypes.swift` for optional decoding and `Sidebar/SidebarModel.swift` for task and terminal projection. |
| App | Under `app/Sources/AiTerm/`, update `LiveSessions.swift`, `SidebarProjection.swift` and `SidebarRowValues.swift` for live data, open-card lookup and spoken detail. Update `Views/SidebarRows.swift`, `Views/BackgroundCard.swift` and `Views/BackgroundCardPresenter.swift` for the ring, card content, anchor, size and visibility. |
| Examples and docs | `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` for seeded examples. `docs/daemon-protocol.md`, `docs/status-model.md` and `docs/configuration.md` for optional data, limits and discovering the hover. |
| Daemon tests | Under `daemon/tests/`, extend `fake_iterm.py`, `test_iterm_bridge.py`, `test_models.py`, `test_sessions.py`, `test_service.py` and `test_program_status.py` for sampling, transitions and isolation. |
| Wire | Under `daemon/tests/wire/`, update `event.session.opened.json`, `event.session.changed.json`, `reply.sessions.list.json` and `reply.workspace.snapshot.json` for the deliberate nullable field addition. Record it in `PROVENANCE.md`. |
| App tests | Under `app/Tests/`, extend `AiTermCoreTests/DaemonTypesTests.swift` and `SidebarModelTests.swift`. In `AiTermTests/` extend `SidebarProjectionTests.swift`, `RowAccessibilityTests.swift`, `BackgroundCardTests.swift`, `BackgroundCardPresentationTests.swift` and `SidebarRowRedrawTests.swift`. |

## Proof

- Check the single-request variable list with all adapter fields, older nulls,
  malformed values, multiline and very long text, Unicode, control characters
  and literal markup. Update the variable maps in the snapshot and ownership
  test doubles. Verify ownership reads still address the same fields.
- Exercise complete fake-daemon ticks and hook events. Cover waiting before and
  after a hook, mismatches, changing only the reason, leaving and re-entering a
  wait, a replacement process or conversation, a moved tab, disconnect, reconnect,
  failed reads and closure. Check snapshots, session lists and events, including nulls
  and event counts. Assert no detail in shadow output, logs or Operator payloads.
- With a live fake client already showing a reason, fail a snapshot without
  disconnecting. Assert one immediate clearing event, no duplicate on a second
  failure, and no stale reason on a later successful read with no detail.
  Bind an agent's first conversation ID midway through a wait and verify that
  unchanged detail survives. Replace that ID and verify stale text stays hidden.
- Decode missing, null and present fields. Cover two asking tabs, split panes,
  helper exclusion, terminal window isolation, an Operator worker versus a question,
  competing captions and VoiceOver. With two waiting workers keep the sessions
  unchanged and reorder or fail an extra worker in the workspace. The displayed
  reason must follow the worker the click would select. Verify unrelated rows
  avoid redraws.
- In the same step as the session schema change, update the Swift session type
  and deliberately capture the four session frames with the synthetic producer
  described in `daemon/tests/wire/PROVENANCE.md`. Inspect the diff for only the new
  key. Run the producer again normally, Swift `WireContractTests` and the existing
  Signal contracts. Preserve strict field checks, Signal and Operator goldens and
  all unrelated captures. Test a nonempty value separately on both sides.
- Render reason alone, reason with jobs, long text and jobs alone. In a hosted
  list test a live change, a disappearing reason, a small viewport, all scales,
  scrolling and first-click activation without taking keyboard focus. Compare
  before and after images from `scripts/snapshots.sh`, including hosted captures
  with `AITERM_SNAPSHOT_HOSTED=1`. Run `scripts/test.sh` before each commit and
  the repository's full-suite proof before merge.
- A live check is opt-in. On 3.7.10 compare permission, login and question waits
  with the actual CLI and watch the reason clear on response. Confirm an older
  iTerm2 still shows the existing card. No live agent sessions in the normal gate.

## To-dos

- [x] Draw and select the waiting-only and mixed card presentation before Swift. Chose A with a separate **Needs input** heading.
- [x] Read and normalize the detail in the existing daemon batch with bridge tests.
- [x] Publish only eligible reasons and clear them across the session lifecycle.
      Include Swift decoding, session frames, both wire suites and protocol documentation.
- [x] Project the reason into the correct row and VoiceOver with tests.
- [x] Extend the hover card, presenter and examples, verify the hosted UI, update
      user and UI pattern documentation, remove the shipped proposal and sync
      the Components reference.
