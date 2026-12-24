// The header's glass as a toolkit: the shapes, the movement and the panes of the picked set, in its own 480 x 366 drawing.
// Use it, change a copy of it, or draw by hand: what counts is that the logo is of the same family.
export const f = (n) => { const s = n.toFixed(2); return s === "-0.00" ? "0" : String(+s); };
export const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
export const ease = (t) => { t = clamp(t); return t * t * t * (t * (6 * t - 15) + 10); };
export const span = (u, a, b) => ease((u - a) / (b - a));

/* ---- shapes ---- */
export function round(pts, r, n = 5) {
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
export const rect = (x0, z0, x1, z1, r = 0) => round([[x0, z0], [x1, z0], [x1, z1], [x0, z1]], r);
export const circ = (x, z, r, n = 36) => Array.from({ length: n }, (_, k) => [x + r * Math.cos(2 * Math.PI * k / n), z + r * Math.sin(2 * Math.PI * k / n)]);
export function line(pts, w, r = 0) {
  const h = w / 2, L = [], Q = [];
  pts.forEach((p, i) => {
    const ds = []; if (i) ds.push([p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]]); if (i < pts.length - 1) ds.push([pts[i + 1][0] - p[0], pts[i + 1][1] - p[1]]);
    const ns = ds.map(([a, b]) => { const l = Math.hypot(a, b); return [-b / l, a / l]; });
    let m = ns[0]; if (ns.length === 2) { const t = [ns[0][0] + ns[1][0], ns[0][1] + ns[1][1]], k = 2 / (t[0] ** 2 + t[1] ** 2); m = [t[0] * k, t[1] * k]; }
    L.push([p[0] + m[0] * h, p[1] + m[1] * h]); Q.push([p[0] - m[0] * h, p[1] - m[1] * h]);
  });
  return round(L.concat(Q.reverse()), r, 3);
}
export const ccw = (p) => p.reduce((s, q, i) => { const o = p[(i + p.length - 1) % p.length]; return s + o[0] * q[1] - q[0] * o[1]; }, 0) > 0 ? p : p.slice().reverse();
export const d2 = (p) => "M" + p.map((q) => f(q[0]) + " " + f(q[1])).join("L") + "Z";
const D = Math.PI / 180;
export const mix = (a, b, t) => a + (b - a) * t;
/** Points along a circle, degrees, 0 to the right and 90 up. */
export const bow = (x, z, r, a0, a1, n = 12) => Array.from({ length: n + 1 }, (_, k) => { const a = (a0 + (a1 - a0) * k / n) * D; return [x + r * Math.cos(a), z + r * Math.sin(a)]; });
/** A soft rod along a path, with round ends; t draws only the first part of it. The number of points never changes. */
export function rod(pts, w, t = 1, n = 22) {
  const L = [0]; for (let i = 1; i < pts.length; i++) L.push(L[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]));
  const on = (l) => { let i = 1; while (i < pts.length - 1 && L[i] < l) i++; const k = (l - L[i - 1]) / (L[i] - L[i - 1]); return [0, 1].map((j) => mix(pts[i - 1][j], pts[i][j], k)); };
  const all = L[L.length - 1] * Math.max(t, .02), c = Array.from({ length: n + 1 }, (_, k) => on(all * k / n)), h = w / 2, left = [], right = [];
  const dir = c.map((_, i) => { const a = c[Math.max(0, i - 1)], b = c[Math.min(n, i + 1)]; return Math.atan2(b[1] - a[1], b[0] - a[0]) / D; });
  c.forEach((p, i) => { left.push(bow(p[0], p[1], h, dir[i] + 90, dir[i] + 90, 1)[0]); right.push(bow(p[0], p[1], h, dir[i] - 90, dir[i] - 90, 1)[0]); });
  return [...right, ...bow(c[n][0], c[n][1], h, dir[n] - 90, dir[n] + 90, 8).slice(1, -1), ...left.reverse(), ...bow(c[0][0], c[0][1], h, dir[0] + 90, dir[0] + 270, 8).slice(1, -1)];
}
export const dot = (x, z, r) => circ(x, z, r, 18);
export const pill = (x0, z0, x1, z1) => rod(x1 - x0 > z1 - z0 ? [[x0 + (z1 - z0) / 2, (z0 + z1) / 2], [x1 - (z1 - z0) / 2, (z0 + z1) / 2]] : [[(x0 + x1) / 2, z0 + (x1 - x0) / 2], [(x0 + x1) / 2, z1 - (x1 - x0) / 2]], Math.min(x1 - x0, z1 - z0), 1, 2);

