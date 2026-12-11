import React from 'react';
import { BrandPaths, scopeSvgIds, VendorSVGs } from '../design/logos';
import { Brand, FontFamily, LogoFit, Palette, ShellPromptMetrics } from '../design/tokens';

export type AgentKind = 'claude' | 'codex' | 'agy' | 'pi' | 'shell';
export type ProviderKind = 'github' | 'gitlab' | 'jira' | 'vscode' | 'folder';

export const BrandGlyph: React.FC<{
  brand: keyof typeof Brand;
  size: number;
  fill?: string;
}> = ({ brand, size, fill }) => {
  const meta = Brand[brand];
  const path = BrandPaths[meta.logoPathKey];
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" style={{ display: 'block', flexShrink: 0 }}>
      <path d={path} fill={fill ?? meta.hex} />
    </svg>
  );
};

export const GitLabFourColourGlyph: React.FC<{ size: number; scopeId?: string }> = ({ size, scopeId = 'gl' }) => (
  <span
    style={{ display: 'inline-block', width: size, height: size, flexShrink: 0, lineHeight: 0 }}
    dangerouslySetInnerHTML={{
      __html: scopeSvgIds(VendorSVGs.gitlabFourColourSVG, scopeId).replace(
        '<svg ',
        `<svg width="${size}" height="${size}" `,
      ),
    }}
  />
);

export const ShellPromptGlyph: React.FC<{ size: number }> = ({ size }) => {
  const cursorW = Math.max(1.5, size * ShellPromptMetrics.cursorWidth);
  const gap = size * ShellPromptMetrics.cursorGap;
  return (
    <span
      style={{
        display: 'inline-flex',
        alignItems: 'center',
        justifyContent: 'center',
        width: size,
        height: size,
        lineHeight: 1,
      }}
    >
      <span
        style={{
          fontFamily: FontFamily.mono,
          fontWeight: 800,
          fontSize: size * 0.92,
          color: Palette.itermPrompt,
          lineHeight: 1,
        }}
      >
        $
      </span>
      <span
        style={{
          width: cursorW,
          height: size * 0.88,
          marginLeft: gap * 0.55,
          backgroundColor: Palette.itermCursor,
          borderRadius: 0.6,
          display: 'inline-block',
        }}
      />
    </span>
  );
};

/**
 * Exact recreation of app/Sources/AiTerm/Views/VendorMark.swift using synced LogoFit
 * scales, optical (dx, dy) offsets, and complete SVGs from Logos.swift.
 */
export const VendorMark: React.FC<{
  agent: AgentKind;
  size?: number;
  scopeId?: string;
  muted?: boolean;
}> = ({ agent, size = 18, scopeId = 'vm', muted = false }) => {
  const wrapStyle: React.CSSProperties = {
    width: size,
    height: size,
    borderRadius: '50%',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    position: 'relative',
    flexShrink: 0,
    opacity: muted ? 0.4 : 1,
    overflow: 'hidden',
  };

  if (agent === 'claude') {
    const inner = size * LogoFit.standard.scale;
    return (
      <span style={{ ...wrapStyle, backgroundColor: Brand.claude.hex }}>
        <BrandGlyph brand="claude" size={inner} fill={Palette.markPaper} />
      </span>
    );
  }

  if (agent === 'codex') {
    const inner = size * LogoFit.standard.scale;
    return (
      <span style={{ ...wrapStyle, backgroundColor: Palette.markPaper }}>
        <BrandGlyph brand="openai" size={inner} fill={Brand.openai.hex} />
      </span>
    );
  }

  if (agent === 'pi') {
    const inner = size * LogoFit.pi.scale;
    const svg = scopeSvgIds(VendorSVGs.piBadgeSVG, `pi_${scopeId}`).replace(
      '<svg ',
      `<svg width="${inner}" height="${inner}" `,
    );
    return (
      <span style={{ ...wrapStyle, backgroundColor: Palette.markInk }}>
        <span
          style={{
            display: 'inline-flex',
            transform: `translate(${size * LogoFit.pi.dx}px, ${size * LogoFit.pi.dy}px)`,
            lineHeight: 0,
          }}
          dangerouslySetInnerHTML={{ __html: svg }}
        />
      </span>
    );
  }

  if (agent === 'agy') {
    const inner = size * LogoFit.agy.scale;
    const svg = scopeSvgIds(VendorSVGs.antigravitySVG, `agy_${scopeId}`)
      .replace(/width="180"/, `width="${inner}"`)
      .replace(/height="180"/, `height="${inner}"`);
    return (
      <span style={{ ...wrapStyle, backgroundColor: Palette.markPaper }}>
        <span style={{ display: 'inline-flex', lineHeight: 0 }} dangerouslySetInnerHTML={{ __html: svg }} />
      </span>
    );
  }

  // shell (iTerm2)
  const inner = size * LogoFit.iterm.scale;
  return (
    <span style={{ ...wrapStyle, backgroundColor: Palette.markInk }}>
      <span
        style={{
          display: 'inline-flex',
          transform: `translate(${size * LogoFit.iterm.dx}px, ${size * LogoFit.iterm.dy}px)`,
        }}
      >
        <ShellPromptGlyph size={inner} />
      </span>
    </span>
  );
};

