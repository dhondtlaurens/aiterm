// Cut glass: every mark is cut from thick clear glass and stands on the sheet along its x axis, facing the light.
// It lies on its back while its sheet waits and stands up on its lower edge, pane by pane, when the sheet reaches the top.
// Everything below is a pure function of u; nothing is kept between frames.
import { logo } from "./logos.mjs";

/* ───────────── numbers ───────────── */
const cl = (x, a = 0, b = 1) => (x < a ? a : x > b ? b : x);
const lerp = (a, b, t) => a + (b - a) * t;
const smooth = (t) => { t = cl(t); return t * t * (3 - 2 * t); };
const win = (u, a, b) => cl((u - a) / (b - a));
const n1 = (v) => { const r = Math.round(v * 10) / 10; return r === 0 ? "0" : String(r); };
const n3 = (v) => { const r = Math.round(v * 1000) / 1000; return r === 0 ? "0" : String(r); };
const RAD = Math.PI / 180;

/* ───────────── flat art: x to the right, y down, the foot of the mark on y = 0 ───────────── */
const segs = (r) => Math.round(cl(2 + r / 3.5, 2, 9));
/** A polygon with rounded corners; a point may carry its own radius as [x, y, r]. */
function rpoly(V, R = 0) {
  const out = [], n = V.length;
  for (let i = 0; i < n; i++) {
    const p = V[i], a = V[(i + n - 1) % n], b = V[(i + 1) % n], r0 = p.length > 2 ? p[2] : R;
    const l1 = Math.hypot(a[0] - p[0], a[1] - p[1]), l2 = Math.hypot(b[0] - p[0], b[1] - p[1]);
    const d1 = [(a[0] - p[0]) / l1, (a[1] - p[1]) / l1], d2 = [(b[0] - p[0]) / l2, (b[1] - p[1]) / l2];
    const ang = Math.acos(cl(d1[0] * d2[0] + d1[1] * d2[1], -1, 1));
    if (!r0 || ang > Math.PI - 1e-3) { out.push([p[0], p[1]]); continue; }
    const th = Math.tan(ang / 2), tl = Math.min(r0 / th, Math.min(l1, l2) * .5), r = tl * th;
    const t1 = [p[0] + d1[0] * tl, p[1] + d1[1] * tl], t2 = [p[0] + d2[0] * tl, p[1] + d2[1] * tl];
    const bl = Math.hypot(d1[0] + d2[0], d1[1] + d2[1]), cd = r / Math.sin(ang / 2);
    const c = [p[0] + (d1[0] + d2[0]) / bl * cd, p[1] + (d1[1] + d2[1]) / bl * cd];
    const a0 = Math.atan2(t1[1] - c[1], t1[0] - c[0]); let da = Math.atan2(t2[1] - c[1], t2[0] - c[0]) - a0;
    while (da > Math.PI) da -= 2 * Math.PI; while (da < -Math.PI) da += 2 * Math.PI;
    const steps = Math.max(2, Math.ceil(Math.abs(da) / (Math.PI / 2) * segs(r)));
    for (let k = 0; k <= steps; k++) out.push([c[0] + r * Math.cos(a0 + da * k / steps), c[1] + r * Math.sin(a0 + da * k / steps)]);
  }
  return out;
}
const area = (c) => c.reduce((s, p, i) => { const q = c[(i + 1) % c.length]; return s + p[0] * q[1] - q[0] * p[1]; }, 0);
const solid = (c) => (area(c) < 0 ? c.slice().reverse() : c);
const rrect = (x, y, w, h, r) => solid(rpoly([[x, y], [x + w, y], [x + w, y + h], [x, y + h]].map((p, i) => [...p, Array.isArray(r) ? r[i] : r])));
/** Points on a circle: angles in degrees, 0 to the right, 90 down. */
const arc = (cx, cy, r, a0, a1, n) => { const out = [], k = n || Math.max(2, Math.ceil(Math.abs(a1 - a0) / 90 * segs(r))); for (let i = 0; i <= k; i++) { const a = (a0 + (a1 - a0) * i / k) * RAD; out.push([cx + r * Math.cos(a), cy + r * Math.sin(a)]); } return out; };
const disc = (cx, cy, r) => solid(arc(cx, cy, r, -90, 270, Math.max(16, segs(r) * 4)).slice(0, -1));
const dot = (cx, cy, r) => solid(arc(cx, cy, r, -90, 270, 20).slice(0, -1));
const curve = (p0, c, p1, n = 8) => { const out = []; for (let i = 1; i <= n; i++) { const t = i / n, s = 1 - t; out.push([s * s * p0[0] + 2 * s * t * c[0] + t * t * p1[0], s * s * p0[1] + 2 * s * t * c[1] + t * t * p1[1]]); } return out; };
/** A ring segment with round ends; give n to keep the number of points fixed while it changes size. */
const ring = (cx, cy, r0, r1, a0, a1, n) => { const m = (r0 + r1) / 2, h = (r1 - r0) / 2, e = (a) => [cx + m * Math.cos(a * RAD), cy + m * Math.sin(a * RAD)], p = e(a0), q = e(a1);
  return solid([...arc(cx, cy, r1, a0, a1, n), ...arc(q[0], q[1], h, a1, a1 + 180, 6).slice(1, -1), ...arc(cx, cy, r0, a1, a0, n), ...arc(p[0], p[1], h, a0 + 180, a0 + 360, 6).slice(1, -1)]); };
