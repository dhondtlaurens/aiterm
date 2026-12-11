import React from 'react';
import { Easing, interpolate, spring, useCurrentFrame, useVideoConfig } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { ITermWindow } from '../components/ITermWindow';
import { Sidebar } from '../components/Sidebar';
import { GlassPill, KineticWords } from '../components/TitleOverlay';
import { ProviderGlyph, VendorMark } from '../components/VendorMark';
import { FontFamily, Palette, Radius } from '../design/tokens';
import { HERO_PROJECT_GROUPS, HERO_TERMINAL_LINES } from '../fixtures';
import { springAt } from '../motion';
import { ACTS } from '../timeline';

const MARKS: Array<{ kind: 'agent' | 'host'; id: string }> = [
  { kind: 'agent', id: 'shell' },
  { kind: 'agent', id: 'claude' },
  { kind: 'agent', id: 'codex' },
  { kind: 'agent', id: 'agy' },
  { kind: 'agent', id: 'pi' },
  { kind: 'host', id: 'jira' },
  { kind: 'host', id: 'gitlab' },
  { kind: 'host', id: 'github' },
];

export const Act7Outro: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  // Act 7 = 10s (600 frames: 128s..138s)
  const enter = spring({ frame: frame - 10, fps, config: { damping: 20, stiffness: 120 } });
  const logoIn = spring({ frame: frame - 35, fps, config: { damping: 18, stiffness: 130 } });
  const stripIn = spring({ frame: frame - 85, fps, config: { damping: 20, stiffness: 135 } });
  const ctaIn = spring({ frame: frame - 125, fps, config: { damping: 20, stiffness: 135 } });

  const sec = frame / fps;
  const shimmerX = interpolate(frame, [70, 150], [-60, 160], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.inOut(Easing.cubic) });
  const shimmer2 = interpolate(frame, [330, 410], [-60, 160], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.inOut(Easing.cubic) });
  const sweep = frame < 250 ? shimmerX : shimmer2;
  const breath = 0.5 + 0.5 * Math.sin(sec * Math.PI * 0.9);

  const actDuration = ACTS[7].durationFrames;
  const finalFade = interpolate(frame, [actDuration - 60, actDuration - 4], [1, 0], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
    easing: Easing.in(Easing.cubic),
  });

  const bgScale = interpolate(frame, [0, actDuration - 20], [0.88, 0.94], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
  });

  const hud = (
    <div
      style={{
        position: 'absolute',
        inset: 0,
        display: 'flex',
        flexDirection: 'column',
        alignItems: 'center',
        justifyContent: 'center',
        opacity: finalFade,
        zIndex: 30,
      }}
    >
      {/* Main crisp dark centerpiece (no blurry backdrop or fuzzy glow smears) */}
      <div
        style={{
          padding: '48px 72px',
          borderRadius: 24,
          backgroundColor: Palette.surface,
          border: `1px solid ${Palette.borderStrong}`,
          position: 'relative',
          boxShadow: '0 40px 100px rgba(0, 0, 0, 0.78)',
          display: 'flex',
          flexDirection: 'column',
          alignItems: 'center',
          textAlign: 'center',
          opacity: logoIn,
          transform: logoIn < 0.999 ? `translateY(${((1 - logoIn) * 20).toFixed(1)}px) scale(${(0.96 + 0.04 * logoIn).toFixed(3)})` : 'none',
        }}
      >
        <div
          style={{
            fontFamily: FontFamily.display,
            fontSize: 96,
            fontWeight: 750,
            letterSpacing: '-0.045em',
            lineHeight: 1.02,
            color: '#FFFFFF',
          }}
        >
          <KineticWords
            text="AiTerm"
            startFrame={40}
            wordStyle={() => ({
              color: '#FFFFFF',
            })}
          />
        </div>

        <div
          style={{
            marginTop: 14,
            fontFamily: FontFamily.display,
            fontSize: 26,
            fontWeight: 500,
            letterSpacing: '-0.02em',
            color: Palette.muted,
          }}
        >
          <KineticWords
            text="Native macOS · Real iTerm2 · Open Source (GPL-3.0)"
            startFrame={60}
            stagger={2}
            emphasis={['iTerm2', 'Open', 'Source']}
            wordStyle={(w) => (w === '·' ? { color: Palette.tertiary } : undefined)}
          />
        </div>

        {/* Supported shell, harnesses & integrations strip */}
        <div
          style={{
            marginTop: 32,
            display: 'flex',
            alignItems: 'center',
            gap: 14,
            padding: '10px 20px',
            borderRadius: 999,
            backgroundColor: Palette.surface,
            border: `1px solid ${Palette.border}`,
            opacity: stripIn,
            transform: stripIn < 0.999 ? `translateY(${((1 - stripIn) * 14).toFixed(1)}px)` : 'none',
          }}
        >
          {MARKS.map((m, i) => {
            const s = springAt(frame, 92 + i * 5, { damping: 14, stiffness: 210 });
            return (
              <React.Fragment key={m.id}>
                {(i === 1 || i === 5) && <span style={{ width: 1, height: 18, backgroundColor: Palette.borderStrong, margin: '0 4px' }} />}
                <span
                  style={{
                    display: 'inline-flex',
                    transform: s < 0.999 ? `translateY(${((1 - s) * 14).toFixed(1)}px) scale(${s.toFixed(3)})` : 'none',
                    opacity: Math.min(1, s * 1.5),
                  }}
                >
                  {m.kind === 'agent' ? (
                    <VendorMark agent={m.id as 'claude' | 'codex' | 'agy' | 'pi' | 'shell'} size={24} scopeId={`outro_${m.id}`} />
                  ) : (
                    <ProviderGlyph provider={m.id as 'jira' | 'gitlab' | 'github'} size={18} scopeId={`outro_${m.id}`} />
                  )}
                </span>
              </React.Fragment>
            );
          })}
        </div>

        {/* GitHub CTA pill */}
        <div
          style={{
            marginTop: 32,
            padding: '13px 28px',
            borderRadius: Radius.group + 2,
            backgroundColor: Palette.accent,
            color: Palette.onAccent,
            fontFamily: FontFamily.mono,
            fontSize: 20,
            fontWeight: 600,
            letterSpacing: '-0.01em',
            boxShadow: '0 8px 24px rgba(0, 0, 0, 0.45)',
            opacity: ctaIn,
            transform: ctaIn < 0.999 ? `translateY(${((1 - ctaIn) * 12).toFixed(1)}px)` : 'none',
            position: 'relative',
            overflow: 'hidden',
          }}
        >
          <span style={{ position: 'relative' }}>github.com/dhondtlaurens/aiterm</span>
        </div>
        <GlassPill reveal={springAt(frame, 150)} style={{ marginTop: 18 }}>
          <span style={{ fontFamily: FontFamily.system, fontSize: 12.5, fontWeight: 600, letterSpacing: '0.08em', textTransform: 'uppercase', color: Palette.muted }}>
            Free & open source · GPL-3.0
          </span>
        </GlassPill>
      </div>
    </div>
  );

  return (
    <CameraStage scale={bgScale} glowColor={Palette.accent} glowOpacity={0.22 * finalFade} hud={hud} exitPush={false}>
      {/* Softly dimmed hero AiTerm + iTerm2 desktop drifting gently behind the outro lockup */}
      <div
        style={{
          display: 'flex',
          gap: 20,
          opacity: 0.22 * enter * finalFade,
          transform: 'scale(0.92)',
        }}
      >
        <Sidebar
          width={400}
          height={840}
          projectGroups={HERO_PROJECT_GROUPS}
          operatorFoldedChip={{ kind: 'finished', count: 3 }}
          operatorSignalCount={3}
          footer={{
            backpackMode: true,
            contextAgent: 'claude',
            contextPct: 38,
            cpuPct: 21,
            ramPct: 58,
            batPct: 68,
            claudeWk: 61,
            claude5h: 42,
            codexWk: 17,
            agyWk: 24,
            agy5h: 8,
          }}
        />
        <ITermWindow
          width={1060}
          height={840}
          windowTitle="refactor/session-tracker"
          lines={HERO_TERMINAL_LINES}
          promptLine=""
        />
      </div>
    </CameraStage>
  );
};
