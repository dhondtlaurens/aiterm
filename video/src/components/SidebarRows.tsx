import React from 'react';
import { Brand, FontFamily, Palette, Radius, Size, Space, Typography } from '../design/tokens';
import { StatusKind, StatusMark } from './StatusMark';
import { AgentKind, AvatarStack, ProviderGlyph, ProviderKind } from './VendorMark';

export interface SshTunnelState {
  name: string;
  state: 'off' | 'connecting' | 'on' | 'failed';
  hoverReason?: string;
  /** 0..1 hover tooltip presence. */
  hover?: number;
  /** 0..1 tactile press. */
  press?: number;
  /** Frames since the tunnel turned on (ring draw-in + glow bloom). */
  onAge?: number;
}

/** Outer height of one task row (row box + collapsed margins) used for smooth height animation. */
export const ROW_OUTER = 53;

export interface ProjectHeadingData {
  id: string;
  name: string;
  provider: ProviderKind;
  folded?: boolean;
  jiraKey?: string;
  tunnels?: SshTunnelState[];
  foldedCounts?: Array<{ kind: StatusKind; count: number }>;
  inOperator?: boolean;
  statusStopColor?: string;
  /** 0..1 accent spotlight on the heading. */
  highlight?: number;
  /** 0..1 spotlight on the linked Jira badge. */
  jiraHighlight?: number;
  /** 0..1 smooth fold (Focus View) — overrides `folded` for animation. */
  foldProgress?: number;
}

export interface TaskRowData {
  id: string;
  title: string;
  agents: AgentKind[];
  helperAgents?: AgentKind[];
  status: StatusKind;
  selected?: boolean;
  hovered?: boolean;
  signalDisc?: boolean;
  ticketKey?: string;
  ticketDone?: boolean;
  mrBadge?: {
    host: 'gitlab' | 'github';
    label: string;
    state?: 'open' | 'approvedOpenThreads' | 'approved' | 'merged';
    threads?: string;
    /** 0..1 progress since the last badge state change (dot pop + glow ring). */
    pulse?: number;
  };
  diff?: { added: number; removed: number };
  branch?: string;
  activityCaption?: string;
  needsYouChip?: boolean;
  isOperatorRow?: boolean;
  dimmed?: boolean;
  /** 0..1 smooth height presence (archive collapse / restore re-insertion). */
  presence?: number;
  /** 0..1 spring for trailing helper avatars. */
  helperAppear?: number;
  /** 0..1 looping radar pulse around trailing helper avatars. */
  helperPulse?: number;
  /** One-shot ring around the trailing status mark. */
  markPulse?: { progress: number; color: string };
  /** 0..1 accent spotlight around the row. */
  highlight?: number;
  /** 0..1 tactile press on the row. */
  press?: number;
}

export const StatusCountChip: React.FC<{ kind: StatusKind; count?: number }> = ({ kind, count }) => {
  const paletteMap: Record<string, { fill: string; stroke: string; text: string }> = {
    needsInput: {
      fill: Palette.statusChipAttentionFill,
      stroke: Palette.statusChipAttentionStroke,
      text: Palette.amber,
    },
    done: {
      fill: Palette.statusChipDoneFill,
      stroke: Palette.statusChipDoneStroke,
      text: Palette.accent,
    },
    finished: {
      fill: Palette.statusChipFinishedFill,
      stroke: Palette.statusChipFinishedStroke,
      text: Palette.green,
    },
    default: {
      fill: Palette.statusChipQuietFill,
      stroke: Palette.statusChipQuietStroke,
      text: Palette.muted,
    },
  };
  const colors = paletteMap[kind] ?? paletteMap.default;

  return (
    <span
      style={{
        display: 'inline-flex',
        alignItems: 'center',
        gap: 4,
        height: Size.chip,
        padding: '0 6px',
        borderRadius: Radius.chip,
        backgroundColor: colors.fill,
        border: `1px solid ${colors.stroke}`,
        fontFamily: FontFamily.system,
        fontSize: Typography.chip.size,
        fontWeight: Typography.chip.weight,
        fontVariantNumeric: 'tabular-nums',
        color: colors.text,
        lineHeight: 1,
      }}
    >
      <StatusMark kind={kind} size={Size.statusMarkSmall} beckons={false} />
      {count !== undefined && <span>{count}</span>}
    </span>
  );
};

