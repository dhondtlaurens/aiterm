// The prompt on the stack: > and _ standing across a sheet, the cursor alight.
// One file: the kit below is shared with the other logo; it is built from kit.mjs and terminal.src.mjs by build.mjs.
import { SHAPE } from "./frame.mjs";
import { arrive, swell, rect, line, round, span } from "./glass.mjs";

// ---- kit: the header's projection and light, with thicker panes and shaded walls ----
// World: x runs right and down the sheet, y left and down (towards the viewer), z up. The same angle as the header.
const f = (n) => { const s = n.toFixed(1); return s === "-0.0" ? "0" : String(+s); };
const f2 = (n) => String(+n.toFixed(3));
const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
const mix = (a, b, t) => a + (b - a) * t;
const add = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]], sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]], mul = (a, k) => [a[0] * k, a[1] * k, a[2] * k];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2], cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const norm = (a) => mul(a, 1 / Math.hypot(...a));
const VIEW = norm([1, 1, .96]), LIGHT = norm([-.42, .5, .92]);
/** A projector: world to canvas, around a canvas point. */
const view = (o, s = 1) => (p) => [o[0] + s * .86 * (p[0] - p[1]), o[1] + s * (.48 * (p[0] + p[1]) - p[2])];
const d2 = (p) => "M" + p.map((q) => f(q[0]) + " " + f(q[1])).join("L") + "Z";
const area = (p) => p.reduce((s, q, i) => { const o = p[(i + p.length - 1) % p.length]; return s + o[0] * q[1] - q[0] * o[1]; }, 0);
const stops = (...s) => s.map(([o, c, a]) => `<stop offset="${o}" stop-color="var(--${c})" stop-opacity="${a}"/>`).join("");
const grad = (id, dir, ...s) => `<linearGradient id="${id}" ${dir}>${stops(...s)}</linearGradient>`;
const radial = (id, at, ...s) => `<radialGradient id="${id}" ${at}>${stops(...s)}</radialGradient>`;
const blur = (id, d) => `<filter id="${id}" x="-80%" y="-80%" width="260%" height="260%"><feGaussianBlur stdDeviation="${d}"/></filter>`;
const UP = `x1="0" y1="1" x2="1" y2="0"`, ACROSS = `x1="0" y1="0" x2="1" y2="0"`;

/** Materials. face: gradient id; back, wall: [colour, opacity]; hi, lo: what the light and the shade do to a wall. */
const MAT = {
  milk: { face: "k-milk", back: ["muted", .6], wall: ["muted", 1], amb: 0, hi: .58, lo: .55, rim: "k-rim", rimw: 5, shine: .3, inner: ["tertiary", .3], far: .55 },
  smoke: { face: "k-smoke", back: ["tertiary", .3], wall: ["tertiary", .66], hi: .55, lo: .45, rim: "k-rimdim", rimw: 4, shine: .1, inner: ["text", .16], far: .3 },
  dusk: { face: "k-dusk", back: ["control-active", .3], wall: ["control-active", .75], hi: .4, lo: .4, rim: "k-rimdusk", rimw: 3.5, shine: .06, inner: ["text", .1], far: .2 },
  sheet: { face: "k-sheet", back: ["sidebar-footer", 0], wall: ["tertiary", .92], hi: .8, lo: .6, rim: "k-rimsheet", rimw: 4.5, shine: 0, inner: null, far: 0 },
  under: { face: "k-under", back: ["sidebar-footer", 0], wall: ["control-active", .95], hi: .5, lo: .5, rim: "k-rimunder", rimw: 3.5, shine: 0, inner: null, far: 0 },
};
const KIT_DEFS =
  grad("k-milk", UP, [0, "on-accent", 1], [.5, "on-accent", .95], [1, "text", .84]) +
  grad("k-smoke", UP, [0, "muted", .7], [.5, "tertiary", .52], [1, "control-active", .7]) +
  grad("k-dusk", UP, [0, "tertiary", .6], [.5, "control-active", .55], [1, "button", .62]) +
  grad("k-sheet", `x1="0" y1=".2" x2="1" y2=".7"`, [0, "muted", .62], [.4, "tertiary", .42], [1, "control-active", .5]) +
  grad("k-under", `x1="0" y1=".2" x2="1" y2=".7"`, [0, "tertiary", .5], [.5, "control-active", .5], [1, "button", .5]) +
  grad("k-rim", UP, [0, "on-accent", 1], [.5, "on-accent", .92], [1, "text", .66]) +
  grad("k-rimdim", UP, [0, "text", .95], [.5, "muted", .7], [1, "muted", .5]) +
  grad("k-rimdusk", UP, [0, "text", .6], [.5, "muted", .45], [1, "tertiary", .5]) +
  grad("k-rimsheet", ACROSS, [0, "on-accent", 1], [.5, "text", .7], [1, "muted", .5]) +
  grad("k-rimunder", ACROSS, [0, "text", .75], [.5, "muted", .5], [1, "tertiary", .45]) +
  blur("k-b3", 3) + blur("k-b8", 8) + blur("k-b16", 16) + blur("k-b30", 30) + blur("k-b60", 60);

