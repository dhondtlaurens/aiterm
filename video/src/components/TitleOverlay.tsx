import React from 'react';
import { Easing, interpolate, spring, useCurrentFrame, useVideoConfig } from 'remotion';
import { FontFamily, Palette } from '../design/tokens';
import { Kbd } from './Kbd';

const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

const isShortcutWord = (w: string) => /[⌘⇧⌥⌃↩⎋↑↓]/.test(w);
const bare = (w: string) => w.replace(/[.,:;!?—]+$/g, '').replace(/^[(“"]+|[)”"]+$/g, '');

export interface KineticWordsProps {
  text: string;
  startFrame: number;
  endFrame?: number;
  stagger?: number;
  style?: React.CSSProperties;
  emphasis?: string[];
  emphasisColor?: string;
  wordStyle?: (word: string, idx: number) => React.CSSProperties | undefined;
}

/**
 * Crisp masked word-by-word reveal with clean accent emphasis and zero blurry text halos.
 */
export const KineticWords: React.FC<KineticWordsProps> = ({
  text,
  startFrame,
  endFrame,
  stagger = 2.2,
  style,
  emphasis = [],
  emphasisColor = Palette.accent,
  wordStyle,
}) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const words = text.split(/\s+/).filter(Boolean);
  const emph = new Set(emphasis.map((e) => e.toLowerCase()));
  const n = words.length;

  return (
    <span style={{ display: 'inline', ...style }}>
      {words.map((word, i) => {
        const local = frame - startFrame - i * stagger;
        const raw = spring({
          frame: local,
          fps,
          config: { damping: 20, stiffness: 210, mass: 0.85 },
        });
        const s = local >= 26 ? 1 : raw;
        let exitT = 0;
        if (endFrame !== undefined) {
          const eStart = endFrame - 16 + (i / Math.max(1, n)) * 6;
          exitT = interpolate(frame, [eStart, eStart + 10], [0, 1], { ...CLAMP, easing: Easing.in(Easing.cubic) });
        }
        const settled = local >= 26 && exitT === 0;
        const ty = settled ? 0 : (1 - s) * 112 - exitT * 115;
        const isEmph = emph.has(bare(word).toLowerCase()) || isShortcutWord(word);
        const underline = isEmph
          ? interpolate(local, [8, 20], [0, 1], { ...CLAMP, easing: Easing.out(Easing.cubic) }) * (1 - exitT)
          : 0;

        return (
          <React.Fragment key={i}>
            <span
              style={{
                display: 'inline-block',
                overflow: settled ? 'visible' : 'hidden',
                verticalAlign: 'top',
                paddingTop: '0.04em',
                paddingBottom: '0.16em',
                marginBottom: '-0.16em',
                position: 'relative',
              }}
            >
              <span
                style={{
                  display: 'inline-block',
                  transform: settled ? 'none' : `translateY(${ty.toFixed(1)}%)`,
                  opacity: settled ? 1 : Math.min(1, s * 1.6),
                  ...(isEmph ? { color: '#FFFFFF' } : null),
                  ...wordStyle?.(word, i),
                }}
              >
                {word}
              </span>
              {isEmph && (
                <span
                  style={{
                    position: 'absolute',
                    left: 0,
                    right: 0,
                    bottom: '0.06em',
                    height: 2,
                    borderRadius: 1,
                    backgroundColor: emphasisColor,
                    transform: `scaleX(${underline.toFixed(3)})`,
                    opacity: underline,
                  }}
                />
              )}
            </span>
            {i < n - 1 ? ' ' : null}
          </React.Fragment>
        );
      })}
    </span>
  );
};

/** Crisp dark pill badge with clean 1px border (no blurry halo). */
export const GlassPill: React.FC<{
  reveal: number;
  children: React.ReactNode;
  style?: React.CSSProperties;
}> = ({ reveal, children, style }) => {
  const done = reveal >= 0.995;
  return (
    <div
      style={{
        position: 'relative',
        display: 'inline-flex',
        alignItems: 'center',
        gap: 10,
        padding: '6px 14px',
        borderRadius: 999,
        backgroundColor: Palette.surface,
        border: `1px solid ${Palette.borderStrong}`,
        clipPath: done ? undefined : `inset(-2px ${((1 - reveal) * 100).toFixed(1)}% -2px 0 round 999px)`,
        opacity: done ? 1 : Math.min(1, reveal * 2),
        ...style,
      }}
    >
      {children}
    </div>
  );
};