/** A bar with fully round ends, lying (w > h) or upright; always the same number of points. */
const pill = (x, y, w, h) => (w >= h
  ? solid([...arc(x + w - h / 2, y + h / 2, h / 2, -90, 90, 8), ...arc(x + h / 2, y + h / 2, h / 2, 90, 270, 8)])
  : solid([...arc(x + w / 2, y + w / 2, w / 2, -180, 0, 8), ...arc(x + w / 2, y + h - w / 2, w / 2, 0, 180, 8)]));
/** A thick line through points, w wide, with round ends and round outer corners. Always the same number of points. */
function worm(P, w) {
  const h = w / 2, n = P.length, dir = (i) => { const a = P[i], b = P[i + 1], l = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1; return [(b[0] - a[0]) / l, (b[1] - a[1]) / l]; };
  const side = (s) => { const out = [];
    for (let i = 0; i < n; i++) {
      if (i === 0 || i === n - 1) { const d = dir(i === 0 ? 0 : n - 2); out.push([P[i][0] + s * d[1] * h, P[i][1] - s * d[0] * h]); continue; }
      const d0 = dir(i - 1), d1 = dir(i), cr = d0[0] * d1[1] - d0[1] * d1[0], n0 = [s * d0[1], -s * d0[0]], m1 = [s * d1[1], -s * d1[0]];
      if (cr * s > 0) { const a0 = Math.atan2(n0[1], n0[0]); let da = Math.atan2(m1[1], m1[0]) - a0; while (da > Math.PI) da -= 2 * Math.PI; while (da < -Math.PI) da += 2 * Math.PI;
        for (let k = 0; k <= 5; k++) out.push([P[i][0] + h * Math.cos(a0 + da * k / 5), P[i][1] + h * Math.sin(a0 + da * k / 5)]); }
      else { const sx = n0[0] + m1[0], sy = n0[1] + m1[1], l2 = Math.max(sx * sx + sy * sy, .3), f = 2 * h / l2; for (let k = 0; k <= 5; k++) out.push([P[i][0] + sx * f, P[i][1] + sy * f]); }
    } return out; };
  const d0 = dir(0), dn = dir(n - 2), a0 = Math.atan2(d0[1], d0[0]) / RAD, an = Math.atan2(dn[1], dn[0]) / RAD;
  return solid([...side(1), ...arc(P[n - 1][0], P[n - 1][1], h, an - 90, an + 90, 7).slice(1, -1), ...side(-1).reverse(), ...arc(P[0][0], P[0][1], h, a0 + 90, a0 + 270, 7).slice(1, -1)]);
}
const shift = (c, dx, dy) => c.map((p) => [p[0] + dx, p[1] + dy]);

