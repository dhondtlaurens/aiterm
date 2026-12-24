# Brief, round two: the header's own mark, optimised as the app icon

AiTerm is a dark-only macOS app that drives terminal windows in which AI agents work. In round one three designers each invented new logos from the glass of its pane header. The person's answer:

> Why didn't we just optimise the current one as a logo? (…) Ask each one to draw a version that's this optimised for the icon.

"The current one" is `refs/screenshot.png`, and sharp and large in `refs/header-prompt.png`: **a pane of smoked glass with a milky `>` and `_` on it, standing on the top sheet of an isometric stack of three, on a dark ground with thin construction lines.**
Its exact outlines are the mark `prompt` in `refs/header-marks.mjs`, and `example.mjs` draws them with the kit.

**Draw that object as the app icon.** You are one of three; nobody sees the others' work, and the person compares the three side by side.

## Recognition is the point

Someone who knows the header must see at once: this is it. So the same object, the same angle, the same materials (see-through smoked pane, milky prompt, glass sheets), the same dark calm. Not a new idea, not another composition, not a robot, a letter or a dark monitor with a frame.
**Optimising** is your craft: crop and scale, how many sheets and how far apart, thickness, rims, light, contrast, the ground, how large the prompt is on its pane, which construction lines stay, and what changes per size. A single accent (the terminal's green) is allowed if you think it earns its place; grey is just as welcome.

Copied literally it fails as an icon: thin, small and grey at 64 px, and gone on a dark Dock. In round one the `>` in this angle also turned into a hammer or a lopsided tick when its arms or walls were drawn carelessly: the top wall merging with the face, or the lower arm looking heavier. Solve that within the angle.

## Deliver `header.mjs`

```js
export default {
  name: "two or three words", idea: "one plain sentence: what you optimised", moves: "one plain sentence on how it assembles",
  motion: { response: .92, damping: .76 }, defs: "…",
  draw(u, px = 1024) { return "…svg…"; },   // 1024 canvas. u: 0 lying, 1 at rest (the icon), passes 1 a little. px: the size it is made for, 64 to 1024
  small(px) { return "…svg…"; },            // 32 and 16 px, on the same canvas
};
```

`draw` is pure and continuous in `u` from 0 to 1.15; the movement is the header's: the pane swings up from its sheet, the prompt after it, the cursor runs out last. Use `px` for optical sizes: 512 and 1024 may carry fine detail, 256 less, 128 and 64 should be bolder with fewer parts. It must stay one drawing.

- **Canvas:** 1024 × 1024. The icon's rounded square is 100 to 924 (`SHAPE` in `frame.mjs`); macOS cuts to it. Fill it to the edges, no shadow outside.
- **Drawn over it by the app:** an orange DEV pill (y 780 to 985, x 225 to 800) and a red count on the top right corner, about a third wide. Keep `>_` clear of both.
- **64 and 128 px on a light and a dark Dock decide.** Then 32 and 16: flat or nearly so, on whole pixels (32 and 64 units), still the same mark.
- Elements: `g path circle ellipse line polyline polygon rect linearGradient radialGradient stop clipPath filter feGaussianBlur`, `style="mix-blend-mode:…"`. No masks, text, images, links. Colours: `var(--…)` from `VARS` in `frame.mjs`, at any opacity.

```
node tool.mjs header          rest-header.png: every size, both Docks, pill and count, beside today's icon
node tool.mjs header large    large-header.png: 1024
node tool.mjs header film     film-header.png: twelve moments
```

Look at the pictures after every change, the small sizes first, then beside `refs/header-prompt.png`. Go many rounds and be your own hardest critic. Your own round-one drawings are in `round-one/`, for craft you may want to reuse.
Work only in this folder, use no network, start no other agents, don't change `frame.mjs` or `tool.mjs`; copy what you need from `glass.mjs` into your own file or edit your copy. Finish with a short note: name, what you optimised, weakest point.
