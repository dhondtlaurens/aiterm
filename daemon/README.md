# aitermd

AiTerm's Python helper owns iTerm2 access, agent telemetry and local transport. The Swift app owns
the persisted workspace and scheduling decisions. `Service` composes small registry, status,
delivery, window, hook and RPC owners; blocking file reads run off the asyncio loop.
`iterm_port.py` is the typed iTerm2 boundary, and only `iterm_bridge.py` imports the SDK;
`FakeIterm` is type-checked against the port. `screens.py` holds pure screen recognition.
`corroboration.py` runs each corroborating read: captured on the loop, read off it under a
deadline, applied on the loop. Everything AiTerm knows of an agent CLI lives in its adapter, one module
per agent under `agents/` (`claude.py`, `codex.py`, `agy.py`, `pi.py`), built on the protocol in
`agents/adapter.py`: it parses the CLI's hooks, status line and files into AiTerm events and
`Evidence` with its rules, places posts, plans its tick reads and keeps its own turn state. The
engine, router, service, delivery and resolver never name an agent; `tests/test_agent_boundary.py`
holds them to that. Adding a harness is one adapter module, its registration in `agents/registry.py`,
and its row in `agents/harnesses.py`.

## Develop and verify

Python 3.11+; dependencies and exact runtime pins live in `pyproject.toml`. From the repository root:

```sh
scripts/test.sh daemon
```

The runner creates `daemon/.venv`, installs the `dev` extra, then runs pytest, strict mypy over
`aitermd tests tools`, and ruff. To iterate from this directory:

```sh
.venv/bin/pytest -k delivery
.venv/bin/mypy aitermd tests tools
.venv/bin/ruff check aitermd tests tools
```

The default suite uses `FakeIterm`, fake clocks and temporary homes. Live integration tests require
`AITERMD_LIVE=1`; delivery checks open isolated agent sessions and are separate from ordinary tests.
Tests never touch the live test-run records: an audit hook fails any that tries. Shared session,
transcript and rollout builders are in `tests/builders.py`. See [testing](../docs/testing.md). Do
not start another helper on the installed app's sockets. For a deliberately separate development instance, `python -m aitermd run` accepts `--socket`,
`--hook-socket`, `--idle-exit-seconds` and `--cookies-from-app`; `ctl METHOD [JSON] --socket PATH`
sends a diagnostic query (`iterm.status` or `usage.get`). Standalone helpers have no management
authority; there is no credential-file or environment switch that grants it. The app starts and
supervises the bundled helper and talks only to one it started: a
helper a crash left holding the socket is ended, and the app starts its own.

## App connection

The supervisor gives each child a fresh credential over a private inherited pipe, explicitly using
`--management-from-stdin`; the bounded bootstrap is not an interactive stdin read. The app verifies
the actual socket's peer PID/user and authenticates before sending its snapshot or any cookie.
The helper verifies the app's peer and credential. Each reconnect authenticates again, and a new
child gets new authority. Only authenticated app sockets receive broadcasts and count for cookie
waits, Operator requests or idle shutdown. All other methods default to management-only, so a new
method cannot accidentally become diagnostic.
External workflow scripts get one narrow capability instead (`rpc_auth.HELPERS`): a process running in
one of a task's own tabs may open a background helper tab of that same task, and ask whether it is still
open. No token exists. The helper reads the caller's PID and user from the kernel, walks its parent
processes to the nearest AiTerm tab whose job it descends from, and accepts only a task's main tab or an
Operator `worker:` tab of a task the app has named a worktree for (`tasks.setWorktrees`). A helper tab,
a project terminal, the Operator's chat, another user and any unrelated process get `unauthorized`, and
the capability ends with the tab. The request names no window, key or foreground: the tab always opens
in the caller's task window, in the background, keyed `psg-review-<uuid>` by the helper, with `; exit`
after its command. Its `cwd` must resolve inside the task's worktree or another active task's checkout
in the same AiTerm project, as named by the app. A task holds at most eight.
Every other method stays management-only.

A client connects to `~/Library/Application Support/AiTerm/aitermd.sock` and sends one JSON line per
request, with no `connection.authenticate`:

```
→ {"id":1,"method":"helper.openTab","params":{"command":"node review.mjs --here","cwd":"/abs/worktree"}}
← {"id":1,"result":{"sessionId":"<iTerm2 session id>","tabKey":"psg-review-<uuid>"}}
→ {"id":2,"method":"helper.tabExists","params":{"sessionId":"<iTerm2 session id>"}}
← {"id":2,"result":{"exists":true}}
```

