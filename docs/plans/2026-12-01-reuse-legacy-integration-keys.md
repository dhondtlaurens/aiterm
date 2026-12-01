# Reuse saved Jira and GitLab keys after the 3.0.0 upgrade

Status: approach agreed and implemented on 2026-12-01; one plan review round triaged; affected
gate green. No tracker key. Sensitive audit evidence stays in the private audit report; this plan
uses only synthetic hosts and tokens.

## Context

3.0.0 (H01, `docs/plans/2026-11-30-h01-integration-credential-origins.md`) bound Jira/GitLab
credentials to an approved origin. Token-only Keychain values saved by earlier builds have no
origin, so Settings treats them as `.legacy`. Their URL/email stay visible, the token field stays
empty and nothing is sent. The person must create and enter a new token even when the old one is
fine. This change lets them deliberately reuse the stored key for one displayed server. It keeps
every H01 protection.

## Goal

A legacy Jira or GitLab card offers **Use Saved Key…**. A native alert names the exact origin
that will receive the key. Only an explicit confirmation lets that stored secret be tested
against that origin. The normal Save then rewrites it as the protected v1 record bound to that
origin. Nothing is sent or stored before confirmation, and Cancel/dismissal changes nothing.

## Approach

**Credential identity (AiTermCore).** `IntegrationSetup.read` already classifies a raw non-record
value as `.legacy`. It becomes `.legacy(SavedKeyFingerprint)`: a SHA-256 of the exact stored bytes
(CryptoKit, already used in the core). It has a redacted description and mirror. The prepared
Settings state still carries no token. Add one core verifier: given a store, key and fingerprint,
it reads the current value and returns the token only if the value is still a token-only legacy
value with that fingerprint. Otherwise it returns changed or unavailable. A protected record never
qualifies, so an approved credential can never be rebound through this path.

**Confirmation (Settings model).** `ServiceConnection` offers the action only when the prepared
state is `.legacy`, the card is not disconnecting, the URL field holds a valid origin, the token
field is empty and no approval exists. The action captures the displayed origin, the fingerprint
and the card revision. It then asks through the app's `Prompter` (`ModalPrompter` in production,
`ScriptedPrompter` in tests, a declining default for previews and snapshots):

- Message: "Use saved key for this server?"
- Detail: names the service and the origin (`CredentialOrigin.description`), never the key. It
  says the key will be sent to and approved for that server only, and to Cancel and enter a new
  key if the server is unexpected.
- Buttons: **Cancel** is the default on ↩ and ⎋, and **Use Saved Key** must be clicked. This
  follows H04: Return, Escape and close dismiss safely.

Any answer other than Use Saved Key returns with no state change. After a confirmation, the
verifier reads the Keychain off the main actor through an injected port and must match the
fingerprint. Then, back on the main actor and immediately before installing anything, the card
revision captured before the alert and the field origin must both still be unchanged: an edit
during the alert or during the read, even one that returns to the same origin, discards the
confirmation. Only then do the fields hold an `ApprovedSavedKey` (origin, fingerprint, token;
redacted description/mirror). A failed recheck drops the offer and shows a status asking for a
credential.

**Binding in the fields.** `JiraFields`/`GitLabFields` build their config from the approved key
only while the token field is blank and the field origin equals the approved origin. The existing
`site`/`host` `didSet` already clears the token when the origin changes. It clears the approval
too. Typing a token also clears it, because manual entry wins. Disconnect resets the fields. A
cleared approval never comes back by itself. Same-origin edits, such as case or an explicit
default port, keep it, as H01 does.

**Recheck before use.** In `runTest`, after `beforeTest` and the existing revision/config
recheck, a config that uses an approved key is re-verified against the Keychain before `connect`.
A mismatch means no dispatch: the approval is cleared and the card asks for a credential. The
H01 stale-answer guards stay unchanged.

