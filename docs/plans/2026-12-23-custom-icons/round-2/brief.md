# Brief, round two: glass objects that assemble themselves

You are one of three designers of the icons on **AiTerm**'s stack: a dark-only native macOS app whose forms have an isometric
stack of sheets in their dark header, one sheet per step. Continue lifts the top sheet up and away and the next rises into its place.
In round one each designer drew a standing set. The person's answer, in their own words (A2, B2 and C2 are the three sets in `refs/`):

> A2 and C2 is the most appealing concept, but I think they can be more polished, work with glassy materials and depth. Also when
> the icon is not on top of the stack it should be layed down, and in the animation it should "assemble" itself upwards. Think nice
> fluid and organic animation also here. Also add the agent icons here so we make sure the "whole" makes sense, perhaps we should
> give the agents also the same glass icon but with the logo embedded into it. Let each designer work out this. (…) and B2 is
> actually also the same concept.

So: **small glass objects standing on the sheet, that lie flat while their sheet waits and assemble themselves upwards when it reaches
the top.** Look at all three sets in `refs/` (pictures and JSON). Take the best of them, then make something clearly finer. Nobody
sees the others' new work; the person compares the three and picks one, which is then ported to SwiftUI.

## Deliver `set.mjs`

```js
import { logo } from "./logos.mjs";           // logo("claude") in its own colours, centred on 0,0 in a 24 × 24 box
export default {
  name: "two or three words", idea: "one plain sentence on the material", moves: "one plain sentence on how it assembles",
  motion: { response: 0.7, damping: 0.75 },   // the signs' own spring, see below
  defs: `<linearGradient id="front" …>…`,     // your gradients, clips and blurs, once for the whole set
  plate(u) { return "…"; },                   // optional: the sheet itself in your material, same outline
  draw(name, u) { return { face: "…", canvas: "…" }; },
};
```

`draw` is a pure function of `u`, the sign's own position, continuous over −2.2 to 2.2, because the person can turn round half way:

| u | Where the sign is |
| --- | --- |
| −1 and lower | two or more sheets down |
| **0** | one sheet down: **laid down**, its parts flat on the sheet |
| 0 → 1 | its sheet rises to the top: it **assembles itself upwards** |
| **1** | on top, at rest: whole, standing, still |
| 1 → 2 | its sheet leaves, up 96 units and faded out by 2: your choice (stay whole, let go, fold), no fuss |

`u` follows your own spring towards its goal, started with the sheet's (response 0.5, damping 0.86), so signs can trail the sheet and settle
after it. With damping under 1 it passes 1 (and 0) a little: let that read as softness, not as a glitch. Within `draw` you can stagger parts (base
first, then body, then detail), ease, stretch and squash, hinge from flat to upright, let layers slide out of one another, let light travel over the glass. **Fluid and
organic**: parts overlap in time and arrive with weight, nothing pops, blinks, or moves in lockstep, and it is over within about 0.9 s. Back is the reverse by itself.

## The 22 marks

The fifteen signs, with what they say: `branch` New Task's first step · `merge` the merge request to review · `prompt` what the agent is told, a terminal ·
`done` when a signal counts as done · `signal` something happens and starts work by itself · `clock` a schedule · `agents` the agents, several ·
`folder` a project · `archive` finished tasks · `chat` the Operator, an agent the person chats with · `plug` integrations · `panels` interface settings, a window
with a sidebar · `backpack` Backpack Mode, the Mac works while carried · `divider` a rule between groups of projects · `shield` decisions that wait for a yes.

And seven logos, **embedded in your glass** so the whole is one family: the agents `claude codex agy pi` and the services `jira gitlab github`. One glass
body for all of them (or one for agents, one for services), the logo inside or on it, undistorted apart from the projection, recognisable at once, in its own
colours from `logo(name)`. A logo's own shape may never be redrawn. Colour appears only in and right around a logo (its glow in the glass, say); the signs are grey.

