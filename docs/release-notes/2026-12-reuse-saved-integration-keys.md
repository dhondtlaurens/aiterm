# Reuse saved Jira and GitLab keys

Since 3.0.0, Jira and GitLab keys are approved for one origin: scheme, host and effective port.
A key saved by an earlier build has no approved origin, so its card asks for a credential. You no
longer have to create a new key: you can reuse the saved one for the server you confirm.

## Reuse or rotate

**Reuse** keeps the key you already have. Open **Settings › Integrations**, check the card's URL
and choose **Use Saved Key…** on the token's label row. The alert names the exact origin that will
receive the key. Only **Use Saved Key** approves it; Return, Escape and Cancel change nothing and
send nothing. After approval the connection test runs against that origin, and **Save** stores the
key approved for it. The key is never shown.

**Rotate** replaces the key. Create a new API token in Atlassian or a new access token in GitLab,
enter it in the card and choose **Save**, then revoke the old token at the service. Rotate rather
than reuse if the origin in the alert is not your server, or if you think the old key may have
been exposed.

## What stays the same

- Nothing is sent before you confirm, including the connection test that runs when Settings opens.
- The approval covers only the origin and the exact saved key it was given for. Editing the origin,
  typing another token, Disconnect or a change to the saved key in the Keychain cancels it.
- A key already approved for another origin is never moved: enter a credential for the new origin.
- Cancel, or a Save the Keychain refuses, leaves the saved key, URL and email as they were.
- GitHub, manual token entry and Disconnect work as before. Projects, tasks and the saved
  workspace format do not change.
