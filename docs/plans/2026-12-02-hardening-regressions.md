# Own-task helper tabs, and the hardening releases' regressions

## Goal

H03 (`2026-11-30-h03-authenticated-daemon-management.md`, commit 1544ce14) made the helper's socket
app-only. The psg adversarial-review script opened each reviewer in a background tab of its own task
(`sessions.list`, then `tab.create` with `background: true` and a `psg-review-<uuid>` key). Both calls
now answer `unauthorized`, psg falls back to a child process, and the features built on those tabs
(`2026-11-30-own-task-review-helpers.md`, `2026-11-30-reviewer-marks-on-the-row.md`) never trigger.
Restore them through one narrowly scoped capability for a task's own sessions, without reopening
management.

A sweep of all five hardening releases (H01–H05), each domain read by one reviewer and challenged by a
second model, confirmed 15 further regressions. This plan fixes 13, records 2 as accepted limits, and
lists the unverified candidates as follow-ups.

## Approach

### Decided while planning

- **The kernel identifies a helper's caller; there is no token.** iTerm2's API cannot set a session's
  environment. A token there would sit in a launch-command override that iTerm2 may save to disk, or
  be typed into the shell and show in scrollback, and an in-memory token dies with every helper restart.
  The capability is instead the caller's process ancestry: the socket peer's PID and user from the kernel
  (as `connection.authenticate` reads them), walked up through parent processes to the task session it
  runs in. Nothing secret exists, nothing reaches disk, logs or screen, restarts need nothing rebuilt,
  and the capability ends when the session ends.
- **Two methods, on the existing socket**, allowlisted as `HELPERS` beside `DIAGNOSTICS` in
  `rpc_auth.py`. Management-only stays the default for every other method, including new ones.
- **Every confirmed regression is in scope**, majors first, one slice each, each starting with a test that
  fails before its fix. Two are accepted limits (slice 14). Unverified candidates are follow-ups.
- **The app is the authority on a task's worktree**: it sends the map through one new
  management-only method, `tasks.setWorktrees`, instead of the helper guessing from a live directory.
- **Signal contract goldens stay untouched.** Wire fixtures change only for the two helper methods and
  `tasks.setWorktrees`.

### Own-task helper tabs (slice 0)

- **The app names each task's worktree.** A session's live directory is not the task's worktree: a
  person can `cd` into another repository in a task tab. The app, which owns `task.worktreePath`, sends a
  new management-only `tasks.setWorktrees {worktrees: {taskId: path}}` as a full replacement. It is sent
  the way the app already syncs state to the helper (`sendItermBackground`, `sendTitles`): `HelperLink`
  gains the send, `AppController` calls it from `helper.onAttach` and from a `workspace.onChange`
  subscription, skipping an unchanged map. Only tasks with a checkout are listed (`hasCheckout`, so an
  Operator task still awaiting its checkout is left out). The helper requires every path to be absolute
  (`bad_params` otherwise) and keeps the map in memory only; until the first one arrives, every helper
  request is `unauthorized`. The Operator's chat is not a task, so it is never in the map.
- **What a helper tab is.** A session whose `tabKey` starts with `psg-review-`. An Operator worker tab
  (`worker:<key>`) is not one; every other keyed tab counts as a helper for "may not call", matching
  `TaskItem.isHelper`.
- **Who may call.** A request to a `HELPERS` method carries the connection's kernel identity to its
  handler. A peer of another user is `unauthorized`. The helper refreshes the registry, then walks the
  peer's parent chain through the process table the helper already reads. The owning session is the
  first AiTerm session whose `jobPid` is on that chain. It must be tagged with a task in the worktree
  map, and be the task's main tab or a `worker:` tab. A project terminal, the Operator's chat, any other
  keyed tab, an unrelated process and a closed session's former child all get `unauthorized`.
- **`helper.openTab {command, cwd?}`** opens a background tab in the owning session's task window, always.
  The helper assigns the `psg-review-<uuid>` key and appends `; exit`, so the tab never stays as a free
  shell. It answers `{sessionId, tabKey}`. `cwd`, defaulting to the task's mapped worktree, must resolve
  inside that worktree after symlinks and `..`, or the request is `unauthorized`. A task holds at most 8
  live `psg-review-` tabs. `windowId`, `tabKey`, `background` and any other unknown parameter are
  `bad_params`. `command` is not restricted: its caller can already run anything in its own shell.
  When the tab opens but its command cannot be typed (`commandError` from tab setup), the helper closes
  that tab, which it opened itself and which holds nothing else, and answers `iterm_unavailable` naming
  the failure; it never types the command again. Should the close fail too, the answer is still
  `iterm_unavailable` and the stray tab is left for the person. psg falls back to a child process either
  way, so at worst a review whose text did arrive runs twice, both read-only. The command is typed only
  once the new tab's task and key are read back: iTerm2 can keep a tab whose tagging timed out, and a
  command there would run where `tabExists` and the cap cannot see it. Such a tab gets nothing typed, is
  closed when its task tag landed, and the answer is `iterm_unavailable`.
