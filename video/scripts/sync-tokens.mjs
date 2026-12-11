#!/usr/bin/env node
/**
 * Syncs AiTerm's exact dark-mode design tokens, macOS .darkAqua AppKit semantic colours,
 * Metrics, RingGeometry, complete vendor SVG artwork (Logos.swift), and optical LogoFit /
 * ShellPrompt placement rules (VendorMark.swift) from Swift into video/src/design/.
 */
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const VIDEO_ROOT = resolve(__dirname, '..');
const REPO_ROOT = resolve(VIDEO_ROOT, '..');

const PALETTE_PATH = resolve(REPO_ROOT, 'app/Sources/AiTermUI/Palette.swift');
const METRICS_PATH = resolve(REPO_ROOT, 'app/Sources/AiTermUI/Metrics.swift');
const RING_PATH = resolve(REPO_ROOT, 'app/Sources/AiTermUI/RingGeometry.swift');
const LOGOS_PATH = resolve(REPO_ROOT, 'app/Sources/AiTermUI/Logos.swift');
const VENDOR_MARK_PATH = resolve(REPO_ROOT, 'app/Sources/AiTerm/Views/VendorMark.swift');

const paletteSrc = readFileSync(PALETTE_PATH, 'utf8');
const metricsSrc = readFileSync(METRICS_PATH, 'utf8');
const ringSrc = readFileSync(RING_PATH, 'utf8');
const logosSrc = readFileSync(LOGOS_PATH, 'utf8');
const vendorMarkSrc = readFileSync(VENDOR_MARK_PATH, 'utf8');

function fail(msg) {
  console.error(`sync-tokens: ${msg}`);
  process.exit(1);
}

function hexIntToRgb(hexInt) {
  const v = Number.parseInt(hexInt, 16);
  return [(v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff];
}

function rgbToHex([r, g, b]) {
  return (
    '#' +
    [r, g, b]
      .map((n) => Math.max(0, Math.min(255, Math.round(n))).toString(16).padStart(2, '0'))
      .join('')
      .toUpperCase()
  );
}

function rgbaCss([r, g, b], a) {
  return `rgba(${Math.round(r)}, ${Math.round(g)}, ${Math.round(b)}, ${Number(a.toFixed(4))})`;
}

function compositeOver(topRgb, topAlpha, baseRgb) {
  return [
    baseRgb[0] * (1 - topAlpha) + topRgb[0] * topAlpha,
    baseRgb[1] * (1 - topAlpha) + topRgb[1] * topAlpha,
    baseRgb[2] * (1 - topAlpha) + topRgb[2] * topAlpha,
  ];
}

/**
 * Resolve macOS .darkAqua AppKit semantic colours live via JXA/AppKit on macOS.
 * Falls back to verified macOS 26 Dark Aqua sRGB values on non-macOS hosts.
 */
function probeAppKitDarkAqua() {
  const fallback = {
    controlAccentColor: { rgb: [0, 122, 255], a: 1 },
    linkColor: { rgb: [65, 156, 255], a: 1 },
    systemGreen: { rgb: [48, 209, 88], a: 1 },
    systemOrange: { rgb: [255, 146, 48], a: 1 },
    systemRed: { rgb: [255, 66, 69], a: 1 },
    placeholderTextColor: { rgb: [255, 255, 255], a: 0.549 },
  };
  const jxa = `
ObjC.import("AppKit");
const app = $.NSAppearance.appearanceNamed($.NSAppearanceNameDarkAqua);
$.NSAppearance.setCurrentAppearance(app);
const map = [
  ["controlAccentColor", "controlAccentColor"],
  ["linkColor", "linkColor"],
  ["systemGreen", "systemGreenColor"],
  ["systemOrange", "systemOrangeColor"],
  ["systemRed", "systemRedColor"],
  ["placeholderTextColor", "placeholderTextColor"],
];
const out = {};
for (const [key, sel] of map) {
  const c = $.NSColor[sel].colorUsingColorSpace($.NSColorSpace.sRGBColorSpace);
  out[key] = [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255, c.alphaComponent];
}
JSON.stringify(out);
`;
  try {
    const stdout = execFileSync('osascript', ['-l', 'JavaScript', '-e', jxa], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
      timeout: 10000,
    }).trim();
    const parsed = JSON.parse(stdout);
    const result = {};
    for (const key of Object.keys(fallback)) {
      const arr = parsed[key];
      if (!Array.isArray(arr) || arr.length !== 4) {
        fail(`AppKit probe omitted semantic colour '${key}'`);
      }
      result[key] = { rgb: [arr[0], arr[1], arr[2]], a: arr[3] };
    }
    return { colors: result, source: 'macos-darkAqua-probe' };
  } catch {
    return { colors: fallback, source: 'macos-darkAqua-fallback' };
  }
}