/* ───────────── the marks ───────────── */
// A mark is a few panes of glass, back to front. A pane: t thick, pieces cut from it, and what is set inside it (inlay, white).
//   z    how far its back stands in front of the hinge plane, as [lying, standing]: panes lie stacked and slide apart
//   lag  how long a part waits before it follows (0 leads). What stands in front leads, so it always covers what follows.
const pane = (pieces, o = {}) => ({ t: 12, z: [0, 0], inlay: [], ...o, pieces });
const part = (c, lag = 0, o = {}) => ({ c: typeof c === "function" ? null : (Array.isArray(c[0][0]) ? c : [c]), dyn: typeof c === "function" ? c : null, lag, ...o });
const tile = () => rrect(-44, -88, 88, 88, 23);
const node = (x, y, lag) => part(disc(x, y, 17), lag), bead = (x, y, lag) => part((q) => [dot(x, y, lerp(4.5, 7.5, q))], lag);

const MARKS = {
  // a trunk with one branch off it: glass rods behind three glass knots
  branch: () => ({ panes: [
    pane([part(solid([[-35, -75], [-21, -75], [-21, -43], ...arc(14, -52, 9, 90, 0), [23, -64], [37, -64], ...arc(14, -52, 23, 0, 90), [-21, -29], [-21, -17], [-35, -17]]), .16)], { t: 6, z: [3, 3],
      inlay: [part(worm([[-28, -60], [-28, -32]], 4.8), .22), part(worm([[-21, -36], ...arc(14, -52, 16, 90, 0, 5), [30, -54]], 4.8), .28)] }),
    pane([node(-28, -17, 0), node(-28, -75, .06), node(30, -64, .12)], { inlay: [bead(-28, -17, .14), bead(-28, -75, .2), bead(30, -64, .26)] })] }),
  // two lines that become one arrow; it stands on both feet and the head climbs as it stands up
  merge: () => ({ panes: [pane([part((q) => { const d = 20 * (1 - q); return [solid(rpoly([[0, -94 + d, 3.5], [26, -61 + d, 3.5], [7.5, -61 + d], [7.5, -39.5], ...arc(10, -12, 27.5, 270, 360), [37.5, 0, 2], [22.5, 0, 2], ...arc(10, -12, 12.5, 360, 270), ...arc(-10, -12, 12.5, 270, 180), [-22.5, 0, 2], [-37.5, 0, 2], ...arc(-10, -12, 27.5, 180, 270), [-7.5, -39.5], [-7.5, -61 + d], [-26, -61 + d, 3.5]]))]; })], {
    inlay: [part((q) => [worm([[0, -66 + 20 * (1 - q)], [0, -35]], 5)], .16), part(worm([[-30, -6], [-30, -12], ...arc(-10, -12, 20, 180, 270, 5).slice(1), ...arc(10, -12, 20, 270, 360, 5), [30, -6]], 5), .24)] })] }),
  // a terminal: the window, then what is typed in it
  prompt: () => ({ panes: [pane([part(rrect(-50, -80, 100, 80, 15))], {
    inlay: [part(worm([[-29, -58], [-9, -41], [-29, -24]], 10), .16), part((q) => [pill(3, -29, lerp(11, 28, q), 10)], .26)] })] }),
  // a tick that draws its long stroke as it stands up
  done: () => ({ panes: [pane([part((q) => [worm([[-38, -42], [-13, -12], [-13 + 52 * lerp(.4, 1, q), -12 - 60 * lerp(.4, 1, q)]], 23)])], {
    inlay: [part((q) => [worm([[-38, -42], [-13, -12], [-13 + 52 * lerp(.25, 1, q), -12 - 60 * lerp(.25, 1, q)]], 7)], .2)] })] }),
  // a point and its two waves, one after the other
  signal: () => ({ panes: [pane([part(disc(-31, -12, 12), 0), part((q) => [ring(-31, -9.5, 26 - 7 * (1 - q), 45 - 7 * (1 - q), -90, 0, 10)], .14), part((q) => [ring(-31, -9.5, 59 - 16 * (1 - q), 78 - 16 * (1 - q), -90, 0, 14)], .28)], {
    inlay: [part(disc(-31, -12, 5.5), .14), part((q) => [ring(-31, -9.5, 32.5 - 7 * (1 - q), 38.5 - 7 * (1 - q), -90, 0, 10)], .24), part((q) => [ring(-31, -9.5, 65.5 - 16 * (1 - q), 71.5 - 16 * (1 - q), -90, 0, 14)], .38)] })] }),
  // a glass dial whose hands run to four o'clock
  clock: () => ({ panes: [pane([part(disc(0, -45, 46))], {
    inlay: [part((q) => { const m = (-90 - 300 * (1 - q)) * RAD, h = (28 - 90 * (1 - q)) * RAD; return [worm([[30 * Math.cos(m), -45 + 30 * Math.sin(m)], [0, -45], [22 * Math.cos(h), -45 + 22 * Math.sin(h)]], 9)]; }, .14)] })] }),
  // several agents: two blank tiles and, in front of them, one with eyes
  agents: () => ({ panes: [0, 1, 2].map((i) => pane([part(rrect(-4 + 10 * (2 - i) - 27, -74, 54, 74, 17), .36 - .18 * i)], { t: 8, z: [8 * i, 17 * i], dim: [.6, .8, 1][i],
    inlay: i === 2 ? [part((q) => [pill(-15, -38 - 11 * lerp(.45, 1, q), 9, 22 * lerp(.45, 1, q))], .14), part((q) => [pill(4, -38 - 11 * lerp(.45, 1, q), 9, 22 * lerp(.45, 1, q))], .22)] : [] })) }),
  // the back with its tab, the front cover a little lower and nearer
  folder: () => ({ panes: [
    pane([part(solid(rpoly([[-49, -90, 9], [-11, -90, 6], [2, -76, 6], [49, -76, 9], [49, 0, 9], [-49, 0, 9]])), .22)], { t: 7, z: [0, 0] }),
    pane([part(rrect(-49, -61, 98, 61, 9), 0)], { t: 7, z: [7, 13] })] }),
  // a box, then its lid, then the grip
  archive: () => ({ panes: [
    pane([part(rrect(-43, -59, 86, 59, [3, 3, 10, 10]), 0)], { inlay: [part(rrect(-15, -43, 30, 10, 5), .2)] }),
    pane([part(rrect(-50, -87, 100, 25, 7), .2, { slide: -9 })], { t: 18, z: [-3, -3] })], shine: 0 }),
  // a speech bubble and its three dots
  chat: () => ({ panes: [pane([part(solid(rpoly([[-50, -88, 23], [50, -88, 23], [50, -17, 23], [-14, -17, 5], [-43, 2, 3.5], [-50, -34, 10]])))], {
    inlay: [part((q) => [dot(-24, -52, lerp(4.5, 7.5, q))], .12), part((q) => [dot(0, -52, lerp(4.5, 7.5, q))], .19), part((q) => [dot(24, -52, lerp(4.5, 7.5, q))], .26)] })] }),
  // a plug: the lead, the body, then the two pins that slide out of it
  plug: () => ({ panes: [
    pane([part(rrect(-25, -92, 13, 27, 4), .3, { slide: 18 }), part(rrect(12, -92, 13, 27, 4), .4, { slide: 18 })], { t: 6, z: [3, 3], bright: 1 }),
    pane([part(rrect(-9, -23, 18, 23, 2), 0), part(solid(rpoly([[-38, -66, 8], [38, -66, 8], [38, -50], ...arc(12, -50, 26, 0, 90).slice(1), ...arc(-12, -50, 26, 90, 180).slice(0, -1), [-38, -50]])), .12)])] }),
  // a window, and its sidebar as a second pane in front
  panels: () => ({ panes: [
    pane([part(rrect(-50, -80, 100, 80, 14), .2)], { t: 8 }),
    pane([part(rrect(-50, -80, 37, 80, [14, 5, 5, 14]), 0)], { t: 6, z: [8, 15], inlay: [part((q) => [pill(-41, -65, lerp(8, 19, q), 6.5)], .12), part((q) => [pill(-41, -51, lerp(8, 19, q), 6.5)], .18), part((q) => [pill(-41, -37, lerp(8, 19, q), 6.5)], .24)] })], shine: 0 }),
  // a backpack: grip, body, and the pocket standing in front
  backpack: () => ({ panes: [
    pane([part(ring(0, -72, 9, 17, 180, 360), .34, { slide: 13 })], { t: 6, z: [3, 3] }),
    pane([part(solid(rpoly([[-36, -76, 30], [36, -76, 30], [39, 0, 11], [-39, 0, 11]])), .16)], { inlay: [part(rrect(-13, -61, 26, 7, 3.5), .3)] }),
    pane([part(rrect(-27, -39, 54, 33, 9), 0)], { t: 6, z: [12, 15] })], shine: 1 }),
  // two rows kept apart by a rule: built from the ground up
  divider: () => ({ panes: [
    pane([part(rrect(-37, -29, 74, 29, 12), 0), part(rrect(-37, -80, 74, 29, 12), .34)], { inlay: [
      part(dot(-22, -14.5, 4.5), .1), part((q) => [pill(-12, -17.5, lerp(12, 34, q), 6)], .14), part(dot(-22, -65.5, 4.5), .4), part((q) => [pill(-12, -68.5, lerp(12, 34, q), 6)], .44)] }),
    pane([part((q) => [pill(-54 * lerp(.62, 1, q), -45, 108 * lerp(.62, 1, q), 10)], .17)], { t: 20, z: [-4, -4], bright: 1 })], shine: 0 }),
  // a shield and the yes it waits for
  shield: () => ({ panes: [pane([part(solid([...arc(-32, -79, 10, 180, 270), ...arc(32, -79, 10, 270, 360), [42, -48], ...curve([42, -48], [42, -14], [0, 1], 10), ...curve([0, 1], [-42, -14], [-42, -48], 10)]))], {
    inlay: [part((q) => [worm([[-18, -52], [-6, -39], [-6 + 24 * lerp(.3, 1, q), -39 - 24 * lerp(.3, 1, q)]], 9.5)], .2)] })] }),
};
for (const k of "claude codex agy pi jira gitlab github".split(" ")) MARKS[k] = () => ({ panes: [pane([part(tile())])], logo: k });
const GLOW = { claude: "#D97757", codex: "var(--text)", agy: "#749BFF", pi: "var(--text)", jira: "#2684FF", gitlab: "#FC6D26", github: "var(--text)" };
const NAMES = "branch merge prompt done signal clock agents folder archive chat plug panels backpack divider shield claude codex agy pi jira gitlab github".split(" ");
const SPEC = {};
for (const k of NAMES) { const s = MARKS[k](); s.main = s.panes[s.shine ?? s.panes.length - 1]; SPEC[k] = s; }   // main: the pane that carries the reflection (and the logo)

