import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { FontFamily, Palette, Radius } from '../design/tokens';
import { pressAmount, springAt } from '../motion';

export interface KbdProps {
  keys: string;
  accent?: boolean;
  size?: 'sm' | 'md' | 'lg' | 'xl';
  /** 0..1 physical depression (keycap travels down, shadow collapses, accent halo blooms). */
  pressed?: number;
}

export const Kbd: React.FC<KbdProps> = ({ keys, accent = false, size = 'md', pressed = 0 }) => {
  const dims =
    size === 'sm'
      ? { fontSize: 11, padX: 6, height: 20, travel: 1.5 }
      : size === 'lg'
        ? { fontSize: 15, padX: 10, height: 28, travel: 2 }
        : size === 'xl'
          ? { fontSize: 20, padX: 14, height: 40, travel: 3 }
          : { fontSize: 12, padX: 7, height: 22, travel: 1.5 };
  const depth = size === 'sm' ? 1 : 3;
  const p = pressed;

  return (
    <span
      style={{
        display: 'inline-flex',
        alignItems: 'center',
        justifyContent: 'center',
        height: dims.height,
        minWidth: size === 'xl' ? dims.height : undefined,
        padding: `0 ${dims.padX}px`,
        borderRadius: size === 'xl' ? 9 : Radius.chip,
        fontFamily: FontFamily.system,
        fontSize: dims.fontSize,
        fontWeight: 600,
        letterSpacing: '0.02em',
        fontVariantNumeric: 'tabular-nums',
        color: accent || p > 0.3 ? Palette.onAccent : Palette.text,
        backgroundColor: accent ? Palette.keycapFill : p > 0 ? Palette.controlActive : Palette.button,
        border: `1px solid ${accent ? Palette.keycapStroke : p > 0 ? 'rgba(0, 122, 255, 0.65)' : Palette.borderStrong}`,
        boxShadow: [
          `0 ${(depth * (1 - p)).toFixed(2)}px 0 rgba(0, 0, 0, 0.55)`,
          'inset 0 1px 0 rgba(255, 255, 255, 0.10)',
          p > 0 ? `0 0 ${(18 * p).toFixed(1)}px rgba(0, 122, 255, ${(0.55 * p).toFixed(2)})` : '',
        ]
          .filter(Boolean)
          .join(', '),
        transform: `translateY(${(dims.travel * p).toFixed(2)}px)`,
        lineHeight: 1,
        verticalAlign: 'middle',
      }}
    >
      {keys}
    </span>
  );
};

/**
 * Screen-space keystroke HUD: a frosted pill of large keycaps that physically depress on `at`
 * so every shortcut-driven UI change feels triggered by a real keypress.
 */
export const KeyStrokeHud: React.FC<{
  keys: string[];
  at: number;
  label?: string;
  hold?: number;
}> = ({ keys, at, label, hold = 58 }) => {
  const frame = useCurrentFrame();
  if (frame < at - 16 || frame > at + hold + 14) return null;
  const inS = springAt(frame, at - 16, { damping: 18, stiffness: 210 });
  const out = interpolate(frame, [at + hold, at + hold + 14], [1, 0], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
    easing: Easing.in(Easing.cubic),
  });
  const vis = Math.min(inS, out);

  return (
    <div
      style={{
        position: 'absolute',
        left: 0,
        right: 0,
        bottom: 42,
        display: 'flex',
        justifyContent: 'center',
        zIndex: 45,
        pointerEvents: 'none',
        opacity: vis,
        transform: `translateY(${(1 - inS) * 22}px) scale(${0.92 + 0.08 * inS})`,
      }}
    >
      <div
        style={{
          position: 'relative',
          display: 'inline-flex',
          alignItems: 'center',
          gap: 8,
          padding: '9px 14px',
          borderRadius: 16,
          backgroundColor: 'rgba(30, 31, 35, 0.78)',
          border: '1px solid rgba(255, 255, 255, 0.1)',
          backdropFilter: 'blur(18px) saturate(150%)',
          boxShadow: 'inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 18px 48px rgba(0, 0, 0, 0.6)',
          fontFamily: FontFamily.system,
        }}
      >
        <span
          style={{
            position: 'absolute',
            top: -1,
            left: '16%',
            right: '16%',
            height: 1,
            background: 'linear-gradient(90deg, transparent, rgba(255,255,255,0.5), transparent)',
          }}
        />
        {keys.map((k, idx) => (
          <Kbd key={idx} keys={k} size="xl" pressed={pressAmount(frame, at - (keys.length - 1 - idx) * 3)} />
        ))}
        {label && (
          <span style={{ marginLeft: 6, fontSize: 15, fontWeight: 550, color: Palette.text, letterSpacing: '-0.01em' }}>
            {label}
          </span>
        )}
      </div>
    </div>
  );
};