/** A line that leaves one height upright and reaches another upright. */
export const bend = (x0, z0, x1, z1, n = 14) => Array.from({ length: n + 1 }, (_, i) => { const t = i / n, s = 1 - t, h = (z1 - z0) * .56; return [s ** 3 * x0 + 3 * s * s * t * x0 + 3 * s * t * t * x1 + t ** 3 * x1, s ** 3 * z0 + 3 * s * s * t * (z0 + h) + 3 * s * t * t * (z1 - h) + t ** 3 * z1]; });

/* ---- movement: u is 0 lying, 1 standing at rest; the spring passes 1 a little ---- */
const CARRY = 1.5, FROM = .08;
const past = (u) => { const e = Math.max(0, u - 1); return e * Math.exp(-((e / .12) ** 2)); };
/** 0 to 1 in one movement; a part starts after `late` (0 to about .25), all reach 1 at u = 1 while still moving. */
export const arrive = (u, late = 0) => { if (u >= 1) return 1 + CARRY * past(u); const w = 1 - FROM - late, r = clamp((u - FROM - late) / w), s = CARRY * w; return r ** 3 * (10 - 15 * r + 6 * r * r + s * (-4 + 7 * r - 3 * r * r)); };
/** A swell on the way that begins and ends without a jolt. */
export const swell = (u, late = 0) => { const r = clamp((u - FROM - late) / (1 - FROM - late)); return 16 * r * r * (1 - r) ** 2; };

/* ---- the material ---- */
export const LOOK = {
  smoke: { back: ["tertiary", .3], top: ["muted", .75], side: ["control-active", .8], face: "smoke", rim: "rimdim", shine: .1 },
  milk: { back: ["muted", .5], top: ["text", .8], side: ["tertiary", .95], face: "milk", rim: "rim", shine: .3 },
  chalk: { back: ["tertiary", 1], top: ["tertiary", 1], side: ["control-active", 1], face: "milk", rim: "rim", shine: .3 },
  dusk: { back: ["button", .5], top: ["muted", .9], side: ["tertiary", .8], face: "dusk", rim: "rim", shine: .1 },
  bright: { back: ["tertiary", 1], top: ["muted", 1], side: ["tertiary", 1], face: "milk", rim: "rim", shine: .3 },
  lime: { back: ["cursor", .8], top: ["prompt", .95], side: ["cursor", 1], face: "lime", rim: "limerim", shine: .28 },
  clear: { back: ["button", .9], top: ["text", .75], side: ["tertiary", .9], face: "clear", rim: "rim", shine: .1 },
};
const stops = (...s) => s.map(([o, c, a]) => `<stop offset="${o}" stop-color="var(--${c})" stop-opacity="${a}"/>`).join("");
export const GLASS_DEFS = `<linearGradient id="dusk" x1="0" y1="1" x2="1" y2="0">${stops([0, "tertiary", .75], [.45, "control-active", .85], [1, "button", .9])}</linearGradient>` + `<radialGradient id="gather" cx=".32" cy=".9" r=".75"><stop stop-color="var(--on-accent)" stop-opacity=".75"/><stop offset="1" stop-color="var(--on-accent)" stop-opacity="0"/></radialGradient>` + `<linearGradient id="lime" x1="0" y1="1" x2="1" y2="0">${stops([0, "on-accent", 1], [.22, "green", 1], [.7, "prompt", 1], [1, "cursor", 1])}</linearGradient><linearGradient id="limerim" x1="0" y1="1" x2="1" y2="0">${stops([0, "on-accent", 1], [.5, "on-accent", .7], [1, "green", .8])}</linearGradient>` + `<linearGradient id="milk" x1="0" y1="1" x2="1" y2="0">${stops([0, "on-accent", 1], [.42, "text", .88], [1, "muted", .56])}</linearGradient>` +
  `<linearGradient id="smoke" x1="0" y1="1" x2="1" y2="0">${stops([0, "muted", .62], [.5, "tertiary", .5], [1, "control-active", .75])}</linearGradient>` +
  `<linearGradient id="clear" x1="0" y1="1" x2="1" y2="0">${stops([0, "control-active", .9], [.5, "sidebar", .9], [1, "field", .92])}</linearGradient>` +
  `<linearGradient id="rim" x1="0" y1="1" x2="1" y2="0">${stops([0, "on-accent", 1], [.5, "text", .85], [1, "text", .5])}</linearGradient>` +
  `<linearGradient id="rimdim" x1="0" y1="1" x2="1" y2="0">${stops([0, "text", .95], [.5, "muted", .6], [1, "muted", .55])}</linearGradient>` +
  `<linearGradient id="sheetface" x2=".95" y2=".6">${stops([0, "tertiary", .72], [.48, "control-active", .6], [1, "surface-raised", .62])}</linearGradient>` +
  `<linearGradient id="sheetlip">${stops([0, "muted", 1], [.5, "tertiary", 1], [.52, "control-active", 1], [1, "button", 1])}</linearGradient>` +
  `<filter id="soft" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="9"/></filter><filter id="thin"><feGaussianBlur stdDeviation="2.2"/></filter><filter id="close" x="-100%" y="-100%" width="300%" height="300%"><feGaussianBlur stdDeviation="6"/></filter>`;