export const DividerRow: React.FC<{ label: string; inOperator?: boolean }> = ({ label, inOperator = false }) => (
  <div
    style={{
      height: Size.menuRow,
      display: 'flex',
      alignItems: 'center',
      gap: 8,
      padding: `0 ${inOperator ? 32 : 12}px 0 12px`,
    }}
  >
    <span
      style={{
        fontSize: Typography.section.size,
        fontWeight: Typography.section.weight,
        color: Palette.tertiary,
        flexShrink: 0,
      }}
    >
      {label}
    </span>
    <span style={{ flex: 1, height: 1, backgroundColor: Palette.border }} />
  </div>
);

export const ProjectHeadingRow: React.FC<{ project: ProjectHeadingData }> = ({ project }) => {
  const { name, provider, folded, jiraKey, tunnels = [], foldedCounts = [], inOperator, statusStopColor } = project;
  const fold = project.foldProgress ?? (folded ? 1 : 0);
  const hl = project.highlight ?? 0;
  const jhl = project.jiraHighlight ?? 0;

  return (
    <div
      data-target={`heading-${project.id}`}
      style={{
        height: Size.projectRow,
        display: 'flex',
        alignItems: 'center',
        padding: '0 10px 0 12px',
        gap: 7,
        position: 'relative',
      }}
    >
      {hl > 0 && (
        <span
          style={{
            position: 'absolute',
            inset: '1px 6px',
            borderRadius: Radius.control,
            backgroundColor: `rgba(0, 122, 255, ${(0.1 * hl).toFixed(3)})`,
            boxShadow: `inset 0 0 0 1px rgba(0, 122, 255, ${(0.45 * hl).toFixed(3)}), 0 0 ${(22 * hl).toFixed(1)}px rgba(0, 122, 255, ${(0.22 * hl).toFixed(3)})`,
            pointerEvents: 'none',
          }}
        />
      )}
      {/* Chevron */}
      <svg
        width={9}
        height={9}
        viewBox="0 0 10 10"
        style={{
          flexShrink: 0,
          transform: `rotate(${(-90 * fold).toFixed(2)}deg)`,
          color: Palette.muted,
        }}
      >
        <path
          d="M2.2 3.2L5 6.3L7.8 3.2"
          fill="none"
          stroke="currentColor"
          strokeWidth="1.5"
          strokeLinecap="round"
          strokeLinejoin="round"
        />
      </svg>

      {/* Provider mark */}
      <span
        style={{
          display: 'inline-flex',
          transform: `scale(${(1 + 0.18 * hl).toFixed(3)})`,
          filter: hl > 0 ? `drop-shadow(0 0 ${(6 * hl).toFixed(1)}px rgba(255,255,255,0.55))` : undefined,
        }}
      >
        <ProviderGlyph provider={provider} size={14} scopeId={`proj_${project.id}`} />
      </span>

      {/* Project name */}
      <span
        style={{
          fontSize: Typography.bodyEmphasis.size,
          fontWeight: Typography.bodyEmphasis.weight,
          color: Palette.text,
          whiteSpace: 'nowrap',
          overflow: 'hidden',
          textOverflow: 'ellipsis',
        }}
      >
        {name}
      </span>

      {/* SSH tunnel chips */}
      {!inOperator && tunnels.length > 0 && (
        <div style={{ display: 'inline-flex', alignItems: 'center', gap: 4, marginLeft: 2, position: 'relative' }}>
          {tunnels.map((t) => {
            const isBoxed = t.state === 'on';
            const isFaint = t.state === 'off';
            const press = t.press ?? 0;
            const onAge = t.onAge ?? 99;
            const draw = Math.min(1, onAge / 14);
            const bloom = Math.max(0, 1 - onAge / 40);
            const hover = t.hover ?? (t.hoverReason ? 1 : 0);
            return (
              <span
                key={t.name}
                data-target={`ssh-${t.name}`}
                style={{
                  transform: `scale(${(1 - 0.08 * press).toFixed(3)})`,
                  boxShadow:
                    isBoxed && bloom > 0
                      ? `0 0 0 ${(1 + 3 * (1 - bloom)).toFixed(1)}px rgba(48, 209, 88, ${(0.5 * bloom).toFixed(2)}), 0 0 ${(16 * bloom).toFixed(0)}px rgba(48, 209, 88, ${(0.5 * bloom).toFixed(2)})`
                      : press > 0
                        ? `0 0 0 2px rgba(255,255,255,${(0.18 * press).toFixed(2)})`
                        : undefined,
                  display: 'inline-flex',
                  alignItems: 'center',
                  gap: 4,
                  height: Size.chip,
                  padding: isBoxed ? '0 5px' : '0 4px',
                  borderRadius: Radius.chip,
                  backgroundColor: isBoxed ? Palette.badge : 'transparent',
                  border: isBoxed ? `1px solid ${Palette.border}` : '1px solid transparent',
                  fontSize: Typography.chip.size,
                  fontWeight: Typography.chip.weight,
                  color: isFaint ? Palette.tertiary : Palette.text,
                  position: 'relative',
                }}
              >
                {t.state === 'connecting' && <StatusMark kind="background" size={8} beckons={false} />}
                {t.state === 'on' && (
                  <svg width={8} height={8} viewBox="0 0 8 8" style={{ overflow: 'visible' }}>
                    <circle
                      cx="4"
                      cy="4"
                      r="3"
                      fill="none"
                      stroke={Palette.green}
                      strokeWidth="1.3"
                      strokeDasharray={`${(18.85 * draw).toFixed(2)} 18.85`}
                      transform="rotate(-90 4 4)"
                      style={{ filter: bloom > 0 ? `drop-shadow(0 0 ${(3 * bloom).toFixed(1)}px ${Palette.green})` : undefined }}
                    />
                  </svg>
                )}
                {t.state === 'failed' && (
                  <svg width={8} height={8} viewBox="0 0 8 8">
                    <circle cx="4" cy="4" r="3" fill="none" stroke={Palette.amber} strokeWidth="1.3" />
                  </svg>
                )}
                <span>{t.name}</span>
                {t.hoverReason && hover > 0 && (
                  <span
                    style={{
                      position: 'absolute',
                      left: -4,
                      bottom: Size.chip + 7,
                      height: Size.chip + 6,
                      padding: '0 8px',
                      borderRadius: Radius.chip + 1,
                      backgroundColor: Palette.menu,
                      border: `1px solid ${Palette.borderStrong}`,
                      color: Palette.text,
                      fontSize: Typography.help.size,
                      display: 'inline-flex',
                      alignItems: 'center',
                      gap: 5,
                      whiteSpace: 'nowrap',
                      boxShadow: '0 10px 24px rgba(0,0,0,0.55), inset 0 1px 0 rgba(255,255,255,0.08)',
                      zIndex: 20,
                      opacity: hover,
                      transform: `translateY(${((1 - hover) * 5).toFixed(2)}px) scale(${(0.94 + 0.06 * hover).toFixed(3)})`,
                      transformOrigin: 'bottom left',
                    }}
                  >
                    <span style={{ width: 6, height: 6, borderRadius: '50%', backgroundColor: Palette.green, boxShadow: `0 0 6px ${Palette.green}` }} />
                    {t.hoverReason}
                  </span>
                )}
              </span>
            );
          })}
        </div>
      )}

      <div style={{ flex: 1 }} />

      {/* Folded counts */}
      {fold > 0.01 && foldedCounts.length > 0 && (
        <div
          style={{
            display: 'inline-flex',
            alignItems: 'center',
            gap: 4,
            opacity: fold,
            transform: `translateX(${((1 - fold) * 10).toFixed(2)}px) scale(${(0.85 + 0.15 * fold).toFixed(3)})`,
          }}
        >
          {foldedCounts.map((c, i) => (
            <StatusCountChip key={i} kind={c.kind} count={c.count} />
          ))}
        </div>
      )}

      {/* Jira badge */}
      {jiraKey && (
        <span
          data-target={`jira-${project.id}`}
          style={{
            transform: `scale(${(1 + 0.35 * jhl).toFixed(3)})`,
            boxShadow: jhl > 0 ? `0 0 0 1px rgba(76, 154, 255, ${(0.6 * jhl).toFixed(2)}), 0 0 ${(14 * jhl).toFixed(0)}px rgba(76, 154, 255, ${(0.5 * jhl).toFixed(2)})` : undefined,
            display: 'inline-flex',
            alignItems: 'center',
            gap: 3,
            height: Size.chip,
            padding: '0 5px',
            borderRadius: Radius.chip,
            fontSize: Typography.chip.size,
            fontWeight: Typography.chip.weight,
            color: Palette.muted,
          }}
        >
          <ProviderGlyph provider="jira" size={10} tint={jhl > 0.3 ? Brand.jira.hex : Palette.muted} />
        </span>
      )}

      {/* Trailing + or Operator folded status stop */}
      <div
        style={{
          width: Size.slot,
          height: Size.slot,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
          flexShrink: 0,
        }}
      >
        {inOperator ? (
          folded && statusStopColor ? (
            <span
              style={{
                width: Size.statusStop,
                height: Size.statusStop,
                borderRadius: '50%',
                backgroundColor: statusStopColor,
              }}
            />
          ) : null
        ) : (
          <span style={{ fontSize: 14, color: Palette.tertiary, fontWeight: 400, lineHeight: 1 }}>+</span>
        )}
      </div>
    </div>
  );
};