let uid = 0;
/** Call at the start of a drawing, so the same drawing always comes out the same. */
const fresh = () => { uid = 0; };
/** A solid: outlines [a, b] in the plane O + a A + b B, pushed T behind it. Drawn back, walls, front, light, rim.
    under: svg behind the front face; ink: svg on it, under the light. */
function prism(P, { loops, holes = [], O = [0, 0, 0], A, B, T, mat = "milk", plain = false, opacity = 1, ink = "", under = "" }) {
  const M = typeof mat === "string" ? MAT[mat] : mat; let N = norm(cross(A, B)), sgn = 1; if (dot(N, VIEW) < 0) { N = mul(N, -1); sgn = -1; }
  const turn = (p, want) => ((area(p) * sgn > 0) === want ? p : p.slice().reverse());
  const all = [...loops.map((p) => turn(p, true)), ...holes.map((p) => turn(p, false))];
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
  const light = plain && !ink ? "" : `<clipPath id="${cid}"><path d="${front}" clip-rule="evenodd"/></clipPath><g clip-path="url(#${cid})">${ink}` +
    (!plain && M.inner ? `<path d="${front}" fill="none" stroke="var(--${M.inner[0]})" stroke-opacity="${M.inner[1]}" stroke-width="20" filter="url(#k-b8)"/>` : "") +
    (!plain && M.shine ? `<path d="M${f(x0 + w * .04)} ${f(y1)}L${f(x0 + w * .3)} ${f(y1)}L${f(x0 + w * .76)} ${f(y0)}L${f(x0 + w * .5)} ${f(y0)}Z" fill="var(--on-accent)" fill-opacity="${M.shine}"/>` : "") + "</g>";
  return `<g opacity="${f2(opacity)}"><path d="${back}" fill-rule="evenodd" fill="var(--${M.back[0]})" fill-opacity="${M.back[1]}"/>${under}` +
    `<path d="${wall}" fill="var(--${M.wall[0]})" fill-opacity="${M.wall[1]}"/>${shade}` + (M.far ? `<path d="${quads.map((q) => q.far).join("") || "M0 0"}" fill="none" stroke="var(--on-accent)" stroke-opacity="${M.far}" stroke-width="3" stroke-linecap="round"/>` : "") +
    `<path d="${front}" fill-rule="evenodd" fill="url(#${M.face})"/>${light}<path d="${front}" fill="none" stroke="url(#${M.rim})" stroke-width="${M.rimw}" stroke-linejoin="round"/></g>`;
}
/** A pane standing on the floor, its foot turned al (radians) from the sheet's x towards the screen's horizontal: at 45 degrees it faces the viewer.
    One unit along the foot is one canvas unit. th: 0 lying away from the viewer, PI / 2 standing. */