function matchRequired(src, regex, label) {
  const m = src.match(regex);
  if (!m) fail(`Missing ${label}`);
  return m;
}

// 1. Parse Palette.swift dynamically — every color, opacity wash, alias, and sRGB composite comes
// straight from Swift with zero duplicated constants.
const paletteTopConstants = {};
for (const m of paletteSrc.matchAll(/^(?:private|fileprivate|internal|public)?\s*let\s+(\w+)(?::\s*(?:CGFloat|Double))?\s*=\s*([0-9.]+)/gm)) {
  paletteTopConstants[m[1]] = Number.parseFloat(m[2]);
}

const paletteBlock = matchRequired(paletteSrc, /public enum Palette \{([\s\S]*?)\n\}/, 'enum Palette')[1];
const brandWashAlpha = Number.parseFloat(
  matchRequired(paletteSrc, /public var wash:\s*Color\s*\{\s*color\.opacity\(([0-9.]+)\)\s*\}/, 'Brand.wash opacity')[1],
);

const appkit = probeAppKitDarkAqua();
const whiteColor = { rgb: [255, 255, 255], a: 1 };
const blackColor = { rgb: [0, 0, 0], a: 1 };

function formatResolvedColor(c) {
  return c.a >= 0.9999 ? rgbToHex(c.rgb) : rgbaCss(c.rgb, c.a);
}

const rawPaletteDecls = [];
const brands = {};
for (const m of paletteBlock.matchAll(/public static let (\w+)(?::\s*Color)?\s*=\s*([^\n]+)/g)) {
  const name = m[1];
  const expr = m[2].replace(/\s*\/\/.*$/, '').trim();
  const brandMatch = expr.match(
    /^Brand\("([^"]+)",\s*0x([0-9A-Fa-f]{6}),\s*path:\s*Logos\.(\w+),\s*fallbackSymbol:\s*"([^"]+)"\)$/,
  );
  if (brandMatch) {
    const rgb = hexIntToRgb(brandMatch[2]);
    brands[name] = {
      name: brandMatch[1],
      hex: rgbToHex(rgb),
      rgb,
      wash: rgbaCss(rgb, brandWashAlpha),
      logoPathKey: brandMatch[3],
    };
    continue;
  }
  rawPaletteDecls.push({ name, expr });
}

function resolveNumberArg(token) {
  const trimmed = token.trim();
  if (/^[0-9]+(?:\.[0-9]+)?$/.test(trimmed)) return Number.parseFloat(trimmed);
  if (Object.prototype.hasOwnProperty.call(paletteTopConstants, trimmed)) {
    return paletteTopConstants[trimmed];
  }
  return undefined;
}

function evalPaletteExpr(expr, resolved) {
  let m;
  if ((m = expr.match(/^hex\(0x([0-9A-Fa-f]{6})\)$/))) {
    return { rgb: hexIntToRgb(m[1]), a: 1 };
  }
  if ((m = expr.match(/^contrast\(srgb\(0x([0-9A-Fa-f]{6})\),\s*srgb\(0x([0-9A-Fa-f]{6})\)\)$/))) {
    return { rgb: hexIntToRgb(m[1]), a: 1 };
  }
  if ((m = expr.match(/^contrast\(white\(([0-9.]+)\),\s*white\(([0-9.]+)\)\)$/))) {
    return { rgb: [255, 255, 255], a: Number.parseFloat(m[1]) };
  }
  if ((m = expr.match(/^Color\(nsColor:\s*\.(\w+)\)$/))) {
    const entry = appkit.colors[m[1]];
    if (!entry) fail(`Palette.swift references unprobed AppKit semantic colour '.${m[1]}'`);
    return { rgb: entry.rgb, a: entry.a };
  }
  if (expr === 'Color.white') return whiteColor;
  if (expr === 'Color.black') return blackColor;
  if ((m = expr.match(/^Color\(white:\s*([0-9.]+),\s*opacity:\s*([^)]+)\)$/))) {
    const w = Math.round(Number.parseFloat(m[1]) * 255);
    const a = resolveNumberArg(m[2]);
    if (a === undefined) fail(`Palette.swift unrecognised opacity '${m[2]}' in '${expr}'`);
    return { rgb: [w, w, w], a };
  }
  if ((m = expr.match(/^([A-Za-z0-9_.]+)\.opacity\(([^)]+)\)$/))) {
    const baseName = m[1];
    const alpha = resolveNumberArg(m[2]);
    if (alpha === undefined) fail(`Palette.swift unrecognised opacity '${m[2]}' in '${expr}'`);
    const base =
      baseName === 'Color.white'
        ? whiteColor
        : baseName === 'Color.black'
          ? blackColor
          : resolved[baseName];
    if (!base) return null; // wait for another resolution pass
    return { rgb: base.rgb, a: base.a * alpha };
  }
  if ((m = expr.match(/^composited\((\w+),\s*over:\s*(\w+)\)$/))) {
    const top = resolved[m[1]];
    const base = resolved[m[2]];
    if (!top || !base) return null; // wait for another resolution pass
    return { rgb: compositeOver(top.rgb, top.a, base.rgb), a: 1 };
  }
  if (/^\w+$/.test(expr)) {
    return resolved[expr] ?? null;
  }
  fail(`Palette.swift has unparsed expression: '${expr}'`);
}

