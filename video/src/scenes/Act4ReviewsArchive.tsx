import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { Cursor } from '../components/Cursor';
import { ITermWindow, streamLines } from '../components/ITermWindow';
import { Kbd, KeyStrokeHud } from '../components/Kbd';
import { Sidebar, SidebarGroup } from '../components/Sidebar';
import { FieldBox, SteppedSheet } from '../components/SteppedSheet';
import { CalloutBanner } from '../components/TitleOverlay';
import { AgentKind, ProviderGlyph, VendorMark } from '../components/VendorMark';
import { Brand, FontFamily, Palette, Radius, Typography } from '../design/tokens';
import { pressAmount, pulseProgress, springAt, typeOn } from '../motion';
import { ACTS, calloutProps } from '../timeline';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

// Camera-layer coordinates of click targets (measured with the CameraStage target probe).
const P = {
  openReview: { x: 1166, y: 788 },
  ml412Row: { x: 470, y: 480 },
  restore: { x: 1192, y: 798 },
};
// Task context menu, placed in sidebar-list coordinates right under the secondary click.
const LIST_ORIGIN = { x: 318.5, y: 208.3 };
const MENU = { left: (P.ml412Row.x + 2 - LIST_ORIGIN.x) / 0.88, top: (P.ml412Row.y + 2 - LIST_ORIGIN.y) / 0.88, itemH: 26 };
const ARCHIVE_ITEM = { x: P.ml412Row.x + 52, y: P.ml412Row.y + 2 + (5 + 26 * 3.5) * 0.88 };
const MENU_ITEMS = ['Rename…', 'Open in VS Code', 'Pull', 'Archive', 'Remove…'];

const ARCHIVED = [
  { key: 'ML-412', title: 'Quantize the ranking model to int8', project: 'acme', branch: 'feat/ml-412-int8', agent: 'claude' as AgentKind },
  { key: 'WEB-198', title: 'Migrate CI to new runners', project: 'acme', branch: 'chore/ci-runners', agent: 'codex' as AgentKind },
  { key: '', title: 'Fix orphaned helper on restart', project: 'aiterm', branch: 'fix/orphaned-helper', agent: 'pi' as AgentKind },
];