/* ───────────── standing up ───────────── */
const K = 1.1;                                 // art units to sheet units
const S0 = .5, S1 = 1, SOFT = .12;
/** 0 lying, 1 upright; follows the spring a little past upright and comes back. */
function rise(x) {
  if (x <= 0) return 0;
  if (x < 1) { const x2 = x * x, x3 = x2 * x; return (x3 - 2 * x2 + x) * S0 + (3 * x2 - 2 * x3) + (x3 - x2) * S1; }
  const e = x - 1; return 1 + S1 * e * Math.exp(-(e / SOFT) * (e / SOFT));
}
/** A part with lag waits, then catches up; all arrive together at u = 1, at the spring's own speed. */
const trail = (u, lag) => (u > 0 && u < 1 ? u - lag * 6.75 * u * (1 - u) * (1 - u) : u);
const LIE = [72, 120], STAND = [129, 122], SUN = [.36, -.34];

function pose(u, lag, p) {
  const g = rise(trail(u, lag)), th = g * Math.PI / 2, s = Math.sin(th), c = Math.cos(th), m = smooth(rise(u));
  const xc = lerp(LIE[0], STAND[0], m), yh = lerp(LIE[1], STAND[1], m);
  const t = p.t * K, z = lerp(p.z[0], p.z[1], cl(g)) * K;
  const n = [-.86 * s, .48 * s - c], ey = [-.86 * c, .48 * c + s];
  const bx = 240 + .86 * (xc - yh), by = 27 + .48 * (xc + yh);
  return { g, q: cl(g, 0, 1.1), s, c, xc, yh, ey, o: [-n[0] * t, -n[1] * t], org: [bx + n[0] * (z + t), by + n[1] * (z + t)] };
}
const put = (f, p, dx = 0, dy = 0) => [f.org[0] + K * (.86 * p[0] + f.ey[0] * p[1]) + dx, f.org[1] + K * (.48 * p[0] + f.ey[1] * p[1]) + dy];
const shade = (f, p, k = 1) => [f.xc + K * (p[0] - p[1] * f.s * SUN[0] * k), f.yh + K * p[1] * (f.c - SUN[1] * f.s * k)];
const poly = (pts) => "M" + pts.map((p) => n1(p[0]) + " " + n1(p[1])).join(" ") + "Z";
const outlines = (q, f) => { const c = q.dyn ? q.dyn(f.q) : q.c; return q.slide ? c.map((k) => shift(k, 0, q.slide * (1 - f.q))) : c; };

