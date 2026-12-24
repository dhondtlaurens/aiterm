// The header's own prompt mark on its own stack, tuned per size: what carries it gets larger and brighter, what is only seen large goes when small.
import { GLASS_DEFS, sheet, mark, rect, round, line, pill, mix, arrive, clamp, f, LAY } from "./glass.mjs";
import { GROUND_DEFS, ground, edge } from "./ground.mjs";
const box = (a, b, c, d, r) => round([[a, b], [c, b], [c, d], [a, d]], r, 24);
/** A chevron whose arms have a width each: the angle makes the lower one look heavier, so it is cut thinner. */
const vee = (a, tip, b, wa, wb) => { const n = (p, q, w) => { const l = Math.hypot(q[0] - p[0], q[1] - p[1]); return [-(q[1] - p[1]) / l * w / 2, (q[0] - p[0]) / l * w / 2]; }, u = n(a, tip, wa), v = n(tip, b, wb), add = (p, d, s) => [p[0] + s * d[0], p[1] + s * d[1]];
  const cross = (s) => { const p = add(a, u, s), q = add(b, v, s), d = [tip[0] - a[0], tip[1] - a[1]], e = [tip[0] - b[0], tip[1] - b[1]], k = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / (d[0] * e[1] - d[1] * e[0]); return [p[0] + d[0] * k, p[1] + d[1] * k]; };
  return round([add(a, u, 1), cross(1), add(b, v, 1), add(b, v, -1), cross(-1), add(a, u, -1)], [5, 7, 5, 5, 3, 5], 8); };
// The outlines are the header's. When small, the prompt grows on its pane and the rims get thicker.
const marks = Object.fromEntries([["big", 1.04, 2.2, 8], ["mid", 1.3, 3, 6]].flatMap(([id, k, rim, T]) => ["milk", "lime"].map((cursor) => { const at = ([x, z]) => [x * k, 47 + (z - 47) * k];
  return [id + cursor, mark(id + cursor, [
    { m: id === "mid" ? "dusk" : "smoke", y: -6, T: id === "mid" ? 13 : 17, rim, p: box(-56, 0, 56, 92, 19) },
    { m: id === "mid" ? "chalk" : "milk", y: 3, T, late: .1, solid: 1, rim: rim * .8, p: id === "mid" ? vee([-33, 83], [-3, 59], [-33, 30], 21, 16) : line([[-32, 78], [-6, 57], [-32, 27]].map(at), 15 * k, 4) },
    { m: id === "mid" && cursor === "milk" ? "chalk" : cursor, y: 3, T, late: .17, solid: 1, rim: rim * .8, p: (q) => { const [a, b] = id === "mid" ? [4, 12] : at([5, 16]), [c, d] = id === "mid" ? [mix(24, 45, q), 30] : at([mix(22, 42, q), 31]); return [pill(a, b, c, d)]; } }], { stand: id === "mid" ? [240, 86] : [240, 76], size: id === "mid" ? 1.36 : 1.3 })]; })));
const grid = `<path fill="none" stroke="var(--on-accent)" stroke-opacity=".13" stroke-width="1" d="M40 1L440 231M440 1L40 231M40 65L440 295M440 65L40 295"/><path fill="none" stroke="var(--on-accent)" stroke-opacity=".2" stroke-width="1" stroke-dasharray="4 4" d="M106 126V260M374 126V260M240 200V320"/>`;
const dashes = `<g transform="${LAY}"><rect x="14" y="14" width="157" height="157" rx="8" fill="none" stroke="var(--on-accent)" stroke-opacity=".3" stroke-dasharray="5 5"/></g>`;
const lit = (dy, o) => `<g transform="translate(0 ${dy})" opacity="${o}"><path d="M95 124L228 198Q240 205 252 198L385 124" fill="none" stroke="var(--on-accent)" stroke-opacity=".85" stroke-width="3" stroke-linecap="round"/></g>`;
export default (name, cursor) => ({
  name, idea: cursor === "milk" ? "The prompt mark of the pane header on its own stack, exactly the object the app already shows, tuned for each icon size." : "The header's stack with its air between the sheets, a bolder and simpler prompt at Dock sizes, and the cursor lit in the terminal's green.",
  moves: "As in the header: the pane swings up from its sheet, the prompt after it, and the cursor runs out last.", motion: { response: .92, damping: .76 },
  defs: GLASS_DEFS + GROUND_DEFS + marks["big" + cursor].defs + marks["mid" + cursor].defs +
    `<radialGradient id="spill"><stop stop-color="var(--${cursor === "lime" ? "green" : "on-accent"})" stop-opacity="${cursor === "lime" ? .7 : .4}"/><stop offset="1" stop-color="var(--${cursor === "lime" ? "prompt" : "on-accent"})" stop-opacity="0"/></radialGradient>`,
  draw(u, px = 1024) { const big = px > 200, m = marks[(big ? "big" : "mid") + cursor], t = clamp(arrive(u, .1)), gap = big ? 46 : 50;
    return ground + `<g transform="translate(512 ${big ? 520 : 512}) scale(${big ? 2.56 : 2.7}) translate(-240 -132)">${big ? grid : ""}${big ? sheet(2 * gap, .5) : ""}${sheet(gap, .85)}${big ? "" : lit(gap, .7)}${sheet()}${big ? dashes : ""}${big ? "" : lit(0, 1)}` +
      `<g transform="${LAY}"><ellipse cx="112" cy="80" rx="68" ry="32" fill="var(--sidebar-footer)" fill-opacity=".75" filter="url(#close)"/><ellipse cx="146" cy="62" rx="44" ry="22" fill="url(#spill)" opacity="${f(t)}"/></g>${m.draw(u)}</g>` + edge; },
  small(px) { const c = `var(--${cursor === "lime" ? "green" : "on-accent"})`; return ground + (px === 16
    ? `<path d="M256 256H384V320H256ZM320 320H448V384H320ZM384 384H512V448H384ZM320 448H448V512H320ZM256 512H384V576H256Z" fill="var(--on-accent)"/><rect x="576" y="512" width="192" height="64" fill="${c}"/><path d="M192 704H832V768H192Z" fill="var(--muted)"/>`
    : `<path d="M280 248L472 416L280 584" fill="none" stroke="var(--on-accent)" stroke-width="104" stroke-linejoin="round"/><rect x="544" y="544" width="224" height="96" rx="24" fill="${c}"/><path d="M144 640L512 832L880 640" fill="none" stroke="var(--muted)" stroke-width="44" stroke-linejoin="round"/>`) + edge.replace("12", px === 16 ? "40" : "28"); },
});