const CornerCheckDisc: React.FC<{
  color: string;
  occludingBg: string;
  scale?: number;
}> = ({ color, occludingBg, scale = 1 }) => {
  const s = Size.cornerBadge; // 8 pt (exact Badge.swift CornerMark)
  return (
    <span
      style={{
        position: 'absolute',
        right: -Space.hairline,
        bottom: -Space.hairline,
        width: s,
        height: s,
        borderRadius: '50%',
        backgroundColor: color,
        boxShadow: `0 0 0 1px ${occludingBg}`,
        display: 'inline-flex',
        alignItems: 'center',
        justifyContent: 'center',
        transform: scale !== 1 ? `scale(${scale.toFixed(3)})` : undefined,
      }}
    >
      <svg width={s} height={s} viewBox="0 0 8 8" style={{ display: 'block' }}>
        <path
          d="M2.1 4.15L3.4 5.45L6.0 2.75"
          fill="none"
          stroke={Palette.onAccent}
          strokeWidth={1.35}
          strokeLinecap="round"
          strokeLinejoin="round"
        />
      </svg>
    </span>
  );
};

export const TaskRowView: React.FC<{ row: TaskRowData; scopeId: string }> = ({ row, scopeId }) => {
  const bg = row.selected
    ? Palette.selected
    : row.hovered
      ? Palette.rowHover
      : row.isOperatorRow
        ? Palette.operatorRow
        : 'transparent';

  const occludingBg = row.selected
    ? Palette.selectedSolid
    : row.hovered
      ? Palette.rowHoverSolid
      : row.isOperatorRow
        ? Palette.operatorRowSolid
        : Palette.sidebar;

  const presence = row.presence ?? 1;
  if (presence <= 0.001) return null;
  const hl = row.highlight ?? 0;
  const press = row.press ?? 0;
  const mb = row.mrBadge;
  const mbPulse = mb?.pulse;
  const mbColor = mb?.state === 'approvedOpenThreads' ? Palette.amber : Palette.green;

  return (
    <div
      style={{
        height: row.presence !== undefined ? ROW_OUTER * presence : undefined,
        overflow: row.presence !== undefined ? 'hidden' : undefined,
        padding: '1px 0',
        opacity: Math.min(1, presence * 1.3),
      }}
    >
    <div
      data-target={`row-${row.id}`}
      style={{
        margin: `0 8px`,
        padding: `7px 8px 7px 10px`,
        borderRadius: Radius.control,
        backgroundColor: bg,
        border: row.selected ? `1px solid ${Palette.selectedEdge}` : '1px solid transparent',
        display: 'flex',
        alignItems: 'center',
        gap: Space.inset,
        opacity: row.dimmed ? 0.45 : 1,
        position: 'relative',
        transform:
          presence < 1 || press > 0
            ? `translateX(${((1 - presence) * -14).toFixed(2)}px) scale(${((0.97 + 0.03 * presence) * (1 - 0.012 * press)).toFixed(4)})`
            : undefined,
        boxShadow:
          hl > 0
            ? `0 0 0 1px rgba(0, 122, 255, ${(0.55 * hl).toFixed(2)}), 0 0 ${(24 * hl).toFixed(0)}px rgba(0, 122, 255, ${(0.25 * hl).toFixed(2)})`
            : undefined,
      }}
    >
      {/* Leading avatars */}
      <div
        data-target={`avatar-${row.id}`}
        style={{
          width: 34,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'flex-start',
          flexShrink: 0,
        }}
      >
        <AvatarStack
          agents={row.agents}
          size={Size.avatar}
          occludingBg={occludingBg}
          signalDisc={row.signalDisc}
          scopePrefix={scopeId}
        />
      </div>

      {/* Title & metadata subtitle */}
      <div style={{ flex: 1, minWidth: 0, display: 'flex', flexDirection: 'column', gap: 3 }}>
        <div
          style={{
            fontSize: Typography.body.size,
            fontWeight: row.selected ? 500 : 450,
            color: row.selected ? Palette.onAccent : Palette.text,
            whiteSpace: 'nowrap',
            overflow: 'hidden',
            textOverflow: 'ellipsis',
            lineHeight: '16px',
          }}
        >
          {row.title}
        </div>

        {/* Subtitle chip line or Operator activity caption */}
        {row.activityCaption ? (
          <div style={{ display: 'flex', alignItems: 'center', gap: 6, height: Size.chip }}>
            {row.needsYouChip && (
              <span
                style={{
                  fontSize: Typography.chip.size,
                  fontWeight: 600,
                  color: Palette.amber,
                  backgroundColor: Palette.statusChipAttentionFill,
                  border: `1px solid ${Palette.statusChipAttentionStroke}`,
                  borderRadius: Radius.chip,
                  padding: '0 5px',
                  height: Size.chip,
                  display: 'inline-flex',
                  alignItems: 'center',
                  whiteSpace: 'nowrap',
                  flexShrink: 0,
                }}
              >
                needs you
              </span>
            )}
            <span
              style={{
                fontSize: Typography.help.size,
                color: Palette.muted,
                whiteSpace: 'nowrap',
                overflow: 'hidden',
                textOverflow: 'ellipsis',
              }}
            >
              {row.activityCaption}
            </span>
          </div>
        ) : (
          <div
            style={{
              display: 'flex',
              alignItems: 'center',
              gap: 8,
              height: Size.chip,
              fontSize: Typography.chip.size,
              color: Palette.muted,
              overflow: 'hidden',
            }}
          >
            {row.ticketKey && (
              <span style={{ display: 'inline-flex', alignItems: 'center', gap: 3, flexShrink: 0 }}>
                <span style={{ position: 'relative', display: 'inline-flex', width: 10, height: 10, alignItems: 'center', justifyContent: 'center' }}>
                  <ProviderGlyph provider="jira" size={10} tint={Palette.muted} />
                  {row.ticketDone && <CornerCheckDisc color={Palette.green} occludingBg={occludingBg} />}
                </span>
                <span style={{ fontVariantNumeric: 'tabular-nums', fontWeight: 500 }}>{row.ticketKey}</span>
              </span>
            )}

            {row.mrBadge && (
              <span
                data-target={`mr-${row.id}`}
                style={{
                  display: 'inline-flex',
                  alignItems: 'center',
                  gap: 3,
                  flexShrink: 0,
                  position: 'relative',
                  borderRadius: 4,
                  boxShadow:
                    mbPulse !== undefined
                      ? `0 0 0 ${(1 + 5 * mbPulse).toFixed(1)}px ${mbColor}${Math.round(110 * (1 - mbPulse)).toString(16).padStart(2, '0')}, 0 0 ${(18 * (1 - mbPulse)).toFixed(0)}px ${mbColor}`
                      : undefined,
                }}
              >
                <span style={{ position: 'relative', display: 'inline-flex', width: 10, height: 10, alignItems: 'center', justifyContent: 'center' }}>
                  <ProviderGlyph provider={row.mrBadge.host} size={10} tint={Palette.muted} />
                  {row.mrBadge.state === 'approvedOpenThreads' && (
                    <CornerCheckDisc
                      color={Palette.amber}
                      occludingBg={occludingBg}
                      scale={1 + (mbPulse !== undefined ? 0.9 * Math.sin(Math.PI * Math.min(1, mbPulse * 2)) : 0)}
                    />
                  )}
                  {row.mrBadge.state === 'approved' && (
                    <CornerCheckDisc
                      color={Palette.green}
                      occludingBg={occludingBg}
                      scale={1 + (mbPulse !== undefined ? 0.9 * Math.sin(Math.PI * Math.min(1, mbPulse * 2)) : 0)}
                    />
                  )}
                </span>
                <span style={{ fontVariantNumeric: 'tabular-nums', fontWeight: 500 }}>{row.mrBadge.label}</span>
                {row.mrBadge.threads && (
                  <span style={{ color: Palette.tertiary, fontVariantNumeric: 'tabular-nums' }}>
                    {row.mrBadge.threads}
                  </span>
                )}
                {row.mrBadge.state === 'merged' && (
                  <span
                    style={{
                      display: 'inline-block',
                      color: Palette.green,
                      fontWeight: 600,
                      transform: `scale(${(1 + (mbPulse !== undefined ? 0.9 * Math.sin(Math.PI * Math.min(1, mbPulse * 2)) : 0)).toFixed(3)})`,
                      textShadow: mbPulse !== undefined ? `0 0 ${(10 * (1 - mbPulse)).toFixed(0)}px ${Palette.green}` : undefined,
                    }}
                  >
                    ⑂
                  </span>
                )}
              </span>
            )}

            {row.diff && (
              <span
                style={{
                  display: 'inline-flex',
                  alignItems: 'center',
                  gap: 3,
                  flexShrink: 0,
                  fontVariantNumeric: 'tabular-nums',
                  fontWeight: 500,
                }}
              >
                <span style={{ color: Palette.diffAdded }}>+{row.diff.added}</span>
                <span style={{ color: Palette.diffRemoved }}>−{row.diff.removed}</span>
              </span>
            )}

            {row.branch && (
              <span
                style={{
                  fontFamily: FontFamily.mono,
                  fontSize: Typography.mono.size - 0.5,
                  color: Palette.muted,
                  whiteSpace: 'nowrap',
                  overflow: 'hidden',
                  textOverflow: 'ellipsis',
                }}
              >
                {row.branch}
              </span>
            )}
          </div>
        )}
      </div>

      {/* Trailing background helper avatars (psg reviewers / helper.openTab) — exact AvatarGroupView alignment */}
      {row.helperAgents && row.helperAgents.length > 0 && (
        <div
          data-target={`helpers-${row.id}`}
          style={{
            marginRight: -6,
            flexShrink: 0,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'flex-end',
            position: 'relative',
            transform: row.helperAppear !== undefined && row.helperAppear < 0.999 ? `scale(${row.helperAppear.toFixed(3)})` : 'none',
            opacity: row.helperAppear !== undefined ? Math.min(1, row.helperAppear * 1.5) : 1,
          }}
        >
          <AvatarStack
            agents={row.helperAgents}
            size={Size.vendorMark}
            occludingBg={occludingBg}
            alignment="trailing"
            scopePrefix={`${scopeId}_hlp`}
          />
        </div>
      )}

      {/* Trailing status mark slot */}
      <div
        data-target={`status-${row.id}`}
        style={{
          position: 'relative',
          width: Size.slot,
          height: Size.slot,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
          flexShrink: 0,
          zIndex: 3,
        }}
      >
        {row.markPulse && (
          <span
            style={{
              position: 'absolute',
              left: '50%',
              top: '50%',
              width: 22,
              height: 22,
              marginLeft: -11,
              marginTop: -11,
              borderRadius: '50%',
              border: `1.5px solid ${row.markPulse.color}`,
              transform: `scale(${(0.5 + 1.5 * row.markPulse.progress).toFixed(3)})`,
              opacity: 0.85 * (1 - row.markPulse.progress),
              boxShadow: `0 0 14px ${row.markPulse.color}`,
            }}
          />
        )}
        <span
          style={{
            display: 'inline-flex',
            transform: row.markPulse ? `scale(${(1 + 0.45 * Math.sin(Math.PI * Math.min(1, row.markPulse.progress * 1.6))).toFixed(3)})` : undefined,
          }}
        >
          <StatusMark kind={row.status} size={Size.statusMark} occludingBg={occludingBg} />
        </span>
      </div>
    </div>
    </div>
  );
};
