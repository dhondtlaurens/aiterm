import React from 'react';
import { Palette, Radius, Size, Typography } from '../design/tokens';
import { MacWindow } from './MacWindow';
import { SidebarFooter, SidebarFooterData } from './SidebarFooter';
import {
  DividerRow,
  ProjectHeadingData,
  ProjectHeadingRow,
  ROW_OUTER,
  StatusCountChip,
  TaskRowData,
  TaskRowView,
} from './SidebarRows';
import { StatusKind } from './StatusMark';
import { StatusLineOverlay, StatusLineStretch } from './StatusLine';

export interface SidebarGroup {
  divider?: string;
  project: ProjectHeadingData;
  tasks: TaskRowData[];
}

export interface SidebarProps {
  width?: number;
  height?: number;
  operatorOpen?: boolean;
  operatorPaused?: boolean;
  operatorSignalCount?: number;
  operatorFoldedChip?: { kind: StatusKind; count: number } | null;
  decisionsBadgeCount?: number;
  operatorRow?: TaskRowData;
  operatorGroups?: SidebarGroup[];
  statusLineStretches?: StatusLineStretch[];
  projectsFoldedChips?: Array<{ kind: StatusKind; count: number }>;
  /** 0..1 one-shot glow on the folded Projects chips (task handed back by Take Over). */
  projectsChipsPulse?: number;
  /** 0..1 tactile press on the Operator heading (heading menu). */
  operatorHeadingPress?: number;
  projectGroups: SidebarGroup[];
  footer?: SidebarFooterData;
  focused?: boolean;
  overlay?: React.ReactNode;
  style?: React.CSSProperties;
}

const SignalIcon: React.FC<{ count: number; amber?: boolean }> = ({ count, amber }) => (
  <span
    style={{
      display: 'inline-flex',
      alignItems: 'center',
      gap: 3,
      fontSize: Typography.chip.size,
      fontWeight: 500,
      fontVariantNumeric: 'tabular-nums',
      color: amber ? Palette.amber : Palette.tertiary,
    }}
  >
    <svg width={11} height={11} viewBox="0 0 16 16" fill="none">
      <circle cx="4" cy="8" r="1.6" fill="currentColor" />
      <path d="M7.5 4.8a4.5 4.5 0 0 1 0 6.4" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" />
      <path d="M10.5 2.4a8 8 0 0 1 0 11.2" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" />
    </svg>
    <span>{count}</span>
  </span>
);

const DecisionsIcon: React.FC<{ count: number }> = ({ count }) => (
  <span
    style={{
      display: 'inline-flex',
      alignItems: 'center',
      gap: 3,
      fontSize: Typography.chip.size,
      fontWeight: 600,
      fontVariantNumeric: 'tabular-nums',
      color: Palette.amber,
    }}
  >
    <svg width={11} height={11} viewBox="0 0 16 16" fill="none">
      <path
        d="M8 1.6L13.4 3.8v4.1c0 3.3-2.3 5.5-5.4 6.6-3.1-1.1-5.4-3.3-5.4-6.6V3.8L8 1.6Z"
        stroke="currentColor"
        strokeWidth="1.5"
        strokeLinejoin="round"
      />
      <path d="M5.6 8.1l1.7 1.7 3.2-3.3" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
    </svg>
    <span>{count}</span>
  </span>
);