const W = "var(--on-accent)", DARK = "var(--sidebar-footer)";

function drawMark(name, u) {
  const spec = SPEC[name], up = cl(rise(u));
  let canvas = "", shadow = "", caustic = "";
  for (const p of spec.panes) {
    let inner = "", back = "", edgeA = "", edgeR = "", front = "", inlay = "";
    for (const q of p.pieces) {
      const f = pose(u, q.lag, p), o = f.o, ol = Math.hypot(o[0], o[1]) || 1;
      for (const c of outlines(q, f)) {
        const F = c.map((pt) => put(f, pt));
        front += poly(F); back += poly(F.map((a) => [a[0] + o[0], a[1] + o[1]]));
        shadow += poly(c.map((pt) => shade(f, pt))); caustic += poly(c.map((pt) => shade(f, pt, .7)));
        for (let i = 0; i < F.length; i++) {
          const j = (i + 1) % F.length, a = F[i], b = F[j], el = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
          // how squarely this edge's wall faces us: 1 an outer wall in full view, 0 a wall seen from inside, through the glass
          const v = cl(-((b[0] - a[0]) * o[1] - (b[1] - a[1]) * o[0]) / (el * ol) * 9 + .5);
          const nx = c[j][1] - c[i][1], ny = c[j][0] - c[i][0], fi = Math.atan2(ny, nx) / RAD, right = fi > -38 && fi <= 40;
          const quad = (k) => `M${n1(a[0])} ${n1(a[1])} ${n1(b[0])} ${n1(b[1])} ${n1(b[0] + o[0] * k)} ${n1(b[1] + o[1] * k)} ${n1(a[0] + o[0] * k)} ${n1(a[1] + o[1] * k)}Z`;
          inner += quad(1 - v); edgeR += quad(right ? v : 0); edgeA += quad(right ? 0 : v);
        }
      }
    }
    for (const q of p.inlay) { const f = pose(u, q.lag, p); for (const c of outlines(q, f)) inlay += poly(c.map((pt) => put(f, pt, f.o[0] / 2, f.o[1] / 2))); }
    canvas += (p.dim ? `<g opacity="${p.dim}">` : "") + `<path d="${inner}" fill="${W}" opacity=".16"/>` +
      `<path d="${edgeR}" fill="url(#gl-side)"/><path d="${edgeA}" fill="url(#gl-edge)"/>` +
      `<path d="${back}" stroke="${W}" stroke-width="1.1" stroke-linejoin="round" opacity=".42"/>` +
      `<path d="${front}" fill="${DARK}" opacity=".24"/>` +
      `<path d="${front}" fill="url(#gl-front)"/>` + (p.bright ? `<path d="${front}" fill="${W}" opacity=".62"/>` : "") +
      (inlay ? `<path d="${inlay}" fill="${W}" opacity=".97"/>` : "") +
      (spec.logo && p === spec.main ? logoIn(spec, u, p) : "") +
      `<path d="${front}" stroke="url(#gl-rim)" stroke-width="2.4" stroke-linejoin="round"/>` + (p.dim ? "</g>" : "");
  }
  // one reflection, clipped to the front of the leading pane; it travels across while the mark stands up
  const m = spec.main, f = pose(u, m.pieces[0].lag, m), sweep = lerp(-150, 0, smooth(win(u, .45, 1.02))) + (u > 1 ? (u - 1) * 40 : 0);
  const refl = (x) => `M${n1(x)} -100L${n1(x + 16)} -100L${n1(x - 34)} 8L${n1(x - 50)} 8Z`;
  canvas += `<g transform="matrix(${n3(.86 * K)} ${n3(.48 * K)} ${n3(f.ey[0] * K)} ${n3(f.ey[1] * K)} ${n1(f.org[0])} ${n1(f.org[1])})" clip-path="url(#c-${name})"><path d="${refl(sweep - 2) + refl(sweep + 24)}" fill="${W}" opacity="${n3(.13 * smooth(win(u, .55, .95)))}"/></g>`;
  const tint = spec.logo ? GLOW[spec.logo] : W;
  const face = `<path d="${shadow}" fill="${DARK}" opacity="${n3(lerp(.55, .7, up))}" filter="url(#soft)"/>` +
    `<path d="${caustic}" fill="${tint}" opacity="${n3((spec.logo ? .3 : .14) * up)}" filter="url(#softer)"/>`;
  const wake = n3(lerp(.62, 1, smooth(win(u, 0, .5))));
  return { face: `<g opacity="${wake}">${face}</g>`, canvas: `<g opacity="${wake}">${canvas}</g>` };
}

