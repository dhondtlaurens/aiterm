// The agent in the window: a frame of milky glass, and behind it a dark pane where two cursors look back. More panes wait behind, in order.
// One file: the kit below is shared with the other logo; it is built from kit.mjs and free.src.mjs by build.mjs.
import { SHAPE } from "./frame.mjs";
import { arrive, swell, round, span } from "./glass.mjs";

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
const AL = Math.PI / 4, OY = 636, P = view([512, OY]);
const rr = (x0, y0, x1, y1, r, n = 14) => round([[x0, y0], [x1, y0], [x1, y1], [x0, y1]], r, n);
const W = 236, H = 352, HEAD = rr(-W, 0, W, H, 104), HOLE = rr(-W + 58, 58, W - 58, H - 56, 50);
const eye = (x, q) => { const h = mix(16, 58, q); return rr(x - 27, 150 - h, x + 27, 150 + h, 24, 6); };
const SH = 226, SHEET = rr(-SH, -SH, SH, SH, 52, 12), FACE = d2(SHEET.map((q) => P([q[0], q[1], 0])));
const NF = stand(AL).nf, at = (d) => mul(NF, d);
const SCREEN = { face: "f-screen", back: ["sidebar-footer", .6], wall: ["button", 1], hi: .5, lo: .5, rim: "k-rimdusk", rimw: 3.5, shine: .05, inner: ["text", .07], far: .22 };
const INNER = rr(-W + 34, 0, W - 34, H - 44, 74);   // the dark pane, hidden behind the frame but for the window
const PANES = [{ d: -172, T: 46, mat: "dusk", late: .17, p: HEAD }, { d: -86, T: 46, mat: "smoke", late: .09, p: HEAD }, { d: -50, T: 26, mat: SCREEN, late: .01, p: INNER }, { d: 40, T: 84, mat: "milk", late: 0, p: HEAD }];
const defs = KIT_DEFS + TILE_DEFS +
  grad("f-screen", `x1="0" y1="1" x2="1" y2="0"`, [0, "button", .96], [.5, "sidebar", .97], [1, "sidebar-footer", .97]) +
  grad("f-eye", `x1="0" y1="0" x2="0" y2="1"`, [0, "green", 1], [.5, "green", 1], [1, "prompt", 1]) +
  grad("f-mirror", `gradientUnits="userSpaceOnUse" x1="0" y1="${OY + 27}" x2="0" y2="${OY + 190}"`, [0, "on-accent", .34], [1, "on-accent", 0]) +
  `<clipPath id="f-top"><path d="${FACE}"/></clipPath>`;