/** The flat square of a sheet, 185 x 185, laid down: put flat art in <g transform={LAY}>. The sheet's middle is (240, 116). */
export const LAY = "matrix(.86 .48 -.86 .48 240 27)";
export const FACE = "M95 108L228 34Q240 27 252 34L385 108Q399 116 385 124L252 198Q240 205 228 198L95 124Q81 116 95 108Z";
/** One sheet of the stack; the header's lie 64 lower each. */
export const sheet = (dy = 0, opacity = 1) => `<g fill="none" transform="translate(0 ${f(dy)})" opacity="${f(opacity)}"><path d="M88 116V125Q88 130 95 134L228 208Q240 215 252 208L385 134Q392 130 392 125V116Q392 120 385 124L252 198Q240 205 228 198L95 124Q88 120 88 116Z" fill="url(#sheetlip)" fill-opacity=".85" stroke="var(--border-strong)"/><path d="${FACE}" fill="url(#sheetface)" stroke="var(--muted)"/><path d="M95 124L228 198Q240 205 252 198L385 124" stroke="var(--text)" stroke-opacity=".5"/></g>`;

/** A standing mark. Panes from back to front, each
    { m: "smoke"|"milk"|"clear", p: outline | [outlines] | (q) => [outlines], y: towards the viewer, T: thickness, late, lift, lay, plain,
      ink: [[delay, (q) => [outlines], colour = "sidebar", opacity = .88]] }
    Outlines are points [a, b]: a to the right along the sheet, b up from the foot, about 100 tall. q is how far the pane has risen.
    Returns { defs, draw(u) }: put defs in your defs, once. id must be unique within your logo. */
