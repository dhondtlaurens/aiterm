import React from 'react';
import { FontFamily, Palette, Radius, SheetMetrics, Size, Space, Typography } from '../design/tokens';
import { Kbd } from './Kbd';
import { SpecularEdge } from './MacWindow';

export interface SteppedSheetProps {
  title: string;
  subtitle?: string;
  steps?: string[];
  activeStep?: number;
  width?: number;
  height?: number;
  primaryLabel: string;
  primaryShortcut?: string;
  secondaryLabel?: string;
  /** Optional "Back" button shown beside the primary button on step > 0, matching real AiTerm sheets. */
  showBack?: boolean;
  /** Optional left footer text (e.g. "1 of 7" in Archive), moving secondaryLabel beside primary. */
  footerCount?: string;
  /** Boolean or 0..1 tactile press amount (button depresses). */
  primaryPressed?: boolean | number;
  children: React.ReactNode;
  style?: React.CSSProperties;
}

/**
 * Authentic recreation of AiTerm's SteppedSheet (`step1-picked.png`, `step2-agent.png`,
 * `signal-jira-2.png`, `archive-search.png`): single-row header with inline right-aligned
 * stepper (outlined grey checks for completed steps, solid white disc for current step) and
 * native macOS sheet footer.
 */
export const SteppedSheet: React.FC<SteppedSheetProps> = ({
  title,
  subtitle,
  steps,
  activeStep = 0,
  width = SheetMetrics.width,
  height = SheetMetrics.creationHeight,
  primaryLabel,
  primaryShortcut = '⌘↩',
  secondaryLabel = 'Cancel',
  showBack = false,
  footerCount,
  primaryPressed = false,
  children,
  style,
}) => {
  const press = typeof primaryPressed === 'number' ? primaryPressed : primaryPressed ? 1 : 0;
  return (
    <div
      style={{
        width,
        height,
        backgroundColor: Palette.surface,
        borderRadius: Radius.panel,
        border: `1px solid ${Palette.borderStrong}`,
        boxShadow: '0 36px 96px rgba(0, 0, 0, 0.78), 0 10px 26px rgba(0, 0, 0, 0.52)',
        display: 'flex',
        flexDirection: 'column',
        overflow: 'hidden',
        fontFamily: FontFamily.system,
        color: Palette.text,
        position: 'relative',
        ...style,
      }}
    >
      <SpecularEdge />
      {/* Single-row header matching real AiTerm sheets */}
      <div
        style={{
          padding: '18px 24px 16px 24px',
          borderBottom: `1px solid ${Palette.border}`,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 16,
        }}
      >
        <div style={{ fontSize: Typography.title.size, fontWeight: 650, letterSpacing: '-0.02em', whiteSpace: 'nowrap' }}>
          {title}
        </div>

        {steps && steps.length > 0 ? (
          <div style={{ display: 'inline-flex', alignItems: 'center', gap: 7, flexShrink: 0 }}>
            {steps.map((label, idx) => {
              const completed = idx < activeStep;
              const current = idx === activeStep;
              return (
                <React.Fragment key={label}>
                  <div style={{ display: 'inline-flex', alignItems: 'center', gap: 6 }}>
                    <span
                      style={{
                        width: 18,
                        height: 18,
                        borderRadius: '50%',
                        backgroundColor: current ? Palette.text : 'transparent',
                        border: current
                          ? '1px solid transparent'
                          : `1px solid ${completed ? Palette.tertiary : Palette.borderStrong}`,
                        color: current ? Palette.well : completed ? Palette.muted : Palette.tertiary,
                        fontSize: 10,
                        fontWeight: 700,
                        display: 'inline-flex',
                        alignItems: 'center',
                        justifyContent: 'center',
                      }}
                    >
                      {completed ? '✓' : idx + 1}
                    </span>
                    {current && (
                      <span
                        style={{
                          fontSize: Typography.caption.size,
                          fontWeight: 600,
                          color: Palette.text,
                          whiteSpace: 'nowrap',
                        }}
                      >
                        {label}
                      </span>
                    )}
                  </div>
                  {idx < steps.length - 1 && (
                    <span
                      style={{
                        width: 14,
                        height: 1,
                        backgroundColor: Palette.borderStrong,
                      }}
                    />
                  )}
                </React.Fragment>
              );
            })}
          </div>
        ) : subtitle ? (
          <div style={{ fontSize: Typography.caption.size, color: Palette.muted }}>{subtitle}</div>
        ) : null}
      </div>

      {/* Body */}
      <div
        style={{
          flex: 1,
          minHeight: 0,
          padding: '18px 24px',
          display: 'flex',
          flexDirection: 'column',
          gap: Space.block,
          position: 'relative',
          overflow: 'hidden',
        }}
      >
        {children}
      </div>

      {/* Footer */}
      <div
        style={{
          padding: '14px 24px',
          borderTop: `1px solid ${Palette.border}`,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          backgroundColor: Palette.surface,
        }}
      >
        {footerCount ? (
          <span style={{ fontSize: Typography.help.size, color: Palette.muted, fontVariantNumeric: 'tabular-nums' }}>
            {footerCount}
          </span>
        ) : (
          <div
            data-target="sheet-secondary"
            style={{
              height: Size.control,
              padding: '0 14px',
              borderRadius: Radius.control,
              backgroundColor: Palette.button,
              border: `1px solid ${Palette.border}`,
              display: 'inline-flex',
              alignItems: 'center',
              fontSize: Typography.body.size,
              fontWeight: 500,
              color: Palette.text,
            }}
          >
            {secondaryLabel}
          </div>
        )}

        <div style={{ display: 'inline-flex', alignItems: 'center', gap: 10 }}>
          {(showBack || footerCount) && (
            <div
              style={{
                height: Size.control,
                padding: '0 14px',
                borderRadius: Radius.control,
                backgroundColor: Palette.button,
                border: `1px solid ${Palette.border}`,
                display: 'inline-flex',
                alignItems: 'center',
                fontSize: Typography.body.size,
                fontWeight: 500,
                color: Palette.text,
              }}
            >
              {footerCount ? secondaryLabel : 'Back'}
            </div>
          )}
          <div
            data-target="sheet-primary"
            style={{
              height: Size.control,
              padding: '0 14px',
              borderRadius: Radius.control,
              backgroundColor: press > 0.5 ? Palette.accentPressed : Palette.accent,
              display: 'inline-flex',
              alignItems: 'center',
              gap: 8,
              fontSize: Typography.body.size,
              fontWeight: 600,
              color: Palette.onAccent,
              transform: press > 0 ? `scale(${(1 - 0.04 * press).toFixed(4)})` : 'none',
            }}
          >
            <span>{primaryLabel}</span>
            {primaryShortcut && <Kbd keys={primaryShortcut} accent size="sm" />}
          </div>
        </div>
      </div>
    </div>
  );
};

