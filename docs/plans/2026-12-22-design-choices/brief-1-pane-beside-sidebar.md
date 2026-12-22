# Ask 1: the pane beside the sidebar

**The person's words:** "It's perhaps a bit weird when creating a new task that the layout of the sidebar is then on the
left, as visually it's all a bit disconnected. Make sure the panes are visually best practice next to the sidebar."

**What is going on.** Choosing a draft row opens its form in a second window, 12 pt right of the 420 pt sidebar. That
form starts with a cover of its own: 300 pt (360 from 1200 up) with the title, the steps and the isometric stack. So
two dark columns stand next to each other, on two different grounds (`sidebar`, `sidebarFooter`), with two title lines
at different heights, and the form begins 730 to 790 pt from the left edge. The selected row does repeat the form's
stack, name and step ("Draft  Agent · 2 of 3"), but small and quiet: it does not read as the thing that opened the pane.

**Design** how a form stands beside the sidebar so that both read as one app: row → form → what follows. You may change
the cover, the steps, the stack, the title, the grounds, the edges and the gap between the two windows, and what the
selected draft row looks like. The stack is new and liked: keep it, move it or shrink it, but if you drop it, say why.

**Keep**
- The sidebar's content and layout. Only the selected row and the edge toward the pane are yours.
- The two are separate windows and iTerm2's own window stands in the pane's place for a task: nothing may be drawn
  across the gap by one window, and a merged look must survive switching to a terminal.
- The steps with what was chosen in each, clickable once done; the current step; what follows from it on the Prompt
  step; the footer with Cancel first and the primary action last.
- One frame for forms with steps and for lists (the Archive).

**Also here: the model list.** The Agent step shows fifteen models in one flat list. Four are
what the agent itself calls current: Opus 5.6, Fable 5.2, Sonnet 5.6 and Haiku 5.5. The other eleven it files as
older (`data-older` in `today.html`). They are rarely wanted, but must stay
reachable. Show the current ones, and tuck the older ones away behind something that says how many there are. The chosen
model is always visible, an older one too, and a model the agent says nothing about counts as current. Codex,
Antigravity and PI have short lists with nothing to tuck away. List it in `disclosed`.

**States:** `task`; `agent`, the older models tucked away; `agent-older`, an older model (Opus 5.5) is the chosen one and
the older ones are showing; `prompt`; `archive`; `terminal`, the person has chosen the task "Fix rounding in cart totals"
and its iTerm2 window stands in the pane's place. That window is iTerm2's: draw it as it is, only the sidebar beside it is
yours. In `agent`, a click opens the older ones, one of them can be picked, and closed again it stays visible.
**Sizes (the whole screen: sidebar, gap and pane):** 1512 × 944, 1920 × 1055, 1040 × 800.