export const AvatarStack: React.FC<{
  agents: AgentKind[];
  size?: number;
  occludingBg: string;
  signalDisc?: boolean;
  alignment?: 'leading' | 'trailing';
  scopePrefix?: string;
}> = ({ agents, size = 18, occludingBg, signalDisc = false, alignment = 'leading', scopePrefix = 'av' }) => {
  // Exact AvatarGroupView.swift + SidebarModel.avatars(of:max:2):
  // -5 overlap, 2px occluding ring on every mark, right mark on top;
  // when agents.length > max (2), the second slot becomes +n so width stays fixed.
  const max = 2;
  const overlap = 5;
  const fixedWidth = size * max - overlap;
  const overflow = agents.length > max ? agents.length - (max - 1) : 0;
  const shown = overflow > 0 ? agents.slice(0, max - 1) : agents;

  return (
    <div
      style={{
        display: 'flex',
        alignItems: 'center',
        justifyContent: alignment === 'trailing' ? 'flex-end' : 'flex-start',
        width: fixedWidth,
        height: size,
        position: 'relative',
        flexShrink: 0,
      }}
    >
      {shown.map((agent, idx) => (
        <div
          key={`${agent}-${idx}`}
          style={{
            marginLeft: idx === 0 ? 0 : -overlap,
            zIndex: idx + 1,
            width: size,
            height: size,
            borderRadius: '50%',
            boxShadow: `0 0 0 2px ${occludingBg}`,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            position: 'relative',
            flexShrink: 0,
          }}
        >
          <VendorMark agent={agent} size={size} scopeId={`${scopePrefix}_${idx}`} />
        </div>
      ))}
      {overflow > 0 && (
        <div
          style={{
            marginLeft: -overlap,
            zIndex: shown.length + 1,
            width: size,
            height: size,
            borderRadius: '50%',
            backgroundColor: Palette.controlActive,
            boxShadow: `0 0 0 2px ${occludingBg}`,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            fontFamily: FontFamily.system,
            fontSize: 9.5,
            fontWeight: 600,
            color: Palette.text,
            flexShrink: 0,
          }}
        >
          +{overflow}
        </div>
      )}
      {signalDisc && (
        <div
          data-target={`disc-${scopePrefix}`}
          style={{
            position: 'absolute',
            left: size - 7,
            bottom: -2,
            width: 9,
            height: 9,
            borderRadius: '50%',
            backgroundColor: Palette.markPaper,
            boxShadow: `0 0 0 2px ${occludingBg}`,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            zIndex: 10,
          }}
        >
          <svg width={6} height={6} viewBox="0 0 16 16" fill="none">
            <circle cx="4" cy="8" r="1.8" fill={Palette.markInk} />
            <path d="M8 4.8a4.5 4.5 0 0 1 0 6.4" stroke={Palette.markInk} strokeWidth="1.8" strokeLinecap="round" />
            <path d="M11 2.5a7.8 7.8 0 0 1 0 11" stroke={Palette.markInk} strokeWidth="1.8" strokeLinecap="round" />
          </svg>
        </div>
      )}
    </div>
  );
};

export const ProviderGlyph: React.FC<{
  provider: ProviderKind;
  size?: number;
  tint?: string;
  scopeId?: string;
}> = ({ provider, size = 14, tint, scopeId = 'pv' }) => {
  if (provider === 'github') {
    return <BrandGlyph brand="github" size={size} fill={tint ?? Brand.github.hex} />;
  }
  if (provider === 'gitlab') {
    return tint ? (
      <BrandGlyph brand="gitlab" size={size} fill={tint} />
    ) : (
      <GitLabFourColourGlyph size={size} scopeId={scopeId} />
    );
  }
  if (provider === 'jira') {
    return <BrandGlyph brand="jira" size={size} fill={tint ?? Brand.jira.hex} />;
  }
  if (provider === 'vscode') {
    return <BrandGlyph brand="vscode" size={size} fill={tint ?? Brand.vscode.hex} />;
  }
  // folder glyph
  return (
    <svg width={size} height={size} viewBox="0 0 16 16" fill="none" style={{ flexShrink: 0 }}>
      <path
        d="M1.8 4.2A1.4 1.4 0 0 1 3.2 2.8h3l1.3 1.4h5.3a1.4 1.4 0 0 1 1.4 1.4v6.2a1.4 1.4 0 0 1-1.4 1.4H3.2a1.4 1.4 0 0 1-1.4-1.4V4.2Z"
        fill={tint ?? Palette.muted}
      />
    </svg>
  );
};