export const Sidebar: React.FC<SidebarProps> = ({
  width = 390,
  height = 820,
  operatorOpen = false,
  operatorPaused = false,
  operatorSignalCount = 1,
  operatorFoldedChip = { kind: 'needsInput', count: 2 },
  decisionsBadgeCount = 0,
  operatorRow,
  operatorGroups = [],
  statusLineStretches,
  projectsFoldedChips = [],
  projectsChipsPulse,
  operatorHeadingPress = 0,
  projectGroups,
  footer,
  focused = true,
  overlay,
  style,
}) => {
  return (
    <MacWindow width={width} height={height} background={Palette.sidebar} focused={focused} style={style}>
      {/* Scrollable sidebar list */}
      <div style={{ flex: 1, minHeight: 0, overflow: 'hidden', position: 'relative', paddingTop: 4 }}>
        {/* OPERATOR Section Heading */}
        <div
          style={{
            height: Size.menuRow + 6,
            display: 'flex',
            alignItems: 'center',
            padding: '0 10px 0 14px',
            gap: 8,
          }}
        >
          <span
            data-target="operator-heading"
            style={{
              fontSize: Typography.section.size,
              fontWeight: 600,
              color: operatorPaused ? Palette.amber : Palette.tertiary,
              padding: '2px 5px',
              margin: '0 -5px',
              borderRadius: Radius.chip,
              backgroundColor: operatorHeadingPress > 0 ? `rgba(255,255,255,${(0.1 * operatorHeadingPress).toFixed(3)})` : undefined,
            }}
          >
            {operatorPaused ? 'Operator · paused' : 'Operator'}
          </span>
          <div style={{ flex: 1 }} />

          {!operatorOpen && operatorFoldedChip && (
            <StatusCountChip kind={operatorFoldedChip.kind} count={operatorFoldedChip.count} />
          )}

          {!operatorOpen && (
            <svg width={9} height={9} viewBox="0 0 10 10" style={{ color: Palette.tertiary }}>
              <path
                d="M3.2 2.2L6.3 5L3.2 7.8"
                fill="none"
                stroke="currentColor"
                strokeWidth="1.5"
                strokeLinecap="round"
                strokeLinejoin="round"
              />
            </svg>
          )}

          {decisionsBadgeCount > 0 && <DecisionsIcon count={decisionsBadgeCount} />}
          {operatorSignalCount > 0 && <SignalIcon count={operatorSignalCount} />}
          <span
            style={{
              width: Size.slot,
              textAlign: 'center',
              fontSize: 14,
              color: Palette.tertiary,
              lineHeight: 1,
            }}
          >
            +
          </span>
        </div>

        {/* OPERATOR open content */}
        {operatorOpen && (
          <div style={{ position: 'relative' }}>
            {statusLineStretches && statusLineStretches.length > 0 && (
              <StatusLineOverlay x={width - 29} stretches={statusLineStretches} />
            )}
            {operatorRow && <TaskRowView row={{ ...operatorRow, isOperatorRow: true }} scopeId="op_row" />}
            {operatorGroups.map((group) => (
              <div key={group.project.id}>
                {group.divider && <DividerRow label={group.divider} inOperator />}
                <ProjectHeadingRow project={{ ...group.project, inOperator: true }} />
                {!group.project.folded &&
                  group.tasks.map((task) => <TaskRowView key={task.id} row={task} scopeId={`op_${task.id}`} />)}
              </div>
            ))}
          </div>
        )}

        {/* PROJECTS Section Heading */}
        <div
          style={{
            height: Size.menuRow + 6,
            display: 'flex',
            alignItems: 'center',
            padding: '0 10px 0 14px',
            marginTop: 6,
            gap: 6,
          }}
        >
          <span
            style={{
              fontSize: Typography.section.size,
              fontWeight: 600,
              color: Palette.tertiary,
            }}
          >
            Projects
          </span>
          <div style={{ flex: 1 }} />
          {operatorOpen && (
            <span
              data-target="projects-chips"
              style={{
                display: 'inline-flex',
                gap: 6,
                borderRadius: Radius.chip + 1,
                boxShadow:
                  projectsChipsPulse !== undefined
                    ? `0 0 0 ${(1 + 5 * projectsChipsPulse).toFixed(1)}px rgba(0, 122, 255, ${(0.5 * (1 - projectsChipsPulse)).toFixed(2)}), 0 0 ${(20 * (1 - projectsChipsPulse)).toFixed(0)}px rgba(0, 122, 255, ${(0.6 * (1 - projectsChipsPulse)).toFixed(2)})`
                    : undefined,
              }}
            >
              {projectsFoldedChips.map((c, idx) => (
                <StatusCountChip key={idx} kind={c.kind} count={c.count} />
              ))}
            </span>
          )}
          {operatorOpen && (
            <svg width={9} height={9} viewBox="0 0 10 10" style={{ color: Palette.tertiary }}>
              <path
                d="M3.2 2.2L6.3 5L3.2 7.8"
                fill="none"
                stroke="currentColor"
                strokeWidth="1.5"
                strokeLinecap="round"
                strokeLinejoin="round"
              />
            </svg>
          )}
          <span
            style={{
              width: Size.slot,
              textAlign: 'center',
              fontSize: 14,
              color: Palette.tertiary,
              lineHeight: 1,
            }}
          >
            +
          </span>
        </div>

        {/* PROJECTS open content */}
        {!operatorOpen &&
          projectGroups.map((group) => (
            <div key={group.project.id}>
              {group.divider && <DividerRow label={group.divider} />}
              <ProjectHeadingRow project={group.project} />
              {group.project.foldProgress !== undefined ? (
                group.project.foldProgress < 0.999 && (
                  <div
                    style={{
                      height: group.tasks.length * ROW_OUTER * (1 - group.project.foldProgress),
                      overflow: 'hidden',
                      opacity: 1 - 0.7 * group.project.foldProgress,
                    }}
                  >
                    {group.tasks.map((task) => (
                      <TaskRowView key={task.id} row={task} scopeId={`p_${task.id}`} />
                    ))}
                  </div>
                )
              ) : (
                !group.project.folded &&
                group.tasks.map((task) => <TaskRowView key={task.id} row={task} scopeId={`p_${task.id}`} />)
              )}
            </div>
          ))}

        {overlay}
      </div>

      {/* Telemetry Footer */}
      <SidebarFooter data={footer} />
    </MacWindow>
  );
};
