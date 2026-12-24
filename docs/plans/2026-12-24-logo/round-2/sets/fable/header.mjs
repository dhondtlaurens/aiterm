// The header's own mark as the app icon: the smoked pane with its milky > and _ on the stack of three, in the header's angle.
import { SHAPE } from "./frame.mjs";
import { arrive, swell, round } from "./glass.mjs";

// ---- kit: the header's projection and light ----
// World: x runs right and down the sheet, y left and down (towards the viewer), z up.
const f = (n) => { const s = n.toFixed(1); return s === "-0.0" ? "0" : String(+s); };
const f2 = (n) => String(+n.toFixed(3));
const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
const mix = (a, b, t) => a + (b - a) * t;
const add = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]], sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]], mul = (a, k) => [a[0] * k, a[1] * k, a[2] * k];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2], cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const norm = (a) => mul(a, 1 / Math.hypot(...a));
const VIEW = norm([1, 1, .96]), LIGHT = norm([-.42, .5, .92]);
const view = (o, s = 1) => (p) => [o[0] + s * .86 * (p[0] - p[1]), o[1] + s * (.48 * (p[0] + p[1]) - p[2])];
const d2 = (p) => "M" + p.map((q) => f(q[0]) + " " + f(q[1])).join("L") + "Z";
const area = (p) => p.reduce((s, q, i) => { const o = p[(i + p.length - 1) % p.length]; return s + o[0] * q[1] - q[0] * o[1]; }, 0);
const stops = (...s) => s.map(([o, c, a]) => `<stop offset="${o}" stop-color="var(--${c})" stop-opacity="${a}"/>`).join("");
const grad = (id, dir, ...s) => `<linearGradient id="${id}" ${dir}>${stops(...s)}</linearGradient>`;
const radial = (id, at, ...s) => `<radialGradient id="${id}" ${at}>${stops(...s)}</radialGradient>`;
const blur = (id, d) => `<filter id="${id}" x="-80%" y="-80%" width="260%" height="260%"><feGaussianBlur stdDeviation="${d}"/></filter>`;
const UP = `x1="0" y1="1" x2="1" y2="0"`, ACROSS = `x1="0" y1="0" x2="1" y2="0"`;
const rr = (x0, y0, x1, y1, r, n = 12) => round([[x0, y0], [x1, y0], [x1, y1], [x0, y1]], r, n);
/** A stroke of width w along pts, as an outline with mitred, rounded corners. */
function stroke(pts, w, r = 0, n = 6) {
  const h = w / 2, L = [], Q = [];
  pts.forEach((p, i) => {
    const ds = []; if (i) ds.push([p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]]); if (i < pts.length - 1) ds.push([pts[i + 1][0] - p[0], pts[i + 1][1] - p[1]]);
    const ns = ds.map(([a, b]) => { const l = Math.hypot(a, b); return [-b / l, a / l]; });
    let m = ns[0]; if (ns.length === 2) { const t = [ns[0][0] + ns[1][0], ns[0][1] + ns[1][1]], k = 2 / (t[0] ** 2 + t[1] ** 2); m = [t[0] * k, t[1] * k]; }
    L.push([p[0] + m[0] * h, p[1] + m[1] * h]); Q.push([p[0] - m[0] * h, p[1] - m[1] * h]);
  });
  return round(L.concat(Q.reverse()), r, n);
}

let uid = 0;
/** A solid: outlines [a, b] in the plane O + a A + b B, pushed T behind it. Drawn back, walls, front, light, rim.
    M: face (gradient id), back and wall [colour, opacity], hi and lo (what light and shade do to a wall), rim (gradient id), rimw,
    shine, inner [colour, opacity], far (the back edges of the walls), edge (a dark line around the face, under the rim). */
