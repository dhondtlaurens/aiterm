import { GLASS_DEFS, sheet, mark, round, rect, line, mix, arrive, clamp, f, LAY } from "./glass.mjs";
import { GROUND_DEFS, ground, edge } from "./ground.mjs";
const box = (a, b, c, d, r) => round([[a, b], [c, b], [c, d], [a, d]], r, 44);
/** A chevron whose arms have a width each: the angle makes the lower one look heavier, so it is cut thinner. */
const vee = (a, tip, b, wa, wb) => { const n = (p, q, w) => { const l = Math.hypot(q[0] - p[0], q[1] - p[1]); return [-(q[1] - p[1]) / l * w / 2, (q[0] - p[0]) / l * w / 2]; }, u = n(a, tip, wa), v = n(tip, b, wb), add = (p, d, s) => [p[0] + s * d[0], p[1] + s * d[1]];
  const cross = (s) => { const p = add(a, u, s), q = add(b, v, s), d = [tip[0] - a[0], tip[1] - a[1]], e = [tip[0] - b[0], tip[1] - b[1]], k = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / (d[0] * e[1] - d[1] * e[0]); return [p[0] + d[0] * k, p[1] + d[1] * k]; };
  return round([add(a, u, 1), cross(1), add(b, v, 1), add(b, v, -1), cross(-1), add(a, u, -1)], [5, 7, 5, 5, 3, 5], 8); };
const m = mark("m", [
  { m: "clear", y: -10, T: 24, solid: 1, p: box(-70, 0, 70, 112, 27), rim: 3 },
  { m: "chalk", y: 4, T: 12, late: .1, solid: 1, p: vee([-42, 94], [-6, 62], [-42, 30], 25, 16) },
  { m: "lime", y: 4, T: 12, late: .17, solid: 1, p: (q) => [box(6, 18, mix(14, 50, q), 38, 5)] },
], { stand: [240, 88], size: 1.07 });
export default {
  name: "Prompt on glass", idea: "The prompt every session starts with, in thick glass, standing on the stack.", moves: "The window swings up from its sheet, the prompt after it, and the cursor runs out and lights.",
  motion: { response: .92, damping: .76 }, defs: GLASS_DEFS + GROUND_DEFS + m.defs +
    `<radialGradient id="spill"><stop stop-color="var(--green)" stop-opacity=".8"/><stop offset=".5" stop-color="var(--prompt)" stop-opacity=".3"/><stop offset="1" stop-color="var(--prompt)" stop-opacity="0"/></radialGradient>`,
  draw(u) { const t = clamp(arrive(u, .14));
    return ground + `<g transform="translate(512 536) scale(2.62) translate(-240 -136)">${sheet(48, .8)}${sheet()}<g transform="${LAY}"><ellipse cx="112" cy="78" rx="70" ry="30" fill="var(--sidebar-footer)" fill-opacity=".7" filter="url(#close)"/><ellipse cx="138" cy="118" rx="44" ry="30" fill="url(#spill)" opacity="${f(t)}"/></g>${m.draw(u)}</g>` + edge; },
  small(px) { const g = (a) => `<path d="${a}"/>`; return ground + (px === 16
    ? `<path d="M256 320H384V384H256ZM320 384H448V448H320ZM384 448H512V512H384ZM320 512H448V576H320ZM256 576H384V640H256Z" fill="var(--on-accent)"/><rect x="576" y="576" width="192" height="64" fill="var(--green)"/>`
    : `<path d="M264 288L480 480L264 672" fill="none" stroke="var(--on-accent)" stroke-width="112" stroke-linejoin="round"/><rect x="544" y="608" width="224" height="96" fill="var(--green)"/>`) + edge.replace("12", px === 16 ? "40" : "28"); },
};