const resolvedPalette = {};
let remaining = [...rawPaletteDecls];
for (let pass = 0; pass < 16 && remaining.length > 0; pass++) {
  const next = [];
  let progressed = false;
  for (const decl of remaining) {
    const value = evalPaletteExpr(decl.expr, resolvedPalette);
    if (value) {
      resolvedPalette[decl.name] = value;
      progressed = true;
    } else {
      next.push(decl);
    }
  }
  remaining = next;
  if (!progressed) break;
}
if (remaining.length > 0) {
  fail(`Unresolved Palette.swift tokens: ${remaining.map((d) => `${d.name} = ${d.expr}`).join(', ')}`);
}

const palette = Object.fromEntries(
  rawPaletteDecls.map((d) => [d.name, formatResolvedColor(resolvedPalette[d.name])]),
);

for (const k of [
  'well',
  'field',
  'sidebar',
  'sidebarFooter',
  'surface',
  'surfaceRaised',
  'menu',
  'button',
  'controlActive',
  'text',
  'muted',
  'tertiary',
  'border',
  'borderStrong',
  'accent',
  'green',
  'amber',
  'destructive',
  'selected',
  'selectedSolid',
  'rowHover',
  'rowHoverSolid',
  'operatorRow',
  'operatorRowSolid',
  'itermPrompt',
  'itermCursor',
]) {
  if (!palette[k]) fail(`Palette.swift missing expected token '${k}'`);
}
for (const k of ['claude', 'jira', 'gitlab', 'github', 'vscode', 'openai']) {
  if (!brands[k]) fail(`Palette.swift missing Brand '${k}'`);
}

// 2. Parse Metrics.swift & RingGeometry.swift (including derived expressions & aliases)
function parseNumericEnum(src, enumName, scopes = {}) {
  const block = matchRequired(
    src,
    new RegExp(`public enum ${enumName} \\{([\\s\\S]*?)\\n\\}`),
    `enum ${enumName}`,
  )[1];
  const raw = [];
  for (const m of block.matchAll(/public static let (\w+)(?::\s*(?:CGFloat|Double))?\s*=\s*([^\n]+)/g)) {
    const expr = m[2].replace(/\s*\/\/.*$/, '').trim();
    if (/^Animation\./.test(expr)) continue;
    raw.push({ name: m[1], expr });
  }
  const values = {};
  const resolveRef = (tok) => {
    if (/^[0-9]+(?:\.[0-9]+)?$/.test(tok)) return Number.parseFloat(tok);
    if (Object.prototype.hasOwnProperty.call(values, tok)) return values[tok];
    const dot = tok.match(/^(\w+)\.(\w+)$/);
    if (dot && scopes[dot[1]] && Object.prototype.hasOwnProperty.call(scopes[dot[1]], dot[2])) {
      return scopes[dot[1]][dot[2]];
    }
    return undefined;
  };
  let pending = [...raw];
  for (let pass = 0; pass < 8 && pending.length > 0; pass++) {
    const next = [];
    let progressed = false;
    for (const item of pending) {
      const parts = item.expr.split('+').map((p) => p.trim());
      const nums = parts.map(resolveRef);
      if (nums.every((n) => n !== undefined)) {
        values[item.name] = nums.reduce((acc, n) => acc + n, 0);
        progressed = true;
      } else {
        next.push(item);
      }
    }
    pending = next;
    if (!progressed) break;
  }
  if (pending.length > 0) {
    fail(`Unresolved Metrics.swift ${enumName} tokens: ${pending.map((p) => `${p.name} = ${p.expr}`).join(', ')}`);
  }
  return values;
}

