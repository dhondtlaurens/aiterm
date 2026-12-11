import React from 'react';
import { FontFamily, Palette, Radius, SheetMetrics, Size, Space, Typography } from '../design/tokens';
import { Kbd } from './Kbd';
import { SelectField } from './SteppedSheet';

export interface DecisionPanelProps {
  approvePressed?: boolean | number;
  approved?: boolean;
  /** Frames since Approve Once landed: drives the confirmation ring. */
  approvedAge?: number;
  style?: React.CSSProperties;
}

const EMERALD = Palette.green;

/**
 * Native 560x560 nonmodal OperatorDecisionPanel (⇧⌘D):
 * matches app/Sources/AiTerm/Views/OperatorDecisionPanel.swift — Decision selector,
 * live status line, Oracle-referred worker-answer proposal, Operator / Oracle context,
 * safe Not Now (↩ ⎋), separate Decline, and explicit Approve Once.
 */
export const DecisionPanel: React.FC<DecisionPanelProps> = ({
  approvePressed = false,
  approved = false,
  approvedAge,
  style,
}) => {
  const press = typeof approvePressed === 'number' ? approvePressed : approvePressed ? 1 : 0;
  const age = approvedAge ?? -1;
  const wave = age >= 0 ? Math.min(1, age / 46) : 0;
  const checkPop = age >= 0 ? Math.min(1, age / 8) : 0;

  return (
    <div
      style={{
        position: 'relative',
        width: SheetMetrics.width,
        backgroundColor: Palette.surface,
        borderRadius: Radius.panel,
        border: `1px solid ${approved ? Palette.green : Palette.borderStrong}`,
        boxShadow: '0 36px 96px rgba(0, 0, 0, 0.80), 0 10px 28px rgba(0, 0, 0, 0.52)',
        fontFamily: FontFamily.system,
        color: Palette.text,
        overflow: 'hidden',
        display: 'flex',
        flexDirection: 'column',
        ...style,
      }}
    >
      {/* Header — matches OperatorDecisionPanel.swift */}
      <div
        style={{
          padding: `${Space.section}px ${Space.margin}px ${Space.block}px ${Space.margin}px`,
          display: 'flex',
          flexDirection: 'column',
          gap: Space.block,
          borderBottom: `1px solid ${Palette.border}`,
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: Space.base }}>
            <span
              style={{
                fontSize: Typography.title.size,
                fontWeight: Typography.title.weight,
                letterSpacing: '-0.02em',
                color: Palette.text,
              }}
            >
              Review Decisions
            </span>
            <Kbd keys="⇧⌘D" size="sm" />
          </div>
          <span
            style={{
              width: Size.menuRow,
              height: Size.menuRow,
              display: 'inline-flex',
              alignItems: 'center',
              justifyContent: 'center',
              fontSize: Typography.body.size,
              color: Palette.muted,
            }}
          >
            ×
          </span>
        </div>

        <SelectField label="Decision" value="Answer worker · Release new marketing website" />
      </div>

      {/* Body — authentic Oracle-referred worker-answer decision */}
      <div
        style={{
          padding: `${Space.block}px ${Space.margin}px`,
          display: 'flex',
          flexDirection: 'column',
          gap: Space.gap,
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', gap: Space.snug }}>
          <span
            style={{
              width: 7,
              height: 7,
              borderRadius: '50%',
              backgroundColor: approved ? EMERALD : Palette.amber,
              flexShrink: 0,
            }}
          />
          <span style={{ fontSize: Typography.help.size, color: Palette.muted }}>
            {approved ? 'Approved once · waiting for the Operator' : 'Waiting for your decision'}
          </span>
        </div>

        <div style={{ fontSize: Typography.label.size, fontWeight: Typography.label.weight, color: Palette.text }}>
          Send this reply to the worker?
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
          <div style={{ fontSize: Typography.label.size, fontWeight: Typography.label.weight, color: Palette.muted }}>
            Task
          </div>
          <div style={{ fontSize: Typography.body.size, color: Palette.text }}>
            Release new marketing website (WEB-221)
          </div>
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
          <div style={{ fontSize: Typography.label.size, fontWeight: Typography.label.weight, color: Palette.muted }}>
            Current worker question
          </div>
          <div style={{ fontSize: Typography.body.size, color: Palette.text }}>
            Should /legacy-pricing redirect 301 to /pricing before I mark !87 ready?
          </div>
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: Space.snug }}>
          <div style={{ fontSize: Typography.label.size, fontWeight: Typography.label.weight, color: Palette.muted }}>
            Reply proposed by the Operator
          </div>
          <div
            style={{
              padding: Space.gap,
              borderRadius: Radius.control,
              backgroundColor: Palette.codeBackground,
              border: `1px solid ${Palette.border}`,
              fontFamily: FontFamily.mono,
              fontSize: Typography.mono.size,
              lineHeight: 1.55,
              color: Palette.text,
            }}
          >
            Keep /legacy-pricing redirecting 301 to /pricing and add a redirect test before marking !87 ready.
          </div>
        </div>

        <div style={{ height: 1, backgroundColor: Palette.border, margin: '2px 0' }} />

        <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
          <div style={{ fontSize: Typography.label.size, fontWeight: Typography.label.weight, color: Palette.muted }}>
            Operator / Oracle context
          </div>
          <div style={{ fontSize: Typography.help.size, color: Palette.muted, lineHeight: 1.45 }}>
            The Oracle referred this reply to you. Confirm the redirect policy before the Operator answers the worker.
          </div>
        </div>
      </div>

      {/* Footer — exact OperatorDecisionPanel.swift button order: [Not Now ↩ ⎋] ... [Decline] [Approve Once] */}
      <div
        style={{
          padding: `${Space.block}px ${Space.margin}px`,
          borderTop: `1px solid ${Palette.border}`,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
        }}
      >
        <div
          style={{
            height: Size.control,
            padding: '0 13px',
            borderRadius: Radius.control,
            backgroundColor: Palette.button,
            border: `1px solid ${Palette.border}`,
            display: 'inline-flex',
            alignItems: 'center',
            gap: Space.base,
            fontSize: Typography.body.size,
            color: Palette.text,
          }}
        >
          <span>Not Now</span>
          <Kbd keys="↩ ⎋" size="sm" />
        </div>
        <div style={{ display: 'flex', gap: Space.base }}>
          <div
            data-target="decision-decline"
            style={{
              height: Size.control,
              padding: '0 13px',
              borderRadius: Radius.control,
              backgroundColor: Palette.button,
              border: `1px solid ${Palette.border}`,
              display: 'inline-flex',
              alignItems: 'center',
              fontSize: Typography.body.size,
              color: Palette.text,
              fontWeight: 500,
            }}
          >
            Decline
          </div>
          <div
            data-target="decision-approve"
            style={{
              position: 'relative',
              height: Size.control,
              padding: '0 14px',
              borderRadius: Radius.control,
              backgroundColor: approved ? EMERALD : press > 0.5 ? Palette.accentPressed : Palette.accent,
              display: 'inline-flex',
              alignItems: 'center',
              gap: 6,
              fontSize: Typography.body.size,
              fontWeight: 600,
              color: Palette.onAccent,
              transform: press > 0 ? `scale(${(1 - 0.05 * press).toFixed(4)}) translateY(${press.toFixed(2)}px)` : undefined,
              boxShadow: approved
                ? `0 0 0 ${(2 + 6 * (1 - wave)).toFixed(1)}px rgba(48, 209, 88, ${(0.45 * (1 - wave)).toFixed(2)})`
                : undefined,
            }}
          >
            {approved ? (
              <>
                <span style={{ display: 'inline-block', transform: `scale(${(0.4 + 0.6 * checkPop).toFixed(3)})` }}>✓</span>
                <span>Approved Once</span>
              </>
            ) : (
              'Approve Once'
            )}
          </div>
        </div>
      </div>
    </div>
  );
};
