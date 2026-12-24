// The app icon: C4 with the whole stack inside the tile. It has no rim of its own: macOS lays its light and its shadow over the edge of every icon.
// Three drawings: 64 px (macOS scales it down for 16 and 32), 128 px, and 256 px and up.
import { GLASS_DEFS, sheet, mark, rect, round, line, bow, mix, arrive, clamp, f, LAY } from "./round-3/sets/sunk/glass.mjs";
const box = (a, b, c, d, r) => round([[a, b], [c, b], [c, d], [a, d]], r, 72);
/** A lying bar with round ends, fine enough for 1024 px. */
const bar = (a, b, c, d) => { const r = (d - b) / 2; return [...bow(c - r, b + r, r, -90, 90, 32), ...bow(a + r, b + r, r, 90, 270, 32)]; };
/** A chevron whose arms have a width each: the angle makes the lower one look heavier, so it is cut thinner. */
const vee = (a, tip, b, wa, wb) => { const n = (p, q, w) => { const l = Math.hypot(q[0] - p[0], q[1] - p[1]); return [-(q[1] - p[1]) / l * w / 2, (q[0] - p[0]) / l * w / 2]; }, u = n(a, tip, wa), v = n(tip, b, wb), add = (p, d, s) => [p[0] + s * d[0], p[1] + s * d[1]];
  const cross = (s) => { const p = add(a, u, s), q = add(b, v, s), d = [tip[0] - a[0], tip[1] - a[1]], e = [tip[0] - b[0], tip[1] - b[1]], k = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / (d[0] * e[1] - d[1] * e[0]); return [p[0] + d[0] * k, p[1] + d[1] * k]; };
  return round([add(a, u, 1), cross(1), add(b, v, 1), add(b, v, -1), cross(-1), add(a, u, -1)], [5, 7, 5, 5, 3, 5], 8); };
// The outlines are the header's. When small, the prompt grows on its pane and the rims get thicker.
const marks = Object.fromEntries([["big", 1.04, 2.2, 8], ["mid", 1.3, 3, 6]].flatMap(([id, k, rim, T]) => ["lime"].map((cursor) => { const at = ([x, z]) => [x * k, 47 + (z - 47) * k];
  return [id + cursor, mark(id + cursor, [
    { m: id === "mid" ? "dusk" : "smoke", y: -6, T: id === "mid" ? 13 : 17, rim, p: box(-56, 0, 56, 92, 19) },
    { m: id === "mid" ? "chalk" : "bright", y: 3, T, late: .1, solid: 1, rim: rim * .8, p: id === "mid" ? vee([-32, 79], [-5, 57], [-32, 33], 18, 14) : vee([-33, 80], [-6, 58], [-33, 30], 20, 13) },
    { m: cursor, y: 3, T, late: .17, solid: 1, rim: rim * .8, p: (q) => { const [a, b] = id === "mid" ? [3, 18] : at([5, 16]), [c, d] = id === "mid" ? [mix(20, 38, q), 33] : at([mix(22, 42, q), 31]); return [bar(a, b, c, d)]; } }], { foot: [225, 124], size: id === "mid" ? 1.42 : 1.34 })]; })));
const dashes = `<g transform="${LAY}"><rect x="14" y="14" width="157" height="157" rx="8" fill="none" stroke="var(--on-accent)" stroke-opacity=".3" stroke-dasharray="5 5"/></g>`;
const lit = (dy, o) => `<g transform="translate(0 ${dy})" opacity="${o}"><path d="M95 124L228 198Q240 205 252 198L385 124" fill="none" stroke="var(--on-accent)" stroke-opacity=".85" stroke-width="3" stroke-linecap="round"/></g>`;
// Dark at the edges, as Apple's dark icons are: macOS gives every side the same dark tone, which would draw a line on a lighter ground.
const GROUND_DEFS = `<linearGradient id="tile" x1="0" y1="0" x2="0" y2="1"><stop stop-color="var(--surface)"/><stop offset="1" stop-color="var(--sidebar-footer)"/></linearGradient>` +
  `<radialGradient id="halo"><stop stop-color="var(--on-accent)" stop-opacity=".2"/><stop offset=".5" stop-color="var(--on-accent)" stop-opacity=".08"/><stop offset="1" stop-color="var(--on-accent)" stop-opacity="0"/></radialGradient>`;
const GROUND = `<rect width="1024" height="1024" fill="url(#tile)"/><ellipse cx="480" cy="420" rx="370" ry="330" fill="url(#halo)"/>`;
const stack = (px) => px > 200 ? { scale: 2.28, y: -92, second: .7 } : px > 64 ? { scale: 2.28, y: -92, second: .6 } : { scale: 2.5, y: -80, second: 0 };
export default {
  name: "AiTerm", defs: GLASS_DEFS + GROUND_DEFS + marks.biglime.defs + marks.midlime.defs +
    `<radialGradient id="spill"><stop stop-color="var(--green)" stop-opacity=".7"/><stop offset="1" stop-color="var(--prompt)" stop-opacity="0"/></radialGradient>`,
  draw(u, px = 1024) { const big = px > 200, m = marks[big ? "biglime" : "midlime"], t = clamp(arrive(u, .1)), { scale, y, second } = stack(px);
    return GROUND + `<g transform="translate(512 512) scale(${scale}) translate(-240 ${y})">${second ? sheet(28, second) : ""}${sheet()}${big ? dashes : lit(0, .8)}` +
      `<g transform="${LAY}"><ellipse cx="98" cy="92" rx="76" ry="18" fill="var(--sidebar-footer)" fill-opacity=".62" filter="url(#soft)"/><ellipse cx="138" cy="58" rx="42" ry="24" fill="url(#spill)" opacity="${f(t)}"/></g>${m.draw(u)}</g>`; },
};
