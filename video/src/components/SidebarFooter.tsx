import React from 'react';
import { FontFamily, Palette, Radius, Size, Typography } from '../design/tokens';
import { UsageRing } from './StatusMark';
import { AgentKind, VendorMark } from './VendorMark';

export interface SidebarFooterData {
  backpackMode?: boolean;
  contextAgent?: AgentKind;
  contextPct?: number;
  cpuPct?: number;
  ramPct?: number;
  batPct?: number;
  claudeWk?: number;
  claude5h?: number;
  codexWk?: number;
  codex5h?: number;
  agyWk?: number;
  agy5h?: number;
  /** Held usage-limit resets (supported on Codex only, column 3). */
  resetsCount?: number;
  resetsHighlighted?: boolean;
  /** 0..1 tactile press on the Codex resets badge. */
  resetsPress?: number;
  /** Kept for API compatibility; static readings avoid per-frame numeric jitter. */
  live?: boolean;
}

const MetricCell: React.FC<{ label: string; pct: number; width?: number }> = ({ label, pct, width = 92 }) => {
  const high = pct >= 85;
  return (
    <div
      style={{
        width,
        display: 'inline-flex',
        alignItems: 'center',
        gap: 6,
        fontSize: Typography.help.size,
        fontVariantNumeric: 'tabular-nums',
      }}
    >
      <span style={{ color: Palette.muted, width: 22 }}>{label}</span>
      <UsageRing fraction={pct / 100} size={10} />
      <span style={{ color: high ? Palette.amber : Palette.text, fontWeight: 500 }}>{pct}%</span>
    </div>
  );
};

/**
 * Exact 3-column SidebarFooter matching app/Sources/AiTerm/Views/SidebarFooter.swift:
 * - System: selected tab context + Mac cpu/ram/bat
 * - Usage: Claude (wk, 5h), Codex (wk, [gap], resets badge), Antigravity (wk, 5h)
 */
export const SidebarFooter: React.FC<{ data?: SidebarFooterData }> = ({ data = {} }) => {
  const {
    backpackMode = false,
    contextAgent = 'claude',
    contextPct = 38,
    cpuPct = 23,
    ramPct = 61,
    batPct = 64,
    claudeWk = 61,
    claude5h = 42,
    codexWk = 18,
    agyWk = 24,
    agy5h = 8,
    resetsCount,
    resetsHighlighted = false,
    resetsPress = 0,
  } = data;

  const colW = 94;

  return (
    <div
      style={{
        backgroundColor: Palette.sidebarFooter,
        borderTop: `1px solid ${Palette.border}`,
        padding: '10px 14px 12px 14px',
        display: 'flex',
        flexDirection: 'column',
        gap: 6,
        fontFamily: FontFamily.system,
        flexShrink: 0,
      }}
    >
      {/* System header */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 5, height: 18 }}>
        <span data-target="footer-top" style={{ fontSize: Typography.section.size, fontWeight: 600, color: Palette.tertiary }}>
          System
        </span>
        {backpackMode && (
          <span style={{ fontSize: Typography.section.size, fontWeight: 600, color: Palette.green }}>
            · backpack mode
          </span>
        )}
      </div>

      {/* Selected tab context row */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, height: 20 }}>
        <VendorMark agent={contextAgent} size={Size.vendorMark} scopeId="footer_ctx" />
        <MetricCell label="ctx" pct={contextPct} width={colW} />
      </div>

      {/* Mac readings row */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, height: 20 }}>
        <span
          style={{
            width: Size.vendorMark,
            height: Size.vendorMark,
            borderRadius: '50%',
            backgroundColor: Palette.markPaper,
            display: 'inline-flex',
            alignItems: 'center',
            justifyContent: 'center',
            flexShrink: 0,
          }}
        >
          <svg width={10} height={10} viewBox="0 0 16 16" fill="none">
            <rect x="2" y="3" width="12" height="8" rx="1.2" stroke={Palette.markInk} strokeWidth="1.6" />
            <path d="M1 13h14" stroke={Palette.markInk} strokeWidth="1.6" strokeLinecap="round" />
          </svg>
        </span>
        <MetricCell label="cpu" pct={cpuPct} width={colW} />
        <MetricCell label="ram" pct={ramPct} width={colW} />
        <MetricCell label="bat" pct={batPct} width={colW} />
      </div>

      {/* Usage hairline + header */}
      <div style={{ height: 1, backgroundColor: Palette.border, margin: '3px -14px' }} />
      <div style={{ display: 'flex', alignItems: 'center', height: 18 }}>
        <span style={{ fontSize: Typography.section.size, fontWeight: 600, color: Palette.tertiary }}>Usage</span>
      </div>

      {/* Claude usage: wk | 5h */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, height: 20 }}>
        <VendorMark agent="claude" size={Size.vendorMark} scopeId="footer_claude" />
        <MetricCell label="wk" pct={claudeWk} width={colW} />
        <MetricCell label="5h" pct={claude5h} width={colW} />
      </div>

      {/* Codex usage: wk | [empty 5h gap] | resets badge (Codex is the only vendor with resets) */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, height: 20 }}>
        <VendorMark agent="codex" size={Size.vendorMark} scopeId="footer_codex" />
        <MetricCell label="wk" pct={codexWk} width={colW} />
        <div style={{ width: colW }} />
        {resetsCount !== undefined && (
          <span
            data-target="resets-badge"
            style={{
              transform: resetsPress > 0 ? `scale(${(1 - 0.08 * resetsPress).toFixed(3)})` : 'none',
              height: Size.chip + 2,
              padding: '0 7px',
              borderRadius: Radius.chip,
              backgroundColor: resetsHighlighted ? Palette.badgeHovered : Palette.badge,
              border: `1px solid ${resetsHighlighted ? Palette.borderStrong : Palette.border}`,
              fontSize: Typography.chip.size,
              fontWeight: 500,
              color: Palette.text,
              display: 'inline-flex',
              alignItems: 'center',
              fontVariantNumeric: 'tabular-nums',
              whiteSpace: 'nowrap',
            }}
          >
            {resetsCount === 1 ? '1 reset' : `${resetsCount} resets`}
          </span>
        )}
      </div>

      {/* Antigravity usage: wk | 5h */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, height: 20 }}>
        <VendorMark agent="agy" size={Size.vendorMark} scopeId="footer_agy" />
        <MetricCell label="wk" pct={agyWk} width={colW} />
        <MetricCell label="5h" pct={agy5h} width={colW} />
      </div>
    </div>
  );
};
