import React from 'react';
import { FontFamily, Palette, Radius, Size, Typography } from '../design/tokens';
import { StatusKind, StatusMark } from './StatusMark';

/**
 * Exact FloatingCardChrome recreation (menuChrome ground, Radius.control, borderStrong)
 * used by SignalCardView and UsageResetsCardView.
 */
export const SignalCard: React.FC<{
  signals: Array<{ name: string; when: string; latest?: boolean }>;
  currentAction: string;
  status: StatusKind;
  style?: React.CSSProperties;
}> = ({ signals, currentAction, status, style }) => (
  <div
    style={{
      width: 280,
      padding: '10px 12px',
      borderRadius: Radius.control,
      backgroundColor: Palette.menu,
      border: `1px solid ${Palette.borderStrong}`,
      boxShadow: '0 22px 54px rgba(0, 0, 0, 0.72)',
      fontFamily: FontFamily.system,
      display: 'flex',
      flexDirection: 'column',
      gap: 6,
      ...style,
    }}
  >
    {signals.map((sig, idx) => (
      <div
        key={idx}
        style={{
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          height: Size.chip,
          fontSize: Typography.help.size,
        }}
      >
        <span style={{ color: sig.latest ? Palette.text : Palette.muted, fontWeight: sig.latest ? 550 : 400 }}>
          {sig.name}
        </span>
        <span style={{ color: Palette.tertiary, fontVariantNumeric: 'tabular-nums' }}>{sig.when}</span>
      </div>
    ))}
    <div style={{ height: 1, backgroundColor: Palette.border, margin: '2px 0' }} />
    <div style={{ display: 'flex', alignItems: 'center', gap: 8, height: Size.chip }}>
      <StatusMark kind={status} size={Size.statusMark} beckons={false} />
      <span style={{ fontSize: Typography.help.size, color: Palette.muted }}>{currentAction}</span>
    </div>
  </div>
);

/**
 * Exact recreation of app/Sources/AiTerm/Views/UsageResetsCard.swift (`usage-resets-card.png`):
 * "Codex usage resets" + "Available 3" + "Full reset / expires …" lines + hairline + left-aligned "Open usage page".
 */
export const UsageResetsCard: React.FC<{
  vendor: string;
  available: number;
  resets: Array<{ kind: string; expiry: string; urgent?: boolean }>;
  style?: React.CSSProperties;
}> = ({ vendor, available, resets, style }) => (
  <div
    style={{
      width: 392,
      padding: '10px 12px',
      borderRadius: Radius.control,
      backgroundColor: Palette.menu,
      border: `1px solid ${Palette.borderStrong}`,
      boxShadow: '0 24px 60px rgba(0, 0, 0, 0.78)',
      fontFamily: FontFamily.system,
      display: 'flex',
      flexDirection: 'column',
      gap: 8,
      ...style,
    }}
  >
    <div style={{ display: 'flex', alignItems: 'baseline', justifyContent: 'space-between' }}>
      <span style={{ fontSize: Typography.card.size, fontWeight: 600, color: Palette.text }}>
        {vendor} usage resets
      </span>
      <span style={{ fontSize: Typography.help.size, color: Palette.muted, fontVariantNumeric: 'tabular-nums' }}>
        Available {available}
      </span>
    </div>
    <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
      {resets.map((r, i) => (
        <div
          key={i}
          style={{
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            height: Size.chip,
            fontSize: Typography.help.size,
          }}
        >
          <span style={{ color: Palette.text }}>{r.kind}</span>
          <span style={{ color: r.urgent ? Palette.amber : Palette.muted, fontVariantNumeric: 'tabular-nums' }}>
            {r.expiry}
          </span>
        </div>
      ))}
    </div>
    <div style={{ height: 1, backgroundColor: Palette.border }} />
    <div>
      <div
        style={{
          height: Size.control,
          padding: '0 12px',
          borderRadius: Radius.control,
          backgroundColor: Palette.button,
          border: `1px solid ${Palette.border}`,
          display: 'inline-flex',
          alignItems: 'center',
          justifyContent: 'center',
          fontSize: Typography.body.size,
          fontWeight: 500,
          color: Palette.text,
        }}
      >
        Open usage page
      </div>
    </div>
  </div>
);
