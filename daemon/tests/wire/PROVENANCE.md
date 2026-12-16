# Wire extension · 15 November 2026

Re-captured deliberately for the daemon to-do of the Operator signals plan, after `ee24a0ff`.
`SessionInfo.contextTokens` adds this conversation's current input count, nullable when unknown.
The scripted synthetic daemon records 39,239 tokens on its Claude worker and null on other
sessions. The app still decodes a session that omits the key; strict producer/consumer field
parity remains enabled. Names and other values retain the existing scripted capture.

Capture: from `daemon/`, `AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py`.
Then run the producer normally and the app's WireContractTests. No live account or iTerm2 is used.

Activation adds `session.closeIdle`, a generation- and conversation-checked idle worker handover.
Only its new reply frame and the method manifest were captured; existing frames are unchanged.
The scripted reply refuses unsent input. Delivery adapter tests separately prove safe closure,
sibling preservation and refusal for work, ownership, conversation, typing and permission changes.

On 15 Nov 2026 the Signal activation/deletion deliberately added `generation: 1` to the
`operator.request` event. Register and revoke now require the single Operator's generation;
per-run tokens are retired. The existing capture driver produced this frame through the real
socket and HTTP route. Every other previously captured frame stayed byte-for-byte unchanged.

On 17 Nov 2026, greenfield refactor step 1g removed `model`, `reasoning`, `title`,
`subagentsWrittenAt` and `slashCommands` from every session, and `session.prompt` and
`session.dismissStartup` from the manifest and reply fixtures. Re-recorded with
`AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py` through the synthetic
Service and FakeIterm; no live account or iTerm2 used. All other frames retain their bytes.

On 17 Nov 2026, greenfield refactor step 1j renamed `runId` to `operatorId` in the
`operator.request` event and the `operator.register`/`operator.revoke` params. Re-recorded with
`AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py` through the synthetic
Service and FakeIterm; no other frame changed and no live account was used.

On 17 Nov 2026, 6a of the greenfield refactor replaced `background` and `displayWork` (with
`legacyIndex`) by one ordered `work` list whose items carry `holdsTurn`; re-captured with the same
scripted run (`AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py`, the
synthetic Service and FakeIterm, no live account or iTerm2). Only the session payloads changed, in
`event.session.opened`, `event.session.changed`, `reply.sessions.list` and
`reply.workspace.snapshot`; the snapshot's working Claude tab now lists its Stop's subagent with
`holdsTurn` and leaves out the Stop's shell, which no reader shows while that turn works.

On 18 Nov 2026, the background-card change deliberately added optional `displayLabel` to work
items. The synthetic snapshot gives its existing review item a display label while preserving
raw `text` and `holdsTurn`; only `reply.workspace.snapshot.json` changes. Re-captured through the
same synthetic Service/FakeIterm producer with `AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest
tests/test_wire_contract.py`; native-reader enrichment is covered separately. No compatibility
capture or Operator contract golden was regenerated.

On 25 Nov 2026, the idle-teammate change deliberately added `idle` to every work item: true for a
Claude Code teammate that finished its turn and waits for a message, which never holds the turn.
It is always sent, as `holdsTurn` is, so the app's stored fields match every item; the app reads a
missing `idle` as false for an older daemon. Only `reply.workspace.snapshot.json` changes, its one
work item gaining `"idle": false`. Re-captured through the same synthetic Service/FakeIterm producer
with `AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py`; the reader's
teammate states are covered by `tests/test_claude_teammates.py`. No compatibility capture or
Operator contract golden was regenerated.

On 25 Nov 2026 the project signals' Archive added `session.inputState`, a read-only answer of what a
session's input holds (`empty`, `unsent`, `unknown`). Only its reply frame (the last request, so no
earlier request id moved) and the manifest's method list were captured, with the same scripted run;
every other frame kept its bytes.

