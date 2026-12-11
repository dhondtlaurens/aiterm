#!/usr/bin/env node
/**
 * Verifies the video timeline, readable callout dwell budgets, SFX bounds, synced design
 * tokens/SVGs/LogoFit rules, and public-repo fixture hygiene (AGENTS.md).
 */
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const VIDEO_ROOT = resolve(__dirname, '..');
const REPO_ROOT = resolve(VIDEO_ROOT, '..');
const TIMELINE_JSON = resolve(REPO_ROOT, 'build/video/timeline.json');
const TOKENS_TS = resolve(VIDEO_ROOT, 'src/design/tokens.ts');
const LOGOS_TS = resolve(VIDEO_ROOT, 'src/design/logos.ts');

const errors = [];
const assert = (cond, msg) => {
  if (!cond) errors.push(msg);
};

// 1. Synced design outputs exist and carry required tokens/SVGs/LogoFit recipes
assert(existsSync(TOKENS_TS), 'missing src/design/tokens.ts — run npm run sync-tokens');
assert(existsSync(LOGOS_TS), 'missing src/design/logos.ts — run npm run sync-tokens');

if (existsSync(TOKENS_TS)) {
  const tokens = readFileSync(TOKENS_TS, 'utf8');
  for (const required of [
    '"sidebar": "#17181B"',
    '"sidebarFooter": "#131416"',
    '"selectedSolid":',
    '"rowHoverSolid":',
    '"operatorRowSolid":',
    '"accent":',
    '"green":',
    '"amber":',
    '"destructive":',
    '"standard":',
    '"pi":',
    '"agy":',
    '"jira":',
    '"iterm":',
  ]) {
    assert(tokens.includes(required), `tokens.ts missing expected token fragment: ${required}`);
  }
}

if (existsSync(LOGOS_TS)) {
  const logos = readFileSync(LOGOS_TS, 'utf8');
  for (const required of ['claudePath', 'openaiPath', 'jiraPath', 'gitlabPath', 'githubPath', 'piBadgeSVG', 'antigravitySVG', 'gitlabFourColourSVG', 'scopeSvgIds']) {
    assert(logos.includes(required), `logos.ts missing expected artwork: ${required}`);
  }
}

// 2. Timeline continuity, SFX bounds, and readable muted callout dwell budgets
assert(existsSync(TIMELINE_JSON), 'missing build/video/timeline.json — run npm run export-timeline');
if (existsSync(TIMELINE_JSON)) {
  const t = JSON.parse(readFileSync(TIMELINE_JSON, 'utf8'));
  assert(t.fps === 60, `expected 60 fps, got ${t.fps}`);
  assert(t.width === 1920 && t.height === 1080, `expected 1920x1080, got ${t.width}x${t.height}`);
  assert(t.acts.length === 8, `expected 8 acts, got ${t.acts.length}`);

  let cursor = 0;
  const framesPerBeat = (60 / t.bpm) * t.fps;
  for (let i = 0; i < t.acts.length; i++) {
    const act = t.acts[i];
    assert(act.id === i, `act ${i} has id ${act.id}`);
    assert(act.startFrame === cursor, `act ${i} starts at frame ${act.startFrame}, expected ${cursor}`);
    assert(act.durationFrames > 0, `act ${i} has non-positive duration ${act.durationFrames}`);
    // Musical beat alignment: every act boundary lands on an even 112 BPM beat (kick hit) within <= 1 frame
    assert(
      Number.isInteger(act.startBeat) && act.startBeat % 2 === 0,
      `act ${i} startBeat ${act.startBeat} must be an even beat (kick-locked)`,
    );
    assert(
      Number.isInteger(act.endBeat) && act.endBeat % 2 === 0,
      `act ${i} endBeat ${act.endBeat} must be an even beat (kick-locked)`,
    );
    const expectedStart = act.startBeat * framesPerBeat;
    const expectedEnd = act.endBeat * framesPerBeat;
    assert(
      Math.abs(act.startFrame - expectedStart) <= 1,
      `act ${i} startFrame ${act.startFrame} drifts ${(act.startFrame - expectedStart).toFixed(2)} frames from beat ${act.startBeat}`,
    );
    assert(
      Math.abs(act.startFrame + act.durationFrames - expectedEnd) <= 1,
      `act ${i} endFrame ${act.startFrame + act.durationFrames} drifts ${(act.startFrame + act.durationFrames - expectedEnd).toFixed(2)} frames from beat ${act.endBeat}`,
    );
    for (const off of act.stillOffsetsSec) {
      assert(
        off > 0 && off < act.endSec - act.startSec,
        `act ${i} still offset ${off}s outside act duration ${act.endSec - act.startSec}s`,
      );
    }
    cursor += act.durationFrames;
  }
  assert(cursor === t.totalFrames, `acts sum to ${cursor} frames, expected ${t.totalFrames}`);

  // Act 0 drop SFX lands on exact dropBeat within <= 1 frame
  const dropCue = t.sfxCues.find((c) => c.kind === 'drop');
  assert(Boolean(dropCue), 'missing Act 0 drop SFX cue');
  if (dropCue) {
    const dropFrame = dropCue.timeSec * t.fps;
    const expectedDrop = t.dropBeat * framesPerBeat;
    assert(
      Math.abs(dropFrame - expectedDrop) <= 1,
      `drop SFX at frame ${dropFrame.toFixed(1)} drifts from Beat ${t.dropBeat} (${expectedDrop.toFixed(1)})`,
    );
  }

  // SFX bounds
  for (const cue of t.sfxCues) {
    assert(
      cue.timeSec >= 0 && cue.timeSec <= t.totalSeconds - 0.1,
      `SFX cue ${cue.kind} at ${cue.timeSec}s is out of composition bounds`,
    );
  }

  // Callout readability (muted comprehension): >= max(2.8s, totalWords / 3.2 + 1.0s)
  // including headline + optional subline words and enter/exit animation headroom.
  for (const c of t.callouts) {
    const act = t.acts[c.actId];
    assert(Boolean(act), `callout "${c.text}" references invalid actId ${c.actId}`);
    if (act) {
      assert(
        c.startSec >= act.startSec && c.endSec <= act.endSec,
        `callout "${c.text}" (${c.startSec}–${c.endSec}s) escapes Act ${act.id} (${act.startSec}–${act.endSec}s)`,
      );
    }
    const fullText = [c.text, c.subline].filter(Boolean).join(' ');
    const words = fullText.trim().split(/\s+/).length;
    const minDwell = Math.max(2.8, words / 3.2 + 1.0);
    const dwell = c.endSec - c.startSec;
    assert(
      dwell >= minDwell,
      `callout "${c.id}" ("${fullText}", ${words} words) shows for ${dwell.toFixed(2)}s, below readable minimum ${minDwell.toFixed(2)}s`,
    );
  }
}

