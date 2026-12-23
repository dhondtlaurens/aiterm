import { logo, LOGOS } from "./logos.mjs";
// Every mark is panes of glass standing one behind another: a smoked one that says where, a milky one that says what.
// A pane is one or more flat outlines (a to the right along the sheet, b up) with a thickness, hinged on its foot from lying to standing.
// An outline, or what is inked on a pane, may be a function of q: 0 while the pane lies, 1 once it stands. That is how details move.
const f = (n) => { const s = n.toFixed(2); return s === "-0.00" ? "0" : String(+s); };
const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
const ease = (t) => { t = clamp(t); return t * t * t * (t * (6 * t - 15) + 10); };
const span = (u, a, b) => ease((u - a) / (b - a));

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
const ccw = (p) => p.reduce((s, q, i) => { const o = p[(i + p.length - 1) % p.length]; return s + o[0] * q[1] - q[0] * o[1]; }, 0) > 0 ? p : p.slice().reverse();
const d2 = (p) => "M" + p.map((q) => f(q[0]) + " " + f(q[1])).join("L") + "Z";
const D = Math.PI / 180, mix = (a, b, t) => a + (b - a) * t;
/** Points along a circle, degrees, 0 to the right and 90 up. */
const bow = (x, z, r, a0, a1, n = 12) => Array.from({ length: n + 1 }, (_, k) => { const a = (a0 + (a1 - a0) * k / n) * D; return [x + r * Math.cos(a), z + r * Math.sin(a)]; });
/** A soft rod along a path, with round ends; t draws only the first part of it. The number of points never changes. */
function rod(pts, w, t = 1, n = 22) {
  const L = [0]; for (let i = 1; i < pts.length; i++) L.push(L[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]));
  const on = (l) => { let i = 1; while (i < pts.length - 1 && L[i] < l) i++; const k = (l - L[i - 1]) / (L[i] - L[i - 1]); return [0, 1].map((j) => mix(pts[i - 1][j], pts[i][j], k)); };
  const all = L[L.length - 1] * Math.max(t, .02), c = Array.from({ length: n + 1 }, (_, k) => on(all * k / n)), h = w / 2, left = [], right = [];
  const dir = c.map((_, i) => { const a = c[Math.max(0, i - 1)], b = c[Math.min(n, i + 1)]; return Math.atan2(b[1] - a[1], b[0] - a[0]) / D; });
  c.forEach((p, i) => { left.push(bow(p[0], p[1], h, dir[i] + 90, dir[i] + 90, 1)[0]); right.push(bow(p[0], p[1], h, dir[i] - 90, dir[i] - 90, 1)[0]); });
  return [...right, ...bow(c[n][0], c[n][1], h, dir[n] - 90, dir[n] + 90, 8).slice(1, -1), ...left.reverse(), ...bow(c[0][0], c[0][1], h, dir[0] + 90, dir[0] + 270, 8).slice(1, -1)];
}
const dot = (x, z, r) => circ(x, z, r, 18);
const pill = (x0, z0, x1, z1) => rod(x1 - x0 > z1 - z0 ? [[x0 + (z1 - z0) / 2, (z0 + z1) / 2], [x1 - (z1 - z0) / 2, (z0 + z1) / 2]] : [[(x0 + x1) / 2, z0 + (x1 - x0) / 2], [(x0 + x1) / 2, z1 - (x1 - x0) / 2]], Math.min(x1 - x0, z1 - z0), 1, 2);

/* ---- the marks: panes from back to front ----
   y     how far towards the viewer        T     thickness
   late  how long it waits before it swings  lift  how high above its place it starts, for what comes down or slides in
   ink   what is inked on its face, each [delay, q => outlines]                                                        */
