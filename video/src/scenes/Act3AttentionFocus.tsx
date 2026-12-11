import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { ITermWindow } from '../components/ITermWindow';
import { Kbd } from '../components/Kbd';
import { Sidebar, SidebarGroup } from '../components/Sidebar';
import { StatusKind, StatusMark } from '../components/StatusMark';
import { CalloutBanner } from '../components/TitleOverlay';
import { FontFamily, Palette, Radius, Typography } from '../design/tokens';
import { pressAmount, springAt } from '../motion';
import { calloutProps } from '../timeline';

const STATUS_COLOR: Record<StatusKind, string> = {
  idle: Palette.idleRing,
  working: Palette.spinner,
  background: Palette.muted,
  needsInput: Palette.amber,
  done: Palette.accent,
  finished: Palette.green,
  paused: Palette.idleRing,
};

const DOWN_PRESSES = [370, 445, 525];
const RETURN_PRESS = 530;
const FOCUS_PRESS = 645;
const LIST_PRESS = 790;

const STATUS_LEGEND: Array<{ kind: StatusKind; title: string; desc: string }> = [
  { kind: 'idle', title: 'Idle', desc: 'Quiet grey ring — waiting for your next prompt' },
  { kind: 'working', title: 'Working', desc: 'Spinning arc — agent is actively editing or running tools' },
  { kind: 'background', title: 'Background work', desc: '8-dash rotating ring — helper tabs or queued turn' },
  { kind: 'needsInput', title: 'Needs input', desc: 'Glowing amber beckon ring — permission or question waits' },
  { kind: 'done', title: 'Unread done', desc: 'Glowing blue beckon ring — finished turn waiting to be read' },
  { kind: 'finished', title: 'Settled finished', desc: 'Filled green check disc — Done trigger completed' },
];

