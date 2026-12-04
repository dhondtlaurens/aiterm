# SSH connections on a project

## Goal

A project can list SSH connections — typically tunnels to a test, acceptance or production system
(`dev`, `acc`, `prd`) — and the person switches each one on and off from the project's heading.
AiTerm runs the tunnel itself, in the background, and nothing is left running once it is off or
AiTerm has quit.

## Approach

A connection is a name, a `Host` alias from `~/.ssh/config` and how it authenticates: the SSH config
as it stands (keys, agent) or a password AiTerm keeps in the Keychain. Its `LocalForward`s, jump
host and user stay in the SSH config; AiTerm duplicates none of it.

Switched on, AiTerm starts `/usr/bin/ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=15
-o ServerAliveCountMax=3 -o LogLevel=VERBOSE -- <alias>` with stdin on `/dev/null`, as the leader of
a process group of its own, with no window. Command-line `-o` options win over `~/.ssh/config`, so
the command also forces `ControlMaster=no`, `ControlPath=none`, `ControlPersist=no` and
`ForkAfterAuthentication=no`: a user's connection sharing or backgrounding can neither attach the
tunnel to a master AiTerm did not start nor move ssh out of the group AiTerm ends, so switching off,
quitting and the crash record always close the forwards. What AiTerm owns is the tunnel: the ssh it
starts, everything in its group, and the forwards. A jump host's connection-sharing master that the
person's own config asks for (`ControlMaster`/`ControlPersist` on the jump host, which ssh does not
pass `-o` overrides to) is theirs, exactly as when they run the same alias in a terminal: it carries
none of the tunnel's forwards and lives as long as their config says. Config auth adds `-o BatchMode=yes`, so a
key that needs a passphrase, a host that asks for a password or an unknown host key fails instead of
hanging. Password auth instead sets `SSH_ASKPASS` to a bundled helper and
`SSH_ASKPASS_REQUIRE=force`, with `NumberOfPasswordPrompts=1`. The helper answers only a password
prompt (the prompt ssh passes it, trailing whitespace trimmed, ends in `password:`, ignoring case:
OpenSSH's own is `user@host's password: `, with a trailing space), printing the password from that ssh process's
environment; any other prompt, such as an unknown host key's yes/no confirmation or a
keyboard-interactive code, makes it exit non-zero with no output, which ssh takes as a refusal, so
the connection fails (`Host key verification failed.`) instead of looping. Host-key checking is left
as the person configured it: a new host is accepted once in a terminal. The password is never on a
command line or in `state.json`. Its environment is readable by the user's own processes, which is
the boundary `docs/architecture.md` already draws for the private transports.

The states are off, connecting (from launch until ssh logs `Authenticated to`), on (authenticated and
still running) and failed (ssh exited without being switched off; ssh's last non-debug stderr line
is kept as the reason). Every connection starts off at launch; quitting AiTerm ends them all; a
dropped connection shows as failed and is not reconnected. AiTerm records the process groups it
started in a runtime file under application support and, at the next launch, ends any recorded group
whose leader is still the ssh it started, so a crash leaves no tunnel up.

Grilling decided:

- **Runs where:** a background ssh owned by the app, not an iTerm2 window or tab.
- **Defined as:** an SSH config alias plus auth (SSH config or a saved password); no host, user, port
  or forward fields of AiTerm's own.
- **Lifetime:** off at launch and on quit, nothing more: no auto-off timer, no reconnect.
- **Sidebar (proposal 1A, picked 3 Dec):** one chip per connection on the project heading, left of
  the Jira badge, under Projects only (not the Operator's section). Quiet while off (idle ring),
  boxed while on (green disc); connecting is the dashed background ring, failed an amber ring whose
  hover chip carries ssh's reason. One click switches it. Past three connections the rest go behind
  a `+n` chip whose menu lists them, each checked while on. The heading's context menu lists every
  connection, checked while on, so the keyboard reaches them.
- **Production (proposal 2A, picked 3 Dec):** no Production flag anywhere; on is green for every
  connection.
- **Defining them:** Edit Project (and Add Project) gains "SSH connections (optional)": a row per
  connection with name, host (a `Select` of the non-wildcard aliases in `~/.ssh/config`, following
  `Include`; a saved alias no longer listed stays selectable), auth (`SSH config` / `Password`) and a
  remove button; a secure password field under a Password row; Add Connection as the field's label
  accessory.
- **Edits while on:** saving a change to a running connection's host, auth or password switches it
  off; a rename leaves it running, since its ssh is the same. A failed connection whose host, auth or
  password is changed, or that is removed, is off again; a rename leaves its failure showing. Removing a connection or its project ends its tunnel and deletes its password.
- **A save that fails** loses no password: Edit Project puts the project's connections and the
  passwords it overwrote back as they were and keeps the sheet open with the error, and a password
  is deleted (connection removed, project removed) only once the workspace without it is saved. A
  removal whose own save fails leaves its passwords in the Keychain, unused, even after Retry Saving.
- **Password auth** signs in by password only (`PreferredAuthentications=password,keyboard-interactive`
  on the command line), so a config that prefers keys cannot keep the saved password from being offered.
- **Workspace format:** `Project.sshConnections` is saved, so the release that ships it (3.7.0)
  brings `Update3_7_0`, which adds an empty list to every project. The decoder reads only the new
  format.

## Files

- `app/Sources/AiTermCore/SSH/SSHConnection.swift` — create: the saved model (`id`, `name`, `host`,
  `auth`), its auth enum and the Keychain key of its password.
- `app/Sources/AiTermCore/SSH/SSHConfigHosts.swift` — create: reads the aliases `~/.ssh/config`
  offers (every name on a `Host` line without `*`, `?` or `!`, following `Include` relative to
  `~/.ssh`), off the main actor.
- `app/Sources/AiTermCore/SSH/TunnelCommand.swift` — create: the pure argument and environment
  builder for each auth.
- `app/Sources/AiTermCore/SSH/TunnelReading.swift` — create: the pure state from stderr lines and the
  exit (connecting, on, failed with its reason).
- `app/Sources/AiTermCore/Process/AgentProcess.swift`, `PipeDrain.swift` — modify: a long-lived handle (start,
  terminate the group, exit, stderr lines as they arrive) on the existing `Spawned` process-group
  spawner, which tunnels need and its timeout-bound `run` does not offer; the drain hands on each line.
- `app/Sources/AiTermCore/Keychain.swift` — modify: `MemorySecretStore` is `Sendable`, so tests hand it
  to the tunnels' background reads.
- `app/Sources/AiTermCore/Models.swift` — modify: `Project.sshConnections`.
- `app/Tests/AiTermTests/DaemonConnectionTests.swift` — modify, outside this work: the replaced-listener
  test waited for its log file to exist and could read it before the listener's write landed; it now
  waits for a whole line. It failed the gate once in three runs on this branch.
- `app/Sources/AiTermCore/Updates/Scripts/Update3_7_0.swift` — create; `UpdateScripts.swift` —
  modify: register it.
- `app/Sources/AiTerm/SSHTunnels.swift` — create: the main-actor owner of each connection's runtime
  state, switching, shutdown on quit and the crash record.
- `app/Sources/AiTerm/AppController.swift`, `AppPorts.swift` — modify: compose `SSHTunnels` from its
  ports (`SSHTunnelPorts`); its shutdown, first in `AppController.shutdown`, is on the quit path.
- `app/Sources/AiTerm/Views/SidebarHeadings.swift` — modify: connection parts in `trailingParts`
  before the Jira badge, the `+n` part, the heading menu's connection items, and the chip (a `Badge`
  led by the state mark, hover chip and accessibility label). The heading reads its project's states
  from `SSHTunnels`' own `PerRow` cell, so a transition redraws that heading alone without passing
  through `HeadingValue` or `SidebarView`.
- `app/Sources/AiTermUI/Badge.swift` — modify: a mark view in place of the icon, for the state mark.
  `Metrics.swift` — modify: `Sheet.connectionNameWidth`.
- `app/Sources/AiTerm/Views/RowCommand.swift` — modify: a checked state for menu items.
- `app/Sources/AiTerm/Views/ProjectSheet.swift`, `ProjectSheetModel.swift` — modify: the SSH
  connections field; saving writes passwords to the `SecretStore` and switches off changed
  connections.
- `app/Sources/AiTerm/ProjectActions.swift` — modify: removing a project ends its tunnels and deletes
  their passwords.
- `hooks/ssh-askpass.sh` — create: the askpass helper, answering a password prompt only. `scripts/make-app.sh`,
  `scripts/test-app-bundle.sh` and their fixtures (`scripts/fixtures/`) — modify: bundle it executable
  and check it. `scripts/test-routes.tsv` — modify: route the helper to its test, and list the opt-in
  real-ssh suite (`AITERM_LIVE_SSH=1`).
- `docs/architecture.md` — modify: `SSHTunnels` and what it writes (Keychain key, runtime record).
  `README.md` — modify: the feature. `app/Sources/AiTermUI/README.md` — modify: `HeadingRow`'s
  trailing parts. `docs/release-notes/` — create the 3.7.0 note, saying the workspace update cannot
  go back.
- `docs/design/design-system.html` — modify: the proposal (added during planning) comes out once
  implemented, and Components is synced to the shipped heading.

## Proof

- Core tests: `SSHConfigHosts` (multi-name `Host` lines, wildcards and negations skipped, `Include`
  with globs and relative paths, a missing file); `TunnelCommand` (arguments for both auths,
  `BatchMode` only for config auth, the sharing and backgrounding overrides always, `--` before the
  alias, the password only in the environment);
  `TunnelReading` (scripted stderr and exits: connecting → on, exit → failed with the last
  non-debug line, a requested stop → off); `Update3_7_0Tests` and its fixture; the long-lived
  process handle (a child's group ends on terminate, stderr lines arrive in order).
- App tests: `SSHTunnels` with a fake spawner (on/off, failed reason, quit ends every group, the
  crash record ends only a matching leftover, removal and edit while on); a hosted redraw check with
  the `RowBodyCounter` (a connection going on redraws its project's heading and no other heading or
  row); `HeadingRow.trailingParts`
  with connections and `+n`; `ProjectSheetModel` saving passwords into `MemorySecretStore` and
  deleting them on removal.
- Askpass helper: run directly with OpenSSH's exact password prompt, `user@host's password: ` with
  its trailing space (prints the password), a host-key
  confirmation and a keyboard-interactive prompt (each exits non-zero with no output).
- Real ssh, opt-in like the other live checks: an unprivileged `/usr/sbin/sshd -D` on a free high
  port with a throwaway host key and an authorized test key, reached through a scratch `-F` config
  (put in front of the app's command by the test's own start port) and a scratch known-hosts file. Proves: config auth reaches
  on and its `LocalForward` listens; with `ControlMaster auto`, `ControlPersist yes` and
  `ForkAfterAuthentication yes` in that config, switching off still closes the forward and leaves no
  ssh; an unknown host key ends in failed with `Host key verification failed.` under both auths, within a few
  seconds. A password connection reaching on is not proven here: an unprivileged sshd cannot check
  passwords, so it is a live check for the maintainer.
- Snapshots: a heading with off, connecting, on and failed chips, and with `+n`.
- Gate: `scripts/test.sh`, then the full-suite proof `docs/workflow/project.md` requires before
  merging.
- Live: a dev build with a project connection on the person's own dev tunnel alias: switch on, then
  `nc -z localhost <forwarded port>` succeeds; switch off, the port closes; quit, `pgrep -fl "ssh -N"`
  lists none of AiTerm's; a forward port already in use shows failed with ssh's bind error. Live
  password auth needs a host that accepts one; without one, the helper is run directly and the
  report says that is as far as the proof went.

## To-dos

- [x] Model, `Update3_7_0` and fixtures: projects save an empty `sshConnections`.
- [x] `SSHConfigHosts`: the aliases `~/.ssh/config` offers.
- [x] Edit/Add Project's SSH connections field, passwords in the Keychain, removal deletes them.
- [x] Long-lived process handle, `TunnelCommand`, `TunnelReading` and `SSHTunnels` (config auth),
      shutdown on quit and the crash record.
- [x] Heading chips, the `+n` menu and the checked context-menu items, with snapshots.
- [x] Password auth through the bundled askpass helper.
- [x] Docs, the 3.7.0 release note and the design-system sync.