New Task runs `branch → claude → prompt`, New Signal `signal → jira → agents → prompt → done`: neighbours have to belong together in weight, height and light.

## Geometry

The drawing is 480 × 366. The top sheet's face is a rounded diamond: left (88,116), top (240,30), right (392,116), bottom (240,202),
centre **(240,116)**, with a lip 10 thick below. The next sheets lie 64 and 124 lower.

- **`face`** (drawn first): the sheet's flat square, 185 × 185, centre (92.5, 92.5), x down to the **right**, y down to the **left**, laid with `matrix(.86 .48 -.86 .48 240 27)`.
- **`canvas`**: the drawing. A point (x, y) on the face raised by z lies at **X = 240 + 0.86·(x − y), Y = 27 + 0.48·(x + y) − z**. So any plane of an object is a
  `<g transform="matrix(…)">` with flat art in it: standing along x it is `matrix(.86 .48 0 -1 …)`, and hinging from lying to standing interpolates that second column. Logos go in the same way.
- At rest stay inside X 96 to 384, Y −4 to 200. In motion more is fine; the header clips 40 above the drawing.
- `engine.mjs` is the stack; it shows exactly how your drawing is used. Don't change it.

**The top sheet covers most of the one below it**, so signs lying there show only while the stack moves, unless your `plate(u)` lets them through. A sheet of real glass, with the
waiting signs faintly in it, may be just what ties the whole together. Try it, and keep the sign on top clearly readable. Same outline (`FACE` and `LIP` in engine.mjs), and don't lose the crisp edges.

**Real size matters most:** the drawing is shown **132 pt wide** (4 units ≈ 1 pt) and **92 pt** in narrow windows. Glass easily turns to grey mush there. Recognition first: a strong
silhouette, a bright rim or front, few big planes, real contrast between lit and shaded. In round one the small thin objects lost; fill the sheet with confidence and sit firmly on it, centred.

**Glass, convincingly:** thickness you can see, a bright rim where light enters (from the left, top left), a darker core, inner light gathering at the far edge, one clean reflection,
light carried onto the sheet as a soft caustic beside the shadow, planes seen through planes. Restraint: this is a quiet app, not a glossy 2008 button.

## What you may use

`g path circle ellipse line polyline polygon rect` with plain attributes; in `defs` also `linearGradient radialGradient stop clipPath filter feGaussianBlur` (ids are lowercase). `clip-path`, `filter` and `fill`
refer with `url(#id)`; `style="mix-blend-mode: plus-lighter|screen|multiply|overlay"`. SwiftUI has all of these. No masks, text, images or other filters. Defs are fixed; what changes with `u` is
geometry, transforms and opacity (a glint travels as a moving shape in a clip). Colours: `var(--…)` of `text muted tertiary control-active button menu surface-raised surface sidebar
field sidebar-footer border border-strong keycap-fill keycap-stroke on-accent` at any opacity, plus the logos' own. Aim for at most about 24 elements a sign, and few blurs.

## Check yourself

```
python3 tool.py set.mjs                          all 22 at rest: rest-132.png, rest-92.png (both real size, Retina), rest-large.png
python3 tool.py set.mjs film branch claude prompt    twelve moments of Continue: film-branch.png (add 0back for Back)
python3 tool.py set.mjs rise chat                one mark at fifteen positions: rise-chat.png
python3 tool.py set.mjs chat                     one mark very large: one-chat.png
```

**Look at the pictures**: the real sizes first, then films of at least six pairs, logos included. A frame half way must look like a deliberate drawing of its own, not like wreckage. Settle the material
and the movement on three marks (say `chat`, `claude`, `branch`) before you draw all 22. Be your own hardest critic and go round until you would put your name to every mark at 132 pt; expect that to take many rounds.
Stay in this folder: read and write nothing outside it, and start no other agents. Finish with a short note: name, idea, movement, weakest mark, anything the SwiftUI port must know, and the last output of the first command.