**Recheck before persistence.** In `pending()`, a card using an approved key must pass two checks
before any write starts. The baseline snapshot's raw value must still match the fingerprint, and
the field origin must still equal the approved origin. Otherwise Save fails with a card message
and writes nothing. If both pass, the existing `JiraSettings.save`/`GitLabSettings.save` writes
`IntegrationCredential` v1 for that origin. The existing all-or-nothing rollback restores the
untouched legacy bytes and preferences if any later write fails. Unedited URL/email strings are
written back unchanged.

**Unchanged.** `.mismatched`, `.invalid`, `.unavailable` and `.ready` get no offer, so H01's
mismatch protection and its no-silent-rebind rule stay. Strict loaders, the worker guard,
GitHub, manual entry, Disconnect, untouched-card no-op saves, the Keychain format (v1 record) and
`state.json` stay as they are. No update script is needed.

**UI.** The trigger is a new visible button, so it follows the README's proposal rule: before
any SettingsView change, the `design-system` skill draws the options on the Proposals tab of the
published reference, and implementation waits for the maintainer's choice. Option A (proposed
default) is a small push button, **Use Saved Key…**, in the existing `FormField` label-row
accessory of the token field. Option B is a secondary button beside Disconnect in the card's
actions. Both use existing components and tokens. After implementation the skill removes the
proposal and syncs the shipped reference. A snapshot fixture shows the chosen button.

The maintainer reviewed the proposal in the local page (not published) and chose Option A on
2026-12-01. The neighbouring Email/Host URL field carries a hidden copy of the button in its own
label row, so both labels and fields stay aligned while the button shows. The legacy status line
reads "Saved key needs approval for this server", short enough not to be cut. The Settings card is
not drawn on the reference page, so removing the proposal left the page unchanged.

## Affected components, protection and regression checks

| Component | Expected protection | Regression check |
| --- | --- | --- |
| `IntegrationCredential.swift` (fingerprint, verifier, `.legacy` payload) | Identity of the exact stored legacy bytes; no token in prepared state; records never qualify | Fingerprint stable and distinct; redacted description/dump; protected/mismatched values fail verification |
| Jira/GitLab `loadForSettings` | Opening stays inert | Legacy seed + intercepted transport: opening, `testConfigured()` and draining send nothing; the prompter is not asked |
| `ServiceConnection` / fields | Approval bound to displayed origin + fingerprint; revision recheck after the alert and the confirming read, just before installing; re-verify before dispatch | Confirm → only origin A receives the exact legacy key. Edit origin after or during the alert → nothing to B. Edit away and back while the confirming read is held → no approval installed. Keychain value changed during the alert or before a test → no dispatch |
| `IntegrationSettingsModel.pending/save` | Persist only through Save after recheck; all-or-nothing | Confirm + Save → v1 record for A with the same token; URL/email strings unchanged; reload `.ready`; real client authenticates. Changed value before Save → refused, zero writes. Refused write or later card failure → legacy bytes and preferences restored |
| Cancel/dismiss | No state change, no request | Answer Cancel / ⎋ path: store bytes, preferences and requests identical to before |
| Mismatch / approved records | No offer, no rebind | `.mismatched`, `.ready`, `.invalid`: action unavailable; prompter never asked |
| GitHub, manual entry, Disconnect | Unchanged | Existing suites, plus a typed token after approval replacing the approval, and Disconnect of a legacy setup |

## Files

- **Modify** `app/Sources/AiTermCore/IntegrationCredential.swift`: fingerprint type,
  `.legacy(SavedKeyFingerprint)` and the legacy-key verifier.
- **Modify** `app/Sources/AiTermCore/Jira/JiraSettings.swift` and
  `app/Sources/AiTermCore/GitLab/GitLabSettings.swift`: `snapshot(current:)`, so a saved-key
  card's Save checks the Keychain item as it is now (see Keychain below); keys are unchanged.
- **Modify** `app/Sources/AiTerm/IntegrationSettingsModel.swift`: `ApprovedSavedKey` in the fields,
  the offer and confirm flow, the pre-dispatch and pre-save rechecks, and injected `Prompter` and
  off-main secret-read ports.
