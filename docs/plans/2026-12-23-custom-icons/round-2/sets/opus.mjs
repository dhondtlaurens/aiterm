import { logo, LOGOS } from "./logos.mjs";
// Every mark is panes of glass standing one behind another: a smoked one that says where, a milky one that says what.
// A pane is a flat shape (a to the right along the sheet, b up) with a thickness, hinged on its foot from lying to standing.
const f = (n) => { const s = n.toFixed(2); return s === "-0.00" ? "0" : String(+s); };
const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
const ease = (t) => { t = clamp(t); return t * t * t * (t * (6 * t - 15) + 10); };
const span = (u, a, b) => ease((u - a) / (b - a));
const hump = (t) => Math.sin(Math.PI * clamp(t));

/* ---- shapes ---- */
function round(pts, r, n = 5) {
  const m = pts.length, rs = Array.isArray(r) ? r : Array(m).fill(r), o = [];
  pts.forEach((p, i) => {
    const a = pts[(i + m - 1) % m], b = pts[(i + 1) % m];
    if (!rs[i]) { o.push(p); return; }
    const to = (q) => { const l = Math.hypot(q[0] - p[0], q[1] - p[1]), k = Math.min(rs[i], l / 2) / l; return [p[0] + (q[0] - p[0]) * k, p[1] + (q[1] - p[1]) * k]; };
    const s = to(a), e = to(b);
    for (let k = 0; k <= n; k++) { const t = k / n; o.push([0, 1].map((j) => (1 - t) ** 2 * s[j] + 2 * t * (1 - t) * p[j] + t * t * e[j])); }
  });
  return o;
}
const rect = (x0, z0, x1, z1, r = 0) => round([[x0, z0], [x1, z0], [x1, z1], [x0, z1]], r);
const circ = (x, z, r, n = 36) => Array.from({ length: n }, (_, k) => [x + r * Math.cos(2 * Math.PI * k / n), z + r * Math.sin(2 * Math.PI * k / n)]);
function line(pts, w, r = 0) {
  const h = w / 2, L = [], Q = [];
  pts.forEach((p, i) => {
    const ds = []; if (i) ds.push([p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]]); if (i < pts.length - 1) ds.push([pts[i + 1][0] - p[0], pts[i + 1][1] - p[1]]);
    const ns = ds.map(([a, b]) => { const l = Math.hypot(a, b); return [-b / l, a / l]; });
    let m = ns[0]; if (ns.length === 2) { const t = [ns[0][0] + ns[1][0], ns[0][1] + ns[1][1]], k = 2 / (t[0] ** 2 + t[1] ** 2); m = [t[0] * k, t[1] * k]; }
    L.push([p[0] + m[0] * h, p[1] + m[1] * h]); Q.push([p[0] - m[0] * h, p[1] - m[1] * h]);
  });
  return round(L.concat(Q.reverse()), r, 3);
}
const arch = (r0, r1, z = 0, n = 22) => { const q = (r, k) => [r * Math.cos(Math.PI * k / n), z + r * Math.sin(Math.PI * k / n)], o = []; for (let k = 0; k <= n; k++) o.push(q(r1, k)); for (let k = n; k >= 0; k--) o.push(q(r0, k)); return o; };
const ccw = (p) => p.reduce((s, q, i) => { const o = p[(i + p.length - 1) % p.length]; return s + o[0] * q[1] - q[0] * o[1]; }, 0) > 0 ? p : p.slice().reverse();
const d2 = (p) => "M" + p.map((q) => f(q[0]) + " " + f(q[1])).join("L") + "Z";

