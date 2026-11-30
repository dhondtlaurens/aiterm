# Terminals follow AiTerm's look: dark background and text size, one switch

## Context

⌘+ / ⌘− / ⌘0 scale AiTerm's sidebar (×1, ×1.15, ×1.3), but its iTerm2 terminals stay at the profile's
size, so the two drift apart. Research (`docs/research/2026-11-30-iterm-font-follows-interface-size.md`)
proved a session-local font change scales a tab without touching the profile. iTerm2 then keeps the
grid and grows the window, which a re-frame fixes (the grid reflows). New tabs and splits don't
inherit the change. The profile's stored font is readable via the session's `original_guid`.

Decided in grilling:
- **Scope:** only AiTerm's sessions, in every window. Nothing else in iTerm2 changes, and iTerm2's own
  ⌘+ doesn't scale AiTerm.
- **One switch.** The existing "Use dark terminal background" switch becomes **"Match AiTerm's look"**:
  the dark background plus text that follows the sidebar size. Same place in Settings › Interface,
  **on by default**.
- **Base font:** the profile's stored font (`original_guid` → `PartialProfile.async_query`). An earlier
  iTerm2 ⌘+ on a tab is reset the first time AiTerm styles it. Switching the look off restores the
  tab's pre-AiTerm profile snapshot, as the background does today, then the profile's stored font. A
  tab enlarged with iTerm2's ⌘+ before AiTerm styled it comes back at the profile's size, not the
  enlarged one.

## Approach

The daemon's background match grows into a "look": background plus font scale, applied through the same
paths that reach every AiTerm session today. Those are `_set_up_created` (windows and tabs AiTerm makes),
`on_new_session` (⌘T in an AiTerm window), `capture_startup_window`, the toggle request, and the app
resending on every iTerm2 connect or attach. The wire method and the stored default key keep their
names. The request gains an optional `interfaceScale` number (default 1), so no goldens change and
nothing migrates. Only the default read flips to on.

Whenever the daemon changes a session's font, it puts each affected window back on the frame it had
before the change, so iTerm2's window growth never undoes the tiling. The capture, the font change and
the restore run as one step under the Service's `_placement_lock` (`service.py:95`, shared with
`WindowManager`). `window.setFrame` and `activate`, which also take that lock, therefore never land
between the capture and the restore, so a newer tile is never overwritten with an older frame. The
order is always the background lock first, then the placement lock. `_place` takes only the
placement lock, so the two can't deadlock.

A tab dragged into an AiTerm window becomes AiTerm's through window-tag inheritance, without a new
session. The reverse happens too: dragging an AiTerm tab into an unrelated window makes that window's
tabs AiTerm's without any of them moving (`sessions.py:32–38`). So `Service._after_snapshot` compares
ownership (task or project, before against after) for **every** session in the snapshot, not only the
moved ones. It only records each session that became owned, or stopped being owned, in a pending set
on `WindowManager`. It never
takes a lock there. A separate task, started once the tick has finished, takes the background lock
(then the placement lock) and applies the look, or the snapshot restore, to whatever is pending, using
the switch and scale current at that moment. A toggle or zoom that holds the background lock while its
`tick()` discovers the move therefore never waits on itself. The toggle's own pass already covers the
session, and the later pending pass is idempotent. That closes the same gap the background match has
today. A session that left AiTerm's windows is restored by that pass whether the look is on or off, since a
toggle turning it off restores only the sessions that are AiTerm's when it runs.

A zoom sends the look with the new scale beside its usual re-tile (`snapAll`), without waiting for it.
Each look holds the placement lock for its whole capture, change and restore, so a `setFrame` either
lands before it (and its frame is the one restored) or waits for it. Either way every window ends on the newest tile. iTerm2 resizes the window
before `async_set_profile_properties` returns, and an immediate `set_frame` holds (probed), so the
restore doesn't race iTerm2 either. Sizes are computed from the stored profile font
each time, rounded to one decimal, never from the current scaled size. If the profile has gone (query
empty), the daemon falls back to the font in the session's restore snapshot. The frames go back in a
`finally`, so a session closing mid-batch still leaves the windows already resized on their tiles.
Switching the look off restores the snapshot and then the profile's stored font. A daemon started
while the look was on (AiTerm relaunched with iTerm2 kept open) took the scaled session as its
snapshot. The background keeps that gap, as it did before this change.

## Files

**Daemon**
- `daemon/aitermd/iterm_port.py`, modify: `set_aiterm_background(session_ids, enabled)` →
  `set_aiterm_look(session_ids, enabled, scale)`.