- **Modify** `app/Sources/AiTerm/Prompter.swift`: an `AlertPrompt.useSavedKey(service:origin:)`
  factory.
- **Modify** `app/Sources/AiTerm/Views/SettingsView.swift`: the chosen button, and a prompter
  parameter that defaults to declining.
- `docs/design/design-system.html`, only through the `design-system` skill: the Proposals entry was
  drawn locally before the Swift change and removed after it; the net file is unchanged.
- **Modify** `app/Sources/AiTerm/Views/SidebarView.swift`: pass the app's prompter.
- **Modify** `app/Sources/AiTerm/Snapshots/SettingsSnapshots.swift`: a synthetic legacy fixture
  with the offer.
- **Modify** `app/Sources/AiTermCore/Keychain.swift` (added in change review): `SecretStore`
  gains `readCurrent`, which the app's Keychain answers by reading the item again past its
  in-memory copy. Saved-key confirmation, the pre-test recheck and a saved-key card's Save snapshot
  (`snapshot(current:)` in Jira/GitLabSettings) use it; every other read keeps the cache.
- **Modify** `app/Tests/AiTermCoreTests/KeychainTests.swift`: the cached copy goes stale while
  current reads, snapshots and checks see a change, deletion or refusal.
- **Modify** `app/Tests/AiTermCoreTests/IntegrationCredentialTests.swift`,
  `JiraSettingsTests.swift` and `GitLabSettingsTests.swift`: fingerprint, verifier and prepared
  state.
- **Modify** `app/Tests/AiTermTests/IntegrationSettingsModelTests.swift`: both service journeys,
  with real clients on StubSession, `ScriptedPrompter` (`whileAsking` for mid-alert edits and
  Keychain changes) and MemorySecretStore/ScratchDefaults.
- **Modify** `docs/configuration.md`: reuse vs. re-entry for older saved connections.
- **Modify** `docs/architecture.md`: legacy adoption is a Settings-only, user-confirmed path.
- **Create** `docs/release-notes/2026-12-reuse-saved-integration-keys.md`. It distinguishes
  **reuse** (confirm the saved key for the server shown; no new token) from **rotation** (create a
  new token at the service and enter it). Rotation is recommended if the server shown is
  unexpected or the key may have been exposed. The shipped 3.0.0 note stays as released.
- **Modify** `docs/plans/2026-12-01-reuse-legacy-integration-keys.md`: record review and scrubbed proof.

## Proof

Only synthetic `.invalid` hosts and tokens, intercepted transport and in-memory stores are used.
There is no live Keychain, app launch or real credential. Jira Basic auth is decoded and GitLab
PRIVATE-TOKEN is compared directly. Assertions also check that alert text, statuses and
`String(describing:)`/`dump` of the new types never contain the token.

1. Opening Settings with a legacy record sends nothing, for both services.
2. A genuine confirmation (ScriptedPrompter answering Use Saved Key) reuses the identical key only
   for approved origin A, through test and Save. Reload and real-client authentication at A follow.
3. Changing the origin (after or during the alert, or away and back while the confirming read is
   held) or the stored value (during the alert, before a test, before Save) invalidates the
   confirmation. In each case no request goes out and nothing
   is written.
4. Cancel/dismissal, a refused write and a failed multi-card Save leave the legacy bytes, URL and
   email exactly as before.
5. Mismatched, ready and invalid records never offer the action. GitHub, manual entry and
   Disconnect suites stay green.

New behavioral tests fail on the current code first. Then run
`scripts/test.sh swift -- --filter 'IntegrationCredentialTests|JiraSettingsTests|GitLabSettingsTests|KeychainTests|IntegrationSettingsModelTests|SheetPreparationControllerTests'`,
then the affected gate `scripts/test.sh`. Compare Settings snapshots before and after with the
documented snapshot scripts, and inspect the new legacy fixture. Before merging, use the
retained full-suite proof or a plain `scripts/test.sh all`. Public docs get scrubbed outcomes only.
Sensitive audit evidence stays in the private report.

