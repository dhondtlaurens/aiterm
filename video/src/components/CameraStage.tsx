import React, { useLayoutEffect, useRef } from 'react';
import {
  AbsoluteFill,
  continueRender,
  delayRender,
  Easing,
  getInputProps,
  interpolate,
  spring,
  useCurrentFrame,
  useVideoConfig,
} from 'remotion';

export interface CameraStageProps {
  scale?: number;
  tx?: number;
  ty?: number;
  rotateX?: number;
  rotateY?: number;
  glowColor?: string;
  glowOpacity?: number;
  /** Brief entrance settle that locks cleanly to 0 rotation and integer pixels. */
  settle?: boolean;
  /** Clean opacity/scale exit over the act's last frames (no blur). */
  exitPush?: boolean;
  /** Kept for API compatibility; continuous drift disabled to avoid 1px subpixel text jitter. */
  drift?: number;
  /** Kept for API compatibility; solid matte studio ground has no blurry orbs. */
  beat?: number;
  hud?: React.ReactNode;
  children: React.ReactNode;
}

/** Dev aid: `--props='{"probe":true}'` logs every [data-target] centre in camera-layer coordinates. */
const probeEnabled = () => Boolean((getInputProps() as { probe?: boolean }).probe);

const TargetProbe: React.FC = () => {
  const frame = useCurrentFrame();
  const marker = useRef<HTMLSpanElement>(null);
  useLayoutEffect(() => {
    const handle = delayRender('target-probe');
    const measure = () => {
      const el = marker.current?.parentElement;
      if (!el || el.offsetWidth === 0) {
        setTimeout(measure, 50);
        return;
      }
      const lr = el.getBoundingClientRect();
      const sx = lr.width / el.offsetWidth;
      const sy = lr.height / el.offsetHeight;
      const out: Record<string, number[]> = {};
      el.querySelectorAll<HTMLElement>('[data-target]').forEach((t) => {
        const r = t.getBoundingClientRect();
        out[t.dataset.target as string] = [
          Math.round(((r.left + r.width / 2 - lr.left) / sx) * 10) / 10,
          Math.round(((r.top + r.height / 2 - lr.top) / sy) * 10) / 10,
          Math.round((r.width / sx) * 10) / 10,
          Math.round((r.height / sy) * 10) / 10,
        ];
      });
      console.log(`PROBE ${frame} ${JSON.stringify(out)}`);
      continueRender(handle);
    };
    setTimeout(measure, 0);
  });
  return <span ref={marker} style={{ display: 'none' }} />;
};

/**
 * Crisp matte dark studio canvas:
 * - Solid #0B0C0F ground with subtle static architectural dot grid (zero blurry gradients)
 * - Rock-solid settled camera coordinates (zero continuous sinusoidal micro-drift / 1px text jitter)
 * - Fixed screen-space HUD layer
 */
export const CameraStage: React.FC<CameraStageProps> = ({
  scale = 1,
  tx = 0,
  ty = 0,
  rotateX = 0,
  rotateY = 0,
  settle = true,
  exitPush = true,
  hud,
  children,
}) => {
  const frame = useCurrentFrame();
  const { fps, durationInFrames } = useVideoConfig();

  // Snappy entrance settle that locks cleanly to 1.0 (zero perpetual fractional wobble)
  const rawSettle = settle ? spring({ frame, fps, config: { damping: 24, stiffness: 150, mass: 0.9 } }) : 1;
  const s = frame >= 28 ? 1 : rawSettle;
  const un = 1 - s;

  // Clean fade/scale exit (no blur smear)
  const e = exitPush
    ? interpolate(frame, [durationInFrames - 20, durationInFrames], [0, 1], {
        extrapolateLeft: 'clamp',
        extrapolateRight: 'clamp',
        easing: Easing.in(Easing.cubic),
      })
    : 0;

  const isMoving = un > 0.002 || e > 0.002;
  const finalScale = scale * (0.975 + 0.025 * s) * (1 + 0.015 * e);
  const rx = rotateX + un * 4;
  const ry = rotateY - un * 3;
  const hasRot = Math.abs(rx) > 0.04 || Math.abs(ry) > 0.04;
  const rot = hasRot ? ` rotateX(${rx.toFixed(2)}deg) rotateY(${ry.toFixed(2)}deg)` : '';

  const finalTx = isMoving ? Number((tx).toFixed(1)) : Math.round(tx);
  const finalTy = isMoving ? Number((ty + un * 18 - e * 8).toFixed(1)) : Math.round(ty);
  const scaleStr = Math.abs(finalScale - 1) < 0.0005 ? '1' : finalScale.toFixed(4);
  const transform = `translate3d(${finalTx}px, ${finalTy}px, 0) scale(${scaleStr})${rot}`;

  return (
    <AbsoluteFill style={{ backgroundColor: '#0B0C0F', overflow: 'hidden', perspective: 1800 }}>
      {/* Clean static architectural dot grid — no gradients, no motion jitter */}
      <div
        style={{
          position: 'absolute',
          inset: 0,
          backgroundImage: 'radial-gradient(rgba(255, 255, 255, 0.05) 1px, transparent 1px)',
          backgroundSize: '36px 36px',
          pointerEvents: 'none',
        }}
      />
      {/* Camera layer */}
      <div
        style={{
          position: 'absolute',
          inset: 0,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
          transform,
          transformStyle: hasRot ? 'preserve-3d' : undefined,
          opacity: 1 - e,
        }}
      >
        {children}
        {probeEnabled() && <TargetProbe />}
      </div>
      {/* Fixed screen-space HUD */}
      {hud}
    </AbsoluteFill>
  );
};