function prism(P, { loops, O = [0, 0, 0], A, B, T, mat: M, plain = false, opacity = 1, ink = "", under = "" }) {
  let N = norm(cross(A, B)), sgn = 1; if (dot(N, VIEW) < 0) { N = mul(N, -1); sgn = -1; }
  const all = loops.map((p) => ((area(p) * sgn > 0) ? p : p.slice().reverse()));
  const at = (q) => add(O, add(mul(A, q[0]), mul(B, q[1])));
  const F3 = all.map((l) => l.map(at)), R3 = F3.map((l) => l.map((q) => sub(q, mul(N, T)))), F = F3.map((l) => l.map(P)), R = R3.map((l) => l.map(P));
  const quads = [];
  F3.forEach((l, m) => l.forEach((q, i) => { const j = (i + 1) % l.length, e = sub(l[j], q), len = Math.hypot(...e); if (len < 1e-6) return; const out = norm(cross(e, N));
    if (dot(out, VIEW) <= 1e-3) return; quads.push({ d: d2([F[m][i], F[m][j], R[m][j], R[m][i]]), far: `M${f(R[m][i][0])} ${f(R[m][i][1])}L${f(R[m][j][0])} ${f(R[m][j][1])}`, lum: dot(out, LIGHT), z: dot(add(q, l[j]), VIEW) }); }));
  quads.sort((a, b) => a.z - b.z);
  const LV = 12, front = F.map(d2).join(""), back = R.map(d2).join(""), wall = quads.map((q) => q.d).join("") || "M0 0";
  // Light and shade in steps that pile up: every step is one outline of all the walls that reach it, so no seams show between neighbours.
  let shade = "", was = 0; const lit = quads.filter((q) => q.lum >= 0), dim = quads.filter((q) => q.lum < 0), step = (qs, c, t) => { const a = 1 - (1 - t) / (1 - was); was = t; return qs.length && a > .004 ? `<path d="${qs.map((q) => q.d).join("")}" fill="var(--${c})" fill-opacity="${f2(a)}"/>` : ""; };
  for (let k = 0; k <= LV; k++) shade += step(lit.filter((q) => Math.round(q.lum * LV) >= k), "on-accent", Math.min(.97, (M.amb || 0) + k / LV * M.hi));
  was = 0; for (let k = 1; k <= LV; k++) shade += step(dim.filter((q) => Math.round(-q.lum * LV) >= k), "sidebar-footer", Math.min(.95, k / LV * M.lo * 1.6));
  const xs = F.flat().map((q) => q[0]), ys = F.flat().map((q) => q[1]), x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys), w = x1 - x0;
  const cid = `k-c${uid++}`;
  const light = plain && !ink ? "" : `<clipPath id="${cid}"><path d="${front}"/></clipPath><g clip-path="url(#${cid})">${ink}` +
    (!plain && M.inner ? `<path d="${front}" fill="none" stroke="var(--${M.inner[0]})" stroke-opacity="${M.inner[1]}" stroke-width="${M.innerw || 20}" filter="url(#k-b8)"/>` : "") +
    (!plain && M.shine ? `<path d="M${f(x0 + w * .04)} ${f(y1)}L${f(x0 + w * .3)} ${f(y1)}L${f(x0 + w * .76)} ${f(y0)}L${f(x0 + w * .5)} ${f(y0)}Z" fill="var(--on-accent)" fill-opacity="${M.shine}"/>` : "") + "</g>";
  return `<g opacity="${f2(opacity)}"><path d="${back}" fill="var(--${M.back[0]})" fill-opacity="${M.back[1]}"${M.backline ? ` stroke="var(--text)" stroke-opacity="${M.backline}" stroke-width="2.5"` : ""}/>${under}` +
    `<path d="${wall}" fill="var(--${M.wall[0]})" fill-opacity="${M.wall[1]}"/>${shade}` + (M.far ? `<path d="${quads.map((q) => q.far).join("") || "M0 0"}" fill="none" stroke="var(--on-accent)" stroke-opacity="${M.far}" stroke-width="${M.farw || 3}" stroke-linecap="round"/>` : "") +
    `<path d="${front}" fill="url(#${M.face})"/>${light}` + (M.edge ? `<path d="${front}" fill="none" stroke="var(--sidebar-footer)" stroke-opacity="${M.edge}" stroke-width="${f(M.rimw + 5)}" stroke-linejoin="round"/>` : "") +
    `<path d="${front}" fill="none" stroke="url(#${M.rim})" stroke-width="${f(M.rimw)}" stroke-linejoin="round"/></g>`;
}
/** A lying sheet at height z. */
const flat = (z = 0) => ({ O: [0, 0, z], A: [1, 0, 0], B: [0, 1, 0] });

