# Ask 4: the Now, History and Timeline pane, in the sidebar

Three designers draw this one. The person picked the look for every form in the app: `picked-*.png` and `picked.html`
(direction B, states `b-…`; read its CSS from "the proposal" down). They called it "perfection". Its parts: a dark header
with the title and, on the header's rule, tabs with the open one underlined; raised cards that group what belongs
together, on one column; one quiet ink for labels, one for words; nothing decorative beyond the small stack.

Now they want the pane behind a task's status mark worked out in that same look, **included in the sidebar**.

## What it is today

`today.html`, states below. Rest the pointer on a task's status mark and a card opens over the row: what runs **Now**, the
task's **History** since it opened, and a **Timeline** of who worked when. A terminal's card has no tabs. The code is in
`source/BackgroundCard.swift`, `TaskHistoryView.swift`, `TaskTimelineView.swift`; its rules in `ui-readme.md` (search
"BackgroundCardView", "TaskHistoryLines", "TaskTimelineView").

What is weak: it covers its own row, so the title of the task you ask about is gone, and it covers the tasks under it;
everything in it is one size and one weight, so what matters (a question for you, what runs now, what failed) does not
come first; it looks like a tooltip, not like a part of the sidebar or of the forms.

## What to design

The pane in the sidebar, so that it reads as one family with the picked forms and as a part of the sidebar. You decide how
it is included: it may open in place under its row and push the rest down, float and stay attached to its row, take the
sidebar's lower part, or something better. Say what opens it, what closes it, what a pointer passing by does, and what
happens near the bottom of the sidebar. The task it is about stays readable while it is open.

In 420 pt, and in 360, everything must stay easy to read at a glance, in this order: does it need me, what runs now, what
happened, how long did it take.

## States (`data-state`)

| State | Draws |
| --- | --- |
| `now` | two jobs and a stopped review round, 7 servers and 12 finished teammates folded |
| `now-servers` | the same with the servers unfolded: the longest list |
| `now-asks` | the task asks you something while work goes on |
| `now-quiet` | nothing runs in the background |
| `history` | a day of work; the latest stop open with a failed, a stopped and a running job |
| `history-asks` | the latest stop waits for an answer from you |
| `history-watch` | an older stop open, a folded one with 2 running |
| `history-begun` | the history has just started |
| `timeline` | eight lanes over 1d 5h with two shortened quiet gaps |
| `timeline-bar` | the pointer on a bar |
| `timeline-gap` | the pointer on a quiet gap |
| `timeline-asks` | four lanes with waits for you |
| `timeline-short` | two lanes, 4 minutes |
| `timeline-empty` | nothing has run yet |
| `terminal` | a terminal's work, without tabs |
| `closed` | the sidebar with the pane shut: as calm as today |

Sizes: **420 × 944** and **360 × 944**.

## Fixed

- The sidebar around it stays as `today.html` draws it, apart from what including the pane needs.
- Every word, time, count and mark of the card stays, in every state. Tabs and folds keep working by click; `timeline-bar`
  and `timeline-gap` also follow a real pointer over the plot when you can.
- Colours keep their meaning: blue is you or something unseen, amber is waiting for you, red failed, green finished, grey is
  work. A dotted rail is work still running.
- If the pane scrolls at some height, the part that needs the person never scrolls away.