export interface CalloutBannerProps {
  eyebrow: string;
  headline: string;
  subline?: string;
  shortcut?: string;
  shortcutLabel?: string;
  startFrame: number;
  endFrame: number;
  position?: 'top' | 'bottom';
  accentColor?: string;
  emphasis?: string[];
}

/**
 * Crisp screen-space header banner with solid matte backing so headlines stay 100% legible
 * with zero foggy blur or gradient banding.
 */
export const CalloutBanner: React.FC<CalloutBannerProps> = ({
  eyebrow,
  headline,
  subline,
  shortcut,
  shortcutLabel,
  startFrame,
  endFrame,
  position = 'top',
  accentColor = Palette.accent,
  emphasis = [],
}) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  if (frame < startFrame - 2 || frame > endFrame + 2) return null;

  const pillIn = spring({ frame: frame - startFrame, fps, config: { damping: 20, stiffness: 200, mass: 0.8 } });
  const exit = interpolate(frame, [endFrame - 14, endFrame], [1, 0], { ...CLAMP, easing: Easing.in(Easing.cubic) });
  const pillReveal = Math.min(pillIn, exit);

  const subIn = spring({ frame: frame - startFrame - 12, fps, config: { damping: 22, stiffness: 180, mass: 0.85 } });
  const subOpacity = Math.min(subIn, exit);
  const subSettled = frame - startFrame >= 36 && exit >= 0.999;

  return (
    <div
      style={{
        position: 'absolute',
        left: 0,
        right: 0,
        ...(position === 'top'
          ? {
              top: 0,
              paddingTop: 26,
              paddingBottom: 22,
              backgroundColor: 'rgba(11, 12, 15, 0.94)',
              borderBottom: `1px solid ${Palette.border}`,
            }
          : {
              bottom: 0,
              paddingBottom: 26,
              paddingTop: 22,
              backgroundColor: 'rgba(11, 12, 15, 0.94)',
              borderTop: `1px solid ${Palette.border}`,
            }),
        display: 'flex',
        flexDirection: 'column',
        alignItems: 'center',
        justifyContent: 'center',
        pointerEvents: 'none',
        zIndex: 40,
        opacity: Math.min(1, pillIn * 1.4) * exit,
      }}
    >
      <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center' }}>
        <GlassPill reveal={pillReveal} style={{ marginBottom: 9 }}>
          <span
            style={{
              width: 7,
              height: 7,
              borderRadius: '50%',
              backgroundColor: accentColor,
              flexShrink: 0,
            }}
          />
          <span
            style={{
              fontFamily: FontFamily.system,
              fontSize: 12,
              fontWeight: 600,
              letterSpacing: '0.09em',
              textTransform: 'uppercase',
              color: Palette.muted,
            }}
          >
            {eyebrow}
          </span>
          {shortcut && (
            <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, marginLeft: 4 }}>
              <Kbd keys={shortcut} size="sm" />
              {shortcutLabel && (
                <span style={{ fontSize: 12, color: Palette.text, fontWeight: 500 }}>{shortcutLabel}</span>
              )}
            </span>
          )}
        </GlassPill>

        <div
          style={{
            fontFamily: FontFamily.display,
            fontSize: 36,
            fontWeight: 650,
            letterSpacing: '-0.028em',
            color: Palette.text,
            textAlign: 'center',
            maxWidth: 1380,
            lineHeight: 1.15,
            padding: '0 40px',
          }}
        >
          <KineticWords
            text={headline}
            startFrame={startFrame + 2}
            endFrame={endFrame}
            emphasis={emphasis}
            emphasisColor={accentColor}
          />
        </div>

        {subline && (
          <div
            style={{
              marginTop: 7,
              fontFamily: FontFamily.system,
              fontSize: 16.5,
              fontWeight: 450,
              color: Palette.muted,
              textAlign: 'center',
              maxWidth: 1120,
              opacity: subOpacity,
              transform: subSettled ? 'none' : `translateY(${((1 - subIn) * 8).toFixed(1)}px)`,
            }}
          >
            {subline}
          </div>
        )}
      </div>
    </div>
  );
};
