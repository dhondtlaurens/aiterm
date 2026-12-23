# Keyboard

⌘Return presses a form's primary button. Plain Return belongs to the focused field or list; in
Rename, Add Divider and New Terminal it presses the primary button. Escape closes an open list
first. Then it hands the keyboard back to the sidebar from a draft, or from Settings with something unsaved, which stay
open, closes the Archive, a signals list or Settings with nothing unsaved, and cancels Backpack Mode, New Terminal, Rename and
Add Divider. In Review Decisions both are Not Now.

## Application

| Keys | Action | Notes |
| --- | --- | --- |
| ⌘, | Settings… | Also View › Show Settings. Opens Integrations when setup needs attention, Agents otherwise. Beside the sidebar; asked for again, it comes back as you left it. |
| ⌘P | Add Project… | Asks for the folder, then opens a draft after the last project for its Jira links, SSH connections and worktree import, which shows the folder as a line with Choose… to pick another. |
| ⌘D | Add Divider… | One name field. Adds between projects, whichever section is open. |
| ⌘N | New Task… | Uses the selected project or the selected row's project. |
| ⌘R | New Review… | The same target project. |
| ⌘T | New Terminal… | Opens a shell in the target project, including a plain folder. |
| ⌘S | New Signal… | Makes the open section's kind: a project signal with Projects open, an Operator signal with OPERATOR open. Also each heading's + and signals list; no selected project needed. |
| ⌘+ / ⌘− / ⌘0 | Zoom In / Zoom Out / Actual Size | Sidebar only. ⌘= aliases ⌘+. Off while Settings has something unsaved. Forms keep native scale. |
| ⌘F | Focus View | Opens the projects with attention rows, in both sections, and peeks at the first. The Operator's chat questions count; ordinary unseen done rows still count. |
| ⌘L | List View | Opens every project, in both sections; they remain visible together. |
| ⌘A | Show Archive | Outside a text field. During text editing it stays Select All. |
| ⇧⌘D | Review Decisions… | Opens beside the sidebar while any decision is waiting or declined. Return and Escape are both Not Now; no key approves. |
| ⌘B | Backpack Mode | Opens setup beside the sidebar at the desk, and brings it back while it connects. Turns it off while on. |
| ⌘Q | Quit | Flushes state and stops the helper; agents keep running in iTerm2. |
| ⌘Z / ⇧⌘Z | Undo / Redo | Standard Edit menu, alongside Cut, Copy, Paste, Delete and Select All. |
| ⌘H / ⌥⌘H | Hide AiTerm / Hide Others | Native application menu. |

Creation keys are disabled while the workspace cannot change. A task/review
needs a compatible project; a terminal also accepts a plain folder. Row menus keep Rename, Open in…,
Pull, Archive and Remove. The Operator heading's context menu has Pause Operator, or Resume Operator
while paused, plus Review Decisions… while any native decision is waiting or declined; its + has New Signal… and, while reviewable, Review Decisions…; and its heading shows a decisions button left of its signals icon while decisions are waiting or declined. The Projects heading's + has Add Project…, New Signal… and Add Divider…. Each
heading's signals icon opens its signals list, whose rows' menus, behind each row's gear, have Edit Signal…, Switch
Off/On, Move Up/Move Down and Remove Signal…; a double-click edits. Its search field keeps the keyboard: ↑/↓ moves the
highlight with wrap, ⌘Delete asks Remove Signal's question for the highlighted signal, Escape clears a search before
closing, and ⌘Return is Done. A divider's menu, under Projects, has Rename…, Move to Top, Move Up, Move Down, Move to
Bottom and Remove Divider, and a project heading's menu has the same four moves; in the Operator's section a divider
and a project heading have no menu. Take Over is on the menu of a task still under the Operator; there is no Hand Back.

`KeyBindings.all` feeds Settings › Interface; `KeyboardSettingsTests` compares it to the actual
menu titles, keys and modifiers. A Help menu provides macOS's native menu search; there is no
Window menu or ⌘M binding. ⌘W is File › Discard Draft while a draft has the keyboard, asking first when something was
typed, and while Settings has it with something unsaved, always asking. It is File › Close while the Archive, a signals list,
Settings with nothing unsaved, Backpack Mode, Review Decisions, New Terminal, Rename or Add Divider has it; on the last five
that is Cancel. Otherwise it is off.

## Sidebar

The arrows look; Return goes. Moving selection leaves the keyboard in the sidebar.
A row hidden by a fold hands the selection to its heading; a row that disappears, or is hidden with its heading, is deselected.

