export const FPS = 60;
export const WIDTH = 1920;
export const HEIGHT = 1080;
export const BPM = 112;
export const BEAT_SECONDS = 60 / BPM;
export const FRAMES_PER_BEAT = BEAT_SECONDS * FPS; // 32.142857142857146 frames

export function beatToFrame(beat: number): number {
  return Math.round(beat * FRAMES_PER_BEAT);
}

/** Act 0 drop (Beat 9) and calm reveal (Beat 10, kick hit) — shared by Act0ChaosToCalm and audio/generate.py. */
export const DROP_BEAT = 9;
export const REVEAL_BEAT = 10;
export const DROP_FRAME = beatToFrame(DROP_BEAT); // 289 (4.817s)
export const REVEAL_FRAME = beatToFrame(REVEAL_BEAT); // 321 (5.350s)

export interface ActDefinition {
  id: number;
  slug: string;
  title: string;
  startBeat: number;
  endBeat: number;
  startFrame: number;
  durationFrames: number;
  startSec: number;
  endSec: number;
  stillOffsetsSec: number[];
}

/**
 * Every act starts and ends on an even 112 BPM beat (a kick-drum hit on beat 0 or 2 of a 4/4 bar)
 * so every major visual transition lands within <= 0.5 frame of the musical grid.
 */
const rawActs: Array<{
  id: number;
  slug: string;
  title: string;
  startBeat: number;
  endBeat: number;
  stillOffsetsSec: number[];
}> = [
  { id: 0, slug: 'chaos-to-calm', title: 'Chaos to Calm', startBeat: 0, endBeat: 26, stillOffsetsSec: [2.5, 4.85, 6.4, 9.5] },
  { id: 1, slug: 'workspace', title: 'Organise Your Workspace', startBeat: 26, endBeat: 52, stillOffsetsSec: [3.0, 8.0, 11.5] },
  { id: 2, slug: 'tasks-multi-agent', title: 'Isolated Tasks & Multi-Agent Power', startBeat: 52, endBeat: 94, stillOffsetsSec: [4.0, 6.3, 7.9, 9.8, 15.5, 20.0] },
  { id: 3, slug: 'attention-focus', title: 'Attention Without Noise', startBeat: 94, endBeat: 122, stillOffsetsSec: [4.5, 11.5, 13.6] },
  { id: 4, slug: 'reviews-archive', title: 'Reviews & Clean Lifecycle', startBeat: 122, endBeat: 148, stillOffsetsSec: [4.5, 7.75, 8.3, 10.6, 12.3] },
  { id: 5, slug: 'signals-operator', title: 'Signals, Operator & Oracle', startBeat: 148, endBeat: 214, stillOffsetsSec: [5.5, 8.6, 15.0, 18.6, 21.0, 23.0, 25.4, 31.0, 33.7] },
  { id: 6, slug: 'real-workdays', title: 'Built for Real Workdays', startBeat: 214, endBeat: 240, stillOffsetsSec: [4.5, 10.4, 12.4] },
  { id: 7, slug: 'outro', title: 'Outro', startBeat: 240, endBeat: 258, stillOffsetsSec: [3.0, 5.5] },
];

export const ACTS: readonly ActDefinition[] = rawActs.map((act) => {
  const startFrame = beatToFrame(act.startBeat);
  const endFrame = beatToFrame(act.endBeat);
  return {
    ...act,
    startFrame,
    durationFrames: endFrame - startFrame,
    startSec: Number((startFrame / FPS).toFixed(4)),
    endSec: Number((endFrame / FPS).toFixed(4)),
  };
});

export const TOTAL_BEATS = rawActs[rawActs.length - 1].endBeat; // 258 beats
export const TOTAL_FRAMES = beatToFrame(TOTAL_BEATS); // 8293 frames
export const TOTAL_SECONDS = Number((TOTAL_FRAMES / FPS).toFixed(4)); // 138.2167s

