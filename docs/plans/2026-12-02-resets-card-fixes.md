# Usage resets: a card that opens, a count that reads as a badge

## Goal
After 3.2.0 the owner found the reset card does not open, and the count reads as plain words, not a badge. Fix the
card; draw the count as a badge; show `0 resets` too, washed out, so the Codex row keeps one shape.
Follows `2026-12-01-usage-resets.md`.

## Approach (what was decided)
- **Card (bug).** The hosting controller sized the child panel and AppKit kept its top edge, so the card grew down
  over the row and off the screen. The presenter now sizes the panel itself: `sizeThatFits` at the row's width, its
  foot `Space.tight` above the row, kept on the screen; a content change resizes it upward from that foot.
- **Round-2 proposal, picked 1A 2A 3C (2 Dec 2026, local Proposals tab, now removed):**
  - 1A: the count is a boxed `Badge` (its wash at rest).
  - 2A: a vendor that says it holds none shows `0 resets`, the same badge at `Opacity.disabled`, still opening the card
    ("No resets available" and the usage-page button). A vendor that cannot say draws nothing.
  - 3C: Codex's missing `5h` stays a gap.

## Files
- modify `app/Sources/AiTerm/Views/UsageResetsCard.swift` — the presenter sizes and places the panel.
- modify `app/Sources/AiTermCore/Sidebar/SidebarModel.swift` — a known zero is a summary (`0 resets`, "No resets
  available", "No Codex usage resets").
- modify `app/Sources/AiTerm/Views/SidebarFooter.swift` — boxed badge, washed at zero; doc comment.
- modify `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` — `sidebar-footer-no-resets.png`.
- modify `app/Sources/AiTermUI/README.md`, `docs/design/design-system.html` (local) — synced; proposal removed.

## Proof
- `UsageResetsCardPresenterTests`: once laid out, the panel's foot is `Space.tight` above the row, on its leading
  edge, at its full height (failed before the fix: 0 × 1 pt, then grown downward).
- `UsageResetsTests`: zero left is `0 resets` with its note and spoken words; all listed expired is `0 resets`.
- Snapshots: `sidebar-footer-resets.png` (boxed), `sidebar-footer-no-resets.png` (washed); the rest unchanged.
- Gate; full suite before merge. Live check for the maintainer: click `3 resets` in the dev build.

## To-dos
- [x] Card placement fix with test.
- [x] Boxed badge; `0 resets` washed; tests and snapshots.
- [x] Docs synced; proposal removed.
- [x] Gate, review (one Minor, fixed), commit.

