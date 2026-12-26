# AiTerm

Keep your coding agents organised across projects. AiTerm is a native macOS sidebar for
**Claude Code, Codex and Antigravity CLI** in real iTerm2 windows. Run tasks in separate Git worktrees, see which
agents need your attention, and coordinate changes across repositories.

[Download the latest release](https://github.com/dhondtlaurens/aiterm/releases/latest)
· [Watch the tour](#watch-the-tour) · [Install](#install) · [Try your first task](#try-your-first-task) · [Configuration](docs/configuration.md)

<img src="docs/desktop.png" alt="AiTerm beside iTerm2, with the Operator, projects, tasks and reviews in the sidebar and the selected agent working in its own terminal window.">

*Projects and tasks stay in the sidebar; the selected task opens in its own iTerm2 window.*

## Watch the tour

<a href="https://raw.githubusercontent.com/dhondtlaurens/aiterm/main/docs/tour.mp4">
  <picture>
    <source media="(prefers-reduced-motion: no-preference)" type="image/avif" srcset="docs/tour.avif">
    <img src="docs/tour-still.webp" width="100%" alt="Download the AiTerm tour with sound. The timeline shows an agent waiting for you to choose a Moon phase.">
  </picture>
</a>

[Download the MP4 with sound](https://raw.githubusercontent.com/dhondtlaurens/aiterm/main/docs/tour.mp4) · 1:20

Switch between tasks and agent tabs, scrub the timeline and watch an ASCII Moon take shape.
Then follow a GitHub review request through a Signal and approve the Operator’s reply.

## What you can do

### Give each task its own workspace

Work on a fix and a feature at the same time, each on its own branch and checkout. AiTerm creates
the task's Git worktree under `<repo>/.worktrees/` and opens its agent in iTerm2.

### Use several agents on one task

In a task's iTerm2 window, press ⌘T and start another agent, such as `claude` or `codex`.
Tabs share the task's worktree, so they work with the same files. Quitting AiTerm leaves your
iTerm2 windows and agents running.

### See what needs your attention

Status marks show working agents, requests for input, background work and unread completed turns.
Click one to open its row on what runs now, what happened on the task before, and both over time.
**Focus View** (⌘F) opens projects with rows waiting on you; **List View** (⌘L) opens them all.
The footer shows the selected tab's context, Mac readings and supported agents' account usage.

### Start and steer work from signals

Create a **Signal** (⌘S) for matching Jira tickets, reviews asked of you, or your merge requests
that need a reply: a Start and a Done query on Jira, GitLab or GitHub, which you describe and Claude
writes, or you type yourself. The **Operator** starts a task for each item in its existing project,
gives the worker your prompt and ends the stage when the item starts to match the Done query. The Oracle helps answer worker questions;
questions for you arrive in the Operator's chat. Choose the permitted agents and what happens
when work finishes. See [the Operator guide](docs/operators.md).

### Bring reviews into your workspace

Open a branch or merge/pull request with **New Review…** (⌘R). It gets a review worktree, or opens
in the existing task when that branch is already checked out there. Review badges count resolved
threads. Signals can also start reviews when a host asks you to review.

### Put work aside and pick it up later

**Archive** a task to keep its branch and conversations while removing its worktree. Open the
**Archive** (⌘A outside a text field) to restore it later. See
[rows and windows](docs/windows.md) for closing, restoration and reconnect behaviour.

## Install

Requires **macOS 26+**, **iTerm2** and **Python 3.11+**. Enable
**iTerm2 › Settings › General › Magic › Enable Python API**.

1. Download the DMG from the [latest release](https://github.com/dhondtlaurens/aiterm/releases/latest)
   and drag AiTerm to Applications.
2. Open it. The release is self-signed; allow its first launch in **System Settings › Privacy &
   Security › Open Anyway** when macOS asks. If necessary, clear the download flag with
   `xattr -dr com.apple.quarantine /Applications/AiTerm.app`.
3. Allow AiTerm's API connection when iTerm2 asks. Until then the sidebar says AiTerm isn’t connected to iTerm2, and Settings › Integrations › iTerm2 shows what is missing.
4. Tasks and tabs launched from AiTerm carry each agent's hooks and status line per session
   automatically, without changing your global CLI config. Open **Settings › Agents** to install a
   missing CLI, or press **Install** to add an optional global driver so tabs you start by hand in
   iTerm2 report status too. Sign in through the chosen agent's CLI as needed; you use your own
   agent account or API access. (On Codex without a global driver, accept Codex's one-time
   *"Trust all and continue"* hook prompt on your first AiTerm-launched Codex task.)

**Codex manual tasks and reviews run with `--dangerously-bypass-approvals-and-sandbox`;
Antigravity manual tasks and reviews use `--dangerously-skip-permissions`.** Both creation forms
summarise the destination before launch. **New Review…** starts the selected agent interactively,
ready for your prompt and follow-up messages. Signal workers also run with publishing
guards on their own task branch. [Agent configuration](docs/configuration.md#agents).

Use **AiTerm › Check for Updates…** for subsequent versions. To have a coding agent install it,
give it [the installation guide](docs/ai-install.md):

    Install AiTerm on this Mac by following
    https://raw.githubusercontent.com/dhondtlaurens/aiterm/main/docs/ai-install.md

## Try your first task

Start with an existing Git repository that has a committed base branch, and an installed agent.
Jira, GitHub and GitLab service connections are optional for this task.

1. Choose **File › Add Project…** (⌘P) and select your repository folder.
2. Select its project in the sidebar, then choose **File › New Task…** (⌘N).
3. In **Task**, pick a ticket or continue without one, enter “Explain the test setup” as the name, check the branch and
   choose a base branch.
4. In **Agent**, choose the agent, model and reasoning.
5. In **Prompt**, write: “Find the test commands for this project and explain how to run them.” Check the destination and
   what will happen beside it, then press **Create Task**.

Your task appears in the sidebar with its own branch, worktree and iTerm2 agent window. Select it
to return to that window, and answer any agent sign-in or folder-trust prompt there.
To start work automatically from Jira or a code host, [create a signal](docs/operators.md#create-a-signal) (⌘S).

## More ways to work

- **Organise your projects:** add GitHub, GitLab or local repositories and plain folders. Group
  them under named dividers and optionally link Jira projects.
- **Open a shell:** **New Terminal…** (⌘T) starts in the project folder without creating a worktree.
- **Switch SSH tunnels on and off:** give a project SSH connections in **Edit Project…**: a name,
  a `Host` from `~/.ssh/config` (its forwards and jump hosts stay there) and whether it signs in by
  that configuration or with a password kept in the Keychain. Each is a chip on the project's
  heading; a click runs `ssh -N` in the background until you click again or quit AiTerm.
- **Bring local files along:** `.worktreeinclude` selects ignored files, such as `.env`, to copy
  into new task worktrees. [Worktree files](docs/configuration.md#files-in-task-worktrees).
- **Use other providers:** Antigravity CLI has full support, as Claude Code and Codex do; PI supports
  manually started tasks and tabs, status, context reporting and the Oracle, and providers such as
  Grok run through PI.
  [Agents](docs/configuration.md#agents).
- **Keep work running with the lid closed:** **Backpack Mode** (⌘B) joins your phone's hotspot and needs
  Lid sleep permission and Location access for network discovery. It stops at 10% battery and can
  stop after your agents finish. [Backpack Mode setup](docs/configuration.md#mac-and-backpack-mode).
- **Open background tabs from your own tools:** scripts and reviewers running inside a task tab can
  ask AiTerm to open a background tab in that same task.
  [Background tabs from other tools](#background-tabs-from-other-tools).

See [configuration](docs/configuration.md) for settings, integration permissions and agent checks;
the [keyboard reference](docs/keyboard.md), [window guide](docs/windows.md) and
[status guide](docs/status-model.md) cover everyday controls and behaviour.

## Background tabs from other tools

Requires **AiTerm 3.2.3 or later**. A script, reviewer or agent running inside a task tab can open a
background helper tab in that same task over AiTerm's local Unix socket without authenticating.
(AiTerm 3.0.0 locked the socket behind app authentication, so 3.0.0–3.2.2 answer `unauthorized`;
versions older than 3.0.0 answer `unknown_method`.)

### Socket and methods

Connect to `~/Library/Application Support/AiTerm/aitermd.sock` and send newline-delimited JSON.
Each request is `{"id", "method", "params"}` followed by `\n`; the reply is one line with the same
`id` and either `result` or `error` (`{"code", "message"}`).

Keep the socket open until the reply line arrives, then close it. `aitermd` closes the connection
as soon as the client sends EOF and drops any in-flight reply, so piping directly into macOS
`nc -U` prints nothing for these methods.

- **`helper.openTab`** with `{"command": "...", "cwd": "/abs/path"}` defaults to the task's worktree.
  An explicit `cwd` must resolve inside that worktree or another active task's checkout in the
  same AiTerm project. Pass an absolute path. This lets a reviewer run in the checkout under review while
  its tab stays with the calling task.
  No other parameters are accepted. AiTerm identifies the calling task tab from the connecting
  process's kernel identity and parent processes — not `ITERM_SESSION_ID` — opens an unselected
  background tab in that task's window, keys it `psg-review-<uuid>`, types `command; exit` into the
  new tab's fresh shell so it closes when finished, and returns `{"sessionId", "tabKey"}`. Pass a
  single line with no embedded newlines, and do not rely on environment variables from the calling
  process; quoting follows the user's shell.
- **`helper.tabExists`** with `{"sessionId": "..."}` returns `{"exists": true|false}` (`true` only
  while that id is a live helper tab of the caller's own task). It runs the same caller check and
  can return an error (for example while the daemon restarts); treat a `tabExists` error as
  unknown and keep polling rather than assuming the tab closed.

See [helper tabs in the daemon protocol](docs/daemon-protocol.md#helper-tabs-a-tasks-own-process-calls)
for the full authorisation and safety rules.

### Refusals and fallback

Skip the socket early when `aitermd.sock` is absent or `ITERM_SESSION_ID` is unset (running outside
iTerm2), noting that AiTerm itself verifies process ancestry rather than `ITERM_SESSION_ID`.

`helper.openTab` is refused when the caller is not inside a tab of a task with a checkout (other
than a helper tab — plain iTerm2 windows, project terminals, the Operator's chat and helper tabs
are refused), when `cwd` resolves outside the allowed paths above, when iTerm2 is unavailable, or on AiTerm
older than 3.2.3. Fall back to running the work in place on **any** error, connection failure or
timeout, and print the reason so a broken tab launch is noticed. Use a generous request timeout
(such as 15 s): `helper.openTab` refreshes iTerm2 before opening the tab, and giving up early can
leave the work running both in the tab and in place.

### Waiting for completion

A clean pattern for tools that want to wait on the tab's result:

1. Give the tool a flag such as `--here` that runs the work directly in the current process.
2. Delete any previous status file before opening the tab, using a fresh temporary file or a path
   under `$(git rev-parse --absolute-git-dir)` (which works in Git worktrees where `.git` is a file
   and keeps the file untracked).
3. Call `helper.openTab` to re-run the same command with `--here` (quoted for the shell) in the
   worktree. Inside the tab, write `ok` or an error line to the status file before exiting, which
   closes the tab via `; exit`.
4. In the caller, poll the status file every few seconds and call `helper.tabExists` periodically
   (for example every tenth poll), treating errors as unknown. If `helper.tabExists` returns
   `false`, check the status file once more before treating the tab as closed without finishing (the
   tab may have written the file and exited while `tabExists` was in flight).

### Examples

Minimal Node.js client (no dependencies):

```js
import { existsSync } from 'node:fs'
import net from 'node:net'
import { homedir } from 'node:os'
import { join } from 'node:path'

const SOCKET = join(homedir(), 'Library', 'Application Support', 'AiTerm', 'aitermd.sock')

function aiterm(method, params) {
  return new Promise((resolve, reject) => {
    const socket = net.createConnection(SOCKET)
    let buffer = ''
    let settled = false
    const finish = (fn, value) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      fn(value)
    }
    const timer = setTimeout(() => socket.destroy(new Error('AiTerm did not answer')), 15_000)
    socket.on('connect', () => socket.write(`${JSON.stringify({ id: 1, method, params })}\n`))
    socket.on('data', (chunk) => {
      buffer += chunk
      const lines = buffer.split('\n')
      buffer = lines.pop()
      for (const line of lines.filter(Boolean)) {
        const reply = JSON.parse(line)
        if (reply.id !== 1) continue
        socket.end()
        return reply.error
          ? finish(reject, new Error(reply.error.message))
          : finish(resolve, reply.result)
      }
    })
    socket.on('error', error => finish(reject, error))
    socket.on('close', () => finish(reject, new Error('AiTerm closed the connection')))
  })
}

async function openHelperTab(command, cwd) {
  if (!process.env.ITERM_SESSION_ID || !existsSync(SOCKET)) return null
  try {
    const { sessionId } = await aiterm('helper.openTab', { command, cwd })
    return sessionId
  } catch (error) {
    console.error(`AiTerm opened no background tab (${error.message}); running here`)
    return null
  }
}

// While polling your status file, check periodically that the tab is still open (errors mean unknown):
const tabExists = sessionId => aiterm('helper.tabExists', { sessionId }).then(reply => reply.exists, () => true)
```

Shell one-liner (uses Python 3, which AiTerm already requires, and keeps the socket open until the
reply line arrives):

```sh
python3 -c 'import json,os,socket; s=socket.socket(socket.AF_UNIX); s.settimeout(15); s.connect(os.path.expanduser("~/Library/Application Support/AiTerm/aitermd.sock")); s.sendall((json.dumps({"id":1,"method":"helper.openTab","params":{"command":"echo hello","cwd":os.getcwd()}})+"\n").encode()); print(s.makefile().readline(),end=""); s.close()'
```

## Local data

AiTerm keeps workspace state and logs under `~/Library/Application Support/AiTerm/`, task worktrees
under each repository, and service tokens and SSH connection passwords in the Keychain. Installing agent drivers writes their
integration files with backups. Agent requests use your chosen provider's services and configuration.
See [data ownership](docs/architecture.md#what-aiterm-writes-and-where) for exact files, local
transports and the optional lid-sleep rule.

## Help and project scope

Found a problem? [Report a bug](https://github.com/dhondtlaurens/aiterm/issues/new?template=bug_report.yml).
For a security issue, use [private vulnerability reporting](https://github.com/dhondtlaurens/aiterm/security/advisories/new).

AiTerm is built for its maintainer's workflow. Bug reports are welcome; feature requests and pull
requests are not taken. [CONTRIBUTING.md](CONTRIBUTING.md) explains what to include in a report
and how to change the app yourself.

## Develop

Use a Git worktree and Swift 6.4 through [Swiftly](https://www.swift.org/install/macos/).

```sh
scripts/make-app.sh       # build and sign build/AiTerm.app, without launching
scripts/test.sh          # checks selected from this branch's changes
scripts/test.sh all      # complete automated gate before merging
scripts/run-dev.sh       # replace the running AiTerm with the development build
```

`run-dev.sh` quits the running app, which stops its helper, and opens the development build, which
starts its own and ends one a crash left behind. Development and installed builds share
state and connections; schedule that switch when existing work permits it. A DEV build does not
self-update. Never run a second live copy alongside the installed app.

Read [architecture](docs/architecture.md), [testing](docs/testing.md),
[script reference](scripts/README.md), [UI rules](app/Sources/AiTermUI/README.md) and
[release procedure](docs/workflow/release.md). [AGENTS.md](AGENTS.md) contains the repository's working rules.

## Licence

Copyright © 2026 Laurens D'Hondt. Licensed under [GNU GPL v3.0](LICENSE).
The app bundles `iterm2` (GPLv2 or later), `websockets` and `protobuf` (BSD-3-Clause).
Vendor names and logos identify their respective tools and belong to their owners.
