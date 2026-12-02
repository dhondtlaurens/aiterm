# H01: bind integration credentials to their approved origin

Status: approach agreed on 2026-11-30; three adversarial review rounds completed and findings
triaged. Implementation and isolated regression proof are complete; the affected gate passed.
The task brief supplies the requirements; sensitive audit evidence stays in the private audit report.

> Accepted limit ([hardening regressions](2026-12-02-hardening-regressions.md)): typing a port into a
> ready card one key at a time clears its token, since each partial port is another origin. Pasting the
> whole URL keeps it.

## Goal

Fix H01 from the AiTerm v2.5.0 security audit in `IntegrationSettingsModel`, `JiraSettings` and
`GitLabSettings`. A Jira or GitLab secret may be used only with the scheme, host and effective
port approved with that credential. Editing Settings or changing preferences must never attach a
previously saved secret to another origin. Entering a credential for the new origin enables that
connection's automatic test and Save.

Public documentation and fixtures use only synthetic hosts, accounts and tokens. Raw captures,
real deployment details and sensitive reproduction evidence belong only in the private report.

## Approach

### Protected record and origin comparison

Add one shared origin value in AiTermCore. It accepts an absolute HTTP or HTTPS URL with a
nonempty host and a valid effective port. Compare the lowercased scheme, DNS host with the existing
case/trailing-dot normalization, and numeric effective port: omitted HTTPS is 443 and omitted HTTP
is 80. An explicit default port compares equal to its omitted form; another port or scheme is a
different origin. Paths, queries and fragments are not origin authority. Invalid or unsupported
URLs cannot authorize a credential. Build this value on `URL.comparableHost`,
`URL.comparablePort` and `URL.isSameOrigin(as:)` in `HTTPJSON.swift`, adding strict URL validity
and HTTP/HTTPS requirements. Do not introduce a parallel normalization rule for binding.

Replace each raw secret value at the existing `jira.token` and `gitlab.token` SecretStore keys
with a serialized, versioned credential record containing the token and its approved origin.
Keep both together in one value and one successful SecretStore write; preferences never supply or
repair the record's approval. The existing Keychain dictionary and ReadOnlyKeychain continue to
carry opaque string values, so their storage envelope needs no extension. Jira's email and the
service URL remain nonsecret preferences, and current token/email trimming is preserved.

On load, require a well-formed record of the supported version, a nonblank token, a valid service
URL and an origin match between that URL and the protected record. A mismatch or missing,
malformed or unsupported record returns no configured integration, without modifying storage or
making a request. Returning preferences to the approved origin makes a valid saved record usable
again. Cached configurations may continue to use their original origin; preferences must never
retarget a token already loaded into memory. The worker guard's read-only loader gets the same
checks through GitLabSettings.

Save validates and constructs the complete record before writing. Only after that write succeeds
may it update the URL/email preferences and invalidate GitLab's user memo. A refused write or
removal leaves the previous configuration usable. Disconnect removes the record before removing
its preferences. Keep the Settings model's all-or-nothing Save and refusal reporting; rollback
restores the previous protected bytes and preferences, never synthesizes an approval from whatever
URL preferences contain at rollback time. Snapshot the persisted state needed for this, including
an untrusted legacy or mismatched record, rather than relying only on a loaded optional config.
Snapshot reads must distinguish a missing secret from refused/unavailable storage. Expose that
distinction through SecretStore for reliable rollback; an unavailable baseline stops Save before
any writes rather than becoming an empty snapshot. Preserve the existing Keychain refusal guards.

### Settings editing and submission

Give JiraFields and GitLabFields the same origin semantics as persistence. When an origin changes,
or becomes invalid while editing, synchronously clear its populated token and invalidate its
connection result before any retest can be scheduled. This applies to both saved and newly entered
credentials. Same-origin edits, including explicit default-port spelling, retain the credential.
Typing a token binds it to the valid origin currently entered; entering the origin after a token
requires entering the token again. Do not automatically repopulate a cleared token when the URL
returns to an earlier origin.

Guard every submission path, including direct `runTest()`, opening tests, delayed retests and Save,
with complete, origin-authorized credentials. A URL-only config is insufficient. At the point a
queued test starts its client, recheck that its fields and credential authority are still current;
capture one immutable authorized config for the request. Cancel obsolete queued work and ignore
stale answers. A request already sent to the original origin can finish there; it must never be
rebuilt against the edited origin. Add a controllable debounce/dispatch seam and a way for tests to
join the work, so negative assertions run after the attempted test has settled.