const KIT_DEFS =
  grad("k-milk", UP, [0, "on-accent", 1], [.6, "on-accent", 1], [1, "text", .95]) +
  grad("k-smoke", UP, [0, "muted", .74], [.5, "tertiary", .62], [1, "control-active", .8]) +
  grad("k-sheet", `x1="0" y1=".2" x2="1" y2=".7"`, [0, "tertiary", .66], [.45, "control-active", .6], [1, "surface-raised", .7]) +
  grad("k-under", `x1="0" y1=".2" x2="1" y2=".7"`, [0, "tertiary", .5], [.5, "control-active", .5], [1, "surface-raised", .55]) +
  grad("k-rim", UP, [0, "on-accent", 1], [.5, "on-accent", .95], [1, "text", .8]) +
  grad("k-rimdim", UP, [0, "on-accent", 1], [.5, "text", .75], [1, "muted", .7]) +
  grad("k-rimsheet", ACROSS, [0, "on-accent", .95], [.5, "text", .7], [1, "muted", .55]) +
  blur("k-b8", 8) + blur("k-b16", 16) + blur("k-b30", 30) +
  grad("k-ground", `x1=".1" y1="0" x2=".9" y2="1"`, [0, "button", 1], [.45, "surface", 1], [1, "sidebar-footer", 1]) +
  radial("k-sky", `cx=".24" cy=".12" r=".9"`, [0, "muted", .32], [.45, "tertiary", .12], [1, "tertiary", 0]) +
  grad("k-small", UP, [0, "muted", 1], [1, "tertiary", 1]) +
  grad("k-edge", `x1=".15" y1="0" x2=".85" y2="1"`, [0, "on-accent", .62], [.35, "text", .26], [1, "muted", .3]);