const space = parseNumericEnum(metricsSrc, 'Space');
const radius = parseNumericEnum(metricsSrc, 'Radius');
const size = parseNumericEnum(metricsSrc, 'Size', { Space: space, Radius: radius });
const opacity = parseNumericEnum(metricsSrc, 'Opacity');
const motion = parseNumericEnum(metricsSrc, 'Motion');
const sheet = parseNumericEnum(metricsSrc, 'Sheet', { Space: space, Size: size });

const typography = {};
const typoBlock = matchRequired(metricsSrc, /public enum Typography \{([\s\S]*?)\n\}/, 'enum Typography')[1];
const weightMap = {
  regular: 400,
  medium: 500,
  semibold: 600,
  bold: 700,
};
for (const m of typoBlock.matchAll(/public static let (\w+)\s*=\s*TypeStyle\(([^)]+)\)/g)) {
  const args = m[2];
  const sz = Number.parseFloat(matchRequired(args, /size:\s*([0-9.]+)/, `Typography.${m[1]}.size`)[1]);
  const weightMatch = args.match(/weight:\s*\.(\w+)/);
  const weight = weightMatch ? weightMap[weightMatch[1]] ?? 400 : 400;
  const mono = /design:\s*\.monospaced/.test(args);
  typography[m[1]] = { size: sz, weight, mono };
}

