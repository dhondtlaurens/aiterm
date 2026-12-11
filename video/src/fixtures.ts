import { SidebarGroup } from './components/Sidebar';
import { TerminalLine } from './components/ITermWindow';
import { Brand, Palette } from './design/tokens';

/**
 * Public-safe fictional workspace fixtures (mirrors docs/desktop.png and AGENTS.md rules:
 * no company names, internal hosts, or real tickets).
 */
export const HERO_PROJECT_GROUPS: SidebarGroup[] = [
  {
    project: { id: 'home', name: 'laurensdhondt', provider: 'folder', folded: true },
    tasks: [],
  },
  {
    divider: 'Personal',
    project: { id: 'aiterm', name: 'aiterm', provider: 'github' },
    tasks: [
      {
        id: 't-session',
        title: 'Refactor the session tracker',
        agents: ['claude', 'codex'],
        status: 'working',
        selected: true,
        diff: { added: 212, removed: 148 },
        branch: 'refactor/session-tracker',
      },
      {
        id: 't-helper',
        title: 'Fix orphaned helper on restart',
        agents: ['pi'],
        status: 'done',
        diff: { added: 18, removed: 6 },
        branch: 'fix/orphaned-helper',
      },
    ],
  },
  {
    divider: 'Work',
    project: { id: 'acme', name: 'acme', provider: 'gitlab', jiraKey: 'ACME' },
    tasks: [
      {
        id: 't-rank',
        title: 'Quantize the ranking model to int8',
        agents: ['pi'],
        status: 'background',
        ticketKey: 'ML-412',
        diff: { added: 96, removed: 31 },
        branch: 'feat/int8-quantization',
      },
      {
        id: 't-web',
        title: 'Release new marketing website',
        agents: ['codex', 'claude'],
        status: 'needsInput',
        ticketKey: 'WEB-221',
        mrBadge: { host: 'gitlab', label: '!87', state: 'open' },
        branch: 'release/marketing-site',
      },
    ],
  },
];

export const HERO_TERMINAL_LINES: TerminalLine[] = [
  { text: '✳ Welcome to Claude Code  ·  opus  ·  ~/aiterm/.worktrees/session-tracker', color: Brand.claude.hex },
  { text: '' },
  {
    text: '> Refactor the session tracker into one owner: LiveSessions and CheckoutMonitor\n  each keep their own copy of the open tabs. Fold that into a SessionTracker.',
    bg: 'rgba(255, 255, 255, 0.09)',
    color: Palette.text,
  },
  { text: '● Both copies are rebuilt from the same workspace snapshot, so one owner can', color: Palette.text },
  { text: '  feed the sidebar and the tab titles alike. Reading both first.', color: Palette.text },
  { text: '' },
  { text: '● Read(app/Sources/AiTerm/LiveSessions.swift)', color: Palette.green, bold: true },
  { text: '  └ Read 214 lines', color: Palette.muted },
  { text: '● Read(app/Sources/AiTerm/CheckoutMonitor.swift)', color: Palette.green, bold: true },
  { text: '  └ Read 171 lines', color: Palette.muted },
  { text: '● Write(app/Sources/AiTerm/SessionTracker.swift)', color: Palette.green, bold: true },
  { text: '  └ Wrote 96 lines to app/Sources/AiTerm/SessionTracker.swift', color: Palette.muted },
  { text: '● Update(app/Sources/AiTerm/CheckoutMonitor.swift)', color: Palette.green, bold: true },
  { text: '  └ Added 1 line, removed 2 lines', color: Palette.muted },
  { text: '    164 -        let sessions = live.sessions', color: Palette.diffRemoved },
  { text: '    165 -        let titles = SidebarModel.sessionTitles(state: workspace()),', color: Palette.diffRemoved },
  { text: '    164 +        let titles = tracker.titles(after: scan)', color: Palette.diffAdded },
  { text: '    165          await onTitles(titles, tracker.sessions)', color: Palette.text },
  { text: '' },
  { text: '● Bash(scripts/test.sh)', color: Palette.green, bold: true },
  { text: '  └ Executed 412 tests, with 0 failures', color: Palette.muted },
  { text: '✳ Moving tab titles onto the tracker… (4m 02s · ↓ 6.2k tokens · esc to interrupt)', color: Brand.claude.hex },
];