## To-dos

- [x] Core: fingerprint, `.legacy` payload and verifier with tests; existing consumers compile and
      behave as before.
- [x] Settings model: approval in the fields, offer, prompt and confirm rechecks, and pre-dispatch
      verification; Jira journey tests (opening, confirm, cancel, origin/credential invalidation).
- [x] Save: pre-save recheck, v1 rewrite and rollback; GitLab journey tests and failed-save cases.
- [x] Design: publish the button options on the Proposals tab and wait for the maintainer's
      choice (model and tests can proceed meanwhile).
- [x] View: the chosen button, prompter wiring and snapshot fixture; snapshot comparison; remove
      the proposal and sync the reference.
- [x] Docs: configuration guide, architecture line and release note (reuse vs. rotation); record
      scrubbed proof in this plan; affected gate green.

Release level is decided at ship. The change removes a required upgrade action and adds
behavior; it adds no workspace update script.

## Plan review

The user agreed the approach on 2026-12-01 and chose Codex (gpt-6.1-sol, xhigh) as the reviewer.
Round 1 raised two Important findings, both fixed in this plan. First, the confirming Keychain read
is asynchronous, so the card revision is now rechecked after that read, immediately before the
approval is installed. A held-read regression covers an edit away from the origin and back.
Second, the new button is a visible change, so a Proposals step with two options now precedes
any SettingsView change, as the AiTermUI README requires. No finding remains open and no reviewer
failed. Review artifacts stay outside the repository; the reviewer ran read-only and ran no tests.

## Implementation proof

- The new journey tests exercise behaviour that did not exist before (a confirmation path and its
  API), so on the original code they cannot compile rather than fail; the protections they keep
  (opening sends nothing, mismatch and legacy values yield no client) were already green there.
- Focused suites: 87 tests passed (one existing known issue) across the credential, Jira, GitLab,
  Keychain, Settings model and sheet-preparation suites. They cover opening without sending or
  asking; confirmation reusing the identical key only for origin A through test, Save, reload and
  a reopened card; Cancel, ⎋, ↩ and no prompter; origin edits after, during and away-and-back
  during the alert; an edit while the confirming read is held; a changed Keychain value during
  the alert, before a test and before Save; manual entry and Disconnect replacing the approval;
  refused writes with rollback and retry; and no offer for ready, mismatched or malformed records.
  Alert text, statuses and the new types' descriptions and dumps never contain a key.
- Snapshots: all 131 existing images are byte-identical before and after; the new
  `settings-credential-legacy.png` was inspected: Use Saved Key… on each token's label row,
  aligned labels and fields, the full status line, Disconnect present, synthetic hosts only.
- Affected gate (`scripts/test.sh`) passed on the final tree after the change-review fixes: 3,274
  tests across the core, app and UI targets, four existing known issues. One earlier run under high
  load failed only `LockedSidebarTests`' window-focus checks, which this change does not touch;
  that suite passed alone and the following gate runs were green. No live integration, real
  Keychain item or app launch was used; the maintainer's live check is to open Settings with a
  pre-3.0.0 key and choose Use Saved Key….
- A retained full-suite proof or a plain `scripts/test.sh all` is still required before merging.

## Change review

Codex (gpt-6.1-sol, xhigh), round 1: one Important finding, fixed. `Keychain.shared` answers every
read after the first from memory, so a key changed or deleted outside the app (Keychain Access, say)
while Settings is open would still confirm, test and save. Saved-key confirmation, the pre-test
recheck and the saved-key Save snapshot now read the item as it is now. A regression with a store
that caches as the Keychain does fails on all six stage/change combinations without the fix and
passes with it; a core test covers the Keychain's own current read, including a refused one.

Round 2 settled the cache finding and raised two Minor findings, both fixed: the Files list now
names `snapshot(current:)` in JiraSettings/GitLabSettings, and a test helper's doc comment is back
above the class it describes. No finding remains open and no reviewer failed; the reviewer ran
read-only and did not run tests. Review artifacts stay outside the repository.