export const Act3AttentionFocus: React.FC = () => {
  const frame = useCurrentFrame();

  // Act 3 = 15s (900 frames)
  // Beat 1 (0..325f): Status marks macro legend + live sidebar
  // Beat 2 (325..600f): ↑ / ↓ peeks windows without stealing focus; Return jumps in
  // Beat 3 (600..900f): ⌘F Focus View collapses quiet projects into status chips -> ⌘L List View opens all

  const enter = springAt(frame, 0, { damping: 20, stiffness: 130 });
  const exit = interpolate(frame, [870, 900], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });

  const inLegendBeat = frame < 325;
  // Continuous spotlight position gliding down the legend (eased between rows)
  const legendRaw = interpolate(frame, [25, 290], [0, 5.99], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  const legendBase = Math.floor(legendRaw);
  const legendFrac = legendRaw - legendBase;
  const legendPos = legendBase + Easing.inOut(Easing.cubic)(Math.min(1, Math.max(0, (legendFrac - 0.7) / 0.3)));

  // Focus View (Beat 3): smooth spring fold into status chips, smooth unfold on List View
  const focusViewOn = frame >= FOCUS_PRESS && frame < LIST_PRESS;
  // Keyboard peek cursor (Beat 2) & Focus View active row (Beat 3) — single selection source of truth
  const peekIdx = frame < 370 ? 0 : frame < 445 ? 1 : frame < 525 ? 2 : 3;
  const activeIdx = focusViewOn ? (frame < 715 ? 2 : 3) : peekIdx;
  const returnedIntoTerm = frame >= 530 && frame < 610;
  const foldProgress =
    springAt(frame, FOCUS_PRESS, { damping: 22, stiffness: 120 }) - springAt(frame, LIST_PRESS, { damping: 22, stiffness: 120 });
  const downPress = Math.max(...DOWN_PRESSES.map((f) => pressAmount(frame, f)));

  const projectGroups: SidebarGroup[] = [
    {
      divider: 'Personal',
      project: {
        id: 'aiterm',
        name: 'aiterm',
        provider: 'github',
        foldProgress,
        foldedCounts: [{ kind: 'working', count: 1 }, { kind: 'idle', count: 1 }],
      },
      tasks: [
        {
          id: 's0',
          title: 'Refactor the session tracker',
          agents: ['claude', 'codex'],
          status: 'working',
          selected: !inLegendBeat && activeIdx === 0,
          diff: { added: 212, removed: 148 },
          branch: 'refactor/session-tracker',
        },
        {
          id: 's1',
          title: 'Keep usage across restarts',
          agents: ['claude'],
          status: 'idle',
          selected: !inLegendBeat && activeIdx === 1,
          branch: 'chore/persist-usage',
        },
      ],
    },
    {
      divider: 'Work',
      project: { id: 'acme', name: 'acme', provider: 'gitlab', jiraKey: 'ACME' },
      tasks: [
        {
          id: 's2',
          title: 'Quantize the ranking model to int8',
          agents: ['pi', 'claude'],
          helperAgents: ['codex'],
          status: 'done',
          selected: !inLegendBeat && activeIdx === 2,
          ticketKey: 'ML-412',
          diff: { added: 96, removed: 31 },
          branch: 'feat/ml-412-int8',
        },
        {
          id: 's3',
          title: 'Release new marketing website',
          agents: ['codex', 'claude'],
          status: 'needsInput',
          selected: !inLegendBeat && activeIdx === 3,
          ticketKey: 'WEB-221',
          mrBadge: { host: 'gitlab', label: '!87', state: 'open' },
          branch: 'release/marketing-site',
        },
      ],
    },
  ];

  const peekTerm =
    activeIdx === 3
      ? {
          title: 'release/marketing-site',
          lines: [
            { text: '⬡ Codex  ·  ~/acme/.worktrees/marketing-site', color: Palette.text },
            { text: '' },
            { text: '? Ready to publish staging preview for WEB-221 (!87)?', color: Palette.amber, bold: true },
            { text: '  Waiting on your answer in iTerm2…', color: Palette.muted },
            ...(returnedIntoTerm
              ? [
                  { text: '' },
                  { text: '> Yes, deploy staging preview and post the URL on !87.', color: Palette.green },
                ]
              : []),
          ],
        }
      : activeIdx === 2
        ? {
            title: 'feat/ml-412-int8',
            lines: [
              { text: '✳ Claude Code  ·  ~/acme/.worktrees/ml-412-int8', color: '#D97757' },
              { text: '' },
              { text: '● Quantization complete — 412 / 412 tests green', color: Palette.green, bold: true },
              { text: '● Turn finished (unread done — blue beckon ring)', color: Palette.accent },
            ],
          }
        : activeIdx === 1
          ? {
              title: 'chore/persist-usage',
              lines: [
                { text: '✳ Claude Code  ·  ~/aiterm/.worktrees/persist-usage', color: '#D97757' },
                { text: '' },
                { text: '● Saved usage snapshots to disk across app restarts.', color: Palette.muted },
                { text: '● Idle — ready for your next instruction.', color: Palette.tertiary },
              ],
            }
          : {
            title: 'refactor/session-tracker',
            lines: [
              { text: '✳ Claude Code  ·  ~/aiterm/.worktrees/session-tracker', color: '#D97757' },
              { text: '' },
              { text: '● Folding CheckoutMonitor into SessionTracker…', color: Palette.text },
              { text: '  └ Running swift test --filter SessionTrackerTests', color: Palette.muted },
            ],
          };

  const legendFade = interpolate(frame, [300, 328], [1, 0], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
    easing: Easing.in(Easing.cubic),
  });

  const hud = (
    <>
      <CalloutBanner
        {...calloutProps('act3-status')}
        eyebrow="03 · Status Marks"
        accentColor={Palette.amber}
        emphasis={['needs', 'you']}
      />
      <CalloutBanner
        {...calloutProps('act3-peek')}
        eyebrow="03 · Keyboard Flow"
        shortcut="↑ ↓ ↩"
        emphasis={['peek', 'jumps']}
      />
      <CalloutBanner
        {...calloutProps('act3-focus')}
        eyebrow="03 · Focus & List View"
        shortcut="⌘F / ⌘L"
        accentColor={Palette.amber}
        emphasis={['Focus', 'List']}
      />
    </>
  );

  return (
    <CameraStage
      ty={56}
      glowColor={focusViewOn ? Palette.amber : Palette.accent}
      glowOpacity={0.15 * exit}
      hud={hud}
    >
      <div
        style={{
          display: 'flex',
          gap: 24,
          alignItems: 'center',
          opacity: enter * exit,
          transform: 'scale(0.88)',
        }}
      >
        <Sidebar
          width={420}
          height={820}
          projectGroups={projectGroups}
          operatorFoldedChip={{ kind: 'needsInput', count: 1 }}
          operatorSignalCount={2}
          focused={!returnedIntoTerm}
          footer={{
            contextAgent: activeIdx === 3 ? 'codex' : 'claude',
            contextPct: 41,
            cpuPct: 26,
            ramPct: 60,
            batPct: 68,
            claudeWk: 61,
            claude5h: 42,
            codexWk: 18,
            agyWk: 24,
            agy5h: 8,
          }}
        />

        {/* Right pane: Status Legend Card during Beat 1, live peeking iTerm2 during Beats 2-3 */}
        {inLegendBeat ? (
          <div
            style={{
              width: 980,
              height: 820,
              borderRadius: 16,
              backgroundColor: Palette.surface,
              border: `1px solid ${Palette.borderStrong}`,
              boxShadow: '0 32px 90px rgba(0, 0, 0, 0.72)',
              padding: '34px 40px',
              display: 'flex',
              flexDirection: 'column',
              justifyContent: 'center',
              gap: 16,
              opacity: legendFade,
              fontFamily: FontFamily.system,
            }}
          >
            <div style={{ fontSize: 13, fontWeight: 600, letterSpacing: '0.08em', textTransform: 'uppercase', color: Palette.tertiary }}>
              Status Language
            </div>
            <div style={{ fontFamily: FontFamily.display, fontSize: 30, fontWeight: 650, letterSpacing: '-0.025em', color: Palette.text, marginBottom: 8 }}>
              Every ring tells you what an agent is doing — and what waits on you.
            </div>
            <div style={{ display: 'flex', flexDirection: 'column', gap: 12, position: 'relative' }}>
              {STATUS_LEGEND.map((item, idx) => {
                const intensity = Math.max(0, 1 - Math.abs(legendPos - idx));
                const color = STATUS_COLOR[item.kind];
                const rowIn = springAt(frame, 14 + idx * 5, { damping: 18, stiffness: 160 });
                return (
                  <div
                    key={item.kind}
                    style={{
                      position: 'relative',
                      overflow: 'hidden',
                      display: 'flex',
                      alignItems: 'center',
                      gap: 18,
                      padding: '14px 18px',
                      borderRadius: Radius.group,
                      backgroundColor: intensity > 0 ? Palette.surfaceRaised : 'rgba(255,255,255,0.02)',
                      border: `1px solid ${intensity > 0.05 ? `${color}${Math.round(40 + 90 * intensity).toString(16).padStart(2, '0')}` : Palette.border}`,
                      boxShadow: intensity > 0 ? `0 0 ${(34 * intensity).toFixed(0)}px ${color}${Math.round(60 * intensity).toString(16).padStart(2, '0')}` : 'none',
                      transform: `translateX(${(6 * intensity + (1 - rowIn) * 40).toFixed(2)}px)`,
                      opacity: rowIn,
                    }}
                  >
                    {/* luminous spotlight wash */}
                    <div
                      style={{
                        position: 'absolute',
                        inset: 0,
                        background: `radial-gradient(ellipse 40% 140% at 6% 50%, ${color}${Math.round(70 * intensity).toString(16).padStart(2, '0')} 0%, transparent 70%)`,
                        pointerEvents: 'none',
                      }}
                    />
                    <div
                      style={{
                        position: 'relative',
                        width: 28,
                        display: 'flex',
                        justifyContent: 'center',
                        transform: `scale(${(1 + 0.35 * intensity).toFixed(3)})`,
                      }}
                    >
                      <StatusMark kind={item.kind} size={18} />
                    </div>
                    <div style={{ flex: 1, position: 'relative' }}>
                      <div style={{ fontSize: 16, fontWeight: 600, color: intensity > 0.5 ? Palette.onAccent : Palette.text }}>
                        {item.title}
                      </div>
                      <div style={{ fontSize: 13.5, color: intensity > 0.5 ? Palette.text : Palette.muted, marginTop: 2 }}>
                        {item.desc}
                      </div>
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        ) : (
          <div style={{ position: 'relative' }}>
            <ITermWindow
              width={980}
              height={820}
              windowTitle={peekTerm.title}
              lines={peekTerm.lines}
              promptLine={returnedIntoTerm ? 'Deploying staging preview…' : ''}
              focused={returnedIntoTerm}
            />
            {/* Floating keyboard pill indicating peek vs jump */}
            <div
              style={{
                position: 'absolute',
                right: 26,
                bottom: 26,
                display: 'inline-flex',
                alignItems: 'center',
                gap: 10,
                padding: '10px 16px',
                borderRadius: Radius.panel,
                backgroundColor: Palette.menu,
                border: `1px solid ${Palette.borderStrong}`,
                boxShadow: '0 14px 36px rgba(0,0,0,0.55)',
                fontFamily: FontFamily.system,
                fontSize: Typography.body.size,
              }}
            >
              {focusViewOn ? (
                <>
                  <Kbd keys="⌘F" accent size="md" pressed={pressAmount(frame, FOCUS_PRESS)} />
                  <span style={{ color: Palette.text, fontWeight: 500 }}>Focus View — attention rows only</span>
                </>
              ) : frame >= 790 ? (
                <>
                  <Kbd keys="⌘L" accent size="md" pressed={pressAmount(frame, LIST_PRESS)} />
                  <span style={{ color: Palette.text, fontWeight: 500 }}>List View — every project open</span>
                </>
              ) : returnedIntoTerm ? (
                <>
                  <Kbd keys="↩" accent size="md" pressed={pressAmount(frame, RETURN_PRESS)} />
                  <span style={{ color: Palette.text, fontWeight: 500 }}>Focused iTerm2 window for typing</span>
                </>
              ) : (
                <>
                  <Kbd keys="↑" size="md" />
                  <Kbd keys="↓" size="md" pressed={downPress} />
                  <span style={{ color: Palette.muted }}>Peeking window — keyboard stays in sidebar</span>
                </>
              )}
            </div>
          </div>
        )}
      </div>
    </CameraStage>
  );
};