function logoIn(spec, u, p) {
  const f = pose(u, .2, p), k = spec.logo, x = f.org[0] + f.o[0] / 2, y = f.org[1] + f.o[1] / 2;
  return `<g transform="matrix(${n3(.86 * K)} ${n3(.48 * K)} ${n3(f.ey[0] * K)} ${n3(f.ey[1] * K)} ${n1(x)} ${n1(y)})"><circle cx="0" cy="-44" r="40" fill="url(#glow-${k})" opacity="${n3(lerp(.35, 1, smooth(win(u, .5, 1))))}"/><g transform="translate(0 -44) scale(${n3(2.45 * lerp(.84, 1, f.q))})">${logo(k)}</g></g>`;
}

/* ───────────── the sheet, in glass ───────────── */
const FACE = "M95 108L228 34Q240 27 252 34L385 108Q399 116 385 124L252 198Q240 205 228 198L95 124Q81 116 95 108Z";
const LIP = "M88 116V125Q88 130 95 134L228 208Q240 215 252 208L385 134Q392 130 392 125V116Q392 120 385 124L252 198Q240 205 228 198L95 124Q88 120 88 116Z";
function plate(u) {
  const lit = smooth(win(u, 0, 1));
  return `<path d="${LIP}" fill="url(#pl-lip)" stroke="var(--border-strong)"/>` +
    `<path d="${FACE}" fill="var(--surface)" opacity=".6"/><path d="${FACE}" fill="url(#pl-face)" opacity="${n3(lerp(.8, 1, lit))}"/>` +
    `<path d="${FACE}" stroke="url(#pl-rim)" stroke-width="1.2"/><path d="M95 124L228 198Q240 205 252 198L385 124" stroke="var(--keycap-fill)"/>` +
    `<g transform="matrix(.86 .48 -.86 .48 240 27)" opacity="${n3(lerp(.5, 1, lit))}"><rect x="14" y="14" width="157" height="157" rx="8" stroke="var(--keycap-stroke)" stroke-dasharray="4 4"/></g>`;
}