`cwd` is optional (the task's worktree). Unknown parameters are `bad_params`. The command is typed only
once the new tab's tags are read back. When they did not land, or the command cannot be typed, the helper
closes the tab where it can, never types the command again, and answers `iterm_unavailable`. A client falls back to running the work itself on `unauthorized`,
`unknown_method` (an older AiTerm) or `iterm_unavailable`. `helper.tabExists` answers false for any
id that is not a live helper of the caller's own task.

`workspace.snapshot` returns protocol version 1, availability, tagged sessions and usage. The app
supplies its resolved `claudeConfigDirectory`; the helper applies it and echoes it exactly.
Requests omitting it retain the current directory. This acknowledgement is part of compatibility
checking.

The snapshot is written before later events and acts as the client's bootstrap barrier. A
disconnected snapshot proves no window closure. Overflow or malformed framing closes the
connection for a fresh bootstrap. Frames are limited to 1 MiB; slow writes have a two-second drain
deadline. Swift requests time out after 15 seconds and support cancellation.

Window creation serializes with snapshots and adopts existing task/tab tags on retry. A window
already created remains a success even if a subsequent tagging/refresh step fails. Hook Stop is
telemetry; it does not delete a checkout, rewrite shell commands or close its window. See the
[protocol reference](../docs/daemon-protocol.md) and [window rules](../docs/windows.md).

## Hook HTTP

HTTP is carried over `~/Library/Application Support/AiTerm/helper/hooks.sock`. The runtime directory
is owned by this account and mode 0700; the socket is mode 0600. The app creates the AiTerm support
folder 0700, and before binding the listener removes group and other write from it when it is a real
directory owned by this account (an older build or umask 002 left it 0775); senders still refuse an
unsafe root and never repair it. Both listener and senders reject
unsafe ownership, permissions, links and file types before sending. A live socket conflict is a
startup failure, and stale/shutdown cleanup is limited to the owned socket. There is no TCP fallback.
The existing RPC socket remains separate. A socket path must stay under macOS's 104-byte limit, so a
home folder longer than about 50 bytes cannot hold the hook socket and the helper does not start; this
is an accepted limit, since moving the socket would change every installed integration.

The routes are:

| Route | Input |
| --- | --- |
| `/hook/claude` | Session/turn/subagent/permission/notification/StopFailure events. |
| `/hook/codex` | Session/turn/subagent/permission events. |
| `/hook/agy` | Session/turn/subagent/permission events. |
| `/hook/pi` | Session, activity and UI prompt events. |
| `/mcp` | Stateless Codex Stop bridge, still reachable after checkout removal. |
| `/statusline` | Claude's context and usage telemetry. |
| `/statusline/agy` | Antigravity's context and quota telemetry. |

Requests require `X-AiTerm-Hook: 1`; missing headers and unknown routes receive a plain 404. Codex/PI
tab placement uses `X-AiTerm-iTerm-Session`, never a same-named body field. Telemetry is acknowledged
with `{}` before handling and carries no decision. Harness test IDs are echoed and never applied to
state. Strict decimal Content-Length, a 1 MiB body cap, 100-header/32 KiB head limits and
`100-continue` support bound the receiver.

`aitermd/hook_client.py` is a standalone stdlib-only stdio/gate adapter, launched by an absolute
Python 3.11+ interpreter with `-I` and an absolute script path. It reconnects for each request and
keeps running through helper outages; it never replays an uncertain tool call. Codex's generated
stdio configuration explicitly forwards `ITERM_SESSION_ID` (and `AITERM_SESSION_BUNDLE` for
per-session bundles). When `AITERM_SESSION_BUNDLE=1` is set in `mcp` mode on `/mcp`, unmarked
`tools/call` invocations from a global hook receive an immediate local empty MCP success result so
they do not double-fire or time out, while session-marked calls strip `_aiterm_session_bundle`
before forwarding. Status-line scripts retain their shell/curl path, accept an optional
`AITERM_STATUSLINE_ORIGINAL_FILE` inside `$SUPPORT/sessions/` (validated with `zstat -L`), and use
`zsh/stat` rather than a Python or external-stat process on every tick.

Operator MCP has a separate token/ownership-controlled surface (`/operator` and `/operator/gate`,
supporting both `--token-file` and `--token-file-env` plus neutral `--shell-tool` /
`--allow-tool-prefix` tool-policy enforcement in `hook_client.py`). Its thirteen tools are described
by `aitermd/signal_tools.json`, which `SignalOperatorContractTests` holds byte for byte against
`app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/tools.json`, beside the Python schema
and forwarded-reply tests. Worker MCP (`aitermd/worker_mcp.py`) serves a tokenless `/worker` route
exposing `worker_report`, authenticated strictly by kernel peer-PID ancestry (`aitermd/caller_identity.py`,
shared with `helper_tabs.py`) to the owning tagged non-helper task tab, broadcasting `worker.report`
to attached apps. Update transcript/vendor parsers for actual supported CLI versions,
without adding a separate execution path.

## Polling

A tick owns one coherent registry snapshot, reused across consumers. `TestActivityReader` takes one
view per apply and caches valid records by file stamp; each retained run still costs one lock
check. Task lookups use a per-snapshot index. Each agent's own reads are its module's read plans:
each Codex rollout is followed by one cursor from where its last read stopped, and an unparsable
line is skipped and logged once; Claude's session files and transcript tails are read again only
once they change. Tests enforce at most six registry sorts for 0/18/150-session tick fixtures, and
`test_tick_budgets.py` holds a steady tick to 4 sorts, 2 listings, no spawns and no file opens
beyond one lock check per retained run. Identity checks and fresh reads after asynchronous effects
remain necessary; the snapshot is not a global mutable cache.
