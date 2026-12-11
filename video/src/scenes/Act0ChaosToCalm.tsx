import React from 'react';
import { Easing, interpolate, spring, useCurrentFrame, useVideoConfig } from 'remotion';
import { CameraStage } from '../components/CameraStage';
import { ITermWindow, streamLines } from '../components/ITermWindow';
import { MacWindow } from '../components/MacWindow';
import { Sidebar } from '../components/Sidebar';
import { KineticWords } from '../components/TitleOverlay';
import { VendorMark } from '../components/VendorMark';
import { FontFamily, Palette } from '../design/tokens';
import { HERO_PROJECT_GROUPS, HERO_TERMINAL_LINES } from '../fixtures';
import { springAt, typeOn } from '../motion';
import { ACTS, DROP_FRAME, REVEAL_FRAME } from '../timeline';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

type Alert = 'red' | 'amber' | null;

const CHAOS_WINDOWS: Array<{ x: number; y: number; rot: number; title: string; lines: string[]; alert: Alert }> = [
  { x: -490, y: -230, rot: -5, title: 'zsh — ~/Sites/acme (HEAD detached)', lines: ['error: cannot checkout main', 'uncommitted changes in 4 files', '❯ git stash?'], alert: 'red' },
  { x: 380, y: -250, rot: 4.5, title: 'claude — tab 7 of 14', lines: ['? Allow Bash(git push --force)? [y/N]', '  (waiting 18m for approval...)'], alert: 'amber' },
  { x: -340, y: 190, rot: 3.5, title: 'codex — ~/Sites/aiterm', lines: ['Running pytest...', 'Conflict in SidebarView.swift', 'Which branch am I on?'], alert: 'red' },
  { x: 430, y: 170, rot: -4, title: 'agy — ~/Sites/acme-2', lines: ['Reviewing !87...', 'Error: working tree dirty', 'Switching tabs...'], alert: 'amber' },
  { x: 10, y: -190, rot: 1.8, title: 'iTerm2 — Default (11 tabs)', lines: ['claude | codex | zsh | ssh | zsh | agy | zsh', '✳ Done (unread 24m ago)'], alert: null },
  { x: -70, y: 230, rot: -2.2, title: 'ssh -N -L 5432:db:5432', lines: ['client_loop: broken pipe', 'Reconnecting...'], alert: 'red' },
];

const TOASTS = [
  { at: 58, app: 'Claude Code', body: 'Permission needed: git push --force', color: Palette.amber },
  { at: 112, app: 'Codex', body: '3 tests failed — which tab was that?', color: Palette.destructive },
  { at: 166, app: 'iTerm2', body: 'Session ended: ssh tunnel to db', color: Palette.destructive },
  { at: 214, app: 'Antigravity', body: 'Waiting for input in tab 11', color: Palette.amber },
];

const lineColor = (l: string) =>
  l.includes('?') || l.includes('waiting') || l.includes('Waiting')
    ? Palette.amber
    : /error|Error|Conflict|broken/.test(l)
      ? Palette.destructive
      : Palette.muted;