export function mark(id, panes, { stand = [240, 74], lie = [240, 113], size, foot } = {}) {
  const ps = panes.map((o, i) => { const p = { T: 12, y: 0, late: 0, lay: 0, lift: 0, ...o, id: `${id}-${i}` };
    const at = typeof p.p === "function" ? p.p : () => (Array.isArray(p.p[0][0]) ? p.p : [p.p]); p.live = typeof p.p === "function"; p.out = (q) => at(q).map(ccw); p.rest = p.out(1); p.d = p.rest.map(d2).join(""); return p; });
  const top = Math.max(...ps.flatMap((p) => p.rest.flat().map((q) => q[1])));
  const pose = (p, u) => { const t = arrive(u, p.late), go = Math.max(0, u - 1) ** 2, up = swell(u, p.late), th = t * Math.PI / 2, c = Math.cos(th), s = Math.sin(th), tall = 1 + .1 * up, T = p.T * (.45 + .55 * t);
    const y = (top / 2 + p.lay) * (1 - t) + p.y * t, z = T * (1 - t) + 7 * up + go * 6 + p.lift * s * (1 - arrive(u, p.late + .06));
    return { T, w: [.86 * c * tall, (-.48 * c - s) * tall], n: [-.86 * s, -c + .48 * s], X: -.86 * y, Y: .48 * y - z, c, s, tall }; };
  // Up along the pane, lying: away from the viewer, which is right and up in the drawing.
  const place = (g, q) => [g.X + .86 * q[0] + g.w[0] * q[1], g.Y + .48 * q[0] + g.w[1] * q[1]], far = (g, q) => [q[0] - g.T * g.n[0], q[1] - g.T * g.n[1]];
  const box = (u) => ps.flatMap((p) => { const g = pose(p, u); return p.rest.flat().flatMap((q) => { const a = place(g, q); return [a, far(g, a)]; }); }).reduce((b, q) => [Math.min(b[0], q[0]), Math.min(b[1], q[1]), Math.max(b[2], q[0]), Math.max(b[3], q[1])], [1e9, 1e9, -1e9, -1e9]);
  const b = box(1), l = box(0), k = size ?? Math.min(clamp(126 / Math.sqrt((b[2] - b[0]) * (b[3] - b[1])), .8, 1.16), 152 / (b[3] - b[1]));
  const A = foot ?? [stand[0] - k * (b[0] + b[2]) / 2, stand[1] - k * (b[1] + b[3]) / 2], B = [lie[0] - k * (l[0] + l[2]) / 2, lie[1] - k * (l[1] + l[3]) / 2];
  const pane = (p, u) => { const L = LOOK[p.m], g = pose(p, u), live = arrive(u, p.late + .08), out0 = p.out(p.live ? live : 1), F = out0.map((o) => o.map((q) => place(g, q))), R = F.map((o) => o.map((q) => far(g, q)));
    let up = "", side = "", near = "", back = ""; F.forEach((o, m) => o.forEach((q, i) => { const j = (i + 1) % o.length, e = [o[j][0] - q[0], o[j][1] - q[1]]; if (e[0] * g.n[1] - e[1] * g.n[0] >= 0) return;
      const quad = d2([q, o[j], R[m][j], R[m][i]]); side += quad; const at = (q0, r0, s) => [mix(q0[0], r0[0], s), mix(q0[1], r0[1], s)], seg = (s) => { const v = at(q, R[m][i], s), w = at(o[j], R[m][j], s); return `M${f(v[0])} ${f(v[1])}L${f(w[0])} ${f(w[1])}`; }; near += seg(.13); back += seg(.985);
      const a = out0[m][i], b = out0[m][j], l = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1, ny = -(b[0] - a[0]) / l, lit = span(ny, -.25, 1); const tone = `color-mix(in srgb, var(--${L.top[0]}) ${f(lit * 100)}%, var(--${L.side[0]}))`; if (1) up += `<path d="${quad}" fill="${tone}" stroke="${tone}" stroke-width=".7"/>`; else if (lit > .01) up += `<path d="${quad}" fill="var(--${L.top[0]})" fill-opacity="${f(lit * L.top[1])}"/>`; }));
    const glint = -78 + 95 * span(u, .4 + p.late, 1.04), front = F.map(d2).join(""), settled = p.live ? clamp((live - .8) / .2) : 1;
    const inked = (p.ink || []).map(([late, draw, c = "sidebar", o = .88]) => `<path d="${draw(arrive(u, p.late + .06 + late)).map((q) => d2(ccw(q))).join("")}" fill="var(--${c})" fill-opacity="${o}"/>`).join("");
    return `<path d="${R.map(d2).join("")}" fill="var(--${L.back[0]})" fill-opacity="${L.back[1]}" stroke="var(--text)" stroke-opacity="${p.solid ? 0 : .25}" stroke-width="1.2"/><path d="${side || "M0 0"}" fill="var(--${L.side[0]})" fill-opacity="${p.solid ? 1 : L.side[1]}"/><g opacity="${p.solid ? 1 : .82}">${up}</g>${p.solid ? `<path d="${near}" stroke="var(--on-accent)" stroke-opacity=".26" stroke-width="${f(p.T * .06)}"/><path d="${back}" stroke="var(--on-accent)" stroke-opacity=".5" stroke-width="1.4"/>` : ""}<path d="${front}" fill="url(#${L.face})"/>${p.solid && p.m === "milk" ? `<path d="${front}" fill="url(#gather)"/>` : ""}` +
      `<g transform="matrix(.86 .48 ${f(g.w[0])} ${f(g.w[1])} ${f(g.X)} ${f(g.Y)})"><g clip-path="url(#${p.id})" opacity="${f(settled)}"><path d="M${f(glint - 90)} -10H${f(glint - 26)}L${f(glint + 34)} 115H${f(glint - 30)}Z" fill="var(--on-accent)" fill-opacity="${L.shine}"/><path d="${p.d}" fill="none" stroke="var(--${p.m === "milk" ? "tertiary" : "text"})" stroke-opacity="${p.m === "milk" ? .35 : .16}" stroke-width="9" filter="url(#thin)"/></g>${inked}</g><path d="${front}" fill="none" stroke="url(#${L.rim})" stroke-width="${p.rim ?? 2}" stroke-linejoin="round"/>`; };
  return { defs: ps.map((p) => `<clipPath id="${p.id}"><path d="${p.d}"/></clipPath>`).join(""),
    draw(u) { const t = arrive(u), x = mix(B[0], A[0], t), y = mix(B[1], A[1], t); return `<g opacity="${f(.42 + .58 * span(u, 0, .45))}" transform="matrix(${f(k)} 0 0 ${f(k)} ${f(x)} ${f(y)})">${ps.map((p) => pane(p, u)).join("")}</g>`; } };
}
