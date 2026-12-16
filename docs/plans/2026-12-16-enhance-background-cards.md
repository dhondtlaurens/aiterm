# Make the background work timeline easier to read

## Goal

Make it clear what ran, when AiTerm waited for input and why some stretches of time look
short. Keep the compact status-ring card. The local design proposal “Reading the Timeline”
was approved on 16 Dec 2026 with choices 1A and 2A.

## Approach

### 1A. Name each kind of work

Read time from left to right. Keep the same top-to-bottom order across tasks, omitting empty
rows. Use the existing recorded events and the history builder's attribution of prompts and
decisions. A row label explains its meaning on hover.

| Row | What it shows |
| --- | --- |
| Your input | Your recorded prompts and decisions, as accent ticks. Exclude Operator prompts and withdrawn requests. |
| Waiting for you | Amber intervals for input requests and decisions, ending when the wait ends. A cancelled wait need not have an input tick. |
| Agents | Agent turns, subagents and other agent work. Retain the existing pauses for input and idle periods. |
| Helper tabs | When a helper tab was open, including review helpers. |
| Commands | Background shell commands without a known listening port. |
| Monitors | Background monitors without a known listening port. |
| Other tools | Remaining non-agent work, including unknown kinds, without a known listening port. |
| Servers | Non-agent runs with a known listening port. A later port report moves the entire run here once. |

Use the existing neutral work bars. Measure the longest visible label in the scaled help
face and leave Space.base before the shared plot. Keep the axis aligned with the bars.
Preserve minimum-width marks and joining of touching bars within a row. Retain the actual
times and names behind a joined bar so rounded positions never determine the time shown.
Count each distinct interval even when names repeat. A later label amendment still
describes the same interval.

### 2A. Explain shortened gaps and show the actual time range

Keep the current threshold. A quiet stretch must exceed 30 minutes between recorded
events or active work. A server or a wait alone can span a gap. Draw the muted dotted line
through the rows at the centre of each compressed interval. With positive time outside the
gaps, keep the existing limit of half the plot for all gaps together. When the entire
interval is quiet, use an uncompressed linear scale across the full width. This keeps a
lone server or wait aligned with both ends even after 30 minutes. Use the same projection
for marks, breaks and hover. Only count and mark gaps actually shortened. Show the matching
dotted sample and “4 quiet gaps shortened (over 30 min each)” with the actual count and
singular wording for one. With no compressed gaps, show “Hover over a row or bar for details”.

Use one fixed-height detail line for this key and for hover feedback. A row name shows its
definition, a bar shows its description and time range, and a tick shows its action and time.
For a joined bar give the first name and a count of the others, with the full bounded list
and individual times in help. For a gap show its actual duration and endpoints, for example
“8h 30m quiet” and “22:46–07:16”. Use the compressed band as the target, keeping adjacent
marks reachable and continuing server and wait bars inspectable. Keep times visible before
truncating long text. Restore the key on exit and clear stale details on scroll, data changes,
tab switches and dismissal. Hover never changes panel height or activates the source.

Track the visible plot in TaskTimelineView with a native view that accepts no clicks.
Use one activeAlways tracking area for entry, movement and exit while the panel is
nonactivating and iTerm2 has focus. Leave panel lifetime to the existing host. Resolve
each pointer location against the drawn geometry in scrolled coordinates. Check labels,
then visible marks, then compressed bands, clearing the detail elsewhere. A minimum-width
tick wins over an adjacent band. The space above and below a crossing bar within its row
still targets the gap. Pass clicks, wheel events and tooltips through to the existing views.

Derive the Timeline header, axis labels, gaps, bars and hover times from the same clock
reading and displayed interval. Include quiet time in elapsed time. Show “now” only while a
span is open. Otherwise freeze at the last recorded event, even when it coincides with the
current time. Show the day on both ends across midnight and disambiguate older dates. Use
the card's short duration format, including “<1m elapsed” for a brief interval. From Tue
22:26 to Wed 14:11 the header reads “15h 45m elapsed” even at 14:33. Honour the retained
history boundary and the fixed snapshot clock.