const ringStrokeRatio = Number.parseFloat(
  matchRequired(ringSrc, /strokeWidth\(_ diameter: CGFloat\) -> CGFloat \{ diameter \* ([0-9.]+)/, 'RingGeometry.strokeWidth')[1],
);
const ringGlowRatio = Number.parseFloat(
  matchRequired(ringSrc, /glowRadius\(_ diameter: CGFloat\) -> CGFloat \{ diameter \* ([0-9.]+)/, 'RingGeometry.glowRadius')[1],
);

// 3. Parse Logos.swift (both 24x24 single-colour paths AND complete multi-element SVGs)
const brandPaths = {};
for (const m of logosSrc.matchAll(/static let (\w+Path)\s*=\s*"([^"]+)"/g)) {
  brandPaths[m[1]] = m[2];
}
for (const key of ['claudePath', 'openaiPath', 'jiraPath', 'gitlabPath', 'githubPath', 'vscodePath']) {
  if (!brandPaths[key]) fail(`Logos.swift missing ${key}`);
}

const svgDocs = {};
for (const m of logosSrc.matchAll(/static let (\w+SVG)\s*=\s*##"([\s\S]*?)"##/g)) {
  svgDocs[m[1]] = m[2].trim();
}
for (const key of ['piBadgeSVG', 'antigravitySVG', 'gitlabFourColourSVG']) {
  if (!svgDocs[key]) fail(`Logos.swift missing ${key}`);
}

// 4. Parse VendorMark.swift (LogoFit + ShellPrompt)
const logoFitBlock = matchRequired(vendorMarkSrc, /struct LogoFit \{([\s\S]*?)\n\}/, 'struct LogoFit')[1];
const logoFit = {};
for (const m of logoFitBlock.matchAll(/static let (\w+)\s*=\s*LogoFit\(([^)]+)\)/g)) {
  const args = m[2];
  const scale = Number.parseFloat(matchRequired(args, /scale:\s*([0-9.-]+)/, `LogoFit.${m[1]}.scale`)[1]);
  const dxMatch = args.match(/dx:\s*([0-9.-]+)/);
  const dyMatch = args.match(/dy:\s*([0-9.-]+)/);
  logoFit[m[1]] = {
    scale,
    dx: dxMatch ? Number.parseFloat(dxMatch[1]) : 0,
    dy: dyMatch ? Number.parseFloat(dyMatch[1]) : 0,
  };
}
for (const k of ['standard', 'pi', 'agy', 'jira', 'iterm']) {
  if (!logoFit[k]) fail(`VendorMark.swift missing LogoFit.${k}`);
}

const shellPrompt = {
  cursorWidth: Number.parseFloat(
    matchRequired(vendorMarkSrc, /cursorWidth:\s*CGFloat\s*=\s*([0-9.]+)/, 'ShellPrompt.cursorWidth')[1],
  ),
  cursorGap: Number.parseFloat(
    matchRequired(vendorMarkSrc, /cursorGap:\s*CGFloat\s*=\s*([0-9.]+)/, 'ShellPrompt.cursorGap')[1],
  ),
};

// Emit generated TypeScript modules
const designDir = resolve(VIDEO_ROOT, 'src/design');
mkdirSync(designDir, { recursive: true });

const tokensFile = `// AUTO-GENERATED by video/scripts/sync-tokens.mjs — do not edit by hand.
// Sources: app/Sources/AiTermUI/{Palette,Metrics,RingGeometry}.swift, app/Sources/AiTerm/Views/VendorMark.swift
// AppKit semantic colour resolution: ${appkit.source}

export const Palette = ${JSON.stringify(palette, null, 2)} as const;

export const Brand = ${JSON.stringify(
  Object.fromEntries(
    Object.entries(brands).map(([k, v]) => [k, { name: v.name, hex: v.hex, wash: v.wash, logoPathKey: v.logoPathKey }]),
  ),
  null,
  2,
)} as const;

export const Space = ${JSON.stringify(space, null, 2)} as const;
export const Radius = ${JSON.stringify(radius, null, 2)} as const;
export const Size = ${JSON.stringify(size, null, 2)} as const;
export const Typography = ${JSON.stringify(typography, null, 2)} as const;
export const Opacity = ${JSON.stringify(opacity, null, 2)} as const;
export const Motion = ${JSON.stringify(motion, null, 2)} as const;
export const SheetMetrics = ${JSON.stringify(sheet, null, 2)} as const;

export const RingGeometry = {
  strokeRatio: ${ringStrokeRatio},
  glowRatio: ${ringGlowRatio},
  strokeWidth: (diameter: number) => diameter * ${ringStrokeRatio},
  inset: (diameter: number) => (diameter * ${ringStrokeRatio}) / 2,
  glowRadius: (diameter: number) => diameter * ${ringGlowRatio},
} as const;

export const LogoFit = ${JSON.stringify(logoFit, null, 2)} as const;
export const ShellPromptMetrics = ${JSON.stringify(shellPrompt, null, 2)} as const;

export const FontFamily = {
  system:
    '-apple-system, BlinkMacSystemFont, "SF Pro Text", "SF Pro Display", "Helvetica Neue", system-ui, sans-serif',
  display:
    '"SF Pro Display", -apple-system, BlinkMacSystemFont, "Helvetica Neue", system-ui, sans-serif',
  mono: '"SF Mono", Menlo, Monaco, ui-monospace, "Cascadia Mono", monospace',
} as const;
`;

const logosFile = `// AUTO-GENERATED by video/scripts/sync-tokens.mjs — do not edit by hand.
// Source: app/Sources/AiTermUI/Logos.swift

export const BrandPaths = ${JSON.stringify(brandPaths, null, 2)} as const;

export const VendorSVGs = ${JSON.stringify(svgDocs, null, 2)} as const;

/**
 * Rewrites internal SVG id / url(#...) references with a unique instance prefix so multiple
 * Antigravity marks (which use masks and Gaussian blur filters) can render simultaneously
 * without DOM ID collisions.
 */
export function scopeSvgIds(svg: string, scope: string): string {
  const safe = scope.replace(/[^a-zA-Z0-9_-]/g, '_');
  const ids = new Set<string>();
  for (const m of svg.matchAll(/\\bid="([^"]+)"/g)) {
    ids.add(m[1]);
  }
  let out = svg;
  for (const id of ids) {
    const next = \`\${id}_\${safe}\`;
    out = out.replaceAll(\`id="\${id}"\`, \`id="\${next}"\`);
    out = out.replaceAll(\`url(#\${id})\`, \`url(#\${next})\`);
  }
  return out;
}
`;

writeFileSync(resolve(designDir, 'tokens.ts'), tokensFile, 'utf8');
writeFileSync(resolve(designDir, 'logos.ts'), logosFile, 'utf8');
console.log(
  `sync-tokens: synced ${Object.keys(palette).length} palette tokens (${appkit.source}), ${Object.keys(brandPaths).length} brand paths, ${Object.keys(svgDocs).length} full SVGs, ${Object.keys(logoFit).length} LogoFit recipes`,
);
