# Usage resets: the count's click opens the card

## Goal
In 3.2.1 a click on the Codex row's `3 resets` still opened nothing. Make it open the card, above its row, in the
release build. Follows `2026-12-02-resets-card-fixes.md`.

## Approach (what debugging found)
- **Cause, from the live app's log** (an instrumented dev build the owner ran): every click arrived, but the footer
  found no row to anchor the card to. It looked the row up through an `NSView` behind it, kept weakly by vendor, and in
  the release build that view was never there to find. The debug test build found it, so the tests passed; and the
  hosted test window, a plain titled one, shifted the sidebar's layout by the titlebar band.
- **Fix:** the footer measures each vendor row with `onGeometryChange` in SwiftUI's global space — in the app's
  full-size-content window, the window's content — and hands that frame with the sidebar's window
  (`SidebarTiling.sidebarWindow`) to the presenter, which converts it to the screen. No native anchor view remains.
  A click before the row is measured, or with no sidebar window, is logged (`Log.ui`) instead of silently dropped.
- The card closes when the footer measures its row anywhere else (the sidebar dragged, ⌘+ or ⌘−, with the window
  resized or held at the screen's edge), since the bounds a press is tested against have moved.

## Files
- modify `app/Sources/AiTerm/Views/SidebarFooter.swift` — row frames by vendor; the count hands its row's frame on.
- modify `app/Sources/AiTerm/Views/SidebarView.swift` — the footer host opens the card in the tiling's sidebar window.
- modify `app/Sources/AiTerm/Views/UsageResetsCard.swift` — the presenter takes a frame and a window; the anchor view
  and its weak registry are gone; it closes when the footer reports its row moved.
- create `app/Tests/AiTermTests/UsageResetsClickTests.swift`; modify `UsageResetsCardPresenterTests.swift`.

## Proof
- `UsageResetsClickTests`: a click on the count in the real `SidebarView`, in a window with the app's own style mask,
  sidebar key or not, Codex reporting or not, opens the card above the row.
- `UsageResetsCardPresenterTests`: the existing open, close and dismissal cases on the new entry point; the window
  the open card's row moving closes it, another vendor's does not.
- Live: the dev build's log showed each click opening the card above its row; the owner confirmed it works.
- Gate; full suite before merge.

## To-dos
- [x] Find the cause in the live app; fix; tests.
- [x] Review rounds 1 and 2 (dismissal when the row moves, plan scope) fixed.
- [x] Gate, commit, merge, release.
