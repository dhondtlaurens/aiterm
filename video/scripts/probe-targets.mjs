#!/usr/bin/env node
/**
 * Dev aid for cursor choreography: renders the given absolute frames with the CameraStage target
 * probe enabled and prints every [data-target] centre in camera-layer coordinates.
 *
 *   node scripts/probe-targets.mjs 1176 1300 [--filter ssh-]
 */
import { bundle } from '@remotion/bundler';
import { renderStill, selectComposition } from '@remotion/renderer';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const args = process.argv.slice(2);
const fi = args.indexOf('--filter');
const filter = fi >= 0 ? args[fi + 1] : null;
const frames = args.filter((a, i) => /^\d+$/.test(a) && (fi < 0 || i !== fi + 1)).map(Number);

const root = resolve(fileURLToPath(import.meta.url), '../..');
const serveUrl = await bundle({ entryPoint: join(root, 'src/index.ts') });
const inputProps = { probe: true };
const composition = await selectComposition({ serveUrl, id: 'AiTermShowcase', inputProps });
const out = mkdtempSync(join(tmpdir(), 'probe-'));

for (const frame of frames) {
  let found = false;
  await renderStill({
    serveUrl,
    composition,
    frame,
    inputProps,
    output: join(out, `${frame}.png`),
    onBrowserLog: (log) => {
      const m = /^PROBE (\d+) (.*)$/.exec(log.text);
      if (!m || found) return;
      found = true;
      const data = JSON.parse(m[2]);
      console.log(`# frame ${frame} (act-relative ${m[1]})`);
      for (const [k, v] of Object.entries(data)) {
        if (filter && !filter.split(',').some((f) => k.includes(f))) continue;
        console.log(`  ${k.padEnd(28)} x=${v[0]} y=${v[1]} w=${v[2]} h=${v[3]}`);
      }
    },
  });
}
