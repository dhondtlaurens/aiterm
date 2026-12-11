import React from 'react';
import { useCurrentFrame } from 'remotion';
import { FontFamily, Palette } from '../design/tokens';
import { MacWindow } from './MacWindow';

export interface TerminalTab {
  title: string;
  shortcut: string;
  active?: boolean;
  /** 0..1 spring expansion when a new tab pops into the bar. */
  appear?: number;
}

export interface TerminalLine {
  text: string;
  color?: string;
  bg?: string;
  bold?: boolean;
  indent?: number;
  /** Blinking block caret after this line (live streaming). */
  caret?: boolean;
  /** 0..1 entrance (fade + rise). */
  appear?: number;
  /** Luminous highlight colour (e.g. the merge delivery line). */
  glow?: string;
  /** 0..1 glow intensity. */
  glowAmount?: number;
}

/**
 * Streams terminal lines character-by-character from `start`, like live agent output:
 * the line being written carries a caret, earlier lines are complete.
 */
export const streamLines = (
  lines: TerminalLine[],
  frame: number,
  start: number,
  charsPerFrame = 2.6,
  gap = 3,
): TerminalLine[] => {
  const out: TerminalLine[] = [];
  let t = start;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const dur = line.text.length === 0 ? 2 : Math.max(5, line.text.length / charsPerFrame);
    if (frame < t) break;
    const elapsed = frame - t;
    const appear = Math.min(1, elapsed / 7);
    if (elapsed >= dur) {
      out.push({ ...line, appear });
    } else {
      const n = Math.max(1, Math.floor((elapsed / dur) * line.text.length));
      out.push({ ...line, text: line.text.slice(0, n), caret: true, appear });
      return out;
    }
    t += dur + gap;
  }
  if (out.length > 0 && out.length === lines.length) out[out.length - 1] = { ...out[out.length - 1], caret: true };
  return out;
};

export interface ITermWindowProps {
  width?: number;
  height?: number;
  windowTitle: string;
  tabs?: TerminalTab[];
  lines: TerminalLine[];
  promptLine?: string;
  statusBar?: string;
  focused?: boolean;
  style?: React.CSSProperties;
}

export const ITermWindow: React.FC<ITermWindowProps> = ({
  width = 960,
  height = 820,
  windowTitle,
  tabs = [{ title: windowTitle, shortcut: '⌘1', active: true }],
  lines,
  promptLine,
  statusBar = '▸▸ accept edits on (shift+tab to cycle)',
  focused = true,
  style,
}) => {
  const frame = useCurrentFrame();
  const caretOn = Math.floor(frame / 16) % 2 === 0;
  return (
    <MacWindow
      width={width}
      height={height}
      title={windowTitle}
      background={Palette.sidebar}
      focused={focused}
      style={style}
    >
      {/* iTerm2 tab bar */}
      <div
        style={{
          height: 28,
          display: 'flex',
          backgroundColor: '#131416',
          borderTop: `1px solid ${Palette.border}`,
          borderBottom: `1px solid ${Palette.border}`,
          flexShrink: 0,
        }}
      >
        {tabs.map((tab, idx) => (
          <div
            key={idx}
            data-target={`iterm-tab-${idx}`}
            style={{
              flexGrow: tab.appear ?? 1,
              flexBasis: 0,
              minWidth: 0,
              overflow: 'hidden',
              opacity: Math.min(1, (tab.appear ?? 1) * 1.4),
              boxShadow:
                tab.appear !== undefined && tab.appear < 1
                  ? `inset 0 2px 0 rgba(0, 122, 255, ${(0.9 * (1 - tab.appear)).toFixed(2)})`
                  : undefined,
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'space-between',
              padding: '0 12px',
              backgroundColor: tab.active ? Palette.sidebar : 'transparent',
              borderRight: idx < tabs.length - 1 ? `1px solid ${Palette.border}` : 'none',
              fontSize: 11.5,
              color: tab.active ? Palette.text : Palette.tertiary,
              fontWeight: tab.active ? 500 : 400,
            }}
          >
            <span style={{ opacity: 0.45, flexShrink: 0 }}>×</span>
            <span style={{ whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' }}>
              {tab.title}
            </span>
            <span style={{ fontSize: 10.5, color: Palette.tertiary, fontVariantNumeric: 'tabular-nums', flexShrink: 0 }}>
              {tab.shortcut}
            </span>
          </div>
        ))}
      </div>

      {/* Terminal content */}
      <div
        style={{
          flex: 1,
          minHeight: 0,
          padding: '16px 20px',
          fontFamily: FontFamily.mono,
          fontSize: 13.5,
          lineHeight: 1.56,
          color: Palette.text,
          display: 'flex',
          flexDirection: 'column',
          overflow: 'hidden',
        }}
      >
        <div style={{ flex: 1, overflow: 'hidden' }}>
          {lines.map((line, idx) => (
            <div
              key={idx}
              style={{
                color: line.color ?? Palette.text,
                backgroundColor: line.bg ?? 'transparent',
                fontWeight: line.bold ? 600 : 400,
                padding: line.bg ? '4px 8px' : '0',
                marginLeft: line.indent ? line.indent * 12 : 0,
                marginBottom: line.bg ? 6 : 2,
                borderRadius: line.bg ? 4 : 0,
                whiteSpace: 'pre-wrap',
                wordBreak: 'break-word',
                opacity: line.appear ?? 1,
                transform: line.appear !== undefined && line.appear < 1 ? `translateY(${((1 - line.appear) * 5).toFixed(2)}px)` : undefined,
                boxShadow:
                  line.glow && (line.glowAmount ?? 0) > 0
                    ? `0 0 0 1px ${line.glow}, 0 0 ${(28 * (line.glowAmount ?? 0)).toFixed(0)}px ${line.glow}`
                    : undefined,
              }}
            >
              {line.text || '\u00A0'}
              {line.caret && (
                <span
                  style={{
                    display: 'inline-block',
                    width: 8,
                    height: 15,
                    marginLeft: 2,
                    verticalAlign: 'text-bottom',
                    backgroundColor: Palette.text,
                    opacity: caretOn ? 0.85 : 0.15,
                  }}
                />
              )}
            </div>
          ))}
        </div>

        {/* Prompt input footer */}
        {promptLine !== undefined && (
          <div style={{ marginTop: 12 }}>
            <div style={{ borderTop: `1px solid ${Palette.borderStrong}`, padding: '8px 0', display: 'flex', alignItems: 'center', gap: 8 }}>
              <span style={{ color: Palette.muted }}>&gt;</span>
              <span style={{ color: Palette.text }}>{promptLine}</span>
              <span
                style={{
                  display: 'inline-block',
                  width: 8,
                  height: 15,
                  backgroundColor: Palette.text,
                  opacity: 0.85,
                }}
              />
            </div>
            <div style={{ borderTop: `1px solid ${Palette.border}`, paddingTop: 6, fontSize: 12, color: '#9D86FF' }}>
              {statusBar}
            </div>
          </div>
        )}
      </div>
    </MacWindow>
  );
};
