import { GLASS_DEFS, sheet, mark, round, pill, mix, arrive, clamp, f, LAY } from "./glass.mjs";
import { GROUND_DEFS, ground, edge } from "./ground.mjs";
const box = (a, b, c, d, r) => round([[a, b], [c, b], [c, d], [a, d]], r, 44);
const m = mark("m", [
  { m: "milk", y: 14, T: 56, solid: 1, rim: 2.2, p: box(-58, 0, 58, 94, 38), ink: [[.12, (q) => [-20, 20].map((e) => pill(e - 8.5, 47 - mix(8.6, 20, q), e + 8.5, 47 + mix(8.6, 20, q))), "sidebar-footer", 1]] },
], { stand: [240, 92], size: 1.16 });
export default {
  name: "The one who looks up", idea: "An agent in glass, risen from its place on the stack, with two cursors for eyes.", moves: "The head swings up from its sheet and the eyes open last.",
  motion: { response: .92, damping: .76 }, defs: GLASS_DEFS + GROUND_DEFS + m.defs,
  draw(u) { return ground + `<g transform="translate(512 536) scale(2.62) translate(-240 -136)">${sheet(48, .8)}${sheet()}<g transform="${LAY}"><ellipse cx="118" cy="86" rx="76" ry="46" fill="var(--sidebar-footer)" fill-opacity=".75" filter="url(#close)"/><ellipse cx="164" cy="42" rx="26" ry="9" fill="var(--on-accent)" fill-opacity=".32" filter="url(#thin)" transform="rotate(-20 164 42)" opacity="${f(clamp(arrive(u)))}"/></g>${m.draw(u)}</g>` + edge; },
  small(px) { return ground + (px === 16
    ? `<rect x="256" y="256" width="512" height="448" rx="120" fill="var(--on-accent)"/><rect x="384" y="384" width="64" height="192" fill="var(--sidebar-footer)"/><rect x="576" y="384" width="64" height="192" fill="var(--sidebar-footer)"/><rect x="192" y="768" width="640" height="64" fill="var(--muted)"/>`
    : `<rect x="256" y="224" width="512" height="448" rx="150" fill="var(--on-accent)"/><rect x="384" y="352" width="64" height="192" rx="32" fill="var(--sidebar-footer)"/><rect x="576" y="352" width="64" height="192" rx="32" fill="var(--sidebar-footer)"/><path d="M192 736H832" stroke="var(--muted)" stroke-width="64" stroke-linecap="round"/>`) + edge.replace("12", px === 16 ? "40" : "28"); },
};