- **`helper.tabExists {sessionId}`** answers `{exists}`: true only for a live `psg-review-` tab of the
  caller's own task, false for anything else, so it says nothing about other tasks. psg polls it to
  detect a review tab that crashed.
- **Wire contract.** The manifest lists `externalMethods` apart from the app's `methods`. The app's
  contract test keeps `methods` equal to `DaemonMethod` (which gains `tasks.setWorktrees`) and asserts no
  app method is external.

### Regressions

| # | Release | Severity | Regression | Fix |
|---|---|---|---|---|
| 1 | H03 | major | A guarded delivery's Enter can submit text the person is typing: since the bridge-wide mutation lock, `send_text` may wait up to 10 s after the last check (`delivery.py` check-then-submit), and nothing checks again. The same gap sits between the pre-paste check and the paste. | The port offers an exclusive section that holds the bridge's (task re-entrant) mutation lock across a check and the send that depends on it. Delivery runs both check/send pairs inside one. |
| 2 | H04 | major | An `answer_worker` to an extra tab running another agent than the task's never arrives: `replyBaseline` looks the conversation up under `task.agent`, stores no fingerprint, and the new `stillAnswering` check fails, consuming a native approval. | The baseline uses the worker tab's own agent. |
| 3 | H04 | major | After a relaunch, every pending or dismissed worker decision is saved `.invalidated` for good: the first snapshot's `refresh()` runs before the worker reply cache is filled, so `authority()` reads the binding as changed. | A worker binding has three states: not yet known, absent, or a binding. `SignalWorkerIO` records which workers' transcripts it has read since launch; `SignalOperatorController` exposes the three-state lookup (also unknown until `tabsKnown`). `refresh()` defers judging a decision while its binding is unknown; once read, absent or different invalidates as today. Presentation, approve and `check` keep refusing while unknown. |
| 4 | H02 | major | A group-writable `~/Library/Application Support/AiTerm` (umask 002, or an existing 0775 folder) stops the helper from starting: the support root must not be group or other writable, and nothing creates or keeps it so. | The app creates the support folder 0700. The helper, before binding, removes group and other write from it when it is a real directory owned by the user. Senders still refuse an unsafe root; foreign-owned roots and symlinks stay refused. |
| 5 | H05 | minor | Every Save from the Operator tab with the Oracle off rewrites the profile, posting `didSave`: a spurious `settings_changed` wake, and H04's observer invalidates pending and approved decisions. | Confirming the Oracle off writes only when no profile has been saved yet. |
| 6 | H05 | minor | Confirming the Oracle off in the same Save as a new Claude default in Settings › Agents pins the Operator to the old default: the Operator profile is saved before the agents' defaults. | Agents' defaults are saved first, and the first write of an unsaved profile whose model and reasoning were left alone takes its model from the current default. That covers confirm-off and any other first Save (Instructions only, say), which had the same bug. |
| 7 | H05 | minor | Behind a version-manager shim, an upgraded Claude Code still reads as the cached old version, and the launch check (needs 2.1.295) refuses the Operator until AiTerm restarts. | A cached version below the requirement is read again without the cache before the Operator is refused. |
| 8 | H03 | minor | A missing checkout's cleanup refused with `not_owned` (a Cmd+T tab published before its tag landed) never retries: the stored ownership view does not change when the tag is written. | A refused cleanup also retries on a bounded backoff, not only when the view changes. |
| 9 | H03 | minor | Remove Terminal refuses terminal windows opened before 2026-10-11, which carry `aiterm_project` but no `aiterm_terminal`. | A session with the owner's project tag and no terminal tag matches the terminal owner only while no session in that window carries a terminal tag. |
| 10 | H02 | minor | A large Operator tool result is answered "helper unavailable": results carry their content twice, so a reply within the 1 MiB RPC frame can exceed the client's 1 MiB response cap. | The text copy is JSON inside JSON, so escaping can multiply it well past twice: an 800 KB frame can become a 3.4 MB reply. The client's response cap is derived from the worst-case encoding of a full frame (non-ASCII, control characters and quotes, escaped twice) and stated beside `MAX_FRAME_BYTES`; the tool result's wire shape does not change. |
| 11 | H02 | minor | One stdio line over 1 MiB ends the bridge for the rest of the agent session, and every later Stop is lost. | The oversized line is discarded to its end, answered `message too large`, and reading continues. |
| 12 | H02 | minor | Repair cannot recover once the Python it found was removed, until AiTerm restarts: the harness drivers keep their first runtime. | The drivers and test client are rebuilt when the runtime they hold is no longer usable. |
| 13 | H01 | minor | A GitLab host typed percent-encoded saves a record that never loads: the stored host is decoded Unicode, the decoder rebuilds punycode and rejects the mismatch; saving a confirmed legacy key for such a host loses the reuse offer too. | A host has one canonical spelling: `URL.comparableHost` yields the ASCII (punycode) form for Unicode and percent-encoded names alike. Storing the record and `CredentialOrigin.matches` then agree on load, and redirect checks use the same form. |

