# Held Codex usage resets in the sidebar footer

## Goal
Codex grants free **usage-limit resets** (type + expiry, e.g. 3 × "Full reset" expiring 2, 12 and 26 Dec). AiTerm
shows none of them, so one can lapse unused. Show how many Codex holds in the footer's Usage pane, a card listing
each reset's type and expiry, and a button to Codex's usage page (AiTerm never uses a reset itself).
Research: `docs/research/2026-12-01-usage-resets.md` (local). Design: proposal 1A, 2A, 3A, picked on the local
Proposals tab of `docs/design/design-system.html` and, once built, moved into its Sidebar footer component.

## Approach (what grilling decided)
- **Codex only.** Claude deferred (undocumented, experiment-gated endpoint + Claude Code's OAuth token). The model
  and card stay vendor-neutral so Claude is a feed later.
- **App-side read, no daemon/wire change.** The app already locates and runs agent CLIs
  (`LoginShellLocator.shared`, `HarnessCommandRunner`, `ProcessRunner`). A short conversation with
  `codex app-server` over stdio: `initialize` → `initialized` → `account/rateLimits/read`, read until the id-2
  reply, then terminate; 10 s deadline. Proven: with stdin closed early it answers only `initialize` and exits, so
  stdin must stay open until the reply. Codex uses its own sign-in; AiTerm holds no token.
- **Cadence:** at start, every 15 min (`PollLoop`), and on card open (coalesced within 30 s).
- **Failure keeps the last good list** until its own expiries pass or 2 h pass without a good read; any error,
  missing CLI or API-key auth is "unknown" → nothing drawn. Only `status: available` credits count;
  `availableCount` is authoritative at read time; between reads the shown count is `availableCount` minus the
  listed credits whose expiry has passed (the unseen part of a capped list is kept), and nothing is drawn at 0;
  `credits: null` → count only; capped list → "Showing 2 of 3".
- **1A:** the count is a `.quiet` `Badge` ("3 resets", "1 reset") in the Codex row's third column, with an action;
  zero/unknown draw nothing; footer height unchanged.
- **Expiry dates** in the footer's 24 h, en_GB style but never ambiguous: same day `17:45`, within six days
  `Wed 17:45`, later `Sat 26 Dec 07:04` (a new `fmtExpiry` beside `fmtReset`, sharing its formatter cache;
  VoiceOver gets the full weekday and month). `fmtReset` itself is unchanged.
- **2A:** a reset expiring within 24 h has its expiry in `Palette.amber` inside the card; the count stays quiet.
- **3A:** click (Space/Return) opens a card above the row on `menuChrome`: heading "Codex usage resets" +
  "Available 3", rows type + expiry, earliest first, five then scroll,
  description omitted; foot: secondary `PushButtonStyle` "Open usage page" → `https://chatgpt.com/settings/usage`,
  then close. Escape, outside click or a second click closes. No new tokens; no new primitive.

## Files
AiTermCore
- create `Sources/AiTermCore/Usage/UsageResets.swift` — `UsageResets {available, items[{id, title, expiresAt?}], readAt}`
  and the pure parse of an `account/rateLimits/read` result (filter, dedupe by id, sort, null/capped rules).
- create `Sources/AiTermCore/Usage/CodexAppServer.swift` — the stdio conversation behind an injectable port
  (live: `Process` + pipes, the requests written before launch so no write can raise SIGPIPE, deadline,
  terminate; the CLI's PATH from `ProcessRunner.environment(runningCLI:)`).
- modify `Sources/AiTermCore/Sidebar/SidebarModel.swift` — `UsageVendorRow.resets` (badge words, VoiceOver text,
  card rows with `fmtExpiry`, soon flag, coverage line); `usageVendorRows` takes the resets and drops expired items.

AiTerm
- modify `Sources/AiTerm/AppPorts.swift` — a `resetsReader` port (`UsageResetsReader`) (live: `LoginShellLocator.shared` + the
  app-server conversation; it is the only path to the CLI), so no test reaches the installed, signed-in Codex.
- modify `Tests/AiTermTests/ScratchController.swift` — the scratch ports answer "unknown" (no CLI).
- create `Sources/AiTerm/UsageResetsMonitor.swift` — `@Observable`, `MachineMonitor`'s shape (`PollLoop`,
  `ThreadWork`), keep-last-good/2 h rule, `refresh()` coalesced, start/stop.
- modify `Sources/AiTerm/AppController.swift` — own, start and stop the monitor; locate `codex`.
- modify `Sources/AiTerm/Views/SidebarView.swift` — `SidebarFooterHost` passes resets into `usageVendorRows`; the
  footer's badge action opens the card.
- modify `Sources/AiTerm/Views/SidebarFooter.swift` — third column draws the quiet `Badge` when a vendor holds
  resets; doc comment records the decision (1 Dec 2026).
- create `Sources/AiTerm/Views/UsageResetsCard.swift` — the card view and its click-toggled presenter on its own
  non-activating child panel that **can become key** (`BackgroundCardPanel` is final and refuses key): opening
  makes it key so Tab reaches "Open usage page"; Escape (`cancelOperation`), an outside click or a second click
  closes it, as do a click elsewhere in AiTerm and AiTerm losing the front (a click in iTerm2), and gives the
  keyboard back to the window that had it. Opens the URL with `NSWorkspace`.
- modify `Sources/AiTerm/Snapshots/SidebarSnapshots.swift` (+ `Fixture.swift`) — `sidebar-footer-resets.png`,
  `usage-resets-card.png` (amber row, capped and count-only variants).

Docs
- modify `docs/architecture.md` — ownership row: Codex resets, app-side `codex app-server` read.
- modify `app/Sources/AiTermUI/README.md` — app composition inventory: `UsageResetsCard`.
- modify `docs/design/design-system.html` (local, not published) — remove the proposal, sync the footer section.
- `docs/research/2026-12-01-usage-resets.md` stays local (`.gitignore`: AI working documents).
No daemon, wire-contract, Signal or saved-workspace change (no update script).

## Proof
- AiTermCoreTests: `UsageResetsTests` (parse: the live sample, null credits, capped, redeemed/redeeming dropped,
  duplicate ids, null expiry, unknown title, malformed → nil); `CodexAppServerTests` with a fake executable script
  (answers after `initialized`; hangs → deadline kills; exits early → nil); `SidebarModelTests` (badge words
  singular/plural, nothing at 0/unknown, expired dropped at `now`, soon within 24 h, coverage line, card dates
  from `fmtExpiry`: `Sat 26 Dec 07:04`).
- AiTermCoreTests: `fmtExpiry` on the multi-week sample (2, 12 and 26 Dec 2026 from Tue 1 Dec, Europe/Brussels):
  `Wed 17:45`, `Sat 12 Dec 23:23`, `Sat 26 Dec 07:04`; same-day form; full form.
- AiTermCoreTests: count after expiry: 3 listed, first expired → `2 resets`; all listed expired → nothing; capped
  (3 of which 2 listed, both expired) → `1 reset`.
- AiTermTests: `UsageResetsCardPresenterTests` (hosted, transparent test window): open → panel is key; Escape
  closes it and the window that had the keyboard has it again; a second toggle closes; AiTerm going inactive
  closes it; a press on the row closes it without its release reopening it; a press elsewhere closes it.
- AiTermCoreTests: a server that exits without reading its input gives nothing and does not end the test process.
- AiTermTests: `UsageResetsMonitorTests` (failure keeps last good, 2 h staleness clears, refresh coalesces);
  `SidebarFooterGeometryTests` (badge in column 3, footer height unchanged with/without resets).
- Visual: `scripts/snapshots.sh build/snapshots-before` on main vs `build/snapshots-after`, read both.
- Gate: `scripts/test.sh` (background), then `require-full` or `scripts/test.sh all` before merge.
- Live check for the maintainer: run the dev build, see "3 resets" on the Codex row, click → three Full resets,
  Wed 17:45 in amber, "Open usage page" opens chatgpt.com.

## To-dos
- [ ] Parse: `UsageResets` model + parse with tests.
- [ ] Read: `CodexAppServer` conversation with fake-script tests.
- [ ] Monitor: `UsageResetsMonitor` wired in `AppController`, with tests.
- [ ] Footer: projection + quiet badge in column 3, geometry tests, snapshot.
- [ ] Card: view + presenter + URL, snapshot, keyboard/VoiceOver labels.
- [ ] Docs: architecture row, README inventory, local design page synced, proposal removed.
- [ ] Gate green; snapshots compared.