const stops = (list, c = W) => list.map(([o, a]) => `<stop offset="${o}" stop-color="${c}" stop-opacity="${a}"/>`).join("");
const DEFS =
  `<linearGradient id="gl-front" x1="0" y1="0" x2="1" y2="1">${stops([[0, .82], [.28, .42], [.62, .2], [1, .5]])}</linearGradient>` +
  `<linearGradient id="gl-rim" x1="0" y1="0" x2="1" y2="1">${stops([[0, 1], [.5, .85], [1, .6]])}</linearGradient>` +
  `<linearGradient id="gl-edge" x1="0" y1="0" x2="1" y2="0">${stops([[0, .97], [1, .7]])}</linearGradient>` +
  `<linearGradient id="gl-side" x1="0" y1="0" x2="0" y2="1">${stops([[0, .5], [1, .14]])}</linearGradient>` +
  `<linearGradient id="pl-face" x1="0" y1="0" x2=".95" y2=".6"><stop stop-color="var(--tertiary)" stop-opacity=".96"/><stop offset=".48" stop-color="var(--control-active)" stop-opacity=".86"/><stop offset="1" stop-color="var(--surface-raised)" stop-opacity=".5"/></linearGradient>` +
  `<linearGradient id="pl-rim" x1="0" y1="0" x2="1" y2="1">${stops([[0, .7], [.5, .42], [1, .26]])}</linearGradient>` +
  `<linearGradient id="pl-lip"><stop stop-color="var(--muted)"/><stop offset=".5" stop-color="var(--tertiary)"/><stop offset=".52" stop-color="var(--control-active)"/><stop offset="1" stop-color="var(--button)"/></linearGradient>` +
  `<filter id="soft" x="-.4" y="-.4" width="1.8" height="1.8"><feGaussianBlur stdDeviation="2.6"/></filter>` +
  `<filter id="softer" x="-.5" y="-.5" width="2" height="2"><feGaussianBlur stdDeviation="5"/></filter>` +
  Object.entries(GLOW).map(([k, c]) => `<radialGradient id="glow-${k}">${stops([[0, .42], [.55, .16], [1, 0]], c)}</radialGradient>`).join("") +
  NAMES.map((k) => `<clipPath id="c-${k}"><path d="${SPEC[k].main.pieces.flatMap((q) => (q.dyn ? q.dyn(1) : q.c)).map(poly).join("")}"/></clipPath>`).join("");

export default {
  name: "Cut glass",
  idea: "Each mark is cut from thick clear glass and stood on the sheet, its detail set inside in white and a logo in its own colour.",
  moves: "It lies on its back while its sheet waits, then stands up on its lower edge pane by pane, the front one first and the detail inside last.",
  motion: { response: .76, damping: .72 },
  defs: DEFS,
  plate,
  draw: drawMark,
};