export interface CalloutCue {
  id: string;
  actId: number;
  text: string;
  subline?: string;
  startSec: number;
  endSec: number;
}

interface RawCallout {
  id: string;
  actId: number;
  text: string;
  subline?: string;
  startOffsetSec: number;
  endOffsetSec: number;
}

/**
 * Every kinetic headline, optional subline, and exact act-local duration.
 * Single source of truth consumed by scenes via calloutProps(id) and verified by
 * verify-timeline.mjs (including subline words + animation headroom) for muted comprehension.
 */
const rawCallouts = [
  // Act 0 (0..13.93s)
  { id: 'act0-chaos', actId: 0, text: 'Too many agents. Zero clarity.', startOffsetSec: 0.6, endOffsetSec: 4.4 },
  { id: 'act0-reveal', actId: 0, text: 'AiTerm — Keep your coding agents organised across projects.', startOffsetSec: 6.1, endOffsetSec: 13.3 },
  // Act 1 (0..13.92s)
  { id: 'act1-workspace', actId: 1, text: 'Every repo, folder, and Jira link in one calm sidebar.', startOffsetSec: 0.4, endOffsetSec: 4.6 },
  {
    id: 'act1-ssh',
    actId: 1,
    text: 'One-click SSH tunnels on your project heading.',
    subline: 'Background ssh -N via ~/.ssh/config.',
    startOffsetSec: 4.8,
    endOffsetSec: 9.6,
  },
  { id: 'act1-shells', actId: 1, text: 'Instant project shells with no worktree overhead.', startOffsetSec: 9.8, endOffsetSec: 13.5 },
  // Act 2 (0..22.50s)
  { id: 'act2-worktree', actId: 2, text: 'Every task gets its own branch and Git worktree.', startOffsetSec: 0.6, endOffsetSec: 6.2 },
  { id: 'act2-prompting', actId: 2, text: 'Slash skills, @file completions, and per-session hooks.', startOffsetSec: 6.5, endOffsetSec: 11.2 },
  { id: 'act2-multiagent', actId: 2, text: 'Stack Claude, Codex, Antigravity & PI in one workspace.', startOffsetSec: 11.8, endOffsetSec: 17.2 },
  {
    id: 'act2-helpers',
    actId: 2,
    text: 'Background helper tabs run reviewers silently.',
    subline: 'helper.openTab without stealing focus.',
    startOffsetSec: 17.4,
    endOffsetSec: 21.7,
  },
  // Act 3 (0..15.00s)
  { id: 'act3-status', actId: 3, text: 'Know what needs you at a glance.', startOffsetSec: 0.5, endOffsetSec: 5.4 },
  { id: 'act3-peek', actId: 3, text: 'Arrows peek without stealing focus. Return jumps in.', startOffsetSec: 5.8, endOffsetSec: 10.0 },
  { id: 'act3-focus', actId: 3, text: 'Focus View hides the noise. List View opens everything.', startOffsetSec: 10.4, endOffsetSec: 14.6 },
  // Act 4 (0..13.93s)
  { id: 'act4-reviews', actId: 4, text: 'Bring GitLab & GitHub reviews into your workspace.', startOffsetSec: 0.5, endOffsetSec: 6.4 },
  { id: 'act4-archive', actId: 4, text: 'Archive cleans the worktree. ⌘A finds and restores it anytime.', startOffsetSec: 6.8, endOffsetSec: 13.5 },
  // Act 5 (0..35.35s)
  { id: 'act5-signals', actId: 5, text: 'Signals turn Jira, GitLab, GitHub & schedules into tasks.', startOffsetSec: 0.4, endOffsetSec: 5.6 },
  {
    id: 'act5-polling',
    actId: 5,
    text: 'Describe in plain English. Zero model tokens while polling.',
    subline: 'Project or Operator signals.',
    startOffsetSec: 5.8,
    endOffsetSec: 11.0,
  },
  {
    id: 'act5-operator',
    actId: 5,
    text: 'Operator + Oracle choose the agent and track every exchange.',
    subline: 'Marches down, pulses up, amber questions.',
    startOffsetSec: 11.2,
    endOffsetSec: 17.4,
  },
  { id: 'act5-control', actId: 5, text: 'Stay in command: Operator chat, Pause, Take Over, and Approve Once.', startOffsetSec: 17.8, endOffsetSec: 26.0 },
  {
    id: 'act5-automerge',
    actId: 5,
    text: 'Opt-in auto-merge hands back to the worker before Done.',
    subline: 'Checks & Oracle approve, merge !87, post-merge turn, Done.',
    startOffsetSec: 26.4,
    endOffsetSec: 34.4,
  },
  // Act 6 (0..13.93s)
  { id: 'act6-telemetry', actId: 6, text: 'Live context, Mac health, and multi-agent usage resets.', startOffsetSec: 0.5, endOffsetSec: 6.2 },
  { id: 'act6-backpack', actId: 6, text: 'Close the lid with Backpack Mode. Quit anytime — iTerm2 keeps running.', startOffsetSec: 6.6, endOffsetSec: 13.5 },
  // Act 7 (0..9.65s)
  { id: 'act7-outro', actId: 7, text: 'AiTerm — Native macOS · Real iTerm2 · Open Source (GPL-3.0)', startOffsetSec: 1.0, endOffsetSec: 9.0 },
] as const satisfies readonly RawCallout[];