const S = "smoke", M = "milk";
const body = (w, h, r) => rect(-w / 2, 0, w / 2, h, r);
/** An agent is a head with two eyes that open. */
const agent = (x, y, m, o = {}) => { const { k = 1, up = 0, ...rest } = o, P = (p) => p.map((q) => [x + q[0] * k, up + q[1] * k]); return { m, y, T: 26 * k, late: 0, p: P(rect(-32, 0, 32, 52, 19)), eyes: m === S,
  ink: [[.12, (q) => [-11.5, 11.5].map((e) => P(pill(e - 4.6, 26 - mix(4.5, 10, q), e + 4.6, 26 + mix(4.5, 10, q))))]], ...rest }; };
const tick = (x, z, k, w) => (q) => [line([[x - 17 * k, z + 1 * k], [x - 5 * k, z - 12 * k], [x - 5 * k + 22 * k * mix(.3, 1, q), z - 12 * k + 26 * k * mix(.3, 1, q)]], w, w * .3)];
/** A line that leaves one height upright and reaches another upright. */
const bend = (x0, z0, x1, z1, n = 14) => Array.from({ length: n + 1 }, (_, i) => { const t = i / n, s = 1 - t, h = (z1 - z0) * .56; return [s ** 3 * x0 + 3 * s * s * t * x0 + 3 * s * t * t * x1 + t ** 3 * x1, s ** 3 * z0 + 3 * s * s * t * (z0 + h) + 3 * s * t * t * (z1 - h) + t ** 3 * z1]; });
const MARKS = {
  // A trunk, and a line that leaves it in one soft bend; the knots close it off.
  branch: [
    { m: S, y: 0, T: 10, p: rod([[-32, 17], [-32, 82]], 13) },
    { m: M, y: 1, T: 10, late: .06, p: (q) => [rod([[-32, 20], [-32, 26], ...bow(-10, 26, 22, 180, 90, 8).slice(1), ...bow(10, 70, 22, 270, 360, 8), [32, 74]], 13, q, 30)] },
    { m: M, y: 6, T: 16, late: .02, p: circ(-32, 18, 18), ink: [[.05, (q) => [dot(-32, 18, 7.5 * q)]]] },
    { m: M, y: 6, T: 16, late: .1, p: circ(-32, 82, 18), ink: [[.05, (q) => [dot(-32, 82, 7.5 * q)]]] },
    { m: M, y: 6, T: 16, late: .18, p: circ(32, 78, 18), ink: [[.05, (q) => [dot(32, 78, 7.5 * q)]]] }],
  // Two lines that flow into one; the arrow climbs last.
  merge: [
    { m: S, y: 0, T: 12, plain: 1, p: (q) => [rod([[33, 7], ...bend(33, 12, 0, 64)], 14, q, 26)] },
    { m: M, y: 2, T: 12, late: .06, p: (q) => [rod([[-33, 7], ...bend(-33, 12, 0, 60), [0, 74]], 14, q, 30)] },
    { m: M, y: 5, T: 16, late: .16, lift: -22, p: round([[-27, 68], [27, 68], [0, 102]], [8, 8, 6]) }],
  prompt: [
    { m: S, y: -6, T: 14, p: body(112, 90, 17) },
    { m: M, y: 3, T: 7, late: .1, p: line([[-32, 75], [-7, 56], [-32, 27]], 14, 4) },
    { m: M, y: 3, T: 7, late: .17, p: (q) => [pill(5, 17, mix(20, 40, q), 31)] }],
  done: [{ m: S, y: -8, T: 13, p: circ(0, 47, 47) }, { m: M, y: 3, T: 9, late: .1, p: (q) => [line([[-28, 51], [-5, 32], [-5 + 39 * mix(.3, 1, q), 32 + 52 * mix(.3, 1, q)]], 18, 5)] }],
  // A mast with a light on top; the waves leave it to both sides, the near ones first.
  signal: [
    { m: S, y: 0, T: 11, p: rod([[0, 7], [0, 56]], 13) },
    { m: S, y: 0, T: 11, late: .19, p: (q) => { const r = mix(34, 60, q); return [bow(0, 58, r, -40, 40), bow(0, 58, r, 140, 220)].map((c) => rod(c, 13)); } },
    { m: M, y: 2, T: 12, late: .11, p: (q) => { const r = mix(18, 36, q); return [bow(0, 58, r, -42, 42), bow(0, 58, r, 138, 222)].map((c) => rod(c, 13)); } },
    { m: M, y: 6, T: 18, late: .04, p: circ(0, 58, 14) }],
  clock: [{ m: S, y: -14, p: circ(4, 47, 45) }, { m: M, y: 12, p: circ(-4, 45, 45), ink: [
    [0, (q) => { const m = 90 + 330 * (1 - q); return [rod([[-4, 45], bow(-4, 45, 29, m, m, 1)[0]], 8, 1, 4)]; }],
    [.05, (q) => { const h = -30 + 110 * (1 - q); return [rod([[-4, 45], bow(-4, 45, 20, h, h, 1)[0]], 8, 1, 4)]; }]] }],
  // Three of them, each its own size: they come together, they do not line up.
  agents: [agent(30, -44, S, { k: 1.02, lay: -30, late: .05 }), agent(-32, 6, M, { k: 1.34, lay: 14 }), agent(47, 40, M, { k: .78, lay: 36, late: .15, lift: 14 })],
  folder: [
    { m: S, y: -15, p: round([[-52, 0], [52, 0], [52, 78], [4, 78], [-6, 92], [-52, 92]], [6, 6, 10, 4, 6, 9]) },
    { m: M, y: -1, T: 4, late: .12, lift: -34, p: rect(-38, 20, 40, 76, 5), ink: [[.1, (q) => [pill(-28, 64, mix(-18, 22, q), 69)]]] },
    { m: M, y: 13, late: .05, p: rect(-54, 0, 50, 58, 10) }],
  archive: [
    { m: S, y: -12, p: body(94, 60, 7) },
    { m: M, y: 10, T: 14, late: .04, p: rect(-48, 0, 46, 54, 8), ink: [[.12, (q) => [pill(-1 - mix(8, 17, q), 24, -1 + mix(8, 17, q), 34)]]] },
    { m: M, y: 15, T: 32, late: .15, lift: 24, p: rect(-56, 58, 54, 82, 7) }],
  chat: [
    { m: S, y: -14, p: rect(-28, 20, 54, 92, 18) },
    { m: M, y: 14, late: .06, p: round([[-54, 17], [-38, 17], [-38, 0], [-16, 17], [36, 17], [36, 82], [-54, 82]], [18, 1, 3, 1, 18, 18, 18]), ink: [-31, -9, 13].map((x, i) => [.03 + .05 * i, (q) => [dot(x, 50, mix(2.5, 7, q))]]) }],
  plug: [
    { m: S, y: -1, T: 11, late: .15, lift: -30, p: rect(-25, 62, -12, 98, 4) }, { m: S, y: -1, T: 11, late: .2, lift: -30, p: rect(12, 62, 25, 98, 4) },
    { m: S, y: 0, T: 12, p: rect(-8, 0, 8, 34, 3) },
    { m: M, y: 7, T: 17, late: .06, p: round([[-39, 72], [-39, 45], [-17, 27], [17, 27], [39, 45], [39, 72]], [7, 22, 12, 12, 22, 7]) }],
  panels: [
    { m: S, y: -8, p: body(112, 88, 14), ink: [[.1, (q) => [rect(-10, 14, mix(8, 42, q), 74, 6)], "text", .1]] },
    { m: M, y: 13, late: .08, p: rect(-56, 2, -14, 86, 10), ink: [62, 44, 26].map((z, i) => [.02 + .05 * i, (q) => [pill(-48, z, mix(-38, -22, q), z + 8)]]) }],
  backpack: [
    { m: S, y: -13, T: 11, p: round([[-20, 78], [-20, 104], [28, 104], [28, 78], [48, 70], [48, 0], [-40, 0], [-40, 70]], [2, 12, 12, 2, 18, 10, 10, 18]) },
    { m: M, y: 5, T: 13, late: .05, p: round([[-45, 0], [39, 0], [39, 86], [-45, 86]], [12, 12, 34, 34]), ink: [[.12, (q) => [pill(-3 - mix(6, 18, q), 60, -3 + mix(6, 18, q), 68)]]] },
    { m: M, y: 20, T: 13, late: .12, p: rect(-33, 4, 27, 43, 11), ink: [[.08, (q) => [pill(-23, 27, mix(-12, 17, q), 33)]]] }],
  // Two rows, and the rule that comes between them.
  divider: [
    { m: S, y: 0, T: 13, p: rect(-45, 0, 45, 29, 9), ink: [[.1, (q) => [dot(-30, 14.5, 5 * q), pill(-17, 11, mix(-7, 30, q), 18)], "text", .85]] },
    { m: S, y: 0, T: 13, late: .1, p: rect(-45, 65, 45, 94, 9), ink: [[.1, (q) => [dot(-30, 79.5, 5 * q), pill(-17, 76, mix(-7, 30, q), 83)], "text", .85]] },
    { m: M, y: 8, T: 26, late: .17, p: (q) => [pill(-mix(24, 60, q), 40, mix(24, 60, q), 52)] }],
  shield: [[S, -13, 5, 0], [M, 12, -4, .05]].map(([m, y, x, late]) => ({ m, y, late, p: [[x, 0], ...[0, 1, 2, 3, 4, 5, 6].map((k) => { const t = k / 6; return [x + 2 * t * (1 - t) * 40 + t * t * 42, 2 * t * (1 - t) * 14 + t * t * 50]; }).slice(1), [x + 42, 80], [x + 38, 85], [x, 98], [x - 38, 85], [x - 42, 80], ...[6, 5, 4, 3, 2, 1].map((k) => { const t = k / 6; return [x - 2 * t * (1 - t) * 40 - t * t * 42, 2 * t * (1 - t) * 14 + t * t * 50]; })], ink: m === M ? [[.08, tick(x - 1, 52, 1.05, 11)]] : [] })),
};
const FIT = { claude: 1, codex: 1, github: 1, jira: .9, gitlab: 1.04, pi: .92, agy: 1.24 };
const HUE = { claude: "#D97757", codex: "var(--text)", agy: "#749BFF", pi: "var(--text)", jira: "#2684FF", gitlab: "#FC6D26", github: "var(--text)" };
export const AGENTS = ["claude", "codex", "agy", "pi"];
const tile = (k, x, y, o) => ({ m: "clear", y, T: 15, hue: HUE[k], at: x, p: rect(x - 48, o.up || 0, x + 48, 96 + (o.up || 0), 25), logo: `<g transform="translate(${x} ${48 + (o.up || 0)}) scale(${f(2.62 * FIT[k])} ${f(-2.62 * FIT[k])})">${logo(k)}</g>`, ...o });
// An agent looks out from before its maker's pane. A service is connected: its pane drops into a dock, and its light runs out over the sheet.
for (const k of LOGOS) MARKS[k] = AGENTS.includes(k)
  ? [tile(k, 14, -26, { lay: -12 }), agent(4, 46, M, { k: 1.02, lay: 44, late: .13 })]
  : [{ m: S, y: -18, T: 14, lay: 8, p: rect(-62, 0, 62, 20, 7) }, tile(k, 0, -4, { lay: -8, late: .04, lift: 30, up: 9 }), { m: M, y: 13, T: 15, lay: 8, late: .02, p: rect(-62, 0, 62, 20, 7), ink: [[.2, (q) => [pill(-mix(5, 30, q), 7.5, mix(5, 30, q), 12.5)], HUE[k], 1]] }];