### Accepted limits and follow-ups (slice 14)

- **Accepted:** a home path of 51–55 bytes puts the hook socket over the 104-byte limit (fixing it moves
  the socket every integration names). Typing a port into a ready card one key at a time clears its
  token, since each partial port is another origin (fixing it changes when Settings clears a token).
  Both are written down where a reader meets them: the README's Hook HTTP section and the H01 plan.
- **Follow-ups, unverified:** Claude's async Stop hooks killed at session teardown; a malformed foreign
  hook entry making the Claude probe report outdated; repeated Keychain prompts after a denial;
  worker-decision invalidation on reconnect and from tabs opened by hand; `versionCompatible` false after
  a relaunch while the Operator has no work; Merge when ready asking twice; the delivery-check tool's
  windows getting AiTerm's look; an iTerm2 window with no tabs failing every guarded close.

## Files

| File | Change | Why |
|---|---|---|
| `daemon/aitermd/rpc_auth.py` | modify | `HELPERS` allowlist beside `DIAGNOSTICS` |
| `daemon/aitermd/rpc_server.py` | modify | `HELPERS` without authentication; their handlers get the connection's kernel identity; another user refused |
| `daemon/aitermd/helper_tabs.py` | create | worktree map, owning-session lookup, worktree check, cap, `helper.openTab`, `helper.tabExists`, `tasks.setWorktrees` |
| `app/Sources/AiTermCore/Daemon/DaemonProtocol.swift`, `DaemonCommands.swift`, `DaemonClient.swift` | modify | `tasks.setWorktrees` |
| `app/Sources/AiTerm/HelperLink.swift`, `AppController.swift`, `app/Sources/AiTermCore/Tasks/TaskItem+Checkout.swift` | modify | the map of tasks with a checkout, sent on attach and on each workspace change that alters it |
| `daemon/aitermd/windows.py` | modify | the helper-tab path on tab creation (background, helper-assigned key, `; exit`), tagged with the caller's task rather than the window's |
| `daemon/aitermd/service.py` | modify | register the helper methods |
| `daemon/aitermd/delivery.py`, `iterm_port.py`, `iterm_bridge.py` | modify | exclusive check-and-send section (1); legacy terminal owner (9) |
| `daemon/aitermd/hook_client.py` | modify | support-root tightening (4), response cap (10), oversized line (11) |
| `app/Sources/AiTerm/Operators/SignalWorkerIO.swift` | modify | baseline under the tab's agent (2) |
| `app/Sources/AiTerm/Operators/OperatorUserDecisions.swift`, `SignalOperatorController.swift`, `SignalWorkerIO.swift` | modify | three-state worker binding (3) |
| `app/Sources/AiTerm/Operators/OperatorSettingsModel.swift`, `app/Sources/AiTerm/Views/SettingsView.swift` | modify | confirm-off writes once, save order (5, 6) |
| `app/Sources/AiTermCore/Agents/AgentVersions.swift`, `app/Sources/AiTerm/Operators/OperatorPorts.swift`, `OperatorChat.swift` | modify | uncached re-read before refusing (7) |
| `app/Sources/AiTerm/TaskTeardown.swift` | modify | refused cleanup backoff (8) |
| `app/Sources/AiTermCore/Harnesses/HarnessService.swift` | modify | rebuild drivers on an unusable runtime (12) |
| `app/Sources/AiTermCore/HTTPJSON.swift` | modify | one canonical host spelling (13), which `IntegrationCredential.swift` already reads |
| `app/Sources/AiTermCore/StateStore.swift`, `app/Sources/AiTermCore/Daemon/DaemonSupervisor.swift` | modify | support folder created 0700 (4) |
| `daemon/tests/test_helper_tabs.py` | create | slice 0's cases |
| `daemon/tests/test_rpc_auth.py`, `test_wire_contract.py`, `tests/wire/*` | modify | allowlist stays exact, management denied, helper reply fixtures, `externalMethods` |
| `app/Tests/AiTermCoreTests/WireContractTests.swift` | modify | `methods` versus `externalMethods` |
| Daemon and app test suites of slices 1–13 | modify | one failing-first test per slice |
| `daemon/README.md`, `docs/daemon-protocol.md`, `docs/architecture.md` | modify | drop "psg falls back"; document the helper methods, `tasks.setWorktrees`, the caller rule and the path-length limit |
| `docs/plans/2026-11-30-own-task-review-helpers.md`, `2026-11-30-reviewer-marks-on-the-row.md`, `2026-11-30-h01-integration-credential-origins.md` | modify | superseded notes point here; the typed-port limit |

