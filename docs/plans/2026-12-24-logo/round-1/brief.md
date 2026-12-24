# Brief: a logo for AiTerm in the header's glass

AiTerm is a native, dark-only macOS app: a sidebar of projects, tasks and tabs that drives real iTerm2 windows in which AI coding agents work, several at a
time, with an Operator, an agent the person chats with. Its forms have a header with an **isometric stack of glass sheets**: one sheet per step, and on
the top sheet a small object of thick glass that lies flat while it waits and **assembles itself upwards** when its sheet reaches the top (`refs/header.png`).
Today's icon (`refs/today.png`) is a green `$` and a cursor on black, borrowed from the terminal. It no longer looks like the app.

**Make the app's new icon out of that visual language.** You are one of three designers; nobody sees the others' work. The person compares six drawings and picks one.

## Deliver two logos

- `terminal.mjs`: **keeps the terminal**. A prompt, a cursor, a command line, made in this glass.
- `free.mjs`: **your own idea**, without a prompt: the stack itself, an agent, a letter, a relation between things, whatever says "many agents at work, in order, under my hand".

The two must be different ideas, not two versions of one. Each file:

```js
export default {
  name: "two or three words", idea: "one plain sentence: what it is and why it fits", moves: "one plain sentence on how it assembles",
  motion: { response: .92, damping: .76 },     // the header's spring, yours to change
  defs: "…",                                   // gradients, clips, filters, once
  draw(u) { return "…svg…"; },                 // 0 lying, before it assembles; 1 at rest: this is the icon. The spring passes 1 a little.
  small(px) { return "…svg…"; },               // the drawing for 32 and 16 px, on the same canvas
};
```

`draw` is a pure, continuous function of `u` over 0 to 1.15; its background is there from 0 on, so it always looks like an icon. Movement is one fluid gesture under a second, parts
overlapping, nothing popping. The still at 1 matters far more than the way there.

## The canvas

1024 × 1024. The icon's rounded square is 100 to 924 (824 wide), and macOS cuts to exactly that shape: fill it to its edges and draw no shadow outside it. It is `SHAPE` in `frame.mjs`.
Two things are drawn over it by the app: an orange DEV pill across the bottom edge (y 780 to 985, x 225 to 800), and a red count over the top right corner (about a third wide).
The logo must survive both, so keep what identifies it out of them.

## What makes it good

1. **One idea, seen in a blink**, with a silhouette of its own among forty other icons. Not a small scene in the middle of a dark tile: big shapes, that fill the square with confidence.
2. **Real size.** People see it at 64 to 128 px in the Dock and 16 to 32 px in lists. `example.mjs` is the header copied literally, and it fails: small, thin, grey mush at 64 px and invisible on a dark
   Dock. Fewer sheets, larger, thicker, brighter; a ground that separates from a dark Dock and a light one; a wide range from near white to near black.
3. **The same family as the header**: its angle (or a deliberate reason to leave it), light from the left, thick panes with bright rims and visible walls, milky glass for what matters and smoked glass for the rest, planes seen through planes. Finer and richer
   than the header, since it is seen large too: a lit ground, inner light, a caustic, a reflection. Never a glossy 2008 button.
4. **Colour**: grey glass with at most one accent. The terminal's green (`--prompt`, `--cursor`, `--green`) may come back as that accent, as light in the glass rather than paint.
5. **16 and 32 px are drawings of their own**: flat or nearly so, three or four shapes on whole pixels (a pixel is 64 units at 16 px, 32 at 32 px), unmistakably the same logo.
6. No vendor logos, nobody else's marks, no text beyond a prompt or a letter used as a form.

## Tools

`glass.mjs` has the header's shapes, panes, sheets and movement, `example.mjs` shows how they fit, `refs/header-marks.mjs` has all 22 marks of the header. Use them, copy and change them, or draw by hand.
Elements allowed: `g path circle ellipse line polyline polygon rect linearGradient radialGradient stop clipPath filter feGaussianBlur`, `style="mix-blend-mode:…"`. No masks, text, images or links. Colours: `var(--…)` from `VARS` in `frame.mjs`, at any opacity.

```
node tool.mjs terminal          rest-terminal.png: every size, on both Docks, with pill and count, beside today's icon
node tool.mjs terminal large    large-terminal.png: 1024
node tool.mjs terminal film     film-terminal.png: twelve moments
```

**Look at the pictures after every change**, the small sizes first. Sketch at least three ideas per logo quickly before you settle, then refine over many rounds until you would put your name to it at every size.
Be your own hardest critic: compare with the best icons in a Mac's Dock, not with the example.

Work only in this folder: read and write nothing outside it, use no network, start no other agents. Finish with a short note per logo: name, idea, weakest point.