/** The lines a service's light runs along, on the sheet from the foot of its dock: [start, bend, end] along the sheet. */
const LINES = [[-36, 26, -62, 66], [-12, 20, -24, 76], [12, 26, 24, 70], [36, 20, 58, 60]];
const lines = (k, x, y, u) => { const all = LINES.map(([a, b, c, d], i) => { const t = arrive(u, .2 + .02 * i), p = [[x + a, y + 14], [x + a, y + b], [x + c, y + b + Math.abs(c - a)], [x + c, y + d]], L = [0]; for (let n = 1; n < 4; n++) L.push(L[n - 1] + Math.hypot(p[n][0] - p[n - 1][0], p[n][1] - p[n - 1][1]));
    const to = L[3] * t, at = (l) => { let n = 1; while (n < 3 && L[n] < l) n++; const s = (l - L[n - 1]) / (L[n] - L[n - 1] || 1); return [0, 1].map((j) => mix(p[n - 1][j], p[n][j], s)); }, q = p.map((_, n) => at(Math.min(L[n], to))), e = q[3];
    return { d: "M" + q.map((v) => f(v[0]) + " " + f(v[1])).join("L"), e, t }; }), d = all.map((l) => l.d).join(""), o = f(clamp(all[0].t * 4));
  return `<path d="${d}" stroke="${HUE[k]}" stroke-width="8" stroke-opacity=".38" stroke-linecap="round" filter="url(#close)" opacity="${o}"/><path d="${d}" stroke="${HUE[k]}" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" opacity="${o}"/>` +
    all.map((l) => `<circle cx="${f(l.e[0])}" cy="${f(l.e[1])}" r="${f(5 * l.t)}" fill="${HUE[k]}"/>`).join(""); };
