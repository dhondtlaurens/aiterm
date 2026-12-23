# Configure AiTerm

Open **AiTerm › Settings…** (⌘,) to configure agents, the Operator, integrations and the interface.
For installation and a first task, start with the [README](../README.md#install).

**Save** applies every switch and field in Settings. Installing, repairing and **Run check** take
effect immediately; **Cancel** does not undo them. Sidebar size previews immediately, and Cancel
restores its previous size. The Mac card's **Allow…** and **Remove** permission actions also apply
immediately.

## Agents

AiTerm supports each agent at one of two levels:

| | Basic | Full |
|---|---|---|
| Start and resume tasks and tabs, with a model, reasoning and skills | ✓ | ✓ |
| Status from the agent's own hooks, and the context ring | ✓ | ✓ |
| The Oracle | ✓ | ✓ |
| Install, repair and test from Settings, and the compatibility check | ✓ | ✓ |
| Status checked against a regular reading, including "needs input" | | ✓ |
| Verified messaging: AiTerm types into the agent | | ✓ |
| Operator workers: the Operator gives it tasks, guards its branch and reads its replies | | ✓ |

Claude Code, Codex and Antigravity CLI have full support; PI has basic support. Other providers,
such as Grok, run through PI. Account usage shows for the agents that report it: Claude Code, Codex
and Antigravity CLI (its Gemini quota, on a subscription). A row shows while its CLI is installed, or
while it still has a live reading, such as Codex usage that PI's Codex provider reports. Background work shows for Claude Code, Codex and Antigravity CLI.

Click the amber ring on a task, review or terminal to open its row and see why its agent needs input;
click it again, or press Escape, to close it. When iTerm2 and the agent supply a reason, it appears in full above any
background jobs. VoiceOver includes it in the row’s value. Older iTerm2 versions and agents that supply no reason show
the background jobs alone.

Tasks, reviews, tabs, resumes and workers started by AiTerm carry each agent's hooks and status
line per session without editing global CLI configuration, while keeping any custom user status
line running beneath them. Global driver installation in **Settings › Agents** is optional and lets
tabs you start by hand in iTerm2 report status and usage too. When launching Codex without a
current global Codex driver, Codex asks once to *"Trust all and continue"* AiTerm's session hooks;
unattended Operator and project-signal Codex launches wait until those hooks are trusted (or a
current global Codex driver is installed).

Settings tests each agent when it opens. On the agent's card:

- **Install** adds a missing CLI using its vendor's installer, then installs AiTerm's optional global driver.
- **Repair** repairs the integration; **Reinstall** lets you reinstall a driver that is already ready.
  Driver changes keep backups and preserve integration entries AiTerm does not own.
- Messaging's **Run check** opens isolated agent sessions in iTerm2 to verify that AiTerm can
  deliver messages to the installed version. It takes a few minutes. **Why it failed** expands the
  details of a failed check.
- A muted line says whether the installed version's major and minor is one this AiTerm was checked
  with ("2.1 verified with this AiTerm"), or not yet. Nothing waits on it: a newer version usually
  works, and Messaging stays what decides whether AiTerm types into the agent.
- Choose a default model and reasoning level from the available catalogue. Each new task can
  choose its own agent, model and reasoning.

Sign in through your chosen agent's CLI as needed. AiTerm uses that agent's account and access;
installing an agent does not supply a subscription or API credentials. PI lists models from its
signed-in providers; run `/login` in PI if none are available. Antigravity lists the models its
signed-in account offers (`agy models`), and AiTerm offers each model's effort levels as its
reasoning; run `agy` once to sign in.

**Codex manual tasks and reviews run with `--dangerously-bypass-approvals-and-sandbox`,
and Antigravity manual tasks and reviews with
`--dangerously-skip-permissions`.** Antigravity's driver adds a named hook, `aiterm`, to
`~/.gemini/config/hooks.json` and sets its status line in `~/.gemini/antigravity-cli/settings.json`,
keeping your own status line running beneath it. As the Oracle, Antigravity runs with rules that deny
commands, file writes, MCP servers and fetches; it can still search the web. The New Task sheet summarises
the destination before launch.

**New Review…** starts an interactive agent with the selected vendor, model, effort and prompt,
using the same launch permissions as **New Task…**. Type `/` to choose an installed skill or
command, or `@` to reference a file. You can include the ticket and merge/pull request
descriptions. The agent starts on your prompt and stays available for follow-up messages in the
same conversation.

When a task already has the branch checked out, the reviewer opens in that task’s window,
reopening it if necessary. Otherwise AiTerm prepares a review checkout and opens the agent there.

Signal workers use the task-branch publishing guard. See the
[Operator guide](operators.md#publishing-done-and-merging) for publishing and merge boundaries.

## Operator

Choose the Operator's agent (Claude Code or Codex), model and reasoning, the Oracle's
agent/model/reasoning, and standing instructions under **Steer the Operator**. The page explains
what each role does and when it asks you. Saved instructions reach the current chat and subsequent
Oracle checks; changing the Operator's agent closes and revokes the running chat before opening a
fresh one on the new harness.

A **signal** watches Jira, GitLab or GitHub, starts a task per item matching its Start query and
follows your prompt until the item matches its Done query. Permitted workers and automatic merging are chosen per signal.
The Operator and Oracle answer worker questions together; questions needing you arrive in the
Operator's own chat. With the Oracle off, those answers reach you and automatic merging waits.

See [the Operator guide](operators.md) for setup, publishing guards, pause/resume, Take Over and
completion behaviour.

## Integrations

The Core group contains iTerm2 and Mac setup. Services contains optional Jira, GitLab and GitHub
connections. An ordinary local task can run without these service connections. Git operations
against remotes still use your normal Git authentication.

### iTerm2

Enable **iTerm2 › Settings › General › Magic › Enable Python API**. When iTerm2 asks whether AiTerm
may connect, allow it. Until then the sidebar's banner says **AiTerm isn’t connected to iTerm2.**,
with **Open Settings**, and Settings › Integrations › iTerm2 shows what is missing. With iTerm2 not
running it says **iTerm2 isn’t running.**, with **Open iTerm2**; when iTerm2 refuses the connection
it says **iTerm2 refused AiTerm.** and names the Automation switch to turn on.

### Jira, GitLab and GitHub

Enter service credentials in their cards. Connection tests run when Settings opens and shortly
after you finish editing the fields. **Save** stores service tokens in the Keychain.

Jira and GitLab credentials are approved for one origin: scheme, host and effective port. Changing
any of those clears the token field. Check the URL, then enter a credential for that origin before
automatic testing or Save can use it. Case changes and an explicit default port (HTTPS 443 or HTTP
80) keep the same origin.

A key saved by a build before 3.0.0 has no approved origin, so AiTerm neither sends it nor trusts
the saved URL on its own. Its URL and email stay visible with an empty token field. Choose **Use
Saved Key…** on the token's label row to reuse it: the alert names the exact origin that will
receive it, and only **Use Saved Key** approves it for that origin (Return, Escape and Cancel
change nothing). Changing the origin or the stored key afterwards cancels the approval, and
**Save** stores the key approved for that origin. To rotate instead, create a new token at the
service and enter it. **Disconnect**, then **Save**, removes the old setup without reconnecting.
If preferences point at another origin, the card names the saved credential's approved origin and
leaves its token empty. An untouched setup needing credentials does not block saving other Settings;
Cancel preserves the saved setup.

| Service | Configuration and permissions |
| --- | --- |
| Jira | Site URL, account email and API token. Optionally link Jira projects from a project's context menu; the New Task sheet can use a ticket to fill its name and branch. |
| GitLab | Host URL and access token. Reading needs `read_api`; an Operator that merges requests needs `api`. |
| GitHub | Access token for the relevant repositories. Reading requests needs pull-request read access. An Operator that merges them needs pull-request and contents write access, plus administration read access to inspect branch protection. |

### Mac and Backpack Mode

**Backpack Mode** (⌘B) connects to your phone's hotspot and keeps the Mac awake with the lid closed.
It needs **Lid sleep** permission and **Location** access for network discovery. Configure them in
**Settings › Integrations › Mac**, or follow the setup shown when enabling Backpack Mode.

**Allow…** asks for the missing permissions. The lid-sleep permission installs
`/etc/sudoers.d/aiterm`; **Remove** on the Mac card removes that rule. Choose the hotspot and enter
its password when setting up the connection; the password is stored in the Keychain.

Backpack Mode stops at 10% battery when running on battery power. With the option to stop when agents
stop, it turns off two minutes after the last working agent stops while the lid is closed. An open
lid keeps that countdown from expiring.

## Interface

Choose whether to match iTerm2's terminal background to AiTerm's dark appearance, set the sidebar
size and choose which badges appear. AiTerm is dark-only.

Sidebar zoom also uses ⌘+, ⌘− and ⌘0. Sheets keep native control sizes while the sidebar zooms.
**Focus View** (⌘F) opens projects with rows waiting on you; **List View** (⌘L) opens them all.
See the [keyboard reference](keyboard.md) for other shortcuts.

## Files in task worktrees

New tasks have a branch and a checkout under `<repo>/.worktrees/`. Tabs within one task share that
checkout. A plain folder can have terminals, but tasks require a Git repository.

To copy ignored local files into new worktrees, add a `.worktreeinclude` file at the repository's
root. It uses `.gitignore` patterns to select files that already exist in the project checkout
and that Git ignores, such as `.env` or local certificates. It does not make them tracked.
The Task step lets you turn off copying for that task. Existing destination files are kept.

Archiving keeps the task's branch and conversations while removing its worktree. Restoring brings
it back at its reserved path. See
[rows and windows](windows.md) for close, archive, restore and reconnect behaviour.

## Show your project's test runs

AiTerm can show a test run in a task's row, such as `tests queued · #2`, `running tests · unit` or
`last tests failed · exit 1`, when your project's test runner says so. This is opt-in: a runner that
writes nothing shows nothing. While a run is queued or running it also counts as the worker at
work: its stage does not move on and the Operator is not woken as if its turn had ended, and a
pause waits for the run.

A runner reports a run through one record file in `/tmp/aiterm-test.lock.runs/`:

1. Pick a run id that is unique on this Mac, such as a UUID.
2. Open `<run id>.lock` in that folder and take an exclusive `flock` on it. Keep it open, and keep
   holding it, until the run is over. Pass it on to the test processes: a lock held by a child
   that outlives the runner still counts as the run being alive.
3. Write `<run id>.json`, and rewrite it whenever the state changes. Write to a temporary file in
   the same folder, then rename it over the record, so AiTerm never reads half a file.
4. When the run ends, write the `completed` state with its exit code and finish time, then close
   the lock.

| Field | Required | Meaning |
| --- | --- | --- |
| `version` | no | `1`. A record with another version is ignored. |
| `run_id` | yes | The run id, as in the file names. |
| `root` | yes | The absolute path of the checkout the run tests, usually the task's worktree. |
| `suite` | yes | A short name for what runs, such as `unit`. |
| `state` | yes | `queued`, `running` or `completed`. |
| `exit_code` | with `completed` | The run's exit code. |
| `finished_at` | with `completed` | Unix time in seconds when the run ended. Without it, a finished record is dropped as soon as its lock is released. |
| `queued_at` | no | Unix time in seconds when the run was queued. |
| `ticket` | no | A number giving a queued run's place, lowest first. |

The record belongs to the agent tab whose folder is inside `root`. When several tabs share that
worktree, it belongs to the task's first tab. A `queued` or `running` record whose lock nobody holds
reads as interrupted. AiTerm picks up a finished record for five minutes after it ends, and the tab
keeps its last result until its agent restarts. The folder is shared by every
project on the Mac, so a queued run names the run that is holding the queue.

macOS has no `flock` command. A runner written in shell can take the lock with a few lines of Python
or Perl. AiTerm's own [`scripts/test-queue.py`](../scripts/test-queue.py) is a complete writer:
it runs one suite at a time across worktrees and reports each run this way.

## Local data

Workspace state, per-session hook bundles (`sessions/`) and logs live under
`~/Library/Application Support/AiTerm/`. Task worktrees live under their repositories. Installing
optional global agent drivers writes integration files in the agents' configuration directories
with backups. Service credentials and the hotspot password live in the Keychain.

Agent hooks and the Operator connect to the per-user private socket
`~/Library/Application Support/AiTerm/helper/hooks.sock`. The helper and clients verify its private
filesystem namespace before sending prompts or credentials. An unavailable or unsafe socket never
causes a fallback to a network receiver.

After upgrading from a build with TCP hooks, choose **Repair** for the affected entries in
**Settings › Agents**, then reload their configuration or restart/resume the agent sessions. AiTerm
shows a launch notice for outdated owned integrations and keeps foreign settings and backups.
Already-running sessions can retain their old configuration until reloaded; updating the file alone
does not protect those cached clients. AiTerm does not restart them or discard their work.
Close and reopen the Operator chat window once as well, so AiTerm regenerates its MCP and gate
configuration with generation-specific private client files.

The [data ownership reference](architecture.md#what-aiterm-writes-and-where) lists the files and local
transports AiTerm uses. Agent requests use the selected provider's services and configuration.

While signals can start work, Backpack Mode cannot stop merely because agent turns ended. Pause the
Operator before choosing “until agents are done”; pending workers still
finish their current turn. This keeps source polling from starting new work after automatic sleep.