// ---- the drawing ----
const CX = 512;
/** How bold: 0 at 512 px and up, 1 at 64 px. */
const bold = (px) => clamp(Math.log2(512 / px) / 3);
function draw(u, px = 1024) {
  uid = 0;
  const b = bold(px), fine = 1 - clamp(b * 1.5);           // fine: 1 at 512 and up, 1/2 at 256, 0 from 128 down
  // The stack
  const SH = 220, GAP = mix(56, 50, b), ST = mix(15, 26, b), CY = 580, P = view([CX, CY]);
  const SHEET = rr(-SH, -SH, SH, SH, 44), FACE = d2(SHEET.map((q) => P([q[0], q[1], 0])));
  // The pane and what stands on it, in the pane's own a (along the foot) and b (up)
  const W = mix(420, 436, b), H = mix(336, 348, b), PT = 38, PY = -14, k = W / 420;
  const PANE = rr(-W / 2, 0, W / 2, H, 62 * k, 14);
  // The > is drawn as it shows: a stroke of one width on the canvas, laid back onto the pane. So neither arm comes out heavier in this angle.
  const toS = ([x, y]) => [.86 * x, .48 * x - y], toP = ([x, y]) => [x / .86, .48 * x / .86 - y];
  const SW = mix(58, 70, b) * k, CH = stroke([[-118, 268], [-14, 204], [-118, 72]].map(([x, y]) => toS([x * k, y * k])), SW, SW * .22).map(toP);
  const MT = mix(20, 14, b), MY = PY + 30;                 // the prompt's depth, and how far its face stands before the pane's foot
  const sheetM = (o, face = "k-sheet") => ({ face, back: ["sidebar-footer", 0], wall: ["tertiary", .9], hi: .8 * o, lo: .6, rim: "k-rimsheet", rimw: mix(3.5, 11, b) });
  const smoke = { face: "k-smoke", back: ["tertiary", .28], backline: .22 * fine, wall: ["tertiary", .8], hi: .5, lo: .5, rim: "k-rimdim", rimw: mix(4, 10, b), shine: .1, inner: ["text", .16 * fine], far: .3 * fine };
  const milk = { face: "k-milk", back: ["tertiary", .5], wall: ["tertiary", 1], amb: .12, hi: .3, lo: .3, rim: "k-rim", rimw: mix(3, 0, b), shine: 0, inner: ["tertiary", .28 * fine], innerw: 14, far: .4 * fine, edge: .25 };

  const rise = (late, y, T, lift = 0) => { const t = arrive(u, late), up = swell(u, late), th = t * Math.PI / 2, Tn = T * (.45 + .55 * t), tall = 1 + .08 * up;
    return { O: [0, (H / 2) * (1 - t) + y * t, (lift + Tn) * (1 - Math.min(t, 1)) + .06 * H * up], A: [1, 0, 0], B: [0, -Math.cos(th) * tall, Math.sin(th) * tall], T: Tn, t }; };
  const pane = rise(0, PY, PT), chev = rise(.1, MY, MT, PT * .45), bar = rise(.17, MY, MT, PT * .45), q = clamp(arrive(u, .25)), up = clamp(pane.t);
  const BH = SW / .873, BAR = rr(30 * k, 40 * k, mix(30 * k + BH, 176 * k, q), 40 * k + BH, BH * mix(.5, .32, b), 8);

  const tile = `<rect x="90" y="90" width="844" height="844" fill="url(#k-ground)"/><rect x="90" y="90" width="844" height="844" fill="url(#k-sky)"/>`;
  const at = (z) => { const o = P([0, 0, z]); return `matrix(.86 .48 -.86 .48 ${f(o[0])} ${f(o[1])})`; }, floor = at(0);
  const inset = (z, o) => fine > 0 ? `<g transform="${at(z)}"><rect x="${-SH + 30}" y="${-SH + 30}" width="${2 * SH - 60}" height="${2 * SH - 60}" rx="20" fill="none" stroke="var(--text)" stroke-opacity="${f2(o * fine)}" stroke-width="2.6" stroke-dasharray="13 11"/></g>` : "";
  const s3 = prism(P, { loops: [SHEET], ...flat(-2 * GAP), T: ST, mat: sheetM(.5, "k-under"), plain: true, opacity: .5 });
  const s2 = prism(P, { loops: [SHEET], ...flat(-GAP), T: ST, mat: sheetM(.7, "k-under"), plain: true, opacity: .8 });
  const s1 = prism(P, { loops: [SHEET], ...flat(0), T: ST, mat: sheetM(1), plain: true, ink: inset(0, .3) });
  // What is left of the header's construction: the top sheet's edges run on to the tile's, and its two outer corners are marked. Gone from 128 px down.
  const xl = CX - 1.72 * SH, xr = CX + 1.72 * SH, cross = (x, y) => `M${f(x - 13)} ${f(y)}H${f(x + 13)}M${f(x)} ${f(y - 13)}V${f(y + 13)}`;
  const lines = fine > 0 ? `<g fill="none" stroke="var(--text)" opacity="${f2(fine)}"><g transform="${floor}"><path d="M${-SH} -900V900M${SH} -900V900M-900 ${-SH}H900M-900 ${SH}H900" stroke-opacity=".12" stroke-width="2.6"/></g>` +
    `<path d="${cross(xl, CY)}${cross(xr, CY)}" stroke-opacity=".4" stroke-width="2.4"/></g>` : "";
  const onfloor = `<clipPath id="h-top"><path d="${FACE}"/></clipPath><g clip-path="url(#h-top)"><g transform="${floor}">` +
    `<ellipse cx="30" cy="70" rx="${f(W * .52)}" ry="92" fill="var(--sidebar-footer)" fill-opacity="${f2(.6 * up)}" filter="url(#k-b30)"/>` +
    `<ellipse cx="150" cy="-70" rx="90" ry="40" fill="var(--on-accent)" fill-opacity="${f2(.1 * up)}" filter="url(#k-b16)"/></g></g>`;
  const glass = prism(P, { loops: [PANE], ...pane, mat: smoke, ink: b > 0 ? `<rect x="0" y="0" width="1024" height="1024" fill="var(--tertiary)" fill-opacity="${f2(.7 * b)}"/>` : "" });
  const gt = prism(P, { loops: [CH], ...chev, mat: milk });
  const cur = prism(P, { loops: [BAR], ...bar, mat: milk });
  const rim = `<path d="${SHAPE}" fill="none" stroke="url(#k-edge)" stroke-width="${f(mix(8, 26, b))}"/>`;
  return tile + lines + s3 + s2 + s1 + onfloor + glass + gt + cur + rim;
}