for (const k in MARKS) MARKS[k].forEach((p, i) => {
  const at = typeof p.p === "function" ? p.p : () => (Array.isArray(p.p[0][0]) ? p.p : [p.p]);
  p.live = typeof p.p === "function"; p.out = (q) => at(q).map(ccw); p.rest = p.out(1); p.id = `c-${k}-${i}`; p.d = p.rest.map(d2).join(""); p.T ??= 12; p.late ??= 0;
  p.mid = p.rest.flat().reduce((s, q) => [Math.min(s[0], q[1]), Math.max(s[1], q[1])], [1e9, -1e9]);
});

/* ---- one pane at an angle ---- */
const look = {
  smoke: { back: ["tertiary", .3], top: ["muted", .75], side: ["control-active", .8], face: "smoke", rim: "rimdim", shine: .1 },
  milk: { back: ["muted", .5], top: ["text", .8], side: ["tertiary", .95], face: "milk", rim: "rim", shine: .3 },
  clear: { back: ["button", .9], top: ["text", .75], side: ["tertiary", .9], face: "clear", rim: "rim", shine: .1 },
};
/** What the spring passes 1 by, dying out on the way up, so a leaving mark keeps its shape. */
const past = (u) => { const e = Math.max(0, u - 1); return e * Math.exp(-((e / .12) ** 2)); };
/** From 0 to 1 in one movement. A part starts when its turn comes, and every part reaches 1 exactly at u = 1 while still moving at
    speed CARRY; past 1 it goes on at that same speed, so the overshoot is the end of the rise and not a second movement. */