export const FieldBox: React.FC<{
  label: string;
  accessory?: React.ReactNode;
  help?: string;
  mono?: boolean;
  focused?: boolean;
  height?: number;
  children: React.ReactNode;
}> = ({ label, accessory, help, mono = false, focused = false, height = Size.control + 2, children }) => (
  <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
    {label && (
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
        <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>{label}</span>
        {accessory}
      </div>
    )}
    <div
      style={{
        minHeight: height,
        padding: '5px 10px',
        borderRadius: Radius.control,
        backgroundColor: Palette.field,
        border: `1px solid ${focused ? Palette.focusEdge : Palette.borderStrong}`,
        boxShadow: focused ? `0 0 0 3px ${Palette.focusRing}` : 'none',
        display: 'flex',
        alignItems: 'center',
        gap: 8,
        fontFamily: mono ? FontFamily.mono : FontFamily.system,
        fontSize: mono ? Typography.monoCode.size : Typography.body.size,
        color: Palette.text,
      }}
    >
      {children}
    </div>
    {help && <span style={{ fontSize: Typography.help.size, color: Palette.muted }}>{help}</span>}
  </div>
);

/** Native AiTerm Select (`fieldBox` chrome + trailing macOS up/down chevrons). */
export const SelectField: React.FC<{
  label: string;
  value: string;
  focused?: boolean;
  dataTarget?: string;
  press?: number;
}> = ({ label, value, focused = false, dataTarget, press = 0 }) => (
  <div style={{ display: 'flex', flexDirection: 'column', gap: 6, flex: 1, minWidth: 0 }}>
    <span style={{ fontSize: Typography.label.size, fontWeight: 500, color: Palette.muted }}>{label}</span>
    <div
      data-target={dataTarget}
      style={{
        height: Size.control + 2,
        padding: '0 10px',
        borderRadius: Radius.control,
        backgroundColor: Palette.field,
        border: `1px solid ${focused ? Palette.focusEdge : Palette.borderStrong}`,
        boxShadow: focused ? `0 0 0 3px ${Palette.focusRing}` : 'none',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'space-between',
        gap: 8,
        fontSize: Typography.body.size,
        color: Palette.text,
        transform: press > 0 ? `scale(${(1 - 0.03 * press).toFixed(4)})` : 'none',
      }}
    >
      <span style={{ whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' }}>{value}</span>
      <svg width={9} height={12} viewBox="0 0 9 12" fill="none" style={{ flexShrink: 0, color: Palette.muted }}>
        <path d="M2 4.5L4.5 2L7 4.5" stroke="currentColor" strokeWidth="1.35" strokeLinecap="round" strokeLinejoin="round" />
        <path d="M2 7.5L4.5 10L7 7.5" stroke="currentColor" strokeWidth="1.35" strokeLinecap="round" strokeLinejoin="round" />
      </svg>
    </div>
  </div>
);

export const SegmentedTrack: React.FC<{
  options: Array<string | { label: string; icon?: React.ReactNode }>;
  activeIndex: number;
  fullWidth?: boolean;
}> = ({ options, activeIndex, fullWidth = false }) => (
  <div
    style={{
      display: fullWidth ? 'flex' : 'inline-flex',
      width: fullWidth ? '100%' : undefined,
      padding: 2,
      borderRadius: Radius.group - 2,
      backgroundColor: Palette.field,
      border: `1px solid ${Palette.borderStrong}`,
      gap: 2,
    }}
  >
    {options.map((raw, idx) => {
      const opt = typeof raw === 'string' ? { label: raw, icon: undefined } : raw;
      const active = idx === activeIndex;
      return (
        <div
          key={opt.label}
          style={{
            flex: fullWidth ? 1 : undefined,
            height: 24,
            padding: '0 12px',
            borderRadius: Radius.control - 1,
            backgroundColor: active ? Palette.controlActive : 'transparent',
            color: active ? Palette.text : Palette.muted,
            fontSize: Typography.caption.size,
            fontWeight: active ? 600 : 450,
            display: 'inline-flex',
            alignItems: 'center',
            justifyContent: 'center',
            gap: 6,
          }}
        >
          {opt.icon}
          <span>{opt.label}</span>
        </div>
      );
    })}
  </div>
);
