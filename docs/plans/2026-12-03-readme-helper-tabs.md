# Document background helper tabs in the README

## Goal

Document in `README.md` how an external tool, reviewer or script running inside an AiTerm task tab can open a background helper tab in that task, check whether it is still open, handle refusals cleanly, and coordinate completion — including a minimal Node.js example, a shell one-liner, and the minimum supported AiTerm version.

## Approach

Add a concise top-level section (`## Background tabs from other tools`) to `README.md` right after `## More ways to work` and before `## Local data`, plus a brief cross-link bullet in `## More ways to work`. Keep the README focused on what a tool author needs to integrate, and link to `docs/daemon-protocol.md#helper-tabs-a-tasks-own-process-calls` for internal enforcement details (socket permissions, frame cap, ancestor hop limit, tag read-back, per-task tab cap) rather than duplicating them in a third place. Keep the prose public-safe and tool-agnostic (mention `psg-review-<uuid>` only as the actual `tabKey` prefix AiTerm returns).

Every claim is grounded directly in AiTerm's source (`daemon/aitermd/helper_tabs.py`, `rpc_server.py`, `rpc_auth.py`, `windows.py`, `protocol.py`) and release history:

- **Version support:** available since AiTerm 3.2.3. AiTerm 3.0.0 locked the RPC socket behind app authentication (so 3.0.0–3.2.2 refuse helper calls with `unauthorized`), and builds before 3.0.0 did not have `helper.*` methods (`unknown_method`).
- **Socket and framing:** `~/Library/Application Support/AiTerm/aitermd.sock`, newline-delimited JSON, no authentication handshake required for helper methods. Requests carry `id`, `method`, and `params`; replies echo `id` with either `result` or `error` (`code` and `message`).
- **Keep-open rule and shell one-liner:** `rpc_server.py` closes the socket when the client sends EOF and drops any in-flight reply, so piping directly into macOS `nc -U` prints nothing for `helper.openTab` or `helper.tabExists`. Use a `python3 -c` one-liner (Python 3.11+ is already required by AiTerm) and explicitly document the keep-open requirement so clients using `nc -U` or `socat` avoid half-closing before the reply arrives.
- **`helper.openTab`:** takes only `command` (non-empty string) and optional `cwd` (absolute path, defaulting to the task's worktree; must stay inside that worktree). AiTerm identifies the calling task tab from the connecting process's kernel identity and parent processes (not `ITERM_SESSION_ID`), opens an unselected background tab in that task's window, keys it (`psg-review-<uuid>`), types `command; exit` into the new tab's fresh shell (so callers pass a single line without embedded newlines and do not rely on caller environment variables), and returns `{sessionId, tabKey}`.
- **`helper.tabExists`:** takes only `sessionId`, applies the same caller check, and returns `{exists}` — `true` only for a live helper tab of the caller's own task. Errors mean unknown and callers should keep polling rather than assuming the tab closed.
- **Refusals and fallback:** callers can skip the socket early when `aitermd.sock` is absent or `ITERM_SESSION_ID` is unset (clarifying that AiTerm itself checks process ancestry rather than `ITERM_SESSION_ID`). When calling `helper.openTab`, fall back to running the work in place on **any** error, connection failure or timeout, and print the reason so broken tab launches are noticed. Name the common refusal reasons (outside a non-helper tab of a task with a checkout, `cwd` outside the worktree, AiTerm older than 3.2.3, iTerm2 unavailable) and recommend a generous request timeout (e.g. 15 s) because `helper.openTab` refreshes iTerm2 first and timing out early could run the work both in the tab and in place.
- **Completion pattern:** delete any previous status file first, then ask `helper.openTab` to re-run the same tool with a flag such as `--here` (quoted for the shell). Inside the tab, write `ok` or an error line to the status file (e.g. a temp file or a path under `git rev-parse --absolute-git-dir`, which works in worktrees where `.git` is a file) before exiting. The caller polls the status file and calls `helper.tabExists` periodically (treating errors as unknown), re-checking the status file once more after `exists: false` so a tab that finished while `tabExists` was in flight is not mistaken for a lost tab.
- **Minimal Node.js example:** dependency-free example using `node:fs`, `node:net`, `node:os`, and `node:path` showing the JSON-line request/reply helper with a 15 s timeout, opening a tab with `helper.openTab` and falling back with an error message on any error, and a `tabExists` helper that treats errors as unknown.

## Files

| File | Action | Why |
| --- | --- | --- |
| `README.md` | modify | Add the `## Background tabs from other tools` section and a brief cross-link bullet in `## More ways to work`. |
| `docs/daemon-protocol.md` | modify | Align the linked helper-tabs caller rule with `helper_tabs.py` (any non-helper tab of a task with a checkout, including unkeyed ⌘T tabs and `worker:` tabs). |

## Proof

- No product code changes; run `scripts/test.sh` to verify the docs-only gate selects no suites and exits 0.
- Run the documented Node.js example and `python3 -c` shell one-liner against a local test Unix socket whose server closes immediately on client EOF (matching `rpc_server.py`) to verify framing, keep-open behavior, reply parsing, and error fallback.
- When running inside a non-helper tab of a task with a checkout and `aitermd.sock` present, prove both examples live against the real daemon with a short self-closing command (e.g. `sleep 5`, which AiTerm runs as `sleep 5; exit` so no stray tab stays open), verify `helper.tabExists` returns `true` while it runs and `false` after it exits, and verify that piping `helper.tabExists` directly into macOS `nc -U` produces empty output. If the live run cannot execute in the current environment, report it explicitly as not proven rather than skipping silently.
- Verify all markdown links and anchors added to `README.md` (including `docs/daemon-protocol.md#helper-tabs-a-tasks-own-process-calls`) resolve to real files and headings.

## To-dos

- [x] Add `## Background tabs from other tools` and a brief link from `## More ways to work` in `README.md`, covering version 3.2.3+, socket/framing and keep-open rule, `helper.openTab`, `helper.tabExists`, fall-back-on-any-error with 15 s timeout, the `--here` + delete-then-poll status-file pattern, the minimal Node.js example, the `python3 -c` one-liner, and the link to `docs/daemon-protocol.md#helper-tabs-a-tasks-own-process-calls` (and keep `docs/daemon-protocol.md` aligned).
- [x] Run both examples against an EOF-closing test Unix socket and (inside a non-helper tab of a task with a checkout) live against `aitermd.sock` with a short self-closing command (verifying `helper.tabExists` returns `true` then `false`, and `nc -U` drops the reply on EOF — or recording the live run as not proven if unavailable), verify markdown links/anchors, and run `scripts/test.sh`.