On 27 Nov 2026 the Service/FakeIterm capture added the reply for `task.setWorkerSessions`, which adopts worker sessions and releases them on Take Over. Its request follows the existing script so earlier frames keep their request IDs. Session frames gained the nullable tabRole field. The capture marks the Operator’s keyed extra tab as a worker and leaves the ordinary sessions unmarked.

On 30 Nov 2026 the post-2.3 cleanup deliberately removed worker and helper roles from the daemon:
`tabRole` left every session frame and `task.setWorkerSessions` left the method manifest and its reply.
The app now tells a helper tab apart by its tab key, and Take Over revokes deliveries through
`session.setOwnership`. Re-recorded with `AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py`
through the synthetic Service and FakeIterm; no live account or iTerm2 used. Every frame is again
byte-for-byte what it was before 27 Nov, including the extra tab's null `conversationId`.

On 8 Dec 2026, step 5 of the harness adapters plan (`docs/plans/2026-12-06-harness-adapters/5-app-adapter.md`)
deliberately changed the usage snapshot wire shape from per-vendor struct fields (`{"claude": …, "codex": …, "agy": …}`)
to one list of vendor readings (`{"readings": [{"vendor": "<agent>", "usage": …}, …]}`), omitting absent vendors and
ordered in `HARNESSES` order (`claude`, `codex`, `agy`). Re-recorded with
`AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py` through the synthetic Service and FakeIterm;
no live account or iTerm2 used. Only the four usage-bearing frames changed (`event.usage.changed.json`,
`reply.usage.get.json`, `reply.workspace.snapshot.json`, `reply.workspace.snapshot.refused.json`); `manifest.json` and
every other wire, compat, and Operator contract golden stayed byte-for-byte unchanged.

On 9 Dec 2026, `docs/plans/2026-12-09-operator-first-message-waits-for-tools.md` deliberately added the
`operator.connected` event, broadcast when an Operator chat lists its tools on `/operator`, and the
`chat_opened` wake event. The capture lists the tools right after `operator.register`. Re-recorded with
`AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py` through the synthetic Service
and FakeIterm; no live account or iTerm2 used. Only `event.operator.connected.json` is new and `manifest.json`
gained the two names; every other frame stayed byte-for-byte unchanged.

On 14 Dec 2026 the synthetic capture above added nullable `statusDetail` to sessions in
`session.opened`, `session.changed`, `sessions.list` and `workspace.snapshot`. These sessions
have no waiting reason. The only change in each session is the new null field. Separate tests
cover nonempty text and older helpers that omit the key.

On 15 Dec 2026, `docs/plans/2026-12-15-background-work-history.md` deliberately added nullable `jobs` to every
session: its background jobs as runs, for the app's task history, null until the agent's record has been read and
empty for a shell. Every work item names its run by `id` and `startedAt` and the `port` a server
listens on and `idleSince`, each null while unknown, as for the scripted one; and every session has nullable `parentJob`, the job a
helper tab was opened from, nullable `turn`, the turn its agent runs and what began it, and nullable `jobsFrom`, since
when `jobs` is complete for a large record read from its end. Re-recorded with `AITERM_UPDATE_WIRE_FIXTURES=1 .venv/bin/pytest tests/test_wire_contract.py` through
the synthetic Service and FakeIterm; no live account or iTerm2 used. These fields are the only change, in
`session.opened`, `session.changed`, `sessions.list` and `workspace.snapshot`. `tests/test_job_runs.py` covers
sessions that have runs. The snapshot itself gained `tabsRead`, whether iTerm2's tabs have been read since it
connected: true in `reply.workspace.snapshot.json`, false in its refused twin, and covered in `tests/test_service.py`.

On 16 Dec 2026 the background card added nullable `ownerLabel` to each work item. The synthetic
worker in `reply.workspace.snapshot` has no owner, so its work item gains only that null field.
The synthetic producer and Swift consumer check the same frame. Watcher tests cover the
populated label and optional job owner. Signal and Operator frames are unchanged.