/* ---- the marks: panes from back to front; y is how far towards the viewer, T the thickness ---- */
const S = "smoke", M = "milk";
const ink = (...p) => p.map((q) => `<path d="${d2(q)}" fill="var(--sidebar)" fill-opacity=".88"/>`).join("");
const glow = (...p) => p.map((q) => `<path d="${d2(q)}" fill="var(--text)"/>`).join("");
const body = (w, h, r) => rect(-w / 2, 0, w / 2, h, r);
const MARKS = {
  chat: [{ m: S, y: -14, p: round([[-30, 14], [56, 14], [56, 84], [-30, 84]], 14) }, { m: M, y: 14, p: round([[-54, 16], [-34, 16], [-34, -2], [-12, 16], [36, 16], [36, 78], [-54, 78]], [14, 1, 3, 1, 14, 14, 14]), art: ink(circ(-31, 47, 6.5, 16), circ(-9, 47, 6.5, 16), circ(13, 47, 6.5, 16)) }],
  prompt: [{ m: S, y: -8, p: body(116, 90, 13), T: 12 }, { m: M, y: 10, p: line([[-22, 82], [3, 60], [-22, 38]], 14, 2), T: 9, late: .1 }, { m: M, y: 10, p: rect(16, 36, 54, 50, 3), T: 9, late: .2 }],
  done: [{ m: S, y: -12, p: circ(0, 47, 47) }, { m: M, y: 12, p: line([[-28, 60], [2, 30], [52, 82]], 20, 4), T: 12, late: .14 }],
  shield: [{ m: S, y: -14, p: round([[8, 2], [54, 34], [54, 82], [8, 100], [-38, 82], [-38, 34]], [6, 24, 8, 6, 8, 24]) }, { m: M, y: 14, p: round([[-4, -4], [38, 26], [38, 70], [-4, 86], [-46, 70], [-46, 26]], [6, 22, 8, 6, 8, 22]), art: `<path d="${d2(line([[-25, 42], [-9, 27], [20, 56]], 11, 2))}" fill="var(--sidebar)" fill-opacity=".88"/>` }],
  clock: [{ m: S, y: -14, p: circ(10, 50, 46) }, { m: M, y: 14, p: circ(-4, 42, 43), art: ink(line([[-4, 72], [-4, 41], [16, 29]], 9, 2)) }],
  folder: [{ m: S, y: -14, p: round([[-50, 0], [56, 0], [56, 78], [6, 78], [-4, 92], [-50, 92]], [5, 5, 9, 4, 6, 8]) }, { m: M, y: 14, p: round([[-56, 0], [48, 0], [48, 60], [-56, 60]], [5, 5, 9, 9]) }],
  archive: [{ m: S, y: -16, p: body(100, 62, 6) }, { m: M, y: 10, p: rect(-52, 0, 44, 50, 5), art: ink(rect(-20, 24, 12, 34, 4)), T: 14 }, { m: M, y: 16, p: rect(-60, 54, 52, 78, 6), T: 30, late: .17 }],
  panels: [{ m: S, y: -8, p: body(114, 88, 12), T: 12, art: `<path d="${d2(rect(-6, 14, 44, 74, 5))}" fill="var(--text)" fill-opacity=".1"/>` }, { m: M, y: 14, p: rect(-60, 4, -20, 80, 8), art: ink(rect(-52, 60, -29, 67, 3), rect(-52, 44, -29, 51, 3), rect(-52, 28, -29, 35, 3)) }],
  backpack: [{ m: S, y: -16, p: round([[-20, 82], [-20, 104], [28, 104], [28, 82], [48, 74], [48, 4], [-40, 4], [-40, 74]], [2, 9, 9, 2, 14, 8, 8, 14]) }, { m: M, y: 8, p: round([[-46, 0], [36, 0], [36, 84], [-46, 84]], [9, 9, 32, 32]), art: ink(rect(-26, 56, 16, 64, 4)), T: 16 }, { m: M, y: 22, p: round([[-34, 4], [24, 4], [24, 40], [-34, 40]], 8), T: 10, late: .17, art: ink(rect(-34, 27, 24, 31)) }],
  plug: [{ m: S, y: -2, p: rect(-28, 50, -13, 100, 4), T: 10 }, { m: S, y: -2, p: rect(9, 50, 24, 100, 4), T: 10 }, { m: M, y: 12, p: round([[-46, 66], [-46, 44], [-14, 14], [10, 14], [42, 44], [42, 66]], [6, 24, 8, 8, 24, 6]), T: 26 }, { m: S, y: 4, p: rect(-9, -4, 5, 16, 3), T: 12, first: 1 }],
  divider: [{ m: S, y: -34, lay: -50, p: rect(-50, 0, 50, 30, 6), T: 10 }, { m: M, y: 4, p: rect(-68, 0, 68, 46, 7), T: 14 }, { m: S, y: 40, lay: 32, p: rect(-50, 0, 50, 24, 6), T: 10 }],
  agents: [{ m: S, y: -12, lay: -20, p: rect(-70, 0, -22, 54, 14), art: glow(rect(-58, 23, -51, 37, 3), rect(-41, 23, -34, 37, 3)) }, { m: S, y: -12, lay: -20, p: rect(8, 0, 56, 54, 14), art: glow(rect(22, 23, 29, 37, 3), rect(39, 23, 46, 37, 3)), late: .09 }, { m: M, y: 40, lay: 38, p: rect(8, 0, 60, 58, 15), T: 16, late: .18, art: ink(rect(21, 24, 29, 40, 4), rect(39, 24, 47, 40, 4)) }],
  signal: [{ m: S, y: 2, p: arch(68, 84), T: 12, late: .2 }, { m: M, y: 5, p: arch(41, 57), T: 12, late: .1 }, { m: M, y: 8, p: arch(14, 30), T: 12, late: .03 }].concat([{ m: M, y: 11, p: circ(0, 7, 8, 18), T: 14 }]),
  branch: [{ m: S, y: 0, p: rect(-50, 0, -35, 98, 5), T: 8 }, { m: M, y: 2, p: line([[-40, 38], [40, 38], [40, 72]], 15, 3), T: 8, late: .1 }, { m: S, y: 5, p: circ(-42.5, 20, 20), T: 9, late: .04 }, { m: M, y: 6, p: circ(40, 82, 22), T: 9, late: .18 }],
  merge: [{ m: S, y: 0, p: rect(-50, 0, -35, 98, 5), T: 8 }, { m: M, y: 2, p: line([[40, 24], [40, 66], [-40, 66]], 15, 3), T: 8, late: .1 }, { m: M, y: 5, p: circ(40, 20, 20), T: 9, late: .04 }, { m: M, y: 6, p: circ(-42.5, 68, 22), T: 9, late: .18 }],
};
const FIT = { claude: 1, codex: 1, github: 1, jira: .9, gitlab: 1.04, pi: .92, agy: 1.24 };
const HUE = { claude: "#D97757", codex: "var(--text)", agy: "#749BFF", pi: "var(--text)", jira: "#2684FF", gitlab: "#FC6D26", github: "var(--text)" };
for (const k of LOGOS) MARKS[k] = [{ m: S, y: -12, p: rect(-38, 6, 58, 98, 24), T: 10 }, { m: "clear", y: 14, p: rect(-54, -2, 42, 90, 24), T: 14, hue: HUE[k], art: `<g transform="translate(-6 44) scale(${f(2.55 * FIT[k])} ${f(-2.55 * FIT[k])})">${logo(k)}</g>` }];
for (const k in MARKS) MARKS[k].forEach((p, i) => { p.p = ccw(p.p); p.id = `c-${k}-${i}`; p.d = d2(p.p); p.T ??= 12; }), MARKS[k].forEach((p, _, all) => { p.top = Math.max(...all.flatMap((o) => o.p.map((q) => q[1]))); });

