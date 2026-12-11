import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { Cursor } from '../components/Cursor';
import { UsageResetsCard } from '../components/FloatingCards';
import { ITermWindow, streamLines } from '../components/ITermWindow';
import { KeyStrokeHud } from '../components/Kbd';
import { Sidebar } from '../components/Sidebar';
import { CalloutBanner } from '../components/TitleOverlay';
import { FontFamily, Palette, Radius } from '../design/tokens';
import { HERO_PROJECT_GROUPS, HERO_TERMINAL_LINES } from '../fixtures';
import { pressAmount, springAt } from '../motion';
import { ACTS, calloutProps } from '../timeline';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

// Camera-layer coordinates of click targets (measured with the CameraStage target probe).
const P = {
  resets: { x: 560.5, y: 856.8 },
};
// Footer top inside the sidebar window (sidebar-window px) — the resets card floats just above it.
const FOOTER_TOP = 620;

/** Polished 3D MacBook with a lid that closes onto the base, pulsing LED and hotspot ripples. */
const MacBook: React.FC<{ lid: number; frame: number }> = ({ lid, frame }) => {
  const angle = interpolate(lid, [0, 1], [-76, -178]);
  const screenGlow = 1 - lid;
  const led = 0.55 + 0.45 * Math.sin(frame * 0.12) ** 2;
  return (
    <div style={{ position: 'relative', width: 560, height: 300, display: 'flex', justifyContent: 'center' }}>
      <div style={{ perspective: 1100, perspectiveOrigin: '50% 10%', width: 380, height: 300, position: 'relative' }}>
        {/* Contact shadow */}
        <div
          style={{
            position: 'absolute',
            left: 10,
            right: 10,
            bottom: 18,
            height: 40,
            borderRadius: '50%',
            background: 'radial-gradient(ellipse at center, rgba(0,0,0,0.65) 0%, transparent 70%)',
            filter: 'blur(6px)',
          }}
        />
        <div
          style={{
            position: 'absolute',
            left: 10,
            bottom: 30,
            width: 360,
            height: 230,
            transformStyle: 'preserve-3d',
            transform: 'rotateX(58deg)',
            transformOrigin: '50% 100%',
          }}
        >
          {/* Base */}
          <div
            style={{
              position: 'absolute',
              inset: 0,
              borderRadius: 16,
              background: 'linear-gradient(180deg, #3B3E45 0%, #2B2D33 100%)',
              border: '1px solid rgba(255,255,255,0.14)',
              boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.18)',
            }}
          >
            {/* Keyboard well */}
            <div
              style={{
                position: 'absolute',
                left: 26,
                right: 26,
                top: 22,
                height: 112,
                borderRadius: 8,
                backgroundColor: '#1A1B1F',
                backgroundImage:
                  'repeating-linear-gradient(90deg, rgba(255,255,255,0.05) 0 20px, transparent 20px 23px), repeating-linear-gradient(0deg, rgba(255,255,255,0.05) 0 18px, transparent 18px 22px)',
              }}
            />
            {/* Trackpad */}
            <div
              style={{
                position: 'absolute',
                left: 120,
                right: 120,
                top: 146,
                height: 66,
                borderRadius: 8,
                backgroundColor: 'rgba(255,255,255,0.05)',
                border: '1px solid rgba(255,255,255,0.07)',
              }}
            />
            {/* Status LED */}
            <div
              style={{
                position: 'absolute',
                right: 24,
                bottom: 8,
                width: 7,
                height: 7,
                borderRadius: '50%',
                backgroundColor: Palette.green,
                opacity: led,
                boxShadow: `0 0 ${(6 + 10 * led).toFixed(1)}px ${Palette.green}`,
              }}
            />
          </div>
          {/* Lid (hinged at the back edge) */}
          <div
            style={{
              position: 'absolute',
              left: 8,
              right: 8,
              bottom: '100%',
              height: 222,
              transformStyle: 'preserve-3d',
              transformOrigin: '50% 100%',
              transform: `rotateX(${angle.toFixed(2)}deg)`,
            }}
          >
            {/* Screen face */}
            <div
              style={{
                position: 'absolute',
                inset: 0,
                borderRadius: '14px 14px 4px 4px',
                backgroundColor: '#0C0D10',
                border: '2px solid #34363C',
                backfaceVisibility: 'hidden',
                overflow: 'hidden',
                padding: 10,
                boxSizing: 'border-box',
              }}
            >
              <div
                style={{
                  width: '100%',
                  height: '100%',
                  borderRadius: 6,
                  background: `radial-gradient(ellipse 80% 70% at 50% 40%, rgba(0,122,255,${(0.22 * screenGlow).toFixed(3)}) 0%, rgba(23,24,27,1) 75%)`,
                  display: 'flex',
                  flexDirection: 'column',
                  justifyContent: 'center',
                  alignItems: 'center',
                  gap: 6,
                  fontFamily: FontFamily.mono,
                  fontSize: 12,
                  color: Palette.green,
                  opacity: 0.35 + 0.65 * screenGlow,
                }}
              >
                <span>● 3 agents running…</span>
                <span style={{ color: Palette.muted, fontSize: 10.5 }}>hotspot · bat 64% · stop at 10%</span>
              </div>
            </div>
            {/* Aluminium back face */}
            <div
              style={{
                position: 'absolute',
                inset: 0,
                borderRadius: '14px 14px 4px 4px',
                background: 'linear-gradient(160deg, #4A4D55 0%, #2E3036 60%, #24262B 100%)',
                border: '1px solid rgba(255,255,255,0.16)',
                transform: 'rotateY(180deg)',
                backfaceVisibility: 'hidden',
                boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.22)',
              }}
            >
              <div
                style={{
                  position: 'absolute',
                  left: '50%',
                  top: '50%',
                  width: 26,
                  height: 26,
                  marginLeft: -13,
                  marginTop: -13,
                  borderRadius: '50%',
                  background: 'radial-gradient(circle, rgba(255,255,255,0.22), rgba(255,255,255,0.04))',
                }}
              />
            </div>
          </div>
        </div>
      </div>

      {/* Phone hotspot with animated signal ripples */}
      <div style={{ position: 'absolute', right: -6, top: 96, width: 120, height: 150 }}>
        {[0, 1, 2].map((i) => {
          const p = ((frame + i * 22) % 66) / 66;
          return (
            <div
              key={i}
              style={{
                position: 'absolute',
                left: 30 - 70 * p,
                top: 54 - 70 * p,
                width: 60 + 140 * p,
                height: 60 + 140 * p,
                borderRadius: '50%',
                border: `2px solid ${Palette.green}`,
                opacity: 0.55 * (1 - p),
                clipPath: 'polygon(0 0, 50% 50%, 0 100%)',
              }}
            />
          );
        })}
        <div
          style={{
            position: 'absolute',
            left: 44,
            top: 46,
            width: 34,
            height: 64,
            borderRadius: 9,
            background: 'linear-gradient(180deg, #34363C, #222428)',
            border: '1.5px solid rgba(255,255,255,0.22)',
            boxShadow: '0 8px 20px rgba(0,0,0,0.5)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
          }}
        >
          <svg width={16} height={14} viewBox="0 0 16 14" fill="none">
            <path d="M1.5 5.2a9.5 9.5 0 0 1 13 0" stroke={Palette.green} strokeWidth="1.6" strokeLinecap="round" />
            <path d="M4 8a5.7 5.7 0 0 1 8 0" stroke={Palette.green} strokeWidth="1.6" strokeLinecap="round" />
            <circle cx="8" cy="11.2" r="1.4" fill={Palette.green} />
          </svg>
        </div>
      </div>
    </div>
  );
};

