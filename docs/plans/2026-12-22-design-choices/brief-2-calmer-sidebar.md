# Ask 2: a calmer sidebar

**The person's words:** "The sidebar itself can look crowded when a lot is happening. I find everything super important
that's on the bar, but perhaps we can use some tips and tricks of Apple and proper UX/UI design regarding spacing etc.
to make it more consistent and a bit easier on the eye, while keeping the app consistent."

**What is going on.** In a busy window every row carries up to nine marks: avatars, a signals disc, ticket, merge
request with threads, editor with diff, branch, `+1`, helper avatars, status. The same 8 pt gap separates a project from
its tasks, one task from the next and one project from another, so nothing groups. Section headings, dividers and
project headings use three treatments that sit close together. Colour appears at full strength in brand marks, diffs,
statuses and tunnels at the same time, so the one row that needs the person does not stand out. The footer adds two
headings and five rows of small numbers.

**Design** the whole sidebar, footer included. Yours to change: spacing and its rhythm, grouping, alignment, indent,
row height, text size and weight, ink strength, where a fact stands in the row, how badges are drawn, and what is
quiet at rest and full under the pointer or on the selected row.

**Keep**
- Every fact. A fact may leave the resting row only if resting the pointer on that row brings it back in place (selecting
  opens the task's window, so that alone is not enough), and only when it is not a status, a count or a warning. Make it
  really work with `:hover` on every row, not only in the `hover` state. List each one in `hover`.
- What needs the person is found in one glance: needs input (amber), done and not seen (blue), a failed tunnel, a
  waiting decision, a warning caption, a reading over its limit.
- The Operator's status line, from its own mark through the marks of the tasks it runs.
- Rows stay one click target with their badges clickable in them; the + of each heading stays reachable.
- About as many tasks fit as today. Say in `costs` how many points taller or shorter the busy list became.

**States:** `busy`, `hover` (the pointer rests on "Add Apple Pay to the checkout flow"), `folded`, `quiet`.
**Sizes (the sidebar alone):** 420 × 1400, 360 × 1400. At 360 today drops one row's diff to make room; do no worse.