// 2b. Verify every <CalloutBanner> in scenes consumes timeline.ts via calloutProps(...)
const scenesDir = resolve(VIDEO_ROOT, 'src/scenes');
for (const entry of readdirSync(scenesDir).filter((f) => f.endsWith('.tsx'))) {
  const file = join(scenesDir, entry);
  const src = readFileSync(file, 'utf8');
  for (const m of src.matchAll(/<CalloutBanner\b([\s\S]*?)\/>/g)) {
    const props = m[1];
    assert(
      /\{\.\.\.calloutProps\(['"][^'"]+['"]\)\}/.test(props),
      `${entry}: <CalloutBanner> must spread calloutProps('...') from timeline.ts`,
    );
    for (const forbiddenProp of ['headline=', 'subline=', 'startFrame=', 'endFrame=']) {
      assert(
        !props.includes(forbiddenProp),
        `${entry}: <CalloutBanner> overrides ${forbiddenProp} outside timeline.ts`,
      );
    }
  }
}

// 2c. Verify every public static let in Palette.swift is present in tokens.ts
const paletteSwiftPath = resolve(REPO_ROOT, 'app/Sources/AiTermUI/Palette.swift');
if (existsSync(paletteSwiftPath) && existsSync(TOKENS_TS)) {
  const paletteSwift = readFileSync(paletteSwiftPath, 'utf8');
  const tokensText = readFileSync(TOKENS_TS, 'utf8');
  const blockMatch = paletteSwift.match(/public enum Palette \{([\s\S]*?)\n\}/);
  assert(Boolean(blockMatch), 'failed to locate public enum Palette in Palette.swift');
  if (blockMatch) {
    for (const m of blockMatch[1].matchAll(/public static let (\w+)(?::\s*Color)?\s*=\s*([^\n]+)/g)) {
      if (m[2].trim().startsWith('Brand(')) continue;
      assert(
        tokensText.includes(`"${m[1]}":`),
        `tokens.ts missing Palette.swift token "${m[1]}" — run npm run sync-tokens`,
      );
    }
  }
}

// 3. Public-repo hygiene check (no internal company/client strings in video/src/)
function walk(dir) {
  const out = [];
  if (!existsSync(dir)) return out;
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    const st = statSync(full);
    if (st.isDirectory()) out.push(...walk(full));
    else if (/\.(ts|tsx|py|mjs)$/.test(entry)) out.push(full);
  }
  return out;
}

const forbidden = [/\.internal\b/i, /\.corp\b/i];
if (process.env.AITERM_FORBIDDEN_STRINGS) {
  for (const term of process.env.AITERM_FORBIDDEN_STRINGS.split(',').map((s) => s.trim()).filter(Boolean)) {
    const escaped = term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    forbidden.push(new RegExp(escaped, 'i'));
  }
}
for (const file of walk(resolve(VIDEO_ROOT, 'src'))) {
  const content = readFileSync(file, 'utf8');
  for (const pat of forbidden) {
    assert(!pat.test(content), `forbidden internal string (${pat}) found in ${file}`);
  }
}

if (errors.length > 0) {
  console.error('verify-timeline: FAILED');
  for (const e of errors) console.error(`  - ${e}`);
  process.exit(1);
}
console.log('verify-timeline: all checks passed');