const CARRY = 1.5, FROM = .08;
const arrive = (u, late) => { if (u >= 1) return 1 + CARRY * past(u); const w = 1 - FROM - late, r = clamp((u - FROM - late) / w), s = CARRY * w; return r ** 3 * (10 - 15 * r + 6 * r * r + s * (-4 + 7 * r - 3 * r * r)); };
/** A swell on the way that begins and ends without a jolt. */
const swell = (u, late) => { const r = clamp((u - FROM - late) / (1 - FROM - late)); return 16 * r * r * (1 - r) ** 2; };
const LIE = [240, 115.8];
function pose(p, u) {
  const t = arrive(u, p.late), go = Math.max(0, u - 1) ** 2, up = swell(u, p.late);
  const th = t * Math.PI / 2, c = Math.cos(th), s = Math.sin(th), tall = 1 + .1 * up, T = p.T * (.45 + .55 * t);
  const y = (p.top / 2 + (p.lay || 0)) * (1 - t) + p.y * t, z = T * (1 - t) + 7 * up + go * (6 + p.y * .25) + (p.lift || 0) * s * (1 - arrive(u, p.late + .06));
  const out = p.from ? 1 - arrive(u, p.late + .1) : 0, dx = out * s * (p.from ? p.from[0] : 0), dy = out * s * (p.from ? p.from[1] : 0);
  return { t, s, c, T, w: [.86 * c * tall, (-.48 * c - s) * tall], n: [-.86 * s, -c + .48 * s], X: .86 * (dx - y - dy), Y: .48 * (y + dx + dy) - z };
}
const place = (g, q, back) => [g.X + .86 * q[0] + g.w[0] * q[1] - (back ? g.T * g.n[0] : 0), g.Y + .48 * q[0] + g.w[1] * q[1] - (back ? g.T * g.n[1] : 0)];
for (const k in MARKS) { const top = Math.max(...MARKS[k].map((p) => p.mid[1])); MARKS[k].forEach((p) => { p.top = top; }); }

