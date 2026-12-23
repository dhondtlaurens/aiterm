# Brief: signs for the stack

You are one of three designers drawing icons for **AiTerm**, a dark-only native macOS app. Nobody sees another's work.
The person compares all sets side by side, without names, and picks one. Then it is ported to SwiftUI.

## Where they lie

Every form in the app has a dark header with an isometric **stack of sheets** at its right (`today-1.png` to `today-7.png`, enlarged). One
sheet per step. The top one carries a sign. Continue lifts the top sheet straight up and away and the next one rises into
its place, its sign fading in with it. Decoration, but it is the one drawn thing in a quiet app, so it has to be beautiful.

**What is wrong today:** the signs are ordinary upright line icons from a 24-unit box, squashed onto the sheet. They ignore
its edges, its light and its thickness, so they look pasted on. Draw signs that could only have been made for this sheet.

## Your two sets

1. `lying.json`: signs that **lie on the sheet**. They belong to its surface: inlaid, engraved, cut out, printed, plated,
   laid along its edges. No height worth mentioning.
2. `standing.json`: signs that **stand off the sheet**. Small objects or plates with height, in the sheet's own projection
   and its own light, sitting firmly on the face.

Each set needs one strong idea of its own, stated in `idea`, carried through all fifteen signs with one weight, one
corner language and one way of handling light. The two must not look like the same set with a depth switch. Don't draw the first thing that comes to mind: consider several ideas for each, then commit.

## The fifteen signs

| Key | What it says | Today |
| --- | --- | --- |
| `branch` | New Task's first step: the work that starts a branch | git branch: two nodes, a curve |
| `merge` | New Review's first step: the merge request to review | git merge |
| `prompt` | What the agent is told; also a terminal | `>_` |
| `done` | What closes a signal: when it counts as done | a check |
| `signal` | A signal: something happens, and it starts work by itself | a dot with three waves |
| `clock` | A schedule | a clock |
| `agents` | The agents, several of them, chosen for the work | three rings |
| `folder` | A project (a folder on disk) | a folder |
| `archive` | The archive of finished tasks | an archive box |
| `chat` | The Operator, an agent the person chats with | a speech bubble |
| `plug` | Integrations with other services | a plug |
| `panels` | The interface settings | a window with a sidebar |
| `backpack` | Backpack Mode: the Mac keeps working while it is carried | a backpack |
| `divider` | A rule between groups of projects in the sidebar | three lines |
| `shield` | Decisions that wait for the person's yes | a shield with a check |

A better metaphor is welcome when it is recognised faster. Each has to be recognised without its name, and no two may be confused.

## Geometry

The drawing is 480 × 366. The top sheet's face is a rounded diamond: left (88,116), top (240,30), right (392,116), bottom (240,202),
centre **(240,116)**; its lip below is 10 thick. A sign has one or two layers, `face` drawn first, then `canvas`:

- **`face`**: the sheet's own flat square, 185 × 185, centre (92.5, 92.5). x runs down to the **right**, y down to the **left**.
  The kit lays it down with `matrix(.86 .48 -.86 .48 240 27)`. A circle here becomes a true lying ellipse. Stay inside the dashed
  frame, 14 to 171. To place something upright to the viewer yet lying, rotate it by −45° around the centre.
- **`canvas`**: the drawing itself, for whatever has height. A point (x, y) on the face raised by z lies at
  **X = 240 + 0.86·(x − y), Y = 27 + 0.48·(x + y) − z**. Stay inside X 108 to 372, Y 6 to 194.

**Real size matters most.** The drawing is shown **132 pt wide** (scale 0.275) and **92 pt** in narrow windows (0.19). So 4 units are about 1 pt:
a line under 4 units nearly vanishes, today's lines are 5.7 units, and today's signs are about 104 × 58 units. Detail that only
shows enlarged is worth nothing; fill the face with confidence and leave it air.

**Light.** From the left: the lip goes `muted` → `tertiary` on its left half and `control-active` → `button` on its right half; the face
falls from `tertiary` at the top left to `surface-raised` at the right. A box's three sides: top lightest or by its material, left-facing side lit,
right-facing side in shade. The sign itself has to be the brightest thing on the sheet: `text` leads.

## Format

```json
{ "name": "two or three words", "idea": "one plain sentence",
  "signs": { "branch": { "face": "<path d='…' stroke='var(--text)' stroke-width='6'/>", "canvas": "<path …/>" }, "merge": { } } }
```

- Elements: `g path circle ellipse line polyline polygon rect`. Plain attributes only: no `style`, `class`, clip, mask, filter, text or image. SwiftUI has to draw it as paths.
- Colours: `var(--…)` of `text muted tertiary control-active button menu surface-raised surface sidebar field sidebar-footer border border-strong
  keycap-fill keycap-stroke on-accent`, or the kit's two gradients per shape, `url(#g-face)` and `url(#g-lip)` (left to right). Opacity attributes are fine.
  Grey only: colour means status in this app. Fill and stroke default to none.
- Nothing moves by itself: the sign rides its sheet.
- Keep it portable: aim for at most about 12 elements a sign.

## Check yourself

`python3 tool.py lying.json` checks a set and draws `lying-132.png` and `lying-92.png` (real size, Retina) and `lying-large.png`.
`python3 tool.py lying.json branch` draws one sign very large. **Look at the pictures**, first the real sizes. Then be your
own hardest critic, and redraw what is unclear, uneven in weight, off centre, wrong in projection or merely fine. Do at least three rounds for each set.
Writing a small script that generates the JSON is a good way to keep the projection right.

Stay in this folder: read and write nothing outside it, and start no other agents. You are done when both sets pass the check with `BOUNDS ok`
and you would put your name to every sign at 132 pt. Finish with a short note: each set's idea, and its weakest sign.