Allow one whole row per visible lane, one for the axis and one for the detail line. Keep
the existing single-line empty state without the chart or elapsed label. Keep the detail
line in view while the chart scrolls in a short viewport, leaving at least one scrollable
row even at the two-row minimum. Preserve the fixed tab positions, twelve-row cap, click
routing, native panel lifetime and the source row's VoiceOver history. Use existing Palette
and Metrics values. Keep Now, History, terminal and signal cards unchanged. No changes to
recording, the daemon, saved data, status, Operator behaviour or Signal contracts.

## Files

Modify the following files.

- `app/Sources/AiTermCore/History/TaskLanes.swift` for lane order, classification, interval
  metadata and projection of the existing time scale.
- `app/Sources/AiTerm/Views/TaskTimelineView.swift` for scaled labels, aligned bars and
  breaks, axis dates, the native tracking view, hit testing and the detail line.
- `app/Sources/AiTerm/Views/BackgroundCard.swift` for the Timeline clock and header,
  whole-row sizing and scrolling with visible details.
- `app/Tests/AiTermCoreTests/TaskLanesTests.swift` for event mapping, time ranges, gaps
  and merging. In the same directory update `TaskHistoryFileTests.swift` and
  `TaskHistoryRecorderTests.swift` with the lane split so their trimmed-history and late
  Operator attribution checks target Your input.
- `app/Tests/AiTermTests/BackgroundCardTests.swift` for copy, time formatting,
  grouped help and sizing. `app/Tests/AiTermTests/BackgroundCardPresentationTests.swift`
  for hover, scrolling, updates and tab stability in the hosted panel.
- `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift` for synthetic examples.
- `app/Sources/AiTermUI/README.md` and `docs/design/design-system.html` for the shipped
  behaviour and local examples. Remove only this proposal after implementation.

## Proof

- Start with failing regressions for all eight rows, their sparse subsets, simultaneous
  waits and actions, Operator prompts, cancellation, late labels and ports, idle and resumed
  runs, and helper tabs. Check replay and trimmed histories. Test touching, overlapping and
  very short spans with repeated names and a final tick at the right edge.
- Check no gap at 30 minutes, one just beyond it, many narrow gaps, and overnight waits or
  servers that continue across them. Cover a clock tick crossing the threshold without new
  events. Assert exact gap counts, endpoints, duration and positions. Check the overnight
  example, ongoing work, a completed span ending at the clock, empty and sub-minute charts.
- Start recording with just a server or an immediate wait. Advance through 30 minutes to
  two hours with no new events. Assert full-width bars and no false gap key. Cover multiple
  quiet intervals separated only by moments and the transition to a mixed chart.
- In the hidden hosted panel inspect activeAlways and movement tracking, then deliver
  synthetic events directly to the native handlers. Confirm a known label first, then
  test marks, gap edges, a crossing bar, blank space and exit. Exercise real clip-view
  scrolling and tab changes. Keep the user's cursor untouched. These tests cover the
  handlers and tracking configuration, leaving OS event delivery unverified. Check details
  while scrolling, on live completion and on reopening. Verify stable tab targets, scroll
  routing, no accidental activation, and a panel with room for just two rows. Exercise all
  three interface sizes, narrow labels, long descriptions and preserved row accessibility.
- Compare base and branch renders from `scripts/snapshots.sh` at standard and extra large
  sizes for live, completed overnight, dense, sparse and empty timelines. Include narrow
  cards and check Now and History for regressions. Use synthetic data only.
- Run the focused Swift suites through `scripts/test.sh swift`, then `scripts/test.sh`.
  Leave Signal goldens intact. Verify the local design page after syncing it.

## To-dos

- [ ] Show the ordered, named rows and test classification, attribution and late updates.
- [ ] Align the elapsed label with the time axis and prove live and completed examples.
- [ ] Add the gap key and hover details with accurate times for single and joined marks.
- [ ] Keep details visible in short cards and verify panel behaviour at each sidebar size.
- [ ] Compare renders, sync the local references, retire the proposal and run the gate.