/* ---- the same centre, the same foot and the same size for every mark ----
   Measured on the outlines as they stand and as they lie, so no mark is placed by eye. */
const box = (k, u) => MARKS[k].flatMap((p) => { const g = pose(p, u); return p.rest.flat().flatMap((q) => [place(g, q), place(g, q, 1)]); }).reduce((b, q) => [Math.min(b[0], q[0]), Math.min(b[1], q[1]), Math.max(b[2], q[0]), Math.max(b[3], q[1])], [1e9, 1e9, -1e9, -1e9]);
export const SIZE = 126, MIDDLE = 74;
const SET = {};
for (const k in MARKS) {
  const b = box(k, 1), l = box(k, 0), open = AGENTS.includes(k) ? 1.08 : 1, size = Math.min(clamp(open * SIZE / Math.sqrt((b[2] - b[0]) * (b[3] - b[1])), .8, 1.16), 152 / (b[3] - b[1]));
  SET[k] = { size, stand: [240 - size * (b[0] + b[2]) / 2, MIDDLE - size * (b[1] + b[3]) / 2], lie: [LIE[0] - size * (l[0] + l[2]) / 2, LIE[1] - 3 - size * (l[1] + l[3]) / 2] };
}
export const MEASURE = Object.fromEntries(Object.keys(MARKS).map((k) => { const m = SET[k], b = box(k, 1); return [k, { size: m.size, box: [0, 1, 2, 3].map((i) => m.stand[i % 2] + m.size * b[i]), foot: m.stand[1] }]; }));

