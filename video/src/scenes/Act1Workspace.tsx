import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { Cursor } from '../components/Cursor';
import { ITermWindow, streamLines } from '../components/ITermWindow';
import { KeyStrokeHud } from '../components/Kbd';
import { Sidebar, SidebarGroup } from '../components/Sidebar';
import { SshTunnelState } from '../components/SidebarRows';
import { CalloutBanner } from '../components/TitleOverlay';
import { Palette } from '../design/tokens';
import { pressAmount, ramp, springAt } from '../motion';
import { ACTS, calloutProps } from '../timeline';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

/** Rise-hold-fall spotlight envelope. */
const bump = (frame: number, start: number, hold = 46) =>
  ramp(frame, start, start + 14, Easing.out(Easing.cubic)) * (1 - ramp(frame, start + hold, start + hold + 22));

// Camera-layer coordinates of click targets (measured with the CameraStage target probe).
const P = {
  staging: { x: 417, y: 420 },
  db: { x: 452, y: 420 },
};

export const Act1Workspace: React.FC = () => {
  const frame = useCurrentFrame();

  // Act 1 = 14s (840 frames)
  // Beat 1 (0..300f): Projects, dividers, GitHub/GitLab/folder, Jira links — staggered spotlight sweep
  // Beat 2 (300..580f): Macro zoom; cursor clicks `staging` (off -> connecting -> on + tooltip), then `db`
  // Beat 3 (580..840f): ⌘T opens an instant project shell in ~/laurensdhondt

  const enter = springAt(frame, 0, { damping: 20, stiffness: 130 });
  const exit = interpolate(frame, [ACTS[1].durationFrames - 30, ACTS[1].durationFrames], [1, 0], CLAMP);

  const sshZoom = interpolate(frame, [292, 345, 560, 604], [0, 1, 1, 0], {
    ...CLAMP,
    easing: Easing.inOut(Easing.cubic),
  });
  const termOpen = springAt(frame, 600, { damping: 18, stiffness: 135 });

  const camScale = interpolate(sshZoom, [0, 1], [1.0, 1.48]);
  const camTx = interpolate(sshZoom, [0, 1], [0, 390]);
  const camTy = interpolate(sshZoom, [0, 1], [58, 12]);

  // Cursor choreography
  const STAGING_CLICK = 336;
  const DB_CLICK = 534;
  const cursorKeys = [
    { f: 300, x: P.staging.x + 150, y: P.staging.y + 110 },
    { f: STAGING_CLICK - 6, x: P.staging.x, y: P.staging.y + 1 },
    { f: STAGING_CLICK, x: P.staging.x, y: P.staging.y + 1, click: true },
    { f: 508, x: P.staging.x + 2, y: P.staging.y + 2 },
    { f: DB_CLICK - 6, x: P.db.x, y: P.db.y + 1 },
    { f: DB_CLICK, x: P.db.x, y: P.db.y + 1, click: true },
    { f: 572, x: P.db.x + 70, y: P.db.y + 80 },
  ];

  // SSH tunnel state machine on `acme` heading
  const stagingState: SshTunnelState['state'] = frame < 340 ? 'off' : frame < 445 ? 'connecting' : 'on';
  const dbState: SshTunnelState['state'] = frame >= 538 ? 'on' : 'off';
  const stagingHover = ramp(frame, 452, 466, Easing.out(Easing.cubic)) * (1 - ramp(frame, 510, 522));

  const shellIn = springAt(frame, 606, { damping: 17, stiffness: 150 });
  const homeFold = frame < 600 ? 1 : 1 - springAt(frame, 600, { damping: 20, stiffness: 170 });

  const projectGroups: SidebarGroup[] = [
    {
      project: {
        id: 'home',
        name: 'laurensdhondt',
        provider: 'folder',
        foldProgress: homeFold,
        highlight: bump(frame, 46),
      },
      tasks: [
        {
          id: 'shell-home',
          title: 'Project shell',
          agents: ['shell'],
          status: 'idle',
          selected: frame >= 606,
          branch: '~/laurensdhondt',
          presence: frame >= 600 ? shellIn : 0,
        },
      ],
    },
    {
      divider: 'Personal',
      project: { id: 'aiterm', name: 'aiterm', provider: 'github', highlight: bump(frame, 96) },
      tasks: [
        {
          id: 't1',
          title: 'Refactor the session tracker',
          agents: ['claude', 'codex'],
          status: 'working',
          selected: frame < 606,
          diff: { added: 212, removed: 148 },
          branch: 'refactor/session-tracker',
        },
      ],
    },
    {
      divider: 'Work',
      project: {
        id: 'acme',
        name: 'acme',
        provider: 'gitlab',
        jiraKey: 'ACME',
        highlight: bump(frame, 146),
        jiraHighlight: bump(frame, 196, 60),
        tunnels: [
          {
            name: 'staging',
            state: stagingState,
            hoverReason: 'staging · connected (ssh -N)',
            hover: stagingHover,
            press: pressAmount(frame, STAGING_CLICK),
            onAge: frame >= 445 ? frame - 445 : undefined,
          },
          { name: 'db', state: dbState, press: pressAmount(frame, DB_CLICK), onAge: frame >= 538 ? frame - 538 : undefined },
          { name: '+2', state: 'off' },
        ],
      },
      tasks: [
        {
          id: 't2',
          title: 'Quantize the ranking model to int8',
          agents: ['pi'],
          status: 'background',
          ticketKey: 'ML-412',
          diff: { added: 96, removed: 31 },
          branch: 'feat/int8-quantization',
        },
        {
          id: 't3',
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

  const showShellTerm = frame >= 600;

  const hud = (
    <>
      <CalloutBanner
        {...calloutProps('act1-workspace')}
        eyebrow="01 · Workspace"
        shortcut="⌘P"
        shortcutLabel="Add Project"
        emphasis={['repo,', 'folder,', 'Jira']}
      />
      <CalloutBanner
        {...calloutProps('act1-ssh')}
        eyebrow="01 · SSH Tunnels"
        accentColor={Palette.green}
        emphasis={['One-click', 'SSH', 'tunnels']}
      />
      <CalloutBanner
        {...calloutProps('act1-shells')}
        eyebrow="01 · Instant Shells"
        shortcut="⌘T"
        shortcutLabel="New Terminal"
        emphasis={['Instant']}
      />
      <KeyStrokeHud keys={['⌘', 'T']} at={598} label="New Terminal" hold={64} />
    </>
  );

  const shellLines = streamLines(
    [
      { text: 'Last login: Thu Dec 10 20:19:42 on ttys004', color: Palette.muted },
      { text: '' },
      { text: 'laurensdhondt@mac ~ % ls -la', color: Palette.text, bold: true },
      { text: 'drwxr-xr-x   Sites        Documents    Desktop      .ssh', color: Palette.muted },
      { text: '' },
      { text: 'laurensdhondt@mac ~ % ssh -O check staging', color: Palette.text, bold: true },
      { text: 'Master running (pid=48192) — tunnel active in AiTerm background', color: Palette.green },
      { text: '' },
      { text: 'laurensdhondt@mac ~ % ', color: Palette.itermPrompt },
    ],
    frame,
    622,
    3.2,
    3,
  );

  return (
    <CameraStage
      scale={camScale}
      tx={camTx}
      ty={camTy}
      glowColor={sshZoom > 0.3 ? Palette.green : Palette.accent}
      glowOpacity={0.14 * exit}
      hud={hud}
    >
      <div
        style={{
          display: 'flex',
          gap: 20,
          opacity: enter * exit,
          transform: `scale(0.88) translateY(${(1 - enter) * 35}px)`,
        }}
      >
        <Sidebar
          width={420}
          height={820}
          projectGroups={projectGroups}
          operatorFoldedChip={{ kind: 'needsInput', count: 2 }}
          operatorSignalCount={1}
          footer={{
            live: true,
            contextAgent: showShellTerm ? 'shell' : 'claude',
            contextPct: showShellTerm ? 0 : 38,
            cpuPct: 21,
            ramPct: 58,
            batPct: 72,
            claudeWk: 61,
            claude5h: 42,
            codexWk: 17,
            agyWk: 24,
            agy5h: 8,
          }}
        />

        {showShellTerm ? (
          <div
            style={{
              opacity: termOpen,
              transform: `translateX(${(1 - termOpen) * 40}px) scale(${0.96 + 0.04 * termOpen})`,
            }}
          >
            <ITermWindow
              width={1020}
              height={820}
              windowTitle="laurensdhondt — zsh"
              tabs={[{ title: '~/laurensdhondt — zsh', shortcut: '⌘1', active: true }]}
              lines={shellLines}
            />
          </div>
        ) : (
          <ITermWindow
            width={1020}
            height={820}
            windowTitle="refactor/session-tracker"
            tabs={[
              { title: 'refactor/session-tracker', shortcut: '⌘1', active: true },
              { title: 'refactor/session-tracker', shortcut: '⌘2', active: false },
            ]}
            lines={[
              { text: '✳ Claude Code · ~/aiterm/.worktrees/session-tracker', color: '#D97757' },
              { text: '' },
              { text: '● Workspace projects loaded:', color: Palette.text },
              { text: '  · GitHub  github.com/dhondtlaurens/aiterm', color: Palette.muted },
              { text: '  · GitLab  acme (linked Jira project ACME)', color: Palette.muted },
              { text: '  · Folder  ~/laurensdhondt (plain shells, no git required)', color: Palette.muted },
              { text: '' },
              { text: '● SSH tunnels configured from ~/.ssh/config:', color: Palette.text },
              {
                text:
                  stagingState === 'on'
                    ? '  ✓ staging   ssh -N forwarding localhost:5432 → staging-db:5432'
                    : stagingState === 'connecting'
                      ? '  ◌ staging   connecting via ~/.ssh/config…'
                      : '  ○ staging   idle (click chip on project heading to start)',
                color: stagingState === 'on' ? Palette.green : stagingState === 'connecting' ? Palette.text : Palette.muted,
                appear: stagingState === 'on' ? ramp(frame, 445, 455) : 1,
              },
              {
                text: dbState === 'on' ? '  ✓ db        ssh -N forwarding localhost:6379 → redis:6379' : '  ○ db        idle',
                color: dbState === 'on' ? Palette.green : Palette.muted,
                appear: dbState === 'on' ? ramp(frame, 538, 548) : 1,
              },
            ]}
            promptLine=""
          />
        )}
      </div>
      <Cursor keys={cursorKeys} />
    </CameraStage>
  );
};