| Keys | Action |
| --- | --- |
| ↑ / ↓ | Select visible project headers and rows, skipping dividers and removing rows. Peek at a row's window without taking the keyboard. Folded children are skipped. ↓ on the Operator's last row selects the first project, opening PROJECTS and folding OPERATOR; ↑ on the first project selects the Operator's last row, the other way round. Settings with something unsaved stands between the two, and reaching it folds nothing. |
| Return | Open the selected row's window for typing, or fold/open its header. A closed worker resumes its conversation; the Operator row opens the one chat. An empty project heading opens New Task, or New Terminal for a plain folder. A project heading in the Operator's section folds there alone. |
| → / ← | → opens the selected row on its work, as a click on its status mark does; → and ← then move among Now, History and Timeline. With a terminal open, which has no tabs, → opens the selected row instead. |
| Escape | Close the open row. |
| ⌘Delete | The selected task/review/terminal's Remove action. Task/review removal asks all its questions before anything closes. Nothing on a header. |

Worker permission prompts open in the worker window; the Operator's counted questions open its
chat. A task with no worker yet opens nothing. Clicking a folded heading's attention count reveals
its first attention row.

In an AiTerm-opened iTerm2 window, ⌘T creates a tab and the daemon changes it to that worktree's
directory. Starting another agent there adds its avatar to the task.

## Creation forms

New Task, New Review, New/Edit Signal and Add/Edit Project open as drafts in the pane window beside the sidebar;
New Terminal, Rename and Add Divider stand there too, but are not kept: choosing another row drops them
without asking. Task: Task (ticket, name, branch) → Agent → Prompt. Review: Review (merge request, ticket, name,
branch) → Agent → Prompt. Signal: Signal → Starts when → Agents (Agent on a project signal) → Prompt → Done when. Add/Edit Project,
New Terminal and Add Divider have one confined step. A search field's results open when you click
it or type, not when the form focuses it. An agent field opens its picker on Space, Return or ↓.

| Keys | Action |
| --- | --- |
| ⌘Return | Continue, then Create Task/Create Review/Create Signal, Add or Save as the button says. A review, or a new task, on a branch an existing task has checked out offers Open in Task/Open in Review. |
| ⌘1…⌘4 | Return to a completed step when it is available. Future steps cannot be skipped. Clicking a completed check does the same. |
| Return | Pick a highlighted dropdown result; insert a newline in a prompt, description or query editor. No form-wide commit. In Rename, Add Divider and New Terminal, Return presses the primary button too. |
| Escape | Close the current popup first, then back to the sidebar, keeping the draft; New Terminal, Rename and Add Divider cancel. Every step has Cancel; Back and the completed steps go back. |
| ⌘W | In a draft: discard it, asking first when something was typed. |

## Picker and prompt completions

An open `ChipsPicker` list takes ↑/↓ (wrap), Return (pick) and Escape (close).
It hands keys back once closed. A selected item appears as a chip; multi-selection leaves the field
ready for another item.

`/` at a word start offers installed commands/skills. Codex skills insert their `$` invocation;
its slash commands keep `/`. `$` itself opens nothing. `@` at a word start offers files/folders
from the prepared project index or an explicit path. Arrows navigate, Return replaces the token,
Escape closes. Folder picks continue the path. The native prompt editor retains undo and caret
position. A price or email address does not open a popup.

## Archive

The search field keeps the keyboard. ↑/↓ moves the highlight with wrap. ⌘Return, double-click or
the accessible Restore action restores the selected task at its reserved path, selects it and
resumes its conversations. The list closes once the task is back; a refusal leaves it open with its search. ⌘Delete removes the selected record
after confirmation; with no row, ordinary field editing applies. Escape clears search before closing.
Search covers title, branch, project, ticket and request number/title, ignoring case and accents.

## Settings and alerts

⌘1…⌘4 selects Agents, Operator, Integrations and Interface. Focused segmented controls and tabs
answer left/right. Settings stages every switch and field until Save; Install, Repair, Run check,
the Mac card's Allow… and Remove, and the sidebar size preview apply at once.

An alert's default button answers Return, Escape its safe choice. Remove's alert has Remove as its
red default and, for a task, a Delete local branch box; when that branch holds commits found nowhere
else, a second alert offers Delete Branch (the red default) or Keep Branch (Escape). Closing a row's
iTerm2 window asks nothing; the row stays and Return opens it again. Unsaved changes default to Keep
Task/Keep Review. Restore failures and other one-button alerts use OK.

`AlertPrompt.escapeButton`/`ModalPrompter` preserve Escape even when the safe choice is also the
default. Alerts are awaited outside the SwiftUI key handler so native controls render correctly.
