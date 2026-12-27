# AiTerm UI

The design system is Swift. `Palette.swift` and `Metrics.swift` define its values; this file defines
the rules for using them. [The HTML reference](../../../docs/design/design-system.html) mirrors the
code for humans. [App patterns](../../../docs/design/ui-patterns.md) describe feature composition.

## Boundaries and reuse

`AiTermUI` imports neither `AiTermCore` nor `AiTerm`. Its primitives use standard names and carry no
AiTerm domain types in their signatures. Product patterns live in `AiTerm/Views`, where both Core
and UI are available. App-shell composition stays there even if reused: form anatomy and snapshot
switches are product decisions, not primitives.

Before adding a control, use the first suitable option:

1. Add a variant/content case to an existing primitive.
2. Arrange existing primitives into an app pattern.
3. Add a primitive only for a reusable, domain-independent part. Declare its variant/state matrix,
   add it to this inventory and test it in `AiTermUITests`. Public structs need an explicit public
   initializer; Swift's memberwise initializer is internal.

## Colour

Every colour comes from `Palette`. Views never write literal colours or derive a token using
`.opacity(...)`: name the derived colour in `Palette`, even for one caller. `Brand.wash` is the one
shared vendor derivation, and `GlassMaterial` the one material: the panes on a stack are smoked, milky or clear glass, whose face,
rim, walls and shine are shares of tokens, kept there together because they only mean something together. Use `onAccent`/the surface's ink for accent content, `markPaper`/`markInk`
for vendor artwork (`itermPrompt`/`itermCursor` for the shell mark's iTerm2 prompt), and `Icon` for marks. GitHub is white on dark ground and tinted `markInk` on
its `markPaper` integration disc. Vendor colours identify vendors, not general status or controls. The sidebar's badge line inks its
marks with its words (`Badge(markInk: .label)`), so a row's colour is its status, unless Settings ›
Interface › Sidebar badges turns Brand colours on (`BadgeDetails.markInk`); avatars, the provider
tile and pickers keep the brand's.

Distinctly written Palette tokens must resolve differently, in the dark appearance or under Increase
Contrast. When roles deliberately share a value, declare an alias (`statusLine = idleRing`).
`PaletteDistinctionTests` checks the source aliases and rendered colours, including washes against
their grounds. Add derived tokens to its manifest.

The greys are literal: grounds rise from `sidebarFooter` (the sidebar's telemetry), `field`,
`sidebar` (the window), `surface` (the form), `surfaceRaised` (cards), `menu` (popovers) and `button`
to `controlActive`; fields are darker than their ground, buttons lighter. Inks are `text`, `muted` and `tertiary`; hairlines are the soft
`border` (separators, card edges) and the firm `borderStrong` (a field's outline, a popover's edge).
Inks and hairlines take a stronger value of their own under Increase Contrast; grounds do not.

A component reads `@Environment(\.surface)` for the ground beneath it, rather than taking a
`selected` flag to derive colours. `Surface.sidebar`, `.hover`, `.hoverOnCard`, `.washed`,
`.washedHover`, `.selected`, `.selectedOnCard`, `.accent`, `.sheet`, `.header` (a pane's header), `.raised` (a card on a pane) and `.menu` (a popover's ground) supply ink, secondary and tertiary ink, badge washes and
occluding background. The container drawing the ground declares it: `RowPill`, `menuRowHighlight` or
`PushButtonStyle`'s primary. The label does not repeat the selection decision.
Selection is neutral: a selected row lifts its title to white and keeps every mark's colour; only the
accent (a primary button) turns its content white. Tabs and steps are neutral too: the selected tab is
its label in `text` over an underline in `text`, the current step a `text` disc. A dropdown's highlighted row is
a neutral wash on the popup's resting ground.

AiTerm is dark-only. AppKit/SwiftUI hosts, forms and alerts inherit the same dark appearance.

## Measurements

Every height, width, radius, spacing and text size comes from `Metrics`: `Space`, `Radius`, `Size`,
`Typography`, `Pane`, `Opacity` and `Motion`. Zero is allowed directly. System text styles and AppKit control
sizes supply the native scales, the radii AppKit's one step rounder; Space supplies the house rhythm. Equal
numbers across measurement roles are fine: their names let those roles change independently.

Controls that stand on one line are one height and one corner, whatever kind they are: a field, `Select`,
segmented track, search or push button is `Size.control` high at `Radius.control`; a small push button is
`Size.menuRow` high. `Radius.chip` is for what sits inside a control, a segment in its track included,
`Radius.group` for a box (a card, a Settings group) and `Radius.panel` for what floats.
`ControlScaleTests` measures both on what is drawn.

`Pane` is the frame beside the sidebar: one column of at most `column` (880), centred, on whose edges the header, the cards
and the footer all stand; in a window with no room for it, `Space.margin` from either side. The header is `header` (156)
high and grows only for a line that wraps; its rule cuts the lowest sheet of the `stack` (232) at its end, which a form of more
than three steps draws at `stackSmall` (132) in a pane under `stackBeside` (776). From `columns` (961) what
follows from the step stands beside its cards, `beside` (276) wide; below that under them. A sentence runs at most `line` (640) across. A label's column is `label` (168)
wide, and a form column under `labelsBeside` (640) puts its labels above.

What a form asks stands on cards (`FormCard`), `Space.margin` under the header and `Space.block` apart, and space parts what
is on one: `Space.block` between single rows, `Space.gap` in a group that says one thing together, whose labels recede to
`muted`. One question stands off a card: what a failure's fix needs to know, in the footer between its notice and the buttons
(New Task's `IdentityFields`). A `Hairline` stands only under a group's heading, between a description and the query written from it, and between
the rows of a list.

An explanation stands under its control, as wide as the control, never in the label's column: `HelpText` is 12 pt
(`Typography.caption`) in a form, set by its frame through `helpStyle`, and 11 (`Typography.help`) elsewhere.

The monospaced face (`mono`, `monoCode`, `promptMono`, `monoChip`) is for code alone: branch names,
commands, hashes, paths, tool calls and their JSON, check output, the prompt editor and a hex value.
Words, counts, times, keys and keycaps are the system face; where digits change or line up, give the
style `.tabular` (`Typography.chip.tabular`), which sets tabular figures.

Text is drawn at the weight it is designed at. macOS thickens light text on a dark ground; the app turns that off for
itself as it starts (`Appearance.drawTextUnthickened`), so a drawing in a browser with `-webkit-font-smoothing:
antialiased` and the app show the same weight. `mono`, `monoCode` and `promptMono` are also set about
0.2 pt tighter than their own advance (`TypeStyle.tracking`): `.font(_:)` applies it with the style, and `nsFont` carries it in
the font for a field or an editor. A few lines in an editor stand 16 pt apart, a prompt that fills its step 20.

`Opacity.disabled` is the shared disabled fade. Apply it to the part actually disabled: a rejected
segment or tab, or the Oracle's Agent/Model/Reasoning fields while it is off (not its labels/help).

`Pane.queryEditor` (52 pt) is a signal trigger's description and query editors; a prompt that is
the one field of its step takes the height its form has left (`PromptField`).

The Operator's status line draws from three tokens. `Palette.statusLine` (an alias of `idleRing`) is its ink at
rest; an exchange inks its stretch `text`, a question `amber`. `Size.statusStop` (5 pt) is the filled stop on a
folded project's heading, and how far the line stops from that stop's centre (it stops `Space.base` from a mark's).
Its dots are `Space.hairline` on and `Space.tight` off, scaled with the row; `Motion.march` (24 pt/s) is how fast
they march during an exchange, and `Motion.pulse` (1 s) how long a wake marches up its stretch, once.
`Motion.beckon` (2 s) is one glow of a ring that waits on you (`StatusMark`).

If no token fits, add a documented member explaining its role and mention it in the change summary.
Do not choose an arbitrary nearby number. Truly local geometry may be a documented private static
constant describing what that component measures and why no token fits. When another file needs
the same measurement for the same reason, promote it to Metrics. Kerning and one-element optical
shadows (including their black/blur/offset/opacity) remain local optical corrections.

`DesignRulesTests` enforces the target boundary and rejects raw colours, derived Palette opacity,
raw system font sizes and numeric padding/spacing/radius/offset/frame values in UI and app views.
The snapshot renderer is exempt; other narrowly documented exceptions remain explicit in the test.

## Scaling

Metrics values are ×1. `InterfaceScale` offers standard ×1, large ×1.15 and extra large ×1.3.
Only the sidebar scales; the pane window stands at standard because native controls retain Apple's
sizes. Settings' `InterfaceSize` maps to this UI environment.

- `View.font(TypeStyle)` reads the environment and scales text without rounding.
- Read owned `Space`/`Radius`/`Size` values through `@Environment(\.interfaceScale) var scale`, then
  `scale(Space.base)`. Geometry rounds to whole points; standard is identity.
- A `size:` argument already means screen points. The caller scales its token; the callee does not
  scale that argument again. Components scale their own token reads.
- `PushButtonStyle` scales its own height, radius and padding, so the sidebar's empty state reads
  `.push(.secondary)` like any form does.
- Borders, hairlines, outline rings and focus rings do not scale. A mark's proportional ring stroke
  scales with its diameter. `Select` is house chrome over an unscaled native pop-up, and switches
  and checkboxes are AppKit's own, so forms stay at standard scale.
- A form-only primitive moved to the sidebar must first scale its own tokens.

Round status marks are rings, never discs: `RingGeometry` supplies the stroke, 15% of their size,
and the half-stroke inset that keeps a trimmed or centred stroke inside the box (`strokeBorder`
insets by itself). `StatusMark`, `UsageRing` and `ToneRing` all read it.
`StatusMark` draws idle, working arc/track, amber input, done and an eight-dash ring rotating once per six
seconds, for background work and for a driven task waiting on a turn, the Operator or a person. Accent-ground marks use the surface's accent ink; marks on a selected
row keep their own colours. On a sidebar row (task, terminal, the Operator's workload) the two rings that wait on
you, needs input and done, glow (`StatusMark.beckons`): a blur of their own ink, `RingGeometry.glowRadius` wide,
swelling and fading once per `Motion.beckon`, every glow in step on Core Animation's clock. Count chips, cards and
forms keep the plain ring. Snapshots pose the glow at its peak. Reduce Motion
keeps the shapes and removes rotation and the glow.

## Interaction and accessibility

Specify default, hover, pressed, disabled, focus and selected states together. If a target does not
exist, omit its control rather than disabling it. Use native semantics and meaningful accessibility
labels/actions; an icon-only count needs words. Plain Return belongs to the focused field/list (a
one-field form's field presses its primary); ⌘Return invokes a form's primary action and
Escape closes an open popup first. Cancel stands at a footer's leading edge, the primary at its trailing one.
[Keyboard rules](../../../docs/keyboard.md) cover the product wiring.

The sidebar stands on one grid. Everything starts `Space.inset` + `Space.base` from its edge: headings, a project's
chevron, the footer's headings. Marks stand in one column, a row's avatars, a project's mark and the footer's, and words
start at one edge after it: titles, project names, readings. Space alone says what belongs together (`RowDistance`):
`Space.tight` within a group, `Space.section` before the next one or a divider, `Space.part` before a section after rows,
`Space.block` between two section headings with nothing between them. The projection gives each row its distance, which is
the row's own room above what it draws. Headings step down in ink: a section's `muted` and semibold, a divider's name
`tertiary` and regular; a project's chevron and "+" wait in `tertiary` and take the text's ink under the pointer.
Weight means waiting: only a row that needs your input, or is done and unseen, sets its title in `Typography.bodyWaiting`,
and only those two keep a box round their count.

The sidebar keeps an empty titlebar band in `Palette.sidebar` at AppKit's native titlebar height,
independent of sidebar zoom. Clip scrolling content below it so pills/marks cannot reach the
traffic-light controls. Focus/selection and surface declaration must work while the app is inactive.
Its list takes the small sidebar row size, whatever macOS's Sidebar icon size says, because that sets the least height of
a row, and always uses the overlay scroller, whatever macOS's Show scroll bars says, so rows keep the
sidebar's full width; a form, a list and the prompt editor beside the sidebar use it too.

## Primitive inventory

| Type | Responsibility |
| --- | --- |
| `Badge` | Boxed, recessed (boxed, its label in the surface's `secondaryInk`), quiet or faint (quiet, its label in the surface's `tertiaryInk`) chip with a leading icon, diff, suffix, action/menu and accessibility label. The icon supports an optional tint and brand or label ink. In place of the icon, a caller's mark view drawn in the icon's square: a state no `IconSource` draws, such as an SSH connection's; it offers no baseline, so a badge's baseline is its words' whatever the mark is. A suffix draws its icon and optional text in the label ink. A merged request ends in joined branches. An approved request wears an orange corner check while threads remain open, green once all are resolved; a done ticket stays green. The check at `Size.cornerBadge` is ringed in the surface’s `occludingBackground`. The badge raises its state word on hover, centred on it or, for a mark-led badge near a row's end, ending at its trailing edge, or near its start, starting at its leading edge; a mark-led badge in a row that clips past its pill lays it on its own line instead (`HoverChipPlacement.onLine`), over its wash, inside a `drawingLaidHoverChips()` container; either capped by `hoverChipMaxWidth`. A debug build's `badgeHoverSeeded` draws it hovered for snapshots and tests. |
| `SettledMark` | A filled disc marks a settled state. A ring marks a state that can still move. The finished disc is green with a white check stroked at one sixth of the disc’s diameter; attention uses the same check in `amber` for a checked state still needing action. The paused disc uses `idleRing` with two bars cut out in the surface’s occluding background. On the accent every kind uses an `onAccent` disc with the glyph in the ground colour. Drawn at the caller’s size for a badge corner, a row’s trailing mark or a count chip. Decorative at every size. |
| `HoverChip` | A one-line chip shown immediately over a hovered badge or Usage reading. `raisingHoverChip(_:shown:alignment:)` centers it on its target, ends it at the target's trailing edge (`.trailing`) or starts it at the leading edge (`.leading`), with its foot `Space.hairline` above. `layingHoverChip(_:shown:leadingOutset:)` lays it on the target's own line instead, centred on its height and starting `leadingOutset` before it, for a target whose list row clips past its pill (a project heading's failed tunnel); the nearest `drawingLaidHoverChips()` container draws it over all its content. `maxWidth` cuts its words at the tail past a cap. It takes no clicks. Uses `Size.chip`, `Typography.help` and `text` on `menu` inside `borderStrong`. |
| `Icon` / `IconSource` | SF Symbol, joined-branches glyph, branded glyph or full-colour artwork with a fallback. Caller supplies size. |
| `FormCard`, `FormCards`, `FormCardHeading`, `HeadedField` | A form's rows on a raised card, single or `grouped`; several cards under each other; what a group is for, a title over a line and what else there is to say of it, over a rule, with the group’s switch at its right end; a field that wants the card's whole width under its own label, with its button at the end of the label's line. A card's bare ground passes a click to the form, which closes an open list. |
| `FormRow`, `FormLabels` | The one labelled row of every form, on a `FormCard`: the label at the left, centred on the control’s first line, alone in its column; at the right the control with its explanation, and a button for the control beside it. In a narrow column (`formLabels`) the label goes above. |
| `HelpText` | String or composed Text in surface-aware secondary or warning ink, in the form’s `helpStyle`; paragraph or inline sizing. |
| `Input` | Native plain/secure text field in shared chrome; optional caret-at-end on focus, optional keyboard as it appears, optional `onFocus` and command-key delegation, monospaced option. |
| `SearchField` | Native single-line field that delegates navigation to an open popup first. |
| `Select` | `fieldBox` chrome over a borderless native pop-up: AppKit keeps the menu, click and keyboard, the house draws the title and chevrons. Fills its column, or fits its widest title when left to itself. Optional per-value tooltip and selectable predicate, with disabled items retained in the menu; monospaced option. It does not dim itself: whoever disables it fades it. |
| `SegmentedControl` | A choice among a few values: Sidebar size, reasoning, branch, and New Signal's source, query mode, event and Then. Neutral selected fill, house focus ring, selectable predicate, per-segment tooltip, labels inked for their ground. Not for tabs. |
| `TabBar` | Settings’ underline tabs on the rule of its header, `Pane.rail` high: selected/unselected/rejected per its matrix, one focusable control answering ← →, the focus ring only for keyboard focus, `.isSelected` trait; the command-number keys are the pane's (`TabShortcuts`). |
| `Kbd` | Shortcut keycaps using the current surface's ink/wash. |
| `PushButtonStyle` | The house push button, `.push(.primary)` (accent, declares `.surface(.accent)`) or `.push(.secondary)` (`button` ground, `border` edge); field-shaped, pressed/disabled/focus per its matrix; a native `Button` underneath. Under `.controlSize(.small)` it is `Size.menuRow` tall with a `caption` label, for an action beside a field's label. |
| `SidebarHeading` | Sentence-case section heading: `Typography.section` in `Palette.muted`, words as given; `quiet`, a name on a rule, `Typography.help` in `Palette.tertiary`. |
| `SymbolMark` | SF Symbol on the standard paper/ink disc. |
| `Hairline` | Shared unscaled border/separator, `Hairline.thickness` (1 pt), in the soft `border`; use instead of a bare Divider. |

Foundations are `Palette`/`Brand`, Metrics (`Motion.settle` is `SidebarToast`'s ease-out; `Motion.march` and
`Motion.pulse` time the Operator's status line),
`TypeStyle`, `Surface`, `InterfaceScale`, `IconSource`, `RingGeometry` (the shared proportional ring
stroke/inset), and `ControlChrome` modifiers: `focusRing`, `fieldChrome`, `chipChrome`, `fieldBox`,
`menuChrome`, `menuRowHighlight`, `groupChrome`. They are rules/data rather than component cards. `Logos`,
`LogoGlyph` and text-editing coordinators remain implementation details.

## App composition inventory

These types live in `AiTerm/Views` (`HeadingValue` beside it, in `AiTerm/`), not this primitive target. The [pattern guide](../../../docs/design/ui-patterns.md)
explains ownership and the full reusable vocabulary.

| Types | Responsibility |
| --- | --- |
| `SectionHeading`, `SectionOperatorIssueButton`, `SectionDecisionsButton`, `SectionSignalsButton` | The OPERATOR and PROJECTS headings: on OPERATOR, when folded and an Operator application issue is active, `SectionOperatorIssueButton` (`Notice.symbol` in `Palette.amber`, clicking opens the Operator section at its row, kept distinct from pending user decisions); left of the signals icon while native decisions wait or are declined, `SectionDecisionsButton` (`checkmark.shield` and the count in `Typography.chip.tabular`, `Palette.amber` while waiting and `surface.secondaryInk` for declined-only, opening Review Decisions…); the signals icon (the `dot.radiowaves.right` glyph, `AvatarGroupView.signalGlyph`, and the section's signal count in `Typography.chip.tabular`, in the "+"'s ink, `Palette.amber` while a source fails or an item is skipped, the first one as its help) left of the "+", opening the section's signals list; the + menus (New Signal…, plus a second group with Review Decisions… while reviewable, under the Operator; Add Project… and Add Divider…, then a separator and New Signal… under Projects); the paused title and Pause Operator/Resume Operator plus Review Decisions… in the Operator heading’s context menu. |
| `HeadingRow`, `HeadingValue`, `SignalOperatorRow` | One heading row for a project, drawn from its `HeadingValue` (mark, fold, counts while folded): right after the name, under Projects, the project's SSH connections (`HeadingRow.connectionParts`; their words on the name's baseline, the name centred as without them, and `+n` alone beside a name cut past its floor centred; a `Badge` each: off its name alone, `.faint`; otherwise led by its state's ring, the background mark's dashed ring connecting, a `green` ring on and boxed, an `amber` ring failed with ssh's reason in its hover chip, laid on the badge's line over its wash and the heading's later parts and cut at the heading's trailing edge, and whole in its tooltip; past three, the rest behind a `+n` chip whose menu checks those on; a narrow heading cuts its name first, down to `Size.headingNameMinimum` or its own width, then shows fewer chips, down to `+n` alone); on the right, in either section, the counts while folded, the project's Jira badge directly after them, then the + or the status line's slot (`HeadingRow.trailingParts`), so the badges share one column; under Projects with its + and menu; in the Operator's section (`operatorProject`, a derived id) with no + and no menu, folding there alone, its trailing slot carrying the status line or a folded project's stop. The Operator’s row, titled “Running 3 tasks”, which opens the active workload’s chat, in a task row’s grid. |
| `DecisionsPane` | Review Decisions, on `FormPane`: a card with a picker, a card with where the decision stands, its question and the scrollable exact action/source material (non-ASCII code and hidden/control or right-to-left text use marked Unicode escapes), the referral’s reason beside it; Not Now on Return, Escape, ⌘W and another row, separate Decline and explicit Approve Once; paused or invalidated actions cannot approve. |
| `DividerRow` | A named rule between projects; in the Operator's section it has no menu and its rule ends before the trailing slot, which carries the status line. |
| `SectionFoldLabel`, `SectionFoldChevron` | OPERATOR and PROJECTS fold into each other, projects open by default: the heading's click switches; the chevron sits in the trailing slot before the "+", shown folded and, open, only under the pointer; folded, its rows' `StatusCountChips`, as a folded project's header draws them, one button per chip opening the section at its first row in that status. |
| `TaskRowView`, `OperatorActivityCaption`, `OperatorBadge`, `DecodeWordsView` | The same two-line task row in both sections, drawn from the projection's `TaskRow` (its trailing `mark` and whether it `needsYou`; an amber warning caption below the badges/branch line when a removal stopped or a detected worker question waits behind a blocked Operator wake); only the Operator activity caption decodes, when its words change, morphing from the words standing to the new ones (never from or into nothing) in one view whose layer never animates on its own, ordinary words in the secondary ink, application issues in unboxed `Palette.amber` (`surface.ink` on accent), and pending user decisions/prompts in needs-you's boxed attention chip, with a Reduce Motion swap. |
| `SteppedPane`, `Step`, `StepNavigation`, `StepFooter`, `PaneFrame`, `PaneMeasures` | The one frame of a form with steps: header with the steps on its rule, the step’s cards, what follows and footer, on one column, exactly as high as its window; completed-step navigation, validation, a failure’s fix beside Cancel (`FooterFix`), actions and keys. |
| `PaneStack`, `StackMark`, `StackGeometry` | One glass sheet per step, drawn from a position: the current one on top with a mark for what is picked; forward it leaves straight up, back it returns. |
| `GlassMark`, `GlassPane`, `GlassMotion`, `Outline` | A mark of the stack in glass, a pure function of its turn: lying one sheet down, standing on top. Panes from back to front, smoked for where and milky for what, `clear` behind a logo; its middle and size are measured, never placed. A new sign is a `StackSign` case with its panes in `StackMarks.swift`. |
| `ListPane`, `PaneFacts`, `PaneSummary` | The same frame for a list; the card of what follows: found or listed rows under a heading, and what the current picks do in words. |
| `FormPane`, `TabbedPane` | The same frame for a form without steps (Backpack Mode) and for one of several parts, a tab each on the header’s rule (Settings). |
| `AgentPicker`, `AgentField` | The one way an agent, its model and its reasoning are chosen: tiles, a model list and segments, in the open or behind one field. |
| `PromptField`, `FilledPrompt`, `EditableList`, `CheckRow`, `FieldList` | The one prompt editor, list you add to, checkbox, and list that opens from a field, drawn above the scrolling content. |
| `DraftRowView` | An open form’s row in the task row’s grid: the form’s mark, its name or what was typed, and the step it is on. |
| `NewTaskSheet`, `NewReviewSheet`, `SignalSheet` | Source/name/prompt/agent/finish in one order, omitting inapplicable steps. |
| `ProjectSheet`, `NamePane` | Add/Edit Project including Jira links, SSH connections and import; one-field terminal/divider/rename forms. |
| `SignalTriggerStep`, `SignalMatchPreview`, `SignalNextRuns`, `SignalDoneStep` | A Start or Done trigger: its source, Describe it with its small Write button (its own spinner and "Writing…" while the Operator agent writes) beside the label, and its query, both in `Pane.queryEditor` mono editors; the match preview or the next runs; merge when ready and Then. |
| `OperatorSettingsPane`, `OracleGroup` | Operator/Oracle role copy, an `AgentField` each, Oracle switch and standing instructions. |
| `ListSheet`, `ListSheetRow`, `ListGroup`, `ListRowState` | The one list, on `ListPane`: search field keeping the keyboard, rows under optional `SidebarHeading` groups, empty and no-match lines, footer; ↑ ↓ highlight, ↩ opens the row's menu (first enabled item highlighted), ⌘⌫ Remove, ⎋ clears then closes, double-click the first command. Each group stands on a card, its rows `Size.row` high with a `Hairline` between them, the highlighted one filled with `controlActive` from edge to edge. A row is the leading mark, the title over one `Size.chip` line, what ends the title line (`CaptionedLine`: the title cuts first, the rest is cut past its share of the line): a caption in the secondary ink or a state, its glyph and its words (`ListRowStateLabel`, in full in its tooltip), and the menu behind `gearshape` drawn as `AddMenu`'s + (`RowMenuButton`, an AppKit menu of `RowCommandMenu` so ↩ can open it). |
| `ArchiveSheet`, `ArchiveRow` | Search, restore and removal of archived tasks as a `ListSheet`: grouped by `ArchiveDate.group`, each row the task row (agent mark, title with the project as its caption, ticket and request badges, branch; no diff), Restore and Remove… behind the gear. |
| `SignalsSheet`, `SignalsSheetRow` | A section's signals in priority order as a `ListSheet`: the source's `ProviderIcon`, the name, the Start's description or its query in `Typography.mono`; its state in words: an issue (`Notice`'s amber mark), a schedule's next run (`clock`) or switched off (`pause.fill`, the row at `Opacity.disabled`); Edit, Switch, Move and Remove behind the gear and as a context menu; search by name, description, query, prompt or source; New Signal… and Done in the footer. |
| `AvatarGroupView` (signals disc) | A task a signal started wears a `SymbolMark` of the signals glyph at `Size.cornerBadge` on its first mark's bottom-trailing corner, overhanging by `Space.hairline`, ringed in the surface's `occludingBackground` at the group's ring width; the column keeps its width, and a `Size.chip` square centred on the disc opens the signal card. With no agent listed, such a task draws its agent's mark at `Opacity.disabled` under the disc (`AvatarGroup.muted`); its ring stays whole. |
| `AvatarGroupView` (helpers) | A task row's helper tabs (a psg review's reviewers, `TaskRow.helperAvatars`) as a second group at `Size.vendorMark`, trailing-aligned in its two-slot width, `Space.tight` before the status mark's `Size.slot`; only the status slot opens the row on its work; an open row's chevron stands before the group, which keeps its place. |
| `RowPaneTabs`, `RowPaneDeck`, `PaneGroup`, `PaneLine` | A row open on its work, in place: the status mark is a button (`RowMarkButton`, `Size.slot`, `badgeHovered` under the pointer) that opens it; open, the button closes it and reaches from a chevron before the marks to the status mark, one wash under all of it. The open row takes the list's whole width at `Radius.panel`: a header in `sidebarFooter` with the closed row exactly as it was, but for the chevron's room at the end of its lines, then the tabs on the words edge over a `Hairline` (`Typography.body`, a `Size.tabIndicator` line under the open one, the history's age trailing; the tabs never shorten, the age drops its word and then goes); under it the pane in `surface`, edged in `borderStrong` while the row is selected and in `border` while not. A row is `Size.openRow` tall at most and never taller than the list. A task with a history has the tabs, a terminal none. It opens on Now while anything runs in the background or asks, else on History. Now stands its groups on `RaisedCard`s under `Typography.section` names `Space.gap` apart: the question in amber on top, Working, Left running, then finished teammates on the pane itself; marks under the avatars, words under the title, a line `Size.control` tall. Two servers or more and two teammates or more fold to one line; an unfolded group folds again on its name. Ports and counts are `CardChip`s, times `CardTime`. The tabs answer to ← and → once they have the keyboard (`tabKeys`, as `TabBar`). A pane taller than that scrolls under its header and its question; a question that would leave the rest less than three lines scrolls along. |
| `RaisedCard`, `EmptyState` (both in `AiTermUI`) | The card everything raised stands on (`surfaceRaised` at `Radius.group` in a `Hairline` of `border`, amber where it waits on you), and what stands on it when there is nothing: a title in `Typography.bodyEmphasis` over a line in `Typography.caption`, or that line alone. |
| `TaskHistoryLines`, `TaskHistoryRail` | The History tab, latest stop first. Up to two stops share one card; from three the latest has its own ("Latest") over the others ("Earlier"), amber while it asks. Lines are `Size.control` tall, all words on the words edge; a stop's mark stands under the middle of the first avatar and its work's `Size.vendorMark` further in, on a rail a `Hairline` wide that stops `Space.hairline` clear of each mark. It runs stop to stop; every line under an open stop branches off it, and under a card's last stop it ends in a `Radius.chip` elbow into the last line. The stretch to running work is dotted in `text` and marches down (`DashMarch`, still under Reduce Motion and in snapshots); to a question it is `amber`. Marks are the row's own (`StatusMark`, `SettledMark`), a `Size.statusStop` dot for a moment, and a filled disc for a job that failed (`destructive`) or stopped, or ended without saying how (`idleRing`). The latest stop opens by default; a click on any stop turns it the other way, a chevron on the open one. Folded stops say “N running” in a `CardChip`, counting individual running jobs before grouping; with none running, `+N` counts hidden lines. The row's VoiceOver reads the history as custom content without opening it. |
| `TaskTimelineView`, `TimelineTrackingView` | Timeline shows populated lanes in order on one card. Your input uses `accent` ticks `Space.block` tall, Waiting for you uses `amber` bars and, while a wait is open, an amber name, then Agents, Helper tabs, Commands, Monitors, Other tools and Servers use `idleRing`. A lane, the axis and the line under it are each `Size.control` tall, a `Hairline` along each lane and one over the last line. The longest visible `Typography.label` name plus `Space.gap` sets the plot inset. Bars are `Size.trailingGlyph` tall and at least `Space.hairline` wide. The tab line measures elapsed time between the axis endpoints, including quiet time. A dotted `muted` line marks each quiet gap over 30 minutes shortened to at most half its proportional width, capped at `Space.gap`. A server or wait can cross a gap. An entirely quiet interval stays to scale. The last line explains the dots or shows the hovered label, mark or gap; its dotted key starts at the names' edge. Over the lanes a `Hairline`-wide `text` line follows the pointer, snapping onto a gap's dotted line, and the axis shows the time under it in `text`, the end's words in its last half minute and a gap's range, an end label giving way within `Space.base`. Native tracking works while inactive and passes clicks through. |
| `UsageResetsCardView`, `UsageResetsCardPresenter` | A vendor's held usage-limit resets, opened by the footer's boxed `Badge` count in its third column (`3 resets`; `0 resets` at `Opacity.disabled`): in `FloatingCardChrome`'s padding and radius on `menuChrome`, but read out, its heading in `Typography.card` with `Available 3` trailing, a `Size.chip` line per reset (type in `Palette.text`, expiry in `Palette.muted`, amber within a day), five then scroll, then under a `Hairline` a secondary `PushButtonStyle` that opens the vendor's usage page. Its presenter sizes the child panel itself so the card's foot stays `Space.tight` above the row; the panel can become key, so Tab reaches the button; Escape, a second click or a click elsewhere closes it and returns the keyboard. |
| `SignalCardView`, `FloatingCardChrome` | The disc's card, which floats over the rows on hover (`SignalCardHover`, `SignalCardPresenter`) in `FloatingCardChrome` (`menuChrome` at `Radius.control`, `.surface(.menu)`): one `Size.chip` line per signal that ran the task with its time (earlier ones `muted`), a `Hairline`, then the work going on now beside the row's `TaskRowMarkView` in the secondary ink; anchored after the avatar column plus `Space.tight`. |
| `StatusLineSegment`, `StatusLineCell`, `StatusLineOverlay` | A row's piece of the Operator's status line behind its trailing slot, reaching up through its row's distance and down half the gap to its row's edges, aimed at the mark's own centre (`RowMarkKey`), which an open row keeps where it was: a `RingGeometry` stroke with round ends in `Palette.statusLine`, stopping `Space.base` from a mark's centre and `Size.statusStop` from a stop's; an exchange's stretch dotted in `text` (marching down for an act, up once for a wake, `Motion.march`), a question's `amber` and still; Reduce Motion and snapshots hold the dots still. Each row reads its own cell. |

## Human reference and proposals

The [design-system skill](../../../.agents/skills/design-system/SKILL.md) syncs the single HTML
page's Foundations and Components from Swift and publishes the existing artifact. Never use the
page to change a token or invent an absent type.

Proposals stays present and contains only unimplemented visual options, drawn from the current
tokens (or explicitly proposed new ones). Publish the options and wait for a choice before changing
the affected Swift. After implementation, remove only that proposal and sync the shipped reference.
An empty Proposals tab retains its intro and “No open proposals.” A structural refactor selects no
visual change.
