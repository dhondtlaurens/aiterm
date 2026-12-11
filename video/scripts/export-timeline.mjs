#!/usr/bin/env node
/**
 * Exports video/src/timeline.ts as build/video/timeline.json so video/audio/generate.py
 * and scripts/render-video.sh consume the exact same act frames and SFX cues as Remotion.
 */
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import ts from 'typescript';
import { readFileSync } from 'node:fs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const VIDEO_ROOT = resolve(__dirname, '..');
const REPO_ROOT = resolve(VIDEO_ROOT, '..');
const TIMELINE_TS = resolve(VIDEO_ROOT, 'src/timeline.ts');
const OUT_JSON = resolve(REPO_ROOT, 'build/video/timeline.json');

const src = readFileSync(TIMELINE_TS, 'utf8');
const transpiled = ts.transpileModule(src, {
  compilerOptions: {
    module: ts.ModuleKind.ESNext,
    target: ts.ScriptTarget.ES2022,
  },
}).outputText;

const dataUrl = `data:text/javascript;base64,${Buffer.from(transpiled, 'utf8').toString('base64')}`;
const mod = await import(dataUrl);

const payload = {
  fps: mod.FPS,
  width: mod.WIDTH,
  height: mod.HEIGHT,
  bpm: mod.BPM,
  framesPerBeat: mod.FRAMES_PER_BEAT,
  dropBeat: mod.DROP_BEAT,
  dropSec: Number((mod.DROP_FRAME / mod.FPS).toFixed(4)),
  revealBeat: mod.REVEAL_BEAT,
  revealSec: Number((mod.REVEAL_FRAME / mod.FPS).toFixed(4)),
  totalBeats: mod.TOTAL_BEATS,
  totalSeconds: mod.TOTAL_SECONDS,
  totalFrames: mod.TOTAL_FRAMES,
  acts: mod.ACTS,
  callouts: mod.CALLOUTS,
  sfxCues: mod.SFX_CUES,
};

mkdirSync(dirname(OUT_JSON), { recursive: true });
writeFileSync(OUT_JSON, JSON.stringify(payload, null, 2) + '\n', 'utf8');
console.log(
  `export-timeline: wrote ${OUT_JSON} (${payload.acts.length} acts, ${payload.totalFrames} frames, ${payload.sfxCues.length} SFX cues)`,
);
