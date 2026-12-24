/** The tile: lit from the upper left, with a thin bright edge that keeps it off a dark Dock. */
import { SHAPE } from "./frame.mjs";
export const GROUND_DEFS = `<linearGradient id="tile" x1=".15" y1="0" x2=".7" y2="1"><stop stop-color="var(--control-active)"/><stop offset=".5" stop-color="var(--surface)"/><stop offset="1" stop-color="var(--sidebar-footer)"/></linearGradient>` +
  `<linearGradient id="tileedge" x1=".2" y1="0" x2=".6" y2="1"><stop stop-color="var(--on-accent)" stop-opacity=".75"/><stop offset=".4" stop-color="var(--on-accent)" stop-opacity=".3"/><stop offset="1" stop-color="var(--on-accent)" stop-opacity=".24"/></linearGradient>` +
  `<radialGradient id="halo"><stop stop-color="var(--on-accent)" stop-opacity=".17"/><stop offset=".55" stop-color="var(--on-accent)" stop-opacity=".05"/><stop offset="1" stop-color="var(--on-accent)" stop-opacity="0"/></radialGradient>`;
export const ground = `<rect x="100" y="100" width="824" height="824" fill="url(#tile)"/><ellipse cx="400" cy="330" rx="430" ry="380" fill="url(#halo)"/>`;
export const edge = (width = 12) => `<path d="${SHAPE}" fill="none" stroke="url(#tileedge)" stroke-width="${width}"/>`;