## Proof

- **Slice 0**, with `FakeIterm` and an injected process table: a caller descended from a task's main tab,
  or from its `worker:` tab, opens a background helper tab in that task, keyed `psg-review-…`, its command
  ending `; exit`, and `tabExists` sees it until it closes. `unauthorized` for an unrelated process, a
  closed session's former child, a project terminal, the Operator's chat, a helper tab, another user, a
  task missing from the worktree map (and every request before the first map), a `cwd` outside the
  mapped worktree (also through a symlink or `..`, and when the caller's shell has `cd`'d into another
  repository), and every management method from an otherwise valid caller, `tasks.setWorktrees`
  included. A caller in another task opens only in its own, and `tabExists` is false for the first
  task's helper and for a `worker:` tab. `bad_params` for `windowId` or `tabKey`; the cap counts only
  `psg-review-` tabs. A command that cannot be typed closes the new tab and answers `iterm_unavailable`,
  with the command sent once; a failed close still answers `iterm_unavailable`. A tab whose tags did not
  land gets nothing typed and answers `iterm_unavailable`. A tab dragged into another task's window opens
  helpers of its own task. `tasks.setWorktrees` with
  a relative or empty path is `bad_params`. Through the app's
  composition with `RecordingDaemon`: the map is sent on attach and again on reconnect, follows a task
  added, moved or removed, is not resent when unchanged, and leaves out a task without a checkout.
- **Slices 1–13:** each test named in its row fails before the fix and passes after: a held lock with
  typing in the gap gives `partial`; a Codex extra tab on a Claude task gets its answer; a relaunch keeps
  Approve Once usable once the worker's replies are read, it stays refused while unknown, and a
  question that disappeared or changed still invalidates; a 0775 root is tightened and the
  helper binds; a second unchanged Save posts nothing; the new Agents default reaches the Operator; a
  stale cached version opens the Operator after an upgrade; a tag written after a refusal lets cleanup
  close; a legacy terminal window closes while a foreign terminal tag still refuses; a full-frame tool
  result of worst-case content (non-ASCII, control characters, quotes) passes; a request after an
  oversized line is answered; `install()` succeeds after the interpreter is swapped; a percent-encoded,
  a Unicode and a punycode spelling of one host save, load and match each other, and a redirect check
  agrees.
- **Gate:** `scripts/test.sh` before each commit; before merging, a full green `scripts/test.sh all`.
  Signal contract goldens confirmed byte-identical.
- **Live:** an opt-in `AITERMD_LIVE=1` test checks the `jobPid` ancestry from a process in a real iTerm2
  session. After install, the maintainer runs a psg review in a task: the row shows the background ring
  and the reviewer marks.

## The request psg sends

Connect to `~/Library/Application Support/AiTerm/aitermd.sock`, one JSON line per request, with no
`connection.authenticate`:

```
→ {"id":1,"method":"helper.openTab","params":{"command":"node '/…/adversarial-review.mjs' … --here","cwd":"/abs/worktree"}}
← {"id":1,"result":{"sessionId":"<iTerm2 session id>","tabKey":"psg-review-<uuid>"}}
→ {"id":1,"method":"helper.tabExists","params":{"sessionId":"<id>"}}
← {"id":1,"result":{"exists":true}}
```

psg drops `sessions.list`, `tab.create`, its own key and its `; exit`. It falls back to a child process
on `unauthorized`, `unknown_method` (an older AiTerm) or `iterm_unavailable`, and keeps treating a
failed poll as a live tab.

## To-dos

- [x] 0. Own-task helper tabs: allowlist and kernel identity, `tasks.setWorktrees` from the app, owning session, `openTab`, `tabExists`, wire contract
- [x] 1. Delivery check and Enter under one lock hold
- [x] 2. Worker reply baseline under the tab's agent
- [x] 3. Worker decisions survive a relaunch
- [x] 4. Support folder 0700, tightened before binding
- [x] 5. Confirm Oracle off writes once
- [x] 6. Agents' defaults saved before the Operator profile
- [x] 7. Uncached version re-read before refusing the Operator
- [x] 8. Refused cleanup retries on a backoff
- [x] 9. Legacy terminal windows close
- [x] 10. Response cap allows a doubled tool result
- [x] 11. Oversized stdio line no longer ends the bridge
- [x] 12. Harness drivers rebuilt on an unusable runtime
- [x] 13. One canonical host spelling for credentials and redirects
- [x] 14. README, protocol doc, plan notes, accepted limits; opt-in live test; full gate