After an origin change, the existing secure input is empty and Save reports that a credential is
required for that origin. Entering a credential permits the existing automatic test and saving;
successful network authentication is not a new prerequisite for Save. Cancel leaves the saved
original connection intact, and reopening it tests the original origin. Preserve GitHub's current
fixed-origin behavior and existing disconnect and rollback behavior. No new view or design tokens
are needed.

### Existing installations

Token-only records have no trustworthy approved origin. Do not silently bind them to current
preferences, migrate them on load or send them on opening Settings. Treat these integrations as
unconfigured until the person enters credentials again. Add a Settings-only load result alongside
the optional configured-client loaders: it distinguishes usable, missing, legacy, origin-mismatched
and unavailable credential state, and carries nonsecret URL/email prefill and saved-setup presence.
Load it in `SheetCoordinator.presentSettings`'s existing background preparation through an injected
port. Pass the prepared value through SheetKind and SettingsView into the model; the model must
not discover prefill from live defaults while opening a card. A stored credential, saved preference
entry or loaded config counts as a saved setup for Disconnect, independently of credential usability.
Legacy and mismatched setups show saved fields, an empty token and Disconnect; opening sends nothing.
For a mismatch, the existing status line names the approved origin and says the displayed origin
requires its own credential. That message grants no authority and never includes the secret.

Snapshot rendering and previews supply explicit synthetic or empty prepared values, never
`UserDefaults.standard` or a live Keychain loader. Empty production client configs must not cause
fallback reads of the renderer's own preferences. The worker guard and other consumers still use
the strict optional-config loaders rather than the Settings-only editing state.
The new SettingsView parameter defaults to an explicit empty prepared value for isolated test and
preview constructors; production always supplies the prepared value. Existing direct SettingsView
call sites therefore keep compiling without acquiring live preference reads.

An untouched, unusable saved card is a no-op when saving unrelated Settings. Editing that card
requires a credential for its current origin before Save can change the saved connection;
Disconnect followed by Save removes its record and preferences without requiring re-entry. Cancel
after Disconnect preserves them. Read-only loads leave legacy values and nonsecret preferences
intact; a successful explicit save replaces the legacy value with the protected record. A failed
multi-service save restores even the prior untrusted record and preferences without making that
record usable. Metadata prefill must never be mistaken for credential approval.

Add a public upgrade note explaining that existing Jira and GitLab connections require credential
entry again. Per `docs/workflow/release.md`, this user action makes the eventual release a major
release; choosing or publishing that release is outside this plan. This changes credential
storage, not `state.json`, so it adds no workspace update script or compatibility decoder.

## Affected components, protection and regression checks

| Component | Expected protection | Regression check |
| --- | --- | --- |
| Shared credential record/origin value | Approval is scheme + normalized host + effective port, protected with the token in one stored value. | Case/default-port equivalence succeeds; changed host, scheme or port and malformed records fail closed. |
| JiraSettings | Preferences cannot rebind the protected token used for Jira Basic authentication. | Save for `https://jira-a.invalid`, change `jira.site` to `https://jira-b.invalid`, load through Settings and the real client with intercepted transport: B receives no old Authorization value; restoring A authenticates with the saved synthetic account/token. |
| GitLabSettings, including read-only loads | Preferences cannot rebind the protected GitLab token. | Repeat with `https://gitlab-a.invalid`, `https://gitlab-b.invalid` and PRIVATE-TOKEN, including ReadOnlyKeychain backed by fake Keychain items. |
| IntegrationSettingsModel / ServiceConnection / service fields | Origin editing clears credential authority before any automatic or direct test or Save can use it. | Open a saved A connection, edit to B and drain pending work: no request to B and no new binding is saved. Enter B's credential: B receives only that synthetic credential. Cancel/reopen still authenticates to A. |
| Existing saved integrations | Unbound legacy credentials are never approved from preferences, and saved setup remains removable. | Seed raw token-only values, with original and changed preferences: URL/email are prefilled, token is empty, opening sends nothing, and Disconnect/Save removes the old setup; explicit credential entry creates a working bound record. |
| Save/disconnect/undo | Storage failures cannot separate a secret from its origin or silently rebind it. | Refuse record replacement, removal and a later card's write; verify original record, preferences and A authentication survive, and rollback refusal is reported. |

## Files