- `daemon/aitermd/iterm_bridge.py`, modify: the look also sets `normal_font` / `non_ascii_font` to the
  stored profile font × scale. It captures each touched window's frame before and restores it after
  when it changed. Disable keeps the whole-snapshot restore.
- `daemon/aitermd/windows.py`, modify: hold `interface_scale` beside `match_iterm_background`. Read it
  from the request (`optional_param`, a number in a sane range, else bad params) and pass it on every
  existing call site (lines ~79, 164, 201, 306).
- `daemon/aitermd/service.py`, modify: hand `_placement_lock` to `WindowManager`. `_after_snapshot`
  records every session whose ownership changed, moved or not. They're applied in a separate task after the tick,
  never inline under the tick or the background lock.
- `daemon/tests/fake_iterm.py`, modify: record `look_requests` as `(ids, enabled, scale)`, with
  `background_requests` kept as their `(ids, enabled)` view for the existing tests.
- `daemon/tests/test_terminal_look.py` (new), `test_iterm_bridge.py`, and `test_service.py` (renamed calls): the
  scale reaches created windows, ⌘T tabs, startup and toggle; the frame is kept; the base comes from the
  stored profile; ×1 gives back the profile's size; off restores the snapshot. Also: a `window.setFrame`
  sent while a look is applying lands after its frame restore and stays. A tab moved into a scaled
  AiTerm window is scaled, and one moved out is restored. Dragging a tagged tab into a populated
  unrelated window scales that window's stationary tabs too. A move first seen by the toggle/zoom request's
  own `tick()` completes without hanging (with a timeout in the test), and polling continues.

**App**
- `app/Sources/AiTermCore/Interface/InterfaceSettings.swift`, modify: `matchItermBackground` reads an
  unset key as **true**. The key name stays.
- `app/Sources/AiTermCore/Daemon/DaemonClient.swift` + `DaemonCommands.swift`, modify:
  `InterfaceParams` gains `interfaceScale: Double`, and `setMatchItermBackground(_:scale:)`.
- `app/Sources/AiTerm/HelperLink.swift`, modify: `sendItermBackground` sends the current size's factor
  (`InterfaceSize.scale.factor`). `interfaceSizeChanged()` sends it on a new size while the look is on.
- `app/Sources/AiTerm/SidebarTiling.swift` (`setInterfaceSize`), modify: a `sizeChanged` closure, called
  with each new size, beside the usual re-tile. `AppController` wires it to `helper.interfaceSizeChanged()`.
- `app/Sources/AiTerm/Views/InterfaceSettingsPane.swift`, modify: copy only. Title "Match AiTerm's
  look", help "Terminal windows opened by AiTerm take the sidebar's dark background, and their text grows
  with the sidebar size. Your iTerm2 profiles stay unchanged." Also the Sidebar size group's help, to
  mention terminals. No layout change, so no design-system proposal is needed.
- Tests: `DaemonClientTests` (the existing `setMatchItermBackground(true)` call at line 164 is updated,
  and the encoded request carries `interfaceScale`), `InterfaceSettingsTests` (default on), `HelperLinkTests` / `RecordingDaemon` (scale sent on
  connect and size change, nothing while it's off), `ControllerRaceTests` (⌘+ through the tiling sends
  the scale; the toggle-only-on-change test flipped for the new default), `InterfacePreferencesTests`
  (default on), `SettingsToggleLayoutTests` (the new copy still fits).
- Settings snapshots (`scripts/snapshots.sh`) are redrawn for the new copy. The README picture is
  redrawn at release, as usual.

## Proof

- `scripts/test.sh` (daemon + app suites it picks) green. No wire golden changes: the reply stays `{}`.
- Live, with `scripts/run-dev.sh` against real iTerm2: open a task and a terminal window, ⌘+ twice →
  both terminals' text grows and both windows stay tiled beside the wider sidebar. ⌘T inside one opens
  at the scaled size. ⌘0 brings back the profile size, still tiled. Switch the look off → the background returns
  to what it was and the font to the profile's size. Another iTerm2 window not owned by AiTerm is untouched
  throughout.

## To-dos

- [x] Daemon: the look carries a scale. Port, bridge (stored-profile base, frame kept) and windows
      plumbing, fake + tests.
- [x] App: the real scale is sent on connect, toggle and zoom. Tests.
- [x] App: the switch defaults to on, and the Settings copy becomes "Match AiTerm's look". Snapshots read.
- [ ] Live proof as above, by the maintainer (agents don't run the app). The research file stays local:
      `docs/research/` is gitignored.