function stand(al, O = [0, 0, 0], th = Math.PI / 2, tall = 1) {
  const c = Math.cos(al), s = Math.sin(al), k = 1 / Math.hypot(.86 * (c + s), .48 * (c - s)), nf = [s, c, 0];
  return { O, A: [c * k, -s * k, 0], B: [-Math.cos(th) * nf[0] * tall, -Math.cos(th) * nf[1] * tall, Math.sin(th) * tall], nf };
}
/** The same pane on its way up, as the header's marks rise: it lies in the middle, swings on its foot, swells a little and settles. H: its height, T: its thickness. */
function rise(al, foot, H, T, u, late = 0, lay = 0) {
  const t = arrive(u, late), up = swell(u, late), nf = stand(al).nf, Tn = T * (.45 + .55 * t), O = add(foot, mul(nf, (H / 2 + lay) * (1 - t)));
  return { ...stand(al, [O[0], O[1], O[2] + Tn * (1 - t) + .06 * H * up], t * Math.PI / 2, 1 + .08 * up), T: Tn, t };
}
/** Canvas points of an outline on a pane. */
const onto = (P, pl) => (pts) => pts.map((q) => P(add(pl.O, add(mul(pl.A, q[0]), mul(pl.B, q[1])))));
/** A lying sheet: outlines in x, y at height z, T thick downwards. */
const flat = (z = 0) => ({ O: [0, 0, z], A: [1, 0, 0], B: [0, 1, 0] });
/** What lies flat on the floor at height z, as a transform for plain svg: its x and y are the sheet's. */
const lay = (P, z = 0) => { const o = P([0, 0, z]); return `matrix(.86 .48 -.86 .48 ${f(o[0])} ${f(o[1])})`; };
/** The tile: a lit ground with a rim, so it parts from a dark Dock and from a light one. */
const TILE_DEFS = grad("k-ground", `x1=".1" y1="0" x2=".9" y2="1"`, [0, "control-active", 1], [.5, "surface", 1], [1, "sidebar-footer", 1]) +
  radial("k-sky", `cx=".2" cy=".1" r=".95"`, [0, "muted", .55], [.4, "tertiary", .2], [1, "tertiary", 0]) +
  grad("k-edge", `x1=".15" y1="0" x2=".85" y2="1"`, [0, "on-accent", .7], [.35, "text", .28], [1, "muted", .3]);
const tile = () => `<rect x="90" y="90" width="844" height="844" fill="url(#k-ground)"/><rect x="90" y="90" width="844" height="844" fill="url(#k-sky)"/>`;
const tileRim = (w = 10) => `<path d="${SHAPE}" fill="none" stroke="url(#k-edge)" stroke-width="${w}"/>`;

// ---- the logo ----
const AL = Math.PI / 4, P = view([512, 566]);
const CH = line([[-270, 335], [-112, 183], [-270, 31]], 88, 14), CH_H = 366, CH_T = 70;
const BAR = rect(26, 0, 296, 90, 28), BAR_H = 90, BAR_T = 64;
const sq = (h, r) => round([[-h, -h], [h, -h], [h, h], [-h, h]], r, 12), SH = 226, FACE = d2(sq(SH, 52).map((q) => P([q[0], q[1], 0])));
const LIT = { face: "t-lit", back: ["cursor", .75], wall: ["green", 1], hi: .7, lo: .7, rim: "t-rimlit", rimw: 5, shine: .22, inner: ["prompt", .55], far: .5 };
const floor = (() => { const o = P([0, 0, 0]); return `matrix(1 0 0 .679 ${f(o[0])} ${f(o[1])})`; })();   // a along the foot, d towards the viewer
const defs = KIT_DEFS + TILE_DEFS +
  grad("t-lit", `x1="0" y1="1" x2="1" y2="0"`, [0, "green", 1], [.5, "green", .96], [1, "prompt", 1]) +
  grad("t-rimlit", `x1="0" y1="1" x2="1" y2="0"`, [0, "on-accent", 1], [.5, "on-accent", .85], [1, "green", .9]) +
  grad("t-mirror", `gradientUnits="userSpaceOnUse" x1="0" y1="566" x2="0" y2="780"`, [0, "on-accent", .3], [1, "on-accent", 0]) +
  grad("t-mirrorlit", `gradientUnits="userSpaceOnUse" x1="0" y1="566" x2="0" y2="680"`, [0, "green", .5], [1, "green", 0]) +
  `<clipPath id="t-top"><path d="${FACE}"/></clipPath>`;
