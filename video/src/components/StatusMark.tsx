import React from 'react';
import { useCurrentFrame, useVideoConfig } from 'remotion';
import { Motion, Palette, RingGeometry } from '../design/tokens';

export type StatusKind = 'idle' | 'working' | 'background' | 'needsInput' | 'done' | 'finished' | 'paused';

/**
 * Exact implementation of app/Sources/AiTerm/Views/StatusMark.swift & SettledMark:
 * - RingGeometry: 15% stroke width, 30% glow radius
 * - working: 15% trimmed round-cap arc rotating once per 1.1s over spinnerTrack
 * - background: 8 dashes (0.57 dash / 0.43 gap) with BUTT lineCap rotating once per 6.0s
 * - needsInput / done: beckoning glow on Motion.beckon (2s) cycle
 */
export const StatusMark: React.FC<{
  kind: StatusKind;
  size?: number;
  beckons?: boolean;
  occludingBg?: string;
}> = ({ kind, size = 10, beckons = true, occludingBg = Palette.sidebar }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const sec = frame / fps;

  const stroke = RingGeometry.strokeWidth(size);
  const r = (size - stroke) / 2;
  const cx = size / 2;
  const cy = size / 2;
  const circ = 2 * Math.PI * r;

  if (kind === 'finished') {
    return (
      <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} style={{ display: 'block', overflow: 'visible' }}>
        <circle cx={cx} cy={cy} r={size / 2} fill={Palette.green} />
        <path
          d={`M ${size * 0.27} ${size * 0.52} L ${size * 0.44} ${size * 0.69} L ${size * 0.74} ${size * 0.34}`}
          fill="none"
          stroke={Palette.onAccent}
          strokeWidth={size / 6}
          strokeLinecap="round"
          strokeLinejoin="round"
        />
      </svg>
    );
  }

  if (kind === 'paused') {
    return (
      <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} style={{ display: 'block', overflow: 'visible' }}>
        <circle cx={cx} cy={cy} r={size / 2} fill={Palette.idleRing} />
        <rect x={size * 0.32} y={size * 0.28} width={size * 0.13} height={size * 0.44} rx={0.6} fill={occludingBg} />
        <rect x={size * 0.55} y={size * 0.28} width={size * 0.13} height={size * 0.44} rx={0.6} fill={occludingBg} />
      </svg>
    );
  }

  if (kind === 'working') {
    // StatusMark.spinDuration = 1.1s, 15% arc
    const deg = ((sec / 1.1) * 360) % 360;
    return (
      <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} style={{ display: 'block', overflow: 'visible' }}>
        <circle cx={cx} cy={cy} r={r} fill="none" stroke={Palette.spinnerTrack} strokeWidth={stroke} />
        <circle
          cx={cx}
          cy={cy}
          r={r}
          fill="none"
          stroke={Palette.spinner}
          strokeWidth={stroke}
          strokeDasharray={`${(circ * 0.16).toFixed(3)} ${(circ * 0.84).toFixed(3)}`}
          strokeLinecap="round"
          transform={`rotate(${deg.toFixed(2)} ${cx} ${cy})`}
        />
      </svg>
    );
  }

  if (kind === 'background') {
    // Exact StatusMark.swift: 8 dashes, 0.57 share, lineCap = butt, 6.0s turn
    const deg = ((sec / 6.0) * 360) % 360;
    const each = circ / 8;
    return (
      <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} style={{ display: 'block', overflow: 'visible' }}>
        <circle
          cx={cx}
          cy={cy}
          r={r}
          fill="none"
          stroke={Palette.spinner}
          strokeWidth={stroke}
          strokeDasharray={`${(each * 0.57).toFixed(3)} ${(each * 0.43).toFixed(3)}`}
          strokeLinecap="butt"
          transform={`rotate(${deg.toFixed(2)} ${cx} ${cy})`}
        />
      </svg>
    );
  }

  const isBeckoning = beckons && (kind === 'needsInput' || kind === 'done');
  const glowWave = 0.5 - 0.5 * Math.cos((2 * Math.PI * sec) / Motion.beckon);
  const glowBlur = isBeckoning ? RingGeometry.glowRadius(size) * (0.45 + 0.75 * glowWave) : 0;
  const color =
    kind === 'needsInput' ? Palette.amber : kind === 'done' ? Palette.done : Palette.idleRing;

  return (
    <svg
      width={size}
      height={size}
      viewBox={`0 0 ${size} ${size}`}
      style={{
        display: 'block',
        overflow: 'visible',
        filter: isBeckoning ? `drop-shadow(0 0 ${glowBlur.toFixed(2)}px ${color})` : undefined,
      }}
    >
      <circle cx={cx} cy={cy} r={r} fill="none" stroke={color} strokeWidth={stroke} />
    </svg>
  );
};

export const UsageRing: React.FC<{
  fraction: number;
  size?: number;
  color?: string;
}> = ({ fraction, size = 10, color }) => {
  const clamped = Math.max(0, Math.min(1, fraction));
  const stroke = RingGeometry.strokeWidth(size);
  const r = (size - stroke) / 2;
  const cx = size / 2;
  const cy = size / 2;
  const circ = 2 * Math.PI * r;
  const ringColor = color ?? (clamped >= 0.85 ? Palette.amber : Palette.text);

  return (
    <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} style={{ display: 'block', flexShrink: 0 }}>
      <circle cx={cx} cy={cy} r={r} fill="none" stroke={Palette.spinnerTrack} strokeWidth={stroke} />
      <circle
        cx={cx}
        cy={cy}
        r={r}
        fill="none"
        stroke={ringColor}
        strokeWidth={stroke}
        strokeDasharray={`${(circ * clamped).toFixed(3)} ${circ.toFixed(3)}`}
        strokeLinecap="round"
        transform={`rotate(-90 ${cx} ${cy})`}
      />
    </svg>
  );
};
