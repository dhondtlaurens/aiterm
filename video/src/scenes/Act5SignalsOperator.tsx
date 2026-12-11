import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { Cursor } from '../components/Cursor';
import { DecisionPanel } from '../components/DecisionPanel';
import { SignalCard } from '../components/FloatingCards';
import { ITermWindow, streamLines, TerminalLine } from '../components/ITermWindow';
import { KeyStrokeHud } from '../components/Kbd';
import { Sidebar, SidebarGroup } from '../components/Sidebar';
import { StatusKind, StatusMark } from '../components/StatusMark';
import { StatusLineStretch } from '../components/StatusLine';
import { FieldBox, SegmentedTrack, SteppedSheet } from '../components/SteppedSheet';
import { CalloutBanner } from '../components/TitleOverlay';
import { ProviderGlyph, VendorMark } from '../components/VendorMark';
import { Brand, FontFamily, Palette, Radius, Typography } from '../design/tokens';
import { decodeTimeline, pressAmount, pulseProgress, springAt, typeOn } from '../motion';
import { ACTS, calloutProps } from '../timeline';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

// Camera-layer coordinates of click targets (measured with the CameraStage target probe).
const P = {
  writeJql: { x: 1223, y: 515 },
  continue: { x: 1196, y: 817 },
  mergeToggle: { x: 686, y: 606 },
  create: { x: 1182, y: 817 },
  web221Disc: { x: 349, y: 407 },
  operatorRow: { x: 470, y: 263 },
  operatorHeading: { x: 350, y: 226 },
  ml412Row: { x: 470, y: 355 },
  approve: { x: 1156, y: 810 },
};
// Sidebar-list → camera-layer mapping for menus placed in the sidebar overlay.
const LIST_ORIGIN = { x: 318.5, y: 208.3 };
const toList = (p: { x: number; y: number }) => ({ left: (p.x - LIST_ORIGIN.x) / 0.88, top: (p.y - LIST_ORIGIN.y) / 0.88 });
const MENU_ITEM_H = 26;

const JQL = 'project = ACME AND assignee = currentUser() AND labels = "autonomous"';
const CHAT_REPLY = 'Use 60s on staging and 300s on production. Keep branch guard active.';

const Menu: React.FC<{
  at: { left: number; top: number };
  items: Array<{ label: string; hint?: string; muted?: boolean }>;
  hover: number;
  flashFrame: number;
  frame: number;
  appear: number;
  width?: number;
}> = ({ at, items, hover, flashFrame, frame, appear, width = 210 }) => (
  <div
    style={{
      position: 'absolute',
      left: at.left,
      top: at.top,
      width,
      backgroundColor: Palette.menu,
      border: `1px solid ${Palette.borderStrong}`,
      borderRadius: Radius.panel,
      padding: 5,
      boxShadow: '0 20px 50px rgba(0,0,0,0.72), inset 0 1px 0 rgba(255,255,255,0.08)',
      zIndex: 35,
      fontSize: Typography.body.size,
      fontFamily: FontFamily.system,
      opacity: Math.min(1, appear * 1.5),
      transform: `scale(${(0.92 + 0.08 * appear).toFixed(3)})`,
      transformOrigin: 'top left',
    }}
  >
    {items.map((it, idx) => {
      const active = idx === hover;
      const flash = active && frame >= flashFrame && frame < flashFrame + 6 && Math.floor((frame - flashFrame) / 2) % 2 === 1;
      return (
        <div
          key={it.label}
          data-target={`menu-${it.label}`}
          style={{
            height: MENU_ITEM_H,
            boxSizing: 'border-box',
            padding: '5px 10px',
            borderRadius: Radius.chip,
            display: 'flex',
            justifyContent: 'space-between',
            backgroundColor: active && !flash ? Palette.accent : 'transparent',
            color: active ? Palette.onAccent : it.muted ? Palette.muted : Palette.text,
            fontWeight: active ? 600 : 450,
          }}
        >
          <span>{it.label}</span>
          {it.hint && <span style={{ opacity: 0.7, fontSize: 11.5 }}>{it.hint}</span>}
        </div>
      );
    })}
  </div>
);

