// The header's own prompt mark on its own stack, tuned per size: what carries it gets larger and brighter, what is only seen large goes when small.
import { GLASS_DEFS, sheet, mark, rect, round, line, bow, mix, arrive, clamp, f, LAY } from "./glass.mjs";
import { GROUND_DEFS, ground, edge } from "./ground.mjs";
const box = (a, b, c, d, r) => round([[a, b], [c, b], [c, d], [a, d]], r, 72);
/** A lying bar with round ends, fine enough for 1024 px. */
const bar = (a, b, c, d) => { const r = (d - b) / 2; return [...bow(c - r, b + r, r, -90, 90, 32), ...bow(a + r, b + r, r, 90, 270, 32)]; };
/** A chevron whose arms have a width each: the angle makes the lower one look heavier, so it is cut thinner. */
const vee = (a, tip, b, wa, wb) => { const n = (p, q, w) => { const l = Math.hypot(q[0] - p[0], q[1] - p[1]); return [-(q[1] - p[1]) / l * w / 2, (q[0] - p[0]) / l * w / 2]; }, u = n(a, tip, wa), v = n(tip, b, wb), add = (p, d, s) => [p[0] + s * d[0], p[1] + s * d[1]];
  const cross = (s) => { const p = add(a, u, s), q = add(b, v, s), d = [tip[0] - a[0], tip[1] - a[1]], e = [tip[0] - b[0], tip[1] - b[1]], k = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / (d[0] * e[1] - d[1] * e[0]); return [p[0] + d[0] * k, p[1] + d[1] * k]; };
  return round([add(a, u, 1), cross(1), add(b, v, 1), add(b, v, -1), cross(-1), add(a, u, -1)], [5, 7, 5, 5, 3, 5], 8); };
// The outlines are the header's. When small, the prompt grows on its pane and the rims get thicker.
const marks = Object.fromEntries([["big", 1.04, 2.2, 8], ["mid", 1.3, 3, 6]].flatMap(([id, k, rim, T]) => ["milk", "lime"].map((cursor) => { const at = ([x, z]) => [x * k, 47 + (z - 47) * k];
  return [id + cursor, mark(id + cursor, [
    { m: id === "mid" ? "dusk" : "smoke", y: -6, T: id === "mid" ? 13 : 17, rim, p: box(-56, 0, 56, 92, 19) },
    { m: id === "mid" ? "chalk" : "bright", y: 3, T, late: .1, solid: 1, rim: rim * .8, p: id === "mid" ? vee([-33, 83], [-3, 59], [-33, 30], 21, 16) : vee([-33, 80], [-6, 58], [-33, 30], 20, 13) },
    { m: id === "mid" && cursor === "milk" ? "chalk" : cursor, y: 3, T, late: .17, solid: 1, rim: rim * .8, p: (q) => { const [a, b] = id === "mid" ? [4, 12] : at([5, 16]), [c, d] = id === "mid" ? [mix(24, 45, q), 30] : at([mix(22, 42, q), 31]); return [bar(a, b, c, d)]; } }], { foot: [225, 124], size: id === "mid" ? 1.42 : 1.34 })]; })));
const grid = `<path fill="none" stroke="var(--on-accent)" stroke-opacity=".13" stroke-width="1" d="M40 1L440 231M440 1L40 231M40 65L440 295M440 65L40 295"/><path fill="none" stroke="var(--on-accent)" stroke-opacity=".2" stroke-width="1" stroke-dasharray="4 4" d="M106 126V260M374 126V260M240 200V320"/>`;
const dashes = `<g transform="${LAY}"><rect x="14" y="14" width="157" height="157" rx="8" fill="none" stroke="var(--on-accent)" stroke-opacity=".3" stroke-dasharray="5 5"/></g>`;
const lit = (dy, o) => `<g transform="translate(0 ${dy})" opacity="${o}"><path d="M95 124L228 198Q240 205 252 198L385 124" fill="none" stroke="var(--on-accent)" stroke-opacity=".85" stroke-width="3" stroke-linecap="round"/></g>`;
export default (name, cursor) => ({
  name, idea: cursor === "milk" ? "The prompt mark of the pane header on its own stack, exactly the object the app already shows, tuned for each icon size." : "C3 sunk into the tile as the stack is into the header: the pane stands larger and in the middle, and the tile's edge cuts the lower sheets.",
  moves: "As in the header: the pane swings up from its sheet, the prompt after it, and the cursor runs out last.", motion: { response: .92, damping: .76 },
  defs: GLASS_DEFS + GROUND_DEFS + marks["big" + cursor].defs + marks["mid" + cursor].defs +
    `<radialGradient id="spill"><stop stop-color="var(--${cursor === "lime" ? "green" : "on-accent"})" stop-opacity="${cursor === "lime" ? .7 : .4}"/><stop offset="1" stop-color="var(--${cursor === "lime" ? "prompt" : "on-accent"})" stop-opacity="0"/></radialGradient>`,
  draw(u, px = 1024) { const big = px > 200, m = marks[(big ? "big" : "mid") + cursor], t = clamp(arrive(u, .1)), gap = big ? 40 : 32;
    return ground + `<g transform="translate(512 512) scale(${big ? 2.54 : 2.6}) translate(-240 ${big ? -63 : -60})">${big ? grid : ""}${big ? sheet(2 * gap, .5) : ""}${sheet(gap, .85)}${big ? "" : lit(gap, .7)}${sheet()}${big ? dashes : ""}${big ? "" : lit(0, 1)}` +
      `<g transform="${LAY}"><ellipse cx="98" cy="92" rx="76" ry="18" fill="var(--sidebar-footer)" fill-opacity=".62" filter="url(#soft)"/><ellipse cx="138" cy="58" rx="42" ry="24" fill="url(#spill)" opacity="${f(t)}"/></g>${m.draw(u)}</g>` + edge(); },
  small(px) { const c = `var(--${cursor === "lime" ? "green" : "on-accent"})`; return ground + (px === 16
    ? `<path d="M256 320H384V384H256ZM320 384H448V448H320ZM384 448H512V512H384ZM320 512H448V576H320ZM256 576H384V640H256Z" fill="var(--on-accent)"/><rect x="576" y="576" width="192" height="64" fill="${c}"/><path d="M128 768H896V832H128Z" fill="var(--muted)"/>`
    : `<path d="M280 312L472 480L280 648" fill="none" stroke="var(--on-accent)" stroke-width="104" stroke-linejoin="round"/><rect x="544" y="608" width="224" height="96" rx="24" fill="${c}"/><path d="M96 704L512 912L928 704" fill="none" stroke="var(--muted)" stroke-width="44" stroke-linejoin="round"/>`) + edge(px === 16 ? 40 : 28); },
});
