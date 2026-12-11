import React from 'react';
import { Easing, interpolate, spring } from 'remotion';
import { FPS } from './timeline';

/**
 * Shared, deterministic motion helpers used by every act. All functions are pure functions of
 * the (sequence-relative) frame so any frame renders identically in parallel.
 */

/** Absolute composition frame at which the current act's Sequence starts (beat-locked effects). */
export const ActStartContext = React.createContext(0);

export const clamp01 = (v: number) => Math.max(0, Math.min(1, v));

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

/** 0→1 eased ramp between two frames. */
export const ramp = (
  frame: number,
  from: number,
  to: number,
  easing: (t: number) => number = Easing.inOut(Easing.cubic),
) => interpolate(frame, [from, to], [0, 1], { ...CLAMP, easing });

/** Spring starting at `start` (0 before). */
export const springAt = (
  frame: number,
  start: number,
  config: { damping?: number; stiffness?: number; mass?: number } = { damping: 18, stiffness: 170 },
) => spring({ frame: frame - start, fps: FPS, config });

/** In/out window: springs in at `start`, eases out over `outFrames` before `end`. */
export const windowed = (frame: number, start: number, end: number, outFrames = 14) =>
  Math.min(
    springAt(frame, start, { damping: 20, stiffness: 190 }),
    interpolate(frame, [end - outFrames, end], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) }),
  );

/** Deterministic pseudo-random in [0, 1). */
export const hash = (n: number) => {
  const x = Math.sin(n * 127.1 + 311.7) * 43758.5453;
  return x - Math.floor(x);
};

/** Tactile press amount (0..1) peaking exactly on a click frame. */
export const pressAmount = (frame: number, clickFrame: number) => {
  if (frame < clickFrame - 4 || frame > clickFrame + 12) return 0;
  if (frame <= clickFrame) return interpolate(frame, [clickFrame - 4, clickFrame], [0, 1], CLAMP);
  return interpolate(frame, [clickFrame, clickFrame + 12], [1, 0], { ...CLAMP, easing: Easing.out(Easing.cubic) });
};

/** One-shot pulse 0→1 progress for `duration` frames after `start` (undefined outside). */
export const pulseProgress = (frame: number, start: number, duration = 36) =>
  frame >= start && frame <= start + duration ? (frame - start) / duration : undefined;

/** Per-character schedule with human jitter and pauses after spaces/punctuation. */
const typeSchedule = (text: string, start: number, framesPerChar: number, seed: number) => {
  const times: number[] = [];
  let t = start;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    const prev = i > 0 ? text[i - 1] : '';
    let d = framesPerChar * (0.55 + hash(seed * 97 + i * 13) * 0.9);
    if (prev === ' ') d += framesPerChar * 0.5;
    if (prev === '.' || prev === ',' || prev === ':') d += framesPerChar * 1.2;
    t += d;
    times.push(t);
    void ch;
  }
  return times;
};

/** Text typed character-by-character from `start`. */
export const typeOn = (text: string, frame: number, start: number, framesPerChar = 3, seed = 1) => {
  const times = typeSchedule(text, start, framesPerChar, seed);
  let count = 0;
  while (count < times.length && frame >= times[count]) count++;
  return text.slice(0, count);
};

/** Frame at which `typeOn` finishes. */
export const typeOnEnd = (text: string, start: number, framesPerChar = 3, seed = 1) => {
  const times = typeSchedule(text, start, framesPerChar, seed);
  return times.length > 0 ? times[times.length - 1] : start;
};

/** Smoothly counting integer (tabular numbers). */
export const countUp = (frame: number, from: number, to: number, start: number, end: number) =>
  Math.round(interpolate(frame, [start, end], [from, to], { ...CLAMP, easing: Easing.out(Easing.cubic) }));

const SCRAMBLE = '▖▗▘▙▚▛▜▝▞▟░▒abcdefghijklmnopqrstuvwxyz0123456789·/+=';

/**
 * AiTerm DecodeWordsView-style morph: the previous caption scrambles and resolves left to right
 * into the new caption over ~26 frames.
 */
export const decodeText = (prev: string, next: string, frame: number, since: number, duration = 26) => {
  const t = frame - since;
  if (t >= duration || prev === next) return next;
  if (t < 0) return prev;
  const len = Math.max(prev.length, next.length);
  let out = '';
  for (let i = 0; i < len; i++) {
    const resolveAt = (i / Math.max(1, len)) * duration * 0.85 + 3;
    const scrambleAt = (i / Math.max(1, len)) * duration * 0.35;
    if (t >= resolveAt) {
      out += next[i] ?? '';
    } else if (t >= scrambleAt) {
      const target = next[i] ?? prev[i] ?? ' ';
      out += target === ' ' ? ' ' : SCRAMBLE[Math.floor(hash(i * 31 + Math.floor(t / 2) * 7) * SCRAMBLE.length)];
    } else {
      out += prev[i] ?? '';
    }
  }
  return out.replace(/\s+$/, '');
};

/** Picks the active caption from a frame-keyed list and returns its decoded text. */
export const decodeTimeline = (frame: number, entries: Array<{ from: number; text: string }>) => {
  let idx = 0;
  for (let i = 0; i < entries.length; i++) if (frame >= entries[i].from) idx = i;
  const cur = entries[idx];
  const prev = idx > 0 ? entries[idx - 1].text : cur.text;
  return decodeText(prev, cur.text, frame, cur.from);
};
