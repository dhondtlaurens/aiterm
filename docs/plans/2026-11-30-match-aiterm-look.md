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
  iTerm2 ⌘+ on a tab is reset the first time AiTerm styles it. Switching the look off still restores
  the tab's whole pre-AiTerm profile snapshot, as the background does today, which undoes both at once.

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
today. A zoom then becomes: resize the
sidebar, **await** the look request with the new scale, then re-tile (`snapAll`). That order keeps the
daemon's frame restore from overwriting the new tile. Sizes are computed from the stored profile font
each time, rounded to one decimal, never from the current scaled size. If the profile has gone (query
empty), the daemon falls back to the font in the session's restore snapshot.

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
- `daemon/tests/fake_iterm.py`, modify: record `(ids, enabled, scale)` and keep a font and frame per
  session, so tests can assert the frame survives.
- `daemon/tests/test_service.py`, `test_startup_background.py`, `test_iterm_bridge.py`, modify/add: the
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
  (`InterfaceSize.scale.factor`). Expose an awaitable `sendTerminalLook()` for size changes.
- `app/Sources/AiTerm/SidebarTiling.swift` (`setInterfaceSize`), modify: after resizing the sidebar,
  await the look send (when the switch is on and a daemon is attached), then `sidebarFrameChanged()`.
  Wire the dependency through `AppController`.
- `app/Sources/AiTerm/Views/InterfaceSettingsPane.swift`, modify: copy only. Title "Match AiTerm's
  look", help "Terminal windows opened by AiTerm take the sidebar's dark background, and their text grows
  with the sidebar size. Your iTerm2 profiles stay unchanged." Also the Sidebar size group's help, to
  mention terminals. No layout change, so no design-system proposal is needed.
- Tests: `DaemonClientTests` (the existing `setMatchItermBackground(true)` call at line 164 is updated,
  and the encoded request carries `interfaceScale`), `InterfaceSettingsTests` (default on), `HelperLinkTests` / `RecordingDaemon` (scale sent on
  connect, toggle and size change), a `SidebarTiling` or `ControllerRaceTests` case (the look reply comes
  before the re-tile), `SettingsToggleLayoutTests` (the new copy still fits).
- Settings snapshots (`scripts/snapshots.sh`) are redrawn for the new copy. The README picture is
  redrawn at release, as usual.

## Proof

- `scripts/test.sh` (daemon + app suites it picks) green. No wire golden changes: the reply stays `{}`.
- Live, with `scripts/run-dev.sh` against real iTerm2: open a task and a terminal window, ⌘+ twice →
  both terminals' text grows and both windows stay tiled beside the wider sidebar. ⌘T inside one opens
  at the scaled size. ⌘0 brings back the profile size, still tiled. Switch the look off → background and
  font return to what they were before. Another iTerm2 window not owned by AiTerm is untouched
  throughout.

## To-dos

- [ ] Daemon: the look carries a scale. Port, bridge (stored-profile base, frame kept) and windows
      plumbing, fake + tests. App still sends scale 1, so nothing visible changes yet.
- [ ] App: send the real scale on connect and toggle. Zoom awaits the look before re-tiling. Tests.
- [ ] App: the switch defaults to on, and the Settings copy becomes "Match AiTerm's look". Layout test and
      snapshots.
- [ ] Live proof as above. The research file is adopted (note: `docs/research/` is gitignored, so adding
      it needs `git add -f`, or leave it local).