export default { name: "The header's prompt",
  idea: "The header's own pane on its stack of three, made to carry at Dock size: the pane grown to the width of its sheet and the sheets drawn closer, the > laid out so both arms weigh the same in this angle with its walls kept dark, and every rim, lip and stroke thickening as the icon shrinks while the construction lines fall away.",
  moves: "As in the header: the pane swings up from the top sheet on its foot, the > follows a beat later, and the cursor runs out to its length last.",
  motion: { response: .92, damping: .76 }, defs: KIT_DEFS, draw,
  small(px) {
    const k = 1024 / px, pts = (a) => a.map((q) => f(q[0] * k) + "," + f(q[1] * k)).join(" ");
    const poly = (a, fill, o = 1) => `<polygon points="${pts(a)}" fill="${fill.startsWith("url") ? fill : `var(--${fill})`}" fill-opacity="${o}"/>`;
    const path = (a, c, w, o = 1, join = "miter") => `<polyline points="${pts(a)}" fill="none" stroke="var(--${c})" stroke-opacity="${o}" stroke-width="${f(w * k)}" stroke-linejoin="${join}"/>`;
    const tile = `<rect x="90" y="90" width="844" height="844" fill="url(#k-ground)"/>`, edge = `<path d="${SHAPE}" fill="none" stroke="var(--text)" stroke-opacity=".3" stroke-width="${f(2 * k)}"/>`;
    const box = (c, r, w, h, fill, o = 1) => `<rect x="${f(c * k)}" y="${f(r * k)}" width="${f(w * k)}" height="${f(h * k)}" fill="var(--${fill})" fill-opacity="${o}"/>`;
    if (px > 16) return tile +
      poly([[4, 18], [16, 24], [28, 18], [28, 21], [16, 27], [4, 21]], "tertiary", .7) + poly([[4, 18], [16, 24], [28, 18], [28, 20], [16, 26], [4, 20]], "muted", .8) + poly([[4, 18], [16, 24], [28, 18], [28, 19], [16, 25], [4, 19]], "text", .9) +
      poly([[4, 18], [16, 12], [28, 18], [16, 24]], "control-active") +
      poly([[9, 4], [10, 3.5], [24, 10.5], [24, 21.5], [23, 22], [9, 15]], "button") + poly([[9, 4], [10, 3.5], [24, 10.5], [23, 11]], "text", .8) +
      poly([[9, 4], [23, 11], [23, 22], [9, 15]], "url(#k-small)") + path([[9, 15], [9, 4], [23, 11]], "on-accent", .6, .7) +
      path([[11.6, 7.6], [15.4, 12.4], [11.6, 15]], "on-accent", 2.1) + poly([[17, 15.4], [21.4, 17.6], [21.4, 19.8], [17, 17.6]], "on-accent") + edge;
    // 16 px: whole pixels only. The > is five rows of two pixels.
    const V = (r, c, o) => [[2, 0], [4, 1], [6, 2], [8, 2], [10, 1], [12, 0]].map(([x, d]) => box(x, r + d, 2, 1, c, o)).join("");
    return tile + poly([[2, 10], [8, 7], [14, 10], [8, 13]], "control-active") + V(11, "muted", .6) + V(10, "text", 1) +
      poly([[4, 2], [12, 6], [12, 12], [4, 8]], "url(#k-small)") +
      [[5, 3], [6, 4], [7, 5], [6, 6], [5, 7]].map(([c, r]) => box(c, r, 2, 1, "on-accent")).join("") + box(9, 9, 2, 1, "on-accent") + box(10, 9.5, 1.5, 1, "on-accent") + edge;
  } };
