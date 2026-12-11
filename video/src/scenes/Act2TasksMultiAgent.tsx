import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { Cursor } from '../components/Cursor';
import { ITermWindow, streamLines, TerminalLine, TerminalTab } from '../components/ITermWindow';
import { KeyStrokeHud } from '../components/Kbd';
import { Sidebar, SidebarGroup } from '../components/Sidebar';
import { FieldBox, SegmentedTrack, SelectField, SteppedSheet } from '../components/SteppedSheet';
import { CalloutBanner } from '../components/TitleOverlay';
import { AgentKind, ProviderGlyph, VendorMark } from '../components/VendorMark';
import { Brand, FontFamily, Palette, Radius, Typography } from '../design/tokens';
import { countUp, pressAmount, springAt, typeOn } from '../motion';
import { ACTS, calloutProps } from '../timeline';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

// Camera-layer coordinates of click targets (measured with the CameraStage target probe).
const P = {
  continue0: { x: 1180, y: 815 },
  agentClaude: { x: 766, y: 414 },
  continue1: { x: 1180, y: 815 },
  create: { x: 1168, y: 815 },
};

const PROMPT = '/psg:plan Quantize @models/quantizer.py to int8 and verify benchmarks';
const PROMPT_START = 352;
const SLASH_ITEMS = [
  { cmd: '/psg:implement', desc: 'Build slice by slice' },
  { cmd: '/psg:plan', desc: 'Plan & adversarial review' },
  { cmd: '/psg:review', desc: 'Challenge finished change' },
];
const AT_ITEMS = ['models/', 'models/quantizer.py', 'models/ranker_fp16.py', 'tests/test_quantizer.py'];

const typedAt = (f: number) => typeOn(PROMPT, f, PROMPT_START, 2.55, 7);
const slashToken = (typed: string) => (/^\/\S*$/.test(typed) ? typed : null);
const atToken = (typed: string) => {
  const m = /@(\S*)$/.exec(typed);
  return m ? m[1] : null;
};
const slashIdx = (tok: string) => Math.max(0, SLASH_ITEMS.findIndex((i) => i.cmd.startsWith(tok) && tok.length > 5));
const atIdx = (tok: string) => {
  const exact = AT_ITEMS.findIndex((i) => i.startsWith(tok) && tok.length > 7);
  return exact < 0 ? 0 : exact;
};

/** Smoothed (gliding) index: average of the discrete index over the last few frames. */
const glide = (frame: number, idxAt: (f: number) => number) => {
  let sum = 0;
  const n = 6;
  for (let k = 0; k < n; k++) sum += idxAt(frame - k);
  return sum / n;
};

/** Frames a boolean condition has held (capped). */
const ageOf = (frame: number, cond: (f: number) => boolean, cap = 14) => {
  let a = 0;
  while (a < cap && cond(frame - a)) a++;
  return a;
};