- **Create** `app/Sources/AiTermCore/IntegrationCredential.swift`: shared public origin value and
  internal protected-record encoding/decoding and validation, plus the Sendable Settings-only load
  result that separates nonsecret prefill/saved-setup presence from credential authority.
- **Modify** `app/Sources/AiTermCore/Jira/JiraSettings.swift` and
  `app/Sources/AiTermCore/GitLab/GitLabSettings.swift`: strict record load/save, preference matching,
  legacy refusal, Settings-only load results and service-owned persisted snapshots for safe rollback.
- **Modify** `app/Sources/AiTerm/IntegrationSettingsModel.swift`: origin-aware fields, clearing and
  submission validation, queued-work ownership, explicitly supplied nonsecret prefill and independent
  saved-setup state, mismatch status, untouched-card handling and persisted-state rollback.
- **Modify** `app/Sources/AiTermCore/Keychain.swift`: expose reliable missing/value/unavailable
  snapshot reads through SecretStore and its implementations, retaining opaque record storage,
  existing read/write refusal guarantees and ReadOnlyKeychain's read-only contract.
- **Modify** `app/Sources/AiTerm/AppPorts.swift`, `app/Sources/AiTerm/AppController.swift` and
  `app/Sources/AiTerm/SheetCoordinator.swift`: inject the Settings-only load port and call it during
  existing off-main preparation. Keep ordinary integration loaders for their existing consumers.
- **Modify** `app/Sources/AiTerm/SheetKind.swift`,
  `app/Sources/AiTerm/Views/SidebarView.swift` and `app/Sources/AiTerm/Views/SettingsView.swift`:
  carry prepared Settings state to the model; no live-prefill fallback in the view constructor.
  The Integrations content accessor is internal so a full-height snapshot can render initialized,
  injected fixture state without starting the Settings sheet's tasks.
- **Modify** `app/Sources/AiTerm/Snapshots/SettingsSnapshots.swift`: supply explicit isolated
  prefill fixtures, including an origin mismatch using only synthetic hosts.
- **Create** `app/Tests/AiTermCoreTests/IntegrationCredentialTests.swift`: normalization and record
  rejection alternatives, using synthetic inputs.
- **Modify** `app/Tests/AiTermCoreTests/JiraSettingsTests.swift` and
  `app/Tests/AiTermCoreTests/GitLabSettingsTests.swift`: protected round trips, preference changes,
  legacy/corrupt records, refused writes and real-client request captures via StubSession.
- **Modify** `app/Tests/AiTermCoreTests/KeychainTests.swift`: an opaque protected record round trip
  through fake Keychain items and ReadOnlyKeychain, proving integration loader compatibility
  without touching the person's Keychain; distinguish refused reads from missing snapshot data.
  Generic raw-value SecretStore tests remain valid.
- **Modify** `app/Tests/AiTermTests/IntegrationSettingsModelTests.swift`: both service editing
  journeys and race checks, real clients on StubSession, legacy opening and full-record rollback.
  Replace assumptions that service keys contain a raw token with checks of loaded credentials
  and complete protected records; retain meaningful existing failure coverage.
- **Modify** `app/Tests/AiTermTests/ScratchController.swift` and
  `app/Tests/AiTermTests/SheetPreparationTests.swift`: inject inert/scratch Settings state, prove
  its preparation stays off the main actor, and prove empty fixtures cannot read live preferences.
- **Modify** `docs/architecture.md`: document credential-origin ownership and fail-closed loading
  alongside the existing storage and integration owners.
- **Modify** `docs/configuration.md`: describe origin edits clearing the token, approval before
  automatic tests/Save, and reconnecting or disconnecting a saved setup that needs credentials.
- **Create** `docs/release-notes/2026-11-integration-credential-origins.md`: credential re-entry
  instructions for existing Jira/GitLab users, without private audit evidence.

## Proof

Use MemorySecretStore/fake Keychain items, ScratchDefaults and per-test StubSession transport.
The synthetic `.invalid` hosts are intercepted before DNS or network access. Never use personal
credentials, a production host or the live app. Jira's synthetic Basic Authorization is checked
after decoding, and GitLab's synthetic PRIVATE-TOKEN is checked directly; absence checks alone
cannot establish that A still works. No credential values or raw captures are logged.

1. For both services, save A through the real settings API, reload it and authenticate with the
   real client against intercepted transport. Verify the request origin and exact synthetic
   credential. Change only the preference URL to B and follow the normal load/open/test path:
   drain the attempted work and require no request to B. Restore A and prove authentication again.
