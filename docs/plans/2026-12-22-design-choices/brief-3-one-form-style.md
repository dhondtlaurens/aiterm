# Ask 3: one form style

**The person's words:** "Either make Settings and Backpack Mode the same style as the panes, so we can remove dead code
and focus on a strong design system with clear and reusable patterns and components, or move all the panes to a
Settings-like pane."

**What is going on.** Two styles of form live side by side. New Task, New Review, signals, projects and the Archive are
panes (`SteppedPane`, `ListPane`, `PaneFrame`: cover, step, what follows, footer). Settings and Backpack Mode are small
windows of their own (`FormWindow`, `SheetLayout`, `SheetFooter`) with a title, underline tabs and raised cards. Two
frames, two footers, two ways to group rows, two ways to go between parts.

**Design both directions**, each as one consistent system:
- **A (`a-…` states): Settings and Backpack Mode become panes.** They stand beside the sidebar in the pane frame. Decide
  what the cover holds for Settings (its four tabs?) and for Backpack Mode, and what happens to the cards.
- **B (`b-…` states): every pane becomes Settings-like.** New Task and the Archive take the Settings frame, its header,
  tabs or steps, and cards. The Prompt step is the hard one: its editor takes all the height that is left, and what will
  happen stands beside it. Decide whether it is still tiled beside the sidebar or a window of its own.

In each, the same job is done by the same part everywhere: frame, navigation, grouped rows, footer. Improve the frame
you choose where it needs it, but do not spend this ask on the sidebar.

**Keep**
- Settings: Agents, Operator, Integrations, Interface. Fields, switches, pickers and a service's Disconnect are staged
  until Save, and Cancel drops them (the sidebar size shows at once, and Cancel puts it back). An agent's and the Mac's own buttons (Install, Repair, Run check, Allow…) act at
  once and Cancel does not undo them: the layout must not suggest that it does. A service's name, status and buttons
  stay together.
- Backpack Mode: its fields, the three steps on the iPhone, Connect, Cancel.
- A draft stays open while Settings is used, and is found again through its row.
- Rename, New Terminal and Add Divider still use `SheetLayout` today and will become popovers: do not count on them.

**In `notes.json`, also:** `"a"` and `"b"`, each an object with `idea`, `keeps`, `merges`, `deletes` and `costs` for that
direction, and `"choice"`: `"A"` or `"B"` with one sentence why. The top-level lists then describe your choice.

**States:** `a-settings-operator`, `a-settings-integrations`, `a-backpack`, `a-task`, `a-prompt`, `a-archive`, and the same
six with `b-`.
**Sizes (the whole screen):** 1512 × 944, 1920 × 1055, 1040 × 800.
