import React from 'react';
import { useCurrentFrame, useVideoConfig } from 'remotion';
import { Motion, Palette, RingGeometry, Size } from '../design/tokens';

export interface StatusLineStretch {
  yStart: number;
  yEnd: number;
  mode: 'rest' | 'exchangeDown' | 'wakeUp' | 'question';
}

/**
 * Exact recreation of AiTerm's vertical Operator status line (`signals-line-acting.png`):
 * - Rest: solid idleRing grey
 * - Exchange: crisp white dots (2 on, 4 off) marching down at Motion.march (24 pt/s)
 * - Wake: crisp white dots marching up
 * - Question: crisp amber dots held still
 * Stops Space.base (8 pt) from every mark's centre so it never crosses through a ring.
 */
export const StatusLineOverlay: React.FC<{
  x: number;
  stretches: StatusLineStretch[];
}> = ({ x, stretches }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const sec = frame / fps;
  const strokeWidth = RingGeometry.strokeWidth(Size.statusMark);
  const dashOffsetDown = -(sec * Motion.march);
  const dashOffsetUp = sec * Motion.march;

  return (
    <svg
      style={{
        position: 'absolute',
        inset: 0,
        width: '100%',
        height: '100%',
        pointerEvents: 'none',
        zIndex: 2,
        overflow: 'visible',
      }}
    >
      {stretches.map((s, idx) => {
        if (s.yEnd <= s.yStart) return null;
        if (s.mode === 'rest') {
          return (
            <line
              key={idx}
              x1={x}
              y1={s.yStart}
              x2={x}
              y2={s.yEnd}
              stroke={Palette.statusLine}
              strokeWidth={strokeWidth}
              strokeLinecap="round"
            />
          );
        }
        const isQuestion = s.mode === 'question';
        const color = isQuestion ? Palette.amber : Palette.text;
        const dashOffset = s.mode === 'exchangeDown' ? dashOffsetDown : s.mode === 'wakeUp' ? dashOffsetUp : 0;

        return (
          <line
            key={idx}
            x1={x}
            y1={s.yStart}
            x2={x}
            y2={s.yEnd}
            stroke={color}
            strokeWidth={strokeWidth}
            strokeLinecap="round"
            strokeDasharray="2 4"
            strokeDashoffset={dashOffset}
          />
        );
      })}
    </svg>
  );
};
