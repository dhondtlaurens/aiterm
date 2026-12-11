import React from 'react';
import { Easing, interpolate, useCurrentFrame } from 'remotion';
import { Palette } from '../design/tokens';
import { pressAmount } from '../motion';

/** A cursor waypoint in camera-layer (stage) coordinates. `click` fires a press + ripple on `f`. */
export interface CursorKey {
  f: number;
  x: number;
  y: number;
  click?: boolean;
  /** Secondary (context-menu) click: accent-tinted ripple. */
  right?: boolean;
  /** Ripple tint override (e.g. emerald on Approve Once). */
  tint?: string;
}

const FLIGHT = Easing.bezier(0.42, 0, 0.16, 1);

const positionAt = (keys: CursorKey[], frame: number) => {
  if (frame <= keys[0].f) return { x: keys[0].x, y: keys[0].y };
  for (let i = 0; i < keys.length - 1; i++) {
    const a = keys[i];
    const b = keys[i + 1];
    if (frame >= a.f && frame < b.f) {
      const t = FLIGHT((frame - a.f) / Math.max(1, b.f - a.f));
      const dx = b.x - a.x;
      const dy = b.y - a.y;
      const dist = Math.hypot(dx, dy);
      // Natural hand motion: a gentle arc perpendicular to the flight direction.
      const arc = Math.sin(Math.PI * t) * Math.min(46, dist * 0.1) * (i % 2 === 0 ? 1 : -1);
      const nx = dist > 0 ? -dy / dist : 0;
      const ny = dist > 0 ? dx / dist : 0;
      return { x: a.x + dx * t + nx * arc, y: a.y + dy * t + ny * arc };
    }
  }
  const last = keys[keys.length - 1];
  return { x: last.x, y: last.y };
};

/**
 * Native macOS arrow cursor with soft drop shadow, eased arcing flight paths between waypoints,
 * a tactile click press (scale 0.86) and an expanding translucent click-ripple ring.
 * Lives inside the camera layer so it tracks every zoom exactly like the UI it drives.
 */
export const Cursor: React.FC<{
  keys: CursorKey[];
  /** Visual size multiplier (counter-scale against camera zoom if desired). */
  size?: number;
  /** Frame after which the cursor fades away (defaults to 30 frames after the last waypoint). */
  hideAfter?: number;
}> = ({ keys, size = 1, hideAfter }) => {
  const frame = useCurrentFrame();
  if (keys.length === 0) return null;

  const first = keys[0].f;
  const last = keys[keys.length - 1].f;
  const hideAt = hideAfter ?? last + 30;
  if (frame < first - 12 || frame > hideAt + 12) return null;

  const opacity = Math.min(
    interpolate(frame, [first - 12, first], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }),
    interpolate(frame, [hideAt, hideAt + 12], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }),
  );
  const enterDrift = interpolate(frame, [first - 12, first], [18, 0], {
    extrapolateLeft: 'clamp',
    extrapolateRight: 'clamp',
    easing: Easing.out(Easing.cubic),
  });

  const { x, y } = positionAt(keys, frame);
  const clicks = keys.filter((k) => k.click);
  const press = clicks.reduce((m, k) => Math.max(m, pressAmount(frame, k.f)), 0);
  const scale = size * (1 - 0.14 * press);
  const k = 1.12 * size;

  return (
    <>
      {clicks.map((c, idx) => {
        const age = frame - c.f;
        if (age < 0 || age > 28) return null;
        const p = Easing.out(Easing.cubic)(age / 28);
        const r = (5 + 30 * p) * size;
        const tint = c.tint ?? (c.right ? Palette.accent : '#FFFFFF');
        return (
          <React.Fragment key={idx}>
            <div
              style={{
                position: 'absolute',
                left: c.x - r,
                top: c.y - r,
                width: r * 2,
                height: r * 2,
                borderRadius: '50%',
                border: `${2 * size}px solid ${tint}`,
                opacity: 0.62 * (1 - p),
                boxShadow: `0 0 ${14 * size}px ${tint}`,
                zIndex: 59,
                pointerEvents: 'none',
              }}
            />
            <div
              style={{
                position: 'absolute',
                left: c.x - 9 * size,
                top: c.y - 9 * size,
                width: 18 * size,
                height: 18 * size,
                borderRadius: '50%',
                backgroundColor: tint,
                opacity: 0.22 * (1 - p) * (1 - p),
                zIndex: 59,
                pointerEvents: 'none',
              }}
            />
          </React.Fragment>
        );
      })}
      <svg
        width={22 * k}
        height={28 * k}
        viewBox="0 0 22 28"
        style={{
          position: 'absolute',
          left: x - 2.2 * k + enterDrift,
          top: y - 2.2 * k + enterDrift,
          opacity,
          transform: `scale(${scale / size})`,
          transformOrigin: `${2.2 * k}px ${2.2 * k}px`,
          filter: 'drop-shadow(0 2.5px 3px rgba(0, 0, 0, 0.55)) drop-shadow(0 0 1px rgba(0, 0, 0, 0.4))',
          zIndex: 60,
          pointerEvents: 'none',
          overflow: 'visible',
        }}
      >
        <path
          d="M2 2 L2 21.2 L6.7 16.9 L9.8 24 L13.1 22.6 L10.1 15.7 L16.4 15.7 Z"
          fill="#000000"
          stroke="#FFFFFF"
          strokeWidth={1.6}
          strokeLinejoin="round"
        />
      </svg>
    </>
  );
};
