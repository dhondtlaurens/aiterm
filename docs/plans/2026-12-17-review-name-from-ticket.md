# Name a new review after its ticket

## Goal

When a new review has a linked ticket, New Review should name it after the ticket's title. With no
ticket, the name stays the merge request's title, as today.

Before this change, `ReviewDraft` let the merge request's title win whenever there was one:

- Picking a merge request named the review after it. A ticket that the request's lookup then found
  left the name alone.
- Picking a ticket named the review after the ticket, but the merge request that the ticket's lookup
  found then overwrote the name with the request's title.

The review-from-ticket plan (2026-11-03) decided this ("With one, it's picked, which fills the name
and branch"). This plan reverses that part because the person asked for it. A ticket's title says what
the work is for. A request's title is often just a branch name or `Draft: KEY …`.

## Approach

`ReviewDraft` gets one naming rule: the ticket's summary when there is a ticket, otherwise the merge
request's title. The rule runs whenever the ticket or the merge request changes, whether by a pick by
hand or by a lookup. A name typed by hand (`titleEdited`) is never replaced, as now.

- Pick a merge request: the review takes its title, then the ticket's title once the lookup finds the
  ticket.
- Pick a ticket: the review takes its title. The merge request found from it fills only the branch.
- Clear the ticket while a merge request stays: the name goes back to the request's title.
- Clear the merge request: the name stays, as today ("they are still what you are reviewing").
- Pick another ticket by hand, which drops the request the first one found: the review takes the new
  ticket's title, as today.

Decided in grilling:

- "Ticket" means any linked ticket: a Jira ticket or a GitLab issue. The Ticket picker treats them
  alike.
- The name is the ticket's summary without its key, as New Task names a task. The row shows the key
  in its own badge.
- Reviews that a signal starts are out of scope. Their merge request items carry no ticket when the
  row is made (`ItemRouter.pickupKind` and `makeTask`), so there is nothing to prefer.

## Files

- **Modify** `app/Sources/AiTermCore/Tasks/ReviewDraft.swift`: the one naming rule, used by
  `apply(ticket:)` and `found(ticket:from:)` directly, and `apply(mr:)` and `found(mr:from:)` through
  `setRequest`.
  The type's and the methods' doc comments say which title wins.
- **Modify** `app/Tests/AiTermCoreTests/ReviewDraftTests.swift`:
  - `aMergeRequestFoundFromTheTicketFillsTheBranchAndSaysSo` (renamed from `…FillsTheNameAndBranch…`) now expects the ticket's title.
    This is the behaviour this plan changes.
  - New tests for each order:
    - A ticket found from a merge request renames the review.
    - Both fields picked by hand, in either order (ticket then request, request then ticket), give the
      ticket's title. The ticket-first order is what happens when a ticket has several open requests
      and the list opens for a pick.
    - A hand-typed name survives both lookups and both hand picks.
    - Clearing the ticket by hand goes back to the request's title.
    - Clearing the request keeps the ticket's name.
- **Modify** `app/Tests/AiTermTests/ReviewTicketFieldTests.swift`: add a name assertion to two
  existing tests rather than a new test. `aRequestPickedByHandFindsItsTicket` expects the found
  ticket's title. `aTicketAfterARequestByHandLooksNothingUp` expects the hand-picked ticket's title.
- **Modify** `app/Sources/AiTerm/Snapshots/SheetSnapshots.swift`: `mergeRequests[1]` gets a title of
  its own, `Draft: SHOP-1720 remove CDN origin`. On `main` it matched `reviewTicket.summary` ("Drop the
  unused CDN origin"), so the pictures could not show which title won. The merge request list
  snapshots (`review-step1`) show the new title too, and no README or doc picture uses them.
- **Modify** `app/Sources/AiTerm/Views/NewReviewSheet.swift`: the merge request field's help line
  says "It fills in the name and branch." whenever no request is picked. With a ticket picked, a
  request then fills only the branch, so the line says "It fills in the branch." The choice moves into
  a static function beside `canAdvance`, so `NewReviewSheetTests` can test both lines.
- **Modify** `app/Tests/AiTermTests/NewReviewSheetTests.swift`: the help line with and without a
  ticket.
- **No change** to the saved workspace format, the Signal contracts or `AiTermUI`.

## Proof

- `scripts/test.sh` green, including the changed and new `ReviewDraftTests` and
  `ReviewTicketFieldTests`. Before merging, a green full suite as `docs/workflow/project.md` asks.
- Snapshots, read by the agent: `AITERM_SNAPSHOT_HOSTED=1 scripts/snapshots.sh build/snapshots-before`
  with only `ReviewDraft.swift` at `main`'s version, and the same into `build/snapshots-after` on the
  branch. On `main` itself the request and the ticket share a title, so the before set would show
  nothing. A plain capture draws text
  fields as yellow stand-ins (`docs/workflow/verify.md`). In `review-ticket-found.png` and
  `review-request-found-ticket.png` (step 1, where the name field is), the after set's name reads
  "Drop the unused CDN origin" while the picked request reads `Draft: SHOP-1720 remove CDN origin`.
  The before set shows the request's title in the name.
- Live check, for the maintainer only. Agents never run the app (`docs/workflow/verify.md`). The
  hand-off says what to look at through `scripts/run-dev.sh` on a project with Jira linked:
  - Open New Review and pick a merge request whose title or branch carries a key. The name switches
    to the ticket's title when the ticket chip appears in the Ticket field.
  - Start from the ticket instead. The name stays the ticket's title after the request is found,
    and before that the request field's help says "It fills in the branch."

## Not covered, on purpose

Someone could create the review before the ticket lookup answers. The draft then has no ticket, so
the review is made without a linked ticket and keeps the merge request's title. That follows the rule
("no ticket: the request's title"). Waiting for the lookup at Create would change when the ticket gets
linked, not how the review is named, so it is out of scope.

## To-dos

- [x] Write the failing `ReviewDraftTests` for the new naming. Add the naming rule to `ReviewDraft`
      and update the found-request test, then run the gate.
- [x] Add the name assertions to the two `ReviewTicketFieldTests`, then run the gate.
- [x] Change the request field's help line with its test, then run the gate.
- [x] Give the snapshot request its own title, then compare the hosted before and after snapshots.
      Hand the live check to the maintainer.
