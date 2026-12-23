// The stack itself: where each sheet lies and how it moves. The same file runs the checks and the page the person sees.
export const SIGNS = "branch merge prompt done signal clock agents folder archive chat plug panels backpack divider shield".split(" ");
export const MARKS = SIGNS.concat("claude codex agy pi jira gitlab github".split(" "));
export const LAY = "matrix(.86 .48 -.86 .48 240 27)";
const mix = (s, d) => { const i = Math.min(Math.floor(d), s.length - 2); return s[i] + (s[i + 1] - s[i]) * Math.min(d - i, 1); };
export const KIT_DEFS = '<linearGradient id="g-face" x2=".95" y2=".6"><stop stop-color="var(--tertiary)"/><stop offset=".48" stop-color="var(--control-active)"/><stop offset="1" stop-color="var(--surface-raised)"/></linearGradient>' +
  '<linearGradient id="g-lip"><stop stop-color="var(--muted)"/><stop offset=".5" stop-color="var(--tertiary)"/><stop offset=".52" stop-color="var(--control-active)"/><stop offset="1" stop-color="var(--button)"/></linearGradient>' +
  '<linearGradient id="g-agy" x1=".2" y1="0" x2=".8" y2="1"><stop stop-color="#FBBC04"/><stop offset=".3" stop-color="#FC413D"/><stop offset=".55" stop-color="#749BFF"/><stop offset="1" stop-color="#3186FF"/></linearGradient>';
export const FACE = "M95 108L228 34Q240 27 252 34L385 108Q399 116 385 124L252 198Q240 205 228 198L95 124Q81 116 95 108Z";
export const LIP = "M88 116V125Q88 130 95 134L228 208Q240 215 252 208L385 134Q392 130 392 125V116Z";
/** Today's sheet, for a set without a plate of its own. */
export const plateToday = `<path d="${LIP}" fill="url(#g-lip)" stroke="var(--border-strong)"/><path d="${FACE}" fill="url(#g-face)" stroke="var(--muted)"/><path d="M95 124L228 198Q240 205 252 198L385 124" stroke="var(--keycap-fill)"/><g transform="${LAY}"><rect x="14" y="14" width="157" height="157" rx="8" stroke="var(--keycap-stroke)" stroke-dasharray="4 4"/></g>`;
export const BOARD = '<g fill="none"><path stroke="var(--border-strong)" d="M0 67L480 334M0 334L480 67M0 159L286 0M194 0L480 159M0 185L324 366M156 366L480 185"/><path stroke="var(--border-strong)" stroke-dasharray="3 5" d="M240 0V366M87 36V312M393 36V312"/><path stroke="var(--tertiary)" d="M82 116h10M87 111v10M388 116h10M393 111v10M82 265h10M87 260v10M388 265h10M393 260v10"/></g>';
/** The whole stack as SVG: p is where the sheets are, q where the signs are in their own movement; both 0 with the first on top; only: just that sheet. */
export function stack(set, marks, p, q, only) {
  let html = "";
  for (let i = marks.length + 1; i >= 0; i--) {
    const d = i - p, away = Math.min(Math.max(-d, 0), 1), under = Math.min(Math.max(d, 0), 3);
    const opacity = d < 0 ? 1 - Math.pow(away, 1.5) : mix([1, .74, .34, 0], under);
    if (opacity <= 0.002 || (only !== undefined && i !== only)) continue;
    const u = Math.max(-2.2, Math.min(2.2, 1 - (i - q))), s = marks[i] ? set.draw(marks[i], u) : {};
    html += `<g fill="none" transform="translate(0 ${(mix([0, 64, 124, 184], under) - 96 * away).toFixed(2)})" opacity="${opacity.toFixed(3)}">` +
      `<path stroke="var(--border-strong)" stroke-dasharray="4 4" opacity="${Math.max(0, 1 - 2 * Math.abs(d)).toFixed(2)}" d="M106 127V251L240 326 374 251V127M240 200V326"/>` +
      (set.plate ? set.plate(u) : plateToday) + `<g class="ink face" transform="${LAY}">${s.face || ""}</g><g class="ink canvas">${s.canvas || ""}</g></g>`;
  }
  return html;
}
export const SHEET = { response: .5, damping: .86 };
export function spring(s, goal, m, dt) {
  const w = 2 * Math.PI / m.response;
  for (let k = 0; k < 8; k++) { s.v += (w * w * (goal - s.x) - 2 * m.damping * w * s.v) * dt / 8; s.x += s.v * dt / 8; }
}