export const Act6RealWorkdays: React.FC = () => {
  const frame = useCurrentFrame();

  // Act 6 = 14s (840 frames: 114s..128s)
  // Beat 1 (0..400f): Zoom into Sidebar Footer telemetry; cursor clicks `3 resets` → Usage Resets card
  // Beat 2 (400..650f): ⌘B Backpack Mode — 3D MacBook lid closes, hotspot ripples, pulsing LED
  // Beat 3 (650..840f): ⌘Q Safe Quit — AiTerm dissolves to 18% while real iTerm2 keeps streaming

  const enter = springAt(frame, 0, { damping: 20, stiffness: 130 });
  const exit = interpolate(frame, [ACTS[6].durationFrames - 30, ACTS[6].durationFrames], [1, 0], CLAMP);

  const footerZoom = interpolate(frame, [20, 75, 375, 425], [0, 1, 1, 0], {
    ...CLAMP,
    easing: Easing.inOut(Easing.cubic),
  });

  const RESETS_CLICK = 178;
  const showResetsCard = frame >= RESETS_CLICK + 2 && frame < 398;
  const resetsIn = springAt(frame, RESETS_CLICK + 2, { damping: 17, stiffness: 190 }) * interpolate(frame, [380, 398], [1, 0], CLAMP);

  const B_KEY = 432;
  const BACKPACK_IN = 452;
  const backpackCardIn = springAt(frame, BACKPACK_IN, { damping: 18, stiffness: 145 });
  // Lid closes smoothly for Backpack Mode, holds closed while agents work, then reopens before ⌘Q
  // so safe quit is demonstrated on an open Mac (quitting AiTerm turns Backpack Mode off).
  const lidCloseProg = interpolate(frame, [505, 575, 620, 656], [0, 1, 1, 0], {
    ...CLAMP,
    easing: Easing.inOut(Easing.cubic),
  });
  const backpackOn = frame >= B_KEY + 4 && frame < 646;

  const Q_KEY = 664;
  const quitAt = Q_KEY + 4;
  const quitProg = interpolate(frame, [quitAt, quitAt + 34], [0, 1], { ...CLAMP, easing: Easing.inOut(Easing.cubic) });
  const quitLabelIn = springAt(frame, quitAt + 10, { damping: 18, stiffness: 170 });
  const cardOut = interpolate(frame, [quitAt, quitAt + 20], [1, 0], CLAMP);
  const termBack = springAt(frame, quitAt + 8, { damping: 20, stiffness: 140 });

  const camScale = interpolate(footerZoom, [0, 1], [1.0, 1.56]);
  const camTx = interpolate(footerZoom, [0, 1], [0, 440]);
  const camTy = interpolate(footerZoom, [0, 1], [54, -270]);

  const cursorKeys = [
    { f: 120, x: P.resets.x + 130, y: P.resets.y - 60 },
    { f: RESETS_CLICK - 8, x: P.resets.x, y: P.resets.y },
    { f: RESETS_CLICK, x: P.resets.x, y: P.resets.y, click: true },
    { f: 330, x: P.resets.x + 6, y: P.resets.y + 2 },
    { f: 372, x: P.resets.x + 160, y: P.resets.y + 60 },
  ];

  const hud = (
    <>
      <CalloutBanner
        {...calloutProps('act6-telemetry')}
        eyebrow="06 · Live Telemetry"
        emphasis={['context,', 'health,', 'resets.']}
      />
      <CalloutBanner
        {...calloutProps('act6-backpack')}
        eyebrow="06 · Backpack Mode & Safe Quit"
        shortcut="⌘B / ⌘Q"
        accentColor={Palette.green}
        emphasis={['Backpack', 'Mode.', 'iTerm2', 'running.']}
      />
      <KeyStrokeHud keys={['⌘', 'B']} at={B_KEY} label="Backpack Mode" hold={50} />
      <KeyStrokeHud keys={['⌘', 'Q']} at={Q_KEY} label="Quit AiTerm" hold={56} />
    </>
  );

  const liveTerm = streamLines(HERO_TERMINAL_LINES, frame, quitAt + 14, 3.4, 2);

  return (
    <CameraStage
      scale={camScale}
      tx={camTx}
      ty={camTy}
      glowColor={backpackOn ? Palette.green : Palette.accent}
      glowOpacity={0.15 * exit}
      hud={hud}
    >
      <div
        style={{
          display: 'flex',
          gap: 20,
          opacity: enter * exit,
          transform: 'scale(0.88)',
          position: 'relative',
        }}
      >
        <div style={{ position: 'relative' }}>
          <div
            style={{
              opacity: interpolate(quitProg, [0, 1], [1, 0.18]),
              filter: quitProg > 0.01 ? `saturate(${(1 - 0.7 * quitProg).toFixed(2)}) blur(${(1.2 * quitProg).toFixed(2)}px)` : undefined,
              transform: `scale(${(1 - 0.02 * quitProg).toFixed(4)})`,
            }}
          >
            <Sidebar
              width={420}
              height={820}
              projectGroups={HERO_PROJECT_GROUPS}
              operatorFoldedChip={{ kind: 'finished', count: 2 }}
              operatorSignalCount={3}
              footer={{
                backpackMode: backpackOn,
                live: false,
                contextAgent: 'claude',
                contextPct: 41,
                cpuPct: 24,
                ramPct: 60,
                batPct: 64,
                claudeWk: 61,
                claude5h: 42,
                codexWk: 88,
                agyWk: 12,
                agy5h: 3,
                resetsCount: 3,
                resetsHighlighted: showResetsCard,
                resetsPress: pressAmount(frame, RESETS_CLICK),
              }}
            />
          </div>

          {/* UsageResetsCard popped cleanly above the Codex row (exact real usage-resets-card.png) */}
          {showResetsCard && (
            <div
              style={{
                position: 'absolute',
                left: 14,
                bottom: 822 - FOOTER_TOP + 12,
                zIndex: 35,
                opacity: resetsIn,
                transform: resetsIn < 0.999 ? `translateY(${((1 - resetsIn) * 12).toFixed(1)}px) scale(${(0.96 + 0.04 * resetsIn).toFixed(3)})` : 'none',
                transformOrigin: '50% 100%',
              }}
            >
              <UsageResetsCard
                vendor="Codex"
                available={3}
                resets={[
                  { kind: 'Full reset', expiry: 'expires Thu 08:45', urgent: true },
                  { kind: 'Full reset', expiry: 'expires Sun 22 Mar 12:41' },
                  { kind: 'Full reset', expiry: 'expires Sun 5 Apr 07:00' },
                ]}
              />
            </div>
          )}

          {/* "AiTerm quit" label stays crisp over the dissolved sidebar */}
          {frame >= quitAt && (
            <div
              style={{
                position: 'absolute',
                inset: 0,
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'center',
                zIndex: 40,
              }}
            >
              <div
                style={{
                  display: 'inline-flex',
                  alignItems: 'center',
                  gap: 10,
                  padding: '12px 18px',
                  borderRadius: 14,
                  backgroundColor: 'rgba(30, 31, 35, 0.88)',
                  border: '1px solid rgba(255,255,255,0.12)',
                  boxShadow: '0 20px 50px rgba(0,0,0,0.6), inset 0 1px 0 rgba(255,255,255,0.1)',
                  fontFamily: FontFamily.system,
                  opacity: quitLabelIn,
                  transform: `scale(${(0.9 + 0.1 * quitLabelIn).toFixed(3)})`,
                }}
              >
                <span style={{ width: 8, height: 8, borderRadius: '50%', backgroundColor: Palette.tertiary }} />
                <span style={{ fontSize: 17, fontWeight: 600, color: Palette.text }}>AiTerm quit</span>
                <span style={{ fontSize: 13, color: Palette.muted }}>sidebar closed</span>
              </div>
            </div>
          )}
        </div>

        {/* Right pane: iTerm2 (Beat 1) → Backpack hardware showcase (Beat 2) → live iTerm2 after ⌘Q (Beat 3) */}
        <div style={{ position: 'relative', width: 1022, height: 822 }}>
          {frame < BACKPACK_IN + 20 && (
            <div style={{ position: 'absolute', inset: 0, opacity: 1 - backpackCardIn }}>
              <ITermWindow
                width={1020}
                height={820}
                windowTitle="refactor/session-tracker"
                lines={HERO_TERMINAL_LINES.slice(0, 12)}
                promptLine=""
              />
            </div>
          )}
          {frame >= BACKPACK_IN && cardOut > 0 && (
            <div
              style={{
                position: 'absolute',
                inset: 0,
                width: 1020,
                height: 820,
                borderRadius: 14,
                backgroundColor: Palette.surface,
                border: `1px solid ${Palette.borderStrong}`,
                boxShadow: '0 32px 90px rgba(0, 0, 0, 0.72), inset 0 1px 0 rgba(255,255,255,0.08)',
                padding: '44px 48px',
                boxSizing: 'border-box',
                display: 'flex',
                flexDirection: 'column',
                justifyContent: 'space-between',
                opacity: backpackCardIn * cardOut,
                transform: `translateY(${(1 - backpackCardIn) * 20}px) scale(${(1 - 0.03 * (1 - cardOut)).toFixed(4)})`,
                fontFamily: FontFamily.system,
                overflow: 'hidden',
              }}
            >
              <div>
                <div
                  style={{
                    display: 'inline-flex',
                    alignItems: 'center',
                    gap: 8,
                    padding: '5px 12px',
                    borderRadius: 999,
                    backgroundColor: backpackOn ? Palette.statusChipFinishedFill : Palette.statusChipQuietFill,
                    border: `1px solid ${backpackOn ? Palette.statusChipFinishedStroke : Palette.statusChipQuietStroke}`,
                    color: backpackOn ? Palette.green : Palette.muted,
                    fontSize: 12,
                    fontWeight: 600,
                  }}
                >
                  <span
                    style={{
                      width: 7,
                      height: 7,
                      borderRadius: '50%',
                      backgroundColor: backpackOn ? Palette.green : Palette.muted,
                      boxShadow: backpackOn
                        ? `0 0 ${(4 + 6 * Math.sin(frame * 0.12) ** 2).toFixed(1)}px ${Palette.green}`
                        : undefined,
                    }}
                  />
                  {backpackOn ? 'Backpack Mode active' : 'Lid reopened · Backpack Mode off'}
                </div>
                <div style={{ fontSize: 34, fontWeight: 650, letterSpacing: '-0.028em', color: Palette.text, marginTop: 16 }}>
                  Keep agents shipping with the lid closed.
                </div>
                <div style={{ fontSize: 16, color: Palette.muted, marginTop: 8, lineHeight: 1.5 }}>
                  Joins your phone’s hotspot automatically, stops safely at 10% battery, and sleeps once your agents finish.
                </div>
              </div>

              <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center' }}>
                <MacBook lid={lidCloseProg} frame={frame} />
                <div style={{ display: 'flex', gap: 14, marginTop: 6 }}>
                  {['Phone hotspot auto-join', '10% battery cutoff', 'Auto-sleep when done'].map((pill, i) => {
                    const s = springAt(frame, BACKPACK_IN + 30 + i * 8, { damping: 16, stiffness: 200 });
                    return (
                      <span
                        key={pill}
                        style={{
                          padding: '6px 12px',
                          borderRadius: Radius.chip,
                          backgroundColor: Palette.surfaceRaised,
                          border: `1px solid ${Palette.border}`,
                          fontSize: 12.5,
                          color: Palette.text,
                          opacity: s,
                          transform: `translateY(${((1 - s) * 8).toFixed(2)}px)`,
                        }}
                      >
                        <span style={{ color: Palette.green }}>✓</span> {pill}
                      </span>
                    );
                  })}
                </div>
              </div>
              <div />
            </div>
          )}
          {frame >= quitAt && (
            <div
              style={{
                position: 'absolute',
                inset: 0,
                opacity: termBack,
                transform: `translateY(${((1 - termBack) * 16).toFixed(2)}px)`,
              }}
            >
              <ITermWindow
                width={1020}
                height={820}
                windowTitle="refactor/session-tracker — still running"
                lines={liveTerm}
                promptLine=""
              />
              <div
                style={{
                  position: 'absolute',
                  right: 22,
                  top: 72,
                  display: 'inline-flex',
                  alignItems: 'center',
                  gap: 8,
                  padding: '7px 12px',
                  borderRadius: 999,
                  backgroundColor: Palette.statusChipFinishedFill,
                  border: `1px solid ${Palette.statusChipFinishedStroke}`,
                  color: Palette.green,
                  fontFamily: FontFamily.system,
                  fontSize: 12.5,
                  fontWeight: 600,
                  opacity: springAt(frame, quitAt + 30),
                }}
              >
                <span style={{ width: 7, height: 7, borderRadius: '50%', backgroundColor: Palette.green, boxShadow: `0 0 8px ${Palette.green}` }} />
                iTerm2 & agents keep running
              </div>
            </div>
          )}
        </div>
      </div>
      <Cursor keys={cursorKeys} />
    </CameraStage>
  );
};