export const Act5SignalsOperator: React.FC = () => {
  const frame = useCurrentFrame();

  // Act 5 = 35s (2100 frames: 79s..114s)
  // Beat 1 (0..615f): ⌘S New Operator signal — cursor clicks Write JQL (spinner → streamed JQL → match cascade),
  //                   Continue, opts into "Merge it when it's ready", Create Signal
  // Beat 2 (620..1060f): Operator section, decoding caption, Oracle routing, animated Status Line + Signal Card hover
  // Beat 3 (1056..1610f): Human control: Operator chat · Pause/Resume Operator · Take Over · ⇧⌘D Approve Once
  // Beat 4 (1595..2100f): Opt-in auto-merge: host readiness + Oracle → AiTerm merges !87 → worker carry-on → Done

  const exit = interpolate(frame, [ACTS[5].durationFrames - 35, ACTS[5].durationFrames], [1, 0], CLAMP);

  // ---- Beat 1: New Signal Sheet
  const WRITE_CLICK = 198;
  const JQL_START = 238;
  const CONTINUE_CLICK = 432;
  const TOGGLE_CLICK = 505;
  const CREATE_CLICK = 572;
  const showSignalSheet = frame < 615;
  const signalSheetIn = springAt(frame, 12, { damping: 18, stiffness: 150 });
  const signalSheetOut = interpolate(frame, [590, 615], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) });
  const signalStep = frame < CONTINUE_CLICK + 4 ? 1 : 4; // Starts when → Done when
  const stepIn = springAt(frame, signalStep === 1 ? 24 : CONTINUE_CLICK + 4, { damping: 20, stiffness: 170 });
  const jqlWriting = frame >= WRITE_CLICK && frame < JQL_START;
  const jqlTyped = typeOn(JQL, frame, JQL_START, 0.85, 11);
  const jqlDone = jqlTyped.length === JQL.length;
  const matchesAt = JQL_START + 76;
  const mergeOptInChecked = frame >= TOGGLE_CLICK + 2;
  const togglePop = springAt(frame, TOGGLE_CLICK + 2, { damping: 10, stiffness: 260 });

  // ---- Beat 2: Status line choreography
  const lineMode: StatusLineStretch['mode'] =
    frame < 760 ? 'exchangeDown' : frame < 875 ? 'wakeUp' : frame < 1090 ? 'question' : 'exchangeDown';
  const SIGNAL_HOVER = 862;
  const showSignalCard = frame >= SIGNAL_HOVER && frame < 1045;
  const signalCardIn = springAt(frame, SIGNAL_HOVER, { damping: 18, stiffness: 210 }) * interpolate(frame, [1030, 1045], [1, 0], CLAMP);

  // ---- Beat 3: Human controls
  const ROW_CLICK = 1056;
  const showOperatorChat = frame >= ROW_CLICK + 4 && frame < 1215;
  const PAUSE_MENU = 1210;
  const PAUSE_CLICK = 1250;
  const RESUME_MENU = 1290;
  const RESUME_CLICK = 1320;
  const showPauseMenu = frame >= PAUSE_MENU + 2 && frame < PAUSE_CLICK + 8;
  const showResumeMenu = frame >= RESUME_MENU + 2 && frame < RESUME_CLICK + 8;
  const isPaused = frame >= PAUSE_CLICK + 4 && frame < RESUME_CLICK + 4;
  const TAKE_MENU = 1334;
  const TAKE_CLICK = 1392;
  const showTakeOverMenu = frame >= TAKE_MENU + 2 && frame < TAKE_CLICK + 8;
  const takenOver = frame >= TAKE_CLICK + 4;
  const D_KEY = 1426;
  const showDecisionPanel = frame >= D_KEY + 4 && frame < 1610;
  const decisionIn = springAt(frame, D_KEY + 4, { damping: 18, stiffness: 155 });
  const decisionOut = interpolate(frame, [1585, 1610], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) });
  const APPROVE_CLICK = 1512;
  const APPROVED_AT = APPROVE_CLICK + 4;
  const decisionApproved = frame >= APPROVED_AT;

  // ---- Beat 4: Opt-in Auto-Merge → Worker Carry-On → Done
  const CHECKS_AT = [1650, 1664, 1678, 1692];
  const hostChecksReady = frame >= CHECKS_AT[3];
  const ORACLE_AT = 1730;
  const oracleMergeYes = frame >= ORACLE_AT;
  const MERGED_AT = 1805;
  const aitermMerged = frame >= MERGED_AT;
  const CARRY_AT = 1875;
  const workerCarryOn = frame >= CARRY_AT;
  const DONE_AT = 1975;
  const stageDone = frame >= DONE_AT;

  // Gentle camera focus during Beat 2 status line
  const statusZoom = interpolate(frame, [660, 720, 1020, 1062], [0, 1, 1, 0], {
    ...CLAMP,
    easing: Easing.inOut(Easing.cubic),
  });
  const camScale = interpolate(statusZoom, [0, 1], [1.0, 1.32]);
  const camTx = interpolate(statusZoom, [0, 1], [0, 290]);
  const camTy = interpolate(statusZoom, [0, 1], [54, 48]);

  const operatorCaption = decodeTimeline(frame, [
    { from: 0, text: 'Choosing agent · Codex (17% wk) · Oracle agreed' },
    { from: 740, text: 'Answering worker on ML-412 via Oracle' },
    { from: 875, text: 'Worker question on WEB-221 awaits your input' },
    { from: 1180, text: 'Answer delivered · WEB-221 worker resuming' },
    { from: PAUSE_CLICK + 4, text: 'Paused · workers finish current turn & wait' },
    { from: RESUME_CLICK + 4, text: 'Resumed · running 2 tasks' },
    { from: TAKE_CLICK + 4, text: 'ML-412 handed over to Projects' },
    { from: 1460, text: 'Waiting to merge !87 · checks & Oracle' },
    { from: MERGED_AT, text: 'AiTerm merged !87 · worker carrying on' },
    { from: DONE_AT, text: 'Done trigger matched · closeout complete' },
  ]);

  const mlPresence = takenOver ? 1 - springAt(frame, TAKE_CLICK + 4, { damping: 22, stiffness: 150 }) : 1;
  const mrPulse = pulseProgress(frame, MERGED_AT, 40) ?? pulseProgress(frame, CHECKS_AT[3], 40);

  const web221Status: StatusKind = stageDone
    ? 'finished'
    : isPaused
      ? 'paused'
      : frame >= 875 && frame < 1090
        ? 'needsInput'
        : 'working';

  const operatorGroups: SidebarGroup[] = [
    {
      divider: 'Work',
      project: { id: 'op-acme', name: 'acme', provider: 'gitlab', jiraKey: 'ACME', inOperator: true },
      tasks: [
        {
          id: 'op-ml412',
          title: 'Quantize the ranking model to int8',
          agents: ['codex'],
          status: isPaused ? 'paused' : 'working',
          signalDisc: true,
          ticketKey: 'ML-412',
          diff: { added: 96, removed: 31 },
          branch: 'feat/ml-412-int8',
          selected: showTakeOverMenu,
          presence: mlPresence,
          press: pressAmount(frame, TAKE_MENU),
        },
        {
          id: 'op-web221',
          title: 'Release new marketing website',
          agents: ['claude'],
          status: web221Status,
          signalDisc: true,
          ticketKey: 'WEB-221',
          ticketDone: stageDone,
          mrBadge: {
            host: 'gitlab',
            label: '!87',
            state: aitermMerged ? 'merged' : hostChecksReady ? 'approved' : 'approvedOpenThreads',
            threads: hostChecksReady ? '3/3' : '2/3',
            pulse: mrPulse,
          },
          branch: 'release/marketing-site',
          selected: frame >= 1610,
          highlight: showSignalCard ? signalCardIn * 0.6 : 0,
          markPulse:
            frame >= DONE_AT && frame < DONE_AT + 44
              ? { progress: (frame - DONE_AT) / 44, color: Palette.green }
              : frame >= 875 && frame < 911
                ? { progress: (frame - 875) / 36, color: Palette.amber }
                : undefined,
        },
      ],
    },
  ];

  // Exact vertical segments stopping Space.base (8 pt) above and below each mark's centre
  // (op-main y=26.5, op-ml412 y=131.5, op-web221 y=131.5 + 53 * mlPresence).
  const activeMode: StatusLineStretch['mode'] = isPaused ? 'rest' : lineMode;
  const statusLineStretches: StatusLineStretch[] =
    mlPresence > 0.5
      ? [
          { yStart: 34.5, yEnd: 123.5, mode: activeMode },
          { yStart: 139.5, yEnd: 123.5 + 53 * mlPresence, mode: activeMode },
        ]
      : [{ yStart: 34.5, yEnd: 123.5 + 53 * mlPresence, mode: activeMode }];

  const pauseMenuAt = toList({ x: P.operatorHeading.x + 2, y: P.operatorHeading.y + 10 });
  const takeMenuAt = toList({ x: P.ml412Row.x + 2, y: P.ml412Row.y + 2 });

  const sidebarOverlay = (
    <>
      {showSignalCard && (
        <SignalCard
          signals={[{ name: 'Autonomous Jira queue', when: '12m ago', latest: true }]}
          currentAction={frame < 950 ? 'Operator answering worker via Oracle' : 'Awaiting human reply in Operator chat'}
          status={frame < 950 ? 'working' : 'needsInput'}
          style={{
            position: 'absolute',
            left: toList(P.web221Disc).left - 6,
            top: toList(P.web221Disc).top + 24,
            zIndex: 30,
            opacity: signalCardIn,
            transform: `translateY(${((1 - signalCardIn) * -8).toFixed(2)}px) scale(${(0.94 + 0.06 * signalCardIn).toFixed(3)})`,
            transformOrigin: 'top left',
          }}
        />
      )}
      {showPauseMenu && (
        <Menu
          at={pauseMenuAt}
          items={[{ label: 'Pause Operator' }, { label: 'Review Decisions…', hint: '⇧⌘D' }]}
          hover={frame >= 1236 ? 0 : -1}
          flashFrame={PAUSE_CLICK}
          frame={frame}
          appear={springAt(frame, PAUSE_MENU + 2, { damping: 20, stiffness: 260 }) * interpolate(frame, [PAUSE_CLICK + 2, PAUSE_CLICK + 8], [1, 0], CLAMP)}
        />
      )}
      {showResumeMenu && (
        <Menu
          at={pauseMenuAt}
          items={[{ label: 'Resume Operator' }, { label: 'Review Decisions…', hint: '⇧⌘D' }]}
          hover={frame >= 1304 ? 0 : -1}
          flashFrame={RESUME_CLICK}
          frame={frame}
          appear={springAt(frame, RESUME_MENU + 2, { damping: 20, stiffness: 260 }) * interpolate(frame, [RESUME_CLICK + 2, RESUME_CLICK + 8], [1, 0], CLAMP)}
        />
      )}
      {showTakeOverMenu && (
        <Menu
          at={takeMenuAt}
          items={[{ label: 'Take Over', hint: 'Move to Projects' }, { label: 'Open in iTerm2' }, { label: 'Archive', muted: true }]}
          hover={frame >= 1362 ? 0 : -1}
          flashFrame={TAKE_CLICK}
          frame={frame}
          width={232}
          appear={springAt(frame, TAKE_MENU + 2, { damping: 20, stiffness: 260 }) * interpolate(frame, [TAKE_CLICK + 2, TAKE_CLICK + 8], [1, 0], CLAMP)}
        />
      )}
    </>
  );

  // ---- Cursor choreography
  const menuItem = (p: { x: number; y: number }, idx: number, dx = 40) => ({
    x: p.x + dx,
    y: p.y + (5 + MENU_ITEM_H * idx + MENU_ITEM_H / 2) * 0.88 + 2,
  });
  const pauseItem = menuItem({ x: P.operatorHeading.x + 2, y: P.operatorHeading.y + 10 }, 0);
  const takeItem = menuItem({ x: P.ml412Row.x + 2, y: P.ml412Row.y + 2 }, 0);
  const cursorKeys = [
    { f: 156, x: P.writeJql.x + 150, y: P.writeJql.y + 140 },
    { f: WRITE_CLICK - 8, x: P.writeJql.x, y: P.writeJql.y },
    { f: WRITE_CLICK, x: P.writeJql.x, y: P.writeJql.y, click: true },
    { f: 260, x: P.writeJql.x + 40, y: P.writeJql.y + 70 },
    { f: 380, x: P.continue.x + 120, y: P.continue.y + 40 },
    { f: CONTINUE_CLICK - 8, x: P.continue.x, y: P.continue.y },
    { f: CONTINUE_CLICK, x: P.continue.x, y: P.continue.y, click: true },
    { f: TOGGLE_CLICK - 10, x: P.mergeToggle.x, y: P.mergeToggle.y },
    { f: TOGGLE_CLICK, x: P.mergeToggle.x, y: P.mergeToggle.y, click: true },
    { f: CREATE_CLICK - 10, x: P.create.x, y: P.create.y },
    { f: CREATE_CLICK, x: P.create.x, y: P.create.y, click: true },
    { f: 640, x: P.create.x + 80, y: P.create.y + 120 },
    // Beat 2: hover the corner signals disc to pop the Signal Card
    { f: 800, x: P.web221Disc.x + 160, y: P.web221Disc.y + 220 },
    { f: SIGNAL_HOVER - 4, x: P.web221Disc.x, y: P.web221Disc.y },
    { f: 1030, x: P.web221Disc.x + 2, y: P.web221Disc.y + 1 },
    // Beat 3: Operator chat
    { f: ROW_CLICK - 12, x: P.operatorRow.x, y: P.operatorRow.y },
    { f: ROW_CLICK, x: P.operatorRow.x, y: P.operatorRow.y, click: true },
    { f: 1150, x: P.operatorRow.x + 110, y: P.operatorRow.y + 230 },
    // Pause Operator
    { f: PAUSE_MENU - 10, x: P.operatorHeading.x, y: P.operatorHeading.y },
    { f: PAUSE_MENU, x: P.operatorHeading.x, y: P.operatorHeading.y, click: true, right: true },
    { f: 1236, x: pauseItem.x, y: pauseItem.y },
    { f: PAUSE_CLICK, x: pauseItem.x + 2, y: pauseItem.y, click: true },
    // Resume Operator
    { f: RESUME_MENU - 12, x: P.operatorHeading.x, y: P.operatorHeading.y },
    { f: RESUME_MENU, x: P.operatorHeading.x, y: P.operatorHeading.y, click: true, right: true },
    { f: 1304, x: pauseItem.x, y: pauseItem.y },
    { f: RESUME_CLICK, x: pauseItem.x + 2, y: pauseItem.y, click: true },
    // Take Over
    { f: TAKE_MENU - 10, x: P.ml412Row.x, y: P.ml412Row.y },
    { f: TAKE_MENU, x: P.ml412Row.x, y: P.ml412Row.y, click: true, right: true },
    { f: 1362, x: takeItem.x, y: takeItem.y },
    { f: TAKE_CLICK, x: takeItem.x + 4, y: takeItem.y, click: true },
    // ⇧⌘D → Approve Once
    { f: 1470, x: P.approve.x + 160, y: P.approve.y + 120 },
    { f: APPROVE_CLICK - 10, x: P.approve.x, y: P.approve.y },
    { f: APPROVE_CLICK, x: P.approve.x, y: P.approve.y, click: true, tint: Palette.green },
    { f: 1570, x: P.approve.x + 100, y: P.approve.y + 160 },
  ];

  // ---- Right terminal content across Beats 2, 3, and 4
  const termTitle = showOperatorChat
    ? 'Operator Chat (Claude Code)'
    : takenOver && frame < 1460
      ? 'Projects · feat/ml-412-int8 (Taken Over)'
      : 'release/marketing-site · Signal Worker';

  const chatTyped = typeOn(CHAT_REPLY, frame, 1100, 1.0, 21);
  const chatDone = chatTyped.length === CHAT_REPLY.length;
  const check = (at: number, label: string): TerminalLine => ({
    text: `  ${frame >= at ? '✓' : '◌'} ${label}`,
    color: frame >= at ? Palette.green : Palette.muted,
    appear: frame >= at ? Math.min(1, 0.5 + (frame - at) / 10) : 1,
    glow: frame >= at && frame < at + 24 ? 'rgba(48, 209, 88, 0.3)' : undefined,
    glowAmount: frame >= at ? 1 - (frame - at) / 24 : 0,
  });

  const termLines: TerminalLine[] = showOperatorChat
    ? [
        ...streamLines(
          [
            { text: '✳ Operator Chat  ·  Steering 2 active tasks across acme', color: Brand.claude.hex, bold: true },
            { text: '' },
            { text: '● Worker (WEB-221) asked: Should staging use CDN cache TTL 60s or 300s?', color: Palette.amber },
            { text: '  Oracle had no standing preference → escalated to you in Operator chat.', color: Palette.muted },
            { text: '' },
          ],
          frame,
          ROW_CLICK + 6,
          4,
          2,
        ),
        ...(frame >= 1100
          ? [{ text: `> ${chatTyped}`, bg: 'rgba(255,255,255,0.09)', caret: !chatDone }]
          : []),
        ...(frame >= 1180
          ? [{ text: '● Delivered answer to WEB-221 worker — resuming turn cleanly.', color: Palette.green, bold: true, appear: Math.min(1, (frame - 1180) / 8) }]
          : []),
      ]
    : frame >= 1595
      ? [
          { text: '✳ Signal Worker  ·  WEB-221 (!87)  ·  Branch publishing guard active', color: Brand.claude.hex },
          { text: '' },
          { text: '● Opt-in "Merge it when it’s ready" evaluation (independent of the Done query):', color: Palette.text, bold: true },
          check(CHECKS_AT[0], 'Approvals granted on !87'),
          check(CHECKS_AT[1], '412/412 pipeline checks green'),
          check(CHECKS_AT[2], '3/3 review threads resolved'),
          check(CHECKS_AT[3], 'Head 9c4e1b2 pushed & unchanged'),
          check(ORACLE_AT, 'Oracle review: explicit merge approval granted'),
          ...(aitermMerged
            ? [
                { text: '' },
                {
                  text: '⑂ AiTerm merged !87 at 9c4e1b2; carry on.',
                  bg: 'rgba(48, 209, 88, 0.14)',
                  color: Palette.green,
                  bold: true,
                  appear: Math.min(1, (frame - MERGED_AT) / 8),
                  glow: 'rgba(48, 209, 88, 0.45)',
                  glowAmount: Math.max(0.18, 1 - (frame - MERGED_AT) / 50),
                },
              ]
            : []),
          ...(workerCarryOn
            ? streamLines(
                [{ text: '● Worker post-merge turn: verified production smoke checks & posted release summary.', color: Palette.text }],
                frame,
                CARRY_AT,
                1.6,
              )
            : []),
          ...(stageDone
            ? [
                { text: '' },
                {
                  text: '✓ Done trigger matched (state:merged) after worker turn — task settled green.',
                  color: Palette.green,
                  bold: true,
                  appear: Math.min(1, (frame - DONE_AT) / 8),
                },
              ]
            : []),
        ]
      : [
          { text: '✳ Operator  ·  Oracle-assisted autonomous execution', color: Brand.claude.hex },
          { text: '' },
          { text: '● Agent routing (permitted: Claude Opus, Codex Astra, Antigravity):', color: Palette.text, bold: true },
          { text: '  · Claude weekly usage at 81% (>80% threshold) → Operator proposes Codex (17% wk)', color: Palette.muted },
          { text: '  · Oracle review: Agreed — Codex selected and logged to task journal.', color: Palette.green },
          { text: '' },
          { text: '● Worker guard active:', color: Palette.text, bold: true },
          { text: '  · Blocks force-push, default-branch push, --no-verify, and direct host merges.', color: Palette.muted },
          ...(isPaused
            ? [
                { text: '' },
                { text: '● Operator paused — workers finish their current turn and wait; project signals keep running.', color: Palette.amber, bold: true, appear: Math.min(1, (frame - PAUSE_CLICK) / 8) },
              ]
            : []),
          ...(takenOver
            ? [
                { text: '' },
                { text: '● Take Over: ML-412 moved back under Projects — worktree, branch & chat intact.', color: Palette.accent, bold: true, appear: Math.min(1, (frame - TAKE_CLICK) / 8) },
              ]
            : []),
        ];

  const sheetDim = Math.max(
    showSignalSheet ? signalSheetIn * signalSheetOut : 0,
    showDecisionPanel ? decisionIn * decisionOut : 0,
  );

  const hud = (
    <>
      <CalloutBanner
        {...calloutProps('act5-signals')}
        eyebrow="05 · Signals"
        shortcut="⌘S"
        shortcutLabel="New Signal"
        emphasis={['Signals', 'tasks.']}
      />
      <CalloutBanner
        {...calloutProps('act5-polling')}
        eyebrow="05 · Zero-Token Polling"
        accentColor={Palette.green}
        emphasis={['plain', 'English.', 'Zero']}
      />
      <CalloutBanner
        {...calloutProps('act5-operator')}
        eyebrow="05 · Operator & Oracle"
        accentColor={Palette.amber}
        emphasis={['Operator', 'Oracle']}
      />
      <CalloutBanner
        {...calloutProps('act5-control')}
        eyebrow="05 · Human Control"
        shortcut="⇧⌘D"
        shortcutLabel="Review Decisions"
        accentColor={Palette.amber}
        emphasis={['chat,', 'Pause,', 'Take', 'Over,', 'Approve', 'Once.']}
      />
      <CalloutBanner
        {...calloutProps('act5-automerge')}
        eyebrow="05 · Safe Auto-Merge"
        accentColor={Palette.green}
        emphasis={['Opt-in', 'auto-merge', 'Done.']}
      />
      <KeyStrokeHud keys={['⌘', 'S']} at={6} label="New Signal" hold={40} />
      <KeyStrokeHud keys={['⇧', '⌘', 'D']} at={D_KEY} label="Review Decisions" hold={50} />
    </>
  );

  return (
    <CameraStage
      scale={camScale}
      tx={camTx}
      ty={camTy}
      glowColor={stageDone ? Palette.green : showDecisionPanel ? Palette.amber : Palette.accent}
      glowOpacity={0.16 * exit}
      hud={hud}
    >
      {/* Background workspace desktop (Operator section open) */}
      <div
        style={{
          display: 'flex',
          gap: 20,
          opacity: interpolate(sheetDim, [0, 1], [1, 0.28]) * exit,
          transform: 'scale(0.88)',
        }}
      >
        <Sidebar
          width={420}
          height={820}
          operatorOpen
          operatorPaused={isPaused}
          operatorHeadingPress={Math.max(pressAmount(frame, PAUSE_MENU), pressAmount(frame, RESUME_MENU))}
          operatorSignalCount={3}
          decisionsBadgeCount={frame >= 1410 && !decisionApproved ? 1 : 0}
          operatorRow={{
            id: 'op-main',
            title: takenOver ? 'Running 1 task' : 'Running 2 tasks',
            agents: ['claude'],
            status: isPaused ? 'paused' : frame >= 875 && frame < 1090 ? 'needsInput' : 'working',
            activityCaption: operatorCaption,
            needsYouChip: frame >= 875 && frame < 1090,
            selected: showOperatorChat,
            press: pressAmount(frame, ROW_CLICK),
          }}
          operatorGroups={operatorGroups}
          statusLineStretches={statusLineStretches}
          projectsFoldedChips={
            takenOver
              ? [{ kind: 'working', count: 2 }, { kind: 'done', count: 1 }]
              : [{ kind: 'working', count: 1 }, { kind: 'done', count: 1 }]
          }
          projectsChipsPulse={pulseProgress(frame, TAKE_CLICK + 14, 40)}
          projectGroups={[]}
          overlay={sidebarOverlay}
          footer={{
            live: true,
            contextAgent: 'claude',
            contextPct: 49,
            cpuPct: 34,
            ramPct: 65,
            batPct: 66,
            claudeWk: 81,
            claude5h: 54,
            codexWk: 17,
            agyWk: 24,
            agy5h: 8,
          }}
        />
        <ITermWindow width={1020} height={820} windowTitle={termTitle} lines={termLines} promptLine="" />
      </div>

      {/* Beat 1: New Signal Sheet */}
      {showSignalSheet && (
        <div
          style={{
            position: 'absolute',
            zIndex: 25,
            opacity: signalSheetIn * signalSheetOut * exit,
            transform: `translateY(${(1 - signalSheetIn) * 24 + 36 - (1 - signalSheetOut) * 16}px) scale(${0.96 + 0.04 * signalSheetIn})`,
          }}
        >
          <SteppedSheet
            title="New Operator signal"
            steps={['Signal', 'Starts when', 'Agents', 'Prompt', 'Done when']}
            activeStep={signalStep}
            showBack
            primaryLabel={signalStep === 4 ? 'Create Signal' : 'Continue'}
            primaryPressed={
              signalStep === 1
                ? pressAmount(frame, CONTINUE_CLICK)
                : Math.max(pressAmount(frame, CREATE_CLICK), frame > CREATE_CLICK ? 0.3 : 0)
            }
            width={650}
            height={540}
          >
            <div
              style={{
                display: 'flex',
                flexDirection: 'column',
                gap: 12,
                opacity: Math.min(1, stepIn * 1.3),
                transform: stepIn < 0.999 ? `translateX(${((1 - stepIn) * 24).toFixed(1)}px)` : 'none',
              }}
            >
              {signalStep === 1 ? (
                <>
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                    <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>Starts on</span>
                    <SegmentedTrack options={['An item', 'A schedule']} activeIndex={0} fullWidth />
                  </div>
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                    <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>Reads</span>
                    <SegmentedTrack
                      options={[
                        { label: 'Jira', icon: <ProviderGlyph provider="jira" size={12} /> },
                        { label: 'GitLab', icon: <ProviderGlyph provider="gitlab" size={12} scopeId="sig_gl" /> },
                        { label: 'GitHub', icon: <ProviderGlyph provider="github" size={12} /> },
                      ]}
                      activeIndex={0}
                      fullWidth
                    />
                  </div>

                  <FieldBox
                    label="Describe it"
                    accessory={
                      <span
                        data-target="write-jql"
                        style={{
                          display: 'inline-flex',
                          alignItems: 'center',
                          gap: 6,
                          padding: '3px 9px',
                          borderRadius: Radius.chip,
                          backgroundColor: jqlDone ? Palette.statusChipFinishedFill : Palette.button,
                          border: `1px solid ${jqlDone ? Palette.statusChipFinishedStroke : Palette.borderStrong}`,
                          color: jqlDone ? Palette.green : Palette.text,
                          fontSize: 11,
                          fontWeight: 600,
                          transform: pressAmount(frame, WRITE_CLICK) > 0 ? `scale(${(1 - 0.06 * pressAmount(frame, WRITE_CLICK)).toFixed(3)})` : 'none',
                        }}
                      >
                        {jqlWriting && <StatusMark kind="working" size={10} />}
                        {jqlDone ? '✓ Write JQL' : jqlWriting || frame >= JQL_START ? 'Writing…' : 'Write JQL'}
                      </span>
                    }
                  >
                    Assigned ACME tickets labelled autonomous ready for work
                  </FieldBox>

                  <FieldBox
                    label="JQL"
                    mono
                    focused={frame >= JQL_START}
                    help="Written by Claude from your description and checked by Jira. Edit it as you like."
                  >
                    <span style={{ color: frame >= JQL_START ? Palette.text : Palette.tertiary }}>
                      {frame >= JQL_START ? jqlTyped : jqlWriting ? 'Translating description…' : 'Click Write JQL or enter query…'}
                      {frame >= JQL_START && !jqlDone && (
                        <span style={{ display: 'inline-block', width: 2, height: 14, marginLeft: 1, verticalAlign: 'text-bottom', backgroundColor: Palette.accent }} />
                      )}
                    </span>
                  </FieldBox>

                  <div style={{ display: 'flex', flexDirection: 'column', gap: 5, opacity: frame >= matchesAt - 10 ? 1 : 0.45 }}>
                    <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>
                      {frame >= matchesAt + 16 ? 'Starts when you create it · 2' : frame >= matchesAt ? 'Starts when you create it · 1' : 'Starts when you create it'}
                    </span>
                    <div
                      style={{
                        padding: '8px 12px',
                        borderRadius: Radius.group,
                        backgroundColor: Palette.field,
                        border: `1px solid ${Palette.border}`,
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 5,
                      }}
                    >
                      {[
                        { key: 'ML-412', title: 'Quantize the ranking model to int8' },
                        { key: 'WEB-221', title: 'Release new marketing website' },
                      ].map((m, i) => {
                        const s = springAt(frame, matchesAt + i * 16, { damping: 18, stiffness: 200 });
                        return (
                          <div
                            key={m.key}
                            style={{
                              display: 'flex',
                              alignItems: 'center',
                              gap: 10,
                              fontSize: 12,
                              height: 18,
                              opacity: s,
                              transform: s < 0.999 ? `translateY(${((1 - s) * 8).toFixed(1)}px)` : 'none',
                            }}
                          >
                            <span style={{ color: Brand.jira.hex, fontWeight: 600, fontVariantNumeric: 'tabular-nums', width: 58 }}>{m.key}</span>
                            <span style={{ color: Palette.text }}>{m.title}</span>
                            <span style={{ marginLeft: 'auto', color: Palette.muted }}>acme</span>
                          </div>
                        );
                      })}
                    </div>
                  </div>
                </>
              ) : (
                <>
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                    <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>Done when</span>
                    <SegmentedTrack options={['A query matches', 'The Operator decides']} activeIndex={0} fullWidth />
                  </div>
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                    <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>Reads</span>
                    <SegmentedTrack
                      options={[
                        { label: 'Jira', icon: <ProviderGlyph provider="jira" size={12} /> },
                        { label: 'GitLab', icon: <ProviderGlyph provider="gitlab" size={12} scopeId="sig_done_gl" /> },
                        { label: 'GitHub', icon: <ProviderGlyph provider="github" size={12} /> },
                      ]}
                      activeIndex={1}
                      fullWidth
                    />
                  </div>
                  <FieldBox label="GitLab query" mono>
                    <span>state:merged</span>
                  </FieldBox>
                  <div
                    data-target="merge-row"
                    style={{
                      padding: '14px 16px',
                      borderRadius: Radius.group,
                      backgroundColor: Palette.surfaceRaised,
                      border: `1px solid ${mergeOptInChecked ? Palette.green : Palette.border}`,
                      boxShadow: mergeOptInChecked
                        ? `0 0 ${(24 * Math.max(0.25, 1 - (frame - TOGGLE_CLICK) / 40)).toFixed(0)}px rgba(48, 209, 88, 0.35)`
                        : undefined,
                      display: 'flex',
                      alignItems: 'center',
                      gap: 12,
                    }}
                  >
                    <span
                      data-target="merge-toggle"
                      style={{
                        width: 18,
                        height: 18,
                        borderRadius: 5,
                        flexShrink: 0,
                        backgroundColor: mergeOptInChecked ? Palette.accent : Palette.field,
                        border: `1px solid ${mergeOptInChecked ? Palette.accent : Palette.borderStrong}`,
                        display: 'inline-flex',
                        alignItems: 'center',
                        justifyContent: 'center',
                        color: Palette.onAccent,
                        fontSize: 12,
                        fontWeight: 700,
                        transform: `scale(${(mergeOptInChecked ? 0.8 + 0.2 * togglePop : 1 - 0.1 * pressAmount(frame, TOGGLE_CLICK)).toFixed(3)})`,
                      }}
                    >
                      {mergeOptInChecked ? '✓' : ''}
                    </span>
                    <div>
                      <div style={{ fontSize: 13.5, fontWeight: 600, color: Palette.text }}>Merge it when it’s ready (opt-in)</div>
                      <div style={{ fontSize: 12, color: Palette.muted, marginTop: 2 }}>
                        Merges once host checks, approvals, threads &amp; Oracle approve — then hands back to the worker
                        before Done finishes.
                      </div>
                    </div>
                  </div>
                  <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                    <span style={{ fontSize: 12, color: Palette.muted }}>Permitted agents:</span>
                    <VendorMark agent="claude" size={18} scopeId="sig_c" />
                    <VendorMark agent="codex" size={18} scopeId="sig_o" />
                    <VendorMark agent="agy" size={18} scopeId="sig_a" />
                    <span style={{ fontSize: 11.5, color: Palette.muted }}>Oracle balances 80% weekly caps</span>
                  </div>
                </>
              )}
            </div>
          </SteppedSheet>
        </div>
      )}

      {/* Beat 3: Native OperatorDecisionPanel (⇧⌘D) */}
      {showDecisionPanel && (
        <div
          style={{
            position: 'absolute',
            zIndex: 30,
            opacity: decisionIn * decisionOut * exit,
            transform: `translateY(${(1 - decisionIn) * 22 + 36 - (1 - decisionOut) * 16}px) scale(${0.96 + 0.04 * decisionIn})`,
          }}
        >
          <DecisionPanel
            approvePressed={pressAmount(frame, APPROVE_CLICK)}
            approved={decisionApproved}
            approvedAge={decisionApproved ? frame - APPROVED_AT : undefined}
          />
        </div>
      )}
      <Cursor keys={cursorKeys} />
    </CameraStage>
  );
};