/* ---- one pane at an angle ---- */
const look = {
  smoke: { back: ["tertiary", .3], top: ["muted", .75], side: ["control-active", .8], face: "smoke", rim: "rimdim", shine: .1 },
  milk: { back: ["muted", .5], top: ["text", .8], side: ["tertiary", .95], face: "milk", rim: "rim", shine: .3 },
  clear: { back: ["button", .9], top: ["text", .75], side: ["tertiary", .9], face: "clear", rim: "rim", shine: .1 },
};
const HOME = 7; // a standing mark comes this much towards the viewer, so it looks centred
function pane(k, p, u) {
  const L = look[p.m], late = p.late ?? (p.m === S ? 0 : .11), from = .08 + late, r = (u - from) / (Math.min(1, .84 + late) - from), t = ease(r), go = Math.max(0, u - 1);
  // It stretches while it swings, and what the spring passes 1 by leans it back a little: that is the sway as it settles.
  const th = (t + 1.5 * clamp(u - 1, 0, .12)) * Math.PI / 2, c = Math.cos(th), s = Math.sin(th);
  const tall = 1 + .12 * hump(r), y = (p.top / 2 - 4 + (p.lay || 0)) * (1 - t) + p.y * t + HOME * t, z = 9 * hump(r) + go * (6 + p.y * .25), X0 = HOME * t;
  const w = [.86 * c * tall, (-.48 * c - s) * tall], n = [-.86 * s, -c + .48 * s], X = 240 + .86 * (X0 - y), Y = 27 + .48 * (185 + X0 + y) - z, T = p.T * (.45 + .55 * t);
  const at = (q, back) => [X + .86 * q[0] + w[0] * q[1] - (back ? T * n[0] : 0), Y + .48 * q[0] + w[1] * q[1] - (back ? T * n[1] : 0)];
  const F = p.p.map((q) => at(q)), B = p.p.map((q) => at(q, 1)); let top = "", side = "";
  p.p.forEach((q, i) => {
    const j = (i + 1) % p.p.length, na = p.p[j][1] - q[1], nb = q[0] - p.p[j][0];
    if (na + nb * (.96 * s - c) <= 0) return;
    const quad = d2([F[i], F[j], B[j], B[i]]); if (nb > na * .8) top += quad; else side += quad;
  });
  const m = `matrix(.86 .48 ${f(w[0])} ${f(w[1])} ${f(X)} ${f(Y)})`, glint = -70 + 95 * span(u, .4 + late, 1.04);
  return `<path d="${d2(B)}" fill="var(--${L.back[0]})" fill-opacity="${L.back[1]}" stroke="var(--text)" stroke-opacity=".25" stroke-width="1.2"/>` +
    `<path d="${side || "M0 0"}" fill="var(--${L.side[0]})" fill-opacity="${L.side[1]}"/><path d="${top || "M0 0"}" fill="var(--${L.top[0]})" fill-opacity="${L.top[1]}"/>` +
    `<g transform="${m}"><path d="${p.d}" fill="url(#${L.face})"/><g clip-path="url(#${p.id})">` +
    (p.hue ? `<circle cx="-6" cy="44" r="46" fill="${p.hue}" fill-opacity=".34" filter="url(#soft)"/>` : "") +
    `<path d="M${f(glint - 90)} -10H${f(glint - 26)}L${f(glint + 34)} 110H${f(glint - 30)}Z" fill="var(--on-accent)" fill-opacity="${L.shine}"/>${p.art || ""}<path d="${p.d}" stroke="var(--${p.m === "milk" ? "tertiary" : "text"})" stroke-opacity="${p.m === "milk" ? .35 : .16}" stroke-width="9" filter="url(#thin)"/></g>` +
    `<path d="${p.d}" stroke="url(#${L.rim})" stroke-width="2.6"/></g>`;
}
const stops = (...s) => s.map(([o, c, a]) => `<stop offset="${o}" stop-color="var(--${c})" stop-opacity="${a}"/>`).join("");
export default {
  name: "Two panes", idea: "Every mark is two panes of glass, a smoked one behind and a milky one in front; the logos sit inside the front pane and tint it.",
  moves: "The panes lie on each other while they wait, swing up from their feet one after another, sway once past upright and settle as a glint crosses them.",
  motion: { response: .92, damping: .76 },
  defs: `<linearGradient id="milk" x1="0" y1="1" x2="1" y2="0">${stops([0, "on-accent", 1], [.42, "text", .88], [1, "muted", .56])}</linearGradient>` +
    `<linearGradient id="smoke" x1="0" y1="1" x2="1" y2="0">${stops([0, "muted", .62], [.5, "tertiary", .5], [1, "control-active", .75])}</linearGradient>` +
    `<linearGradient id="clear" x1="0" y1="1" x2="1" y2="0">${stops([0, "control-active", .9], [.5, "sidebar", .9], [1, "field", .92])}</linearGradient>` +
    `<linearGradient id="rim" x1="0" y1="1" x2="1" y2="0">${stops([0, "on-accent", 1], [.5, "text", .85], [1, "text", .5])}</linearGradient>` +
    `<linearGradient id="rimdim" x1="0" y1="1" x2="1" y2="0">${stops([0, "text", .95], [.5, "muted", .6], [1, "muted", .55])}</linearGradient>` +
    `<linearGradient id="sheet" x2=".95" y2=".6">${stops([0, "tertiary", .72], [.48, "control-active", .6], [1, "surface-raised", .62])}</linearGradient>` +
    `<filter id="soft" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="9"/></filter><filter id="thin"><feGaussianBlur stdDeviation="2.2"/></filter><filter id="close" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="4.5"/></filter>` +
    Object.values(MARKS).flat().map((p) => `<clipPath id="${p.id}"><path d="${p.d}"/></clipPath>`).join(""),
  plate: () => `<path d="M88 116V125Q88 130 95 134L228 208Q240 215 252 208L385 134Q392 130 392 125V116Q392 120 385 124L252 198Q240 205 228 198L95 124Q88 120 88 116Z" fill="url(#g-lip)" fill-opacity=".85" stroke="var(--border-strong)"/><path d="M95 108L228 34Q240 27 252 34L385 108Q399 116 385 124L252 198Q240 205 228 198L95 124Q81 116 95 108Z" fill="url(#sheet)" stroke="var(--muted)"/><path d="M95 124L228 198Q240 205 252 198L385 124" stroke="var(--text)" stroke-opacity=".5"/><g transform="matrix(.86 .48 -.86 .48 240 27)"><rect x="14" y="14" width="157" height="157" rx="8" stroke="var(--keycap-stroke)" stroke-dasharray="4 4"/></g>`,
  draw(k, u) {
    const panes = MARKS[k], t = span(u, .05, .95), hue = HUE[k] || "var(--text)";
    const face = `<ellipse cx="${f(92.5 + 29 * t)}" cy="${f(92.5 + 5 * t)}" rx="${f(56 - 4 * t)}" ry="${f(46 - 22 * t)}" fill="var(--field)" fill-opacity="${f(.35 + .3 * t)}" filter="url(#close)"/>` +
      `<ellipse cx="${f(92.5 + 40 * t)}" cy="${f(92.5 - 28 * t)}" rx="34" ry="13" fill="${hue}" fill-opacity="${f(.26 * t)}" filter="url(#close)"/>`;
    return { face, canvas: `<g opacity="${f(.42 + .58 * span(u, 0, .45))}">${panes.map((p) => pane(k, p, u)).join("")}</g>` };
  },
};