2. Parameterize separate scheme and nondefault-port changes as origin changes. Cover HTTPS/443,
   HTTP/80, case and trailing-dot equivalence as same-origin alternatives; same-origin path edits
   retain authorization. Invalid/relative URLs, unsupported schemes, missing approval, bad record
   versions and blank tokens never yield a usable config. Ordinary and scoped IPv6 origins must
   round-trip through the protected record, including matching, display and changed-port rejection.
3. Through IntegrationSettingsModel for each service, open A, edit to B, release the debounce and
   join all attempted work. Cover `testConfigured()`, direct `runTest()` and Save before any new
   credential: no old secret reaches B, Save fails and A's persisted binding is unchanged. Enter
   B's token, then test/save/reload B and check its header. Separately Cancel/reopen before saving
   B and prove A still works. Include a newly typed, unsaved A token followed by a URL edit.
4. Hold an opening or delayed test before client dispatch, edit to B and release it: no stale
   credential is dispatched to B. Hold an already-dispatched A response, edit the fields, then
   release it: its result cannot authorize B or overwrite the current card's result.
5. Seed legacy, malformed and preference-mismatched records. Opening and Save without credential
   entry cannot adopt them; saved URL/email remain visible and the token is empty. An untouched
   unusable card does not block unrelated saves. For legacy and mismatched setups, Disconnect/Save
   removes the stored value and preferences, Cancel preserves them, and a refused removal leaves
   them intact. Explicit credential entry restores functionality. Test preference changes before
   loading and after a cached config is loaded. A cached config either stays on A or is refused.
   A mismatch status names the approved synthetic origin before credential entry. Verify Settings
   preparation receives the injected state off-main, and explicit empty/fixture prefill ignores
   unrelated sentinel preferences. Compare isolated before/after Settings snapshots using the
   documented snapshot scripts; inspect the images for the mismatch status and fixture-only fields.
6. Exercise refused writes/removals and failed multi-card saves with a bound original A and with
   legacy/mismatched persisted state. Undo restores the entire persisted record/preferences;
   refused undo is reported. Keep unchanged-save zero writes, token trimming, disconnect,
   stale-result suppression, GitHub behavior and the existing credential-safe redirect tests.
   A refused snapshot read, including a later read succeeding, must not let rollback erase a
   secret whose prior value was never captured; no writes start with an unavailable baseline.

During implementation, establish that the new behavioral regressions fail on the original code,
then pass with the fix. Run the focused suites through
`scripts/test.sh swift -- --filter 'IntegrationCredentialTests|JiraSettingsTests|GitLabSettingsTests|KeychainTests|IntegrationSettingsModelTests|SheetPreparationControllerTests|JiraClientTests|GitLabClientTests|HTTPJSONTests'`,
then the affected gate `scripts/test.sh` before committing. Before merging, use the documented
retained full-suite proof check or run plain `scripts/test.sh all`. Agents do not launch the app.
Record only scrubbed outcomes in public docs; attach sensitive evidence to the private audit
report when its private destination is available. Until those checks run, H01 remains unverified.

## To-dos

- [x] Agree the legacy re-entry behavior and plan; challenge it with the selected reviewer(s),
      triage every finding and revise before implementation.
- [x] Add the shared origin/record and prepared-state values, then introduce the prepared-state
      port, off-main sheet/model/view wiring and all fixture/call-site updates together. Initially
      carry the existing loaders' results with nonsecret setup metadata; change each service's
      accepted format only in its following load/save slice. Prove off-main preparation and
      snapshot isolation before a service starts rejecting legacy credentials.
- [x] Update Jira load/save and Settings-only state together with its failing-then-
      passing preference and A/B request regressions; update Jira raw-token assertions in
      IntegrationSettingsModelTests in this same step. Include legacy/mismatched prefill, removal,
      status and untouched-card handling. Jira remains usable at its approved origin.
- [x] Apply the same record and editing-state rules to GitLab with preference, read-only and A/B
      request regressions, including legacy/mismatched prefill and removal;
      update any GitLab raw-token assertions in this same step. Both services refuse unbound
      legacy records.
- [x] Enforce origin-bound input in Settings, direct/automatic tests and Save; add both service
      journeys and controlled debounce/dispatch races while preserving GitHub behavior. This slice
      builds on the prepared-state and removal paths already proven for each service.