const mirror = (pl) => ({ ...pl, O: [pl.O[0], pl.O[1], -pl.O[2]], B: [pl.B[0], pl.B[1], -pl.B[2]] });
function draw(u) {
  fresh();
  const c = rise(AL, [0, 0, 0], CH_H, CH_T, u, 0), b = rise(AL, [0, 0, 0], BAR_H, BAR_T, u, .12, (CH_H - BAR_H) / 2), on = clamp(.3 + .7 * span(u, .35, 1)), up = clamp(c.t), upb = clamp(b.t);
  const ground = `<path d="${FACE}" transform="translate(14 150)" fill="var(--sidebar-footer)" fill-opacity=".7" filter="url(#k-b30)"/>`;
  const s2 = prism(P, { loops: [sq(SH, 52)], ...flat(-76), T: 38, mat: "under", plain: true });
  const s1 = prism(P, { loops: [sq(SH, 52)], ...flat(0), T: 38, mat: "sheet", plain: true });
  const onfloor = `<g clip-path="url(#t-top)"><ellipse cx="170" cy="578" rx="230" ry="120" fill="var(--on-accent)" fill-opacity=".13" filter="url(#k-b60)"/>` +
    `<g transform="${floor}"><ellipse cx="-190" cy="-50" rx="120" ry="52" fill="var(--sidebar-footer)" fill-opacity="${f2(.34 * up)}" filter="url(#k-b30)"/>` +
    `<ellipse cx="20" cy="-70" rx="110" ry="46" fill="var(--on-accent)" fill-opacity="${f2(.16 * up)}" filter="url(#k-b16)"/>` +
    `<ellipse cx="150" cy="10" rx="${f(210 * on)}" ry="${f(150 * on)}" fill="var(--green)" fill-opacity="${f2(.5 * on)}" filter="url(#k-b30)"/></g>` +
    `<path d="${d2(onto(P, mirror(c))(CH))}" fill="url(#t-mirror)" opacity="${f2(up)}"/><path d="${d2(onto(P, mirror(b))(BAR))}" fill="url(#t-mirrorlit)" opacity="${f2(upb * on)}"/></g>`;
  const chev = prism(P, { loops: [CH], ...c, mat: "milk" });
  const halo = `<path d="${d2(onto(P, b)(rect(-8, -24, 330, 124, 52)))}" fill="var(--green)" fill-opacity="${f2(.5 * on)}" filter="url(#k-b30)"/>`;
  const core = `<path d="${d2(onto(P, b)(rect(70, 29, 252, 61, 16)))}" fill="var(--on-accent)" fill-opacity=".9" filter="url(#k-b16)"/>`;
  const bar = prism(P, { loops: [BAR], ...b, mat: "smoke" }) + prism(P, { loops: [BAR], ...b, mat: LIT, opacity: on, ink: core });
  return tile() + ground + s2 + s1 + onfloor + chev + halo + bar + tileRim();
}
export default { name: "Prompt on the stack",
  idea: "The prompt and its cursor, cut from thick milky glass and standing across the top sheet of the stack, with the cursor as the one green light: the terminal you know, in the header's material.",
  moves: "Both lie flat on the sheet; the chevron swings up on its foot, the cursor follows a beat later and its light comes on as it stands.",
  motion: { response: .92, damping: .76 }, defs, draw,
  small(px) {
    const k = 1024 / px, n = (v) => f(v * k), pts = (a) => a.map((q) => n(q[0]) + "," + n(q[1])).join(" "), R = (x, y, w, h, fill, o = 1, r = 0) => `<rect x="${n(x)}" y="${n(y)}" width="${n(w)}" height="${n(h)}" rx="${n(r)}" fill="var(--${fill})" fill-opacity="${o}"/>`;
    const edge = `<path d="${SHAPE}" fill="none" stroke="var(--text)" stroke-opacity=".3" stroke-width="${n(2)}"/>`;
    if (px > 16) return tile() +
      `<polygon points="${pts([[5, 21], [16, 27], [27, 21], [27, 19], [16, 13], [5, 19]])}" fill="var(--muted)" fill-opacity=".7"/><polygon points="${pts([[5, 19], [16, 13], [27, 19], [16, 25]])}" fill="var(--control-active)"/>` +
      R(15, 14, 12, 7, "green", .3, 2) + `<polyline points="${pts([[7.5, 5], [13.5, 11], [7.5, 17]])}" fill="none" stroke="var(--muted)" stroke-width="${n(3)}"/><polyline points="${pts([[7.5, 7], [13.5, 13], [7.5, 19]])}" fill="none" stroke="var(--on-accent)" stroke-width="${n(3)}"/>` +
      R(17, 15, 8, 1, "text", 1) + R(17, 15, 8, 1, "green", .45) + R(17, 16, 8, 3, "green", 1) + edge;
    return tile() + `<polyline points="${pts([[4, 3.5], [8, 7.5], [4, 11.5]])}" fill="none" stroke="var(--on-accent)" stroke-width="${n(2)}"/>` + R(9, 10, 4, 2, "green", 1) + edge;
  } };