export const Act0ChaosToCalm: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  // Phase 1: 0..DROP_FRAME — Chaos (frantic alerts, trembling windows, toasts)
  // Phase 2: DROP_FRAME (Beat 9) — high-contrast implosion + shockwave flash
  // Phase 3: REVEAL_FRAME (Beat 10)..end — AiTerm + iTerm2 sweep in with a 3D perspective settle
  const actDuration = ACTS[0].durationFrames;
  const implode = interpolate(frame, [DROP_FRAME - 16, DROP_FRAME + 6], [0, 1], { ...CLAMP, easing: Easing.in(Easing.cubic) });
  const tremble = interpolate(frame, [40, DROP_FRAME - 14], [0.4, 3.4], CLAMP);

  const calmReveal = spring({ frame: frame - REVEAL_FRAME, fps, config: { damping: 24, stiffness: 62, mass: 1.15 } });
  const calmExit = interpolate(frame, [actDuration - 30, actDuration], [1, 0], CLAMP);

  const desktopScale = interpolate(calmReveal, [0, 1], [0.8, 0.9]);
  const desktopY = interpolate(calmReveal, [0, 1], [150, 48]);
  const desktopRot = 10 * (1 - calmReveal);

  const flash = interpolate(frame, [DROP_FRAME - 2, DROP_FRAME + 1, DROP_FRAME + 24], [0, 0.85, 0], { ...CLAMP, easing: Easing.out(Easing.cubic) });
  const shock = interpolate(frame, [DROP_FRAME, DROP_FRAME + 56], [0, 1], { ...CLAMP, easing: Easing.out(Easing.cubic) });

  const termLines = streamLines(HERO_TERMINAL_LINES, frame, REVEAL_FRAME + 50, 4.2, 2);

  const glowMix = frame < DROP_FRAME + 6 ? Palette.amber : Palette.accent;

  return (
    <CameraStage
      settle={false}
      glowColor={glowMix}
      glowOpacity={frame < 300 ? 0.13 * (1 - implode) + 0.05 * Math.sin(frame * 0.2) ** 2 : 0.17 * calmReveal * calmExit}
      beat={frame < 300 ? 0 : 1}
    >
      {/* PHASE 1: CHAOTIC SCATTERED TERMINALS */}
      {frame < 312 && (
        <div style={{ position: 'absolute', inset: 0, display: 'flex', alignItems: 'center', justifyContent: 'center' }}>
          {CHAOS_WINDOWS.map((win, idx) => {
            const popStart = idx * 14;
            const pop = spring({ frame: frame - popStart, fps, config: { damping: 15, stiffness: 160 } });
            const jitterX = Math.sin((frame + idx * 37) * 0.04) * 5 + Math.sin(frame * 1.9 + idx * 3.1) * tremble;
            const jitterY = Math.cos((frame + idx * 23) * 0.035) * 5 + Math.cos(frame * 2.3 + idx * 1.7) * tremble;
            const toCenter = 1 - implode * 0.97;
            const flyX = win.x * toCenter + jitterX * (1 - implode);
            const flyY = win.y * toCenter + jitterY * (1 - implode);
            const scale = pop * interpolate(implode, [0, 1], [1, 0.16]);
            const alpha = pop * (1 - implode) * 0.86;
            const pulse = win.alert ? Math.max(0, Math.sin((frame + idx * 17) * 0.16)) ** 2 : 0;
            const alertRgb = win.alert === 'red' ? '255, 66, 69' : '255, 146, 48';

            return (
              <div
                key={idx}
                style={{
                  position: 'absolute',
                  opacity: alpha,
                  transform: `translate(${flyX}px, ${flyY}px) rotate(${win.rot * (1 + implode * 3)}deg) scale(${scale})`,
                  filter: implode > 0.05 ? `blur(${(implode * 6).toFixed(2)}px)` : undefined,
                  borderRadius: 14,
                  boxShadow: win.alert
                    ? `0 0 ${(26 + 30 * pulse).toFixed(0)}px rgba(${alertRgb}, ${(0.12 + 0.32 * pulse).toFixed(2)})`
                    : undefined,
                }}
              >
                <MacWindow width={520} height={240} title={win.title} background="#15161A" focused={idx === 1}>
                  {win.alert && (
                    <div
                      style={{
                        position: 'absolute',
                        inset: 0,
                        border: `1px solid rgba(${alertRgb}, ${(0.15 + 0.5 * pulse).toFixed(2)})`,
                        borderRadius: 0,
                        pointerEvents: 'none',
                      }}
                    />
                  )}
                  <div
                    style={{
                      padding: '14px 18px',
                      fontFamily: FontFamily.mono,
                      fontSize: 13.5,
                      lineHeight: 1.65,
                      color: Palette.muted,
                    }}
                  >
                    {win.lines.map((l, li) => {
                      const start = popStart + 8 + li * 22;
                      const typed = typeOn(l, frame, start, 1.1, idx * 10 + li);
                      if (frame < start) return null;
                      const isLast = typed.length < l.length || li === win.lines.length - 1;
                      return (
                        <div key={li} style={{ color: lineColor(l) }}>
                          {typed}
                          {isLast && Math.floor((frame + idx * 5) / 14) % 2 === 0 && (
                            <span
                              style={{
                                display: 'inline-block',
                                width: 8,
                                height: 15,
                                marginLeft: 2,
                                verticalAlign: 'text-bottom',
                                backgroundColor: Palette.text,
                                opacity: 0.8,
                              }}
                            />
                          )}
                        </div>
                      );
                    })}
                  </div>
                </MacWindow>
              </div>
            );
          })}

          {/* Frantic notification toasts stacking top-right */}
          {TOASTS.map((t, i) => {
            const s = spring({ frame: frame - t.at, fps, config: { damping: 16, stiffness: 190 } });
            if (frame < t.at) return null;
            const stackY = 40 + i * 78;
            return (
              <div
                key={t.app}
                style={{
                  position: 'absolute',
                  right: 46,
                  top: stackY,
                  width: 360,
                  padding: '12px 14px',
                  borderRadius: 14,
                  backgroundColor: 'rgba(42, 44, 49, 0.86)',
                  border: '1px solid rgba(255,255,255,0.1)',
                  boxShadow: `0 18px 40px rgba(0,0,0,0.55), inset 0 1px 0 rgba(255,255,255,0.08), 0 0 0 1px ${t.color}22`,
                  backdropFilter: 'blur(18px)',
                  fontFamily: FontFamily.system,
                  opacity: s * (1 - implode),
                  transform: `translate(${((1 - s) * 420 - implode * 700).toFixed(1)}px, ${(implode * 220).toFixed(1)}px) scale(${1 - implode * 0.6})`,
                  zIndex: 15,
                  display: 'flex',
                  gap: 10,
                  alignItems: 'center',
                }}
              >
                <span
                  style={{
                    width: 9,
                    height: 9,
                    borderRadius: '50%',
                    backgroundColor: t.color,
                    boxShadow: `0 0 10px ${t.color}`,
                    flexShrink: 0,
                  }}
                />
                <div>
                  <div style={{ fontSize: 12.5, fontWeight: 650, color: Palette.text }}>{t.app}</div>
                  <div style={{ fontSize: 12, color: Palette.muted, marginTop: 1 }}>{t.body}</div>
                </div>
              </div>
            );
          })}

          {/* Opening chaos headline */}
          <div
            style={{
              position: 'relative',
              zIndex: 20,
              opacity: interpolate(frame, [8, 20], [0, 1], CLAMP) * (1 - implode),
              transform: `scale(${(0.94 + 0.06 * springAt(frame, 10) - implode * 0.3).toFixed(4)})`,
              textAlign: 'center',
              padding: '30px 56px',
              borderRadius: 26,
              backgroundColor: 'rgba(10, 11, 14, 0.74)',
              border: '1px solid rgba(255,255,255,0.1)',
              backdropFilter: 'blur(22px) saturate(140%)',
              boxShadow: '0 30px 90px rgba(0, 0, 0, 0.8), inset 0 1px 0 rgba(255,255,255,0.1)',
            }}
          >
            <div
              style={{
                fontFamily: FontFamily.display,
                fontSize: 66,
                fontWeight: 700,
                letterSpacing: '-0.035em',
                color: Palette.text,
                lineHeight: 1.08,
              }}
            >
              <KineticWords text="Too many agents." startFrame={18} endFrame={282} stagger={4} />
            </div>
            <div
              style={{
                fontFamily: FontFamily.display,
                fontSize: 66,
                fontWeight: 700,
                letterSpacing: '-0.035em',
                color: Palette.muted,
                lineHeight: 1.08,
                marginTop: 4,
              }}
            >
              <KineticWords
                text="Zero clarity."
                startFrame={70}
                endFrame={286}
                stagger={5}
                emphasis={['clarity']}
                emphasisColor={Palette.destructive}
              />
            </div>
          </div>
        </div>
      )}

      {/* THE DROP: high-contrast flash + shockwave ring */}
      {flash > 0.001 && (
        <div
          style={{
            position: 'absolute',
            inset: 0,
            background: 'radial-gradient(circle at 50% 50%, rgba(255,255,255,1) 0%, rgba(235,244,255,0.9) 7%, rgba(120,180,255,0.35) 20%, rgba(0,122,255,0) 42%)',
            mixBlendMode: 'screen',
            opacity: flash,
            zIndex: 50,
            pointerEvents: 'none',
          }}
        />
      )}
      {shock > 0 && shock < 1 && (
        <div
          style={{
            position: 'absolute',
            left: 960 - 1100 * shock,
            top: 540 - 1100 * shock,
            width: 2200 * shock,
            height: 2200 * shock,
            borderRadius: '50%',
            border: '2px solid rgba(200, 225, 255, 0.9)',
            boxShadow: '0 0 40px rgba(0, 122, 255, 0.7), inset 0 0 40px rgba(0, 122, 255, 0.5)',
            opacity: 0.6 * (1 - shock),
            zIndex: 49,
            pointerEvents: 'none',
          }}
        />
      )}

      {/* PHASE 3: CALM AITERM HERO REVEAL */}
      {frame >= 326 && (
        <div
          style={{
            position: 'absolute',
            inset: 0,
            display: 'flex',
            flexDirection: 'column',
            alignItems: 'center',
            justifyContent: 'flex-start',
            opacity: calmExit,
          }}
        >
          {/* Brand hero header above desktop */}
          <div style={{ marginTop: 40, textAlign: 'center', zIndex: 30 }}>
            <div style={{ display: 'inline-flex', alignItems: 'center', gap: 16, marginBottom: 8 }}>
              <span
                style={{
                  fontFamily: FontFamily.display,
                  fontSize: 60,
                  fontWeight: 750,
                  letterSpacing: '-0.04em',
                  lineHeight: 1.05,
                }}
              >
                <KineticWords
                  text="AiTerm"
                  startFrame={372}
                  wordStyle={() => ({
                    backgroundImage: `linear-gradient(105deg, transparent ${(-40 + (frame - 380) * 1.2).toFixed(1)}%, rgba(255,255,255,0.95) ${(-30 + (frame - 380) * 1.2).toFixed(1)}%, transparent ${(-20 + (frame - 380) * 1.2).toFixed(1)}%), linear-gradient(180deg, #FFFFFF 0%, #B8BCC6 100%)`,
                    WebkitBackgroundClip: 'text',
                    backgroundClip: 'text',
                    WebkitTextFillColor: 'transparent',
                  })}
                />
              </span>
              <span
                style={{
                  display: 'inline-flex',
                  alignItems: 'center',
                  gap: 6,
                  padding: '6px 12px',
                  borderRadius: 999,
                  backgroundColor: 'rgba(30, 31, 35, 0.8)',
                  border: '1px solid rgba(255,255,255,0.1)',
                  boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.12)',
                  opacity: springAt(frame, 392),
                }}
              >
                {(['claude', 'codex', 'agy', 'pi', 'shell'] as const).map((a, i) => {
                  const s = spring({ frame: frame - 396 - i * 4, fps, config: { damping: 12, stiffness: 220 } });
                  return (
                    <span key={a} style={{ display: 'inline-flex', transform: `scale(${s}) translateY(${(1 - s) * 8}px)` }}>
                      <VendorMark agent={a} size={18} scopeId={`hero_${a}`} />
                    </span>
                  );
                })}
              </span>
            </div>
            <div
              style={{
                fontFamily: FontFamily.display,
                fontSize: 28,
                fontWeight: 500,
                letterSpacing: '-0.02em',
                color: Palette.muted,
              }}
            >
              <KineticWords
                text="Keep your coding agents organised across projects — in real iTerm2."
                startFrame={388}
                stagger={1.8}
                emphasis={['iTerm2']}
                wordStyle={(w) => (w.startsWith('iTerm2') ? { color: Palette.text, fontWeight: 600 } : undefined)}
              />
            </div>
          </div>

          {/* Real-fidelity AiTerm sidebar + iTerm2 desktop with a 3D perspective settle */}
          <div
            style={{
              display: 'flex',
              gap: 20,
              marginTop: -22,
              opacity: Math.min(1, calmReveal * 1.4),
              transform: `perspective(1800px) translateY(${desktopY}px) rotateX(${desktopRot.toFixed(3)}deg) scale(${desktopScale})`,
              transformOrigin: 'top center',
            }}
          >
            <Sidebar
              width={400}
              height={840}
              projectGroups={HERO_PROJECT_GROUPS}
              operatorFoldedChip={{ kind: 'needsInput', count: 2 }}
              operatorSignalCount={1}
              footer={{
                backpackMode: true,
                live: true,
                contextAgent: 'claude',
                contextPct: 38,
                cpuPct: 23,
                ramPct: 61,
                batPct: 64,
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
              tabs={[
                { title: 'refactor/session-tracker', shortcut: '⌘1', active: true },
                { title: 'refactor/session-tracker', shortcut: '⌘2', active: false },
              ]}
              lines={termLines}
              promptLine=""
            />
          </div>
        </div>
      )}
    </CameraStage>
  );
};
