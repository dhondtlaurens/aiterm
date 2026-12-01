# Jira and GitLab credentials are approved for one origin

After upgrading, open **Settings › Integrations**, check each saved Jira/GitLab URL and re-enter
its credential. Existing URL and email fields remain visible. Older token-only records cannot
establish which origin was approved, so AiTerm does not send them or automatically approve them
against current preferences. Use **Disconnect**, then **Save**, to remove a connection instead.

Newly saved credentials include their approved scheme, host and effective port in the protected
Keychain record. Changing an origin in Settings clears the token and requires entering a credential
for that origin before automatic testing or saving. Changed preferences cannot retarget a saved
credential; an origin mismatch is shown on its card without exposing the token.

GitHub continues to use its existing fixed origin. Projects, tasks and the saved workspace format
do not change. Credential re-entry is a required upgrade action, so this change ships in a major
release under the project's release policy.
