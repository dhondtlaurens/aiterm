// The icon's canvas: 1024 x 1024, whose rounded square is 100 to 924 (824 wide). macOS cuts every icon to exactly this shape.
const R = 212, L = 100, H = 924, a = 1.52866483 * R, b = 1.08849296 * R, c = .86840694 * R, d = .63149379 * R, e = .07491139 * R, g = .37282383 * R, h = .16905956 * R;
const n = (v) => +v.toFixed(2);
const corner = (x, y, sx, sy, first) => { const P = (u, v) => `${n(x + sx * u)} ${n(y + sy * v)}`; const s = [[a, 0], [b, 0], [c, 0], [d, e], [g, h], [h, g], [e, d], [0, c], [0, b], [0, a]]; const o = first ? s : s.slice().reverse(); return o.map(([u, v]) => P(u, v)); };
const c1 = corner(L, L, 1, 1, false), c2 = corner(H, L, -1, 1, true), c3 = corner(H, H, -1, -1, false), c4 = corner(L, H, 1, -1, true);
const run = (p) => `L${p[0]}C${p.slice(1, 4).join(" ")}C${p.slice(4, 7).join(" ")}C${p.slice(7, 10).join(" ")}`;
export const SHAPE = "M" + run(c1).slice(1) + run(c2) + run(c3) + run(c4) + "Z";
export const VARS = { "sidebar-footer": "#131416", field: "#141518", sidebar: "#17181B", surface: "#1E1F23", "surface-raised": "#26272C", menu: "#2A2C31", button: "#2F3137", "control-active": "#383A41", text: "#ECEDEF", muted: "#A1A4AC", tertiary: "#6E717A", border: "rgba(255,255,255,.07)", "border-strong": "rgba(255,255,255,.12)", "on-accent": "#FFFFFF", accent: "#007AFF", green: "#30D158", amber: "#FF9230", prompt: "#1AC528", cursor: "#0A7A13" };
/** One logo as an SVG. px up to 32 uses its small drawing. ids get a prefix, so many fit one page. */
export function icon(logo, px, u = 1, prefix = "i") {
  const small = px <= 32 && logo.small, own = (t) => t.replace(/\bid="([\w-]+)"/g, `id="${prefix}-$1"`).replace(/url\(#([\w-]+)\)/g, `url(#${prefix}-$1)`);
  const inside = small ? logo.small(px) : logo.draw(u, px), all = (logo.defs || "") + inside;
  const wrong = all.match(/<(?!\/?(?:g|path|circle|ellipse|line|polyline|polygon|rect|linearGradient|radialGradient|stop|clipPath|filter|feGaussianBlur)\b)[^>]*>|\bon\w+=|href|url\((?!#)|NaN|undefined|@import/);
  if (wrong) throw new Error(`not allowed or broken in the drawing: ${wrong[0]}`);
  return own(`<svg xmlns="http://www.w3.org/2000/svg" width="${px}" height="${px}" viewBox="0 0 1024 1024"><defs><clipPath id="shape"><path d="${SHAPE}"/></clipPath>${logo.defs || ""}</defs><g clip-path="url(#shape)">${inside}</g></svg>`);
}
