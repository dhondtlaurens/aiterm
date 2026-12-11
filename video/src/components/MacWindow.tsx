import React from 'react';
import { FontFamily, Palette } from '../design/tokens';

export interface MacWindowProps {
  width: number;
  height: number;
  title?: string;
  background?: string;
  titlebarHeight?: number;
  focused?: boolean;
  children: React.ReactNode;
  style?: React.CSSProperties;
}

/** Razor-thin specular light catch along a window or sheet's top edge. */
export const SpecularEdge: React.FC<{ opacity?: number }> = ({ opacity = 1 }) => (
  <div
    style={{
      position: 'absolute',
      top: 0,
      left: 0,
      right: 0,
      height: 1,
      background: 'linear-gradient(90deg, transparent, rgba(255,255,255,0.18), transparent)',
      opacity,
      zIndex: 6,
      pointerEvents: 'none',
    }}
  />
);

export const MacWindow: React.FC<MacWindowProps> = ({
  width,
  height,
  title,
  background = Palette.sidebar,
  titlebarHeight = 32,
  focused = true,
  children,
  style,
}) => {
  const lights = focused ? ['#FF5F57', '#FEBC2E', '#28C840'] : ['#3B3D42', '#3B3D42', '#3B3D42'];

  return (
    <div
      style={{
        width,
        height,
        backgroundColor: background,
        borderRadius: 14,
        border: `1px solid ${focused ? 'rgba(255, 255, 255, 0.13)' : 'rgba(255, 255, 255, 0.08)'}`,
        boxShadow: focused
          ? '0 32px 90px rgba(0, 0, 0, 0.72), 0 8px 24px rgba(0, 0, 0, 0.5), inset 0 1px 0 rgba(255, 255, 255, 0.08)'
          : '0 20px 55px rgba(0, 0, 0, 0.55), inset 0 1px 0 rgba(255, 255, 255, 0.05)',
        overflow: 'hidden',
        display: 'flex',
        flexDirection: 'column',
        position: 'relative',
        fontFamily: FontFamily.system,
        color: Palette.text,
        ...style,
      }}
    >
      <SpecularEdge />
      {/* Titlebar band */}
      <div
        style={{
          height: titlebarHeight,
          display: 'flex',
          alignItems: 'center',
          padding: '0 14px',
          position: 'relative',
          flexShrink: 0,
        }}
      >
        <div style={{ display: 'flex', gap: 8, zIndex: 2 }}>
          {lights.map((c, idx) => (
            <span
              key={idx}
              style={{
                width: 11.5,
                height: 11.5,
                borderRadius: '50%',
                backgroundColor: c,
                boxShadow: 'inset 0 0 0 0.5px rgba(0,0,0,0.28)',
              }}
            />
          ))}
        </div>
        {title && (
          <div
            style={{
              position: 'absolute',
              inset: 0,
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'center',
              fontSize: 12.5,
              fontWeight: 600,
              color: Palette.text,
              pointerEvents: 'none',
            }}
          >
            {title}
          </div>
        )}
      </div>

      {/* Content */}
      <div style={{ flex: 1, minHeight: 0, display: 'flex', flexDirection: 'column', position: 'relative' }}>
        {children}
      </div>
    </div>
  );
};