const mirror = (pl) => ({ ...pl, O: [pl.O[0], pl.O[1], -pl.O[2]], B: [pl.B[0], pl.B[1], -pl.B[2]] });
function draw(u) {
  fresh();
  let pile = 0;
  const panes = PANES.map((p) => { const pl = rise(AL, at(p.d), H, p.T, u, p.late, -p.d * .6); pl.O = [pl.O[0], pl.O[1], pl.O[2] + pile * (1 - clamp(pl.t))]; pile += p.T * .45; return { ...p, pl }; });
  const s1 = prism(P, { loops: [SHEET], ...flat(0), T: 38, mat: "sheet", plain: true });
  const [far, next, mid, head] = panes, up = clamp(head.pl.t), q = clamp(arrive(u, .2)), on = clamp(.35 + .65 * span(u, .3, 1));
  const ground = `<path d="${FACE}" transform="translate(10 64)" fill="var(--sidebar-footer)" fill-opacity=".75" filter="url(#k-b30)"/>`;
  const onfloor = `<g clip-path="url(#f-top)"><ellipse cx="170" cy="${OY + 10}" rx="230" ry="120" fill="var(--on-accent)" fill-opacity=".13" filter="url(#k-b60)"/><ellipse cx="512" cy="${OY + 62}" rx="${f(200 * on)}" ry="${f(46 * on)}" fill="var(--green)" fill-opacity="${f2(.3 * on * up)}" filter="url(#k-b30)"/><path d="${d2(onto(P, mirror(head.pl))(HEAD)) + d2(onto(P, mirror(head.pl))(HOLE))}" fill-rule="evenodd" fill="url(#f-mirror)" opacity="${f2(up)}"/></g>`;
  const o = onto(P, mid.pl), eyes = [-84, 84].map((x) => d2(o(eye(x, q)))).join("");
  const ink = `<path d="${eyes}" fill="var(--green)" fill-opacity="${f2(.55 * on)}" filter="url(#k-b30)"/><path d="${eyes}" fill="var(--green)" fill-opacity="${f2(.6 * on)}" filter="url(#k-b8)"/><path d="${eyes}" fill="url(#f-eye)"/>` +
    `<path d="${[-84, 84].map((x) => d2(o(eye(x, q * .5).map((p) => [p[0] * .55 + x * .45 - 4, p[1] + 8])))).join("")}" fill="var(--on-accent)" fill-opacity="${f2(.75 * on)}" filter="url(#k-b8)"/>`;
  const hole = d2(onto(P, head.pl)(HOLE));
  const spill = `<clipPath id="f-hole"><path d="${hole}"/></clipPath><g clip-path="url(#f-hole)"><path d="${[-84, 84].map((x) => d2(onto(P, head.pl)(rr(x - 80, 36, x + 80, 96, 30, 4)))).join("")}" fill="var(--green)" fill-opacity="${f2(.5 * on)}" filter="url(#k-b16)"/></g>`;
  return tile() + ground + s1 + onfloor + prism(P, { loops: [HEAD], ...far.pl, mat: far.mat }) + prism(P, { loops: [HEAD], ...next.pl, mat: next.mat }) + prism(P, { loops: [INNER], ...mid.pl, mat: mid.mat, ink }) + prism(P, { loops: [HEAD], holes: [HOLE], ...head.pl, mat: "milk" }) + spill + tileRim();
}
export default { name: "Agent in the window",
  idea: "A window of milky glass with two cursors for eyes in the dark pane behind it, and more panes waiting behind it in a row: the agent you talk to, in front of the ones at work.",
  moves: "The panes lie in one pile on the sheet and swing up one after another, the front one first, while the eyes open and their light comes on.",
  motion: { response: .92, damping: .76 }, defs, draw,
  small(px) {
    const k = 1024 / px, n = (v) => f(v * k), pts = (a) => a.map((q) => n(q[0]) + "," + n(q[1])).join(" "), R = (x, y, w, h, fill, o = 1, r = 0) => `<rect x="${n(x)}" y="${n(y)}" width="${n(w)}" height="${n(h)}" rx="${n(r)}" fill="var(--${fill})" fill-opacity="${o}"/>`;
    const edge = `<path d="${SHAPE}" fill="none" stroke="var(--text)" stroke-opacity=".3" stroke-width="${n(2)}"/>`;
    if (px > 16) return tile() +
      `<polygon points="${pts([[4, 24], [16, 30], [28, 24], [28, 22], [16, 16], [4, 22]])}" fill="var(--muted)" fill-opacity=".7"/><polygon points="${pts([[4, 22], [16, 16], [28, 22], [16, 28]])}" fill="var(--control-active)"/>` +
      R(7, 4, 18, 8, "tertiary", 1, 4) + R(7, 6, 18, 8, "muted", 1, 4) + R(7, 8, 18, 8, "text", .82, 4) + R(7, 10, 18, 15, "on-accent", 1, 4) +
      R(10, 13, 12, 8, "sidebar-footer", 1, 1.5) + R(10, 20, 12, 1, "green", .55) + R(12, 14, 2, 5, "green") + R(18, 14, 2, 5, "green") + edge;
    return tile() + R(3, 2, 10, 5, "tertiary", 1, 2) + R(3, 3, 10, 5, "muted", 1, 2) + R(3, 4, 10, 9, "on-accent", 1, 2) + R(4, 6, 8, 5, "sidebar-footer", 1, .5) + R(5, 7, 2, 3, "green") + R(9, 7, 2, 3, "green") + edge;
  } };