export const Act2TasksMultiAgent: React.FC = () => {
  const frame = useCurrentFrame();

  // Act 2 = 22s (1320 frames: 0..1320)
  // Beat 1 (0..340f / 0..5.7s): New Task Sheet Step 1 (Ticket ML-412, branch, .worktrees/ + .worktreeinclude) -> Step 2 (Agent)
  // Beat 2 (340..660f / 5.7..11s): Step 3 (Prompt with live / skill & @ file completions) -> ⌘↩ Create Task
  // Beat 3 (660..1040f / 11..17.3s): Isolated iTerm2 worktree opens, diff climbs, ⌘T adds Codex + Antigravity tabs
  // Beat 4 (1040..1320f / 17.3..22s): Background helper tabs (helper.openTab) spawn trailing reviewer avatars

  const exit = interpolate(frame, [ACTS[2].durationFrames - 30, ACTS[2].durationFrames], [1, 0], CLAMP);
  const SHEET_END = 628;
  const sheetVisible = frame < SHEET_END;
  const sheetEnter = springAt(frame, 14, { damping: 18, stiffness: 150 });
  const sheetExit = interpolate(frame, [600, SHEET_END], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) });

  // Cursor-driven steps
  const STEP1_CLICK = 180;
  const AGENT_CLICK = 238;
  const STEP2_CLICK = 324;
  const CREATE_CLICK = 588;
  const STEP_STARTS = [0, STEP1_CLICK + 4, STEP2_CLICK + 4];
  const sheetStep = frame < STEP_STARTS[1] ? 0 : frame < STEP_STARTS[2] ? 1 : 2;
  const stepIn = springAt(frame, STEP_STARTS[sheetStep] + (sheetStep === 0 ? 20 : 0), { damping: 20, stiffness: 170 });
  const claudePicked = frame >= AGENT_CLICK;

  const primaryPress =
    sheetStep === 0
      ? pressAmount(frame, STEP1_CLICK)
      : sheetStep === 1
        ? pressAmount(frame, STEP2_CLICK)
        : Math.max(pressAmount(frame, CREATE_CLICK), frame > CREATE_CLICK ? 0.35 : 0);

  const cursorKeys = [
    { f: 140, x: P.continue0.x + 140, y: P.continue0.y + 120 },
    { f: STEP1_CLICK - 6, x: P.continue0.x, y: P.continue0.y },
    { f: STEP1_CLICK, x: P.continue0.x, y: P.continue0.y, click: true },
    { f: AGENT_CLICK - 8, x: P.agentClaude.x, y: P.agentClaude.y },
    { f: AGENT_CLICK, x: P.agentClaude.x, y: P.agentClaude.y, click: true },
    { f: STEP2_CLICK - 8, x: P.continue1.x, y: P.continue1.y },
    { f: STEP2_CLICK, x: P.continue1.x, y: P.continue1.y, click: true },
    { f: 360, x: P.continue1.x + 110, y: P.continue1.y + 70 },
    { f: 548, x: P.create.x + 110, y: P.create.y + 70 },
    { f: CREATE_CLICK - 8, x: P.create.x, y: P.create.y },
    { f: CREATE_CLICK, x: P.create.x, y: P.create.y, click: true },
  ];

  // Typing animation for Step 3 prompt with live completion popups driven by the typed text
  const typedPrompt = typedAt(frame);
  const slashOpen = (f: number) => slashToken(typedAt(f)) !== null && f >= PROMPT_START;
  const atOpen = (f: number) => atToken(typedAt(f)) !== null;
  const showSlashPopup = slashOpen(frame);
  const showAtPopup = atOpen(frame);
  const slashAge = ageOf(frame, slashOpen);
  const atAge = ageOf(frame, atOpen);
  const slashHl = glide(frame, (f) => slashIdx(slashToken(typedAt(f)) ?? '/psg:plan'));
  const atHl = glide(frame, (f) => atIdx(atToken(typedAt(f)) ?? 'models/quantizer.py'));

  // Live workspace phase (frames 618..1320)
  const TASK_AT = 618;
  const CODEX_AT = 794;
  const AGY_AT = 914;
  const HELPERS_AT = 1065;
  const taskCreated = frame >= TASK_AT;
  const codexAdded = frame >= CODEX_AT;
  const agyAdded = frame >= AGY_AT;
  const helpersAdded = frame >= HELPERS_AT;

  const liveAdded = countUp(frame, 14, 142, 640, 1180);
  const liveRemoved = countUp(frame, 4, 38, 640, 1180);

  const taskAgents: AgentKind[] = agyAdded
    ? ['claude', 'codex', 'agy']
    : codexAdded
      ? ['claude', 'codex']
      : ['claude'];

  const helperZoom = interpolate(frame, [1040, 1095, 1280, 1315], [0, 1, 1, 0], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
    easing: Easing.inOut(Easing.cubic),
  });

  const camScale = interpolate(helperZoom, [0, 1], [1.0, 1.52]);
  const camTx = interpolate(helperZoom, [0, 1], [0, 415]);
  const camTy = interpolate(helperZoom, [0, 1], [54, 42]);

  const projectGroups: SidebarGroup[] = [
    {
      divider: 'Personal',
      project: { id: 'aiterm', name: 'aiterm', provider: 'github' },
      tasks: [
        {
          id: 'a1',
          title: 'Refactor the session tracker',
          agents: ['claude', 'codex'],
          status: 'working',
          diff: { added: 212, removed: 148 },
          branch: 'refactor/session-tracker',
        },
      ],
    },
    {
      divider: 'Work',
      project: { id: 'acme', name: 'acme', provider: 'gitlab', jiraKey: 'ACME' },
      tasks: [
        ...(taskCreated
          ? [
              {
                id: 'ml412',
                title: 'Quantize the ranking model to int8',
                agents: taskAgents,
                helperAgents: helpersAdded ? (['codex', 'agy'] as AgentKind[]) : undefined,
                helperAppear: springAt(frame, HELPERS_AT, { damping: 11, stiffness: 200 }),
                helperPulse: helpersAdded ? ((frame - HELPERS_AT) % 54) / 54 : undefined,
                status: (helpersAdded ? 'background' : 'working') as 'background' | 'working',
                selected: true,
                presence: springAt(frame, TASK_AT, { damping: 17, stiffness: 140 }),
                markPulse:
                  frame >= TASK_AT && frame < TASK_AT + 40
                    ? { progress: (frame - TASK_AT) / 40, color: Palette.accent }
                    : undefined,
                ticketKey: 'ML-412',
                diff: { added: liveAdded, removed: liveRemoved },
                branch: 'feat/ml-412-int8',
              },
            ]
          : []),
        {
          id: 'web221',
          title: 'Release new marketing website',
          agents: ['codex', 'claude'],
          status: 'needsInput',
          ticketKey: 'WEB-221',
          mrBadge: { host: 'gitlab', label: '!87', state: 'open' },
          branch: 'release/marketing-site',
        },
      ],
    },
  ];

  const tabs: TerminalTab[] = [
    { title: 'claude · feat/ml-412-int8', shortcut: '⌘1', active: !codexAdded },
    ...(codexAdded
      ? [
          {
            title: 'codex · feat/ml-412-int8',
            shortcut: '⌘2',
            active: codexAdded && !agyAdded,
            appear: springAt(frame, CODEX_AT, { damping: 16, stiffness: 170 }),
          },
        ]
      : []),
    ...(agyAdded
      ? [
          {
            title: 'agy · feat/ml-412-int8',
            shortcut: '⌘3',
            active: agyAdded,
            appear: springAt(frame, AGY_AT, { damping: 16, stiffness: 170 }),
          },
        ]
      : []),
  ];

  const rawTermLines: TerminalLine[] = agyAdded
    ? [
        { text: '◆ Antigravity CLI  ·  ~/acme/.worktrees/ml-412-int8  (same worktree!)', color: Palette.accent },
        { text: '' },
        { text: '> Cross-check the quantized weights and benchmark latency against fp16.', bg: 'rgba(255,255,255,0.08)' },
        { text: '● Reading shared edits from Claude & Codex in ~/acme/.worktrees/ml-412-int8…', color: Palette.text },
        { text: '● Running pytest tests/test_quantizer.py --benchmark', color: Palette.green, bold: true },
        { text: '  └ p95 latency: 14.2 ms → 4.8 ms (2.96× faster, ΔNDCG +0.001)', color: Palette.green },
        ...(helpersAdded
          ? [
              { text: '' },
              { text: '● helper.openTab → opened 2 background reviewer tabs (Codex, Antigravity)', color: Palette.amber },
              { text: '  └ Running adversarial review silently in unselected tabs of this task', color: Palette.muted },
            ]
          : []),
      ]
    : codexAdded
      ? [
          { text: '⬡ Codex  ·  gpt-6-astra  ·  ~/acme/.worktrees/ml-412-int8  (⌘T shared worktree)', color: Palette.text },
          { text: '' },
          { text: '> Write SIMD calibration tests for models/quantizer.py while Claude updates inference.', bg: 'rgba(255,255,255,0.08)' },
          { text: '● Sharing ~/acme/.worktrees/ml-412-int8 — zero branch conflicts', color: Palette.green },
          { text: '● Created tests/test_quantizer_int8.py (+64 lines)', color: Palette.muted },
          { text: '● 38 / 38 unit tests passing', color: Palette.green },
        ]
      : [
          { text: '✳ Claude Code  ·  opus  ·  ~/acme/.worktrees/ml-412-int8', color: Brand.claude.hex },
          { text: '' },
          { text: '> /psg:plan Quantize @models/quantizer.py to int8 and verify benchmarks', bg: 'rgba(255,255,255,0.08)' },
          { text: '● Worktree isolated at ~/acme/.worktrees/ml-412-int8 (.env copied via .worktreeinclude)', color: Palette.muted },
          { text: '● Read(models/quantizer.py) — 312 lines', color: Palette.green, bold: true },
          { text: '● Implementing per-channel int8 quantization & calibration pass…', color: Palette.text },
        ];

  const streamStart = agyAdded ? AGY_AT + 6 : codexAdded ? CODEX_AT + 6 : TASK_AT + 14;
  const activeTermLines = streamLines(rawTermLines, frame, streamStart, 3.2, 3).map((l) =>
    helpersAdded && agyAdded && l.text.startsWith('● helper.openTab') && frame < HELPERS_AT + 60
      ? { ...l, glow: 'rgba(255, 146, 48, 0.35)', glowAmount: 1 - (frame - HELPERS_AT) / 60 }
      : l,
  );

  const hud = (
    <>
      <CalloutBanner
        {...calloutProps('act2-worktree')}
        eyebrow="02 · Isolated Tasks"
        shortcut="⌘N"
        shortcutLabel="New Task"
        emphasis={['branch', 'worktree.']}
      />
      <CalloutBanner
        {...calloutProps('act2-prompting')}
        eyebrow="02 · Smart Prompting"
        emphasis={['Slash', '@file']}
      />
      <CalloutBanner
        {...calloutProps('act2-multiagent')}
        eyebrow="02 · Multi-Agent Tabs"
        shortcut="⌘T"
        shortcutLabel="Add Agent Tab"
        emphasis={['Claude,', 'Codex,', 'Antigravity', 'PI']}
      />
      <KeyStrokeHud keys={['⌘', 'T']} at={CODEX_AT - 2} label="Codex tab" hold={52} />
      <KeyStrokeHud keys={['⌘', 'T']} at={AGY_AT - 2} label="Antigravity tab" hold={52} />
      <CalloutBanner
        {...calloutProps('act2-helpers')}
        eyebrow="02 · Background Helpers"
        accentColor={Palette.amber}
        emphasis={['helper', 'silently.']}
      />
    </>
  );

  return (
    <CameraStage scale={camScale} tx={camTx} ty={camTy} glowColor={Palette.accent} glowOpacity={0.15 * exit} hud={hud}>
      {/* Background workspace desktop */}
      <div
        style={{
          display: 'flex',
          gap: 20,
          opacity: interpolate(sheetExit * (sheetVisible ? 1 : 0), [0, 1], [1, 0.28]) * exit,
          transform: 'scale(0.88)',
        }}
      >
        <Sidebar
          width={420}
          height={820}
          projectGroups={projectGroups}
          operatorFoldedChip={{ kind: 'needsInput', count: 2 }}
          operatorSignalCount={1}
          footer={{
            contextAgent: agyAdded ? 'agy' : codexAdded ? 'codex' : 'claude',
            contextPct: 44,
            cpuPct: 31,
            ramPct: 62,
            batPct: 70,
            claudeWk: 62,
            claude5h: 44,
            codexWk: 19,
            agyWk: 25,
            agy5h: 9,
          }}
        />
        <ITermWindow
          width={1020}
          height={820}
          windowTitle="feat/ml-412-int8"
          tabs={tabs}
          lines={activeTermLines}
          promptLine=""
        />
      </div>

      {/* Stepped New Task Sheet Overlay */}
      {sheetVisible && (
        <div
          style={{
            position: 'absolute',
            zIndex: 25,
            opacity: sheetEnter * sheetExit * exit,
            transform: `translateY(${(1 - sheetEnter) * 26 + 34 - (1 - sheetExit) * 18}px) scale(${0.95 + 0.05 * sheetEnter - (1 - sheetExit) * 0.03})`,
          }}
        >
          <SteppedSheet
            title="New task in acme"
            steps={['Task', 'Agent', 'Prompt']}
            activeStep={sheetStep}
            showBack={sheetStep > 0}
            primaryLabel={sheetStep === 2 ? 'Create Task' : 'Continue'}
            primaryPressed={primaryPress}
            width={620}
            height={540}
          >
            <div
              style={{
                display: 'flex',
                flexDirection: 'column',
                gap: 14,
                opacity: Math.min(1, stepIn * 1.3),
                transform: stepIn < 0.999 ? `translateX(${((1 - stepIn) * 24).toFixed(1)}px)` : 'none',
              }}
            >
            {sheetStep === 0 && (
              <>
                <FieldBox label="Ticket (optional)">
                  <span
                    style={{
                      display: 'inline-flex',
                      alignItems: 'center',
                      gap: 6,
                      padding: '2px 8px',
                      borderRadius: Radius.chip,
                      backgroundColor: Palette.badge,
                      fontSize: 12.5,
                      color: Palette.text,
                    }}
                  >
                    <ProviderGlyph provider="jira" size={12} />
                    <span>ML-412 · Quantize the ranking model to int8</span>
                    <span style={{ color: Palette.muted, marginLeft: 2 }}>×</span>
                  </span>
                </FieldBox>
                <FieldBox
                  label="Name"
                  focused
                  help="Its name in the sidebar. The branch follows until you change it."
                >
                  <span>Quantize the ranking model to int8</span>
                </FieldBox>
                <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
                  <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>Branch</span>
                  <SegmentedTrack options={['New', 'Existing']} activeIndex={0} fullWidth />
                </div>
                <div style={{ display: 'grid', gridTemplateColumns: '1.35fr 1fr', gap: 12 }}>
                  <FieldBox label="New branch" mono help="Made for this task, in its own worktree (.env via .worktreeinclude).">
                    <span>feat/ml-412-int8</span>
                  </FieldBox>
                  <FieldBox label="Base branch" mono help="The branch it starts from.">
                    <span>main</span>
                  </FieldBox>
                </div>
              </>
            )}

            {sheetStep === 1 && (
              <>
                {/* Exact real AiTerm AgentStep.swift: 3-column Select dropdowns (Agent | Model | Reasoning) */}
                <div style={{ display: 'flex', gap: 12, alignItems: 'flex-start' }}>
                  <SelectField
                    label="Agent"
                    value="Claude Code"
                    focused={claudePicked}
                    dataTarget="agent-claude"
                    press={pressAmount(frame, AGENT_CLICK)}
                  />
                  <SelectField label="Model" value="Opus 5.5" />
                  <SelectField label="Reasoning" value="High" />
                </div>
                <div style={{ fontSize: Typography.help.size, color: Palette.muted, lineHeight: 1.55 }}>
                  Most capable for complex work. Claude Code, Codex, Antigravity and PI carry their hooks and status
                  line per session without changing your global CLI config.
                </div>
              </>
            )}

            {sheetStep === 2 && (
              <>
                <div style={{ position: 'relative' }}>
                  <FieldBox label="Prompt (optional)" mono focused height={150}>
                    <div style={{ alignSelf: 'flex-start', paddingTop: 4, lineHeight: 1.55, width: '100%' }}>
                      {typedPrompt.split(/(\/psg:\S*|@\S+)/).map((part, i) =>
                        /^(\/psg:|@)/.test(part) ? (
                          <span key={i} style={{ color: Palette.link, fontWeight: 600 }}>
                            {part}
                          </span>
                        ) : (
                          <span key={i}>{part}</span>
                        ),
                      )}
                      <span
                        style={{
                          display: 'inline-block',
                          width: 2,
                          height: 15,
                          opacity: Math.floor(frame / 15) % 2 === 0 || frame < 580 ? 1 : 0.2,
                          backgroundColor: Palette.accent,
                          marginLeft: 2,
                          verticalAlign: 'text-bottom',
                        }}
                      />
                    </div>
                  </FieldBox>

                  {/* Live / skill completion popup — neutral Palette.menuHighlight matching real step3-completions.png */}
                  {showSlashPopup && (
                    <div
                      style={{
                        position: 'absolute',
                        left: 12,
                        top: 72,
                        width: 410,
                        opacity: Math.min(1, slashAge / 5),
                        backgroundColor: Palette.menu,
                        border: `1px solid ${Palette.borderStrong}`,
                        borderRadius: Radius.panel,
                        padding: 6,
                        boxShadow: '0 18px 40px rgba(0,0,0,0.65)',
                        zIndex: 10,
                      }}
                    >
                      <div
                        style={{
                          position: 'absolute',
                          left: 6,
                          right: 6,
                          top: 6 + slashHl * 28,
                          height: 28,
                          borderRadius: Radius.chip,
                          backgroundColor: Palette.menuHighlight,
                        }}
                      />
                      {SLASH_ITEMS.map((item) => (
                        <div
                          key={item.cmd}
                          style={{
                            position: 'relative',
                            height: 28,
                            boxSizing: 'border-box',
                            padding: '6px 10px',
                            borderRadius: Radius.chip,
                            display: 'flex',
                            alignItems: 'center',
                            gap: 10,
                            fontSize: 12,
                          }}
                        >
                          <span style={{ color: Palette.muted, fontSize: 11 }}>✦</span>
                          <span style={{ fontFamily: FontFamily.mono, color: Palette.text, fontWeight: 600 }}>
                            {item.cmd}
                          </span>
                          <span style={{ color: Palette.muted, fontSize: 11, flex: 1 }}>{item.desc}</span>
                          <span style={{ color: Palette.tertiary, fontSize: 10.5 }}>user</span>
                        </div>
                      ))}
                    </div>
                  )}

                  {/* Live @ file completion popup — neutral Palette.menuHighlight */}
                  {showAtPopup && (
                    <div
                      style={{
                        position: 'absolute',
                        left: 140,
                        top: 72,
                        width: 320,
                        opacity: Math.min(1, atAge / 5),
                        backgroundColor: Palette.menu,
                        border: `1px solid ${Palette.borderStrong}`,
                        borderRadius: Radius.panel,
                        padding: 6,
                        boxShadow: '0 18px 40px rgba(0,0,0,0.65)',
                        zIndex: 10,
                      }}
                    >
                      <div
                        style={{
                          position: 'absolute',
                          left: 6,
                          right: 6,
                          top: 6 + atHl * 28,
                          height: 28,
                          borderRadius: Radius.chip,
                          backgroundColor: Palette.menuHighlight,
                        }}
                      />
                      {AT_ITEMS.map((path) => (
                        <div
                          key={path}
                          style={{
                            position: 'relative',
                            height: 28,
                            boxSizing: 'border-box',
                            padding: '6px 10px',
                            display: 'flex',
                            justifyContent: 'space-between',
                            alignItems: 'center',
                            fontFamily: FontFamily.mono,
                            fontSize: 12,
                            color: Palette.text,
                          }}
                        >
                          <span>{path}</span>
                          <span style={{ fontFamily: FontFamily.system, fontSize: 10.5, color: Palette.tertiary }}>
                            project
                          </span>
                        </div>
                      ))}
                    </div>
                  )}
                </div>

                {/* CreationClosingBlock matching real step3-completions.png */}
                <div
                  style={{
                    padding: '12px 14px',
                    borderRadius: Radius.group,
                    backgroundColor: Palette.well,
                    border: `1px solid ${Palette.border}`,
                    display: 'flex',
                    flexDirection: 'column',
                    gap: 4,
                  }}
                >
                  <div style={{ fontSize: 11.5, color: Palette.muted, fontFamily: FontFamily.mono }}>
                    ~/Sites/acme/.worktrees/ml-412-int8 · feat/ml-412-int8
                  </div>
                  <div style={{ fontSize: 12.5, color: Palette.text, fontWeight: 500 }}>
                    Runs Claude Code with opus.
                  </div>
                </div>
              </>
            )}
            </div>
          </SteppedSheet>
        </div>
      )}
      <Cursor keys={cursorKeys} hideAfter={606} />
    </CameraStage>
  );
};
