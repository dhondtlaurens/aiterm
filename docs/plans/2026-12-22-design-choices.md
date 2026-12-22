# Design round: panes beside the sidebar, a calmer sidebar, one form style

## Goal

Three questions about the look of the app, each answered with drawings to pick from on the design-system page's
Proposals tab:

1. A form's pane feels disconnected from the sidebar: its dark cover stands right beside the 420 pt sidebar.
2. The sidebar looks crowded when a lot is happening, though every fact on it matters.
3. Settings and Backpack Mode are drawn in another style than the panes. One of the two styles should go.

And, met on the way: the Agent step lists fifteen models flat, though the catalogue Claude Code caches marks four as
current (`section: main`) and the rest as older (`overflow`); AiTerm does not read that.

## Approach

Four agents draw each ask on their own: Fable 5.2, Opus 5.6 (`claude`), gpt-6.3-astra (`codex`) and Gemini Carbon
(`agy`), all at high effort: twelve runs. Ask 3 is drawn in both directions by each. (Fable is asked for by name here, over
the standing rule that subagents run on Opus.) No Swift changes in this round.

- **Same start, same content.** Each gets today's app as live HTML with one fixed busy workspace, the tokens, the UI
  README and the same brief (`2026-12-22-design-choices/`). `check.py` compares every state with today's: missing
  words, facts no longer visible at rest, lost status marks, script errors, sideways overflow.
- **The model list goes along with ask 1**, since the user asked for it there: current models in view, older ones behind
  a count. A model without a section (a configured one, a 1M variant) counts as current.
- **Apart.** Each run has a scratch folder of its own outside the repository, with copies of what it needs from it, and
  is told not to look elsewhere. All four get their screenshots and checks from one service outside their sandboxes.
- **One repair.** A drawing that breaks its brief goes back to its agent once, with the findings. One that still fails is
  shown as failed, not mended by hand.
- **Compared in place.** Per ask: Today and the four, one switch for state and size over all of them, ← → to flip
  between them in the same spot, and each one's notes under it. The page's column is 940 pt wide, so the section
  shows the drawings fitted, and a full-window view shows one or two of them at real size or fitted. In ask 3 the
  direction (A or B) is picked per drawing, so A can stand beside B, also from one agent. Each drawing is a sandboxed
  frame, so no style leaks.
- **Reviewed locally.** Publishing the page from this session first costs a read of the whole live page; the file is
  opened in Chrome instead.

## Files

- Create `docs/plans/2026-12-22-design-choices/`: the shared brief and one per ask.
- Modify `docs/design/design-system.html`: three sections on the Proposals tab, their frames and the comparison script.

## Proof

- `check.py` for each of the twelve, in every state and size, and a look at every state's picture.
- By hand in each drawing: an older model opened, picked and closed again (ask 1); each fact named in `hover` back under
  the pointer (ask 2); the terminal beside the sidebar (ask 1).
- The page in Chrome: each switch, the arrow keys, the side-by-side view, and that Foundations and Components are
  unchanged.
- `scripts/test.sh` (docs only: it selects nothing).

## To-dos

- [x] Today's app as the shared starting point, checked against fresh snapshots.
- [x] The briefs.
- [x] The plan and briefs challenged by another model (Codex, gpt-6.3-astra, high).
- [x] The twelve runs, checked, each faulty one sent back once.
- [x] The three sections on the Proposals tab, with a recommendation per ask, and which picks fit together.
- [x] Stop for the picks. The Swift work is a plan of its own; deleting `SheetLayout` also needs the popovers left open in
      `2026-12-21-panes.md`.

## Picks

- **Ask 3: Opus, direction B.** Every form, Settings and Backpack Mode become one pane beside the sidebar: a dark header
  with the title and its tabs or steps on the rule, raised cards on one 880 pt column, a footer on the same edges. It is
  worked out for 11 forms in 97 states on a local page of its own, beside the comparison. It largely answers ask 1 too.
- **Ask 2: Fable, "Quiet grid"**, with the logo colours back.
- **Ask 4, added after that pick:** the Now, History and Timeline pane in the same look, inside the sidebar
  (`brief-4-work-card.md`): **Astra's**, which opens in its row, redrawn on the Quiet grid.
- **Rendering:** as drawn, so without macOS's thickened text.

The picks are kept in `2026-12-22-design-choices/picked/` and built by `2026-12-22-build-picked-design.md`.

Rules that came out of looking at it:

- When a message above the footer has a fix, its button stands beside Cancel, and the primary stays dim until the fix is
  done, because it would only fail again. The message fits one line.
- An Add button stands where its new row will come: under the list, in the fields' column. A label never carries a button
  under it.
- Every empty state has a title that says what isn't there and a line that says what to do or where it looked: one
  component for the lists, Review Decisions and the work pane.