export type CalloutId = (typeof rawCallouts)[number]['id'];

export const CALLOUTS: readonly CalloutCue[] = rawCallouts.map((c) => {
  const act = ACTS[c.actId];
  return {
    id: c.id,
    actId: c.actId,
    text: c.text,
    ...('subline' in c && c.subline ? { subline: c.subline } : {}),
    startSec: Number((act.startSec + c.startOffsetSec).toFixed(4)),
    endSec: Number((act.startSec + c.endOffsetSec).toFixed(4)),
  };
});

export function calloutProps(id: CalloutId): {
  headline: string;
  subline?: string;
  startFrame: number;
  endFrame: number;
} {
  const cue: RawCallout | undefined = rawCallouts.find((c) => c.id === id);
  if (!cue) {
    throw new Error(`Unknown callout id: ${id}`);
  }
  return {
    headline: cue.text,
    ...(cue.subline ? { subline: cue.subline } : {}),
    startFrame: Math.round(cue.startOffsetSec * FPS),
    endFrame: Math.round(cue.endOffsetSec * FPS),
  };
}

export type SfxKind =
  | 'whoosh'
  | 'drop'
  | 'click'
  | 'keystroke'
  | 'ssh_connect'
  | 'sheet_open'
  | 'tab_pop'
  | 'amber_ping'
  | 'pulse_tick'
  | 'approve_chord'
  | 'archive_sweep'
  | 'lid_close'
  | 'outro_chime';

export interface SfxCue {
  timeSec: number;
  kind: SfxKind;
  gain?: number;
}