export const Act4ReviewsArchive: React.FC = () => {
  const frame = useCurrentFrame();

  // Act 4 = 14s (840 frames)
  // Beat 1 (0..215f): ⌘R New Review sheet picking GitLab !87; cursor clicks Open Review
  // Beat 2 (220..415f): Review badge: amber corner check 2/3 → green corner check 3/3 → merged ⑂ flash
  // Beat 3 (415..545f): Secondary-click ML-412 → task menu → Archive; the row collapses out of the sidebar
  // Beat 4 (548..840f): ⌘A → searchable Archive sheet (live typing ML-412) → ⌘↩ Restore re-inserts the task

  const enter = springAt(frame, 0, { damping: 20, stiffness: 130 });
  const exit = interpolate(frame, [ACTS[4].durationFrames - 30, ACTS[4].durationFrames], [1, 0], CLAMP);

  const OPEN_REVIEW_CLICK = 178;
  const showReviewSheet = frame < 215;
  const reviewSheetIn = springAt(frame, 12, { damping: 18, stiffness: 150 });
  const reviewSheetOut = interpolate(frame, [192, 215], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) });

  const APPROVED_AT = 290;
  const MERGED_AT = 355;
  const mrState: 'approvedOpenThreads' | 'approved' | 'merged' =
    frame < APPROVED_AT ? 'approvedOpenThreads' : frame < MERGED_AT ? 'approved' : 'merged';
  const mrThreads = frame < APPROVED_AT ? '2/3' : '3/3';
  const mrPulse = pulseProgress(frame, MERGED_AT, 40) ?? pulseProgress(frame, APPROVED_AT, 40) ?? pulseProgress(frame, 232, 40);

  const MENU_CLICK = 418;
  const ARCHIVE_HOVER = 452;
  const ARCHIVE_CLICK = 478;
  const showContextMenu = frame >= MENU_CLICK + 2 && frame < ARCHIVE_CLICK + 8;
  const menuIn = springAt(frame, MENU_CLICK + 2, { damping: 20, stiffness: 260 });
  const archiveHover = frame >= ARCHIVE_HOVER;
  const archived = frame >= ARCHIVE_CLICK + 2;

  const A_KEY = 552;
  const showArchiveSheet = frame >= A_KEY + 4 && frame < 736;
  const archiveSheetIn = springAt(frame, A_KEY + 4, { damping: 18, stiffness: 150 });
  const archiveSheetOut = interpolate(frame, [712, 736], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) });
  const QUERY = 'ML-412';
  const queryAt = (f: number) => typeOn(QUERY, f, 584, 5, 3);
  const query = queryAt(frame);
  const RESTORE_CLICK = 694;
  const RESTORED_AT = 720;
  const restored = frame >= RESTORED_AT;

  // Row presence: archive collapse → restore spring re-insertion
  const mlPresence = !archived
    ? 1
    : !restored
      ? 1 - springAt(frame, ARCHIVE_CLICK + 2, { damping: 22, stiffness: 150 })
      : springAt(frame, RESTORED_AT, { damping: 14, stiffness: 140 });

  const badgeZoom = interpolate(frame, [220, 265, 385, 418], [0, 1, 1, 0], {
    ...CLAMP,
    easing: Easing.inOut(Easing.cubic),
  });

  const camScale = interpolate(badgeZoom, [0, 1], [1.0, 1.44]);
  const camTx = interpolate(badgeZoom, [0, 1], [0, 380]);
  const camTy = interpolate(badgeZoom, [0, 1], [54, -20]);

  const cursorKeys = [
    { f: 136, x: P.openReview.x + 150, y: P.openReview.y + 110 },
    { f: OPEN_REVIEW_CLICK - 8, x: P.openReview.x, y: P.openReview.y },
    { f: OPEN_REVIEW_CLICK, x: P.openReview.x, y: P.openReview.y, click: true },
    { f: 212, x: P.openReview.x + 60, y: P.openReview.y + 140 },
    { f: 396, x: P.ml412Row.x + 260, y: P.ml412Row.y + 170 },
    { f: MENU_CLICK - 8, x: P.ml412Row.x, y: P.ml412Row.y },
    { f: MENU_CLICK, x: P.ml412Row.x, y: P.ml412Row.y, click: true, right: true },
    { f: ARCHIVE_HOVER - 4, x: ARCHIVE_ITEM.x - 4, y: ARCHIVE_ITEM.y },
    { f: ARCHIVE_CLICK, x: ARCHIVE_ITEM.x, y: ARCHIVE_ITEM.y + 1, click: true },
    { f: 530, x: P.ml412Row.x + 260, y: P.ml412Row.y + 210 },
    { f: 650, x: P.restore.x + 140, y: P.restore.y + 90 },
    { f: RESTORE_CLICK - 8, x: P.restore.x, y: P.restore.y },
    { f: RESTORE_CLICK, x: P.restore.x, y: P.restore.y, click: true },
  ];

  const projectGroups: SidebarGroup[] = [
    {
      divider: 'Personal',
      project: { id: 'aiterm', name: 'aiterm', provider: 'github' },
      tasks: [
        {
          id: 'r-session',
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
        {
          id: 'r-mr87',
          title: 'Release new marketing website',
          agents: ['codex', 'claude'],
          status: mrState === 'merged' ? 'finished' : 'done',
          selected: !showContextMenu && !archived,
          ticketKey: 'WEB-221',
          ticketDone: mrState === 'merged',
          mrBadge: { host: 'gitlab', label: '!87', state: mrState, threads: mrThreads, pulse: mrPulse },
          branch: 'release/marketing-site',
          markPulse:
            frame >= MERGED_AT && frame < MERGED_AT + 36
              ? { progress: (frame - MERGED_AT) / 36, color: Palette.green }
              : undefined,
        },
        {
          id: 'r-ml412',
          title: 'Quantize the ranking model to int8',
          agents: ['claude', 'pi'],
          status: 'done',
          selected: showContextMenu || restored,
          ticketKey: 'ML-412',
          branch: 'feat/ml-412-int8',
          presence: mlPresence,
          press: pressAmount(frame, MENU_CLICK),
          markPulse:
            frame >= RESTORED_AT && frame < RESTORED_AT + 40
              ? { progress: (frame - RESTORED_AT) / 40, color: Palette.accent }
              : undefined,
        },
      ],
    },
  ];

  const contextMenuOverlay = showContextMenu ? (
    <div
      style={{
        position: 'absolute',
        left: MENU.left,
        top: MENU.top,
        width: 185,
        backgroundColor: Palette.menu,
        border: `1px solid ${Palette.borderStrong}`,
        borderRadius: Radius.panel,
        padding: 5,
        boxShadow: '0 20px 50px rgba(0,0,0,0.72), inset 0 1px 0 rgba(255,255,255,0.08)',
        zIndex: 30,
        fontFamily: FontFamily.system,
        fontSize: Typography.body.size,
        opacity: Math.min(1, menuIn * 1.5) * interpolate(frame, [ARCHIVE_CLICK + 2, ARCHIVE_CLICK + 8], [1, 0], CLAMP),
        transform: `scale(${(0.92 + 0.08 * menuIn).toFixed(3)})`,
        transformOrigin: 'top left',
      }}
    >
      {MENU_ITEMS.map((item) => {
        const active = item === 'Archive' && archiveHover;
        const flash = item === 'Archive' && frame >= ARCHIVE_CLICK && frame < ARCHIVE_CLICK + 6 && Math.floor((frame - ARCHIVE_CLICK) / 2) % 2 === 1;
        const destructive = item === 'Remove…';
        return (
          <div
            key={item}
            data-target={`menu-${item}`}
            style={{
              height: MENU.itemH,
              boxSizing: 'border-box',
              padding: '5px 10px',
              borderRadius: Radius.chip,
              backgroundColor: active && !flash ? Palette.accent : 'transparent',
              color: active ? Palette.onAccent : destructive ? Palette.destructive : Palette.text,
              fontWeight: active ? 600 : 450,
            }}
          >
            {item}
          </div>
        );
      })}
    </div>
  ) : null;

  const sheetDim = Math.max(
    showReviewSheet ? reviewSheetIn * reviewSheetOut : 0,
    showArchiveSheet ? archiveSheetIn * archiveSheetOut : 0,
  );

  const reviewLines = streamLines(
    [
      { text: '⬡ Codex  ·  Reviewing GitLab !87 (WEB-221)', color: Palette.text },
      { text: '' },
      { text: '● Checked out release/marketing-site in dedicated review worktree', color: Palette.muted },
    ],
    frame,
    214,
    3.5,
  );
  const termLines = restored
    ? streamLines(
        [
          { text: '✳ Claude Code  ·  ~/acme/.worktrees/ml-412-int8', color: Brand.claude.hex },
          { text: '' },
          { text: '● Restored worktree from branch feat/ml-412-int8', color: Palette.green, bold: true },
          { text: '● Resumed previous Claude Code & PI conversation history seamlessly', color: Palette.text },
          { text: '  └ All prior context intact — ready to pick up right where you left off.', color: Palette.muted },
        ],
        frame,
        RESTORED_AT + 8,
        3.4,
      )
    : [
        ...reviewLines,
        ...(frame >= 236
          ? [
              {
                text:
                  mrState === 'approvedOpenThreads'
                    ? '● Approved — 1 open review thread remaining (amber corner check · 2/3)'
                    : mrState === 'approved'
                      ? '✓ All 3/3 review threads resolved — green approval check'
                      : '⑂ Merged !87 into main — ticket WEB-221 done',
                color: mrState === 'approvedOpenThreads' ? Palette.amber : Palette.green,
                bold: true,
                glow: mrState === 'merged' ? 'rgba(48, 209, 88, 0.35)' : undefined,
                glowAmount: mrState === 'merged' ? Math.max(0, 1 - (frame - MERGED_AT) / 50) : 0,
              },
            ]
          : []),
        ...(archived
          ? [
              { text: '' },
              { text: '● Archived ML-412 — worktree removed from disk; branch & conversations kept', color: Palette.muted, appear: Math.min(1, (frame - ARCHIVE_CLICK) / 8) },
            ]
          : []),
      ];

  const visibleArchived = (f: number) =>
    ARCHIVED.map((a) => {
      const q = queryAt(f).toLowerCase();
      return q.length === 0 || a.key.toLowerCase().includes(q) || a.title.toLowerCase().includes(q);
    });
  const archivedPresence = ARCHIVED.map((_, idx) => {
    let sum = 0;
    for (let k = 0; k < 8; k++) sum += visibleArchived(frame - k)[idx] ? 1 : 0;
    return Easing.inOut(Easing.cubic)(sum / 8);
  });

  const hud = (
    <>
      <CalloutBanner
        {...calloutProps('act4-reviews')}
        eyebrow="04 · Code Reviews"
        shortcut="⌘R"
        shortcutLabel="New Review"
        accentColor={Palette.green}
        emphasis={['GitLab', 'GitHub', 'reviews']}
      />
      <CalloutBanner
        {...calloutProps('act4-archive')}
        eyebrow="04 · Archive & Restore"
        shortcut="⌘A → ⌘↩"
        emphasis={['Archive', 'restores']}
      />
      <KeyStrokeHud keys={['⌘', 'R']} at={8} label="New Review" hold={40} />
      <KeyStrokeHud keys={['⌘', 'A']} at={A_KEY} label="Archive" hold={48} />
    </>
  );

  return (
    <CameraStage
      scale={camScale}
      tx={camTx}
      ty={camTy}
      glowColor={mrState === 'merged' || restored ? Palette.green : Palette.accent}
      glowOpacity={0.14 * exit}
      hud={hud}
    >
      {/* Workspace background */}
      <div
        style={{
          display: 'flex',
          gap: 20,
          opacity: interpolate(sheetDim, [0, 1], [1, 0.28]) * enter * exit,
          transform: 'scale(0.88)',
        }}
      >
        <Sidebar
          width={420}
          height={820}
          projectGroups={projectGroups}
          operatorFoldedChip={{ kind: 'finished', count: 1 }}
          operatorSignalCount={2}
          overlay={contextMenuOverlay}
          footer={{
            live: true,
            contextAgent: 'codex',
            contextPct: 29,
            cpuPct: 19,
            ramPct: 57,
            batPct: 67,
            claudeWk: 61,
            claude5h: 42,
            codexWk: 19,
            agyWk: 24,
            agy5h: 8,
          }}
        />
        <ITermWindow
          width={1020}
          height={820}
          windowTitle={restored ? 'feat/ml-412-int8 (restored)' : 'review/!87-marketing-site'}
          lines={termLines}
          promptLine=""
        />
      </div>

      {/* New Review Sheet (⌘R) */}
      {showReviewSheet && (
        <div
          style={{
            position: 'absolute',
            zIndex: 25,
            opacity: reviewSheetIn * reviewSheetOut * exit,
            transform: `translateY(${(1 - reviewSheetIn) * 24 + 34 - (1 - reviewSheetOut) * 16}px) scale(${0.96 + 0.04 * reviewSheetIn})`,
          }}
        >
          <SteppedSheet
            title="New review in acme"
            steps={['Review', 'Agent', 'Prompt']}
            activeStep={0}
            primaryLabel="Continue"
            primaryPressed={Math.max(pressAmount(frame, OPEN_REVIEW_CLICK), frame > OPEN_REVIEW_CLICK ? 0.3 : 0)}
            width={620}
            height={480}
          >
            <FieldBox label="Merge Request (GitLab)" focused>
              <ProviderGlyph provider="gitlab" size={14} scopeId="rev_gl" />
              <span style={{ color: Brand.gitlab.hex, fontWeight: 600 }}>!87</span>
              <span>Release new marketing website</span>
              <span style={{ marginLeft: 'auto', fontSize: 11, color: Palette.muted }}>WEB-221</span>
            </FieldBox>
            <FieldBox label="Branch" mono>
              <span style={{ color: Palette.text }}>release/marketing-site</span>
              <span style={{ marginLeft: 'auto', fontSize: 11, color: Palette.green }}>Reuses review worktree</span>
            </FieldBox>
            <div
              style={{
                padding: '12px 14px',
                borderRadius: Radius.group,
                backgroundColor: Palette.surfaceRaised,
                border: `1px solid ${Palette.border}`,
                fontSize: 12.5,
                color: Palette.muted,
                lineHeight: 1.5,
              }}
            >
              Opens the branch in a dedicated review worktree—or jumps directly into the existing task when that branch
              is already checked out there.
            </div>
          </SteppedSheet>
        </div>
      )}

      {/* Searchable Archive Sheet (⌘A) */}
      {showArchiveSheet && (
        <div
          style={{
            position: 'absolute',
            zIndex: 25,
            opacity: archiveSheetIn * archiveSheetOut * exit,
            transform: `translateY(${(1 - archiveSheetIn) * 24 + 34 - (1 - archiveSheetOut) * 16}px) scale(${0.96 + 0.04 * archiveSheetIn})`,
          }}
        >
          <SteppedSheet
            title="Archive"
            footerCount={`${archivedPresence.filter((p) => p > 0.5).length} of ${ARCHIVED.length}`}
            primaryLabel="Restore"
            primaryShortcut="⌘↩"
            secondaryLabel="Close"
            primaryPressed={Math.max(pressAmount(frame, RESTORE_CLICK), frame > RESTORE_CLICK ? 0.3 : 0)}
            width={640}
            height={500}
          >
            <FieldBox label="" focused>
              <span style={{ color: Palette.muted }}>⌕</span>
              <span style={{ color: query ? Palette.text : Palette.tertiary }}>{query || 'Search archived tasks…'}</span>
              <span
                style={{
                  width: 2,
                  height: 15,
                  backgroundColor: Palette.accent,
                  opacity: Math.floor(frame / 15) % 2 === 0 || (frame > 580 && frame < 640) ? 1 : 0.2,
                }}
              />
            </FieldBox>

            <div style={{ fontSize: Typography.section.size, fontWeight: 600, color: Palette.tertiary }}>Today</div>

            <div style={{ display: 'flex', flexDirection: 'column' }}>
              {ARCHIVED.map((a, idx) => {
                const pres = archivedPresence[idx];
                if (pres <= 0.01) return null;
                const sel = idx === 0;
                return (
                  <div key={a.title} style={{ height: 70 * pres, overflow: 'hidden', opacity: pres }}>
                    <div
                      style={{
                        padding: '12px 14px',
                        borderRadius: Radius.control,
                        backgroundColor: sel ? Palette.selected : 'transparent',
                        border: `1px solid ${sel ? Palette.selectedEdge : 'transparent'}`,
                        display: 'flex',
                        alignItems: 'center',
                        gap: 12,
                        marginBottom: 8,
                      }}
                    >
                      <VendorMark agent={a.agent} size={20} scopeId={`arch_${idx}`} />
                      <div style={{ flex: 1 }}>
                        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                          <span style={{ fontSize: 13.5, fontWeight: 600, color: sel ? Palette.onAccent : Palette.text }}>
                            {a.title}
                          </span>
                          <span style={{ fontSize: 11.5, color: Palette.muted }}>{a.project}</span>
                        </div>
                        <div style={{ display: 'flex', gap: 10, marginTop: 4, fontSize: 11, color: Palette.muted }}>
                          {a.key && <span style={{ color: sel && query ? Palette.text : Palette.muted, fontWeight: sel && query ? 600 : 400 }}>{a.key}</span>}
                          <span style={{ fontFamily: FontFamily.mono }}>{a.branch}</span>
                          <span style={{ color: Palette.green }}>Worktree removed · Conversations saved</span>
                        </div>
                      </div>
                      {sel && <Kbd keys="⌘↩" size="sm" pressed={pressAmount(frame, RESTORE_CLICK)} />}
                    </div>
                  </div>
                );
              })}
            </div>
          </SteppedSheet>
        </div>
      )}
      <Cursor keys={cursorKeys} />
    </CameraStage>
  );
};