function pane(p, u) {
  const L = look[p.m], g = pose(p, u), live = arrive(u, p.late + .08), F = p.out(p.live ? live : 1).map((o) => o.map((q) => place(g, q))), B = F.map((o) => o.map((q) => [q[0] - g.T * g.n[0], q[1] - g.T * g.n[1]]));
  let top = "", side = "";
  F.forEach((o, m) => o.forEach((q, i) => {
    const j = (i + 1) % o.length, e = [o[j][0] - q[0], o[j][1] - q[1]], a = e[0] / .86, face = e[0] * g.n[1] - e[1] * g.n[0];
    if (face >= 0) return;
    const quad = d2([q, o[j], B[m][j], B[m][i]]); if (!p.plain && e[0] < 0 && Math.abs(a) > Math.abs(e[1]) * .8) top += quad; else side += quad;
  }));
  const settled = p.live ? clamp((live - .8) / .2) : 1, glint = -78 + 95 * span(u, .4 + p.late, 1.04), m = `matrix(.86 .48 ${f(g.w[0])} ${f(g.w[1])} ${f(g.X)} ${f(g.Y)})`, front = F.map(d2).join("");
  const inked = (p.ink || []).map(([late, draw, c = p.eyes ? "text" : "sidebar", o = p.eyes ? 1 : .88]) => `<path d="${draw(arrive(u, p.late + .06 + late)).map((q) => d2(ccw(q))).join("")}" fill="${c[0] === "#" || c[0] === "v" ? c : `var(--${c})`}" fill-opacity="${o}"/>`).join("");
  return `<path d="${B.map(d2).join("")}" fill="var(--${L.back[0]})" fill-opacity="${L.back[1]}" stroke="var(--text)" stroke-opacity=".25" stroke-width="1.2"/>` +
    `<path d="${side || "M0 0"}" fill="var(--${L.side[0]})" fill-opacity="${L.side[1]}"/><path d="${top || "M0 0"}" fill="var(--${L.top[0]})" fill-opacity="${L.top[1]}"/>` +
    `<path d="${front}" fill="url(#${L.face})"/><g transform="${m}"><g clip-path="url(#${p.id})" opacity="${f(settled)}">` +
    (p.hue ? `<circle cx="${p.at}" cy="${48 + (p.up || 0)}" r="48" fill="${p.hue}" fill-opacity=".34" filter="url(#soft)"/>` : "") +
    `<path d="M${f(glint - 90)} -10H${f(glint - 26)}L${f(glint + 34)} 110H${f(glint - 30)}Z" fill="var(--on-accent)" fill-opacity="${L.shine}"/>${p.logo || ""}<path d="${p.d}" stroke="var(--${p.m === "milk" ? "tertiary" : "text"})" stroke-opacity="${p.m === "milk" ? .35 : .16}" stroke-width="9" filter="url(#thin)"/></g>` +
    `${inked}</g><path d="${front}" stroke="url(#${L.rim})" stroke-width="2.4" stroke-linejoin="round"/>`;
}
const stops = (...s) => s.map(([o, c, a]) => `<stop offset="${o}" stop-color="var(--${c})" stop-opacity="${a}"/>`).join("");
export default {
  name: "Two panes", idea: "Smoked glass behind, milky glass in front. An agent looks out from before its maker's pane; a service is docked and connected.",
  moves: "The panes swing up from their feet one after another, then the details finish: hands turn, lines extend, eyes open.",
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
    const t = arrive(u, 0), hue = HUE[k] || "var(--text)", m = SET[k], x = mix(m.lie[0], m.stand[0], t), y = mix(m.lie[1], m.stand[1], t);
    const sx = (x - 240) / 1.72 + (y - 115.8) / .96, sy = (y - 115.8) / .96 - (x - 240) / 1.72, wide = LOGOS.includes(k) || k === "agents" ? 60 : 50;
    const face = `<ellipse cx="${f(92.5 + sx * t + 18 * t)}" cy="${f(92.5 + sy * t - 8 * t)}" rx="${f(56 + (wide - 56) * t)}" ry="${f(46 - 18 * t)}" fill="var(--field)" fill-opacity="${f(.35 + .3 * t)}" filter="url(#close)"/>` +
      `<ellipse cx="${f(92.5 + sx * t + 34 * t)}" cy="${f(92.5 + sy * t - 34 * t)}" rx="34" ry="13" fill="${hue}" fill-opacity="${f(.26 * t)}" filter="url(#close)"/>` + (LOGOS.includes(k) && !AGENTS.includes(k) ? lines(k, 92.5 + sx, 92.5 + sy, u) : "");
    return { face, canvas: `<g opacity="${f(.42 + .58 * span(u, 0, .45))}" transform="matrix(${f(m.size)} 0 0 ${f(m.size)} ${f(x)} ${f(y)})">${MARKS[k].map((p) => pane(p, u)).join("")}</g>` };
  },
};