const rawSfxCues: Array<{ actId: number; offsetSec: number; kind: SfxKind; gain?: number }> = [
  // Act 0 — chaos alerts, Beat 9 drop (4.817s), Beat 10 calm sweep-in (5.350s)
  { actId: 0, offsetSec: 0.4, kind: 'keystroke', gain: 0.55 },
  { actId: 0, offsetSec: 0.97, kind: 'amber_ping', gain: 0.32 },
  { actId: 0, offsetSec: 1.87, kind: 'amber_ping', gain: 0.4 },
  { actId: 0, offsetSec: 2.77, kind: 'amber_ping', gain: 0.42 },
  { actId: 0, offsetSec: 3.57, kind: 'amber_ping', gain: 0.45 },
  { actId: 0, offsetSec: DROP_FRAME / FPS, kind: 'drop', gain: 0.9 },
  { actId: 0, offsetSec: REVEAL_FRAME / FPS, kind: 'whoosh', gain: 0.7 },
  // Act 1 — staging click → connected, db click, ⌘T shell
  { actId: 1, offsetSec: 0.1, kind: 'whoosh', gain: 0.5 },
  { actId: 1, offsetSec: 5.6, kind: 'click', gain: 0.65 },
  { actId: 1, offsetSec: 7.4, kind: 'ssh_connect', gain: 0.75 },
  { actId: 1, offsetSec: 8.9, kind: 'click', gain: 0.6 },
  { actId: 1, offsetSec: 9.96, kind: 'click', gain: 0.5 },
  { actId: 1, offsetSec: 10.4, kind: 'tab_pop', gain: 0.65 },
  // Act 2 — New Task sheet clicks, typing, Create Task, ⌘T agent tabs, helpers
  { actId: 2, offsetSec: 0.4, kind: 'sheet_open', gain: 0.7 },
  { actId: 2, offsetSec: 3.0, kind: 'click', gain: 0.6 },
  { actId: 2, offsetSec: 3.97, kind: 'click', gain: 0.5 },
  { actId: 2, offsetSec: 5.4, kind: 'click', gain: 0.6 },
  { actId: 2, offsetSec: 6.8, kind: 'keystroke', gain: 0.55 },
  { actId: 2, offsetSec: 7.9, kind: 'keystroke', gain: 0.5 },
  { actId: 2, offsetSec: 8.9, kind: 'keystroke', gain: 0.5 },
  { actId: 2, offsetSec: 9.8, kind: 'click', gain: 0.7 },
  { actId: 2, offsetSec: 10.4, kind: 'whoosh', gain: 0.6 },
  { actId: 2, offsetSec: 13.2, kind: 'tab_pop', gain: 0.75 },
  { actId: 2, offsetSec: 15.2, kind: 'tab_pop', gain: 0.7 },
  { actId: 2, offsetSec: 18.5, kind: 'pulse_tick', gain: 0.65 },
  // Act 3 — ↓ peeks, ↩ jump, ⌘F fold, ⌘L unfold
  { actId: 3, offsetSec: 0.2, kind: 'whoosh', gain: 0.55 },
  { actId: 3, offsetSec: 3.0, kind: 'amber_ping', gain: 0.6 },
  { actId: 3, offsetSec: 6.17, kind: 'click', gain: 0.55 },
  { actId: 3, offsetSec: 7.42, kind: 'click', gain: 0.55 },
  { actId: 3, offsetSec: 8.75, kind: 'click', gain: 0.5 },
  { actId: 3, offsetSec: 8.85, kind: 'tab_pop', gain: 0.6 },
  { actId: 3, offsetSec: 10.75, kind: 'whoosh', gain: 0.65 },
  { actId: 3, offsetSec: 13.17, kind: 'click', gain: 0.6 },
  // Act 4 — review sheet, badge states, menu Archive, ⌘A search, Restore
  { actId: 4, offsetSec: 0.2, kind: 'sheet_open', gain: 0.65 },
  { actId: 4, offsetSec: 2.97, kind: 'click', gain: 0.6 },
  { actId: 4, offsetSec: 4.83, kind: 'approve_chord', gain: 0.55 },
  { actId: 4, offsetSec: 5.92, kind: 'pulse_tick', gain: 0.6 },
  { actId: 4, offsetSec: 6.97, kind: 'click', gain: 0.55 },
  { actId: 4, offsetSec: 7.97, kind: 'click', gain: 0.6 },
  { actId: 4, offsetSec: 8.05, kind: 'archive_sweep', gain: 0.7 },
  { actId: 4, offsetSec: 9.27, kind: 'sheet_open', gain: 0.6 },
  { actId: 4, offsetSec: 9.73, kind: 'keystroke', gain: 0.5 },
  { actId: 4, offsetSec: 11.57, kind: 'click', gain: 0.65 },
  { actId: 4, offsetSec: 12.0, kind: 'tab_pop', gain: 0.7 },
  // Act 5 — Signals sheet, Operator status line, human controls, auto-merge
  { actId: 5, offsetSec: 0.4, kind: 'sheet_open', gain: 0.7 },
  { actId: 5, offsetSec: 3.3, kind: 'click', gain: 0.6 },
  { actId: 5, offsetSec: 3.97, kind: 'keystroke', gain: 0.6 },
  { actId: 5, offsetSec: 5.23, kind: 'pulse_tick', gain: 0.55 },
  { actId: 5, offsetSec: 7.2, kind: 'ssh_connect', gain: 0.6 },
  { actId: 5, offsetSec: 8.42, kind: 'click', gain: 0.6 },
  { actId: 5, offsetSec: 9.53, kind: 'click', gain: 0.65 },
  { actId: 5, offsetSec: 11.2, kind: 'whoosh', gain: 0.7 },
  { actId: 5, offsetSec: 12.67, kind: 'pulse_tick', gain: 0.7 },
  { actId: 5, offsetSec: 14.58, kind: 'amber_ping', gain: 0.65 },
  { actId: 5, offsetSec: 17.6, kind: 'click', gain: 0.65 },
  { actId: 5, offsetSec: 18.33, kind: 'keystroke', gain: 0.5 },
  { actId: 5, offsetSec: 20.17, kind: 'click', gain: 0.55 },
  { actId: 5, offsetSec: 20.83, kind: 'click', gain: 0.6 },
  { actId: 5, offsetSec: 21.5, kind: 'click', gain: 0.55 },
  { actId: 5, offsetSec: 22.0, kind: 'click', gain: 0.6 },
  { actId: 5, offsetSec: 22.23, kind: 'click', gain: 0.55 },
  { actId: 5, offsetSec: 23.2, kind: 'tab_pop', gain: 0.65 },
  { actId: 5, offsetSec: 23.77, kind: 'sheet_open', gain: 0.7 },
  { actId: 5, offsetSec: 25.2, kind: 'approve_chord', gain: 0.85 },
  { actId: 5, offsetSec: 27.5, kind: 'pulse_tick', gain: 0.45 },
  { actId: 5, offsetSec: 27.73, kind: 'pulse_tick', gain: 0.45 },
  { actId: 5, offsetSec: 27.97, kind: 'pulse_tick', gain: 0.45 },
  { actId: 5, offsetSec: 28.2, kind: 'pulse_tick', gain: 0.45 },
  { actId: 5, offsetSec: 28.83, kind: 'pulse_tick', gain: 0.6 },
  { actId: 5, offsetSec: 30.08, kind: 'ssh_connect', gain: 0.75 },
  { actId: 5, offsetSec: 32.92, kind: 'approve_chord', gain: 0.8 },
  // Act 6 — resets click, ⌘B Backpack Mode, lid close, ⌘Q safe quit
  { actId: 6, offsetSec: 0.2, kind: 'whoosh', gain: 0.55 },
  { actId: 6, offsetSec: 2.97, kind: 'click', gain: 0.65 },
  { actId: 6, offsetSec: 7.27, kind: 'ssh_connect', gain: 0.7 },
  { actId: 6, offsetSec: 9.45, kind: 'lid_close', gain: 0.75 },
  { actId: 6, offsetSec: 11.07, kind: 'click', gain: 0.6 },
  { actId: 6, offsetSec: 11.2, kind: 'archive_sweep', gain: 0.45 },
  // Act 7
  { actId: 7, offsetSec: 0.2, kind: 'whoosh', gain: 0.65 },
  { actId: 7, offsetSec: 4.0, kind: 'outro_chime', gain: 0.85 },
];

export const SFX_CUES: readonly SfxCue[] = rawSfxCues.map((cue) => ({
  timeSec: Number((ACTS[cue.actId].startSec + cue.offsetSec).toFixed(4)),
  kind: cue.kind,
  gain: cue.gain,
}));
