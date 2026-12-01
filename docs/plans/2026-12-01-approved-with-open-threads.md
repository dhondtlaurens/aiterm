# Orange approval check while review threads remain open

## Goal

Show the existing approval corner check in the app's usual orange when a merge request is approved
but still has unresolved review threads. Keep the green check once every thread is resolved, including
an approved request with no threads. Apply the same rule to GitLab and GitHub.

## Approach

Reuse `Palette.amber`, which already supplies the app's orange, and the existing check glyph,
corner size, position and background ring. Add a domain-independent attention variant to
`SettledMark`; do not recolour its existing finished variant, which also serves done Jira tickets
and finished tasks. `TaskRowBadges` selects the orange check for an approved, unmerged request
with threads remaining, and the existing green finished check when all threads are resolved.

Approval continues to mean any current approval, as it does today. Merged wins over approval and
retains joined branches without a corner check or thread count. Unknown or unapproved review state
has no approval check. Keep thread counts, links, VoiceOver words, brand-colour settings and shared
GitLab badge composition. An orange check raises the existing “Approved” hover chip, just like a
green check; the adjacent count still explains how many threads remain.

The existing row projection already receives approval and thread resolution together. No host reads,
Core models, persistence, Signal contracts or update scripts change. Keep the existing dark-only,
surface-aware treatment: the orange survives neutral selection, while accent-ground marks follow
the primitive's existing white-disc rule.

The user approved this scope and explicitly waived the design-page proposal because this is a small
change. Do not prepare or publish a proposal. Sync the local shipped design reference after the
Swift changes; no shared-artifact publication is required.

## Files

All paths below are modified unless marked create.

- `app/Sources/AiTermUI/SettledMark.swift` — add the reusable orange-check variant with the existing
  check geometry and surface rules; document its meaning without host-specific domain types.
- `app/Sources/AiTerm/SidebarRowValues.swift` — select orange or green for approval, retain merged
  precedence, and update the badge descriptions.
- `app/Sources/AiTerm/Views/QuietBadgeLine.swift` — update the corner documentation; existing generic
  forwarding and shared-mark composition should need no behaviour changes.
- `app/Sources/AiTermUI/Badge.swift` and `app/Sources/AiTermUI/Metrics.swift` — update documentation
  for the orange corner; preserve the public badge interface and all measurements.
- `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` — update the existing approved-with-2/5
  fixture's description; keep its inputs so the same scene shows the change.
- `app/Tests/AiTermTests/ReviewThreadsBadgeTests.swift` — replace the old approved/open/no-check
  expectation, cover both hosts and hidden request numbers, and retain green/merged/unknown cases.
- `app/Tests/AiTermTests/ReviewTicketFieldTests.swift` — verify the orange check and hover on shared
  GitLab marks with issue/request number settings and narrow-fit behaviour preserved.
- `app/Tests/AiTermUITests/SettledMarkTests.swift` — prove the new variant renders the existing orange
  with a white check, and follows selection/accent surface rules without changing finished or paused.
- `app/Tests/AiTermUITests/BadgeTests.swift` — include the orange corner in unchanged chip geometry
  checks at every interface scale, including icon-only badges.
- `app/Sources/AiTermUI/README.md` and `docs/design/ui-patterns.md` — document the approval colour rule
  and the new primitive variant.
- `docs/design/design-system.html` — sync only the affected shipped component examples/descriptions
  to Swift; do not change unrelated examples, tokens or proposals.
- `docs/plans/2026-12-01-approved-with-open-threads.md` — create: this approved plan.

## Proof

- Tests first: approved with 2/5 resolved produces an orange corner and “Approved” hover, while the
  count, URL and spoken approval/count words remain intact. Cover an approved request with no
  resolved threads as well as a partially resolved request, on both hosts and without its number.
- Preserve green for approved/all-resolved and approved/no-threads, no check for unapproved/unknown,
  and merged precedence even when approved with old unresolved counts. Done Jira tickets stay green.
- Shared GitLab marks show exactly one orange corner and one Approved hover owner under all four
  issue/request number settings. Existing action destinations and dropping the request at narrow
  widths remain unchanged.
- Render the orange disc/check on resting, hovered and selected surfaces and its existing accent
  treatment. Verify badge size is unchanged at all three scales with labelled and icon-only badges;
  the corner's colour is independent of the host mark's brand/label ink setting.
- Run focused suites through `scripts/test.sh swift -- --filter` for ReviewThreadsBadgeTests,
  ReviewTicketFieldTests, SettledMarkTests and BadgeTests. Run the normal `scripts/test.sh` gate
  before each commit; start long runs in the background and wait for their own completion.
- Capture `scripts/snapshots.sh build/snapshots-before` before product edits and
  `scripts/snapshots.sh build/snapshots-after` afterwards. Read and compare the PNGs, especially the
  existing review-thread rows, unchanged green checks and merged badges. Do not launch the live app.

## Plan challenge

Claude · claude-opus-5-5 · high reviewed this plan read-only in one round and reported no findings.
The reviewer checked the projection, corner forwarding, shared GitLab mark, surface rules, affected
files and existing test expectations. No findings remain open. Actual orange-check legibility and
rendering remain for the implementation's planned tests and snapshot comparison; no product tests
or snapshots were run during planning.

## To-dos

- [x] Capture the baseline; test first and wire the orange check end to end using the existing
      approval/thread facts and generic corner forwarding. Keep green, merged and Jira behaviour intact.
- [x] Complete shared-mark, host, surface and sizing regression coverage; compare before/after
      snapshots and update the existing fixture descriptions.
- [x] Sync the affected Swift spec, app pattern and local shipped design reference, then run the gate.

## Implementation proof

- The new projection/shared-mark tests failed against the original code specifically for the missing
  approval corner and Approved hover; the existing count, link and spoken-word assertions passed.
- The focused filter passed 68 tests, including the four planned suites and existing badge suites
  matched by the filter.
- `scripts/test.sh` passed the affected gate: 137 UI tests, 1,505 app tests (one labelled known issue),
  and two isolated snapshot tests. No daemon or live-boundary run was needed.
- Both snapshot commands completed successfully. Read the before/after review-thread and shared
  GitLab/Jira images. Of 131 captures, only `sidebar-review-threads.png` changed: its RGB difference
  is confined to the new orange corner at pixel bounds (164, 176)–(183, 195). Green checks, merged
  glyphs, thread counts and row geometry are unchanged; the orange check is legible at its existing size.
- Synced the local HTML's affected examples/descriptions, retained its Proposals tab and made no
  proposal or artifact publication.

## Implementation challenge

Claude · claude-opus-5-5 · high reviewed the finished change read-only in one round. No behavioural
findings; two Minor wording findings were fixed: the primitive spec now says every kind follows the
accent rule, and the projection comment directly states orange while threads remain open, green
once all are resolved. No findings remain open. The post-review fixes change wording only, so the
existing visual proof still applies. The post-review `scripts/test.sh` affected gate passed again:
1,644 tests, with the same single labelled known issue.