- [x] Prove full-record rollback/disconnect and refused-write behavior, including previously
      untrusted state and unavailable snapshot reads, then document ownership, Settings behavior
      and the user upgrade action.
- [x] Run the focused suites and affected gate, record scrubbed results and retain sensitive
      evidence only in the private report. Full-suite proof remains a prerequisite of a future merge.

## Plan review

The user agreed the approach, including credential re-entry for legacy records, on 2026-11-30.
Claude (claude-opus-5-5, high), the skill's main reviewer, completed round 1. Its important finding
was that rejecting an unusable saved credential also hid Disconnect and blanked the saved URL/email.
The plan now preserves nonsecret prefill and removal independently of credential usability, without
new main-actor Keychain reads. Minor fixes move raw-token assertion updates into the persistence
steps, name the existing origin helpers and include the user-facing configuration guide.

The optional full-configuration-in-Keychain alternative was considered and not adopted: the agreed
approach retains URL/email preferences, explicitly rejects origin mismatches and proves that
restoring the approved preference URL makes the original connection usable. Its extra snapshot
requirements are now explicit, including refusing Save when the baseline cannot be read reliably.
Round 2 settled every earlier finding and raised only two minor additions. These are addressed by
passing explicit prepared editing state from off-main sheet preparation (including isolated
snapshot fixtures) and reporting an origin mismatch in the existing card status.

Round 3 settled those additions and raised two minor refinements: explicitly default the new
SettingsView parameter to empty prepared data, add SheetPreparationTests to the focused run, and
split prepared-state wiring from input guards/race coverage. These are fixed above; wiring now
precedes the per-service format switches so unusable legacy setups retain their display/removal
path throughout. No findings remain open after triage. No reviewer failed. Review artifacts remain
outside the public repository; the reviewer ran read-only and did not run behavior tests.

## Implementation proof

- The preference-retargeting regressions failed for both real clients on the original code,
  including separate scheme, host and effective-port changes. The Settings origin-edit regression
  also failed before the fix. Every request used intercepted transport and synthetic credentials.
- The expanded focused run passed 141 tests across the integration, transport, Keychain and sheet
  preparation suites (one existing known issue). The final affected gate includes the subsequent
  cached-preference, credential re-entry and successful-disconnect status checks.
- All 127 existing renderer images compare identically in RGB before and after. The added mismatch
  fixture was also captured through a hosted native window and inspected: saved URL/email remain
  visible, tokens are empty, the approved origins appear in the status, and Disconnect is present.
- The final affected gate passed after all review corrections, including IPv6: 1,445 app tests,
  1,599 core tests, 135 UI tests and two Signal snapshot tests (3,181 total; four existing known
  issues). Reader/routing guards passed as well. This covers cached-preference changes, credential
  re-entry, disconnect status, HTTP/80 equivalence, ordinary/scoped IPv6 records, and refused
  removal/rollback/retry. No behavioral changes followed this final run.
- No live integration or maintainer app was used. No private audit evidence was copied into this
  repository; raw local validation logs contain only synthetic test evidence.
- A retained full-suite proof or plain full run is still required before a future merge; no merge
  or release is part of this implementation handoff.

## Change review

Claude (claude-opus-5-5, high) completed the first change review with no Critical or Important
findings. Its three Minor findings are addressed: restore the card's ownership/Cancel/debounce
comments, directly test HTTP/80 equivalence and refused legacy/mismatched removal, and document
the full-height snapshot accessor's use of initialized fixture state. Failed removal is also
tested for retry after the store accepts writes again.

Local validation confirmed the review's unchecked IPv6 concern: protected records for ordinary
and scoped IPv6 literals failed to decode after saving. A regression reproduced that failure.
The origin now validates and retains a canonical base URL, restoring the brackets Foundation
needs for IPv6 authority construction; no reconstruction is force-unwrapped. Malformed schemes
and ports are rejected before populating URLComponents. The focused corrected run passed all
22 tests in the credential/settings/Keychain suites, including IPv6 and HTTP/80 equivalence.

Claude's second change review settled every earlier finding and the IPv6 correction. Its only new
Minor finding was stale proof wording while the affected gate was still running. That gate has
since finished green on the corrected code (3,181 tests, four existing known issues), and the
Status and Implementation proof now report that final run. Every finding is resolved after
triage; no Critical or Important finding is open, no Minor finding is deferred, and no reviewer
failed. All new cases use synthetic inputs, and raw review artifacts remain outside the repository.
